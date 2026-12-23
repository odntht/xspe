;;;; few.lisp - how much the evaluated judge of the 2D engine's pixel compares.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
(in-package :isa.nds2d)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *p2-states* 16) (defparameter *p2-lines* 2)
  (defparameter *p2-without* nil "is each instruction left out in turn?"))
