;;;; show.lisp - N-Gage 176x208 LCD picture through the presenter.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.ngage)

;; the frame buffer's own rules (src/isa/scanout/pixel.lisp), run by the graphics chip on the LCD's memory
(define-picture-show ngage-show (ngage-size) (x y) (logior (ash (screen-pixel x y) 8) #xFF) :nodes core::scanout-scan-nodes :rows screen)
