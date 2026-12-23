;;;; ps1rules.lisp - the PS1's primitives by the graphics chip from their rules (src/isa/psxgpu/prim.lisp, pixel.lisp), against the processor.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; On a host that runs without a card (loaded before this). Random commands (tests/isa/psxgpu/any.lisp) go to one GPU: the
;;;; processor draws them into its VRAM (src/isa/psxgpu/draw.lisp), and DEFINE-PIXEL-DRAWS (src/present/pixeldraws.lisp) into
;;;; the host's copy. After each the corner that is drawn into has to be the same. Textures and CLUTs lie elsewhere at first, so no primitive reads what it draws; then some have
;;;; their page where they draw. Those are the processor's (PX-REACH), and the corner has to be the same as well.
;;;;
;;;; The test counts which rules the primitives that drew something had, each instruction and each setting of its switches, and
;;;; fails where one of them was never there: random numbers that make no texture would find no fault in one.

(defpackage :ps1-rules-test (:use :cl :core :isa.psxgpu :present))

(in-package :ps1-rules-test)

(defvar *g* (make-prim))
(defun send (x y w h)
  (let ((at (present-raster-upload-begin w h)) (o 0))
    (dotimes (j h) (dotimes (i w) (present-raster-put16 (+ at o) (vram-ref *g* (+ x i) (+ y j))) (incf o 2)))
    (present-raster-upload x y w h at)))
(defun isa.psxgpu::gpu-written (gpu x y w h) (declare (ignore gpu)) (when (and (> w 0) (> h 0)) (send x y w h)))
(defun differ ()
  (unless (= (present-raster-read 0 0 64 48) 0) (error "the host's memory was not read"))
  (let ((n 0)) (dotimes (j 48) (dotimes (i 64) (unless (= (present-raster-get (* 2 (+ (* j 64) i)) 2) (vram-ref *g* i j)) (incf n)))) n))

(defvar *reached* nil "((rule or (rule setting)) . primitives that had it and drew something)")
(defparameter *wanted*
  (append (mapcar #'insn-name (isa-insn-list 'isa.psxgpu::px))
          (loop for (name . settings) in '((isa.psxgpu::blend 0 1 2 3) (isa.psxgpu::dither 0 1) (isa.psxgpu::mask-test 0 1) (isa.psxgpu::mask-set 0 1))
                append (loop for s in settings collect (list name s)))))
(defun reach ()
  "the rules of the primitive that was just drawn"
  (dotimes (k (isa.psxgpu::pixel-steps *g*))
    (let* ((w (aref (isa.psxgpu::pixel-program *g*) k)) (name (insn-name (nth (core::psxgpu-px-nodes-kind w) (isa-insn-list 'isa.psxgpu::px)))))
      (dolist (what (cons name (case name (isa.psxgpu::blend (list (list name (ldb (byte 2 5) w)))) (isa.psxgpu::dither (list (list name (ldb (byte 1 9) w))))
                                 (isa.psxgpu::mask-test (list (list name (ldb (byte 1 12) w)))) (isa.psxgpu::mask-set (list (list name (ldb (byte 1 11) w)))))))
        (let ((e (assoc what *reached* :test #'equal))) (if e (incf (cdr e)) (push (cons what 1) *reached*)))))))

(present-open 64 32 2)
(unless (= (present-raster-memory 1024 512 16) 0) (error "no memory"))
(gpu-reset *g*)
(dotimes (i 524288) (setf (aref (gpu-vram *g*) i) (if (= (any-below 5) 0) 0 (any-below 65536))))
(send 0 0 1024 512)
(let ((wrong 0) (seen (list 0 0 0)))
  (dotimes (n *primitives*)
    (when (= (mod n 4) 0) (any-environment *g*))
    (let ((before (gpu-pixels *g*))) (incf (nth (- (any-primitive *g*) 1) seen)) (when (> (gpu-pixels *g*) before) (reach)))
    (let ((d (differ))) (when (> d 0) (incf wrong) (when (< wrong 6) (format t "primitive ~D, ~8,'0X: ~D pixels differ~%" n *drawn-command* d)) (send 0 0 64 48))))
  (when (> isa.psxgpu::*px-card-met* 0) (error "a primitive was taken for one that reads what it draws"))
  (setq *any-own* 1)
  (dotimes (n 60)
    (when (= (mod n 4) 0) (any-environment *g*))
    (any-primitive *g*)
    (let ((d (differ))) (when (> d 0) (incf wrong) (format t "with its own texture, ~8,'0X: ~D pixels differ~%" *drawn-command* d) (send 0 0 64 48))))
  (format t "60 more with their texture where they draw: ~D were left to the processor for that~%" isa.psxgpu::*px-card-met*)
  (when (= isa.psxgpu::*px-card-met* 0) (error "none of them met what it reads"))
  ;; a half-transparent quad whose first triangle alone lies on its texture's page: the rows that the processor sends for that
  ;; one have the second in them already, and it would be blended twice
  (let ((left *left*) (drawn *drawn*))
    (dolist (w (list #xE2000000 #xE3000000 (logior #xE4000000 200 (ash 100 10)) #xE6000000 #x2E808080)) (gp0-write *g* w))
    (loop for (x y more) in `((80 4 ,(any-clut)) (50 4 ,(ash #x21 16)) (50 40 0) (10 20 0)) do (gp0-write *g* (any-xy x y)) (gp0-write *g* (logior (any-below 65536) more)))
    (let ((d (differ))) (when (> d 0) (incf wrong) (send 0 0 128 48))
      (format t "a quad whose first triangle meets its texture: ~D parts drawn, ~D left, ~D pixels differ~%" (- *drawn* drawn) (- *left* left) d)))
  (format t "~D polygons, ~D rectangles, ~D lines: ~D of them wrong~%" (first seen) (third seen) (second seen) wrong)
  (format t "their parts: ~D drawn, ~D that cover nothing, ~D left to the processor; ~D programs~%" *drawn* *nothing* *left* isa.psxgpu::*px-card-made*))
(let ((never (remove-if (lambda (w) (assoc w *reached* :test #'equal)) *wanted*)))
  (format t "~D rules and settings of them, the rarest in ~D primitives; never there: ~A~%" (length *wanted*)
          (loop for w in *wanted* minimize (or (cdr (assoc w *reached* :test #'equal)) 0)) (or never "none"))
  (when never (error "the primitives reached not all of the rules")))
(present-close)
