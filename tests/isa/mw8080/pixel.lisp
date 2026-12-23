;;;; pixel.lisp - a pixel of Midway's 8080 boards from one text (src/isa/mw8080/pixel.lisp), against the text before it.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The judge (tests/grv/judge.lisp) on random memories, with the films on the glass and without: OLD-PIXEL, a dot as
;;;; src/sys/midway8080 drew it before it had these rules, the instructions run by SCREEN-STEP, and their graph
;;;; (DEFINE-PIXEL-NODES). Each of the three instructions left out in turn is missed.

(in-package :isel)

(import '(isa.mw8080:screen-memory isa.mw8080:screen-x isa.mw8080:screen-y isa.mw8080:screen-rgb isa.mw8080:screen-step
          isa.mw8080:screen-insn isa.mw8080:+screen-steps+))

(declaim (type isa.mw8080:screen *screen*) (type u32 *films*))
(defvar *screen* (isa.mw8080:make-screen))
(defparameter *films* 0)
(define-decoder screen-number isa.mw8080:screen)
(defconstant +picture+ #x10000 "where the graph's memory is")

(defun old-colour (x y)
  (declare (type u32 x y))
  (if (= *films* 0)
      #xFFFFFF
      (cond
        ((and (>= y 32) (< y 64)) #xFF3838)
        ((and (>= y 184) (< y 240)) #x38FF58)
        ((and (>= y 240) (>= x 16) (< x 134)) #x38FF58)
        (t #xFFFFFF))))
(defun old-pixel (x y)
  "byte I of column X has the dots from 255 - 8 I upwards, its lowest bit the lowest dot"
  (declare (type u32 x y))
  (let* ((i (floor (- 255 y) 8)) (b (- (- 255 (* i 8)) y)))
    (declare (type u32 i b))
    (if (logbitp b (aref (screen-memory *screen*) (+ (* x 32) i))) (old-colour x y) 0)))

(defmacro screen-word (memory place) (declare (ignore memory)) `(judge-byte (grv "add" (grv "const" :imm +picture+) ,place)))
(define-pixel-nodes screen-nodes isa.mw8080:screen :read screen-word)
(defvar *screen-nodes* (make-array (pixel-registers screen-nodes) :element-type 'u32 :initial-element 0))
(defun screen-graph ()
  "the program's graph -> the colour's node"
  (pixel-begin)
  (setf (aref *screen-nodes* (pixel-register screen-nodes x)) (judge-x) (aref *screen-nodes* (pixel-register screen-nodes y)) (judge-y))
  (dotimes (k +screen-steps+) (screen-nodes (screen-insn k *films*) *screen-nodes*))
  (unless (= *pixel-why* 0) (host-write-string "mw8080: the program is no graph, ") (host-write-udec *pixel-why*) (host-newline))
  (aref *screen-nodes* (pixel-register screen-nodes rgb)))

(defun screen-made (x y)
  (declare (type u32 x y))
  (setf (screen-x *screen*) x (screen-y *screen*) y)
  (dotimes (k +screen-steps+)
    (let ((w (screen-insn k *films*)))
      (declare (type u32 w))
      (unless (judge-left-out-p (wrap 32 (screen-number w))) (screen-step *screen* w))))
  (screen-rgb *screen*))

(defun random-picture ()
  (setq *films* (judge-below 2))
  (dotimes (i 8192)
    (let ((b (judge-below 256)))
      (setf (aref (screen-memory *screen*) i) b)
      (mem-write 8 (+ +picture+ i) b)))
  nil)

;; *SCREEN-STATES* and *SCREEN-LINES*: few.lisp or all.lisp, loaded before
(define-judge mw8080-judge :size (224 256) :states *screen-states* :lines *screen-lines*
  :state ((random-picture))
  :say ((host-write-string "  films ") (host-write-udec *films*) (host-newline))
  :today ((x y) (old-pixel x y))
  :made ((x y) (screen-made x y))
  :graph ((screen-graph))
  :without (length (isa-insn-list 'isa.mw8080:screen)))

(define-entry main "main" () (if (= (mw8080-judge) 0) 0 1))
