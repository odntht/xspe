;;;; pixel.lisp - the TMS9918A's lines and its pixel's instructions (src/dev/video/tms9918, src/isa/tms9918a), against another text of the same rules.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The judge (tests/grv/judge.lisp) on random registers and a random memory, with sprites near one another: the pixel as
;;;; before.lisp draws it, the instructions run by VDP-STEP on what TMS-LINE kept, and their graph (DEFINE-PIXEL-NODES), whose
;;;; registers are the line's row. Each instruction left out in turn is missed. In every second picture the registers and
;;;; the memory change between the lines. The status register, which tells of a fifth sprite on a line and of two that
;;;; meet, is compared after each line; in some the frame flag is set.
;;;;
;;;; The judge gives the instructions the memory as it is. What TMS-ROWS keeps of it, the pages that TMS-SEES names, is judged
;;;; by whole pictures of the processor's, whose mode changes on the way too.

(in-package :isel)

(import '(dev.video.tms9918:*tms-vram* dev.video.tms9918:*tms-regs* dev.video.tms9918:*tms-status* dev.video.tms9918:*tms-palette*
          dev.video.tms9918:tms-line dev.video.tms9918:tms-pixel dev.video.tms9918::*tms-marks* dev.video.tms9918::*tms-mode* dev.video.tms9918::*tms-rows-rows*
          isa.tms9918a:vdp-step isa.tms9918a:vdp-insn isa.tms9918a:+vdp-steps+ isa.tms9918a::vdp-memory isa.tms9918a::vdp-palette))

(declaim (type isa.tms9918a:vdp *vdp*) (type u32 *changes* *status-differs* *meet* *fifth*))
(defvar *vdp* (isa.tms9918a:make-vdp))
(defparameter *changes* 0 "1: this picture changes between its lines")
(defparameter *status-differs* 0) (defparameter *meet* 0) (defparameter *fifth* 0)
(define-decoder vdp-number isa.tms9918a:vdp)
(defconstant +vram+ #x10000 "where the graph's memory is")

(defmacro vdp-word (memory place)
  (if (core::same-name-p memory 'memory) `(judge-byte (grv "add" (grv "const" :imm +vram+) ,place)) `(grv "cbank" ,place :imm 1)))
(define-pixel-nodes vdp-nodes isa.tms9918a:vdp :read vdp-word)
(defvar *vdp-nodes* (make-array (pixel-registers vdp-nodes) :element-type 'u32 :initial-element 0))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *row* (getf (cdr (assoc 'dev.video.tms9918:tms-rows lib::*picture-rows*)) :values) "the registers of a line's row, after its band")
  (defun row-register (r) (if (consp r) r (list r))))
(defmacro row-nodes ()
  "each register's node is the word of the constant bank where the line puts it: past the palette"
  `(progn ,@(loop for r in *row* for i from 0
                  collect `(setf (aref *vdp-nodes* (pixel-register vdp-nodes ,@(row-register r))) (grv "cbank" (pixel-const ,(+ 16 i)) :imm 1)))))
