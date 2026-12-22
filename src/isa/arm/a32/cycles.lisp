;;;; cycles.lisp - the cycles an AArch32 core spends off the bus, as facts of its model, and the interpreter's count.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; An instruction's time is its accesses, which the machine's bus counts at
;;;; its regions' waits, and its internal cycles, which are the core's
;;;; ([ARM7TDMITRM] chapter 6, "Instruction Cycle Timings"). *A32-IDLE* has
;;;; them by model, as src/isa/m6502/cost.lisp has a 6502's: the least an
;;;; instruction takes, and by name what may come on top:
;;;;
;;;;   :multiplier  0 to 3 more, by how many of the multiplier's high bytes
;;;;                say anything (mul.lisp's MULTIPLIER-CYCLES-FORM, which the
;;;;                multiplies' bodies add to ARM-IDLE as they run)
;;;;
;;;; The console agrees for every load, store, MUL and MLA of [MGBASUITE]
;;;; (tests/sys/gba, gba_suite). After an internal cycle the next fetch is
;;;; no longer in sequence: the machine's (ARM-IDLE-CYCLES).
;;;;
;;;; A taken branch has no internal cycle. It fetches two instructions more
;;;; at its target, which are fetches, the machine's too (ARM-REFILL). The
;;;; step takes an instruction that goes on elsewhere than at the next one
;;;; for a branch taken: one to the next instruction itself is not counted,
;;;; unless it changes the instruction set.
;;;;
;;;; A machine that counts them sets the a32-cycles switch in its
;;;; machine.cmake, for the modes it counts them in (the GBA does in every
;;;; one). Only the models named here have counts: the switch with another
;;;; one alone is an error. The ARM946E's (the DS's ARM9) are others and are
;;;; not here: the DS's board takes two of its instructions a bus cycle.

(in-package :isa.a32)

(eval-when (:compile-toplevel :load-toplevel :execute)
  ;; model -> rows (instructions least extra...); instructions: names, or (:starts "LDR" ...), (:ends "-RR-A1")
  (defparameter *a32-idle*
    '((:arm7tdmi
       ((:starts "LDR" "LDM" "POP" "SWP") 1)
       ((:ends "-RR-A1") 1)                       ; a shift by a register
       ((lsl-r-t1 lsr-r-t1 asr-r-t1 ror-r-t1) 1)
       ((mul-a1 mul-t1) 1 :multiplier)
       ((mla-a1 umull-a1 smull-a1) 2 :multiplier)
       ((umlal-a1 smlal-a1) 3 :multiplier))))

  (defun a32-counts-p (model)
    "does the build count the internal cycles of MODEL (nil: the build's first)?"
    (and (build-has :a32-cycles)
         (assoc (symbol-name (or model (first (a32-models)))) *a32-idle* :test #'string=)
         t))

  (defun a32-insn-idle (insn &optional model)
    "-> the internal cycles INSN (an insn-info) takes at the least on MODEL, and the extras it may take; 0: none"
    (let* ((name (symbol-name (insn-name insn)))
           (row (find-if (lambda (r)
                           (case (car (first r))
                             (:starts (some (lambda (s) (eql (mismatch s name) (length s))) (rest (first r))))
                             (:ends (some (lambda (s) (let ((d (- (length name) (length s))))
                                                        (and (>= d 0) (string= s (subseq name d)))))
                                          (rest (first r))))
                             (t (member name (first r) :key #'symbol-name :test #'string=))))
                         (rest (assoc (symbol-name (or model (first (a32-models)))) *a32-idle* :test #'string=)))))
      (values (if row (second row) 0) (cddr row)))))

(defmacro a32-cycles-check ()
  (when (and (build-has :a32-cycles) (notany #'a32-counts-p (a32-models)))
    (error "the a32-cycles switch is on, and none of the build's models (~{~(~A~)~^ ~}) has counts in *A32-IDLE*"
           (a32-models)))
  nil)
(a32-cycles-check)

;; the machine's: N cycles pass with the bus free, and the next fetch is not in sequence
(declaim (notinline arm-idle-cycles))
(defun arm-idle-cycles (cpu n)
  (declare (type arm cpu) (type (unsigned-byte 32) n) (ignore cpu n))
  nil)

;; the machine's: the instruction before went on elsewhere, at CPU's pc: the two fetches after its target's own that
;; fill the pipeline again are counted, in sequence; the target's comes with its instruction, not in sequence
(declaim (notinline arm-refill))
(defun arm-refill (cpu)
  (declare (type arm cpu) (ignore cpu))
  nil)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun a32-count-refill-form (model bytes)
    "-> no form, or where the build counts MODEL's, one: after an instruction of BYTES (2: Thumb) at PC, was it a branch
     taken? One to the next address is when it changes the instruction set, as a Thumb BX PC at an address ending in 2"
    (when (a32-counts-p model)
      `((unless (and (= (arm-pc cpu) (wrap 32 (+ pc ,bytes))) (= (bit-at (arm-cpsr cpu) 5) ,(if (= bytes 2) 1 0)))
          (arm-refill cpu)))))

  (defun a32-counted (insn model run)
    "RUN, the form that runs INSN (an insn-info, its word INSN) on CPU, then its internal cycles where the build
     counts MODEL's: none where its condition failed"
    (multiple-value-bind (idle extra) (if (a32-counts-p model) (a32-insn-idle insn model) 0)
      (if (= idle 0)
          run
          (let ((count `(arm-idle-cycles cpu ,(if extra `(+ ,idle (arm-idle cpu)) idle))))
            `(let ((ran ,(if (eq (insn-isa insn) (a32-isa 'a32 model))
                             `(let ((c (ldb (byte 4 28) insn))) (or (= c 14) (condition-holds c)))
                             t)))
               ,run
               (when ran ,count ,@(when extra '((setf (arm-idle cpu) 0))))))))))
