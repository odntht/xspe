;;;; ground.lisp - what is behind the menu: a colour at each corner, and the wave over them.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; The first theme's colours, the gradient and the wave are ported from RetroArch v1.22.2 ([RETROARCH] in
;;;; docs/refs.md: menu/drivers/xmb.c and the simple ribbon's shaders in gfx/drivers/gl_shaders/), GPL-3.0-or-later,
;;;; by way of the C menu (tools/gui/xmb.c), with these copyright lines:
;;;;   Copyright (C) 2010-2014 - Hans-Kristian Arntzen
;;;;   Copyright (C) 2011-2018 - Daniel De Matteis
;;;;   Copyright (C) 2012-2015 - Michael Lelli
;;;;   Copyright (C) 2014-2018 - Jean-Andre Santoni
;;;;   Copyright (C) 2016-2019 - Brad Parker
;;;;   Copyright (C) 2018 - Alfredo Monclus
;;;;
;;;; The wave is a strip of 64 by 64 points, whose heights follow the time. Each of its 63 bands makes what is under it
;;;; 5% brighter. Between two columns of points a band lies between two straight lines, so each column of dots has a
;;;; span of rows in it. The spans' ends are counted in a table of the picture's size, and the sums down each column say
;;;; how many bands are over a dot: each dot is written once.
(in-package :gui.xmb)

(defconstant ground-auto 0)
(defconstant ground-wave 1)
(defconstant ground-waves 2)
(defconstant ground-gradient 3)
(defconstant ground-flat 4)
(declaim (type u32 *measured*))
(defparameter *measured* 1)             ; the ground that the start found for this machine, where the settings name none

(defconstant strip 64 "the wave's points, along it and across it")
(defconstant widest 4096 "the columns of the widest picture")

;;; a theme: red, green and blue at the lower left, the lower right, the upper left and the upper right
(defparameter *corners*
  (make-array 60 :element-type 'u8 :initial-contents
              '(1 2 67  1 73 183  1 93 194  3 162 254            ; Electric Blue
                4 4 20  22 18 64  30 24 82  72 52 142            ; Midnight
                2 28 12  12 92 52  14 100 60  62 168 110         ; Forest
                40 6 30  168 52 42  118 30 72  248 140 62        ; Sunset
                14 14 16  60 62 66  56 58 62  120 124 130)))     ; Graphite

(defmacro define-bands ()
  "how much brighter N bands make a dot, in 1/256"
  `(defparameter *bands* (make-array 64 :element-type 'u16 :initial-contents
                                     ',(loop for i below 64 collect (floor (+ (* 256 (expt 1.05d0 i)) 0.5d0))))))
(declaim (type (simple-array u8 (60)) *corners*) (type (simple-array u16 (64)) *bands*)
         (type (simple-array single-float (4096)) *points-y*) (type (simple-array single-float (4096)) *part* *last-y*)
         (type (simple-array u8 (4096)) *cell*) (type (simple-array s16 (4096)) *over*)
         (type u32 *ends-at*) (type s32 *wave-top* *wave-foot*))
(define-bands)
(defparameter *points-y* (make-array 4096 :element-type 'single-float :initial-element 0f0)) ; a point's row
(defparameter *cell* (make-array 4096 :element-type 'u8 :initial-element 0))    ; a column's cell of the strip,
(defparameter *part* (make-array 4096 :element-type 'single-float :initial-element 0f0)) ; and its place in it
(defparameter *last-y* (make-array 4096 :element-type 'single-float :initial-element 0f0)) ; the last band's end there
(defparameter *over* (make-array 4096 :element-type 's16 :initial-element 0))   ; the bands over a column's dot
(defparameter *ends-at* 0)              ; the spans' ends (s16), two rows more than the picture, all 0 between pictures
(defparameter *wave-top* 0)             ; the rows that the wave covers
(defparameter *wave-foot* -1)

(defun ground-room (at)
  "the spans' ends are counted at AT: 2 bytes for each dot of the picture and of two rows more"
  (declare (type u32 at))
  (setq *ends-at* at)
  (dotimes (i (* *cv-w* (+ *cv-h* 2))) (mem-write 16 (+ at (* 2 i)) 0 :le))
  nil)

(defun sine (x)
  "sin(X) to the last bits of a double, for |X| below 10^6"
  (declare (type double-float x))
  (let* ((turns (float (whole-below (+ (/ x 6.283185307179586d0) 0.5d0)) 1d0))
         (r (- (- x (* turns 6.283185307179586d0)) (* turns 2.4492935982947064d-16))) (q (* r r)))
    (declare (type double-float turns r q))
    (macrolet ((series ()
                 (let ((form 0d0) (f 1))
                   (loop for k from 13 downto 0 do
                     (setq f (loop with p = 1 for i from 1 to (+ (* 2 k) 1) do (setq p (* p i)) finally (return p))
                           form `(+ ,(/ (if (evenp k) 1d0 -1d0) (float f 1d0)) (* q ,form))))
                   form)))
      (* r (series)))))

