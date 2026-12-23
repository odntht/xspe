;;;; bus.lisp - the PS1's memory map: RAM mirrors, the scratchpad, I/O ports, the BIOS ROM, bus errors.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; [PSXSPX] "Memory Map": KUSEG (0000_0000h), KSEG0 (8000_0000h) and KSEG1
;;;; (A000_0000h) all see the same 512 MiB of physical addresses (the PS1's
;;;; R3000A has no TLB); KSEG2 holds only the cache control register
;;;; (FFFE0130h). Physical:
;;;;
;;;;   0000_0000h  2 MiB main RAM, mirrored 4 times up to 8 MiB (RAM_SIZE's default)
;;;;   1F00_0000h  expansion region 1 (none: reads FFh)
;;;;   1F80_0000h  1 KiB scratchpad (the data cache as RAM; not in KSEG1)
;;;;   1F80_1000h  the I/O ports ("I/O Map")
;;;;   1F80_2000h  expansion region 2 (the dev board's ports: writes ignored)
;;;;   1FC0_0000h  512 KiB BIOS ROM
;;;;
;;;; Anything else is a bus error, as is the scratchpad through KSEG1: DBE
;;;; ("Bus error on Data load/store") for a load or a store, IBE ("Bus error
;;;; on Instruction fetch") for a fetch. The scratchpad "is NOT executable.
;;;; Attempts to jump to this region will cause a bus error on the first
;;;; instruction fetch" ("Memory Map", "Scratchpad"; a console's log of the
;;;; cpu/code-in-io program of [PS1TESTS], testCodeInScratchpad, has that
;;;; exception). A fetch from an I/O port gives what the port reads. With
;;;; SR.Isc (cache isolation, bit 16) stores
;;;; reach the cache, not memory: they are dropped, and clear their line's
;;;; valid bits in the instruction cache (the BIOS flushes it that way). Memory here is the core's flat guest
;;;; memory (src/core/mem.lisp) at the physical address: RAM at 0, the
;;;; scratchpad at 1F800000h, the ROM at 1FC00000h, the bytes in the PS1's
;;;; order (MIPS-LOAD byte-swaps the core's big-endian reads, as the
;;;; ISA's flat default does). The functions of src/isa/mips/bus.lisp are
;;;; defined again here: every load, store and fetch of the CPU comes here.
;;;;
;;;; I/O ports are 32, 16 or 8 bits wide; an access of another width to a
;;;; 32-bit port reads the port and takes its part, or writes the aligned
;;;; port (a 16-bit write to its low half writes it, to the high half is
;;;; dropped); the CD-ROM's ports are 8-bit, the SPU's 16-bit.

(in-package :sys.ps1)

;; the GPU's port words recorded for a replay (--gpu-record FILE, the unix resolute): port
;; 0 GP0, 1 GP1, 2 a frame's end (the word: the frame), as Lisp forms (w PORT WORD), so that a
;; GPU host's reference replays them (tests/sys/ps1/vdreplay.lisp). Off: nothing is written
(defhost host-ps1-gpu-record ((port u32) (w u32)) nil nil)

;;; ---- control registers -----------------------------------------------------------------------

(declaim (type (simple-array (unsigned-byte 32) (16)) *memctl*) (type u32 *ram-size* *cache-ctl*))
(defparameter *memctl* (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *ram-size* #x00000B88)
(defparameter *cache-ctl* 0)

;;; ---- the time an instruction takes -----------------------------------------------------------
;;; [PSXSPX]: the R3000A runs an instruction a cycle from its instruction cache (src/isa/mips/icache3k.lisp, the
;;; tags here), which serves KUSEG and KSEG0 while FFFE0130h's bit 11 (IS1) has it on; a miss refills its words
;;; from RAM at a word a cycle (the DRAM's hyper page mode: "1 clock cycle per word", "DMA Channels") or from
;;; the ROM at its access time. An uncached fetch (KSEG1, the cache off, I/O) is a bus access: RAM's "1 opcode
;;; cycle plus 6 waitstates", the BIOS ROM's and expansion 1's from their Delay/Size registers and COM_DELAY
;;; (DEV-WORD-CYCLES, without the DMA override). Loads, stores and the multiplier cost nothing more here.
(declaim (type (simple-array (unsigned-byte 32) (256)) *itag*))
(defparameter *itag* (make-array 256 :element-type '(unsigned-byte 32) :initial-element 0))

(defun dev-access-cycles (delay com to-dev bytes)
  "the cycles an access of BYTES (1, 2 or 4) takes through a device whose Delay/Size register is DELAY, COM_DELAY
   COM ([PSXSPX] \"Memory Control\"): its access time is DELAY's bits 24-27 when bit 29 selects them for DMA, else
   the write (TO-DEV 1) or the read delay, each one more than its field; the first and the sequential access come
   from 1F801020h's formula, and BYTES take the first and then a sequential access for each more bus width they
   need: 16 bits (bit 12), 32 (bit 30), else 8"
  (declare (type u32 delay com) (type u8 to-dev bytes))
  (let ((at (+ 1 (cond ((logbitp 29 delay) (bit-field delay 24 4))
                       ((= to-dev 1) (bit-field delay 0 4))
                       (t (bit-field delay 4 4)))))
        (first 0) (seq 0) (least 0))
    (declare (type s32 at first seq least))
    (when (logbitp 8 delay)                       ; recovery: COM0
      (setq first (+ first (bit-field com 0 4) -1) seq (+ seq (bit-field com 0 4) -1)))
    (when (logbitp 10 delay)                      ; floating: COM2
      (setq first (+ first (bit-field com 8 4)) seq (+ seq (bit-field com 8 4))))
    (when (logbitp 11 delay)                      ; pre-strobe: COM3
      (setq least (bit-field com 12 4)))
    (when (< first 6) (setq first (+ first 1)))
    (setq first (+ first at 2) seq (+ seq at 2))
    (when (< first (+ least 6)) (setq first (+ least 6)))
    (when (< seq (+ least 2)) (setq seq (+ least 2)))
    (+ first (* seq (- (cond ((logbitp 30 delay) 1) ((logbitp 12 delay) (ash (+ bytes 1) -1)) (t bytes)) 1)))))

(defun dev-word-cycles (delay com to-dev)
  "the cycles a 32-bit word takes through the device of DEV-ACCESS-CYCLES"
  (declare (type u32 delay com) (type u8 to-dev))
  (dev-access-cycles delay com to-dev 4))

(defun dev-load-cycles (i bytes)
  "the cycles a CPU load of BYTES waits beyond its instruction's through the device whose Delay/Size is Memory
   Control's register I: its access time less that cycle, bit 29's DMA timing aside"
  (declare (type u32 i) (type u8 bytes))
  (- (dev-access-cycles (logand (aref *memctl* i) #xDFFFFFFF) (aref *memctl* 8) 0 bytes) 1))

(defun port-load-cycles (p bytes)
  "the cycles a load of BYTES from the port at physical P (1F801000h-1F802FFFh) waits beyond its instruction's: the
   CD-ROM's (1F801800h-1F80180Fh) and the SPU's (1F801C00h-1F801FFFh) their access time less that cycle, by their
   Delay/Size (1F801018h, 1F801014h) and COM_DELAY, as the CPU reads them (bit 29's DMA timing aside); expansion
   region 2 (1F802000h on) by DEV8's (1F80101Ch); every other port 2 *(unverified)*: no document gives one; it is
   DuckStation's (its bus.cpp, \"BUS_CYCLES(2)\"), and Amberlith's ps1cycles measures I_STAT's"
  (declare (type u32 p) (type u8 bytes))
  (cond ((and (>= p #x1F801800) (< p #x1F801810)) (dev-load-cycles 6 bytes))
        ((and (>= p #x1F801C00) (< p #x1F802000)) (dev-load-cycles 5 bytes))
        ((>= p #x1F802000) (dev-load-cycles 7 bytes))
        (t 2)))

(defun load-cycles (p bytes)
  "the cycles a CPU load of BYTES from physical P waits beyond its instruction's one ([PSXSPX] \"DMA Channels\", a
   CPU DRAM access \"takes 1 opcode cycle plus 6 waitstates, ie. 7 cycles in total\"; \"Memory Map\", the scratchpad
   is the data cache used as fast RAM): 6 from RAM, which no data cache serves; none from the scratchpad; the BIOS
   ROM's and expansion region 1's access time less that cycle, by their Delay/Size (1F801010h, 1F801008h); a port's
   PORT-LOAD-CYCLES. A store waits for nothing: the write queue takes four words, and how fast it empties, which a
   run of more would wait for, no document gives"
  (declare (type u32 p) (type u8 bytes))
  (cond ((< p #x800000) 6)
        ((< p #x1F000000) 0)                            ; a bus error
        ((< p #x1F800000) (dev-load-cycles 2 bytes))
        ((< p #x1F801000) 0)
        ((< p #x1F803000) (port-load-cycles p bytes))
        ((and (>= p #x1FC00000) (< p #x1FC80000)) (dev-load-cycles 4 bytes))
        (t 0)))

(defun dma-word-cycles (ch to-dev)
  "the cycles a word of channel CH's transfer takes: the SPU's (DEV4, 1F801014h) by its access time; [PSXSPX]
   \"DMA Transfer Rates\" gives it 4 and doubts it, and a console moves 100h words in more than 666h cycles
   ([PS1TESTS] spu/memory-transfer, testDMAWriteTiming); the MDEC's output by the decoder's (mdec.lisp); every other
   channel one"
  (declare (type u8 ch to-dev))
  (case ch
    (1 *mdec-word-cycles*)
    (4 (dev-word-cycles (aref *memctl* 5) (aref *memctl* 8) to-dev))
    (t 1)))

(defun fetch-cycles (a p)
  "the cycles to fetch and run the instruction at virtual A, physical P: uncached, RAM's 7 (1 and 6 waitstates), the
   ROM's and expansion region 1's access time, which holds the instruction's cycle as a load's does (LOAD-CYCLES),
   a port's 2; through the cache, 1 and each refilled word at a cycle from RAM, at the access time from the ROM"
  (declare (type u32 a p))
  (let ((word (cond ((< p #x800000) 6)
                    ((>= p #x1FC00000) (dev-word-cycles (logand (aref *memctl* 4) #xDFFFFFFF) (aref *memctl* 8) 0))
                    ((< p #x1F800000) (dev-word-cycles (logand (aref *memctl* 2) #xDFFFFFFF) (aref *memctl* 8) 0))
                    (t 1))))
    (declare (type u32 word))
    (if (and (< a #xA0000000) (logbitp 11 *cache-ctl*) (or (< p #x800000) (>= p #x1FC00000)))
        (let ((n (r3k-icache-fetch *itag* p (if (= (bit-field *cache-ctl* 8 2) 0) 1 0))))
          (declare (type u32 n))
          (+ 1 (* n (if (< p #x800000) 1 word))))
        (if (or (< p #x800000) (and (>= p #x1F801000) (< p #x1F803000))) (+ 1 word) word))))

(defun fetch-run-cycles (a p n)
  "the cycles each of the N instructions from virtual A, physical P in RAM, costs to fetch and run when that is
   one value known with no fetch made (FETCH-CYCLES's): 1 through the cache when every fetch hits (the tags then
   stay as they are), 7 uncached; 0 when a fetch would refill (the caller fetches them one by one)"
  (declare (type u32 a p n))
  (cond ((not (< p #x800000)) 0)
        ((and (< a #xA0000000) (logbitp 11 *cache-ctl*))
         (if (r3k-icache-hits-p *itag* p n) 1 0))
        (t 7)))

(defun bus-error ()
  "a bus error on a data access of the CPU"
  (setf (mips-exc *cpu*) +exc-dbe+)
  0)

(defun fetch-error ()
  "a bus error on an instruction fetch of the CPU"
  (setf (mips-exc *cpu*) +exc-ibe+)
  0)

(defun gpu-stat-read ()
  "GPUSTAT with the beam's bits: 31 the odd line, 13 the interlace field; 26 low while the GPU draws (dma.lisp)"
  (logior (logand (gpu-status *gpu*) (if (< *now* *gpu-busy-until*) #x7BFFDFFF #x7FFFDFFF))
          (ash *odd-line* 31) (ash *field* 13)))

(defun io-read32 (p)
  "the 32-bit port at physical P (1F801000h-1F802FFFh, aligned)"
  (declare (type u32 p))
  (let ((o (logand (- p #x1F801000) #x1FFC)))
    (cond ((< o #x40) (aref *memctl* (ash o -2)))
          ((< o #x50) (sio-read o))
          ((< o #x60) 0)                                  ; SIO1
          ((= o #x60) *ram-size*)
          ((= o #x70) (irq-stat-read))
          ((= o #x74) *i-mask*)
          ((and (>= o #x80) (< o #x100)) (dma-read o))
          ((and (>= o #x100) (< o #x130)) (rcnt-read o))
          ((= o #x800) (let ((b (cdrom-read8 p))) (* b #x01010101)))
          ((= o #x810) (gpu-read *gpu*))
          ((= o #x814) (gpu-stat-read))
          ((or (= o #x820) (= o #x824)) (mdec-read o))
          ((and (>= o #xC00) (< o #x1000))
           (logior (spu-read16 o) (ash (spu-read16 (+ o 2)) 16)))
          (t 0))))

(declaim (type u8 *io-trace*))
(defparameter *io-trace* 0)            ; 1: every port access but GP0's is logged

(defun io-write32 (p v)
  (declare (type u32 p v))
  (when (and (= *io-trace* 1) (/= (logand (- p #x1F801000) #x1FFC) #x810))
    (say 0 "io: w32 " (hex p 8) " " (hex v 8) " pc " (hex (mips-pc *cpu*) 8)))
  (let ((o (logand (- p #x1F801000) #x1FFC)))
    (cond ((< o #x40) (setf (aref *memctl* (ash o -2)) v))
          ((< o #x50) (sio-write o v))
          ((< o #x60) nil)
          ((= o #x60) (setq *ram-size* v))
          ((= o #x70) (setq *i-stat* (logand *i-stat* v #x7FF)) (irq-update))
          ((= o #x74) (setq *i-mask* (logand v #x7FF)) (irq-update))
          ((and (>= o #x80) (< o #x100)) (dma-write o v))
          ((and (>= o #x100) (< o #x130)) (rcnt-write o v))
          ((= o #x800) (cdrom-write8 p (logand v #xFF)))
          ((= o #x810) (host-ps1-gpu-record 0 v) (gp0-write *gpu* v) (gpu-drawing-time))
          ((= o #x814)
           (host-ps1-gpu-record 1 v)
           (when (< (logand (ash v -24) #x3F) 2) (setq *gpu-busy-until* (min *gpu-busy-until* *now*)))
           (when (= (logand (ash v -24) #x3F) 8) (video-rebase))
           (gp1-write *gpu* v)
           (when (= (logand (ash v -24) #x3F) 8) (video-schedule)))
          ((or (= o #x820) (= o #x824)) (mdec-write o v))
          ((and (>= o #xC00) (< o #x1000))
           (spu-write16 o (logand v #xFFFF)) (spu-write16 (+ o 2) (ash v -16)))
          (t nil)))
  nil)

(defun io-read16 (p)
  (declare (type u32 p))
  (when (= *io-trace* 1)
    (say 0 "io: r16 " (hex p 8) " pc " (hex (mips-pc *cpu*) 8)))
  (let ((o (logand (- p #x1F801000) #x1FFE)))
    (cond ((and (>= o #xC00) (< o #x1000)) (spu-read16 o))
          ((and (>= o #x800) (< o #x804))
           (if (= (logand o 3) 2)
               (logior (cdrom-read8 p) (ash (cdrom-read8 p) 8))
               (cdrom-read8 p)))
          (t (ldb (byte 16 (* 8 (logand p 2))) (io-read32 (logand p #xFFFFFFFC)))))))

(defun io-full-word-p (o)
  "the ports at O (the offset from 1F801000h) that take an 8- or 16-bit store as a full 32-bit write, the value in
   its byte lane ([PSXSPX] \"Unpredictable Things\", I/O Write Datasize: (w32)): memory control, RAM size, the
   interrupt controller, the DMA channels' address and control, DPCR and DICR, the timers"
  (declare (type u32 o))
  (or (< o #x24) (and (>= o #x60) (< o #x64)) (and (>= o #x70) (< o #x78))
      (and (>= o #x80) (< o #xF0) (/= (logand o #xC) 4)) (and (>= o #xF0) (< o #xF8))
      (and (>= o #x100) (< o #x12C))))

(defun io-write-narrow (p v bits)
  "an 8- or 16-bit store (BITS) of V at port P, as the ports take it: a (w32) port the whole word, V shifted to
   its lane; a DMA channel's LEN just the bytes stored. The bus passes the bytes stored: the rest of the CPU
   register, which the hardware puts on the bus too, is not modelled. -> nil when P is neither"
  (declare (type u32 p v) (type u8 bits))
  (let ((o (logand (- p #x1F801000) #x1FFF)) (a (logand p #xFFFFFFFC)) (sh (* 8 (logand p 3))))
    (cond ((io-full-word-p o) (io-write32 a (wrap 32 (ash v sh))) t)
          ((and (>= o #x80) (< o #xF0) (= (logand o #xC) 4))
           (io-write32 a (logior (logand (io-read32 a) (wrap 32 (lognot (ash (if (= bits 8) #xFF #xFFFF) sh))))
                                 (wrap 32 (ash v sh))))
           t)
          (t nil))))

(defun io-write16 (p v)
  (declare (type u32 p) (type u16 v))
  (when (= *io-trace* 1)
    (say 0 "io: w16 " (hex p 8) " " (hex v 4) " pc " (hex (mips-pc *cpu*) 8)))
  (let ((o (logand (- p #x1F801000) #x1FFE)))
    (cond ((and (>= o #xC00) (< o #x1000)) (spu-write16 o v))
          ((and (>= o #x800) (< o #x804)) (cdrom-write8 p (logand v #xFF)))
          ((and (>= o #x40) (< o #x50)) (sio-write o v))
          ((io-write-narrow p v 16))
          ((= (logand p 2) 0) (io-write32 p v))
          (t nil)))
  nil)

(defun io-read8 (p)
  (declare (type u32 p))
  (let* ((o (logand (- p #x1F801000) #x1FFF))
         (v (cond ((and (>= o #x800) (< o #x804)) (cdrom-read8 p))
                  ((and (>= o #xC00) (< o #x1000)) (ldb (byte 8 (* 8 (logand p 1))) (spu-read16 (logand o #x1FFE))))
                  ((and (>= o #x40) (< o #x50)) (ldb (byte 8 (* 8 (logand p 3))) (sio-read (logand o #x1FFC))))
                  (t (ldb (byte 8 (* 8 (logand p 3))) (io-read32 (logand p #xFFFFFFFC)))))))
    (when (= *io-trace* 1)
      (say 0 "io: r8 " (hex p 8) " -> " (hex v 2) " pc " (hex (mips-pc *cpu*) 8)))
    v))

(defun io-write8 (p v)
  (declare (type u32 p) (type u8 v))
  (when (= *io-trace* 1)
    (say 0 "io: w8 " (hex p 8) " " (hex v 2) " pc " (hex (mips-pc *cpu*) 8)))
  (let ((o (logand (- p #x1F801000) #x1FFF)))
    (cond ((and (>= o #x800) (< o #x804)) (cdrom-write8 p v))
          ((and (>= o #x40) (< o #x50)) (sio-write o v))
          ((and (>= o #xC00) (< o #x1000)) nil)
          ((io-write-narrow p v 8))
          ((= (logand p 3) 0) (io-write32 p v))
          (t nil)))
  nil)

;;; ---- the CPU's accesses -----------------------------------------------------------------------

(defun dma-wait ()
  "a CPU read of RAM or a port, or a fetch that misses the instruction cache, during a DMA burst: the clock moves to
   the burst's end and the transfer completes first ([PSXSPX] \"CPU Operation during DMA\": \"Any read access from
   RAM or I/O registers ... will stall the CPU until the DMA is finished\")"
  (when (> *dma-busy-until* *now*)
    (setq *now* *dma-busy-until*)
    (dma-event))
  nil)

(defun isolated-p ()
  (logbitp 16 (aref (mips-cop0 *cpu*) 12)))

(defun mips-bus-read32 (a)
  (declare (type u32 a))
  (if (>= a #xC0000000)
      (if (= a #xFFFE0130) *cache-ctl* (bus-error))
      (let ((p (logand a #x1FFFFFFF)))
        (when (or (< p #x800000) (and (>= p #x1F801000) (< p #x1F803000))) (dma-wait))
        (setq *data-cycles* (+ *data-cycles* (load-cycles p 4)))
        (cond ((< p #x800000) (ram-read32 (logand p #x1FFFFC)))
              ((and (>= p #x1F801000) (< p #x1F803000)) (io-read32 p))
              ((and (>= p #x1F800000) (< p #x1F800400) (< a #xA0000000)) (ram-read32 p))
              ((and (>= p #x1FC00000) (< p #x1FC80000)) (ram-read32 p))
              ((and (>= p #x1F000000) (< p #x1F800000)) #xFFFFFFFF)
              (t (bus-error))))))

;; an instruction fetch: the map of a 32-bit load without the scratchpad
;; and without the cache control register, and its bus error is IBE
(defun mips-bus-fetch32 (a)
  (declare (type u32 a))
  (if (>= a #xC0000000)
      (fetch-error)                                       ; KSEG2 *(unverified)*: nothing there is known to be code
      (let ((p (logand a #x1FFFFFFF)))
        (setq *fetch-cycles* (fetch-cycles a p))
        (when (> *fetch-cycles* 1) (dma-wait))             ; no cache hit: the fetch reads memory
        (setq *fetch-word* (cond ((< p #x800000) (ram-read32 (logand p #x1FFFFC)))
                                 ((and (>= p #x1F801000) (< p #x1F803000)) (io-read32 p))
                                 ((and (>= p #x1FC00000) (< p #x1FC80000)) (ram-read32 p))
                                 ((and (>= p #x1F000000) (< p #x1F800000)) #xFFFFFFFF)
                                 (t (fetch-error))))
        *fetch-word*)))

(defun mips-bus-read16 (a)
  (declare (type u32 a))
  (if (>= a #xC0000000)
      (bus-error)
      (let ((p (logand a #x1FFFFFFF)))
        (when (or (< p #x800000) (and (>= p #x1F801000) (< p #x1F803000))) (dma-wait))
        (setq *data-cycles* (+ *data-cycles* (load-cycles p 2)))
        (cond ((< p #x800000) (ram-read16 (logand p #x1FFFFE)))
              ((and (>= p #x1F801000) (< p #x1F803000)) (io-read16 p))
              ((and (>= p #x1F800000) (< p #x1F800400) (< a #xA0000000)) (ram-read16 p))
              ((and (>= p #x1FC00000) (< p #x1FC80000)) (ram-read16 p))
              ((and (>= p #x1F000000) (< p #x1F800000)) #xFFFF)
              (t (bus-error))))))

(defun mips-bus-read8 (a)
  (declare (type u32 a))
  (if (>= a #xC0000000)
      (bus-error)
      (let ((p (logand a #x1FFFFFFF)))
        (when (or (< p #x800000) (and (>= p #x1F801000) (< p #x1F803000))) (dma-wait))
        (setq *data-cycles* (+ *data-cycles* (load-cycles p 1)))
        (cond ((< p #x800000) (ram-read8 (logand p #x1FFFFF)))
              ((and (>= p #x1F801000) (< p #x1F803000)) (io-read8 p))
              ((and (>= p #x1F800000) (< p #x1F800400) (< a #xA0000000)) (ram-read8 p))
              ((and (>= p #x1FC00000) (< p #x1FC80000)) (ram-read8 p))
              ((and (>= p #x1F000000) (< p #x1F800000)) #xFF)
              (t (bus-error))))))

(defun mips-bus-write32 (a v)
  (declare (type u32 a v))
  (cond ((>= a #xC0000000)
         (if (= a #xFFFE0130) (setq *cache-ctl* v) (bus-error)))
        ((isolated-p) (when (< a #xA0000000) (r3k-icache-invalidate *itag* (logand a #x1FFFFFFF))))
        (t (let ((p (logand a #x1FFFFFFF)))
             (cond ((< p #x800000) (ram-write32 (logand p #x1FFFFC) v))
                   ((and (>= p #x1F801000) (< p #x1F803000)) (io-write32 p v))
                   ((and (>= p #x1F800000) (< p #x1F800400) (< a #xA0000000)) (ram-write32 p v))
                   ((and (>= p #x1F000000) (< p #x1F800000)) nil)
                   ((and (>= p #x1FC00000) (< p #x1FC80000)) nil)
                   (t (bus-error))))))
  nil)

(defun bus-store16 (a v)
  "the CPU's halfword V to A"
  (declare (type u32 a) (type u16 v))
  (cond ((>= a #xC0000000) (bus-error))
        ((isolated-p) (when (< a #xA0000000) (r3k-icache-invalidate *itag* (logand a #x1FFFFFFF))))
        (t (let ((p (logand a #x1FFFFFFF)))
             (cond ((< p #x800000) (ram-write16 (logand p #x1FFFFE) v))
                   ((and (>= p #x1F801000) (< p #x1F803000)) (io-write16 p v))
                   ((and (>= p #x1F800000) (< p #x1F800400) (< a #xA0000000)) (ram-write16 p v))
                   ((and (>= p #x1F000000) (< p #x1F800000)) nil)
                   ((and (>= p #x1FC00000) (< p #x1FC80000)) nil)
                   (t (bus-error))))))
  nil)

(defun bus-store8 (a v)
  "the CPU's byte V to A"
  (declare (type u32 a) (type u8 v))
  (cond ((>= a #xC0000000) (bus-error))
        ((isolated-p) (when (< a #xA0000000) (r3k-icache-invalidate *itag* (logand a #x1FFFFFFF))))
        (t (let ((p (logand a #x1FFFFFFF)))
             (cond ((< p #x800000) (ram-write8 (logand p #x1FFFFF) v))
                   ((and (>= p #x1F801000) (< p #x1F803000)) (io-write8 p v))
                   ((and (>= p #x1F800000) (< p #x1F800400) (< a #xA0000000)) (ram-write8 p v))
                   ((and (>= p #x1F000000) (< p #x1F800000)) nil)
                   ((and (>= p #x1FC00000) (< p #x1FC80000)) nil)
                   (t (bus-error))))))
  nil)

;; SB and SH give the bus the data lines (src/isa/mips/bus.lisp): the PS1
;; takes the halfword or byte of the access's lanes (little-endian)
(defun mips-bus-write16 (a lines)
  (declare (type u32 a lines))
  (bus-store16 a (ldb (byte 16 (* 8 (logand a 2))) lines)))

(defun mips-bus-write8 (a lines)
  (declare (type u32 a lines))
  (bus-store8 a (ldb (byte 8 (* 8 (logand a 3))) lines)))

;; the R3000A has no 64- or 128-bit accesses
(defun mips-bus-read64 (a) (declare (type u32 a) (ignore a)) (bus-error))
(defun mips-bus-read128 (a) (declare (type u32 a) (ignore a)) (bus-error))
(defun mips-bus-write64 (a v) (declare (type u32 a) (type u64 v) (ignore a v)) (bus-error) nil)
(defun mips-bus-write128 (a v) (declare (type u32 a) (type u128 v) (ignore a v)) (bus-error) nil)

;;; ---- the machine's reset ----------------------------------------------------------------------

(defun ps1-load-rom (i)
  "a BIOS image (512 KiB, command-line argument I) into the ROM; the HLE off -> 0 or an error"
  (declare (type u32 i))
  (arg-file-load (size i #x1FC00000 #x80000 #x80000) "bios" "the BIOS image"
    (setq *hle-on* 0)
    0))

(defun ps1-reset ()
  "power on: the CPU at the reset vector, the devices in their reset state"
  (r3000a-reset *cpu*)
  (r3k-icache-flush *itag*)
  (gpu-reset *gpu*)
  (setq *gpu-busy-until* 0 *gpu-work-seen* (gpu-work *gpu*))
  (setq *now* 0 *insns* 0 *vblanks* 0 *frames* 0 *ps1-stop* 0 *muldiv-free* 0 *gte-free* 0 *dma-busy-until* 0
        *i-stat* 0 *i-mask* 0 *irq-due* 0 *line* 0 *in-hblank* 0 *video-gclk* 2560 *video-base-gclk* 0
        *video-base-cycle* 0 *dpcr* #x07654321 *dicr* 0)
  (sched-reset)
  (dotimes (i 7) (setf (aref *dma-done-at* i) ev-never (aref *dma-chcr* i) 0))
  (rc-reset)
  (video-schedule)
  (cdrom-init)
  (spu-reset)
  (sio-reset)
  (pad-reset)
  (mdec-reset)
  nil)
