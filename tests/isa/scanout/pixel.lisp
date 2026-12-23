;;;; pixel.lisp - a pixel of a frame buffer from one text (src/isa/scanout/pixel.lisp), against the text before it.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The judge (tests/grv/judge.lisp) on random memories, in each format, with several strides and with the controller off: OLD-PIXEL, a dot as
;;;; src/sys/ngage read it before it had these rules, the instructions run by SCAN-STEP, and their graph
;;;; (DEFINE-PIXEL-NODES). Each of the six instructions left out in turn is missed.

(in-package :isel)

(import '(isa.scanout:scan-step isa.scanout:scan-insn isa.scanout:+scan-steps+ isa.scanout::scan-memory isa.scanout::scan-x isa.scanout::scan-y
          isa.scanout::scan-stride isa.scanout::scan-rgb))

(declaim (type isa.scanout:scan *scan*) (type u32 *format*))
(defvar *scan* (isa.scanout:make-scan))
(defparameter *format* 0)
(define-decoder scan-number isa.scanout:scan)
(defconstant +picture+ #x10000 "where the picture lies in memory, for the text before and for the graph")
(declaim (type u32 *stride*))
(defparameter *stride* 176)

(defun rgb444-to-rgb888 (c)
  (declare (type u32 c))
  (let* ((r4 (ldb (byte 4 8) c)) (g4 (ldb (byte 4 4) c)) (b4 (ldb (byte 4 0) c)))
    (declare (type u32 r4 g4 b4))
    (logior (ash (logior (ash r4 4) r4) 16) (ash (logior (ash g4 4) g4) 8) (logior (ash b4 4) b4))))
(defun rgb565-to-rgb888 (c)
  (declare (type u32 c))
  (let* ((r5 (ldb (byte 5 11) c)) (g6 (ldb (byte 6 5) c)) (b5 (ldb (byte 5 0) c)))
    (declare (type u32 r5 g6 b5))
    (logior (ash (logior (ash r5 3) (ash r5 -2)) 16) (ash (logior (ash g6 2) (ash g6 -4)) 8) (logior (ash b5 3) (ash b5 -2)))))
(defun old-pixel (x y)
  (declare (type u32 x y))
  (let ((idx (+ x (* y *stride*))))
    (declare (type u32 idx))
    (when (>= (if (= *format* isa.scanout:+xrgb8888+) idx (floor idx 2)) 524288) (return-from old-pixel 0))      ; past the room
    (cond ((= *format* isa.scanout:+rgb444+) (rgb444-to-rgb888 (mem-read 16 (+ +picture+ (* idx 2)) :le)))
          ((= *format* isa.scanout:+rgb565+) (rgb565-to-rgb888 (mem-read 16 (+ +picture+ (* idx 2)) :le)))
          ((= *format* isa.scanout:+xrgb8888+) (logand (mem-read 32 (+ +picture+ (* idx 4)) :le) #xFFFFFF))
          (t 0))))

(defmacro scan-word (memory place) (declare (ignore memory)) `(judge-load (grv "add" (grv "const" :imm +picture+) (grv "shl" ,place (grv "const" :imm 2)))))
(define-pixel-nodes scan-nodes isa.scanout:scan :read scan-word)
(defvar *scan-nodes* (make-array (pixel-registers scan-nodes) :element-type 'u32 :initial-element 0))
(defun scan-graph ()
  "the program's graph -> the colour's node"
  (pixel-begin)
  (setf (aref *scan-nodes* (pixel-register scan-nodes x)) (judge-x) (aref *scan-nodes* (pixel-register scan-nodes y)) (judge-y)
        (aref *scan-nodes* (pixel-register scan-nodes stride)) (pixel-const *stride*))
  (dotimes (k +scan-steps+) (scan-nodes (scan-insn k *format*) *scan-nodes*))
  (unless (= *pixel-why* 0) (host-write-string "scanout: the program is no graph, ") (host-write-udec *pixel-why*) (host-newline))
  (aref *scan-nodes* (pixel-register scan-nodes rgb)))

(defun scan-made (x y)
  (declare (type u32 x y))
  (setf (scan-x *scan*) x (scan-y *scan*) y (scan-stride *scan*) *stride*)
  (dotimes (k +scan-steps+)
    (let ((w (scan-insn k *format*)))
      (declare (type u32 w))
      (unless (judge-left-out-p (wrap 32 (scan-number w))) (scan-step *scan* w))))
  (scan-rgb *scan*))

(defun random-picture ()
  ;; in some the lines lie far apart, and most of them past the memory's end
  (setq *stride* (case (judge-below 6) (0 7000) (1 #xFFFFF) (t 176)))
  (setq *format* (let ((k (judge-below 4))) (declare (type u32 k)) (case k (0 isa.scanout:+blank+) (1 isa.scanout:+xrgb8888+) (2 isa.scanout:+rgb565+) (t isa.scanout:+rgb444+))))
  (dotimes (i 36608)
    (let ((v (wrap 32 (judge-random))))
      (declare (type u32 v))
      (setf (aref (scan-memory *scan*) i) v)
      (mem-write 32 (+ +picture+ (* 4 i)) v :le)))
  nil)

;; *SCAN-STATES* and *SCAN-LINES*: few.lisp or all.lisp, loaded before
(define-judge scanout-judge :size (176 208) :states *scan-states* :lines *scan-lines*
  :state ((random-picture))
  :say ((host-write-string "  format ") (host-write-udec *format*) (host-newline))
  :today ((x y) (old-pixel x y))
  :made ((x y) (scan-made x y))
  :graph ((scan-graph))
  :without (length (isa-insn-list 'isa.scanout:scan)))

(define-entry main "main" () (if (= (scanout-judge) 0) 0 1))
