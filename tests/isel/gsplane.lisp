;;;; gsplane.lisp - why a GS pixel's value is the exact quotient in 32 bits (src/isa/gs/pixel.lisp, GS-VALUE): each step proved.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The pixel K after its row's first wants floor(N / A), N = R + RX K, with R and RX below A, A below 2^31, K below 2^11. It has
;;;; FR and FX, the quotients of R 2^20 and RX 2^20 by A rounded down, and 1. So FR A = R 2^20 + U and FX A = RX 2^20 + V with U
;;;; and V above 0 and at most A. It takes EST = floor((FR + FX K) / 2^20), and looks at the sign of N - EST A in 32 bits.
;;;;
;;;; Below, T is floor(N / A), P = T A and E = EST A: products that a solver need not know as products. A step of algebra is
;;;; proved as an identity of polynomials modulo 2^64, which nothing here reaches; the others by SAT, on every value.
(in-package :isel)

(defun show (what r)
  (let ((*print-pretty* nil)) (format t "~A: ~(~A~)~@[ ~S~]~%" what (car r) (second r))))

(show "(FR + FX K) A = N 2^20 + W, with W = U + V K"
      (prove-same '(wrap 64 (+ (+ (* r 1048576) u) (* (+ (* rx 1048576) v) k))) '(wrap 64 (+ (* (+ r (* rx k)) 1048576) (+ u (* v k))))
                  :fields '((r . 31) (rx . 31) (u . 31) (v . 31) (k . 11))))
;; so W is above 0, and at most A 2^11: what is missing is (A - U) + A (2047 - K) + (A - V) K, none of the three below 0
(show "A 2^11 - W = (A - U) + A (2047 - K) + (A - V) K"
      (prove-same '(wrap 64 (- (* a 2048) (+ u (* v k)))) '(wrap 64 (+ (- a u) (+ (* a (- 2047 k)) (* (- a v) k))))
                  :fields '((a . 31) (u . 31) (v . 31) (k . 11))))
(defparameter *t-and-est*
  ;; T A <= N < (T + 1) A, and EST A 2^20 <= N 2^20 + W < (EST + 1) A 2^20
  '(and (< 0 a) (and (<= p n) (and (< n (+ p a)) (and (< 0 w)
        (and (<= (* e 1048576) (+ (* n 1048576) w)) (< (+ (* n 1048576) w) (* (+ e a) 1048576))))))))
(show "EST is T or T + 1: EST A is above (T - 1) A and below (T + 2) A"
      (prove-same '(b2i (and (< p (+ e a)) (< e (+ p (* 2 a))))) 1
                  :fields '((n . 43) (p . 43) (e . 44) (a . 31) (w . 42)) :assume `(and (<= w (* a 2048)) ,*t-and-est*)))
(show "N - EST A is at least -A and below A: bit 31 of it in 32 bits is its sign"
      (prove-same '(ash (wrap 32 (- n e)) -31) '(b2i (< n e))
                  :fields '((n . 43) (e . 44) (a . 31)) :assume '(and (<= e (+ n a)) (< n (+ e a)))))
(show "FR + FX K stays in 32 bits"
      (prove-same '(b2i (< (+ fr (* fx k)) 4294967296)) 1
                  :fields '((fr . 21) (fx . 21) (k . 11)) :assume '(and (<= fr 1048576) (<= fx 1048576))))
;; what the bounds are for: without them the step does not hold
(show "the sign, with an A of 32 bits (false)"
      (list (car (prove-same '(ash (wrap 32 (- n e)) -31) '(b2i (< n e))
                             :fields '((n . 43) (e . 44) (a . 32)) :assume '(and (<= e (+ n a)) (< n (+ e a)))))))
(show "EST, in a row of 2^21 pixels (false)"
      (list (car (prove-same '(b2i (and (< p (+ e a)) (< e (+ p (* 2 a))))) 1
                             :fields '((n . 43) (p . 43) (e . 44) (a . 31) (w . 52)) :assume `(and (<= w (* a 2097152)) ,*t-and-est*)))))
