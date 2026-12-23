;;;; spuprog.lisp - programs of the N64's RSP with branches, written for the SPU piece by piece, as one entry.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The writer is RSP-SPU-PIECE (src/rec/rspspu.lisp). A program is a loop of three turns with two calls, one of which
;;;; calls again, conditional branches forward, a jump and a call through registers, random instructions between them and
;;;; in every slot. The entry writes each from IMEM's word 0 on and prints the digest of its code and table; lowered to C
;;;; it prints the same (rec_spuprogc). spuprogrun.lisp runs them.

(in-package :rec)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun spu-prog-body (n)
    "N random words that write none of r26 to r31, which the loop, the calls and the jumps use"
    (loop repeat n
          collect (loop (let* ((i (nth (mod (spu-kit-random) (length (isa-insn-list 'isa.mips::rsp))) (isa-insn-list 'isa.mips::rsp))) (w (spu-kit-word 'isa.mips::rsp i 6)))
                          (when (and w (every (lambda (name) (let ((f (find name (insn-fields i) :key (lambda (f) (symbol-name (first f))) :test #'string=))) (or (null f) (< (ldb (byte (third f) (second f)) w) 26)))) '("RT" "RD")))
                            (return w))))))
  (defun spu-prog-words (seed)
    (setq *spu-kit-seed* seed)
    (let ((items nil))
      (labels ((op (&rest w) (dolist (x w) (push x items))) (body (most) (dolist (w (spu-prog-body (mod (spu-kit-random) (1+ most)))) (push w items)))
               (slot () (op (first (spu-prog-body 1)))) (reg () (1+ (mod (spu-kit-random) 25))) (one-of (l) (nth (mod (spu-kit-random) (length l)) l)))
        (op '(addiu 30 0 3)) (body 4) (op 'top) (body 6) (op '(jal sub1)) (slot) (body 3)
        (op (list (one-of '(beq bne)) (reg) (reg) 'over)) (slot) (body 5) (op 'over)
        (op (list (one-of '(bgtz blez bltz bgez)) (reg) 'on)) (slot) (op '(jal sub2)) (slot)
        (op 'on '(addiu 28 0 (:at there)) '(jr 28)) (slot) (body 3)
        (op 'there '(addiu 27 0 (:at sub1)) '(jalr 31 27)) (slot) (body 4)
        (op '(addiu 30 30 -1) '(bne 30 0 top)) (slot) (op '(j end)) (slot)
        (op 'sub1) (body 5) (op '(jr 31)) (slot)
        (op 'sub2 '(or 29 31 0)) (body 3) (op '(jal sub1)) (slot) (op '(or 31 29 0)) (body 2) (op '(jr 31)) (slot)
        (op 'end) (body 2) (op '(break 0 0)))
      (let ((labels nil) (pc 0))
        (setq items (reverse items))
        (dolist (i items) (if (symbolp i) (push (cons i pc) labels) (incf pc 4)))
        (setq pc 0)
        (flet ((value (x) (cond ((and (consp x) (eq (car x) :at)) (cdr (assoc (second x) labels))) ((and (symbolp x) (assoc x labels)) (cdr (assoc x labels))) (t x))))
          (loop for i in items unless (symbolp i)
                collect (prog1 (if (integerp i) i (first (isa.mips::mips-assemble :rsp (list (cons (first i) (mapcar #'value (rest i)))) pc))) (incf pc 4))))))))

(defmacro define-spu-prog (n &optional (from 1))
  "the programs of N seeds"
  (let ((all (loop for seed from from below (+ from n) collect (let ((w (spu-prog-words seed))) (append w (make-list (- 80 (length w)) :initial-element 0))))))
    `(progn (declaim (type (simple-array u32 (,(* 80 n))) *spu-prog-words*))
            (defparameter *spu-prog-words* (make-array ,(* 80 n) :element-type '(unsigned-byte 32) :initial-contents ',(apply #'append all))))))
(define-spu-prog 12)

(defconstant +spu-prog-at+ #x00200000 "where in guest memory a program is")
(defconstant +spu-prog-room+ #x00030000)

(defun spu-prog-load (k)
  "IMEM = program K, zeros behind it, which are instructions that do nothing"
  (declare (type u32 k))
  (dotimes (i 1024) (mem-write 32 (+ isa.mips:+rsp-imem+ (* 4 i)) (if (< i 80) (aref *spu-prog-words* (+ (* 80 k) i)) 0)))
  nil)

(defun spu-prog-say (what v) (host-write-string what) (host-write-udec v) nil)

(defun spu-prog-main ()
  (let ((n (floor (length *spu-prog-words*) 80)))
    (dotimes (k n)
      (spu-prog-load k)
      (rsp-spu-program +spu-prog-at+ +spu-prog-room+)
      (multiple-value-bind (from to) (rsp-spu-piece +spu-prog-at+ 0)
        (declare (type u32 from to))
        (let ((h #xCBF29CE484222325) (bytes (- to +spu-program+)))
          (declare (type u64 h) (type u32 bytes))
          (dotimes (i (ash bytes -2)) (setq h (wrap 64 (* (logxor h (mem-read 32 (+ +spu-prog-at+ +rsp-spu-head+ (* 4 i)))) #x100000001B3))))
          (spu-prog-say "program " k) (spu-prog-say ": " (- to from)) (spu-prog-say " bytes of code, blocks " (mem-read 32 (+ +spu-prog-at+ +rsp-spu-blocks+)))
          (spu-prog-say ", instructions " (mem-read 32 (+ +spu-prog-at+ +rsp-spu-insns+))) (spu-prog-say ", quadwords of the state loaded " (mem-read 32 (+ +spu-prog-at+ +rsp-spu-loads+)))
          (spu-prog-say " and stored " (mem-read 32 (+ +spu-prog-at+ +rsp-spu-stores+)))
          (host-write-string ", digest ") (host-write-hex h 16) (host-newline))))
    0))

(define-entry spu-prog-entry "main" () (spu-prog-main))
