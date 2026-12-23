;;;; bus.lisp - the GameCube's memory map: the 750's BATs in front, MEM1, the locked cache, the devices' registers.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The Gekko's loads, stores and fetches come here (src/isa/ppc/bus.lisp,
;;;; the ppc-bus switch) with an effective address, which the 750's BATs
;;;; translate (src/isa/ppc/oea.lisp PPC-TRANSLATE: data through the
;;;; DBATs, fetches through the IBATs, the address as it is in real mode).
;;;; An address no BAT maps is not described (the page table walk is not):
;;;; it is said and the run stops; the access reads 0. The physical map
;;;; ([DOLPHIN] Source/Core/Core/HW/Memmap.cpp, MMIO registration of each
;;;; device):
;;;;
;;;;   00000000-017FFFFF  MEM1, 24 MiB, big-endian (guest memory at the
;;;;                      same address)
;;;;   0C000000  CP, 0C001000 PE, 0C002000 VI, 0C004000 MI, 0C005000 DSP:
;;;;             16-bit registers (a 32-bit access is two, the high one first)
;;;;   0C003000  PI, 0C006000 DI, 0C006400 SI, 0C006800 EXI, 0C006C00 AI:
;;;;             32-bit registers (a narrower read takes its part of the
;;;;             word; a narrower write is not described but the SI's buffer's)
;;;;   0C008000  the graphics FIFO's write-gather pipe (writes, gx.lisp)
;;;;   08000000-0BFFFFFF  the EFB as the CPU reads and writes it (words, gx.lisp)
;;;;   E0000000-E0003FFF  the locked cache's 16 KiB (guest memory at +LC-MEM+: all
;;;;             the machine's memory lies below 512 MiB, a window a 32-bit host
;;;;             can give; HID2[LCE] is not checked)
;;;;
;;;; Any other physical address is not described: counted, said the first
;;;; time (64 places at most), a read gives 0. The MI's registers
;;;; (0C004000h) are kept as written, with MI_IMR (1Ch) and MI_ICR (1Eh,
;;;; W1C) routed to PI +INT-MI+ (bit 7); protection faults are not
;;;; enforced yet (a gap).
;;;;
;;;; Every access to MEM1 here, the CPU's loads, stores and fetches and the
;;;; DMAs', first checks the 4 KiB pages it lands on for copies GX keeps on
;;;; the GPU (ISA.GX:GX-TOUCH, src/isa/gx/state.lisp): one there that the
;;;; access overlaps is written back before it, as the console's copy would
;;;; have been in memory all along.

(in-package :sys.gc)

