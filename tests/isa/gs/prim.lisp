;;;; prim.lisp - the GS's triangle on random states: its three programs (src/isa/gs/prim.lisp, pixel.lisp) against GS-TRIANGLE.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Each state is a random triangle in a window of 64 x 32 pixels, or far over it: vertices in sixteenths, on whole
;;;; pixels, on one another's row or column, or up to 4095 pixels away in X, in Y or in both; any depth and colour, flat or Gouraud; one of
;;;; the depth formats, always or not farther; blended or not; the scissor whole or not. The reference draws it into
;;;; one memory, the programs into another that was the same, every pixel of the window by the pixel's program, the
;;;; uncovered ones too, and FRAME's and ZBUF's word of each pixel are compared. Then each instruction of the set-up,
;;;; the row and the pixel's cover, depth and colour is left out in turn, and some pixel must differ.
;;;;
;;;; A triangle that the set-up refuses (WIDE) goes to GS-TRIANGLE, as whoever runs the programs has to send it; how many
;;;; there were is said, and that the programs drew nothing of them.
;;;;
;;;; Needs no GPU. The judge is tests/grv/judge.lisp's.

(defpackage :gs-triangle-test
  (:use :cl :core :isa.gs)
  (:import-from :isa.gs #:*gd* #:gd-own #:gs-setup #:gs-triangle #:gspx #:make-gspx #:gspx-y #:gspx-first #:gspx-past #:gspx-wide #:gspx-y0 #:gspx-y1
                #:gsm-vx #:gsm-vy #:gsm-vz #:gsm-vc #:gs-pixel-start #:gs-pixel-step #:gs-pixel-program #:*gs-pixel-stage* #:*gs-pixel-word*
                #:gs-setup-step #:gs-row-step)
  (:import-from :isel #:define-judge #:judge-below #:judge-random #:judge-give #:judge-left-out-p))

(in-package :gs-triangle-test)

(declaim (type gspx *a* *b*) (type u32 *attr* *triangles* *wide* *wide-drawn*))
(defvar *a* (make-gspx))      ; the reference draws here
(defvar *b* (make-gspx))      ; and the programs here
(defparameter *attr* 0)
(defparameter *triangles* 0)  ; triangles drawn by both, those left out of a program among them
(defparameter *wide* 0)       ; triangles refused, and those of them that have a row all the same
(defparameter *wide-drawn* 0)

(defconstant +zbuf+ 8)        ; ZBUF's page; FRAME's is 0, both 64 pixels wide
(defmacro frame-word (x y) `(texfmt-gs-addr32 0 1 ,x ,y 0))
(defmacro depth-word (x y) `(texfmt-gs-addr32 (* 32 +zbuf+) 1 ,x ,y 1))
(defun chance (n) "true once in N" (declare (type u32 n)) (= (judge-below n) 0))

(defun both (address value)
  (declare (type (unsigned-byte 7) address) (type u64 value))
  (setf (aref (gsm-reg *a*) address) value (aref (gsm-reg *b*) address) value)
  nil)

(defun random-vertex (i)
  (declare (type (integer 0 2) i))
  (let ((x (- (judge-below 1536) 256)) (y (- (judge-below 1024) 256)) (k (judge-below 10)))
    (declare (type s32 x y) (type u32 k))
    (when (= k 0) (setq x (- (judge-below 131071) 65535)))
    (when (= k 1) (setq y (- (judge-below 131071) 65535)))
    (when (= k 7) (setq x (- (judge-below 131071) 65535) y (- (judge-below 131071) 65535)))
    (when (<= 2 k 4) (setq x (* 16 (ash x -4)) y (* 16 (ash y -4))))
    (when (and (> i 0) (= k 5)) (setq y (aref (gsm-vy *a*) (- i 1))))
    (when (and (> i 0) (= k 6)) (setq x (aref (gsm-vx *a*) (- i 1))))
    (let ((z (if (chance 3) (judge-below #x1000000) (wrap 32 (judge-random)))) (c (wrap 32 (judge-random))))
      (declare (type u32 z c))
      (setf (aref (gsm-vx *a*) i) x (aref (gsm-vx *b*) i) x (aref (gsm-vy *a*) i) y (aref (gsm-vy *b*) i) y
            (aref (gsm-vz *a*) i) z (aref (gsm-vz *b*) i) z (aref (gsm-vc *a*) i) c (aref (gsm-vc *b*) i) c)))
  nil)

(defmacro stage-of (isa name) "the stage of NAME" (ash (insn-match (find-insn isa name)) -64))
(defconstant +setup-insns+ 9)
(defconstant +row-insns+ 9)

(defun left-out-p (isa stage)
  "is the instruction of STAGE left out? The judge's numbers: 0 to 8 the set-up's stages (ISA 0), 9 to 17 the row's (1), 18 to 20 the
   pixel's COVER, DEPTH and GOURAUD"
  (declare (type u32 isa stage))
  (judge-left-out-p
   (case isa
     (0 stage) (1 (+ +setup-insns+ stage))
     (t (cond ((= stage (stage-of isa.gs::gs-pixel isa.gs::cover)) 18) ((= stage (stage-of isa.gs::gs-pixel isa.gs::depth)) 19)
              ((= stage (stage-of isa.gs::gs-pixel isa.gs::gouraud)) 20) (t 99))))))

(defun by-rules (scissor)
  "the triangle into *B* by its three programs, each pixel of the window tried"
  (declare (type u64 scissor))
  (setq *triangles* (+ *triangles* 1))
  ;; the programs' own order (GS-TRIANGLE-SETUP, GS-TRIANGLE-ROW), written out so that one can be left out
  (dotimes (k +setup-insns+) (unless (left-out-p 0 k) (gs-setup-step *b* k *attr*)))
  (when (= (gspx-wide *b*) 1)
    (setq *wide* (+ *wide* 1))
    (unless (= (gspx-y0 *b*) (gspx-y1 *b*)) (setq *wide-drawn* (+ *wide-drawn* 1)))
    (gs-triangle *b* *gd*)
    (return-from by-rules nil))
  (let ((n (gs-pixel-program *b* *attr*)))
    (declare (type u32 n))
    (dotimes (y 32)
      (setf (gspx-y *b*) y)
      (dotimes (k +row-insns+) (unless (left-out-p 1 k) (gs-row-step *b* k (if (= k 0) scissor *attr*))))
      (dotimes (x 64)
        (gs-pixel-start *b* x y 0 (aref (gsm-vc *b*) 2) 0 0 0)
        (dotimes (k n)
          (unless (left-out-p 2 (aref *gs-pixel-stage* k)) (gs-pixel-step *b* (aref *gs-pixel-stage* k) (aref *gs-pixel-word* k)))))))
  nil)

(defun random-triangle ()
  (let ((scissor (if (chance 2)
                     (logior (ash 63 16) (ash 31 48))
                     (logior (judge-below 40) (ash (+ 30 (judge-below 34)) 16) (ash (judge-below 20) 32) (ash (+ 15 (judge-below 17)) 48)))))
    (declare (type u64 scissor))
    (setq *attr* (logior 3 (if (chance 4) 0 (ash 1 3)) (if (chance 3) (ash 1 6) 0)))
    (both #x40 scissor) (both #x4C (ash 1 16)) (both #x46 1) (both #x1A 1)
    (both #x4E (logior +zbuf+ (ash (case (judge-below 4) (0 0) (1 1) (2 2) (t 10)) 24)))
    (both #x47 (if (chance 8) 0 (logior (ash 1 16) (ash (+ 1 (judge-below 2)) 17))))
    (both #x42 (logior (judge-below 256) (ash (judge-below 256) 32)))
    (dotimes (i (* 2048 (+ +zbuf+ 1)))
      (let ((v (if (chance 4) (wrap 32 (judge-random)) 0))) (declare (type u32 v)) (setf (aref (gsm-mem *a*) i) v (aref (gsm-mem *b*) i) v)))
    (dotimes (i 3) (random-vertex i))
    (gs-setup *a* *attr*) (setf (gd-own *gd*) 0)
    (gs-triangle *a* *gd*)
    (by-rules scissor))
  nil)

(defun say-state ()
  (dotimes (i 3)
    (host-write-string "  vertex ") (host-write-hex (wrap 32 (aref (gsm-vx *a*) i)) 8) (host-write-string " ") (host-write-hex (wrap 32 (aref (gsm-vy *a*) i)) 8)
    (host-write-string " ") (host-write-hex (aref (gsm-vz *a*) i) 8) (host-write-string " ") (host-write-hex (aref (gsm-vc *a*) i) 8) (host-newline))
  nil)

(define-judge gs-triangle-judge :size (64 32)
  :states (if (boundp 'isel::*gs-triangle-states*) (symbol-value 'isel::*gs-triangle-states*) 40) :lines 32 :words 2
  :state ((random-triangle))
  :today ((x y) (progn (judge-give 1 (aref (gsm-mem *a*) (depth-word x y))) (aref (gsm-mem *a*) (frame-word x y))))
  :made ((x y) (progn (judge-give 1 (aref (gsm-mem *b*) (depth-word x y))) (aref (gsm-mem *b*) (frame-word x y))))
  :say ((say-state))
  :without 21)

;; tests/grv/run.lisp calls it by this name
(define-entry isel::main "main" ()
  (let ((bad (gs-triangle-judge)))
    (declare (type u32 bad))
    (host-write-string "triangles, each instruction's own among them: ") (host-write-udec *triangles*)
    (host-write-string "; colours the reference wrote: ") (host-write-udec (wrap 32 (gsm-pixels *a*))) (host-newline)
    (host-write-string "refused as too wide: ") (host-write-udec *wide*) (host-write-string ", of them with a row all the same: ") (host-write-udec *wide-drawn*)
    (host-newline)
    (if (= (+ bad *wide-drawn* (gsm-unknown *b*)) 0) 0 1)))
#-ctil (isel::main)
