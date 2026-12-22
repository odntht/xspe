;;;; present.lisp - N-Gage 176x208 LCD scan-out (RGB444/RGB565/XRGB8888), hashing and presenter hook.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.ngage)

(declaim (type u64 *hash-every*))
(defparameter *hash-every* 0)

(defun ngage-size ()
  (+ +screen-w+ (ash +screen-h+ 16)))

(defun rgb444-to-rgb888 (c)
  (declare (type u16 c))
  (let* ((r4 (ldb (byte 4 8) c))
         (g4 (ldb (byte 4 4) c))
         (b4 (ldb (byte 4 0) c))
         (r (logior (ash r4 4) r4))
         (g (logior (ash g4 4) g4))
         (b (logior (ash b4 4) b4)))
    (declare (type u8 r4 g4 b4 r g b))
    (logior (ash r 16) (ash g 8) b)))

(defun screen-pixel (x y)
  "Active 176x208 LCD pixel at (X, Y) as #x00RRGGBB."
  (declare (type u32 x y))
  (if (= (logand *lcd-ctrl* 1) 0)
      0
      (let ((fmt (ldb (byte 2 1) *lcd-ctrl*))
            (idx (+ x (* y +screen-w+)))
            (base *lcd-fb-addr*))
        (declare (type u8 fmt) (type u32 idx base))
        (case fmt
          (0 (rgb444-to-rgb888 (mem-read 16 (wrap 32 (+ base (* idx 2))) :le)))
          (1 (rgb565-to-rgb888 (mem-read 16 (wrap 32 (+ base (* idx 2))) :le)))
          (2 (logand (mem-read 32 (wrap 32 (+ base (* idx 4))) :le) #xFFFFFF))
          (t 0)))))

(define-picture-hash ngage-frame-hash (ngage-size) (x y) (screen-pixel x y))

(declaim (notinline ngage-show))
(defun ngage-show () nil)

(defun ngage-frame ()
  (picture-frame-end *frames* 1 ngage-show *hash-every* ngage-frame-hash (ngage-size))
  nil)
