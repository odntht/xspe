;; SPDX-License-Identifier: GPL-3.0-or-later
;; one array in the slots of two globals' structures, one of them an element of a vector and an :include
(in-package :core)
(defstruct gs-base (v (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0)
                      :type (simple-array (unsigned-byte 32) (4))))
(defstruct (gs-sub (:include gs-base)) (x 0 :type (unsigned-byte 32)))
(defvar *gs-one* (make-gs-base))
(defvar *gs-all* (vector (make-gs-sub) (make-gs-sub :v (gs-base-v *gs-one*))))
(declaim (type gs-base *gs-one*) (type (simple-array gs-sub (2)) *gs-all*))
(define-entry main "main" ()
  (setf (aref (gs-base-v *gs-one*) 1) 5)
  (host-write-udec (aref (gs-base-v (aref *gs-all* 1)) 1)) (host-newline)
  nil)
