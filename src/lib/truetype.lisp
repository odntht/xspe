;;;; truetype.lisp - TrueType fonts: a character's glyph, its width, and its picture at any size.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; (ttf-open f ea n) reads the font file of N bytes at guest EA into the TTF struct F (a collection's first font).
;;;; (ttf-glyph f code) is the glyph of a Unicode character (cmap formats 4 and 12), 0 when the font has none, and
;;;; (ttf-advance f glyph px) the pixels to the next one, for letters of PX pixels to the em. (ttf-draw f glyph px dst
;;;; cap) draws the glyph as a picture of one byte a pixel, 0 to 255 of it covered, *TTF-W* by *TTF-H* at DST; its
;;;; first pixel is *TTF-LEFT* right of the pen and *TTF-TOP* below the base line (so mostly negative).
;;;;
;;;; The outlines are glyf's: straight lines and quadratic curves, alone or put together from other glyphs. Those of
;;;; an OpenType file with a CFF table are not read. No hinting programs are run and nothing is moved to the pixel
;;;; grid. The coverage is exact: each edge adds what it covers to the cells it goes through, in integers with 1/256
;;;; of a pixel, so the picture is the same on every host. A curve is cut into lines at most 1/64 of a pixel from it.
;;;;
;;;; The file is not trusted: a read past its end is 0, and a glyph that is too large, has too many parts or takes more
;;;; than TTF-MAX-WORK steps (its points, contours, lines, and the cells that they go through) is refused. Every refusal
;;;; is a line with the font's name (TTF-NAMED) and what was wrong; the glyph is then an empty picture.
;;;; [TRUETYPE] (docs/refs.md) has the tables.

(in-package :lib)

(defstruct (ttf (:conc-name ttf-))
  (ea 0 :type u32) (n 0 :type u32)             ; the file
  (name 0 :type u32) (name-n 0 :type u32)      ; what a refusal calls it: guest text, 0 for none
  (upem 0 :type u32)                           ; font units to the em
  (glyphs 0 :type u32)
  (ascent 0 :type s32) (descent 0 :type s32) (gap 0 :type s32) ; hhea's, in font units
  (cmap 0 :type u32) (cmap-format 0 :type u32) ; the subtable in use, 0 for none
  (loca 0 :type u32) (loca-long 0 :type u32) (glyf 0 :type u32)
  (hmtx 0 :type u32) (hmetrics 0 :type u32))

(defconstant ttf-max-parts 64 "the parts of a glyph, those of its parts too")
(defconstant ttf-max-side 4096 "the pixels of a picture's side")
(defconstant ttf-max-work 1000000
  "the steps for one glyph: a Latin letter takes some hundred at 24 pixels, and less than 30000 at 2000")

(declaim (type s32 *ttf-left* *ttf-top*) (type u32 *ttf-w* *ttf-h* *ttf-parts* *ttf-cells* *ttf-draws* *ttf-work*)
         (type s64 *ttf-x0* *ttf-y0* *ttf-x1* *ttf-y1*))
(defparameter *ttf-left* 0)
(defparameter *ttf-top* 0)
(defparameter *ttf-w* 0)
(defparameter *ttf-h* 0)
(defparameter *ttf-parts* 0)            ; the parts read of the glyph at hand
(defparameter *ttf-draws* 0)            ; 0: the lines are measured, 1: they are drawn
(defparameter *ttf-work* 0)             ; the steps left for the glyph; 0: no line is taken any more
(defparameter *ttf-cells* 0)            ; the cells' sums (s32), *TTF-W* + 2 a row
(defparameter *ttf-x0* 0)               ; the box of the lines, in 1/256 of a pixel
(defparameter *ttf-y0* 0)
(defparameter *ttf-x1* 0)
(defparameter *ttf-y1* 0)

(defun ttf-u8 (f at)
  (declare (type ttf f) (type u64 at))
  (if (< at (ttf-n f)) (mem-read 8 (wrap 32 (+ (ttf-ea f) at)) :be) 0))

(defun ttf-u16 (f at)
  (declare (type ttf f) (type u64 at))
  (if (<= (+ at 2) (ttf-n f)) (mem-read 16 (wrap 32 (+ (ttf-ea f) at)) :be) 0))

