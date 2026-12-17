;;;; ussespvt.lisp - USSE programs -> SPIR-V at run time: the operand model, the guard, control flow, the interface.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The run-time translator of the USSE/SPIR-V pair. For each instruction
;;;; of a GXP program it decodes the operands with the ISA's own OPS-
;;;; functions (src/isa/usse: the same decode the interpreter runs, on a
;;;; scratch invocation, so the repeat increments of SMLSI and SMBO follow
;;;; the program in order, as ScarletNX's translator does), reads the sources
;;;; as the operand model says, writes the operation through the emitter the
;;;; matcher made at build time (ussespv.lisp: USSESPV-PLAN) or, where no
;;;; plan exists, through the hand-written part below, and writes the result
;;;; back. Everything is SPIR-V through src/isa/spirv/shade.lisp.
;;;;
;;;; Registers: each bank is a Private array of i32 (temp, pa, out, sa: 256;
;;;; the internal registers 16; the predicates 4, 0 or 1), zero at the start,
;;;; as ScarletNX's (its bank words). A component is read and written in its
;;;; type: F32 a bitcast word, F16 a half of one (UnpackHalf2x16,
;;;; PackHalf2x16 and BitFieldInsert), U8 U16 I8 I16 bit fields, C10 a signed
;;;; 10-bit field over 255.
;;;;
;;;; Written by hand, each where the matcher cannot cover it yet (the list and
;;;; the reasons are src/isa/usse/README.md's, "Not covered by the matcher"):
;;;;   - the operands, the writeback and the guard: the operand model, shared by
;;;;     every operation (as rsxspvt.lisp's);
;;;;   - NMAD's and VDP's dot products: a lane reads other lanes;
;;;;   - NMAD's derivatives, SMP: no SPIR-V semantics of derivatives and images;
;;;;   - VBW's rotate: no SPIR-V rotate, and the two shifts are undefined at 0;
;;;;   - (VMOVC, VTST, VTSTMSK are matched: the word's fields and decoded types
;;;;     are static leaves, the plan's choices made when the word is
;;;;     translated; a test across the lanes, VTST's dot product and
;;;;     derivatives, has no plan and is refused with its name);
;;;;   - VPCK, SOP2: conversions between integer and float lanes, no tiles yet;
;;;;   - VDUAL: two results; LIMM: an immediate, no operation;
;;;;   - KILL, DEPTHF, BR, SMLSI, SMBO: control and state, no value.
;;;; Refused with their name (USSESPV-WHY): SOP2M, SOP3, VLDST, the SMP
;;;; gathers and queries, I8MAD, I8MAD2, a call.
;;;;
;;;; Control: a program without BR is straight-line; with BRs it is a loop
;;;; over its basic blocks with a switch on the next block's first
;;;; instruction, as ScarletNX's translate_code (SPIR-V's structured
;;;; control flow holds whatever the branches do), with a trip limit.
;;;;
;;;; The stage interface (USSE-SHADE-KEY selects the harness). The binding
;;;; contract with the presenter (src/present/gxm.lisp's header has the same
;;;; list; a change goes into both):
;;;;   vertex inputs    an attribute parameter's location is its rank among
;;;;                    the GXP's attribute parameters (program order), a vec4
;;;;                    of floats, into PA from its resource register in its
;;;;                    parameter type
;;;;   data block       set 1 binding 2, a storage buffer of 32-bit words:
;;;;                    words 0-15 the vertex program's uniform buffers'
;;;;                    word offsets in the block (container 0-13, 14 the
;;;;                    default; 0 none), 16-31 the fragment program's, 32
;;;;                    and 33 the viewport's z offset and scale (f32), 34
;;;;                    1 when the viewport is on, 35 and 36 the target's
;;;;                    width and height (f32)
;;;;   vertex outputs   O0-3 Position, through the viewport transform
;;;;                    (UX-POSITION: GXM's z turned into Vulkan's [0, w] by
;;;;                    the viewport's z; window coordinates when the viewport
;;;;                    is off); then by the varyings' vo1 and vo2 in
;;;;                    order: colour 0 location 1, colour 1 location 2, fog 3,
;;;;                    texture coordinates 0-9 locations 4-13; point size;
;;;;                    an output it does not write is (0 0 0 0) (ScarletNX
;;;;                    vertex_outputs)
;;;;   fragment inputs  the varyings (ScarletNX fragment_inputs): FragCoord,
;;;;                    colour 0 location 1, colour 1 location 2, fog 3,
;;;;                    texture coordinates 4-13, into PA in their type; the
;;;;                    non-dependent texture reads, sampled at the coordinates
;;;;                    into PA
;;;;   fragment output  location 0: PA (or O with NATIVECOLOR) from the output
;;;;                    register, in the output type, as floats
;;;;   uniforms         each container's words (0-13 a uniform buffer, 14 the
;;;;                    default) into SA from its base register, read from
;;;;                    the data block at the offset its stage's word gives
;;;;                    (zeros for an offset of 0); the literals and the
;;;;                    dependent samplers from the GXP's tables
;;;;   textures         set 0: a fragment program's texture unit u at binding
;;;;                    u (0-15), a vertex program's at 16 + u (16-19); 2D or
;;;;                    a cube (the sampler parameter's semantic index)
;;;;   harness          a compute shader on the harness's buffer (shade.lisp):
;;;;                    input slots 0-15 PA words 0-63, 16-31 SA words 0-63;
;;;;                    output slots 0-7 O words 0-31, 8-23 the temporaries
;;;;                    0-63, 24-27 the internal registers, 28 P0-P3 as 0.0 or
;;;;                    1.0; a kill sets slot 63

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(usse-shade-key make-usse-shade-key usk-attr-kind usk-tex-format usk-harness usk-local-read usk-depth-form
            usse-xl make-usse-xl ux-sh ux-words ux-count ux-key ux-why ux-fail-op ux-fail-pc ux-steps
            ussespv-translate ussespv-translate-code ussespv-key-hash)))

;;; ---- the key: what of the patcher's state changes the code ----------------------------------------

(defstruct (usse-shade-key (:conc-name usk-))
  ;; vertex: the kind each attribute parameter reaches the shader as: 0 floats (the only one done)
  (attr-kind (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (16)))
  ;; each texture unit's SceGxmTextureFormat (what a read gives)
  (tex-format (make-array 16 :element-type '(unsigned-byte 32) :initial-element #x0C000000)
   :type (simple-array (unsigned-byte 32) (16)))
  (harness 0 :type u1)
  ;; the presenter reads a pixel's colour in place (VK_KHR_dynamic_rendering_local_read): a program that reads
  ;; it is translated, else refused (why 33)
  (local-read 0 :type u1)
  ;; the depth transform's form (src/present/gxm.lisp): 0 in the program (z' = zscale z + zoffset w), 1 in the
  ;; viewport's depth range (z as it is, clip z in [-w, w])
  (depth-form 0 :type u1))

