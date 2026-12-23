;; SPDX-License-Identifier: GPL-3.0-or-later
;; a global that is the structure another global's slot holds: one object in eval, two storages in the C
(in-package :core)
(defstruct gs-in (n 0 :type (unsigned-byte 32)))
(defstruct gs-out (i (make-gs-in) :type gs-in))
(defvar *gs-o* (make-gs-out))
(defvar *gs-i* (gs-out-i *gs-o*))
(declaim (type gs-out *gs-o*) (type gs-in *gs-i*))
(define-entry main "main" ()
  (setf (gs-in-n (gs-out-i *gs-o*)) 7)
  (host-write-udec (gs-in-n *gs-i*)) (host-newline)
  nil)
