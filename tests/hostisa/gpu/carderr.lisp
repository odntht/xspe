;;;; carderr.lisp - a call of a card that the build has not, by a constant, stops the build (src/core/gfx/gpucard.lisp).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :gpucard)
(define-cards (0 :hostisa.nvrm))
(defconstant +second+ 1)
(defun other-card () (block-write32 +second+ 1 0 5))
(other-card)
