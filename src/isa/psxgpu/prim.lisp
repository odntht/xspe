;;;; prim.lisp - a PS1 primitive as instructions: what is worked out once for it, and once for each of its rows.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Which pixels a primitive covers and what they are given is said in three programs of instructions, one for each
;;;; rate, on one state (PRIM, which includes PIXEL); the PS2's triangle has the same form (src/isa/gs/prim.lisp):
;;;;
;;;;   PX-SETUP   once a primitive: from its vertices, its rows (ROW0 to ROW1), its edges, its values and their steps
;;;;   PX-ROW     once a row Y: the pixels it covers there, FIRST to PAST
;;;;   PX         once a pixel (pixel.lisp): COVER, then the pixel's own rules
;;;;
;;;; What a slower rate writes, a faster one reads, by the registers' names. A word is a stage's number (8 bits) above
;;;; the drawing command's first word, which says what primitive it is, whether Gouraud, whether textured. PX-SETUP and
;;;; PX-ROW run on the processor, which needs PAST - FIRST for the drawing time too; a graph is made of PX.
;;;;
;;;; The rules are [XPS1EMU]'s, which compare exactly (tests/isa/psxgpu, psxgpu_rastdiff): a row's span goes from the ceiling of its left edge to the ceiling of
;;;; its right one, that one out; an edge starts at its upper vertex and adds, a row, its slope cut to 16.16; a value's
;;;; steps are cut to 20.12. The errors of the cuts are part of the rule: an exact quotient gives other pixels. A
;;;; triangle without an area, 1024 pixels wide or 512 high draws nothing, and so does a line as long.

(in-package :isa.psxgpu)

(defstruct (prim (:include pixel) (:conc-name prim-))
  ;; the vertices: place (the offset added), colour #xBBGGRR, texture coordinates
  (vx (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (4)))
  (vy (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (4)))
  (vc (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (4)))
  (vu (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (4)))
  (vv (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (4)))
  (i0 0 :type u32) (i1 0 :type u32) (i2 0 :type u32)
  (top 0 :type u32) (mid 0 :type u32) (bot 0 :type u32) (area 0 :type u64) (long-left 0 :type u32)
  (row0 0 :type u32) (row1 0 :type u32)
  (ex (make-array 3 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (3)))
  (ey (make-array 3 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (3)))
  (es (make-array 3 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (3))))

(defregs prim
  (vx :count 4 :width 32 :slot prim-vx) (vy :count 4 :width 32 :slot prim-vy) (vc :count 4 :width 24 :slot prim-vc)
  (vu :count 4 :width 32 :slot prim-vu) (vv :count 4 :width 32 :slot prim-vv)
  (i0 :width 2 :slot prim-i0) (i1 :width 2 :slot prim-i1) (i2 :width 2 :slot prim-i2)     ; the triangle's vertices
  (top :width 2 :slot prim-top) (mid :width 2 :slot prim-mid) (bot :width 2 :slot prim-bot) ; the same from top to bottom
  (area :width 64 :slot prim-area)                                                        ; doubled, signed
  (long-left :width 1 :slot prim-long-left)              ; 1: the edge from top to bottom is the left one
  (row0 :width 32 :slot prim-row0) (row1 :width 32 :slot prim-row1)
  ;; the edges, 0 from top to bottom, 1 top to middle, 2 middle to bottom: X at row EY in 16.16, and its slope
  (ex :count 3 :width 32 :slot prim-ex) (ey :count 3 :width 32 :slot prim-ey) (es :count 3 :width 32 :slot prim-es)
  (left :width 10 :slot gpu-ax1) (upper :width 9 :slot gpu-ay1) (right :width 10 :slot gpu-ax2) (lower :width 9 :slot gpu-ay2)
  ;; the pixel's (pixel.lisp)
  (x0 :width 32 :slot pixel-x0) (y0 :width 32 :slot pixel-y0) (y :width 32 :slot pixel-y)
  (at :count 5 :width 32 :slot pixel-at) (dx :count 5 :width 32 :slot pixel-dx) (dy :count 5 :width 32 :slot pixel-dy)
  (first :width 32 :slot pixel-first) (past :width 32 :slot pixel-past)
  (steps-of :width 10 :slot pixel-steps-of) (steep :width 1 :slot pixel-steep)
  (run-x :width 32 :slot pixel-run-x) (run-y :width 32 :slot pixel-run-y))

(defisa px-setup :width 40 :state prim :doc "a primitive's set-up, once for it: a stage's number, then the command's first word")
(defisa px-row :width 40 :state prim :doc "a primitive's row, once for each")

