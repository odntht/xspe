;;;; layout.lisp - where the PS Vita GPU's textures and surfaces put an element: swizzled, tiled, mip levels, cube faces.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; An element is a texel, or a 4 x 4 block of a block-compressed format.
;;;;
;;;;   swizzled (morton-yx)  element (x, y) of a level of 2^lw x 2^lh elements is at
;;;;                         the Z-order index of x and y below 2^k, k = min(lw, lh), y in
;;;;                         bit 0 and x in bit 1, the larger side's bits above k after them
;;;;   tiled (tile32)        32 x 32 tiles of 1024 elements, each tile's in rows, the
;;;;                         tiles in rows of TILES-X
;;;;
;;;; [SCARLETNX src/vita/gpu/swizzle.glsl, which its tests check against
;;;; Vita3K's renderer/src/texture/format.cpp]. Each layout is written once,
;;;; as an integer form (DEFINE-GXM-LAYOUT): it is a Lisp function here, and
;;;; the presenter's compute shader is made from the same form
;;;; (src/isel/gxmvktx.lisp: *GXM-LAYOUT-FORMS* as SX expressions,
;;;; src/present/sx.lisp), so the GPU lays texels out as this description
;;;; says; no texture layout is done on the CPU. The forms use + - * logand
;;;; logior logxor, (ash x literal), let, and (shl x n) (lsr x n) for shifts
;;;; by a variable.
;;;;
;;;; Mip levels follow each other from the texture's data, each taking its
;;;; size rounded up to powers of two and to its layout's alignment (rows 8
;;;; texels wide for linear textures, 32 x 32 for tiled ones, a block for a
;;;; compressed format), a single linear level its own size; a cube texture's
;;;; faces follow each other, each with its whole chain, aligned to 4 bytes,
;;;; or to 2 KiB once the texture is large enough for its texel size
;;;; [SCARLETNX src/vita/gpu/render.c, texture_levels and cube_face_stride,
;;;; after Vita3K's renderer/src/texture/cache.cpp].

(in-package :isa.gxm)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *gxm-layout-forms* nil "((name params form) ...): the layouts as integer forms, for the presenter"))

