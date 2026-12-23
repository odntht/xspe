;;;; libcnum.lisp - libc_str: the C library's character classes, number conversions and integer arithmetic.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; Copyright 2026 the ScarletNX contributors
;;;; After ScarletNX's src/nx/nn/libc_std.c ([SCARLETNX]).
;;;;
;;;; The integer functions of ctype.h and stdlib.h that a module exports
;;;; ([C23] 7.4, 7.24 *(unverified)*), htonl and htons, and the
;;;; pseudo-random numbers, as the SDK's C library (musl's) does them in its
;;;; only locale, C (ScarletNX's libc_std.c):
;;;;
;;;;   * A character class takes an int that is EOF or an unsigned char's
;;;;     value, and gives 1 or 0. Any other value is in no class, and
;;;;     tolower and toupper give it back as it is. The classes are ASCII's.
;;;;   * atoi, atol and atoll are musl's: white space, a sign, then decimal
;;;;     digits, with no check of the range (the value wraps).
;;;;   * strtol, strtoul, strtoll and strtoull read as the C standard says:
;;;;     white space, a sign, a "0x" or "0X" before a hexadecimal digit for
;;;;     base 16 or 0, a "0" for octal with base 0, then the digits of the
;;;;     base. With no digit, the value is 0 and the end is the string's
;;;;     start. A value out of range (ERANGE) and a base that is not 0 or 2
;;;;     to 36 (EINVAL) set the calling thread's errno, which only the SDK's
;;;;     own code finds (its __errno_location): then the function's own code
;;;;     runs (hook-original).
;;;;   * div and ldiv divide as the guest's SDIV: a divisor of 0 gives a
;;;;     quotient of 0, the lowest value over -1 gives the lowest value back.
;;;;     div's div_t (two ints) comes back in X0, the quotient low; ldiv's
;;;;     ldiv_t (two longs) in X0 and X1 ([AAPCS64]: a struct of 16 bytes).
;;;;     abs of the lowest value is the lowest value.
;;;;   * rand and srand are musl's 64-bit LCG, seeded with seed - 1, 0 before
;;;;     a call of srand; rand_r is musl's 32-bit generator, tempered
;;;;     *(unverified)*. The state is one word for all threads; hook-install
;;;;     sets it to 0. srand48 and its kin keep their own code.

(in-package :os.horizon.nn)

(declaim (type (unsigned-byte 64) *libc-rand* *num-end*)
         (type (unsigned-byte 32) *num-bad*))
(defparameter *libc-rand* 0)                   ; rand's state
(defparameter *num-end* 0)                     ; num-scan's end
(defparameter *num-bad* 0)                     ; num-scan: 1 out of range or a bad base

(defun libc-num-reset ()
  (setq *libc-rand* 0 *num-end* 0 *num-bad* 0)
  nil)

;;; ---- character classes --------------------------------------------------------------------------------------

;; (ctype-class ch TEST): TEST of the byte c, for an unsigned char's value
(defmacro ctype-class (ch test)
  `(if (or (< ,ch 0) (> ,ch 255))
       0
       (let ((c (wrap 32 ,ch)))
         (declare (type (unsigned-byte 32) c) (ignorable c))
         (if ,test 1 0))))

(defmacro c-in (lo hi) `(and (>= c ,lo) (<= c ,hi)))

(defhook libc-isdigit "isdigit"
  :family libc-str :ret :i32 :args ((ch :i32))
  :effects :none
  (ctype-class ch (c-in 48 57)))
(defhook libc-isupper "isupper"
  :family libc-str :ret :i32 :args ((ch :i32))
  :effects :none
  (ctype-class ch (c-in 65 90)))
(defhook libc-islower "islower"
  :family libc-str :ret :i32 :args ((ch :i32))
  :effects :none
  (ctype-class ch (c-in 97 122)))
(defhook libc-isalpha "isalpha"
  :family libc-str :ret :i32 :args ((ch :i32))
  :effects :none
  (ctype-class ch (or (c-in 65 90) (c-in 97 122))))
(defhook libc-isalnum "isalnum"
  :family libc-str :ret :i32 :args ((ch :i32))
  :effects :none
  (ctype-class ch (or (c-in 48 57) (c-in 65 90) (c-in 97 122))))
(defhook libc-isxdigit "isxdigit"
  :family libc-str :ret :i32 :args ((ch :i32))
  :effects :none
  (ctype-class ch (or (c-in 48 57) (c-in 65 70) (c-in 97 102))))
(defhook libc-isspace "isspace"
  :family libc-str :ret :i32 :args ((ch :i32))
  :effects :none
  (ctype-class ch (or (= c 32) (c-in 9 13))))
(defhook libc-isblank "isblank"
  :family libc-str :ret :i32 :args ((ch :i32))
  :effects :none
  (ctype-class ch (or (= c 32) (= c 9))))
(defhook libc-iscntrl "iscntrl"
  :family libc-str :ret :i32 :args ((ch :i32))
  :effects :none
  (ctype-class ch (or (c-in 0 31) (= c 127))))
(defhook libc-isprint "isprint"
  :family libc-str :ret :i32 :args ((ch :i32))
  :effects :none
  (ctype-class ch (c-in 32 126)))
(defhook libc-isgraph "isgraph"
  :family libc-str :ret :i32 :args ((ch :i32))
  :effects :none
  (ctype-class ch (c-in 33 126)))
(defhook libc-ispunct "ispunct"
  :family libc-str :ret :i32 :args ((ch :i32))
  :effects :none
  (ctype-class ch (and (c-in 33 126) (not (or (c-in 48 57) (c-in 65 90) (c-in 97 122))))))

(defhook libc-tolower "tolower"
  :family libc-str :ret :i32 :args ((ch :i32))
  :effects :none
  (if (and (>= ch 65) (<= ch 90)) (+ ch 32) ch))
(defhook libc-toupper "toupper"
  :family libc-str :ret :i32 :args ((ch :i32))
  :effects :none
  (if (and (>= ch 97) (<= ch 122)) (- ch 32) ch))

;;; ---- numbers from text ----------------------------------------------------------------------------------------

(defun scan-char (p step)
  "one character byte at P (STEP 1 char, STEP 4 UTF-32 wchar clamped below 255)"
  (declare (type (unsigned-byte 64) p) (type (unsigned-byte 32) step))
  (if (= step 1)
      (wr8 p)
      (let ((w (wr32 p)))
        (declare (type (unsigned-byte 32) w))
        (wrap 8 (if (< w 256) w 255)))))

(defun space-byte-p (c)
  (declare (type (unsigned-byte 8) c))
  (or (= c 32) (and (>= c 9) (<= c 13))))

(defun skip-space-step (s step)
  (declare (type (unsigned-byte 64) s) (type (unsigned-byte 32) step))
  (let ((p s))
    (declare (type (unsigned-byte 64) p))
    (loop while (space-byte-p (scan-char p step)) do (setq p (+ p step)))
    p))

(defun skip-space (s)
  (declare (type (unsigned-byte 64) s))
  (skip-space-step s 1))

(defun digit-value (c)
  "the value of the byte C as a digit of a base up to 36, 99 for none"
  (declare (type (unsigned-byte 8) c))
  (cond ((and (>= c 48) (<= c 57)) (- c 48))
        ((and (>= c 65) (<= c 90)) (- c 55))
        ((and (>= c 97) (<= c 122)) (- c 87))
        (t 99)))

;; musl's atoi, atol and atoll: the value of BITS bits, which wraps
(defun num-ato (s bits)
  (declare (type (unsigned-byte 64) s) (type (unsigned-byte 32) bits))
  (let ((p (skip-space s)) (neg 0) (n 0))
    (declare (type (unsigned-byte 64) p n) (type (unsigned-byte 32) neg))
    (cond ((= (wr8 p) 45) (setq neg 1 p (+ p 1)))
          ((= (wr8 p) 43) (setq p (+ p 1))))
    (loop while (and (>= (wr8 p) 48) (<= (wr8 p) 57))
          do (setq n (wrap 64 (- (* n 10) (- (wr8 p) 48))) p (+ p 1)))
    (let ((v (if (= neg 1) n (wrap 64 (- 0 n)))))
      (declare (type (unsigned-byte 64) v))
      (if (= bits 32) (wrap 32 v) v))))

(defhook libc-atoi "atoi"
  :family libc-str :ret :i32 :args ((s :addr))
  :effects :none
  (num-ato s 32))
(defhook libc-atol "atol"
  :family libc-str :ret :i64 :args ((s :addr))
  :effects :none
  (num-ato s 64))
(defhook libc-atoll "atoll"
  :family libc-str :ret :i64 :args ((s :addr))
  :effects :none
  (num-ato s 64))

(defun num-scan-step (s base sgn step)
  "strtol/wcstol (SGN 1) or strtoul/wcstoul (SGN 0) of S in BASE with char stride STEP"
  (declare (type (unsigned-byte 64) s) (type (signed-byte 32) base) (type (unsigned-byte 32) sgn step))
  (setq *num-bad* 0 *num-end* s)
  (if (or (< base 0) (= base 1) (> base 36))
      (progn (setq *num-bad* 1) 0)
      (let ((p (skip-space-step s step)) (neg 0) (b (wrap 32 base)) (y 0) (any 0) (over 0))
        (declare (type (unsigned-byte 64) p y) (type (unsigned-byte 32) neg b any over))
        (cond ((= (scan-char p step) 45) (setq neg 1 p (+ p step)))
              ((= (scan-char p step) 43) (setq p (+ p step))))
        (when (and (or (= b 0) (= b 16)) (= (scan-char p step) 48)
                   (= (logior (scan-char (+ p step) step) 32) 120)
                   (< (digit-value (scan-char (+ p (* step 2)) step)) 16))
          (setq b 16 p (+ p (* step 2))))
        (when (= b 0) (setq b (if (= (scan-char p step) 48) 8 10)))
        (loop while (< (digit-value (scan-char p step)) b)
              do (let ((d (digit-value (scan-char p step))))
                   (declare (type (unsigned-byte 32) d))
                   (if (> y (floor (- #xFFFFFFFFFFFFFFFF d) b))
                       (setq over 1)
                       (setq y (+ (* y b) d)))
                   (setq any 1 p (+ p step))))
        (when (= any 1) (setq *num-end* p))
        (when (or (= over 1)
                  (and (= sgn 1) (= neg 0) (> y #x7FFFFFFFFFFFFFFF))
                  (and (= sgn 1) (= neg 1) (> y #x8000000000000000)))
          (setq *num-bad* 1))
        (if (= neg 1) (wrap 64 (- 0 y)) y))))

(defun num-scan (s base sgn)
  "strtol's (SGN 1) or strtoul's (SGN 0) value of the string S in BASE, as
   64 bits, its end in *NUM-END*; *NUM-BAD* 1 when it is out of range or
   the base is bad (errno's cases)"
  (declare (type (unsigned-byte 64) s) (type (signed-byte 32) base) (type (unsigned-byte 32) sgn))
  (num-scan-step s base sgn 1))

;; the value, its end at END (when not 0); errno's cases to the function's own code
(defun num-strto-step (cpu s end base sgn step)
  (declare (type a64 cpu) (type (unsigned-byte 64) s end) (type (signed-byte 32) base) (type (unsigned-byte 32) sgn step))
  (let ((v (num-scan-step s base sgn step)))
    (declare (type (unsigned-byte 64) v))
    (if (= *num-bad* 1)
        (progn (hook-original cpu) 0)
        (progn (when (/= end 0) (ww64 end *num-end*)) v))))

(defun num-strto (cpu s end base sgn)
  (declare (type a64 cpu) (type (unsigned-byte 64) s end) (type (signed-byte 32) base) (type (unsigned-byte 32) sgn))
  (num-strto-step cpu s end base sgn 1))

(defhook libc-strtol "strtol"
  :family libc-str :ret :i64 :args ((s :addr) (end :addr) (base :i32))
  :effects ((:writes end 8) (:reads s (:text s)))
  (num-strto cpu s end base 1))
(defhook libc-strtoll "strtoll"
  :family libc-str :ret :i64 :args ((s :addr) (end :addr) (base :i32))
  :effects ((:writes end 8) (:reads s (:text s)))
  (num-strto cpu s end base 1))
(defhook libc-strtoul "strtoul"
  :family libc-str :ret :u64 :args ((s :addr) (end :addr) (base :i32))
  :effects ((:writes end 8) (:reads s (:text s)))
  (num-strto cpu s end base 0))
(defhook libc-strtoull "strtoull"
  :family libc-str :ret :u64 :args ((s :addr) (end :addr) (base :i32))
  :effects ((:writes end 8) (:reads s (:text s)))
  (num-strto cpu s end base 0))

;;; ---- integer arithmetic ---------------------------------------------------------------------------------------

(defhook libc-abs "abs"
  :family libc-str :ret :i32 :args ((v :i32))
  :effects :none
  (if (< v 0) (wrap 32 (- 0 v)) v))
(defhook libc-labs "labs"
  :family libc-str :ret :i64 :args ((v :i64))
  :effects :none
  (if (< v 0) (wrap 64 (- 0 v)) v))
(defhook libc-llabs "llabs"
  :family libc-str :ret :i64 :args ((v :i64))
  :effects :none
  (if (< v 0) (wrap 64 (- 0 v)) v))

(defhook libc-div "div"
  :family libc-str :ret :u64 :args ((n :i32) (d :i32))
  :effects :none
  (let* ((q (if (= d 0) 0 (wrap 32 (truncate n d))))
         (r (wrap 32 (- n (* (sext 32 q) d)))))
    (declare (type (unsigned-byte 32) q r))
    (logior q (ash r 32))))

(defhook libc-ldiv "ldiv"
  :family libc-str :ret :i64 :args ((n :i64) (d :i64))
  :effects :none
  (let* ((q (if (= d 0) 0 (wrap 64 (truncate n d))))
         (r (wrap 64 (- n (* (sext 64 q) d)))))
    (declare (type (unsigned-byte 64) q r))
    (setf (aref (a64-x cpu) 1) r)
    q))

(defhook libc-ffs "ffs"
  :family libc-str :ret :i32 :args ((v :i32))
  :effects :none
  (if (= v 0) 0 (+ (ctz 32 v) 1)))
(defhook libc-ffsl "ffsl"
  :family libc-str :ret :i32 :args ((v :i64))
  :effects :none
  (if (= v 0) 0 (+ (ctz 64 v) 1)))

(defhook libc-htonl "htonl"
  :family libc-str :ret :u32 :args ((v :u32))
  :effects :none
  (bswap 32 v))

(defhook libc-htonl "ntohl"
  :family libc-str :ret :u32 :args ((v :u32))
  :effects :none)
(defhook libc-htons "htons"
  :family libc-str :ret :u32 :args ((v :u32))
  :effects :none
  (bswap 16 (wrap 16 v)))

(defhook libc-htons "ntohs"
  :family libc-str :ret :u32 :args ((v :u32))
  :effects :none)

;;; ---- pseudo-random numbers ----------------------------------------------------------------------------------

(defhook libc-rand "rand"
  :family libc-str :ret :i32 :args ()
  (setq *libc-rand* (wrap 64 (+ (* *libc-rand* 6364136223846793005) 1)))
  (ash *libc-rand* -33))

(defhook libc-srand "srand"
  :family libc-str :ret :void :args ((seed :u32))
  (setq *libc-rand* (wrap 32 (- seed 1)))
  nil)

(defhook libc-rand-r "rand_r"
  :family libc-str :ret :i32 :args ((seed :addr))
  :effects ((:writes seed 4) (:reads seed 4))
  (let ((x (wrap 32 (+ (* (wr32 seed) 1103515245) 12345))))
    (declare (type (unsigned-byte 32) x))
    (ww32 seed x)
    (setq x (logxor x (ash x -11)))
    (setq x (logxor x (logand (wrap 32 (ash x 7)) #x9D2C5680)))
    (setq x (logxor x (logand (wrap 32 (ash x 15)) #xEFC60000)))
    (setq x (logxor x (ash x -18)))
    (floor x 2)))
