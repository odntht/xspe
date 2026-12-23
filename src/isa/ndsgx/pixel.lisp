;;;; pixel.lisp - a pixel of the DS's rendering engine as a program of instructions: DEFPX, the rules, the program a polygon's registers give.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; What the rendering engine does to one pixel of a polygon (raster.lisp's PLOT and SHADE, whose header names the
;;;; sources) is a chain of rules: the depth test, shadows, the polygon's alpha, its colour, the toon table, the
;;;; texel's place and the texel, the texture function, highlights, the alpha test, translucency by polygon ID,
;;;; blending, and what is stored. Each is an instruction here, so that one text gives the processor's code and a GPU's
;;;; graph (docs/plan.md, "Every machine's graphics as grv graphs, both ways"; the PS1's: src/isa/psxgpu/pixel.lisp).
;;;; The reference rasterizer is still what draws; the test ndsgx_pixel compares the two.
;;;;
;;;; An instruction's word is the number of its stage (*PX-STAGES*, 8 bits) above a register of the machine, 32 bits
;;;; as the machine holds them. The register's bits choose the instruction and are its fields:
;;;;
;;;;   POLYGON_ATTR     depth, shadow, alpha, colour, function, layer, put
;;;;   TEXIMAGE_PARAM   place-s, place-t, texel
;;;;   DISP3DCNT        toon, light, blend
;;;;   ALPHA_TEST_REF   alpha-test
;;;;
;;;; A pixel is the engine with the registers below (PIXEL includes GX). The memories are register files as well, each
;;;; under the name of its use, so that a host can choose a buffer, a texture or its own target for it: TARGET, TARGET-Z
;;;; and TARGET-ATT, the picture's colour, depth and attributes; TEXTURE and PALETTE, texture image and palette
;;;; memory, and TOON, the toon table, all three in halfwords. A texture or a palette that runs past its memory reads 0
;;;; there, as the machine's VRAM does today (src/sys/nds/vram.lisp); no source here says what the console reads.
;;;;
;;;; A register has the width of what it holds, and one meaning: Z is the depth as it comes, Z24 as it is stored; TEX-S
;;;; and TEX-T are coordinates, TEXEL-S and TEXEL-T the texel's place. A body takes all its values before it writes its
;;;; first register.
;;;;
;;;; A rule that draws no pixel clears the register KEEP. A shadow writes the stencil bit of TARGET-ATT whether its
;;;; pixel is drawn or not. CLEAR is 1 for a translucent pixel: the pixel's own alpha says so, not the polygon's.
;;;;
;;;; A polygon gives, the same for all its pixels, PLTT_BASE as it is and the depth test's TOLERANCE (200h, or FFh with
;;;; the W-buffer): values, no part of its program, set by whoever draws the polygon. A pixel begins with its place in
;;;; the picture (AT), its depth Z, its colour (VR VG VB, 9 bits), its texel coordinates (TEX-S TEX-T, 12.4) and EDGE, 1
;;;; on the polygon's edge. Which pixels a polygon covers and how these are interpolated is not described here: the
;;;; reference's spans are not the console's (README.md, "Not described: the gaps").

(in-package :isa.ndsgx)

;;; ---- the pixel's registers -----------------------------------------------------------------------

