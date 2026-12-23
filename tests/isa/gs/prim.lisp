;;;; prim.lisp - the GS's triangle on random states: its three programs (src/isa/gs/prim.lisp, pixel.lisp) against GS-TRIANGLE.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Each state is a random triangle in a window of 64 x 32 pixels, or far over it: vertices in sixteenths, on whole
;;;; pixels, on one another's row or column, or up to 4095 pixels away in X, in Y or in both; any depth and colour, flat or Gouraud; one of
;;;; the depth formats, always or not farther; blended or not; the scissor whole or not. The window is at a random place of
;;;; the 2048 x 2048 pixels a GS draws in, and in one state of eight the scissor begins anywhere to its left, so that a row's
;;;; first pixel may be as far away as it can be. The reference draws it into one memory, the programs into another that
;;;; was the same, every pixel of the window by the pixel's program, the uncovered ones too, and the window's words of
;;;; FRAME's and ZBUF's buffer are compared. Then each instruction of the set-up, the row and the pixel's cover, depth and
;;;; colour is left out in turn, and some pixel must differ.
;;;;
;;;; A triangle that the set-up refuses (REFUSED: too wide, a texture, fog) goes to GS-TRIANGLE, as whoever runs the
;;;; programs has to send it; how many there were of each is said, and that the programs drew nothing of them.
;;;;
;;;; Needs no GPU. The judge is tests/grv/judge.lisp's.

