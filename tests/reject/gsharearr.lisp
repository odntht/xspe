;; SPDX-License-Identifier: GPL-3.0-or-later
;; two globals that are one array: a loop that writes both would be split as over two arrays (arrays_disjoint)
(in-package :core)
(defvar *gs-a* (make-array 32 :element-type '(unsigned-byte 8) :initial-element 0))
(defvar *gs-b* *gs-a*)
(declaim (type (simple-array (unsigned-byte 8) (32)) *gs-a* *gs-b*))
(define-entry main "main" ()
  (dotimes (i 8) (let ((b (mem-read 8 (+ #x2000 i)))) (setf (aref *gs-a* i) b (aref *gs-b* (+ 4 i)) b)))
  nil)
