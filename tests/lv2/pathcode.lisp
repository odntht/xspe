;;;; pathcode.lisp - what path.c sends the RSX, printed as C: the ways of a real picture's draws, one asked at a time.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Four rectangles of a colour each, 32 x 40 pixels, are what most draws show, so that each pixel's colour is known: made of
;;;; triangles or quads out of vertex arrays in the RSX's memory or in main memory, by indices of 16 and of 32 bits, by constants
;;;; of the vertex program or of the fragment program changed between draws, over what is there by its alpha, and before or behind
;;;; one another. Then each kind of primitive with a flat colour, every vertex another one: whose colour a primitive has is what
;;;; the console says.
;;;; (rsxcode.lisp, before this file, has what the draws share)
(in-package :isel)

(setq *draw-items* t)
(defparameter *path-ground* #xFF202040 "what the RSX clears the surface to")
(defparameter *path-data* #x1300000 "vertices and indices in the RSX's memory: PATH_DATA's words")
(defparameter *path-rectangles* '((8 8) (56 24) (88 72) (24 80)) "their left upper corners")
(defparameter *path-colours* '((255 51 102 255) (51 204 85 255) (68 102 255 255) (238 187 34 255)))
(defun path-place (x y z) (list (/ (- x 64.0) 64.0) (/ (- 64.0 y) 64.0) (- (* 2.0 z) 1.0)))
(defun path-corners (r) (destructuring-bind (x y) (nth r *path-rectangles*) (list (list x y) (list (+ x 32) y) (list (+ x 32) (+ y 40)) (list x (+ y 40)))))

;;; ---- vertices and indices, one block of words for either memory

(defvar *path-words* nil "the words of the block, the last first")
(defun path-word (w) (push (ldb (byte 32 0) w) *path-words*))
(defun path-here () "the bytes so far" (* 4 (length *path-words*)))
(defun path-vertex (x y z colour)
  "16 bytes: the place as three floats, the colour as four bytes, red first"
  (dolist (v (path-place x y z)) (path-word (f32-bits v)))
  (path-word (reduce (lambda (a b) (logior (ash a 8) b)) colour)))
(defparameter *path-lists*
  (prog1 (path-here)
    (dotimes (r 4) (let ((c (path-corners r))) (dolist (k '(0 1 2 0 2 3)) (path-vertex (first (nth k c)) (second (nth k c)) 0.5 (nth r *path-colours*))))))
  "24 vertices of eight triangles")
(defparameter *path-quads*
  (prog1 (path-here) (dotimes (r 4) (dolist (c (path-corners r)) (path-vertex (first c) (second c) 0.5 (nth r *path-colours*)))))
  "16 vertices, four a rectangle")
(defparameter *path-indices* (loop for r below 4 append (loop for k in '(0 1 2 0 2 3) collect (+ k (* 4 r)))))
(defparameter *path-index-16*
  (prog1 (path-here) (loop for (a b) on *path-indices* by #'cddr do (path-word (logior (ash a 16) b)))) "24 indices of 16 bits")
(defparameter *path-index-32* (prog1 (path-here) (mapc #'path-word *path-indices*)) "and of 32")

;;; ---- the lists

(defun path-arrays (from)
  "attribute 0 three floats, attribute 3 four bytes as 0 to 1, 16 bytes a vertex, FROM a place in the block"
  (list (draw-m '("NV4097_SET_VERTEX_DATA_ARRAY_OFFSET" 0) (+ *path-data* from)) (draw-m '("NV4097_SET_VERTEX_DATA_ARRAY_OFFSET" 3) (+ *path-data* from 12))
        (draw-m '("NV4097_SET_VERTEX_DATA_ARRAY_FORMAT" 0) (logior 2 (ash 3 4) (ash 16 8)))
        (draw-m '("NV4097_SET_VERTEX_DATA_ARRAY_FORMAT" 3) (logior 4 (ash 4 4) (ash 16 8)))
        (draw-m "NV4097_SET_VERTEX_DATA_BASE_OFFSET" 0) (draw-m "NV4097_SET_VERTEX_DATA_BASE_INDEX" 0)
        ;; what the chip still has of the vertices that were there
        (draw-m "NV4097_INVALIDATE_VERTEX_CACHE_FILE" 0)))
(defun path-draw (topology &rest methods) (append (list (draw-m "NV4097_SET_BEGIN_END" topology)) methods (list (draw-m "NV4097_SET_BEGIN_END" 0))))
(defun path-run (first n) "N vertices or indices from FIRST" (logior (ash (1- n) 24) first))
(defparameter *path-idle* (list (draw-m "NV4097_WAIT_FOR_IDLE" 0)))

(defun path-input (from) (lambda (c) (grv "input" :imm (+ from c))))
(defun path-constant (n) (lambda (c) (grv "cbank" (grv "const" :imm (+ (* 4 n) c)) :imm 0)))

(defvar *path-table* nil)
(defvar *path-fragment* nil "the next fragment program's number")
(setq *path-fragment* 0)
(defun path-program (name value)
  "the fragment program whose colour is VALUE, printed as NAME -> its place, its control word, the words that are constants"
  (draw-graph (list 0 value))
  (draw-c name (draw-words (grvrsx-fp-compile 1) #'grvrsx-fp-memory-word))
  (prog1 (list (+ *draw-fragment* (* #x1000 *path-fragment*)) (draw-control) (loop for i below *grx-npatches* collect (list (aref *grx-patch-at* i) (aref *grx-patch-from* i))))
    (incf *path-fragment*)))

(defparameter *path-from-vertex* (path-program "path_program_colour" (path-input 4)))
(defparameter *path-from-constants* (path-program "path_program_constants" (lambda (c) (grv "cbank" (grv "const" :imm c) :imm 1))))
;; the place from attribute 0, whose fourth component is 1 where the array has three; the colour from attribute 3 as the
;; front's diffuse colour, output 1
(defparameter *path-plain-vertex* (draw-vertex 3 (list 0 (path-input 0)) (list 1 (path-input 12))))
;; the place moved by constant 0, the colour constant 1
(defparameter *path-moved-vertex*
  (draw-vertex 3 (list 0 (lambda (c) (grv "fadd" (grv "input" :imm c) (funcall (path-constant 0) c)))) (list 1 (path-constant 1))))

(defun path-ask (name rule lists &key main (program *path-from-vertex*) (vertex *path-plain-vertex*) (inputs 9) (depth nil) more)
  "draw NAME: LISTS the methods after its state, and MORE of the state; MAIN 1: vertices from main memory, 2: indices too"
  (let ((k (length *path-table*)))
    (draw-state (format nil "path_state_~D" k) vertex inputs #x21 (first program) (second program) more)
    (draw-out (format nil "path_list_~D" k) (append lists *path-idle*))
    (push (format nil "{ \"~A\", ~A, ~D, ~D, LISTS(~D) }," name rule (or main 0) (if depth 1 0) k) *path-table*)))

(let ((triangles 5) (quads 8))
  (path-ask "VERTICES IN THE RSX'S MEMORY" "RECTANGLES" (append (path-arrays *path-lists*) (path-draw triangles (draw-m "NV4097_DRAW_ARRAYS" (path-run 0 24)))))
  (path-ask "IN MAIN MEMORY" "RECTANGLES" (append (path-arrays *path-lists*) (path-draw triangles (draw-m "NV4097_DRAW_ARRAYS" (path-run 0 24)))) :main 1)
  (path-ask "INDICES OF 16 BITS" "RECTANGLES"
            (append (path-arrays *path-quads*) (list (draw-m "NV4097_SET_INDEX_ARRAY_ADDRESS" (+ *path-data* *path-index-16*) (ash 1 4)))
                    (path-draw triangles (draw-m "NV4097_DRAW_INDEX_ARRAY" (path-run 0 24)))))
  (path-ask "OF 32 BITS, ALL IN MAIN MEMORY" "RECTANGLES"
            (append (path-arrays *path-quads*) (list (draw-m "NV4097_SET_INDEX_ARRAY_ADDRESS" (+ *path-data* *path-index-32*) 1))
                    (path-draw triangles (draw-m "NV4097_DRAW_INDEX_ARRAY" (path-run 0 24)))) :main 2)
  (path-ask "QUADS" "RECTANGLES" (append (path-arrays *path-quads*) (path-draw quads (draw-m "NV4097_DRAW_ARRAYS" (path-run 0 16)))))
  ;; the first rectangle four times, each time moved and coloured by constants that the list changes
  (path-ask "THE VERTEX PROGRAM'S CONSTANTS" "RECTANGLES"
            (append (path-arrays *path-quads*)
                    (loop for r below 4 for (x y) in *path-rectangles* for (x0 y0) = (first *path-rectangles*)
                          append (list (append (draw-m "NV4097_SET_TRANSFORM_CONSTANT_LOAD" 0)
                                               (list (/ (- x x0) 64.0) (/ (- y0 y) 64.0) 0.0 0.0) (mapcar (lambda (v) (/ (float v 1.0) 255.0)) (nth r *path-colours*))))
                          append (path-draw quads (draw-m "NV4097_DRAW_ARRAYS" (path-run 0 4)))))
            :vertex *path-moved-vertex* :inputs 1)
  ;; half of the rectangle over the ground
  (path-ask "BLENDED BY ITS ALPHA" "HALVES"
            (append (path-arrays *path-quads*) (path-draw quads (draw-m "NV4097_DRAW_ARRAYS" (path-run 0 16)))) :program (path-program "path_program_half" (lambda (c) (if (= c 3) (grv "const" :imm (f32-bits 0.5)) (grv "input" :imm (+ 4 c)))))
            :more (list (draw-m "NV4097_SET_BLEND_FUNC_SFACTOR" #x03020302) (draw-m "NV4097_SET_BLEND_FUNC_DFACTOR" #x03030303)
                        (draw-m "NV4097_SET_BLEND_EQUATION" #x80068006) (draw-m "NV4097_SET_BLEND_ENABLE" 1)))
  ;; rectangle K at the depth 0.2, 0.6, 0.4, 0.8 of the whole height, so each pair that meets has an order: by immediate corners
  (path-ask "THE NEARER ONE STAYS" "NEARER"
            (loop for (x y w h z colour) in '((8 8 80 80 0.4 0) (40 40 80 80 0.6 1) (24 24 40 40 0.2 2) (0 64 128 24 0.5 3))
                  append (apply #'path-draw quads
                                (loop for (cx cy) in (list (list x y) (list (+ x w) y) (list (+ x w) (+ y h)) (list x (+ y h)))
                                      append (list (append (draw-m '("NV4097_SET_VERTEX_DATA4F_M" 12)) (mapcar (lambda (v) (/ (float v 1.0) 255.0)) (nth colour *path-colours*)))
                                                   (append (draw-m '("NV4097_SET_VERTEX_DATA4F_M" 0)) (path-place cx cy z) (list 1.0))))))
            :depth t
            :more (list (draw-m "NV4097_SET_DEPTH_FUNC" #x201) (draw-m "NV4097_SET_DEPTH_MASK" 1) (draw-m "NV4097_SET_DEPTH_TEST_ENABLE" 1))))

;;; ---- whose colour a flat primitive has: vertex K's red is 16 (K + 1)

(defvar *path-flat* nil)
(defun path-flat (name topology corners samples)
  "CORNERS of a primitive of TOPOLOGY, and a pixel in each piece of it, SAMPLES"
  (path-ask name "FLAT"
            (apply #'path-draw topology
                   (loop for (x y) in corners for k from 1
                         append (list (draw-m '("NV4097_SET_VERTEX_DATA4F_M" 12) (/ (* 16.0 k) 255.0) 0.5 0.25 1.0)
                                      (append (draw-m '("NV4097_SET_VERTEX_DATA4F_M" 0)) (path-place x y 0.5) (list 1.0)))))
            :more (list (draw-m "NV4097_SET_SHADE_MODE" #x1D00)))
  (push (list (1- (length *path-table*)) (length corners) samples) *path-flat*))
(flet ((middle (&rest corners) (list (round (/ (reduce #'+ (mapcar #'first corners)) (float (length corners)))) (round (/ (reduce #'+ (mapcar #'second corners)) (float (length corners)))))))
  (let ((six '((8 8) (56 8) (8 56) (72 72) (120 72) (72 120)))
        (zigzag '((8 104) (24 24) (48 104) (64 24) (88 104) (104 24)))
        (around '((64 8) (112 32) (112 88) (64 120) (16 88) (16 32)))
        (two '((8 8) (56 8) (56 56) (8 56) (72 64) (120 64) (120 120) (72 120)))
        (ladder '((8 24) (8 104) (56 24) (56 104) (112 24) (112 104))))
    (flet ((n (l k) (nth k l)))
      (path-flat "FLAT TRIANGLES" 5 six (list (middle (n six 0) (n six 1) (n six 2)) (middle (n six 3) (n six 4) (n six 5))))
      (path-flat "A FLAT STRIP" 6 zigzag (loop for k below 4 collect (middle (n zigzag k) (n zigzag (+ k 1)) (n zigzag (+ k 2)))))
      (path-flat "A FLAT FAN" 7 around (loop for k from 1 to 4 collect (middle (n around 0) (n around k) (n around (+ k 1)))))
      ;; each half of a quad
      (path-flat "FLAT QUADS" 8 two (loop for q in '(0 4) append (list (middle (n two q) (n two (+ q 1)) (n two (+ q 1)) (n two (+ q 2))) (middle (n two q) (n two (+ q 3)) (n two (+ q 3)) (n two (+ q 2))))))
      (path-flat "A FLAT STRIP OF QUADS" 9 ladder (loop for q in '(0 2) append (list (middle (n ladder q) (n ladder (+ q 1)) (n ladder (+ q 1)) (n ladder (+ q 3))) (middle (n ladder q) (n ladder (+ q 2)) (n ladder (+ q 2)) (n ladder (+ q 3))))))
      (path-flat "A FLAT POLYGON" 10 around (loop for k from 1 to 4 collect (middle (n around 0) (n around k) (n around (+ k 1))))))))

;;; ---- the last one, as it is the farthest from what a console has shown it takes

;; the words behind the fragment program's instructions, written by the RSX itself between the draws, and the program named
;; anew: [PSL1GHT]'s way
(path-ask "THE FRAGMENT PROGRAM'S CONSTANTS" "RECTANGLES"
          (append (path-arrays *path-quads*)
                  (loop for r below 4
                        append (list (draw-m "NV4097_WAIT_FOR_IDLE" 0))
                        append (loop for (word from) in (third *path-from-constants*)
                                     for at = (+ (first *path-from-constants*) (* 4 word)) for bits = (f32-bits (/ (float (nth from (nth r *path-colours*)) 1.0) 255.0))
                                     append (list (draw-m "NV3062_SET_CONTEXT_DMA_IMAGE_DESTIN" #xFEED0000) (draw-m "NV3062_SET_OFFSET_DESTIN" (logandc2 at 63))
                                                  (draw-m "NV3062_SET_COLOR_FORMAT" 11 #x10001000)
                                                  (draw-m "NV308A_POINT" (ash (logand at 63) -2) #x10001 #x10001)
                                                  (draw-m '("NV308A_COLOR" 0) (logior (ash (ldb (byte 16 0) bits) 16) (ash bits -16)) 0)))
                        append (list (draw-m "NV4097_SET_SHADER_PROGRAM" (logior (first *path-from-constants*) 1)))
                        append (path-draw 8 (draw-m "NV4097_DRAW_ARRAYS" (path-run (* 4 r) 4)))))
          :program *path-from-constants*)

(draw-out "draw_clear" (list (draw-m "NV4097_SET_COLOR_CLEAR_VALUE" *path-ground*) (draw-m "NV4097_CLEAR_SURFACE" #xF0) (draw-m "NV4097_WAIT_FOR_IDLE" 0)))
;; the depth of 24 bits to the farthest, the stencil to 0
(draw-out "draw_clear_all" (list (draw-m "NV4097_SET_COLOR_CLEAR_VALUE" *path-ground*) (draw-m "NV4097_SET_ZSTENCIL_CLEAR_VALUE" #xFFFFFF00) (draw-m "NV4097_CLEAR_SURFACE" #xF3)
                                 (draw-m "NV4097_WAIT_FOR_IDLE" 0)))
(draw-copy)
(draw-c "path_data" (reverse *path-words*))
(format t "enum { PATH_DATA = 0x~X, PATH_PROGRAM_COLOUR = 0x~X, PATH_PROGRAM_CONSTANTS = 0x~X, PATH_PROGRAM_HALF = 0x~X };~%" *path-data* (first *path-from-vertex*)
        (first *path-from-constants*) (+ *draw-fragment* (* #x1000 (1- *path-fragment*))))
(format t "#define DRAW_GROUND 0x~8,'0Xu~%" *path-ground*)
(format t "static const uint32_t path_colours[4] = {~{ 0x~8,'0Xu,~} };~%" (loop for (r g b a) in *path-colours* collect (logior (ash a 24) (ash r 16) (ash g 8) b)))
(format t "static const uint32_t path_rectangles[4][2] = {~{ { ~D, ~D },~} };~%" (reduce #'append *path-rectangles*))
(format t "static const struct { uint32_t draw, vertices, n, at[4][2]; } path_flat[] = {~%~{~A~%~}};~%"
        (loop for (k n samples) in (reverse *path-flat*) collect (format nil "{ ~D, ~D, ~D, {~{ { ~D, ~D },~} } }," k n (length samples) (reduce #'append samples))))
(format t "#define PATH_DRAWS \\~%~{~A \\~%~}~%" (reverse *path-table*))
