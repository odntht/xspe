;;;; present.lisp - Midway 8080 224x256 portrait picture: hashing and presenter hook.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.midway8080)

(declaim (type u64 *hash-every*))
(defparameter *hash-every* 0)

(defun mw-size () (+ +screen-w+ (ash +screen-h+ 16)))

(defun screen-pixel (x y)
  "screen pixel at portrait (X, Y) as #x00RRGGBB"
  (declare (type u32 x y))
  (isa.mw8080:screen-pixel *screen* x y *overlay*))

(define-picture-hash mw-frame-hash (mw-size) (x y) (screen-pixel x y))

(declaim (notinline mw-show))
(defun mw-show ()
  "show the screen: nothing without a presenter"
  nil)

(defun mw-frame ()
  "a frame ended: shown, hashed when asked"
  (picture-frame-end *frames* 1 mw-show *hash-every* mw-frame-hash (mw-size))
  nil)
