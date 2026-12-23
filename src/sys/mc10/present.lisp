;;;; present.lisp - TRS-80 MC-10 256x192 picture: hashing and presenter hook.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.mc10)

(declaim (type u64 *hash-every*))
(defparameter *hash-every* 0)

(defun mc10-size () (+ +screen-w+ (ash +screen-h+ 16)))

(defun screen-pixel (x y)
  (declare (type u32 x y))
  (mc10-rows-pixel x y))

(define-picture-hash mc10-frame-hash (mc10-size) (x y) (screen-pixel x y))

(declaim (notinline mc10-show))
(defun mc10-show () nil)

(defun mc10-frame ()
  (picture-frame-end *frames* 1 mc10-show *hash-every* mc10-frame-hash (mc10-size))
  nil)
