;;;; line.lisp - a primitive's pixels in lines of 64, through the pixel's rules as loops (loops.lisp).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The machine defines DRAW-PIXELS and DRAW-PIXELS-END (state.lisp) again with LINE-SPAN and LINE-END, for the one RDP that it has.
;;;; A line goes on from one row of the primitive to the next, and ends where it is full or the primitive is. SHADE-PIXEL
;;;; (pixel.lisp) draws a pixel by the same rules, and it does so here one pixel after the other where a line will not do:
;;;;
;;;; * a line of few pixels, for which the loops cost more than they save;
;;;; * a primitive in which one pixel may read what another has stored: the colour and the Z image lie over each other, or
;;;;   a row goes on past the image's width, where the next row's first pixels are;
;;;; * a program that the loops refuse (src/core/pixelloops.lisp): it has a word for a state that the rules do not describe.

(in-package :isa.rdp)

(defconstant +line-least+ 6 "a line of fewer pixels goes through SHADE-PIXEL")
(declaim (type (integer 0 64) *line-n*) (type (unsigned-byte 2) *line-state*) (type (unsigned-byte 1) *line-past*))
(defparameter *line-n* 0 "the pixels in the line")
(defparameter *line-state* 0 "0 the primitive's program is not loaded yet, 1 it is, 2 the loops refuse it")
(defparameter *line-past* 0 "1: a pixel of the line is past the image's width")

(defun line-apart-p (p)
  "may a pixel of the line read what another one stores?"
  (declare (type rdpx p))
  (let ((px (rdp-px p)))
    (or (on *line-past*)
        (and (or (on (px-z-cmp px)) (on (px-z-upd px)))
             ;; the bytes of the images down to the line's last row, two a pixel, and four in a colour image of 32 bits
             (let* ((bytes (* 2 (rdp-ci-width p) (+ (rdp-loops-at (- *line-n* 1) y) 1))) (c (rdp-ci-addr p)) (z (rdp-z-image p)))
               (declare (type u64 bytes))
               (if (< c z)
                   (< (- z c) (if (= (rdp-ci-size p) +siz-32+) (* 2 bytes) bytes))
                   (< (- c z) bytes)))))))

(defun line-one-by-one (p n)
  "the line's N pixels through SHADE-PIXEL"
  (declare (type rdpx p) (type (integer 0 64) n))
  (let ((fr (px-fr (rdp-px p))))
    (dotimes (i n)
      (setf (aref fr 0) (sext 18 (rdp-loops-at i attr 0)) (aref fr 1) (sext 18 (rdp-loops-at i attr 1))
            (aref fr 2) (sext 18 (rdp-loops-at i attr 2)) (aref fr 3) (sext 18 (rdp-loops-at i attr 3)))
      (setf (aref fr 4) (sext 16 (rdp-loops-at i st 0)) (aref fr 5) (sext 16 (rdp-loops-at i st 1))
            (aref fr 6) (sext 16 (rdp-loops-at i w)) (aref fr 7) (sext 32 (rdp-loops-at i zin)))
      (shade-pixel p (sext 32 (rdp-loops-at i x)) (sext 32 (rdp-loops-at i y)) (logand (rdp-loops-at i mask) 255))))
  nil)

(defun line-run (p)
  "the line's pixels are drawn, and it is empty again"
  (declare (type rdpx p))
  (let ((n *line-n*))
    (when (and (>= n +line-least+) (= *line-state* 0))
      (setq *line-state* (if (= (rdp-loops-load p (rdpx-words p) (min 64 (rdp-pixel-begin p (px-tile (rdp-px p))))) 1) 1 2)))
    (cond ((= n 0) nil)
          ((or (< n +line-least+) (= *line-state* 2) (line-apart-p p)) (line-one-by-one p n))
          (t (dotimes (i n) (setf (rdp-loops-at i keep) 1))
             (rdp-loops-run p n)
             (let ((drawn 0))
               (declare (type u32 drawn))
               (dotimes (i n) (setq drawn (+ drawn (rdp-loops-at i keep))))
               (setf (rdp-pixels p) (wrap 64 (+ (rdp-pixels p) drawn))))))
    (setq *line-n* 0 *line-past* 0))
  nil)

(defun line-end (p)
  "DRAW-PIXELS-END: the primitive's last line, and the next one's program is not loaded"
  (declare (type rdpx p))
  (line-run p)
  (setq *line-state* 0)
  nil)

(defun line-span (p y base top rx flip scdiff)
  "DRAW-PIXELS: the pixels BASE to TOP of row Y into the lines"
  (declare (type rdpx p) (type s32 y rx) (type s64 base top) (type boolean flip) (type (unsigned-byte 12) scdiff))
  (let ((i *line-n*) (row (wrap 10 y)))
    (declare (type (integer 0 64) i) (type u32 row))
    ;; the span's end is often a column that no sample of the primitive covers: only a pixel that is drawn counts
    (loop for x from (max base (rdp-ci-width p)) to top do
      (when (/= (aref (px-cvgbuf (rdp-px p)) (logand (- x base) 1023)) 0) (setq *line-past* 1)))
    (walk-pixels (p base top rx flip scdiff)
      (setf (rdp-loops-at i x) (wrap 10 x) (rdp-loops-at i y) row (rdp-loops-at i mask) mask (rdp-loops-at i step) 0
            (rdp-loops-at i attr 0) (ldb (byte 18 14) a0) (rdp-loops-at i attr 1) (ldb (byte 18 14) a1)
            (rdp-loops-at i attr 2) (ldb (byte 18 14) a2) (rdp-loops-at i attr 3) (ldb (byte 18 14) a3)
            (rdp-loops-at i st 0) (ldb (byte 16 16) a4) (rdp-loops-at i st 1) (ldb (byte 16 16) a5)
            (rdp-loops-at i w) (ldb (byte 16 16) a6) (rdp-loops-at i zin) (ldb (byte 22 10) a7))
      (setq i (min 64 (+ i 1)))
      (when (= i 64)
        (let ((past *line-past*)) (declare (type (unsigned-byte 1) past)) (setq *line-n* 64) (line-run p) (setq i 0 *line-past* past))))
    (setq *line-n* i))
  nil)
