;;;; mac.lisp - SHA-1 at run time, HMAC-SHA1 and AES-CMAC over guest memory.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; SHA-1 ([FIPS180] 6.1) streams bytes through a 64-byte block into five
;;;; words; HMAC ([RFC2104]) runs it twice around the key padded to 64 bytes;
;;;; AES-CMAC ([RFC4493]) chains AES-128 over the message, the last block
;;;; masked by a subkey K1 (whole) or K2 (padded with 10*). Each works on one
;;;; global context, as aes-modes.lisp does: a caller that may run on several
;;;; threads takes its own lock. Keys and digests are arrays of 20 octets; the
;;;; messages lie in guest memory.

(in-package :lib)

(declaim (type (simple-array (unsigned-byte 32) (5)) *sha1-h*)
         (type (simple-array (unsigned-byte 32) (80)) *sha1-w*)
         (type (simple-array (unsigned-byte 8) (64)) *sha1-buf* *hmac-pad*)
         (type (simple-array (unsigned-byte 8) (20)) *hmac-inner*)
         (type (unsigned-byte 32) *sha1-fill*) (type (unsigned-byte 64) *sha1-len*))
(defparameter *sha1-h* (make-array 5 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *sha1-w* (make-array 80 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *sha1-buf* (make-array 64 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *hmac-pad* (make-array 64 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *hmac-inner* (make-array 20 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *sha1-fill* 0)
(defparameter *sha1-len* 0)

(defmacro sha1-rotl32 (x k) `(wrap 32 (logior (ash ,x ,k) (ash ,x (- ,k 32)))))

(defun sha1-start ()
  (setf (aref *sha1-h* 0) #x67452301 (aref *sha1-h* 1) #xEFCDAB89 (aref *sha1-h* 2) #x98BADCFE
        (aref *sha1-h* 3) #x10325476 (aref *sha1-h* 4) #xC3D2E1F0)
  (setq *sha1-fill* 0 *sha1-len* 0)
  nil)

(defun sha1-compress ()
  "the 64 bytes of *SHA1-BUF* into the five words"
  (let ((w *sha1-w*))
    (dotimes (i 16)
      (setf (aref w i) (logior (ash (aref *sha1-buf* (* 4 i)) 24) (ash (aref *sha1-buf* (+ (* 4 i) 1)) 16)
                               (ash (aref *sha1-buf* (+ (* 4 i) 2)) 8) (aref *sha1-buf* (+ (* 4 i) 3)))))
    (loop for i of-type u32 from 16 below 80 do
      (setf (aref w i) (sha1-rotl32 (logxor (aref w (- i 3)) (aref w (- i 8)) (aref w (- i 14)) (aref w (- i 16))) 1)))
    (let ((a (aref *sha1-h* 0)) (b (aref *sha1-h* 1)) (c (aref *sha1-h* 2)) (d (aref *sha1-h* 3)) (e (aref *sha1-h* 4)))
      (declare (type u32 a b c d e))
      (dotimes (i 80)
        (let* ((f (cond ((< i 20) (logior (logand b c) (logand (logxor b #xFFFFFFFF) d)))
                        ((< i 40) (logxor b c d))
                        ((< i 60) (logior (logand b c) (logand b d) (logand c d)))
                        (t (logxor b c d))))
               (k (cond ((< i 20) #x5A827999) ((< i 40) #x6ED9EBA1) ((< i 60) #x8F1BBCDC) (t #xCA62C1D6)))
               (tmp (wrap 32 (+ (sha1-rotl32 a 5) f e k (aref w i)))))
          (setq e d d c c (sha1-rotl32 b 30) b a a tmp)))
      (setf (aref *sha1-h* 0) (wrap 32 (+ (aref *sha1-h* 0) a)) (aref *sha1-h* 1) (wrap 32 (+ (aref *sha1-h* 1) b))
            (aref *sha1-h* 2) (wrap 32 (+ (aref *sha1-h* 2) c)) (aref *sha1-h* 3) (wrap 32 (+ (aref *sha1-h* 3) d))
            (aref *sha1-h* 4) (wrap 32 (+ (aref *sha1-h* 4) e)))))
  nil)

(defun sha1-byte (x)
  (declare (type (unsigned-byte 8) x))
  (setf (aref *sha1-buf* *sha1-fill*) x)
  (setq *sha1-fill* (+ *sha1-fill* 1) *sha1-len* (+ *sha1-len* 1))
  (when (= *sha1-fill* 64)
    (sha1-compress)
    (setq *sha1-fill* 0))
  nil)

(defun sha1-guest (ea n)
  "N bytes of guest memory at EA into the digest"
  (declare (type u32 ea n))
  (dotimes (i n) (sha1-byte (mem-read 8 (+ ea i))))
  nil)

(defun sha1-finish (out)
  "the digest into the first 20 octets of OUT"
  (declare (type (simple-array (unsigned-byte 8) (20)) out))
  (let ((bits (* 8 *sha1-len*)))
    (declare (type (unsigned-byte 64) bits))
    (sha1-byte #x80)
    (loop while (/= *sha1-fill* 56) do (sha1-byte 0))
    (dotimes (i 8) (sha1-byte (ldb (byte 8 (* 8 (- 7 i))) bits))))
  (dotimes (i 20) (setf (aref out i) (ldb (byte 8 (* 8 (- 3 (mod i 4)))) (aref *sha1-h* (floor i 4)))))
  nil)

(defun sha1-finish-guest (ea)
  "the digest to 20 bytes of guest memory at EA"
  (declare (type u32 ea))
  (sha1-finish *hmac-inner*)
  (dotimes (i 20) (mem-write 8 (+ ea i) (aref *hmac-inner* i)))
  nil)

;; a digest kept in guest memory between calls (the Xbox kernel's XcSHA* context): the byte count (8 bytes
;; LE) at 0, the bytes of the block not full at 8 (count) and 32 (bytes), the five words at 12
(defun sha1-set-state (h0 h1 h2 h3 h4 len)
  "the five words and the byte count; the bytes of the block not full fed before"
  (declare (type u32 h0 h1 h2 h3 h4) (type (unsigned-byte 64) len))
  (setf (aref *sha1-h* 0) h0 (aref *sha1-h* 1) h1 (aref *sha1-h* 2) h2 (aref *sha1-h* 3) h3 (aref *sha1-h* 4) h4)
  (setq *sha1-len* len)
  nil)

(defun sha1-save-state (ea)
  "the digest's state to guest memory at EA (the layout above)"
  (declare (type u32 ea))
  (dotimes (i 8) (mem-write 8 (+ ea i) (ldb (byte 8 (* 8 i)) *sha1-len*)))
  (mem-write 8 (+ ea 8) *sha1-fill*)
  (dotimes (k 5) (dotimes (i 4) (mem-write 8 (+ ea 12 (* 4 k) i) (ldb (byte 8 (* 8 i)) (aref *sha1-h* k)))))
  (dotimes (i *sha1-fill*) (mem-write 8 (+ ea 32 i) (aref *sha1-buf* i)))
  nil)

(defun hmac-sha1-start-pad ()
  "begin streaming HMAC-SHA1 using the 64-byte zero-padded key in *HMAC-PAD*"
  (sha1-start)
  (dotimes (i 64) (sha1-byte (logxor (aref *hmac-pad* i) #x36)))
  nil)

(defmacro hmac-sha1-start (key klen)
  "begin streaming HMAC-SHA1 under the first KLEN (at most 64) octets of KEY"
  (let ((k (gensym "KEY")) (n (gensym "KLEN")) (i (gensym "I")))
    `(let ((,k ,key) (,n ,klen))
       (declare (type u32 ,n))
       (dotimes (,i 64) (setf (aref *hmac-pad* ,i) (if (< ,i ,n) (aref ,k ,i) 0)))
       (hmac-sha1-start-pad))))

(defun hmac-sha1-guest (ea n)
  "feed N bytes of guest memory at EA into the streaming HMAC-SHA1"
  (declare (type u32 ea n))
  (sha1-guest ea n))

(defun hmac-sha1-finish (out)
  "finish the streaming HMAC-SHA1 into the 20 octets of OUT"
  (declare (type (simple-array (unsigned-byte 8) (20)) out))
  (sha1-finish *hmac-inner*)
  (sha1-start)
  (dotimes (i 64) (sha1-byte (logxor (aref *hmac-pad* i) #x5C)))
  (dotimes (i 20) (sha1-byte (aref *hmac-inner* i)))
  (sha1-finish out)
  nil)

(defun hmac-sha1 (key klen ea n out)
  "HMAC-SHA1 of N bytes of guest memory at EA under the first KLEN (at most 20) octets of KEY -> OUT"
  (declare (type (simple-array (unsigned-byte 8) (20)) key out) (type u32 klen ea n))
  (hmac-sha1-start key klen)
  (hmac-sha1-guest ea n)
  (hmac-sha1-finish out))

;;; ---- AES-CMAC ---------------------------------------------------------------------------------------

(declaim (type (simple-array (unsigned-byte 8) (16)) *cmac-k* *cmac-x*))
(defparameter *cmac-k* (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *cmac-x* (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0))

(defun cmac-double ()
  "*CMAC-K* doubled in GF(2^128): shifted left one bit, #x87 in the low byte when the top bit left"
  (let ((carry (ldb (byte 1 7) (aref *cmac-k* 0))))
    (dotimes (i 15)
      (setf (aref *cmac-k* i) (wrap 8 (logior (ash (aref *cmac-k* i) 1) (ldb (byte 1 7) (aref *cmac-k* (+ i 1)))))))
    (setf (aref *cmac-k* 15) (wrap 8 (logxor (ash (aref *cmac-k* 15) 1) (if (= carry 1) #x87 0)))))
  nil)

(defun aes-cmac (key ea n out)
  "AES-128-CMAC of N bytes of guest memory at EA under the first 16 octets of KEY -> the first 16 of OUT"
  (declare (type (simple-array (unsigned-byte 8) (20)) key out) (type u32 ea n))
  (aes-set-key-table key 0 128)
  ;; the subkeys: L = AES(0), K1 = 2L, K2 = 4L
  (dotimes (i 16) (setf (aref *aes-state* i) 0))
  (aes-encrypt-state)
  (dotimes (i 16) (setf (aref *cmac-k* i) (aref *aes-state* i)))
  (cmac-double)
  (let* ((blocks (if (= n 0) 1 (ceiling n 16))) (whole (and (> n 0) (= (mod n 16) 0))))
    (unless whole (cmac-double))
    (dotimes (i 16) (setf (aref *cmac-x* i) 0))
    (dotimes (b blocks)
      (dotimes (i 16)
        (let* ((at (+ (* 16 b) i))
               (m (cond ((< at n) (mem-read 8 (+ ea at))) ((= at n) #x80) (t 0))))
          (setf (aref *aes-state* i)
                (logxor (aref *cmac-x* i) m (if (= b (- blocks 1)) (aref *cmac-k* i) 0)))))
      (aes-encrypt-state)
      (dotimes (i 16) (setf (aref *cmac-x* i) (aref *aes-state* i)))))
  (dotimes (i 16) (setf (aref out i) (aref *cmac-x* i)))
  nil)
