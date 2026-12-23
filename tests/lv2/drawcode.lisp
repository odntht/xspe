;;;; drawcode.lisp - what draw.c sends the RSX, printed as C (draw.cmake): two triangles, their programs and their commands
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The first triangle: a graph that hands input 0 to the position, and one of a constant colour. The second: input 3 goes
;;;; on to texture coordinate 0 as well, and the colour is that coordinate, so each corner has its own.
;;;; (rsxcode.lisp, before this file, has what the draws share)
(in-package :isel)

(setq *draw-items* t)
(defparameter *draw-ground* #xFF202040 "what the RSX clears the surface to")
(defparameter *draw-corners* '((16.25 12.25) (112.75 40.25) (40.25 116.75)) "in pixels, no centre of one on an edge")
(defparameter *draw-colour* '(255 51 153 255) "the first one's: red green blue alpha")
(defparameter *draw-corner-colours* '((1.0 0.0 0.0 1.0) (0.0 1.0 0.0 1.0) (0.0 0.0 1.0 1.0)) "the second one's")

;; an output mask's bits: 5 the point size, which the library always sets, 14 texture coordinate 0
(flet ((position (k) (grv "input" :imm k)) (attribute-3 (k) (grv "input" :imm (+ 12 k))) (texcoord-0 (k) (grv "input" :imm (+ 16 k)))
       (constant (k) (grv "const" :imm (f32-bits (/ (float (nth k *draw-colour*) 1.0) 255.0)))))
  (let ((control (draw-fragment "draw_fragment_0" #'constant)))
    (draw-state "draw_state_0" (draw-vertex 1 (list 0 #'position)) 1 #x20 *draw-fragment* control))
  (draw-triangle "draw_triangle_0" *draw-corners* nil)
  (let ((control (draw-fragment "draw_fragment_1" #'texcoord-0)))
    (draw-state "draw_state_1" (draw-vertex #x81 (list 0 #'position) (list 7 #'attribute-3)) 9 #x4020 (+ *draw-fragment* #x1000) control))
  (draw-triangle "draw_triangle_1" *draw-corners* *draw-corner-colours*))

;; the surface cleared: red, green, blue and alpha
(draw-out "draw_clear" (list (draw-m "NV4097_SET_COLOR_CLEAR_VALUE" *draw-ground*) (draw-m "NV4097_CLEAR_SURFACE" #xF0)
                             (draw-m "NV4097_WAIT_FOR_IDLE" 0)))

(draw-copy)
(format t "#define DRAW_GROUND 0x~8,'0Xu~%" *draw-ground*)
(format t "#define DRAW_COLOUR 0x~2,'0X~{~2,'0X~}u~%" (fourth *draw-colour*) (subseq *draw-colour* 0 3))
;; the corners in quarters of a pixel, for the program's own count of the pixels inside
(format t "static const int32_t draw_corners[3][2] = {~{ { ~D, ~D },~} };~%" (loop for (x y) in *draw-corners* append (list (round (* 4 x)) (round (* 4 y)))))
