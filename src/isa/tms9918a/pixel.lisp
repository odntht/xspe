;;;; pixel.lisp - a pixel of the TMS9918A's picture as a program of instructions.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The chip makes 256 x 192 pixels out of 16 KiB of its own memory. A line has a background, which the mode bits M1 to M3
;;;; choose, and up to four sprites, the first one uppermost. A pixel is a function of its place, the line's registers and
;;;; the memory, in six steps: the background's colour number, sprite 0 to sprite 3, the colour.
;;;;
;;;; The line's registers are what the chip works out before it draws the line: where its row of names begins, where its
;;;; patterns and colours lie, and for each sprite on the line its place, its colour and its row of the pattern, a bit a
;;;; pixel. The machine's processor has to look for the sprites in any case, since the status register tells of a fifth one
;;;; and of two that meet (src/dev/video/tms9918).
;;;;
;;;; An instruction's word is its step's number in the upper four bits; for step 0 the lower four are the mode, for a
;;;; sprite's the sprite. From the same bodies come the processor's code (VDP-STEP) and a graphics chip's graph
;;;; (DEFINE-PIXEL-NODES).
;;;;
;;;; [TMS9918A-DM] has the four modes and the sprites, [TMS9918A-SY] what the chip makes of two or three mode bits together:
;;;; with M3, text and multicolour have a pattern table for each third of the screen, as graphics II has; with M1 and M2
;;;; the memory is not read at all.

(in-package :isa.tms9918a)

(defconstant +vdp-steps+ 6 "the instructions of a line's program")
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defconstant +graphics-1+ 0)
  (defconstant +graphics-2+ 1)
  (defconstant +multicolour+ 2)
  (defconstant +text+ 3)
  (defconstant +blank+ 4)
  (defconstant +bars+ 5))