(defstruct (pixel (:include gx) (:conc-name pixel-))
  (texture (make-array 262144 :element-type '(unsigned-byte 16) :initial-element 0)
   :type (simple-array (unsigned-byte 16) (262144)))
  ;; 96 KiB, and 0 up to the last entry a texture can name
  (palette (make-array 131072 :element-type '(unsigned-byte 16) :initial-element 0)
   :type (simple-array (unsigned-byte 16) (131072)))
  (toon (make-array 32 :element-type '(unsigned-byte 16) :initial-element 0) :type (simple-array (unsigned-byte 16) (32)))
  ;; the polygon's
  (pltt-base 0 :type u32) (tolerance 0 :type u32)
  ;; the pixel's
  (at 0 :type u32) (z 0 :type u32) (vr 0 :type u32) (vg 0 :type u32) (vb 0 :type u32)
  (tex-s 0 :type u32) (tex-t 0 :type u32) (edge 0 :type u32)
  (z24 0 :type u32) (texel-s 0 :type u32) (texel-t 0 :type u32)
  (r 0 :type u32) (g 0 :type u32) (b 0 :type u32) (a 0 :type u32)
  (texel 0 :type u32) (texel-a 0 :type u32) (clear 0 :type u32) (keep 0 :type u32)
  ;; its program: at most one instruction a stage
  (program (make-array 15 :element-type '(unsigned-byte 64) :initial-element 0) :type (simple-array (unsigned-byte 64) (15)))
  (steps 0 :type u32))

(defregs pixel
  (target :count 49152 :width 32 :slot gx-col)        ; R G B 6 bits in bytes 0-2, alpha 5 bits in byte 3
  (target-z :count 49152 :width 24 :slot gx-dep) (target-att :count 49152 :width 16 :slot gx-att)
  (texture :count 262144 :width 16 :slot pixel-texture) (palette :count 131072 :width 16 :slot pixel-palette)
  (toon :count 32 :width 16 :slot pixel-toon)
  (pltt-base :width 13 :slot pixel-pltt-base) (tolerance :width 10 :slot pixel-tolerance)
  (at :width 16 :slot pixel-at) (z :width 32 :slot pixel-z)
  (vr :width 9 :slot pixel-vr) (vg :width 9 :slot pixel-vg) (vb :width 9 :slot pixel-vb)
  (tex-s :width 32 :slot pixel-tex-s) (tex-t :width 32 :slot pixel-tex-t) (edge :width 1 :slot pixel-edge)
  (z24 :width 24 :slot pixel-z24)                                                 ; the depth as it is stored
  (texel-s :width 10 :slot pixel-texel-s) (texel-t :width 10 :slot pixel-texel-t) ; the texel's place in its texture
  (r :width 6 :slot pixel-r) (g :width 6 :slot pixel-g) (b :width 6 :slot pixel-b) (a :width 5 :slot pixel-a)
  (texel :width 15 :slot pixel-texel) (texel-a :width 5 :slot pixel-texel-a)      ; the texel's colour and alpha
  (clear :width 1 :slot pixel-clear) (keep :width 1 :slot pixel-keep))

;;; ---- the instructions -----------------------------------------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *px-stages*
    '(depth shadow alpha colour toon place-s place-t texel function light visible alpha-test layer blend put)
    "a pixel's stages, in their order; a stage's place is its number")
  (defun px-stage (name)
    (or (position name *px-stages*) (error "no pixel stage ~S (the stages: ~{~(~A~)~^ ~})" name *px-stages*))))

(defisa px :width 40 :state pixel :doc "the rules of a pixel: a stage's number, then the machine's register")

(defmacro defpx (name stage encoding &body body)
  "the instruction NAME of STAGE where the machine's register is ENCODING (32 bits)"
  `(definsn px ,name ,(format nil "~8,'0B ~A" (px-stage stage) encoding) ,@body))

(defmacro set-rgb (red green blue) `(progn (set-reg r ,red) (set-reg g ,green) (set-reg b ,blue)))
(defmacro chan6 (c k) "channel K of the 15-bit colour C, as 6 bits" `(c5to6 (bit-field ,c ,(* 5 k) 5)))

(defmacro depth-test (passes)
  "Z held within 24 bits, and KEEP by PASSES, a form of Z1 and the stored depth D"
  `(let* ((z1 (max 0 (min #xFFFFFF (sext 32 (reg z))))) (d (reg target-z (reg at))) (k (if ,passes (reg keep) 0)))
     (set-reg z24 z1) (set-reg keep k)))
(defpx depth-less depth "----------------- 0 --------------"
  (:doc "a pixel nearer than the stored depth passes")
  (depth-test (< z1 d)))
(defpx depth-equal depth "----------------- 1 --------------"
  (:doc "a pixel at the stored depth, within the tolerance, passes")
  (depth-test (<= (abs (- z1 d)) (reg tolerance))))

(defpx shadow-mask shadow "-- 000000 ------------------ 11 ----"
  (:doc "a shadow polygon of ID 0 draws nothing: it sets the stencil bit where the depth test fails")
  (let* ((i (reg at)) (new (logior (reg target-att i) +att-stencil+)))
    (when (= (reg keep) 0) (set-reg target-att i new))
    (set-reg keep 0)))
(defpx shadow-draw shadow "-- id:6!000000 ------------------ 11 ----"
  (:doc "another shadow polygon draws where the bit is set and the opaque polygon is not its own, and clears the bit")
  (let* ((i (reg at)) (old (reg target-att i)) (new (logand old (lognot +att-stencil+)))
         (hit (if (and (/= (logand old +att-stencil+) 0) (/= (logand old 63) id)) 1 0)) (k (logand (reg keep) hit)))
    (when (= hit 1) (set-reg target-att i new))
    (set-reg keep k)))

(defpx solid alpha "----------- alpha:5!00000 ----------------"
  (:doc "the polygon's alpha")
  (set-reg a alpha))
(defpx wireframe alpha "----------- 00000 ----------------"
  (:doc "a polygon of alpha 0 draws its edge alone, opaque")
  (let* ((k (if (= (reg edge) 1) (reg keep) 0)))
    (set-reg a 31) (set-reg keep k)))

(defpx vertex-colour colour "--------------------------------"
  (:doc "the interpolated colour, 9 bits a channel to 6")
  (let* ((r1 (ash (reg vr) -3)) (g1 (ash (reg vg) -3)) (b1 (ash (reg vb) -3)))
    (set-rgb r1 g1 b1)))

(defpx toon-table toon "------------------------------ 0 -"
  (:doc "toon: the colour is the table's entry by the vertex's red")
  (let* ((c (reg toon (ash (reg vr) -4))) (r1 (chan6 c 0)) (g1 (chan6 c 1)) (b1 (chan6 c 2)))
    (set-rgb r1 g1 b1)))
(defpx toon-grey toon "------------------------------ 1 -"
  (:doc "highlight: the vertex's red as grey")
  (let* ((c (ash (reg vr) -3)))
    (set-rgb c c c)))

(defmacro define-px-places (axis file place clamp repeat mirror)
  "PLACE, the texel's on AXIS from the coordinate FILE, in whole texels of an axis of 8 << SIZE: an instruction for each way past the border, where
   TEXIMAGE_PARAM's bits 16-19 (repeat S, repeat T, flip S, flip T) are as given"
  (flet ((insn (way bits doc form)
           `(defpx ,(intern (format nil "~A-~A" way axis)) ,(intern (format nil "PLACE-~A" axis)) ,bits
              (:doc ,doc)
              (let* ((n (ash 8 size)) (c (ash (sext 32 (reg ,file)) -4)) (p ,form))
                (set-reg ,place p)))))
    `(progn ,(insn 'clamp clamp "held at the texture's border" '(max 0 (min (- n 1) c)))
            ,(insn 'repeat repeat "repeated" '(logand c (- n 1)))
            ,(insn 'mirror mirror "repeated, every other time mirrored"
                   '(if (= (logand c n) 0) (logand c (- n 1)) (logand (lognot c) (- n 1)))))))
(define-px-places s tex-s texel-s "--------- size:3 --- 0 ----------------" "--------- size:3 - 0 - 1 ----------------"
  "--------- size:3 - 1 - 1 ----------------")
(define-px-places t tex-t texel-t "------ size:3 ----- 0 -----------------" "------ size:3 --- 0 - 1 -----------------"
  "------ size:3 --- 1 - 1 -----------------")

(defmacro image (i) "halfword I of the texture image memory" `(let ((h ,i)) (if (< h 262144) (reg texture h) 0)))
(defmacro texels (bits)
  "texel (TEXEL-S, TEXEL-T) of BITS, a power of 2, of a texture 8 << WIDTH texels wide from OFFSET (8-byte steps)"
  (let ((per (- 5 (integer-length bits))))              ; 2^PER texels a halfword
    `(let ((i (+ (ash (reg texel-t) (+ width 3)) (reg texel-s))))
       (logand (ash (image (+ (ash offset 2) (ash i ,(- per)))) (- (* ,bits (logand i ,(1- (ash 1 per))))))
               ,(1- (ash 1 bits))))))
(defmacro entry (base i) "halfword I of the palette from BASE, a colour" `(logand (reg palette (+ ,base ,i)) #x7FFF))
(defmacro set-texel (colour alpha) `(let* ((c ,colour) (ta ,alpha)) (set-reg texel c) (set-reg texel-a ta)))
(defmacro indexed (bits base)
  "a texel of BITS through the palette; entry 0 is transparent where the texture says so"
  `(let* ((x (texels ,bits)) (hole (and (= x 0) (= zero 1))))
     (set-texel (if hole 0 (entry ,base x)) (if hole 0 31))))

(defpx texel-a3i5 texel "--- 001 --- width:3 ---- offset:16"
  (:doc "5 bits of index, 3 of alpha")
  (let* ((x (texels 8)) (a3 (ash x -5)))
    (set-texel (entry (ash (reg pltt-base) 3) (logand x 31)) (+ (* 4 a3) (ash a3 -1)))))
(defpx texel-i2 texel "-- zero:1 010 --- width:3 ---- offset:16"
  (:doc "4 colours; the palette's base in 8-byte steps")
  (indexed 2 (ash (reg pltt-base) 2)))
(defpx texel-i4 texel "-- zero:1 011 --- width:3 ---- offset:16"
  (:doc "16 colours; the palette's base in 16-byte steps, as in all that follow")
  (indexed 4 (ash (reg pltt-base) 3)))
(defpx texel-i8 texel "-- zero:1 100 --- width:3 ---- offset:16"
  (:doc "256 colours")
  (indexed 8 (ash (reg pltt-base) 3)))

(defmacro mixed (wa wb shift)
  "WA parts of the colour C0 and WB of C1, a channel at a time"
  `(logior ,@(loop for k below 3
                   collect `(ash (logand (ash (+ (* (bit-field c0 ,(* 5 k) 5) ,wa) (* (bit-field c1 ,(* 5 k) 5) ,wb)) ,(- shift)) 31)
                                 ,(* 5 k)))))
(defpx texel-4x4 texel "--- 101 --- width:3 ---- offset:16"
  (:doc "blocks of 4 x 4 texels of 2 bits; a block's halfword in slot 1 has its palette and its mode: its third and fourth
         colours are the palette's, mixed from the first two, or transparent")
  (let* ((blk (+ (ash offset 1) (ash (ash (reg texel-t) -2) (+ width 1)) (ash (reg texel-s) -2)))    ; in words, one a block
         (row (logand (reg texel-t) 3))
         (x (logand (ash (image (+ (* 2 blk) (ash row -1)))
                         (- (+ (* 8 (logand row 1)) (* 2 (logand (reg texel-s) 3)))))
                    3))
         (e (reg texture (+ #x10000 (logand blk #x7FFF) (if (logbitp 16 blk) #x8000 0))))
         (base (+ (ash (reg pltt-base) 3) (* 2 (logand e #x3FFF)))) (mode (ash e -14))
         (c0 (entry base 0)) (c1 (entry base 1)) (own (entry base x))
         (hole (and (= x 3) (< mode 2))))
    (set-texel (cond (hole 0)
                     ((and (= x 2) (= mode 1)) (mixed 1 1 1))
                     ((and (= x 2) (= mode 3)) (mixed 5 3 3))
                     ((and (= x 3) (= mode 3)) (mixed 3 5 3))
                     (t own))
               (if hole 0 31))))
(defpx texel-a5i3 texel "--- 110 --- width:3 ---- offset:16"
  (:doc "3 bits of index, 5 of alpha")
  (let* ((x (texels 8)))
    (set-texel (entry (ash (reg pltt-base) 3) (logand x 7)) (ash x -3))))
(defpx texel-direct texel "--- 111 --- width:3 ---- offset:16"
  (:doc "15-bit colour, bit 15 its alpha")
  (let* ((x (texels 16)))
    (set-texel (logand x #x7FFF) (if (logbitp 15 x) 31 0))))

(defmacro times (file k) "the texel's channel K times FILE, each and the product one more: 63 is whole"
  `(ash (- (* (+ (chan6 (reg texel) ,k) 1) (+ (reg ,file) 1)) 1) -6))
(defpx modulate function "-------------------------- mode:2!01 ----"
  (:doc "texel times colour, alpha times alpha")
  (let* ((r1 (times r 0)) (g1 (times g 1)) (b1 (times b 2)) (a1 (ash (- (* (+ (reg texel-a) 1) (+ (reg a) 1)) 1) -5)))
    (set-rgb r1 g1 b1) (set-reg a a1)))
(defmacro laid-over (file k) "the texel's channel K over FILE by the texel's alpha TA"
  `(let ((c (chan6 (reg texel) ,k)))
     (cond ((= ta 0) (reg ,file)) ((= ta 31) c) (t (ash (+ (* c ta) (* (reg ,file) (- 31 ta))) -5)))))
(defpx decal function "-------------------------- 01 ----"
  (:doc "the texel over the colour; the polygon's alpha stays")
  (let* ((ta (reg texel-a)) (r1 (wrap 6 (laid-over r 0))) (g1 (wrap 6 (laid-over g 1))) (b1 (wrap 6 (laid-over b 2))))
    (set-rgb r1 g1 b1)))

(defpx highlight light "------------------------------ 1 -"
  (:doc "the toon table's entry by the vertex's red added")
  (let* ((c (reg toon (ash (reg vr) -4)))
         (r1 (min 63 (+ (reg r) (chan6 c 0)))) (g1 (min 63 (+ (reg g) (chan6 c 1)))) (b1 (min 63 (+ (reg b) (chan6 c 2)))))
    (set-rgb r1 g1 b1)))

(defpx visible visible "--------------------------------"
  (:doc "a pixel of alpha 0 is not drawn")
  (set-reg keep (if (= (reg a) 0) 0 (reg keep))))
(defpx alpha-test alpha-test "--------------------------- ref:5"
  (:doc "a pixel is drawn when its alpha is above the reference")
  (set-reg keep (if (<= (reg a) ref) 0 (reg keep))))

(defpx layer layer "-- id:6 --- alpha:5!00000 ----------------"
  (:doc "a pixel of alpha below 31 is translucent, and not drawn over a translucent one of its own polygon ID")
  (let* ((old (reg target-att (reg at))) (c (if (= (reg a) 31) 0 1))
         (k (if (and (= c 1) (/= (logand old +att-trans+) 0) (= (bit-field old 6 6) id)) 0 (reg keep))))
    (set-reg clear c) (set-reg keep k)))
(defpx layer-wireframe layer "----------- 00000 ----------------"
  (:doc "a wireframe is opaque whatever its texel says")
  (set-reg clear 0) (set-reg a 31))

(defmacro blended (file k) "FILE over the stored pixel's channel K where the two MIX"
  `(if mix (logand (ash (+ (* (reg ,file) (+ (reg a) 1)) (* (bit-field old ,(* 8 k) 8) (- 31 (reg a)))) -5) 63) (reg ,file)))
(defpx blend blend "---------------------------- 1 ---"
  (:doc "a translucent pixel over a stored one whose alpha is not 0; the greater alpha is kept")
  (let* ((old (reg target (reg at))) (da (bit-field old 24 5)) (mix (and (= (reg clear) 1) (> da 0)))
         (r1 (blended r 0)) (g1 (blended g 1)) (b1 (blended b 2)) (a1 (if mix (max (reg a) da) (reg a))))
    (set-rgb r1 g1 b1) (set-reg a a1)))

(defpx put put "-- id:6 -------- fog:1 --- deep:1 -----------"
  (:doc "the pixel into the picture: an opaque one with its depth, its ID, its fog flag and whether it is an edge; a
         translucent one beside the opaque one's, its depth where the polygon says so")
  (let* ((i (reg at)) (old (reg target-att i)) (z1 (reg z24))
         (p (logior (reg r) (ash (reg g) 8) (ash (reg b) 16) (ash (reg a) 24)))
         (att (if (= (reg clear) 1)
                  (logior (logand old (logior 63 +att-edge+ +att-stencil+)) (ash id 6) +att-trans+ (logand old (ash fog 12)))
                  (logior id (logand old +att-stencil+) (ash fog 12) (ash (reg edge) 13)))))
    (when (= (reg keep) 1)
      (set-reg target i p) (set-reg target-att i att))
    (when (and (= (reg keep) 1) (or (= (reg clear) 0) (= deep 1)))
      (set-reg target-z i z1))))

(defun px-illegal (cpu insn)
  (declare (type pixel cpu) (type (unsigned-byte 40) insn) (ignore cpu))
  (host-write-string "ndsgx: no instruction of a pixel has the word ") (host-write-hex insn 10) (host-newline)
  nil)
(define-executor px-step px :illegal px-illegal)

;;; ---- a polygon's program --------------------------------------------------------------------------

(defun px-bind-textures (px)
  "texture image and palette memory as the board maps them"
  (declare (type pixel px))
  (dotimes (i 262144) (setf (aref (pixel-texture px) i) (gx-tex-read px 16 (* 2 i))))
  (dotimes (i 49152) (setf (aref (pixel-palette px) i) (gx-texpal-read px 16 (* 2 i))))
  nil)

(defun px-bind-toon (px)
  "TOON_TABLE as the last swap latched it"
  (declare (type pixel px))
  (dotimes (i 32) (setf (aref (pixel-toon px) i) (raw16 (gx-rraw px) (+ #x380 (* 2 i)))))
  nil)

(defmacro px-emit (stage register)
  "the instruction of STAGE for the machine's REGISTER, next in the program"
  `(setf (aref (pixel-program px) (pixel-steps px)) (logior ,(ash (px-stage stage) 32) ,register)
         (pixel-steps px) (+ (pixel-steps px) 1)))

(defun px-assemble (px attr texture)
  "the program of a polygon whose POLYGON_ATTR is ATTR and TEXIMAGE_PARAM is TEXTURE, from them and the rendering
   registers the last swap latched; a rule that changes nothing has no instruction in it"
  (declare (type pixel px) (type u32 attr texture))
  (let* ((cnt (gx-render-disp-cnt px)) (mode (bit-field attr 4 2)))
    (declare (type u32 cnt mode))
    (setf (pixel-steps px) 0)
    (px-emit depth attr)
    (when (= mode 3) (px-emit shadow attr))
    (unless (and (= mode 3) (= (bit-field attr 24 6) 0))          ; a mask ends there
      (px-emit alpha attr)
      (px-emit colour attr)
      (when (= mode 2) (px-emit toon cnt))
      (when (and (logbitp 0 cnt) (/= (bit-field texture 26 3) 0))
        (px-emit place-s texture) (px-emit place-t texture) (px-emit texel texture)
        (px-emit function attr))
      (when (and (= mode 2) (logbitp 1 cnt)) (px-emit light cnt))
      (if (logbitp 2 cnt)
          (px-emit alpha-test (raw8 (gx-rraw px) #x340))
          (px-emit visible cnt))
      (px-emit layer attr)
      (when (logbitp 3 cnt) (px-emit blend cnt))
      (px-emit put attr)))
  nil)
