;;;; a32cond.lisp - AArch32 blocks that end in a conditional branch, recompiled, against the interpreter.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A32 and IT put an instruction's condition around its plan (REC-INSN-PLAN, src/rec/a32.lisp), so the plan of
;;;; a direct branch knows one target and the branch has two. Each program is run block by block with its branch
;;;; taken and not taken: the pc, the CPSR, the registers and the count after each run must be the interpreter's.

(in-package :rec)

(defconstant +org+ #x10000 "the program's address")
(defvar *a* (make-arm))
(defvar *b* (make-arm))

(defun init (cpu thumb r0)
  (declare (type arm cpu) (type u32 thumb r0))
  (dotimes (i 16) (setf (aref (arm-r cpu) i) 0))
  (setf (aref (arm-r cpu) 0) r0
        (arm-cpsr cpu) (logior #x10 (ash thumb 5))
        (arm-pc cpu) +org+)
  nil)

(defun same-p ()
  (let ((same (and (= (arm-pc *a*) (arm-pc *b*)) (= (arm-cpsr *a*) (arm-cpsr *b*)))))
    (dotimes (i 15) (unless (= (aref (arm-r *a*) i) (aref (arm-r *b*) i)) (setq same nil)))
    same))

(defun run-one (thumb r0)
  "three runs from the start with R0: each block run, then as many steps of the interpreter"
  (declare (type u32 thumb r0))
  (init *a* thumb r0)
  (init *b* thumb r0)
  (host-write-string "  r0 ") (host-write-udec r0) (host-write-string ":")
  (dotimes (k 3)
    (let ((n (rec-run-one *b* 100)))
      (declare (type u32 n))
      (dotimes (i n) (arm-step *a*))
      (host-write-string " ") (host-write-udec n) (host-write-string " to +")
      (host-write-udec (wrap 32 (- (arm-pc *a*) +org+)))
      (unless (same-p)
        (host-write-string " DIFFER: rec to +") (host-write-udec (wrap 32 (- (arm-pc *b*) +org+))))))
  (host-newline)
  nil)

(defun run-both (thumb)
  (declare (type u32 thumb))
  (rec-reset)
  (run-one thumb 1)
  (run-one thumb 0)
  nil)

(defun check-predicate-fields ()
  "CMP r0,#1; ADD<cond> r1,r1,#1; CMP r0,#0; B . . Only the predicate's
   inputs from the first compare survive until the second compare."
  (mem-write 32 +org+ #xE3500001 :le)
  (mem-write 32 (+ +org+ 8) #xE3500000 :le)
  (mem-write 32 (+ +org+ 12) #xEAFFFFFE :le)
  (dotimes (c 14)
    (rec-reset)
    (mem-write 32 (+ +org+ 4) (logior (ash c 28) #x02811001) :le)
    (dotimes (j 4)
      (let ((r0 (case j (0 0) (1 1) (2 2) (t #x80000000))))
        (declare (type u32 r0))
        (init *a* 0 r0)
        (init *b* 0 r0)
        (let ((n (rec-run-one *b* 100)))
          (declare (type u32 n))
          (dotimes (i n) (arm-step *a*))
          (unless (and (= n 4) (same-p))
            (host-write-string "predicate differs ") (host-write-udec c) (host-newline)))))
    (let ((keep (case (ash c -1) (0 4) (1 2) (2 8) (3 1) (4 6) (5 9) (t 13))))
      (declare (type u32 keep))
      (unless (= (ash (aref *rec-dead-fields-at* 0) -28) (logxor keep 15))
        (host-write-string "wrong live fields ") (host-write-udec c) (host-newline))))
  nil)

(define-entry main "main" ()
  ;; the instructions: loop: CMP r0, #0; B<c> loop; ADD r1, r1, #1; B .
  (host-write-string "A32 bne") (host-newline)
  (mem-write 32 +org+ #xE3500000 :le)
  (mem-write 32 (+ +org+ 4) #x1AFFFFFD :le)
  (mem-write 32 (+ +org+ 8) #xE2811001 :le)
  (mem-write 32 (+ +org+ 12) #xEAFFFFFE :le)
  (run-both 0)
  (host-write-string "T16 bne") (host-newline)
  (mem-write 16 +org+ #x2800 :le)
  (mem-write 16 (+ +org+ 2) #xD1FD :le)
  (mem-write 16 (+ +org+ 4) #x3101 :le)
  (mem-write 16 (+ +org+ 6) #xE7FE :le)
  (run-both 1)
  (host-write-string "T16 b in IT NE") (host-newline)
  (mem-write 16 (+ +org+ 2) #xBF18 :le)
  (mem-write 16 (+ +org+ 4) #xE7FC :le)
  (mem-write 16 (+ +org+ 6) #x3101 :le)
  (mem-write 16 (+ +org+ 8) #xE7FE :le)
  (run-both 1)
  (host-write-string "translated native ") (host-write-udec *rec-native*)
  (host-write-string ", interpreted ") (host-write-udec *rec-fallback*)
  (host-newline)
  (check-predicate-fields)
  0)

#-ctil (main)
