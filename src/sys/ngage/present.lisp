;;;; present.lisp - N-Gage 176x208 LCD scan-out (RGB444/RGB565/XRGB8888), hashing and presenter hook.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A pixel out of the LCD's memory is src/isa/scanout/pixel.lisp's; here are where that memory is and what the
;;;; controller's number of a format means.

(in-package :sys.ngage)

(declaim (type u64 *hash-every*))
(defparameter *hash-every* 0)

(defun ngage-size ()
  (+ +screen-w+ (ash +screen-h+ 16)))

(defun lcd-format ()
  "the LCD's format, by the numbers of the frame buffer's description"
  (if (= (logand *lcd-ctrl* 1) 0)
      isa.scanout:+blank+
      (case (ldb (byte 2 1) *lcd-ctrl*)
        (0 isa.scanout:+rgb444+)
        (1 isa.scanout:+rgb565+)
        (2 isa.scanout:+xrgb8888+)
        (t isa.scanout:+blank+))))

(define-fb-picture screen
  :size (+screen-w+ +screen-h+) :format (lcd-format) :stride +screen-w+
  :word (i (mem-read 32 (wrap 32 (+ *lcd-fb-addr* (* i 4))) :le)))

(define-picture-hash ngage-frame-hash (ngage-size) (x y) (screen-pixel x y))

(declaim (notinline ngage-show))
(defun ngage-show () nil)

(defun ngage-frame ()
  (screen-latch)
  (picture-frame-end *frames* 1 ngage-show *hash-every* ngage-frame-hash (ngage-size))
  nil)
