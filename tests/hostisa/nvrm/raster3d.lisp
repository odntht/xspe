;;;; raster3d.lisp - a graphics state's rasterizer, viewport and scissor on a Pascal card, by the methods that the clauses
;;;; of src/dev/gpu/nvgpu/state3d.lisp give: which pixels of a triangle are drawn.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; What has to be drawn is said by the state's own meaning (Vulkan's): a face is counter-clockwise as it is seen, with
;;;; row 0 on top; a depth outside the viewport's is cut away where the state clips, and drawn where it does not.

(in-package :hostisa.nvrm)

(defvar *r3* (make-gfx))
(declaim (type gfx *r3*) (type u32 *r3-cases*))
(defparameter *r3-cases* 0)
(defmacro r3 (&rest place) `(gfx-ref *r3* ,@place))

(defun r3-send-state ()
  (let ((m 0))
    (declare (type u32 m))
    (macrolet ((head (number count) `(setq m ,number))
               (word (v) `(progn (b3-send (* 4 m) ,v) (setq m (+ m 1)))))
      (dev.gpu.nvgpu::mx-state-methods (dev.gpu.nvgpu::raster (:host #xB197) *r3* 1) head word)
      (dev.gpu.nvgpu::mx-viewport-methods ((:host #xB197) *r3* 1) head word)))
  nil)
(defun r3-fresh ()
  "the whole target, nothing cut or culled"
  (setf (r3 raster discard) 0 (r3 raster cull-mode) (gfx-code cull-mode none) (r3 raster front-face) (gfx-code front-face counter-clockwise)
        (r3 raster polygon-mode-front) (gfx-code polygon-mode fill) (r3 raster polygon-mode-back) (gfx-code polygon-mode fill)
        (r3 raster depth-clamp) 0 (r3 raster depth-clip) 1 (r3 raster depth-negative-one) 0
        (r3 raster line-width) 1.0 (r3 raster point-size) 1.0 (r3 depth-bias enable) 0
        (r3 viewport 0 x) 0.0 (r3 viewport 0 y) 0.0 (r3 viewport 0 width) 16.0 (r3 viewport 0 height) 16.0
        (r3 viewport 0 min-depth) 0.0 (r3 viewport 0 max-depth) 1.0
        (r3 scissor 0 x) 0 (r3 scissor 0 y) 0 (r3 scissor 0 width) 16 (r3 scissor 0 height) 16)
  nil)
(defun r3-triangle (x0 y0 x1 y1 x2 y2 z)
  "in clip coordinates, W 1"
  (declare (type f32 x0 y0 x1 y1 x2 y2 z))
  (let ((m (nvrmm-map *b3-mem*)))
    (declare (type u32 m))
    (b3-words +b3-vertices+ (f32-bits x0) (f32-bits y0) (f32-bits z) #x3F800000 (f32-bits x1) (f32-bits y1) (f32-bits z) #x3F800000
              (f32-bits x2) (f32-bits y2) (f32-bits z) #x3F800000)
    ;; the vertices are read by the card after this
    (host-nvrm-fence))
  nil)
(defun r3-full (z) (declare (type f32 z)) (r3-triangle -1.0 -1.0 3.0 -1.0 -1.0 3.0 z))

(defun r3-draw (x0 y0 x1 y1)
  "the state sent, a clean target, the triangle -> the pixels that were drawn, and 1000 more for each that lies outside of
   X0 <= x < X1, Y0 <= y < Y1"
  (declare (type u32 x0 y0 x1 y1))
  (let ((m (nvrmm-map *b3-mem*)) (n 0))
    (declare (type u32 m n))
    (dotimes (i 512) (host-nvrm-map-write32 m (wrap 64 (* i 4)) +b3-before+))
    (host-nvrm-fence)
    (r3-send-state)
    (b3 (invalidate-shader-caches #x1011))
    (when (= (b3-draw (nvrmm-gpu-va *b3-mem*)) 0) (host-write-string "  no semaphore") (host-newline) (return-from r3-draw 999999))
    (dotimes (y 16)
      (dotimes (x 16)
        (unless (= (host-nvrm-map-read32 m (wrap 64 (+ (* y 128) (* x 4)))) +b3-before+)
          (setq n (+ n (if (and (>= x x0) (< x x1) (>= y y0) (< y y1)) 1 1001))))))
    n))
(defun r3-want (name k got least most)
  (declare (type string name) (type u32 k got least most))
  (setq *r3-cases* (+ *r3-cases* 1))
  (unless (and (>= got least) (<= got most))
    (setq *b3-bad* (+ *b3-bad* 1))
    (host-write-string "  not so: ") (host-write-string name) (host-write-string " ") (host-write-udec k) (host-write-string ": ")
    (host-write-udec got) (host-write-string " pixels, wanted ") (host-write-udec least)
    (unless (= least most) (host-write-string " to ") (host-write-udec most)) (host-newline))
  nil)

(defun r3-cases ()
  ;; the two ways round, both meanings of the front, the four modes
  (dotimes (k 16)
    (r3-fresh)
    (let* ((ccw (logand k 1)) (front (if (= ccw (ldb (byte 1 1) k)) 1 0)) (mode (ash k -2)))
      (declare (type u32 ccw front mode))
      (setf (r3 raster front-face) (if (logbitp 1 k) (gfx-code front-face counter-clockwise) (gfx-code front-face clockwise))
            (r3 raster cull-mode) mode)
      (if (= ccw 1) (r3-triangle -1.0 -1.0 -1.0 3.0 3.0 -1.0 0.5) (r3-full 0.5))
      (let ((want (if (logbitp (if (= front 1) 0 1) mode) 0 256)))
        (declare (type u32 want))
        (r3-want "culling" k (r3-draw 0 0 16 16) want want))))
  (r3-fresh) (r3-full 0.5) (setf (r3 raster discard) 1) (r3-want "discard" 0 (r3-draw 0 0 16 16) 0 0)
  ;; the depth: four pairs of clamp and clip, a depth before, in and behind the range, both ranges of clip space
  (dotimes (k 24)
    (r3-fresh)
    (let* ((clamp (logand k 1)) (clip (ldb (byte 1 1) k)) (half (ldb (byte 1 2) k)) (where (ash k -3))
           (inside (if (or (= where 1) (and (= where 0) (= half 1))) 1 0))
           (want (if (or (= inside 1) (= clip 0)) 256 0)))
      (declare (type u32 clamp clip half where inside want))
      (setf (r3 raster depth-clamp) clamp (r3 raster depth-clip) clip (r3 raster depth-negative-one) half)
      (r3-full (case where (0 -0.5) (1 0.5) (t 1.5)))
      (r3-want "depth (clamp + 2 clip + 4 half + 8 place)" k (r3-draw 0 0 16 16) want want)))
  ;; the polygon modes: a triangle with its corners in the middle of pixels (2 2) (12 2) (2 12)
  (dotimes (k 3)
    (r3-fresh)
    (setf (r3 raster polygon-mode-front) k (r3 raster polygon-mode-back) k)
    (r3-triangle -0.6875 -0.6875 0.5625 -0.6875 -0.6875 0.5625 0.5)
    (let ((got (r3-draw 2 2 13 13)))
      (declare (type u32 got))
      (host-write-string "  the small triangle, ")
      (host-write-string (cond ((= k (gfx-code polygon-mode fill)) "filled: ") ((= k (gfx-code polygon-mode line)) "lines: ") (t "points: ")))
      (host-write-udec got) (host-newline)
      (cond ((= k (gfx-code polygon-mode fill)) (r3-want "fill" k got 45 66))
            ((= k (gfx-code polygon-mode line)) (r3-want "line" k got 27 33))
            (t (r3-want "point" k got 3 3)))))
  ;; the viewport, right way up and upside down, and a scissor in it. The triangle goes past it on two sides
  (dotimes (k 4)
    (r3-fresh)
    (setf (r3 viewport 0 x) 4.0 (r3 viewport 0 y) (if (logbitp 0 k) 8.0 2.0) (r3 viewport 0 width) 8.0
          (r3 viewport 0 height) (if (logbitp 0 k) -6.0 6.0))
    (r3-full 0.5)
    (if (logbitp 1 k)
        (progn (setf (r3 scissor 0 x) 5 (r3 scissor 0 y) 1 (r3 scissor 0 width) 4 (r3 scissor 0 height) 4)
               (r3-want "viewport and scissor" k (r3-draw 5 2 9 5) 12 12))
        (r3-want "viewport" k (r3-draw 4 2 12 8) 48 48)))
  (r3-fresh) (r3-full 0.5) (setf (r3 scissor 0 width) 0) (r3-want "an empty scissor" 0 (r3-draw 0 0 16 16) 0 0)
  (r3-fresh) (setf (r3 scissor 0 x) -4 (r3 scissor 0 width) 7) (r3-want "a scissor from outside" 0 (r3-draw 0 0 3 16) 48 48)
  (host-write-string "  ") (host-write-udec *r3-cases*) (host-write-string " states, not so: ") (host-write-udec *b3-bad*) (host-newline)
  nil)
(define-b3-main "nvrm_raster3d_hw" (r3-cases))
