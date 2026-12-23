;;;; libcstr.lisp - libc_str: the C library's string and memory functions on guest memory.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; Copyright 2026 the ScarletNX contributors
;;;; After ScarletNX's src/nx/nn/libc_std.c ([SCARLETNX]).
;;;;
;;;; The functions of string.h that a module exports ([C23] 7.26
;;;; *(unverified)*), strcasecmp and its kin (POSIX strings.h), and BSD's
;;;; strlcpy and strlcat, as the SDK's C library does them: that library is
;;;; musl's (ScarletNX's libc_std.c), and only its C locale exists. So a
;;;; byte is an unsigned char, the case is ASCII's, and strcoll is strcmp.
;;;;
;;;; A comparison gives musl's value: the difference of the first two bytes
;;;; that differ, as unsigned chars (lower case for strcasecmp and
;;;; strncasecmp), not only its sign *(unverified)*. ScarletNX calls the
;;;; host's functions, whose values can be other numbers of the same sign.
;;;;
;;;; strtok keeps its place in one word for all threads, as the SDK's does
;;;; (ScarletNX's g_strtok); hook-install sets it to 0. strtok_r keeps it in
;;;; the caller's word. Both are musl's: when the string is used up, the
;;;; place becomes 0 (NULL).
;;;;
;;;; memset_s is C11's (annex K): the bytes set up to the destination's
;;;; size, and EINVAL (22) when more were asked or the destination is NULL,
;;;; as ScarletNX does it.

(in-package :os.horizon.nn)

(defconstant +libc-einval+ 22)

(declaim (type (unsigned-byte 64) *libc-strtok* *str-tok-next*))
(defparameter *libc-strtok* 0)                 ; strtok's place, a guest address, 0 none
(defparameter *str-tok-next* 0)                ; str-tok's place after its token

(defun libc-reset ()
  (setq *libc-strtok* 0 *str-tok-next* 0)
  nil)

;;; ---- the helpers ----------------------------------------------------------------------------------------------

(defun lower-byte (c)
  "the C locale's tolower of the byte C"
  (declare (type (unsigned-byte 8) c))
  (if (and (>= c 65) (<= c 90)) (+ c 32) c))

(defun str-len (s)
  (declare (type (unsigned-byte 64) s))
  (let ((n 0))
    (declare (type (unsigned-byte 64) n))
    (loop while (/= (wr8 (+ s n)) 0) do (setq n (+ n 1)))
    n))

(defun str-nlen (s max)
  (declare (type (unsigned-byte 64) s max))
  (let ((n 0))
    (declare (type (unsigned-byte 64) n))
    (loop while (and (< n max) (/= (wr8 (+ s n)) 0)) do (setq n (+ n 1)))
    n))

(defun str-copy (d s n)
  "the N bytes at S to D, from the first up (the ranges do not overlap)"
  (declare (type (unsigned-byte 64) d s n))
  (let ((i 0))
    (declare (type (unsigned-byte 64) i))
    (loop while (< i n) do (ww8 (+ d i) (wr8 (+ s i))) (setq i (+ i 1))))
  nil)

(defun in-set-p (c set)
  "the byte C is one of the string SET's (its terminator is not)"
  (declare (type (unsigned-byte 8) c) (type (unsigned-byte 64) set))
  (let ((i 0) (found 0))
    (declare (type (unsigned-byte 64) i) (type (unsigned-byte 32) found))
    (loop while (and (= found 0) (/= (wr8 (+ set i)) 0))
          do (when (= (wr8 (+ set i)) c) (setq found 1)) (setq i (+ i 1)))
    (= found 1)))

(defun str-spn (s set accept)
  "how many bytes from S are in SET (ACCEPT 1) or not in it (ACCEPT 0)"
  (declare (type (unsigned-byte 64) s set) (type (unsigned-byte 32) accept))
  (let ((n 0))
    (declare (type (unsigned-byte 64) n))
    (loop while (and (/= (wr8 (+ s n)) 0) (= (if (in-set-p (wr8 (+ s n)) set) 1 0) accept))
          do (setq n (+ n 1)))
    n))

(defun str-cmp (a b n fold)
  "musl's comparison of the strings A and B, of N bytes at most (N 0: no
   limit), in lower case with FOLD 1 -> the difference of the first bytes
   that differ"
  (declare (type (unsigned-byte 64) a b n) (type (unsigned-byte 32) fold))
  (let ((i 0))
    (declare (type (unsigned-byte 64) i))
    (loop while (and (or (= n 0) (< i (- n 1)))
                     (/= (wr8 (+ a i)) 0) (/= (wr8 (+ b i)) 0)
                     (= (if (= fold 1) (lower-byte (wr8 (+ a i))) (wr8 (+ a i)))
                        (if (= fold 1) (lower-byte (wr8 (+ b i))) (wr8 (+ b i)))))
          do (setq i (+ i 1)))
    (- (if (= fold 1) (lower-byte (wr8 (+ a i))) (wr8 (+ a i)))
       (if (= fold 1) (lower-byte (wr8 (+ b i))) (wr8 (+ b i))))))

