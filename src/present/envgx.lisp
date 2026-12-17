;;;; envgx.lisp - envshade's GX mode: the GameCube's TEV stages of the abstract state as SPIR-V in integers, a fragment shader per state.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; GX's texture environment (TEV-STAGE, TEV-SWAP, TEV-ALPHA in
;;;; src/core/gfx.lisp; src/isa/gx/derive.lisp writes them) drawn with the
;;;; arithmetic of src/isa/gx/raster.lisp, its reference, bit for bit: every
;;;; operand an integer, a b c of 8 bits, d and the registers of 11 bits
;;;; signed, c + (c >> 7) as 256ths, a (256 - c) + b c shifted by the scale,
;;;; rounded by 128 (127 subtracting, 0 halving), >> 8, the bias, the clamp;
;;;; the compares; the swap tables; the constants; the alpha test. The mode
;;;; is in the cache key (PRESENT-GX-KEY), apart from envshade.lisp's float
;;;; stages. The binding contract:
;;;;
;;;;   vertex inputs   location 0 the clip position, 1 colour 0, 2 colour 1
;;;;                   (each channel 0..1), 3-10 texture coordinates 0-7
;;;;                   (s t q), each a vec4; the vertex shader passes
;;;;                   locations 1-10 to outputs 0-9
;;;;   textures        set 0, binding u: texture map u's combined image
;;;;                   sampler (u 0-7), sampled at (s / q, t / q), row 0 of
;;;;                   the image the texture's row 0
;;;;   data block      set 1, binding 2, 32-bit words (ISA.GX:GX-DRAW-WORD):
;;;;                   0-15 the registers PREV, C0-C2 as r g b a (11 bits
;;;;                   signed in the low bits), 16-19 the constants K0-K3
;;;;                   (#xAABBGGRR), 20 the alpha test's references (ref0
;;;;                   bits 0-7, ref1 8-15)
;;;;
;;;; A rasterized colour is its interpolated channel times 255 rounded to the
;;;; nearest, as the reference's; a texel the image's 8-bit value.

(in-package :present)

(declaim (type (simple-array u32 (16)) *gx-reg* *gx-konst*) (type (simple-array u32 (8)) *gx-ras* *gx-tc* *gx-smp*)
         (type (simple-array u32 (4)) *gx-tex*)
         (type u32 *gx-sampled* *gx-ivec4*))