(defmacro define-gxm-layout (name params form)
  "NAME: a function of the u32 PARAMS whose value is FORM; FORM kept for the presenter's shaders"
  `(progn
     (eval-when (:compile-toplevel :load-toplevel :execute)
       (setq *gxm-layout-forms* (append (remove ',name *gxm-layout-forms* :key #'car)
                                        (list '(,name ,params ,form)))))
     (defun ,name ,params
       (declare (type u32 ,@params))
       (macrolet ((shl (x n) `(wrap 32 (ash ,x ,n)))
                  (lsr (x n) `(ash ,x (- ,n))))
         (wrap 32 ,form)))))

;; the low 16 bits of V spread to the even bits
(define-gxm-layout gxm-part1by1 (v)
  (let ((v1 (logand v #xFFFF)))
    (let ((v2 (logand (logxor v1 (ash v1 8)) #x00FF00FF)))
      (let ((v3 (logand (logxor v2 (ash v2 4)) #x0F0F0F0F)))
        (let ((v4 (logand (logxor v3 (ash v3 2)) #x33333333)))
          (logand (logxor v4 (ash v4 1)) #x55555555))))))

(define-gxm-layout gxm-morton-yx (x y k)
  (logior (shl (logior (lsr x k) (lsr y k)) (+ k k))
          (logior (ash (gxm-part1by1 (logand x (- (shl 1 k) 1))) 1)
                  (gxm-part1by1 (logand y (- (shl 1 k) 1))))))

(define-gxm-layout gxm-tile32 (x y tiles-x)
  (logior (ash (+ (ash x -5) (* tiles-x (ash y -5))) 10)
          (logior (logand x 31) (ash (logand y 31) 5))))

(defun gxm-pow2 (v)
  "V rounded up to a power of two"
  (declare (type u32 v))
  (let ((p 1)) (declare (type u32 p)) (loop while (< p v) do (setq p (* p 2))) p))

(defun gxm-log2 (v)
  "the log2 of V, rounded up"
  (declare (type u32 v))
  (let ((k 0)) (declare (type u32 k)) (loop while (< (ash 1 k) v) do (setq k (+ k 1))) k))

(defun gxm-swizzle-index (x y w h)
  "the element index of (X, Y) in a swizzled level of W x H elements (padded to powers of two)"
  (declare (type u32 x y w h))
  (gxm-morton-yx x y (min (gxm-log2 w) (gxm-log2 h))))

(defun gxm-tiled-index (x y w)
  "the element index of (X, Y) in a tiled level W elements wide"
  (declare (type u32 x y w))
  (gxm-tile32 x y (floor (+ w 31) 32)))

;;; ---- levels and faces ----------------------------------------------------------------------------------
;;; TYPE is SceGxmTextureType >> 29: 0 swizzled, 2 cube, 3 linear, 4 tiled, 5 swizzled of any size,
;;; 6 linear strided, 7 cube of any size. BYTES an element's, BLOCK its side in texels.

(defun gxm-round-up (v a) (declare (type u32 v a)) (* a (floor (+ v a -1) a)))

(defun gxm-texture-levels (type width height levels)
  "the levels a texture has: LEVELS, at most down to a texel on its smaller side"
  (declare (type u32 type width height levels))
  (if (= type 6)
      1
      (let ((fit 0) (s (min width height)))
        (declare (type u32 fit s))
        (loop while (/= (ash s (- fit)) 0) do (setq fit (+ fit 1)))
        (max 1 (min levels fit 13)))))

(defun gxm-align-w (type block)
  (declare (type u32 type block))
  (case type (3 (max 8 block)) (4 32) (otherwise block)))

(defun gxm-align-h (type block)
  (declare (type u32 type block))
  (if (= type 4) 32 block))

(defun gxm-level-offset (type tight width height bytes block level)
  "the byte offset of level LEVEL from the texture's data; TIGHT 1: a single linear level of its own
   size, not a power of two"
  (declare (type u32 type tight width height bytes block level))
  (let ((off 0) (aw (gxm-align-w type block)) (ah (gxm-align-h type block))
        (lw (if (= tight 1) width (gxm-pow2 width))) (lh (if (= tight 1) height (gxm-pow2 height))))
    (declare (type u32 off aw ah lw lh))
    (dotimes (i level)
      (setq off (+ off (* (floor (gxm-round-up lw aw) block) (floor (gxm-round-up lh ah) block) bytes))
            lw (max 1 (floor lw 2)) lh (max 1 (floor lh 2))))
    off))

(defun gxm-level-stride (type stride width bytes block level)
  "the bytes from one row of elements of level LEVEL to the next in guest memory: a linear level's rows
   (STRIDE a strided texture's); a packed row's for the other layouts"
  (declare (type u32 type stride width bytes block level))
  (let ((w (max 1 (ash width (- level)))))
    (declare (type u32 w))
    (case type
      (6 stride)
      (3 (* (floor (gxm-round-up w (gxm-align-w 3 block)) block) bytes))
      (otherwise (* (floor (+ w block -1) block) bytes)))))

(defun gxm-level-bytes (type stride width height bytes block level)
  "the bytes level LEVEL spans in guest memory: whole tiles for a tiled level, its rows for a linear
   one, the powers of two of a swizzled one"
  (declare (type u32 type stride width height bytes block level))
  (let* ((w (max 1 (ash width (- level)))) (h (max 1 (ash height (- level))))
         (cols (floor (+ w block -1) block)) (rows (floor (+ h block -1) block)))
    (declare (type u32 w h cols rows))
    (case type
      (4 (* (floor (+ cols 31) 32) (floor (+ rows 31) 32) 1024 bytes))
      ((3 6) (* (gxm-level-stride type stride width bytes block level) rows))
      (otherwise (* (gxm-pow2 cols) (gxm-pow2 rows) bytes)))))

(defun gxm-cube-face-bytes (raw-mips width height bytes block)
  "the bytes from one cube face to the next: its whole chain, aligned (RAW-MIPS the control word's
   level field: 15 one level)"
  (declare (type u32 raw-mips width height bytes block))
  (let ((w (gxm-pow2 width)) (h (gxm-pow2 height)) (off 0) (bpp (floor (* bytes 8) (* block block))))
    (declare (type u32 w h off bpp))
    (loop
      (setq off (+ off (* (floor (gxm-round-up w block) block) (floor (gxm-round-up h block) block) bytes)))
      (when (or (= raw-mips 15) (and (<= w 1) (<= h 1))) (return))
      (setq w (max 1 (floor w 2)) h (max 1 (floor h 2))))
    (gxm-round-up off (if (and (/= raw-mips 15)
                               (or (and (>= width 32) (>= height 32) (or (<= bpp 8) (> block 1)))
                                   (and (>= width 16) (>= height 16) (or (= bpp 16) (= bpp 32)))
                                   (and (>= width 8) (>= height 8) (= bpp 64))))
                          2048 4))))

(defun gxm-color-surface-layout (type w h bytes)
  "the colour surface's layout as stored: 0 linear rows, 1 tiled, 2 swizzled"
  (declare (type u32 type w h bytes))
  (cond ((/= bytes 4) 0)
        ((= type #x04000000) 1)
        ((and (= type #x08000000) (= (logand w (- w 1)) 0) (= (logand h (- h 1)) 0)) 2)
        (t 0)))

(defun gxm-surface-pixel-address (layout address stride x y w h bytes)
  "the guest address of pixel (X, Y) of a linear (LAYOUT 0, row stride STRIDE, BYTES per pixel),
   tiled (1) or swizzled (2) surface"
  (declare (type u32 layout address stride x y w h bytes))
  (wrap 32 (+ address (case layout
                        (1 (* bytes (gxm-tiled-index x y w)))
                        (2 (* bytes (gxm-swizzle-index x y w h)))
                        (otherwise (+ (* y stride) (* x bytes)))))))

(defun gxm-layout-mode (layout)
  "the layout mode for canonical texture-layout LAYOUT: 0 swizzled, 1 tiled, 2 linear"
  (declare (type u32 layout))
  (cond ((= layout (gfx-code texture-layout morton-yx)) 0)
        ((= layout (gfx-code texture-layout tile32)) 1)
        (t 2)))

(defun gxm-padded-extent (mode n)
  "element count N padded for layout MODE (0 swizzled pow2, 1 tiled 32, 2 linear)"
  (declare (type u32 mode n))
  (case mode
    (0 (gxm-pow2 n))
    (1 (gxm-round-up n 32))
    (otherwise n)))

(defun gxm-texture-layout-type (layout levels cube)
  "SceGxmTextureType >> 29 for canonical texture-layout LAYOUT, level count LEVELS, and CUBE (non-nil / non-zero)"
  (declare (type u32 layout levels))
  (cond ((= layout (gfx-code texture-layout tile32)) 4)
        ((= layout (gfx-code texture-layout linear)) (if (= levels 1) 6 3))
        ((and cube (not (eql cube 0))) 2)
        (t 0)))
