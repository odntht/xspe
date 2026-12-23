;;;; raster.lisp - the PS1 GPU's fills and copies: rectangles of VRAM, without a primitive's rules.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; [PSXSPX] "GPU Memory Transfer Commands". Fills ignore the drawing area, the offset and the mask bits, and wrap; copies
;;;; honour the mask bits and wrap ("Wrapping"). What is drawn by rules is in prim.lisp, pixel.lisp and draw.lisp.

(in-package :isa.psxgpu)

(defmacro chan (c n) `(logand (ash ,c ,(- n)) #xFF))

(defun raster-fill (gpu x y w h c)
  "GP0(02h): the rectangle (X AND 3F0h, Y AND 1FFh) of ((W AND 3FFh) + 0Fh)
   AND NOT 0Fh by H AND 1FFh pixels in colour C (#xBBGGRR, 5 bits a
   channel kept, bit 15 0), wrapping; no drawing area, offset or mask"
  (declare (type gpu gpu) (type u32 x y w h c))
  (let ((x0 (logand x #x3F0)) (y0 (logand y #x1FF))
        (ww (logand (+ (logand w #x3FF) 15) #xFFF0)) (hh (logand h #x1FF))
        (p (logior (ash (chan c 0) -3) (ash (ash (chan c 8) -3) 5) (ash (ash (chan c 16) -3) 10))))
    (dotimes (j hh)
      (dotimes (i ww)
        (vram-set gpu (+ x0 i) (+ y0 j) p)))
    (setf (gpu-pixels gpu) (wrap 64 (+ (gpu-pixels gpu) (* ww hh))))
    (gpu-charge gpu (+ 46 (* hh (+ (ash ww -3) 9))))
    (gpu-written gpu x0 y0 ww hh)
    nil))

(defun raster-copy (gpu sx sy dx dy w h)
  "GP0(80h): VRAM to VRAM, sizes 0 meaning the maximum, wrapping; the mask
   bits apply (\"Masking for COPY Commands parameters\")"
  (declare (type gpu gpu) (type u32 sx sy dx dy w h))
  (let* ((gfx (gpu-gfx gpu))
         (ww (+ (logand (- w 1) #x3FF) 1)) (hh (+ (logand (- h 1) #x1FF) 1))
         (mask-or (if (= (gs mask-bit force) 1) #x8000 0)) (check (gs mask-bit test)))
    (dotimes (j hh)
      (dotimes (i ww)
        (let ((p (vram-ref gpu (+ sx i) (+ sy j))))
          (unless (and (= check 1) (logbitp 15 (vram-ref gpu (+ dx i) (+ dy j))))
            (vram-set gpu (+ dx i) (+ dy j) (logior p mask-or))))))
    (gpu-charge gpu (* 2 ww hh))
    (gpu-written gpu dx dy ww hh)
    nil))
