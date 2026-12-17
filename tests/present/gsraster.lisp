;; the GS's primitives drawn on the device (src/present/gsvk.lisp, GSVK-DRAW) against the reference's
;; (src/isa/gs/draw.lisp): local memory filled with random words, then rounds of random primitives (points,
;; lines, triangles, sprites; flat and Gouraud, UV and STQ textures of every format with CLUT loads, both
;; filters and the four wrap modes, fog, the alpha and depth tests with every AFAIL, DATE, blending with
;; PABE, dithering, COLCLAMP, FBA, FBMSK, SCANMSK, into 32-, 24- and 16-bit frames with each depth format),
;; each drawn by both, through GS register writes. At each checkpoint the device's memory is read back and
;; compared word for word: the build's semantics are HLE's (floats on the device; docs/gfx.md), so a
;; differing word is near (a float step apart, GSVK-NEAR-P) or far; at most a few may be far, and the
;; device then starts again from the reference's memory. Primitives the device declines are drawn by the
;; reference alone and uploaded; a sprite or a triangle whose pages meet only between its bands of rows (a
;; frame running into the depth buffer's pages, a texture that is the frame buffer, a triangle copying rows it
;; drew itself) is drawn by the device band after band; the near words' rule is checked by itself. Lowered
;; with the unix and vulkan resolutes and run on the real device (gpu.cmake); prints SKIP without one or
;; without shaderInt64 and shaderFloat64.

(defpackage :present-gsraster-test
  (:use :cl :core :isa.gs :present :gsvk))

(in-package :present-gsraster-test)

(declaim (type gsm *g*) (type u32 *seed*) (type (simple-array (unsigned-byte 8) (512)) *newer*)
         (type u64 *words* *near* *far*))
