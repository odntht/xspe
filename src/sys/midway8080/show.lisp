;;;; show.lisp - Midway 8080 portrait screen through the presenter.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.midway8080)

;; the board's own rules (src/isa/mw8080/pixel.lisp), run by the graphics chip on the picture kept at VBlank
(define-picture-show mw-show (mw-size) (x y) (logior (ash (screen-pixel x y) 8) #xFF) :nodes core::mw8080-screen-nodes :rows mw-rows)