(defmacro cosine (x) `(sine (+ ,x 1.5707963267948966d0)))

(defun noise-at (n)
  (declare (type double-float n))
  (let ((v (* (sine n) 43758.5453d0)))
    (declare (type double-float v))
    (- v (float (whole-below v) 1d0))))

(defun wave-points (time)
  "the row of each point of the strip at TIME, in 100ths of its turn"
  (declare (type double-float time))
  (let ((height (float *cv-h* 1d0)))
    (declare (type double-float height))
    (dotimes (r strip)
      (let* ((z (- (* (/ (float r 1d0) 63d0) 2d0) 1d0)) (nz (* z 3d0)) (pz (float (whole-below nz) 1d0)) (fz1 (- nz pz))
             (fz (* fz1 fz1 (- 3d0 (* 2d0 fz1)))) (row (* 113d0 pz)) (phase (+ (/ z 3d0) time))
             (last 1d30) (h00 0d0) (h10 0d0) (h01 0d0) (h11 0d0))
        (declare (type double-float z nz pz fz1 fz row phase last h00 h10 h01 h11))
        (dotimes (k strip)
          (let* ((x (- (* (/ (float k 1d0) 63d0) 2d0) 1d0)) (nx (+ x (* time 0.5d0))) (px (float (whole-below nx) 1d0))
                 (fx1 (- nx px)) (fx (* fx1 fx1 (- 3d0 (* 2d0 fx1)))))
            (declare (type double-float x nx px fx1 fx))
            (when (/= px last)
              (setq h00 (noise-at (+ px row)) h10 (noise-at (+ px row 1d0))
                    h01 (noise-at (+ px row 113d0)) h11 (noise-at (+ px row 114d0)) last px))
            (let* ((a0 (+ h00 (* (- h10 h00) fx))) (a1 (+ h01 (* (- h11 h01) fx))) (noise (+ a0 (* (- a1 a0) fz)))
                   (y (- (* (- (cosine (* (+ x phase) 2d0))) 0.1d0) (* noise 0.25d0))))
              (declare (type double-float a0 a1 noise y))
              (setf (aref *points-y* (+ (* r strip) k)) (float (* (- 1d0 y) 0.5d0 height) 1f0))))))))
  nil)

(defmacro end-cell (row col) `(+ *ends-at* (* 2 (+ (* ,row w) ,col))))

