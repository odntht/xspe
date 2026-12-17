;;;; r3kloaddelay.lisp - R3000A load-delay block staging & differential tests (x86-64 / IA-32).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :rec)

(defconstant +ld-org+ #x80010000)
(defconstant +ld-done+ #x80010100)
(defconstant +ld-sentinel+ #xDEADBEEF12345678)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun ld-build-programs ()
    (let* ((handler
             (isa.mips::mips-assemble :r3000a '((mfc0 26 14) (sll 0 0 0) (addiu 26 26 4) (jr 26) (rfe)) #x80000080))
           (progs
             (list
              ;; 0: clean interior load-delay (low register pressure -> solver places stage in register)
              (isa.mips::mips-assemble
               :r3000a
               `((lw 8 0 16) (addu 9 8 21) (addu 10 8 0) (j ,+ld-done+) (sll 0 0 0))
               +ld-org+)
              ;; 1: high GPR alias pressure -> solver spills stage to host stack slot
              (isa.mips::mips-assemble
               :r3000a
               `((addu 1 1 2) (addu 2 2 3) (addu 3 3 4) (addu 4 4 5)
                 (addu 5 5 6) (addu 6 6 7) (addu 7 7 11) (addu 11 11 1)
                 (addu 1 1 2) (addu 2 2 3) (addu 3 3 4) (addu 4 4 5)
                 (addu 5 5 6) (addu 6 6 7) (addu 7 7 11) (addu 11 11 1)
                 (addu 1 1 2) (addu 2 2 3) (addu 3 3 4) (addu 4 4 5)
                 (addu 5 5 6) (addu 6 6 7) (addu 7 7 11) (addu 11 11 1)
                 (addu 1 1 2) (addu 2 2 3) (addu 3 3 4) (addu 4 4 5)
                 (addu 5 5 6) (addu 6 6 7) (addu 7 7 11) (addu 11 11 1)
                 (lw 8 0 16) (addu 9 8 21) (addu 10 8 0) (j ,+ld-done+) (sll 0 0 0))
               +ld-org+)
              ;; 2: delay-slot overwrite cancellation (ALU overwrite, back-to-back load, and r0 load)
              (isa.mips::mips-assemble
               :r3000a
               `((lw 8 0 16) (addiu 8 21 9) (addu 10 8 0)
                 (lw 11 0 16) (lw 11 4 16) (sll 0 0 0)
                 (lw 0 0 16) (sll 0 0 0)
                 (j ,+ld-done+) (sll 0 0 0))
               +ld-org+)
              ;; 3: lwl/lwr merge reading in-flight staged/state lfv
              (isa.mips::mips-assemble
               :r3000a
               `((lw 8 0 16) (lwl 8 2 17) (sll 0 0 0) (addu 9 8 0)
                 (lwl 10 1 17) (lwr 10 2 17) (sll 0 0 0) (addu 11 10 0)
                 (j ,+ld-done+) (sll 0 0 0))
               +ld-org+)
              ;; 4: arithmetic overflow trap in delay slot materializes pending load
              (isa.mips::mips-assemble
               :r3000a
               `((lw 8 0 16) (add 9 18 19) (addu 10 8 0) (j ,+ld-done+) (sll 0 0 0))
               +ld-org+)
              ;; 5: misaligned load trap in delay slot materializes pending load
              (isa.mips::mips-assemble
               :r3000a
               `((lw 8 0 16) (lw 9 1 16) (sll 0 0 0) (addu 10 8 0) (j ,+ld-done+) (sll 0 0 0))
               +ld-org+)
              ;; 6: scratchpad slow-path load continues block with synced stage and lfv
              (isa.mips::mips-assemble
               :r3000a
               `((lw 8 0 20) (addu 9 8 0) (addu 10 8 0) (j ,+ld-done+) (sll 0 0 0))
               +ld-org+)
              ;; 7: load in branch delay slot crossing block end at +ld-org+ -> +ld-org+ + 0x18
              (isa.mips::mips-assemble
               :r3000a
               `((beq 0 0 target) (lw 8 0 16) (sll 0 0 0) (sll 0 0 0) (sll 0 0 0) (sll 0 0 0)
                 target (addu 9 8 0) (addu 10 8 0) (j ,+ld-done+) (sll 0 0 0))
               +ld-org+)))
           (lens (mapcar #'length progs))
           (offs (let ((off 0))
                   (loop for p in progs collect off do (setq off (+ off (length p))))))
           (words (apply #'append progs)))
      (list handler lens offs words))))

(defmacro define-ld-programs ()
  (destructuring-bind (handler lens offs words) (ld-build-programs)
    `(progn
       (declaim (type (simple-array u32 (5)) *ld-handler-words*)
                (type (simple-array u32 (8)) *ld-prog-offs* *ld-prog-lens*)
                (type (simple-array u32 (,(length words))) *ld-all-words*)
                (type (simple-array u64 (38)) *ld-ref* *ld-got*))
       (defparameter *ld-handler-words*
         (make-array 5 :element-type '(unsigned-byte 32) :initial-contents ',handler))
       (defparameter *ld-prog-offs*
         (make-array 8 :element-type '(unsigned-byte 32) :initial-contents ',offs))
       (defparameter *ld-prog-lens*
         (make-array 8 :element-type '(unsigned-byte 32) :initial-contents ',lens))
       (defparameter *ld-all-words*
         (make-array ,(length words) :element-type '(unsigned-byte 32) :initial-contents ',words))
       (defparameter *ld-ref* (make-array 38 :element-type '(unsigned-byte 64) :initial-element 0))
       (defparameter *ld-got* (make-array 38 :element-type '(unsigned-byte 64) :initial-element 0)))))

(define-ld-programs)

(defun ld-fail (label msg a b)
  (declare (type string label msg) (type u64 a b))
  (host-write-string "FAIL ") (host-write-string label) (host-write-string ": ")
  (host-write-string msg) (host-write-string " ")
  (host-write-hex a 16) (host-write-string " vs ") (host-write-hex b 16)
  (host-newline)
  nil)

(defun ld-setup (idx on sentinel)
  (declare (type u32 idx on) (type u64 sentinel))
  (let ((cpu sys.ps1::*cpu*)
        (off (aref *ld-prog-offs* idx))
        (len (aref *ld-prog-lens* idx)))
    (declare (type u32 off len))
    (sys.ps1::ps1-reset)
    (rec-reset)
    (setq sys.ps1::*cache-ctl* #x804
          *rec-enabled* on)
    (dotimes (i 5)
      (isa.mips::mips-bus-write32 (+ #x80000080 (* 4 i)) (aref *ld-handler-words* i)))
    (dotimes (i len)
      (isa.mips::mips-bus-write32 (+ +ld-org+ (* 4 i)) (aref *ld-all-words* (+ off i))))
    ;; Sentinel nop at +ld-done+
    (isa.mips::mips-bus-write32 +ld-done+ 0)
    (isa.mips::mips-bus-write32 #x80040000 #x11223344)
    (isa.mips::mips-bus-write32 #x80040004 #x55667788)
    (isa.mips::mips-bus-write32 #x80040008 #xAABBCCDD)
    (isa.mips::mips-bus-write32 #x1F800000 #x77665544)
    (isa.mips::mips-reset cpu +ld-org+)
    (setf (aref (isa.mips::mips-cop0 cpu) 12) 0
          (aref (isa.mips::mips-cop0 cpu) 8) 0
          (aref (isa.mips::mips-cop0 cpu) 13) 0
          (aref (isa.mips::mips-cop0 cpu) 14) 0
          (isa.mips::mips-hi cpu) 0
          (isa.mips::mips-lo cpu) 0
          (isa.mips::mips-ldv cpu) sentinel
          (isa.mips::mips-lfv cpu) sentinel)
    (setq sys.ps1::*fetch-cycles* 1 sys.ps1::*data-cycles* 0 sys.ps1::*fetch-word* 0)
    (dotimes (i 32) (setf (aref (isa.mips::mips-gpr cpu) i) (+ #x10 (* i 3))))
    (setf (aref (isa.mips::mips-gpr cpu) 0) 0
          (aref (isa.mips::mips-gpr cpu) 8) #x100
          (aref (isa.mips::mips-gpr cpu) 9) #x200
          (aref (isa.mips::mips-gpr cpu) 10) #x300
          (aref (isa.mips::mips-gpr cpu) 11) #x400
          (aref (isa.mips::mips-gpr cpu) 16) #x80040000
          (aref (isa.mips::mips-gpr cpu) 17) #x80040004
          (aref (isa.mips::mips-gpr cpu) 18) #x7FFFFFFF
          (aref (isa.mips::mips-gpr cpu) 19) 1
          (aref (isa.mips::mips-gpr cpu) 20) #x1F800000
          (aref (isa.mips::mips-gpr cpu) 21) 7))
  nil)

(defun ld-capture (out)
  (declare (type (simple-array u64 (38)) out))
  (let ((cpu sys.ps1::*cpu*))
    (dotimes (i 32) (setf (aref out i) (aref (isa.mips::mips-gpr cpu) i)))
    (setf (aref out 32) (isa.mips::mips-pc cpu)
          (aref out 33) (isa.mips::mips-npc cpu)
          (aref out 34) (isa.mips::mips-nnpc cpu)
          (aref out 35) (isa.mips::mips-ldr cpu)
          (aref out 36) (isa.mips::mips-lfr cpu)
          (aref out 37) (isa.mips::mips-exc cpu)))
  nil)

(defun ld-run-until-done ()
  (let ((cpu sys.ps1::*cpu*) (steps 0))
    (declare (type u32 steps))
    (loop
      (when (or (= (isa.mips::mips-pc cpu) +ld-done+) (>= steps 200)) (return))
      (when (>= sys.ps1::*now* sys.ps1::*next-event*) (sys.ps1::run-events))
      (sys.ps1::ps1-cpu-run cpu)
      (setq steps (+ steps 1)))
    (= (isa.mips::mips-pc cpu) +ld-done+)))

(defun ld-diff-case (label idx check-clean)
  (declare (type string label) (type u32 idx) (type u8 check-clean))
  (let ((ok t))
    (ld-setup idx 0 0)
    (unless (ld-run-until-done)
      (ld-fail label "interpreter did not reach done" (isa.mips::mips-pc sys.ps1::*cpu*) +ld-done+)
      (return-from ld-diff-case nil))
    (ld-capture *ld-ref*)
    (ld-setup idx 1 +ld-sentinel+)
    (unless (ld-run-until-done)
      (ld-fail label "recompiler did not reach done" (isa.mips::mips-pc sys.ps1::*cpu*) +ld-done+)
      (return-from ld-diff-case nil))
    (ld-capture *ld-got*)
    (dotimes (i 38)
      (when (/= (aref *ld-ref* i) (aref *ld-got* i))
        (ld-fail label "state mismatch at slot" (aref *ld-ref* i) (aref *ld-got* i))
        (setq ok nil)))
    (when (/= check-clean 0)
      (let ((cpu sys.ps1::*cpu*))
        (unless (= (isa.mips::mips-ldv cpu) +ld-sentinel+)
          (ld-fail label "clean interior block touched ldv" +ld-sentinel+ (isa.mips::mips-ldv cpu))
          (setq ok nil))
        (unless (= (isa.mips::mips-lfv cpu) +ld-sentinel+)
          (ld-fail label "clean interior block touched lfv" +ld-sentinel+ (isa.mips::mips-lfv cpu))
          (setq ok nil))
        (unless (and (rec-boundary-clear-p isa.mips::mips cpu) (rec-load-boundary cpu))
          (ld-fail label "clean boundary violated" (isa.mips::mips-ldr cpu) (isa.mips::mips-lfr cpu))
          (setq ok nil))))
    ok))

(define-entry main "main" ()
  (let ((all-ok t) (cpu sys.ps1::*cpu*))
    ;; 0: clean interior load-delay + solver register placement
    (unless (ld-diff-case "interior" 0 1) (setq all-ok nil))
    (when (= *rec-stage-spill* 1)
      (ld-fail "interior" "expected register placement, got spill" *rec-stage-spill* *rec-stage-reg*)
      (setq all-ok nil))
    (when (= *rec-stage-reg* +no-reg+)
      (ld-fail "interior" "expected *rec-stage-reg* /= +no-reg+" *rec-stage-reg* *rec-stage-uses*)
      (setq all-ok nil))
    (unless (and (= (aref *ld-got* 9) #x107) (= (aref *ld-got* 10) #x11223344))
      (ld-fail "interior" "wrong delayed-load ordering" (aref *ld-got* 9) (aref *ld-got* 10))
      (setq all-ok nil))

    ;; 1: high GPR pressure forces solver stack spill placement & keeps correctness + clean boundary
    (unless (ld-diff-case "spill" 1 1) (setq all-ok nil))
    (when (/= *rec-stage-spill* 1)
      (ld-fail "spill" "expected solver spill placement under GPR pressure" *rec-stage-spill* *rec-stage-reg*)
      (setq all-ok nil))
    (when (/= *rec-stage-reg* +no-reg+)
      (ld-fail "spill" "expected *rec-stage-reg* = +no-reg+ when spilled" *rec-stage-reg* *rec-stage-uses*)
      (setq all-ok nil))

    ;; 2: delay-slot overwrite cancellation & r0 no-op
    (unless (ld-diff-case "overwrite" 2 1) (setq all-ok nil))
    (unless (and (= (aref *ld-got* 8) 16) (= (aref *ld-got* 10) 16)
                 (= (aref *ld-got* 11) #x55667788) (= (aref *ld-got* 0) 0))
      (ld-fail "overwrite" "wrong cancellation result" (aref *ld-got* 8) (aref *ld-got* 11))
      (setq all-ok nil))

    ;; 3: lwl/lwr merge (staged->fallback and fallback->native land)
    (unless (ld-diff-case "lwl-lwr" 3 0) (setq all-ok nil))
    (unless (rec-load-boundary cpu)
      (ld-fail "lwl-lwr" "load boundary lfv==ldv broken after native land of interpreted lwr"
               (isa.mips::mips-lfv cpu) (isa.mips::mips-ldv cpu))
      (setq all-ok nil))

    ;; 4 & 5: side-exit / trap materialization (overflow + misaligned load in delay slot)
    (unless (ld-diff-case "trap-ovf" 4 0) (setq all-ok nil))
    (unless (= (aref *ld-got* 8) #x11223344)
      (ld-fail "trap-ovf" "pending load did not land on overflow trap" #x11223344 (aref *ld-got* 8))
      (setq all-ok nil))
    (unless (ld-diff-case "trap-align" 5 0) (setq all-ok nil))
    (unless (= (aref *ld-got* 8) #x11223344)
      (ld-fail "trap-align" "pending load did not materialize on alignment trap" #x11223344 (aref *ld-got* 8))
      (setq all-ok nil))

    ;; 6: scratchpad slow-path load continues block with synced stage + lfv
    (unless (ld-diff-case "scratchpad" 6 0) (setq all-ok nil))
    (unless (and (= (aref *ld-got* 9) #x100) (= (aref *ld-got* 10) #x77665544)
                 (rec-load-boundary cpu))
      (ld-fail "scratchpad" "wrong scratchpad load delay or boundary" (aref *ld-got* 9) (aref *ld-got* 10))
      (setq all-ok nil))

    ;; 7: branch-delay-slot block-end load materializes ldr/ldv at block exit and lands in target block
    (ld-setup 7 1 +ld-sentinel+)
    (sys.ps1::ps1-cpu-run cpu)
    (unless (and (= (isa.mips::mips-pc cpu) (+ +ld-org+ #x18))
                 (= (isa.mips::mips-ldr cpu) 8)
                 (= (ldb (byte 32 0) (isa.mips::mips-ldv cpu)) #x11223344)
                 (= (aref (isa.mips::mips-gpr cpu) 8) #x100))
      (ld-fail "bd-load" "branch-delay-slot load did not materialize cleanly at block end"
               (isa.mips::mips-ldr cpu) (isa.mips::mips-ldv cpu))
      (setq all-ok nil))
    (unless (ld-diff-case "bd-load-full" 7 0) (setq all-ok nil))
    (unless (and (= (aref *ld-got* 9) #x100) (= (aref *ld-got* 10) #x11223344))
      (ld-fail "bd-load-full" "target block failed to land block-end delayed load"
               (aref *ld-got* 9) (aref *ld-got* 10))
      (setq all-ok nil))

    (if all-ok
        (progn (host-write-string "PASS") (host-newline) 0)
        1)))
