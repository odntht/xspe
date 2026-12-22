;;;; optsaves.lisp - xcc's optimizer: a constant is not saved over a call (opt.lisp runs it)
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A register that a call may write and that is read after it is stored before the call and loaded right after it.
;;;; Where it holds a constant, a global's address mostly, the load can be the constant again, and then no store is
;;;; needed. One block does not show it: the constant is set once, far up, and in a loop the register gets it back
;;;; from its slot, the slot from the register.
;;;;
;;;; So this is a forward analysis of the whole function, over the registers and the slots of the saves together: each
;;;; holds nothing seen yet, one constant, or anything else. It begins with nothing seen, so that a circle through a
;;;; slot comes out as the constant that enters it; only an analysis that has come to its end is used. A constant is the
;;;; li that made it: two are one where their values are the same, or for addresses, whose values the first pass over
;;;; the function does not know yet, the symbol (ADDR-ID). A call leaves the slots and the registers a callee keeps.
;;;;
;;;; Each load of a save that has one constant on every way becomes that li. OPT-PASS-DEAD-SAVES then drops the stores
;;;; that no load follows.

(in-package :xcc)

(defconstant +csv-slots+ 128 "slots looked at: the expression registers' first, then those of objects as they come")
(defconstant +csv-temps+ 64 "of them the expression registers'")
(defconstant +csv-row+ (+ 256 +csv-slots+) "a state: the registers, the slots")
(defconstant +csv-rows+ (* +opt-blk-cap+ +csv-row+))
(defconstant +csv-any+ 255 "a state's value: not one constant; 0 nothing seen, else a constant's number")
(defconstant +csv-cons+ 256 "the constants with a number")
(defconstant +csv-rounds+ 64)

(defstore csv *csv*
  (in +csv-rows+ (unsigned-byte 8)) (now +csv-row+ (unsigned-byte 8))
  ;; the constants' li words, by number; the objects' slots, by number: frame-alloc's AT + 1
  (ncon) (con +csv-cons+) (nslot) (slot +csv-slots+))
(defaccess csv *csv*)

(defun csv-slot-of (k)
  "the number of the slot that word K, a load or a store of a save, is at, or +csv-slots+ where it has none. Both
   passes over a function give a slot the same: an expression register's is one of the first in the frame, an object's
   is named by its AT, which does not depend on how many of the first there are"
  (declare (type (unsigned-byte 32) k))
  (let* ((v (lw w (+ (opt fn-start) k)))
         (off (opt-s16 (if (= (ldb (byte 8 56) v) +o-st+) (ldb (byte 16 32) v) (ldb (byte 16 0) v)))))
    (declare (type (unsigned-byte 64) v) (type (signed-byte 64) off))
    (when (= (logand (opt wflag k) +of-keep+) 0)
      (let ((j (- (floor off 8) 1)))
        (declare (type (signed-byte 64) j))
        (return-from csv-slot-of (if (and (>= j 0) (< j +csv-temps+)) (ldb (byte 32 0) j) +csv-slots+))))
    (let ((at (+ (fval-at off) 1)))
      (declare (type (signed-byte 64) at))
      (when (< at 1) (return-from csv-slot-of +csv-slots+))
      (loop for i from +csv-temps+ below (csv nslot)
            do (when (= (csv slot i) at) (return-from csv-slot-of i)))
      (when (= (csv nslot) +csv-slots+) (return-from csv-slot-of +csv-slots+))
      (setf (csv slot (csv nslot)) (ldb (byte 32 0) at) (csv nslot) (+ (csv nslot) 1))
      (- (csv nslot) 1))))

(defun csv-constant (k)
  "the number of the constant that the li at word K makes"
  (declare (type (unsigned-byte 32) k))
  (let* ((fs (opt fn-start)) (v (lw w (+ fs k))) (addr (logand (opt wflag k) +of-addr+)) (id (opt addr-id k)))
    (declare (type (unsigned-byte 32) fs addr id) (type (unsigned-byte 64) v))
    (loop for c from 1 below (csv ncon)
          do (let ((j (csv con c)))
               (declare (type (unsigned-byte 32) j))
               (when (or (= j k)
                         (and (= (logand (opt wflag j) +of-addr+) addr)
                              (if (= addr 0)
                                  (= (ldb (byte 32 0) (lw w (+ fs j))) (ldb (byte 32 0) v))
                                  (and (/= id 0) (= (opt addr-id j) id)))))
                 (return-from csv-constant c))))
    (when (= (csv ncon) +csv-any+) (return-from csv-constant +csv-any+))
    (setf (csv con (csv ncon)) k (csv ncon) (+ (csv ncon) 1))
    (- (csv ncon) 1)))

