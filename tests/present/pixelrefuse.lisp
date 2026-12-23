;;;; pixelrefuse.lisp - what DEFINE-PIXEL-PICTURE (src/present/pixelpicture.lisp) refuses, and says, on the software host.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A chip of the test's own, one instruction a program: its picture is made, then one by one a program that stores, a
;;;; register that nothing gives, a value and a memory's word too wide, and a memory too small. After a refusal that is of
;;;; the values the same program makes its picture again.

(defpackage :pixel-refuse-test (:use :cl :core :present))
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

(in-package :isel)
(macrolet ((nodes () (written-pixel-nodes 'core::dot-nodes 'pixel-refuse-test::dot))) (nodes))
(in-package :pixel-refuse-test)

(defvar *word* 0)
(defvar *tone* 7)
(defvar *cell* 9)
(define-pixel-picture dot-picture
  :nodes core::dot-nodes :size (16 16) :x x :y y
  :program (1 k *word*) :values ((tone *tone*)) :memories ((cells 16 i (+ *cell* i))) :colour rgb)

(defun shown (what word tone cell)
  (setq *word* word *tone* tone *cell* cell)
  (format t "~A: ~A~%" what (if (= (dot-picture) 1) "made" "the processor's")))

(present-open 16 16 2)
(shown "a cell and the tone" 0 7 9)
(shown "a program that stores" 2 7 9)
(shown "a register that nothing gives" 1 7 9)
(shown "a tone of 8 bits" 0 255 9)
(shown "a tone of 9" 0 256 9)
(shown "the same once more" 0 256 9)
(shown "cells up to 255" 0 7 240)
(setq *dot-picture-said* 0)
(shown "cells up to 256" 0 7 241)
(shown "a cell and the tone" 0 7 9)
(format t "16 cells: ~A~%15 cells: ~A~%" (present::pixel-memory-short 'dot-picture 'dot 'cells 16)
        (present::pixel-memory-short 'dot-picture 'dot 'cells 15))
