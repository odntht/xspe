;;;; hfp.lisp - S/370 hexadecimal floating point (HFP): add, subtract, compare, multiply, divide, halve, round.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; From [S370POP] chapter 9 (GA22-7000-10, pages 9-1 to 9-15) and the
;;;; exceptions of chapter 6 (6-19, 6-20, 6-25).
;;;;
;;;; A number is a sign bit, a 7-bit excess-64 characteristic and a fraction
;;;; of 6 (short), 14 (long) or 28 (extended) hexadecimal digits, the value
;;;; (-1)^S x 0.F x 16^(C-64) [S370POP] 9-1. A short number is the leftmost
;;;; 32 bits of an FPR, and a short result leaves the rightmost 32 bits
;;;; unchanged [S370POP] 9-3 (SET-F32 of float.lisp). An extended number is
;;;; the register pair R, R+2: the high-order part holds the sign, the
;;;; characteristic and digits 1-14, the low-order part digits 15-28. A
;;;; result gives the low-order part the sign of the high-order part and a
;;;; characteristic 14 less, modulo 128 [S370POP] 9-3.
;;;;
;;;; The helpers below work on integer fractions (no host float: HFP is not
;;;; IEEE). An intermediate result is one u128 record (HFP-PACK): the
;;;; fraction in bits 0-111, the true characteristic + 256 in bits 112-121
;;;; (it may be out of 0..127), the sign in bit 122 and a status in bits
;;;; 124-126: +HFP-OK+ (the fraction is not zero, or LOAD ROUNDED), +HFP-ZERO-
;;;; FRAC+ (an add or subtract gave a zero fraction: the significance case) or
;;;; +HFP-TRUE-ZERO+ (a true zero forced by a zero operand fraction).
;;;; HFP-IMAGE, HFP-EXC and HFP-CC then apply the program mask: exponent
;;;; overflow wraps the characteristic and interrupts always; exponent
;;;; underflow wraps it and interrupts when the PSW's exponent-underflow mask
;;;; (PM bit value 2) is one, else gives a true zero; a zero sum interrupts
;;;; with the characteristic kept when the significance mask (PM bit value 1)
;;;; is one, else gives a true zero [S370POP] 9-1, 9-2, 6-19, 6-25. These
;;;; three exceptions complete the operation, so the result is written before
;;;; the raise. Floating-point divide and specification suppress it.

(in-package :isa.s390)

(defconstant +hfp-ok+ 0)
(defconstant +hfp-zero-frac+ 1)
(defconstant +hfp-true-zero+ 2)

