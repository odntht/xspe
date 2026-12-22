;;;; vrn64.lisp - what the VR4300's recompiler (src/rec/mips.lisp, n64.lisp) takes from the N64 machine, for tests/rec/vrdiff.lisp.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Loaded after the MIPS files and before src/rec, in place of src/sys/n64:
;;;; the code lines (src/sys/n64/rdram.lisp) and the stores that mark them
;;;; (bus.lisp), the run loop's budget and its exception (loop.lisp), all as the machine has them but the budget,
;;;; which the test sets (*BUDGET*). The build the test stands in is
;;;; vrbuild.lisp's, loaded before the MIPS files.

(defpackage :sys.n64
  (:use :cl :core :isa.mips))

(in-package :sys.n64)

(declaim (type u32 *rdram-size* *budget*) (type u64 *insns*))
(defparameter *rdram-size* (* 8 1024 1024))
(defparameter *insns* 0)
(defparameter *budget* 1 "what N64-BUDGET gives: the instructions the test lets the CPU run")

;; MI_MODE and its init mode, as src/sys/n64/mi.lisp and bus.lisp have them; the test sets it
(declaim (type u32 *mi-mode*))
(defparameter *mi-mode* 0)
(defmacro repeat-armed-p () `(logbitp 7 *mi-mode*))

;; the code lines, as src/sys/n64/rdram.lisp declares them
(define-code-watch :base 0 :bytes #x800000 :views (#x80000000 #xA0000000))

;; the CPU's stores to RDRAM, as an HLE build's bus.lisp has them while no repeat is armed
(defun mips-bus-write8 (a lines)
  (declare (type u32 a lines))
  (mem-write 8 a (ldb (byte 8 (* 8 (- 3 (logand a 3)))) lines)) (code-line-check a) nil)
(defun mips-bus-write16 (a lines)
  (declare (type u32 a lines))
  (mem-write 16 a (ldb (byte 16 (* 8 (- 2 (logand a 2)))) lines)) (code-line-check a) nil)
(defun mips-bus-write32 (a v) (declare (type u32 a v)) (mem-write 32 a v) (code-line-check a) nil)
(defun mips-bus-write64 (a v) (declare (type u32 a) (type u64 v)) (mem-write 64 a v) (code-line-check a) nil)

(defun n64-exception (cpu)
  (declare (type mips cpu))
  (when (/= (mips-exc cpu) 0) (vr4300-take-exception cpu))
  nil)

(defun n64-budget (cpu cpi)
  (declare (type mips cpu) (type u32 cpi) (ignore cpu cpi))
  *budget*)

;; the RSP's thread (rspthr.lisp): none here, the RSP in step
(defmacro rsp-sync () nil)
(defmacro rsp-side-p () nil)

(declaim (notinline cpu-steps))
(defun cpu-steps (cpu cpi)
  (declare (type mips cpu) (type u32 cpi) (ignore cpi))
  (vr4300-step cpu)
  (n64-exception cpu)
  1)
