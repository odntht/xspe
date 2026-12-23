;;;; vp.lisp - the RSX vertex program: encodings, decoders, semantics on the shading machine, the interpreter.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The vertex program lives inside the RSX: 544 slots of four 32-bit words
;;;; D0..D3 (rsx-program, uploaded with NV4097_SET_TRANSFORM_PROGRAM), run from
;;;; NV4097_SET_TRANSFORM_PROGRAM_START until an instruction with the end bit.
;;;; One instruction issues a VECTOR operation and a SCALAR operation together
;;;; on shared sources, so the word is described as two ISAs over the same
;;;; 128 bits (D0 most significant), each ignoring the other's opcode:
;;;;
;;;;   RSX-VPV  the vector slot, D1 bits 22..26  (MOV MUL ADD MAD DP3 ... TXL)
;;;;   RSX-VPS  the scalar slot, D1 bits 27..31  (MOV RCP ... BRA CAL RET ...)
;;;;
;;;; Fields (D0 bit 31 is bit 127 of the word):
;;;;   D0  vres: the vector result goes to an output register (and the scalar
;;;;       one may not); ccu0/ccu1 condition update; sat; ccs: condition
;;;;       register 0/1; ars: address register 0/1; abs0..2; dtmp: the vector
;;;;       temporary (63 none); cct: conditional write; cond: lt 1 eq 2 gt 4;
;;;;       cswx..csww: the condition swizzle; aswz: the address component
;;;;   D1  sop, vop; csrc: constant index; isrc: input index; src0 (17 bits
;;;;       across D1 and D2)
;;;;   D2  src1; src2 (17 bits across D2 and D3)
;;;;   D3  scalar and vector write masks; stmp: the scalar temporary (63
;;;;       none); dst: the output register (31 none); icst: the constant is
;;;;       indexed by an address register; end
;;;; A source operand: type (bits 0..1: 1 temporary, 2 input, 3 constant),
;;;; temporary (2..7), swizzle (8..15: w z y x, two bits each), negate (16).
;;;; Branches take their target from src2 and abs2: slot = abs2 << 9 | src2
;;;; bits 11..16 << 3 | src2 bits 8..10; BRB/CLB test transform branch bit
;;;; src2 bits 2..6 against src2 bit 7.
;;;;
;;;; Semantics are written on the shading machine of src/core/shade.lisp
;;;; (CPU is a SHADE) in its vocabulary: FMAP for lane-wise float
;;;; operations, so that src/isel/rsxspv.lisp can match them against SPIR-V.
;;;; The forms VP-SRC (a source operand as a vec4), VP-SRCX (its x component
;;;; in every lane), VP-VEC-WRITE and VP-SCA-WRITE (the result to its
;;;; destinations under the masks) are the operands and the writeback that
;;;; every operation shares.
;;;;
;;;; Facts from [RPCS3] (docs/refs.md): RSXVertexProgram.h, VertexProgramDecompiler.cpp and
;;;; its GLSL interpreter (behaviour reference only). Unverified on hardware
;;;; and marked so: the order of the two slots (here: vector first, the
;;;; scalar operation sees its result), EXP/LOG (written as NV_vertex_program
;;;; defines them), the TXL level (the coordinates' w), PSH/POP (not done).

(in-package :isa.rsx)

(defisa rsx-vpv :width 128 :endian :big :state shade
  :doc "The RSX vertex program, vector slot")
(defisa rsx-vps :width 128 :endian :big :state shade
  :doc "The RSX vertex program, scalar slot")

;; its registers: slots and constants are state.lisp's RSX-PROGRAM-WORDS and RSX-CONSTANT-WORDS
(defconstant +vp-temps+ 32 "R0..R31; with 48 in bits 16.. of NV4097_SET_TRANSFORM_TIMEOUT, 32 else, R0..R47 ([PSL1GHT], librsx's
  LoadVertexProgramBlock)")

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *vp-results*
    '((rsx-vpv :temp dtmp :out (vres) :mask (vmx vmy vmz vmw)) (rsx-vps :temp stmp :out nil :mask (smx smy smz smw)))
    "where a slot's result goes (VP-WRITE-VEC, VP-WRITE-SCA): the field of its temporary, all ones for none; the bits that
     send it to output DST; its write mask. With neither a temporary nor an output it goes to the condition register CCS")
  (defun vp-encoding (vop sop)
    "the 128-bit encoding with the vector opcode VOP and the scalar SOP (nil: not decoded)"
    (flet ((bits5 (x) (if x (format nil "~5,'0B" x) "-----")))
      (concatenate 'string
                   ;; D0
                   "- vres:1 ccu1:1 - iin:1 sat:1 ccs:1 ars:1 abs2:1 abs1:1 abs0:1 dtmp:6 ccu0:1 cct:1 ccnd:3 "
                   "cswx:2 cswy:2 cswz:2 csww:2 aswz:2 "
                   ;; D1, D2, D3
                   (bits5 sop) " " (bits5 vop) " csrc:10 isrc:4 src0:17 src1:17 src2:17 "
                   "smx:1 smy:1 smz:1 smw:1 vmx:1 vmy:1 vmz:1 vmw:1 stmp:6 dst:5 icst:1 end:1"))))

