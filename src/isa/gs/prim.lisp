;;;; prim.lisp - a GS triangle as instructions: what is worked out once for it, and once for each of its rows.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Which pixels a primitive covers and what they are given is said in three programs of instructions, one for each
;;;; rate, each an ISA of its own, on one state (GSPX, pixel.lisp):
;;;;
;;;;   GS-SETUP   once a primitive: from its vertices, its rows (Y0 to Y1), its edges, and its values as planes
;;;;   GS-ROW     once a row Y: the pixels it covers there (FIRST to PAST), and each value at the first of them
;;;;   GS-PIXEL   once a pixel: COVER, DEPTH, GOURAUD, then the pixel's own rules (pixel.lisp)
;;;;
;;;; What a slower rate writes, a faster one reads, by the registers' names. SET-UP and ROW run on the processor, in
;;;; numbers of any width; a graph is made of GS-PIXEL alone. A word is a stage's number above the register that rules
;;;; it, as a pixel's is: PRIM, but for the scissor.
;;;;
;;;; The rules are GS-TRIANGLE's (draw.lisp), in whole numbers:
;;;;
;;;;   - A pixel is covered when its top left corner, (16 X, 16 Y) in the vertices' sixteenths, is on the right hand of
;;;;     all three edges, or on a top or left one. In a row, an edge that runs down bounds the last pixel, and one that
;;;;     runs up the first: a quotient by 16 times the edge's height of a number linear in Y. SET-UP divides once; ROW
;;;;     adds quotients and remainders in 32 bits, since a remainder is below EM, EM below 2^21 and Y below 2^11.
;;;;   - A value is V0 + (E1 (V1 - V0) + E2 (V2 - V0)) / AREA rounded down (GS-PLANE), linear in X and Y over AREA: SET-UP
;;;;     and ROW divide, and the pixel has an exact way to the last quotient in 32 bits (pixel.lisp, GS-VALUE).
;;;;
;;;; A triangle that the programs do not describe is refused: REFUSED says why (GS-TRIANGLE-REFUSAL names it), and it has
;;;; no rows, so they draw nothing of it. Who runs them has to look at REFUSED and leave it to GS-TRIANGLE. There are three:
;;;;
;;;;   1  AREA is 2^31 or more: a triangle of about 2900 pixels each way, which runs far off the picture of 2048 at most
;;;;   2  it has a texture (TME), whose S, T and Q or U and V no instruction here works out yet
;;;;   3  it has fog (FGE), whose F none works out yet
;;;;
;;;; Sprites, lines and points are not here yet.

(in-package :isa.gs)

(defisa gs-setup :width 8 :word 72 :endian :little :state gspx :doc "a triangle's set-up, once for it")
(defisa gs-row :width 8 :word 72 :endian :little :state gspx :doc "a triangle's row, once for each")

