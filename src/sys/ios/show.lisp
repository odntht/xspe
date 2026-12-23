;;;; show.lisp - iOS 320x240 display picture through the presenter.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.ios)

;; the frame buffer's own rules (src/isa/scanout/pixel.lisp), run by the graphics chip on the display's memory
(define-picture-show ios-show (ios-size) (x y) (logior (ash (screen-pixel x y) 8) #xFF) :nodes core::scanout-scan-nodes :rows screen)
