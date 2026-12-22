;;;; present.lisp - Zeebo MDP framebuffer scan-out (RGB565 / XRGB8888), hashing and presenter hook.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.zeebo)

(defun zeebo-size ()
  "Packed (width | (height << 16)) for lib picture helpers."
  (+ *mdp-w* (ash *mdp-h* 16)))

(defun zeebo-screen-rgb (x y)
  "Active MDP framebuffer pixel at (X, Y) as #x00RRGGBB."
  (declare (type u32 x y))
  (if (= (logand *mdp-ctrl* 1) 0)
      0
      (let ((fmt (ldb (byte 2 1) *mdp-ctrl*))
            (base *mdp-fb-addr*)
            (stride *mdp-stride*))
        (declare (type u8 fmt) (type u32 base stride))
        (cond
          ((= fmt 0)
           ;; 16-bit RGB565
           (rgb565-to-rgb888 (zb-read16 (wrap 32 (+ base (* y stride) (* x 2))))))
          ((= fmt 1)
           ;; 32-bit XRGB8888
           (logand (zb-read32 (wrap 32 (+ base (* y stride) (* x 4)))) #xFFFFFF))
          (t 0)))))

(define-picture-hash zeebo-frame-hash (zeebo-size) (x y) (zeebo-screen-rgb x y))

(declaim (notinline zeebo-show))
(defun zeebo-show () nil)

(defun zeebo-present-frame ()
  (setq *frame-presented* 1)
  (picture-frame-end *frames* 1 zeebo-show *hash-every* zeebo-frame-hash (zeebo-size))
  nil)