(defpackage :gs-triangle-test
  (:use :cl :core :isa.gs)
  (:import-from :isa.gs #:*gd* #:gd-own #:gs-setup #:gs-triangle #:gspx #:make-gspx #:gspx-y #:gspx-first #:gspx-past
                #:gspx-refused #:gs-triangle-refusal #:gspx-y0 #:gspx-y1
                #:gsm-vx #:gsm-vy #:gsm-vz #:gsm-vc #:gs-pixel-start #:gs-pixel-step #:gs-pixel-program #:*gs-pixel-stage* #:*gs-pixel-word*
                #:gs-setup-step #:gs-row-step)
  (:import-from :isel #:define-judge #:judge-below #:judge-random #:judge-give #:judge-left-out-p))

(in-package :gs-triangle-test)

(declaim (type gspx *a* *b*) (type u32 *attr* *triangles* *refused-drawn* *wx* *wy* *frame-page* *depth-page*)
         (type (simple-array u32 (4)) *refused*))
(defvar *a* (make-gspx))      ; the reference draws here
(defvar *b* (make-gspx))      ; and the programs here
(defparameter *attr* 0)
(defparameter *triangles* 0)  ; triangles drawn by both, those left out of a program among them
(defvar *refused* (make-array 4 :element-type 'u32 :initial-element 0))   ; triangles refused, by REFUSED's reason
(defparameter *refused-drawn* 0)                                          ; and those of them that have a row all the same
(defparameter *wx* 0)         ; the window's first pixel, multiples of 64 and 32
(defparameter *wy* 0)
(defparameter *frame-page* 0) ; and the pages of local memory that hold its colours and its depths
(defparameter *depth-page* 0)

(defconstant +zbuf+ 128)      ; ZBUF's page, past the last of FRAME's, which is 0. Both are 64 pixels wide
;; a page is 2048 words: the window's 64 x 32 pixels, or, where a depth has 16 bits, those and the 32 rows beside them. The
;; words of a page are compared in their own order, whichever pixel each belongs to
(defmacro page-word (page x y) `(+ (* 2048 ,page) (* 64 ,y) ,x))
(defun chance (n) "true once in N" (declare (type u32 n)) (= (judge-below n) 0))

(defun both (address value)
  (declare (type (unsigned-byte 7) address) (type u64 value))
  (setf (aref (gsm-reg *a*) address) value (aref (gsm-reg *b*) address) value)
  nil)

(defun random-vertex (i)
  (declare (type (integer 0 2) i))
  (let ((x (+ (* 16 *wx*) (- (judge-below 1536) 256))) (y (+ (* 16 *wy*) (- (judge-below 1024) 256))) (k (judge-below 10)))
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
  (when (/= (gspx-refused *b*) 0)
    (setf (aref *refused* (logand (gspx-refused *b*) 3)) (+ (aref *refused* (logand (gspx-refused *b*) 3)) 1))
    (unless (= (gspx-y0 *b*) (gspx-y1 *b*)) (setq *refused-drawn* (+ *refused-drawn* 1)))
    (gs-triangle *b* *gd*)
    (return-from by-rules nil))
  (let ((n (gs-pixel-program *b* *attr*)))
    (declare (type u32 n))
    (dotimes (y 32)
      (setf (gspx-y *b*) (+ *wy* y))
      (dotimes (k +row-insns+) (unless (left-out-p 1 k) (gs-row-step *b* k (if (= k 0) scissor *attr*))))
      (dotimes (x 64)
        (gs-pixel-start *b* (+ *wx* x) (+ *wy* y) 0 (aref (gsm-vc *b*) 2) 0 0 0)
        (dotimes (k n)
          (unless (left-out-p 2 (aref *gs-pixel-stage* k)) (gs-pixel-step *b* (aref *gs-pixel-stage* k) (aref *gs-pixel-word* k)))))))
  nil)

(defun random-scissor ()
  "SCISSOR: the window or a part of it, and now and then what lies to its left as well"
  (let ((x0 0) (x1 63) (y0 0) (y1 31))
    (declare (type u32 x0 x1 y0 y1))
    (unless (chance 2) (setq x0 (judge-below 40) x1 (+ 30 (judge-below 34)) y0 (judge-below 20) y1 (+ 15 (judge-below 17))))
    (logior (if (chance 8) (judge-below (+ *wx* 1)) (+ *wx* x0)) (ash (+ *wx* x1) 16) (ash (+ *wy* y0) 32) (ash (+ *wy* y1) 48))))

(defun random-triangle ()
  (setq *wx* (* 64 (judge-below 32)) *wy* (* 32 (judge-below 64)))
  (let ((scissor (random-scissor)) (zpsm (case (judge-below 4) (0 0) (1 1) (2 2) (t 10))))
    (declare (type u64 scissor) (type u32 zpsm))
    ;; a page is 64 pixels wide and 32 high, or 64 high in 16 bits
    (setq *frame-page* (+ (ash *wx* -6) (ash *wy* -5)) *depth-page* (+ +zbuf+ (ash *wx* -6) (ash *wy* (if (>= zpsm 2) -6 -5))))
    ;; one in 16 has a texture by U and V, 0 at every vertex, and one in 16 fog
    (setq *attr* (logior 3 (if (chance 4) 0 (ash 1 3)) (if (chance 3) (ash 1 6) 0) (if (chance 16) #x110 0) (if (chance 16) #x20 0)))
    (both #x06 (logior (* 32 *frame-page*) (ash 1 14)))      ; the texture is the window itself
    (both #x40 scissor) (both #x4C (ash 1 16)) (both #x46 1) (both #x1A 1)
    (both #x4E (logior +zbuf+ (ash zpsm 24)))
    (both #x47 (if (chance 8) 0 (logior (ash 1 16) (ash (+ 1 (judge-below 2)) 17))))
    (both #x42 (logior (judge-below 256) (ash (judge-below 256) 32)))
    (dotimes (i 4096)
      (let ((v (if (chance 4) (wrap 32 (judge-random)) 0)) (at (+ (* 2048 (if (< i 2048) *frame-page* *depth-page*)) (logand i 2047))))
        (declare (type u32 v at))
        (setf (aref (gsm-mem *a*) at) v (aref (gsm-mem *b*) at) v)))
    (dotimes (i 3) (random-vertex i))
    (gs-setup *a* *attr*) (setf (gd-own *gd*) 0)
    (gs-triangle *a* *gd*)
    (by-rules scissor))
  nil)

(defun say-state ()
  (host-write-string "  window ") (host-write-udec *wx*) (host-write-string " ") (host-write-udec *wy*)
  (host-write-string ", attributes ") (host-write-hex *attr* 3) (host-newline)
  (dotimes (i 3)
    (host-write-string "  vertex ") (host-write-hex (wrap 32 (aref (gsm-vx *a*) i)) 8) (host-write-string " ") (host-write-hex (wrap 32 (aref (gsm-vy *a*) i)) 8)
    (host-write-string " ") (host-write-hex (aref (gsm-vz *a*) i) 8) (host-write-string " ") (host-write-hex (aref (gsm-vc *a*) i) 8) (host-newline))
  nil)

(define-judge gs-triangle-judge :size (64 32)
  :states (if (boundp 'isel::*gs-triangle-states*) (symbol-value 'isel::*gs-triangle-states*) 40) :lines 32 :words 2
  :state ((random-triangle))
  :today ((x y) (progn (judge-give 1 (aref (gsm-mem *a*) (page-word *depth-page* x y))) (aref (gsm-mem *a*) (page-word *frame-page* x y))))
  :made ((x y) (progn (judge-give 1 (aref (gsm-mem *b*) (page-word *depth-page* x y))) (aref (gsm-mem *b*) (page-word *frame-page* x y))))
  :say ((say-state))
  :without 21)

;; tests/grv/run.lisp calls it by this name
(define-entry isel::main "main" ()
  (let ((bad (gs-triangle-judge)))
    (declare (type u32 bad))
    (host-write-string "triangles, each instruction's own among them: ") (host-write-udec *triangles*)
    (host-write-string "; colours the reference wrote: ") (host-write-udec (wrap 32 (gsm-pixels *a*))) (host-newline)
    (dotimes (k 3)
      (host-write-string "refused for ") (host-write-string (gs-triangle-refusal (+ k 1))) (host-write-string ": ")
      (host-write-udec (aref *refused* (+ k 1))) (host-newline))
    (host-write-string "refused with a row all the same: ") (host-write-udec *refused-drawn*) (host-newline)
    (if (= (+ bad *refused-drawn* (gsm-unknown *b*)) 0) 0 1)))
#-ctil (isel::main)
