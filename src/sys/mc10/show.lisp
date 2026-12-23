;;;; show.lisp - TRS-80 MC-10 screen through the presenter.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.mc10)

;; the MC6847's own rules (src/isa/mc6847/pixel.lisp), run by the graphics chip on what each line saw (vdg.lisp)
(present:define-pixel-picture mc10-picture :nodes core::mc6847-vdg-nodes :rows mc10-rows)

(define-picture-show mc10-show-made (mc10-size) (x y) (logior (ash (screen-pixel x y) 8) #xFF))

(defun mc10-show ()
  (when (= (mc10-picture) 0) (mc10-show-made))
  nil)