(defun str-find (s sub fold)
  "the first place in S where SUB is, in lower case with FOLD 1 -> its
   address, or 0"
  (declare (type (unsigned-byte 64) s sub) (type (unsigned-byte 32) fold))
  (let ((m (str-len sub)) (i 0) (at 0) (done 0))
    (declare (type (unsigned-byte 64) m i at) (type (unsigned-byte 32) done))
    (loop while (= done 0)
          do (let ((j 0))
               (declare (type (unsigned-byte 64) j))
               (loop while (and (< j m)
                                (= (if (= fold 1) (lower-byte (wr8 (+ s i j))) (wr8 (+ s i j)))
                                   (if (= fold 1) (lower-byte (wr8 (+ sub j))) (wr8 (+ sub j)))))
                     do (setq j (+ j 1)))
               (cond ((= j m) (setq at (+ s i) done 1))
                     ((= (wr8 (+ s i)) 0) (setq done 1))
                     (t (setq i (+ i 1))))))
    at))

(defun str-tok (s delim place)
  "musl's strtok_r: the next token of S, or of PLACE when S is 0 -> its
   address or 0, and the place after it in *STR-TOK-NEXT* (0 when the
   string is used up)"
  (declare (type (unsigned-byte 64) s delim place))
  (let ((p (if (= s 0) place s)))
    (declare (type (unsigned-byte 64) p))
    (if (= p 0)
        (progn (setq *str-tok-next* 0) 0)
        (let ((tok (+ p (str-spn p delim 1))))
          (declare (type (unsigned-byte 64) tok))
          (if (= (wr8 tok) 0)
              (progn (setq *str-tok-next* 0) 0)
              (let ((e (+ tok (str-spn tok delim 0))))
                (declare (type (unsigned-byte 64) e))
                (if (= (wr8 e) 0)
                    (setq *str-tok-next* 0)
                    (progn (ww8 e 0) (setq *str-tok-next* (+ e 1))))
                tok))))))

;;; ---- memory ------------------------------------------------------------------------------------------------------

(defhook libc-memcmp "memcmp"
  :family libc-str :ret :i32 :args ((a :addr) (b :addr) (n :u64))
  :effects :none
  (let ((i 0))
    (declare (type (unsigned-byte 64) i))
    (loop while (and (< i n) (= (wr8 (+ a i)) (wr8 (+ b i)))) do (setq i (+ i 1)))
    (if (= i n) 0 (- (wr8 (+ a i)) (wr8 (+ b i))))))

