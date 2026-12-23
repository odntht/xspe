;;;; vrn64.lisp - what the VR4300's recompiler (src/rec/mips.lisp, n64.lisp) takes from the N64 machine, for tests/rec/vrdiff.lisp.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Loaded after the MIPS files and before src/rec, in place of src/sys/n64:
;;;; the code lines (src/sys/n64/rdram.lisp), the run loop's budget and its
;;;; exception (loop.lisp), all as the machine has them but the budget,
;;;; which the test sets (*BUDGET*). The build the test stands in is
;;;; vrbuild.lisp's, loaded before the MIPS files.

(defpackage :sys.n64
  (:use :cl :core :isa.mips))

(in-package :sys.n64)

(declaim (type u32 *rdram-size* *budget*) (type u64 *insns*))
(defparameter *rdram-size* (* 8 1024 1024))
(defparameter *insns* 0)
(defparameter *budget* 1 "what N64-BUDGET gives: the instructions the test lets the CPU run")

;; the code lines, as src/sys/n64/rdram.lisp declares them
(define-code-watch :base 0 :bytes #x800000 :views (#x80000000 #xA0000000))

(defun n64-exception (cpu)
  (declare (type mips cpu))
  (when (/= (mips-exc cpu) 0) (vr4300-take-exception cpu))
  nil)

(defun n64-budget (cpu cpi)
  (declare (type mips cpu) (type u32 cpi) (ignore cpu cpi))
  *budget*)

;; a loop that only waits is src/sys/n64/waits.lisp's, loaded after this file, as in the machine; what it takes from the bus
;; (bus.lisp): there is no device here to be asked, so no hint, and no MI whose repeat mode is armed
(declaim (type u8 *wait-hint*))
(defparameter *wait-hint* 0)
(defmacro wait-hinted (cpu cpi) (declare (ignore cpu cpi)) 0)
(defmacro repeat-armed-p () nil)

;; the RSP's thread (rspthr.lisp): none here, the RSP in step
(defmacro rsp-sync () nil)
(defmacro rsp-thread-rest () nil)
(defmacro rsp-side-p () nil)

(declaim (notinline cpu-steps))
(defun cpu-steps (cpu cpi)
  (declare (type mips cpu) (type u32 cpi) (ignore cpi))
  (vr4300-step cpu)
  (n64-exception cpu)
  1)
