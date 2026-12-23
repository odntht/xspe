;;;; primall.lisp - loaded before prim.lisp: the compiled test's triangles.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :isel)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *gs-triangle-states* 20000))
