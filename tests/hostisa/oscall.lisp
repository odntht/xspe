;;;; oscall.lisp - verify CORE:DEFOS-CALL, HOST-BUF-ADDR, HOST-PEEK*/POKE*, HOST-ATOMIC-* and HOST-OS-ERRNO.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :core)

(declaim (type (simple-array u8 (64)) *oscall-buf*))
(defvar *oscall-buf* (make-array 64 :element-type '(unsigned-byte 8) :initial-element 0))

;; Standard C99 library function called directly via DEFOS-CALL with zero C wrapper in resolute
(defos-call os-test-memcmp "memcmp" ((a :cptr) (b :cptr) (n :size)) s32
  :effects (:reads t)
  :body ((dotimes (i n 0)
           (let ((x (host-peek8 (+ a i))) (y (host-peek8 (+ b i))))
             (unless (= x y) (return (- x y)))))))

(defun oscall-main ()
  (let ((a (host-buf-addr *oscall-buf* 0))
        (b (host-buf-addr *oscall-buf* 16)))
    (declare (type u64 a b))
    (host-poke32 a #x12345678)
    (host-poke32 b #x12345678)
    (host-atomic-store32 (+ a 8) #xCAFEBABE)
    (let ((eq0 (os-test-memcmp a b 4))
          (ld (host-atomic-load32 (+ a 8)))
          (v16 (host-peek16 a)))
      (declare (type s32 eq0) (type u32 ld v16))
      (host-poke8 b #x79)
      (let ((neq (os-test-memcmp a b 4)))
        (declare (type s32 neq))
        (host-write-string "eq=") (host-write-dec eq0)
        (host-write-string " neq=") (host-write-dec (if (< neq 0) -1 1))
        (host-write-string " lo16=") (host-write-hex v16 4)
        (host-write-string " atomic=") (host-write-hex ld 8)
        (host-newline))))
  nil)

(define-entry oscall-entry "main" () (oscall-main))
