;;;; draw.lisp - the PS1's primitives drawn by their rules (src/isa/psxgpu/draw.lisp, line.lisp) against the same drawn by hand (before.lisp).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Two GPUs get the same random commands (any.lisp). After each their corner of VRAM, the pixels and primitives they counted
;;;; and the drawing time have to be the same. In every other group the texture pages lie where the primitives are drawn, so the
;;;; order of the pixels counts. Colour tables are elsewhere: there the two are meant to differ, and one case shows it.

(in-package :isa.psxgpu)

(declaim (type prim *hand* *rules*))
(defvar *hand* (make-prim))
(defvar *rules* (make-prim))

(defun corner-differs ()
  "how many pixels of the two corners differ"
  (let ((n 0))
    (declare (type u32 n))
    (dotimes (y 48) (dotimes (x 64) (unless (= (vram-ref *hand* x y) (vram-ref *rules* x y)) (setq n (+ n 1)))))
    n))

(defun both-ways (n)
  "N groups of four commands -> the commands after which something differs"
  (declare (type u32 n))
  (let ((wrong 0) (own 0))
    (declare (type u32 wrong own))
    (dotimes (i n)
      (setq *any-own* (logand i 1))
      (let ((seed *any-seed*))
        (declare (type u32 seed))
        (setq *by-hand* 1) (any-environment *hand*)
        (setq *any-seed* seed *by-hand* 0) (any-environment *rules*))
      (dotimes (k 4)
        (let ((seed *any-seed*))
          (declare (type u32 seed))
          (setq *by-hand* 1) (any-primitive *hand*)
          (setq *any-seed* seed *by-hand* 0) (any-primitive *rules*))
        (when (= *any-own* 1) (setq own (+ own 1)))
        (unless (and (= (corner-differs) 0) (= (gpu-pixels *hand*) (gpu-pixels *rules*)) (= (gpu-draws *hand*) (gpu-draws *rules*))
                     (= (gpu-work *hand*) (gpu-work *rules*)))
          (setq wrong (+ wrong 1))
          (when (< wrong 6)
            (host-write-string "differs: command ") (host-write-hex (aref (gpu-fifo *rules*) 0) 8)
            (host-write-string ", pixels ") (host-write-udec (corner-differs)) (host-newline))
          (dotimes (y 48) (dotimes (x 64) (vram-set *rules* x y (vram-ref *hand* x y))))
          (setf (gpu-pixels *rules*) (gpu-pixels *hand*) (gpu-draws *rules*) (gpu-draws *hand*) (gpu-work *rules*) (gpu-work *hand*)))))
    (host-write-udec (* 4 n)) (host-write-string " primitives, ") (host-write-udec own)
    (host-write-string " with their texture where they draw: ") (host-write-udec wrong)
    (host-write-string " differ; pixels ") (host-write-udec (gpu-pixels *rules*))
    (host-write-string ", drawn ") (host-write-udec (gpu-draws *rules*))
    (host-write-string ", time ") (host-write-udec (gpu-work *rules*)) (host-newline)
    wrong))

(defun over-its-table (g)
  "a rectangle of 4-bit texels over its own colour table, which lies in its first row -> how many of its pixels have the old colours"
  (declare (type prim g))
  (let ((n 0))
    (declare (type u32 n))
    (gpu-reset g)
    (gp0-write g #xE1000001) (gp0-write g #xE4000000) (gp0-write g (logior #xE4000000 1023 (ash 511 10)))
    (dotimes (i 16) (vram-set g i 0 (+ i 1)))                                     ; entry I: colour I + 1
    (dotimes (y 16) (dotimes (x 4) (vram-set g (+ 64 x) y #x2301)))              ; texels 1 0 3 2 1 0 3 2
    (gp0-write g #x7D000000) (gp0-write g 0) (gp0-write g 0)                       ; 16 x 16, raw, at 0, 0, its table there
    (dotimes (y 16) (dotimes (x 16) (when (= (vram-ref g x y) (+ (logxor (logand x 3) 1) 1)) (setq n (+ n 1)))))
    n))

(define-entry main "main" ()
  (gpu-reset *hand*) (gpu-reset *rules*)
  (dotimes (i +gpu-vram-words+)
    (let ((h (if (= (any-below 5) 0) 0 (any-below 65536))))
      (declare (type u32 h))
      (setf (aref (gpu-vram *hand*) i) h (aref (gpu-vram *rules*) i) h)))
  (let ((wrong (both-ways 100)))
    (declare (type u32 wrong))
    (setq *by-hand* 1)
    (host-write-string "a rectangle over its own colour table, pixels of 256 with the colours from before it: by hand ")
    (host-write-udec (over-its-table *hand*))
    (setq *by-hand* 0)
    (host-write-string ", by the rules ") (host-write-udec (over-its-table *rules*)) (host-newline)
    (if (= wrong 0) 0 1)))
#-ctil (main)
