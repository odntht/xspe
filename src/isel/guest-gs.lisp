;;;; guest-gs.lisp - the PS2 GS shaders in SX, shared by every SX sink (SPIR-V and grv).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The GS shader bodies (transfer, picture, CLUT load, copy, sprite, triangle, line, point, batch, paged)
;;;; and gs-swizzle layout helpers, written purely in SX (src/present/sx.lisp on Vulkan, src/present/sxgrv.lisp
;;;; on raw GPUs). `src/present/gsvk.lisp` loads after this file (src/present/files.cmake).

(defpackage :gsvk
  (:use :cl :core :isa.gs :present)
  (:export #:gsvk-open #:gsvk-open-p #:gsvk-upload-pages #:gsvk-draw #:gsvk-pages-of #:gsvk-drawn #:gsvk-declined
           #:gsvk-page-mark #:gsvk-pages-clear
           #:gsvk-declined-sampling #:gsvk-declined-targets #:gsvk-pages-needed #:gsvk-bands #:gsvk-paged #:gsvk-copied
           #:gsvk-near-p #:gsvk-near-kind-p #:gsvk-page-kind
           #:gsvk-drawn-x0 #:gsvk-drawn-y0 #:gsvk-drawn-x1 #:gsvk-drawn-y1 #:gsvk-drawn-fbp #:gsvk-drawn-fbw
           #:gsvk-drawn-fpsm #:gsvk-drawn-zbp #:gsvk-drawn-zpsm #:gsvk-drawn-z #:gsvk-xfer-begin #:gsvk-xfer-word #:gsvk-xfer-flush
           #:gsvk-xfer-active-p #:gsvk-xfer-pages #:gsvk-picture #:gsvk-picture-hash #:gsvk-picture-hash-later #:gsvk-hashes #:gsvk-hash-take
           #:gsvk-hashes-settle #:gsvk-read #:gsvk-read-older-pages #:gsvk-word #:gsvk-get-span
           #:gsvk-dispatches #:gsvk-clut-load #:gsvk-clut-loads #:gsvk-clut-read #:gsvk-clut-put
           #:gsvk-uploaded-pages #:gsvk-xfer-pixels #:gsvk-xfer-declined #:gsvk-flush #:gsvk-batches #:gsvk-batched
           #:gsvk-batch-why #:gsvk-xfer-dispatches #:gsvk-xfer-chunks
           #:gsvk-xfer-why
           #:gsvk-xfer-shader #:gsvk-picture-shader #:gsvk-clut-shader #:gsvk-copy-shader
           #:gs-sprite-shader #:gs-triangle-shader #:gs-line-shader #:gsvk-batch-shader #:gs-paged-shader
           #:gs-psm-kind #:gs-psm-z #:gs-psm-s #:gs-psm-shift #:gs-psm-mask
           #:+gx-rec-words+ #:+gx-row+ #:+gx-n+ #:+gx-row0+ #:+clut-row+ #:+clut-rows+
           #:+gb-sprite+ #:+gb-triangle+ #:+gb-point+ #:+gb-head+ #:+gb-rec-words+ #:+gb-state-words+
           #:+snap-row+ #:+psm-none+))

(in-package :gsvk)

;;; ---- the shaders' parameters (words of a block; :W and :H are raster.lisp's, set by its dispatch) ----

;; the transfer shader: where its bulk data's words, records and rows start (GSVK-XFER-SHADER)
(define-sx-params (96 :gx-words) :gx-recs :gx-rows)
;; the picture shader: each circuit's DISPFB (base, width, format, the display's corner) and what it reads;
;; the shown field's line (GS-DISPLAY-FIELD) and 1 when a field row is every other line (GS-DISPLAY-HALVES)
(define-sx-params (96 :gp-en1) :gp-en2 :gp-alpha :gp-mmod
                  :gp-bp1 :gp-bw1 :gp-kind1 :gp-z1 :gp-s1 :gp-shift1 :gp-mask1 :gp-c1 :gp-x1 :gp-y1
                  :gp-bp2 :gp-bw2 :gp-kind2 :gp-z2 :gp-s2 :gp-shift2 :gp-mask2 :gp-c2 :gp-x2 :gp-y2
                  :gp-field :gp-halves)
;; the copy of pages (GSVK-COPY-SHADER): the first row, and how many rows past it the copy's lie
(define-sx-params (96 :gk-row) :gk-to)
;; the CLUT load: CSM, the entries' buffer (layout kind, PSMCT16S's block order, the mask of an entry, base,
;; width), CSM2's first pixel, FOUR 1: 16 entries from BASE, else 256; the CLUT row it makes (ROW) and the one
;; it keeps the other entries of (PREV)
(define-sx-params (96 :gc-csm) :gc-kind :gc-s :gc-mask :gc-bp :gc-bw :gc-x :gc-y :gc-four :gc-base :gc-row
                  :gc-prev)
;; a primitive drawn page by page (GS-PAGED-SHADER), in words of its block no other parameter takes: the far
;; corner of its pixels' box (ends excluded; :GD-OX and :GD-OY are the near one) and its kind (+GB-SPRITE+ or
;; +GB-TRIANGLE+)
(define-sx-params (5 :ps-x1) :ps-y1 :ps-kind)

;;; ---- gs-swizzle in SX: the bit interleavings of texfmt.lisp, on ids ------------------------------

(defun sxb (v lo n)
  "(ldb (byte N LO) V) of the i32 id V"
  (declare (type u32 v lo n))
  (sx (logand (lsr v (sx-const lo)) (sx-const (- (ash 1 n) 1)))))

(defun gs-blk32 (bx by)
  (declare (type u32 bx by))
  (sx (logior (sxb bx 0 1) (ash (sxb by 0 1) 1) (ash (sxb bx 1 1) 2) (ash (sxb by 1 1) 3) (ash (sxb bx 2 1) 4))))

(defun gs-blk16 (bx by)
  (declare (type u32 bx by))
  (sx (logior (sxb by 0 1) (ash (sxb bx 0 1) 1) (ash (sxb by 1 1) 2) (ash (sxb bx 1 1) 3) (ash (sxb by 2 1) 4))))

(defun gs-blk16s (bx by)
  (declare (type u32 bx by))
  (sx (logior (sxb by 0 1) (ash (sxb bx 0 1) 1) (ash (sxb by 2 1) 2) (ash (sxb by 1 1) 3) (ash (sxb bx 1 1) 4))))

(defun gs-col32 (x y)
  (declare (type u32 x y))
  (sx (logior (sxb x 0 1) (ash (sxb y 0 1) 1) (ash (sxb x 1 1) 2) (ash (sxb x 2 1) 3) (ash (sxb y 1 1) 4)
              (ash (sxb y 2 1) 5))))

(defun gs-col16 (x y)
  (declare (type u32 x y))
  (sx (logior (sxb x 3 1) (ash (sxb x 0 1) 1) (ash (sxb y 0 1) 2) (ash (sxb x 1 1) 3) (ash (sxb x 2 1) 4)
              (ash (sxb y 1 1) 5) (ash (sxb y 2 1) 6))))

(defun gs-col8 (x y)
  "x 0..15, y 0..15: 4 columns of 16 x 4"
  (declare (type u32 x y))
  (let ((c (sxb y 2 2)) (r (sxb y 0 2)))
    (sx (logior (ash c 6) (ash (sxb x 0 1) 2) (ash (sxb x 1 1) 4)
                (ash (logxor (sxb x 2 1) (ash r -1) (logand c 1)) 5)
                (ash (sxb x 3 1) 1) (ash (logand r 1) 3) (ash r -1)))))

(defun gs-col4 (x y)
  "x 0..31, y 0..15: 4 columns of 32 x 4"
  (declare (type u32 x y))
  (let ((c (sxb y 2 2)) (r (sxb y 0 2)))
    (sx (logior (ash c 7) (ash (sxb x 0 1) 3) (ash (sxb x 1 1) 5)
                (ash (logxor (sxb x 2 1) (ash r -1) (logand c 1)) 6)
                (ash (sxb x 3 1) 1) (ash (sxb x 4 1) 2) (ash (logand r 1) 4) (ash r -1)))))

