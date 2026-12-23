;;;; pixel.lisp - the MC6847's pixel from one text (src/isa/mc6847/pixel.lisp), against the two machines that have the chip.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The judge (tests/grv/judge.lisp) on random pins, a random memory and a random start of the picture: today's pixel of
;;;; src/sys/coco/vdg.lisp and src/sys/mc10/vdg.lisp, the instructions run by VDG-STEP, and their graph (DEFINE-PIXEL-NODES).
;;;; Each of the ten instructions left out in turn is missed.

(in-package :isel)

(import '(isa.mc6847:vdg-memory isa.mc6847:vdg-palette isa.mc6847:vdg-base isa.mc6847:vdg-x isa.mc6847:vdg-y isa.mc6847:vdg-rgb
          isa.mc6847:vdg-program isa.mc6847:vdg-step isa.mc6847:vdg-assemble isa.mc6847:+vdg-steps+ isa.mc6847:*vdg-colours*))

(declaim (type isa.mc6847:vdg *vdg*) (type u32 *pins* *ram*))
(defvar *vdg* (isa.mc6847:make-vdg))
(defparameter *pins* 0)
(defparameter *ram* 0 "where the machine's memory is")
(define-decoder vdg-number isa.mc6847:vdg)

(defmacro vdg-word (memory place)
  (if (core::same-name-p memory 'memory) `(judge-byte (grv "add" (grv "const" :imm *ram*) ,place)) `(grv "cbank" ,place :imm 1)))
(define-pixel-nodes vdg-nodes isa.mc6847:vdg :read vdg-word)

(defvar *vdg-nodes* (make-array (pixel-registers vdg-nodes) :element-type 'u32 :initial-element 0))
(defun vdg-graph ()
  "the program's graph -> the colour's node"
  (pixel-begin)
  (setf (aref *vdg-nodes* (pixel-register vdg-nodes x)) (judge-x) (aref *vdg-nodes* (pixel-register vdg-nodes y)) (judge-y)
        (aref *vdg-nodes* (pixel-register vdg-nodes base)) (pixel-const (vdg-base *vdg*)))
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

(defun random-picture (pins base ram)
  "the chip with PINS, its picture from BASE of the 64 KiB at RAM, every byte of them random"
  (declare (type u32 pins base ram))
  (setq *pins* (logand pins #xF8) *ram* ram)
  (setf (vdg-base *vdg*) base)
  (dotimes (i 65536) (let ((b (judge-below 256))) (setf (aref (vdg-memory *vdg*) i) b) (mem-write 8 (+ ram i) b)))
  (set-colours)
  (vdg-assemble *vdg* *pins*)
  nil)

(defun vdg-say ()
  (host-write-string "  the pins ") (host-write-hex *pins* 2) (host-write-string ", the picture from ") (host-write-hex (vdg-base *vdg*) 4) (host-newline)
  nil)

;; *VDG-STATES* and *VDG-LINES*: few.lisp or all.lisp, loaded before
(define-judge coco-judge :size (256 192) :states *vdg-states* :lines *vdg-lines*
  :state ((random-picture (judge-below 256) (judge-below 65536) sys.coco:+ram+)
          (setf sys.coco:*vdg-ctrl* *pins* sys.coco:*sam-vbase* (vdg-base *vdg*)))
  :say ((vdg-say))
  :today ((x y) (sys.coco:vdg-pixel x y))
  :made ((x y) (vdg-made x y))
  :graph ((vdg-graph))
  :without (length (isa-insn-list 'isa.mc6847:vdg)))
;; its latch has the same pins in other places, and no start
(define-judge mc10-judge :size (256 192) :states *vdg-states* :lines *vdg-lines*
  :state ((random-picture (judge-below 256) 0 sys.mc10:+ram+)
          (setf sys.mc10:*vdg-latch* (logior (ash (logand *pins* #x80) -2) (ash (logand *pins* #x70) -2) (ash (logand *pins* #x08) 3))))
  :say ((vdg-say))
  :today ((x y) (sys.mc10:vdg-pixel x y))
  :made ((x y) (vdg-made x y))
  :graph ((vdg-graph))
  :without (length (isa-insn-list 'isa.mc6847:vdg)))

(define-entry main "main" () (if (= (+ (coco-judge) (mc10-judge)) 0) 0 1))
