;;;; nopixelpicture.lisp - DEFINE-PIXEL-PICTURE and DEFINE-PIXEL-DRAWS (pixelpicture.lisp, pixeldraws.lisp) for a GPU host without the compute rasterizer's calls.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :present)

(eval-when (:compile-toplevel :load-toplevel :execute) (export '(define-pixel-picture define-pixel-draws)))

(declaim (type u32 *pixel-raster*))
(defparameter *pixel-raster* 0 "1 when it was said")

(defmacro define-pixel-picture (name &rest description)
  (declare (ignore description))
  `(defun ,name ()
     "0: this host makes no picture from a machine's rules, the caller shows the processor's; said once"
     (when (and (= *pixel-raster* 0) (= (pr-open *present*) 1))
       (setq *pixel-raster* 1)
       (host-write-string "present: this GPU host has no compute rasterizer: the processor makes the picture") (host-newline))
     0))

(defmacro define-pixel-draws ((name (state type) command) &rest description)
  (declare (ignore description))
  `(defun ,name (,state ,command from to)
     "2: this host draws no primitive from a machine's rules; the caller sends what the processor drew"
     (declare (type ,type ,state) (type u32 ,command) (type s32 from to) (ignore ,state ,command from to))
     2))
