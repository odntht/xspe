;;;; present.lisp - TRS-80 Color Computer 256x192 picture: hashing and presenter hook.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.coco)

(declaim (type u64 *hash-every*))
(defparameter *hash-every* 0)

(defun coco-size () (+ +screen-w+ (ash +screen-h+ 16)))

(defun screen-pixel (x y)
  (declare (type u32 x y))
  (coco-rows-pixel x y))

(define-picture-hash coco-frame-hash (coco-size) (x y) (screen-pixel x y))

(declaim (notinline coco-show))
(defun coco-show () nil)

(defun coco-frame ()
  (picture-frame-end *frames* 1 coco-show *hash-every* coco-frame-hash (coco-size))
  nil)
