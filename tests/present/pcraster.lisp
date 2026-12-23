;;;; pcraster.lisp - the PS1's primitives on the PICA200 presenter (src/present/pcraster.lisp) against the PS1's reference GPU.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; GP0 commands of our own (flat and Gouraud triangles and quads without
;;;; dither, rectangles, fills, a drawing area) go to the PS1's reference GPU
;;;; (src/isa/psxgpu); each primitive also to the presenter, as the machine
;;;; gives it (src/sys/ps1/show.lisp: GPU-DRAWN, GPU-WRITTEN). The presenter
;;;; draws what it plans onto the reference PICA200 and uploads the rest from
;;;; the reference's VRAM. After each group of primitives the VRAMs' 400 x 300
;;;; corner the primitives reach are compared (the evaluator reads the PICA's
;;;; buffer a pixel at a time: the whole VRAM after each primitive is too slow).
;;;; The golden output holds the differences that remain, named gaps: a few
;;;; edge pixels (the PICA's edge rule, "right or flat bottom" at pixel
;;;; centres, against the PS1's spans) and Gouraud colours one step apart (the
;;;; PICA interpolates in floats, the PS1 in fixed point: counted as "one
;;;; step", each channel at most 1 apart). Then flat and Gouraud triangles in
;;;; the four blend modes: B+F and B-F on a flat source by the PICA's blend
;;;; (searched and proved when the presenter is built), the others refused
;;;; and uploaded from the reference. Then the mask bit, the buffer's 1-bit
;;;; alpha: forced, tested (the blend unit keeps a pixel whose alpha is set),
;;;; both with B+F.

(in-package :present)

(defvar *gpu* (isa.psxgpu:make-prim))
(defvar *seed* 20261206)
(defun rnd (n)
  (setq *seed* (mod (+ (* *seed* 1103515245) 12345) 2147483648))
  (mod (ash *seed* -8) n))

(defun put-rect (x y w h)
  (let ((at (present-raster-upload-begin w h)) (o 0))
    (dotimes (j h)
      (dotimes (i w)
        (present-raster-put16 (+ at o) (isa.psxgpu:vram-ref *gpu* (logand (+ x i) 1023) (logand (+ y j) 511)))
        (incf o 2)))
    (present-raster-upload x y w h at)))

(defun isa.psxgpu:gpu-written (gpu x y w h)
  (declare (ignore gpu))
  (when (and (> w 0) (> h 0)) (put-rect x y (min w (- 1024 x)) (min h (- 512 y)))))

(defun isa.psxgpu:gpu-drawn (gpu command)
  (declare (ignore command))
  (when (= (present-raster-draw (isa.psxgpu:gpu-gfx gpu)) 2)
    (isa.psxgpu:gpu-written gpu (present-raster-want-x) (present-raster-want-y)
                            (present-raster-want-w) (present-raster-want-h))))

(defvar *bad* 0)
(defun compare (what)
  (present-raster-read 0 0 400 300)
  (let ((n 0) (step 0) (first nil))
    (dotimes (y 300)
      (dotimes (x 400)
        (let ((p (present-raster-get (* 2 (+ x (* 400 y))) 2)) (r (isa.psxgpu:vram-ref *gpu* x y)))
          (unless (= p r)
            (unless first (setq first (cons x y)))
            (when (and (= (ldb (byte 1 15) p) (ldb (byte 1 15) r))
                       (loop for k below 3 always (<= (abs (- (ldb (byte 5 (* 5 k)) p) (ldb (byte 5 (* 5 k)) r))) 1)))
              (incf step))
            (incf n)))))
    (if (= n 0)
        (format t "~A: equal~%" what)
        (progn
          (incf *bad*)
          (format t "~A: ~D pixels differ (~D one step), the first at ~D,~D: pica ~4,'0X ref ~4,'0X~%" what n step
                  (car first) (cdr first) (present-raster-get (* 2 (+ (car first) (* 400 (cdr first)))) 2)
                  (isa.psxgpu:vram-ref *gpu* (car first) (cdr first)))))))

(defun gp0 (&rest words) (dolist (w words) (isa.psxgpu:gp0-write *gpu* w)))
(defun xy (x y) (logior (logand x #xFFFF) (ash (logand y #xFFFF) 16)))
(defun colour () (logior (rnd 256) (ash (rnd 256) 8) (ash (rnd 256) 16)))
(defun vx () (xy (+ 8 (rnd 300)) (+ 8 (rnd 220))))

(isa.psxgpu:gpu-reset *gpu*)
(present-open 640 480 2)
(present-raster-open 1024 512)
;; draw mode (no dither, page 0), the drawing area 0,0 - 1023,511, offset 0, no mask
(gp0 #xE1000000 #xE3000000 (logior #xE4000000 1023 (ash 511 10)) #xE5000000 #xE6000000)
;; a grey fill (uploaded: GPU-WRITTEN)
(gp0 #x02404040 (xy 0 0) (xy 400 300))
(compare "fill")
(dotimes (k 12) (gp0 (logior #x20000000 (colour)) (vx) (vx) (vx)))
(compare "12 flat triangles")
(dotimes (k 12) (gp0 (logior #x30000000 (colour)) (vx) (colour) (vx) (colour) (vx)))
(compare "12 Gouraud triangles")
(dotimes (k 6) (gp0 (logior #x28000000 (colour)) (vx) (vx) (vx) (vx)))
(compare "6 flat quads")
(dotimes (k 6) (gp0 (logior #x38000000 (colour)) (vx) (colour) (vx) (colour) (vx) (colour) (vx)))
(compare "6 Gouraud quads")
(dotimes (k 6) (gp0 (logior #x60000000 (colour)) (vx) (xy (+ 10 (rnd 90)) (+ 10 (rnd 90)))))
(compare "6 rectangles")
;; a smaller drawing area, then triangles across its edges
(gp0 (logior #xE3000000 40 (ash 30 10)) (logior #xE4000000 250 (ash 180 10)))
(dotimes (k 8) (gp0 (logior #x20000000 (colour)) (vx) (vx) (vx)))
(compare "8 clipped triangles")
(gp0 (logior #xE3000000 0 (ash 0 10)) (logior #xE4000000 1023 (ash 511 10)))
;; the blend modes (E1h bits 5-6), flat (GP0 22h) and Gouraud (32h) semi-transparent triangles
(dotimes (mode 4)
  (gp0 (logior #xE1000000 (ash mode 5)))
  (dotimes (k 4) (gp0 (logior #x22000000 (colour)) (vx) (vx) (vx)))
  (compare (format nil "4 flat triangles, blend mode ~D" mode))
  (dotimes (k 4) (gp0 (logior #x32000000 (colour)) (vx) (colour) (vx) (colour) (vx)))
  (compare (format nil "4 Gouraud triangles, blend mode ~D" mode)))
;; the mask bit (E6h): forced, then tested, then both with B+F
(gp0 #xE1000000 #xE6000001)
(dotimes (k 4) (gp0 (logior #x20000000 (colour)) (vx) (vx) (vx)))
(compare "4 flat triangles, the mask bit forced")
(gp0 #xE6000002)
(dotimes (k 4) (gp0 (logior #x20000000 (colour)) (vx) (vx) (vx)))
(compare "4 flat triangles, the mask bit tested")
(dotimes (k 4) (gp0 (logior #x30000000 (colour)) (vx) (colour) (vx) (colour) (vx)))
(compare "4 Gouraud triangles, the mask bit tested")
(gp0 (logior #xE1000000 (ash 1 5)) #xE6000003)
(dotimes (k 4) (gp0 (logior #x22000000 (colour)) (vx) (vx) (vx)))
(compare "4 flat triangles, B+F, the mask bit forced and tested")
(gp0 #xE1000000 #xE6000000)
(format t "pcraster: 19 groups compared, ~D differ~%" *bad*)
(pc-raster-summary)
