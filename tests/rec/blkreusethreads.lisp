;;;; blkreusethreads.lisp - lookups while another host thread puts blocks in slots that held others.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; block.lisp's table (the PPU's) lowered to C with threads.c, one thread that writes it and three that look
;;;; blocks up with no lock:
;;;;   1. thread 0 drops and puts in again, under the translation lock, the first blocks of one probe sequence, each
;;;;      time in another order, so that a slot holds one key's block and then another's. Threads 1 to 3 look up the
;;;;      blocks behind them in the same sequence, which nobody drops: each must be found, whole (its length and its
;;;;      entry), whatever the slots before it hold;
;;;;   2. round after round, every block is dropped while no other thread runs, as rec-drop asks, then thread 1 puts
;;;;      them in again in the same slots, in another order and with this round's length, mask and entry. A lookup that
;;;;      finds one meanwhile must see this round's fields and never those of the slot's block of the round before: the
;;;;      tag is stored after them (host-rec-tag-set). x86-64 keeps the order of stores anyway, A64 does not.
;;;; Afterwards every block is found, and the slots in use are the blocks and not the drops. The reference
;;;; host-test-threads (and ctil --eval) runs the threads in turn, and must print the same.

(in-package :rec)

(defun lv2-syscall (cpu)
  (declare (type ppu cpu) (ignore cpu))
  nil)
(defun hle-trap (cpu index)
  (declare (type ppu cpu) (ignore cpu index))
  nil)

(defconstant +keys+ 32)
(defconstant +moved+ 4 "phase 1: blocks dropped and put in again, the first of the sequence")
(defconstant +kept+ 4 "blocks behind them, never dropped")
(defconstant +turns+ 5000 "of phase 1")
(defconstant +rounds+ 400 "of phase 2")
(defconstant +looks+ 300 "the most times a thread looks all the keys up in a round")

(declaim (type (simple-array u64 (32)) *keys*) (type (simple-array u32 (32)) *entries*)
         (type (simple-array u32 (4)) *missed* *torn*) (type u32 *phase* *round* *round-used*))
