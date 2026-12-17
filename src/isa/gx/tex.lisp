;;;; tex.lisp - GX's textures: the eleven formats' tiles and texels, the TLUTs in texture memory, sampling.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A texture map (0-7) is four BP registers ([LIBOGC] gx.c, _gxtex*ids):
;;;; SETMODE0 (80h-83h, A0h-A3h: wrap s bits 0-1, wrap t 2-3, the
;;;; magnification filter bit 4, the minification's 5-7), SETIMAGE0 (88h-8Bh,
;;;; A8h-ABh: width - 1 bits 0-9, height - 1 10-19, format 20-23), SETIMAGE3
;;;; (94h-97h, B4h-B7h: the image's address / 32) and SETTLUT (98h-9Bh,
;;;; B8h-BBh: the TLUT's place in texture memory's upper half, in 512-byte
;;;; units, bits 0-9; its format, IA8 0, RGB565 1, RGB5A3 2, bits 10-11).
;;;;
;;;; The formats, their tiles in reading order, each tile's texels in reading
;;;; order, big-endian ([LIBOGC] GX_GetTexBufferSize for the tiles' sizes;
;;;; [YAGCD] chapter 17 for the texels' fields; devkitPro's gxtexconv, the
;;;; SDK's encoder, for the order of a tile's bytes):
;;;;
;;;;   0 I4      8 x 8, the even column's in the high nibble    i, i, i, i
;;;;   1 I8      8 x 4                                         i, i, i, i
;;;;   2 IA4     8 x 4, alpha in the high nibble
;;;;   3 IA8     4 x 4, alpha in the high byte
;;;;   4 RGB565  4 x 4                                         opaque
;;;;   5 RGB5A3  4 x 4: bit 15 set RGB555 opaque; clear, alpha 3 bits, RGB444
;;;;   6 RGBA8   4 x 4 in 64 bytes: alpha and red pairs, then green and blue
;;;;   8 CI4     8 x 8 indices, 9 CI8 8 x 4, 10 CI14X2 4 x 4 (the low 14 bits)
;;;;  14 CMPR    8 x 8: four 4 x 4 blocks in reading order, each two RGB565
;;;;             colours and sixteen 2-bit indices, a row a byte from its high
;;;;             bits
;;;;
;;;; A channel of n bits becomes 8 by repeating its bits (v * 17 for 4,
;;;; (v << 3) | (v >> 2) for 5): the documents give v / (2^n - 1) of full
;;;; scale, and the repetition is within one of it. An intensity texture's
;;;; alpha is its intensity, which no document gives ([DOLPHIN]
;;;; TextureDecoder_Common.cpp does so). CMPR's third and fourth colours are
;;;; [DOLPHIN]'s, measured on consoles: in a block of four colours 5/8 of the
;;;; nearer stored colour and 3/8 of the other (YAGCD's thirds are within 11
;;;; of it), in a block of three the mean, and the fourth that mean,
;;;; transparent.
;;;;
;;;; Sampling: the coordinate times the size the texture coordinate's SU
;;;; register gives (BP 30h + 2n, 31h + 2n: size - 1, bits 0-15), then the
;;;; nearest texel, or the four around it weighted in 128ths when the
;;;; magnification filter is linear ([DOLPHIN] VideoBackends/Software
;;;; TextureSampler.cpp: the weights' products summed, then >> 14); clamp,
;;;; repeat or mirror. The level of detail is not computed: the base level,
;;;; through the magnification filter (a gap, +gap-lod+).

(in-package :isa.gx)

;;; ---- texture formats (0..14) as core texel formats and derived tile geometry -------------------

(deftexfmt gx-i4 (:code #x18000 :usage (:texture) :codec "GX_I4" :block (8 8 32) :channels (i i i i)
                  :props (:tile (8 8 32))))
(deftexfmt gx-i8 (:code #x18001 :usage (:texture) :channels (i i i i) :props (:tile (8 4 32)))
  (8 (i 8 unorm)))
(deftexfmt gx-ia4 (:code #x18002 :usage (:texture) :channels (i i i a) :props (:tile (8 4 32)))
  (8 (a 4 unorm) (i 4 unorm)))
(deftexfmt gx-ia8 (:code #x18003 :usage (:texture) :channels (i i i a) :props (:tile (4 4 32)))
  (16 (a 8 unorm) (i 8 unorm)))
(deftexfmt gx-rgb565 (:code #x18004 :usage (:texture) :props (:tile (4 4 32)))
  (16 (r 5 unorm) (g 6 unorm) (b 5 unorm)))
(deftexfmt gx-rgb5a3 (:code #x18005 :usage (:texture) :codec "GX_RGB5A3" :block (4 4 32)
                      :props (:tile (4 4 32))))
(deftexfmt gx-rgba8 (:code #x18006 :usage (:texture) :props (:tile (4 4 64)))
  (32 (a 8 unorm) (r 8 unorm) (g 8 unorm) (b 8 unorm)))
(deftexfmt gx-ci4 (:code #x18008 :usage (:texture) :codec "GX_CI4" :block (8 8 32) :channels (i 0 0 1)
                   :props (:tile (8 8 32))))
(deftexfmt gx-ci8 (:code #x18009 :usage (:texture) :channels (i 0 0 1) :props (:tile (8 4 32)))
  (8 (i 8 uint)))
(deftexfmt gx-ci14x2 (:code #x1800A :usage (:texture) :channels (i 0 0 1) :props (:tile (4 4 32)))
  (16 (x 2 uint) (i 14 uint)))
(deftexfmt gx-cmpr (:code #x1800E :usage (:texture) :codec "GX_CMPR" :block (8 8 32)
                    :props (:tile (8 8 32))))

(defmacro define-gx-tex-formats ()
  "derive GX-TEX-TILE-W, GX-TEX-TILE-H and GX-TEX-TILE-BYTES from the DEFTEXFMTs registered here"
  (let ((fs (loop for f in (reverse *texfmts*)
                  when (and (not (tf-host f)) (<= #x18000 (tf-code f) #x1800E) (getf (tf-props f) :tile))
                    collect (cons (- (tf-code f) #x18000) (getf (tf-props f) :tile)))))
    `(progn
       (defun gx-tex-tile-w (fmt)
         "tile width in texels of GX texture format FMT"
         (declare (type (unsigned-byte 4) fmt))
         (case fmt ,@(loop for (id tw) in fs collect `(,id ,tw)) (otherwise 4)))
       (defun gx-tex-tile-h (fmt)
         "tile height in texels of GX texture format FMT"
         (declare (type (unsigned-byte 4) fmt))
         (case fmt ,@(loop for (id tw th) in fs collect `(,id ,th)) (otherwise 4)))
       (defun gx-tex-tile-bytes (fmt)
         "bytes per tile of GX texture format FMT"
         (declare (type (unsigned-byte 4) fmt))
         (case fmt ,@(loop for (id tw th bytes) in fs collect `(,id ,bytes)) (otherwise 32))))))
(define-gx-tex-formats)

(defun gx-texture-units (fmt w)
  "a texture of GX format FMT, W texels wide: its rows of tiles in 32-byte units"
  (declare (type (unsigned-byte 4) fmt) (type u32 w))
  (let ((tw (gx-tex-tile-w fmt)) (tb (gx-tex-tile-bytes fmt)))
    (declare (type u32 tw tb))
    (* (ash tb -5) (floor (+ w tw -1) tw))))

(defun gx-texture-bytes (fmt w h)
  "the bytes of a texture of GX format FMT, W x H, in whole tiles"
  (declare (type (unsigned-byte 4) fmt) (type u32 w h))
  (let ((tw (gx-tex-tile-w fmt)) (th (gx-tex-tile-h fmt)) (tb (gx-tex-tile-bytes fmt)))
    (declare (type u32 tw th tb))
    (* tb (floor (+ w tw -1) tw) (floor (+ h th -1) th))))

(defun gx-wrap-mode (w)
  "GX's wrap (0 clamp, 1 repeat, 2 mirror) as the abstract state's address mode"
  (declare (type (unsigned-byte 2) w))
  (case w (1 (gfx-code address-mode repeat)) (2 (gfx-code address-mode mirrored-repeat))
    (t (gfx-code address-mode clamp-to-edge))))

(defun gx-derive-sampler (g map)
  "texture map MAP's SETMODE0 into G's abstract state sampler 0 (the base level)"
  (declare (type flipper g) (type (unsigned-byte 3) map))
  (let ((mode0 (bp g (+ #x80 (if (>= map 4) #x20 0) (logand map 3)))) (gfx (fl-gfx g)))
    (declare (type u32 mode0) (type gfx gfx))
    (setf (gs sampler 0 address-u) (gx-wrap-mode (ldb (byte 2 0) mode0))
          (gs sampler 0 address-v) (gx-wrap-mode (ldb (byte 2 2) mode0))
          (gs sampler 0 address-w) (gfx-code address-mode clamp-to-edge)
          (gs sampler 0 mag-filter) (if (logbitp 4 mode0) (gfx-code filter linear) (gfx-code filter nearest))
          (gs sampler 0 min-filter) (if (logbitp 4 mode0) (gfx-code filter linear) (gfx-code filter nearest))
          (gs sampler 0 mipmap-mode) (gfx-code mipmap-mode none)
          (gs sampler 0 max-lod) 0.0))
  nil)

(defun rgba (r g b a)
  (declare (type u8 r g b a))
  (logior (ash r 24) (ash g 16) (ash b 8) a))

(defmacro ch (c i) `(ldb (byte 8 (- 24 (* 8 ,i))) ,c))

(defun x5 (v) (declare (type (unsigned-byte 5) v)) (logior (ash v 3) (ash v -2)))
(defun x6 (v) (declare (type (unsigned-byte 6) v)) (logior (ash v 2) (ash v -4)))
(defun x3 (v) (declare (type (unsigned-byte 3) v)) (logior (ash v 5) (ash v 2) (ash v -1)))

(defun rgb565 (v)
  (declare (type u16 v))
  (rgba (x5 (ldb (byte 5 11) v)) (x6 (ldb (byte 6 5) v)) (x5 (ldb (byte 5 0) v)) 255))

(defun rgb5a3 (v)
  (declare (type u16 v))
  (if (logbitp 15 v)
      (rgba (x5 (ldb (byte 5 10) v)) (x5 (ldb (byte 5 5) v)) (x5 (ldb (byte 5 0) v)) 255)
      (rgba (* 17 (ldb (byte 4 8) v)) (* 17 (ldb (byte 4 4) v)) (* 17 (ldb (byte 4 0) v))
            (x3 (ldb (byte 3 12) v)))))

(defun tlut-color (g tlut index)
  "entry INDEX of the TLUT SETTLUT word TLUT names, as #xRRGGBBAA"
  (declare (type flipper g) (type u32 tlut index))
  (let* ((a (logand (+ (* 512 (ldb (byte 10 0) tlut)) (* 2 index)) (- +tmem-size+ 2)))
         (v (logior (ash (aref (fl-tmem g) a) 8) (aref (fl-tmem g) (+ a 1)))))
    (declare (type u32 a) (type u16 v))
    (case (ldb (byte 2 10) tlut)
      (0 (let ((i (ldb (byte 8 0) v))) (rgba i i i (ldb (byte 8 8) v))))
      (1 (rgb565 v))
      (t (rgb5a3 v)))))

(defun tile8x8 (x y w) (declare (type u32 x y w)) (* 32 (+ (* (ash y -3) (ash (+ w 7) -3)) (ash x -3))))
(defun tile8x4 (x y w) (declare (type u32 x y w)) (* 32 (+ (* (ash y -2) (ash (+ w 7) -3)) (ash x -3))))
(defun tile4x4 (x y w) (declare (type u32 x y w)) (* 32 (+ (* (ash y -2) (ash (+ w 3) -2)) (ash x -2))))

(defun cmpr-texel (g base x y w)
  (declare (type flipper g) (type u32 base x y w))
  (let* ((b (+ base (tile8x8 x y w) (* 8 (+ (* 2 (ldb (byte 1 2) y)) (ldb (byte 1 2) x)))))
         (c0 (gx-read16 g b)) (c1 (gx-read16 g (+ b 2)))
         (index (ldb (byte 2 (- 6 (* 2 (logand x 3)))) (gx-read8 g (+ b 4 (logand y 3)))))
         (k0 (rgb565 c0)) (k1 (rgb565 c1)))
    (declare (type u32 b k0 k1) (type u16 c0 c1) (type (unsigned-byte 2) index))
    (case index
      (0 k0)
      (1 k1)
      (t (let ((rgb 0))
           (declare (type u32 rgb))
           (dotimes (i 3)
             (let ((p (ch k0 i)) (q (ch k1 i)))
               (declare (type u8 p q))
               (setq rgb (logior (ash rgb 8)
                                 (cond ((<= c0 c1) (ash (+ p q) -1))
                                       ((= index 2) (ash (+ (* 5 p) (* 3 q)) -3))
                                       (t (ash (+ (* 3 p) (* 5 q)) -3)))))))
           ;; in a block of three colours the fourth is transparent
           (logior (ash rgb 8) (if (and (<= c0 c1) (= index 3)) 0 255)))))))

(defun tex-texel (g fmt base w x y tlut)
  "texel (X, Y) of a texture of format FMT, W texels wide, at BASE, as #xRRGGBBAA"
  (declare (type flipper g) (type (unsigned-byte 4) fmt) (type u32 base w x y tlut))
  (case fmt
    ((0 8) (let* ((b (gx-read8 g (+ base (tile8x8 x y w) (* 4 (logand y 7)) (ash (logand x 7) -1))))
                  (v (if (= (logand x 1) 0) (ash b -4) (logand b 15))))
             (declare (type u8 b v))
             (if (= fmt 8) (tlut-color g tlut v) (let ((i (* 17 v))) (rgba i i i i)))))
    ((1 2 9) (let ((b (gx-read8 g (+ base (tile8x4 x y w) (* 8 (logand y 3)) (logand x 7)))))
               (declare (type u8 b))
               (case fmt
                 (1 (rgba b b b b))
                 (9 (tlut-color g tlut b))
                 (t (let ((i (* 17 (logand b 15)))) (rgba i i i (* 17 (ash b -4))))))))
    ((3 4 5 10) (let ((v (gx-read16 g (+ base (tile4x4 x y w) (* 2 (+ (* 4 (logand y 3)) (logand x 3)))))))
                  (declare (type u16 v))
                  (case fmt
                    (3 (let ((i (ldb (byte 8 0) v))) (rgba i i i (ldb (byte 8 8) v))))
                    (4 (rgb565 v))
                    (5 (rgb5a3 v))
                    (t (tlut-color g tlut (logand v #x3FFF))))))
    (6 (let ((b (+ base (* 2 (tile4x4 x y w)) (* 2 (+ (* 4 (logand y 3)) (logand x 3))))))
         (declare (type u32 b))
         (rgba (gx-read8 g (+ b 1)) (gx-read8 g (+ b 32)) (gx-read8 g (+ b 33)) (gx-read8 g b))))
    (14 (cmpr-texel g base x y w))
    (t (gx-gap g +gap-format+) 0)))

(defun wrap-coord (i n mode)
  "texel coordinate I of a size N, clamped (MODE 0), repeated (1) or mirrored (2)"
  (declare (type (signed-byte 32) i) (type u32 n) (type (unsigned-byte 2) mode))
  (case mode
    (1 (mod i n))
    (2 (let ((k (mod i (* 2 n)))) (if (< k n) k (- (* 2 n) 1 k))))
    (t (cond ((< i 0) 0) ((>= i n) (- n 1)) (t i)))))

(defun gx-map-info (g map)
  "texture map MAP's guest base address, width, height, format and TLUT word"
  (declare (type flipper g) (type (unsigned-byte 3) map))
  (let* ((hi (if (>= map 4) #x20 0)) (m (logand map 3)) (img0 (bp g (+ #x88 hi m))))
    (declare (type u32 hi m img0))
    (values (ash (ldb (byte 24 0) (bp g (+ #x94 hi m))) 5)
            (+ (ldb (byte 10 0) img0) 1) (+ (ldb (byte 10 10) img0) 1)
            (ldb (byte 4 20) img0) (bp g (+ #x98 hi m)))))

(defun tex-sample (g map coord s tc)
  "texture map MAP at the normalized coordinates S TC of texture coordinate COORD, as #xRRGGBBAA"
  (declare (type flipper g) (type (unsigned-byte 3) map coord) (type single-float s tc))
  (multiple-value-bind (base w h fmt tlut) (gx-map-info g map)
    (declare (type u32 base w h tlut) (type (unsigned-byte 4) fmt))
    (let* ((hi (if (>= map 4) #x20 0)) (m (logand map 3))
           (mode0 (bp g (+ #x80 hi m)))
           (u (* s (float (+ (bpf g (+ #x30 (* 2 coord)) 0 16) 1) 1.0)))
           (v (* tc (float (+ (bpf g (+ #x31 (* 2 coord)) 0 16) 1) 1.0)))
           (ws (ldb (byte 2 0) mode0)) (wt (ldb (byte 2 2) mode0)))
      (declare (type u32 hi m mode0) (type single-float u v))
      ;; a texture with levels below its base (SETMODE1's maximum, bits 8-15): the base level alone
      (when (/= (bpf g (+ #x84 hi m) 8 8) 0) (gx-gap g +gap-lod+))
      (if (= (ldb (byte 1 4) mode0) 0)
          (tex-texel g fmt base w (wrap-coord (clamp-s32 (floor u)) w ws) (wrap-coord (clamp-s32 (floor v)) h wt) tlut)
          ;; linear: the four texels around (u - 1/2, v - 1/2), weighted in 128ths
          (let* ((uf (- (* u 128.0) 64.0)) (vf (- (* v 128.0) 64.0))
                 (ui (clamp-s32 (floor uf))) (vi (clamp-s32 (floor vf)))
                 (fu (logand ui 127)) (fv (logand vi 127))
                 (x0 (wrap-coord (ash ui -7) w ws)) (x1 (wrap-coord (+ (ash ui -7) 1) w ws))
                 (y0 (wrap-coord (ash vi -7) h wt)) (y1 (wrap-coord (+ (ash vi -7) 1) h wt))
                 (t00 (tex-texel g fmt base w x0 y0 tlut)) (t10 (tex-texel g fmt base w x1 y0 tlut))
                 (t01 (tex-texel g fmt base w x0 y1 tlut)) (t11 (tex-texel g fmt base w x1 y1 tlut))
                 (out 0))
            (declare (type (signed-byte 32) ui vi) (type (unsigned-byte 7) fu fv)
                     (type u32 x0 x1 y0 y1 t00 t10 t01 t11 out))
            (dotimes (i 4)
              (setq out (wrap 32 (logior (ash out 8)
                                         (ash (+ (* (ch t00 i) (- 128 fu) (- 128 fv)) (* (ch t10 i) fu (- 128 fv))
                                                 (* (ch t01 i) (- 128 fu) fv) (* (ch t11 i) fu fv))
                                              -14)))))
            out)))))
