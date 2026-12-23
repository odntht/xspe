;;;; grvwholediv.lisp - a whole number divided by a constant in floats (GW-QUOTIENT, src/core/grvwhole.lisp): each constant, each number.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The two ways that GW-QUOTIENT has, on the processor's own floats, for every constant C and every number Y that they are for.
;;;; Each product grows with Y or stays, and so does its floor. So a floor that is K at K C and at (K + 1) C - 1 is K at every
;;;; Y between them, and the two ends of each K are all that has to be tried:
;;;;
;;;;   - up to 2^22 - 1, the floor of (Y + 1/2) R: K at both ends;
;;;;   - up to 2^24, the floor of Y R with R cut off: K or K - 1 at the first end, K at the most at the last. What is left of Y
;;;;     then decides it exactly.
;;;; That the graph has these steps is isel_grvwhole's to say, which runs it.

(in-package :isel)

(declaim (type u32 *wd-wrong*))
(defparameter *wd-wrong* 0)
(defun wd-wrong (c y)
  (declare (type u32 c y))
  (when (< *wd-wrong* 8) (host-write-udec y) (host-write-string " / ") (host-write-udec c) (host-write-string " is wrong") (host-newline))
  (setq *wd-wrong* (+ *wd-wrong* 1))
  nil)
(defmacro wd-float (y) `(int-to-f :f32 :rne ,y))
(defmacro wd-floor (f) "of a float that is not below zero" `(fcvt-to-int :f32 :rtz ,f 0 4294967295))

(defun wd-near (most)
  "every C to MOST, every number to MOST -> the ends tried, in millions"
  (declare (type u32 most))
  (let ((tried 0))
    (declare (type u64 tried))
    (loop for c of-type u32 from 1 to most do
      (let ((r (fdiv :f32 :rne #x3F800000 (wd-float c))) (k 0) (y 0))
        (declare (type u32 r k y))
        (macrolet ((quotient (y) `(wd-floor (fmul :f32 :rne (fadd :f32 :rne (wd-float ,y) #x3F000000) r))))
          (loop while (<= y most) do
            (let ((last (min most (+ y (- c 1)))))
              (declare (type u32 last))
              (unless (= (quotient y) k) (wd-wrong c y))
              (unless (= (quotient last) k) (wd-wrong c last))
              (setq k (+ k 1) y (+ y c) tried (+ tried 2)))))))
    (the u32 (wrap 32 (floor tried 1000000)))))

(defun wd-far (most)
  "the same with 1 / C cut off toward zero"
  (declare (type u32 most))
  (let ((tried 0))
    (declare (type u64 tried))
    (loop for c of-type u32 from 1 to most do
      (let ((r (fdiv :f32 :rtz #x3F800000 (wd-float c))) (k 0) (y 0))
        (declare (type u32 r k y))
        (macrolet ((quotient (y) `(wd-floor (fmul :f32 :rne (wd-float ,y) r))))
          (loop while (<= y most) do
            (let ((last (min most (+ y (- c 1)))))
              (declare (type u32 last))
              (unless (>= (+ (quotient y) 1) k) (wd-wrong c y))
              (unless (<= (quotient last) k) (wd-wrong c last))
              (setq k (+ k 1) y (+ y c) tried (+ tried 2)))))))
    (the u32 (wrap 32 (floor tried 1000000)))))

(define-entry main "main" ()
  (host-write-string "numbers to 2^22 - 1, each constant: ") (host-write-udec (wd-near 4194303)) (host-write-string " million ends tried") (host-newline)
  (host-write-string "numbers to 2^24, each constant: ") (host-write-udec (wd-far 16777216)) (host-write-string " million ends tried") (host-newline)
  (host-write-string "wrong: ") (host-write-udec *wd-wrong*) (host-newline)
  (if (= *wd-wrong* 0) 0 1))