(defmacro hfp-pack (sign c frac status)
  `(logior (wrap 112 ,frac) (ash (wrap 10 (+ ,c 256)) 112) (ash ,sign 122) (ash ,status 124)))
(defmacro hfp-frac (p) `(bit-field ,p 0 112))
(defmacro hfp-char (p) `(- (bit-field ,p 112 10) 256))
(defmacro hfp-sign (p) `(bit-at ,p 122))
(defmacro hfp-status (p) `(bit-field ,p 124 3))

;;; ---- The arithmetic, on N-digit fractions ---------------------------------

(defun hfp-norm-pack (n x c sign)
  "X, an N+1-digit fraction whose last digit is the guard digit, not zero:
   shift out its leading zero digits (C less by one for each), then truncate
   the guard digit [S370POP] 9-2, 9-6"
  (declare (type u8 n) (type u128 x) (type s32 c) (type u1 sign))
  (let ((v x) (e c) (top (* 4 n)))
    (declare (type u128 v) (type s32 e) (type u16 top))
    (loop while (= (ash v (- top)) 0)
          do (setq v (wrap 128 (ash v 4)) e (- e 1)))
    (hfp-pack sign e (ash v -4) +hfp-ok+)))

(defun hfp-add (n sa ca fa sb cb fb norm)
  "the sum of two N-digit numbers [S370POP] 9-6, 9-7: the fraction of the
   smaller characteristic shifts right, keeping one guard digit; the signed
   sum of N+1 digits and a carry; with a carry, one right shift and C + 1.
   NORM 1 normalizes (zero when the sum with its guard digit is zero), NORM
   0 truncates (zero when the sum without its guard digit is zero)."
  (declare (type u8 n) (type u1 sa sb norm) (type u7 ca cb) (type u128 fa fb))
  (let ((xa (wrap 128 (ash fa 4))) (xb (wrap 128 (ash fb 4)))
        (c ca) (d 0) (sign sa) (s 0) (top (* 4 (+ n 1))))
    (declare (type u128 xa xb s) (type s32 c d) (type u1 sign) (type u16 top))
    (if (>= ca cb)
        (setq d (- ca cb)
              xb (if (> d (+ n 1)) 0 (ash xb (- (* 4 d)))))
        (setq d (- cb ca)
              c cb
              xa (if (> d (+ n 1)) 0 (ash xa (- (* 4 d))))))
    (cond ((= sa sb) (setq s (wrap 128 (+ xa xb)) sign sa))
          ((>= xa xb) (setq s (wrap 128 (- xa xb)) sign sa))
          (t (setq s (wrap 128 (- xb xa)) sign sb)))
    (when (/= (ash s (- top)) 0)
      (setq s (ash s -4) c (+ c 1)))
    (cond ((if (= norm 1) (= s 0) (= (ash s -4) 0))
           (hfp-pack 0 c 0 +hfp-zero-frac+))
          ((= norm 1) (hfp-norm-pack n s c sign))
          (t (hfp-pack sign c (ash s -4) +hfp-ok+)))))

(defun hfp-cmp-cc (n sa ca fa sb cb fb)
  "COMPARE: the condition code of the normalized difference, its guard digit
   included: 0 equal, 1 first operand low, 2 first operand high [S370POP] 9-8"
  (declare (type u8 n) (type u1 sa sb) (type u7 ca cb) (type u128 fa fb))
  (let ((p (hfp-add n sa ca fa (logxor sb 1) cb fb 1)))
    (declare (type u128 p))
    (cond ((/= (hfp-status p) +hfp-ok+) 0)
          ((= (hfp-sign p) 1) 1)
          (t 2))))

(defun hfp-normop (n c f)
  "an operand of MULTIPLY or DIVIDE, normalized first: F (N digits, not zero)
   shifted left until its leading digit is not zero, C less by one for each
   digit [S370POP] 9-9, 9-13; C may go below zero"
  (declare (type u8 n) (type s32 c) (type u128 f))
  (let ((v f) (e c) (top (* 4 (- n 1))))
    (declare (type u128 v) (type s32 e) (type u16 top))
    (loop while (= (ash v (- top)) 0)
          do (setq v (wrap 128 (ash v 4)) e (- e 1)))
    (hfp-pack 0 e v +hfp-ok+)))

(defun hfp-mul-top (n rn a b)
  "the leftmost RN+1 digits of the exact 2N-digit product of the N-digit A
   and B (N 6 with RN 14, N 14 with RN 14 or 28, N 28 with RN 28). For N 28
   the product has 224 bits: 56-bit halves give partial products of at most
   112 bits."
  (declare (type u8 n rn) (type u128 a b))
  (if (= n 28)
      (let* ((ah (wrap 64 (ash a -56))) (al (wrap 56 a))
             (bh (wrap 64 (ash b -56))) (bl (wrap 56 b))
             (hh (wrap 128 (* ah bh)))
             (mid (wrap 128 (+ (wrap 128 (* ah bl)) (wrap 128 (* al bh)))))
             (ll (wrap 128 (* al bl)))
             (m (wrap 128 (+ mid (ash ll -56)))))
        (declare (type u64 ah al bh bl) (type u128 hh mid ll m))
        ;; (hh 2^112 + mid 2^56 + ll) >> 108
        (wrap 128 (+ (wrap 128 (ash hh 4)) (ash m -52))))
      (let ((p (wrap 128 (* (wrap 64 a) (wrap 64 b))))
            (sh (- (* 8 n) (* 4 (+ rn 1)))))
        (declare (type u128 p) (type s32 sh))
        (if (>= sh 0)
            (ash p (- sh))
            (wrap 128 (ash p (- sh)))))))

(defun hfp-mul (n rn sa ca fa sb cb fb)
  "MULTIPLY [S370POP] 9-13: a zero operand fraction gives a true zero; else
   the normalized operands' characteristics added less 64, the exact product
   fraction, one left shift when its leading digit is zero (the guard digit
   comes in), truncated to RN digits"
  (declare (type u8 n rn) (type u1 sa sb) (type u7 ca cb) (type u128 fa fb))
  (if (or (= fa 0) (= fb 0))
      (hfp-pack 0 0 0 +hfp-true-zero+)
      (let* ((pa (hfp-normop n ca fa)) (pb (hfp-normop n cb fb))
             (c (- (+ (hfp-char pa) (hfp-char pb)) 64)))
        (declare (type u128 pa pb) (type s32 c))
        (hfp-norm-pack rn (hfp-mul-top n rn (hfp-frac pa) (hfp-frac pb)) c (logxor sa sb)))))

(defun hfp-div (n sa ca fa sb cb fb)
  "DIVIDE [S370POP] 9-9, the divisor fraction FB not zero: a zero dividend
   fraction gives a true zero; else the normalized operands' characteristics
   subtracted plus 64, and the exact quotient of the fractions truncated to
   N digits, shifted right one digit (C + 1) when it is 1 or more. N is 6 or
   14, so the fractions fit 56 bits and the long division stays in u64."
  (declare (type u8 n) (type u1 sa sb) (type u7 ca cb) (type u128 fa fb))
  (if (= fa 0)
      (hfp-pack 0 0 0 +hfp-true-zero+)
      (let* ((pa (hfp-normop n ca fa)) (pb (hfp-normop n cb fb))
             (a (wrap 64 (hfp-frac pa))) (b (wrap 64 (hfp-frac pb)))
             (c (+ (- (hfp-char pa) (hfp-char pb)) 64))
             (k (* 4 n)))
        (declare (type u128 pa pb) (type u64 a b) (type s32 c) (type u16 k))
        (when (>= a b) (setq c (+ c 1) k (- k 4)))
        ;; q = floor(a 2^k / b), one quotient bit for each step
        (let ((q (truncate a b)) (r (rem a b)))
          (declare (type u64 q r))
          (dotimes (i k)
            (setq r (wrap 64 (ash r 1)) q (wrap 64 (ash q 1)))
            (when (>= r b) (setq r (- r b) q (logior q 1))))
          (hfp-pack (logxor sa sb) c q +hfp-ok+)))))

(defun hfp-halve (n s c f)
  "HALVE [S370POP] 9-10: the fraction shifts right one bit, its last bit into
   the guard digit, then normalized and truncated; a zero fraction gives a
   true zero"
  (declare (type u8 n) (type u1 s) (type u7 c) (type u128 f))
  (if (= f 0)
      (hfp-pack 0 0 0 +hfp-true-zero+)
      (hfp-norm-pack n (wrap 128 (ash f 3)) c s)))

;;; ---- The program mask, the result and the condition code ------------------

(defun hfp-word (n sign ch frac)
  "the short (N 6) or long (N 14) image of SIGN, characteristic CH and FRAC"
  (declare (type u8 n) (type u1 sign) (type u7 ch) (type u64 frac))
  (wrap 64 (logior (ash sign (+ (* 4 n) 7)) (ash ch (* 4 n)) frac)))

(defun hfp-image (pm n p)
  "the register image of the record P of an N-digit result under the program
   mask PM: 32 bits (N 6), 64 bits (N 14) or the pair, high part in bits
   64-127 (N 28)"
  (declare (type u4 pm) (type u8 n) (type u128 p))
  (let ((st (hfp-status p)) (sign (hfp-sign p)) (c (hfp-char p)) (f (hfp-frac p))
        (zero 0) (ch 0))
    (declare (type u3 st) (type u1 sign zero) (type s32 c) (type u128 f) (type u7 ch))
    (cond ((= st +hfp-true-zero+) (setq zero 1))
          ((= st +hfp-zero-frac+)
           (if (= (logand pm 1) 0) (setq zero 1) (setq ch (wrap 7 c))))
          ((> c 127) (setq ch (wrap 7 (- c 128))))
          ((< c 0) (if (= (logand pm 2) 0) (setq zero 1) (setq ch (wrap 7 (+ c 128)))))
          (t (setq ch (wrap 7 c))))
    (cond ((= zero 1) 0)
          ((= n 28)
           (logior (ash (hfp-word 14 sign ch (wrap 64 (ash f -56))) 64)
                   (hfp-word 14 sign (wrap 7 (+ c 242)) (wrap 56 f))))
          (t (hfp-word n sign ch (wrap 64 f))))))

(defun hfp-exc (pm p)
  "the program-interruption code of the record P under the program mask PM, 0 for none"
  (declare (type u4 pm) (type u128 p))
  (let ((st (hfp-status p)) (c (hfp-char p)))
    (declare (type u3 st) (type s32 c))
    (cond ((= st +hfp-true-zero+) 0)
          ((= st +hfp-zero-frac+) (if (= (logand pm 1) 0) 0 +exc-significance+))
          ((> c 127) +exc-exponent-overflow+)
          ((< c 0) (if (= (logand pm 2) 0) 0 +exc-exponent-underflow+))
          (t 0))))

(defun hfp-cc (pm p)
  "the condition code of an add or subtract result: 0 fraction zero, 1 less
   than zero, 2 greater than zero [S370POP] 9-7"
  (declare (type u4 pm) (type u128 p))
  (cond ((/= (hfp-status p) +hfp-ok+) 0)
        ((and (< (hfp-char p) 0) (= (logand pm 2) 0)) 0)
        ((= (hfp-sign p) 1) 1)
        (t 2)))

(defun hfp-round (n s c f)
  "LOAD ROUNDED [S370POP] 9-12: F, the 14 digits of a long operand (N 6) or
   the 28 of an extended one (N 14), plus one in the bit after the result's
   last digit, sign ignored; a carry out shifts right one digit with C + 1;
   truncated to N digits, not normalized"
  (declare (type u8 n) (type u1 s) (type u7 c) (type u128 f))
  (let ((v (if (= n 6)
               (wrap 128 (+ (wrap 56 f) #x80000000))
               (wrap 128 (+ (ash f -56) (bit-at f 55)))))
        (e c))
    (declare (type u128 v) (type s32 e))
    (when (/= (ash v -56) 0)
      (setq v (ash v -4) e (+ e 1)))
    (hfp-pack s e (if (= n 6) (ash v -32) v) +hfp-ok+)))

;;; ---- Operands, register checks and delivery --------------------------------

(defun hfp-afp-p (cpu)
  "the AFP-register control, CR0 bit 45 (LSB-0 bit 18), of ESA/390 and z/Architecture *(unverified)*"
  (declare (type s390 cpu))
  (= (bit-at (aref (s390-cr cpu) 0) 18) 1))

;; R must name FPR 0, 2, 4 or 6, or for an extended operand 0 or 4; else a
;; specification exception, which suppresses [S370POP] 9-2. ESA/390 and
;; z/Architecture allow all 16 FPRs (pairs R, R+2 with R bit 1 zero) when
;; the AFP-register control is one *(unverified)*.
(defmacro hfp-reg (r)
  `(feature-case
     (:esa390 (when (/= (logand ,r (if (hfp-afp-p cpu) 0 9)) 0) (raise :specification)))
     (t (when (/= (logand ,r 9) 0) (raise :specification)))))
