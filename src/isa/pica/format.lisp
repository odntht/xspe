;;;; format.lisp - the PICA200's formats: textures, colour and depth buffers, the 8x8 tiles they lie in, ETC1.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Textures (TEXUNITn_TYPE, formats 0-13) and render targets (the colour
;;;; formats 0-4 of FB_COLOR_FORMAT and of the display transfers, the depth
;;;; formats of FB_DEPTH_FORMAT) are registered with texfmt.lisp, little
;;;; endian, codes #x17000 and up [SCARLETNX] (texture.c, transfer.c)
;;;; [AZAHAR] (texture_decode.cpp, common/color.h) [3DBREW] *(unverified)*:
;;;;
;;;;   #x17000 + n   texture format n (RGBA8 RGB8 RGB5A1 RGB565 RGBA4 IA8 RG8 I8
;;;;                 A8 IA4 I4 A4 ETC1 ETC1A4)
;;;;   #x17100 + n   colour buffer format n, the transfers' order (RGBA8 RGB8
;;;;                 RGB565 RGB5A1 RGBA4): the colour formats share the
;;;;                 texture formats' words, but number RGB565 and RGB5A1 the
;;;;                 other way
;;;;   #x17200 + n   depth format n (D16, -, D24, D24S8)
;;;;
;;;; I4, A4 (two texels a byte, the first in the low nibble), ETC1 and
;;;; ETC1A4 have codecs no host format has: the presenter decodes them with
;;;; PICA-TEXEL. ETC1 here is not a host's ETC2 either: its 64-bit blocks are
;;;; little-endian words, four 4x4 blocks in an 8x8 tile in Z order, and
;;;; ETC1A4 puts 4-bit alphas before each.
;;;;
;;;; Layout tile8 (gfx.lisp's texture-layout): an image of width W lies in
;;;; 8x8 tiles, the tiles in rows of W / 8 left to right, the tile rows from
;;;; the image's bottom row up; inside a tile the pixels are in Z order (x in
;;;; bits 0 2 4, y in bits 1 3 5). PICA-TILE8-OFFSET gives a pixel's byte
;;;; offset with y counted from the bottom row: the GPU's own coordinate.

(in-package :isa.pica)

;;; ---- textures --------------------------------------------------------------------------------------

