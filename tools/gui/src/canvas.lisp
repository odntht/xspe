;;;; canvas.lisp - the menu's picture in memory: flat shapes with an opacity, blended in integers.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The picture is the presenter's: 32 bits a dot, red in the lowest byte. A colour is given as #xRRGGBB (RGB turns it
;;;; at compile time). Every shape stays in the clip. The edges of a disc, a ring, a round corner and a triangle are
;;;; covered in part; what is covered is worked out in doubles and the dot is blended in integers, 8 bits a channel, as
;;;; the C menu does it (tools/gui/metro.c, xmb.c), so that one picture can be compared with the other.
(in-package :gui.xmb)

(declaim (type u32 *cv-at* *cv-w* *cv-h*) (type s32 *clip-x0* *clip-y0* *clip-x1* *clip-y1*))
(defparameter *cv-at* 0)                ; its first dot in guest memory
(defparameter *cv-w* 0)
(defparameter *cv-h* 0)
(defparameter *clip-x0* 0)              ; the clip: these columns and rows, the ends not in it
(defparameter *clip-y0* 0)
(defparameter *clip-x1* 0)
(defparameter *clip-y1* 0)

(defmacro rgb (c)
  "the colour #xRRGGBB as a dot"
  (logior #xFF000000 (ash (ldb (byte 8 0) c) 16) (logand c #xFF00) (ldb (byte 8 16) c)))

;;; the whole number at or below X, and at or above it: with no call of a C library, which a console's kit has not
(defmacro whole-below (x) `(let* ((v ,x) (k (truncate v))) (declare (type s64 k)) (if (< v (float k 1d0)) (- k 1) k)))
(defmacro whole-above (x) `(let* ((v ,x) (k (truncate v))) (declare (type s64 k)) (if (> v (float k 1d0)) (+ k 1) k)))

(defmacro dot-at (x y) `(+ *cv-at* (* 4 (+ (* ,y *cv-w*) ,x))))

(defun canvas-open (at w h)
  (declare (type u32 at w h))
  (setq *cv-at* at *cv-w* w *cv-h* h *clip-x0* 0 *clip-y0* 0 *clip-x1* w *clip-y1* h)
  nil)

(defun canvas-clip (x y w h)
  "the shapes after this stay in this box and in the picture"
  (declare (type s32 x y w h))
  (setq *clip-x0* (max 0 x) *clip-y0* (max 0 y) *clip-x1* (min *cv-w* (+ x w)) *clip-y1* (min *cv-h* (+ y h)))
  nil)

(defun canvas-noclip () (canvas-clip 0 0 *cv-w* *cv-h*))

(defun mix (under over a)
  "the dot OVER on the dot UNDER at the opacity A"
  (declare (type u32 under over) (type s32 a))
  (cond ((<= a 0) under)
        ((>= a 255) over)
        (t (let ((n (- 255 a)))
             (logior #xFF000000
                     (logand #xFF00FF (ash (+ (* (logand under #xFF00FF) n) (* (logand over #xFF00FF) a)) -8))
                     (logand #xFF00 (ash (+ (* (logand under #xFF00) n) (* (logand over #xFF00) a)) -8)))))))

(defun fill-box (x y w h col a)
  (declare (type s32 x y w h a) (type u32 col))
  (let ((x0 (max x *clip-x0*)) (y0 (max y *clip-y0*)) (x1 (min (+ x w) *clip-x1*)) (y1 (min (+ y h) *clip-y1*)))
    (declare (type s32 x0 y0 x1 y1))
    (when (and (> a 0) (< x0 x1) (< y0 y1))
      (loop for row from y0 below y1 do
        (let ((at (dot-at x0 row)))
          (declare (type u32 at))
          (cond ((< a 255)
                 (dotimes (i (- x1 x0))
                   (mem-write 32 (+ at (* 4 i)) (mix (mem-read 32 (+ at (* 4 i)) :le) col a) :le)))
                ;; the rows under the first one are its copies, where a row is worth a call
                ((and (> row y0) (>= (- x1 x0) 16)) (guest-move at (dot-at x0 y0) (* 4 (- x1 x0))))
                (t (dotimes (i (- x1 x0)) (mem-write 32 (+ at (* 4 i)) col :le))))))))
  nil)

(defun dot (x y col a)
  (declare (type s32 x y a) (type u32 col))
  (when (and (>= x *clip-x0*) (< x *clip-x1*) (>= y *clip-y0*) (< y *clip-y1*))
    (let ((at (dot-at x y)))
      (mem-write 32 at (mix (mem-read 32 at :le) col a) :le)))
  nil)

(defun frame-box (x y w h thick col a)
  "a box's border, THICK dots inside it"
  (declare (type s32 x y w h thick a) (type u32 col))
  (fill-box x y w thick col a)
  (fill-box x (- (+ y h) thick) w thick col a)
  (fill-box x (+ y thick) thick (- h (* 2 thick)) col a)
  (fill-box (- (+ x w) thick) (+ y thick) thick (- h (* 2 thick)) col a))

(defun draw-line (x0 y0 x1 y1 thick col a)
  "a line of squares THICK wide, one for each step of the longer side"
  (declare (type s32 x0 y0 x1 y1 thick a) (type u32 col))
  (let* ((dx (- x1 x0)) (dy (- y1 y0)) (n (max (abs dx) (abs dy))) (half (floor thick 2)))
    (declare (type s32 dx dy n half))
    (dotimes (i (+ n 1))
      (fill-box (- (if (= n 0) x0 (+ x0 (truncate (* dx i) n))) half)
            (- (if (= n 0) y0 (+ y0 (truncate (* dy i) n))) half)
            thick thick col a)))
  nil)

(defmacro covered (k a)
  "the opacity A of a dot of which K (a double, 1 for all of it) is covered"
  `(if (>= ,k 1d0) ,a (truncate (* (float ,a 1d0) ,k))))

(defmacro do-round ((x y d cx cy r) &body body)
  "BODY for each dot of the clip that a circle of radius R around (CX, CY) can touch, D from the centre"
  `(let ((x0 (max *clip-x0* (whole-below (- ,cx ,r 1d0)))) (x1 (min (- *clip-x1* 1) (whole-above (+ ,cx ,r 1d0))))
         (y0 (max *clip-y0* (whole-below (- ,cy ,r 1d0)))) (y1 (min (- *clip-y1* 1) (whole-above (+ ,cy ,r 1d0)))))
     (declare (type s32 x0 x1 y0 y1))
     (loop for ,y from y0 to y1 do
       (loop for ,x from x0 to x1 do
         (let* ((dx (- (+ (float ,x 1d0) 0.5d0) ,cx)) (dy (- (+ (float ,y 1d0) 0.5d0) ,cy))
                (,d (sqrt (+ (* dx dx) (* dy dy)))))
           (declare (type double-float dx dy ,d))
           ,@body)))))

(defun disc (cx cy r col a)
  (declare (type double-float cx cy r) (type u32 col) (type s32 a))
  (when (and (> a 0) (> r 0d0))
    (do-round (x y d cx cy r)
      (let ((k (- (+ r 0.5d0) d)))
        (declare (type double-float k))
        (when (> k 0d0) (dot x y col (covered k a))))))
  nil)

(defun ring (cx cy r thick col a open)
  "a circle's border, THICK inside the radius R; OPEN 1: with a gap at the top"
  (declare (type double-float cx cy r thick) (type u32 col open) (type s32 a))
  (when (and (> a 0) (> r 0d0))
    (do-round (x y d cx cy r)
      (let ((k (min (- (+ r 0.5d0) d) (+ (- d (- r thick)) 0.5d0))))
        (declare (type double-float k))
        (when (and (> k 0d0) (not (and (= open 1) (< dy 0d0) (< (abs dx) (* (- dy) 0.52d0)))))
          (dot x y col (covered k a))))))
  nil)

(defun round-box (x y w h radius col a)
  (declare (type s32 x y w h radius a) (type u32 col))
  (when (and (> a 0) (> w 0) (> h 0))
    (let* ((r (min (max radius 0) (floor h 2) (floor w 2))) (r1 (float r 1d0)))
      (declare (type s32 r) (type double-float r1))
      (fill-box (+ x r) y (- w (* 2 r)) h col a)
      (fill-box x (+ y r) r (- h (* 2 r)) col a)
      (fill-box (- (+ x w) r) (+ y r) r (- h (* 2 r)) col a)
      (dotimes (j r)
        (dotimes (i r)
          (let* ((dx (- r1 (float i 1d0) 0.5d0)) (dy (- r1 (float j 1d0) 0.5d0))
                 (k (- (+ r1 0.5d0) (sqrt (+ (* dx dx) (* dy dy))))))
            (declare (type double-float dx dy k))
            (when (> k 0d0)
              (let ((al (covered k a)) (right (- (+ x w) 1 i)) (low (- (+ y h) 1 j)))
                (declare (type s32 al right low))
                (dot (+ x i) (+ y j) col al)
                (dot right (+ y j) col al)
                (dot (+ x i) low col al)
                (dot right low col al))))))))
  nil)

(defun triangle (ax ay bx by cx cy col a)
  (declare (type double-float ax ay bx by cx cy) (type u32 col) (type s32 a))
  (when (> a 0)
    (loop for y from (max *clip-y0* (whole-below (min ay by cy)))
          to (min (- *clip-y1* 1) (whole-above (max ay by cy))) do
      (let ((yc (+ (float y 1d0) 0.5d0)) (lo 1d9) (hi -1d9))
        (declare (type double-float yc lo hi))
        (macrolet ((side (x0 y0 x1 y1)
                     `(when (or (and (<= ,y0 yc) (> ,y1 yc)) (and (<= ,y1 yc) (> ,y0 yc)))
                        (let ((x (+ ,x0 (/ (* (- yc ,y0) (- ,x1 ,x0)) (- ,y1 ,y0)))))
                          (declare (type double-float x))
                          (setq lo (min lo x) hi (max hi x))))))
          (side ax ay bx by) (side bx by cx cy) (side cx cy ax ay))
        (when (<= lo hi)
          (loop for x from (max *clip-x0* (whole-below lo)) below (min *clip-x1* (whole-above hi)) do
            (let ((k (min 1d0 (- (+ (float x 1d0) 1d0) lo) (- hi (float x 1d0)))))
              (declare (type double-float k))
              (when (> k 0d0) (dot x y col (truncate (* (float a 1d0) k))))))))))
  nil)
