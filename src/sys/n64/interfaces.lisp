;;;; interfaces.lisp - the RCP's interfaces: the cartridge bus (PI), the PIF and its joybus (SI), the picture (VI), the sound (AI).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Each part begins with its registers and its sources; the PIF, which the SI
;;;; talks to, comes before the SI. The RCP's other parts: mi.lisp (the
;;;; interrupts), rdram.lisp (RI and RDRAM), sp.lisp and dp.lisp.

(in-package :sys.n64)

;;; ---- PI ---------------------------------------------------------------------------------------

;;;; The peripheral interface: the cartridge bus, its DMA both ways, its domains' timing, the IS-Viewer.
;;;;
;;;; From [AETHER64] src/interfaces/pi.c ([N64BREW] "Peripheral
;;;; Interface"). At 0460_0000h:
;;;;
;;;;   00h PI_DRAM_ADDR   the RDRAM address of a DMA
;;;;   04h PI_CART_ADDR   its cartridge bus address
;;;;   08h PI_RD_LEN      written: a DMA RDRAM -> cartridge of (len + 1) bytes
;;;;   0Ch PI_WR_LEN      written: a DMA cartridge -> RDRAM of (len + 1) bytes
;;;;   10h PI_STATUS      read: DMA busy (0), IO busy (1), error (2),
;;;;                      interrupt (3); written: bit 0 resets (aborts the
;;;;                      DMA), bit 1 acknowledges the interrupt
;;;;   14h-20h, 24h-30h   domains 1 and 2: latency, pulse width, page size,
;;;;                      release
;;;;
;;;; The cartridge bus is 16 bits at the RCP's 62.5 MHz: each halfword
;;;; costs (PWD + 1) + (RLS + 1) RCP cycles, plus (LAT + 1) for each page of
;;;; 2^(PGS + 2) bytes; a transfer also takes 34 PClocks to start and 42
;;;; for each block it delivers ([AETHER64]'s fit to hardware). The data
;;;; is copied at once, the end (the PI interrupt) comes after that time
;;;; (a gap: RDRAM filling block by block over that time is not described;
;;;; a reader that looks before the end sees all of it).
;;;;
;;;; Cartridge -> RDRAM goes in blocks of at most 128 bytes, each ending on
;;;; an 8-byte RDRAM boundary and never crossing a 2 KiB RDRAM row, and is
;;;; stored in pairs. What software sees: a destination not a multiple of
;;;; 8 makes the first block that much shorter (the bytes fetched for the
;;;; gap are dropped); an odd length rounds up to even except in a first
;;;; block shorter than 127 bytes; the address registers end past the last
;;;; block (RDRAM rounded up to 8); PI_WR_LEN reads 127 less the last
;;;; block's misalignment. RDRAM -> cartridge reaches only the save chip
;;;; (cart.lisp); to ROM it is dropped.
;;;;
;;;; The CPU's own accesses to the cartridge's space (0500_0000h up, except
;;;; the PIF's) come here as words (bus.lisp): the ROM (its image at
;;;; +ROM-BASE+), the save chip at 0800_0000h, the IS-Viewer 64's debug
;;;; port at 13FF_0000h (homebrew and test programs print through it: a
;;;; magic word at +0 read back, the text at +20h, its length written to
;;;; +14h prints it), else open bus: the address's low half on both halves.
;;;; A CPU write to the bus is slow: the PI latches the word and is IO busy
;;;; for about 200 PClocks; a read in that time ends the write and returns
;;;; the latch; a write in that time is dropped. The end of such a write
;;;; raises the PI interrupt as a DMA's end does (libdragon waits for it).
;;;;
;;;; LLE only: open bus (in HLE an empty address reads 0) and the bus
;;;; write's latch and IO busy (in HLE a write to ROM is dropped and
;;;; raises nothing): only test programs look at them.

(defconstant +isv-base+ #x13FF0000)     ; the IS-Viewer's window
(defconstant +isv-mem+ #x05450000)      ; its 4 KiB (machine-private guest memory)
(defconstant +pi-io-cycles+ 200)
(defconstant +pi-dma-setup+ 34)
(defconstant +pi-dma-block+ 42)

(declaim (type u32 *pi-dram* *pi-cart* *pi-rd-len* *pi-wr-len* *pi-status* *pi-latch*)
         (type u64 *pi-io-until*)
         (type (simple-array (unsigned-byte 8) (8)) *pi-timing*))
(defparameter *pi-dram* 0)
(defparameter *pi-cart* 0)
(defparameter *pi-rd-len* 0)
(defparameter *pi-wr-len* #x7F)
(defparameter *pi-status* 0)
(defparameter *pi-latch* 0)            ; the last word a CPU write drove on the bus
(defparameter *pi-io-until* 0)         ; that write is going out until this cycle
;; LAT PWD PGS RLS of domain 1, then of domain 2
(defparameter *pi-timing* (make-array 8 :element-type '(unsigned-byte 8) :initial-element 0))

(defun pi-reset ()
  (setq *pi-dram* 0 *pi-cart* 0 *pi-rd-len* 0 *pi-wr-len* #x7F *pi-status* 0 *pi-latch* 0 *pi-io-until* 0)
  (dotimes (i 8) (setf (aref *pi-timing* i) 0))
  (guest-zero +isv-mem+ #x1000)
  (flash-reset))

(defun open-bus (p)
  "what an address with nothing attached reads: its low half on both halves"
  (declare (type u32 p))
  ;; LLE: open bus (no game reads where nothing is)
  (build-case (:hle 0) (t (wrap 32 (logior (logand p #xFFFF) (ash p 16))))))

(defun in-rom-p (p) (declare (type u32 p)) (and (>= p +rom-base+) (< p #x1FC00000)))
(defun in-save-p (p) (declare (type u32 p)) (and (>= p #x08000000) (< p +rom-base+)))
(defun in-isv-p (p) (declare (type u32 p)) (and (>= p +isv-base+) (< p (+ +isv-base+ #x1000))))

(defun pi-io-busy-p () (< *now* *pi-io-until*))

(defun isv-write (off v mask)
  (declare (type u32 off v mask))
  (let ((a (+ +isv-mem+ (logand off #xFFC))))
    (mem-write 32 a (logior (logand (mem-read 32 a) (lognot mask)) (logand v mask)))
    (when (= (logand off #xFFC) #x14)
      (host-write-bytes (+ +isv-mem+ #x20) (min (mem-read 32 a) (- #x1000 #x20)))))
  nil)

(defun pi-cart-read (p)
  "the CPU's read of the cartridge's word at P"
  (declare (type u32 p))
  (cond ((in-isv-p p) (mem-read 32 (+ +isv-mem+ (logand (- p +isv-base+) #xFFC))))
        ((pi-io-busy-p) (setq *pi-io-until* 0) *pi-latch*)
        ((and (in-rom-p p) (< (- p +rom-base+) *rom-size*) (>= (- *rom-size* (- p +rom-base+)) 4))
         (mem-read 32 p))
        ((in-save-p p) (flash-read32 (- p #x08000000)))
        (t (open-bus p))))

(defun pi-cart-write (p v mask)
  (declare (type u32 p v mask))
  (cond ((in-isv-p p) (isv-write (- p +isv-base+) v mask))
        ((in-save-p p) (flash-write32 (- p #x08000000) v))
        ((pi-io-busy-p) nil)              ; a write during a write is dropped
        (t
         ;; LLE: the bus write's latch and IO busy (nothing is writable there; only test programs read it back)
         (build-case
           (:hle nil)
           (t (setq *pi-latch* (logior (logand *pi-latch* (lognot mask)) (logand v mask))
                    *pi-io-until* (+ *now* +pi-io-cycles+))
              (sched-in ev-pi-io +pi-io-cycles+)))))
  nil)

(defun cart-byte (a)
  "the cartridge's byte at bus address A, as a DMA fetches it"
  (declare (type u32 a))
  (if (and (in-rom-p a) (< (- a +rom-base+) *rom-size*))
      (mem-read 8 a)
      (logand (ash (open-bus (logand a #xFFFFFFFC)) (- (* 8 (- 3 (logand a 3))))) #xFF)))

(defun pi-dma-cycles (cart len blocks)
  "a DMA's duration in PClocks"
  (declare (type u32 cart len blocks))
  (let* ((d (if (or (and (>= cart #x05000000) (< cart #x06000000)) (in-save-p cart)) 4 0))
         (page (ash 1 (+ (aref *pi-timing* (+ d 2)) 2)))
         (pages (ceiling len page))
         (halfwords (ash (+ len 1) -1))
         (rcp (+ (* pages (+ (aref *pi-timing* d) 1))
                 (* halfwords (+ (aref *pi-timing* (+ d 1)) 1 (aref *pi-timing* (+ d 3)) 1)))))
    (declare (type u64 page pages halfwords rcp))
    (+ +pi-dma-setup+ (* blocks +pi-dma-block+) (floor (* rcp 3) 2))))

(defun pi-dma-to-rdram (len)
  "cartridge -> RDRAM, LEN bytes, block by block as the PI delivers them -> the blocks"
  (declare (type u32 len))
  (let ((dram (logand *pi-dram* #x00FFFFFE)) (cart (logand *pi-cart* #xFFFFFFFE)))
    (declare (type u32 dram cart))
    (let ((remaining len) (max-block 128) (blocks 0) (first 1))
      (declare (type (signed-byte 32) remaining max-block) (type u32 blocks) (type u8 first))
      (loop while (> remaining 0) do
        (let* ((gap (logand dram 7)) (row-left (- #x800 (logand dram #x7FF)))
               (fetched (min remaining (min (- max-block gap) row-left)))
               (pairs (logand (+ fetched 1) -2))          ; fetched in halfwords
               (stored (- fetched gap)))                  ; the last GAP bytes are dropped
          (declare (type (signed-byte 32) gap row-left fetched pairs stored))
          (unless (and (= first 1) (< fetched (- 127 gap)))
            (setq stored (logand (+ stored 1) -2)))       ; whole pairs
          (dotimes (i stored)
            (when (< dram *rdram-size*) (mem-write 8 dram (cart-byte (+ cart i))) (code-write dram))
            (setq dram (+ dram 1)))
          (setq cart (wrap 32 (+ cart pairs)) remaining (- remaining pairs)
                dram (logand (+ dram 7) #xFFFFFFF8)
                *pi-wr-len* (if (<= fetched 8) (- 127 gap) 127)
                first 0 max-block (if (< row-left 8) (- 128 gap) 128) blocks (+ blocks 1))))
      (setq *pi-dram* (logand dram #x00FFFFFF) *pi-cart* cart)
      blocks)))

(defun pi-start-dma (to-rdram len-reg)
  (declare (type u8 to-rdram) (type u32 len-reg))
  (if (logbitp 0 *pi-status*)
      (progn (say 2 "pi: a DMA started while busy, ignored")
             (setq *pi-status* (logior *pi-status* 4)))
      (let ((len (+ (logand len-reg #x00FFFFFF) 1))
            (dram (logand *pi-dram* #x00FFFFFE)) (cart (logand *pi-cart* #xFFFFFFFE)))
        (declare (type u32 len dram cart))
        (cond ((and (= to-rdram 1) (not (in-save-p cart)))
               (let ((blocks (pi-dma-to-rdram len)))
                 (setq *pi-status* (logior *pi-status* 1))
                 (sched-in ev-pi-dma (pi-dma-cycles cart len blocks))))
              (t
               (when (and (in-save-p cart) (<= (+ dram len) *rdram-size*))
                 (if (= to-rdram 1)
                     (flash-dma-read (- cart #x08000000) dram len)
                     (flash-dma-write (- cart #x08000000) dram len)))
               (setq *pi-dram* (logand (logand (+ dram len 7) #xFFFFFFF8) #x00FFFFFF)
                     *pi-cart* (logand (+ cart len 1) #xFFFFFFFE))
               (when (= to-rdram 1) (setq *pi-wr-len* #x7F))
               (setq *pi-status* (logior *pi-status* 1))
               (sched-in ev-pi-dma (pi-dma-cycles cart len 1))))))
  nil)

(defun pi-io-event ()
  "a bus write went out"
  (mi-raise +mi-pi+))

(defun pi-dma-event ()
  (setq *pi-status* (logand *pi-status* (lognot 3)))
  (mi-raise +mi-pi+))

(defun pi-read (p)
  (declare (type u32 p))
  (let ((i (ash (logand p #x3F) -2)))
    (cond ((= i 0) *pi-dram*)
          ((= i 1) *pi-cart*)
          ((= i 2) #x7F)
          ((= i 3) (logand *pi-wr-len* #x7F))
          ((= i 4) (logior *pi-status* (if (logbitp +mi-pi+ *mi-intr*) 8 0) (if (pi-io-busy-p) 2 0)))
          ((<= i 12) (aref *pi-timing* (+ (if (>= i 9) 4 0) (mod (- i 5) 4))))
          (t 0))))

(defun pi-write (p v)
  (declare (type u32 p v))
  (let ((i (ash (logand p #x3F) -2)))
    (cond ((= i 0) (setq *pi-dram* (logand v #x00FFFFFE)))
          ((= i 1) (setq *pi-cart* (logand v #xFFFFFFFE)))
          ((= i 2) (setq *pi-rd-len* v) (pi-start-dma 0 v))
          ((= i 3) (setq *pi-wr-len* v) (pi-start-dma 1 v))
          ((= i 4)
           (when (logbitp 0 v)            ; reset: abort the DMA
             (sched-cancel ev-pi-dma)
             (setq *pi-status* 0))
           (when (logbitp 1 v) (mi-clear +mi-pi+)))
          ((<= i 12)
           (let ((k (mod (- i 5) 4)))
             (setf (aref *pi-timing* (+ (if (>= i 9) 4 0) k))
                   (logand v (case k (0 #xFF) (1 #xFF) (2 #x0F) (t #x03))))))
          (t nil)))
  nil)

;;; ---- PIF --------------------------------------------------------------------------------------

;;;; The PIF: its RAM, the joybus (controllers, Controller and Rumble Paks, the EEPROM), the CIC's challenge.
;;;;
;;;; From [AETHER64] src/interfaces/pif.c and src/core/n64.c ([N64BREW]
;;;; "PIF-NUS", "Joybus Protocol", "Controller Pak", "Rumble Pak").
;;;;
;;;; The PIF's boot ROM (1FC0_0000h, 7C0h bytes: zero unless the user gives
;;;; one, --pif) and its 64 bytes of RAM (1FC0_07C0h) are in the core's guest
;;;; memory at their physical addresses. The RAM is the joybus's command
;;;; buffer; byte 63 is the PIF's control byte. When an SI DMA writes it
;;;; (the SI, below) with bit 0 set, the rest is a command block, and the PIF
;;;; runs it again at every read back (libultra writes its "read the pads"
;;;; block once and then only reads). The block is, channel by channel
;;;; (0-3 the controller ports, 4 the cartridge's EEPROM):
;;;;
;;;;   [tx length] [rx length] [tx bytes ...] [rx bytes ...]
;;;;
;;;; with tx length 00h (skip to the next channel), FDh (a channel reset,
;;;; skipped), FEh (the end) and FFh (padding). A device that does not
;;;; answer sets bit 7 of the rx length byte. Bit 1 of the control byte is
;;;; the CIC-NUS-6105's challenge (30 nibbles before the control byte
;;;; replaced by the answer; only that CIC answers); bit 3 says boot ended.
;;;;
;;;; Controller commands: 00h and FFh (info, reset: type 0005h and the
;;;; accessory's status: 01h present, 02h absent, 03h newly inserted until
;;;; asked, plus 04h after a bad address checksum), 01h (the buttons and
;;;; the stick), 02h and 03h (read and write 32 bytes of the accessory at a
;;;; 16-bit address whose low 5 bits are a checksum of the rest, the data
;;;; followed by its CRC-8, inverted when nothing answers). A Controller
;;;; Pak is 32 KiB of SRAM at 0; a Rumble Pak identifies itself at 8000h
;;;; (80h after 80h was written there) and drives its motor from C000h.
;;;; EEPROM commands: 00h and FFh (info: 0080h 4 Kbit, 00C0h 16 Kbit), 04h
;;;; and 05h (read and write an 8-byte block; a 4 Kbit part ignores the
;;;; block number's top two bits). There is no real-time clock (none in
;;;; [AETHER64]).
;;;;
;;;; The pads: port N's buttons and stick are taken from the platform
;;;; (HOST-HID-SAMPLE, N64-PAD) at each vertical blank (pad-update):
;;;; A cross, B square, Z L2 or R2, START start, the D-pad, L L1, R R1, the
;;;; C buttons the right stick (and C-up triangle, C-down circle), the
;;;; stick the left stick (+-80). Port 0 has a Controller Pak in it
;;;; (blank), as [AETHER64]'s machine starts.
;;;;
;;;; LLE only: nothing.

(defconstant +pif-rom+ #x1FC00000)
(defconstant +pif-ram+ #x1FC007C0)
(defconstant +pif-rom-size+ #x7C0)
(defconstant +eeprom-mem+ #x05421000)   ; 2 KiB (machine-private guest memory)
(defconstant +mempak-mem+ #x05430000)   ; 4 x 32 KiB
(defconstant +mempak-size+ #x8000)

(defconstant pak-none 0)
(defconstant pak-memory 1)
(defconstant pak-rumble 2)

(declaim (type (simple-array (unsigned-byte 8) (4)) *pad-on* *pak* *pak-seen* *pak-addr-error* *rumble-on*
               *rumble* *mempak-dirty*)
         (type (simple-array (unsigned-byte 16) (4)) *pad-buttons*)
         (type (simple-array (signed-byte 8) (4)) *pad-x* *pad-y*)
         (type u32 *eeprom-size*) (type u8 *eeprom-dirty* *joybus-armed*))
(defparameter *pad-on* (make-array 4 :element-type '(unsigned-byte 8) :initial-contents '(1 0 0 0)))
(defparameter *pad-buttons* (make-array 4 :element-type '(unsigned-byte 16) :initial-element 0))
(defparameter *pad-x* (make-array 4 :element-type '(signed-byte 8) :initial-element 0))
(defparameter *pad-y* (make-array 4 :element-type '(signed-byte 8) :initial-element 0))
(defparameter *pak* (make-array 4 :element-type '(unsigned-byte 8) :initial-contents '(1 0 0 0)))
(defparameter *pak-seen* (make-array 4 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *pak-addr-error* (make-array 4 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *rumble-on* (make-array 4 :element-type '(unsigned-byte 8) :initial-element 0))   ; identified
(defparameter *rumble* (make-array 4 :element-type '(unsigned-byte 8) :initial-element 0))      ; motor running
(defparameter *mempak-dirty* (make-array 4 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *eeprom-size* 512)       ; 0 (none), 512 (4 Kbit), 2048 (16 Kbit)
(defparameter *eeprom-dirty* 0)
(defparameter *joybus-armed* 0)        ; a command block is in place: run it at every read

(defmacro pif-ram (i) `(mem-read 8 (+ +pif-ram+ ,i)))
(defmacro set-pif-ram (i v) `(mem-write 8 (+ +pif-ram+ ,i) ,v))

(defun pif-reset ()
  "the PIF's RAM cleared; the pads, their paks and the EEPROM stay"
  (guest-zero +pif-ram+ 64)
  (setq *joybus-armed* 0)
  nil)

(defun pif-set-pak (port pak)
  "PAK in PORT's accessory slot: the next status says it is newly inserted"
  (declare (type u8 port pak))
  (setf (aref *pak* (logand port 3)) pak (aref *pak-seen* (logand port 3)) 0
        (aref *rumble-on* (logand port 3)) 0 (aref *rumble* (logand port 3)) 0)
  nil)

(defun mempak-format (port)
  "a blank Controller Pak in PORT: the ID sector (four copies), the page table and its backup"
  (declare (type u8 port))
  (let* ((top *stage-top*) (m (+ +mempak-mem+ (* port +mempak-size+))) (id (stage-alloc 32)) (sum 0) (sum8 0))
    (declare (type u32 top m id sum) (type u8 sum8))
    (guest-zero m +mempak-size+)
    ;; the ID sector: a serial number, device ID 1, one bank, two checksums of its first 14 halfwords
    (guest-zero id 32)
    (put-literal id "XSPE N64 CONTROLLER PAK")
    (mem-write 8 (+ id 25) 1)
    (mem-write 8 (+ id 26) 1)
    (dotimes (i 14) (setq sum (logand (+ sum (mem-read 16 (+ id (* 2 i)))) #xFFFF)))
    (mem-write 16 (+ id 28) sum)
    (mem-write 16 (+ id 30) (logand (- #xFFF2 sum) #xFFFF))
    (dotimes (k 4)                      ; at 20h, 60h, 80h, C0h
      (guest-move (+ m (case k (0 #x20) (1 #x60) (2 #x80) (t #xC0))) id 32))
    (setq *stage-top* top)
    ;; the page table at page 1, its backup at page 2: pages 0-4 reserved, the rest free (0003h);
    ;; the first entry holds the sum of the others
    (loop for p from 5 below 128 do
      (mem-write 8 (+ m #x100 (* 2 p) 1) 3)
      (setq sum8 (logand (+ sum8 3) #xFF)))
    (mem-write 8 (+ m #x101) sum8)
    (guest-move (+ m #x200) (+ m #x100) #x100))
  nil)

(defun pif-read (p)
  (declare (type u32 p))
  (let ((o (- p +pif-rom+)))
    (if (< o +pif-rom-size+)
        (mem-read 32 p)
        (mem-read 32 (+ +pif-ram+ (logand (- o +pif-rom-size+) #x3C))))))

(defun pif-write (p v mask)
  (declare (type u32 p v mask))
  (let ((o (- p +pif-rom+)))
    (unless (< o +pif-rom-size+)       ; the ROM
      (let ((a (+ +pif-ram+ (logand (- o +pif-rom-size+) #x3C))))
        (mem-write 32 a (logior (logand (mem-read 32 a) (lognot mask)) (logand v mask))))))
  nil)

;;; ---- the accessories -----------------------------------------------------------------------------

(declaim (type (simple-array (unsigned-byte 8) (11)) *addr-bit-value*))
(defparameter *addr-bit-value*
  (make-array 11 :element-type '(unsigned-byte 8)
                 :initial-contents '(#x15 #x1F #x0B #x16 #x19 #x07 #x0E #x1C #x0D #x1A #x01)))

(defun addr-checksum (addr)
  "the 5-bit checksum of an accessory address: each of bits 15..5 adds its own value"
  (declare (type u16 addr))
  (let ((sum 0))
    (declare (type u8 sum))
    (dotimes (k 11)
      (when (logbitp (+ k 5) addr) (setq sum (logxor sum (aref *addr-bit-value* k)))))
    sum))

(defun data-crc (ea)
  "the CRC-8 of the 32 guest bytes at EA: polynomial 85h, MSB first, from 0"
  (declare (type u32 ea))
  (let ((crc 0))
    (declare (type u8 crc))
    (dotimes (i 32)
      (setq crc (logxor crc (mem-read 8 (+ ea i))))
      (dotimes (b 8)
        (setq crc (if (logbitp 7 crc) (logxor (logand (ash crc 1) #xFF) #x85) (logand (ash crc 1) #xFF)))))
    crc))

(defun pak-for (port addr)
  "the accessory an access sees: none until the console asked for status since it went in, none for a bad checksum"
  (declare (type u8 port) (type u16 addr))
  (if (/= (logand addr #x1F) (addr-checksum (logand addr #xFFE0)))
      (progn (setf (aref *pak-addr-error* port) 1) pak-none)
      (if (= (aref *pak-seen* port) 1) (aref *pak* port) pak-none)))

(defun pak-read (port addr out)
  "32 bytes of PORT's accessory at ADDR, and their CRC, to guest OUT"
  (declare (type u8 port) (type u16 addr) (type u32 out))
  (let ((pak (pak-for port addr)) (a (logand addr #xFFE0)))
    (guest-zero out 32)
    (cond ((and (= pak pak-memory) (< a +mempak-size+))
           (guest-move out (+ +mempak-mem+ (* port +mempak-size+) a) 32))
          ((and (= pak pak-rumble) (>= a #x8000))
           (let ((b (if (< a #xC000) (if (= (aref *rumble-on* port) 1) #x80 0) (aref *rumble* port))))
             (dotimes (i 32) (mem-write 8 (+ out i) b)))))
    (mem-write 8 (+ out 32) (logxor (data-crc out) (if (= pak pak-none) #xFF 0))))
  nil)

(defun pak-write (port addr data)
  "32 guest bytes at DATA to PORT's accessory at ADDR -> the CRC to answer"
  (declare (type u8 port) (type u16 addr) (type u32 data))
  (let ((pak (pak-for port addr)) (a (logand addr #xFFE0)))
    (cond ((and (= pak pak-memory) (< a +mempak-size+))
           (guest-move (+ +mempak-mem+ (* port +mempak-size+) a) data 32)
           (setf (aref *mempak-dirty* port) 1))
          ((and (= pak pak-rumble) (>= a #xC000))
           (setf (aref *rumble* port) (logand (mem-read 8 (+ data 31)) 1)))
          ((and (= pak pak-rumble) (>= a #x8000))
           (setf (aref *rumble-on* port) (if (= (mem-read 8 (+ data 31)) #x80) 1 0))))
    (logxor (data-crc data) (if (= pak pak-none) #xFF 0))))

;;; ---- the joybus ----------------------------------------------------------------------------------

(defun controller-command (port tx txn rx rxn)
  "a controller command at guest TX (TXN bytes), its answer to RX (RXN bytes) -> 1, or 0 when nothing answers"
  (declare (type u8 port) (type u32 tx txn rx rxn))
  (if (or (= (aref *pad-on* port) 0) (= txn 0))
      0
      (let ((cmd (mem-read 8 tx)))
        (cond ((or (= cmd #x00) (= cmd #xFF))           ; info, reset
               (if (< rxn 3)
                   0
                   (let ((status (cond ((= (aref *pak* port) pak-none) 2)
                                       ((= (aref *pak-seen* port) 1) 1)
                                       (t 3))))
                     (when (= (aref *pak-addr-error* port) 1) (setq status (logior status 4)))
                     (setf (aref *pak-seen* port) 1 (aref *pak-addr-error* port) 0)
                     (when (= cmd #xFF) (setf (aref *pad-x* port) 0 (aref *pad-y* port) 0))
                     (mem-write 8 rx 5) (mem-write 8 (+ rx 1) 0) (mem-write 8 (+ rx 2) status)
                     1)))
              ((= cmd #x01)                             ; the buttons and the stick
               (if (< rxn 4)
                   0
                   (progn
                     (mem-write 16 rx (aref *pad-buttons* port))
                     (mem-write 8 (+ rx 2) (logand (aref *pad-x* port) #xFF))
                     (mem-write 8 (+ rx 3) (logand (aref *pad-y* port) #xFF))
                     1)))
              ((= cmd #x02)                             ; read the accessory
               (if (or (< txn 3) (< rxn 33))
                   0
                   (progn (pak-read port (mem-read 16 (+ tx 1)) rx) 1)))
              ((= cmd #x03)                             ; write the accessory
               (if (or (< txn 35) (< rxn 1))
                   0
                   (progn (mem-write 8 rx (pak-write port (mem-read 16 (+ tx 1)) (+ tx 3))) 1)))
              (t (say 2 "pif: unknown controller command " (hex cmd 2)) 0)))))

(defun eeprom-command (tx txn rx rxn)
  "a command to the cartridge's EEPROM (channel 4) -> 1, or 0 when nothing answers"
  (declare (type u32 tx txn rx rxn))
  (if (or (= *eeprom-size* 0) (= txn 0))
      0
      (let ((cmd (mem-read 8 tx)) (blocks (ash *eeprom-size* -3)))
        (cond ((or (= cmd #x00) (= cmd #xFF))
               (if (< rxn 3)
                   0
                   (progn (mem-write 8 rx 0) (mem-write 8 (+ rx 1) (if (= *eeprom-size* 2048) #xC0 #x80))
                          (mem-write 8 (+ rx 2) 0)              ; not busy: writes complete at once
                          1)))
              ((= cmd #x04)
               (if (or (< txn 2) (< rxn 8))
                   0
                   (progn (guest-move rx (+ +eeprom-mem+ (* 8 (mod (mem-read 8 (+ tx 1)) blocks))) 8) 1)))
              ((= cmd #x05)
               (if (or (< txn 10) (< rxn 1))
                   0
                   (progn (guest-move (+ +eeprom-mem+ (* 8 (mod (mem-read 8 (+ tx 1)) blocks))) (+ tx 2) 8)
                          (setq *eeprom-dirty* 1)
                          (mem-write 8 rx 0)
                          1)))
              (t (say 2 "pif: unknown cartridge command " (hex cmd 2)) 0)))))

(defun run-joybus ()
  "the command block in PIF RAM, channel by channel"
  (let ((channel 0) (i 0) (done 0))
    (declare (type u32 channel i) (type u8 done))
    (loop while (and (= done 0) (< i 63) (< channel 5)) do
      (let ((txl (pif-ram i)))
        (cond ((= txl #xFE) (setq done 1))
              ((or (= txl #xFF) (= txl #xFD)) (setq i (+ i 1)))
              ((= txl 0) (setq channel (+ channel 1) i (+ i 1)))
              ((>= (+ i 1) 63) (setq done 1))
              (t
               (set-pif-ram (+ i 1) (logand (pif-ram (+ i 1)) #x3F))     ; the last run's error bits
               (let* ((txn (logand txl #x3F)) (rxn (pif-ram (+ i 1))))
                 (if (> (+ i 2 txn rxn) 63)
                     (setq done 1)
                     (let* ((tx (+ +pif-ram+ i 2)) (rx (+ tx txn))
                            (ok (if (< channel 4)
                                    (controller-command channel tx txn rx rxn)
                                    (eeprom-command tx txn rx rxn))))
                       (when (= ok 0) (set-pif-ram (+ i 1) (logior (pif-ram (+ i 1)) #x80)))
                       (setq i (+ i 2 txn rxn) channel (+ channel 1)))))))))
    nil))

(defun pif-poll ()
  "PIF RAM is about to be read back: the command block runs, if one is in place"
  (when (= *joybus-armed* 1) (run-joybus))
  nil)

;;; ---- the CIC-NUS-6105's challenge ---------------------------------------------------------------

;; [AETHER64] pif.c: the 6105 answers a nibble at a time, each the key
;; plus five times the nibble asked, then the next key from one of two
;; tables, which one depending on the answer too (X-Scale's algorithm, from
;; the chip). Banjo-Tooie asks, and shows nothing if the answer differs.
(declaim (type (simple-array (unsigned-byte 8) (32)) *cic-lut*))
(defparameter *cic-lut*
  (make-array 32 :element-type '(unsigned-byte 8)
                 :initial-contents '(#x4 #x7 #xA #x7 #xE #x5 #xE #x1 #xC #xF #x8 #xF #x6 #x3 #x6 #x9
                                     #x4 #x1 #xA #x7 #xE #x5 #xE #x1 #xC #x9 #x8 #x5 #x6 #x3 #xC #x9)))

(defun cic-challenge ()
  "the 30 nibbles at PIF RAM 30h-3Eh replaced by the 6105's answer; 2Eh and 2Fh cleared"
  (let ((lut 0) (key #xB))
    (declare (type u32 lut key))
    (dotimes (i 30)
      (let* ((byte (pif-ram (+ #x30 (ash i -1))))
             (asked (if (= (logand i 1) 0) (ash byte -4) (logand byte #xF)))
             (a (logand (+ key (* 5 asked)) #xF))
             (sign (ash a -3))
             (mag (logand (if (= sign 1) (lognot a) a) 7))
             (next (if (= (mod mag 3) 1) sign (- 1 sign))))
        (declare (type u32 byte asked a sign mag next))
        (set-pif-ram (+ #x30 (ash i -1))
                     (if (= (logand i 1) 0) (logior (logand byte #x0F) (ash a 4)) (logior (logand byte #xF0) a)))
        (setq key (aref *cic-lut* (+ lut a)))
        (when (and (= lut 16) (or (= a 1) (= a 9))) (setq next 1))
        (when (and (= lut 16) (or (= a #xB) (= a #xE))) (setq next 0))
        (setq lut (if (= next 1) 16 0))))
    (set-pif-ram #x2E 0)
    (set-pif-ram #x2F 0))
  nil)

(defun pif-process ()
  "PIF RAM was written (an SI DMA): act on the control byte"
  (let ((ctrl (pif-ram 63)))
    (when (logbitp 0 ctrl)
      (setq *joybus-armed* 1 ctrl (logand ctrl #xFE))
      (set-pif-ram 63 ctrl))
    (when (logbitp 1 ctrl)
      (if (= *cic* +cic-6105+)
          (cic-challenge)
          (say 1 "pif: a CIC challenge to a CIC that is not a 6105"))
      ;; PIF RAM now holds the answer, not a command block
      (setq *joybus-armed* 0 ctrl 0)
      (set-pif-ram 63 0))
    (when (logbitp 3 ctrl)                 ; IPL3: boot has ended (stops the lockout timer)
      (set-pif-ram 63 (logand ctrl #xF7))))
  nil)

;;; ---- the pads from the platform ------------------------------------------------------------------

(defun stick (v)
  "a platform axis (0..255, centre 80h) as the N64 stick's (+-80)"
  (declare (type u32 v))
  (let ((c (- (logand v #xFF) 128)))
    (declare (type (signed-byte 32) c))
    (max -80 (min 80 (truncate (* c 80) 127)))))

;; the N64 controller's controls (bits 15..0: A B Z Start Up Down Left Right _ _ L R C-up C-down C-left C-right;
;; control stick sx/sy 0..255) solved onto *HID-CONTROLS* (src/lib/hid.lisp)
(defhid-pad n64-pad
  (a       :button :place (30 10)   :bit 15)
  (b       :button :place (20 0)    :bit 14)
  (z       :button :place (-30 -40) :bit 13)
  (start   :button :place (0 -5)    :bit 12 :role :start)
  (up      :button :place (-30 -10) :bit 11)
  (down    :button :place (-30 10)  :bit 10)
  (left    :button :place (-40 0)   :bit 9)
  (right   :button :place (-20 0)   :bit 8)
  (l       :button :place (-30 -30) :bit 5)
  (r       :button :place (30 -30)  :bit 4)
  (c-up    :button :place (15 10)   :bit 3)
  (c-down  :button :place (15 30)   :bit 2)
  (c-left  :button :place (5 20)    :bit 1)
  (c-right :button :place (25 20)   :bit 0)
  (sx      :axis   :axis :x :place (-15 20) :form :u8)
  (sy      :axis   :axis :y :place (-15 20) :form :u8))

(defun pad-update ()
  "the four ports' buttons and sticks from the abstract HID state, at a vertical blank"
  (kit-touch-poll)
  (dotimes (port 4)
    (let ((s (host-hid-sample port)))
      (declare (type u64 s))
      (if (not (logbitp 32 s))
          (setf (aref *pad-on* port) 0 (aref *pad-buttons* port) 0 (aref *pad-x* port) 0 (aref *pad-y* port) 0)
          (let ((btn (hid-pad-buttons n64-pad s port)))
            (declare (type u32 btn))
            ;; Touch overlay convenience on port 0: B (circle) also fires N64 B, Y (triangle)/Select (-) fire N64 Z.
            (when (and (= port 0) (= (kit-touch-visible-p) 1))
              (let ((tb (kit-touch-pad-bits)))
                (declare (type u64 tb))
                (when (logbitp 13 tb) (setq btn (logior btn (ash 1 14))))
                (when (or (logbitp 12 tb) (logbitp 0 tb)) (setq btn (logior btn (ash 1 13))))))
            (setf (aref *pad-on* port) 1
                  (aref *pad-buttons* port) btn
                  (aref *pad-x* port) (stick (hid-pad-axis n64-pad sx port s))
                  (aref *pad-y* port) (- (stick (hid-pad-axis n64-pad sy port s))))))))
  nil)

;;; ---- SI ---------------------------------------------------------------------------------------

;;;; The serial interface: 64-byte DMA between RDRAM and the PIF's RAM.
;;;;
;;;; From [AETHER64] src/interfaces/si.c ([N64BREW] "Serial Interface"). At
;;;; 0480_0000h:
;;;;
;;;;   00h SI_DRAM_ADDR     the RDRAM address of a DMA
;;;;   04h SI_PIF_AD_RD64B  written: a DMA of PIF RAM's 64 bytes to RDRAM
;;;;                        (the PIF runs its command block first, above)
;;;;   08h SI_PIF_AD_WR4B   written: a 4-byte write to PIF RAM
;;;;   10h SI_PIF_AD_WR64B  written: a DMA of 64 bytes from RDRAM to PIF RAM
;;;;                        (then the PIF acts on its control byte)
;;;;   14h SI_PIF_AD_RD4B   written: a 4-byte read of PIF RAM
;;;;   18h SI_STATUS        read: DMA busy (0), IO busy (1), DMA error (3),
;;;;                        interrupt (12); written: acknowledges it
;;;;
;;;; The data moves at once; the DMA ends (the SI interrupt) 4096 PClocks
;;;; later ([AETHER64]'s round figure for the slow serial link; a gap: the
;;;; joybus's real timing per byte is not described).
;;;;
;;;; Not modelled: the 4-byte transfers (as in [AETHER64]; refused, said
;;;; once). LLE only: nothing.

(defconstant +si-dma-cycles+ 4096)

(declaim (type u32 *si-dram* *si-status*) (type u8 *si-4b-said*))
(defparameter *si-dram* 0)
(defparameter *si-status* 0)
(defparameter *si-4b-said* 0)

(defun si-reset ()
  (setq *si-dram* 0 *si-status* 0)
  nil)

(defun si-dma (to-rdram)
  (declare (type u8 to-rdram))
  (let ((dram (logand *si-dram* #x00FFFFF8)))
    (cond ((> (+ dram 64) *rdram-size*)
           (say 1 "si: a DMA at " (hex dram 8) " outside RDRAM"))
          ((= to-rdram 1)
           (pif-poll)
           (guest-move dram +pif-ram+ 64))
          (t
           (guest-move +pif-ram+ dram 64)
           (pif-process))))
  (setq *si-status* (logior *si-status* 1))
  (sched-in ev-si-dma +si-dma-cycles+))

(defun si-dma-event ()
  (setq *si-status* (logand *si-status* (lognot 3)))
  (mi-raise +mi-si+))

(defun si-read (p)
  (declare (type u32 p))
  (case (ash (logand p #x1F) -2)
    (0 *si-dram*)
    (6 (logior *si-status* (if (logbitp +mi-si+ *mi-intr*) #x1000 0)))
    (t 0)))

(defun si-write (p v)
  (declare (type u32 p v))
  (case (ash (logand p #x1F) -2)
    (0 (setq *si-dram* (logand v #x00FFFFF8)))
    (1 (si-dma 1))
    (4 (si-dma 0))
    ((2 5) (when (= *si-4b-said* 0)
             (setq *si-4b-said* 1)
             (say 0 "si: the 4-byte PIF transfers are not modelled; refused")))
    (6 (mi-clear +mi-si+))
    (t nil))
  nil)

;;; ---- VI ---------------------------------------------------------------------------------------

;;;; The video interface: its registers, the line timing, the line counter, the VI interrupt.
;;;;
;;;; From [AETHER64] src/interfaces/vi.c ([N64BREW] "Video Interface"). At
;;;; 0440_0000h, 14 registers (CTRL ORIGIN WIDTH V_INTR V_CURRENT BURST
;;;; V_SYNC H_SYNC H_SYNC_LEAP H_VIDEO V_VIDEO V_BURST X_SCALE Y_SCALE), each
;;;; with its writable bits. The VI scans a frame buffer in RDRAM (ORIGIN,
;;;; WIDTH, the pixel type in CTRL) out to the TV encoder. Its time is in VI
;;;; clocks (48.681812 MHz NTSC, 49.656530 PAL, 48.628316 MPAL): a line is
;;;; H_SYNC's length + 1 of them (3093 NTSC, 3177 PAL before the game sets
;;;; it), a field V_SYNC half-lines (525, 625). V_CURRENT is the half-line
;;;; being scanned (bit 0 the field when interlaced, CTRL bit 6); the VI
;;;; interrupt comes when it reaches V_INTR (bit 0 ignored); a write to
;;;; V_CURRENT acknowledges it. Games keep time by it.
;;;;
;;;; One event a line (two half-lines); at the end of a field the next
;;;; starts (the field flips when interlaced), the frame count goes up and
;;;; the picture is taken (present.lisp, N64-VBLANK).
;;;;
;;;; LLE only: nothing.

(defconstant vi-ctrl 0)
(defconstant vi-origin 1)
(defconstant vi-width 2)
(defconstant vi-v-intr 3)
(defconstant vi-v-current 4)
(defconstant vi-v-sync 6)
(defconstant vi-h-sync 7)
(defconstant vi-h-video 9)
(defconstant vi-v-video 10)
(defconstant vi-x-scale 12)
(defconstant vi-y-scale 13)

(declaim (type (simple-array (unsigned-byte 32) (14)) *vi* *vi-mask*) (type u32 *vi-field*))
(defparameter *vi* (make-array 14 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *vi-mask*
  (make-array 14 :element-type '(unsigned-byte 32)
                 :initial-contents '(#x0001FFFF #x00FFFFFF #x00000FFF #x000003FF #x000003FF #x3FFFFFFF
                                     #x000003FF #x001F0FFF #x0FFF0FFF #x03FF03FF #x03FF03FF #x03FF03FF
                                     #x0FFF0FFF #x0FFF0FFF)))
(defparameter *vi-field* 0)

(defun vi-clock-hz ()
  (case *tv* (0 49656530) (2 48628316) (t 48681812)))

(defun vi-line-cycles ()
  "a line in PClocks: H_SYNC's length + 1 VI clocks (the region's standard before the game sets it)"
  (let ((h (logand (aref *vi* vi-h-sync) #xFFF)))
    (when (= h 0) (setq h (if (= *tv* +tv-pal+) 3177 3093)))
    (floor (* (+ h 1) +cpu-hz+) (vi-clock-hz))))

(defun vi-half-lines ()
  (let ((v (logand (aref *vi* vi-v-sync) #x3FF)))
    (if (= v 0) (if (= *tv* +tv-pal+) 625 525) v)))

(defun vi-reset ()
  (dotimes (i 14) (setf (aref *vi* i) 0))
  (setf (aref *vi* vi-v-intr) #x3FF)      ; never matches until set
  (setq *vi-field* 0)
  (sched-in ev-vi-line (vi-line-cycles)))

;; a field ended: present.lisp defines it again (the picture, the frame count)
(declaim (notinline n64-vblank))
(defun n64-vblank () nil)

(defun vi-line-event ()
  "a line ends"
  (let ((line (+ (aref *vi* vi-v-current) 2)))
    (declare (type u32 line))
    (when (>= line (vi-half-lines))
      ;; the next field; interlaced output alternates them, which moves V_CURRENT by one
      (setq *vi-field* (if (logbitp 6 (aref *vi* vi-ctrl)) (logxor *vi-field* 1) 0))
      (setq line *vi-field* *frames* (+ *frames* 1))
      (n64-vblank))
    (setf (aref *vi* vi-v-current) line)
    (when (= (logand line #x3FE) (logand (aref *vi* vi-v-intr) #x3FE))
      (mi-raise +mi-vi+)))
  (sched-in ev-vi-line (vi-line-cycles)))

(defun vi-read (p)
  (declare (type u32 p))
  (let ((i (ash (logand p #x3F) -2)))
    (if (< i 14) (aref *vi* i) 0)))

(defun vi-write (p v mask)
  (declare (type u32 p v mask))
  (let ((i (ash (logand p #x3F) -2)))
    (cond ((>= i 14) nil)
          ((= i vi-v-current) (mi-clear +mi-vi+))          ; acknowledges the VI interrupt
          (t (setf (aref *vi* i) (logand (logior (logand (aref *vi* i) (lognot mask)) (logand v mask))
                                         (aref *vi-mask* i))))))
  nil)

;;; ---- AI ---------------------------------------------------------------------------------------

;;;; The audio interface: a two-buffer DMA FIFO from RDRAM to the DAC, its rate, the audio out.
;;;;
;;;; From [AETHER64] src/interfaces/ai.c ([N64BREW] "Audio Interface"). At
;;;; 0450_0000h:
;;;;
;;;;   00h AI_DRAM_ADDR  (W) the next buffer's start, 8-byte aligned
;;;;   04h AI_LEN        (W) queue a buffer of this length; (R) the bytes left
;;;;   08h AI_CONTROL    (W) bit 0 enables DMA
;;;;   0Ch AI_STATUS     (R) 31 full, 30 busy, 25 DMA enabled, 0 full;
;;;;                     (W) acknowledges the AI interrupt
;;;;   10h AI_DACRATE    (W) the sample rate is the VI clock / (DACRATE + 1)
;;;;   14h AI_BITRATE    (W) the serial bit clock's divider
;;;;
;;;; Every register but AI_STATUS reads as AI_LEN. The FIFO holds two
;;;; buffers of 16-bit big-endian stereo samples; a buffer that starts to
;;;; play raises the AI interrupt (the game then queues the next), and
;;;; plays for its frames at the rate; a third buffer while two are held
;;;; is dropped. AI_LEN counts down in proportion to the time played.
;;;;
;;;; The out: when a buffer starts, its frames (s16be stereo) are a stream
;;;; of the audio state (src/lib/audout.lisp, docs/audio.md) at the AI's
;;;; rate, resampled to the host's ring by the host's rule, LINEAR when the
;;;; host asks for none (as before the audio state; its phase is now exact,
;;;; where a 16.16 step truncated it), unless audio is off (*AUDIO-ON* 0).
;;;; The ring has no rate of the AI's (AOUT-START 0): a game may change
;;;; AI_DACRATE while it plays, and the resampler follows it (from silence).
;;;;
;;;; LLE only: nothing.

(declaim (type u32 *ai-dram* *ai-control* *ai-dacrate* *ai-bitrate* *ai-rs-rate*)
         (type (simple-array (unsigned-byte 32) (4)) *ai-fifo*)
         (type u8 *ai-count* *audio-on*)
         (type u64 *ai-started* *ai-duration*))
(defparameter *ai-dram* 0)
(defparameter *ai-control* 0)
(defparameter *ai-dacrate* 0)
(defparameter *ai-bitrate* 0)
(defparameter *ai-fifo* (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0))  ; addr len, addr len
(defparameter *ai-count* 0)            ; buffers held: 0, 1 or 2 (the first playing)
(defparameter *ai-started* 0)          ; the cycle the playing buffer started
(defparameter *ai-duration* 0)         ; its length in PClocks
(defparameter *audio-on* 1)
(defvar *ai-rs* (make-aud-rs) "the AI's stream from its rate to the ring's")
(defparameter *ai-rs-rate* 0)          ; the rate *AI-RS* was set for (0: not yet)

(defun ai-reset ()
  (setq *ai-dram* 0 *ai-control* 0 *ai-dacrate* 0 *ai-bitrate* 0 *ai-count* 0 *ai-started* 0 *ai-duration* 0
        *ai-rs-rate* 0)
  (dotimes (i 4) (setf (aref *ai-fifo* i) 0))
  nil)

(defun ai-rate ()
  "the sample rate, Hz"
  (max 1 (floor (vi-clock-hz) (+ *ai-dacrate* 1))))

(defun ai-deliver (addr len)
  "the buffer's frames into the audio state's stream, resampled to the host's ring"
  (declare (type u32 addr len))
  (when (and (= *audio-on* 1) (> len 0) (<= (+ addr len) *rdram-size*) (= (aout-start 0) 1))
    (let ((rate (ai-rate)))
      (declare (type u32 rate))
      (unless (= rate *ai-rs-rate*)
        (aud-rs-set *ai-rs* rate (aout-rate) (aout-rule (aud-code aud-interp linear)))
        (setq *ai-rs-rate* rate)))
    (dotimes (i (ash len -2))
      (let ((w (mem-read 32 (+ addr (* 4 i)))))
        (declare (type u32 w))
        (aud-rs-feed (*ai-rs* (sext 16 (ash w -16)) (sext 16 (logand w #xFFFF)) l r)
          (aout-frame l r)))))
  nil)

(defun ai-start ()
  "the buffer at the FIFO's head starts to play"
  (let ((len (aref *ai-fifo* 1)))
    (setq *ai-started* *now*
          *ai-duration* (max 1 (floor (* (ash len -2) +cpu-hz+) (ai-rate))))
    (sched-in ev-ai-buffer *ai-duration*)
    (ai-deliver (aref *ai-fifo* 0) len)
    (mi-raise +mi-ai+)))

(defun ai-buffer-event ()
  "the playing buffer ended: the next one, if any, starts"
  (when (> *ai-count* 0)
    (setf (aref *ai-fifo* 0) (aref *ai-fifo* 2) (aref *ai-fifo* 1) (aref *ai-fifo* 3))
    (setq *ai-count* (- *ai-count* 1))
    (when (> *ai-count* 0) (ai-start)))
  nil)

(defun ai-remaining ()
  "AI_LEN as read: the playing buffer's bytes not yet played, 8-byte aligned"
  (if (or (= *ai-count* 0) (= *ai-duration* 0) (>= (- *now* *ai-started*) *ai-duration*))
      0
      (logand (floor (* (aref *ai-fifo* 1) (- *ai-duration* (- *now* *ai-started*))) *ai-duration*)
              #xFFFFFFF8)))

(defun ai-read (p)
  (declare (type u32 p))
  (if (= (ash (logand p #x1F) -2) 3)
      (let ((full (if (>= *ai-count* 2) 1 0)))
        (logior (ash full 31) (if (> *ai-count* 0) #x40000000 0) (ash (logand *ai-control* 1) 25) full))
      (ai-remaining)))

(defun ai-write (p v)
  (declare (type u32 p v))
  (case (ash (logand p #x1F) -2)
    (0 (setq *ai-dram* (logand v #x00FFFFF8)))
    (1 (let ((len (logand v #x0003FFF8)))
         (cond ((= len 0) nil)
               ((>= *ai-count* 2) (say 2 "ai: a buffer queued while the FIFO is full, dropped"))
               (t (setf (aref *ai-fifo* (* 2 *ai-count*)) *ai-dram* (aref *ai-fifo* (+ (* 2 *ai-count*) 1)) len)
                  (setq *ai-count* (+ *ai-count* 1))
                  (when (= *ai-count* 1) (ai-start))))))
    (2 (setq *ai-control* (logand v 1)))
    (3 (mi-clear +mi-ai+))
    (4 (setq *ai-dacrate* (logand v #x3FFF)))
    (5 (setq *ai-bitrate* (logand v #xF)))
    (t nil))
  nil)
