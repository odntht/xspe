;;;; present.lisp - Android display surface state, framebuffer scan-out and picture hashing.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :os.android)

(defconstant +fb-fmt-rgba8888+ 0)       ; little-endian R,G,B,A bytes (R in low byte)
(defconstant +fb-fmt-rgb565+   1)       ; little-endian 16-bit R5G6B5

(declaim (type u64 *fb-addr* *hash-every*)
         (type u32 *fb-w* *fb-h* *fb-stride* *fb-fmt* *fb-enabled* *present-count* *vbl-count*))
(defparameter *fb-addr* 0)
(defparameter *fb-w* 1080)
(defparameter *fb-h* 1920)
(defparameter *fb-stride* 1080)
(defparameter *fb-fmt* +fb-fmt-rgba8888+)
(defparameter *fb-enabled* 0)
(defparameter *present-count* 0)
(defparameter *vbl-count* 0)
(defparameter *hash-every* 0)

(defun display-reset ()
  (setq *fb-addr* 0
        *fb-w* 1080
        *fb-h* 1920
        *fb-stride* 1080
        *fb-fmt* +fb-fmt-rgba8888+
        *fb-enabled* 0
        *present-count* 0
        *vbl-count* 0)
  nil)

(defun android-size ()
  (+ *fb-w* (ash *fb-h* 16)))

(defun android-pixel (x y)
  "Active display surface pixel at (X, Y) as #x00RRGGBB."
  (declare (type u32 x y))
  (if (or (= *fb-enabled* 0) (= *fb-addr* 0))
      0
      (let ((idx (+ x (* y *fb-stride*))))
        (declare (type u32 idx))
        (case *fb-fmt*
          (0
           ;; Little-endian RGBA8888: byte 0 = R, byte 1 = G, byte 2 = B, byte 3 = A
           (let* ((w (wmem-read 32 (+ *fb-addr* (* idx 4))))
                  (r (ldb (byte 8 0) w))
                  (g (ldb (byte 8 8) w))
                  (b (ldb (byte 8 16) w)))
             (declare (type u32 w) (type u8 r g b))
             (logior (ash r 16) (ash g 8) b)))
          (1
           (rgb565-to-rgb888 (wmem-read 16 (+ *fb-addr* (* idx 2)))))
          (t 0)))))

(define-picture-hash android-frame-hash (android-size) (x y) (android-pixel x y))

(declaim (notinline android-show))
(defun android-show ()
  "Show the display picture: no-op without a presenter."
  nil)

(defun android-frame ()
  "Complete one display frame: present and hash when requested."
  (picture-frame-end *frames* 1 android-show *hash-every* android-frame-hash (android-size))
  nil)
