;;;; gsbatch.lisp - the GS's primitives queued and drawn in batches on the device, each pixel's order kept
;; SPDX-License-Identifier: GPL-3.0-or-later
;;
;; Primitives drawn on the device (src/present/gsvk.lisp, GSVK-DRAW, QUEUE, GSVK-FLUSH) and by the reference
;; (src/isa/gs/draw.lisp), through GS register writes. Local memory is filled with random words, then:
;;   A. 300 flat triangles and sprites, overlapping at random over a PSMCT32 frame 640 wide (pages 0 to 139)
;;      with a PSMZ24 depth buffer (pages 140 to 279), the depth test GEQUAL with each primitive's own depth,
;;      depth written, and blending (Cs - Cd) * As + Cd with random alphas;
;;   B. 300 more into a PSMCT16 frame (pages 300 to 369, two pixels a word) with a PSMZ16 depth buffer
;;      (pages 380 to 449), dithered;
;;   C. 100 points into the 16-bit frame;
;;   D. a sprite into the 16-bit frame that samples the 32-bit one (pages A wrote: the batch is drawn
;;      first), texels one to one at their centres;
;;   E. 100 more primitives as A (pages D sampled: the batch is drawn first again).
;; Each pixel gets its primitives in the queue's order, the depth test and blending reading what the ones
;; before it left: the device's memory is read back and compared with the reference's word for word (no
;; primitive here has a float step that moves a value: each depth is constant over its primitive, colours are
;; flat, texels are sampled at their centres), and its hash printed. The 801 primitives are 3 dispatches: a
;; batch for A to C, a batch for D, a batch for E (one dispatch each before the batches: 801). Lowered with
;; the unix and vulkan resolutes and run on the real device (gpu.cmake); prints SKIP without one or without
;; shaderInt64 and shaderFloat64.

(defpackage :present-gsbatch-test
  (:use :cl :core :isa.gs :present :gsvk))

(in-package :present-gsbatch-test)