(defun ttf-u32 (f at)
  (declare (type ttf f) (type u64 at))
  (if (<= (+ at 4) (ttf-n f)) (mem-read 32 (wrap 32 (+ (ttf-ea f) at)) :be) 0))

(defun ttf-s16 (f at)
  (declare (type ttf f) (type u64 at))
  (sext 16 (ttf-u16 f at)))

(defun ttf-named (f ea n)
  "the N bytes at EA are what F's refusals call it: a file's name, kept there by the caller"
  (declare (type ttf f) (type u32 ea n))
  (setf (ttf-name f) ea (ttf-name-n f) n)
  nil)

(defmacro ttf-fail (f &rest items)
  `(progn (say-on 0 "font")
          (when (> (ttf-name-n ,f) 0) (say-on 0 " " (text (ttf-name ,f) (ttf-name-n ,f))))
          (say 0 ": " ,@items)
          fmt-e-format))

(defun ttf-spend (steps)
  "STEPS of the glyph's work -> 1, or 0 when they are not left"
  (declare (type u32 steps))
  (cond ((> *ttf-work* steps) (setq *ttf-work* (- *ttf-work* steps)) 1)
        (t (setq *ttf-work* 0) 0)))

(defun ttf-table (f dir tag)
  "where the table TAG of the font whose directory is at DIR begins, 0 for none"
  (declare (type ttf f) (type u32 dir tag))
  (dotimes (i (ttf-u16 f (+ dir 4)))
    (let ((at (+ dir 12 (* 16 i))))
      (when (= (ttf-u32 f at) tag) (return-from ttf-table (ttf-u32 f (+ at 8))))))
  0)

(defun ttf-choose-cmap (f cmap)
  "the subtable of Unicode characters: format 12 (all of them) before 4 (the first 65536)"
  (declare (type ttf f) (type u32 cmap))
  (setf (ttf-cmap f) 0 (ttf-cmap-format f) 0)
  (dotimes (i (ttf-u16 f (+ cmap 2)))
    (let* ((at (+ cmap 4 (* 8 i))) (platform (ttf-u16 f at)) (encoding (ttf-u16 f (+ at 2)))
           (sub (wrap 32 (+ cmap (ttf-u32 f (+ at 4))))) (format (ttf-u16 f sub)))
      (declare (type u32 sub format platform encoding))
      (when (and (or (= platform 0) (and (= platform 3) (or (= encoding 1) (= encoding 10))))
                 (or (= format 4) (= format 12))
                 (> format (ttf-cmap-format f)))
        (setf (ttf-cmap f) sub (ttf-cmap-format f) format)))))

(defun ttf-open (f ea n)
  "read the font at EA, N bytes, into F -> 0, or FMT-E-FORMAT with a line that says what is wrong"
  (declare (type ttf f) (type u32 ea n))
  (setf (ttf-ea f) ea (ttf-n f) n)
  (let* ((dir (if (= (ttf-u32 f 0) #x74746366) (ttf-u32 f 12) 0)) ; ttcf
         (kind (ttf-u32 f dir)))
    (declare (type u32 dir kind))
    (when (= kind #x4F54544F)           ; OTTO
      (return-from ttf-open (ttf-fail f "an OpenType font with CFF outlines, which are not read")))
    (when (and (/= kind #x00010000) (/= kind #x74727565)) ; true
      (return-from ttf-open (ttf-fail f "not a TrueType font: its first word is " (udec kind))))
    (let ((head (ttf-table f dir #x68656164)) (maxp (ttf-table f dir #x6D617870))
          (hhea (ttf-table f dir #x68686561)) (cmap (ttf-table f dir #x636D6170)))
      (declare (type u32 head maxp hhea cmap))
      (setf (ttf-hmtx f) (ttf-table f dir #x686D7478)
            (ttf-loca f) (ttf-table f dir #x6C6F6361)
            (ttf-glyf f) (ttf-table f dir #x676C7966))
      (when (or (= head 0) (= maxp 0) (= hhea 0) (= cmap 0) (= (ttf-hmtx f) 0) (= (ttf-loca f) 0) (= (ttf-glyf f) 0))
        (return-from ttf-open (ttf-fail f "one of head, maxp, hhea, cmap, hmtx, loca and glyf is not there")))
      (setf (ttf-upem f) (ttf-u16 f (+ head 18))
            (ttf-loca-long f) (ttf-u16 f (+ head 50))
            (ttf-glyphs f) (ttf-u16 f (+ maxp 4))
            (ttf-ascent f) (ttf-s16 f (+ hhea 4))
            (ttf-descent f) (ttf-s16 f (+ hhea 6))
            (ttf-gap f) (ttf-s16 f (+ hhea 8))
            (ttf-hmetrics f) (ttf-u16 f (+ hhea 34)))
      (when (or (< (ttf-upem f) 16) (> (ttf-upem f) 16384))
        (return-from ttf-open (ttf-fail f (udec (ttf-upem f)) " units to the em, not 16 to 16384")))
      (when (= (ttf-hmetrics f) 0) (return-from ttf-open (ttf-fail f "no glyph has a width")))
      (ttf-choose-cmap f cmap)
      (when (= (ttf-cmap f) 0)
        (return-from ttf-open (ttf-fail f "no table of Unicode characters in format 4 or 12")))))
  0)

(defun ttf-glyph (f code)
  "the glyph of the character CODE, 0 (the font's sign for a missing one) when it has none"
  (declare (type ttf f) (type u32 code))
  (let ((sub (ttf-cmap f)) (lo 0) (hi 0))
    (declare (type u32 sub lo hi))
    (if (= (ttf-cmap-format f) 12)
        (progn
          (setq hi (min (ttf-u32 f (+ sub 12)) (floor (ttf-n f) 12)))
          (loop while (< lo hi) do
            (let* ((mid (ash (+ lo hi) -1)) (at (+ sub 16 (* 12 mid))))
              (cond ((< code (ttf-u32 f at)) (setq hi mid))
                    ((> code (ttf-u32 f (+ at 4))) (setq lo (+ mid 1)))
                    (t (let ((g (wrap 32 (+ (ttf-u32 f (+ at 8)) (- code (ttf-u32 f at))))))
                         (return-from ttf-glyph (if (< g (ttf-glyphs f)) g 0))))))))
        (when (< code 65536)
          (let* ((seg2 (logand (ttf-u16 f (+ sub 6)) #xFFFE)) (ends (+ sub 14)) (starts (+ ends seg2 2))
                 (deltas (+ starts seg2)) (ranges (+ deltas seg2)))
            (declare (type u32 seg2) (type u64 ends starts deltas ranges))
            (setq hi (ash seg2 -1))
            ;; the first segment that ends at CODE or after it
            (loop while (< lo hi) do
              (let ((mid (ash (+ lo hi) -1)))
                (if (< (ttf-u16 f (+ ends (* 2 mid))) code) (setq lo (+ mid 1)) (setq hi mid))))
            (when (< lo (ash seg2 -1))
              (let* ((i (* 2 lo)) (start (ttf-u16 f (+ starts i))) (delta (ttf-u16 f (+ deltas i)))
                     (range (ttf-u16 f (+ ranges i))) (g 0))
                (declare (type u32 g))
                (when (>= code start)
                  (if (= range 0)
                      (setq g (wrap 16 (+ code delta)))
                      (let ((v (ttf-u16 f (+ ranges i range (* 2 (- code start))))))
                        (when (/= v 0) (setq g (wrap 16 (+ v delta))))))
                  (return-from ttf-glyph (if (< g (ttf-glyphs f)) g 0))))))))
    0))

(defun ttf-pixels (f units px)
  "UNITS of the font as pixels, to the nearest"
  (declare (type ttf f) (type s32 units) (type u32 px))
  (floor (+ (* 2 units px) (ttf-upem f)) (* 2 (ttf-upem f))))

(defun ttf-advance (f glyph px)
  "the pixels from GLYPH's pen to the next one's"
  (declare (type ttf f) (type u32 glyph px))
  (ttf-pixels f (ttf-u16 f (+ (ttf-hmtx f) (* 4 (min glyph (- (ttf-hmetrics f) 1))))) px))

;;; ---- the lines: measured, then drawn ----------------------------------------------------

(defmacro ttf-cell (row col) `(+ *ttf-cells* (* 4 (+ (* ,row (+ *ttf-w* 2)) ,col))))

