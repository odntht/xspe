;;;; texturecode.lisp - what texture.c sends the RSX, printed as C: kills and texture samples, their programs grv's
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Each draw covers the surface, 64 pixels each way; texture coordinate 0 goes from 0 to 1 over it, so each of the texture's
;;;; 8 x 8 texels is 8 x 8 pixels and no pixel's centre is on the edge of one. Which pixel has which texel texture.c works out
;;;; itself. A draw is a new thing for the chip each, in this order: a kill with no texture, a texture in rows, one in Morton's
;;;; order, coordinates from registers, a kill by what was sampled, the division by q, a level by its number, the filter.
;;;; What is sent for a unit, and in which order, is what [PSL1GHT]'s library sends.
;;;; (rsxcode.lisp, before this file, has what the draws share)
(in-package :isel)

(setq *draw-size* 64)
(defparameter *texture-corners* '((-0.5 -0.5) (191.5 -0.5) (-0.5 191.5)) "every pixel's centre is inside")
(defparameter *texture-at* #x1300000 "the texture in rows, its second level behind it")
(defparameter *texture-morton* #x1301000 "the same in Morton's order, one level")
(defparameter *texture-pitch* 64 "bytes from row to row, at both levels")
(defparameter *texture-ground* #xFF202040 "what the RSX clears the surface to")
(defparameter *texture-colour* '(255 51 153 255) "a draw's with no texture: red green blue alpha")

(defun texture-unit (at rows levels min mag)
  "the methods of unit 0: 8 x 8 texels of A8R8G8B8 at AT in the RSX's memory, in ROWS or in Morton's order; the filters'
   codes (1 the nearest, 2 between them, 3 the nearest of the nearest level), clamped at the edges"
  (macrolet ((m (name &rest parts) `(draw-m '(,(symbol-name name) 0) (isa.rsx:rsx-word ,name ,@parts))))
    (let ((edge (isa.rsx:gfx->rsx address-mode (gfx-code address-mode clamp-to-edge))))
      (list (draw-m '("NV4097_SET_TEXTURE_OFFSET" 0) at)
            (m NV4097_SET_TEXTURE_FORMAT :location 1 :borderless 1 :dimension 2 :format (if rows #xA5 #x85) :levels levels)
            (m NV4097_SET_TEXTURE_CONTROL1 :sources #xE4 :choices #xAA)
            (m NV4097_SET_TEXTURE_IMAGE_RECT :width 8 :height 8)
            (m NV4097_SET_TEXTURE_CONTROL3 :depth 1 :pitch (if rows *texture-pitch* 0))
            (m NV4097_SET_TEXTURE_CONTROL0 :enable 1 :max-lod (ash (1- levels) 8))
            (m NV4097_SET_TEXTURE_FILTER :convolution 1 :min min :mag mag)
            (m NV4097_SET_TEXTURE_ADDRESS :wrap-s edge :wrap-t edge :wrap-r edge)
            ;; what the chip still has of the texture that was there
            (draw-m "NV4097_INVALIDATE_L2" 1)))))

(defun texture-in (k) "component K of texture coordinate 0" (grv "input" :imm (+ 16 k)))
(defun texture-c (x) (grv "const" :imm (f32-bits x)))
(defun texture-sample (coordinates &key (level (gfx-code shade-lod implicit)) at (flags 0))
  "unit 0 at COORDINATES, four nodes; AT the level's -> the texel's four"
  (loop for x in (append coordinates (and at (list at))) for i from 0 do (grv-stage i x))
  (let ((s (grv-sample 0 (gfx-code shade-dim dim-2d) level flags (if at 5 4)))) (loop for k below 4 collect (grv-out s k +grv-u32+))))
(defun texture-plain (&rest options) (apply #'texture-sample (loop for k below 4 collect (texture-in k)) options))

(defvar *texture-n* 0)
(defvar *texture-table* nil)
(defun texture-draw (name rule scale unit graph)
  "draw NAME: texture coordinate 0 is SCALE times (0 to 1, 0 to 1, 1, 1), UNIT the unit's methods, GRAPH gives the colour's
   four nodes and the bool that kills or nil; RULE says to texture.c what is right"
  (let* ((k *texture-n*) (at (+ *draw-fragment* (* #x1000 k))) (s (progn (grv-reset) (grv "state0" :imm 0))))
    (destructuring-bind (colour &optional kill) (funcall graph)
      (when kill (setq s (grv "kill" s kill)))
      (loop for c in colour for i from 0 do (setq s (grv "output" s c :imm i)))
      (grv-root s)
      (draw-c (format nil "texture_fragment_~D" k) (draw-words (grvrsx-fp-compile 1) #'grvrsx-fp-memory-word))
      (let ((control (draw-control kill)))
        (draw-state (format nil "texture_state_~D" k)
                    (draw-vertex #x81 (list 0 (lambda (c) (grv "input" :imm c))) (list 7 (lambda (c) (grv "input" :imm (+ 12 c)))))
                    9 #x4020 at control unit)))
    (draw-triangle (format nil "texture_triangle_~D" k) *texture-corners*
                   (loop for (x y) in *texture-corners* collect (mapcar (lambda (v) (* scale v)) (list (/ x 64.0) (/ y 64.0) 1.0 1.0))))
    (push (format nil "{ \"~A\", ~A, 0x~X, WORDS(~D) }," name rule at k) *texture-table*)
    (incf *texture-n*)))

(let ((rows (texture-unit *texture-at* t 1 1 1)))
  (texture-draw "A KILL WITH NO TEXTURE" "LEFT_HALF_KILLED" 1.0 nil
                (lambda () (list (loop for c in *texture-colour* collect (texture-c (/ (float c 1.0) 255.0)))
                                 (grv "flt" (texture-in 0) (texture-c 0.5)))))
  (texture-draw "A TEXTURE IN ROWS" "TEXEL" 1.0 rows (lambda () (list (texture-plain))))
  (texture-draw "ONE IN MORTON'S ORDER" "TEXEL" 1.0 (texture-unit *texture-morton* nil 1 1 1) (lambda () (list (texture-plain))))
  (texture-draw "AT COORDINATES WORKED OUT" "MIRRORED" 1.0 rows
                (lambda () (list (texture-sample (list (grv "fadd" (texture-c 1.0) (grv "xor" (texture-in 0) (grv "const" :imm #x80000000)))
                                                       (texture-in 1) (texture-c 0.0) (texture-c 1.0))))))
  (texture-draw "KILLED WHERE ITS ALPHA IS 0" "ALPHA_KILLED" 1.0 rows
                (lambda () (let ((texel (texture-plain))) (list texel (grv "flt" (fourth texel) (texture-c 0.5))))))
  (texture-draw "DIVIDED BY Q" "TEXEL" 2.0 rows (lambda () (list (texture-plain :flags +shade-sample-project+))))
  (texture-draw "THE SECOND LEVEL BY ITS NUMBER" "SECOND_LEVEL" 1.0 (texture-unit *texture-at* t 2 3 1)
                (lambda () (list (texture-plain :level (gfx-code shade-lod explicit) :at (texture-in 2)))))
  (texture-draw "BETWEEN THE TEXELS" "BETWEEN" 1.0 (texture-unit *texture-at* t 1 2 2) (lambda () (list (texture-plain)))))

(draw-out "draw_clear" (list (draw-m "NV4097_SET_COLOR_CLEAR_VALUE" *texture-ground*) (draw-m "NV4097_CLEAR_SURFACE" #xF0)
                             (draw-m "NV4097_WAIT_FOR_IDLE" 0)))
(draw-copy)
(format t "#define DRAW_GROUND 0x~8,'0Xu~%" *texture-ground*)
(format t "#define DRAW_COLOUR 0x~2,'0X~{~2,'0X~}u~%" (fourth *texture-colour*) (subseq *texture-colour* 0 3))
(format t "enum { TEXTURE_ROWS = 0x~X, TEXTURE_MORTON = 0x~X, TEXTURE_PITCH = ~D };~%" *texture-at* *texture-morton* *texture-pitch*)
(format t "#define TEXTURE_DRAWS \\~%~{~A \\~%~}~%" (reverse *texture-table*))
