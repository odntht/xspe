;; the PS1 GPU's primitives through the presenter's exact rasterizer
;; (src/present/raster.lisp) against its reference rasterizer
;; (src/isa/psxgpu/raster.lisp): a stream of random GP0 commands (every
;; polygon, line and rectangle flag, the drawing environment, fills,
;; copies, transfers from the CPU) goes through gp0-write; each primitive the
;; abstract state holds is also drawn on the device (GPU-DRAWN), what VRAM
;; gets otherwise is uploaded (GPU-WRITTEN), as src/sys/ps1/show.lisp does.
;; At each checkpoint the device's VRAM is read back and compared with the
;; reference's, halfword for halfword. Lowered with the unix and vulkan
;; resolutes and run on the real device (gpu.cmake); prints SKIP without one.

(defpackage :present-raster-test
  (:use :cl :core :isa.psxgpu :present))

(in-package :present-raster-test)

(declaim (type prim *g*) (type u32 *seed*))
(defvar *g* (make-prim))
(defparameter *seed* #x2545F491)

(defun rnd (n)
  "a pseudo-random number below N (a 32-bit LCG, the high bits)"
  (declare (type u32 n))
  (setq *seed* (wrap 32 (+ (* *seed* 1664525) 1013904223)))
  (if (= n 0) 0 (mod (ash *seed* -8) n)))

(defun upload (x y w h)
  (declare (type u32 x y w h))
  (let ((at (present-raster-upload-begin w h)) (o 0))
    (declare (type u32 o))
    (dotimes (j h)
      (dotimes (i w)
        (host-vkp-put16 (+ at o) (vram-ref *g* (+ x i) (+ y j)))
        (setq o (+ o 2))))
    (present-raster-upload x y w h at)))

(defun gpu-written (gpu x y w h)
  (declare (type u32 x y w h) (ignorable gpu))
  (when (and (> w 0) (> h 0))
    (let* ((x0 (logand x 1023)) (y0 (logand y 511))
           (w0 (min w (- 1024 x0))) (h0 (min h (- 512 y0)))
           (w1 (- (min w 1024) w0)) (h1 (- (min h 512) h0)))
      (upload x0 y0 w0 h0)
      (when (> w1 0) (upload 0 y0 w1 h0))
      (when (> h1 0) (upload x0 0 w0 h1))
      (when (and (> w1 0) (> h1 0)) (upload 0 0 w1 h1))))
  nil)

(defun put (w) (declare (type u32 w)) (gp0-write *g* w))

(defun xy (x y)
  "a vertex word: signed 11-bit coordinates"
  (declare (type s32 x y))
  (logior (wrap 11 x) (ash (wrap 11 y) 16)))

(defun rnd-xy ()
  "a vertex mostly on the area drawn, now and then far off"
  (if (= (rnd 16) 0)
      (xy (- (rnd 2000) 1000) (- (rnd 1000) 500))
      (xy (- (rnd 360) 20) (- (rnd 280) 20))))

(defun rnd-color () (rnd #x1000000))

(defun rnd-uv (high)
  (declare (type u32 high))
  (logior (rnd #x10000) (ash high 16)))

(defun rnd-texpage ()
  "page, semi-transparency, depth 0 1 2: pages in rows 256-511, CLUTs too, the drawing area
   above them; a primitive that samples texels it draws itself is not exact on the device
   (its pixels run in parallel; the reference's in rows), and not generated"
  (logior (rnd 16) (ash 1 4) (ash (rnd 4) 5) (ash (rnd 3) 7)))

(defun rnd-clut () (logior (rnd 64) (ash (+ 256 (rnd 256)) 6)))

(defun environment ()
  (case (rnd 6)
    (0 (put (logior #xE1000000 (rnd-texpage) (ash (rnd 2) 9))))
    (1 (put (logior #xE2000000 (if (= (rnd 2) 0) 0 (rnd #x100000)))))
    (2 (put (logior #xE3000000 (rnd 64) (ash (rnd 64) 10))))
    (3 (put (logior #xE4000000 (+ 200 (rnd 200)) (ash (+ 150 (rnd 100)) 10))))
    (4 (put (logior #xE5000000 (wrap 11 (- (rnd 64) 32)) (ash (wrap 11 (- (rnd 64) 32)) 11))))
    (t (put (logior #xE6000000 (if (= (rnd 4) 0) (rnd 4) 0))))))

(defun polygon ()
  (let* ((iip (rnd 2)) (vtx (rnd 2)) (tme (rnd 2)) (abe (rnd 2)) (tge (rnd 2))
         (n (if (= vtx 1) 4 3)))
    (put (logior (ash 1 29) (ash iip 28) (ash vtx 27) (ash tme 26) (ash abe 25) (ash tge 24) (rnd-color)))
    (dotimes (i n)
      (when (and (= iip 1) (> i 0)) (put (rnd-color)))
      (put (rnd-xy))
      (when (= tme 1)
        (put (rnd-uv (case i (0 (rnd-clut)) (1 (rnd-texpage)) (t 0))))))))

(defun line ()
  (let ((iip (rnd 2)) (pll (rnd 2)) (abe (rnd 2)))
    (put (logior (ash 2 29) (ash iip 28) (ash pll 27) (ash abe 25) (rnd-color)))
    (put (rnd-xy))
    (if (= pll 0)
        (progn (when (= iip 1) (put (rnd-color))) (put (rnd-xy)))
        (progn
          (dotimes (k (+ 1 (rnd 4)))
            (when (= iip 1) (put (rnd-color)))
            (put (rnd-xy)))
          (put #x55555555)))))

(defun rectangle ()
  (let ((siz (rnd 4)) (tme (rnd 2)) (abe (rnd 2)) (tge (rnd 2)))
    (put (logior (ash 3 29) (ash siz 27) (ash tme 26) (ash abe 25) (ash tge 24) (rnd-color)))
    (put (rnd-xy))
    (when (= tme 1) (put (rnd-uv (rnd-clut))))
    (when (= siz 0) (put (logior (rnd 200) (ash (rnd 150) 16))))))

(defun transfer ()
  (case (rnd 3)
    (0 (put (logior #x02000000 (rnd-color))) (put (logior (rnd 1024) (ash (rnd 512) 16)))
       (put (logior (rnd 100) (ash (rnd 100) 16))))
    (1 (put #x80000000) (put (logior (rnd 1024) (ash (rnd 512) 16))) (put (logior (rnd 1024) (ash (rnd 512) 16)))
       (put (logior (+ 1 (rnd 64)) (ash (+ 1 (rnd 64)) 16))))
    (t (let ((w (+ 1 (rnd 32))) (h (+ 1 (rnd 32))))
         (put #xA0000000) (put (logior (rnd 1024) (ash (rnd 512) 16))) (put (logior w (ash h 16)))
         (dotimes (k (floor (+ (* w h) 1) 2)) (put (logior (rnd #x10000) (ash (rnd #x10000) 16))))))))

(defun check (k)
  "the device's VRAM against the reference's -> the pixels that differ"
  (declare (type u32 k))
  (present-raster-read 0 0 1024 512)
  (let ((n 0) (first 0))
    (declare (type u32 n first))
    (dotimes (i 524288)
      (unless (= (host-vkp-get (* 2 i) 2) (aref (gpu-vram *g*) i))
        (when (= n 0) (setq first i))
        (setq n (+ n 1))))
    (host-write-string "check ") (host-write-udec k)
    (if (= n 0)
        (host-write-string ": equal")
        (progn (host-write-string ": ") (host-write-udec n) (host-write-string " differ, first ")
               (host-write-udec (logand first 1023)) (host-write-string ",") (host-write-udec (ash first -10))))
    (host-newline)
    n))

(defun check-corner ()
  "the device's lower right quarter of VRAM, read right after CHECK's read with nothing between, against
   the reference's -> the pixels that differ"
  (present-raster-read 512 256 512 256)
  (let ((n 0))
    (declare (type u32 n))
    (dotimes (i 131072)
      (unless (= (host-vkp-get (* 2 i) 2) (vram-ref *g* (+ 512 (logand i 511)) (+ 256 (ash i -9))))
        (setq n (+ n 1))))
    (host-write-string "the lower right quarter, read after a read: ")
    (if (= n 0) (host-write-string "equal") (progn (host-write-udec n) (host-write-string " differ")))
    (host-newline)
    n))

(define-entry main "main" ()
  (if (or (/= (present-open 64 32 2) 0) (/= (present-raster-open 1024 512) 0))
      (progn (host-write-string "SKIP: no Vulkan device") (host-newline))
      (progn
        (gpu-reset *g*)
        ;; textures and CLUTs: random VRAM, through transfers
        (dotimes (k 64)
          (put #xA0000000) (put (logior (* 16 k) (ash (* 8 (rnd 64)) 16))) (put (logior 64 (ash 64 16)))
          (dotimes (j 2048) (put (logior (rnd #x10000) (ash (rnd #x10000) 16)))))
        (check 0)
        (dotimes (round 6)
          (dotimes (i 500)
            (case (rnd 10)
              ((0 1) (environment))
              ((2 3 4) (polygon))
              ((5 6) (line))
              ((7 8) (rectangle))
              (t (transfer))))
          (check (+ round 1)))
        (check-corner)
        (host-write-string "drawn ") (host-write-udec *drawn*) (host-write-string ", cover nothing ") (host-write-udec *nothing*)
        (host-write-string ", left to the processor ") (host-write-udec *left*) (host-newline)
        (present-close))))