(defmacro defgsprim (isa name stage reg doc &body body)
  "the instruction NAME of ISA's stage STAGE, its word general register REG's; NAME as (name K N): name0 ... at N stages
   from STAGE on, K their number in BODY"
  (let ((e (insn-encoding (gs-reg-insn reg))))
    (flet ((one (name stage body) `(definsn ,isa ,name ,(format nil "~8,'0B~A" stage (subseq e (position #\Space e))) (:doc ,doc) ,@body)))
      (if (consp name)
          `(progn ,@(loop for k below (third name) collect (one (intern (format nil "~A~D" (first name) k) :isa.gs) (+ stage k) (subst k (second name) body))))
          (one name stage body)))))

(defmacro gs-signed (file &rest n) `(sext 32 (reg ,file ,@n)))

;;; ---- set-up ------------------------------------------------------------------------------------------

(defgsprim gs-setup wind 0 PRIM "the order of the vertices, the area, and the rows: none without an area, and none of a triangle refused"
  (let* ((ax (gs-signed vx 0)) (ay (gs-signed vy 0)) (bx (gs-signed vx 1)) (by (gs-signed vy 1)) (cx (gs-signed vx 2)) (cy (gs-signed vy 2))
         (a (- (* (- bx ax) (- cy ay)) (* (- by ay) (- cx ax)))) (top (min ay by cy))
         (why (cond ((= tme 1) 2) ((= fge 1) 3) ((>= (abs a) #x80000000) 1) (t 0))) (none (or (/= why 0) (= a 0))))
    (declare (type (signed-byte 32) ax ay bx by cx cy top) (type (signed-byte 64) a) (type (unsigned-byte 2) why))
    (set-registers (i1 (if (< a 0) 2 1)) (i2 (if (< a 0) 1 2)) (refused why) (area (if none 1 (abs a)))
                   (y0 (wrap 32 (ash (+ top 15) -4))) (y1 (wrap 32 (ash (+ (if none top (max ay by cy)) 15) -4))))))

(defgsprim gs-setup (edge k 3) 1 PRIM "edge K, from a vertex to the next: 1 to 2, 2 to 0, 0 to 1"
  (let* ((a (case k (0 (reg i1)) (1 (reg i2)) (t 0))) (b (case k (0 (reg i2)) (1 0) (t (reg i1))))
         (ax (gs-signed vx a)) (ay (gs-signed vy a)) (dx (- (gs-signed vx b) ax)) (dy (- (gs-signed vy b) ay))
         (m (if (= dy 0) 1 (* 16 (abs dy))))
         ;; down: X M <= DX (16 Y - AY) + DY AX - 1, the pixels on the edge not its own. Up: X M >= DX (AY - 16 Y) - DY AX,
         ;; rounded up, those on it its own. A level one bounds no pixel of a row, and WIND's rows have its rule
         (n (if (> dy 0) (- (* dy ax) (* dx ay) 1) (+ (* dx ay) (- (* dy ax)) m -1)))
         (ny (if (> dy 0) (* 16 dx) (* -16 dx))) (q (floor n m)) (qy (floor ny m)))
    (declare (type (unsigned-byte 2) a b) (type (signed-byte 32) ax ay dx dy m ny) (type (signed-byte 64) n q qy))
    (set-registers ((side k) (if (> dy 0) 2 (if (< dy 0) 1 0))) ((em k) m) ((eq k) (wrap 32 q)) ((er k) (wrap 32 (- n (* q m))))
                   ((eqy k) (wrap 32 qy)) ((ery k) (wrap 32 (- ny (* qy m)))))))

(defmacro gs-vertex-value (n i)
  "value N (0 the depth, 1 to 4 the colour's R G B A) of vertex I"
  (if (= n 0) `(reg vz ,i) `(ldb (byte 8 ,(* 8 (- n 1))) (reg vc ,i))))

(defgsprim gs-setup (plane n 5) 4 PRIM "value N as a plane over AREA: at pixel (0, 0), and its steps to the right and down"
  (let* ((i1 (reg i1)) (i2 (reg i2)) (area (reg area)) (x0 (gs-signed vx 0)) (y0 (gs-signed vy 0)) (v0 (gs-vertex-value n 0))
         (x1 (- (gs-signed vx i1) x0)) (y1 (- (gs-signed vy i1) y0)) (x2 (- (gs-signed vx i2) x0)) (y2 (- (gs-signed vy i2) y0))
         (d1 (- (gs-vertex-value n i1) v0)) (d2 (- (gs-vertex-value n i2) v0))
         ;; the pixel's areas with the edges 2 to 0 and 0 to 1 are Y2 (X - X0) - X2 (Y - Y0) and X1 (Y - Y0) - Y1 (X - X0)
         (sx (- (* y2 d1) (* y1 d2))) (sy (- (* x1 d2) (* x2 d1)))
         (v (- (* (the (signed-byte 128) v0) area) (* (the (signed-byte 128) sx) x0) (* (the (signed-byte 128) sy) y0)))
         (q (floor v area)) (qx (floor (* 16 sx) area)) (qy (floor (* 16 sy) area)) (rx (- (* 16 sx) (* qx area))))
    (declare (type (unsigned-byte 2) i1 i2) (type (unsigned-byte 32) area v0) (type (signed-byte 32) x0 y0 x1 y1 x2 y2)
             (type (signed-byte 64) d1 d2 sx sy qx qy rx) (type (signed-byte 128) v q))
    (set-registers ((pq n) (wrap 64 q)) ((pr n) (wrap 64 (- v (* q area)))) ((pqy n) (wrap 64 qy)) ((pry n) (wrap 64 (- (* 16 sy) (* qy area))))
                   ((aqx n) (wrap 32 qx)) ((arx n) (wrap 32 rx)) ((afx n) (+ 1 (floor (* rx 1048576) area))))))

;;; ---- a row -------------------------------------------------------------------------------------------

(defgsprim gs-row row 0 SCISSOR "the pixels that the scissor leaves, none in a row outside the triangle's"
  (set-registers (first scax0)
                 (past (if (or (< (gs-signed y) scay0) (> (gs-signed y) scay1) (< (gs-signed y) (gs-signed y0)) (>= (gs-signed y) (gs-signed y1)))
                           0
                           (+ scax1 1)))))

(defgsprim gs-row (bound k 3) 1 PRIM "edge K's bound"
  (let ((b (wrap 32 (+ (reg eq k) (* (reg eqy k) (reg y)) (floor (wrap 32 (+ (reg er k) (* (reg ery k) (reg y)))) (reg em k))))))
    (declare (type (unsigned-byte 32) b))
    (set-registers (first (if (and (= (reg side k) 1) (> (sext 32 b) (gs-signed first))) b (reg first)))
                   (past (if (and (= (reg side k) 2) (< (sext 32 b) (gs-signed past))) (wrap 32 (+ b 1)) (reg past))))))

(defgsprim gs-row (value n 5) 4 PRIM "value N at the row's first pixel"
  (let* ((x (wrap 11 (reg first))) (y (wrap 11 (reg y))) (area (reg area))
         (rest (+ (reg pr n) (* (reg arx n) x) (* (reg pry n) y))) (q (floor rest area)) (r (- rest (* q area))))
    (declare (type (unsigned-byte 11) x y) (type (unsigned-byte 32) area r) (type (unsigned-byte 64) rest q))
    (set-registers ((aq n) (wrap 32 (+ (reg pq n) (* (reg aqx n) x) (* (reg pqy n) y) q))) ((ar n) r)
                   ((af n) (+ 1 (floor (* r 1048576) area))))))

(define-executor gs-setup-step gs-setup :illegal gs-pixel-unassigned :parts ((stage 8) (value 64)))
(define-executor gs-row-step gs-row :illegal gs-pixel-unassigned :parts ((stage 8) (value 64)))

;;; ---- the two programs --------------------------------------------------------------------------------

(defun gs-triangle-refusal (why)
  "what the register REFUSED says, in words"
  (declare (type (unsigned-byte 32) why))
  (case why (0 "described") (1 "an area of 2^31 square sixteenths or more") (2 "a texture") (3 "fog") (otherwise "?")))

;;; A value that no stage of the pixel's program reads is left out: the depth where ZTE is 0, the colour of a flat one.

(defmacro define-gs-triangle-program (name step last-rule doc)
  "(NAME p attr word): STEP's stages 0 to LAST-RULE, the first of them on WORD, then the values that ATTR and TEST ask for"
  `(defun ,name (p attr word)
     ,doc
     (declare (type gspx p) (type (unsigned-byte 32) attr) (type (unsigned-byte 64) word))
     (,step p 0 word)
     ,@(loop for k from 1 to last-rule collect `(,step p ,k attr))
     (when (= (gs-field TEST zte (aref (gsm-reg p) (+ #x47 (gs-field PRIM ctxt attr)))) 1) (,step p ,(+ last-rule 1) attr))
     (when (= (gs-field PRIM iip attr) 1) ,@(loop for k from 2 to 5 collect `(,step p ,(+ last-rule k) attr)))
     nil))

(define-gs-triangle-program gs-triangle-setup gs-setup-step 3
  "the triangle of the vertices queued in P, of attributes ATTR (WORD is they): its rows Y0 to Y1, or REFUSED not 0 and no row")
(define-gs-triangle-program gs-triangle-row gs-row-step 3
  "row Y of P's triangle, WORD its context's SCISSOR: FIRST to PAST, none where FIRST is not below PAST")
