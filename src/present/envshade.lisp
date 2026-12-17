;;;; envshade.lisp - the texture-environment stages of the abstract state as SPIR-V: a fragment shader per state.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A GPU whose fragments are coloured by fixed-function combiner stages
;;;; says them in the abstract state (src/core/gfx.lisp: ENV-STAGE and
;;;; ENV-BUFFER, FOG of source DEPTH-LUT with FOG-LUT and FOG-DEPTH,
;;;; ALPHA-TEST, textures 0-2, PROCTEX). The presenter draws such a state with a
;;;; fragment shader written from those fields when a pipeline is made: each
;;;; stage's sources, operands and operations as SPIR-V instructions, as
;;;; gfx.lisp says them. Whatever varies per draw and not per pipeline (the
;;;; stages' constants, the buffer's first colour, the fog colour and table,
;;;; the alpha reference) is read from the draw's data block. The vertices are
;;;; already transformed (clip coordinates): the vertex shader passes them on.
;;;;
;;;;   vertex inputs   location 0 the clip position, 1 the colour, 2 texture
;;;;                   coordinates 0 and 1 (s0 t0 s1 t1), 3 texture
;;;;                   coordinate 2 (s2 t2), 4 the normal's quaternion, 5
;;;;                   the view vector (x y z), each a vec4
;;;;   textures        set 0, binding u: unit u's combined image sampler
;;;;                   (u 0-2), sampled at (s, 1 - t): row 0 of the image is
;;;;                   the texture's top
;;;;   data block      set 1, binding 2 (a storage buffer at a dynamic offset,
;;;;                   host-vkp-bind-gcn), 32-bit words: 0-5 the stages'
;;;;                   constants (#xAABBGGRR), 6 the buffer's first colour, 7
;;;;                   the fog colour, 8 the alpha reference (0-255), 9 the
;;;;                   lighting's ambient colour, 16-143 the fog table (the
;;;;                   value in bits 0-15, the signed delta in bits 16-31),
;;;;                   160 + 16 n light n (specular0, specular1, diffuse,
;;;;                   ambient, then as floats the position x y z, the spot
;;;;                   direction x y z, the distance bias and scale), 512 +
;;;;                   256 k lighting table k as the 3DS has it (12-bit
;;;;                   value, 11-bit difference, its sign in bit 23; d0 0,
;;;;                   d1 1, fresnel 3, rb 4, rg 5, rr 6, light n's spot
;;;;                   8 + n, its distance 16 + n), when lighting is on;
;;;;                   6656 on, with the procedural texture on: the noise's
;;;;                   u and v amplitudes, phases and frequencies (f32),
;;;;                   the colour table's width less one and offset (f32),
;;;;                   then its tables (src/isa/pica/proctex.lisp: 896
;;;;                   words)
;;;;
;;;; The channels are computed as floats in [0, 1]; the stages' 8-bit
;;;; integer arithmetic (a / 255 truncated) is not followed bit for bit.
;;;; The lighting is [SCARLETNX]'s src/3ds/gpu/lighting.c (from Azahar's
;;;; sw_lighting.cpp) as SPIR-V, with its shadow and bump map (a texture
;;;; unit's colour, sampled before): the lights, the inputs and the factors
;;;; the state has are chosen when the shader is written.

(in-package :present)

(declaim (type u32 *es-f32* *es-v2* *es-v3* *es-v4* *es-u32* *es-i32* *es-bool* *es-glsl* *es-data* *es-p-u32*
               *es-zero* *es-one* *es-half* *es-zero3* *es-one3* *es-half3*))
(defparameter *es-f32* 0)
(defparameter *es-v2* 0)
(defparameter *es-v3* 0)
(defparameter *es-v4* 0)
(defparameter *es-u32* 0)
(defparameter *es-i32* 0)
(defparameter *es-bool* 0)
(defparameter *es-glsl* 0)
(defparameter *es-data* 0)
(defparameter *es-p-u32* 0)
(defparameter *es-zero* 0)
(defparameter *es-one* 0)
(defparameter *es-half* 0)
(defparameter *es-zero3* 0)
(defparameter *es-one3* 0)
(defparameter *es-half3* 0)

(defmacro es-m () '*present-spv*)

(defun es-fconst (x)
  "an f32 constant of the bits X"
  (declare (type u32 x))
  (isa.spirv:spv-op (es-m) OpConstant *es-f32* :new x))

(defun es-splat3 (c)
  (declare (type u32 c))
  (isa.spirv:spv-op (es-m) OpConstantComposite *es-v3* :new c c c))

(defun es-splat-run (x)
  "a vec3 of the f32 id X in each component"
  (declare (type u32 x))
  (isa.spirv:spv-op (es-m) OpCompositeConstruct *es-v3* :new x x x))

(defun es-ty (vec)
  "the type of a channel value: vec3 (VEC 1) or f32"
  (declare (type u1 vec))
  (if (= vec 1) *es-v3* *es-f32*))

(defun es-add (vec a b) (declare (type u1 vec) (type u32 a b)) (isa.spirv:spv-op (es-m) OpFAdd (es-ty vec) :new a b))
(defun es-sub (vec a b) (declare (type u1 vec) (type u32 a b)) (isa.spirv:spv-op (es-m) OpFSub (es-ty vec) :new a b))
(defun es-mul (vec a b) (declare (type u1 vec) (type u32 a b)) (isa.spirv:spv-op (es-m) OpFMul (es-ty vec) :new a b))
(defun es-min (vec a b)
  (declare (type u1 vec) (type u32 a b))
  (isa.spirv:spv-op (es-m) OpExtInst (es-ty vec) :new *es-glsl* (isa.spirv::glsl-inst FMin) a b))
(defun es-max (vec a b)
  (declare (type u1 vec) (type u32 a b))
  (isa.spirv:spv-op (es-m) OpExtInst (es-ty vec) :new *es-glsl* (isa.spirv::glsl-inst FMax) a b))
(defun es-sat (vec a)
  "A clamped to [0, 1]"
  (declare (type u1 vec) (type u32 a))
  (es-min vec (es-max vec a (if (= vec 1) *es-zero3* *es-zero*)) (if (= vec 1) *es-one3* *es-one*)))

(defun es-sat4 (v)
  "the vec4 V clamped to [0, 1]"
  (declare (type u32 v))
  (let ((m (es-m)))
    (isa.spirv:spv-op m OpExtInst *es-v4* :new *es-glsl* (isa.spirv::glsl-inst FClamp) v
                      (isa.spirv:spv-op m OpConstantComposite *es-v4* :new *es-zero* *es-zero* *es-zero* *es-zero*)
                      (isa.spirv:spv-op m OpConstantComposite *es-v4* :new *es-one* *es-one* *es-one* *es-one*))))

(defun es-word (index)
  "word INDEX (an u32 id) of the data block -> an u32 id"
  (declare (type u32 index))
  (let ((m (es-m)))
    (isa.spirv:spv-op m OpLoad *es-u32* :new
                      (isa.spirv:spv-op m OpAccessChain *es-p-u32* :new *es-data*
                                        (isa.spirv:spv-op m OpConstant *es-i32* :new 0) index))))

(defun es-word-at (k)
  (declare (type u32 k))
  (es-word (isa.spirv:spv-op (es-m) OpConstant *es-u32* :new k)))

(defun es-rgba (w)
  "the colour #xAABBGGRR of u32 id W as a vec4 in [0, 1]"
  (declare (type u32 w))
  (isa.spirv:spv-op (es-m) OpExtInst *es-v4* :new *es-glsl* (isa.spirv::glsl-inst UnpackUnorm4x8) w))

(defun es-rgb (v)
  (declare (type u32 v))
  (isa.spirv:spv-op (es-m) OpVectorShuffle *es-v3* :new v v 0 1 2))

(defun es-chan (v k)
  (declare (type u32 v) (type (unsigned-byte 2) k))
  (isa.spirv:spv-op (es-m) OpCompositeExtract *es-f32* :new v k))

(defun es-color-operand (v operand)
  "the vec3 an env-operand OPERAND takes of the vec4 V"
  (declare (type u32 v operand))
  (let ((m (es-m)))
    (case operand
      (0 (es-rgb v))
      (1 (es-sub 1 *es-one3* (es-rgb v)))
      (2 (isa.spirv:spv-op m OpVectorShuffle *es-v3* :new v v 3 3 3))
      (3 (es-sub 1 *es-one3* (isa.spirv:spv-op m OpVectorShuffle *es-v3* :new v v 3 3 3)))
      (4 (isa.spirv:spv-op m OpVectorShuffle *es-v3* :new v v 0 0 0))
      (5 (es-sub 1 *es-one3* (isa.spirv:spv-op m OpVectorShuffle *es-v3* :new v v 0 0 0)))
      (6 (isa.spirv:spv-op m OpVectorShuffle *es-v3* :new v v 1 1 1))
      (7 (es-sub 1 *es-one3* (isa.spirv:spv-op m OpVectorShuffle *es-v3* :new v v 1 1 1)))
      (8 (isa.spirv:spv-op m OpVectorShuffle *es-v3* :new v v 2 2 2))
      (9 (es-sub 1 *es-one3* (isa.spirv:spv-op m OpVectorShuffle *es-v3* :new v v 2 2 2)))
      (otherwise *es-zero3*))))

(defun es-alpha-operand (v operand)
  "the f32 an env-operand OPERAND takes of the vec4 V"
  (declare (type u32 v operand))
  (case operand
    ((0 2) (es-chan v 3))
    ((1 3) (es-sub 0 *es-one* (es-chan v 3)))
    (4 (es-chan v 0))
    (5 (es-sub 0 *es-one* (es-chan v 0)))
    (6 (es-chan v 1))
    (7 (es-sub 0 *es-one* (es-chan v 1)))
    (8 (es-chan v 2))
    (9 (es-sub 0 *es-one* (es-chan v 2)))
    (otherwise *es-zero*)))

(defun es-combine (vec op a b c)
  "env-op OP of the operands A B C (vec3 when VEC is 1, else f32), clamped to [0, 1]; dot3 is the caller's"
  (declare (type u1 vec) (type u32 op a b c))
  (let ((one (if (= vec 1) *es-one3* *es-one*)) (half (if (= vec 1) *es-half3* *es-half*)))
    (case op
      (0 a)
      (1 (es-mul vec a b))
      (2 (es-sat vec (es-add vec a b)))
      (3 (es-sat vec (es-sub vec (es-add vec a b) half)))
      (4 (es-add vec (es-mul vec a c) (es-mul vec b (es-sub vec one c))))
      (5 (es-sat vec (es-sub vec a b)))
      (8 (es-sat vec (es-add vec (es-mul vec a b) c)))
      (9 (es-mul vec (es-sat vec (es-add vec a b)) c))
      (otherwise (if (= vec 1) *es-zero3* *es-zero*)))))

(defun es-dot3 (a b)
  "4 ((A - 0.5) . (B - 0.5)), clamped to [0, 1] (f32)"
  (declare (type u32 a b))
  (es-sat 0 (es-mul 0 (es-fconst #x40800000)
                    (isa.spirv:spv-op (es-m) OpDot *es-f32* :new (es-sub 1 a *es-half3*) (es-sub 1 b *es-half3*)))))

(defun es-scale (vec x s)
  "X times the stage's scale S (1, 2 or 4), clamped to [0, 1]"
  (declare (type u1 vec) (type u32 x s))
  (if (<= s 1)
      x
      (let ((k (es-fconst (if (= s 2) #x40000000 #x40800000))))
        (es-sat vec (es-mul vec x (if (= vec 1) (es-splat3 k) k))))))

(declaim (type (simple-array u32 (4)) *es-textures*))
(defparameter *es-textures* (make-array 4 :element-type 'u32 :initial-element 0)) ; the units' sampled vec4 ids

(defun es-source (k buffer constant previous color)
  "the vec4 id of env-source K: the iterated COLOR, a texture (*ES-TEXTURES*), the BUFFER, the stage's
   CONSTANT, the PREVIOUS stage's result, the lighting's colours (ES-LIGHTING)"
  (declare (type u32 k buffer constant previous color))
  (case k
    (0 color)
    (1 *es-primary*)
    (2 *es-secondary*)
    ((3 4 5 6) (aref *es-textures* (- k 3)))
    (7 buffer)
    (8 constant)
    (9 previous)
    (otherwise (isa.spirv:spv-op (es-m) OpConstantComposite *es-v4* :new *es-zero* *es-zero* *es-zero* *es-zero*))))

(defun es-compare (op a b)
  "a bool id: A op B (gfx compare-op OP) on f32 ids"
  (declare (type u32 op a b))
  (let ((m (es-m)))
    (case op
      (0 (isa.spirv:spv-op m OpConstantFalse *es-bool* :new))
      (1 (isa.spirv:spv-op m OpFOrdLessThan *es-bool* :new a b))
      (2 (isa.spirv:spv-op m OpFOrdEqual *es-bool* :new a b))
      (3 (isa.spirv:spv-op m OpFOrdLessThanEqual *es-bool* :new a b))
      (4 (isa.spirv:spv-op m OpFOrdGreaterThan *es-bool* :new a b))
      (5 (isa.spirv:spv-op m OpFOrdNotEqual *es-bool* :new a b))
      (6 (isa.spirv:spv-op m OpFOrdGreaterThanEqual *es-bool* :new a b))
      (otherwise (isa.spirv:spv-op m OpConstantTrue *es-bool* :new)))))

;;; ---- fragment lighting --------------------------------------------------------------------------

(declaim (type u32 *es-primary* *es-secondary*))
(defparameter *es-primary* 0)            ; the lighting's colours (vec4 ids), zero without it
(defparameter *es-secondary* 0)

(defun es-u32c (k)
  (declare (type u32 k))
  (isa.spirv:spv-op (es-m) OpConstant *es-u32* :new k))

(defun es-word-f (k)
  "word K of the data block as a float"
  (declare (type u32 k))
  (isa.spirv:spv-op (es-m) OpBitcast *es-f32* :new (es-word-at k)))

(defun es-words3 (k)
  "words K, K + 1, K + 2 of the data block as a vec3"
  (declare (type u32 k))
  (isa.spirv:spv-op (es-m) OpCompositeConstruct *es-v3* :new (es-word-f k) (es-word-f (+ k 1)) (es-word-f (+ k 2))))

(defun es-glsl1 (inst ty a)
  (declare (type u32 inst ty a))
  (isa.spirv:spv-op (es-m) OpExtInst ty :new *es-glsl* inst a))

(defun es-dot (a b) (declare (type u32 a b)) (isa.spirv:spv-op (es-m) OpDot *es-f32* :new a b))
(defun es-norm (v) (declare (type u32 v)) (es-glsl1 (isa.spirv::glsl-inst Normalize) *es-v3* v))
(defun es-v3s (v x) (declare (type u32 v x)) (isa.spirv:spv-op (es-m) OpVectorTimesScalar *es-v3* :new v x))

(defun es-rotate (q v)
  "the vec3 V rotated by the quaternion Q (a vec4: x y z, w): v + 2 cross(q.xyz, cross(q.xyz, v) + v q.w)"
  (declare (type u32 q v))
  (let* ((m (es-m)) (qv (es-rgb q))
         (c (isa.spirv:spv-op m OpExtInst *es-v3* :new *es-glsl* (isa.spirv::glsl-inst Cross) qv v))
         (tt (es-add 1 c (es-v3s v (es-chan q 3))))
         (c2 (isa.spirv:spv-op m OpExtInst *es-v3* :new *es-glsl* (isa.spirv::glsl-inst Cross) qv tt)))
    (es-add 1 v (es-v3s c2 (es-fconst #x40000000)))))

(defun es-lut (table x absolute two-sided scale)
  "lighting table TABLE at the f32 X: absolute (|X| with TWO-SIDED, else max(X, 0)) over 256 entries, or signed
   over -128..127; the entry's value plus its signed difference times the fraction, times SCALE (an f32 id)"
  (declare (type u32 table x absolute two-sided scale))
  (let* ((m (es-m))
         (r (if (= absolute 1)
                (if (= two-sided 1) (es-glsl1 (isa.spirv::glsl-inst FAbs) *es-f32* x) (es-max 0 x *es-zero*))
                x))
         (k (es-fconst (if (= absolute 1) #x43800000 #x43000000)))    ; 256, 128
         (rk (es-mul 0 r k))
         (f (es-min 0 (es-max 0 (es-glsl1 (isa.spirv::glsl-inst Floor) *es-f32* rk)
                              (es-fconst (if (= absolute 1) 0 #xC3000000)))     ; 0, -128
                    (es-fconst (if (= absolute 1) #x437F0000 #x42FE0000))))     ; 255, 127
         (delta (es-sub 0 rk f))
         (index (isa.spirv:spv-op m OpBitwiseAnd *es-u32* :new
                                  (isa.spirv:spv-op m OpBitcast *es-u32* :new (isa.spirv:spv-op m OpConvertFToS *es-i32* :new f))
                                  (es-u32c 255)))
         (e (es-word (isa.spirv:spv-op m OpIAdd *es-u32* :new index (es-u32c (+ 512 (* 256 table))))))
         (value (es-mul 0 (isa.spirv:spv-op m OpConvertUToF *es-f32* :new
                                            (isa.spirv:spv-op m OpBitwiseAnd *es-u32* :new e (es-u32c #xFFF)))
                        (es-fconst (f32-bits (/ 1.0 4095.0)))))
         (diff (es-mul 0 (isa.spirv:spv-op m OpConvertUToF *es-f32* :new
                                           (isa.spirv:spv-op m OpBitwiseAnd *es-u32* :new
                                                             (isa.spirv:spv-op m OpShiftRightLogical *es-u32* :new e (es-u32c 12))
                                                             (es-u32c #x7FF)))
                       (es-fconst (f32-bits (/ 1.0 2047.0)))))
         (negative (isa.spirv:spv-op m OpINotEqual *es-bool* :new
                                     (isa.spirv:spv-op m OpBitwiseAnd *es-u32* :new e (es-u32c #x800000)) (es-u32c 0)))
         (sdiff (isa.spirv:spv-op m OpSelect *es-f32* :new negative (es-sub 0 *es-zero* diff) diff)))
    (es-mul 0 (es-add 0 value (es-mul 0 sdiff delta)) scale)))

(defun es-lut-scale (s)
  "the f32 constant of a table's scale code S"
  (declare (type u32 s))
  (es-fconst (case s (1 #x40000000) (2 #x40800000) (3 #x41000000) (6 #x3E800000) (7 #x3F000000)
               ((4 5) 0) (otherwise #x3F800000))))

(defun es-factor (g k table n l nn v hn tangent spot)
  "factor K's table TABLE for light N at its input (the vec3 ids L, NN, V, the normalized half vector HN,
   TANGENT, the light's SPOT direction)"
  (declare (type gfx g) (type u32 k table n l nn v hn tangent spot))
  (let* ((input (ldb (byte 4 (* 4 k)) (gfx-ref g lighting lut-input)))
         (x (case input
              (0 (es-dot nn hn))
              (1 (es-dot v hn))
              (2 (es-dot nn v))
              (3 (es-dot l nn))
              (4 (es-dot l spot))
              (5 (if (= (gfx-ref g lighting config) 8)
                     (es-dot (es-sub 1 hn (es-v3s nn (es-dot nn hn))) tangent)
                     *es-zero*))
              (otherwise *es-zero*))))
    (es-lut table x (ldb (byte 1 k) (gfx-ref g lighting lut-absolute)) (gfx-ref g light n two-sided)
            (es-lut-scale (ldb (byte 4 (* 4 k)) (gfx-ref g lighting lut-scale))))))

(defun es-lighting (g q view)
  "*ES-PRIMARY* and *ES-SECONDARY* of state G's lights at the interpolated quaternion Q and VIEW (vec3)"
  (declare (type gfx g) (type u32 q view))
  (let* ((m (es-m)) (qn (isa.spirv:spv-op m OpExtInst *es-v4* :new *es-glsl* (isa.spirv::glsl-inst Normalize) q))
         (z3 (isa.spirv:spv-op m OpConstantComposite *es-v3* :new *es-zero* *es-zero* *es-one*))
         (x3 (isa.spirv:spv-op m OpConstantComposite *es-v3* :new *es-one* *es-zero* *es-zero*))
         (bump (gfx-ref g lighting bump))
         ;; the bump map: the texture's colour as a vector in -1..1 [SCARLETNX] (lighting.c)
         (bt (if (= bump 0)
                 0
                 (es-sub 1 (es-v3s (es-rgb (aref *es-textures* (gfx-ref g lighting bump-select))) (es-fconst #x40000000))
                         *es-one3*)))
         (surface (case bump
                    (0 z3)
                    (1 (if (= (gfx-ref g lighting bump-renorm) 1)
                           (let ((bx (es-chan bt 0)) (by (es-chan bt 1)))
                             (isa.spirv:spv-op m OpCompositeConstruct *es-v3* :new bx by
                                               (es-sqrt (es-max 0 (es-sub 0 *es-one* (es-add 0 (es-mul 0 bx bx) (es-mul 0 by by)))
                                                                *es-zero*))))
                           bt))
                    (2 z3)
                    (otherwise *es-zero3*)))
         (stangent (case bump (0 x3) (1 x3) (2 bt) (otherwise *es-zero3*)))
         (nn (es-rotate qn surface))
         (tangent (es-rotate qn stangent))
         ;; the shadow: a texture's colour, maybe inverted
         (mode (gfx-ref g lighting shadow-mode))
         (shadow (if (= (gfx-ref g lighting shadow) 0)
                     0
                     (let ((x (aref *es-textures* (gfx-ref g lighting shadow-select))))
                       (if (logbitp 2 mode)
                           (isa.spirv:spv-op m OpFSub *es-v4* :new
                                             (isa.spirv:spv-op m OpConstantComposite *es-v4* :new *es-one* *es-one* *es-one* *es-one*) x)
                           x))))
         (shadow3 (if (= shadow 0) 0 (es-rgb shadow)))
         (v (es-norm view)) (enable (gfx-ref g lighting lut-enable)) (count (min 8 (gfx-ref g lighting count)))
         (diffuse *es-zero3*) (specular *es-zero3*) (pa *es-one*) (sa *es-one*))
    (declare (type u32 qn z3 x3 bump bt surface stangent nn tangent mode shadow shadow3 v enable count diffuse specular pa sa))
    (dotimes (li count)
      (let* ((n (ldb (byte 3 (* 3 li)) (gfx-ref g lighting order))) (at (+ 160 (* 16 n)))
             (pos (es-words3 (+ at 4)))
             (lv (if (= (gfx-ref g light n directional) 1) pos (es-add 1 pos view)))
             (len (es-glsl1 (isa.spirv::glsl-inst Length) *es-f32* lv))
             (l (es-norm lv))
             (h (es-add 1 v l)) (hn (es-norm h))
             (spotdir (es-words3 (+ at 7)))
             (dist (if (= (gfx-ref g light n distance) 1)
                       (es-lut (+ 16 n) (es-sat 0 (es-add 0 (es-mul 0 (es-word-f (+ at 11)) len) (es-word-f (+ at 10)))) 1 0
                               *es-one*)
                       *es-one*))
             (spot (if (= (gfx-ref g light n spot) 1) (es-factor g 2 (+ 8 n) n l nn v hn tangent spotdir) *es-one*))
             (d0 (if (logbitp 0 enable) (es-factor g 0 0 n l nn v hn tangent spotdir) *es-one*))
             (rr (if (logbitp 6 enable) (es-factor g 6 6 n l nn v hn tangent spotdir) *es-one*))
             (rg (if (logbitp 5 enable) (es-factor g 5 5 n l nn v hn tangent spotdir) rr))
             (rb (if (logbitp 4 enable) (es-factor g 4 4 n l nn v hn tangent spotdir) rr))
             (d1 (if (logbitp 1 enable) (es-factor g 1 1 n l nn v hn tangent spotdir) *es-one*))
             (s0 (es-v3s (es-rgb (es-rgba (es-word-at at))) d0))
             (s1 (es-mul 1 (es-v3s (es-rgb (es-rgba (es-word-at (+ at 1)))) d1)
                         (isa.spirv:spv-op m OpCompositeConstruct *es-v3* :new rr rg rb)))
             (dot (es-dot l nn))
             (d (if (= (gfx-ref g light n two-sided) 1) (es-glsl1 (isa.spirv::glsl-inst FAbs) *es-f32* dot) (es-max 0 dot *es-zero*)))
             (clamp (if (= (gfx-ref g lighting clamp-highlights) 1)
                        (isa.spirv:spv-op m OpSelect *es-f32* :new (isa.spirv:spv-op m OpFOrdEqual *es-bool* :new d *es-zero*)
                                          *es-zero* *es-one*)
                        *es-one*))
             (atten (es-mul 0 dist spot)))
        (declare (type u32 n at pos lv len l h hn spotdir dist spot d0 rr rg rb d1 s0 s1 dot d clamp atten))
        (when (or (= (gfx-ref g light n geometric0) 1) (= (gfx-ref g light n geometric1) 1))
          (let* ((hh (es-dot h h))
                 (geo (isa.spirv:spv-op m OpSelect *es-f32* :new (isa.spirv:spv-op m OpFOrdEqual *es-bool* :new hh *es-zero*)
                                        *es-zero* (es-min 0 (isa.spirv:spv-op m OpFDiv *es-f32* :new d hh) *es-one*))))
            (when (= (gfx-ref g light n geometric0) 1) (setq s0 (es-v3s s0 geo)))
            (when (= (gfx-ref g light n geometric1) 1) (setq s1 (es-v3s s1 geo)))))
        (when (and (= li (- count 1)) (logbitp 3 enable))
          (let ((fr (es-factor g 3 3 n l nn v hn tangent spotdir)))
            (when (logbitp 0 (gfx-ref g lighting fresnel)) (setq pa fr))
            (when (logbitp 1 (gfx-ref g lighting fresnel)) (setq sa fr))))
        (let* ((lit (and (/= shadow 0) (= (gfx-ref g light n shadow) 1)))
               (dterm (es-v3s (es-rgb (es-rgba (es-word-at (+ at 2)))) d))
               (sterm (es-add 1 s0 s1)))
          (declare (type u32 dterm sterm))
          ;; the shadow on the diffuse term (not the ambient) and the specular [SCARLETNX] (lighting.c)
          (when (and lit (logbitp 0 mode)) (setq dterm (es-mul 1 dterm shadow3)))
          (when (and lit (logbitp 1 mode)) (setq sterm (es-mul 1 sterm shadow3)))
          (setq diffuse (es-add 1 diffuse (es-v3s (es-add 1 dterm (es-rgb (es-rgba (es-word-at (+ at 3))))) atten))
                specular (es-add 1 specular (es-v3s sterm (es-mul 0 clamp atten)))))))
    (when (and (/= shadow 0) (logbitp 3 mode))
      (when (logbitp 0 (gfx-ref g lighting fresnel)) (setq pa (es-mul 0 pa (es-chan shadow 3))))
      (when (logbitp 1 (gfx-ref g lighting fresnel)) (setq sa (es-mul 0 sa (es-chan shadow 3)))))
    (setq diffuse (es-sat 1 (es-add 1 diffuse (es-rgb (es-rgba (es-word-at 9))))) specular (es-sat 1 specular))
    (setq *es-primary* (isa.spirv:spv-op m OpCompositeConstruct *es-v4* :new diffuse (es-sat 0 pa))
          *es-secondary* (isa.spirv:spv-op m OpCompositeConstruct *es-v4* :new specular (es-sat 0 sa))))
  nil)

;;; ---- the shadow texture ------------------------------------------------------------------------
;;; A 2D shadow texture (unit 0) holds in each RGBA8 texel the word depth << 8 | strength (the depth in the
;;; texel's r g b, the strength in its a). The texel at (s, t) (nearest: derive.lisp makes the sampler so)
;;; gives its strength in every channel where its depth is not nearer than the fragment's, min(|w|, 1) in 24
;;; bits less the bias (data word 12), else 0. [SCARLETNX] src/3ds/gpu/raster.c shadow_compare (Azahar's
;;; DecodeD24S8Shadow)

(defun es-shadow (si sv tv w)
  "the shadow texture SI at (SV, TV) (the image's coordinates) for the fragment's W -> a vec4 id"
  (declare (type u32 si sv tv w))
  (let* ((m (es-m))
         (texel (isa.spirv:spv-op m OpImageSampleExplicitLod *es-v4* :new si
                                  (isa.spirv:spv-op m OpCompositeConstruct *es-v2* :new sv tv) 'Lod *es-zero*))
         (z (es-sub 0 (es-floor (es-mul 0 (es-min 0 (es-abs w) *es-one*) (es-fconst #x4B7FFFFF)))
                    (es-u->f (es-word-at 12))))
         (k255 (es-fconst #x437F0000))
         (byte0 (es-floor (es-add 0 (es-mul 0 (es-chan texel 0) k255) *es-half*)))
         (byte1 (es-floor (es-add 0 (es-mul 0 (es-chan texel 1) k255) *es-half*)))
         (byte2 (es-floor (es-add 0 (es-mul 0 (es-chan texel 2) k255) *es-half*)))
         (depth (es-add 0 (es-mul 0 byte0 (es-fconst #x47800000)) (es-add 0 (es-mul 0 byte1 (es-fconst #x43800000)) byte2)))
         (r (es-selectf (isa.spirv:spv-op m OpFOrdGreaterThanEqual *es-bool* :new depth z) (es-chan texel 3) *es-zero*)))
    (isa.spirv:spv-op m OpCompositeConstruct *es-v4* :new r r r r)))

;;; ---- the procedural texture --------------------------------------------------------------------
;;; src/isa/pica/proctex.lisp's PICA-PROCTEX as SPIR-V, step by step; the modes (clamps, shifts, combiners,
;;; the noise, the filter, a separate alpha, the coordinates) are the shader's, the numbers and the tables the
;;; data block's (words +ES-PROCTEX+ on: the header)

(defconstant +es-proctex+ 6656)

(declaim (type (simple-array u32 (4)) *es-pt-ch*))
(defparameter *es-pt-ch* (make-array 4 :element-type 'u32 :initial-element 0)) ; the linear filter's channels

(defun es-ui (k) (declare (type u32 k)) (es-u32c k))
(defmacro es-uop (op a b) `(isa.spirv:spv-op (es-m) ,op *es-u32* :new ,a ,b))
(defun es-f->u (x) (declare (type u32 x)) (isa.spirv:spv-op (es-m) OpConvertFToU *es-u32* :new x))
(defun es-u->f (x) (declare (type u32 x)) (isa.spirv:spv-op (es-m) OpConvertUToF *es-f32* :new x))
(defun es-selectf (c a b) (declare (type u32 c a b)) (isa.spirv:spv-op (es-m) OpSelect *es-f32* :new c a b))
(defun es-selectu (c a b) (declare (type u32 c a b)) (isa.spirv:spv-op (es-m) OpSelect *es-u32* :new c a b))
(defun es-floor (x) (declare (type u32 x)) (es-glsl1 (isa.spirv::glsl-inst Floor) *es-f32* x))
(defun es-abs (x) (declare (type u32 x)) (es-glsl1 (isa.spirv::glsl-inst FAbs) *es-f32* x))
(defun es-sqrt (x) (declare (type u32 x)) (es-glsl1 (isa.spirv::glsl-inst Sqrt) *es-f32* x))

(defun es-pt-word (i)
  "word I (an u32 id) of the procedural texture's tables"
  (declare (type u32 i))
  (es-word (es-uop OpIAdd i (es-ui (+ +es-proctex+ 8)))))

(defun es-nibble (lo hi i)
  "entry I (an u32 id, 0-15) of a table of 16 nibbles packed into the constants LO (0-7) and HI (8-15)"
  (declare (type u32 lo hi i))
  (let ((w (es-selectu (isa.spirv:spv-op (es-m) OpUGreaterThanEqual *es-bool* :new i (es-ui 8)) (es-ui hi) (es-ui lo))))
    (es-uop OpBitwiseAnd (es-uop OpShiftRightLogical w (es-uop OpIMul (es-uop OpBitwiseAnd i (es-ui 7)) (es-ui 4)))
            (es-ui 15))))

(defun es-pt-rand1 (v)
  (declare (type u32 v))
  (es-uop OpBitwiseXor
          (es-uop OpBitwiseAnd (es-uop OpIMul (es-uop OpIAdd (es-uop OpUMod v (es-ui 9)) (es-ui 2)) (es-ui 3)) (es-ui 15))
          (es-nibble #xC7948A40 #xB2FBEDF5 (es-uop OpBitwiseAnd (es-uop OpUDiv v (es-ui 9)) (es-ui 15)))))

(defun es-pt-rand2 (x y)
  "NoiseRand2D of the u32 ids X and Y -> an f32 id"
  (declare (type u32 x y))
  (let* ((m (es-m)) (u2 (es-pt-rand1 x)) (v2 (es-pt-rand1 y))
         (v2 (es-uop OpIAdd v2 (es-selectu (isa.spirv:spv-op m OpIEqual *es-bool* :new (es-uop OpBitwiseAnd u2 (es-ui 3)) (es-ui 1))
                                           (es-ui 4) (es-ui 0))))
         (v2 (es-uop OpBitwiseXor v2 (es-uop OpIMul (es-uop OpBitwiseAnd u2 (es-ui 1)) (es-ui 6))))
         (v2 (es-uop OpBitwiseAnd (es-uop OpIAdd v2 (es-uop OpIAdd u2 (es-ui 10))) (es-ui 15)))
         (v2 (es-uop OpBitwiseXor v2 (es-nibble #x54708F2A #xE39D62D5 u2))))
    (es-add 0 (es-fconst #xBF800000) (es-mul 0 (es-u->f v2) (es-fconst (f32-bits (/ 2.0 15.0)))))))

(defun es-pt-lookup (base x)
  "the value table at BASE at the f32 X (proctex.lisp's PT-LOOKUP)"
  (declare (type u32 base x))
  (let* ((m (es-m))
         (c (es-mul 0 (es-max 0 x *es-zero*) (es-fconst #x43000000)))
         (i (isa.spirv:spv-op m OpExtInst *es-u32* :new *es-glsl* (isa.spirv::glsl-inst UMin) (es-f->u c) (es-ui 127)))
         (frac (es-sub 0 c (es-u->f i)))
         (w (es-pt-word (es-uop OpIAdd i (es-ui base))))
         (value (es-mul 0 (es-u->f (es-uop OpBitwiseAnd w (es-ui #xFFF))) (es-fconst (f32-bits (/ 1.0 4095.0)))))
         (diff (es-mul 0 (isa.spirv:spv-op m OpConvertSToF *es-f32* :new
                                           (isa.spirv:spv-op m OpShiftRightArithmetic *es-i32* :new
                                                             (isa.spirv:spv-op m OpBitcast *es-i32* :new
                                                                               (es-uop OpShiftLeftLogical w (es-ui 8)))
                                                             (isa.spirv:spv-op m OpConstant *es-i32* :new 20)))
                       (es-fconst (f32-bits (/ 1.0 4095.0))))))
    (es-add 0 value (es-mul 0 frac diff))))

(defun es-pt-noise (u v)
  (declare (type u32 u v))
  (let* ((x (es-mul 0 (es-mul 0 (es-fconst #x41100000) (es-word-f (+ +es-proctex+ 4)))
                    (es-abs (es-add 0 u (es-word-f (+ +es-proctex+ 2))))))
         (y (es-mul 0 (es-mul 0 (es-fconst #x41100000) (es-word-f (+ +es-proctex+ 5)))
                    (es-abs (es-add 0 v (es-word-f (+ +es-proctex+ 3))))))
         (xi (es-f->u x)) (yi (es-f->u y)) (xi1 (es-uop OpIAdd xi (es-ui 1))) (yi1 (es-uop OpIAdd yi (es-ui 1)))
         (xf (es-sub 0 x (es-u->f xi))) (yf (es-sub 0 y (es-u->f yi)))
         (sum (es-add 0 xf yf))
         (g0 (es-mul 0 (es-pt-rand2 xi yi) sum))
         (g1 (es-mul 0 (es-pt-rand2 xi1 yi) (es-sub 0 sum *es-one*)))
         (g2 (es-mul 0 (es-pt-rand2 xi yi1) (es-sub 0 sum *es-one*)))
         (g3 (es-mul 0 (es-pt-rand2 xi1 yi1) (es-sub 0 sum (es-fconst #x40000000))))
         (xn (es-pt-lookup 0 xf)) (yn (es-pt-lookup 0 yf))
         (nx (es-sub 0 *es-one* xn)) (ny (es-sub 0 *es-one* yn)))
    (es-add 0 (es-mul 0 (es-add 0 (es-mul 0 g0 nx) (es-mul 0 g1 xn)) ny)
            (es-mul 0 (es-add 0 (es-mul 0 g2 nx) (es-mul 0 g3 xn)) yn))))

(defun es-pt-shift (x mode clamp)
  (declare (type u32 x mode clamp))
  (if (or (= mode 1) (= mode 2))
      (let ((i (es-f->u x)))
        (es-mul 0 (es-fconst (if (= clamp 3) #x3F800000 #x3F000000))
                (es-u->f (es-uop OpUMod (es-uop OpUDiv (if (= mode 2) (es-uop OpIAdd i (es-ui 1)) i) (es-ui 2)) (es-ui 2)))))
      *es-zero*))

(defun es-pt-clamp (x mode)
  (declare (type u32 x mode))
  (let ((m (es-m)))
    (case mode
      (0 (es-selectf (isa.spirv:spv-op m OpFOrdGreaterThan *es-bool* :new x *es-one*) *es-zero* x))
      (1 (es-min 0 x *es-one*))
      (2 (es-sub 0 x (es-floor x)))
      (3 (let* ((i (es-f->u x)) (frac (es-sub 0 x (es-u->f i))))
           (es-selectf (isa.spirv:spv-op m OpIEqual *es-bool* :new (es-uop OpUMod i (es-ui 2)) (es-ui 0))
                       frac (es-sub 0 *es-one* frac))))
      (4 (es-selectf (isa.spirv:spv-op m OpFOrdLessThanEqual *es-bool* :new x *es-half*) *es-zero* *es-one*))
      (otherwise x))))

(defun es-pt-combine (u v combiner)
  (declare (type u32 u v combiner))
  (case combiner
    (0 u)
    (1 (es-mul 0 u u))
    (2 v)
    (3 (es-mul 0 v v))
    (4 (es-mul 0 (es-add 0 u v) *es-half*))
    (5 (es-mul 0 (es-add 0 (es-mul 0 u u) (es-mul 0 v v)) *es-half*))
    (6 (es-min 0 (es-sqrt (es-add 0 (es-mul 0 u u) (es-mul 0 v v))) *es-one*))
    (7 (es-min 0 u v))
    (8 (es-max 0 u v))
    (otherwise (es-min 0 (es-mul 0 (es-add 0 (es-mul 0 (es-add 0 u v) *es-half*)
                                            (es-sqrt (es-add 0 (es-mul 0 u u) (es-mul 0 v v))))
                                 *es-half*)
                       *es-one*))))

(defun es-pt-byte (x)
  "the f32 id X truncated to a byte, as a channel in [0, 1]"
  (declare (type u32 x))
  (es-mul 0 (es-u->f (es-uop OpBitwiseAnd (es-f->u (es-max 0 x *es-zero*)) (es-ui 255)))
          (es-fconst (f32-bits (/ 1.0 255.0)))))

(defun es-proctex (g t01 t2)
  "the procedural texture's colour (a vec4 id) at G's coordinates (proctex.lisp's PICA-PROCTEX)"
  (declare (type gfx g) (type u32 t01 t2))
  (let* ((m (es-m)) (k (gfx-ref g proctex coordinate))
         (src (if (= k 2) t2 t01)) (c (if (= k 1) 2 0))
         (uc (gfx-ref g proctex u-clamp)) (vc (gfx-ref g proctex v-clamp))
         (u (es-abs (es-chan src c))) (v (es-abs (es-chan src (+ c 1))))
         (ushift (es-pt-shift v (gfx-ref g proctex u-shift) uc))
         (vshift (es-pt-shift u (gfx-ref g proctex v-shift) vc)))
    (declare (type u32 k src c uc vc u v ushift vshift))
    (when (= (gfx-ref g proctex noise) 1)
      (let ((n (es-pt-noise u v)) (k4095 (es-fconst (f32-bits (/ 1.0 4095.0)))))
        (setq u (es-abs (es-add 0 u (es-mul 0 (es-mul 0 n (es-word-f +es-proctex+)) k4095)))
              v (es-abs (es-add 0 v (es-mul 0 (es-mul 0 n (es-word-f (+ +es-proctex+ 1))) k4095))))))
    (setq u (es-pt-clamp (es-add 0 u ushift) uc) v (es-pt-clamp (es-add 0 v vshift) vc))
    (let* ((value (es-pt-lookup 128 (es-pt-combine u v (gfx-ref g proctex color-combiner))))
           (index (es-max 0 (es-add 0 (es-word-f (+ +es-proctex+ 7)) (es-mul 0 value (es-word-f (+ +es-proctex+ 6))))
                          *es-zero*))
           (rgba
             (if (= (gfx-ref g proctex filter) 1)
                 (let* ((i (isa.spirv:spv-op m OpExtInst *es-u32* :new *es-glsl* (isa.spirv::glsl-inst UMin)
                                             (es-f->u index) (es-ui 255)))
                        (frac (es-sub 0 index (es-u->f i)))
                        (cw (es-pt-word (es-uop OpIAdd i (es-ui 384))))
                        (dw (isa.spirv:spv-op m OpBitcast *es-i32* :new (es-pt-word (es-uop OpIAdd i (es-ui 640)))))
                        (ch *es-pt-ch*))
                   (dotimes (j 4)
                     (setf (aref ch j)
                           (es-pt-byte
                            (es-add 0 (es-u->f (isa.spirv:spv-op m OpBitFieldUExtract *es-u32* :new cw (es-ui (* 8 j)) (es-ui 8)))
                                    (es-mul 0 frac (es-mul 0 (es-fconst #x40000000)
                                                           (isa.spirv:spv-op m OpConvertSToF *es-f32* :new
                                                                             (isa.spirv:spv-op m OpBitFieldSExtract *es-i32* :new dw
                                                                                               (es-ui (* 8 j)) (es-ui 8)))))))))
                   (isa.spirv:spv-op m OpCompositeConstruct *es-v4* :new (aref ch 0) (aref ch 1) (aref ch 2) (aref ch 3)))
                 (es-rgba (es-pt-word (es-uop OpIAdd (isa.spirv:spv-op m OpExtInst *es-u32* :new *es-glsl*
                                                                       (isa.spirv::glsl-inst UMin)
                                                                       (es-f->u (es-add 0 index *es-half*)) (es-ui 255))
                                              (es-ui 384)))))))
      (declare (type u32 value index rgba))
      (if (= (gfx-ref g proctex separate-alpha) 1)
          (let ((a (es-pt-byte (es-mul 0 (es-pt-lookup 256 (es-pt-combine u v (gfx-ref g proctex alpha-combiner)))
                                       (es-fconst #x437F0000)))))
            (isa.spirv:spv-op m OpCompositeInsert *es-v4* :new a rgba 3))
          rgba))))

(defun present-env-key (g)
  "the hash of what the fragment shader of state G is written from"
  (declare (type gfx g))
  (let ((h #xCBF29CE484222325))
    (declare (type u64 h))
    (setq h (present-mix h (gfx-ref g env-stage count)))
    (dotimes (s 6)
      (setq h (present-mix h (logior (gfx-ref g env-stage s color-source0) (ash (gfx-ref g env-stage s color-source1) 4)
                                     (ash (gfx-ref g env-stage s color-source2) 8) (ash (gfx-ref g env-stage s alpha-source0) 12)
                                     (ash (gfx-ref g env-stage s alpha-source1) 16) (ash (gfx-ref g env-stage s alpha-source2) 20)
                                     (ash (gfx-ref g env-stage s color-op) 24) (ash (gfx-ref g env-stage s alpha-op) 28)
                                     (ash (gfx-ref g env-stage s buffer-color) 32) (ash (gfx-ref g env-stage s buffer-alpha) 33))))
      (setq h (present-mix h (logior (gfx-ref g env-stage s color-operand0) (ash (gfx-ref g env-stage s color-operand1) 4)
                                     (ash (gfx-ref g env-stage s color-operand2) 8) (ash (gfx-ref g env-stage s alpha-operand0) 12)
                                     (ash (gfx-ref g env-stage s alpha-operand1) 16) (ash (gfx-ref g env-stage s alpha-operand2) 20)
                                     (ash (gfx-ref g env-stage s color-scale) 24) (ash (gfx-ref g env-stage s alpha-scale) 32)))))
    (dotimes (u 3)
      (setq h (present-mix h (logior (gfx-ref g texture u enable) (ash (gfx-ref g texture u control) 1)
                                     (ash (gfx-ref g texture u kind) 20)))))
    (when (= (gfx-ref g proctex enable) 1)
      (setq h (present-mix h (logior 1 (ash (gfx-ref g proctex coordinate) 1) (ash (gfx-ref g proctex u-clamp) 3)
                                     (ash (gfx-ref g proctex v-clamp) 6) (ash (gfx-ref g proctex color-combiner) 9)
                                     (ash (gfx-ref g proctex alpha-combiner) 13)
                                     (ash (gfx-ref g proctex separate-alpha) 17) (ash (gfx-ref g proctex noise) 18)
                                     (ash (gfx-ref g proctex u-shift) 19) (ash (gfx-ref g proctex v-shift) 21)
                                     (ash (gfx-ref g proctex filter) 23)))))
    (when (= (gfx-ref g lighting enable) 1)
      (setq h (present-mix h (logior 1 (ash (gfx-ref g lighting count) 1) (ash (gfx-ref g lighting config) 5)
                                     (ash (gfx-ref g lighting fresnel) 9) (ash (gfx-ref g lighting clamp-highlights) 11)
                                     (ash (gfx-ref g lighting lut-enable) 12) (ash (gfx-ref g lighting lut-absolute) 20)
                                     (ash (gfx-ref g lighting order) 28))))
      (setq h (present-mix h (logior (gfx-ref g lighting lut-input) (ash (gfx-ref g lighting lut-scale) 32))))
      (setq h (present-mix h (logior (gfx-ref g lighting shadow) (ash (gfx-ref g lighting bump) 1)
                                     (ash (gfx-ref g lighting shadow-select) 3) (ash (gfx-ref g lighting shadow-mode) 5)
                                     (ash (gfx-ref g lighting bump-select) 9) (ash (gfx-ref g lighting bump-renorm) 11))))
      (dotimes (i 8)
        (setq h (present-mix h (logior (gfx-ref g light i directional) (ash (gfx-ref g light i two-sided) 1)
                                       (ash (gfx-ref g light i geometric0) 2) (ash (gfx-ref g light i geometric1) 3)
                                       (ash (gfx-ref g light i spot) 4) (ash (gfx-ref g light i distance) 5)
                                       (ash (gfx-ref g light i shadow) 6))))))
    (present-mix h (logior (gfx-ref g fog enable) (ash (gfx-ref g fog source) 1) (ash (gfx-ref g fog-depth flip) 8)
                           (ash (gfx-ref g alpha-test enable) 9) (ash (gfx-ref g alpha-test compare) 10)))))

(defun es-header (m)
  "capability, memory model, the GLSL import and the common types"
  (declare (type isa.spirv::spv-module m))
  (present-spv-clear m)
  (isa.spirv:spv-op m OpCapability 'Shader)
  (setq *es-glsl* (isa.spirv:spv-op m OpExtInstImport :new "GLSL.std.450"))
  (isa.spirv:spv-op m OpMemoryModel 'Logical 'GLSL450)
  (setq *es-f32* (isa.spirv:spv-op m OpTypeFloat :new 32)
        *es-u32* (isa.spirv:spv-op m OpTypeInt :new 32 0)
        *es-i32* (isa.spirv:spv-op m OpTypeInt :new 32 1)
        *es-bool* (isa.spirv:spv-op m OpTypeBool :new))
  (setq *es-v2* (isa.spirv:spv-op m OpTypeVector :new *es-f32* 2)
        *es-v3* (isa.spirv:spv-op m OpTypeVector :new *es-f32* 3)
        *es-v4* (isa.spirv:spv-op m OpTypeVector :new *es-f32* 4))
  nil)

(defun present-env-vertex-shader (m)
  "the vertex shader: location 0 to Position, locations 1-6 to outputs 0-5"
  (declare (type isa.spirv::spv-module m))
  (es-header m)
  (let* ((main (isa.spirv::spv-id m))
         (void (isa.spirv:spv-op m OpTypeVoid :new))
         (fn (isa.spirv:spv-op m OpTypeFunction :new void))
         (in (isa.spirv:spv-op m OpTypePointer :new 'Input *es-v4*))
         (out (isa.spirv:spv-op m OpTypePointer :new 'Output *es-v4*))
         (i0 (isa.spirv:spv-op-in m :types OpVariable in :new 'Input))
         (i1 (isa.spirv:spv-op-in m :types OpVariable in :new 'Input))
         (i2 (isa.spirv:spv-op-in m :types OpVariable in :new 'Input))
         (i3 (isa.spirv:spv-op-in m :types OpVariable in :new 'Input))
         (i4 (isa.spirv:spv-op-in m :types OpVariable in :new 'Input))
         (i5 (isa.spirv:spv-op-in m :types OpVariable in :new 'Input))
         (i6 (isa.spirv:spv-op-in m :types OpVariable in :new 'Input))
         (pos (isa.spirv:spv-op-in m :types OpVariable out :new 'Output))
         (o0 (isa.spirv:spv-op-in m :types OpVariable out :new 'Output))
         (o1 (isa.spirv:spv-op-in m :types OpVariable out :new 'Output))
         (o2 (isa.spirv:spv-op-in m :types OpVariable out :new 'Output))
         (o3 (isa.spirv:spv-op-in m :types OpVariable out :new 'Output))
         (o4 (isa.spirv:spv-op-in m :types OpVariable out :new 'Output))
         (o5 (isa.spirv:spv-op-in m :types OpVariable out :new 'Output))
         (one (es-fconst #x3F800000)) (minus (es-fconst #xBF800000))
         (flip (isa.spirv:spv-op m OpConstantComposite *es-v4* :new one minus minus one)))
    (isa.spirv:spv-op m OpEntryPoint 'Vertex main "main" i0 i1 i2 i3 i4 i5 i6 pos o0 o1 o2 o3 o4 o5)
    (isa.spirv:spv-op m OpDecorate i0 'Location 0)
    (isa.spirv:spv-op m OpDecorate i1 'Location 1)
    (isa.spirv:spv-op m OpDecorate i2 'Location 2)
    (isa.spirv:spv-op m OpDecorate i3 'Location 3)
    (isa.spirv:spv-op m OpDecorate i4 'Location 4)
    (isa.spirv:spv-op m OpDecorate i5 'Location 5)
    (isa.spirv:spv-op m OpDecorate i6 'Location 6)
    (isa.spirv:spv-op m OpDecorate pos 'BuiltIn 'Position)
    (isa.spirv:spv-op m OpDecorate o0 'Location 0)
    (isa.spirv:spv-op m OpDecorate o1 'Location 1)
    (isa.spirv:spv-op m OpDecorate o2 'Location 2)
    (isa.spirv:spv-op m OpDecorate o3 'Location 3)
    (isa.spirv:spv-op m OpDecorate o4 'Location 4)
    (isa.spirv:spv-op m OpDecorate o5 'Location 5)
    (isa.spirv:spv-op m OpFunction void main 'None fn)
    (isa.spirv:spv-op m OpLabel :new)
    ;; y and z negated: the PICA's clip z runs from 0 to -w, its colour buffer's memory from the top row
    (isa.spirv:spv-op m OpStore pos (isa.spirv:spv-op m OpFMul *es-v4* :new (isa.spirv:spv-op m OpLoad *es-v4* :new i0) flip))
    (isa.spirv:spv-op m OpStore o0 (isa.spirv:spv-op m OpLoad *es-v4* :new i1))
    (isa.spirv:spv-op m OpStore o1 (isa.spirv:spv-op m OpLoad *es-v4* :new i2))
    (isa.spirv:spv-op m OpStore o2 (isa.spirv:spv-op m OpLoad *es-v4* :new i3))
    (isa.spirv:spv-op m OpStore o3 (isa.spirv:spv-op m OpLoad *es-v4* :new i4))
    (isa.spirv:spv-op m OpStore o4 (isa.spirv:spv-op m OpLoad *es-v4* :new i5))
    (isa.spirv:spv-op m OpStore o5 (isa.spirv:spv-op m OpLoad *es-v4* :new i6))
    (isa.spirv:spv-op m OpReturn)
    (isa.spirv:spv-op m OpFunctionEnd))
  nil)

(defun present-env-fragment-shader (m g)
  "the fragment shader of state G's texture-environment stages, fog and alpha test (see the header)"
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
         ;; unit 0 may be a cube
         (cube (if (= (gfx-ref g texture 0 kind) (gfx-code texture-kind cube)) 1 0))
         (sampled0 (if (= cube 1)
                       (isa.spirv:spv-op m OpTypeSampledImage :new
                                         (isa.spirv:spv-op m OpTypeImage :new *es-f32* (isa.spirv::spv-enum Dim "Cube") 0 0 0 1 'Unknown))
                       sampled))
         (psampled0 (if (= cube 1) (isa.spirv:spv-op m OpTypePointer :new 'UniformConstant sampled0) psampled))
         (rt (isa.spirv:spv-op m OpTypeRuntimeArray :new *es-u32*))
         (st (isa.spirv:spv-op m OpTypeStruct :new rt))
         (pst (isa.spirv:spv-op m OpTypePointer :new 'Uniform st))
         (col (isa.spirv:spv-op-in m :types OpVariable in :new 'Input))
         (tc01 (isa.spirv:spv-op-in m :types OpVariable in :new 'Input))
         (tc2 (isa.spirv:spv-op-in m :types OpVariable in :new 'Input))
         (frag (isa.spirv:spv-op-in m :types OpVariable in :new 'Input))
         (quat (isa.spirv:spv-op-in m :types OpVariable in :new 'Input))
         (view (isa.spirv:spv-op-in m :types OpVariable in :new 'Input))
         (tcw (isa.spirv:spv-op-in m :types OpVariable in :new 'Input))
         (o0 (isa.spirv:spv-op-in m :types OpVariable out :new 'Output))
         (s0 (isa.spirv:spv-op-in m :types OpVariable psampled0 :new 'UniformConstant))
         (s1 (isa.spirv:spv-op-in m :types OpVariable psampled :new 'UniformConstant))
         (s2 (isa.spirv:spv-op-in m :types OpVariable psampled :new 'UniformConstant))
         (textures *es-textures*)
         (n (min 6 (gfx-ref g env-stage count))))
    (declare (type u32 n cube))
    (setq *es-p-u32* (isa.spirv:spv-op m OpTypePointer :new 'Uniform *es-u32*)
          *es-data* (isa.spirv:spv-op-in m :types OpVariable pst :new 'Uniform))
    (setq *es-zero* (es-fconst 0) *es-one* (es-fconst #x3F800000) *es-half* (es-fconst #x3F000000))
    (setq *es-zero3* (es-splat3 *es-zero*) *es-one3* (es-splat3 *es-one*) *es-half3* (es-splat3 *es-half*))
    (isa.spirv:spv-op m OpEntryPoint 'Fragment main "main" col tc01 tc2 frag quat view tcw o0)
    (isa.spirv:spv-op m OpExecutionMode main 'OriginUpperLeft)
    (isa.spirv:spv-op m OpDecorate col 'Location 0)
    (isa.spirv:spv-op m OpDecorate tc01 'Location 1)
    (isa.spirv:spv-op m OpDecorate tc2 'Location 2)
    (isa.spirv:spv-op m OpDecorate frag 'BuiltIn 'FragCoord)
    (isa.spirv:spv-op m OpDecorate quat 'Location 3)
    (isa.spirv:spv-op m OpDecorate view 'Location 4)
    (isa.spirv:spv-op m OpDecorate tcw 'Location 5)
    (isa.spirv:spv-op m OpDecorate o0 'Location 0)
    (isa.spirv:spv-op m OpDecorate s0 'DescriptorSet 0)
    (isa.spirv:spv-op m OpDecorate s0 'Binding 0)
    (isa.spirv:spv-op m OpDecorate s1 'DescriptorSet 0)
    (isa.spirv:spv-op m OpDecorate s1 'Binding 1)
    (isa.spirv:spv-op m OpDecorate s2 'DescriptorSet 0)
    (isa.spirv:spv-op m OpDecorate s2 'Binding 2)
    (isa.spirv:spv-op m OpDecorate rt 'ArrayStride 4)
    (isa.spirv:spv-op m OpMemberDecorate st 0 'Offset 0)
    (isa.spirv:spv-op m OpMemberDecorate st 0 'NonWritable)
    (isa.spirv:spv-op m OpDecorate st 'BufferBlock)
    (isa.spirv:spv-op m OpDecorate *es-data* 'DescriptorSet 1)
    (isa.spirv:spv-op m OpDecorate *es-data* 'Binding 2)
    (isa.spirv:spv-op m OpFunction void main 'None fn)
    (isa.spirv:spv-op m OpLabel :new)
    (let* ((color (es-sat4 (isa.spirv:spv-op m OpLoad *es-v4* :new col)))
           (t01 (isa.spirv:spv-op m OpLoad *es-v4* :new tc01))
           (t2 (isa.spirv:spv-op m OpLoad *es-v4* :new tc2))
           (zero4 (isa.spirv:spv-op m OpConstantComposite *es-v4* :new *es-zero* *es-zero* *es-zero* *es-zero*))
           (buffer zero4) (next (es-rgba (es-word-at 6))) (previous zero4))
      (declare (type u32 color t01 t2 zero4 buffer next previous))
      ;; the textures, sampled at (s, 1 - t)
      (dotimes (u 4) (setf (aref textures u) zero4))
      (dotimes (u 3)
        (when (= (gfx-ref g texture u enable) 1)
          (let* ((src (if (= u 0) t01 (if (or (= u 1) (= (gfx-ref g texture u control) 1)) t01 t2)))
                 (k (if (= u 1) 2 (if (and (= u 2) (= (gfx-ref g texture u control) 1)) 2 0)))
                 (sv (es-chan src k))
                 (tv (es-sub 0 *es-one* (es-chan src (+ k 1))))
                 (w (es-chan (isa.spirv:spv-op m OpLoad *es-v4* :new tcw) 0))
                 (kind (gfx-ref g texture u kind))
                 (si (isa.spirv:spv-op m OpLoad (if (= u 0) sampled0 sampled) :new (case u (0 s0) (1 s1) (otherwise s2)))))
            (declare (type u32 src k sv tv w kind si))
            ;; divided by w: a projected texture, a shadow texture that is not orthographic
            (when (and (= u 0) (logbitp 1 (gfx-ref g texture u control)))
              (let ((s (es-chan src k)) (tt (es-chan src (+ k 1))))
                (setq sv (isa.spirv:spv-op m OpFDiv *es-f32* :new s w)
                      tv (es-sub 0 *es-one* (isa.spirv:spv-op m OpFDiv *es-f32* :new tt w)))))
            (setf (aref textures u)
                  (cond ((and (= u 0) (= cube 1))
                         ;; a cube at the direction (s, t, w): the face and its coordinates as Vulkan's [SCARLETNX]
                         ;; (raster.c cube, ConvertCubeCoord); its rows are decoded bottom up (picavk.lisp)
                         (isa.spirv:spv-op m OpImageSampleImplicitLod *es-v4* :new si
                                           (isa.spirv:spv-op m OpCompositeConstruct *es-v3* :new
                                                             (es-chan src 0) (es-chan src 1) w)))
                        ((and (= u 0) (= kind (gfx-code texture-kind d2-shadow)))
                         (es-shadow si sv tv w))
                        (t (isa.spirv:spv-op m OpImageSampleImplicitLod *es-v4* :new si
                                             (isa.spirv:spv-op m OpCompositeConstruct *es-v2* :new sv tv))))))))
      ;; the procedural texture (unit 3)
      (when (= (gfx-ref g proctex enable) 1)
        (setf (aref textures 3) (es-proctex g t01 t2)))
      ;; the lighting colours
      (setq *es-primary* zero4 *es-secondary* zero4)
      (when (= (gfx-ref g lighting enable) 1)
        (es-lighting g (isa.spirv:spv-op m OpLoad *es-v4* :new quat) (es-rgb (isa.spirv:spv-op m OpLoad *es-v4* :new view))))
      ;; the stages
      (dotimes (s n)
        (let* ((constant (es-rgba (es-word-at s)))
               (ca (es-color-operand (es-source (gfx-ref g env-stage s color-source0) buffer constant previous color)
                                     (gfx-ref g env-stage s color-operand0)))
               (cb (es-color-operand (es-source (gfx-ref g env-stage s color-source1) buffer constant previous color)
                                     (gfx-ref g env-stage s color-operand1)))
               (cc (es-color-operand (es-source (gfx-ref g env-stage s color-source2) buffer constant previous color)
                                     (gfx-ref g env-stage s color-operand2)))
               (aa (es-alpha-operand (es-source (gfx-ref g env-stage s alpha-source0) buffer constant previous color)
                                     (gfx-ref g env-stage s alpha-operand0)))
               (ab (es-alpha-operand (es-source (gfx-ref g env-stage s alpha-source1) buffer constant previous color)
                                     (gfx-ref g env-stage s alpha-operand1)))
               (ac (es-alpha-operand (es-source (gfx-ref g env-stage s alpha-source2) buffer constant previous color)
                                     (gfx-ref g env-stage s alpha-operand2)))
               (cop (gfx-ref g env-stage s color-op)) (aop (gfx-ref g env-stage s alpha-op))
               (d (if (or (= cop 6) (= cop 7)) (es-dot3 ca cb) 0))
               (rgb (es-scale 1 (if (or (= cop 6) (= cop 7)) (es-splat-run d) (es-combine 1 cop ca cb cc))
                              (gfx-ref g env-stage s color-scale)))
               (a (es-scale 0 (if (= cop 7) d (es-combine 0 aop aa ab ac)) (gfx-ref g env-stage s alpha-scale)))
               (result (isa.spirv:spv-op m OpCompositeConstruct *es-v4* :new rgb a)))
          (declare (type u32 constant ca cb cc aa ab ac cop aop d rgb a result))
          ;; the buffer the next stage reads is NEXT as it was; then this stage may update NEXT
          (setq buffer next)
          (when (= (gfx-ref g env-stage s buffer-color) 1)
            (setq next (isa.spirv:spv-op m OpVectorShuffle *es-v4* :new result next 0 1 2 7)))
          (when (= (gfx-ref g env-stage s buffer-alpha) 1)
            (setq next (isa.spirv:spv-op m OpVectorShuffle *es-v4* :new next result 0 1 2 7)))
          (setq previous result)))
      ;; fog by the depth's table
      (when (and (= (gfx-ref g fog enable) 1) (= (gfx-ref g fog source) (gfx-code fog-source depth-lut)))
        (let* ((z (es-chan (isa.spirv:spv-op m OpLoad *es-v4* :new frag) 2))
               (d (if (= (gfx-ref g fog-depth flip) 1) (es-sub 0 *es-one* z) z))
               (index (es-mul 0 d (es-fconst #x43000000)))
               (i (es-min 0 (es-max 0 (isa.spirv:spv-op m OpExtInst *es-f32* :new *es-glsl* (isa.spirv::glsl-inst Floor) index)
                                    *es-zero*)
                          (es-fconst #x42FE0000)))
               (f (es-sub 0 index i))
               (e (es-word (isa.spirv:spv-op m OpIAdd *es-u32* :new (isa.spirv:spv-op m OpConvertFToU *es-u32* :new i)
                                             (isa.spirv:spv-op m OpConstant *es-u32* :new 16))))
               (value (isa.spirv:spv-op m OpConvertUToF *es-f32* :new
                                        (isa.spirv:spv-op m OpBitwiseAnd *es-u32* :new e (isa.spirv:spv-op m OpConstant *es-u32* :new #xFFFF))))
               (delta (isa.spirv:spv-op m OpConvertSToF *es-f32* :new
                                        (isa.spirv:spv-op m OpShiftRightArithmetic *es-i32* :new
                                                          (isa.spirv:spv-op m OpBitcast *es-i32* :new e)
                                                          (isa.spirv:spv-op m OpConstant *es-i32* :new 16))))
               (scale (es-fconst (f32-bits (/ 1.0 2047.0))))
               (k (es-sat 0 (es-mul 0 (es-add 0 value (es-mul 0 delta f)) scale)))
               (k3 (isa.spirv:spv-op m OpCompositeConstruct *es-v3* :new k k k))
               (fog (es-rgb (es-rgba (es-word-at 7))))
               (rgb (es-add 1 (es-mul 1 k3 (es-rgb previous)) (es-mul 1 (es-sub 1 *es-one3* k3) fog))))
          (setq previous (isa.spirv:spv-op m OpCompositeConstruct *es-v4* :new rgb (es-chan previous 3)))))
      ;; the alpha test: the alpha in 0..255 against the reference
      (when (= (gfx-ref g alpha-test enable) 1)
        (let* ((a8 (isa.spirv:spv-op m OpExtInst *es-f32* :new *es-glsl* (isa.spirv::glsl-inst Floor)
                                     (es-add 0 (es-mul 0 (es-chan previous 3) (es-fconst #x437F0000)) *es-half*)))
               (ref (isa.spirv:spv-op m OpConvertUToF *es-f32* :new (es-word-at 8)))
               (pass (es-compare (gfx-ref g alpha-test compare) a8 ref))
               (kill (isa.spirv::spv-id m)) (merge (isa.spirv::spv-id m)))
          (isa.spirv:spv-op m OpSelectionMerge merge 'None)
          (isa.spirv:spv-op m OpBranchConditional pass merge kill)
          (isa.spirv:spv-op m OpLabel kill)
          (isa.spirv:spv-op m OpKill)
          (isa.spirv:spv-op m OpLabel merge)))
      (isa.spirv:spv-op m OpStore o0 previous))
    (isa.spirv:spv-op m OpReturn)
    (isa.spirv:spv-op m OpFunctionEnd))
  nil)

(defun present-env-module (a device g kind)
  "the vertex shader (KIND 0) or the fragment shader of state G (KIND 1) as a module -> its handle, 0 on failure"
  (declare (type vk-arena a) (type (unsigned-byte 64) device) (type gfx g) (type u8 kind))
  (let ((m *present-spv*) (words *present-spv-words*))
    (if (= kind 0) (present-env-vertex-shader m) (present-env-fragment-shader m g))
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

(defun present-env-data (p g lut ptlut)
  "the data block (header) into the upload buffer, bound -> 1, or 0 when there is no room; with lighting
   on, the lights and the lighting tables (LUT, 6144 words); with the procedural texture on, its numbers and
   tables (PTLUT, 896 words)"
  (declare (type present p) (type gfx g) (type (simple-array u32 (6144)) lut) (type (simple-array u32 (896)) ptlut))
  ;; the binding's range (present.c's GCN_DATA_BYTES, 16 MB) lies in the chunk
  (present-upload-room p (+ 256 (* 16 1024 1024)))
  (let ((at (logand (+ (pr-upload p) 255) (lognot 255))))
    (declare (type u32 at))
    (when (> (+ at (* 16 1024 1024)) (pr-upload-size p)) (return-from present-env-data 0))
    (dotimes (s 6) (host-vkp-put32 (+ at (* 4 s)) (gfx-ref g env-stage s constant)))
    (host-vkp-put32 (+ at 24) (gfx-ref g env-buffer color))
    (host-vkp-put32 (+ at 28) (logior (gfx-ref g fog r) (ash (gfx-ref g fog g) 8) (ash (gfx-ref g fog b) 16) #xFF000000))
    (host-vkp-put32 (+ at 32) (min 255 (floor (+ (* (gfx-ref g alpha-test reference) 255.0) 0.5))))
    (dotimes (i 128)
      (host-vkp-put32 (+ at 64 (* 4 i))
                      (logior (ldb (byte 16 0) (gfx-ref g fog-lut i value))
                              (ash (ldb (byte 16 0) (gfx-ref g fog-lut i delta)) 16))))
    (host-vkp-put32 (+ at 36) (gfx-ref g lighting ambient))
    (host-vkp-put32 (+ at 48) (gfx-ref g shadow-texture bias))
    ;; the procedural texture's numbers and tables (word 6656 on)
    (when (= (gfx-ref g proctex enable) 1)
      (let ((b (+ at (* 4 6656))))
        (declare (type u32 b))
        (host-vkp-put32 b (f32-bits (gfx-ref g proctex u-amplitude)))
        (host-vkp-put32 (+ b 4) (f32-bits (gfx-ref g proctex v-amplitude)))
        (host-vkp-put32 (+ b 8) (f32-bits (gfx-ref g proctex u-phase)))
        (host-vkp-put32 (+ b 12) (f32-bits (gfx-ref g proctex v-phase)))
        (host-vkp-put32 (+ b 16) (f32-bits (gfx-ref g proctex u-frequency)))
        (host-vkp-put32 (+ b 20) (f32-bits (gfx-ref g proctex v-frequency)))
        (host-vkp-put32 (+ b 24) (f32-bits (float (- (max (gfx-ref g proctex width) 1) 1) 1.0)))
        (host-vkp-put32 (+ b 28) (f32-bits (float (gfx-ref g proctex offset) 1.0)))
        (dotimes (i 896) (host-vkp-put32 (+ b 32 (* 4 i)) (aref ptlut i)))))
    (if (= (gfx-ref g lighting enable) 0)
        (setf (pr-upload p) (+ at (if (= (gfx-ref g proctex enable) 1) (* 4 (+ 6656 8 896)) 576)))
        (progn
          (dotimes (n 8)
            (let ((b (+ at 640 (* 64 n))))
              (declare (type u32 b))
              (host-vkp-put32 b (gfx-ref g light n specular0))
              (host-vkp-put32 (+ b 4) (gfx-ref g light n specular1))
              (host-vkp-put32 (+ b 8) (gfx-ref g light n diffuse))
              (host-vkp-put32 (+ b 12) (gfx-ref g light n ambient))
              (host-vkp-put32 (+ b 16) (f32-bits (gfx-ref g light n x)))
              (host-vkp-put32 (+ b 20) (f32-bits (gfx-ref g light n y)))
              (host-vkp-put32 (+ b 24) (f32-bits (gfx-ref g light n z)))
              (host-vkp-put32 (+ b 28) (f32-bits (gfx-ref g light n spot-x)))
              (host-vkp-put32 (+ b 32) (f32-bits (gfx-ref g light n spot-y)))
              (host-vkp-put32 (+ b 36) (f32-bits (gfx-ref g light n spot-z)))
              (host-vkp-put32 (+ b 40) (f32-bits (gfx-ref g light n distance-bias)))
              (host-vkp-put32 (+ b 44) (f32-bits (gfx-ref g light n distance-scale)))))
          (dotimes (i 6144) (host-vkp-put32 (+ at 2048 (* 4 i)) (aref lut i)))
          (setf (pr-upload p) (+ at (if (= (gfx-ref g proctex enable) 1) (* 4 (+ 6656 8 896)) (+ 2048 (* 4 6144)))))))
    (host-vkp-bind-gcn at)
    1))
