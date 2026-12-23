;;;; pixel.lisp - the instructions of a DS 3D pixel (src/isa/ndsgx/pixel.lisp) against the reference rasterizer, on random states.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; One judge (tests/grv/judge.lisp). A state is a polygon's POLYGON_ATTR, TEXIMAGE_PARAM and PLTT_BASE, DISP3DCNT and the
;;;; rendering registers, all random, over texture and palette memory of random halfwords; POLYGON-GFX says it to the
;;;; reference, of a polygon with no vertices, so that nothing is drawn. Each pixel has its own place, depth, colour,
;;;; texel coordinates and edge flag, and its own colour, depth and attributes stored before it: PLOT draws it, then
;;;; the program, and the three stored values are compared. Each instruction is left out in turn, which must be missed.
;;;;
;;;; The instructions and the reference share two things, in which the judge would see no fault: a 5-bit channel as 6 bits
;;;; (C5TO6), and how a rendering register is read from its bytes (RAW8, RAW16). SHARED-RULES runs instructions on
;;;; bytes written here against [GBATEK]'s values, written out here again: 0 stays 0, else twice the channel and one.
;;;;
;;;; Not in it: which pixels a polygon covers and how their values are interpolated, the rear plane, edge marking and fog.

(in-package :isa.ndsgx)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (import '(isel::define-judge isel::judge-below isel::judge-in isel::judge-give isel::judge-drawn isel::judge-left-out-p)))

(declaim (type pixel *px*) (type rend *end*) (type u32 *attr* *teximage*)
         (type (simple-array (unsigned-byte 16) (262144)) *tex-mem*) (type (simple-array (unsigned-byte 16) (49152)) *pal-mem*))
(defvar *px* (make-pixel))
(defvar *end* (make-rend))
(defparameter *attr* 0)
(defparameter *teximage* 0)
(defvar *tex-mem* (make-array 262144 :element-type '(unsigned-byte 16) :initial-element 0))
(defvar *pal-mem* (make-array 49152 :element-type '(unsigned-byte 16) :initial-element 0))
(define-decoder px-number px)

;;; the board's memories: 512 KiB of texture image and 96 KiB of palette, 0 past their end (src/sys/nds/vram.lisp)

(defun gx-tex-read (gx width offset)
  (declare (type gx gx) (type u8 width) (type u32 offset) (ignore gx))
  (if (>= offset #x80000)
      0
      (let* ((i (ash offset -1)) (h (aref *tex-mem* i)))
        (case width
          (8 (bit-field h (* 8 (logand offset 1)) 8))
          (16 h)
          (t (logior h (ash (aref *tex-mem* (logior i 1)) 16)))))))
(defun gx-texpal-read (gx width offset)
  (declare (type gx gx) (type u8 width) (type u32 offset) (ignore gx))
  (if (>= offset #x18000)
      0
      (let ((h (aref *pal-mem* (ash offset -1))))
        (if (= width 8) (bit-field h (* 8 (logand offset 1)) 8) h))))

(defun fill-memories ()
  (gx-reset *px*) (gx-init-gfx *px*)
  (dotimes (i 262144) (setf (aref *tex-mem* i) (judge-below 65536)))
  (dotimes (i 49152) (setf (aref *pal-mem* i) (judge-below 65536)))
  (px-bind-textures *px*)
  nil)

;;; ---- the state ------------------------------------------------------------------------------------

(defun one-in (n) (declare (type u32 n)) (if (= (judge-below n) 0) 1 0))

(defmacro some-id () "one of eight polygon IDs of all 6 bits: few, so that they meet, and each bit of an ID decides somewhere"
  '(case (judge-below 8) (0 0) (1 1) (2 2) (3 15) (4 31) (5 32) (6 33) (t 63)))

(defun polygon-state ()
  "a random polygon and rendering registers: IDs from a few, so that they meet; an alpha of 0 and of 31 often"
  (let* ((alpha (case (judge-below 4) (0 0) (1 31) (t (judge-below 32)))) (wbuf (judge-below 2)) (p *px*)
         (cnt (logior (- 1 (one-in 6)) (ash (judge-below 8) 1))))
    (declare (type u32 alpha wbuf cnt))
    (setq *attr* (logior (judge-below 16) (ash (judge-below 4) 4) (ash (judge-below 32) 6) (ash (judge-below 8) 11)
                         (ash (one-in 3) 14) (ash (judge-below 2) 15) (ash alpha 16) (ash (some-id) 24))
          *teximage* (logior (if (= (judge-below 8) 0) 65535 (judge-below 65536))
                             (ash (judge-below 16) 16) (ash (judge-below 8) 20) (ash (judge-below 8) 23)
                             (ash (judge-below 8) 26) (ash (judge-below 2) 29)))
    (dotimes (i 144) (setf (aref (gx-rraw p) i) (judge-below 256)))
    (setf (gx-render-disp-cnt p) cnt
          (aref (gx-p-attr p) 0) *attr* (aref (gx-p-texp p) 0) *teximage* (aref (gx-p-pal p) 0) (judge-below 8192)
          (aref (gx-p-flags p) 0) (ash wbuf 6) (aref (gx-p-n p) 0) 0
          (pixel-pltt-base p) (aref (gx-p-pal p) 0) (pixel-tolerance p) (if (= wbuf 1) #xFF #x200))
    (polygon-gfx p 0)
    (px-bind-toon p)
    (px-assemble p *attr* *teximage*))
  nil)

(defmacro texel-place (near) `(if (= ,near 0) (judge-below 128) (wrap 32 (- (judge-below 32768) 8192))))

(defun pixel-inputs (x)
  "pixel X's: 0 its place, 1 its depth, 2-4 its colour, 5 and 6 its texel coordinates, 7 the edge, 8-10 what is stored.
   One depth in eight lies outside its 24 bits, below 0 or past the last; one pixel in four is near its texture's first
   texel, so that a texture in the last 8 bytes of the memory is read"
  (declare (type u32 x))
  (let ((near (judge-below 4))
        (z (case (judge-below 16)
             (0 (wrap 32 (- -1 (judge-below 4096))))
             (1 (+ #x1000000 (judge-below 4096)))
             (t (judge-below #x1000000)))))
    (declare (type u32 near z))
    (setf (judge-in 0 x) (judge-below 49152) (judge-in 1 x) z
          (judge-in 2 x) (judge-below 512) (judge-in 3 x) (judge-below 512) (judge-in 4 x) (judge-below 512)
          (judge-in 5 x) (texel-place near) (judge-in 6 x) (texel-place near)
          (judge-in 7 x) (judge-below 2)
          (judge-in 8 x) (logior (judge-below 64) (ash (judge-below 64) 8) (ash (judge-below 64) 16)
                                 (ash (if (= (judge-below 3) 0) 0 (judge-below 32)) 24))
          ;; near the pixel's own depth in half of the cases
          (judge-in 9 x) (if (= (judge-below 2) 0) (logand (+ z (- (judge-below 2048) 1024)) #xFFFFFF) (judge-below #x1000000))
          (judge-in 10 x) (logior (some-id) (ash (some-id) 6) (ash (judge-below 16) 12))))
  nil)

(defun say-state ()
  (host-write-string "  POLYGON_ATTR ") (host-write-hex *attr* 8) (host-write-string ", TEXIMAGE_PARAM ") (host-write-hex *teximage* 8)
  (host-write-string ", PLTT_BASE ") (host-write-hex (pixel-pltt-base *px*) 4)
  (host-write-string ", DISP3DCNT ") (host-write-hex (gx-render-disp-cnt *px*) 4)
  (host-write-string ", ALPHA_TEST_REF ") (host-write-hex (raw8 (gx-rraw *px*) #x340) 2) (host-newline)
  nil)

;;; ---- a pixel --------------------------------------------------------------------------------------

(defun stored (i x)
  "what pixel X finds at the place I"
  (declare (type u32 i x))
  (setf (aref (gx-col *px*) i) (judge-in 8 x) (aref (gx-dep *px*) i) (judge-in 9 x) (aref (gx-att *px*) i) (judge-in 10 x))
  nil)

(defmacro given (i)
  "the three values at the place I, to the judge"
  `(progn (judge-give 1 (aref (gx-dep *px*) ,i)) (judge-give 2 (aref (gx-att *px*) ,i)) (aref (gx-col *px*) ,i)))

(defun by-reference (x)
  (declare (type u32 x))
  (let ((i (judge-in 0 x)) (n (gx-pixels *px*)))
    (declare (type u32 i) (type u64 n))
    (stored i x)
    (rend-set *end* (logand i 255) (sext 32 (judge-in 1 x)) 0 (judge-in 2 x) (judge-in 3 x) (judge-in 4 x)
              (sext 32 (judge-in 5 x)) (sext 32 (judge-in 6 x)))
    (plot *px* (logand i 255) (ash i -8) *end* (judge-in 7 x))
    (unless (= (gx-pixels *px*) n) (judge-drawn)))
  nil)

(defun by-program (x)
  (declare (type u32 x))
  (let ((p *px*) (i (judge-in 0 x)))
    (declare (type u32 i))
    (stored i x)
    (setf (pixel-at p) i (pixel-z p) (judge-in 1 x) (pixel-vr p) (judge-in 2 x) (pixel-vg p) (judge-in 3 x)
          (pixel-vb p) (judge-in 4 x) (pixel-tex-s p) (judge-in 5 x) (pixel-tex-t p) (judge-in 6 x)
          (pixel-edge p) (judge-in 7 x) (pixel-keep p) 1)
    (dotimes (k (pixel-steps p))
      (let ((w (aref (pixel-program p) k)))
        (unless (judge-left-out-p (wrap 32 (px-number w))) (px-step p w)))))
  nil)

(define-judge ds-pixel :size (64 8) :states 400 :lines 8 :words 3
  :state ((polygon-state))
  :line ((y) (dotimes (x 64) (pixel-inputs x)))
  :say ((say-state))
  :today ((x y) (by-reference x) (given (judge-in 0 x)))
  :made ((x y) (by-program x) (given (judge-in 0 x)))
  :without (length (isa-insn-list 'px)))

;;; ---- what the two texts share ----------------------------------------------------------------------

(defmacro px-stage-number (stage) (px-stage stage))

(defun shared-rules ()
  "TOON_TABLE's bytes through the toon instruction, and ALPHA_TEST_REF's into a program -> how many values differ"
  (let ((bad 0) (p *px*))
    (declare (type u32 bad))
    (dotimes (k 3)
      (dotimes (i 32)                     ; entry I has the channel I at K: byte 380h + 2I the low one
        (let ((h (ash i (* 5 k))))
          (declare (type u32 h))
          (setf (aref (gx-rraw p) (+ #x50 (* 2 i))) (logand h 255) (aref (gx-rraw p) (+ #x51 (* 2 i))) (ash h -8))))
      (px-bind-toon p)
      (dotimes (i 32)
        (let ((want (case i (0 0) (t (+ i i 1)))))
          (declare (type u32 want))
          (setf (pixel-vr p) (* 16 i))
          (px-step p (ash (px-stage-number toon) 32))
          (unless (and (= (pixel-r p) (if (= k 0) want 0)) (= (pixel-g p) (if (= k 1) want 0)) (= (pixel-b p) (if (= k 2) want 0)))
            (setq bad (+ bad 1))))))
    (setf (gx-render-disp-cnt p) 4)       ; the alpha test on
    (dotimes (ref 32)
      (setf (aref (gx-rraw p) #x10) ref)
      (px-assemble p (ash 31 16) 0)
      (let ((found 0))
        (declare (type u32 found))
        (dotimes (k (pixel-steps p))
          (when (= (aref (pixel-program p) k) (logior (ash (px-stage-number alpha-test) 32) ref)) (setq found (+ found 1))))
        (unless (= found 1) (setq bad (+ bad 1)))))
    (host-write-string "the shared rules against the manual: 96 channels, 32 references; differ: ")
    (host-write-udec bad) (host-newline)
    bad))

(define-entry main "main" ()
  (fill-memories)
  (if (= (+ (shared-rules) (ds-pixel)) 0) 0 1))