(deftexfmt pica-rgba8 (:code #x17000 :usage (:texture :color) :props (:endian :little))
  (32 (r 8 unorm) (g 8 unorm) (b 8 unorm) (a 8 unorm)))
(deftexfmt pica-rgb8 (:code #x17001 :usage (:texture :color) :props (:endian :little))
  (24 (r 8 unorm) (g 8 unorm) (b 8 unorm)))
(deftexfmt pica-rgb5a1 (:code #x17002 :usage (:texture :color) :props (:endian :little))
  (16 (r 5 unorm) (g 5 unorm) (b 5 unorm) (a 1 unorm)))
(deftexfmt pica-rgb565 (:code #x17003 :usage (:texture :color) :props (:endian :little))
  (16 (r 5 unorm) (g 6 unorm) (b 5 unorm)))
(deftexfmt pica-rgba4 (:code #x17004 :usage (:texture :color) :props (:endian :little))
  (16 (r 4 unorm) (g 4 unorm) (b 4 unorm) (a 4 unorm)))
(deftexfmt pica-ia8 (:code #x17005 :usage (:texture) :channels (i i i a) :props (:endian :little))
  (16 (i 8 unorm) (a 8 unorm)))
(deftexfmt pica-rg8 (:code #x17006 :usage (:texture) :channels (r g 0 1) :props (:endian :little))
  (16 (r 8 unorm) (g 8 unorm)))
(deftexfmt pica-i8 (:code #x17007 :usage (:texture) :channels (i i i 1) :props (:endian :little))
  (8 (i 8 unorm)))
(deftexfmt pica-a8 (:code #x17008 :usage (:texture) :channels (0 0 0 a) :props (:endian :little))
  (8 (a 8 unorm)))
(deftexfmt pica-ia4 (:code #x17009 :usage (:texture) :channels (i i i a) :props (:endian :little))
  (8 (i 4 unorm) (a 4 unorm)))
(deftexfmt pica-i4 (:code #x1700A :usage (:texture) :codec "PICA_I4" :block (2 1 1)))
(deftexfmt pica-a4 (:code #x1700B :usage (:texture) :codec "PICA_A4" :block (2 1 1)))
(deftexfmt pica-etc1 (:code #x1700C :usage (:texture) :codec "PICA_ETC1" :block (8 8 32)))
(deftexfmt pica-etc1a4 (:code #x1700D :usage (:texture) :codec "PICA_ETC1A4" :block (8 8 64)))

;;; colour buffers, in the transfers' numbering
(deftexfmt pica-c-rgba8 (:code #x17100 :usage (:color) :props (:endian :little))
  (32 (r 8 unorm) (g 8 unorm) (b 8 unorm) (a 8 unorm)))
(deftexfmt pica-c-rgb8 (:code #x17101 :usage (:color) :props (:endian :little))
  (24 (r 8 unorm) (g 8 unorm) (b 8 unorm)))
(deftexfmt pica-c-rgb565 (:code #x17102 :usage (:color) :props (:endian :little))
  (16 (r 5 unorm) (g 6 unorm) (b 5 unorm)))
(deftexfmt pica-c-rgb5a1 (:code #x17103 :usage (:color) :props (:endian :little))
  (16 (r 5 unorm) (g 5 unorm) (b 5 unorm) (a 1 unorm)))
(deftexfmt pica-c-rgba4 (:code #x17104 :usage (:color) :props (:endian :little))
  (16 (r 4 unorm) (g 4 unorm) (b 4 unorm) (a 4 unorm)))

;;; depth buffers: D16, D24, D24S8 (the stencil the top byte)
(deftexfmt pica-d16 (:code #x17200 :usage (:depth) :channels (d 0 0 1) :props (:endian :little)) (16 (d 16 unorm)))
(deftexfmt pica-d24 (:code #x17202 :usage (:depth) :channels (d 0 0 1) :props (:endian :little)) (24 (d 24 unorm)))
(deftexfmt pica-d24s8 (:code #x17203 :usage (:depth) :channels (d 0 0 1) :props (:endian :little))
  (32 (s 8 uint) (d 24 unorm)))

(defun pica-texture-format (n)
  "the format code of texture format N, 0 for one the hardware does not have"
  (declare (type u32 n))
  (if (< n 14) (+ #x17000 n) 0))

(defun pica-color-format (n)
  "the format code of colour buffer format N (the transfers' numbering), 0 for none"
  (declare (type u32 n))
  (if (< n 5) (+ #x17100 n) 0))

(defun pica-fb-color-format (n)
  "the transfers' number of FB_COLOR_FORMAT's format N (RGB5A1 2 and RGB565 3 the other way round)"
  (declare (type u32 n))
  (case n (2 3) (3 2) (otherwise n)))

(defun pica-depth-format (n)
  "the format code of depth format N, 0 for none (format 1 is not one)"
  (declare (type u32 n))
  (case n (0 #x17200) (2 #x17202) (3 #x17203) (otherwise 0)))

(defun pica-pixel-bytes (n)
  "the bytes of a pixel of colour buffer format N, 0 for none"
  (declare (type u32 n))
  (case n (0 4) (1 3) ((2 3 4) 2) (otherwise 0)))

(defun pica-depth-bytes (n)
  "the bytes of a pixel of depth format N"
  (declare (type u32 n))
  (case n (0 2) (2 3) (3 4) (otherwise 0)))

;;; ---- the 8x8 tiles -------------------------------------------------------------------------------

(defun pica-morton8 (x y)
  "the Z-order index of (X, Y) inside an 8x8 tile: x in bits 0 2 4, y in bits 1 3 5 (VideoCore::MortonInterleave)"
  (declare (type u32 x y))
  (logior (ldb (byte 1 0) x) (ash (ldb (byte 1 1) x) 2) (ash (ldb (byte 1 2) x) 4)
          (ash (ldb (byte 1 0) y) 1) (ash (ldb (byte 1 1) y) 3) (ash (ldb (byte 1 2) y) 5)))

(defun pica-tile8-offset (x y width bpp)
  "the byte offset of pixel (X, Y) of an image WIDTH pixels wide in 8x8 tiles, BPP bytes a pixel (Y the tiles'
   own row order) [SCARLETNX] (snx_ctr_morton_offset)"
  (declare (type u32 x y width bpp))
  (wrap 32 (+ (* bpp (+ (pica-morton8 (logand x 7) (logand y 7)) (* 8 (logand x (lognot 7)))))
              (* (logand y (lognot 7)) width bpp))))

;;; ---- pixels as #xAABBGGRR -----------------------------------------------------------------------

(defun pica-c4to8 (v) (declare (type u32 v)) (logior (ash (ldb (byte 4 0) v) 4) (ldb (byte 4 0) v)))
;; a 5-bit channel widened to 8 bits as the colour buffer reads it, and an 8-bit one narrowed to 5 as it is
;; written: declared once (common/color.h) [SCARLETNX]; the blend matcher (src/isel/pica.lisp) reads them
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *pica-c5to8-expr* '(logior (ash v 3) (ash v -2)) "a 5-bit V to 8 bits")
  (defparameter *pica-c8to5-expr* '(ash v -3) "an 8-bit V to 5 bits")
  (defparameter *pica-c1to8-expr* '(* 255 v) "a 1-bit alpha V to 8 bits")
  (defparameter *pica-c8to1-expr* '(ash v -7) "an 8-bit alpha V to 1 bit")
  (defun pica-c1to8-form (v) `(let ((v ,v)) ,*pica-c1to8-expr*))
  (defun pica-c8to1-form (v) `(let ((v ,v)) ,*pica-c8to1-expr*))
  (defun pica-c5to8-form (v) `(let ((v ,v)) ,*pica-c5to8-expr*))
  (defun pica-c8to5-form (v) `(let ((v ,v)) ,*pica-c8to5-expr*)))
(defmacro define-pica-c5 ()
  `(progn
     (defun pica-c5to8 (v) (declare (type u32 v)) (let ((v (ldb (byte 5 0) v))) (declare (type u32 v)) ,*pica-c5to8-expr*))
     (defun pica-c8to5 (v) (declare (type u32 v)) (let ((v (ldb (byte 8 0) v))) (declare (type u32 v)) ,*pica-c8to5-expr*))
     (defun pica-c1to8 (v) (declare (type u32 v)) (let ((v (ldb (byte 1 0) v))) (declare (type u32 v)) ,*pica-c1to8-expr*))
     (defun pica-c8to1 (v) (declare (type u32 v)) (let ((v (ldb (byte 8 0) v))) (declare (type u32 v)) ,*pica-c8to1-expr*))))
(define-pica-c5)
(defun pica-c6to8 (v) (declare (type u32 v)) (logior (ash (ldb (byte 6 0) v) 2) (ldb (byte 2 4) v)))

(defun pica-rgba (r g b a)
  "the colour of channels R G B A (0-255) as #xAABBGGRR"
  (declare (type u32 r g b a))
  (logior (ldb (byte 8 0) r) (ash (ldb (byte 8 0) g) 8) (ash (ldb (byte 8 0) b) 16) (ash (ldb (byte 8 0) a) 24)))

(defun pica-pixel-decode (n v)
  "a pixel of colour buffer format N (its bytes as a little-endian value V) as #xAABBGGRR (common/color.h)"
  (declare (type u32 n v))
  (case n
    (0 (pica-rgba (ldb (byte 8 24) v) (ldb (byte 8 16) v) (ldb (byte 8 8) v) (ldb (byte 8 0) v)))
    (1 (pica-rgba (ldb (byte 8 16) v) (ldb (byte 8 8) v) (ldb (byte 8 0) v) 255))
    (2 (pica-rgba (pica-c5to8 (ldb (byte 5 11) v)) (pica-c6to8 (ldb (byte 6 5) v)) (pica-c5to8 (ldb (byte 5 0) v)) 255))
    (3 (pica-rgba (pica-c5to8 (ldb (byte 5 11) v)) (pica-c5to8 (ldb (byte 5 6) v)) (pica-c5to8 (ldb (byte 5 1) v))
                  (pica-c1to8 (ldb (byte 1 0) v))))
    (4 (pica-rgba (pica-c4to8 (ldb (byte 4 12) v)) (pica-c4to8 (ldb (byte 4 8) v)) (pica-c4to8 (ldb (byte 4 4) v))
                  (pica-c4to8 (ldb (byte 4 0) v))))
    (otherwise 0)))

(defun pica-pixel-encode (n c)
  "the colour C (#xAABBGGRR) as a pixel of colour buffer format N: its bytes as a little-endian value"
  (declare (type u32 n c))
  (let ((r (ldb (byte 8 0) c)) (g (ldb (byte 8 8) c)) (b (ldb (byte 8 16) c)) (a (ldb (byte 8 24) c)))
    (case n
      (0 (logior (ash r 24) (ash g 16) (ash b 8) a))
      (1 (logior (ash r 16) (ash g 8) b))
      (2 (logior (ash (ash r -3) 11) (ash (ash g -2) 5) (ash b -3)))
      (3 (logior (ash (pica-c8to5 r) 11) (ash (pica-c8to5 g) 6) (ash (pica-c8to5 b) 1) (pica-c8to1 a)))
      (4 (logior (ash (ash r -4) 12) (ash (ash g -4) 8) (ash (ash b -4) 4) (ash a -4)))
      (otherwise 0))))

;;; ---- textures' texels -----------------------------------------------------------------------------

(defun pica-tile-bytes (n)
  "the bytes of an 8x8 tile of texture format N, 0 for none"
  (declare (type u32 n))
  (case n (0 256) (1 192) ((2 3 4 5 6) 128) ((7 8 9) 64) ((10 11) 32) (12 32) (13 64) (otherwise 0)))

(defun pica-read-bytes (pa n)
  "N (1-4) bytes at physical PA as a little-endian value"
  (declare (type u32 pa) (type (unsigned-byte 3) n))
  (let ((v 0))
    (declare (type u32 v))
    (dotimes (i n)
      (let ((a (wrap 32 (+ pa i))))
        (setq v (logior v (ash (ldb (byte 8 (* 8 (logand a 3))) (pica-read32 (logand a (lognot 3)))) (* 8 i))))))
    v))

(defun pica-write-bytes (pa n v)
  "the N (1-4) low bytes of V at physical PA, little-endian"
  (declare (type u32 pa n v))
  (if (and (= n 4) (= (logand pa 3) 0))
      (pica-write32 pa v)
      (dotimes (i n)
        (let* ((a (wrap 32 (+ pa i))) (word (logand a (lognot 3))) (shift (* 8 (logand a 3)))
               (w (pica-read32 word)) (b (logand (ash v (- (* 8 i))) #xFF)))
          (declare (type u32 a word shift w b))
          (pica-write32 word (logior (logand w (lognot (ash #xFF shift))) (ash b shift))))))
  nil)

(defun pica-etc1 (hi lo x y)
  "texel (X, Y) of a 4x4 ETC1 block whose 64-bit word is HI:LO, as #x00BBGGRR [SCARLETNX] (snx_ctr_etc1, from
   Azahar's etc1.cpp)"
  (declare (type u32 hi lo x y))
  (let* ((texel (+ (* 4 x) y))
         (flip (ldb (byte 1 0) hi)) (diff (ldb (byte 1 1) hi))
         (u (if (= flip 1) y x))                ; the half's coordinate
         (second (if (>= u 2) 1 0))
         (table (if (= second 0) (ldb (byte 3 5) hi) (ldb (byte 3 2) hi)))
         (small (case table (0 2) (1 5) (2 9) (3 13) (4 18) (5 24) (6 33) (otherwise 47)))
         (large (case table (0 8) (1 17) (2 29) (3 42) (4 60) (5 80) (6 106) (otherwise 183)))
         (m (if (= (ldb (byte 1 texel) lo) 1) large small))
         (modifier (if (= (ldb (byte 1 (+ 16 texel)) lo) 1) (- m) m))
         (out 0))
    (declare (type u32 out) (type s32 modifier))
    (dotimes (i 3)
      (let* ((at (- 27 (* 8 i)))               ; bit 59 - 8i of the 64-bit word, in HI
             (c (if (= diff 1)
                    (let* ((base (ldb (byte 5 at) hi)) (d (ldb (byte 3 (- at 3)) hi))
                           (sum (if (= second 1) (+ base (if (>= d 4) (- d 8) d)) base)))
                      ;; the reference's c5to8 of the sum's low byte, out of range sums included
                      (let ((s8 (ldb (byte 8 0) sum))) (ldb (byte 8 0) (logior (ash s8 3) (ash s8 -2)))))
                    (pica-c4to8 (ldb (byte 4 (- 28 (* 8 i) (* 4 second))) hi))))
             (v (+ c modifier)))
        (declare (type s32 v))
        (setq out (logior out (ash (if (< v 0) 0 (if (> v 255) 255 v)) (* 8 i))))))
    out))

(defun pica-texel (address width n x y)
  "texel (X, Y) (Y from the tiles' first row, the image's bottom) of the texture of format N, WIDTH texels
   wide, at physical ADDRESS, as #xAABBGGRR [SCARLETNX] (snx_ctr_texel)"
  (declare (type u32 address width n x y))
  (let* ((tile (pica-tile-bytes n))
         (base (wrap 32 (+ address (* (floor y 8) tile (floor width 8)) (* (floor x 8) tile))))
         (fx (logand x 7)) (fy (logand y 7)))
    (cond
      ((= tile 0) 0)
      ((or (= n 12) (= n 13))
       (let* ((size (if (= n 13) 16 8)) (sub (+ (floor fx 4) (* 2 (floor fy 4))))
              (at (wrap 32 (+ base (* sub size)))) (bx (logand fx 3)) (by (logand fy 3))
              (alpha (if (= n 13)
                         (let ((k (* 4 (+ (* bx 4) by))))
                           (pica-c4to8 (if (< k 32) (ldb (byte 4 k) (pica-read32 at))
                                           (ldb (byte 4 (- k 32)) (pica-read32 (+ at 4))))))
                         255))
              (word (if (= n 13) (wrap 32 (+ at 8)) at)))
         (logior (pica-etc1 (pica-read32 (+ word 4)) (pica-read32 word) bx by) (ash alpha 24))))
      (t
       (let ((index (pica-morton8 fx fy)))
         (case n
           (0 (pica-pixel-decode 0 (pica-read-bytes (+ base (* 4 index)) 4)))
           (1 (pica-pixel-decode 1 (pica-read-bytes (+ base (* 3 index)) 3)))
           (2 (pica-pixel-decode 3 (pica-read-bytes (+ base (* 2 index)) 2)))
           (3 (pica-pixel-decode 2 (pica-read-bytes (+ base (* 2 index)) 2)))
           (4 (pica-pixel-decode 4 (pica-read-bytes (+ base (* 2 index)) 2)))
           (5 (let ((v (pica-read-bytes (+ base (* 2 index)) 2)))
                (pica-rgba (ldb (byte 8 8) v) (ldb (byte 8 8) v) (ldb (byte 8 8) v) (ldb (byte 8 0) v))))
           (6 (let ((v (pica-read-bytes (+ base (* 2 index)) 2))) (pica-rgba (ldb (byte 8 8) v) (ldb (byte 8 0) v) 0 255)))
           (7 (let ((v (pica-read-bytes (+ base index) 1))) (pica-rgba v v v 255)))
           (8 (pica-rgba 0 0 0 (pica-read-bytes (+ base index) 1)))
           (9 (let ((v (pica-read-bytes (+ base index) 1)))
                (let ((i (pica-c4to8 (ldb (byte 4 4) v)))) (pica-rgba i i i (pica-c4to8 (ldb (byte 4 0) v))))))
           (10 (let* ((v (pica-read-bytes (+ base (floor index 2)) 1))
                      (i (pica-c4to8 (if (= (logand index 1) 1) (ldb (byte 4 4) v) (ldb (byte 4 0) v)))))
                 (pica-rgba i i i 255)))
           (otherwise
            (let ((v (pica-read-bytes (+ base (floor index 2)) 1)))
              (pica-rgba 0 0 0 (pica-c4to8 (if (= (logand index 1) 1) (ldb (byte 4 4) v) (ldb (byte 4 0) v))))))))))))

;;; ---- surface and mip layout helpers ---------------------------------------------------------------

(defun pica-depth-bits (n)
  "the depth bits of PICA depth format N"
  (declare (type u32 n))
  (if (= n 0) 16 24))

(defun pica-surface-bpp (n depth-p)
  "the bytes per pixel of PICA colour (DEPTH-P 0) or depth (DEPTH-P 1) format N, 0 for none"
  (declare (type u32 n) (type u8 depth-p))
  (if (= depth-p 1) (pica-depth-bytes n) (pica-pixel-bytes n)))

(defun pica-depth-fill (address n)
  "the first pixel of the depth buffer at ADDRESS (depth format N) -> depth (bits of an f32) and stencil << 32"
  (declare (type u32 address n))
  (let* ((bytes (pica-depth-bytes n)) (v (if (= bytes 0) 0 (pica-read-bytes address bytes)))
         (d (case n
              (0 (/ (float (ldb (byte 16 0) v) 1.0) 65535.0))
              (otherwise (/ (float (ldb (byte 24 0) v) 1.0) 16777215.0)))))
    (declare (type u32 bytes v) (type single-float d))
    (logior (f32-bits d) (ash (if (= n 3) (ldb (byte 8 24) v) 0) 32))))

(defun pica-texture-bytes (n w h)
  "the bytes of a W x H PICA texture of format N"
  (declare (type u32 n w h))
  (* (pica-tile-bytes n) (floor w 8) (floor h 8)))

(defun pica-texture-levels (w h levels)
  "the levels of a W x H texture that LEVELS asks for and that are 8 x 8 or larger (a level is at least a tile)"
  (declare (type u32 w h levels))
  (let ((n 1))
    (declare (type u32 n))
    (loop (when (or (>= n levels) (< (ash w (- n)) 8) (< (ash h (- n)) 8)) (return))
          (setq n (+ n 1)))
    n))

(defun pica-level-offset (n w h k)
  "the byte offset of level K of a W x H texture of format N: the levels one after another, each half the last's width and height [3DBREW] \"GPU/Internal Registers\" (TEXUNITn_ADDR1 is level 0's) *(unverified)*"
  (declare (type u32 n w h k))
  (let ((at 0))
    (declare (type u32 at))
    (dotimes (i k at) (setq at (+ at (pica-texture-bytes n (ash w (- i)) (ash h (- i))))))))