(defmacro hfp-xreg (r)
  `(feature-case
     (:esa390 (when (/= (logand ,r (if (hfp-afp-p cpu) 2 11)) 0) (raise :specification)))
     (t (when (/= (logand ,r 11) 0) (raise :specification)))))

;; The sign, characteristic and fraction of a W-bit image V
(defmacro hfp-s (w v) `(bit-at ,v ,(- w 1)))
(defmacro hfp-c (w v) `(bit-field ,v ,(- w 8) 7))
(defmacro hfp-f (w v) `(bit-field ,v 0 ,(- w 8)))
;; The 28-digit fraction of the pair R, R+2
(defmacro hfp-xf (r)
  `(logior (ash (bit-field (f64 ,r) 0 56) 56) (bit-field (f64 (+ ,r 2)) 0 56)))

(defmacro hfp-raise (e)
  `(cond ((= ,e +exc-exponent-overflow+) (raise :exponent-overflow))
         ((= ,e +exc-exponent-underflow+) (raise :exponent-underflow))
         ((= ,e +exc-significance+) (raise :significance))))

(defmacro hfp-put (n r1 img)
  (ecase n
    (6 `(set-f32 ,r1 (wrap 32 ,img)))
    (14 `(set-f64 ,r1 (wrap 64 ,img)))
    (28 (let ((v (gensym "V")))
          `(let ((,v ,img))
             (set-f64 ,r1 (bit-field ,v 64 64))
             (set-f64 (+ ,r1 2) (wrap 64 ,v)))))))

(defmacro hfp-deliver (n r1 record &key cc)
  "write the N-digit result of RECORD to R1 under the program mask, set the
   condition code when CC, then raise the exception it has"
  (let ((p (gensym "P")) (e (gensym "E")))
    `(let* ((,p ,record) (,e (hfp-exc (s390-pm cpu) ,p)))
       (hfp-put ,n ,r1 (hfp-image (s390-pm cpu) ,n ,p))
       ,@(when cc `((set-cc (hfp-cc (s390-pm cpu) ,p))))
       (hfp-raise ,e))))

(defmacro hfp-sl-add (w r1 b sub norm)
  "add (SUB 0) or subtract (SUB 1) the W-bit image B to the short (W 32) or long (W 64) R1"
  (let ((x (gensym "A")) (y (gensym "B")) (n (if (= w 32) 6 14)))
    `(let ((,x ,(if (= w 32) `(f32 ,r1) `(f64 ,r1))) (,y ,b))
       (hfp-deliver ,n ,r1
                    (hfp-add ,n (hfp-s ,w ,x) (hfp-c ,w ,x) (hfp-f ,w ,x)
                             (logxor ,sub (hfp-s ,w ,y)) (hfp-c ,w ,y) (hfp-f ,w ,y) ,norm)
                    :cc t))))

(defmacro hfp-x-add (r1 r2 sub)
  "add (SUB 0) or subtract (SUB 1) the extended pair R2 to the pair R1, normalized"
  `(hfp-deliver 28 ,r1
                (hfp-add 28 (hfp-s 64 (f64 ,r1)) (hfp-c 64 (f64 ,r1)) (hfp-xf ,r1)
                         (logxor ,sub (hfp-s 64 (f64 ,r2))) (hfp-c 64 (f64 ,r2)) (hfp-xf ,r2) 1)
                :cc t))

(defmacro hfp-sl-cmp (w r1 b)
  (let ((x (gensym "A")) (y (gensym "B")) (n (if (= w 32) 6 14)))
    `(let ((,x ,(if (= w 32) `(f32 ,r1) `(f64 ,r1))) (,y ,b))
       (set-cc (hfp-cmp-cc ,n (hfp-s ,w ,x) (hfp-c ,w ,x) (hfp-f ,w ,x)
                           (hfp-s ,w ,y) (hfp-c ,w ,y) (hfp-f ,w ,y))))))

(defmacro hfp-sl-mul (w rn r1 b)
  "multiply the W-bit R1 by the W-bit image B into an RN-digit result at R1"
  (let ((x (gensym "A")) (y (gensym "B")) (n (if (= w 32) 6 14)))
    `(let ((,x ,(if (= w 32) `(f32 ,r1) `(f64 ,r1))) (,y ,b))
       (hfp-deliver ,rn ,r1
                    (hfp-mul ,n ,rn (hfp-s ,w ,x) (hfp-c ,w ,x) (hfp-f ,w ,x)
                             (hfp-s ,w ,y) (hfp-c ,w ,y) (hfp-f ,w ,y))))))

(defmacro hfp-sl-div (w r1 b)
  "divide the W-bit R1 by the W-bit image B; a zero divisor fraction is a
   floating-point-divide exception, which suppresses [S370POP] 9-9, 6-20"
  (let ((x (gensym "A")) (y (gensym "B")) (n (if (= w 32) 6 14)))
    `(let ((,x ,(if (= w 32) `(f32 ,r1) `(f64 ,r1))) (,y ,b))
       (when (= (hfp-f ,w ,y) 0) (raise :fp-divide))
       (hfp-deliver ,n ,r1
                    (hfp-div ,n (hfp-s ,w ,x) (hfp-c ,w ,x) (hfp-f ,w ,x)
                             (hfp-s ,w ,y) (hfp-c ,w ,y) (hfp-f ,w ,y))))))

(defmacro hfp-sign-op (w r1 v op)
  "LOAD AND TEST, COMPLEMENT, POSITIVE or NEGATIVE (OP :test :complement
   :positive :negative) of the W-bit image V into R1: the sign bit set,
   inverted or cleared even with a zero fraction, the characteristic and
   fraction unchanged; CC 0 for a zero fraction, else 1 minus, 2 plus
   [S370POP] 9-11, 9-12"
  (let ((x (gensym "V")) (sb (ash 1 (- w 1))))
    `(let ((,x ,(ecase op
                  (:test v)
                  (:complement `(logxor ,v ,sb))
                  (:positive `(logand ,v ,(- sb 1)))
                  (:negative `(logior ,v ,sb)))))
       ,(if (= w 32) `(set-f32 ,r1 ,x) `(set-f64 ,r1 ,x))
       (set-cc (cond ((= (hfp-f ,w ,x) 0) 0) ((= (hfp-s ,w ,x) 1) 1) (t 2))))))