(defun ttf-span (row x0 y0 x1 y1)
  "a line within one row of cells: Y0 and Y1 are 0 to 256 in it. All that is right of the line is covered as high as
   the line is: each cell that it goes through gets its part, and the cell after it the rest, for the sum along a row"
  (declare (type u32 row) (type s64 x0 y0 x1 y1))
  (let ((x x0) (y y0) (right (< x0 x1)))
    (declare (type s64 x y))
    (loop
      (let* ((col (ash (if right x (- (max x (+ x1 1)) 1)) -8))
             (edge (* 256 (if right (+ col 1) col)))
             (last (if right (<= x1 edge) (>= x1 edge)))
             (nx (if last x1 edge))
             (ny (if last y1 (+ y0 (floor (* (- y1 y0) (- edge x0)) (- x1 x0)))))
             (high (- ny y)) (wide (- (+ x nx) (* 512 col)))
             (at (ttf-cell row col)))
        (declare (type s64 col edge nx ny high wide) (type u32 at))
        (when (/= high 0)
          (mem-write 32 at (wrap 32 (+ (mem-read 32 at :le) (* high (- 512 wide)))) :le)
          (mem-write 32 (+ at 4) (wrap 32 (+ (mem-read 32 (+ at 4) :le) (* high wide))) :le))
        (when (or last (= 0 (ttf-spend 1))) (return))
        (setq x nx y ny))))
  nil)

