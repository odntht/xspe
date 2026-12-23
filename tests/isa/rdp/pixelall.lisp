;;;; pixelall.lisp - loaded before pixel.lisp: the compiled test's states, 6.4 million pixels.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :isel)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *rdp-pixel-states* 100000))
