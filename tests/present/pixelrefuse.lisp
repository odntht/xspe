;;;; pixelrefuse.lisp - what DEFINE-PIXEL-PICTURE (src/present/pixelpicture.lisp) refuses, and says, on the software host.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A chip of the test's own, one instruction a program: its picture is made, then one by one a program that stores, and a
;;;; register that nothing gives. A value and a memory's word too wide are said once, and both makers take their low bits
;;;; (src/lib/picrows.lisp). A line out of its order is said. A memory of another size than its register file is no picture at all.

(defpackage :pixel-refuse-test (:use :cl :core :lib :present))
(in-package :pixel-refuse-test)

(defstruct (dot (:conc-name dot-))
  (cells (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0) :type (simple-array (unsigned-byte 8) (16)))
  (x 0 :type u32) (y 0 :type u32) (tone 0 :type u32) (spare 0 :type u32) (rgb 0 :type u32))
(defregs dot
  (cells :count 16 :width 8) (x :width 4 :storage 32) (y :width 4 :storage 32) (tone :width 8 :storage 32)
  (spare :width 8 :storage 32) (rgb :width 24 :storage 32))
(defisa dot :width 8 :word 8 :state dot :doc "the test's chip")
(definsn dot shown "00000000" (:doc "a cell and the tone") (set-reg rgb (logior (ash (reg cells (logand (+ (reg x) (reg y)) 15)) 8) (reg tone))))
(definsn dot spared "00000001" (:doc "a register that the picture does not give") (set-reg rgb (reg spare)))
(definsn dot kept "00000010" (:doc "a store") (set-reg cells (reg x) (reg tone)))

(define-executor dot-step dot :illegal dot-illegal)
(defun dot-illegal (cpu insn) (declare (ignore cpu)) (error "no instruction ~X" insn))

(in-package :isel)
(macrolet ((nodes () (written-pixel-nodes 'core::dot-nodes 'pixel-refuse-test::dot))) (nodes))
(in-package :pixel-refuse-test)

(defvar *word* 0)
(defvar *tone* 7)
(defvar *cell* 9)
(define-picture-rows dot-rows
  :isa dot :step dot-step :state (make-dot) :size (16 16) :x x :y y :colour rgb
  :program (1 k *word*) :values ((tone *tone*)) :memories ((cells 16 i (+ *cell* i) :page 4)))
(define-pixel-picture dot-picture :nodes core::dot-nodes :rows dot-rows)

(defun shown (what word tone cell)
  (setq *word* word *tone* tone *cell* cell)
  (dotimes (y 16) (dot-rows-line y))
  (format t "~A: ~A~%" what (if (= (dot-picture) 1) "made" "the processor's")))

(present-open 16 16 2)
(shown "a cell and the tone" 0 7 9)
(shown "a program that stores" 2 7 9)
(shown "a register that nothing gives" 1 7 9)
(shown "a tone of 8 bits" 0 255 9)
(shown "a tone of 9" 0 256 9)
(shown "the same once more" 0 256 9)
(shown "cells up to 255" 0 7 240)
(setq *dot-rows-said* 0)
(shown "cells up to 256" 0 7 241)
(shown "a cell and the tone" 0 7 9)
;; a line that is left out: said once, and the picture ends there
(dolist (last '(3 9)) (dolist (y (list 0 1 last)) (dot-rows-line y)) (format t "lines 0, 1 and ~D: ~D lines~%" last *dot-rows-next*))
(shown "a cell and the tone" 0 7 9)
(dolist (m '((cells 16 i 0) (cells 15 i 0) (cells 16 i 0 :page 6) (cells 16 i 0 :page 2) (cells 16 i 0 :page 4 :copies 3) (cells 16 i 0 :page 4 :words 8)))
  (format t "~A~%" (or (lib::rows-memory-wrong 'dot-rows 'dot m) "right")))