(defvar *g* (make-gsm))
(defparameter *seed* #x3C6EF372)
(defvar *newer* (make-array 512 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *words* 0)
(defparameter *near* 0)
(defparameter *far* 0)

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

;;; ---- a random state and primitive -----------------------------------------------------------------------

(defun fbits (lo hi)
  "a float from LO to HI as its bits, about a thousandth apart"
  (declare (type u32 lo hi))
  (f32-bits (+ (float lo 1.0) (/ (float (rnd (* 1000 (- hi lo))) 1.0) 1000.0))))

(defun state ()
  "random registers of context 1"
  (let ((fpsm (case (rnd 4) (0 #x00) (1 #x01) (2 #x02) (t #x0A)))
        (tpsm (case (rnd 9) (0 #x00) (1 #x01) (2 #x02) (3 #x0A) (4 #x13) (5 #x14) (6 #x1B) (7 #x24) (t #x2C))))
    (gs-write *g* #x1A 1)
    ;; FRAME at block 0 or 2048 (pages 0 or 64), 640 wide; ZBUF at 4096 (page 128); the textures from 8192 on
    (gs-write *g* #x4C (logior (* 64 (rnd 2)) (ash 10 16) (ash fpsm 24) (ash (if (= (rnd 6) 0) (rnd32) 0) 32)))
    (gs-write *g* #x4E (logior 128 (ash (case (rnd 4) (0 0) (1 1) (2 2) (t 10)) 24) (ash (if (= (rnd 4) 0) 1 0) 32)))
    (gs-write *g* #x47 (logior (rnd 2) (ash (rnd 8) 1) (ash (rnd 256) 4) (ash (rnd 4) 12) (ash (if (= (rnd 4) 0) 1 0) 14)
                               (ash (rnd 2) 15) (ash (rnd 2) 16) (ash (rnd 4) 17)))
    (gs-write *g* #x42 (logior (rnd 3) (ash (rnd 3) 2) (ash (rnd 3) 4) (ash (rnd 3) 6) (ash (rnd 256) 32)))
    ;; one texture in four is a frame buffer's memory (the other frame, or this one): pages a sprite may write
    (gs-write *g* #x06 (logior (if (= (rnd 4) 0) (* 2048 (rnd 2)) (+ 8192 (* 32 (rnd 64)))) (ash (+ 1 (rnd 4)) 14)
                               (ash tpsm 20) (ash (+ 3 (rnd 4)) 26)
                               (ash (+ 3 (rnd 4)) 30) (ash (rnd 2) 34) (ash (rnd 4) 35) (ash (+ 12288 (* 32 (rnd 32))) 37)
                               (ash (if (= (rnd 2) 0) 0 2) 51) (ash (rnd 32) 56) (ash 1 61)))
    (gs-write *g* #x14 (ash (rnd 2) 5))
    (gs-write *g* #x08 (logior (rnd 4) (ash (rnd 4) 2) (ash (rnd 64) 4) (ash (rnd 64) 14) (ash (rnd 64) 24) (ash (rnd 64) 34)))
    (gs-write *g* #x40 (logior (rnd 64) (ash (+ 400 (rnd 239)) 16) (ash (rnd 64) 32) (ash (+ 300 (rnd 147)) 48)))
    (gs-write *g* #x18 (logior (ash 2048 4) (ash (ash 2048 4) 32)))
    (gs-write *g* #x3B (logior (rnd 256) (ash (rnd 2) 15) (ash (rnd 256) 32)))
    (gs-write *g* #x3D (rnd #x1000000))
    (gs-write *g* #x4A (if (= (rnd 5) 0) 1 0))
    (gs-write *g* #x45 (rnd 2))
    (gs-write *g* #x44 (logior (ash (rnd32) 32) (rnd32)))
    (gs-write *g* #x46 (if (= (rnd 4) 0) 0 1))
    (gs-write *g* #x49 (if (= (rnd 4) 0) 1 0))
    (gs-write *g* #x22 (if (= (rnd 6) 0) (+ 2 (rnd 2)) 0))))

(defun vertex (x y)
  "a vertex at pixel (X, Y) and a sixteenth, of random colour, depth, fog, UV and STQ"
  (declare (type u32 x y))
  (gs-write *g* #x01 (logior (rnd32) (ash (fbits 1 4) 32)))
  (gs-write *g* #x02 (logior (fbits 0 2) (ash (fbits 0 2) 32)))
  (gs-write *g* #x03 (logior (rnd #x1000) (ash (rnd #x1000) 16)))
  (gs-write *g* #x0A (ash (rnd 256) 56))
  (gs-write *g* #x05 (logior (+ (* 16 (+ 2048 x)) (rnd 16)) (ash (+ (* 16 (+ 2048 y)) (rnd 16)) 16) (ash (rnd32) 32))))

(defun primitive ()
  (let* ((kind (case (rnd 8) (0 0) (1 1) ((2 3 4) 3) (t 6)))
         (prim (logior kind (ash (rnd 2) 3) (ash (rnd 2) 4) (ash (rnd 2) 5) (ash (rnd 2) 6) (ash (rnd 2) 8)))
         (x (rnd 560)) (y (rnd 400)))
    (gs-write *g* #x00 prim)
    (dotimes (i (case kind (0 1) ((1 6) 2) (t 3)))
      (vertex (+ x (rnd 80)) (+ y (rnd 80))))))

(defun spill-sprites ()
  "two sprites of a game's full screen two rows past a 448-row frame buffer: the first runs into the depth
   buffer's pages (written), the second samples the frame buffer below it (a previous frame) while its 16-bit
   frame's last rows land on those pages"
  (gs-write *g* #x1A 1) (gs-write *g* #x18 (logior (ash 2048 4) (ash (ash 2048 4) 32)))
  (gs-write *g* #x40 (logior 0 (ash 639 16) (ash 0 32) (ash 449 48)))
  (gs-write *g* #x42 0) (gs-write *g* #x45 0) (gs-write *g* #x4A 0) (gs-write *g* #x22 0) (gs-write *g* #x49 0)
  ;; FRAME PSMCT32 at block 0, 640 wide; ZBUF PSMZ24 at block 4480 (page 140: right after 448 rows); TEST ZTE, ALWAYS
  (gs-write *g* #x4C (logior 0 (ash 10 16) (ash #x00 24)))
  (gs-write *g* #x4E (logior 140 (ash 1 24)))
  (gs-write *g* #x47 (logior (ash 1 16) (ash 1 17)))
  (gs-write *g* #x00 6)
  (gs-write *g* #x01 (rnd32))
  (gs-write *g* #x05 (logior (* 16 2048) (ash (* 16 2048) 16) (ash (rnd32) 32)))
  (gs-write *g* #x05 (logior (* 16 (+ 2048 640)) (ash (* 16 (+ 2048 450)) 16) (ash (rnd32) 32)))
  ;; FRAME PSMCT16S at block 0; the texture PSMCT24 at block 2240 (page 70), 1024 x 512, UV one to one, clamped
  (gs-write *g* #x4C (logior 0 (ash 10 16) (ash #x0A 24)))
  (gs-write *g* #x47 0)
  (gs-write *g* #x06 (logior 2240 (ash 10 14) (ash #x01 20) (ash 10 26) (ash 9 30) (ash 1 34) (ash 1 35)))
  (gs-write *g* #x14 0) (gs-write *g* #x08 (logior 1 (ash 1 2)))
  (gs-write *g* #x00 (logior 6 (ash 1 4) (ash 1 8)))
  (gs-write *g* #x01 (rnd32))
  (gs-write *g* #x03 0)
  (gs-write *g* #x05 (logior (* 16 2048) (ash (* 16 2048) 16)))
  (gs-write *g* #x03 (logior (* 16 640) (ash (* 16 450) 16)))
  (gs-write *g* #x05 (logior (* 16 (+ 2048 640)) (ash (* 16 (+ 2048 450)) 16))))

(defun feedback-vertex (x y u v)
  (gs-write *g* #x03 (logior u (ash v 16)))
  (gs-write *g* #x05 (logior (* 16 (+ 2048 x)) (ash (* 16 (+ 2048 y)) 16))))

(defun feedback-triangles ()
  "two triangles that sample the frame buffer they draw: the first from 64 pixels to the right in the same
   rows (left to the reference), the second copies each row from 48 rows above, rows it may have drawn itself
   (drawn in bands of page rows, as the reference walks its rows)"
  (gs-write *g* #x1A 1) (gs-write *g* #x18 (logior (ash 2048 4) (ash (ash 2048 4) 32)))
  (gs-write *g* #x40 (logior 0 (ash 639 16) (ash 0 32) (ash 447 48)))
  (gs-write *g* #x42 0) (gs-write *g* #x45 0) (gs-write *g* #x4A 0) (gs-write *g* #x22 0) (gs-write *g* #x49 0)
  ;; FRAME PSMCT32 at block 0, 640 wide; ZBUF not written; TEST ZTE, ALWAYS; the texture the frame itself,
  ;; 1024 x 512, decal, clamped, nearest
  (gs-write *g* #x4C (logior 0 (ash 10 16) (ash #x00 24)))
  (gs-write *g* #x4E (logior 140 (ash 1 24) (ash 1 32)))
  (gs-write *g* #x47 (logior (ash 1 16) (ash 1 17)))
  (gs-write *g* #x06 (logior 0 (ash 10 14) (ash #x00 20) (ash 10 26) (ash 9 30) (ash 1 34) (ash 1 35)))
  (gs-write *g* #x14 0) (gs-write *g* #x08 (logior 1 (ash 1 2)))
  (gs-write *g* #x00 (logior 3 (ash 1 4) (ash 1 8)))
  (gs-write *g* #x01 #x80808080)
  ;; UV at texel centres, so no quotient lands on a texel's edge; the reference's draw of the second goes
  ;; first, so what the device draws of the first is what the check sees
  (feedback-vertex 20 100 (+ (* 16 (+ 20 64)) 8) (+ (* 16 100) 8))
  (feedback-vertex 500 130 (+ (* 16 (+ 500 64)) 8) (+ (* 16 130) 8))
  (feedback-vertex 300 400 (+ (* 16 (+ 300 64)) 8) (+ (* 16 400) 8))
  (feedback-vertex 20 100 (+ (* 16 20) 8) (+ (* 16 (- 100 48)) 8))
  (feedback-vertex 600 130 (+ (* 16 600) 8) (+ (* 16 (- 130 48)) 8))
  (feedback-vertex 300 400 (+ (* 16 300) 8) (+ (* 16 (- 400 48)) 8)))

(defun st-past-range ()
  "a sprite, a triangle and a line of ST coordinates of all exponent bits (numbers past the host's range on
   the PS2): drawn the same by both, nothing stopped"
  (gs-write *g* #x1A 1) (gs-write *g* #x18 (logior (ash 2048 4) (ash (ash 2048 4) 32)))
  (gs-write *g* #x40 (logior 0 (ash 639 16) (ash 0 32) (ash 447 48)))
  (gs-write *g* #x42 0) (gs-write *g* #x45 0) (gs-write *g* #x4A 0) (gs-write *g* #x22 0) (gs-write *g* #x49 0)
  (gs-write *g* #x4C (logior 0 (ash 10 16) (ash #x00 24)))
  (gs-write *g* #x4E (logior 140 (ash 1 24) (ash 1 32)))
  (gs-write *g* #x47 (logior (ash 1 16) (ash 1 17)))
  ;; the texture PSMCT32 at block 12000 (page 375), 256 x 256, modulated, clamped, nearest
  (gs-write *g* #x06 (logior 12000 (ash 4 14) (ash #x00 20) (ash 8 26) (ash 8 30) (ash 1 34)))
  (gs-write *g* #x14 0) (gs-write *g* #x08 (logior 1 (ash 1 2)))
  (dotimes (k 3)
    (gs-write *g* #x00 (logior (case k (0 6) (1 3) (t 1)) (ash 1 4)))
    (dotimes (i (if (= k 1) 3 2))
      (gs-write *g* #x02 (logior (if (= i 1) #x7F800000 #x7FC00000) (ash (if (= i 0) #x7F800000 #xFF800000) 32)))
      ;; Q 1: a Q past range divides through RADV's reciprocal, which a denormal's flush takes to 0 (gs_gs has one)
      (gs-write *g* #x01 (logior #x80808080 (ash #x3F800000 32)))
      (gs-write *g* #x05 (logior (* 16 (+ 2048 (* 100 k) (* 40 i))) (ash (* 16 (+ 2048 300 (* 30 (logand i 1)))) 16))))))

;;; ---- the check -----------------------------------------------------------------------------------------

(defun near-case (kind dev ref)
  (declare (type u32 kind dev ref))
  (host-write-string "  kind ") (host-write-udec kind) (host-write-string " ") (host-write-hex dev 8)
  (host-write-string " against ") (host-write-hex ref 8)
  (host-write-string (if (gsvk-near-kind-p kind dev ref) ": near" ": far")) (host-newline))

(defun near-rule ()
  "the check's near words by the page's kind: each a step inside the rule and one past it"
  (host-write-string "near words:") (host-newline)
  (near-case 0 #x80FF0102 #x82FD0300)          ; each byte within 2
  (near-case 0 #x80FF0102 #x80FF0105)          ; one byte 3 apart
  (near-case 1 #x9CA39882 #x98829CA3)          ; 16-bit: each 5-bit channel 1 apart, both halves
  (near-case 1 #x98A29882 #xA0A39CA3)          ; a blue channel 2 apart (the bytes are within 8)
  (near-case 1 #x00008000 #x00000000)          ; the alpha bit alone
  (near-case 2 #x00FFFFFF #x01000000)          ; a depth 1 apart across a byte
  (near-case 2 #x00010000 #x00010002)          ; 2 apart
  (near-case 3 #x0001FFFF #x0002FFFE)          ; 16-bit depths: each half within 1
  (near-case 3 #x00030000 #x00010000))         ; the upper half 2 apart

(defun check (k)
  "the device's memory against the reference's: the near and far words; then the device starts again from
   the reference's"
  (declare (type u32 k))
  (sync)
  (gsvk-read 0 512)
  (let ((near 0) (far 0) (m (gsm-mem *g*)))
    (declare (type u32 near far))
    (dotimes (i 1048576)
      (let ((d (gsvk-word i)) (r (aref m i)))
        (unless (= d r)
          (if (gsvk-near-p i d r) (setq near (+ near 1)) (setq far (+ far 1))))))
    (setq *near* (+ *near* near) *far* (+ *far* far))
    (dotimes (p 512) (setf (aref *newer* p) 1))
    (host-write-string "check ") (host-write-udec k)
    ;; RADV's divisions move a line's step or a texel pick one over now and then (2 far words in check 4 on
    ;; 2026-12-05: a textured line a pixel apart); lavapipe's IEEE floats give none
    (if (<= far 16)
        (host-write-string ": within the HLE bounds")
        (progn (host-write-string ": ") (host-write-udec near) (host-write-string " near, ")
               (host-write-udec far) (host-write-string " far words")))
    (host-newline)
    far))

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
     (check 0)
     (dotimes (round 6)
       (dotimes (i 200)
         (when (= (rnd 8) 0) (state))
         (primitive))
       (spill-sprites)
       (feedback-triangles)
       (st-past-range)
       (check (+ round 1)))
     ;; the counts of words apart are the driver's (lavapipe's IEEE floats gave none, RADV's 2 far on
     ;; 2026-12-05), so only a check past the bound says them
     (near-rule)
     (host-write-string "drawn there ") (host-write-udec (gsvk-drawn)) (host-write-string ", in bands ")
     (host-write-udec (gsvk-bands)) (host-write-string ", declined ") (host-write-udec (gsvk-declined)) (host-newline)
     (present-close))))
