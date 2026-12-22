;;;; vsgraphs.lisp - grv graphs of a vertex stage, the same on the guest (grvvs.lisp) and on a device (grvvsdev.lisp).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Inputs 0 to 2 a position, 12 to 15 a colour. Output slot 0 the position by four rows of constant bank 0, slot 1 the
;;;; colour by a constant, slot 2 what no draw here reads, slot 3 inputs as they come and, in its last component, what graph
;;;; 0 makes of two inputs, graph 1 with an arm and a loop, graph 2 with a constant at an address it computes.

(in-package :present)

(defun gvs-c (n) "the constant N, an f32" (declare (type u32 n)) (isel::grv "const" :imm (int-to-f :f32 :rne n)))
(defun gvs-in (k) (declare (type u32 k)) (isel::grv "input" :imm k))
(defun gvs-bank (i) (declare (type u32 i)) (isel::grv "cbank" (isel::grv "const" :imm i) :imm 0))

(defun gvs-bank-word (i)
  "constant bank 0's word I: a matrix that keeps the inputs in view, w about 1, then values of both signs"
  (declare (type u32 i))
  (f32-bits (case i (0 0.625) (1 0.125) (3 0.0625) (4 -0.125) (5 0.6875) (10 0.25) (11 0.5) (12 0.125) (13 0.0625) (15 1.0)
              ((2 6 7 8 9 14) 0.0)
              (t (* 0.125 (float (- (mod (* 37 i) 64) 31) 1.0))))))

(defun gvs-out (s k v) (declare (type u32 s k v)) (isel::grv "output" s v :imm k))

(defun gvs-last (g x y z)
  "output 15 of graph G"
  (declare (type u32 g x y z))
  (cond ((= g 0) (isel::grv "fmax2" x y))
        ((= g 2) (isel::grv "cbank" (isel::grv "and" x (isel::grv "const" :imm 15)) :imm 0))
        (t (let ((then (isel::grv-region-open)) (else 0) (arm 0) (r 0) (v 0) (n 0) (v2 0))
             (declare (type u32 then else arm r v n v2))
             (isel::grv-stage 0 y) (isel::grv-region-close then 1)
             (setq else (isel::grv-region-open))
             (isel::grv-stage 0 z) (isel::grv-region-close else 1)
             (setq arm (isel::grv-out (isel::grv-gamma (isel::grv "flt" x y) then else) 0 isel::+grv-u32+))
             ;; doubled four times
             (setq r (isel::grv-theta-open 2) v (isel::grv-arg r 0 isel::+grv-u32+) n (isel::grv-arg r 1 isel::+grv-u32+)
                   v2 (isel::grv "fmul" v (gvs-c 2)))
             (isel::grv-stage 0 v2) (isel::grv-stage 1 (isel::grv "add" n (isel::grv "const" :imm 1)))
             (isel::grv-stage 2 (isel::grv "ult" n (isel::grv "const" :imm 3)))
             (isel::grv-region-close r 3)
             (isel::grv-stage 0 arm) (isel::grv-stage 1 (isel::grv "const" :imm 0))
             (isel::grv-out (isel::grv-theta r 2) 0 isel::+grv-u32+)))))

(defun gvs-graph (g)
  "graph G made, its root given"
  (declare (type u32 g))
  (isel::grv-reset)
  (let ((s (isel::grv "state0" :imm 0)) (x (gvs-in 0)) (y (gvs-in 1)) (z (gvs-in 2)))
    (declare (type u32 s x y z))
    (dotimes (r 4)
      (setq s (gvs-out s r (isel::grv "fadd" (isel::grv "fadd" (isel::grv "fmul" x (gvs-bank (* 4 r)))
                                                        (isel::grv "fmul" y (gvs-bank (+ (* 4 r) 1))))
                                      (isel::grv "fadd" (isel::grv "fmul" z (gvs-bank (+ (* 4 r) 2)))
                                                 (gvs-bank (+ (* 4 r) 3)))))))
    (dotimes (c 3) (setq s (gvs-out s (+ 4 c) (isel::grv "fmul" (gvs-in (+ 12 c)) (gvs-bank (+ 100 c))))))
    (setq s (gvs-out s 7 (gvs-c 1)))
    (dotimes (c 4)
      (setq s (gvs-out s (+ 8 c) (isel::grv "frsq" (isel::grv "fadd" (isel::grv "fmul" x x) (gvs-c (+ c 1)))))))
    (setq s (gvs-out s 12 (gvs-in 13)))
    (setq s (gvs-out s 13 (gvs-in 12)))
    (setq s (gvs-out s 14 (gvs-in 13)))
    (setq s (gvs-out s 15 (gvs-last g x y z)))
    (isel::grv-root s)))
