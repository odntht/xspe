;;;; looprulesmany.lisp - loaded before looprules.lisp: other rules than the evaluated test's, more of them, and more words of each.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :core)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *lr-first* 1000 "the first random number of the rules")
  (defparameter *lr-many* 240 "the rules")
  (defparameter *lr-words* 200 "the random words of each, on 64 pixels"))
