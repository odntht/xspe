;;;; show.lisp - TRS-80 Color Computer screen through the presenter.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.coco)

;; the MC6847's own rules (src/isa/mc6847/pixel.lisp), run by the graphics chip on what each line saw (vdg.lisp)
(define-picture-show coco-show (coco-size) (x y) (logior (ash (screen-pixel x y) 8) #xFF) :nodes core::mc6847-vdg-nodes :rows coco-rows)