;; (defvp vec|sca name opcode doc body...): one operation of a slot
(defmacro defvp (slot name opcode doc &body body)
  (ecase slot
    (vec `(definsn rsx-vpv ,name ,(vp-encoding opcode nil) (:doc ,doc) ,@body))
    (sca `(definsn rsx-vps ,name ,(vp-encoding nil opcode) (:doc ,doc) ,@body))))

;;; ---- operands ------------------------------------------------------------------------------------

(defun vp-swizzle-sel (operand)
  "the core swizzle selector (component k from bits 2k) of a VP operand (x in bits 14..15)"
  (declare (type (unsigned-byte 17) operand))
  (logior (ldb (byte 2 14) operand) (ash (ldb (byte 2 12) operand) 2)
          (ash (ldb (byte 2 10) operand) 4) (ash (ldb (byte 2 8) operand) 6)))

(defun vp-const-index (sh insn)
  "the constant a source reads: csrc, or csrc + the address register's
   component (icst), modulo 512; 512 for an out of range direct read (0)"
  (declare (type shade sh) (type (unsigned-byte 128) insn))
  (let ((csrc (ldb (byte 10 76) insn)))
    (if (= (ldb (byte 1 1) insn) 1)
        (let ((a (lane-be 32 (shade-addr sh (ldb (byte 1 120) insn)) (ldb (byte 2 96) insn))))
          (ldb (byte 9 0) (+ csrc a)))
        (if (< csrc 468) csrc 512))))

(defvec vp-operand-value ((raw vec4) (sel (unsigned-byte 8)) (abs (unsigned-byte 1)) (neg (unsigned-byte 1)))
  "a source's register RAW swizzled by SEL, made absolute (ABS), negated (NEG)"
  (fmap (x) (if (= neg 1)
                (fneg :f32 (if (= abs 1) (fabs :f32 x) x))
                (if (= abs 1) (fabs :f32 x) x))
        (vec4-swizzle raw sel)))

(defun vp-operand (sh insn operand abs)
  "the value of a source OPERAND (17 bits) of INSN, swizzled, made absolute (ABS) and negated"
  (declare (type shade sh) (type (unsigned-byte 128) insn) (type (unsigned-byte 17) operand) (type u1 abs))
  (let* ((type (ldb (byte 2 0) operand))
         (raw (case type
                (1 (shade-temp sh (ldb (byte 6 2) operand)))
                (2 (shade-in sh (ldb (byte 4 72) insn)))
                (3 (let ((c (vp-const-index sh insn))) (if (= c 512) 0 (shade-const sh c))))
                (otherwise 0))))
    (vp-operand-value raw (vp-swizzle-sel operand) abs (ldb (byte 1 16) operand))))