(defmacro row-taken ()
  `(progn ,@(loop for r in *row* for i from 0
                  collect (let ((slot (core::rf-slot (core::regs-file 'isa.tms9918a::vdp (first (row-register r))))) (v `(aref *tms-rows-rows* (+ at ,(+ 1 i)))))
                            `(progn (setf (aref *judge-banks* (+ +gf-bank+ ,(+ 16 i))) ,v)
                                    ,(if (consp r) `(setf (aref (,slot *vdp*) ,(second r)) ,v) `(setf (,slot *vdp*) ,v)))))))

(defmacro row-stride () (+ 1 (length *row*)))

(defun vdp-graph ()
  "the program's graph -> the colour's node"
  (pixel-begin)
  (dotimes (k (length *vdp-nodes*)) (setf (aref *vdp-nodes* k) (pixel-const 0)))
  (setf (aref *vdp-nodes* (pixel-register vdp-nodes x)) (judge-x))
  (row-nodes)
  (dotimes (k +vdp-steps+) (vdp-nodes (vdp-insn k *tms-mode*) *vdp-nodes*))
  (unless (= *pixel-why* 0) (host-write-string "tms9918a: the program is no graph, ") (host-write-udec *pixel-why*) (host-newline))
  (aref *vdp-nodes* (pixel-register vdp-nodes rgb)))

(defun vdp-made (x y)
  (declare (type u32 x y) (ignore y))
  (setf (isa.tms9918a::vdp-x *vdp*) x)
  (dotimes (k +vdp-steps+)
    (let ((w (vdp-insn k *tms-mode*)))
      (declare (type u32 w))
      (unless (judge-left-out-p (wrap 32 (vdp-number w))) (vdp-step *vdp* w))))
  (isa.tms9918a::vdp-rgb *vdp*))

(defun give (r v) (declare (type u32 r v)) (setf (aref *tms-regs* r) v (aref tms-before::*tms-regs* r) v) nil)
(defun poke (a v)
  (declare (type u32 a v))
  (setf (aref *tms-vram* a) v (aref tms-before::*tms-vram* a) v (aref (vdp-memory *vdp*) a) v (aref *tms-marks* (ash a -8)) 1)
  (mem-write 8 (+ +vram+ a) v)
  nil)
(defun random-registers ()
  "any but the mode, which is the picture's: R0 and R1 have it"
  (give 1 (logior (logand (aref *tms-regs* 1) #x58) (judge-below 4)))
  (loop for r from 2 below 8 do (give r (judge-below 256)))
  nil)

(defun give-mode (mode)
  "0 to 5: the mode of the instruction with that number; 6 to 8: M3 with multicolour, with text, and with both"
  (declare (type u32 mode))
  (give 0 0) (give 1 #x40)
  (case mode (1 (give 0 2)) (2 (give 1 #x48)) (3 (give 1 #x50)) (4 (give 1 0)) (5 (give 1 #x58))
    (6 (give 0 2) (give 1 #x48)) (7 (give 0 2) (give 1 #x50)) (8 (give 0 2) (give 1 #x58)) (t nil))
  nil)

(defun random-picture ()
  (setq *changes* (- 1 *changes*))
  ;; every choice of the mode bits, and the display off; a picture without a background's instruction has its mode, and one
  ;; without a sprite's a mode that has sprites
  (let ((mode (judge-below 9)))
    (declare (type u32 mode))
    (dotimes (k 6) (when (judge-left-out-p k) (setq mode k)))
    (loop for k from 6 below 10 do (when (judge-left-out-p k) (setq mode (let ((m (judge-below 4))) (declare (type u32 m)) (if (= m 3) 6 m)))))
    (give-mode mode))
  (random-registers)
  (dotimes (a 16384) (poke a (judge-below 256)))
  (let ((sat (ash (logand (aref *tms-regs* 5) 127) 7)))
    (declare (type u32 sat))
    (dotimes (i 32)
      (poke (logand (+ sat (* 4 i)) 16383) (judge-below 190))
      (poke (logand (+ sat (* 4 i) 1) 16383) (if (= (judge-below 2) 0) (judge-below 256) (judge-below 60)))))
  (dotimes (i 16) (let ((c (aref *tms-palette* i))) (setf (aref (vdp-palette *vdp*) i) c (aref *judge-banks* (+ +gf-bank+ i)) c)))
  (tms-line 0)
  nil)

(defun one-line (y)
  (declare (type u32 y))
  (when (and (= *changes* 1) (> y 0))
    (when (= (judge-below 40) 0) (random-registers))
    (dotimes (k (judge-below 4)) (poke (judge-below 16384) (judge-below 256))))
  (setq *tms-status* (if (= (judge-below 4) 0) #x80 0) tms-before::*tms-status* *tms-status*)
  (tms-line y) (tms-before::tms-render-line y)
  (unless (= *tms-status* tms-before::*tms-status*) (setq *status-differs* (+ *status-differs* 1)))
  (when (logbitp 5 *tms-status*) (setq *meet* (+ *meet* 1)))
  (when (logbitp 6 *tms-status*) (setq *fifth* (+ *fifth* 1)))
  (let ((at (* y (row-stride)))) (declare (type u32 at)) (row-taken))
  nil)

;; *VDP-STATES*: few.lisp or all.lisp, loaded before. The lines have to come in their order, so each picture is whole
(define-judge tms9918a-judge :size (256 192) :states *vdp-states* :lines 192
  :state ((random-picture))
  :line ((y) (one-line y))
  :say ((host-write-string "  mode ") (host-write-udec *tms-mode*) (host-newline))
  :today ((x y) (tms-before::tms-pixel x y))
  :made ((x y) (vdp-made x y))
  :graph ((vdp-graph))
  :without (length (isa-insn-list 'isa.tms9918a:vdp)))

(defun whole-pictures ()
  "the pixels that differ in as many pictures as the judge's, each changing its mode, its registers and its memory on the way"
  (let ((bad 0))
    (declare (type u32 bad))
    (dotimes (n *vdp-states*)
      (setq *changes* 0)
      (random-picture)
      (dotimes (y 192)
        (when (= (judge-below 16) 0) (give-mode (judge-below 9)))
        (one-line y))
      (dotimes (y 192) (dotimes (x 256) (unless (= (tms-pixel x y) (tms-before::tms-pixel x y)) (setq bad (+ bad 1))))))
    bad))

(define-entry main "main" ()
  (let ((bad (tms9918a-judge)) (whole (whole-pictures)))
    (declare (type u32 bad whole))
    (host-write-string "whole pictures that change on the way: ") (host-write-udec *vdp-states*) (host-write-string ", pixels that differ: ")
    (host-write-udec whole) (host-newline)
    (host-write-string "lines with another status: ") (host-write-udec *status-differs*) (host-write-string "; with two sprites that meet: ")
    (host-write-udec *meet*) (host-write-string ", with a fifth one: ") (host-write-udec *fifth*) (host-newline)
    (if (= (+ bad whole *status-differs*) 0) 0 1)))
