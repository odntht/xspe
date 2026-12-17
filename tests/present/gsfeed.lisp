;;;; gsfeed.lisp - primitives that sample pages they write, drawn on the device in the reference's order
;; SPDX-License-Identifier: GPL-3.0-or-later
;;
;; GSVK-DRAW (src/present/gsvk.lisp) against the reference (src/isa/gs/draw.lisp), through GS register writes,
;; for primitives whose texture lies on pages they write. The reference draws a primitive's pixels row by
;; row, each reading its texels before it writes. The device draws them in parallel, so it draws such a
;; primitive only where that order gives what the parallel invocations give:
;;   - the bits the texture reads are none the primitive writes (PSMT8H of a frame whose alpha FBMSK keeps):
;;     the texels as they are;
;;   - the texture is the frame's own buffer and no pixel reads a texel a pixel before it wrote (it reads its
;;     own, one to its right or below, or none the primitive writes): the texels from a copy of the sampled
;;     pages made before it, the value each read finds in the reference.
;; Local memory is filled with random words, then:
;;   A. a sprite 34 x 114 of PSMCT32 at block 11616, 320 wide, scaled from the texels 15 to 47 and 10 to 114
;;      of its own buffer (to its right and below), the depth written to a PSMZ24 buffer; then the same
;;      bilinear;
;;   B. a sprite 34 x 448 of PSMCT32 at block 256, 512 wide, alpha kept by FBMSK, its PSMT8H texture its own
;;      alpha through a CLUT; then the same with alpha written and texels one to one (each pixel its own);
;;   C. two triangles of the frame's own buffer: one copies from 64 pixels to its right (a copy), one from 48
;;      rows above (rows it drew: band after band, as before); a sprite copying from 5 pixels to its left
;;      (pixels it drew in the same rows: still the reference's);
;;   D. 200 random sprites of the frame's own buffer, texels one to one at their centres, moved by -8 to 8
;;      pixels each way, with random blending and tests.
;; After each, the device's memory is read back and compared with the reference's word for word (texels at
;; their centres: no float step moves a value). Lowered with the unix and vulkan resolutes and run on the real
;; device (gpu.cmake); prints SKIP without one or without shaderInt64 and shaderFloat64.

(defpackage :present-gsfeed-test
  (:use :cl :core :isa.gs :present :gsvk))

(in-package :present-gsfeed-test)

(declaim (type gsm *g*) (type u32 *seed*) (type (simple-array (unsigned-byte 8) (512)) *newer*))
(defvar *g* (make-gsm))
(defparameter *seed* #x68E31DA4)
(defvar *newer* (make-array 512 :element-type '(unsigned-byte 8) :initial-element 0))

(defun rnd (n)
  (declare (type u32 n))
  (setq *seed* (wrap 32 (+ (* *seed* 1664525) 1013904223)))
  (if (= n 0) 0 (mod (ash *seed* -8) n)))

(defun rnd32 () (logior (ash (rnd 65536) 16) (rnd 65536)))

;;; ---- the hooks: both draw; what only the reference draws goes up -------------------------------------

(defun gs-written (g bp bw psm x0 y0 x1 y1)
  (declare (type gsm g) (type u32 bp bw x0 y0 x1 y1) (type u8 psm) (ignorable g))
  (gsvk-pages-of *newer* bp bw psm x0 y0 x1 y1 1)
  nil)

(defun gs-transfer-begun (g)
  (declare (type gsm g))
  (let ((bb (aref (gsm-reg g) #x50)) (pos (aref (gsm-reg g) #x51)) (reg (aref (gsm-reg g) #x52)))
    (unless (= (gsvk-xfer-begin bb pos reg) 0)
      (gs-written g (gsf bb 32 14) (gsf bb 48 6) (gsf bb 56 6) 0 0 2047 2047)))
  nil)

(defun gs-transfer-word (g value)
  (declare (type gsm g) (type u64 value) (ignorable g))
  (gsvk-xfer-word value)
  nil)

(defun sync ()
  (let ((p 0))
    (declare (type u32 p))
    (loop while (< p 512) do
      (if (= (aref *newer* p) 0)
          (setq p (+ p 1))
          (let ((q p))
            (declare (type u32 q))
            (loop while (and (< q 512) (= (aref *newer* q) 1)) do (setf (aref *newer* q) 0) (setq q (+ q 1)))
            (gsvk-upload-pages *g* p (- q p))
            (setq p q)))))
  nil)

(defun gs-drawn-elsewhere (g)
  (declare (type gsm g))
  (sync)
  (if (= (gsvk-draw g) 1) 2 0))

(defun gs-clut-loaded-elsewhere (g csm bp bw psm x y four base)
  (declare (type gsm g) (type u32 bp bw x y base) (type u8 csm psm four) (ignorable g))
  (sync)
  (gsvk-clut-load csm bp bw psm x y four base)
  2)

;;; ---- the primitives ---------------------------------------------------------------------------------

(defun plain ()
  "context 1, 640 x 448, no blending, tests or masks"
  (gs-write *g* #x1A 1) (gs-write *g* #x18 (logior (ash 2048 4) (ash (ash 2048 4) 32)))
  (gs-write *g* #x40 (logior 0 (ash 639 16) (ash 0 32) (ash 447 48)))
  (gs-write *g* #x42 0) (gs-write *g* #x45 0) (gs-write *g* #x46 1) (gs-write *g* #x4A 0) (gs-write *g* #x22 0)
  (gs-write *g* #x49 0) (gs-write *g* #x47 0) (gs-write *g* #x4E (logior 210 (ash 1 24) (ash 1 32))))

(defun texture (tbp tbw psm mmag)
  "TEX0: the texture at block TBP, TBW wide, of PSM, 1024 x 512, decal, alpha from it; clamped; MMAG"
  (declare (type u32 tbp tbw psm mmag))
  (gs-write *g* #x06 (logior tbp (ash tbw 14) (ash psm 20) (ash 10 26) (ash 9 30) (ash 1 34) (ash 1 35)))
  (gs-write *g* #x14 (ash mmag 5)) (gs-write *g* #x08 (logior 1 (ash 1 2))))

(defun xyz (x y z)
  (declare (type u32 x y z))
  (gs-write *g* #x05 (logior (* 16 (+ 2048 x)) (ash (* 16 (+ 2048 y)) 16) (ash z 32))))

(defun uv-sprite (x0 y0 x1 y1 u0 v0 u1 v1)
  "a textured sprite of pixels X0..X1, Y0..Y1 (ends excluded), its UV (sixteenths) U0 V0 to U1 V1"
  (declare (type u32 x0 y0 x1 y1 u0 v0 u1 v1))
  (gs-write *g* #x00 (logior 6 (ash 1 4) (ash 1 8)))
  (gs-write *g* #x01 (logior #x80808080 (ash #x3F800000 32)))
  (gs-write *g* #x03 (logior u0 (ash v0 16))) (xyz x0 y0 (rnd32))
  (gs-write *g* #x03 (logior u1 (ash v1 16))) (xyz x1 y1 (rnd32)))

(defun scaled ()
  "A: the sprite scaled from texels to its right and below, nearest then bilinear"
  (plain)
  (gs-write *g* #x4C (logior 363 (ash 5 16) (ash #x00 24)))
  (gs-write *g* #x47 (logior (ash 1 16) (ash 1 17))) (gs-write *g* #x4E (logior 210 (ash 1 24)))
  (texture 11616 5 #x00 0)
  (uv-sprite 0 0 34 114 (+ 8 (* 16 15)) (+ 8 (* 16 10)) (+ 8 (* 16 47)) (+ 8 (* 16 114)))
  (texture 11616 5 #x00 1)
  (uv-sprite 0 0 34 114 (+ 8 (* 16 15)) (+ 8 (* 16 10)) (+ 8 (* 16 47)) (+ 8 (* 16 114))))

(defun alpha-index ()
  "B: the PSMT8H texture of the frame's own alpha through a CLUT (block 14000), alpha kept; then written"
  (plain)
  (gs-write *g* #x4C (logior 8 (ash 8 16) (ash #x00 24) (ash #xFF000000 32)))
  (gs-write *g* #x06 (logior 256 (ash 8 14) (ash #x1B 20) (ash 10 26) (ash 9 30) (ash 1 34) (ash 1 35)
                             (ash 14000 37) (ash 1 61)))
  (gs-write *g* #x14 0) (gs-write *g* #x08 (logior 1 (ash 1 2)))
  (uv-sprite 0 0 34 448 8 8 (+ 8 (* 16 34)) (+ 8 (* 16 448)))
  (gs-write *g* #x4C (logior 8 (ash 8 16) (ash #x00 24)))
  (uv-sprite 0 0 34 448 8 8 (+ 8 (* 16 34)) (+ 8 (* 16 448))))

(defun tri-vertex (x y u v)
  (declare (type u32 x y u v))
  (gs-write *g* #x03 (logior u (ash v 16)))
  (xyz x y #x1000))

(defun copies ()
  "C: a triangle from 64 pixels to its right, one from 48 rows above, a sprite from 5 pixels to its left"
  (plain)
  (gs-write *g* #x4C (logior 0 (ash 10 16) (ash #x00 24)))
  (texture 0 10 #x00 0)
  (gs-write *g* #x00 (logior 3 (ash 1 4) (ash 1 8)))
  (gs-write *g* #x01 (logior #x80808080 (ash #x3F800000 32)))
  (tri-vertex 20 100 (+ (* 16 (+ 20 64)) 8) (+ (* 16 100) 8))
  (tri-vertex 500 130 (+ (* 16 (+ 500 64)) 8) (+ (* 16 130) 8))
  (tri-vertex 300 400 (+ (* 16 (+ 300 64)) 8) (+ (* 16 400) 8))
  (tri-vertex 20 100 (+ (* 16 20) 8) (+ (* 16 (- 100 48)) 8))
  (tri-vertex 600 130 (+ (* 16 600) 8) (+ (* 16 (- 130 48)) 8))
  (tri-vertex 300 400 (+ (* 16 300) 8) (+ (* 16 (- 400 48)) 8))
  (uv-sprite 100 20 300 60 (+ 8 (* 16 95)) (+ 8 (* 16 20)) (+ 8 (* 16 295)) (+ 8 (* 16 60))))

(defun random-copy ()
  "D: a sprite of the frame's own buffer, texels one to one at their centres moved by -8 to 8 each way, with
   random blending and alpha test"
  (let* ((x (+ 8 (rnd 560))) (y (+ 8 (rnd 380))) (w (+ 1 (rnd 60))) (h (+ 1 (rnd 50)))
         (u (- (+ x (rnd 17)) 8)) (v (- (+ y (rnd 17)) 8)))
    (declare (type u32 x y w h u v))
    (gs-write *g* #x42 (logior (rnd 3) (ash (rnd 3) 2) (ash (rnd 3) 4) (ash (rnd 3) 6) (ash (rnd 256) 32)))
    (gs-write *g* #x47 (logior (rnd 2) (ash (rnd 8) 1) (ash (rnd 256) 4) (ash (rnd 3) 12)))
    (gs-write *g* #x00 (logior 6 (ash 1 4) (ash (rnd 2) 6) (ash 1 8)))
    (gs-write *g* #x01 (logior (rnd32) (ash #x3F800000 32)))
    (gs-write *g* #x03 (logior (+ 8 (* 16 u)) (ash (+ 8 (* 16 v)) 16))) (xyz x y 0)
    (gs-write *g* #x03 (logior (+ 8 (* 16 (+ u w))) (ash (+ 8 (* 16 (+ v h))) 16))) (xyz (+ x w) (+ y h) 0)))

;;; ---- the check -----------------------------------------------------------------------------------------

(defun check (what)
  "the device's memory against the reference's: the words apart, said after WHAT"
  (sync)
  (gsvk-flush)
  (gsvk-read 0 512)
  (let ((apart 0) (m (gsm-mem *g*)))
    (declare (type u32 apart))
    (dotimes (i 1048576)
      (unless (= (gsvk-word i) (aref m i)) (setq apart (+ apart 1))))
    (host-write-string what) (host-write-string ": words apart from the reference's ") (host-write-udec apart)
    (host-write-string "; drawn there ") (host-write-udec (gsvk-drawn)) (host-write-string ", from a copy ")
    (host-write-udec (gsvk-copied)) (host-write-string ", in bands ") (host-write-udec (gsvk-bands))
    (host-write-string ", declined ") (host-write-udec (gsvk-declined))
    (host-newline))
  nil)

(define-entry main "main" ()
  (cond
    ((/= (present-open 64 32 2) 0)
     (host-write-string "SKIP: no Vulkan device") (host-newline))
    ((or (= (host-vkp-shader-int64) 0) (= (host-vkp-shader-float64) 0))
     (host-write-string "SKIP: the device has no shaderInt64 or no shaderFloat64") (host-newline)
     (present-close))
    ((/= (gsvk-open) 0)
     (host-write-string "the GS's memory on the device was not opened") (host-newline)
     (present-close))
    (t
     (gs-reset *g*)
     ;; random local memory, through one transfer of all of it
     (gs-write *g* #x50 (logior (ash 0 32) (ash 16 48) (ash 0 56)))
     (gs-write *g* #x51 0)
     (gs-write *g* #x52 (logior 1024 (ash 1024 32)))
     (gs-write *g* #x53 0)
     (dotimes (i 524288) (gs-hwreg *g* (logior (ash (rnd32) 32) (rnd32))))
     (sync)
     (scaled)
     (check "A")
     (alpha-index)
     (check "B")
     (copies)
     (check "C")
     (plain)
     (gs-write *g* #x4C (logior 0 (ash 10 16) (ash #x00 24)))
     (texture 0 10 #x00 0)
     (dotimes (i 200) (random-copy))
     (check "D")
     (present-close))))
