;;;; pixel.lisp - the instructions of a PS1 primitive and of its pixels (src/isa/psxgpu: prim.lisp, pixel.lisp) against the same drawn by hand.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Four judges (tests/grv/judge.lisp), each state a drawing command and a GPUSTAT, texture window and CLUT that
;;;; came through GP0-WRITE, all random, over a VRAM of random halfwords (a fifth of them 0000h):
;;;;
;;;;   psx-pixel      pixels with a place, a colour and texture coordinates each of their own, against PLOT
;;;;   psx-polygon    a triangle or a quad of a corner of VRAM, against RASTER-TRIANGLE
;;;;   psx-rectangle  a rectangle, against RASTER-RECT
;;;;   psx-line       a line, against RASTER-LINE
;;;;
;;;; These four are before.lisp's, called the reference here. For the last three it draws the command into *TODAY*. Over *MADE*, the same VRAM without it, the set-up
;;;; and the row's instructions run once a row, and the pixel's program at every pixel of the corner, covered or not:
;;;; COVER says which are. Each instruction is left out in turn, which must be missed: in the first judge the pixel's
;;;; own rules, in each other one those of its primitive. The vertices are the reference's, as GP0 decoded them. The page
;;;; and the CLUT lie outside the corner drawn into: a primitive that draws over its own texels reads them in the
;;;; reference's order, which no pixel alone has.
;;;;
;;;; The instructions and the reference share three things, in which the judges would see no fault: the dither matrix
;;;; (DITHER-OFFSET), the four blends (*PSX-SEMI-MODES*) and the narrowing to 5 bits (SAT5). SHARED-RULES runs those
;;;; instructions against the values and formulas of [PSXSPX] "GPU Rendering Attributes", written out here again.

(in-package :isa.psxgpu)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (import '(isel::define-judge isel::judge-random isel::judge-below isel::judge-in isel::judge-left-out-p
            isel::judge-drawn)))

(declaim (type prim *today* *made*) (type u32 *command* *clut*)
         (type (simple-array u32 (38)) *rows*) (type u8 *triangles* *part*))
