;;;; planted.lisp - plant.py judged: a small machine with a rule that its states do not reach, one that both sides share, and one that decides nothing.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The pixel is a table's entry by its input, plus 7 where the input is even, cut at 240, a quarter of it in mode 2. The
;;;; states stop at mode 3 and at an entry of 200, so nothing needs the cut; (HALVED) is a macro of both texts. The golden
;;;; file has each fault that plant.py plants in PLANTED-PIXEL, and whether the judge finds it.

(in-package :isel)

(declaim (type u32 *planted-mode*) (type (simple-array u32 (8)) *planted-table*))
(defparameter *planted-mode* 0)
(defvar *planted-table* (make-array 8 :element-type 'u32 :initial-element 0))

(defmacro halved (x) `(ash ,x -1))
(defmacro planted-even-p (x) `(= (logand ,x 1) 0))

(defun planted-pixel (v)
  "the pixel of the input V by today's code"
  (declare (type u32 v))
  (let ((p (aref *planted-table* (logand v 7))) (seen 0))
    (declare (type u32 p seen))
    (when (planted-even-p v) (setq p (+ p 7)))
    (setq seen (+ seen 1))
    (when (> p 240) (return-from planted-pixel 240))
    (case *planted-mode*
      (2 (halved (halved p)))
      (5 0)
      (t (cond ((and (= *planted-mode* 3) (< v 8)) (max p 100)) (t p))))))

(defun planted-again (v)
  "the same by other code"
  (declare (type u32 v))
  (let* ((e (aref *planted-table* (mod v 8))) (p (min 240 (if (logbitp 0 v) e (+ 7 e)))))
    (declare (type u32 e p))
    (cond ((= *planted-mode* 2) (halved (halved p)))
          ((and (= *planted-mode* 3) (<= v 7) (<= p 100)) 100)
          (t p))))

(define-judge planted :size (16 8) :states 64 :lines 2
  :state ((setq *planted-mode* (judge-below 4))
          (dotimes (i 8) (setf (aref *planted-table* i) (judge-below 201))))
  :line ((y) (dotimes (x 16) (setf (judge-in 0 x) (judge-below 16))))
  :today ((x y) (planted-pixel (judge-in 0 x)))
  :made ((x y) (planted-again (judge-in 0 x))))

(define-entry main "main" () (if (= (planted) 0) 0 1))