(defun ttf-line (x0 y0 x1 y1)
  "a line of the outline, in 1/256 of a pixel, Y down"
  (declare (type s64 x0 y0 x1 y1))
  (when (= 0 (ttf-spend 1)) (return-from ttf-line nil))
  (when (= *ttf-draws* 0)
    (setq *ttf-x0* (min *ttf-x0* x0 x1) *ttf-x1* (max *ttf-x1* x0 x1)
          *ttf-y0* (min *ttf-y0* y0 y1) *ttf-y1* (max *ttf-y1* y0 y1))
    (return-from ttf-line nil))
  (when (= y0 y1) (return-from ttf-line nil))
  (let* ((ox (* 256 *ttf-left*)) (oy (* 256 *ttf-top*)) (ax (- x0 ox)) (ay (- y0 oy)) (bx (- x1 ox)) (by (- y1 oy))
         (down (< ay by)) (x ax) (y ay))
    (declare (type s64 ox oy ax ay bx by x y))
    (loop
      (let* ((row (ash (if down y (- y 1)) -8))
             (edge (* 256 (if down (+ row 1) row)))
             (last (if down (<= by edge) (>= by edge)))
             (ny (if last by edge))
             (nx (if last bx (+ ax (floor (* (- bx ax) (- edge ay)) (- by ay))))))
        (declare (type s64 row edge ny nx))
        (ttf-span row x (- y (* 256 row)) nx (- ny (* 256 row)))
        (when (or last (= 0 (ttf-spend 1))) (return))
        (setq x nx y ny))))
  nil)

(defun ttf-curve (x0 y0 x1 y1 x2 y2)
  "a quadratic curve from the first point to the third, as lines"
  (declare (type s64 x0 y0 x1 y1 x2 y2))
  (let ((off (max (abs (+ (- x0 (* 2 x1)) x2)) (abs (+ (- y0 (* 2 y1)) y2)))) (s 0) (x x0) (y y0))
    (declare (type s64 off x y) (type u32 s))
    ;; the middle of the curve is OFF / 4 from the line, and each halving divides that by 4
    (loop while (and (> off 16) (< s 8)) do (setq off (ash off -2) s (+ s 1)))
    (let ((n (ash 1 s)) (nn (ash 1 (* 2 s))))
      (declare (type u32 n nn))
      (dotimes (i n)
        (let* ((k (+ i 1)) (j (- n k)) (a (* j j)) (b (* 2 j k)) (c (* k k))
               (nx (floor (+ (* a x0) (* b x1) (* c x2)) nn))
               (ny (floor (+ (* a y0) (* b y1) (* c y2)) nn)))
          (declare (type s64 k j a b c nx ny))
          (ttf-line x y nx ny)
          (setq x nx y ny)))))
  nil)

