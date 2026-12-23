;;;; video.lisp - Midway 8080 picture: the 7 KiB of 1-bpp VRAM as they are at VBlank, a pixel by the board's own rules.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; VRAM is at 2400h-3FFFh (offset 0400h-1FFFh in +RAM+). A pixel of the 224 x 256 portrait picture out of it is
;;;; src/isa/mw8080/pixel.lisp's, with the coloured films or without (*OVERLAY*).

(in-package :sys.midway8080)

(define-picture-rows mw-rows
  :isa isa.mw8080:screen :step isa.mw8080:screen-step :state (isa.mw8080:make-screen)
  :size (224 256) :x isa.mw8080::x :y isa.mw8080::y :colour isa.mw8080::rgb
  :program (2 k (isa.mw8080:screen-insn k *overlay*))
  :memories ((isa.mw8080::memory 8192 i (if (< i isa.mw8080:+screen-bytes+) (mem-read 8 (+ +ram+ #x0400 i)) 0) :page 1024)))

(defun mw-latch-picture ()
  "keep the picture as it is now, at VBlank: the program goes on writing before the frame is shown"
  (dotimes (y +screen-h+) (mw-rows-line y))
  nil)
