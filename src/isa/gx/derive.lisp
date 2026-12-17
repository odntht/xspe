;;;; derive.lisp - GX's registers said in the abstract graphics state, for a GPU host to draw: the TEV, the tests, blending, culling, the scissor.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; What the reference rasterizer (raster.lisp) reads from the BP registers,
;;;; written into the abstract state (src/core/gfx.lisp) a draw is made from:
;;;;
;;;;   tev-stage, tev-swap, tev-alpha   the TEV's stages as GX has them (the
;;;;          fields are GX's codes; envshade.lisp writes the integer
;;;;          shader), its swap tables and its alpha test
;;;;   depth  the test (BP 40h bit 0), the update (bit 4), the compare (bits
;;;;          1-3: GX's codes are Vulkan's order)
;;;;   blend 0, logic-op  BP 41h: subtract (reverse subtract, destination
;;;;          minus source), the factors (GX's source 2-3 are the destination
;;;;          colour, its destination 2-3 the source colour), a logic
;;;;          operation (GX's codes are Vulkan's order); colour and alpha
;;;;          updates as the write mask (alpha only in RGBA6_Z24)
;;;;   raster cull-mode, front-face  BP 00h bits 14-15 (1 the back, 2 the
;;;;          front), front faces clockwise on the screen (+gap-cull+)
;;;;   scissor 0  BP 20h-21h less 342, moved by the offset (59h)
;;;;
;;;; The per-draw values (the TEV registers' first values, the constants,
;;;; the alpha test's references) are not state: GX-DRAW-WORDS gives them.

(in-package :isa.gx)

(defun blend-code (gx-factor dst)
  "GX's blend factor (0-7) as the abstract state's; DST 1 for a destination factor"
  (declare (type (unsigned-byte 3) gx-factor) (type (unsigned-byte 1) dst))
  (case gx-factor
    (0 (gfx-code blend-factor zero))
    (1 (gfx-code blend-factor one))
    (2 (if (= dst 1) (gfx-code blend-factor src-color) (gfx-code blend-factor dst-color)))
    (3 (if (= dst 1) (gfx-code blend-factor one-minus-src-color) (gfx-code blend-factor one-minus-dst-color)))
    (4 (gfx-code blend-factor src-alpha))
    (5 (gfx-code blend-factor one-minus-src-alpha))
    (6 (gfx-code blend-factor dst-alpha))
    (t (gfx-code blend-factor one-minus-dst-alpha))))

(defun gx-derive (g gfx)
  "G's registers into the abstract state GFX"
  (declare (type flipper g) (type gfx gfx))
  (let ((stages (+ (bpf g #x00 10 4) 1)))
    (declare (type (unsigned-byte 5) stages))
    (setf (gs tev-stage count) stages)
    (dotimes (s stages)
      (let* ((order (bp g (+ #x28 (ash s -1)))) (odd (logand s 1))
             (c (bp g (+ #xC0 (* 2 s)))) (a (bp g (+ #xC1 (* 2 s)))) (k (bp g (+ #xF6 (ash s -1)))))
        (declare (type u32 order c a k) (type (unsigned-byte 1) odd))
        (setf (gs tev-stage s color-d) (ldb (byte 4 0) c) (gs tev-stage s color-c) (ldb (byte 4 4) c)
              (gs tev-stage s color-b) (ldb (byte 4 8) c) (gs tev-stage s color-a) (ldb (byte 4 12) c)
              (gs tev-stage s color-bias) (ldb (byte 2 16) c) (gs tev-stage s color-sub) (ldb (byte 1 18) c)
              (gs tev-stage s color-clamp) (ldb (byte 1 19) c) (gs tev-stage s color-scale) (ldb (byte 2 20) c)
              (gs tev-stage s color-dest) (ldb (byte 2 22) c)
              (gs tev-stage s ras-swap) (ldb (byte 2 0) a) (gs tev-stage s tex-swap) (ldb (byte 2 2) a)
              (gs tev-stage s alpha-d) (ldb (byte 3 4) a) (gs tev-stage s alpha-c) (ldb (byte 3 7) a)
              (gs tev-stage s alpha-b) (ldb (byte 3 10) a) (gs tev-stage s alpha-a) (ldb (byte 3 13) a)
              (gs tev-stage s alpha-bias) (ldb (byte 2 16) a) (gs tev-stage s alpha-sub) (ldb (byte 1 18) a)
              (gs tev-stage s alpha-clamp) (ldb (byte 1 19) a) (gs tev-stage s alpha-scale) (ldb (byte 2 20) a)
              (gs tev-stage s alpha-dest) (ldb (byte 2 22) a)
              (gs tev-stage s konst-color) (ldb (byte 5 (if (= odd 1) 14 4)) k)
              (gs tev-stage s konst-alpha) (ldb (byte 5 (if (= odd 1) 19 9)) k)
              (gs tev-stage s texture) (ldb (byte 3 (if (= odd 1) 12 0)) order)
              (gs tev-stage s coordinate) (ldb (byte 3 (if (= odd 1) 15 3)) order)
              (gs tev-stage s texture-enable) (ldb (byte 1 (if (= odd 1) 18 6)) order)
              (gs tev-stage s ras) (ldb (byte 3 (if (= odd 1) 19 7)) order)))))
  (dotimes (n 4)
    (let ((rg (bp g (+ #xF6 (* 2 n)))) (ba (bp g (+ #xF7 (* 2 n)))))
      (declare (type u32 rg ba))
      (setf (gs tev-swap n r) (ldb (byte 2 0) rg) (gs tev-swap n g) (ldb (byte 2 2) rg)
            (gs tev-swap n b) (ldb (byte 2 0) ba) (gs tev-swap n a) (ldb (byte 2 2) ba))))
  (let ((at (bp g #xF3)))
    (declare (type u32 at))
    (setf (gs tev-alpha enable) 1 (gs tev-alpha compare0) (ldb (byte 3 16) at)
          (gs tev-alpha compare1) (ldb (byte 3 19) at) (gs tev-alpha logic) (ldb (byte 2 22) at)))
  ;; the depth test
  (let ((z (bp g #x40)))
    (declare (type u32 z))
    (setf (gs depth test) (ldb (byte 1 0) z) (gs depth compare) (ldb (byte 3 1) z)
          (gs depth write) (if (= (ldb (byte 1 0) z) 1) (ldb (byte 1 4) z) 0)))
  ;; blending
  (let* ((cm (bp g #x41)) (rgba6 (= (bpf g #x43 0 3) 1)))
    (declare (type u32 cm))
    (setf (gs blend count) 1
          (gs blend 0 enable) (if (or (logbitp 0 cm) (logbitp 11 cm)) 1 0)
          (gs blend 0 src-color) (if (logbitp 11 cm) (gfx-code blend-factor one) (blend-code (ldb (byte 3 8) cm) 0))
          (gs blend 0 dst-color) (if (logbitp 11 cm) (gfx-code blend-factor one) (blend-code (ldb (byte 3 5) cm) 1))
          (gs blend 0 color-op) (if (logbitp 11 cm) (gfx-code blend-op reverse-subtract) (gfx-code blend-op add))
          (gs blend 0 src-alpha) (gs blend 0 src-color) (gs blend 0 dst-alpha) (gs blend 0 dst-color)
          (gs blend 0 alpha-op) (gs blend 0 color-op)
          (gs blend 0 write-mask) (logior (if (logbitp 3 cm) 7 0) (if (and rgba6 (logbitp 4 cm)) 8 0))
          (gs logic-op enable) (if (and (logbitp 1 cm) (not (logbitp 0 cm)) (not (logbitp 11 cm))) 1 0)
          (gs logic-op op) (ldb (byte 4 12) cm)))
  ;; culling: front faces clockwise on the screen
  (setf (gs raster front-face) (gfx-code front-face clockwise)
        (gs raster cull-mode) (case (bpf g #x00 14 2)
                                (0 (gfx-code cull-mode none)) (1 (gfx-code cull-mode back))
                                (2 (gfx-code cull-mode front)) (t (gfx-code cull-mode front-and-back))))
  ;; the scissor, in EFB pixels
  (let* ((s20 (bp g #x20)) (s21 (bp g #x21)) (off (bp g #x59))
         (ox (- (* 2 (ldb (byte 10 0) off)) 342)) (oy (- (* 2 (ldb (byte 10 10) off)) 342))
         (x0 (max 0 (- (ldb (byte 11 12) s20) 342 ox))) (y0 (max 0 (- (ldb (byte 11 0) s20) 342 oy)))
         (x1 (min +efb-width+ (+ (- (ldb (byte 11 12) s21) 342 ox) 1)))
         (y1 (min +efb-height+ (+ (- (ldb (byte 11 0) s21) 342 oy) 1))))
    (declare (type u32 s20 s21 off) (type (signed-byte 32) ox oy x0 y0 x1 y1))
    (setf (gs scissor count) 1 (gs scissor 0 x) x0 (gs scissor 0 y) y0
          (gs scissor 0 width) (max 0 (- x1 x0)) (gs scissor 0 height) (max 0 (- y1 y0))))
  nil)

(defun gx-draw-word (g k)
  "word K of a draw's data block (envshade.lisp's GX layout): 0-15 the TEV registers' first values
   PREV, C0-C2 as r g b a, each 11 bits signed in the low half; 16-19 the constants K0-K3 as
   #xAABBGGRR; 20 the alpha test's references, ref0 in bits 0-7 and ref1 in 8-15"
  (declare (type flipper g) (type u32 k))
  (cond ((< k 16)
         (let* ((r (ash k -2)) (c (logand k 3))
                (ra (bp g (+ #xE0 (* 2 r)))) (bg (bp g (+ #xE1 (* 2 r)))))
           (declare (type u32 r c ra bg))
           (ldb (byte 11 (case c (0 0) (1 12) (2 0) (t 12))) (if (or (= c 0) (= c 3)) ra bg))))
        ((< k 20)
         (let* ((n (- k 16)) (ra (aref (fl-kreg g) (* 2 n))) (bg (aref (fl-kreg g) (+ (* 2 n) 1))))
           (declare (type u32 n ra bg))
           (logior (ldb (byte 8 0) ra) (ash (ldb (byte 8 12) bg) 8) (ash (ldb (byte 8 0) bg) 16)
                   (ash (ldb (byte 8 12) ra) 24))))
        ((= k 20) (ldb (byte 16 0) (bp g #xF3)))
        (t 0)))

(defun gx-efb-targets (gfx color-addr depth-addr)
  "the EFB as GFX's colour target 0 (at COLOR-ADDR) and depth target (at DEPTH-ADDR)"
  (declare (type gfx gfx) (type u64 color-addr depth-addr))
  (setf (gs pass width) +efb-width+ (gs pass height) +efb-height+
        (gs color-target count) 1 (gs attachment 0 address) color-addr
        (gs color-target 0 format) (texfmt-code gx-efb-rgba8)
        (gs depth-attachment address) depth-addr (gs depth-target format) (texfmt-code gx-efb-z24))
  nil)

(defun gx-efb-clear-z (g)
  "BP 51h's clear depth normalised to [0, 1]"
  (declare (type flipper g))
  (/ (float (bpf g #x51 0 24) 1.0) 16777215.0))

(defun gx-derive-clear-color (g x0 y0 w h)
  "G's colour/alpha clear of (X0, Y0, W, H) from BP 41h, 4Fh, 50h into its abstract state -> 1 if enabled, else 0"
  (declare (type flipper g) (type u32 x0 y0 w h))
  (let* ((cm (bp g #x41))
         (mask (logior (if (logbitp 3 cm) 7 0) (if (logbitp 4 cm) 8 0))))
    (declare (type u32 cm mask))
    (when (= mask 0) (return-from gx-derive-clear-color 0))
    (let ((r (/ (float (bpf g #x4F 0 8) 1.0) 255.0)) (al (/ (float (bpf g #x4F 8 8) 1.0) 255.0))
          (b (/ (float (bpf g #x50 0 8) 1.0) 255.0)) (gr (/ (float (bpf g #x50 8 8) 1.0) 255.0)))
      (declare (type single-float r al b gr))
      (gfx-clear-masked (fl-gfx g) 1 0 mask r gr b al 0.0 0 x0 y0 w h))
    1))

(defun gx-derive-clear-depth (g x0 y0 w h)
  "G's depth clear of (X0, Y0, W, H) from BP 40h, 51h into its abstract state -> 1 if enabled, else 0"
  (declare (type flipper g) (type u32 x0 y0 w h))
  (unless (logbitp 4 (bp g #x40)) (return-from gx-derive-clear-depth 0))
  (gfx-clear (fl-gfx g) 2 0 0.0 0.0 0.0 0.0 (gx-efb-clear-z g) 0 x0 y0 w h)
  1)
