;;;; present.lisp - Darwin 320x240 XRGB8888 display framebuffer scan-out, hashing and presenter hook.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :os.darwin)

(declaim (type u64 *hash-every*))
(defparameter *hash-every* 0)

(defun ios-size ()
  (+ +screen-w+ (ash +screen-h+ 16)))

(define-fb-picture screen
  :size (+screen-w+ +screen-h+) :format isa.scanout:+xrgb8888+ :stride +screen-w+
  :word (i (ios-r32 (wrap 64 (+ +fb-base+ (* i 4))))))

(define-picture-hash ios-frame-hash (ios-size) (x y) (screen-pixel x y))

(declaim (notinline ios-show))
(defun ios-show () nil)

(defun ios-frame ()
  (screen-latch)
  (picture-frame-end *frames* 1 ios-show *hash-every* ios-frame-hash (ios-size))
  nil)