(defstruct (vdp (:conc-name vdp-))
  (memory (make-array 16384 :element-type '(unsigned-byte 8) :initial-element 0) :type (simple-array (unsigned-byte 8) (16384)))
  (palette (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (16)))
  (x 0 :type u32) (y 0 :type u32)
  (names 0 :type u32) (patterns 0 :type u32) (colours 0 :type u32) (third 0 :type u32)
  (pattern-mask 0 :type u32) (colour-mask 0 :type u32) (ink 0 :type u32) (ground 0 :type u32)
  (place (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (4)))
  (bits (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (4)))
  (paint (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (4)))
  (index 0 :type u32) (taken 0 :type u32) (rgb 0 :type u32))

(defregs vdp
  (memory :count 16384 :width 8 :doc "the chip's own")
  (palette :count 16 :width 24 :storage 32 :doc "the colours by their numbers, #xRRGGBB")
  (x :width 8 :storage 32) (y :width 8 :storage 32)
  (names :width 14 :storage 32 :doc "the line's first name")
  (patterns :width 14 :storage 32 :doc "the line's row of name 0's pattern") (colours :width 14 :storage 32 :doc "name 0's colours; in graphics II the line's row of them")
  (third :width 10 :storage 32 :doc "with M3: 256 for each third of the screen above the line")
  (pattern-mask :width 10 :storage 32 :doc "the bits of a name and its third that R4 lets through") (colour-mask :width 10 :storage 32 :doc "graphics II: and R3")
  (ink :width 4 :storage 32 :doc "text's colour") (ground :width 4 :storage 32 :doc "the backdrop: colour 0 lets it through")
  (place :count 4 :width 9 :storage 32 :doc "a sprite's left edge and 32: it may begin left of the screen")
  (bits :count 4 :width 32 :doc "its row, the leftmost pixel in bit 31, drawn as large as it is shown") (paint :count 4 :width 4 :storage 32 :doc "its colour")
  (index :width 4 :storage 32 :doc "the pixel's colour number") (taken :width 1 :storage 32 :doc "1: a sprite has it")
  (rgb :width 24 :storage 32))

(defisa vdp :width 8 :word 8 :endian :big :state vdp
  :doc "the TMS9918A's pixel: a step's number, then the mode or the sprite")

(defmacro vram (place) `(reg memory (logand ,place #x3FFF)))
(defmacro pattern (name) "the line's row of pattern NAME, a name and its third" `(+ (reg patterns) (* 8 (logand ,name (reg pattern-mask)))))
(defmacro lit (byte dot) "is dot DOT of a pattern's BYTE set, the leftmost dot 0?" `(= (logand (ash ,byte (- (- 7 ,dot))) 1) 1))
(defmacro background (n) "the pixel is the background's, of colour N" `(progn (set-reg index ,n) (set-reg taken 0)))
(defmacro shown (n) "colour N, or the backdrop for 0" `(let ((n ,n)) (if (= n 0) (reg ground) n)))

(definsn vdp graphics-1 "0000 0000" (:doc "32 names a row, each with 8 rows of 8 dots; two colours for 8 names")
  (let* ((name (vram (+ (reg names) (ash (reg x) -3)))) (dots (vram (+ (reg patterns) (* 8 name)))) (pair (vram (+ (reg colours) (ash name -3)))))
    (background (shown (if (lit dots (logand (reg x) 7)) (ash pair -4) (logand pair 15))))))
(definsn vdp graphics-2 "0000 0001" (:doc "as many patterns for each third of the screen, and two colours for each of their rows")
  (let* ((name (logior (reg third) (vram (+ (reg names) (ash (reg x) -3))))) (dots (vram (pattern name))) (pair (vram (+ (reg colours) (* 8 (logand name (reg colour-mask)))))))
    (background (shown (if (lit dots (logand (reg x) 7)) (ash pair -4) (logand pair 15))))))
(definsn vdp multicolour "0000 0010" (:doc "a pattern's byte is the colours of two blocks, each 4 dots wide")
  (let ((pair (vram (pattern (logior (reg third) (vram (+ (reg names) (ash (reg x) -3))))))))
    (background (shown (if (= (logand (reg x) 4) 0) (ash pair -4) (logand pair 15))))))
(definsn vdp text "0000 0011" (:doc "40 names a row of 6 dots each, 8 dots of backdrop at each side; one colour")
  (let* ((inside (and (>= (reg x) 8) (< (reg x) 248))) (dot (if inside (- (reg x) 8) 0))
         (dots (vram (pattern (logior (reg third) (vram (+ (reg names) (floor dot 6))))))))
    (background (if (and inside (lit dots (mod dot 6))) (reg ink) (reg ground)))))
(definsn vdp blank "0000 0100" (:doc "the display is off") (background (reg ground)))
(definsn vdp bars "0000 0101" (:doc "M1 and M2 together: 40 columns, 4 dots of text's colour and 2 of backdrop, whatever the memory has")
  (background (if (and (>= (reg x) 8) (< (reg x) 248) (< (mod (- (reg x) 8) 6) 4)) (reg ink) (reg ground))))

(defmacro define-sprites (&rest names)
  "one instruction a sprite of the line"
  `(progn ,@(loop for name in names for k from 0
                  collect `(definsn vdp ,name ,(format nil "0001 00~2,'0B" k)
                             (:doc "a sprite's dot, unless one above it has the pixel; one of colour 0 lets the next be seen")
                             (let* ((d (- (+ (reg x) 32) (reg place ,k)))
                                    (here (and (= (reg taken) 0) (/= (reg paint ,k) 0) (>= d 0) (< d 32) (= (logand (ash (reg bits ,k) (- (- 31 (logand d 31)))) 1) 1))))
                               (set-reg index (if here (reg paint ,k) (reg index)))
                               (set-reg taken (if here 1 (reg taken))))))))
(define-sprites sprite-0 sprite-1 sprite-2 sprite-3)

(definsn vdp colour "0010 0000" (:doc "the colour of the number") (set-reg rgb (reg palette (reg index))))

(defun vdp-insn (k mode)
  "instruction K of the program of a line in MODE"
  (declare (type u32 k mode))
  (if (= k 0) mode (if (= k 5) #x20 (+ #x10 (- k 1)))))

(defun vdp-illegal (cpu insn)
  (declare (type vdp cpu) (type (unsigned-byte 8) insn) (ignore cpu))
  (host-write-string "tms9918: no instruction of a pixel has the word ") (host-write-hex insn 2) (host-newline)
  nil)
(define-executor vdp-step vdp :illegal vdp-illegal)