(defun gs-addr32 (bp bw x y z)
  "the word of pixel (X, Y) of a 32-bit buffer (Z an id, 0 or 1: a Z format) -> an i32 id"
  (declare (type u32 bp bw x y z))
  (let* ((page (sx (+ (* (sxb y 5 6) bw) (sxb x 6 6))))
         (block (sx (logand (logxor (+ bp (* 32 page) (gs-blk32 (sxb x 3 3) (sxb y 3 2))) (* z #x18)) #x3FFF))))
    (sx (+ (* block 64) (gs-col32 (sxb x 0 3) (sxb y 0 3))))))

(defun gs-addr16 (bp bw x y s z)
  "the halfword of pixel (X, Y) of a 16-bit buffer (S: PSMCT16S's block order, Z: a Z format; ids)"
  (declare (type u32 bp bw x y s z))
  (let* ((page (sx (+ (* (sxb y 6 6) bw) (sxb x 6 6))))
         (bx (sxb x 4 2)) (by (sxb y 3 3))
         (blk (sx (if (= s 1) (gs-blk16s bx by) (gs-blk16 bx by))))
         (block (sx (logand (logxor (+ bp (* 32 page) blk) (* z #x18)) #x3FFF))))
    (sx (+ (* block 128) (gs-col16 (sxb x 0 4) (sxb y 0 3))))))

(defun gs-addr8 (bp bw x y)
  "the byte of pixel (X, Y) of an 8-bit buffer"
  (declare (type u32 bp bw x y))
  (let* ((page (sx (+ (* (sxb y 6 6) (ash bw -1)) (sxb x 7 6))))
         (block (sx (logand (+ bp (* 32 page) (gs-blk32 (sxb x 4 3) (sxb y 4 2))) #x3FFF))))
    (sx (+ (* block 256) (gs-col8 (sxb x 0 4) (sxb y 0 4))))))

(defun gs-addr4 (bp bw x y)
  "the nibble of pixel (X, Y) of a 4-bit buffer"
  (declare (type u32 bp bw x y))
  (let* ((page (sx (+ (* (sxb y 7 6) (ash bw -1)) (sxb x 7 6))))
         (block (sx (logand (+ bp (* 32 page) (gs-blk16 (sxb x 5 2) (sxb y 4 3))) #x3FFF))))
    (sx (+ (* block 512) (gs-col4 (sxb x 0 5) (sxb y 0 4))))))

;; A pixel of a buffer is a field of a word: KIND says which layout finds the word (0 the 32-bit one,
;; 1 the 16-bit one, 2 the 8-bit one, 3 the 4-bit one), SHIFT and MASK the field in it for kind 0
;; (PSMCT24's low 24 bits, PSMT8H's and PSMT4HL/HH's top bits); the other kinds take the bit it starts at
;; from the address. GS-PSM-KIND ... give a format's on the CPU side.
(declaim (type u32 *gs-bit*))
(defparameter *gs-bit* 0)    ; GS-PIXEL-WORD's second result: the id of the bit the field starts at

(defun gs-pixel-word (kind z s bp bw x y)
  "the word index of pixel (X, Y) (an id); *GS-BIT* is set to the id of the bit its field starts at"
  (declare (type u32 kind z s bp bw x y))
  (let* ((a32 (gs-addr32 bp bw x y z)) (a16 (gs-addr16 bp bw x y s z))
         (a8 (gs-addr8 bp bw x y)) (a4 (gs-addr4 bp bw x y)))
    (setq *gs-bit* (sx (if (= kind 0) 0 (if (= kind 1) (shl (logand a16 1) 4) (if (= kind 2) (shl (logand a8 3) 3)
                                                                                 (shl (logand a4 7) 2))))))
    (sx (if (= kind 0) a32 (if (= kind 1) (lsr a16 1) (if (= kind 2) (lsr a8 2) (lsr a4 3)))))))

(defun gs-psm-kind (psm)
  "the layout format PSM's word is found by: 0 32-bit, 1 16-bit, 2 8-bit, 3 4-bit"
  (declare (type u8 psm))
  (case psm ((#x02 #x0A #x32 #x3A) 1) (#x13 2) (#x14 3) (t 0)))

;; A PSM the GS does not name (FRAME's six bits, ZBUF's four past #x30, TEX0's, BITBLTBUF's): the reference
;; reads and writes its pixels as the words of PSMCT32's layout (GS-READ-PIXEL's and GS-WRITE-PIXEL's other
;; case), and holds such a depth to 16 bits (GS-PIXEL). GS-STATE says it as d16 in the plain layout, which
;; no Z format has; the pair names it +PSM-NONE+ (one of those PSMs), so that every format a primitive may
;; name has its layout here.
(defconstant +psm-none+ #x3F)

(defun gs-psm-z (psm)
  "1 for the Z formats' layout (their blocks in another order)"
  (declare (type u8 psm))
  (case psm ((#x30 #x31 #x32 #x3A) 1) (t 0)))
(defun gs-psm-s (psm) (declare (type u8 psm)) (if (or (= psm #x0A) (= psm #x3A)) 1 0))

(defun gs-psm-shift (psm)
  "where a pixel of PSM starts in its word, for the 32-bit layout's formats"
  (declare (type u8 psm))
  (case psm ((#x1B #x24) 24) (#x2C 28) (t 0)))

(defun gs-psm-mask (psm)
  "the mask of a pixel of PSM, at bit 0"
  (declare (type u8 psm))
  (case psm ((#x01 #x31) #xFFFFFF) ((#x02 #x0A #x32 #x3A) #xFFFF) ((#x13 #x1B) #xFF) ((#x14 #x24 #x2C) #xF)
    (t #xFFFFFFFF)))

(defun gs-psm-z-of (psm)
  "GS-PSM-Z of the id PSM, an id"
  (declare (type u32 psm))
  (sx (if (or (= psm #x30) (= psm #x31) (= psm #x32) (= psm #x3A)) 1 0)))

(defun gs-psm-shift-of (psm)
  "GS-PSM-SHIFT of the id PSM, an id"
  (declare (type u32 psm))
  (sx (if (or (= psm #x1B) (= psm #x24)) 24 (if (= psm #x2C) 28 0))))

(defun gs-psm-mask-of (psm)
  "GS-PSM-MASK of the id PSM, an id"
  (declare (type u32 psm))
  (sx (if (or (= psm #x01) (= psm #x31)) #xFFFFFF
          (if (or (= psm #x02) (= psm #x0A) (= psm #x32) (= psm #x3A)) #xFFFF
              (if (or (= psm #x13) (= psm #x1B)) #xFF
                  (if (or (= psm #x14) (= psm #x24) (= psm #x2C)) #xF #xFFFFFFFF))))))

(defun gs-word-at (w)
  "the memory's word W (an id): (mem (w mod 1024) (w div 1024))"
  (declare (type u32 w))
  (sx (mem (logand w 1023) (lsr w 10))))

;;; ---- the shaders ---------------------------------------------------------------------------------

(defconstant +gx-rec-words+ 16)  ; a chunk's record: the words below
(defconstant +gx-row+ 64)        ; invocations a row
;; a record's words: the destination's layout kind, Z, S, the field's shift and mask, the bits a pixel, its
;; base and width, the rectangle's corner and width, the chunk's first pixel P0 among the transfer's, the bit
;; of its first word that pixel starts at, its first word (its index among the words, 32-bit), its pixels,
;; and its first row
(defconstant +gx-n+ 14) (defconstant +gx-row0+ 15)

(defun gsvk-xfer-shader ()
  "host to local transfers, queued (GSVK-XFER-FLUSH, XQ-DISPATCH): row GY of the dispatch (of +GX-ROW+
   invocations) belongs to the chunk whose record number is word GY of the rows (:GX-ROWS); invocation K of
   that chunk's rows stores its pixel P0 + K, whose bits start at bit SBIT + K * BITS of the chunk's words"
  (sx-begin)
  (let* ((gx (sx-gid 0)) (gy (sx-gid 1))
         (row (sx (min gy (- (param :h) 1))))
         (rec (sx (+ (param :gx-recs) (* (up (+ (param :gx-rows) row)) (sx-const +gx-rec-words+)))))
         (k (sx (+ (* (- gy (up (+ rec (sx-const +gx-row0+)))) (sx-const +gx-row+)) gx)))
         (bits (sx (up (+ rec 5))))
         (pos (sx (+ (up (+ rec 12)) (* k bits))))
         (wi (sx (+ (param :gx-words) (up (+ rec 13)) (lsr pos 5))))
         (sh (sx (logand pos 31)))
         (w0 (sx (up wi))) (w1 (sx (up (+ wi 1))))
         (mask (sx (up (+ rec 4))))
         ;; a pixel across two words (24 bits); a shift by 32 is not defined: the second word only when needed
         (v (sx (logand (logior (lsr w0 sh) (if (= sh 0) 0 (shl w1 (- 32 sh)))) mask)))
         (i (sx (+ (up (+ rec 11)) k)))
         (tw (sx (up (+ rec 10))))
         (x (sx (logand (+ (up (+ rec 8)) (rem i tw)) 2047)))
         (y (sx (logand (+ (up (+ rec 9)) (truncate i tw)) 2047))))
    (let* ((word (gs-pixel-word (sx (up rec)) (sx (up (+ rec 1))) (sx (up (+ rec 2))) (sx (up (+ rec 6)))
                                (sx (up (+ rec 7))) x y))
           (bit *gs-bit*))
      (let* ((at (sx (+ bit (up (+ rec 3)))))
             (field (sx (shl mask at)))
             (merge (sx-when-begin (sx (and (< gx (sx-const +gx-row+)) (< gy (param :h))
                                            (< k (up (+ rec (sx-const +gx-n+)))))))))
        (sx-mem-and (sx (logand word 1023)) (sx (lsr word 10)) (sx (lognot field)))
        (sx-mem-or (sx (logand word 1023)) (sx (lsr word 10)) (sx (shl v at)))
        (sx-when-end merge))))
  (sx-end))

(defmacro cparam (one k1 k2)
  "the parameter K1 of circuit 1 (ONE true) or K2 of circuit 2, as an id"
  `(sx-param (sx-const (if ,one (sx-param-index ,k1) (sx-param-index ,k2)))))

(defun gs-circuit-color (n x y)
  "circuit N's (1 or 2) pixel (X, Y) as A8B8G8R8 (src/isa/gs/priv.lisp GS-CIRCUIT-PIXEL, GS-COLOR32)"
  (declare (type u8 n) (type u32 x y))
  (let* ((one (= n 1))
         (px (sx (logand (+ (cparam one :gp-x1 :gp-x2) x) 2047)))
         (py (sx (logand (+ (cparam one :gp-y1 :gp-y2) y) 2047))))
    (let* ((word (gs-pixel-word (cparam one :gp-kind1 :gp-kind2) (cparam one :gp-z1 :gp-z2) (cparam one :gp-s1 :gp-s2)
                                (cparam one :gp-bp1 :gp-bp2) (cparam one :gp-bw1 :gp-bw2) px py))
           (bit *gs-bit*))
      (let* ((v (sx (logand (lsr (gs-word-at word) (+ bit (cparam one :gp-shift1 :gp-shift2)))
                            (cparam one :gp-mask1 :gp-mask2))))
             ;; GS-COLOR32: C 1 a 16-bit colour widened, 2 a 24-bit one, 0 as it is
             (c (cparam one :gp-c1 :gp-c2))
             (c16 (sx (logior (shl (logand v 31) 3) (shl (logand (lsr v 5) 31) 11) (shl (logand (lsr v 10) 31) 19)
                              (if (= (logand v #x8000) 0) 0 #x80000000)))))
        (sx (if (= c 1) c16 (if (= c 2) (logand v #xFFFFFF) v)))))))

(defun gsvk-picture-shader ()
  "the picture: pixel (X, Y) of what the display circuits show (GS-DISPLAY-PIXEL), into the output image.
   Line Y reads the circuits' row GS-DISPLAY-ROW: (Y - min(Y, :GP-FIELD)) >> :GP-HALVES"
  (sx-begin)
  (let* ((x (sx-gid 0)) (y (sx-gid 1))
         (row (sx (lsr (- y (min y (param :gp-field))) (param :gp-halves))))
         (c1 (gs-circuit-color 1 x row)) (c2 (gs-circuit-color 2 x row))
         (en1 (sx (/= (param :gp-en1) 0))) (en2 (sx (/= (param :gp-en2) 0)))
         ;; both on: the merge by ALP (MMOD 1) or circuit 1's alpha, doubled and saturated
         (a (sx (min (* 2 (if (/= (param :gp-mmod) 0) (param :gp-alpha) (lsr c1 24))) 255)))
         (mr (sx (truncate (+ (* a (logand c1 255)) (* (- 255 a) (logand c2 255))) 255)))
         (mg (sx (truncate (+ (* a (logand (lsr c1 8) 255)) (* (- 255 a) (logand (lsr c2 8) 255))) 255)))
         (mb (sx (truncate (+ (* a (logand (lsr c1 16) 255)) (* (- 255 a) (logand (lsr c2 16) 255))) 255)))
         (one (sx (if en2 c2 (if en1 c1 0))))
         (both (sx (and en1 en2)))
         (r (sx (if both mr (logand one 255))))
         (g (sx (if both mg (logand (lsr one 8) 255))))
         (b (sx (if both mb (logand (lsr one 16) 255))))
         (merge (sx-when-begin (sx (and (< x (param :w)) (< y (param :h)))))))
    (sx-out-write x y r g b)
    (sx-when-end merge))
  (sx-end))

(defconstant +clut-row+ 1024)   ; the first row of the memory the GS's CLUT buffer is kept in
(defconstant +clut-rows+ 1024)  ; the ring of CLUT rows: rows 1024 to 2047, all the rows past the GS's words

(defun gsvk-clut-shader ()
  "a CLUT load (src/isa/gs/draw.lisp, GS-CLUT-LOAD) into a new CLUT row (:GC-ROW): invocation E makes entry E.
   The load's entry I is entry (:GC-BASE + I) mod 256, I below 16 (:GC-FOUR 1) or 256: it reads that
   entry's pixel, CSM1's 8 x 2 (a 4-bit texture's) or 16 x 16 block (8-bit indices with bits 3 and 4
   exchanged) from (0, 0), or CSM2's row from (:GC-X, :GC-Y). An entry the load does not make is the one of
   the CLUT row before (:GC-PREV), as the GS's CLUT buffer keeps it"
  (sx-begin)
  (let* ((e (sx-gid 0))
         (i (sx (logand (- e (param :gc-base)) 255)))
         (four (sx (= (param :gc-four) 1)))
         (k (sx (logior (logand i #xE7) (shl (logand i 8) 1) (lsr (logand i 16) 1))))
         (csm1 (sx (= (param :gc-csm) 0)))
         (x (sx (if csm1 (if four (logand i 7) (logand k 15)) (+ (param :gc-x) i))))
         (y (sx (if csm1 (if four (lsr i 3) (lsr k 4)) (param :gc-y))))
         (loaded (gs-field-read (sx (param :gc-kind)) (sx-const 0) (sx (param :gc-s)) (sx-const 0) (sx (param :gc-mask))
                                (sx (param :gc-bp)) (sx (param :gc-bw)) x y))
         (kept (sx (mem e (param :gc-prev))))
         (merge (sx-when-begin (sx (< e (param :w))))))
    (sx-mem-write e (sx (param :gc-row)) (sx (if (or (not four) (< i 16)) loaded kept)))
    (sx-when-end merge))
  (sx-end))

;;; ---- drawing: the reference's primitives and pixel pipeline (draw.lisp), with the GPU's floats ----------
;;; HLE semantics (docs/gfx.md, "Exactness"; the maintainer's answer of 2026-12-05): every integer step as
;;; the reference's, its single and double float steps in the GPU's own floats, OpFDiv's 2.5 ULP included,
;;; so a value the reference floors may land one apart. Coverage, texels, tests and blending are integers.
;;; A primitive's parameters are the context's decoded registers (*GD*'s) and the primitive's set-up the CPU
;;; made as the reference makes it (the sprite's sorted corners and coordinates, the triangle's vertex order,
;;; area and top-left edges); the CLUT is the memory's CLUT row. A batch's shader reads them from its records
;;; (GS-PF); a line's, and a banded primitive's, dispatch from its block.

(define-sx-params (8 :gd-fbp) :gd-fbw :gd-fkind :gd-fs :gd-fpsm :gd-fbmsk :gd-zbp :gd-zkind :gd-zs :gd-zpsm
                  :gd-zwrite :gd-zte :gd-ztst :gd-ate :gd-atst :gd-aref :gd-afail :gd-date :gd-datm :gd-abe
                  :gd-ba :gd-bb :gd-bc :gd-bd :gd-bfix :gd-pabe :gd-fba :gd-clamp :gd-dthe :gd-dimx-lo :gd-dimx-hi
                  :gd-fge :gd-fogcol :gd-tme :gd-tfx :gd-tcc :gd-tbp :gd-tbw :gd-tkind :gd-tz :gd-ts :gd-tshift
                  :gd-tmask :gd-tpsm :gd-trow :gd-tw :gd-th :gd-cpsm :gd-csa :gd-wms :gd-wmt :gd-minu :gd-maxu :gd-minv
                  :gd-maxv :gd-ta0 :gd-ta1 :gd-aem :gd-fst :gd-iip :gd-mmag :gd-scx0 :gd-scx1 :gd-scy0 :gd-scy1
                  :gd-scanmsk :gd-ox :gd-oy
                  ;; the primitive: integers, and floats as their bits
                  :pv-x0 :pv-y0 :pv-x1 :pv-y1 :pv-x2 :pv-y2 :pv-z0 :pv-z1 :pv-z2 :pv-c0 :pv-c1 :pv-c2
                  :pv-f0 :pv-f1 :pv-f2 :pv-u0 :pv-u1 :pv-u2 :pv-v0 :pv-v1 :pv-v2
                  :pv-s0 :pv-s1 :pv-s2 :pv-t0 :pv-t1 :pv-t2 :pv-q0 :pv-q1 :pv-q2
                  :pv-tl0 :pv-tl1 :pv-tl2 :pv-area-lo :pv-area-hi :pv-n :pv-cf
                  :pv-fu0 :pv-fu1 :pv-fv0 :pv-fv1 :pv-fdx :pv-fdy :pv-tw16 :pv-th16
                  :pv-crow)  ; the CLUT row it reads (the ring's, GSVK-CLUT-LOAD)

;; A batch (GSVK-FLUSH) draws queued primitives in one dispatch: each one's words are a record of the bulk
;; data (binding 3), its kind, its pixels' box and its state block's number, then its words from :PV-X0 to
;; :PV-CROW; the context's words (:GD-FBP to :GD-SCANMSK) are a state block, stored once a change.
(define-sx-params (8 :gb-n) :gb-base :gb-sbase :gb-ox :gb-oy)
(defconstant +gb-head+ 6)                                     ; kind, x0, y0, x1, y1 (the box, ends excluded), state
(defconstant +gb-rec-words+ (+ +gb-head+ 1 (- (sx-param-index :pv-crow) (sx-param-index :pv-x0))))
(defconstant +gb-state-words+ (+ 1 (- (sx-param-index :gd-scanmsk) (sx-param-index :gd-fbp))))

(declaim (type u32 *gs-rec* *gs-state*))
(defparameter *gs-rec* 0)    ; in a batch's shader: the id of the record's first word (0: a dispatch's block)
(defparameter *gs-state* 0)  ; and of its state block's first word

(defun gs-pf (k)
  "the primitive's parameter word K (an id): the dispatch's block, or in a batch its state block's or its
   record's word (:GD-OX and :GD-OY are not in a record: a batch's shader gives each pixel itself)"
  (declare (type u32 k))
  (cond ((= *gs-rec* 0) (sx-param (sx-const k)))
        ((<= k (sx-param-index :gd-scanmsk))
         (sx (up (+ *gs-state* (sx-const (- k (sx-param-index :gd-fbp)))))))
        (t (sx (up (+ *gs-rec* (sx-const (+ +gb-head+ (- k (sx-param-index :pv-x0))))))))))

(defmacro pf (name) `(gs-pf (sx-param-index ,name)))

(defun gs-field-read (kind z s shift mask bp bw x y)
  "the stored bits of pixel (X, Y) of a buffer read through its layout (all ids)"
  (declare (type u32 kind z s shift mask bp bw x y))
  (let* ((word (gs-pixel-word kind z s bp bw x y)) (bit *gs-bit*))
    (sx (logand (lsr (gs-word-at word) (+ bit shift)) mask))))

(defun gs-field-read-from (kind z s shift mask bp bw x y row)
  "GS-FIELD-READ from the memory's rows ROW on (an id: 0 the GS's words, +SNAP-ROW+ their copy)"
  (declare (type u32 kind z s shift mask bp bw x y row))
  (let* ((word (gs-pixel-word kind z s bp bw x y)) (bit *gs-bit*))
    (sx (logand (lsr (mem (logand word 1023) (+ (lsr word 10) row)) (+ bit shift)) mask))))

(defun gs-field-write (kind z s shift mask bp bw x y v)
  "store V's bits as pixel (X, Y) of a buffer, the word's other bits kept (atomic AND then OR)"
  (declare (type u32 kind z s shift mask bp bw x y v))
  (let* ((word (gs-pixel-word kind z s bp bw x y)) (bit *gs-bit*) (at (sx (+ bit shift)))
         (wx (sx (logand word 1023))) (wy (sx (lsr word 10))))
    (sx-mem-and wx wy (sx (lognot (shl mask at))))
    (sx-mem-or wx wy (sx (shl (logand v mask) at))))
  nil)

(defun gs-expand16 (v)
  "a 16-bit texel or CLUT entry as A8B8G8R8, alpha from TEXA (GS-EXPAND16)"
  (declare (type u32 v))
  (sx (logior (shl (logand v 31) 3) (shl (logand (lsr v 5) 31) 11) (shl (logand (lsr v 10) 31) 19)
              (shl (if (/= (logand v #x8000) 0) (pf :gd-ta1)
                       (if (and (= (pf :gd-aem) 1) (= (logand v #x7FFF) 0)) 0 (pf :gd-ta0)))
                   24))))

(defun gs-clut-color (i)
  "CLUT entry I as A8B8G8R8, from the primitive's CLUT row"
  (declare (type u32 i))
  (let ((e (sx (mem (logand i 255) (pf :pv-crow)))))
    (sx (if (= (pf :gd-cpsm) 0) e (gs-expand16 (sx (logand e #xFFFF)))))))

(defun gs-wrap (c size mode lo hi)
  "texel coordinate C wrapped by CLAMP's mode (GS-WRAP)"
  (declare (type u32 c size mode lo hi))
  (sx (if (= mode 0) (logand c (- size 1))
          (if (= mode 1) (max 0 (min c (- size 1)))
              (if (= mode 2) (max lo (min c hi)) (logior (logand c lo) hi))))))

(defun gs-texel-at (u v)
  "the texel at whole texels (U, V), unwrapped, as A8B8G8R8 (GS-TEXEL-AT, GS-TEXEL)"
  (declare (type u32 u v))
  (let* ((wu (gs-wrap u (pf :gd-tw) (pf :gd-wms) (pf :gd-minu) (pf :gd-maxu)))
         (wv (gs-wrap v (pf :gd-th) (pf :gd-wmt) (pf :gd-minv) (pf :gd-maxv)))
         (raw (gs-field-read-from (pf :gd-tkind) (pf :gd-tz) (pf :gd-ts) (pf :gd-tshift) (pf :gd-tmask) (pf :gd-tbp)
                                  (pf :gd-tbw) wu wv (pf :gd-trow)))
         (psm (pf :gd-tpsm)))
    (sx (if (or (= psm #x00) (= psm #x30)) raw
            (if (or (= psm #x01) (= psm #x31))
                (logior raw (shl (if (and (= (pf :gd-aem) 1) (= raw 0)) 0 (pf :gd-ta0)) 24))
                (if (or (= psm #x02) (= psm #x0A) (= psm #x32) (= psm #x3A)) (gs-expand16 raw)
                    (if (or (= psm #x13) (= psm #x1B)) (gs-clut-color raw)
                        (if (or (= psm #x14) (= psm #x24) (= psm #x2C)) (gs-clut-color (sx (+ (* 16 (pf :gd-csa)) raw)))
                            raw))))))))

(defun gs-bilinear (u v)
  "the texel at (U, V) in sixteenths, filtered as TEX1's LINEAR (GS-BILINEAR)"
  (declare (type u32 u v))
  (let* ((u8 (sx (- u 8))) (v8 (sx (- v 8))) (u0 (sx (ash u8 -4))) (v0 (sx (ash v8 -4)))
         (fu (sx (logand u8 15))) (fv (sx (logand v8 15)))
         (t00 (gs-texel-at u0 v0)) (t10 (gs-texel-at (sx (+ u0 1)) v0))
         (t01 (gs-texel-at u0 (sx (+ v0 1)))) (t11 (gs-texel-at (sx (+ u0 1)) (sx (+ v0 1))))
         (out (sx 0)))
    (dotimes (k 4)
      (let ((sh (sx-const (* 8 k))))
        (setq out (sx (logior out (shl (ash (+ (* (- 16 fu) (- 16 fv) (logand (lsr t00 sh) 255))
                                                (* fu (- 16 fv) (logand (lsr t10 sh) 255))
                                                (* (- 16 fu) fv (logand (lsr t01 sh) 255))
                                                (* fu fv (logand (lsr t11 sh) 255)))
                                             -8)
                                        sh))))))
    out))

(defun gs-shade (color u v)
  "COLOR through the texture at (U, V) in sixteenths and TFX (GS-SHADE)"
  (declare (type u32 color u v))
  (let* ((t32 (sx (if (= (pf :gd-mmag) 1) (gs-bilinear u v) (gs-texel-at (sx (ash u -4)) (sx (ash v -4))))))
         (fr (sx (logand color 255))) (fg (sx (logand (lsr color 8) 255))) (fb (sx (logand (lsr color 16) 255)))
         (fa (sx (lsr color 24)))
         (tr (sx (logand t32 255))) (tg (sx (logand (lsr t32 8) 255))) (tb (sx (logand (lsr t32 16) 255)))
         (ta (sx (lsr t32 24))) (tcc (sx (= (pf :gd-tcc) 1))) (tfx (pf :gd-tfx))
         (m0 (sx (logior (clamp (ash (* fr tr) -7) 0 255) (shl (clamp (ash (* fg tg) -7) 0 255) 8) (shl (clamp (ash (* fb tb) -7) 0 255) 16)
                         (shl (if tcc (clamp (ash (* fa ta) -7) 0 255) fa) 24))))
         (m1 (sx (logior (logand t32 #xFFFFFF) (shl (if tcc ta fa) 24))))
         (h (sx (logior (clamp (+ (ash (* fr tr) -7) fa) 0 255) (shl (clamp (+ (ash (* fg tg) -7) fa) 0 255) 8)
                        (shl (clamp (+ (ash (* fb tb) -7) fa) 0 255) 16))))
         (m2 (sx (logior h (shl (if tcc (clamp (+ ta fa) 0 255) fa) 24))))
         (m3 (sx (logior h (shl (if tcc ta fa) 24)))))
    (sx (if (= (pf :gd-tme) 0) color (if (= tfx 0) m0 (if (= tfx 1) m1 (if (= tfx 2) m2 m3)))))))

(defun gs-blend-chan (src dc sh blend cf dv)
  "one channel (at bit SH of the destination colour DC) of the blend ((A - B) * C >> 7) + D where BLEND (a bool
   id) holds, with the dither value DV added, then clamped or wrapped by COLCLAMP"
  (declare (type u32 src dc sh blend cf dv))
  (let* ((d (sx (logand (lsr dc (sx-const sh)) 255)))
         (sa (sx (if (= (pf :gd-ba) 0) src (if (= (pf :gd-ba) 1) d 0))))
         (sb (sx (if (= (pf :gd-bb) 0) src (if (= (pf :gd-bb) 1) d 0))))
         (sd (sx (if (= (pf :gd-bd) 0) src (if (= (pf :gd-bd) 1) d 0))))
         (v (sx (+ (if blend (+ (ash (* (- sa sb) cf) -7) sd) src) dv))))
    (sx (if (= (pf :gd-clamp) 1) (clamp v 0 255) (logand v 255)))))

(defun gs-pixel-pipeline (x y z color fog cover)
  "the pixel pipeline at pixel (X, Y): depth Z, COLOR after the texture function, FOG; nothing written where
   COVER (a bool id) is false (GS-PIXEL)"
  (declare (type u32 x y z color fog cover))
  (let* ((fpsm (pf :gd-fpsm)) (sixteen (sx (or (= fpsm #x02) (= fpsm #x0A))))
         ;; FRAME's pixel as GS-READ-PIXEL finds it in any format (a Z format's, PSMT8H's ...): the field, a
         ;; 16-bit colour read as one (GS-COLOR32), a 24-bit one with alpha #x80; SIXTEEN: PSMCT16 and
         ;; PSMCT16S, whose colours are written packed, dithered and tested by bit 15
         (fz (gs-psm-z-of fpsm)) (fshift (gs-psm-shift-of fpsm)) (fmask (gs-psm-mask-of fpsm))
         (c16 (sx (or sixteen (= fpsm #x32) (= fpsm #x3A)))) (a24 (sx (or (= fpsm #x01) (= fpsm #x31))))
         (inside (sx (and cover (>= x (pf :gd-scx0)) (<= x (pf :gd-scx1)) (>= y (pf :gd-scy0)) (<= y (pf :gd-scy1))
                          (not (and (= (pf :gd-scanmsk) 2) (= (logand y 1) 0)))
                          (not (and (= (pf :gd-scanmsk) 3) (= (logand y 1) 1))))))
         (ux (sx (logand x 2047))) (uy (sx (logand y 2047)))
         (r0 (sx (logand color 255))) (g0 (sx (logand (lsr color 8) 255))) (b0 (sx (logand (lsr color 16) 255)))
         (a (sx (lsr color 24)))
         (fc (pf :gd-fogcol)) (fge (sx (= (pf :gd-fge) 1)))
         (r (sx (if fge (ash (+ (* fog r0) (* (- 255 fog) (logand fc 255))) -8) r0)))
         (g (sx (if fge (ash (+ (* fog g0) (* (- 255 fog) (logand (lsr fc 8) 255))) -8) g0)))
         (b (sx (if fge (ash (+ (* fog b0) (* (- 255 fog) (logand (lsr fc 16) 255))) -8) b0)))
         ;; the alpha test and AFAIL (0 nothing, 1 FB only, 2 Z only, 3 RGB only)
         (ar (pf :gd-aref)) (atst (pf :gd-atst))
         (apass (sx (or (= (pf :gd-ate) 0)
                        (if (= atst 0) (= 1 0) (if (= atst 1) (= 1 1) (if (= atst 2) (< a ar) (if (= atst 3) (<= a ar)
                         (if (= atst 4) (= a ar) (if (= atst 5) (>= a ar) (if (= atst 6) (> a ar) (/= a ar)))))))))))
         (afail (pf :gd-afail))
         (killed (sx (and (not apass) (= afail 0))))
         (no-z (sx (and (not apass) (or (= afail 1) (= afail 3)))))
         (no-fb (sx (and (not apass) (= afail 2))))
         (rgb-only (sx (and (not apass) (= afail 3))))
         (dst (gs-field-read (pf :gd-fkind) fz (pf :gd-fs) fshift fmask (pf :gd-fbp) (pf :gd-fbw) ux uy))
         ;; the destination alpha test
         (dbit (sx (if sixteen (logand (lsr dst 15) 1) (lsr dst 31))))
         (date-fail (sx (and (= (pf :gd-date) 1) (/= fpsm #x01) (/= dbit (pf :gd-datm)))))
         ;; the depth test: unsigned values, compared as 64-bit ones; a ZBUF PSM the GS does not name holds
         ;; its depth to 16 bits in a word of PSMCT32's layout
         (zpsm (pf :gd-zpsm)) (zz (gs-psm-z-of zpsm))
         (zmask (sx (if (or (= zpsm #x30) (= zpsm (sx-const +psm-none+))) #xFFFFFFFF (if (= zpsm #x31) #xFFFFFF #xFFFF))))
         (zv (sx (if (= zpsm #x30) z (if (= zpsm #x31) (i32 (min (u64 z) (i64 #xFFFFFF))) (i32 (min (u64 z) (i64 #xFFFF)))))))
         (zd (gs-field-read (pf :gd-zkind) zz (pf :gd-zs) (sx 0) zmask (pf :gd-zbp) (pf :gd-fbw) ux uy))
         (ztst (pf :gd-ztst)) (zte (sx (= (pf :gd-zte) 1)))
         (zfail (sx (and zte (or (= ztst 0) (and (= ztst 2) (< (u64 zv) (u64 zd))) (and (= ztst 3) (<= (u64 zv) (u64 zd)))))))
         (alive (sx (and inside (not killed) (not date-fail) (not zfail))))
         (write-z (sx (and alive zte (= (pf :gd-zwrite) 1) (not no-z))))
         (write-fb (sx (and alive (not no-fb))))
         ;; blending: Cv = ((A - B) * C >> 7) + D, with PABE
         (dc (sx (if c16 (logior (shl (logand dst 31) 3) (shl (logand (lsr dst 5) 31) 11) (shl (logand (lsr dst 10) 31) 19)
                                 (if (/= (logand dst #x8000) 0) #x80000000 0))
                     dst)))
         (ad (sx (if a24 #x80 (lsr dc 24))))
         (blend (sx (and (= (pf :gd-abe) 1) (or (= (pf :gd-pabe) 0) (/= (logand a #x80) 0)))))
         (bc (pf :gd-bc)) (cf (sx (if (= bc 0) a (if (= bc 1) ad (pf :gd-bfix)))))
         (dimx (sx (if (< (logand uy 3) 2) (pf :gd-dimx-lo) (pf :gd-dimx-hi))))
         (dv0 (sx (logand (lsr dimx (+ (* 16 (logand uy 1)) (* 4 (logand ux 3)))) 7)))
         (dv (sx (if (and (= (pf :gd-dthe) 1) sixteen) (if (>= dv0 4) (- dv0 8) dv0) 0))))
    (progn
      (let* ((cr (gs-blend-chan r dc 0 blend cf dv)) (cg (gs-blend-chan g dc 8 blend cf dv))
             (cb (gs-blend-chan b dc 16 blend cf dv))
             (oa (sx (if (= (pf :gd-fba) 1) (logior a #x80) a)))
             (out (sx (logior cr (shl cg 8) (shl cb 16) (shl oa 24))))
             (mask (sx (if rgb-only (logior (pf :gd-fbmsk) #xFF000000) (pf :gd-fbmsk))))
             (v16 (sx (logior (lsr cr 3) (shl (lsr cg 3) 5) (shl (lsr cb 3) 10) (shl (lsr oa 7) 15))))
             (m16 (sx (logior (logand (lsr mask 3) 31) (shl (logand (lsr mask 11) 31) 5) (shl (logand (lsr mask 19) 31) 10)
                              (shl (lsr mask 31) 15))))
             (fbv (sx (if sixteen (logior (logand dst m16) (logand v16 (logand (lognot m16) #xFFFF)))
                          (logior (logand dst mask) (logand out (lognot mask))))))
             ;; the field's bits FBMSK lets it write: only those are changed in the word (the same value), so
             ;; another invocation's read of the others (PSMT8H of an alpha kept) never sees them change
             (wm (sx (if sixteen (logand (lognot m16) #xFFFF) (logand fmask (lognot mask)))))
             (zm (sx-when-begin write-z)))
        (gs-field-write (pf :gd-zkind) zz (pf :gd-zs) (sx 0) zmask (pf :gd-zbp) (pf :gd-fbw) ux uy zv)
        (sx-when-end zm)
        (let ((fm (sx-when-begin write-fb)))
          (gs-field-write (pf :gd-fkind) fz (pf :gd-fs) fshift wm (pf :gd-fbp) (pf :gd-fbw) ux uy fbv)
          (sx-when-end fm)))))
  nil)

(defun gs-lerp-color (c0 c1 c2 w1 w2)
  "C0 + W1 (C1 - C0) + W2 (C2 - C0) by channel, floored, saturated (GS-LERP-COLOR); W1 W2 f32 ids"
  (declare (type u32 c0 c1 c2 w1 w2))
  (let ((out (sx 0)))
    (dotimes (k 4)
      (let* ((sh (sx-const (* 8 k)))
             (b0 (sx (f32 (logand (lsr c0 sh) 255))))
             (v (sx (f+ (f+ b0 (f* w1 (f- (f32 (logand (lsr c1 sh) 255)) b0))) (f* w2 (f- (f32 (logand (lsr c2 sh) 255)) b0))))))
        (setq out (sx (logior out (shl (clamp (floor-i32 v) 0 255) sh))))))
    out))

(defun gs-texel-floor (tc)
  "a texel coordinate TC (sixteenths, an f32 id) rounded down, held at 2^30 either way past it, 0 when
   unordered (GS-TEXEL-FLOOR)"
  (declare (type u32 tc))
  (sx (if (f< (fabs tc) (f32 1073741824.0)) (floor-i32 tc)
          (if (f> tc (f32 0)) #x40000000 (if (f< tc (f32 0)) (- #x40000000) 0)))))

(defun gs-texcoord (s q size16)
  "an ST coordinate S / Q as sixteenths of a texel, SIZE16 the texture's size times 16 as a float (GS-TEXCOORD)"
  (declare (type u32 s q size16))
  (gs-texel-floor (sx (if (f= q (f32 0)) (f32 0) (f* (f/ s q) size16)))))

(declaim (type u32 *gf-px* *gf-py* *gf-z* *gf-color* *gf-iu* *gf-iv* *gf-fog* *gf-cover*))
;; a primitive's fragment at a pixel (ids, set by GS-SPRITE-FRAG ...): the pixel, its depth, its colour before
;; the texture function, its texel coordinates in sixteenths, its fog, and whether the primitive covers it
(defparameter *gf-px* 0) (defparameter *gf-py* 0) (defparameter *gf-z* 0) (defparameter *gf-color* 0)
(defparameter *gf-iu* 0) (defparameter *gf-iv* 0) (defparameter *gf-fog* 0) (defparameter *gf-cover* 0)

(defun gs-frag-pipeline ()
  "the fragment through the texture function and the pixel pipeline"
  (gs-pixel-pipeline *gf-px* *gf-py* *gf-z* (gs-shade *gf-color* *gf-iu* *gf-iv*) *gf-fog* *gf-cover*))

(defun gs-sprite-frag (px py inv)
  "the sprite's fragment at pixel (PX, PY), INV (a bool id) false outside its pixels: corners and coordinates
   sorted by the CPU (GS-SPRITE)"
  (declare (type u32 px py inv))
  (let* ((fy (sx (f/ (f32 (- (* py 16) (pf :pv-y0))) (bits-f32 (pf :pv-fdy)))))
         (fv0 (sx (bits-f32 (pf :pv-fv0)))) (tv (sx (f+ fv0 (f* (f- (bits-f32 (pf :pv-fv1)) fv0) fy))))
         (fx (sx (f/ (f32 (- (* px 16) (pf :pv-x0))) (bits-f32 (pf :pv-fdx)))))
         (fu0 (sx (bits-f32 (pf :pv-fu0)))) (tu (sx (f+ fu0 (f* (f- (bits-f32 (pf :pv-fu1)) fu0) fx))))
         (fst (sx (= (pf :gd-fst) 1)))
         (iu (sx (if fst (floor-i32 tu) (sx (gs-texel-floor (sx (f* tu (bits-f32 (pf :pv-tw16)))))))))
         (iv (sx (if fst (floor-i32 tv) (sx (gs-texel-floor (sx (f* tv (bits-f32 (pf :pv-th16))))))))))
    (setq *gf-px* px *gf-py* py *gf-z* (pf :pv-z1) *gf-color* (pf :pv-c1) *gf-iu* iu *gf-iv* iv *gf-fog* (pf :pv-f1)
          *gf-cover* inv))
  nil)

(defun gs-sprite-shader ()
  "a sprite over its pixels from :GD-OX, :GD-OY (GS-SPRITE-FRAG)"
  (sx-begin)
  (let* ((px (sx (+ (pf :gd-ox) (sx-gid 0)))) (py (sx (+ (pf :gd-oy) (sx-gid 1))))
         (inv (sx (and (< (sx-gid 0) (param :w)) (< (sx-gid 1) (param :h))))))
    (gs-sprite-frag px py inv)
    (gs-frag-pipeline))
  (sx-end))

(defun gs-edge (ax ay bx by px py)
  "twice the signed area of (A, B, P) as an i64 (GS-EDGE)"
  (declare (type u32 ax ay bx by px py))
  (sx (- (* (i64 (- bx ax)) (i64 (- py ay))) (* (i64 (- by ay)) (i64 (- px ax))))))

(defun gs-triangle-frag (px py inv)
  "the triangle's fragment at pixel (PX, PY), INV (a bool id) false outside its bounding box: vertices 0, 1,
   2 in the reference's order, its area and top-left edges from the CPU (GS-TRIANGLE)"
  (declare (type u32 px py inv))
  (let* ((sxp (sx (* px 16))) (syp (sx (* py 16)))
         (x0 (pf :pv-x0)) (y0 (pf :pv-y0)) (x1 (pf :pv-x1)) (y1 (pf :pv-y1)) (x2 (pf :pv-x2)) (y2 (pf :pv-y2))
         (e0 (gs-edge x1 y1 x2 y2 sxp syp)) (e1 (gs-edge x2 y2 x0 y0 sxp syp)) (e2 (gs-edge x0 y0 x1 y1 sxp syp))
         (cover (sx (and inv (or (> e0 (i64 0)) (and (= e0 (i64 0)) (= (pf :pv-tl0) 1)))
                         (or (> e1 (i64 0)) (and (= e1 (i64 0)) (= (pf :pv-tl1) 1)))
                         (or (> e2 (i64 0)) (and (= e2 (i64 0)) (= (pf :pv-tl2) 1))))))
         (area (sx (logior (u64 (pf :pv-area-lo)) (shl (i64 (pf :pv-area-hi)) (i64 32)))))
         (fa (sx (f32 area)))
         (w0 (sx (f/ (f32 e0) fa))) (w1 (sx (f/ (f32 e1) fa))) (w2 (sx (f/ (f32 e2) fa)))
         ;; the depth in doubles, from vertex 0's by the other two's differences
         (z0 (sx (f64 (u64 (pf :pv-z0)))))
         (zf (sx (f+ z0 (f/ (f+ (f* (f64 e1) (f- (f64 (u64 (pf :pv-z1))) z0)) (f* (f64 e2) (f- (f64 (u64 (pf :pv-z2))) z0)))
                           (f64 area)))))
         (z (sx (i32 (max (i64 0) (min (i64 #xFFFFFFFF) (floor-i64 zf))))))
         (color (sx (if (= (pf :gd-iip) 1) (gs-lerp-color (pf :pv-c0) (pf :pv-c1) (pf :pv-c2) w1 w2) (pf :pv-cf))))
         (fog (sx (clamp (floor-i32 (f+ (f+ (f* w0 (f32 (pf :pv-f0))) (f* w1 (f32 (pf :pv-f1)))) (f* w2 (f32 (pf :pv-f2)))))
                         0 255)))
         (u (sx (f+ (f+ (f* w0 (f32 (pf :pv-u0))) (f* w1 (f32 (pf :pv-u1)))) (f* w2 (f32 (pf :pv-u2))))))
         (v (sx (f+ (f+ (f* w0 (f32 (pf :pv-v0))) (f* w1 (f32 (pf :pv-v1)))) (f* w2 (f32 (pf :pv-v2))))))
         (s (sx (f+ (f+ (f* w0 (bits-f32 (pf :pv-s0))) (f* w1 (bits-f32 (pf :pv-s1)))) (f* w2 (bits-f32 (pf :pv-s2))))))
         (tt (sx (f+ (f+ (f* w0 (bits-f32 (pf :pv-t0))) (f* w1 (bits-f32 (pf :pv-t1)))) (f* w2 (bits-f32 (pf :pv-t2))))))
         (q (sx (f+ (f+ (f* w0 (bits-f32 (pf :pv-q0))) (f* w1 (bits-f32 (pf :pv-q1)))) (f* w2 (bits-f32 (pf :pv-q2))))))
         (fst (sx (= (pf :gd-fst) 1)))
         (tw16 (sx (bits-f32 (pf :pv-tw16)))) (th16 (sx (bits-f32 (pf :pv-th16))))
         (iu (sx (if fst (floor-i32 u) (gs-texcoord s q tw16))))
         (iv (sx (if fst (floor-i32 v) (gs-texcoord tt q th16)))))
    (setq *gf-px* px *gf-py* py *gf-z* z *gf-color* color *gf-iu* iu *gf-iv* iv *gf-fog* fog *gf-cover* cover))
  nil)

(defun gs-triangle-shader ()
  "a triangle over its bounding box from :GD-OX, :GD-OY (GS-TRIANGLE-FRAG)"
  (sx-begin)
  (let* ((px (sx (+ (pf :gd-ox) (sx-gid 0)))) (py (sx (+ (pf :gd-oy) (sx-gid 1))))
         (inv (sx (and (< (sx-gid 0) (param :w)) (< (sx-gid 1) (param :h))))))
    (gs-triangle-frag px py inv)
    (gs-frag-pipeline))
  (sx-end))

(defun gs-line-shader ()
  "a line: invocation i its step i of :PV-N (GS-LINE); a point: one step of N 0 (vertex 0 alone)"
  (sx-begin)
  (let* ((i (sx-gid 0))
         (inv (sx (and (< i (param :w)) (= (sx-gid 1) 0))))
         (point (sx (= (pf :pv-n) 0)))
         (n (sx (max (pf :pv-n) 1)))
         (x0 (pf :pv-x0)) (y0 (pf :pv-y0)) (x1 (pf :pv-x1)) (y1 (pf :pv-y1))
         (w1 (sx (f/ (f32 i) (f32 n)))) (w0 (sx (f- (f32 1) w1)))
         (px (sx (if point (ash (+ x0 8) -4) (ash (+ x0 (floor-i32 (f* w1 (f32 (- x1 x0)))) 8) -4))))
         (py (sx (if point (ash (+ y0 8) -4) (ash (+ y0 (floor-i32 (f* w1 (f32 (- y1 y0)))) 8) -4))))
         (z0 (sx (f64 (u64 (pf :pv-z0)))))
         (zl (sx (floor-i64 (f+ z0 (f/ (f* (f64 i) (f- (f64 (u64 (pf :pv-z1))) z0)) (f64 n))))))
         (z (sx (if point (pf :pv-z0) (i32 (max (i64 0) (min (i64 #xFFFFFFFF) zl))))))
         (zero (sx (f32 0)))
         (lc (sx (if (= (pf :gd-iip) 1) (gs-lerp-color (pf :pv-c0) (pf :pv-c1) (pf :pv-c1) w1 zero) (pf :pv-c1))))
         (q (sx (f+ (f* w0 (bits-f32 (pf :pv-q0))) (f* w1 (bits-f32 (pf :pv-q1))))))
         (ls (sx (f+ (f* w0 (bits-f32 (pf :pv-s0))) (f* w1 (bits-f32 (pf :pv-s1))))))
         (lt (sx (f+ (f* w0 (bits-f32 (pf :pv-t0))) (f* w1 (bits-f32 (pf :pv-t1))))))
         (tw16 (sx (bits-f32 (pf :pv-tw16)))) (th16 (sx (bits-f32 (pf :pv-th16))))
         (fst (sx (= (pf :gd-fst) 1)))
         (iu (sx (if fst (floor-i32 (f+ (f* w0 (f32 (pf :pv-u0))) (f* w1 (f32 (pf :pv-u1))))) (gs-texcoord ls q tw16))))
         (iv (sx (if fst (floor-i32 (f+ (f* w0 (f32 (pf :pv-v0))) (f* w1 (f32 (pf :pv-v1))))) (gs-texcoord lt q th16))))
         ;; a point shades with vertex 0's U V as they are, whatever FST says
         (color (gs-shade (sx (if point (pf :pv-c0) lc)) (sx (if point (pf :pv-u0) iu)) (sx (if point (pf :pv-v0) iv)))))
    (gs-pixel-pipeline px py z color (sx (if point (pf :pv-f0) (pf :pv-f1))) inv))
  (sx-end))

(defun gs-point-frag (px py inv)
  "the point's fragment at pixel (PX, PY): vertex 0's pixel alone, its U V as they are (GS-LINE's point)"
  (declare (type u32 px py inv))
  (setq *gf-px* px *gf-py* py *gf-z* (pf :pv-z0) *gf-color* (pf :pv-c0) *gf-iu* (pf :pv-u0) *gf-iv* (pf :pv-v0)
        *gf-fog* (pf :pv-f0)
        *gf-cover* (sx (and inv (= px (ash (+ (pf :pv-x0) 8) -4)) (= py (ash (+ (pf :pv-y0) 8) -4)))))
  nil)

(defconstant +gb-sprite+ 0)
(defconstant +gb-triangle+ 1)
(defconstant +gb-point+ 2)

(defun gsvk-batch-shader ()
  "a batch: invocation (x, y) is pixel (:GB-OX + x, :GB-OY + y); it walks the :GB-N records from word :GB-BASE
   of the bulk data in their order, and draws as each one whose box holds its pixel (sprite, triangle or
   point: its fragment, then the texture function and the pixel pipeline), so each pixel gets the
   primitives in the queue's order, as the reference's"
  (sx-begin)
  (let* ((gx (sx-gid 0)) (gy (sx-gid 1))
         (px (sx (+ (param :gb-ox) gx))) (py (sx (+ (param :gb-oy) gy)))
         (inv (sx (and (< gx (param :w)) (< gy (param :h)))))
         (iv (sx-private 0)) (fz (sx-private 0)) (fc (sx-private 0)) (fu (sx-private 0)) (fv (sx-private 0))
         (ff (sx-private 0)) (fk (sx-private 0)))
    (sx-store iv 0 (sx-const 0))
    (sx-loop-enter)
    (let ((i (sx-load 0 iv)))
      (sx-loop-cond (sx (< i (param :gb-n))))
      (let* ((rec (sx (+ (param :gb-base) (* i (sx-const +gb-rec-words+)))))
             (hit (sx (and inv (>= px (up (+ rec 1))) (>= py (up (+ rec 2))) (< px (up (+ rec 3))) (< py (up (+ rec 4))))))
             (kind (sx (up rec))))
        (sx-ctl-if hit)
        (setq *gs-rec* rec
              *gs-state* (sx (+ (param :gb-sbase) (* (up (+ rec 5)) (sx-const +gb-state-words+)))))
        ;; the kind's fragment into the variables, then one pipeline for all kinds
        (sx-ctl-if (sx (= kind (sx-const +gb-sprite+))))
        (gs-sprite-frag px py hit)
        (gb-frag-store fz fc fu fv ff fk)
        (sx-ctl-else)
        (sx-ctl-if (sx (= kind (sx-const +gb-triangle+))))
        (gs-triangle-frag px py hit)
        (gb-frag-store fz fc fu fv ff fk)
        (sx-ctl-else)
        (gs-point-frag px py hit)
        (gb-frag-store fz fc fu fv ff fk)
        (sx-ctl-end)
        (sx-ctl-end)
        (setq *gf-px* px *gf-py* py *gf-z* (sx-load 0 fz) *gf-color* (sx-load 0 fc) *gf-iu* (sx-load 0 fu)
              *gf-iv* (sx-load 0 fv) *gf-fog* (sx-load 0 ff))
        (setq *gf-cover* (sx (/= (sx-load 0 fk) 0)))
        (gs-frag-pipeline)
        (setq *gs-rec* 0 *gs-state* 0)
        (sx-ctl-else)
        (sx-ctl-end))
      (sx-loop-cont)
      (sx-store iv 0 (sx (+ i 1))))
    (sx-loop-exit))
  (sx-end))

(defconstant +snap-row+ 2048)  ; the first row of the copy of pages a primitive samples and writes (GSVK-COPY-PAGES)

(defun gsvk-copy-shader ()
  "rows :GK-ROW to :GK-ROW + :H - 1 of the GS's words (wrapped at 1024) to :GK-TO rows past them, a word an
   invocation"
  (sx-begin)
  (let* ((x (sx-gid 0)) (y (sx-gid 1)) (inv (sx (and (< x (param :w)) (< y (param :h)))))
         (r (sx (logand (+ (param :gk-row) y) 1023))) (m (sx-when-begin inv)))
    (sx-mem-write x (sx (+ r (param :gk-to))) (sx (mem x r)))
    (sx-when-end m))
  (sx-end))

(defun gs-paged-shader ()
  "a primitive whose FRAME and ZBUF have one base, walked page by page: invocation (i, j) takes the page of
   column i and row j of the pages its box (from :GD-OX, :GD-OY to :PS-X1, :PS-Y1) lies on (64 pixels wide,
   64 rows high in the 16-bit formats, else 32), and walks its pixels within the box row by row, as the
   reference walks the primitive's, drawing each (the kind's fragment, the texture function and the pixel
   pipeline). A pixel's colour and depth words lie on its own page, whose words no other page's pixels
   write: each word gets its writes, and each read the words it reads, in the reference's order"
  (sx-begin)
  (let* ((fpsm (pf :gd-fpsm))
         (tall (sx (or (= fpsm #x02) (= fpsm #x0A) (= fpsm #x32) (= fpsm #x3A))))
         (ph (sx (if tall 64 32)))
         (ox (pf :gd-ox)) (oy (pf :gd-oy)) (x1 (sx (param :ps-x1))) (y1 (sx (param :ps-y1)))
         (inv (sx (and (< (sx-gid 0) (param :w)) (< (sx-gid 1) (param :h)))))
         (tx (sx (+ (lsr ox 6) (sx-gid 0)))) (ty (sx (+ (if tall (lsr oy 6) (lsr oy 5)) (sx-gid 1))))
         (xs (sx (max ox (* tx 64)))) (xe (sx (min x1 (* (+ tx 1) 64))))
         (ys (sx (max oy (* ty ph)))) (ye (sx (if inv (min y1 (* (+ ty 1) ph)) ys)))
         (kind (sx (param :ps-kind)))
         (vy (sx-private 0)) (vx (sx-private 0)))
    (sx-store vy 0 ys)
    (sx-loop-enter)
    (let ((y (sx-load 0 vy)))
      (sx-loop-cond (sx (< y ye)))
      (sx-store vx 0 xs)
      (sx-loop-enter)
      (let ((x (sx-load 0 vx)))
        (sx-loop-cond (sx (< x xe)))
        (sx-ctl-if (sx (= kind (sx-const +gb-sprite+))))
        (gs-sprite-frag x y inv)
        (gs-frag-pipeline)
        (sx-ctl-else)
        (gs-triangle-frag x y inv)
        (gs-frag-pipeline)
        (sx-ctl-end)
        (sx-loop-cont)
        (sx-store vx 0 (sx (+ x 1))))
      (sx-loop-exit)
      (sx-loop-cont)
      (sx-store vy 0 (sx (+ y 1))))
    (sx-loop-exit))
  (sx-end))

(defun gb-frag-store (fz fc fu fv ff fk)
  "the fragment's values into the batch shader's variables (FK: the cover, 1 or 0)"
  (declare (type u32 fz fc fu fv ff fk))
  (sx-store fz 0 *gf-z*) (sx-store fc 0 *gf-color*) (sx-store fu 0 *gf-iu*) (sx-store fv 0 *gf-iv*)
  (sx-store ff 0 *gf-fog*) (sx-store fk 0 (sx (if *gf-cover* 1 0)))
  nil)

