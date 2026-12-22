;;;; bus.lisp - the CPU's memory map: the BIOS, the work RAMs, the registers, the palette, VRAM, the OAM, the cartridge; each access's cycles.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Every load, store and fetch of the CPU comes here (the a32-bus switch,
;;;; src/isa/a32/bus.lisp: ARM-BUS-READ8 .. ARM-BUS-WRITE64 defined again).
;;;; The map decodes the address's bits 27-24 (GBATEK "GBA Memory Map"
;;;; *(unverified)*; [NBA] Sources/Bus/Bus.cc and [SCARLETNX-AGB] decode it
;;;; the same):
;;;;
;;;;   00000000h  the BIOS, 16 KiB: read only by code in the BIOS; from
;;;;              anywhere else a read gives the BIOS's last fetched opcode
;;;;              (*BIOS-OP*, sched.lisp)
;;;;   02000000h  EWRAM, 256 KiB, mirrored to 02FFFFFFh
;;;;   03000000h  IWRAM, 32 KiB, mirrored to 03FFFFFFh
;;;;   04000000h  the registers (io.lisp)
;;;;   05000000h  the palette, 1 KiB, mirrored
;;;;   06000000h  VRAM, 96 KiB in windows of 128 KiB whose last 32 KiB repeat
;;;;              the 32 KiB before them; in the bitmap modes (DISPCNT's mode
;;;;              3-5) the window's 16 KiB at 18000h-1BFFFh read 0 and take no
;;;;              write ([SCARLETNX-AGB], as mGBA and [NBA] have it)
;;;;   07000000h  the OAM, 1 KiB, mirrored
;;;;   08000000h  the cartridge's ROM (wait states 0), again at 0A000000h (1) and
;;;;              0C000000h (2) (cart.lisp); its GPIO port at C4h-C9h of each
;;;;              (gpio.lisp)
;;;;   0E000000h  the cartridge's save memory, 8 bits wide; its EEPROM at
;;;;              0D000000h (save.lisp)
;;;;
;;;; and nothing else: 00004000h-01FFFFFFh and from 10000000h a read gives the
;;;; open bus, the opcode the CPU fetched last (OPEN-BUS), a write is lost. The
;;;; bus has no unaligned access: a halfword's or a word's address drops its
;;;; low bits here (the rotation of an unaligned LDR is the CPU model's), but
;;;; on the save memory's 8-bit bus, where the address names its byte. A
;;;; byte written to the palette or to the backgrounds' part of VRAM lands in
;;;; both halves of its halfword; one written to the objects' part of VRAM
;;;; (from 10000h, from 14000h in the bitmap modes) or to the OAM is lost.
;;;;
;;;; The cycles of an access ([NBA] Bus.cc; WAITCNT's wait states, GBATEK
;;;; "GBA System Control" *(unverified)*): 1 for the BIOS, IWRAM, the
;;;; registers and the OAM; 3 for a byte or halfword of EWRAM, 6 for a word
;;;; (its bus is 16 bits wide with 2 wait states); 1 and 2 for the palette and
;;;; VRAM; the cartridge's 16-bit bus 1 + its first access's wait states
;;;; (WAITCNT: 4, 3, 2 or 8) or its sequential ones' (WS0 2 or 1, WS1 4 or 1,
;;;; WS2 8 or 1), a word two halfwords, the second sequential; the save memory
;;;; 1 + its wait states. An access is sequential when it is at the address
;;;; after the access before it, not at a 128 KiB boundary of the cartridge.
;;;; The CPU's internal cycles (src/isa/arm/a32/cycles.lisp) pass with the bus
;;;; free, and the fetch after them is not sequential; a branch taken fetches
;;;; two instructions more at its target. The console agrees, with WAITCNT's
;;;; bit 14 clear ([MGBASUITE]: tests/sys/gba, gba_suite). With it set the
;;;; cartridge's prefetch unit reads code ahead (below).
;;;; Not described: the PPU's hold on VRAM, the palette and the OAM while it
;;;; draws.
;;;;
;;;; The recompiler (src/rec/a32x86.lisp) holds in its blocks code from the
;;;; cartridge's ROM (08000000h-0CFFFFFFh, but the GPIO port's registers at
;;;; C4h-C9h of each window) and from the first mirror of EWRAM and IWRAM;
;;;; code anywhere else is interpreted (CODE-BLOCK-P). A block's fetches are
;;;; counted as CHARGE counts them (FETCH-CYCLES, FETCH-TAKE). The lines of
;;;; code (src/sys/gbads/board.lisp) are the work RAMs' 4-byte lines,
;;;; EWRAM's 65536 then IWRAM's 8192 (CODE-LINE): a store to one, by the CPU,
;;;; a DMA or the BIOS, at any mirror, drops the blocks that hold its code.

