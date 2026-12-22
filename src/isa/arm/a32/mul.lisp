;;;; mul.lisp - AArch32 multiply and divide: the Sail's execute functions, and A32's encodings of them.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; As int.lisp: an execute function (shared by A32 and T32) is a macro,
;;;; an encoding's body its decode function. Every register here 15 is
;;;; UNPREDICTABLE, and so are RdHi = RdLo. A 64-bit result is RdHi:RdLo.
;;;; MULS and the long multiplies' S forms set N and Z, and keep C and V
;;;; (ARMv6 and later). The halfword and dual multiplies that accumulate set
;;;; Q where the 32-bit result overflowed; the core's integers are exact,
;;;; so each sum is formed whole and tested against its low 32 bits.

(in-package :isa.a32)

(defmacro unless-pc-or-same ((&rest regs) lo hi &body body)
  `(if (or ,@(mapcar (lambda (x) `(= ,x 15)) regs) (= ,lo ,hi)) (raise :unpredictable) (progn ,@body)))

;; the 16-bit halves: the top one where HIGH is 1, read signed
(defmacro half (x high) `(sext 16 (if (= ,high 1) (ash ,x -16) (logand ,x #xFFFF))))

;; RdHi:RdLo, unsigned
(defmacro dword (lo hi) `(logior (ash (r ,hi) 32) (r ,lo)))
(defmacro set-dword (lo hi v &optional setflags)
  (let ((g (gensym "V")))
    `(let ((,g (wrap 64 ,v)))
       (set-r ,hi (ash ,g -32))
       (set-r ,lo (logand ,g #xFFFFFFFF))
       ,@(when setflags `((when ,setflags (set-reg-fields cpsr n (bit-at ,g 63) z (b2i (= ,g 0)))))))))