(defmacro defprim (isa name stage encoding &body body)
  "the instruction NAME of ISA's stage STAGE where the command's first word is ENCODING; NAME as (name K N): name0 ... at
   the N stages from STAGE on, K their number in BODY"
  (flet ((one (name stage body) `(definsn ,isa ,name ,(format nil "~8,'0B ~A" stage encoding) ,@body)))
    (if (consp name)
        `(progn ,@(loop for k below (third name)
                        collect (one (intern (format nil "~A~D" (first name) k)) (+ stage k) (subst k (second name) body))))
        (one name stage body))))

(defmacro signed (file &rest n) `(sext 32 (reg ,file ,@n)))
(defmacro value (k i) "value K of vertex I: red, green, blue, U, V"
  (case k (3 `(signed vu ,i)) (4 `(signed vv ,i)) (t `(ldb (byte 8 ,(* 8 k)) (reg vc ,i)))))

;;; ---- set-up ------------------------------------------------------------------------------------------
;;; Stages: 0 the order and the rows, 1 the start, 2-4 a triangle's edges, 5-9 its values' steps; 5-7 a line's

(defprim px-setup order-polygon 0 "001 ----- ------------------------"
  (:doc "a triangle's vertices from top to bottom, its area, its rows, and which side its long edge is on")
  (let* ((ia (reg i0)) (ib (reg i1)) (ic (reg i2))
         (ax (signed vx ia)) (ay (signed vy ia)) (bx (signed vx ib)) (by (signed vy ib)) (cx (signed vx ic)) (cy (signed vy ic))
         ;; exchanged where the later one is higher: first with second, first with third, second with third
         (t1 (if (< by ay) ib ia)) (m1 (if (< by ay) ia ib)) (high (min ay by)) (low (max ay by))
         (t2 (if (< cy high) ic t1)) (b2 (if (< cy high) t1 ic)) (end (max high cy))
         (m3 (if (< end low) b2 m1)) (b3 (if (< end low) m1 b2))
         (a (- (* (- bx ax) (- cy ay)) (* (- cx ax) (- by ay))))
         (from (min high cy)) (to (max low cy))
         (none (or (= a 0) (>= (- (max ax bx cx) (min ax bx cx)) 1024) (>= (- to from) 512)))
         (tx (signed vx t2)) (ty (signed vy t2))
         (side (- (* (- (signed vx m3) tx) (- (signed vy b3) ty)) (* (- (signed vx b3) tx) (- (signed vy m3) ty)))))
    (declare (type s32 ax ay bx by cx cy high low end from to tx ty) (type s64 a side))
    (set-reg top t2) (set-reg mid m3) (set-reg bot b3) (set-reg area (wrap 64 a)) (set-reg long-left (if (> side 0) 1 0))
    (set-reg row0 (wrap 32 from)) (set-reg row1 (wrap 32 (if none from to)))))

(defprim px-setup order-rectangle 0 "011 ----- ------------------------"
  (:doc "a rectangle's rows and its two sides, as edges that do not move: vertex 0 the corner, vertex 1 past the other")
  (let* ((a (reg vx 0)) (b (reg vx 1)) (from (reg vy 0)) (to (reg vy 1)))
    (set-reg row0 from) (set-reg row1 to)
    (set-reg ex 0 a) (set-reg ex 1 b)))

(defprim px-setup order-line 0 "010 ----- ------------------------"
  (:doc "a line's steps, one a pixel of its longer axis, both ends drawn; and what a step adds")
  (let* ((w (- (signed vx 1) (signed vx 0))) (h (- (signed vy 1) (signed vy 0))) (n (max (abs w) (abs h)))
         (none (or (>= (abs w) 1024) (>= (abs h) 512))) (from (min (signed vy 0) (signed vy 1))) (to (+ from (abs h) 1))
         (rx (if (= n 0) 0 (truncate (* w 65536) n))) (ry (if (= n 0) 0 (truncate (* h 65536) n))))
    (declare (type s32 w h n from to rx ry))
    (set-reg row0 (wrap 32 from)) (set-reg row1 (wrap 32 (if none from to)))
    (set-reg steps-of (if none 0 (wrap 10 n))) (set-reg steep (if (= (abs w) n) 0 1))
    (set-reg run-x (wrap 32 rx)) (set-reg run-y (wrap 32 ry))))

(defprim px-setup start 1 "-------- ------------------------"
  (:doc "the first vertex: its place, and its values")
  (let* ((i (reg i0)) (x (reg vx i)) (y (reg vy i)) (c (reg vc i)) (u (reg vu i)) (v (reg vv i)))
    (set-reg x0 x) (set-reg y0 y)
    (set-reg at 0 (ldb (byte 8 0) c)) (set-reg at 1 (ldb (byte 8 8) c)) (set-reg at 2 (ldb (byte 8 16) c))
    (set-reg at 3 u) (set-reg at 4 v)))

