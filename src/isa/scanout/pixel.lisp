;;;; pixel.lisp - a pixel of a frame buffer in memory as a program of instructions.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A machine whose program, or whose graphics chip, leaves finished pixels in memory has a display controller that reads
;;;; them line by line: so many pixels from one line to the next, each in one format. A pixel is a function of its place,
;;;; the stride and that memory, in two steps: its bits, and their colour.
;;;;
;;;; The memory begins with the picture's first pixel; where that lies in the machine is the machine's to know, and so is
;;;; which numbers its controller has for the formats. The memory is given as words of 32 bits, whose lower half comes first.
;;;;
;;;; An instruction's word is its step's number in the upper four bits and in the lower four, for step 0, whether a pixel has
;;;; 16 bits, for step 1 the format. From the same bodies come the processor's code (SCAN-STEP) and a graphics chip's graph
;;;; (DEFINE-PIXEL-NODES).

(in-package :isa.scanout)

(defconstant +scan-steps+ 2 "the instructions of a picture's program")
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defconstant +blank+ 0 "the controller is off, or has no such format")   ; the numbers are src/dev/video/fb's, which has no 4
  (defconstant +xrgb8888+ 1)
  (defconstant +rgb565+ 3)
  (defconstant +rgb444+ 4)
  (defconstant +scan-room+ 524288 "the words that a picture may take: 640 x 480 of 32 bits a pixel, and more"))

(defstruct (scan (:conc-name scan-))
  (memory (make-array 524288 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (524288)))
  (x 0 :type u32) (y 0 :type u32) (stride 0 :type u32) (data 0 :type u32) (rgb 0 :type u32))

(defregs scan
  (memory :count 524288 :width 32 :doc "from the picture's first pixel on")
  (x :width 12 :storage 32) (y :width 12 :storage 32)
  (stride :width 20 :storage 32 :doc "pixels from a line to the next; a larger one leaves only the first line in the memory")
  (data :width 32 :doc "the pixel as it lies in memory") (rgb :width 24 :storage 32))

(defisa scan :width 8 :word 8 :endian :big :state scan
  :doc "a pixel of a frame buffer: a step's number, then the size or the format")

(defmacro place () "the pixel's number, counted from the first one" `(+ (* (reg y) (reg stride)) (reg x)))
;; what a display controller shows past the memory that a picture may take is not known here: black is our choice
(defmacro word (n) "word N of the memory, 0 past its end" `(let ((i ,n)) (if (< i 524288) (reg memory i) 0)))
(defmacro channel (n at) "the N bits of the pixel from bit AT on, widened to 8 by their own upper bits"
  `(let ((v (logand (ash (reg data) (- ,at)) ,(- (ash 1 n) 1)))) (logior (ash v ,(- 8 n)) (ash v ,(- 8 (* 2 n))))))
(defmacro colour (r g b) `(set-reg rgb (logior (ash ,r 16) (ash ,g 8) ,b)))

(definsn scan words "0000 0000" (:doc "a pixel has 32 bits") (set-reg data (word (place))))
(definsn scan halves "0000 0001" (:doc "two pixels a word, the left one in its lower half")
  (let ((n (place))) (set-reg data (logand (ash (word (ash n -1)) (- (* 16 (logand n 1)))) #xFFFF))))

(definsn scan blank "0001 0000" (:doc "black, whatever the memory holds") (set-reg rgb 0))
(definsn scan xrgb8888 "0001 0001" (:doc "8 bits a colour, blue the lowest; the upper 8 say nothing") (set-reg rgb (logand (reg data) #xFFFFFF)))
(definsn scan rgb565 "0001 0011" (:doc "5, 6 and 5 bits, blue the lowest") (colour (channel 5 11) (channel 6 5) (channel 5 0)))
(definsn scan rgb444 "0001 0100" (:doc "4 bits a colour, blue the lowest; the upper 4 say nothing") (colour (channel 4 8) (channel 4 4) (channel 4 0)))

(defun scan-insn (k format)
  "instruction K of the program of a picture in FORMAT"
  (declare (type u32 k format))
  (if (= k 0) (if (= format +xrgb8888+) 0 1) (logior #x10 format)))
(defun scan-words (format n)
  "how many words of memory N pixels of a picture in FORMAT take"
  (declare (type u32 format n))
  (cond ((= format +blank+) 0) ((= format +xrgb8888+) n) (t (ash (+ n 1) -1))))

(defun scan-illegal (cpu insn)
  (declare (type scan cpu) (type (unsigned-byte 8) insn) (ignore cpu))
  (host-write-string "scanout: no instruction of a pixel has the word ") (host-write-hex insn 2) (host-newline)
  nil)
(define-executor scan-step scan :illegal scan-illegal)
