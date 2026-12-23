;;;; bus.lisp - the ARM9's memory map: its TCMs, main memory, the shared work RAM, the registers, the palettes, VRAM, the OAM.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Every load, store and fetch of the ARM9 comes here (the a32-bus switch,
;;;; src/isa/a32/bus.lisp: ARM-BUS-READ8 .. ARM-BUS-WRITE64 defined again).
;;;; The map is GBATEK's "DS Memory Map" *(unverified)*, as [SCARLETNX-NDS]
;;;; src/nds/board/memory.c has it:
;;;;
;;;;   00000000h  the ITCM, 32 KiB through its virtual size (CP15 c9,c1,1), when
;;;;              CP15's control bit 18 has it on
;;;;   any        the DTCM, 16 KiB through its virtual size from its base (CP15
;;;;              c9,c1,0), when control bit 16 has it on; the ITCM before it
;;;;   02000000h  main memory, 4 MiB, mirrored to 02FFFFFFh
;;;;   03000000h  the shared work RAM as WRAMCNT gives the ARM9 its share: 32 KiB
;;;;              (0), the second 16 KiB (1), the first (2), none (3), mirrored
;;;;   04000000h  the registers (io.lisp)
;;;;   05000000h  the palettes, 2 KiB, mirrored
;;;;   06000000h  VRAM as the banks are mapped (vram.lisp)
;;;;   07000000h  the OAM, 2 KiB, mirrored
;;;;   FFFF0000h  the BIOS: no image is read (the HLE BIOS is not code), its data reads 0
;;;;   08000000h  the GBA slot, to 0AFFFFFFh: --gba-card's cartridge, else empty (SLOT-READ, gbaslot.lisp)
;;;;
;;;; and nothing elsewhere: a read gives 0, a write
;;;; is lost. The ARM946E-S's bus has no unaligned access: a halfword's or a
;;;; word's address drops its low bits here (the rotation of an unaligned LDR
;;;; is the CPU's, the model's). The ARM9's 8-bit writes to the palettes,
;;;; VRAM and the OAM are lost, GBATEK *(unverified)*. The TCMs are the
;;;; processor's own: a DMA channel is on the bus and does not see them
;;;; (DMA-READ, DMA-WRITE: below main memory nothing, under the DTCM what is
;;;; there), as [SCARLETNX-NDS] src/nds/board/dma.c has it.

(in-package :sys.nds)

;;; ---- CP15's registers the map reads (cpu.lisp writes them) -------------------------------------------

