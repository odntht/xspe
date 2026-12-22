;;;; runmain.lisp - the run interface's functions of the GBA and the DS: boot, a frame at a time, the clock, the end.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Loaded with the machine's entry, after its main.lisp (XSPE_MACHINE_MAIN):
;;;; that file has the options, the screen's size, what a save state keeps,
;;;; +BOARD-HZ+, BOARD-LOAD and BOARD-STATE-HASH; the machine's files have
;;;; BOARD-POWER-ON, BOARD-LOAD-SAY, BOARD-BOOT, BOARD-KEYS-UPDATE,
;;;; BOARD-FRAME-HASH and BOARD-SAY-SUMMARY. The rest of the run interface
;;;; (src/run/machine.lisp) is the same for both: a run is frames of the
;;;; board's loop (src/sys/gbads/cpu.lisp), each one's hash said with
;;;; --frame-hashes, a limit or the program's end an exit, a fault a fault.

(defpackage :sys.gbads.main
  (:use :cl :core :lib :isa.a32 :sys.gbads :run))

(in-package :sys.gbads.main)

(defun apply-options ()
  (setq *fmt-verbose* (min *opt-log* 3) *board-deterministic* (if (= *opt-deterministic* 1) 1 0)))

;; a state loaded: the recompiler's blocks of the code before it dropped
(defun machine-loaded () (apply-options) (rec-reset-if-any) nil)
(defun machine-frames () *frames*)
(defun machine-insns () *insns*)
(defun machine-clock () (floor (* (+ *cycles* *board-slept*) 1000000) +board-hz+))
(defun machine-peek (address) (declare (type u32 address)) (mem-read 32 address :le))

(defun machine-boot ()
  (apply-options)
  (stage-reset)
  (board-power-on)
  (let ((r (board-load)))
    (when (= r 0)
      (board-load-say)
      (board-boot))
    r))

(defun machine-run (until)
  (declare (type u64 until) (ignorable until))
  (let ((before *frames*))
    (declare (type u64 before))
    (board-keys-update)
    (board-run-frame)
    (when (and (= *opt-hashes* 1) (/= *frames* before))
      (say 0 "frame " (udec *frames*) " hash " (hex (board-frame-hash) 16))))
  (case *board-stop*
    (0 +run-go+)
    ((1 2) +run-exit+)
    (t +run-fault+)))

(defun machine-status ()
  (say 0 "ok frame " (udec *frames*) " insns " (udec *insns*) " pc " (hex (arm-pc *cpu*) 8)))

(defun machine-summary (real-us)
  (declare (type u64 real-us))
  (when (>= *fmt-verbose* 2) (say-trail))
  (board-say-summary)
  (rec-say-summary)
  (cpu-block-say)
  (say 0 "run: virtual " (udec (floor (* (+ *cycles* *board-slept*) 1000) +board-hz+)) " ms, real " (udec (floor real-us 1000)) " ms")
  (when (= *opt-state-hash* 1)
    (say 0 "run: state hash " (hex (board-state-hash) 16))))

(define-machine-entry)
