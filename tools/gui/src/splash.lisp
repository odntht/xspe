;;;; splash.lisp - the start: xspe's mark in the middle, on black and then over the ground, until the bar comes in.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The mark is a PNG of dist/mascot.svg that the build makes (program.cmake); without the tool for it there is none, and
;;;; the start is the ground alone. Its dots are weighted as the C menu's are (tools/gui/metro.c, mt_image).
(in-package :gui.xmb)

(declaim (type u32 *mark* *mark-w* *mark-h*))
(defparameter *mark* 0)                 ; its dots in guest memory, as the canvas has them; 0: no mark
(defparameter *mark-w* 0)
(defparameter *mark-h* 0)

(defun mark-open (at n)
  "the PNG at AT, N bytes long, is the mark; one that is none is said, and there is no mark"
  (declare (type u32 at n))
  (setq *mark* 0)
  (when (or (= n 0) (/= 0 (png-parse at n 0))) (return-from mark-open nil))
  (let ((size (png-raw-size)))
    (declare (type u64 size))
    (when (or (> *png-width* 512) (> *png-height* 512) (> size #x200000)) (return-from mark-open nil))
    (let ((idat (stage-alloc *png-idat-size*)) (raw (stage-alloc (wrap 32 size)))
          (dots (stage-alloc (* 4 *png-width* *png-height*))))
      (declare (type u32 idat raw dots))
      (when (and (/= idat 0) (/= raw 0) (/= dots 0)
                 (= 0 (png-decode at n idat raw dots (* 4 *png-width*) 0 0 255 0)))
        (setq *mark* dots *mark-w* *png-width* *mark-h* *png-height*))))
  nil)

(defun draw-picture (at iw ih x y w h a)
  "the picture of IW by IH dots at AT in the box, at the opacity A times its own"
  (declare (type u32 at) (type s32 iw ih x y w h a))
  (when (and (> a 0) (> w 0) (> h 0))
    (macrolet ((place (d0 d side n)
                 ;; the dot's middle in the picture, in 1/65536
                 `(truncate (* (- (/ (* (+ (float (- ,d ,d0) 1d0) 0.5d0) (float ,n 1d0)) (float ,side 1d0)) 0.5d0) 65536d0)))
               (sample (px py) `(mem-read 32 (+ at (* 4 (+ (* ,py iw) ,px))) :le)))
      (loop for row from (max y *clip-y0*) below (min (+ y h) *clip-y1*) do
        (let* ((fy (max 0 (place y row h ih))) (y0 (ash fy -16)) (wy (logand (ash fy -8) 255)) (y1 (min (+ y0 1) (- ih 1))))
          (declare (type s32 fy y0 wy y1))
          (loop for col from (max x *clip-x0*) below (min (+ x w) *clip-x1*) do
            (let* ((fx (max 0 (place x col w iw))) (x0 (ash fx -16)) (wx (logand (ash fx -8) 255))
                   (x1 (min (+ x0 1) (- iw 1))) (al 0) (r 0) (g 0) (b 0))
              (declare (type s32 fx x0 wx x1) (type u64 al r g b))
              (macrolet ((add (px py k)
                           `(let* ((q (sample ,px ,py)) (weight (* ,k (ash q -24))))
                              (declare (type u32 q) (type u64 weight))
                              (setq al (+ al weight) r (+ r (* weight (logand q 255)))
                                    g (+ g (* weight (logand (ash q -8) 255))) b (+ b (* weight (logand (ash q -16) 255)))))))
                (add x0 y0 (* (- 256 wx) (- 256 wy)))
                (add x1 y0 (* wx (- 256 wy)))
                (add x0 y1 (* (- 256 wx) wy))
                (add x1 y1 (* wx wy)))
              (when (> al 0)
                (dot col row (logior #xFF000000 (floor r al) (ash (floor g al) 8) (ash (floor b al) 16))
                     (truncate (* (ash al -16) a) 255)))))))))
  nil)

(defun draw-mark (light)
  "the mark in the middle at the share LIGHT of its opacity"
  (declare (type double-float light))
  (when (and (/= *mark* 0) (> light 0.004d0))
    (let ((side (truncate (min (* (float *cv-h* 1d0) 0.42d0) (* (float *cv-w* 1d0) 0.42d0)))))
      (declare (type s32 side))
      (draw-picture *mark* *mark-w* *mark-h* (truncate (- *cv-w* side) 2) (truncate (- *cv-h* side) 2) side side
                    (truncate (* 255d0 light)))))
  nil)
