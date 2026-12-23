;;;; pixelloops.lisp - loaded after pixel.lisp and src/isa/rdp/loops.lisp: the RDP's instructions as loops over a line of pixels, against the reference.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; pixel.lisp's states and pixels, 64 of them a line. All of them go through each instruction before the next one
;;;; (src/core/pixelloops.lisp), and SHADE-PIXEL draws them one after the other. Where two of them have a halfword in common,
;;;; of one image or of both, the line goes through in 64 lines of one pixel, and the last line of the output counts those.

(in-package :isa.rdp)

(declaim (type (simple-array u32 (192)) *loops-at* *loops-out*) (type u32 *loops-apart* *loops-refused*))
(defvar *loops-at* (make-array 192 :element-type 'u32 :initial-element 0) "the bytes of pixel I's halfwords: colour, Z, the colour's second")
(defvar *loops-out* (make-array 192 :element-type 'u32 :initial-element 0) "and what is there after the line")
(defparameter *loops-apart* 0 "the lines that went through a pixel at a time")
(defparameter *loops-refused* 0 "the programs that may not run as loops")

(defun loops-overlap-p ()
  "true when two pixels of the line have a halfword in common"
  (let ((overlap nil))
    (dotimes (i 64 overlap)
      (dotimes (j 64)
        (when (and (/= i j)
                   (or (= (aref *loops-at* i) (aref *loops-at* (+ 64 j))) (= (aref *loops-at* (+ 128 i)) (aref *loops-at* (+ 64 j)))
                       (= (aref *loops-at* i) (aref *loops-at* j)) (= (aref *loops-at* (+ 128 i)) (aref *loops-at* j))))
          (setq overlap t))))))

(defun loops-run (first n)
  "the N pixels from FIRST on through the state's program, from the judge's inputs"
  (declare (type (integer 0 64) first n))
  (let ((p *p*))
    (dotimes (k n)
      (let ((i (logand (+ first k) 63)))
        (put-half (aref *loops-at* (+ 64 i)) (judge-in 12 i)) (put-half (aref *loops-at* (+ 128 i)) (judge-in 13 i))
        (put-half (aref *loops-at* i) (judge-in 11 i))
        (setf (rdp-loops-at k x) (judge-in 0 i) (rdp-loops-at k y) (judge-in 1 i) (rdp-loops-at k mask) (judge-in 2 i)
              (rdp-loops-at k step) (logand (judge-in 2 i) 3) (rdp-loops-at k keep) 1
              (rdp-loops-at k st 0) (wrap 16 (judge-in 7 i)) (rdp-loops-at k st 1) (wrap 16 (judge-in 8 i))
              (rdp-loops-at k w) (wrap 16 (judge-in 9 i)) (rdp-loops-at k zin) (judge-in 10 i)
              (rdp-loops-at k attr 0) (wrap 18 (judge-in 3 i)) (rdp-loops-at k attr 1) (wrap 18 (judge-in 4 i))
              (rdp-loops-at k attr 2) (wrap 18 (judge-in 5 i)) (rdp-loops-at k attr 3) (wrap 18 (judge-in 6 i)))))
    (rdp-loops-run p n)
    (dotimes (k n)
      (let* ((i (logand (+ first k) 63)) (a (aref *loops-at* i)) (b (aref *loops-at* (+ 64 i))) (c (aref *loops-at* (+ 128 i))))
        (declare (type u32 a b c))
        (setf (aref *loops-out* i) (half-there a (judge-in 11 i))
              (aref *loops-out* (+ 64 i)) (half-there b (cond ((= b a) (judge-in 11 i)) ((= b c) (judge-in 13 i)) (t (judge-in 12 i))))
              (aref *loops-out* (+ 128 i)) (half-there c (judge-in 13 i))))))
  nil)

(defun loops-line ()
  "64 random pixels through the loops"
  (dotimes (i 64) (random-pixel i))
  (dotimes (i 64)
    (let ((a (image-byte (rdp-ci-addr *p*) (rdp-ci-size *p*))))
      (declare (type u32 a))
      (setf (aref *loops-at* i) a (aref *loops-at* (+ 64 i)) (image-byte (rdp-z-image *p*) 2) (aref *loops-at* (+ 128 i)) (next-half a))))
  (when (= (rdp-loops-load *p* (rdpx-words *p*) *steps*) 0) (setq *loops-refused* (+ *loops-refused* 1)))
  (cond ((loops-overlap-p) (setq *loops-apart* (+ *loops-apart* 1)) (dotimes (i 64) (loops-run i 1)))
        (t (loops-run 0 64)))
  nil)

(define-judge rdp-loops-judge :size (64 1)
  :states (if (boundp 'isel::*rdp-pixel-states*) (symbol-value 'isel::*rdp-pixel-states*) 400) :lines 1 :words 3
  :state ((random-any-state))
  :line ((y) (loops-line))
  :today ((x y) (today x))
  :made ((x y) (progn (judge-give 1 (aref *loops-out* (+ 64 (logand x 63)))) (judge-give 2 (aref *loops-out* (+ 128 (logand x 63))))
                      (aref *loops-out* (logand x 63))))
  :say ((say-state)))

;; tests/grv/run.lisp calls it by this name
(define-entry isel::main "main" ()
  (let ((bad (rdp-loops-judge)))
    (declare (type u32 bad))
    (host-write-string "programs that may not run as loops: ") (host-write-udec *loops-refused*) (host-newline)
    (host-write-string "lines whose pixels have a halfword in common, a pixel at a time: ") (host-write-udec *loops-apart*) (host-newline)
    (if (= (+ bad *loops-refused*) 0) 0 1)))
#-ctil (isel::main)
