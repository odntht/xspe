;;;; screenhost.lisp - the processor's side of screen.c: the MC6847's pixel by the same rules, lowered and linked with it.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
(in-package :isa.mc6847)

(declaim (type vdg *screen*))
(defvar *screen* (make-vdg))
(define-entry screen-byte "screen_byte" (at byte)
  "byte AT of the machine's memory"
  (declare (type u32 at byte))
  (setf (aref (vdg-memory *screen*) (logand at 65535)) (logand byte 255))
  0)
(define-entry screen-start "screen_start" (pins base)
  "the pins and where the picture begins"
  (declare (type u32 pins base))
  (macrolet ((colours () `(progn ,@(loop for c in *vdg-colours* for i from 0 collect `(setf (aref (vdg-palette *screen*) ,i) ,c)))))
    (colours))
  (setf (vdg-base *screen*) (logand base 65535))
  (vdg-assemble *screen* pins)
  0)
(define-entry screen-pixel "screen_pixel" (x y)
  "the pixel's colour, #xRRGGBB"
  (declare (type u32 x y))
  (setf (vdg-x *screen*) x (vdg-y *screen*) y)
  (dotimes (k +vdg-steps+) (vdg-step *screen* (aref (vdg-program *screen*) k)))
  (the u32 (vdg-rgb *screen*)))
