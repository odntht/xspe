;;;; pixel.lisp - a pixel of the MC6847's picture as a program of instructions.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The chip makes 256 x 192 pixels out of up to 6 KiB of its machine's memory, the pins A/G, GM2 to GM0 and CSS saying
;;;; how. A pixel is a function of its place, those pins and the memory, in four steps: where its byte lies, the byte, the
;;;; number of its colour, the colour.
;;;;
;;;; An instruction's word is its step's number above the pins as one byte: A/G in bit 7, GM2 to GM0 in bits 6 to 4, CSS in
;;;; bit 3. So the pins choose the instruction as an opcode does, and a picture's program is VDG-ASSEMBLE's of that byte.
;;;; From the same bodies come the processor's code (VDG-STEP) and a graphics chip's graph (DEFINE-PIXEL-NODES).
;;;;
;;;; The rules are as the two machines that have the chip drew it before (src/sys/coco, src/sys/mc10), and no more: a cell
;;;; of text shows its background and no letter, and the modes 0, 1, 3 and 5 have the rows of mode 2.

(in-package :isa.mc6847)

(defconstant +vdg-width+ 256)
(defconstant +vdg-height+ 192)
(defconstant +vdg-steps+ 4 "the instructions of a picture's program")

(defstruct (vdg (:conc-name vdg-))
  (memory (make-array 65536 :element-type '(unsigned-byte 8) :initial-element 0) :type (simple-array (unsigned-byte 8) (65536)))
  (palette (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (16)))
  (base 0 :type u32) (x 0 :type u32) (y 0 :type u32)
  (at 0 :type u32) (data 0 :type u32) (index 0 :type u32) (rgb 0 :type u32)
  (program (make-array 4 :element-type '(unsigned-byte 16) :initial-element 0) :type (simple-array (unsigned-byte 16) (4))))

(defregs vdg
  (memory :count 65536 :width 8 :doc "what the chip can address")
  (palette :count 16 :width 24 :storage 32 :doc "the colours by their numbers, #xRRGGBB: *VDG-COLOURS*")
  (base :width 16 :storage 32 :doc "where the picture begins")
  (x :width 8 :storage 32) (y :width 8 :storage 32)
  (at :width 16 :storage 32 :doc "where the pixel's byte lies") (data :width 8 :storage 32 :doc "the byte")
  (index :width 4 :storage 32 :doc "its colour's number") (rgb :width 24 :storage 32))

(defisa vdg :width 8 :word 16 :endian :big :state vdg
  :doc "the MC6847's pixel, [MC6847] \"Display modes\": a step's number, then the pins")

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *vdg-colours*
    '(#x00FF00 #xFFFF00 #x0000FF #xFF0000 #xFFFFFF #x00FFFF #xFF00FF #xFF8000 #x000000 #x003300)
    "green, yellow, blue, red, buff, cyan, magenta, orange, black, and the dark green of a cell of text")
  (defconstant +black+ 8)
  (defconstant +dark-green+ 9))

(defun vdg-colour (i)
  "the colour number I, #xRRGGBB; 0 for the numbers that no step gives"
  (declare (type u32 i))
  (macrolet ((colours () `(case i ,@(loop for c in *vdg-colours* for n from 0 collect (list n c)) (t 0)))) (colours)))

(defmacro define-rows (name pins lines)
  `(definsn vdg ,name ,(format nil "00000000 ~A" pins)
     (:doc ,(format nil "where the pixel's byte lies: 32 bytes a row, a row ~D line~:P high" lines))
     (set-reg at (wrap 16 (+ (reg base) (* 32 (floor (reg y) ,lines)) (ash (reg x) -3))))))
(define-rows rows-text "0 --- - ---" 12)
(define-rows rows-1 "1 11- - ---" 1)
(define-rows rows-2 "1 100 - ---" 2)
(define-rows rows-3 "1 0-- - ---" 3)
(define-rows rows-3-mode-5 "1 101 - ---" 3)

(definsn vdg fetch "00000001 - --- - ---" (:doc "the byte of the machine's memory")
  (set-reg data (reg memory (reg at))))

(definsn vdg cell "00000010 0 --- css:1 ---"
  (:doc "a cell of text: its background; with bit 7 a block of four quarters, bits 6 to 4 the colour of those lit by bits 3 to 0")
  (let* ((d (reg data)) (quarter (+ (if (< (logand (reg x) 7) 4) 1 0) (if (< (mod (reg y) 12) 6) 2 0))))
    (set-reg index (if (logbitp 7 d)
                       (if (= (logand (ash d (- quarter)) 1) 1) (logand (ash d -4) 7) +black+)
                       (if (logbitp 6 d) (ash css 2) +dark-green+)))))
(definsn vdg two-colours "00000010 1 111 css:1 ---" (:doc "a bit a pixel, the leftmost first: lit, or black")
  (set-reg index (if (= (logand (ash (reg data) (- (- 7 (logand (reg x) 7)))) 1) 1) (ash css 2) +black+)))
(definsn vdg four-colours "00000010 1 gm:3!111 css:1 ---" (:doc "two bits a pixel of two dots")
  (set-reg index (logior (ash css 2) (logand (ash (reg data) (- (- 6 (* 2 (logand (ash (reg x) -1) 3))))) 3))))

(definsn vdg colour "00000011 - --- - ---" (:doc "the colour of the number")
  (set-reg rgb (reg palette (reg index))))

(defun vdg-illegal (cpu insn)
  (declare (type vdg cpu) (type (unsigned-byte 16) insn) (ignore cpu))
  (host-write-string "mc6847: no instruction of a pixel has the word ") (host-write-hex insn 4) (host-newline)
  nil)
(define-executor vdg-step vdg :illegal vdg-illegal)

(defun vdg-insn (k pins)
  "instruction K of the program of a picture with the byte PINS"
  (declare (type u32 k pins))
  (logior (ash k 8) (logand pins #xF8)))

(defun vdg-assemble (vdg pins)
  "the program of a picture with the byte PINS"
  (declare (type vdg vdg) (type u32 pins))
  (dotimes (k +vdg-steps+) (setf (aref (vdg-program vdg) k) (vdg-insn k pins)))
  nil)
