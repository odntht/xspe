;;;; ps1i9.lisp - GPU-free test (present_ps1i9): host-neutral PS1 SX compute rasterizer
;;;; (src/present/sxspr.lisp) over sxgrv.lisp + grvi915.lisp + i9raster.lisp, executing every
;;;; 2D GPGPU_WALKER batch through i915-batch-check and euexec.lisp against the PS1 reference
;;;; rasterizer (src/isa/psxgpu): 0 halfwords apart and 0 pixels apart on 15-bit/24-bit show,
;;;; plus grvi915 atomic-and/atomic-or verification.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :present-ps1i9-test
  (:use :cl :core :isa.psxgpu :isa.i915 :present))

(in-package :present-ps1i9-test)

(defparameter *seed* #x13572468)

(defun rnd (n)
  (setq *seed* (wrap 32 (+ (* *seed* 1664525) 1013904223)))
  (if (= n 0) 0 (mod (ash *seed* -8) n)))

(defun upload-rect (x y w h)
  (let ((at (present-raster-upload-begin w h)) (o 0))
    (dotimes (j h)
      (dotimes (i w)
        (present-raster-put16 (+ at o) (vram-ref *drawn-on* (+ x i) (+ y j)))
        (incf o 2)))
    (present-raster-upload x y w h at)))

(defun isa.psxgpu::gpu-written (gpu x y w h)
  (declare (ignorable gpu))
  (when (and (> w 0) (> h 0))
    (let* ((x0 (logand x 1023)) (y0 (logand y 511))
           (w0 (min w (- 1024 x0))) (h0 (min h (- 512 y0)))
           (w1 (- (min w 1024) w0)) (h1 (- (min h 512) h0)))
      (upload-rect x0 y0 w0 h0)
      (when (> w1 0) (upload-rect 0 y0 w1 h0))
      (when (> h1 0) (upload-rect x0 0 w0 h1))
      (when (and (> w1 0) (> h1 0)) (upload-rect 0 0 w1 h1))))
  nil)

(defun put (w) (gp0-write *drawn-on* w))
(defun xy (x y) (logior (wrap 11 x) (ash (wrap 11 y) 16)))

(defun compare-rect (x0 y0 w h)
  (unless (= (present-raster-read x0 y0 w h) 0)
    (error "present_ps1i9: present-raster-read failed"))
  (let ((apart 0))
    (dotimes (j h)
      (dotimes (i w)
        (let ((got (present-raster-get (* 2 (+ (* j w) i)) 2))
              (ref (vram-ref *drawn-on* (+ x0 i) (+ y0 j))))
          (unless (= got ref) (incf apart)))))
    apart))

(defun check-show (ox oy w h wide)
  (let ((rc (present-raster-show ox oy w h wide))
        (dm (aref (drm-map present::*i9*) present::*i9r-bo-data*))
        (apart 0))
    (unless (= rc 0)
      (error "present_ps1i9: present-raster-show failed (~D)" rc))
    (dotimes (y h)
      (dotimes (x w)
        (let* ((got (host-dev-map-read32 dm (+ present::*i9r-out-off* present::*i9r-last-out-off*
                                               (* 4 (+ (* y w) x)))))
               (ref
                 (if (= wide 1)
                     (let* ((byte (* 3 x))
                            (w0 (vram-ref *drawn-on* (+ ox (ash byte -1)) (+ oy y)))
                            (w1 (vram-ref *drawn-on* (+ ox (ash byte -1) 1) (+ oy y)))
                            (odd (/= (logand byte 1) 0))
                            (r (if odd (ash w0 -8) (logand w0 255)))
                            (g (if odd (logand w1 255) (ash w0 -8)))
                            (b (if odd (ash w1 -8) (logand w1 255))))
                       (logior r (ash g 8) (ash b 16) #xFF000000))
                     (let* ((hv (vram-ref *drawn-on* (+ ox x) (+ oy y)))
                            (r (ash (logand hv 31) 3))
                            (g (ash (logand (ash hv -5) 31) 3))
                            (b (ash (logand (ash hv -10) 31) 3)))
                       (logior r (ash g 8) (ash b 16) #xFF000000)))))
          (unless (= got ref) (incf apart)))))
    apart))

(setq isa.i915::*drm-trace* nil
      present::*i9r-up-bytes* 65536
      present::*i9r-out-bytes* 65536)

(present-open 64 32 2)
(format t "raster-open: ~D, pipelines ~D, int64 ~D~%"
        (present-raster-open 1024 512) present::*i9r-npipes* (present-raster-int64-p))

;; Verify 2D GPGPU_WALKER batch check explicitly
(let ((ndw (isa.i915::i915-cs-batch-2d present::*i9* 0 present::*i9r-bo-state* present::*i9r-bo-data* 4 3 1 #xFFFF)))
  (format t "batch-check 2D (4x3): ~D (~D dwords)~%"
          (isa.i915::i915-batch-check present::*i9* 0 ndw) ndw))

;; Verify atomic-and / atomic-or on grvi915 + euexec
(progn
  (sx-begin)
  (let* ((x (sx-gid 0)) (y (sx-gid 1))
         (m (sx-when-begin (sx (and (< x (param :w)) (< y (param :h)))))))
    (sx-mem-and x y (sx (param 5)))
    (sx-mem-or x y (sx (param 6)))
    (sx-when-end m))
  (sx-end)
  (let* ((p (present-raster-module-pipeline))
         (dm (aref (drm-map present::*i9*) present::*i9r-bo-data*))
         (blk (present-raster-block))
         (bad 0))
    (dotimes (i 16) (host-dev-map-write32 dm (* i 4) #x0000FFFF))
    (present-raster-put32 (+ blk (* 5 4)) #x00000F0F)
    (present-raster-put32 (+ blk (* 6 4)) #x0000A050)
    (present-raster-dispatch p blk 16 1)
    (present-raster-flush)
    (dotimes (i 16)
      (unless (= (host-dev-map-read32 dm (* i 4)) #x0000AF5F) (incf bad)))
    (format t "atomic-and/or: pipe ~D, ~D words apart~%" p bad)))

(gpu-reset *drawn-on*)

;; 1. Upload initial draw area (0..63 x 0..31) and texture/CLUT rows (0..127 x 256..271)
(put #x02201008) (put (logior 0 (ash 0 16))) (put (logior 64 (ash 32 16)))
(put #xA0000000) (put (logior 0 (ash 256 16))) (put (logior 128 (ash 16 16)))
(dotimes (k 1024) (put (logior (rnd #x10000) (ash (rnd #x10000) 16))))
(format t "upload+fill: ~D halfwords apart~%" (compare-rect 0 0 64 32))

;; 2. Configure drawing area (0,0)-(63,31), offset (0,0), texwindow (0..15 x 0..15)
(put #xE3000000)
(put (logior #xE4000000 63 (ash 31 10)))
(put #xE5000000)
(put (logior #xE2000000 30 (ash 30 5)))

;; 3. Flat, Gouraud+dithered, semi-transparent, textured 4-bit/8-bit/15-bit triangles & quads
(put (logior #xE1000000 0 (ash 1 4) (ash 0 5) (ash 0 7) (ash 1 9)))
(put #x204080C0) (put (xy 2 2)) (put (xy 30 4)) (put (xy 14 26))
(put #x32E03020) (put (xy 10 3)) (put #x20E030) (put (xy 58 6)) (put #x3020E0) (put (xy 34 29))
(let ((clut (logior 0 (ash 260 6)))
      (tpage (logior 0 (ash 1 4) (ash 1 5) (ash 0 7))))
  (put #x2E90A0B0)
  (put (xy 4 10)) (put (logior 0 (ash 0 8) (ash clut 16)))
  (put (xy 40 8)) (put (logior 15 (ash 0 8) (ash tpage 16)))
  (put (xy 20 30)) (put (logior 7 (ash 15 8))))
(let ((clut (logior 0 (ash 262 6)))
      (tpage (logior 0 (ash 1 4) (ash 2 5) (ash 1 7))))
  (put #x2D808080)
  (put (xy 28 4)) (put (logior 0 (ash 0 8) (ash clut 16)))
  (put (xy 60 6)) (put (logior 15 (ash 0 8) (ash tpage 16)))
  (put (xy 30 22)) (put (logior 0 (ash 15 8)))
  (put (xy 62 26)) (put (logior 15 (ash 15 8))))
(put #xE6000003)
(let ((clut (logior 0 (ash 260 6)))
      (tpage (logior 0 (ash 1 4) (ash 0 5) (ash 2 7))))
  (put #x34C06040)
  (put (xy 6 2)) (put (logior 0 (ash 0 8) (ash clut 16)))
  (put #x40C080) (put (xy 48 12)) (put (logior 15 (ash 4 8) (ash tpage 16)))
  (put #x8040C0) (put (xy 18 28)) (put (logior 6 (ash 15 8))))
(put #xE6000000)

;; 4. Flat semi-transparent rectangle & textured 8x8 rectangle
(put (logior #xE1000000 0 (ash 1 4) (ash 0 5) (ash 0 7)))
(put #x62FF4080) (put (xy 4 18)) (put (logior 20 (ash 10 16)))
(put #x74A0B0C0) (put (xy 44 16)) (put (logior 2 (ash 3 8) (ash (logior 0 (ash 260 6)) 16)))

;; 5. Gouraud polyline + flat line
(put #x5810F020) (put (xy 1 1)) (put #xF02010) (put (xy 60 15)) (put #x2010F0) (put (xy 5 30)) (put #x55555555)
(put #x42FFFF00) (put (xy 2 28)) (put (xy 61 3))

(format t "draws (tri+quad+rect+line): ~D halfwords apart (drawn ~D, skipped ~D)~%"
        (compare-rect 0 0 64 32) *drawn* (+ *nothing* *left*))

;; 6. Display show: 15-bit and 24-bit output pictures
(format t "show 15-bit 32x16: ~D pixels apart~%" (check-show 0 0 32 16 0))
(format t "show 24-bit 20x16: ~D pixels apart~%" (check-show 0 0 20 16 1))
(present-raster-hashes-settle)
(present-close)
