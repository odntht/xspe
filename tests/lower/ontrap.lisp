;;;; ontrap.lisp - a trap runs the program's entry on_trap once before its abort (tools/ctil/resolute/unix/unix.c).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Lowered only (lower_ontrap): MAIN reads past an array's end, which traps; on_trap says that it runs, then does the
;;;; same itself, and that trap aborts at once. ontrap.c says when the abort comes and ends the program without one.

(in-package :core)

(declaim (type (simple-array (unsigned-byte 32) (4)) *four*))
(defparameter *four* (make-array 4 :element-type '(unsigned-byte 32) :initial-element 7))

(declaim (notinline fourth-and-more))
(defun fourth-and-more (i)
  (declare (type (unsigned-byte 32) i))
  (aref *four* i))

(defmacro say (words n) `(let ((n ,n)) (host-write-string ,words) (host-write-udec n) (host-newline)))

(define-entry closing "on_trap" ()
  (say "on_trap runs, " (fourth-and-more 3))
  (say "never said, " (fourth-and-more 5)))

(define-entry main "main" ()
  (say "main, " (fourth-and-more 0))
  (say "never said, " (fourth-and-more 4)))
