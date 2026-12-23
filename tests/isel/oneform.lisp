;;;; oneform.lisp - two writes of one instruction that compute the same take one form of it (WRITES-ONE-FORM).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Each write takes its cheapest plan alone, and a 32-bit and a 64-bit SUB cost the same. So the flags' write may
;;;; subtract with the one where the result's subtracts with the other. Here such pairs of x86-64 plans are given,
;;;; and what comes back is printed: one form where a proof allows it, both where the values differ. Then how many
;;;; pairs of values reach the prover: those that differ on drawn inputs do not (SAMPLES-DIFFER-P).

(in-package :isel)

(defun one-op2 (name a b) (list :op name :i64 '(:i64 :i64) a b))
(defun one-sign (p) (list :op 'isa.x86::shr.r/m32.imm8 :i64 '(:i64 (:imm 8 :sext)) p '(:leaf 31)))
(defun one-reg (n) (list :leaf (list :reg n)))

(defun one-ops (p)
  "the names of plan P's operations, the outer one first"
  (unless (eq (car p) :leaf)
    (cons (if (consp (second p)) (format nil "~A ~A" (first (second p)) (second (second p))) (symbol-name (second p)))
          (mapcan #'one-ops (cddddr p)))))

(defun one-show (what &rest plans)
  (let* ((writes (loop for p in plans for n from 1 collect (cons (list :gpr n) p)))
         (costs (mapcar (lambda (p) (if *plan-cost* (funcall *plan-cost* p :i64) 0)) plans))
         (cost (variant-writes-cost costs writes)))
    (multiple-value-bind (c new) (writes-one-form cost costs writes)
      (format t "~A: ~:[as given~;cheaper~]~{, ~{~(~A~)~^ of ~}~}~%" what (< c cost)
              (mapcar (lambda (w) (one-ops (cdr w))) new)))))

(defun one-add (constant)
  (list :op 'isa.x86::add.r/m32.imm32 :i64 '(:i64 (:imm 32 :zext)) (one-reg 5) (list :leaf constant)))

(let ((*print-pretty* nil) (*field-widths* '((imm . 12)))
      (sub32 (one-op2 'isa.x86::sub.r/m32.r32 (one-reg 5) (one-reg 6)))
      (sub64 (one-op2 'isa.x86::sub.r/m64.r64 (one-reg 5) (one-reg 6))))
  (with-isel-host ((isel-host :x86))
    ;; bit 31 of the difference is the same in both
    (one-show "the result and its sign" sub32 (one-sign sub64))
    ;; all 64 bits of the difference are written: a 32-bit SUB is another value
    (one-show "a result of 64 bits beside one of 32" sub32 sub64)
    ;; one immediate, written two ways: -(imm + 1), and the complement of imm
    (one-show "an immediate written two ways" (one-add '(wrap 32 (- (+ imm 1))))
              (one-sign (one-add '(logxor imm #xFFFFFFFF))))
    ;; a load's address has 0 above its 32 bits: the register's new value, all 64 bits of the sum, is no address,
    ;; though the model of the memory reads the same bytes from it
    (one-show "a load that moves its base"
              (list :op '(:mem isa.x86::mov.r32.r/m32) :i64 '(:i64) (one-op2 'isa.x86::add.r/m32.r32 (one-reg 5) (one-reg 6)))
              (one-op2 'isa.x86::add.r/m64.r64 (one-reg 5) (one-reg 6)))))

(let ((*print-pretty* nil) (*field-widths* '((ra . 5) (rb . 5) (imm . 12))) (asked 0) (prove (fdefinition 'prove-same)))
  (flet ((differ (what a b)
           (format t "~A: ~:[no difference seen~;different~]~%" what (samples-differ-p a b :fields *field-widths*))))
    (differ "a sum and a difference" '(wrap 64 (+ (:reg ra) (:reg rb))) '(wrap 64 (- (:reg ra) (:reg rb))))
    (differ "a sum, its operands swapped" '(wrap 64 (+ (:reg ra) (:reg rb))) '(wrap 64 (+ (:reg rb) (:reg ra))))
    ;; two fields that name one register read one value: a difference of a register and itself is 0 at every input
    (let ((*field-widths* '((ra . 0) (rb . 0))))
      (differ "a register named by two fields" '(wrap 64 (- (:reg ra) (:reg rb))) 0))
    ;; no input that is drawn has both 32-bit halves equal: a difference that only the prover finds
    (differ "a rare difference" '(if (= (wrap 32 (:reg ra)) (wrap 32 (ash (:reg ra) -32))) 1 0) 0)
    (differ "a single sum and a difference" '(fadd :f32 :rne (wrap 32 (:reg ra)) (wrap 32 (:reg rb)))
            '(fsub :f32 :rne (wrap 32 (:reg ra)) (wrap 32 (:reg rb))))
    (differ "a side that does not run" '(wrap 64 (:reg ra)) '(undefined)))
  (setf (fdefinition 'prove-same) (lambda (&rest a) (incf asked) (apply prove a)))
  (with-isel-host ((isel-host :x86))
    (one-show "a result of 64 bits beside one of 32" (one-op2 'isa.x86::sub.r/m32.r32 (one-reg 5) (one-reg 6))
              (one-op2 'isa.x86::sub.r/m64.r64 (one-reg 5) (one-reg 6)))
    (format t "questions to the prover: ~D~%" asked)
    (one-show "the result and its sign" (one-op2 'isa.x86::sub.r/m32.r32 (one-reg 5) (one-reg 6))
              (one-sign (one-op2 'isa.x86::sub.r/m64.r64 (one-reg 5) (one-reg 6))))
    (format t "questions to the prover: ~D~%" asked))
  (setf (fdefinition 'prove-same) prove))