(declaim (type gsm *g*) (type u32 *seed*) (type (simple-array (unsigned-byte 8) (512)) *newer*))
(defvar *g* (make-gsm))
(defparameter *seed* #x9E3779B9)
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

;;; ---- the primitives ------------------------------------------------------------------------------------

(defun context (sixteen)
  "context 1, 640 x 448: SIXTEEN 0 a PSMCT32 frame at page 0 and a PSMZ24 depth buffer at page 140, 1 a
   PSMCT16 frame at page 300 and a PSMZ16 one at page 380, dithered; the depth test GEQUAL, depth written;
   blending (Cs - Cd) * As + Cd, clamped; no texture"
  (declare (type u32 sixteen))
  (gs-write *g* #x1A 1) (gs-write *g* #x18 (logior (ash 2048 4) (ash (ash 2048 4) 32)))
  (gs-write *g* #x40 (logior 0 (ash 639 16) (ash 0 32) (ash 447 48)))
  (gs-write *g* #x42 (logior 0 (ash 1 2) (ash 0 4) (ash 1 6)))
  (gs-write *g* #x46 1) (gs-write *g* #x4A 0) (gs-write *g* #x22 0) (gs-write *g* #x49 0)
  (gs-write *g* #x44 (logior (ash (rnd32) 32) (rnd32)))
  (gs-write *g* #x45 sixteen)
  (if (= sixteen 0)
      (progn (gs-write *g* #x4C (logior 0 (ash 10 16) (ash #x00 24)))
             (gs-write *g* #x4E (logior 140 (ash 1 24))))
      (progn (gs-write *g* #x4C (logior 300 (ash 10 16) (ash #x02 24)))
             (gs-write *g* #x4E (logior 380 (ash 2 24)))))
  (gs-write *g* #x47 (logior (ash 1 16) (ash 2 17))))

(defun xyz (x y z)
  "a vertex at pixel (X, Y) and its sixteenth, depth Z: it kicks the primitive when it completes one"
  (declare (type u32 x y z))
  (gs-write *g* #x05 (logior (+ (* 16 (+ 2048 x)) (rnd 16)) (ash (+ (* 16 (+ 2048 y)) (rnd 16)) 16) (ash z 32))))

(defun primitive (zmax)
  "a flat triangle (two in three) or a sprite of random colour and alpha, up to 120 pixels across, at a
   random place, of one random depth below ZMAX"
  (declare (type u32 zmax))
  (let ((x (rnd 560)) (y (rnd 360)) (z (rnd zmax)))
    (gs-write *g* #x01 (logior (rnd #x1000000) (ash (rnd 129) 24) (ash #x3F800000 32)))
    (if (< (rnd 3) 2)
        (progn (gs-write *g* #x00 (logior 3 (ash 1 6)))
               (dotimes (i 3) (xyz (+ x (rnd 120)) (+ y (rnd 90)) z)))
        (progn (gs-write *g* #x00 (logior 6 (ash 1 6)))
               (xyz x y z) (xyz (+ x 8 (rnd 112)) (+ y 8 (rnd 82)) z)))))

(defun point ()
  (gs-write *g* #x00 (logior 0 (ash 1 6)))
  (gs-write *g* #x01 (logior (rnd #x1000000) (ash (rnd 129) 24) (ash #x3F800000 32)))
  (xyz (rnd 640) (rnd 448) (rnd #x10000)))

(defun copy-sprite ()
  "a sprite into the 16-bit frame of the 32-bit frame's texels one to one (the texture its pages, PSMCT32,
   1024 x 512, decal, clamped, nearest; UV at the texels' centres), no blending, depth test ALWAYS"
  (gs-write *g* #x47 (logior (ash 1 16) (ash 1 17)))
  (gs-write *g* #x06 (logior 0 (ash 10 14) (ash #x00 20) (ash 10 26) (ash 9 30) (ash 1 34) (ash 1 35)))
  (gs-write *g* #x14 0) (gs-write *g* #x08 (logior 1 (ash 1 2)))
  (let ((x (rnd 300)) (y (rnd 200)) (u (rnd 300)) (v (rnd 200)) (w (+ 32 (rnd 200))) (h (+ 32 (rnd 200))))
    (gs-write *g* #x00 (logior 6 (ash 1 4) (ash 1 8)))
    (gs-write *g* #x01 #x80808080)
    (gs-write *g* #x03 (logior (+ (* 16 u) 8) (ash (+ (* 16 v) 8) 16)))
    (gs-write *g* #x05 (logior (* 16 (+ 2048 x)) (ash (* 16 (+ 2048 y)) 16) (ash #x8000 32)))
    (gs-write *g* #x03 (logior (+ (* 16 (+ u w)) 8) (ash (+ (* 16 (+ v h)) 8) 16)))
    (gs-write *g* #x05 (logior (* 16 (+ 2048 x w)) (ash (* 16 (+ 2048 y h)) 16) (ash #x8000 32)))))

;;; ---- the check -----------------------------------------------------------------------------------------

(defun check ()
  "the device's memory against the reference's: the words apart, and the device's hash (FNV-1a)"
  (sync)
  (gsvk-read 0 512)
  (let ((apart 0) (h #xCBF29CE484222325) (m (gsm-mem *g*)))
    (declare (type u32 apart) (type u64 h))
    (dotimes (i 1048576)
      (let ((d (gsvk-word i)))
        (unless (= d (aref m i)) (setq apart (+ apart 1)))
        (setq h (wrap 64 (* (logxor h d) #x100000001B3)))))
    (host-write-string "words apart from the reference's ") (host-write-udec apart)
    (host-write-string ", the device's memory hashes ") (host-write-hex h 16) (host-newline))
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
     ;; random local memory, through one transfer of all of it, dispatched before the measured part
     (gs-write *g* #x50 (logior (ash 0 32) (ash 16 48) (ash 0 56)))
     (gs-write *g* #x51 0)
     (gs-write *g* #x52 (logior 1024 (ash 1024 32)))
     (gs-write *g* #x53 0)
     (dotimes (i 524288) (gs-hwreg *g* (logior (ash (rnd32) 32) (rnd32))))
     (sync)
     (gsvk-xfer-flush)
     (let ((d0 (gsvk-dispatches)) (b0 (gsvk-batches)) (n0 (gsvk-drawn)))
       (declare (type u64 d0 b0 n0))
       (context 0)
       (dotimes (i 300) (primitive #x1000000))
       (context 1)
       (dotimes (i 300) (primitive #x10000))
       (dotimes (i 100) (point))
       (copy-sprite)
       (context 0)
       (dotimes (i 100) (primitive #x1000000))
       (check)
       (host-write-string "primitives ") (host-write-udec (- (gsvk-drawn) n0))
       (host-write-string ", declined ") (host-write-udec (gsvk-declined))
       (host-write-string ", dispatches ") (host-write-udec (- (gsvk-dispatches) d0))
       (host-write-string " (batches ") (host-write-udec (- (gsvk-batches) b0)) (host-write-string ")")
       (host-newline))
     (present-close))))