(defun csv-through (c w)
  "what a slot written and read at width code W gives back of the state's value C: C where it is a constant that has no
   bits above, else anything"
  (declare (type (unsigned-byte 32) c w))
  (when (or (= c 0) (= c +csv-any+) (= w 3)) (return-from csv-through c))
  (let ((j (csv con c)))
    (declare (type (unsigned-byte 32) j))
    (if (/= (logand (opt wflag j) +of-addr+) 0)
        (if (= w 2) c +csv-any+)                          ; an address is below 2^31
        (let ((x (ldb (byte 32 0) (lw w (+ (opt fn-start) j)))))
          (declare (type (unsigned-byte 32) x))
          (if (and (< x #x80000000) (= (ash x (- (ash 8 w))) 0)) c +csv-any+)))))

(defun csv-save-p (k op)
  "is word K, an OP, a load or a store that saves a register over a call?"
  (declare (type (unsigned-byte 32) k op))
  (and (/= (logand (opt wflag k) +of-save+) 0) (or (= op +o-ld+) (= op +o-st+))))

(defun csv-word (k)
  "word K's effect on the state NOW -> the constant that it loads from a save, 0 where it is no such load"
  (declare (type (unsigned-byte 32) k))
  (let* ((v (lw w (+ (opt fn-start) k))) (op (ldb (byte 8 56) v)) (w (ldb (byte 4 52) v)) (d (ldb (byte 16 32) v))
         (a (ldb (byte 16 16) v)))
    (declare (type (unsigned-byte 64) v) (type (unsigned-byte 32) op w d a))
    (cond ((csv-save-p k op)
           (let ((s (csv-slot-of k)) (x +csv-any+))
             (declare (type (unsigned-byte 32) s x))
             (cond ((= op +o-st+)
                    (when (< s +csv-slots+)
                      (setf (csv now (+ 256 s)) (csv-through (csv now (ldb (byte 8 0) v)) w))))
                   (t (when (< s +csv-slots+) (setq x (csv-through (csv now (+ 256 s)) w)))
                      (setf (csv now d) x)
                      (when (and (> x 0) (< x +csv-any+)) (return-from csv-word x))))))
          ((or (= op +o-call+) (= op +o-callr+) (= op +o-sys+) (= op +o-hcall+))
           (dotimes (r 244) (setf (csv now r) +csv-any+))
           (setf (csv now +r-scr+) +csv-any+ (csv now +r-lr+) +csv-any+))
          ((= op +o-li+) (setf (csv now d) (csv-constant k)))
          ((and (= op +o-zext+) (= w 3)) (setf (csv now d) (csv now a)))
          ((opt-insn-writes-p op d d) (setf (csv now d) +csv-any+))))
  0)

(defun csv-meet (b)
  "the state NOW comes to block B - 1 -> 1 where that changes what is known there"
  (declare (type (unsigned-byte 32) b))
  (let ((at (* (- b 1) +csv-row+)) (changed 0))
    (declare (type (unsigned-byte 32) at changed))
    (dotimes (i +csv-row+)
      (let* ((old (csv in (+ at i))) (new (if (= old 0) (csv now i) (if (= old (csv now i)) old +csv-any+))))
        (declare (type (unsigned-byte 8) old new))
        (when (/= old new) (setf (csv in (+ at i)) new) (setq changed 1))))
    changed))

(defun csv-block (b rewrite)
  "block B from what is known at its start to its end; REWRITE 1: each load of a saved constant is its li -> 1 where a
   block after it learns something, or a word was rewritten"
  (declare (type (unsigned-byte 32) b rewrite))
  (let ((fs (opt fn-start)) (at (* b +csv-row+)) (changed 0))
    (declare (type (unsigned-byte 32) fs at changed))
    (dotimes (i +csv-row+) (setf (csv now i) (csv in (+ at i))))
    (loop for k from (opt b-start b) below (opt b-end b)
          do (when (= (logand (opt wflag k) +of-dead+) 0)
               (let ((c (csv-word k)))
                 (declare (type (unsigned-byte 32) c))
                 (when (and (= rewrite 1) (/= c 0))
                   (let ((j (csv con c)))
                     (declare (type (unsigned-byte 32) j))
                     (setf (lw w (+ fs k)) (dpb (ldb (byte 16 32) (lw w (+ fs k))) (byte 16 32) (lw w (+ fs j)))
                           (opt wflag k) (logand (opt wflag j) +of-addr+) (opt br-lab k) (opt br-lab j)
                           (opt addr-id k) (opt addr-id j))
                     (setq changed 1))))))
    (when (= rewrite 0)
      (let ((s0 (opt b-s0 b)) (s1 (opt b-s1 b)))
        (declare (type (unsigned-byte 32) s0 s1))
        (when (and (/= s0 0) (= (csv-meet s0) 1)) (setq changed 1))
        (when (and (/= s1 0) (/= s1 s0) (= (csv-meet s1) 1)) (setq changed 1))))
    changed))

(defun opt-pass-constant-saves (n)
  "loads of saved registers that hold a constant are that constant -> 1 where there was one"
  (declare (type (unsigned-byte 32) n))
  (let ((fs (opt fn-start)) (loads 0) (changed 1) (rounds 0) (any 0))
    (declare (type (unsigned-byte 32) fs loads changed rounds any))
    (when (or (/= (lw big (lw fi)) 0) (= (opt-has-pinned-lab-p) 1)) (return-from opt-pass-constant-saves 0))
    (dotimes (k n)
      (when (and (= (logand (opt wflag k) +of-dead+) 0) (= (ldb (byte 8 56) (lw w (+ fs k))) +o-ld+)
                 (/= (logand (opt wflag k) +of-save+) 0))
        (setq loads (+ loads 1))))
    (when (= loads 0) (return-from opt-pass-constant-saves 0))
    (opt-mark-targets n)
    (when (or (= (opt-build-liveness n 0 1) 0) (= (opt nb) 0)) (return-from opt-pass-constant-saves 0))
    (setf (csv ncon) 1 (csv nslot) +csv-temps+)
    (dotimes (i (* (opt nb) +csv-row+)) (setf (csv in i) 0))
    (dotimes (i +csv-row+) (setf (csv in i) +csv-any+))    ; the function's entry
    (loop while (= changed 1)
          do (setq changed 0 rounds (+ rounds 1))
             (when (> rounds +csv-rounds+) (return-from opt-pass-constant-saves 0))
             (dotimes (b (opt nb))
               ;; r255 is never nothing where control has come
               (when (and (/= (csv in (+ (* b +csv-row+) +r-sp+)) 0) (= (csv-block b 0) 1)) (setq changed 1))))
    (dotimes (b (opt nb))
      (when (and (/= (csv in (+ (* b +csv-row+) +r-sp+)) 0) (= (csv-block b 1) 1)) (setq any 1)))
    any))
