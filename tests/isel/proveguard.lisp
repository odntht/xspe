;;;; proveguard.lisp - the prover where a value or a store is read only where an assumption or a choice holds.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; src/isel/prove.lisp: a shift in an exact context by a count whose vector is wider than its values
;;;; (BV-COUNT-BOUND: A64's DecodeBitMasks, (ones (ash 1 len))), bounded by what the assumption allows;
;;;; a store that is a static choice of stores (BLAST-STORE: a plan's :static, the branch of no cover
;;;; 0). What the prover cannot bound or blast stays unsupported, never proved.
(in-package :isel)

(defun show (what r)
  (let ((*print-pretty* nil))
    (format t "~A: ~(~A~)~@[ ~S~]~%" what (car r) (second r))))

;; 1. DecodeBitMasks' replicating factor: (ash 1 k) is a vector of 65 bits, its values 2 to 32 where
;;    1 <= k <= 5, so (ones (ash 1 k)) shifts by a count of 6 bits there
(show "the replicating factor of an element of 2^k bits, 1 <= k <= 5, is its table"
      (prove-same '(floor 4294967295 (ones (ash 1 k)))
                  '(if (= k 1) 1431655765 (if (= k 2) 286331153 (if (= k 3) 16843009 (if (= k 4) 65537 1))))
                  :fields '((k . 6)) :assume '(and (>= k 1) (<= k 5))))
(show "the same, one entry wrong (false)"
      (list (car (prove-same '(floor 4294967295 (ones (ash 1 k)))
                             '(if (= k 1) 1431655765 (if (= k 2) 286331153 (if (= k 3) 16843009 (if (= k 4) 65536 1))))
                             :fields '((k . 6)) :assume '(and (>= k 1) (<= k 5))))))
(show "the same for any k of 6 bits (a shift by up to 2^63: not proved)"
      (prove-same '(floor 4294967295 (ones (ash 1 k)))
                  '(if (= k 1) 1431655765 (if (= k 2) 286331153 (if (= k 3) 16843009 (if (= k 4) 65537 1))))
                  :fields '((k . 6))))

;; 2. a store whose plan is a static choice
(show "a store, its plan a choice whose other branch the assumption leaves out"
      (prove-store-same '(mem-write 32 (:reg a) (:reg b))
                        '(if (= f 1) 0 (mem-write 32 (:reg a) (:reg b)))
                        :fields '((f . 1)) :assume '(= f 0)))
(show "the same with no assumption (a branch with no store: not proved)"
      (prove-store-same '(mem-write 32 (:reg a) (:reg b))
                        '(if (= f 1) 0 (mem-write 32 (:reg a) (:reg b)))
                        :fields '((f . 1))))
(show "a store at a + 4f, a choice of two stores"
      (prove-store-same '(mem-write 32 (+ (:reg a) (* 4 f)) (:reg b))
                        '(if (= f 1) (mem-write 32 (+ (:reg a) 4) (:reg b)) (mem-write 32 (:reg a) (:reg b)))
                        :fields '((f . 1))))
(show "the same, its branches swapped (false)"
      (list (car (prove-store-same '(mem-write 32 (+ (:reg a) (* 4 f)) (:reg b))
                                   '(if (= f 1) (mem-write 32 (:reg a) (:reg b)) (mem-write 32 (+ (:reg a) 4) (:reg b)))
                                   :fields '((f . 1))))))
(show "a choice of stores of 4 and 2 bytes (not proved)"
      (prove-store-same '(mem-write 32 (:reg a) (:reg b))
                        '(if (= f 1) (mem-write 16 (:reg a) (:reg b)) (mem-write 32 (:reg a) (:reg b)))
                        :fields '((f . 1))))

;; 3. a division total where a host's traps (A64's UDIV and SDIV): its divisor guarded by the choices
;;    around it (front.lisp's GUARD-DIVISORS), and the two divisions proved one value by congruence
;;    (BV-DIVREM's uninterpreted functions), not as two divider circuits
(let ((*print-pretty* nil))
  (format t "guarded: ~S~%"
          (guard-divisors '(if (= (wrap 32 (:reg d)) 0) 0
                            (if (= (wrap 32 (:reg d)) 4294967295) (wrap 32 (- (:reg n)))
                                (wrap 32 (truncate (sext 32 (:reg n)) (sext 32 (:reg d)))))))))
(show "a 64-bit division by a divisor guarded against 0"
      (prove-same '(if (= (:reg d) 0) 0 (truncate (:reg n) (:reg d)))
                  '(if (= (:reg d) 0) 0 (truncate (:reg n) (if (= (:reg d) 0) 1 (:reg d))))))
(show "a signed 32-bit division by a divisor guarded against 0 and -1"
      (prove-same '(wrap 32 (if (= (wrap 32 (:reg d)) 0) 0
                             (if (= (wrap 32 (:reg d)) 4294967295) (wrap 32 (- (:reg n)))
                                 (truncate (sext 32 (:reg n)) (sext 32 (:reg d))))))
                  `(wrap 32 ,(guard-divisors '(if (= (wrap 32 (:reg d)) 0) 0
                                               (if (= (wrap 32 (:reg d)) 4294967295) (wrap 32 (- (:reg n)))
                                                   (truncate (sext 32 (:reg n)) (sext 32 (:reg d)))))))))
(show "an 8-bit division by a divisor guarded by another test (false)"
      (list (car (prove-same '(if (= (wrap 8 (:reg d)) 0) 0 (truncate (wrap 8 (:reg n)) (wrap 8 (:reg d))))
                             '(if (= (wrap 8 (:reg d)) 0) 0
                                  (truncate (wrap 8 (:reg n)) (wrap 8 (if (= (wrap 8 (:reg d)) 1) 2 (:reg d)))))))))
;; the remainder (the R5900's DIV and DIVU into HI, x86's IDIV and DIV into RDX): a REM read as 32 bits is
;; A - Q*B, and a guarded divisor and the guest's are two multipliers; as one uninterpreted function each
;; (:rems) it is proved under a budget too small for the multipliers
(let ((*prove-budget* 2000))
  (show "a signed 32-bit remainder by a divisor guarded against 0"
        (prove-same '(wrap 64 (sext 32 (if (= (sext 32 (:reg d)) 0) (sext 32 (:reg n))
                                           (rem (sext 32 (:reg n)) (sext 32 (:reg d))))))
                    '(wrap 64 (sext 32 (if (= (wrap 32 (:reg d)) 0) (sext 32 (:reg n))
                                           (wrap 64 (rem (sext 64 (sext 32 (:reg n)))
                                                         (sext 64 (sext 32 (if (= (wrap 32 (:reg d)) 0)
                                                                               1 (:reg d)))))))))))
  (show "an unsigned 32-bit remainder by a divisor guarded against 0"
        (prove-same '(wrap 64 (sext 32 (if (= (wrap 32 (:reg d)) 0) (wrap 32 (:reg n))
                                           (rem (wrap 32 (:reg n)) (wrap 32 (:reg d))))))
                    '(wrap 64 (sext 32 (if (= (wrap 32 (:reg d)) 0) (wrap 32 (:reg n))
                                           (rem (wrap 32 (:reg n))
                                                (wrap 32 (if (= (wrap 32 (:reg d)) 0) 1 (:reg d))))))))))
;; 4. a minimum by a choice whose test leaves the bound to the other arm: SIMP, which the prover reads both sides
;;    through before SAT, takes nothing away that the bound itself needs; the same written as SATURATE writes it
(let* ((q '(wrap 32 (:reg p))) (m `(if (< ,q 16) ,q 16)) (s `(if (> ,q 16) 16 ,q)))
  (show "5 bits with a sign of a minimum with 16 (false)" (list (car (prove-same `(sext 5 ,m) m))))
  (show "a minimum with 16 no more than 15 (false)" (list (car (prove-same `(min ,m 15) m))))
  (show "5 bits with a sign of it as SATURATE writes it (false)" (list (car (prove-same `(sext 5 ,s) s))))
  (show "6 bits with a sign of a minimum with 16" (prove-same `(sext 6 ,m) m)))
