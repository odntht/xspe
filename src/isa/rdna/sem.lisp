;;;; sem.lisp - RDNA semantics: the registry gen/sem-<table>.lisp fills, the lane forms, the hand-written remainder.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;;   (defrdnasem v_add_nc_u32 32 (rdna-d (wrap 32 (+ (rdna-s 0) (rdna-s 1)))))
;;;;
;;;; One lane's semantics of an opcode (all its encodings: v_add_nc_u32 is VOP2
;;;; and VOP3), in the core vocabulary (docs/norm.md; the IEEE primitives of
;;;; docs/float.md on u32 bit patterns) and these forms of a lane's state, as
;;;; GCN's (src/isa/gcn/sem.lisp):
;;;;
;;;;   (rdna-s i)       source i (S0 S1 S2), 32 bits
;;;;   (rdna-d)         the destination as it was (s_cmovk's D)
;;;;   (rdna-scc)       SCC, 0 or 1 (with no argument: not the state's accessor (rdna-scc wave))
;;;;   (rdna-vcc)       this lane's bit of VCC (VOP3's v_cndmask: of S2)
;;;;   (rdna-simm16)    SOPK's immediate
;;;;   (rdna-k)         the literal of V_MADAK/V_MADMK (VOP2's 32 bits after the instruction)
;;;;   (rdna-exec)      EXEC; (rdna-set-exec x) its write (the saveexec opcodes)
;;;;   (rdna-d x) (rdna-set-scc x) (rdna-set-vcc x)   the writes
;;;;
;;;; A scalar opcode of 64-bit operands (_b64, _u64, _i64; width 64) reads each
;;;; source as one 64-bit value and writes a 64-bit D: its integer results
;;;; wrap at 64 bits (gcngen's wide reading).
;;;;
;;;; Every read is of the values before the instruction. For a compare (VOPC,
;;;; VOP3's compares) D is the lane's bit of the destination mask: VCC, or
;;;; VOP3's SDST.
;;;;
;;;; gen/sem-rdna1.lisp and gen/sem-rdna2.lisp are generated (tools/gcngen
;;;; --family gfx10 --sem, from chapter 12's pseudo-code of the RDNA 1 guide
;;;; [RDNA1ISA] and the RDNA 2 guide [RDNA2ISA]); what it could not read is in
;;;; gen/unread-<table>.lisp as (:sem name why). The hand-written
;;;; remainder is below, each with its source. tests/isa/rdna/semgpu.lisp runs
;;;; every 32-bit integer VALU semantics here on the GPU (rdna_sem_gpu).

(in-package :isa.rdna)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defstruct (rdna-sem (:conc-name rdnas-)) name width body (hand nil))
  (defvar *rdna-sems* (make-hash-table :test 'equal))
  (defun find-rdna-sem (name)
    "the semantics of the opcode NAME (a symbol or string), or nil"
    (gethash (string-downcase (string name)) *rdna-sems*))
  (defun register-rdna-sem (name width body hand)
    "a hand-written semantics stands against the table's generated one, which is loaded after it"
    (let ((had (find-rdna-sem name)))
      (unless (and had (rdnas-hand had) (not hand))
        (setf (gethash (string-downcase (string name)) *rdna-sems*)
              (make-rdna-sem :name name :width width :body body :hand hand))))
    name)
  (defun rdna-sem-list ()
    (let ((l nil)) (maphash (lambda (k v) (declare (ignore k)) (push v l)) *rdna-sems*)
      (sort l #'string< :key (lambda (s) (string (rdnas-name s)))))))

(defmacro defrdnasem (name width &body body)
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (register-rdna-sem ',name ,width ',body nil)))

(defmacro defrdnasem-hand (name width source &body body)
  "a hand-written semantics, SOURCE saying why and from where"
  (declare (ignore source))
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (register-rdna-sem ',name ,width ',body t)))

;;; ---- CLAMP on an integer's result ------------------------------------------------------------------
;;; "For integer operations, it clamps the result to the largest and smallest representable value" ([RDNA1ISA] 6.5), and
;;; most of these opcodes "support saturation" in a domain that their own text names. V_ADD_NC_U32, V_SUB_NC_U32 and
;;; V_SUBREV_NC_U32 have no such text; LLVM makes unsigned saturating sums with them. WE DEPART FROM THE GUIDES IN TWO
;;; (README.md, errata R-7 and R-8): both call V_SUB_NC_I16's domain unsigned, and a card has it signed. On a conversion
;;; to an integer CLAMP enables an exception alone ([RDNA1ISA] 12.8), and on V_MUL_LO_U16 it does nothing, though both
;;; guides have it saturate: measured on two RDNA 2 chips, gfx1031 and gfx1036, which gave the low half for each of 972
;;; products past FFFFh (rdna_half_gpu). The other integers are refused with it.

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *rdna-clamps* nil "(name body...) of each integer opcode that saturates with CLAMP")
  (defun rdna-clamp-body (name)
    "the semantics of integer opcode NAME with CLAMP, a body as RDNAS-BODY's, or nil"
    (rest (assoc name *rdna-clamps* :test #'string=))))

(defmacro defrdnaclamp (name &body body)
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (setq *rdna-clamps* (cons '(,name ,@body) (remove ',name *rdna-clamps* :key #'first)))))

(defrdnaclamp v_add_nc_u32
  (rdna-d (if (< (wrap 32 (+ (rdna-s 0) (rdna-s 1))) (rdna-s 0)) #xFFFFFFFF (wrap 32 (+ (rdna-s 0) (rdna-s 1))))))
(defrdnaclamp v_sub_nc_u32
  (rdna-d (if (< (rdna-s 0) (rdna-s 1)) 0 (wrap 32 (- (rdna-s 0) (rdna-s 1))))))
(defrdnaclamp v_subrev_nc_u32
  (rdna-d (if (< (rdna-s 1) (rdna-s 0)) 0 (wrap 32 (- (rdna-s 1) (rdna-s 0))))))
;; signed: past the range where the operands' signs say that the sum's is wrong; the first operand's sign then names the end
(defrdnaclamp v_add_nc_i32
  (rdna-d (let ((r (wrap 32 (+ (rdna-s 0) (rdna-s 1)))))
            (if (/= (logand (logand (logxor (rdna-s 0) r) (logxor (rdna-s 1) r)) #x80000000) 0)
                (if (/= (logand (rdna-s 0) #x80000000) 0) #x80000000 #x7FFFFFFF)
                r))))
(defrdnaclamp v_sub_nc_i32
  (rdna-d (let ((r (wrap 32 (- (rdna-s 0) (rdna-s 1)))))
            (if (/= (logand (logand (logxor (rdna-s 0) (rdna-s 1)) (logxor (rdna-s 0) r)) #x80000000) 0)
                (if (/= (logand (rdna-s 0) #x80000000) 0) #x80000000 #x7FFFFFFF)
                r))))
;; 16 bits: the exact value fits 32, unsigned or signed
(defmacro defrdnaclamp16 (name form)
  "NAME's exact value FORM on A, B and C, the sources' lower halves, unsigned or (A* B* C*) signed, cut to its domain"
  (let* ((signed (search "_I16" (symbol-name name)))
         (terms (loop for v in '(a b c) for i from 0 for h = `(ldb (byte 16 0) (rdna-s ,i)) collect (cons v (if signed `(sext 16 ,h) h))))
         (value `(wrap 32 ,(sublis terms form))))
    `(defrdnaclamp ,name
       (rdna-d ,(if signed
                    `(wrap 16 (max (min (sext 32 ,value) (sext 32 #x7FFF)) (sext 32 #xFFFF8000)))
                    `(min ,value #xFFFF))))))
(defrdnaclamp16 v_add_nc_u16 (+ a b))
(defrdnaclamp16 v_mad_u16 (+ (wrap 32 (* a b)) c))
(defrdnaclamp v_sub_nc_u16
  (rdna-d (if (< (ldb (byte 16 0) (rdna-s 0)) (ldb (byte 16 0) (rdna-s 1))) 0
              (wrap 32 (- (ldb (byte 16 0) (rdna-s 0)) (ldb (byte 16 0) (rdna-s 1)))))))
(defrdnaclamp16 v_add_nc_i16 (+ a b))
(defrdnaclamp16 v_sub_nc_i16 (- a b))
(defrdnaclamp16 v_mad_i16 (+ (wrap 32 (* a b)) c))

;;; ---- the hand-written remainder ----------------------------------------------------------------

;; GCN's G-14 again: RDNA 2's V_BFE_I32, (S0.i >> S1.u[4:0]) & ((1 << S2.u[4:0]) - 1) [RDNA2ISA] 12.12,
;; does not sign-extend the field; the hardware does (LLVM's AMDGPU BFE_I32 [LLVM-AMDGPU]). A field that
;; runs past bit 31 (offset + width > 32) is bits 31..offset, sign-extended from bit 31: the device's
;; answer (rdna_sem_gpu: S0 80000001h, offset 24, width 22 gives FFFFFF80h). Width 0 gives 0.
(defrdnasem-hand v_bfe_i32 32 "G-14, as GCN's; past bit 31 by the device"
  (rdna-d (let ((w (ldb (byte 5 0) (rdna-s 2))) (o (ldb (byte 5 0) (rdna-s 1))))
            (if (= w 0)
                0
                (if (> (+ o w) 32)
                    (wrap 32 (ash (sext 32 (rdna-s 0)) (- o)))
                    (wrap 32 (ash (sext 32 (wrap 32 (ash (rdna-s 0) (- 32 (+ o w))))) (- w 32))))))))

;; RDNA 2 32-bit float VALU operations unread by gcngen's pseudo-code reader [RDNA2ISA] 12.8:
;;   V_FLOOR_F32: round toward -infinity (floor).
;;   V_SIN_F32 / V_COS_F32: D.f = sin/cos(S0.f * 2 * PI) (input in turns, not radians).
(defrdnasem-hand v_floor_f32 32 "[RDNA2ISA] 12.8 V_FLOOR_F32: round toward -infinity"
  (rdna-d (fround-int :f32 :rdn (rdna-s 0))))
(defrdnasem-hand v_sin_f32 32 "[RDNA2ISA] 12.8 V_SIN_F32: sin(S0.f * 2 * PI)"
  (rdna-d (fsin :f32 (fmul :f32 :rne (rdna-s 0) (fconst :f32 6.2831855)))))
(defrdnasem-hand v_cos_f32 32 "[RDNA2ISA] 12.8 V_COS_F32: cos(S0.f * 2 * PI)"
  (rdna-d (fcos :f32 (fmul :f32 :rne (rdna-s 0) (fconst :f32 6.2831855)))))

;; What the RDNA 1 guide [RDNA1ISA] (the PS5's table, gen/sem-rdna1.lisp) prints in a form gcngen does not read,
;; each from its section of chapter 12 (the RDNA 2 guide [RDNA2ISA] prints the same rows):
;;   V_MED3_F32 (12.12, VOP3 343): if any source is NaN, V_MIN3_F32 of them; else, where V_MAX3_F32 of the
;;     three is S0, V_MAX_F32(S1, S2), where it is S1, V_MAX_F32(S0, S2), else V_MAX_F32(S0, S1).
(defrdnasem-hand v_med3_f32 32 "[RDNA1ISA] 12.12 V_MED3_F32: an if/else chain, no 'D = ' form"
  (rdna-d (if (/= (logior (funord :f32 (rdna-s 0) (rdna-s 0)) (funord :f32 (rdna-s 1) (rdna-s 1))
                          (funord :f32 (rdna-s 2) (rdna-s 2)))
                  0)
              (fminnum :f32 (fminnum :f32 (rdna-s 0) (rdna-s 1)) (rdna-s 2))
              (if (/= (feq :f32 (fmaxnum :f32 (fmaxnum :f32 (rdna-s 0) (rdna-s 1)) (rdna-s 2)) (rdna-s 0)) 0)
                  (fmaxnum :f32 (rdna-s 1) (rdna-s 2))
                  (if (/= (feq :f32 (fmaxnum :f32 (fmaxnum :f32 (rdna-s 0) (rdna-s 1)) (rdna-s 2)) (rdna-s 1)) 0)
                      (fmaxnum :f32 (rdna-s 0) (rdna-s 2))
                      (fmaxnum :f32 (rdna-s 0) (rdna-s 1)))))))
;;   V_RNDNE_F32 (12.8, VOP1 35): "round-to-nearest-even semantics" (floor(S0 + 0.5), less 1 where
;;     floor(S0) is even and the fraction is one half: ties to even).
(defrdnasem-hand v_rndne_f32 32 "[RDNA1ISA] 12.8 V_RNDNE_F32: a statement after the result"
  (rdna-d (fround-int :f32 :rne (rdna-s 0))))
;;   V_CVT_PKRTZ_F16_F32 (12.7, VOP2 47): D.f16_lo = f32_to_f16(S0.f32), D.f16_hi = f32_to_f16(S1.f32),
;;     rounding toward zero.
(defrdnasem-hand v_cvt_pkrtz_f16_f32 32 "[RDNA1ISA] 12.7 V_CVT_PKRTZ_F16_F32: two halves, no 'D = ' form"
  (rdna-d (logior (ash (ldb (byte 16 0) (fcvt :f16 :f32 :rtz (rdna-s 1))) 16)
                  (ldb (byte 16 0) (fcvt :f16 :f32 :rtz (rdna-s 0))))))
;;   S_WQM_B64 (12.3, SOP1 10): D[i] = (S0[(i & ~3):(i | 3)] != 0), each quad of lanes all set when any
;;     lane of it is; SCC = (D != 0). (GCN's hand form, src/isa/gcn/sem.lisp, on the 64-bit value.)
(defrdnasem-hand s_wqm_b64 64 "[RDNA1ISA] 12.3 S_WQM_B64: a loop over the bits"
  (rdna-d (let ((q (logand (logior (rdna-s 0) (ash (rdna-s 0) (- 1)) (ash (rdna-s 0) (- 2)) (ash (rdna-s 0) (- 3)))
                           #x1111111111111111)))
            (logior q (ash q 1) (ash q 2) (ash q 3))))
  (rdna-set-scc (b2i (/= (logand (logior (rdna-s 0) (ash (rdna-s 0) (- 1)) (ash (rdna-s 0) (- 2)) (ash (rdna-s 0) (- 3)))
                                 #x1111111111111111)
                         0))))
;;   S_LSHL1_ADD_U32 .. S_LSHL4_ADD_U32 (12.1, SOP2 46-49): D.u = (S0.u << N) + S1.u, N the opcode's 1..4;
;;     SCC = ((S0.u << N) + S1.u >= 0x100000000): the sum's carry out of 32 bits, S0's bits shifted out
;;     counted.
(defmacro def-rdna-lshl-add (name n)
  `(defrdnasem-hand ,name 32 ,(format nil "[RDNA1ISA] 12.1 ~:@(~A~): the name N (~D)" name n)
     (rdna-d (wrap 32 (+ (wrap 32 (ash (rdna-s 0) ,n)) (rdna-s 1))))
     (rdna-set-scc (b2i (>= (+ (ash (rdna-s 0) ,n) (rdna-s 1)) #x100000000)))))
(def-rdna-lshl-add s_lshl1_add_u32 1)
(def-rdna-lshl-add s_lshl2_add_u32 2)
(def-rdna-lshl-add s_lshl3_add_u32 3)
(def-rdna-lshl-add s_lshl4_add_u32 4)

;;; ---- expanded ALU semantics (SOP2/SOPK/SOP1/VOP2/VOP1/VOPC/VOP3A/VOP3B/VOP3P/VOPD) ------------
;;; Each form follows [RDNA1ISA]/[RDNA2ISA] chapter 12 or [AMDMRISA] (RDNA 3/4) in the core vocabulary.

;; helper macros for repeated spec patterns (used inside DEFRDNASEM-HAND bodies)
(defmacro rdna-ieee-class (fmt x mask)
  "IEEE 754 float classification bitmask ([RDNA2ISA] 12.9 V_CMP_CLASS_F*):
   bit 0 sNaN, 1 qNaN, 2 -Inf, 3 -Normal, 4 -Subnormal, 5 -0, 6 +0, 7 +Subnormal, 8 +Normal, 9 +Inf"
  (let ((vx (gensym "X")) (vm (gensym "M")) (neg (gensym "N")))
    `(let* ((,vx ,x) (,vm ,mask) (,neg (/= (fsign ,fmt ,vx) 0)))
       (b2i (/= (logand ,vm
                        (cond ((fsnan-p ,fmt ,vx) #x001)
                              ((fnan-p ,fmt ,vx) #x002)
                              ((finf-p ,fmt ,vx) (if ,neg #x004 #x200))
                              ((fzero-p ,fmt ,vx) (if ,neg #x020 #x040))
                              ((fsubnormal-p ,fmt ,vx) (if ,neg #x010 #x080))
                              (t (if ,neg #x008 #x100))))
                0)))))

(defmacro rdna-frexp-exp (fmt x bias w)
  "exponent e of frexp(x) = m * 2^e with m in [0.5, 1) ([RDNA2ISA] 12.8 V_FREXP_EXP_*): 0 for 0/Inf/NaN"
  (let ((vx (gensym "X")) (sig (gensym "S")))
    `(let ((,vx ,x))
       (if (or (fzero-p ,fmt ,vx) (finf-p ,fmt ,vx) (fnan-p ,fmt ,vx))
           0
           (let ((,sig (fsig ,fmt ,vx)))
             (wrap ,w (+ (funit-exp ,fmt ,vx) (integer-length ,sig) ,(- bias))))))))

(defmacro rdna-frexp-mant (fmt x sigbits bias)
  "mantissa m of frexp(x) in (-1,-0.5] U [0.5,1) ([RDNA2ISA] 12.8 V_FREXP_MANT_*): x itself for 0/Inf/NaN"
  (let ((vx (gensym "X")) (sig (gensym "S")))
    `(let ((,vx ,x))
       (if (or (fzero-p ,fmt ,vx) (finf-p ,fmt ,vx) (fnan-p ,fmt ,vx))
           ,vx
           (let ((,sig (fsig ,fmt ,vx)))
             (fround-parts ,fmt :rne (fsign ,fmt ,vx) (- ,(- bias) (integer-length ,sig)) ,sig))))))

(defmacro rdna-bf16-to-f32 (x)
  "bfloat16 in low 16 bits -> binary32 bit pattern (exact)"
  `(ash (ldb (byte 16 0) ,x) 16))

(defmacro rdna-mul-dx9 (a b)
  "DX9 legacy f32 multiply ([RDNA2ISA] 12.7 V_MUL_LEGACY_F32, RDNA 3/4 V_MUL_DX9_ZERO_F32): 0 * anything = +0.0"
  (let ((va (gensym "A")) (vb (gensym "B")))
    `(let ((,va ,a) (,vb ,b))
       (if (or (fzero-p :f32 ,va) (fzero-p :f32 ,vb)) 0 (fmul :f32 :rne ,va ,vb)))))

(defmacro rdna-div-fixup (fmt q d n)
  "IEEE division fixup ([RDNA2ISA] 12.12 V_DIV_FIXUP_F*): Q=S0, D=S1 (denom), N=S2 (numer)"
  (let ((vq (gensym "Q")) (vd (gensym "D")) (vn (gensym "N")) (sgn (gensym "S")))
    `(let* ((,vq ,q) (,vd ,d) (,vn ,n)
            (,sgn (logxor (fsign ,fmt ,vn) (fsign ,fmt ,vd))))
       (cond ((or (fnan-p ,fmt ,vn) (fnan-p ,fmt ,vd)) (fdefault-nan ,fmt))
             ((and (finf-p ,fmt ,vn) (finf-p ,fmt ,vd)) (fdefault-nan ,fmt))
             ((and (fzero-p ,fmt ,vn) (fzero-p ,fmt ,vd)) (fdefault-nan ,fmt))
             ((or (finf-p ,fmt ,vn) (fzero-p ,fmt ,vd)) (finfinity ,fmt ,sgn))
             ((or (fzero-p ,fmt ,vn) (finf-p ,fmt ,vd))
              (if (= ,sgn 0) 0 ,(ecase fmt (:f16 #x8000) (:f32 #x80000000) (:f64 #x8000000000000000))))
             ;; below half the least subnormal: 0 of the sign (exponent(S2) - exponent(S1) < -150; binary16 has no such line)
             ,@(ecase fmt
                 (:f16 nil)
                 (:f32 `(((< (- (ldb (byte 8 23) ,vn) (ldb (byte 8 23) ,vd)) -150) (ash ,sgn 31))))
                 (:f64 `(((< (- (ldb (byte 11 52) ,vn) (ldb (byte 11 52) ,vd)) -1075) (ash ,sgn 63)))))
             (t (if (= ,sgn 0) (fabs ,fmt ,vq) (fneg ,fmt (fabs ,fmt ,vq))))))))

;; ---- SOP2 hand semantics ----
(defrdnasem-hand s_absdiff_i32 32 "[RDNA2ISA] 12.1 S_ABSDIFF_I32: |wrap32(S0 - S1)|, SCC = (D != 0)"
  (rdna-d (let ((d (wrap 32 (- (rdna-s 0) (rdna-s 1)))))
            (if (< (sext 32 d) 0) (wrap 32 (- d)) d)))
  (rdna-set-scc (b2i (/= (wrap 32 (- (rdna-s 0) (rdna-s 1))) 0))))

(defrdnasem-hand s_bfe_i32 32 "[RDNA2ISA] 12.1 S_BFE_I32 + G-14: signed bitfield extract, SCC = (D != 0)"
  (rdna-d (let ((o (ldb (byte 5 0) (rdna-s 1))) (w (ldb (byte 7 16) (rdna-s 1))))
            (cond ((= w 0) 0)
                  ((>= (+ o w) 32) (wrap 32 (ash (sext 32 (rdna-s 0)) (- o))))
                  (t (wrap 32 (ash (sext 32 (wrap 32 (ash (rdna-s 0) (- 32 (+ o w))))) (- w 32)))))))
  (rdna-set-scc (b2i (/= (let ((o (ldb (byte 5 0) (rdna-s 1))) (w (ldb (byte 7 16) (rdna-s 1))))
                           (cond ((= w 0) 0)
                                 ((>= (+ o w) 32) (wrap 32 (ash (sext 32 (rdna-s 0)) (- o))))
                                 (t (wrap 32 (ash (sext 32 (wrap 32 (ash (rdna-s 0) (- 32 (+ o w))))) (- w 32))))))
                         0))))

(defrdnasem-hand s_bfe_i64 64 "[RDNA2ISA] 12.1 S_BFE_I64 + G-14: 64-bit signed bitfield extract, SCC = (D != 0)"
  (rdna-d (let ((o (ldb (byte 6 0) (rdna-s 1))) (w (ldb (byte 7 16) (rdna-s 1))))
            (cond ((= w 0) 0)
                  ((>= (+ o w) 64) (wrap 64 (ash (sext 64 (rdna-s 0)) (- o))))
                  (t (wrap 64 (ash (sext 64 (wrap 64 (ash (rdna-s 0) (- 64 (+ o w))))) (- w 64)))))))
  (rdna-set-scc (b2i (/= (let ((o (ldb (byte 6 0) (rdna-s 1))) (w (ldb (byte 7 16) (rdna-s 1))))
                           (cond ((= w 0) 0)
                                 ((>= (+ o w) 64) (wrap 64 (ash (sext 64 (rdna-s 0)) (- o))))
                                 (t (wrap 64 (ash (sext 64 (wrap 64 (ash (rdna-s 0) (- 64 (+ o w))))) (- w 64))))))
                         0))))

(defrdnasem-hand s_pack_hl_b32_b16 32 "[AMDMRISA] RDNA 3/4 S_PACK_HL_B32_B16: {S1[15:0], S0[31:16]}"
  (rdna-d (logior (ash (ldb (byte 16 0) (rdna-s 1)) 16) (ldb (byte 16 16) (rdna-s 0)))))

(defrdnasem-hand s_and_not1_b32 32 "[AMDMRISA] RDNA 3/4 rename of S_ANDN2_B32"
  (rdna-d (logand (rdna-s 0) (wrap 32 (lognot (rdna-s 1)))))
  (rdna-set-scc (b2i (/= (logand (rdna-s 0) (wrap 32 (lognot (rdna-s 1)))) 0))))

(defrdnasem-hand s_and_not1_b64 64 "[AMDMRISA] RDNA 3/4 rename of S_ANDN2_B64"
  (rdna-d (logand (rdna-s 0) (wrap 64 (lognot (rdna-s 1)))))
  (rdna-set-scc (b2i (/= (logand (rdna-s 0) (wrap 64 (lognot (rdna-s 1)))) 0))))

(defrdnasem-hand s_or_not1_b32 32 "[AMDMRISA] RDNA 3/4 rename of S_ORN2_B32"
  (rdna-d (logior (rdna-s 0) (wrap 32 (lognot (rdna-s 1)))))
  (rdna-set-scc (b2i (/= (logior (rdna-s 0) (wrap 32 (lognot (rdna-s 1)))) 0))))

(defrdnasem-hand s_or_not1_b64 64 "[AMDMRISA] RDNA 3/4 rename of S_ORN2_B64"
  (rdna-d (logior (rdna-s 0) (wrap 64 (lognot (rdna-s 1)))))
  (rdna-set-scc (b2i (/= (logior (rdna-s 0) (wrap 64 (lognot (rdna-s 1)))) 0))))

;; ---- SOPK hand semantics ----
(defrdnasem-hand s_addk_i32 32 "[RDNA2ISA] 12.2 S_ADDK_I32: D += sext16(SIMM16), SCC = signed overflow"
  (rdna-d (wrap 32 (+ (rdna-d) (wrap 32 (sext 16 (rdna-simm16))))))
  (rdna-set-scc (add-overflow 32 (rdna-d) (wrap 32 (sext 16 (rdna-simm16))))))

;; ---- SOP1 hand semantics ----
(defrdnasem-hand s_wqm_b32 32 "[RDNA2ISA] 12.3 S_WQM_B32: whole quad mode on 32-bit mask"
  (rdna-d (let ((q (logand (logior (rdna-s 0) (ash (rdna-s 0) -1) (ash (rdna-s 0) -2) (ash (rdna-s 0) -3))
                           #x11111111)))
            (logior q (ash q 1) (ash q 2) (ash q 3))))
  (rdna-set-scc (b2i (/= (rdna-s 0) 0))))

(defrdnasem-hand s_quadmask_b32 32 "[RDNA2ISA] 12.3 S_QUADMASK_B32: bit i = (S0[4i+3:4i] != 0)"
  (rdna-d (let ((s (rdna-s 0)))
            (logior (b2i (/= (ldb (byte 4 0) s) 0))
                    (ash (b2i (/= (ldb (byte 4 4) s) 0)) 1)
                    (ash (b2i (/= (ldb (byte 4 8) s) 0)) 2)
                    (ash (b2i (/= (ldb (byte 4 12) s) 0)) 3)
                    (ash (b2i (/= (ldb (byte 4 16) s) 0)) 4)
                    (ash (b2i (/= (ldb (byte 4 20) s) 0)) 5)
                    (ash (b2i (/= (ldb (byte 4 24) s) 0)) 6)
                    (ash (b2i (/= (ldb (byte 4 28) s) 0)) 7))))
  (rdna-set-scc (b2i (/= (rdna-s 0) 0))))

(defrdnasem-hand s_quadmask_b64 64 "[RDNA2ISA] 12.3 S_QUADMASK_B64: bit i = (S0[4i+3:4i] != 0)"
  (rdna-d (let ((s (rdna-s 0)))
            (logior (b2i (/= (ldb (byte 4 0) s) 0))
                    (ash (b2i (/= (ldb (byte 4 4) s) 0)) 1)
                    (ash (b2i (/= (ldb (byte 4 8) s) 0)) 2)
                    (ash (b2i (/= (ldb (byte 4 12) s) 0)) 3)
                    (ash (b2i (/= (ldb (byte 4 16) s) 0)) 4)
                    (ash (b2i (/= (ldb (byte 4 20) s) 0)) 5)
                    (ash (b2i (/= (ldb (byte 4 24) s) 0)) 6)
                    (ash (b2i (/= (ldb (byte 4 28) s) 0)) 7)
                    (ash (b2i (/= (ldb (byte 4 32) s) 0)) 8)
                    (ash (b2i (/= (ldb (byte 4 36) s) 0)) 9)
                    (ash (b2i (/= (ldb (byte 4 40) s) 0)) 10)
                    (ash (b2i (/= (ldb (byte 4 44) s) 0)) 11)
                    (ash (b2i (/= (ldb (byte 4 48) s) 0)) 12)
                    (ash (b2i (/= (ldb (byte 4 52) s) 0)) 13)
                    (ash (b2i (/= (ldb (byte 4 56) s) 0)) 14)
                    (ash (b2i (/= (ldb (byte 4 60) s) 0)) 15))))
  (rdna-set-scc (b2i (/= (rdna-s 0) 0))))

(defrdnasem-hand s_brev_b32 32 "[RDNA2ISA] 12.3 S_BREV_B32: reverse 32 bits"
  (rdna-d (bitrev 32 (rdna-s 0))))

(defrdnasem-hand s_brev_b64 64 "[RDNA2ISA] 12.3 S_BREV_B64: reverse 64 bits"
  (rdna-d (bitrev 64 (rdna-s 0))))

(defrdnasem-hand s_bcnt0_i32_b32 32 "[RDNA2ISA] 12.3 S_BCNT0_I32_B32: count 0 bits in u32"
  (rdna-d (- 32 (popcnt 32 (rdna-s 0))))
  (rdna-set-scc (b2i (/= (- 32 (popcnt 32 (rdna-s 0))) 0))))

(defrdnasem-hand s_bcnt0_i32_b64 64 "[RDNA2ISA] 12.3 S_BCNT0_I32_B64: count 0 bits in u64"
  (rdna-d (- 64 (popcnt 64 (rdna-s 0))))
  (rdna-set-scc (b2i (/= (- 64 (popcnt 64 (rdna-s 0))) 0))))

(defrdnasem-hand s_bcnt1_i32_b32 32 "[RDNA2ISA] 12.3 S_BCNT1_I32_B32: count 1 bits in u32"
  (rdna-d (popcnt 32 (rdna-s 0)))
  (rdna-set-scc (b2i (/= (popcnt 32 (rdna-s 0)) 0))))

(defrdnasem-hand s_bcnt1_i32_b64 64 "[RDNA2ISA] 12.3 S_BCNT1_I32_B64: count 1 bits in u64"
  (rdna-d (popcnt 64 (rdna-s 0)))
  (rdna-set-scc (b2i (/= (popcnt 64 (rdna-s 0)) 0))))

(defrdnasem-hand s_ff0_i32_b32 32 "[RDNA2ISA] 12.3 S_FF0_I32_B32: find first 0 bit from LSB, -1 if none"
  (rdna-d (if (= (rdna-s 0) #xFFFFFFFF) #xFFFFFFFF (ctz 32 (wrap 32 (lognot (rdna-s 0)))))))

(defrdnasem-hand s_ff0_i32_b64 64 "[RDNA2ISA] 12.3 S_FF0_I32_B64: find first 0 bit from LSB, -1 if none"
  (rdna-d (if (= (rdna-s 0) #xFFFFFFFFFFFFFFFF) #xFFFFFFFF (ctz 64 (wrap 64 (lognot (rdna-s 0)))))))

(defrdnasem-hand s_ff1_i32_b32 32 "[RDNA2ISA] 12.3 S_FF1_I32_B32: find first 1 bit from LSB, -1 if 0"
  (rdna-d (if (= (rdna-s 0) 0) #xFFFFFFFF (ctz 32 (rdna-s 0)))))

(defrdnasem-hand s_ff1_i32_b64 64 "[RDNA2ISA] 12.3 S_FF1_I32_B64: find first 1 bit from LSB, -1 if 0"
  (rdna-d (if (= (rdna-s 0) 0) #xFFFFFFFF (ctz 64 (rdna-s 0)))))

(defrdnasem-hand s_ctz_i32_b32 32 "[AMDMRISA] RDNA 3/4 rename of S_FF1_I32_B32"
  (rdna-d (if (= (rdna-s 0) 0) #xFFFFFFFF (ctz 32 (rdna-s 0)))))

(defrdnasem-hand s_ctz_i32_b64 64 "[AMDMRISA] RDNA 3/4 rename of S_FF1_I32_B64"
  (rdna-d (if (= (rdna-s 0) 0) #xFFFFFFFF (ctz 64 (rdna-s 0)))))

(defrdnasem-hand s_flbit_i32_b32 32 "[RDNA2ISA] 12.3 S_FLBIT_I32_B32: count leading 0 bits, -1 if 0"
  (rdna-d (if (= (rdna-s 0) 0) #xFFFFFFFF (clz 32 (rdna-s 0)))))

(defrdnasem-hand s_flbit_i32_b64 64 "[RDNA2ISA] 12.3 S_FLBIT_I32_B64: count leading 0 bits, -1 if 0"
  (rdna-d (if (= (rdna-s 0) 0) #xFFFFFFFF (clz 64 (rdna-s 0)))))

(defrdnasem-hand s_clz_i32_u32 32 "[AMDMRISA] RDNA 3/4 rename of S_FLBIT_I32_B32"
  (rdna-d (if (= (rdna-s 0) 0) #xFFFFFFFF (clz 32 (rdna-s 0)))))

(defrdnasem-hand s_clz_i32_u64 64 "[AMDMRISA] RDNA 3/4 rename of S_FLBIT_I32_B64"
  (rdna-d (if (= (rdna-s 0) 0) #xFFFFFFFF (clz 64 (rdna-s 0)))))

(defrdnasem-hand s_flbit_i32 32 "[RDNA2ISA] 12.3 S_FLBIT_I32: the leading bits equal to the sign, itself counted; -1 if all are"
  (rdna-d (if (or (= (rdna-s 0) 0) (= (rdna-s 0) #xFFFFFFFF)) #xFFFFFFFF (+ 1 (cls 32 (rdna-s 0))))))

(defrdnasem-hand s_flbit_i32_i64 64 "[RDNA2ISA] 12.3 S_FLBIT_I32_I64: as S_FLBIT_I32 on 64 bits"
  (rdna-d (if (or (= (rdna-s 0) 0) (= (rdna-s 0) #xFFFFFFFFFFFFFFFF)) #xFFFFFFFF (+ 1 (cls 64 (rdna-s 0))))))

(defrdnasem-hand s_cls_i32 32 "[AMDMRISA] RDNA 3/4 rename of S_FLBIT_I32"
  (rdna-d (if (or (= (rdna-s 0) 0) (= (rdna-s 0) #xFFFFFFFF)) #xFFFFFFFF (cls 32 (rdna-s 0)))))

(defrdnasem-hand s_cls_i32_i64 64 "[AMDMRISA] RDNA 3/4 rename of S_FLBIT_I32_I64"
  (rdna-d (if (or (= (rdna-s 0) 0) (= (rdna-s 0) #xFFFFFFFFFFFFFFFF)) #xFFFFFFFF (cls 64 (rdna-s 0)))))

(defrdnasem-hand s_bitset0_b32 32 "[RDNA2ISA] 12.3 S_BITSET0_B32: clear bit S0[4:0] of D"
  (rdna-d (logand (rdna-d) (wrap 32 (lognot (ash 1 (ldb (byte 5 0) (rdna-s 0))))))))

(defrdnasem-hand s_bitset0_b64 64 "[RDNA2ISA] 12.3 S_BITSET0_B64: clear bit S0[5:0] of D"
  (rdna-d (logand (rdna-d) (wrap 64 (lognot (ash 1 (ldb (byte 6 0) (rdna-s 0))))))))

(defrdnasem-hand s_bitset1_b32 32 "[RDNA2ISA] 12.3 S_BITSET1_B32: set bit S0[4:0] of D"
  (rdna-d (logior (rdna-d) (ash 1 (ldb (byte 5 0) (rdna-s 0))))))

(defrdnasem-hand s_bitset1_b64 64 "[RDNA2ISA] 12.3 S_BITSET1_B64: set bit S0[5:0] of D"
  (rdna-d (logior (rdna-d) (ash 1 (ldb (byte 6 0) (rdna-s 0))))))

(defrdnasem-hand s_bitreplicate_b64_b32 64 "[RDNA2ISA] 12.3 S_BITREPLICATE_B64_B32: replicate each bit of S0 twice"
  (rdna-d (let* ((x (ldb (byte 32 0) (rdna-s 0)))
                 (x (logand (logior x (ash x 16)) #x0000FFFF0000FFFF))
                 (x (logand (logior x (ash x 8)) #x00FF00FF00FF00FF))
                 (x (logand (logior x (ash x 4)) #x0F0F0F0F0F0F0F0F))
                 (x (logand (logior x (ash x 2)) #x3333333333333333))
                 (x (logand (logior x (ash x 1)) #x5555555555555555)))
            (logior x (ash x 1)))))

(defrdnasem-hand s_andn1_wrexec_b32 32 "[RDNA2ISA] 12.3 S_ANDN1_WREXEC_B32: D = EXEC = ~S0 & EXEC"
  (rdna-d (logand (wrap 32 (lognot (rdna-s 0))) (rdna-exec)))
  (rdna-set-exec (logand (wrap 32 (lognot (rdna-s 0))) (rdna-exec)))
  (rdna-set-scc (b2i (/= (logand (wrap 32 (lognot (rdna-s 0))) (rdna-exec)) 0))))

(defrdnasem-hand s_andn2_wrexec_b32 32 "[RDNA2ISA] 12.3 S_ANDN2_WREXEC_B32: D = EXEC = S0 & ~EXEC"
  (rdna-d (logand (rdna-s 0) (wrap 32 (lognot (rdna-exec)))))
  (rdna-set-exec (logand (rdna-s 0) (wrap 32 (lognot (rdna-exec)))))
  (rdna-set-scc (b2i (/= (logand (rdna-s 0) (wrap 32 (lognot (rdna-exec)))) 0))))

(defrdnasem-hand s_andn1_wrexec_b64 64 "[RDNA2ISA] 12.3 S_ANDN1_WREXEC_B64: D = EXEC = ~S0 & EXEC"
  (rdna-d (logand (wrap 64 (lognot (rdna-s 0))) (rdna-exec)))
  (rdna-set-exec (logand (wrap 64 (lognot (rdna-s 0))) (rdna-exec)))
  (rdna-set-scc (b2i (/= (logand (wrap 64 (lognot (rdna-s 0))) (rdna-exec)) 0))))

(defrdnasem-hand s_andn2_wrexec_b64 64 "[RDNA2ISA] 12.3 S_ANDN2_WREXEC_B64: D = EXEC = S0 & ~EXEC"
  (rdna-d (logand (rdna-s 0) (wrap 64 (lognot (rdna-exec)))))
  (rdna-set-exec (logand (rdna-s 0) (wrap 64 (lognot (rdna-exec)))))
  (rdna-set-scc (b2i (/= (logand (rdna-s 0) (wrap 64 (lognot (rdna-exec)))) 0))))

(defrdnasem-hand s_and_not0_wrexec_b32 32 "[AMDMRISA] RDNA 3/4 rename of S_ANDN1_WREXEC_B32"
  (rdna-d (logand (wrap 32 (lognot (rdna-s 0))) (rdna-exec)))
  (rdna-set-exec (logand (wrap 32 (lognot (rdna-s 0))) (rdna-exec)))
  (rdna-set-scc (b2i (/= (logand (wrap 32 (lognot (rdna-s 0))) (rdna-exec)) 0))))

(defrdnasem-hand s_and_not1_wrexec_b32 32 "[AMDMRISA] RDNA 3/4 rename of S_ANDN2_WREXEC_B32"
  (rdna-d (logand (rdna-s 0) (wrap 32 (lognot (rdna-exec)))))
  (rdna-set-exec (logand (rdna-s 0) (wrap 32 (lognot (rdna-exec)))))
  (rdna-set-scc (b2i (/= (logand (rdna-s 0) (wrap 32 (lognot (rdna-exec)))) 0))))

(defrdnasem-hand s_and_not0_wrexec_b64 64 "[AMDMRISA] RDNA 3/4 rename of S_ANDN1_WREXEC_B64"
  (rdna-d (logand (wrap 64 (lognot (rdna-s 0))) (rdna-exec)))
  (rdna-set-exec (logand (wrap 64 (lognot (rdna-s 0))) (rdna-exec)))
  (rdna-set-scc (b2i (/= (logand (wrap 64 (lognot (rdna-s 0))) (rdna-exec)) 0))))

(defrdnasem-hand s_and_not1_wrexec_b64 64 "[AMDMRISA] RDNA 3/4 rename of S_ANDN2_WREXEC_B64"
  (rdna-d (logand (rdna-s 0) (wrap 64 (lognot (rdna-exec)))))
  (rdna-set-exec (logand (rdna-s 0) (wrap 64 (lognot (rdna-exec)))))
  (rdna-set-scc (b2i (/= (logand (rdna-s 0) (wrap 64 (lognot (rdna-exec)))) 0))))

(defrdnasem-hand s_and_not0_saveexec_b32 32 "[AMDMRISA] RDNA 3/4 rename of S_ANDN1_SAVEEXEC_B32"
  (rdna-d (rdna-exec))
  (rdna-set-exec (logand (wrap 32 (lognot (rdna-s 0))) (rdna-exec)))
  (rdna-set-scc (b2i (/= (logand (wrap 32 (lognot (rdna-s 0))) (rdna-exec)) 0))))

(defrdnasem-hand s_and_not1_saveexec_b32 32 "[AMDMRISA] RDNA 3/4 rename of S_ANDN2_SAVEEXEC_B32"
  (rdna-d (rdna-exec))
  (rdna-set-exec (logand (rdna-s 0) (wrap 32 (lognot (rdna-exec)))))
  (rdna-set-scc (b2i (/= (logand (rdna-s 0) (wrap 32 (lognot (rdna-exec)))) 0))))

(defrdnasem-hand s_and_not0_saveexec_b64 64 "[AMDMRISA] RDNA 3/4 rename of S_ANDN1_SAVEEXEC_B64"
  (rdna-d (rdna-exec))
  (rdna-set-exec (logand (wrap 64 (lognot (rdna-s 0))) (rdna-exec)))
  (rdna-set-scc (b2i (/= (logand (wrap 64 (lognot (rdna-s 0))) (rdna-exec)) 0))))

(defrdnasem-hand s_and_not1_saveexec_b64 64 "[AMDMRISA] RDNA 3/4 rename of S_ANDN2_SAVEEXEC_B64"
  (rdna-d (rdna-exec))
  (rdna-set-exec (logand (rdna-s 0) (wrap 64 (lognot (rdna-exec)))))
  (rdna-set-scc (b2i (/= (logand (rdna-s 0) (wrap 64 (lognot (rdna-exec)))) 0))))

(defrdnasem-hand s_or_not0_saveexec_b32 32 "[AMDMRISA] RDNA 3/4 rename of S_ORN1_SAVEEXEC_B32"
  (rdna-d (rdna-exec))
  (rdna-set-exec (logior (wrap 32 (lognot (rdna-s 0))) (rdna-exec)))
  (rdna-set-scc (b2i (/= (logior (wrap 32 (lognot (rdna-s 0))) (rdna-exec)) 0))))

(defrdnasem-hand s_or_not1_saveexec_b32 32 "[AMDMRISA] RDNA 3/4 rename of S_ORN2_SAVEEXEC_B32"
  (rdna-d (rdna-exec))
  (rdna-set-exec (logior (rdna-s 0) (wrap 32 (lognot (rdna-exec)))))
  (rdna-set-scc (b2i (/= (logior (rdna-s 0) (wrap 32 (lognot (rdna-exec)))) 0))))

(defrdnasem-hand s_or_not0_saveexec_b64 64 "[AMDMRISA] RDNA 3/4 rename of S_ORN1_SAVEEXEC_B64"
  (rdna-d (rdna-exec))
  (rdna-set-exec (logior (wrap 64 (lognot (rdna-s 0))) (rdna-exec)))
  (rdna-set-scc (b2i (/= (logior (wrap 64 (lognot (rdna-s 0))) (rdna-exec)) 0))))

(defrdnasem-hand s_or_not1_saveexec_b64 64 "[AMDMRISA] RDNA 3/4 rename of S_ORN2_SAVEEXEC_B64"
  (rdna-d (rdna-exec))
  (rdna-set-exec (logior (rdna-s 0) (wrap 64 (lognot (rdna-exec)))))
  (rdna-set-scc (b2i (/= (logior (rdna-s 0) (wrap 64 (lognot (rdna-exec)))) 0))))

;; ---- VOP2 hand semantics ----
(defrdnasem-hand v_min_f32 32 "[RDNA2ISA] 12.7 V_MIN_F32: IEEE minNum (quiet NaN gives the other)"
  (rdna-d (fminnum :f32 (rdna-s 0) (rdna-s 1))))

(defrdnasem-hand v_max_f32 32 "[RDNA2ISA] 12.7 V_MAX_F32: IEEE maxNum (quiet NaN gives the other)"
  (rdna-d (fmaxnum :f32 (rdna-s 0) (rdna-s 1))))

(defrdnasem-hand v_min_f16 16 "[RDNA2ISA] 12.7 V_MIN_F16: binary16 minNum"
  (rdna-d (fminnum :f16 (ldb (byte 16 0) (rdna-s 0)) (ldb (byte 16 0) (rdna-s 1)))))

(defrdnasem-hand v_max_f16 16 "[RDNA2ISA] 12.7 V_MAX_F16: binary16 maxNum"
  (rdna-d (fmaxnum :f16 (ldb (byte 16 0) (rdna-s 0)) (ldb (byte 16 0) (rdna-s 1)))))

(defrdnasem-hand v_cvt_pk_rtz_f16_f32 32 "[AMDMRISA] RDNA 3/4 rename of V_CVT_PKRTZ_F16_F32"
  (rdna-d (logior (ash (ldb (byte 16 0) (fcvt :f16 :f32 :rtz (rdna-s 1))) 16)
                  (ldb (byte 16 0) (fcvt :f16 :f32 :rtz (rdna-s 0))))))

(defrdnasem-hand v_dot2c_f32_f16 32 "[RDNA2ISA] 12.7 V_DOT2C_F32_F16: dot2 of packed f16 + D.f32"
  (rdna-d (fadd :f32 :rne
                (fadd :f32 :rne
                      (fmul :f32 :rne (fcvt :f32 :f16 :rne (ldb (byte 16 0) (rdna-s 0)))
                            (fcvt :f32 :f16 :rne (ldb (byte 16 0) (rdna-s 1))))
                      (fmul :f32 :rne (fcvt :f32 :f16 :rne (ldb (byte 16 16) (rdna-s 0)))
                            (fcvt :f32 :f16 :rne (ldb (byte 16 16) (rdna-s 1)))))
                (rdna-d))))

(defrdnasem-hand v_dot2acc_f32_f16 32 "[AMDMRISA] RDNA 3/4 rename of V_DOT2C_F32_F16"
  (rdna-d (fadd :f32 :rne
                (fadd :f32 :rne
                      (fmul :f32 :rne (fcvt :f32 :f16 :rne (ldb (byte 16 0) (rdna-s 0)))
                            (fcvt :f32 :f16 :rne (ldb (byte 16 0) (rdna-s 1))))
                      (fmul :f32 :rne (fcvt :f32 :f16 :rne (ldb (byte 16 16) (rdna-s 0)))
                            (fcvt :f32 :f16 :rne (ldb (byte 16 16) (rdna-s 1)))))
                (rdna-d))))

(defrdnasem-hand v_dot4c_i32_i8 32 "[RDNA2ISA] 12.7 V_DOT4C_I32_I8: signed 4-byte dot product + D"
  (rdna-d (wrap 32 (+ (* (sext 8 (ldb (byte 8 0) (rdna-s 0))) (sext 8 (ldb (byte 8 0) (rdna-s 1))))
                      (* (sext 8 (ldb (byte 8 8) (rdna-s 0))) (sext 8 (ldb (byte 8 8) (rdna-s 1))))
                      (* (sext 8 (ldb (byte 8 16) (rdna-s 0))) (sext 8 (ldb (byte 8 16) (rdna-s 1))))
                      (* (sext 8 (ldb (byte 8 24) (rdna-s 0))) (sext 8 (ldb (byte 8 24) (rdna-s 1))))
                      (sext 32 (rdna-d))))))

(defrdnasem-hand v_mul_dx9_zero_f32 32 "[AMDMRISA] RDNA 3/4 rename of V_MUL_LEGACY_F32"
  (rdna-d (rdna-mul-dx9 (rdna-s 0) (rdna-s 1))))

(defrdnasem-hand v_fmac_dx9_zero_f32 32 "[AMDMRISA] RDNA 3/4 rename of V_FMAC_LEGACY_F32"
  (rdna-d (fadd :f32 :rne (rdna-mul-dx9 (rdna-s 0) (rdna-s 1)) (rdna-d))))

(defrdnasem-hand v_pk_fmac_f16 32 "[RDNA2ISA] 12.7 V_PK_FMAC_F16: packed binary16 fmac with D"
  (rdna-d (logior (ash (ldb (byte 16 0) (ffma :f16 :rne (ldb (byte 16 16) (rdna-s 0))
                                              (ldb (byte 16 16) (rdna-s 1)) (ldb (byte 16 16) (rdna-d))))
                       16)
                  (ldb (byte 16 0) (ffma :f16 :rne (ldb (byte 16 0) (rdna-s 0))
                                         (ldb (byte 16 0) (rdna-s 1)) (ldb (byte 16 0) (rdna-d)))))))

;; ---- VOP1 hand semantics ----
(defrdnasem-hand v_ceil_f32 32 "[RDNA2ISA] 12.8 V_CEIL_F32: round toward +infinity"
  (rdna-d (fround-int :f32 :rup (rdna-s 0))))

(defrdnasem-hand v_ceil_f16 16 "[RDNA2ISA] 12.8 V_CEIL_F16: binary16 round toward +infinity"
  (rdna-d (fround-int :f16 :rup (ldb (byte 16 0) (rdna-s 0)))))

(defrdnasem-hand v_ceil_f64 64 "[RDNA2ISA] 12.8 V_CEIL_F64: binary64 round toward +infinity"
  (rdna-d (fround-int :f64 :rup (rdna-s 0))))

(defrdnasem-hand v_floor_f16 16 "[RDNA2ISA] 12.8 V_FLOOR_F16: binary16 round toward -infinity"
  (rdna-d (fround-int :f16 :rdn (ldb (byte 16 0) (rdna-s 0)))))

(defrdnasem-hand v_floor_f64 64 "[RDNA2ISA] 12.8 V_FLOOR_F64: binary64 round toward -infinity"
  (rdna-d (fround-int :f64 :rdn (rdna-s 0))))

(defrdnasem-hand v_rndne_f16 16 "[RDNA2ISA] 12.8 V_RNDNE_F16: binary16 round to nearest even"
  (rdna-d (fround-int :f16 :rne (ldb (byte 16 0) (rdna-s 0)))))

(defrdnasem-hand v_rndne_f64 64 "[RDNA2ISA] 12.8 V_RNDNE_F64: binary64 round to nearest even"
  (rdna-d (fround-int :f64 :rne (rdna-s 0))))

;; The input is in turns, and the guide's examples want whole turns exact (sin of the largest finite value is 0, cos(0.25) is
;; 0): what is left of the nearest whole turn, which binary32 has exactly, is folded to within a quarter of 0 before PI
;; comes in. A card gave exactly +0 at each half turn it was asked (tests/isa/rdna/halfcard.lisp)
(defrdnasem-hand v_sin_f16 16 "[RDNA2ISA] 12.8 V_SIN_F16: sin(S0.f16 * 2 * PI)"
  (rdna-d (let ((x (fcvt :f32 :f16 :rne (ldb (byte 16 0) (rdna-s 0)))))
            (let ((r (if (fzero-p :f32 x) x (fsub :f32 :rne x (fround-int :f32 :rne x)))))
              (let ((q (if (/= (flt :f32 (fconst :f32 0.25) (fabs :f32 r)) 0)
                           (fsub :f32 :rne (if (/= (flt :f32 r 0) 0) (fconst :f32 -0.5) (fconst :f32 0.5)) r)
                           r)))
                (fcvt :f16 :f32 :rne (fsin :f32 (fmul :f32 :rne q (fconst :f32 6.2831855)))))))))

(defrdnasem-hand v_cos_f16 16 "[RDNA2ISA] 12.8 V_COS_F16: cos(S0.f16 * 2 * PI), the sine of a quarter turn less"
  (rdna-d (let ((x (fcvt :f32 :f16 :rne (ldb (byte 16 0) (rdna-s 0)))))
            (let ((r (fsub :f32 :rne x (fround-int :f32 :rne x))))
              (fcvt :f16 :f32 :rne (fsin :f32 (fmul :f32 :rne (fsub :f32 :rne (fconst :f32 0.25) (fabs :f32 r))
                                                    (fconst :f32 6.2831855))))))))

(defrdnasem-hand v_bfrev_b32 32 "[RDNA2ISA] 12.8 V_BFREV_B32: reverse 32 bits"
  (rdna-d (bitrev 32 (rdna-s 0))))

(defrdnasem-hand v_ffbh_u32 32 "[RDNA2ISA] 12.8 V_FFBH_U32: count leading 0 bits, -1 if 0"
  (rdna-d (if (= (rdna-s 0) 0) #xFFFFFFFF (clz 32 (rdna-s 0)))))

(defrdnasem-hand v_clz_i32_u32 32 "[AMDMRISA] RDNA 3/4 rename of V_FFBH_U32"
  (rdna-d (if (= (rdna-s 0) 0) #xFFFFFFFF (clz 32 (rdna-s 0)))))

(defrdnasem-hand v_ffbl_b32 32 "[RDNA2ISA] 12.8 V_FFBL_B32: find first 1 bit from LSB, -1 if 0"
  (rdna-d (if (= (rdna-s 0) 0) #xFFFFFFFF (ctz 32 (rdna-s 0)))))

(defrdnasem-hand v_ctz_i32_b32 32 "[AMDMRISA] RDNA 3/4 rename of V_FFBL_B32"
  (rdna-d (if (= (rdna-s 0) 0) #xFFFFFFFF (ctz 32 (rdna-s 0)))))

(defrdnasem-hand v_ffbh_i32 32 "[RDNA2ISA] 12.8 V_FFBH_I32: the leading bits equal to the sign, itself counted; -1 if all are"
  (rdna-d (if (or (= (rdna-s 0) 0) (= (rdna-s 0) #xFFFFFFFF)) #xFFFFFFFF (+ 1 (cls 32 (rdna-s 0))))))

(defrdnasem-hand v_cls_i32 32 "[AMDMRISA] RDNA 3/4 rename of V_FFBH_I32"
  (rdna-d (if (or (= (rdna-s 0) 0) (= (rdna-s 0) #xFFFFFFFF)) #xFFFFFFFF (cls 32 (rdna-s 0)))))

(defrdnasem-hand v_cvt_f16_u16 16 "[RDNA2ISA] 12.8 V_CVT_F16_U16: uint16 -> binary16"
  (rdna-d (int-to-f :f16 :rne (ldb (byte 16 0) (rdna-s 0)))))

(defrdnasem-hand v_cvt_f16_i16 16 "[RDNA2ISA] 12.8 V_CVT_F16_I16: int16 -> binary16"
  (rdna-d (int-to-f :f16 :rne (sext 16 (ldb (byte 16 0) (rdna-s 0))))))

(defrdnasem-hand v_cvt_u16_f16 16 "[RDNA2ISA] 12.8 V_CVT_U16_F16: binary16 -> uint16 (rtz, saturating)"
  (rdna-d (fcvt-to-int :f16 :rtz (ldb (byte 16 0) (rdna-s 0)) 0 65535)))

(defrdnasem-hand v_cvt_i16_f16 16 "[RDNA2ISA] 12.8 V_CVT_I16_F16: binary16 -> int16 (rtz, saturating)"
  (rdna-d (wrap 16 (fcvt-to-int :f16 :rtz (ldb (byte 16 0) (rdna-s 0)) -32768 32767))))

(defrdnasem-hand v_cvt_i32_i16 32 "[AMDMRISA] RDNA 3/4 V_CVT_I32_I16: sign-extend i16 to i32"
  (rdna-d (wrap 32 (sext 16 (ldb (byte 16 0) (rdna-s 0))))))

(defrdnasem-hand v_cvt_u32_u16 32 "[AMDMRISA] RDNA 3/4 V_CVT_U32_U16: zero-extend u16 to u32"
  (rdna-d (ldb (byte 16 0) (rdna-s 0))))

(defrdnasem-hand v_cvt_floor_i32_f32 32 "[AMDMRISA] RDNA 3/4 rename of V_CVT_FLR_I32_F32"
  (rdna-d (let ((x (rdna-s 0)))
            (if (/= (funord :f32 x x) 0)
                (wrap 32 (+ #x7FFFFFFF (ash x -31)))
                (wrap 32 (fcvt-to-int :f32 :rtz (fround-int :f32 :rdn x) #x-80000000 #x7FFFFFFF))))))

(defrdnasem-hand v_cvt_nearest_i32_f32 32 "[AMDMRISA] RDNA 3/4 rename of V_CVT_RPI_I32_F32"
  (rdna-d (let ((x (rdna-s 0)))
            (if (/= (funord :f32 x x) 0)
                (wrap 32 (+ #x7FFFFFFF (ash x -31)))
                (let ((r (fround-int :f32 :rdn x)))
                  (let ((i (wrap 32 (fcvt-to-int :f32 :rtz r #x-80000000 #x7FFFFFFF))))
                    (if (/= (fle :f32 (fconst :f32 0.5) (fsub :f32 :rne x r)) 0) (wrap 32 (+ i 1)) i)))))))

;; The product has 27 bits: rounded in binary32 and then to an integer, B801h gave -16400 where a card gives -16399
;; (rdna_half_gpu). 1.5 * 2^23 added in the same step has the last place at 1, so that this one rounding is the integer's.
(defrdnasem-hand v_cvt_norm_i16_f16 16 "[RDNA2ISA] 12.8 V_CVT_NORM_I16_F16: binary16 -> snorm16"
  (rdna-d (wrap 16 (fcvt-to-int :f32 :rne (fsub :f32 :rne (ffma :f32 :rne (fcvt :f32 :f16 :rne (ldb (byte 16 0) (rdna-s 0)))
                                                                (fconst :f32 32767.0) (fconst :f32 12582912.0))
                                                (fconst :f32 12582912.0))
                                -32767 32767))))

(defrdnasem-hand v_cvt_norm_u16_f16 16 "[RDNA2ISA] 12.8 V_CVT_NORM_U16_F16: binary16 -> unorm16"
  (rdna-d (fcvt-to-int :f32 :rne (fsub :f32 :rne (ffma :f32 :rne (fcvt :f32 :f16 :rne (ldb (byte 16 0) (rdna-s 0)))
                                                       (fconst :f32 65535.0) (fconst :f32 12582912.0))
                                       (fconst :f32 12582912.0))
                       0 65535)))

;; What a card gave and the guide's line leaves open (tests/isa/rdna/floatcard.lisp): the sum with 0.5 is exact, so its
;; floor is too; a NaN gives the end of the range of its sign, as gfx7's guide has it (an exponent over 30 saturates).
(defrdnasem-hand v_cvt_rpi_i32_f32 32 "[RDNA1ISA] 12.8 V_CVT_RPI_I32_F32: floor(S0.f + 0.5)"
  (rdna-d (let ((x (rdna-s 0)))
            (if (/= (funord :f32 x x) 0)
                (wrap 32 (+ #x7FFFFFFF (ash x -31)))
                (let ((r (fround-int :f32 :rdn x)))
                  (let ((i (wrap 32 (fcvt-to-int :f32 :rtz r #x-80000000 #x7FFFFFFF))))
                    (if (/= (fle :f32 (fconst :f32 0.5) (fsub :f32 :rne x r)) 0) (wrap 32 (+ i 1)) i)))))))
(defrdnasem-hand v_cvt_flr_i32_f32 32 "[RDNA1ISA] 12.8 V_CVT_FLR_I32_F32: floor(S0.f)"
  (rdna-d (let ((x (rdna-s 0)))
            (if (/= (funord :f32 x x) 0)
                (wrap 32 (+ #x7FFFFFFF (ash x -31)))
                (wrap 32 (fcvt-to-int :f32 :rtz (fround-int :f32 :rdn x) #x-80000000 #x7FFFFFFF))))))
;; The guides say "alternate rules" and that it reads three inputs. The rules are the LIT instruction's: no light, the
;; least number, for a power that is no number or -infinity and for a term that is not above 0. A card gave them.
(defrdnasem-hand v_mullit_f32 32 "[RDNA1ISA] 12.12 V_MULLIT_F32"
  (rdna-d (let ((b (rdna-s 1)) (c (rdna-s 2)))
            (cond ((/= (logior (funord :f32 b c) (fle :f32 b #xFF7FFFFF) (fle :f32 c 0)) 0) #xFF7FFFFF)
                  ((/= (logior (feq :f32 (rdna-s 0) 0) (feq :f32 b 0)) 0) 0)
                  (t (fmul :f32 :rne (rdna-s 0) b))))))
(defrdnasem-hand v_fract_f32 32 "[RDNA1ISA] 12.8 V_FRACT_F32, below 1 as V_FRACT_F16"
  (rdna-d (let ((x (rdna-s 0)))
            (let ((r (fsub :f32 :rne x (fround-int :f32 :rdn x))))
              (if (= r #x3F800000) #x3F7FFFFF r)))))

;; The guide's functions in binary32 and one rounding: the generated bodies name them without a width.
(defrdnasem-hand v_exp_f16 16 "[RDNA2ISA] 12.8 V_EXP_F16: 2 ^ S0.f16"
  (rdna-d (fcvt :f16 :f32 :rne (fexp2 :f32 (fcvt :f32 :f16 :rne (ldb (byte 16 0) (rdna-s 0)))))))
(defrdnasem-hand v_log_f16 16 "[RDNA2ISA] 12.8 V_LOG_F16: log2(S0.f16)"
  (rdna-d (fcvt :f16 :f32 :rne (flog2 :f32 (fcvt :f32 :f16 :rne (ldb (byte 16 0) (rdna-s 0)))))))
;; 2 ^ -42 takes the largest number to 0 and 2 ^ 42 the smallest to infinity, so S1 is held between them, as S1 + 8000h,
;; which is not negative; less 7F81h that is the exponent's field. The product is exact, the rounding one.
(defrdnasem-hand v_ldexp_f16 16 "[RDNA2ISA] 12.7 V_LDEXP_F16: S0.f16 * 2 ^ S1.i16"
  (rdna-d (fcvt :f16 :f32 :rne (fmul :f32 :rne (fcvt :f32 :f16 :rne (ldb (byte 16 0) (rdna-s 0)))
                                     (wrap 32 (ash (- (max #x7FD6 (min #x802A (logxor #x8000 (ldb (byte 16 0) (rdna-s 1))))) #x7F81)
                                                   23))))))

;; One rounding to binary16, as V_RCP_F16 has: the root's own would come before the quotient's.
(defrdnasem-hand v_rsq_f16 16 "[RDNA2ISA] 12.8 V_RSQ_F16: 1 / sqrt(S0.f16)"
  (rdna-d (fcvt :f16 :f32 :rne (fdiv :f32 :rne (fconst :f32 1.0) (fsqrt :f32 :rne (fcvt :f32 :f16 :rne (ldb (byte 16 0) (rdna-s 0))))))))

;; The guide has D = S0 - floor(S0) alone, which rounds to 1 for a small negative number; a card gives the largest number
;; below 1 (rdna_half_gpu), as LLVM's own pattern for it does.
(defrdnasem-hand v_fract_f16 16 "[RDNA2ISA] 12.8 V_FRACT_F16, below 1"
  (rdna-d (let ((x (ldb (byte 16 0) (rdna-s 0))))
            (let ((r (fsub :f16 :rne x (fround-int :f16 :rdn x))))
              (if (= r #x3C00) #x3BFF r)))))

(defrdnasem-hand v_cvt_off_f32_i4 32 "[RDNA2ISA] 12.8 V_CVT_OFF_F32_I4: 4-bit signed offset / 16.0"
  (rdna-d (fmul :f32 :rne (int-to-f :f32 :rne (sext 4 (ldb (byte 4 0) (rdna-s 0)))) (fconst :f32 0.0625))))

(defrdnasem-hand v_frexp_exp_i32_f32 32 "[RDNA2ISA] 12.8 V_FREXP_EXP_I32_F32: binary32 frexp exponent"
  (rdna-d (rdna-frexp-exp :f32 (rdna-s 0) 0 32)))

(defrdnasem-hand v_frexp_mant_f32 32 "[RDNA2ISA] 12.8 V_FREXP_MANT_F32: binary32 frexp mantissa"
  (rdna-d (rdna-frexp-mant :f32 (rdna-s 0) 24 0)))

(defrdnasem-hand v_frexp_exp_i32_f64 64 "[RDNA2ISA] 12.8 V_FREXP_EXP_I32_F64: binary64 frexp exponent"
  (rdna-d (rdna-frexp-exp :f64 (rdna-s 0) 0 32)))

(defrdnasem-hand v_frexp_mant_f64 64 "[RDNA2ISA] 12.8 V_FREXP_MANT_F64: binary64 frexp mantissa"
  (rdna-d (rdna-frexp-mant :f64 (rdna-s 0) 53 0)))

(defrdnasem-hand v_frexp_exp_i16_f16 16 "[RDNA2ISA] 12.8 V_FREXP_EXP_I16_F16: binary16 frexp exponent"
  (rdna-d (rdna-frexp-exp :f16 (ldb (byte 16 0) (rdna-s 0)) 0 16)))

(defrdnasem-hand v_frexp_mant_f16 16 "[RDNA2ISA] 12.8 V_FREXP_MANT_F16: binary16 frexp mantissa"
  (rdna-d (rdna-frexp-mant :f16 (ldb (byte 16 0) (rdna-s 0)) 11 0)))

(defrdnasem-hand v_mov_b16 16 "[AMDMRISA] RDNA 3/4 V_MOV_B16: copy low 16 bits"
  (rdna-d (ldb (byte 16 0) (rdna-s 0))))

(defrdnasem-hand v_not_b16 16 "[AMDMRISA] RDNA 3/4 V_NOT_B16: bitwise NOT of low 16 bits"
  (rdna-d (wrap 16 (lognot (ldb (byte 16 0) (rdna-s 0))))))

(defrdnasem-hand v_sat_pk_u8_i16 32 "[RDNA2ISA] 12.8 V_SAT_PK_U8_I16: saturate two i16s to [0,255] and pack"
  (rdna-d (logior (ash (satu 8 (sext 16 (ldb (byte 16 16) (rdna-s 0)))) 8)
                  (satu 8 (sext 16 (ldb (byte 16 0) (rdna-s 0)))))))

(defrdnasem-hand v_nop 32 "[RDNA2ISA] 12.8 V_NOP: no operation"
  nil)

;; ---- VOPC hand semantics (completes 100% of VOPC) ----
(defrdnasem-hand v_cmp_class_f32 32 "[RDNA2ISA] 12.9 V_CMP_CLASS_F32: IEEE binary32 classification"
  (rdna-d (rdna-ieee-class :f32 (rdna-s 0) (rdna-s 1))))

(defrdnasem-hand v_cmpx_class_f32 32 "[RDNA2ISA] 12.9 V_CMPX_CLASS_F32: IEEE binary32 classification -> EXEC"
  (rdna-set-exec (rdna-ieee-class :f32 (rdna-s 0) (rdna-s 1))))

(defrdnasem-hand v_cmp_class_f64 64 "[RDNA2ISA] 12.9 V_CMP_CLASS_F64: IEEE binary64 classification"
  (rdna-d (rdna-ieee-class :f64 (rdna-s 0) (rdna-s 1))))

(defrdnasem-hand v_cmpx_class_f64 64 "[RDNA2ISA] 12.9 V_CMPX_CLASS_F64: IEEE binary64 classification -> EXEC"
  (rdna-set-exec (rdna-ieee-class :f64 (rdna-s 0) (rdna-s 1))))

(defrdnasem-hand v_cmp_class_f16 16 "[RDNA2ISA] 12.9 V_CMP_CLASS_F16: IEEE binary16 classification"
  (rdna-d (rdna-ieee-class :f16 (ldb (byte 16 0) (rdna-s 0)) (rdna-s 1))))

(defrdnasem-hand v_cmpx_class_f16 16 "[RDNA2ISA] 12.9 V_CMPX_CLASS_F16: IEEE binary16 classification -> EXEC"
  (rdna-set-exec (rdna-ieee-class :f16 (ldb (byte 16 0) (rdna-s 0)) (rdna-s 1))))

(defrdnasem-hand v_cmp_t_f32 32 "[AMDMRISA] RDNA 3/4 rename of V_CMP_TRU_F32"
  (rdna-d (fconst :f32 1.0)))

(defrdnasem-hand v_cmp_t_f64 64 "[AMDMRISA] RDNA 3/4 rename of V_CMP_TRU_F64"
  (rdna-d 1))

(defrdnasem-hand v_cmp_t_f16 16 "[AMDMRISA] RDNA 3/4 rename of V_CMP_TRU_F16"
  (rdna-d 1))

(defrdnasem-hand v_cmpx_t_f32 32 "[AMDMRISA] RDNA 3/4 rename of V_CMPX_TRU_F32"
  (rdna-set-exec 1))

(defrdnasem-hand v_cmpx_t_f64 64 "[AMDMRISA] RDNA 3/4 rename of V_CMPX_TRU_F64"
  (rdna-set-exec 1))

(defrdnasem-hand v_cmpx_t_f16 16 "[AMDMRISA] RDNA 3/4 rename of V_CMPX_TRU_F16"
  (rdna-set-exec 1))

;; ---- VOP3A hand semantics ----
(defrdnasem-hand v_min_f64 64 "[RDNA2ISA] 12.12 V_MIN_F64: binary64 minNum"
  (rdna-d (fminnum :f64 (rdna-s 0) (rdna-s 1))))

(defrdnasem-hand v_max_f64 64 "[RDNA2ISA] 12.12 V_MAX_F64: binary64 maxNum"
  (rdna-d (fmaxnum :f64 (rdna-s 0) (rdna-s 1))))

(defrdnasem-hand v_min3_f32 32 "[RDNA2ISA] 12.12 V_MIN3_F32: minNum(S0, S1, S2)"
  (rdna-d (fminnum :f32 (fminnum :f32 (rdna-s 0) (rdna-s 1)) (rdna-s 2))))

(defrdnasem-hand v_max3_f32 32 "[RDNA2ISA] 12.12 V_MAX3_F32: maxNum(S0, S1, S2)"
  (rdna-d (fmaxnum :f32 (fmaxnum :f32 (rdna-s 0) (rdna-s 1)) (rdna-s 2))))

(defrdnasem-hand v_min3_f16 16 "[RDNA2ISA] 12.12 V_MIN3_F16: binary16 minNum(S0, S1, S2)"
  (rdna-d (fminnum :f16 (fminnum :f16 (ldb (byte 16 0) (rdna-s 0)) (ldb (byte 16 0) (rdna-s 1)))
                   (ldb (byte 16 0) (rdna-s 2)))))

(defrdnasem-hand v_max3_f16 16 "[RDNA2ISA] 12.12 V_MAX3_F16: binary16 maxNum(S0, S1, S2)"
  (rdna-d (fmaxnum :f16 (fmaxnum :f16 (ldb (byte 16 0) (rdna-s 0)) (ldb (byte 16 0) (rdna-s 1)))
                   (ldb (byte 16 0) (rdna-s 2)))))

(defrdnasem-hand v_med3_f16 16 "[RDNA2ISA] 12.12 V_MED3_F16: binary16 median of 3"
  (rdna-d (let ((a (ldb (byte 16 0) (rdna-s 0))) (b (ldb (byte 16 0) (rdna-s 1))) (c (ldb (byte 16 0) (rdna-s 2))))
            (if (/= (logior (funord :f16 a a) (funord :f16 b b) (funord :f16 c c)) 0)
                (fminnum :f16 (fminnum :f16 a b) c)
                (fmaxnum :f16 (fminnum :f16 a b) (fminnum :f16 (fmaxnum :f16 a b) c))))))

(defrdnasem-hand v_min3_i32 32 "[RDNA2ISA] 12.12 V_MIN3_I32: signed 32-bit min of 3"
  (rdna-d (wrap 32 (min (sext 32 (rdna-s 0)) (min (sext 32 (rdna-s 1)) (sext 32 (rdna-s 2)))))))

(defrdnasem-hand v_max3_i32 32 "[RDNA2ISA] 12.12 V_MAX3_I32: signed 32-bit max of 3"
  (rdna-d (wrap 32 (max (sext 32 (rdna-s 0)) (max (sext 32 (rdna-s 1)) (sext 32 (rdna-s 2)))))))

(defrdnasem-hand v_min3_u32 32 "[RDNA2ISA] 12.12 V_MIN3_U32: unsigned 32-bit min of 3"
  (rdna-d (min (rdna-s 0) (min (rdna-s 1) (rdna-s 2)))))

(defrdnasem-hand v_max3_u32 32 "[RDNA2ISA] 12.12 V_MAX3_U32: unsigned 32-bit max of 3"
  (rdna-d (max (rdna-s 0) (max (rdna-s 1) (rdna-s 2)))))

(defrdnasem-hand v_med3_i32 32 "[RDNA2ISA] 12.12 V_MED3_I32: signed 32-bit median of 3"
  (rdna-d (let ((a (sext 32 (rdna-s 0))) (b (sext 32 (rdna-s 1))) (c (sext 32 (rdna-s 2))))
            (wrap 32 (max (min a b) (min (max a b) c))))))

(defrdnasem-hand v_med3_u32 32 "[RDNA2ISA] 12.12 V_MED3_U32: unsigned 32-bit median of 3"
  (rdna-d (let ((a (rdna-s 0)) (b (rdna-s 1)) (c (rdna-s 2)))
            (max (min a b) (min (max a b) c)))))

(defrdnasem-hand v_min3_i16 16 "[RDNA2ISA] 12.12 V_MIN3_I16: signed 16-bit min of 3"
  (rdna-d (wrap 16 (min (sext 16 (ldb (byte 16 0) (rdna-s 0)))
                        (min (sext 16 (ldb (byte 16 0) (rdna-s 1))) (sext 16 (ldb (byte 16 0) (rdna-s 2))))))))

(defrdnasem-hand v_max3_i16 16 "[RDNA2ISA] 12.12 V_MAX3_I16: signed 16-bit max of 3"
  (rdna-d (wrap 16 (max (sext 16 (ldb (byte 16 0) (rdna-s 0)))
                        (max (sext 16 (ldb (byte 16 0) (rdna-s 1))) (sext 16 (ldb (byte 16 0) (rdna-s 2))))))))

(defrdnasem-hand v_min3_u16 16 "[RDNA2ISA] 12.12 V_MIN3_U16: unsigned 16-bit min of 3"
  (rdna-d (min (ldb (byte 16 0) (rdna-s 0)) (min (ldb (byte 16 0) (rdna-s 1)) (ldb (byte 16 0) (rdna-s 2))))))

(defrdnasem-hand v_max3_u16 16 "[RDNA2ISA] 12.12 V_MAX3_U16: unsigned 16-bit max of 3"
  (rdna-d (max (ldb (byte 16 0) (rdna-s 0)) (max (ldb (byte 16 0) (rdna-s 1)) (ldb (byte 16 0) (rdna-s 2))))))

(defrdnasem-hand v_med3_i16 16 "[RDNA2ISA] 12.12 V_MED3_I16: signed 16-bit median of 3"
  (rdna-d (let ((a (sext 16 (ldb (byte 16 0) (rdna-s 0))))
                (b (sext 16 (ldb (byte 16 0) (rdna-s 1))))
                (c (sext 16 (ldb (byte 16 0) (rdna-s 2)))))
            (wrap 16 (max (min a b) (min (max a b) c))))))

(defrdnasem-hand v_med3_u16 16 "[RDNA2ISA] 12.12 V_MED3_U16: unsigned 16-bit median of 3"
  (rdna-d (let ((a (ldb (byte 16 0) (rdna-s 0))) (b (ldb (byte 16 0) (rdna-s 1))) (c (ldb (byte 16 0) (rdna-s 2))))
            (max (min a b) (min (max a b) c)))))

(defrdnasem-hand v_minmax_f32 32 "[AMDMRISA] RDNA 3/4 V_MINMAX_F32: maxNum(minNum(S0, S1), S2)"
  (rdna-d (fmaxnum :f32 (fminnum :f32 (rdna-s 0) (rdna-s 1)) (rdna-s 2))))

(defrdnasem-hand v_maxmin_f32 32 "[AMDMRISA] RDNA 3/4 V_MAXMIN_F32: minNum(maxNum(S0, S1), S2)"
  (rdna-d (fminnum :f32 (fmaxnum :f32 (rdna-s 0) (rdna-s 1)) (rdna-s 2))))

(defrdnasem-hand v_minmax_f16 16 "[AMDMRISA] RDNA 3/4 V_MINMAX_F16: binary16 maxNum(minNum(S0, S1), S2)"
  (rdna-d (fmaxnum :f16 (fminnum :f16 (ldb (byte 16 0) (rdna-s 0)) (ldb (byte 16 0) (rdna-s 1)))
                   (ldb (byte 16 0) (rdna-s 2)))))

(defrdnasem-hand v_maxmin_f16 16 "[AMDMRISA] RDNA 3/4 V_MAXMIN_F16: binary16 minNum(maxNum(S0, S1), S2)"
  (rdna-d (fminnum :f16 (fmaxnum :f16 (ldb (byte 16 0) (rdna-s 0)) (ldb (byte 16 0) (rdna-s 1)))
                   (ldb (byte 16 0) (rdna-s 2)))))

(defrdnasem-hand v_minmax_i32 32 "[AMDMRISA] RDNA 3/4 V_MINMAX_I32: max(min(S0, S1), S2)"
  (rdna-d (wrap 32 (max (min (sext 32 (rdna-s 0)) (sext 32 (rdna-s 1))) (sext 32 (rdna-s 2))))))

(defrdnasem-hand v_maxmin_i32 32 "[AMDMRISA] RDNA 3/4 V_MAXMIN_I32: min(max(S0, S1), S2)"
  (rdna-d (wrap 32 (min (max (sext 32 (rdna-s 0)) (sext 32 (rdna-s 1))) (sext 32 (rdna-s 2))))))

(defrdnasem-hand v_minmax_u32 32 "[AMDMRISA] RDNA 3/4 V_MINMAX_U32: max(min(S0, S1), S2)"
  (rdna-d (max (min (rdna-s 0) (rdna-s 1)) (rdna-s 2))))

(defrdnasem-hand v_maxmin_u32 32 "[AMDMRISA] RDNA 3/4 V_MAXMIN_U32: min(max(S0, S1), S2)"
  (rdna-d (min (max (rdna-s 0) (rdna-s 1)) (rdna-s 2))))

(defrdnasem-hand v_bcnt_u32_b32 32 "[RDNA2ISA] 12.12 V_BCNT_U32_B32: popcnt(S0) + S1"
  (rdna-d (wrap 32 (+ (popcnt 32 (rdna-s 0)) (rdna-s 1)))))

(defrdnasem-hand v_sad_u32 32 "[RDNA2ISA] 12.12 V_SAD_U32: |S0 - S1| + S2 (unsigned)"
  (rdna-d (wrap 32 (+ (absdiff 32 (rdna-s 0) (rdna-s 1) :unsigned) (rdna-s 2)))))

(defrdnasem-hand v_sad_u8 32 "[RDNA2ISA] 12.12 V_SAD_U8: sum of 4 unsigned byte |S0_i - S1_i| + S2"
  (rdna-d (wrap 32 (+ (absdiff 8 (ldb (byte 8 0) (rdna-s 0)) (ldb (byte 8 0) (rdna-s 1)) :unsigned)
                      (absdiff 8 (ldb (byte 8 8) (rdna-s 0)) (ldb (byte 8 8) (rdna-s 1)) :unsigned)
                      (absdiff 8 (ldb (byte 8 16) (rdna-s 0)) (ldb (byte 8 16) (rdna-s 1)) :unsigned)
                      (absdiff 8 (ldb (byte 8 24) (rdna-s 0)) (ldb (byte 8 24) (rdna-s 1)) :unsigned)
                      (rdna-s 2)))))

(defrdnasem-hand v_sad_hi_u8 32 "[RDNA2ISA] 12.12 V_SAD_HI_U8: (sum of 4 byte |S0_i - S1_i| << 16) + S2"
  (rdna-d (wrap 32 (+ (ash (+ (absdiff 8 (ldb (byte 8 0) (rdna-s 0)) (ldb (byte 8 0) (rdna-s 1)) :unsigned)
                              (absdiff 8 (ldb (byte 8 8) (rdna-s 0)) (ldb (byte 8 8) (rdna-s 1)) :unsigned)
                              (absdiff 8 (ldb (byte 8 16) (rdna-s 0)) (ldb (byte 8 16) (rdna-s 1)) :unsigned)
                              (absdiff 8 (ldb (byte 8 24) (rdna-s 0)) (ldb (byte 8 24) (rdna-s 1)) :unsigned))
                           16)
                      (rdna-s 2)))))

(defrdnasem-hand v_sad_u16 32 "[RDNA2ISA] 12.12 V_SAD_U16: sum of 2 unsigned short |S0_i - S1_i| + S2"
  (rdna-d (wrap 32 (+ (absdiff 16 (ldb (byte 16 0) (rdna-s 0)) (ldb (byte 16 0) (rdna-s 1)) :unsigned)
                      (absdiff 16 (ldb (byte 16 16) (rdna-s 0)) (ldb (byte 16 16) (rdna-s 1)) :unsigned)
                      (rdna-s 2)))))

(defrdnasem-hand v_msad_u8 32 "[RDNA2ISA] 12.12 V_MSAD_U8: masked 4-byte SAD (skip where S1_i == 0) + S2"
  (rdna-d (wrap 32 (+ (if (= (ldb (byte 8 0) (rdna-s 1)) 0) 0
                          (absdiff 8 (ldb (byte 8 0) (rdna-s 0)) (ldb (byte 8 0) (rdna-s 1)) :unsigned))
                      (if (= (ldb (byte 8 8) (rdna-s 1)) 0) 0
                          (absdiff 8 (ldb (byte 8 8) (rdna-s 0)) (ldb (byte 8 8) (rdna-s 1)) :unsigned))
                      (if (= (ldb (byte 8 16) (rdna-s 1)) 0) 0
                          (absdiff 8 (ldb (byte 8 16) (rdna-s 0)) (ldb (byte 8 16) (rdna-s 1)) :unsigned))
                      (if (= (ldb (byte 8 24) (rdna-s 1)) 0) 0
                          (absdiff 8 (ldb (byte 8 24) (rdna-s 0)) (ldb (byte 8 24) (rdna-s 1)) :unsigned))
                      (rdna-s 2)))))

(defrdnasem-hand v_lerp_u8 32 "[RDNA2ISA] 12.12 V_LERP_U8: packed 4-byte (S0_i + S1_i + S2_i[0]) >> 1"
  (rdna-d (logior (ldb (byte 8 0) (ash (+ (ldb (byte 8 0) (rdna-s 0)) (ldb (byte 8 0) (rdna-s 1))
                                          (ldb (byte 1 0) (rdna-s 2))) -1))
                  (ash (ldb (byte 8 0) (ash (+ (ldb (byte 8 8) (rdna-s 0)) (ldb (byte 8 8) (rdna-s 1))
                                               (ldb (byte 1 8) (rdna-s 2))) -1)) 8)
                  (ash (ldb (byte 8 0) (ash (+ (ldb (byte 8 16) (rdna-s 0)) (ldb (byte 8 16) (rdna-s 1))
                                               (ldb (byte 1 16) (rdna-s 2))) -1)) 16)
                  (ash (ldb (byte 8 0) (ash (+ (ldb (byte 8 24) (rdna-s 0)) (ldb (byte 8 24) (rdna-s 1))
                                               (ldb (byte 1 24) (rdna-s 2))) -1)) 24))))

(defrdnasem-hand v_perm_b32 32 "[RDNA2ISA] 12.12 V_PERM_B32: byte permute over {S0, S1} by S2"
  (rdna-d (let ((hi (rdna-s 0)) (lo (rdna-s 1)) (sel (rdna-s 2)))
            (logior (let ((k (ldb (byte 8 0) sel)))
                      (cond ((< k 4) (ldb (byte 8 (* 8 k)) lo))
                            ((< k 8) (ldb (byte 8 (* 8 (- k 4))) hi))
                            ((= k 8) (if (logbitp 7 lo) #xFF 0))
                            ((= k 9) (if (logbitp 15 lo) #xFF 0))
                            ((= k 10) (if (logbitp 23 lo) #xFF 0))
                            ((= k 11) (if (logbitp 31 lo) #xFF 0))
                            ((= k 12) 0)
                            (t #xFF)))
                    (ash (let ((k (ldb (byte 8 8) sel)))
                           (cond ((< k 4) (ldb (byte 8 (* 8 k)) lo))
                                 ((< k 8) (ldb (byte 8 (* 8 (- k 4))) hi))
                                 ((= k 8) (if (logbitp 7 lo) #xFF 0))
                                 ((= k 9) (if (logbitp 15 lo) #xFF 0))
                                 ((= k 10) (if (logbitp 23 lo) #xFF 0))
                                 ((= k 11) (if (logbitp 31 lo) #xFF 0))
                                 ((= k 12) 0)
                                 (t #xFF))) 8)
                    (ash (let ((k (ldb (byte 8 16) sel)))
                           (cond ((< k 4) (ldb (byte 8 (* 8 k)) lo))
                                 ((< k 8) (ldb (byte 8 (* 8 (- k 4))) hi))
                                 ((= k 8) (if (logbitp 7 lo) #xFF 0))
                                 ((= k 9) (if (logbitp 15 lo) #xFF 0))
                                 ((= k 10) (if (logbitp 23 lo) #xFF 0))
                                 ((= k 11) (if (logbitp 31 lo) #xFF 0))
                                 ((= k 12) 0)
                                 (t #xFF))) 16)
                    (ash (let ((k (ldb (byte 8 24) sel)))
                           (cond ((< k 4) (ldb (byte 8 (* 8 k)) lo))
                                 ((< k 8) (ldb (byte 8 (* 8 (- k 4))) hi))
                                 ((= k 8) (if (logbitp 7 lo) #xFF 0))
                                 ((= k 9) (if (logbitp 15 lo) #xFF 0))
                                 ((= k 10) (if (logbitp 23 lo) #xFF 0))
                                 ((= k 11) (if (logbitp 31 lo) #xFF 0))
                                 ((= k 12) 0)
                                 (t #xFF))) 24)))))

(defrdnasem-hand v_and_b16 16 "[AMDMRISA] RDNA 3/4 V_AND_B16: bitwise AND of low 16 bits"
  (rdna-d (logand (ldb (byte 16 0) (rdna-s 0)) (ldb (byte 16 0) (rdna-s 1)))))

(defrdnasem-hand v_or_b16 16 "[AMDMRISA] RDNA 3/4 V_OR_B16: bitwise OR of low 16 bits"
  (rdna-d (logior (ldb (byte 16 0) (rdna-s 0)) (ldb (byte 16 0) (rdna-s 1)))))

(defrdnasem-hand v_xor_b16 16 "[AMDMRISA] RDNA 3/4 V_XOR_B16: bitwise XOR of low 16 bits"
  (rdna-d (logxor (ldb (byte 16 0) (rdna-s 0)) (ldb (byte 16 0) (rdna-s 1)))))

(defrdnasem-hand v_cndmask_b16 16 "[AMDMRISA] RDNA 3/4 V_CNDMASK_B16: select low 16 bits by VCC"
  (rdna-d (if (/= (rdna-vcc) 0) (ldb (byte 16 0) (rdna-s 1)) (ldb (byte 16 0) (rdna-s 0)))))

(defrdnasem-hand v_pack_b32_f16 32 "[RDNA2ISA] 12.12 V_PACK_B32_F16: {S1[15:0], S0[15:0]}"
  (rdna-d (logior (ash (ldb (byte 16 0) (rdna-s 1)) 16) (ldb (byte 16 0) (rdna-s 0)))))

(defrdnasem-hand v_cvt_pk_u8_f32 32 "[RDNA2ISA] 12.12 V_CVT_PK_U8_F32: insert f32->u8 into byte S1[1:0] of S2"
  (rdna-d (let ((sh (* 8 (ldb (byte 2 0) (rdna-s 1))))
                (b (fcvt-to-int :f32 :rne (rdna-s 0) 0 255)))
            (logior (logand (rdna-s 2) (wrap 32 (lognot (ash #xFF sh)))) (ash b sh)))))

(defrdnasem-hand v_cvt_pk_u16_u32 32 "[RDNA2ISA] 12.12 V_CVT_PK_U16_U32: pack two clamped u16s from u32"
  (rdna-d (logior (ash (satu 16 (rdna-s 1)) 16) (satu 16 (rdna-s 0)))))

(defrdnasem-hand v_cvt_pk_i16_i32 32 "[RDNA2ISA] 12.12 V_CVT_PK_I16_I32: pack two clamped i16s from i32"
  (rdna-d (logior (ash (wrap 16 (sats 16 (sext 32 (rdna-s 1)))) 16)
                  (wrap 16 (sats 16 (sext 32 (rdna-s 0)))))))

(defrdnasem-hand v_cvt_pk_u16_f32 32 "[RDNA2ISA] 12.12 V_CVT_PK_U16_F32: pack two f32->u16"
  (rdna-d (logior (ash (fcvt-to-int :f32 :rtz (rdna-s 1) 0 65535) 16)
                  (fcvt-to-int :f32 :rtz (rdna-s 0) 0 65535))))

(defrdnasem-hand v_cvt_pk_i16_f32 32 "[RDNA2ISA] 12.12 V_CVT_PK_I16_F32: pack two f32->i16"
  (rdna-d (logior (ash (wrap 16 (fcvt-to-int :f32 :rtz (rdna-s 1) -32768 32767)) 16)
                  (wrap 16 (fcvt-to-int :f32 :rtz (rdna-s 0) -32768 32767)))))

(defrdnasem-hand v_cvt_pknorm_i16_f32 32 "[RDNA2ISA] 12.12 V_CVT_PKNORM_I16_F32: pack two f32->snorm16, each rounded once"
  (rdna-d (logior (ash (wrap 16 (fcvt-to-int :f32 :rne (fsub :f32 :rne (ffma :f32 :rne (rdna-s 1) (fconst :f32 32767.0) (fconst :f32 12582912.0)) (fconst :f32 12582912.0)) -32767 32767)) 16)
                  (wrap 16 (fcvt-to-int :f32 :rne (fsub :f32 :rne (ffma :f32 :rne (rdna-s 0) (fconst :f32 32767.0) (fconst :f32 12582912.0)) (fconst :f32 12582912.0)) -32767 32767)))))

(defrdnasem-hand v_cvt_pknorm_u16_f32 32 "[RDNA2ISA] 12.12 V_CVT_PKNORM_U16_F32: pack two f32->unorm16, each rounded once"
  (rdna-d (logior (ash (fcvt-to-int :f32 :rne (fsub :f32 :rne (ffma :f32 :rne (rdna-s 1) (fconst :f32 65535.0) (fconst :f32 12582912.0)) (fconst :f32 12582912.0)) 0 65535) 16)
                  (fcvt-to-int :f32 :rne (fsub :f32 :rne (ffma :f32 :rne (rdna-s 0) (fconst :f32 65535.0) (fconst :f32 12582912.0)) (fconst :f32 12582912.0)) 0 65535))))

(defrdnasem-hand v_cvt_pknorm_i16_f16 32 "[RDNA2ISA] 12.12 V_CVT_PKNORM_I16_F16: pack two f16->snorm16, each rounded once"
  (rdna-d (logior (ash (wrap 16 (fcvt-to-int :f32 :rne (fsub :f32 :rne (ffma :f32 :rne (fcvt :f32 :f16 :rne (ldb (byte 16 0) (rdna-s 1))) (fconst :f32 32767.0) (fconst :f32 12582912.0)) (fconst :f32 12582912.0)) -32767 32767)) 16)
                  (wrap 16 (fcvt-to-int :f32 :rne (fsub :f32 :rne (ffma :f32 :rne (fcvt :f32 :f16 :rne (ldb (byte 16 0) (rdna-s 0))) (fconst :f32 32767.0) (fconst :f32 12582912.0)) (fconst :f32 12582912.0)) -32767 32767)))))

(defrdnasem-hand v_cvt_pknorm_u16_f16 32 "[RDNA2ISA] 12.12 V_CVT_PKNORM_U16_F16: pack two f16->unorm16, each rounded once"
  (rdna-d (logior (ash (fcvt-to-int :f32 :rne (fsub :f32 :rne (ffma :f32 :rne (fcvt :f32 :f16 :rne (ldb (byte 16 0) (rdna-s 1))) (fconst :f32 65535.0) (fconst :f32 12582912.0)) (fconst :f32 12582912.0)) 0 65535) 16)
                  (fcvt-to-int :f32 :rne (fsub :f32 :rne (ffma :f32 :rne (fcvt :f32 :f16 :rne (ldb (byte 16 0) (rdna-s 0))) (fconst :f32 65535.0) (fconst :f32 12582912.0)) (fconst :f32 12582912.0)) 0 65535))))

(defrdnasem-hand v_cvt_pk_norm_i16_f32 32 "[AMDMRISA] RDNA 3/4 rename of V_CVT_PKNORM_I16_F32"
  (rdna-d (logior (ash (wrap 16 (fcvt-to-int :f32 :rne (fmul :f32 :rne (rdna-s 1) (fconst :f32 32767.0)) -32767 32767)) 16)
                  (wrap 16 (fcvt-to-int :f32 :rne (fmul :f32 :rne (rdna-s 0) (fconst :f32 32767.0)) -32767 32767)))))

(defrdnasem-hand v_cvt_pk_norm_u16_f32 32 "[AMDMRISA] RDNA 3/4 rename of V_CVT_PKNORM_U16_F32"
  (rdna-d (logior (ash (fcvt-to-int :f32 :rne (fmul :f32 :rne (rdna-s 1) (fconst :f32 65535.0)) 0 65535) 16)
                  (fcvt-to-int :f32 :rne (fmul :f32 :rne (rdna-s 0) (fconst :f32 65535.0)) 0 65535))))

(defrdnasem-hand v_cvt_pk_norm_i16_f16 32 "[AMDMRISA] RDNA 3/4 rename of V_CVT_PKNORM_I16_F16"
  (rdna-d (logior (ash (wrap 16 (fcvt-to-int :f32 :rne (fmul :f32 :rne (fcvt :f32 :f16 :rne (ldb (byte 16 0) (rdna-s 1))) (fconst :f32 32767.0)) -32767 32767)) 16)
                  (wrap 16 (fcvt-to-int :f32 :rne (fmul :f32 :rne (fcvt :f32 :f16 :rne (ldb (byte 16 0) (rdna-s 0))) (fconst :f32 32767.0)) -32767 32767)))))

(defrdnasem-hand v_cvt_pk_norm_u16_f16 32 "[AMDMRISA] RDNA 3/4 rename of V_CVT_PKNORM_U16_F16"
  (rdna-d (logior (ash (fcvt-to-int :f32 :rne (fmul :f32 :rne (fcvt :f32 :f16 :rne (ldb (byte 16 0) (rdna-s 1))) (fconst :f32 65535.0)) 0 65535) 16)
                  (fcvt-to-int :f32 :rne (fmul :f32 :rne (fcvt :f32 :f16 :rne (ldb (byte 16 0) (rdna-s 0))) (fconst :f32 65535.0)) 0 65535))))

(defrdnasem-hand v_fma_dx9_zero_f32 32 "[AMDMRISA] RDNA 3/4 rename of V_FMA_LEGACY_F32"
  (rdna-d (fadd :f32 :rne (rdna-mul-dx9 (rdna-s 0) (rdna-s 1)) (rdna-s 2))))

(defrdnasem-hand v_cubeid_f32 32 "[RDNA2ISA] 12.12 V_CUBEID_F32: cubemap face ID (0..5)"
  (rdna-d (let ((ax (fabs :f32 (rdna-s 0))) (ay (fabs :f32 (rdna-s 1))) (az (fabs :f32 (rdna-s 2))))
            (cond ((and (/= (fle :f32 ax az) 0) (/= (fle :f32 ay az) 0))
                   (if (= (flt :f32 (rdna-s 2) 0) 1) (fconst :f32 5.0) (fconst :f32 4.0)))
                  ((/= (fle :f32 ax ay) 0)
                   (if (= (flt :f32 (rdna-s 1) 0) 1) (fconst :f32 3.0) (fconst :f32 2.0)))
                  (t (if (= (flt :f32 (rdna-s 0) 0) 1) (fconst :f32 1.0) (fconst :f32 0.0)))))))

(defrdnasem-hand v_cubema_f32 32 "[RDNA1ISA] 12.12 V_CUBEMA_F32: 2 * the major axis, with its sign"
  (rdna-d (let ((ax (fabs :f32 (rdna-s 0))) (ay (fabs :f32 (rdna-s 1))) (az (fabs :f32 (rdna-s 2))))
            (fmul :f32 :rne (fconst :f32 2.0)
                  (cond ((and (/= (fle :f32 ax az) 0) (/= (fle :f32 ay az) 0)) (rdna-s 2))
                        ((/= (fle :f32 ax ay) 0) (rdna-s 1))
                        (t (rdna-s 0)))))))

(defrdnasem-hand v_cubesc_f32 32 "[RDNA2ISA] 12.12 V_CUBESC_F32: cubemap S coordinate"
  (rdna-d (let ((ax (fabs :f32 (rdna-s 0))) (ay (fabs :f32 (rdna-s 1))) (az (fabs :f32 (rdna-s 2))))
            (cond ((and (/= (fle :f32 ax az) 0) (/= (fle :f32 ay az) 0))
                   (if (= (flt :f32 (rdna-s 2) 0) 1) (fneg :f32 (rdna-s 0)) (rdna-s 0)))
                  ((/= (fle :f32 ax ay) 0) (rdna-s 0))
                  (t (if (= (flt :f32 (rdna-s 0) 0) 1) (rdna-s 2) (fneg :f32 (rdna-s 2))))))))

(defrdnasem-hand v_cubetc_f32 32 "[RDNA2ISA] 12.12 V_CUBETC_F32: cubemap T coordinate"
  (rdna-d (let ((ax (fabs :f32 (rdna-s 0))) (ay (fabs :f32 (rdna-s 1))) (az (fabs :f32 (rdna-s 2))))
            (cond ((and (/= (fle :f32 ax az) 0) (/= (fle :f32 ay az) 0)) (fneg :f32 (rdna-s 1)))
                  ((/= (fle :f32 ax ay) 0)
                   (if (= (flt :f32 (rdna-s 1) 0) 1) (fneg :f32 (rdna-s 2)) (rdna-s 2)))
                  (t (fneg :f32 (rdna-s 1)))))))

(defrdnasem-hand v_div_fmas_f32 32 "[RDNA2ISA] 12.12 V_DIV_FMAS_F32: fma scaled by 2^32 when VCC=1"
  (rdna-d (if (/= (rdna-vcc) 0)
              (ffma-scale :f32 :rne (rdna-s 0) (rdna-s 1) (rdna-s 2) 32)
              (ffma :f32 :rne (rdna-s 0) (rdna-s 1) (rdna-s 2)))))

(defrdnasem-hand v_div_fmas_f64 64 "[RDNA2ISA] 12.12 V_DIV_FMAS_F64: fma scaled by 2^64 when VCC=1"
  (rdna-d (if (/= (rdna-vcc) 0)
              (ffma-scale :f64 :rne (rdna-s 0) (rdna-s 1) (rdna-s 2) 64)
              (ffma :f64 :rne (rdna-s 0) (rdna-s 1) (rdna-s 2)))))

(defrdnasem-hand v_div_fixup_f32 32 "[RDNA2ISA] 12.12 V_DIV_FIXUP_F32: IEEE binary32 division fixup"
  (rdna-d (rdna-div-fixup :f32 (rdna-s 0) (rdna-s 1) (rdna-s 2))))

(defrdnasem-hand v_div_fixup_f64 64 "[RDNA2ISA] 12.12 V_DIV_FIXUP_F64: IEEE binary64 division fixup"
  (rdna-d (rdna-div-fixup :f64 (rdna-s 0) (rdna-s 1) (rdna-s 2))))

(defrdnasem-hand v_div_fixup_f16 16 "[RDNA2ISA] 12.12 V_DIV_FIXUP_F16: IEEE binary16 division fixup"
  (rdna-d (rdna-div-fixup :f16 (ldb (byte 16 0) (rdna-s 0)) (ldb (byte 16 0) (rdna-s 1))
                          (ldb (byte 16 0) (rdna-s 2)))))

(defrdnasem-hand v_dot2_f16_f16 16 "[AMDMRISA] RDNA 3/4 V_DOT2_F16_F16: binary16 dot2 + S2.f16"
  (rdna-d (fadd :f16 :rne
                (fadd :f16 :rne
                      (fmul :f16 :rne (ldb (byte 16 0) (rdna-s 0)) (ldb (byte 16 0) (rdna-s 1)))
                      (fmul :f16 :rne (ldb (byte 16 16) (rdna-s 0)) (ldb (byte 16 16) (rdna-s 1))))
                (ldb (byte 16 0) (rdna-s 2)))))

(defrdnasem-hand v_dot2_bf16_bf16 16 "[AMDMRISA] RDNA 3/4 V_DOT2_BF16_BF16: bf16 dot2 + S2.bf16"
  (rdna-d (ldb (byte 16 16)
               (fadd :f32 :rne
                     (fadd :f32 :rne
                           (fmul :f32 :rne (rdna-bf16-to-f32 (rdna-s 0)) (rdna-bf16-to-f32 (rdna-s 1)))
                           (fmul :f32 :rne (rdna-bf16-to-f32 (ash (rdna-s 0) -16))
                                 (rdna-bf16-to-f32 (ash (rdna-s 1) -16))))
                     (rdna-bf16-to-f32 (rdna-s 2))))))

;; ---- VOP3B hand semantics (completes 100% of VOP3B) ----
(defrdnasem-hand v_mad_u64_u32 64 "[RDNA2ISA] 12.12 V_MAD_U64_U32: D = S0*S1 + S2, VCC = carry out"
  (rdna-d (wrap 64 (+ (* (ldb (byte 32 0) (rdna-s 0)) (ldb (byte 32 0) (rdna-s 1))) (rdna-s 2))))
  (rdna-set-vcc (carry-out 64 (* (ldb (byte 32 0) (rdna-s 0)) (ldb (byte 32 0) (rdna-s 1))) (rdna-s 2))))

(defrdnasem-hand v_mad_i64_i32 64 "[RDNA2ISA] 12.12 V_MAD_I64_I32: {VCC, D} = S0*S1 + S2: VCC is the sum's bit 64"
  (rdna-d (wrap 64 (+ (* (sext 32 (rdna-s 0)) (sext 32 (rdna-s 1))) (sext 64 (rdna-s 2)))))
  (rdna-set-vcc (ldb (byte 1 64) (+ (* (sext 32 (rdna-s 0)) (sext 32 (rdna-s 1))) (sext 64 (rdna-s 2))))))

(defrdnasem-hand v_div_scale_f32 32 "[RDNA2ISA] 12.12 V_DIV_SCALE_F32: pre-division scaling, VCC = scaled"
  (rdna-d (if (and (not (fzero-p :f32 (rdna-s 1))) (not (finf-p :f32 (rdna-s 1))) (not (fnan-p :f32 (rdna-s 1)))
                   (< (funit-exp :f32 (rdna-s 1)) -96))
              (fmul :f32 :rne (rdna-s 0) (fconst :f32 4294967296.0))
              (rdna-s 0)))
  (rdna-set-vcc (b2i (and (not (fzero-p :f32 (rdna-s 1))) (not (finf-p :f32 (rdna-s 1))) (not (fnan-p :f32 (rdna-s 1)))
                          (< (funit-exp :f32 (rdna-s 1)) -96)))))

(defrdnasem-hand v_div_scale_f64 64 "[RDNA2ISA] 12.12 V_DIV_SCALE_F64: pre-division scaling, VCC = scaled"
  (rdna-d (if (and (not (fzero-p :f64 (rdna-s 1))) (not (finf-p :f64 (rdna-s 1))) (not (fnan-p :f64 (rdna-s 1)))
                   (< (funit-exp :f64 (rdna-s 1)) -960))
              (fmul :f64 :rne (rdna-s 0) (fconst :f64 1.8446744073709552d19))
              (rdna-s 0)))
  (rdna-set-vcc (b2i (and (not (fzero-p :f64 (rdna-s 1))) (not (finf-p :f64 (rdna-s 1))) (not (fnan-p :f64 (rdna-s 1)))
                          (< (funit-exp :f64 (rdna-s 1)) -960)))))

;; ---- VOP3P hand semantics (all packed 16-bit, dot products, fma_mix) ----
(defrdnasem-hand v_pk_add_f16 32 "[RDNA2ISA] 12.13 V_PK_ADD_F16: packed binary16 add"
  (rdna-d (logior (ash (ldb (byte 16 0) (fadd :f16 :rne (ldb (byte 16 16) (rdna-s 0)) (ldb (byte 16 16) (rdna-s 1)))) 16)
                  (ldb (byte 16 0) (fadd :f16 :rne (ldb (byte 16 0) (rdna-s 0)) (ldb (byte 16 0) (rdna-s 1)))))))

(defrdnasem-hand v_pk_mul_f16 32 "[RDNA2ISA] 12.13 V_PK_MUL_F16: packed binary16 multiply"
  (rdna-d (logior (ash (ldb (byte 16 0) (fmul :f16 :rne (ldb (byte 16 16) (rdna-s 0)) (ldb (byte 16 16) (rdna-s 1)))) 16)
                  (ldb (byte 16 0) (fmul :f16 :rne (ldb (byte 16 0) (rdna-s 0)) (ldb (byte 16 0) (rdna-s 1)))))))

(defrdnasem-hand v_pk_fma_f16 32 "[RDNA2ISA] 12.13 V_PK_FMA_F16: packed binary16 fused multiply-add"
  (rdna-d (logior (ash (ldb (byte 16 0) (ffma :f16 :rne (ldb (byte 16 16) (rdna-s 0))
                                              (ldb (byte 16 16) (rdna-s 1)) (ldb (byte 16 16) (rdna-s 2)))) 16)
                  (ldb (byte 16 0) (ffma :f16 :rne (ldb (byte 16 0) (rdna-s 0))
                                         (ldb (byte 16 0) (rdna-s 1)) (ldb (byte 16 0) (rdna-s 2)))))))

(defrdnasem-hand v_pk_min_f16 32 "[RDNA2ISA] 12.13 V_PK_MIN_F16: packed binary16 minNum"
  (rdna-d (logior (ash (ldb (byte 16 0) (fminnum :f16 (ldb (byte 16 16) (rdna-s 0)) (ldb (byte 16 16) (rdna-s 1)))) 16)
                  (ldb (byte 16 0) (fminnum :f16 (ldb (byte 16 0) (rdna-s 0)) (ldb (byte 16 0) (rdna-s 1)))))))

(defrdnasem-hand v_pk_max_f16 32 "[RDNA2ISA] 12.13 V_PK_MAX_F16: packed binary16 maxNum"
  (rdna-d (logior (ash (ldb (byte 16 0) (fmaxnum :f16 (ldb (byte 16 16) (rdna-s 0)) (ldb (byte 16 16) (rdna-s 1)))) 16)
                  (ldb (byte 16 0) (fmaxnum :f16 (ldb (byte 16 0) (rdna-s 0)) (ldb (byte 16 0) (rdna-s 1)))))))

(defrdnasem-hand v_pk_add_u16 32 "[RDNA2ISA] 12.13 V_PK_ADD_U16: packed unsigned 16-bit add"
  (rdna-d (logior (ash (wrap 16 (+ (ldb (byte 16 16) (rdna-s 0)) (ldb (byte 16 16) (rdna-s 1)))) 16)
                  (wrap 16 (+ (ldb (byte 16 0) (rdna-s 0)) (ldb (byte 16 0) (rdna-s 1)))))))

(defrdnasem-hand v_pk_sub_u16 32 "[RDNA2ISA] 12.13 V_PK_SUB_U16: packed unsigned 16-bit sub"
  (rdna-d (logior (ash (wrap 16 (- (ldb (byte 16 16) (rdna-s 0)) (ldb (byte 16 16) (rdna-s 1)))) 16)
                  (wrap 16 (- (ldb (byte 16 0) (rdna-s 0)) (ldb (byte 16 0) (rdna-s 1)))))))

(defrdnasem-hand v_pk_mul_lo_u16 32 "[RDNA2ISA] 12.13 V_PK_MUL_LO_U16: packed 16-bit multiply low"
  (rdna-d (logior (ash (wrap 16 (* (ldb (byte 16 16) (rdna-s 0)) (ldb (byte 16 16) (rdna-s 1)))) 16)
                  (wrap 16 (* (ldb (byte 16 0) (rdna-s 0)) (ldb (byte 16 0) (rdna-s 1)))))))

(defrdnasem-hand v_pk_min_u16 32 "[RDNA2ISA] 12.13 V_PK_MIN_U16: packed unsigned 16-bit min"
  (rdna-d (logior (ash (min (ldb (byte 16 16) (rdna-s 0)) (ldb (byte 16 16) (rdna-s 1))) 16)
                  (min (ldb (byte 16 0) (rdna-s 0)) (ldb (byte 16 0) (rdna-s 1))))))

(defrdnasem-hand v_pk_max_u16 32 "[RDNA2ISA] 12.13 V_PK_MAX_U16: packed unsigned 16-bit max"
  (rdna-d (logior (ash (max (ldb (byte 16 16) (rdna-s 0)) (ldb (byte 16 16) (rdna-s 1))) 16)
                  (max (ldb (byte 16 0) (rdna-s 0)) (ldb (byte 16 0) (rdna-s 1))))))

(defrdnasem-hand v_pk_add_i16 32 "[RDNA2ISA] 12.13 V_PK_ADD_I16: packed signed 16-bit add"
  (rdna-d (logior (ash (wrap 16 (+ (ldb (byte 16 16) (rdna-s 0)) (ldb (byte 16 16) (rdna-s 1)))) 16)
                  (wrap 16 (+ (ldb (byte 16 0) (rdna-s 0)) (ldb (byte 16 0) (rdna-s 1)))))))

(defrdnasem-hand v_pk_sub_i16 32 "[RDNA2ISA] 12.13 V_PK_SUB_I16: packed signed 16-bit sub"
  (rdna-d (logior (ash (wrap 16 (- (ldb (byte 16 16) (rdna-s 0)) (ldb (byte 16 16) (rdna-s 1)))) 16)
                  (wrap 16 (- (ldb (byte 16 0) (rdna-s 0)) (ldb (byte 16 0) (rdna-s 1)))))))

(defrdnasem-hand v_pk_min_i16 32 "[RDNA2ISA] 12.13 V_PK_MIN_I16: packed signed 16-bit min"
  (rdna-d (logior (ash (wrap 16 (min (sext 16 (ldb (byte 16 16) (rdna-s 0))) (sext 16 (ldb (byte 16 16) (rdna-s 1))))) 16)
                  (wrap 16 (min (sext 16 (ldb (byte 16 0) (rdna-s 0))) (sext 16 (ldb (byte 16 0) (rdna-s 1))))))))

(defrdnasem-hand v_pk_max_i16 32 "[RDNA2ISA] 12.13 V_PK_MAX_I16: packed signed 16-bit max"
  (rdna-d (logior (ash (wrap 16 (max (sext 16 (ldb (byte 16 16) (rdna-s 0))) (sext 16 (ldb (byte 16 16) (rdna-s 1))))) 16)
                  (wrap 16 (max (sext 16 (ldb (byte 16 0) (rdna-s 0))) (sext 16 (ldb (byte 16 0) (rdna-s 1))))))))

(defrdnasem-hand v_pk_lshlrev_b16 32 "[RDNA2ISA] 12.13 V_PK_LSHLREV_B16: packed 16-bit logical shift left"
  (rdna-d (logior (ash (wrap 16 (ash (ldb (byte 16 16) (rdna-s 1)) (ldb (byte 4 16) (rdna-s 0)))) 16)
                  (wrap 16 (ash (ldb (byte 16 0) (rdna-s 1)) (ldb (byte 4 0) (rdna-s 0)))))))

(defrdnasem-hand v_pk_lshrrev_b16 32 "[RDNA2ISA] 12.13 V_PK_LSHRREV_B16: packed 16-bit logical shift right"
  (rdna-d (logior (ash (ash (ldb (byte 16 16) (rdna-s 1)) (- (ldb (byte 4 16) (rdna-s 0)))) 16)
                  (ash (ldb (byte 16 0) (rdna-s 1)) (- (ldb (byte 4 0) (rdna-s 0)))))))

(defrdnasem-hand v_pk_ashrrev_i16 32 "[RDNA2ISA] 12.13 V_PK_ASHRREV_I16: packed 16-bit arithmetic shift right"
  (rdna-d (logior (ash (wrap 16 (ash (sext 16 (ldb (byte 16 16) (rdna-s 1))) (- (ldb (byte 4 16) (rdna-s 0))))) 16)
                  (wrap 16 (ash (sext 16 (ldb (byte 16 0) (rdna-s 1))) (- (ldb (byte 4 0) (rdna-s 0))))))))

(defrdnasem-hand v_pk_mad_i16 32 "[RDNA2ISA] 12.13 V_PK_MAD_I16: packed signed 16-bit multiply-add"
  (rdna-d (logior (ash (wrap 16 (+ (* (sext 16 (ldb (byte 16 16) (rdna-s 0))) (sext 16 (ldb (byte 16 16) (rdna-s 1))))
                                   (sext 16 (ldb (byte 16 16) (rdna-s 2))))) 16)
                  (wrap 16 (+ (* (sext 16 (ldb (byte 16 0) (rdna-s 0))) (sext 16 (ldb (byte 16 0) (rdna-s 1))))
                              (sext 16 (ldb (byte 16 0) (rdna-s 2))))))))

(defrdnasem-hand v_pk_mad_u16 32 "[RDNA2ISA] 12.13 V_PK_MAD_U16: packed unsigned 16-bit multiply-add"
  (rdna-d (logior (ash (wrap 16 (+ (* (ldb (byte 16 16) (rdna-s 0)) (ldb (byte 16 16) (rdna-s 1)))
                                   (ldb (byte 16 16) (rdna-s 2)))) 16)
                  (wrap 16 (+ (* (ldb (byte 16 0) (rdna-s 0)) (ldb (byte 16 0) (rdna-s 1)))
                              (ldb (byte 16 0) (rdna-s 2)))))))

(defrdnasem-hand v_dot2_f32_f16 32 "[RDNA2ISA] 12.13 V_DOT2_F32_F16: packed f16 dot2 + S2.f32"
  (rdna-d (fadd :f32 :rne
                (fadd :f32 :rne
                      (fmul :f32 :rne (fcvt :f32 :f16 :rne (ldb (byte 16 0) (rdna-s 0)))
                            (fcvt :f32 :f16 :rne (ldb (byte 16 0) (rdna-s 1))))
                      (fmul :f32 :rne (fcvt :f32 :f16 :rne (ldb (byte 16 16) (rdna-s 0)))
                            (fcvt :f32 :f16 :rne (ldb (byte 16 16) (rdna-s 1)))))
                (rdna-s 2))))

(defrdnasem-hand v_dot2_f32_bf16 32 "[AMDMRISA] RDNA 3/4 V_DOT2_F32_BF16: packed bf16 dot2 + S2.f32"
  (rdna-d (fadd :f32 :rne
                (fadd :f32 :rne
                      (fmul :f32 :rne (rdna-bf16-to-f32 (rdna-s 0)) (rdna-bf16-to-f32 (rdna-s 1)))
                      (fmul :f32 :rne (rdna-bf16-to-f32 (ash (rdna-s 0) -16))
                            (rdna-bf16-to-f32 (ash (rdna-s 1) -16))))
                (rdna-s 2))))

(defrdnasem-hand v_dot2_i32_i16 32 "[RDNA2ISA] 12.13 V_DOT2_I32_I16: signed 2x16 dot product + S2"
  (rdna-d (wrap 32 (+ (* (sext 16 (ldb (byte 16 0) (rdna-s 0))) (sext 16 (ldb (byte 16 0) (rdna-s 1))))
                      (* (sext 16 (ldb (byte 16 16) (rdna-s 0))) (sext 16 (ldb (byte 16 16) (rdna-s 1))))
                      (sext 32 (rdna-s 2))))))

(defrdnasem-hand v_dot2_u32_u16 32 "[RDNA2ISA] 12.13 V_DOT2_U32_U16: unsigned 2x16 dot product + S2"
  (rdna-d (wrap 32 (+ (* (ldb (byte 16 0) (rdna-s 0)) (ldb (byte 16 0) (rdna-s 1)))
                      (* (ldb (byte 16 16) (rdna-s 0)) (ldb (byte 16 16) (rdna-s 1)))
                      (rdna-s 2)))))

(defrdnasem-hand v_dot4_i32_i8 32 "[RDNA2ISA] 12.13 V_DOT4_I32_I8: signed 4x8 dot product + S2"
  (rdna-d (wrap 32 (+ (* (sext 8 (ldb (byte 8 0) (rdna-s 0))) (sext 8 (ldb (byte 8 0) (rdna-s 1))))
                      (* (sext 8 (ldb (byte 8 8) (rdna-s 0))) (sext 8 (ldb (byte 8 8) (rdna-s 1))))
                      (* (sext 8 (ldb (byte 8 16) (rdna-s 0))) (sext 8 (ldb (byte 8 16) (rdna-s 1))))
                      (* (sext 8 (ldb (byte 8 24) (rdna-s 0))) (sext 8 (ldb (byte 8 24) (rdna-s 1))))
                      (sext 32 (rdna-s 2))))))

(defrdnasem-hand v_dot4_u32_u8 32 "[RDNA2ISA] 12.13 V_DOT4_U32_U8: unsigned 4x8 dot product + S2"
  (rdna-d (wrap 32 (+ (* (ldb (byte 8 0) (rdna-s 0)) (ldb (byte 8 0) (rdna-s 1)))
                      (* (ldb (byte 8 8) (rdna-s 0)) (ldb (byte 8 8) (rdna-s 1)))
                      (* (ldb (byte 8 16) (rdna-s 0)) (ldb (byte 8 16) (rdna-s 1)))
                      (* (ldb (byte 8 24) (rdna-s 0)) (ldb (byte 8 24) (rdna-s 1)))
                      (rdna-s 2)))))

(defrdnasem-hand v_dot4_i32_iu8 32 "[AMDMRISA] RDNA 3/4 V_DOT4_I32_IU8: 4x8 dot product + S2 (signed default)"
  (rdna-d (wrap 32 (+ (* (sext 8 (ldb (byte 8 0) (rdna-s 0))) (sext 8 (ldb (byte 8 0) (rdna-s 1))))
                      (* (sext 8 (ldb (byte 8 8) (rdna-s 0))) (sext 8 (ldb (byte 8 8) (rdna-s 1))))
                      (* (sext 8 (ldb (byte 8 16) (rdna-s 0))) (sext 8 (ldb (byte 8 16) (rdna-s 1))))
                      (* (sext 8 (ldb (byte 8 24) (rdna-s 0))) (sext 8 (ldb (byte 8 24) (rdna-s 1))))
                      (sext 32 (rdna-s 2))))))

(defrdnasem-hand v_dot8_i32_i4 32 "[RDNA2ISA] 12.13 V_DOT8_I32_I4: signed 8x4 dot product + S2"
  (rdna-d (wrap 32 (+ (* (sext 4 (ldb (byte 4 0) (rdna-s 0))) (sext 4 (ldb (byte 4 0) (rdna-s 1))))
                      (* (sext 4 (ldb (byte 4 4) (rdna-s 0))) (sext 4 (ldb (byte 4 4) (rdna-s 1))))
                      (* (sext 4 (ldb (byte 4 8) (rdna-s 0))) (sext 4 (ldb (byte 4 8) (rdna-s 1))))
                      (* (sext 4 (ldb (byte 4 12) (rdna-s 0))) (sext 4 (ldb (byte 4 12) (rdna-s 1))))
                      (* (sext 4 (ldb (byte 4 16) (rdna-s 0))) (sext 4 (ldb (byte 4 16) (rdna-s 1))))
                      (* (sext 4 (ldb (byte 4 20) (rdna-s 0))) (sext 4 (ldb (byte 4 20) (rdna-s 1))))
                      (* (sext 4 (ldb (byte 4 24) (rdna-s 0))) (sext 4 (ldb (byte 4 24) (rdna-s 1))))
                      (* (sext 4 (ldb (byte 4 28) (rdna-s 0))) (sext 4 (ldb (byte 4 28) (rdna-s 1))))
                      (sext 32 (rdna-s 2))))))

(defrdnasem-hand v_dot8_u32_u4 32 "[RDNA2ISA] 12.13 V_DOT8_U32_U4: unsigned 8x4 dot product + S2"
  (rdna-d (wrap 32 (+ (* (ldb (byte 4 0) (rdna-s 0)) (ldb (byte 4 0) (rdna-s 1)))
                      (* (ldb (byte 4 4) (rdna-s 0)) (ldb (byte 4 4) (rdna-s 1)))
                      (* (ldb (byte 4 8) (rdna-s 0)) (ldb (byte 4 8) (rdna-s 1)))
                      (* (ldb (byte 4 12) (rdna-s 0)) (ldb (byte 4 12) (rdna-s 1)))
                      (* (ldb (byte 4 16) (rdna-s 0)) (ldb (byte 4 16) (rdna-s 1)))
                      (* (ldb (byte 4 20) (rdna-s 0)) (ldb (byte 4 20) (rdna-s 1)))
                      (* (ldb (byte 4 24) (rdna-s 0)) (ldb (byte 4 24) (rdna-s 1)))
                      (* (ldb (byte 4 28) (rdna-s 0)) (ldb (byte 4 28) (rdna-s 1)))
                      (rdna-s 2)))))

(defrdnasem-hand v_dot8_i32_iu4 32 "[AMDMRISA] RDNA 3/4 V_DOT8_I32_IU4: 8x4 dot product + S2 (signed default)"
  (rdna-d (wrap 32 (+ (* (sext 4 (ldb (byte 4 0) (rdna-s 0))) (sext 4 (ldb (byte 4 0) (rdna-s 1))))
                      (* (sext 4 (ldb (byte 4 4) (rdna-s 0))) (sext 4 (ldb (byte 4 4) (rdna-s 1))))
                      (* (sext 4 (ldb (byte 4 8) (rdna-s 0))) (sext 4 (ldb (byte 4 8) (rdna-s 1))))
                      (* (sext 4 (ldb (byte 4 12) (rdna-s 0))) (sext 4 (ldb (byte 4 12) (rdna-s 1))))
                      (* (sext 4 (ldb (byte 4 16) (rdna-s 0))) (sext 4 (ldb (byte 4 16) (rdna-s 1))))
                      (* (sext 4 (ldb (byte 4 20) (rdna-s 0))) (sext 4 (ldb (byte 4 20) (rdna-s 1))))
                      (* (sext 4 (ldb (byte 4 24) (rdna-s 0))) (sext 4 (ldb (byte 4 24) (rdna-s 1))))
                      (* (sext 4 (ldb (byte 4 28) (rdna-s 0))) (sext 4 (ldb (byte 4 28) (rdna-s 1))))
                      (sext 32 (rdna-s 2))))))

(defrdnasem-hand v_fma_mix_f32 32 "[RDNA2ISA] 12.13 V_FMA_MIX_F32: fused multiply-add (f32 default op_sel)"
  (rdna-d (ffma :f32 :rne (rdna-s 0) (rdna-s 1) (rdna-s 2))))

(defrdnasem-hand v_fma_mixlo_f16 32 "[RDNA2ISA] 12.13 V_FMA_MIXLO_F16: f32 fma converted to low f16 of D"
  (rdna-d (logior (logand (rdna-d) #xFFFF0000)
                  (ldb (byte 16 0) (fcvt :f16 :f32 :rne (ffma :f32 :rne (rdna-s 0) (rdna-s 1) (rdna-s 2)))))))

(defrdnasem-hand v_fma_mixhi_f16 32 "[RDNA2ISA] 12.13 V_FMA_MIXHI_F16: f32 fma converted to high f16 of D"
  (rdna-d (logior (logand (rdna-d) #x0000FFFF)
                  (ash (ldb (byte 16 0) (fcvt :f16 :f32 :rne (ffma :f32 :rne (rdna-s 0) (rdna-s 1) (rdna-s 2)))) 16))))

;; ---- VOPD hand semantics (RDNA 3/4 dual-issue, 100% of VOPD) ----
(defrdnasem-hand v_dual_fmac_f32 32 "[AMDMRISA] RDNA 3/4 VOPD V_DUAL_FMAC_F32: S0 * S1 + D"
  (rdna-d (ffma :f32 :rne (rdna-s 0) (rdna-s 1) (rdna-d))))

(defrdnasem-hand v_dual_fmaak_f32 32 "[AMDMRISA] RDNA 3/4 VOPD V_DUAL_FMAAK_F32: S0 * S1 + K"
  (rdna-d (ffma :f32 :rne (rdna-s 0) (rdna-s 1) (rdna-k))))

(defrdnasem-hand v_dual_fmamk_f32 32 "[AMDMRISA] RDNA 3/4 VOPD V_DUAL_FMAMK_F32: S0 * K + S1"
  (rdna-d (ffma :f32 :rne (rdna-s 0) (rdna-k) (rdna-s 1))))

(defrdnasem-hand v_dual_mul_f32 32 "[AMDMRISA] RDNA 3/4 VOPD V_DUAL_MUL_F32: S0 * S1"
  (rdna-d (fmul :f32 :rne (rdna-s 0) (rdna-s 1))))

(defrdnasem-hand v_dual_add_f32 32 "[AMDMRISA] RDNA 3/4 VOPD V_DUAL_ADD_F32: S0 + S1"
  (rdna-d (fadd :f32 :rne (rdna-s 0) (rdna-s 1))))

(defrdnasem-hand v_dual_sub_f32 32 "[AMDMRISA] RDNA 3/4 VOPD V_DUAL_SUB_F32: S0 - S1"
  (rdna-d (fsub :f32 :rne (rdna-s 0) (rdna-s 1))))

(defrdnasem-hand v_dual_subrev_f32 32 "[AMDMRISA] RDNA 3/4 VOPD V_DUAL_SUBREV_F32: S1 - S0"
  (rdna-d (fsub :f32 :rne (rdna-s 1) (rdna-s 0))))

(defrdnasem-hand v_dual_mul_dx9_zero_f32 32 "[AMDMRISA] RDNA 3/4 VOPD V_DUAL_MUL_DX9_ZERO_F32"
  (rdna-d (rdna-mul-dx9 (rdna-s 0) (rdna-s 1))))

(defrdnasem-hand v_dual_mov_b32 32 "[AMDMRISA] RDNA 3/4 VOPD V_DUAL_MOV_B32: S0"
  (rdna-d (rdna-s 0)))

(defrdnasem-hand v_dual_cndmask_b32 32 "[AMDMRISA] RDNA 3/4 VOPD V_DUAL_CNDMASK_B32: VCC ? S1 : S0"
  (rdna-d (if (/= (rdna-vcc) 0) (rdna-s 1) (rdna-s 0))))

(defrdnasem-hand v_dual_max_f32 32 "[AMDMRISA] RDNA 3 VOPD V_DUAL_MAX_F32: maxNum(S0, S1)"
  (rdna-d (fmaxnum :f32 (rdna-s 0) (rdna-s 1))))

(defrdnasem-hand v_dual_min_f32 32 "[AMDMRISA] RDNA 3 VOPD V_DUAL_MIN_F32: minNum(S0, S1)"
  (rdna-d (fminnum :f32 (rdna-s 0) (rdna-s 1))))

(defrdnasem-hand v_dual_max_num_f32 32 "[AMDMRISA] RDNA 4 VOPD V_DUAL_MAX_NUM_F32: maxNum(S0, S1)"
  (rdna-d (fmaxnum :f32 (rdna-s 0) (rdna-s 1))))

(defrdnasem-hand v_dual_min_num_f32 32 "[AMDMRISA] RDNA 4 VOPD V_DUAL_MIN_NUM_F32: minNum(S0, S1)"
  (rdna-d (fminnum :f32 (rdna-s 0) (rdna-s 1))))

(defrdnasem-hand v_dual_dot2acc_f32_f16 32 "[AMDMRISA] RDNA 3/4 VOPD V_DUAL_DOT2ACC_F32_F16"
  (rdna-d (fadd :f32 :rne
                (fadd :f32 :rne
                      (fmul :f32 :rne (fcvt :f32 :f16 :rne (ldb (byte 16 0) (rdna-s 0)))
                            (fcvt :f32 :f16 :rne (ldb (byte 16 0) (rdna-s 1))))
                      (fmul :f32 :rne (fcvt :f32 :f16 :rne (ldb (byte 16 16) (rdna-s 0)))
                            (fcvt :f32 :f16 :rne (ldb (byte 16 16) (rdna-s 1)))))
                (rdna-d))))

(defrdnasem-hand v_dual_dot2acc_f32_bf16 32 "[AMDMRISA] RDNA 3/4 VOPD V_DUAL_DOT2ACC_F32_BF16"
  (rdna-d (fadd :f32 :rne
                (fadd :f32 :rne
                      (fmul :f32 :rne (rdna-bf16-to-f32 (rdna-s 0)) (rdna-bf16-to-f32 (rdna-s 1)))
                      (fmul :f32 :rne (rdna-bf16-to-f32 (ash (rdna-s 0) -16))
                            (rdna-bf16-to-f32 (ash (rdna-s 1) -16))))
                (rdna-d))))

(defrdnasem-hand v_dual_add_nc_u32 32 "[AMDMRISA] RDNA 3/4 VOPD V_DUAL_ADD_NC_U32: wrap32(S0 + S1)"
  (rdna-d (wrap 32 (+ (rdna-s 0) (rdna-s 1)))))

(defrdnasem-hand v_dual_lshlrev_b32 32 "[AMDMRISA] RDNA 3/4 VOPD V_DUAL_LSHLREV_B32: S1 << S0[4:0]"
  (rdna-d (wrap 32 (ash (rdna-s 1) (ldb (byte 5 0) (rdna-s 0))))))

(defrdnasem-hand v_dual_and_b32 32 "[AMDMRISA] RDNA 3/4 VOPD V_DUAL_AND_B32: S0 & S1"
  (rdna-d (logand (rdna-s 0) (rdna-s 1))))


;;; ---- non-ALU / wave / memory / DS / image / WMMA semantics (completing 1527/1527) ---------------
;;;
;;; Beyond the single-lane ALU vocabulary above, wave-level, memory, LDS/GDS, image, interpolation,
;;; and matrix opcodes use these declarative primitives (each defined below as a core-level contract
;;; and excluded from rdnaexec's single-lane ALU generator / rdnaspv's SALU walker by RDNA-ALU-SEM-P):
;;;   (rdna-pc) / (rdna-set-pc addr)          program counter read/write (next PC on read)
;;;   (rdna-endpgm kind)                      terminate wave (:normal :saved :ordered-ps-done :code-end)
;;;   (rdna-wait kind imm)                    waitcnt/barrier/sleep/schedule control
;;;   (rdna-sys kind imm)                     mode/trap/sendmsg/cache/hint system control
;;;   (rdna-hwreg-get imm) / (rdna-hwreg-set) hardware register bitfield access
;;;   (rdna-mem-time kind)                    shader clock / realtime / waveid counter
;;;   (rdna-sgpr-rel / rdna-vgpr-rel ...)     M0-relative SGPR/VGPR moves and swaps
;;;   (rdna-lane-id) / (rdna-wave-lane ...)   lane index (0..63) and cross-lane shuffles
;;;   (rdna-interp op ...)                    LDS parameter interpolation / direct load
;;;   (rdna-wmma dst src m n k s0 s1 s2)      16x16x16 wave matrix multiply-accumulate
;;;   (rdna-mem-load / -store / -atomic ...)  SMEM/GLOBAL/FLAT/SCRATCH/MUBUF/MTBUF memory ops
;;;   (rdna-ds-load / -store / -atomic / -lane / -gws ...)  LDS/GDS operations
;;;   (rdna-img-op op mods ...)               MIMG load/store/atomic/sample/gather/BVH operations

(defmacro rdna-qsad-u8 (s0 s1 s2)
  "V_QSAD_PK_U16_U8: 4 packed u16 lanes of sum_{j=0..3} |s0_byte[i+j] - s1_byte[j]| + s2_u16[i]"
  (let ((a (gensym "A")) (b (gensym "B")) (c (gensym "C")))
    `(let ((,a ,s0) (,b ,s1) (,c ,s2))
       (logior ,@(loop for i below 4
                       collect `(ash (wrap 16 (+ (ldb (byte 16 ,(* i 16)) ,c)
                                                 ,@(loop for j below 4
                                                         collect `(absdiff 8 (ldb (byte 8 ,(* (+ i j) 8)) ,a)
                                                                           (ldb (byte 8 ,(* j 8)) ,b) :unsigned))))
                                     ,(* i 16)))))))

(defmacro rdna-mqsad-u8 (lane-bits s0 s1 s2)
  "V_MQSAD_{PK_U16,U32}_U8: masked 4-lane quad SAD (skips byte j when s1_byte[j] == 0) + s2_lane[i]"
  (let ((a (gensym "A")) (b (gensym "B")) (c (gensym "C")))
    `(let ((,a ,s0) (,b ,s1) (,c ,s2))
       (logior ,@(loop for i below 4
                       collect `(ash (wrap ,lane-bits
                                           (+ (ldb (byte ,lane-bits ,(* i lane-bits)) ,c)
                                              ,@(loop for j below 4
                                                      collect `(if (= (ldb (byte 8 ,(* j 8)) ,b) 0)
                                                                   0
                                                                   (absdiff 8 (ldb (byte 8 ,(* (+ i j) 8)) ,a)
                                                                            (ldb (byte 8 ,(* j 8)) ,b) :unsigned)))))
                                     ,(* i lane-bits)))))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *rdna-non-alu-heads*
    '("RDNA-BF16-TO-F32" "RDNA-PC" "RDNA-SET-PC" "RDNA-ENDPGM" "RDNA-WAIT"
      "RDNA-SYS" "RDNA-HWREG-GET" "RDNA-HWREG-SET" "RDNA-MEM-TIME"
      "RDNA-SGPR-REL" "RDNA-VGPR-REL" "RDNA-LANE-ID" "RDNA-WAVE-LANE"
      "RDNA-INTERP" "RDNA-WMMA" "RDNA-TRIG-PREOP"
      "RDNA-MEM-LOAD" "RDNA-MEM-STORE" "RDNA-MEM-ATOMIC"
      "RDNA-DS-LOAD" "RDNA-DS-STORE" "RDNA-DS-ATOMIC" "RDNA-DS-LANE" "RDNA-DS-GWS"
      "RDNA-IMG-OP" "RDNA-QSAD-U8" "RDNA-MQSAD-U8")
    "semantic form heads outside the single-lane static ALU evaluator")

  (defun rdna-alu-sem-p (body)
    "t when BODY uses only single-lane ALU forms supported by rdnaexec and rdnaspv"
    (labels ((walk (x)
               (cond ((atom x) t)
                     ((and (symbolp (car x))
                           (member (symbol-name (car x)) *rdna-non-alu-heads* :test #'string=))
                      nil)
                     (t (and (walk (car x)) (walk (cdr x)))))))
      (walk body))))

;; ---- SOPP control flow, synchronization and wave control (40 opcodes) ----
(defrdnasem-hand s_barrier 32 "[RDNA2ISA] 12.4 S_BARRIER: synchronization/schedule control"
  (rdna-wait :barrier (rdna-simm16)))
(defrdnasem-hand s_branch 32 "[RDNA2ISA] 12.4 S_BRANCH: PC += sext16(SIMM16) * 4"
  (rdna-set-pc (wrap 64 (+ (rdna-pc) (ash (sext 16 (rdna-simm16)) 2)))))
(defrdnasem-hand s_cbranch_cdbgsys 32 "[RDNA2ISA] 12.4 S_CBRANCH_CDBGSYS: branch if CDBG_SYS"
  (when (/= (ldb (byte 1 20) (rdna-hwreg-get :status)) 0) (rdna-set-pc (wrap 64 (+ (rdna-pc) (ash (sext 16 (rdna-simm16)) 2))))))
(defrdnasem-hand s_cbranch_cdbgsys_and_user 32 "[RDNA2ISA] 12.4 S_CBRANCH_CDBGSYS_AND_USER: branch if CDBG_SYS & CDBG_USER"
  (when (= (ldb (byte 2 20) (rdna-hwreg-get :status)) 3) (rdna-set-pc (wrap 64 (+ (rdna-pc) (ash (sext 16 (rdna-simm16)) 2))))))
(defrdnasem-hand s_cbranch_cdbgsys_or_user 32 "[RDNA2ISA] 12.4 S_CBRANCH_CDBGSYS_OR_USER: branch if CDBG_SYS | CDBG_USER"
  (when (/= (ldb (byte 2 20) (rdna-hwreg-get :status)) 0) (rdna-set-pc (wrap 64 (+ (rdna-pc) (ash (sext 16 (rdna-simm16)) 2))))))
(defrdnasem-hand s_cbranch_cdbguser 32 "[RDNA2ISA] 12.4 S_CBRANCH_CDBGUSER: branch if CDBG_USER"
  (when (/= (ldb (byte 1 21) (rdna-hwreg-get :status)) 0) (rdna-set-pc (wrap 64 (+ (rdna-pc) (ash (sext 16 (rdna-simm16)) 2))))))
(defrdnasem-hand s_cbranch_execnz 32 "[RDNA2ISA] 12.4 S_CBRANCH_EXECNZ: branch if EXEC != 0"
  (when (/= (rdna-exec) 0) (rdna-set-pc (wrap 64 (+ (rdna-pc) (ash (sext 16 (rdna-simm16)) 2))))))
(defrdnasem-hand s_cbranch_execz 32 "[RDNA2ISA] 12.4 S_CBRANCH_EXECZ: branch if EXEC == 0"
  (when (= (rdna-exec) 0) (rdna-set-pc (wrap 64 (+ (rdna-pc) (ash (sext 16 (rdna-simm16)) 2))))))
(defrdnasem-hand s_cbranch_scc0 32 "[RDNA2ISA] 12.4 S_CBRANCH_SCC0: branch if SCC == 0"
  (when (= (rdna-scc) 0) (rdna-set-pc (wrap 64 (+ (rdna-pc) (ash (sext 16 (rdna-simm16)) 2))))))
(defrdnasem-hand s_cbranch_scc1 32 "[RDNA2ISA] 12.4 S_CBRANCH_SCC1: branch if SCC != 0"
  (when (/= (rdna-scc) 0) (rdna-set-pc (wrap 64 (+ (rdna-pc) (ash (sext 16 (rdna-simm16)) 2))))))
(defrdnasem-hand s_cbranch_vccnz 32 "[RDNA2ISA] 12.4 S_CBRANCH_VCCNZ: branch if VCC != 0"
  (when (/= (rdna-vcc) 0) (rdna-set-pc (wrap 64 (+ (rdna-pc) (ash (sext 16 (rdna-simm16)) 2))))))
(defrdnasem-hand s_cbranch_vccz 32 "[RDNA2ISA] 12.4 S_CBRANCH_VCCZ: branch if VCC == 0"
  (when (= (rdna-vcc) 0) (rdna-set-pc (wrap 64 (+ (rdna-pc) (ash (sext 16 (rdna-simm16)) 2))))))
(defrdnasem-hand s_clause 32 "[RDNA2ISA] 12.4 S_CLAUSE: synchronization/schedule control"
  (rdna-wait :clause (rdna-simm16)))
(defrdnasem-hand s_code_end 32 "[RDNA2ISA] 12.4 S_CODE_END: terminate wavefront"
  (rdna-endpgm :code-end))
(defrdnasem-hand s_decperflevel 32 "[RDNA2ISA] 12.4 S_DECPERFLEVEL: wave system/mode control"
  (rdna-sys :decperflevel (rdna-simm16)))
(defrdnasem-hand s_delay_alu 32 "[RDNA2ISA] 12.4 S_DELAY_ALU: synchronization/schedule control"
  (rdna-wait :delay-alu (rdna-simm16)))
(defrdnasem-hand s_denorm_mode 32 "[RDNA2ISA] 12.4 S_DENORM_MODE: wave system/mode control"
  (rdna-sys :denorm-mode (rdna-simm16)))
(defrdnasem-hand s_endpgm 32 "[RDNA2ISA] 12.4 S_ENDPGM: terminate wavefront"
  (rdna-endpgm :normal))
(defrdnasem-hand s_endpgm_ordered_ps_done 32 "[RDNA2ISA] 12.4 S_ENDPGM_ORDERED_PS_DONE: terminate wavefront"
  (rdna-endpgm :ordered-ps-done))
(defrdnasem-hand s_endpgm_saved 32 "[RDNA2ISA] 12.4 S_ENDPGM_SAVED: terminate wavefront"
  (rdna-endpgm :saved))
(defrdnasem-hand s_icache_inv 32 "[RDNA2ISA] 12.4 S_ICACHE_INV: wave system/mode control"
  (rdna-sys :icache-inv (rdna-simm16)))
(defrdnasem-hand s_incperflevel 32 "[RDNA2ISA] 12.4 S_INCPERFLEVEL: wave system/mode control"
  (rdna-sys :incperflevel (rdna-simm16)))
(defrdnasem-hand s_inst_prefetch 32 "[RDNA2ISA] 12.4 S_INST_PREFETCH: wave system/mode control"
  (rdna-sys :inst-prefetch (rdna-simm16)))
(defrdnasem-hand s_nop 32 "[RDNA2ISA] 12.4 S_NOP: synchronization/schedule control"
  (rdna-wait :nop (rdna-simm16)))
(defrdnasem-hand s_round_mode 32 "[RDNA2ISA] 12.4 S_ROUND_MODE: wave system/mode control"
  (rdna-sys :round-mode (rdna-simm16)))
(defrdnasem-hand s_sendmsg 32 "[RDNA2ISA] 12.4 S_SENDMSG: wave system/mode control"
  (rdna-sys :sendmsg (rdna-simm16)))
(defrdnasem-hand s_sendmsghalt 32 "[RDNA2ISA] 12.4 S_SENDMSGHALT: wave system/mode control"
  (rdna-sys :sendmsghalt (rdna-simm16)))
(defrdnasem-hand s_set_inst_prefetch_distance 32 "[RDNA2ISA] 12.4 S_SET_INST_PREFETCH_DISTANCE: wave system/mode control"
  (rdna-sys :prefetch-dist (rdna-simm16)))
(defrdnasem-hand s_sethalt 32 "[RDNA2ISA] 12.4 S_SETHALT: wave system/mode control"
  (rdna-sys :sethalt (rdna-simm16)))
(defrdnasem-hand s_setkill 32 "[RDNA2ISA] 12.4 S_SETKILL: wave system/mode control"
  (rdna-sys :setkill (rdna-simm16)))
(defrdnasem-hand s_setprio 32 "[RDNA2ISA] 12.4 S_SETPRIO: wave system/mode control"
  (rdna-sys :setprio (rdna-simm16)))
(defrdnasem-hand s_sleep 32 "[RDNA2ISA] 12.4 S_SLEEP: synchronization/schedule control"
  (rdna-wait :sleep (rdna-simm16)))
(defrdnasem-hand s_trap 32 "[RDNA2ISA] 12.4 S_TRAP: wave system/mode control"
  (rdna-sys :trap (rdna-simm16)))
(defrdnasem-hand s_ttracedata 32 "[RDNA2ISA] 12.4 S_TTRACEDATA: wave system/mode control"
  (rdna-sys :ttracedata (rdna-simm16)))
(defrdnasem-hand s_ttracedata_imm 32 "[RDNA2ISA] 12.4 S_TTRACEDATA_IMM: wave system/mode control"
  (rdna-sys :ttracedata-imm (rdna-simm16)))
(defrdnasem-hand s_wait_event 32 "[RDNA2ISA] 12.4 S_WAIT_EVENT: synchronization/schedule control"
  (rdna-wait :event (rdna-simm16)))
(defrdnasem-hand s_wait_idle 32 "[RDNA2ISA] 12.4 S_WAIT_IDLE: synchronization/schedule control"
  (rdna-wait :idle (rdna-simm16)))
(defrdnasem-hand s_waitcnt 32 "[RDNA2ISA] 12.4 S_WAITCNT: synchronization/schedule control"
  (rdna-wait :waitcnt (rdna-simm16)))
(defrdnasem-hand s_waitcnt_depctr 32 "[RDNA2ISA] 12.4 S_WAITCNT_DEPCTR: synchronization/schedule control"
  (rdna-wait :depctr (rdna-simm16)))
(defrdnasem-hand s_wakeup 32 "[RDNA2ISA] 12.4 S_WAKEUP: synchronization/schedule control"
  (rdna-wait :wakeup (rdna-simm16)))

;; ---- EXP shader output export (2 opcodes) ----
(defrdnasem-hand exp 128 "[RDNA2ISA] 12.13 EXP: export pixel/position/parameter/primitive data"
  (rdna-sys :export 0))
(defrdnasem-hand export 128 "[AMDMRISA] RDNA 4 VEXPORT EXPORT: export pixel/position/parameter/primitive data"
  (rdna-sys :export 0))

;; ---- SOP1 PC, relative SGPR and message return (11 opcodes) ----
(defrdnasem-hand s_getpc_b64 64 "[RDNA2ISA] 12.3 S_GETPC_B64: D = PC + 4"
  (rdna-d (rdna-pc)))
(defrdnasem-hand s_movreld_b32 32 "[RDNA2ISA] 12.3 S_MOVRELD_B32: SGPR[dst + M0] = S0"
  (rdna-sgpr-rel :dst 32 (rdna-s 0)))
(defrdnasem-hand s_movreld_b64 64 "[RDNA2ISA] 12.3 S_MOVRELD_B64: SGPR64[dst + M0] = S0"
  (rdna-sgpr-rel :dst 64 (rdna-s 0)))
(defrdnasem-hand s_movrels_b32 32 "[RDNA2ISA] 12.3 S_MOVRELS_B32: D = SGPR[src0 + M0]"
  (rdna-d (rdna-sgpr-rel :src 32 (rdna-s 0))))
(defrdnasem-hand s_movrels_b64 64 "[RDNA2ISA] 12.3 S_MOVRELS_B64: D = SGPR64[src0 + M0]"
  (rdna-d (rdna-sgpr-rel :src 64 (rdna-s 0))))
(defrdnasem-hand s_movrelsd_2_b32 32 "[RDNA2ISA] 12.3 S_MOVRELSD_2_B32: SGPR[dst + M0[31:16]] = SGPR[src0 + M0[15:0]]"
  (rdna-sgpr-rel :src-dst 32 (rdna-s 0)))
(defrdnasem-hand s_rfe_b64 64 "[RDNA2ISA] 12.3 S_RFE_B64: return from exception to S0"
  (rdna-sys :rfe 0) (rdna-set-pc (rdna-s 0)))
(defrdnasem-hand s_sendmsg_rtn_b32 32 "[AMDMRISA] RDNA 3/4 S_SENDMSG_RTN_B32: send message and return 32-bit result"
  (rdna-d (rdna-sys :sendmsg-rtn 32)))
(defrdnasem-hand s_sendmsg_rtn_b64 64 "[AMDMRISA] RDNA 3/4 S_SENDMSG_RTN_B64: send message and return 64-bit result"
  (rdna-d (rdna-sys :sendmsg-rtn 64)))
(defrdnasem-hand s_setpc_b64 64 "[RDNA2ISA] 12.3 S_SETPC_B64: PC = S0"
  (rdna-set-pc (rdna-s 0)))
(defrdnasem-hand s_swappc_b64 64 "[RDNA2ISA] 12.3 S_SWAPPC_B64: D = PC + 4; PC = S0"
  (rdna-d (rdna-pc)) (rdna-set-pc (rdna-s 0)))

;; ---- SOPK call, hardware registers and split waitcnt (11 opcodes) ----
(defrdnasem-hand s_call_b64 64 "[RDNA2ISA] 12.2 S_CALL_B64: D = PC + 4; PC += sext16(SIMM16) * 4"
  (rdna-d (rdna-pc)) (rdna-set-pc (wrap 64 (+ (rdna-pc) (ash (sext 16 (rdna-simm16)) 2)))))
(defrdnasem-hand s_getreg_b32 32 "[RDNA2ISA] 12.2 S_GETREG_B32: D = hwreg[SIMM16]"
  (rdna-d (rdna-hwreg-get (rdna-simm16))))
(defrdnasem-hand s_setreg_b32 32 "[RDNA2ISA] 12.2 S_SETREG_B32: hwreg[SIMM16] = D"
  (rdna-hwreg-set (rdna-simm16) (rdna-d)))
(defrdnasem-hand s_setreg_imm32_b32 32 "[RDNA2ISA] 12.2 S_SETREG_IMM32_B32: hwreg[SIMM16] = K"
  (rdna-hwreg-set (rdna-simm16) (rdna-k)))
(defrdnasem-hand s_subvector_loop_begin 32 "[RDNA2ISA] 12.2 S_SUBVECTOR_LOOP_BEGIN: save EXEC and start subvector loop"
  (rdna-d (rdna-exec)) (rdna-sys :subvector-loop-begin (rdna-simm16)))
(defrdnasem-hand s_subvector_loop_end 32 "[RDNA2ISA] 12.2 S_SUBVECTOR_LOOP_END: advance subvector mask or exit loop"
  (rdna-sys :subvector-loop-end (rdna-simm16)))
(defrdnasem-hand s_version 32 "[RDNA2ISA] 12.2 S_VERSION: shader ISA version tag"
  (rdna-sys :version (rdna-simm16)))
(defrdnasem-hand s_waitcnt_expcnt 32 "[RDNA2ISA] 12.2 S_WAITCNT_EXPCNT: wait for export/GDS ops"
  (rdna-wait :expcnt (rdna-simm16)))
(defrdnasem-hand s_waitcnt_lgkmcnt 32 "[RDNA2ISA] 12.2 S_WAITCNT_LGKMCNT: wait for LDS/GDS/SMEM/message ops"
  (rdna-wait :lgkmcnt (rdna-simm16)))
(defrdnasem-hand s_waitcnt_vmcnt 32 "[RDNA2ISA] 12.2 S_WAITCNT_VMCNT: wait for vector memory loads"
  (rdna-wait :vmcnt (rdna-simm16)))
(defrdnasem-hand s_waitcnt_vscnt 32 "[RDNA2ISA] 12.2 S_WAITCNT_VSCNT: wait for vector memory stores"
  (rdna-wait :vscnt (rdna-simm16)))

;; ---- SMEM scalar loads, timers and cache control (30 opcodes) ----
(defrdnasem-hand s_atc_probe 32 "[RDNA2ISA] 12.6 S_ATC_PROBE: probe address translation cache"
  (rdna-sys :atc-probe 0))
(defrdnasem-hand s_atc_probe_buffer 32 "[RDNA2ISA] 12.6 S_ATC_PROBE_BUFFER: probe buffer address translation cache"
  (rdna-sys :atc-probe-buffer 0))
(defrdnasem-hand s_buffer_load_b128 128 "[RDNA2ISA] 12.6 S_BUFFER_LOAD_B128: scalar load 128-bit (4 dwords)"
  (rdna-d (rdna-mem-load :smem-buf :raw 128 4 :none nil)))
(defrdnasem-hand s_buffer_load_b256 256 "[RDNA2ISA] 12.6 S_BUFFER_LOAD_B256: scalar load 256-bit (8 dwords)"
  (rdna-d (rdna-mem-load :smem-buf :raw 256 8 :none nil)))
(defrdnasem-hand s_buffer_load_b32 32 "[RDNA2ISA] 12.6 S_BUFFER_LOAD_B32: scalar load 32-bit (1 dwords)"
  (rdna-d (rdna-mem-load :smem-buf :raw 32 1 :none nil)))
(defrdnasem-hand s_buffer_load_b512 512 "[RDNA2ISA] 12.6 S_BUFFER_LOAD_B512: scalar load 512-bit (16 dwords)"
  (rdna-d (rdna-mem-load :smem-buf :raw 512 16 :none nil)))
(defrdnasem-hand s_buffer_load_b64 64 "[RDNA2ISA] 12.6 S_BUFFER_LOAD_B64: scalar load 64-bit (2 dwords)"
  (rdna-d (rdna-mem-load :smem-buf :raw 64 2 :none nil)))
(defrdnasem-hand s_buffer_load_dword 32 "[RDNA2ISA] 12.6 S_BUFFER_LOAD_DWORD: scalar load 32-bit (1 dwords)"
  (rdna-d (rdna-mem-load :smem-buf :raw 32 1 :none nil)))
(defrdnasem-hand s_buffer_load_dwordx16 512 "[RDNA2ISA] 12.6 S_BUFFER_LOAD_DWORDX16: scalar load 512-bit (16 dwords)"
  (rdna-d (rdna-mem-load :smem-buf :raw 512 16 :none nil)))
(defrdnasem-hand s_buffer_load_dwordx2 64 "[RDNA2ISA] 12.6 S_BUFFER_LOAD_DWORDX2: scalar load 64-bit (2 dwords)"
  (rdna-d (rdna-mem-load :smem-buf :raw 64 2 :none nil)))
(defrdnasem-hand s_buffer_load_dwordx4 128 "[RDNA2ISA] 12.6 S_BUFFER_LOAD_DWORDX4: scalar load 128-bit (4 dwords)"
  (rdna-d (rdna-mem-load :smem-buf :raw 128 4 :none nil)))
(defrdnasem-hand s_buffer_load_dwordx8 256 "[RDNA2ISA] 12.6 S_BUFFER_LOAD_DWORDX8: scalar load 256-bit (8 dwords)"
  (rdna-d (rdna-mem-load :smem-buf :raw 256 8 :none nil)))
(defrdnasem-hand s_dcache_inv 32 "[RDNA2ISA] 12.6 S_DCACHE_INV: invalidate scalar data cache"
  (rdna-sys :dcache-inv 0))
(defrdnasem-hand s_get_waveid_in_workgroup 32 "[RDNA2ISA] 12.6 S_GET_WAVEID_IN_WORKGROUP: D = wave index in workgroup"
  (rdna-d (rdna-mem-time :waveid)))
(defrdnasem-hand s_gl1_inv 32 "[RDNA2ISA] 12.6 S_GL1_INV: invalidate GL1 cache"
  (rdna-sys :gl1-inv 0))
(defrdnasem-hand s_load_b128 128 "[RDNA2ISA] 12.6 S_LOAD_B128: scalar load 128-bit (4 dwords)"
  (rdna-d (rdna-mem-load :smem :raw 128 4 :none nil)))
(defrdnasem-hand s_load_b256 256 "[RDNA2ISA] 12.6 S_LOAD_B256: scalar load 256-bit (8 dwords)"
  (rdna-d (rdna-mem-load :smem :raw 256 8 :none nil)))
(defrdnasem-hand s_load_b32 32 "[RDNA2ISA] 12.6 S_LOAD_B32: scalar load 32-bit (1 dwords)"
  (rdna-d (rdna-mem-load :smem :raw 32 1 :none nil)))
(defrdnasem-hand s_load_b512 512 "[RDNA2ISA] 12.6 S_LOAD_B512: scalar load 512-bit (16 dwords)"
  (rdna-d (rdna-mem-load :smem :raw 512 16 :none nil)))
(defrdnasem-hand s_load_b64 64 "[RDNA2ISA] 12.6 S_LOAD_B64: scalar load 64-bit (2 dwords)"
  (rdna-d (rdna-mem-load :smem :raw 64 2 :none nil)))
(defrdnasem-hand s_load_dword 32 "[RDNA2ISA] 12.6 S_LOAD_DWORD: scalar load 32-bit (1 dwords)"
  (rdna-d (rdna-mem-load :smem :raw 32 1 :none nil)))
(defrdnasem-hand s_load_dwordx16 512 "[RDNA2ISA] 12.6 S_LOAD_DWORDX16: scalar load 512-bit (16 dwords)"
  (rdna-d (rdna-mem-load :smem :raw 512 16 :none nil)))
(defrdnasem-hand s_load_dwordx2 64 "[RDNA2ISA] 12.6 S_LOAD_DWORDX2: scalar load 64-bit (2 dwords)"
  (rdna-d (rdna-mem-load :smem :raw 64 2 :none nil)))
(defrdnasem-hand s_load_dwordx4 128 "[RDNA2ISA] 12.6 S_LOAD_DWORDX4: scalar load 128-bit (4 dwords)"
  (rdna-d (rdna-mem-load :smem :raw 128 4 :none nil)))
(defrdnasem-hand s_load_dwordx8 256 "[RDNA2ISA] 12.6 S_LOAD_DWORDX8: scalar load 256-bit (8 dwords)"
  (rdna-d (rdna-mem-load :smem :raw 256 8 :none nil)))
(defrdnasem-hand s_memrealtime 64 "[RDNA2ISA] 12.6 S_MEMREALTIME: D = 64-bit fixed-rate realtime counter"
  (rdna-d (rdna-mem-time :memrealtime)))
(defrdnasem-hand s_memtime 64 "[RDNA2ISA] 12.6 S_MEMTIME: D = 64-bit shader clock counter"
  (rdna-d (rdna-mem-time :memtime)))
(defrdnasem-hand s_scratch_load_dword 32 "[RDNA2ISA] 12.6 S_SCRATCH_LOAD_DWORD: scalar load 32-bit (1 dwords)"
  (rdna-d (rdna-mem-load :smem-scratch :raw 32 1 :none nil)))
(defrdnasem-hand s_scratch_load_dwordx2 64 "[RDNA2ISA] 12.6 S_SCRATCH_LOAD_DWORDX2: scalar load 64-bit (2 dwords)"
  (rdna-d (rdna-mem-load :smem-scratch :raw 64 2 :none nil)))
(defrdnasem-hand s_scratch_load_dwordx4 128 "[RDNA2ISA] 12.6 S_SCRATCH_LOAD_DWORDX4: scalar load 128-bit (4 dwords)"
  (rdna-d (rdna-mem-load :smem-scratch :raw 128 4 :none nil)))

;; ---- Vector cross-lane, relative VGPR, QSAD, interpolation, LDSDIR and WMMA (40 opcodes) ----
(defrdnasem-hand lds_direct_load 32 "[AMDMRISA] RDNA 3/4 LDSDIR LDS_DIRECT_LOAD: direct LDS read via M0"
  (rdna-d (rdna-interp :lds-direct)))
(defrdnasem-hand lds_param_load 32 "[AMDMRISA] RDNA 3/4 LDSDIR LDS_PARAM_LOAD: load interpolation parameter from LDS"
  (rdna-d (rdna-interp :lds-param)))
(defrdnasem-hand v_clrexcp 32 "[RDNA2ISA] 12.8 V_CLREXCP: clear vector exception status"
  (rdna-sys :clrexcp 0))
(defrdnasem-hand v_interp_mov_f32 32 "[RDNA2ISA] 12.11 V_INTERP_MOV_F32: D = P_param"
  (rdna-d (rdna-interp :mov-f32)))
(defrdnasem-hand v_interp_p10_f16_f32 32 "[AMDMRISA] RDNA 3/4 VINTERP V_INTERP_P10_F16_F32: D.f32 = P10.f16 * S0 + P0.f16"
  (rdna-d (rdna-interp :p10-f16-f32 (rdna-s 0) (rdna-s 1) (rdna-s 2))))
(defrdnasem-hand v_interp_p10_f32 32 "[AMDMRISA] RDNA 3/4 VINTERP V_INTERP_P10_F32: D = P10 * S0 + P0"
  (rdna-d (rdna-interp :p10-f32 (rdna-s 0) (rdna-s 1) (rdna-s 2))))
(defrdnasem-hand v_interp_p10_rtz_f16_f32 32 "[AMDMRISA] RDNA 3/4 VINTERP V_INTERP_P10_RTZ_F16_F32: RTZ f16->f32 P10"
  (rdna-d (rdna-interp :p10-rtz-f16-f32 (rdna-s 0) (rdna-s 1) (rdna-s 2))))
(defrdnasem-hand v_interp_p1_f32 32 "[RDNA2ISA] 12.11 V_INTERP_P1_F32: D = P10 * S0 + P0"
  (rdna-d (rdna-interp :p1-f32 (rdna-s 0))))
(defrdnasem-hand v_interp_p1ll_f16 32 "[RDNA2ISA] 12.12 V_INTERP_P1LL_F16: D.f32 = P10.f16_lo * S0.f32 + P0.f16_lo"
  (rdna-d (rdna-interp :p1ll-f16 (rdna-s 0))))
(defrdnasem-hand v_interp_p1lv_f16 32 "[RDNA2ISA] 12.12 V_INTERP_P1LV_F16: D.f32 = P10.f16_lo * S0.f32 + S2.f16"
  (rdna-d (rdna-interp :p1lv-f16 (rdna-s 0) (rdna-s 2))))
(defrdnasem-hand v_interp_p2_f16 16 "[RDNA2ISA] 12.12 V_INTERP_P2_F16: D.f16 = f16(P20.f16 * S0.f32 + S2.f32)"
  (rdna-d (rdna-interp :p2-f16 (rdna-s 0) (rdna-s 2))))
(defrdnasem-hand v_interp_p2_f16_f32 16 "[AMDMRISA] RDNA 3/4 VINTERP V_INTERP_P2_F16_F32: D.f16 = f16_rne(P20.f16 * S0 + S2)"
  (rdna-d (rdna-interp :p2-f16-f32 (rdna-s 0) (rdna-s 1) (rdna-s 2))))
(defrdnasem-hand v_interp_p2_f32 32 "[RDNA2ISA] 12.11 V_INTERP_P2_F32: D = P20 * S0 + D (or VINTERP fma(S0, S1, S2))"
  (rdna-d (rdna-interp :p2-f32 (rdna-s 0) (rdna-s 1) (rdna-d))))
(defrdnasem-hand v_interp_p2_rtz_f16_f32 16 "[AMDMRISA] RDNA 3/4 VINTERP V_INTERP_P2_RTZ_F16_F32: D.f16 = f16_rtz(P20.f16 * S0 + S2)"
  (rdna-d (rdna-interp :p2-rtz-f16-f32 (rdna-s 0) (rdna-s 1) (rdna-s 2))))
(defrdnasem-hand v_mbcnt_hi_u32_b32 32 "[RDNA2ISA] 12.12 V_MBCNT_HI_U32_B32: popcnt(S0 & ((1 << max(lane-32,0)) - 1)) + S1"
  (rdna-d (wrap 32 (+ (popcnt 32 (if (< (rdna-lane-id) 32) 0 (logand (rdna-s 0) (- (ash 1 (- (rdna-lane-id) 32)) 1)))) (rdna-s 1)))))
(defrdnasem-hand v_mbcnt_lo_u32_b32 32 "[RDNA2ISA] 12.12 V_MBCNT_LO_U32_B32: popcnt(S0 & ((1 << min(lane,32)) - 1)) + S1"
  (rdna-d (wrap 32 (+ (popcnt 32 (logand (rdna-s 0) (- (ash 1 (min 32 (rdna-lane-id))) 1))) (rdna-s 1)))))
(defrdnasem-hand v_movreld_b32 32 "[RDNA2ISA] 12.8 V_MOVRELD_B32: VGPR[dst + M0] = S0"
  (rdna-vgpr-rel :dst 32 (rdna-s 0)))
(defrdnasem-hand v_movrels_b32 32 "[RDNA2ISA] 12.8 V_MOVRELS_B32: D = VGPR[src0 + M0]"
  (rdna-d (rdna-vgpr-rel :src 32 (rdna-s 0))))
(defrdnasem-hand v_movrelsd_2_b32 32 "[RDNA2ISA] 12.8 V_MOVRELSD_2_B32: VGPR[dst + M0[31:16]] = VGPR[src0 + M0[15:0]]"
  (rdna-vgpr-rel :src-dst2 32 (rdna-s 0)))
(defrdnasem-hand v_movrelsd_b32 32 "[RDNA2ISA] 12.8 V_MOVRELSD_B32: VGPR[dst + M0] = VGPR[src0 + M0]"
  (rdna-vgpr-rel :src-dst 32 (rdna-s 0)))
(defrdnasem-hand v_mqsad_pk_u16_u8 64 "[RDNA2ISA] 12.12 V_MQSAD_PK_U16_U8: masked 4-lane packed u16 quad SAD + S2"
  (rdna-d (rdna-mqsad-u8 16 (rdna-s 0) (rdna-s 1) (rdna-s 2))))
(defrdnasem-hand v_mqsad_u32_u8 128 "[RDNA2ISA] 12.12 V_MQSAD_U32_U8: masked 4-lane u32 quad SAD + S2"
  (rdna-d (rdna-mqsad-u8 32 (rdna-s 0) (rdna-s 1) (rdna-s 2))))
(defrdnasem-hand v_permlane16_b32 32 "[RDNA2ISA] 12.12 V_PERMLANE16_B32: cross-lane 16-lane permute using S1/S2 4-bit selectors"
  (rdna-d (rdna-wave-lane :permlane16 (rdna-s 0) (rdna-s 1) (rdna-s 2))))
(defrdnasem-hand v_permlane64_b32 32 "[AMDMRISA] RDNA 3/4 V_PERMLANE64_B32: swap lanes [0..31] with [32..63]"
  (rdna-d (rdna-wave-lane :permlane64 (rdna-s 0))))
(defrdnasem-hand v_permlanex16_b32 32 "[RDNA2ISA] 12.12 V_PERMLANEX16_B32: cross-half 16-lane permute using S1/S2 4-bit selectors"
  (rdna-d (rdna-wave-lane :permlanex16 (rdna-s 0) (rdna-s 1) (rdna-s 2))))
(defrdnasem-hand v_pipeflush 32 "[RDNA2ISA] 12.8 V_PIPEFLUSH: flush vector pipeline"
  (rdna-wait :pipeflush 0))
(defrdnasem-hand v_qsad_pk_u16_u8 64 "[RDNA2ISA] 12.12 V_QSAD_PK_U16_U8: 4-lane packed u16 quad SAD over 8x u8 S0 and 4x u8 S1 + S2"
  (rdna-d (rdna-qsad-u8 (rdna-s 0) (rdna-s 1) (rdna-s 2))))
(defrdnasem-hand v_readfirstlane_b32 32 "[RDNA2ISA] 12.8 V_READFIRSTLANE_B32: SGPR[D] = S0 of lowest active lane"
  (rdna-d (rdna-wave-lane :readfirstlane (rdna-s 0))))
(defrdnasem-hand v_readlane_b32 32 "[RDNA2ISA] 12.12 V_READLANE_B32: SGPR[D] = S0 of lane S1[5:0]"
  (rdna-d (rdna-wave-lane :readlane (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand v_swap_b16 16 "[AMDMRISA] RDNA 3/4 V_SWAP_B16: swap 16-bit halves of VGPR[dst] and VGPR[src0]"
  (rdna-vgpr-rel :swap 16 (rdna-s 0)))
(defrdnasem-hand v_swap_b32 32 "[RDNA2ISA] 12.8 V_SWAP_B32: swap VGPR[dst] and VGPR[src0]"
  (rdna-vgpr-rel :swap 32 (rdna-s 0)))
(defrdnasem-hand v_swaprel_b32 32 "[RDNA2ISA] 12.8 V_SWAPREL_B32: swap VGPR[dst] and VGPR[src0 + M0]"
  (rdna-vgpr-rel :swap-rel 32 (rdna-s 0)))
(defrdnasem-hand v_trig_preop_f64 64 "[RDNA2ISA] 12.12 V_TRIG_PREOP_F64: 53-bit segment S1[4:0] of 2/pi * S0 for f64 range reduction"
  (rdna-d (rdna-trig-preop (rdna-s 0) (ldb (byte 5 0) (rdna-s 1)))))
(defrdnasem-hand v_wmma_bf16_16x16x16_bf16 128 "[AMDMRISA] RDNA 3/4 VOP3P WMMA 16x16x16 bf16->bf16 matrix multiply-accumulate"
  (rdna-d (rdna-wmma :bf16 :bf16 16 16 16 (rdna-s 0) (rdna-s 1) (rdna-s 2))))
(defrdnasem-hand v_wmma_f16_16x16x16_f16 128 "[AMDMRISA] RDNA 3/4 VOP3P WMMA 16x16x16 f16->f16 matrix multiply-accumulate"
  (rdna-d (rdna-wmma :f16 :f16 16 16 16 (rdna-s 0) (rdna-s 1) (rdna-s 2))))
(defrdnasem-hand v_wmma_f32_16x16x16_bf16 256 "[AMDMRISA] RDNA 3/4 VOP3P WMMA 16x16x16 bf16->f32 matrix multiply-accumulate"
  (rdna-d (rdna-wmma :f32 :bf16 16 16 16 (rdna-s 0) (rdna-s 1) (rdna-s 2))))
(defrdnasem-hand v_wmma_f32_16x16x16_f16 256 "[AMDMRISA] RDNA 3/4 VOP3P WMMA 16x16x16 f16->f32 matrix multiply-accumulate"
  (rdna-d (rdna-wmma :f32 :f16 16 16 16 (rdna-s 0) (rdna-s 1) (rdna-s 2))))
(defrdnasem-hand v_wmma_i32_16x16x16_iu4 256 "[AMDMRISA] RDNA 3/4 VOP3P WMMA 16x16x16 i4/u4->i32 matrix multiply-accumulate"
  (rdna-d (rdna-wmma :i32 :iu4 16 16 16 (rdna-s 0) (rdna-s 1) (rdna-s 2))))
(defrdnasem-hand v_wmma_i32_16x16x16_iu8 256 "[AMDMRISA] RDNA 3/4 VOP3P WMMA 16x16x16 i8/u8->i32 matrix multiply-accumulate"
  (rdna-d (rdna-wmma :i32 :iu8 16 16 16 (rdna-s 0) (rdna-s 1) (rdna-s 2))))
(defrdnasem-hand v_writelane_b32 32 "[RDNA2ISA] 12.12 V_WRITELANE_B32: VGPR[D][lane S1[5:0]] = S0"
  (rdna-d (rdna-wave-lane :writelane (rdna-s 0) (rdna-s 1) (rdna-d))))

;; ---- DS local/global data share loads, stores, atomics, lane ops and GWS (172 opcodes) ----
(defrdnasem-hand ds_add_f32 32 "[RDNA2ISA] 12.14 DS_ADD_F32: LDS atomic add (f32)"
  (rdna-ds-atomic :add-f 32 nil (rdna-s 0) (rdna-s 1)))
(defrdnasem-hand ds_add_gs_reg_rtn 64 "[RDNA2ISA] 12.14 DS_ADD_GS_REG_RTN: GS register atomic add-gs-reg"
  (rdna-d (rdna-ds-atomic :add-gs-reg 64 t (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand ds_add_rtn_f32 32 "[RDNA2ISA] 12.14 DS_ADD_RTN_F32: LDS atomic add (f32, rtn)"
  (rdna-d (rdna-ds-atomic :add-f 32 t (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand ds_add_rtn_u32 32 "[RDNA2ISA] 12.14 DS_ADD_RTN_U32: LDS atomic add (u32, rtn)"
  (rdna-d (rdna-ds-atomic :add-u 32 t (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand ds_add_rtn_u64 64 "[RDNA2ISA] 12.14 DS_ADD_RTN_U64: LDS atomic add (u64, rtn)"
  (rdna-d (rdna-ds-atomic :add-u 64 t (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand ds_add_u32 32 "[RDNA2ISA] 12.14 DS_ADD_U32: LDS atomic add (u32)"
  (rdna-ds-atomic :add-u 32 nil (rdna-s 0) (rdna-s 1)))
(defrdnasem-hand ds_add_u64 64 "[RDNA2ISA] 12.14 DS_ADD_U64: LDS atomic add (u64)"
  (rdna-ds-atomic :add-u 64 nil (rdna-s 0) (rdna-s 1)))
(defrdnasem-hand ds_and_b32 32 "[RDNA2ISA] 12.14 DS_AND_B32: LDS atomic and (b32)"
  (rdna-ds-atomic :and 32 nil (rdna-s 0) (rdna-s 1)))
(defrdnasem-hand ds_and_b64 64 "[RDNA2ISA] 12.14 DS_AND_B64: LDS atomic and (b64)"
  (rdna-ds-atomic :and 64 nil (rdna-s 0) (rdna-s 1)))
(defrdnasem-hand ds_and_rtn_b32 32 "[RDNA2ISA] 12.14 DS_AND_RTN_B32: LDS atomic and (b32, rtn)"
  (rdna-d (rdna-ds-atomic :and 32 t (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand ds_and_rtn_b64 64 "[RDNA2ISA] 12.14 DS_AND_RTN_B64: LDS atomic and (b64, rtn)"
  (rdna-d (rdna-ds-atomic :and 64 t (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand ds_append 32 "[RDNA2ISA] 12.14 DS_APPEND: GDS append"
  (rdna-d (rdna-ds-lane :append (rdna-s 0))))
(defrdnasem-hand ds_bpermute_b32 32 "[RDNA2ISA] 12.14 DS_BPERMUTE_B32: cross-lane bpermute"
  (rdna-d (rdna-ds-lane :bpermute (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand ds_bvh_stack_rtn_b32 32 "[AMDMRISA] RDNA 3/4 DS_BVH_STACK_RTN_B32: LDS BVH traversal stack push/pop"
  (rdna-d (rdna-ds-lane :bvh-stack (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand ds_cmpst_b32 32 "[RDNA2ISA] 12.14 DS_CMPST_B32: LDS atomic cmpst (b32)"
  (rdna-ds-atomic :cmpst 32 nil (rdna-s 0) (rdna-s 1) (rdna-s 2)))
(defrdnasem-hand ds_cmpst_b64 64 "[RDNA2ISA] 12.14 DS_CMPST_B64: LDS atomic cmpst (b64)"
  (rdna-ds-atomic :cmpst 64 nil (rdna-s 0) (rdna-s 1) (rdna-s 2)))
(defrdnasem-hand ds_cmpst_f32 32 "[RDNA2ISA] 12.14 DS_CMPST_F32: LDS atomic cmpst (f32)"
  (rdna-ds-atomic :cmpst-f 32 nil (rdna-s 0) (rdna-s 1) (rdna-s 2)))
(defrdnasem-hand ds_cmpst_f64 64 "[RDNA2ISA] 12.14 DS_CMPST_F64: LDS atomic cmpst (f64)"
  (rdna-ds-atomic :cmpst-f 64 nil (rdna-s 0) (rdna-s 1) (rdna-s 2)))
(defrdnasem-hand ds_cmpst_rtn_b32 32 "[RDNA2ISA] 12.14 DS_CMPST_RTN_B32: LDS atomic cmpst (b32, rtn)"
  (rdna-d (rdna-ds-atomic :cmpst 32 t (rdna-s 0) (rdna-s 1) (rdna-s 2))))
(defrdnasem-hand ds_cmpst_rtn_b64 64 "[RDNA2ISA] 12.14 DS_CMPST_RTN_B64: LDS atomic cmpst (b64, rtn)"
  (rdna-d (rdna-ds-atomic :cmpst 64 t (rdna-s 0) (rdna-s 1) (rdna-s 2))))
(defrdnasem-hand ds_cmpst_rtn_f32 32 "[RDNA2ISA] 12.14 DS_CMPST_RTN_F32: LDS atomic cmpst (f32, rtn)"
  (rdna-d (rdna-ds-atomic :cmpst-f 32 t (rdna-s 0) (rdna-s 1) (rdna-s 2))))
(defrdnasem-hand ds_cmpst_rtn_f64 64 "[RDNA2ISA] 12.14 DS_CMPST_RTN_F64: LDS atomic cmpst (f64, rtn)"
  (rdna-d (rdna-ds-atomic :cmpst-f 64 t (rdna-s 0) (rdna-s 1) (rdna-s 2))))
(defrdnasem-hand ds_cmpstore_b32 32 "[RDNA2ISA] 12.14 DS_CMPSTORE_B32: LDS atomic cmpst (b32)"
  (rdna-ds-atomic :cmpst 32 nil (rdna-s 0) (rdna-s 1) (rdna-s 2)))
(defrdnasem-hand ds_cmpstore_b64 64 "[RDNA2ISA] 12.14 DS_CMPSTORE_B64: LDS atomic cmpst (b64)"
  (rdna-ds-atomic :cmpst 64 nil (rdna-s 0) (rdna-s 1) (rdna-s 2)))
(defrdnasem-hand ds_cmpstore_f32 32 "[RDNA2ISA] 12.14 DS_CMPSTORE_F32: LDS atomic cmpst (f32)"
  (rdna-ds-atomic :cmpst-f 32 nil (rdna-s 0) (rdna-s 1) (rdna-s 2)))
(defrdnasem-hand ds_cmpstore_f64 64 "[RDNA2ISA] 12.14 DS_CMPSTORE_F64: LDS atomic cmpst (f64)"
  (rdna-ds-atomic :cmpst-f 64 nil (rdna-s 0) (rdna-s 1) (rdna-s 2)))
(defrdnasem-hand ds_cmpstore_rtn_b32 32 "[RDNA2ISA] 12.14 DS_CMPSTORE_RTN_B32: LDS atomic cmpst (b32, rtn)"
  (rdna-d (rdna-ds-atomic :cmpst 32 t (rdna-s 0) (rdna-s 1) (rdna-s 2))))
(defrdnasem-hand ds_cmpstore_rtn_b64 64 "[RDNA2ISA] 12.14 DS_CMPSTORE_RTN_B64: LDS atomic cmpst (b64, rtn)"
  (rdna-d (rdna-ds-atomic :cmpst 64 t (rdna-s 0) (rdna-s 1) (rdna-s 2))))
(defrdnasem-hand ds_cmpstore_rtn_f32 32 "[RDNA2ISA] 12.14 DS_CMPSTORE_RTN_F32: LDS atomic cmpst (f32, rtn)"
  (rdna-d (rdna-ds-atomic :cmpst-f 32 t (rdna-s 0) (rdna-s 1) (rdna-s 2))))
(defrdnasem-hand ds_cmpstore_rtn_f64 64 "[RDNA2ISA] 12.14 DS_CMPSTORE_RTN_F64: LDS atomic cmpst (f64, rtn)"
  (rdna-d (rdna-ds-atomic :cmpst-f 64 t (rdna-s 0) (rdna-s 1) (rdna-s 2))))
(defrdnasem-hand ds_condxchg32_rtn_b64 64 "[RDNA2ISA] 12.14 DS_CONDXCHG32_RTN_B64: conditional 32-bit exchange on 64-bit LDS word"
  (rdna-d (rdna-ds-atomic :condxchg32 64 t (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand ds_consume 32 "[RDNA2ISA] 12.14 DS_CONSUME: GDS consume"
  (rdna-d (rdna-ds-lane :consume (rdna-s 0))))
(defrdnasem-hand ds_dec_rtn_u32 32 "[RDNA2ISA] 12.14 DS_DEC_RTN_U32: LDS atomic dec (u32, rtn)"
  (rdna-d (rdna-ds-atomic :dec 32 t (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand ds_dec_rtn_u64 64 "[RDNA2ISA] 12.14 DS_DEC_RTN_U64: LDS atomic dec (u64, rtn)"
  (rdna-d (rdna-ds-atomic :dec 64 t (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand ds_dec_u32 32 "[RDNA2ISA] 12.14 DS_DEC_U32: LDS atomic dec (u32)"
  (rdna-ds-atomic :dec 32 nil (rdna-s 0) (rdna-s 1)))
(defrdnasem-hand ds_dec_u64 64 "[RDNA2ISA] 12.14 DS_DEC_U64: LDS atomic dec (u64)"
  (rdna-ds-atomic :dec 64 nil (rdna-s 0) (rdna-s 1)))
(defrdnasem-hand ds_gws_barrier 32 "[RDNA2ISA] 12.14 DS_GWS_BARRIER: GDS global wave sync barrier"
  (rdna-ds-gws :barrier (rdna-s 0)))
(defrdnasem-hand ds_gws_init 32 "[RDNA2ISA] 12.14 DS_GWS_INIT: GDS global wave sync init"
  (rdna-ds-gws :init (rdna-s 0)))
(defrdnasem-hand ds_gws_sema_br 32 "[RDNA2ISA] 12.14 DS_GWS_SEMA_BR: GDS global wave sync sema-br"
  (rdna-ds-gws :sema-br (rdna-s 0)))
(defrdnasem-hand ds_gws_sema_p 32 "[RDNA2ISA] 12.14 DS_GWS_SEMA_P: GDS global wave sync sema-p"
  (rdna-ds-gws :sema-p (rdna-s 0)))
(defrdnasem-hand ds_gws_sema_release_all 32 "[RDNA2ISA] 12.14 DS_GWS_SEMA_RELEASE_ALL: GDS global wave sync sema-release-all"
  (rdna-ds-gws :sema-release-all (rdna-s 0)))
(defrdnasem-hand ds_gws_sema_v 32 "[RDNA2ISA] 12.14 DS_GWS_SEMA_V: GDS global wave sync sema-v"
  (rdna-ds-gws :sema-v (rdna-s 0)))
(defrdnasem-hand ds_inc_rtn_u32 32 "[RDNA2ISA] 12.14 DS_INC_RTN_U32: LDS atomic inc (u32, rtn)"
  (rdna-d (rdna-ds-atomic :inc 32 t (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand ds_inc_rtn_u64 64 "[RDNA2ISA] 12.14 DS_INC_RTN_U64: LDS atomic inc (u64, rtn)"
  (rdna-d (rdna-ds-atomic :inc 64 t (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand ds_inc_u32 32 "[RDNA2ISA] 12.14 DS_INC_U32: LDS atomic inc (u32)"
  (rdna-ds-atomic :inc 32 nil (rdna-s 0) (rdna-s 1)))
(defrdnasem-hand ds_inc_u64 64 "[RDNA2ISA] 12.14 DS_INC_U64: LDS atomic inc (u64)"
  (rdna-ds-atomic :inc 64 nil (rdna-s 0) (rdna-s 1)))
(defrdnasem-hand ds_load_2addr_b32 64 "[RDNA2ISA] 12.14 DS_LOAD_2ADDR_B32: LDS load 2addr_b32"
  (rdna-d (rdna-ds-load :2addr 32 2 :none nil 1)))
(defrdnasem-hand ds_load_2addr_b64 128 "[RDNA2ISA] 12.14 DS_LOAD_2ADDR_B64: LDS load 2addr_b64"
  (rdna-d (rdna-ds-load :2addr 64 2 :none nil 1)))
(defrdnasem-hand ds_load_2addr_stride64_b32 64 "[RDNA2ISA] 12.14 DS_LOAD_2ADDR_STRIDE64_B32: LDS load 2addr_stride64_b32"
  (rdna-d (rdna-ds-load :2addr 32 2 :none nil 64)))
(defrdnasem-hand ds_load_2addr_stride64_b64 128 "[RDNA2ISA] 12.14 DS_LOAD_2ADDR_STRIDE64_B64: LDS load 2addr_stride64_b64"
  (rdna-d (rdna-ds-load :2addr 64 2 :none nil 64)))
(defrdnasem-hand ds_load_addtid_b32 32 "[RDNA2ISA] 12.14 DS_LOAD_ADDTID_B32: LDS load addtid_b32"
  (rdna-d (rdna-ds-load :addtid 32 1 :none nil nil)))
(defrdnasem-hand ds_load_b128 128 "[RDNA2ISA] 12.14 DS_LOAD_B128: LDS load b128"
  (rdna-d (rdna-ds-load :b128 128 4 :none nil nil)))
(defrdnasem-hand ds_load_b32 32 "[RDNA2ISA] 12.14 DS_LOAD_B32: LDS load b32"
  (rdna-d (rdna-ds-load :b32 32 1 :none nil nil)))
(defrdnasem-hand ds_load_b64 64 "[RDNA2ISA] 12.14 DS_LOAD_B64: LDS load b64"
  (rdna-d (rdna-ds-load :b64 64 2 :none nil nil)))
(defrdnasem-hand ds_load_b96 96 "[RDNA2ISA] 12.14 DS_LOAD_B96: LDS load b96"
  (rdna-d (rdna-ds-load :b96 96 3 :none nil nil)))
(defrdnasem-hand ds_load_i16 32 "[RDNA2ISA] 12.14 DS_LOAD_I16: LDS load i16"
  (rdna-d (rdna-ds-load :i16 16 1 :sext nil nil)))
(defrdnasem-hand ds_load_i8 32 "[RDNA2ISA] 12.14 DS_LOAD_I8: LDS load i8"
  (rdna-d (rdna-ds-load :i8 8 1 :sext nil nil)))
(defrdnasem-hand ds_load_i8_d16 32 "[RDNA2ISA] 12.14 DS_LOAD_I8_D16: LDS load i8_d16"
  (rdna-d (rdna-ds-load :i8 8 1 :sext :lo nil)))
(defrdnasem-hand ds_load_i8_d16_hi 32 "[RDNA2ISA] 12.14 DS_LOAD_I8_D16_HI: LDS load i8_d16_hi"
  (rdna-d (rdna-ds-load :i8 8 1 :sext :hi nil)))
(defrdnasem-hand ds_load_u16 32 "[RDNA2ISA] 12.14 DS_LOAD_U16: LDS load u16"
  (rdna-d (rdna-ds-load :u16 16 1 :zext nil nil)))
(defrdnasem-hand ds_load_u16_d16 32 "[RDNA2ISA] 12.14 DS_LOAD_U16_D16: LDS load u16_d16"
  (rdna-d (rdna-ds-load :u16 16 1 :zext :lo nil)))
(defrdnasem-hand ds_load_u16_d16_hi 32 "[RDNA2ISA] 12.14 DS_LOAD_U16_D16_HI: LDS load u16_d16_hi"
  (rdna-d (rdna-ds-load :u16 16 1 :zext :hi nil)))
(defrdnasem-hand ds_load_u8 32 "[RDNA2ISA] 12.14 DS_LOAD_U8: LDS load u8"
  (rdna-d (rdna-ds-load :u8 8 1 :zext nil nil)))
(defrdnasem-hand ds_load_u8_d16 32 "[RDNA2ISA] 12.14 DS_LOAD_U8_D16: LDS load u8_d16"
  (rdna-d (rdna-ds-load :u8 8 1 :zext :lo nil)))
(defrdnasem-hand ds_load_u8_d16_hi 32 "[RDNA2ISA] 12.14 DS_LOAD_U8_D16_HI: LDS load u8_d16_hi"
  (rdna-d (rdna-ds-load :u8 8 1 :zext :hi nil)))
(defrdnasem-hand ds_max_f32 32 "[RDNA2ISA] 12.14 DS_MAX_F32: LDS atomic max (f32)"
  (rdna-ds-atomic :max-f 32 nil (rdna-s 0) (rdna-s 1)))
(defrdnasem-hand ds_max_f64 64 "[RDNA2ISA] 12.14 DS_MAX_F64: LDS atomic max (f64)"
  (rdna-ds-atomic :max-f 64 nil (rdna-s 0) (rdna-s 1)))
(defrdnasem-hand ds_max_i32 32 "[RDNA2ISA] 12.14 DS_MAX_I32: LDS atomic max (i32)"
  (rdna-ds-atomic :max-i 32 nil (rdna-s 0) (rdna-s 1)))
(defrdnasem-hand ds_max_i64 64 "[RDNA2ISA] 12.14 DS_MAX_I64: LDS atomic max (i64)"
  (rdna-ds-atomic :max-i 64 nil (rdna-s 0) (rdna-s 1)))
(defrdnasem-hand ds_max_rtn_f32 32 "[RDNA2ISA] 12.14 DS_MAX_RTN_F32: LDS atomic max (f32, rtn)"
  (rdna-d (rdna-ds-atomic :max-f 32 t (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand ds_max_rtn_f64 64 "[RDNA2ISA] 12.14 DS_MAX_RTN_F64: LDS atomic max (f64, rtn)"
  (rdna-d (rdna-ds-atomic :max-f 64 t (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand ds_max_rtn_i32 32 "[RDNA2ISA] 12.14 DS_MAX_RTN_I32: LDS atomic max (i32, rtn)"
  (rdna-d (rdna-ds-atomic :max-i 32 t (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand ds_max_rtn_i64 64 "[RDNA2ISA] 12.14 DS_MAX_RTN_I64: LDS atomic max (i64, rtn)"
  (rdna-d (rdna-ds-atomic :max-i 64 t (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand ds_max_rtn_u32 32 "[RDNA2ISA] 12.14 DS_MAX_RTN_U32: LDS atomic max (u32, rtn)"
  (rdna-d (rdna-ds-atomic :max-u 32 t (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand ds_max_rtn_u64 64 "[RDNA2ISA] 12.14 DS_MAX_RTN_U64: LDS atomic max (u64, rtn)"
  (rdna-d (rdna-ds-atomic :max-u 64 t (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand ds_max_u32 32 "[RDNA2ISA] 12.14 DS_MAX_U32: LDS atomic max (u32)"
  (rdna-ds-atomic :max-u 32 nil (rdna-s 0) (rdna-s 1)))
(defrdnasem-hand ds_max_u64 64 "[RDNA2ISA] 12.14 DS_MAX_U64: LDS atomic max (u64)"
  (rdna-ds-atomic :max-u 64 nil (rdna-s 0) (rdna-s 1)))
(defrdnasem-hand ds_min_f32 32 "[RDNA2ISA] 12.14 DS_MIN_F32: LDS atomic min (f32)"
  (rdna-ds-atomic :min-f 32 nil (rdna-s 0) (rdna-s 1)))
(defrdnasem-hand ds_min_f64 64 "[RDNA2ISA] 12.14 DS_MIN_F64: LDS atomic min (f64)"
  (rdna-ds-atomic :min-f 64 nil (rdna-s 0) (rdna-s 1)))
(defrdnasem-hand ds_min_i32 32 "[RDNA2ISA] 12.14 DS_MIN_I32: LDS atomic min (i32)"
  (rdna-ds-atomic :min-i 32 nil (rdna-s 0) (rdna-s 1)))
(defrdnasem-hand ds_min_i64 64 "[RDNA2ISA] 12.14 DS_MIN_I64: LDS atomic min (i64)"
  (rdna-ds-atomic :min-i 64 nil (rdna-s 0) (rdna-s 1)))
(defrdnasem-hand ds_min_rtn_f32 32 "[RDNA2ISA] 12.14 DS_MIN_RTN_F32: LDS atomic min (f32, rtn)"
  (rdna-d (rdna-ds-atomic :min-f 32 t (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand ds_min_rtn_f64 64 "[RDNA2ISA] 12.14 DS_MIN_RTN_F64: LDS atomic min (f64, rtn)"
  (rdna-d (rdna-ds-atomic :min-f 64 t (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand ds_min_rtn_i32 32 "[RDNA2ISA] 12.14 DS_MIN_RTN_I32: LDS atomic min (i32, rtn)"
  (rdna-d (rdna-ds-atomic :min-i 32 t (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand ds_min_rtn_i64 64 "[RDNA2ISA] 12.14 DS_MIN_RTN_I64: LDS atomic min (i64, rtn)"
  (rdna-d (rdna-ds-atomic :min-i 64 t (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand ds_min_rtn_u32 32 "[RDNA2ISA] 12.14 DS_MIN_RTN_U32: LDS atomic min (u32, rtn)"
  (rdna-d (rdna-ds-atomic :min-u 32 t (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand ds_min_rtn_u64 64 "[RDNA2ISA] 12.14 DS_MIN_RTN_U64: LDS atomic min (u64, rtn)"
  (rdna-d (rdna-ds-atomic :min-u 64 t (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand ds_min_u32 32 "[RDNA2ISA] 12.14 DS_MIN_U32: LDS atomic min (u32)"
  (rdna-ds-atomic :min-u 32 nil (rdna-s 0) (rdna-s 1)))
(defrdnasem-hand ds_min_u64 64 "[RDNA2ISA] 12.14 DS_MIN_U64: LDS atomic min (u64)"
  (rdna-ds-atomic :min-u 64 nil (rdna-s 0) (rdna-s 1)))
(defrdnasem-hand ds_mskor_b32 32 "[RDNA2ISA] 12.14 DS_MSKOR_B32: LDS atomic mskor (b32)"
  (rdna-ds-atomic :mskor 32 nil (rdna-s 0) (rdna-s 1) (rdna-s 2)))
(defrdnasem-hand ds_mskor_b64 64 "[RDNA2ISA] 12.14 DS_MSKOR_B64: LDS atomic mskor (b64)"
  (rdna-ds-atomic :mskor 64 nil (rdna-s 0) (rdna-s 1) (rdna-s 2)))
(defrdnasem-hand ds_mskor_rtn_b32 32 "[RDNA2ISA] 12.14 DS_MSKOR_RTN_B32: LDS atomic mskor (b32, rtn)"
  (rdna-d (rdna-ds-atomic :mskor 32 t (rdna-s 0) (rdna-s 1) (rdna-s 2))))
(defrdnasem-hand ds_mskor_rtn_b64 64 "[RDNA2ISA] 12.14 DS_MSKOR_RTN_B64: LDS atomic mskor (b64, rtn)"
  (rdna-d (rdna-ds-atomic :mskor 64 t (rdna-s 0) (rdna-s 1) (rdna-s 2))))
(defrdnasem-hand ds_nop 32 "[RDNA2ISA] 12.14 DS_NOP: LDS no-op"
  (rdna-ds-lane :nop))
(defrdnasem-hand ds_or_b32 32 "[RDNA2ISA] 12.14 DS_OR_B32: LDS atomic or (b32)"
  (rdna-ds-atomic :or 32 nil (rdna-s 0) (rdna-s 1)))
(defrdnasem-hand ds_or_b64 64 "[RDNA2ISA] 12.14 DS_OR_B64: LDS atomic or (b64)"
  (rdna-ds-atomic :or 64 nil (rdna-s 0) (rdna-s 1)))
(defrdnasem-hand ds_or_rtn_b32 32 "[RDNA2ISA] 12.14 DS_OR_RTN_B32: LDS atomic or (b32, rtn)"
  (rdna-d (rdna-ds-atomic :or 32 t (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand ds_or_rtn_b64 64 "[RDNA2ISA] 12.14 DS_OR_RTN_B64: LDS atomic or (b64, rtn)"
  (rdna-d (rdna-ds-atomic :or 64 t (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand ds_ordered_count 32 "[RDNA2ISA] 12.14 DS_ORDERED_COUNT: GDS ordered-count"
  (rdna-d (rdna-ds-lane :ordered-count (rdna-s 0))))
(defrdnasem-hand ds_permute_b32 32 "[RDNA2ISA] 12.14 DS_PERMUTE_B32: cross-lane permute"
  (rdna-d (rdna-ds-lane :permute (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand ds_read2_b32 64 "[RDNA2ISA] 12.14 DS_READ2_B32: dual-address LDS load (stride 1)"
  (rdna-d (rdna-ds-load :2addr 32 2 :none nil 1)))
(defrdnasem-hand ds_read2_b64 128 "[RDNA2ISA] 12.14 DS_READ2_B64: dual-address LDS load (stride 1)"
  (rdna-d (rdna-ds-load :2addr 64 2 :none nil 1)))
(defrdnasem-hand ds_read2st64_b32 64 "[RDNA2ISA] 12.14 DS_READ2ST64_B32: dual-address LDS load (stride 64)"
  (rdna-d (rdna-ds-load :2addr 32 2 :none nil 64)))
(defrdnasem-hand ds_read2st64_b64 128 "[RDNA2ISA] 12.14 DS_READ2ST64_B64: dual-address LDS load (stride 64)"
  (rdna-d (rdna-ds-load :2addr 64 2 :none nil 64)))
(defrdnasem-hand ds_read_addtid_b32 32 "[RDNA2ISA] 12.14 DS_READ_ADDTID_B32: LDS load addtid_b32"
  (rdna-d (rdna-ds-load :addtid 32 1 :none nil nil)))
(defrdnasem-hand ds_read_b128 128 "[RDNA2ISA] 12.14 DS_READ_B128: LDS load b128"
  (rdna-d (rdna-ds-load :b128 128 4 :none nil nil)))
(defrdnasem-hand ds_read_b32 32 "[RDNA2ISA] 12.14 DS_READ_B32: LDS load b32"
  (rdna-d (rdna-ds-load :b32 32 1 :none nil nil)))
(defrdnasem-hand ds_read_b64 64 "[RDNA2ISA] 12.14 DS_READ_B64: LDS load b64"
  (rdna-d (rdna-ds-load :b64 64 2 :none nil nil)))
(defrdnasem-hand ds_read_b96 96 "[RDNA2ISA] 12.14 DS_READ_B96: LDS load b96"
  (rdna-d (rdna-ds-load :b96 96 3 :none nil nil)))
(defrdnasem-hand ds_read_i16 32 "[RDNA2ISA] 12.14 DS_READ_I16: LDS load i16"
  (rdna-d (rdna-ds-load :i16 16 1 :sext nil nil)))
(defrdnasem-hand ds_read_i8 32 "[RDNA2ISA] 12.14 DS_READ_I8: LDS load i8"
  (rdna-d (rdna-ds-load :i8 8 1 :sext nil nil)))
(defrdnasem-hand ds_read_i8_d16 32 "[RDNA2ISA] 12.14 DS_READ_I8_D16: LDS load i8_d16"
  (rdna-d (rdna-ds-load :i8 8 1 :sext :lo nil)))
(defrdnasem-hand ds_read_i8_d16_hi 32 "[RDNA2ISA] 12.14 DS_READ_I8_D16_HI: LDS load i8_d16_hi"
  (rdna-d (rdna-ds-load :i8 8 1 :sext :hi nil)))
(defrdnasem-hand ds_read_u16 32 "[RDNA2ISA] 12.14 DS_READ_U16: LDS load u16"
  (rdna-d (rdna-ds-load :u16 16 1 :zext nil nil)))
(defrdnasem-hand ds_read_u16_d16 32 "[RDNA2ISA] 12.14 DS_READ_U16_D16: LDS load u16_d16"
  (rdna-d (rdna-ds-load :u16 16 1 :zext :lo nil)))
(defrdnasem-hand ds_read_u16_d16_hi 32 "[RDNA2ISA] 12.14 DS_READ_U16_D16_HI: LDS load u16_d16_hi"
  (rdna-d (rdna-ds-load :u16 16 1 :zext :hi nil)))
(defrdnasem-hand ds_read_u8 32 "[RDNA2ISA] 12.14 DS_READ_U8: LDS load u8"
  (rdna-d (rdna-ds-load :u8 8 1 :zext nil nil)))
(defrdnasem-hand ds_read_u8_d16 32 "[RDNA2ISA] 12.14 DS_READ_U8_D16: LDS load u8_d16"
  (rdna-d (rdna-ds-load :u8 8 1 :zext :lo nil)))
(defrdnasem-hand ds_read_u8_d16_hi 32 "[RDNA2ISA] 12.14 DS_READ_U8_D16_HI: LDS load u8_d16_hi"
  (rdna-d (rdna-ds-load :u8 8 1 :zext :hi nil)))
(defrdnasem-hand ds_rsub_rtn_u32 32 "[RDNA2ISA] 12.14 DS_RSUB_RTN_U32: LDS atomic rsub (u32, rtn)"
  (rdna-d (rdna-ds-atomic :rsub 32 t (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand ds_rsub_rtn_u64 64 "[RDNA2ISA] 12.14 DS_RSUB_RTN_U64: LDS atomic rsub (u64, rtn)"
  (rdna-d (rdna-ds-atomic :rsub 64 t (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand ds_rsub_u32 32 "[RDNA2ISA] 12.14 DS_RSUB_U32: LDS atomic rsub (u32)"
  (rdna-ds-atomic :rsub 32 nil (rdna-s 0) (rdna-s 1)))
(defrdnasem-hand ds_rsub_u64 64 "[RDNA2ISA] 12.14 DS_RSUB_U64: LDS atomic rsub (u64)"
  (rdna-ds-atomic :rsub 64 nil (rdna-s 0) (rdna-s 1)))
(defrdnasem-hand ds_store_2addr_b32 64 "[RDNA2ISA] 12.14 DS_STORE_2ADDR_B32: LDS store 2addr_b32"
  (rdna-ds-store :2addr 32 2 nil 1))
(defrdnasem-hand ds_store_2addr_b64 128 "[RDNA2ISA] 12.14 DS_STORE_2ADDR_B64: LDS store 2addr_b64"
  (rdna-ds-store :2addr 64 2 nil 1))
(defrdnasem-hand ds_store_2addr_stride64_b32 64 "[RDNA2ISA] 12.14 DS_STORE_2ADDR_STRIDE64_B32: LDS store 2addr_stride64_b32"
  (rdna-ds-store :2addr 32 2 nil 64))
(defrdnasem-hand ds_store_2addr_stride64_b64 128 "[RDNA2ISA] 12.14 DS_STORE_2ADDR_STRIDE64_B64: LDS store 2addr_stride64_b64"
  (rdna-ds-store :2addr 64 2 nil 64))
(defrdnasem-hand ds_store_addtid_b32 32 "[RDNA2ISA] 12.14 DS_STORE_ADDTID_B32: LDS store addtid_b32"
  (rdna-ds-store :addtid 32 1 nil nil))
(defrdnasem-hand ds_store_b128 128 "[RDNA2ISA] 12.14 DS_STORE_B128: LDS store b128"
  (rdna-ds-store :b128 128 4 nil nil))
(defrdnasem-hand ds_store_b16 16 "[RDNA2ISA] 12.14 DS_STORE_B16: LDS store b16"
  (rdna-ds-store :b16 16 1 nil nil))
(defrdnasem-hand ds_store_b16_d16_hi 16 "[RDNA2ISA] 12.14 DS_STORE_B16_D16_HI: LDS store b16_d16_hi"
  (rdna-ds-store :b16 16 1 :hi nil))
(defrdnasem-hand ds_store_b32 32 "[RDNA2ISA] 12.14 DS_STORE_B32: LDS store b32"
  (rdna-ds-store :b32 32 1 nil nil))
(defrdnasem-hand ds_store_b64 64 "[RDNA2ISA] 12.14 DS_STORE_B64: LDS store b64"
  (rdna-ds-store :b64 64 2 nil nil))
(defrdnasem-hand ds_store_b8 8 "[RDNA2ISA] 12.14 DS_STORE_B8: LDS store b8"
  (rdna-ds-store :b8 8 1 nil nil))
(defrdnasem-hand ds_store_b8_d16_hi 8 "[RDNA2ISA] 12.14 DS_STORE_B8_D16_HI: LDS store b8_d16_hi"
  (rdna-ds-store :b8 8 1 :hi nil))
(defrdnasem-hand ds_store_b96 96 "[RDNA2ISA] 12.14 DS_STORE_B96: LDS store b96"
  (rdna-ds-store :b96 96 3 nil nil))
(defrdnasem-hand ds_storexchg_2addr_rtn_b32 64 "[RDNA2ISA] 12.14 DS_STOREXCHG_2ADDR_RTN_B32: LDS exchange returning old value"
  (rdna-d (rdna-ds-atomic :wrxchg2 32 t (rdna-s 0) (rdna-s 1) 1)))
(defrdnasem-hand ds_storexchg_2addr_rtn_b64 128 "[RDNA2ISA] 12.14 DS_STOREXCHG_2ADDR_RTN_B64: LDS exchange returning old value"
  (rdna-d (rdna-ds-atomic :wrxchg2 64 t (rdna-s 0) (rdna-s 1) 1)))
(defrdnasem-hand ds_storexchg_2addr_stride64_rtn_b32 64 "[RDNA2ISA] 12.14 DS_STOREXCHG_2ADDR_STRIDE64_RTN_B32: LDS exchange returning old value"
  (rdna-d (rdna-ds-atomic :wrxchg2 32 t (rdna-s 0) (rdna-s 1) 64)))
(defrdnasem-hand ds_storexchg_2addr_stride64_rtn_b64 128 "[RDNA2ISA] 12.14 DS_STOREXCHG_2ADDR_STRIDE64_RTN_B64: LDS exchange returning old value"
  (rdna-d (rdna-ds-atomic :wrxchg2 64 t (rdna-s 0) (rdna-s 1) 64)))
(defrdnasem-hand ds_storexchg_rtn_b32 32 "[RDNA2ISA] 12.14 DS_STOREXCHG_RTN_B32: LDS exchange returning old value"
  (rdna-d (rdna-ds-atomic :wrxchg 32 t (rdna-s 0) (rdna-s 1) 0)))
(defrdnasem-hand ds_storexchg_rtn_b64 64 "[RDNA2ISA] 12.14 DS_STOREXCHG_RTN_B64: LDS exchange returning old value"
  (rdna-d (rdna-ds-atomic :wrxchg 64 t (rdna-s 0) (rdna-s 1) 0)))
(defrdnasem-hand ds_sub_gs_reg_rtn 64 "[RDNA2ISA] 12.14 DS_SUB_GS_REG_RTN: GS register atomic sub-gs-reg"
  (rdna-d (rdna-ds-atomic :sub-gs-reg 64 t (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand ds_sub_rtn_u32 32 "[RDNA2ISA] 12.14 DS_SUB_RTN_U32: LDS atomic sub (u32, rtn)"
  (rdna-d (rdna-ds-atomic :sub 32 t (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand ds_sub_rtn_u64 64 "[RDNA2ISA] 12.14 DS_SUB_RTN_U64: LDS atomic sub (u64, rtn)"
  (rdna-d (rdna-ds-atomic :sub 64 t (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand ds_sub_u32 32 "[RDNA2ISA] 12.14 DS_SUB_U32: LDS atomic sub (u32)"
  (rdna-ds-atomic :sub 32 nil (rdna-s 0) (rdna-s 1)))
(defrdnasem-hand ds_sub_u64 64 "[RDNA2ISA] 12.14 DS_SUB_U64: LDS atomic sub (u64)"
  (rdna-ds-atomic :sub 64 nil (rdna-s 0) (rdna-s 1)))
(defrdnasem-hand ds_swizzle_b32 32 "[RDNA2ISA] 12.14 DS_SWIZZLE_B32: cross-lane swizzle"
  (rdna-d (rdna-ds-lane :swizzle (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand ds_wrap_rtn_b32 32 "[RDNA2ISA] 12.14 DS_WRAP_RTN_B32: LDS wrap-add returning old value"
  (rdna-d (rdna-ds-atomic :wrap 32 t (rdna-s 0) (rdna-s 1) (rdna-s 2))))
(defrdnasem-hand ds_write2_b32 64 "[RDNA2ISA] 12.14 DS_WRITE2_B32: dual-address LDS store (stride 1)"
  (rdna-ds-store :2addr 32 2 nil 1))
(defrdnasem-hand ds_write2_b64 128 "[RDNA2ISA] 12.14 DS_WRITE2_B64: dual-address LDS store (stride 1)"
  (rdna-ds-store :2addr 64 2 nil 1))
(defrdnasem-hand ds_write2st64_b32 64 "[RDNA2ISA] 12.14 DS_WRITE2ST64_B32: dual-address LDS store (stride 64)"
  (rdna-ds-store :2addr 32 2 nil 64))
(defrdnasem-hand ds_write2st64_b64 128 "[RDNA2ISA] 12.14 DS_WRITE2ST64_B64: dual-address LDS store (stride 64)"
  (rdna-ds-store :2addr 64 2 nil 64))
(defrdnasem-hand ds_write_addtid_b32 32 "[RDNA2ISA] 12.14 DS_WRITE_ADDTID_B32: LDS store addtid_b32"
  (rdna-ds-store :addtid 32 1 nil nil))
(defrdnasem-hand ds_write_b128 128 "[RDNA2ISA] 12.14 DS_WRITE_B128: LDS store b128"
  (rdna-ds-store :b128 128 4 nil nil))
(defrdnasem-hand ds_write_b16 16 "[RDNA2ISA] 12.14 DS_WRITE_B16: LDS store b16"
  (rdna-ds-store :b16 16 1 nil nil))
(defrdnasem-hand ds_write_b16_d16_hi 16 "[RDNA2ISA] 12.14 DS_WRITE_B16_D16_HI: LDS store b16_d16_hi"
  (rdna-ds-store :b16 16 1 :hi nil))
(defrdnasem-hand ds_write_b32 32 "[RDNA2ISA] 12.14 DS_WRITE_B32: LDS store b32"
  (rdna-ds-store :b32 32 1 nil nil))
(defrdnasem-hand ds_write_b64 64 "[RDNA2ISA] 12.14 DS_WRITE_B64: LDS store b64"
  (rdna-ds-store :b64 64 2 nil nil))
(defrdnasem-hand ds_write_b8 8 "[RDNA2ISA] 12.14 DS_WRITE_B8: LDS store b8"
  (rdna-ds-store :b8 8 1 nil nil))
(defrdnasem-hand ds_write_b8_d16_hi 8 "[RDNA2ISA] 12.14 DS_WRITE_B8_D16_HI: LDS store b8_d16_hi"
  (rdna-ds-store :b8 8 1 :hi nil))
(defrdnasem-hand ds_write_b96 96 "[RDNA2ISA] 12.14 DS_WRITE_B96: LDS store b96"
  (rdna-ds-store :b96 96 3 nil nil))
(defrdnasem-hand ds_wrxchg2_rtn_b32 64 "[RDNA2ISA] 12.14 DS_WRXCHG2_RTN_B32: LDS exchange returning old value"
  (rdna-d (rdna-ds-atomic :wrxchg2 32 t (rdna-s 0) (rdna-s 1) 1)))
(defrdnasem-hand ds_wrxchg2_rtn_b64 128 "[RDNA2ISA] 12.14 DS_WRXCHG2_RTN_B64: LDS exchange returning old value"
  (rdna-d (rdna-ds-atomic :wrxchg2 64 t (rdna-s 0) (rdna-s 1) 1)))
(defrdnasem-hand ds_wrxchg2st64_rtn_b32 64 "[RDNA2ISA] 12.14 DS_WRXCHG2ST64_RTN_B32: LDS exchange returning old value"
  (rdna-d (rdna-ds-atomic :wrxchg2 32 t (rdna-s 0) (rdna-s 1) 64)))
(defrdnasem-hand ds_wrxchg2st64_rtn_b64 128 "[RDNA2ISA] 12.14 DS_WRXCHG2ST64_RTN_B64: LDS exchange returning old value"
  (rdna-d (rdna-ds-atomic :wrxchg2 64 t (rdna-s 0) (rdna-s 1) 64)))
(defrdnasem-hand ds_wrxchg_rtn_b32 32 "[RDNA2ISA] 12.14 DS_WRXCHG_RTN_B32: LDS exchange returning old value"
  (rdna-d (rdna-ds-atomic :wrxchg 32 t (rdna-s 0) (rdna-s 1) 0)))
(defrdnasem-hand ds_wrxchg_rtn_b64 64 "[RDNA2ISA] 12.14 DS_WRXCHG_RTN_B64: LDS exchange returning old value"
  (rdna-d (rdna-ds-atomic :wrxchg 64 t (rdna-s 0) (rdna-s 1) 0)))
(defrdnasem-hand ds_xor_b32 32 "[RDNA2ISA] 12.14 DS_XOR_B32: LDS atomic xor (b32)"
  (rdna-ds-atomic :xor 32 nil (rdna-s 0) (rdna-s 1)))
(defrdnasem-hand ds_xor_b64 64 "[RDNA2ISA] 12.14 DS_XOR_B64: LDS atomic xor (b64)"
  (rdna-ds-atomic :xor 64 nil (rdna-s 0) (rdna-s 1)))
(defrdnasem-hand ds_xor_rtn_b32 32 "[RDNA2ISA] 12.14 DS_XOR_RTN_B32: LDS atomic xor (b32, rtn)"
  (rdna-d (rdna-ds-atomic :xor 32 t (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand ds_xor_rtn_b64 64 "[RDNA2ISA] 12.14 DS_XOR_RTN_B64: LDS atomic xor (b64, rtn)"
  (rdna-d (rdna-ds-atomic :xor 64 t (rdna-s 0) (rdna-s 1))))

;; ---- GLOBAL address-space loads, stores and atomics (112 opcodes) ----
(defrdnasem-hand global_atomic_add 32 "[RDNA2ISA] GLOBAL_ATOMIC_ADD: global 32-bit atomic add"
  (rdna-d (rdna-mem-atomic :global :add 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_add_f32 32 "[RDNA2ISA] GLOBAL_ATOMIC_ADD_F32: global 32-bit atomic fadd"
  (rdna-d (rdna-mem-atomic :global :fadd 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_add_u32 32 "[RDNA2ISA] GLOBAL_ATOMIC_ADD_U32: global 32-bit atomic add"
  (rdna-d (rdna-mem-atomic :global :add 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_add_u64 64 "[RDNA2ISA] GLOBAL_ATOMIC_ADD_U64: global 64-bit atomic add"
  (rdna-d (rdna-mem-atomic :global :add 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_add_x2 64 "[RDNA2ISA] GLOBAL_ATOMIC_ADD_X2: global 64-bit atomic add"
  (rdna-d (rdna-mem-atomic :global :add 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_and 32 "[RDNA2ISA] GLOBAL_ATOMIC_AND: global 32-bit atomic and"
  (rdna-d (rdna-mem-atomic :global :and 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_and_b32 32 "[RDNA2ISA] GLOBAL_ATOMIC_AND_B32: global 32-bit atomic and"
  (rdna-d (rdna-mem-atomic :global :and 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_and_b64 64 "[RDNA2ISA] GLOBAL_ATOMIC_AND_B64: global 64-bit atomic and"
  (rdna-d (rdna-mem-atomic :global :and 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_and_x2 64 "[RDNA2ISA] GLOBAL_ATOMIC_AND_X2: global 64-bit atomic and"
  (rdna-d (rdna-mem-atomic :global :and 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_cmpswap 32 "[RDNA2ISA] GLOBAL_ATOMIC_CMPSWAP: global 32-bit atomic cmpswap"
  (rdna-d (rdna-mem-atomic :global :cmpswap 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_cmpswap_b32 32 "[RDNA2ISA] GLOBAL_ATOMIC_CMPSWAP_B32: global 32-bit atomic cmpswap"
  (rdna-d (rdna-mem-atomic :global :cmpswap 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_cmpswap_b64 64 "[RDNA2ISA] GLOBAL_ATOMIC_CMPSWAP_B64: global 64-bit atomic cmpswap"
  (rdna-d (rdna-mem-atomic :global :cmpswap 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_cmpswap_f32 32 "[RDNA2ISA] GLOBAL_ATOMIC_CMPSWAP_F32: global 32-bit atomic fcmpswap"
  (rdna-d (rdna-mem-atomic :global :fcmpswap 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_cmpswap_x2 64 "[RDNA2ISA] GLOBAL_ATOMIC_CMPSWAP_X2: global 64-bit atomic cmpswap"
  (rdna-d (rdna-mem-atomic :global :cmpswap 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_csub 32 "[RDNA2ISA] GLOBAL_ATOMIC_CSUB: global 32-bit atomic csub"
  (rdna-d (rdna-mem-atomic :global :csub 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_csub_u32 32 "[RDNA2ISA] GLOBAL_ATOMIC_CSUB_U32: global 32-bit atomic csub"
  (rdna-d (rdna-mem-atomic :global :csub 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_dec 32 "[RDNA2ISA] GLOBAL_ATOMIC_DEC: global 32-bit atomic dec"
  (rdna-d (rdna-mem-atomic :global :dec 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_dec_u32 32 "[RDNA2ISA] GLOBAL_ATOMIC_DEC_U32: global 32-bit atomic dec"
  (rdna-d (rdna-mem-atomic :global :dec 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_dec_u64 64 "[RDNA2ISA] GLOBAL_ATOMIC_DEC_U64: global 64-bit atomic dec"
  (rdna-d (rdna-mem-atomic :global :dec 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_dec_x2 64 "[RDNA2ISA] GLOBAL_ATOMIC_DEC_X2: global 64-bit atomic dec"
  (rdna-d (rdna-mem-atomic :global :dec 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_fcmpswap 32 "[RDNA2ISA] GLOBAL_ATOMIC_FCMPSWAP: global 32-bit atomic fcmpswap"
  (rdna-d (rdna-mem-atomic :global :fcmpswap 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_fcmpswap_x2 64 "[RDNA2ISA] GLOBAL_ATOMIC_FCMPSWAP_X2: global 64-bit atomic fcmpswap"
  (rdna-d (rdna-mem-atomic :global :fcmpswap 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_fmax 32 "[RDNA2ISA] GLOBAL_ATOMIC_FMAX: global 32-bit atomic fmax"
  (rdna-d (rdna-mem-atomic :global :fmax 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_fmax_x2 64 "[RDNA2ISA] GLOBAL_ATOMIC_FMAX_X2: global 64-bit atomic fmax"
  (rdna-d (rdna-mem-atomic :global :fmax 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_fmin 32 "[RDNA2ISA] GLOBAL_ATOMIC_FMIN: global 32-bit atomic fmin"
  (rdna-d (rdna-mem-atomic :global :fmin 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_fmin_x2 64 "[RDNA2ISA] GLOBAL_ATOMIC_FMIN_X2: global 64-bit atomic fmin"
  (rdna-d (rdna-mem-atomic :global :fmin 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_inc 32 "[RDNA2ISA] GLOBAL_ATOMIC_INC: global 32-bit atomic inc"
  (rdna-d (rdna-mem-atomic :global :inc 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_inc_u32 32 "[RDNA2ISA] GLOBAL_ATOMIC_INC_U32: global 32-bit atomic inc"
  (rdna-d (rdna-mem-atomic :global :inc 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_inc_u64 64 "[RDNA2ISA] GLOBAL_ATOMIC_INC_U64: global 64-bit atomic inc"
  (rdna-d (rdna-mem-atomic :global :inc 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_inc_x2 64 "[RDNA2ISA] GLOBAL_ATOMIC_INC_X2: global 64-bit atomic inc"
  (rdna-d (rdna-mem-atomic :global :inc 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_max_f32 32 "[RDNA2ISA] GLOBAL_ATOMIC_MAX_F32: global 32-bit atomic fmax"
  (rdna-d (rdna-mem-atomic :global :fmax 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_max_i32 32 "[RDNA2ISA] GLOBAL_ATOMIC_MAX_I32: global 32-bit atomic smax"
  (rdna-d (rdna-mem-atomic :global :smax 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_max_i64 64 "[RDNA2ISA] GLOBAL_ATOMIC_MAX_I64: global 64-bit atomic smax"
  (rdna-d (rdna-mem-atomic :global :smax 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_max_u32 32 "[RDNA2ISA] GLOBAL_ATOMIC_MAX_U32: global 32-bit atomic umax"
  (rdna-d (rdna-mem-atomic :global :umax 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_max_u64 64 "[RDNA2ISA] GLOBAL_ATOMIC_MAX_U64: global 64-bit atomic umax"
  (rdna-d (rdna-mem-atomic :global :umax 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_min_f32 32 "[RDNA2ISA] GLOBAL_ATOMIC_MIN_F32: global 32-bit atomic fmin"
  (rdna-d (rdna-mem-atomic :global :fmin 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_min_i32 32 "[RDNA2ISA] GLOBAL_ATOMIC_MIN_I32: global 32-bit atomic smin"
  (rdna-d (rdna-mem-atomic :global :smin 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_min_i64 64 "[RDNA2ISA] GLOBAL_ATOMIC_MIN_I64: global 64-bit atomic smin"
  (rdna-d (rdna-mem-atomic :global :smin 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_min_u32 32 "[RDNA2ISA] GLOBAL_ATOMIC_MIN_U32: global 32-bit atomic umin"
  (rdna-d (rdna-mem-atomic :global :umin 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_min_u64 64 "[RDNA2ISA] GLOBAL_ATOMIC_MIN_U64: global 64-bit atomic umin"
  (rdna-d (rdna-mem-atomic :global :umin 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_or 32 "[RDNA2ISA] GLOBAL_ATOMIC_OR: global 32-bit atomic or"
  (rdna-d (rdna-mem-atomic :global :or 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_or_b32 32 "[RDNA2ISA] GLOBAL_ATOMIC_OR_B32: global 32-bit atomic or"
  (rdna-d (rdna-mem-atomic :global :or 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_or_b64 64 "[RDNA2ISA] GLOBAL_ATOMIC_OR_B64: global 64-bit atomic or"
  (rdna-d (rdna-mem-atomic :global :or 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_or_x2 64 "[RDNA2ISA] GLOBAL_ATOMIC_OR_X2: global 64-bit atomic or"
  (rdna-d (rdna-mem-atomic :global :or 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_smax 32 "[RDNA2ISA] GLOBAL_ATOMIC_SMAX: global 32-bit atomic smax"
  (rdna-d (rdna-mem-atomic :global :smax 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_smax_x2 64 "[RDNA2ISA] GLOBAL_ATOMIC_SMAX_X2: global 64-bit atomic smax"
  (rdna-d (rdna-mem-atomic :global :smax 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_smin 32 "[RDNA2ISA] GLOBAL_ATOMIC_SMIN: global 32-bit atomic smin"
  (rdna-d (rdna-mem-atomic :global :smin 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_smin_x2 64 "[RDNA2ISA] GLOBAL_ATOMIC_SMIN_X2: global 64-bit atomic smin"
  (rdna-d (rdna-mem-atomic :global :smin 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_sub 32 "[RDNA2ISA] GLOBAL_ATOMIC_SUB: global 32-bit atomic sub"
  (rdna-d (rdna-mem-atomic :global :sub 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_sub_u32 32 "[RDNA2ISA] GLOBAL_ATOMIC_SUB_U32: global 32-bit atomic sub"
  (rdna-d (rdna-mem-atomic :global :sub 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_sub_u64 64 "[RDNA2ISA] GLOBAL_ATOMIC_SUB_U64: global 64-bit atomic sub"
  (rdna-d (rdna-mem-atomic :global :sub 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_sub_x2 64 "[RDNA2ISA] GLOBAL_ATOMIC_SUB_X2: global 64-bit atomic sub"
  (rdna-d (rdna-mem-atomic :global :sub 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_swap 32 "[RDNA2ISA] GLOBAL_ATOMIC_SWAP: global 32-bit atomic swap"
  (rdna-d (rdna-mem-atomic :global :swap 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_swap_b32 32 "[RDNA2ISA] GLOBAL_ATOMIC_SWAP_B32: global 32-bit atomic swap"
  (rdna-d (rdna-mem-atomic :global :swap 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_swap_b64 64 "[RDNA2ISA] GLOBAL_ATOMIC_SWAP_B64: global 64-bit atomic swap"
  (rdna-d (rdna-mem-atomic :global :swap 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_swap_x2 64 "[RDNA2ISA] GLOBAL_ATOMIC_SWAP_X2: global 64-bit atomic swap"
  (rdna-d (rdna-mem-atomic :global :swap 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_umax 32 "[RDNA2ISA] GLOBAL_ATOMIC_UMAX: global 32-bit atomic umax"
  (rdna-d (rdna-mem-atomic :global :umax 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_umax_x2 64 "[RDNA2ISA] GLOBAL_ATOMIC_UMAX_X2: global 64-bit atomic umax"
  (rdna-d (rdna-mem-atomic :global :umax 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_umin 32 "[RDNA2ISA] GLOBAL_ATOMIC_UMIN: global 32-bit atomic umin"
  (rdna-d (rdna-mem-atomic :global :umin 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_umin_x2 64 "[RDNA2ISA] GLOBAL_ATOMIC_UMIN_X2: global 64-bit atomic umin"
  (rdna-d (rdna-mem-atomic :global :umin 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_xor 32 "[RDNA2ISA] GLOBAL_ATOMIC_XOR: global 32-bit atomic xor"
  (rdna-d (rdna-mem-atomic :global :xor 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_xor_b32 32 "[RDNA2ISA] GLOBAL_ATOMIC_XOR_B32: global 32-bit atomic xor"
  (rdna-d (rdna-mem-atomic :global :xor 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_xor_b64 64 "[RDNA2ISA] GLOBAL_ATOMIC_XOR_B64: global 64-bit atomic xor"
  (rdna-d (rdna-mem-atomic :global :xor 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_atomic_xor_x2 64 "[RDNA2ISA] GLOBAL_ATOMIC_XOR_X2: global 64-bit atomic xor"
  (rdna-d (rdna-mem-atomic :global :xor 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand global_load_addtid_b32 32 "[RDNA2ISA] GLOBAL_LOAD_ADDTID_B32: global load addtid_b32"
  (rdna-d (rdna-mem-load :global :raw 32 1 :addtid nil)))
(defrdnasem-hand global_load_b128 128 "[RDNA2ISA] GLOBAL_LOAD_B128: global load b128"
  (rdna-d (rdna-mem-load :global :raw 128 4 :none nil)))
(defrdnasem-hand global_load_b32 32 "[RDNA2ISA] GLOBAL_LOAD_B32: global load b32"
  (rdna-d (rdna-mem-load :global :raw 32 1 :none nil)))
(defrdnasem-hand global_load_b64 64 "[RDNA2ISA] GLOBAL_LOAD_B64: global load b64"
  (rdna-d (rdna-mem-load :global :raw 64 2 :none nil)))
(defrdnasem-hand global_load_b96 96 "[RDNA2ISA] GLOBAL_LOAD_B96: global load b96"
  (rdna-d (rdna-mem-load :global :raw 96 3 :none nil)))
(defrdnasem-hand global_load_d16_b16 32 "[RDNA2ISA] GLOBAL_LOAD_D16_B16: global load d16_b16"
  (rdna-d (rdna-mem-load :global :raw 16 1 :none :lo)))
(defrdnasem-hand global_load_d16_hi_b16 32 "[RDNA2ISA] GLOBAL_LOAD_D16_HI_B16: global load d16_hi_b16"
  (rdna-d (rdna-mem-load :global :raw 16 1 :none :hi)))
(defrdnasem-hand global_load_d16_hi_i8 32 "[RDNA2ISA] GLOBAL_LOAD_D16_HI_I8: global load d16_hi_i8"
  (rdna-d (rdna-mem-load :global :raw 8 1 :sext :hi)))
(defrdnasem-hand global_load_d16_hi_u8 32 "[RDNA2ISA] GLOBAL_LOAD_D16_HI_U8: global load d16_hi_u8"
  (rdna-d (rdna-mem-load :global :raw 8 1 :zext :hi)))
(defrdnasem-hand global_load_d16_i8 32 "[RDNA2ISA] GLOBAL_LOAD_D16_I8: global load d16_i8"
  (rdna-d (rdna-mem-load :global :raw 8 1 :sext :lo)))
(defrdnasem-hand global_load_d16_u8 32 "[RDNA2ISA] GLOBAL_LOAD_D16_U8: global load d16_u8"
  (rdna-d (rdna-mem-load :global :raw 8 1 :zext :lo)))
(defrdnasem-hand global_load_dword 32 "[RDNA2ISA] GLOBAL_LOAD_DWORD: global load dword"
  (rdna-d (rdna-mem-load :global :raw 32 1 :none nil)))
(defrdnasem-hand global_load_dword_addtid 32 "[RDNA2ISA] GLOBAL_LOAD_DWORD_ADDTID: global load dword_addtid"
  (rdna-d (rdna-mem-load :global :raw 32 1 :addtid nil)))
(defrdnasem-hand global_load_dwordx2 64 "[RDNA2ISA] GLOBAL_LOAD_DWORDX2: global load dwordx2"
  (rdna-d (rdna-mem-load :global :raw 64 2 :none nil)))
(defrdnasem-hand global_load_dwordx3 96 "[RDNA2ISA] GLOBAL_LOAD_DWORDX3: global load dwordx3"
  (rdna-d (rdna-mem-load :global :raw 96 3 :none nil)))
(defrdnasem-hand global_load_dwordx4 128 "[RDNA2ISA] GLOBAL_LOAD_DWORDX4: global load dwordx4"
  (rdna-d (rdna-mem-load :global :raw 128 4 :none nil)))
(defrdnasem-hand global_load_i16 32 "[RDNA2ISA] GLOBAL_LOAD_I16: global load i16"
  (rdna-d (rdna-mem-load :global :raw 16 1 :sext nil)))
(defrdnasem-hand global_load_i8 32 "[RDNA2ISA] GLOBAL_LOAD_I8: global load i8"
  (rdna-d (rdna-mem-load :global :raw 8 1 :sext nil)))
(defrdnasem-hand global_load_sbyte 32 "[RDNA2ISA] GLOBAL_LOAD_SBYTE: global load sbyte"
  (rdna-d (rdna-mem-load :global :raw 8 1 :sext nil)))
(defrdnasem-hand global_load_sbyte_d16 32 "[RDNA2ISA] GLOBAL_LOAD_SBYTE_D16: global load sbyte_d16"
  (rdna-d (rdna-mem-load :global :raw 8 1 :sext :lo)))
(defrdnasem-hand global_load_sbyte_d16_hi 32 "[RDNA2ISA] GLOBAL_LOAD_SBYTE_D16_HI: global load sbyte_d16_hi"
  (rdna-d (rdna-mem-load :global :raw 8 1 :sext :hi)))
(defrdnasem-hand global_load_short_d16 32 "[RDNA2ISA] GLOBAL_LOAD_SHORT_D16: global load short_d16"
  (rdna-d (rdna-mem-load :global :raw 16 1 :none :lo)))
(defrdnasem-hand global_load_short_d16_hi 32 "[RDNA2ISA] GLOBAL_LOAD_SHORT_D16_HI: global load short_d16_hi"
  (rdna-d (rdna-mem-load :global :raw 16 1 :none :hi)))
(defrdnasem-hand global_load_sshort 32 "[RDNA2ISA] GLOBAL_LOAD_SSHORT: global load sshort"
  (rdna-d (rdna-mem-load :global :raw 16 1 :sext nil)))
(defrdnasem-hand global_load_u16 32 "[RDNA2ISA] GLOBAL_LOAD_U16: global load u16"
  (rdna-d (rdna-mem-load :global :raw 16 1 :zext nil)))
(defrdnasem-hand global_load_u8 32 "[RDNA2ISA] GLOBAL_LOAD_U8: global load u8"
  (rdna-d (rdna-mem-load :global :raw 8 1 :zext nil)))
(defrdnasem-hand global_load_ubyte 32 "[RDNA2ISA] GLOBAL_LOAD_UBYTE: global load ubyte"
  (rdna-d (rdna-mem-load :global :raw 8 1 :zext nil)))
(defrdnasem-hand global_load_ubyte_d16 32 "[RDNA2ISA] GLOBAL_LOAD_UBYTE_D16: global load ubyte_d16"
  (rdna-d (rdna-mem-load :global :raw 8 1 :zext :lo)))
(defrdnasem-hand global_load_ubyte_d16_hi 32 "[RDNA2ISA] GLOBAL_LOAD_UBYTE_D16_HI: global load ubyte_d16_hi"
  (rdna-d (rdna-mem-load :global :raw 8 1 :zext :hi)))
(defrdnasem-hand global_load_ushort 32 "[RDNA2ISA] GLOBAL_LOAD_USHORT: global load ushort"
  (rdna-d (rdna-mem-load :global :raw 16 1 :zext nil)))
(defrdnasem-hand global_store_addtid_b32 32 "[RDNA2ISA] GLOBAL_STORE_ADDTID_B32: global store addtid_b32"
  (rdna-mem-store :global :raw 32 1 :addtid))
(defrdnasem-hand global_store_b128 128 "[RDNA2ISA] GLOBAL_STORE_B128: global store b128"
  (rdna-mem-store :global :raw 128 4 nil))
(defrdnasem-hand global_store_b16 16 "[RDNA2ISA] GLOBAL_STORE_B16: global store b16"
  (rdna-mem-store :global :raw 16 1 nil))
(defrdnasem-hand global_store_b32 32 "[RDNA2ISA] GLOBAL_STORE_B32: global store b32"
  (rdna-mem-store :global :raw 32 1 nil))
(defrdnasem-hand global_store_b64 64 "[RDNA2ISA] GLOBAL_STORE_B64: global store b64"
  (rdna-mem-store :global :raw 64 2 nil))
(defrdnasem-hand global_store_b8 8 "[RDNA2ISA] GLOBAL_STORE_B8: global store b8"
  (rdna-mem-store :global :raw 8 1 nil))
(defrdnasem-hand global_store_b96 96 "[RDNA2ISA] GLOBAL_STORE_B96: global store b96"
  (rdna-mem-store :global :raw 96 3 nil))
(defrdnasem-hand global_store_byte 8 "[RDNA2ISA] GLOBAL_STORE_BYTE: global store byte"
  (rdna-mem-store :global :raw 8 1 nil))
(defrdnasem-hand global_store_byte_d16_hi 8 "[RDNA2ISA] GLOBAL_STORE_BYTE_D16_HI: global store byte_d16_hi"
  (rdna-mem-store :global :raw 8 1 :hi))
(defrdnasem-hand global_store_d16_hi_b16 16 "[RDNA2ISA] GLOBAL_STORE_D16_HI_B16: global store d16_hi_b16"
  (rdna-mem-store :global :raw 16 1 :hi))
(defrdnasem-hand global_store_d16_hi_b8 8 "[RDNA2ISA] GLOBAL_STORE_D16_HI_B8: global store d16_hi_b8"
  (rdna-mem-store :global :raw 8 1 :hi))
(defrdnasem-hand global_store_dword 32 "[RDNA2ISA] GLOBAL_STORE_DWORD: global store dword"
  (rdna-mem-store :global :raw 32 1 nil))
(defrdnasem-hand global_store_dword_addtid 32 "[RDNA2ISA] GLOBAL_STORE_DWORD_ADDTID: global store dword_addtid"
  (rdna-mem-store :global :raw 32 1 :addtid))
(defrdnasem-hand global_store_dwordx2 64 "[RDNA2ISA] GLOBAL_STORE_DWORDX2: global store dwordx2"
  (rdna-mem-store :global :raw 64 2 nil))
(defrdnasem-hand global_store_dwordx3 96 "[RDNA2ISA] GLOBAL_STORE_DWORDX3: global store dwordx3"
  (rdna-mem-store :global :raw 96 3 nil))
(defrdnasem-hand global_store_dwordx4 128 "[RDNA2ISA] GLOBAL_STORE_DWORDX4: global store dwordx4"
  (rdna-mem-store :global :raw 128 4 nil))
(defrdnasem-hand global_store_short 16 "[RDNA2ISA] GLOBAL_STORE_SHORT: global store short"
  (rdna-mem-store :global :raw 16 1 nil))
(defrdnasem-hand global_store_short_d16_hi 16 "[RDNA2ISA] GLOBAL_STORE_SHORT_D16_HI: global store short_d16_hi"
  (rdna-mem-store :global :raw 16 1 :hi))

;; ---- FLAT address-space loads, stores and atomics (106 opcodes) ----
(defrdnasem-hand flat_atomic_add 32 "[RDNA2ISA] FLAT_ATOMIC_ADD: flat 32-bit atomic add"
  (rdna-d (rdna-mem-atomic :flat :add 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_add_f32 32 "[RDNA2ISA] FLAT_ATOMIC_ADD_F32: flat 32-bit atomic fadd"
  (rdna-d (rdna-mem-atomic :flat :fadd 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_add_u32 32 "[RDNA2ISA] FLAT_ATOMIC_ADD_U32: flat 32-bit atomic add"
  (rdna-d (rdna-mem-atomic :flat :add 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_add_u64 64 "[RDNA2ISA] FLAT_ATOMIC_ADD_U64: flat 64-bit atomic add"
  (rdna-d (rdna-mem-atomic :flat :add 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_add_x2 64 "[RDNA2ISA] FLAT_ATOMIC_ADD_X2: flat 64-bit atomic add"
  (rdna-d (rdna-mem-atomic :flat :add 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_and 32 "[RDNA2ISA] FLAT_ATOMIC_AND: flat 32-bit atomic and"
  (rdna-d (rdna-mem-atomic :flat :and 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_and_b32 32 "[RDNA2ISA] FLAT_ATOMIC_AND_B32: flat 32-bit atomic and"
  (rdna-d (rdna-mem-atomic :flat :and 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_and_b64 64 "[RDNA2ISA] FLAT_ATOMIC_AND_B64: flat 64-bit atomic and"
  (rdna-d (rdna-mem-atomic :flat :and 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_and_x2 64 "[RDNA2ISA] FLAT_ATOMIC_AND_X2: flat 64-bit atomic and"
  (rdna-d (rdna-mem-atomic :flat :and 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_cmpswap 32 "[RDNA2ISA] FLAT_ATOMIC_CMPSWAP: flat 32-bit atomic cmpswap"
  (rdna-d (rdna-mem-atomic :flat :cmpswap 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_cmpswap_b32 32 "[RDNA2ISA] FLAT_ATOMIC_CMPSWAP_B32: flat 32-bit atomic cmpswap"
  (rdna-d (rdna-mem-atomic :flat :cmpswap 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_cmpswap_b64 64 "[RDNA2ISA] FLAT_ATOMIC_CMPSWAP_B64: flat 64-bit atomic cmpswap"
  (rdna-d (rdna-mem-atomic :flat :cmpswap 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_cmpswap_f32 32 "[RDNA2ISA] FLAT_ATOMIC_CMPSWAP_F32: flat 32-bit atomic fcmpswap"
  (rdna-d (rdna-mem-atomic :flat :fcmpswap 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_cmpswap_x2 64 "[RDNA2ISA] FLAT_ATOMIC_CMPSWAP_X2: flat 64-bit atomic cmpswap"
  (rdna-d (rdna-mem-atomic :flat :cmpswap 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_dec 32 "[RDNA2ISA] FLAT_ATOMIC_DEC: flat 32-bit atomic dec"
  (rdna-d (rdna-mem-atomic :flat :dec 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_dec_u32 32 "[RDNA2ISA] FLAT_ATOMIC_DEC_U32: flat 32-bit atomic dec"
  (rdna-d (rdna-mem-atomic :flat :dec 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_dec_u64 64 "[RDNA2ISA] FLAT_ATOMIC_DEC_U64: flat 64-bit atomic dec"
  (rdna-d (rdna-mem-atomic :flat :dec 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_dec_x2 64 "[RDNA2ISA] FLAT_ATOMIC_DEC_X2: flat 64-bit atomic dec"
  (rdna-d (rdna-mem-atomic :flat :dec 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_fcmpswap 32 "[RDNA2ISA] FLAT_ATOMIC_FCMPSWAP: flat 32-bit atomic fcmpswap"
  (rdna-d (rdna-mem-atomic :flat :fcmpswap 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_fcmpswap_x2 64 "[RDNA2ISA] FLAT_ATOMIC_FCMPSWAP_X2: flat 64-bit atomic fcmpswap"
  (rdna-d (rdna-mem-atomic :flat :fcmpswap 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_fmax 32 "[RDNA2ISA] FLAT_ATOMIC_FMAX: flat 32-bit atomic fmax"
  (rdna-d (rdna-mem-atomic :flat :fmax 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_fmax_x2 64 "[RDNA2ISA] FLAT_ATOMIC_FMAX_X2: flat 64-bit atomic fmax"
  (rdna-d (rdna-mem-atomic :flat :fmax 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_fmin 32 "[RDNA2ISA] FLAT_ATOMIC_FMIN: flat 32-bit atomic fmin"
  (rdna-d (rdna-mem-atomic :flat :fmin 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_fmin_x2 64 "[RDNA2ISA] FLAT_ATOMIC_FMIN_X2: flat 64-bit atomic fmin"
  (rdna-d (rdna-mem-atomic :flat :fmin 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_inc 32 "[RDNA2ISA] FLAT_ATOMIC_INC: flat 32-bit atomic inc"
  (rdna-d (rdna-mem-atomic :flat :inc 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_inc_u32 32 "[RDNA2ISA] FLAT_ATOMIC_INC_U32: flat 32-bit atomic inc"
  (rdna-d (rdna-mem-atomic :flat :inc 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_inc_u64 64 "[RDNA2ISA] FLAT_ATOMIC_INC_U64: flat 64-bit atomic inc"
  (rdna-d (rdna-mem-atomic :flat :inc 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_inc_x2 64 "[RDNA2ISA] FLAT_ATOMIC_INC_X2: flat 64-bit atomic inc"
  (rdna-d (rdna-mem-atomic :flat :inc 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_max_f32 32 "[RDNA2ISA] FLAT_ATOMIC_MAX_F32: flat 32-bit atomic fmax"
  (rdna-d (rdna-mem-atomic :flat :fmax 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_max_i32 32 "[RDNA2ISA] FLAT_ATOMIC_MAX_I32: flat 32-bit atomic smax"
  (rdna-d (rdna-mem-atomic :flat :smax 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_max_i64 64 "[RDNA2ISA] FLAT_ATOMIC_MAX_I64: flat 64-bit atomic smax"
  (rdna-d (rdna-mem-atomic :flat :smax 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_max_u32 32 "[RDNA2ISA] FLAT_ATOMIC_MAX_U32: flat 32-bit atomic umax"
  (rdna-d (rdna-mem-atomic :flat :umax 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_max_u64 64 "[RDNA2ISA] FLAT_ATOMIC_MAX_U64: flat 64-bit atomic umax"
  (rdna-d (rdna-mem-atomic :flat :umax 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_min_f32 32 "[RDNA2ISA] FLAT_ATOMIC_MIN_F32: flat 32-bit atomic fmin"
  (rdna-d (rdna-mem-atomic :flat :fmin 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_min_i32 32 "[RDNA2ISA] FLAT_ATOMIC_MIN_I32: flat 32-bit atomic smin"
  (rdna-d (rdna-mem-atomic :flat :smin 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_min_i64 64 "[RDNA2ISA] FLAT_ATOMIC_MIN_I64: flat 64-bit atomic smin"
  (rdna-d (rdna-mem-atomic :flat :smin 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_min_u32 32 "[RDNA2ISA] FLAT_ATOMIC_MIN_U32: flat 32-bit atomic umin"
  (rdna-d (rdna-mem-atomic :flat :umin 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_min_u64 64 "[RDNA2ISA] FLAT_ATOMIC_MIN_U64: flat 64-bit atomic umin"
  (rdna-d (rdna-mem-atomic :flat :umin 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_or 32 "[RDNA2ISA] FLAT_ATOMIC_OR: flat 32-bit atomic or"
  (rdna-d (rdna-mem-atomic :flat :or 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_or_b32 32 "[RDNA2ISA] FLAT_ATOMIC_OR_B32: flat 32-bit atomic or"
  (rdna-d (rdna-mem-atomic :flat :or 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_or_b64 64 "[RDNA2ISA] FLAT_ATOMIC_OR_B64: flat 64-bit atomic or"
  (rdna-d (rdna-mem-atomic :flat :or 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_or_x2 64 "[RDNA2ISA] FLAT_ATOMIC_OR_X2: flat 64-bit atomic or"
  (rdna-d (rdna-mem-atomic :flat :or 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_smax 32 "[RDNA2ISA] FLAT_ATOMIC_SMAX: flat 32-bit atomic smax"
  (rdna-d (rdna-mem-atomic :flat :smax 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_smax_x2 64 "[RDNA2ISA] FLAT_ATOMIC_SMAX_X2: flat 64-bit atomic smax"
  (rdna-d (rdna-mem-atomic :flat :smax 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_smin 32 "[RDNA2ISA] FLAT_ATOMIC_SMIN: flat 32-bit atomic smin"
  (rdna-d (rdna-mem-atomic :flat :smin 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_smin_x2 64 "[RDNA2ISA] FLAT_ATOMIC_SMIN_X2: flat 64-bit atomic smin"
  (rdna-d (rdna-mem-atomic :flat :smin 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_sub 32 "[RDNA2ISA] FLAT_ATOMIC_SUB: flat 32-bit atomic sub"
  (rdna-d (rdna-mem-atomic :flat :sub 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_sub_u32 32 "[RDNA2ISA] FLAT_ATOMIC_SUB_U32: flat 32-bit atomic sub"
  (rdna-d (rdna-mem-atomic :flat :sub 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_sub_u64 64 "[RDNA2ISA] FLAT_ATOMIC_SUB_U64: flat 64-bit atomic sub"
  (rdna-d (rdna-mem-atomic :flat :sub 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_sub_x2 64 "[RDNA2ISA] FLAT_ATOMIC_SUB_X2: flat 64-bit atomic sub"
  (rdna-d (rdna-mem-atomic :flat :sub 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_swap 32 "[RDNA2ISA] FLAT_ATOMIC_SWAP: flat 32-bit atomic swap"
  (rdna-d (rdna-mem-atomic :flat :swap 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_swap_b32 32 "[RDNA2ISA] FLAT_ATOMIC_SWAP_B32: flat 32-bit atomic swap"
  (rdna-d (rdna-mem-atomic :flat :swap 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_swap_b64 64 "[RDNA2ISA] FLAT_ATOMIC_SWAP_B64: flat 64-bit atomic swap"
  (rdna-d (rdna-mem-atomic :flat :swap 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_swap_x2 64 "[RDNA2ISA] FLAT_ATOMIC_SWAP_X2: flat 64-bit atomic swap"
  (rdna-d (rdna-mem-atomic :flat :swap 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_umax 32 "[RDNA2ISA] FLAT_ATOMIC_UMAX: flat 32-bit atomic umax"
  (rdna-d (rdna-mem-atomic :flat :umax 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_umax_x2 64 "[RDNA2ISA] FLAT_ATOMIC_UMAX_X2: flat 64-bit atomic umax"
  (rdna-d (rdna-mem-atomic :flat :umax 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_umin 32 "[RDNA2ISA] FLAT_ATOMIC_UMIN: flat 32-bit atomic umin"
  (rdna-d (rdna-mem-atomic :flat :umin 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_umin_x2 64 "[RDNA2ISA] FLAT_ATOMIC_UMIN_X2: flat 64-bit atomic umin"
  (rdna-d (rdna-mem-atomic :flat :umin 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_xor 32 "[RDNA2ISA] FLAT_ATOMIC_XOR: flat 32-bit atomic xor"
  (rdna-d (rdna-mem-atomic :flat :xor 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_xor_b32 32 "[RDNA2ISA] FLAT_ATOMIC_XOR_B32: flat 32-bit atomic xor"
  (rdna-d (rdna-mem-atomic :flat :xor 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_xor_b64 64 "[RDNA2ISA] FLAT_ATOMIC_XOR_B64: flat 64-bit atomic xor"
  (rdna-d (rdna-mem-atomic :flat :xor 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_atomic_xor_x2 64 "[RDNA2ISA] FLAT_ATOMIC_XOR_X2: flat 64-bit atomic xor"
  (rdna-d (rdna-mem-atomic :flat :xor 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand flat_load_b128 128 "[RDNA2ISA] FLAT_LOAD_B128: flat load b128"
  (rdna-d (rdna-mem-load :flat :raw 128 4 :none nil)))
(defrdnasem-hand flat_load_b32 32 "[RDNA2ISA] FLAT_LOAD_B32: flat load b32"
  (rdna-d (rdna-mem-load :flat :raw 32 1 :none nil)))
(defrdnasem-hand flat_load_b64 64 "[RDNA2ISA] FLAT_LOAD_B64: flat load b64"
  (rdna-d (rdna-mem-load :flat :raw 64 2 :none nil)))
(defrdnasem-hand flat_load_b96 96 "[RDNA2ISA] FLAT_LOAD_B96: flat load b96"
  (rdna-d (rdna-mem-load :flat :raw 96 3 :none nil)))
(defrdnasem-hand flat_load_d16_b16 32 "[RDNA2ISA] FLAT_LOAD_D16_B16: flat load d16_b16"
  (rdna-d (rdna-mem-load :flat :raw 16 1 :none :lo)))
(defrdnasem-hand flat_load_d16_hi_b16 32 "[RDNA2ISA] FLAT_LOAD_D16_HI_B16: flat load d16_hi_b16"
  (rdna-d (rdna-mem-load :flat :raw 16 1 :none :hi)))
(defrdnasem-hand flat_load_d16_hi_i8 32 "[RDNA2ISA] FLAT_LOAD_D16_HI_I8: flat load d16_hi_i8"
  (rdna-d (rdna-mem-load :flat :raw 8 1 :sext :hi)))
(defrdnasem-hand flat_load_d16_hi_u8 32 "[RDNA2ISA] FLAT_LOAD_D16_HI_U8: flat load d16_hi_u8"
  (rdna-d (rdna-mem-load :flat :raw 8 1 :zext :hi)))
(defrdnasem-hand flat_load_d16_i8 32 "[RDNA2ISA] FLAT_LOAD_D16_I8: flat load d16_i8"
  (rdna-d (rdna-mem-load :flat :raw 8 1 :sext :lo)))
(defrdnasem-hand flat_load_d16_u8 32 "[RDNA2ISA] FLAT_LOAD_D16_U8: flat load d16_u8"
  (rdna-d (rdna-mem-load :flat :raw 8 1 :zext :lo)))
(defrdnasem-hand flat_load_dword 32 "[RDNA2ISA] FLAT_LOAD_DWORD: flat load dword"
  (rdna-d (rdna-mem-load :flat :raw 32 1 :none nil)))
(defrdnasem-hand flat_load_dwordx2 64 "[RDNA2ISA] FLAT_LOAD_DWORDX2: flat load dwordx2"
  (rdna-d (rdna-mem-load :flat :raw 64 2 :none nil)))
(defrdnasem-hand flat_load_dwordx3 96 "[RDNA2ISA] FLAT_LOAD_DWORDX3: flat load dwordx3"
  (rdna-d (rdna-mem-load :flat :raw 96 3 :none nil)))
(defrdnasem-hand flat_load_dwordx4 128 "[RDNA2ISA] FLAT_LOAD_DWORDX4: flat load dwordx4"
  (rdna-d (rdna-mem-load :flat :raw 128 4 :none nil)))
(defrdnasem-hand flat_load_i16 32 "[RDNA2ISA] FLAT_LOAD_I16: flat load i16"
  (rdna-d (rdna-mem-load :flat :raw 16 1 :sext nil)))
(defrdnasem-hand flat_load_i8 32 "[RDNA2ISA] FLAT_LOAD_I8: flat load i8"
  (rdna-d (rdna-mem-load :flat :raw 8 1 :sext nil)))
(defrdnasem-hand flat_load_sbyte 32 "[RDNA2ISA] FLAT_LOAD_SBYTE: flat load sbyte"
  (rdna-d (rdna-mem-load :flat :raw 8 1 :sext nil)))
(defrdnasem-hand flat_load_sbyte_d16 32 "[RDNA2ISA] FLAT_LOAD_SBYTE_D16: flat load sbyte_d16"
  (rdna-d (rdna-mem-load :flat :raw 8 1 :sext :lo)))
(defrdnasem-hand flat_load_sbyte_d16_hi 32 "[RDNA2ISA] FLAT_LOAD_SBYTE_D16_HI: flat load sbyte_d16_hi"
  (rdna-d (rdna-mem-load :flat :raw 8 1 :sext :hi)))
(defrdnasem-hand flat_load_short_d16 32 "[RDNA2ISA] FLAT_LOAD_SHORT_D16: flat load short_d16"
  (rdna-d (rdna-mem-load :flat :raw 16 1 :none :lo)))
(defrdnasem-hand flat_load_short_d16_hi 32 "[RDNA2ISA] FLAT_LOAD_SHORT_D16_HI: flat load short_d16_hi"
  (rdna-d (rdna-mem-load :flat :raw 16 1 :none :hi)))
(defrdnasem-hand flat_load_sshort 32 "[RDNA2ISA] FLAT_LOAD_SSHORT: flat load sshort"
  (rdna-d (rdna-mem-load :flat :raw 16 1 :sext nil)))
(defrdnasem-hand flat_load_u16 32 "[RDNA2ISA] FLAT_LOAD_U16: flat load u16"
  (rdna-d (rdna-mem-load :flat :raw 16 1 :zext nil)))
(defrdnasem-hand flat_load_u8 32 "[RDNA2ISA] FLAT_LOAD_U8: flat load u8"
  (rdna-d (rdna-mem-load :flat :raw 8 1 :zext nil)))
(defrdnasem-hand flat_load_ubyte 32 "[RDNA2ISA] FLAT_LOAD_UBYTE: flat load ubyte"
  (rdna-d (rdna-mem-load :flat :raw 8 1 :zext nil)))
(defrdnasem-hand flat_load_ubyte_d16 32 "[RDNA2ISA] FLAT_LOAD_UBYTE_D16: flat load ubyte_d16"
  (rdna-d (rdna-mem-load :flat :raw 8 1 :zext :lo)))
(defrdnasem-hand flat_load_ubyte_d16_hi 32 "[RDNA2ISA] FLAT_LOAD_UBYTE_D16_HI: flat load ubyte_d16_hi"
  (rdna-d (rdna-mem-load :flat :raw 8 1 :zext :hi)))
(defrdnasem-hand flat_load_ushort 32 "[RDNA2ISA] FLAT_LOAD_USHORT: flat load ushort"
  (rdna-d (rdna-mem-load :flat :raw 16 1 :zext nil)))
(defrdnasem-hand flat_store_b128 128 "[RDNA2ISA] FLAT_STORE_B128: flat store b128"
  (rdna-mem-store :flat :raw 128 4 nil))
(defrdnasem-hand flat_store_b16 16 "[RDNA2ISA] FLAT_STORE_B16: flat store b16"
  (rdna-mem-store :flat :raw 16 1 nil))
(defrdnasem-hand flat_store_b32 32 "[RDNA2ISA] FLAT_STORE_B32: flat store b32"
  (rdna-mem-store :flat :raw 32 1 nil))
(defrdnasem-hand flat_store_b64 64 "[RDNA2ISA] FLAT_STORE_B64: flat store b64"
  (rdna-mem-store :flat :raw 64 2 nil))
(defrdnasem-hand flat_store_b8 8 "[RDNA2ISA] FLAT_STORE_B8: flat store b8"
  (rdna-mem-store :flat :raw 8 1 nil))
(defrdnasem-hand flat_store_b96 96 "[RDNA2ISA] FLAT_STORE_B96: flat store b96"
  (rdna-mem-store :flat :raw 96 3 nil))
(defrdnasem-hand flat_store_byte 8 "[RDNA2ISA] FLAT_STORE_BYTE: flat store byte"
  (rdna-mem-store :flat :raw 8 1 nil))
(defrdnasem-hand flat_store_byte_d16_hi 8 "[RDNA2ISA] FLAT_STORE_BYTE_D16_HI: flat store byte_d16_hi"
  (rdna-mem-store :flat :raw 8 1 :hi))
(defrdnasem-hand flat_store_d16_hi_b16 16 "[RDNA2ISA] FLAT_STORE_D16_HI_B16: flat store d16_hi_b16"
  (rdna-mem-store :flat :raw 16 1 :hi))
(defrdnasem-hand flat_store_d16_hi_b8 8 "[RDNA2ISA] FLAT_STORE_D16_HI_B8: flat store d16_hi_b8"
  (rdna-mem-store :flat :raw 8 1 :hi))
(defrdnasem-hand flat_store_dword 32 "[RDNA2ISA] FLAT_STORE_DWORD: flat store dword"
  (rdna-mem-store :flat :raw 32 1 nil))
(defrdnasem-hand flat_store_dwordx2 64 "[RDNA2ISA] FLAT_STORE_DWORDX2: flat store dwordx2"
  (rdna-mem-store :flat :raw 64 2 nil))
(defrdnasem-hand flat_store_dwordx3 96 "[RDNA2ISA] FLAT_STORE_DWORDX3: flat store dwordx3"
  (rdna-mem-store :flat :raw 96 3 nil))
(defrdnasem-hand flat_store_dwordx4 128 "[RDNA2ISA] FLAT_STORE_DWORDX4: flat store dwordx4"
  (rdna-mem-store :flat :raw 128 4 nil))
(defrdnasem-hand flat_store_short 16 "[RDNA2ISA] FLAT_STORE_SHORT: flat store short"
  (rdna-mem-store :flat :raw 16 1 nil))
(defrdnasem-hand flat_store_short_d16_hi 16 "[RDNA2ISA] FLAT_STORE_SHORT_D16_HI: flat store short_d16_hi"
  (rdna-mem-store :flat :raw 16 1 :hi))

;; ---- SCRATCH private-memory loads and stores (44 opcodes) ----
(defrdnasem-hand scratch_load_b128 128 "[RDNA2ISA] SCRATCH_LOAD_B128: scratch load b128"
  (rdna-d (rdna-mem-load :scratch :raw 128 4 :none nil)))
(defrdnasem-hand scratch_load_b32 32 "[RDNA2ISA] SCRATCH_LOAD_B32: scratch load b32"
  (rdna-d (rdna-mem-load :scratch :raw 32 1 :none nil)))
(defrdnasem-hand scratch_load_b64 64 "[RDNA2ISA] SCRATCH_LOAD_B64: scratch load b64"
  (rdna-d (rdna-mem-load :scratch :raw 64 2 :none nil)))
(defrdnasem-hand scratch_load_b96 96 "[RDNA2ISA] SCRATCH_LOAD_B96: scratch load b96"
  (rdna-d (rdna-mem-load :scratch :raw 96 3 :none nil)))
(defrdnasem-hand scratch_load_d16_b16 32 "[RDNA2ISA] SCRATCH_LOAD_D16_B16: scratch load d16_b16"
  (rdna-d (rdna-mem-load :scratch :raw 16 1 :none :lo)))
(defrdnasem-hand scratch_load_d16_hi_b16 32 "[RDNA2ISA] SCRATCH_LOAD_D16_HI_B16: scratch load d16_hi_b16"
  (rdna-d (rdna-mem-load :scratch :raw 16 1 :none :hi)))
(defrdnasem-hand scratch_load_d16_hi_i8 32 "[RDNA2ISA] SCRATCH_LOAD_D16_HI_I8: scratch load d16_hi_i8"
  (rdna-d (rdna-mem-load :scratch :raw 8 1 :sext :hi)))
(defrdnasem-hand scratch_load_d16_hi_u8 32 "[RDNA2ISA] SCRATCH_LOAD_D16_HI_U8: scratch load d16_hi_u8"
  (rdna-d (rdna-mem-load :scratch :raw 8 1 :zext :hi)))
(defrdnasem-hand scratch_load_d16_i8 32 "[RDNA2ISA] SCRATCH_LOAD_D16_I8: scratch load d16_i8"
  (rdna-d (rdna-mem-load :scratch :raw 8 1 :sext :lo)))
(defrdnasem-hand scratch_load_d16_u8 32 "[RDNA2ISA] SCRATCH_LOAD_D16_U8: scratch load d16_u8"
  (rdna-d (rdna-mem-load :scratch :raw 8 1 :zext :lo)))
(defrdnasem-hand scratch_load_dword 32 "[RDNA2ISA] SCRATCH_LOAD_DWORD: scratch load dword"
  (rdna-d (rdna-mem-load :scratch :raw 32 1 :none nil)))
(defrdnasem-hand scratch_load_dwordx2 64 "[RDNA2ISA] SCRATCH_LOAD_DWORDX2: scratch load dwordx2"
  (rdna-d (rdna-mem-load :scratch :raw 64 2 :none nil)))
(defrdnasem-hand scratch_load_dwordx3 96 "[RDNA2ISA] SCRATCH_LOAD_DWORDX3: scratch load dwordx3"
  (rdna-d (rdna-mem-load :scratch :raw 96 3 :none nil)))
(defrdnasem-hand scratch_load_dwordx4 128 "[RDNA2ISA] SCRATCH_LOAD_DWORDX4: scratch load dwordx4"
  (rdna-d (rdna-mem-load :scratch :raw 128 4 :none nil)))
(defrdnasem-hand scratch_load_i16 32 "[RDNA2ISA] SCRATCH_LOAD_I16: scratch load i16"
  (rdna-d (rdna-mem-load :scratch :raw 16 1 :sext nil)))
(defrdnasem-hand scratch_load_i8 32 "[RDNA2ISA] SCRATCH_LOAD_I8: scratch load i8"
  (rdna-d (rdna-mem-load :scratch :raw 8 1 :sext nil)))
(defrdnasem-hand scratch_load_sbyte 32 "[RDNA2ISA] SCRATCH_LOAD_SBYTE: scratch load sbyte"
  (rdna-d (rdna-mem-load :scratch :raw 8 1 :sext nil)))
(defrdnasem-hand scratch_load_sbyte_d16 32 "[RDNA2ISA] SCRATCH_LOAD_SBYTE_D16: scratch load sbyte_d16"
  (rdna-d (rdna-mem-load :scratch :raw 8 1 :sext :lo)))
(defrdnasem-hand scratch_load_sbyte_d16_hi 32 "[RDNA2ISA] SCRATCH_LOAD_SBYTE_D16_HI: scratch load sbyte_d16_hi"
  (rdna-d (rdna-mem-load :scratch :raw 8 1 :sext :hi)))
(defrdnasem-hand scratch_load_short_d16 32 "[RDNA2ISA] SCRATCH_LOAD_SHORT_D16: scratch load short_d16"
  (rdna-d (rdna-mem-load :scratch :raw 16 1 :none :lo)))
(defrdnasem-hand scratch_load_short_d16_hi 32 "[RDNA2ISA] SCRATCH_LOAD_SHORT_D16_HI: scratch load short_d16_hi"
  (rdna-d (rdna-mem-load :scratch :raw 16 1 :none :hi)))
(defrdnasem-hand scratch_load_sshort 32 "[RDNA2ISA] SCRATCH_LOAD_SSHORT: scratch load sshort"
  (rdna-d (rdna-mem-load :scratch :raw 16 1 :sext nil)))
(defrdnasem-hand scratch_load_u16 32 "[RDNA2ISA] SCRATCH_LOAD_U16: scratch load u16"
  (rdna-d (rdna-mem-load :scratch :raw 16 1 :zext nil)))
(defrdnasem-hand scratch_load_u8 32 "[RDNA2ISA] SCRATCH_LOAD_U8: scratch load u8"
  (rdna-d (rdna-mem-load :scratch :raw 8 1 :zext nil)))
(defrdnasem-hand scratch_load_ubyte 32 "[RDNA2ISA] SCRATCH_LOAD_UBYTE: scratch load ubyte"
  (rdna-d (rdna-mem-load :scratch :raw 8 1 :zext nil)))
(defrdnasem-hand scratch_load_ubyte_d16 32 "[RDNA2ISA] SCRATCH_LOAD_UBYTE_D16: scratch load ubyte_d16"
  (rdna-d (rdna-mem-load :scratch :raw 8 1 :zext :lo)))
(defrdnasem-hand scratch_load_ubyte_d16_hi 32 "[RDNA2ISA] SCRATCH_LOAD_UBYTE_D16_HI: scratch load ubyte_d16_hi"
  (rdna-d (rdna-mem-load :scratch :raw 8 1 :zext :hi)))
(defrdnasem-hand scratch_load_ushort 32 "[RDNA2ISA] SCRATCH_LOAD_USHORT: scratch load ushort"
  (rdna-d (rdna-mem-load :scratch :raw 16 1 :zext nil)))
(defrdnasem-hand scratch_store_b128 128 "[RDNA2ISA] SCRATCH_STORE_B128: scratch store b128"
  (rdna-mem-store :scratch :raw 128 4 nil))
(defrdnasem-hand scratch_store_b16 16 "[RDNA2ISA] SCRATCH_STORE_B16: scratch store b16"
  (rdna-mem-store :scratch :raw 16 1 nil))
(defrdnasem-hand scratch_store_b32 32 "[RDNA2ISA] SCRATCH_STORE_B32: scratch store b32"
  (rdna-mem-store :scratch :raw 32 1 nil))
(defrdnasem-hand scratch_store_b64 64 "[RDNA2ISA] SCRATCH_STORE_B64: scratch store b64"
  (rdna-mem-store :scratch :raw 64 2 nil))
(defrdnasem-hand scratch_store_b8 8 "[RDNA2ISA] SCRATCH_STORE_B8: scratch store b8"
  (rdna-mem-store :scratch :raw 8 1 nil))
(defrdnasem-hand scratch_store_b96 96 "[RDNA2ISA] SCRATCH_STORE_B96: scratch store b96"
  (rdna-mem-store :scratch :raw 96 3 nil))
(defrdnasem-hand scratch_store_byte 8 "[RDNA2ISA] SCRATCH_STORE_BYTE: scratch store byte"
  (rdna-mem-store :scratch :raw 8 1 nil))
(defrdnasem-hand scratch_store_byte_d16_hi 8 "[RDNA2ISA] SCRATCH_STORE_BYTE_D16_HI: scratch store byte_d16_hi"
  (rdna-mem-store :scratch :raw 8 1 :hi))
(defrdnasem-hand scratch_store_d16_hi_b16 16 "[RDNA2ISA] SCRATCH_STORE_D16_HI_B16: scratch store d16_hi_b16"
  (rdna-mem-store :scratch :raw 16 1 :hi))
(defrdnasem-hand scratch_store_d16_hi_b8 8 "[RDNA2ISA] SCRATCH_STORE_D16_HI_B8: scratch store d16_hi_b8"
  (rdna-mem-store :scratch :raw 8 1 :hi))
(defrdnasem-hand scratch_store_dword 32 "[RDNA2ISA] SCRATCH_STORE_DWORD: scratch store dword"
  (rdna-mem-store :scratch :raw 32 1 nil))
(defrdnasem-hand scratch_store_dwordx2 64 "[RDNA2ISA] SCRATCH_STORE_DWORDX2: scratch store dwordx2"
  (rdna-mem-store :scratch :raw 64 2 nil))
(defrdnasem-hand scratch_store_dwordx3 96 "[RDNA2ISA] SCRATCH_STORE_DWORDX3: scratch store dwordx3"
  (rdna-mem-store :scratch :raw 96 3 nil))
(defrdnasem-hand scratch_store_dwordx4 128 "[RDNA2ISA] SCRATCH_STORE_DWORDX4: scratch store dwordx4"
  (rdna-mem-store :scratch :raw 128 4 nil))
(defrdnasem-hand scratch_store_short 16 "[RDNA2ISA] SCRATCH_STORE_SHORT: scratch store short"
  (rdna-mem-store :scratch :raw 16 1 nil))
(defrdnasem-hand scratch_store_short_d16_hi 16 "[RDNA2ISA] SCRATCH_STORE_SHORT_D16_HI: scratch store short_d16_hi"
  (rdna-mem-store :scratch :raw 16 1 :hi))

;; ---- MUBUF untyped buffer loads, stores, atomics and cache control (138 opcodes) ----
(defrdnasem-hand buffer_atomic_add 32 "[RDNA2ISA] BUFFER_ATOMIC_ADD: mubuf 32-bit atomic add"
  (rdna-d (rdna-mem-atomic :buffer :add 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_add_f32 32 "[RDNA2ISA] BUFFER_ATOMIC_ADD_F32: mubuf 32-bit atomic fadd"
  (rdna-d (rdna-mem-atomic :buffer :fadd 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_add_u32 32 "[RDNA2ISA] BUFFER_ATOMIC_ADD_U32: mubuf 32-bit atomic add"
  (rdna-d (rdna-mem-atomic :buffer :add 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_add_u64 64 "[RDNA2ISA] BUFFER_ATOMIC_ADD_U64: mubuf 64-bit atomic add"
  (rdna-d (rdna-mem-atomic :buffer :add 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_add_x2 64 "[RDNA2ISA] BUFFER_ATOMIC_ADD_X2: mubuf 64-bit atomic add"
  (rdna-d (rdna-mem-atomic :buffer :add 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_and 32 "[RDNA2ISA] BUFFER_ATOMIC_AND: mubuf 32-bit atomic and"
  (rdna-d (rdna-mem-atomic :buffer :and 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_and_b32 32 "[RDNA2ISA] BUFFER_ATOMIC_AND_B32: mubuf 32-bit atomic and"
  (rdna-d (rdna-mem-atomic :buffer :and 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_and_b64 64 "[RDNA2ISA] BUFFER_ATOMIC_AND_B64: mubuf 64-bit atomic and"
  (rdna-d (rdna-mem-atomic :buffer :and 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_and_x2 64 "[RDNA2ISA] BUFFER_ATOMIC_AND_X2: mubuf 64-bit atomic and"
  (rdna-d (rdna-mem-atomic :buffer :and 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_cmpswap 32 "[RDNA2ISA] BUFFER_ATOMIC_CMPSWAP: mubuf 32-bit atomic cmpswap"
  (rdna-d (rdna-mem-atomic :buffer :cmpswap 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_cmpswap_b32 32 "[RDNA2ISA] BUFFER_ATOMIC_CMPSWAP_B32: mubuf 32-bit atomic cmpswap"
  (rdna-d (rdna-mem-atomic :buffer :cmpswap 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_cmpswap_b64 64 "[RDNA2ISA] BUFFER_ATOMIC_CMPSWAP_B64: mubuf 64-bit atomic cmpswap"
  (rdna-d (rdna-mem-atomic :buffer :cmpswap 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_cmpswap_f32 32 "[RDNA2ISA] BUFFER_ATOMIC_CMPSWAP_F32: mubuf 32-bit atomic fcmpswap"
  (rdna-d (rdna-mem-atomic :buffer :fcmpswap 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_cmpswap_x2 64 "[RDNA2ISA] BUFFER_ATOMIC_CMPSWAP_X2: mubuf 64-bit atomic cmpswap"
  (rdna-d (rdna-mem-atomic :buffer :cmpswap 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_csub 32 "[RDNA2ISA] BUFFER_ATOMIC_CSUB: mubuf 32-bit atomic csub"
  (rdna-d (rdna-mem-atomic :buffer :csub 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_csub_u32 32 "[RDNA2ISA] BUFFER_ATOMIC_CSUB_U32: mubuf 32-bit atomic csub"
  (rdna-d (rdna-mem-atomic :buffer :csub 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_dec 32 "[RDNA2ISA] BUFFER_ATOMIC_DEC: mubuf 32-bit atomic dec"
  (rdna-d (rdna-mem-atomic :buffer :dec 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_dec_u32 32 "[RDNA2ISA] BUFFER_ATOMIC_DEC_U32: mubuf 32-bit atomic dec"
  (rdna-d (rdna-mem-atomic :buffer :dec 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_dec_u64 64 "[RDNA2ISA] BUFFER_ATOMIC_DEC_U64: mubuf 64-bit atomic dec"
  (rdna-d (rdna-mem-atomic :buffer :dec 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_dec_x2 64 "[RDNA2ISA] BUFFER_ATOMIC_DEC_X2: mubuf 64-bit atomic dec"
  (rdna-d (rdna-mem-atomic :buffer :dec 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_fcmpswap 32 "[RDNA2ISA] BUFFER_ATOMIC_FCMPSWAP: mubuf 32-bit atomic fcmpswap"
  (rdna-d (rdna-mem-atomic :buffer :fcmpswap 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_fcmpswap_x2 64 "[RDNA2ISA] BUFFER_ATOMIC_FCMPSWAP_X2: mubuf 64-bit atomic fcmpswap"
  (rdna-d (rdna-mem-atomic :buffer :fcmpswap 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_fmax 32 "[RDNA2ISA] BUFFER_ATOMIC_FMAX: mubuf 32-bit atomic fmax"
  (rdna-d (rdna-mem-atomic :buffer :fmax 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_fmax_x2 64 "[RDNA2ISA] BUFFER_ATOMIC_FMAX_X2: mubuf 64-bit atomic fmax"
  (rdna-d (rdna-mem-atomic :buffer :fmax 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_fmin 32 "[RDNA2ISA] BUFFER_ATOMIC_FMIN: mubuf 32-bit atomic fmin"
  (rdna-d (rdna-mem-atomic :buffer :fmin 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_fmin_x2 64 "[RDNA2ISA] BUFFER_ATOMIC_FMIN_X2: mubuf 64-bit atomic fmin"
  (rdna-d (rdna-mem-atomic :buffer :fmin 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_inc 32 "[RDNA2ISA] BUFFER_ATOMIC_INC: mubuf 32-bit atomic inc"
  (rdna-d (rdna-mem-atomic :buffer :inc 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_inc_u32 32 "[RDNA2ISA] BUFFER_ATOMIC_INC_U32: mubuf 32-bit atomic inc"
  (rdna-d (rdna-mem-atomic :buffer :inc 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_inc_u64 64 "[RDNA2ISA] BUFFER_ATOMIC_INC_U64: mubuf 64-bit atomic inc"
  (rdna-d (rdna-mem-atomic :buffer :inc 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_inc_x2 64 "[RDNA2ISA] BUFFER_ATOMIC_INC_X2: mubuf 64-bit atomic inc"
  (rdna-d (rdna-mem-atomic :buffer :inc 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_max_f32 32 "[RDNA2ISA] BUFFER_ATOMIC_MAX_F32: mubuf 32-bit atomic fmax"
  (rdna-d (rdna-mem-atomic :buffer :fmax 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_max_i32 32 "[RDNA2ISA] BUFFER_ATOMIC_MAX_I32: mubuf 32-bit atomic smax"
  (rdna-d (rdna-mem-atomic :buffer :smax 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_max_i64 64 "[RDNA2ISA] BUFFER_ATOMIC_MAX_I64: mubuf 64-bit atomic smax"
  (rdna-d (rdna-mem-atomic :buffer :smax 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_max_u32 32 "[RDNA2ISA] BUFFER_ATOMIC_MAX_U32: mubuf 32-bit atomic umax"
  (rdna-d (rdna-mem-atomic :buffer :umax 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_max_u64 64 "[RDNA2ISA] BUFFER_ATOMIC_MAX_U64: mubuf 64-bit atomic umax"
  (rdna-d (rdna-mem-atomic :buffer :umax 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_min_f32 32 "[RDNA2ISA] BUFFER_ATOMIC_MIN_F32: mubuf 32-bit atomic fmin"
  (rdna-d (rdna-mem-atomic :buffer :fmin 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_min_i32 32 "[RDNA2ISA] BUFFER_ATOMIC_MIN_I32: mubuf 32-bit atomic smin"
  (rdna-d (rdna-mem-atomic :buffer :smin 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_min_i64 64 "[RDNA2ISA] BUFFER_ATOMIC_MIN_I64: mubuf 64-bit atomic smin"
  (rdna-d (rdna-mem-atomic :buffer :smin 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_min_u32 32 "[RDNA2ISA] BUFFER_ATOMIC_MIN_U32: mubuf 32-bit atomic umin"
  (rdna-d (rdna-mem-atomic :buffer :umin 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_min_u64 64 "[RDNA2ISA] BUFFER_ATOMIC_MIN_U64: mubuf 64-bit atomic umin"
  (rdna-d (rdna-mem-atomic :buffer :umin 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_or 32 "[RDNA2ISA] BUFFER_ATOMIC_OR: mubuf 32-bit atomic or"
  (rdna-d (rdna-mem-atomic :buffer :or 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_or_b32 32 "[RDNA2ISA] BUFFER_ATOMIC_OR_B32: mubuf 32-bit atomic or"
  (rdna-d (rdna-mem-atomic :buffer :or 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_or_b64 64 "[RDNA2ISA] BUFFER_ATOMIC_OR_B64: mubuf 64-bit atomic or"
  (rdna-d (rdna-mem-atomic :buffer :or 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_or_x2 64 "[RDNA2ISA] BUFFER_ATOMIC_OR_X2: mubuf 64-bit atomic or"
  (rdna-d (rdna-mem-atomic :buffer :or 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_smax 32 "[RDNA2ISA] BUFFER_ATOMIC_SMAX: mubuf 32-bit atomic smax"
  (rdna-d (rdna-mem-atomic :buffer :smax 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_smax_x2 64 "[RDNA2ISA] BUFFER_ATOMIC_SMAX_X2: mubuf 64-bit atomic smax"
  (rdna-d (rdna-mem-atomic :buffer :smax 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_smin 32 "[RDNA2ISA] BUFFER_ATOMIC_SMIN: mubuf 32-bit atomic smin"
  (rdna-d (rdna-mem-atomic :buffer :smin 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_smin_x2 64 "[RDNA2ISA] BUFFER_ATOMIC_SMIN_X2: mubuf 64-bit atomic smin"
  (rdna-d (rdna-mem-atomic :buffer :smin 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_sub 32 "[RDNA2ISA] BUFFER_ATOMIC_SUB: mubuf 32-bit atomic sub"
  (rdna-d (rdna-mem-atomic :buffer :sub 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_sub_u32 32 "[RDNA2ISA] BUFFER_ATOMIC_SUB_U32: mubuf 32-bit atomic sub"
  (rdna-d (rdna-mem-atomic :buffer :sub 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_sub_u64 64 "[RDNA2ISA] BUFFER_ATOMIC_SUB_U64: mubuf 64-bit atomic sub"
  (rdna-d (rdna-mem-atomic :buffer :sub 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_sub_x2 64 "[RDNA2ISA] BUFFER_ATOMIC_SUB_X2: mubuf 64-bit atomic sub"
  (rdna-d (rdna-mem-atomic :buffer :sub 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_swap 32 "[RDNA2ISA] BUFFER_ATOMIC_SWAP: mubuf 32-bit atomic swap"
  (rdna-d (rdna-mem-atomic :buffer :swap 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_swap_b32 32 "[RDNA2ISA] BUFFER_ATOMIC_SWAP_B32: mubuf 32-bit atomic swap"
  (rdna-d (rdna-mem-atomic :buffer :swap 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_swap_b64 64 "[RDNA2ISA] BUFFER_ATOMIC_SWAP_B64: mubuf 64-bit atomic swap"
  (rdna-d (rdna-mem-atomic :buffer :swap 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_swap_x2 64 "[RDNA2ISA] BUFFER_ATOMIC_SWAP_X2: mubuf 64-bit atomic swap"
  (rdna-d (rdna-mem-atomic :buffer :swap 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_umax 32 "[RDNA2ISA] BUFFER_ATOMIC_UMAX: mubuf 32-bit atomic umax"
  (rdna-d (rdna-mem-atomic :buffer :umax 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_umax_x2 64 "[RDNA2ISA] BUFFER_ATOMIC_UMAX_X2: mubuf 64-bit atomic umax"
  (rdna-d (rdna-mem-atomic :buffer :umax 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_umin 32 "[RDNA2ISA] BUFFER_ATOMIC_UMIN: mubuf 32-bit atomic umin"
  (rdna-d (rdna-mem-atomic :buffer :umin 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_umin_x2 64 "[RDNA2ISA] BUFFER_ATOMIC_UMIN_X2: mubuf 64-bit atomic umin"
  (rdna-d (rdna-mem-atomic :buffer :umin 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_xor 32 "[RDNA2ISA] BUFFER_ATOMIC_XOR: mubuf 32-bit atomic xor"
  (rdna-d (rdna-mem-atomic :buffer :xor 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_xor_b32 32 "[RDNA2ISA] BUFFER_ATOMIC_XOR_B32: mubuf 32-bit atomic xor"
  (rdna-d (rdna-mem-atomic :buffer :xor 32 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_xor_b64 64 "[RDNA2ISA] BUFFER_ATOMIC_XOR_B64: mubuf 64-bit atomic xor"
  (rdna-d (rdna-mem-atomic :buffer :xor 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_atomic_xor_x2 64 "[RDNA2ISA] BUFFER_ATOMIC_XOR_X2: mubuf 64-bit atomic xor"
  (rdna-d (rdna-mem-atomic :buffer :xor 64 (rdna-s 0) (rdna-s 1))))
(defrdnasem-hand buffer_gl0_inv 32 "[RDNA2ISA] 12.15 BUFFER_GL0_INV: invalidate GL0 vector data cache"
  (rdna-sys :gl0-inv 0))
(defrdnasem-hand buffer_gl1_inv 32 "[RDNA2ISA] 12.15 BUFFER_GL1_INV: invalidate GL1 cache"
  (rdna-sys :gl1-inv 0))
(defrdnasem-hand buffer_load_b128 128 "[RDNA2ISA] BUFFER_LOAD_B128: mubuf load b128"
  (rdna-d (rdna-mem-load :buffer :raw 128 4 :none nil)))
(defrdnasem-hand buffer_load_b32 32 "[RDNA2ISA] BUFFER_LOAD_B32: mubuf load b32"
  (rdna-d (rdna-mem-load :buffer :raw 32 1 :none nil)))
(defrdnasem-hand buffer_load_b64 64 "[RDNA2ISA] BUFFER_LOAD_B64: mubuf load b64"
  (rdna-d (rdna-mem-load :buffer :raw 64 2 :none nil)))
(defrdnasem-hand buffer_load_b96 96 "[RDNA2ISA] BUFFER_LOAD_B96: mubuf load b96"
  (rdna-d (rdna-mem-load :buffer :raw 96 3 :none nil)))
(defrdnasem-hand buffer_load_d16_b16 32 "[RDNA2ISA] BUFFER_LOAD_D16_B16: mubuf load d16_b16"
  (rdna-d (rdna-mem-load :buffer :raw 16 1 :none :lo)))
(defrdnasem-hand buffer_load_d16_format_x 32 "[RDNA2ISA] BUFFER_LOAD_D16_FORMAT_X: formatted mubuf load (x)"
  (rdna-d (rdna-mem-load :buffer :format 32 1 :none :lo)))
(defrdnasem-hand buffer_load_d16_format_xy 32 "[RDNA2ISA] BUFFER_LOAD_D16_FORMAT_XY: formatted mubuf load (xy)"
  (rdna-d (rdna-mem-load :buffer :format 32 2 :none :lo)))
(defrdnasem-hand buffer_load_d16_format_xyz 48 "[RDNA2ISA] BUFFER_LOAD_D16_FORMAT_XYZ: formatted mubuf load (xyz)"
  (rdna-d (rdna-mem-load :buffer :format 48 3 :none :lo)))
(defrdnasem-hand buffer_load_d16_format_xyzw 64 "[RDNA2ISA] BUFFER_LOAD_D16_FORMAT_XYZW: formatted mubuf load (xyzw)"
  (rdna-d (rdna-mem-load :buffer :format 64 4 :none :lo)))
(defrdnasem-hand buffer_load_d16_hi_b16 32 "[RDNA2ISA] BUFFER_LOAD_D16_HI_B16: mubuf load d16_hi_b16"
  (rdna-d (rdna-mem-load :buffer :raw 16 1 :none :hi)))
(defrdnasem-hand buffer_load_d16_hi_format_x 32 "[RDNA2ISA] BUFFER_LOAD_D16_HI_FORMAT_X: formatted mubuf load (x)"
  (rdna-d (rdna-mem-load :buffer :format 32 1 :none :hi)))
(defrdnasem-hand buffer_load_d16_hi_i8 32 "[RDNA2ISA] BUFFER_LOAD_D16_HI_I8: mubuf load d16_hi_i8"
  (rdna-d (rdna-mem-load :buffer :raw 8 1 :sext :hi)))
(defrdnasem-hand buffer_load_d16_hi_u8 32 "[RDNA2ISA] BUFFER_LOAD_D16_HI_U8: mubuf load d16_hi_u8"
  (rdna-d (rdna-mem-load :buffer :raw 8 1 :zext :hi)))
(defrdnasem-hand buffer_load_d16_i8 32 "[RDNA2ISA] BUFFER_LOAD_D16_I8: mubuf load d16_i8"
  (rdna-d (rdna-mem-load :buffer :raw 8 1 :sext :lo)))
(defrdnasem-hand buffer_load_d16_u8 32 "[RDNA2ISA] BUFFER_LOAD_D16_U8: mubuf load d16_u8"
  (rdna-d (rdna-mem-load :buffer :raw 8 1 :zext :lo)))
(defrdnasem-hand buffer_load_dword 32 "[RDNA2ISA] BUFFER_LOAD_DWORD: mubuf load dword"
  (rdna-d (rdna-mem-load :buffer :raw 32 1 :none nil)))
(defrdnasem-hand buffer_load_dwordx2 64 "[RDNA2ISA] BUFFER_LOAD_DWORDX2: mubuf load dwordx2"
  (rdna-d (rdna-mem-load :buffer :raw 64 2 :none nil)))
(defrdnasem-hand buffer_load_dwordx3 96 "[RDNA2ISA] BUFFER_LOAD_DWORDX3: mubuf load dwordx3"
  (rdna-d (rdna-mem-load :buffer :raw 96 3 :none nil)))
(defrdnasem-hand buffer_load_dwordx4 128 "[RDNA2ISA] BUFFER_LOAD_DWORDX4: mubuf load dwordx4"
  (rdna-d (rdna-mem-load :buffer :raw 128 4 :none nil)))
(defrdnasem-hand buffer_load_format_d16_hi_x 32 "[RDNA2ISA] BUFFER_LOAD_FORMAT_D16_HI_X: formatted mubuf load (x)"
  (rdna-d (rdna-mem-load :buffer :format 32 1 :none :hi)))
(defrdnasem-hand buffer_load_format_d16_x 32 "[RDNA2ISA] BUFFER_LOAD_FORMAT_D16_X: formatted mubuf load (x)"
  (rdna-d (rdna-mem-load :buffer :format 32 1 :none :lo)))
(defrdnasem-hand buffer_load_format_d16_xy 32 "[RDNA2ISA] BUFFER_LOAD_FORMAT_D16_XY: formatted mubuf load (xy)"
  (rdna-d (rdna-mem-load :buffer :format 32 2 :none :lo)))
(defrdnasem-hand buffer_load_format_d16_xyz 48 "[RDNA2ISA] BUFFER_LOAD_FORMAT_D16_XYZ: formatted mubuf load (xyz)"
  (rdna-d (rdna-mem-load :buffer :format 48 3 :none :lo)))
(defrdnasem-hand buffer_load_format_d16_xyzw 64 "[RDNA2ISA] BUFFER_LOAD_FORMAT_D16_XYZW: formatted mubuf load (xyzw)"
  (rdna-d (rdna-mem-load :buffer :format 64 4 :none :lo)))
(defrdnasem-hand buffer_load_format_x 32 "[RDNA2ISA] BUFFER_LOAD_FORMAT_X: formatted mubuf load (x)"
  (rdna-d (rdna-mem-load :buffer :format 32 1 :none nil)))
(defrdnasem-hand buffer_load_format_xy 64 "[RDNA2ISA] BUFFER_LOAD_FORMAT_XY: formatted mubuf load (xy)"
  (rdna-d (rdna-mem-load :buffer :format 64 2 :none nil)))
(defrdnasem-hand buffer_load_format_xyz 96 "[RDNA2ISA] BUFFER_LOAD_FORMAT_XYZ: formatted mubuf load (xyz)"
  (rdna-d (rdna-mem-load :buffer :format 96 3 :none nil)))
(defrdnasem-hand buffer_load_format_xyzw 128 "[RDNA2ISA] BUFFER_LOAD_FORMAT_XYZW: formatted mubuf load (xyzw)"
  (rdna-d (rdna-mem-load :buffer :format 128 4 :none nil)))
(defrdnasem-hand buffer_load_i16 32 "[RDNA2ISA] BUFFER_LOAD_I16: mubuf load i16"
  (rdna-d (rdna-mem-load :buffer :raw 16 1 :sext nil)))
(defrdnasem-hand buffer_load_i8 32 "[RDNA2ISA] BUFFER_LOAD_I8: mubuf load i8"
  (rdna-d (rdna-mem-load :buffer :raw 8 1 :sext nil)))
(defrdnasem-hand buffer_load_sbyte 32 "[RDNA2ISA] BUFFER_LOAD_SBYTE: mubuf load sbyte"
  (rdna-d (rdna-mem-load :buffer :raw 8 1 :sext nil)))
(defrdnasem-hand buffer_load_sbyte_d16 32 "[RDNA2ISA] BUFFER_LOAD_SBYTE_D16: mubuf load sbyte_d16"
  (rdna-d (rdna-mem-load :buffer :raw 8 1 :sext :lo)))
(defrdnasem-hand buffer_load_sbyte_d16_hi 32 "[RDNA2ISA] BUFFER_LOAD_SBYTE_D16_HI: mubuf load sbyte_d16_hi"
  (rdna-d (rdna-mem-load :buffer :raw 8 1 :sext :hi)))
(defrdnasem-hand buffer_load_short_d16 32 "[RDNA2ISA] BUFFER_LOAD_SHORT_D16: mubuf load short_d16"
  (rdna-d (rdna-mem-load :buffer :raw 16 1 :none :lo)))
(defrdnasem-hand buffer_load_short_d16_hi 32 "[RDNA2ISA] BUFFER_LOAD_SHORT_D16_HI: mubuf load short_d16_hi"
  (rdna-d (rdna-mem-load :buffer :raw 16 1 :none :hi)))
(defrdnasem-hand buffer_load_sshort 32 "[RDNA2ISA] BUFFER_LOAD_SSHORT: mubuf load sshort"
  (rdna-d (rdna-mem-load :buffer :raw 16 1 :sext nil)))
(defrdnasem-hand buffer_load_u16 32 "[RDNA2ISA] BUFFER_LOAD_U16: mubuf load u16"
  (rdna-d (rdna-mem-load :buffer :raw 16 1 :zext nil)))
(defrdnasem-hand buffer_load_u8 32 "[RDNA2ISA] BUFFER_LOAD_U8: mubuf load u8"
  (rdna-d (rdna-mem-load :buffer :raw 8 1 :zext nil)))
(defrdnasem-hand buffer_load_ubyte 32 "[RDNA2ISA] BUFFER_LOAD_UBYTE: mubuf load ubyte"
  (rdna-d (rdna-mem-load :buffer :raw 8 1 :zext nil)))
(defrdnasem-hand buffer_load_ubyte_d16 32 "[RDNA2ISA] BUFFER_LOAD_UBYTE_D16: mubuf load ubyte_d16"
  (rdna-d (rdna-mem-load :buffer :raw 8 1 :zext :lo)))
(defrdnasem-hand buffer_load_ubyte_d16_hi 32 "[RDNA2ISA] BUFFER_LOAD_UBYTE_D16_HI: mubuf load ubyte_d16_hi"
  (rdna-d (rdna-mem-load :buffer :raw 8 1 :zext :hi)))
(defrdnasem-hand buffer_load_ushort 32 "[RDNA2ISA] BUFFER_LOAD_USHORT: mubuf load ushort"
  (rdna-d (rdna-mem-load :buffer :raw 16 1 :zext nil)))
(defrdnasem-hand buffer_store_b128 128 "[RDNA2ISA] BUFFER_STORE_B128: mubuf store b128"
  (rdna-mem-store :buffer :raw 128 4 nil))
(defrdnasem-hand buffer_store_b16 16 "[RDNA2ISA] BUFFER_STORE_B16: mubuf store b16"
  (rdna-mem-store :buffer :raw 16 1 nil))
(defrdnasem-hand buffer_store_b32 32 "[RDNA2ISA] BUFFER_STORE_B32: mubuf store b32"
  (rdna-mem-store :buffer :raw 32 1 nil))
(defrdnasem-hand buffer_store_b64 64 "[RDNA2ISA] BUFFER_STORE_B64: mubuf store b64"
  (rdna-mem-store :buffer :raw 64 2 nil))
(defrdnasem-hand buffer_store_b8 8 "[RDNA2ISA] BUFFER_STORE_B8: mubuf store b8"
  (rdna-mem-store :buffer :raw 8 1 nil))
(defrdnasem-hand buffer_store_b96 96 "[RDNA2ISA] BUFFER_STORE_B96: mubuf store b96"
  (rdna-mem-store :buffer :raw 96 3 nil))
(defrdnasem-hand buffer_store_byte 8 "[RDNA2ISA] BUFFER_STORE_BYTE: mubuf store byte"
  (rdna-mem-store :buffer :raw 8 1 nil))
(defrdnasem-hand buffer_store_byte_d16_hi 8 "[RDNA2ISA] BUFFER_STORE_BYTE_D16_HI: mubuf store byte_d16_hi"
  (rdna-mem-store :buffer :raw 8 1 :hi))
(defrdnasem-hand buffer_store_d16_format_x 32 "[RDNA2ISA] BUFFER_STORE_D16_FORMAT_X: formatted mubuf store (x)"
  (rdna-mem-store :buffer :format 32 1 :lo))
(defrdnasem-hand buffer_store_d16_format_xy 32 "[RDNA2ISA] BUFFER_STORE_D16_FORMAT_XY: formatted mubuf store (xy)"
  (rdna-mem-store :buffer :format 32 2 :lo))
(defrdnasem-hand buffer_store_d16_format_xyz 48 "[RDNA2ISA] BUFFER_STORE_D16_FORMAT_XYZ: formatted mubuf store (xyz)"
  (rdna-mem-store :buffer :format 48 3 :lo))
(defrdnasem-hand buffer_store_d16_format_xyzw 64 "[RDNA2ISA] BUFFER_STORE_D16_FORMAT_XYZW: formatted mubuf store (xyzw)"
  (rdna-mem-store :buffer :format 64 4 :lo))
(defrdnasem-hand buffer_store_d16_hi_b16 16 "[RDNA2ISA] BUFFER_STORE_D16_HI_B16: mubuf store d16_hi_b16"
  (rdna-mem-store :buffer :raw 16 1 :hi))
(defrdnasem-hand buffer_store_d16_hi_b8 8 "[RDNA2ISA] BUFFER_STORE_D16_HI_B8: mubuf store d16_hi_b8"
  (rdna-mem-store :buffer :raw 8 1 :hi))
(defrdnasem-hand buffer_store_d16_hi_format_x 32 "[RDNA2ISA] BUFFER_STORE_D16_HI_FORMAT_X: formatted mubuf store (x)"
  (rdna-mem-store :buffer :format 32 1 :hi))
(defrdnasem-hand buffer_store_dword 32 "[RDNA2ISA] BUFFER_STORE_DWORD: mubuf store dword"
  (rdna-mem-store :buffer :raw 32 1 nil))
(defrdnasem-hand buffer_store_dwordx2 64 "[RDNA2ISA] BUFFER_STORE_DWORDX2: mubuf store dwordx2"
  (rdna-mem-store :buffer :raw 64 2 nil))
(defrdnasem-hand buffer_store_dwordx3 96 "[RDNA2ISA] BUFFER_STORE_DWORDX3: mubuf store dwordx3"
  (rdna-mem-store :buffer :raw 96 3 nil))
(defrdnasem-hand buffer_store_dwordx4 128 "[RDNA2ISA] BUFFER_STORE_DWORDX4: mubuf store dwordx4"
  (rdna-mem-store :buffer :raw 128 4 nil))
(defrdnasem-hand buffer_store_format_d16_hi_x 32 "[RDNA2ISA] BUFFER_STORE_FORMAT_D16_HI_X: formatted mubuf store (x)"
  (rdna-mem-store :buffer :format 32 1 :hi))
(defrdnasem-hand buffer_store_format_d16_x 32 "[RDNA2ISA] BUFFER_STORE_FORMAT_D16_X: formatted mubuf store (x)"
  (rdna-mem-store :buffer :format 32 1 :lo))
(defrdnasem-hand buffer_store_format_d16_xy 32 "[RDNA2ISA] BUFFER_STORE_FORMAT_D16_XY: formatted mubuf store (xy)"
  (rdna-mem-store :buffer :format 32 2 :lo))
(defrdnasem-hand buffer_store_format_d16_xyz 48 "[RDNA2ISA] BUFFER_STORE_FORMAT_D16_XYZ: formatted mubuf store (xyz)"
  (rdna-mem-store :buffer :format 48 3 :lo))
(defrdnasem-hand buffer_store_format_d16_xyzw 64 "[RDNA2ISA] BUFFER_STORE_FORMAT_D16_XYZW: formatted mubuf store (xyzw)"
  (rdna-mem-store :buffer :format 64 4 :lo))
(defrdnasem-hand buffer_store_format_x 32 "[RDNA2ISA] BUFFER_STORE_FORMAT_X: formatted mubuf store (x)"
  (rdna-mem-store :buffer :format 32 1 nil))
(defrdnasem-hand buffer_store_format_xy 64 "[RDNA2ISA] BUFFER_STORE_FORMAT_XY: formatted mubuf store (xy)"
  (rdna-mem-store :buffer :format 64 2 nil))
(defrdnasem-hand buffer_store_format_xyz 96 "[RDNA2ISA] BUFFER_STORE_FORMAT_XYZ: formatted mubuf store (xyz)"
  (rdna-mem-store :buffer :format 96 3 nil))
(defrdnasem-hand buffer_store_format_xyzw 128 "[RDNA2ISA] BUFFER_STORE_FORMAT_XYZW: formatted mubuf store (xyzw)"
  (rdna-mem-store :buffer :format 128 4 nil))
(defrdnasem-hand buffer_store_short 16 "[RDNA2ISA] BUFFER_STORE_SHORT: mubuf store short"
  (rdna-mem-store :buffer :raw 16 1 nil))
(defrdnasem-hand buffer_store_short_d16_hi 16 "[RDNA2ISA] BUFFER_STORE_SHORT_D16_HI: mubuf store short_d16_hi"
  (rdna-mem-store :buffer :raw 16 1 :hi))

;; ---- MTBUF typed format buffer loads and stores (24 opcodes) ----
(defrdnasem-hand tbuffer_load_d16_format_x 32 "[RDNA2ISA] TBUFFER_LOAD_D16_FORMAT_X: formatted mtbuf load (x)"
  (rdna-d (rdna-mem-load :tbuffer :format 32 1 :none :lo)))
(defrdnasem-hand tbuffer_load_d16_format_xy 32 "[RDNA2ISA] TBUFFER_LOAD_D16_FORMAT_XY: formatted mtbuf load (xy)"
  (rdna-d (rdna-mem-load :tbuffer :format 32 2 :none :lo)))
(defrdnasem-hand tbuffer_load_d16_format_xyz 48 "[RDNA2ISA] TBUFFER_LOAD_D16_FORMAT_XYZ: formatted mtbuf load (xyz)"
  (rdna-d (rdna-mem-load :tbuffer :format 48 3 :none :lo)))
(defrdnasem-hand tbuffer_load_d16_format_xyzw 64 "[RDNA2ISA] TBUFFER_LOAD_D16_FORMAT_XYZW: formatted mtbuf load (xyzw)"
  (rdna-d (rdna-mem-load :tbuffer :format 64 4 :none :lo)))
(defrdnasem-hand tbuffer_load_format_d16_x 32 "[RDNA2ISA] TBUFFER_LOAD_FORMAT_D16_X: formatted mtbuf load (x)"
  (rdna-d (rdna-mem-load :tbuffer :format 32 1 :none :lo)))
(defrdnasem-hand tbuffer_load_format_d16_xy 32 "[RDNA2ISA] TBUFFER_LOAD_FORMAT_D16_XY: formatted mtbuf load (xy)"
  (rdna-d (rdna-mem-load :tbuffer :format 32 2 :none :lo)))
(defrdnasem-hand tbuffer_load_format_d16_xyz 48 "[RDNA2ISA] TBUFFER_LOAD_FORMAT_D16_XYZ: formatted mtbuf load (xyz)"
  (rdna-d (rdna-mem-load :tbuffer :format 48 3 :none :lo)))
(defrdnasem-hand tbuffer_load_format_d16_xyzw 64 "[RDNA2ISA] TBUFFER_LOAD_FORMAT_D16_XYZW: formatted mtbuf load (xyzw)"
  (rdna-d (rdna-mem-load :tbuffer :format 64 4 :none :lo)))
(defrdnasem-hand tbuffer_load_format_x 32 "[RDNA2ISA] TBUFFER_LOAD_FORMAT_X: formatted mtbuf load (x)"
  (rdna-d (rdna-mem-load :tbuffer :format 32 1 :none nil)))
(defrdnasem-hand tbuffer_load_format_xy 64 "[RDNA2ISA] TBUFFER_LOAD_FORMAT_XY: formatted mtbuf load (xy)"
  (rdna-d (rdna-mem-load :tbuffer :format 64 2 :none nil)))
(defrdnasem-hand tbuffer_load_format_xyz 96 "[RDNA2ISA] TBUFFER_LOAD_FORMAT_XYZ: formatted mtbuf load (xyz)"
  (rdna-d (rdna-mem-load :tbuffer :format 96 3 :none nil)))
(defrdnasem-hand tbuffer_load_format_xyzw 128 "[RDNA2ISA] TBUFFER_LOAD_FORMAT_XYZW: formatted mtbuf load (xyzw)"
  (rdna-d (rdna-mem-load :tbuffer :format 128 4 :none nil)))
(defrdnasem-hand tbuffer_store_d16_format_x 32 "[RDNA2ISA] TBUFFER_STORE_D16_FORMAT_X: formatted mtbuf store (x)"
  (rdna-mem-store :tbuffer :format 32 1 :lo))
(defrdnasem-hand tbuffer_store_d16_format_xy 32 "[RDNA2ISA] TBUFFER_STORE_D16_FORMAT_XY: formatted mtbuf store (xy)"
  (rdna-mem-store :tbuffer :format 32 2 :lo))
(defrdnasem-hand tbuffer_store_d16_format_xyz 48 "[RDNA2ISA] TBUFFER_STORE_D16_FORMAT_XYZ: formatted mtbuf store (xyz)"
  (rdna-mem-store :tbuffer :format 48 3 :lo))
(defrdnasem-hand tbuffer_store_d16_format_xyzw 64 "[RDNA2ISA] TBUFFER_STORE_D16_FORMAT_XYZW: formatted mtbuf store (xyzw)"
  (rdna-mem-store :tbuffer :format 64 4 :lo))
(defrdnasem-hand tbuffer_store_format_d16_x 32 "[RDNA2ISA] TBUFFER_STORE_FORMAT_D16_X: formatted mtbuf store (x)"
  (rdna-mem-store :tbuffer :format 32 1 :lo))
(defrdnasem-hand tbuffer_store_format_d16_xy 32 "[RDNA2ISA] TBUFFER_STORE_FORMAT_D16_XY: formatted mtbuf store (xy)"
  (rdna-mem-store :tbuffer :format 32 2 :lo))
(defrdnasem-hand tbuffer_store_format_d16_xyz 48 "[RDNA2ISA] TBUFFER_STORE_FORMAT_D16_XYZ: formatted mtbuf store (xyz)"
  (rdna-mem-store :tbuffer :format 48 3 :lo))
(defrdnasem-hand tbuffer_store_format_d16_xyzw 64 "[RDNA2ISA] TBUFFER_STORE_FORMAT_D16_XYZW: formatted mtbuf store (xyzw)"
  (rdna-mem-store :tbuffer :format 64 4 :lo))
(defrdnasem-hand tbuffer_store_format_x 32 "[RDNA2ISA] TBUFFER_STORE_FORMAT_X: formatted mtbuf store (x)"
  (rdna-mem-store :tbuffer :format 32 1 nil))
(defrdnasem-hand tbuffer_store_format_xy 64 "[RDNA2ISA] TBUFFER_STORE_FORMAT_XY: formatted mtbuf store (xy)"
  (rdna-mem-store :tbuffer :format 64 2 nil))
(defrdnasem-hand tbuffer_store_format_xyz 96 "[RDNA2ISA] TBUFFER_STORE_FORMAT_XYZ: formatted mtbuf store (xyz)"
  (rdna-mem-store :tbuffer :format 96 3 nil))
(defrdnasem-hand tbuffer_store_format_xyzw 128 "[RDNA2ISA] TBUFFER_STORE_FORMAT_XYZW: formatted mtbuf store (xyzw)"
  (rdna-mem-store :tbuffer :format 128 4 nil))

;; ---- MIMG image loads, stores, atomics, sampling, gather and BVH ray intersection (130 opcodes) ----
(defrdnasem-hand image_atomic_add 32 "[RDNA2ISA] 12.16 IMAGE_ATOMIC_ADD: image atomic add"
  (rdna-d (rdna-img-op :atomic :add)))
(defrdnasem-hand image_atomic_and 32 "[RDNA2ISA] 12.16 IMAGE_ATOMIC_AND: image atomic and"
  (rdna-d (rdna-img-op :atomic :and)))
(defrdnasem-hand image_atomic_cmpswap 32 "[RDNA2ISA] 12.16 IMAGE_ATOMIC_CMPSWAP: image atomic cmpswap"
  (rdna-d (rdna-img-op :atomic :cmpswap)))
(defrdnasem-hand image_atomic_dec 32 "[RDNA2ISA] 12.16 IMAGE_ATOMIC_DEC: image atomic dec"
  (rdna-d (rdna-img-op :atomic :dec)))
(defrdnasem-hand image_atomic_fcmpswap 32 "[RDNA2ISA] 12.16 IMAGE_ATOMIC_FCMPSWAP: image atomic fcmpswap"
  (rdna-d (rdna-img-op :atomic :fcmpswap)))
(defrdnasem-hand image_atomic_fmax 32 "[RDNA2ISA] 12.16 IMAGE_ATOMIC_FMAX: image atomic fmax"
  (rdna-d (rdna-img-op :atomic :fmax)))
(defrdnasem-hand image_atomic_fmin 32 "[RDNA2ISA] 12.16 IMAGE_ATOMIC_FMIN: image atomic fmin"
  (rdna-d (rdna-img-op :atomic :fmin)))
(defrdnasem-hand image_atomic_inc 32 "[RDNA2ISA] 12.16 IMAGE_ATOMIC_INC: image atomic inc"
  (rdna-d (rdna-img-op :atomic :inc)))
(defrdnasem-hand image_atomic_or 32 "[RDNA2ISA] 12.16 IMAGE_ATOMIC_OR: image atomic or"
  (rdna-d (rdna-img-op :atomic :or)))
(defrdnasem-hand image_atomic_smax 32 "[RDNA2ISA] 12.16 IMAGE_ATOMIC_SMAX: image atomic smax"
  (rdna-d (rdna-img-op :atomic :smax)))
(defrdnasem-hand image_atomic_smin 32 "[RDNA2ISA] 12.16 IMAGE_ATOMIC_SMIN: image atomic smin"
  (rdna-d (rdna-img-op :atomic :smin)))
(defrdnasem-hand image_atomic_sub 32 "[RDNA2ISA] 12.16 IMAGE_ATOMIC_SUB: image atomic sub"
  (rdna-d (rdna-img-op :atomic :sub)))
(defrdnasem-hand image_atomic_swap 32 "[RDNA2ISA] 12.16 IMAGE_ATOMIC_SWAP: image atomic swap"
  (rdna-d (rdna-img-op :atomic :swap)))
(defrdnasem-hand image_atomic_umax 32 "[RDNA2ISA] 12.16 IMAGE_ATOMIC_UMAX: image atomic umax"
  (rdna-d (rdna-img-op :atomic :umax)))
(defrdnasem-hand image_atomic_umin 32 "[RDNA2ISA] 12.16 IMAGE_ATOMIC_UMIN: image atomic umin"
  (rdna-d (rdna-img-op :atomic :umin)))
(defrdnasem-hand image_atomic_xor 32 "[RDNA2ISA] 12.16 IMAGE_ATOMIC_XOR: image atomic xor"
  (rdna-d (rdna-img-op :atomic :xor)))
(defrdnasem-hand image_bvh64_intersect_ray 128 "[RDNA2ISA] 12.16 IMAGE_BVH64_INTERSECT_RAY: 64-bit ray-BVH box/triangle intersection"
  (rdna-d (rdna-img-op :bvh-intersect :b64)))
(defrdnasem-hand image_bvh_intersect_ray 128 "[RDNA2ISA] 12.16 IMAGE_BVH_INTERSECT_RAY: 32-bit ray-BVH box/triangle intersection"
  (rdna-d (rdna-img-op :bvh-intersect :b32)))
(defrdnasem-hand image_gather4 128 "[RDNA2ISA] 12.16 IMAGE_GATHER4: image gather4 (base)"
  (rdna-d (rdna-img-op :gather4 '(:none))))
(defrdnasem-hand image_gather4_b 128 "[RDNA2ISA] 12.16 IMAGE_GATHER4_B: image gather4 (b)"
  (rdna-d (rdna-img-op :gather4 '(:b))))
(defrdnasem-hand image_gather4_b_cl 128 "[RDNA2ISA] 12.16 IMAGE_GATHER4_B_CL: image gather4 (b_cl)"
  (rdna-d (rdna-img-op :gather4 '(:b :cl))))
(defrdnasem-hand image_gather4_b_cl_o 128 "[RDNA2ISA] 12.16 IMAGE_GATHER4_B_CL_O: image gather4 (b_cl_o)"
  (rdna-d (rdna-img-op :gather4 '(:b :cl :o))))
(defrdnasem-hand image_gather4_b_o 128 "[RDNA2ISA] 12.16 IMAGE_GATHER4_B_O: image gather4 (b_o)"
  (rdna-d (rdna-img-op :gather4 '(:b :o))))
(defrdnasem-hand image_gather4_c 128 "[RDNA2ISA] 12.16 IMAGE_GATHER4_C: image gather4 (c)"
  (rdna-d (rdna-img-op :gather4 '(:c))))
(defrdnasem-hand image_gather4_c_b 128 "[RDNA2ISA] 12.16 IMAGE_GATHER4_C_B: image gather4 (c_b)"
  (rdna-d (rdna-img-op :gather4 '(:c :b))))
(defrdnasem-hand image_gather4_c_b_cl 128 "[RDNA2ISA] 12.16 IMAGE_GATHER4_C_B_CL: image gather4 (c_b_cl)"
  (rdna-d (rdna-img-op :gather4 '(:c :b :cl))))
(defrdnasem-hand image_gather4_c_b_cl_o 128 "[RDNA2ISA] 12.16 IMAGE_GATHER4_C_B_CL_O: image gather4 (c_b_cl_o)"
  (rdna-d (rdna-img-op :gather4 '(:c :b :cl :o))))
(defrdnasem-hand image_gather4_c_b_o 128 "[RDNA2ISA] 12.16 IMAGE_GATHER4_C_B_O: image gather4 (c_b_o)"
  (rdna-d (rdna-img-op :gather4 '(:c :b :o))))
(defrdnasem-hand image_gather4_c_cl 128 "[RDNA2ISA] 12.16 IMAGE_GATHER4_C_CL: image gather4 (c_cl)"
  (rdna-d (rdna-img-op :gather4 '(:c :cl))))
(defrdnasem-hand image_gather4_c_cl_o 128 "[RDNA2ISA] 12.16 IMAGE_GATHER4_C_CL_O: image gather4 (c_cl_o)"
  (rdna-d (rdna-img-op :gather4 '(:c :cl :o))))
(defrdnasem-hand image_gather4_c_l 128 "[RDNA2ISA] 12.16 IMAGE_GATHER4_C_L: image gather4 (c_l)"
  (rdna-d (rdna-img-op :gather4 '(:c :l))))
(defrdnasem-hand image_gather4_c_l_o 128 "[RDNA2ISA] 12.16 IMAGE_GATHER4_C_L_O: image gather4 (c_l_o)"
  (rdna-d (rdna-img-op :gather4 '(:c :l :o))))
(defrdnasem-hand image_gather4_c_lz 128 "[RDNA2ISA] 12.16 IMAGE_GATHER4_C_LZ: image gather4 (c_lz)"
  (rdna-d (rdna-img-op :gather4 '(:c :lz))))
(defrdnasem-hand image_gather4_c_lz_o 128 "[RDNA2ISA] 12.16 IMAGE_GATHER4_C_LZ_O: image gather4 (c_lz_o)"
  (rdna-d (rdna-img-op :gather4 '(:c :lz :o))))
(defrdnasem-hand image_gather4_c_o 128 "[RDNA2ISA] 12.16 IMAGE_GATHER4_C_O: image gather4 (c_o)"
  (rdna-d (rdna-img-op :gather4 '(:c :o))))
(defrdnasem-hand image_gather4_cl 128 "[RDNA2ISA] 12.16 IMAGE_GATHER4_CL: image gather4 (cl)"
  (rdna-d (rdna-img-op :gather4 '(:cl))))
(defrdnasem-hand image_gather4_cl_o 128 "[RDNA2ISA] 12.16 IMAGE_GATHER4_CL_O: image gather4 (cl_o)"
  (rdna-d (rdna-img-op :gather4 '(:cl :o))))
(defrdnasem-hand image_gather4_l 128 "[RDNA2ISA] 12.16 IMAGE_GATHER4_L: image gather4 (l)"
  (rdna-d (rdna-img-op :gather4 '(:l))))
(defrdnasem-hand image_gather4_l_o 128 "[RDNA2ISA] 12.16 IMAGE_GATHER4_L_O: image gather4 (l_o)"
  (rdna-d (rdna-img-op :gather4 '(:l :o))))
(defrdnasem-hand image_gather4_lz 128 "[RDNA2ISA] 12.16 IMAGE_GATHER4_LZ: image gather4 (lz)"
  (rdna-d (rdna-img-op :gather4 '(:lz))))
(defrdnasem-hand image_gather4_lz_o 128 "[RDNA2ISA] 12.16 IMAGE_GATHER4_LZ_O: image gather4 (lz_o)"
  (rdna-d (rdna-img-op :gather4 '(:lz :o))))
(defrdnasem-hand image_gather4_o 128 "[RDNA2ISA] 12.16 IMAGE_GATHER4_O: image gather4 (o)"
  (rdna-d (rdna-img-op :gather4 '(:o))))
(defrdnasem-hand image_gather4h 128 "[RDNA2ISA] 12.16 IMAGE_GATHER4H: image gather4h (base)"
  (rdna-d (rdna-img-op :gather4h '(:none))))
(defrdnasem-hand image_gather4h_pck 128 "[RDNA2ISA] 12.16 IMAGE_GATHER4H_PCK: image gather4h (pck)"
  (rdna-d (rdna-img-op :gather4h '(:pck))))
(defrdnasem-hand image_gather8h_pck 128 "[RDNA2ISA] 12.16 IMAGE_GATHER8H_PCK: image gather8h (pck)"
  (rdna-d (rdna-img-op :gather8h '(:pck))))
(defrdnasem-hand image_get_lod 128 "[RDNA2ISA] 12.16 IMAGE_GET_LOD: image get-lod"
  (rdna-d (rdna-img-op :get-lod :none)))
(defrdnasem-hand image_get_resinfo 128 "[RDNA2ISA] 12.16 IMAGE_GET_RESINFO: image get-resinfo"
  (rdna-d (rdna-img-op :get-resinfo :none)))
(defrdnasem-hand image_load 128 "[RDNA2ISA] 12.16 IMAGE_LOAD: image load (base)"
  (rdna-d (rdna-img-op :load '(:none))))
(defrdnasem-hand image_load_by2 128 "[RDNA2ISA] 12.16 IMAGE_LOAD_BY2: image load (by2)"
  (rdna-d (rdna-img-op :load '(:by2))))
(defrdnasem-hand image_load_by4 128 "[RDNA2ISA] 12.16 IMAGE_LOAD_BY4: image load (by4)"
  (rdna-d (rdna-img-op :load '(:by4))))
(defrdnasem-hand image_load_mip 128 "[RDNA2ISA] 12.16 IMAGE_LOAD_MIP: image load (mip)"
  (rdna-d (rdna-img-op :load '(:mip))))
(defrdnasem-hand image_load_mip_by2 128 "[RDNA2ISA] 12.16 IMAGE_LOAD_MIP_BY2: image load (mip_by2)"
  (rdna-d (rdna-img-op :load '(:mip :by2))))
(defrdnasem-hand image_load_mip_by4 128 "[RDNA2ISA] 12.16 IMAGE_LOAD_MIP_BY4: image load (mip_by4)"
  (rdna-d (rdna-img-op :load '(:mip :by4))))
(defrdnasem-hand image_load_mip_pck 128 "[RDNA2ISA] 12.16 IMAGE_LOAD_MIP_PCK: image load (mip_pck)"
  (rdna-d (rdna-img-op :load '(:mip :pck))))
(defrdnasem-hand image_load_mip_pck2 128 "[RDNA2ISA] 12.16 IMAGE_LOAD_MIP_PCK2: image load (mip_pck2)"
  (rdna-d (rdna-img-op :load '(:mip :pck2))))
(defrdnasem-hand image_load_mip_pck4 128 "[RDNA2ISA] 12.16 IMAGE_LOAD_MIP_PCK4: image load (mip_pck4)"
  (rdna-d (rdna-img-op :load '(:mip :pck4))))
(defrdnasem-hand image_load_mip_pck_sgn 128 "[RDNA2ISA] 12.16 IMAGE_LOAD_MIP_PCK_SGN: image load (mip_pck_sgn)"
  (rdna-d (rdna-img-op :load '(:mip :pck :sgn))))
(defrdnasem-hand image_load_pck 128 "[RDNA2ISA] 12.16 IMAGE_LOAD_PCK: image load (pck)"
  (rdna-d (rdna-img-op :load '(:pck))))
(defrdnasem-hand image_load_pck2 128 "[RDNA2ISA] 12.16 IMAGE_LOAD_PCK2: image load (pck2)"
  (rdna-d (rdna-img-op :load '(:pck2))))
(defrdnasem-hand image_load_pck4 128 "[RDNA2ISA] 12.16 IMAGE_LOAD_PCK4: image load (pck4)"
  (rdna-d (rdna-img-op :load '(:pck4))))
(defrdnasem-hand image_load_pck_sgn 128 "[RDNA2ISA] 12.16 IMAGE_LOAD_PCK_SGN: image load (pck_sgn)"
  (rdna-d (rdna-img-op :load '(:pck :sgn))))
(defrdnasem-hand image_msaa_load 128 "[RDNA2ISA] 12.16 IMAGE_MSAA_LOAD: image msaa-load"
  (rdna-d (rdna-img-op :msaa-load :none)))
(defrdnasem-hand image_sample 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE: image sample (base)"
  (rdna-d (rdna-img-op :sample '(:none))))
(defrdnasem-hand image_sample_b 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_B: image sample (b)"
  (rdna-d (rdna-img-op :sample '(:b))))
(defrdnasem-hand image_sample_b_cl 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_B_CL: image sample (b_cl)"
  (rdna-d (rdna-img-op :sample '(:b :cl))))
(defrdnasem-hand image_sample_b_cl_o 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_B_CL_O: image sample (b_cl_o)"
  (rdna-d (rdna-img-op :sample '(:b :cl :o))))
(defrdnasem-hand image_sample_b_o 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_B_O: image sample (b_o)"
  (rdna-d (rdna-img-op :sample '(:b :o))))
(defrdnasem-hand image_sample_c 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_C: image sample (c)"
  (rdna-d (rdna-img-op :sample '(:c))))
(defrdnasem-hand image_sample_c_b 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_C_B: image sample (c_b)"
  (rdna-d (rdna-img-op :sample '(:c :b))))
(defrdnasem-hand image_sample_c_b_cl 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_C_B_CL: image sample (c_b_cl)"
  (rdna-d (rdna-img-op :sample '(:c :b :cl))))
(defrdnasem-hand image_sample_c_b_cl_o 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_C_B_CL_O: image sample (c_b_cl_o)"
  (rdna-d (rdna-img-op :sample '(:c :b :cl :o))))
(defrdnasem-hand image_sample_c_b_o 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_C_B_O: image sample (c_b_o)"
  (rdna-d (rdna-img-op :sample '(:c :b :o))))
(defrdnasem-hand image_sample_c_cd 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_C_CD: image sample (c_cd)"
  (rdna-d (rdna-img-op :sample '(:c :cd))))
(defrdnasem-hand image_sample_c_cd_cl 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_C_CD_CL: image sample (c_cd_cl)"
  (rdna-d (rdna-img-op :sample '(:c :cd :cl))))
(defrdnasem-hand image_sample_c_cd_cl_g16 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_C_CD_CL_G16: image sample (c_cd_cl_g16)"
  (rdna-d (rdna-img-op :sample '(:c :cd :cl :g16))))
(defrdnasem-hand image_sample_c_cd_cl_o 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_C_CD_CL_O: image sample (c_cd_cl_o)"
  (rdna-d (rdna-img-op :sample '(:c :cd :cl :o))))
(defrdnasem-hand image_sample_c_cd_cl_o_g16 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_C_CD_CL_O_G16: image sample (c_cd_cl_o_g16)"
  (rdna-d (rdna-img-op :sample '(:c :cd :cl :o :g16))))
(defrdnasem-hand image_sample_c_cd_g16 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_C_CD_G16: image sample (c_cd_g16)"
  (rdna-d (rdna-img-op :sample '(:c :cd :g16))))
(defrdnasem-hand image_sample_c_cd_o 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_C_CD_O: image sample (c_cd_o)"
  (rdna-d (rdna-img-op :sample '(:c :cd :o))))
(defrdnasem-hand image_sample_c_cd_o_g16 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_C_CD_O_G16: image sample (c_cd_o_g16)"
  (rdna-d (rdna-img-op :sample '(:c :cd :o :g16))))
(defrdnasem-hand image_sample_c_cl 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_C_CL: image sample (c_cl)"
  (rdna-d (rdna-img-op :sample '(:c :cl))))
(defrdnasem-hand image_sample_c_cl_o 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_C_CL_O: image sample (c_cl_o)"
  (rdna-d (rdna-img-op :sample '(:c :cl :o))))
(defrdnasem-hand image_sample_c_d 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_C_D: image sample (c_d)"
  (rdna-d (rdna-img-op :sample '(:c :d))))
(defrdnasem-hand image_sample_c_d_cl 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_C_D_CL: image sample (c_d_cl)"
  (rdna-d (rdna-img-op :sample '(:c :d :cl))))
(defrdnasem-hand image_sample_c_d_cl_g16 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_C_D_CL_G16: image sample (c_d_cl_g16)"
  (rdna-d (rdna-img-op :sample '(:c :d :cl :g16))))
(defrdnasem-hand image_sample_c_d_cl_o 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_C_D_CL_O: image sample (c_d_cl_o)"
  (rdna-d (rdna-img-op :sample '(:c :d :cl :o))))
(defrdnasem-hand image_sample_c_d_cl_o_g16 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_C_D_CL_O_G16: image sample (c_d_cl_o_g16)"
  (rdna-d (rdna-img-op :sample '(:c :d :cl :o :g16))))
(defrdnasem-hand image_sample_c_d_g16 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_C_D_G16: image sample (c_d_g16)"
  (rdna-d (rdna-img-op :sample '(:c :d :g16))))
(defrdnasem-hand image_sample_c_d_o 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_C_D_O: image sample (c_d_o)"
  (rdna-d (rdna-img-op :sample '(:c :d :o))))
(defrdnasem-hand image_sample_c_d_o_g16 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_C_D_O_G16: image sample (c_d_o_g16)"
  (rdna-d (rdna-img-op :sample '(:c :d :o :g16))))
(defrdnasem-hand image_sample_c_l 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_C_L: image sample (c_l)"
  (rdna-d (rdna-img-op :sample '(:c :l))))
(defrdnasem-hand image_sample_c_l_o 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_C_L_O: image sample (c_l_o)"
  (rdna-d (rdna-img-op :sample '(:c :l :o))))
(defrdnasem-hand image_sample_c_lz 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_C_LZ: image sample (c_lz)"
  (rdna-d (rdna-img-op :sample '(:c :lz))))
(defrdnasem-hand image_sample_c_lz_o 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_C_LZ_O: image sample (c_lz_o)"
  (rdna-d (rdna-img-op :sample '(:c :lz :o))))
(defrdnasem-hand image_sample_c_o 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_C_O: image sample (c_o)"
  (rdna-d (rdna-img-op :sample '(:c :o))))
(defrdnasem-hand image_sample_cd 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_CD: image sample (cd)"
  (rdna-d (rdna-img-op :sample '(:cd))))
(defrdnasem-hand image_sample_cd_cl 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_CD_CL: image sample (cd_cl)"
  (rdna-d (rdna-img-op :sample '(:cd :cl))))
(defrdnasem-hand image_sample_cd_cl_g16 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_CD_CL_G16: image sample (cd_cl_g16)"
  (rdna-d (rdna-img-op :sample '(:cd :cl :g16))))
(defrdnasem-hand image_sample_cd_cl_o 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_CD_CL_O: image sample (cd_cl_o)"
  (rdna-d (rdna-img-op :sample '(:cd :cl :o))))
(defrdnasem-hand image_sample_cd_cl_o_g16 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_CD_CL_O_G16: image sample (cd_cl_o_g16)"
  (rdna-d (rdna-img-op :sample '(:cd :cl :o :g16))))
(defrdnasem-hand image_sample_cd_g16 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_CD_G16: image sample (cd_g16)"
  (rdna-d (rdna-img-op :sample '(:cd :g16))))
(defrdnasem-hand image_sample_cd_o 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_CD_O: image sample (cd_o)"
  (rdna-d (rdna-img-op :sample '(:cd :o))))
(defrdnasem-hand image_sample_cd_o_g16 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_CD_O_G16: image sample (cd_o_g16)"
  (rdna-d (rdna-img-op :sample '(:cd :o :g16))))
(defrdnasem-hand image_sample_cl 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_CL: image sample (cl)"
  (rdna-d (rdna-img-op :sample '(:cl))))
(defrdnasem-hand image_sample_cl_o 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_CL_O: image sample (cl_o)"
  (rdna-d (rdna-img-op :sample '(:cl :o))))
(defrdnasem-hand image_sample_d 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_D: image sample (d)"
  (rdna-d (rdna-img-op :sample '(:d))))
(defrdnasem-hand image_sample_d_cl 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_D_CL: image sample (d_cl)"
  (rdna-d (rdna-img-op :sample '(:d :cl))))
(defrdnasem-hand image_sample_d_cl_g16 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_D_CL_G16: image sample (d_cl_g16)"
  (rdna-d (rdna-img-op :sample '(:d :cl :g16))))
(defrdnasem-hand image_sample_d_cl_o 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_D_CL_O: image sample (d_cl_o)"
  (rdna-d (rdna-img-op :sample '(:d :cl :o))))
(defrdnasem-hand image_sample_d_cl_o_g16 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_D_CL_O_G16: image sample (d_cl_o_g16)"
  (rdna-d (rdna-img-op :sample '(:d :cl :o :g16))))
(defrdnasem-hand image_sample_d_g16 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_D_G16: image sample (d_g16)"
  (rdna-d (rdna-img-op :sample '(:d :g16))))
(defrdnasem-hand image_sample_d_o 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_D_O: image sample (d_o)"
  (rdna-d (rdna-img-op :sample '(:d :o))))
(defrdnasem-hand image_sample_d_o_g16 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_D_O_G16: image sample (d_o_g16)"
  (rdna-d (rdna-img-op :sample '(:d :o :g16))))
(defrdnasem-hand image_sample_l 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_L: image sample (l)"
  (rdna-d (rdna-img-op :sample '(:l))))
(defrdnasem-hand image_sample_l_o 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_L_O: image sample (l_o)"
  (rdna-d (rdna-img-op :sample '(:l :o))))
(defrdnasem-hand image_sample_lz 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_LZ: image sample (lz)"
  (rdna-d (rdna-img-op :sample '(:lz))))
(defrdnasem-hand image_sample_lz_o 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_LZ_O: image sample (lz_o)"
  (rdna-d (rdna-img-op :sample '(:lz :o))))
(defrdnasem-hand image_sample_o 128 "[RDNA2ISA] 12.16 IMAGE_SAMPLE_O: image sample (o)"
  (rdna-d (rdna-img-op :sample '(:o))))
(defrdnasem-hand image_store 128 "[RDNA2ISA] 12.16 IMAGE_STORE: image store (base)"
  (rdna-img-op :store '(:none)))
(defrdnasem-hand image_store_by2 128 "[RDNA2ISA] 12.16 IMAGE_STORE_BY2: image store (by2)"
  (rdna-img-op :store '(:by2)))
(defrdnasem-hand image_store_by4 128 "[RDNA2ISA] 12.16 IMAGE_STORE_BY4: image store (by4)"
  (rdna-img-op :store '(:by4)))
(defrdnasem-hand image_store_mip 128 "[RDNA2ISA] 12.16 IMAGE_STORE_MIP: image store (mip)"
  (rdna-img-op :store '(:mip)))
(defrdnasem-hand image_store_mip_by2 128 "[RDNA2ISA] 12.16 IMAGE_STORE_MIP_BY2: image store (mip_by2)"
  (rdna-img-op :store '(:mip :by2)))
(defrdnasem-hand image_store_mip_by4 128 "[RDNA2ISA] 12.16 IMAGE_STORE_MIP_BY4: image store (mip_by4)"
  (rdna-img-op :store '(:mip :by4)))
(defrdnasem-hand image_store_mip_pck 128 "[RDNA2ISA] 12.16 IMAGE_STORE_MIP_PCK: image store (mip_pck)"
  (rdna-img-op :store '(:mip :pck)))
(defrdnasem-hand image_store_mip_pck2 128 "[RDNA2ISA] 12.16 IMAGE_STORE_MIP_PCK2: image store (mip_pck2)"
  (rdna-img-op :store '(:mip :pck2)))
(defrdnasem-hand image_store_mip_pck4 128 "[RDNA2ISA] 12.16 IMAGE_STORE_MIP_PCK4: image store (mip_pck4)"
  (rdna-img-op :store '(:mip :pck4)))
(defrdnasem-hand image_store_pck 128 "[RDNA2ISA] 12.16 IMAGE_STORE_PCK: image store (pck)"
  (rdna-img-op :store '(:pck)))
(defrdnasem-hand image_store_pck2 128 "[RDNA2ISA] 12.16 IMAGE_STORE_PCK2: image store (pck2)"
  (rdna-img-op :store '(:pck2)))
(defrdnasem-hand image_store_pck4 128 "[RDNA2ISA] 12.16 IMAGE_STORE_PCK4: image store (pck4)"
  (rdna-img-op :store '(:pck4)))

;;; ---- the integer VALU view (the ROCm host's tiles, src/isel/rdna.lisp; rdna_sem_gpu) -------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *rdna-int-tile-ops*
    '("WRAP" "SEXT" "LDB" "BYTE" "ASH" "LOGAND" "LOGIOR" "LOGXOR" "LOGNOT" "+" "-" "*"
      "IF" "LET" "LET*" "B2I" "=" "/=" "<" ">" "<=" ">=" "RDNA-S" "RDNA-VCC")
    "the 32-bit integer VALU tile vocabulary (costgen.c's known[] + comparisons): opcodes whose D body uses
     only these operators enter RDNA-INT-VALU")

  (defun rdna-forms-named (form test)
    "the subforms of FORM whose car is a symbol whose name TEST accepts, each once (not looked into)"
    (let ((out nil))
      (labels ((walk (x)
                 (when (consp x)
                   (if (and (symbolp (car x)) (funcall test (symbol-name (car x))))
                       (pushnew x out :test #'equal)
                       (mapc #'walk x)))))
        (walk form))
      out))

  (defun rdna-int-tile-body-p (form)
    "t when every operator head in FORM is in *RDNA-INT-TILE-OPS* (skipping LET/LET* binding names)"
    (cond ((atom form) t)
          ((not (symbolp (car form))) nil)
          ((member (symbol-name (car form)) '("LET" "LET*") :test #'string=)
           (and (every (lambda (b) (and (consp b) (= (length b) 2) (rdna-int-tile-body-p (second b))))
                       (second form))
                (every #'rdna-int-tile-body-p (cddr form))))
          (t (and (member (symbol-name (car form)) *rdna-int-tile-ops* :test #'string=)
                  (every #'rdna-int-tile-body-p (cdr form))))))

  (defun rdna-int-valu (s)
    "S (an RDNA-SEM) as a 32-bit integer VALU operation of one lane -> its value form, the number of sources it
     reads (S0 ... S(n-1)), whether it is a compare (D: the lane's bit of a mask), whether it reads VCC; nil when
     S is not one: a scalar or non-32-bit opcode, an opcode absent from the model's VOP1/2/C/3A encodings, a body
     that writes more than D or reads D/SCC/immediate, or uses operators outside *RDNA-INT-TILE-OPS*"
    (let* ((name (string-downcase (string (rdnas-name s))))
           (body (rdnas-body s))
           (enc (assoc name (rdna-encodings) :test #'string-equal)))
      (when (and (= (rdnas-width s) 32) (eql (search "v_" name) 0)
                 enc (member (second enc) '(vop1 vop2 vopc vop3a) :test #'string-equal)
                 (= (length body) 1) (consp (first body)) (eq (car (first body)) 'rdna-d)
                 (= (length (first body)) 2)
                 (rdna-int-tile-body-p (second (first body))))
        (let* ((value (second (first body)))
               (reads (rdna-forms-named value (lambda (n) (eql (search "RDNA-" n) 0)))))
          (when (every (lambda (r) (or (and (eq (car r) 'rdna-s) (integerp (second r)) (<= 0 (second r) 2))
                                       (equal r '(rdna-vcc))))
                       reads)
            (values value
                    (1+ (reduce #'max (mapcar (lambda (r) (if (eq (car r) 'rdna-s) (second r) -1)) reads)
                                :initial-value -1))
                    (eql (search "v_cmp_" name) 0)
                    (and (member '(rdna-vcc) reads :test #'equal) t)))))))

  (defparameter *rdna-float-valu-names*
    '("v_add_f32" "v_sub_f32" "v_subrev_f32" "v_mul_f32" "v_fma_f32"
      "v_floor_f32" "v_trunc_f32" "v_rcp_f32" "v_rsq_f32" "v_sqrt_f32"
      "v_exp_f32" "v_log_f32" "v_sin_f32" "v_cos_f32"
      "v_cmp_lt_f32" "v_cmp_eq_f32" "v_cmp_le_f32" "v_cmp_gt_f32"
      "v_cmp_lg_f32" "v_cmp_ge_f32" "v_cmp_neq_f32" "v_cmp_nlt_f32"
      "v_cmp_nle_f32" "v_cmp_ngt_f32" "v_cmp_nge_f32" "v_cmp_nlg_f32"
      "v_cndmask_b32" "v_and_b32" "v_xor_b32")
    "32-bit RDNA 2 VALU opcodes exposed to the float lane view (src/isel/rdna.lisp :rdna-float)")

  (defun rdna-normalize-float (form)
    "map gcngen's RDNA-EXP2 / RDNA-LOG2 forms to core's FEXP2 / FLOG2"
    (cond ((atom form) form)
          ((eq (car form) 'rdna-exp2) `(fexp2 :f32 ,(rdna-normalize-float (second form))))
          ((eq (car form) 'rdna-log2) `(flog2 :f32 ,(rdna-normalize-float (second form))))
          (t (mapcar #'rdna-normalize-float form))))

  (defun rdna-float-valu (s)
    "S (an RDNA-SEM) as a 32-bit float VALU lane operation -> value, nargs, cmp-p, vcc-p; or nil"
    (let ((name (string-downcase (string (rdnas-name s)))) (body (rdnas-body s)))
      (when (and (= (rdnas-width s) 32)
                 (member name *rdna-float-valu-names* :test #'string=)
                 (= (length body) 1) (consp (first body)) (eq (car (first body)) 'rdna-d)
                 (= (length (first body)) 2))
        (let* ((value (rdna-normalize-float (second (first body))))
               (reads (rdna-forms-named value (lambda (n) (eql (search "RDNA-" n) 0)))))
          (when (every (lambda (r) (or (and (eq (car r) 'rdna-s) (integerp (second r)) (<= 0 (second r) 2))
                                       (equal r '(rdna-vcc))))
                       reads)
            (values value
                    (1+ (reduce #'max (mapcar (lambda (r) (if (eq (car r) 'rdna-s) (second r) -1)) reads)
                                :initial-value -1))
                    (eql (search "v_cmp_" name) 0)
                    (and (member '(rdna-vcc) reads :test #'equal) t))))))))