;;; ---- LOAD AND TEST, COMPLEMENT, POSITIVE, NEGATIVE [S370POP] 9-11, 9-12 ----

(defs390 lter (:since :s360) (:doc "Load and Test (short HFP)")
  (hfp-reg r1) (hfp-reg r2) (hfp-sign-op 32 r1 (f32 r2) :test))
(defs390 ltdr (:since :s360) (:doc "Load and Test (long HFP)")
  (hfp-reg r1) (hfp-reg r2) (hfp-sign-op 64 r1 (f64 r2) :test))
(defs390 lcer (:since :s360) (:doc "Load Complement (short HFP)")
  (hfp-reg r1) (hfp-reg r2) (hfp-sign-op 32 r1 (f32 r2) :complement))
(defs390 lcdr (:since :s360) (:doc "Load Complement (long HFP)")
  (hfp-reg r1) (hfp-reg r2) (hfp-sign-op 64 r1 (f64 r2) :complement))
(defs390 lper (:since :s360) (:doc "Load Positive (short HFP)")
  (hfp-reg r1) (hfp-reg r2) (hfp-sign-op 32 r1 (f32 r2) :positive))
(defs390 lpdr (:since :s360) (:doc "Load Positive (long HFP)")
  (hfp-reg r1) (hfp-reg r2) (hfp-sign-op 64 r1 (f64 r2) :positive))
