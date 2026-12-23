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
(defconstant mint (rgb #x8EF0B0))       ; ready, on
(defconstant amber (rgb #xF8D878))      ; needed
(defmacro mark-colour (mark)
  `(let ((k ,mark)) (declare (type u32 k)) (cond ((= k mark-needed) amber) ((= k mark-none) ice) (t mint))))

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
(defconstant move-items 0)              ; + a category's number + 1 (1 to 16): which of its items is
(defconstant move-rows 17)              ; the open list's
(defconstant move-list 18)              ; how far a list is open
(defconstant move-in 19)                ; how far the bar has come in, at the start
(defconstant move-light 20)             ; the ground's light, before that
(defconstant move-dialog 21)            ; how far a dialog is there
(defconstant delay 0.16666667d0)
(defconstant mark-stands 1d0 "the seconds from the start's first picture until the bar comes in and the mark goes")

(declaim (type (simple-array double-float (22)) *move-from* *move-to* *move-at* *move*)
         (type (simple-array u8 (22)) *moves*) (type double-float *now* *start-at*) (type u32 *moving* *starting*))
(defparameter *move-from* (make-array 22 :element-type 'double-float :initial-element 0d0))
(defparameter *move-to* (make-array 22 :element-type 'double-float :initial-element 0d0))
(defparameter *move-at* (make-array 22 :element-type 'double-float :initial-element 0d0))
(defparameter *move* (make-array 22 :element-type 'double-float :initial-element 0d0)) ; the values
(defparameter *moves* (make-array 22 :element-type 'u8 :initial-element 0)) ; 1: it has had an aim
(defparameter *now* 0d0)                ; the picture's time, in seconds
(defparameter *moving* 0)               ; 1: a value is on its way, so the next picture is another
(defparameter *starting* 0)             ; 1: the ground gets its light and the mark is there; 2: as 1, and the mark was
                                        ; there before the ground

(defparameter *start-at* -1d0)          ; when the start had its first picture, below 0: it has had none

(defun start-over (ui how)
  "the start from the first picture on: the bar comes in from two categories to the right, with HOW for *STARTING*"
  (declare (type xmb ui) (type u32 how))
  (dotimes (i 22) (setf (aref *moves* i) 0 (aref *move* i) 0d0))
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

(defun words (x y w s n face px col a)
  "a line with its shadow, cut to the width W"
  (declare (type s32 x y w a) (type u32 s n face px col))
  (when (and (> a 0) (> w 0) (> n 0))
    (text-fit (+ x *shade*) (+ y *shade*) w s n face px black (truncate (* a 125) 255))
    (text-fit x y w s n face px col a))
  nil)

;;; ---- the picture -------------------------------------------------------------------------

(defmacro share (a k) "the opacity A times K" `(truncate (* (float ,a 1d0) ,k)))

(defun list-shift ()
  "how far the bar and its column have gone to the left for an open list"
  (* (- (min (* *across* 1.15d0) (- *bar-x* (* *icon* 1.15d0)))) (out-quad (aref *move* move-list))))

(defun draw-bar (ui a)
  (declare (type xmb ui) (type s32 a))
  (let* ((open (aref *move* move-list)) (others (share a (- 1d0 (out-circle open)))) (shift (list-shift)))
    (declare (type double-float open shift) (type s32 others))
    (dotimes (k *bar-n*)
      (let* ((d (- (float k 1d0) (aref *move* move-bar))) (x (+ *bar-x* (* d *across*) shift))
             (near (- 1d0 (min 1d0 (abs d))))
             (al (if (and (= (+ k 1) (ui-category ui)) (> open 0d0) (= *upright* 0))
                     (share a (- 1d0 (* 0.18d0 (out-circle open))))
                     (share others (+ 0.72d0 (* 0.28d0 near))))))
        (declare (type double-float d x near) (type s32 al))
        (when (and (>= x (- *across*)) (<= x (+ (float *cv-w* 1d0) *across*)))
          (draw-icon (cat-sign (aref *bar* k))
                     x *bar-y* (* *icon* (+ 0.5d0 (* 0.5d0 near)) 0.78d0) al)))))
  nil)

(defconstant grey 105 "the opacity of a row that this system cannot do, of 255")

(defun draw-check (x y r a)
  "the mark of what is on: a check in a disc of the radius R around (X, Y)"
  (declare (type double-float x y r) (type s32 a))
  (let ((thick (truncate (max 2d0 (* r 0.28d0)))))
    (declare (type s32 thick))
    (disc x y (* r 1.35d0) mint (truncate (* a 55) 255))
    (disc x y r mint a)
    (macrolet ((at (v k) `(truncate (+ ,v (* r ,k)))))
      (draw-line (at x -0.42d0) (at y 0.04d0) (at x -0.1d0) (at y 0.38d0) thick ink a)
      (draw-line (at x -0.1d0) (at y 0.38d0) (at x 0.46d0) (at y -0.34d0) thick ink a)))
  nil)

(defun draw-machine-sign (m x y size a)
  "a machine's sign: its short name in a box, with a point on it when its emulator is here"
  (declare (type u32 m) (type double-float x y size) (type s32 a))
  (when (or (<= a 0) (< size 2d0)) (return-from draw-machine-sign nil))
  (let* ((refused (machine-refused m)) (a (if (= refused 1) (truncate (* a 55) 100) a))
         (left (truncate (- x (/ size 2d0)))) (top (truncate (- y (* size 0.36d0)))) (w (truncate size)) (h (truncate (* size 0.72d0)))
         ;; the letters have two sizes, of the chosen item and of the others, and not one for each step between
         (full (if (> size (* *icon* 0.75d0)) *icon* (* *icon* 0.5d0)))
         (most (- w (truncate (max 6d0 (* size 0.14d0))))) (px 0) (tw 0))
    (declare (type u32 refused px) (type s32 a left top w h most tw) (type double-float full))
    (setq *line-n* 0)
    (machine-text m 0)
    (let ((n (min 6 *line-n*)))
      (declare (type u32 n))
      (dotimes (i n) (let ((c (mem-read 8 (+ *line* i)))) (when (and (>= c 97) (<= c 122)) (mem-write 8 (+ *line* i) (- c 32)))))
      (round-box left top w h (truncate (* size 0.14d0)) white a)
      (setq px (truncate (max 8d0 (* full (if (> n 4) 0.2d0 0.27d0)))) tw (text-width *line* n face-bold px))
      (loop while (and (> tw most) (> px 7)) do (setq px (- px 1) tw (text-width *line* n face-bold px)))
      (text-fit (- (truncate x) (truncate tw 2)) (- (truncate y) (truncate (line-height face-bold px) 2)) (+ tw 2) *line* n
                face-bold px ink a))
    (when (and (= refused 0) (/= 0 (aref *kits* m)))
      (let ((r (max 3.5d0 (* size 0.11d0))))
        (declare (type double-float r))
        (let ((dx (- (float (+ left w) 1d0) (* r 0.7d0))) (dy (- (float (+ top h) 1d0) (* r 0.7d0))))
          (declare (type double-float dx dy))
          (disc dx dy (+ r 1.5d0) ink a)
          (disc dx dy r mint a)))))
  nil)

(defun draw-banks (o x y w h a)
  "the board's banks for the size in the row of the memory O, in a strip: a stick for each SIMM with its size under it, an empty
   socket dark -> 1, or 0: the board has no table, the size is none of it, or there is no room"
  (declare (type u32 o) (type s32 x y w h a))
  (let ((line 99))
    (declare (type u32 line))
    (dotimes (l (memory-lines o)) (when (= *memory-mib* (memory-cell o l 0)) (setq line l)))
    (when (or (= *memory-mib* 0) (= line 99)) (return-from draw-banks 0))
    (line-of "Bank 0")
    (let* ((banks (option-number o 4)) (simms (option-number o 2)) (bits (option-number o 3)) (sticks (* banks simms))
           (gap (truncate (max 6d0 (* 10d0 *sf*)))) (name-w (+ gap (text-width *line* *line-n* face-regular *px3*)))
           (sw (truncate (- w (* name-w banks) (* gap (- sticks banks)) (* 3 gap (- banks 1))) (max 1 sticks)))
           (sh (truncate (max 14d0 (* (float h 1d0) 0.5d0)))) (top (+ y (truncate (- h sh) 2))) (at x))
      (declare (type u32 banks simms bits sticks) (type s32 gap name-w sw sh top at))
      (when (or (< sw 24) (= simms 0)) (return-from draw-banks 0))
      (dotimes (b banks)
        (let ((deep (memory-cell o line (+ b 1))) (chip (truncate sw 9)))
          (declare (type u32 deep) (type s32 chip))
          (line-of "Bank " (:number b))
          (words at (+ top (truncate (- sh (line-height face-regular *px3*)) 2)) name-w *line* *line-n* face-regular *px3* ice
                 (truncate (* a 200) 255))
          (setq at (+ at name-w))
          (dotimes (s simms)
            (if (> deep 0)
                (progn
                  (round-box at top sw sh 3 mint (truncate (* a 200) 255))
                  ;; the DRAMs on its face
                  (when (> chip 2)
                    (dotimes (c 4)
                      (fill-box (+ at chip (* 2 c chip)) (+ top (truncate sh 4)) chip (truncate sh 2) ink (truncate (* a 120) 255))))
                  (line-of (:number (floor (* deep bits) 8)) " MiB")
                  (let ((tw (text-width *line* *line-n* face-bold *px3*)))
                    (declare (type s32 tw))
                    (when (< tw (- sw 4))
                      (words (+ at (truncate (- sw tw) 2)) (+ top sh 2) (+ tw 2) *line* *line-n* face-bold *px3* white a))))
                (progn
                  (round-box at top sw sh 3 white (truncate (* a 40) 255))
                  (round-box (+ at 2) (+ top 2) (- sw 4) (- sh 4) 2 ink (truncate (* a 60) 255))))
            (setq at (+ at sw gap)))
          (setq at (+ at (* 2 gap)))))))
  1)

(defun draw-item (tb i x y near icon-a words-a right)
  "row I (from 0) of TB: its sign around (X, Y), its name and its value, and for the chosen one its second words"
  (declare (type table tb) (type u32 i) (type double-float x y near) (type s32 icon-a words-a right))
  (when (= row-grey (aref (tb-state tb) i))
    (setq icon-a (truncate (* icon-a grey) 255) words-a (truncate (* words-a grey) 255)))
  (let* ((name (aref (tb-title tb) i)) (value (aref (tb-value tb) i)) (about (aref (tb-about tb) i))
         (value-n (cstr-len value slot-size)) (about-n (cstr-len about slot-size))
         (chosen (> near 0.5d0)) (why-a (if (= row-grey (aref (tb-state tb) i)) (truncate (* words-a 255) grey) words-a))
         (lx (truncate (+ x *label-x*))) (lh (line-height face-regular *px1*))
         (more (share words-a (* (- near 0.5d0) 2d0))) (used 0) (mark (aref (tb-mark tb) i)) (on (if (= mark mark-on) 1 0))
         (face (if (or chosen (= on 1)) face-bold face-regular))
         (ty (truncate (- y (/ (float lh 1d0) 2d0) (if (and chosen (> about-n 0)) (* (float *px2* 1d0) 0.3d0) 0d0)))))
    (declare (type u32 name value about value-n about-n mark on face) (type s32 why-a lx lh more used ty))
    (if (or (= act-machine (aref (tb-act tb) i)) (= act-mine (aref (tb-act tb) i)))
        (draw-machine-sign (logand 255 (aref (tb-arg tb) i)) x y (* *icon* (+ 0.5d0 (* 0.5d0 near))) icon-a)
        (draw-icon-in (if (= on 1) mint white) (aref (tb-sign tb) i) x y (* *icon* (+ 0.5d0 (* 0.5d0 near)) 0.8d0) icon-a))
    (when (<= words-a 0) (return-from draw-item nil))
    (when (and chosen (> value-n 0))
      ;; on a screen held upright it has a third of the width at most
      (let* ((whole (text-width value value-n face-bold *px2*)) (w (if (= *upright* 0) whole (min whole (truncate (- right lx) 3))))
             (vx (- right w)))
        (declare (type s32 whole w vx))
        (when (> vx (+ lx (truncate (max (* 140d0 *sf*) (* (float *px1* 1d0) 5d0)))))
          (words vx (+ ty (truncate (- lh (line-height face-bold *px2*)) 2)) (+ w 4) value value-n face-bold *px2* (mark-colour mark) more)
          (setq used (+ w (truncate (max 18d0 (* 28d0 *sf*))))))))
    (let* ((name-n (cstr-len name slot-size)) (r (max 6.5d0 (* (float lh 1d0) 0.34d0))) (gap (truncate (max 10d0 (* 14d0 *sf*))))
           (room (- right lx used (if (= on 1) (+ gap 6 (truncate (* r 2d0))) 0))))
      (declare (type u32 name-n) (type double-float r) (type s32 gap room))
      (words lx ty room name name-n face *px1* white words-a)
      (when (and (= on 1) (> room 0))
        (draw-check (+ (float (+ lx (min room (text-width name name-n face *px1*)) gap) 1d0) r)
                    (+ (float ty 1d0) (* (float lh 1d0) 0.52d0)) r words-a)))
    ;; the banks of a board stand in the place of their words
    (when (and chosen (= act-memory (aref (tb-act tb) i)))
      (when (= 1 (draw-banks (aref (tb-arg tb) i) lx (+ ty lh (truncate (max 3d0 (* 5d0 *sf*)))) (- right lx)
                             (truncate (* (float lh 1d0) 1.6d0)) (share words-a (* (- near 0.5d0) 2d0))))
        (setq about-n 0)))
    (when (and chosen (> about-n 0))
      (words lx (+ ty lh (truncate (max 2d0 (* 3d0 *sf*)))) (- right lx used) about about-n face-regular *px2* ice
             ;; why a grey row is grey is as light as any other row's words
             (share why-a (* (- near 0.5d0) 2d0 0.88d0)))))
  nil)

(defun draw-log (ui a)
  "the messages in small letters, the last at the foot, or those up to the chosen one"
  (declare (type xmb ui) (type s32 a))
  (let* ((h (+ (line-height face-regular *px2*) (truncate (max 2d0 (* 3d0 *sf*))))) (n (tb-n *rows*))
         (x (truncate (- *bar-x* (* *icon* 0.3d0)))) (top (+ *head* (truncate (max 8d0 (* 12d0 *sf*)))))
         (fit (max 1 (truncate (- *cv-h* *foot* top) h))) (last (min n (max (ui-row ui) (wrap 32 fit)))))
    (declare (type s32 h x top fit) (type u32 n last))
    (dotimes (i (wrap 32 fit))
      (let ((k (+ (max 0 (- last (wrap 32 fit))) i)))
        (declare (type u32 k))
        (when (< k last)
          (let ((at (aref (tb-title *rows*) k)))
            (declare (type u32 at))
            (words x (+ top (* h i)) (- *cv-w* x *margin*) at (cstr-len at slot-size) face-regular *px2*
                   (if (= k (- (ui-row ui) 1)) white ice) a))))))
  nil)

(defun draw-column (ui panel cat a)
  "the items of the category at the place CAT of the bar (from 1), or the rows of the open list PANEL"
  (declare (type xmb ui) (type u32 panel cat) (type s32 a))
  (let* ((open (aref *move* move-list)) (shut (- 1d0 (out-circle open))) (list (if (= panel 0) 0 1))
         (c (aref *bar* (- cat 1))) (pos (aref *move* (if (= panel 0) (+ move-items c 1) move-rows)))
         (tb (if (= panel 0) *items* *rows*))
         (x (if (= panel 0)
                ;; along with the bar
                (+ *bar-x* (* (- (float cat 1d0) 1d0 (aref *move* move-bar)) *across*) (list-shift))
                (+ (if (= *upright* 1) (* *icon* 0.7d0) *bar-x*) (* *icon* 2d0 (- 1d0 (out-quad open))))))
         (right (- *cv-w* (truncate (max (if (= panel 0) 24d0 20d0) (* 48d0 *sf*)))))
         (chosen (if (= panel 0) (aref (ui-cursor ui) (+ c 1)) 0)) (words-a (share a shut)))
    (declare (type double-float open shut pos x) (type u32 list chosen c) (type s32 right words-a) (type table tb))
    (when (and (= panel 0) (/= c *items-of*)) (make-items ui c))
    (when (= panel panel-log) (draw-log ui a) (return-from draw-column nil))
    (canvas-clip 0 *head* *cv-w* (- *cv-h* *head* (if (or (/= panel 0) (= c cat-settings)) *foot* 12)))
    ;; those that can be in the picture: a list may have thousands
    (loop for i from (wrap 32 (max 0 (- (whole-below pos) 64))) below (min (tb-n tb) (wrap 32 (max 0 (+ (whole-below pos) 66)))) do
      (let* ((d (- (float i 1d0) pos)) (y (item-y d list)) (near (- 1d0 (min 1d0 (abs d)))))
        (declare (type double-float d y near))
        (when (and (>= y (- (float *clip-y0* 1d0) *icon*)) (<= y (+ (float *clip-y1* 1d0) *icon*)))
          (if (= panel 0)
              ;; the chosen item's sign stays beside an open list
              (let ((sign (if (and (= (+ i 1) chosen) (= *upright* 0)) a words-a)))
                (declare (type s32 sign))
                (draw-item tb i x y near (share sign (+ 0.72d0 (* 0.28d0 near)))
                           (truncate (* words-a (truncate (+ 183.6d0 (* 71.4d0 near)))) 255) right))
              (let ((al (share a (+ 0.68d0 (* 0.32d0 near)))))
                (declare (type s32 al))
                (draw-item tb i x y near al al right))))))
    (canvas-noclip))
  nil)

(defun draw-title (ui a)
  "the category's name and the open list's above; at the right how many games and emulators there are, or the list's second
   words"
  (declare (type xmb ui) (type s32 a))
  (let ((used 0) (panel (ui-panel ui)))
    (declare (type s32 used) (type u32 panel))
    (when (= *upright* 0)
      (setq *line-n* 0)
      (cond
        ((= 1 (making-now)) (line-more "Making ") (machine-text *made* 1) (line-more ": ") (add-phase))
        ((= 1 (fetching)) (line-more "Sources: ") (add-sync-phase ui))
        ((= 1 *running*) (line-more "Playing ") (add-running-name ui))
        ((= panel 0)
          (let ((ready 0))
            (declare (type u32 ready))
            (dotimes (m machine-total) (when (/= 0 (aref *kits* m)) (setq ready (+ ready 1))))
            (plural (ui-games ui) " game")
            (add-code 32) (add-code 32) (add-code #xB7) (add-code 32) (add-code 32)
            (add-number ready) (line-more " ready")))
        (t (add-text *list-status*)))
      (let ((w (text-width *line* *line-n* face-regular *px2*)))
        (declare (type s32 w))
        (words (- *cv-w* *margin* w) (truncate (- *head* (line-height face-regular *px2*)) 2) (+ w 2) *line* *line-n*
               face-regular *px2*
               (cond ((or (= 1 (making-now)) (= 1 (fetching))) amber) ((= 1 *running*) mint) ((= panel 0) ice) (t (mark-colour *list-mark*)))
               (truncate (* a 225) 255))
        (setq used (+ w *margin*))))
    (setq *line-n* 0)
    (add-cat-name (cat-now ui))
    (when (/= panel 0)
      (add-code 32) (add-code 32) (add-code #x203A) (add-code 32) (add-code 32)
      (add-text *list-title*))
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
  (when (or (/= 0 (ui-panel ui)) (= cat-settings (cat-now ui)))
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
    (loop for i from 1 to cat-count do
      (follow (+ move-items i) (float (- (aref (ui-cursor ui) i) 1) 1d0) delay 0))
    (when (/= 0 (ui-panel ui)) (follow move-rows (float (- (ui-row ui) 1) 1d0) delay 0))
    (follow move-list (if (= 0 (ui-panel ui)) 0d0 1d0) delay 1)
    (follow move-dialog (if (= 0 (ui-dialog ui)) 0d0 1d0) delay 1)
    (when (>= (aref *move* move-in) 1d0) (setq *starting* 0)))
  *moving*)

;;; ---- a question over the menu -------------------------------------------------------------

(defun button-width (ui i)
  (declare (type xmb ui) (type u32 i))
  (setq *line-n* 0)
  (add-button ui i)
  (+ (text-width *line* *line-n* face-bold *px2*) (* 3 *px2*)))

(defmacro do-buttons ((ui i x w y h) &body body)
  "BODY for each button of the dialog: its number I and its box, all in one line in the middle"
  `(let ((all 0) (,h (truncate (* (float *px2* 1d0) 2.4d0))) (,y (truncate (* (float *cv-h* 1d0) 0.6d0))) (,x 0))
     (declare (type s32 all ,h ,y ,x))
     (dotimes (k (dialog-buttons ,ui)) (setq all (+ all (button-width ,ui k) *px2*)))
     (setq ,x (truncate (- *cv-w* (- all *px2*)) 2))
     (dotimes (,i (dialog-buttons ,ui))
       (let ((,w (button-width ,ui ,i)))
         (declare (type s32 ,w))
         ,@body
         (setq ,x (+ ,x ,w *px2*))))))

(defun button-at (ui px py)
  "the button at (PX, PY), 99: none"
  (declare (type xmb ui) (type double-float px py))
  (do-buttons (ui i x w y h)
    (when (and (>= px (float x 1d0)) (< px (float (+ x w) 1d0)) (>= py (float y 1d0)) (< py (float (+ y h) 1d0)))
      (return-from button-at i)))
  99)

(defun middle-line (y face px col a)
  "the line in the middle of the picture, its top at Y"
  (declare (type s32 y a) (type u32 face px col))
  (let ((w (min (text-width *line* *line-n* face px) (- *cv-w* (* 2 *margin*)))))
    (declare (type s32 w))
    (words (truncate (- *cv-w* w) 2) y (+ w 2) *line* *line-n* face px col a))
  nil)

(defun draw-dialog (ui k)
  "the question, K of the way there: the picture under it dark, its words and its buttons"
  (declare (type xmb ui) (type double-float k))
  (fill-box 0 0 *cv-w* *cv-h* black (share 188 k))
  (when (= 0 (ui-dialog ui)) (return-from draw-dialog nil))
  (let ((a (share 255 k)) (y (truncate (* (float *cv-h* 1d0) 0.38d0))))
    (declare (type s32 a y))
    (cond ((= (ui-dialog ui) dialog-quit)
           (line-of "Quit xspe?") (middle-line y face-bold *px1* white a)
           (line-parts (cond ((and (= 1 *child-open*) (= 1 *running*))
                              (line-more "A build and a game are running now. Quitting stops both."))
                             ((= 1 *child-open*)
                              (line-more "An emulator is being made now. Quitting stops it; what is made so far stays."))
                             ((= 1 *running*) (line-more "A game is running now. Quitting stops it."))
                             (t (line-more "Your choices are kept for the next time."))))
           (middle-line (+ y (* 2 *px1*)) face-regular *px2* ice a))
          ((= (ui-dialog ui) dialog-disk)
           (let* ((o (ash (ui-dialog-arg ui) -5)) (k (logand 31 (ui-dialog-arg ui))) (rw (disk-image ui o k 1))
                  (image (if (= rw 0) (disk-image ui o k 0) rw)))
             (declare (type u32 o k rw image))
             (line-parts "Disk " (add-disk-name o k 1)) (middle-line y face-bold *px1* white a)
             (when (/= image 0) (line-of (:text image)) (middle-line (+ y (* 2 *px1*)) face-regular *px2* ice a))
             (line-of "A commit writes the overlay's changes into the image, then removes the overlay: it cannot be undone.")
             (middle-line (+ y (* 2 *px1*) (* 2 *px2*)) face-regular *px3* ice a)
             (line-of "Remove takes the disk out of the machine only: its files stay.")
             (middle-line (+ y (* 2 *px1*) (* 2 *px2*) (* 2 *px3*)) face-regular *px3* ice a)))
          (t (line-of "This games folder") (middle-line y face-bold *px1* white a)
             (line-of (:text (folder-at ui (+ (ui-dialog-arg ui) 1)))) (middle-line (+ y (* 2 *px1*)) face-regular *px2* ice a)
             (line-of "Remove takes it out of the list only: its files stay.")
             (middle-line (+ y (* 2 *px1*) (* 2 *px2*)) face-regular *px3* ice a)))
    (do-buttons (ui i x w y h)
      (let ((on (if (= i (ui-dialog-row ui)) 1 0)))
        (round-box x y w h (truncate h 2) white (truncate (* a (if (= on 1) 235 45)) 255))
        (setq *line-n* 0)
        (add-button ui i)
        (text (+ x (truncate (- w (text-width *line* *line-n* face-bold *px2*)) 2))
              (+ y (truncate (- h (line-height face-bold *px2*)) 2)) *line* *line-n* face-bold *px2*
              (if (= on 1) black white) a))))
  nil)

(defun draw-look (ui)
  "the menu over the ground, on the canvas"
  (declare (type xmb ui))
  (let* ((a (share 255 (out-circle (aref *move* move-in)))) (at (aref *move* move-bar))
         (k (whole-below (+ at 0.5d0))) (away (* 2d0 (abs (- (float k 1d0) at)))))
    (declare (type s32 a k) (type double-float at away))
    (draw-bar ui a)
    ;; the column of the category that is nearest to the chosen place fades in as it comes there
    (when (and (<= away 1d0) (>= k 0) (< k *bar-n*))
      (draw-column ui 0 (+ k 1) (share a (out-circle (- 1d0 away)))))
    (when (and (/= 0 (ui-panel ui)) (> (aref *move* move-list) 0.001d0))
      (let ((shown (share 255 (out-circle (aref *move* move-list)))))
        (declare (type s32 shown))
        (when (= *upright* 0)           ; the way back, beside the column that went to the left
          (draw-icon icon-back (max 18d0 (- (+ *bar-x* (list-shift)) (* *icon* 0.78d0))) (item-y 0d0 0)
                     (float (truncate (max 18d0 (* *icon* 0.28d0))) 1d0) (truncate (* shown 185) 255)))
        (draw-column ui (ui-panel ui) (ui-category ui) shown)))
    (draw-title ui a)
    (when (> (aref *move* move-dialog) 0.001d0) (draw-dialog ui (out-circle (aref *move* move-dialog))))
    (draw-notes ui a))
  nil)
