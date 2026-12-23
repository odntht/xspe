;;;; pixel.lisp - the instructions of a PS1 pixel (src/isa/psxgpu/pixel.lisp) against the reference rasterizer, on random states.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Four judges (tests/grv/judge.lisp), each state a drawing command and a GPUSTAT, texture window and CLUT that
;;;; came through GP0-WRITE, all random, over a VRAM of random halfwords (a fifth of them 0000h):
;;;;
;;;;   psx-pixel      pixels with a place, a colour and texture coordinates each of their own, against PLOT; and each
;;;;                  of the 21 instructions left out in turn, which must be missed
;;;;   psx-polygon    a triangle or a quad of a corner of VRAM, against RASTER-TRIANGLE
;;;;   psx-rectangle  a rectangle, against RASTER-RECT
;;;;   psx-line       a line, against RASTER-LINE
;;;;
;;;; For the last three the reference draws the command into *TODAY*, and the program runs at each pixel that the
;;;; primitive covers over *MADE*, the same VRAM without it. Coverage and the primitive's steps are not described as
;;;; instructions yet: they are worked out here, the coverage with core's RASTER-SPANS-COVERS (which psxgpu_spans
;;;; holds against the reference); a line's pixel is the step its longer axis gives. The page and the CLUT lie outside the corner drawn into: a
;;;; primitive that draws over its own texels reads them in the reference's order, which no pixel alone has.
;;;;
;;;; The instructions and the reference share three things, in which the judges would see no fault: the dither matrix
;;;; (DITHER-OFFSET), the four blends (*PSX-SEMI-MODES*) and the narrowing to 5 bits (SAT5). SHARED-RULES runs those
;;;; instructions against the values and formulas of [PSXSPX] "GPU Rendering Attributes", written out here again.

(in-package :isa.psxgpu)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (import '(isel::define-judge isel::judge-random isel::judge-below isel::judge-in isel::judge-left-out-p
            isel::judge-drawn)))

(declaim (type gpu *today*) (type pixel *made*) (type u32 *command* *clut*)
         (type (simple-array u32 (17)) *steps-a* *steps-b*) (type u8 *triangles*))
