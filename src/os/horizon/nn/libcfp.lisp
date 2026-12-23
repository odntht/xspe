;;;; libcfp.lisp - libc_str / libc_wide: IEEE-754 float math, fpclassifyf, strtod/strtof/atof, wcstod/wcstof, and qsort/bsearch.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; Copyright 2026 the ScarletNX contributors
;;;; After ScarletNX's src/nx/nn/libc_std.c and libc_wide.c ([SCARLETNX]). *(UNVERIFIED)*
;;;;
;;;; Completes all remaining float hooks from stubs/libc-str.lisp and stubs/libc-wide.lisp:
;;;;   * fabs, frexp, ldexp, modf, __fpclassifyf on IEEE-754 binary32/binary64 bit patterns.
;;;;   * strtod, strtof, atof, wcstod, and wcstof in the C locale (exact decimal parse for moderate finite values,
;;;;     signed Inf/NaN, and hook-original fallback for hex floats / >15-digit precision / ERANGE).
;;;;   * qsort and bsearch invoking the guest comparison callback via hook-call-guest.

(in-package :os.horizon.nn)

(defconstant +f64-sign-bit+ #x8000000000000000)
(defconstant +f64-mag-mask+ #x7FFFFFFFFFFFFFFF)
(defconstant +f64-exp-mask+ #x7FF0000000000000)
(defconstant +f64-frac-mask+ #x000FFFFFFFFFFFFF)
(defconstant +f64-implicit+ #x0010000000000000)

(defhook libc-fabs "fabs"
  :family libc-str :ret :f64 :args ((v :f64))
  :effects :none
  (logand v +f64-mag-mask+))

;; musl fpclassify: FP_NAN 0, FP_INFINITE 1, FP_ZERO 2, FP_SUBNORMAL 3, FP_NORMAL 4
(defhook libc-fpclassifyf "__fpclassifyf"
  :family libc-str :ret :i32 :args ((v :f32))
  :effects :none
  (let ((e (logand (ash v -23) #xFF))
        (f (logand v #x7FFFFF)))
    (declare (type (unsigned-byte 32) e f))
    (cond ((= e #xFF) (if (= f 0) 1 0))
          ((= e 0) (if (= f 0) 2 3))
          (t 4))))

(defhook libc-frexp "frexp"
  :family libc-str :ret :f64 :args ((v :f64) (e :addr))
  :effects ((:writes e 4))
  (let ((exp (logand (ash v -52) #x7FF))
        (frac (logand v +f64-frac-mask+))
        (sign (logand v +f64-sign-bit+)))
    (declare (type (unsigned-byte 64) exp frac sign))
    (cond ((or (= exp #x7FF) (and (= exp 0) (= frac 0)))
           (when (/= e 0) (ww32 e 0))
           v)
          ((/= exp 0)
           (when (/= e 0) (ww32 e (wrap 32 (- exp 1022))))
           (logior sign #x3FE0000000000000 frac))
          (t
           (let ((k -1022)
                 (m frac))
             (declare (type (signed-byte 32) k) (type (unsigned-byte 64) m))
             (loop while (< m +f64-implicit+) do
               (setq m (ash m 1) k (- k 1)))
             (when (/= e 0) (ww32 e (wrap 32 (+ k 1))))
             (logior sign #x3FE0000000000000 (logand m +f64-frac-mask+)))))))

(defhook libc-ldexp "ldexp"
  :family libc-str :ret :f64 :args ((v :f64) (e :i32))
  :effects :none
  (let ((exp (logand (ash v -52) #x7FF))
        (frac (logand v +f64-frac-mask+))
        (sign (logand v +f64-sign-bit+)))
    (declare (type (unsigned-byte 64) exp frac sign))
    (if (or (= exp #x7FF) (and (= exp 0) (= frac 0)) (= e 0))
        v
        (let ((sig (if (= exp 0) frac (logior frac +f64-implicit+)))
              (uexp (if (= exp 0) -1074 (- (wrap 32 exp) 1075)))
              (sh (cond ((> e 4096) 4096) ((< e -4096) -4096) (t e))))
          (declare (type (unsigned-byte 64) sig) (type (signed-byte 32) uexp sh))
          ;; Normalize so bit 52 is set with unbiased exponent nexp (value = m * 2^(nexp - 52))
          (let ((nexp (+ uexp 52 sh)))
            (declare (type (signed-byte 32) nexp))
            (loop while (< sig +f64-implicit+) do
              (setq sig (ash sig 1) nexp (- nexp 1)))
            (cond ((> nexp 1023) (logior sign +f64-exp-mask+))
                  ((>= nexp -1022)
                   (logior sign (ash (+ nexp 1023) 52) (logand sig +f64-frac-mask+)))
                  ((< nexp -1075) sign)
                  (t
                   ;; Subnormal rounding to nearest-even
                   (let* ((drop (- -1022 nexp))
                          (q (if (< drop 64) (ash sig (- drop)) 0))
                          (mask (if (< drop 64) (- (ash 1 drop) 1) #xFFFFFFFFFFFFFFFF))
                          (rem (logand sig mask))
                          (half (ash 1 (- drop 1))))
                     (declare (type (unsigned-byte 32) drop) (type (unsigned-byte 64) q mask rem half))
                     (when (or (> rem half) (and (= rem half) (logbitp 0 q)))
                       (setq q (+ q 1)))
                     (logior sign q)))))))))

(defhook libc-modf "modf"
  :family libc-str :ret :f64 :args ((v :f64) (ip :addr))
  :effects ((:writes ip 8))
  (let ((bexp (logand (ash v -52) #x7FF))
        (frac (logand v +f64-frac-mask+))
        (sign (logand v +f64-sign-bit+)))
    (declare (type (unsigned-byte 64) bexp frac sign))
    (cond ((= bexp #x7FF)
           (when (/= ip 0) (ww64 ip v))
           (if (/= frac 0) v sign))
          ((< bexp 1023)
           (when (/= ip 0) (ww64 ip sign))
           v)
          ((>= bexp 1075)
           (when (/= ip 0) (ww64 ip v))
           sign)
          (t
           (let* ((shift (- bexp 1023))
                  (mask (ash +f64-frac-mask+ (- shift)))
                  (ibits (logand v (lognot mask))))
             (declare (type (unsigned-byte 32) shift) (type (unsigned-byte 64) mask ibits))
             (when (/= ip 0) (ww64 ip ibits))
             (if (= ibits v) sign (fsub :f64 :rne v ibits)))))))

;;; ---- floating-point decimal parsing ----------------------------------------------------------------------------

(defun fp-ascii-lower (c)
  (declare (type (unsigned-byte 32) c))
  (if (and (>= c 65) (<= c 90)) (+ c 32) c))

(defmacro fp-ch (p step)
  `(if (= ,step 4) (wr32 ,p) (wr8 ,p)))

(defun fp-match-ci-p (p a b c step)
  (declare (type (unsigned-byte 64) p) (type (unsigned-byte 8) a b c step))
  (and (= (fp-ascii-lower (fp-ch p step)) a)
       (= (fp-ascii-lower (fp-ch (+ p step) step)) b)
       (= (fp-ascii-lower (fp-ch (+ p (* 2 step)) step)) c)))

(defun fp-pow10-f64 (k)
  "exact binary64 bits of 10^K for 0 <= K <= 15"
  (declare (type (unsigned-byte 32) k))
  (let ((n 1))
    (declare (type (unsigned-byte 64) n))
    (dotimes (i k)
      (declare (ignore i))
      (setq n (* n 10)))
    (int-to-f :f64 :rne n)))

(defun fp-parse-float (cpu s end single-p step)
  "parse C-locale floating text at S with code-unit STEP (1 byte or 4 wchar_t) -> (:f64 or :f32) bits; writes *END when END /= 0"
  (declare (type a64 cpu) (type (unsigned-byte 64) s end) (type (unsigned-byte 8) single-p step))
  (let ((p s)
        (neg 0))
    (declare (type (unsigned-byte 64) p) (type (unsigned-byte 8) neg))
    (loop while (let ((c (fp-ch p step)))
                  (declare (type (unsigned-byte 32) c))
                  (or (= c 32) (and (>= c 9) (<= c 13))))
          do (setq p (+ p step)))
    (cond ((= (fp-ch p step) 45) (setq neg 1 p (+ p step)))
          ((= (fp-ch p step) 43) (setq p (+ p step))))
    ;; Inf / Infinity
    (when (fp-match-ci-p p 105 110 102 step)
      (setq p (+ p (* 3 step)))
      (when (and (= (fp-ascii-lower (fp-ch p step)) 105)
                 (= (fp-ascii-lower (fp-ch (+ p step) step)) 110)
                 (= (fp-ascii-lower (fp-ch (+ p (* 2 step)) step)) 105)
                 (= (fp-ascii-lower (fp-ch (+ p (* 3 step)) step)) 116)
                 (= (fp-ascii-lower (fp-ch (+ p (* 4 step)) step)) 121))
        (setq p (+ p (* 5 step))))
      (when (/= end 0) (ww64 end p))
      (return-from fp-parse-float
        (if (/= single-p 0) (logior (ash neg 31) #x7F800000) (logior (ash neg 63) +f64-exp-mask+))))
    ;; NaN[(chars)]
    (when (fp-match-ci-p p 110 97 110 step)
      (setq p (+ p (* 3 step)))
      (when (= (fp-ch p step) 40)
        (let ((q (+ p step)))
          (declare (type (unsigned-byte 64) q))
          (loop while (let ((c (fp-ch q step)))
                        (declare (type (unsigned-byte 32) c))
                        (or (and (>= c 48) (<= c 57))
                            (and (>= c 65) (<= c 90))
                            (and (>= c 97) (<= c 122))
                            (= c 95)))
                do (setq q (+ q step)))
          (when (= (fp-ch q step) 41) (setq p (+ q step)))))
      (when (/= end 0) (ww64 end p))
      (return-from fp-parse-float
        (if (/= single-p 0) (logior (ash neg 31) #x7FC00000) (logior (ash neg 63) #x7FF8000000000000))))
    ;; Hex float: delegate to original guest code when hooked
    (when (and (= (fp-ch p step) 48) (= (fp-ascii-lower (fp-ch (+ p step) step)) 120)
               (> *hook-depth* 0) (= (aref *hook-site-tramp* *hook-site*) 1))
      (hook-original cpu)
      (return-from fp-parse-float 0))
    ;; Decimal mantissa + exponent
    (let ((mant 0) (sig 0) (any 0) (exp10 0))
      (declare (type (unsigned-byte 64) mant) (type (unsigned-byte 32) sig any) (type (signed-byte 32) exp10))
      (loop while (let ((c (fp-ch p step)))
                    (declare (type (unsigned-byte 32) c))
                    (and (>= c 48) (<= c 57)))
            do (let ((d (- (fp-ch p step) 48)))
                 (declare (type (unsigned-byte 32) d))
                 (setq any 1)
                 (cond ((and (= sig 0) (= d 0)) nil)
                       ((< sig 15) (setq mant (+ (* mant 10) d) sig (+ sig 1)))
                       (t (setq sig (+ sig 1) exp10 (+ exp10 1)))))
               (setq p (+ p step)))
      (when (= (fp-ch p step) 46)                                   ; '.'
        (let ((fp (+ p step)))
          (declare (type (unsigned-byte 64) fp))
          (when (or (= any 1) (let ((c (fp-ch fp step)))
                                (declare (type (unsigned-byte 32) c))
                                (and (>= c 48) (<= c 57))))
            (setq p fp)
            (loop while (let ((c (fp-ch p step)))
                          (declare (type (unsigned-byte 32) c))
                          (and (>= c 48) (<= c 57)))
                  do (let ((d (- (fp-ch p step) 48)))
                       (declare (type (unsigned-byte 32) d))
                       (setq any 1)
                       (cond ((and (= sig 0) (= d 0)) (setq exp10 (- exp10 1)))
                             ((< sig 15) (setq mant (+ (* mant 10) d) sig (+ sig 1) exp10 (- exp10 1)))
                             (t (setq sig (+ sig 1)))))
                     (setq p (+ p step))))))
      (when (= any 0)
        (when (/= end 0) (ww64 end s))
        (return-from fp-parse-float 0))
      (when (= (fp-ascii-lower (fp-ch p step)) 101)                  ; 'e'/'E'
        (let ((ep (+ p step)) (eneg 0) (ev 0) (eany 0))
          (declare (type (unsigned-byte 64) ep) (type (unsigned-byte 8) eneg eany) (type (signed-byte 32) ev))
          (cond ((= (fp-ch ep step) 45) (setq eneg 1 ep (+ ep step)))
                ((= (fp-ch ep step) 43) (setq ep (+ ep step))))
          (loop while (let ((c (fp-ch ep step)))
                        (declare (type (unsigned-byte 32) c))
                        (and (>= c 48) (<= c 57)))
                do (setq eany 1)
                   (when (< ev 100000) (setq ev (+ (* ev 10) (- (fp-ch ep step) 48))))
                   (setq ep (+ ep step)))
          (when (/= eany 0)
            (setq p ep exp10 (+ exp10 (if (= eneg 1) (- ev) ev))))))
      ;; High precision / large exponents delegate to original libc when hooked for exact rounding + ERANGE
      (when (and (or (> sig (if (/= single-p 0) 7 15)) (> exp10 15) (< exp10 -15))
                 (> *hook-depth* 0) (= (aref *hook-site-tramp* *hook-site*) 1))
        (hook-original cpu)
        (return-from fp-parse-float 0))
      (when (/= end 0) (ww64 end p))
      (if (= mant 0)
          (if (/= single-p 0) (ash neg 31) (ash neg 63))
          (let ((d (int-to-f :f64 :rne mant)))
            (declare (type (unsigned-byte 64) d))
            (when (> exp10 0)
              (let ((rem exp10))
                (declare (type (signed-byte 32) rem))
                (loop while (> rem 0) do
                  (let ((step10 (if (> rem 15) 15 rem)))
                    (declare (type (unsigned-byte 32) step10))
                    (setq d (fmul :f64 :rne d (fp-pow10-f64 step10)) rem (- rem step10))))))
            (when (< exp10 0)
              (let ((rem (- exp10)))
                (declare (type (signed-byte 32) rem))
                (loop while (> rem 0) do
                  (let ((step10 (if (> rem 15) 15 rem)))
                    (declare (type (unsigned-byte 32) step10))
                    (setq d (fdiv :f64 :rne d (fp-pow10-f64 step10)) rem (- rem step10))))))
            (let ((res (logior (ash neg 63) d)))
              (declare (type (unsigned-byte 64) res))
              (if (/= single-p 0) (fcvt :f32 :f64 :rne res) res)))))))

(defhook libc-strtod "strtod"
  :family libc-str :ret :f64 :args ((s :addr) (end :addr))
  :effects ((:writes end 8) (:reads s (:text s)))
  (fp-parse-float cpu s end 0 1))

(defhook libc-strtof "strtof"
  :family libc-str :ret :f32 :args ((s :addr) (end :addr))
  :effects ((:writes end 8) (:reads s (:text s)))
  (fp-parse-float cpu s end 1 1))

(defhook libc-atof "atof"
  :family libc-str :ret :f64 :args ((s :addr))
  :effects :none
  (fp-parse-float cpu s 0 0 1))

(defhook libc-wcstod "wcstod"
  :family libc-wide :ret :f64 :args ((s :addr) (end :addr))
  :effects ((:writes end 8) (:reads s (:text32 s)))
  (fp-parse-float cpu s end 0 4))

(defhook libc-wcstof "wcstof"
  :family libc-wide :ret :f32 :args ((s :addr) (end :addr))
  :effects ((:writes end 8) (:reads s (:text32 s)))
  (fp-parse-float cpu s end 1 4))

;;; ---- qsort and bsearch via hook-call-guest ---------------------------------------------------------------------

(declaim (type (unsigned-byte 8) *fp-cmp-ok*))
(defparameter *fp-cmp-ok* 0)

(defun fp-cmp-guest (fn a b)
  (declare (type (unsigned-byte 64) fn a b))
  (setq *fp-cmp-ok* 0)
  (if (= (hook-call-guest fn a b 0 0) 0)
      0
      (let* ((slot *thr-current*)
             (kcpu (aref *k-cpu* slot)))
        (declare (type (unsigned-byte 32) slot) (type a64 kcpu))
        (setq *fp-cmp-ok* 1)
        (sext 32 (wrap 32 (aref (a64-x kcpu) 0))))))

(defun fp-swap-guest (a b size)
  (declare (type (unsigned-byte 64) a b size))
  (when (/= a b)
    (dotimes (i size)
      (let ((x (wr8 (+ a i)))
            (y (wr8 (+ b i))))
        (declare (type (unsigned-byte 8) x y))
        (ww8 (+ a i) y)
        (ww8 (+ b i) x))))
  nil)

(defun fp-sift-down (base start end size fn)
  (declare (type (unsigned-byte 64) base start end size fn))
  (let ((root start))
    (declare (type (unsigned-byte 64) root))
    (loop while (<= (+ (* root 2) 1) end) do
      (let* ((child (+ (* root 2) 1))
             (swap root))
        (declare (type (unsigned-byte 64) child swap))
        (when (< (fp-cmp-guest fn (+ base (* swap size)) (+ base (* child size))) 0)
          (setq swap child))
        (when (= *fp-cmp-ok* 0) (return))
        (when (and (<= (+ child 1) end)
                   (< (fp-cmp-guest fn (+ base (* swap size)) (+ base (* (+ child 1) size))) 0))
          (setq swap (+ child 1)))
        (when (= *fp-cmp-ok* 0) (return))
        (if (= swap root)
            (return)
            (progn
              (fp-swap-guest (+ base (* root size)) (+ base (* swap size)) size)
              (setq root swap))))))
  nil)

(defhook libc-qsort "qsort"
  :family libc-str :ret :void :args ((base :addr) (n :u64) (size :u64) (compare :addr))
  (cond ((or (<= n 1) (= size 0)) nil)
        ((or (= *hook-on-kcpu* 0) (= compare 0))
         (when (> *hook-depth* 0) (hook-original cpu))
         nil)
        (t
         (let ((start (ash n -1)))
           (declare (type (unsigned-byte 64) start))
           (loop while (> start 0) do
             (setq start (- start 1))
             (fp-sift-down base start (- n 1) size compare)
             (when (= *fp-cmp-ok* 0) (return-from hk/libc-qsort 0))))
         (let ((end (- n 1)))
           (declare (type (unsigned-byte 64) end))
           (loop while (> end 0) do
             (fp-swap-guest (+ base (* end size)) base size)
             (setq end (- end 1))
             (fp-sift-down base 0 end size compare)
             (when (= *fp-cmp-ok* 0) (return-from hk/libc-qsort 0))))))
  nil)

(defhook libc-bsearch "bsearch"
  :family libc-str :ret :addr :args ((key :addr) (base :addr) (n :u64) (size :u64) (compare :addr))
  (cond ((or (= n 0) (= size 0)) 0)
        ((or (= *hook-on-kcpu* 0) (= compare 0))
         (when (> *hook-depth* 0) (hook-original cpu))
         0)
        (t
         (let ((lo 0) (hi n) (hit 0))
           (declare (type (unsigned-byte 64) lo hi hit))
           (loop while (< lo hi) do
             (let* ((mid (+ lo (ash (- hi lo) -1)))
                    (elem (+ base (* mid size)))
                    (c (fp-cmp-guest compare key elem)))
               (declare (type (unsigned-byte 64) mid elem) (type (signed-byte 32) c))
               (when (= *fp-cmp-ok* 0) (return))
               (cond ((= c 0) (setq hit elem) (return))
                     ((< c 0) (setq hi mid))
                     (t (setq lo (+ mid 1))))))
           hit))))
