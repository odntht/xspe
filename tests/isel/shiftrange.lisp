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
;;;; A left shift's low n bits read only the low n bits of what it shifts: ASH-WIDE-FOLD drops an inner wrap or
;;;; sext of at least n bits under (wrap n ...) or (sext n ...) (MIPS's SLL, (sext 32 (ash (wrap 32 rt) sa)),
;;;; which a cover zero-extended first), the spelling the cover tries beside the other; each fold proved equal
;;;; to the form it came from; a count that may be negative, or a narrower inner wrap, keeps it.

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
               ((wrap 32 (ash (wrap 16 (:reg 1)) sa)) (wrap 32 (ash (wrap 16 (:reg 1)) sa)))))
    (let ((got (ash-wide-fold (first c) (lambda (k) (or (and (symbolp k) (assoc k *field-widths*)) (uwidth k))))))
      (shiftrange-check (format nil "ash-wide-fold ~S" (first c)) got (second c))
      (let ((r (prove-same (first c) got :fields *field-widths* :reg-width 64)))
        (format t "  proved: ~S~%" (car r))
        (unless (eq (car r) :proved) (error "~S -> ~S: ~S" (first c) got r))))))

;; UWIDTH of a quotient and a remainder of values that are never negative (the Allegrex's DIVU writes them to
;; LO and HI with no wrap). The quotient's bound only where the divisor's range excludes 0 (at 0 Lisp's
;; TRUNCATE has no value, a prover's division one of its own): a divisor of (+ 1 (wrap 16 ...)) has one, a register
;; alone none; the bound proved, (wrap 32 x) equal to x. The remainder's spelled form
;; (- a (* (truncate a b) b)): its lemma is independent of the width, 0 <= r < b for b > 0, and r = a for b = 0
;; whatever the quotient there is (it is multiplied by 0), so r < 2^w for every a below 2^w. The prover answers
;; :unknown at 32 bits; the lemma's test is exhaustive at 8 bits, every a and b, both orders of the product
(shiftrange-check "uwidth of a quotient whose divisor may be 0"
                  (uwidth '(truncate (wrap 32 (:reg 1)) (wrap 32 (:reg 2)))) nil)
(let* ((x '(truncate (wrap 32 (:reg 1)) (+ 1 (wrap 16 (:reg 2)))))
       (r (prove-same `(wrap 32 ,x) x :reg-width 64)))
  (shiftrange-check (format nil "uwidth ~S" x) (uwidth x) 32)
  (format t "  proved: ~S~%" (car r))
  (unless (eq (car r) :proved) (error "~S: ~S" x r)))
;; the else arm of a zero test: a value never negative that is not 0 is at least 1, a fact of the held-width
;; scan alone (ZERO-TEST-FACTS, UWIDTH-BY-ARMS; TEST-RANGES makes none), so the quotient by it has its bound
;; there; a value that may be negative gets no fact
(shiftrange-check "zero-test-facts of a false (= (wrap 32 b) 0)" (zero-test-facts '(= (wrap 32 (:reg 2)) 0) nil #'uwidth)
                  '(((wrap 32 (:reg 2)) 1)))
(shiftrange-check "zero-test-facts of a false (= (sext 32 b) 0)" (zero-test-facts '(= (sext 32 (:reg 2)) 0) nil #'uwidth) nil)
(shiftrange-check "test-ranges of a false (= (wrap 32 b) 0)" (test-ranges '(= (wrap 32 (:reg 2)) 0) nil) nil)
(shiftrange-check "uwidth-by-arms of a quotient in its divisor's zero test's else arm"
                  (uwidth-by-arms '(if (= (wrap 32 (:reg 2)) 0) (wrap 32 (:reg 1))
                                    (truncate (wrap 32 (:reg 1)) (wrap 32 (:reg 2)))))
                  32)
(shiftrange-check "uwidth-by-arms of a quotient with no zero test"
                  (uwidth-by-arms '(truncate (wrap 32 (:reg 1)) (wrap 32 (:reg 2)))) nil)
(dolist (x '((- (wrap 32 (:reg 1)) (* (truncate (wrap 32 (:reg 1)) (wrap 32 (:reg 2))) (wrap 32 (:reg 2))))
             (- (wrap 32 (:reg 1)) (* (wrap 32 (:reg 2)) (truncate (wrap 32 (:reg 1)) (wrap 32 (:reg 2)))))))
  (shiftrange-check (format nil "uwidth ~S" x) (uwidth x) 32))
(let ((bad 0) (n 0))
  (dotimes (a 256)
    (dotimes (b 256)
      ;; at b = 0 any quotient: the largest of 8 bits, and 0
      (dolist (q (if (zerop b) '(0 255) (list (truncate a b))))
        (dolist (r (list (- a (* q b)) (- a (* b q))))
          (incf n)
          (unless (and (>= r 0) (< r 256) (or (zerop b) (< r b)) (or (plusp b) (= r a))) (incf bad))))))
  (format t "the remainder's lemma at 8 bits: ~D of ~D hold~%" (- n bad) n)
  (unless (zerop bad) (error "the remainder's lemma fails ~D times at 8 bits" bad)))
;; not a remainder: another quotient, or another divisor
(shiftrange-check "uwidth of a difference with another divisor"
                  (uwidth '(- (wrap 32 (:reg 1)) (* (truncate (wrap 32 (:reg 1)) (wrap 32 (:reg 2))) (wrap 32 (:reg 3)))))
                  nil)
