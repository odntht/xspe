;; SPDX-License-Identifier: GPL-3.0-or-later
;; one structure in two slots of one global's structure
(in-package :core)
(defstruct gs-in (n 0 :type (unsigned-byte 32)))
(defstruct gs-pair (a (make-gs-in) :type gs-in) (b (make-gs-in) :type gs-in))
(defvar *gs-pair* (let ((x (make-gs-in))) (make-gs-pair :a x :b x)))
(declaim (type gs-pair *gs-pair*))
(define-entry main "main" ()
  (setf (gs-in-n (gs-pair-a *gs-pair*)) 7)
  (host-write-udec (gs-in-n (gs-pair-b *gs-pair*))) (host-newline)
  nil)
