;;;; gxgpu.lisp - GX's draws through src/present/gxvk.lisp on the real device, each compared with the reference rasterizer's.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The stream libogc's GX sends (as tests/isa/gx/cmd.lisp's set-up: a
;;;; 640 x 480 viewport, guOrtho from 0 to 10, one colour channel from the
;;;; vertices, one texture coordinate through the identity) goes to the
;;;; machine with the GPU host's hooks bound as src/sys/gc/gpuvk.lisp binds
;;;; them, and --raster-check 1: the reference draws beside the GPU, and every
;;;; read of the EFB after a draw compares the two. The cases: a rectangle of
;;;; one colour over a fill; the TEV's C0 + C1; c of one half; sixteen stages
;;;; of K0-K3; an I8 texture at one texel a pixel; a CMPR texture. Each prints
;;;; its compare's line ("raster check copy C: EFB equal") and the pixel the
;;;; CPU then reads. Then the CPU's writes, on the GPU alone and again with the
;;;; reference beside it: a pixel's colour written, and a pixel's depth written
;;;; nearer than a rectangle drawn over it with the depth test GREATER; the
;;;; colour written reads back, the rectangle leaves the pixel of the depth
;;;; written as it was, and that depth reads back. Lowered with the vulkan
;;;; resolute (gpu.cmake); prints "SKIP: ..." without a device.

(in-package :gxvk)

(declaim (type isa.gx:flipper *g*))
(defvar *g* (isa.gx:make-flipper))

(defun isa.gx:gx-host-triangle (g ia ib ic)
  (declare (type isa.gx:flipper g) (type (unsigned-byte 2) ia ib ic))
  (if (= (pr-open *present*) 0)
      (isa.gx:gx-triangle g ia ib ic)
      (progn (unless (= *gv-check-every* 0) (isa.gx:gx-triangle g ia ib ic))
             (present-gx-triangle g ia ib ic)))
  nil)
(defun isa.gx:gx-host-sync (g) (declare (type isa.gx:flipper g)) (present-gx-sync g) nil)
(defun isa.gx:gx-host-clear (g x0 y0 w h)
  (declare (type isa.gx:flipper g) (type u32 x0 y0 w h))
  (present-gx-clear g x0 y0 w h)
  nil)
