;;;; gxcopy.lisp - GX's copies drawn on the GPU and kept there (src/present/gxvk.lisp), each against the same copy made on the CPU's side.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; gxgpu.lisp's stream draws a scene of rectangles, one of a colour per
;;;; corner; then each copy is made twice from that EFB: kept on the GPU to
;;;; one place, and on the CPU's side (the host's hook declining it) to
;;;; another. Reading the kept copy's bytes writes it back (state.lisp's
;;;; GX-TOUCH): they must be the CPU's, byte for byte, for every texture copy
;;;; format, the intensity ones, a halving copy, a copy through the vertical
;;;; filter, and a display copy. Then: a kept copy sampled as a texture
;;;; against the CPU's bytes decoded (TEX-TEXEL); a display copy's image
;;;; against the VI's colours of the CPU's bytes (XFB-RGB); a byte the CPU
;;;; writes inside a kept copy kept, the copy's other bytes written back
;;;; around it; a copy to the same place and shape drawn again into its
;;;; images. Lowered with the vulkan resolute (gpu.cmake); prints "SKIP:
;;;; ..." without a device.

(in-package :gxvk)

(declaim (type isa.gx:flipper *g*) (type u8 *cpu-copies*))
(defvar *g* (isa.gx:make-flipper))
(defparameter *cpu-copies* 0)              ; 1: the host declines every copy (the CPU's side makes it)

(defun isa.gx:gx-host-triangle (g ia ib ic)
  (declare (type isa.gx:flipper g) (type (unsigned-byte 2) ia ib ic))
  (if (= (pr-open *present*) 0) (isa.gx:gx-triangle g ia ib ic) (present-gx-triangle g ia ib ic))
  nil)
(defun isa.gx:gx-host-sync (g) (declare (type isa.gx:flipper g)) (present-gx-sync g) nil)
(defun isa.gx:gx-host-sync-depth (g) (declare (type isa.gx:flipper g)) (present-gx-sync-depth g) nil)
(defun isa.gx:gx-host-poked (g depth)
  (declare (type isa.gx:flipper g) (type (unsigned-byte 1) depth))
  (present-gx-poked g depth)
  nil)
(defun isa.gx:gx-host-clear (g x0 y0 w h)
  (declare (type isa.gx:flipper g) (type u32 x0 y0 w h))
  (present-gx-clear g x0 y0 w h)
  nil)
(defun isa.gx:gx-host-flush (g) (declare (type isa.gx:flipper g)) (present-gx-flush g) nil)
(defun isa.gx:gx-host-copy (g) (declare (type isa.gx:flipper g)) (if (= *cpu-copies* 1) 0 (present-gx-copy g)))
(defun isa.gx:gx-host-write-back (g pa bytes)
  (declare (type isa.gx:flipper g) (type u32 pa bytes))
  (present-gx-write-back g pa bytes)
  nil)

(defun push8 (b) (declare (type u32 b)) (isa.gx:gx-fifo-push *g* 1 b) nil)
(defun push16 (h) (declare (type u32 h)) (isa.gx:gx-fifo-push *g* 2 h) nil)
(defun push32 (w) (declare (type u32 w)) (isa.gx:gx-fifo-push *g* 4 w) nil)
(defun bp-load (reg v) (declare (type u32 reg v)) (push8 #x61) (push32 (logior (ash reg 24) (logand v #xFFFFFF))) nil)
(defun cp-load (reg v) (declare (type u32 reg v)) (push8 #x08) (push8 reg) (push32 v) nil)
(defun xf-load1 (addr w) (declare (type u32 addr w)) (push8 #x10) (push16 0) (push16 addr) (push32 w) nil)
(defun f32w (f) (declare (type single-float f)) (f32-bits f))

(defun vertex (x y color s tt)
  (declare (type single-float x y s tt) (type u32 color))
  (push32 (f32w x)) (push32 (f32w y)) (push32 (f32w -2.0)) (push32 color) (push32 (f32w s)) (push32 (f32w tt))
  nil)

(defun quad (x0 y0 x1 y1 color)
  "a rectangle at depth -2, its texture coordinates 0 to 1 across it"
  (declare (type single-float x0 y0 x1 y1) (type u32 color))
  (push8 #x80) (push16 4)
  (vertex x0 y0 color 0.0 0.0) (vertex x1 y0 color 1.0 0.0) (vertex x1 y1 color 1.0 1.0) (vertex x0 y1 color 0.0 1.0)
  nil)

(defun tev-pass ()
  (bp-load #xC0 (logior 10 (ash 15 4) (ash 15 8) (ash 15 12) (ash 1 19)))
  (bp-load #xC1 (logior (ash 5 4) (ash 7 7) (ash 7 10) (ash 7 13) (ash 1 19)))
  nil)

(defun setup ()
  (cp-load #x50 (logior (ash 1 9) (ash 1 13)))
  (cp-load #x60 1)
  (cp-load #x70 (logior 1 (ash 4 1) (ash 1 13) (ash 5 14) (ash 1 21) (ash 4 22)))
  ;; the position matrix 0 and the identity at word F0h
  (dotimes (k 3)
    (xf-load1 (* 5 k) (f32w 1.0))
    (xf-load1 (+ #xF0 (* 5 k)) (f32w 1.0)))
  (xf-load1 #x1018 (ash 60 6))
  (xf-load1 #x1020 (f32w (/ 2.0 640.0))) (xf-load1 #x1021 (f32w -1.0)) (xf-load1 #x1022 (f32w (/ -1.0 240.0)))
  (xf-load1 #x1023 (f32w 1.0)) (xf-load1 #x1024 (f32w -0.1)) (xf-load1 #x1025 (f32w -1.0)) (xf-load1 #x1026 1)
  (xf-load1 #x101A (f32w 320.0)) (xf-load1 #x101B (f32w -240.0)) (xf-load1 #x101C (f32w 16777215.0))
  (xf-load1 #x101D (f32w 662.0)) (xf-load1 #x101E (f32w 582.0)) (xf-load1 #x101F (f32w 16777215.0))
  (xf-load1 #x1009 1) (xf-load1 #x100E 1) (xf-load1 #x1010 1) (xf-load1 #x103F 1) (xf-load1 #x1040 (ash 5 7))
  (bp-load #x00 (logior 1 (ash 1 4)))
  (bp-load #x20 (logior 342 (ash 342 12))) (bp-load #x21 (logior (+ 479 342) (ash (+ 639 342) 12)))
  (bp-load #x59 (logior 171 (ash 171 10)))
  (bp-load #xF6 4) (bp-load #xF7 (logior 2 (ash 3 2)))
  (bp-load #xF3 (logior (ash 7 16) (ash 7 19)))
  (bp-load #x41 8) (bp-load #x43 (ash 1 6)) (bp-load #x28 0)
  (tev-pass)
  nil)

(defun quad4 (x0 y0 x1 y1 c0 c1 c2 c3)
  "a rectangle at depth -2 of a colour per corner"
  (declare (type single-float x0 y0 x1 y1) (type u32 c0 c1 c2 c3))
  (push8 #x80) (push16 4)
  (vertex x0 y0 c0 0.0 0.0) (vertex x1 y0 c1 1.0 0.0) (vertex x1 y1 c2 1.0 1.0) (vertex x0 y1 c3 0.0 1.0)
  nil)

(defconstant +gpu-at+ #x100000)            ; where the kept copies go
(defconstant +cpu-at+ #x200000)            ; where the CPU's side makes the same

(defun copy-to (dest ctl stride)
  "the copy of control word CTL of the EFB's 32 x 16 pixels from (96, 32) to DEST, rows STRIDE 32-byte units apart"
  (declare (type u32 dest ctl stride))
  (bp-load #x49 (logior 96 (ash 32 10)))
  (bp-load #x4A (logior 31 (ash 15 10)))
  (bp-load #x4B (ash dest -5))
  (bp-load #x4D stride)
  (bp-load #x52 ctl)
  nil)

(defun fill-at (at bytes v)
  (declare (type u32 at bytes v))
  (dotimes (i bytes) (mem-write 8 (+ at i) v))
  nil)

(defun compare-copy (label ctl stride bytes)
  "the copy of CTL kept on the GPU and made on the CPU's side, its BYTES compared (the kept one read through
   GX's reads: written back first)"
  (declare (type u32 ctl stride bytes))
  (fill-at +gpu-at+ bytes #xA5)
  (fill-at +cpu-at+ bytes #xA5)
  (setq *cpu-copies* 0)
  (copy-to +gpu-at+ ctl stride)
  (setq *cpu-copies* 1)
  (copy-to +cpu-at+ ctl stride)
  (setq *cpu-copies* 0)
  (let ((differ 0) (first #xFFFFFFFF))
    (declare (type u32 differ first))
    (dotimes (i bytes)
      (unless (= (isa.gx:gx-read8 *g* (+ +gpu-at+ i)) (mem-read 8 (+ +cpu-at+ i)))
        (when (= differ 0) (setq first i))
        (setq differ (+ differ 1))))
    (host-write-string label) (host-write-string ": ")
    (if (= differ 0)
        (progn (host-write-udec bytes) (host-write-string " bytes, the same"))
        (progn (host-write-udec differ) (host-write-string " of ") (host-write-udec bytes)
               (host-write-string " bytes DIFFER, the first at ") (host-write-udec first)
               (host-write-string ": gpu ") (host-write-hex (mem-read 8 (+ +gpu-at+ first)) 2)
               (host-write-string ", cpu ") (host-write-hex (mem-read 8 (+ +cpu-at+ first)) 2)))
    (host-newline))
  nil)

(defun format-ctl (fmt)
  "a texture copy's control word of copy format FMT (0-15: bit 3 of FMT at bit 3, its others at 4-6)"
  (declare (type u32 fmt))
  (logior (ash (logand fmt 7) 4) (logand fmt 8)))

(defun copy-row-units (bits w)
  "a texture of W texels of BITS bits: its rows of tiles in 32-byte units"
  (declare (type u32 bits w))
  (case bits (4 (floor (+ w 7) 8)) (8 (floor (+ w 7) 8)) (16 (floor (+ w 3) 4)) (t (* 2 (floor (+ w 3) 4)))))

(defun copy-bytes (bits w h)
  (declare (type u32 bits w h))
  (* 32 (copy-row-units bits w) (if (= bits 4) (floor (+ h 7) 8) (floor (+ h 3) 4))))

(defun pixel (label x y)
  (declare (type u32 x y))
  (host-write-string label) (host-write-string " ") (host-write-hex (isa.gx:gx-peek-color *g* x y 1) 8) (host-newline)
  nil)

(define-entry main "main" ()
  (isa.gx:gx-reset *g*)
  (if (/= (present-open 640 528 2) 0)
      (progn (host-write-string "SKIP: no Vulkan device") (host-newline))
      (progn
        (setup)
        (bp-load #x4E 256)                ; a display copy's lines one to one
        (quad 90.0 30.0 180.0 90.0 #x123456FF)
        (quad4 100.0 34.0 150.0 60.0 #xFF0000FF #x00FF00FF #x0000FFFF #xFFFFFF80)
        (quad 110.0 40.0 124.0 52.0 #x3CB478FF)
        ;; the vertical filter on its own line (libogc's default), every copy format
        (bp-load #x53 (logior (ash 21 12) (ash 22 18)))
        (bp-load #x54 21)
        (dotimes (fmt 11)
          (let ((bits (case fmt (0 4) ((1 2 7 8 9 10) 8) ((3 4 5) 16) (t 32))))
            (declare (type u32 bits))
            (host-write-string "copy format ") (host-write-udec fmt)
            (compare-copy "" (format-ctl fmt) (copy-row-units bits 32) (copy-bytes bits 32 16))))
        (dotimes (fmt 4)
          (let ((bits (case fmt (0 4) ((1 2) 8) (t 16))))
            (declare (type u32 bits))
            (host-write-string "intensity format ") (host-write-udec fmt)
            (compare-copy "" (logior (format-ctl fmt) (ash 1 15)) (copy-row-units bits 32) (copy-bytes bits 32 16))))
        (compare-copy "RGB565 halved by the box filter" (logior (format-ctl 4) (ash 1 9)) (copy-row-units 16 16)
                      (copy-bytes 16 16 8))
        ;; the filter over three lines, clamped at the top and the bottom
        (bp-load #x53 (logior 8 (ash 8 6) (ash 10 12) (ash 12 18)))
        (bp-load #x54 (logior 10 (ash 8 6) (ash 8 12)))
        (compare-copy "RGBA8 through a three-line filter, clamped" (logior (format-ctl 6) 3) (copy-row-units 32 32)
                      (copy-bytes 32 32 16))
        (compare-copy "XFB through a three-line filter" (ash 1 14) 2 (* 64 16))
        (bp-load #x53 (logior (ash 21 12) (ash 22 18)))
        (bp-load #x54 21)
        ;; a kept RGB565 copy sampled at a texel a pixel
        (setq *cpu-copies* 1)
        (copy-to +cpu-at+ (format-ctl 4) 8)
        (setq *cpu-copies* 0)
        (copy-to +gpu-at+ (format-ctl 4) 8)
        (bp-load #x80 0) (bp-load #x88 (logior 31 (ash 15 10) (ash 4 20))) (bp-load #x94 (ash +gpu-at+ -5))
        (bp-load #x30 31) (bp-load #x31 15) (bp-load #x28 (ash 1 6))
        (bp-load #xC0 (logior 8 (ash 15 4) (ash 15 8) (ash 15 12) (ash 1 19)))
        (quad 300.0 300.0 332.0 316.0 #x000000FF)
        (dotimes (k 4)
          (let ((x (* 7 k)) (y (* 4 k)))
            (declare (type u32 x y))
            (host-write-string "a kept copy sampled, texel (") (host-write-udec x) (host-write-string ",")
            (host-write-udec y) (host-write-string ") as the CPU's bytes decode it ")
            (host-write-hex (logior #xFF000000 (ash (isa.gx:tex-texel *g* 4 +cpu-at+ 32 x y 0) -8)) 8) (host-newline)
            (pixel "  the pixel" (+ 300 x) (+ 300 y))))
        (bp-load #x28 0) (tev-pass)
        ;; a display copy's image against the VI's colours of the CPU's bytes
        (setq *cpu-copies* 1)
        (copy-to +cpu-at+ (ash 1 14) 2)
        (setq *cpu-copies* 0)
        (copy-to +gpu-at+ (ash 1 14) 2)
        (let ((image (present-gx-xfb-image +gpu-at+ +gpu-at+ 64 32 16 0)) (differ 0))
          (declare (type u32 image differ))
          (if (or (= image 0) (= (gv-read-image *present* image 32 16 4) 0))
              (progn (host-write-string "the display copy's image: NONE") (host-newline))
              (progn
                (dotimes (y 16)
                  (dotimes (x 32)
                    (let* ((w (mem-read 32 (+ +cpu-at+ (* y 64) (* 4 (ash x -1)))))
                           (vi (isa.gx:xfb-rgb (if (= (logand x 1) 0) (ldb (byte 8 24) w) (ldb (byte 8 8) w))
                                               (ldb (byte 8 16) w) (ldb (byte 8 0) w))))
                      (declare (type u32 w vi))
                      (unless (= (gv-gpu-pixel (+ x (* 32 y))) vi) (setq differ (+ differ 1))))))
                (host-write-string "the display copy's image against the VI's colours of the CPU's bytes: ")
                (host-write-udec differ) (host-write-string " of 512 pixels differ") (host-newline))))
        ;; a copy twice to one place and shape (its images drawn again), then a byte the CPU writes inside one
        (copy-to +gpu-at+ (format-ctl 6) 16)
        (compare-copy "RGBA8 twice to one place" (format-ctl 6) 16 (copy-bytes 32 32 16))
        (setq *cpu-copies* 0)
        (copy-to +gpu-at+ (format-ctl 6) 16)
        (isa.gx:gx-write8 *g* (+ +gpu-at+ 33) #x5A)
        (host-write-string "a byte written inside a kept copy: ")
        (host-write-hex (mem-read 8 (+ +gpu-at+ 33)) 2) (host-write-string ", its neighbours the copy's: ")
        (host-write-string (if (and (= (mem-read 8 (+ +gpu-at+ 32)) (mem-read 8 (+ +cpu-at+ 32)))
                                    (= (mem-read 8 (+ +gpu-at+ 34)) (mem-read 8 (+ +cpu-at+ 34))))
                               "the same" "DIFFERENT"))
        (host-newline)
        (gx-vk-say-status)
        (present-close))))
