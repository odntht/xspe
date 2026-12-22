;;;; sem.lisp - GCN semantics: the registry gen/sem.lisp fills, the lane forms, the hand-written remainder.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;;   (defgcnsem v_add_f32 32 (gcn-d (fadd :f32 :rne (gcn-s 0) (gcn-s 1))))
;;;;
;;;; One lane's semantics of an opcode (all its encodings: v_add_f32 is VOP2
;;;; and VOP3a), in the core vocabulary (docs/norm.md; the IEEE primitives of
;;;; docs/float.md on u32 bit patterns) and these forms of a lane's state:
;;;;
;;;;   (gcn-s i)       source i (S0 S1 S2), 32 bits; 64 for a 64-bit opcode (width 64)
;;;;   (gcn-d)         the destination as it was (v_mac_f32's D, s_cmov's)
;;;;   (gcn-scc)       SCC, 0 or 1
;;;;   (gcn-vcc)       this lane's bit of VCC
;;;;   (gcn-exec)      EXEC (64 bits: the saveexec opcodes)
;;;;   (gcn-lane x)    this lane's bit of the lane mask X (VOP3 v_cndmask's S2)
;;;;   (gcn-simm16)    SOPK's immediate; (gcn-k) the literal of v_madak/v_madmk
;;;;   (gcn-d x) (gcn-set-scc x) (gcn-set-vcc x) (gcn-set-exec x)   the writes
;;;;
;;;; Every read is of the values before the instruction (a body's forms are
;;;; its writes, in any order). For a compare (VOPC, VOP3's compares) D is
;;;; the lane's bit of the destination mask (VCC, or VOP3's SDST); EXEC's for
;;;; v_cmpx. Floats the core has no primitive for are named here: their
;;;; reference is the host's libm, their host the GPU's own instruction
;;;; (GLSL.std.450's Exp2, Log2, Sin, Cos, Ldexp in the translator):
;;;; GCN's are approximations themselves ([AMDCI] 12, "1 ULP").
;;;;
;;;; gen/sem.lisp is generated (tools/gcngen/sem.c, from the guide's
;;;; descriptions); what it could not read is in gen/unread.lisp as
;;;; (:sem name why). The hand-written remainder that the translator needs is
;;;; below, each with its source; the memory, export, interpolation, image,
;;;; branch and wave opcodes are the translator's (src/isel/amdspvt.lisp), by
;;;; what they do to the shader's interface, not lane maps.

(in-package :isa.gcn)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defstruct (gcn-sem (:conc-name gcns-)) name width body (hand nil))
  (defvar *gcn-sems* (make-hash-table :test 'equal))
  (defun find-gcn-sem (name)
    "the semantics of the opcode NAME (a symbol or string), or nil"
    (gethash (string-downcase (string name)) *gcn-sems*))
  (defun register-gcn-sem (name width body hand)
    "a hand-written semantics stands against the generated one, which is loaded after it"
    (let ((had (find-gcn-sem name)))
      (unless (and had (gcns-hand had) (not hand))
        (setf (gethash (string-downcase (string name)) *gcn-sems*)
              (make-gcn-sem :name name :width width :body body :hand hand))))
    name)
  (defun gcn-sem-list ()
    (let ((l nil)) (maphash (lambda (k v) (declare (ignore k)) (push v l)) *gcn-sems*)
      (sort l #'string< :key (lambda (s) (string (gcns-name s)))))))

(defmacro defgcnsem (name width &body body)
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (register-gcn-sem ',name ,width ',body nil)))

(defmacro defgcnsem-hand (name width source &body body)
  "a hand-written semantics, SOURCE saying why and from where. A first form (:where (NAME FORM) ...) names forms
   that the writes repeat (a result and SCC's test of it): the body registered has them written out"
  (declare (ignore source))
  (when (and (consp (first body)) (eq (first (first body)) :where))
    (let ((names (mapcar (lambda (w) (cons (first w) (second w))) (rest (pop body)))))
      (setq body (sublis names body))))
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (register-gcn-sem ',name ,width ',body t)))

;;; ---- the hand-written remainder ----------------------------------------------------------------

;; G-14: chapter 13's formula for the signed bit field extracts does not sign-extend the field; chapter 12 does,
;; in three cases ([AMDCI] 12.10 V_BFE_I32, 12.1 S_BFE_I32): no width gives 0; a field that ends below bit 31 is
;; moved to the top and shifted back; one that reaches it is the source shifted down, its sign above. Each shift
;; amount is in 0..31 in the arm that uses it, so that a host's 32-bit shift can be it.
(defgcnsem-hand v_bfe_i32 32 "G-14"
  (gcn-d (let ((w (ldb (byte 5 0) (gcn-s 2))) (o (ldb (byte 5 0) (gcn-s 1))))
           (if (= w 0) 0
               (if (< (+ w o) 32)
                   (wrap 32 (ash (sext 32 (wrap 32 (ash (gcn-s 0) (logand 31 (- 32 (+ w o)))))) (- (logand 31 (- 32 w)))))
                   (wrap 32 (ash (sext 32 (gcn-s 0)) (- o))))))))
(defgcnsem-hand s_bfe_i32 32 "G-14: S1[4:0] offset, S1[22:16] width"
  (:where (field (let ((w (ldb (byte 7 16) (gcn-s 1))) (o (ldb (byte 5 0) (gcn-s 1))))
                   (if (= w 0) 0
                       (if (< (+ w o) 32)
                           (wrap 32 (ash (sext 32 (wrap 32 (ash (gcn-s 0) (logand 31 (- 32 (+ w o))))))
                                         (- (logand 31 (- 32 w)))))
                           (wrap 32 (ash (sext 32 (gcn-s 0)) (- o))))))))
  (gcn-d field) (gcn-set-scc (b2i (/= field 0))))
;; The results the guide clamps in a sentence after the formula ([AMDCI] 12.8): "result clamped to +-max_float"
;; (an infinity less one unit is the largest number of its sign), "clamp -infinity to -max_float", and the legacy
;; pair, whose 1/+-0 is +0 (chapter 12's code) and whose infinities, of a subnormal, are zeros of their sign.
(defgcnsem-hand v_rcp_clamp_f32 32 "[AMDCI] 12.8 V_RCP_CLAMP_F32"
  (gcn-d (let ((r (fdiv :f32 :rne (fconst :f32 1.0) (gcn-s 0))))
           (if (= (logand r #x7FFFFFFF) #x7F800000) (wrap 32 (- r 1)) r))))
(defgcnsem-hand v_rsq_clamp_f32 32 "[AMDCI] 12.8 V_RSQ_CLAMP_F32"
  (gcn-d (let ((r (fdiv :f32 :rne (fconst :f32 1.0) (fsqrt :f32 :rne (gcn-s 0)))))
           (if (= (logand r #x7FFFFFFF) #x7F800000) (wrap 32 (- r 1)) r))))
(defgcnsem-hand v_log_clamp_f32 32 "[AMDCI] 12.8 V_LOG_CLAMP_F32"
  (gcn-d (let ((r (gcn-log2 (gcn-s 0)))) (if (= r #xFF800000) #xFF7FFFFF r))))
(defgcnsem-hand v_rcp_legacy_f32 32 "[AMDCI] 12.8 V_RCP_LEGACY_F32"
  (gcn-d (if (= (logand (gcn-s 0) #x7FFFFFFF) 0) 0
             (let ((r (fdiv :f32 :rne (fconst :f32 1.0) (gcn-s 0))))
               (if (= (logand r #x7FFFFFFF) #x7F800000) (logand r #x80000000) r)))))
(defgcnsem-hand v_rsq_legacy_f32 32 "G-23: [AMDCI] 12.8 V_RSQ_LEGACY_F32: rsq_legacy(+/-0)=+0; no other input gives an infinity"
  (gcn-d (if (= (logand (gcn-s 0) #x7FFFFFFF) 0) 0
             (fdiv :f32 :rne (fconst :f32 1.0) (fsqrt :f32 :rne (gcn-s 0))))))
;; "0.0 * x = 0.0; special INF, NaN, overflow rules" ([AMDCI] 12.10): the zero rule; the special ones are named
;; and not given, there or in [RDNA1ISA].
;; The guides say "alternate rules" and that it reads three inputs. The rules are the LIT instruction's: no light, the
;; least number, for a power that is no number or -infinity and for a term that is not above 0. A card gave them.
(defgcnsem-hand v_mullit_f32 32 "[AMDCI] 12.10 V_MULLIT_F32"
  (gcn-d (let ((b (gcn-s 1)) (c (gcn-s 2)))
            (cond ((/= (logior (funord :f32 b c) (fle :f32 b #xFF7FFFFF) (fle :f32 c 0)) 0) #xFF7FFFFF)
                  ((/= (logior (feq :f32 (gcn-s 0) 0) (feq :f32 b 0)) 0) 0)
                  (t (fmul :f32 :rne (gcn-s 0) b))))))
;; The low dword of {S0,S1} shifted down by N = 0..31 ([AMDCI] 12.10 V_ALIGNBIT_B32; V_ALIGNBYTE_B32's N is
;; 8 * S2[1:0], its first formula there). In 32 bits: S0 goes up by 32 - N in two steps, so that N = 0 leaves none.
(defgcnsem-hand v_alignbit_b32 32 "a pair {S0,S1} of whole operands: 64 bits"
  (gcn-d (let ((n (ldb (byte 5 0) (gcn-s 2))))
           (logior (ash (gcn-s 1) (- n)) (wrap 32 (ash (wrap 32 (ash (gcn-s 0) 1)) (logxor n 31)))))))
(defgcnsem-hand v_alignbyte_b32 32 "a pair {S0,S1} of whole operands: 64 bits"
  (gcn-d (let ((n (wrap 32 (ash (ldb (byte 2 0) (gcn-s 2)) 3))))
           (logior (ash (gcn-s 1) (- n)) (wrap 32 (ash (wrap 32 (ash (gcn-s 0) 1)) (logxor n 31)))))))
;; "Dword SAD with accum": |S0 - S1| + S2, unsigned, modulo 2^32 ([AMDCI] 6.4 VOP3 opcode 349; shadPS4's
;; V_SAD_U32 as max - min + S2 [SHADPS4] src/shader_recompiler/frontend/translate/vector_alu.cpp).
(defgcnsem-hand v_sad_u32 32 "the name Dword (unread.lisp)"
  (gcn-d (wrap 32 (+ (if (>= (gcn-s 0) (gcn-s 1)) (- (gcn-s 0) (gcn-s 1)) (- (gcn-s 1) (gcn-s 0))) (gcn-s 2)))))
;; S_WQM_B64 "D = wholequadmode(S0); SCC = (D != 0)": each 4-lane group (a pixel quad) all set when any
;; lane of it is ([AMDCI] 5.2 SOP1 opcode 10; shadPS4 ignores it, S_WQM_B64 in
;; scalar_alu.cpp [SHADPS4]). A quad never straddles a dword, so it reads dword by dword; on the
;; translator's one-lane masks it keeps the lane's own bit.
(defgcnsem-hand s_wqm_b64 64 "prose, no 'D = ' form"
  (gcn-d (let ((q (logand (logior (gcn-s 0) (ash (gcn-s 0) (- 1)) (ash (gcn-s 0) (- 2)) (ash (gcn-s 0) (- 3)))
                          #x1111111111111111)))
           (logior q (ash q 1) (ash q 2) (ash q 3))))
  (gcn-set-scc (b2i (/= (logand (logior (gcn-s 0) (ash (gcn-s 0) (- 1)) (ash (gcn-s 0) (- 2)) (ash (gcn-s 0) (- 3)))
                                #x1111111111111111)
                        0))))
;; s_mov_b64 (and the 64-bit bitwise opcodes) are read with width 64; the lane masks the translator keeps
;; per lane (one bit) are their low bit's view.

;;; ---- complete GCN (gfx7) semantics (completing 879/879) ----------------------------------------
;;;
;;; Beyond the single-lane 32-bit ALU vocabulary above, wave-level, 64-bit, memory, LDS/GDS,
;;; image, and interpolation opcodes use these declarative primitives (excluded from gcnspv's
;;; static SALU walker by GCN-ALU-SEM-P):
;;;   (gcn-pc) / (gcn-set-pc addr)           program counter read/write (next PC on read)
;;;   (gcn-endpgm kind)                      terminate wavefront
;;;   (gcn-wait kind imm)                    waitcnt/barrier/sleep/nop schedule control
;;;   (gcn-sys kind imm)                     mode/trap/sendmsg/cache/vskip system control
;;;   (gcn-fork kind mask target)            branch-stack fork/join (g/i/join)
;;;   (gcn-hwreg-get imm) / (gcn-hwreg-set)  hardware register bitfield access
;;;   (gcn-mem-time kind)                    64-bit shader timestamp counter
;;;   (gcn-sgpr-rel / gcn-vgpr-rel ...)      M0-relative SGPR/VGPR moves
;;;   (gcn-lane-id) / (gcn-wave-lane ...)    lane index (0..63) and cross-lane shuffles
;;;   (gcn-interp op ...)                    LDS parameter interpolation
;;;   (gcn-trig-preop x seg)                 f64 2/pi range-reduction segment lookup
;;;   (gcn-mem-load / -store / -atomic ...)  SMRD/FLAT/MUBUF/MTBUF memory operations
;;;   (gcn-ds-load / -store / -atomic / -lane / -gws ...)  LDS/GDS operations
;;;   (gcn-img-op op mods ...)               MIMG load/store/atomic/sample/gather operations

(defmacro gcn-ieee-class (fmt x mask)
  "IEEE 754 float classification bitmask ([AMDCI] V_CMP_CLASS_F*):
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

(defmacro gcn-frexp-exp (fmt x bias w)
  "exponent e of frexp(x) = m * 2^e with m in [0.5, 1) ([AMDCI] V_FREXP_EXP_*): 0 for 0/Inf/NaN"
  (let ((vx (gensym "X")) (sig (gensym "S")))
    `(let ((,vx ,x))
       (if (or (fzero-p ,fmt ,vx) (finf-p ,fmt ,vx) (fnan-p ,fmt ,vx))
           0
           (let ((,sig (fsig ,fmt ,vx)))
             (wrap ,w (+ (funit-exp ,fmt ,vx) (integer-length ,sig) ,(- bias))))))))

(defmacro gcn-frexp-mant (fmt x sigbits bias)
  "mantissa m of frexp(x) in (-1,-0.5] U [0.5,1) ([AMDCI] V_FREXP_MANT_*): x itself for 0/Inf/NaN"
  (let ((vx (gensym "X")) (sig (gensym "S")))
    `(let ((,vx ,x))
       (if (or (fzero-p ,fmt ,vx) (finf-p ,fmt ,vx) (fnan-p ,fmt ,vx))
           ,vx
           (let ((,sig (fsig ,fmt ,vx)))
             (fround-parts ,fmt :rne (fsign ,fmt ,vx) (- ,(- bias) (integer-length ,sig)) ,sig))))))

(defmacro gcn-div-fixup (fmt q d n)
  "the quotient Q of N by D with the cases the division's steps get wrong put right ([RDNA1ISA] 12.12
   V_DIV_FIXUP_F32, _F64; [AMDCI] 12.10 has the same code with the sign of S0, the quotient, for the
   numerator's, which 1 / -0 shows to be a slip): S0 the quotient, S1 the denominator, S2 the numerator"
  (let ((vq (gensym "Q")) (vd (gensym "D")) (vn (gensym "N")) (sgn (gensym "S")))
    (multiple-value-bind (ew ep low) (ecase fmt (:f32 (values 8 23 -150)) (:f64 (values 11 52 -1075)))
      `(let* ((,vq ,q) (,vd ,d) (,vn ,n)
              (,sgn (logxor (fsign ,fmt ,vn) (fsign ,fmt ,vd))))
         (cond ((or (fnan-p ,fmt ,vn) (fnan-p ,fmt ,vd)
                    (and (fzero-p ,fmt ,vn) (fzero-p ,fmt ,vd)) (and (finf-p ,fmt ,vn) (finf-p ,fmt ,vd)))
                (fdefault-nan ,fmt))
               ((or (finf-p ,fmt ,vn) (fzero-p ,fmt ,vd)) (finfinity ,fmt ,sgn))
               ((or (fzero-p ,fmt ,vn) (finf-p ,fmt ,vd)) (ash ,sgn ,(+ ew ep)))
               ;; below half the least subnormal: what the rounding makes of a tiny value of the sign
               ((< (- (ldb (byte ,ew ,ep) ,vn) (ldb (byte ,ew ,ep) ,vd)) ,low) (fround-parts ,fmt :rne ,sgn -1200 1))
               (t (logior (fabs ,fmt ,vq) (ash ,sgn ,(+ ew ep)))))))))

(defmacro gcn-div-scale (fmt what)
  "V_DIV_SCALE_F32, _F64 ([RDNA1ISA] 12.12; [AMDCI] names it 'divide preop and flags'): S0, which is S1 (the
   denominator) or S2 (the numerator), scaled so that no step of the division meets a subnormal. WHAT is :d,
   the scaled value, or :vcc, 1 when V_DIV_FMAS has to scale the quotient back"
  (multiple-value-bind (ew ep near tiny up down)
      (ecase fmt (:f32 (values 8 23 96 23 #x5F800000 #x1F800000))                      ; 2^64, 2^-64
                 (:f64 (values 11 52 768 53 #x47F0000000000000 #x37F0000000000000)))   ; 2^128, 2^-128
    `(let* ((d (gcn-s 1)) (n (gcn-s 2)) (ed (ldb (byte ,ew ,ep) d)) (en (ldb (byte ,ew ,ep) n))
            (rd (fsubnormal-p ,fmt (fdiv ,fmt :rne (fconst ,fmt 1.0) d)))              ; 1 / S1 is subnormal
            (qd (fsubnormal-p ,fmt (fdiv ,fmt :rne n d)))                              ; S2 / S1 is
            (k (cond ((or (fzero-p ,fmt n) (fzero-p ,fmt d)) 0)
                     ((>= (- en ed) ,near) 1)
                     ((fsubnormal-p ,fmt d) 2)
                     ((and rd qd) 1)
                     (rd 3)
                     (qd 4)
                     ((<= en ,tiny) 2)
                     (t 5))))
       ,(ecase what
          (:vcc '(b2i (or (= k 1) (= k 4))))
          (:d `(case k
                 (0 (fdefault-nan ,fmt))
                 (1 (if (= (feq ,fmt (gcn-s 0) d) 1) (fmul ,fmt :rne (gcn-s 0) ,up) (gcn-s 0)))
                 (2 (fmul ,fmt :rne (gcn-s 0) ,up))
                 (3 (fmul ,fmt :rne (gcn-s 0) ,down))
                 (4 (if (= (feq ,fmt (gcn-s 0) n) 1) (fmul ,fmt :rne (gcn-s 0) ,up) (gcn-s 0)))
                 (t (gcn-s 0))))))))

(defmacro gcn-qsad-u8 (s0 s1 s2)
  "V_QSAD_PK_U16_U8: 4 packed u16 lanes of sum_{j=0..3} |s0_byte[i+j] - s1_byte[j]| + s2_u16[i]"
  (let ((a (gensym "A")) (b (gensym "B")) (c (gensym "C")))
    `(let ((,a ,s0) (,b ,s1) (,c ,s2))
       (logior ,@(loop for i below 4
                       collect `(ash (wrap 16 (+ (ldb (byte 16 ,(* i 16)) ,c)
                                                 ,@(loop for j below 4
                                                         collect `(absdiff 8 (ldb (byte 8 ,(* (+ i j) 8)) ,a)
                                                                           (ldb (byte 8 ,(* j 8)) ,b) :unsigned))))
                                     ,(* i 16)))))))

(defmacro gcn-mqsad-u8 (lane-bits s0 s1 s2)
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
  (defparameter *gcn-non-alu-heads*
    '("GCN-PC" "GCN-SET-PC" "GCN-ENDPGM" "GCN-WAIT" "GCN-SYS" "GCN-FORK"
      "GCN-HWREG-GET" "GCN-HWREG-SET" "GCN-MEM-TIME"
      "GCN-SGPR-REL" "GCN-VGPR-REL" "GCN-LANE-ID" "GCN-WAVE-LANE"
      "GCN-INTERP" "GCN-TRIG-PREOP"
      "GCN-MEM-LOAD" "GCN-MEM-STORE" "GCN-MEM-ATOMIC"
      "GCN-DS-LOAD" "GCN-DS-STORE" "GCN-DS-ATOMIC" "GCN-DS-LANE" "GCN-DS-GWS"
      "GCN-IMG-OP" "GCN-QSAD-U8" "GCN-MQSAD-U8")
    "semantic form heads outside the single-lane static ALU evaluator")

  (defun gcn-alu-sem-p (body)
    "t when BODY uses only single-lane ALU forms supported by gcnspv's static walker"
    (labels ((walk (x)
               (cond ((atom x) t)
                     ((and (symbolp (car x))
                           (member (symbol-name (car x)) *gcn-non-alu-heads* :test #'string=))
                      nil)
                     (t (and (walk (car x)) (walk (cdr x)))))))
      (walk body))))


;; ---- SOP2 64-bit ALU and fork (4 opcodes) ----
(defgcnsem-hand s_ashr_i64 64 "[AMDCI] S_ASHR_I64"
  (gcn-d (wrap 64 (ash (sext 64 (gcn-s 0)) (- (ldb (byte 6 0) (gcn-s 1)))))) (gcn-set-scc (b2i (/= (wrap 64 (ash (sext 64 (gcn-s 0)) (- (ldb (byte 6 0) (gcn-s 1))))) 0))))
(defgcnsem-hand s_bfe_u64 64 "[AMDCI] S_BFE_U64"
  (gcn-d (logand (ash (gcn-s 0) (- (ldb (byte 6 0) (gcn-s 1)))) (wrap 64 (- (wrap 64 (ash 1 (ldb (byte 7 16) (gcn-s 1)))) 1)))) (gcn-set-scc (b2i (/= (logand (ash (gcn-s 0) (- (ldb (byte 6 0) (gcn-s 1)))) (wrap 64 (- (wrap 64 (ash 1 (ldb (byte 7 16) (gcn-s 1)))) 1))) 0))))
(defgcnsem-hand s_bfe_i64 64 "[AMDCI] S_BFE_I64 + G-14: 64-bit signed bitfield extract, SCC = (D != 0)"
  (gcn-d (let ((o (ldb (byte 6 0) (gcn-s 1))) (w (ldb (byte 7 16) (gcn-s 1))))
            (cond ((= w 0) 0)
                  ((>= (+ o w) 64) (wrap 64 (ash (sext 64 (gcn-s 0)) (- o))))
                  (t (wrap 64 (ash (sext 64 (wrap 64 (ash (gcn-s 0) (- 64 (+ o w))))) (- w 64)))))))
  (gcn-set-scc (b2i (/= (let ((o (ldb (byte 6 0) (gcn-s 1))) (w (ldb (byte 7 16) (gcn-s 1))))
                           (cond ((= w 0) 0)
                                 ((>= (+ o w) 64) (wrap 64 (ash (sext 64 (gcn-s 0)) (- o))))
                                 (t (wrap 64 (ash (sext 64 (wrap 64 (ash (gcn-s 0) (- 64 (+ o w))))) (- w 64))))))
                         0))))
(defgcnsem-hand s_cbranch_g_fork 64 "[AMDCI] S_CBRANCH_G_FORK: branch-stack conditional fork to S1"
  (gcn-fork :g (gcn-s 0) (gcn-s 1)))

;; ---- SOPK multiply, fork and hardware registers (5 opcodes) ----
(defgcnsem-hand s_mulk_i32 32 "[AMDCI] S_MULK_I32"
  (gcn-d (wrap 32 (* (sext 32 (gcn-d)) (sext 32 (wrap 32 (sext 16 (gcn-simm16))))))))
(defgcnsem-hand s_cbranch_i_fork 64 "[AMDCI] S_CBRANCH_I_FORK: branch-stack conditional fork to PC + sext16(SIMM16)*4"
  (gcn-fork :i (gcn-d) (wrap 64 (+ (gcn-pc) (ash (sext 16 (gcn-simm16)) 2)))))
(defgcnsem-hand s_getreg_b32 32 "[AMDCI] S_GETREG_B32: D = hwreg[SIMM16]"
  (gcn-d (gcn-hwreg-get (gcn-simm16))))
(defgcnsem-hand s_setreg_b32 32 "[AMDCI] S_SETREG_B32: hwreg[SIMM16] = D"
  (gcn-hwreg-set (gcn-simm16) (gcn-d)))
(defgcnsem-hand s_setreg_imm32_b32 32 "[AMDCI] S_SETREG_IMM32_B32: hwreg[SIMM16] = K"
  (gcn-hwreg-set (gcn-simm16) (gcn-k)))

;; ---- SOP1 bit manipulation, PC, relative SGPR and join (28 opcodes) ----
(defgcnsem-hand s_wqm_b32 32 "[AMDCI] S_WQM_B32: whole quad mode on 32-bit mask"
  (gcn-d (let ((q (logand (logior (gcn-s 0) (ash (gcn-s 0) -1) (ash (gcn-s 0) -2) (ash (gcn-s 0) -3))
                           #x11111111)))
            (logior q (ash q 1) (ash q 2) (ash q 3))))
  (gcn-set-scc (b2i (/= (gcn-s 0) 0))))
(defgcnsem-hand s_brev_b32 32 "[AMDCI] S_BREV_B32: reverse 32 bits"
  (gcn-d (bitrev 32 (gcn-s 0))))
(defgcnsem-hand s_brev_b64 64 "[AMDCI] S_BREV_B64: reverse 64 bits"
  (gcn-d (bitrev 64 (gcn-s 0))))
(defgcnsem-hand s_bcnt0_i32_b32 32 "[AMDCI] S_BCNT0_I32_B32: count 0 bits in u32"
  (gcn-d (- 32 (popcnt 32 (gcn-s 0))))
  (gcn-set-scc (b2i (/= (- 32 (popcnt 32 (gcn-s 0))) 0))))
(defgcnsem-hand s_bcnt0_i32_b64 64 "[AMDCI] S_BCNT0_I32_B64: count 0 bits in u64"
  (gcn-d (- 64 (popcnt 64 (gcn-s 0))))
  (gcn-set-scc (b2i (/= (- 64 (popcnt 64 (gcn-s 0))) 0))))
(defgcnsem-hand s_ff0_i32_b32 32 "[AMDCI] S_FF0_I32_B32: find first 0 bit from LSB, -1 if none"
  (gcn-d (if (= (gcn-s 0) #xFFFFFFFF) #xFFFFFFFF (ctz 32 (wrap 32 (lognot (gcn-s 0)))))))
(defgcnsem-hand s_ff0_i32_b64 64 "[AMDCI] S_FF0_I32_B64: find first 0 bit from LSB, -1 if none"
  (gcn-d (if (= (gcn-s 0) #xFFFFFFFFFFFFFFFF) #xFFFFFFFF (ctz 64 (wrap 64 (lognot (gcn-s 0)))))))
(defgcnsem-hand s_ff1_i32_b32 32 "[AMDCI] S_FF1_I32_B32: find first 1 bit from LSB, -1 if 0"
  (gcn-d (if (= (gcn-s 0) 0) #xFFFFFFFF (ctz 32 (gcn-s 0)))))
(defgcnsem-hand s_ff1_i32_b64 64 "[AMDCI] S_FF1_I32_B64: find first 1 bit from LSB, -1 if 0"
  (gcn-d (if (= (gcn-s 0) 0) #xFFFFFFFF (ctz 64 (gcn-s 0)))))
(defgcnsem-hand s_flbit_i32_b32 32 "[AMDCI] S_FLBIT_I32_B32: count leading 0 bits, -1 if 0"
  (gcn-d (if (= (gcn-s 0) 0) #xFFFFFFFF (clz 32 (gcn-s 0)))))
(defgcnsem-hand s_flbit_i32_b64 64 "[AMDCI] S_FLBIT_I32_B64: count leading 0 bits, -1 if 0"
  (gcn-d (if (= (gcn-s 0) 0) #xFFFFFFFF (clz 64 (gcn-s 0)))))
(defgcnsem-hand s_flbit_i32 32 "[AMDCI] table 5.5's loop: the bits from the MSB equal to the sign bit, itself counted; -1 for 0 and -1"
  (gcn-d (if (or (= (gcn-s 0) 0) (= (gcn-s 0) #xFFFFFFFF)) #xFFFFFFFF (+ 1 (cls 32 (gcn-s 0))))))
(defgcnsem-hand s_flbit_i32_i64 64 "[AMDCI] table 5.5: as S_FLBIT_I32 on 64 bits"
  (gcn-d (if (or (= (gcn-s 0) 0) (= (gcn-s 0) #xFFFFFFFFFFFFFFFF)) #xFFFFFFFF (+ 1 (cls 64 (gcn-s 0))))))
(defgcnsem-hand s_bitset0_b32 32 "[AMDCI] S_BITSET0_B32: clear bit S0[4:0] of D"
  (gcn-d (logand (gcn-d) (wrap 32 (lognot (ash 1 (ldb (byte 5 0) (gcn-s 0))))))))
(defgcnsem-hand s_bitset0_b64 64 "[AMDCI] S_BITSET0_B64: clear bit S0[5:0] of D"
  (gcn-d (logand (gcn-d) (wrap 64 (lognot (ash 1 (ldb (byte 6 0) (gcn-s 0))))))))
(defgcnsem-hand s_bitset1_b32 32 "[AMDCI] S_BITSET1_B32: set bit S0[4:0] of D"
  (gcn-d (logior (gcn-d) (ash 1 (ldb (byte 5 0) (gcn-s 0))))))
(defgcnsem-hand s_bitset1_b64 64 "[AMDCI] S_BITSET1_B64: set bit S0[5:0] of D"
  (gcn-d (logior (gcn-d) (ash 1 (ldb (byte 6 0) (gcn-s 0))))))
(defgcnsem-hand s_getpc_b64 64 "[AMDCI] S_GETPC_B64: D = PC + 4"
  (gcn-d (gcn-pc)))
(defgcnsem-hand s_setpc_b64 64 "[AMDCI] S_SETPC_B64: PC = S0"
  (gcn-set-pc (gcn-s 0)))
(defgcnsem-hand s_swappc_b64 64 "[AMDCI] S_SWAPPC_B64: D = PC + 4; PC = S0"
  (gcn-d (gcn-pc)) (gcn-set-pc (gcn-s 0)))
(defgcnsem-hand s_rfe_b64 64 "[AMDCI] S_RFE_B64: return from exception; PC = TTMP1,0"
  (gcn-sys :rfe 0) (gcn-set-pc (gcn-hwreg-get :ttmp01)))
(defgcnsem-hand s_quadmask_b32 32 "[AMDCI] S_QUADMASK_B32: bit i = (S0[4i+3:4i] != 0)"
  (gcn-d (let ((s (gcn-s 0)))
            (logior (b2i (/= (ldb (byte 4 0) s) 0))
                    (ash (b2i (/= (ldb (byte 4 4) s) 0)) 1)
                    (ash (b2i (/= (ldb (byte 4 8) s) 0)) 2)
                    (ash (b2i (/= (ldb (byte 4 12) s) 0)) 3)
                    (ash (b2i (/= (ldb (byte 4 16) s) 0)) 4)
                    (ash (b2i (/= (ldb (byte 4 20) s) 0)) 5)
                    (ash (b2i (/= (ldb (byte 4 24) s) 0)) 6)
                    (ash (b2i (/= (ldb (byte 4 28) s) 0)) 7))))
  (gcn-set-scc (b2i (/= (gcn-s 0) 0))))
(defgcnsem-hand s_quadmask_b64 64 "[AMDCI] S_QUADMASK_B64: bit i = (S0[4i+3:4i] != 0)"
  (gcn-d (let ((s (gcn-s 0)))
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
  (gcn-set-scc (b2i (/= (gcn-s 0) 0))))
(defgcnsem-hand s_movrels_b32 32 "[AMDCI] S_MOVRELS_B32: D = SGPR[src0 + M0]"
  (gcn-d (gcn-sgpr-rel :src 32 (gcn-s 0))))
(defgcnsem-hand s_movrels_b64 64 "[AMDCI] S_MOVRELS_B64: D = SGPR64[src0 + M0]"
  (gcn-d (gcn-sgpr-rel :src 64 (gcn-s 0))))
(defgcnsem-hand s_movreld_b32 32 "[AMDCI] S_MOVRELD_B32: SGPR[dst + M0] = S0"
  (gcn-sgpr-rel :dst 32 (gcn-s 0)))
(defgcnsem-hand s_movreld_b64 64 "[AMDCI] S_MOVRELD_B64: SGPR64[dst + M0] = S0"
  (gcn-sgpr-rel :dst 64 (gcn-s 0)))
(defgcnsem-hand s_cbranch_join 32 "[AMDCI] S_CBRANCH_JOIN: branch-stack join point with saved CSP S0"
  (gcn-fork :join (gcn-s 0) 0))

;; ---- SOPC bit compare and VSKIP (5 opcodes) ----
(defgcnsem-hand s_bitcmp0_b32 32 "[AMDCI] S_BITCMP0_B32"
  (gcn-set-scc (b2i (= (logand 1 (ash (gcn-s 0) (- (ldb (byte 5 0) (gcn-s 1))))) 0))))
(defgcnsem-hand s_bitcmp1_b32 32 "[AMDCI] S_BITCMP1_B32"
  (gcn-set-scc (b2i (= (logand 1 (ash (gcn-s 0) (- (ldb (byte 5 0) (gcn-s 1))))) 1))))
(defgcnsem-hand s_bitcmp0_b64 64 "[AMDCI] S_BITCMP0_B64"
  (gcn-set-scc (b2i (= (logand 1 (ash (gcn-s 0) (- (ldb (byte 6 0) (gcn-s 1))))) 0))))
(defgcnsem-hand s_bitcmp1_b64 64 "[AMDCI] S_BITCMP1_B64"
  (gcn-set-scc (b2i (= (logand 1 (ash (gcn-s 0) (- (ldb (byte 6 0) (gcn-s 1))))) 1))))
(defgcnsem-hand s_setvskip 32 "[AMDCI] S_SETVSKIP: VSKIP = S0[S1[4:0]]"
  (gcn-sys :setvskip (logand 1 (ash (gcn-s 0) (- (ldb (byte 5 0) (gcn-s 1)))))))

;; ---- SOPP control flow, synchronisation and wave control (26 opcodes) ----
(defgcnsem-hand s_nop 32 "[AMDCI] S_NOP: synchronisation/schedule control"
  (gcn-wait :nop (gcn-simm16)))
(defgcnsem-hand s_endpgm 32 "[AMDCI] S_ENDPGM: terminate wavefront"
  (gcn-endpgm :normal))
(defgcnsem-hand s_branch 32 "[AMDCI] S_BRANCH: PC += sext16(SIMM16) * 4"
  (gcn-set-pc (wrap 64 (+ (gcn-pc) (ash (sext 16 (gcn-simm16)) 2)))))
(defgcnsem-hand s_cbranch_scc0 32 "[AMDCI] S_CBRANCH_SCC0: branch if SCC == 0"
  (when (= (gcn-scc) 0) (gcn-set-pc (wrap 64 (+ (gcn-pc) (ash (sext 16 (gcn-simm16)) 2))))))
(defgcnsem-hand s_cbranch_scc1 32 "[AMDCI] S_CBRANCH_SCC1: branch if SCC != 0"
  (when (/= (gcn-scc) 0) (gcn-set-pc (wrap 64 (+ (gcn-pc) (ash (sext 16 (gcn-simm16)) 2))))))
(defgcnsem-hand s_cbranch_vccz 32 "[AMDCI] S_CBRANCH_VCCZ: branch if VCC == 0"
  (when (= (gcn-vcc) 0) (gcn-set-pc (wrap 64 (+ (gcn-pc) (ash (sext 16 (gcn-simm16)) 2))))))
(defgcnsem-hand s_cbranch_vccnz 32 "[AMDCI] S_CBRANCH_VCCNZ: branch if VCC != 0"
  (when (/= (gcn-vcc) 0) (gcn-set-pc (wrap 64 (+ (gcn-pc) (ash (sext 16 (gcn-simm16)) 2))))))
(defgcnsem-hand s_cbranch_execz 32 "[AMDCI] S_CBRANCH_EXECZ: branch if EXEC == 0"
  (when (= (gcn-exec) 0) (gcn-set-pc (wrap 64 (+ (gcn-pc) (ash (sext 16 (gcn-simm16)) 2))))))
(defgcnsem-hand s_cbranch_execnz 32 "[AMDCI] S_CBRANCH_EXECNZ: branch if EXEC != 0"
  (when (/= (gcn-exec) 0) (gcn-set-pc (wrap 64 (+ (gcn-pc) (ash (sext 16 (gcn-simm16)) 2))))))
(defgcnsem-hand s_barrier 32 "[AMDCI] S_BARRIER: synchronisation/schedule control"
  (gcn-wait :barrier (gcn-simm16)))
(defgcnsem-hand s_setkill 32 "[AMDCI] S_SETKILL: wave system/mode control"
  (gcn-sys :setkill (gcn-simm16)))
(defgcnsem-hand s_waitcnt 32 "[AMDCI] S_WAITCNT: synchronisation/schedule control"
  (gcn-wait :waitcnt (gcn-simm16)))
(defgcnsem-hand s_sethalt 32 "[AMDCI] S_SETHALT: wave system/mode control"
  (gcn-sys :sethalt (gcn-simm16)))
(defgcnsem-hand s_sleep 32 "[AMDCI] S_SLEEP: synchronisation/schedule control"
  (gcn-wait :sleep (gcn-simm16)))
(defgcnsem-hand s_setprio 32 "[AMDCI] S_SETPRIO: wave system/mode control"
  (gcn-sys :setprio (gcn-simm16)))
(defgcnsem-hand s_sendmsg 32 "[AMDCI] S_SENDMSG: wave system/mode control"
  (gcn-sys :sendmsg (gcn-simm16)))
(defgcnsem-hand s_sendmsghalt 32 "[AMDCI] S_SENDMSGHALT: wave system/mode control"
  (gcn-sys :sendmsghalt (gcn-simm16)))
(defgcnsem-hand s_trap 32 "[AMDCI] S_TRAP: wave system/mode control"
  (gcn-sys :trap (gcn-simm16)))
(defgcnsem-hand s_icache_inv 32 "[AMDCI] S_ICACHE_INV: wave system/mode control"
  (gcn-sys :icache-inv (gcn-simm16)))
(defgcnsem-hand s_incperflevel 32 "[AMDCI] S_INCPERFLEVEL: wave system/mode control"
  (gcn-sys :incperflevel (gcn-simm16)))
(defgcnsem-hand s_decperflevel 32 "[AMDCI] S_DECPERFLEVEL: wave system/mode control"
  (gcn-sys :decperflevel (gcn-simm16)))
(defgcnsem-hand s_ttracedata 32 "[AMDCI] S_TTRACEDATA: wave system/mode control"
  (gcn-sys :ttracedata (gcn-simm16)))
(defgcnsem-hand s_cbranch_cdbgsys 32 "[AMDCI] S_CBRANCH_CDBGSYS: branch if CDBG_SYS"
  (when (/= (ldb (byte 1 20) (gcn-hwreg-get :status)) 0) (gcn-set-pc (wrap 64 (+ (gcn-pc) (ash (sext 16 (gcn-simm16)) 2))))))
(defgcnsem-hand s_cbranch_cdbguser 32 "[AMDCI] S_CBRANCH_CDBGUSER: branch if CDBG_USER"
  (when (/= (ldb (byte 1 21) (gcn-hwreg-get :status)) 0) (gcn-set-pc (wrap 64 (+ (gcn-pc) (ash (sext 16 (gcn-simm16)) 2))))))
(defgcnsem-hand s_cbranch_cdbgsys_or_user 32 "[AMDCI] S_CBRANCH_CDBGSYS_OR_USER: branch if CDBG_SYS | CDBG_USER"
  (when (/= (ldb (byte 2 20) (gcn-hwreg-get :status)) 0) (gcn-set-pc (wrap 64 (+ (gcn-pc) (ash (sext 16 (gcn-simm16)) 2))))))
(defgcnsem-hand s_cbranch_cdbgsys_and_user 32 "[AMDCI] S_CBRANCH_CDBGSYS_AND_USER: branch if CDBG_SYS & CDBG_USER"
  (when (= (ldb (byte 2 20) (gcn-hwreg-get :status)) 3) (gcn-set-pc (wrap 64 (+ (gcn-pc) (ash (sext 16 (gcn-simm16)) 2))))))

;; ---- SMRD scalar memory, timestamp and cache control (13 opcodes) ----
(defgcnsem-hand s_load_dword 32 "[AMDCI] S_LOAD_DWORD: scalar load 32-bit (1 dwords)"
  (gcn-d (gcn-mem-load :smem :raw 32 1 :none nil)))
(defgcnsem-hand s_load_dwordx2 64 "[AMDCI] S_LOAD_DWORDX2: scalar load 64-bit (2 dwords)"
  (gcn-d (gcn-mem-load :smem :raw 64 2 :none nil)))
(defgcnsem-hand s_load_dwordx4 128 "[AMDCI] S_LOAD_DWORDX4: scalar load 128-bit (4 dwords)"
  (gcn-d (gcn-mem-load :smem :raw 128 4 :none nil)))
(defgcnsem-hand s_load_dwordx8 256 "[AMDCI] S_LOAD_DWORDX8: scalar load 256-bit (8 dwords)"
  (gcn-d (gcn-mem-load :smem :raw 256 8 :none nil)))
(defgcnsem-hand s_load_dwordx16 512 "[AMDCI] S_LOAD_DWORDX16: scalar load 512-bit (16 dwords)"
  (gcn-d (gcn-mem-load :smem :raw 512 16 :none nil)))
(defgcnsem-hand s_buffer_load_dword 32 "[AMDCI] S_BUFFER_LOAD_DWORD: scalar load 32-bit (1 dwords)"
  (gcn-d (gcn-mem-load :smem-buf :raw 32 1 :none nil)))
(defgcnsem-hand s_buffer_load_dwordx2 64 "[AMDCI] S_BUFFER_LOAD_DWORDX2: scalar load 64-bit (2 dwords)"
  (gcn-d (gcn-mem-load :smem-buf :raw 64 2 :none nil)))
(defgcnsem-hand s_buffer_load_dwordx4 128 "[AMDCI] S_BUFFER_LOAD_DWORDX4: scalar load 128-bit (4 dwords)"
  (gcn-d (gcn-mem-load :smem-buf :raw 128 4 :none nil)))
(defgcnsem-hand s_buffer_load_dwordx8 256 "[AMDCI] S_BUFFER_LOAD_DWORDX8: scalar load 256-bit (8 dwords)"
  (gcn-d (gcn-mem-load :smem-buf :raw 256 8 :none nil)))
(defgcnsem-hand s_buffer_load_dwordx16 512 "[AMDCI] S_BUFFER_LOAD_DWORDX16: scalar load 512-bit (16 dwords)"
  (gcn-d (gcn-mem-load :smem-buf :raw 512 16 :none nil)))
(defgcnsem-hand s_dcache_inv_vol 32 "[AMDCI] S_DCACHE_INV_VOL: invalidate volatile lines in L1 constant cache"
  (gcn-sys :dcache-inv-vol 0))
(defgcnsem-hand s_memtime 64 "[AMDCI] S_MEMTIME: D = 64-bit shader clock counter"
  (gcn-d (gcn-mem-time :memtime)))
(defgcnsem-hand s_dcache_inv 32 "[AMDCI] S_DCACHE_INV: invalidate scalar data cache"
  (gcn-sys :dcache-inv 0))

;; ---- VOP2 lane shuffles, mbcnt and packed conversions (9 opcodes) ----
(defgcnsem-hand v_readlane_b32 32 "[AMDCI] V_READLANE_B32: SGPR[D] = S0 of lane S1[5:0]"
  (gcn-d (gcn-wave-lane :readlane (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand v_writelane_b32 32 "[AMDCI] V_WRITELANE_B32: VGPR[D][lane S1[5:0]] = S0"
  (gcn-d (gcn-wave-lane :writelane (gcn-s 0) (gcn-s 1) (gcn-d))))
(defgcnsem-hand v_mbcnt_lo_u32_b32 32 "[AMDCI] V_MBCNT_LO_U32_B32: popcnt(S0 & ((1 << min(lane,32)) - 1)) + S1"
  (gcn-d (wrap 32 (+ (popcnt 32 (logand (gcn-s 0) (- (ash 1 (min 32 (gcn-lane-id))) 1))) (gcn-s 1)))))
(defgcnsem-hand v_mbcnt_hi_u32_b32 32 "[AMDCI] V_MBCNT_HI_U32_B32: popcnt(S0 & ((1 << max(lane-32,0)) - 1)) + S1"
  (gcn-d (wrap 32 (+ (popcnt 32 (if (< (gcn-lane-id) 32) 0 (logand (gcn-s 0) (- (ash 1 (- (gcn-lane-id) 32)) 1)))) (gcn-s 1)))))
(defgcnsem-hand v_cvt_pkaccum_u8_f32 32 "[AMDCI] V_CVT_PKACCUM_U8_F32: insert f32->u8 into byte S1[1:0] of D"
  (gcn-d (let ((sh (* 8 (ldb (byte 2 0) (gcn-s 1))))
               (b (fcvt-to-int :f32 :rtz (gcn-s 0) 0 255)))
           (logior (logand (gcn-d) (wrap 32 (lognot (ash #xFF sh)))) (ash b sh)))))
(defgcnsem-hand v_cvt_pknorm_i16_f32 32 "[AMDCI] V_CVT_PKNORM_I16_F32: pack two f32->snorm16, each rounded once"
  (gcn-d (logior (ash (wrap 16 (fcvt-to-int :f32 :rne (fsub :f32 :rne (ffma :f32 :rne (gcn-s 1) (fconst :f32 32767.0) (fconst :f32 12582912.0)) (fconst :f32 12582912.0)) -32767 32767)) 16)
                  (wrap 16 (fcvt-to-int :f32 :rne (fsub :f32 :rne (ffma :f32 :rne (gcn-s 0) (fconst :f32 32767.0) (fconst :f32 12582912.0)) (fconst :f32 12582912.0)) -32767 32767)))))
(defgcnsem-hand v_cvt_pknorm_u16_f32 32 "[AMDCI] V_CVT_PKNORM_U16_F32: pack two f32->unorm16, each rounded once"
  (gcn-d (logior (ash (fcvt-to-int :f32 :rne (fsub :f32 :rne (ffma :f32 :rne (gcn-s 1) (fconst :f32 65535.0) (fconst :f32 12582912.0)) (fconst :f32 12582912.0)) 0 65535) 16)
                  (fcvt-to-int :f32 :rne (fsub :f32 :rne (ffma :f32 :rne (gcn-s 0) (fconst :f32 65535.0) (fconst :f32 12582912.0)) (fconst :f32 12582912.0)) 0 65535))))
(defgcnsem-hand v_cvt_pk_u16_u32 32 "[AMDCI] V_CVT_PK_U16_U32: pack two clamped u16s from u32"
  (gcn-d (logior (ash (satu 16 (gcn-s 1)) 16) (satu 16 (gcn-s 0)))))
(defgcnsem-hand v_cvt_pk_i16_i32 32 "[AMDCI] V_CVT_PK_I16_I32: pack two clamped i16s from i32"
  (gcn-d (logior (ash (wrap 16 (sats 16 (sext 32 (gcn-s 1)))) 16)
                  (wrap 16 (sats 16 (sext 32 (gcn-s 0)))))))

;; ---- VOP1 f64 math, bit ops, frexp and relative VGPR (31 opcodes) ----
(defgcnsem-hand v_nop 32 "[AMDCI] V_NOP: no operation"
  (gcn-wait :nop 0))
(defgcnsem-hand v_readfirstlane_b32 32 "[AMDCI] V_READFIRSTLANE_B32: SGPR[D] = S0 of lowest active lane"
  (gcn-d (gcn-wave-lane :readfirstlane (gcn-s 0))))
(defgcnsem-hand v_cvt_i32_f64 64 "[AMDCI] V_CVT_I32_F64"
  (gcn-d (wrap 32 (fcvt-to-int :f64 :rtz (gcn-s 0) -2147483648 2147483647))))
(defgcnsem-hand v_cvt_f64_i32 64 "[AMDCI] V_CVT_F64_I32"
  (gcn-d (int-to-f :f64 :rne (sext 32 (gcn-s 0)))))
(defgcnsem-hand v_cvt_off_f32_i4 32 "[AMDCI] V_CVT_OFF_F32_I4: 4-bit signed offset / 16.0"
  (gcn-d (fmul :f32 :rne (int-to-f :f32 :rne (sext 4 (ldb (byte 4 0) (gcn-s 0)))) (fconst :f32 0.0625))))
(defgcnsem-hand v_cvt_f32_f64 64 "[AMDCI] V_CVT_F32_F64"
  (gcn-d (fcvt :f32 :f64 :rne (gcn-s 0))))
(defgcnsem-hand v_cvt_f64_f32 64 "[AMDCI] V_CVT_F64_F32"
  (gcn-d (fcvt :f64 :f32 :rne (gcn-s 0))))
(defgcnsem-hand v_cvt_u32_f64 64 "[AMDCI] V_CVT_U32_F64"
  (gcn-d (fcvt-to-int :f64 :rtz (gcn-s 0) 0 4294967295)))
(defgcnsem-hand v_cvt_f64_u32 64 "[AMDCI] V_CVT_F64_U32"
  (gcn-d (int-to-f :f64 :rne (gcn-s 0))))
(defgcnsem-hand v_trunc_f64 64 "[AMDCI] V_TRUNC_F64"
  (gcn-d (fround-int :f64 :rtz (gcn-s 0))))
(defgcnsem-hand v_ceil_f64 64 "[AMDCI] V_CEIL_F64: binary64 round toward +infinity"
  (gcn-d (fround-int :f64 :rup (gcn-s 0))))
(defgcnsem-hand v_rndne_f64 64 "[AMDCI] V_RNDNE_F64: binary64 round to nearest even"
  (gcn-d (fround-int :f64 :rne (gcn-s 0))))
(defgcnsem-hand v_floor_f64 64 "[AMDCI] V_FLOOR_F64: binary64 round toward -infinity"
  (gcn-d (fround-int :f64 :rdn (gcn-s 0))))
(defgcnsem-hand v_rcp_f64 64 "[AMDCI] V_RCP_F64"
  (gcn-d (fdiv :f64 :rne (fconst :f64 1.0) (gcn-s 0))))
(defgcnsem-hand v_rcp_clamp_f64 64 "[AMDCI] V_RCP_CLAMP_F64: 1.0 / S0.d clamped to [-DBL_MAX, +DBL_MAX]"
  (gcn-d (let ((r (fdiv :f64 :rne (fconst :f64 1.0) (gcn-s 0))))
           (if (finf-p :f64 r)
               (if (= (fsign :f64 r) 0) #x7FEFFFFFFFFFFFFF #xFFEFFFFFFFFFFFFF)
               r))))
(defgcnsem-hand v_rsq_f64 64 "[AMDCI] V_RSQ_F64"
  (gcn-d (fdiv :f64 :rne (fconst :f64 1.0) (fsqrt :f64 :rne (gcn-s 0)))))
(defgcnsem-hand v_rsq_clamp_f64 64 "[AMDCI] V_RSQ_CLAMP_F64: 1.0 / sqrt(S0.d) clamped to [-DBL_MAX, +DBL_MAX]"
  (gcn-d (let ((r (fdiv :f64 :rne (fconst :f64 1.0) (fsqrt :f64 :rne (gcn-s 0)))))
           (if (finf-p :f64 r)
               (if (= (fsign :f64 r) 0) #x7FEFFFFFFFFFFFFF #xFFEFFFFFFFFFFFFF)
               r))))
(defgcnsem-hand v_sqrt_f64 64 "[AMDCI] V_SQRT_F64"
  (gcn-d (fsqrt :f64 :rne (gcn-s 0))))
(defgcnsem-hand v_bfrev_b32 32 "[AMDCI] V_BFREV_B32: reverse 32 bits"
  (gcn-d (bitrev 32 (gcn-s 0))))
(defgcnsem-hand v_ffbh_u32 32 "[AMDCI] V_FFBH_U32: count leading 0 bits, -1 if 0"
  (gcn-d (if (= (gcn-s 0) 0) #xFFFFFFFF (clz 32 (gcn-s 0)))))
(defgcnsem-hand v_ffbl_b32 32 "[AMDCI] V_FFBL_B32: find first 1 bit from LSB, -1 if 0"
  (gcn-d (if (= (gcn-s 0) 0) #xFFFFFFFF (ctz 32 (gcn-s 0)))))
(defgcnsem-hand v_ffbh_i32 32 "[AMDCI] 12.8 V_FFBH_I32, as S_FLBIT_I32 (table 5.5): 1 of #x80000000"
  (gcn-d (if (or (= (gcn-s 0) 0) (= (gcn-s 0) #xFFFFFFFF)) #xFFFFFFFF (+ 1 (cls 32 (gcn-s 0))))))
(defgcnsem-hand v_frexp_exp_i32_f64 64 "[AMDCI] V_FREXP_EXP_I32_F64: binary64 frexp exponent"
  (gcn-d (gcn-frexp-exp :f64 (gcn-s 0) 0 32)))
(defgcnsem-hand v_frexp_mant_f64 64 "[AMDCI] V_FREXP_MANT_F64: binary64 frexp mantissa"
  (gcn-d (gcn-frexp-mant :f64 (gcn-s 0) 53 0)))
(defgcnsem-hand v_fract_f64 64 "[AMDCI] V_FRACT_F64"
  (gcn-d (fadd :f64 :rne (gcn-s 0) (fneg :f64 (fround-int :f64 :rdn (gcn-s 0))))))
(defgcnsem-hand v_frexp_exp_i32_f32 32 "[AMDCI] V_FREXP_EXP_I32_F32: binary32 frexp exponent"
  (gcn-d (gcn-frexp-exp :f32 (gcn-s 0) 0 32)))
(defgcnsem-hand v_frexp_mant_f32 32 "[AMDCI] V_FREXP_MANT_F32: binary32 frexp mantissa"
  (gcn-d (gcn-frexp-mant :f32 (gcn-s 0) 24 0)))
(defgcnsem-hand v_clrexcp 32 "[AMDCI] V_CLREXCP: clear vector exception status"
  (gcn-sys :clrexcp 0))
(defgcnsem-hand v_movreld_b32 32 "[AMDCI] V_MOVRELD_B32: VGPR[dst + M0] = S0"
  (gcn-vgpr-rel :dst 32 (gcn-s 0)))
(defgcnsem-hand v_movrels_b32 32 "[AMDCI] V_MOVRELS_B32: D = VGPR[src0 + M0]"
  (gcn-d (gcn-vgpr-rel :src 32 (gcn-s 0))))
(defgcnsem-hand v_movrelsd_b32 32 "[AMDCI] V_MOVRELSD_B32: VGPR[dst + M0] = VGPR[src0 + M0]"
  (gcn-vgpr-rel :src-dst 32 (gcn-s 0)))

;; ---- VOPC f64/i64/u64 comparisons and IEEE classification (100 opcodes) ----
(defgcnsem-hand v_cmp_f_f64 64 "[AMDCI] V_CMP_F_F64: binary64 quiet compare"
  (gcn-d 0))
(defgcnsem-hand v_cmp_lt_f64 64 "[AMDCI] V_CMP_LT_F64: binary64 quiet compare"
  (gcn-d (flt :f64 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand v_cmp_eq_f64 64 "[AMDCI] V_CMP_EQ_F64: binary64 quiet compare"
  (gcn-d (feq :f64 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand v_cmp_le_f64 64 "[AMDCI] V_CMP_LE_F64: binary64 quiet compare"
  (gcn-d (fle :f64 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand v_cmp_gt_f64 64 "[AMDCI] V_CMP_GT_F64: binary64 quiet compare"
  (gcn-d (flt :f64 (gcn-s 1) (gcn-s 0))))
(defgcnsem-hand v_cmp_lg_f64 64 "[AMDCI] V_CMP_LG_F64: binary64 quiet compare"
  (gcn-d (logior (flt :f64 (gcn-s 0) (gcn-s 1)) (flt :f64 (gcn-s 1) (gcn-s 0)))))
(defgcnsem-hand v_cmp_ge_f64 64 "[AMDCI] V_CMP_GE_F64: binary64 quiet compare"
  (gcn-d (fle :f64 (gcn-s 1) (gcn-s 0))))
(defgcnsem-hand v_cmp_o_f64 64 "[AMDCI] V_CMP_O_F64: binary64 quiet compare"
  (gcn-d (b2i (= (funord :f64 (gcn-s 0) (gcn-s 1)) 0))))
(defgcnsem-hand v_cmp_u_f64 64 "[AMDCI] V_CMP_U_F64: binary64 quiet compare"
  (gcn-d (funord :f64 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand v_cmp_nge_f64 64 "[AMDCI] V_CMP_NGE_F64: binary64 quiet compare"
  (gcn-d (b2i (= (fle :f64 (gcn-s 1) (gcn-s 0)) 0))))
(defgcnsem-hand v_cmp_nlg_f64 64 "[AMDCI] V_CMP_NLG_F64: binary64 quiet compare"
  (gcn-d (b2i (= (logior (flt :f64 (gcn-s 0) (gcn-s 1)) (flt :f64 (gcn-s 1) (gcn-s 0))) 0))))
(defgcnsem-hand v_cmp_ngt_f64 64 "[AMDCI] V_CMP_NGT_F64: binary64 quiet compare"
  (gcn-d (b2i (= (flt :f64 (gcn-s 1) (gcn-s 0)) 0))))
(defgcnsem-hand v_cmp_nle_f64 64 "[AMDCI] V_CMP_NLE_F64: binary64 quiet compare"
  (gcn-d (b2i (= (fle :f64 (gcn-s 0) (gcn-s 1)) 0))))
(defgcnsem-hand v_cmp_neq_f64 64 "[AMDCI] V_CMP_NEQ_F64: binary64 quiet compare"
  (gcn-d (b2i (= (feq :f64 (gcn-s 0) (gcn-s 1)) 0))))
(defgcnsem-hand v_cmp_nlt_f64 64 "[AMDCI] V_CMP_NLT_F64: binary64 quiet compare"
  (gcn-d (b2i (= (flt :f64 (gcn-s 0) (gcn-s 1)) 0))))
(defgcnsem-hand v_cmp_tru_f64 64 "[AMDCI] V_CMP_TRU_F64: binary64 quiet compare"
  (gcn-d 1))
(defgcnsem-hand v_cmpx_f_f64 64 "[AMDCI] V_CMPX_F_F64: binary64 quiet+exec compare"
  (gcn-d 0) (gcn-set-exec 0))
(defgcnsem-hand v_cmpx_lt_f64 64 "[AMDCI] V_CMPX_LT_F64: binary64 quiet+exec compare"
  (gcn-d (flt :f64 (gcn-s 0) (gcn-s 1))) (gcn-set-exec (flt :f64 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand v_cmpx_eq_f64 64 "[AMDCI] V_CMPX_EQ_F64: binary64 quiet+exec compare"
  (gcn-d (feq :f64 (gcn-s 0) (gcn-s 1))) (gcn-set-exec (feq :f64 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand v_cmpx_le_f64 64 "[AMDCI] V_CMPX_LE_F64: binary64 quiet+exec compare"
  (gcn-d (fle :f64 (gcn-s 0) (gcn-s 1))) (gcn-set-exec (fle :f64 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand v_cmpx_gt_f64 64 "[AMDCI] V_CMPX_GT_F64: binary64 quiet+exec compare"
  (gcn-d (flt :f64 (gcn-s 1) (gcn-s 0))) (gcn-set-exec (flt :f64 (gcn-s 1) (gcn-s 0))))
(defgcnsem-hand v_cmpx_lg_f64 64 "[AMDCI] V_CMPX_LG_F64: binary64 quiet+exec compare"
  (gcn-d (logior (flt :f64 (gcn-s 0) (gcn-s 1)) (flt :f64 (gcn-s 1) (gcn-s 0)))) (gcn-set-exec (logior (flt :f64 (gcn-s 0) (gcn-s 1)) (flt :f64 (gcn-s 1) (gcn-s 0)))))
(defgcnsem-hand v_cmpx_ge_f64 64 "[AMDCI] V_CMPX_GE_F64: binary64 quiet+exec compare"
  (gcn-d (fle :f64 (gcn-s 1) (gcn-s 0))) (gcn-set-exec (fle :f64 (gcn-s 1) (gcn-s 0))))
(defgcnsem-hand v_cmpx_o_f64 64 "[AMDCI] V_CMPX_O_F64: binary64 quiet+exec compare"
  (gcn-d (b2i (= (funord :f64 (gcn-s 0) (gcn-s 1)) 0))) (gcn-set-exec (b2i (= (funord :f64 (gcn-s 0) (gcn-s 1)) 0))))
(defgcnsem-hand v_cmpx_u_f64 64 "[AMDCI] V_CMPX_U_F64: binary64 quiet+exec compare"
  (gcn-d (funord :f64 (gcn-s 0) (gcn-s 1))) (gcn-set-exec (funord :f64 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand v_cmpx_nge_f64 64 "[AMDCI] V_CMPX_NGE_F64: binary64 quiet+exec compare"
  (gcn-d (b2i (= (fle :f64 (gcn-s 1) (gcn-s 0)) 0))) (gcn-set-exec (b2i (= (fle :f64 (gcn-s 1) (gcn-s 0)) 0))))
(defgcnsem-hand v_cmpx_nlg_f64 64 "[AMDCI] V_CMPX_NLG_F64: binary64 quiet+exec compare"
  (gcn-d (b2i (= (logior (flt :f64 (gcn-s 0) (gcn-s 1)) (flt :f64 (gcn-s 1) (gcn-s 0))) 0))) (gcn-set-exec (b2i (= (logior (flt :f64 (gcn-s 0) (gcn-s 1)) (flt :f64 (gcn-s 1) (gcn-s 0))) 0))))
(defgcnsem-hand v_cmpx_ngt_f64 64 "[AMDCI] V_CMPX_NGT_F64: binary64 quiet+exec compare"
  (gcn-d (b2i (= (flt :f64 (gcn-s 1) (gcn-s 0)) 0))) (gcn-set-exec (b2i (= (flt :f64 (gcn-s 1) (gcn-s 0)) 0))))
(defgcnsem-hand v_cmpx_nle_f64 64 "[AMDCI] V_CMPX_NLE_F64: binary64 quiet+exec compare"
  (gcn-d (b2i (= (fle :f64 (gcn-s 0) (gcn-s 1)) 0))) (gcn-set-exec (b2i (= (fle :f64 (gcn-s 0) (gcn-s 1)) 0))))
(defgcnsem-hand v_cmpx_neq_f64 64 "[AMDCI] V_CMPX_NEQ_F64: binary64 quiet+exec compare"
  (gcn-d (b2i (= (feq :f64 (gcn-s 0) (gcn-s 1)) 0))) (gcn-set-exec (b2i (= (feq :f64 (gcn-s 0) (gcn-s 1)) 0))))
(defgcnsem-hand v_cmpx_nlt_f64 64 "[AMDCI] V_CMPX_NLT_F64: binary64 quiet+exec compare"
  (gcn-d (b2i (= (flt :f64 (gcn-s 0) (gcn-s 1)) 0))) (gcn-set-exec (b2i (= (flt :f64 (gcn-s 0) (gcn-s 1)) 0))))
(defgcnsem-hand v_cmpx_tru_f64 64 "[AMDCI] V_CMPX_TRU_F64: binary64 quiet+exec compare"
  (gcn-d 1) (gcn-set-exec 1))
(defgcnsem-hand v_cmps_f_f64 64 "[AMDCI] V_CMPS_F_F64: binary64 signalling compare"
  (gcn-d 0))
(defgcnsem-hand v_cmps_lt_f64 64 "[AMDCI] V_CMPS_LT_F64: binary64 signalling compare"
  (gcn-d (flt :f64 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand v_cmps_eq_f64 64 "[AMDCI] V_CMPS_EQ_F64: binary64 signalling compare"
  (gcn-d (feq :f64 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand v_cmps_le_f64 64 "[AMDCI] V_CMPS_LE_F64: binary64 signalling compare"
  (gcn-d (fle :f64 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand v_cmps_gt_f64 64 "[AMDCI] V_CMPS_GT_F64: binary64 signalling compare"
  (gcn-d (flt :f64 (gcn-s 1) (gcn-s 0))))
(defgcnsem-hand v_cmps_lg_f64 64 "[AMDCI] V_CMPS_LG_F64: binary64 signalling compare"
  (gcn-d (logior (flt :f64 (gcn-s 0) (gcn-s 1)) (flt :f64 (gcn-s 1) (gcn-s 0)))))
(defgcnsem-hand v_cmps_ge_f64 64 "[AMDCI] V_CMPS_GE_F64: binary64 signalling compare"
  (gcn-d (fle :f64 (gcn-s 1) (gcn-s 0))))
(defgcnsem-hand v_cmps_o_f64 64 "[AMDCI] V_CMPS_O_F64: binary64 signalling compare"
  (gcn-d (b2i (= (funord :f64 (gcn-s 0) (gcn-s 1)) 0))))
(defgcnsem-hand v_cmps_u_f64 64 "[AMDCI] V_CMPS_U_F64: binary64 signalling compare"
  (gcn-d (funord :f64 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand v_cmps_nge_f64 64 "[AMDCI] V_CMPS_NGE_F64: binary64 signalling compare"
  (gcn-d (b2i (= (fle :f64 (gcn-s 1) (gcn-s 0)) 0))))
(defgcnsem-hand v_cmps_nlg_f64 64 "[AMDCI] V_CMPS_NLG_F64: binary64 signalling compare"
  (gcn-d (b2i (= (logior (flt :f64 (gcn-s 0) (gcn-s 1)) (flt :f64 (gcn-s 1) (gcn-s 0))) 0))))
(defgcnsem-hand v_cmps_ngt_f64 64 "[AMDCI] V_CMPS_NGT_F64: binary64 signalling compare"
  (gcn-d (b2i (= (flt :f64 (gcn-s 1) (gcn-s 0)) 0))))
(defgcnsem-hand v_cmps_nle_f64 64 "[AMDCI] V_CMPS_NLE_F64: binary64 signalling compare"
  (gcn-d (b2i (= (fle :f64 (gcn-s 0) (gcn-s 1)) 0))))
(defgcnsem-hand v_cmps_neq_f64 64 "[AMDCI] V_CMPS_NEQ_F64: binary64 signalling compare"
  (gcn-d (b2i (= (feq :f64 (gcn-s 0) (gcn-s 1)) 0))))
(defgcnsem-hand v_cmps_nlt_f64 64 "[AMDCI] V_CMPS_NLT_F64: binary64 signalling compare"
  (gcn-d (b2i (= (flt :f64 (gcn-s 0) (gcn-s 1)) 0))))
(defgcnsem-hand v_cmps_tru_f64 64 "[AMDCI] V_CMPS_TRU_F64: binary64 signalling compare"
  (gcn-d 1))
(defgcnsem-hand v_cmpsx_f_f64 64 "[AMDCI] V_CMPSX_F_F64: binary64 signalling+exec compare"
  (gcn-d 0) (gcn-set-exec 0))
(defgcnsem-hand v_cmpsx_lt_f64 64 "[AMDCI] V_CMPSX_LT_F64: binary64 signalling+exec compare"
  (gcn-d (flt :f64 (gcn-s 0) (gcn-s 1))) (gcn-set-exec (flt :f64 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand v_cmpsx_eq_f64 64 "[AMDCI] V_CMPSX_EQ_F64: binary64 signalling+exec compare"
  (gcn-d (feq :f64 (gcn-s 0) (gcn-s 1))) (gcn-set-exec (feq :f64 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand v_cmpsx_le_f64 64 "[AMDCI] V_CMPSX_LE_F64: binary64 signalling+exec compare"
  (gcn-d (fle :f64 (gcn-s 0) (gcn-s 1))) (gcn-set-exec (fle :f64 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand v_cmpsx_gt_f64 64 "[AMDCI] V_CMPSX_GT_F64: binary64 signalling+exec compare"
  (gcn-d (flt :f64 (gcn-s 1) (gcn-s 0))) (gcn-set-exec (flt :f64 (gcn-s 1) (gcn-s 0))))
(defgcnsem-hand v_cmpsx_lg_f64 64 "[AMDCI] V_CMPSX_LG_F64: binary64 signalling+exec compare"
  (gcn-d (logior (flt :f64 (gcn-s 0) (gcn-s 1)) (flt :f64 (gcn-s 1) (gcn-s 0)))) (gcn-set-exec (logior (flt :f64 (gcn-s 0) (gcn-s 1)) (flt :f64 (gcn-s 1) (gcn-s 0)))))
(defgcnsem-hand v_cmpsx_ge_f64 64 "[AMDCI] V_CMPSX_GE_F64: binary64 signalling+exec compare"
  (gcn-d (fle :f64 (gcn-s 1) (gcn-s 0))) (gcn-set-exec (fle :f64 (gcn-s 1) (gcn-s 0))))
(defgcnsem-hand v_cmpsx_o_f64 64 "[AMDCI] V_CMPSX_O_F64: binary64 signalling+exec compare"
  (gcn-d (b2i (= (funord :f64 (gcn-s 0) (gcn-s 1)) 0))) (gcn-set-exec (b2i (= (funord :f64 (gcn-s 0) (gcn-s 1)) 0))))
(defgcnsem-hand v_cmpsx_u_f64 64 "[AMDCI] V_CMPSX_U_F64: binary64 signalling+exec compare"
  (gcn-d (funord :f64 (gcn-s 0) (gcn-s 1))) (gcn-set-exec (funord :f64 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand v_cmpsx_nge_f64 64 "[AMDCI] V_CMPSX_NGE_F64: binary64 signalling+exec compare"
  (gcn-d (b2i (= (fle :f64 (gcn-s 1) (gcn-s 0)) 0))) (gcn-set-exec (b2i (= (fle :f64 (gcn-s 1) (gcn-s 0)) 0))))
(defgcnsem-hand v_cmpsx_nlg_f64 64 "[AMDCI] V_CMPSX_NLG_F64: binary64 signalling+exec compare"
  (gcn-d (b2i (= (logior (flt :f64 (gcn-s 0) (gcn-s 1)) (flt :f64 (gcn-s 1) (gcn-s 0))) 0))) (gcn-set-exec (b2i (= (logior (flt :f64 (gcn-s 0) (gcn-s 1)) (flt :f64 (gcn-s 1) (gcn-s 0))) 0))))
(defgcnsem-hand v_cmpsx_ngt_f64 64 "[AMDCI] V_CMPSX_NGT_F64: binary64 signalling+exec compare"
  (gcn-d (b2i (= (flt :f64 (gcn-s 1) (gcn-s 0)) 0))) (gcn-set-exec (b2i (= (flt :f64 (gcn-s 1) (gcn-s 0)) 0))))
(defgcnsem-hand v_cmpsx_nle_f64 64 "[AMDCI] V_CMPSX_NLE_F64: binary64 signalling+exec compare"
  (gcn-d (b2i (= (fle :f64 (gcn-s 0) (gcn-s 1)) 0))) (gcn-set-exec (b2i (= (fle :f64 (gcn-s 0) (gcn-s 1)) 0))))
(defgcnsem-hand v_cmpsx_neq_f64 64 "[AMDCI] V_CMPSX_NEQ_F64: binary64 signalling+exec compare"
  (gcn-d (b2i (= (feq :f64 (gcn-s 0) (gcn-s 1)) 0))) (gcn-set-exec (b2i (= (feq :f64 (gcn-s 0) (gcn-s 1)) 0))))
(defgcnsem-hand v_cmpsx_nlt_f64 64 "[AMDCI] V_CMPSX_NLT_F64: binary64 signalling+exec compare"
  (gcn-d (b2i (= (flt :f64 (gcn-s 0) (gcn-s 1)) 0))) (gcn-set-exec (b2i (= (flt :f64 (gcn-s 0) (gcn-s 1)) 0))))
(defgcnsem-hand v_cmpsx_tru_f64 64 "[AMDCI] V_CMPSX_TRU_F64: binary64 signalling+exec compare"
  (gcn-d 1) (gcn-set-exec 1))
(defgcnsem-hand v_cmp_f_i64 64 "[AMDCI] V_CMP_F_I64: 64-bit integer compare"
  (gcn-d 0))
(defgcnsem-hand v_cmp_lt_i64 64 "[AMDCI] V_CMP_LT_I64: 64-bit integer compare"
  (gcn-d (b2i (< (sext 64 (gcn-s 0)) (sext 64 (gcn-s 1))))))
(defgcnsem-hand v_cmp_eq_i64 64 "[AMDCI] V_CMP_EQ_I64: 64-bit integer compare"
  (gcn-d (b2i (= (gcn-s 0) (gcn-s 1)))))
(defgcnsem-hand v_cmp_le_i64 64 "[AMDCI] V_CMP_LE_I64: 64-bit integer compare"
  (gcn-d (b2i (<= (sext 64 (gcn-s 0)) (sext 64 (gcn-s 1))))))
(defgcnsem-hand v_cmp_gt_i64 64 "[AMDCI] V_CMP_GT_I64: 64-bit integer compare"
  (gcn-d (b2i (> (sext 64 (gcn-s 0)) (sext 64 (gcn-s 1))))))
(defgcnsem-hand v_cmp_lg_i64 64 "[AMDCI] V_CMP_LG_I64: 64-bit integer compare"
  (gcn-d (b2i (/= (gcn-s 0) (gcn-s 1)))))
(defgcnsem-hand v_cmp_ge_i64 64 "[AMDCI] V_CMP_GE_I64: 64-bit integer compare"
  (gcn-d (b2i (>= (sext 64 (gcn-s 0)) (sext 64 (gcn-s 1))))))
(defgcnsem-hand v_cmp_tru_i64 64 "[AMDCI] V_CMP_TRU_I64: 64-bit integer compare"
  (gcn-d 1))
(defgcnsem-hand v_cmpx_f_i64 64 "[AMDCI] V_CMPX_F_I64: 64-bit integer compare"
  (gcn-d 0) (gcn-set-exec 0))
(defgcnsem-hand v_cmpx_lt_i64 64 "[AMDCI] V_CMPX_LT_I64: 64-bit integer compare"
  (gcn-d (b2i (< (sext 64 (gcn-s 0)) (sext 64 (gcn-s 1))))) (gcn-set-exec (b2i (< (sext 64 (gcn-s 0)) (sext 64 (gcn-s 1))))))
(defgcnsem-hand v_cmpx_eq_i64 64 "[AMDCI] V_CMPX_EQ_I64: 64-bit integer compare"
  (gcn-d (b2i (= (gcn-s 0) (gcn-s 1)))) (gcn-set-exec (b2i (= (gcn-s 0) (gcn-s 1)))))
(defgcnsem-hand v_cmpx_le_i64 64 "[AMDCI] V_CMPX_LE_I64: 64-bit integer compare"
  (gcn-d (b2i (<= (sext 64 (gcn-s 0)) (sext 64 (gcn-s 1))))) (gcn-set-exec (b2i (<= (sext 64 (gcn-s 0)) (sext 64 (gcn-s 1))))))
(defgcnsem-hand v_cmpx_gt_i64 64 "[AMDCI] V_CMPX_GT_I64: 64-bit integer compare"
  (gcn-d (b2i (> (sext 64 (gcn-s 0)) (sext 64 (gcn-s 1))))) (gcn-set-exec (b2i (> (sext 64 (gcn-s 0)) (sext 64 (gcn-s 1))))))
(defgcnsem-hand v_cmpx_lg_i64 64 "[AMDCI] V_CMPX_LG_I64: 64-bit integer compare"
  (gcn-d (b2i (/= (gcn-s 0) (gcn-s 1)))) (gcn-set-exec (b2i (/= (gcn-s 0) (gcn-s 1)))))
(defgcnsem-hand v_cmpx_ge_i64 64 "[AMDCI] V_CMPX_GE_I64: 64-bit integer compare"
  (gcn-d (b2i (>= (sext 64 (gcn-s 0)) (sext 64 (gcn-s 1))))) (gcn-set-exec (b2i (>= (sext 64 (gcn-s 0)) (sext 64 (gcn-s 1))))))
(defgcnsem-hand v_cmpx_tru_i64 64 "[AMDCI] V_CMPX_TRU_I64: 64-bit integer compare"
  (gcn-d 1) (gcn-set-exec 1))
(defgcnsem-hand v_cmp_f_u64 64 "[AMDCI] V_CMP_F_U64: 64-bit integer compare"
  (gcn-d 0))
(defgcnsem-hand v_cmp_lt_u64 64 "[AMDCI] V_CMP_LT_U64: 64-bit integer compare"
  (gcn-d (b2i (< (gcn-s 0) (gcn-s 1)))))
(defgcnsem-hand v_cmp_eq_u64 64 "[AMDCI] V_CMP_EQ_U64: 64-bit integer compare"
  (gcn-d (b2i (= (gcn-s 0) (gcn-s 1)))))
(defgcnsem-hand v_cmp_le_u64 64 "[AMDCI] V_CMP_LE_U64: 64-bit integer compare"
  (gcn-d (b2i (<= (gcn-s 0) (gcn-s 1)))))
(defgcnsem-hand v_cmp_gt_u64 64 "[AMDCI] V_CMP_GT_U64: 64-bit integer compare"
  (gcn-d (b2i (> (gcn-s 0) (gcn-s 1)))))
(defgcnsem-hand v_cmp_lg_u64 64 "[AMDCI] V_CMP_LG_U64: 64-bit integer compare"
  (gcn-d (b2i (/= (gcn-s 0) (gcn-s 1)))))
(defgcnsem-hand v_cmp_ge_u64 64 "[AMDCI] V_CMP_GE_U64: 64-bit integer compare"
  (gcn-d (b2i (>= (gcn-s 0) (gcn-s 1)))))
(defgcnsem-hand v_cmp_tru_u64 64 "[AMDCI] V_CMP_TRU_U64: 64-bit integer compare"
  (gcn-d 1))
(defgcnsem-hand v_cmpx_f_u64 64 "[AMDCI] V_CMPX_F_U64: 64-bit integer compare"
  (gcn-d 0) (gcn-set-exec 0))
(defgcnsem-hand v_cmpx_lt_u64 64 "[AMDCI] V_CMPX_LT_U64: 64-bit integer compare"
  (gcn-d (b2i (< (gcn-s 0) (gcn-s 1)))) (gcn-set-exec (b2i (< (gcn-s 0) (gcn-s 1)))))
(defgcnsem-hand v_cmpx_eq_u64 64 "[AMDCI] V_CMPX_EQ_U64: 64-bit integer compare"
  (gcn-d (b2i (= (gcn-s 0) (gcn-s 1)))) (gcn-set-exec (b2i (= (gcn-s 0) (gcn-s 1)))))
(defgcnsem-hand v_cmpx_le_u64 64 "[AMDCI] V_CMPX_LE_U64: 64-bit integer compare"
  (gcn-d (b2i (<= (gcn-s 0) (gcn-s 1)))) (gcn-set-exec (b2i (<= (gcn-s 0) (gcn-s 1)))))
(defgcnsem-hand v_cmpx_gt_u64 64 "[AMDCI] V_CMPX_GT_U64: 64-bit integer compare"
  (gcn-d (b2i (> (gcn-s 0) (gcn-s 1)))) (gcn-set-exec (b2i (> (gcn-s 0) (gcn-s 1)))))
(defgcnsem-hand v_cmpx_lg_u64 64 "[AMDCI] V_CMPX_LG_U64: 64-bit integer compare"
  (gcn-d (b2i (/= (gcn-s 0) (gcn-s 1)))) (gcn-set-exec (b2i (/= (gcn-s 0) (gcn-s 1)))))
(defgcnsem-hand v_cmpx_ge_u64 64 "[AMDCI] V_CMPX_GE_U64: 64-bit integer compare"
  (gcn-d (b2i (>= (gcn-s 0) (gcn-s 1)))) (gcn-set-exec (b2i (>= (gcn-s 0) (gcn-s 1)))))
(defgcnsem-hand v_cmpx_tru_u64 64 "[AMDCI] V_CMPX_TRU_U64: 64-bit integer compare"
  (gcn-d 1) (gcn-set-exec 1))
(defgcnsem-hand v_cmp_class_f32 32 "[AMDCI] V_CMP_CLASS_F32: IEEE binary32 classification"
  (gcn-d (gcn-ieee-class :f32 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand v_cmpx_class_f32 32 "[AMDCI] V_CMPX_CLASS_F32: IEEE binary32 classification + EXEC"
  (gcn-d (gcn-ieee-class :f32 (gcn-s 0) (gcn-s 1)))
  (gcn-set-exec (gcn-ieee-class :f32 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand v_cmp_class_f64 64 "[AMDCI] V_CMP_CLASS_F64: IEEE binary64 classification"
  (gcn-d (gcn-ieee-class :f64 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand v_cmpx_class_f64 64 "[AMDCI] V_CMPX_CLASS_F64: IEEE binary64 classification + EXEC"
  (gcn-d (gcn-ieee-class :f64 (gcn-s 0) (gcn-s 1)))
  (gcn-set-exec (gcn-ieee-class :f64 (gcn-s 0) (gcn-s 1))))

;; ---- VOP3a f64 ALU, cubemap, SAD/QSAD/MQSAD and division (28 opcodes) ----
(defgcnsem-hand v_cubeid_f32 32 "[AMDCI] V_CUBEID_F32: cubemap face ID (0..5)"
  (gcn-d (let ((ax (fabs :f32 (gcn-s 0))) (ay (fabs :f32 (gcn-s 1))) (az (fabs :f32 (gcn-s 2))))
            (cond ((and (/= (fle :f32 ax az) 0) (/= (fle :f32 ay az) 0))
                   (if (= (flt :f32 (gcn-s 2) 0) 1) (fconst :f32 5.0) (fconst :f32 4.0)))
                  ((/= (fle :f32 ax ay) 0)
                   (if (= (flt :f32 (gcn-s 1) 0) 1) (fconst :f32 3.0) (fconst :f32 2.0)))
                  (t (if (= (flt :f32 (gcn-s 0) 0) 1) (fconst :f32 1.0) (fconst :f32 0.0)))))))
(defgcnsem-hand v_cubesc_f32 32 "[AMDCI] V_CUBESC_F32: cubemap S coordinate"
  (gcn-d (let ((ax (fabs :f32 (gcn-s 0))) (ay (fabs :f32 (gcn-s 1))) (az (fabs :f32 (gcn-s 2))))
            (cond ((and (/= (fle :f32 ax az) 0) (/= (fle :f32 ay az) 0))
                   (if (= (flt :f32 (gcn-s 2) 0) 1) (fneg :f32 (gcn-s 0)) (gcn-s 0)))
                  ((/= (fle :f32 ax ay) 0) (gcn-s 0))
                  (t (if (= (flt :f32 (gcn-s 0) 0) 1) (gcn-s 2) (fneg :f32 (gcn-s 2))))))))
(defgcnsem-hand v_cubetc_f32 32 "[AMDCI] V_CUBETC_F32: cubemap T coordinate"
  (gcn-d (let ((ax (fabs :f32 (gcn-s 0))) (ay (fabs :f32 (gcn-s 1))) (az (fabs :f32 (gcn-s 2))))
            (cond ((and (/= (fle :f32 ax az) 0) (/= (fle :f32 ay az) 0)) (fneg :f32 (gcn-s 1)))
                  ((/= (fle :f32 ax ay) 0)
                   (if (= (flt :f32 (gcn-s 1) 0) 1) (fneg :f32 (gcn-s 2)) (gcn-s 2)))
                  (t (fneg :f32 (gcn-s 1)))))))
(defgcnsem-hand v_cubema_f32 32 "[AMDCI] 12.10 V_CUBEMA_F32: 2 * the major axis, with its sign"
  (gcn-d (let ((ax (fabs :f32 (gcn-s 0))) (ay (fabs :f32 (gcn-s 1))) (az (fabs :f32 (gcn-s 2))))
            (fmul :f32 :rne (fconst :f32 2.0)
                  (cond ((and (/= (fle :f32 ax az) 0) (/= (fle :f32 ay az) 0)) (gcn-s 2))
                        ((/= (fle :f32 ax ay) 0) (gcn-s 1))
                        (t (gcn-s 0)))))))
(defgcnsem-hand v_fma_f64 64 "[AMDCI] V_FMA_F64: fused multiply-add S0.d * S1.d + S2.d"
  (gcn-d (ffma :f64 :rne (gcn-s 0) (gcn-s 1) (gcn-s 2))))
(defgcnsem-hand v_lerp_u8 32 "[AMDCI] V_LERP_U8: packed 4-byte (S0_i + S1_i + S2_i[0]) >> 1"
  (gcn-d (logior (ldb (byte 8 0) (ash (+ (ldb (byte 8 0) (gcn-s 0)) (ldb (byte 8 0) (gcn-s 1))
                                          (ldb (byte 1 0) (gcn-s 2))) -1))
                  (ash (ldb (byte 8 0) (ash (+ (ldb (byte 8 8) (gcn-s 0)) (ldb (byte 8 8) (gcn-s 1))
                                               (ldb (byte 1 8) (gcn-s 2))) -1)) 8)
                  (ash (ldb (byte 8 0) (ash (+ (ldb (byte 8 16) (gcn-s 0)) (ldb (byte 8 16) (gcn-s 1))
                                               (ldb (byte 1 16) (gcn-s 2))) -1)) 16)
                  (ash (ldb (byte 8 0) (ash (+ (ldb (byte 8 24) (gcn-s 0)) (ldb (byte 8 24) (gcn-s 1))
                                               (ldb (byte 1 24) (gcn-s 2))) -1)) 24))))
(defgcnsem-hand v_min3_u32 32 "[AMDCI] V_MIN3_U32: unsigned 32-bit min of 3"
  (gcn-d (min (gcn-s 0) (min (gcn-s 1) (gcn-s 2)))))
(defgcnsem-hand v_sad_u8 32 "[AMDCI] V_SAD_U8: sum of 4 unsigned byte |S0_i - S1_i| + S2"
  (gcn-d (wrap 32 (+ (absdiff 8 (ldb (byte 8 0) (gcn-s 0)) (ldb (byte 8 0) (gcn-s 1)) :unsigned)
                      (absdiff 8 (ldb (byte 8 8) (gcn-s 0)) (ldb (byte 8 8) (gcn-s 1)) :unsigned)
                      (absdiff 8 (ldb (byte 8 16) (gcn-s 0)) (ldb (byte 8 16) (gcn-s 1)) :unsigned)
                      (absdiff 8 (ldb (byte 8 24) (gcn-s 0)) (ldb (byte 8 24) (gcn-s 1)) :unsigned)
                      (gcn-s 2)))))
(defgcnsem-hand v_sad_hi_u8 32 "[AMDCI] V_SAD_HI_U8: (sum of 4 byte |S0_i - S1_i| << 16) + S2"
  (gcn-d (wrap 32 (+ (ash (+ (absdiff 8 (ldb (byte 8 0) (gcn-s 0)) (ldb (byte 8 0) (gcn-s 1)) :unsigned)
                              (absdiff 8 (ldb (byte 8 8) (gcn-s 0)) (ldb (byte 8 8) (gcn-s 1)) :unsigned)
                              (absdiff 8 (ldb (byte 8 16) (gcn-s 0)) (ldb (byte 8 16) (gcn-s 1)) :unsigned)
                              (absdiff 8 (ldb (byte 8 24) (gcn-s 0)) (ldb (byte 8 24) (gcn-s 1)) :unsigned))
                           16)
                      (gcn-s 2)))))
(defgcnsem-hand v_sad_u16 32 "[AMDCI] V_SAD_U16: sum of 2 unsigned short |S0_i - S1_i| + S2"
  (gcn-d (wrap 32 (+ (absdiff 16 (ldb (byte 16 0) (gcn-s 0)) (ldb (byte 16 0) (gcn-s 1)) :unsigned)
                      (absdiff 16 (ldb (byte 16 16) (gcn-s 0)) (ldb (byte 16 16) (gcn-s 1)) :unsigned)
                      (gcn-s 2)))))
;; As RDNA's (src/isa/rdna/sem.lisp), where a card gave them. Of the NaN and the ends this guide says it itself, "float
;; magnitudes too great to be represented by an integer float (unbiased exponent > 30) saturate to max_int or -max_int"
;; ([AMDCI] 12.8); that a fraction stays below 1 is LLVM's word for every generation but the first.
(defgcnsem-hand v_cvt_rpi_i32_f32 32 "[AMDCI] 12.8 V_CVT_RPI_I32_F32: floor(S0.f + 0.5)"
  (gcn-d (let ((x (gcn-s 0)))
            (if (/= (funord :f32 x x) 0)
                (wrap 32 (+ #x7FFFFFFF (ash x -31)))
                (let ((r (fround-int :f32 :rdn x)))
                  (let ((i (wrap 32 (fcvt-to-int :f32 :rtz r #x-80000000 #x7FFFFFFF))))
                    (if (/= (fle :f32 (fconst :f32 0.5) (fsub :f32 :rne x r)) 0) (wrap 32 (+ i 1)) i)))))))
(defgcnsem-hand v_cvt_flr_i32_f32 32 "[AMDCI] 12.8 V_CVT_FLR_I32_F32: floor(S0.f)"
  (gcn-d (let ((x (gcn-s 0)))
            (if (/= (funord :f32 x x) 0)
                (wrap 32 (+ #x7FFFFFFF (ash x -31)))
                (wrap 32 (fcvt-to-int :f32 :rtz (fround-int :f32 :rdn x) #x-80000000 #x7FFFFFFF))))))
(defgcnsem-hand v_fract_f32 32 "[AMDCI] 12.8 V_FRACT_F32, below 1"
  (gcn-d (let ((x (gcn-s 0)))
            (let ((r (fsub :f32 :rne x (fround-int :f32 :rdn x))))
              (if (= r #x3F800000) #x3F7FFFFF r)))))
;; Truncated: "flt_to_uint(S0.f)" ([AMDCI] 12.10), as this guide calls V_CVT_U32_F32's conversion. NOT MEASURED: RDNA's
;; guide has flt32_to_uint8, and an RDNA 2 card rounds to the nearest there
(defgcnsem-hand v_cvt_pk_u8_f32 32 "[AMDCI] V_CVT_PK_U8_F32: insert f32->u8 into byte S1[1:0] of S2"
  (gcn-d (let ((sh (* 8 (ldb (byte 2 0) (gcn-s 1))))
                (b (fcvt-to-int :f32 :rtz (gcn-s 0) 0 255)))
            (logior (logand (gcn-s 2) (wrap 32 (lognot (ash #xFF sh)))) (ash b sh)))))
(defgcnsem-hand v_div_fixup_f32 32 "[AMDCI] V_DIV_FIXUP_F32: IEEE binary32 division fixup"
  (gcn-d (gcn-div-fixup :f32 (gcn-s 0) (gcn-s 1) (gcn-s 2))))
(defgcnsem-hand v_div_fixup_f64 64 "[AMDCI] V_DIV_FIXUP_F64: IEEE binary64 division fixup"
  (gcn-d (gcn-div-fixup :f64 (gcn-s 0) (gcn-s 1) (gcn-s 2))))
(defgcnsem-hand v_ashr_i64 64 "[AMDCI] V_ASHR_I64: arithmetic shift right S0.i >> S1.u[5:0]"
  (gcn-d (wrap 64 (ash (sext 64 (gcn-s 0)) (- (ldb (byte 6 0) (gcn-s 1)))))))
(defgcnsem-hand v_add_f64 64 "[AMDCI] V_ADD_F64"
  (gcn-d (fadd :f64 :rne (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand v_mul_f64 64 "[AMDCI] V_MUL_F64"
  (gcn-d (fmul :f64 :rne (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand v_min_f64 64 "[AMDCI] V_MIN_F64: binary64 minNum"
  (gcn-d (fminnum :f64 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand v_max_f64 64 "[AMDCI] V_MAX_F64: binary64 maxNum"
  (gcn-d (fmaxnum :f64 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand v_ldexp_f64 64 "[AMDCI] V_LDEXP_F64"
  (gcn-d (gcn-ldexp (gcn-s 0) (sext 32 (gcn-s 1)))))
(defgcnsem-hand v_div_fmas_f32 32 "[AMDCI] V_DIV_FMAS_F32: fma scaled by 2^32 when VCC=1"
  (gcn-d (if (/= (gcn-vcc) 0)
              (ffma-scale :f32 :rne (gcn-s 0) (gcn-s 1) (gcn-s 2) 32)
              (ffma :f32 :rne (gcn-s 0) (gcn-s 1) (gcn-s 2)))))
(defgcnsem-hand v_div_fmas_f64 64 "[AMDCI] V_DIV_FMAS_F64: fma scaled by 2^64 when VCC=1"
  (gcn-d (if (/= (gcn-vcc) 0)
              (ffma-scale :f64 :rne (gcn-s 0) (gcn-s 1) (gcn-s 2) 64)
              (ffma :f64 :rne (gcn-s 0) (gcn-s 1) (gcn-s 2)))))
(defgcnsem-hand v_msad_u8 32 "[AMDCI] V_MSAD_U8: masked 4-byte SAD (skip where S1_i == 0) + S2"
  (gcn-d (wrap 32 (+ (if (= (ldb (byte 8 0) (gcn-s 1)) 0) 0
                          (absdiff 8 (ldb (byte 8 0) (gcn-s 0)) (ldb (byte 8 0) (gcn-s 1)) :unsigned))
                      (if (= (ldb (byte 8 8) (gcn-s 1)) 0) 0
                          (absdiff 8 (ldb (byte 8 8) (gcn-s 0)) (ldb (byte 8 8) (gcn-s 1)) :unsigned))
                      (if (= (ldb (byte 8 16) (gcn-s 1)) 0) 0
                          (absdiff 8 (ldb (byte 8 16) (gcn-s 0)) (ldb (byte 8 16) (gcn-s 1)) :unsigned))
                      (if (= (ldb (byte 8 24) (gcn-s 1)) 0) 0
                          (absdiff 8 (ldb (byte 8 24) (gcn-s 0)) (ldb (byte 8 24) (gcn-s 1)) :unsigned))
                      (gcn-s 2)))))
(defgcnsem-hand v_qsad_pk_u16_u8 64 "[AMDCI] V_QSAD_PK_U16_U8: 4-lane packed u16 quad SAD over 8x u8 S0 and 4x u8 S1 + S2"
  (gcn-d (gcn-qsad-u8 (gcn-s 0) (gcn-s 1) (gcn-s 2))))
(defgcnsem-hand v_mqsad_pk_u16_u8 64 "[AMDCI] V_MQSAD_PK_U16_U8: masked 4-lane packed u16 quad SAD + S2"
  (gcn-d (gcn-mqsad-u8 16 (gcn-s 0) (gcn-s 1) (gcn-s 2))))
(defgcnsem-hand v_trig_preop_f64 64 "[AMDCI] V_TRIG_PREOP_F64: 53-bit segment S1[4:0] of 2/pi * S0 for f64 range reduction"
  (gcn-d (gcn-trig-preop (gcn-s 0) (ldb (byte 5 0) (gcn-s 1)))))
(defgcnsem-hand v_mqsad_u32_u8 128 "[AMDCI] V_MQSAD_U32_U8: masked 4-lane u32 quad SAD + S2"
  (gcn-d (gcn-mqsad-u8 32 (gcn-s 0) (gcn-s 1) (gcn-s 2))))
(defgcnsem-hand v_mad_u64_u32 64 "[AMDCI] V_MAD_U64_U32: D = S0*S1 + S2, VCC = carry out"
  (gcn-d (wrap 64 (+ (* (ldb (byte 32 0) (gcn-s 0)) (ldb (byte 32 0) (gcn-s 1))) (gcn-s 2))))
  (gcn-set-vcc (carry-out 64 (* (ldb (byte 32 0) (gcn-s 0)) (ldb (byte 32 0) (gcn-s 1))) (gcn-s 2))))
(defgcnsem-hand v_mad_i64_i32 64 "[AMDCI] 13 V_MAD_I64_I32: {vcc_out, D} = S0.i32 * S1.i32 + S2.i64: VCC is the sum's bit 64"
  (:where (sum (+ (* (sext 32 (gcn-s 0)) (sext 32 (gcn-s 1))) (sext 64 (gcn-s 2)))))
  (gcn-d (wrap 64 sum)) (gcn-set-vcc (ldb (byte 1 64) sum)))

;; ---- VOP3b division pre-scaling (2 opcodes) ----
(defgcnsem-hand v_div_scale_f32 32 "[RDNA1ISA] 12.12 V_DIV_SCALE_F32"
  (gcn-d (gcn-div-scale :f32 :d)) (gcn-set-vcc (gcn-div-scale :f32 :vcc)))
(defgcnsem-hand v_div_scale_f64 64 "[RDNA1ISA] 12.12 V_DIV_SCALE_F64"
  (gcn-d (gcn-div-scale :f64 :d)) (gcn-set-vcc (gcn-div-scale :f64 :vcc)))

;; ---- VINTRP LDS parameter interpolation (3 opcodes) ----
(defgcnsem-hand v_interp_p1_f32 32 "[AMDCI] V_INTERP_P1_F32: D = P10 * S0 + P0"
  (gcn-d (gcn-interp :p1-f32 (gcn-s 0))))
(defgcnsem-hand v_interp_p2_f32 32 "[AMDCI] V_INTERP_P2_F32: D = P20 * S0 + D"
  (gcn-d (gcn-interp :p2-f32 (gcn-s 0) (gcn-d))))
(defgcnsem-hand v_interp_mov_f32 32 "[AMDCI] V_INTERP_MOV_F32: D = P_param"
  (gcn-d (gcn-interp :mov-f32)))

;; ---- DS LDS/GDS loads, stores, atomics and GWS (140 opcodes) ----
(defgcnsem-hand ds_add_u32 32 "[AMDCI] DS_ADD_U32: LDS atomic add (u32)"
  (gcn-ds-atomic :add-u 32 nil (gcn-s 0) (gcn-s 1)))
(defgcnsem-hand ds_sub_u32 32 "[AMDCI] DS_SUB_U32: LDS atomic sub (u32)"
  (gcn-ds-atomic :sub 32 nil (gcn-s 0) (gcn-s 1)))
(defgcnsem-hand ds_rsub_u32 32 "[AMDCI] DS_RSUB_U32: LDS atomic rsub (u32)"
  (gcn-ds-atomic :rsub 32 nil (gcn-s 0) (gcn-s 1)))
(defgcnsem-hand ds_inc_u32 32 "[AMDCI] DS_INC_U32: LDS atomic inc (u32)"
  (gcn-ds-atomic :inc 32 nil (gcn-s 0) (gcn-s 1)))
(defgcnsem-hand ds_dec_u32 32 "[AMDCI] DS_DEC_U32: LDS atomic dec (u32)"
  (gcn-ds-atomic :dec 32 nil (gcn-s 0) (gcn-s 1)))
(defgcnsem-hand ds_min_i32 32 "[AMDCI] DS_MIN_I32: LDS atomic min (i32)"
  (gcn-ds-atomic :min-i 32 nil (gcn-s 0) (gcn-s 1)))
(defgcnsem-hand ds_max_i32 32 "[AMDCI] DS_MAX_I32: LDS atomic max (i32)"
  (gcn-ds-atomic :max-i 32 nil (gcn-s 0) (gcn-s 1)))
(defgcnsem-hand ds_min_u32 32 "[AMDCI] DS_MIN_U32: LDS atomic min (u32)"
  (gcn-ds-atomic :min-u 32 nil (gcn-s 0) (gcn-s 1)))
(defgcnsem-hand ds_max_u32 32 "[AMDCI] DS_MAX_U32: LDS atomic max (u32)"
  (gcn-ds-atomic :max-u 32 nil (gcn-s 0) (gcn-s 1)))
(defgcnsem-hand ds_and_b32 32 "[AMDCI] DS_AND_B32: LDS atomic and (b32)"
  (gcn-ds-atomic :and 32 nil (gcn-s 0) (gcn-s 1)))
(defgcnsem-hand ds_or_b32 32 "[AMDCI] DS_OR_B32: LDS atomic or (b32)"
  (gcn-ds-atomic :or 32 nil (gcn-s 0) (gcn-s 1)))
(defgcnsem-hand ds_xor_b32 32 "[AMDCI] DS_XOR_B32: LDS atomic xor (b32)"
  (gcn-ds-atomic :xor 32 nil (gcn-s 0) (gcn-s 1)))
(defgcnsem-hand ds_mskor_b32 32 "[AMDCI] DS_MSKOR_B32: LDS atomic mskor (b32)"
  (gcn-ds-atomic :mskor 32 nil (gcn-s 0) (gcn-s 1) (gcn-s 2)))
(defgcnsem-hand ds_write_b32 32 "[AMDCI] DS_WRITE_B32: LDS store b32"
  (gcn-ds-store :b32 32 1 nil nil))
(defgcnsem-hand ds_write2_b32 64 "[AMDCI] DS_WRITE2_B32: dual-address LDS store (stride 1)"
  (gcn-ds-store :2addr 32 2 nil 1))
(defgcnsem-hand ds_write2st64_b32 64 "[AMDCI] DS_WRITE2ST64_B32: dual-address LDS store (stride 64)"
  (gcn-ds-store :2addr 32 2 nil 64))
(defgcnsem-hand ds_cmpst_b32 32 "[AMDCI] DS_CMPST_B32: LDS atomic cmpst (b32)"
  (gcn-ds-atomic :cmpst 32 nil (gcn-s 0) (gcn-s 1) (gcn-s 2)))
(defgcnsem-hand ds_cmpst_f32 32 "[AMDCI] DS_CMPST_F32: LDS atomic cmpst (f32)"
  (gcn-ds-atomic :cmpst-f 32 nil (gcn-s 0) (gcn-s 1) (gcn-s 2)))
(defgcnsem-hand ds_min_f32 32 "[AMDCI] DS_MIN_F32: LDS atomic min (f32)"
  (gcn-ds-atomic :min-f 32 nil (gcn-s 0) (gcn-s 1)))
(defgcnsem-hand ds_max_f32 32 "[AMDCI] DS_MAX_F32: LDS atomic max (f32)"
  (gcn-ds-atomic :max-f 32 nil (gcn-s 0) (gcn-s 1)))
(defgcnsem-hand ds_nop 32 "[AMDCI] DS_NOP: LDS no-op"
  (gcn-ds-lane :nop))
(defgcnsem-hand ds_gws_sema_release_allgds 32 "[AMDCI] DS_GWS_SEMA_RELEASE_ALL: GDS release all waiting wavefronts"
  (gcn-ds-gws :sema-release-all))
(defgcnsem-hand ds_gws_init 32 "[AMDCI] DS_GWS_INIT: GDS global wave sync init"
  (gcn-ds-gws :init (gcn-s 0)))
(defgcnsem-hand ds_gws_sema_v 32 "[AMDCI] DS_GWS_SEMA_V: GDS global wave sync sema-v"
  (gcn-ds-gws :sema-v (gcn-s 0)))
(defgcnsem-hand ds_gws_sema_br 32 "[AMDCI] DS_GWS_SEMA_BR: GDS global wave sync sema-br"
  (gcn-ds-gws :sema-br (gcn-s 0)))
(defgcnsem-hand ds_gws_sema_p 32 "[AMDCI] DS_GWS_SEMA_P: GDS global wave sync sema-p"
  (gcn-ds-gws :sema-p (gcn-s 0)))
(defgcnsem-hand ds_gws_barrier 32 "[AMDCI] DS_GWS_BARRIER: GDS global wave sync barrier"
  (gcn-ds-gws :barrier (gcn-s 0)))
(defgcnsem-hand ds_write_b8 8 "[AMDCI] DS_WRITE_B8: LDS store b8"
  (gcn-ds-store :b8 8 1 nil nil))
(defgcnsem-hand ds_write_b16 16 "[AMDCI] DS_WRITE_B16: LDS store b16"
  (gcn-ds-store :b16 16 1 nil nil))
(defgcnsem-hand ds_add_rtn_u32 32 "[AMDCI] DS_ADD_RTN_U32: LDS atomic add (u32, rtn)"
  (gcn-d (gcn-ds-atomic :add-u 32 t (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand ds_sub_rtn_u32 32 "[AMDCI] DS_SUB_RTN_U32: LDS atomic sub (u32, rtn)"
  (gcn-d (gcn-ds-atomic :sub 32 t (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand ds_rsub_rtn_u32 32 "[AMDCI] DS_RSUB_RTN_U32: LDS atomic rsub (u32, rtn)"
  (gcn-d (gcn-ds-atomic :rsub 32 t (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand ds_inc_rtn_u32 32 "[AMDCI] DS_INC_RTN_U32: LDS atomic inc (u32, rtn)"
  (gcn-d (gcn-ds-atomic :inc 32 t (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand ds_dec_rtn_u32 32 "[AMDCI] DS_DEC_RTN_U32: LDS atomic dec (u32, rtn)"
  (gcn-d (gcn-ds-atomic :dec 32 t (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand ds_min_rtn_i32 32 "[AMDCI] DS_MIN_RTN_I32: LDS atomic min (i32, rtn)"
  (gcn-d (gcn-ds-atomic :min-i 32 t (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand ds_max_rtn_i32 32 "[AMDCI] DS_MAX_RTN_I32: LDS atomic max (i32, rtn)"
  (gcn-d (gcn-ds-atomic :max-i 32 t (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand ds_min_rtn_u32 32 "[AMDCI] DS_MIN_RTN_U32: LDS atomic min (u32, rtn)"
  (gcn-d (gcn-ds-atomic :min-u 32 t (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand ds_max_rtn_u32 32 "[AMDCI] DS_MAX_RTN_U32: LDS atomic max (u32, rtn)"
  (gcn-d (gcn-ds-atomic :max-u 32 t (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand ds_and_rtn_b32 32 "[AMDCI] DS_AND_RTN_B32: LDS atomic and (b32, rtn)"
  (gcn-d (gcn-ds-atomic :and 32 t (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand ds_or_rtn_b32 32 "[AMDCI] DS_OR_RTN_B32: LDS atomic or (b32, rtn)"
  (gcn-d (gcn-ds-atomic :or 32 t (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand ds_xor_rtn_b32 32 "[AMDCI] DS_XOR_RTN_B32: LDS atomic xor (b32, rtn)"
  (gcn-d (gcn-ds-atomic :xor 32 t (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand ds_mskor_rtn_b32 32 "[AMDCI] DS_MSKOR_RTN_B32: LDS atomic mskor (b32, rtn)"
  (gcn-d (gcn-ds-atomic :mskor 32 t (gcn-s 0) (gcn-s 1) (gcn-s 2))))
(defgcnsem-hand ds_wrxchg_rtn_b32 32 "[AMDCI] DS_WRXCHG_RTN_B32: LDS exchange returning old value"
  (gcn-d (gcn-ds-atomic :wrxchg 32 t (gcn-s 0) (gcn-s 1) 0)))
(defgcnsem-hand ds_wrxchg2_rtn_b32 64 "[AMDCI] DS_WRXCHG2_RTN_B32: LDS exchange returning old value"
  (gcn-d (gcn-ds-atomic :wrxchg2 32 t (gcn-s 0) (gcn-s 1) 1)))
(defgcnsem-hand ds_wrxchg2st64_rtn_b32 64 "[AMDCI] DS_WRXCHG2ST64_RTN_B32: LDS exchange returning old value"
  (gcn-d (gcn-ds-atomic :wrxchg2 32 t (gcn-s 0) (gcn-s 1) 64)))
(defgcnsem-hand ds_cmpst_rtn_b32 32 "[AMDCI] DS_CMPST_RTN_B32: LDS atomic cmpst (b32, rtn)"
  (gcn-d (gcn-ds-atomic :cmpst 32 t (gcn-s 0) (gcn-s 1) (gcn-s 2))))
(defgcnsem-hand ds_cmpst_rtn_f32 32 "[AMDCI] DS_CMPST_RTN_F32: LDS atomic cmpst (f32, rtn)"
  (gcn-d (gcn-ds-atomic :cmpst-f 32 t (gcn-s 0) (gcn-s 1) (gcn-s 2))))
(defgcnsem-hand ds_min_rtn_f32 32 "[AMDCI] DS_MIN_RTN_F32: LDS atomic min (f32, rtn)"
  (gcn-d (gcn-ds-atomic :min-f 32 t (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand ds_max_rtn_f32 32 "[AMDCI] DS_MAX_RTN_F32: LDS atomic max (f32, rtn)"
  (gcn-d (gcn-ds-atomic :max-f 32 t (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand ds_wrap_rtn_b32 32 "[AMDCI] DS_WRAP_RTN_B32: LDS wrap-add returning old value"
  (gcn-d (gcn-ds-atomic :wrap 32 t (gcn-s 0) (gcn-s 1) (gcn-s 2))))
(defgcnsem-hand ds_swizzle_b32 32 "[AMDCI] DS_SWIZZLE_B32: cross-lane swizzle"
  (gcn-d (gcn-ds-lane :swizzle (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand ds_read_b32 32 "[AMDCI] DS_READ_B32: LDS load b32"
  (gcn-d (gcn-ds-load :b32 32 1 :none nil nil)))
(defgcnsem-hand ds_read2_b32 64 "[AMDCI] DS_READ2_B32: dual-address LDS load (stride 1)"
  (gcn-d (gcn-ds-load :2addr 32 2 :none nil 1)))
(defgcnsem-hand ds_read2st64_b32 64 "[AMDCI] DS_READ2ST64_B32: dual-address LDS load (stride 64)"
  (gcn-d (gcn-ds-load :2addr 32 2 :none nil 64)))
(defgcnsem-hand ds_read_i8 32 "[AMDCI] DS_READ_I8: LDS load i8"
  (gcn-d (gcn-ds-load :i8 8 1 :sext nil nil)))
(defgcnsem-hand ds_read_u8 32 "[AMDCI] DS_READ_U8: LDS load u8"
  (gcn-d (gcn-ds-load :u8 8 1 :zext nil nil)))
(defgcnsem-hand ds_read_i16 32 "[AMDCI] DS_READ_I16: LDS load i16"
  (gcn-d (gcn-ds-load :i16 16 1 :sext nil nil)))
(defgcnsem-hand ds_read_u16 32 "[AMDCI] DS_READ_U16: LDS load u16"
  (gcn-d (gcn-ds-load :u16 16 1 :zext nil nil)))
(defgcnsem-hand ds_consume 32 "[AMDCI] DS_CONSUME: GDS consume"
  (gcn-d (gcn-ds-lane :consume (gcn-s 0))))
(defgcnsem-hand ds_append 32 "[AMDCI] DS_APPEND: GDS append"
  (gcn-d (gcn-ds-lane :append (gcn-s 0))))
(defgcnsem-hand ds_ordered_count 32 "[AMDCI] DS_ORDERED_COUNT: GDS ordered-count"
  (gcn-d (gcn-ds-lane :ordered-count (gcn-s 0))))
(defgcnsem-hand ds_add_u64 64 "[AMDCI] DS_ADD_U64: LDS atomic add (u64)"
  (gcn-ds-atomic :add-u 64 nil (gcn-s 0) (gcn-s 1)))
(defgcnsem-hand ds_sub_u64 64 "[AMDCI] DS_SUB_U64: LDS atomic sub (u64)"
  (gcn-ds-atomic :sub 64 nil (gcn-s 0) (gcn-s 1)))
(defgcnsem-hand ds_rsub_u64 64 "[AMDCI] DS_RSUB_U64: LDS atomic rsub (u64)"
  (gcn-ds-atomic :rsub 64 nil (gcn-s 0) (gcn-s 1)))
(defgcnsem-hand ds_inc_u64 64 "[AMDCI] DS_INC_U64: LDS atomic inc (u64)"
  (gcn-ds-atomic :inc 64 nil (gcn-s 0) (gcn-s 1)))
(defgcnsem-hand ds_dec_u64 64 "[AMDCI] DS_DEC_U64: LDS atomic dec (u64)"
  (gcn-ds-atomic :dec 64 nil (gcn-s 0) (gcn-s 1)))
(defgcnsem-hand ds_min_i64 64 "[AMDCI] DS_MIN_I64: LDS atomic min (i64)"
  (gcn-ds-atomic :min-i 64 nil (gcn-s 0) (gcn-s 1)))
(defgcnsem-hand ds_max_i64 64 "[AMDCI] DS_MAX_I64: LDS atomic max (i64)"
  (gcn-ds-atomic :max-i 64 nil (gcn-s 0) (gcn-s 1)))
(defgcnsem-hand ds_min_u64 64 "[AMDCI] DS_MIN_U64: LDS atomic min (u64)"
  (gcn-ds-atomic :min-u 64 nil (gcn-s 0) (gcn-s 1)))
(defgcnsem-hand ds_max_u64 64 "[AMDCI] DS_MAX_U64: LDS atomic max (u64)"
  (gcn-ds-atomic :max-u 64 nil (gcn-s 0) (gcn-s 1)))
(defgcnsem-hand ds_and_b64 64 "[AMDCI] DS_AND_B64: LDS atomic and (b64)"
  (gcn-ds-atomic :and 64 nil (gcn-s 0) (gcn-s 1)))
(defgcnsem-hand ds_or_b64 64 "[AMDCI] DS_OR_B64: LDS atomic or (b64)"
  (gcn-ds-atomic :or 64 nil (gcn-s 0) (gcn-s 1)))
(defgcnsem-hand ds_xor_b64 64 "[AMDCI] DS_XOR_B64: LDS atomic xor (b64)"
  (gcn-ds-atomic :xor 64 nil (gcn-s 0) (gcn-s 1)))
(defgcnsem-hand ds_mskor_b64 64 "[AMDCI] DS_MSKOR_B64: LDS atomic mskor (b64)"
  (gcn-ds-atomic :mskor 64 nil (gcn-s 0) (gcn-s 1) (gcn-s 2)))
(defgcnsem-hand ds_write_b64 64 "[AMDCI] DS_WRITE_B64: LDS store b64"
  (gcn-ds-store :b64 64 2 nil nil))
(defgcnsem-hand ds_write2_b64 128 "[AMDCI] DS_WRITE2_B64: dual-address LDS store (stride 1)"
  (gcn-ds-store :2addr 64 2 nil 1))
(defgcnsem-hand ds_write2st64_b64 128 "[AMDCI] DS_WRITE2ST64_B64: dual-address LDS store (stride 64)"
  (gcn-ds-store :2addr 64 2 nil 64))
(defgcnsem-hand ds_cmpst_b64 64 "[AMDCI] DS_CMPST_B64: LDS atomic cmpst (b64)"
  (gcn-ds-atomic :cmpst 64 nil (gcn-s 0) (gcn-s 1) (gcn-s 2)))
(defgcnsem-hand ds_cmpst_f64 64 "[AMDCI] DS_CMPST_F64: LDS atomic cmpst (f64)"
  (gcn-ds-atomic :cmpst-f 64 nil (gcn-s 0) (gcn-s 1) (gcn-s 2)))
(defgcnsem-hand ds_min_f64 64 "[AMDCI] DS_MIN_F64: LDS atomic min (f64)"
  (gcn-ds-atomic :min-f 64 nil (gcn-s 0) (gcn-s 1)))
(defgcnsem-hand ds_max_f64 64 "[AMDCI] DS_MAX_F64: LDS atomic max (f64)"
  (gcn-ds-atomic :max-f 64 nil (gcn-s 0) (gcn-s 1)))
(defgcnsem-hand ds_add_rtn_u64 64 "[AMDCI] DS_ADD_RTN_U64: LDS atomic add (u64, rtn)"
  (gcn-d (gcn-ds-atomic :add-u 64 t (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand ds_sub_rtn_u64 64 "[AMDCI] DS_SUB_RTN_U64: LDS atomic sub (u64, rtn)"
  (gcn-d (gcn-ds-atomic :sub 64 t (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand ds_rsub_rtn_u64 64 "[AMDCI] DS_RSUB_RTN_U64: LDS atomic rsub (u64, rtn)"
  (gcn-d (gcn-ds-atomic :rsub 64 t (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand ds_inc_rtn_u64 64 "[AMDCI] DS_INC_RTN_U64: LDS atomic inc (u64, rtn)"
  (gcn-d (gcn-ds-atomic :inc 64 t (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand ds_dec_rtn_u64 64 "[AMDCI] DS_DEC_RTN_U64: LDS atomic dec (u64, rtn)"
  (gcn-d (gcn-ds-atomic :dec 64 t (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand ds_min_rtn_i64 64 "[AMDCI] DS_MIN_RTN_I64: LDS atomic min (i64, rtn)"
  (gcn-d (gcn-ds-atomic :min-i 64 t (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand ds_max_rtn_i64 64 "[AMDCI] DS_MAX_RTN_I64: LDS atomic max (i64, rtn)"
  (gcn-d (gcn-ds-atomic :max-i 64 t (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand ds_min_rtn_u64 64 "[AMDCI] DS_MIN_RTN_U64: LDS atomic min (u64, rtn)"
  (gcn-d (gcn-ds-atomic :min-u 64 t (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand ds_max_rtn_u64 64 "[AMDCI] DS_MAX_RTN_U64: LDS atomic max (u64, rtn)"
  (gcn-d (gcn-ds-atomic :max-u 64 t (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand ds_and_rtn_b64 64 "[AMDCI] DS_AND_RTN_B64: LDS atomic and (b64, rtn)"
  (gcn-d (gcn-ds-atomic :and 64 t (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand ds_or_rtn_b64 64 "[AMDCI] DS_OR_RTN_B64: LDS atomic or (b64, rtn)"
  (gcn-d (gcn-ds-atomic :or 64 t (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand ds_xor_rtn_b64 64 "[AMDCI] DS_XOR_RTN_B64: LDS atomic xor (b64, rtn)"
  (gcn-d (gcn-ds-atomic :xor 64 t (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand ds_mskor_rtn_b64 64 "[AMDCI] DS_MSKOR_RTN_B64: LDS atomic mskor (b64, rtn)"
  (gcn-d (gcn-ds-atomic :mskor 64 t (gcn-s 0) (gcn-s 1) (gcn-s 2))))
(defgcnsem-hand ds_wrxchg_rtn_b64 64 "[AMDCI] DS_WRXCHG_RTN_B64: LDS exchange returning old value"
  (gcn-d (gcn-ds-atomic :wrxchg 64 t (gcn-s 0) (gcn-s 1) 0)))
(defgcnsem-hand ds_wrxchg2_rtn_b64 128 "[AMDCI] DS_WRXCHG2_RTN_B64: LDS exchange returning old value"
  (gcn-d (gcn-ds-atomic :wrxchg2 64 t (gcn-s 0) (gcn-s 1) 1)))
(defgcnsem-hand ds_wrxchg2st64_rtn_b64 128 "[AMDCI] DS_WRXCHG2ST64_RTN_B64: LDS exchange returning old value"
  (gcn-d (gcn-ds-atomic :wrxchg2 64 t (gcn-s 0) (gcn-s 1) 64)))
(defgcnsem-hand ds_cmpst_rtn_b64 64 "[AMDCI] DS_CMPST_RTN_B64: LDS atomic cmpst (b64, rtn)"
  (gcn-d (gcn-ds-atomic :cmpst 64 t (gcn-s 0) (gcn-s 1) (gcn-s 2))))
(defgcnsem-hand ds_cmpst_rtn_f64 64 "[AMDCI] DS_CMPST_RTN_F64: LDS atomic cmpst (f64, rtn)"
  (gcn-d (gcn-ds-atomic :cmpst-f 64 t (gcn-s 0) (gcn-s 1) (gcn-s 2))))
(defgcnsem-hand ds_min_rtn_f64 64 "[AMDCI] DS_MIN_RTN_F64: LDS atomic min (f64, rtn)"
  (gcn-d (gcn-ds-atomic :min-f 64 t (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand ds_max_rtn_f64 64 "[AMDCI] DS_MAX_RTN_F64: LDS atomic max (f64, rtn)"
  (gcn-d (gcn-ds-atomic :max-f 64 t (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand ds_read_b64 64 "[AMDCI] DS_READ_B64: LDS load b64"
  (gcn-d (gcn-ds-load :b64 64 2 :none nil nil)))
(defgcnsem-hand ds_read2_b64 128 "[AMDCI] DS_READ2_B64: dual-address LDS load (stride 1)"
  (gcn-d (gcn-ds-load :2addr 64 2 :none nil 1)))
(defgcnsem-hand ds_read2st64_b64 128 "[AMDCI] DS_READ2ST64_B64: dual-address LDS load (stride 64)"
  (gcn-d (gcn-ds-load :2addr 64 2 :none nil 64)))
(defgcnsem-hand ds_condxchg32_rtn_b64 64 "[AMDCI] DS_CONDXCHG32_RTN_B64: conditional 32-bit exchange on 64-bit LDS word"
  (gcn-d (gcn-ds-atomic :condxchg32 64 t (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand ds_add_src2_u32 32 "[AMDCI] DS_ADD_SRC2_U32: LDS/GDS 32-bit add with LDS second operand"
  (gcn-ds-atomic :add-u-src2 32 nil))
(defgcnsem-hand ds_sub_src2_u32 32 "[AMDCI] DS_SUB_SRC2_U32: LDS/GDS 32-bit sub with LDS second operand"
  (gcn-ds-atomic :sub-u-src2 32 nil))
(defgcnsem-hand ds_rsub_src2_u32 32 "[AMDCI] DS_RSUB_SRC2_U32: LDS/GDS 32-bit rsub with LDS second operand"
  (gcn-ds-atomic :rsub-u-src2 32 nil))
(defgcnsem-hand ds_inc_src2_u32 32 "[AMDCI] DS_INC_SRC2_U32: LDS/GDS 32-bit inc with LDS second operand"
  (gcn-ds-atomic :inc-u-src2 32 nil))
(defgcnsem-hand ds_dec_src2_u32 32 "[AMDCI] DS_DEC_SRC2_U32: LDS/GDS 32-bit dec with LDS second operand"
  (gcn-ds-atomic :dec-u-src2 32 nil))
(defgcnsem-hand ds_min_src2_i32 32 "[AMDCI] DS_MIN_SRC2_I32: LDS/GDS 32-bit min with LDS second operand"
  (gcn-ds-atomic :min-i-src2 32 nil))
(defgcnsem-hand ds_max_src2_i32 32 "[AMDCI] DS_MAX_SRC2_I32: LDS/GDS 32-bit max with LDS second operand"
  (gcn-ds-atomic :max-i-src2 32 nil))
(defgcnsem-hand ds_min_src2_u32 32 "[AMDCI] DS_MIN_SRC2_U32: LDS/GDS 32-bit min with LDS second operand"
  (gcn-ds-atomic :min-u-src2 32 nil))
(defgcnsem-hand ds_max_src2_u32 32 "[AMDCI] DS_MAX_SRC2_U32: LDS/GDS 32-bit max with LDS second operand"
  (gcn-ds-atomic :max-u-src2 32 nil))
(defgcnsem-hand ds_and_src2_b32 32 "[AMDCI] DS_AND_SRC2_B32: LDS/GDS 32-bit and with LDS second operand"
  (gcn-ds-atomic :and-src2 32 nil))
(defgcnsem-hand ds_or_src2_b32 32 "[AMDCI] DS_OR_SRC2_B32: LDS/GDS 32-bit or with LDS second operand"
  (gcn-ds-atomic :or-src2 32 nil))
(defgcnsem-hand ds_xor_src2_b32 32 "[AMDCI] DS_XOR_SRC2_B32: LDS/GDS 32-bit xor with LDS second operand"
  (gcn-ds-atomic :xor-src2 32 nil))
(defgcnsem-hand ds_write_src2_b32 32 "[AMDCI] DS_WRITE_SRC2_B32: LDS/GDS 32-bit copy DS[A] = DS[B]"
  (gcn-ds-store :b32-src2 32 1))
(defgcnsem-hand ds_min_src2_f32 32 "[AMDCI] DS_MIN_SRC2_F32: LDS/GDS 32-bit min with LDS second operand"
  (gcn-ds-atomic :min-f-src2 32 nil))
(defgcnsem-hand ds_max_src2_f32 32 "[AMDCI] DS_MAX_SRC2_F32: LDS/GDS 32-bit max with LDS second operand"
  (gcn-ds-atomic :max-f-src2 32 nil))
(defgcnsem-hand ds_add_src2_u64 64 "[AMDCI] DS_ADD_SRC2_U64: LDS/GDS 64-bit add with LDS second operand"
  (gcn-ds-atomic :add-u-src2 64 nil))
(defgcnsem-hand ds_sub_src2_u64 64 "[AMDCI] DS_SUB_SRC2_U64: LDS/GDS 64-bit sub with LDS second operand"
  (gcn-ds-atomic :sub-u-src2 64 nil))
(defgcnsem-hand ds_rsub_src2_u64 64 "[AMDCI] DS_RSUB_SRC2_U64: LDS/GDS 64-bit rsub with LDS second operand"
  (gcn-ds-atomic :rsub-u-src2 64 nil))
(defgcnsem-hand ds_inc_src2_u64 64 "[AMDCI] DS_INC_SRC2_U64: LDS/GDS 64-bit inc with LDS second operand"
  (gcn-ds-atomic :inc-u-src2 64 nil))
(defgcnsem-hand ds_dec_src2_u64 64 "[AMDCI] DS_DEC_SRC2_U64: LDS/GDS 64-bit dec with LDS second operand"
  (gcn-ds-atomic :dec-u-src2 64 nil))
(defgcnsem-hand ds_min_src2_i64 64 "[AMDCI] DS_MIN_SRC2_I64: LDS/GDS 64-bit min with LDS second operand"
  (gcn-ds-atomic :min-i-src2 64 nil))
(defgcnsem-hand ds_max_src2_i64 64 "[AMDCI] DS_MAX_SRC2_I64: LDS/GDS 64-bit max with LDS second operand"
  (gcn-ds-atomic :max-i-src2 64 nil))
(defgcnsem-hand ds_min_src2_u64 64 "[AMDCI] DS_MIN_SRC2_U64: LDS/GDS 64-bit min with LDS second operand"
  (gcn-ds-atomic :min-u-src2 64 nil))
(defgcnsem-hand ds_max_src2_u64 64 "[AMDCI] DS_MAX_SRC2_U64: LDS/GDS 64-bit max with LDS second operand"
  (gcn-ds-atomic :max-u-src2 64 nil))
(defgcnsem-hand ds_and_src2_b64 64 "[AMDCI] DS_AND_SRC2_B64: LDS/GDS 64-bit and with LDS second operand"
  (gcn-ds-atomic :and-src2 64 nil))
(defgcnsem-hand ds_or_src2_b64 64 "[AMDCI] DS_OR_SRC2_B64: LDS/GDS 64-bit or with LDS second operand"
  (gcn-ds-atomic :or-src2 64 nil))
(defgcnsem-hand ds_xor_src2_b64 64 "[AMDCI] DS_XOR_SRC2_B64: LDS/GDS 64-bit xor with LDS second operand"
  (gcn-ds-atomic :xor-src2 64 nil))
(defgcnsem-hand ds_write_src2_b64 64 "[AMDCI] DS_WRITE_SRC2_B64: LDS/GDS 64-bit copy DS[A] = DS[B]"
  (gcn-ds-store :b64-src2 64 2))
(defgcnsem-hand ds_min_src2_f64 64 "[AMDCI] DS_MIN_SRC2_F64: LDS/GDS 64-bit min with LDS second operand"
  (gcn-ds-atomic :min-f-src2 64 nil))
(defgcnsem-hand ds_max_src2_f64 64 "[AMDCI] DS_MAX_SRC2_F64: LDS/GDS 64-bit max with LDS second operand"
  (gcn-ds-atomic :max-f-src2 64 nil))
(defgcnsem-hand ds_write_b96 96 "[AMDCI] DS_WRITE_B96: LDS store b96"
  (gcn-ds-store :b96 96 3 nil nil))
(defgcnsem-hand ds_write_b128 128 "[AMDCI] DS_WRITE_B128: LDS store b128"
  (gcn-ds-store :b128 128 4 nil nil))
(defgcnsem-hand ds_condxchg32_rtn_b128 128 "[AMDCI] DS_CONDXCHG32_RTN_B128: LDS conditional 128-bit write exchange with return"
  (gcn-ds-atomic :condxchg32 128 t))
(defgcnsem-hand ds_read_b96 96 "[AMDCI] DS_READ_B96: LDS load b96"
  (gcn-d (gcn-ds-load :b96 96 3 :none nil nil)))
(defgcnsem-hand ds_read_b128 128 "[AMDCI] DS_READ_B128: LDS load b128"
  (gcn-d (gcn-ds-load :b128 128 4 :none nil nil)))

;; ---- FLAT unified flat-address loads, stores and atomics (46 opcodes) ----
(defgcnsem-hand flat_load_ubyte 32 "[AMDCI] FLAT_LOAD_UBYTE: flat load ubyte"
  (gcn-d (gcn-mem-load :flat :raw 8 1 :zext nil)))
(defgcnsem-hand flat_load_sbyte 32 "[AMDCI] FLAT_LOAD_SBYTE: flat load sbyte"
  (gcn-d (gcn-mem-load :flat :raw 8 1 :sext nil)))
(defgcnsem-hand flat_load_ushort 32 "[AMDCI] FLAT_LOAD_USHORT: flat load ushort"
  (gcn-d (gcn-mem-load :flat :raw 16 1 :zext nil)))
(defgcnsem-hand flat_load_sshort 32 "[AMDCI] FLAT_LOAD_SSHORT: flat load sshort"
  (gcn-d (gcn-mem-load :flat :raw 16 1 :sext nil)))
(defgcnsem-hand flat_load_dword 32 "[AMDCI] FLAT_LOAD_DWORD: flat load dword"
  (gcn-d (gcn-mem-load :flat :raw 32 1 :none nil)))
(defgcnsem-hand flat_load_dwordx2 64 "[AMDCI] FLAT_LOAD_DWORDX2: flat load dwordx2"
  (gcn-d (gcn-mem-load :flat :raw 64 2 :none nil)))
(defgcnsem-hand flat_load_dwordx4 128 "[AMDCI] FLAT_LOAD_DWORDX4: flat load dwordx4"
  (gcn-d (gcn-mem-load :flat :raw 128 4 :none nil)))
(defgcnsem-hand flat_load_dwordx3 96 "[AMDCI] FLAT_LOAD_DWORDX3: flat load dwordx3"
  (gcn-d (gcn-mem-load :flat :raw 96 3 :none nil)))
(defgcnsem-hand flat_store_byte 8 "[AMDCI] FLAT_STORE_BYTE: flat store byte"
  (gcn-mem-store :flat :raw 8 1 nil))
(defgcnsem-hand flat_store_short 16 "[AMDCI] FLAT_STORE_SHORT: flat store short"
  (gcn-mem-store :flat :raw 16 1 nil))
(defgcnsem-hand flat_store_dword 32 "[AMDCI] FLAT_STORE_DWORD: flat store dword"
  (gcn-mem-store :flat :raw 32 1 nil))
(defgcnsem-hand flat_store_dwordx2 64 "[AMDCI] FLAT_STORE_DWORDX2: flat store dwordx2"
  (gcn-mem-store :flat :raw 64 2 nil))
(defgcnsem-hand flat_store_dwordx4 128 "[AMDCI] FLAT_STORE_DWORDX4: flat store dwordx4"
  (gcn-mem-store :flat :raw 128 4 nil))
(defgcnsem-hand flat_store_dwordx3 96 "[AMDCI] FLAT_STORE_DWORDX3: flat store dwordx3"
  (gcn-mem-store :flat :raw 96 3 nil))
(defgcnsem-hand flat_atomic_swap 32 "[AMDCI] FLAT_ATOMIC_SWAP: flat 32-bit atomic swap"
  (gcn-d (gcn-mem-atomic :flat :swap 32 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand flat_atomic_cmpswap 32 "[AMDCI] FLAT_ATOMIC_CMPSWAP: flat 32-bit atomic cmpswap"
  (gcn-d (gcn-mem-atomic :flat :cmpswap 32 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand flat_atomic_add 32 "[AMDCI] FLAT_ATOMIC_ADD: flat 32-bit atomic add"
  (gcn-d (gcn-mem-atomic :flat :add 32 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand flat_atomic_sub 32 "[AMDCI] FLAT_ATOMIC_SUB: flat 32-bit atomic sub"
  (gcn-d (gcn-mem-atomic :flat :sub 32 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand flat_atomic_smin 32 "[AMDCI] FLAT_ATOMIC_SMIN: flat 32-bit atomic smin"
  (gcn-d (gcn-mem-atomic :flat :smin 32 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand flat_atomic_umin 32 "[AMDCI] FLAT_ATOMIC_UMIN: flat 32-bit atomic umin"
  (gcn-d (gcn-mem-atomic :flat :umin 32 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand flat_atomic_smax 32 "[AMDCI] FLAT_ATOMIC_SMAX: flat 32-bit atomic smax"
  (gcn-d (gcn-mem-atomic :flat :smax 32 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand flat_atomic_umax 32 "[AMDCI] FLAT_ATOMIC_UMAX: flat 32-bit atomic umax"
  (gcn-d (gcn-mem-atomic :flat :umax 32 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand flat_atomic_and 32 "[AMDCI] FLAT_ATOMIC_AND: flat 32-bit atomic and"
  (gcn-d (gcn-mem-atomic :flat :and 32 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand flat_atomic_or 32 "[AMDCI] FLAT_ATOMIC_OR: flat 32-bit atomic or"
  (gcn-d (gcn-mem-atomic :flat :or 32 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand flat_atomic_xor 32 "[AMDCI] FLAT_ATOMIC_XOR: flat 32-bit atomic xor"
  (gcn-d (gcn-mem-atomic :flat :xor 32 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand flat_atomic_inc 32 "[AMDCI] FLAT_ATOMIC_INC: flat 32-bit atomic inc"
  (gcn-d (gcn-mem-atomic :flat :inc 32 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand flat_atomic_dec 32 "[AMDCI] FLAT_ATOMIC_DEC: flat 32-bit atomic dec"
  (gcn-d (gcn-mem-atomic :flat :dec 32 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand flat_atomic_fcmpswap 32 "[AMDCI] FLAT_ATOMIC_FCMPSWAP: flat 32-bit atomic fcmpswap"
  (gcn-d (gcn-mem-atomic :flat :fcmpswap 32 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand flat_atomic_fmin 32 "[AMDCI] FLAT_ATOMIC_FMIN: flat 32-bit atomic fmin"
  (gcn-d (gcn-mem-atomic :flat :fmin 32 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand flat_atomic_fmax 32 "[AMDCI] FLAT_ATOMIC_FMAX: flat 32-bit atomic fmax"
  (gcn-d (gcn-mem-atomic :flat :fmax 32 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand flat_atomic_swap_x2 64 "[AMDCI] FLAT_ATOMIC_SWAP_X2: flat 64-bit atomic swap"
  (gcn-d (gcn-mem-atomic :flat :swap 64 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand flat_atomic_cmpswap_x2 64 "[AMDCI] FLAT_ATOMIC_CMPSWAP_X2: flat 64-bit atomic cmpswap"
  (gcn-d (gcn-mem-atomic :flat :cmpswap 64 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand flat_atomic_add_x2 64 "[AMDCI] FLAT_ATOMIC_ADD_X2: flat 64-bit atomic add"
  (gcn-d (gcn-mem-atomic :flat :add 64 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand flat_atomic_sub_x2 64 "[AMDCI] FLAT_ATOMIC_SUB_X2: flat 64-bit atomic sub"
  (gcn-d (gcn-mem-atomic :flat :sub 64 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand flat_atomic_smin_x2 64 "[AMDCI] FLAT_ATOMIC_SMIN_X2: flat 64-bit atomic smin"
  (gcn-d (gcn-mem-atomic :flat :smin 64 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand flat_atomic_umin_x2 64 "[AMDCI] FLAT_ATOMIC_UMIN_X2: flat 64-bit atomic umin"
  (gcn-d (gcn-mem-atomic :flat :umin 64 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand flat_atomic_smax_x2 64 "[AMDCI] FLAT_ATOMIC_SMAX_X2: flat 64-bit atomic smax"
  (gcn-d (gcn-mem-atomic :flat :smax 64 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand flat_atomic_umax_x2 64 "[AMDCI] FLAT_ATOMIC_UMAX_X2: flat 64-bit atomic umax"
  (gcn-d (gcn-mem-atomic :flat :umax 64 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand flat_atomic_and_x2 64 "[AMDCI] FLAT_ATOMIC_AND_X2: flat 64-bit atomic and"
  (gcn-d (gcn-mem-atomic :flat :and 64 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand flat_atomic_or_x2 64 "[AMDCI] FLAT_ATOMIC_OR_X2: flat 64-bit atomic or"
  (gcn-d (gcn-mem-atomic :flat :or 64 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand flat_atomic_xor_x2 64 "[AMDCI] FLAT_ATOMIC_XOR_X2: flat 64-bit atomic xor"
  (gcn-d (gcn-mem-atomic :flat :xor 64 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand flat_atomic_inc_x2 64 "[AMDCI] FLAT_ATOMIC_INC_X2: flat 64-bit atomic inc"
  (gcn-d (gcn-mem-atomic :flat :inc 64 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand flat_atomic_dec_x2 64 "[AMDCI] FLAT_ATOMIC_DEC_X2: flat 64-bit atomic dec"
  (gcn-d (gcn-mem-atomic :flat :dec 64 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand flat_atomic_fcmpswap_x2 64 "[AMDCI] FLAT_ATOMIC_FCMPSWAP_X2: flat 64-bit atomic fcmpswap"
  (gcn-d (gcn-mem-atomic :flat :fcmpswap 64 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand flat_atomic_fmin_x2 64 "[AMDCI] FLAT_ATOMIC_FMIN_X2: flat 64-bit atomic fmin"
  (gcn-d (gcn-mem-atomic :flat :fmin 64 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand flat_atomic_fmax_x2 64 "[AMDCI] FLAT_ATOMIC_FMAX_X2: flat 64-bit atomic fmax"
  (gcn-d (gcn-mem-atomic :flat :fmax 64 (gcn-s 0) (gcn-s 1))))

;; ---- MUBUF untyped buffer loads, stores, atomics and cache control (56 opcodes) ----
(defgcnsem-hand buffer_load_format_x 32 "[AMDCI] BUFFER_LOAD_FORMAT_X: formatted mubuf load (x)"
  (gcn-d (gcn-mem-load :buffer :format 32 1 :none nil)))
(defgcnsem-hand buffer_load_format_xy 64 "[AMDCI] BUFFER_LOAD_FORMAT_XY: formatted mubuf load (xy)"
  (gcn-d (gcn-mem-load :buffer :format 64 2 :none nil)))
(defgcnsem-hand buffer_load_format_xyz 96 "[AMDCI] BUFFER_LOAD_FORMAT_XYZ: formatted mubuf load (xyz)"
  (gcn-d (gcn-mem-load :buffer :format 96 3 :none nil)))
(defgcnsem-hand buffer_load_format_xyzw 128 "[AMDCI] BUFFER_LOAD_FORMAT_XYZW: formatted mubuf load (xyzw)"
  (gcn-d (gcn-mem-load :buffer :format 128 4 :none nil)))
(defgcnsem-hand buffer_store_format_x 32 "[AMDCI] BUFFER_STORE_FORMAT_X: formatted mubuf store (x)"
  (gcn-mem-store :buffer :format 32 1 nil))
(defgcnsem-hand buffer_store_format_xy 64 "[AMDCI] BUFFER_STORE_FORMAT_XY: formatted mubuf store (xy)"
  (gcn-mem-store :buffer :format 64 2 nil))
(defgcnsem-hand buffer_store_format_xyz 96 "[AMDCI] BUFFER_STORE_FORMAT_XYZ: formatted mubuf store (xyz)"
  (gcn-mem-store :buffer :format 96 3 nil))
(defgcnsem-hand buffer_store_format_xyzw 128 "[AMDCI] BUFFER_STORE_FORMAT_XYZW: formatted mubuf store (xyzw)"
  (gcn-mem-store :buffer :format 128 4 nil))
(defgcnsem-hand buffer_load_ubyte 32 "[AMDCI] BUFFER_LOAD_UBYTE: mubuf load ubyte"
  (gcn-d (gcn-mem-load :buffer :raw 8 1 :zext nil)))
(defgcnsem-hand buffer_load_sbyte 32 "[AMDCI] BUFFER_LOAD_SBYTE: mubuf load sbyte"
  (gcn-d (gcn-mem-load :buffer :raw 8 1 :sext nil)))
(defgcnsem-hand buffer_load_ushort 32 "[AMDCI] BUFFER_LOAD_USHORT: mubuf load ushort"
  (gcn-d (gcn-mem-load :buffer :raw 16 1 :zext nil)))
(defgcnsem-hand buffer_load_sshort 32 "[AMDCI] BUFFER_LOAD_SSHORT: mubuf load sshort"
  (gcn-d (gcn-mem-load :buffer :raw 16 1 :sext nil)))
(defgcnsem-hand buffer_load_dword 32 "[AMDCI] BUFFER_LOAD_DWORD: mubuf load dword"
  (gcn-d (gcn-mem-load :buffer :raw 32 1 :none nil)))
(defgcnsem-hand buffer_load_dwordx2 64 "[AMDCI] BUFFER_LOAD_DWORDX2: mubuf load dwordx2"
  (gcn-d (gcn-mem-load :buffer :raw 64 2 :none nil)))
(defgcnsem-hand buffer_load_dwordx4 128 "[AMDCI] BUFFER_LOAD_DWORDX4: mubuf load dwordx4"
  (gcn-d (gcn-mem-load :buffer :raw 128 4 :none nil)))
(defgcnsem-hand buffer_load_dwordx3 96 "[AMDCI] BUFFER_LOAD_DWORDX3: mubuf load dwordx3"
  (gcn-d (gcn-mem-load :buffer :raw 96 3 :none nil)))
(defgcnsem-hand buffer_store_byte 8 "[AMDCI] BUFFER_STORE_BYTE: mubuf store byte"
  (gcn-mem-store :buffer :raw 8 1 nil))
(defgcnsem-hand buffer_store_short 16 "[AMDCI] BUFFER_STORE_SHORT: mubuf store short"
  (gcn-mem-store :buffer :raw 16 1 nil))
(defgcnsem-hand buffer_store_dword 32 "[AMDCI] BUFFER_STORE_DWORD: mubuf store dword"
  (gcn-mem-store :buffer :raw 32 1 nil))
(defgcnsem-hand buffer_store_dwordx2 64 "[AMDCI] BUFFER_STORE_DWORDX2: mubuf store dwordx2"
  (gcn-mem-store :buffer :raw 64 2 nil))
(defgcnsem-hand buffer_store_dwordx4 128 "[AMDCI] BUFFER_STORE_DWORDX4: mubuf store dwordx4"
  (gcn-mem-store :buffer :raw 128 4 nil))
(defgcnsem-hand buffer_store_dwordx3 96 "[AMDCI] BUFFER_STORE_DWORDX3: mubuf store dwordx3"
  (gcn-mem-store :buffer :raw 96 3 nil))
(defgcnsem-hand buffer_atomic_swap 32 "[AMDCI] BUFFER_ATOMIC_SWAP: mubuf 32-bit atomic swap"
  (gcn-d (gcn-mem-atomic :buffer :swap 32 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand buffer_atomic_cmpswap 32 "[AMDCI] BUFFER_ATOMIC_CMPSWAP: mubuf 32-bit atomic cmpswap"
  (gcn-d (gcn-mem-atomic :buffer :cmpswap 32 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand buffer_atomic_add 32 "[AMDCI] BUFFER_ATOMIC_ADD: mubuf 32-bit atomic add"
  (gcn-d (gcn-mem-atomic :buffer :add 32 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand buffer_atomic_sub 32 "[AMDCI] BUFFER_ATOMIC_SUB: mubuf 32-bit atomic sub"
  (gcn-d (gcn-mem-atomic :buffer :sub 32 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand buffer_atomic_smin 32 "[AMDCI] BUFFER_ATOMIC_SMIN: mubuf 32-bit atomic smin"
  (gcn-d (gcn-mem-atomic :buffer :smin 32 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand buffer_atomic_umin 32 "[AMDCI] BUFFER_ATOMIC_UMIN: mubuf 32-bit atomic umin"
  (gcn-d (gcn-mem-atomic :buffer :umin 32 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand buffer_atomic_smax 32 "[AMDCI] BUFFER_ATOMIC_SMAX: mubuf 32-bit atomic smax"
  (gcn-d (gcn-mem-atomic :buffer :smax 32 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand buffer_atomic_umax 32 "[AMDCI] BUFFER_ATOMIC_UMAX: mubuf 32-bit atomic umax"
  (gcn-d (gcn-mem-atomic :buffer :umax 32 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand buffer_atomic_and 32 "[AMDCI] BUFFER_ATOMIC_AND: mubuf 32-bit atomic and"
  (gcn-d (gcn-mem-atomic :buffer :and 32 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand buffer_atomic_or 32 "[AMDCI] BUFFER_ATOMIC_OR: mubuf 32-bit atomic or"
  (gcn-d (gcn-mem-atomic :buffer :or 32 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand buffer_atomic_xor 32 "[AMDCI] BUFFER_ATOMIC_XOR: mubuf 32-bit atomic xor"
  (gcn-d (gcn-mem-atomic :buffer :xor 32 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand buffer_atomic_inc 32 "[AMDCI] BUFFER_ATOMIC_INC: mubuf 32-bit atomic inc"
  (gcn-d (gcn-mem-atomic :buffer :inc 32 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand buffer_atomic_dec 32 "[AMDCI] BUFFER_ATOMIC_DEC: mubuf 32-bit atomic dec"
  (gcn-d (gcn-mem-atomic :buffer :dec 32 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand buffer_atomic_fcmpswap 32 "[AMDCI] BUFFER_ATOMIC_FCMPSWAP: mubuf 32-bit atomic fcmpswap"
  (gcn-d (gcn-mem-atomic :buffer :fcmpswap 32 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand buffer_atomic_fmin 32 "[AMDCI] BUFFER_ATOMIC_FMIN: mubuf 32-bit atomic fmin"
  (gcn-d (gcn-mem-atomic :buffer :fmin 32 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand buffer_atomic_fmax 32 "[AMDCI] BUFFER_ATOMIC_FMAX: mubuf 32-bit atomic fmax"
  (gcn-d (gcn-mem-atomic :buffer :fmax 32 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand buffer_atomic_swap_x2 64 "[AMDCI] BUFFER_ATOMIC_SWAP_X2: mubuf 64-bit atomic swap"
  (gcn-d (gcn-mem-atomic :buffer :swap 64 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand buffer_atomic_cmpswap_x2 64 "[AMDCI] BUFFER_ATOMIC_CMPSWAP_X2: mubuf 64-bit atomic cmpswap"
  (gcn-d (gcn-mem-atomic :buffer :cmpswap 64 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand buffer_atomic_add_x2 64 "[AMDCI] BUFFER_ATOMIC_ADD_X2: mubuf 64-bit atomic add"
  (gcn-d (gcn-mem-atomic :buffer :add 64 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand buffer_atomic_sub_x2 64 "[AMDCI] BUFFER_ATOMIC_SUB_X2: mubuf 64-bit atomic sub"
  (gcn-d (gcn-mem-atomic :buffer :sub 64 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand buffer_atomic_smin_x2 64 "[AMDCI] BUFFER_ATOMIC_SMIN_X2: mubuf 64-bit atomic smin"
  (gcn-d (gcn-mem-atomic :buffer :smin 64 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand buffer_atomic_umin_x2 64 "[AMDCI] BUFFER_ATOMIC_UMIN_X2: mubuf 64-bit atomic umin"
  (gcn-d (gcn-mem-atomic :buffer :umin 64 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand buffer_atomic_smax_x2 64 "[AMDCI] BUFFER_ATOMIC_SMAX_X2: mubuf 64-bit atomic smax"
  (gcn-d (gcn-mem-atomic :buffer :smax 64 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand buffer_atomic_umax_x2 64 "[AMDCI] BUFFER_ATOMIC_UMAX_X2: mubuf 64-bit atomic umax"
  (gcn-d (gcn-mem-atomic :buffer :umax 64 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand buffer_atomic_and_x2 64 "[AMDCI] BUFFER_ATOMIC_AND_X2: mubuf 64-bit atomic and"
  (gcn-d (gcn-mem-atomic :buffer :and 64 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand buffer_atomic_or_x2 64 "[AMDCI] BUFFER_ATOMIC_OR_X2: mubuf 64-bit atomic or"
  (gcn-d (gcn-mem-atomic :buffer :or 64 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand buffer_atomic_xor_x2 64 "[AMDCI] BUFFER_ATOMIC_XOR_X2: mubuf 64-bit atomic xor"
  (gcn-d (gcn-mem-atomic :buffer :xor 64 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand buffer_atomic_inc_x2 64 "[AMDCI] BUFFER_ATOMIC_INC_X2: mubuf 64-bit atomic inc"
  (gcn-d (gcn-mem-atomic :buffer :inc 64 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand buffer_atomic_dec_x2 64 "[AMDCI] BUFFER_ATOMIC_DEC_X2: mubuf 64-bit atomic dec"
  (gcn-d (gcn-mem-atomic :buffer :dec 64 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand buffer_atomic_fcmpswap_x2 64 "[AMDCI] BUFFER_ATOMIC_FCMPSWAP_X2: mubuf 64-bit atomic fcmpswap"
  (gcn-d (gcn-mem-atomic :buffer :fcmpswap 64 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand buffer_atomic_fmin_x2 64 "[AMDCI] BUFFER_ATOMIC_FMIN_X2: mubuf 64-bit atomic fmin"
  (gcn-d (gcn-mem-atomic :buffer :fmin 64 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand buffer_atomic_fmax_x2 64 "[AMDCI] BUFFER_ATOMIC_FMAX_X2: mubuf 64-bit atomic fmax"
  (gcn-d (gcn-mem-atomic :buffer :fmax 64 (gcn-s 0) (gcn-s 1))))
(defgcnsem-hand buffer_wbinvl1_vol 32 "[AMDCI] BUFFER_WBINVL1_VOL: write back and invalidate volatile lines in L1 vector cache"
  (gcn-sys :wbinvl1-vol 0))
(defgcnsem-hand buffer_wbinvl1 32 "[AMDCI] BUFFER_WBINVL1: write back and invalidate L1 vector data cache"
  (gcn-sys :wbinvl1 0))

;; ---- MTBUF typed buffer loads and stores (8 opcodes) ----
(defgcnsem-hand tbuffer_load_format_x 32 "[AMDCI] TBUFFER_LOAD_FORMAT_X: formatted mtbuf load (x)"
  (gcn-d (gcn-mem-load :tbuffer :format 32 1 :none nil)))
(defgcnsem-hand tbuffer_load_format_xy 64 "[AMDCI] TBUFFER_LOAD_FORMAT_XY: formatted mtbuf load (xy)"
  (gcn-d (gcn-mem-load :tbuffer :format 64 2 :none nil)))
(defgcnsem-hand tbuffer_load_format_xyz 96 "[AMDCI] TBUFFER_LOAD_FORMAT_XYZ: formatted mtbuf load (xyz)"
  (gcn-d (gcn-mem-load :tbuffer :format 96 3 :none nil)))
(defgcnsem-hand tbuffer_load_format_xyzw 128 "[AMDCI] TBUFFER_LOAD_FORMAT_XYZW: formatted mtbuf load (xyzw)"
  (gcn-d (gcn-mem-load :tbuffer :format 128 4 :none nil)))
(defgcnsem-hand tbuffer_store_format_x 32 "[AMDCI] TBUFFER_STORE_FORMAT_X: formatted mtbuf store (x)"
  (gcn-mem-store :tbuffer :format 32 1 nil))
(defgcnsem-hand tbuffer_store_format_xy 64 "[AMDCI] TBUFFER_STORE_FORMAT_XY: formatted mtbuf store (xy)"
  (gcn-mem-store :tbuffer :format 64 2 nil))
(defgcnsem-hand tbuffer_store_format_xyz 96 "[AMDCI] TBUFFER_STORE_FORMAT_XYZ: formatted mtbuf store (xyz)"
  (gcn-mem-store :tbuffer :format 96 3 nil))
(defgcnsem-hand tbuffer_store_format_xyzw 128 "[AMDCI] TBUFFER_STORE_FORMAT_XYZW: formatted mtbuf store (xyzw)"
  (gcn-mem-store :tbuffer :format 128 4 nil))

;; ---- MIMG image loads, stores, atomics, samples and queries (92 opcodes) ----
(defgcnsem-hand image_load 128 "[AMDCI] IMAGE_LOAD: image load (base)"
  (gcn-d (gcn-img-op :load '(:none))))
(defgcnsem-hand image_load_mip 128 "[AMDCI] IMAGE_LOAD_MIP: image load (mip)"
  (gcn-d (gcn-img-op :load '(:mip))))
(defgcnsem-hand image_load_pck 128 "[AMDCI] IMAGE_LOAD_PCK: image load (pck)"
  (gcn-d (gcn-img-op :load '(:pck))))
(defgcnsem-hand image_load_pck_sgn 128 "[AMDCI] IMAGE_LOAD_PCK_SGN: image load (pck_sgn)"
  (gcn-d (gcn-img-op :load '(:pck :sgn))))
(defgcnsem-hand image_load_mip_pck 128 "[AMDCI] IMAGE_LOAD_MIP_PCK: image load (mip_pck)"
  (gcn-d (gcn-img-op :load '(:mip :pck))))
(defgcnsem-hand image_load_mip_pck_sgn 128 "[AMDCI] IMAGE_LOAD_MIP_PCK_SGN: image load (mip_pck_sgn)"
  (gcn-d (gcn-img-op :load '(:mip :pck :sgn))))
(defgcnsem-hand image_store 128 "[AMDCI] IMAGE_STORE: image store (base)"
  (gcn-img-op :store '(:none)))
(defgcnsem-hand image_store_mip 128 "[AMDCI] IMAGE_STORE_MIP: image store (mip)"
  (gcn-img-op :store '(:mip)))
(defgcnsem-hand image_store_pck 128 "[AMDCI] IMAGE_STORE_PCK: image store (pck)"
  (gcn-img-op :store '(:pck)))
(defgcnsem-hand image_store_mip_pck 128 "[AMDCI] IMAGE_STORE_MIP_PCK: image store (mip_pck)"
  (gcn-img-op :store '(:mip :pck)))
(defgcnsem-hand image_get_resinfo 128 "[AMDCI] IMAGE_GET_RESINFO: image get-resinfo"
  (gcn-d (gcn-img-op :get-resinfo :none)))
(defgcnsem-hand image_atomic_swap 32 "[AMDCI] IMAGE_ATOMIC_SWAP: image atomic swap"
  (gcn-d (gcn-img-op :atomic :swap)))
(defgcnsem-hand image_atomic_cmpswap 32 "[AMDCI] IMAGE_ATOMIC_CMPSWAP: image atomic cmpswap"
  (gcn-d (gcn-img-op :atomic :cmpswap)))
(defgcnsem-hand image_atomic_add 32 "[AMDCI] IMAGE_ATOMIC_ADD: image atomic add"
  (gcn-d (gcn-img-op :atomic :add)))
(defgcnsem-hand image_atomic_sub 32 "[AMDCI] IMAGE_ATOMIC_SUB: image atomic sub"
  (gcn-d (gcn-img-op :atomic :sub)))
(defgcnsem-hand image_atomic_smin 32 "[AMDCI] IMAGE_ATOMIC_SMIN: image atomic smin"
  (gcn-d (gcn-img-op :atomic :smin)))
(defgcnsem-hand image_atomic_umin 32 "[AMDCI] IMAGE_ATOMIC_UMIN: image atomic umin"
  (gcn-d (gcn-img-op :atomic :umin)))
(defgcnsem-hand image_atomic_smax 32 "[AMDCI] IMAGE_ATOMIC_SMAX: image atomic smax"
  (gcn-d (gcn-img-op :atomic :smax)))
(defgcnsem-hand image_atomic_umax 32 "[AMDCI] IMAGE_ATOMIC_UMAX: image atomic umax"
  (gcn-d (gcn-img-op :atomic :umax)))
(defgcnsem-hand image_atomic_and 32 "[AMDCI] IMAGE_ATOMIC_AND: image atomic and"
  (gcn-d (gcn-img-op :atomic :and)))
(defgcnsem-hand image_atomic_or 32 "[AMDCI] IMAGE_ATOMIC_OR: image atomic or"
  (gcn-d (gcn-img-op :atomic :or)))
(defgcnsem-hand image_atomic_xor 32 "[AMDCI] IMAGE_ATOMIC_XOR: image atomic xor"
  (gcn-d (gcn-img-op :atomic :xor)))
(defgcnsem-hand image_atomic_inc 32 "[AMDCI] IMAGE_ATOMIC_INC: image atomic inc"
  (gcn-d (gcn-img-op :atomic :inc)))
(defgcnsem-hand image_atomic_dec 32 "[AMDCI] IMAGE_ATOMIC_DEC: image atomic dec"
  (gcn-d (gcn-img-op :atomic :dec)))
(defgcnsem-hand image_atomic_fcmpswap 32 "[AMDCI] IMAGE_ATOMIC_FCMPSWAP: image atomic fcmpswap"
  (gcn-d (gcn-img-op :atomic :fcmpswap)))
(defgcnsem-hand image_atomic_fmin 32 "[AMDCI] IMAGE_ATOMIC_FMIN: image atomic fmin"
  (gcn-d (gcn-img-op :atomic :fmin)))
(defgcnsem-hand image_atomic_fmax 32 "[AMDCI] IMAGE_ATOMIC_FMAX: image atomic fmax"
  (gcn-d (gcn-img-op :atomic :fmax)))
(defgcnsem-hand image_sample 128 "[AMDCI] IMAGE_SAMPLE: image sample (base)"
  (gcn-d (gcn-img-op :sample '(:none))))
(defgcnsem-hand image_sample_cl 128 "[AMDCI] IMAGE_SAMPLE_CL: image sample (cl)"
  (gcn-d (gcn-img-op :sample '(:cl))))
(defgcnsem-hand image_sample_d 128 "[AMDCI] IMAGE_SAMPLE_D: image sample (d)"
  (gcn-d (gcn-img-op :sample '(:d))))
(defgcnsem-hand image_sample_d_cl 128 "[AMDCI] IMAGE_SAMPLE_D_CL: image sample (d_cl)"
  (gcn-d (gcn-img-op :sample '(:d :cl))))
(defgcnsem-hand image_sample_l 128 "[AMDCI] IMAGE_SAMPLE_L: image sample (l)"
  (gcn-d (gcn-img-op :sample '(:l))))
(defgcnsem-hand image_sample_b 128 "[AMDCI] IMAGE_SAMPLE_B: image sample (b)"
  (gcn-d (gcn-img-op :sample '(:b))))
(defgcnsem-hand image_sample_b_cl 128 "[AMDCI] IMAGE_SAMPLE_B_CL: image sample (b_cl)"
  (gcn-d (gcn-img-op :sample '(:b :cl))))
(defgcnsem-hand image_sample_lz 128 "[AMDCI] IMAGE_SAMPLE_LZ: image sample (lz)"
  (gcn-d (gcn-img-op :sample '(:lz))))
(defgcnsem-hand image_sample_c 128 "[AMDCI] IMAGE_SAMPLE_C: image sample (c)"
  (gcn-d (gcn-img-op :sample '(:c))))
(defgcnsem-hand image_sample_c_cl 128 "[AMDCI] IMAGE_SAMPLE_C_CL: image sample (c_cl)"
  (gcn-d (gcn-img-op :sample '(:c :cl))))
(defgcnsem-hand image_sample_c_d 128 "[AMDCI] IMAGE_SAMPLE_C_D: image sample (c_d)"
  (gcn-d (gcn-img-op :sample '(:c :d))))
(defgcnsem-hand image_sample_c_d_cl 128 "[AMDCI] IMAGE_SAMPLE_C_D_CL: image sample (c_d_cl)"
  (gcn-d (gcn-img-op :sample '(:c :d :cl))))
(defgcnsem-hand image_sample_c_l 128 "[AMDCI] IMAGE_SAMPLE_C_L: image sample (c_l)"
  (gcn-d (gcn-img-op :sample '(:c :l))))
(defgcnsem-hand image_sample_c_b 128 "[AMDCI] IMAGE_SAMPLE_C_B: image sample (c_b)"
  (gcn-d (gcn-img-op :sample '(:c :b))))
(defgcnsem-hand image_sample_c_b_cl 128 "[AMDCI] IMAGE_SAMPLE_C_B_CL: image sample (c_b_cl)"
  (gcn-d (gcn-img-op :sample '(:c :b :cl))))
(defgcnsem-hand image_sample_c_lz 128 "[AMDCI] IMAGE_SAMPLE_C_LZ: image sample (c_lz)"
  (gcn-d (gcn-img-op :sample '(:c :lz))))
(defgcnsem-hand image_sample_o 128 "[AMDCI] IMAGE_SAMPLE_O: image sample (o)"
  (gcn-d (gcn-img-op :sample '(:o))))
(defgcnsem-hand image_sample_cl_o 128 "[AMDCI] IMAGE_SAMPLE_CL_O: image sample (cl_o)"
  (gcn-d (gcn-img-op :sample '(:cl :o))))
(defgcnsem-hand image_sample_d_o 128 "[AMDCI] IMAGE_SAMPLE_D_O: image sample (d_o)"
  (gcn-d (gcn-img-op :sample '(:d :o))))
(defgcnsem-hand image_sample_d_cl_o 128 "[AMDCI] IMAGE_SAMPLE_D_CL_O: image sample (d_cl_o)"
  (gcn-d (gcn-img-op :sample '(:d :cl :o))))
(defgcnsem-hand image_sample_l_o 128 "[AMDCI] IMAGE_SAMPLE_L_O: image sample (l_o)"
  (gcn-d (gcn-img-op :sample '(:l :o))))
(defgcnsem-hand image_sample_b_o 128 "[AMDCI] IMAGE_SAMPLE_B_O: image sample (b_o)"
  (gcn-d (gcn-img-op :sample '(:b :o))))
(defgcnsem-hand image_sample_b_cl_o 128 "[AMDCI] IMAGE_SAMPLE_B_CL_O: image sample (b_cl_o)"
  (gcn-d (gcn-img-op :sample '(:b :cl :o))))
(defgcnsem-hand image_sample_lz_o 128 "[AMDCI] IMAGE_SAMPLE_LZ_O: image sample (lz_o)"
  (gcn-d (gcn-img-op :sample '(:lz :o))))
(defgcnsem-hand image_sample_c_o 128 "[AMDCI] IMAGE_SAMPLE_C_O: image sample (c_o)"
  (gcn-d (gcn-img-op :sample '(:c :o))))
(defgcnsem-hand image_sample_c_cl_o 128 "[AMDCI] IMAGE_SAMPLE_C_CL_O: image sample (c_cl_o)"
  (gcn-d (gcn-img-op :sample '(:c :cl :o))))
(defgcnsem-hand image_sample_c_d_o 128 "[AMDCI] IMAGE_SAMPLE_C_D_O: image sample (c_d_o)"
  (gcn-d (gcn-img-op :sample '(:c :d :o))))
(defgcnsem-hand image_sample_c_d_cl_o 128 "[AMDCI] IMAGE_SAMPLE_C_D_CL_O: image sample (c_d_cl_o)"
  (gcn-d (gcn-img-op :sample '(:c :d :cl :o))))
(defgcnsem-hand image_sample_c_l_o 128 "[AMDCI] IMAGE_SAMPLE_C_L_O: image sample (c_l_o)"
  (gcn-d (gcn-img-op :sample '(:c :l :o))))
(defgcnsem-hand image_sample_c_b_o 128 "[AMDCI] IMAGE_SAMPLE_C_B_O: image sample (c_b_o)"
  (gcn-d (gcn-img-op :sample '(:c :b :o))))
(defgcnsem-hand image_sample_c_b_cl_o 128 "[AMDCI] IMAGE_SAMPLE_C_B_CL_O: image sample (c_b_cl_o)"
  (gcn-d (gcn-img-op :sample '(:c :b :cl :o))))
(defgcnsem-hand image_sample_c_lz_o 128 "[AMDCI] IMAGE_SAMPLE_C_LZ_O: image sample (c_lz_o)"
  (gcn-d (gcn-img-op :sample '(:c :lz :o))))
(defgcnsem-hand image_gather4 128 "[AMDCI] IMAGE_GATHER4: image gather4 (base)"
  (gcn-d (gcn-img-op :gather4 '(:none))))
(defgcnsem-hand image_gather4_cl 128 "[AMDCI] IMAGE_GATHER4_CL: image gather4 (cl)"
  (gcn-d (gcn-img-op :gather4 '(:cl))))
(defgcnsem-hand image_gather4_l 128 "[AMDCI] IMAGE_GATHER4_L: image gather4 (l)"
  (gcn-d (gcn-img-op :gather4 '(:l))))
(defgcnsem-hand image_gather4_b 128 "[AMDCI] IMAGE_GATHER4_B: image gather4 (b)"
  (gcn-d (gcn-img-op :gather4 '(:b))))
(defgcnsem-hand image_gather4_b_cl 128 "[AMDCI] IMAGE_GATHER4_B_CL: image gather4 (b_cl)"
  (gcn-d (gcn-img-op :gather4 '(:b :cl))))
(defgcnsem-hand image_gather4_lz 128 "[AMDCI] IMAGE_GATHER4_LZ: image gather4 (lz)"
  (gcn-d (gcn-img-op :gather4 '(:lz))))
(defgcnsem-hand image_gather4_c 128 "[AMDCI] IMAGE_GATHER4_C: image gather4 (c)"
  (gcn-d (gcn-img-op :gather4 '(:c))))
(defgcnsem-hand image_gather4_c_cl 128 "[AMDCI] IMAGE_GATHER4_C_CL: image gather4 (c_cl)"
  (gcn-d (gcn-img-op :gather4 '(:c :cl))))
(defgcnsem-hand image_gather4_c_l 128 "[AMDCI] IMAGE_GATHER4_C_L: image gather4 (c_l)"
  (gcn-d (gcn-img-op :gather4 '(:c :l))))
(defgcnsem-hand image_gather4_c_b 128 "[AMDCI] IMAGE_GATHER4_C_B: image gather4 (c_b)"
  (gcn-d (gcn-img-op :gather4 '(:c :b))))
(defgcnsem-hand image_gather4_c_b_cl 128 "[AMDCI] IMAGE_GATHER4_C_B_CL: image gather4 (c_b_cl)"
  (gcn-d (gcn-img-op :gather4 '(:c :b :cl))))
(defgcnsem-hand image_gather4_c_lz 128 "[AMDCI] IMAGE_GATHER4_C_LZ: image gather4 (c_lz)"
  (gcn-d (gcn-img-op :gather4 '(:c :lz))))
(defgcnsem-hand image_gather4_o 128 "[AMDCI] IMAGE_GATHER4_O: image gather4 (o)"
  (gcn-d (gcn-img-op :gather4 '(:o))))
(defgcnsem-hand image_gather4_cl_o 128 "[AMDCI] IMAGE_GATHER4_CL_O: image gather4 (cl_o)"
  (gcn-d (gcn-img-op :gather4 '(:cl :o))))
(defgcnsem-hand image_gather4_l_o 128 "[AMDCI] IMAGE_GATHER4_L_O: image gather4 (l_o)"
  (gcn-d (gcn-img-op :gather4 '(:l :o))))
(defgcnsem-hand image_gather4_b_o 128 "[AMDCI] IMAGE_GATHER4_B_O: image gather4 (b_o)"
  (gcn-d (gcn-img-op :gather4 '(:b :o))))
(defgcnsem-hand image_gather4_b_cl_o 128 "[AMDCI] IMAGE_GATHER4_B_CL_O: image gather4 (b_cl_o)"
  (gcn-d (gcn-img-op :gather4 '(:b :cl :o))))
(defgcnsem-hand image_gather4_lz_o 128 "[AMDCI] IMAGE_GATHER4_LZ_O: image gather4 (lz_o)"
  (gcn-d (gcn-img-op :gather4 '(:lz :o))))
(defgcnsem-hand image_gather4_c_o 128 "[AMDCI] IMAGE_GATHER4_C_O: image gather4 (c_o)"
  (gcn-d (gcn-img-op :gather4 '(:c :o))))
(defgcnsem-hand image_gather4_c_cl_o 128 "[AMDCI] IMAGE_GATHER4_C_CL_O: image gather4 (c_cl_o)"
  (gcn-d (gcn-img-op :gather4 '(:c :cl :o))))
(defgcnsem-hand image_gather4_c_l_o 128 "[AMDCI] IMAGE_GATHER4_C_L_O: image gather4 (c_l_o)"
  (gcn-d (gcn-img-op :gather4 '(:c :l :o))))
(defgcnsem-hand image_gather4_c_b_o 128 "[AMDCI] IMAGE_GATHER4_C_B_O: image gather4 (c_b_o)"
  (gcn-d (gcn-img-op :gather4 '(:c :b :o))))
(defgcnsem-hand image_gather4_c_b_cl_o 128 "[AMDCI] IMAGE_GATHER4_C_B_CL_O: image gather4 (c_b_cl_o)"
  (gcn-d (gcn-img-op :gather4 '(:c :b :cl :o))))
(defgcnsem-hand image_gather4_c_lz_o 128 "[AMDCI] IMAGE_GATHER4_C_LZ_O: image gather4 (c_lz_o)"
  (gcn-d (gcn-img-op :gather4 '(:c :lz :o))))
(defgcnsem-hand image_get_lod 128 "[AMDCI] IMAGE_GET_LOD: image get-lod"
  (gcn-d (gcn-img-op :get-lod :none)))
(defgcnsem-hand image_sample_cd 128 "[AMDCI] IMAGE_SAMPLE_CD: image sample (cd)"
  (gcn-d (gcn-img-op :sample '(:cd))))
(defgcnsem-hand image_sample_cd_cl 128 "[AMDCI] IMAGE_SAMPLE_CD_CL: image sample (cd_cl)"
  (gcn-d (gcn-img-op :sample '(:cd :cl))))
(defgcnsem-hand image_sample_c_cd 128 "[AMDCI] IMAGE_SAMPLE_C_CD: image sample (c_cd)"
  (gcn-d (gcn-img-op :sample '(:c :cd))))
(defgcnsem-hand image_sample_c_cd_cl 128 "[AMDCI] IMAGE_SAMPLE_C_CD_CL: image sample (c_cd_cl)"
  (gcn-d (gcn-img-op :sample '(:c :cd :cl))))
(defgcnsem-hand image_sample_cd_o 128 "[AMDCI] IMAGE_SAMPLE_CD_O: image sample (cd_o)"
  (gcn-d (gcn-img-op :sample '(:cd :o))))
(defgcnsem-hand image_sample_cd_cl_o 128 "[AMDCI] IMAGE_SAMPLE_CD_CL_O: image sample (cd_cl_o)"
  (gcn-d (gcn-img-op :sample '(:cd :cl :o))))
(defgcnsem-hand image_sample_c_cd_o 128 "[AMDCI] IMAGE_SAMPLE_C_CD_O: image sample (c_cd_o)"
  (gcn-d (gcn-img-op :sample '(:c :cd :o))))
(defgcnsem-hand image_sample_c_cd_cl_o 128 "[AMDCI] IMAGE_SAMPLE_C_CD_CL_O: image sample (c_cd_cl_o)"
  (gcn-d (gcn-img-op :sample '(:c :cd :cl :o))))
