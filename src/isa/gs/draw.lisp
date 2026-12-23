;;;; draw.lisp - the GS's drawing: vertex kicks, primitives, and a reference rasterizer into local memory.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; [GSUM] "Drawing": a write to XYZ2/XYZF2 queues a vertex with the
;;;; current RGBAQ, ST, UV and FOG and kicks drawing when the primitive
;;;; has its vertices (1 point, 2 line or sprite, 3 triangle); XYZ3/XYZF3
;;;; queue without a kick. Strips and fans keep their last vertices. A
;;;; flat-shaded primitive takes the colour of the vertex that kicked it.
;;;; PRIMs attributes (or PRMODE's when PRMODECONT.AC is 0) choose
;;;; Gouraud shading, texturing, fog, blending, ST or UV coordinates and
;;;; the drawing context (CTXT: the _1 or _2 registers).
;;;;
;;;; The rasterizer is the reference: exact integer coverage and the
;;;; GS's pixel pipeline, written for clarity, not speed. Coverage: a
;;;; pixel is drawn when its top-left corner (x * 16, y * 16 in the 12.4
;;;; coordinates less XYOFFSET) lies inside the primitive, edges shared by
;;;; two triangles drawn once (top-left rule); a sprite covers [x0, x1) x
;;;; [y0, y1) rounded up. Pipeline per pixel [GSUM] "Pixel Operation":
;;;; scissor and SCANMSK, texture (TEX0 format, CLAMP wrap, CLUT, TEXA,
;;;; nearest or bilinear texel, a coordinate past 2^30 sixteenths held there, ST and Q of all exponent bits
;;;; the largest floats (regs.lisp); TFX modulate, decal, highlight, highlight2), fog,
;;;; alpha test with AFAIL, destination alpha test, depth test, blending
;;;; ((A - B) * C >> 7) + D with PABE, dithering (DIMX, 16-bit buffers),
;;;; COLCLAMP, FBA, FBMSK, the Z buffer write. Behaviour checked against
;;;; PCSX2's software renderer and GSState [PCSX2] (pcsx2/GS/GSState.cpp,
;;;; the vertex kick and queue). Not done yet: minification and mipmaps
;;;; (MMIN, the LOD: MMAG's filter serves every size), antialiasing (AA1),
;;;; and the exact line rules.

(in-package :isa.gs)

;;; ---- the vertex kick ------------------------------------------------------------------------

(defsemantics gs gs-prim-attr ()
  "the primitive's attributes: PRIM's word with PRMODE's bits 3-10 when PRMODECONT.AC is 0"
  (let ((prim (reg gen #x00)))
    (if (= (gs-field PRMODECONT ac (reg gen #x1A)) 1)
        (ldb (byte 11 0) prim)
        (logior (logand prim 7) (logand (reg gen #x1B) #x7F8)))))

(defun gs-prim-vertices (p)
  "the vertices a primitive of type P takes (0 for the reserved type 7)"
  (declare (type (unsigned-byte 8) p))
  (case p (0 1) ((1 2 6) 2) ((3 4 5) 3) (t 0)))

(defsemantics gs gs-vcopy ((to (unsigned-byte 8)) (from (unsigned-byte 8)))
  "queue entry FROM into entry TO"
  (set-reg vx to (reg vx from)) (set-reg vy to (reg vy from)) (set-reg vz to (reg vz from))
  (set-reg vc to (reg vc from)) (set-reg vq to (reg vq from)) (set-reg vs to (reg vs from))
  (set-reg vt to (reg vt from)) (set-reg vu to (reg vu from)) (set-reg vv to (reg vv from))
  (set-reg vf to (reg vf from))
  nil)

(defsemantics gs gs-kick ((x (unsigned-byte 32)) (y (unsigned-byte 32)) (z (unsigned-byte 32)) (f (unsigned-byte 8))
                          (kick (unsigned-byte 1)))
  "queue a vertex at (X, Y) (12.4) with depth Z and fog F, and draw when the primitive is complete and KICK is 1:
   the queue then keeps what the next primitive of a strip or fan shares. The reserved primitive type 7 takes no
   vertex"
  (let* ((attr (gs-prim-attr cpu)) (p (logand attr 7)) (off (reg gen (+ #x18 (gs-field PRIM ctxt attr)))) (i (reg vn))
         (need (gs-prim-vertices p)))
    (unless (= need 0)
      (set-reg vx i (- (logand x #xFFFF) (gs-field XYOFFSET ofx off)))
      (set-reg vy i (- (logand y #xFFFF) (gs-field XYOFFSET ofy off)))
      (set-reg vz i z)
      (set-reg vc i (reg cur-c))
      (set-reg vq i (reg cur-q))
      (set-reg vs i (reg cur-s))
      (set-reg vt i (reg cur-t))
      (set-reg vu i (reg cur-u))
      (set-reg vv i (reg cur-v))
      (set-reg vf i f)
      (set-reg vn (+ i 1))
      (set-reg vstrip (wrap 32 (+ (reg vstrip) 1)))
      (when (>= (reg vn) need)
        (when (= kick 1)
          (gs-draw-prim cpu attr))
        (case p
          (2 (gs-vcopy cpu 0 1) (set-reg vn 1))
          (4 (gs-vcopy cpu 0 1) (gs-vcopy cpu 1 2) (set-reg vn 2))
          (5 (gs-vcopy cpu 1 2) (set-reg vn 2))
          (t (set-reg vn 0))))))
  nil)

;;; ---- the drawing state of a primitive ---------------------------------------------------------
;;; Decoded once per primitive from the context's registers.

(defstruct (gd (:conc-name gd-))
  (fbp 0 :type (unsigned-byte 32)) (fbw 0 :type (unsigned-byte 32)) (fpsm 0 :type (unsigned-byte 8))
  (fbmsk 0 :type (unsigned-byte 32))
  (zbp 0 :type (unsigned-byte 32)) (zpsm 0 :type (unsigned-byte 8)) (zmsk 0 :type (unsigned-byte 1))
  (zte 0 :type (unsigned-byte 1)) (ztst 0 :type (unsigned-byte 8))
  (ate 0 :type (unsigned-byte 1)) (atst 0 :type (unsigned-byte 8)) (aref 0 :type (unsigned-byte 8))
  (afail 0 :type (unsigned-byte 8)) (date 0 :type (unsigned-byte 1)) (datm 0 :type (unsigned-byte 1))
  (abe 0 :type (unsigned-byte 1)) (ba 0 :type (unsigned-byte 8)) (bb 0 :type (unsigned-byte 8))
  (bc 0 :type (unsigned-byte 8)) (bd 0 :type (unsigned-byte 8)) (bfix 0 :type (unsigned-byte 8))
  (pabe 0 :type (unsigned-byte 1)) (fba 0 :type (unsigned-byte 1)) (clamp 1 :type (unsigned-byte 1))
  (dthe 0 :type (unsigned-byte 1)) (dimx 0 :type (unsigned-byte 64))
  (fge 0 :type (unsigned-byte 1)) (fogcol 0 :type (unsigned-byte 32))
  (tme 0 :type (unsigned-byte 1)) (tfx 0 :type (unsigned-byte 8)) (tcc 0 :type (unsigned-byte 1))
  (tbp 0 :type (unsigned-byte 32)) (tbw 0 :type (unsigned-byte 32)) (tpsm 0 :type (unsigned-byte 8))
  (tw 1 :type (unsigned-byte 32)) (th 1 :type (unsigned-byte 32))
  (cpsm 0 :type (unsigned-byte 8)) (csa 0 :type (unsigned-byte 8))
  (wms 0 :type (unsigned-byte 8)) (wmt 0 :type (unsigned-byte 8))
  (minu 0 :type (unsigned-byte 32)) (maxu 0 :type (unsigned-byte 32))
  (minv 0 :type (unsigned-byte 32)) (maxv 0 :type (unsigned-byte 32))
  (ta0 0 :type (unsigned-byte 8)) (ta1 0 :type (unsigned-byte 8)) (aem 0 :type (unsigned-byte 1))
  (fst 0 :type (unsigned-byte 1)) (iip 0 :type (unsigned-byte 1)) (mmag 0 :type (unsigned-byte 1))
  (scx0 0 :type (signed-byte 32)) (scx1 0 :type (signed-byte 32))
  (scy0 0 :type (signed-byte 32)) (scy1 0 :type (signed-byte 32))
  (scanmsk 0 :type (unsigned-byte 8))
  (own 0 :type (unsigned-byte 1)))       ; 1: the texture may lie in the pages the primitive writes (GS-OWN-P)

(declaim (type gd *gd*))
(defvar *gd* (make-gd))
;; at the start of a cache line: the scissor is written as one and read back at once as its four numbers, and a store
;; that crosses a line or a page gives its value to no load
(define-aligned *gd* 64)

(defun gs-setup (g attr)
  "decode the registers of the primitive's context into *GD*"
  (declare (type gsm g) (type (unsigned-byte 32) attr))
  (let* ((d *gd*) (ctx (gs-field PRIM ctxt attr))
         (frame (greg frame ctx)) (zbuf (greg zbuf ctx)) (test (greg test ctx)) (alpha (greg alpha ctx))
         (tex0 (greg tex0 ctx)) (clamp (greg clamp ctx)) (sc (greg scissor ctx)) (texa (greg texa))
         (fpsm (gs-field FRAME psm frame)))
    (setf (gd-fbp d) (* 32 (gs-field FRAME fbp frame)) (gd-fbw d) (gs-field FRAME fbw frame) (gd-fpsm d) fpsm
          (gd-fbmsk d) (gs-field FRAME fbmsk frame)
          (gd-zbp d) (* 32 (gs-field ZBUF zbp zbuf)) (gd-zpsm d) (logior #x30 (gs-field ZBUF psm zbuf))
          (gd-zmsk d) (gs-field ZBUF zmsk zbuf)
          (gd-ate d) (gs-field TEST ate test) (gd-atst d) (gs-field TEST atst test)
          (gd-aref d) (gs-field TEST alpha-ref test)
          ;; AFAIL RGB_ONLY acts as FB_ONLY on a frame buffer that is not 32-bit ([PCSX2] GSRegs.h GetAFAIL)
          (gd-afail d) (let ((af (gs-field TEST afail test))) (if (and (= af 3) (/= (logand fpsm 15) 0)) 1 af))
          (gd-date d) (gs-field TEST date test) (gd-datm d) (gs-field TEST datm test)
          (gd-zte d) (gs-field TEST zte test) (gd-ztst d) (gs-field TEST ztst test)
          (gd-abe d) (gs-field PRIM abe attr) (gd-ba d) (gs-field ALPHA a alpha) (gd-bb d) (gs-field ALPHA b alpha)
          (gd-bc d) (gs-field ALPHA c alpha) (gd-bd d) (gs-field ALPHA d alpha) (gd-bfix d) (gs-field ALPHA fix alpha)
          (gd-pabe d) (logand (greg pabe) 1) (gd-fba d) (logand (greg fba ctx) 1)
          (gd-clamp d) (logand (greg colclamp) 1) (gd-dthe d) (logand (greg dthe) 1) (gd-dimx d) (greg dimx)
          (gd-fge d) (gs-field PRIM fge attr) (gd-fogcol d) (ldb (byte 24 0) (greg fogcol))
          (gd-tme d) (gs-field PRIM tme attr) (gd-tfx d) (gs-field TEX0 tfx tex0) (gd-tcc d) (gs-field TEX0 tcc tex0)
          (gd-tbp d) (gs-field TEX0 tbp0 tex0) (gd-tbw d) (gs-field TEX0 tbw tex0) (gd-tpsm d) (gs-field TEX0 psm tex0)
          (gd-tw d) (ash 1 (min 10 (gs-field TEX0 tw tex0))) (gd-th d) (ash 1 (min 10 (gs-field TEX0 th tex0)))
          (gd-cpsm d) (gs-field TEX0 cpsm tex0) (gd-csa d) (gs-field TEX0 csa tex0)
          (gd-wms d) (gs-field CLAMP wms clamp) (gd-wmt d) (gs-field CLAMP wmt clamp)
          (gd-minu d) (gs-field CLAMP minu clamp) (gd-maxu d) (gs-field CLAMP maxu clamp)
          (gd-minv d) (gs-field CLAMP minv clamp) (gd-maxv d) (gs-field CLAMP maxv clamp)
          (gd-ta0 d) (gs-field TEXA ta0 texa) (gd-aem d) (gs-field TEXA aem texa) (gd-ta1 d) (gs-field TEXA ta1 texa)
          (gd-fst d) (gs-field PRIM fst attr) (gd-iip d) (gs-field PRIM iip attr)
          (gd-mmag d) (gs-field TEX1 mmag (greg tex1 ctx))
          (gd-scx0 d) (gs-field SCISSOR scax0 sc) (gd-scx1 d) (gs-field SCISSOR scax1 sc)
          (gd-scy0 d) (gs-field SCISSOR scay0 sc) (gd-scy1 d) (gs-field SCISSOR scay1 sc)
          (gd-scanmsk d) (logand (greg scanmsk) 3)))
  nil)

;;; ---- the abstract graphics state of a primitive ----------------------------------------------
;;; What the context's registers mean for the primitive about to be drawn,
;;; said in the abstract graphics state (src/core/gfx.lisp, docs/gfx.md),
;;; so that a presenter draws it as the reference below does: written per
;;; primitive, from *GD*, since the two contexts' registers are only
;;; chosen when a primitive is drawn (PRIM.CTXT). Each kick is one
;;; primitive: the queue already resolved strips and fans.

(defun gs-psm-format (psm)
  "the texel format code of PSM (src/core/texfmt.lisp)"
  (declare (type (unsigned-byte 8) psm))
  (case psm
    (#x00 (texfmt-code a8b8g8r8)) (#x01 (texfmt-code x8b8g8r8)) ((#x02 #x0A) (texfmt-code a1b5g5r5))
    (#x13 (texfmt-code index8)) (#x14 (texfmt-code index4)) (#x1B (texfmt-code index8h))
    (#x24 (texfmt-code index4hl)) (#x2C (texfmt-code index4hh)) (#x30 (texfmt-code d32))
    (#x31 (texfmt-code x8d24)) (t (texfmt-code d16))))

(defun gs-psm-layout (psm)
  "the layout of PSM's buffers: the GS's swizzles; PSMCT16S and PSMZ16S's block order, the Z formats'"
  (declare (type (unsigned-byte 8) psm))
  (case psm
    (#x0A (gfx-code texture-layout gs-swizzle-s)) (#x3A (gfx-code texture-layout gs-swizzle-zs))
    ((#x30 #x31 #x32) (gfx-code texture-layout gs-swizzle-z))
    (t (gfx-code texture-layout gs-swizzle))))

;; TEST.ATST [GSUM]: 0 NEVER 1 ALWAYS 2 LESS 3 LEQUAL 4 EQUAL 5 GEQUAL 6 GREATER 7 NOTEQUAL
(defun gs-atst-compare (atst)
  (declare (type (unsigned-byte 8) atst))
  (case atst
    (0 (gfx-code compare-op never)) (1 (gfx-code compare-op always)) (2 (gfx-code compare-op less))
    (3 (gfx-code compare-op less-or-equal)) (4 (gfx-code compare-op equal))
    (5 (gfx-code compare-op greater-or-equal)) (6 (gfx-code compare-op greater))
    (t (gfx-code compare-op not-equal))))

;; TEST.ZTST: 0 NEVER 1 ALWAYS 2 GEQUAL 3 GREATER (a greater Z is nearer)
(defun gs-ztst-compare (ztst)
  (declare (type (unsigned-byte 8) ztst))
  (case ztst
    (0 (gfx-code compare-op never)) (1 (gfx-code compare-op always))
    (2 (gfx-code compare-op greater-or-equal)) (t (gfx-code compare-op greater))))

;; CLAMP.WMS/WMT: 0 repeat, 1 clamp, 2 region clamp, 3 region repeat
(defun gs-wrap-mode (m)
  (declare (type (unsigned-byte 8) m))
  (case m
    (0 (gfx-code address-mode repeat)) (1 (gfx-code address-mode clamp-to-edge))
    (2 (gfx-code address-mode region-clamp)) (t (gfx-code address-mode region-repeat))))

(defun gs-state (g attr)
  "the primitive of attributes ATTR, its queued vertices and *GD*'s registers as the abstract state; its draw"
  (declare (type gsm g) (type (unsigned-byte 32) attr))
  (let* ((gfx (gsm-gfx g)) (d *gd*) (p (logand attr 7)) (n (gs-prim-vertices p))
         (off (greg xyoffset (gs-field PRIM ctxt attr))) (fpsm (gd-fpsm d)) (indexed (gs-indexed-p (gd-tpsm d))))
    (setf (gs primitive topology) (case p
                                    (0 (gfx-code topology point-list)) ((1 2) (gfx-code topology line-list))
                                    (6 (gfx-code topology rectangle-list)) (t (gfx-code topology triangle-list)))
          (gs immediate count) n
          (gs coordinates offset-x) (- (ldb (byte 16 0) off)) (gs coordinates offset-y) (- (ldb (byte 16 32) off))
          (gs coordinates xy-fraction) 4 (gs coordinates uv-fraction) 4 (gs coordinates perspective) (- 1 (gd-fst d)))
    (dotimes (i n)
      (setf (gs immediate i x) (aref (gsm-vx g) i) (gs immediate i y) (aref (gsm-vy g) i)
            (gs immediate i z) (aref (gsm-vz g) i) (gs immediate i color) (aref (gsm-vc g) i)
            (gs immediate i u) (aref (gsm-vu g) i) (gs immediate i v) (aref (gsm-vv g) i)
            (gs immediate i s) (aref (gsm-vs g) i) (gs immediate i tt) (aref (gsm-vt g) i)
            (gs immediate i q) (aref (gsm-vq g) i) (gs immediate i fog) (aref (gsm-vf g) i)))
    ;; where it lands
    (setf (gs scissor count) 1 (gs scissor 0 x) (gd-scx0 d) (gs scissor 0 y) (gd-scy0 d)
          (gs scissor 0 width) (if (>= (gd-scx1 d) (gd-scx0 d)) (+ 1 (- (gd-scx1 d) (gd-scx0 d))) 0)
          (gs scissor 0 height) (if (>= (gd-scy1 d) (gd-scy0 d)) (+ 1 (- (gd-scy1 d) (gd-scy0 d))) 0)
          (gs raster shade-model) (if (= (gd-iip d) 1) (gfx-code shade-model smooth) (gfx-code shade-model flat))
          (gs raster line-skip) (gd-scanmsk d) (gs raster rules) (gfx-code raster-rules gs-corners)
          ;; DIMX applies to 16-bit frame buffers only
          (gs raster dither) (if (and (= (gd-dthe d) 1) (= (gs-psm-bits fpsm) 16)) 1 0)
          (gs color-target count) 1 (gs color-target 0 format) (gs-psm-format fpsm)
          (gs attachment 0 address) (* 256 (gd-fbp d)) (gs attachment 0 pitch) (* 64 (gd-fbw d))
          (gs attachment 0 layout) (gs-psm-layout fpsm)
          (gs blend 0 write-bits) (wrap 32 (lognot (gd-fbmsk d)))
          (gs depth-target format) (gs-psm-format (gd-zpsm d))
          (gs depth-attachment address) (* 256 (gd-zbp d)) (gs depth-attachment pitch) (* 64 (gd-fbw d))
          (gs depth-attachment layout) (gs-psm-layout (gd-zpsm d)))
    (dotimes (k 16)
      (let ((v (ldb (byte 3 (* 4 k)) (gd-dimx d))))
        (setf (gs dither-matrix k value) (if (>= v 4) (- v 8) v))))
    ;; tests
    (setf (gs alpha-test enable) (gd-ate d) (gs alpha-test compare) (gs-atst-compare (gd-atst d))
          (gs alpha-test reference) (/ (float (gd-aref d) 1.0) 255.0) (gs alpha-test fail) (gd-afail d)
          (gs mask-bit force) (gd-fba d) (gs mask-bit test) (gd-date d) (gs mask-bit pass) (gd-datm d)
          (gs depth test) (gd-zte d) (gs depth compare) (gs-ztst-compare (gd-ztst d)) (gs depth write) (- 1 (gd-zmsk d)))
    ;; colour
    (setf (gs combine enable) (gd-abe d) (gs combine a) (gd-ba d) (gs combine b) (gd-bb d)
          (gs combine c) (gd-bc d) (gs combine d) (gd-bd d) (gs combine fixed) (gd-bfix d)
          (gs combine select) (if (= (gd-pabe d) 1) (gfx-code combine-select source-alpha-msb)
                                  (gfx-code combine-select all))
          (gs combine clamp) (gd-clamp d)
          (gs fog enable) (gd-fge d) (gs fog r) (ldb (byte 8 0) (gd-fogcol d))
          (gs fog g) (ldb (byte 8 8) (gd-fogcol d)) (gs fog b) (ldb (byte 8 16) (gd-fogcol d)))
    ;; the texture: texels from local memory, a CLUT from the CLUT buffer (loaded from CBP)
    (setf (gs texture 0 enable) (gd-tme d) (gs texture 0 kind) (gfx-code texture-kind d2)
          (gs texture 0 format) (gs-psm-format (gd-tpsm d)) (gs texture 0 address) (* 256 (gd-tbp d))
          (gs texture 0 layout) (gs-psm-layout (gd-tpsm d)) (gs texture 0 pitch) (* 64 (gd-tbw d))
          (gs texture 0 width) (gd-tw d) (gs texture 0 height) (gd-th d)
          (gs texture 0 function) (gd-tfx d) (gs texture 0 use-alpha) (gd-tcc d) (gs texture 0 zero-discard) 0
          (gs texture 0 alpha0) (gd-ta0 d) (gs texture 0 alpha1) (gd-ta1 d) (gs texture 0 black-clear) (gd-aem d)
          (gs texture 0 clut-format) (if indexed
                                         (if (= (gd-cpsm d) 0) (texfmt-code a8b8g8r8) (texfmt-code a1b5g5r5))
                                         0)
          (gs texture 0 clut-offset) (if (= (gs-psm-bits (gd-tpsm d)) 4) (* 16 (gd-csa d)) 0)
          (gs sampler 0 address-u) (gs-wrap-mode (gd-wms d)) (gs sampler 0 address-v) (gs-wrap-mode (gd-wmt d))
          (gs sampler 0 region-u0) (gd-minu d) (gs sampler 0 region-u1) (gd-maxu d)
          (gs sampler 0 region-v0) (gd-minv d) (gs sampler 0 region-v1) (gd-maxv d)
          (gs sampler 0 mag-filter) (if (= (gd-mmag d) 1) (gfx-code filter linear) (gfx-code filter nearest))
          (gs sampler 0 min-filter) (if (= (gd-mmag d) 1) (gfx-code filter linear) (gfx-code filter nearest))
          (gs sampler 0 mipmap-mode) (gfx-code mipmap-mode none))
    ;; the CLUT buffer, when an indexed texture reads it and a load changed it since it was last said (not
    ;; while a presenter holds it: said when it comes back)
    (when (and indexed (= (gd-tme d) 1) (/= (gsm-clut-said g) (gsm-clut-loads g)) (= (gsm-clut-there g) 0))
      (dotimes (i 256) (setf (gs clut i value) (aref (gsm-clut g) i)))
      (setf (gsm-clut-said g) (gsm-clut-loads g)))
    (gfx-draw gfx (gfx-code draw-kind direct) n 1 0 0 0))
  nil)

;;; ---- textures --------------------------------------------------------------------------------

(defun gs-expand16 (d v)
  "a 16-bit texel or CLUT entry as A8B8G8R8: 5-bit channels shifted, alpha from TEXA"
  (declare (type gd d) (type (unsigned-byte 32) v))
  (let ((rgb (logior (ash (ldb (byte 5 0) v) 3) (ash (ldb (byte 5 5) v) 11) (ash (ldb (byte 5 10) v) 19))))
    (logior rgb
            (ash (cond ((logbitp 15 v) (gd-ta1 d))
                       ((and (= (gd-aem d) 1) (= (logand v #x7FFF) 0)) 0)
                       (t (gd-ta0 d)))
                 24))))

(defun gs-clut-color (g d i)
  "CLUT entry I as A8B8G8R8"
  (declare (type gsm g) (type gd d) (type (unsigned-byte 32) i))
  (let ((e (aref (gsm-clut g) (logand i 255))))
    (if (= (gd-cpsm d) 0) e (gs-expand16 d (logand e #xFFFF)))))

(defun gs-texel (g d u v)
  "the texel at (U, V), already wrapped, as A8B8G8R8"
  (declare (type gsm g) (type gd d) (type (unsigned-byte 32) u v))
  (let* ((psm (gd-tpsm d)) (raw (gs-read-pixel g psm (gd-tbp d) (gd-tbw d) u v)))
    (case psm
      ((#x00 #x30) raw)
      ((#x01 #x31) (logior raw (ash (if (and (= (gd-aem d) 1) (= raw 0)) 0 (gd-ta0 d)) 24)))
      ((#x02 #x0A #x32 #x3A) (gs-expand16 d raw))
      ((#x13 #x1B) (gs-clut-color g d raw))
      ((#x14 #x24 #x2C) (gs-clut-color g d (+ (* 16 (gd-csa d)) raw)))
      (t raw))))

(defun gs-wrap (c size mode lo hi)
  "texel coordinate C wrapped by CLAMP's mode: 0 repeat, 1 clamp, 2 region clamp, 3 region repeat"
  (declare (type (signed-byte 64) c) (type (unsigned-byte 32) size lo hi) (type (unsigned-byte 8) mode))
  (case mode
    (0 (logand c (- size 1)))
    (1 (max 0 (min c (- size 1))))
    (2 (max lo (min c hi)))
    (t (logior (logand c lo) hi))))

;;; ---- a primitive whose texture is its own target -------------------------------------------------
;;; The texels a primitive reads are those from before it: a console reads them through its texture page buffer,
;;; which a write of the frame buffer does not reach. A game blurs a picture so, sprite by sprite into itself, and
;;; a sprite that saw its own pixels smeared each one over the next. What the page buffer holds texel by texel is
;;; not modelled: this is the rule that [PCSX2]'s software renderer has (GSState's autoflush: a texture is read
;;; before the draw, and again when a later primitive reads what an earlier one wrote), not checked on a console.
;;;
;;; Such a primitive is drawn in *GS-AFTER*, each page of it a copy of local memory's from the first pixel in it on,
;;; and the pages come back when it is drawn (GS-OWN-DONE). What it reads of its target (blending, the depth test)
;;; is in there too: FRAME and ZBUF may share a page, and then a pixel reads what one before it wrote.

(declaim (type gsm *gs-after*) (type (simple-array (unsigned-byte 8) (512)) *gs-own*)
         (type (simple-array (unsigned-byte 32) (512)) *gs-own-list*) (type (unsigned-byte 32) *gs-own-n*))
(defvar *gs-after* (make-gsm))
(defvar *gs-own* (make-array 512 :element-type '(unsigned-byte 8) :initial-element 0))        ; 1: the page is in it
(defvar *gs-own-list* (make-array 512 :element-type '(unsigned-byte 32) :initial-element 0))  ; those pages
(defparameter *gs-own-n* 0)

(defun gs-pages-meet-p (a na b nb)
  "do NA pages from A and NB from B, around the 512 of local memory, have one in common?"
  (declare (type (unsigned-byte 32) a na b nb))
  (or (< (logand (- b a) 511) na) (< (logand (- a b) 511) nb)))

(defun gs-own-p (d)
  "may the primitive of D read a texel in a page it writes? Whole rows of pages, so never no when it does"
  (declare (type gd d))
  (if (= (gd-tme d) 0)
      nil
      (let* ((psm (gd-tpsm d)) (wide (or (= psm #x13) (= psm #x14))) (across (if wide (ash (gd-tbw d) -1) (gd-tbw d)))
             (ph (case psm ((#x02 #x0A #x32 #x3A #x13) 64) (#x14 128) (t 32)))
             ;; the last texel that GS-WRAP can give: a region clamp whose MIN is the larger gives that
             (mu (case (gd-wms d) (2 (max (gd-minu d) (gd-maxu d))) (3 (logior (gd-minu d) (gd-maxu d))) (t (- (gd-tw d) 1))))
             (mv (case (gd-wmt d) (2 (max (gd-minv d) (gd-maxv d))) (3 (logior (gd-minv d) (gd-maxv d))) (t (- (gd-th d) 1))))
             (tex (ash (gd-tbp d) -5)) (nt (+ (* (floor mv ph) across) (ash mu (if wide -7 -6)) 2))
             (y1 (max 0 (gd-scy1 d))) (x1 (max 0 (gd-scx1 d))))
        (declare (type (unsigned-byte 32) across ph mu mv tex nt y1 x1))
        (flet ((target (bp fpsm)
                 (declare (type (unsigned-byte 32) bp) (type (unsigned-byte 8) fpsm))
                 (gs-pages-meet-p tex nt (ash bp -5) (+ (* (floor y1 (if (>= (logand fpsm 15) 2) 64 32)) (gd-fbw d))
                                                        (ash x1 -6) 1))))
          (or (target (gd-fbp d) (gd-fpsm d))
              (and (= (gd-zte d) 1) (= (gd-zmsk d) 0) (target (gd-zbp d) (gd-zpsm d))))))))

(defun gs-own-page (g psm bp bw x y)
  "the page of pixel (X, Y) of a target (a 32-, 24- or 16-bit buffer at a page) in *GS-AFTER*, before its first use"
  (declare (type gsm g) (type (unsigned-byte 8) psm) (type (unsigned-byte 32) bp bw x y))
  (let ((p (logand (+ (ash bp -5) (* (ash (logand y 2047) (if (>= (logand psm 15) 2) -6 -5)) bw) (ash (logand x 2047) -6)) 511)))
    (declare (type (unsigned-byte 32) p))
    (when (= (aref *gs-own* p) 0)
      (setf (aref *gs-own* p) 1 (aref *gs-own-list* *gs-own-n*) p)
      (setq *gs-own-n* (+ *gs-own-n* 1))
      (let ((from (gsm-mem g)) (to (gsm-mem *gs-after*)) (at (* 2048 p)))
        (declare (type (unsigned-byte 32) at))
        (dotimes (i 2048) (setf (aref to (+ at i)) (aref from (+ at i)))))))
  nil)

(defun gs-own-done (g)
  "the primitive is drawn: the pages it wrote come back from *GS-AFTER*"
  (declare (type gsm g))
  (let ((from (gsm-mem *gs-after*)) (to (gsm-mem g)))
    (dotimes (k *gs-own-n*)
      (let* ((p (aref *gs-own-list* k)) (at (* 2048 p)))
        (declare (type (unsigned-byte 32) p at))
        (dotimes (i 2048) (setf (aref to (+ at i)) (aref from (+ at i))))
        (setf (aref *gs-own* p) 0))))
  (setq *gs-own-n* 0)
  nil)

;;; ---- the pixel pipeline ------------------------------------------------------------------------

(defun gs-dither (d x y)
  "DIMX's value for pixel (X, Y): signed 3 bits"
  (declare (type gd d) (type (unsigned-byte 32) x y))
  (let ((v (ldb (byte 3 (+ (* 16 (logand y 3)) (* 4 (logand x 3)))) (gd-dimx d))))
    (if (>= v 4) (- v 8) v)))

(defmacro gs-blend-sel (sel s dd)
  `(case ,sel (0 ,s) (1 ,dd) (t 0)))

(defun gs-pixel (g d x y z color fog)
  "the pixel pipeline for pixel (X, Y) with depth Z, colour COLOR (A8B8G8R8, after the
   texture function) and fog FOG"
  (declare (type gsm g) (type gd d) (type (signed-byte 32) x y) (type (unsigned-byte 32) z color)
           (type (unsigned-byte 8) fog))
  ;; scissor and scan mask
  (when (or (< x (gd-scx0 d)) (> x (gd-scx1 d)) (< y (gd-scy0 d)) (> y (gd-scy1 d))
            (and (= (gd-scanmsk d) 2) (= (logand y 1) 0)) (and (= (gd-scanmsk d) 3) (= (logand y 1) 1)))
    (return-from gs-pixel nil))
  (let* ((r (ldb (byte 8 0) color)) (gg (ldb (byte 8 8) color)) (b (ldb (byte 8 16) color))
         (a (ldb (byte 8 24) color)) (fpsm (gd-fpsm d))
         (write-fb 1) (write-z (if (or (= (gd-zte d) 0) (= (gd-zmsk d) 1)) 0 1)) (rgb-only 0)
         (ux (wrap 32 x)) (uy (wrap 32 y))
         (own (gd-own d)) (to (if (= own 1) *gs-after* g)))      ; the memory its target is in
    (declare (type gsm to) (type (unsigned-byte 32) r gg b a) (type (unsigned-byte 1) write-fb write-z rgb-only))
    ;; fog: C = (F C + (255 - F) FOGCOL) >> 8
    (when (= (gd-fge d) 1)
      (let ((fc (gd-fogcol d)))
        (setq r (ash (+ (* fog r) (* (- 255 fog) (ldb (byte 8 0) fc))) -8)
              gg (ash (+ (* fog gg) (* (- 255 fog) (ldb (byte 8 8) fc))) -8)
              b (ash (+ (* fog b) (* (- 255 fog) (ldb (byte 8 16) fc))) -8))))
    ;; alpha test
    (when (= (gd-ate d) 1)
      (let* ((ar (gd-aref d))
             (pass (case (gd-atst d)
                     (0 nil) (1 t) (2 (< a ar)) (3 (<= a ar)) (4 (= a ar)) (5 (>= a ar)) (6 (> a ar))
                     (t (/= a ar)))))
        (unless pass
          (case (gd-afail d)
            (0 (return-from gs-pixel nil))
            (1 (setq write-z 0))
            (2 (setq write-fb 0))
            (t (setq write-z 0 rgb-only 1))))))
    ;; destination alpha test, depth test
    ;; the destination is read only when something needs it: blending, the destination alpha
    ;; test, a write mask (or RGB_ONLY's); otherwise the write replaces the pixel's bits
    (when (= own 1)
      (gs-own-page g fpsm (gd-fbp d) (gd-fbw d) ux uy)
      (when (= (gd-zte d) 1) (gs-own-page g (gd-zpsm d) (gd-zbp d) (gd-fbw d) ux uy)))
    (let* ((fw (gd-fbw d)) (fbp (gd-fbp d))
           (dst (if (or (= (gd-abe d) 1) (= (gd-date d) 1) (/= (gd-fbmsk d) 0) (= rgb-only 1))
                    (gs-read-pixel to fpsm fbp fw ux uy)
                    0)))
      (when (= (gd-date d) 1)
        (let ((bit (if (or (= fpsm #x02) (= fpsm #x0A)) (ldb (byte 1 15) dst) (ldb (byte 1 31) dst))))
          (unless (or (= fpsm #x01) (= bit (gd-datm d)))
            (return-from gs-pixel nil))))
      (when (= (gd-zte d) 1)
        (let* ((zpsm (gd-zpsm d))
               (zv (case zpsm (#x30 z) (#x31 (min z #xFFFFFF)) (t (min z #xFFFF))))
               (zd (gs-read-pixel to zpsm (gd-zbp d) fw ux uy)))
          (setq z zv)
          (case (gd-ztst d)
            (0 (return-from gs-pixel nil))
            (1)
            (2 (when (< zv zd) (return-from gs-pixel nil)))
            (t (when (<= zv zd) (return-from gs-pixel nil))))))
      (when (= write-z 1)
        (gs-write-pixel to (gd-zpsm d) (gd-zbp d) fw ux uy z))
      (when (= write-fb 0)
        (return-from gs-pixel nil))
      ;; blending: Cv = ((A - B) * C >> 7) + D
      (let* ((dc (gs-color32 fpsm dst))
             (ad (if (or (= fpsm #x01) (= fpsm #x31)) #x80 (ldb (byte 8 24) dc)))
             (cr r) (cg gg) (cb b))
        (declare (type (signed-byte 32) cr cg cb))
        (when (and (= (gd-abe d) 1) (or (= (gd-pabe d) 0) (logbitp 7 a)))
          (let ((c (case (gd-bc d) (0 a) (1 ad) (t (gd-bfix d)))))
            (setq cr (+ (ash (* (- (gs-blend-sel (gd-ba d) r (ldb (byte 8 0) dc))
                                   (gs-blend-sel (gd-bb d) r (ldb (byte 8 0) dc))) c) -7)
                        (gs-blend-sel (gd-bd d) r (ldb (byte 8 0) dc)))
                  cg (+ (ash (* (- (gs-blend-sel (gd-ba d) gg (ldb (byte 8 8) dc))
                                   (gs-blend-sel (gd-bb d) gg (ldb (byte 8 8) dc))) c) -7)
                        (gs-blend-sel (gd-bd d) gg (ldb (byte 8 8) dc)))
                  cb (+ (ash (* (- (gs-blend-sel (gd-ba d) b (ldb (byte 8 16) dc))
                                   (gs-blend-sel (gd-bb d) b (ldb (byte 8 16) dc))) c) -7)
                        (gs-blend-sel (gd-bd d) b (ldb (byte 8 16) dc))))))
        (when (and (= (gd-dthe d) 1) (or (= fpsm #x02) (= fpsm #x0A)))
          (let ((dv (gs-dither d ux uy)))
            (setq cr (+ cr dv) cg (+ cg dv) cb (+ cb dv))))
        (if (= (gd-clamp d) 1)
            (setq cr (satu 8 cr) cg (satu 8 cg) cb (satu 8 cb))
            (setq cr (logand cr 255) cg (logand cg 255) cb (logand cb 255)))
        (let* ((oa (if (= (gd-fba d) 1) (logior a #x80) a))
               (out (logior cr (ash cg 8) (ash cb 16) (ash oa 24)))
               (mask (if (= rgb-only 1) (logior (gd-fbmsk d) #xFF000000) (gd-fbmsk d))))
          (declare (type (unsigned-byte 32) out mask))
          (case fpsm
            ((#x02 #x0A)
             (let* ((v16 (logior (ash cr -3) (ash (ash cg -3) 5) (ash (ash cb -3) 10) (ash (ash oa -7) 15)))
                    (m16 (logior (ldb (byte 5 3) mask) (ash (ldb (byte 5 11) mask) 5)
                                 (ash (ldb (byte 5 19) mask) 10) (ash (ldb (byte 1 31) mask) 15))))
               (gs-write-pixel to fpsm fbp fw ux uy (logior (logand dst m16) (logand v16 (logand (lognot m16) #xFFFF))))))
            (t (gs-write-pixel to fpsm fbp fw ux uy
                               (logior (logand dst mask) (logand out (wrap 32 (lognot mask))))))))
        (setf (gsm-pixels g) (wrap 64 (+ (gsm-pixels g) 1))))))
  nil)

;;; ---- shading a pixel: texture and texture function --------------------------------------------

(defun gs-texel-at (g d u v)
  "the texel at (U, V) (whole texels, unwrapped) as A8B8G8R8"
  (declare (type gsm g) (type gd d) (type (signed-byte 64) u v))
  (gs-texel g d (gs-wrap u (gd-tw d) (gd-wms d) (gd-minu d) (gd-maxu d))
            (gs-wrap v (gd-th d) (gd-wmt d) (gd-minv d) (gd-maxv d))))

(defun gs-bilinear (g d u v)
  "the texel at (U, V) in sixteenths of a texel, filtered: the four texels around the point
   (centres at half a texel) weighted by its 4-bit fractions [GSUM] \"TEX1\" LINEAR"
  (declare (type gsm g) (type gd d) (type (signed-byte 64) u v))
  (let* ((u8 (- u 8)) (v8 (- v 8)) (u0 (ash u8 -4)) (v0 (ash v8 -4)) (fu (logand u8 15)) (fv (logand v8 15))
         (t00 (gs-texel-at g d u0 v0)) (t10 (gs-texel-at g d (+ u0 1) v0))
         (t01 (gs-texel-at g d u0 (+ v0 1))) (t11 (gs-texel-at g d (+ u0 1) (+ v0 1)))
         (out 0))
    (declare (type (unsigned-byte 32) out))
    (dotimes (k 4)
      (let ((sh (* 8 k)))
        (setq out (logior out (ash (ash (+ (* (- 16 fu) (- 16 fv) (ldb (byte 8 sh) t00)) (* fu (- 16 fv) (ldb (byte 8 sh) t10))
                                           (* (- 16 fu) fv (ldb (byte 8 sh) t01)) (* fu fv (ldb (byte 8 sh) t11)))
                                        -8)
                                   sh)))))
    out))

(defun gs-shade (g d color u v)
  "COLOR (A8B8G8R8, the vertex colour) through the texture at (U, V) (sixteenths of a texel,
   unwrapped) and TFX: the nearest texel, or the bilinear filter with TEX1.MMAG (minification
   and mipmaps are not modelled: MMAG serves every size)"
  (declare (type gsm g) (type gd d) (type (unsigned-byte 32) color) (type (signed-byte 64) u v))
  (if (= (gd-tme d) 0)
      color
      (let* ((t32 (if (= (gd-mmag d) 1) (gs-bilinear g d u v) (gs-texel-at g d (ash u -4) (ash v -4))))
             (fr (ldb (byte 8 0) color)) (fg (ldb (byte 8 8) color)) (fb (ldb (byte 8 16) color))
             (fa (ldb (byte 8 24) color))
             (tr (ldb (byte 8 0) t32)) (tg (ldb (byte 8 8) t32)) (tb (ldb (byte 8 16) t32))
             (ta (ldb (byte 8 24) t32)) (tcc (gd-tcc d)))
        (case (gd-tfx d)
          (0 (logior (satu 8 (ash (* fr tr) -7)) (ash (satu 8 (ash (* fg tg) -7)) 8)
                     (ash (satu 8 (ash (* fb tb) -7)) 16)
                     (ash (if (= tcc 1) (satu 8 (ash (* fa ta) -7)) fa) 24)))
          (1 (logior (logand t32 #xFFFFFF) (ash (if (= tcc 1) ta fa) 24)))
          (2 (logior (satu 8 (+ (ash (* fr tr) -7) fa)) (ash (satu 8 (+ (ash (* fg tg) -7) fa)) 8)
                     (ash (satu 8 (+ (ash (* fb tb) -7) fa)) 16)
                     (ash (if (= tcc 1) (satu 8 (+ ta fa)) fa) 24)))
          (t (logior (satu 8 (+ (ash (* fr tr) -7) fa)) (ash (satu 8 (+ (ash (* fg tg) -7) fa)) 8)
                     (ash (satu 8 (+ (ash (* fb tb) -7) fa)) 16)
                     (ash (if (= tcc 1) ta fa) 24)))))))

(defun gs-texel-floor (tc)
  "a texel coordinate TC (sixteenths) rounded down, past 2^30 either way held there, so CLAMP's mode decides
   the texel as for any coordinate past the texture; a quotient no comparison orders (an infinity over an
   infinity: past range both ways, no side to take) 0"
  (declare (type single-float tc))
  (cond ((< (abs tc) 1073741824.0) (floor tc))
        ((> tc 0.0) 1073741824)
        ((< tc 0.0) -1073741824)
        (t 0)))

(defun gs-texcoord (d s q size)
  "an ST coordinate S / Q as a texel coordinate (in sixteenths, as UV's) of a texture SIZE texels across"
  (declare (type gd d) (type single-float s q) (type (unsigned-byte 32) size))
  (declare (ignore d))
  (gs-texel-floor (if (= q 0.0) 0.0 (* (/ s q) (float (* 16 size) 1.0)))))

;;; ---- primitives -------------------------------------------------------------------------------

(defmacro gs-chan (c i) `(float (ldb (byte 8 ,i) ,c) 1.0))

(defun gs-lerp-color (c0 c1 c2 w1 w2)
  "the colour C0 + W1 (C1 - C0) + W2 (C2 - C0), channel by channel: from one vertex by the other two's
   differences, so that three vertices of one colour give exactly it at each pixel (three weights rounded apart
   do not add up to 1)"
  (declare (type (unsigned-byte 32) c0 c1 c2) (type single-float w1 w2))
  (let ((out 0))
    (declare (type (unsigned-byte 32) out))
    (dotimes (k 4)
      (let* ((sh (* 8 k)) (b0 (float (ldb (byte 8 sh) c0) 1.0))
             (v (+ b0 (* w1 (- (float (ldb (byte 8 sh) c1) 1.0) b0)) (* w2 (- (float (ldb (byte 8 sh) c2) 1.0) b0))))
             (iv (satu 8 (floor v))))
        (setq out (logior out (ash iv sh)))))
    out))

(defun gs-plane (v0 d1 d2 e1 e2 area)
  "V0 + (E1 D1 + E2 D2) / AREA, rounded down: what a triangle's vertices give a pixel, from the value at vertex 0, the
   other two's differences from it, and the areas E1 and E2 that the pixel makes with the edges beside those two. The
   quotient in whole numbers, so every processor and every GPU can have the same one (floats missed it by one step
   in one colour of 100000 and one depth of 20 million, and gave one pixel in 26 of a sprite drawn texel for pixel the
   texel beside its own). Inside the triangle E1 + E2 is at most AREA, itself below 2^35: the sum is below AREA times the
   largest difference, which 64 bits hold for a colour and for a texel's place, and for a depth while AREA is below 2^31"
  (declare (type (unsigned-byte 32) v0) (type (signed-byte 64) d1 d2 e1 e2 area))
  (the (unsigned-byte 32)
       (+ v0 (if (or (< area #x80000000) (< (max (abs d1) (abs d2)) 65536))
                 (floor (the (signed-byte 64) (+ (* e1 d1) (* e2 d2))) area)
                 (floor (+ (* (the (signed-byte 128) e1) d1) (* (the (signed-byte 128) e2) d2)) area)))))

(defun gs-plane-color (c0 c1 c2 e1 e2 area)
  "GS-PLANE of the vertices' colours C0 C1 C2, channel by channel"
  (declare (type (unsigned-byte 32) c0 c1 c2) (type (signed-byte 64) e1 e2 area))
  (let ((out 0))
    (declare (type (unsigned-byte 32) out))
    (dotimes (k 4)
      (let* ((sh (* 8 k)) (b0 (ldb (byte 8 sh) c0)))
        (setq out (logior out (ash (gs-plane b0 (- (ldb (byte 8 sh) c1) b0) (- (ldb (byte 8 sh) c2) b0) e1 e2 area) sh)))))
    out))

(defun gs-sprite (g d)
  "a sprite: the rectangle between vertices 0 and 1, attributes of vertex 1, coordinates interpolated: U and V, which
   are whole sixteenths of a texel, as GS-PLANE has them across one side; S and T, which are floats, in floats"
  (declare (type gsm g) (type gd d))
  (let* ((vx (gsm-vx g)) (vy (gsm-vy g)) (fst (gd-fst d))
         (l (if (> (aref vx 0) (aref vx 1)) 1 0)) (r (- 1 l)) (top (if (> (aref vy 0) (aref vy 1)) 1 0)) (low (- 1 top))
         (x0 (aref vx l)) (y0 (aref vy top)) (x1 (aref vx r)) (y1 (aref vy low))
         (z (aref (gsm-vz g) 1)) (c (aref (gsm-vc g) 1)) (f (aref (gsm-vf g) 1))
         (px0 (max (gd-scx0 d) (ash (+ x0 15) -4))) (px1 (min (+ 1 (gd-scx1 d)) (ash (+ x1 15) -4)))
         (py0 (max (gd-scy0 d) (ash (+ y0 15) -4))) (py1 (min (+ 1 (gd-scy1 d)) (ash (+ y1 15) -4)))
         (dx (max 1 (- x1 x0))) (dy (max 1 (- y1 y0)))
         (u0 (aref (gsm-vu g) l)) (u1 (aref (gsm-vu g) r)) (v0 (aref (gsm-vv g) top)) (v1 (aref (gsm-vv g) low))
         (q (max 1.0e-30 (aref (gsm-vq g) 1)))
         (s0 (/ (aref (gsm-vs g) l) q)) (s1 (/ (aref (gsm-vs g) r) q)) (t0 (/ (aref (gsm-vt g) top) q)) (t1 (/ (aref (gsm-vt g) low) q)))
    (declare (type (unsigned-byte 8) l r top low) (type (signed-byte 32) x0 y0 x1 y1 px0 px1 py0 py1 dx dy))
    (macrolet ((across (k size whole0 whole1 float0 float1 extent)      ; the coordinate K sixteenths of a pixel into a side SIZE long
                 `(if (= fst 1)
                      (gs-plane ,whole0 (- ,whole1 ,whole0) 0 ,k 0 ,size)
                      (gs-texel-floor (* (+ ,float0 (* (- ,float1 ,float0) (/ (float ,k 1.0) (float ,size 1.0))))
                                         (float (* 16 (,extent d)) 1.0))))))
      (loop for py from py0 below py1 do
        (let* ((ky (- (* py 16) y0)) (iv (across ky dy v0 v1 t0 t1 gd-th)))
          (declare (type (signed-byte 32) ky iv))
          (loop for px from px0 below px1 do
            (let* ((kx (- (* px 16) x0)) (iu (across kx dx u0 u1 s0 s1 gd-tw)))
              (declare (type (signed-byte 32) kx iu))
              (gs-pixel g d px py z (gs-shade g d c iu iv) f)))))))
  nil)

(defun gs-edge (ax ay bx by px py)
  "twice the signed area of (A, B, P): positive when P is to the left of A -> B (y down)"
  (declare (type (signed-byte 32) ax ay bx by px py))
  (the (signed-byte 64) (- (* (the (signed-byte 32) (- bx ax)) (the (signed-byte 32) (- py ay)))
                          (* (the (signed-byte 32) (- by ay)) (the (signed-byte 32) (- px ax))))))

(defun gs-top-left-p (ax ay bx by)
  "is the edge A -> B of a triangle of positive area (GS-EDGE's sign, y down: the inside is on the edge's right
   hand) a top or left edge: a horizontal one that runs right, or one that runs up. A triangle's rows are then
   those from its top's ceiling to under its bottom's, as [PCSX2] GSRasterizer.cpp DrawTriangle has them"
  (declare (type (signed-byte 32) ax ay bx by))
  (or (and (= ay by) (> bx ax)) (> ay by)))

(defun gs-triangle (g d)
  "a triangle of vertices 0, 1, 2"
  (declare (type gsm g) (type gd d))
  (let* ((vx (gsm-vx g)) (vy (gsm-vy g))
         (i1 1) (i2 2)
         (area (gs-edge (aref vx 0) (aref vy 0) (aref vx 1) (aref vy 1) (aref vx 2) (aref vy 2))))
    (declare (type (unsigned-byte 8) i1 i2))
    (when (= area 0) (return-from gs-triangle nil))
    (when (< area 0) (setq i1 2 i2 1 area (- area)))
    (let* ((x0 (aref vx 0)) (y0 (aref vy 0)) (x1 (aref vx i1)) (y1 (aref vy i1)) (x2 (aref vx i2)) (y2 (aref vy i2))
           (bx0 (max (gd-scx0 d) (ash (+ (min x0 x1 x2) 15) -4)))
           (bx1 (min (gd-scx1 d) (ash (max x0 x1 x2) -4)))
           (by0 (max (gd-scy0 d) (ash (+ (min y0 y1 y2) 15) -4)))
           (by1 (min (gd-scy1 d) (ash (max y0 y1 y2) -4)))
           (tl0 (gs-top-left-p x1 y1 x2 y2)) (tl1 (gs-top-left-p x2 y2 x0 y0)) (tl2 (gs-top-left-p x0 y0 x1 y1))
           (fa (float area 1.0)) (fst (gd-fst d)) (gouraud (gd-iip d)) (tme (gd-tme d))
           (weighed (or (and (= tme 1) (= fst 0)) (= (gd-fge d) 1)))      ; the fog, S, T and Q are weighed in floats
           (c0 (aref (gsm-vc g) 0)) (c1 (aref (gsm-vc g) i1)) (c2 (aref (gsm-vc g) i2))
           ;; flat: the colour of the vertex that kicked, the last queued, however the triangle is wound
           (cf (aref (gsm-vc g) 2)))
      (loop for py from by0 to by1 do
        (loop for px from bx0 to bx1 do
          (let* ((sx (the (signed-byte 32) (* px 16))) (sy (the (signed-byte 32) (* py 16)))
                 (e0 (gs-edge x1 y1 x2 y2 sx sy)) (e1 (gs-edge x2 y2 x0 y0 sx sy)) (e2 (gs-edge x0 y0 x1 y1 sx sy)))
            (when (and (or (> e0 0) (and (= e0 0) tl0)) (or (> e1 0) (and (= e1 0) tl1))
                       (or (> e2 0) (and (= e2 0) tl2)))
              (let* ((w0 (if weighed (/ (float e0 1.0) fa) 0.0)) (w1 (if weighed (/ (float e1 1.0) fa) 0.0))
                     (w2 (if weighed (/ (float e2 1.0) fa) 0.0))
                     (z0 (aref (gsm-vz g) 0))
                     (z (gs-plane z0 (- (aref (gsm-vz g) i1) z0) (- (aref (gsm-vz g) i2) z0) e1 e2 area))
                     (color (if (= gouraud 1) (gs-plane-color c0 c1 c2 e1 e2 area) cf))
                     (fog (satu 8 (floor (+ (* w0 (float (aref (gsm-vf g) 0) 1.0))
                                            (* w1 (float (aref (gsm-vf g) i1) 1.0))
                                            (* w2 (float (aref (gsm-vf g) i2) 1.0)))))))
                (if (= tme 0)
                    (gs-pixel g d px py z color fog)
                    (if (= fst 1)
                        (let* ((u0 (aref (gsm-vu g) 0)) (v0 (aref (gsm-vv g) 0))
                               (u (gs-plane u0 (- (aref (gsm-vu g) i1) u0) (- (aref (gsm-vu g) i2) u0) e1 e2 area))
                               (v (gs-plane v0 (- (aref (gsm-vv g) i1) v0) (- (aref (gsm-vv g) i2) v0) e1 e2 area)))
                          (gs-pixel g d px py z (gs-shade g d color u v) fog))
                        (let ((s (+ (* w0 (aref (gsm-vs g) 0)) (* w1 (aref (gsm-vs g) i1)) (* w2 (aref (gsm-vs g) i2))))
                              (tt (+ (* w0 (aref (gsm-vt g) 0)) (* w1 (aref (gsm-vt g) i1)) (* w2 (aref (gsm-vt g) i2))))
                              (q (+ (* w0 (aref (gsm-vq g) 0)) (* w1 (aref (gsm-vq g) i1)) (* w2 (aref (gsm-vq g) i2)))))
                          (gs-pixel g d px py z
                                    (gs-shade g d color (gs-texcoord d s q (gd-tw d)) (gs-texcoord d tt q (gd-th d)))
                                    fog)))))))))))
  nil)

(defun gs-line (g d)
  "a line from vertex 0 to vertex 1, its last pixel left out, coordinates interpolated"
  (declare (type gsm g) (type gd d))
  (let* ((x0 (aref (gsm-vx g) 0)) (y0 (aref (gsm-vy g) 0)) (x1 (aref (gsm-vx g) 1)) (y1 (aref (gsm-vy g) 1))
         (n (max 1 (ash (max (abs (- x1 x0)) (abs (- y1 y0))) -4)))
         (c0 (aref (gsm-vc g) 0)) (c1 (aref (gsm-vc g) 1)))
    (dotimes (i n)
      (let* ((w1 (/ (float i 1.0) (float n 1.0))) (w0 (- 1.0 w1))
             (px (ash (+ x0 (floor (* w1 (float (- x1 x0) 1.0))) 8) -4))
             (py (ash (+ y0 (floor (* w1 (float (- y1 y0) 1.0))) 8) -4))
             (z0 (float (aref (gsm-vz g) 0) 1.0d0))
             (z (floor (+ z0 (/ (* (float i 1.0d0) (- (float (aref (gsm-vz g) 1) 1.0d0) z0)) (float n 1.0d0)))))
             (color (if (= (gd-iip d) 1) (gs-lerp-color c0 c1 c1 w1 0.0) c1)))
        (gs-pixel g d px py (max 0 (min #xFFFFFFFF z))
                  (if (= (gd-tme d) 0)
                      color
                      (if (= (gd-fst d) 1)
                          (gs-shade g d color
                                    (floor (+ (* w0 (float (aref (gsm-vu g) 0) 1.0)) (* w1 (float (aref (gsm-vu g) 1) 1.0))))
                                    (floor (+ (* w0 (float (aref (gsm-vv g) 0) 1.0)) (* w1 (float (aref (gsm-vv g) 1) 1.0)))))
                          (let ((q (+ (* w0 (aref (gsm-vq g) 0)) (* w1 (aref (gsm-vq g) 1)))))
                            (gs-shade g d color
                                      (gs-texcoord d (+ (* w0 (aref (gsm-vs g) 0)) (* w1 (aref (gsm-vs g) 1))) q (gd-tw d))
                                      (gs-texcoord d (+ (* w0 (aref (gsm-vt g) 0)) (* w1 (aref (gsm-vt g) 1))) q (gd-th d))))))
                  (aref (gsm-vf g) 1)))))
  nil)

(defun gs-say-drawn (g d n)
  "tell a presenter (GS-WRITTEN) the pixels the primitive of N queued vertices may have written: their
   bounding box, a pixel wider each way, within the scissor; FRAME's, and ZBUF's when depth is written"
  (declare (type gsm g) (type gd d) (type (unsigned-byte 8) n))
  (let ((x0 #x7FFFFFFF) (y0 #x7FFFFFFF) (x1 (- #x7FFFFFFF)) (y1 (- #x7FFFFFFF)))
    (declare (type (signed-byte 32) x0 y0 x1 y1))
    (dotimes (i n)
      (setq x0 (min x0 (aref (gsm-vx g) i)) x1 (max x1 (aref (gsm-vx g) i))
            y0 (min y0 (aref (gsm-vy g) i)) y1 (max y1 (aref (gsm-vy g) i))))
    (let ((px0 (max (gd-scx0 d) (- (ash x0 -4) 1))) (px1 (min (gd-scx1 d) (+ (ash x1 -4) 1)))
          (py0 (max (gd-scy0 d) (- (ash y0 -4) 1))) (py1 (min (gd-scy1 d) (+ (ash y1 -4) 1))))
      (when (and (<= px0 px1) (<= py0 py1))
        (gs-written g (gd-fbp d) (gd-fbw d) (gd-fpsm d) px0 py0 px1 py1)
        (when (and (= (gd-zte d) 1) (= (gd-zmsk d) 0))
          (gs-written g (gd-zbp d) (gd-fbw d) (gd-zpsm d) px0 py0 px1 py1)))))
  nil)

(defun gs-draw-prim (g attr)
  "draw the primitive whose vertices are queued, with attributes ATTR"
  (declare (type gsm g) (type (unsigned-byte 32) attr))
  (gs-setup g attr)
  (gs-state g attr)
  (gs-traced g attr)
  (setf (gsm-prims g) (wrap 64 (+ (gsm-prims g) 1)))
  (let ((elsewhere (gs-drawn-elsewhere g)) (d *gd*))
    (when (= elsewhere 1)
      (setf (gsm-draws g) (wrap 64 (+ (gsm-draws g) 1)))
      (return-from gs-draw-prim nil))
    ;; the reference reads the CLUT a presenter loaded: it comes back first
    (when (and (= (gd-tme d) 1) (gs-indexed-p (gd-tpsm d)))
      (gs-clut-back g))
    (setf (gd-own d) (if (gs-own-p d) 1 0))
    (case (logand attr 7)
      (0 (gs-pixel g d (ash (+ (aref (gsm-vx g) 0) 8) -4) (ash (+ (aref (gsm-vy g) 0) 8) -4)
                   (aref (gsm-vz g) 0)
                   (gs-shade g d (aref (gsm-vc g) 0) (aref (gsm-vu g) 0) (aref (gsm-vv g) 0))
                   (aref (gsm-vf g) 0)))
      ((1 2) (gs-line g d))
      ((3 4 5) (gs-triangle g d))
      (6 (gs-sprite g d)))
    (when (= (gd-own d) 1) (gs-own-done g))
    (unless (= elsewhere 2)
      (gs-say-drawn g d (gs-prim-vertices (logand attr 7)))))
  (setf (gsm-draws g) (wrap 64 (+ (gsm-draws g) 1)))
  nil)

;;; ---- the CLUT ---------------------------------------------------------------------------------

(defun gs-indexed-p (psm)
  "is PSM a CLUT format: PSMT8, PSMT4, PSMT8H, PSMT4HL, PSMT4HH"
  (declare (type (unsigned-byte 8) psm))
  (case psm ((#x13 #x14 #x1B #x24 #x2C) t) (t nil)))

(defsemantics gs gs-clut-control ((cld (unsigned-byte 8)) (cbp (unsigned-byte 32)) (tex0 (unsigned-byte 64)))
  "TEX0's CLD [GSUM] \"TEX0\": 0 no load, 1 load, 2 load and CBP0 <- CBP, 3 load and CBP1 <-
   CBP, 4 load if CBP0 /= CBP (and set it), 5 the same with CBP1"
  (case cld
    (1 (gs-clut-load cpu tex0))
    (2 (set-reg cbp0 cbp) (gs-clut-load cpu tex0))
    (3 (set-reg cbp1 cbp) (gs-clut-load cpu tex0))
    (4 (when (/= (reg cbp0) cbp) (set-reg cbp0 cbp) (gs-clut-load cpu tex0)))
    (5 (when (/= (reg cbp1) cbp) (set-reg cbp1 cbp) (gs-clut-load cpu tex0))))
  nil)

(defun gs-clut-load (g tex0)
  "a CLUT load for the texture of TEX0, when its format has a CLUT: 16 entries (a
   4-bit texture, at CSA * 16) or 256 (8-bit) of format CPSM from local memory: CSM1 as an
   8 x 2 or 16 x 16 block (8-bit indices with bits 3 and 4 exchanged), CSM2 from TEXCLUT's
   position, a row"
  (declare (type gsm g) (type (unsigned-byte 64) tex0))
  (let* ((cbp (gs-field TEX0 cbp tex0)) (psm (gs-field TEX0 psm tex0)) (cpsm (gs-field TEX0 cpsm tex0))
         (csm (gs-field TEX0 csm tex0)) (csa (gs-field TEX0 csa tex0))
         (cpsm-full (if (= cpsm 0) #x00 (if (= cpsm 2) #x02 #x0A))))
    (when (gs-indexed-p psm)
      (let* ((four (= (gs-psm-bits psm) 4)) (n (if four 16 256)) (base (if four (* 16 csa) 0))
             (tc (greg texclut)) (cbw (gs-field TEXCLUT cbw tc)) (cou (gs-field TEXCLUT cou tc))
             (cov (gs-field TEXCLUT cov tc)))
        (setf (gsm-clut-loads g) (wrap 32 (+ (gsm-clut-loads g) 1)))
        ;; a presenter that keeps local memory may load it from its own copy, in its order
        (let ((elsewhere (gs-clut-loaded-elsewhere g csm cbp (if (= csm 0) 1 cbw) cpsm-full (if (= csm 0) 0 (* cou 16))
                                                   (if (= csm 0) 0 cov) (if four 1 0) base)))
          (when (= elsewhere 1)
            (setf (gsm-clut-there g) 1)
            (return-from gs-clut-load nil))
          ;; the entries a 4-bit load leaves are the presenter's
          (gs-clut-back g))
        ;; what it reads: CSM1's 16 x 16 (8 x 2) block at the origin, CSM2's row at TEXCLUT's place
        (if (= csm 0)
            (gs-reading g cbp 1 cpsm-full 0 0 (if four 7 15) (if four 1 15))
            (gs-reading g cbp cbw cpsm-full (* cou 16) cov (+ (* cou 16) n -1) cov))
        (dotimes (i n)
          (let* ((x (if (= csm 0)
                        (if four
                            (logand i 7)
                            (logand (logior (logand i #xE7) (ash (logand i 8) 1) (ash (logand i 16) -1)) 15))
                        (+ (* cou 16) i)))
                 (y (if (= csm 0)
                        (if four
                            (ash i -3)
                            (ash (logior (logand i #xE7) (ash (logand i 8) 1) (ash (logand i 16) -1)) -4))
                        cov)))
            (setf (aref (gsm-clut g) (logand (+ base i) 255))
                  (gs-read-pixel g cpsm-full cbp (if (= csm 0) 1 cbw) x y)))))))
  nil)
