;;;; truetype.lisp - lib's TrueType reader (src/lib/truetype.lisp) on a font that the test makes.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Evaluated (lib_truetype) and lowered to C (lower_lib_truetype); both print the same. The font has 64 units to the
;;;; em, so letters of 64 pixels have a pixel a unit, and the pictures can be told by hand: 00 not covered, FF covered,
;;;; 80 half. Its glyphs: 0 a square of 2, 1 a block (1,0)-(3,4), 2 a triangle, whose slope halves the cells it crosses,
;;;; 3 four points beside the curve and none on it (a rounded square of 8, 64 - 32/3 = 53.3 pixels), 4 a square with a
;;;; square hole, 5 the block and its half beside it (put together from glyph 1), 6 nothing (a space), 7 itself for
;;;; ever, 8 an arch whose first point is beside the curve (5.3 pixels), 9 as 5 with twice the offset, scaled with the
;;;; part. The first file has cmap format 4 and short offsets, the second format 12 and long ones. Then what is no font,
;;;; and the file cut short at every 32 bytes, with the bytes behind the picture's room looked at: nothing is written
;;;; there. Last two fonts that are in order and wild (TT-WILD): one whose glyph has 64 parts that wind 300 times each
;;;; round one square, more than 32 bits can count in a row, and one of 65536 points in long lines, whose work is
;;;; refused.
(in-package :lib)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun tt-be (n v) (loop for i from (- n 1) downto 0 collect (logand (ash v (* -8 i)) 255)))
  (defun tt-16 (&rest vs) (loop for v in vs append (tt-be 2 v)))
  (defun tt-pad (bytes) (append bytes (loop repeat (mod (- (length bytes)) 4) collect 0)))
  (defun tt-outline (&rest contours)
    "a simple glyph: each contour a list of (x y on), the coordinates as words, or bytes, or not there"
    (let ((at -1) (x 0) (y 0) (ends nil) (flags nil) (xs nil) (ys nil))
      (flet ((put (d short same)
               (cond ((= d 0) (values nil (ash 1 same)))
                     ((< (abs d) 200) (values (list (abs d)) (logior (ash 1 short) (if (> d 0) (ash 1 same) 0))))
                     (t (values (tt-16 d) 0)))))
        (dolist (c contours)
          (incf at (length c))
          (push at ends)
          (dolist (p c)
            (destructuring-bind (px py on) p
              (multiple-value-bind (xb xf) (put (- px x) 1 4)
                (multiple-value-bind (yb yf) (put (- py y) 2 5)
                  (push (logior on xf yf) flags)
                  (setq xs (append xs xb) ys (append ys yb) x px y py)))))))
      ;; two flags alike are one, with its count
      (let ((packed nil) (fs (reverse flags)))
        (loop while fs do
          (let ((n (or (position (car fs) fs :test #'/=) (length fs))))
            (setq packed (append packed (if (> n 1) (list (logior 8 (car fs)) (- n 1)) (list (car fs))))
                  fs (nthcdr n fs))))
        (append (tt-16 (length contours) 0 0 0 0) (apply #'tt-16 (reverse ends)) (tt-16 0) packed xs ys))))
  (defun tt-square (x0 y0 x1 y1) (list (list x0 y0 1) (list x0 y1 1) (list x1 y1 1) (list x1 y0 1)))
  (defun tt-glyphs ()
    (list (tt-outline (tt-square 0 0 2 2))
          (tt-outline (tt-square 1 0 3 4))
          (tt-outline '((0 0 1) (0 4 1) (4 0 1)))
          (tt-outline '((0 0 0) (0 8 0) (8 8 0) (8 0 0)))
          (tt-outline (tt-square 0 0 4 4) (reverse (tt-square 1 1 3 3)))
          (append (tt-16 -1 0 0 0 0) (tt-16 #x22 1) '(0 0)              ; as it is, one more part
                  (tt-16 #x0B 1 4 -1 8192))                             ; words, a half, at (4, -1)
          nil
          (append (tt-16 -1 0 0 0 0) (tt-16 #x02 7) '(0 0))
          (tt-outline '((2 4 0) (4 0 1) (0 0 1)))
          (append (tt-16 -1 0 0 0 0) (tt-16 #x22 1) '(0 0) (tt-16 #x80B 1 8 -2 8192))))
  (defun tt-cmap (format)
    (append
     (tt-16 0 1 3 (if (= format 4) 1 10)) (tt-be 4 12)
     (if (= format 4)
         ;; A to F are 1 to 6; c with a cedilla and the next by the table: 8, and none
         (append (tt-16 4 44 0 6 0 0 0) (tt-16 70 232 65535) (tt-16 0) (tt-16 65 231 65535)
                 (tt-16 -64 0 1) (tt-16 0 4 0) (tt-16 8 0))
         (append (tt-16 12 0) (tt-be 4 40) (tt-be 4 0) (tt-be 4 2)
                 (tt-be 4 65) (tt-be 4 70) (tt-be 4 1) (tt-be 4 #x1F600) (tt-be 4 #x1F601) (tt-be 4 7)))))
  (defun tt-font (format)
    (let* ((glyphs (mapcar #'tt-pad (tt-glyphs))) (at 0)
           (offsets (cons 0 (mapcar (lambda (g) (incf at (length g))) glyphs)))
           (tables
             (list (list "cmap" (tt-cmap format))
                   (list "glyf" (apply #'append glyphs))
                   (list "head" (append (tt-be 4 #x10000) (loop repeat 14 collect 0) (tt-16 64)
                                        (loop repeat 30 collect 0)
                                        (tt-16 (if (= format 4) 0 1) 0)))
                   (list "hhea" (append (tt-be 4 #x10000) (tt-16 50 -14 6) (loop repeat 24 collect 0) (tt-16 3)))
                   (list "hmtx" (tt-16 3 0 5 1 9 0 0 0 0 0 0 0 0))
                   (list "loca" (loop for o in offsets append (if (= format 4) (tt-16 (floor o 2)) (tt-be 4 o))))
                   (list "maxp" (append (tt-be 4 #x10000) (tt-16 (length glyphs))))))
           (start (+ 12 (* 16 (length tables)))) (dir nil) (body nil))
      (dolist (tb tables)
        (setq dir (append dir (map 'list #'char-code (first tb)) (tt-be 4 0) (tt-be 4 (+ start (length body)))
                          (tt-be 4 (length (second tb))))
              body (append body (tt-pad (second tb)))))
      (append (tt-be 4 #x10000) (tt-16 (length tables) 0 0 0) dir body))))

(defmacro tt-define (name format)
  (let ((bytes (tt-font format)))
    `(progn (declaim (type (simple-array u8 (,(length bytes))) ,name))
            (defparameter ,name (make-array ,(length bytes) :element-type 'u8 :initial-contents ',bytes)))))
(tt-define *tt-four* 4)
(tt-define *tt-twelve* 12)

(defparameter *tt-f* (make-ttf))
(defconstant tt-file #x20000)
(defconstant tt-out #x30000)
(defconstant tt-room 4096)

(defun tt-put (which)
  "the file WHICH in guest memory -> its bytes"
  (declare (type u32 which))
  (if (= which 0)
      (progn (dotimes (i (length *tt-four*)) (mem-write 8 (+ tt-file i) (aref *tt-four* i) :le)) (length *tt-four*))
      (progn (dotimes (i (length *tt-twelve*)) (mem-write 8 (+ tt-file i) (aref *tt-twelve* i) :le))
             (length *tt-twelve*))))

(defun tt-show (glyph px)
  "GLYPH's picture as text, and what it covers in all, in 1/255 of a pixel"
  (declare (type u32 glyph px))
  (let ((r (ttf-draw *tt-f* glyph px tt-out tt-room)) (all 0))
    (declare (type s32 r) (type u32 all))
    (say 0 "glyph " (udec glyph) " at " (udec px) ": " (dec r) ", " (udec *ttf-w*) "x" (udec *ttf-h*) " at "
         (dec *ttf-left*) "," (dec *ttf-top*) ", " (dec (ttf-advance *tt-f* glyph px)) " to the next")
    (dotimes (y *ttf-h*)
      (host-write-string " ")
      (dotimes (x *ttf-w*)
        (let ((v (mem-read 8 (+ tt-out (* y *ttf-w*) x) :le)))
          (setq all (+ all v))
          (host-write-string " ") (host-write-hex v 2)))
      (host-newline))
    (say 0 "  in all " (udec all))))

(defun tt-codes ()
  (macrolet ((codes (&rest cs)
               `(progn ,@(loop for c in cs
                               collect `(progn (host-write-string " ") (host-write-udec (ttf-glyph *tt-f* ,c)))))))
    (host-write-string "characters:")
    (codes 64 65 66 70 71 230 231 232 233 65535 #x1F5FF #x1F600 #x1F601 #x1F602)
    (host-newline)))

;;; the second font with its glyphs 8 and 9 behind it: glyph 8 one contour of POINTS points, by turns to the right, up,
;;; to the left and down by STEP units; glyph 9 made of it, 64 times over
(defconstant tt-wild-at #x100000)
(defmacro tt-w (at bits v) `(mem-write ,bits ,at ,v :be))
(defun tt-wild (points step)
  "-> the font's bytes, at TT-WILD-AT"
  (declare (type u32 points step))
  (let ((n (tt-put 1)) (glyf 0) (loca 0) (at 0))
    (declare (type u32 n glyf loca at))
    (setq n (logandc2 (+ n 3) 3))
    (dotimes (i n) (mem-write 8 (+ tt-wild-at i) (mem-read 8 (+ tt-file i) :le) :le))
    (dotimes (i 7)
      (let ((tag (mem-read 32 (+ tt-wild-at 12 (* 16 i)) :be)) (off (mem-read 32 (+ tt-wild-at 20 (* 16 i)) :be)))
        (when (= tag #x676C7966) (setq glyf off))
        (when (= tag #x6C6F6361) (setq loca off))))
    (setq at (+ tt-wild-at n))
    (tt-w (+ tt-wild-at loca 32) 32 (- n glyf))
    (dotimes (i 5) (tt-w (+ at (* 2 i)) 16 (if (= i 0) 1 0)))
    (tt-w (+ at 10) 16 (- points 1))
    (tt-w (+ at 12) 16 0)
    (setq at (+ at 14))
    (dotimes (i points) (tt-w (+ at i) 8 (case (logand i 3) (0 #x33) (1 #x35) (2 #x23) (t #x15))))
    (dotimes (i points) (tt-w (+ at points i) 8 step))
    (setq at (logandc2 (+ at (* 2 points) 3) 3))
    (tt-w (+ tt-wild-at loca 36) 32 (- at tt-wild-at glyf))
    (dotimes (i 5) (tt-w (+ at (* 2 i)) 16 (if (= i 0) #xFFFF 0)))
    (setq at (+ at 10))
    (dotimes (i 64)
      (tt-w at 16 (if (= i 63) #x02 #x22))
      (tt-w (+ at 2) 16 8)
      (tt-w (+ at 4) 16 0)
      (setq at (+ at 6)))
    (setq at (logandc2 (+ at 3) 3))
    (tt-w (+ tt-wild-at loca 40) 32 (- at tt-wild-at glyf))
    (- at tt-wild-at)))

(defun tt-show-wild (points step px)
  (declare (type u32 points step px))
  (let ((n (tt-wild points step)))
    (say 0 "a font of " (udec n) " bytes: " (dec (ttf-open *tt-f* tt-wild-at n)))
    (tt-show 8 px)
    (tt-show 9 px)))

(define-entry main "main" ()
  (stage-reset)
  (let ((n (tt-put 0)))
    (declare (type u32 n))
    (say 0 "format 4: " (dec (ttf-open *tt-f* tt-file n)) ", lines of " (dec (ttf-ascent *tt-f*)) " "
         (dec (ttf-descent *tt-f*)) " " (dec (ttf-gap *tt-f*)))
    (tt-codes)
    (dotimes (g 10) (tt-show g 64))
    ;; a quarter: the block is the middle half of one cell; the hole is half a cell wide, its walls a quarter
    (tt-show 1 16)
    (tt-show 4 16)
    (tt-show 2 4097)
    (say 0 "too little room: " (dec (ttf-draw *tt-f* 3 64 tt-out 319)) " " (dec (ttf-draw *tt-f* 3 64 tt-out 320)))
    ;; what is no TrueType font
    (mem-write 32 tt-file #x4F54544F :be)
    (say 0 "OTTO: " (dec (ttf-open *tt-f* tt-file n)))
    (mem-write 32 tt-file #x89504E47 :be)
    (say 0 "a PNG: " (dec (ttf-open *tt-f* tt-file n))))
  (let ((n (tt-put 1)) (drawn 0) (outside 0))
    (declare (type u32 n drawn outside))
    (say 0 "format 12: " (dec (ttf-open *tt-f* tt-file n)))
    (tt-codes)
    (tt-show 5 64)
    ;; the same file, cut short
    (dotimes (i 64) (mem-write 8 (+ tt-out tt-room i) #x5A :le))
    (loop for cut from 0 below n by 32 do
      (when (= 0 (ttf-open *tt-f* tt-file cut))
        (dotimes (g 7)
          (when (= 0 (ttf-draw *tt-f* g 16 tt-out tt-room)) (setq drawn (+ drawn 1))))))
    (dotimes (i 64) (when (/= #x5A (mem-read 8 (+ tt-out tt-room i) :le)) (setq outside (+ outside 1))))
    (say 0 "cut short: " (udec drawn) " pictures, " (udec outside) " bytes outside"))
  (let ((name (stage-alloc 64)))
    (declare (type u32 name))
    (ttf-named *tt-f* name (put-literal name "wild.ttf")))
  (tt-show-wild 1200 10 24)
  (tt-show-wild 65536 250 24))