;;; ---- the glyph --------------------------------------------------------------------------

(defun ttf-outline (f glyph)
  "where GLYPH's outline begins in the file, 0 when it has none (a space)"
  (declare (type ttf f) (type u32 glyph))
  (let ((at 0) (end 0))
    (declare (type u32 at end))
    (when (< glyph (ttf-glyphs f))
      (if (= (ttf-loca-long f) 0)
          (setq at (* 2 (ttf-u16 f (+ (ttf-loca f) (* 2 glyph))))
                end (* 2 (ttf-u16 f (+ (ttf-loca f) (* 2 glyph) 2))))
          (setq at (ttf-u32 f (+ (ttf-loca f) (* 4 glyph)))
                end (ttf-u32 f (+ (ttf-loca f) (* 4 glyph) 4)))))
    (if (< at end) (wrap 32 (+ (ttf-glyf f) at)) 0)))

(defmacro ttf-beside (px py)
  "the point (PX, PY) is beside the curve (TTF-SIMPLE's): between two such points the curve goes through the middle"
  `(let ((bx ,px) (by ,py))
     (declare (type s64 bx by))
     (when (= bent 1)
       (let ((mx (ash (+ qx bx) -1)) (my (ash (+ qy by) -1)))
         (declare (type s64 mx my))
         (ttf-curve cx cy qx qy mx my)
         (setq cx mx cy my)))
     (setq bent 1 qx bx qy by)))

(defmacro ttf-step (v at short same)
  "the next coordinate V, from the bytes at AT: one byte with its sign in the flag, two, or none for the same again"
  `(cond ((logbitp ,short flag)
          (let ((d (ttf-u8 f ,at)))
            (setq ,v (sext 16 (wrap 16 (if (logbitp ,same flag) (+ ,v d) (- ,v d)))) ,at (+ ,at 1))))
         ((not (logbitp ,same flag))
          (setq ,v (sext 16 (wrap 16 (+ ,v (ttf-s16 f ,at)))) ,at (+ ,at 2)))))

(defun ttf-simple (f at contours xx xy yx yy dx dy)
  "the lines and curves of an outline of CONTOURS closed lines. A point (x, y) of the font is at
   (XX x + YX y + DX, XY x + YY y + DY) in 1/65536 of 1/256 of a pixel"
  (declare (type ttf f) (type u32 at contours) (type s64 xx xy yx yy dx dy))
  (let* ((ends (+ at 10)) (points (+ 1 (ttf-u16 f (+ ends (* 2 (- contours 1))))))
         (flags (+ ends (* 2 contours) 2 (ttf-u16 f (+ ends (* 2 contours)))))
         (xs flags) (ys 0) (i 0) (x 0) (y 0) (flag 0) (repeat 0))
    (declare (type u64 ends flags xs ys) (type u32 points i flag repeat) (type s32 x y))
    (when (= 0 (ttf-spend (+ points contours))) (return-from ttf-simple nil))
    ;; the flags say how many bytes the x and the y have, which come after them
    (let ((bytes 0))
      (declare (type u64 bytes))
      (loop while (< i points) do
        (setq flag (ttf-u8 f xs) repeat (if (logbitp 3 flag) (ttf-u8 f (+ xs 1)) 0))
        (let ((count (min (+ repeat 1) (- points i))))
          (setq bytes (+ bytes (* count (cond ((logbitp 1 flag) 1) ((logbitp 4 flag) 0) (t 2))))
                xs (+ xs (if (logbitp 3 flag) 2 1))
                i (+ i count))))
      (setq ys (+ xs bytes) i 0 repeat 0))
    (dotimes (contour contours)
      (let ((end (min points (+ 1 (ttf-u16 f (+ ends (* 2 contour))))))
            (begun 0) (sx 0) (sy 0)     ; where the contour's lines begin: its first point on it, or a middle
            (cx 0) (cy 0)               ; where the last line ended
            (bent 0) (qx 0) (qy 0)      ; a point beside the curve waits for the curve's end
            (skipped 0) (fx 0) (fy 0))  ; the first point, when it is beside the curve: taken at the end
        (declare (type u32 end begun bent skipped) (type s64 sx sy cx cy qx qy fx fy))
        (loop while (< i end) do
          (if (> repeat 0)
              (setq repeat (- repeat 1))
              (progn (setq flag (ttf-u8 f flags) flags (+ flags 1))
                     (when (logbitp 3 flag) (setq repeat (ttf-u8 f flags) flags (+ flags 1)))))
          (ttf-step x xs 1 4)
          (ttf-step y ys 2 5)
          (let ((px (ash (+ (* xx x) (* yx y) dx) -16)) (py (ash (+ (* xy x) (* yy y) dy) -16)))
            (declare (type s64 px py))
            (cond ((and (= begun 1) (not (logbitp 0 flag))) (ttf-beside px py))
                  ((= begun 1)
                   (if (= bent 1) (ttf-curve cx cy qx qy px py) (ttf-line cx cy px py))
                   (setq bent 0 cx px cy py))
                  ((logbitp 0 flag) (setq begun 1 sx px sy py cx px cy py))
                  ((= skipped 0) (setq skipped 1 fx px fy py))
                  (t (setq begun 1 sx (ash (+ fx px) -1) sy (ash (+ fy py) -1) cx sx cy sy bent 1 qx px qy py))))
          (setq i (+ i 1)))
        (when (= begun 1)
          (when (= skipped 1) (ttf-beside fx fy))
          (if (= bent 1) (ttf-curve cx cy qx qy sx sy) (ttf-line cx cy sx sy))))))
  nil)

