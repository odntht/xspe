;;;; gplace.lisp - a place inside a global's structure, named by a macro: the same storage by either name
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;; A loop that writes each guest byte into one array by both names, four elements apart: ctil splits such a loop over
;; two arrays (loop_fission_rewrite, lower.c), and must not here, where the second write's bytes are the first one's
;; later. A second global that is the array would hide that from it, and is refused (tests/reject/gshareloop.lisp)
(in-package :core)
(defstruct gp-in (n 0 :type (unsigned-byte 32)))
(defstruct gp-out
  (i (make-gp-in) :type gp-in)
  (bytes (make-array 32 :element-type '(unsigned-byte 8) :initial-element 0) :type (simple-array (unsigned-byte 8) (32))))
(defvar *gp-o* (make-gp-out))
(declaim (type gp-out *gp-o*))
(defmacro gp-the-in () '(gp-out-i *gp-o*))
(defmacro gp-the-bytes () '(gp-out-bytes *gp-o*))
(defun gp-fill (e n)
  (declare (type (unsigned-byte 32) e n))
  (dotimes (i n)
    (let ((b (mem-read 8 (+ e i)))) (setf (aref (gp-the-bytes) i) b (aref (gp-out-bytes *gp-o*) (+ 4 i)) b)))
  nil)
(define-entry main "main" ()
  (setf (gp-in-n (gp-out-i *gp-o*)) 7)
  (host-write-string "by the macro: ") (host-write-udec (gp-in-n (gp-the-in))) (host-newline)
  (dotimes (i 8) (mem-write 8 (+ #x2000 i) (+ 100 i)))
  (gp-fill #x2000 8)
  (host-write-string "bytes:")
  (dotimes (i 12) (host-write-string " ") (host-write-udec (aref (gp-out-bytes *gp-o*) i)))
  (host-newline)
  0)