;; Q where the exact X is not its low 32 bits read signed
(defmacro set-q-overflow (x)
  `(when (/= ,x (sext 32 (wrap 32 ,x))) (set-reg-field cpsr q 1)))

;; (multiplier-cycles-form M signed) -> a list of no form or one: a multiply by register M takes one cycle for the multiplier's low byte and one for
;; each byte above it that says anything: not all zeros, or for a SIGNED one not all copies of its sign
;; ([ARM7TDMITRM] 6.7, "Multiply"). Those past the first go into ARM-IDLE's two low bits where the build counts them
;; (cycles.lisp, :multiplier), the ones of the multiplies before moved up: a machine whose bus works on meanwhile must
;; know which took how long
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun multiplier-cycles-form (m signed)
    (when (build-has :a32-cycles)
      (let ((v (gensym "V")) (g (gensym "G")))
        `((let* ((,v (r ,m)) (,g ,(if signed `(logxor ,v (wrap 32 (- (bit-at ,v 31)))) v)))
            (set-reg idle (wrap 32 (+ (ash (reg idle) 2) (b2i (/= (ash ,g -8) 0)) (b2i (/= (ash ,g -16) 0))
                                      (b2i (/= (ash ,g -24) 0)))))))))))

;;; ---- the execute functions ---------------------------------------------------------

;; MUL, MLA, MLS ([instrs32] MUL_Op_A, MLA_Op_A, MLS_Op_A)
(defmacro mul-op (d n m a setflags &key sub)
  (let ((g (gensym "R")))
    `(let ((,g (wrap 32 (,(if sub '- '+) ,(if a `(r ,a) 0) (* (r ,n) (r ,m))))))
       ,@(multiplier-cycles-form m t)
       (set-r ,d ,g)
       (when ,setflags (set-nz ,g)))))

;; UMULL, UMLAL, SMULL, SMLAL ([instrs32] UMULL_Op_A ... SMLAL_Op_A)
(defmacro mull-op (lo hi n m setflags &key signed accumulate)
  `(progn
     ,@(multiplier-cycles-form m signed)
     (set-dword ,lo ,hi (+ ,(if signed `(* (sext 32 (r ,n)) (sext 32 (r ,m))) `(* (r ,n) (r ,m)))
                           ,(if accumulate `(dword ,lo ,hi) 0))
                ,setflags)))

;; UMAAL ([instrs32] UMAAL_Op_A): Rn * Rm + RdHi + RdLo, unsigned
(defmacro umaal-op (lo hi n m)
  `(set-dword ,lo ,hi (+ (* (r ,n) (r ,m)) (r ,hi) (r ,lo))))

;; SMLA<x><y>, SMUL<x><y> ([instrs32] SMLABB_Op_A, SMULBB_Op_A): halves by N
;; and M, plus Ra; Q where the sum overflows
(defmacro smlaxy-op (d n m nhigh mhigh a)
  (let ((g (gensym "R")))
    `(let ((,g (+ (* (half (r ,n) ,nhigh) (half (r ,m) ,mhigh)) ,(if a `(sext 32 (r ,a)) 0))))
       (set-r ,d (wrap 32 ,g))
       ,@(when a `((set-q-overflow ,g))))))

;; SMLAL<x><y> ([instrs32] SMLALBB_Op_A): the product of the halves plus RdHi:RdLo
(defmacro smlalxy-op (lo hi n m nhigh mhigh)
  `(set-dword ,lo ,hi (+ (* (half (r ,n) ,nhigh) (half (r ,m) ,mhigh)) (dword ,lo ,hi))))

;; SMLAW<y>, SMULW<y> ([instrs32] SMLAWB_Op_A, SMULWB_Op_A): Rn times a half
;; of Rm, plus Ra << 16; bits 47-16; Q where they are not the whole sum >> 16
(defmacro smlawy-op (d n m mhigh a)
  (let ((g (gensym "R")))
    `(let ((,g (+ (* (sext 32 (r ,n)) (half (r ,m) ,mhigh)) ,(if a `(ash (sext 32 (r ,a)) 16) 0))))
       (set-r ,d (wrap 32 (ash ,g -16)))
       ,@(when a `((set-q-overflow (ash ,g -16)))))))

;; SMLAD, SMLSD, SMUAD, SMUSD ([instrs32] SMLAD_Op_A ...): p1 + or - p2,
;; plus Ra; Q where the sum overflows (SMUSD's difference cannot)
(defmacro smlad-op (d n m swap a &key sub)
  (let ((g (gensym "R")) (rn (gensym "N")) (rm (gensym "M")))
    `(let* ((,rn (r ,n)) (,rm (if (= ,swap 1) (rotr 32 (r ,m) 16) (r ,m)))
            (,g (+ (,(if sub '- '+) (* (half ,rn 0) (half ,rm 0)) (* (half ,rn 1) (half ,rm 1)))
                   ,(if a `(sext 32 (r ,a)) 0))))
       (set-r ,d (wrap 32 ,g))
       ,@(unless (and sub (null a)) `((set-q-overflow ,g))))))

;; SMLALD, SMLSLD ([instrs32] SMLALD_Op_A, SMLSLD_Op_A): p1 + or - p2 plus RdHi:RdLo
(defmacro smlald-op (lo hi n m swap &key sub)
  (let ((rn (gensym "N")) (rm (gensym "M")))
    `(let* ((,rn (r ,n)) (,rm (if (= ,swap 1) (rotr 32 (r ,m) 16) (r ,m))))
       (set-dword ,lo ,hi (+ (,(if sub '- '+) (* (half ,rn 0) (half ,rm 0)) (* (half ,rn 1) (half ,rm 1)))
                             (dword ,lo ,hi))))))

;; SMMLA, SMMLS, SMMUL ([instrs32] SMMLA_Op_A ...): bits 63-32 of Ra << 32
;; plus or minus Rn * Rm, plus 2^31 where ROUND
(defmacro smmla-op (d n m a round &key sub)
  `(set-r ,d (ash (wrap 64 (+ (,(if sub '- '+) ,(if a `(ash (r ,a) 32) 0) (* (sext 32 (r ,n)) (sext 32 (r ,m))))
                              (if (= ,round 1) #x80000000 0)))
                  -32)))

;; SDIV, UDIV ([instrs32] SDIV_Op_A, UDIV_Op_A): the quotient rounded
;; toward zero; a divisor of 0 gives 0 (no divide-by-zero trap at EL0 in
;; ARMv8-A AArch32); INT_MIN / -1 is INT_MIN, the exact 2^31 wrapped
(defmacro sdiv-op (d n m)
  (let ((q (gensym "D")))
    `(let ((,q (sext 32 (r ,m))))
       (set-r ,d (if (= ,q 0) 0 (wrap 32 (truncate (sext 32 (r ,n)) ,q)))))))
(defmacro udiv-op (d n m)
  (let ((q (gensym "D")))
    `(let ((,q (r ,m)))
       (set-r ,d (if (= ,q 0) 0 (truncate (r ,n) ,q))))))

;;; ---- A32 -----------------------------------------------------------------------------
(defa32 mul-a1 (unless-pc (rd rn rm) (mul-op rd rn rm nil (= s 1))))
(defa32 mla-a1 (unless-pc (rd rn rm ra) (mul-op rd rn rm ra (= s 1))))
(defa32 mls-a1 (unless-pc (rd rn rm ra) (mul-op rd rn rm ra nil :sub t)))
(defa32 umull-a1 (unless-pc-or-same (rdlo rdhi rn rm) rdlo rdhi (mull-op rdlo rdhi rn rm (= s 1))))
(defa32 umlal-a1 (unless-pc-or-same (rdlo rdhi rn rm) rdlo rdhi (mull-op rdlo rdhi rn rm (= s 1) :accumulate t)))
(defa32 smull-a1 (unless-pc-or-same (rdlo rdhi rn rm) rdlo rdhi (mull-op rdlo rdhi rn rm (= s 1) :signed t)))
(defa32 smlal-a1
  (unless-pc-or-same (rdlo rdhi rn rm) rdlo rdhi (mull-op rdlo rdhi rn rm (= s 1) :signed t :accumulate t)))
(defa32 umaal-a1 (unless-pc-or-same (rdlo rdhi rn rm) rdlo rdhi (umaal-op rdlo rdhi rn rm)))
(defa32 smlabb-a1 (unless-pc (rd rn rm ra) (smlaxy-op rd rn rm n m ra)))
(defa32 smulbb-a1 (unless-pc (rd rn rm) (smlaxy-op rd rn rm n m nil)))
(defa32 smlalbb-a1 (unless-pc-or-same (rdlo rdhi rn rm) rdlo rdhi (smlalxy-op rdlo rdhi rn rm n m)))
(defa32 smlawb-a1 (unless-pc (rd rn rm ra) (smlawy-op rd rn rm m ra)))
(defa32 smulwb-a1 (unless-pc (rd rn rm) (smlawy-op rd rn rm m nil)))
;; Ra 1111 is SMUAD's, SMUSD's and SMMUL's encoding, taken first
(defa32 smlad-a1 (unless-pc (rd rn rm) (smlad-op rd rn rm m ra)))
(defa32 smlsd-a1 (unless-pc (rd rn rm) (smlad-op rd rn rm m ra :sub t)))
(defa32 smuad-a1 (unless-pc (rd rn rm) (smlad-op rd rn rm m nil)))
(defa32 smusd-a1 (unless-pc (rd rn rm) (smlad-op rd rn rm m nil :sub t)))
(defa32 smlald-a1 (unless-pc-or-same (rdlo rdhi rn rm) rdlo rdhi (smlald-op rdlo rdhi rn rm m)))
(defa32 smlsld-a1 (unless-pc-or-same (rdlo rdhi rn rm) rdlo rdhi (smlald-op rdlo rdhi rn rm m :sub t)))
(defa32 smmla-a1 (unless-pc (rd rn rm) (smmla-op rd rn rm ra r)))
(defa32 smmls-a1 (unless-pc (rd rn rm ra) (smmla-op rd rn rm ra r :sub t)))
(defa32 smmul-a1 (unless-pc (rd rn rm) (smmla-op rd rn rm nil r)))
;; the Ra field must be 1111; the hardware divide is a feature of the model (the Cortex-A9 has none)
(defa32 sdiv-a1 (:feature :idiv)
  (if (or (= rd 15) (= rn 15) (= rm 15) (/= ra 15)) (raise :unpredictable) (sdiv-op rd rn rm)))
(defa32 udiv-a1 (:feature :idiv)
  (if (or (= rd 15) (= rn 15) (= rm 15) (/= ra 15)) (raise :unpredictable) (udiv-op rd rn rm)))
