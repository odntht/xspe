;;;; pixel.lisp - the GS's pixel on random states: its instructions (src/isa/gs/pixel.lisp) against the reference (GS-SHADE, GS-PIXEL).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Each state is random registers of one context: FRAME, ZBUF and TEX0 of every PSM (those the GS does not name too)
;;;; at places that often share pages, both filters, the four wrap modes, the texture functions, fog, every test and
;;;; AFAIL, blending with PABE, DIMX, COLCLAMP, FBA, FBMSK, SCANMSK. A pixel is random as well: some lie outside the
;;;; scissor, some have exactly the alpha that TEST compares with or the depth that is there, or one step beside it.
;;;; Both draw into one local memory, and the word of FRAME's pixel and that of ZBUF's are compared; then the old
;;;; words are put back. At the end the whole local memory is what it was: neither wrote a word beside those two.
;;;; Then each instruction is left out in turn, and some pixel must differ: the states reach every one.
;;;;
;;;; Before that the reference alone draws 200 states, and its words are hashed: a change of what it draws shows here.
;;;;
;;;; Needs no GPU. The judge is tests/grv/judge.lisp's.

(defpackage :gs-pixel-test
  (:use :cl :core :isa.gs)
  (:import-from :isa.gs #:*gd* #:gd-own #:gd-fbp #:gd-fbw #:gd-fpsm #:gd-zbp #:gd-zpsm #:gd-aref #:gs-setup #:gs-shade
                #:gs-pixel #:gspx #:make-gspx #:gs-pixel-start #:gs-pixel-step #:gs-pixel-program
                #:*gs-pixel-stage* #:*gs-pixel-word* #:gs-place-word)
  (:import-from :isel #:define-judge #:judge-below #:judge-random #:judge-in #:judge-give #:judge-drawn #:judge-left-out-p))

(in-package :gs-pixel-test)

(declaim (type gspx *g*) (type u32 *attr* *stages* *filled*))
(defvar *g* (make-gspx))
(defparameter *attr* 0)       ; the primitive's attributes
(defparameter *stages* 0)     ; the words of the state's program
(defparameter *filled* 0)

;;; ---- the memory: each word a function of its place, so that it can be looked at once more ------------------

(defun memory-word (i)
  "the word I of local memory: no two bytes of it alike by rule; one in eight is 0 (AEM's black)"
  (declare (type u32 i))
  (let* ((a (wrap 32 (* (logxor i #x5BD1) 2654435761))) (b (wrap 32 (* (logxor a (ash a -15)) 2246822519))))
    (declare (type u32 a b))
    (if (= (logand (ash b -5) 7) 0) 0 (logxor b (ash b -13)))))

(defun fill-memory ()
  (when (= *filled* 0)
    (setq *filled* 1)
    (dotimes (i +gs-words+) (setf (aref (gsm-mem *g*) i) (memory-word i)))
    (dotimes (i 256) (setf (aref (gsm-clut *g*) i) (memory-word (+ i 5000000)))))
  nil)

(defun words-changed ()
  (let ((n 0))
    (declare (type u32 n))
    (dotimes (i +gs-words+) (unless (= (aref (gsm-mem *g*) i) (memory-word i)) (setq n (+ n 1))))
    n))

;;; ---- a random state ----------------------------------------------------------------------------------------

(defun bits (n lsb) "N random bits at bit LSB" (declare (type (integer 1 32) n) (type (integer 0 63) lsb))
  (wrap 64 (ash (logand (judge-random) (- (ash 1 n) 1)) lsb)))
(defun chance (n) "true once in N" (declare (type u32 n)) (= (judge-below n) 0))

(defun a-psm (k)
  "a PSM: K 0 a colour's, 1 a depth's low 4 bits, 2 a texture's; once in 8 any number, named or not"
  (declare (type u32 k))
  (if (chance 8)
      (judge-below (if (= k 1) 16 64))
      (case k
        (0 (case (judge-below 4) (0 #x00) (1 #x01) (2 #x02) (t #x0A)))
        (1 (case (judge-below 4) (0 0) (1 1) (2 2) (t 10)))
        (t (case (judge-below 13) (0 #x00) (1 #x01) (2 #x02) (3 #x0A) (4 #x13) (5 #x14) (6 #x1B) (7 #x24) (8 #x2C)
             (9 #x30) (10 #x31) (11 #x32) (t #x3A))))))

(defun random-state ()
  (fill-memory)
  (let ((ctx (judge-below 2)))
    (declare (type (unsigned-byte 1) ctx))
    (macrolet ((put (address value) `(setf (aref (gsm-reg *g*) ,address) ,value)))
      ;; FRAME and ZBUF within 8 pages: one state in some has both on a page
      (put (+ #x4C ctx) (logior (judge-below 8) (ash (judge-below 4) 16) (ash (a-psm 0) 24) (if (chance 3) (bits 32 32) 0)))
      (put (+ #x4E ctx) (logior (judge-below 8) (ash (a-psm 1) 24) (if (chance 4) (ash 1 32) 0)))
      (put (+ #x47 ctx) (logior (bits 1 0) (bits 3 1) (bits 8 4) (bits 2 12) (if (chance 3) (ash 1 14) 0) (bits 1 15)
                                (bits 1 16) (bits 2 17)))
      (put (+ #x42 ctx) (logior (bits 8 0) (bits 8 32)))
      (put (+ #x06 ctx) (logior (if (chance 2) (judge-below 512) (judge-below 16384)) (ash (judge-below 8) 14)
                                (ash (a-psm 2) 20) (ash (if (chance 8) (judge-below 16) (judge-below 9)) 26)
                                (ash (if (chance 8) (judge-below 16) (judge-below 9)) 30) (bits 1 34) (bits 2 35)
                                (ash (case (judge-below 3) (0 0) (1 2) (t 10)) 51) (bits 5 56)))
      (put (+ #x14 ctx) (bits 1 5))
      (put (+ #x08 ctx) (logior (bits 2 0) (bits 2 2) (bits (if (chance 2) 6 10) 4) (bits 10 14) (bits (if (chance 2) 6 10) 24)
                                (bits 10 34)))
      (put (+ #x40 ctx) (logior (bits 4 0) (ash (+ 192 (judge-below 128)) 16) (bits 4 32) (ash (+ 192 (judge-below 128)) 48)))
      (put (+ #x4A ctx) (bits 1 0))
      (put #x3B (logior (bits 8 0) (bits 1 15) (bits 8 32)))
      (put #x3D (bits 24 0)) (put #x45 (bits 1 0)) (put #x44 (logior (bits 32 0) (bits 32 32)))
      (put #x46 (bits 1 0)) (put #x49 (bits 1 0)) (put #x22 (if (chance 4) (bits 2 0) 0)))
    (setq *attr* (logior (wrap 32 (bits 3 4)) (ash ctx 9)))
    (gs-setup *g* *attr*)
    ;; the texels of the target are the caller's rule (GS-OWN-P): here each pixel reads what is there
    (setf (gd-own *gd*) 0)
    (setq *stages* (gs-pixel-program *g* *attr*)))
  nil)

;;; ---- a random pixel: inputs 0 x, 1 y, 2 z, 3 the colour, 4 fog, 5 u, 6 v ----------------------------------------

(defmacro frame-word (x y) `(gs-place-word (gd-fpsm *gd*) (gd-fbp *gd*) (gd-fbw *gd*) (logand ,x 2047) (logand ,y 2047)))
(defmacro depth-word (x y) `(gs-place-word (gd-zpsm *gd*) (gd-zbp *gd*) (gd-fbw *gd*) (logand ,x 2047) (logand ,y 2047)))

(defun random-pixel (i)
  (declare (type (unsigned-byte 10) i))
  (let* ((x (if (chance 16) (wrap 32 (- (judge-below 4096) 2048)) (judge-below 256)))
         (y (if (chance 16) (wrap 32 (- (judge-below 4096) 2048)) (judge-below 256)))
         (z (if (chance 3)
                (wrap 32 (+ (gs-read-pixel *g* (gd-zpsm *gd*) (gd-zbp *gd*) (gd-fbw *gd*) (logand x 2047) (logand y 2047))
                            (- (judge-below 3) 1)))
                (if (chance 2) (judge-below #x20000) (wrap 32 (judge-random)))))
         (alpha (if (chance 3) (logand (+ (gd-aref *gd*) (judge-below 3) 255) 255) (judge-below 256))))
    (declare (type u32 x y z) (type u8 alpha))
    (setf (judge-in 0 i) x (judge-in 1 i) y (judge-in 2 i) z
          (judge-in 3 i) (logior (judge-below #x1000000) (ash alpha 24)) (judge-in 4 i) (judge-below 256)
          (judge-in 5 i) (wrap 32 (- (judge-below 16384) 4096)) (judge-in 6 i) (wrap 32 (- (judge-below 16384) 4096))))
  nil)

(defmacro with-pixel-words ((i x y) &body body)
  "BODY draws pixel I, at (X, Y): the words of FRAME's and ZBUF's pixel after it are given, and the old ones put back"
  `(let* ((,x (judge-in 0 ,i)) (,y (judge-in 1 ,i)) (m (gsm-mem *g*)) (f (frame-word ,x ,y)) (d (depth-word ,x ,y))
          (old-f (aref m f)) (old-d (aref m d)))
     (declare (type u32 ,x ,y f d old-f old-d) (type (simple-array u32 (1048576)) m))
     ,@body
     (let ((new-f (aref m f)) (new-d (aref m d)))
       (declare (type u32 new-f new-d))
       (setf (aref m f) old-f (aref m d) old-d)
       (judge-give 1 new-d)
       new-f)))

(defun today (i)
  (declare (type (unsigned-byte 10) i))
  (with-pixel-words (i x y)
    (let ((colours (gsm-pixels *g*)))
      (declare (type u64 colours))
      (gs-pixel *g* *gd* (sext 32 x) (sext 32 y) (judge-in 2 i)
                (gs-shade *g* *gd* (judge-in 3 i) (sext 32 (judge-in 5 i)) (sext 32 (judge-in 6 i)))
                (logand (judge-in 4 i) 255))
      (unless (= colours (gsm-pixels *g*)) (judge-drawn)))))

(defmacro instruction-of (stage)
  "the number of STAGE's instruction, in the description's order"
  `(case ,stage ,@(loop for i in (isa-insn-list 'isa.gs::gs-pixel) for k from 0 collect `(,(ash (insn-match i) -64) ,k)) (t 255)))

(defun made (i)
  (declare (type (unsigned-byte 10) i))
  (with-pixel-words (i x y)
    (gs-pixel-start *g* (sext 32 x) (sext 32 y) (judge-in 2 i) (judge-in 3 i) (logand (judge-in 4 i) 255)
                    (sext 32 (judge-in 5 i)) (sext 32 (judge-in 6 i)))
    (dotimes (k *stages*)
      (unless (judge-left-out-p (instruction-of (aref *gs-pixel-stage* k)))
        (gs-pixel-step *g* (aref *gs-pixel-stage* k) (aref *gs-pixel-word* k))))))

(defun say-state ()
  "the state's program: each word's stage and register"
  (dotimes (k *stages*)
    (host-write-string "  ") (host-write-hex (aref *gs-pixel-stage* k) 2) (host-write-string " ")
    (host-write-hex (aref *gs-pixel-word* k) 16) (host-newline))
  nil)

(defun todays-hash ()
  "the words of 200 random states' pixels by the reference, FNV-1a by words; how many of them it wrote is said"
  (let ((h #xCBF29CE484222325) (before (gsm-pixels *g*)))
    (declare (type u64 h before))
    (dotimes (s 200)
      (random-state)
      (dotimes (i 64) (random-pixel i))
      (dotimes (i 64)
        (setq h (wrap 64 (* (logxor h (today i)) #x100000001B3)))
        (setq h (wrap 64 (* (logxor h (aref isel::*judge-words* (+ isel::*judge-into* 1))) #x100000001B3)))))
    (host-write-string "the reference: 200 states, 12800 pixels, ") (host-write-udec (wrap 32 (- (gsm-pixels *g*) before)))
    (host-write-string " colours written, hash ") (host-write-hex h 16) (host-newline))
  nil)

;; 1000 states evaluated; the compiled test has pixelall.lisp before this file, which gives it more
(define-judge gs-pixel-judge :size (64 1)
  :states (if (boundp 'isel::*gs-pixel-states*) (symbol-value 'isel::*gs-pixel-states*) 1000) :lines 1 :words 2
  :state ((random-state))
  :line ((y) (dotimes (i 64) (random-pixel i)))
  :today ((x y) (today x))
  :made ((x y) (made x))
  :say ((say-state))
  ;; the pixel's own; COVER and those after it are a triangle's, whose test is prim.lisp
  :without (position (find-insn 'isa.gs::gs-pixel 'isa.gs::cover) (isa-insn-list 'isa.gs::gs-pixel)))

;; tests/grv/run.lisp calls it by this name
(define-entry isel::main "main" ()
  (todays-hash)
  (let ((bad (gs-pixel-judge)) (changed (words-changed)))
    (declare (type u32 bad changed))
    (host-write-string "words of local memory that are not what they were: ") (host-write-udec changed) (host-newline)
    (host-write-string "stages of no instruction: ") (host-write-udec (gsm-unknown *g*)) (host-newline)
    (if (= (+ bad changed (gsm-unknown *g*)) 0) 0 1)))
#-ctil (isel::main)
