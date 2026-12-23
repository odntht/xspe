;; SPDX-License-Identifier: GPL-3.0-or-later
;; a global that is an element of another global's vector, the element met first in the program
(in-package :core)
(defstruct gs-in (n 0 :type (unsigned-byte 32)))
(defvar *gs-all* (vector (make-gs-in :n 10) (make-gs-in :n 20)))
(defvar *gs-second* (svref *gs-all* 1))
(declaim (type gs-in *gs-second*))
(define-entry main "main" ()
  (setf (gs-in-n *gs-second*) 7)
  (host-write-udec (gs-in-n (svref *gs-all* 1))) (host-newline)
  nil)
