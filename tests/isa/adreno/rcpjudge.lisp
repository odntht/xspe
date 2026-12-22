;;;; rcpjudge.lisp - GPU-free test (adreno_rcpjudge): rcpbound.lisp takes a quotient within the reciprocal's bound and no other.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :present)

(defparameter *bad* 0)
(defun want (what v a b ok)
  (let ((got (rcpb-quotient-p v a b)))
    (format t "~:[WRONG~;ok   ~] ~A: ~8,'0X for ~8,'0X / ~8,'0X is ~:[refused~;taken~]~%" (= got ok) what v a b (= got 1))
    (unless (= got ok) (incf *bad*))))

;; 1 / 3: 3EAAAAAB rounded, 1/3 of an ULP above the quotient
(loop for d from -4 to 4 do
  (want (format nil "1 / 3, ~@D" d) (+ #x3EAAAAAB d) #x3F800000 #x40400000 (if (<= (abs d) 2) 1 0)))
;; 6 / 3: mul.f rounds 6 times each of the five reciprocals
(want "6 / 3, exact" #x40000000 #x40C00000 #x40400000 1)
;; 6 x 3EAAAAA9 is 16777213.5 units of the last place under 2: to even, 3FFFFFFE
(want "6 / 3, the reciprocal 2 below" #x3FFFFFFE #x40C00000 #x40400000 1)
(want "6 / 3, below every reciprocal's" #x3FFFFFFC #x40C00000 #x40400000 0)
(want "6 / 3, its negative" #xC0000000 #x40C00000 #x40400000 0)
;; words the F8's Adreno 830 gave on 22/12 for these, one ULP from the exact quotients
(want "a device's quotient" #xC0F8D0FA #x40BE8000 #xBF440000 1)
(want "a device's quotient" #xC2E35556 #x40AA8000 #xBD400000 1)
;; the ends: no neighbours of an infinity, a zero or a flushed operand
(want "1 / 0" #x7F800000 #x3F800000 0 1)
(want "1 / 0, the largest number" #x7F7FFFFF #x3F800000 0 0)
(want "1 / a subnormal, read as 0" #x7F800000 #x3F800000 #x00000001 1)
(want "1 / infinity" 0 #x3F800000 #x7F800000 1)
(want "1 / infinity, the least number" #x00800000 #x3F800000 #x7F800000 0)
(format t "~D wrong~%" *bad*)
(when (> *bad* 0) (error "adreno_rcpjudge: ~D wrong" *bad*))
