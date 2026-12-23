;;;; grvexp.lisp - grv's expansions: a kind as a graph of other kinds with its exact meaning, for a back end with no form of it.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A back end whose host has no exact form of a float kind (gen 9's MATH is not correctly rounded; its cmp
;;;; of ne is unordered) still gives the kind its core meaning: the kind's node is made as an expansion,
;;;; a graph of kinds the host has, equal to the kind's meaning for every operand. Which kinds a back end
;;;; expands is decided when the kit is built (grvrules.lisp's GRV-HOST-KIND-PLANS: a kind with no plan and
;;;; an expansion here) and written in its plans file as GRV-EXPAND-SET, which fills *GRV-KIND-EXPAND*;
;;;; GRV-NODE makes the expansion in place of such a node (after folding: a kind on constants is folded).
;;;;
;;;;   fmad      fadd(fmul a b, c): two roundings (a host's MAD is fused: ffma)
;;;;   fsub      fadd(a, -b): B's sign flipped (IEEE 754's subtraction; a NaN result the kit's quiet NaN either way)
;;;;   fmin2     select(flt b a, b, a); fmax2 select(flt a b, b, a): a compare and a blend, A when a NaN is
;;;;   fne       flt a b or flt b a (ordered, unequal)
;;;;   ffract    a - floor(a), the kind's two roundings
;;;;   fquant16  h2f(f2h(a))
;;;;   fmin fmax minNum and maxNum: flt and feq, NaNs by their bits (a signaling one, or two, the kit's quiet NaN)
;;;;   h2f f2h   binary16 and binary32 in integers: rebiased, subnormals by clz or a shift, to nearest even
;;;;   fdiv      integers: the significands' quotient by four integer divisions (26 bits and a sticky
;;;;             bit), rounded to nearest even, subnormal and overflowing results, the special operands
;;;;             (IEEE 754-2019 7.2 and 7.3; a NaN result the kit's quiet NaN, docs/float.md "NaN results")
;;;;   fsqrt     integers: the integer root of the significand moved up to 32 bits (two Newton steps, each
;;;;             an integer division), then 9 bits more by one division (Zimmermann's step), 25 bits that
;;;;             round to nearest with no tie; subnormal operands normalized by clz, +-0 and +inf
;;;;             themselves, a NaN or a number below -0 the kit's quiet NaN (IEEE 754-2019 5.4.1 and 7.2)
;;;;   frcp      fdiv(1, a);  frsq  fdiv(1, fsqrt(a)), core's two roundings;  funpack-unorm8  fdiv(u2f(a & 255), 255)
;;;;   fpack-unorm8  fsat, * 255, then to the nearest integer, ties to even, from trunc and the fraction
;;;; and the integer kinds a host with no divider or bit counter lacks (the Adreno's ir3), for a host table that
;;;; asks for them (:expand t, src/isel/grvrules.lisp):
;;;;   udiv urem  restoring division, 32 steps: the remainder shifted in a bit at a time, the divisor taken away
;;;;              where it fits (a remainder past 2^31 always fits: its bit 32 is the carry)
;;;;   sdiv srem  the magnitudes' quotient and remainder, the quotient negated where the signs differ, the
;;;;              remainder given the dividend's sign
;;;;   popcnt     the pairs', nibbles' and bytes' counts summed in place
;;;;   clz        a binary search over halves (16 8 4 2 1), 32 for 0
;;;;   brev       pairs, nibbles' halves, nibbles, bytes and halves swapped;  fceil  -floor(-a) (floor's where a NaN)
;;;;   ubfe ibfe  shifted down and masked; shifted to the top, then arithmetically down (0 for an empty field)
;;;; Each is checked against GRV-FOLD of its kind on IEEE's special operands and random ones (isel_grvexp:
;;;; an expansion of constants folds to a constant), and run on the EU guest and the device
;;;; (tests/isa/i915/grvf*.lisp).

(in-package :core)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *grv-expansions* nil "(kind ...): the kinds grvexp.lisp expands")
  (defvar *grv-bounded-expansions* nil "(kind ...): transcendental kinds expanded on demand for exact bounds")
  (defun grv-expansion-kinds () (reverse *grv-expansions*))
  (defun grv-all-expansion-kinds () (append (reverse *grv-expansions*) (reverse *grv-bounded-expansions*))))

