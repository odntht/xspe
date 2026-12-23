;;;; pixel.lisp - a pixel of the picture of Midway's 8080 boards as a program of instructions.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The board has no video chip: its logic shifts 7 KiB of memory out, a bit a dot, 224 lines of 32 bytes. The monitor
;;;; stands on its side, so a line is a column of the picture, its first dot at the bottom. A pixel is a function of its
;;;; place, that memory and what lies on the glass, in two steps: its byte, and the colour of its bit.
;;;;
;;;; An instruction's word is its step's number in the upper four bits; bit 0 says whether strips of coloured film lie on
;;;; the glass. From the same bodies come the processor's code (SCREEN-STEP) and a graphics chip's graph
;;;; (DEFINE-PIXEL-NODES).

(in-package :isa.mw8080)

(defconstant +screen-width+ 224)
(defconstant +screen-height+ 256)
(defconstant +screen-bytes+ 7168)
(defconstant +screen-steps+ 2 "the instructions of a picture's program")

(defstruct (screen (:conc-name screen-))
  (memory (make-array 8192 :element-type '(unsigned-byte 8) :initial-element 0) :type (simple-array (unsigned-byte 8) (8192)))
  (x 0 :type u32) (y 0 :type u32) (data 0 :type u32) (rgb 0 :type u32))

(defregs screen
  (memory :count 8192 :width 8 :doc "the picture's 7 KiB, and 1 KiB that no pixel reads: X has 8 bits, the picture 224 columns")
  (x :width 8 :storage 32) (y :width 8 :storage 32)
  (data :width 8 :storage 32 :doc "the pixel's byte") (rgb :width 24 :storage 32))

(defisa screen :width 8 :word 8 :endian :big :state screen
  :doc "a pixel of Midway's 8080 boards: a step's number, then whether films lie on the glass")

(definsn screen fetch "0000 --- -" (:doc "the byte of the pixel's column, 32 bytes from the bottom up")
  (set-reg data (reg memory (+ (* 32 (reg x)) (ash (- 255 (reg y)) -3)))))

(defmacro dot (colour)
  "COLOUR where the pixel's bit is set, the lowest bit the lowest dot; else black"
  `(set-reg rgb (if (= (logand (ash (reg data) (- (logand (- 255 (reg y)) 7))) 1) 1) ,colour 0)))

(definsn screen white "0001 --- 0" (:doc "a lit dot is white")
  (dot #xFFFFFF))
(definsn screen films "0001 --- 1"
  (:doc "a lit dot has the colour of the film over it: a red strip high up, a green one low down, and a green piece at the bottom")
  (let ((x (reg x)) (y (reg y)))
    (dot (cond ((and (>= y 32) (< y 64)) #xFF3838)
               ((and (>= y 184) (< y 240)) #x38FF58)
               ((and (>= y 240) (>= x 16) (< x 134)) #x38FF58)
               (t #xFFFFFF)))))

(defun screen-insn (k films)
  "instruction K of the program of a picture, FILMS 1 with the coloured strips"
  (declare (type u32 k films))
  (logior (ash k 4) (logand films 1)))

(defun screen-illegal (cpu insn)
  (declare (type screen cpu) (type (unsigned-byte 8) insn) (ignore cpu))
  (host-write-string "mw8080: no instruction of a pixel has the word ") (host-write-hex insn 2) (host-newline)
  nil)
(define-executor screen-step screen :illegal screen-illegal)

(defun screen-pixel (screen x y films)
  "the pixel at X, Y of SCREEN's memory by its program, #xRRGGBB"
  (declare (type screen screen) (type u32 x y films))
  (setf (screen-x screen) x (screen-y screen) y)
  (dotimes (k +screen-steps+) (screen-step screen (screen-insn k films)))
  (screen-rgb screen))
