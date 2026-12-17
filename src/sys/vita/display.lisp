;;;; display.lisp - the Vita's display: the frame buffer it scans out, vblanks on the guest's clock, showing a frame.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The display controller scans out a frame buffer in the guest's memory:
;;;; its address, its pitch and size in pixels, its pixel format, as
;;;; sceDisplaySetFrameBuf sets them (the HLE's display.lisp; an lle build's
;;;; kernel driver would): this file does not depend on the HLE. The screen
;;;; is 960 x 544; the formats are SCE_DISPLAY_PIXELFORMAT_A8B8G8R8 (0: the
;;;; bytes R, G, B, A) and A2B10G10R10 (#x60000000) [VITAHEADERS
;;;; psp2/display.h].
;;;;
;;;; Vblanks come every 1/60 s of the guest's clock (+DSP-REFRESH-INSNS+ of
;;;; *CPU-INSNS*): DISPLAY-TICK, from the run loop and from the scheduler when
;;;; every thread waits (hle/thread.lisp moves the clock to *DSP-NEXT-VBLANK*).
;;;; A vblank after a new frame buffer was set (a flip) shows it through the
;;;; presenter: the image of it when the GPU drew it (a colour surface,
;;;; src/present/gxm.lisp), else the memory as the CPU wrote it
;;;; (src/present/picture.lisp).

(in-package :sys.vita)

(defconstant +dsp-refresh-insns+ (floor +cpu-hz+ 60))
(defconstant +dsp-width+ 960)
(defconstant +dsp-height+ 544)

(declaim (type u32 *dsp-base* *dsp-pitch* *dsp-format* *dsp-width* *dsp-height* *dsp-pending*)
         (type u64 *dsp-vblanks* *dsp-flips* *dsp-shown* *dsp-next-vblank*))
(defparameter *dsp-base* 0)
(defparameter *dsp-pitch* 0)
(defparameter *dsp-format* 0)
(defparameter *dsp-width* 0)
(defparameter *dsp-height* 0)
(defparameter *dsp-pending* 0)     ; 1: a frame buffer set since the last vblank showed one
(defparameter *dsp-vblanks* 0)
(defparameter *dsp-flips* 0)       ; frame buffers set
(defparameter *dsp-shown* 0)       ; frames shown through the presenter
(defparameter *dsp-next-vblank* +dsp-refresh-insns+)
(declaim (type u32 *dsp-hash*))
(defparameter *dsp-hash* 0)        ; 1: each shown frame's hash said (--frame-hashes)

;; the shown frame (offscreen) hashed by its pixels' R G B A (lib/picture.lisp)
(define-picture-hash display-frame-hash (+ +dsp-width+ (* 65536 +dsp-height+)) (x y) (present:host-vkp-pixel x y))

(defun display-say-hash ()
  "the shown frame's hash, said"
  (say 0 "frame " (udec *dsp-vblanks*) " shown " (udec *dsp-shown*) " hash " (hex (display-frame-hash) 16))
  nil)

(defun display-set (base pitch format width height)
  "the frame buffer the next vblank shows (BASE 0: none, the screen black)"
  (declare (type u32 base pitch format width height))
  (setq *dsp-base* base *dsp-pitch* pitch *dsp-format* format *dsp-width* width *dsp-height* height
        *dsp-pending* 1 *dsp-flips* (+ *dsp-flips* 1))
  (say 2 "display: frame buffer " (hex base 8) " " (udec width) "x" (udec height) " pitch " (udec pitch)
       " format " (hex format 1))
  nil)

(defun display-rgba (w)
  "a pixel word of the frame buffer's format as R G B A bytes, R lowest"
  (declare (type u32 w))
  (if (= *dsp-format* #x60000000)
      (logior (ldb (byte 8 2) w) (ash (ldb (byte 8 12) w) 8) (ash (ldb (byte 8 22) w) 16) #xFF000000)
      (logior w #xFF000000)))

(defun display-show ()
  "show the frame buffer through the presenter -> 1, or 0 when nothing was shown"
  (let ((w (min *dsp-width* +dsp-width+)) (h (min *dsp-height* +dsp-height+)) (base *dsp-base*))
    (declare (type u32 w h base))
    (when (and (/= base 0) (/= (gxmvk:present-vita-target-image base) 0))
      (present:present-frame-end present:*present* (gxmvk:present-vita-target-image base))
      (setq *dsp-shown* (+ *dsp-shown* 1))
      (when (= *dsp-hash* 1) (display-say-hash))
      (return-from display-show 1))
    (if (or (= base 0) (= w 0) (= h 0) (= (present:present-picture w h) 0))
        0
        (progn
          (dotimes (y h)
            (dotimes (x w)
              (present:present-picture-put (+ x (* y w))
                                           (display-rgba (mem-read 32 (wrap 32 (+ base (* 4 (+ x (* y *dsp-pitch*))))) :le)))))
          (present:present-show)
          (setq *dsp-shown* (+ *dsp-shown* 1))
          (when (= *dsp-hash* 1) (display-say-hash))
          1))))

(declaim (notinline display-tick))
(defun display-tick ()
  "the vblank whose time has come: counted, a new frame shown -> 1, or 0 when none was due"
  (if (>= *cpu-insns* *dsp-next-vblank*)
      (progn
        (setq *dsp-vblanks* (+ *dsp-vblanks* 1)
              *dsp-next-vblank* (wrap 64 (+ *dsp-next-vblank* +dsp-refresh-insns+)))
        (when (< *dsp-next-vblank* *cpu-insns*)          ; a long run: no burst of vblanks
          (setq *dsp-next-vblank* (wrap 64 (+ *cpu-insns* +dsp-refresh-insns+))))
        (when (= *dsp-pending* 1)
          (setq *dsp-pending* 0)
          (display-show))
        1)
      0))
