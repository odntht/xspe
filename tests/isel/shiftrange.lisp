;;;; shiftrange.lisp - a sign extension and a MIN that ranges make no-ops fold, and a shift by a register count refused with its name.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The generic part of G10 of Maty's RV32I on the UNIVAC 1219 survey. The 1219's RSHA is (ash (sext 36 a)
;;;; (- (min k 36))). For a guest's clean 32-bit value a and a 5-bit count k, (sext 36 a) is a and (min k 36) is
;;;; k, so the body is the guest's logical shift right. SIMP now folds both where CONST-RANGE proves them. A
;;;; shift by a register count, which the 1219 has not, is refused with that reason (GUEST-SEARCH-ENTRY). The
;;;; 1219's coverage itself waits for a 1219 host layer in the tree. Each value is checked against the form
;;;; written here.

(in-package :isel)

(defun shiftrange-check (what got want)
  (format t "~A: ~S~%" what got)
  (unless (equal got want) (error "~A: ~S, not ~S" what got want)))

(let ((*field-widths* '((k . 5) (shamt . 5))))
  (shiftrange-check "simp (sext 36 (wrap 32 x))" (simp '(sext 36 (wrap 32 x))) '(wrap 32 x))
  ;; the sign bit can be set: kept
  (shiftrange-check "simp (sext 32 (wrap 32 x))" (simp '(sext 32 (wrap 32 x))) '(sext 32 x))
  (shiftrange-check "simp (min k 36)" (simp '(min k 36)) 'k)
  (shiftrange-check "simp (min 36 k)" (simp '(min 36 k)) 'k)
  ;; k may pass 20: kept
  (shiftrange-check "simp (min k 20)" (simp '(min k 20)) '(min k 20))
  ;; the 1219's RSHA of a clean 32-bit value by a 5-bit count: neither the sign extension nor the MIN is left
  (let ((rsha (simp '(wrap 36 (ash (sext 36 (wrap 32 x)) (- (min k 36)))))))
    (format t "rsha of a 32-bit value: ~S~%" rsha)
    (when (or (mentions-p rsha '(sext)) (mentions-p rsha '(min)))
      (error "rsha: a SEXT or a MIN is left: ~S" rsha))))

;; a shift by a register count: found, and named in the refusal; a shift by a field: not
(shiftrange-check "register-count-shift of SLL"
                  (register-count-shift '(wrap 32 (ash (:reg rs1) (logand (:reg rs2) 31))))
                  '(ash (:reg rs1) (logand (:reg rs2) 31)))
(shiftrange-check "register-count-shift of SLLI" (register-count-shift '(wrap 32 (ash (:reg rs1) shamt))) nil)
(shiftrange-check "refusal of SLL"
                  (guest-search-entry 'sll t (list (list nil (list (cons '(:gpr rd) '(wrap 32 (ash (:reg rs1) (logand (:reg rs2) 31)))))
                                                         nil))
                                      nil)
                  '(sll :refused "no covering: a shift by a register count, which the host's tiles do not cover"))
(shiftrange-check "refusal of SLLI"
                  (guest-search-entry 'slli t (list (list nil (list (cons '(:gpr rd) '(wrap 32 (ash (:reg rs1) shamt))))
                                                          nil))
                                      nil)
                  '(slli :refused "no covering: the host's tiles cover none of its cases"))

;; UWIDTH of a quotient and a remainder of values that are never negative (the Allegrex's DIVU writes them to
;; LO and HI with no wrap). The quotient's bound proved, (wrap 32 x) equal to x where the divisor is not 0;
;; the remainder's spelled form (- a (* (truncate a b) b)), which the prover answers :unknown for, checked on
;; samples (the edges of 32 bits among them): below 2^32 and never negative
(let* ((x '(truncate (wrap 32 (:reg 1)) (wrap 32 (:reg 2))))
       (r (prove-same `(wrap 32 ,x) x :reg-width 64 :assume '(/= (wrap 32 (:reg 2)) 0))))
  (shiftrange-check (format nil "uwidth ~S" x) (uwidth x) 32)
  (format t "  proved: ~S~%" (car r))
  (unless (eq (car r) :proved) (error "~S: ~S" x r)))
(dolist (x '((- (wrap 32 (:reg 1)) (* (truncate (wrap 32 (:reg 1)) (wrap 32 (:reg 2))) (wrap 32 (:reg 2))))
             (- (wrap 32 (:reg 1)) (* (wrap 32 (:reg 2)) (truncate (wrap 32 (:reg 1)) (wrap 32 (:reg 2)))))))
  (shiftrange-check (format nil "uwidth ~S" x) (uwidth x) 32)
  (let ((bad 0) (n 0))
    (dolist (a '(0 1 2 7 255 65535 2147483647 2147483648 4294967294 4294967295 123456789 3000000000))
      (dolist (b '(1 2 3 255 65536 2147483647 2147483648 4294967295 77777 3999999999))
        (incf n)
        (let* ((q (truncate a b)) (v (if (eq (car (third x)) '*) (- a (* q b)) 0)))
          (unless (and (>= v 0) (< v (ash 1 32))) (incf bad)))))
    (format t "  sampled: ~D of ~D within 32 bits~%" (- n bad) n)
    (unless (zerop bad) (error "~S: ~D samples past 32 bits" x bad))))
;; not a remainder: another quotient, or another divisor
(shiftrange-check "uwidth of a difference with another divisor"
                  (uwidth '(- (wrap 32 (:reg 1)) (* (truncate (wrap 32 (:reg 1)) (wrap 32 (:reg 2))) (wrap 32 (:reg 3)))))
                  nil)
