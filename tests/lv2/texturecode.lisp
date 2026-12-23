;;;; texturecode.lisp - what texture.c sends the RSX, printed as C: kills and texture samples, their programs grv's
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Each draw covers the surface, 64 pixels each way; texture coordinate 0 goes from 0 to 1 over it, so each of the texture's
;;;; 8 x 8 texels is 8 x 8 pixels and no pixel's centre is on the edge of one. Which pixel has which texel texture.c works out
;;;; itself. A draw is a new thing for the chip each, in this order: a kill with no texture, a texture in rows, one in Morton's
;;;; order, coordinates from registers, a kill by what was sampled, the division by q, a level by its number, the filter. A
;;;; console has answered those eight. The ones after them tell apart what they could not: a texture made smaller, by its nearest
;;;; texel, by the filter and by the level that the chip chooses; q from r; a width from a height, and sizes that are no power
;;;; of 2; the address modes; a deep texture; what INVALIDATE_L2 and the kill's bit do.
;;;; What is sent for a unit, and in which order, is what [PSL1GHT]'s library sends.
;;;; (rsxcode.lisp, before this file, has what the draws share)
(in-package :isel)

(setq *draw-size* 64)
(defparameter *texture-corners* '((-0.5 -0.5) (191.5 -0.5) (-0.5 191.5)) "every pixel's centre is inside")
(defparameter *texture-at* #x1300000 "the texture in rows, its second level behind it")
(defparameter *texture-morton* #x1301000 "the same in Morton's order, one level")
(defparameter *texture-pitch* 64 "bytes from row to row, at both levels")
(defparameter *texture-wide* #x1302000 "8 x 4 texels in rows")
(defparameter *texture-wide-morton* #x1303000 "in Morton's order")
(defparameter *texture-odd* #x1304000 "12 x 5 in rows")
(defparameter *texture-deep* #x1305000 "8 x 8 x 8 in Morton's order")
(defparameter *texture-large* #x1310000 "256 x 256 in rows of 1024 bytes, with two smaller levels behind it")
(defparameter *texture-border* #xFF8040C0)
(defparameter *texture-ground* #xFF202040 "what the RSX clears the surface to")
(defparameter *texture-colour* '(255 51 153 255) "a draw's with no texture: red green blue alpha")

(defun texture-unit (at rows levels min mag &key (width 8) (height 8) (depth 1) (dimension 2) (pitch *texture-pitch*) (wrap '(clamp-to-edge clamp-to-edge)) (invalidate t))
  "the methods of unit 0: a texture of A8R8G8B8 at AT in the RSX's memory, in ROWS of PITCH bytes or in Morton's order; the
   filters' codes (1 the nearest, 2 between them, 3 the nearest of the nearest level), WRAP to the right and down"
  (macrolet ((m (name &rest parts) `(draw-m '(,(symbol-name name) 0) (isa.rsx:rsx-word ,name ,@parts))))
    (let ((edges (mapcar (lambda (w) (isa.rsx:rsx-enum-from-gfx 'address-mode (gfx-enum-code 'address-mode w))) wrap)))
      (append
       (list (draw-m '("NV4097_SET_TEXTURE_OFFSET" 0) at)
             (m NV4097_SET_TEXTURE_FORMAT :location 1 :borderless 1 :dimension dimension :format (if rows #xA5 #x85) :levels levels)
             (m NV4097_SET_TEXTURE_CONTROL1 :sources #xE4 :choices #xAA)
             (m NV4097_SET_TEXTURE_IMAGE_RECT :width width :height height)
             (m NV4097_SET_TEXTURE_CONTROL3 :depth depth :pitch (if rows pitch 0))
             (m NV4097_SET_TEXTURE_CONTROL0 :enable 1 :max-lod (ash (1- levels) 8))
             (m NV4097_SET_TEXTURE_FILTER :convolution 1 :min min :mag mag)
             (m NV4097_SET_TEXTURE_ADDRESS :wrap-s (first edges) :wrap-t (second edges) :wrap-r (first edges))
             (draw-m '("NV4097_SET_TEXTURE_BORDER_COLOR" 0) *texture-border*))
       ;; what the chip still has of the texture that was there
       (and invalidate (list (draw-m "NV4097_INVALIDATE_L2" 1)))))))

(defun texture-in (k) "component K of texture coordinate 0" (grv "input" :imm (+ 16 k)))
(defun texture-c (x) (grv "const" :imm (f32-bits x)))
(defun texture-sample (coordinates &key (level (gfx-code shade-lod implicit)) at (flags 0) (dim (gfx-code shade-dim dim-2d)))
  "unit 0 at COORDINATES, four nodes; AT the level's -> the texel's four"
  (loop for x in (append coordinates (and at (list at))) for i from 0 do (grv-stage i x))
  (let ((s (grv-sample 0 dim level flags (if at 5 4)))) (loop for k below 4 collect (grv-out s k +grv-u32+))))
(defun texture-plain (&rest options) (apply #'texture-sample (loop for k below 4 collect (texture-in k)) options))

(defvar *texture-n* 0)
(defvar *texture-table* nil)
(defun texture-draw (name rule place unit graph &key (kill-bit t) (again 0))
  "draw NAME: texture coordinate 0 is PLACE of (0 to 1, 0 to 1), or PLACE times (them, 1, 1); UNIT the unit's methods, GRAPH gives
   the colour's four nodes and the bool that kills or nil, KILL-BIT whether the chip is told of that; RULE says to texture.c what
   is right, AGAIN that the texture is changed and drawn once more: 1 as it is, 2 after INVALIDATE_L2"
  (let* ((k *texture-n*) (at (+ *draw-fragment* (* #x1000 k))) (s (progn (grv-reset) (grv "state0" :imm 0))))
    (destructuring-bind (colour &optional kill) (funcall graph)
      (when kill (setq s (grv "kill" s kill)))
      (loop for c in colour for i from 0 do (setq s (grv "output" s c :imm i)))
      (grv-root s)
      (draw-c (format nil "texture_fragment_~D" k) (draw-words (grvrsx-fp-compile 1) #'grvrsx-fp-memory-word))
      (let ((control (draw-control (and kill kill-bit))))
        (draw-state (format nil "texture_state_~D" k)
                    (draw-vertex #x81 (list 0 (lambda (c) (grv "input" :imm c))) (list 7 (lambda (c) (grv "input" :imm (+ 12 c)))))
                    9 #x4020 at control unit)))
    (draw-triangle (format nil "texture_triangle_~D" k) *texture-corners*
                   (loop for (x y) in *texture-corners* for u = (/ x 64.0) for v = (/ y 64.0)
                         collect (if (numberp place) (mapcar (lambda (v) (* place v)) (list u v 1.0 1.0)) (funcall place u v))))
    (push (format nil "{ \"~A\", ~A, ~D, 0x~X, WORDS(~D) }," name rule again at k) *texture-table*)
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
  (texture-draw "BETWEEN THE TEXELS" "BETWEEN" 1.0 (texture-unit *texture-at* t 1 2 2) (lambda () (list (texture-plain))))

  ;; three texels for a pixel, whose centre is the middle one's; two, whose edge it is; four, which is the third level's one.
  ;; The other filter is set to what would show
  (let ((plain (lambda () (list (texture-plain)))) (large (list :width 256 :height 256 :pitch 1024)))
    (texture-draw "A SMALLER ONE, THE NEAREST TEXEL" "SMALLER" 0.75 (apply #'texture-unit *texture-large* t 1 1 2 large) plain)
    (texture-draw "A SMALLER ONE, BETWEEN THE TEXELS" "SMALLER_MEAN" 0.5 (apply #'texture-unit *texture-large* t 1 2 1 large) plain)
    (texture-draw "THE LEVEL THAT THE CHIP CHOOSES" "THIRD_LEVEL" 1.0 (apply #'texture-unit *texture-large* t 3 3 1 large) plain)
    (texture-draw "DIVIDED BY Q AND NOT BY R" "TEXEL" (lambda (u v) (list (* 2.0 u) (* 2.0 v) 3.0 2.0)) rows
                  (lambda () (list (texture-plain :flags +shade-sample-project+))))
    (texture-draw "NOT DIVIDED" "TEXEL" (lambda (u v) (list u v 3.0 2.0)) rows plain)
    (texture-draw "8 BY 4 TEXELS IN ROWS" "WIDE" 1.0 (texture-unit *texture-wide* t 1 1 1 :height 4) plain)
    (texture-draw "8 BY 4 IN MORTON'S ORDER" "WIDE" 1.0 (texture-unit *texture-wide-morton* nil 1 1 1 :height 4) plain)
    (texture-draw "12 BY 5 TEXELS" "ODD" 1.0 (texture-unit *texture-odd* t 1 1 1 :width 12 :height 5) plain)
    ;; from half a texture before it to half a one behind it
    (loop for (name right down) in '(("REPEATED, MIRRORED" repeat mirrored-repeat) ("THE BORDER, THE EDGE" clamp-to-border clamp-to-edge)
                                     ("MIRRORED ONCE, EDGE AND BORDER" mirror-clamp-to-edge mirror-once-clamp-to-border))
          do (texture-draw name (format nil "WRAPPED(~D, ~D)" (isa.rsx:rsx-enum-from-gfx 'address-mode (gfx-enum-code 'address-mode right))
                                        (isa.rsx:rsx-enum-from-gfx 'address-mode (gfx-enum-code 'address-mode down)))
                           (lambda (u v) (list (- (* 2.0 u) 0.5) (- (* 2.0 v) 0.5) 1.0 1.0)) (texture-unit *texture-at* t 1 1 1 :wrap (list right down)) plain))
    (texture-draw "A DEEP TEXTURE" "DEEP" (lambda (u v) (list u v u 1.0)) (texture-unit *texture-deep* nil 1 1 1 :dimension 3 :depth 8)
                  (lambda () (list (texture-plain :dim (gfx-code shade-dim dim-3d)))))
    (texture-draw "CHANGED AND DRAWN AGAIN" "CHANGED_TOLD" 1.0 rows plain :again 1)
    (texture-draw "THE SAME AFTER INVALIDATE_L2" "CHANGED" 1.0 rows plain :again 2)
    (texture-draw "A KILL WITHOUT ITS BIT" "KILL_TOLD" 1.0 nil
                  (lambda () (list (loop for c in *texture-colour* collect (texture-c (/ (float c 1.0) 255.0))) (grv "flt" (texture-in 0) (texture-c 0.5))))
                  :kill-bit nil)))

(draw-out "draw_clear" (list (draw-m "NV4097_SET_COLOR_CLEAR_VALUE" *texture-ground*) (draw-m "NV4097_CLEAR_SURFACE" #xF0)
                             (draw-m "NV4097_WAIT_FOR_IDLE" 0)))
(draw-copy)
(format t "#define DRAW_GROUND 0x~8,'0Xu~%" *texture-ground*)
(format t "#define DRAW_COLOUR 0x~2,'0X~{~2,'0X~}u~%" (fourth *texture-colour*) (subseq *texture-colour* 0 3))
(draw-out "texture_invalidate" (list (draw-m "NV4097_WAIT_FOR_IDLE" 0) (draw-m "NV4097_INVALIDATE_L2" 1)))
(format t "enum { TEXTURE_ROWS = 0x~X, TEXTURE_MORTON = 0x~X, TEXTURE_PITCH = ~D, TEXTURE_WIDE = 0x~X, TEXTURE_WIDE_MORTON = 0x~X, TEXTURE_ODD = 0x~X, TEXTURE_DEEP = 0x~X, TEXTURE_LARGE = 0x~X };~%"
        *texture-at* *texture-morton* *texture-pitch* *texture-wide* *texture-wide-morton* *texture-odd* *texture-deep* *texture-large*)
(format t "#define TEXTURE_BORDER 0x~8,'0Xu~%" *texture-border*)
(format t "#define TEXTURE_DRAWS \\~%~{~A \\~%~}~%" (reverse *texture-table*))