(defs390 lner (:since :s360) (:doc "Load Negative (short HFP)")
  (hfp-reg r1) (hfp-reg r2) (hfp-sign-op 32 r1 (f32 r2) :negative))
(defs390 lndr (:since :s360) (:doc "Load Negative (long HFP)")
  (hfp-reg r1) (hfp-reg r2) (hfp-sign-op 64 r1 (f64 r2) :negative))

;;; ---- ADD and SUBTRACT NORMALIZED [S370POP] 9-6, 9-14 ----------------------

(defs390 aer (:since :s360) (:doc "Add Normalized (short HFP)")
  (hfp-reg r1) (hfp-reg r2) (hfp-sl-add 32 r1 (f32 r2) 0 1))
(defs390 ae  (:since :s360) (:doc "Add Normalized (short HFP)")
  (hfp-reg r1) (hfp-sl-add 32 r1 (mem 32 (ea-xbd x2 b1 d1)) 0 1))
(defs390 adr (:since :s360) (:doc "Add Normalized (long HFP)")
  (hfp-reg r1) (hfp-reg r2) (hfp-sl-add 64 r1 (f64 r2) 0 1))
(defs390 ad  (:since :s360) (:doc "Add Normalized (long HFP)")
  (hfp-reg r1) (hfp-sl-add 64 r1 (mem 64 (ea-xbd x2 b1 d1)) 0 1))