(in-package :sys.gba)

;;; ---- the registers as written (io.lisp reads and writes them; the display's are gpu.lisp's) ------------

(declaim (type (simple-array u16 (512)) *io*))
(defparameter *io* (make-array 512 :element-type 'u16 :initial-element 0))

;; DISPCNT's BG mode, which decides VRAM's map
(defmacro bg-mode () `(logand (gba-gpu-written 0) 7))

;;; ---- the wait states (WAITCNT, io.lisp) ------------------------------------------------------------

;; WAITCNT: bits 0-1 the save memory's waits, 2-3 and 4 the cartridge's first window's, 5-6 and 7 the second's, 8-9
;; and 10 the third's. The save memory's bus is 8 bits wide, and a wider access of it moves one byte, once
(define-access-costs (waitcnt-set v)
  ((0 1 3 4 7 16) :bus 32 :first 0                 :next 0)
  ((2)            :bus 16 :first 2                 :next 2)
  ((5 6)          :bus 16 :first 0                 :next 0)
  ((8 9)          :bus 16 :first (2 2 (4 3 2 8))   :next (4 1 (2 1))  :window #x20000)
  ((10 11)        :bus 16 :first (5 2 (4 3 2 8))   :next (7 1 (4 1))  :window #x20000)
  ((12 13)        :bus 16 :first (8 2 (4 3 2 8))   :next (10 1 (8 1)) :window #x20000)
  ((14 15)        :bus 32 :first (0 2 (4 3 2 8))   :next (0 2 (4 3 2 8))))

(declaim (type u32 *bus-next*))
(defparameter *bus-next* 0)              ; the address after the last access: the next one there is sequential

(defmacro page-of (a) `(if (>= ,a #x10000000) 16 (ash ,a -24)))

;;; ---- the cartridge's prefetch unit (WAITCNT bit 14) --------------------------------------------------
;;; Switched on, it reads the code behind the CPU's last fetch from the cartridge ahead, 8 halfwords at the most, while the
;;; CPU does something else than an access to the cartridge. A fetch it holds takes one cycle; one it is reading ends when
;;; it does. An access to the cartridge that is no fetch stops it, and takes a cycle more when a halfword of its ends just
;;; then; the next fetch is out of sequence and starts it again ([NBA] Bus/Timing.cc; the console agrees, [MGBASUITE]).
;;; Here that is one time: *UNIT-READY*, when the opcode at *UNIT-NEXT* is there; each one behind it is there *UNIT-DUTY*
;;; cycles later, and a buffer that was full puts the time off. The CPU fetches two instructions ahead of the one that
;;; runs, and the bus here the one that runs: the opcode two behind *UNIT-NEXT* is the one the buffer has first.
(declaim (type u8 *unit-on*) (type u32 *unit-next* *unit-bytes* *unit-duty* *unit-lead* *unit-pc* *unit-count*)
         (type u64 *unit-ready* *unit-now* *unit-first* *unit-after*))
(defparameter *unit-on* 0)
(defparameter *unit-next* 1)             ; 1: it stands still
(defparameter *unit-bytes* 2)            ; an instruction's
(defparameter *unit-duty* 1)
(defparameter *unit-lead* 7)             ; how far *UNIT-READY* may lie behind: the buffer's opcodes but one
(defparameter *unit-ready* 0)
;; the fetches of a recompiled block's segment that were asked for last (FETCH-UNIT-CYCLES): where they begin (1: the
;; last ones counted were no unit's), how many, the time then and when the first opcode is there, and *UNIT-READY* after
(defparameter *unit-pc* 1)
(defparameter *unit-count* 0)
(defparameter *unit-now* 0)
(defparameter *unit-first* 0)
(defparameter *unit-after* 0)

(defun unit-set (waitcnt)
  "WAITCNT written: the unit on or off, and it starts again"
  (declare (type u32 waitcnt))
  (setq *unit-on* (bit-at waitcnt 14) *unit-next* 1 *fetching* 0) ; off, the cartridge's fetches leave *FETCHING*
  nil)
(defmacro unit-reads-p (pc) `(and (= *unit-on* 1) (>= ,pc #x08000000) (< ,pc #x0E000000)))
(defun unit-stops-late (at)
  "1 when the unit, stopped at cycle AT, ends a halfword's access just then, which holds the bus a cycle; else 0"
  (declare (type u64 at))
  (if (or (= *unit-next* 1)
          (>= at (+ *unit-ready* *unit-lead*)) ; full: it reads nothing
          (not (<= 8 (ash (arm-pc *cpu*) -24) 13)))
      0
      (let ((left (if (> *unit-ready* at) (- *unit-ready* at) (- *unit-duty* (mod (- at *unit-ready*) *unit-duty*)))))
        (declare (type u64 left))
        (if (or (= left 1) (and (= *unit-bytes* 4) (= left (+ (ash *unit-duty* -1) 1)))) 1 0))))

(defmacro unit-first (now)
  "when the opcode at *UNIT-NEXT* is there, asked for at NOW: a buffer that was full read nothing meanwhile"
  `(if (< (+ *unit-ready* *unit-lead*) ,now) (- ,now *unit-lead*) *unit-ready*))

(defun unit-starts (pc bytes)
  "a fetch at PC from the cartridge, out of sequence, and the unit reads on behind it"
  (declare (type u32 pc bytes))
  (let ((page (page-of pc)) (width (* 8 bytes)))
    (declare (type u32 page width))
    (setq *cycles* (+ *cycles* (unit-stops-late *cycles*) (access-cycles page width pc 0))
          *unit-duty* (access-cycles-in-window page width) *unit-lead* (* *unit-duty* (if (= bytes 2) 7 3)) *unit-bytes* bytes
          *unit-ready* (+ *cycles* *unit-duty*) *unit-next* (wrap 32 (+ pc bytes)) *bus-next* 1))
  nil)
(defun unit-fetch (pc bytes)
  (declare (type u32 pc bytes))
  (if (= pc *unit-next*)
      (let ((first (unit-first *cycles*)))
        (declare (type u64 first))
        (setq *cycles* (max (+ *cycles* 1) first) *unit-ready* (+ first *unit-duty*) *unit-next* (wrap 32 (+ pc bytes)) *bus-next* 1))
      (unit-starts pc bytes))
  nil)

(defun unit-refill (pc bytes)
  "a branch taken to PC in the cartridge: its two fetches that fill the pipeline again. The stream goes on where PC is the
   opcode the buffer has first, or the one the unit is reading; else it starts again at PC, and the second opcode is what
   it reads next"
  (declare (type u32 pc bytes))
  (let ((past (wrap 32 (- pc (wrap 32 (+ *unit-next* (* 2 bytes)))))) (ready 0))
    (declare (type u32 past) (type u64 ready))
    (if (and (< past 16) (/= *unit-next* 1) (= *unit-bytes* bytes)
             (progn (setq ready (+ *unit-ready* (* (floor past bytes) *unit-duty*)))
                    (or (= past 0) (and (> ready *cycles*) (<= ready (+ *cycles* *unit-duty*))))))
        (progn (setq *unit-ready* ready *unit-next* pc)
               (unit-fetch pc bytes)
               (unit-fetch (wrap 32 (+ pc bytes)) bytes))
        (progn (unit-starts pc bytes)
               (setq *cycles* *unit-ready* *unit-ready* (+ *cycles* *unit-duty*)))))
  (setq *unit-next* pc)
  nil)

(defmacro count-access (width al &optional (page `(page-of ,al)))
  `(setq *cycles* (+ *cycles* (access-cycles ,page ,width ,al (if (= ,al *bus-next*) 1 0)))
         *bus-next* (wrap 32 (+ ,al (ash ,width -3)))))

(defun unit-charge (width al)
  "CHARGE of an access to the cartridge with the prefetch unit on: a fetch the unit reads is its own, any other stops it"
  (declare (type u8 width) (type u32 al))
  (if (and (= *fetching* 1) (unit-reads-p al))
      (unit-fetch al (ash width -3))
      (progn
        (when (and (/= *unit-next* 1) (< al #x10000000))
          (setq *cycles* (+ *cycles* (unit-stops-late *cycles*)) *unit-next* 1))
        (count-access width al)))
  (setq *fetching* 0)
  nil)

(defmacro charge (width al)
  "the CPU's access of WIDTH bits at AL (aligned, a variable) counted: its cycles, sequential after the access before it"
  `(if (or (< ,al #x08000000) (= *unit-on* 0))
       (progn (count-access ,width ,al) (setq *fetching* 0))
       (unit-charge ,width ,al)))

(defun fetches-cycles (pc n bytes seq)
  "the cycles of a recompiled block's N fetches of BYTES (2 or 4) from PC (aligned), as CHARGE counts each: the
   first sequential when SEQ is 1, each other after the one before it. Fetches within one 128 KiB window (a
   region's page holds whole ones) cost the first's and then the second's cycles each; one that crosses into
   another is counted a fetch at a time"
  (declare (type u32 pc n bytes) (type u8 seq))
  (let ((width (* 8 bytes)) (last (wrap 32 (+ pc (* (- n 1) bytes)))))
    (declare (type u32 width last))
    (cond ((= n 0) 0)
          ((= (ash pc -17) (ash last -17))
           (let ((page (page-of pc)))
             (+ (access-cycles page width pc seq)
                (* (- n 1) (access-cycles page width (wrap 32 (+ pc bytes)) 1)))))
          (t (let ((c 0) (a pc))
               (declare (type u64 c) (type u32 a))
               (dotimes (i n)
                 (setq c (+ c (access-cycles (page-of a) width a seq)) a (wrap 32 (+ a bytes)) seq 1))
               c)))))

;; the CPU's internal cycles (src/isa/arm/a32/cycles.lisp), and the fetch after them not in sequence: *BUS-NEXT* odd,
;; which no fetch's address is
(defun isa.a32::arm-idle-cycles (cpu n)
  (declare (type arm cpu) (type u32 n) (ignore cpu))
  (setq *cycles* (+ *cycles* n) *bus-next* 1)
  nil)
(defun fetch-refill (pc bytes)
  (declare (type u32 pc bytes))
  (if (unit-reads-p pc)
      (unit-refill pc bytes)
      (setq *cycles* (+ *cycles* (if (< (logand pc #x1FFFF) (- #x20000 12))
                                     ;; both in the target's window, where one costs what the other does
                                     (* 2 (access-cycles-in-window (page-of pc) (* 8 bytes)))
                                     (let* ((width (* 8 bytes)) (a (wrap 32 (+ pc bytes))) (b (wrap 32 (+ a bytes))))
                                       (declare (type u32 width a b))
                                       (+ (access-cycles (page-of a) width a 1) (access-cycles (page-of b) width b 1)))))
            *bus-next* 1))
  nil)
(defun isa.a32::arm-refill (cpu)
  (declare (type arm cpu))
  (let ((bytes (if (logbitp 5 (arm-cpsr cpu)) 2 4)))
    (declare (type u32 bytes))
    (fetch-refill (logand (arm-pc cpu) (lognot (- bytes 1))) bytes)))
(defun fetch-follows-p (pc) (declare (type u32 pc)) (= pc *bus-next*))
(defun fetch-cycles (pc n bytes)
  "FETCHES-CYCLES now, the first after the access before it; nothing counted"
  (declare (type u32 pc n bytes))
  (fetches-cycles pc n bytes (if (= pc *bus-next*) 1 0)))
(defun fetches-idle (pc n bytes seq i0 i1)
  (declare (type u32 pc n bytes) (type u8 seq) (type u64 i0 i1))
  (if (= (logior i0 i1) 0)
      (fetches-cycles pc n bytes seq)
      (let ((c 0) (a pc) (s seq))
        (declare (type u64 c) (type u32 a) (type u8 s))
        (dotimes (i n)
          (let ((idle (+ (ldb (byte 1 0) (ash i0 (- i))) (* 2 (ldb (byte 1 0) (ash i1 (- i)))))))
            (declare (type u32 idle))
            (setq c (+ c (access-cycles (page-of a) (* 8 bytes) a s) idle) a (wrap 32 (+ a bytes)) s (if (= idle 0) 1 0))))
        c)))
(defun fetch-costs (pc m bytes i0 i1 im)
  ;; 64 instructions' fetches of a word at the slowest waits and 6 internal cycles each take 2048 cycles, of 4095. ARM-IDLE
  ;; holds 16 multiplies' cycles: more of them in one segment never fit before the next event, and are stepped
  (declare (type u32 pc m bytes) (type u64 i0 i1 im))
  (let* ((multiplies (logcount (logand im (- (ash 1 m) 1)))) (longest (* 3 multiplies))
         (ends-idle (ash (ldb (byte 1 0) (ash (logior i0 i1) (- m))) 15)))
    (declare (type u32 multiplies longest ends-idle))
    (cond ((> multiplies 16) (logior #xFFF (ash #xFFF 16)))
          ((unit-reads-p pc) (logior (unit-costs (+ m 1) (access-cycles-in-window (page-of pc) (* 8 bytes)) i0 i1) (ash multiplies 7)))
          (t (logior (+ (fetches-idle pc m bytes 0 i0 i1) longest) (ash (+ (fetches-idle pc m bytes 1 i0 i1) longest) 16)
                     (ash (logior (fetches-idle pc (+ m 1) bytes 0 i0 i1) ends-idle) 32)
                     (ash (logior (fetches-idle pc (+ m 1) bytes 1 i0 i1) ends-idle) 48))))))
(defun fetch-took (cycles next)
  (declare (type u32 cycles next))
  (setq *cycles* (+ *cycles* cycles) *bus-next* next *unit-pc* 1)
  nil)

;; K fetches one after the other that the unit reads, D cycles each, internal cycles I(j) after fetch j. From the time NOW,
;; with the first opcode there at FIRST, they end at the later of NOW + A and FIRST + B, and the next opcode is there at
;; FIRST + K D: A = K and all I; B the greatest over j of j D, a cycle for each fetch after j, and I(j) and those after it.
;; That holds while the buffer never fills between them; G is how much further ahead the unit can get than it is at the start
(defun unit-costs (k d i0 i1)
  "from bit 0 K, from 16 A, 30 set, from 32 B, from 44 K D, from 55 G (511: that or more)"
  (declare (type u32 k d) (type u64 i0 i1))
  (let ((a 0) (b 0) (g 0) (run 0))
    (declare (type s32 a b g run))
    (dotimes (j k)
      (let ((idle (+ (ldb (byte 1 0) (ash i0 (- j))) (* 2 (ldb (byte 1 0) (ash i1 (- j)))))))
        (declare (type s32 idle))
        (when (> run g) (setq g run))
        (setq b (max (if (= j 0) 0 (+ b 1 idle)) (+ (* j d) idle)) a (+ a 1 idle) run (- (+ (max run 0) 1 idle) d))))
    (logior k (ash a 16) (ash 1 30) (ash b 32) (ash (* k d) 44) (ash (min g 511) 55))))
(defun fetch-unit-cycles (cost pc bytes)
  (declare (type u64 cost) (type u32 pc bytes))
  (let ((now *cycles*) (first 0) (lead *unit-lead*))
    (declare (type u64 now first) (type u32 lead))
    (if (= pc *unit-next*)
        (setq first (unit-first now))
        (let ((page (page-of pc)) (width (* 8 bytes)))
          (declare (type u32 page width))
          (setq now (+ now (unit-stops-late now)) first (+ now (access-cycles page width pc 0))
                lead (* (access-cycles-in-window page width) (if (= bytes 2) 7 3)))))
    (setq *unit-now* now *unit-first* first *unit-pc* pc)
    (if (> (+ (if (> now first) (- now first) 0) (ash cost -55)) lead)
        0
        (progn
          (setq *unit-after* (+ first (ldb (byte 11 44) cost)))
          (- (max (+ now (ldb (byte 10 16) cost)) (+ first (ldb (byte 12 32) cost))) *cycles*)))))
(defun unit-walk (k bytes x i0 i1 im)
  "the K fetches from *UNIT-PC* one at a time, from *UNIT-NOW* and *UNIT-FIRST* -> when they end"
  (declare (type u32 k bytes x) (type u64 i0 i1 im))
  (let* ((now *unit-now*) (ready *unit-first*) (d (access-cycles-in-window (page-of *unit-pc*) (* 8 bytes))) (lead (* d (if (= bytes 2) 7 3)))
         (left (logcount (if (>= k 64) im (logand im (- (ash 1 k) 1))))))
    (declare (type u64 now ready) (type u32 d lead left))
    (dotimes (j k)
      (let ((idle (+ (ldb (byte 1 0) (ash i0 (- j))) (* 2 (ldb (byte 1 0) (ash i1 (- j)))))))
        (declare (type u32 idle))
        (when (logbitp j im)
          (setq left (- left 1) idle (+ idle (ldb (byte 2 0) (ash x (- (* 2 left)))))))
        (when (< (+ ready lead) now) (setq ready (- now lead)))
        (setq now (+ (max (+ now 1) ready) idle) ready (+ ready d))))
    (setq *unit-after* ready)
    now))
(defun fetch-unit-walk (cost bytes i0 i1)
  (declare (type u64 cost i0 i1) (type u32 bytes))
  (- (unit-walk (ldb (byte 7 0) cost) bytes 0 i0 i1 0) *cycles*))
(defun fetch-unit-took (cycles cost pc bytes)
  (declare (type u32 cycles pc bytes) (type u64 cost))
  (let ((k (ldb (byte 7 0) cost)))
    (declare (type u32 k))
    (unless (= pc *unit-next*)           ; a new stream
      (setq *unit-duty* (access-cycles-in-window (page-of pc) (* 8 bytes)) *unit-lead* (* *unit-duty* (if (= bytes 2) 7 3))
            *unit-bytes* bytes))
    (setq *cycles* (+ *cycles* cycles) *unit-count* k *unit-next* (wrap 32 (+ pc (* k bytes))) *unit-ready* *unit-after*
          *bus-next* 1))
  nil)
(defun fetch-unit-at () *unit-pc*)
(defun fetch-unit-again (x i0 i1 im)
  (declare (type u32 x) (type u64 i0 i1 im))
  (setq *cycles* (unit-walk *unit-count* *unit-bytes* x i0 i1 im) *unit-ready* *unit-after*)
  nil)

(defun fetch-take (pc n bytes)
  "the N fetches of FETCH-CYCLES counted"
  (declare (type u32 pc n bytes))
  (unless (= n 0)
    (setq *cycles* (+ *cycles* (fetch-cycles pc n bytes)) *bus-next* (wrap 32 (+ pc (* n bytes)))))
  nil)

;;; ---- code for the recompiler's blocks (above) ------------------------------------------------------

(defconstant +code-ewram-lines+ (ash +ewram-size+ (- +code-line-shift+)))
(eval-when (:compile-toplevel :load-toplevel :execute)
  (unless (= +code-lines+ (+ +code-ewram-lines+ (ash +iwram-size+ (- +code-line-shift+))))
    (error "+CODE-LINES+ (base.lisp) is ~D: EWRAM's and IWRAM's ~D-byte lines are ~D" +code-lines+
           (ash 1 +code-line-shift+) (+ +code-ewram-lines+ (ash +iwram-size+ (- +code-line-shift+))))))

(defun code-block-p (a)
  "may a block hold the instruction at A? The ROM's windows but the GPIO port's registers, and the first mirror
   of EWRAM and IWRAM"
  (declare (type u32 a))
  (let ((page (page-of a)))
    (declare (type u32 page))
    (cond ((= page 2) (< a (+ +ewram-base+ +ewram-size+)))
          ((= page 3) (< a (+ +iwram-base+ +iwram-size+)))
          ((and (>= page 8) (<= page 12))
           (let ((o (logand a (- +rom-max+ 1)))) (or (< o #xC4) (>= o #xCA))))
          (t nil))))

(defun code-line (a)
  "the line of *CODE-LINES* of A in EWRAM (the first ones) or IWRAM, at any mirror; +CODE-LINES+ elsewhere"
  (declare (type u32 a))
  (case (page-of a)
    (2 (ash (logand a (- +ewram-size+ 1)) (- +code-line-shift+)))
    (3 (+ +code-ewram-lines+ (ash (logand a (- +iwram-size+ 1)) (- +code-line-shift+))))
    (t +code-lines+)))

(defun code-line-address (ln)
  "line LN's first byte in the first mirror of EWRAM or IWRAM"
  (declare (type u32 ln))
  (if (< ln +code-ewram-lines+)
      (+ +ewram-base+ (ash ln +code-line-shift+))
      (+ +iwram-base+ (ash (- ln +code-ewram-lines+) +code-line-shift+))))

;;; ---- the memories --------------------------------------------------------------------------------

(defconstant +no-vram+ #xFFFFFFFF)

(defun vram-offset (a)
  "VRAM's offset of A in its window, or +NO-VRAM+ where the bitmap modes leave none"
  (declare (type u32 a))
  (let ((o (logand a #x1FFFF)))
    (declare (type u32 o))
    (cond ((and (>= (bg-mode) 3) (= (logand o #x1C000) #x18000)) +no-vram+)
          ((>= o #x18000) (- o #x8000))
          (t o))))

(defun rom-half (o)
  "the ROM's halfword at offset O (even): the image's over its extent, past it the address the cartridge latched;
   the GPIO port's registers once it was written (gpio.lisp)"
  (declare (type u32 o))
  (cond ((and (= *gp-touched* 1) (>= o #xC4) (< o #xCA)) (logior (gpio-view o) (ash (gpio-view (+ o 1)) 8)))
        ((< o *rom-size*) (mem-read 16 (+ +rom-base+ o) :le))
        ((< o *rom-extent*) (mem-read 16 (+ +rom-base+ (mod o *rom-size*)) :le)) ; a 1 MiB image's mirrors
        (t (logand (ash o -1) #xFFFF))))

(defun rom-read (width a)
  (declare (type u8 width) (type u32 a))
  (let ((o (logand a (- +rom-max+ 1))))
    (declare (type u32 o))
    (case width
      (8 (bit-field (rom-half (logand o (lognot 1))) (* 8 (logand o 1)) 8))
      (16 (rom-half o))
      (t (logior (rom-half o) (ash (rom-half (+ o 2)) 16))))))

;;; ---- the open bus --------------------------------------------------------------------------------

(defun peek (width a)
  "WIDTH bits of memory at A with no cycles and no register read: the open bus's look at the code"
  (declare (type u8 width) (type u32 a))
  (case (if (>= a #x10000000) 16 (ash a -24))
    (0 *bios-op*)
    (2 (mem-rd width (+ +ewram-base+ (logand a #x3FFFF))))
    (3 (mem-rd width (+ +iwram-base+ (logand a #x7FFF))))
    (5 (mem-rd width (+ +pal-base+ (logand a #x3FF))))
    (6 (let ((o (vram-offset a))) (if (= o +no-vram+) 0 (mem-rd width (+ +vram-base+ o)))))
    (7 (mem-rd width (+ +oam-base+ (logand a #x3FF))))
    ((8 9 10 11 12 13) (rom-read width a))
    (t 0)))

(defun open-bus-word ()
  "the word the CPU fetched last while the instruction at its pc runs ([SCARLETNX-AGB] cpu.c, from mGBA's
   GBALoadBad): A32 the word at pc + 8; Thumb the halfword at pc + 4 in both halves, but from the BIOS and
   the OAM the halfword at pc + 4 above the one at pc + 2, and from IWRAM above or below it by pc + 4's
   place in its word"
  (let* ((pc (arm-pc *cpu*)) (next (wrap 32 (+ pc 4))) (region (ash next -24)))
    (declare (type u32 pc next region))
    (if (= (bit-at (arm-cpsr *cpu*) 5) 0)
        (peek 32 (wrap 32 (+ pc 8)))
        (let ((h2 (peek 16 (wrap 32 (+ pc 2)))) (h4 (peek 16 next)))
          (declare (type u32 h2 h4))
          (if (or (= region 0) (= region 7) (and (= region 3) (= (bit-at next 1) 1)))
              (logior (ash h4 16) h2)
              (logior h4 (ash (if (= region 3) h2 h4) 16)))))))

(defun open-bus (width a)
  "a read of WIDTH bits at A where nothing answers: the open bus's lane"
  (declare (type u8 width) (type u32 a))
  (bit-field (open-bus-word) (* 8 (logand a (if (= width 8) 3 2))) width))

;;; ---- the accesses ----------------------------------------------------------------------------------

(defmacro aligned (width a) `(logand ,a (case ,width (8 #xFFFFFFFF) (16 #xFFFFFFFE) (t #xFFFFFFFC))))

(defun bus-load (width a)
  "WIDTH (8, 16, 32) bits at A, no cycles counted: A's low bits dropped for the width, but on the save memory's
   8-bit bus, which reads the byte A names"
  (declare (type u8 width) (type u32 a))
  (let ((al (aligned width a)))
    (declare (type u32 al))
    (case (page-of a)
      (0 (if (< al +bios-size+) (bit-field *bios-op* (* 8 (logand a (if (= width 8) 3 2))) width) (open-bus width a)))
      (2 (mem-rd width (+ +ewram-base+ (logand al #x3FFFF))))
      (3 (mem-rd width (+ +iwram-base+ (logand al #x7FFF))))
      (4 (io-read width al))
      (5 (mem-rd width (+ +pal-base+ (logand al #x3FF))))
      (6 (let ((o (vram-offset al))) (if (= o +no-vram+) 0 (mem-rd width (+ +vram-base+ o)))))
      (7 (mem-rd width (+ +oam-base+ (logand al #x3FF))))
      ((8 9 10 11 12) (rom-read width al))
      (13 (if (eeprom-at-p al) (eeprom-read) (rom-read width al)))
      ;; a wider read of the save memory gives the byte A names in every lane
      ((14 15) (let ((b (save-read a))) (case width (8 b) (16 (* b #x0101)) (t (* b #x01010101)))))
      (t (open-bus width a)))))

(defun bus-store (width a v)
  "WIDTH bits of V at A, no cycles counted; A as BUS-LOAD takes it"
  (declare (type u8 width) (type u32 a v))
  (let ((al (aligned width a)))
    (declare (type u32 al))
    (case (page-of a)
      (2 (code-store (code-line al)) (mem-wr width (+ +ewram-base+ (logand al #x3FFFF)) v))
      (3 (code-store (code-line al)) (mem-wr width (+ +iwram-base+ (logand al #x7FFF)) v))
      (4 (io-write width al v))
      (5 (if (= width 8)
             (mem-write 16 (+ +pal-base+ (logand al #x3FE)) (* (logand v #xFF) #x0101) :le)
             (mem-wr width (+ +pal-base+ (logand al #x3FF)) v)))
      (6 (let ((o (vram-offset al)))
           (declare (type u32 o))
           (cond ((= o +no-vram+) nil)
                 ((= width 8)
                  (when (< o (if (>= (bg-mode) 3) #x14000 #x10000))
                    (mem-write 16 (+ +vram-base+ (logand o (lognot 1))) (* (logand v #xFF) #x0101) :le)))
                 (t (mem-wr width (+ +vram-base+ o) v)))))
      (7 (unless (= width 8) (mem-wr width (+ +oam-base+ (logand al #x3FF)) v)))
      ;; the cartridge's GPIO port (gpio.lisp)
      ((8 10 12) (when (and (= width 16) (gpio-write-p al)) (gpio-write al v)))
      ;; the CPU's store to the EEPROM is a transfer of one halfword
      (13 (when (eeprom-at-p al) (eeprom-write v 1)))
      ;; a wider store to the save memory puts down the byte of the lane A names
      ((14 15) (save-write a (bit-field v (* 8 (logand a (case width (8 0) (16 1) (t 3)))) 8)))
      (t nil)))
  nil)

(defmacro bus-read (width a)
  "WIDTH bits (8, 16 or 32, written out) at the variable A as the CPU reads them, their cycles counted. A halfword or a
   word of the cartridge's image is read here, most of the fetches: in the windows ROM-READ alone answers
   (08000000h-0CFFFFFFh), past the GPIO port's registers (C4h-C9h) and below the image's end, as BUS-LOAD reads it. A
   macro: an interpreted step's fetch is a good part of it, and a width known beforehand halves it"
  (if (= width 8)
      `(let ((al ,a))
         (declare (type u32 al))
         (charge 8 al)
         (bus-load 8 al))
      `(let ((al (aligned ,width ,a)))
         (declare (type u32 al))
         (if (and (>= al #x08000000) (< al #x0D000000))
             (let ((o (logand al (- +rom-max+ 1))))
               (declare (type u32 o))
               (if (= *unit-on* 0) (count-access ,width al (ash al -24)) (unit-charge ,width al))
               (if (and (>= o #xCA) (< (+ o 2) *rom-size*)) (mem-read ,width (+ +rom-base+ o) :le) (bus-load ,width ,a)))
             (progn (charge ,width al) (bus-load ,width ,a))))))

(defun bus-write (width a v)
  "WIDTH bits of V at A as the CPU writes them, their cycles counted"
  (declare (type u8 width) (type u32 a v))
  (let ((al (aligned width a)))
    (declare (type u32 al))
    (charge width al))
  (bus-store width a v)
  nil)

(defun arm-bus-read8 (a) (declare (type u32 a)) (bus-read 8 a))
(defun arm-bus-read16 (a) (declare (type u32 a)) (bus-read 16 a))
(defun arm-bus-read32 (a) (declare (type u32 a)) (bus-read 32 a))
(defun arm-bus-read64 (a)
  (declare (type u32 a))
  (let ((w (logand a #xFFFFFFFC)))
    (declare (type u32 w))
    (logior (arm-bus-read32 w) (ash (arm-bus-read32 (wrap 32 (+ w 4))) 32))))
(defun arm-bus-write8 (a v) (declare (type u32 a) (type u8 v)) (bus-write 8 a v) nil)
(defun arm-bus-write16 (a v) (declare (type u32 a) (type u16 v)) (bus-write 16 a v) nil)
(defun arm-bus-write32 (a v) (declare (type u32 a) (type u32 v)) (bus-write 32 a v) nil)
(defun arm-bus-write64 (a v)
  (declare (type u32 a) (type u64 v))
  (let ((w (logand a #xFFFFFFFC)))
    (bus-write 32 w (ldb (byte 32 0) v))
    (bus-write 32 (wrap 32 (+ w 4)) (ldb (byte 32 32) v)))
  nil)

;; the CPU's view, for the HLE BIOS, which runs on it
(defun cpu-read (width a)
  (declare (type u8 width) (type u32 a))
  (case width (8 (arm-bus-read8 a)) (16 (arm-bus-read16 a)) (t (arm-bus-read32 a))))
(defun cpu-write (width a v) (declare (type u8 width) (type u32 a v)) (bus-write width a v) nil)