(defvar *today* (make-prim))
(defvar *made* (make-prim))
(defparameter *command* 0 "the drawing command's first word")
(defparameter *clut* 0 "its CLUT attribute")
(defvar *rows* (make-array 38 :element-type 'u32 :initial-element 0)
  "what the row's pixels of each of two triangles read: X0 Y0 AT DX DY FIRST PAST")
(defparameter *triangles* 0)
(defparameter *part* 0 "the judge that runs: 0 psx-pixel, 1 psx-polygon, 2 psx-rectangle, 3 psx-line")
(define-decoder px-number px)
(define-decoder setup-number px-setup)
(define-decoder row-number px-row)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *parts*
    (flet ((of (isa names) (mapcar (lambda (n) (cons isa (insn-index (find-insn isa n)))) names)))
      (list (loop for i in (isa-insn-list 'px) unless (member (insn-name i) '(cover-span cover-line)) collect (cons 'px (insn-index i)))
            (append (of 'px-setup '(order-polygon start edge0 edge1 edge2 step0 step1 step2 step3 step4))
                    (of 'px-row '(row-polygon)) (of 'px '(cover-span)))
            (append (of 'px-setup '(order-rectangle start)) (of 'px-row '(row-rectangle)) (of 'px '(cover-span)))
            (append (of 'px-setup '(order-line start run0 run1 run2)) (of 'px-row '(row-line)) (of 'px '(cover-line)))))
    "each judge's instructions, (isa . number), in the order the judge leaves them out"))
(defmacro left-out-p (isa number)
  "is ISA's instruction NUMBER the one that the judge leaves out now?"
  `(judge-left-out-p
    (case *part*
      ,@(loop for part in *parts* for p from 0
              collect `(,p (case ,number
                             ,@(loop for (i . n) in part for k from 0 when (eq i isa) collect `(,n ,k))
                             (t 999))))
      (t 999))))

;;; ---- the state ------------------------------------------------------------------------------------

(defun both (w)
  "the word W to the GP0 port of both GPUs"
  (declare (type u32 w))
  (gp0-write *today* w) (gp0-write *made* w)
  nil)

(defun fill-vram ()
  (gpu-reset *today*) (gpu-reset *made*)
  (dotimes (i +gpu-vram-words+)
    (let ((h (if (= (judge-below 5) 0) 0 (judge-below 65536))))
      (setf (aref (gpu-vram *today*) i) h (aref (gpu-vram *made*) i) h)))
  nil)

(defun environment (low)
  "random environment commands; LOW 16: the page in the lower half of VRAM. The drawing area all of VRAM"
  (declare (type u32 low))
  (both (logior #xE1000000 (judge-below 2048) low))
  (both (logior #xE2000000 (if (= (judge-below 2) 0) 0 (judge-below 1048576))))
  (both (logior #xE6000000 (judge-below 4)))
  (both #xE3000000) (both (logior #xE4000000 1023 (ash 511 10))) (both #xE5000000)
  (setq *clut* (logior (judge-below 64) (ash (if (= low 0) (judge-below 512) (+ 256 (judge-below 256))) 6)))
  nil)

(defun corner ()
  "a random drawing area in the corner of 64 x 64; the reference's corner as it was before its last primitive"
  (dotimes (y 64)
    (dotimes (x 64) (vram-set *today* x y (vram-ref *made* x y))))
  (let ((x1 (judge-below 16)) (y1 (judge-below 16)))
    (both (logior #xE3000000 x1 (ash y1 10)))
    (both (logior #xE4000000 (+ 40 (judge-below 24)) (ash (+ 40 (judge-below 24)) 10))))
  nil)

(defun say-state ()
  (host-write-string "  command ") (host-write-hex *command* 8)
  (host-write-string ", GPUSTAT ") (host-write-hex (gpu-stat *made*) 8)
  (host-write-string ", window ") (host-write-hex (gpu-window *made*) 5)
  (host-write-string ", CLUT ") (host-write-hex *clut* 4) (host-newline)
  nil)

(defun ready ()
  "the program of *COMMAND*, its CLUT read"
  (px-bind-clut *made* *clut*)
  (px-assemble *made* *command* 1)
  nil)

;;; ---- a pixel by its program -----------------------------------------------------------------------

(defun run-at (x y)
  "the program at the pixel (X, Y), without the instruction that the judge leaves out"
  (declare (type u32 x y))
  (let ((p *made*))
    (setf (pixel-x p) x (pixel-y p) y (pixel-keep p) 1)
    (dotimes (k (pixel-steps p))
      (let ((w (aref (pixel-program p) k)))
        (unless (left-out-p px (wrap 32 (px-number w))) (px-step p w)))))
  nil)

(defmacro halfword-of (gpu x y &body draws)
  "the halfword at (X, Y) of GPU's VRAM after DRAWS; the old one is put back"
  `(let ((old (vram-ref ,gpu ,x ,y)) (new 0))
     (declare (type u32 old new))
     ,@draws
     (setq new (vram-ref ,gpu ,x ,y))
     (vram-set ,gpu ,x ,y old)
     new))

;;; ---- pixels alone ---------------------------------------------------------------------------------

(defun pixel-colour (x)
  "the colour of the pixel X of the line: its own in a Gouraud primitive, else the command's"
  (declare (type u32 x))
  (if (and (/= (bit-field *command* 29 3) 3) (logbitp 28 *command*)) (judge-in 2 x) (logand *command* #xFFFFFF)))

(defun plot-state ()
  "a random command, said in the abstract state as GPU-PRIMITIVE's callers do"
  (setq *command* (logior (ash (+ 1 (judge-below 3)) 29) (judge-below #x20000000)))
  (let* ((c *command*) (class (bit-field c 29 3)) (tme (if (= class 2) 0 (bit-at c 26))) (tge (bit-at c 24))
         (iip (if (= class 3) 0 (bit-at c 28))))
    (declare (type u32 c class))
    (gpu-set-clut *today* *clut*)
    (gpu-primitive *today* (gfx-code topology triangle-list) 3 tme tge iip (bit-at c 25)
                   (if (and (/= class 3) (or (= iip 1) (and (= tme 1) (= tge 0)))) 1 0))
    (rctx-init *today*))
  nil)

(define-judge psx-pixel :size (64 8) :states 160 :lines 8
  :state ((environment 0) (plot-state) (ready))
  :line ((y) (dotimes (x 64)
               (setf (judge-in 0 x) (judge-below 1024) (judge-in 1 x) (judge-below 512) (judge-in 2 x) (judge-below 16777216)
                     (judge-in 3 x) (wrap 32 (- (judge-below 700) 200)) (judge-in 4 x) (wrap 32 (- (judge-below 700) 200)))))
  :say ((say-state))
  :today ((x y) (let ((n (gpu-pixels *today*)))
                  (declare (type u64 n))
                  (halfword-of *today* (judge-in 0 x) (judge-in 1 x)
                    (plot *today* (sext 32 (judge-in 0 x)) (sext 32 (judge-in 1 x)) (pixel-colour x)
                          (judge-in 3 x) (judge-in 4 x) (rc-dither *rc*))
                    (unless (= (gpu-pixels *today*) n) (judge-drawn)))))
  :made ((x y) (let ((p *made*) (c (pixel-colour x)))
                 (declare (type u32 c))
                 (setf (pixel-x0 p) (judge-in 0 x) (pixel-y0 p) (judge-in 1 x)
                       ;; covered: a row of this one pixel, a line of one step
                       (pixel-first p) (judge-in 0 x) (pixel-past p) (+ (judge-in 0 x) 1)
                       (pixel-steps-of p) 0 (pixel-steep p) 0 (pixel-run-x p) 0 (pixel-run-y p) 0)
                 (dotimes (k 3) (setf (aref (pixel-at p) k) (logand (ash c (* -8 k)) 255)))
                 (setf (aref (pixel-at p) 3) (judge-in 3 x) (aref (pixel-at p) 4) (judge-in 4 x))
                 (dotimes (k 5) (setf (aref (pixel-dx p) k) 0 (aref (pixel-dy p) k) 0))
                 (halfword-of p (judge-in 0 x) (judge-in 1 x) (run-at (judge-in 0 x) (judge-in 1 x)))))
  :without (- (length (isa-insn-list 'px)) 2))      ; COVER's two are the primitives'

;;; ---- primitives -----------------------------------------------------------------------------------

(defun as-drawn (x y)
  "the pixel (X, Y) after the reference drew the primitive; *MADE* has it as it was"
  (declare (type u32 x y))
  (let ((h (vram-ref *today* x y)))
    (unless (= h (vram-ref *made* x y)) (judge-drawn))
    h))

(declaim (type s32 *last-x* *last-y*))
(defparameter *last-x* 0)
(defparameter *last-y* 0)
(defun random-xy ()
  "a vertex near the corner, as a parameter word"
  (setq *last-x* (- (judge-below 84) 10) *last-y* (- (judge-below 84) 10))
  (logior (wrap 11 *last-x*) (ash (wrap 11 *last-y*) 16)))
(defun next-xy ()
  "another vertex near the corner; sometimes the last one again, on its row or in its column, or as far from it as a
   primitive may reach, or one more"
  (let ((x *last-x*) (y *last-y*) (w (random-xy)))
    (declare (type s32 x y) (type u32 w))
    (case (judge-below 14)
      (0 nil) (1 (setq x *last-x*)) (2 (setq y *last-y*))
      (3 (setq x (- x 1023) y *last-y*)) (4 (setq x (- x 1024) y *last-y*))
      (5 (setq x *last-x* y (- y 511))) (6 (setq x *last-x* y (- y 512)))
      (t (return-from next-xy w)))
    (setq *last-x* x *last-y* y)
    (logior (wrap 11 x) (ash (wrap 11 y) 16))))

(defun take-vertices ()
  "the reference's vertices, as it decoded them, to *MADE*"
  (dotimes (i 4)
    (setf (aref (prim-vx *made*) i) (wrap 32 (aref *vx-x* i)) (aref (prim-vy *made*) i) (wrap 32 (aref *vx-y* i))
          (aref (prim-vc *made*) i) (aref *vx-c* i)
          (aref (prim-vu *made*) i) (wrap 32 (aref *vx-u* i)) (aref (prim-vv *made*) i) (wrap 32 (aref *vx-v* i))))
  nil)

(defun row-of (triangle y)
  "the set-up of the primitive, or of a quad's TRIANGLE, and its row Y; what the pixels read is kept in *ROWS*"
  (declare (type u8 triangle) (type u32 y))
  (let ((p *made*) (at (* 19 triangle)))
    (declare (type u32 at))
    (setf (prim-i0 p) triangle (prim-i1 p) (+ triangle 1) (prim-i2 p) (+ triangle 2) (pixel-y p) y)
    ;; what no primitive leaves: a value that the set-up forgets is seen
    (setf (prim-row0 p) 700 (prim-row1 p) 0 (pixel-steps-of p) 1023 (pixel-steep p) (logxor (pixel-steep p) 1) (prim-area p) 0)
    (dotimes (k 5) (setf (aref (pixel-at p) k) #x5A5A5A (aref (pixel-dx p) k) #x5A5A5A (aref (pixel-dy p) k) #x5A5A5A))
    (if (judge-left-out-p #xFFFFFFFF)     ; none is
        (px-setup-run p *command*)
        (dotimes (stage 10)
          (when (= (px-setup-has stage *command*) 1)
            (let ((w (logior (ash stage 32) *command*)))
              (unless (left-out-p px-setup (wrap 32 (setup-number w))) (px-setup-step p w))))))
    (unless (left-out-p px-row (wrap 32 (row-number *command*))) (px-row-step p *command*))
    (setf (aref *rows* at) (pixel-x0 p) (aref *rows* (+ at 1)) (pixel-y0 p)
          (aref *rows* (+ at 17)) (pixel-first p) (aref *rows* (+ at 18)) (pixel-past p))
    (dotimes (k 5)
      (setf (aref *rows* (+ at 2 k)) (aref (pixel-at p) k) (aref *rows* (+ at 7 k)) (aref (pixel-dx p) k)
            (aref *rows* (+ at 12 k)) (aref (pixel-dy p) k))))
  nil)

(defun run-in-row (triangle x y)
  "the pixel's program at (X, Y) with what the row of TRIANGLE left"
  (declare (type u8 triangle) (type u32 x y))
  (let ((p *made*) (at (* 19 triangle)))
    (declare (type u32 at))
    (setf (pixel-x0 p) (aref *rows* at) (pixel-y0 p) (aref *rows* (+ at 1))
          (pixel-first p) (aref *rows* (+ at 17)) (pixel-past p) (aref *rows* (+ at 18)))
    (dotimes (k 5)
      (setf (aref (pixel-at p) k) (aref *rows* (+ at 2 k)) (aref (pixel-dx p) k) (aref *rows* (+ at 7 k))
            (aref (pixel-dy p) k) (aref *rows* (+ at 12 k))))
    (run-at x y))
  nil)

(defun polygon-state ()
  "a random polygon, drawn by the reference; its page's attribute is the environment's page"
  (setq *command* (logior #x20000000 (judge-below #x20000000)))
  (let* ((c *command*) (iip (bit-at c 28)) (tme (bit-at c 26)) (n (if (logbitp 27 c) 4 3)))
    (declare (type u32 c) (type u8 n))
    (gp0-write *today* c)
    (dotimes (i n)
      (when (and (= iip 1) (> i 0)) (gp0-write *today* (judge-below 16777216)))
      (gp0-write *today* (if (= i 0) (random-xy) (next-xy)))
      (when (= tme 1)
        (gp0-write *today* (logior (judge-below 65536)
                                   (ash (case i (0 *clut*) (1 (logand (gpu-stat *made*) #x1FF)) (t 0)) 16)))))
    (setq *triangles* (- n 2)))
  (take-vertices)
  nil)

(define-judge psx-polygon :size (64 64) :states 110 :lines 64
  :state ((environment 16) (corner) (polygon-state) (ready))
  :say ((say-state))
  :today ((x y) (as-drawn x y))
  :line ((y) (row-of 0 y) (when (= *triangles* 2) (row-of 1 y)))
  :made ((x y) (halfword-of *made* x y (run-in-row 0 x y) (when (= *triangles* 2) (run-in-row 1 x y))))
  :without 12)

(defun rectangle-state ()
  (setq *command* (logior #x60000000 (judge-below #x20000000)))
  (gp0-write *today* *command*)
  (gp0-write *today* (random-xy))
  (when (logbitp 26 *command*) (gp0-write *today* (logior (judge-below 65536) (ash *clut* 16))))
  (when (= (bit-field *command* 27 2) 0) (gp0-write *today* (logior (judge-below 60) (ash (judge-below 60) 16))))
  (take-vertices)
  nil)

(define-judge psx-rectangle :size (64 64) :states 100 :lines 64
  :state ((environment 16) (corner) (rectangle-state) (ready))
  :say ((say-state))
  :today ((x y) (as-drawn x y))
  :line ((y) (row-of 0 y))
  :made ((x y) (halfword-of *made* x y (run-in-row 0 x y)))
  :without 4)

(defun line-state ()
  (setq *command* (logior #x40000000 (logand (judge-below #x20000000) #xF7FFFFFF)))   ; bit 27: a polyline
  (gp0-write *today* *command*)
  (gp0-write *today* (random-xy))
  (when (logbitp 28 *command*) (gp0-write *today* (judge-below 16777216)))
  (gp0-write *today* (next-xy))
  (take-vertices)
  nil)

(define-judge psx-line :size (64 64) :states 220 :lines 64
  :state ((environment 16) (corner) (line-state) (ready))
  :say ((say-state))
  :today ((x y) (as-drawn x y))
  :line ((y) (row-of 0 y))
  :made ((x y) (halfword-of *made* x y (run-in-row 0 x y)))
  :without 7)

;;; ---- what the two texts share ----------------------------------------------------------------------

(declaim (type (simple-array (signed-byte 32) (16)) *manual-dither*))
(defvar *manual-dither* (make-array 16 :element-type '(signed-byte 32)
                                       :initial-contents '(-4 0 -3 1  2 -2 3 -1  -3 1 -4 0  3 -1 2 -2)))

(defmacro stepped (stage register) "the instruction of STAGE for REGISTER on *MADE*"
  `(px-step *made* (logior ,(ash (px-stage stage) 32) ,register)))

(defun shared-rules ()
  "the dither matrix, the narrowing and the blends as instructions against the manual -> how many values differ"
  (let ((bad 0) (p *made*))
    (declare (type u32 bad))
    (dotimes (y 4)
      (dotimes (x 4)
        (setf (pixel-x p) (+ x 8) (pixel-y p) (+ y 4) (pixel-r p) 100)
        (stepped dither #x200)
        (unless (= (sext 32 (pixel-r p)) (+ 100 (aref *manual-dither* (+ x (* 4 y))))) (setq bad (+ bad 1)))))
    (dotimes (k 512)                      ; -8 to 503, more than the texture function and the matrix give
      (let ((v (- k 8)))
        (declare (type s32 v))
        (setf (pixel-r p) (wrap 32 v))
        (stepped narrow 0)
        (unless (= (pixel-r5 p) (if (< v 0) 0 (if (> v 255) 31 (floor v 8)))) (setq bad (+ bad 1)))))
    (setf (pixel-x p) 0 (pixel-y p) 0 (pixel-semi p) 1)
    (dotimes (mode 4)
      (dotimes (b 32)
        (dotimes (f 32)
          (halfword-of p 0 0
            (vram-set p 0 0 (* b 1057))   ; B in all three channels
            (setf (pixel-r5 p) f (pixel-g5 p) f (pixel-b5 p) f)
            (stepped blend (ash mode 5)))
          (let ((want (case mode (0 (floor (+ b f) 2)) (1 (min 31 (+ b f))) (2 (if (< b f) 0 (- b f))) (t (min 31 (+ b (floor f 4)))))))
            (declare (type u32 want))
            (unless (and (= (pixel-r5 p) want) (= (pixel-g5 p) want) (= (pixel-b5 p) want)) (setq bad (+ bad 1)))))))
    (host-write-string "the shared rules against the manual: 16 dither values, 512 narrowed, 4096 blended; differ: ")
    (host-write-udec bad) (host-newline)
    bad))

(define-entry main "main" ()
  (setq *by-hand* 1)
  (fill-vram)
  (let ((bad (+ (shared-rules) (psx-pixel))))
    (declare (type u32 bad))
    (setq *part* 1 bad (+ bad (psx-polygon)) *part* 2 bad (+ bad (psx-rectangle)) *part* 3 bad (+ bad (psx-line)))
    (if (= bad 0) 0 1)))
