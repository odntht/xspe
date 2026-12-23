;;;; show.lisp - TI-99/4A screen through the presenter.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.ti99)

;; the TMS9918A's own rules (src/isa/tms9918a/pixel.lisp), run by the graphics chip on what each line saw (dev/video/tms9918)
(define-picture-show ti99-show (ti99-size) (x y) (logior (ash (screen-pixel x y) 8) #xFF) :nodes core::tms9918a-vdp-nodes :rows tms-rows)
