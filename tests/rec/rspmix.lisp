;;;; rspmix.lisp - a program of the N64's RSP, for the tests that run the RSP on another machine.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Two streams of eight 16-bit lanes at DMEM 000h and 100h are mixed, each with a gain of 300h's lanes (VMUDH, VMADH),
;;;; and their product is added in fractions (VMACF); both results go to 400h on, sixteen turns, a counted branch with
;;;; its delay slot. BREAK ends it, and is the caller's: a run stops before it. RSP-MIX-STATE is what a run begins with, RSP-MIX-RUN the RSP's own executor.

(in-package :isa.mips)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *rsp-mix-turns* 16)
  (defparameter *rsp-mix*
    (mips-assemble :rsp
                   `((ori 1 0 #x000) (ori 2 0 #x100) (ori 3 0 #x400) (ori 5 0 #x300) (addi 4 0 ,*rsp-mix-turns*)
                     (lqv 8 0 0 5)
                     top
                     (lqv 1 0 0 1) (lqv 2 0 0 2)
                     (vmudh 4 1 8 8) (vmadh 4 2 8 9)
                     (vmacf 6 1 2 0)
                     (sqv 4 0 0 3) (sqv 6 0 1 3)
                     (addi 1 1 16) (addi 2 2 16) (addi 4 4 -1)
                     (bne 4 0 top)
                     (addi 3 3 32)
                     (break 0 0))
                   0)))

(defun rsp-mix-state (cpu)
  "CPU and DMEM as a run of *RSP-MIX* begins, IMEM the program; every register has a value that a run must keep or set"
  (let ((seed 7))
    (flet ((next () (setq seed (ldb (byte 31 0) (+ (* seed 1103515245) 12345))) (ldb (byte 16 12) seed)))
      (dotimes (i 2048) (mem-write 16 (+ +rsp-dmem+ (* 2 i)) (next)))
      ;; the gains, and lanes at the ends of the range
      (loop for v in '(#x4000 #xC000 #x7FFF #x8000 1 0 #xFFFF 2) for i from 0
            do (mem-write 16 (+ +rsp-dmem+ #x300 (* 2 i)) v)
               (mem-write 16 (+ +rsp-dmem+ (* 2 i)) (if (evenp i) #x8000 #x7FFF))
               (mem-write 16 (+ +rsp-dmem+ #x100 (* 2 i)) (if (< i 4) #x8000 #x7FFF)))
      (loop for w in *rsp-mix* for i from 0 do (mem-write 32 (+ +rsp-imem+ (* 4 i)) w))
      (dotimes (r 32)
        (setf (aref (mips-gpr cpu) r) (if (= r 0) 0 (logior (ash (next) 16) (next)))
              (aref (mips-rspvr cpu) r) (let ((v 0)) (dotimes (k 8 v) (setq v (logior (ash v 16) (next)))))))
      (rsp-set-pc cpu 0)))
  cpu)

(defun rsp-mix-run (cpu)
  "*RSP-MIX* up to its BREAK, which has not run, in the RSP's executor -> the instructions run"
  (rsp-run cpu (* 4 (1- (length *rsp-mix*))) 100000))
