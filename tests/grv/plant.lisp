;;;; plant.lisp - the switch of the faults that plant.py plants: MUT-IF, MUT-DO and MUT-KEY hold one each, *FAULT* says which is on.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; plant.py loads it before the first file that it plants in, never a machine or a test.

(defpackage :plant (:use :cl) (:export #:*fault* #:mut-if #:mut-key #:mut-do))
(in-package :plant)

(declaim (type (unsigned-byte 32) *fault*))
(defparameter *fault* 0 "the number of the fault that is on, 0: none")

(defmacro mut-if (id other same) `(if (= *fault* ,id) ,other ,same))
(defmacro mut-do (id form) "FORM, not done where the fault is on" `(if (= *fault* ,id) nil ,form))
(defmacro mut-key (key &rest labels)
  "a CASE's KEY; LABELS ((id label) ...): with the fault ID on, a key that is LABEL is one that no clause names"
  (if (null labels)
      key
      `(let ((k (core:wrap 32 ,key)))
         (declare (type (unsigned-byte 32) k))
         (cond ,@(loop for (id label) in labels collect `((and (= *fault* ,id) (= k ,label)) #xFFFFFFF0)) (t k)))))
