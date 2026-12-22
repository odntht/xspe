;;;; copy.lisp - the EFB's copies to the XFB and to textures, its clear, and the CPU's reads and writes of it.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A copy is BP 52h's write ([LIBOGC] GX_CopyDisp, GX_CopyTex): the source
;;;; rectangle (49h: x bits 0-9, y 10-19; 4Ah: width - 1, height - 1), the
;;;; destination (4Bh: its address / 32; 4Dh: its line, or its row of tiles,
;;;; in 32-byte units), and the word itself: clamp the top and the bottom
;;;; (bits 0, 1), the texture format (((c >> 4) & 7) | (c & 8)), the gamma (7-8),
;;;; halving by a box filter (9), the clear (11), frame to field (12-13), to the
;;;; XFB (14), the intensity formats (15).
;;;;
;;;; Every pixel copied goes through the vertical filter (BP 53h, 54h: seven
;;;; 6-bit coefficients). Without antialiasing it weighs three lines, the one
;;;; above by c0 + c1, its own by c2 + c3 + c4, the one below by c5 + c6, in
;;;; 64ths ([DOLPHIN] VideoCommon's copy filter, measured on consoles; libogc's
;;;; default, 0 0 21 22 21 0 0, is its own line alone, as its documentation
;;;; says); a clamped top or bottom reads its own line for the one outside.
;;;;
;;;; The XFB takes Y'CbCr 4:2:2, each pair of pixels Y0 Cb Y1 Cr, Cb and Cr
;;;; the pair's mean: Y' = (66 R + 129 G + 25 B + 128) / 256 + 16, Cb = (-38 R
;;;; - 74 G + 112 B + 128) / 256 + 128, Cr = (112 R - 94 G - 18 B + 128) / 256 +
;;;; 128 (ITU-R BT.601's studio swing, in [DOLPHIN]'s integers). A texture
;;;; copy writes the format's tiles (tex.lisp's layouts): RGBA8, RGB565,
;;;; RGB5A3 (opaque when the alpha is 255), R4, R8, G8, B8, A8, RA4, RA8, the
;;;; intensity formats I4, I8, IA4, IA8 (Y' above), and with the pixel format
;;;; Z24 (BP 43h 3, as libogc sets it for a depth copy) Z24X8 as RGBA8's
;;;; layout, 255 as alpha and the depth's bytes as red, green, blue. The rest
;;;; are a gap (+gap-format+). The clear then fills the source rectangle with
;;;; BP 4Fh-51h's colour (red 0-7 and alpha 8-15, blue 0-7 and green 8-15) and
;;;; depth, as the colour, alpha and depth updates allow.
;;;;
;;;; The VI shows an XFB pixel as R'G'B' by BT.601's inverse ([DOLPHIN]
;;;; TextureDecoder_Common.cpp, the XFB texel: R = 1.164 (Y - 16) + 1.596 (Cr -
;;;; 128), G = 1.164 (Y - 16) - 0.392 (Cb - 128) - 0.813 (Cr - 128), B = 1.164 (Y
;;;; - 16) + 2.017 (Cb - 128)), in 8-bit fixed point (298, 409, 100, 208, 516 /
;;;; 256, rounded), clamped (XFB-RGB: src/sys/gc/present.lisp's picture, and the
;;;; colour a GPU host shows a display copy it kept as).
;;;;
;;;; A GPU host may take a copy (GX-HOST-COPY), its clear too, and keep it in
;;;; images of its own: the copy's colours, filtered, from which it writes the
;;;; copy back when memory there is touched (state.lisp's GX-TOUCH), storing
;;;; each texel as below (GX-COPY-STORE, GX-COPY-STORE-XFB). A copy it does not
;;;; take, and every copy without one, runs here on the CPU's side of the EFB,
;;;; brought up to date first (GX-HOST-SYNC; GX-HOST-SYNC-DEPTH for a depth
;;;; copy). The CPU's reads and writes of the EFB bring that side up to date the
;;;; same way, and a write tells the host what changed (GX-HOST-POKED).

(in-package :isa.gx)

(defun efb-rgba (g x y)
  "the EFB's pixel (X, Y) as a copy reads it: no alpha in RGB8 reads 255"
  (declare (type flipper g) (type u32 x y))
  (let ((c (aref (fl-color g) (+ (* (min y (- +efb-height+ 1)) +efb-width+) (min x (- +efb-width+ 1))))))
    (declare (type u32 c))
    (if (= (bpf g #x43 0 3) 1) c (logior (logand c #xFFFFFF00) #xFF))))

(defun filtered (g x y top bottom)
  "pixel (X, Y) through the vertical filter, lines TOP and BOTTOM the copy's first and last"
  (declare (type flipper g) (type u32 x y top bottom))
  (let* ((ctl (bp g #x52)) (k0 (bp g #x53)) (k1 (bp g #x54))
         (w0 (+ (ldb (byte 6 0) k0) (ldb (byte 6 6) k0)))
         (w1 (+ (ldb (byte 6 12) k0) (ldb (byte 6 18) k0) (ldb (byte 6 0) k1)))
         (w2 (+ (ldb (byte 6 6) k1) (ldb (byte 6 12) k1)))
         (ya (if (or (= y 0) (and (= y top) (logbitp 0 ctl))) y (- y 1)))
         (yb (if (and (= y bottom) (logbitp 1 ctl)) y (+ y 1)))
         (pa (efb-rgba g x ya)) (p (efb-rgba g x y)) (pb (efb-rgba g x yb))
         (out 0))
    (declare (type u32 ctl k0 k1 ya yb pa p pb out) (type (unsigned-byte 8) w0 w1 w2))
    (when (= (+ w0 w1 w2) 0) (setq w1 64))
    (dotimes (i 4)
      (setq out (wrap 32 (logior (ash out 8) (min 255 (ash (+ (* w0 (ch pa i)) (* w1 (ch p i)) (* w2 (ch pb i))) -6))))))
    out))

(defun luma (c) (declare (type u32 c)) (+ (ash (+ (* 66 (ch c 0)) (* 129 (ch c 1)) (* 25 (ch c 2)) 128) -8) 16))
(defun chroma-b (c) (declare (type u32 c)) (+ (ash (+ (* -38 (ch c 0)) (* -74 (ch c 1)) (* 112 (ch c 2)) 128) -8) 128))
(defun chroma-r (c) (declare (type u32 c)) (+ (ash (+ (* 112 (ch c 0)) (* -94 (ch c 1)) (* -18 (ch c 2)) 128) -8) 128))

(defun xfb-rgb (y cb cr)
  "the colour the VI shows for a pixel's Y', Cb and Cr (8 bits each) as #xRRGGBBAA"
  (declare (type u8 y cb cr))
  (let* ((yy (- y 16)) (b (- cb 128)) (r (- cr 128)) (c (* 298 yy)))
    (declare (type (signed-byte 32) yy b r c))
    (logior (ash (clamp8 (ash (+ c (* 409 r) 128) -8)) 24)
            (ash (clamp8 (ash (- c (* 100 b) (* 208 r) -128) -8)) 16)
            (ash (clamp8 (ash (+ c (* 516 b) 128) -8)) 8)
            #xFF)))

(defun xfb-kept-match-p (dest lines kw kxfb-h top bottom stride w h interlaced)
  "whether a kept GPU display copy at DEST (row pitch LINES bytes, KW x KXFB-H)
   matches the VI scanout at TOP/BOTTOM (row pitch STRIDE, W x H, INTERLACED 0/1)"
  (declare (type u32 dest lines kw kxfb-h top bottom stride w h) (type u1 interlaced))
  (and (= dest top)
       (> lines 0) (> kw 0) (> kxfb-h 0)
       (>= (* 2 kw) w) (<= kw (+ w 64))
       (>= (* 2 kxfb-h) h) (<= kxfb-h (+ h 64))
       (if (= interlaced 1)
           (and (or (= bottom (+ top lines)) (= bottom top) (= bottom 0))
                (or (= stride (* 2 lines)) (= stride lines)))
           (or (= stride lines) (= stride (* 2 lines))))))

(defun xfb-pair (c0 c1)
  "a display copy's two pixels of colours C0 and C1 as their bytes Y0 Cb Y1 Cr, big-endian"
  (declare (type u32 c0 c1))
  (logior (ash (clamp8 (luma c0)) 24) (ash (clamp8 (ash (+ (chroma-b c0) (chroma-b c1)) -1)) 16)
          (ash (clamp8 (luma c1)) 8) (clamp8 (ash (+ (chroma-r c0) (chroma-r c1)) -1))))

(defun copy-gaps (g ctl)
  "what a copy of control word CTL asks for that is not described, counted"
  (declare (type flipper g) (type u32 ctl))
  (when (logbitp 14 ctl)
    (unless (= (ldb (byte 2 7) ctl) 0) (gx-gap g +gap-format+))
    (unless (and (= (ldb (byte 2 12) ctl) 0) (= (bpf g #x4E 0 9) 256)) (gx-gap g +gap-copy+)))
  nil)

(defun copy-xfb (g x0 y0 w h dest stride)
  (declare (type flipper g) (type u32 x0 y0 w h dest stride))
  (dotimes (y h)
    (dotimes (pair (ash w -1))
      (let* ((x (* 2 pair)) (a (+ dest (* y stride 32) (* 2 x)))
             (v (xfb-pair (filtered g (+ x0 x) (+ y0 y) y0 (+ y0 h -1)) (filtered g (+ x0 x 1) (+ y0 y) y0 (+ y0 h -1)))))
        (declare (type u32 x a v))
        (dotimes (k 4) (gx-write8 g (+ a k) (ldb (byte 8 (- 24 (* 8 k))) v))))))
  nil)

(defun copy-texel-bits (fmt intensity depth c z)
  "texel bits of copy format FMT for the pixel C (#xRRGGBBAA, Z its depth): 4, 8, 16 or 32 of them
   in the low bits, or #xFFFFFFFF for a format not described"
  (declare (type (unsigned-byte 4) fmt) (type (unsigned-byte 1) intensity depth) (type u32 c z))
  (let ((r (ch c 0)) (gg (ch c 1)) (b (ch c 2)) (a (ch c 3)) (y (clamp8 (luma c))))
    (declare (type u8 r gg b a y))
    (cond ((= depth 1)
           (if (= fmt 6) (logior #xFF000000 (logand z #xFFFFFF)) #xFFFFFFFF))
          ((= intensity 1)
           (case fmt (0 (ash y -4)) (1 y) (2 (logior (ash (ash a -4) 4) (ash y -4))) (3 (logior (ash a 8) y))
             (t #xFFFFFFFF)))
          (t (case fmt
               (0 (ash r -4)) ((1 8) r) (2 (logior (ash (ash a -4) 4) (ash r -4))) (3 (logior (ash a 8) r))
               (4 (logior (ash (ash r -3) 11) (ash (ash gg -2) 5) (ash b -3)))
               (5 (if (= a 255)
                      (logior #x8000 (ash (ash r -3) 10) (ash (ash gg -3) 5) (ash b -3))
                      (logior (ash (ash a -5) 12) (ash (ash r -4) 8) (ash (ash gg -4) 4) (ash b -4))))
               (6 (logior (ash a 24) (ash r 16) (ash gg 8) b))
               (7 a) (9 gg) (10 b)
               (t #xFFFFFFFF))))))

(defun copy-texel (g fmt intensity depth c z)
  "COPY-TEXEL-BITS, a format not described counted (+gap-format+) and stored as 0"
  (declare (type flipper g) (type (unsigned-byte 4) fmt) (type (unsigned-byte 1) intensity depth) (type u32 c z))
  (let ((v (copy-texel-bits fmt intensity depth c z)))
    (declare (type u32 v))
    (if (= v #xFFFFFFFF) (progn (gx-gap g +gap-format+) 0) v)))

(defun copy-bits (fmt depth)
  "the bits of a texel of copy format FMT (a depth copy's: 32)"
  (declare (type (unsigned-byte 4) fmt) (type (unsigned-byte 1) depth))
  (if (= depth 1) 32 (case fmt (0 4) ((1 2 7 8 9 10) 8) ((3 4 5 11 12) 16) (t 32))))

(defun copy-texel-at (bits dest stride tx ty)
  "the address of texel (TX, TY) of a texture copy of BITS-bit texels to DEST, its rows of tiles STRIDE
   32-byte units apart (tex.lisp's layouts): a 4-bit texel's byte, the even column's in its high
   nibble; a 32-bit texel's alpha and red, its green and blue 32 bytes on"
  (declare (type (unsigned-byte 6) bits) (type u32 dest stride tx ty))
  (case bits
    (4 (+ dest (* 32 (+ (* (ash ty -3) stride) (ash tx -3))) (* 4 (logand ty 7)) (ash (logand tx 7) -1)))
    (8 (+ dest (* 32 (+ (* (ash ty -2) stride) (ash tx -3))) (* 8 (logand ty 3)) (logand tx 7)))
    (16 (+ dest (* 32 (+ (* (ash ty -2) stride) (ash tx -2))) (* 2 (+ (* 4 (logand ty 3)) (logand tx 3)))))
    (t (+ dest (* 32 (+ (* (ash ty -2) stride) (* 2 (ash tx -2)))) (* 2 (+ (* 4 (logand ty 3)) (logand tx 3)))))))

(defun copy-store-texel (g bits dest stride tx ty v)
  "texel (TX, TY) of a texture copy, its BITS bits V (#xAARRGGBB for 32), into memory through GX's writes"
  (declare (type flipper g) (type (unsigned-byte 6) bits) (type u32 dest stride tx ty v))
  (let ((a (copy-texel-at bits dest stride tx ty)))
    (declare (type u32 a))
    (case bits
      (4 (let ((old (gx-read8 g a)))
           (declare (type u8 old))
           (gx-write8 g a (if (= (logand tx 1) 0)
                              (logior (logand old 15) (ash (logand v 15) 4))
                              (logior (logand old #xF0) (logand v 15))))))
      (8 (gx-write8 g a (logand v 255)))
      (16 (gx-write8 g a (ldb (byte 8 8) v)) (gx-write8 g (+ a 1) (ldb (byte 8 0) v)))
      (t (gx-write8 g a (ch v 0)) (gx-write8 g (+ a 1) (ch v 1))
         (gx-write8 g (+ a 32) (ch v 2)) (gx-write8 g (+ a 33) (ch v 3)))))
  nil)

(defun copy-source (g x0 y0 h tx ty half)
  "the colour texel (TX, TY) of a texture copy of the H lines from (X0, Y0) takes: its pixel through the
   vertical filter, or with HALF the mean of the four such pixels it halves"
  (declare (type flipper g) (type u32 x0 y0 h tx ty) (type (unsigned-byte 1) half))
  (if (= half 0)
      (filtered g (+ x0 tx) (+ y0 ty) y0 (+ y0 h -1))
      (let ((sum0 0) (sum1 0) (sum2 0) (sum3 0))
        (declare (type u32 sum0 sum1 sum2 sum3))
        (dotimes (k 4)
          (let ((p (filtered g (+ x0 (* 2 tx) (logand k 1)) (+ y0 (* 2 ty) (ash k -1)) y0 (+ y0 h -1))))
            (declare (type u32 p))
            (setq sum0 (+ sum0 (ch p 0)) sum1 (+ sum1 (ch p 1)) sum2 (+ sum2 (ch p 2)) sum3 (+ sum3 (ch p 3)))))
        (rgba (ash sum0 -2) (ash sum1 -2) (ash sum2 -2) (ash sum3 -2)))))

(defun copy-texture (g x0 y0 w h dest stride)
  (declare (type flipper g) (type u32 x0 y0 w h dest stride))
  (let* ((ctl (bp g #x52))
         (fmt (logior (ldb (byte 3 4) ctl) (logand ctl 8)))
         (intensity (ldb (byte 1 15) ctl))
         (depth (if (= (bpf g #x43 0 3) 3) 1 0))
         (half (ldb (byte 1 9) ctl))
         (ow (if (= half 1) (ash w -1) w)) (oh (if (= half 1) (ash h -1) h))
         (bits (copy-bits fmt depth)))
    (declare (type u32 ctl ow oh) (type (unsigned-byte 4) fmt) (type (unsigned-byte 1) intensity depth half)
             (type (unsigned-byte 6) bits))
    (dotimes (ty oh)
      (dotimes (tx ow)
        (let* ((c (copy-source g x0 y0 h tx ty half))
               (z (aref (fl-depth g) (+ (* (min (+ y0 ty) (- +efb-height+ 1)) +efb-width+) (min (+ x0 tx) (- +efb-width+ 1)))))
               (v (copy-texel g fmt intensity depth c z)))
          (declare (type u32 c z v))
          (copy-store-texel g bits dest stride tx ty v)))))
  nil)

;;; ---- a copy the host kept, written back -----------------------------------------------------------
;;; Straight into memory: the host has given up the copy's pages, and keeps no copy past MEM1 nor
;;; of a format COPY-TEXEL-BITS does not describe.

(defun gx-copy-store (ctl dest stride tx ty c)
  "texel (TX, TY) of a texture copy of control word CTL to DEST (STRIDE its rows of tiles in 32-byte
   units), its filtered colour C, stored as the copy would have stored it"
  (declare (type u32 ctl dest stride tx ty c))
  (let* ((fmt (logior (ldb (byte 3 4) ctl) (logand ctl 8))) (bits (copy-bits fmt 0))
         (v (copy-texel-bits fmt (ldb (byte 1 15) ctl) 0 c 0)) (a (copy-texel-at bits dest stride tx ty)))
    (declare (type (unsigned-byte 4) fmt) (type (unsigned-byte 6) bits) (type u32 v a))
    (case bits
      (4 (let ((old (mem-read 8 a)))
           (declare (type u8 old))
           (mem-write 8 a (if (= (logand tx 1) 0)
                              (logior (logand old 15) (ash (logand v 15) 4))
                              (logior (logand old #xF0) (logand v 15))))))
      (8 (mem-write 8 a (logand v 255)))
      (16 (mem-write 16 a (logand v #xFFFF)))
      (t (mem-write 16 a (ldb (byte 16 16) v)) (mem-write 16 (+ a 32) (ldb (byte 16 0) v)))))
  nil)

(defun gx-copy-store-xfb (dest stride x y c0 c1)
  "pixels X and X + 1 (X even) of line Y of a display copy to DEST, of filtered colours C0 and C1"
  (declare (type u32 dest stride x y c0 c1))
  (mem-write 32 (+ dest (* y stride 32) (* 2 x)) (xfb-pair c0 c1))
  nil)

(defun efb-clear (g x0 y0 w h)
  "the rectangle filled with BP 4Fh-51h's colour and depth, as the updates allow"
  (declare (type flipper g) (type u32 x0 y0 w h))
  (let* ((cm (bp g #x41)) (color-on (logbitp 3 cm)) (alpha-on (logbitp 4 cm))
         (z-on (logbitp 4 (bp g #x40)))
         (c (rgba (bpf g #x4F 0 8) (bpf g #x50 8 8) (bpf g #x50 0 8) (bpf g #x4F 8 8)))
         (z (bpf g #x51 0 24)))
    (declare (type u32 cm c z))
    (dotimes (y h)
      (dotimes (x w)
        (when (and (< (+ x0 x) +efb-width+) (< (+ y0 y) +efb-height+))
          (let ((i (+ (* (+ y0 y) +efb-width+) x0 x)))
            (declare (type u32 i))
            (setf (aref (fl-color g) i)
                  (logior (if color-on (logand c #xFFFFFF00) (logand (aref (fl-color g) i) #xFFFFFF00))
                          (if alpha-on (logand c #xFF) (logand (aref (fl-color g) i) #xFF))))
            (when z-on (setf (aref (fl-depth g) i) z)))))))
  nil)

(defun copy-span (g ctl w h dest stride)
  "the bytes from DEST a copy of control word CTL of W x H pixels writes, through its last texel's (a display
   copy's last pair of pixels), as COPY-XFB and COPY-TEXTURE lay them; 0 for one with no pixel"
  (declare (type flipper g) (type u32 ctl w h dest stride))
  (if (logbitp 14 ctl)
      (if (< w 2) 0 (+ (* (- h 1) stride 32) (* 2 (logand w #xFFFFFFFE))))
      (let* ((half (ldb (byte 1 9) ctl))
             (ow (if (= half 1) (ash w -1) w)) (oh (if (= half 1) (ash h -1) h))
             (bits (copy-bits (logior (ldb (byte 3 4) ctl) (logand ctl 8)) (if (= (bpf g #x43 0 3) 3) 1 0))))
        (declare (type u32 half ow oh) (type (unsigned-byte 6) bits))
        ;; the last texel is the one farthest on; a 32-bit one's green and blue sit 32 bytes past it
        (if (or (= ow 0) (= oh 0))
            0
            (+ (- (copy-texel-at bits dest stride (- ow 1) (- oh 1)) dest)
               (case bits (4 1) (8 1) (16 2) (t 34)))))))

(defun gx-copy (g)
  "the copy BP 52h asks for: the host's when it takes it, else here; the memory it covers told to the machine
   (GX-COPIED)"
  (declare (type flipper g))
  (let* ((ctl (bp g #x52))
         (x0 (bpf g #x49 0 10)) (y0 (bpf g #x49 10 10))
         (w (+ (bpf g #x4A 0 10) 1)) (h (+ (bpf g #x4A 10 10) 1))
         (dest (ash (bpf g #x4B 0 24) 5)) (stride (bpf g #x4D 0 10)))
    (declare (type u32 ctl x0 y0 w h dest stride))
    (setf (fl-copies g) (wrap 64 (+ (fl-copies g) 1)))
    (copy-gaps g ctl)
    (gx-copied g dest (copy-span g ctl w h dest stride))
    (when (= (gx-host-copy g) 0)
      (gx-host-sync g)
      (when (and (not (logbitp 14 ctl)) (= (bpf g #x43 0 3) 3)) (gx-host-sync-depth g))
      (if (logbitp 14 ctl) (copy-xfb g x0 y0 w h dest stride) (copy-texture g x0 y0 w h dest stride))
      (when (logbitp 11 ctl) (efb-clear g x0 y0 w h) (gx-host-clear g x0 y0 w h))))
  nil)

;;; ---- the CPU's reads and writes ([LIBOGC] GX_PeekARGB, GX_PokeARGB, GX_PeekZ, GX_PokeZ) --------

(defun gx-peek-color (g x y alpha-read)
  "pixel (X, Y) as the CPU reads it, #xAARRGGBB; ALPHA-READ the pixel engine's mode (0 reads 00,
   1 reads FF, 2 the pixel's)"
  (declare (type flipper g) (type u32 x y) (type (unsigned-byte 2) alpha-read))
  (gx-host-sync g)
  (if (or (>= x +efb-width+) (>= y +efb-height+))
      0
      (let ((c (efb-rgba g x y)))
        (declare (type u32 c))
        (logior (ash (case alpha-read (0 0) (1 255) (t (ch c 3))) 24) (ash c -8)))))

(defun gx-peek-depth (g x y)
  (declare (type flipper g) (type u32 x y))
  (gx-host-sync-depth g)
  (if (or (>= x +efb-width+) (>= y +efb-height+)) 0 (aref (fl-depth g) (+ (* y +efb-width+) x))))

(defun gx-poke-color (g x y argb)
  (declare (type flipper g) (type u32 x y argb))
  (when (and (< x +efb-width+) (< y +efb-height+))
    (gx-host-sync g)
    (setf (aref (fl-color g) (+ (* y +efb-width+) x)) (logior (wrap 32 (ash argb 8)) (ldb (byte 8 24) argb)))
    (gx-host-poked g 0))
  nil)

(defun gx-poke-depth (g x y z)
  (declare (type flipper g) (type u32 x y z))
  (when (and (< x +efb-width+) (< y +efb-height+))
    (gx-host-sync-depth g)
    (setf (aref (fl-depth g) (+ (* y +efb-width+) x)) (logand z #xFFFFFF))
    (gx-host-poked g 1))
  nil)

(defun gx-copy-format (mode)
  "texture format a kept texture copy of MODE is sampled as"
  (declare (type u32 mode))
  (let ((fmt (ldb (byte 4 0) mode)))
    (declare (type (unsigned-byte 4) fmt))
    (if (logbitp 4 mode) fmt (case fmt ((1 7 8 9 10) 1) (t fmt)))))

(defun gx-texture-units (fmt w)
  "rows of tiles in 32-byte units for GX texture format FMT, width W"
  (declare (type (unsigned-byte 4) fmt) (type u32 w))
  (case fmt ((0 1 2 8 9 14) (ash (+ w 7) -3)) (6 (* 2 (ash (+ w 3) -2))) (t (ash (+ w 3) -2))))

(defun gx-texture-bytes (fmt w h)
  "bytes of a GX texture of format FMT, W x H, in whole tiles"
  (declare (type (unsigned-byte 4) fmt) (type u32 w h))
  (case fmt
    ((0 8 14) (* 32 (ash (+ w 7) -3) (ash (+ h 7) -3)))
    ((1 2 9) (* 32 (ash (+ w 7) -3) (ash (+ h 3) -2)))
    (6 (* 64 (ash (+ w 3) -2) (ash (+ h 3) -2)))
    (t (* 32 (ash (+ w 3) -2) (ash (+ h 3) -2)))))

(defun gx-texture-hash (g address bytes tlut fmt)
  "FNV-1a hash of a GX texture's BYTES at ADDRESS and, for an indexed FMT, its TLUT entries"
  (declare (type flipper g) (type u32 address bytes tlut) (type (unsigned-byte 4) fmt))
  (let ((h #xCBF29CE484222325))
    (declare (type u64 h))
    (dotimes (i bytes) (setq h (wrap 64 (* (logxor h (gx-read8 g (+ address i))) #x100000001B3))))
    (when (or (= fmt 8) (= fmt 9) (= fmt 10))
      (dotimes (i (case fmt (8 32) (9 512) (t 2048)))
        (setq h (wrap 64 (* (logxor h (aref (fl-tmem g) (logand (+ (* 512 (ldb (byte 10 0) tlut)) i) #x7FFFF)))
                            #x100000001B3)))))
    h))

(defun gx-copy-mode (g)
  "BP 52h copy mode encoding, or #xFFFFFF00 + reason (1 depth copy, 2 unsupported format)"
  (declare (type flipper g))
  (let* ((bp (fl-bp g)) (ctl (aref bp #x52)) (pf (ldb (byte 3 0) (aref bp #x43)))
         (fmt (logior (ldb (byte 3 4) ctl) (logand ctl 8))) (intensity (ldb (byte 1 15) ctl))
         (common (logior (ash (ldb (byte 2 0) ctl) 7) (if (= pf 1) (ash 1 9) 0))))
    (declare (type u32 ctl common) (type (unsigned-byte 3) pf) (type (unsigned-byte 4) fmt) (type (unsigned-byte 1) intensity))
    (cond ((logbitp 14 ctl) (logior common (ash 1 6)))
          ((= pf 3) (+ #xFFFFFF00 1))
          ((if (= intensity 1) (< fmt 4) (< fmt 11))
           (logior common fmt (ash intensity 4) (ash (ldb (byte 1 9) ctl) 5)))
          (t (+ #xFFFFFF00 2)))))

(defun gx-copy-span (mode w h stride)
  "bytes from destination covered by a copy of MODE, W x H texels/pixels, STRIDE 32-byte units"
  (declare (type u32 mode w h stride))
  (if (logbitp 6 mode)
      (+ (* (- h 1) stride 32) (* 4 (ash w -1)))
      (let* ((bits (case (ldb (byte 4 0) mode) (0 4) ((1 2 7 8 9 10) 8) ((3 4 5) 16) (t 32)))
             (tw (if (<= bits 8) 8 4)) (th (if (= bits 4) 8 4)) (tile (if (= bits 32) 64 32)))
        (declare (type u32 bits tw th tile))
        (+ (* (- (floor (+ h th -1) th) 1) stride 32) (* (floor (+ w tw -1) tw) tile)))))

(defun gx-host-pages-mark (g dest span delta)
  "increment (DELTA 1) or decrement (0) FL-HOST-PAGES refcounts across [DEST, DEST+SPAN)"
  (declare (type flipper g) (type u32 dest span) (type (unsigned-byte 1) delta))
  (when (> span 0)
    (let ((pages (fl-host-pages g))
          (lo (gx-page-idx dest))
          (hi (gx-page-idx (+ dest span -1))))
      (declare (type u32 lo hi))
      (when (and (< lo +host-pages+) (< hi +host-pages+) (<= lo hi))
        (loop for k of-type u32 from lo to hi
              do (setf (aref pages k) (if (= delta 1) (min 255 (+ (aref pages k) 1)) (max 0 (- (aref pages k) 1))))))))
  nil)

(defun gx-wrap-mode (w)
  "GX wrap (0 clamp, 1 repeat, 2 mirror) as canonical core:gfx address-mode"
  (declare (type (unsigned-byte 2) w))
  (case w (1 (gfx-code address-mode repeat)) (2 (gfx-code address-mode mirrored-repeat))
    (t (gfx-code address-mode clamp-to-edge))))

(defmacro with-gx-texmap ((g map address w h fmt &optional tlut) &body body)
  (let ((hi (gensym "HI")) (m (gensym "M")) (bp (gensym "BP")) (img0 (gensym "IMG0")))
    `(let* ((,hi (if (>= ,map 4) #x20 0)) (,m (logand ,map 3)) (,bp (fl-bp ,g))
            (,img0 (aref ,bp (+ #x88 ,hi ,m))) (,address (ash (ldb (byte 24 0) (aref ,bp (+ #x94 ,hi ,m))) 5))
            ,@(when tlut `((,tlut (aref ,bp (+ #x98 ,hi ,m)))))
            (,w (+ (ldb (byte 10 0) ,img0) 1)) (,h (+ (ldb (byte 10 10) ,img0) 1)) (,fmt (ldb (byte 4 20) ,img0)))
       (declare (type u32 ,img0 ,address ,w ,h ,@(when tlut `(,tlut))) (type (unsigned-byte 4) ,fmt))
       ,@body)))