(defparameter *keys* (make-array 32 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *entries* (make-array 32 :element-type '(unsigned-byte 32) :initial-element 0))
;; each thread's own element
(defparameter *missed* (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0) "lookups that found no block")
(defparameter *torn* (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0) "that found another's fields")
;; written while one thread runs
(defparameter *phase* 1)
(defparameter *round* 0)
(defparameter *round-used* 0 "the code region's bytes in use at the round's start: its blocks' entries lie past them")

(defun put (i n mask)
  "key I's block: a RET, said to hold N instructions, MASK the native ones"
  (declare (type u32 i n) (type u64 mask))
  (setf (aref *rec-code* 0) #xC3)
  (setq *rec-pos* 1)
  (let ((slot (rec-commit-block (aref *keys* i) n 0 mask)))
    (declare (type u32 slot))
    (setf (aref *entries* i) (aref *rec-entry* slot)))
  nil)

(defun find-keys ()
  "*KEYS*: keys of one home slot (rec-home's product undone: its factor's inverse modulo 2^64)"
  (let ((low 0) (n 0))
    (declare (type u64 low) (type u32 n))
    (loop
      (when (= n +keys+) (return))
      (let ((k (wrap 64 (* (logior (ash 4321 (- 64 +rec-slot-bits+)) low) #xF1DE83E19937733D))))
        (declare (type u64 k))
        (when (= (ash k (- (rec-slot-shift) 64)) 0)
          (setf (aref *keys* n) (wrap 64 (ash k (rec-slot-shift))))
          (setq n (+ n 1))))
      (setq low (+ low 1))))
  nil)

(defun held-p (slot key)
  (declare (type u32 slot) (type u64 key))
  (= (host-rec-tag *rec-tag* slot) (wrap 64 (+ key 1))))

(defun turns (i)
  "phase 1, thread I"
  (declare (type u32 i))
  (if (= i 0)
      (dotimes (r +turns+)
        (rec-lock)
        (dotimes (k +moved+) (rec-drop (aref *keys* k)))
        (host-rec-unlock)
        (dotimes (k +moved+)
          (let ((m (logand (+ r k) (- +moved+ 1))))
            (declare (type u32 m))
            (rec-lock)
            (put m (+ m 1) 1)
            (host-rec-unlock))))
      (dotimes (r (* 4 +turns+))
        (let* ((k (+ +moved+ (logand r (- +kept+ 1)))) (slot (rec-slot (aref *keys* k))))
          (declare (type u32 k slot))
          (cond ((not (held-p slot (aref *keys* k))) (setf (aref *missed* i) (+ (aref *missed* i) 1)))
                ((or (/= (aref *rec-len* slot) (+ k 1)) (/= (aref *rec-entry* slot) (aref *entries* k)))
                 (setf (aref *torn* i) (+ (aref *torn* i) 1)))))))
  nil)

(defun round-len (k) (declare (type u32 k)) (+ 1 (logand (+ k *round*) 63)))
(defun round-mask (k) (declare (type u32 k)) (wrap 64 (+ (* *round* 1000) k)))

(defun round-of (i)
  "phase 2, thread I's part of *ROUND*"
  (declare (type u32 i))
  (if (= i 1)
      (dotimes (n +keys+)
        (let ((k (logand (+ (* 5 n) *round*) (- +keys+ 1))))
          (declare (type u32 k))
          (rec-lock)
          (put k (round-len k) (round-mask k))
          (host-rec-unlock)))
      (dotimes (look +looks+)
        (let ((found 0))
          (declare (type u32 found))
          (dotimes (k +keys+)
            (let ((slot (rec-slot (aref *keys* k))))
              (declare (type u32 slot))
              (when (held-p slot (aref *keys* k))
                (setq found (+ found 1))
                (unless (and (= (aref *rec-len* slot) (round-len k)) (= (aref *rec-mask* slot) (round-mask k))
                             (>= (aref *rec-entry* slot) *round-used*))
                  (setf (aref *torn* i) (+ (aref *torn* i) 1))))))
          (when (= found +keys+) (return)))))
  nil)

(define-entry rec-thread-body "rec_thread_body" (i)
  (declare (type u32 i))
  (if (= *phase* 1) (turns i) (round-of i))
  nil)

(defhost host-test-threads ((n u32)) nil
  (dotimes (i n) (rec-thread-body i))
  nil)

(defun say-threads (what)
  (let ((missed 0) (torn 0))
    (declare (type u32 missed torn))
    (dotimes (i 4)
      (setq missed (+ missed (aref *missed* i)) torn (+ torn (aref *torn* i)))
      (setf (aref *missed* i) 0 (aref *torn* i) 0))
    (host-write-string what)
    (host-write-string ": lookups that found no block ") (host-write-udec missed)
    (host-write-string ", another block's fields ") (host-write-udec torn)
    (host-write-string "; slots in use ") (host-write-udec *rec-held*) (host-newline))
  nil)

(define-entry main "main" ()
  (rec-reset)
  (find-keys)
  (dotimes (k (+ +moved+ +kept+)) (put k (+ k 1) 1))
  (host-test-threads 4)
  (say-threads "blocks behind 4 that move, 5000 turns")
  (setq *phase* 2)
  (dotimes (r +rounds+)
    (dotimes (k +keys+) (rec-drop (aref *keys* k)))
    (rec-unlink-dropped)
    (setq *round* r *round-used* (host-code-used))
    (host-test-threads 4)
    (dotimes (k +keys+)
      (unless (held-p (rec-slot (aref *keys* k)) (aref *keys* k)) (setf (aref *missed* 0) (+ (aref *missed* 0) 1)))))
  (say-threads "32 blocks put in while three threads look, 400 rounds")
  (rec-reset))

#-ctil (main)