;; source k of the instruction (inside a DEFVP body: the fields are bound)
(defmacro vp-src (k)
  (ecase k
    (0 '(vp-operand cpu insn src0 abs0))
    (1 '(vp-operand cpu insn src1 abs1))
    (2 '(vp-operand cpu insn src2 abs2))))

;; its x component in every lane (the scalar slot's input)
(defmacro vp-srcx (k) `(vec4-swizzle (vp-src ,k) 0))

;;; ---- writeback -----------------------------------------------------------------------------------

(defun vp-cond-sel (insn)
  (declare (type (unsigned-byte 128) insn))
  (logior (ldb (byte 2 104) insn) (ash (ldb (byte 2 102) insn) 2)
          (ash (ldb (byte 2 100) insn) 4) (ash (ldb (byte 2 98) insn) 6)))

(defun vp-cond-lanes (sh insn)
  "the lanes the condition (cond, its swizzle, register ccs) holds in"
  (declare (type shade sh) (type (unsigned-byte 128) insn))
  (let ((cond (ldb (byte 3 106) insn)))
    (shade-cond-mask (shade-cc sh (ldb (byte 1 121) insn)) (vp-cond-sel insn)
                     (ldb (byte 1 0) cond) (ldb (byte 1 1) cond) (ldb (byte 1 2) cond))))

(defun vp-merge (sh insn old v mask)
  "the register OLD with the result V written in the lanes of MASK where a conditional write's condition holds"
  (declare (type shade sh) (type (unsigned-byte 128) insn) (type vec4 old v) (type (unsigned-byte 4) mask))
  (shade-write-merge old v mask (shade-cc sh (ldb (byte 1 121) insn)) (vp-cond-sel insn) (ldb (byte 3 106) insn)
                     (ldb (byte 1 109) insn)))

(defun vp-sat (insn v)
  (declare (type (unsigned-byte 128) insn) (type vec4 v))
  (if (= (ldb (byte 1 122) insn) 1) (fmap (x) (fsat x) v) v))

(defun vp-write-vec (sh insn v)
  "the vector result V: to temporary dtmp and/or output dst (vres), else to
   the condition register; write mask x y z w = D3 bits 16..13"
  (declare (type shade sh) (type (unsigned-byte 128) insn) (type vec4 v))
  (let* ((v (vp-sat insn v))
         (mask (logior (ldb (byte 1 16) insn) (ash (ldb (byte 1 15) insn) 1)
                       (ash (ldb (byte 1 14) insn) 2) (ash (ldb (byte 1 13) insn) 3)))
         (dtmp (ldb (byte 6 111) insn)) (dst (ldb (byte 5 2) insn)) (vres (ldb (byte 1 126) insn)))
    (unless (= dtmp 63)
      (shade-set-temp sh dtmp (vp-merge sh insn (shade-temp sh dtmp) v mask)))
    (when (and (= vres 1) (< dst 16))
      (shade-set-out sh dst (vp-merge sh insn (shade-out sh dst) v mask)))
    (when (and (= dtmp 63) (= vres 0))
      (let ((c (ldb (byte 1 121) insn)))
        (shade-set-cc sh c (vp-merge sh insn (shade-cc sh c) v mask))))
    nil))

(defun vp-write-sca (sh insn v)
  "the scalar result V: to temporary stmp, else to output dst (unless the
   vector slot has it), else to the condition register; mask = D3 bits 20..17"
  (declare (type shade sh) (type (unsigned-byte 128) insn) (type vec4 v))
  (let* ((v (vp-sat insn v))
         (mask (logior (ldb (byte 1 20) insn) (ash (ldb (byte 1 19) insn) 1)
                       (ash (ldb (byte 1 18) insn) 2) (ash (ldb (byte 1 17) insn) 3)))
         (stmp (ldb (byte 6 7) insn)) (dst (ldb (byte 5 2) insn)) (vres (ldb (byte 1 126) insn)))
    (cond ((/= stmp 63) (shade-set-temp sh stmp (vp-merge sh insn (shade-temp sh stmp) v mask)))
          ((= vres 0) (when (< dst 16) (shade-set-out sh dst (vp-merge sh insn (shade-out sh dst) v mask))))
          (t (let ((c (ldb (byte 1 121) insn)))
               (shade-set-cc sh c (vp-merge sh insn (shade-cc sh c) v mask)))))
    nil))

(defmacro vp-vec-write (v) `(vp-write-vec cpu insn ,v))
(defmacro vp-sca-write (v) `(vp-write-sca cpu insn ,v))

;;; ---- control -------------------------------------------------------------------------------------

(defun vp-target (insn)
  "the slot a BRI/CAL/BRB/CLB names"
  (declare (type (unsigned-byte 128) insn))
  (let ((src2 (ldb (byte 17 21) insn)))
    (logior (ash (ldb (byte 1 119) insn) 9) (ash (ldb (byte 6 11) src2) 3) (ldb (byte 3 8) src2))))

(defun vp-dynamic-p (sh insn)
  "a branch's condition: always (lt eq gt), never (none), else any lane"
  (declare (type shade sh) (type (unsigned-byte 128) insn))
  (let ((cond (ldb (byte 3 106) insn)))
    (cond ((= cond 7) t) ((= cond 0) nil) (t (/= (vp-cond-lanes sh insn) 0)))))

(defun vp-static-p (sh insn)
  "BRB/CLB: transform branch bit (src2 bits 2..6) equals src2 bit 7"
  (declare (type shade sh) (type (unsigned-byte 128) insn))
  (let ((src2 (ldb (byte 17 21) insn)))
    (= (ldb (byte 1 (ldb (byte 5 2) src2)) (sh-branch-bits sh)) (ldb (byte 1 7) src2))))

(defun vp-jump (sh target) (declare (type shade sh) (type u32 target)) (setf (sh-next sh) target) nil)

(defun vp-call (sh target)
  (declare (type shade sh) (type u32 target))
  (if (< (sh-sp sh) (shade-stack))
      (progn (setf (aref (sh-stack sh) (sh-sp sh)) (sh-next sh) (sh-sp sh) (+ (sh-sp sh) 1) (sh-next sh) target))
      (setf (sh-done sh) 1))
  nil)

(defun vp-return (sh)
  (declare (type shade sh))
  (if (= (sh-sp sh) 0)
      (setf (sh-done sh) 1)
      (setf (sh-sp sh) (- (sh-sp sh) 1) (sh-next sh) (aref (sh-stack sh) (sh-sp sh))))
  nil)

;;; ---- vector operations ---------------------------------------------------------------------------

(defvp vec vnop #x00 "No operation")
(defvp vec vmov #x01 "Move" (vp-vec-write (fmap (a) a (vp-src 0))))
(defvp vec vmul #x02 "Multiply" (vp-vec-write (fmap (a b) (fmul :f32 :rne a b) (vp-src 0) (vp-src 1))))
(defvp vec vadd #x03 "Add (sources 0 and 2)" (vp-vec-write (fmap (a c) (fadd :f32 :rne a c) (vp-src 0) (vp-src 2))))
(defvp vec vmad #x04 "Multiply and add, rounded twice"
  (vp-vec-write (fmap (a b c) (fadd :f32 :rne (fmul :f32 :rne a b) c) (vp-src 0) (vp-src 1) (vp-src 2))))
(defvp vec vdp3 #x05 "Three-component dot product, in every component"
  (vp-vec-write (vec4-splat (vec4-dot 3 (vp-src 0) (vp-src 1)))))
(defvp vec vdph #x06 "Homogeneous dot product: a.xyz . b.xyz + b.w"
  (let ((b (vp-src 1)))
    (vp-vec-write (vec4-splat (fadd :f32 :rne (vec4-dot 3 (vp-src 0) b) (vec4-ref b 3))))))
(defvp vec vdp4 #x07 "Four-component dot product"
  (vp-vec-write (vec4-splat (vec4-dot 4 (vp-src 0) (vp-src 1)))))
(defvp vec vdst #x08 "Distance vector: (1, a.y * b.y, a.z, b.w)"
  (let ((a (vp-src 0)) (b (vp-src 1)))
    (vp-vec-write (vec4-bits (fconst :f32 1.0) (fmul :f32 :rne (vec4-ref a 1) (vec4-ref b 1)) (vec4-ref a 2) (vec4-ref b 3)))))
(defvp vec vmin #x09 "Minimum: b if b < a, else a" (vp-vec-write (fmap (a b) (if (= (flt :f32 b a) 1) b a) (vp-src 0) (vp-src 1))))
(defvp vec vmax #x0A "Maximum: b if a < b, else a" (vp-vec-write (fmap (a b) (if (= (flt :f32 a b) 1) b a) (vp-src 0) (vp-src 1))))
(defvp vec vslt #x0B "1.0 if less, else 0.0"
  (vp-vec-write (fmap (a b) (if (= (flt :f32 a b) 1) (fconst :f32 1.0) 0) (vp-src 0) (vp-src 1))))
(defvp vec vsge #x0C "1.0 if greater or equal"
  (vp-vec-write (fmap (a b) (if (= (fle :f32 b a) 1) (fconst :f32 1.0) 0) (vp-src 0) (vp-src 1))))
(defvp vec varl #x0D "Address register (D0 dtmp bit 0) := floor(source 0) as integers"
  (let ((a (vp-src 0)) (r (ldb (byte 1 0) dtmp)) (mask (logior vmx (ash vmy 1) (ash vmz 2) (ash vmw 3))))
    (shade-set-addr cpu r (vp-merge cpu insn (shade-addr cpu r)
                                    (fmap (x) (wrap 32 (fcvt-to-int :f32 :rdn x -4611686018427387904 4611686018427387904)) a)
                                    mask))))
(defvp vec vfrc #x0E "Fraction: x - floor(x)"
  (vp-vec-write (fmap (a) (fsub :f32 :rne a (fround-int :f32 :rdn a)) (vp-src 0))))
(defvp vec vflr #x0F "Floor" (vp-vec-write (fmap (a) (fround-int :f32 :rdn a) (vp-src 0))))
(defvp vec vseq #x10 "1.0 if equal"
  (vp-vec-write (fmap (a b) (if (= (feq :f32 a b) 1) (fconst :f32 1.0) 0) (vp-src 0) (vp-src 1))))
(defvp vec vsfl #x11 "0.0 (set on false)" (vp-vec-write (vec4-splat 0)))
(defvp vec vsgt #x12 "1.0 if greater"
  (vp-vec-write (fmap (a b) (if (= (flt :f32 b a) 1) (fconst :f32 1.0) 0) (vp-src 0) (vp-src 1))))
(defvp vec vsle #x13 "1.0 if less or equal"
  (vp-vec-write (fmap (a b) (if (= (fle :f32 a b) 1) (fconst :f32 1.0) 0) (vp-src 0) (vp-src 1))))
(defvp vec vsne #x14 "1.0 if not equal"
  (vp-vec-write (fmap (a b) (if (= (feq :f32 a b) 1) 0 (fconst :f32 1.0)) (vp-src 0) (vp-src 1))))
(defvp vec vstr #x15 "1.0 (set on true)" (vp-vec-write (vec4-splat (fconst :f32 1.0))))
(defvp vec vssg #x16 "Sign: 1.0, -1.0, or the zero itself"
  (vp-vec-write (fmap (a) (if (= (flt :f32 0 a) 1) (fconst :f32 1.0) (if (= (flt :f32 a 0) 1) (fconst :f32 -1.0) a))
                      (vp-src 0))))
(defvp vec vtxl #x19 "Vertex texture fetch at an explicit level (source 0; level in w, unverified)"
  (let ((c (vp-src 0)))
    (vp-vec-write (shade-sample cpu (+ 16 (ldb (byte 2 2) src1)) (gfx-code shade-dim dim-2d) c
                                (gfx-code shade-lod explicit) (vec4-ref c 3) 0 0 0))))

;;; ---- scalar operations (source 2's x, the result in every component) ----------------------------

(defvp sca snop #x00 "No operation")
(defvp sca smov #x01 "Move" (vp-sca-write (fmap (c) c (vp-srcx 2))))
(defvp sca srcp #x02 "Reciprocal" (vp-sca-write (fmap (c) (fdiv :f32 :rne (fconst :f32 1.0) c) (vp-srcx 2))))
(defvp sca srcc #x03 "Reciprocal, magnitude clamped to [5.42101e-20, 1.884467e19]"
  (vp-sca-write (fmap (c) (let* ((r (fdiv :f32 :rne (fconst :f32 1.0) c)) (m (fabs :f32 r)))
                            (cond ((= (flt :f32 (fconst :f32 1.884467e19) m) 1)
                                   (if (= (flt :f32 r 0) 1) (fconst :f32 -1.884467e19) (fconst :f32 1.884467e19)))
                                  ((= (flt :f32 m (fconst :f32 5.42101e-20)) 1)
                                   (if (= (flt :f32 r 0) 1) (fconst :f32 -5.42101e-20) (fconst :f32 5.42101e-20)))
                                  (t r)))
                      (vp-srcx 2))))
(defvp sca srsq #x04 "Reciprocal square root of |x|"
  (vp-sca-write (fmap (c) (fdiv :f32 :rne (fconst :f32 1.0) (fsqrt :f32 :rne (fabs :f32 c))) (vp-srcx 2))))
(defvp sca sexp #x05 "Partial exponential: (2^floor(x), x - floor(x), 2^x, 1), NV_vertex_program's EXP (unverified)"
  (let* ((x (vec4-ref (vp-src 2) 0)) (f (fround-int :f32 :rdn x)))
    (vp-sca-write (vec4-bits (fexp2 :f32 f) (fsub :f32 :rne x f) (fexp2 :f32 x) (fconst :f32 1.0)))))
(defvp sca slog #x06 "Partial logarithm: (floor(log2 |x|), |x| / 2^that, log2 |x|, 1) (unverified)"
  (let* ((x (fabs :f32 (vec4-ref (vp-src 2) 0))) (l (flog2 :f32 x)) (e (fround-int :f32 :rdn l)))
    (vp-sca-write (vec4-bits e (fdiv :f32 :rne x (fexp2 :f32 e)) l (fconst :f32 1.0)))))
(defvp sca slit #x07 "Lighting: (1, max(x,0), x > 0 ? max(y,0)^w : 0, 1), w clamped to +-127.9961"
  (let* ((s (vp-src 2)) (x (vec4-ref s 0)) (y (fmax2 (vec4-ref s 1) 0))
         (w (fclamp (vec4-ref s 3) (fconst :f32 -127.9961) (fconst :f32 127.9961))))
    (vp-sca-write (vec4-bits (fconst :f32 1.0) (fmax2 x 0) (if (= (flt :f32 0 x) 1) (fpow :f32 y w) 0)
                        (fconst :f32 1.0)))))
(defvp sca sbra #x08 "Branch to the address register's x when the condition holds"
  (when (vp-dynamic-p cpu insn)
    (vp-jump cpu (lane-be 32 (shade-addr cpu ars) 0))))
(defvp sca sbri #x09 "Branch when the condition holds"
  (when (vp-dynamic-p cpu insn) (vp-jump cpu (vp-target insn))))
(defvp sca scal #x0A "Call when the condition holds"
  (when (vp-dynamic-p cpu insn) (vp-call cpu (vp-target insn))))
(defvp sca scli #x0B "Call by condition (as CAL)"
  (when (vp-dynamic-p cpu insn) (vp-call cpu (vp-target insn))))
(defvp sca sret #x0C "Return when the condition holds (from the program: end)"
  (when (vp-dynamic-p cpu insn) (vp-return cpu)))
(defvp sca slg2 #x0D "Logarithm base 2" (vp-sca-write (fmap (c) (flog2 :f32 c) (vp-srcx 2))))
(defvp sca sex2 #x0E "Exponential base 2" (vp-sca-write (fmap (c) (fexp2 :f32 c) (vp-srcx 2))))
(defvp sca ssin #x0F "Sine" (vp-sca-write (fmap (c) (fsin :f32 c) (vp-srcx 2))))
(defvp sca scos #x10 "Cosine" (vp-sca-write (fmap (c) (fcos :f32 c) (vp-srcx 2))))
(defvp sca sbrb #x11 "Branch on a transform branch bit"
  (when (vp-static-p cpu insn) (vp-jump cpu (vp-target insn))))
(defvp sca sclb #x12 "Call on a transform branch bit"
  (when (vp-static-p cpu insn) (vp-call cpu (vp-target insn))))
(defvp sca spsh #x13 "Push address register component A[ars].aswz onto the stack when the condition holds"
  (when (vp-dynamic-p cpu insn)
    (when (< (sh-sp cpu) (shade-stack))
      (setf (aref (sh-stack cpu) (sh-sp cpu)) (lane-be 32 (shade-addr cpu ars) aswz)
            (sh-sp cpu) (+ (sh-sp cpu) 1)))))
(defvp sca spop #x14 "Pop the stack into address register component A[ars].aswz when the condition holds"
  (when (and (vp-dynamic-p cpu insn) (> (sh-sp cpu) 0))
    (setf (sh-sp cpu) (- (sh-sp cpu) 1))
    (let ((v (aref (sh-stack cpu) (sh-sp cpu))))
      (shade-set-addr cpu ars (vec4-merge (shade-addr cpu ars) (vsplat 32 v) (ash 1 aswz))))))

(define-decoder vp-decode-vec rsx-vpv)
(define-decoder vp-decode-sca rsx-vps)
(define-executor vp-execute-vec rsx-vpv)
(define-executor vp-execute-sca rsx-vps)

;;; ---- the interpreter -----------------------------------------------------------------------------

(defun vp-word (program slot)
  "the 128-bit instruction in SLOT of PROGRAM (544 x 4 words, D0 first)"
  (declare (type (simple-array (unsigned-byte 32) (2176)) program) (type u32 slot))
  (let ((b (* 4 (min slot 543))))
    (logior (ash (aref program b) 96) (ash (aref program (+ b 1)) 64)
            (ash (aref program (+ b 2)) 32) (aref program (+ b 3)))))

(defun vp-step (sh insn)
  "one instruction: the vector operation, then the scalar one; a condition
   test that can never hold (cct with cond 0) makes both no-ops"
  (declare (type shade sh) (type (unsigned-byte 128) insn))
  (unless (and (= (ldb (byte 1 109) insn) 1) (= (ldb (byte 3 106) insn) 0))
    (vp-execute-vec sh insn)
    (vp-execute-sca sh insn))
  nil)

(defun vp-run (sh program start limit)
  "run the vertex program of PROGRAM from slot START on SH (inputs, constants
   and branch bits set; SHADE-RESET first) until the end bit, a return from
   the program, or LIMIT instructions -> the instructions run"
  (declare (type shade sh) (type (simple-array (unsigned-byte 32) (2176)) program) (type u32 start limit))
  (setf (sh-ip sh) start)
  (loop
    (when (or (= (sh-done sh) 1) (>= (sh-steps sh) limit) (>= (sh-ip sh) 544))
      (return))
    (let ((insn (vp-word program (sh-ip sh))))
      (setf (sh-next sh) (+ (sh-ip sh) 1))
      (vp-step sh insn)
      (setf (sh-steps sh) (+ (sh-steps sh) 1))
      (when (= (ldb (byte 1 0) insn) 1)
        (setf (sh-done sh) 1))
      (setf (sh-ip sh) (sh-next sh))))
  (sh-steps sh))

;;; ---- assembling and listing (compile time: tests, harnesses, docs) -------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)

  (defun vp-mask-bits (s)
    "\"xyzw\" letters -> a mask, bit 0 = x"
    (let ((m 0)) (loop for c across s do (setq m (logior m (ash 1 (position c "xyzw"))))) m))

  (defun vp-swizzle-of (s)
    "\"xyzw\" (or one letter, repeated) -> the four component numbers"
    (let ((s (if (= (length s) 1) (make-string 4 :initial-element (char s 0)) s)))
      (loop for c across s collect (position c "xyzw"))))

  (defun vp-src-bits (type index &key (swz "xyzw") neg)
    "a source operand: TYPE :temp :input :const, INDEX (temporary; inputs and
     constants are named by isrc/csrc), swizzle, negate"
    (destructuring-bind (x y z w) (vp-swizzle-of swz)
      (logior (ecase type (:none 0) (:temp 1) (:input 2) (:const 3))
              (ash index 2) (ash w 8) (ash z 10) (ash y 12) (ash x 14) (if neg (ash 1 16) 0))))

  (defparameter *vp-unread-source* (vp-src-bits :input 0)
    "what a source holds that its operation does not read: an input, in each of the 30 of the programs in
     tests/isa/rsx/gameprogs.lisp. No program seen has type 0 there, so whether a console takes it is not known")

  (defun vp-assemble (&key (vec 'vnop) (sca 'snop) (dtmp 63) (stmp 63) (dst 31) vres (vmask "xyzw")
                        (smask "") (src0 (vp-src-bits :temp 0)) (src1 (vp-src-bits :temp 0))
                        (src2 (vp-src-bits :temp 0)) (isrc 0) (csrc 0) sat abs0 abs1 abs2 cct (cond 7) (ccs 0)
                        (csw "xyzw") (ars 0) (aswz 0) icst end target)
    "one VP instruction (128 bits) from named parts; TARGET (a slot) fills
     the branch target bits of src2 and abs2"
    (let* ((vm (vp-mask-bits vmask)) (sm (vp-mask-bits smask))
           (src2 (if target (logior (logand src2 (lognot #x1FF00)) (ash (ldb (byte 6 3) target) 11)
                                    (ash (ldb (byte 3 0) target) 8))
                     src2))
           (abs2 (if target (logbitp 9 target) abs2)))
      (destructuring-bind (cx cy cz cw) (vp-swizzle-of csw)
        (let ((fields (list :vres (if vres 1 0) :sat (if sat 1 0) :ccs ccs :ars ars
                            :abs0 (if abs0 1 0) :abs1 (if abs1 1 0) :abs2 (if abs2 1 0) :dtmp dtmp
                            :cct (if cct 1 0) :ccnd cond :cswx cx :cswy cy :cswz cz :csww cw :aswz aswz
                            :csrc csrc :isrc isrc :src0 src0 :src1 src1 :src2 src2
                            :smx (ldb (byte 1 0) sm) :smy (ldb (byte 1 1) sm) :smz (ldb (byte 1 2) sm)
                            :smw (ldb (byte 1 3) sm)
                            :vmx (ldb (byte 1 0) vm) :vmy (ldb (byte 1 1) vm) :vmz (ldb (byte 1 2) vm)
                            :vmw (ldb (byte 1 3) vm)
                            :stmp stmp :dst dst :icst (if icst 1 0) :end (if end 1 0))))
          (logior (apply #'isa-encode 'rsx-vpv vec fields) (apply #'isa-encode 'rsx-vps sca fields))))))

  (defun vp-insn-named (isa insn)
    (let ((i (find-if (lambda (i) (= (logand insn (insn-mask i)) (insn-match i))) (isa-insn-list isa))))
      (and i (insn-name i))))

  (defun vp-operand-text (insn operand abs)
    (let* ((type (ldb (byte 2 0) operand))
           (sel (vp-swizzle-sel operand))
           (swz (coerce (loop for k below 4 collect (char "xyzw" (ldb (byte 2 (* 2 k)) sel))) 'string))
           (base (case type
                   (1 (format nil "R~D" (ldb (byte 6 2) operand)))
                   (2 (format nil "v[~D]" (ldb (byte 4 72) insn)))
                   (3 (if (= (ldb (byte 1 1) insn) 1)
                          (format nil "c[A~D.~C+~D]" (ldb (byte 1 120) insn) (char "xyzw" (ldb (byte 2 96) insn))
                                  (ldb (byte 10 76) insn))
                          (format nil "c[~D]" (ldb (byte 10 76) insn))))
                   (t "?")))
           (s (if (string= swz "xyzw") base (format nil "~A.~A" base swz)))
           (s (if (= abs 1) (format nil "|~A|" s) s)))
      (if (logbitp 16 operand) (format nil "-~A" s) s)))

  (defun vp-mask-text (m)
    (coerce (loop for k below 4 when (logbitp k m) collect (char "xyzw" k)) 'string))

  (defun vp-disassemble (insn)
    "one VP instruction as text: the vector part, the scalar part"
    (let* ((vec (vp-insn-named 'rsx-vpv insn)) (sca (vp-insn-named 'rsx-vps insn))
           (vm (logior (ldb (byte 1 16) insn) (ash (ldb (byte 1 15) insn) 1) (ash (ldb (byte 1 14) insn) 2)
                       (ash (ldb (byte 1 13) insn) 3)))
           (sm (logior (ldb (byte 1 20) insn) (ash (ldb (byte 1 19) insn) 1) (ash (ldb (byte 1 18) insn) 2)
                       (ash (ldb (byte 1 17) insn) 3)))
           (dtmp (ldb (byte 6 111) insn)) (stmp (ldb (byte 6 7) insn)) (dst (ldb (byte 5 2) insn))
           (vres (ldb (byte 1 126) insn))
           (srcs (list (vp-operand-text insn (ldb (byte 17 55) insn) (ldb (byte 1 117) insn))
                       (vp-operand-text insn (ldb (byte 17 38) insn) (ldb (byte 1 118) insn))
                       (vp-operand-text insn (ldb (byte 17 21) insn) (ldb (byte 1 119) insn))))
           (cct (ldb (byte 1 109) insn)) (cnd (ldb (byte 3 106) insn))
           (cond-text (if (= cct 1) (format nil "(~A CC~D.~A)" (aref #("FL" "LT" "EQ" "LE" "GT" "NE" "GE" "TR") cnd)
                                            (ldb (byte 1 121) insn)
                                            (vp-mask-text #xF)) ""))
           (parts nil))
      (unless (eq vec 'vnop)
        (push (format nil "~A~@[_sat~] ~{~A~^ ~}~A, ~A" (subseq (symbol-name vec) 1)
                      (and (= (ldb (byte 1 122) insn) 1) t)
                      (remove nil (list (and (/= dtmp 63) (format nil "R~D.~A" dtmp (vp-mask-text vm)))
                                        (and (= vres 1) (< dst 16) (format nil "o[~D].~A" dst (vp-mask-text vm)))))
                      cond-text (format nil "~{~A~^, ~}" srcs))
              parts))
      (unless (eq sca 'snop)
        (push (if (member sca '(sbra sbri scal scli sret sbrb sclb))
                  (format nil "~A ~D~A" (subseq (symbol-name sca) 1) (vp-target insn) cond-text)
                  (format nil "~A ~A~A, ~A" (subseq (symbol-name sca) 1)
                          (cond ((/= stmp 63) (format nil "R~D.~A" stmp (vp-mask-text sm)))
                                ((and (= vres 0) (< dst 16)) (format nil "o[~D].~A" dst (vp-mask-text sm)))
                                (t (format nil "CC~D.~A" (ldb (byte 1 121) insn) (vp-mask-text sm))))
                          cond-text (third srcs)))
              parts))
      (format nil "~:[~;END ~]~{~A~^ ; ~}~:[~;NOP~]" (= (ldb (byte 1 0) insn) 1) (reverse parts) (null parts))))

  (defun vp-encode-words (insn)
    "split a 128-bit VP instruction INSN into four 32-bit big-endian words (D0 D1 D2 D3)"
    (list (ldb (byte 32 96) insn) (ldb (byte 32 64) insn)
          (ldb (byte 32 32) insn) (ldb (byte 32 0) insn)))

  (defun vp-decode-words (w0 w1 w2 w3)
    "pack four 32-bit big-endian words (D0 D1 D2 D3) into one 128-bit VP instruction"
    (logior (ash (ldb (byte 32 0) w0) 96) (ash (ldb (byte 32 0) w1) 64)
            (ash (ldb (byte 32 0) w2) 32) (ldb (byte 32 0) w3))))
