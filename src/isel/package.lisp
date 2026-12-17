;;;; package.lisp - the ISEL package: guest-to-host instruction selection by semantics.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :isel
  (:use :cl :core)
  (:export
    ;; the generic matcher; each pair front-end (<guest><host>.lisp)
    ;; exports its own entry points
    #:canon #:lift-immediates #:unify #:*tile-cost* #:plan-ssa #:*grv-float-model*))

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *grv-float-model* :exact "the build's float model: :exact or :unsafe (XSPE_FLOAT_MODEL)")

  (defparameter *memo-limit* 131072
    "the most answers a search's memo of one function of forms (UWIDTH's, STATIC-P's, SIMP's,
     DOUBLE-FACTS's, GF2-SPEC-ENTRY's, top-level COVER's) keeps: the cover makes forms of its own
     all the time, so an unbounded memo would keep them all. A memo at the limit starts again empty")

  (defun memo-keep (table key value)
    "VALUE kept in TABLE for KEY (a memo of *MEMO-LIMIT* answers at most) -> VALUE"
    (when (>= (hash-table-count table) *memo-limit*)
      (clrhash table))
    (setf (gethash key table) value)))
