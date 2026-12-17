;;;; shiftrange.lisp - a sign extension and a MIN that ranges make no-ops fold, and a shift by a register count refused with its name.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The generic part of G10 of Maty's RV32I on the UNIVAC 1219 survey. The 1219's RSHA is (ash (sext 36 a)
;;;; (- (min k 36))). For a guest's clean 32-bit value a and a 5-bit count k, (sext 36 a) is a and (min k 36) is
;;;; k, so the body is the guest's logical shift right. SIMP now folds both where CONST-RANGE proves them. A
;;;; shift by a register count, which the 1219 has not, is refused with that reason (GUEST-SEARCH-ENTRY). The
;;;; 1219's coverage itself waits for a 1219 host layer in the tree. Each value is checked against the form
;;;; written here.
;;;;
;;;; A left shift's low n bits read only the low n bits of what it shifts: an inner wrap or sext of at least n
;;;; bits under (wrap n ...) or (sext n ...) goes (MIPS's SLL, (sext 32 (ash (wrap 32 rt) sa)), which a cover
;;;; zero-extended first), each fold proved equal to the form it came from; a count that may be negative, or a
;;;; narrower inner wrap, keeps it. The same for an n-bit carry or overflow's operands (x86 ADD r/m32,r32's OF,
;;;; (add-overflow 32 dest (wrap 32 src)), and the guest's (add-overflow 32 a b)).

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

(let ((*field-widths* '((sa . 5))))
  (dolist (c '(((wrap 32 (ash (wrap 32 (:reg 1)) sa)) (wrap 32 (ash (:reg 1) sa)))
               ((sext 32 (ash (wrap 32 (:reg 1)) sa)) (sext 32 (ash (:reg 1) sa)))
               ((sext 32 (ash (wrap 64 (:reg 1)) 3)) (sext 32 (ash (:reg 1) 3)))
               ((wrap 32 (ash (wrap 32 (:reg 1)) (logand (:reg 2) 31))) (wrap 32 (ash (:reg 1) (logand (:reg 2) 31))))
               ;; kept: a count that may be negative (a right shift reads higher bits), an inner wrap narrower
               ((wrap 32 (ash (wrap 32 (:reg 1)) (- sa))) (wrap 32 (ash (wrap 32 (:reg 1)) (- sa))))
               ((wrap 32 (ash (wrap 16 (:reg 1)) sa)) (wrap 32 (ash (wrap 16 (:reg 1)) sa)))
               ;; an n-bit overflow or carry of operands wrapped or extended past n bits
               ((add-overflow 32 (:reg 1) (wrap 32 (:reg 2))) (add-overflow 32 (:reg 1) (:reg 2)))
               ((carry-out 32 (sext 32 (:reg 1)) (wrap 64 (:reg 2))) (carry-out 32 (:reg 1) (:reg 2)))
               ;; kept: a narrower wrap
               ((add-overflow 32 (:reg 1) (wrap 16 (:reg 2))) (add-overflow 32 (:reg 1) (wrap 16 (:reg 2))))))
    (let ((got (simp (first c))))
      (shiftrange-check (format nil "simp ~S" (first c)) got (second c))
      (let ((r (prove-same (first c) got :fields *field-widths* :reg-width 64)))
        (format t "  proved: ~S~%" (car r))
        (unless (eq (car r) :proved) (error "~S -> ~S: ~S" (first c) got r))))))
