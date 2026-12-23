;;;; float.lisp - IEEE 754 floating point: bit views and the IEEE primitives.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Every float semantics of the kit (x86 SSE/AVX, the PowerPC FPU and VMX,
;;;; the SPU, SPIR-V, the RSX programs, the R5900 FPU and the VUs) is written
;;;; with the primitives of this file, on bit patterns (docs/float.md). Each
;;;; primitive is an IEEE 754-2019 operation [IEEE754], exactly; what an ISA
;;;; does differently (its NaNs, flush to zero, clamping, its own min/max) is
;;;; an explicit rule around the primitive in the ISA's own file.
;;;;
;;;; A primitive is a macro: its format (a constant keyword) and its rounding
;;;; mode (a constant keyword, or an expression of the state giving 0..4) are
;;;; resolved when it expands, to the exact reference implementation below
;;;; (the IEEE-* functions: integers only, every rounding mode, the exception
;;;; flags with either tininess rule, subnormals). ctil recognizes the
;;;; primitives by name before they expand, and lowers the round-to-nearest
;;;; f32/f64 arithmetic, conversions and comparisons to the host's C floats
;;;; (docs/ctil.md, "Floats"); everything else lowers from the reference.

(in-package :core)

;; IEEE 754 without traps, as ctil and the C it emits compute: overflow gives
;; an infinity, invalid operations a NaN (ECL traps by default)
#+ecl (eval-when (:compile-toplevel :load-toplevel :execute) (ext:trap-fpe t nil))