(defparameter *gx-reg* (make-array 16 :element-type 'u32 :initial-element 0))   ; the registers' ids, r g b a each
(defparameter *gx-konst* (make-array 16 :element-type 'u32 :initial-element 0)) ; K0-K3's channels
(defparameter *gx-ras* (make-array 8 :element-type 'u32 :initial-element 0))    ; colour 0 and 1's channels
(defparameter *gx-tc* (make-array 8 :element-type 'u32 :initial-element 0))     ; the texture coordinates' inputs
(defparameter *gx-smp* (make-array 8 :element-type 'u32 :initial-element 0))    ; the samplers' variables
(defparameter *gx-tex* (make-array 4 :element-type 'u32 :initial-element 0))    ; a stage's texel
(defparameter *gx-sampled* 0)
(defparameter *gx-ivec4* 0)

(defun gi (k)
  "an i32 constant of the integer K"
  (declare (type (signed-byte 32) k))
  (isa.spirv:spv-op (es-m) OpConstant *es-i32* :new (ldb (byte 32 0) k)))

(defmacro gop (op a b) `(isa.spirv:spv-op (es-m) ,op *es-i32* :new ,a ,b))
(defun g+ (a b) (declare (type u32 a b)) (gop OpIAdd a b))
(defun g- (a b) (declare (type u32 a b)) (gop OpISub a b))
(defun g* (a b) (declare (type u32 a b)) (gop OpIMul a b))
(defun g& (a b) (declare (type u32 a b)) (gop OpBitwiseAnd a b))
(defun g<< (a n) (declare (type u32 a) (type u8 n)) (if (= n 0) a (gop OpShiftLeftLogical a (gi n))))
(defun g>> (a n) (declare (type u32 a) (type u8 n)) (if (= n 0) a (gop OpShiftRightArithmetic a (gi n))))
(defun gclamp (v lo hi)
  (declare (type u32 v) (type (signed-byte 32) lo hi))
  (isa.spirv:spv-op (es-m) OpExtInst *es-i32* :new *es-glsl* (isa.spirv::glsl-inst SClamp) v (gi lo) (gi hi)))
(defun gselect (c a b) (declare (type u32 c a b)) (isa.spirv:spv-op (es-m) OpSelect *es-i32* :new c a b))
(defmacro gbool (op a b) `(isa.spirv:spv-op (es-m) ,op *es-bool* :new ,a ,b))

(defun gx-f->i8 (f)
  "a channel in 0..1 (an f32 id) as an integer 0-255, times 255 rounded to the nearest"
  (declare (type u32 f))
  (let ((m (es-m)))
    (gclamp (isa.spirv:spv-op m OpConvertFToS *es-i32* :new
                              (es-glsl1 (isa.spirv::glsl-inst Floor) *es-f32*
                                        (es-add 0 (es-mul 0 f (es-fconst #x437F0000)) *es-half*)))
            0 255)))

(defun gx-word-i (k)
  "data word K as an i32"
  (declare (type u32 k))
  (isa.spirv:spv-op (es-m) OpBitcast *es-i32* :new (es-word-at k)))

(defun gx-konst (sel channel)
  "constant selection SEL in channel CHANNEL (0-3) as an i32 id ([DOLPHIN]'s fractions, K0-K3)"
  (declare (type u8 sel) (type (unsigned-byte 2) channel))
  (cond ((< sel 8) (gi (- (* 32 (- 8 sel)) 1)))
        ((< sel 12) (gi 0))
        ((< sel 16) (aref *gx-konst* (+ (* 4 (logand sel 3)) channel)))
        (t (aref *gx-konst* (+ (* 4 (logand sel 3)) (ldb (byte 2 2) sel))))))

(defun gx-color-arg (arg ch ksel)
  "colour operand ARG (GX's 0-15) in channel CH"
  (declare (type u8 arg ksel) (type (unsigned-byte 2) ch))
  (case arg
    ((0 2 4 6) (aref *gx-reg* (+ (* 2 arg) ch)))
    ((1 3 5 7) (aref *gx-reg* (+ (* 2 (- arg 1)) 3)))
    (8 (aref *gx-tex* ch)) (9 (aref *gx-tex* 3))
    (10 (aref *gx-ras* ch)) (11 (aref *gx-ras* 3))
    (12 (gi 255)) (13 (gi 128)) (14 (gx-konst ksel ch)) (t (gi 0))))

(defun gx-alpha-arg (arg ksel)
  (declare (type u8 arg ksel))
  (case arg
    (0 (aref *gx-reg* 3)) (1 (aref *gx-reg* 7)) (2 (aref *gx-reg* 11)) (3 (aref *gx-reg* 15))
    (4 (aref *gx-tex* 3)) (5 (aref *gx-ras* 3)) (6 (gx-konst ksel 3)) (t (gi 0))))

(defun gx-combine (a b c d bias sub scale clamp)
  "one channel: D + ((1 - C) A + C B) + BIAS times SCALE, as the reference's TEV-COMBINE, then clamped"
  (declare (type u32 a b c d) (type u8 bias scale) (type (unsigned-byte 1) sub clamp))
  (let* ((a8 (g& a (gi 255))) (b8 (g& b (gi 255))) (c8 (g& c (gi 255)))
         (cc (g+ c8 (g>> c8 7)))
         (lerp (g+ (g* a8 (g- (gi 256) cc)) (g* b8 cc)))
         (shl (case scale (1 1) (2 2) (t 0)))
         (tmp (g>> (g+ (g<< lerp shl) (gi (cond ((= scale 3) 0) ((= sub 1) 127) (t 128)))) 8))
         (dd (g+ d (gi (case bias (1 128) (2 -128) (t 0)))))
         (res (g+ (g<< dd shl) (if (= sub 1) (g- (gi 0) tmp) tmp))))
    (declare (type u32 a8 b8 c8 cc lerp tmp dd res) (type u8 shl))
    (when (= scale 3) (setq res (g>> res 1)))
    (if (= clamp 1) (gclamp res 0 255) (gclamp res -1024 1023))))

(defun gx-pack (r g b)
  "an integer of 8-bit R G B as (B << 16) | (G << 8) | R"
  (declare (type u32 r g b))
  (g+ (g<< (g& b (gi 255)) 16) (g+ (g<< (g& g (gi 255)) 8) (g& r (gi 255)))))

(defun gx-compare (mode a b ch)
  "whether compare MODE ((scale << 1) | sub) holds in channel CH of colour operands A and B (ids of
   r g b in the arrays' first three places)"
  (declare (type (unsigned-byte 3) mode) (type (simple-array u32 (4)) a b) (type (unsigned-byte 2) ch))
  (case mode
    (0 (gbool OpSGreaterThan (g& (aref a 0) (gi 255)) (g& (aref b 0) (gi 255))))
    (1 (gbool OpIEqual (g& (aref a 0) (gi 255)) (g& (aref b 0) (gi 255))))
    (2 (gbool OpSGreaterThan (gx-pack (aref a 0) (aref a 1) (gi 0)) (gx-pack (aref b 0) (aref b 1) (gi 0))))
    (3 (gbool OpIEqual (gx-pack (aref a 0) (aref a 1) (gi 0)) (gx-pack (aref b 0) (aref b 1) (gi 0))))
    (4 (gbool OpSGreaterThan (gx-pack (aref a 0) (aref a 1) (aref a 2)) (gx-pack (aref b 0) (aref b 1) (aref b 2))))
    (5 (gbool OpIEqual (gx-pack (aref a 0) (aref a 1) (aref a 2)) (gx-pack (aref b 0) (aref b 1) (aref b 2))))
    (6 (gbool OpSGreaterThan (g& (aref a ch) (gi 255)) (g& (aref b ch) (gi 255))))
    (t (gbool OpIEqual (g& (aref a ch) (gi 255)) (g& (aref b ch) (gi 255))))))

(declaim (type (simple-array u32 (4)) *gx-ca* *gx-cb* *gx-out*))
(defparameter *gx-ca* (make-array 4 :element-type 'u32 :initial-element 0))
(defparameter *gx-cb* (make-array 4 :element-type 'u32 :initial-element 0))
(defparameter *gx-out* (make-array 4 :element-type 'u32 :initial-element 0))

(defun gx-texel (g s)
  "stage S's texel into *GX-TEX*: its texture map at its coordinate's (s / q, t / q), or white"
  (declare (type gfx g) (type u8 s))
  (let ((m (es-m)))
    (if (= (gfx-ref g tev-stage s texture-enable) 0)
        (dotimes (i 4) (setf (aref *gx-tex* i) (gi 255)))
        (let* ((v (isa.spirv:spv-op m OpLoad *es-v4* :new (aref *gx-tc* (logand (gfx-ref g tev-stage s coordinate) 7))))
               (q (es-chan v 2))
               (q0 (isa.spirv:spv-op m OpFOrdEqual *es-bool* :new q *es-zero*))
               (qq (es-selectf q0 *es-one* q))
               (st (isa.spirv:spv-op m OpCompositeConstruct *es-v2* :new
                                     (isa.spirv:spv-op m OpFDiv *es-f32* :new (es-chan v 0) qq)
                                     (isa.spirv:spv-op m OpFDiv *es-f32* :new (es-chan v 1) qq)))
               (si (isa.spirv:spv-op m OpLoad *gx-sampled* :new (aref *gx-smp* (logand (gfx-ref g tev-stage s texture) 7))))
               (c (isa.spirv:spv-op m OpImageSampleImplicitLod *es-v4* :new si st)))
          (declare (type u32 v q q0 qq st si c))
          (dotimes (i 4) (setf (aref *gx-tex* i) (gx-f->i8 (es-chan c i)))))))
  nil)

(defun gx-swap (ids table g)
  "IDS (four channel ids) through swap table TABLE"
  (declare (type (simple-array u32 (4)) ids) (type u8 table) (type gfx g))
  (let ((r (aref ids (gfx-ref g tev-swap table r))) (gg (aref ids (gfx-ref g tev-swap table g)))
        (b (aref ids (gfx-ref g tev-swap table b))) (a (aref ids (gfx-ref g tev-swap table a))))
    (declare (type u32 r gg b a))
    (setf (aref ids 0) r (aref ids 1) gg (aref ids 2) b (aref ids 3) a))
  nil)

(declaim (type (simple-array u32 (4)) *gx-rs*))
(defparameter *gx-rs* (make-array 4 :element-type 'u32 :initial-element 0))

(defun gx-stage (g s)
  "TEV stage S: its operands, its colour and alpha results, written to their registers"
  (declare (type gfx g) (type u8 s))
  (gx-texel g s)
  (gx-swap *gx-tex* (gfx-ref g tev-stage s tex-swap) g)
  ;; the rasterized channel, swapped, in *GX-RAS*'s last four places' stead: *GX-RS*
  (let ((ras (gfx-ref g tev-stage s ras)))
    (dotimes (i 4) (setf (aref *gx-rs* i) (if (< ras 2) (aref *gx-ras* (+ (* 4 ras) i)) (gi 0)))))
  (gx-swap *gx-rs* (gfx-ref g tev-stage s ras-swap) g)
  ;; RASC/RASA read *GX-RS*: put them where GX-COLOR-ARG looks, colour 0's places, for this stage
  (let ((keep0 (aref *gx-ras* 0)) (keep1 (aref *gx-ras* 1)) (keep2 (aref *gx-ras* 2)) (keep3 (aref *gx-ras* 3))
        (kc (gfx-ref g tev-stage s konst-color)) (ka (gfx-ref g tev-stage s konst-alpha)))
    (declare (type u32 keep0 keep1 keep2 keep3) (type u8 kc ka))
    (dotimes (i 4) (setf (aref *gx-ras* i) (aref *gx-rs* i)))
    (let ((cbias (gfx-ref g tev-stage s color-bias)) (abias (gfx-ref g tev-stage s alpha-bias))
          (cmode (logior (ash (gfx-ref g tev-stage s color-scale) 1) (gfx-ref g tev-stage s color-sub)))
          (amode (logior (ash (gfx-ref g tev-stage s alpha-scale) 1) (gfx-ref g tev-stage s alpha-sub))))
      (declare (type u8 cbias abias) (type (unsigned-byte 3) cmode amode))
      (dotimes (i 3)
        (setf (aref *gx-ca* i) (gx-color-arg (gfx-ref g tev-stage s color-a) i kc)
              (aref *gx-cb* i) (gx-color-arg (gfx-ref g tev-stage s color-b) i kc)))
      (dotimes (i 3)
        (let ((c (gx-color-arg (gfx-ref g tev-stage s color-c) i kc))
              (d (gx-color-arg (gfx-ref g tev-stage s color-d) i kc)))
          (declare (type u32 c d))
          (setf (aref *gx-out* i)
                (if (= cbias 3)
                    (let ((v (g+ d (gselect (gx-compare cmode *gx-ca* *gx-cb* i) (g& c (gi 255)) (gi 0)))))
                      (declare (type u32 v))
                      (if (= (gfx-ref g tev-stage s color-clamp) 1) (gclamp v 0 255) (gclamp v -1024 1023)))
                    (gx-combine (aref *gx-ca* i) (aref *gx-cb* i) c d cbias (gfx-ref g tev-stage s color-sub)
                                (gfx-ref g tev-stage s color-scale) (gfx-ref g tev-stage s color-clamp))))))
      (let ((a (gx-alpha-arg (gfx-ref g tev-stage s alpha-a) ka)) (b (gx-alpha-arg (gfx-ref g tev-stage s alpha-b) ka))
            (c (gx-alpha-arg (gfx-ref g tev-stage s alpha-c) ka)) (d (gx-alpha-arg (gfx-ref g tev-stage s alpha-d) ka)))
        (declare (type u32 a b c d))
        (setf (aref *gx-out* 3)
              (if (= abias 3)
                  (let* ((hold (if (>= amode 6)
                                   (if (= amode 6)
                                       (gbool OpSGreaterThan (g& a (gi 255)) (g& b (gi 255)))
                                       (gbool OpIEqual (g& a (gi 255)) (g& b (gi 255))))
                                   ;; R8, GR16, BGR24: the colour operands', as the reference's
                                   (gx-compare amode *gx-ca* *gx-cb* 0)))
                         (v (g+ d (gselect hold (g& c (gi 255)) (gi 0)))))
                    (declare (type u32 hold v))
                    (if (= (gfx-ref g tev-stage s alpha-clamp) 1) (gclamp v 0 255) (gclamp v -1024 1023)))
                  (gx-combine a b c d abias (gfx-ref g tev-stage s alpha-sub) (gfx-ref g tev-stage s alpha-scale)
                              (gfx-ref g tev-stage s alpha-clamp))))))
    (setf (aref *gx-ras* 0) keep0 (aref *gx-ras* 1) keep1 (aref *gx-ras* 2) keep2 (aref *gx-ras* 3) keep3))
  ;; the results into their destinations
  (let ((cd (* 4 (logand (gfx-ref g tev-stage s color-dest) 3))) (ad (* 4 (logand (gfx-ref g tev-stage s alpha-dest) 3))))
    (declare (type u8 cd ad))
    (setf (aref *gx-reg* cd) (aref *gx-out* 0) (aref *gx-reg* (+ cd 1)) (aref *gx-out* 1)
          (aref *gx-reg* (+ cd 2)) (aref *gx-out* 2) (aref *gx-reg* (+ ad 3)) (aref *gx-out* 3)))
  nil)

(defun gx-alpha-compare (func a ref)
  "an alpha compare FUNC (GX's 0-7) of the i32 A against REF -> a bool id"
  (declare (type u8 func) (type u32 a ref))
  (let ((m (es-m)))
    (case func
      (0 (isa.spirv:spv-op m OpConstantFalse *es-bool* :new))
      (1 (gbool OpSLessThan a ref)) (2 (gbool OpIEqual a ref)) (3 (gbool OpSLessThanEqual a ref))
      (4 (gbool OpSGreaterThan a ref)) (5 (gbool OpINotEqual a ref)) (6 (gbool OpSGreaterThanEqual a ref))
      (t (isa.spirv:spv-op m OpConstantTrue *es-bool* :new)))))

(defun present-gx-key (g)
  "the hash of what GX's fragment shader of state G is written from, the mode first"
  (declare (type gfx g))
  (let ((h (present-mix #xCBF29CE484222325 #x4758)))      ; "GX": envshade's integer mode
    (declare (type u64 h))
    (setq h (present-mix h (gfx-ref g tev-stage count)))
    (dotimes (s (min 16 (gfx-ref g tev-stage count)))
      (setq h (present-mix h (logior (gfx-ref g tev-stage s color-a) (ash (gfx-ref g tev-stage s color-b) 4)
                                     (ash (gfx-ref g tev-stage s color-c) 8) (ash (gfx-ref g tev-stage s color-d) 12)
                                     (ash (gfx-ref g tev-stage s color-bias) 16) (ash (gfx-ref g tev-stage s color-sub) 18)
                                     (ash (gfx-ref g tev-stage s color-clamp) 19) (ash (gfx-ref g tev-stage s color-scale) 20)
                                     (ash (gfx-ref g tev-stage s color-dest) 22)
                                     (ash (gfx-ref g tev-stage s alpha-a) 24) (ash (gfx-ref g tev-stage s alpha-b) 27)
                                     (ash (gfx-ref g tev-stage s alpha-c) 30) (ash (gfx-ref g tev-stage s alpha-d) 33)
                                     (ash (gfx-ref g tev-stage s alpha-bias) 36) (ash (gfx-ref g tev-stage s alpha-sub) 38)
                                     (ash (gfx-ref g tev-stage s alpha-clamp) 39) (ash (gfx-ref g tev-stage s alpha-scale) 40)
                                     (ash (gfx-ref g tev-stage s alpha-dest) 42))))
      (setq h (present-mix h (logior (gfx-ref g tev-stage s konst-color) (ash (gfx-ref g tev-stage s konst-alpha) 5)
                                     (ash (gfx-ref g tev-stage s ras) 10) (ash (gfx-ref g tev-stage s ras-swap) 13)
                                     (ash (gfx-ref g tev-stage s tex-swap) 15) (ash (gfx-ref g tev-stage s texture) 17)
                                     (ash (gfx-ref g tev-stage s coordinate) 20)
                                     (ash (gfx-ref g tev-stage s texture-enable) 23)))))
    (dotimes (n 4)
      (setq h (present-mix h (logior (gfx-ref g tev-swap n r) (ash (gfx-ref g tev-swap n g) 2)
                                     (ash (gfx-ref g tev-swap n b) 4) (ash (gfx-ref g tev-swap n a) 6)))))
    (present-mix h (logior (gfx-ref g tev-alpha enable) (ash (gfx-ref g tev-alpha compare0) 1)
                           (ash (gfx-ref g tev-alpha compare1) 4) (ash (gfx-ref g tev-alpha logic) 7)))))

(defun present-gx-vertex-shader (m)
  "GX's vertex shader: location 0 to Position, locations 1-10 to outputs 0-9"
  (declare (type isa.spirv::spv-module m))
  (es-header m)
  (let* ((main (isa.spirv::spv-id m))
         (void (isa.spirv:spv-op m OpTypeVoid :new))
         (fn (isa.spirv:spv-op m OpTypeFunction :new void))
         (in (isa.spirv:spv-op m OpTypePointer :new 'Input *es-v4*))
         (out (isa.spirv:spv-op m OpTypePointer :new 'Output *es-v4*))
         (pos (isa.spirv:spv-op-in m :types OpVariable out :new 'Output))
         (i0 (isa.spirv:spv-op-in m :types OpVariable in :new 'Input))
         (i1 (isa.spirv:spv-op-in m :types OpVariable in :new 'Input)) (i2 (isa.spirv:spv-op-in m :types OpVariable in :new 'Input))
         (i3 (isa.spirv:spv-op-in m :types OpVariable in :new 'Input)) (i4 (isa.spirv:spv-op-in m :types OpVariable in :new 'Input))
         (i5 (isa.spirv:spv-op-in m :types OpVariable in :new 'Input)) (i6 (isa.spirv:spv-op-in m :types OpVariable in :new 'Input))
         (i7 (isa.spirv:spv-op-in m :types OpVariable in :new 'Input)) (i8 (isa.spirv:spv-op-in m :types OpVariable in :new 'Input))
         (i9 (isa.spirv:spv-op-in m :types OpVariable in :new 'Input)) (i10 (isa.spirv:spv-op-in m :types OpVariable in :new 'Input))
         (o0 (isa.spirv:spv-op-in m :types OpVariable out :new 'Output)) (o1 (isa.spirv:spv-op-in m :types OpVariable out :new 'Output))
         (o2 (isa.spirv:spv-op-in m :types OpVariable out :new 'Output)) (o3 (isa.spirv:spv-op-in m :types OpVariable out :new 'Output))
         (o4 (isa.spirv:spv-op-in m :types OpVariable out :new 'Output)) (o5 (isa.spirv:spv-op-in m :types OpVariable out :new 'Output))
         (o6 (isa.spirv:spv-op-in m :types OpVariable out :new 'Output)) (o7 (isa.spirv:spv-op-in m :types OpVariable out :new 'Output))
         (o8 (isa.spirv:spv-op-in m :types OpVariable out :new 'Output)) (o9 (isa.spirv:spv-op-in m :types OpVariable out :new 'Output)))
    (isa.spirv:spv-op m OpEntryPoint 'Vertex main "main" i0 i1 i2 i3 i4 i5 i6 i7 i8 i9 i10 pos o0 o1 o2 o3 o4 o5 o6 o7 o8 o9)
    (isa.spirv:spv-op m OpDecorate pos 'BuiltIn 'Position)
    (isa.spirv:spv-op m OpDecorate i0 'Location 0)
    (isa.spirv:spv-op m OpDecorate i1 'Location 1) (isa.spirv:spv-op m OpDecorate i2 'Location 2)
    (isa.spirv:spv-op m OpDecorate i3 'Location 3) (isa.spirv:spv-op m OpDecorate i4 'Location 4)
    (isa.spirv:spv-op m OpDecorate i5 'Location 5) (isa.spirv:spv-op m OpDecorate i6 'Location 6)
    (isa.spirv:spv-op m OpDecorate i7 'Location 7) (isa.spirv:spv-op m OpDecorate i8 'Location 8)
    (isa.spirv:spv-op m OpDecorate i9 'Location 9) (isa.spirv:spv-op m OpDecorate i10 'Location 10)
    (isa.spirv:spv-op m OpDecorate o0 'Location 0) (isa.spirv:spv-op m OpDecorate o1 'Location 1)
    (isa.spirv:spv-op m OpDecorate o2 'Location 2) (isa.spirv:spv-op m OpDecorate o3 'Location 3)
    (isa.spirv:spv-op m OpDecorate o4 'Location 4) (isa.spirv:spv-op m OpDecorate o5 'Location 5)
    (isa.spirv:spv-op m OpDecorate o6 'Location 6) (isa.spirv:spv-op m OpDecorate o7 'Location 7)
    (isa.spirv:spv-op m OpDecorate o8 'Location 8) (isa.spirv:spv-op m OpDecorate o9 'Location 9)
    (isa.spirv:spv-op m OpFunction void main 'None fn)
    (isa.spirv:spv-op m OpLabel :new)
    ;; the CPU's clip coordinates are Vulkan's already (y down, depth 0..1)
    (isa.spirv:spv-op m OpStore pos (isa.spirv:spv-op m OpLoad *es-v4* :new i0))
    (isa.spirv:spv-op m OpStore o0 (isa.spirv:spv-op m OpLoad *es-v4* :new i1))
    (isa.spirv:spv-op m OpStore o1 (isa.spirv:spv-op m OpLoad *es-v4* :new i2))
    (isa.spirv:spv-op m OpStore o2 (isa.spirv:spv-op m OpLoad *es-v4* :new i3))
    (isa.spirv:spv-op m OpStore o3 (isa.spirv:spv-op m OpLoad *es-v4* :new i4))
    (isa.spirv:spv-op m OpStore o4 (isa.spirv:spv-op m OpLoad *es-v4* :new i5))
    (isa.spirv:spv-op m OpStore o5 (isa.spirv:spv-op m OpLoad *es-v4* :new i6))
    (isa.spirv:spv-op m OpStore o6 (isa.spirv:spv-op m OpLoad *es-v4* :new i7))
    (isa.spirv:spv-op m OpStore o7 (isa.spirv:spv-op m OpLoad *es-v4* :new i8))
    (isa.spirv:spv-op m OpStore o8 (isa.spirv:spv-op m OpLoad *es-v4* :new i9))
    (isa.spirv:spv-op m OpStore o9 (isa.spirv:spv-op m OpLoad *es-v4* :new i10))
    (isa.spirv:spv-op m OpReturn)
    (isa.spirv:spv-op m OpFunctionEnd))
  nil)

(defun present-gx-fragment-shader (m g)
  "GX's fragment shader of state G: its TEV stages in integers and its alpha test (see the header)"
  (declare (type isa.spirv::spv-module m) (type gfx g))
  (es-header m)
  (let* ((main (isa.spirv::spv-id m))
         (void (isa.spirv:spv-op m OpTypeVoid :new))
         (fn (isa.spirv:spv-op m OpTypeFunction :new void))
         (in (isa.spirv:spv-op m OpTypePointer :new 'Input *es-v4*))
         (out (isa.spirv:spv-op m OpTypePointer :new 'Output *es-v4*))
         (image (isa.spirv:spv-op m OpTypeImage :new *es-f32* (isa.spirv::spv-enum Dim "2D") 0 0 0 1 'Unknown))
         (sampled (isa.spirv:spv-op m OpTypeSampledImage :new image))
         (psampled (isa.spirv:spv-op m OpTypePointer :new 'UniformConstant sampled))
         (rt (isa.spirv:spv-op m OpTypeRuntimeArray :new *es-u32*))
         (st (isa.spirv:spv-op m OpTypeStruct :new rt))
         (pst (isa.spirv:spv-op m OpTypePointer :new 'Uniform st))
         (c0 (isa.spirv:spv-op-in m :types OpVariable in :new 'Input))
         (c1 (isa.spirv:spv-op-in m :types OpVariable in :new 'Input))
         (o0 (isa.spirv:spv-op-in m :types OpVariable out :new 'Output))
         (n (max 1 (min 16 (gfx-ref g tev-stage count)))))
    (declare (type u32 n))
    (setq *gx-sampled* sampled)
    (dotimes (i 8)
      (setf (aref *gx-tc* i) (isa.spirv:spv-op-in m :types OpVariable in :new 'Input)
            (aref *gx-smp* i) (isa.spirv:spv-op-in m :types OpVariable psampled :new 'UniformConstant)))
    (setq *es-p-u32* (isa.spirv:spv-op m OpTypePointer :new 'Uniform *es-u32*)
          *es-data* (isa.spirv:spv-op-in m :types OpVariable pst :new 'Uniform))
    (setq *es-zero* (es-fconst 0) *es-one* (es-fconst #x3F800000) *es-half* (es-fconst #x3F000000))
    (isa.spirv:spv-op m OpEntryPoint 'Fragment main "main" c0 c1
                      (aref *gx-tc* 0) (aref *gx-tc* 1) (aref *gx-tc* 2) (aref *gx-tc* 3)
                      (aref *gx-tc* 4) (aref *gx-tc* 5) (aref *gx-tc* 6) (aref *gx-tc* 7) o0)
    (isa.spirv:spv-op m OpExecutionMode main 'OriginUpperLeft)
    (isa.spirv:spv-op m OpDecorate c0 'Location 0)
    (isa.spirv:spv-op m OpDecorate c1 'Location 1)
    (dotimes (i 8)
      (isa.spirv:spv-op m OpDecorate (aref *gx-tc* i) 'Location (+ i 2))
      (isa.spirv:spv-op m OpDecorate (aref *gx-smp* i) 'DescriptorSet 0)
      (isa.spirv:spv-op m OpDecorate (aref *gx-smp* i) 'Binding i))
    (isa.spirv:spv-op m OpDecorate o0 'Location 0)
    (isa.spirv:spv-op m OpDecorate rt 'ArrayStride 4)
    (isa.spirv:spv-op m OpMemberDecorate st 0 'Offset 0)
    (isa.spirv:spv-op m OpMemberDecorate st 0 'NonWritable)
    (isa.spirv:spv-op m OpDecorate st 'BufferBlock)
    (isa.spirv:spv-op m OpDecorate *es-data* 'DescriptorSet 1)
    (isa.spirv:spv-op m OpDecorate *es-data* 'Binding 2)
    (isa.spirv:spv-op m OpFunction void main 'None fn)
    (isa.spirv:spv-op m OpLabel :new)
    ;; the rasterized colours, the registers' first values, the constants
    (let ((v0 (isa.spirv:spv-op m OpLoad *es-v4* :new c0)) (v1 (isa.spirv:spv-op m OpLoad *es-v4* :new c1)))
      (declare (type u32 v0 v1))
      (dotimes (i 4)
        (setf (aref *gx-ras* i) (gx-f->i8 (es-chan v0 i)) (aref *gx-ras* (+ i 4)) (gx-f->i8 (es-chan v1 i)))))
    (dotimes (k 16)
      (setf (aref *gx-reg* k) (g>> (g<< (gx-word-i k) 21) 21)))
    (dotimes (k 4)
      (let ((w (gx-word-i (+ 16 k))))
        (declare (type u32 w))
        (dotimes (i 4) (setf (aref *gx-konst* (+ (* 4 k) i)) (g& (g>> w (* 8 i)) (gi 255))))))
    ;; the stages
    (dotimes (s n) (gx-stage g s))
    (let* ((cd (* 4 (logand (gfx-ref g tev-stage (- n 1) color-dest) 3)))
           (ad (* 4 (logand (gfx-ref g tev-stage (- n 1) alpha-dest) 3)))
           (a8 (g& (aref *gx-reg* (+ ad 3)) (gi 255)))
           (scale (es-fconst (f32-bits (/ 1.0 255.0))))
           (result (isa.spirv:spv-op m OpCompositeConstruct *es-v4* :new
                                     (es-mul 0 (isa.spirv:spv-op m OpConvertSToF *es-f32* :new (g& (aref *gx-reg* cd) (gi 255))) scale)
                                     (es-mul 0 (isa.spirv:spv-op m OpConvertSToF *es-f32* :new (g& (aref *gx-reg* (+ cd 1)) (gi 255))) scale)
                                     (es-mul 0 (isa.spirv:spv-op m OpConvertSToF *es-f32* :new (g& (aref *gx-reg* (+ cd 2)) (gi 255))) scale)
                                     (es-mul 0 (isa.spirv:spv-op m OpConvertSToF *es-f32* :new a8) scale))))
      (declare (type u8 cd ad) (type u32 a8 scale result))
      ;; the alpha test: two compares against the references, joined
      (when (= (gfx-ref g tev-alpha enable) 1)
        (let* ((refs (gx-word-i 20))
               (p0 (gx-alpha-compare (gfx-ref g tev-alpha compare0) a8 (g& refs (gi 255))))
               (p1 (gx-alpha-compare (gfx-ref g tev-alpha compare1) a8 (g& (g>> refs 8) (gi 255))))
               (pass (case (gfx-ref g tev-alpha logic)
                       (0 (isa.spirv:spv-op m OpLogicalAnd *es-bool* :new p0 p1))
                       (1 (isa.spirv:spv-op m OpLogicalOr *es-bool* :new p0 p1))
                       (2 (isa.spirv:spv-op m OpLogicalNotEqual *es-bool* :new p0 p1))
                       (t (isa.spirv:spv-op m OpLogicalEqual *es-bool* :new p0 p1))))
               (kill (isa.spirv::spv-id m)) (merge (isa.spirv::spv-id m)))
          (declare (type u32 refs p0 p1 pass kill merge))
          (isa.spirv:spv-op m OpSelectionMerge merge 'None)
          (isa.spirv:spv-op m OpBranchConditional pass merge kill)
          (isa.spirv:spv-op m OpLabel kill)
          (isa.spirv:spv-op m OpKill)
          (isa.spirv:spv-op m OpLabel merge)))
      (isa.spirv:spv-op m OpStore o0 result))
    (isa.spirv:spv-op m OpReturn)
    (isa.spirv:spv-op m OpFunctionEnd))
  nil)

;;; ---- the EFB's copies ----------------------------------------------------------------------------
;;; A copy GX's host keeps on the GPU (src/present/gxvk.lisp) is a draw over the copy's texels, one
;;; fragment each (its texel from FragCoord), with src/isa/gx/copy.lisp's arithmetic in integers:
;;; each pixel the copy reads fetched from the EFB's colour image (set 0, binding 0, no filtering;
;;; outside the EFB its nearest edge pixel), its alpha 255 unless the pixel format is RGBA6_Z24;
;;; the vertical filter over the line above, its own and the one below, weighed by data words 4-6
;;; in 64ths, the copy's first line (word 2) and last (word 3) reading their own line for the one
;;; outside when the copy clamps there; a halving copy the mean of the four pixels a texel halves;
;;; the copy's origin in the EFB words 0 and 1. Location 0 takes the filtered colour, from which
;;; the host writes the copy back to memory as copy.lisp would have; location 1 what a texture of
;;; the copy's own format samples there (the format's encoding, then tex.lisp's decoding), or for
;;; a display copy the colour the VI shows (ISA.GX:XFB-RGB of the pixel's Y' and its pair's Cb and
;;; Cr). Its mode (PRESENT-GX-COPY-KEY): the format bits 0-3, the intensity formats 4, halving 5,
;;; a display copy 6, clamping the top 7 and the bottom 8, the EFB's alpha 9.

(declaim (type u32 *gxc-img* *gxc-iv2* *gxc-top* *gxc-bottom* *gxc-w0* *gxc-w1* *gxc-w2*)
         (type (simple-array u32 (4)) *gxc-pa* *gxc-p* *gxc-pb* *gxc-c* *gxc-c0* *gxc-c1* *gxc-s*))
(defparameter *gxc-img* 0)
(defparameter *gxc-iv2* 0)
(defparameter *gxc-top* 0)
(defparameter *gxc-bottom* 0)
(defparameter *gxc-w0* 0)
(defparameter *gxc-w1* 0)
(defparameter *gxc-w2* 0)
(defparameter *gxc-pa* (make-array 4 :element-type 'u32 :initial-element 0))
(defparameter *gxc-p* (make-array 4 :element-type 'u32 :initial-element 0))
(defparameter *gxc-pb* (make-array 4 :element-type 'u32 :initial-element 0))
(defparameter *gxc-c* (make-array 4 :element-type 'u32 :initial-element 0))     ; the filtered colour
(defparameter *gxc-c0* (make-array 4 :element-type 'u32 :initial-element 0))    ; a display copy's pair
(defparameter *gxc-c1* (make-array 4 :element-type 'u32 :initial-element 0))
(defparameter *gxc-s* (make-array 4 :element-type 'u32 :initial-element 0))     ; what location 1 takes

(defun present-gx-copy-key (mode)
  "the hash a copy shader of MODE (the header's bits) is cached by"
  (declare (type u32 mode))
  (present-mix (present-mix #xCBF29CE484222325 #x47584350) mode))   ; "GXCP"

(defun gor (a b) (declare (type u32 a b)) (gop OpBitwiseOr a b))
(defun gmin (a b)
  (declare (type u32 a b))
  (isa.spirv:spv-op (es-m) OpExtInst *es-i32* :new *es-glsl* (isa.spirv::glsl-inst SMin) a b))

(defun gxc-fetch (x y out alpha)
  "the EFB's pixel (X, Y), i32 ids taken to its nearest edge, as channels 0-255 into OUT; its alpha 255
   unless ALPHA"
  (declare (type u32 x y) (type (simple-array u32 (4)) out) (type (unsigned-byte 1) alpha))
  (let* ((m (es-m))
         (coord (isa.spirv:spv-op m OpCompositeConstruct *gxc-iv2* :new (gclamp x 0 639) (gclamp y 0 527)))
         (v (isa.spirv:spv-op m OpImageFetch *es-v4* :new *gxc-img* coord 'Lod (gi 0))))
    (declare (type u32 coord v))
    (dotimes (i 3) (setf (aref out i) (gx-f->i8 (es-chan v i))))
    (setf (aref out 3) (if (= alpha 1) (gx-f->i8 (es-chan v 3)) (gi 255))))
  nil)

(defun gxc-filtered (sx sy mode out)
  "pixel (SX, SY) of the EFB through the vertical filter (copy.lisp's FILTERED) into OUT"
  (declare (type u32 sx sy mode) (type (simple-array u32 (4)) out))
  (let* ((m (es-m)) (alpha (ldb (byte 1 9) mode))
         (first (gbool OpIEqual sy (gi 0)))
         (same-above (if (logbitp 7 mode)
                         (isa.spirv:spv-op m OpLogicalOr *es-bool* :new first (gbool OpIEqual sy *gxc-top*))
                         first))
         (ya (gselect same-above sy (g- sy (gi 1))))
         (yb (if (logbitp 8 mode) (gselect (gbool OpIEqual sy *gxc-bottom*) sy (g+ sy (gi 1))) (g+ sy (gi 1)))))
    (declare (type u32 first same-above ya yb) (type (unsigned-byte 1) alpha))
    (gxc-fetch sx ya *gxc-pa* alpha)
    (gxc-fetch sx sy *gxc-p* alpha)
    (gxc-fetch sx yb *gxc-pb* alpha)
    (dotimes (i 4)
      (setf (aref out i)
            (gmin (g>> (g+ (g+ (g* *gxc-w0* (aref *gxc-pa* i)) (g* *gxc-w1* (aref *gxc-p* i))) (g* *gxc-w2* (aref *gxc-pb* i)))
                       6)
                  (gi 255)))))
  nil)

(defun gxc-luma (c)
  "Y' of the channels C (copy.lisp's LUMA), clamped"
  (declare (type (simple-array u32 (4)) c))
  (gclamp (g+ (g>> (g+ (g+ (g+ (g* (gi 66) (aref c 0)) (g* (gi 129) (aref c 1))) (g* (gi 25) (aref c 2))) (gi 128)) 8)
              (gi 16))
          0 255))

(defun gxc-chroma (c kr kg kb)
  "a chroma of the channels C: ((KR r + KG g + KB b + 128) >> 8) + 128 (copy.lisp's CHROMA-B, CHROMA-R)"
  (declare (type (simple-array u32 (4)) c) (type (signed-byte 32) kr kg kb))
  (g+ (g>> (g+ (g+ (g+ (g* (gi kr) (aref c 0)) (g* (gi kg) (aref c 1))) (g* (gi kb) (aref c 2))) (gi 128)) 8) (gi 128)))

(defun gx5 (v) (declare (type u32 v)) (gor (g<< v 3) (g>> v 2)))
(defun gx6 (v) (declare (type u32 v)) (gor (g<< v 2) (g>> v 4)))
(defun gx3 (v) (declare (type u32 v)) (gor (gor (g<< v 5) (g<< v 2)) (g>> v 1)))
(defun gx17 (v) (declare (type u32 v)) (g* v (gi 17)))

(defun gxc-set (r g b a)
  (declare (type u32 r g b a))
  (setf (aref *gxc-s* 0) r (aref *gxc-s* 1) g (aref *gxc-s* 2) b (aref *gxc-s* 3) a)
  nil)

(defun gxc-sampled (mode)
  "what a texture of the copy's own format samples for the filtered colour *GXC-C*, into *GXC-S*: the
   intensity formats from Y', the others from the channels (copy.lisp's COPY-TEXEL, tex.lisp's TEX-TEXEL)"
  (declare (type u32 mode))
  (let* ((c *gxc-c*) (fmt (ldb (byte 4 0) mode))
         (r (aref c 0)) (gg (aref c 1)) (b (aref c 2)) (a (aref c 3)))
    (declare (type u32 r gg b a) (type (unsigned-byte 4) fmt))
    (if (logbitp 4 mode)
        (let ((y (gxc-luma c)))
          (declare (type u32 y))
          (case fmt
            (0 (let ((i (gx17 (g>> y 4)))) (gxc-set i i i i)))
            (1 (gxc-set y y y y))
            (2 (let ((i (gx17 (g>> y 4)))) (gxc-set i i i (gx17 (g>> a 4)))))
            (t (gxc-set y y y a))))
        (case fmt
          (0 (let ((i (gx17 (g>> r 4)))) (gxc-set i i i i)))
          ((1 8) (gxc-set r r r r))
          (2 (let ((i (gx17 (g>> r 4)))) (gxc-set i i i (gx17 (g>> a 4)))))
          (3 (gxc-set r r r a))
          (4 (gxc-set (gx5 (g>> r 3)) (gx6 (g>> gg 2)) (gx5 (g>> b 3)) (gi 255)))
          (5 (let ((opaque (gbool OpIEqual a (gi 255))))
               (gxc-set (gselect opaque (gx5 (g>> r 3)) (gx17 (g>> r 4)))
                        (gselect opaque (gx5 (g>> gg 3)) (gx17 (g>> gg 4)))
                        (gselect opaque (gx5 (g>> b 3)) (gx17 (g>> b 4)))
                        (gselect opaque (gi 255) (gx3 (g>> a 5))))))
          (6 (gxc-set r gg b a))
          (7 (gxc-set a a a a))
          (9 (gxc-set gg gg gg gg))
          (t (gxc-set b b b b)))))
  nil)

(defun gxc-shown (odd)
  "the colour the VI shows for this pixel of a display copy (ODD a bool id: the pair's second), its pair
   *GXC-C0* and *GXC-C1*, into *GXC-S* (ISA.GX:XFB-RGB)"
  (declare (type u32 odd))
  (let* ((y0 (gxc-luma *gxc-c0*)) (y1 (gxc-luma *gxc-c1*)) (yy (g- (gselect odd y1 y0) (gi 16)))
         (cb (g- (gclamp (g>> (g+ (gxc-chroma *gxc-c0* -38 -74 112) (gxc-chroma *gxc-c1* -38 -74 112)) 1) 0 255) (gi 128)))
         (cr (g- (gclamp (g>> (g+ (gxc-chroma *gxc-c0* 112 -94 -18) (gxc-chroma *gxc-c1* 112 -94 -18)) 1) 0 255) (gi 128)))
         (c (g* (gi 298) yy)))
    (declare (type u32 y0 y1 yy cb cr c))
    (gxc-set (gclamp (g>> (g+ (g+ c (g* (gi 409) cr)) (gi 128)) 8) 0 255)
             (gclamp (g>> (g+ (g- (g- c (g* (gi 100) cb)) (g* (gi 208) cr)) (gi 128)) 8) 0 255)
             (gclamp (g>> (g+ (g+ c (g* (gi 516) cb)) (gi 128)) 8) 0 255)
             (gi 255)))
  nil)

(defun gxc-store (var ids)
  "the channels IDS (0-255) into the output VAR as a vec4 of 255ths"
  (declare (type u32 var) (type (simple-array u32 (4)) ids))
  (let* ((m (es-m)) (scale (es-fconst (f32-bits (/ 1.0 255.0))))
         (v (isa.spirv:spv-op m OpCompositeConstruct *es-v4* :new
                              (es-mul 0 (isa.spirv:spv-op m OpConvertSToF *es-f32* :new (aref ids 0)) scale)
                              (es-mul 0 (isa.spirv:spv-op m OpConvertSToF *es-f32* :new (aref ids 1)) scale)
                              (es-mul 0 (isa.spirv:spv-op m OpConvertSToF *es-f32* :new (aref ids 2)) scale)
                              (es-mul 0 (isa.spirv:spv-op m OpConvertSToF *es-f32* :new (aref ids 3)) scale))))
    (declare (type u32 scale v))
    (isa.spirv:spv-op m OpStore var v))
  nil)

(defun present-gx-copy-shader (m mode)
  "the fragment shader of a copy of MODE (the section's header)"
  (declare (type isa.spirv::spv-module m) (type u32 mode))
  (es-header m)
  (let* ((main (isa.spirv::spv-id m))
         (void (isa.spirv:spv-op m OpTypeVoid :new))
         (fn (isa.spirv:spv-op m OpTypeFunction :new void))
         (in (isa.spirv:spv-op m OpTypePointer :new 'Input *es-v4*))
         (out (isa.spirv:spv-op m OpTypePointer :new 'Output *es-v4*))
         (image (isa.spirv:spv-op m OpTypeImage :new *es-f32* (isa.spirv::spv-enum Dim "2D") 0 0 0 1 'Unknown))
         (sampled (isa.spirv:spv-op m OpTypeSampledImage :new image))
         (psampled (isa.spirv:spv-op m OpTypePointer :new 'UniformConstant sampled))
         (rt (isa.spirv:spv-op m OpTypeRuntimeArray :new *es-u32*))
         (st (isa.spirv:spv-op m OpTypeStruct :new rt))
         (pst (isa.spirv:spv-op m OpTypePointer :new 'Uniform st))
         (frag (isa.spirv:spv-op-in m :types OpVariable in :new 'Input))
         (efb (isa.spirv:spv-op-in m :types OpVariable psampled :new 'UniformConstant))
         (o0 (isa.spirv:spv-op-in m :types OpVariable out :new 'Output))
         (o1 (isa.spirv:spv-op-in m :types OpVariable out :new 'Output)))
    (setq *gxc-iv2* (isa.spirv:spv-op m OpTypeVector :new *es-i32* 2))
    (setq *es-p-u32* (isa.spirv:spv-op m OpTypePointer :new 'Uniform *es-u32*)
          *es-data* (isa.spirv:spv-op-in m :types OpVariable pst :new 'Uniform))
    (setq *es-zero* (es-fconst 0) *es-one* (es-fconst #x3F800000) *es-half* (es-fconst #x3F000000))
    (isa.spirv:spv-op m OpEntryPoint 'Fragment main "main" frag o0 o1)
    (isa.spirv:spv-op m OpExecutionMode main 'OriginUpperLeft)
    (isa.spirv:spv-op m OpDecorate frag 'BuiltIn 'FragCoord)
    (isa.spirv:spv-op m OpDecorate efb 'DescriptorSet 0)
    (isa.spirv:spv-op m OpDecorate efb 'Binding 0)
    (isa.spirv:spv-op m OpDecorate o0 'Location 0)
    (isa.spirv:spv-op m OpDecorate o1 'Location 1)
    (isa.spirv:spv-op m OpDecorate rt 'ArrayStride 4)
    (isa.spirv:spv-op m OpMemberDecorate st 0 'Offset 0)
    (isa.spirv:spv-op m OpMemberDecorate st 0 'NonWritable)
    (isa.spirv:spv-op m OpDecorate st 'BufferBlock)
    (isa.spirv:spv-op m OpDecorate *es-data* 'DescriptorSet 1)
    (isa.spirv:spv-op m OpDecorate *es-data* 'Binding 2)
    (isa.spirv:spv-op m OpFunction void main 'None fn)
    (isa.spirv:spv-op m OpLabel :new)
    (let* ((fc (isa.spirv:spv-op m OpLoad *es-v4* :new frag))
           (tx (isa.spirv:spv-op m OpConvertFToS *es-i32* :new (es-floor (es-chan fc 0))))
           (ty (isa.spirv:spv-op m OpConvertFToS *es-i32* :new (es-floor (es-chan fc 1))))
           (x0 (gx-word-i 0)) (y0 (gx-word-i 1)))
      (declare (type u32 fc tx ty x0 y0))
      (setq *gxc-img* (isa.spirv:spv-op m OpImage image :new (isa.spirv:spv-op m OpLoad sampled :new efb))
            *gxc-top* (gx-word-i 2) *gxc-bottom* (gx-word-i 3)
            *gxc-w0* (gx-word-i 4) *gxc-w1* (gx-word-i 5) *gxc-w2* (gx-word-i 6))
      (cond ((logbitp 6 mode)
             ;; a display copy: the pixel's pair, its own of the two
             (let* ((px (g+ x0 (g& tx (gi -2)))) (sy (g+ y0 ty))
                    (odd (gbool OpIEqual (g& tx (gi 1)) (gi 1))))
               (declare (type u32 px sy odd))
               (gxc-filtered px sy mode *gxc-c0*)
               (gxc-filtered (g+ px (gi 1)) sy mode *gxc-c1*)
               (dotimes (i 4) (setf (aref *gxc-c* i) (gselect odd (aref *gxc-c1* i) (aref *gxc-c0* i))))
               (gxc-shown odd)))
            ((logbitp 5 mode)
             ;; halving: the mean of four filtered pixels
             (let ((bx (g+ x0 (g<< tx 1))) (by (g+ y0 (g<< ty 1))))
               (declare (type u32 bx by))
               (gxc-filtered bx by mode *gxc-c0*)
               (dotimes (i 4) (setf (aref *gxc-c* i) (aref *gxc-c0* i)))
               (gxc-filtered (g+ bx (gi 1)) by mode *gxc-c0*)
               (dotimes (i 4) (setf (aref *gxc-c* i) (g+ (aref *gxc-c* i) (aref *gxc-c0* i))))
               (gxc-filtered bx (g+ by (gi 1)) mode *gxc-c0*)
               (dotimes (i 4) (setf (aref *gxc-c* i) (g+ (aref *gxc-c* i) (aref *gxc-c0* i))))
               (gxc-filtered (g+ bx (gi 1)) (g+ by (gi 1)) mode *gxc-c0*)
               (dotimes (i 4) (setf (aref *gxc-c* i) (g>> (g+ (aref *gxc-c* i) (aref *gxc-c0* i)) 2)))
               (gxc-sampled mode)))
            (t (gxc-filtered (g+ x0 tx) (g+ y0 ty) mode *gxc-c*)
               (gxc-sampled mode)))
      (gxc-store o0 *gxc-c*)
      (gxc-store o1 *gxc-s*))
    (isa.spirv:spv-op m OpReturn)
    (isa.spirv:spv-op m OpFunctionEnd))
  nil)

(defun present-gx-finish (a device)
  "the module *PRESENT-SPV* holds -> its handle, 0 on failure"
  (declare (type vk-arena a) (type (unsigned-byte 64) device))
  (let ((m *present-spv*) (words *present-spv-words*))
    (let ((n (isa.spirv:spv-finish m words #x00010000)))
      (if (= n 0)
          0
          (let ((code (vk-alloc a "uint32_t" n)))
            (if (= (vka-overflow a) 1)
                0
                (progn
                  (dotimes (i n)
                    (vk-set a "uint32_t" (vk-elt "uint32_t" code i) (aref words i)))
                  (vk-emit-shader-module a device code (* 4 n)))))))))

(defun present-gx-copy-module (a device mode)
  "the fragment shader of a copy of MODE as a module -> its handle, 0 on failure"
  (declare (type vk-arena a) (type (unsigned-byte 64) device) (type u32 mode))
  (present-gx-copy-shader *present-spv* mode)
  (present-gx-finish a device))

(defun present-gx-module (a device g kind)
  "GX's vertex shader (KIND 0) or the fragment shader of state G (KIND 1) as a module -> its handle, 0 on failure"
  (declare (type vk-arena a) (type (unsigned-byte 64) device) (type gfx g) (type u8 kind))
  (if (= kind 0) (present-gx-vertex-shader *present-spv*) (present-gx-fragment-shader *present-spv* g))
  (present-gx-finish a device))
