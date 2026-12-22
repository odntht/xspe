;;;; grvfsdev.lisp - fsgraphs.lisp's graphs through grvadreno.lisp's fragment stage, drawn on a device: every pixel against grvrun.lisp.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Not a ctest (no device here): built as grvkdev is (src/isa/adreno/README.md, "grv on the Adreno") and run on
;;;; the phone. One triangle past the 64x64 RGBA32 uint target's corners covers every pixel (so every 2x2 quad is
;;;; whole), its one varying four planes in the clip-space x and y: a = 4 + 4x + y, b = 5 - 3x + 2y,
;;;; w = 6 + 6x - 5y, c = 2 + x + 3y. Graph 4 (the inputs as they come) is drawn first: each pixel's interpolated
;;;; inputs, read back, checked within 1/100 of the planes at its centre and kept; constant bank 1 the floats i / 4
;;;; (GFS-BANK-WORD), each word a program asks for loaded at its constant. Then each graph's each output
;;;; slot, drawn alone at slot 0 over a target first written 0xEEEEEEEE: grvrun.lisp runs the graph on every pair of
;;;; quads with the inputs read back (the quad's lanes as grvrun has them), and each pixel's words are its outputs,
;;;; the components the graph writes, or the mark where grvrun killed it. Texture units 0 and 1 are one 16x16 RGBA8
;;;; texture (texel (x, y): 17 x, 17 y, 17 ((x + y) mod 16), 255 - 17 x), sampled nearest with repeat; grvrun's sampler
;;;; reads the same texel in Lisp, each byte b the f32 b / 255; a coordinate within 1/64 texel of an edge, or past 64
;;;; texels, is the hardware's fixed point's to round: those components are not compared, and counted. A line a
;;;; draw, then "grvfsdev: PASS" when every pixel of every draw is grvrun's.

(in-package :present)

(defconstant +gfd-w+ 64)
(defconstant +gfd-h+ 64)
(defconstant +gfd-pitch+ 1024 "16 bytes a pixel")
(defconstant +gfd-fs+ 4096 "the fragment program's first byte in bo 1")
(defconstant +gfd-mark+ #xEEEEEEEE "the target before a draw: what a killed pixel keeps")
(defconstant +gfd-edge+ #xFFFFFFFE "grvrun's texel where a coordinate is at an edge: not compared")

(defvar *gfd* (isa.adreno::make-kmd))
(declaim (type isa.adreno::kmd *gfd*))
(declaim (type (simple-array u32 (16384)) *gfd-in*))
(defvar *gfd-in* (make-array 16384 :element-type 'u32 :initial-element 0) "pixel p's input k at p * 4 + k")
(declaim (type (simple-array u32 (8192)) *gfd-frame*))
(defvar *gfd-frame* (make-array 8192 :element-type 'u32 :initial-element 0))
(declaim (type (simple-array u32 (4096)) *gfd-banks*))
(defvar *gfd-banks* (make-array 4096 :element-type 'u32 :initial-element 0))
(declaim (type (simple-array u32 (1024)) *gfd-consts*))
(defvar *gfd-consts* (make-array 1024 :element-type 'u32 :initial-element 0) "the fragment program's constants")

(defun gfd-texel-byte (x y c)
  "byte C of the test texture's texel (X, Y)"
  (declare (type u32 x y c))
  (cond ((= c 0) (* 17 x)) ((= c 1) (* 17 y)) ((= c 2) (* 17 (logand (+ x y) 15))) (t (- 255 (* 17 x)))))

(defun gfd-texel-coord (v)
  "texel coordinate V (floats, 16 texels a unit) wrapped by repeat -> the texel, or 16 at an edge or past 64"
  (declare (type single-float v))
  (let ((u (* v 16.0)))
    (declare (type single-float u))
    ;; past 64 texels (or not a number) first: floor takes no larger value
    (if (< (abs u) 64.0)
        (let* ((i (floor u)) (f (- u (float i 1.0))))
          (declare (type s32 i) (type single-float f))
          (if (or (< f 0.015625) (> f 0.984375)) 16 (logand i 15)))
        16)))

(defun isel::grvrun-sample (frame imm n mask)
  "the test texture's nearest texel at each lane's (s, t), projected when the sample is"
  (declare (type (simple-array u32 (8192)) frame) (type u32 imm n mask) (ignore n))
  (let ((proj (logand (ash imm -16) 1)) (sa isel::+gf-sarg+))
    (declare (type u32 proj sa))
    (dotimes (l 8)
      (when (logbitp l mask)
        (let* ((q (bits-f32 (aref frame (+ sa 24 l))))
               (s (if (= proj 1) (/ (bits-f32 (aref frame (+ sa l))) q) (bits-f32 (aref frame (+ sa l)))))
               (tt (if (= proj 1) (/ (bits-f32 (aref frame (+ sa 8 l))) q) (bits-f32 (aref frame (+ sa 8 l)))))
               (x (gfd-texel-coord s)) (y (gfd-texel-coord tt)))
          (declare (type single-float q s tt) (type u32 x y))
          (dotimes (c 4)
            (setf (aref frame (+ isel::+gf-sres+ (* 8 c) l))
                  (if (or (= x 16) (= y 16)) +gfd-edge+
                      (fdiv :f32 :rne (int-to-f :f32 :rne (gfd-texel-byte x y c)) #x437F0000)))))))))

(defun gfd-plane (k x y)
  "input K's plane at clip-space X, Y"
  (declare (type u32 k) (type single-float x y))
  (cond ((= k 0) (+ 4.0 (* 4.0 x) y))
        ((= k 1) (+ 5.0 (* -3.0 x) (* 2.0 y)))
        ((= k 2) (+ 6.0 (* 6.0 x) (* -5.0 y)))
        (t (+ 2.0 x (* 3.0 y)))))

(defun gfd-vertex (m i x y)
  "vertex I: the position (X, Y, 0, 1) and the four planes there"
  (declare (type u32 m i) (type single-float x y))
  (let ((at (* 32 i)))
    (declare (type u32 at))
    (isa.adreno::host-adreno-map-write32 m at (f32-bits x))
    (isa.adreno::host-adreno-map-write32 m (+ at 4) (f32-bits y))
    (isa.adreno::host-adreno-map-write32 m (+ at 8) 0)
    (isa.adreno::host-adreno-map-write32 m (+ at 12) (f32-bits 1.0))
    (dotimes (k 4) (isa.adreno::host-adreno-map-write32 m (+ at 16 (* 4 k)) (f32-bits (gfd-plane k x y))))))

(defun gfd-draw (k ninstr vs-n)
  "the fragment program in *AD-CODE* (NINSTR words) drawn over the target, written +GFD-MARK+ first -> 1 when it ran"
  (declare (type isa.adreno::kmd k) (type u32 ninstr vs-n))
  (let ((pm (aref (isa.adreno::kmd-map k) 1)) (tm (aref (isa.adreno::kmd-map k) 3)))
    (declare (type u32 pm tm))
    (dotimes (i ninstr)
      (isa.adreno::host-adreno-map-write32 pm (+ +gfd-fs+ (* 8 i)) (ldb (byte 32 0) (aref isel::*ad-code* i)))
      (isa.adreno::host-adreno-map-write32 pm (+ +gfd-fs+ (* 8 i) 4) (ldb (byte 32 32) (aref isel::*ad-code* i))))
    ;; the prefetch reads past the end: nops
    (dotimes (i 64)
      (isa.adreno::host-adreno-map-write32 pm (+ +gfd-fs+ (* 8 (+ ninstr i))) 0)
      (isa.adreno::host-adreno-map-write32 pm (+ +gfd-fs+ (* 8 (+ ninstr i)) 4) 0))
    (dotimes (i (* (floor +gfd-pitch+ 4) +gfd-h+)) (isa.adreno::host-adreno-map-write32 tm (* 4 i) +gfd-mark+))
    (dotimes (s isel::*ad-cb-n*)
      (let ((key (aref isel::*ad-cb-src* s)))
        (declare (type u32 key))
        (setf (aref *gfd-consts* (+ isel::+ad-cb-base+ s))
              (aref *gfd-banks* (+ (* 2048 (logand (ash key -16) 1)) (logand key 2047))))))
    (let* ((iova (isa.adreno::kmd-iova k)) (scratch (+ (aref iova 0) 16320)) (at (adreno-present-init k scratch))
           (end (if (= at 0) 0
                    (isa.adreno::adreno-draw k at scratch (aref iova 3) +gfd-pitch+ +gfd-w+ +gfd-h+ (aref iova 2) 3 1
                                             (aref iova 1) vs-n (+ (aref iova 1) +gfd-fs+) (+ ninstr 64)
                                             isel::*ad-footprint* (max 2 (+ isel::*ad-stack* 1)) isel::*ad-full-quad*
                                             isel::+ad-fs-out+ *gfd-consts* (+ isel::+ad-cb-base+ isel::*ad-cb-n*) 1
                                             (aref iova 5) isa.adreno::*adr-no-st*))))
      (declare (type u32 at end))
      (if (and (/= end 0) (= (isa.adreno::kmd-submit k 0 end) 1) (= (isa.adreno::kmd-wait k 2000) 1)) 1 0))))

(defun gfd-word (x y c)
  "component C of the target's pixel (X, Y)"
  (declare (type u32 x y c))
  (isa.adreno::host-adreno-map-read32 (aref (isa.adreno::kmd-map *gfd*) 3) (+ (* y +gfd-pitch+) (* 16 x) (* 4 c))))

(defun gfd-lane-x (qx l) (declare (type u32 qx l)) (+ (* 2 (+ qx (ash l -2))) (logand l 1)))
(defun gfd-lane-y (qy l) (declare (type u32 qy l)) (+ (* 2 qy) (logand (ash l -1) 1)))

(defun gfd-inputs ()
  "graph 4's draw read back into *GFD-IN* -> the pixels farther than 1/100 from the planes"
  (let ((far 0))
    (declare (type u32 far))
    (dotimes (y +gfd-h+ far)
      (dotimes (x +gfd-w+)
        (dotimes (c 4)
          (let* ((v (gfd-word x y c))
                 (want (gfd-plane c (- (/ (* 2.0 (+ (float x) 0.5)) (float +gfd-w+)) 1.0)
                                  (- (/ (* 2.0 (+ (float y) 0.5)) (float +gfd-h+)) 1.0)))
                 (d (- (bits-f32 v) want)))
            (declare (type u32 v) (type single-float want d))
            (setf (aref *gfd-in* (+ (* 4 (+ (* y +gfd-w+) x)) c)) v)
            (unless (< (abs d) 0.01)
              (when (= far 0)
                (host-write-string "grvfsdev: pixel (") (host-write-udec x) (host-write-string ", ") (host-write-udec y)
                (host-write-string ") input ") (host-write-udec c) (host-write-string " reads ") (host-write-hex v 8)
                (host-write-string ", the plane ") (host-write-hex (f32-bits want) 8) (host-newline))
              (setq far (+ far 1)))))))))

(defun gfd-check (g slot)
  "graph G's slot SLOT just drawn, against grvrun on the inputs read back -> the pixels that differ"
  (declare (type u32 g slot))
  (let ((bad 0) (killed 0) (mask 0) (edges 0) (near 0))
    (declare (type u32 bad killed mask edges near))
    (gfs-graph g slot)
    (isel::grv-dead)
    (dotimes (x isel::*grv-n*)
      (when (and (isel::grv-live-p x) (= (aref isel::*grv-kind* x) (isel::grv-kind "output")))
        (setq mask (logior mask (ash 1 (logand (isel::grv-imm-of x) 3))))))
    (dotimes (qy (floor +gfd-h+ 2))
      (dotimes (qp (floor +gfd-w+ 4))
        (let ((qx (* 2 qp)))
          (declare (type u32 qx))
          (dotimes (l 8)
            (let ((p (+ (* (gfd-lane-y qy l) +gfd-w+) (gfd-lane-x qx l))))
              (declare (type u32 p))
              (dotimes (c 4) (setf (aref *gfd-frame* (+ isel::+gf-in+ (* 8 c) l)) (aref *gfd-in* (+ (* 4 p) c))))))
          (dotimes (i 32) (setf (aref *gfd-frame* (+ isel::+gf-out+ i)) 0))
          (setf (aref *gfd-frame* isel::+gf-ctl+) 255 (aref *gfd-frame* (+ isel::+gf-ctl+ 1)) 255
                (aref *gfd-frame* (+ isel::+gf-ctl+ 2)) 0)
          (isel::grvrun *gfd-frame* *gfd-banks*)
          (dotimes (l 8)
            (let ((x (gfd-lane-x qx l)) (y (gfd-lane-y qy l))
                  (dead (logbitp l (aref *gfd-frame* (+ isel::+gf-ctl+ 2)))) (wrong 0))
              (declare (type u32 x y wrong))
              (when dead (setq killed (+ killed 1)))
              (dotimes (c 4)
                (let ((got (gfd-word x y c)) (want (aref *gfd-frame* (+ isel::+gf-out+ (* 8 c) l))))
                  (declare (type u32 got want))
                  (cond (dead (unless (= got +gfd-mark+) (setq wrong (+ wrong 1))))
                        ((and (logbitp c mask) (= want +gfd-edge+)) (setq edges (+ edges 1)))
                        ;; graph 2's component 1 is b / a: any quotient within the reciprocal's bound
                        ((and (= g 2) (= c 1) (/= got want)
                              (let ((at (* 4 (+ (* y +gfd-w+) x))))
                                (declare (type u32 at))
                                (= (rcpb-quotient-p got (aref *gfd-in* (+ at 1)) (aref *gfd-in* at)) 1)))
                         (setq near (+ near 1)))
                        ((logbitp c mask) (unless (= got want) (setq wrong (+ wrong 1)))))))
              (when (> wrong 0)
                (when (< bad 4)
                  (host-write-string "grvfsdev:   pixel (") (host-write-udec x) (host-write-string ", ")
                  (host-write-udec y) (host-write-string ")")
                  (when dead (host-write-string ", killed"))
                  (host-write-string ": reads")
                  (dotimes (c 4) (host-write-string " ") (host-write-hex (gfd-word x y c) 8))
                  (host-write-string ", grvrun's")
                  (dotimes (c 4)
                    (host-write-string " ")
                    (if (or dead (not (logbitp c mask))) (host-write-string "--------")
                        (host-write-hex (aref *gfd-frame* (+ isel::+gf-out+ (* 8 c) l)) 8)))
                  (host-write-string "; inputs")
                  (dotimes (c 4)
                    (host-write-string " ") (host-write-hex (aref *gfd-in* (+ (* 4 (+ (* y +gfd-w+) x)) c)) 8))
                  (host-newline))
                (setq bad (+ bad 1))))))))
    (host-write-string "grvfsdev: graph ") (host-write-udec g) (host-write-string " slot ") (host-write-udec slot)
    (host-write-string ", ") (host-write-udec killed) (host-write-string " killed")
    (when (> edges 0)
      (host-write-string ", ") (host-write-udec edges) (host-write-string " texel components at an edge not compared"))
    (when (> near 0)
      (host-write-string ", ") (host-write-udec near) (host-write-string " quotients within the reciprocal's bound"))
    (host-write-string ": ")
    (if (= bad 0) (host-write-string "every pixel grvrun's")
        (progn (host-write-udec bad) (host-write-string " pixels differ")))
    (host-newline)
    bad))

(define-entry main "main" ()
  (let ((k *gfd*) (fails 0))
    (declare (type u32 fails))
    (if (not (and (= (isa.adreno::kmd-open-kgsl k) 1) (= (isa.adreno::kmd-check-chip k) 1)
                  (= (isa.adreno::kmd-context k) 1) (= (isa.adreno::kmd-alloc k 16384) 0)
                  (= (isa.adreno::kmd-alloc k 73728) 1) (= (isa.adreno::kmd-alloc k 4096) 2)
                  (= (isa.adreno::kmd-alloc k (* +gfd-pitch+ +gfd-h+)) 3) (= (isa.adreno::kmd-alloc k 4096) 4)
                  (= (isa.adreno::kmd-alloc k 4096) 5)))
        (progn (host-write-string "grvfsdev: no device") (host-newline))
        (let* ((pm (aref (isa.adreno::kmd-map k) 1)) (vm (aref (isa.adreno::kmd-map k) 2))
               (vs-n (isa.adreno::drp-write pm 0 (isa.adreno::drp-vs))))
          (declare (type u32 pm vm vs-n))
          ;; one triangle over the whole target: (-1,-1) (3,-1) (-1,3)
          (gfd-vertex vm 0 -1.0 -1.0) (gfd-vertex vm 1 3.0 -1.0) (gfd-vertex vm 2 -1.0 3.0)
          (dotimes (i 2048) (setf (aref *gfd-banks* (+ 2048 i)) (gfs-bank-word i)))
          ;; the texture in bo 4 (64 bytes a row), units 0 and 1 its descriptors in bo 5's slots 0 and 1, their
          ;; samplers (nearest, repeat) in slots 8 and 9
          (let ((xm (aref (isa.adreno::kmd-map k) 4)) (dm (aref (isa.adreno::kmd-map k) 5)))
            (declare (type u32 xm dm))
            (dotimes (y 16)
              (dotimes (x 16)
                (isa.adreno::host-adreno-map-write32
                 xm (+ (* 64 y) (* 4 x))
                 (logior (gfd-texel-byte x y 0) (ash (gfd-texel-byte x y 1) 8) (ash (gfd-texel-byte x y 2) 16)
                         (ash (gfd-texel-byte x y 3) 24)))))
            (dotimes (u 2)
              (unless (and (= (isa.adreno::adreno-texture-descriptor dm (* 64 u) (aref (isa.adreno::kmd-iova k) 4) 16 16 64
                                                                isa.adreno::+adreno-tex-rgba8+ isa.adreno::+adreno-tex-xyzw+) 1)
                           (= (isa.adreno::adreno-sampler-descriptor dm (* 64 (+ 8 u)) 0 0 0) 1))
                (setq fails (+ fails 1)))))
          ;; the inputs first, then every other graph
          (dotimes (g +gfs-graphs+)
            (let ((gg (cond ((= g 0) +gfs-inputs+) ((<= g +gfs-inputs+) (- g 1)) (t g))))
              (declare (type u32 gg))
              (dotimes (slot (gfs-slots gg))
                (gfs-graph gg slot)
                (let ((n (isel::grvadreno-compile-fs)))
                  (declare (type u32 n))
                  (cond ((= n 0)
                         (host-write-string "grvfsdev: graph ") (host-write-udec gg) (host-write-string " refused, why ")
                         (host-write-udec isel::*grvadreno-why*) (host-newline)
                         (setq fails (+ fails 1)))
                        ((= (gfd-draw k n vs-n) 0)
                         (host-write-string "grvfsdev: graph ") (host-write-udec gg)
                         (host-write-string "'s draw did not run") (host-newline)
                         (setq fails (+ fails 1)))
                        ((= gg +gfs-inputs+)
                         (let ((far (gfd-inputs)))
                           (declare (type u32 far))
                           (host-write-string "grvfsdev: the inputs, ") (host-write-udec n)
                           (host-write-string " instructions: ")
                           (if (= far 0) (host-write-string "every pixel within 1/100 of the planes")
                               (progn (host-write-udec far) (host-write-string " components farther")
                                      (setq fails (+ fails 1))))
                           (host-newline)))
                        ((> (gfd-check gg slot) 0) (setq fails (+ fails 1))))))))
          (host-write-string (if (= fails 0) "grvfsdev: PASS" "grvfsdev: FAIL")) (host-newline)))))

#-ctil (main)