(defprim px-setup (edge k 3) 2 "001 ----- ------------------------"
  (:doc "an edge: from its upper vertex down, its slope cut toward 0; a level one is in no row")
  (let* ((a (if (= k 2) (reg mid) (reg top))) (b (if (= k 1) (reg mid) (reg bot)))
         (ax (signed vx a)) (ay (signed vy a)) (h (- (signed vy b) ay))
         (s (if (= h 0) 0 (truncate (* (- (signed vx b) ax) 65536) h))))
    (declare (type s32 ax ay h) (type s64 s))
    (set-reg ex k (wrap 32 (ash ax 16))) (set-reg ey k (wrap 32 ay)) (set-reg es k (wrap 32 s))))

(defmacro set-steps (k)
  "the steps of value K over the triangle's plane, to the right and down: 20.12, cut toward 0"
  `(let* ((ia (reg i0)) (ib (reg i1)) (ic (reg i2)) (area (sext 64 (reg area)))
          (p (- (value ,k ib) (value ,k ia))) (q (- (value ,k ic) (value ,k ia)))
          (bx (- (signed vx ib) (signed vx ia))) (by (- (signed vy ib) (signed vy ia)))
          (cx (- (signed vx ic) (signed vx ia))) (cy (- (signed vy ic) (signed vy ia)))
          (right (if (= area 0) 0 (truncate (* 4096 (- (* p cy) (* q by))) area)))
          (down (if (= area 0) 0 (truncate (* 4096 (- (* q bx) (* p cx))) area))))
     (declare (type s64 area p q bx by cx cy right down))
     (set-reg dx ,k (wrap 32 right)) (set-reg dy ,k (wrap 32 down))))
(defprim px-setup (step k 5) 5 "001 ----- ------------------------"
  (:doc "a value's steps: 0-2 the colour's, where the polygon is Gouraud; 3 and 4 the texture's, where it has one")
  (set-steps k))

(defprim px-setup (run k 3) 5 "010 ----- ------------------------"
  (:doc "what a step adds to a channel of a Gouraud line: 16.16, cut toward 0")
  (let* ((n (reg steps-of)) (s (if (= n 0) 0 (truncate (* 65536 (- (value k 1) (value k 0))) n))))
    (declare (type s32 s))
    (set-reg dx k (wrap 32 s))))

;;; ---- a row -------------------------------------------------------------------------------------------

(defmacro in-rows () "the row is the primitive's and the drawing area's"
  '(and (>= (signed y) (signed row0)) (< (signed y) (signed row1)) (>= (signed y) (reg upper)) (<= (signed y) (reg lower))))
(defmacro set-span (from to)
  "FIRST and PAST: from FROM to TO, that one out, within the drawing area; none outside its rows"
  `(let* ((a (max ,from (reg left))) (b (if (in-rows) (min ,to (+ (reg right) 1)) a)))
     (declare (type s32 a b))
     (set-reg first (wrap 32 a)) (set-reg past (wrap 32 b))))
