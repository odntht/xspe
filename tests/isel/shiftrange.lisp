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
;; LO and HI with no wrap): each bound proved, (wrap n x) equal to x where the divisor is not 0
(dolist (c '(((truncate (wrap 32 (:reg 1)) (wrap 32 (:reg 2))) 32 (wrap 32 (:reg 2)))
             ((rem (wrap 32 (:reg 1)) (wrap 16 (:reg 2))) 16 (wrap 16 (:reg 2)))
             ((- (wrap 32 (:reg 1)) (* (truncate (wrap 32 (:reg 1)) (wrap 32 (:reg 2))) (wrap 32 (:reg 2)))) 32
              (wrap 32 (:reg 2)))
             ((- (wrap 32 (:reg 1)) (* (wrap 32 (:reg 2)) (truncate (wrap 32 (:reg 1)) (wrap 32 (:reg 2))))) 32
              (wrap 32 (:reg 2)))))
  (let* ((x (first c)) (u (uwidth x))
         (r (prove-same `(wrap ,(second c) ,x) x :reg-width 64 :assume `(/= ,(third c) 0))))
    (shiftrange-check (format nil "uwidth ~S" x) u (second c))
    (format t "  proved: ~S~%" (car r))
    (unless (eq (car r) :proved) (error "~S: ~S" x r))))
;; not a remainder: another quotient, or another divisor
(shiftrange-check "uwidth of a difference with another divisor"
                  (uwidth '(- (wrap 32 (:reg 1)) (* (truncate (wrap 32 (:reg 1)) (wrap 32 (:reg 2))) (wrap 32 (:reg 3)))))
                  nil)