(defun wave-spans (time)
  "the bands at TIME counted in the table, and the rows that they cover"
  (declare (type double-float time))
  (let ((w *cv-w*) (h *cv-h*) (top *cv-h*) (foot -1))
    (declare (type s32 w h top foot))
    (wave-points time)
    (dotimes (x w)
      (let* ((at (* (/ (+ (float x 1d0) 0.5d0) (float w 1d0)) 63d0)) (c (min (truncate at) 62))
             (k (float (- at (float c 1d0)) 1f0)))
        (declare (type double-float at) (type s32 c) (type single-float k))
        (setf (aref *cell* x) c (aref *part* x) k
              (aref *last-y* x) (+ (aref *points-y* c) (* (- (aref *points-y* (+ c 1)) (aref *points-y* c)) k)))))
    (loop for r from 1 below strip do
      (dotimes (x w)
        (let* ((p (+ (* r strip) (aref *cell* x))) (y0 (aref *points-y* p))
               (y (+ y0 (* (- (aref *points-y* (+ p 1)) y0) (aref *part* x)))) (last (aref *last-y* x))
               (from (max 0 (whole-above (- (min y last) 0.5f0))))
               (to (min (- h 1) (whole-below (- (max y last) 0.5f0)))))
          (declare (type u32 p) (type single-float y0 y last) (type s32 from to))
          (setf (aref *last-y* x) y)
          (when (<= from to)
            (setq top (min top from) foot (max foot to))
            (let ((a (end-cell from x)) (b (end-cell (+ to 1) x)))
              (mem-write 16 a (wrap 16 (+ (mem-read 16 a :le) 1)) :le)
              (mem-write 16 b (wrap 16 (- (mem-read 16 b :le) 1)) :le))))))
    (setq *wave-top* top *wave-foot* foot))
  nil)