(defs390 ser (:since :s360) (:doc "Subtract Normalized (short HFP)")
  (hfp-reg r1) (hfp-reg r2) (hfp-sl-add 32 r1 (f32 r2) 1 1))
(defs390 se  (:since :s360) (:doc "Subtract Normalized (short HFP)")
  (hfp-reg r1) (hfp-sl-add 32 r1 (mem 32 (ea-xbd x2 b1 d1)) 1 1))
(defs390 sdr (:since :s360) (:doc "Subtract Normalized (long HFP)")
  (hfp-reg r1) (hfp-reg r2) (hfp-sl-add 64 r1 (f64 r2) 1 1))
(defs390 sd  (:since :s360) (:doc "Subtract Normalized (long HFP)")
  (hfp-reg r1) (hfp-sl-add 64 r1 (mem 64 (ea-xbd x2 b1 d1)) 1 1))
(defs390 axr (:since :s370) (:doc "Add Normalized (extended HFP)")
  (hfp-xreg r1) (hfp-xreg r2) (hfp-x-add r1 r2 0))
(defs390 sxr (:since :s370) (:doc "Subtract Normalized (extended HFP)")
  (hfp-xreg r1) (hfp-xreg r2) (hfp-x-add r1 r2 1))

;;; ---- ADD and SUBTRACT UNNORMALIZED [S370POP] 9-7, 9-15 --------------------
;;; No left shift, so no exponent underflow; the zero test leaves out the guard digit.

