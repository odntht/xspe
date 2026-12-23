;;;; show.lisp - TRS-80 MC-10 screen through the presenter.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.mc10)

;; the MC6847's own rules (src/isa/mc6847/pixel.lisp), run by the graphics chip on the 20 KiB of RAM, where every
;; picture begins; a picture has 6 KiB at most
(present:define-pixel-picture mc10-picture
  :nodes core::mc6847-vdg-nodes
  :size (256 192) :x isa.mc6847::x :y isa.mc6847::y
  :program (4 k (isa.mc6847:vdg-insn k (vdg-pins)))
  :values ((isa.mc6847::base 0))
  :memories ((isa.mc6847::memory 65536 i (if (< i #x5000) (mem-read 8 (+ +ram+ i)) 0))
             (isa.mc6847::palette 16 i (isa.mc6847:vdg-colour i)))
  :colour isa.mc6847::rgb)

(define-picture-show mc10-show-made (mc10-size) (x y) (logior (ash (screen-pixel x y) 8) #xFF))

(defun mc10-show ()
  (when (= (mc10-picture) 0) (mc10-show-made))
  nil)
