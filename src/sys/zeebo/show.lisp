;;;; show.lisp - Zeebo MDP framebuffer picture through the presenter.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.zeebo)

;; the frame buffer's own rules (src/isa/scanout/pixel.lisp), run by the graphics chip on the MDP's memory
(define-picture-show zeebo-show (zeebo-size) (x y) (logior (ash (zeebo-pixel x y) 8) #xFF) :nodes core::scanout-scan-nodes :rows zeebo)
