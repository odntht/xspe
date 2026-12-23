;;;; nopixelpicture.lisp - DEFINE-PIXEL-PICTURE (pixelpicture.lisp) for a GPU host without the compute rasterizer's calls.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :present)

(eval-when (:compile-toplevel :load-toplevel :execute) (export '(define-pixel-picture)))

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