(defun ground (theme wave light)
  "the picture's ground: the colours of THEME from corner to corner, with the wave's bands when WAVE is 1 (WAVE-SPANS
   counted them), at the share LIGHT of their brightness"
  (declare (type u32 theme wave) (type double-float light))
  (let ((w *cv-w*) (h *cv-h*) (q (* theme 12)))
    (declare (type s32 w h) (type u32 q))
    (when (= wave 1) (dotimes (x w) (setf (aref *over* x) 0)))
    (dotimes (y h)
      (let* ((v (- 1d0 (/ (+ (float y 1d0) 0.5d0) (float h 1d0)))) (du (/ 1d0 (float w 1d0)))
             (split (max 0 (min w (whole-above (- (* (- 1d0 v) (float w 1d0)) 0.5d0)))))
             (banded (and (= wave 1) (>= y *wave-top*) (<= y (+ *wave-foot* 1)))))
        (declare (type double-float v du) (type s32 split))
        (macrolet ((corner (c ch) `(float (aref *corners* (+ q (* 3 ,c) ,ch)) 1d0))
                   (start (part ch)
                     (if (= part 0)
                         `(+ (corner 0 ,ch) (* u (- (corner 1 ,ch) (corner 0 ,ch)))
                             (* v (- (corner 2 ,ch) (corner 0 ,ch))))
                         `(+ (corner 3 ,ch) (* (- 1d0 u) (- (corner 2 ,ch) (corner 3 ,ch)))
                             (* (- 1d0 v) (- (corner 1 ,ch) (corner 3 ,ch))))))
                   (slope (part ch)
                     (if (= part 0) `(- (corner 1 ,ch) (corner 0 ,ch)) `(- (corner 3 ,ch) (corner 2 ,ch))))
                   (fixed (form) `(truncate (* (* ,form light) 65536d0)))
                   (half (part from to)
                     `(when (< ,from ,to)
                        (let* ((u (/ (+ (float ,from 1d0) 0.5d0) (float w 1d0)))
                               (r (fixed (start ,part 0))) (g (fixed (start ,part 1))) (b (fixed (start ,part 2)))
                               (sr (truncate (* (* (slope ,part 0) light) du 65536d0)))
                               (sg (truncate (* (* (slope ,part 1) light) du 65536d0)))
                               (sb (truncate (* (* (slope ,part 2) light) du 65536d0))))
                          (declare (type double-float u) (type s32 r g b sr sg sb))
                          (if banded
                              (loop for x from ,from below ,to do
                                (let* ((e (end-cell y x))
                                       (n (sext 16 (wrap 16 (+ (aref *over* x) (mem-read 16 e :le)))))
                                       (f (aref *bands* (max 0 (min 63 n)))))
                                  (declare (type u32 e) (type s32 n f))
                                  (setf (aref *over* x) n)
                                  (mem-write 16 e 0 :le)
                                  (mem-write 32 (dot-at x y)
                                             (logior #xFF000000 (min 255 (ash (* (ash r -8) f) -16))
                                                     (ash (min 255 (ash (* (ash g -8) f) -16)) 8)
                                                     (ash (min 255 (ash (* (ash b -8) f) -16)) 16)) :le)
                                  (setq r (+ r sr) g (+ g sg) b (+ b sb))))
                              (loop for x from ,from below ,to do
                                (mem-write 32 (dot-at x y)
                                           (logior #xFF000000 (ash r -16) (ash (ash g -16) 8) (ash (ash b -16) 16)) :le)
                                (setq r (+ r sr) g (+ g sg) b (+ b sb))))))))
          (half 0 0 split)
          (half 1 split w))))
    ;; a band that ends with the picture has its end in the row past it
    (when (= wave 1) (dotimes (x w) (mem-write 16 (end-cell h x) 0 :le))))
  nil)

(defun flat-colour (theme)
  "one colour for the whole ground: the mean of the theme's corners"
  (declare (type u32 theme))
  (macrolet ((mean (ch)
               `(floor (+ ,@(loop for c below 4 collect `(aref *corners* (+ (* theme 12) ,(+ (* 3 c) ch))))) 4)))
    (logior #xFF000000 (mean 0) (ash (mean 1) 8) (ash (mean 2) 16))))

;;; ---- the plain ground: rows of blue, and two waves of two arcs each ----------------------

(defun arcs (phase)
  "two arcs, one up and one down, in 512 steps: 0 to 64"
  (declare (type u32 phase))
  (let* ((x (logand phase 255)) (h (ash (* x (- 256 x)) -9)))
    (declare (type u32 x h))
    (if (logbitp 8 phase) (- 32 h) (+ 32 h))))

(defun dim (col light)
  "the dot COL at the share LIGHT of its brightness"
  (declare (type u32 col) (type double-float light))
  (macrolet ((channel (at) `(ash (truncate (* (float (logand 255 (ash col ,(- at))) 1d0) light)) ,at)))
    (if (>= light 1d0) col (logior #xFF000000 (channel 0) (channel 8) (channel 16)))))

(defun waves (seconds light)
  "the ground for a machine that is slow, at the share LIGHT of its brightness: each dot is written once, or twice under
   a wave"
  (declare (type double-float seconds light))
  (let ((tick (logand 511 (truncate (* 60d0 seconds)))) (w *cv-w*) (h *cv-h*) (row 0) (dx 0))
    (declare (type u32 tick dx) (type (unsigned-byte 13) w h) (type (unsigned-byte 8) row))
    (part part-ground
      ;; 45 steps of blue from the top to the foot, each a box as wide as the picture
      (let ((y 0))
        (declare (type (unsigned-byte 13) y))
        (loop while (< y h) do
          (setq row (floor (* y 45) h))
          (let ((next (min h (ceiling (* (+ row 1) h) 45))))
            (declare (type (unsigned-byte 13) next))
            (fill-box 0 y w (- next y) (dim (logior #xFF000009 (ash (+ #x16 row) 8) (ash (+ #x33 (* 2 row)) 16)) light)
                      255)
            (setq y next)))))
    (part part-waves (dotimes (x w)
        (setq dx (floor (* x 320) w))
        (macrolet ((stripe (top thick col)
                     ;; the names are the macro's own: TOP is a form that may have a Y in it
                     (let ((at (gensym)) (row (gensym)))
                       `(let* ((,at ,top) (,row (floor (* ,at h) 360)))
                          (declare (type (unsigned-byte 16) ,at ,row))
                          (fill-box x ,row 1 (max 1 (- (floor (* (+ ,at ,thick) h) 360) ,row)) (dim (rgb ,col) light)
                                    255)))))
          (let ((y (+ 141 (arcs (+ tick dx dx)) (arcs (+ dx tick 97)))) (z (+ 158 (arcs (+ dx dx (- 512 tick))))))
            (declare (type u32 y z))
            (stripe y 20 #x1C5088)
            (stripe y 2 #x3B92C7)
            (stripe z 7 #x2768AA)
            (stripe z 2 #x72BFE6))))))
  nil)
