;;;; waits.lisp - a loop of the VR4300's that only waits: one turn run and proved, the others counted (core/waitturn.lisp).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Apart from the run loop (loop.lisp), so that the recompiler's tests, which stand without the machine, load it as it is
;;;; (tests/rec/vrn64.lisp). It takes from the machine, or from that stand-in: *RDRAM-SIZE*, *WAIT-HINT* and REPEAT-ARMED-P
;;;; (rdram.lisp, bus.lisp), ULTRA-SITE-PENDING-P (libultra.lisp), and N64-EXCEPTION, loop.lisp's, called when a turn runs.

(in-package :sys.n64)

;; A program that waits: it reads a device's register until it changes, or only branches to itself. One turn of its loop is
;; run and proved to change nothing (core/waitturn.lisp), and the turns up to N64-BUDGET, before which nothing from outside
;; comes, are counted at once: the instructions (retired too, which Random follows) and their time passed, as if each had
;; run. What begins a turn: the bus, when a quiet register is asked again (*WAIT-HINT*), and a branch back to the pc of
;; two instructions before.
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun vr4300-expanded (body) (isa.mips::mips-expand-own body 'isa.mips::vr4300)))
(define-wait-insns vr4300-waits-p isa.mips::vr4300 :files (gpr hi lo) :decode isa.mips::vr4300-decode :expand vr4300-expanded
  :calls (vr4300-translate vr4300-pc-target vr4300-address-error vr4300-mode vr4300-wide-p))

(defun wait-word (cpu)
  "the word at the pc, read from RDRAM alone and without an exception; FFFFFFFFh, no instruction, for another place"
  (declare (type mips cpu))
  (let ((p (vr4300-vtop cpu (wrap 64 (sext 32 (mips-pc cpu))))))
    (declare (type (unsigned-byte 64) p))
    (if (and (< p #x00800000) (< p *rdram-size*)) (mips-bus-read32 (wrap 32 p)) #xFFFFFFFF)))

(defun wait-stop-p (cpu)
  "the turn is over after a step: an exception, taken here as every step's is, or a libultra function that is done in HLE"
  (declare (type mips cpu))
  (if (/= (mips-exc cpu) 0)
      (progn (n64-exception cpu) t)
      (sys.n64.libultra:ultra-site-pending-p cpu)))

(define-wait-turn vr4300-wait-turn (cpu mips) isa.mips::vr4300 :files (gpr hi lo)
  :slots ((mips-npc cpu) (mips-nnpc cpu) (mips-bd cpu) (mips-jmp cpu))
  :pc (mips-pc cpu) :fetch (wait-word cpu) :insns vr4300-waits-p :step (vr4300-step cpu) :stop (wait-stop-p cpu))

(declaim (type u8 *idle-skip*) (type u64 *idle-skips* *idle-insns*))
(defparameter *idle-skip* 1 "1: a waiting loop's turns up to the budget are counted at once (--no-idle-skip: 0)")
(defparameter *idle-skips* 0 "how often")
(defparameter *idle-insns* 0 "the instructions counted without running")

(defun wait-turns (cpu budget)
  "a turn of the loop at the pc, and those that it proves the same -> the instructions run or counted, 0 for none"
  (declare (type mips cpu) (type u32 budget))
  (let ((n (if (or (= *idle-skip* 0) (repeat-armed-p)) 0 (vr4300-wait-turn cpu budget))))
    (declare (type u32 n))
    (setq *wait-hint* 0)
    (when (and (> n 0) (> *wait-counted* 0))
      (setq *idle-skips* (wrap 64 (+ *idle-skips* 1)) *idle-insns* (wrap 64 (+ *idle-insns* *wait-counted*)))
      (setf (mips-retired cpu) (wrap 64 (+ (mips-retired cpu) *wait-counted*))))
    n))
