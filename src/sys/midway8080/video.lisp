;;;; video.lisp - Midway 8080 picture: the 7 KiB of 1-bpp VRAM as they are at VBlank, a pixel by the board's own rules.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; VRAM is at 2400h-3FFFh (offset 0400h-1FFFh in +RAM+). A pixel of the 224 x 256 portrait picture out of it is
;;;; src/isa/mw8080/pixel.lisp's, with the coloured films or without (*OVERLAY*).

(in-package :sys.midway8080)

(declaim (type isa.mw8080:screen *screen*))
(defvar *screen* (isa.mw8080:make-screen))
;; made anew at each VBlank, before a frame is shown: no part of a state
(define-run-variables *screen*)

(defun mw-latch-picture ()
  "keep the picture's memory as it is now, at VBlank: the program goes on writing before the frame is shown"
  (let ((memory (isa.mw8080:screen-memory *screen*)))
    (dotimes (i isa.mw8080:+screen-bytes+) (setf (aref memory i) (mem-read 8 (+ +ram+ #x0400 i)))))
  nil)
