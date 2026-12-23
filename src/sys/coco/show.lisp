;;;; show.lisp - TRS-80 Color Computer screen through the presenter.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.coco)

;; the MC6847's own rules (src/isa/mc6847/pixel.lisp), run by the graphics chip on the 64 KiB of RAM
(present:define-pixel-picture coco-picture
  :nodes core::mc6847-vdg-nodes
  :size (256 192) :x isa.mc6847::x :y isa.mc6847::y
  :program (4 k (logior (ash k 8) (logand *vdg-ctrl* #xF8)))
  :values ((isa.mc6847::base *sam-vbase*))
  :memories ((isa.mc6847::memory 65536 i (mem-read 8 (+ +ram+ i)))
             (isa.mc6847::palette 16 i (isa.mc6847:vdg-colour i)))
  :colour isa.mc6847::rgb)

(define-picture-show coco-show-made (coco-size) (x y) (logior (ash (screen-pixel x y) 8) #xFF))

(defun coco-show ()
  (when (= (coco-picture) 0) (coco-show-made))
  nil)