(defhook libc-memchr "memchr"
  :family libc-str :ret :addr :args ((s :addr) (ch :i32) (n :u64))
  :effects :none
  (let ((c (logand ch #xFF)) (i 0) (at 0))
    (declare (type (unsigned-byte 8) c) (type (unsigned-byte 64) i at))
    (loop while (and (= at 0) (< i n))
          do (when (= (wr8 (+ s i)) c) (setq at (+ s i))) (setq i (+ i 1)))
    at))

(defhook libc-memset-s "memset_s"
  :family libc-str :ret :i32 :args ((dst :addr) (size :u64) (ch :i32) (n :u64))
  :effects ((:writes dst size))
  (if (= dst 0)
      +libc-einval+
      (let ((b (logand ch #xFF)) (i 0) (m (if (< n size) n size)))
        (declare (type (unsigned-byte 8) b) (type (unsigned-byte 64) i m))
        (loop while (< i m) do (ww8 (+ dst i) b) (setq i (+ i 1)))
        (if (> n size) +libc-einval+ 0))))

;;; ---- lengths and comparisons ------------------------------------------------------------------------------------

(defhook libc-strlen "strlen"
  :family libc-str :ret :u64 :args ((s :addr))
  :effects :none
  (str-len s))
(defhook libc-strnlen "strnlen"
  :family libc-str :ret :u64 :args ((s :addr) (n :u64))
  :effects :none
  (str-nlen s n))
(defhook libc-strcmp "strcmp"
  :family libc-str :ret :i32 :args ((a :addr) (b :addr))
  :effects :none
  (str-cmp a b 0 0))
(defhook libc-strcoll "strcoll"
  :family libc-str :ret :i32 :args ((a :addr) (b :addr))
  :effects :none
  (str-cmp a b 0 0))
(defhook libc-strncmp "strncmp"
  :family libc-str :ret :i32 :args ((a :addr) (b :addr) (n :u64))
  :effects :none
  (if (= n 0) 0 (str-cmp a b n 0)))
(defhook libc-strcasecmp "strcasecmp"
  :family libc-str :ret :i32 :args ((a :addr) (b :addr))
  :effects :none
  (str-cmp a b 0 1))
(defhook libc-strncasecmp "strncasecmp"
  :family libc-str :ret :i32 :args ((a :addr) (b :addr) (n :u64))
  :effects :none
  (if (= n 0) 0 (str-cmp a b n 1)))
(defhook libc-strncasecmp-l "strncasecmp_l"
  :family libc-str :ret :i32 :args ((a :addr) (b :addr) (n :u64) (locale :addr))
  :effects :none
  (if (= n 0) 0 (str-cmp a b n 1)))

;;; ---- copies ------------------------------------------------------------------------------------------------------

(defhook libc-strcpy "strcpy"
  :family libc-str :ret :addr :args ((dst :addr) (src :addr))
  :effects ((:writes dst (:text src)) (:reads src (:text src)))
  (str-copy dst src (+ (str-len src) 1))
  dst)

(defhook libc-stpcpy "stpcpy"
  :family libc-str :ret :addr :args ((dst :addr) (src :addr))
  :effects ((:writes dst (:text src)) (:reads src (:text src)))
  (let ((n (str-len src)))
    (declare (type (unsigned-byte 64) n))
    (str-copy dst src (+ n 1))
    (+ dst n)))

;; N bytes always: the string's, then zeros
(defhook libc-strncpy "strncpy"
  :family libc-str :ret :addr :args ((dst :addr) (src :addr) (n :u64))
  :effects ((:writes dst n) (:reads src n))
  (let ((k (str-nlen src n)) (i 0))
    (declare (type (unsigned-byte 64) k i))
    (str-copy dst src k)
    (setq i k)
    (loop while (< i n) do (ww8 (+ dst i) 0) (setq i (+ i 1)))
    dst))

(defhook libc-strcat "strcat"
  :family libc-str :ret :addr :args ((dst :addr) (src :addr))
  :effects ((:writes dst (:text dst src)) (:reads dst (:text dst)) (:reads src (:text src)))
  (str-copy (+ dst (str-len dst)) src (+ (str-len src) 1))
  dst)

;; N bytes of SRC at most, then a terminator
(defhook libc-strncat "strncat"
  :family libc-str :ret :addr :args ((dst :addr) (src :addr) (n :u64))
  :effects ((:writes dst (:text dst src)) (:reads dst (:text dst)) (:reads src (:text src)))
  (let ((d (+ dst (str-len dst))) (k (str-nlen src n)))
    (declare (type (unsigned-byte 64) d k))
    (str-copy d src k)
    (ww8 (+ d k) 0)
    dst))

;; the length of the string they tried to make
(defun str-lcpy (dst src n)
  (declare (type (unsigned-byte 64) dst src n))
  (let ((len (str-len src)))
    (declare (type (unsigned-byte 64) len))
    (when (/= n 0)
      (let ((k (if (< len (- n 1)) len (- n 1))))
        (declare (type (unsigned-byte 64) k))
        (str-copy dst src k)
        (ww8 (+ dst k) 0)))
    len))

(defhook libc-strlcpy "strlcpy"
  :family libc-str :ret :u64 :args ((dst :addr) (src :addr) (n :u64))
  :effects ((:writes dst n) (:reads src (:text src)))
  (str-lcpy dst src n))

(defhook libc-strlcat "strlcat"
  :family libc-str :ret :u64 :args ((dst :addr) (src :addr) (n :u64))
  :effects ((:writes dst n) (:reads dst n) (:reads src (:text src)))
  (let ((had (str-nlen dst n)))
    (declare (type (unsigned-byte 64) had))
    (if (= had n)
        (+ n (str-len src))
        (+ had (str-lcpy (+ dst had) src (- n had))))))

;;; ---- searches ----------------------------------------------------------------------------------------------------

;; the byte CH (as a char) in S, its terminator too
(defhook libc-strchr "strchr"
  :family libc-str :ret :addr :args ((s :addr) (ch :i32))
  :effects :none
  (let ((c (logand ch #xFF)) (i 0) (at 0) (done 0))
    (declare (type (unsigned-byte 8) c) (type (unsigned-byte 64) i at) (type (unsigned-byte 32) done))
    (loop while (= done 0)
          do (cond ((= (wr8 (+ s i)) c) (setq at (+ s i) done 1))
                   ((= (wr8 (+ s i)) 0) (setq done 1))
                   (t (setq i (+ i 1)))))
    at))

(defhook libc-strrchr "strrchr"
  :family libc-str :ret :addr :args ((s :addr) (ch :i32))
  :effects :none
  (let ((c (logand ch #xFF)) (n (str-len s)) (i 0) (at 0))
    (declare (type (unsigned-byte 8) c) (type (unsigned-byte 64) n i at))
    (loop while (<= i n) do (when (= (wr8 (+ s i)) c) (setq at (+ s i))) (setq i (+ i 1)))
    at))

(defhook libc-strstr "strstr"
  :family libc-str :ret :addr :args ((s :addr) (sub :addr))
  :effects :none
  (str-find s sub 0))
(defhook libc-strcasestr "strcasestr"
  :family libc-str :ret :addr :args ((s :addr) (sub :addr))
  :effects :none
  (str-find s sub 1))

(defhook libc-strpbrk "strpbrk"
  :family libc-str :ret :addr :args ((s :addr) (set :addr))
  :effects :none
  (let ((p (+ s (str-spn s set 0))))
    (declare (type (unsigned-byte 64) p))
    (if (= (wr8 p) 0) 0 p)))

(defhook libc-strspn "strspn"
  :family libc-str :ret :u64 :args ((s :addr) (set :addr))
  :effects :none
  (str-spn s set 1))
(defhook libc-strcspn "strcspn"
  :family libc-str :ret :u64 :args ((s :addr) (set :addr))
  :effects :none
  (str-spn s set 0))

(defhook libc-strtok "strtok"
  :family libc-str :ret :addr :args ((s :addr) (delim :addr))
  (let ((tok (str-tok s delim *libc-strtok*)))
    (declare (type (unsigned-byte 64) tok))
    (setq *libc-strtok* *str-tok-next*)
    tok))

(defhook libc-strtok-r "strtok_r"
  :family libc-str :ret :addr :args ((s :addr) (delim :addr) (save :addr))
  (let ((tok (str-tok s delim (wr64 save))))
    (declare (type (unsigned-byte 64) tok))
    (ww64 save *str-tok-next*)
    tok))
