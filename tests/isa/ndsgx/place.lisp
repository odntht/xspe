;;;; place.lisp - where the reference rasterizer draws: no place outside the 256 x 192 picture, whatever a polygon's corners are.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A pixel's instructions take their place in the picture, AT, for below 49152 (pixel.lisp): the graph made of them
;;;; trusts that bound. Here PLOT notes each place it is called for, over 400 random polygons of 3 to 10 corners as the
;;;; viewport gives them (X 0 to 511, Y 0 to 255), small ones and ones larger than the screen. Evaluated only: a
;;;; compiled program calls PLOT with no way between.

(in-package :isa.ndsgx)

(defvar *place-calls* 0)
(defvar *place-least* 49152)
(defvar *place-most* 0)
(defvar *place-outside* 0)
(defvar *place-seed* 77)
(defun place-random (n)
  (setq *place-seed* (mod (+ (* *place-seed* 1103515245) 12345) 2147483648))
  (mod (ash *place-seed* -8) n))

(let ((draws (symbol-function 'plot)))
  (setf (symbol-function 'plot)
        (lambda (gx x y e edge)
          (let ((at (+ x (* 256 y))))
            (incf *place-calls*)
            (setq *place-least* (min *place-least* at) *place-most* (max *place-most* at))
            (if (and (<= 0 x 255) (<= 0 y 191))
                (when (= (mod *place-calls* 64) 0) (funcall draws gx x y e edge))     ; not all of them: it is slow
                (incf *place-outside*))))))

(let ((g (make-gx)))
  (gx-reset g)
  (gx-init-gfx g)
  (setf (aref (gx-p-attr g) 0) (ash 31 16) (aref (gx-p-flags g) 0) 0 (aref (gx-p-texp g) 0) 0)
  (dotimes (k 400)
    (let ((n (+ 3 (place-random 8))) (cx (place-random 512)) (cy (place-random 256))
          (reach (if (= (place-random 10) 0) 300 (+ 1 (place-random 40)))))
      (setf (aref (gx-p-n g) 0) n)
      (dotimes (i n)
        (flet ((near (c limit) (max 0 (min limit (+ c (- (place-random (* 2 reach)) reach))))))
          (setf (aref (gx-p-v g) i) i (aref (gx-p-z g) i) (place-random 65536) (aref (gx-p-w g) i) (+ 1 (place-random 65535))
                (vx g fx i) (near cx 511) (vx g fy i) (near cy 255))))
      (polygon-gfx g 0))))

(format t "ndsgx_place: 400 polygons, ~D pixels, at the places ~D to ~D of 49152; outside the picture: ~D~%"
        *place-calls* *place-least* *place-most* *place-outside*)
(unless (= *place-outside* 0) (error "ndsgx_place: the reference draws outside its picture"))
