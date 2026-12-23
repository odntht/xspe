;;;; picrows.lisp - pictures whose registers, program and memories change between the lines (src/lib/picrows.lisp), on the software host.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A chip of the test's own: two memories with pages, one without, a register file of two, and two programs. Before each
;;;; line some of it changes at random. As the line begins it is worked out here by a formula; at the picture's end the
;;;; processor's picture and the graphics chip's (src/present/swgrvraster.lisp) are made from what was kept, and each pixel,
;;;; or the hash, is compared. Some pictures change more than there is room for, or ask for too many draws: those are the
;;;; processor's, and have to be right too. Then the same where the picture has only the first half of the memory without pages, and where each
;;;; picture has a size of its own.
;;;; A change that is not marked has to be missed.

(defpackage :picture-rows-test (:use :cl :core :lib :present))
(in-package :picture-rows-test)

(defstruct (dot (:conc-name dot-))
  (cells (make-array 64 :element-type '(unsigned-byte 8) :initial-element 0) :type (simple-array (unsigned-byte 8) (64)))
  (tones (make-array 32 :element-type '(unsigned-byte 16) :initial-element 0) :type (simple-array (unsigned-byte 16) (32)))
  (paint (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0) :type (simple-array (unsigned-byte 8) (16)))
  (add (make-array 2 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (2)))
  (x 0 :type u32) (y 0 :type u32) (shift 0 :type u32) (data 0 :type u32) (rgb 0 :type u32))
(defregs dot
  (cells :count 64 :width 8) (tones :count 32 :width 16) (paint :count 16 :width 8) (add :count 2 :width 8 :storage 32)
  (x :width 4 :storage 32) (y :width 5 :storage 32) (shift :width 6 :storage 32) (data :width 8 :storage 32) (rgb :width 24 :storage 32))
(defisa dot :width 8 :word 8 :state dot :doc "the test's chip")
(definsn dot cell "00000000" (:doc "a cell, moved by the line's shift") (set-reg data (reg cells (logand (+ (reg x) (* 4 (reg y)) (reg shift)) 63))))
(definsn dot painted "00000010" (:doc "its paint, and the first of ADD") (set-reg rgb (logxor (* #x10203 (logand (reg paint (logand (reg data) 15)) 63)) (reg add 0))))
(definsn dot toned "00000011" (:doc "its tone, and the second of ADD") (set-reg rgb (+ (* 256 (reg tones (logand (reg data) 31))) (reg add 1))))

(in-package :isel)
(macrolet ((nodes () (written-pixel-nodes 'core::dot-nodes 'picture-rows-test::dot))) (nodes))
(in-package :picture-rows-test)

(define-executor dot-step dot :illegal dot-illegal)
(defun dot-illegal (cpu insn) (declare (ignore cpu)) (error "no instruction ~X" insn))

;; the machine
(defvar *cells* (make-array 64 :element-type '(unsigned-byte 8) :initial-element 0))
(defvar *tones* (make-array 32 :element-type '(unsigned-byte 16) :initial-element 0))
(defvar *cell-marks* (make-array 8 :element-type '(unsigned-byte 8) :initial-element 0))
(defvar *tone-marks* (make-array 8 :element-type '(unsigned-byte 8) :initial-element 0))
(declaim (type (simple-array (unsigned-byte 8) (8)) *cell-marks* *tone-marks*))
(defvar *shift* 0) (defvar *add0* 0) (defvar *add1* 0) (defvar *mode* 0)
(defvar *wide* 16) (defvar *high* 32) (defvar *sizes* nil "each picture has a size of its own")
(defvar *few* nil "the picture has 9 paints, and no cell asks for another")
(defun paint (i) (when (and *few* (> i 8)) (error "paint ~D is read" i)) (logand (* (+ i 1) 25) 255))

(define-picture-rows dot-rows
  :isa dot :step dot-step :state (make-dot) :size (16 32) :now (*wide* *high*) :x x :y y :colour rgb
  :program (2 k (if (= k 0) 0 (+ 2 *mode*)))
  :values ((shift *shift*) ((add 0) *add0*) ((add 1) *add1*))
  :memories ((cells 64 i (aref *cells* i) :page 8 :marks *cell-marks* :copies 48)
             (tones 32 i (aref *tones* i) :page 4 :marks *tone-marks* :copies 32 :seen (p (= *mode* 1)))
             (paint 16 i (paint i) :words (if *few* 9 16))))
(define-pixel-picture dot-picture :nodes core::dot-nodes :rows dot-rows)

(defvar *seed* 1)
(defun below (n) (setq *seed* (logand (+ (* *seed* 1103515245) 12345) #x7FFFFFFF)) (mod (ash *seed* -8) n))
(defvar *want* (make-array 512 :initial-element 0))
(defun want-line (y)
  (dotimes (x 16)
    (let ((d (aref *cells* (logand (+ x (* 4 y) *shift*) 63))))
      (setf (aref *want* (+ x (* 16 y)))
            (if (= *mode* 0) (logxor (* #x10203 (logand (paint (logand d 15)) 63)) *add0*) (+ (* 256 (aref *tones* (logand d 31))) *add1*))))))
(define-picture-hash want-hash (+ *wide* (ash *high* 16)) (x y) (aref *want* (+ x (* 16 y))))

(defun write-cell (i v) (setf (aref *cells* i) (if (and *few* (logbitp 3 v)) (logandc2 v 7) v)) (mark-picture-page *cell-marks* 8 i))
(defun write-tone (i v) (setf (aref *tones* i) v) (mark-picture-page *tone-marks* 4 i))

(defvar *unmarked* nil)
(defun one-picture (often)
  "a change of each kind before a line, once in OFTEN -> the pixels of the processor's that differ, and what the graphics chip did"
  (when *sizes* (setq *wide* (+ 1 (below 16)) *high* (+ 1 (below 32))))
  (dotimes (y *high*)
    (when (= (below often) 0) (dotimes (k 3) (write-cell (below 64) (below 256))))
    (when (= (below often) 0) (dotimes (k 3) (write-tone (below 32) (below 65536))))
    (when (= (below often) 0) (setq *shift* (below 64)))
    (when (= (below often) 0) (setq *add0* (below 256) *add1* (below 256)))
    (when (= (below often) 0) (setq *mode* (below 2)))
    (when (and *unmarked* (= y 9)) (dotimes (i 64) (setf (aref *cells* i) (logxor (aref *cells* i) 255))))
    (dot-rows-line y) (want-line y))
  (setq *picture-hash-made* 0 *picture-hash-due* 1)
  (let ((made (dot-picture)) (bad 0))
    (dot-rows-finish)
    (dotimes (y *high*) (dotimes (x *wide*) (unless (= (dot-rows-pixel x y) (aref *want* (+ x (* 16 y)))) (incf bad))))
    (values bad (cond ((= made 0) :processor) ((= *picture-hash-made* (want-hash)) :same) (t :other)))))

(defun pictures (often)
  (setq *dot-picture-said* 0)
  (let ((bad 0) (same 0) (other 0) (processor 0) (draws 0) (bands 0))
    (dotimes (n 24)
      (multiple-value-bind (b how) (one-picture often)
        (incf bad b) (ecase how (:same (incf same)) (:other (incf other)) (:processor (incf processor)))
        (setq draws (max draws *dot-rows-draws*) bands (max bands (+ 1 *dot-rows-bands0*)))))
    (format t "a change once in ~D lines: 24 pictures, ~D pixels of the processor's differ; the graphics chip's ~D the same, ~D other, ~D not made; ~D draws and ~D bands at most~%"
            often bad same other processor draws bands)))
(present-open 16 32 2)
(mapc #'pictures '(1000 16 4 2 1))
(setq *few* t)
(dotimes (i 64) (write-cell i (aref *cells* i)))
(format t "the picture has 9 of 16 paints~%")
(mapc #'pictures '(1000 4 2))
(format t "and a size of its own~%")
(setq *sizes* t)
(mapc #'pictures '(1000 4))
(setq *sizes* nil *wide* 17 *high* 32)
(dotimes (n 2) (dotimes (y 32) (dot-rows-line y)))
(format t "17 pixels a line: ~D are made~%" *dot-rows-wide*)
(setq *wide* 0)
(dot-rows-line 0)
(format t "none: ~A~%" (if (= (dot-picture) 0) "no picture" "A PICTURE"))
(setq *few* nil *unmarked* t *wide* 16)
(multiple-value-bind (b how) (one-picture 1000)
  (format t "a change that nobody marked: ~A by the processor's, ~A by the graphics chip's~%" (if (> b 0) "missed" "NOT MISSED") (if (eq how :other) "missed" how)))