(defvar *today* (make-gpu))
(defvar *made* (make-pixel))
(defparameter *command* 0 "the drawing command's first word")
(defparameter *clut* 0 "its CLUT attribute")
(defvar *steps-a* (make-array 17 :element-type 'u32 :initial-element 0) "a triangle's X0 Y0 AT DX DY")
(defvar *steps-b* (make-array 17 :element-type 'u32 :initial-element 0) "a quad's second one's")
(defparameter *triangles* 0)
(define-decoder px-number px)

;;; ---- the state ------------------------------------------------------------------------------------

(defun both (w)
  "the word W to the GP0 port of both GPUs"
  (declare (type u32 w))
  (gp0-write *today* w) (gp0-write *made* w)
  nil)

(defun fill-vram ()
  (gpu-reset *today*) (gpu-reset *made*)
  (dotimes (i +gpu-vram-words+)
    (let ((h (if (= (judge-below 5) 0) 0 (judge-below 65536))))
      (setf (aref (gpu-vram *today*) i) h (aref (gpu-vram *made*) i) h)))
  nil)

(defun environment (low)
  "random environment commands; LOW 16: the page in the lower half of VRAM. The drawing area all of VRAM"
  (declare (type u32 low))
  (both (logior #xE1000000 (judge-below 2048) low))
  (both (logior #xE2000000 (if (= (judge-below 2) 0) 0 (judge-below 1048576))))
  (both (logior #xE6000000 (judge-below 4)))
  (both #xE3000000) (both (logior #xE4000000 1023 (ash 511 10))) (both #xE5000000)
  (setq *clut* (logior (judge-below 64) (ash (if (= low 0) (judge-below 512) (+ 256 (judge-below 256))) 6)))
  nil)

(defun corner ()
  "a random drawing area in the corner of 64 x 64; the reference's corner as it was before its last primitive"
  (dotimes (y 64)
    (dotimes (x 64) (vram-set *today* x y (vram-ref *made* x y))))
  (let ((x1 (judge-below 16)) (y1 (judge-below 16)))
    (both (logior #xE3000000 x1 (ash y1 10)))
    (both (logior #xE4000000 (+ 40 (judge-below 24)) (ash (+ 40 (judge-below 24)) 10))))
  nil)

(defun say-state ()
  (host-write-string "  command ") (host-write-hex *command* 8)
  (host-write-string ", GPUSTAT ") (host-write-hex (gpu-stat *made*) 8)
  (host-write-string ", window ") (host-write-hex (gpu-window *made*) 5)
  (host-write-string ", CLUT ") (host-write-hex *clut* 4) (host-newline)
  nil)

(defun ready ()
  "the program of *COMMAND*, its CLUT read"
  (px-bind-clut *made* *clut*)
  (px-assemble *made* *command*)
  nil)

;;; ---- a pixel by its program -----------------------------------------------------------------------

(defun run-at (x y)
  "the program at the pixel (X, Y), without the instruction that the judge leaves out"
  (declare (type u32 x y))
  (let ((p *made*))
    (setf (pixel-x p) x (pixel-y p) y (pixel-keep p) 1)
    (dotimes (k (pixel-steps p))
      (let ((w (aref (pixel-program p) k)))
        (unless (judge-left-out-p (wrap 32 (px-number w))) (px-step p w)))))
  nil)

(defmacro halfword-of (gpu x y &body draws)
  "the halfword at (X, Y) of GPU's VRAM after DRAWS; the old one is put back"
  `(let ((old (vram-ref ,gpu ,x ,y)) (new 0))
     (declare (type u32 old new))
     ,@draws
     (setq new (vram-ref ,gpu ,x ,y))
     (vram-set ,gpu ,x ,y old)
     new))

;;; ---- pixels alone ---------------------------------------------------------------------------------

(defun pixel-colour (x)
  "the colour of the pixel X of the line: its own in a Gouraud primitive, else the command's"
  (declare (type u32 x))
  (if (and (/= (bit-field *command* 29 3) 3) (logbitp 28 *command*)) (judge-in 2 x) (logand *command* #xFFFFFF)))

(defun plot-state ()
  "a random command, said in the abstract state as GPU-PRIMITIVE's callers do"
  (setq *command* (logior (ash (+ 1 (judge-below 3)) 29) (judge-below #x20000000)))
  (let* ((c *command*) (class (bit-field c 29 3)) (tme (if (= class 2) 0 (bit-at c 26))) (tge (bit-at c 24))
         (iip (if (= class 3) 0 (bit-at c 28))))
    (declare (type u32 c class))
    (gpu-set-clut *today* *clut*)
    (gpu-primitive *today* (gfx-code topology triangle-list) 3 tme tge iip (bit-at c 25)
                   (if (and (/= class 3) (or (= iip 1) (and (= tme 1) (= tge 0)))) 1 0))
    (rctx-init *today*))
  nil)

(define-judge psx-pixel :size (64 8) :states 160 :lines 8
  :state ((environment 0) (plot-state) (ready))
  :line ((y) (dotimes (x 64)
               (setf (judge-in 0 x) (judge-below 1024) (judge-in 1 x) (judge-below 512) (judge-in 2 x) (judge-below 16777216)
                     (judge-in 3 x) (wrap 32 (- (judge-below 700) 200)) (judge-in 4 x) (wrap 32 (- (judge-below 700) 200)))))
  :say ((say-state))
  :today ((x y) (let ((n (gpu-pixels *today*)))
                  (declare (type u64 n))
                  (halfword-of *today* (judge-in 0 x) (judge-in 1 x)
                    (plot *today* (sext 32 (judge-in 0 x)) (sext 32 (judge-in 1 x)) (pixel-colour x)
                          (judge-in 3 x) (judge-in 4 x) (rc-dither *rc*))
                    (unless (= (gpu-pixels *today*) n) (judge-drawn)))))
  :made ((x y) (let ((p *made*) (c (pixel-colour x)))
                 (declare (type u32 c))
                 (setf (pixel-x0 p) (judge-in 0 x) (pixel-y0 p) (judge-in 1 x))
                 (dotimes (k 3) (setf (aref (pixel-at p) k) (logand (ash c (* -8 k)) 255)))
                 (setf (aref (pixel-at p) 3) (judge-in 3 x) (aref (pixel-at p) 4) (judge-in 4 x))
                 (dotimes (k 5) (setf (aref (pixel-dx p) k) 0 (aref (pixel-dy p) k) 0))
                 (halfword-of p (judge-in 0 x) (judge-in 1 x) (run-at (judge-in 0 x) (judge-in 1 x)))))
  :without (length (isa-insn-list 'px)))

;;; ---- primitives -----------------------------------------------------------------------------------

(defun as-drawn (x y)
  "the pixel (X, Y) after the reference drew the primitive; *MADE* has it as it was"
  (declare (type u32 x y))
  (let ((h (vram-ref *today* x y)))
    (unless (= h (vram-ref *made* x y)) (judge-drawn))
    h))

(defun in-area-p (x y)
  (declare (type u32 x y))
  (and (>= x (gpu-ax1 *made*)) (<= x (gpu-ax2 *made*)) (>= y (gpu-ay1 *made*)) (<= y (gpu-ay2 *made*))))

(defun random-xy ()
  "a vertex near the corner, as a parameter word"
  (let ((x (- (judge-below 84) 10)) (y (- (judge-below 84) 10)))
    (declare (type s32 x y))
    (logior (wrap 11 x) (ash (wrap 11 y) 16))))

(defun attribute (i k)
  "attribute K of the reference's vertex I"
  (declare (type u8 i k))
  (case k (3 (aref *vx-u* i)) (4 (aref *vx-v* i)) (t (sext 32 (logand (ash (aref *vx-c* i) (* -8 k)) 255)))))

(defun slope (a b c area k down)
  "the step of attribute K over the plane of the triangle A B C of doubled area AREA, to the right or DOWN: 20.12, cut
   toward 0. Written out here, not the reference's GRADIENT, so that a fault in that one is seen"
  (declare (type u8 a b c k down) (type s64 area))
  (let ((p (- (attribute b k) (attribute a k))) (q (- (attribute c k) (attribute a k)))
        (bx (- (aref *vx-x* b) (aref *vx-x* a))) (by (- (aref *vx-y* b) (aref *vx-y* a)))
        (cx (- (aref *vx-x* c) (aref *vx-x* a))) (cy (- (aref *vx-y* c) (aref *vx-y* a))))
    (declare (type s64 p q bx by cx cy))
    (if (= area 0) 0 (wrap 32 (truncate (* 4096 (if (= down 1) (- (* q bx) (* p cx)) (- (* p cy) (* q by)))) area)))))

(defun triangle-steps (s a b c)
  "S := the first vertex and the steps of the triangle of the reference's vertices A B C, as RASTER-TRIANGLE has them"
  (declare (type (simple-array u32 (17)) s) (type u8 a b c))
  (let ((area (- (* (- (aref *vx-x* b) (aref *vx-x* a)) (- (aref *vx-y* c) (aref *vx-y* a)))
                 (* (- (aref *vx-x* c) (aref *vx-x* a)) (- (aref *vx-y* b) (aref *vx-y* a))))))
    (declare (type s64 area))
    (setf (aref s 0) (wrap 32 (aref *vx-x* a)) (aref s 1) (wrap 32 (aref *vx-y* a)))
    (dotimes (k 5)
      (setf (aref s (+ 2 k)) (wrap 32 (attribute a k))
            (aref s (+ 7 k)) (slope a b c area k 0) (aref s (+ 12 k)) (slope a b c area k 1))))
  nil)

(defun take-steps (s)
  (declare (type (simple-array u32 (17)) s))
  (let ((p *made*))
    (setf (pixel-x0 p) (aref s 0) (pixel-y0 p) (aref s 1))
    (dotimes (k 5)
      (setf (aref (pixel-at p) k) (aref s (+ 2 k)) (aref (pixel-dx p) k) (aref s (+ 7 k)) (aref (pixel-dy p) k) (aref s (+ 12 k)))))
  nil)

(defun covers (a b c x y)
  (declare (type u8 a b c) (type u32 x y))
  (= (raster-spans-covers (aref *vx-x* a) (aref *vx-y* a) (aref *vx-x* b) (aref *vx-y* b) (aref *vx-x* c) (aref *vx-y* c)
                          (sext 32 x) (sext 32 y))
     1))

(defun polygon-state ()
  "a random polygon, drawn by the reference; its page's attribute is the environment's page"
  (setq *command* (logior #x20000000 (judge-below #x20000000)))
  (let* ((c *command*) (iip (bit-at c 28)) (tme (bit-at c 26)) (n (if (logbitp 27 c) 4 3)))
    (declare (type u32 c) (type u8 n))
    (gp0-write *today* c)
    (dotimes (i n)
      (when (and (= iip 1) (> i 0)) (gp0-write *today* (judge-below 16777216)))
      (gp0-write *today* (random-xy))
      (when (= tme 1)
        (gp0-write *today* (logior (judge-below 65536)
                                   (ash (case i (0 *clut*) (1 (logand (gpu-stat *made*) #x1FF)) (t 0)) 16)))))
    (setq *triangles* (- n 2)))
  (triangle-steps *steps-a* 0 1 2)
  (when (= *triangles* 2) (triangle-steps *steps-b* 1 2 3))
  nil)

(define-judge psx-polygon :size (64 64) :states 60 :lines 64
  :state ((environment 16) (corner) (polygon-state) (ready))
  :say ((say-state))
  :today ((x y) (as-drawn x y))
  :made ((x y) (halfword-of *made* x y
                 (when (in-area-p x y)
                   (when (covers 0 1 2 x y) (take-steps *steps-a*) (run-at x y))
                   (when (and (= *triangles* 2) (covers 1 2 3 x y)) (take-steps *steps-b*) (run-at x y))))))

(defun rectangle-state ()
  (setq *command* (logior #x60000000 (judge-below #x20000000)))
  (gp0-write *today* *command*)
  (gp0-write *today* (random-xy))
  (when (logbitp 26 *command*) (gp0-write *today* (logior (judge-below 65536) (ash *clut* 16))))
  (when (= (bit-field *command* 27 2) 0) (gp0-write *today* (logior (judge-below 60) (ash (judge-below 60) 16))))
  (let ((p *made*))
    (setf (pixel-x0 p) (wrap 32 (aref *vx-x* 0)) (pixel-y0 p) (wrap 32 (aref *vx-y* 0))
          (aref (pixel-at p) 3) (wrap 32 (aref *vx-u* 0)) (aref (pixel-at p) 4) (wrap 32 (aref *vx-v* 0))))
  nil)

(define-judge psx-rectangle :size (64 64) :states 100 :lines 64
  :state ((environment 16) (corner) (rectangle-state) (ready))
  :say ((say-state))
  :today ((x y) (as-drawn x y))
  :made ((x y) (halfword-of *made* x y
                 (when (and (in-area-p x y) (>= (sext 32 x) (aref *vx-x* 0)) (< (sext 32 x) (aref *vx-x* 1))
                            (>= (sext 32 y) (aref *vx-y* 0)) (< (sext 32 y) (aref *vx-y* 1)))
                   (run-at x y)))))

(defun line-length ()
  (max (abs (- (aref *vx-x* 1) (aref *vx-x* 0))) (abs (- (aref *vx-y* 1) (aref *vx-y* 0)))))

(defun line-state ()
  (setq *command* (logior #x40000000 (logand (judge-below #x20000000) #xF7FFFFFF)))   ; bit 27: a polyline
  (gp0-write *today* *command*)
  (gp0-write *today* (random-xy))
  (when (logbitp 28 *command*) (gp0-write *today* (judge-below 16777216)))
  (gp0-write *today* (random-xy))
  (let ((n (line-length)))
    (declare (type s32 n))
    (dotimes (k 3)
      (let ((a (attribute 0 k)) (b (attribute 1 k)))
        (declare (type s32 a b))
        (setf (aref (pixel-at *made*) k) (wrap 32 a)
              (aref (pixel-dx *made*) k) (if (= n 0) 0 (wrap 32 (truncate (* 65536 (- b a)) n)))))))
  nil)

(defun line-place (from to n i)
  "the coordinate of step I of N on a line's axis FROM TO"
  (declare (type s32 from to n i))
  (ash (+ (* from 65536) 32768 (* i (if (= n 0) 0 (truncate (* 65536 (- to from)) n)))) -16))

(define-judge psx-line :size (64 64) :states 150 :lines 64
  :state ((environment 16) (corner) (line-state) (ready))
  :say ((say-state))
  :today ((x y) (as-drawn x y))
  :made ((x y) (let* ((x0 (aref *vx-x* 0)) (y0 (aref *vx-y* 0)) (x1 (aref *vx-x* 1)) (y1 (aref *vx-y* 1)) (n (line-length))
                      (i (if (= (abs (- x1 x0)) n) (abs (- (sext 32 x) x0)) (abs (- (sext 32 y) y0)))))
                 (declare (type s32 x0 y0 x1 y1 n i))
                 (halfword-of *made* x y
                   (when (and (in-area-p x y) (<= i n) (= (line-place x0 x1 n i) (sext 32 x)) (= (line-place y0 y1 n i) (sext 32 y)))
                     (setf (pixel-along *made*) (wrap 32 i))
                     (run-at x y))))))

;;; ---- what the two texts share ----------------------------------------------------------------------

(declaim (type (simple-array (signed-byte 32) (16)) *manual-dither*))
(defvar *manual-dither* (make-array 16 :element-type '(signed-byte 32)
                                       :initial-contents '(-4 0 -3 1  2 -2 3 -1  -3 1 -4 0  3 -1 2 -2)))

(defmacro stepped (stage register) "the instruction of STAGE for REGISTER on *MADE*"
  `(px-step *made* (logior ,(ash (px-stage stage) 32) ,register)))

(defun shared-rules ()
  "the dither matrix, the narrowing and the blends as instructions against the manual -> how many values differ"
  (let ((bad 0) (p *made*))
    (declare (type u32 bad))
    (dotimes (y 4)
      (dotimes (x 4)
        (setf (pixel-x p) (+ x 8) (pixel-y p) (+ y 4) (pixel-r p) 100)
        (stepped dither #x200)
        (unless (= (sext 32 (pixel-r p)) (+ 100 (aref *manual-dither* (+ x (* 4 y))))) (setq bad (+ bad 1)))))
    (dotimes (k 512)                      ; -8 to 503, more than the texture function and the matrix give
      (let ((v (- k 8)))
        (declare (type s32 v))
        (setf (pixel-r p) (wrap 32 v))
        (stepped narrow 0)
        (unless (= (pixel-r5 p) (if (< v 0) 0 (if (> v 255) 31 (floor v 8)))) (setq bad (+ bad 1)))))
    (setf (pixel-x p) 0 (pixel-y p) 0 (pixel-semi p) 1)
    (dotimes (mode 4)
      (dotimes (b 32)
        (dotimes (f 32)
          (halfword-of p 0 0
            (vram-set p 0 0 (* b 1057))   ; B in all three channels
            (setf (pixel-r5 p) f (pixel-g5 p) f (pixel-b5 p) f)
            (stepped blend (ash mode 5)))
          (let ((want (case mode (0 (floor (+ b f) 2)) (1 (min 31 (+ b f))) (2 (if (< b f) 0 (- b f))) (t (min 31 (+ b (floor f 4)))))))
            (declare (type u32 want))
            (unless (and (= (pixel-r5 p) want) (= (pixel-g5 p) want) (= (pixel-b5 p) want)) (setq bad (+ bad 1)))))))
    (host-write-string "the shared rules against the manual: 16 dither values, 512 narrowed, 4096 blended; differ: ")
    (host-write-udec bad) (host-newline)
    bad))

(define-entry main "main" ()
  (fill-vram)
  (if (= (+ (shared-rules) (psx-pixel) (psx-polygon) (psx-rectangle) (psx-line)) 0) 0 1))
