;;;; ps1draws.lisp - the PS1's primitives by the graphics chip from their rules, for the tests of its hosts: GPU-DRAWING and GPU-DRAWN.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; As src/sys/ps1/show.lisp has them. The test's GPU is *DRAWN-ON*, and its GPU-WRITTEN sends what VRAM gets otherwise.

(in-package :isel)
(macrolet ((nodes () (written-pixel-nodes 'core::psxgpu-px-nodes 'isa.psxgpu::px))) (nodes))

(in-package :isa.psxgpu)
(macrolet ((px-card () `(present:define-pixel-draws (px-card ,@(first *px-draws*)) ,@(rest *px-draws*)))) (px-card))

(declaim (type prim *drawn-on*) (type u32 *drawn-command* *drawn* *left* *nothing*))
(defvar *drawn-on* (make-prim) "the one GPU")
(defparameter *drawn-command* 0)
(defparameter *drawn* 0 "the parts of primitives that the graphics chip drew")
(defparameter *nothing* 0 "those that cover no pixel")
(defparameter *left* 0 "those that are the processor's")
(export '(*drawn-on* *drawn* *left* *nothing* *drawn-command* px-card))

(defun gpu-drawing (gpu command)
  (declare (type u32 command) (ignore gpu))
  (setq *drawn-command* command)
  (px-take *drawn-on* command 1)
  nil)
(defun gpu-drawn (gpu)
  (do-px-draws (*drawn-on* *drawn-command* from to)
      (let ((r (px-card *drawn-on* *drawn-command* from to)))
        (case r (0 (setq *nothing* (+ *nothing* 1))) (1 (setq *drawn* (+ *drawn* 1))))
        r)
    (setq *left* (+ *left* 1))
    (gpu-written gpu 0 (wrap 32 from) 1024 (wrap 32 (max 0 (- to from)))))
  nil)
