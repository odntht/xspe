;;;; draw.lisp - the processor draws a PS1 primitive by its rules (prim.lisp, pixel.lisp), and counts the time that the GPU takes.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A drawing command (gp0.lisp) says its primitive in the abstract state and calls GPU-DRAW. DO-PX-PIXELS goes through the
;;;; pixels in the GPU's order, row after row, or step after step for a line. Here each runs the pixel's program before
;;;; the next one does, so a primitive that draws over its own texels reads the new ones. A machine that has the program as
;;;; loops over lines of pixels (line.lisp) defines PX-DRAW-PART again.

(in-package :isa.psxgpu)

(defun px-row-time (p command)
  "the drawing time of the row that PX-ROW gave, in units of [BEETLEPSX]"
  (declare (type prim p) (type u32 command))
  (let* ((from (sext 32 (pixel-first p))) (past (sext 32 (pixel-past p))) (w (- past from))
         (twice (or (logbitp 25 command) (logbitp 12 (gpu-stat p)))))       ; the pixel is read as well: a blend, the mask test
    (declare (type s32 from past w))
    (cond ((<= w 0) 0)
          ;; a rectangle's: half of it again, to even columns
          ((= (bit-field command 29 3) 3) (if twice (+ w (ash (- (logand (+ past 1) -2) (logand from -2)) -1)) w))
          ((or (logbitp 28 command) (logbitp 26 command)) (* 2 w))
          (twice (+ w (ash (+ w 1) -1)))
          (t w))))

(defmacro do-px-pixels ((p command from to x y) &body body)
  "BODY at each pixel X, Y of the part that PX-SETUP made, in its rows FROM to before TO, in the GPU's order; its drawing time is
   charged. A line is walked by its steps: each names one pixel, which COVER-LINE then finds to be its own"
  (let ((line (gensym "LINE")) (steps (gensym "STEPS")) (r (gensym "R")) (past (gensym "PAST")))
    `(let* ((,line (= (bit-field ,command 29 3) 2)) (,steps (pixel-steps-of ,p)))
       (declare (type u32 ,steps) (type boolean ,line))
       (when ,line (gpu-charge ,p (* 2 ,steps)))
       (loop for ,r from (if ,line 0 ,from) below (if ,line (+ ,steps 1) ,to) do
         (let ((,x 0) (,past 0) (,y ,r))
           (declare (type s32 ,x ,past ,y))
           (cond (,line (setq ,x (stepped-to (pixel-x0 ,p) (pixel-run-x ,p) ,r) ,y (stepped-to (pixel-y0 ,p) (pixel-run-y ,p) ,r)
                              ,past (if (and (>= ,y ,from) (< ,y ,to) (>= ,x (sext 32 (pixel-first ,p))) (< ,x (sext 32 (pixel-past ,p)))) (+ ,x 1) ,x)))
                 (t (setf (pixel-y ,p) (wrap 32 ,r)) (px-row-step ,p ,command)
                    (gpu-charge ,p (px-row-time ,p ,command))
                    (setq ,x (sext 32 (pixel-first ,p)) ,past (sext 32 (pixel-past ,p)))))
           (loop while (< ,x ,past) do
             (progn ,@body)
             (setq ,x (+ ,x 1))))))))

(defun px-draw-pixel (p x y)
  "the pixel X, Y through its program"
  (declare (type prim p) (type s32 x y))
  (setf (pixel-x p) (wrap 32 x) (pixel-y p) (wrap 32 y) (pixel-keep p) 1)
  (dotimes (k (pixel-steps p)) (px-step p (aref (pixel-program p) k)))
  (setf (gpu-pixels p) (wrap 64 (+ (gpu-pixels p) (pixel-keep p))))
  nil)

(defun px-draw-one-by-one (p command from to)
  (declare (type prim p) (type u32 command) (type s32 from to))
  (do-px-pixels (p command from to x y) (px-draw-pixel p x y))
  nil)

(declaim (notinline px-draw-part))
(defun px-draw-part (p command from to)
  "the pixels of a primitive's part in the rows FROM to before TO"
  (declare (type prim p) (type u32 command) (type s32 from to))
  (px-draw-one-by-one p command from to))

(defun px-draw (p command more)
  "the primitive of the abstract state, whose first word is COMMAND, into VRAM; MORE: the time that a quad's second triangle takes
   to begin"
  (declare (type prim p) (type u32 command more))
  (px-take p command)
  (px-assemble p command 0)
  (do-px-parts (p command from to)
    (when (> part 0) (gpu-charge p more))
    ;; one that has rows is a primitive drawn, wherever the drawing area is; a rectangle has to be in it
    (when (if (= (bit-field command 29 3) 3)
              (and (< from to) (< (max (sext 32 (aref (prim-ex p) 0)) (gpu-ax1 p)) (min (sext 32 (aref (prim-ex p) 1)) (+ (gpu-ax2 p) 1))))
              (/= (prim-row0 p) (prim-row1 p)))
      (setf (gpu-draws p) (wrap 64 (+ (gpu-draws p) 1))))
    ;; a line's columns in the drawing area are the same in each of its rows, so all that its pixels share is there before them
    (when (= (bit-field command 29 3) 2) (setf (pixel-y p) (wrap 32 from)) (px-row-step p command))
    (px-draw-part p command from to))
  nil)

(declaim (notinline gpu-draw))         ; the tests' judge takes its place (tests/isa/psxgpu/before.lisp)
(defun gpu-draw (p command first more)
  "a drawing command's primitive is drawn, and the presenter hears of it. FIRST, MORE: what its set-up takes, and that of a quad's
   second triangle"
  (declare (type prim p) (type u32 command first more))
  (gpu-charge p first)
  (px-draw p command more)
  (gpu-drawn p command)
  nil)
