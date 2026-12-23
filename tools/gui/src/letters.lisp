;;;; letters.lisp - the menu's words: a font of the machine's own, its glyphs drawn once a size and kept.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The font files are read from the machine (OPEN-FACE: lib's TrueType reader), regular and bold. A glyph is drawn
;;;; when it is first shown and kept with its size and face; when the room or the table is full, all are forgotten and
;;;; drawn again as they come. With no font the letters are the C menu's 5 by 8 ones (font.h), ASCII alone, each of
;;;; their dots as large as fits the size. The text is UTF-8. A line that is too wide ends in three points (TEXT-FIT),
;;;; as the C menu has it (tools/gui/ftlay.c).
(in-package :gui.xmb)

(defconstant face-regular 0)
(defconstant face-bold 1)
(defconstant glyph-slots 2048 "the glyphs kept, a power of two; at most three quarters are in use")
(defconstant glyph-room #x100000 "the bytes for their pictures")

(defparameter *regular* (make-ttf))
(defparameter *bold* (make-ttf))
(declaim (type u32 *faces* *glyph-at* *glyph-end* *glyph-used* *glyphs-dropped*)
         (type (simple-array u32 (2048)) *gl-key* *gl-at*)
         (type (simple-array u16 (2048)) *gl-w* *gl-h* *gl-adv*) (type (simple-array s16 (2048)) *gl-left* *gl-top*))
(defparameter *faces* 0)                ; bit F: the face F is there
(defparameter *glyph-at* 0)             ; where the next picture goes, and the room's end
(defparameter *glyph-end* 0)
(defparameter *glyph-used* 0)
(defparameter *glyphs-dropped* 0)       ; the times that all were forgotten
(defparameter *gl-key* (make-array 2048 :element-type 'u32 :initial-element 0)) ; GLYPH-KEY, 0: a free slot
(defparameter *gl-at* (make-array 2048 :element-type 'u32 :initial-element 0))
(defparameter *gl-w* (make-array 2048 :element-type 'u16 :initial-element 0))
(defparameter *gl-h* (make-array 2048 :element-type 'u16 :initial-element 0))
(defparameter *gl-adv* (make-array 2048 :element-type 'u16 :initial-element 0))
(defparameter *gl-left* (make-array 2048 :element-type 's16 :initial-element 0))
(defparameter *gl-top* (make-array 2048 :element-type 's16 :initial-element 0))

(defun letters-room (at)
  "the glyphs' pictures are kept at AT, GLYPH-ROOM bytes"
  (declare (type u32 at))
  (setq *glyph-at* at *glyph-end* (+ at glyph-room) *glyph-used* 0)
  (dotimes (i glyph-slots) (setf (aref *gl-key* i) 0))
  nil)

(defun open-face (face ea n)
  "the font file at EA is FACE from now on -> 0, or lib's error with its line"
  (declare (type u32 face ea n))
  (let ((r (if (= face face-bold) (ttf-open *bold* ea n) (ttf-open *regular* ea n))))
    (declare (type s32 r))
    (when (= r 0) (setq *faces* (logior *faces* (ash 1 face))))
    r))

(defmacro with-face ((f face) &body body)
  "BODY with F the font of FACE: the regular one where there is no bold one"
  `(let ((,f (if (and (= ,face face-bold) (logbitp face-bold *faces*)) *bold* *regular*)))
     (declare (type ttf ,f))
     ,@body))

(defmacro glyph-key (code face px)
  "a glyph's name, never 0: 21 bits of the character, 10 of the size, 1 of the face"
  `(logior (ash ,code 11) (ash (logand ,px 1023) 1) ,face))

(defun glyph-slot (code face px)
  "the slot of the character CODE at PX pixels, its picture drawn"
  (declare (type u32 code face px))
  (let* ((key (glyph-key code face px)) (i (logand (ash (wrap 32 (* key 2654435761)) -21) (- glyph-slots 1))))
    (declare (type u32 key i))
    (loop
      (let ((k (aref *gl-key* i)))
        (when (= k key) (return-from glyph-slot i))
        (when (= k 0) (return))
        (setq i (logand (+ i 1) (- glyph-slots 1)))))
    (when (or (>= *glyph-used* 1536) (< (- *glyph-end* *glyph-at*) (* 16 px px)))
      (letters-room (- *glyph-end* glyph-room))
      (setq *glyphs-dropped* (wrap 32 (+ *glyphs-dropped* 1)))
      (setq i (logand (ash (wrap 32 (* key 2654435761)) -21) (- glyph-slots 1))))
    (when (= *faces* 0)
      (let ((k (max 1 (floor px 9))) (c (* 8 (- (if (and (>= code 32) (<= code 126)) code 63) 32))))
        (declare (type u32 k c))
        (dotimes (y (* 8 k))
          (dotimes (x (* 5 k))
            (mem-write 8 (+ *glyph-at* (* y 5 k) x)
                       (if (logbitp (- 7 (floor x k)) (aref *font* (+ c (floor y k)))) 255 0) :le)))
        (setf (aref *gl-key* i) key (aref *gl-at* i) *glyph-at* (aref *gl-w* i) (* 5 k) (aref *gl-h* i) (* 8 k)
              (aref *gl-left* i) 0 (aref *gl-top* i) (- (* 7 k)) (aref *gl-adv* i) (* 6 k)
              *glyph-at* (+ *glyph-at* (* 40 k k)) *glyph-used* (+ *glyph-used* 1))
        (return-from glyph-slot i)))
    (with-face (f face)
      (let ((g (ttf-glyph f code)))
        (declare (type u32 g))
        ;; what the bold face lacks, the regular one may have
        (when (and (= g 0) (= face face-bold)) (setq g (ttf-glyph *regular* code)) (when (/= g 0) (setq f *regular*)))
        (ttf-draw f g px *glyph-at* (- *glyph-end* *glyph-at*))
        (setf (aref *gl-key* i) key (aref *gl-at* i) *glyph-at*
              (aref *gl-w* i) *ttf-w* (aref *gl-h* i) *ttf-h* (aref *gl-left* i) *ttf-left* (aref *gl-top* i) *ttf-top*
              (aref *gl-adv* i) (wrap 16 (ttf-advance f g px))
              *glyph-at* (+ *glyph-at* (* *ttf-w* *ttf-h*)) *glyph-used* (+ *glyph-used* 1))))
    i))

(defun line-height (face px)
  "from one line's top to the next one's"
  (declare (type u32 face px))
  (if (= *faces* 0)
      (* 10 (max 1 (floor px 9)))
      (with-face (f face) (ttf-pixels f (+ (- (ttf-ascent f) (ttf-descent f)) (ttf-gap f)) px))))

(defun base-line (face px)
  "from a line's top to its letters' foot, a part of a pixel counted as one"
  (declare (type u32 face px))
  (if (= *faces* 0)
      (* 8 (max 1 (floor px 9)))
      (with-face (f face) (ceiling (* (ttf-ascent f) px) (ttf-upem f)))))

(declaim (type u32 *char-bytes*))
(defparameter *char-bytes* 1)           ; the bytes of the character that NEXT-CHAR gave

(defun next-char (s n)
  "the character at S, N bytes from the end: U+FFFD for a byte that is no UTF-8"
  (declare (type u32 s n))
  (let* ((c (mem-read 8 s)) (k (cond ((< c #x80) 1) ((= (logand c #xE0) #xC0) 2) ((= (logand c #xF0) #xE0) 3)
                                     ((= (logand c #xF8) #xF0) 4) (t 0)))
         (v (if (= k 1) c (logand c (ash #xFF (- (+ k 1)))))))
    (declare (type u32 c k v))
    (setq *char-bytes* 1)
    (when (or (= k 0) (> k n)) (return-from next-char #xFFFD))
    (loop for i from 1 below k do
      (let ((b (mem-read 8 (+ s i))))
        (when (/= (logand b #xC0) #x80) (return-from next-char #xFFFD))
        (setq v (logior (ash (logand v #x3FFFFFF) 6) (logand b #x3F)))))
    (setq *char-bytes* k)
    v))

(defmacro do-chars ((slot s n face px &optional (at (gensym))) &body body)
  "BODY for each character of the N bytes at S, SLOT its glyph's and AT its first byte's place"
  (let ((code (gensym)) (step (gensym)))
    `(let ((,at 0))
       (declare (type u32 ,at))
       (loop while (< ,at ,n) do
         (let* ((,code (next-char (+ ,s ,at) (- ,n ,at))) (,step *char-bytes*) (,slot (glyph-slot ,code ,face ,px)))
           (declare (type u32 ,code ,step ,slot))
           ,@body
           (setq ,at (+ ,at ,step)))))))

(defun text-width (s n face px)
  (declare (type u32 s n face px))
  (let ((w 0))
    (declare (type s32 w))
    (part part-letters (do-chars (g s n face px) (setq w (+ w (aref *gl-adv* g)))))
    w))

(defun text (x y s n face px col a)
  "the N bytes at S from X on, the line's top at Y -> the width"
  (declare (type s32 x y a) (type u32 s n face px col))
  (let ((at-x x) (foot (+ y (base-line face px))))
    (declare (type s32 at-x foot))
    (part part-letters (do-chars (g s n face px)
        (let* ((w (aref *gl-w* g)) (at (aref *gl-at* g))
               (left (+ at-x (aref *gl-left* g))) (top (+ foot (aref *gl-top* g))))
          (declare (type s32 left top) (type u32 w at))
          (when (> a 0)
            (loop for row from (max top *clip-y0*) below (min (+ top (aref *gl-h* g)) *clip-y1*) do
              (loop for col1 from (max left *clip-x0*) below (min (+ left w) *clip-x1*) do
                (let ((v (truncate (* (mem-read 8 (+ at (* (- row top) w) (- col1 left))) (min a 255)) 255)))
                  (declare (type s32 v))
                  (when (> v 0)
                    (let ((d (dot-at col1 row)))
                      (mem-write 32 d (mix (mem-read 32 d :le) col v) :le)))))))
          (setq at-x (+ at-x (aref *gl-adv* g))))))
    (- at-x x)))

(defmacro points (face px &optional x y col a)
  "three points: their width, or drawn at (X, Y)"
  (if x
      `(let ((x ,x)) (declare (type s32 x)) (dotimes (i 3) (setq x (+ x (text x ,y (point) 1 ,face ,px ,col ,a)))))
      `(* 3 (aref *gl-adv* (glyph-slot 46 ,face ,px)))))

(declaim (type u32 *point*))
(defparameter *point* 0)                ; one full stop in guest memory
(defun point ()
  (when (= *point* 0) (setq *point* (stage-alloc 4)) (mem-write 8 *point* 46 :le))
  *point*)

(defun text-fit (x y w s n face px col a)
  "a line in the width W: all of it, or the most that fits and three points -> the width"
  (declare (type s32 x y w a) (type u32 s n face px col))
  (when (<= w 0) (return-from text-fit 0))
  (when (<= (text-width s n face px) w) (return-from text-fit (text x y s n face px col a)))
  (let ((room (- w (points face px))) (used 0) (k 0))
    (declare (type s32 room used) (type u32 k))
    (when (< room 0) (return-from text-fit 0))
    (do-chars (g s n face px at)
      (when (> (+ used (aref *gl-adv* g)) room) (return))
      (setq used (+ used (aref *gl-adv* g)) k (+ at *char-bytes*)))
    (setq used (text x y s k face px col a))
    (points face px (+ x used) y col a)
    (+ used (* 3 (aref *gl-adv* (glyph-slot 46 face px))))))
