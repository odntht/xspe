;;;; parts.lisp - what a picture's time goes to, while the menu measures itself (choice.lisp).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A part is timed where it is drawn, and only while *PARTING* is 1. The parts are leaves: none holds another. What is in
;;;; none of them is the rest of the look (boxes, shades, the lists' arithmetic).
(in-package :gui.xmb)

(defconstant part-ground 0)             ; the colours from corner to corner, or the rows of blue
(defconstant part-waves 1)              ; the wave's points and spans, or the two waves' columns
(defconstant part-letters 2)
(defconstant part-signs 3)
(defconstant part-copy 4)               ; the picture to the presenter
(defconstant part-count 5)

(declaim (type (simple-array u64 (5)) *parts*) (type u32 *parting*))
(defparameter *parts* (make-array 5 :element-type 'u64 :initial-element 0)) ; microseconds
(defparameter *parting* 0)

(defmacro clock-usec ()
  "the real clock in microseconds; 0 where the program has none (the tests of the pictures)"
  (let ((s (and (find-package :run) (find-symbol "HOST-REAL-USEC" :run)))) (if s `(,s) 0)))

(defmacro part (n &body body)
  "BODY, its time counted for the part N"
  (let ((at (gensym)))
    `(let ((,at (if (= *parting* 1) (clock-usec) 0)))
       (declare (type u64 ,at))
       (prog1 (progn ,@body)
         (when (= *parting* 1) (setf (aref *parts* ,n) (+ (aref *parts* ,n) (- (clock-usec) ,at))))))))