(defs390 aur (:since :s360) (:doc "Add Unnormalized (short HFP)")
  (hfp-reg r1) (hfp-reg r2) (hfp-sl-add 32 r1 (f32 r2) 0 0))
(defs390 au  (:since :s360) (:doc "Add Unnormalized (short HFP)")
  (hfp-reg r1) (hfp-sl-add 32 r1 (mem 32 (ea-xbd x2 b1 d1)) 0 0))
(defs390 awr (:since :s360) (:doc "Add Unnormalized (long HFP)")
  (hfp-reg r1) (hfp-reg r2) (hfp-sl-add 64 r1 (f64 r2) 0 0))
(defs390 aw  (:since :s360) (:doc "Add Unnormalized (long HFP)")
  (hfp-reg r1) (hfp-sl-add 64 r1 (mem 64 (ea-xbd x2 b1 d1)) 0 0))
(defs390 sur (:since :s360) (:doc "Subtract Unnormalized (short HFP)")
  (hfp-reg r1) (hfp-reg r2) (hfp-sl-add 32 r1 (f32 r2) 1 0))
(defs390 su  (:since :s360) (:doc "Subtract Unnormalized (short HFP)")
  (hfp-reg r1) (hfp-sl-add 32 r1 (mem 32 (ea-xbd x2 b1 d1)) 1 0))
(defs390 swr (:since :s360) (:doc "Subtract Unnormalized (long HFP)")
  (hfp-reg r1) (hfp-reg r2) (hfp-sl-add 64 r1 (f64 r2) 1 0))
(defs390 sw  (:since :s360) (:doc "Subtract Unnormalized (long HFP)")
  (hfp-reg r1) (hfp-sl-add 64 r1 (mem 64 (ea-xbd x2 b1 d1)) 1 0))

;;; ---- COMPARE [S370POP] 9-8 ------------------------------------------------

(defs390 cer (:since :s360) (:doc "Compare (short HFP)")
  (hfp-reg r1) (hfp-reg r2) (hfp-sl-cmp 32 r1 (f32 r2)))
(defs390 ce  (:since :s360) (:doc "Compare (short HFP)")
  (hfp-reg r1) (hfp-sl-cmp 32 r1 (mem 32 (ea-xbd x2 b1 d1))))
(defs390 cdr (:since :s360) (:doc "Compare (long HFP)")
  (hfp-reg r1) (hfp-reg r2) (hfp-sl-cmp 64 r1 (f64 r2)))
(defs390 cd  (:since :s360) (:doc "Compare (long HFP)")
  (hfp-reg r1) (hfp-sl-cmp 64 r1 (mem 64 (ea-xbd x2 b1 d1))))

;;; ---- MULTIPLY [S370POP] 9-13 ----------------------------------------------
;;; ME and MER (binutils mde, mder) give a long product of short operands;
;;; MXD and MXDR an extended product of long operands, the multiplicand the
;;; high-order part of R1.

(defs390 mder (:since :s360) (:doc "Multiply (short to long HFP), MER")
  (hfp-reg r1) (hfp-reg r2) (hfp-sl-mul 32 14 r1 (f32 r2)))
