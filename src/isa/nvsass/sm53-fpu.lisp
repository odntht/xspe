;;;; fpu.lisp - SM53 floating point: FADD, FMUL, FFMA, FMNMX, FSETP, FSET, FSWZADD, F2F, F2I, I2F and half pairs on the core's IEEE primitives.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Each operation is a primitive of docs/float.md (fadd, fmul, ffma, fcvt,
;;;; fcvt-to-int, int-to-f, fround-int, the comparisons), with Maxwell's
;;;; rules written around it, as docs/float.md asks. The fields are the
;;;; Sail's (ScarletNX's sm53_float.sail) and, where the Sail leaves them to
;;;; the translator's C (emit_float.c) or ignores them, Mesa's GM107 emitter
;;;; (nv50_ir_emit_gm107.cpp, MIT: the rounding mode at 39-40, FFMA's at
;;;; 51-52, FSETP's FTZ at 47, FSET's at 55); tools/sailscaf/sm53.names
;;;; names them. The rules:
;;;;
;;;; * Rounding (RND): 0 RN to nearest even, 1 RM toward -infinity, 2 RP
;;;;   toward +infinity, 3 RZ toward zero (Mesa's emitRND). The 32-bit
;;;;   immediate forms (FADD32I, FMUL32I, FFMA32I) round to nearest.
;;;; * FTZ: a subnormal operand is read as a zero of its sign, and a
;;;;   subnormal result is written as one (PTX's .ftz, "flushes subnormal
;;;;   inputs and results to sign-preserving zero"). Without it subnormals
;;;;   are kept. FMUL's and FFMA's FMZ field is 1 FTZ, 2 FMZ (Mesa's emitFMZ:
;;;;   dnz << 1 | ftz).
;;;; * FMZ: a zero factor (after FTZ) makes FMUL's product +0 and FFMA's
;;;;   result the addend, even with an infinity or a NaN (the Sail).
;;;; * NaN: a NaN result is the canonical NaN #x7FFFFFFF (#x7FFF a half,
;;;;   #x7FFFFFFFFFFFFFFF a double), whatever the operands' payloads.
;;;;   HYPOTHESIS: PTX's canonical NaN; no capture of the GM20B confirms it.
;;;; * .SAT: the result clamped to [+0, 1.0]; a NaN or a negative value
;;;;   (-0 too) gives +0 (PTX's .sat). HYPOTHESIS for -0.
;;;; * FMNMX: a NaN operand gives the other operand; two give the canonical
;;;;   NaN; -0 < +0 (the Sail; PTX's min and max).
;;;; * The comparisons (FSETP, FSET, 48-51): 1 lt, 2 eq, 3 le, 4 gt, 5 ne,
;;;;   6 ge (ordered: false on a NaN), 7 num, 8 nan, 9-14 the same as 1-6
;;;;   or unordered, 0 false, 15 true (gpu.sail's FCompare).
;;;;
;;;; * MUFU: each function is core's FAPPROX of its exact value, with the
;;;;   bound PTX states for the instruction NVIDIA's compiler makes of it
;;;;   ([PTXISA] 9.7.3: rcp, rsqrt, sqrt, sin, cos, lg2, ex2 .approx.f32),
;;;;   and exact at the special values of PTX's tables. RRO is the identity on
;;;;   its operand (the Sail): MUFU's SIN, COS and EX2 take its value.
;;;; * DADD..DSETP: the Sail's operations on the primitives of :f64, with the
;;;;   rounding field the Sail does not read, and no FTZ.
;;;; * FSWZADD, HADD2, HMUL2, HFMA2, HSET2, HSETP2: ported from [SCARLETNX]
;;;;   sm53_float.sail and emit_float.c (marked HYPOTHESIS where unverified
;;;;   against GM20B hardware capture).

(in-package :isa.nvsass)

;;; ---- Maxwell's rules around the primitives (README.md lists them) ----------------

;; Maxwell's rounding field as the primitives' code: RN :rne 0, RM :rdn 4, RP :rup 3, RZ :rtz 2
(defmacro rm-of (rnd) `(case ,rnd (0 0) (1 4) (2 3) (t 2)))

;; an operand's absolute value, then its negation (emit_float.c shader_float_mod)
(defmacro fmod32 (x absolute negate)
  (let ((v (gensym "V")))
    `(let ((,v (if (= ,absolute 1) (fabs :f32 ,x) ,x)))
       (if (= ,negate 1) (fneg :f32 ,v) ,v))))

;; FTZ on an operand and on a result
(defmacro daz32 (x ftz) `(if (= ,ftz 1) (fdaz :f32 ,x) ,x))
(defmacro ftz32 (x ftz) `(if (= ,ftz 1) (fftz :f32 ,x) ,x))

;; the canonical NaN for a NaN result
(defmacro canon (fmt x)
  (let ((v (gensym "V")))
    `(let ((,v ,x))
       (if (fnan-p ,fmt ,v) ,(ecase fmt (:f16 #x7FFF) (:f32 #x7FFFFFFF) (:f64 #x7FFFFFFFFFFFFFFF)) ,v))))

;; .SAT: [+0, 1.0], a NaN or a negative value +0: core's FSAT for a single
;; (src/core/shade.lisp, the same rule), the same rule written out for a half
;; or a double. Named GPU-SAT, not FSAT or SATURATE: an ISA does not shadow core's names
(defmacro gpu-sat (fmt x sat)
  (if (eq fmt :f32)
      (let ((v (gensym "V")))
        `(let ((,v ,x)) (if (= ,sat 1) (fsat ,v) ,v)))
      (let ((v (gensym "V")) (one (ecase fmt (:f16 #x3C00) (:f64 #x3FF0000000000000))))
        `(let ((,v ,x))
           (cond ((/= ,sat 1) ,v)
                 ((or (fnan-p ,fmt ,v) (= (fsign ,fmt ,v) 1)) 0)
                 ((= (flt ,fmt ,one ,v) 1) ,one)
                 (t ,v))))))

;; the float operands of the C and I forms: the constant buffer's word, and
;; the 19-bit immediate as bits 30-12 of the float with its sign at 56
;; (emit_float.c shader_float_imm20)
(defmacro fb-imm () `(logior (ash imm 12) (ash imm-sign 31)))

;; a comparison of gpu.sail's FCompare codes, 1 or 0, of two singles
(defmacro fcompare (cmp a b) `(fcompare-f :f32 ,cmp ,a ,b))

;; the same of two values of FMT (DSET, DSETP: gpu.sail's DCompare)
(defmacro fcompare-f (fmt cmp a b)
  (let ((x (gensym "A")) (y (gensym "B")) (u (gensym "U")) (c (gensym "C")))
    `(let* ((,x ,a) (,y ,b) (,u (funord ,fmt ,x ,y)) (,c ,cmp))
       (if (or (= ,c 0) (= ,c 15) (= ,c 7) (= ,c 8) (= ,c 5) (= ,c 13))
           (case ,c (0 0) (15 1) (7 (- 1 ,u)) (5 (- 1 (logior ,u (feq ,fmt ,x ,y))))
                    (13 (- 1 (feq ,fmt ,x ,y))) (t ,u))
           (logior (if (>= ,c 9) ,u 0)
                   (case (if (>= ,c 9) (- ,c 8) ,c)
                     (1 (flt ,fmt ,x ,y)) (2 (feq ,fmt ,x ,y)) (3 (fle ,fmt ,x ,y))
                     (4 (flt ,fmt ,y ,x)) (t (fle ,fmt ,y ,x))))))))

;;; ---- FADD, FMUL ([sm53_float.sail] execute_FADD) ---------------------------------

(defmacro fadd-body (b-form rnd-form sat-form)
  `(let* ((a (daz32 (fmod32 (reg gpr ra) abs-a neg-a) ftz))
          (b (daz32 (fmod32 ,b-form abs-b neg-b) ftz)))
     (set-reg gpr rd (gpu-sat :f32 (canon :f32 (ftz32 (fadd :f32 (rm-of ,rnd-form) a b) ftz)) ,sat-form))))

(defsm53 fadd-r (:doc "FADD_R") (fadd-body (reg gpr rb) rnd sat))
(defsm53 fadd-c (:doc "FADD_C") (fadd-body (b-cbuf) rnd sat))
(defsm53 fadd-i (:doc "FADD_I") (fadd-body (fb-imm) rnd sat))
(defsm53 fadd32i (:doc "FADD32I") (fadd-body imm32 0 0))

;; FMUL: a * b (b negated with neg-b), FTZ and FMZ in the fmz field, then
;; the scale (41-43: 1, 0.5, 0.25, 0.125, 8, 4, 2) as a second product
;; rounded to nearest (the Sail's FMulNC), then .SAT
;; HYPOTHESIS: the hardware may scale the exponent with no second rounding;
;; the two differ only where the scaled product is subnormal.
(defmacro fmul-body (b-form neg-form rnd-form fmz-form scale-form sat-form)
  `(let* ((ftz (bit-at ,fmz-form 0))
          (a (daz32 (reg gpr ra) ftz))
          (b (daz32 (if (= ,neg-form 1) (fneg :f32 ,b-form) ,b-form) ftz))
          (p (ftz32 (fmul :f32 (rm-of ,rnd-form) a b) ftz))
          (z (if (and (= ,fmz-form 2) (or (= (feq :f32 a 0) 1) (= (feq :f32 b 0) 1))) 0 p))
          (s (case ,scale-form
               (0 z)
               (t (fmul :f32 :rne z (case ,scale-form (1 #x3F000000) (2 #x3E800000) (3 #x3E000000)
                                      (4 #x41000000) (5 #x40800000) (t #x40000000)))))))
     (set-reg gpr rd (gpu-sat :f32 (canon :f32 s) ,sat-form))))

(defsm53 fmul-r (:doc "FMUL_R") (fmul-body (reg gpr rb) neg-b rnd fmz scale sat))
(defsm53 fmul-c (:doc "FMUL_C") (fmul-body (b-cbuf) neg-b rnd fmz scale sat))
(defsm53 fmul-i (:doc "FMUL_I") (fmul-body (fb-imm) neg-b rnd fmz scale sat))
(defsm53 fmul32i (:doc "FMUL32I") (fmul-body imm32 0 0 fmz 0 sat))

;;; ---- FFMA ([sm53_float.sail] execute_FFMA) ---------------------------------------
;; a * b + c with one rounding; b and c negated (FFMA32I: a and c); FTZ and
;; FMZ in fmz (FMZ: a zero factor gives c); .SAT
(defmacro ffma-body (a-form b-form c-form rnd-form)
  `(let* ((ftz (bit-at fmz 0))
          (a (daz32 ,a-form ftz))
          (b (daz32 ,b-form ftz))
          (c (daz32 ,c-form ftz))
          (r (if (and (= fmz 2) (or (= (feq :f32 a 0) 1) (= (feq :f32 b 0) 1)))
                 c
                 (ftz32 (ffma :f32 (rm-of ,rnd-form) a b c) ftz))))
     (set-reg gpr rd (gpu-sat :f32 (canon :f32 r) sat))))

(defmacro negf (x neg) `(if (= ,neg 1) (fneg :f32 ,x) ,x))

(defsm53 ffma-r (:doc "FFMA_R") (ffma-body (reg gpr ra) (negf (reg gpr rb) neg-b) (negf (reg gpr rc) neg-c) rnd))
(defsm53 ffma-rc (:doc "FFMA_RC") (ffma-body (reg gpr ra) (negf (reg gpr rc) neg-b) (negf (b-cbuf) neg-c) rnd))
(defsm53 ffma-cr (:doc "FFMA_CR") (ffma-body (reg gpr ra) (negf (b-cbuf) neg-b) (negf (reg gpr rc) neg-c) rnd))
(defsm53 ffma-i (:doc "FFMA_I") (ffma-body (reg gpr ra) (negf (fb-imm) neg-b) (negf (reg gpr rc) neg-c) rnd))
(defsm53 ffma32i (:doc "FFMA32I") (ffma-body (negf (reg gpr ra) neg-a) imm32 (negf (reg gpr rd) neg-c) 0))

;;; ---- FMNMX ([sm53_float.sail] execute_FMNMX) -------------------------------------
;; the minimum where pred-s holds, else the maximum; a NaN gives the other
;; operand, two the canonical NaN; FTZ (44) on the operands
(defmacro fmnmx-body (b-form)
  `(let ((a (daz32 (fmod32 (reg gpr ra) abs-a neg-a) ftz))
         (b (daz32 (fmod32 ,b-form abs-b neg-b) ftz)))
     (set-reg gpr rd
              (cond ((and (fnan-p :f32 a) (fnan-p :f32 b)) #x7FFFFFFF)
                    ((fnan-p :f32 a) b)
                    ((fnan-p :f32 b) a)
                    ((= (pred-neg pred-s pred-s-not) 1) (fmin :f32 a b))
                    (t (fmax :f32 a b))))))

(defsm53 fmnmx-r (:doc "FMNMX_R") (fmnmx-body (reg gpr rb)))
(defsm53 fmnmx-c (:doc "FMNMX_C") (fmnmx-body (b-cbuf)))
(defsm53 fmnmx-i (:doc "FMNMX_I") (fmnmx-body (fb-imm)))

;;; ---- FSETP, FSET ([sm53_float.sail] execute_FSETP, execute_FSET) -----------------
;; the comparison of a and b combined (bop) with pred-s: FSETP writes it to
;; pred-d and that of the negated comparison to pred-dn; FSET writes 1.0
;; (bf) or all ones where it holds, else 0, and cc the logic flags
(defmacro fsetp-body (b-form)
  `(let* ((a (daz32 (fmod32 (reg gpr ra) abs-a neg-a) ftz))
          (b (daz32 (fmod32 ,b-form abs-b neg-b) ftz))
          (test (fcompare cmp a b))
          (p (pred-neg pred-s pred-s-not)))
     (set-pred pred-d (combine bop test p))
     (set-pred pred-dn (combine bop (- 1 test) p))))

(defsm53 fsetp-r (:doc "FSETP_R") (fsetp-body (reg gpr rb)))
(defsm53 fsetp-c (:doc "FSETP_C") (fsetp-body (b-cbuf)))
(defsm53 fsetp-i (:doc "FSETP_I") (fsetp-body (fb-imm)))

(defmacro fset-body (b-form)
  `(let* ((a (daz32 (fmod32 (reg gpr ra) abs-a neg-a) ftz))
          (b (daz32 (fmod32 ,b-form abs-b neg-b) ftz))
          (test (combine bop (fcompare cmp a b) (pred-neg pred-s pred-s-not)))
          (v (if (= test 1) (if (= bf 1) #x3F800000 #xFFFFFFFF) 0)))
     (when (= cc 1) (cc-logic v 0))
     (set-reg gpr rd v)))

(defsm53 fset-r (:doc "FSET_R") (fset-body (reg gpr rb)))
(defsm53 fset-c (:doc "FSET_C") (fset-body (b-cbuf)))
(defsm53 fset-i (:doc "FSET_I") (fset-body (fb-imm)))

;;; ---- the conversions' sources (emit_float.c shader_conversion_source_f32,
;;; shader_double_source): an F16 is the half at 41 of the word, an F32 the
;;; word, an F64 a register pair, a constant buffer's two words, or the
;;; immediate as its high word ------------------------------------------------------

(defmacro word-r () `(reg gpr rb))
(defmacro word-c () `(b-cbuf))
(defmacro word-i () `(fb-imm))
(defmacro fpu-next-reg (r) `(if (= ,r 255) 255 (min 255 (+ ,r 1))))

(defmacro dword-r () `(logior (reg gpr rb) (ash (reg gpr (fpu-next-reg rb)) 32)))
(defmacro dword-c () `(logior (cbuf cbuf-bank (* cbuf-offset 4)) (ash (cbuf cbuf-bank (+ (* cbuf-offset 4) 4)) 32)))
(defmacro dword-i () `(ash (fb-imm) 32))

;; a 64-bit result in Rd and Rd + 1
(defmacro set-pair (v)
  (let ((x (gensym "V")))
    `(let ((,x ,v))
       (set-reg gpr rd (wrap 32 ,x))
       (set-reg gpr (fpu-next-reg rd) (ash ,x -32)))))

;; FMT's operand modifiers and FTZ
(defmacro fmod-f (fmt x absolute negate ftz)
  `(let ((v (if (= ,absolute 1) (fabs ,fmt ,x) ,x)))
     (let ((w (if (= ,negate 1) (fneg ,fmt v) v)))
       (if (= ,ftz 1) (fdaz ,fmt w) w))))

;;; ---- F2F (emit_float.c shader_f2f) ---------------------------------------------
;; between formats (8-9 the result's, 10-11 the source's: 1 F16, 2 F32, 3
;; F64): a widening is exact, a narrowing rounds by rnd; between equal
;; formats, int-rnd (42) rounds to an integral value by rnd (even, floor,
;; ceil, trunc). abs-b, neg-b, FTZ (44); .SAT (50) on an F16 or F32 source.
;; A half result is the word's low half.
;; widen an :f16 half (chosen by HALF) to :f32, flushing :f16 subnormals to signed zero when FTZ is 1
;; before (bit-field ... 0 16) so it directly matches spv.lisp's UnpackHalf2x16 tile without fp branches
(defmacro f16-to-f32-daz (word half ftz)
  (let ((u (gensym "U")) (u1 (gensym "U1")))
    `(let* ((,u (if (= ,half 1) (ash ,word -16) ,word))
            (,u1 (if (and (= ,ftz 1) (= (bit-field ,u 10 5) 0)) (logand ,u #x8000) ,u)))
       (fcvt :f32 :f16 :rne (bit-field ,u1 0 16)))))

(defmacro f16-daz (h ftz)
  (let ((v (gensym "H")))
    `(let ((,v ,h))
       (if (and (= ,ftz 1) (= (bit-field ,v 10 5) 0)) (logand ,v #x8000) ,v))))

(defmacro f16-canon (h)
  (let ((v (gensym "H")))
    `(let ((,v ,h))
       (if (> (bit-field ,v 0 15) #x7C00) #x7FFF ,v))))

(defmacro f2f-one (sfmt dfmt src &optional src-word)
  (cond ((and (eq sfmt :f16) (eq dfmt :f16))
         `(let* ((w0 ,(if src-word `(f16-to-f32-daz ,src-word half ftz) `(fcvt :f32 :f16 :rne (f16-daz ,src ftz))))
                 (x (fmod-f :f32 w0 abs-b neg-b 0))
                 (y (if (= int-rnd 1) (fround-int :f32 (rm-of rnd) x) x))
                 (s (gpu-sat :f32 (canon :f32 y) sat))
                 (r16 (fcvt :f16 :f32 :rne s)))
            (set-reg gpr rd (f16-canon (f16-daz r16 ftz)))))
        ((eq sfmt :f16)
         ;; widen :f16 -> :f32 after :f16 FTZ; no :f16 value is an :f32 subnormal so skip redundant :f32 fdaz/fftz
         `(let* ((w0 ,(if src-word `(f16-to-f32-daz ,src-word half ftz) `(fcvt :f32 :f16 :rne (f16-daz ,src ftz))))
                 (x (fmod-f :f32 w0 abs-b neg-b 0))
                 (y ,(if (eq dfmt :f32) 'x `(fcvt ,dfmt :f32 (rm-of rnd) x)))
                 (z (canon ,dfmt y)))
            ,(if (eq dfmt :f64) `(set-pair z) `(set-reg gpr rd (gpu-sat ,dfmt z sat)))))
        ((eq dfmt :f16)
         ;; saturate :f32 before narrowing to :f16 (exact on negatives, NaN, and >= 1.0)
         `(let* ((x (fmod-f ,sfmt ,src abs-b neg-b ftz))
                 (s ,(if (eq sfmt :f64) 'x '(gpu-sat :f32 x sat)))
                 (y (fcvt :f16 ,sfmt (rm-of rnd) s)))
            (set-reg gpr rd (f16-canon (f16-daz y ftz)))))
        (t
         `(let* ((x (fmod-f ,sfmt ,src abs-b neg-b ftz))
                 (y ,(if (eq sfmt dfmt)
                         `(if (= int-rnd 1) (fround-int ,sfmt (rm-of rnd) x) x)
                         `(fcvt ,dfmt ,sfmt (rm-of rnd) x)))
                 (z (canon ,dfmt (if (= ftz 1) (fftz ,dfmt y) y))))
            ,(if (eq dfmt :f64) `(set-pair z) `(set-reg gpr rd (gpu-sat ,dfmt z ,(if (eq sfmt :f64) 0 'sat))))))))

(defmacro f2f-body (word dword)
  `(case src-fmt
     (1 (let ((w ,word))
          (case dst-fmt (1 (f2f-one :f16 :f16 nil w)) (3 (f2f-one :f16 :f64 nil w)) (t (f2f-one :f16 :f32 nil w)))))
     (3 (let ((d ,dword))
          (case dst-fmt (1 (f2f-one :f64 :f16 d)) (3 (f2f-one :f64 :f64 d)) (t (f2f-one :f64 :f32 d)))))
     (t (let ((f ,word))
          (case dst-fmt (1 (f2f-one :f32 :f16 f)) (3 (f2f-one :f32 :f64 f)) (t (f2f-one :f32 :f32 f)))))))

(defsm53 f2f-r (:doc "F2F_R") (f2f-body (word-r) (dword-r)))
(defsm53 f2f-c (:doc "F2F_C") (f2f-body (word-c) (dword-c)))
(defsm53 f2f-i (:doc "F2F_I") (f2f-body (word-i) (dword-i)))

;;; ---- F2I (emit_float.c shader_f2i) ---------------------------------------------
;; a float rounded by rnd (even, floor, ceil, trunc) to an integer of 16,
;; 32 or 64 bits (8-9: 1, 2, 3), signed with signed (12), saturated to its
;; range. A NaN gives 0 from an F16 or F32 into 16 or 32 bits, and the top
;; bit alone from an F64 or into 64 bits (PTX's cvt). A 16-bit result is
;; extended to the word by its sign; a 64-bit one is Rd and Rd + 1.
(defmacro f2i-one (fmt src)
  `(let* ((x (fmod-f ,fmt ,src abs-b neg-b (if (or (= ftz 1) (and (eq ,fmt :f32) (or (= rnd 0) (= rnd 3)))) 1 0)))
          (nan (fnan-p ,fmt x))
          (rm (rm-of rnd)))
     (case dst-fmt
       (1 (set-reg gpr rd
                   (if (= signed 1)
                       (wrap 32 (if nan ,(if (eq fmt :f64) #x-8000 0) (fcvt-to-int ,fmt rm x -32768 32767)))
                       (if nan ,(if (eq fmt :f64) #x8000 0) (fcvt-to-int ,fmt rm x 0 65535)))))
       (3 (set-pair (if nan #x8000000000000000
                        (wrap 64 (if (= signed 1)
                                     (fcvt-to-int ,fmt rm x ,(- (ash 1 63)) ,(1- (ash 1 63)))
                                     (fcvt-to-int ,fmt rm x 0 ,(1- (ash 1 64))))))))
       (t (set-reg gpr rd
                   (if nan ,(if (eq fmt :f64) #x80000000 0)
                       (wrap 32 (if (= signed 1)
                                    (fcvt-to-int ,fmt rm x ,(- (ash 1 31)) ,(1- (ash 1 31)))
                                    (fcvt-to-int ,fmt rm x 0 ,(1- (ash 1 32)))))))))))

(defmacro f2i-body (word dword)
  `(case src-fmt
     ;; exact widen :f16 -> :f32 (after :f16 subnormal flush) so all modifiers and NaN/clamp ops stay in :f32
     (1 (f2i-one :f32 (f16-to-f32-daz ,word half ftz)))
     (3 (f2i-one :f64 ,dword))
     (t (f2i-one :f32 ,word))))

(defsm53 f2i-r (:doc "F2I_R") (f2i-body (word-r) (dword-r)))
(defsm53 f2i-c (:doc "F2I_C") (f2i-body (word-c) (dword-c)))
(defsm53 f2i-i (:doc "F2I_I") (f2i-body (word-i) (dword-i)))

;;; ---- I2F (emit_float.c shader_i2f) ---------------------------------------------
;; an integer of 8, 16, 32 or 64 bits (10-11: 0 to 3; a byte or half of the
;; word picked by sel, 41-42), signed with signed (13): abs-b takes its
;; absolute value at its width and neg-b negates it there (the most negative
;; value stays), then it is rounded by rnd (RN, RM, RP, RZ) to an F16, F32 or
;; F64 (8-9). The mode rounds the negated value, as the translator's does.
(defmacro i2f-one (width src)
  `(let* ((raw ,src)
          ;; signed: abs and neg at the width, then sign-extended once for int-to-f in rnd
          (s (sext ,width raw))
          (ua (if (and (= abs-b 1) (< s 0)) (wrap ,width (- raw)) raw))
          (ui (if (= neg-b 1) (wrap ,width (- ua)) ua))
          (si (sext ,width ui))
          ;; unsigned: the magnitude converted with the mode mirrored where
          ;; neg-b negates it (RM and RP; RN and RZ are symmetric), then negated;
          ;; when raw is 0, int-to-f is +0 in every mode, so urm depends only on neg-b/rnd.
          (flip (and (= neg-b 1) (/= raw 0)))
          (urm (rm-of (if (= neg-b 1) (case rnd (1 2) (2 1) (t rnd)) rnd)))
          (rm (rm-of rnd)))
     (case dst-fmt
       (1 (set-reg gpr rd (canon :f16 (if (= signed 1) (int-to-f :f16 rm si)
                                          (unsigned-flip :f16 flip (int-to-f :f16 urm raw))))))
       (3 (set-pair (if (= signed 1) (int-to-f :f64 rm si) (unsigned-flip :f64 flip (int-to-f :f64 urm raw)))))
       (t (set-reg gpr rd (if (= signed 1) (int-to-f :f32 rm si)
                              (unsigned-flip :f32 flip (int-to-f :f32 urm raw))))))))

(defmacro unsigned-flip (fmt flip x) `(if ,flip (fneg ,fmt ,x) ,x))

(defmacro i2f-body (word dword)
  `(case src-fmt
     (0 (i2f-one 8 (bit-field ,word (* 8 sel) 8)))
     (1 (i2f-one 16 (bit-field ,word (* 16 (bit-at sel 1)) 16)))
     (3 (i2f-one 64 ,dword))
     (t (i2f-one 32 ,word))))

(defsm53 i2f-r (:doc "I2F_R") (i2f-body (reg gpr rb) (dword-r)))
(defsm53 i2f-c (:doc "I2F_C") (i2f-body (b-cbuf) (dword-c)))
;; the immediate is the integer's 19 bits sign extended (shader_i2f), not a float
(defsm53 i2f-i (:doc "I2F_I") (i2f-body (b-imm) (wrap 64 (sext 32 (b-imm)))))

;;; ---- MUFU ([sm53_float.sail] execute_MUFU) --------------------------------------
;; fn (20-23): 0 COS, 1 SIN, 2 EX2, 3 LG2, 4 RCP, 5 RSQ, 6 RCP64H, 7 RSQ64H,
;; 8 SQRT (Mesa's emitMUFU, envytools' mufu); abs-a, neg-a, .SAT (50). Each
;; function is FAPPROX of its exact value, with PTX's bound for the .approx
;; instruction ([PTXISA] 9.7.3.13 to 9.7.3.21):
;;   COS, SIN   absolute 2^-20.4 (COS), 2^-20.5 (SIN) in [-2pi, 2pi];
;;              2^-14.7 in [-100pi, 100pi]; none past it
;;   EX2        2 ULP
;;   LG2        absolute 2^-22 in (0.5, 2), relative 2^-22 past it
;;   RCP        1 ULP
;;   RSQ        relative 2^-22.9
;;   SQRT       relative 2^-23
;; The special values are exact (FAPPROX's infinities, NaNs and zeros):
;; PTX's tables, the same as IEEE 754-2019 9.2's for each function (core's
;; helpers): RCP(+-0) +-inf, RCP(+-inf) +-0; RSQ(+-0) +-inf, RSQ of a
;; negative number NaN; SQRT(+-0) +-0; LG2(+-0) -inf, LG2(+inf) +inf;
;; EX2(-inf) +0; SIN(+-0) +-0, SIN and COS of an infinity NaN. A NaN result
;; is the canonical NaN, as the arithmetic's (HYPOTHESIS, as there; PTX says
;; only "an unspecified NaN" for a single). HYPOTHESIS: LG2(1) and other
;; zero results of finite operands are exact zeros (FAPPROX's zero rule;
;; PTX's tables list only the special operands). No FTZ: the Sail reads
;; none. RCP64H and RSQ64H: the double whose high word is Ra (low word 0),
;; abs-a and neg-a on it, its reciprocal or reciprocal square root's high
;; word (the Sail's DRcp, DInvSqrt); PTX states no bound for
;; rcp.approx.ftz.f64 (:none), and its canonical NaN 0x7fffffff00000000 is
;; this high word. Codes 9-15 are not described (envytools: no such
;; function).
(defmacro mufu-trig (fn x)
  (let ((m (gensym "M")))
    `(let ((,m (fabs :f32 ,x)))
       (cond ((= (fle :f32 ,m (fconst :f32 6.283185)) 1) (fapprox :f32 :abs ,(if (eq fn 'fsin) -205 -204) (,fn :f32 ,x)))
             ((= (fle :f32 ,m (fconst :f32 314.1592)) 1) (fapprox :f32 :abs -147 (,fn :f32 ,x)))
             (t (fapprox :f32 :none 0 (,fn :f32 ,x)))))))

(defmacro mufu-lg2 (x)
  (let ((v (gensym "V")) (l (gensym "L")))
    `(let* ((,v ,x) (,l (flog2 :f32 ,v)))
       (if (and (= (flt :f32 (fconst :f32 0.5) ,v) 1) (= (flt :f32 ,v (fconst :f32 2.0)) 1))
           (fapprox :f32 :abs -220 ,l)
           (fapprox :f32 :rel -220 ,l)))))

(defmacro mufu-64h (op)
  `(let* ((v (fmod-f :f64 (ash (reg gpr ra) 32) abs-a neg-a 0))
          (r (canon :f64 (fapprox :f64 :none 0 ,op))))
     (set-reg gpr rd (ash r -32))))

(defsm53 mufu (:doc "MUFU")
  (case fn
    (6 (mufu-64h (fdiv :f64 :rne (fconst :f64 1.0) v)))
    (7 (mufu-64h (fdiv :f64 :rne (fconst :f64 1.0) (fsqrt :f64 :rne v))))
    (t (if (> fn 8)
           (raise :not-described)
           (let* ((x (fmod32 (reg gpr ra) abs-a neg-a))
                  (r (case fn
                       (0 (mufu-trig fcos x))
                       (1 (mufu-trig fsin x))
                       (2 (fapprox :f32 :ulp 20 (fexp2 :f32 x)))
                       (3 (mufu-lg2 x))
                       (4 (fapprox :f32 :ulp 10 (fdiv :f32 :rne (fconst :f32 1.0) x)))
                       (5 (fapprox :f32 :rel -229 (fdiv :f32 :rne (fconst :f32 1.0) (fsqrt :f32 :rne x))))
                       (t (fapprox :f32 :rel -230 (fsqrt :f32 :rne x))))))
             (set-reg gpr rd (gpu-sat :f32 (canon :f32 r) sat)))))))

;;; ---- RRO ([sm53_float.sail] execute_MUFU, forms 1-3) ------------------------------
;; the B operand with abs-b (49) and neg-b (45), unchanged (the Sail; ex2 at
;; 39 is not read). HYPOTHESIS: on the GPU RRO writes a reduced form that
;; only MUFU's SIN, COS and EX2 read; a program that reads it another way
;; would differ.
(defsm53 rro-r (:doc "RRO_R") (set-reg gpr rd (fmod32 (reg gpr rb) abs-b neg-b)))
(defsm53 rro-c (:doc "RRO_C") (set-reg gpr rd (fmod32 (b-cbuf) abs-b neg-b)))
(defsm53 rro-i (:doc "RRO_I") (set-reg gpr rd (fmod32 (fb-imm) abs-b neg-b)))

;;; ---- FCMP ([sm53_float.sail] execute_FCMP) ----------------------------------------
;; Rd = Ra where C compares with +0 by cmp (48-51, FCompare's codes), else
;; the B operand; C is Rc (39), or in the RC form the constant buffer's word,
;; whose B is then Rc. FTZ (47, Mesa's emitFCMP and envytools' fcmp; the Sail
;; does not read it) on C.
(defmacro fcmp-body (c-form b-form)
  `(let ((c (daz32 ,c-form ftz)))
     (set-reg gpr rd (if (= (fcompare cmp c 0) 1) (reg gpr ra) ,b-form))))

(defsm53 fcmp-r (:doc "FCMP_R") (fcmp-body (reg gpr rc) (reg gpr rb)))
(defsm53 fcmp-rc (:doc "FCMP_RC") (fcmp-body (b-cbuf) (reg gpr rc)))
(defsm53 fcmp-cr (:doc "FCMP_CR") (fcmp-body (reg gpr rc) (b-cbuf)))
(defsm53 fcmp-i (:doc "FCMP_I") (fcmp-body (reg gpr rc) (fb-imm)))

;;; ---- FCHK ([sm53_float.sail] execute_FCHK) ----------------------------------------
;; pred-d (3) is set: the Sail's. HYPOTHESIS: FCHK.DIVIDE sets it only where
;; the fast quotient can be wrong; set always, the program takes its exact
;; path, which gives the same quotient.
(defsm53 fchk-r (:doc "FCHK_R") (set-pred pred-d 1))
(defsm53 fchk-c (:doc "FCHK_C") (set-pred pred-d 1))
(defsm53 fchk-i (:doc "FCHK_I") (set-pred pred-d 1))

;;; ---- the doubles ([sm53_float.sail] execute_DARITH, execute_DSET) ----------------
;; A double operand is a register pair (Ra, Ra + 1: low, high), the
;; constant buffer's two words, or the immediate as its high word
;; (DoubleSource). A NaN result is the canonical NaN #x7FFFFFFFFFFFFFFF
;; (fpu.lisp's rule for a double; HYPOTHESIS: PTX keeps a double's NaN
;; payload, [PTXISA] 9.7.3).
(defmacro dword-a () `(logior (reg gpr ra) (ash (reg gpr (fpu-next-reg ra)) 32)))
(defmacro dword-rc () `(logior (reg gpr rc) (ash (reg gpr (fpu-next-reg rc)) 32)))
(defmacro negd (x neg) `(if (= ,neg 1) (fneg :f64 ,x) ,x))

;; DADD: abs-a (46), neg-a (48), abs-b (49), neg-b (45), rnd (39)
(defmacro dadd-body (b-form)
  `(let ((a (fmod-f :f64 (dword-a) abs-a neg-a 0))
         (b (fmod-f :f64 ,b-form abs-b neg-b 0)))
     (set-pair (canon :f64 (fadd :f64 (rm-of rnd) a b)))))

(defsm53 dadd-r (:doc "DADD_R") (dadd-body (dword-r)))
(defsm53 dadd-c (:doc "DADD_C") (dadd-body (dword-c)))
(defsm53 dadd-i (:doc "DADD_I") (dadd-body (dword-i)))

;; DMUL: the product negated by neg-a (48), rnd (39)
(defmacro dmul-body (b-form)
  `(set-pair (canon :f64 (fmul :f64 (rm-of rnd) (negd (dword-a) neg-a) ,b-form))))

(defsm53 dmul-r (:doc "DMUL_R") (dmul-body (dword-r)))
(defsm53 dmul-c (:doc "DMUL_C") (dmul-body (dword-c)))
(defsm53 dmul-i (:doc "DMUL_I") (dmul-body (dword-i)))

;; DFMA: a * b + c with one rounding; b negated by neg-b (48), c by neg-c
;; (49), rnd (50); RC: b is Rc's pair and c the constant buffer's, CR the
;; other way
(defmacro dfma-body (b-form c-form)
  `(set-pair (canon :f64 (ffma :f64 (rm-of rnd) (dword-a) (negd ,b-form neg-b) (negd ,c-form neg-c)))))

(defsm53 dfma-r (:doc "DFMA_R") (dfma-body (dword-r) (dword-rc)))
(defsm53 dfma-rc (:doc "DFMA_RC") (dfma-body (dword-rc) (dword-c)))
(defsm53 dfma-cr (:doc "DFMA_CR") (dfma-body (dword-c) (dword-rc)))
(defsm53 dfma-i (:doc "DFMA_I") (dfma-body (dword-i) (dword-rc)))

;; DMNMX: as FMNMX, on doubles
(defmacro dmnmx-body (b-form)
  `(let ((a (fmod-f :f64 (dword-a) abs-a neg-a 0))
         (b (fmod-f :f64 ,b-form abs-b neg-b 0)))
     (set-pair (cond ((and (fnan-p :f64 a) (fnan-p :f64 b)) #x7FFFFFFFFFFFFFFF)
                     ((fnan-p :f64 a) b)
                     ((fnan-p :f64 b) a)
                     ((= (pred-neg pred-s pred-s-not) 1) (fmin :f64 a b))
                     (t (fmax :f64 a b))))))

(defsm53 dmnmx-r (:doc "DMNMX_R") (dmnmx-body (dword-r)))
(defsm53 dmnmx-c (:doc "DMNMX_C") (dmnmx-body (dword-c)))
(defsm53 dmnmx-i (:doc "DMNMX_I") (dmnmx-body (dword-i)))

;; DSET: as FSET on doubles: abs-a (54), neg-a (43), abs-b (44), neg-b (53)
(defmacro dset-body (b-form)
  `(let* ((a (fmod-f :f64 (dword-a) abs-a neg-a 0))
          (b (fmod-f :f64 ,b-form abs-b neg-b 0))
          (test (combine bop (fcompare-f :f64 cmp a b) (pred-neg pred-s pred-s-not)))
          (v (if (= test 1) (if (= bf 1) #x3F800000 #xFFFFFFFF) 0)))
     (when (= cc 1) (cc-logic v 0))
     (set-reg gpr rd v)))

(defsm53 dset-r (:doc "DSET_R") (dset-body (dword-r)))
(defsm53 dset-c (:doc "DSET_C") (dset-body (dword-c)))
(defsm53 dset-i (:doc "DSET_I") (dset-body (dword-i)))

;; DSETP: as FSETP on doubles: abs-a (7), neg-a (43), abs-b (44), neg-b (6)
(defmacro dsetp-body (b-form)
  `(let* ((a (fmod-f :f64 (dword-a) abs-a neg-a 0))
          (b (fmod-f :f64 ,b-form abs-b neg-b 0))
          (test (fcompare-f :f64 cmp a b))
          (p (pred-neg pred-s pred-s-not)))
     (set-pred pred-d (combine bop test p))
     (set-pred pred-dn (combine bop (- 1 test) p))))

(defsm53 dsetp-r (:doc "DSETP_R") (dsetp-body (dword-r)))
(defsm53 dsetp-c (:doc "DSETP_C") (dsetp-body (dword-c)))
(defsm53 dsetp-i (:doc "DSETP_I") (dsetp-body (dword-i)))

;;; ---- FSWZADD ([sm53_float.sail] execute_FSWZADD) --------------------------------
;;; HYPOTHESIS: derived from [SCARLETNX] sm53_float.sail and forms.c; single-lane
;;; operands with quad-lane mode selection from bits 28-35 (cross-lane quad
;;; exchange unmodeled). Modes: 0 a+b, 1 -a+b, 2 a-b, 3 b (no sum).
(defsm53 fswzadd (:doc "FSWZADD")
  (let* ((a (daz32 (reg gpr ra) b44))
         (b (daz32 (reg gpr rb) b44))
         (q (logand (sm53-lane cpu) 3))
         (mode (logand (ash f28w8 (- (- 6 (ash q 1)))) 3)))
    (set-reg gpr rd
             (if (= mode 3)
                 b
                 (let ((lhs (if (= mode 1) (ftz32 (fneg :f32 a) b44) a))
                       (rhs (if (= mode 2) (ftz32 (fneg :f32 b) b44) b)))
                   (canon :f32 (ftz32 (fadd :f32 0 (daz32 lhs b44) (daz32 rhs b44)) b44)))))))

;;; ---- the halves ([sm53_float.sail] execute_HARITH, execute_HSET2, execute_HSETP2;
;;;                  emit_float.c) ----------------------------------------------------
;;; HYPOTHESIS: derived from [SCARLETNX] sm53_float.sail and emit_float.c (no FTZ
;;; modelled; halves computed as :f32; a NaN converted to F16 becomes +0 as
;;; emit_float.c half_nan_zero describes; unverified against GM20B hardware capture).
(defmacro half-imm ()
  `(let ((lo (logior (ash (bit-field imm 0 9) 6) (ash (bit-at imm 9) 15)))
         (hi (logior (ash (bit-field imm 10 9) 6) (ash imm-sign 15))))
     (logior lo (ash hi 16))))

(defmacro half-unpack (x idx) `(fcvt :f32 :f16 0 (bit-field ,x ,(* 16 idx) 16)))

(defmacro with-half-pair ((v0 v1 raw-form swz-form abs-form neg-form) &body body)
  (let ((r (gensym "RAW")) (s (gensym "SWZ")) (h0 (gensym "H0")) (h1 (gensym "H1")))
    `(let* ((,r ,raw-form) (,s ,swz-form)
            (,h0 (if (= ,s 1) ,r (if (= ,s 3) (half-unpack ,r 1) (half-unpack ,r 0))))
            (,h1 (if (= ,s 0) (half-unpack ,r 1) ,h0))
            (,v0 (fmod32 ,h0 ,abs-form ,neg-form))
            (,v1 (fmod32 ,h1 ,abs-form ,neg-form)))
       (declare (type (unsigned-byte 32) ,v0 ,v1))
       ,@body)))

(defmacro half-pack-f32 (v)
  (let ((x (gensym "X")))
    `(let ((,x ,v)) (if (fnan-p :f32 ,x) 0 (fcvt :f16 :f32 0 ,x)))))

(defmacro half-pair-store (v0 v1 merge-form sat-form)
  (let ((s0 (gensym "S0")) (s1 (gensym "S1")) (m (gensym "MRG")) (sat-v (gensym "SAT"))
        (p0 (gensym "P0")) (p1 (gensym "P1")) (old (gensym "OLD")))
    `(let* ((,sat-v ,sat-form)
            (,m ,merge-form)
            (,s0 (gpu-sat :f32 ,v0 ,sat-v))
            (,s1 (gpu-sat :f32 ,v1 ,sat-v)))
       (set-reg gpr rd
                (if (= ,m 1)
                    (canon :f32 ,s0)
                    (let ((,p0 (half-pack-f32 ,s0))
                          (,p1 (half-pack-f32 ,s1))
                          (,old (reg gpr rd)))
                      (case ,m
                        (2 (logior (logand ,old #xFFFF0000) ,p0))
                        (3 (logior (logand ,old #x0000FFFF) (ash ,p1 16)))
                        (t (logior ,p0 (ash ,p1 16))))))))))

(defmacro harith-add (raw-a swz-a abs-a neg-a raw-b swz-b abs-b neg-b merge sat)
  `(with-half-pair (a0 a1 ,raw-a ,swz-a ,abs-a ,neg-a)
     (with-half-pair (b0 b1 ,raw-b ,swz-b ,abs-b ,neg-b)
       (half-pair-store (fadd :f32 0 a0 b0) (fadd :f32 0 a1 b1) ,merge ,sat))))

(defmacro hmul-lane (a b prec)
  (let ((x (gensym "A")) (y (gensym "B")))
    `(let ((,x ,a) (,y ,b))
       (if (and (= ,prec 2) (or (fzero-p :f32 ,x) (fzero-p :f32 ,y)))
           0
           (fmul :f32 0 ,x ,y)))))

(defmacro harith-mul (raw-a swz-a abs-a neg-a raw-b swz-b abs-b neg-b prec merge sat)
  `(with-half-pair (a0 a1 ,raw-a ,swz-a ,abs-a ,neg-a)
     (with-half-pair (b0 b1 ,raw-b ,swz-b ,abs-b ,neg-b)
       (let ((p ,prec))
         (half-pair-store (hmul-lane a0 b0 p) (hmul-lane a1 b1 p) ,merge ,sat)))))

(defmacro hfma-lane (a b c prec)
  (let ((x (gensym "A")) (y (gensym "B")) (z (gensym "C")))
    `(let ((,x ,a) (,y ,b) (,z ,c))
       (if (and (= ,prec 2) (or (fzero-p :f32 ,x) (fzero-p :f32 ,y)))
           ,z
           (ffma :f32 0 ,x ,y ,z)))))

(defmacro harith-fma (raw-a swz-a raw-b swz-b neg-b raw-c swz-c neg-c prec merge sat)
  `(with-half-pair (a0 a1 ,raw-a ,swz-a 0 0)
     (with-half-pair (b0 b1 ,raw-b ,swz-b 0 ,neg-b)
       (with-half-pair (c0 c1 ,raw-c ,swz-c 0 ,neg-c)
         (let ((p ,prec))
           (half-pair-store (hfma-lane a0 b0 c0 p) (hfma-lane a1 b1 c1 p) ,merge ,sat))))))

(defsm53 hadd2-r (:doc "HADD2_R")
  (harith-add (reg gpr ra) f47w2 b44 b43 (reg gpr rb) f28w2 b30 b31 f49w2 b32))
(defsm53 hadd2-c (:doc "HADD2_C")
  (harith-add (reg gpr ra) f47w2 b44 b43 (b-cbuf) 1 b54 imm-sign f49w2 b52))
(defsm53 hadd2-i (:doc "HADD2_I")
  (harith-add (reg gpr ra) f47w2 b44 b43 (half-imm) 0 0 0 f49w2 b52))
(defsm53 hadd2-32i (:doc "HADD2_32I")
  (harith-add (reg gpr ra) f53w2 0 imm-sign imm32 0 0 0 0 0))

(defsm53 hmul2-r (:doc "HMUL2_R")
  (harith-mul (reg gpr ra) f47w2 b44 0 (reg gpr rb) f28w2 b30 b31 f39w2 f49w2 b32))
(defsm53 hmul2-c (:doc "HMUL2_C")
  (harith-mul (reg gpr ra) f47w2 b44 b43 (b-cbuf) 1 b54 0 f39w2 f49w2 b52))
(defsm53 hmul2-i (:doc "HMUL2_I")
  (harith-mul (reg gpr ra) f47w2 b44 b43 (half-imm) 0 0 0 f39w2 f49w2 b52))
(defsm53 hmul2-32i (:doc "HMUL2_32I")
  (harith-mul (reg gpr ra) f53w2 0 0 imm32 0 0 0 f55w2 0 0))

(defsm53 hfma2-r (:doc "HFMA2_R")
  (harith-fma (reg gpr ra) f47w2 (reg gpr rb) f28w2 b31 (reg gpr f39w8) f35w2 b30 f37w2 f49w2 b32))
(defsm53 hfma2-rc (:doc "HFMA2_RC")
  (harith-fma (reg gpr ra) f47w2 (reg gpr f39w8) f53w2 imm-sign (b-cbuf) 1 b51 f57w2 f49w2 b52))
(defsm53 hfma2-cr (:doc "HFMA2_CR")
  (harith-fma (reg gpr ra) f47w2 (b-cbuf) 1 imm-sign (reg gpr f39w8) f53w2 b51 f57w2 f49w2 b52))
(defsm53 hfma2-i (:doc "HFMA2_I")
  (harith-fma (reg gpr ra) f47w2 (half-imm) 0 0 (reg gpr f39w8) f53w2 b51 f57w2 f49w2 b52))
(defsm53 hfma2-32i (:doc "HFMA2_32I")
  (harith-fma (reg gpr ra) f53w2 imm32 0 0 (reg gpr rd) 0 b52 f55w2 0 0))

(defmacro hset2-body (raw-b swz-b abs-b neg-b cmp bf-bit)
  `(with-half-pair (a0 a1 (reg gpr ra) f47w2 b44 b43)
     (with-half-pair (b0 b1 ,raw-b ,swz-b ,abs-b ,neg-b)
       (let* ((p (pred-neg f39w3 b42))
              (t0 (combine f45w2 (fcompare ,cmp a0 b0) p))
              (t1 (combine f45w2 (fcompare ,cmp a1 b1) p))
              (truth (if (= ,bf-bit 1) #x3C00 #xFFFF)))
         (set-reg gpr rd (logior (if (= t0 1) truth 0) (if (= t1 1) (ash truth 16) 0)))))))

(defsm53 hset2-r (:doc "HSET2_R") (hset2-body (reg gpr rb) f28w2 b30 b31 f35w4 b49))
(defsm53 hset2-c (:doc "HSET2_C") (hset2-body (b-cbuf) 1 0 imm-sign f49w4 b53))
(defsm53 hset2-i (:doc "HSET2_I") (hset2-body (half-imm) 0 0 0 f49w4 b53))

(defmacro hsetp2-body (raw-b swz-b abs-b neg-b cmp all-bit)
  `(with-half-pair (a0 a1 (reg gpr ra) f47w2 b44 b43)
     (with-half-pair (b0 b1 ,raw-b ,swz-b ,abs-b ,neg-b)
       (let* ((p (pred-neg f39w3 b42))
              (o0 (combine f45w2 (fcompare ,cmp a0 b0) p))
              (o1 (combine f45w2 (fcompare ,cmp a1 b1) p)))
         (if (= ,all-bit 1)
             (let ((both (logand o0 o1)))
               (set-pred f3w3 both)
               (set-pred f0w3 (- 1 both)))
             (progn (set-pred f3w3 o0) (set-pred f0w3 o1)))))))

(defsm53 hsetp2-r (:doc "HSETP2_R") (hsetp2-body (reg gpr rb) f28w2 b30 b31 f35w4 b49))
(defsm53 hsetp2-c (:doc "HSETP2_C") (hsetp2-body (b-cbuf) 1 b54 imm-sign f49w4 b53))
(defsm53 hsetp2-i (:doc "HSETP2_I") (hsetp2-body (half-imm) 0 0 0 f49w4 b53))
