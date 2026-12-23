;;;; casesplanned.lisp - which cases of an instruction have a plan, by its fields, not only that it has one.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; An instruction whose variants cover only what writes nothing still counts as planned, and a case that a search
;;;; loses is no wrong result: it is called where it was native. So for a few instructions whose plans depend on what
;;;; the cover knows of a lane's sign, each combination of the fields that choose the case is asked of the variants'
;;;; guards. The x86-64 host; the guests that this build loads (tests/isel/tests.cmake: the VU's and A64's lists).

(in-package :isel)

(defparameter *cases-asked*
  ;; package, ISA, instruction, the fields asked with their values, the other fields' values
  '(;; a signed lane of 32 bits made a float, its exponent lowered by what N chooses; VF0 reads (0 0 0 1)
    ("ISA.VU" "VU-UPPER" "ITOF" (("N" 0 1 2 3) ("FT" 0 5) ("FS" 0 6)) 15)
    ;; the rounded half of two signed lanes' sum; x86 has no shift of 8-bit lanes
    ("ISA.A64" "A64" "SRHADD-ADVSIMD" (("SIZE" 0 1 2) ("Q" 0 1)) 7)))

(defun case-planned-p (variants fields)
  "do the guards of one of VARIANTS hold where FIELDS ((field value) ...) are these?"
  (some (lambda (v) (eval `(let ,fields (declare (ignorable ,@(mapcar #'first fields)))
                             (and ,@(strip-contract-guards (second v))))))
        variants))

(dolist (c *cases-asked*)
  (destructuring-bind (package isa insn asked rest) c
    (when (find-package package)
      (let* ((*prove-isa* (intern isa package)) (name (intern insn package))
             (variants (cdr (first (guest-search *prove-isa* (isel-host :x86) :names (list name)))))
             (others (loop for f in (insn-fields (find-insn *prove-isa* name))
                           unless (member (symbol-name (first f)) asked :key #'first :test #'string=)
                             collect (list (first f) (ldb (byte (third f) 0) rest)))))
        (labels ((ask (left chosen)
                   (if left
                       (dolist (v (cdr (first left)))
                         (ask (cdr left) (append chosen (list (list (intern (first (first left)) package) v)))))
                       (format t "~(~A~)~{ ~(~{~A ~D~}~)~}: ~:[called~;planned~]~%" insn chosen
                               (case-planned-p variants (append chosen others))))))
          (ask asked nil))))))
