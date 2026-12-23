;;;; dispatch.lisp - each class's method dispatch, made from the method table; the engine a subchannel's class runs on.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; Copyright 2026 the ScarletNX contributors
;;;; Ported from ScarletNX's src/nx/gpu/gpu.c (engine_of, method_call;
;;;; [SCARLETNX]).
;;;;
;;;; Load this file after every file that defines methods. A subchannel's
;;;; class runs on the engine its low byte names (0x97 the 3D engine of
;;;; MAXWELL_B 0xB197, as of its kin across GPU generations), as
;;;; ScarletNX's engine_of reads it. A method to a subchannel with no class
;;;; the kit knows (none bound, as at power on) is counted (*MX-NOCLASS*)
;;;; and its class named once.

(in-package :dev.gpu.nvgpu)

(mx-state-only-stores)
(define-mx-dispatch :3d mx-3d-dispatch #x1000 mx-r3d)
(define-mx-dispatch :compute mx-compute-method #x1000 mx-rcomp)
(define-mx-dispatch :i2m mx-i2m-method #x80 mx-ri2m)
(define-mx-dispatch :2d mx-2d-method #x400 mx-r2d)
(define-mx-dispatch :dma mx-dma-method #x200 mx-rdma)

(declaim (notinline maxwell-method))

(defun maxwell-method (ch sub class method value last)
  "a method call for the engine of CLASS (the puller, puller.lisp, makes it)"
  (declare (type (unsigned-byte 32) ch sub class method value) (type (unsigned-byte 8) last) (ignorable sub))
  (case (logand class #xFF)
    (#x97 (mx-3d-method ch method value last))
    (#xC0 (mx-compute-method ch method value last))
    (#x40 (mx-i2m-method ch method value last))
    (#x2D (mx-2d-method ch method value last))
    (#xB5 (mx-dma-method ch method value last))
    (otherwise
     (setq *mx-noclass* (+ *mx-noclass* 1))
     (let ((seen nil))
       (dotimes (i *mx-nsaid*) (when (= (aref *mx-said-class* i) class) (setq seen t)))
       (unless (or seen (>= *mx-nsaid* 8))
         (setf (aref *mx-said-class* *mx-nsaid*) class)
         (setq *mx-nsaid* (+ *mx-nsaid* 1))
         (say 0 "maxwell: method 0x" (hex method 3) " to class 0x" (hex class 4)
              ", which no engine here runs: its calls are counted")))))
  nil)
