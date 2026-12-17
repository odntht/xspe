;;;; gspsm.lisp - every PSM a primitive may name drawn on the device as the reference draws it
;; SPDX-License-Identifier: GPL-3.0-or-later
;;
;; GSVK-DRAW (src/present/gsvk.lisp) against the reference (src/isa/gs/draw.lisp, GS-PIXEL, GS-READ-PIXEL,
;; GS-WRITE-PIXEL), through GS register writes. Local memory is filled with random words, then for each FRAME
;; PSM of the list, 60 random flat sprites and triangles (each of one depth, colours flat, a sprite's texels
;; one to one at their centres: no float step moves a value) with random tests, AFAIL, DATE, blending, PABE,
;; FBA, COLCLAMP, dithering, FBMSK and SCANMSK, each over a ZBUF PSM of the list in turn and some over a
;; texture of a PSM of the list:
;;   FRAME: the Z formats (PSMZ32, PSMZ24, PSMZ16, PSMZ16S: their blocks' order, a 16-bit one's colour read
;;          as one, written as its low bits), the texture formats (PSMT8, PSMT4, PSMT8H, PSMT4HL, PSMT4HH: their
;;          fields), and PSMs the GS does not name (#x03, #x3F: PSMCT32's words);
;;   ZBUF:  the four Z formats and two PSMs the GS does not name (#x33, #x3F: a depth held to 16 bits in
;;          PSMCT32's words);
;;   TEX0:  PSMCT32 and two PSMs the GS does not name (#x05, #x3F: PSMCT32's words).
;; The device's memory is read back and compared with the reference's word for word, and none is declined.
;; Lowered with the unix and vulkan resolutes and run on the real device (gpu.cmake); prints SKIP without one
;; or without shaderInt64 and shaderFloat64.

(defpackage :present-gspsm-test
  (:use :cl :core :isa.gs :present :gsvk))

(in-package :present-gspsm-test)

(declaim (type gsm *g*) (type u32 *seed*) (type (simple-array (unsigned-byte 8) (512)) *newer*))
(defvar *g* (make-gsm))
(defparameter *seed* #x7F4A7C15)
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

(defun frame-psm (k)
  (declare (type u32 k))
  (case k (0 #x30) (1 #x31) (2 #x32) (3 #x3A) (4 #x13) (5 #x14) (6 #x1B) (7 #x24) (8 #x2C) (9 #x03) (t #x3F)))

(defun zbuf-psm (k)
  "ZBUF's four PSM bits"
  (declare (type u32 k))
  (case (mod k 6) (0 #x0) (1 #x1) (2 #x2) (3 #xA) (4 #x3) (t #xF)))

(defun state (fpsm k)
  "context 1: FRAME of FPSM at block 0, 640 wide (its pixels within 320 x 200: pages 0 to 69), ZBUF of the
   K-th PSM at block 3200 (page 100), the texture 64 x 64 at block 9600 (page 300), 256 wide; random tests,
   blending and masks"
  (declare (type u32 fpsm k))
  (gs-write *g* #x1A 1) (gs-write *g* #x18 (logior (ash 2048 4) (ash (ash 2048 4) 32)))
  (gs-write *g* #x40 (logior 0 (ash 319 16) (ash 0 32) (ash 199 48)))
  (gs-write *g* #x4C (logior 0 (ash 10 16) (ash fpsm 24) (ash (if (= (rnd 4) 0) (rnd32) 0) 32)))
  (gs-write *g* #x4E (logior 100 (ash (zbuf-psm k) 24) (ash (if (= (rnd 5) 0) 1 0) 32)))
  (gs-write *g* #x47 (logior (rnd 2) (ash (rnd 8) 1) (ash (rnd 256) 4) (ash (rnd 4) 12) (ash (if (= (rnd 4) 0) 1 0) 14)
                             (ash (rnd 2) 15) (ash (if (= (rnd 6) 0) 0 1) 16) (ash (rnd 4) 17)))
  (gs-write *g* #x42 (logior (rnd 3) (ash (rnd 3) 2) (ash (rnd 3) 4) (ash (rnd 3) 6) (ash (rnd 256) 32)))
  (gs-write *g* #x06 (logior 9600 (ash 4 14) (ash (case (rnd 3) (0 #x00) (1 #x05) (t #x3F)) 20) (ash 6 26) (ash 6 30)
                             (ash (rnd 2) 34) (ash (rnd 4) 35)))
  (gs-write *g* #x14 0) (gs-write *g* #x08 (logior 1 (ash 1 2)))
  (gs-write *g* #x3B (logior (rnd 256) (ash (rnd 2) 15) (ash (rnd 256) 32)))
  (gs-write *g* #x4A (if (= (rnd 5) 0) 1 0))
  (gs-write *g* #x45 (rnd 2))
  (gs-write *g* #x44 (logior (ash (rnd32) 32) (rnd32)))
  (gs-write *g* #x46 (if (= (rnd 4) 0) 0 1))
  (gs-write *g* #x49 (if (= (rnd 4) 0) 1 0))
  (gs-write *g* #x22 (if (= (rnd 6) 0) (+ 2 (rnd 2)) 0)))

(defun xyz (x y z)
  (declare (type u32 x y z))
  (gs-write *g* #x05 (logior (* 16 (+ 2048 x)) (ash (* 16 (+ 2048 y)) 16) (ash z 32))))

(defun primitive ()
  "a flat sprite (textured one in two, texels one to one at their centres) or a flat triangle, of one depth"
  (let* ((x (rnd 260)) (y (rnd 150)) (w (+ 1 (rnd 60))) (h (+ 1 (rnd 50))) (z (rnd32)) (sprite (= (rnd 2) 0))
         (tme (if (and sprite (= (rnd 2) 0)) 1 0)) (u (rnd (- 64 (min w 63)))) (v (rnd (- 64 (min h 63)))))
    (declare (type u32 x y w h z tme u v))
    (gs-write *g* #x00 (logior (if sprite 6 3) (ash tme 4) (ash (rnd 2) 6) (ash 1 8)))
    (gs-write *g* #x01 (logior (rnd32) (ash #x3F800000 32)))
    (if sprite
        (progn
          (gs-write *g* #x03 (logior (+ 8 (* 16 u)) (ash (+ 8 (* 16 v)) 16))) (xyz x y z)
          (gs-write *g* #x03 (logior (+ 8 (* 16 (+ u w))) (ash (+ 8 (* 16 (+ v h))) 16))) (xyz (+ x w) (+ y h) z))
        (progn
          (xyz x y z) (xyz (+ x w) (+ y (rnd h)) z)
          (gs-write *g* #x01 (logior (rnd32) (ash #x3F800000 32)))
          (xyz (+ x (rnd w)) (+ y h) z)))))

(defun check ()
  "the device's memory against the reference's: the words apart"
  (sync)
  (gsvk-flush)
  (gsvk-read 0 512)
  (let ((apart 0) (m (gsm-mem *g*)))
    (declare (type u32 apart))
    (dotimes (i 1048576)
      (unless (= (gsvk-word i) (aref m i)) (setq apart (+ apart 1))))
    (host-write-string "words apart from the reference's ") (host-write-udec apart) (host-newline))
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
     (dotimes (f 11)
       (dotimes (i 60)
         (when (= (mod i 10) 0) (state (frame-psm f) (+ f (floor i 10))))
         (primitive))
       (host-write-string "FRAME PSM ") (host-write-hex (frame-psm f) 2) (host-write-string ": ")
       (check))
     (host-write-string "drawn there ") (host-write-udec (gsvk-drawn)) (host-write-string ", declined ")
     (host-write-udec (gsvk-declined)) (host-newline)
     (present-close))))