(defun f32-bits (x)
  "the IEEE single bits of X, as (unsigned-byte 32)"
  #+ctil (%float-bits (float x 1.0))
  #-ctil (si:single-float-bits (float x 1.0)))

(defun bits-f32 (u)
  "the single float whose IEEE bits are U"
  #+ctil (%bits-float (ldb (byte 32 0) u) nil)
  #-ctil (si:bits-single-float (ldb (byte 32 0) u)))

(defun f64-bits (x)
  "the IEEE double bits of X, as (unsigned-byte 64)"
  #+ctil (%float-bits (float x 1d0))
  #-ctil (si:double-float-bits (float x 1d0)))

(defun bits-f64 (u)
  "the double float whose IEEE bits are U"
  #+ctil (%bits-float (ldb (byte 64 0) u) t)
  #-ctil (si:bits-double-float (ldb (byte 64 0) u)))

(defun f32-round-half-up (x)
  "the whole number nearest to the single X, 0 to under 2^32, a half upward. From 2^23 on X is whole already, and
   X + 0.5 is no single: it would round to an even number, 2^24 - 1 to 2^24"
  (declare (type single-float x))
  (the (unsigned-byte 32) (floor (if (< x 8388608.0) (+ x 0.5) x))))

;;; Half precision (IEEE binary16), as bits: Common Lisp has no half floats.

(defun f16-bits (x)
  "the binary16 bits of the single X (float bits), rounded to nearest even:
   too large a magnitude gives an infinity, a NaN a quiet NaN, a value below
   the smallest denormal a zero of its sign"
  (declare (type (unsigned-byte 32) x))
  (let ((sign (ash (ldb (byte 1 31) x) 15)) (e (ldb (byte 8 23) x)) (m (ldb (byte 23 0) x)))
    (cond ((= e 255) (logior sign #x7C00 (if (= m 0) 0 #x200)))
          ((>= e 143) (logior sign #x7C00))               ; >= 2^16: beyond 65504 rounds up
          (t
           ;; the value as an integer number of 2^-24 units, rounded to even
           (let* ((full (if (= e 0) m (logior m #x800000)))
                  ;; normal f16 (e >= 113): drop 13 bits; a denormal: units of 2^-24
                  (h (cond ((> e 101)
                            (let* ((s (if (>= e 113) 13 (- 126 e)))
                                   (q (ash full (- s)))
                                   (r (ldb (byte s 0) full))
                                   (half (ash 1 (- s 1))))
                              (when (or (> r half) (and (= r half) (logbitp 0 q))) (setq q (+ q 1)))
                              ;; q: the f16 significand with its implicit bit (normal) or a denormal
                              (if (>= e 113)
                                  (+ (ash (- e 112) 10) (- q #x400))  ; may carry into the exponent
                                  q)))
                           (t 0))))
             (logior sign (min h #x7C00)))))))

(defun bits16-f32 (h)
  "the single float bits of the binary16 H (exact)"
  (declare (type (unsigned-byte 16) h))
  (let ((sign (ash (ldb (byte 1 15) h) 31)) (e (ldb (byte 5 10) h)) (m (ldb (byte 10 0) h)))
    (cond ((= e 31) (logior sign #x7F800000 (ash m 13)))
          ((= e 0) (logior sign (f32-bits (* (float m 1.0) (bits-f32 #x33800000)))))  ; m * 2^-24
          (t (logior sign (ash (+ e 112) 23) (ash m 13))))))

;;; ---- formats and rounding modes ---------------------------------------------------------
;;;
;;; A format is an encoding and a rounding. The encoding: the exponent and
;;; fraction widths (WE, WM), and whether the integer bit is stored. The
;;; rounding: the precision and the exponent range of a result. An IEEE
;;; interchange format rounds to its own precision and range.
;;;
;;; The 680x0's extended format (M68000PM 1.6.2) stores the integer bit. Its
;;; biased exponent 0 is 2^-bias, not 2^(1-bias): the integer bit may be 1
;;; there (a normal number), and a denormal is 0.f * 2^-bias. An infinity's
;;; integer bit is 0. (QEMU target/m68k selects the same rules:
;;; floatx80_pseudo_denormal_valid, floatx80_default_inf_int_bit_is_zero.)
;;; A result rounded to single or double precision (the FPCR's rounding
;;; precision, the FSxxx/FDxxx instructions) keeps this encoding, but has
;;; the precision and the exponent range of binary32 or binary64: Motorola's
;;; M68040 FPSP denormalizes it at sgl_thresh $3F81 and dbl_thresh $3C01
;;; (round.S, denorm) and gives an overflow the largest single or double
;;; (util.S, ovf_res). [FPSP040] :ext68k/sgl rounds to single precision in
;;; the extended exponent range: FSGLMUL and FSGLDIV (M68000PM 4, QEMU's
;;; fsglmul/fsgldiv helpers). :ext68k/p53 rounds to 53 bits in the
;;; extended exponent range, which holds a 53-bit format's: the Alpha's VAX
;;; G and D arithmetic computes in :ext68k/p53, and its F arithmetic in :ext68k/sgl
;;; (src/isa/alpha/vax.lisp); the VAX exponent range is a rule of each ISA.
;;;
;;; The x87's double extended format ([SDM] Vol. 2A, FLD and FXAM's
;;; classes; the 80-bit register layout of Vol. 1, 4.2.2 *(unverified)*)
;;; also stores the integer bit, but its exponents are IEEE's: biased
;;; exponent 0 is 2^(1-bias), as exponent 1, and holds the denormals
;;; (integer bit 0) and the pseudo-denormals (integer bit 1, read as the
;;; normal value of exponent 1); an infinity's integer bit is 1. Its
;;; least normal value is 2^-16382 and its least denormal 2^-16445. A
;;; result is canonical: a denormal has exponent 0. :ext80 rounds to its 64
;;; bits; :ext80/p24 and :ext80/p53 to 24 and 53 bits in the extended
;;; exponent range, as the x87's precision control does (FCW.PC). The
;;; unnormals and pseudo-NaNs, which the x87 refuses as operands, are the
;;; ISA's rule (src/isa/x86/x87.lisp).
;;;
;;; :ext144 is :ext80's layout with a 128-bit significand: a sign, a 15-bit
;;; exponent with IEEE's rules (exponent 0 holds the denormals), a stored
;;; integer bit and 127 fraction bits, 144 bits in all, so its values and
;;; its intermediate results are of the kit's 256-bit class. It is the
;;; register of no ISA: an ISA computes in it what its manual gives only an
;;; accuracy for, to well within that bound, then rounds once to its own
;;; format (the x87's transcendental instructions, src/isa/x86/x87.lisp).
;;;
;;; The reference functions take the format as one integer (FLOAT-DESC), a
;;; constant wherever a primitive is written, so ctil specialises each
;;; function per format and folds the fields. A rounding mode is 0..4.

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *float-formats*
    '((:f16 5 10) (:bf16 8 7) (:f32 8 23) (:f64 11 52)
      (:ext68k 15 63) (:ext68k/24 15 63) (:ext68k/53 15 63) (:ext68k/sgl 15 63)
      (:ext68k/p53 15 63) (:ext80 15 63) (:ext80/p24 15 63) (:ext80/p53 15 63) (:ext144 15 127)
      (:f11 5 6) (:f10 5 5)
      (:ext82 17 63) (:ext82/p24 17 63) (:ext82/p53 17 63) (:ext82/s 17 63) (:ext82/d 17 63)
      (:ext82/x 17 63) (:ext82/x24 17 63) (:ext82/x53 17 63) (:e15m23 15 23) (:e15m52 15 52))
    "each format keyword with its exponent and fraction widths (the fraction
     without a stored integer bit). :f11 and :f10 are the magnitudes of the
     unsigned small floats of the texel formats (B10G11R11_UFLOAT's fields,
     src/core/texfmt.lisp TEXFMT-F32-UF): binary16's exponent over 6 and 5
     bits of fraction, the sign bit above them always 0 there")
  (defparameter *float-format-rules*
    '((:ext68k :explicit t) (:ext68k/24 :explicit t :round :f32) (:ext68k/53 :explicit t :round :f64)
      (:ext68k/sgl :explicit t :precision 24) (:ext68k/p53 :explicit t :precision 53)
      (:ext80 :explicit :ieee) (:ext80/p24 :explicit :ieee :precision 24)
      (:ext80/p53 :explicit :ieee :precision 53) (:ext144 :explicit :ieee)
      (:ext82 :explicit :ieee) (:ext82/p24 :explicit :ieee :precision 24)
      (:ext82/p53 :explicit :ieee :precision 53) (:ext82/s :explicit :ieee :round :f32)
      (:ext82/d :explicit :ieee :round :f64) (:ext82/x :explicit :ieee :round :ext80)
      (:ext82/x24 :explicit :ieee :round :e15m23) (:ext82/x53 :explicit :ieee :round :e15m52))
    "the rules of the formats that are not interchange formats: :explicit,
     the integer bit is stored, with the 680x0's rules (t) or with IEEE's
     exponents, the x87's (:ieee); :round, the
     interchange format whose precision and exponent range a result is
     rounded to; :precision, a precision less than the encoding's, with the
     encoding's own exponent range")
  (defparameter *rounding-modes* '(:rne :rna :rtz :rup :rdn)
    "the rounding modes in the order of their codes 0..4: to nearest ties to even,
     to nearest ties away, toward zero, toward +infinity, toward -infinity")
  (defun float-format (fmt)
    "(we wm) of the format keyword FMT"
    (or (cdr (assoc fmt *float-formats*)) (error "~S is not a float format" fmt)))
  (defun float-rule (fmt key)
    "the rule KEY of the format FMT (*float-format-rules*), or nil"
    (float-format fmt)
    (getf (cdr (assoc fmt *float-format-rules*)) key))
  (defun float-sign-bit (fmt)
    "the position of FMT's sign bit (its width less 1)"
    (destructuring-bind (we wm) (float-format fmt)
      (+ we wm (if (float-rule fmt :explicit) 1 0))))
  (defun float-desc (fmt)
    "FMT as the integer the reference functions take: WE in bits 0-4, WM in
     5-11, 1 in bit 12 for a stored integer bit, the rounding precision in
     13-19 (0 for 128, a wide format's: IEEE-P/W), the exponent width of the
     rounding range in 20-24, 1 in bit 25 for IEEE's exponents with a stored
     integer bit (:explicit :ieee)"
    (destructuring-bind (we wm) (float-format fmt)
      (destructuring-bind (rwe rwm)
          (let ((r (float-rule fmt :round)) (p (float-rule fmt :precision)))
            (cond (r (float-format r)) (p (list we (1- p))) (t (list we wm))))
        (logior we (ash wm 5) (ash (if (float-rule fmt :explicit) 1 0) 12) (ash (mod (1+ rwm) 128) 13) (ash rwe 20)
                (ash (if (eq (float-rule fmt :explicit) :ieee) 1 0) 25)))))
  (defun rounding-form (rm)
    "the code of the rounding mode keyword RM, or RM itself: an expression giving 0..4"
    (if (keywordp rm)
        (or (position rm *rounding-modes*) (error "~S is not a rounding mode" rm))
        rm))
  (defun float-wide-p (fmt)
    "a format whose values pass 128 bits (:ext144), whose primitives are the wide twins of the reference"
    (> (float-sign-bit fmt) 127))
  ;; The reference functions come in two families (DEFIEEE): each as written, for the formats of at
  ;; most 128 bits, and its wide twin NAME/W, for :ext144, whose values and intermediates are of the
  ;; 256-bit class. A function ctil keeps generic (past its constant specialisations) would otherwise
  ;; give every format the 256-bit class of the one wide format; so a narrow format's code is the
  ;; same with :ext144 as without it.
  (defparameter *ieee-family*
    '(ieee-nan-p ieee-snan-p ieee-inf-p ieee-zero-p ieee-subnormal-p ieee-dnan ieee-inf ieee-zero ieee-sig
      ieee-exp ieee-snan-flags ieee-canon ieee-tiny-after ieee-encode ieee-round ieee-add-parts ieee-add
      ieee-sub ieee-mul ieee-div ieee-sqrt ieee-fma ieee-fma-scale ieee-rem ieee-round-int ieee-cvt ieee-from-int ieee-to-int
      ieee-order ieee-cmp ieee-minmax)
    "the reference functions DEFIEEE defines with a wide twin")
  (defun ieee-wide-name (name)
    "the wide twin of the reference function NAME"
    (intern (concatenate 'string (symbol-name name) "/W") (symbol-package name)))
  (defun ieee-ref (wide name)
    "the reference function NAME of the narrow family, or its wide twin when WIDE"
    (if wide (ieee-wide-name name) name))
  (defun ieee-resolve (form wide)
    "FORM, a body of DEFIEEE, for the wide family (WIDE t) or the narrow one: (IEEE-PICK wide narrow)
     its family's form, (IEEE-W x) and (IEEE-SHL x n) of that class, and in the wide family IEEE-P as
     IEEE-P/W and a call of the family its twin's"
    (cond ((atom form) form)
          ((eq (car form) 'ieee-pick) (ieee-resolve (if wide (second form) (third form)) wide))
          ((and wide (eq (car form) 'ieee-p)) (cons 'ieee-p/w (mapcar (lambda (f) (ieee-resolve f wide)) (cdr form))))
          ((eq (car form) 'ieee-w)
           (let ((x (ieee-resolve (second form) wide))) (if wide (list 'the '(unsigned-byte 256) x) x)))
          ((eq (car form) 'ieee-shl)
           (let ((x (ieee-resolve (second form) wide)) (n (ieee-resolve (third form) wide)))
             (if wide (list 'ash (list 'wrap 256 x) n) (list 'ash x n))))
          ((consp (car form))                     ; a binding list, a COND clause
           (cons (ieee-resolve (car form) wide) (mapcar (lambda (f) (ieee-resolve f wide)) (cdr form))))
          (t (cons (if (and wide (member (car form) *ieee-family*)) (ieee-wide-name (car form)) (car form))
                   (mapcar (lambda (f) (ieee-resolve f wide)) (cdr form)))))))

(defmacro defieee (name params &body body)
  "the reference function NAME and its wide twin NAME/W (*ieee-family*)"
  `(progn (defun ,name ,params ,@(ieee-resolve body nil))
          (defun ,(ieee-wide-name name) ,params ,@(ieee-resolve body t))))

;;; ---- the reference: fields, classes, constants ------------------------------------------

(defmacro ieee-we (f) `(ldb (byte 5 0) ,f))
(defmacro ieee-wm (f) `(ldb (byte 7 5) ,f))
(defmacro ieee-fx (f) "1 if the integer bit is stored" `(ldb (byte 1 12) ,f))
(defmacro ieee-p (f) "the rounding precision (of at most 127 bits: IEEE-P/W in the wide family)" `(ldb (byte 7 13) ,f))
(defmacro ieee-p/w (f) "the rounding precision, of up to 128 bits (stored as 0)"
  (let ((p (gensym "P"))) `(let ((,p (ldb (byte 7 13) ,f))) (if (= ,p 0) 128 ,p))))
(defmacro ieee-rwe (f) "the exponent width of the rounding range" `(ldb (byte 5 20) ,f))
(defmacro ieee-xi (f) "1 if the integer bit is stored with IEEE's exponents (the x87's)" `(ldb (byte 1 25) ,f))
(defmacro ieee-fx68 (f) "1 if exponent 0 is 2^-bias (the 680x0's stored integer bit)"
  `(logand (ieee-fx ,f) (- 1 (ieee-xi ,f))))
(defmacro ieee-signpos (f) `(+ (ieee-we ,f) (ieee-wm ,f) (ieee-fx ,f)))
(defmacro ieee-sign (f x) `(bit-at ,x (ieee-signpos ,f)))
(defmacro ieee-biased (f x) `(bit-field ,x (+ (ieee-wm ,f) (ieee-fx ,f)) (ieee-we ,f)))
(defmacro ieee-frac (f x) `(bit-field ,x 0 (ieee-wm ,f)))
;; Both exponent widths occupy five bits in the format descriptor. Use a
;; bounded field of ones so a dynamic width does not widen the arithmetic.
(defmacro ieee-maxb (f) "the biased exponent of the infinities and NaNs" `(bit-field #xFFFFFFFF 0 (ieee-we ,f)))
(defmacro ieee-bias (f) `(ash (ieee-maxb ,f) -1))
(defmacro ieee-magnitude (f x) `(bit-field ,x 0 (ieee-signpos ,f)))
;; In a DEFIEEE body, resolved by its family before it expands (IEEE-RESOLVE): (IEEE-PICK wide narrow)
;; the form of the family; (IEEE-W form), FORM of the 256-bit class in the wide family (its values and
;; exact intermediates are); (IEEE-SHL x n), X (0 or more) shifted left N bits there in that class (a
;; field of the encoding past bit 127: a sign, an exponent). Nowhere else.
(defmacro ieee-pick (wide narrow) (declare (ignore wide narrow)) (error "IEEE-PICK outside a DEFIEEE body"))
(defmacro ieee-w (form) (declare (ignore form)) (error "IEEE-W outside a DEFIEEE body"))
(defmacro ieee-shl (x n) (declare (ignore x n)) (error "IEEE-SHL outside a DEFIEEE body"))

(defieee ieee-nan-p (f x)
  (and (= (ieee-biased f x) (ieee-maxb f)) (/= (ieee-frac f x) 0)))
(defieee ieee-snan-p (f x)
  (and (ieee-nan-p f x) (= (bit-at x (- (ieee-wm f) 1)) 0)))
(defieee ieee-inf-p (f x)
  (and (= (ieee-biased f x) (ieee-maxb f)) (= (ieee-frac f x) 0)))
(defieee ieee-zero-p (f x)
  "a zero; with a stored integer bit, also an unnormal zero (a nonzero
   exponent, a zero significand)"
  (if (= (ieee-fx f) 0)
      (= (ieee-magnitude f x) 0)
      (and (/= (ieee-biased f x) (ieee-maxb f)) (= (bit-field x 0 (+ (ieee-wm f) 1)) 0))))
(defieee ieee-subnormal-p (f x)
  (and (= (ieee-biased f x) 0) (/= (ieee-frac f x) 0)
       (or (= (ieee-fx f) 0) (= (bit-at x (ieee-wm f)) 0))))

;; the kit's default NaN: sign 0, the quiet bit only (and the integer bit
;; where it is stored)
(defieee ieee-dnan (f)
  (logior (ieee-shl (ieee-maxb f) (+ (ieee-wm f) (ieee-fx f))) (ash (ieee-fx f) (ieee-wm f))
          (ash 1 (- (ieee-wm f) 1))))
;; an infinity's integer bit is 0 in the 680x0's format, 1 in the x87's
(defieee ieee-inf (f sign)
  (logior (ieee-shl sign (ieee-signpos f)) (ieee-shl (ieee-maxb f) (+ (ieee-wm f) (ieee-fx f)))
          (ash (ieee-xi f) (ieee-wm f))))
(defieee ieee-zero (f sign) (ieee-shl sign (ieee-signpos f)))

;; a finite value is (-1)^sign * sig * 2^exp
(defieee ieee-sig (f x)
  (cond ((= (ieee-fx f) 1) (bit-field x 0 (+ (ieee-wm f) 1)))
        ((= (ieee-biased f x) 0) (ieee-frac f x))
        (t (logior (ieee-frac f x) (ash 1 (ieee-wm f))))))
(defieee ieee-exp (f x)
  (- (if (= (ieee-fx68 f) 1) (ieee-biased f x) (max (ieee-biased f x) 1)) (ieee-bias f) (ieee-wm f)))

;; the exception flags, as a mask
(defconstant +fflag-invalid+ 1)
(defconstant +fflag-divzero+ 2)
(defconstant +fflag-overflow+ 4)
(defconstant +fflag-underflow+ 8)
(defconstant +fflag-inexact+ 16)

;; OUT selects what a reference function returns: 0 the result's bits, 1 the
;; flags with tininess detected after rounding, 2 the flags with tininess
;; detected before rounding (IEEE 754-2019, 7.5)
(defmacro ieee-result (f out bits flags)
  `(if (= ,out 0) (ldb (byte (+ (ieee-signpos ,f) 1) 0) ,bits) ,flags))

;; the invalid flag if A or B (if given) is a signaling NaN
(defieee ieee-snan-flags (f a b)
  (if (or (ieee-snan-p f a) (ieee-snan-p f b)) +fflag-invalid+ 0))

(defieee ieee-canon (f x)
  "X, exact, with its integer bit set where the exponent allows it: an
   unnormal (a stored integer bit of 0 above the least exponent)
   normalized, an unnormal zero a zero. Other formats: X."
  (if (or (= (ieee-fx f) 0) (ieee-nan-p f x) (ieee-inf-p f x))
      x
      (let* ((wm (ieee-wm f)) (b (ieee-biased f x)) (m (bit-field x 0 (+ wm 1))))
        (cond ((= m 0) (ieee-zero f (ieee-sign f x)))
              ((= (ieee-xi f) 1)
               ;; IEEE's exponents: exponent 0 is exponent 1; a value that stays below 2^63 units
               ;; of the least exponent is a denormal (exponent 0)
               (let* ((b1 (max b 1)) (n (min (- b1 1) (- (+ wm 1) (integer-length m)))) (m2 (ash m n)))
                 (logior (ieee-shl (ieee-sign f x) (ieee-signpos f))
                         (ieee-shl (if (logbitp wm m2) (- b1 n) 0) (+ wm 1)) m2)))
              (t
               (let ((n (min b (- (+ wm 1) (integer-length m)))))
                 (logior (ieee-shl (ieee-sign f x) (ieee-signpos f)) (ieee-shl (- b n) (+ wm 1))
                         (ash m n))))))))

;;; ---- rounding ---------------------------------------------------------------------------

(defun ieee-inc (rm sign lsb rbit sticky)
  "1 if a magnitude cut after its bit LSB, with the round bit RBIT and the
   sticky bit STICKY below, rounds up in magnitude in the mode RM"
  (declare (type u3 rm) (type u1 sign lsb rbit sticky))
  (case rm
    (0 (logand rbit (logior sticky lsb)))
    (1 rbit)
    (2 0)
    (3 (logand (logior rbit sticky) (- 1 sign)))
    (t (logand (logior rbit sticky) sign))))

(defieee ieee-tiny-after (p rm sign e emin sig)
  "for a value of leading bit 2^E below 2^EMIN: 1 if it stays below 2^EMIN
   when rounded to the precision P with an unbounded exponent"
  (if (< e (- emin 1))
      1
      (let ((s (- (integer-length sig) p)))
        (if (<= s 0)
            1
            (let* ((q (ash sig (- s)))
                   (rbit (bit-at sig (- s 1)))
                   (sticky (b2i (/= (bit-field sig 0 (- s 1)) 0)))
                   (q2 (ieee-w (+ q (ieee-inc rm sign (bit-at q 0) rbit sticky)))))
              (b2i (< q2 (ieee-shl 1 p))))))))

(defieee ieee-encode (f sign u q)
  "the bits of (-1)^SIGN * Q * 2^U (Q > 0), a value the format's encoding
   holds exactly"
  (let* ((wm (ieee-wm f)) (fx (ieee-fx f)) (bias (ieee-bias f))
         ;; the exponent of the leading bit, or the least normal one (a subnormal)
         (ee (max (+ u (integer-length q) -1) (- 1 (ieee-fx68 f) bias)))
         (m (ash q (- u (- ee wm)))))
    (logior (ieee-shl sign (ieee-signpos f))
            (if (= fx 1)
                ;; IEEE's exponents: a denormal (integer bit 0) has exponent 0
                (logior (ieee-shl (if (and (= (ieee-xi f) 1) (not (logbitp wm m))) 0 (+ ee bias)) (+ wm 1)) m)
                ;; a normal m carries its leading bit into the exponent field
                (+ (ash (+ ee bias -1) wm) m)))))

(defieee ieee-round (f rm sign exp sig out)
  "the value (-1)^SIGN * SIG * 2^EXP rounded to the format's precision and
   exponent range in the mode RM: its bits, or its flags (OUT). Bit 0 of an
   inexact SIG may stand for all the bits below it (a sticky bit) when SIG
   has at least p+2 bits."
  (let* ((p (ieee-p f))
         (rbias (ash (bit-field #xFFFFFFFF 0 (ieee-rwe f)) -1))
         (own (= (ieee-rwe f) (ieee-we f)))
         (emin (if own (- 1 (ieee-fx68 f) (ieee-bias f)) (- 1 rbias)))   ; the least normal exponent
         (emax (if own (ieee-bias f) rbias))
         (len (integer-length sig))
         (e (+ exp len -1))                             ; the exponent of the leading bit
         (tiny (< e emin))
         (keep (if tiny (max -1 (- p (- emin e))) p))   ; the significant bits kept
         (s (- len keep))
         (q (ash sig (- s)))
         (rbit (if (> s 0) (bit-at sig (- s 1)) 0))
         (sticky (if (> s 1) (b2i (/= (bit-field sig 0 (- s 1)) 0)) 0))
         (inexact (logior rbit sticky))
         (q2 (ieee-w (+ q (ieee-inc rm sign (bit-at q 0) rbit sticky))))
         ;; the result is q2 * 2^u: a tiny one in units of the least
         ;; subnormal of the precision (also when even its round bit is
         ;; below the value: keep -1)
         (u (if tiny (- emin p -1) (+ exp s))))
    (cond
      ;; At full precision with an implicit leading bit, Q2 already has
      ;; the encoding's scale. Its leading bit adds one to the exponent,
      ;; or two on a rounding carry. Leave room for that carry.
      ((and own (not tiny) (< e emax) (/= sig 0)
            (= (ieee-fx f) 0) (= p (+ (ieee-wm f) 1)))
       (ieee-result f out
                    (logior (ieee-shl sign (ieee-signpos f))
                            (+ (ieee-shl (+ e (ieee-bias f) -1) (ieee-wm f)) q2))
                    (if (= inexact 0) 0 +fflag-inexact+)))
      ((> (+ u (integer-length q2) -1) emax)
        ;; overflow: infinity, or the largest finite value where the mode rounds down
        (ieee-result f out
                     (if (= (ieee-inc rm sign 0 1 1) 1)
                         (ieee-inf f sign)
                         (ieee-encode f sign (- emax p -1) (- (ieee-shl 1 p) 1)))
                     (logior +fflag-overflow+ +fflag-inexact+)))
      (t
        (ieee-result f out
                     (if (= q2 0) (ieee-zero f sign) (ieee-encode f sign u q2))
                     (if (= inexact 0)
                         0
                         (logior +fflag-inexact+
                                 (if (and tiny (or (= out 2) (= (ieee-tiny-after p rm sign e emin sig) 1)))
                                     +fflag-underflow+
                                     0))))))))

;;; ---- arithmetic -------------------------------------------------------------------------

(defieee ieee-add-parts (f rm sa ea ma sb eb mb out)
  "(-1)^SA * MA * 2^EA + (-1)^SB * MB * 2^EB rounded (MA and MB may be 0 and
   have up to 2p bits: an exact product, for the fused multiply-add; up to
   p bits in a format of more than 60)"
  (cond
    ((and (= ma 0) (= mb 0))
     ;; an exact zero sum of zeros: -0 for -0 + -0, or any in round to -infinity
     (ieee-result f out (ieee-zero f (if (= rm 4) (logior sa sb) (logand sa sb))) 0))
    ((= ma 0) (ieee-round f rm sb eb mb out))
    ((= mb 0) (ieee-round f rm sa ea ma out))
    (t
     ;; Each input fits W bits. When the exponent gap fits the remaining
     ;; space, align the exact integers directly. Only a wider gap needs
     ;; normalization before deciding which low bits to fold into sticky.
     (let* ((w (let ((w2 (* 2 (+ (ieee-wm f) 1)))) (if (> w2 120) (+ (ieee-wm f) 1) w2)))
            (lim (- (ieee-pick 254 126) w))
            (xa (ieee-w ma)) (xb (ieee-w mb)) (ya ea) (yb eb))
       (when (or (> (- ea eb) lim) (> (- eb ea) lim))
         (let ((na (- w (integer-length ma))) (nb (- w (integer-length mb))))
           (setq xa (ash xa na) xb (ash xb nb) ya (- ea na) yb (- eb nb))))
       (when (< ya yb)                                  ; a: the larger exponent
         (rotatef xa xb) (rotatef ya yb) (rotatef sa sb))
       (let ((d (- ya yb)) (big 0) (small 0) (e 0))
         (if (<= d lim)
             (setq big (ash xa d) small xb e yb)
             (let ((k (- d lim)))
               (setq big (ash xa (+ lim 1))
                     small (if (>= k w)
                               1
                               (logior (ash (ash xb (- k)) 1) (b2i (/= (bit-field xb 0 k) 0))))
                     e (- ya lim 1))))
         (if (= sa sb)
             (ieee-round f rm sa e (+ big small) out)
             (cond ((> big small) (ieee-round f rm sa e (- big small) out))
                   ((< big small) (ieee-round f rm sb e (- small big) out))
                   (t (ieee-result f out (ieee-zero f (b2i (= rm 4))) 0)))))))))

(defieee ieee-add (f rm a b out)
  "A + B"
  (cond ((or (ieee-nan-p f a) (ieee-nan-p f b))
         (ieee-result f out (ieee-dnan f) (ieee-snan-flags f a b)))
        ((ieee-inf-p f a)
         (if (and (ieee-inf-p f b) (/= (ieee-sign f a) (ieee-sign f b)))
             (ieee-result f out (ieee-dnan f) +fflag-invalid+)
             (ieee-result f out a 0)))
        ((ieee-inf-p f b) (ieee-result f out b 0))
        (t (ieee-add-parts f rm (ieee-sign f a) (ieee-exp f a) (ieee-sig f a)
                           (ieee-sign f b) (ieee-exp f b) (ieee-sig f b) out))))

(defieee ieee-sub (f rm a b out)
  "A - B: A + (-B), but a NaN B stays as it is"
  (ieee-add f rm a (if (ieee-nan-p f b) b (logxor b (ieee-shl 1 (ieee-signpos f)))) out))

(defieee ieee-mul (f rm a b out)
  "A * B"
  (let ((s (logxor (ieee-sign f a) (ieee-sign f b))))
    (cond ((or (ieee-nan-p f a) (ieee-nan-p f b))
           (ieee-result f out (ieee-dnan f) (ieee-snan-flags f a b)))
          ((or (ieee-inf-p f a) (ieee-inf-p f b))
           (if (or (ieee-zero-p f a) (ieee-zero-p f b))
               (ieee-result f out (ieee-dnan f) +fflag-invalid+)
               (ieee-result f out (ieee-inf f s) 0)))
          ((or (ieee-zero-p f a) (ieee-zero-p f b))
           (ieee-result f out (ieee-zero f s) 0))
          (t (ieee-round f rm s (+ (ieee-exp f a) (ieee-exp f b))
                         (ieee-w (* (ieee-sig f a) (ieee-sig f b))) out)))))

(defun ieee-quotient (x y n)
  "floor(X * 2^N / Y) * 2, plus 1 if the division leaves a remainder: long
   division, 56 bits a step, for Y below 2^64 (a wide format's quotient)"
  (let* ((q (floor x y)) (r (- x (* q y))) (d n))
    (declare (type (unsigned-byte 96) q) (type u64 r))   ; q: p+8 bits, r below Y
    (loop while (> d 0)
          do (let* ((k (min d 56)) (z (ash r k)) (qq (floor z y)))
               (setq q (+ (ash q k) qq) r (- z (* qq y)) d (- d k))))
    (logior (ash q 1) (b2i (/= r 0)))))

(defun ieee-quotient-wide (x y n)
  "floor(X * 2^N / Y) * 2, plus 1 if the division leaves a remainder: one
   bit a step, for X and Y of the same length, below 2^128 (the quotient of
   a format of more than 64 bits)"
  (let ((q (if (>= x y) 1 0)) (r (if (>= x y) (- x y) x)))
    (declare (type (unsigned-byte 192) q) (type (unsigned-byte 129) r))   ; q: p+8 bits, r below Y
    (dotimes (i n)
      (setq r (* 2 r) q (* 2 q))
      (when (>= r y) (setq r (- r y) q (+ q 1))))
    (logior (ash q 1) (b2i (/= r 0)))))

(defieee ieee-div (f rm a b out)
  "A / B"
  (let ((s (logxor (ieee-sign f a) (ieee-sign f b))))
    (cond ((or (ieee-nan-p f a) (ieee-nan-p f b))
           (ieee-result f out (ieee-dnan f) (ieee-snan-flags f a b)))
          ((or (and (ieee-inf-p f a) (ieee-inf-p f b))
               (and (ieee-zero-p f a) (ieee-zero-p f b)))
           (ieee-result f out (ieee-dnan f) +fflag-invalid+))
          ((ieee-inf-p f a) (ieee-result f out (ieee-inf f s) 0))
          ((ieee-inf-p f b) (ieee-result f out (ieee-zero f s) 0))
          ((ieee-zero-p f b) (ieee-result f out (ieee-inf f s) +fflag-divzero+))
          ((ieee-zero-p f a) (ieee-result f out (ieee-zero f s) 0))
          (t
           ;; both significands normalized to p bits; the dividend p+7 bits
           ;; further up gives a quotient of p+7 or p+8 bits, then a sticky bit
           (let* ((p (+ (ieee-wm f) 1)) (ma (ieee-sig f a)) (mb (ieee-sig f b))
                  (na (- p (integer-length ma))) (nb (- p (integer-length mb)))
                  (qs (ieee-pick
                                 (ieee-quotient-wide (ash ma na) (ash mb nb) (+ p 7))
                                 (if (> p 56)
                                     (ieee-quotient (ash ma na) (ash mb nb) (+ p 7))
                                     (let* ((x (ash ma (+ na p 7))) (y (ash mb nb))
                                            (q (floor x y)) (r (- x (* q y))))
                                       (logior (ash q 1) (b2i (/= r 0))))))))
             (ieee-round f rm s
                         (- (+ (ieee-exp f a) (- na) (- p) -7 -1) (- (ieee-exp f b) nb))
                         qs out))))))

(defmacro define-ieee-root (name bits)
  "NAME, the root of a radicand wider than 128 bits, its root and remainder of BITS bits"
  `(defun ,name (m sh)
     "isqrt(M * 2^SH) * 2, plus 1 if the root is inexact: two bits of the
      radicand a step, for a radicand wider than 128 bits"
     (let ((root 0) (rem 0) (i (ash (+ (integer-length m) sh 1) -1)))
       (declare (type (unsigned-byte ,bits) root rem))   ; the root p+4 bits, rem at most 2 root
       (loop while (> i 0)
             do (setq i (- i 1))
                (let* ((j (- (* 2 i) sh))
                       (r4 (logior (ash rem 2) (if (>= j -1) (ldb (byte 2 0) (ash m (- j))) 0)))
                       (trial (logior (ash root 2) 1)))
                  (if (>= r4 trial)
                      (setq rem (- r4 trial) root (logior (ash root 1) 1))
                      (setq rem r4 root (ash root 1)))))
       (logior (ash root 1) (b2i (/= rem 0))))))
(define-ieee-root ieee-root 96)          ; p up to 64
(define-ieee-root ieee-root-wide 160)    ; :ext144's 128 bits

(defieee ieee-sqrt (f rm a out)
  "the square root of A"
  (cond ((ieee-nan-p f a) (ieee-result f out (ieee-dnan f) (ieee-snan-flags f a a)))
        ((ieee-zero-p f a) (ieee-result f out (ieee-zero f (ieee-sign f a)) 0))
        ((= (ieee-sign f a) 1) (ieee-result f out (ieee-dnan f) +fflag-invalid+))
        ((ieee-inf-p f a) (ieee-result f out a 0))
        (t
         ;; the significand moved up to 2p+6 or 2p+7 bits, an even exponent:
         ;; its integer root has p+3 or p+4 bits, then a sticky bit
         (let* ((m (ieee-sig f a)) (e (ieee-exp f a))
                (sh (- (* 2 (+ (ieee-wm f) 1)) -6 (integer-length m))))
           (when (oddp (- e sh)) (setq sh (+ sh 1)))
           (ieee-round f rm 0 (- (floor (- e sh) 2) 1)
                       (ieee-pick
                                  (ieee-root-wide m sh)
                                  (if (> (ieee-wm f) 56)
                                      (ieee-root m sh)
                                      (let* ((x (ash m sh)) (r (isqrt x)) (rem (- x (* r r))))
                                        (logior (ash r 1) (b2i (/= rem 0))))))
                       out)))))

(defieee ieee-fma (f rm a b c out)
  "A * B + C with one rounding. Infinity times zero plus a quiet NaN does
   not signal invalid (IEEE 754-2019, 7.2 c, leaves it to the
   implementation; x86 does not)"
  (let ((sp (logxor (ieee-sign f a) (ieee-sign f b))))
    (cond ((or (ieee-nan-p f a) (ieee-nan-p f b) (ieee-nan-p f c))
           (ieee-result f out (ieee-dnan f)
                        (logior (ieee-snan-flags f a b) (ieee-snan-flags f c c))))
          ((and (or (ieee-inf-p f a) (ieee-inf-p f b))
                (or (ieee-zero-p f a) (ieee-zero-p f b)))
           (ieee-result f out (ieee-dnan f) +fflag-invalid+))
          ((or (ieee-inf-p f a) (ieee-inf-p f b))
           (if (and (ieee-inf-p f c) (/= (ieee-sign f c) sp))
               (ieee-result f out (ieee-dnan f) +fflag-invalid+)
               (ieee-result f out (ieee-inf f sp) 0)))
          ((ieee-inf-p f c) (ieee-result f out c 0))
          (t (ieee-add-parts f rm sp (+ (ieee-exp f a) (ieee-exp f b))
                             (* (ieee-sig f a) (ieee-sig f b))
                             (ieee-sign f c) (ieee-exp f c) (ieee-sig f c) out)))))

(defieee ieee-fma-scale (f rm a b c n out)
  "(A * B + C) * 2^N with one rounding: the exact sum scaled, then rounded (Hexagon's sffma :scale,
   QEMU's float32_muladd_scalbn). The special values as IEEE-FMA's; an infinity is not scaled"
  (let ((sp (logxor (ieee-sign f a) (ieee-sign f b))))
    (cond ((or (ieee-nan-p f a) (ieee-nan-p f b) (ieee-nan-p f c))
           (ieee-result f out (ieee-dnan f)
                        (logior (ieee-snan-flags f a b) (ieee-snan-flags f c c))))
          ((and (or (ieee-inf-p f a) (ieee-inf-p f b))
                (or (ieee-zero-p f a) (ieee-zero-p f b)))
           (ieee-result f out (ieee-dnan f) +fflag-invalid+))
          ((or (ieee-inf-p f a) (ieee-inf-p f b))
           (if (and (ieee-inf-p f c) (/= (ieee-sign f c) sp))
               (ieee-result f out (ieee-dnan f) +fflag-invalid+)
               (ieee-result f out (ieee-inf f sp) 0)))
          ((ieee-inf-p f c) (ieee-result f out c 0))
          (t (ieee-add-parts f rm sp (+ (ieee-exp f a) (ieee-exp f b) n)
                             (* (ieee-sig f a) (ieee-sig f b))
                             (ieee-sign f c) (+ (ieee-exp f c) n) (ieee-sig f c) out)))))

(defieee ieee-rem (f a b out)
  "the IEEE remainder A - n*B, n the integer nearest A/B (ties to even): exact"
  (cond ((or (ieee-nan-p f a) (ieee-nan-p f b))
         (ieee-result f out (ieee-dnan f) (ieee-snan-flags f a b)))
        ((or (ieee-inf-p f a) (ieee-zero-p f b))
         (ieee-result f out (ieee-dnan f) +fflag-invalid+))
        ((or (ieee-inf-p f b) (ieee-zero-p f a)) (ieee-result f out (ieee-canon f a) 0))
        (t
         (let* ((ma (ieee-sig f a)) (ea (ieee-exp f a))
                (mb (ieee-sig f b)) (eb (ieee-exp f b))
                (sa (ieee-sign f a)))
           (if (> (+ eb (integer-length mb)) (+ ea (integer-length ma) 1))
               (ieee-result f out (ieee-canon f a) 0)     ; |B| > 2|A|: n = 0
               ;; A and B as integers in units of 2^e0 (B then has at most
               ;; p+1 bits); A mod B reduced up to 64 bits at a time; q0 the
               ;; last partial quotient (its bit 0 is n's)
               (let* ((e0 (min ea eb)) (bb (ieee-w (ash mb (- eb e0)))) (r (ieee-w ma)) (d (- ea e0)) (q0 0))
                 (loop while (> d 0)
                       do (let* ((k (min d 64 (- (ieee-pick 252 124) (ieee-wm f)))) (x (ieee-w (ash r k))))
                            (setq q0 (floor x bb) r (- x (* q0 bb)) d (- d k))))
                 (when (= (- ea e0) 0)
                   (setq q0 (floor r bb) r (- r (* q0 bb))))
                 ;; r in [0, B): the remainder of the nearest n is r or r - B
                 (let ((neg (if (or (> (* 2 r) bb) (and (= (* 2 r) bb) (oddp q0))) 1 0)))
                   (cond ((and (= neg 0) (= r 0)) (ieee-result f out (ieee-zero f sa) 0))
                         ((= neg 0) (ieee-round f 0 sa e0 r out))
                         (t (ieee-round f 0 (- 1 sa) e0 (- bb r) out))))))))))

(defieee ieee-round-int (f rm a out)
  "A rounded to an integral value in the mode RM (roundToIntegral; the flags
   are roundToIntegralExact's: inexact when the value changed). In a format
   that rounds to a lesser precision, the integer is then rounded to it."
  (cond ((ieee-nan-p f a) (ieee-result f out (ieee-dnan f) (ieee-snan-flags f a a)))
        ((or (ieee-inf-p f a) (ieee-zero-p f a)) (ieee-result f out (ieee-canon f a) 0))
        ((>= (ieee-exp f a) 0)
         (if (and (= (ieee-fx f) 0) (= (ieee-p f) (+ (ieee-wm f) 1)))
             (ieee-result f out a 0)
             (ieee-round f rm (ieee-sign f a) (ieee-exp f a) (ieee-sig f a) out)))
        (t
         (let* ((wm (ieee-wm f)) (sign (ieee-sign f a)) (m (ieee-sig f a)) (k (- (ieee-exp f a)))
                (q (if (> k (+ wm 2)) 0 (ash m (- k))))
                (rbit (if (> k (+ wm 2)) 0 (bit-at m (- k 1))))
                (sticky (if (> k (+ wm 2)) 1 (b2i (/= (bit-field m 0 (- k 1)) 0))))
                (q2 (ieee-w (+ q (ieee-inc rm sign (bit-at q 0) rbit sticky))))
                (flags (if (= (logior rbit sticky) 0) 0 +fflag-inexact+)))
           (cond ((= q2 0) (ieee-result f out (ieee-zero f sign) flags))
                 ((= out 0) (ieee-round f rm sign 0 q2 0))
                 (t (logior flags (ieee-round f rm sign 0 q2 out))))))))

;;; ---- conversions ------------------------------------------------------------------------

(defieee ieee-cvt (f g rm a out)
  "A, of the format G, in the format F"
  (cond ((ieee-nan-p g a) (ieee-result f out (ieee-dnan f) (ieee-snan-flags g a a)))
        ((ieee-inf-p g a) (ieee-result f out (ieee-inf f (ieee-sign g a)) 0))
        ((ieee-zero-p g a) (ieee-result f out (ieee-zero f (ieee-sign g a)) 0))
        (t (ieee-round f rm (ieee-sign g a) (ieee-exp g a) (ieee-sig g a) out))))

(defieee ieee-from-int (f rm i out)
  "the integer I (signed as its type says) in the format"
  (if (= i 0)
      (ieee-result f out 0 0)
      (ieee-round f rm (b2i (< i 0)) 0 (abs i) out)))

(defieee ieee-to-int (f rm a lo hi out)
  "A rounded to an integer in the mode RM and saturated to [LO, HI]; 0 for a
   NaN. The flags: invalid for a NaN, an infinity or a value outside
   [LO, HI], else inexact if A was not an integer. |LO|, |HI| < 2^126."
  (cond ((ieee-nan-p f a) (if (= out 0) 0 +fflag-invalid+))
        ((ieee-inf-p f a)
         (if (= out 0) (if (= (ieee-sign f a) 1) lo hi) +fflag-invalid+))
        (t
         (let* ((wm (ieee-wm f)) (sign (ieee-sign f a)) (m (ieee-sig f a)) (e (ieee-exp f a))
                (mag 0) (inexact 0))
           (cond ((= m 0))
                 ((> (+ e (integer-length m)) 126) (setq mag (ash 1 126)))
                 ((>= e 0) (setq mag (ash m e)))
                 (t (let* ((k (- e))
                           (q (if (> k (+ wm 2)) 0 (ash m (- k))))
                           (rbit (if (> k (+ wm 2)) 0 (bit-at m (- k 1))))
                           (sticky (if (> k (+ wm 2)) 1 (b2i (/= (bit-field m 0 (- k 1)) 0)))))
                      (setq inexact (logior rbit sticky)
                            mag (ieee-w (+ q (ieee-inc rm sign (bit-at q 0) rbit sticky)))))))
           (let ((v (if (= sign 1) (- mag) mag)))
             (cond ((< v lo) (if (= out 0) lo +fflag-invalid+))
                   ((> v hi) (if (= out 0) hi +fflag-invalid+))
                   (t (if (= out 0) v (if (= inexact 0) 0 +fflag-inexact+)))))))))

;;; ---- comparisons, minimum and maximum ---------------------------------------------------

(defieee ieee-order (f x)
  "an integer in the order of the non-NaN values X, -0 below +0"
  (let ((c (ieee-canon f x)))
    (if (= (ieee-sign f c) 1) (- -1 (ieee-magnitude f c)) (ieee-magnitude f c))))

(defieee ieee-cmp (f a b pred)
  "1 if A PRED B (0 =, 1 <, 2 <=, 3 unordered), else 0"
  (if (or (ieee-nan-p f a) (ieee-nan-p f b))
      (b2i (= pred 3))
      (let ((x (if (ieee-zero-p f a) 0 (ieee-order f a)))
            (y (if (ieee-zero-p f b) 0 (ieee-order f b))))
        (case pred
          (0 (b2i (= x y)))
          (1 (b2i (< x y)))
          (2 (b2i (<= x y)))
          (t 0)))))

(defieee ieee-minmax (f a b max num out)
  "IEEE 754-2019 minimum (MAX 0) or maximum (MAX 1), NaN-propagating
   (NUM 0), or IEEE 754-2008 minNum/maxNum (NUM 1): a quiet NaN gives the
   other operand, a signaling one a NaN. -0 is below +0 in both."
  (cond ((and (= num 1) (not (ieee-snan-p f a)) (not (ieee-snan-p f b))
              (or (ieee-nan-p f a) (ieee-nan-p f b)) (not (and (ieee-nan-p f a) (ieee-nan-p f b))))
         (ieee-result f out (if (ieee-nan-p f a) b a) 0))
        ((or (ieee-nan-p f a) (ieee-nan-p f b))
         (ieee-result f out (ieee-dnan f) (ieee-snan-flags f a b)))
        (t (let ((lt (< (ieee-order f a) (ieee-order f b))))
             (ieee-result f out (if (= max 0) (if lt a b) (if lt b a)) 0)))))

;;; ---- the primitives ---------------------------------------------------------------------
;;;
;;; Operands and results are bit patterns. FMT is a format keyword
;;; (*float-formats*); RM a rounding mode keyword or an expression giving its
;;; code. A primitive whose IEEE result is a NaN gives (fdefault-nan fmt).
;;; docs/float.md.

(defmacro define-ieee-primitive (name args doc ref &rest ref-args)
  "NAME, a primitive whose FMT and RM arguments resolve when it expands, as a
   call of the reference function REF on (FLOAT-DESC FMT) [RM] REF-ARGS (OUT 0)"
  `(defmacro ,name ,args
     ,doc
     (list* (ieee-ref (float-wide-p fmt) ',ref) (float-desc fmt) ,@(if (member 'rm args) '((rounding-form rm)))
            (list ,@ref-args 0))))

(define-ieee-primitive fadd (fmt rm a b) "A + B, correctly rounded" ieee-add a b)
(define-ieee-primitive fsub (fmt rm a b) "A - B, correctly rounded" ieee-sub a b)
(define-ieee-primitive fmul (fmt rm a b) "A * B, correctly rounded" ieee-mul a b)
(define-ieee-primitive fdiv (fmt rm a b) "A / B, correctly rounded" ieee-div a b)
(define-ieee-primitive fsqrt (fmt rm a) "the square root of A, correctly rounded" ieee-sqrt a)
(define-ieee-primitive frem (fmt a b) "the IEEE remainder of A / B (exact)" ieee-rem a b)
(define-ieee-primitive fround-int (fmt rm a) "A rounded to an integral value in RM (roundToIntegral)"
  ieee-round-int a)
(define-ieee-primitive fmin (fmt a b) "IEEE 754-2019 minimum: a NaN if either is, -0 < +0" ieee-minmax a b 0 0)
(define-ieee-primitive fmax (fmt a b) "IEEE 754-2019 maximum: a NaN if either is, -0 < +0" ieee-minmax a b 1 0)
(define-ieee-primitive fminnum (fmt a b) "IEEE 754-2008 minNum: a quiet NaN gives the other" ieee-minmax a b 0 1)
(define-ieee-primitive fmaxnum (fmt a b) "IEEE 754-2008 maxNum: a quiet NaN gives the other" ieee-minmax a b 1 1)
(define-ieee-primitive int-to-f (fmt rm i) "the integer I (any width, signed as its type) in FMT" ieee-from-int i)
(define-ieee-primitive fcvt-to-int (fmt rm a lo hi)
  "A rounded to an integer in RM, saturated to [LO, HI] (constants); 0 for a NaN"
  ieee-to-int a lo hi)
(define-ieee-primitive fround-parts (fmt rm sign exp sig)
  "the exact value (-1)^SIGN * SIG * 2^EXP (SIG >= 0, an integer) rounded to
   FMT: what an ISA computes exactly in its own way (a scale, a decimal
   conversion) rounds as every primitive does"
  ieee-round sign exp sig)

(defmacro ffma (fmt rm a b c)
  "A * B + C with one rounding (fusedMultiplyAdd). A format of more than 60
   bits of precision (:ext80, :ext82) takes the wide twin: its exact product
   is wider than the narrow family's sum keeps"
  `(,(ieee-ref (or (float-wide-p fmt) (> (second (float-format fmt)) 59)) 'ieee-fma) ,(float-desc fmt)
    ,(rounding-form rm) ,a ,b ,c 0))

(defmacro ffma-scale (fmt rm a b c n)
  "(A * B + C) * 2^N with one rounding (IEEE-FMA-SCALE)"
  `(,(ieee-ref (or (float-wide-p fmt) (> (second (float-format fmt)) 59)) 'ieee-fma-scale) ,(float-desc fmt)
    ,(rounding-form rm) ,a ,b ,c ,n 0))

(defmacro fcvt (to-fmt from-fmt rm a)
  "A, a FROM-FMT value, converted to TO-FMT in RM"
  `(,(ieee-ref (or (float-wide-p to-fmt) (float-wide-p from-fmt)) 'ieee-cvt)
    ,(float-desc to-fmt) ,(float-desc from-fmt) ,(rounding-form rm) ,a 0))

;; the quiet comparisons: 1 or 0
(defmacro feq (fmt a b) "1 if A = B" `(,(ieee-ref (float-wide-p fmt) 'ieee-cmp) ,(float-desc fmt) ,a ,b 0))
(defmacro flt (fmt a b) "1 if A < B" `(,(ieee-ref (float-wide-p fmt) 'ieee-cmp) ,(float-desc fmt) ,a ,b 1))
(defmacro fle (fmt a b) "1 if A <= B" `(,(ieee-ref (float-wide-p fmt) 'ieee-cmp) ,(float-desc fmt) ,a ,b 2))
(defmacro funord (fmt a b) "1 if A or B is a NaN" `(,(ieee-ref (float-wide-p fmt) 'ieee-cmp) ,(float-desc fmt) ,a ,b 3))

(defmacro fcmp-signals (fmt pred a b)
  "1 if the signaling form of the comparison PRED (:eq :lt :le :unord) raises
   invalid on A and B: when either is a NaN"
  (unless (member pred '(:eq :lt :le :unord)) (error "~S is not a comparison" pred))
  (let ((f (float-desc fmt)))
    `(b2i (or (,(ieee-ref (float-wide-p fmt) 'ieee-nan-p) ,f ,a) (,(ieee-ref (float-wide-p fmt) 'ieee-nan-p) ,f ,b)))))

;; sign-bit operations: exact, no exceptions, NaNs included. They expand to
;; the core bit vocabulary with the format's sign mask (a constant), so isel's
;; matcher and the prover see the bit operation (PowerPC's fneg is x86's XOR
;; with the mask)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun float-sign-mask (fmt) (ash 1 (float-sign-bit fmt)))
  (defun float-magnitude-mask (fmt) (1- (float-sign-mask fmt))))
(defmacro fneg (fmt a) `(logxor ,a ,(float-sign-mask fmt)))
(defmacro fabs (fmt a) `(logand ,a ,(float-magnitude-mask fmt)))
(defmacro fcopysign (fmt a b)
  "A's magnitude with B's sign"
  `(logior (logand ,a ,(float-magnitude-mask fmt)) (logand ,b ,(float-sign-mask fmt))))

;; classification: booleans, and the sign bit
(defmacro fnan-p (fmt a) `(,(ieee-ref (float-wide-p fmt) 'ieee-nan-p) ,(float-desc fmt) ,a))
(defmacro fsnan-p (fmt a) `(,(ieee-ref (float-wide-p fmt) 'ieee-snan-p) ,(float-desc fmt) ,a))
(defmacro finf-p (fmt a) `(,(ieee-ref (float-wide-p fmt) 'ieee-inf-p) ,(float-desc fmt) ,a))
(defmacro fzero-p (fmt a) `(,(ieee-ref (float-wide-p fmt) 'ieee-zero-p) ,(float-desc fmt) ,a))
(defmacro fsubnormal-p (fmt a) `(,(ieee-ref (float-wide-p fmt) 'ieee-subnormal-p) ,(float-desc fmt) ,a))
(defmacro fsign (fmt a) `(bit-at ,a ,(float-sign-bit fmt)))  ; core's bit-at

;; the parts of a finite value: (-1)^sign * (fsig fmt a) * 2^(funit-exp fmt a),
;; and the value with its integer bit set where the exponent allows
(defmacro fsig (fmt a) "the significand of the finite A, an integer"
  `(,(ieee-ref (float-wide-p fmt) 'ieee-sig) ,(float-desc fmt) ,a))
(defmacro funit-exp (fmt a) "the exponent of the unit of A's significand (not shade.lisp's FEXP, e^A)"
  `(,(ieee-ref (float-wide-p fmt) 'ieee-exp) ,(float-desc fmt) ,a))
(defmacro fcanon (fmt a)
  "A, exact, normalized where its integer bit is stored (an unnormal); else A"
  `(,(ieee-ref (float-wide-p fmt) 'ieee-canon) ,(float-desc fmt) ,a))

(defmacro fquiet (fmt a) "the NaN A with its quiet bit set (payload kept)"
  `(logior ,a ,(ash 1 (1- (second (float-format fmt))))))
(defmacro fdefault-nan (fmt) "the kit's quiet NaN: sign 0, the quiet bit only"
  (ieee-dnan (float-desc fmt)))
(defmacro finfinity (fmt sign) "the infinity of the sign SIGN (0 or 1)"
  `(,(ieee-ref (float-wide-p fmt) 'ieee-inf) ,(float-desc fmt) ,sign))

;; flush to zero, the non-IEEE rules some ISAs apply: a subnormal input read
;; as a zero of its sign (DAZ), a subnormal result written as one (FTZ)
(defmacro fdaz (fmt a)
  (let ((v (gensym "A")))
    `(let ((,v ,a))
       (if (fsubnormal-p ,fmt ,v) (logand ,v ,(float-sign-mask fmt)) ,v))))
(defmacro fftz (fmt r) `(fdaz ,fmt ,r))

(defmacro fflags (op &rest args)
  "the IEEE exception flags the primitive OP raises on its own ARGS (OP's
   argument list: (fflags fadd :f64 rm a b)), as a mask: invalid 1,
   divide-by-zero 2, overflow 4, underflow 8, inexact 16. A trailing
   :tiny :before or :tiny :after (the default) says when underflow detects
   tininess (x86 after rounding, PowerPC before)."
  (let* ((tail (member :tiny args))
         (tiny (if tail (second tail) :after))
         (args (subseq args 0 (- (length args) (length tail))))
         (out (ecase tiny (:after 1) (:before 2)))
         (form (macroexpand-1 (cons op args))))
    (case op
      ((feq flt fle funord)
       `(,(ieee-ref (float-wide-p (first args)) 'ieee-snan-flags) ,(float-desc (first args)) ,(second args)
         ,(third args)))
      ((fmin fmax fminnum fmaxnum fadd fsub fmul fdiv fsqrt ffma ffma-scale frem fround-int fcvt int-to-f fcvt-to-int
        fround-parts)
       (append (butlast form) (list out)))
      (t (error "~S raises no IEEE exceptions the kit models" op)))))

;;; ---- arch-neutral IEEE 754 bit-level and min/max expression spellings ------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun ieee-float-bits (fmt)
    "for :f32 or :f64 -> (values width mag-mask inf-bits frac-mask quiet-bit sign-mask default-nan)"
    (case fmt
      (:f32 (values 32 #x7FFFFFFF #x7F800000 #x007FFFFF #x00400000 #x80000000 #x7FC00000))
      (:f64 (values 64 #x7FFFFFFFFFFFFFFF #x7FF0000000000000 #x000FFFFFFFFFFFFF #x0008000000000000
                    #x8000000000000000 #x7FF8000000000000))))

  (defun ieee-float-body (expr)
    "EXPR, core's FSAT of a single or FMIN or FMAX of :f32/:f64, as the comparisons that define it, else nil"
    (cond ((and (consp expr) (eq (car expr) 'fsat) (= (length expr) 2))
           (let ((x (second expr)))
             `(if (= (flt :f32 #x3F800000 ,x) 1) #x3F800000 (if (= (flt :f32 0 ,x) 1) ,x 0))))
          ((and (consp expr) (member (car expr) '(fmin fmax)) (member (second expr) '(:f32 :f64)) (= (length expr) 4))
           (multiple-value-bind (w mag inf frac quiet sign dnan) (ieee-float-bits (second expr))
             (declare (ignore mag inf frac quiet sign))
             (destructuring-bind (fmt a b) (cdr expr)
               (let ((lo (if (eq (car expr) 'fmin) a b)) (hi (if (eq (car expr) 'fmin) b a)))
                 `(if (fnan-p ,fmt ,a) ,dnan
                      (if (fnan-p ,fmt ,b) ,dnan
                          (if (= (flt ,fmt ,a ,b) 1) ,lo
                              (if (= (flt ,fmt ,b ,a) 1) ,hi
                                  (if (= (bit-at ,a ,(1- w)) 1) ,lo ,hi)))))))))
          (t nil)))

  (defun ieee-float-bits-alt (expr &optional only-fmt)
    "bit-level spelling of IEEE 754 sign, class, quiet, or denormal-flush operations on :f32 or :f64 patterns"
    (when (and (consp expr) (= (length expr) 3) (member (second expr) '(:f32 :f64))
               (or (null only-fmt) (eq (second expr) only-fmt)))
      (multiple-value-bind (w mag inf frac quiet sign) (ieee-float-bits (second expr))
        (declare (ignore w))
        (let ((x (third expr)))
          (case (car expr)
            (fneg `(logxor ,x ,sign))
            (fabs `(logand ,x ,mag))
            (fsign (if (eq (second expr) :f64) `(ash (wrap 64 ,x) -63) `(bit-at ,x 31)))
            (fzero-p `(= (logand ,x ,mag) 0))
            (finf-p `(= (logand ,x ,mag) ,inf))
            (fsubnormal-p `(and (= (logand ,x ,inf) 0) (/= (logand ,x ,frac) 0)))
            (fnan-p `(> (logand ,x ,mag) ,inf))
            (fsnan-p `(and (> (logand ,x ,mag) ,inf) (= (logand ,x ,quiet) 0)))
            (fquiet `(logior ,x ,quiet))
            ((fdaz fftz) `(if (= (logand ,x ,inf) 0) (logand ,x ,sign) ,x)))))))

  (defun ieee-ordered-select-p (expr)
    "is EXPR an ordered float selection (if (= (flt FMT P Q) 1) A B) with {P,Q} = {A,B}?"
    (and (consp expr) (eq (car expr) 'if) (= (length expr) 4)
         (consp (second expr)) (eq (car (second expr)) '=) (= (length (second expr)) 3)
         (eql (third (second expr)) 1)
         (consp (second (second expr))) (eq (car (second (second expr))) 'flt)
         (= (length (second (second expr))) 4) (member (second (second (second expr))) '(:f32 :f64))
         (let ((p (third (second (second expr)))) (q (fourth (second (second expr))))
               (a (third expr)) (b (fourth expr)))
           (or (and (equal p a) (equal q b)) (and (equal p b) (equal q a))))))

  (defun ieee-minmax-join (op fmt a b)
    "for non-NaN A and B in FMT, IEEE 754-2019 minimum (fmin) or maximum (fmax) as the bitwise join of the
     two ordered selections: -0 | +0 = -0 for fmin, -0 & +0 = +0 for fmax, and v | v = v & v = v otherwise"
    (if (eq op 'fmin)
        `(logior (if (= (flt ,fmt ,a ,b) 1) ,a ,b) (if (= (flt ,fmt ,b ,a) 1) ,b ,a))
        `(logand (if (= (flt ,fmt ,b ,a) 1) ,a ,b) (if (= (flt ,fmt ,a ,b) 1) ,b ,a))))

  (defun ieee-nan-disj-p (test fmt a b)
    "is TEST a disjunction testing whether either A or B is a NaN in FMT?"
    (let ((na `(fnan-p ,fmt ,a)) (nb `(fnan-p ,fmt ,b)))
      (flet ((pair (p q)
               (or (equal test `(or ,p ,q))
                   (equal test `(if ,p ,p ,q))
                   (equal test `(if ,p t ,q)))))
        (or (pair na nb) (pair nb na)))))

  (defun ieee-conj-terms (test)
    "collect the conjuncts of TEST written as (and ...) or nested (if P Q nil)"
    (cond ((and (consp test) (eq (car test) 'and))
           (mapcan #'ieee-conj-terms (cdr test)))
          ((and (consp test) (eq (car test) 'if) (= (length test) 4) (null (fourth test)))
           (append (ieee-conj-terms (second test)) (ieee-conj-terms (third test))))
          (t (list test))))

  (defun ieee-qnan-only-p (test fmt a b)
    "is TEST the conjunction (fnan-p FMT A) & (not (fsnan-p FMT A)) & (not (fnan-p FMT B))?"
    (let ((ts (ieee-conj-terms test)))
      (and (= (length ts) 3)
           (member `(fnan-p ,fmt ,a) ts :test #'equal)
           (member `(not (fsnan-p ,fmt ,a)) ts :test #'equal)
           (member `(not (fnan-p ,fmt ,b)) ts :test #'equal)
           t)))

  (defun ieee-nan-arm-kind (nan fmt a b)
    "classify NAN-ARM of a binary float op on A, B in FMT: :snan-first, :first-operand, or an integer constant"
    (let* ((w (if (eq fmt :f32) 32 64))
           (n (if (and (consp nan) (eq (car nan) 'wrap) (= (length nan) 3) (eql (second nan) w))
                  (third nan) nan)))
      (cond ((integerp n) n)
            ((equal n `(fquiet ,fmt (if (fsnan-p ,fmt ,a) ,a (if (fsnan-p ,fmt ,b) ,b (if (fnan-p ,fmt ,a) ,a ,b)))))
             :snan-first)
            ((equal n `(fquiet ,fmt (if (fnan-p ,fmt ,a) ,a ,b)))
             :first-operand))))

  (defun ieee-contains-lane-read-p (x)
    "does X contain an un-hoisted LANE-LE read?"
    (and (consp x) (not (eq (car x) 'quote))
         (or (eq (car x) 'lane-le) (some #'ieee-contains-lane-read-p (cdr x)))))

  (defun ieee-minmax-match (expr &optional lane-w)
    "when EXPR is a guarded IEEE 754 fmin/fmax or minNum/maxNum value on :f32/:f64,
     return (values op fmt a b nan-kind num); else nil"
    (let* ((ow (and (consp expr) (eq (car expr) 'wrap) (= (length expr) 3) (integerp (second expr)) (second expr)))
           (e (if ow (third expr) expr)))
      (flet ((unwrap-mm (x)
               (let* ((w (and (consp x) (eq (car x) 'wrap) (= (length x) 3) (integerp (second x)) (second x)))
                      (c (if w (third x) x)))
                 (when (and (consp c) (member (car c) '(fmin fmax)) (member (second c) '(:f32 :f64))
                            (= (length c) 4)
                            (let ((fw (if (eq (second c) :f32) 32 64)))
                              (and (or (null w) (= w fw)) (or (null ow) (>= ow fw)) (or (null lane-w) (= lane-w fw)))))
                   c)))
             (strip-w (x w)
               (if (and (consp x) (eq (car x) 'wrap) (= (length x) 3) (eql (second x) w)) (third x) x)))
        (when (and (consp e) (eq (car e) 'if) (= (length e) 4))
          (let ((mm (unwrap-mm (fourth e))))
            (when mm
              (destructuring-bind (op fmt a b) mm
                (let ((nk (and (ieee-nan-disj-p (second e) fmt a b) (ieee-nan-arm-kind (third e) fmt a b))))
                  (when nk
                    (return-from ieee-minmax-match (values op fmt a b nk nil)))))))
          (let ((e2 (fourth e)))
            (when (and (consp e2) (eq (car e2) 'if) (= (length e2) 4))
              (let ((e3 (fourth e2)))
                (when (and (consp e3) (eq (car e3) 'if) (= (length e3) 4))
                  (let ((mm (unwrap-mm (fourth e3))))
                    (when mm
                      (destructuring-bind (op fmt a b) mm
                        (let ((w (if (eq fmt :f32) 32 64)))
                          (when (and (equal (strip-w (third e) w) (strip-w b w))
                                     (equal (strip-w (third e2) w) (strip-w a w))
                                     (ieee-qnan-only-p (second e) fmt a b)
                                     (ieee-qnan-only-p (second e2) fmt b a)
                                     (ieee-nan-disj-p (second e3) fmt a b))
                            (let ((nk (ieee-nan-arm-kind (third e3) fmt a b)))
                              (when nk
                                (values op fmt a b nk t))))))))))))))))

  (defun ieee-never-snan-p (fmt x)
    "is X provably never a signaling NaN in FMT (a quiet/non-NaN constant, an FQUIET result,
     or a guarded IEEE min/max / minNum/maxNum whose NaN arm quiets or yields a quiet constant)?"
    (multiple-value-bind (w mag inf frac quiet sign dnan) (ieee-float-bits fmt)
      (declare (ignore frac sign dnan))
      (let ((y (if (and (consp x) (eq (car x) 'wrap) (= (length x) 3) (eql (second x) w)) (third x) x)))
        (cond ((integerp y)
               (let ((m (logand y mag))) (not (and (> m inf) (= (logand m quiet) 0)))))
              ((and (consp y) (eq (car y) 'fquiet) (= (length y) 3) (eq (second y) fmt)) t)
              (t (multiple-value-bind (op f a b nk num) (ieee-minmax-match y)
                   (declare (ignore op a b num))
                   (and (eq f fmt)
                        (or (member nk '(:snan-first :first-operand))
                            (and (integerp nk) (ieee-never-snan-p fmt nk))))))))))

  (defun ieee-snan-test (fmt x)
    "single unsigned range compare testing whether X is a signaling NaN in FMT (:f32 or :f64)"
    (multiple-value-bind (w mag inf frac quiet sign dnan) (ieee-float-bits fmt)
      (declare (ignore frac sign dnan))
      `(< (wrap ,w (- (logand ,x ,mag) ,(1+ inf))) ,(1- quiet))))

  (defun ieee-minmax-spell (op fmt a b nan-kind num lane-w)
    "flat, bit-spelled IEEE 754 minimum/maximum (NUM nil) or minNum/maxNum (NUM t) for A, B in FMT,
     using ordered selections (IEEE-MINMAX-JOIN) for the non-NaN core and NAN-KIND for NaN results;
     for vector lanes (LANE-W non-nil), emits direct mask-blends over leaf signed compares"
    (multiple-value-bind (w mag inf frac quiet sign dnan) (ieee-float-bits fmt)
      (declare (ignore frac sign dnan))
      (let* ((qmin (logior inf quiet))
             (join (ieee-minmax-join op fmt a b))
             (qa-v `(logior ,a ,quiet))
             (qb-v `(logior ,b ,quiet)))
        (if lane-w
            (let* ((ones (1- (ash 1 w)))
                   (m-na `(if (> (sext ,w (logand ,a ,mag)) (sext ,w ,inf)) ,ones 0))
                   (m-nb `(if (> (sext ,w (logand ,b ,mag)) (sext ,w ,inf)) ,ones 0))
                   (m-qa `(if (> (sext ,w (logand ,a ,mag)) (sext ,w ,(1- qmin))) ,ones 0))
                   (m-qb `(if (> (sext ,w (logand ,b ,mag)) (sext ,w ,(1- qmin))) ,ones 0))
                   (m-sa `(logand ,m-na (wrap ,w (lognot ,m-qa))))
                   (m-sb `(logand ,m-nb (wrap ,w (lognot ,m-qb)))))
              (flet ((blend (m tv fv)
                       `(logior (logand ,m ,tv) (logand (wrap ,w (lognot ,m)) ,fv))))
                (cond (num
                       (let ((non-snan (blend m-nb a (blend m-na b join))))
                         (cond ((integerp nan-kind)
                                (blend `(logior ,m-sa ,m-sb (logand ,m-na ,m-nb)) nan-kind non-snan))
                               ((eq nan-kind :snan-first)
                                (blend m-sa qa-v (blend m-sb qb-v non-snan))))))
                      ((integerp nan-kind)
                       (blend `(logior ,m-na ,m-nb) nan-kind join))
                      ((eq nan-kind :snan-first)
                       (let ((pick-a `(logior ,m-sa (logand ,m-na (wrap ,w (lognot ,m-sb))))))
                         (blend pick-a qa-v (blend m-nb qb-v join))))
                      ((eq nan-kind :first-operand)
                       (blend m-na qa-v (blend m-nb qb-v join))))))
            (let* ((na `(> (logand ,a ,mag) ,inf))
                   (nb `(> (logand ,b ,mag) ,inf))
                   (sa (ieee-snan-test fmt a))
                   (sb (ieee-snan-test fmt b))
                   (no-snan (and (ieee-never-snan-p fmt a) (ieee-never-snan-p fmt b))))
              (cond (no-snan
                     (cond (num
                            (let ((both (if (integerp nan-kind) nan-kind a)))
                              `(if ,na (if ,nb ,both ,b) (if ,nb ,a ,join))))
                           ((integerp nan-kind)
                            `(if ,na ,nan-kind (if ,nb ,nan-kind ,join)))
                           (t `(if ,na ,a (if ,nb ,b ,join)))))
                    (num
                     (cond ((integerp nan-kind)
                            `(if ,sa ,nan-kind
                                 (if ,sb ,nan-kind
                                     (if ,na (if ,nb ,nan-kind ,b) (if ,nb ,a ,join)))))
                           ((eq nan-kind :snan-first)
                            `(if ,sa ,qa-v (if ,sb ,qb-v (if ,nb ,a (if ,na ,b ,join)))))))
                    ((integerp nan-kind)
                     `(if ,na ,nan-kind (if ,nb ,nan-kind ,join)))
                    ((eq nan-kind :snan-first)
                     `(if ,sa ,qa-v (if ,sb ,qb-v (if ,na ,a (if ,nb ,b ,join)))))
                    ((eq nan-kind :first-operand)
                     `(if ,na ,qa-v (if ,nb ,qb-v ,join)))))))))

  (defun ieee-snan-raise-1-p (then-arm tail)
    "does THEN-ARM equal TAIL with bit 0 OR'd in (1 when TAIL is 0)?"
    (or (and (eql tail 0) (eql then-arm 1))
        (equal then-arm `(logior ,tail 1))
        (equal then-arm `(logior 1 ,tail))
        (and (consp tail) (eq (car tail) 'logior) (consp then-arm) (eq (car then-arm) 'logior)
             (equal (cdr then-arm) (append (cdr tail) '(1))))))

  (defun ieee-snan-first-pred-p (pred)
    "when PRED is (fsnan-p FMT (if (fsnan-p FMT A) A (if (fsnan-p FMT B) B (if (fnan-p FMT A) A B)))),
     return (values fmt a b); else nil"
    (when (and (consp pred) (eq (car pred) 'fsnan-p) (= (length pred) 3)
               (member (second pred) '(:f32 :f64)) (consp (third pred)))
      (let ((fmt (second pred)) (sel (third pred)))
        (when (and (eq (car sel) 'if) (= (length sel) 4)
                   (consp (second sel)) (eq (car (second sel)) 'fsnan-p)
                   (eq (second (second sel)) fmt) (= (length (second sel)) 3))
          (let ((a (third (second sel))) (s2 (fourth sel)))
            (when (and (equal (third sel) a) (consp s2) (eq (car s2) 'if) (= (length s2) 4)
                       (consp (second s2)) (eq (car (second s2)) 'fsnan-p)
                       (eq (second (second s2)) fmt) (= (length (second s2)) 3))
              (let ((b (third (second s2))))
                (when (and (equal (third s2) b)
                           (equal (fourth s2) `(if (fnan-p ,fmt ,a) ,a ,b)))
                  (values fmt a b)))))))))

  (defun ieee-snan-flag-spell (fmt a b tail)
    "TAIL with bit 0 set whenever either A or B is a signaling NaN in FMT"
    (let* ((fa (unless (ieee-never-snan-p fmt a) `(b2i ,(ieee-snan-test fmt a))))
           (fb (unless (ieee-never-snan-p fmt b) `(b2i ,(ieee-snan-test fmt b))))
           (flag (cond ((and fa fb) `(logior ,fa ,fb)) (fa fa) (fb fb))))
      (cond ((null flag) tail)
            ((eql tail 0) flag)
            (t `(logior ,tail ,flag)))))

  (defun ieee-minmax-alternatives (expr &optional lane-w)
    "flat bit-spelled IEEE 754 fmin/fmax, minNum/maxNum, and their signaling-NaN invalid-flag writes
     on :f32/:f64 (IEEE-MINMAX-SPELL, IEEE-SNAN-FLAG-SPELL)"
    (multiple-value-bind (op fmt a b nk num) (ieee-minmax-match expr lane-w)
      (when op
        (when (and lane-w (or (ieee-contains-lane-read-p a) (ieee-contains-lane-read-p b)))
          (return-from ieee-minmax-alternatives nil))
        (return-from ieee-minmax-alternatives (list (ieee-minmax-spell op fmt a b nk num lane-w)))))
    (when (null lane-w)
      (let* ((ow (and (consp expr) (eq (car expr) 'wrap) (= (length expr) 3) (integerp (second expr)) (second expr)))
             (e (if ow (third expr) expr)))
        (flet ((match-snan-flag (x)
                 (when (and (consp x) (eq (car x) 'if) (= (length x) 4)
                            (consp (third x)) (eq (car (third x)) 'if) (= (length (third x)) 4))
                   (let ((arm (third x)) (tail (fourth x)))
                     (when (and (equal (fourth arm) tail) (ieee-snan-raise-1-p (third arm) tail))
                       (multiple-value-bind (fmt a b) (ieee-snan-first-pred-p (second arm))
                         (when (and fmt (ieee-nan-disj-p (second x) fmt a b))
                           (values fmt a b tail))))))))
          (when (and (consp e) (eq (car e) 'if) (= (length e) 4))
            (multiple-value-bind (fmt a b tail) (match-snan-flag e)
              (when fmt
                (return-from ieee-minmax-alternatives (list (ieee-snan-flag-spell fmt a b tail)))))
            (let ((e2 (fourth e)))
              (when (and (consp e2) (eq (car e2) 'if) (= (length e2) 4))
                (let ((e3 (fourth e2)))
                  (when (and (consp e3) (eq (car e3) 'if) (= (length e3) 4))
                    (multiple-value-bind (fmt a b tail) (match-snan-flag e3)
                      (when (and fmt (equal (third e) tail) (equal (third e2) tail)
                                 (ieee-qnan-only-p (second e) fmt a b)
                                 (ieee-qnan-only-p (second e2) fmt b a))
                        (list (ieee-snan-flag-spell fmt a b tail)))))))))))))

  (defun ieee-cvt-alternatives (expr &optional int-width)
    "arch-neutral IEEE 754 integer<->float conversion decompositions for :f32 and :f64:
     1. Narrow signed-range saturating fcvt-to-int -> signed 64-bit fcvt-to-int clamped to [lo, hi].
     2. Unsigned 64-bit :rtz fcvt-to-int -> signed 64-bit fcvt-to-int via exponent-1 halving on [2^63, 2^64).
     3. Unsigned <=64-bit int-to-f -> signed 64-bit int-to-f via sticky-bit halving and exponent+1 on [2^63, 2^64)."
    (let* ((wrapped (and (consp expr) (eq (car expr) 'wrap) (= (length expr) 3) (integerp (second expr))))
           (w-out (and wrapped (second expr)))
           (c (if wrapped (third expr) expr))
           (min64 (- (ash 1 63)))
           (max64 (1- (ash 1 63)))
           (umax64 (1- (ash 1 64))))
      (cond
        ((and (consp c) (eq (car c) 'fcvt-to-int) (= (length c) 6) (member (second c) '(:f32 :f64))
              (keywordp (third c)) (or (null w-out) (eql w-out 64)))
         (destructuring-bind (fmt rm a lo hi) (cdr c)
           (cond
             ;; Narrow range inside signed 64-bit: clamp the wider signed 64-bit conversion
             ((and (integerp lo) (integerp hi) (<= min64 lo hi max64)
                   (not (and (eql lo min64) (eql hi max64))))
              (let ((w `(wrap 64 (fcvt-to-int ,fmt ,rm ,a ,min64 ,max64)))
                    (lo64 (ldb (byte 64 0) lo))
                    (hi64 (ldb (byte 64 0) hi)))
                (list `(if (< (sext 64 ,w) (sext 64 ,lo64)) ,lo64
                           (if (> (sext 64 ,w) (sext 64 ,hi64)) ,hi64 ,w)))))
             ;; Unsigned 64-bit :rtz via signed 64-bit :rtz:
             ;; [0, 2^63) converts directly; [2^63, 2^64) has exact integer halves in [2^62, 2^63),
             ;; obtained by decrementing the biased exponent by 1, then doubling the signed result.
             ((and (eq rm :rtz) (eql lo 0) (eql hi umax64))
              (multiple-value-bind (fw mag inf frac quiet sign dnan) (ieee-float-bits fmt)
                (declare (ignore mag frac quiet sign dnan))
                (let* ((fb (if (eq fmt :f64) 52 23))
                       (bias (if (eq fmt :f64) 1023 127))
                       (exp1 (ash 1 fb))
                       (two63 (ash (+ bias 63) fb))
                       (two64 (ash (+ bias 64) fb))
                       (bits `(wrap ,fw ,a))
                       (adj `(if (< ,bits ,two63) ,bits (wrap ,fw (- ,bits ,exp1))))
                       (q `(wrap 64 (fcvt-to-int ,fmt :rtz ,adj ,min64 ,max64)))
                       (val `(if (< ,bits ,two63) ,q (wrap 64 (ash ,q 1)))))
                  (list `(if (> ,bits ,inf) 0 (if (>= ,bits ,two64) ,umax64 ,val)))))))))
        ((and (consp c) (eq (car c) 'int-to-f) (= (length c) 4) (member (second c) '(:f32 :f64))
              (member (third c) '(:rne :rtz :rdn :rup))
              (integerp int-width) (<= 1 int-width 64))
         (destructuring-bind (fmt rm u) (cdr c)
           (let ((fw (if (eq fmt :f64) 64 32))
                 (fb (if (eq fmt :f64) 52 23)))
             (when (and (or (null w-out) (eql w-out fw))
                        (not (integerp u))
                        (not (and (consp u) (eq (car u) 'sext))))
               (let ((res (if (<= int-width 63)
                              `(int-to-f ,fmt ,rm (sext 64 ,u))
                              ;; [2^63, 2^64): (u >> 1) | (u & 1) keeps exact top-p, round, and
                              ;; sticky bits in [2^62, 2^63); adding 1 to the biased exponent doubles it.
                              (let* ((hi `(< (sext 64 ,u) 0))
                                     (half `(logior (ash ,u -1) (logand ,u 1)))
                                     (src `(if ,hi ,half ,u))
                                     (f `(int-to-f ,fmt ,rm (sext 64 ,src))))
                                `(wrap ,fw (+ ,f (ash (ash ,u -63) ,fb)))))))
                 (list (if wrapped `(wrap ,w-out ,res) res)))))))))))

;;; ---- a product by a power of two ----------------------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *fscale-case* "a product by a power of two" "FSCALE-FACT's name where a proof cites it")

  (defun fscale-fact (fmt x p r)
    "the test of what R, the product to nearest of the patterns X and P of FMT (:f32 or :f64), is when P is 2^K
     (its sign and its fraction 0, its exponent a normal's): true of every X and such a P, and of any other P. A
     normal X keeps its sign and its fraction and its exponent moves by K ([IEEE754] 5.4.1: an exact product), to
     an infinity past the range, to at most the least normal below it; an infinity stays; a zero or a denormal
     gives less than the least normal times 2^K. A NaN is any"
    (destructuring-bind (we wm) (subseq (cdr (assoc fmt *float-formats*)) 0 2)
      (let* ((top (+ we wm)) (ones (1- (ash 1 we))) (bias (ash ones -1)) (least (ash 1 wm)))
        (flet ((ex (v) `(bit-field ,v ,wm ,we)) (frac (v) `(bit-field ,v 0 ,wm)) (mag (v) `(bit-field ,v 0 ,top)))
          `(or (= (bit-at ,p ,top) 1) (= ,(ex p) 0) (= ,(ex p) ,ones) (/= ,(frac p) 0)
               (if (= ,(ex x) ,ones)
                   (or (/= ,(frac x) 0) (= ,r ,x))
                   (and (= (bit-at ,r ,top) (bit-at ,x ,top))
                        (if (= ,(ex x) 0)
                            (or (< ,(mag r) ,least) (< ,(ex r) (- ,(ex p) ,(1- bias))))
                            (if (< (+ ,(ex x) ,(ex p)) ,(1+ bias))
                                (<= ,(mag r) ,least)
                                (if (>= (+ ,(ex x) ,(ex p)) ,(+ ones bias))
                                    (= ,(mag r) ,(ash ones wm))
                                    (and (= ,(ex r) (- (+ ,(ex x) ,(ex p)) ,bias)) (= ,(frac r) ,(frac x)))))))))))))

  (defun fscale-fact-pairs (single double y)
    "((test 1) ...) for a sampler: FSCALE-FACT on the pattern SINGLE, on DOUBLE, a binary64 one, and on doubles under
     the least normal, at powers of two of every exponent (the bits of Y, 32 of them) and about 2^0"
    (loop for (fmt v p) in `((:f32 ,single (ash (bit-field ,y 23 8) 23)) (:f32 ,single (ash (+ 125 (bit-field ,y 0 3)) 23))
                             (:f64 ,double (ash (bit-field ,y 12 11) 52)) (:f64 (ash ,single 21) (ash (bit-field ,y 12 11) 52)))
          collect (list `(let* ((v ,v) (p ,p) (r (fmul ,fmt :rne v p))) (b2i ,(fscale-fact fmt 'v 'p 'r))) 1))))

;;; ---- an extended single to an integer ---------------------------------------------------
;;; A single with no infinity and no NaN (the SPU's, the EE's and the VUs'): exponent 255 is an ordinary
;;; exponent, exponent 0 a zero. Under exponent 255 it is the IEEE single of the same bits but for a
;;; denormal, which reads as zero there.

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun x32-or-saturated (x lo hi form)
    "FORM, an extended single X's conversion where its exponent is under 255; else LO or HI by its sign, 32 bits"
    `(if (> (logand ,x #x7FFFFFFF) #x7F7FFFFF)
         (if (< (sext 32 ,x) 0) ,(ldb (byte 32 0) lo) ,(ldb (byte 32 0) hi))
         ,form))

  (defun fcvt-x32-form (x k lo hi &optional large)
    "the form of the 32 bits of the extended single X (a variable) times 2^K truncated to an integer in [LO, HI],
     LO <= 0 <= HI constants of at most 32 bits, K a form in [-96, 126], for an ISA's macro to give. The product
     is exact, or an infinity where the exact one is past the range too, or below 1 where X is a denormal: 0, as
     its zero gives. From exponent 255 on, 2^128 times 2^-96 and more, it is past the range. LARGE: K in [127, 253],
     in two products, a denormal X its zero first"
    (flet ((times (v n) `(fmul :f32 :rne ,v (ash (+ 127 ,n) 23))))
      (x32-or-saturated x lo hi
                        `(wrap 32 (fcvt-to-int :f32 :rtz ,(cond (large (times (times `(if (= (bit-field ,x 23 8) 0) 0 ,x) 126) `(- ,k 126)))
                                                                ((eql k 0) x)
                                                                (t (times x k)))
                                               ,lo ,hi))))))

;;; ---- a saturating conversion by one that gives an indefinite value -------------------------
;;; X times 2^K converted to an integer of W bits, W the format's width, in a mode RM and saturated: the bound is
;;; X's own, compared as an integer, since the product keeps an order against a power of two (FSCALE-FACT) and a
;;; value of the format near 2^(W-1) is whole in every mode. A host's conversion of the product that gives the
;;; integer indefinite value past its range (x86's) gives the rest: a signed one's is LO, HI with its bits flipped;
;;; an unsigned one's is HI.

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun saturating-parts (expr w)
    "FMT RM X P SIGNEDNESS X32 of EXPR, a lane of W bits: (fcvt-to-int FMT RM A LO HI) of the whole signed or
     unsigned range of W bits, or its W-bit wrap, A the product to nearest of X by P or, P then 1, X itself. X32 t:
     that of an extended single (X32-OR-SATURATED). nil for another EXPR"
    (let* ((x32 (and (= w 32) (consp expr) (eq (car expr) 'if) (= (length expr) 4))) (e (if x32 (fourth expr) expr))
           (c (if (and (consp e) (eq (car e) 'wrap) (eql (second e) w)) (third e) e)))
      (when (and (consp c) (eq (car c) 'fcvt-to-int) (= (length c) 6) (keywordp (third c))
                 (eq (second c) (case w (32 :f32) (64 :f64))))
        (destructuring-bind (fmt rm a lo hi) (cdr c)
          (let* ((top (ash 1 (1- w))) (product (and (consp a) (eq (car a) 'fmul) (eq (second a) fmt) (eq (third a) :rne)))
                 (x (if product (fourth a) a))
                 (signedness (cond ((and (eql lo (- top)) (eql hi (1- top))) :signed) ((and (eql lo 0) (eql hi (1- (* 2 top)))) :unsigned))))
            (when (and signedness (or (not x32) (equal expr (x32-or-saturated x lo hi e))))
              (values fmt rm x (if product (fifth a) (ieee-pow2-bits fmt 0)) signedness x32)))))))

  (defun saturating-scale-p (fmt low high zeros)
    "may P of FMT, from LOW to HIGH with its low ZEROS bits 0, scale a SATURATING-FORM? 2^K whose half is a normal and
     whose bound 2^(W-K) is at most the infinity's bits, up to 2^126 (a double's 2^1022): past it a denormal reaches 1"
    (destructuring-bind (we wm) (subseq (cdr (assoc fmt *float-formats*)) 0 2)
      (let ((bias (1- (ash 1 (1- we)))))
        (and (>= zeros wm)
             (<= (ash (max 2 (- (+ 1 we wm (* 2 bias)) (1- (ash 1 we)))) wm) low high (ash (1- (* 2 bias)) wm))))))

  (defun saturating-form (fmt x p signedness x32 signed unsigned)
    "the conversion of SATURATING-PARTS by SIGNED or UNSIGNED, each a function of a scale's bits that gives the host's
     conversion of X times it with its indefinite value, or nil where the host has none. An unsigned one without
     UNSIGNED: from 2^(W-1) up twice the signed conversion of half the product, which is whole there. nil without either"
    (destructuring-bind (we wm) (subseq (cdr (assoc fmt *float-formats*)) 0 2)
      (let* ((w (+ 1 we wm)) (ones (1- (ash 1 w))) (bias (1- (ash 1 (1- we)))))
        (flet ((past (n) `(> (sext ,w ,x) (sext ,w (- ,(1- (ash (+ n (* 2 bias)) wm)) ,p)))))      ; X >= 2^(N-K)
          (let* ((v (and signed (funcall signed p))) (u (and unsigned (funcall unsigned p)))
                 (half (and v (funcall signed `(- ,p ,(ash 1 wm)))))
                 (r (cond ((eq signedness :signed) (and v `(logxor ,v (if ,(past (1- w)) ,ones 0))))
                          (u `(if (< (sext ,w ,x) 0) 0 ,u))
                          (half `(if (< (sext ,w ,x) 0) 0
                                     (if ,(past w) ,ones (if ,(past (1- w)) (wrap ,w (ash ,half 1)) ,v)))))))
            (and r (if x32 r `(if (fnan-p ,fmt ,x) 0 ,r)))))))))

;;; ---- reading a NaN: a conversion to an integer, and an operation of finite operands -----
;;; A conversion to an integer gives 0 and the invalid flag alone for every NaN, whatever its sign and
;;; payload (IEEE-TO-INT; [IEEE754] 5.8, 7.2), so it and its flags read no bit of a NaN operand. A sum,
;;; difference or product of two finite operands is no NaN, nor a quotient of two finite operands whose
;;; divisor is never a zero, nor the root of a finite operand never below zero ([IEEE754] 7.2: 0/0,
;;; infinity/infinity and the root of a number below zero are the invalid ones). A conversion in a mode is the
;;; truncation of its operand rounded in that mode ([IEEE754] 5.8). Each holds on every ISA, with any
;;; rule of an ISA for its NaNs: a selector may spell such an operation with a host's NaN rule.

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun fnan-blind-reads (x finite-p)
    "each operation in X whose NaN no reader of X tells apart, as (OP . REBUILD): REBUILD of a form equal
     to OP where IEEE gives no NaN, and a NaN where it gives one, is X; (FINITE-P operand fmt [need]) tells an
     operand known finite, with NEED :nonzero never a zero too, with :nonneg never below zero too"
    (flet ((at (k)                    ; the operand at K, its format at K - 2
             (let ((op (nth k x)))
               (and (consp op) (eq (second op) (nth (- k 2) x))
                    (list (cons op (lambda (y) (append (subseq x 0 k) (list y) (nthcdr (1+ k) x)))))))))
      (when (consp x)
        (case (car x)
          (wrap (and (consp (third x)) (member (car (third x)) '(fcvt-to-int fflags))
                     (loop for (op . f) in (fnan-blind-reads (third x) finite-p)
                           collect (let ((f f)) (cons op (lambda (y) (list 'wrap (second x) (funcall f y))))))))
          (fcvt-to-int (and (= (length x) 6) (at 3)))
          (fflags (and (eq (second x) 'fcvt-to-int) (= (length x) 7) (at 4)))
          ((fadd fsub fmul fdiv) (and (= (length x) 5) (funcall finite-p (fourth x) (second x))
                                      (funcall finite-p (fifth x) (second x) (and (eq (car x) 'fdiv) :nonzero))
                                      (list (cons x #'identity))))
          (fsqrt (and (= (length x) 4) (funcall finite-p (fourth x) (second x) :nonneg) (list (cons x #'identity))))))))

  (defun ffinite-operand-p (x fmt width range)
    "is X, an operand of an operation in FMT, finite: FMT a binary format with no rule of its own
     (*FLOAT-FORMAT-RULES*), and X its conversion of an integer of at most EMAX bits (WIDTH of the integer,
     or its SEXT's: below 2^EMAX, it rounds in every mode to at most 2^EMAX, which is finite), or a pattern
     whose (RANGE x), LO and HI, is not negative and below FMT's infinity"
    (destructuring-bind (&optional we wm) (cdr (assoc fmt *float-formats*))
      (and we (not (assoc fmt *float-format-rules*))
           (or (and (consp x) (eq (car x) 'int-to-f) (= (length x) 4) (eq (second x) fmt)
                    (let* ((i (fourth x)) (n (if (and (consp i) (eq (car i) 'sext)) (second i) (funcall width i))))
                      (and (integerp n) (<= n (1- (ash 1 (1- we)))))))
               (multiple-value-bind (lo hi) (funcall range x)
                 (and (integerp lo) (integerp hi) (>= lo 0) (< hi (ash (1- (ash 1 we)) wm))))))))

  (defun fcvt-as-rtz (x)
    "(fcvt-to-int FMT RM A LO HI), RM :rne, :rdn or :rup, as the truncation of A rounded in RM: a list of it"
    (when (and (consp x) (eq (car x) 'fcvt-to-int) (= (length x) 6) (member (second x) '(:f32 :f64))
               (member (third x) '(:rne :rdn :rup)) (integerp (fifth x)) (integerp (sixth x)))
      (list `(fcvt-to-int ,(second x) :rtz (fround-int ,@(subseq x 1 4)) ,@(cddddr x))))))