(defun isa.gx:gx-host-flush (g) (declare (type isa.gx:flipper g)) (present-gx-flush g) nil)
(defun isa.gx:gx-host-sync-depth (g) (declare (type isa.gx:flipper g)) (present-gx-sync-depth g) nil)
(defun isa.gx:gx-host-poked (g depth)
  (declare (type isa.gx:flipper g) (type (unsigned-byte 1) depth))
  (present-gx-poked g depth)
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

(defun pixel (label x y)
  "the EFB's pixel as the CPU reads it (a sync: the compare first)"
  (declare (type u32 x y))
  (let ((c (isa.gx:gx-peek-color *g* x y 1)))
    (declare (type u32 c))
    (host-write-string label) (host-write-string " ") (host-write-hex c 8) (host-newline))
  nil)

(defun depth (label x y)
  "the EFB's depth as the CPU reads it"
  (declare (type u32 x y))
  (host-write-string label) (host-write-string " ") (host-write-hex (isa.gx:gx-peek-depth *g* x y) 6) (host-newline)
  nil)

(defun pokes (y)
  "a rectangle drawn and read first (nothing of the CPU's side waits to be loaded), then a colour written
   at (300, Y), a depth nearer than the rectangle's at (330, Y), then the rectangle over (320-339, Y - 5 to
   Y + 14) with the depth test GREATER and the depth written; the pixels read"
  (declare (type u32 y))
  (quad 600.0 (float y 1.0) 610.0 (float (+ y 10) 1.0) #x123456FF)
  (pixel "  a rectangle first (FF123456)" 600 y)
  (isa.gx:gx-poke-color *g* 300 y #xFF112233)
  (isa.gx:gx-poke-depth *g* 330 y #xF00000)
  (bp-load #x40 (logior 1 (ash 4 1) (ash 1 4)))
  (quad 320.0 (float (- y 5) 1.0) 340.0 (float (+ y 15) 1.0) #x3CB478FF)
  (pixel "  the colour written (FF112233)" 300 y)
  (pixel "  under the depth written (FF000000)" 330 y)
  (pixel "  beside it (FF3CB478)" 325 y)
  (depth "  the depth written (F00000)" 330 y)
  (bp-load #x40 0)
  nil)

(define-entry main "main" ()
  (isa.gx:gx-reset *g*)
  (setq *gv-check-every* 1)
  (if (/= (present-open 640 528 2) 0)
      (progn (host-write-string "SKIP: no Vulkan device") (host-newline))
      (progn
        (setup)
        ;; a rectangle over a fill
        (quad 90.0 30.0 180.0 90.0 #x123456FF)
        (quad 100.0 40.0 164.0 80.0 #x3CB478FF)
        (pixel "rectangle inside (100,40) (FF3CB478)" 100 40)
        ;; C0 + C1 = (40 50 60) + (11 22 33)
        (bp-load #xE2 (logior #x40 (ash #xFF 12))) (bp-load #xE3 (logior #x60 (ash #x50 12)))
        (bp-load #xE4 (logior #x11 (ash #xFF 12))) (bp-load #xE5 (logior #x33 (ash #x22 12)))
        (bp-load #xC0 (logior 2 (ash 15 4) (ash 15 8) (ash 4 12) (ash 1 19)))
        (quad 200.0 40.0 216.0 56.0 #x000000FF)
        (pixel "TEV C0 + C1 (FF517293)" 208 48)
        ;; c one half of a = (0 64 C8), b = (64 C8 FA)
        (bp-load #xE2 (ash #xFF 12)) (bp-load #xE3 (logior #xC8 (ash #x64 12)))
        (bp-load #xE4 (logior #x64 (ash #xFF 12))) (bp-load #xE5 (logior #xFA (ash #xC8 12)))
        (bp-load #xC0 (logior 15 (ash 13 4) (ash 4 8) (ash 2 12) (ash 1 19)))
        (quad 200.0 40.0 216.0 56.0 #x000000FF)
        (pixel "TEV lerp by one half (FF3296E1)" 208 48)
        ;; sixteen stages of K0-K3: 58 68 78
        (dotimes (k 4)
          (bp-load (+ #xE0 (* 2 k)) (logior (+ 1 (* 3 k)) (ash 1 23)))
          (bp-load (+ #xE1 (* 2 k)) (logior (+ 3 (* 3 k)) (ash (+ 2 (* 3 k)) 12) (ash 1 23))))
        (bp-load #x00 (logior 1 (ash 1 4) (ash 15 10)))
        (dotimes (s 16)
          (bp-load (+ #xC0 (* 2 s)) (logior (if (= s 0) 15 0) (ash 15 4) (ash 15 8) (ash 14 12) (ash 1 19)))
          (bp-load (+ #xC1 (* 2 s)) (logior (ash 5 4) (ash 7 7) (ash 7 10) (ash 7 13) (ash 1 19))))
        (dotimes (q 8)
          (bp-load (+ #xF6 q) (logior (if (= q 0) 4 (if (= q 1) (logior 2 (ash 3 2)) 0))
                                      (ash (+ 12 (logand (* 2 q) 3)) 4) (ash (+ 12 (logand (+ (* 2 q) 1) 3)) 14)))
          (bp-load (+ #x28 q) 0))
        (quad 200.0 40.0 216.0 56.0 #x000000FF)
        (pixel "sixteen stages of K0-K3 (FF586878)" 208 48)
        (bp-load #x00 (logior 1 (ash 1 4)))
        (bp-load #xF6 4) (bp-load #xF7 (logior 2 (ash 3 2)))
        (tev-pass)
        ;; an I8 texture of 16 x 8 at 10000h, texel (x, y) = 16 y + x
        (dotimes (y 8)
          (dotimes (x 16)
            (mem-write 8 (+ #x10000 (* 32 (+ (* (ash y -2) 2) (ash x -3))) (* 8 (logand y 3)) (logand x 7)) (+ (* 16 y) x))))
        (bp-load #x80 0) (bp-load #x88 (logior 15 (ash 7 10) (ash 1 20))) (bp-load #x94 (ash #x10000 -5))
        (bp-load #x30 15) (bp-load #x31 7)
        (bp-load #x28 (ash 1 6))
        (bp-load #xC0 (logior 8 (ash 15 4) (ash 15 8) (ash 15 12) (ash 1 19)))
        (quad 64.0 256.0 80.0 264.0 #x000000FF)
        (pixel "I8 texel (3,5) (FF535353)" 67 261)
        ;; a CMPR texture of 8 x 8 at 18000h: red over black, row 0's indices 0 1 2 3
        (mem-write 16 #x18000 #xF800) (mem-write 16 #x18002 0)
        (dotimes (r 4) (mem-write 8 (+ #x18004 r) #x1B))
        (bp-load #x88 (logior 7 (ash 7 10) (ash 14 20))) (bp-load #x94 (ash #x18000 -5))
        (bp-load #x30 7) (bp-load #x31 7)
        (quad 120.0 256.0 128.0 264.0 #x000000FF)
        (pixel "CMPR texel (2,0) (FF9F0000)" 122 256)
        ;; the CPU's writes: on the GPU alone, then with the reference beside it
        (bp-load #x28 0)
        (tev-pass)
        (setq *gv-check-every* 0)
        (host-write-string "CPU writes, the GPU alone") (host-newline)
        (pokes 300)
        (setq *gv-check-every* 1)
        (host-write-string "CPU writes, the reference beside it") (host-newline)
        (pokes 340)
        (gx-vk-say-status)
        (present-close))))
