;;;; loop.lisp - the GameCube's run loop: interrupts taken, the Gekko's steps and exceptions, the devices' events.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A step: while MSR[EE] is set, a pending interrupt is taken first, the
;;;; external one (the PI's line: its causes with their mask, pi.lisp)
;;;; before the decrementer's ([DOLPHIN] PowerPC.cpp
;;;; CheckExternalExceptions); else the instruction at pc runs, and an
;;;; exception it raises is delivered to its vector (src/isa/ppc/oea.lisp
;;;; PPC-TAKE-EXCEPTION). Then *CPI* core cycles pass, and the events due
;;;; run (RUN-EVENTS), each with *NOW* at its own deadline. The run stops at
;;;; a limit (frames: present.lisp; instructions here) or a fault said by
;;;; whoever found it (*GC-STOP* 3).
;;;;
;;;; In a build with the recompiler (src/rec/ppcx86.lisp, the machine's
;;;; XSPE_MACHINE_REC) the instructions at the pc run a block at a time
;;;; (GC-STEPS, CPU-BLOCK): native instructions and interpreted loads, up to
;;;; an interpreted instruction that may change what the loop looks at (a
;;;; store's interrupt or event, a write of the MSR or of an SPR). A block runs
;;;; only when no event comes due before its last instruction (CPU-BLOCK-FITS),
;;;; and after an interpreted load only while none does and no interrupt is
;;;; to be taken (CPU-LOOP-ACTS-P); its instructions' cycles are counted in
;;;; order, before each interpreted one, which reads *NOW* as the step would
;;;; have left it. A run is the same recompiled and interpreted (--interp).

(in-package :sys.gc)

(defun cpu-reset (cpu)
  "the Gekko's registers 0 (the machine has one, made once: no struct is made at run time)"
  (declare (type ppu cpu))
  (dotimes (i 32)
    (setf (aref (ppu-gpr cpu) i) 0 (aref (ppu-fpr cpu) i) 0 (aref (ppu-ps1 cpu) i) 0))
  (dotimes (i 1024) (setf (aref (ppu-spr cpu) i) 0))
  (dotimes (i 16) (setf (aref (ppu-sr cpu) i) 0))
  (setf (ppu-cr cpu) 0 (ppu-lr cpu) 0 (ppu-ctr cpu) 0 (ppu-xer cpu) 0 (ppu-fpscr cpu) 0 (ppu-pc cpu) 0
        (ppu-npc cpu) 0 (ppu-reserve-valid cpu) 0 (ppu-exc cpu) 0 (ppu-msr cpu) 0 (ppu-tbo cpu) 0
        (ppu-dec-tb cpu) 0)
  nil)

(defun gc-reset ()
  "power on: the CPU and the devices; memory (MEM1, ARAM, the locked cache) holds what it holds, 0 in a
   fresh process (the console's would be undefined)"
  (cpu-reset *cpu*)
  (setq *now* 0 *insns* 0 *frames* 0 *gc-stop* 0 *frame-done* 0 *dec-pending* 0 *io-unknown-count* 0 *exc-said* 0)
  (dotimes (i 64) (setf (aref *io-unknown-seen* i) 0))
  (sched-reset)
  (pi-reset)
  (bus-reset)
  (hw-reset)
  (exi-reset)
  (si-reset)
  (dsp-reset)
  (ai-reset)
  (di-reset)
  (gx-reset)
  (vi-reset)
  nil)

(defun run-event (slot)
  (declare (type u8 slot))
  (case slot
    (0 (vi-half-line-event))
    (1 (dec-event))
    (2 (aram-dma-event))
    (3 (ai-event))
    (4 (aid-dma-event))
    (t (dsp-mail-event)))
  nil)

(defun take-interrupt (cpu)
  "an interrupt the CPU takes now -> 1, or 0 (none pending, or MSR[EE] clear)"
  (declare (type ppu cpu))
  (cond ((= (ldb (byte 1 15) (ppu-msr cpu)) 0) 0)
        ((pi-pending-p) (ppc-interrupt cpu #x500))
        ((= *dec-pending* 1) (setq *dec-pending* 0) (ppc-interrupt cpu #x900))
        (t 0)))

(declaim (type u32 *exc-said*))
(defparameter *exc-said* 0)

(defun say-exception (cpu)
  "with --log 2 or more: the first 32 exceptions the program raises, each with its instruction"
  (declare (type ppu cpu))
  (when (and (>= *fmt-verbose* 2) (< *exc-said* 32))
    (setq *exc-said* (+ *exc-said* 1))
    (say 2 "gc: exception " (udec (ppu-exc cpu)) " at " (hex (wrap 32 (ppu-pc cpu)) 8) " (word "
         (hex (ppc-bus-fetch32 (wrap 32 (ppu-pc cpu))) 8) "), msr " (hex (ppu-msr cpu) 8) ", lr "
         (hex (wrap 32 (ppu-lr cpu)) 8) ", r3 " (hex (wrap 32 (aref (ppu-gpr cpu) 3)) 8)))
  nil)

(defun cpu-exception (cpu)
  "after the Gekko ran: an exception it raised said and delivered"
  (declare (type ppu cpu))
  (unless (= (ppu-exc cpu) 0) (say-exception cpu) (ppc-take-exception cpu))
  nil)

(defun gc-step-one (cpu cpi)
  "the instruction at the pc interpreted, its CPI cycles passed"
  (declare (type ppu cpu) (type u32 cpi))
  (ppu-step cpu)
  (cpu-exception cpu)
  (setq *insns* (+ *insns* 1) *now* (+ *now* cpi))
  nil)

(declaim (notinline cpu-block cpu-block-say))
(defun cpu-block-say ()
  "at a run's end: the recompiler's counts of the machine's own (src/rec/ppcx86.lisp)"
  nil)
(defun cpu-block (cpu)
  "the recompiler's block at the pc run, its instructions counted and their cycles passed -> how many ran, 0 when
   none did (src/rec/ppcx86.lisp defines it again)"
  (declare (type ppu cpu) (ignore cpu))
  0)

(defun gc-steps (cpu cpi)
  "the instructions at the pc: a block of them where the recompiler runs one (CPU-BLOCK), else one interpreted"
  (declare (type ppu cpu) (type u32 cpi))
  (build-case (:interp (gc-step-one cpu cpi))
              (t (when (= (cpu-block cpu) 0) (gc-step-one cpu cpi))))
  nil)

;; The recompiler's blocks: the board's side of running one. Its native instructions take no step of their own,
;; so their cycles are passed before the next interpreted one runs (CPU-BLOCK-CLOCK) and after the block
(defun cpu-block-fits (n)
  "may a block of N instructions run: its last one before the run's instruction limit, and no event due after any
   instruction but the last (the loop runs the events due after each)?"
  (declare (type u32 n))
  (and (or (= *insn-limit* 0) (<= (+ *insns* n) *insn-limit*))
       (< (+ *now* (* (- n 1) *cpi*)) *next-event*)))

(defun cpu-block-budget ()
  "how many instructions may run before an event comes due or the instruction limit is reached (CPU-BLOCK-FITS)"
  (let ((ev (if (>= *now* *next-event*) 0 (+ 1 (floor (- *next-event* *now* 1) *cpi*)))))
    (declare (type u64 ev))
    (let ((n (if (= *insn-limit* 0) ev
                 (min ev (if (> *insn-limit* *insns*) (- *insn-limit* *insns*) 0)))))
      (declare (type u64 n))
      (if (> n #xFFFFFFFF) #xFFFFFFFF (wrap 32 n)))))

(defun cpu-block-clock (n)
  "N instructions of a block ran: their count and cycles"
  (declare (type u32 n))
  (setq *insns* (+ *insns* n) *now* (+ *now* (* n *cpi*)))
  nil)

(defun cpu-loop-acts-p (cpu left)
  "after an interpreted load of a block, LEFT instructions of it to run: would the loop do something before
   one of them? An interrupt to take, a stop, an event due after one of them but the last"
  (declare (type ppu cpu) (type u32 left))
  (or (/= *gc-stop* 0)
      (and (= (ldb (byte 1 15) (ppu-msr cpu)) 1) (or (pi-pending-p) (= *dec-pending* 1)))
      (>= (+ *now* (* left *cpi*)) *next-event*)))

(defun gc-run-alone ()
  "run the machine until a field ends, a limit is reached, or a fault stops it"
  (let ((cpu *cpu*) (cpi *cpi*))
    (declare (type u32 cpi))
    (run-until-frame-end (*gc-stop* *frame-done* *insns* *insn-limit* *frames* *frame-limit*)
        (progn
          (if (= (take-interrupt cpu) 0)
              (gc-steps cpu cpi)
              (setq *now* (+ *now* cpi)))
          (when (and (= *gc-stop* 0) (>= *now* *next-event*)) (run-events)))))
  nil)

(declaim (notinline gc-run gc-say-other))
(defun gc-run ()
  "GC-RUN-ALONE; a machine whose other CPU runs beside this one defines it again (src/sys/wii/lle/run.lisp)"
  (gc-run-alone)
  nil)

(defun gc-say-other ()
  "the summary's line of the machine's other CPU: none here"
  nil)
