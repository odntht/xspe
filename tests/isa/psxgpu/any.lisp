;;;; any.lisp - random drawing commands for a PS1 GPU: the environment, polygons, rectangles, lines, in the corner of VRAM.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; They draw at most into the corner of 64 x 48. Textures and colour tables lie in VRAM's lower half; with *ANY-OWN* 1 the
;;;; pages are where the primitives are drawn. The same *ANY-SEED* gives another GPU the same commands.

(in-package :isa.psxgpu)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(*any-seed* *any-own* any-below any-xy any-clut any-environment any-primitive)))

(declaim (type u32 *any-seed*) (type u8 *any-own*))
(defparameter *any-seed* 5)
(defparameter *any-own* 0 "1: the texture pages are where the primitives are drawn")

(defun any-half ()
  (setq *any-seed* (logand (+ (* *any-seed* 1103515245) 12345) #x7FFFFFFF))
  (logand (ash *any-seed* -12) #xFFFF))
(defun any-below (n)
  "a random number below N, of 32 bits at most: a command has 29 random ones"
  (declare (type (unsigned-byte 33) n))
  (let* ((high (any-half)) (low (any-half))) (mod (logior (ash high 16) low) n)))

(defun any-xy (x y) (declare (type s32 x y)) (logior (wrap 11 x) (ash (wrap 11 y) 16)))
(defun any-vertex () (let* ((x (any-below 90)) (y (any-below 70))) (any-xy (- x 12) (- y 10))))
(defun any-clut () (let* ((x (any-below 64)) (y (any-below 256))) (ash (logior x (ash (+ 256 y) 6)) 16)))

(defun any-environment (g)
  (declare (type prim g))
  (gp0-write g (logior #xE1000000 (logand (any-below 2048) (if (= *any-own* 1) #x7E0 #x7FF)) (if (= *any-own* 1) 0 16)))
  (gp0-write g (logior #xE2000000 (if (= (any-below 2) 0) 0 (any-below 1048576))))
  (let* ((x (any-below 12)) (y (any-below 8))) (gp0-write g (logior #xE3000000 x (ash y 10))))
  (let* ((x (any-below 20)) (y (any-below 12))) (gp0-write g (logior #xE4000000 (+ 44 x) (ash (+ 36 y) 10))))
  (gp0-write g (logior #xE6000000 (any-below 4)))
  nil)

(defun any-primitive (g)
  "a random polygon, rectangle or line -> its class"
  (declare (type prim g))
  (let* ((class (+ 1 (any-below 3))) (c (logior (ash class 29) (any-below #x20000000)))
         (page (ash (if (= *any-own* 1) (logand (any-below 512) #x1E0) (logior (any-below 512) 16)) 16)))
    (declare (type u32 class c page))
    (case class
      (1 (gp0-write g c)
         (dotimes (i (if (logbitp 27 c) 4 3))
           (when (and (> i 0) (logbitp 28 c)) (gp0-write g (any-below #x1000000)))
           (gp0-write g (any-vertex))
           (when (logbitp 26 c)
             (let ((uv (any-below 65536))) (gp0-write g (logior uv (case i (0 (any-clut)) (1 page) (t 0))))))))
      (2 (gp0-write g (logand c #xF7FFFFFF)) (gp0-write g (any-vertex))       ; bit 27: a polyline
         (when (logbitp 28 c) (gp0-write g (any-below #x1000000)))
         (gp0-write g (any-vertex)))
      (t (gp0-write g c) (gp0-write g (any-vertex))
         (when (logbitp 26 c) (let ((uv (any-below 65536))) (gp0-write g (logior uv (any-clut)))))
         (when (= (bit-field c 27 2) 0) (let* ((w (any-below 50)) (h (any-below 40))) (gp0-write g (logior w (ash h 16)))))))
    class))