(defun ussespv-key-hash (k)
  (declare (type usse-shade-key k))
  (let ((h #xCBF29CE484222325))
    (declare (type (unsigned-byte 64) h))
    (dotimes (i 16)
      (setq h (wrap 64 (* (logxor h (logior (ash (aref (usk-attr-kind k) i) 32) (aref (usk-tex-format k) i)))
                          #x100000001B3))))
    (wrap 64 (* (logxor h (logior (usk-harness k) (ash (usk-local-read k) 1) (ash (usk-depth-form k) 2)))
                #x100000001B3))))

;;; ---- the translator's state --------------------------------------------------------------------------

(defmacro define-usse-xl ()
  `(defstruct (usse-xl (:conc-name ux-))
     (sh (isa.spirv::make-spv-shader) :type isa.spirv::spv-shader)
     (words (isa.spirv::make-spv-words) :type (simple-array (unsigned-byte 32) (,(isa.spirv::spv-total-words))))
     (count 0 :type u32)                ; words of the last module, 0 when it failed
     (key (make-usse-shade-key) :type usse-shade-key)
     (cpu (isa.usse:make-usse) :type isa.usse:usse) ; the operand decode's scratch invocation
     (why 0 :type u8)                   ; why it failed: an isa.usse +why-...+ code, or 32 + the refused kind
     (fail-op -1 :type s32)             ; the decoder number of the instruction that failed
     (fail-pc 0 :type u32)
     (steps 0 :type u32)                ; instructions translated
     ;; the banks' variables: temp pa out sa internal pred (the bank codes 0-4, 5 the predicates)
     (bank (make-array 6 :element-type '(unsigned-byte 32) :initial-element 0)
      :type (simple-array (unsigned-byte 32) (6)))
     (fragment 0 :type u1)
     (depth-var 0 :type u32)
     ;; control: the block of each instruction (1024 at most a program), its label
     (leader (make-array 1025 :element-type '(unsigned-byte 8) :initial-element 0)
      :type (simple-array (unsigned-byte 8) (1025)))
     (label (make-array 1025 :element-type '(unsigned-byte 32) :initial-element 0)
      :type (simple-array (unsigned-byte 32) (1025)))
     (pc-var 0 :type u32) (trip-var 0 :type u32)
     ;; the data block (set 1, binding 2): its variable and its words' pointer type, made on first use
     (data-var 0 :type u32) (data-ptr 0 :type u32)))
(define-usse-xl)

(defmacro ux-m (x) `(isa.spirv::sps-m (ux-sh ,x)))
(defmacro ux-sp (x) `(ux-sh ,x))

(defconstant +ussespv-why-refused+ 32)  ; an instruction the translator does not write (UX-FAIL-OP names it)
(defconstant +ussespv-why-color+ 33)    ; it reads its pixel's colour, and the key says the device cannot (usk-local-read)
(defconstant +ussespv-why-varying+ 34)  ; a varying of a kind not translated (sprite coordinates, fixed point)
(defconstant +ussespv-why-texread+ 35)  ; a non-dependent texture read past the coordinates or the units

(defun ussespv-fail (x why)
  "the translation fails, WHY the first reason kept"
  (declare (type usse-xl x) (type u8 why))
  (when (= (ux-why x) 0) (setf (ux-why x) why))
  nil)

;;; ---- scalar helpers -------------------------------------------------------------------------------

(defun ux-f (x bits) (declare (type usse-xl x) (type u32 bits)) (isa.spirv::sps-const (ux-sh x) 0 bits))
(defun ux-i (x v) (declare (type usse-xl x) (type u32 v)) (isa.spirv::sps-const (ux-sh x) 2 v))
(defun ux-tf (x) (declare (type usse-xl x)) (isa.spirv::sps-t-f32 (ux-sh x)))
(defun ux-ti (x) (declare (type usse-xl x)) (isa.spirv::sps-t-i32 (ux-sh x)))
(defun ux-tu (x) (declare (type usse-xl x)) (isa.spirv::sps-t-u32 (ux-sh x)))
(defun ux-tb (x) (declare (type usse-xl x)) (isa.spirv::sps-t-bool (ux-sh x)))
(defun ux-f-of-i (x v) (declare (type usse-xl x) (type u32 v)) (isa.spirv:spv-op (ux-m x) OpBitcast (ux-tf x) :new v))
(defun ux-i-of-f (x v) (declare (type usse-xl x) (type u32 v)) (isa.spirv:spv-op (ux-m x) OpBitcast (ux-ti x) :new v))

(defun ux-op2 (x op a b)
  "a scalar operation: 0 FAdd 1 FSub 2 FMul 3 FDiv 4 IAdd 5 IMul 6 And 7 Or 8 Xor 9 Shl 10 ShrL 11 ShrA"
  (declare (type usse-xl x) (type u8 op) (type u32 a b))
  (let ((m (ux-m x)) (f (ux-tf x)) (i (ux-ti x)))
    (case op
      (0 (isa.spirv:spv-op m OpFAdd f :new a b)) (1 (isa.spirv:spv-op m OpFSub f :new a b))
      (2 (isa.spirv:spv-op m OpFMul f :new a b)) (3 (isa.spirv:spv-op m OpFDiv f :new a b))
      (4 (isa.spirv:spv-op m OpIAdd i :new a b)) (5 (isa.spirv:spv-op m OpIMul i :new a b))
      (6 (isa.spirv:spv-op m OpBitwiseAnd i :new a b)) (7 (isa.spirv:spv-op m OpBitwiseOr i :new a b))
      (8 (isa.spirv:spv-op m OpBitwiseXor i :new a b)) (9 (isa.spirv:spv-op m OpShiftLeftLogical i :new a b))
      (10 (isa.spirv:spv-op m OpShiftRightLogical i :new a b))
      (otherwise (isa.spirv:spv-op m OpShiftRightArithmetic i :new a b)))))

(defun ux-select (x type c a b)
  (declare (type usse-xl x) (type u32 type c a b))
  (isa.spirv:spv-op (ux-m x) OpSelect type :new c a b))

;;; ---- the banks ------------------------------------------------------------------------------------

(defun ux-bank-var (x bank)
  "the Private array of a bank (0 temp 1 pa 2 out 3 sa 4 internal 5 predicates), made on first use, zeroed"
  (declare (type usse-xl x) (type u8 bank))
  (when (= (aref (ux-bank x) bank) 0)
    (let* ((sh (ux-sh x)) (m (ux-m x))
           (arr (isa.spirv:spv-op m OpTypeArray :new (ux-ti x) (isa.spirv::sps-u32 sh (case bank (4 16) (5 4) (otherwise 256)))))
           (ptr (isa.spirv:spv-op m OpTypePointer :new 'Private arr))
           (zero (isa.spirv:spv-op m OpConstantNull arr :new)))
      (setf (aref (ux-bank x) bank) (isa.spirv::sps-private-init sh ptr zero))))
  (aref (ux-bank x) bank))

(defun ux-word-ptr (x bank i)
  (declare (type usse-xl x) (type u8 bank) (type u32 i))
  (isa.spirv:spv-op (ux-m x) OpAccessChain (isa.spirv::sps-p-priv-i32 (ux-sh x)) :new (ux-bank-var x bank)
                    (isa.spirv::sps-u32 (ux-sh x) i)))

(defun ux-word-ok (x bank i)
  (declare (type usse-xl x) (type u8 bank) (type u32 i))
  (cond ((> bank 5) (ussespv-fail x 1) nil)
        ((>= i (case bank (4 16) (5 4) (otherwise 256))) (ussespv-fail x 2) nil)
        (t t)))

(defun ux-load-word (x bank i)
  "word I of BANK as an i32 id"
  (declare (type usse-xl x) (type u8 bank) (type u32 i))
  (if (ux-word-ok x bank i)
      (isa.spirv:spv-op (ux-m x) OpLoad (ux-ti x) :new (ux-word-ptr x bank i))
      (ux-i x 0)))

(defun ux-store-word (x bank i v)
  (declare (type usse-xl x) (type u8 bank) (type u32 i v))
  (when (ux-word-ok x bank i)
    (isa.spirv:spv-op (ux-m x) OpStore (ux-word-ptr x bank i) v))
  nil)

;;; ---- conversions (usse.c to_float, to_int) --------------------------------------------------------------

(defun ux-to-float (x v type signed normal)
  "the integer id V (i32) as an f32 id, scaled to TYPE's range with NORMAL"
  (declare (type usse-xl x) (type u32 v) (type u8 type) (type u1 signed normal))
  (let* ((m (ux-m x))
         (f (if (= signed 1)
                (isa.spirv:spv-op m OpConvertSToF (ux-tf x) :new v)
                (isa.spirv:spv-op m OpConvertUToF (ux-tf x) :new (isa.spirv:spv-op m OpBitcast (ux-tu x) :new v)))))
    (if (= normal 0)
        f
        (let ((q (ux-op2 x 3 f (ux-f x (isa.usse:usse-normalize-range type)))))
          (if (= signed 1)
              ;; max(q, lo), lo -1 (or -2 for C10): a compare and a select, as the interpreter's
              (let ((lo (ux-f x (if (= type isa.usse:+t-c10+) (fconst :f32 -2.0) (fconst :f32 -1.0)))))
                (ux-select x (ux-tf x) (isa.spirv:spv-op m OpFOrdLessThan (ux-tb x) :new q lo) lo q))
              q)))))

(defun ux-to-int (x f type normal)
  "the f32 id F as TYPE's integer (an i32 id), clamped, scaled and rounded with NORMAL"
  (declare (type usse-xl x) (type u32 f) (type u8 type) (type u1 normal))
  (let* ((sh (ux-sh x)) (m (ux-m x))
         (uns (or (= type isa.usse:+t-u8+) (= type isa.usse:+t-u16+) (= type isa.usse:+t-u32+)))
         (g (if (= normal 0)
                f
                (let* ((lo (ux-f x (if uns 0 (if (= type isa.usse:+t-c10+) (fconst :f32 -2.0) (fconst :f32 -1.0)))))
                       (hi (ux-f x (if (= type isa.usse:+t-c10+) (fconst :f32 2.0) (fconst :f32 1.0))))
                       ;; NClamp: a NaN gives lo, as the interpreter's
                       (c (isa.spirv::sps-glsl sh NClamp (ux-tf x) f lo hi)))
                  (isa.spirv::sps-glsl sh RoundEven (ux-tf x) (ux-op2 x 2 c (ux-f x (isa.usse:usse-normalize-range type))))))))
    (if uns
        (isa.spirv:spv-op m OpBitcast (ux-ti x) :new (isa.spirv:spv-op m OpConvertFToU (ux-tu x) :new g))
        (isa.spirv:spv-op m OpConvertFToS (ux-ti x) :new g))))

;;; ---- loads and stores (USSE-LOAD, USSE-STORE spelled in SPIR-V) ---------------------------------------

(defun ux-component (x bank base k type)
  "component K of the registers from word BASE of BANK in TYPE: an f32 id (float types) or an i32 id"
  (declare (type usse-xl x) (type u8 bank type) (type u32 base) (type (unsigned-byte 2) k))
  (let* ((sh (ux-sh x)) (m (ux-m x)) (per (isa.usse:usse-packed-count type))
         (w (ux-load-word x bank (wrap 32 (+ base (floor k per))))) (at (mod k per)))
    (case type
      (5 (ux-f-of-i x w))
      ((2 8) w)
      (4 (isa.spirv:spv-op m OpCompositeExtract (ux-tf x) :new
                           (isa.spirv::sps-glsl sh UnpackHalf2x16 (isa.spirv::sps-t-v2f32 sh)
                                                (isa.spirv:spv-op m OpBitcast (ux-tu x) :new w))
                           at))
      (6 (isa.spirv:spv-op m OpBitFieldUExtract (ux-ti x) :new w (ux-i x (* 8 at)) (ux-i x 8)))
      (7 (isa.spirv:spv-op m OpBitFieldUExtract (ux-ti x) :new w (ux-i x (* 16 at)) (ux-i x 16)))
      (0 (isa.spirv:spv-op m OpBitFieldSExtract (ux-ti x) :new w (ux-i x (* 8 at)) (ux-i x 8)))
      (1 (isa.spirv:spv-op m OpBitFieldSExtract (ux-ti x) :new w (ux-i x (* 16 at)) (ux-i x 16)))
      (3 (ux-to-float x (isa.spirv:spv-op m OpBitFieldSExtract (ux-ti x) :new w (ux-i x (* 10 at)) (ux-i x 10))
                      isa.usse:+t-c10+ 1 1))
      (otherwise (ussespv-fail x 4) (ux-i x 0)))))

(defun ux-modify (x v flags float)
  (declare (type usse-xl x) (type u32 v) (type u8 flags) (type u1 float))
  (let* ((sh (ux-sh x)) (m (ux-m x))
         (a (if (logtest flags 1)
                (if (= float 1) (isa.spirv::sps-glsl sh FAbs (ux-tf x) v) (isa.spirv::sps-glsl sh SAbs (ux-ti x) v))
                v)))
    (if (logtest flags 2)
        (if (= float 1) (isa.spirv:spv-op m OpFNegate (ux-tf x) :new a) (isa.spirv:spv-op m OpSNegate (ux-ti x) :new a))
        a)))

(defun ux-load1 (x k c shift)
  "slot K's component C (its swizzle's channel, its modifiers) at register offset SHIFT: an f32 or i32 id"
  (declare (type usse-xl x) (type (unsigned-byte 4) k) (type (unsigned-byte 2) c) (type u32 shift))
  (let* ((o (isa.usse:usse-ops (ux-cpu x))) (bank (aref (isa.usse:uo-bank o) k)) (num (aref (isa.usse:uo-num o) k))
         (type (aref (isa.usse:uo-type o) k)) (int (= bank isa.usse:+b-internal+))
         (type (if int (case type (4 isa.usse:+t-f32+) ((0 1) isa.usse:+t-i32+) ((6 7) isa.usse:+t-u32+) (otherwise type)) type))
         (float (if (isa.usse:usse-float-type-p type) 1 0))
         (ch (ldb (byte 4 (* 4 c)) (aref (isa.usse:uo-swz o) k))))
    (ux-modify x
               (cond ((and (>= ch 4) (<= ch 7))
                      (if (= float 1) (ux-f x (isa.usse:usse-swizzle-constant ch 1)) (ux-i x (isa.usse:usse-swizzle-constant ch 0))))
                     ((> ch 3) (ussespv-fail x 3) (ux-i x 0))
                     ((= bank isa.usse:+b-const+)
                      (cond ((>= num 64) (ussespv-fail x 7) (ux-i x 0))
                            ((= (isa.usse:usse-type-size type) 4)
                             (if (= float 1) (ux-f x (isa.usse:usse-const-bits num ch 4)) (ux-i x (isa.usse:usse-const-bits num ch 4))))
                            ((= float 1) (ux-f x (isa.usse:usse-const-bits num ch 2)))
                            (t (ux-i x (wrap 32 (fcvt-to-int :f32 :rtz (isa.usse:usse-const-bits num ch 2) -2147483648 2147483647))))))
                     ((= bank isa.usse:+b-imm+) (if (= float 1) (ux-f x (int-to-f :f32 :rne num)) (ux-i x num)))
                     ((> bank isa.usse:+b-internal+) (ussespv-fail x 1) (ux-i x 0))
                     ;; a negative repeat increment wraps, as the interpreter's USSE-LOAD
                     (int (ux-component x bank (wrap 32 (* 4 (+ num shift))) ch type))
                     (t (ux-component x bank (wrap 32 (+ num shift)) ch type)))
               (aref (isa.usse:uo-flags o) k) float)))

(defun ux-float-slot-p (x k)
  (declare (type usse-xl x) (type (unsigned-byte 4) k))
  (let ((o (isa.usse:usse-ops (ux-cpu x))))
    (or (isa.usse:usse-float-type-p (aref (isa.usse:uo-type o) k))
        (and (= (aref (isa.usse:uo-bank o) k) isa.usse:+b-internal+) (= (aref (isa.usse:uo-type o) k) isa.usse:+t-f16+)))))

(defun ux-load (x k mask shift)
  "slot K's components of MASK as a v4f32 (a float type) or v4i32 id; 0 where the mask leaves a component out"
  (declare (type usse-xl x) (type (unsigned-byte 4) k mask) (type u32 shift))
  (let* ((float (ux-float-slot-p x k)) (zero (if float (ux-f x 0) (ux-i x 0)))
         (c0 (if (logbitp 0 mask) (ux-load1 x k 0 shift) zero)) (c1 (if (logbitp 1 mask) (ux-load1 x k 1 shift) zero))
         (c2 (if (logbitp 2 mask) (ux-load1 x k 2 shift) zero)) (c3 (if (logbitp 3 mask) (ux-load1 x k 3 shift) zero)))
    (isa.spirv:spv-op (ux-m x) OpCompositeConstruct
                      (if float (isa.spirv::sps-t-v4f32 (ux-sh x)) (isa.spirv::sps-t-v4i32 (ux-sh x))) :new c0 c1 c2 c3)))

(defun ux-store1 (x bank word at type v)
  "the f32 or i32 id V as component AT of word WORD of BANK in TYPE"
  (declare (type usse-xl x) (type u8 bank type) (type u32 word v) (type (unsigned-byte 2) at))
  (let ((sh (ux-sh x)) (m (ux-m x)))
    (case type
      (5 (ux-store-word x bank word (ux-i-of-f x v)))
      ((2 8) (ux-store-word x bank word v))
      (4 (let ((half (isa.spirv:spv-op m OpBitcast (ux-ti x) :new
                                       (isa.spirv::sps-glsl sh PackHalf2x16 (ux-tu x)
                                                            (isa.spirv:spv-op m OpCompositeConstruct (isa.spirv::sps-t-v2f32 sh)
                                                                              :new v (ux-f x 0))))))
           (ux-store-word x bank word (isa.spirv:spv-op m OpBitFieldInsert (ux-ti x) :new (ux-load-word x bank word) half
                                                        (ux-i x (* 16 at)) (ux-i x 16)))))
      ((0 6) (ux-store-word x bank word (isa.spirv:spv-op m OpBitFieldInsert (ux-ti x) :new (ux-load-word x bank word) v
                                                         (ux-i x (* 8 at)) (ux-i x 8))))
      ((1 7) (ux-store-word x bank word (isa.spirv:spv-op m OpBitFieldInsert (ux-ti x) :new (ux-load-word x bank word) v
                                                         (ux-i x (* 16 at)) (ux-i x 16))))
      (3 (ux-store-word x bank word (isa.spirv:spv-op m OpBitFieldInsert (ux-ti x) :new (ux-load-word x bank word)
                                                      (ux-to-int x v isa.usse:+t-c10+ 1) (ux-i x (* 10 at)) (ux-i x 10))))
      (otherwise (ussespv-fail x 4))))
  nil)

(defun ux-store (x k v mask shift float)
  "the components of MASK of the v4 id V (FLOAT: v4f32, else v4i32) into slot K at register offset SHIFT"
  (declare (type usse-xl x) (type (unsigned-byte 4) k mask) (type u32 v shift) (type u1 float))
  (let* ((o (isa.usse:usse-ops (ux-cpu x))) (bank (aref (isa.usse:uo-bank o) k)) (num (aref (isa.usse:uo-num o) k))
         (type (aref (isa.usse:uo-type o) k)) (int (= bank isa.usse:+b-internal+))
         (type (if int (if (isa.usse:usse-float-type-p type) isa.usse:+t-f32+ (if (isa.usse:usse-signed-type-p type) isa.usse:+t-i32+ isa.usse:+t-u32+)) type)))
    (cond ((/= (if (isa.usse:usse-float-type-p type) 1 0) float) (ussespv-fail x 5))
          ((> bank isa.usse:+b-internal+) (ussespv-fail x 1))
          (t (let ((base (wrap 32 (if int (* 4 (+ num shift)) (+ num shift)))) (per (isa.usse:usse-packed-count type)))
               (dotimes (c 4)
                 (when (logbitp c mask)
                   (ux-store1 x bank (wrap 32 (+ base (floor c per))) (mod c per) type
                              (isa.spirv:spv-op (ux-m x) OpCompositeExtract (if (= float 1) (ux-tf x) (ux-ti x)) :new v c))))))))
  nil)

(defun ux-splat (x s float)
  (declare (type usse-xl x) (type u32 s) (type u1 float))
  (isa.spirv:spv-op (ux-m x) OpCompositeConstruct
                    (if (= float 1) (isa.spirv::sps-t-v4f32 (ux-sh x)) (isa.spirv::sps-t-v4i32 (ux-sh x))) :new s s s s))

(defun ux-get (x v c float)
  "component C of the v4 id V"
  (declare (type usse-xl x) (type u32 v) (type (unsigned-byte 2) c) (type u1 float))
  (isa.spirv:spv-op (ux-m x) OpCompositeExtract (if (= float 1) (ux-tf x) (ux-ti x)) :new v c))

;;; ---- the operand decode of each instruction (the ISA's OPS- forms, gathered at build time) ---------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun ussespv-pure-arg-p (a)
    "an argument the operand decode can take outside the body: CPU, INSN, (USSE-OPS CPU), a constant"
    (or (integerp a)
        (and (symbolp a) (member (symbol-name a) '("CPU" "INSN") :test #'string=))
        (and (symbolp a) (char= (char (symbol-name a) 0) #\+))
        (and (consp a) (symbolp (car a)) (string= (symbol-name (car a)) "USSE-OPS"))))

  (defun ussespv-ops-form (body)
    "the first call of an OPS- function in BODY whose arguments are pure (USSESPV-PURE-ARG-P), or nil"
    (cond ((atom body) nil)
          ((and (symbolp (car body)) (> (length (symbol-name (car body))) 4)
                (string= (subseq (symbol-name (car body)) 0 4) "OPS-"))
           (and (every #'ussespv-pure-arg-p (cdr body)) body))
          (t (some #'ussespv-ops-form body))))

  (defun ussespv-leaf-uses (insn)
    "the slots 1-3 whose source the lane plan reads: (slot . kind) with kind :src, :srcc, :vbw"
    (let ((r nil))
      (labels ((walk (f) (when (consp f)
                           (let ((n (and (symbolp (car f)) (symbol-name (car f)))))
                             (cond ((equal n "USSE-SRC") (pushnew (cons (second f) :src) r :test #'equal))
                                   ((equal n "USSE-SRCC") (pushnew (cons (second f) :srcc) r :test #'equal))
                                   ((equal n "USSE-SRCN") (pushnew (cons (second f) :srcn) r :test #'equal))
                                   ((equal n "VBW-SRC") (pushnew (cons 3 :vbw) r :test #'equal))
                                   (t (mapc #'walk f)))))))
        (walk (usse-lane-write (insn-body insn))))
      r)))

(defmacro define-ussespv-ops ()
  "USSESPV-OPS: the operand decode of instruction INDEX of INSN into the scratch invocation CPU -> 1, 0 when it
   has none; USSESPV-USES: the source kind of slot K (0 none, 1 a vec4, 2 one component, 3 VBW's src2)"
  (let ((ops nil) (uses nil))
    (dolist (i (isa-insn-list 'isa.usse::usse))
      (let ((f (ussespv-ops-form (insn-body i))))
        ;; the form names the ISA's CPU and INSN
        (when f (push `(,(insn-index i) (let ((isa.usse::cpu cpu) (isa.usse::insn insn))
                                          (declare (ignorable isa.usse::cpu isa.usse::insn))
                                          ,f 1))
                      ops)))
      (let ((u (ussespv-leaf-uses i)))
        (when u
          (push `(,(insn-index i) (case k ,@(mapcar (lambda (e) `(,(car e) ,(ecase (cdr e) (:src 1) (:srcc 2) (:vbw 3) (:srcn 4)))) u)
                                    (otherwise 0)))
                uses))))
    `(progn
       (defun ussespv-ops (cpu index insn)
         (declare (type isa.usse:usse cpu) (type s32 index) (type (unsigned-byte 64) insn) (ignorable cpu insn))
         (case index ,@(reverse ops) (otherwise 0)))
       (defun ussespv-uses (index k)
         (declare (type s32 index) (type u8 k) (ignorable k))
         (case index ,@(reverse uses) (otherwise 0))))))

(define-ussespv-ops)

;;; ---- the operations matched at build time ---------------------------------------------------------

(defun ux-vbw-src (x insn r)
  "VBW's second operand at repeat R as a v4i32 (x component): src2 rotated by rot and inverted, or the immediate"
  (declare (type usse-xl x) (type (unsigned-byte 64) insn) (type u8 r))
  (let* ((o (isa.usse:usse-ops (ux-cpu x))) (bits (if (= (ldb (byte 1 34) insn) 1) 16 32))
         (rot (ldb (byte 5 38) insn)) (invert (ldb (byte 1 43) insn)))
    (if (and (= (ldb (byte 1 48) insn) 1) (= (aref (isa.usse:uo-bank o) 3) isa.usse:+b-imm+))
        (let* ((v0 (logior (ash (ldb (byte 2 36) insn) 14) (ash (ldb (byte 7 14) insn) 7) (ldb (byte 7 0) insn)))
               (v1 (if (= rot 0) v0 (isa.usse::usse-rotl v0 rot bits)))
               (v2 (if (= invert 1) (wrap 32 (lognot v1)) v1)))
          (ux-splat x (ux-i x (if (= bits 16) (logand v2 #xFFFF) v2)) 0))
        (let* ((b0 (ux-load1 x 3 0 (isa.usse:usse-rep o 3 r 2 (isa.usse:uo-mode o))))
               (b1 (if (= rot 0) b0 (ux-rotl x b0 (ux-i x rot) bits)))
               (b2 (if (= invert 1) (isa.spirv:spv-op (ux-m x) OpNot (ux-ti x) :new b1) b1))
               (b3 (if (= bits 16) (ux-op2 x 6 b2 (ux-i x #xFFFF)) b2)))
          (ux-splat x b3 0)))))

(defun ux-rotl (x a by bits)
  "the i32 id A rotated left by the i32 id BY (its low bits), of 32 or 16 bits: shifts of at most 31, a select at 0"
  (declare (type usse-xl x) (type u32 a by) (type u8 bits))
  (let* ((m (ux-m x)) (n (ux-op2 x 6 by (ux-i x (- bits 1))))
         (a (if (= bits 16) (ux-op2 x 6 a (ux-i x #xFFFF)) a))
         (l (ux-op2 x 9 a n))
         ;; a >> (bits - n), with n = 0 taken apart (a shift by the width is undefined)
         (r (ux-op2 x 10 a (ux-op2 x 6 (isa.spirv:spv-op m OpISub (ux-ti x) :new (ux-i x bits) n) (ux-i x 31))))
         (v (ux-op2 x 7 l r))
         (v (if (= bits 16) (ux-op2 x 6 v (ux-i x #xFFFF)) v)))
    (ux-select x (ux-ti x) (isa.spirv:spv-op m OpIEqual (ux-tb x) :new n (ux-i x 0)) a v)))

(defun ux-as (x v float want)
  "the v4 id V (FLOAT: a v4f32, else a v4i32) as a v4f32 (WANT 1) or a v4i32: its bits, OpBitcast where the
   types differ"
  (declare (type usse-xl x) (type u32 v) (type u1 float want))
  (if (= float want)
      v
      (isa.spirv:spv-op (ux-m x) OpBitcast
                        (if (= want 1) (isa.spirv::sps-t-v4f32 (ux-sh x)) (isa.spirv::sps-t-v4i32 (ux-sh x))) :new v)))

(defun ux-plan (x index insn)
  "the instruction INDEX through its matched plan, each repeat -> 1, 0 when it has none for this word"
  (declare (type usse-xl x) (type s32 index) (type (unsigned-byte 64) insn))
  (let ((kind (ussespv-kind-of index)) (cpu (ux-cpu x)))
    (if (or (= kind 0) (= (ussespv-covered cpu index insn) 0))
        0
        (let* ((o (isa.usse:usse-ops cpu)) (want (if (= kind 1) 1 0)))
          (dotimes (r (+ 1 (isa.usse:uo-count o)) 1)
            (let ((v (ussespv-plan (ux-sh x) cpu index insn (ux-plan-src x index insn r 1 want)
                                   (ux-plan-src x index insn r 2 want) (ux-plan-src x index insn r 3 want))))
              (case kind
                ;; a predicate: the test's lane, 0 or 1
                (4 (let ((at (ussespv-pred-at cpu index insn)))
                     (ux-store-word x 5 (ash at -2) (ux-get x v (logand at 3) 0))))
                ;; a move: the destination's type
                (3 (let ((f (if (ux-float-slot-p x 0) 1 0)))
                     (ux-store x 0 (ux-as x v 0 f) (isa.usse:uo-mask o) (isa.usse:usse-rep o 0 r 3 (isa.usse:uo-mode o)) f)))
                (otherwise
                 (ux-store x 0 v (isa.usse:uo-mask o) (isa.usse:usse-rep o 0 r 3 (isa.usse:uo-mode o)) want)))))))))

(defun ux-plan-src (x index insn r k want)
  "the source of slot K the plan of INSTRUCTION index reads at repeat R, as an id of a v4f32 (WANT 1) or a
   v4i32 (0 when it reads none)"
  (declare (type usse-xl x) (type s32 index) (type (unsigned-byte 64) insn) (type u8 r k) (type u1 want))
  (let* ((o (isa.usse:usse-ops (ux-cpu x))) (rep (isa.usse:usse-rep o k r (- k 1) (isa.usse:uo-mode o)))
         (f (if (ux-float-slot-p x k) 1 0)))
    (case (ussespv-uses index k)
      (1 (ux-as x (ux-load x k (isa.usse:uo-smask o) rep) f want))
      (2 (let ((c (ldb (byte 2 0) (isa.usse:uo-comp o))))
           (ux-as x (ux-splat x (ux-get x (ux-load x k (ash 1 c) rep) c f) f) f want)))
      (3 (ux-as x (ux-vbw-src x insn r) 0 want))
      (4 (let ((c (ldb (byte 2 0) (aref (isa.usse:uo-sel o) k))))
           (ux-as x (ux-splat x (ux-get x (ux-load x k (ash 1 c) rep) c f) f) f want)))
      (otherwise 0))))

;;; ---- the operations written by hand ------------------------------------------------------------------

(defmacro usse-index (name) (insn-index (find-insn 'isa.usse::usse (intern (symbol-name name) :isa.usse))))

;; (usse-case index (names body...) ... (otherwise ...))
(defmacro usse-case (index &rest clauses)
  `(case ,index
     ,@(mapcar (lambda (c)
                 (if (eq (car c) 'otherwise)
                     c
                     (cons (mapcar (lambda (n) (insn-index (find-insn 'isa.usse::usse (intern (symbol-name n) :isa.usse))))
                                   (if (listp (car c)) (car c) (list (car c))))
                           (cdr c))))
               clauses)))

(defun ux-dot (x a b n)
  "the dot product of the first N components of the v4f32 ids A B, in order, each step rounded -> an f32 id"
  (declare (type usse-xl x) (type u32 a b) (type u8 n))
  (let ((s (ux-op2 x 2 (ux-get x a 0 1) (ux-get x b 0 1))))
    (dotimes (c (- n 1) s)
      (setq s (ux-op2 x 0 s (ux-op2 x 2 (ux-get x a (+ c 1) 1) (ux-get x b (+ c 1) 1)))))))

(defun ux-convert (x v from to scale)
  "the v4 id V of type FROM as type TO (USSE-CONVERT) -> a v4 id"
  (declare (type usse-xl x) (type u32 v) (type u8 from to) (type u1 scale))
  (let ((ff (isa.usse:usse-float-type-p from)) (ft (isa.usse:usse-float-type-p to)))
    (cond ((and ft (not ff))
           (let ((s (if (isa.usse:usse-signed-type-p from) 1 0)))
             (isa.spirv:spv-op (ux-m x) OpCompositeConstruct (isa.spirv::sps-t-v4f32 (ux-sh x)) :new
                               (ux-to-float x (ux-get x v 0 0) from s scale) (ux-to-float x (ux-get x v 1 0) from s scale)
                               (ux-to-float x (ux-get x v 2 0) from s scale) (ux-to-float x (ux-get x v 3 0) from s scale))))
          ((and ff (not ft))
           (isa.spirv:spv-op (ux-m x) OpCompositeConstruct (isa.spirv::sps-t-v4i32 (ux-sh x)) :new
                             (ux-to-int x (ux-get x v 0 1) to scale) (ux-to-int x (ux-get x v 1 1) to scale)
                             (ux-to-int x (ux-get x v 2 1) to scale) (ux-to-int x (ux-get x v 3 1) to scale)))
          (t v))))

(defun ux-vpck-lane (x lo hi ch)
  "VPCK's split F32 layout: channel CH of the range LO.x LO.y HI.x HI.y (v4f32 ids), or its constant -> an f32 id"
  (declare (type usse-xl x) (type u32 lo hi) (type (unsigned-byte 4) ch))
  (case ch (0 (ux-get x lo 0 1)) (1 (ux-get x lo 1 1)) (2 (ux-get x hi 0 1)) (3 (ux-get x hi 1 1))
    (otherwise (ux-f x (isa.usse:usse-swizzle-constant ch 1)))))

(defun ux-refuse (x)
  (declare (type usse-xl x))
  (ussespv-fail x +ussespv-why-refused+)
  1)

(defun ux-hand (x index insn)
  "the operations written by hand -> 1 when INDEX is one (written, or refused with USSESPV-WHY)"
  (declare (type usse-xl x) (type s32 index) (type (unsigned-byte 64) insn))
  (let* ((cpu (ux-cpu x)) (o (isa.usse:usse-ops cpu)) (sh (ux-sh x)) (m (ux-m x)))
    (usse-case index
      ((nop phas spec) 1)
      ;; the repeat increments: the scratch invocation's, in program order
      ((smlsi smbo) (isa.usse:usse-execute cpu insn) 1)
      (limm (ux-store-word x (aref (isa.usse:uo-bank o) 0) (aref (isa.usse:uo-num o) 0)
                           (ux-i x (logior (ash (ldb (byte 6 44) insn) 26) (ash (ldb (byte 5 36) insn) 21) (ldb (byte 21 0) insn))))
            1)
      ((v32nmad-dot v16nmad-dot)
       (ux-store x 0 (ux-splat x (ux-dot x (ux-load x 2 15 0) (ux-load x 3 15 0) 4) 1) (isa.usse:uo-mask o) 0 1)
       1)
      ((v32nmad-dsx v16nmad-dsx v32nmad-dsy v16nmad-dsy)
       (let ((a (ux-load x 2 (isa.usse:uo-smask o) 0)) (t4 (isa.spirv::sps-t-v4f32 sh)))
         (ux-store x 0 (if (= (ux-fragment x) 0)
                           (isa.spirv::sps-splat sh 0.0)
                           (if (or (= index (usse-index v32nmad-dsx)) (= index (usse-index v16nmad-dsx)))
                               (isa.spirv:spv-op m OpDPdx t4 :new a) (isa.spirv:spv-op m OpDPdy t4 :new a)))
                   (isa.usse:uo-mask o) 0 1)
         (setf (sif-derivatives (isa.spirv::sps-iface sh)) 1))
       1)
      (vdp
       (dotimes (r (+ 1 (isa.usse:uo-count o)) 1)
         (let ((n (if (= (isa.usse:uo-smask o) 15) 4 3)))
           (ux-store x 0 (ux-splat x (ux-dot x (ux-load x 2 (isa.usse:uo-smask o) (isa.usse:usse-rep o 2 r 1 (isa.usse:uo-mode o)))
                                                (ux-load x 3 (isa.usse:uo-smask o) (isa.usse:usse-rep o 3 r 2 (isa.usse:uo-mode o))) n)
                                     1)
                     (isa.usse:uo-mask o) 0 1)
           (setf (isa.usse:uo-mask o) (logand (logior (ash (isa.usse:uo-mask o) 1) (ash (isa.usse:uo-mask o) -3)) 15)))))
      (vpck
       ;; src1's components; or, the split F32 layout, src1's x y then src2's x y as one range of four, the
       ;; selectors picking from it (slots 4 and 5 copies of src1 and src2, as the interpreter's VPCK)
       (let* ((split (isa.usse::ops-vpck o insn))
              (st (aref (isa.usse:uo-type o) 2)) (dt (aref (isa.usse:uo-type o) 0)) (scale (ldb (byte 1 18) insn))
              (s (aref (isa.usse:uo-swz o) 2)))
         (when (= split 1)
           (dotimes (k 2)
             (let ((from (+ k 2)) (to (+ k 4)))
               (setf (aref (isa.usse:uo-bank o) to) (aref (isa.usse:uo-bank o) from)
                     (aref (isa.usse:uo-num o) to) (aref (isa.usse:uo-num o) from)
                     (aref (isa.usse:uo-type o) to) st (aref (isa.usse:uo-swz o) to) #x3210 (aref (isa.usse:uo-flags o) to) 0))))
         (dotimes (r (+ 1 (isa.usse:uo-count o)) 1)
           (let ((v (if (= split 1)
                        (let ((lo (ux-load x 4 3 (isa.usse:usse-rep o 2 r 1 (isa.usse:uo-mode o))))
                              (hi (ux-load x 5 3 (isa.usse:usse-rep o 3 r 2 (isa.usse:uo-mode o)))))
                          (isa.spirv:spv-op m OpCompositeConstruct (isa.spirv::sps-t-v4f32 sh) :new
                                            (ux-vpck-lane x lo hi (ldb (byte 4 0) s)) (ux-vpck-lane x lo hi (ldb (byte 4 4) s))
                                            (ux-vpck-lane x lo hi (ldb (byte 4 8) s)) (ux-vpck-lane x lo hi (ldb (byte 4 12) s))))
                        (ux-load x 2 (isa.usse:uo-mask o) (isa.usse:usse-rep o 2 r 1 (isa.usse:uo-mode o))))))
             (ux-store x 0 (ux-convert x v st dt scale)
                       (isa.usse:uo-mask o) (isa.usse:usse-rep o 0 r 3 (isa.usse:uo-mode o))
                       (if (isa.usse:usse-float-type-p dt) 1 0))))))
      (kill
       (if (= (ux-fragment x) 0) (ux-refuse x) (progn (isa.spirv::sps-kill sh) 1)))
      (depthf
       (isa.usse::usse-src0 o 1 (ldb (byte 7 14) insn) (ldb (byte 1 34) insn) (ldb (byte 1 51) insn) 1 7)
       (setf (aref (isa.usse:uo-type o) 1) isa.usse:+t-f32+)
       (if (= (ux-depth-var x) 0)
           (ux-refuse x)
           (progn (isa.spirv:spv-op m OpStore (ux-depth-var x) (ux-load1 x 1 0 0)) 1)))
      (smp (ux-smp x insn))
      (vdual (ux-vdual x insn))
      (sop2 (ux-sop2 x insn))
      ((sop2m sop3 vldst i8mad i8mad2) (ux-refuse x))
      (br 1)                            ; the block structure's (UX-CODE)
      (otherwise 0))))

(defun ux-smp (x insn)
  "SMP's read of a texture (no gather, no query): its coordinates, its level, the result in the bank"
  (declare (type usse-xl x) (type (unsigned-byte 64) insn))
  (let* ((cpu (ux-cpu x)) (o (isa.usse:usse-ops cpu)) (sh (ux-sh x))
         (d (+ (ldb (byte 2 42) insn) 1)) (sb (ldb (byte 2 37) insn)) (lod-mode (ldb (byte 2 40) insn))
         (fconv (ldb (byte 2 46) insn)) (ctype (case (ldb (byte 2 35) insn) (0 isa.usse:+t-f32+) (1 isa.usse:+t-f16+) (otherwise isa.usse:+t-c10+))))
    (isa.usse::usse-src0 o 1 (ldb (byte 7 14) insn) (ldb (byte 1 34) insn) (ldb (byte 1 50) insn) 1 8)
    (isa.usse::usse-src12 o 2 (ldb (byte 7 7) insn) (ldb (byte 2 30) insn) (ldb (byte 1 49) insn) 1 8)
    (isa.usse::usse-src12 o 3 (ldb (byte 7 0) insn) (ldb (byte 2 28) insn) (ldb (byte 1 48) insn) 1 8)
    (setf (aref (isa.usse:uo-type o) 1) ctype (aref (isa.usse:uo-type o) 3) ctype)
    (let* ((dep (if (= (aref (isa.usse:uo-bank o) 2) isa.usse:+b-sa+) (aref (isa.usse:usse-dependent cpu) (logand (aref (isa.usse:uo-num o) 2) 255)) 0))
           (unit (if (= dep 0) 0 (- dep 1)))
           ;; the binding: a fragment program's unit u at u, a vertex program's at 16 + u (src/present/gxm.lisp)
           (bind (if (= (ux-fragment x) 1) unit (+ unit 16))))
      (if (or (= dep 0) (> d 3) (/= sb 0) (>= bind 20))
          (ux-refuse x)
          (let* ((format (aref (usk-tex-format (ux-key x)) unit))
                 (type (case fconv (2 isa.usse:+t-f16+) (3 isa.usse:+t-f32+) (otherwise (isa.usse:usse-tex-component-type format))))
                 (bank (cond ((= (isa.usse:uo-secondary o) 1) isa.usse:+b-sa+) ((= (ldb (byte 1 39) insn) 1) isa.usse:+b-pa+) (t isa.usse:+b-temp+)))
                 (dim (if (= d 3) (gfx-code shade-dim dim-cube) (gfx-code shade-dim dim-2d)))
                 (c (ux-load x 1 (case d (1 1) (2 3) (otherwise 7)) 0))
                 (implicit (and (= (ux-fragment x) 1) (<= lod-mode 1)))
                 (v (case lod-mode
                      (3 (let ((gx (ux-load x 3 (if (= d 3) 7 3) 0))
                               (gy (if (= d 3) (ux-load x 3 7 1)
                                       (let ((g (ux-load x 3 12 0)))
                                         (isa.spirv:spv-op (ux-m x) OpVectorShuffle (isa.spirv::sps-t-v4f32 sh) :new g g 2 3 0 1)))))
                           (isa.spirv::sps-sample sh bind dim c (gfx-code shade-lod gradient) 0 gx gy 0)))
                      ((1 2) (let ((lod (ux-load1 x 3 0 0)))
                               (if implicit
                                   (isa.spirv::sps-sample sh bind dim c (gfx-code shade-lod bias) lod 0 0 0)
                                   (isa.spirv::sps-sample sh bind dim c (gfx-code shade-lod explicit) (if (= lod-mode 1) 0 lod) 0 0 0))))
                      (otherwise (isa.spirv::sps-sample sh bind dim c (if implicit (gfx-code shade-lod implicit) (gfx-code shade-lod explicit))
                                                        0 0 0 0)))))
            (isa.usse::usse-slot o 0 (ldb (byte 7 21) insn) bank)
            (setf (aref (isa.usse:uo-type o) 0) type)
            (ux-store x 0 (ux-convert x v isa.usse:+t-f32+ type 1)
                      (ldb (byte 4 0) (- (ash 1 (isa.usse:usse-tex-components format)) 1)) 0
                      (if (isa.usse:usse-float-type-p type) 1 0))
            1)))))

;;; VDUAL: its operands decoded by the instruction run on the scratch invocation (its body's first part);
;;; the two operations (DUAL-ALU) in SPIR-V, then both written
(defun ux-v4op (x op a b)
  "a v4f32 operation: 0 FAdd 1 FSub 2 FMul"
  (declare (type usse-xl x) (type u8 op) (type u32 a b))
  (let ((m (ux-m x)) (t4 (isa.spirv::sps-t-v4f32 (ux-sh x))))
    (case op (0 (isa.spirv:spv-op m OpFAdd t4 :new a b)) (1 (isa.spirv:spv-op m OpFSub t4 :new a b))
      (otherwise (isa.spirv:spv-op m OpFMul t4 :new a b)))))

(defun ux-dual-alu (x code base count wmask cct)
  (declare (type usse-xl x) (type (unsigned-byte 4) code base count wmask) (type u1 cct))
  (let* ((sh (ux-sh x)) (dot (or (= code 1) (= code 2)))
         (smask (if (<= code 5) (if dot (if (= cct 1) 15 7) wmask) 1))
         (a (ux-load x base smask 0))
         (b (if (> count 1) (ux-load x (+ base 1) smask 0) 0))
         (c (if (> count 2) (ux-load x (+ base 2) smask 0) 0))
         (one (ux-f x (fconst :f32 1.0))))
    (case code
      (1 (ux-splat x (ux-dot x a b (if (= cct 1) 4 3)) 1))
      (2 (ux-splat x (ux-dot x a a (if (= cct 1) 4 3)) 1))
      (5 a)
      ((0 8) (ux-v4op x 0 (ux-v4op x 2 a b) c))
      ((3 10) (ux-v4op x 2 a b))
      ((4 9) (ux-v4op x 0 a b))
      (11 (ux-v4op x 1 a (isa.spirv::sps-glsl sh Floor (isa.spirv::sps-t-v4f32 sh) b)))
      (6 (ux-splat x (ux-op2 x 3 one (isa.spirv::sps-glsl sh Sqrt (ux-tf x) (ux-get x a 0 1))) 1))
      (7 (ux-splat x (ux-op2 x 3 one (ux-get x a 0 1)) 1))
      (12 (let ((e (isa.spirv::sps-glsl sh Exp2 (ux-tf x) (ux-get x a 0 1))))
            (ux-splat x (ux-select x (ux-tf x) (isa.spirv:spv-op (ux-m x) OpFOrdEqual (ux-tb x) :new e e) e one) 1)))
      (otherwise (ux-splat x (isa.spirv::sps-glsl sh Log2 (ux-tf x) (ux-get x a 0 1)) 1)))))

(defun ux-vdual (x insn)
  (declare (type usse-xl x) (type (unsigned-byte 64) insn))
  (let* ((o (isa.usse:usse-ops (ux-cpu x))) (cct (ldb (byte 1 59) insn)) (ext (ldb (byte 1 54) insn))
         (f16 (ldb (byte 1 53) insn)) (ustore (= (ldb (byte 1 42) insn) 1))
         (c1 (+ (if (and (= cct 0) (= ext 1)) 8 0) (ldb (byte 3 44) insn)))
         (c2 (+ (* 8 (ldb (byte 1 43) insn)) (ldb (byte 3 18) insn)))
         (fixed (+ (ldb (byte 3 7) insn) (if (and (= cct 1) (= ext 1)) 8 0))))
    ;; the scratch run decoded the slots (and refused what the interpreter refuses)
    (if (or (>= c1 14) (= c2 0) (>= c2 14))
        (ux-refuse x)
        (let* ((n1 (isa.usse::dual-sources c1)) (n2 (isa.usse::dual-sources c2))
               (m1 (if ustore (isa.usse::dual-mask (aref (isa.usse:uo-bank o) 0) (isa.usse::dual-vector-store c1) cct f16) fixed))
               (m2 (if ustore fixed (isa.usse::dual-mask (aref (isa.usse:uo-bank o) 0) (isa.usse::dual-vector-store c2) cct f16)))
               (r1 (ux-dual-alu x c1 2 n1 m1 cct)) (r2 (ux-dual-alu x c2 5 n2 m2 cct)))
          (ux-store x (if ustore 0 1) r1 m1 0 1)
          (ux-store x (if ustore 1 0) r2 m2 0 1)
          1))))

;;; SOP2 (semi.lisp): the bytes as unsigned normalised floats, the factors, the operations, written back
(defun ux-u8f (x v) (declare (type usse-xl x) (type u32 v)) (ux-to-float x v isa.usse:+t-u8+ 0 1))
(defun ux-compl (x v e)
  (declare (type usse-xl x) (type u32 v) (type u1 e))
  (if (= e 1) (ux-op2 x 1 (ux-f x (fconst :f32 1.0)) v) v))
(defun ux-sop (x op a b)
  (declare (type usse-xl x) (type (unsigned-byte 2) op) (type u32 a b))
  (case op
    (0 (ux-op2 x 0 a b)) (1 (ux-op2 x 1 a b))
    (2 (ux-select x (ux-tf x) (isa.spirv:spv-op (ux-m x) OpFOrdLessThan (ux-tb x) :new b a) b a))
    (otherwise (ux-select x (ux-tf x) (isa.spirv:spv-op (ux-m x) OpFOrdLessThan (ux-tb x) :new a b) b a))))
(defun ux-pick (x sel c1 c2 a1 a2)
  (declare (type usse-xl x) (type (unsigned-byte 3) sel) (type u32 c1 c2 a1 a2))
  (case sel (0 (ux-f x 0)) (1 c1) (2 c2) (3 a1) (otherwise a2)))

(defun ux-sop2 (x insn)
  (declare (type usse-xl x) (type (unsigned-byte 64) insn))
  (let* ((o (isa.usse:usse-ops (ux-cpu x))) (csel1 (ldb (byte 3 38) insn)) (csel2 (ldb (byte 3 35) insn))
         (asel1 (ldb (byte 2 52) insn)) (asel2 (ldb (byte 2 41) insn)) (mod1 (ldb (byte 1 20) insn))
         (cmod1 (ldb (byte 1 56) insn)) (cmod2 (ldb (byte 1 47) insn)) (amod1 (ldb (byte 1 43) insn))
         (amod2 (ldb (byte 1 34) insn)) (cop (ldb (byte 2 18) insn)) (aop (ldb (byte 2 16) insn)))
    (if (or (> csel1 4) (> csel2 4) (> asel1 2) (> asel2 2))
        (ux-refuse x)
        (dotimes (r (+ 1 (isa.usse:uo-count o)) 1)
          (let* ((s1 (ux-load x 2 15 (isa.usse:usse-rep o 2 r 1 (isa.usse:uo-mode o))))
                 (s2 (ux-load x 3 15 (isa.usse:usse-rep o 3 r 2 (isa.usse:uo-mode o))))
                 (a1 (ux-compl x (ux-u8f x (ux-get x s1 3 0)) mod1)) (a2 (ux-u8f x (ux-get x s2 3 0))))
            (let ((cs (ux-sop2-color x s1 s2 a1 a2 0 csel1 csel2 cmod1 cmod2 mod1 cop))
                  (cy (ux-sop2-color x s1 s2 a1 a2 1 csel1 csel2 cmod1 cmod2 mod1 cop))
                  (cz (ux-sop2-color x s1 s2 a1 a2 2 csel1 csel2 cmod1 cmod2 mod1 cop))
                  (al (ux-to-int x (ux-sop x aop
                                           (ux-op2 x 2 (ux-compl x (case asel1 (0 (ux-f x 0)) (1 a1) (otherwise a2)) amod1) a1)
                                           (ux-op2 x 2 (ux-compl x (case asel2 (0 (ux-f x 0)) (1 a1) (otherwise a2)) amod2) a2))
                                 isa.usse:+t-u8+ 1)))
              (ux-store x 0 (isa.spirv:spv-op (ux-m x) OpCompositeConstruct (isa.spirv::sps-t-v4i32 (ux-sh x)) :new cs cy cz al)
                        15 (isa.usse:usse-rep o 0 r 3 (isa.usse:uo-mode o)) 0)))))))

(defun ux-sop2-color (x s1 s2 a1 a2 c csel1 csel2 cmod1 cmod2 mod1 cop)
  (declare (type usse-xl x) (type u32 s1 s2 a1 a2) (type (unsigned-byte 2) c cop) (type (unsigned-byte 3) csel1 csel2)
           (type u1 cmod1 cmod2 mod1))
  (let* ((c1 (ux-compl x (ux-u8f x (ux-get x s1 c 0)) mod1)) (c2 (ux-u8f x (ux-get x s2 c 0)))
         (l (ux-op2 x 2 (ux-compl x (ux-pick x csel1 c1 c2 a1 a2) cmod1) c1))
         (r (ux-op2 x 2 (ux-compl x (ux-pick x csel2 c1 c2 a1 a2) cmod2) c2)))
    (ux-to-int x (ux-sop x cop l r) isa.usse:+t-u8+ 1)))

;;; ---- one instruction: the operands, the guard, the operation ---------------------------------------

(defun ux-insn (x insn pc)
  "the SPIR-V of INSN (at PC) into the block being written; the translation fails when it cannot be written"
  (declare (type usse-xl x) (type (unsigned-byte 64) insn) (type u32 pc))
  (let* ((sh (ux-sh x)) (m (ux-m x)) (cpu (ux-cpu x)) (index (isa.usse:usse-decode insn))
         (pred (isa.usse:usse-predicate insn)))
    (setf (ux-steps x) (+ (ux-steps x) 1))
    (cond
      ((/= (ux-why x) 0) nil)
      ((< index 0) (setf (ux-fail-op x) index (ux-fail-pc x) pc) (ussespv-fail x 6))
      ((>= pred 7) (setf (ux-fail-op x) index (ux-fail-pc x) pc) (ussespv-fail x 6))
      (t
       ;; the operand decode: the ISA's pure OPS- form, else the instruction itself run on the scratch
       ;; invocation (its decode is its body's first part; what it computes there is dropped)
       (setf (isa.usse:usse-exc cpu) 0)
       (when (= (ussespv-ops cpu index insn) 0)
         (usse-case index
           ((sop2m sop3 vldst i8mad i8mad2 br smp kill vpck smlsi smbo) nil)
           (otherwise (isa.usse:usse-execute cpu insn))))
       (if (/= (isa.usse:usse-exc cpu) 0)
           (progn (setf (ux-fail-op x) index (ux-fail-pc x) pc) (ussespv-fail x (max 1 (isa.usse:usse-why cpu))))
           (let ((merge 0))
             (declare (type u32 merge))
             (when (/= pred 0)
               (let* ((p (if (<= pred 4) (- pred 1) (- pred 5)))
                      (b (isa.spirv:spv-op m OpINotEqual (ux-tb x) :new (ux-load-word x 5 p) (ux-i x 0)))
                      (c (if (<= pred 4) b (isa.spirv:spv-op m OpLogicalNot (ux-tb x) :new b)))
                      (yes (isa.spirv::spv-id m)))
                 (setq merge (isa.spirv::spv-id m))
                 (isa.spirv::sps-if sh c yes merge merge)
                 (isa.spirv::sps-label sh yes)))
             (when (and (= (ux-plan x index insn) 0) (= (ux-hand x index insn) 0))
               (ussespv-fail x +ussespv-why-refused+))
             (when (and (/= (ux-why x) 0) (< (ux-fail-op x) 0)) (setf (ux-fail-op x) index (ux-fail-pc x) pc))
             (if (/= merge 0)
                 (progn (when (= (isa.spirv::sps-closed sh) 0) (isa.spirv::sps-branch sh merge))
                        (isa.spirv::sps-label sh merge))
                 (when (= (isa.spirv::sps-closed sh) 1)
                   ;; after a KILL: what follows is unreachable
                   (isa.spirv::sps-label sh (isa.spirv::spv-id m))))))))
    nil))

;;; ---- a program's code: straight, or a loop over its blocks ------------------------------------------

(defun ux-word (addr pc) (declare (type u32 addr pc)) (mem-read 64 (wrap 32 (+ addr (* 8 pc))) :le))

(defun ux-code (x addr count)
  "the program of COUNT words at ADDR"
  (declare (type usse-xl x) (type u32 addr count))
  (let ((sh (ux-sh x)) (m (ux-m x)) (flow 0))
    (declare (type u1 flow))
    (when (> count 1024) (ussespv-fail x 2) (return-from ux-code nil))
    (dotimes (i (+ count 1)) (setf (aref (ux-leader x) i) 0))
    (setf (aref (ux-leader x) 0) 1)
    (dotimes (pc count)
      (let ((w (ux-word addr pc)))
        (when (isa.usse:usse-branch-p w)
          (let ((target (+ pc (isa.usse:usse-branch-offset w))))
            (cond ((= (ldb (byte 1 41) w) 1) (setf (ux-fail-op x) (usse-index br) (ux-fail-pc x) pc) (ussespv-fail x +ussespv-why-refused+))
                  ((or (< target 0) (> target count)) (setf (ux-fail-pc x) pc) (ussespv-fail x 6))
                  (t (setq flow 1)
                     (setf (aref (ux-leader x) target) 1 (aref (ux-leader x) (+ pc 1)) 1)))))))
    (cond
      ((/= (ux-why x) 0) nil)
      ((= flow 0) (dotimes (pc count) (ux-insn x (ux-word addr pc) pc)))
      (t
       (let* ((ti (ux-ti x)) (tb (ux-tb x))
              (pcv (isa.spirv::sps-private-init sh (isa.spirv::sps-p-priv-i32 sh) (ux-i x 0)))
              (trips (isa.spirv::sps-private-init sh (isa.spirv::sps-p-priv-i32 sh) (ux-i x 0)))
              (header (isa.spirv::spv-id m)) (body (isa.spirv::spv-id m)) (cont (isa.spirv::spv-id m))
              (merge (isa.spirv::spv-id m)) (cases (isa.spirv::spv-id m)))
         (dotimes (pc count) (when (= (aref (ux-leader x) pc) 1) (setf (aref (ux-label x) pc) (isa.spirv::spv-id m))))
         (isa.spirv:spv-op m OpStore pcv (ux-i x 0))
         (isa.spirv::sps-branch sh header)
         (isa.spirv::sps-label sh header)
         (isa.spirv:spv-op m OpLoopMerge merge cont 'None)
         (isa.spirv::sps-branch sh body)
         (isa.spirv::sps-label sh body)
         (let ((now (isa.spirv:spv-op m OpLoad ti :new pcv)))
           (isa.spirv:spv-op m OpSelectionMerge cases 'None)
           (let ((at (isa.spirv::spv-open m :code OpSwitch)))
             (isa.spirv::spv-put m :code now)
             (isa.spirv::spv-put m :code cases)
             (dotimes (pc count)
               (when (= (aref (ux-leader x) pc) 1)
                 (isa.spirv::spv-put m :code pc)
                 (isa.spirv::spv-put m :code (aref (ux-label x) pc))))
             (isa.spirv::spv-close m :code at)))
         (setf (isa.spirv::sps-closed sh) 1)
         (dotimes (pc count)
           (when (= (aref (ux-leader x) pc) 1)
             (isa.spirv::sps-label sh (aref (ux-label x) pc))
             ;; the block: to the next leader, its last instruction a BR or not
             (let ((end (+ pc 1)))
               (loop (when (or (>= end count) (= (aref (ux-leader x) end) 1)) (return)) (setq end (+ end 1)))
               (let* ((last (ux-word addr (- end 1))) (br (isa.usse:usse-branch-p last)))
                 (do ((i pc (+ i 1))) ((>= i (if br (- end 1) end)))
                   (ux-insn x (ux-word addr i) i))
                 (let ((to (ux-i x end)))
                   (when br
                     (let ((pred (isa.usse:usse-predicate last))
                           (target (ux-i x (wrap 32 (+ (- end 1) (isa.usse:usse-branch-offset last))))))
                       (setq to (if (= pred 0)
                                    target
                                    (let* ((b (isa.spirv:spv-op m OpINotEqual tb :new
                                                                (ux-load-word x 5 (if (<= pred 4) (- pred 1) (- pred 5))) (ux-i x 0)))
                                           (c (if (<= pred 4) b (isa.spirv:spv-op m OpLogicalNot tb :new b))))
                                      (ux-select x ti c target to))))))
                   (when (= (isa.spirv::sps-closed sh) 0)
                     (isa.spirv:spv-op m OpStore pcv to)
                     (isa.spirv::sps-branch sh cases)))))))
         (isa.spirv::sps-label sh cases)
         (isa.spirv::sps-branch sh cont)
         (isa.spirv::sps-label sh cont)
         ;; the end, or a trip limit (a program that does not end on the device ends here)
         (let ((n (isa.spirv:spv-op m OpIAdd ti :new (isa.spirv:spv-op m OpLoad ti :new trips) (ux-i x 1))))
           (isa.spirv:spv-op m OpStore trips n)
           (let ((done (isa.spirv:spv-op m OpLogicalOr tb :new
                                         (isa.spirv:spv-op m OpSGreaterThanEqual tb :new (isa.spirv:spv-op m OpLoad ti :new pcv)
                                                           (ux-i x count))
                                         (isa.spirv:spv-op m OpSGreaterThan tb :new n (ux-i x 65536)))))
             (isa.spirv:spv-op m OpBranchConditional done merge header)
             (setf (isa.spirv::sps-closed sh) 1)))
         (isa.spirv::sps-label sh merge))))
    nil))

;;; ---- the interface -------------------------------------------------------------------------------

(defmacro ussespv-nan-preserve ()
  (if (isa.vk:vk-limit isa.vk::shader-signed-zero-inf-nan-preserve-float32) 1 0))

(defun ux-begin (x stage)
  (declare (type usse-xl x) (type u8 stage))
  (let ((sh (ux-sh x)))
    (isa.spirv::sps-begin sh stage)
    (setf (isa.spirv::sps-harness sh) (usk-harness (ux-key x)) (isa.spirv::sps-nan-preserve sh) (ussespv-nan-preserve))
    (dotimes (i 6) (setf (aref (ux-bank x) i) 0))
    (setf (ux-why x) 0 (ux-fail-op x) -1 (ux-fail-pc x) 0 (ux-steps x) 0 (ux-depth-var x) 0 (ux-count x) 0
          (ux-data-var x) 0 (ux-data-ptr x) 0
          (ux-fragment x) (if (= stage (gfx-code shade-stage fragment)) 1 0))
    (isa.usse:usse-reset (ux-cpu x) (ux-fragment x))
    nil))

(defun ux-set-slot (x k num bank type)
  (declare (type usse-xl x) (type (unsigned-byte 4) k) (type u32 num) (type u8 bank type))
  (let ((o (isa.usse:usse-ops (ux-cpu x))))
    (setf (aref (isa.usse:uo-bank o) k) bank (aref (isa.usse:uo-num o) k) num (aref (isa.usse:uo-type o) k) type
          (aref (isa.usse:uo-swz o) k) #x3210 (aref (isa.usse:uo-flags o) k) 0)
    nil))

(defun ux-store-input (x bank dest type v n)
  "the first N components of the v4f32 id V into registers from DEST of BANK in TYPE (store_input)"
  (declare (type usse-xl x) (type u8 bank type n) (type u32 dest v))
  (ux-set-slot x 0 dest bank type)
  (ux-store x 0 (ux-convert x v isa.usse:+t-f32+ type 1) (ldb (byte 4 0) (- (ash 1 n) 1)) 0
            (if (isa.usse:usse-float-type-p type) 1 0)))

(defun ux-harness-in (x)
  "the harness's inputs: slots 0-15 PA words 0-63, 16-31 SA words 0-63"
  (declare (type usse-xl x))
  (let ((sh (ux-sh x)))
    (dotimes (s 32)
      (let ((v (isa.spirv::sps-input sh s)))
        (dotimes (c 4)
          (ux-store-word x (if (< s 16) isa.usse:+b-pa+ isa.usse:+b-sa+) (+ (* 4 (mod s 16)) c)
                         (ux-i-of-f x (ux-get x v c 1))))))))

(defun ux-harness-out (x)
  "the harness's outputs: slots 0-7 O 0-31, 8-23 the temporaries 0-63, 24-27 the internal registers, 28 P0-P3"
  (declare (type usse-xl x))
  (let ((sh (ux-sh x)) (t4 (isa.spirv::sps-t-v4f32 (ux-sh x))))
    (dotimes (s 29)
      (let ((bank (cond ((< s 8) isa.usse:+b-out+) ((< s 24) isa.usse:+b-temp+) ((< s 28) isa.usse:+b-internal+) (t 5)))
            (base (cond ((< s 8) (* 4 s)) ((< s 24) (* 4 (- s 8))) ((< s 28) (* 4 (- s 24))) (t 0))))
        (isa.spirv::sps-output sh s
                               (isa.spirv:spv-op (ux-m x) OpCompositeConstruct t4 :new
                                                 (ux-harness-word x bank base) (ux-harness-word x bank (+ base 1))
                                                 (ux-harness-word x bank (+ base 2)) (ux-harness-word x bank (+ base 3))))))))

(defun ux-harness-word (x bank i)
  (declare (type usse-xl x) (type u8 bank) (type u32 i))
  (if (= bank 5)
      (isa.spirv:spv-op (ux-m x) OpConvertSToF (ux-tf x) :new (ux-load-word x 5 i))
      (ux-f-of-i x (ux-load-word x bank i))))

(defun ux-data-word (x i)
  "word I (an i32 id) of the data block, set 1 binding 2 (a storage buffer of 32-bit words at the draw's
   dynamic offset, src/present/gxm.lisp) -> an i32 id"
  (declare (type usse-xl x) (type u32 i))
  (let ((sh (ux-sh x)) (m (ux-m x)))
    (when (= (ux-data-var x) 0)
      (let* ((rt (isa.spirv:spv-op m OpTypeRuntimeArray :new (ux-ti x)))
             (st (isa.spirv:spv-op m OpTypeStruct :new rt))
             (ptr (isa.spirv:spv-op m OpTypePointer :new 'Uniform st))
             (var (isa.spirv:spv-op-in m :types OpVariable ptr :new 'Uniform)))
        (isa.spirv:spv-op m OpDecorate rt 'ArrayStride 4)
        (isa.spirv:spv-op m OpMemberDecorate st 0 'Offset 0)
        (isa.spirv:spv-op m OpMemberDecorate st 0 'NonWritable)
        (isa.spirv:spv-op m OpDecorate st 'BufferBlock)
        (isa.spirv:spv-op m OpDecorate var 'DescriptorSet 1)
        (isa.spirv:spv-op m OpDecorate var 'Binding 2)
        (setf (ux-data-var x) var (ux-data-ptr x) (isa.spirv:spv-op m OpTypePointer :new 'Uniform (ux-ti x)))))
    (isa.spirv:spv-op m OpLoad (ux-ti x) :new
                      (isa.spirv:spv-op m OpAccessChain (ux-data-ptr x) :new (ux-data-var x) (isa.spirv::sps-i32 sh 0) i))))

(defun ux-uniforms (x g)
  "the uniform buffers into SA: container c's words (0..13, 14 the default) from its base register, read
   from the data block at the word offset its stage's entry c gives (word 16 s + c; 0: no buffer, zeros);
   the literals, the dependent samplers"
  (declare (type usse-xl x) (type isa.usse:gxp g))
  (let ((m (ux-m x)))
    (dotimes (i (min (isa.usse:gxp-container-count g) 64))
      (let* ((c (+ (isa.usse:gxp-containers g) (* 8 i))) (index (mem-read 16 c :le))
             (start (mem-read 16 (+ c 4) :le)) (n (min 256 (mem-read 16 (+ c 6) :le))))
        (when (and (<= index 14) (> n 0))
          (let* ((off (ux-data-word x (ux-i x (+ (* 16 (ux-fragment x)) index))))
                 (has (isa.spirv:spv-op m OpINotEqual (ux-tb x) :new off (ux-i x 0))))
            (dotimes (k (min n (- 256 start)))
              (ux-store-word x isa.usse:+b-sa+ (+ start k)
                             (ux-select x (ux-ti x) has
                                        (ux-data-word x (isa.spirv:spv-op m OpIAdd (ux-ti x) :new off (ux-i x k)))
                                        (ux-i x 0))))))))
    ;; the literals (constants) and the dependent samplers (the scratch invocation's, at translation)
    (isa.usse:gxp-setup (ux-cpu x) g 0)
    (let ((base (isa.usse:gxp-sa-base g)))
      (dotimes (i (min (isa.usse:gxp-literal-count g) 256))
        (let ((r (+ base (mem-read 32 (+ (isa.usse:gxp-literals g) (* 8 i)) :le))))
          (ux-store-word x isa.usse:+b-sa+ r (ux-i x (mem-read 32 (+ (isa.usse:gxp-literals g) (* 8 i) 4) :le))))))
    nil))

(defun ux-vertex-inputs (x g)
  "attribute parameter i (in program order: its rank) at input location i, a vec4 of floats, into PA from
   its resource register in its parameter type (src/present/gxm.lisp feeds each attribute so)"
  (declare (type usse-xl x) (type isa.usse:gxp g))
  (let ((sh (ux-sh x)) (f (isa.spirv::sps-iface (ux-sh x))) (rank 0))
    (declare (type u32 rank))
    (dotimes (i (min (isa.usse:gxp-param-count g) 256))
      (let ((p (isa.usse:gxp-param g i)))
        (when (= (isa.usse:gxp-param-category p) 0)
          (when (< rank 16)
            (let ((type (isa.usse:gxp-param-store-type (isa.usse:gxp-param-type p)))
                  (total (* (isa.usse:gxp-param-components p) (max 1 (isa.usse:gxp-param-array-size p)))))
              (shade-iface-input f rank (gfx-code shade-slot attribute) rank 0)
              (ux-store-input x isa.usse:+b-pa+ (isa.usse:gxp-param-resource p) type (isa.spirv::sps-input sh rank)
                              (max 1 (min 4 total)))))
          (setq rank (+ rank 1)))))
    nil))

(defun ux-varying-location (id)
  "a varying's id (info & #x4000F000) -> its location (ScarletNX fragment_inputs), 99 for none"
  (declare (type u32 id))
  (case id (#xD000 0) (#xC000 3) (#xA000 1) (#xB000 2) (#x0 4) (#x1000 5) (#x2000 6) (#x3000 7) (#x4000 8)
    (#x5000 9) (#x6000 10) (#x7000 11) (#x8000 12) (#x9000 13) (otherwise 99)))

(defun ux-fragment-inputs (x g)
  "the varyings into PA and the non-dependent texture reads (ScarletNX fragment_inputs)"
  (declare (type usse-xl x) (type isa.usse:gxp g))
  (let ((sh (ux-sh x)) (f (isa.spirv::sps-iface (ux-sh x))) (pa 0))
    (declare (type u32 pa))
    (dotimes (i (min (isa.usse:gxp-in-count g) 32))
      (let* ((d (+ (isa.usse:gxp-inputs g) (* 16 i))) (info (mem-read 32 d :le)) (resource (mem-read 32 (+ d 4) :le))
             (size (mem-read 32 (+ d 8) :le)) (components (mem-read 32 (+ d 12) :le)))
        (when (/= (logand info #x4000F000) #xF000)
          (let* ((id (logand info #x4000F000)) (loc (ux-varying-location id)) (it (logand info #x30100000))
                 (type (cond ((= it #x20000000) isa.usse:+t-f16+)
                             ((= it #x100000) (if (or (= id #xA000) (= id #xB000)) isa.usse:+t-f32+ isa.usse:+t-u8+))
                             ((or (= id #xA000) (= id #xB000)) isa.usse:+t-u8+)
                             (t isa.usse:+t-f32+)))
                 (regs (+ (ldb (byte 2 4) size) 1)) (n (+ (ldb (byte 2 22) info) 1)))
            (if (or (= loc 99) (= it #x10000000) (logbitp 30 id))
                (ussespv-fail x +ussespv-why-varying+)
                (let ((slot (if (= loc 0) 20 loc)))
                  (if (= loc 0)
                      (shade-iface-input f slot (gfx-code shade-slot frag-coord) 0 0)
                      (shade-iface-input f slot (gfx-code shade-slot varying) loc (gfx-code shade-interp smooth)))
                  (ux-store-input x isa.usse:+b-pa+ pa type (isa.spirv::sps-input sh slot)
                                  (min 4 (max n (* regs (isa.usse:usse-packed-count type)))))
                  (setq pa (+ pa regs))))))
        (let ((coord (logand info #x40F)))
          (when (/= coord #xF)
            (if (or (>= coord 10) (>= resource 16))
                (ussespv-fail x +ussespv-why-texread+)
                (let* ((ct (ldb (byte 2 4) components))
                       (format (aref (usk-tex-format (ux-key x)) resource))
                       (type (case ct (3 isa.usse:+t-f32+) (2 isa.usse:+t-f16+) (otherwise (isa.usse:usse-tex-component-type format))))
                       (sw (logand info #x300))
                       (cube (isa.usse:gxp-sampler-cube g resource))
                       (slot (+ 4 coord)))
                  (shade-iface-input f slot (gfx-code shade-slot varying) (+ 4 coord) (gfx-code shade-interp smooth))
                  (let* ((c (isa.spirv::sps-input sh slot))
                         (c (if (= sw #x200) (isa.spirv:spv-op (ux-m x) OpVectorShuffle (isa.spirv::sps-t-v4f32 sh) :new c c 0 1 3 2) c))
                         (v (isa.spirv::sps-sample sh resource (if (= cube 1) (gfx-code shade-dim dim-cube) (gfx-code shade-dim dim-2d))
                                                   c (gfx-code shade-lod implicit) 0 0 0
                                                   (if (and (/= sw 0) (= cube 0) (or (= sw #x300) (= sw #x200))) +shade-sample-project+ 0)))
                         (regs (+ (ldb (byte 2 6) size) 1)))
                    (ux-store-input x isa.usse:+b-pa+ pa type v
                                    (min 4 (max (isa.usse:usse-tex-components format) (* regs (isa.usse:usse-packed-count type)))))
                    (setq pa (+ pa regs)))))))))
    nil))

(defun ux-vertex-outputs (x g)
  "O0-3 the position, then the varyings vo1 and vo2 name in order (ScarletNX vertex_outputs)"
  (declare (type usse-xl x) (type isa.usse:gxp g))
  (let* ((sh (ux-sh x)) (f (isa.spirv::sps-iface sh)) (vo1 (isa.usse:gxp-vo1 g)) (vo2 (isa.usse:gxp-vo2 g)) (o 4))
    (declare (type u32 o))
    (ux-set-slot x 0 0 isa.usse:+b-out+ isa.usse:+t-f32+)
    (shade-iface-output f 0 (gfx-code shade-slot position) 0)
    (isa.spirv::sps-output sh 0 (ux-position x (ux-load x 0 15 0)))
    (dotimes (i 13)
      (let* ((present (case i (0 (logbitp 11 vo1)) (1 (logbitp 10 vo1)) (2 (logbitp 9 vo1)) (otherwise (/= (ldb (byte 3 (* 3 (- i 3))) vo2) 0))))
             (info (if (>= i 3) (ldb (byte 3 (* 3 (- i 3))) vo2) 0))
             (n (case i ((0 1) 4) (2 2) (otherwise (+ (if (logbitp 0 info) 2 0) (if (logbitp 1 info) 1 0) (if (logbitp 2 info) 1 0)))))
             (loc (if (< i 3) (+ i 1) (+ i 1))))
        (shade-iface-output f loc (gfx-code shade-slot varying) loc)
        (if present
            (progn (ux-set-slot x 0 o isa.usse:+b-out+ isa.usse:+t-f32+)
                   (isa.spirv::sps-output sh loc (ux-load x 0 15 0))
                   (setq o (+ o n)))
            (isa.spirv::sps-output sh loc (isa.spirv::sps-splat sh 0.0)))))
    (when (logbitp 8 vo1)
      (ux-set-slot x 0 o isa.usse:+b-out+ isa.usse:+t-f32+)
      (shade-iface-output f 16 (gfx-code shade-slot point-size) 0)
      (isa.spirv::sps-output sh 16 (ux-load x 0 1 0)))
    nil))

(defun ux-position (x p)
  "the position P (a v4f32 id) as Vulkan takes it, by the data block's words 32-36 (src/present/gxm.lisp):
   with the viewport on (word 34), x y as they are (the presenter's Vulkan viewport is GXM's) and z by the
   key's depth form: 0, the viewport's depth transform here, z' = zscale z + zoffset w (words 33 and 32), so
   that z' / w = zoffset + zscale z / w, the window's depth, with Vulkan's depth range [0, 1] (the default
   zoffset = zscale = 0.5 turns [-w, w] into [0, w]); 1, z as it is (the viewport's depth range is the
   transform, clip z in [-w, w]). Off, x y window coordinates made clip coordinates over the target (words
   35 and 36, its width and height, the Vulkan viewport (0, 0, width, height)): x' = 2 x / width - 1, y'
   alike, and z' = w [SCARLETNX src/vita/gpu/usse.c, vertex_outputs; the user took ScarletNX as the source,
   *(unverified)*]"
  (declare (type usse-xl x) (type u32 p))
  (let* ((m (ux-m x)) (f (ux-tf x))
         (px (ux-get x p 0 1)) (py (ux-get x p 1 1)) (pz (ux-get x p 2 1)) (pw (ux-get x p 3 1))
         (on (isa.spirv:spv-op m OpINotEqual (ux-tb x) :new (ux-data-word x (ux-i x 34)) (ux-i x 0)))
         (w (ux-f-of-i x (ux-data-word x (ux-i x 35)))) (h (ux-f-of-i x (ux-data-word x (ux-i x 36))))
         (two (ux-f x (fconst :f32 2.0))) (one (ux-f x (fconst :f32 1.0)))
         (sx (ux-op2 x 1 (ux-op2 x 3 (ux-op2 x 2 px two) w) one))
         (sy (ux-op2 x 1 (ux-op2 x 3 (ux-op2 x 2 py two) h) one))
         (z (if (= (usk-depth-form (ux-key x)) 1)
                pz
                (let ((zo (ux-f-of-i x (ux-data-word x (ux-i x 32)))) (zs (ux-f-of-i x (ux-data-word x (ux-i x 33)))))
                  (ux-op2 x 0 (ux-op2 x 2 zs pz) (ux-op2 x 2 zo pw))))))
    (isa.spirv:spv-op m OpCompositeConstruct (isa.spirv::sps-t-v4f32 (ux-sh x)) :new
                      (ux-select x f on px sx) (ux-select x f on py sy) (ux-select x f on z pw) pw)))

(defun ux-fragment-color-in (x g)
  "a program that reads its pixel's colour (GXP flag 7) starts with it in O0, in the output type (ScarletNX)"
  (declare (type usse-xl x) (type isa.usse:gxp g))
  (let* ((type (isa.usse:gxp-param-store-type (isa.usse:gxp-out-type g)))
         (type (if (or (= type isa.usse:+t-i32+) (= type isa.usse:+t-u32+)) isa.usse:+t-f32+ type)))
    (ux-store-input x isa.usse:+b-out+ 0 type (isa.spirv::sps-pixel-color (ux-sh x)) 4)
    nil))

(defun ux-fragment-output (x g)
  "the colour at location 0: PA (O with NATIVECOLOR) from the output register, in the output type"
  (declare (type usse-xl x) (type isa.usse:gxp g))
  (let* ((sh (ux-sh x)) (native (logbitp 6 (isa.usse:gxp-flags g)))
         (type (isa.usse:gxp-param-store-type (isa.usse:gxp-out-type g)))
         (type (if (or (= type isa.usse:+t-i32+) (= type isa.usse:+t-u32+)) isa.usse:+t-f32+ type))
         (offset (if (and (not native) (= (isa.usse:gxp-out-type g) 1)) (isa.usse:gxp-out-reg g) 0)))
    (ux-set-slot x 0 offset (if native isa.usse:+b-out+ isa.usse:+b-pa+) type)
    (shade-iface-output (isa.spirv::sps-iface sh) 0 (gfx-code shade-slot color) 0)
    (isa.spirv::sps-output sh 0 (ux-convert x (ux-load x 0 15 0) type isa.usse:+t-f32+ 1))
    nil))

;;; ---- the entry points ------------------------------------------------------------------------------

(defun ussespv-translate (x addr)
  "the GXP program at ADDR under the key (UX-KEY) as a SPIR-V module in UX-WORDS -> its word count, 0 when it
   failed (UX-WHY, UX-FAIL-OP, UX-FAIL-PC say why)"
  (declare (type usse-xl x) (type u32 addr))
  (let* ((g (isa.usse:gxp-parse addr)) (sh (ux-sh x)) (frag (isa.usse:gxp-fragment g)))
    (ux-begin x (if (= frag 1) (gfx-code shade-stage fragment) (gfx-code shade-stage vertex)))
    (cond ((= (isa.usse:gxp-valid g) 0) (ussespv-fail x 6))
          ((and (logbitp 7 (isa.usse:gxp-flags g)) (= (usk-local-read (ux-key x)) 0)) ; reads its pixel's colour
           (ussespv-fail x +ussespv-why-color+))
          (t
           (when (and (= frag 1) (logbitp 4 (isa.usse:gxp-flags g)))
             (let ((f (isa.spirv::sps-iface sh)))
               (shade-iface-output f 1 (gfx-code shade-slot depth) 0)
               (shade-iface-input f 20 (gfx-code shade-slot frag-coord) 0 0)
               (setf (ux-depth-var x) (isa.spirv::sps-output-var sh 1))
               (isa.spirv:spv-op (ux-m x) OpStore (ux-depth-var x) (ux-get x (isa.spirv::sps-input sh 20) 2 1))))
           (ux-uniforms x g)
           (if (= frag 1) (ux-fragment-inputs x g) (ux-vertex-inputs x g))
           (when (and (= frag 1) (logbitp 7 (isa.usse:gxp-flags g))) (ux-fragment-color-in x g))
           (when (> (isa.usse:gxp-secondary-count g) 0)
             (setf (isa.usse:uo-secondary (isa.usse:usse-ops (ux-cpu x))) 1)
             (ux-code x (isa.usse:gxp-secondary g) (isa.usse:gxp-secondary-count g))
             (setf (isa.usse:uo-secondary (isa.usse:usse-ops (ux-cpu x))) 0)
             (isa.usse:usse-ops-reset-repeats (isa.usse:usse-ops (ux-cpu x))))
           (ux-code x (isa.usse:gxp-primary g) (isa.usse:gxp-primary-count g))
           (when (= (ux-why x) 0)
             (if (= frag 1) (ux-fragment-output x g) (ux-vertex-outputs x g)))))
    (ux-finish x)))

(defun ussespv-translate-code (x addr count fragment)
  "the program of COUNT words at ADDR in the test harness (USK-HARNESS set) -> its word count, 0 when it failed"
  (declare (type usse-xl x) (type u32 addr count) (type u1 fragment))
  (setf (usk-harness (ux-key x)) 1)
  (ux-begin x (if (= fragment 1) (gfx-code shade-stage fragment) (gfx-code shade-stage vertex)))
  (ux-harness-in x)
  (ux-code x addr count)
  (when (= (ux-why x) 0)
    (when (= (isa.spirv::sps-closed (ux-sh x)) 1) (isa.spirv::sps-label (ux-sh x) (isa.spirv::spv-id (ux-m x))))
    (ux-harness-out x))
  (ux-finish x))

(defun ux-finish (x)
  (declare (type usse-xl x))
  (let ((n (isa.spirv::sps-finish (ux-sh x) (ux-words x))))
    (setf (ux-count x) (if (= (ux-why x) 0) n 0))
    (ux-count x)))
