;;;; grvvsdev.lisp - the vertex stage on a device: vsgraphs.lisp's programs run by the chip, against their vertices drawn ready made.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Not a ctest (no device here): built as grvfsdev is (src/isa/adreno/README.md, "grv on the Adreno") and run on the phone.
;;;; A mesh of 8 triangles over 9 vertices is drawn into a 64x64 RGBA32 uint target twice: with each vertex worked out here
;;;; by grvrun.lisp and passed through (the draw every other test and the presenter make), then with its inputs, the
;;;; constants and the program given to the chip's vertex stage. The fragment program writes a component of each of the
;;;; three varyings, the last the clip w, as the chip interpolates them: the two pictures must be the same, bit by bit.
;;;; Then the culling, by the winding that is seen, and the clip volume's near z. "grvvsdev: PASS" when all is right.

(in-package :present)

(defconstant +gvd-w+ 64)
(defconstant +gvd-pitch+ 1024 "16 bytes a pixel")
(defconstant +gvd-fs+ 4096 "the fragment program's first byte in bo 1")
(defconstant +gvd-vs+ 16384 "the vertex program's")
(defconstant +gvd-mark+ #xEEEEEEEE "the target before a draw")
(defconstant +gvd-count+ 24)
(defvar *gvd* (isa.adreno::make-kmd))
(declaim (type isa.adreno::kmd *gvd*) (type (simple-array u32 (8192)) *gvd-frame*) (type (simple-array u32 (4096)) *gvd-banks*)
         (type (simple-array u32 (16384)) *gvd-picture*) (type u32 *gvd-fs-n* *gvd-fs-regs* *gvd-fs-stack* *gvd-fails*))
(defvar *gvd-frame* (make-array 8192 :element-type 'u32 :initial-element 0))
(defvar *gvd-banks* (make-array 4096 :element-type 'u32 :initial-element 0))
(declaim (type (simple-array u32 (16)) *gvd-st*))
(defvar *gvd-st* (make-array 16 :element-type 'u32 :initial-element 0))
(defvar *gvd-picture* (make-array 16384 :element-type 'u32 :initial-element 0) "the picture of the vertices ready made")
(defparameter *gvd-fs-n* 0)
(defparameter *gvd-fs-regs* 0)
(defparameter *gvd-fs-stack* 0)
(defparameter *gvd-fails* 0)

(defun gvd-corner (i)
  "corner I's vertex: 8 triangles of a 3 x 3 grid, their windings alike"
  (declare (type u32 i))
  (let* ((q (floor i 6)) (v (+ (* 3 (floor q 2)) (mod q 2))))
    (declare (type u32 q v))
    (case (mod i 6) (0 v) (1 (+ v 1)) (2 (+ v 3)) (3 (+ v 1)) (4 (+ v 4)) (t (+ v 3)))))

(defun gvd-input (v k)
  "vertex V's input component K: a place in the grid, its z between; a colour"
  (declare (type u32 v k))
  (f32-bits (case k
              (0 (- (float (mod v 3) 1.0) 1.0))
              (1 (- (float (floor v 3) 1.0) 1.0))
              (2 (* 0.125 (float (mod (* 5 v) 7) 1.0)))
              (t (* 0.0625 (float (mod (+ (* 11 v) (* 3 k)) 16) 1.0))))))

(defun gvd-store (at n)
  "the N instructions of *AD-CODE* at byte AT of bo 1, 64 empty ones after them"
  (declare (type u32 at n))
  (let ((m (aref (isa.adreno::kmd-map *gvd*) 1)))
    (declare (type u32 m))
    (dotimes (i (+ n 64))
      (let ((w (if (< i n) (aref isel::*ad-code* i) 0)))
        (declare (type u64 w))
        (isa.adreno::host-adreno-map-write32 m (+ at (* 8 i)) (ldb (byte 32 0) w))
        (isa.adreno::host-adreno-map-write32 m (+ at (* 8 i) 4) (ldb (byte 32 32) w)))))
  nil)

(defun gvd-put (at w)
  "word W at byte AT of bo 2"
  (declare (type u32 at w))
  (isa.adreno::host-adreno-map-write32 (aref (isa.adreno::kmd-map *gvd*) 2) at w)
  nil)

(defun gvd-ready (g)
  "graph G's outputs of each corner by grvrun: the position and three varyings (slot 3, slot 1, the clip w) at 0 of bo 2;
   the corners' inputs, two vec4s each (0 and 3), at 8192"
  (declare (type u32 g))
  (gvs-graph g)
  (isel::grv-dead)
  (dotimes (block 3)
    (dotimes (l 8)
      (let ((v (gvd-corner (+ (* 8 block) l))))
        (declare (type u32 v))
        (dotimes (k 16) (setf (aref *gvd-frame* (+ isel::+gf-in+ (* 8 k) l)) (gvd-input v k)))))
    (setf (aref *gvd-frame* isel::+gf-ctl+) 255 (aref *gvd-frame* (+ isel::+gf-ctl+ 1)) 255
          (aref *gvd-frame* (+ isel::+gf-ctl+ 2)) 0)
    (isel::grvrun *gvd-frame* *gvd-banks*)
    (dotimes (l 8)
      (let* ((i (+ (* 8 block) l)) (v (gvd-corner i)))
        (declare (type u32 i v))
        (dotimes (c 4)
          (gvd-put (+ (* 64 i) (* 4 c)) (aref *gvd-frame* (+ isel::+gf-out+ (* 8 c) l)))
          (gvd-put (+ (* 64 i) 16 (* 4 c)) (aref *gvd-frame* (+ isel::+gf-out+ (* 8 (+ 12 c)) l)))
          (gvd-put (+ (* 64 i) 32 (* 4 c)) (aref *gvd-frame* (+ isel::+gf-out+ (* 8 (+ 4 c)) l)))
          (gvd-put (+ (* 64 i) 48 (* 4 c)) (aref *gvd-frame* (+ isel::+gf-out+ 24 l)))
          (gvd-put (+ 8192 (* 32 i) (* 4 c)) (gvd-input v c))
          (gvd-put (+ 8192 (* 32 i) 16 (* 4 c)) (gvd-input v (+ 12 c)))))))
  nil)

(defun gvd-draw (vbuf count vs vs-n)
  "COUNT vertices at VBUF of bo 2 by the vertex program at VS of bo 1, over the target written +GVD-MARK+ -> the pixels
   drawn, or #xFFFFFFFF when it did not run"
  (declare (type u32 vbuf count vs vs-n))
  (let* ((k *gvd*) (tm (aref (isa.adreno::kmd-map k) 3)) (iova (isa.adreno::kmd-iova k)) (scratch (+ (aref iova 0) 16320)) (n 0))
    (declare (type u32 tm n) (type u64 scratch))
    (dotimes (i 16384) (isa.adreno::host-adreno-map-write32 tm (* 4 i) +gvd-mark+))
    (let* ((at (adreno-present-init k scratch))
           (end (if (= at 0) 0
                    (isa.adreno::adreno-draw k at scratch (aref iova 3) +gvd-pitch+ +gvd-w+ +gvd-w+ (+ (aref iova 2) vbuf) count 3
                                             (+ (aref iova 1) vs) vs-n (+ (aref iova 1) +gvd-fs+) (+ *gvd-fs-n* 64)
                                             *gvd-fs-regs* *gvd-fs-stack* 0 isel::+ad-fs-out+ isa.adreno::*adr-no-consts* 0 1 0
                                             isa.adreno::*adr-no-st*))))
      (declare (type u32 at end))
      (unless (and (/= end 0) (= (isa.adreno::kmd-submit k 0 end) 1) (= (isa.adreno::kmd-wait k 2000) 1))
        (return-from gvd-draw #xFFFFFFFF)))
    (dotimes (i 4096 n)
      (unless (= (isa.adreno::host-adreno-map-read32 tm (* 16 i)) +gvd-mark+) (setq n (+ n 1))))))

(defun gvd-say (what n ok)
  "a line: WHAT and N; OK 0 counts as wrong"
  (declare (type string what) (type u32 n) (type u8 ok))
  (host-write-string "grvvsdev: ") (host-write-string what) (host-write-string " ")
  (if (= n #xFFFFFFFF) (host-write-string "did not run") (host-write-udec n))
  (when (= ok 0) (host-write-string ": WRONG") (setq *gvd-fails* (+ *gvd-fails* 1)))
  (host-newline)
  nil)

(defun gvd-unlike ()
  "the target's pixels that are not *GVD-PICTURE*'s"
  (let ((tm (aref (isa.adreno::kmd-map *gvd*) 3)) (bad 0))
    (declare (type u32 tm bad))
    (dotimes (i 4096 bad)
      (let ((d 0))
        (declare (type u32 d))
        (dotimes (c 4)
          (unless (= (isa.adreno::host-adreno-map-read32 tm (+ (* 16 i) (* 4 c))) (aref *gvd-picture* (+ (* 4 i) c))) (setq d 1)))
        (setq bad (+ bad d))))))

(defun gvd-graph (g)
  "graph G drawn both ways -> the pixels its picture has; its program and state are left on"
  (declare (type u32 g))
  (let ((vs isa.adreno::*adr-vs*) (tm (aref (isa.adreno::kmd-map *gvd*) 3)) (n 0) (drawn 0) (bad 0) (vn 0))
    (declare (type (simple-array u32 (16)) vs) (type u32 tm n drawn bad vn))
    (gvd-ready g)
    (dotimes (i 16) (setf (aref vs i) 0))
    (setq n (gvd-draw 0 +gvd-count+ 0 isa.adreno::+drp-instructions+))
    (gvd-say "vertices ready made, pixels drawn:" n (if (and (/= n #xFFFFFFFF) (> n 1000)) 1 0))
    (dotimes (i 16384) (setf (aref *gvd-picture* i) (isa.adreno::host-adreno-map-read32 tm (* 4 i))))
    ;; the program: slot 0 r0, slot 3 r1, slot 1 r2, the inputs 0 and 3 from r3 on
    (gvs-graph g)
    (dotimes (i 64) (setf (aref isel::*ad-outloc* i) isel::+ad-no-inloc+ (aref isel::*ad-inloc* i) isel::+ad-no-inloc+))
    (dotimes (c 4)
      (setf (aref isel::*ad-outloc* c) c (aref isel::*ad-outloc* (+ 12 c)) (+ 4 c) (aref isel::*ad-outloc* (+ 4 c)) (+ 8 c)
            (aref isel::*ad-inloc* c) (+ 12 c) (aref isel::*ad-inloc* (+ 12 c)) (+ 16 c)))
    (setq vn (isel::grvadreno-compile-vs 3))
    (gvd-say "the program's instructions:" vn (if (> vn 0) 1 0))
    (when (= vn 0) (return-from gvd-graph 0))
    (gvd-store +gvd-vs+ vn)
    (dotimes (i isel::*ad-cb-n*)
      (setf (aref isa.adreno::*adr-vs-consts* (+ isel::+ad-cb-base+ i)) (aref *gvd-banks* (logand (aref isel::*ad-cb-src* i) 2047))))
    (setf (aref vs isa.adreno::+adr-vs-on+) 1 (aref vs isa.adreno::+adr-vs-nin+) 2 (aref vs isa.adreno::+adr-vs-first+) 3
          (aref vs isa.adreno::+adr-vs-regs+) isel::*ad-footprint*
          (aref vs isa.adreno::+adr-vs-stack+) (if (= isel::*ad-stack* 0) 0 (+ isel::*ad-stack* 1))
          (aref vs isa.adreno::+adr-vs-nconsts+) (+ isel::+ad-cb-base+ isel::*ad-cb-n*) (aref vs isa.adreno::+adr-vs-w+) 3)
    (setq drawn (gvd-draw 8192 +gvd-count+ +gvd-vs+ 1024))
    (gvd-say "the chip's vertices, pixels drawn:" drawn (if (= drawn n) 1 0))
    (setq bad (gvd-unlike))
    (gvd-say "pixels unlike the picture of those ready made:" bad (if (= bad 0) 1 0))
    n))

(defun gvd-culled (cull)
  "the pixels the last graph's mesh has with +ADR-VS-CULL+ CULL"
  (declare (type u32 cull))
  (setf (aref isa.adreno::*adr-vs* isa.adreno::+adr-vs-cull+) cull)
  (gvd-draw 8192 +gvd-count+ +gvd-vs+ 1024))

(defun gvd-far (k)
  "one triangle over a target of 4096 x 16 whose corners lie 200000 pixels and more outside of it, varying 0's x the place in
   the target -> the pixels that are not drawn or have another place"
  (declare (type isa.adreno::kmd k))
  (let ((tm (aref (isa.adreno::kmd-map k) 3)) (iova (isa.adreno::kmd-iova k)) (scratch 0) (bad 0) (st *gvd-st*))
    (declare (type u32 tm bad) (type u64 scratch) (type (simple-array u32 (16)) st))
    (setq scratch (+ (aref iova 0) 16320))
    (dotimes (i 16) (setf (aref isa.adreno::*adr-vs* i) 0 (aref st i) 0))
    (dotimes (i 3)
      (let ((x (f32-bits (if (= i 1) 300.0 -100.0))) (y (f32-bits (if (= i 2) 300.0 -100.0))))
        (declare (type u32 x y))
        (dotimes (c 16) (gvd-put (+ (* 64 i) (* 4 c)) (case c (0 x) (1 y) (2 0) (4 x) (t #x3F800000))))))
    (dotimes (i 262144) (isa.adreno::host-adreno-map-write32 tm (* 4 i) +gvd-mark+))
    (setf (aref st isa.adreno::+adr-st-view+) 1
          (aref st isa.adreno::+adr-st-xoff+) (f32-bits 2048.0) (aref st isa.adreno::+adr-st-xscale+) (f32-bits 2048.0)
          (aref st isa.adreno::+adr-st-yoff+) (f32-bits 8.0) (aref st isa.adreno::+adr-st-yscale+) (f32-bits 8.0)
          (aref st isa.adreno::+adr-st-zscale+) (f32-bits 1.0) (aref st isa.adreno::+adr-st-sc-br+) (logior 4095 (ash 15 16)))
    (let* ((at (isa.adreno::adreno-present-init k scratch))
           (end (if (= at 0) 0
                    (isa.adreno::adreno-draw k at scratch (aref iova 3) 65536 4096 16 (aref iova 2) 3 3 (aref iova 1)
                                             isa.adreno::+drp-instructions+ (+ (aref iova 1) +gvd-fs+) (+ *gvd-fs-n* 64) *gvd-fs-regs*
                                             *gvd-fs-stack* 0 isel::+ad-fs-out+ isa.adreno::*adr-no-consts* 0 1 0 st))))
      (declare (type u32 at end))
      (unless (and (/= end 0) (= (isa.adreno::kmd-submit k 0 end) 1) (= (isa.adreno::kmd-wait k 2000) 1))
        (return-from gvd-far #xFFFFFFFF)))
    (dotimes (y 16 bad)
      (dotimes (x 4096)
        (let* ((w (isa.adreno::host-adreno-map-read32 tm (+ (* 65536 y) (* 16 x))))
               (d (if (= w +gvd-mark+) 9.0 (- (bits-f32 w) (- (/ (+ (float x 1.0) 0.5) 2048.0) 1.0)))))
          (declare (type u32 w) (type single-float d))
          (unless (< (abs d) 0.001) (setq bad (+ bad 1))))))))

(defun gvd-indexed ()
  "the last graph's mesh by an index buffer: each of its 16 vertices once, the last first, at 12288 of bo 2, its corners'
   indices at 13312 -> the pixels drawn"
  (let ((ix isa.adreno::*adr-index*) (a (+ (aref (isa.adreno::kmd-iova *gvd*) 2) 13312)) (n 0))
    (declare (type (simple-array u32 (4)) ix) (type u64 a) (type u32 n))
    (setf (aref isa.adreno::*adr-vs* isa.adreno::+adr-vs-cull+) 0)
    (dotimes (v 16)
      (dotimes (c 4)
        (gvd-put (+ 12288 (* 32 (- 15 v)) (* 4 c)) (gvd-input v c))
        (gvd-put (+ 12288 (* 32 (- 15 v)) 16 (* 4 c)) (gvd-input v (+ 12 c)))))
    (dotimes (i +gvd-count+) (gvd-put (+ 13312 (* 4 i)) (- 15 (gvd-corner i))))
    (setf (aref ix isa.adreno::+adr-ix-on+) 1 (aref ix isa.adreno::+adr-ix-lo+) (ldb (byte 32 0) a)
          (aref ix isa.adreno::+adr-ix-hi+) (ldb (byte 32 32) a) (aref ix isa.adreno::+adr-ix-vertices+) 16)
    (setq n (gvd-draw 12288 +gvd-count+ +gvd-vs+ 1024))
    (setf (aref ix isa.adreno::+adr-ix-on+) 0)
    n))

(define-entry main "main" ()
  (let ((k *gvd*) (n 0))
    (declare (type u32 n))
    (if (not (and (= (isa.adreno::kmd-open-kgsl k) 1) (= (isa.adreno::kmd-check-chip k) 1)
                  (= (isa.adreno::kmd-context k) 1) (= (isa.adreno::kmd-alloc k 16384) 0)
                  (= (isa.adreno::kmd-alloc k 131072) 1) (= (isa.adreno::kmd-alloc k 16384) 2)
                  (= (isa.adreno::kmd-alloc k 1048576) 3)))
        (progn (host-write-string "grvvsdev: no device") (host-newline))
        (let ((pm (aref (isa.adreno::kmd-map k) 1)))
          (declare (type u32 pm))
          (setq n (isa.adreno::drp-write pm 0 (isa.adreno::drp-vs)))
          (dotimes (i 2048) (setf (aref *gvd-banks* i) (gvs-bank-word i)))
          ;; the fragment program: varying 0's x, varying 1's y, the clip w, varying 0's w
          (isel::grv-reset)
          (let ((s (isel::grv "state0" :imm 0)))
            (declare (type u32 s))
            (dotimes (c 4) (setq s (isel::grv "output" s (isel::grv "input" :imm (case c (0 0) (1 5) (2 8) (t 3))) :imm c)))
            (isel::grv-root s))
          (setq *gvd-fs-n* (isel::grvadreno-compile-fs) *gvd-fs-regs* isel::*ad-footprint* *gvd-fs-stack* (max 2 (+ isel::*ad-stack* 1)))
          (gvd-store +gvd-fs+ *gvd-fs-n*)
          (gvd-graph 0)
          (setq n (gvd-graph 1))
          ;; graph 1's mesh again, one winding all over: seen with y down, its corners go round clockwise in the window
          (let ((both (gvd-culled 3)) (front (gvd-culled 1)) (back (gvd-culled 2)) (front-cw (gvd-culled 5)) (back-cw (gvd-culled 6)))
            (declare (type u32 both front back front-cw back-cw))
            (gvd-say "both faces culled, pixels drawn:" both (if (= both 0) 1 0))
            (gvd-say "front faces culled, a counterclockwise front:" front (if (or (= front 0) (= front n)) 1 0))
            (gvd-say "back faces culled, a counterclockwise front:" back (if (= (+ back front) n) 1 0))
            (gvd-say "front faces culled, a clockwise front:" front-cw (if (= front-cw back) 1 0))
            (gvd-say "back faces culled, a clockwise front:" back-cw (if (= back-cw front) 1 0)))
          (let ((drawn (gvd-indexed)) (bad (gvd-unlike)))
            (declare (type u32 drawn bad))
            (gvd-say "its vertices once each and an index buffer, pixels drawn:" drawn (if (= drawn n) 1 0))
            (gvd-say "pixels unlike the same picture:" bad (if (= bad 0) 1 0)))
          (let ((bad (gvd-far k)))
            (declare (type u32 bad))
            (gvd-say "a triangle that reaches far past a wide target, pixels wrong of 65536:" bad (if (= bad 0) 1 0)))
          (host-write-string (if (= *gvd-fails* 0) "grvvsdev: PASS" "grvvsdev: FAIL")) (host-newline)))))

#-ctil (main)
