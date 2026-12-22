;;;; sample-plans.lisp - a few plans of a recompiler's pair, in place of its search (check-machines.py, +rec).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Loaded after a machine's pairs onto the CPU host, right before recplans.lisp asks for their plans. A pair's
;;;; search takes minutes; this one takes N of its instructions, evenly over the ISA, each under a small budget of
;;;; steps, and proves nothing: the plans are for the recompiler's macros to expand, never to run. A pair with no
;;;; plan at all is an error, since the check would then expand none of them and say nothing.

(in-package :isel)

(defun sample-names (isa n)
  "N instructions of ISA, evenly over its list"
  (let* ((all (mapcar #'insn-name (isa-insn-list isa))) (len (length all)))
    (if (<= len n) all (loop for i below n collect (nth (floor (* i len) n) all)))))

(defun sample-pair-plans (isa host n)
  "((name variant ...) ...) of N instructions of ISA on HOST, those with a plan"
  (let ((*trap-guests* (adjoin isa *trap-guests*)))
    (remove-if-not #'cdr (guest-search isa (isel-host host) :names (sample-names isa n) :seeds (guest-seeds isa)
                                                            :strategy :cover :limit 60 :budget 20000
                                                            :failed (lambda (name message) (declare (ignore message)) (list name))))))

(defun sample-auto-pair (name var several n)
  "the auto pair NAME's variable VAR filled: N instructions of each of its guests that the build loads, the others
   refused; SEVERAL: the pair names its guests, and each entry the one it is of (DEFINE-AUTO-PAIR). A guest of no
   instruction here (Thumb-2 of a CPU before it) has nothing to sample. Prints how many have a plan, for the caller"
  (let ((plans nil) (refusals nil) (taken 0))
    (dolist (e *auto-pairs*)
      (when (and (string= (fourth e) name) (gethash (first e) core::*isas*) (isa-insn-list (first e)))
        (let* ((isa (first e)) (mine (sample-pair-plans isa (second e) n)))
          (unless mine
            (error "~A: none of ~D instructions of ~A has a plan on ~A within the sample's budget" name n isa (second e)))
          (incf taken (min n (length (isa-insn-list isa))))
          (flet ((entry (x rest) (if several (list* x isa rest) (cons x rest))))
            (dolist (p mine) (push (entry (first p) (cdr p)) plans))
            (dolist (i (isa-insn-list isa))
              (unless (assoc (insn-name i) mine)
                (push (entry (insn-name i) (list "not in the sample")) refusals)))))))
    (format t "sample ~A ~D/~D~%" name (length plans) taken)
    (setf (symbol-value var) (cons (nreverse plans) (nreverse refusals)))))
