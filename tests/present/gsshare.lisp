;;;; gsshare.lisp - primitives that write FRAME and ZBUF on a page they share, drawn on the device
;; SPDX-License-Identifier: GPL-3.0-or-later
;;
;; GSVK-DRAW (src/present/gsvk.lisp) against the reference (src/isa/gs/draw.lisp), through GS register writes,
;; for primitives whose FRAME and ZBUF have one base: each pixel's depth word lies on its own page but is
;; another pixel's colour word, so which value a word keeps depends on the reference's order of pixels (a
;; pixel writes its depth, then its colour; the pixels row by row). The device walks each page's pixels in
;; that order in one invocation (the pages' own words are touched by no other), the pages side by side.
;; Local memory is filled with random words, then:
;;   A. a clear of all of it: FRAME PSMCT32 1024 wide and ZBUF PSMZ32 both at block 0, a sprite of 1024 x
;;      1024, the depth test ALWAYS (memory filled again after);
;;   B. FRAME PSMCT32 2 pages wide and ZBUF PSMZ24 both at block 6720, a sprite of 128 x 64 of a PSMT8
;;      texture (block 13664, its CLUT loaded), texels one to one at their centres, the depth test GEQUAL;
;;   C. for each pair of FRAME and ZBUF formats of the list (32-, 24- and 16-bit ones, and PSMs the GS does
;;      not name), 40 random flat sprites and triangles of one depth each, the depth test ALWAYS, GEQUAL or
;;      GREATER, written or only tested, blending, the alpha test with every AFAIL, FRAME and ZBUF at one base;
;;   D. what is still declined (said once): ZBUF a page past FRAME's base (a pixel's words on two pages,
;;      each another pixel's too), and a line (its steps are its invocations).
;; After each, the device's memory is read back and compared with the reference's word for word (no value
;; here has a float step: depths are constant over their primitives, colours flat, texels at their centres).
;; Lowered with the unix and vulkan resolutes and run on the real device (gpu.cmake); prints SKIP without one
;; or without shaderInt64 and shaderFloat64.

(defpackage :present-gsshare-test
  (:use :cl :core :isa.gs :present :gsvk))

(in-package :present-gsshare-test)

(declaim (type gsm *g*) (type u32 *seed*) (type (simple-array (unsigned-byte 8) (512)) *newer*))
(defvar *g* (make-gsm))
(defparameter *seed* #x1B873593)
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

(defun fill-memory ()
  "random local memory, through one transfer of all of it"
  (gs-write *g* #x50 (logior (ash 0 32) (ash 16 48) (ash 0 56)))
  (gs-write *g* #x51 0)
  (gs-write *g* #x52 (logior 1024 (ash 1024 32)))
  (gs-write *g* #x53 0)
  (dotimes (i 524288) (gs-hwreg *g* (logior (ash (rnd32) 32) (rnd32))))
  (sync))

(defun plain (sw sh)
  "context 1 with no blending, masks or tests but the depth test's, scissor SW x SH"
  (declare (type u32 sw sh))
  (gs-write *g* #x1A 1) (gs-write *g* #x18 (logior (ash 2048 4) (ash (ash 2048 4) 32)))
  (gs-write *g* #x40 (logior 0 (ash (- sw 1) 16) (ash 0 32) (ash (- sh 1) 48)))
  (gs-write *g* #x42 0) (gs-write *g* #x45 0) (gs-write *g* #x46 1) (gs-write *g* #x4A 0) (gs-write *g* #x22 0)
  (gs-write *g* #x49 0))

(defun xyz (x y z)
  (declare (type u32 x y z))
  (gs-write *g* #x05 (logior (* 16 (+ 2048 x)) (ash (* 16 (+ 2048 y)) 16) (ash z 32))))

(defun clear-all ()
  "A: FRAME PSMCT32 1024 wide and ZBUF PSMZ32 at block 0, a sprite over all of local memory"
  (plain 2048 2048)
  (gs-write *g* #x4C (logior 0 (ash 16 16) (ash #x00 24)))
  (gs-write *g* #x4E (logior 0 (ash #x0 24)))
  (gs-write *g* #x47 (logior (ash 1 16) (ash 1 17)))
  (gs-write *g* #x00 6)
  (gs-write *g* #x01 (logior #x11223344 (ash #x3F800000 32)))
  (xyz 0 0 #x55667788) (xyz 1024 1024 #x55667788))

(defun indexed-sprite ()
  "B: FRAME PSMCT32 128 wide and ZBUF PSMZ24 at block 6720, a sprite of 128 x 64 of the PSMT8 texture at block
   13664 (128 x 64, its CLUT of 256 PSMCT32 entries from block 14000 loaded), decal, the depth test GEQUAL"
  (plain 640 448)
  (gs-write *g* #x4C (logior 210 (ash 2 16) (ash #x00 24)))
  (gs-write *g* #x4E (logior 210 (ash #x1 24)))
  (gs-write *g* #x47 (logior (ash 1 16) (ash 2 17)))
  (gs-write *g* #x06 (logior 13664 (ash 2 14) (ash #x13 20) (ash 7 26) (ash 6 30) (ash 1 34) (ash 1 35)
                             (ash 14000 37) (ash 0 51) (ash 1 61)))
  (gs-write *g* #x14 0) (gs-write *g* #x08 (logior 1 (ash 1 2)))
  (gs-write *g* #x00 (logior 6 (ash 1 4) (ash 1 8)))
  (gs-write *g* #x01 (logior #x80808080 (ash #x3F800000 32)))
  (gs-write *g* #x03 (logior 8 (ash 8 16))) (xyz 0 0 #x7FFFFF)
  (gs-write *g* #x03 (logior (+ 8 (* 16 128)) (ash (+ 8 (* 16 64)) 16))) (xyz 128 64 #x7FFFFF))

(defun pair-fpsm (k)
  (declare (type u32 k))
  (case k (0 #x00) (1 #x01) (2 #x00) (3 #x02) (4 #x0A) (5 #x02) (6 #x01) (t #x03)))

(defun pair-zpsm (k)
  "ZBUF's four PSM bits of pair K"
  (declare (type u32 k))
  (case k (0 #x0) (1 #x1) (2 #x1) (3 #x2) (4 #xA) (5 #xA) (6 #x0) (t #x3)))

(defun shared (k bp)
  "C's context for pair K: FRAME and ZBUF at block BP, 640 wide, 640 x 448, the depth written but one time in
   four (then only tested: a pixel's depth may be another's colour); random blending and tests"
  (declare (type u32 k bp))
  (plain 640 448)
  (gs-write *g* #x4C (logior (ash bp -5) (ash 10 16) (ash (pair-fpsm k) 24)))
  (gs-write *g* #x4E (logior (ash bp -5) (ash (pair-zpsm k) 24) (ash (if (= (rnd 4) 0) 1 0) 32)))
  (gs-write *g* #x47 (logior (rnd 2) (ash (rnd 8) 1) (ash (rnd 256) 4) (ash (rnd 4) 12) (ash 1 16) (ash (+ 1 (rnd 3)) 17)))
  (gs-write *g* #x42 (logior (rnd 3) (ash (rnd 3) 2) (ash (rnd 3) 4) (ash (rnd 3) 6) (ash (rnd 256) 32)))
  (gs-write *g* #x45 (rnd 2)) (gs-write *g* #x44 (logior (ash (rnd32) 32) (rnd32))))

(defun primitive ()
  "a flat sprite or triangle of random colour and alpha, of one random depth, blended one in two"
  (let ((x (rnd 560)) (y (rnd 360)) (z (rnd32)) (w (+ 1 (rnd 80))) (h (+ 1 (rnd 80))))
    (declare (type u32 x y z w h))
    (gs-write *g* #x01 (logior (rnd32) (ash #x3F800000 32)))
    (if (= (rnd 2) 0)
        (progn (gs-write *g* #x00 (logior 6 (ash (rnd 2) 6))) (xyz x y z) (xyz (+ x w) (+ y h) z))
        (progn (gs-write *g* #x00 (logior 3 (ash (rnd 2) 6)))
               (xyz x y z) (xyz (+ x w) (+ y (rnd h)) z) (xyz (+ x (rnd w)) (+ y h) z)))))

(defun declined-ones ()
  "D: a sprite with ZBUF one page past FRAME's base, and a line with both at one base, each with depth
   written over FRAME's pages"
  (plain 640 448)
  (gs-write *g* #x47 (logior (ash 1 16) (ash 1 17)))
  (gs-write *g* #x4C (logior 0 (ash 10 16) (ash #x00 24))) (gs-write *g* #x4E (logior 1 (ash #x0 24)))
  (gs-write *g* #x00 6) (gs-write *g* #x01 (logior (rnd32) (ash #x3F800000 32)))
  (xyz 10 10 (rnd32)) (xyz 200 100 (rnd32))
  (gs-write *g* #x4C (logior 0 (ash 10 16) (ash #x00 24))) (gs-write *g* #x4E (logior 0 (ash #x0 24)))
  (gs-write *g* #x00 1) (gs-write *g* #x01 (logior (rnd32) (ash #x3F800000 32)))
  (xyz 20 30 (rnd32)) (xyz 300 200 (rnd32)))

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
     (fill-memory)
     (clear-all)
     (check "A, a clear of all of local memory")
     (fill-memory)
     (indexed-sprite)
     (check "B, an indexed sprite")
     (dotimes (k 8)
       (dotimes (i 40)
         (when (= (mod i 8) 0) (shared k (if (= (logand k 1) 0) 0 (* 32 300))))
         (primitive))
       (host-write-string "C, FRAME PSM ") (host-write-hex (pair-fpsm k) 2) (host-write-string " ZBUF PSM ")
       (host-write-hex (logior #x30 (pair-zpsm k)) 2)
       (check ""))
     (declined-ones)
     (check "D, the declined ones")
     (host-write-string "drawn there ") (host-write-udec (gsvk-drawn)) (host-write-string ", by pages in the reference's order ")
     (host-write-udec (gsvk-paged)) (host-write-string ", declined ") (host-write-udec (gsvk-declined)) (host-newline)
     (present-close))))