(defconstant +mem1-size+ #x01800000)
(defconstant +mem2-base+ #x10000000)
(defconstant +mem2-size+ #x04000000)
(defconstant +lc-base+ #xE0000000)
(defconstant +lc-size+ #x4000)
(defconstant +lc-mem+ #x03000000)       ; behind ARAM (dsp.lisp)
(own-memory (+lc-mem+ +lc-size+))

(declaim (type (simple-array (unsigned-byte 16) (64)) *mi-regs*) (type u64 *gc-unmapped*) (type u8 *bat-said*))
(defparameter *mi-regs* (make-array 64 :element-type '(unsigned-byte 16) :initial-element 0))
(defparameter *gc-unmapped* 0)         ; accesses no device answered
(defparameter *bat-said* 0)

(defun mi-update-irq ()
  "drive PI +INT-MI+ (bit 7) from MI_IMR (1Ch) & MI_ICR (1Eh)"
  (pi-set +int-mi+ (if (/= (logand (aref *mi-regs* #x0E) (aref *mi-regs* #x0F)) 0) 1 0))
  nil)

(defun mi-raise-irq (bits)
  "latch BITS into MI_ICR (1Eh) and update PI +INT-MI+"
  (declare (type u16 bits))
  (setf (aref *mi-regs* #x0F) (logior (aref *mi-regs* #x0F) bits))
  (mi-update-irq)
  nil)

(defun mi-read16 (off)
  (declare (type u32 off))
  (if (< off #x80)
      (aref *mi-regs* (ash off -1))
      (progn (io-unknown +dev-mi+ off 16 0 0) 0)))

(defun mi-write16 (off v)
  (declare (type u32 off) (type u16 v))
  (if (< off #x80)
      (case off
        (#x1C (setf (aref *mi-regs* #x0E) v)
              (mi-update-irq))
        (#x1E (setf (aref *mi-regs* #x0F) (logandc2 (aref *mi-regs* #x0F) v))
              (mi-update-irq))
        (t (setf (aref *mi-regs* (ash off -1)) v)))
      (io-unknown +dev-mi+ off 16 1 v))
  nil)

(defun bus-reset ()
  (dotimes (i 64) (setf (aref *mi-regs* i) 0))
  (mi-update-irq)
  (setq *gc-unmapped* 0 *bat-said* 0)
  nil)

(defun unmapped (pa width write value)
  (declare (type u32 pa value) (type u8 width write))
  (setq *gc-unmapped* (+ *gc-unmapped* 1))
  (io-unknown +dev-bus+ pa width write value)
  nil)

;;; the devices' registers by physical address

(defun io16-read (pa)
  "a 16-bit device register at PA (#x0C00xxxx)"
  (declare (type u32 pa))
  (let ((blk (logand (ash pa -12) #xFFFFF)) (off (logand pa #xFFF)))
    (declare (type u32 blk off))
    (case blk
      (#x0C000 (cp-read16 off))
      (#x0C001 (pe-read16 off))
      (#x0C002 (vi-read16 off))
      (#x0C004 (mi-read16 off))
      (#x0C005 (dsp-read16 off))
      (t (unmapped pa 16 0 0) 0))))

(defun io16-write (pa v)
  (declare (type u32 pa) (type u16 v))
  (let ((blk (logand (ash pa -12) #xFFFFF)) (off (logand pa #xFFF)))
    (declare (type u32 blk off))
    (case blk
      (#x0C000 (cp-write16 off v))
      (#x0C001 (pe-write16 off v))
      (#x0C002 (vi-write16 off v))
      (#x0C004 (mi-write16 off v))
      (#x0C005 (dsp-write16 off v))
      (t (unmapped pa 16 1 v))))
  nil)

(defun io32-read (pa)
  "a 32-bit device register at PA (#x0C003xxx, #x0C006xxx)"
  (declare (type u32 pa))
  (let ((off (logand pa #xFFF)))
    (declare (type u32 off))
    (cond ((= (logand pa #xFFFFF000) #x0C003000) (pi-read32 off))
          ((< off #x400) (di-read32 off))
          ((< off #x800) (si-read32 (- off #x400)))
          ((< off #xC00) (exi-read32 (- off #x800)))
          (t (ai-read32 (- off #xC00))))))

(defun io32-write (pa v)
  (declare (type u32 pa v))
  (let ((off (logand pa #xFFF)))
    (declare (type u32 off))
    (cond ((= (logand pa #xFFFFF000) #x0C003000) (pi-write32 off v))
          ((< off #x400) (di-write32 off v))
          ((< off #x800) (si-write32 (- off #x400) v))
          ((< off #xC00) (exi-write32 (- off #x800) v))
          (t (ai-write32 (- off #xC00) v))))
  nil)

;; Hollywood register hooks (0D000000h / 0D800000h): src/sys/wii/hollywood.lisp defines them again
(declaim (notinline hw-reset hw-read32 hw-write32 hw-update-irqs hw-di-irq))
(defun hw-reset () nil)
(defun hw-update-irqs () nil)
(defun hw-di-irq (on) (declare (type u8 on) (ignore on)) nil)
(defun hw-read32 (off) (declare (type u32 off)) (unmapped (logior #x0D000000 off) 32 0 0) 0)
(defun hw-write32 (off v) (declare (type u32 off v)) (unmapped (logior #x0D000000 off) 32 1 v) nil)

(defmacro io32-p (pa)
  `(let ((b (logand ,pa #xFFFFF000)))
     (or (= b #x0C003000) (= b #x0C006000) (and (= +gc-wii+ 1) (= b #x0D006000)))))
(defmacro io16-p (pa)
  `(let ((b (logand ,pa #xFFFFF000)))
     (or (= b #x0C000000) (= b #x0C001000) (= b #x0C002000) (= b #x0C004000) (= b #x0C005000))))
(defmacro hw-p (pa)
  `(and (= +gc-wii+ 1)
        (let ((b (logand ,pa #xFFFFF000)))
          (or (= b #x0D000000) (= b #x0D800000)
              (= b #x0D010000) (= b #x0D810000)
              (= b #x0D020000) (= b #x0D820000)
              (= b #x0D030000) (= b #x0D830000)
              (= b #x0D040000) (= b #x0D840000)
              (= b #x0D050000) (= b #x0D850000)
              (= b #x0D060000) (= b #x0D860000)
              (= b #x0D070000) (= b #x0D870000)
              (= b #x0D080000) (= b #x0D880000)))))
(defmacro mem1-p (pa n) `(<= (+ ,pa ,(floor n 8)) +mem1-size+))
(defmacro mem2-p (pa n)
  `(and (= +gc-wii+ 1) (>= ,pa +mem2-base+) (<= (+ ,pa ,(floor n 8)) (+ +mem2-base+ +mem2-size+))))
(defmacro lc-p (pa n) `(and (>= ,pa +lc-base+) (<= (+ ,pa ,(floor n 8)) (+ +lc-base+ +lc-size+))))
;;; ---- code for the recompiler's blocks (src/rec/ppcx86.lisp, loop.lisp) ------------------------------------
;;; A block holds the Gekko's code where its fetch is translated as the IPL leaves the BATs, MEM1 at 80000000h
;;; (cached) and C0000000h (uncached): an effective address whose physical one is its low 30 bits, in MEM1
;;; (CODE-BLOCK-P), so a block keyed by its effective address holds the same code whatever BATs map it so; code in
;;; real mode or mapped otherwise is interpreted. A block ends at a 128 KiB boundary, a BAT's smallest block. The
;;; recompiler marks the 256-byte lines of MEM1 it read code from (*CODE-LINES*); a store to one (the CPU, a DSP or
;;; EXI DMA, all through MEM1-WRITE) unmarks it and queues it (*CODE-DIRTY*), and the recompiler drops the blocks
;;; at both its effective addresses before it runs another (CODE-DIRTY-NEXT), every block when more lines were
;;; stored to than the queue holds, as the N64's RDRAM does (src/sys/n64/rdram.lisp). GX's copies into MEM1, which
;;; a GPU host may keep in its own images, say the memory they cover when they run (ISA.GX:GX-COPIED, below). A
;;; build whose CPU runs in its interpreter only (the interp switch) marks and drops nothing.

(defconstant +code-lines+ (ash +mem1-size+ -8))
(defconstant +code-queue+ 64)
(defconstant +code-none+ #xFFFFFFFF)     ; CODE-DIRTY-NEXT: no line of code was stored to
(defconstant +code-all+ #xFFFFFFFE)      ; more were than the queue holds: every block dropped
(defmacro define-code-lines ()
  `(progn
     (declaim (type (simple-array u8 (,+code-lines+)) *code-lines*)
              (type (simple-array u32 (,+code-queue+)) *code-dirty*))
     (defparameter *code-lines* (make-array ,+code-lines+ :element-type 'u8 :initial-element 0)
       "1 for each 256-byte line of MEM1 a block holds code of")
     (defparameter *code-dirty* (make-array ,+code-queue+ :element-type 'u32 :initial-element 0)
       "the marked lines stored to since the recompiler last looked")))
(define-code-lines)
(declaim (type u8 *code-ndirty* *code-taken* *code-overflow* *code-stored*))
(defparameter *code-ndirty* 0)
(defparameter *code-taken* 0 "the queued lines CODE-DIRTY-NEXT gave since the last store to a marked one")
(defparameter *code-overflow* 0 "1: more lines were stored to than *CODE-DIRTY* holds")
(defparameter *code-stored* 0 "1 once a store reached a line of code, until the recompiler drops its blocks")

(defun code-block-p (ea)
  "may a block hold the Gekko's instruction at EA? Its fetch translated to EA's low 30 bits, in MEM1 (above)"
  (declare (type u32 ea))
  (let ((pa (logand ea #x3FFFFFFF)))
    (and (>= ea #x80000000) (< pa +mem1-size+) (= (ppc-translate *cpu* ea 1) pa))))

(defun code-read (ea)
  "the instruction word at EA, a block's (CODE-BLOCK-P), as the fetch reads it from MEM1; its line marked"
  (declare (type u32 ea))
  (let ((pa (logand ea #x3FFFFFFF)))
    (declare (type u32 pa))
    (when (< pa +mem1-size+)
      (setf (aref *code-lines* (ash pa -8)) 1)
      (isa.gx:gx-touch *gx* pa 4))
    (mem-read 32 pa)))

(defun code-stored (pa)
  "a store at PA in MEM1: a line a block holds code of unmarked and queued"
  (declare (type u32 pa))
  (let ((ln (ash pa -8)))
    (when (and (< ln +code-lines+) (/= (aref *code-lines* ln) 0))
      (setf (aref *code-lines* ln) 0)
      (if (< *code-ndirty* +code-queue+)
          (setf (aref *code-dirty* *code-ndirty*) ln *code-ndirty* (+ *code-ndirty* 1))
          (setq *code-overflow* 1))
      (setq *code-stored* 1)))
  nil)

(defun isa.gx:gx-copied (g pa bytes)
  "GX copied BYTES from PA (src/isa/gx/copy.lisp): the lines of code there stored to (CODE-STORED)"
  (declare (type isa.gx:flipper g) (type u32 pa bytes) (ignorable g pa bytes))
  (build-case
    (:interp nil)
    (t (unless (= bytes 0)
         (loop for ln of-type u32 from (ash pa -8) to (ash (+ pa bytes -1) -8)
               while (< ln +code-lines+)
               do (code-stored (ash ln 8))))))
  nil)

(defun code-dirty-next ()
  "the physical address of the next line of code a store reached since the last call, +CODE-NONE+ when none,
   +CODE-ALL+ when every block is to be dropped"
  (cond ((= *code-overflow* 1)
         (setq *code-overflow* 0 *code-ndirty* 0 *code-taken* 0)
         +code-all+)
        ((< *code-taken* *code-ndirty*)
         (let ((ln (aref *code-dirty* *code-taken*)))
           (setq *code-taken* (+ *code-taken* 1))
           (ash ln 8)))
        (t (setq *code-ndirty* 0 *code-taken* 0) +code-none+)))

;; an access of N bits to MEM1 at PA: GX's copies kept on the GPU there written back first, then the access; a
;; store to a line of code queued for the recompiler (above)
(defmacro mem1-read (n pa) `(progn (isa.gx:gx-touch *gx* ,pa ,(floor n 8)) (mem-read ,n ,pa)))
(defmacro mem1-write (n pa v)
  `(progn (isa.gx:gx-touch *gx* ,pa ,(floor n 8))
          (build-case (:interp nil) (t (code-stored ,pa)))
          (mem-write ,n ,pa ,v)))
(defmacro mem2-read (n pa) `(progn (isa.gx:gx-touch *gx* ,pa ,(floor n 8)) (mem-read ,n ,pa)))
(defmacro mem2-write (n pa v) `(progn (isa.gx:gx-touch *gx* ,pa ,(floor n 8)) (mem-write ,n ,pa ,v)))
(defmacro lc-read (n pa) `(mem-read ,n (+ +lc-mem+ (logand ,pa (- +lc-size+ 1)))))
(defmacro lc-write (n pa v) `(mem-write ,n (+ +lc-mem+ (logand ,pa (- +lc-size+ 1))) ,v))
(defmacro pipe-p (pa) `(= (logand ,pa #xFFFFF000) #x0C008000))

;;; physical accesses (the DMAs' too)

(defun gc-read32 (pa)
  (declare (type u32 pa))
  (cond ((mem1-p pa 32) (mem1-read 32 pa))
        ((mem2-p pa 32) (mem2-read 32 pa))
        ((lc-p pa 32) (lc-read 32 pa))
        ((hw-p pa) (hw-read32 (logand pa #xFFFFC)))
        ((io32-p pa) (io32-read (logand pa #xFFFFFFFC)))
        ((io16-p pa) (logior (ash (io16-read pa) 16) (io16-read (+ pa 2))))
        ((efb-p pa) (efb-read32 pa))
        (t (unmapped pa 32 0 0) 0)))

(defun gc-read16 (pa)
  (declare (type u32 pa))
  (cond ((mem1-p pa 16) (mem1-read 16 pa))
        ((mem2-p pa 16) (mem2-read 16 pa))
        ((lc-p pa 16) (lc-read 16 pa))
        ((hw-p pa) (ldb (byte 16 (- 16 (* 8 (logand pa 2)))) (hw-read32 (logand pa #xFFFFC))))
        ((io16-p pa) (io16-read pa))
        ((io32-p pa) (ldb (byte 16 (- 16 (* 8 (logand pa 2)))) (io32-read (logand pa #xFFFFFFFC))))
        (t (unmapped pa 16 0 0) 0)))

(defun gc-read8 (pa)
  (declare (type u32 pa))
  (cond ((mem1-p pa 8) (mem1-read 8 pa))
        ((mem2-p pa 8) (mem2-read 8 pa))
        ((lc-p pa 8) (lc-read 8 pa))
        ((hw-p pa) (ldb (byte 8 (- 24 (* 8 (logand pa 3)))) (hw-read32 (logand pa #xFFFFC))))
        ((io16-p pa) (ldb (byte 8 (- 8 (* 8 (logand pa 1)))) (io16-read (logand pa #xFFFFFFFE))))
        ((io32-p pa) (ldb (byte 8 (- 24 (* 8 (logand pa 3)))) (io32-read (logand pa #xFFFFFFFC))))
        (t (unmapped pa 8 0 0) 0)))

(defun gc-read64 (pa)
  (declare (type u32 pa))
  (cond ((mem1-p pa 64) (mem1-read 64 pa))
        ((mem2-p pa 64) (mem2-read 64 pa))
        ((lc-p pa 64) (lc-read 64 pa))
        (t (logior (ash (gc-read32 pa) 32) (gc-read32 (+ pa 4))))))

(defun gc-write32 (pa v)
  (declare (type u32 pa v))
  (cond ((mem1-p pa 32) (mem1-write 32 pa v))
        ((mem2-p pa 32) (mem2-write 32 pa v))
        ((lc-p pa 32) (lc-write 32 pa v))
        ((pipe-p pa) (gx-fifo-write 4 v))
        ((efb-p pa) (efb-write32 pa v))
        ((hw-p pa) (hw-write32 (logand pa #xFFFFC) v))
        ((io32-p pa) (io32-write (logand pa #xFFFFFFFC) v))
        ((io16-p pa) (io16-write pa (ash v -16)) (io16-write (+ pa 2) (logand v #xFFFF)))
        (t (unmapped pa 32 1 v)))
  nil)

(defun gc-write16 (pa v)
  (declare (type u32 pa) (type u16 v))
  (cond ((mem1-p pa 16) (mem1-write 16 pa v))
        ((mem2-p pa 16) (mem2-write 16 pa v))
        ((lc-p pa 16) (lc-write 16 pa v))
        ((pipe-p pa) (gx-fifo-write 2 v))
        ((hw-p pa)
         (let* ((off (logand pa #xFFFFC)) (old (hw-read32 off)) (sh (- 16 (* 8 (logand pa 2)))))
           (declare (type u32 off old))
           (hw-write32 off (logior (logandc2 old (ash #xFFFF sh)) (ash v sh)))))
        ((io16-p pa) (io16-write pa v))
        ((io32-p pa)
         (let* ((w (logand pa #xFFFFFFFC)) (old (io32-read w)) (sh (- 16 (* 8 (logand pa 2)))))
           (declare (type u32 w old))
           (io32-write w (logior (logandc2 old (ash #xFFFF sh)) (ash v sh)))))
        (t (unmapped pa 16 1 v)))
  nil)

(defun gc-write8 (pa v)
  (declare (type u32 pa) (type u8 v))
  (cond ((mem1-p pa 8) (mem1-write 8 pa v))
        ((mem2-p pa 8) (mem2-write 8 pa v))
        ((lc-p pa 8) (lc-write 8 pa v))
        ((pipe-p pa) (gx-fifo-write 1 v))
        ((hw-p pa)
         (let* ((off (logand pa #xFFFFC)) (old (hw-read32 off)) (sh (- 24 (* 8 (logand pa 3)))))
           (declare (type u32 off old))
           (hw-write32 off (logior (logandc2 old (ash #xFF sh)) (ash v sh)))))
        ((io16-p pa)
         (let* ((w (logand pa #xFFFFFFFE)) (old (io16-read w)) (sh (- 8 (* 8 (logand pa 1)))))
           (declare (type u32 w) (type u16 old))
           (io16-write w (logior (logandc2 old (ash #xFF sh)) (ash v sh)))))
        ((io32-p pa)
         (let* ((w (logand pa #xFFFFFFFC)) (old (io32-read w)) (sh (- 24 (* 8 (logand pa 3)))))
           (declare (type u32 w old))
           (io32-write w (logior (logandc2 old (ash #xFF sh)) (ash v sh)))))
        (t (unmapped pa 8 1 v)))
  nil)

(defun gc-write64 (pa v)
  (declare (type u32 pa) (type u64 v))
  (cond ((mem1-p pa 64) (mem1-write 64 pa v))
        ((mem2-p pa 64) (mem2-write 64 pa v))
        ((lc-p pa 64) (lc-write 64 pa v))
        ((pipe-p pa) (gx-fifo-write 8 v))
        (t (gc-write32 pa (ash v -32)) (gc-write32 (+ pa 4) (logand v #xFFFFFFFF))))
  nil)

;;; the CPU's accesses: translated first

(defconstant +no-pa+ #xFFFFFFFF)       ; a miss: reads 0, writes go nowhere

(defun bat-miss (ea fetch)
  "EA maps through no BAT: said once, the run stops"
  (declare (type u32 ea) (type u8 fetch))
  (when (= *bat-said* 0)
    (setq *bat-said* 1)
    (if (= fetch 1)
        (say 0 "gc: the fetch at " (hex ea 8) " maps through no IBAT (MSR " (hex (ppu-msr *cpu*) 8)
             "): the page table walk is not described, the run stops")
        (say 0 "gc: the access at " (hex ea 8) " maps through no DBAT (MSR " (hex (ppu-msr *cpu*) 8) ", pc "
             (hex (wrap 32 (ppu-pc *cpu*)) 8) "): the page table walk is not described, the run stops")))
  (setq *gc-stop* 3)
  +no-pa+)

(defun data-pa (ea)
  (declare (type u32 ea))
  (let ((pa (ppc-translate *cpu* ea 0)))
    (declare (type u64 pa))
    (if (= pa +ppc-no-bat+) (bat-miss ea 0) pa)))

(defun ppc-bus-read8 (a) (declare (type u32 a)) (let ((pa (data-pa a))) (if (= pa +no-pa+) 0 (gc-read8 pa))))
(defun ppc-bus-read16 (a) (declare (type u32 a)) (let ((pa (data-pa a))) (if (= pa +no-pa+) 0 (gc-read16 pa))))
(defun ppc-bus-read32 (a) (declare (type u32 a)) (let ((pa (data-pa a))) (if (= pa +no-pa+) 0 (gc-read32 pa))))
(defun ppc-bus-read64 (a) (declare (type u32 a)) (let ((pa (data-pa a))) (if (= pa +no-pa+) 0 (gc-read64 pa))))
(defun ppc-bus-write8 (a v)
  (declare (type u32 a) (type u8 v))
  (let ((pa (data-pa a))) (unless (= pa +no-pa+) (gc-write8 pa v))) nil)
(defun ppc-bus-write16 (a v)
  (declare (type u32 a) (type u16 v))
  (let ((pa (data-pa a))) (unless (= pa +no-pa+) (gc-write16 pa v))) nil)
(defun ppc-bus-write32 (a v)
  (declare (type u32 a) (type u32 v))
  (let ((pa (data-pa a))) (unless (= pa +no-pa+) (gc-write32 pa v))) nil)
(defun ppc-bus-write64 (a v)
  (declare (type u32 a) (type u64 v))
  (let ((pa (data-pa a))) (unless (= pa +no-pa+) (gc-write64 pa v))) nil)

;; a machine's own memory that code is fetched from, beside the ones below: the word at PA, or 100000000h for none
(declaim (notinline gc-fetch-other))
(defun gc-fetch-other (pa)
  (declare (type u32 pa) (ignore pa))
  (the u64 #x100000000))

;; a fetch: through the IBATs, from MEM1, MEM2 (on Wii), the locked cache or what GC-FETCH-OTHER has
(defun ppc-bus-fetch32 (a)
  (declare (type u32 a))
  (let ((pa (ppc-translate *cpu* a 1)))
    (declare (type u64 pa))
    (cond ((= pa +ppc-no-bat+) (bat-miss a 1) 0)
          ((mem1-p pa 32) (mem1-read 32 (wrap 32 pa)))
          ((mem2-p pa 32) (mem2-read 32 (wrap 32 pa)))
          ((lc-p pa 32) (lc-read 32 (wrap 32 pa)))
          ((< (gc-fetch-other (wrap 32 pa)) #x100000000) (wrap 32 (gc-fetch-other (wrap 32 pa))))
          (t (when (= (logand *bat-said* 2) 0)
               (setq *bat-said* (logior *bat-said* 2))
               (say 0 "gc: a fetch at " (hex a 8) " reads physical " (hex pa 8)
                    ", which holds no code (not MEM1): the run stops"))
             (setq *gc-stop* 3)
             0))))
