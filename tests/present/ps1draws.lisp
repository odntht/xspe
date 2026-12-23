;;;; ps1draws.lisp - the PS1's primitives by the graphics chip from their rules, for the tests of its hosts: GPU-DRAWN.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; As src/sys/ps1/show.lisp has it. A test's GPU-WRITTEN sends what VRAM gets otherwise.

(in-package :isel)
(macrolet ((nodes () (written-pixel-nodes 'core::psxgpu-px-nodes 'isa.psxgpu::px))) (nodes))

(in-package :isa.psxgpu)
(macrolet ((px-card () `(present:define-pixel-draws (px-card ,@(first *px-draws*)) ,@(rest *px-draws*)))) (px-card))

(declaim (type u32 *drawn-command* *drawn* *left* *nothing*))
(defparameter *drawn-command* 0)
(defparameter *drawn* 0 "the parts of primitives that the graphics chip drew")
(defparameter *nothing* 0 "those that cover no pixel")
(defparameter *left* 0 "those that are the processor's")
(export '(*drawn* *left* *nothing* *drawn-command* px-card))

(defun gpu-drawn (gpu command)
  (declare (type prim gpu) (type u32 command))
  (setq *drawn-command* command)
  (do-px-draws (gpu command from to)
      (let ((r (px-card gpu command from to)))
        (case r (0 (setq *nothing* (+ *nothing* 1))) (1 (setq *drawn* (+ *drawn* 1))))
        r)
    (setq *left* (+ *left* 1))
    (gpu-written gpu 0 (wrap 32 from) 1024 (wrap 32 (max 0 (- to from)))))
  nil)