(defmacro edge-ceiling (k)
  "the first pixel at or right of edge K in the row"
  `(ash (+ (sext 32 (wrap 32 (+ (reg ex ,k) (* (reg es ,k) (wrap 32 (- (reg y) (reg ey ,k))))))) #xFFFF) -16))

(defprim px-row row-polygon 0 "001 ----- ------------------------"
  (:doc "a triangle's: between the long edge and the short one of this row")
  (let* ((k (if (< (signed y) (signed vy (reg mid))) 1 2)) (long (edge-ceiling 0)) (short (edge-ceiling k)))
    (declare (type s32 long short))
    (set-span (if (= (reg long-left) 1) long short) (if (= (reg long-left) 1) short long))))
(defprim px-row row-rectangle 0 "011 ----- ------------------------"
  (:doc "a rectangle's: from side to side")
  (set-span (signed ex 0) (signed ex 1)))
(defprim px-row row-line 0 "010 ----- ------------------------"
  (:doc "a line's: from its one end to the other; which of these pixels are its own, COVER-LINE says")
  (set-span (min (signed vx 0) (signed vx 1)) (+ (max (signed vx 0) (signed vx 1)) 1)))

(defun prim-illegal (cpu insn)
  (declare (type prim cpu) (type (unsigned-byte 40) insn) (ignore cpu))
  (host-write-string "psxgpu: no instruction of a primitive has the word ") (host-write-hex insn 10) (host-newline)
  nil)
(define-executor px-setup-step px-setup :illegal prim-illegal)
(define-executor px-row-step px-row :illegal prim-illegal)

;;; ---- a primitive of the machine -----------------------------------------------------------------------

(defun px-take (p command)
  "the primitive of P's abstract state, whose first word is COMMAND: its vertices, and its CLUT as it is now"
  (declare (type prim p) (type u32 command) (ignorable command))
  (let* ((gfx (gpu-gfx p)) (clut (ash (gs texture 0 clut-address) -1)))
    (declare (type u32 clut))
    (dotimes (i (gs immediate count))
      (setf (aref (prim-vx p) i) (wrap 32 (gs immediate i x)) (aref (prim-vy p) i) (wrap 32 (gs immediate i y))
            (aref (prim-vc p) i) (logand (gs immediate i color) #xFFFFFF)
            (aref (prim-vu p) i) (wrap 32 (gs immediate i u)) (aref (prim-vv p) i) (wrap 32 (gs immediate i v))))
    (when (= (gs texture 0 enable) 1)
      (px-bind-clut p (logior (ash (logand clut 1023) -4) (ash (logand (ash clut -10) 511) 6)))))
  nil)

(defmacro do-px-parts ((p command from to) &body body)
  "BODY for each part of the primitive that PX-TAKE took: a polygon's one or two triangles, a rectangle or a line, set up,
   with its rows FROM to before TO that the drawing area has"
  `(let ((parts (if (= (bit-field ,command 29 3) 1) (let ((gfx (gpu-gfx ,p))) (- (gs immediate count) 2)) 1)))
     (declare (type u32 parts))
     (dotimes (part parts)
       (setf (prim-i0 ,p) part (prim-i1 ,p) (+ part 1) (prim-i2 ,p) (+ part 2))
       (px-setup-run ,p ,command)
       (let ((,from (max (sext 32 (prim-row0 ,p)) (the s32 (gpu-ay1 ,p)))) (,to (min (sext 32 (prim-row1 ,p)) (the s32 (+ (gpu-ay2 ,p) 1)))))
         (declare (type s32 ,from ,to))
         ,@body))))

(defmacro do-px-draws ((p command from to) card &body processor)
  "the primitive that PX-TAKE took, part by part, by the form CARD, whose 2 leaves the part to the processor: PROCESSOR sends
   rows FROM to before TO of its picture. That has the later parts in it already, so they are the processor's as well: a
   half-transparent one would be blended twice"
  (let ((left (gensym "LEFT")))
    `(let ((,left 0))
       (declare (type u8 ,left))
       (px-assemble ,p ,command 1)
       (do-px-parts (,p ,command ,from ,to)
         (when (= ,left 0) (setq ,left (if (= ,card 2) 1 0)))
         (when (= ,left 1) ,@processor)))))

;;; what a graphics chip needs to know of these programs to run PX over a primitive's box (PRESENT:DEFINE-PIXEL-DRAWS, whose
;;; arguments these are; S is the machine, COMMAND the primitive's first word)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *px-draws*
    `(((s prim) command)
      :nodes core::psxgpu-px-nodes
      :words (12 k (aref (pixel-program s) k)) :steps (pixel-steps s)
      :primitive (x0 y0 ,@(loop for f in '(at dx dy) append (loop for k below 5 collect (list f k))) steps-of steep run-x run-y)
      :rows (first past) :row (y (setf (pixel-y s) (wrap 32 y)) (px-row-step s command))
      :reach px-reach :start ((keep 1)) :x x :y y
      :memories ((vram :card 1024) (clut :table 256 i (aref (pixel-clut s) i))))))

;;; ---- the two programs --------------------------------------------------------------------------------

(defun px-setup-has (stage command)
  "1 when the set-up of a primitive whose first word is COMMAND has an instruction at STAGE: a value that no pixel reads
   is left out"
  (declare (type u32 stage command))
  (let ((class (bit-field command 29 3)))
    (cond ((< stage 2) 1)
          ((= class 3) 0)
          ((< stage 5) (if (= class 1) 1 0))
          ((< stage 8) (bit-at command 28))
          (t (if (= class 1) (bit-at command 26) 0)))))

(defun px-setup-run (p command)
  "the set-up of P's primitive: of a polygon the triangle I0 I1 I2, of the others the vertices 0 and 1 (I0 is 0)"
  (declare (type prim p) (type u32 command))
  (dotimes (stage 10)
    (when (= (px-setup-has stage command) 1) (px-setup-step p (logior (ash stage 32) command))))
  nil)
