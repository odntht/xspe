;;;; present.lisp - Xbox 360 display surface state, framebuffer scan-out and picture hashing.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.x360)

(defconstant +fb-fmt-xrgb8888+ 0)       ; big-endian 32-bit X8R8G8B8 / A8R8G8B8
(defconstant +fb-fmt-rgb565+   1)       ; big-endian 16-bit R5G6B5

(declaim (type u32 *fb-addr* *fb-w* *fb-h* *fb-stride* *fb-fmt* *fb-enabled*
                   *vd-swap-count* *vbl-count* *pad-buttons*)
         (type u64 *hash-every*))
(defparameter *fb-addr* 0)
(defparameter *fb-w* 1280)
(defparameter *fb-h* 720)
(defparameter *fb-stride* 1280)
(defparameter *fb-fmt* +fb-fmt-xrgb8888+)
(defparameter *fb-enabled* 0)
(defparameter *vd-swap-count* 0)
(defparameter *vbl-count* 0)
(defparameter *pad-buttons* 0)
(defparameter *hash-every* 0)

(defun display-reset ()
  (setq *fb-addr* 0
        *fb-w* 1280
        *fb-h* 720
        *fb-stride* 1280
        *fb-fmt* +fb-fmt-xrgb8888+
        *fb-enabled* 0
        *vd-swap-count* 0
        *vbl-count* 0
        *pad-buttons* 0)
  nil)

(defun x360-size ()
  (+ *fb-w* (ash *fb-h* 16)))

(defun x360-pixel (x y)
  "Active front-buffer pixel at (X, Y) as #x00RRGGBB."
  (declare (type u32 x y))
  (if (or (= *fb-enabled* 0) (= *fb-addr* 0))
      0
      (let ((idx (+ x (* y *fb-stride*))))
        (declare (type u32 idx))
        (case *fb-fmt*
          (0 (logand (mem-read 32 (wrap 32 (+ *fb-addr* (* idx 4)))) #xFFFFFF))
          (1 (rgb565-to-rgb888 (mem-read 16 (wrap 32 (+ *fb-addr* (* idx 2))))))
          (t 0)))))

(define-picture-hash x360-frame-hash (x360-size) (x y) (x360-pixel x y))

(declaim (notinline x360-show))
(defun x360-show ()
  "Show the display picture: no-op without a presenter."
  nil)

(defun x360-frame ()
  "Complete one display frame: present and hash when requested."
  (picture-frame-end *frames* 1 x360-show *hash-every* x360-frame-hash (x360-size))
  nil)
