;;;; line.lisp - a PS1 primitive's pixels in lines of 64, through the pixel's rules as loops (loops.lisp).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; PX-DRAW-PART (draw.lisp) again, for a machine whose build wrote the loops. A line goes on from one row to the next. The
;;;; pixels of a line do not see what the others of it store, so a primitive that can read its own texels from where it draws
;;;; (PX-REACH) is drawn a pixel at a time.

(in-package :isa.psxgpu)

(defun px-reads-own-p (p command from to)
  "can a pixel of the part read a texel that another one of it stores?"
  (declare (type prim p) (type u32 command) (type s32 from to))
  (and (logbitp 26 command) (/= (bit-field command 29 3) 2)
       (let* ((polygon (= (bit-field command 29 3) 1))
              (a (sext 32 (aref (prim-vx p) (prim-i0 p)))) (b (sext 32 (aref (prim-vx p) (prim-i1 p)))) (c (if polygon (sext 32 (aref (prim-vx p) (prim-i2 p))) b))
              (left (max (min a b c) (gpu-ax1 p))) (right (min (max a b c) (+ (gpu-ax2 p) 1))) (own 0))
         (declare (type s32 a b c left right) (type u8 own))
         (when (< left right)
           (dotimes (k (pixel-steps p))
             (setq own (logior own (px-reach (ldb (byte 40 0) (aref (pixel-program p) k)) left from right to)))))
         (= own 1))))

(defun px-line-run (p n)
  "the line's first N pixels are drawn"
  (declare (type prim p) (type (integer 0 64) n))
  (dotimes (i n) (setf (px-loops-at i keep) 1))
  (px-loops-run p n)
  (let ((drawn 0))
    (declare (type u32 drawn))
    (dotimes (i n) (setq drawn (+ drawn (px-loops-at i keep))))
    (setf (gpu-pixels p) (wrap 64 (+ (gpu-pixels p) drawn))))
  nil)

(defun px-draw-part (p command from to)
  (declare (type prim p) (type u32 command) (type s32 from to))
  (if (or (px-reads-own-p p command from to) (= (px-loops-load p (pixel-program p) (pixel-steps p)) 0))
      (px-draw-one-by-one p command from to)
      (let ((n 0))
        (declare (type (integer 0 64) n))
        (do-px-pixels (p command from to x y)
          (setf (px-loops-at n x) (wrap 32 x) (px-loops-at n y) (wrap 32 y))
          (setq n (min 64 (+ n 1)))
          (when (= n 64) (px-line-run p 64) (setq n 0)))
        (when (> n 0) (px-line-run p n))))
  nil)