(defun ttf-part (f glyph depth xx xy yx yy dx dy)
  "GLYPH's lines, moved as TTF-SIMPLE says; those of its parts, DEPTH glyphs deep -> 0, or FMT-E-FORMAT"
  (declare (type ttf f) (type u32 glyph depth) (type s64 xx xy yx yy dx dy))
  (let* ((at (ttf-outline f glyph)) (contours (ttf-s16 f at)) (p (+ at 10)) (flags #x20))
    (declare (type u32 at flags) (type s32 contours) (type u64 p))
    (when (or (= at 0) (= contours 0)) (return-from ttf-part 0))
    (when (> contours 0)
      (ttf-simple f at contours xx xy yx yy dx dy)
      (return-from ttf-part
        (if (> *ttf-work* 0)
            0
            (ttf-fail f "glyph " (udec glyph) " takes more than " (udec ttf-max-work) " steps"))))
    (when (>= depth 6) (return-from ttf-part (ttf-fail f "glyph " (udec glyph) " is 6 parts deep")))
    (loop while (logbitp 5 flags) do    ; one more part
      (setq flags (ttf-u16 f p) *ttf-parts* (+ *ttf-parts* 1))
      (when (> *ttf-parts* ttf-max-parts)
        (return-from ttf-part (ttf-fail f "glyph " (udec glyph) " has more than " (udec ttf-max-parts) " parts")))
      (when (not (logbitp 1 flags))
        (return-from ttf-part (ttf-fail f "glyph " (udec glyph) " joins its parts at points, which is not read")))
      (let ((part (ttf-u16 f (+ p 2))) (mx 0) (my 0) (a 16384) (b 0) (c 0) (d 16384))
        (declare (type u32 part) (type s64 mx my a b c d))
        (if (logbitp 0 flags)
            (setq mx (ttf-s16 f (+ p 4)) my (ttf-s16 f (+ p 6)) p (+ p 8))
            (setq mx (sext 8 (ttf-u8 f (+ p 4))) my (sext 8 (ttf-u8 f (+ p 5))) p (+ p 6)))
        ;; its scale, in 1/16384: one, one a direction, or a matrix
        (cond ((logbitp 3 flags) (setq a (ttf-s16 f p) d a p (+ p 2)))
              ((logbitp 6 flags) (setq a (ttf-s16 f p) d (ttf-s16 f (+ p 2)) p (+ p 4)))
              ((logbitp 7 flags)
               (setq a (ttf-s16 f p) b (ttf-s16 f (+ p 2)) c (ttf-s16 f (+ p 4)) d (ttf-s16 f (+ p 6)) p (+ p 8))))
        (when (= #x800 (logand flags #x1800)) ; its offset is scaled too
          (let ((sx (ash (+ (* a mx) (* c my)) -14)) (sy (ash (+ (* b mx) (* d my)) -14)))
            (setq mx sx my sy)))
        (let ((r (ttf-part f part (+ depth 1)
                           (ash (+ (* xx a) (* yx b)) -14) (ash (+ (* xy a) (* yy b)) -14)
                           (ash (+ (* xx c) (* yx d)) -14) (ash (+ (* xy c) (* yy d)) -14)
                           (+ (* xx mx) (* yx my) dx) (+ (* xy mx) (* yy my) dy))))
          (declare (type s32 r))
          (when (/= r 0) (return-from ttf-part r)))))
    0))

(defun ttf-lines (f glyph px draws)
  "GLYPH's lines at PX pixels to the em, measured or drawn"
  (declare (type ttf f) (type u32 glyph px draws))
  (let ((scale (floor (* px 16777216) (ttf-upem f))))
    (declare (type s64 scale))
    (setq *ttf-draws* draws *ttf-parts* 0 *ttf-work* ttf-max-work)
    (ttf-part f glyph 0 scale 0 0 (- scale) 0 0)))

(defun ttf-draw (f glyph px dst cap)
  "GLYPH's picture at DST, whose CAP bytes hold the work too: 4 (W + 2) H -> 0, or FMT-E-FORMAT with a line and an
   empty picture"
  (declare (type ttf f) (type u32 glyph px dst cap))
  (setq *ttf-w* 0 *ttf-h* 0 *ttf-left* 0 *ttf-top* 0
        *ttf-x0* (ash 1 60) *ttf-y0* (ash 1 60) *ttf-x1* (- (ash 1 60)) *ttf-y1* (- (ash 1 60)))
  (when (or (= px 0) (> px ttf-max-side))
    (return-from ttf-draw (ttf-fail f "letters of " (udec px) " pixels, not 1 to " (udec ttf-max-side))))
  (let ((r (ttf-lines f glyph px 0)))
    (declare (type s32 r))
    (when (or (/= r 0) (> *ttf-x0* *ttf-x1*)) (return-from ttf-draw r)))
  (let* ((left (ash *ttf-x0* -8)) (top (ash *ttf-y0* -8))
         (w (- (ash (+ *ttf-x1* 255) -8) left)) (h (- (ash (+ *ttf-y1* 255) -8) top)))
    (declare (type s64 left top w h))
    (when (or (> w ttf-max-side) (> h ttf-max-side) (> (* 4 (+ w 2) h) cap))
      (return-from ttf-draw (ttf-fail f "glyph " (udec glyph) " at " (udec px) " pixels is too large for the "
                                      (udec cap) " bytes given")))
    (when (or (> (abs left) 1000000) (> (abs top) 1000000))
      (return-from ttf-draw (ttf-fail f "glyph " (udec glyph) " at " (udec px) " pixels is a million pixels away")))
    (setq *ttf-left* left *ttf-top* top *ttf-w* w *ttf-h* h *ttf-cells* dst)
    (dotimes (i (* (+ w 2) h)) (mem-write 32 (+ dst (* 4 i)) 0 :le))
    (let ((r (ttf-lines f glyph px 1)))
      (declare (type s32 r))
      (when (/= r 0) (setq *ttf-w* 0 *ttf-h* 0) (return-from ttf-draw r)))
    ;; the sum along a row is what is covered, 131072 for all of a cell; a byte never lands on a cell not read yet
    (dotimes (row h)
      (let ((sum 0))                    ; (a font may wind round a place until a cell's 32 bits run over: a wrong shade)
        (declare (type s64 sum))
        (dotimes (col w)
          (setq sum (+ sum (sext 32 (mem-read 32 (ttf-cell row col) :le))))
          (mem-write 8 (+ dst (* row w) col) (min 255 (ash (abs sum) -9)) :le)))))
  0)
