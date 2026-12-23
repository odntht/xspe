;;;; grvflat.lisp - what grv knows of a program's flat memory: a load after stores that leave its bytes alone, and what reads low bits only.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Loaded by a front end that makes graphs of a program's functions (kinds ENTRY, FLAT-LOAD, FLAT-STORE, CALL...: grv.lisp) and
;;;; sets *GRV-FLAT*. A state is a chain of stores and calls. A load looks back along it: a store of its own bytes gives it its
;;;; value, one that cannot touch them is passed, anything else ends the way. Two addresses are apart where
;;;;   - they are the same base and constants that lie far enough from each other, or
;;;;   - one is in the function's own frame (the ENTRY +GRV-FLAT-SP+) and the other comes from outside of it: a constant, or another
;;;;     ENTRY, which held its value before the frame was there.

(in-package :core)

(defconstant +grv-flat-sp+ 255 "the ENTRY that is the stack pointer")

(defun grv-flat-base (a)
  "address A without the constant added to it; +GRV-NONE+ for a constant"
  (declare (type u32 a))
  (cond ((grv-const-p a) +grv-none+)
        ((and (= (aref *grv-kind* a) (grv-kind "add64")) (grv-const-p (grv-arg-of a 1))) (grv-arg-of a 0))
        (t a)))
(defun grv-flat-offset (a)
  "the constant added to it"
  (declare (type u32 a))
  (cond ((grv-const-p a) (aref *grv-imm* a))
        ((and (= (aref *grv-kind* a) (grv-kind "add64")) (grv-const-p (grv-arg-of a 1))) (aref *grv-imm* (grv-arg-of a 1)))
        (t 0)))
(defun grv-flat-frame-p (b)
  "1 when base B is the function's own frame, 2 when it was there before it, 0 when it may be either"
  (declare (type u32 b))
  (cond ((= b +grv-none+) 2)
        ((/= (aref *grv-kind* b) (grv-kind "entry")) 0)
        ((= (logand (aref *grv-imm* b) 255) +grv-flat-sp+) 1)
        (t 2)))
(defun grv-flat-apart-p (a wa b wb)
  "1 when the WA bytes at A and the WB bytes at B have none in common"
  (declare (type u32 a wa b wb))
  (let ((x (grv-flat-base a)) (y (grv-flat-base b)) (i (grv-flat-offset a)) (j (grv-flat-offset b)))
    (declare (type u32 x y) (type u64 i j))
    (if (= x y)
        (if (and (<= wa (wrap 64 (- j i))) (<= wb (wrap 64 (- i j)))) 1 0)
        (let ((p (grv-flat-frame-p x)) (q (grv-flat-frame-p y)))
          (declare (type u32 p q))
          (if (= (+ (* p q)) 2) 1 0)))))

(defun grv-flat-mask (x bits)
  "node X's low BITS bits"
  (declare (type u32 x bits))
  (if (>= bits 64) x (grv "and64" x (grv-const64 (- (ash 1 bits) 1)))))

(defun grv-flat-load (imm s a)
  "a load of 8 << IMM bits at A after state S: the value a store left there, or the load of an earlier state, + 1; 0 where it stays"
  (declare (type u64 imm) (type u32 s a))
  (let ((at s) (w (ash 1 (logand imm 3))))
    (declare (type u32 at w))
    (loop
      (when (/= (aref *grv-kind* at) (grv-kind "flat-store")) (return))
      (let ((b (grv-arg-of at 1)) (wb (ash 1 (logand (aref *grv-imm* at) 3))))
        (declare (type u32 b wb))
        (cond ((and (= a b) (<= w wb)) (return-from grv-flat-load (+ 1 (grv-flat-mask (grv-arg-of at 2) (* 8 w)))))
              ((= (grv-flat-apart-p a w b wb) 1) (setq at (grv-arg-of at 0)))
              (t (return)))))
    (if (= at s) 0 (+ 1 (grv-node (grv-kind "flat-load") +grv-u64+ imm at a 0 2)))))

(defun grv-flat-low (x bits)
  "a node whose low BITS bits are X's, the others anything: masks, extensions and flips of the sign that cancel are left out"
  (declare (type u32 x bits))
  (let ((y x) (flip 0) (m (if (>= bits 64) #xFFFFFFFFFFFFFFFF (- (ash 1 bits) 1))))
    (declare (type u32 y) (type u64 flip m))
    (loop
      (let* ((k (aref *grv-kind* y)) (n (aref *grv-nargs* y)) (a (if (> n 0) (grv-arg-of y 0) 0)) (b (if (> n 1) (grv-arg-of y 1) 0))
             (c (if (and (> n 1) (grv-const-p b)) 1 0)) (v (if (= c 1) (aref *grv-imm* b) 0)))
        (declare (type u32 k n a b c) (type u64 v))
        (cond ((and (= c 1) (= k (grv-kind "and64")) (= (logand v m) m)) (setq y a))
              ((and (= c 1) (= k (grv-kind "xor64"))) (setq flip (logxor flip (logand v m)) y a))
              ;; the top bit of those added is the top bit flipped
              ((and (= c 1) (= k (grv-kind "add64")) (= (logand v m) (ash 1 (- bits 1)))) (setq flip (logxor flip (ash 1 (- bits 1))) y a))
              ((and (= k (grv-kind "zext64")) (<= bits 32) (= (aref *grv-kind* a) (grv-kind "trunc64"))) (setq y (grv-arg-of a 0)))
              ((and (= c 1) (= k (grv-kind "asr64")) (<= v 63) (<= bits (- 64 v)) (= (aref *grv-kind* a) (grv-kind "shl64")) (= (grv-arg-of a 1) b))
               (setq y (grv-arg-of a 0)))
              (t (return)))))
    (cond ((= y x) x)
          ((= flip 0) y)
          ((and (= (aref *grv-kind* x) (grv-kind "xor64")) (= (grv-arg-of x 0) y)) x)
          (t (grv "xor64" y (grv-const64 flip))))))

(defun grv-flat-rule (kind type imm a b c n)
  "the node + 1 that takes the place of one of KIND, or 0: the memory's rules, then where each bit comes from (grvbits.lisp)"
  (declare (type u32 kind type a b c n) (type u64 imm))
  (cond ((= kind (grv-kind "flat-load")) (grv-flat-load imm a b))
        ((and (= kind (grv-kind "flat-store")) (< (logand imm 3) 3))
         (let ((x (grv-flat-low c (ash 8 (logand imm 3)))))
           (declare (type u32 x))
           (if (= x c) 0 (+ 1 (grv-node kind type imm a b x n)))))
        ((and (= kind (grv-kind "shl64")) (grv-const-p b) (<= 32 (aref *grv-imm* b)) (<= (aref *grv-imm* b) 63)
              (/= (grv-flat-low a (wrap 32 (- 64 (aref *grv-imm* b)))) a))
         (+ 1 (grv-node kind type imm (grv-flat-low a (wrap 32 (- 64 (aref *grv-imm* b)))) b c n)))
        (t (grv-bits-node kind type a b n))))

(defun grv-flat-reset () "no node's bits are known" (grv-bits-reset) nil)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(+grv-flat-sp+ grv-flat-base grv-flat-offset grv-flat-frame-p grv-flat-apart-p grv-flat-mask) :core))
