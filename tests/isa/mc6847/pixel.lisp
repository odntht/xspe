;;;; pixel.lisp - the MC6847's pixel from one text (src/isa/mc6847/pixel.lisp), against the text before it.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The judge (tests/grv/judge.lisp) on random pins, a random memory and a random start of the picture: OLD-PIXEL, as
;;;; src/sys/coco and src/sys/mc10 each drew it before they had these rules, the instructions run by VDG-STEP, and their graph
;;;; (DEFINE-PIXEL-NODES). Each of the five instructions left out in turn is missed.

(in-package :isel)

(import '(isa.mc6847:vdg-memory isa.mc6847:vdg-palette isa.mc6847:vdg-row isa.mc6847:vdg-x isa.mc6847:vdg-y isa.mc6847:vdg-rgb
          isa.mc6847:vdg-program isa.mc6847:vdg-step isa.mc6847:vdg-assemble isa.mc6847:+vdg-steps+ isa.mc6847:*vdg-colours*))

(declaim (type isa.mc6847:vdg *vdg*) (type u32 *pins* *start*))
(defvar *vdg* (isa.mc6847:make-vdg))
(defparameter *pins* 0)
(defparameter *start* 0 "where the picture begins")
(defconstant +ram+ #x10000 "where the graph's memory is")
(define-decoder vdg-number isa.mc6847:vdg)

(defmacro vdg-word (memory place)
  (if (core::same-name-p memory 'memory) `(judge-byte (grv "add" (grv "const" :imm +ram+) ,place)) `(grv "cbank" ,place :imm 1)))
(define-pixel-nodes vdg-nodes isa.mc6847:vdg :read vdg-word)

(defvar *vdg-nodes* (make-array (pixel-registers vdg-nodes) :element-type 'u32 :initial-element 0))
(defun lines-a-row ()
  "the mode is the same for a whole picture here, so where a line's bytes begin is its number by the lines that a row has"
  (if (logbitp 7 *pins*) (case (logand (ash *pins* -4) 7) ((6 7) 1) (4 2) (t 3)) 12))
(defun vdg-graph ()
  "the program's graph -> the colour's node"
  (pixel-begin)
  (setf (aref *vdg-nodes* (pixel-register vdg-nodes x)) (judge-x) (aref *vdg-nodes* (pixel-register vdg-nodes y)) (judge-y)
        (aref *vdg-nodes* (pixel-register vdg-nodes row))
        (grv "and" (grv "add" (pixel-const *start*) (grv "mul" (grv "udiv" (judge-y) (pixel-const (lines-a-row))) (pixel-const 32))) (pixel-const #xFFFF)))
  (dotimes (k +vdg-steps+) (vdg-nodes (aref (vdg-program *vdg*) k) *vdg-nodes*))
  (unless (= *pixel-why* 0) (host-write-string "mc6847: the program is no graph, ") (host-write-udec *pixel-why*) (host-newline))
  (aref *vdg-nodes* (pixel-register vdg-nodes rgb)))

(defun vdg-made (x y)
  (declare (type u32 x y))
  (setf (vdg-x *vdg*) x (vdg-y *vdg*) y)
  (dotimes (k +vdg-steps+)
    (let ((w (aref (vdg-program *vdg*) k)))
      (unless (judge-left-out-p (wrap 32 (vdg-number w))) (vdg-step *vdg* w))))
  (vdg-rgb *vdg*))

(defmacro set-colours ()
  `(progn ,@(loop for c in *vdg-colours* for i from 0
                  append `((setf (aref (vdg-palette *vdg*) ,i) ,c) (setf (aref *judge-banks* (+ +gf-bank+ ,i)) ,c)))
          nil))

(defun random-picture (pins base)
  "the chip with PINS, its picture from BASE of the 64 KiB, every byte of them random"
  (declare (type u32 pins base))
  (setq *pins* (logand pins #xF8))
  (setq *start* base)
  (dotimes (i 65536) (let ((b (judge-below 256))) (setf (aref (vdg-memory *vdg*) i) b) (mem-write 8 (+ +ram+ i) b)))
  (set-colours)
  (vdg-assemble *vdg* *pins*)
  nil)

(defun vdg-say ()
  (host-write-string "  the pins ") (host-write-hex *pins* 2) (host-write-string ", the picture from ") (host-write-hex *start* 4) (host-newline)
  nil)

(defun old-colour (i) (declare (type u32 i)) (case i (0 #x00FF00) (1 #xFFFF00) (2 #x0000FF) (3 #xFF0000) (4 #xFFFFFF) (5 #x00FFFF) (6 #xFF00FF) (t #xFF8000)))
(defun old-pixel (x y)
  (declare (type u32 x y))
  (let ((gm (logand (ash *pins* -4) 7)) (set (if (logbitp 3 *pins*) 4 0)))
    (declare (type u32 gm set))
    (flet ((byte-at (row column) (declare (type u32 row column)) (aref (vdg-memory *vdg*) (wrap 16 (+ *start* (* row 32) column)))))
      (cond ((not (logbitp 7 *pins*))
             (let ((b (byte-at (floor y 12) (ash x -3))) (quarter (+ (if (< (logand x 7) 4) 1 0) (if (< (mod y 12) 6) 2 0))))
               (declare (type u32 b quarter))
               (if (logbitp 7 b)
                   (if (logbitp quarter b) (old-colour (logand (ash b -4) 7)) 0)
                   (if (logbitp 6 b) (old-colour set) #x003300))))
            ((= gm 7) (if (logbitp (- 7 (logand x 7)) (byte-at y (ash x -3))) (old-colour set) 0))
            (t (let ((b (byte-at (case gm (6 y) (4 (ash y -1)) (t (floor y 3))) (ash x -3))) (dot (logand (ash x -1) 3)))
                 (declare (type u32 b dot))
                 (old-colour (+ set (logand (ash b (- (- 6 (* 2 dot)))) 3)))))))))

;; *VDG-STATES* and *VDG-LINES*: few.lisp or all.lisp, loaded before
(define-judge mc6847-judge :size (256 192) :states *vdg-states* :lines *vdg-lines*
  :state ((random-picture (judge-below 256) (judge-below 65536)))
  :line ((y) (setf (vdg-row *vdg*) (wrap 16 (+ *start* (* 32 (floor y (lines-a-row)))))))
  :say ((vdg-say))
  :today ((x y) (old-pixel x y))
  :made ((x y) (vdg-made x y))
  :graph ((vdg-graph))
  :without (length (isa-insn-list 'isa.mc6847:vdg)))

(define-entry main "main" () (if (= (mc6847-judge) 0) 0 1))
