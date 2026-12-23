;;;; look.lisp - the cross bar as it is seen: the places, the motion, the bar, the column under it and an open list.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; The places, the easings and their times are ported from RetroArch v1.22.2 ([RETROARCH] in docs/refs.md:
;;;; menu/drivers/xmb.c, gfx/gfx_animation.c), GPL-3.0-or-later, by way of the C menu (tools/gui/xmb.c), with these
;;;; copyright lines:
;;;;   Copyright (C) 2010-2014 - Hans-Kristian Arntzen
;;;;   Copyright (C) 2011-2018 - Daniel De Matteis
;;;;   Copyright (C) 2012-2015 - Michael Lelli
;;;;   Copyright (C) 2014-2018 - Jean-Andre Santoni
;;;;   Copyright (C) 2016-2019 - Brad Parker
;;;;   Copyright (C) 2018 - Alfredo Monclus
;;;;
;;;; The categories are on one line; the chosen one is large and at a fixed place, and the line moves under it. Its
;;;; items are in a column: the chosen one large below the line, those before it above the line. An open list comes in
;;;; from the right where the column was, and the column goes to the left. Every place is a share of a screen of 1920 by
;;;; 1080, or of 1080 by 1920 for one held upright.
(in-package :gui.xmb)

(defconstant ice (rgb #xB8DCFF))        ; the second words of an item
(defconstant black (rgb #x000000))

(declaim (type double-float *sf* *icon* *across* *down* *bar-x* *bar-y* *label-x* *at-focus* *at-under*)
         (type s32 *px1* *px2* *px3* *head* *foot* *shade* *margin*) (type u32 *upright*))
(defparameter *sf* 1d0)                 ; a dot of the reference screen, in dots
(defparameter *icon* 0d0)               ; the chosen icon's size
(defparameter *across* 0d0)             ; from one category to the next
(defparameter *down* 0d0)               ; from one item to the next
(defparameter *bar-x* 0d0)              ; the middle of the chosen category
(defparameter *bar-y* 0d0)
(defparameter *label-x* 0d0)            ; from an icon's middle to its words
(defparameter *at-focus* 0d0)           ; the chosen item, in steps below the bar; the next one, from it
(defparameter *at-under* 0d0)
(defparameter *px1* 0)                  ; the letters: an item's name, its second words, the hints
(defparameter *px2* 0)
(defparameter *px3* 0)
(defparameter *head* 0)                 ; the rows of the title above and of the hints below
(defparameter *foot* 0)
(defparameter *shade* 0)                ; the words' shadow, dots to the right and down
(defparameter *margin* 0)
(defparameter *upright* 0)

(defun lay-out ()
  "the places for the canvas's size"
  (let* ((w (float *cv-w* 1d0)) (h (float *cv-h* 1d0)) (up (> h w))
         (sf (max 0.42d0 (if up (min (/ w 1080d0) (/ h 1920d0)) (min (/ w 1920d0) (/ h 1080d0))))))
    (declare (type double-float w h sf))
    (setq *upright* (if up 1 0) *sf* sf
          *icon* (* (if up 112d0 128d0) sf)
          *across* (* (if up 185d0 192d0) sf)
          *bar-x* (+ (* (if up 56d0 336d0) sf) *across*)
          *bar-y* (* 272d0 sf)
          *label-x* (* (if up 76d0 85d0) sf)
          *at-focus* (if up 2d0 3d0) *at-under* (if up 3d0 5d0)
          *px1* (truncate (max (* (if up 30d0 32d0) sf) (if up 15d0 13d0)))
          *px2* (truncate (max (* (if up 22d0 21d0) sf) (if up 12d0 11d0)))
          *px3* (truncate (max (* (if up 18d0 17d0) sf) (if up 11d0 10d0)))
          *down* (max (* (if up 82d0 64d0) sf) (* (float *px1* 1d0) 1.9d0))
          *shade* (truncate (+ (max 1d0 (min 2d0 (* 3d0 sf))) 0.5d0))
          *margin* (truncate (max 16d0 (* 28d0 sf)))
          *head* (+ (line-height face-regular *px1*) (truncate (max 18d0 (* 26d0 sf))))
          *foot* (+ (line-height face-regular *px3*) (truncate (max 14d0 (* 18d0 sf))))))
  nil)

(defun step-y (d list)
  "where the item D steps after the chosen one is; in an open list (LIST 1) no gap is left for the bar"
  (declare (type s32 d) (type u32 list))
  (+ *bar-y* (* *down* (cond ((= d 0) *at-focus*)
                             ((> d 0) (+ (float d 1d0) *at-under*))
                             ((= list 1) (+ (- *at-focus* 0.8d0) (float d 1d0)))
                             (t (- (float d 1d0) 1d0))))))

(defun item-y (d list)
  "the same between two steps, while the column moves"
  (declare (type double-float d) (type u32 list))
  (let* ((k (whole-below d)) (y (step-y k list)))
    (declare (type s32 k) (type double-float y))
    (+ y (* (- (step-y (+ k 1) list) y) (- d (float k 1d0))))))

;;; ---- the motion: each value follows its aim in a sixth of a second -----------------------

(defconstant move-bar 0)                ; which category is under the chosen place
(defconstant move-items 0)              ; + a category (1 to 5): which of its items is
(defconstant move-rows 6)               ; the open list's
(defconstant move-list 7)               ; how far a list is open
(defconstant move-in 8)                 ; how far the bar has come in, at the start
(defconstant move-light 9)              ; the ground's light, before that
(defconstant delay 0.16666667d0)
(defconstant mark-stands 1d0 "the seconds from the start's first picture until the bar comes in and the mark goes")

(declaim (type (simple-array double-float (10)) *move-from* *move-to* *move-at* *move*)
         (type (simple-array u8 (10)) *moves*) (type double-float *now* *start-at*) (type u32 *moving* *starting*))
(defparameter *move-from* (make-array 10 :element-type 'double-float :initial-element 0d0))
(defparameter *move-to* (make-array 10 :element-type 'double-float :initial-element 0d0))
(defparameter *move-at* (make-array 10 :element-type 'double-float :initial-element 0d0))
(defparameter *move* (make-array 10 :element-type 'double-float :initial-element 0d0)) ; the values
(defparameter *moves* (make-array 10 :element-type 'u8 :initial-element 0)) ; 1: it has had an aim
(defparameter *now* 0d0)                ; the picture's time, in seconds
(defparameter *moving* 0)               ; 1: a value is on its way, so the next picture is another
(defparameter *starting* 0)             ; 1: the ground gets its light and the mark is there; 2: as 1, and the mark was
                                        ; there before the ground

(defparameter *start-at* -1d0)          ; when the start had its first picture, below 0: it has had none

(defun start-over (ui how)
  "the start from the first picture on: the bar comes in from two categories to the right, with HOW for *STARTING*"
  (declare (type xmb ui) (type u32 how))
  (dotimes (i 10) (setf (aref *moves* i) 0 (aref *move* i) 0d0))
  (setf (aref *move* move-bar) (float (+ (ui-category ui) 1) 1d0))
  (setq *starting* how *start-at* -1d0)
  nil)

(defun out-quad (k)
  (declare (type double-float k))
  (cond ((<= k 0d0) 0d0) ((>= k 1d0) 1d0) (t (* (- k) (- k 2d0)))))

(defun out-circle (k)
  (declare (type double-float k))
  (let ((b (- (max 0d0 (min 1d0 k)) 1d0)))
    (declare (type double-float b))
    (sqrt (- 1d0 (* b b)))))

(defun follow (i aim time straight)
  "the value I on its way to AIM, which it reaches after TIME seconds"
  (declare (type u32 i straight) (type double-float aim time))
  (when (or (= 0 (aref *moves* i)) (/= aim (aref *move-to* i)))
    (setf (aref *move-from* i) (aref *move* i) (aref *move-to* i) aim (aref *move-at* i) *now* (aref *moves* i) 1))
  (let* ((k (/ (- *now* (aref *move-at* i)) time)) (from (aref *move-from* i)))
    (declare (type double-float k from))
    (setf (aref *move* i) (if (>= k 1d0) aim (+ from (* (- aim from) (if (= straight 1) k (out-quad k))))))
    (when (< k 1d0) (setq *moving* 1)))
  nil)

(defun jump (i aim)
  "the value I is AIM at once"
  (declare (type u32 i) (type double-float aim))
  (setf (aref *move* i) aim (aref *move-to* i) aim (aref *move-from* i) aim (aref *move-at* i) -1d9 (aref *moves* i) 1)
  nil)

;;; ---- the words ---------------------------------------------------------------------------

(declaim (type u32 *line* *line-n*))
(defparameter *line* 0)                 ; a line put together from parts, SLOT-SIZE bytes at most
(defparameter *line-n* 0)

(defun add-code (c)
  "the character C (below U+10000) at the line's end, as UTF-8"
  (declare (type u32 c))
  (when (< (+ *line-n* 4) slot-size)
    (macrolet ((put (v) `(progn (mem-write 8 (+ *line* *line-n*) ,v) (setq *line-n* (+ *line-n* 1)))))
      (cond ((< c #x80) (put c))
            ((< c #x800) (put (logior #xC0 (ash c -6))) (put (logior #x80 (logand c 63))))
            (t (put (logior #xE0 (logand 15 (ash c -12)))) (put (logior #x80 (logand (ash c -6) 63)))
               (put (logior #x80 (logand c 63)))))))
  nil)

(defun add-bytes (at n upper)
  "N bytes at AT; UPPER 1: a to z as capitals"
  (declare (type u32 at n upper))
  (dotimes (i (min n (- slot-size (min slot-size (+ *line-n* 1)))))
    (let ((c (mem-read 8 (+ at i))))
      (mem-write 8 (+ *line* *line-n*) (if (and (= upper 1) (>= c 97) (<= c 122)) (- c 32) c))
      (setq *line-n* (+ *line-n* 1))))
  nil)

(defun add-text (at)
  (declare (type u32 at))
  (add-bytes at (cstr-len at slot-size) 0))

(defun add-number (v)
  (declare (type u32 v))
  (let ((unit 1))
    (declare (type u32 unit))
    (loop while (>= (floor v unit) 10) do (setq unit (* unit 10)))
    (loop while (> unit 0) do (add-code (+ 48 (mod (floor v unit) 10))) (setq unit (floor unit 10))))
  nil)

(defmacro line-of (&rest parts)
  "a new line of PARTS: a string, (:text AT), (:number V) or (:code C)"
  `(progn (setq *line-n* 0)
          ,@(loop for p in parts
                  collect (cond ((stringp p) `(setq *line-n* (+ *line-n* (put-literal (+ *line* *line-n*) ,p))))
                                ((eq (car p) :text) `(add-text ,(second p)))
                                ((eq (car p) :number) `(add-number ,(second p)))
                                (t `(add-code ,(second p)))))))

(defun words (x y w s n face px col a)
  "a line with its shadow, cut to the width W"
  (declare (type s32 x y w a) (type u32 s n face px col))
  (when (and (> a 0) (> w 0) (> n 0))
    (text-fit (+ x *shade*) (+ y *shade*) w s n face px black (truncate (* a 125) 255))
    (text-fit x y w s n face px col a))
  nil)

;;; ---- what the lists hold -----------------------------------------------------------------

(defun list-size (ui panel cat)
  "the items of the category CAT, or the rows of the open list PANEL"
  (declare (type xmb ui) (type u32 panel cat))
  (cond ((= panel 2) (+ 2 (ui-entries ui)))
        ((= panel 1) (+ 1 (ui-folders ui)))
        ((= panel 3) (filtered-game ui 0))
        ((= cat 1) (+ 1 (ui-games ui)))
        ((= cat 2) (max 1 (logcount (ui-machines ui))))
        ((= cat 5) 2)
        (t 1)))

(defun row-count (ui) (declare (type xmb ui)) (list-size ui (ui-panel ui) (ui-category ui)))

(defun game-of (ui panel cat row)
  "the game in this row, 0 when it is none"
  (declare (type xmb ui) (type u32 panel cat row))
  (cond ((= panel 3) (filtered-game ui row))
        ((and (= panel 0) (= cat 1) (<= row (ui-games ui))) row)
        (t 0)))

(defun name-of (ui panel cat row)
  "the words of a row that is no game"
  (declare (type xmb ui) (type u32 panel cat row))
  (cond ((= panel 2) (slot-address ui (if (<= row 2) (+ 12 row) (+ 29 row))))
        ((= panel 1) (if (= row 1) (slot-address ui 12) (folder-at ui (- row 1))))
        ((= cat 1) (slot-address ui 9))
        ((= cat 5) (slot-address ui (if (= row 1) 9 15)))
        ((and (= cat 2) (> (ui-machines ui) 0)) (slot-address ui (+ 735 (machine-index ui row))))
        (t (slot-address ui (+ 17 cat)))))

(defun row-label (ui row)
  "the words of this row of what is open now: a game's file, else the row's own"
  (declare (type xmb ui) (type u32 row))
  (let ((game (game-of ui (ui-panel ui) (ui-category ui) row)))
    (declare (type u32 game))
    (if (> game 0) (aref (ui-name ui) game) (name-of ui (ui-panel ui) (ui-category ui) row))))

(defun ending (p n)
  "where the last point of a file's name is, N for none"
  (declare (type u32 p n))
  (dotimes (i n n)
    (when (= 46 (mem-read 8 (+ p (- n i 1)))) (return (- n i 1)))))

(defconstant kind-disc 0)
(defconstant kind-package 1)
(defconstant kind-cartridge 2)
(defconstant kind-program 3)

(defun kind-of (ui p n)
  "a game's kind, by the ending P of N bytes"
  (declare (type xmb ui) (type u32 p n))
  (dotimes (j format-count kind-program)
    (let ((e (slot-address ui (+ 672 j))))
      (when (and (= n (cstr-len e slot-size)) (bytes-equal-ci e p n)) (return (aref *format-kinds* j))))))

(defun icon-of (ui panel cat row)
  "the sign of a row that is no game"
  (declare (type xmb ui) (type u32 panel cat row))
  (cond ((= panel 2) (cond ((= row 1) icon-check) ((= row 2) icon-back) (t icon-folder)))
        ((= panel 1) (if (= row 1) icon-more icon-folder))
        ((= cat 1) icon-folder)
        ((= cat 2) (if (= 0 (ui-machines ui)) icon-info icon-consoles))
        ((= cat 3) icon-make)
        ((= cat 4) icon-page)
        (t (if (= row 1) icon-folder icon-quit))))

;;; ---- the picture -------------------------------------------------------------------------

(defmacro share (a k) "the opacity A times K" `(truncate (* (float ,a 1d0) ,k)))

(defun list-shift ()
  "how far the bar and its column have gone to the left for an open list"
  (* (- (min (* *across* 1.15d0) (- *bar-x* (* *icon* 1.15d0)))) (out-quad (aref *move* move-list))))

(defun draw-bar (ui a)
  (declare (type xmb ui) (type s32 a))
  (let* ((open (aref *move* move-list)) (others (share a (- 1d0 (out-circle open)))) (shift (list-shift)))
    (declare (type double-float open shift) (type s32 others))
    (dotimes (k 5)
      (let* ((d (- (float k 1d0) (aref *move* move-bar))) (x (+ *bar-x* (* d *across*) shift))
             (near (- 1d0 (min 1d0 (abs d))))
             (al (if (and (= (+ k 1) (ui-category ui)) (> open 0d0) (= *upright* 0))
                     (share a (- 1d0 (* 0.18d0 (out-circle open))))
                     (share others (+ 0.72d0 (* 0.28d0 near))))))
        (declare (type double-float d x near) (type s32 al))
        (when (and (>= x (- *across*)) (<= x (+ (float *cv-w* 1d0) *across*)))
          (draw-icon (cond ((= k 0) icon-games) ((= k 1) icon-consoles) ((= k 2) icon-make) ((= k 3) icon-messages)
                           (t icon-settings))
                     x *bar-y* (* *icon* (+ 0.5d0 (* 0.5d0 near)) 0.78d0) al)))))
  nil)

(defun draw-item (ui panel cat row x y near icon-a words-a right)
  "one row of a list: its sign around (X, Y), its name, and for the chosen one its second words"
  (declare (type xmb ui) (type u32 panel cat row) (type double-float x y near) (type s32 icon-a words-a right))
  (let* ((game (game-of ui panel cat row)) (name (if (> game 0) (aref (ui-name ui) game) (name-of ui panel cat row)))
         (n (cstr-len name slot-size)) (end (if (> game 0) (ending name n) n)) (tail (+ name end 1))
         (tail-n (if (< end n) (- n end 1) 0)) (kind (if (> game 0) (kind-of ui tail tail-n) 0))
         (chosen (> near 0.5d0)) (lx (truncate (+ x *label-x*))) (lh (line-height face-regular *px1*))
         (more (share words-a (* (- near 0.5d0) 2d0))) (used 0)
         (ty (truncate (- y (/ (float lh 1d0) 2d0) (if (and chosen (> game 0)) (* (float *px2* 1d0) 0.3d0) 0d0)))))
    (declare (type u32 game name n end tail tail-n kind) (type s32 lx lh more used ty))
    (draw-icon (cond ((= game 0) (icon-of ui panel cat row))
                     ((= kind kind-disc) icon-disc) ((= kind kind-package) icon-box)
                     ((= kind kind-cartridge) icon-cart) (t icon-window))
               x y (* *icon* (+ 0.5d0 (* 0.5d0 near)) 0.8d0) icon-a)
    (when (<= words-a 0) (return-from draw-item nil))
    (when (and chosen (= *upright* 0))
      (line-of)
      (cond ((> game 0) (add-code 46) (add-bytes tail tail-n 1))
            ((and (= panel 0) (= cat 1))
             (line-of (:number (ui-folders ui)) " folder")
             (when (/= (ui-folders ui) 1) (add-code 115))))
      (when (> *line-n* 0)
        (let* ((w (text-width *line* *line-n* face-bold *px2*)) (vx (- right w)))
          (declare (type s32 w vx))
          (when (> vx (+ lx (truncate (max (* 140d0 *sf*) (* (float *px1* 1d0) 5d0)))))
            (words vx (+ ty (truncate (- lh (line-height face-bold *px2*)) 2)) (+ w 4) *line* *line-n* face-bold *px2*
                   ice more)
            (setq used (+ w (truncate (max 18d0 (* 28d0 *sf*)))))))))
    (words lx ty (- right lx used) name end (if chosen face-bold face-regular) *px1* white words-a)
    (when (and chosen (> game 0))
      (cond ((= kind kind-disc) (line-of "Disc image (.")) ((= kind kind-package) (line-of "Package (."))
            ((= kind kind-cartridge) (line-of "Cartridge (.")) (t (line-of "Program (.")))
      (add-bytes tail tail-n 0)
      (add-code 41)
      (words lx (+ ty lh (truncate (max 2d0 (* 3d0 *sf*)))) (- right lx used) *line* *line-n* face-regular *px2* ice
             (share words-a (* (- near 0.5d0) 2d0 0.88d0)))))
  nil)

(defun draw-column (ui panel cat a)
  "the items of CAT, or the rows of the open list PANEL"
  (declare (type xmb ui) (type u32 panel cat) (type s32 a))
  (let* ((open (aref *move* move-list)) (shut (- 1d0 (out-circle open))) (list (if (= panel 0) 0 1))
         (pos (aref *move* (if (= panel 0) (+ move-items cat) move-rows)))
         (x (if (= panel 0)
                ;; along with the bar
                (+ *bar-x* (* (- (float cat 1d0) 1d0 (aref *move* move-bar)) *across*) (list-shift))
                (+ (if (= *upright* 1) (* *icon* 0.7d0) *bar-x*) (* *icon* 2d0 (- 1d0 (out-quad open))))))
         (right (- *cv-w* (truncate (max (if (= panel 0) 24d0 20d0) (* 48d0 *sf*)))))
         (chosen (if (= panel 0) (aref (ui-cursor ui) cat) 0)) (words-a (share a shut)))
    (declare (type double-float open shut pos x) (type u32 list chosen) (type s32 right words-a))
    (canvas-clip 0 *head* *cv-w* (- *cv-h* *head* (if (or (/= panel 0) (= cat 5)) *foot* 12)))
    (dotimes (i (list-size ui panel cat))
      (let* ((d (- (float i 1d0) pos)) (y (item-y d list)) (near (- 1d0 (min 1d0 (abs d)))))
        (declare (type double-float d y near))
        (when (and (>= y (- (float *clip-y0* 1d0) *icon*)) (<= y (+ (float *clip-y1* 1d0) *icon*)))
          (if (= panel 0)
              ;; the chosen item's sign stays beside an open list
              (let ((sign (if (and (= (+ i 1) chosen) (= *upright* 0)) a words-a)))
                (declare (type s32 sign))
                (draw-item ui 0 cat (+ i 1) x y near (share sign (+ 0.72d0 (* 0.28d0 near)))
                           (truncate (* words-a (truncate (+ 183.6d0 (* 71.4d0 near)))) 255) right))
              (let ((al (share a (+ 0.68d0 (* 0.32d0 near)))))
                (declare (type s32 al))
                (draw-item ui panel cat (+ i 1) x y near al al right))))))
    (canvas-noclip))
  nil)

(defun draw-title (ui a)
  "the category's name and the open list's above, and how many games there are"
  (declare (type xmb ui) (type s32 a))
  (let ((used 0) (panel (ui-panel ui)))
    (declare (type s32 used) (type u32 panel))
    (when (and (= panel 0) (= *upright* 0))
      (line-of (:number (ui-games ui)) " game")
      (when (/= (ui-games ui) 1) (add-code 115))
      (let ((w (text-width *line* *line-n* face-regular *px2*)))
        (declare (type s32 w))
        (words (- *cv-w* *margin* w) (truncate (- *head* (line-height face-regular *px2*)) 2) (+ w 2) *line* *line-n*
               face-regular *px2* ice (truncate (* a 225) 255))
        (setq used (+ w *margin*))))
    (line-of (:text (slot-address ui (+ 3 (ui-category ui)))))
    (when (/= panel 0)
      (add-code 32) (add-code 32) (add-code #x203A) (add-code 32) (add-code 32)
      (add-text (slot-address ui (cond ((= panel 1) 9) ((= panel 2) 2)
                                       (t (+ 735 (machine-index ui (aref (ui-cursor ui) 2))))))))
    (words *margin* (truncate (- *head* (line-height face-regular *px1*)) 2) (- *cv-w* (* 2 *margin*) used) *line*
           *line-n* face-regular *px1* white a))
  nil)

(defun draw-notes (ui a)
  "a message in a dark box, and what the buttons do"
  (declare (type xmb ui) (type s32 a))
  (when (/= 0 (ui-status ui))
    (let* ((s (slot-address ui (ui-status ui))) (n (cstr-len s slot-size))
           (w (min (+ (text-width s n face-regular *px2*) (* 2 *px2*)) (- *cv-w* (* 2 *margin*))))
           (h (+ (line-height face-regular *px2*) (truncate (max 12d0 (* 16d0 *sf*)))))
           (x (truncate (- *cv-w* w) 2)) (y (- *cv-h* *foot* h (truncate (max 8d0 (* 12d0 *sf*))))))
      (declare (type u32 s n) (type s32 w h x y))
      (round-box x y w h (truncate h 2) black (truncate (* a 135) 255))
      (text-fit (+ x *px2*) (+ y (truncate (- h (line-height face-regular *px2*)) 2)) (- w (* 2 *px2*)) s n face-regular
                *px2* white a)))
  (when (or (/= 0 (ui-panel ui)) (= 5 (ui-category ui)))
    (let ((s (slot-address ui 25)))
      (declare (type u32 s))
      (words *margin* (+ (- *cv-h* *foot*) (truncate (- *foot* (line-height face-regular *px3*)) 2))
             (- *cv-w* (* 2 *margin*)) s (cstr-len s slot-size) face-regular *px3* ice
             (truncate (* a 195) 255))))
  nil)

(defun look-step (ui seconds)
  "every value on its way at the time SECONDS -> 1 while one moves"
  (declare (type xmb ui) (type double-float seconds))
  (setq *now* seconds *moving* 0)
  (let ((cat (ui-category ui)))
    (declare (type u32 cat))
    (when (= 0 (ui-panel ui)) (setf (aref (ui-cursor ui) cat) (ui-row ui)))
    ;; first the ground gets its light under the mark, then the bar comes to its category. The C menu's bar comes at
    ;; once; on a PS3 the mark got lost that way
    (let ((in 1))
      (declare (type u32 in))
      (cond ((= *starting* 0) (setf (aref *move* move-light) 1d0))
            (t (when (< *start-at* 0d0) (setq *start-at* seconds))
               (follow move-light 1d0 (* 2d0 delay) 1)
               (when (< seconds (+ *start-at* mark-stands)) (setq in 0 *moving* 1))))
      (when (= in 1) (follow move-bar (float (- cat 1) 1d0) delay 0))
      (follow move-in (float in 1d0) (* 4d0 delay) 1))
    (loop for i from 1 to 5 do
      (follow (+ move-items i) (float (- (aref (ui-cursor ui) i) 1) 1d0) delay 0))
    (when (/= 0 (ui-panel ui)) (follow move-rows (float (- (ui-row ui) 1) 1d0) delay 0))
    (follow move-list (if (= 0 (ui-panel ui)) 0d0 1d0) delay 1)
    (when (>= (aref *move* move-in) 1d0) (setq *starting* 0)))
  *moving*)

(defun draw-look (ui)
  "the menu over the ground, on the canvas"
  (declare (type xmb ui))
  (let* ((a (share 255 (out-circle (aref *move* move-in)))) (at (aref *move* move-bar))
         (k (whole-below (+ at 0.5d0))) (away (* 2d0 (abs (- (float k 1d0) at)))))
    (declare (type s32 a k) (type double-float at away))
    (draw-bar ui a)
    ;; the column of the category that is nearest to the chosen place fades in as it comes there
    (when (and (<= away 1d0) (>= k 0) (< k 5))
      (draw-column ui 0 (+ k 1) (share a (out-circle (- 1d0 away)))))
    (when (and (/= 0 (ui-panel ui)) (> (aref *move* move-list) 0.001d0))
      (let ((shown (share 255 (out-circle (aref *move* move-list)))))
        (declare (type s32 shown))
        (when (= *upright* 0)           ; the way back, beside the column that went to the left
          (draw-icon icon-back (max 18d0 (- (+ *bar-x* (list-shift)) (* *icon* 0.78d0))) (item-y 0d0 0)
                     (float (truncate (max 18d0 (* *icon* 0.28d0))) 1d0) (truncate (* shown 185) 255)))
        (draw-column ui (ui-panel ui) (ui-category ui) shown)))
    (draw-title ui a)
    (draw-notes ui a))
  nil)
