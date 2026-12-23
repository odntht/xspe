;;;; show.lisp - Midway 8080 portrait screen through the presenter.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.midway8080)

;; the board's own rules (src/isa/mw8080/pixel.lisp), run by the graphics chip on the picture kept at VBlank
(present:define-pixel-picture mw-picture
  :nodes core::mw8080-screen-nodes
  :size (224 256) :x isa.mw8080::x :y isa.mw8080::y
  :program (2 k (isa.mw8080:screen-insn k *overlay*))
  :memories ((isa.mw8080::memory 8192 i (aref (isa.mw8080:screen-memory *screen*) i)))
  :colour isa.mw8080::rgb)

(define-picture-show mw-show-made (mw-size) (x y) (logior (ash (screen-pixel x y) 8) #xFF))

(defun mw-show ()
  (when (= (mw-picture) 0) (mw-show-made))
  nil)