(declaim (type u32 *cp15-control* *cp15-dtcm* *cp15-itcm* *wramcnt*))
(defparameter *cp15-control* #x00012078) ; the reset value, GBATEK *(unverified)*; boot.lisp sets the firmware's
(defparameter *cp15-dtcm* 0)
(defparameter *cp15-itcm* 0)
(defparameter *wramcnt* 3)

(defmacro tcm-size (reg) `(ash #x200 (ldb (byte 5 1) ,reg)))

(defun tcm-addr (a)
  "the store's address of A in the ITCM or the DTCM, 0 when neither has it"
  (declare (type u32 a))
  (cond ((and (logbitp 18 *cp15-control*) (< a (tcm-size *cp15-itcm*)))
         (+ +itcm-store+ (logand a (- +itcm-size+ 1))))
        ((and (logbitp 16 *cp15-control*)
              (let ((base (logand *cp15-dtcm* #xFFFFF000)))
                (and (>= a base) (< (- a base) (tcm-size *cp15-dtcm*)))))
         (+ +dtcm-store+ (logand (- a (logand *cp15-dtcm* #xFFFFF000)) (- +dtcm-size+ 1))))
        (t 0)))

(defun mem-addr (a)
  "the guest address of the memory that bus address A (not a register, not a TCM) shows, 0 for none"
  (declare (type u32 a))
  (case (ash a -24)
    (2 (+ +main-base+ (logand a (- +main-size+ 1))))
    (3 (case *wramcnt*
         (0 (+ +wram-base+ (logand a #x7FFF)))
         (1 (+ +wram-base+ #x4000 (logand a #x3FFF)))
         (2 (+ +wram-base+ (logand a #x3FFF)))
         (t 0)))
    (5 (+ +pal-base+ (logand a #x7FF)))
    (6 (vram-cpu-addr a))
    (7 (+ +oam-base+ (logand a #x7FF)))
    (t 0)))

(declaim (type u16 *exmemcnt*))
(defparameter *exmemcnt* #xE880)         ; EXMEMCNT (io.lisp): bit 7 the GBA slot the ARM7's, bit 11 the card's
(declaim (type u8 *exmemcnt7*))
(defparameter *exmemcnt7* 0)             ; the ARM7's own low 7 bits of it (io7.lisp): its GBA slot's wait times

(defmacro card-cpu ()
  "the CPU that has the card slot: with an ARM7 that runs its program, as EXMEMCNT's bit 11 says; else the ARM9"
  '(if (and (= *arm7-lle* 1) (logbitp 11 *exmemcnt*)) 1 0))

(defun slot-read (width a cpu)
  "WIDTH bits at A, where CPU (0 the ARM9, 1 the ARM7) has no memory: the GBA slot. Its ROM's bus
   (08000000h-09FFFFFFh) gives the cartridge's image (gbaslot.lisp); past its end, and with the slot empty, the bus
   keeps the address: each halfword A >> 1 ORed with what decays on the bus at the ROM's wait time, bits 2-3 of CPU's
   own EXMEMCNT (melonDS's SetGBASlotTimings). Its save memory's (0A000000h) is read a byte at a time from A up, as
   [MELONDS] does, FFh where there is none; the CPU EXMEMCNT's bit 7 does not give the slot reads 0 ([MELONDS]'s
   GBACartSlot, its NDS::ARM9Read and ARM7Read)"
  (declare (type u8 width cpu) (type u32 a))
  (cond ((/= (ldb (byte 1 7) *exmemcnt*) cpu) 0)
        ((= (ash a -25) 4)
         (let ((o (logand a #x1FFFFFE))
               (decay (case (ldb (byte 2 2) (if (= cpu 0) *exmemcnt* *exmemcnt7*)) (0 #xFE08) (3 #xFFFF) (t 0))))
           (declare (type u32 o decay))
           (case width
             (8 (logand (let ((v (gba-rom-half o decay))) (if (logbitp 0 a) (ash v -8) v)) #xFF))
             (16 (gba-rom-half o decay))
             (t (logior (gba-rom-half o decay) (ash (gba-rom-half (+ o 2) decay) 16))))))
        ((= (ash a -24) 10)
         (let ((v 0))
           (declare (type u32 v))
           (dotimes (i (ash width -3)) (setq v (logior v (ash (gba-save-read (+ a i)) (* 8 i)))))
           v))
        (t 0)))

(defun slot-write (width a v cpu)
  "WIDTH bits of V at A, where CPU has no memory: the GBA slot's, when EXMEMCNT's bit 7 gives CPU the slot. The save
   memory takes them a byte at a time from A up; its ROM's space takes no byte write ([MELONDS]'s NDS::ARM9Write8)"
  (declare (type u8 width cpu) (type u32 a v))
  (when (= (ldb (byte 1 7) *exmemcnt*) cpu)
    (cond ((= (ash a -24) 10)
           (dotimes (i (ash width -3)) (gba-card-write (+ a i) (logand (ash v (- (* 8 i))) #xFF))))
          ((/= width 8) (gba-card-write a (logand v #xFF)))))
  nil)

;;; ---- code for the recompiler's blocks (src/rec/a32x86.lisp, src/sys/gbads/cpu.lisp) ---------------------
;;; A block holds the ARM9's code from main memory's first mirror (02000000h-023FFFFFh) and the ITCM's first one
;;; (0-7FFFh, CP15 turning it on), but where the DTCM lies over it; code anywhere else (a mirror, the shared work
;;; RAM WRAMCNT moves, VRAM, the DTCM) is interpreted. The lines of code (src/sys/gbads/board.lisp) are main
;;; memory's 4-byte lines, then the ITCM's, by the store's address (CODE-STORE-LINE): a store to one, by either
;;; CPU, a DMA or the HLE ARM7, drops the blocks that hold its code; a change of CP15's TCMs (cpu.lisp) drops
;;; every block. The ARM9's clock of a block's instructions is two a cycle (src/sys/gbads/cpu.lisp's INSN-CLOCK).

(defconstant +code-main-lines+ (ash +main-size+ (- +code-line-shift+)))
(eval-when (:compile-toplevel :load-toplevel :execute)
  (unless (= +code-lines+ (+ +code-main-lines+ (ash +itcm-size+ (- +code-line-shift+))))
    (error "+CODE-LINES+ (base.lisp) is ~D: main memory's and the ITCM's ~D-byte lines are ~D" +code-lines+
           (ash 1 +code-line-shift+) (+ +code-main-lines+ (ash +itcm-size+ (- +code-line-shift+))))))

(defun code-store-line (g)
  "the line of code of the memory's address G (a store's: MEM-ADDR's, TCM-ADDR's), +CODE-LINES+ for none"
  (declare (type u32 g))
  (cond ((and (>= g +main-base+) (< g (+ +main-base+ +main-size+))) (ash (- g +main-base+) (- +code-line-shift+)))
        ((and (>= g +itcm-store+) (< g (+ +itcm-store+ +itcm-size+)))
         (+ +code-main-lines+ (ash (- g +itcm-store+) (- +code-line-shift+))))
        (t +code-lines+)))

(defmacro plain-write (width g v)
  `(unless (= ,g 0) (code-store (code-store-line ,g)) (mark-picture ,g) (mem-wr ,width ,g ,v)))

;;; ---- the ARM9's accesses -----------------------------------------------------------------------------

(defun bus-read (width a)
  "WIDTH (8, 16, 32) bits at A as the ARM9 reads them, A aligned to the width"
  (declare (type u8 width) (type u32 a))
  (let ((t0 (tcm-addr a)))
    (cond ((/= t0 0) (mem-rd width t0))
          ((= (ash a -24) 4) (io-read width a))
          ((build-case (:services nil) (t (= (ash a -12) #xFFFF0))) (mem-rd width (+ +bios9-store+ (logand a #xFFF))))
          (t (let ((g (mem-addr a))) (if (= g 0) (slot-read width a 0) (mem-rd width g)))))))

(defun peek (width a)
  "a read for a stop's report (src/sys/gbads/cpu.lisp): the ARM9's, as BUS-READ gives it"
  (declare (type u8 width) (type u32 a))
  (bus-read width a))

(defun code-block-p (a)
  "may a block hold the ARM9's instruction at A? The ITCM's first mirror, main memory's first mirror where no
   TCM lies (above)"
  (declare (type u32 a))
  (let ((t0 (tcm-addr a)))
    (if (/= t0 0)
        (and (< t0 +dtcm-store+) (< a +itcm-size+))
        (and (>= a +main-base+) (< a (+ +main-base+ +main-size+))))))

(defun code-line (a)
  "the line of code the ARM9 fetches at A from (CODE-STORE-LINE)"
  (declare (type u32 a))
  (let ((t0 (tcm-addr a)))
    (code-store-line (if (/= t0 0) t0 (mem-addr a)))))

(defun code-line-address (ln)
  "line LN's first byte where a block reads it: main memory's first mirror, the ITCM's"
  (declare (type u32 ln))
  (if (< ln +code-main-lines+)
      (+ +main-base+ (ash ln +code-line-shift+))
      (ash (- ln +code-main-lines+) +code-line-shift+)))

(defun fetch-cycles (pc n bytes)
  "the cycles N instructions of the ARM9 take, two a cycle from *HALF* (INSN-CLOCK)"
  (declare (type u32 pc n bytes) (ignore pc bytes))
  (ash (+ *half* n) -1))

(defun fetch-take (pc n bytes)
  "the cycles of FETCH-CYCLES taken, as N steps' INSN-CLOCK would"
  (declare (type u32 pc n bytes) (ignore pc bytes))
  (let ((h (+ *half* n)))
    (declare (type u32 h))
    (setq *cycles* (+ *cycles* (ash h -1)) *half* (logand h 1)))
  nil)

;; --watch: a write to the word watched (cpu.lisp says it, with the pc)
(declaim (notinline watch-say))
(defun watch-say (width a v) (declare (type u8 width) (type u32 a v) (ignore width a v)) nil)

(defun bus-write (width a v)
  "WIDTH bits of V at A as the ARM9 writes them"
  (declare (type u8 width) (type u32 a v))
  (when (and (/= *opt-watch* 0) (= (logand a #xFFFFFFFC) (logand *opt-watch* #xFFFFFFFC)))
    (watch-say width a v))
  (let ((t0 (tcm-addr a)))
    (cond ((/= t0 0) (code-store (code-store-line t0)) (mem-wr width t0 v))
          ((= (ash a -24) 4) (io-write width a v))
          ((and (= width 8) (>= (ash a -24) 5) (<= (ash a -24) 7)) nil)
          (t (let ((g (mem-addr a))) (if (= g 0) (slot-write width a v 0) (plain-write width g v))))))
  nil)

;;; ---- the bus without the TCMs: DMA, and what the HLE ARM7 reads and writes ----------------------------

(defun dma-read (width a)
  "WIDTH bits at A as a DMA channel or the ARM7 reads them: no TCM; below main memory 0"
  (declare (type u8 width) (type u32 a))
  (cond ((= (ash a -24) 4) (io-read width a))
        (t (let ((g (mem-addr a))) (if (= g 0) (slot-read width a 0) (mem-rd width g))))))

(defun dma-write (width a v)
  (declare (type u8 width) (type u32 a v))
  (cond ((= (ash a -24) 4) (io-write width a v))
        ((and (= width 8) (>= (ash a -24) 5) (<= (ash a -24) 7)) nil)
        (t (let ((g (mem-addr a))) (if (= g 0) (slot-write width a v 0) (plain-write width g v)))))
  nil)