(defs390 mde  (:since :s360) (:doc "Multiply (short to long HFP), ME")
  (hfp-reg r1) (hfp-sl-mul 32 14 r1 (mem 32 (ea-xbd x2 b1 d1))))
(defs390 mdr  (:since :s360) (:doc "Multiply (long HFP)")
  (hfp-reg r1) (hfp-reg r2) (hfp-sl-mul 64 14 r1 (f64 r2)))
(defs390 md   (:since :s360) (:doc "Multiply (long HFP)")
  (hfp-reg r1) (hfp-sl-mul 64 14 r1 (mem 64 (ea-xbd x2 b1 d1))))
(defs390 mxdr (:since :s370) (:doc "Multiply (long to extended HFP)")
  (hfp-xreg r1) (hfp-reg r2) (hfp-sl-mul 64 28 r1 (f64 r2)))
(defs390 mxd  (:since :s370) (:doc "Multiply (long to extended HFP)")
  (hfp-xreg r1) (hfp-sl-mul 64 28 r1 (mem 64 (ea-xbd x2 b1 d1))))
(defs390 mxr  (:since :s370) (:doc "Multiply (extended HFP)")
  (hfp-xreg r1) (hfp-xreg r2)
  (hfp-deliver 28 r1
               (hfp-mul 28 28 (hfp-s 64 (f64 r1)) (hfp-c 64 (f64 r1)) (hfp-xf r1)
                        (hfp-s 64 (f64 r2)) (hfp-c 64 (f64 r2)) (hfp-xf r2))))

;;; ---- DIVIDE [S370POP] 9-9 and HALVE [S370POP] 9-10 -------------------------

(defs390 der (:since :s360) (:doc "Divide (short HFP)")
  (hfp-reg r1) (hfp-reg r2) (hfp-sl-div 32 r1 (f32 r2)))
(defs390 de  (:since :s360) (:doc "Divide (short HFP)")
  (hfp-reg r1) (hfp-sl-div 32 r1 (mem 32 (ea-xbd x2 b1 d1))))
(defs390 ddr (:since :s360) (:doc "Divide (long HFP)")
  (hfp-reg r1) (hfp-reg r2) (hfp-sl-div 64 r1 (f64 r2)))
(defs390 dd  (:since :s360) (:doc "Divide (long HFP)")
  (hfp-reg r1) (hfp-sl-div 64 r1 (mem 64 (ea-xbd x2 b1 d1))))

(defs390 her (:since :s360) (:doc "Halve (short HFP)")
  (hfp-reg r1) (hfp-reg r2)
  (let ((v (f32 r2)))
    (hfp-deliver 6 r1 (hfp-halve 6 (hfp-s 32 v) (hfp-c 32 v) (hfp-f 32 v)))))
(defs390 hdr (:since :s360) (:doc "Halve (long HFP)")
  (hfp-reg r1) (hfp-reg r2)
  (let ((v (f64 r2)))
    (hfp-deliver 14 r1 (hfp-halve 14 (hfp-s 64 v) (hfp-c 64 v) (hfp-f 64 v)))))

;;; ---- LOAD ROUNDED [S370POP] 9-12 --------------------------------------------
;;; LRER (binutils ledr) rounds long to short at bit 32; LRDR (binutils ldxr)
;;; rounds extended to long at bit 72, the first fraction bit of the low-order
;;; part. Only exponent overflow can occur; the condition code is unchanged.

(defs390 ledr (:since :s370) (:doc "Load Rounded (long to short HFP), LRER")
  (hfp-reg r1) (hfp-reg r2)
  (let ((v (f64 r2)))
    (hfp-deliver 6 r1 (hfp-round 6 (hfp-s 64 v) (hfp-c 64 v) (hfp-f 64 v)))))
(defs390 ldxr (:since :s370) (:doc "Load Rounded (extended to long HFP), LRDR")
  (hfp-reg r1) (hfp-xreg r2)
  (let ((v (f64 r2)))
    (hfp-deliver 14 r1 (hfp-round 14 (hfp-s 64 v) (hfp-c 64 v) (hfp-xf r2)))))
