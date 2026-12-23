;;;; few.lisp - how much the evaluated judge of Midway's 8080 boards compares.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
(in-package :isel)
(eval-when (:compile-toplevel :load-toplevel :execute) (defparameter *screen-states* 24) (defparameter *screen-lines* 4))