(defmacro defgrv-expand (kind params &body body)
  "the expansion of KIND: BODY makes its nodes of the operands PARAMS (nodes) -> its value's node"
  (let ((fn (intern (format nil "GRV-EXPAND-~:@(~A~)" kind) :core)))
    `(progn
       (eval-when (:compile-toplevel :load-toplevel :execute)
         (grv-kind-number ,kind)
         (pushnew ,kind *grv-expansions* :test #'string=))
       (defun ,fn ,params
         (declare (type u32 ,@params))
         ,@body))))

(defmacro defgrv-expand-bounded (kind params &body body)
  "bounded exact-error expansion of KIND (dispatched by GRV-EXPAND when requested, not in *GRV-EXPANSIONS*)"
  (let ((fn (intern (format nil "GRV-EXPAND-~:@(~A~)" kind) :core)))
    `(progn
       (eval-when (:compile-toplevel :load-toplevel :execute)
         (grv-kind-number ,kind)
         (pushnew ,kind *grv-bounded-expansions* :test #'string=))
       (defun ,fn ,params
         (declare (type u32 ,@params))
         ,@body))))

(defmacro gx (n) "the constant N" `(grv "const" :imm ,n))

;;; ---- comparisons, rounding, binary16

(defgrv-expand "fmad" (a b c) (grv "fadd" (grv "fmul" a b) c))
(defgrv-expand "fsub" (a b) (grv "fadd" a (grv "xor" b (gx #x80000000))))
(defgrv-expand "fmin2" (a b) (if (= a b) a (grv "select" (grv "flt" b a) b a)))
(defgrv-expand "fmax2" (a b) (if (= a b) a (grv "select" (grv "flt" a b) b a)))

(defun grvx-minmax (a b max)
  "IEEE 754-2008 minNum (MAX 0) or maxNum (1) as the core's: a quiet NaN gives the other operand, a signaling NaN
   or two NaNs the kit's quiet NaN; of two equal values the sign's -0 below +0 (their bits' or, their bits' and)"
  (declare (type u32 a b max))
  (flet ((nan (x) (grv "ult" (gx #x7F800000) (grv "and" x (gx #x7FFFFFFF))))
         (quiet (x) (grv "ne" (grv "and" x (gx #x400000)) (gx 0))))
    (let* ((an (nan a)) (bn (nan b))
           (bad (grv "bor" (grv "band" an bn)
                     (grv "bor" (grv "band" an (grv "bnot" (quiet a))) (grv "band" bn (grv "bnot" (quiet b))))))
           (pick (if (= max 1) (grv "select" (grv "flt" a b) b a) (grv "select" (grv "flt" b a) b a)))
           (same (grv "select" (grv "feq" a b) (if (= max 1) (grv "and" a b) (grv "or" a b)) pick)))
      (declare (type u32 an bn bad pick same))
      (grv "select" bad (gx #x7FC00000) (grv "select" an b (grv "select" bn a same))))))

;; minNum and maxNum, for a host whose min and max differ on NaNs or zeros
(defgrv-expand "fmin" (a b) (grvx-minmax a b 0))
(defgrv-expand "fmax" (a b) (grvx-minmax a b 1))
(defgrv-expand "fne" (a b)
  (if (= a b) (grv-make (grv-kind "const") +grv-bool+ 0 0 0 0 0) (grv "bor" (grv "flt" a b) (grv "flt" b a))))
(defgrv-expand "ffract" (a) (grv "fsub" a (grv "ffloor" a)))
(defgrv-expand "fquant16" (a) (grv "h2f" (grv "f2h" a)))

;;; ---- binary64 expansions
(defgrv-expand "fmad64" (a b c) (grv "fadd64" (grv "fmul64" a b) c))
(defgrv-expand "fsub64" (a b) (grv "fadd64" a (grv "xor64" b (grv-const64 #x8000000000000000))))
(defgrv-expand "fne64" (a b)
  (if (= a b) (grv-make (grv-kind "const") +grv-bool+ 0 0 0 0 0) (grv "bor" (grv "flt64" a b) (grv "flt64" b a))))

(defun grvx-minmax64 (a b max)
  "IEEE 754-2008 binary64 minNum (MAX 0) or maxNum (1): quiet NaN gives the other operand, signaling NaN
   or two NaNs the kit's quiet NaN (#x7FF8000000000000); of -0 and +0, -0 below +0"
  (declare (type u32 a b max))
  (flet ((nan (x) (grv "ult64" (grv-const64 #x7FF0000000000000) (grv "and64" x (grv-const64 #x7FFFFFFFFFFFFFFF))))
         (quiet (x) (grv "ne64" (grv "and64" x (grv-const64 #x0008000000000000)) (grv-const64 0))))
    (let* ((an (nan a)) (bn (nan b))
           (bad (grv "bor" (grv "band" an bn)
                     (grv "bor" (grv "band" an (grv "bnot" (quiet a))) (grv "band" bn (grv "bnot" (quiet b))))))
           (pick (if (= max 1) (grv "select64" (grv "flt64" a b) b a) (grv "select64" (grv "flt64" b a) b a)))
           (same (grv "select64" (grv "feq64" a b) (if (= max 1) (grv "and64" a b) (grv "or64" a b)) pick)))
      (declare (type u32 an bn bad pick same))
      (grv "select64" bad (grv-const64 #x7FF8000000000000) (grv "select64" an b (grv "select64" bn a same))))))

(defgrv-expand "fmin64" (a b) (grvx-minmax64 a b 0))
(defgrv-expand "fmax64" (a b) (grvx-minmax64 a b 1))

;; binary16 to binary32, exact: a normal rebiased (127 - 15), a subnormal m * 2^-24 normalized by its leading bit
;; p = 31 - clz(m) (the exponent p + 103), infinities kept, every NaN the kit's quiet NaN
(defgrv-expand "h2f" (a)
  (let* ((zero (gx 0))
         (x (grv "and" a (gx #xFFFF)))
         (s (grv "shl" (grv "and" x (gx #x8000)) (gx 16)))
         (e (grv "and" (grv "shr" x (gx 10)) (gx 31)))
         (m (grv "and" x (gx #x3FF)))
         (norm (grv "or" (grv "shl" (grv "add" e (gx 112)) (gx 23)) (grv "shl" m (gx 13))))
         (lz (grv "clz" m))
         (sub (grv "or" (grv "shl" (grv "sub" (gx 134) lz) (gx 23))
                   (grv "and" (grv "shl" m (grv "sub" lz (gx 8))) (gx #x7FFFFF))))
         (finite (grv "select" (grv "eq" e zero) (grv "select" (grv "eq" m zero) zero sub) norm))
         (special (grv "select" (grv "eq" m zero) (grv "or" s (gx #x7F800000)) (gx #x7FC00000))))
    (declare (type u32 zero x s e m norm lz sub finite special))
    (grv "select" (grv "eq" e (gx 31)) special (grv "or" s finite))))

;; binary32 to binary16, to nearest, ties to even, in integers (a host that flushes binary32 subnormals gives the
;; same: they all round to a zero): a normal half (biased exponent 113 to 142) keeps 10 of the 23 bits, a subnormal
;; one (102 to 112) the whole significand shifted by 126 - e; a carry out of the significand moves the exponent, past
;; the largest into infinity; 143 up overflows; every NaN the kit's quiet NaN, unsigned
(defgrv-expand "f2h" (a)
  (let* ((zero (gx 0)) (one (gx 1))
         (s (grv "and" (grv "shr" a (gx 16)) (gx #x8000)))
         (e (grv "and" (grv "shr" a (gx 23)) (gx 255)))
         (m (grv "and" a (gx #x7FFFFF)))
         (normal (grv "ule" (gx 113) e))
         (subnormal (grv "band" (grv "ule" (gx 102) e) (grv "ult" e (gx 113))))
         (sh (grv "select" subnormal (grv "sub" (gx 126) e) (gx 14)))
         (mf (grv "or" m (gx #x800000)))
         (n (grv "select" normal (grv "or" (grv "shl" (grv "sub" e (gx 112)) (gx 10)) (grv "shr" m (gx 13)))
                 (grv "shr" mf sh)))
         (rem (grv "select" normal (grv "and" m (gx #x1FFF)) (grv "and" mf (grv "sub" (grv "shl" one sh) one))))
         (half (grv "select" normal (gx #x1000) (grv "shl" one (grv "sub" sh one))))
         (up (grv "bor" (grv "ult" half rem) (grv "band" (grv "eq" rem half) (grv "ne" (grv "and" n one) zero))))
         (r1 (grv "add" n (grv "select" up one zero)))
         (r2 (grv "select" (grv "ule" (gx 102) e) r1 zero))
         (r3 (grv "select" (grv "ule" (gx 143) e) (gx #x7C00) r2)))
    (declare (type u32 zero one s e m normal subnormal sh mf n rem half up r1 r2 r3))
    (grv "select" (grv "band" (grv "eq" e (gx 255)) (grv "ne" m zero)) (gx #x7E00) (grv "or" s r3))))

;;; ---- integers

(defparameter *grvx-q* 0 "GRVX-UDIVREM's quotient")

(defun grvx-udivrem (a b)
  "the quotient (*GRVX-Q*) and the remainder of A / B, unsigned, by restoring division -> the remainder"
  (declare (type u32 a b))
  (let ((r (gx 0)) (q (gx 0)) (one (gx 1)) (zero (gx 0)))
    (declare (type u32 r q one zero))
    (loop for i from 31 downto 0
          do (let* ((top (grv "ne" (grv "shr" r (gx 31)) zero))
                    (r2 (grv "or" (grv "shl" r one) (grv "and" (grv "shr" a (gx i)) one)))
                    (ge (grv "bor" top (grv "ule" b r2))))
               (declare (type u32 top r2 ge))
               (setq r (grv "select" ge (grv "sub" r2 b) r2))
               (setq q (grv "or" q (grv "select" ge (gx (ash 1 i)) zero)))))
    (setq *grvx-q* q)
    r))

(defun grvx-abs (a s)
  "A's magnitude, S its sign's mask (asr a 31)"
  (declare (type u32 a s))
  (grv "sub" (grv "xor" a s) s))

(defun grvx-pow2-shift (b)
  "shift amount 0..31 when node B is a constant power of 2, else +GRV-NONE+"
  (declare (type u32 b))
  (if (grv-const-p b)
      (let ((d (grv-imm-of b)))
        (declare (type u32 d))
        (if (and (/= d 0) (= (logand d (- d 1)) 0))
            (let ((w d))
              (declare (type u64 w))
              (- (integer-length (logand w (- w))) 1))
            +grv-none+))
      +grv-none+))

(defgrv-expand "udiv" (a b)
  (let ((sh (grvx-pow2-shift b)))
    (declare (type u32 sh))
    (cond ((= sh 0) a)
          ((/= sh +grv-none+) (grv "shr" a (gx sh)))
          (t (grvx-udivrem a b) *grvx-q*))))
(defgrv-expand "urem" (a b)
  (let ((sh (grvx-pow2-shift b)))
    (declare (type u32 sh))
    (cond ((= sh 0) (gx 0))
          ((/= sh +grv-none+) (grv "and" a (gx (- (grv-imm-of b) 1))))
          (t (grvx-udivrem a b)))))
(defgrv-expand "sdiv" (a b)
  (let ((sh (grvx-pow2-shift b)))
    (declare (type u32 sh))
    (cond ((= sh 0) a)
          ((and (/= sh +grv-none+) (<= sh 30))
           (let ((bias (grv "shr" (grv "asr" a (gx 31)) (gx (- 32 sh)))))
             (declare (type u32 bias))
             (grv "asr" (grv "add" a bias) (gx sh))))
          (t (let* ((sa (grv "asr" a (gx 31))) (sb (grv "asr" b (gx 31))) (s (grv "xor" sa sb)))
               (declare (type u32 sa sb s))
               (grvx-udivrem (grvx-abs a sa) (grvx-abs b sb))
               (grv "sub" (grv "xor" *grvx-q* s) s))))))
(defgrv-expand "srem" (a b)
  (let ((sh (grvx-pow2-shift b)))
    (declare (type u32 sh))
    (cond ((= sh 0) (gx 0))
          ((and (/= sh +grv-none+) (<= sh 30))
           (grv "sub" a (grv "shl" (grv-expand-sdiv a b) (gx sh))))
          (t (let* ((sa (grv "asr" a (gx 31))) (sb (grv "asr" b (gx 31))))
               (declare (type u32 sa sb))
               (grvx-abs (grvx-udivrem (grvx-abs a sa) (grvx-abs b sb)) sa))))))

(defun grvx-udivrem64 (a b)
  "the quotient (*GRVX-Q*) and the remainder of 64-bit A / B, unsigned, by restoring division -> the remainder"
  (declare (type u32 a b))
  (let ((r (grv-const64 0)) (q (grv-const64 0))
        (one64 (grv-const64 1)) (zero64 (grv-const64 0)) (one32 (gx 1)))
    (declare (type u32 r q one64 zero64 one32))
    (loop for i from 63 downto 0
          do (let* ((top (grv "ne64" (grv "shr64" r (gx 63)) zero64))
                    (bit (if (= i 0) (grv "and64" a one64) (grv "and64" (grv "shr64" a (gx i)) one64)))
                    (r2 (grv "or64" (grv "shl64" r one32) bit))
                    (ge (grv "bor" top (grv "ule64" b r2))))
               (declare (type u32 top bit r2 ge))
               (setq r (grv "select64" ge (grv "sub64" r2 b) r2))
               (setq q (grv "or64" q (grv "select64" ge (grv-const64 (ash 1 i)) zero64)))))
    (setq *grvx-q* q)
    r))

(defun grvx-abs64 (a s)
  "64-bit A's magnitude, S its sign's mask (asr64 a 63)"
  (declare (type u32 a s))
  (grv "sub64" (grv "xor64" a s) s))

(defun grvx-pow2-shift64 (b)
  "shift amount 0..63 when 64-bit node B is a constant power of 2, else +GRV-NONE+"
  (declare (type u32 b))
  (if (grv-const-p b)
      (let ((d (grv-imm64-of b)))
        (declare (type u64 d))
        (if (and (/= d 0) (= (logand d (- d 1)) 0))
            (- (integer-length d) 1)
            +grv-none+))
      +grv-none+))

(defgrv-expand "udiv64" (a b)
  (let ((sh (grvx-pow2-shift64 b)))
    (declare (type u32 sh))
    (cond ((= sh 0) a)
          ((/= sh +grv-none+) (grv "shr64" a (gx sh)))
          (t (grvx-udivrem64 a b) *grvx-q*))))
(defgrv-expand "urem64" (a b)
  (let ((sh (grvx-pow2-shift64 b)))
    (declare (type u32 sh))
    (cond ((= sh 0) (grv-const64 0))
          ((/= sh +grv-none+) (grv "and64" a (grv-const64 (- (grv-imm64-of b) 1))))
          (t (grvx-udivrem64 a b)))))
(defgrv-expand "sdiv64" (a b)
  (let ((sh (grvx-pow2-shift64 b)))
    (declare (type u32 sh))
    (cond ((= sh 0) a)
          ((and (/= sh +grv-none+) (<= sh 62))
           (let ((bias (grv "shr64" (grv "asr64" a (gx 63)) (gx (- 64 sh)))))
             (declare (type u32 bias))
             (grv "asr64" (grv "add64" a bias) (gx sh))))
          (t (let* ((sa (grv "asr64" a (gx 63))) (sb (grv "asr64" b (gx 63))) (s (grv "xor64" sa sb)))
               (declare (type u32 sa sb s))
               (grvx-udivrem64 (grvx-abs64 a sa) (grvx-abs64 b sb))
               (grv "sub64" (grv "xor64" *grvx-q* s) s))))))
(defgrv-expand "srem64" (a b)
  (let ((sh (grvx-pow2-shift64 b)))
    (declare (type u32 sh))
    (cond ((= sh 0) (grv-const64 0))
          ((and (/= sh +grv-none+) (<= sh 62))
           (grv "sub64" a (grv "shl64" (grv-expand-sdiv64 a b) (gx sh))))
          (t (let* ((sa (grv "asr64" a (gx 63))) (sb (grv "asr64" b (gx 63))))
               (declare (type u32 sa sb))
               (grvx-abs64 (grvx-udivrem64 (grvx-abs64 a sa) (grvx-abs64 b sb)) sa))))))
(defgrv-expand "popcnt" (a)
  (let* ((v1 (grv "sub" a (grv "and" (grv "shr" a (gx 1)) (gx #x55555555))))
         (v2 (grv "add" (grv "and" v1 (gx #x33333333)) (grv "and" (grv "shr" v1 (gx 2)) (gx #x33333333))))
         (v3 (grv "and" (grv "add" v2 (grv "shr" v2 (gx 4))) (gx #x0F0F0F0F)))
         (v4 (grv "add" v3 (grv "shr" v3 (gx 8)))))
    (declare (type u32 v1 v2 v3 v4))
    (grv "and" (grv "add" v4 (grv "shr" v4 (gx 16))) (gx 63))))
(defgrv-expand "clz" (a)
  (let ((x a) (n (gx 0)) (zero (gx 0)))
    (declare (type u32 x n zero))
    ;; halves of 16, 8, 4, 2, 1 bits
    (let ((s 16))
      (declare (type u32 s))
      (loop
        (when (= s 0) (return))
        (let ((z (grv "eq" (grv "shr" x (gx (- 32 s))) zero)))
          (declare (type u32 z))
          (setq n (grv "add" n (grv "select" z (gx s) zero)))
          (setq x (grv "select" z (grv "shl" x (gx s)) x)))
        (setq s (ash s -1))))
    (grv "select" (grv "eq" a zero) (gx 32) n)))

(defun grvx-swap (x k m) (declare (type u32 x k m)) (grv "or" (grv "and" (grv "shr" x (gx k)) (gx m)) (grv "shl" (grv "and" x (gx m)) (gx k))))
(defgrv-expand "brev" (a)
  (grvx-swap (grvx-swap (grvx-swap (grvx-swap (grvx-swap a 1 #x55555555) 2 #x33333333) 4 #x0F0F0F0F) 8 #x00FF00FF) 16 #xFFFF))
(defgrv-expand "ubfe" (a o n)
  (grv "and" (grv "shr" a (grv "and" o (gx 31))) (grv "sub" (grv "shl" (gx 1) (grv "and" n (gx 31))) (gx 1))))
(defgrv-expand "ibfe" (a o n)
  ;; the field's width E (N, cut at bit 31), at least 1 so that the shifts are below 32
  (let* ((n5 (grv "and" n (gx 31))) (room (grv "sub" (gx 32) (grv "and" o (gx 31)))) (none (grv "eq" n5 (gx 0)))
         (e (grv "select" none (gx 1) (grv "select" (grv "ult" room n5) room n5))))
    (declare (type u32 n5 room none e))
    (grv "select" none (gx 0) (grv "asr" (grv "shl" a (grv "sub" room e)) (grv "sub" (gx 32) e)))))
(defgrv-expand "fceil" (a)
  (grv "select" (grv "feq" a a) (grv "xor" (grv "ffloor" (grv "xor" a (gx #x80000000))) (gx #x80000000)) (grv "ffloor" a)))

;;; ---- division

(defparameter *grvx-e* 0 "GRVX-NORM's exponent")
(defparameter *grvx-r* 0 "GRVX-DIV-STEP's remainder")

(defun grvx-sel (c a b) (declare (type u32 c a b)) (grv "select" c a b))

(defun grvx-norm (x)
  "the significand of the finite nonzero float X normalized to [2^23, 2^24) -> its node; the exponent
   (signed, the significand's unit 2^(e - 150)) in *GRVX-E*"
  (declare (type u32 x))
  (let* ((e (grv "and" (grv "shr" x (gx 23)) (gx 255)))
         (m (grv "and" x (gx #x7FFFFF)))
         (sub (grv "eq" e (gx 0)))
         (mf (grvx-sel sub m (grv "or" m (gx #x800000))))
         ;; a subnormal's leading zeros past the 8 of a normal significand (0 for a normal one)
         (sh (grvx-sel sub (grv "sub" (grv "clz" mf) (gx 8)) (gx 0))))
    (declare (type u32 e m sub mf sh))
    (setq *grvx-e* (grv "sub" (grvx-sel sub (gx 1) e) sh))
    (grv "shl" mf sh)))

(defun grvx-div-step (r mb k)
  "floor(R * 2^K / MB) and the remainder in *GRVX-R* (R < MB < 2^24, K <= 8)"
  (declare (type u32 r mb k))
  (let* ((n (grv "shl" r (gx k))) (q (grv "udiv" n mb)))
    (declare (type u32 n q))
    (setq *grvx-r* (grv "sub" n (grv "mul" q mb)))
    q))

(defun grvx-fdiv (a b)
  "A / B, binary32, rounded to nearest even, of integer kinds"
  (declare (type u32 a b))
  (let* ((s (grv "and" (grv "xor" a b) (gx #x80000000)))
         (aa (grv "and" a (gx #x7FFFFFFF))) (ab (grv "and" b (gx #x7FFFFFFF)))
         (nan-a (grv "ult" (gx #x7F800000) aa)) (nan-b (grv "ult" (gx #x7F800000) ab))
         (inf-a (grv "eq" aa (gx #x7F800000))) (inf-b (grv "eq" ab (gx #x7F800000)))
         (zero-a (grv "eq" aa (gx 0))) (zero-b (grv "eq" ab (gx 0)))
         (nan (grv "bor" (grv "bor" nan-a nan-b) (grv "bor" (grv "band" inf-a inf-b) (grv "band" zero-a zero-b))))
         (inf (grv "bor" inf-a zero-b)) (zero (grv "bor" zero-a inf-b))
         (ma (grvx-norm aa)) (ea *grvx-e*)
         (mb (grvx-norm ab)) (eb *grvx-e*)
         ;; ma * 2^25 / mb in four steps: 9, 8, 8 and 1 bits
         (q1 (grvx-div-step ma mb 8)) (r1 *grvx-r*)
         (q2 (grvx-div-step r1 mb 8)) (r2 *grvx-r*)
         (q3 (grvx-div-step r2 mb 8)) (r3 *grvx-r*)
         (q4 (grvx-div-step r3 mb 1)) (r4 *grvx-r*)
         (q (grv "or" (grv "or" (grv "shl" q1 (gx 17)) (grv "shl" q2 (gx 9))) (grv "or" (grv "shl" q3 (gx 1)) q4)))
         (sticky (grv "ne" r4 (gx 0)))
         ;; [2^25, 2^26): the significand, a guard bit and a round bit; the biased exponent e
         (big (grv "ule" (gx #x2000000) q))
         (m (grvx-sel big q (grv "shl" q (gx 1))))
         (e (grv "add" (grv "sub" ea eb) (grvx-sel big (gx 127) (gx 126))))
         ;; a subnormal result: shifted right 1 - e more (at most 31), the bits shifted out sticky
         (tiny (grv "slt" e (gx 1)))
         (shn (grv "sub" (gx 1) e))
         (sh (grvx-sel tiny (grvx-sel (grv "slt" shn (gx 31)) shn (gx 31)) (gx 0)))
         (lost (grv "and" m (grv "sub" (grv "shl" (gx 1) sh) (gx 1))))
         (st (grv "bor" sticky (grv "ne" lost (gx 0))))
         (m2 (grv "shr" m sh))
         (mant (grv "shr" m2 (gx 2)))
         (rb (grv "ne" (grv "and" m2 (gx 2)) (gx 0)))
         (st2 (grv "bor" st (grv "ne" (grv "and" m2 (gx 1)) (gx 0))))
         (up (grv "band" rb (grv "bor" st2 (grv "ne" (grv "and" mant (gx 1)) (gx 0)))))
         (mr (grv "add" mant (grvx-sel up (gx 1) (gx 0))))
         ;; the exponent field below the significand's unit bit: e - 1, or 0 for a subnormal
         (bits (grv "add" (grv "shl" (grvx-sel tiny (gx 0) (grv "sub" e (gx 1))) (gx 23)) mr))
         (ovf (grv "bor" (grv "band" (grv "bnot" tiny) (grv "slt" (gx 254) e))
                   (grv "ule" (gx #x7F800000) bits)))
         (fin (grv "or" s (grvx-sel ovf (gx #x7F800000) bits))))
    (declare (type u32 s aa ab nan-a nan-b inf-a inf-b zero-a zero-b nan inf zero ma ea mb eb q1 r1 q2 r2 q3 r3
                   q4 r4 q sticky big m e tiny shn sh lost st m2 mant rb st2 up mr bits ovf fin))
    (grvx-sel nan (gx #x7FC00000)
              (grvx-sel inf (grv "or" s (gx #x7F800000))
                        (grvx-sel zero s fin)))))

(defgrv-expand "fdiv" (a b) (grvx-fdiv a b))
(defgrv-expand "frcp" (a) (grvx-fdiv (gx #x3F800000) a))
(defgrv-expand "frsq" (a) (grvx-fdiv (gx #x3F800000) (grv "fsqrt" a)))
(defgrv-expand "funpack-unorm8" (a) (grvx-fdiv (grv "u2f" (grv "and" a (gx 255))) (gx #x437F0000)))

;;; ---- fused multiply-add

(defun grvx-ffma (a b c)
  "A * B + C, binary32, single rounding to nearest even, of u32 integer kinds"
  (declare (type u32 a b c))
  (let* ((sa (grv "and" a (gx #x80000000))) (sb (grv "and" b (gx #x80000000))) (sc (grv "and" c (gx #x80000000)))
         (sp (grv "xor" sa sb))
         (aa (grv "and" a (gx #x7FFFFFFF))) (ab (grv "and" b (gx #x7FFFFFFF))) (ac (grv "and" c (gx #x7FFFFFFF)))
         (nan-a (grv "ult" (gx #x7F800000) aa)) (nan-b (grv "ult" (gx #x7F800000) ab)) (nan-c (grv "ult" (gx #x7F800000) ac))
         (inf-a (grv "eq" aa (gx #x7F800000))) (inf-b (grv "eq" ab (gx #x7F800000))) (inf-c (grv "eq" ac (gx #x7F800000)))
         (zero-a (grv "eq" aa (gx 0))) (zero-b (grv "eq" ab (gx 0))) (zero-c (grv "eq" ac (gx 0)))
         (inf-p (grv "bor" inf-a inf-b)) (zero-p (grv "bor" zero-a zero-b))
         (nan (grv "bor" (grv "bor" (grv "bor" nan-a nan-b) nan-c)
                   (grv "bor" (grv "bor" (grv "band" inf-a zero-b) (grv "band" zero-a inf-b))
                        (grv "band" (grv "band" inf-p inf-c) (grv "ne" sp sc)))))
         (inf (grv "bor" inf-p inf-c))
         (inf-s (grvx-sel inf-p sp sc))
         ;; normalize finite nonzero significands to [2^23, 2^24)
         (ma (grvx-norm aa)) (ea *grvx-e*)
         (mb (grvx-norm ab)) (eb *grvx-e*)
         (mc-raw (grvx-norm ac)) (ec-raw *grvx-e*)
         (mc (grvx-sel zero-c (gx 0) mc-raw))
         ;; exact 24x24 -> 48-bit product via 12-bit split (zero umulhi needed)
         (a0 (grv "and" ma (gx #xFFF))) (a1 (grv "shr" ma (gx 12)))
         (b0 (grv "and" mb (gx #xFFF))) (b1 (grv "shr" mb (gx 12)))
         (p0 (grv "mul" a0 b0))
         (pm (grv "add" (grv "mul" a0 b1) (grv "mul" a1 b0)))
         (p2 (grv "mul" a1 b1))
         (t0 (grv "add" p0 (grv "shl" (grv "and" pm (gx #xFFF)) (gx 12))))
         (lo24 (grv "and" t0 (gx #xFFFFFF)))
         (hi24 (grv "add" (grv "add" p2 (grv "shr" pm (gx 12))) (grv "shr" t0 (gx 24))))
         ;; normalize product into 63-bit fixed point with MSB at bit 62 (bit 63 = 0)
         (p-big (grv "ule" (gx #x800000) hi24))
         (ep (grv "add" (grv "sub" (grv "add" ea eb) (gx 127)) (grvx-sel p-big (gx 1) (gx 0))))
         (p-hi (grvx-sel p-big
                         (grv "or" (grv "shl" hi24 (gx 7)) (grv "shr" lo24 (gx 17)))
                         (grv "or" (grv "shl" hi24 (gx 8)) (grv "shr" lo24 (gx 16)))))
         (p-lo (grvx-sel p-big (grv "shl" lo24 (gx 15)) (grv "shl" lo24 (gx 16))))
         ;; place c in the same 63-bit format (MSB at bit 62)
         (c-hi (grv "shl" mc (gx 7)))
         (c-lo (gx 0))
         (ec (grvx-sel zero-c ep ec-raw))
         ;; order (big, small) by magnitude so diff >= 0 and big - small >= 0
         (ep-gt (grv "slt" ec ep))
         (ep-eq (grv "eq" ep ec))
         (hi-gt (grv "ult" c-hi p-hi))
         (hi-eq (grv "eq" p-hi c-hi))
         (p-ge-c (grv "bor" zero-c (grv "bor" ep-gt (grv "band" ep-eq (grv "bor" hi-gt (grv "band" hi-eq (grv "ule" c-lo p-lo)))))))
         (b-hi (grvx-sel p-ge-c p-hi c-hi)) (b-lo (grvx-sel p-ge-c p-lo c-lo))
         (l-hi (grvx-sel p-ge-c c-hi p-hi)) (l-lo (grvx-sel p-ge-c c-lo p-lo))
         (e-top (grvx-sel p-ge-c ep ec)) (e-bot (grvx-sel p-ge-c ec ep))
         (s-top (grvx-sel p-ge-c sp sc))
         (same-s (grv "bor" zero-c (grv "eq" sp sc)))
         ;; right-shift small by diff = e-top - e-bot with exact sticky bit (all shift counts in 0..31)
         (diff (grv "sub" e-top e-bot))
         (d0 (grv "eq" diff (gx 0)))
         (d-lt32 (grv "ult" diff (gx 32)))
         (d-lt64 (grv "ult" diff (gx 64)))
         (k1 (grvx-sel (grv "band" (grv "bnot" d0) d-lt32) diff (gx 1)))
         (rk1 (grv "sub" (gx 32) k1))
         (k2 (grvx-sel (grv "band" (grv "bnot" d-lt32) d-lt64) (grv "sub" diff (gx 32)) (gx 0)))
         (k2-nz (grv "ne" k2 (gx 0)))
         (rk2 (grvx-sel k2-nz (grv "sub" (gx 32) k2) (gx 1)))
         (s-hi (grvx-sel d0 l-hi (grvx-sel d-lt32 (grv "shr" l-hi k1) (gx 0))))
         (s-lo (grvx-sel d0 l-lo
                         (grvx-sel d-lt32
                                   (grv "or" (grv "shr" l-lo k1) (grv "shl" l-hi rk1))
                                   (grvx-sel d-lt64 (grv "shr" l-hi k2) (gx 0)))))
         (st-mid (grv "bor" (grv "ne" l-lo (gx 0)) (grv "band" k2-nz (grv "ne" (grv "shl" l-hi rk2) (gx 0)))))
         (st (grvx-sel d0 (grv "ne" (gx 0) (gx 0))
                       (grvx-sel d-lt32 (grv "ne" (grv "shl" l-lo rk1) (gx 0))
                                 (grvx-sel d-lt64 st-mid (grv "bor" (grv "ne" l-hi (gx 0)) (grv "ne" l-lo (gx 0)))))))
         ;; 64-bit add or subtract (with sticky borrow on subtract)
         (add-lo (grv "add" b-lo s-lo))
         (add-hi (grv "add" (grv "add" b-hi s-hi) (grvx-sel (grv "ult" add-lo b-lo) (gx 1) (gx 0))))
         (st-u (grvx-sel st (gx 1) (gx 0)))
         (sub-lo1 (grv "sub" b-lo s-lo))
         (sub-lo (grv "sub" sub-lo1 st-u))
         (sub-hi (grv "sub" (grv "sub" (grv "sub" b-hi s-hi) (grvx-sel (grv "ult" b-lo s-lo) (gx 1) (gx 0)))
                      (grvx-sel (grv "ult" sub-lo1 st-u) (gx 1) (gx 0))))
         (r-hi (grvx-sel same-s add-hi sub-hi))
         (r-lo (grvx-sel same-s add-lo sub-lo))
         (res-zero (grv "band" (grv "band" (grv "eq" r-hi (gx 0)) (grv "eq" r-lo (gx 0))) (grv "bnot" st)))
         ;; normalize 64-bit (r-hi, r-lo) so MSB is at bit 62
         (ovf1 (grv "ule" (gx #x80000000) r-hi))
         (r-hi-z (grv "eq" r-hi (gx 0)))
         (lsh (grvx-sel r-hi-z (grv "add" (gx 31) (grv "clz" r-lo)) (grv "sub" (grv "clz" r-hi) (gx 1))))
         (lsh0 (grv "eq" lsh (gx 0)))
         (lsh-lt32 (grv "ult" lsh (gx 32)))
         (ls1 (grvx-sel (grv "band" (grv "bnot" lsh0) lsh-lt32) lsh (gx 1)))
         (rls1 (grv "sub" (gx 32) ls1))
         (ls2 (grvx-sel lsh-lt32 (gx 0) (grv "sub" lsh (gx 32))))
         (n-hi-l (grvx-sel lsh0 r-hi
                           (grvx-sel lsh-lt32 (grv "or" (grv "shl" r-hi ls1) (grv "shr" r-lo rls1))
                                     (grv "shl" r-lo ls2))))
         (n-lo-l (grvx-sel lsh0 r-lo (grvx-sel lsh-lt32 (grv "shl" r-lo ls1) (gx 0))))
         (n-hi (grvx-sel ovf1 (grv "shr" r-hi (gx 1)) n-hi-l))
         (n-lo (grvx-sel ovf1 (grv "or" (grv "shr" r-lo (gx 1)) (grv "shl" r-hi (gx 31))) n-lo-l))
         (n-st (grvx-sel ovf1 (grv "bor" st (grv "ne" (grv "and" r-lo (gx 1)) (gx 0))) st))
         (ne (grvx-sel ovf1 (grv "add" e-top (gx 1)) (grv "sub" e-top lsh)))
         ;; extract 26-bit [2^25, 2^26) + sticky and round to nearest even (same as grvx-fdiv)
         (m26 (grv "shr" n-hi (gx 5)))
         (st-low (grv "bor" n-st (grv "bor" (grv "ne" (grv "and" n-hi (gx #x1F)) (gx 0)) (grv "ne" n-lo (gx 0)))))
         (tiny (grv "slt" ne (gx 1)))
         (shn (grv "sub" (gx 1) ne))
         (sh (grvx-sel tiny (grvx-sel (grv "slt" shn (gx 31)) shn (gx 31)) (gx 0)))
         (lost (grv "and" m26 (grv "sub" (grv "shl" (gx 1) sh) (gx 1))))
         (st1 (grv "bor" st-low (grv "ne" lost (gx 0))))
         (m2 (grv "shr" m26 sh))
         (mant (grv "shr" m2 (gx 2)))
         (rb (grv "ne" (grv "and" m2 (gx 2)) (gx 0)))
         (st2 (grv "bor" st1 (grv "ne" (grv "and" m2 (gx 1)) (gx 0))))
         (up (grv "band" rb (grv "bor" st2 (grv "ne" (grv "and" mant (gx 1)) (gx 0)))))
         (mr (grv "add" mant (grvx-sel up (gx 1) (gx 0))))
         (bits (grv "add" (grv "shl" (grvx-sel tiny (gx 0) (grv "sub" ne (gx 1))) (gx 23)) mr))
         (ovf (grv "bor" (grv "band" (grv "bnot" tiny) (grv "slt" (gx 254) ne))
                   (grv "ule" (gx #x7F800000) bits)))
         (fin (grv "or" s-top (grvx-sel ovf (gx #x7F800000) bits))))
    (declare (type u32 sa sb sc sp aa ab ac nan-a nan-b nan-c inf-a inf-b inf-c zero-a zero-b zero-c
                   inf-p zero-p nan inf inf-s ma ea mb eb mc-raw ec-raw mc a0 a1 b0 b1 p0 pm p2 t0 lo24 hi24
                   p-big ep p-hi p-lo c-hi c-lo ec ep-gt ep-eq hi-gt hi-eq p-ge-c b-hi b-lo l-hi l-lo
                   e-top e-bot s-top same-s diff d0 d-lt32 d-lt64 k1 rk1 k2 k2-nz rk2 s-hi s-lo st-mid st
                   add-lo add-hi st-u sub-lo1 sub-lo sub-hi r-hi r-lo res-zero ovf1 r-hi-z lsh lsh0 lsh-lt32
                   ls1 rls1 ls2 n-hi-l n-lo-l n-hi n-lo n-st ne m26 st-low tiny shn sh lost st1 m2 mant
                   rb st2 up mr bits ovf fin))
    (grvx-sel nan (gx #x7FC00000)
              (grvx-sel inf (grv "or" inf-s (gx #x7F800000))
                        (grvx-sel zero-p (grvx-sel zero-c (grv "and" sp sc) c)
                                  (grvx-sel res-zero (gx 0) fin))))))

(defgrv-expand-bounded "ffma" (a b c) (grvx-ffma a b c))

;;; ---- square root

(defun grvx-isqrt-step (h x)
  "a step of Newton's method for floor(sqrt(H)) from X > 0: floor((X + floor(H / X)) / 2), never below the root's floor"
  (declare (type u32 h x))
  (grv "shr" (grv "add" x (grv "udiv" h x)) (gx 1)))

(defun grvx-fsqrt (a)
  "sqrt(A), binary32, rounded to nearest even, of integer kinds"
  (declare (type u32 a))
  (let* ((aa (grv "and" a (gx #x7FFFFFFF)))
         ;; a NaN, or a number below -0: the kit's quiet NaN; +-0 and +inf: A
         (nan (grv "bor" (grv "ult" (gx #x7F800000) aa) (grv "ult" (gx #x80000000) a)))
         (same (grv "bor" (grv "eq" aa (gx 0)) (grv "eq" a (gx #x7F800000))))
         ;; the significand MF (a subnormal's without its unit bit), of unit 2^(E1 - 150), moved up S places
         ;; to H in [2^30, 2^32) with E1 - S even: sqrt(A) = sqrt(H) * 2^((E1 - S - 150) / 2)
         (e (grv "shr" aa (gx 23)))
         (m (grv "and" aa (gx #x7FFFFF)))
         (ez (grv "eq" e (gx 0)))
         (mf (grvx-sel ez m (grv "or" m (gx #x800000))))
         (z (grv "clz" mf))
         (e1 (grvx-sel ez (gx 1) e))
         (s (grv "sub" z (grv "and" (grv "add" e1 z) (gx 1))))
         (h (grv "shl" mf s))
         ;; R1 = floor(sqrt(H)), in [2^15, 2^16): from the tangent of sqrt at 2^31 (above it, by 6.1% at most),
         ;; two Newton steps (within 0.1 above the root: its floor or one past it), one past taken back (H - X2^2
         ;; below 0, of 32 bits: X2 = 2^16 squares to 0, and H then is above 2^31)
         (x0 (grv "add" (grv "shr" (grv "mul" (grv "shr" h (gx 16)) (gx 46341)) (gx 16)) (gx 23173)))
         (x2 (grvx-isqrt-step h (grvx-isqrt-step h x0)))
         (over (grv "slt" (grv "sub" h (grv "mul" x2 x2)) (gx 0)))
         (r1 (grvx-sel over (grv "sub" x2 (gx 1)) x2))
         (rem1 (grv "sub" h (grv "mul" r1 r1)))
         ;; R = floor(sqrt(H * 2^18)) in [2^24, 2^25): Zimmermann's step [ZIMMERMANN99], R1 * 2^9 + Q with
         ;; Q = floor(REM1 * 2^9 / (2 R1)), one too many where the remainder 2^10 D - Q^2 is below 0
         (n (grv "shl" rem1 (gx 8)))
         (q (grv "udiv" n r1))
         (d (grv "sub" n (grv "mul" q r1)))
         (r (grv "add" (grv "shl" r1 (gx 9)) q))
         (over2 (grv "slt" (grv "sub" (grv "shl" d (gx 10)) (grv "mul" q q)) (gx 0)))
         ;; R's 25 bits are the significand and a round bit, never a tie (H * 2^18 = R^2 has R even): to nearest
         ;; is (R + 1) / 2, a carry out of it moving the exponent; the exponent field below the significand's
         ;; unit bit (E1 - S + 132) / 2
         (sig (grv "shr" (grvx-sel over2 r (grv "add" r (gx 1))) (gx 1)))
         (fin (grv "add" (grv "shl" (grv "add" (grv "sub" e1 s) (gx 132)) (gx 22)) sig)))
    (declare (type u32 aa nan same e m ez mf z e1 s h x0 x2 over r1 rem1 n q d r over2 sig fin))
    (grvx-sel nan (gx #x7FC00000) (grvx-sel same a fin))))

(defgrv-expand "fsqrt" (a) (grvx-fsqrt a))

;;; ---- integer to float (exact IEEE-754 binary32 RNE)

(defun grvx-u2f (a)
  "exact IEEE-754 binary32 round-to-nearest-even conversion of u32 A -> f32 bits node"
  (declare (type u32 a))
  (let* ((z (grv "eq" a (gx 0)))
         (nz (grvx-sel z (gx 1) a))
         (lz (grv "clz" nz))
         (m (grv "shl" nz lz))
         (hi (grv "shr" m (gx 8)))
         (rem (grv "and" m (gx #xFF)))
         (lsb (grv "and" hi (gx 1)))
         (inc (grvx-sel (grv "ult" (gx #x80) (grv "add" rem lsb)) (gx 1) (gx 0)))
         (exp (grv "shl" (grv "sub" (gx 157) lz) (gx 23)))
         (res (grv "add" (grv "add" exp hi) inc)))
    (declare (type u32 z nz lz m hi rem lsb inc exp res))
    (grvx-sel z (gx 0) res)))

(defgrv-expand "u2f" (a) (grvx-u2f a))

(defgrv-expand "i2f" (a)
  (let* ((sign (grv "and" a (gx #x80000000)))
         (mag (grvx-sel (grv "ne" sign (gx 0)) (grv "sub" (gx 0) a) a)))
    (declare (type u32 sign mag))
    (grv "or" sign (grvx-u2f mag))))

;;; ---- packing

(defgrv-expand "fpack-unorm8" (a)
  ;; fsat: 1 above 1, A above 0, else +0 (a NaN too); then * 255, exact below 2^24: the integer part and
  ;; the fraction, up when the fraction is above a half, or a half and the integer odd
  (let* ((c (grvx-sel (grv "flt" (gx #x3F800000) a) (gx #x3F800000) (grvx-sel (grv "flt" (gx 0) a) a (gx 0))))
         (x (grv "fmul" c (gx #x437F0000)))
         (r (grv "ftrunc" x)) (f (grv "fsub" x r)) (i (grv "f2u" r))
         (up (grv "bor" (grv "flt" (gx #x3F000000) f)
                  (grv "band" (grv "feq" f (gx #x3F000000)) (grv "ne" (grv "and" i (gx 1)) (gx 0))))))
    (declare (type u32 c x r f i up))
    (grv "add" i (grvx-sel up (gx 1) (gx 0)))))

;;; ---- bounded elementary functions (exact IEEE fadd/fsub/fmul/fround/f2i/i2f + integer ops)
;;; Each meets strict error bounds without native approximate transcendental instructions,
;;; and handles subnormal inputs/outputs in integers so results remain accurate even under FTZ:
;;; (the greatest errors over every input, the same with subnormals kept and flushed):
;;;   fex2   1.08 ULP, 2^-23.4 rel (normal results), exact +-0/+-inf/NaN
;;;   flg2   2^-23.5 abs and 1.75 ULP on (0.5, 2), 2^-23.6 rel elsewhere, exact +-0/1/+inf/neg/NaN
;;;   fsin   2^-23.3 abs on [-100pi, 100pi], exact +-0/+-inf/NaN
;;;   fcos   2^-23.1 abs on [-100pi, 100pi], exact +-0/+-inf/NaN
;;; Past 100pi the sine's error grows, 2^-11 by 10000 and 2^-5 by 2^20; past 2^20 the angle is taken for 0.

(defun grvx-fex2 (a)
  "2^A in binary32 (<= 1.08 ULP) using degree-6 minimax polynomial on [-0.5, 0.5] and integer exponent scaling"
  (declare (type u32 a))
  (let* ((aa (grv "and" a (gx #x7FFFFFFF)))
         (nan (grv "ult" (gx #x7F800000) aa))
         (ovf (grv "fle" (gx #x43000000) a))
         (udf (grv "fle" a (gx #xC3160000)))
         (tiny-in (grv "ult" aa (gx #x33000000)))
         (x (grvx-sel (grv "bor" nan (grv "bor" ovf (grv "bor" udf tiny-in))) (gx 0) a))
         (kf (grv "fround" x))
         (k (grv "f2i" kf))
         (f (grv "fsub" x kf))
         (p (grv "fadd" (gx #x39222000) (grv "fmul" f (gx #x378052C1))))
         (p (grv "fadd" (gx #x3AAEC3CF) (grv "fmul" f p)))
         (p (grv "fadd" (gx #x3C1D950E) (grv "fmul" f p)))
         (p (grv "fadd" (gx #x3D635847) (grv "fmul" f p)))
         (p (grv "fadd" (gx #x3E75FDF0) (grv "fmul" f p)))
         (p (grv "fadd" (gx #x3F317218) (grv "fmul" f p)))
         (p (grv "fadd" (gx #x3F800000) (grv "fmul" f p)))
         (ep (grv "shr" p (gx 23)))
         (mp (grv "and" p (gx #x7FFFFF)))
         (e-out (grv "add" ep k))
         (e-ovf (grv "sle" (gx 255) e-out))
         (e-sub (grv "sle" e-out (gx 0)))
         (sh (grv "sub" (gx 1) e-out))
         (sh-ok (grv "ule" sh (gx 24)))
         (sh-s (grvx-sel (grv "band" e-sub sh-ok) sh (gx 1)))
         (sig (grv "or" mp (gx #x800000)))
         (q (grv "shr" sig sh-s))
         (half (grv "shl" (gx 1) (grv "sub" sh-s (gx 1))))
         (rem (grv "and" sig (grv "sub" (grv "shl" (gx 1) sh-s) (gx 1))))
         (up (grv "bor" (grv "ult" half rem)
                  (grv "band" (grv "eq" rem half) (grv "ne" (grv "and" q (gx 1)) (gx 0)))))
         (sub-res (grvx-sel sh-ok (grv "add" q (grvx-sel up (gx 1) (gx 0))) (gx 0)))
         (norm-res (grv "or" (grv "shl" e-out (gx 23)) mp))
         (fin (grvx-sel e-ovf (gx #x7F800000) (grvx-sel e-sub sub-res norm-res))))
    (declare (type u32 aa nan ovf udf tiny-in x kf k f p ep mp e-out e-ovf e-sub sh sh-ok sh-s sig q half rem up sub-res norm-res fin))
    (grvx-sel nan (gx #x7FC00000)
              (grvx-sel ovf (gx #x7F800000)
                        (grvx-sel udf (gx 0)
                                  (grvx-sel tiny-in (gx #x3F800000) fin))))))

(defgrv-expand-bounded "fex2" (a) (grvx-fex2 a))

(defun grvx-flg2 (a)
  "log2(A) in binary32 (<= 2^-23.5 abs on (0.5, 2), 2^-23.6 rel elsewhere) via integer normalization and degree-9 minimax"
  (declare (type u32 a))
  (let* ((aa (grv "and" a (gx #x7FFFFFFF)))
         (zero (grv "eq" aa (gx 0)))
         (nan (grv "bor" (grv "ult" (gx #x7F800000) aa) (grv "ult" (gx #x80000000) a)))
         (inf (grv "eq" a (gx #x7F800000)))
         (one (grv "eq" a (gx #x3F800000)))
         (er (grv "shr" aa (gx 23)))
         (mr (grv "and" aa (gx #x7FFFFF)))
         (ez (grv "eq" er (gx 0)))
         (z (grv "clz" (grvx-sel (grv "eq" mr (gx 0)) (gx 1) mr)))
         (sh (grv "sub" z (gx 8)))
         (mn (grvx-sel ez (grv "and" (grv "shl" mr sh) (gx #x7FFFFF)) mr))
         (e0 (grvx-sel ez (grv "sub" (gx #xFFFFFF82) sh) (grv "sub" er (gx 127))))
         (hi (grv "ule" (gx #x3504F3) mn))
         (m (grv "or" mn (grvx-sel hi (gx #x3F000000) (gx #x3F800000))))
         (e (grvx-sel hi (grv "add" e0 (gx 1)) e0))
         (f (grv "fsub" m (gx #x3F800000)))
         (p (grv "fadd" (gx #x3E3D31D0) (grv "fmul" f (gx #xBDDC27D9))))
         (p (grv "fadd" (gx #xBE43FB51) (grv "fmul" f p)))
         (p (grv "fadd" (gx #x3E51C634) (grv "fmul" f p)))
         (p (grv "fadd" (gx #xBE755BD5) (grv "fmul" f p)))
         (p (grv "fadd" (gx #x3E93BD29) (grv "fmul" f p)))
         (p (grv "fadd" (gx #xBEB8AD38) (grv "fmul" f p)))
         (p (grv "fadd" (gx #x3EF63855) (grv "fmul" f p)))
         (p (grv "fadd" (gx #xBF38AA38) (grv "fmul" f p)))
         (p (grv "fadd" (gx #x3FB8AA3B) (grv "fmul" f p)))
         (res (grv "fadd" (grv "i2f" e) (grv "fmul" f p))))
    (declare (type u32 aa zero nan inf one er mr ez z sh mn e0 hi m e f p res))
    (grvx-sel zero (gx #xFF800000)
              (grvx-sel nan (gx #x7FC00000)
                        (grvx-sel inf (gx #x7F800000)
                                  (grvx-sel one (gx 0) res))))))

(defgrv-expand-bounded "flg2" (a) (grvx-flg2 a))

(defun grvx-ftrig (a is-cos)
  "sin(A) (IS-COS 0) or cos(A) (IS-COS 1) in binary32 (<= 2^-23.1 abs on [-100pi, 100pi]) via 3-part Cody-Waite reduction"
  (declare (type u32 a is-cos))
  (let* ((aa (grv "and" a (gx #x7FFFFFFF)))
         (bad (grv "ule" (gx #x7F800000) aa))
         (small (grv "ult" aa (gx #x39800000)))
         (huge (grv "ult" (gx #x49800000) aa))
         (x (grvx-sel (grv "bor" bad (grv "bor" small huge)) (gx 0) a))
         (kf (grv "fround" (grv "fmul" x (gx #x3F22F983))))
         (k (grv "f2i" kf))
         (r (grv "fsub" (grv "fsub" (grv "fsub" x (grv "fmul" kf (gx #x3FC90E00)))
                             (grv "fmul" kf (gx #x386D5000)))
                 (grv "fmul" kf (gx #x30885A30))))
         (r2 (grv "fmul" r r))
         (q (grv "and" (if (= is-cos 1) (grv "add" k (gx 1)) k) (gx 3)))
         (ps (grv "fadd" (gx #xB95009D4) (grv "fmul" r2 (gx #x3636DF04))))
         (ps (grv "fadd" (gx #x3C088887) (grv "fmul" r2 ps)))
         (ps (grv "fadd" (gx #xBE2AAAAB) (grv "fmul" r2 ps)))
         (ys (grv "fadd" r (grv "fmul" r (grv "fmul" r2 ps))))
         (pc (grv "fadd" (gx #xBAB60704) (grv "fmul" r2 (gx #x37CD3796))))
         (pc (grv "fadd" (gx #x3D2AAAA6) (grv "fmul" r2 pc)))
         (pc (grv "fadd" (gx #xBF000000) (grv "fmul" r2 pc)))
         (yc (grv "fadd" (gx #x3F800000) (grv "fmul" r2 pc)))
         (y (grvx-sel (grv "eq" (grv "and" q (gx 1)) (gx 0)) ys yc))
         (signed (grvx-sel (grv "ne" (grv "and" q (gx 2)) (gx 0)) (grv "xor" y (gx #x80000000)) y)))
    (declare (type u32 aa bad small huge x kf k r r2 q ps ys pc yc y signed))
    (grvx-sel bad (gx #x7FC00000)
              (grvx-sel small (if (= is-cos 1) (gx #x3F800000) a) signed))))

(defgrv-expand-bounded "fsin" (a) (grvx-ftrig a 0))
(defgrv-expand-bounded "fcos" (a) (grvx-ftrig a 1))

(declaim (type (simple-array (unsigned-byte 8) (256)) *grv-exact-expand-buf*))
(defvar *grv-exact-expand-buf* (make-array 256 :element-type '(unsigned-byte 8) :initial-element 0))

(defun grv-exact-expand-fill (base &optional (fused 0))
  "Copy BASE expand table into *GRV-EXACT-EXPAND-BUF* and enable exact/bounded div, sqrt, ffma (when FUSED=0), and elementary expansions."
  (declare (type (simple-array (unsigned-byte 8) (256)) base) (type u32 fused))
  (dotimes (i 256) (setf (aref *grv-exact-expand-buf* i) (aref base i)))
  (setf (aref *grv-exact-expand-buf* (grv-kind "fdiv")) 1
        (aref *grv-exact-expand-buf* (grv-kind "frcp")) 1
        (aref *grv-exact-expand-buf* (grv-kind "fsqrt")) 1
        (aref *grv-exact-expand-buf* (grv-kind "frsq")) 1
        (aref *grv-exact-expand-buf* (grv-kind "ffma")) (- 1 fused)
        (aref *grv-exact-expand-buf* (grv-kind "fex2")) 1
        (aref *grv-exact-expand-buf* (grv-kind "flg2")) 1
        (aref *grv-exact-expand-buf* (grv-kind "fsin")) 1
        (aref *grv-exact-expand-buf* (grv-kind "fcos")) 1)
  *grv-exact-expand-buf*)

;;; ---- the run time's dispatch

(defmacro grv-expand-case (kind a b c)
  "the expansion of KIND on A B C -> its node"
  `(case ,kind
     ,@(loop for k in (grv-all-expansion-kinds)
             collect (let ((n (length (grv-kind-prop k :params))))
                       `(,(grv-kind-number k)
                         (,(intern (format nil "GRV-EXPAND-~:@(~A~)" k) :core) ,@(subseq (list a b c) 0 n)))))
     (t 0)))

(defun grv-expand (kind a b c)
  "the expansion of node kind KIND on A B C (GRV-NODE, *GRV-KIND-EXPAND*)"
  (declare (type u32 kind a b c))
  (the u32 (grv-expand-case kind a b c)))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun grv-build-expand-table (kinds)
    "Build a fresh 256-entry (unsigned-byte 8) expand table with KINDS (names) marked 1."
    (let ((a (make-array 256 :element-type '(unsigned-byte 8) :initial-element 0)))
      (dolist (k kinds a)
        (setf (aref a (grv-kind-number k)) 1)))))

(defmacro grv-make-expand-table (&rest kinds)
  "Build a fresh 256-entry (unsigned-byte 8) expand table with KINDS (names) marked 1."
  `(let ((a (make-array 256 :element-type '(unsigned-byte 8) :initial-element 0)))
     ,@(loop for k in kinds collect `(setf (aref a ,(grv-kind-number k)) 1))
     a))

(defun grv-register-expand (backend kinds)
  "Register KINDS (a list of kind names) as BACKEND's per-backend expand table -> the table."
  (grv-register-expand-table backend (grv-build-expand-table kinds)))

(defmacro grv-define-expand-table (var backend &rest kinds)
  "Define VAR as BACKEND's 256-entry expand table for KINDS and register it under BACKEND."
  `(progn
     (declaim (type (simple-array (unsigned-byte 8) (256)) ,var))
     (defparameter ,var (grv-make-expand-table ,@kinds)
       ,(format nil "256-entry *GRV-KIND-EXPAND* table for ~S." backend))
     (eval-when (:compile-toplevel :load-toplevel :execute)
       (grv-register-expand-table ,backend (grv-build-expand-table ',kinds) ',var))))

(defmacro grv-populate-expand-table (var backend &rest kinds)
  "Populate already-defined 256-entry table VAR for BACKEND with KINDS and register it under BACKEND."
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (dotimes (i 256) (setf (aref ,var i) 0))
     ,@(loop for k in kinds collect `(setf (aref ,var ,(grv-kind-number k)) 1))
     (grv-register-expand-table ,backend ,var ',var)))

(defmacro grv-expand-set (backend &rest kinds)
  "Register KINDS (names) as BACKEND's per-backend expand table (never mutates :DEFAULT) -> table."
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (grv-register-expand-table ,backend (grv-make-expand-table ,@kinds))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *grv-op-cost-table* nil
    "Active back end's GRV op cost plist (:name :id :costs :fallback :leaf-cost :leaf-key), or nil for unit cost.")
  (defvar *grv-op-cost-tables* nil "((backend . cost-plist) ...): every loaded back end's GRV op cost table.")
  (defvar *grv-op-cost-seq* 0 "Monotonic id for registered GRV op cost tables (keys *GRV-OP-PLANS*).")

  (defparameter *grv-expansion-cost-spec*
    '(("fmad" "fmul" "fadd")
      ("fsub" "xor" "fadd")
      ("fmin2" "flt" "select")
      ("fmax2" "flt" "select")
      ("fne" "flt" "flt" "bor")
      ("ffract" "ffloor" "fsub")
      ("fceil" "xor" "ffloor" "xor")
      ("fquant16" "f2h" "h2f")
      ("fmad64" "fmul64" "fadd64")
      ("fsub64" "xor64" "fadd64")
      ("fne64" "flt64" "flt64" "bor")
      ("fmin" "and" "ult" "and" "ult" "and" "ne" "and" "ne" "bnot" "bnot" "band" "band" "band" "bor" "bor"
       "flt" "feq" "and" "select" "select" "select" "select")
      ("fmax" "and" "ult" "and" "ult" "and" "ne" "and" "ne" "bnot" "bnot" "band" "band" "band" "bor" "bor"
       "flt" "feq" "or" "select" "select" "select" "select")
      ("fmin64" "and64" "ult64" "and64" "ult64" "and64" "ne64" "and64" "ne64" "bnot" "bnot" "band" "band" "band"
       "bor" "bor" "flt64" "feq64" "and64" "select64" "select64" "select64" "select64")
      ("fmax64" "and64" "ult64" "and64" "ult64" "and64" "ne64" "and64" "ne64" "bnot" "bnot" "band" "band" "band"
       "bor" "bor" "flt64" "feq64" "or64" "select64" "select64" "select64" "select64")
      ("ubfe" "shr" "shl" "sub" "and" "eq" "select")
      ("ibfe" "add" "sub" "shl" "sar" "eq" "select")
      ("h2f" . 22) ("f2h" . 36) ("u2f" . 15) ("i2f" . 19) ("popcnt" . 12) ("clz" . 20) ("brev" . 20) ("fpack-unorm8" . 20)
      ("udiv" . 160) ("urem" . 160) ("sdiv" . 170) ("srem" . 170)
      ("udiv64" . 320) ("urem64" . 320) ("sdiv64" . 340) ("srem64" . 340)
      ("fdiv" . 180) ("frcp" . 180) ("frsq" . 300) ("fsqrt" . 180) ("funpack-unorm8" . 185))
    "Compile-time expansion breakdown (sub-kind list or scaled op count) for each kind in grvexp.lisp.")

  (defun grv-op-expand-cost (name slot table kind-cost-fn)
    "Sum KIND-COST-FN over live nodes produced by expanding a single NAME node under TABLE and SLOT."
    (grv-reset)
    (let* ((nargs (length (grv-kind-prop name :params)))
           (args (loop for i below nargs collect (grv "param" :imm i))))
      (grv-root (grv "store" (grv "state0" :imm 0) (grv "const" :imm 0)
                     (grv-node (grv-kind-number name) (grv-type-number name) 0
                               (or (first args) 0) (or (second args) 0) (or (third args) 0) nargs)
                     :imm 0))
      (grv-expand-graph table (or slot 0))
      (when (fboundp 'grv-p-mark) (grv-p-mark))
      (let ((klist (grv-kind-list)))
        (loop for i below *grv-n* when (or (not (fboundp 'grv-p-mark)) (grv-live-p i))
              sum (funcall kind-cost-fn (car (nth (aref *grv-kind* i) klist)))))))

  (defun grv-op-plan-costs (kinds &optional extra expand)
    "Build a (:costs ALIST :fallback N) spec from proved KINDS, EXTRA (kind . cost) overrides, and EXPAND list."
    (let ((direct nil) (unit nil))
      (dolist (k kinds)
        (when (and (third k) (integerp (second k)) (> (second k) 0))
          (push (cons (first k) (second k)) direct)))
      (dolist (e extra)
        (when (and (integerp (cdr e)) (> (cdr e) 0))
          (let ((hit (assoc (car e) direct :test #'string=)))
            (if hit (setf (cdr hit) (cdr e)) (push (cons (car e) (cdr e)) direct)))))
      (dolist (e direct)
        (when (or (null unit) (< (cdr e) unit)) (setq unit (cdr e))))
      (unless unit (setq unit 1))
      (let ((tbl (copy-list direct))
            (fallback (* 256 unit)))
        (labels ((resolve (name seen)
                   (let ((hit (assoc name tbl :test #'string=)))
                     (cond
                       (hit (cdr hit))
                       ((member name seen :test #'string=) (* 32 unit))
                       (t (let ((spec (cdr (assoc name *grv-expansion-cost-spec* :test #'string=))))
                            (cond
                              ((integerp spec) (* spec unit))
                              ((consp spec) (loop for sub in spec sum (resolve sub (cons name seen))))
                              (t (* 32 unit)))))))))
          (dolist (name expand)
            (unless (assoc name tbl :test #'string=)
              (push (cons name (resolve name nil)) tbl))))
        (list :costs tbl :fallback fallback))))

  (defun grv-op-register-costs (name spec &key leaf-cost leaf-key)
    "Register BACKEND cost table SPEC ((:costs ... :fallback ...) or alist) and make it active."
    (let* ((costs (if (and (consp spec) (eq (car spec) :costs)) (getf spec :costs) spec))
           (fallback (if (and (consp spec) (eq (car spec) :costs)) (getf spec :fallback) 1000))
           (entry (list :name name :id (incf *grv-op-cost-seq*) :costs costs :fallback fallback
                        :leaf-cost leaf-cost :leaf-key leaf-key))
           (hit (assoc name *grv-op-cost-tables* :test #'equal)))
      (if hit (setf (cdr hit) entry) (push (cons name entry) *grv-op-cost-tables*))
      (setq *grv-op-cost-table* entry)))

  (defun grv-op-cost-key ()
    "Cache key for *GRV-OP-PLANS* identifying the active cost table."
    (if *grv-op-cost-table* (getf *grv-op-cost-table* :id) :unit))

  (defun grv-op-cost (op kind)
    "Cost of grvop kind OP (result KIND) under *GRV-OP-COST-TABLE* (1 when no back end registered a cost table).
     Backend costs are shifted by 5 bits with +1 per GRV node so equal-cost ties prefer fewer GRV nodes."
    (declare (ignore kind))
    (if *grv-op-cost-table*
        (let ((c (or (cdr (assoc op (getf *grv-op-cost-table* :costs) :test #'string=))
                     (getf *grv-op-cost-table* :fallback) 1)))
          (+ (ash c 5) 1))
        1))

  (defun grv-op-leaf-cost (expr kind)
    "Scaled constant leaf cost under *GRV-OP-COST-TABLE* (0 when the back end has no leaf-cost hook)."
    (let ((fn (and *grv-op-cost-table* (getf *grv-op-cost-table* :leaf-cost))))
      (if fn (ash (funcall fn expr kind) 5) 0))))

(defmacro with-grv-op-costs (backend &body body)
  "Evaluate BODY with *GRV-OP-COST-TABLE* bound to BACKEND (nil for unit costs, a table plist, or a registered key)."
  `(let ((*grv-op-cost-table*
          (let ((b ,backend))
            (cond ((null b) nil)
                  ((consp b) b)
                  (t (cdr (assoc b *grv-op-cost-tables* :test #'equal)))))))
     ,@body))

(defmacro grv-populate-backend-tables (var backend kinds expand &key extra-var leaf-fn leaf-key)
  "Register BACKEND's GRV op cost table from KINDS/EXTRA-VAR/EXPAND and populate its expand table VAR."
  `(progn
     (eval-when (:compile-toplevel :load-toplevel :execute)
       (grv-op-register-costs ,backend
                              (grv-op-plan-costs ',kinds
                                                 ,(when extra-var `(and (boundp ',extra-var) (symbol-value ',extra-var)))
                                                 ',expand)
                              ,@(when leaf-fn `(:leaf-cost (and (fboundp ',leaf-fn) (symbol-function ',leaf-fn))))
                              ,@(when leaf-key `(:leaf-key ,leaf-key))))
     (grv-populate-expand-table ,var ,backend ,@expand)))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (let ((syms '(*grv-expansions* *grv-bounded-expansions* grv-expansion-kinds grv-all-expansion-kinds
                defgrv-expand defgrv-expand-bounded grvx-minmax grvx-minmax64 *grvx-q* grvx-udivrem
                grvx-abs grvx-pow2-shift grvx-udivrem64 grvx-abs64 grvx-pow2-shift64 grvx-swap *grvx-e* *grvx-r*
                grvx-sel grvx-norm grvx-div-step grvx-fdiv grvx-ffma grvx-isqrt-step grvx-fsqrt grvx-u2f
                grvx-fex2 grvx-flg2 grvx-ftrig *grv-exact-expand-buf* grv-exact-expand-fill
                grv-fapprox-exact-ok-p grv-fapprox-exact-form grv-flush-fapprox-form grv-expand-case grv-expand
                grv-build-expand-table grv-make-expand-table grv-register-expand grv-define-expand-table
                grv-populate-expand-table grv-expand-set grv-populate-backend-tables
                *grv-op-cost-table* *grv-op-cost-tables* grv-op-expand-cost grv-op-plan-costs
                grv-op-register-costs grv-op-cost-key grv-op-cost grv-op-leaf-cost with-grv-op-costs)))
    (export syms :core)
    (when (find-package :isel)
      (export syms :isel))))
