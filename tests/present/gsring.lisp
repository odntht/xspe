;;;; gsring.lisp - the GS's CLUT loads into a ring of rows on the device, the queued primitives kept
;; SPDX-License-Identifier: GPL-3.0-or-later
;;
;; Sprites of indexed textures (src/present/gsvk.lisp, GSVK-CLUT-LOAD, QUEUE, GSVK-FLUSH) drawn on the device and
;; by the reference (src/isa/gs/draw.lisp), through GS register writes. Local memory is filled with random
;; words, and the CLUT is put there as the reference's. Then, a step after another, a TEX0 that loads a CLUT
;; and a sprite with it: a PSMT8 texture with one of four 32-bit CLUTs (CSM1), a PSMT4 one with one of four
;; 16-bit CLUTs at a random CSA (16 entries: the other 240 are the CLUT row's before), or a PSMT8 one with a
;; 16-bit CLUT of CSM2 (TEXCLUT's row); every fourth step also a PSMT4 sprite with no load (CLD 0) at another
;; random CSA, which reads the entries the loads before kept. Each load makes the next row of the ring, and
;; the sprites read their own row, so no load draws the batch: (A) 100 steps; (B) a sprite drawn into the
;; first 32-bit CLUT's page, then that CLUT loaded (the load reads a page the batch writes: the batch is drawn
;; first); (C) 1100 steps: the 1025th load comes back to the row the first one of C made, which the batch's
;; sprites read (the batch is drawn first). 1201 loads and 3 batches (B, C's ring, the read back): 1204
;; dispatches (2402 when each load drew the batch before it). The device's memory is read back and compared
;; with the reference's word for word: the sprites map texels one to one at their centres, so no float step
;; of the device moves a texel. Lowered with the unix and vulkan resolutes and run on the real device
;; (gpu.cmake); prints SKIP without one or without shaderInt64 and shaderFloat64.

(defpackage :present-gsring-test
  (:use :cl :core :isa.gs :present :gsvk))

(in-package :present-gsring-test)

(declaim (type gsm *g*) (type u32 *seed*) (type (simple-array (unsigned-byte 8) (512)) *newer*))
(defvar *g* (make-gsm))
(defparameter *seed* #x6A09E667)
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

(defun frame (fbp fbw)
  "FRAME of context 1: PSMCT32 at page FBP, FBW * 64 pixels wide"
  (declare (type u32 fbp fbw))
  (gs-write *g* #x4C (logior fbp (ash fbw 16) (ash #x00 24))))

(defun context ()
  "context 1: FRAME PSMCT32 at page 0, 640 wide; ZBUF not written; TEST ZTE, ALWAYS; no blending; TEX1
   nearest, CLAMP clamped"
  (gs-write *g* #x1A 1) (gs-write *g* #x18 (logior (ash 2048 4) (ash (ash 2048 4) 32)))
  (gs-write *g* #x40 (logior 0 (ash 639 16) (ash 0 32) (ash 447 48)))
  (gs-write *g* #x42 0) (gs-write *g* #x45 0) (gs-write *g* #x4A 0) (gs-write *g* #x22 0) (gs-write *g* #x49 0)
  (frame 0 10)
  (gs-write *g* #x4E (logior 140 (ash 1 24) (ash 1 32)))
  (gs-write *g* #x47 (logior (ash 1 16) (ash 1 17)))
  (gs-write *g* #x14 0) (gs-write *g* #x08 (logior 1 (ash 1 2))))

(defun tex0-8 (k)
  "PSMT8 at block 8192, 256 x 256, decal; CLUT K (0 to 3): PSMCT32 at page 384 + K, CSM1, loaded"
  (declare (type u32 k))
  (gs-write *g* #x06 (logior 8192 (ash 4 14) (ash #x13 20) (ash 8 26) (ash 8 30) (ash 1 34) (ash 1 35)
                             (ash (* 32 (+ 384 k)) 37) (ash 0 51) (ash 1 61))))

(defun tex0-4 (k csa cld)
  "PSMT4 at block 10240, 256 x 256, decal; CLUT K (0 to 3): PSMCT16 at page 388 + K, CSM1, CSA, CLD"
  (declare (type u32 k csa cld))
  (gs-write *g* #x06 (logior 10240 (ash 4 14) (ash #x14 20) (ash 8 26) (ash 8 30) (ash 1 34) (ash 1 35)
                             (ash (* 32 (+ 388 k)) 37) (ash 2 51) (ash csa 56) (ash cld 61))))

(defun tex0-8r (row)
  "PSMT8 at block 8192, decal; its CLUT PSMCT16, CSM2: row ROW of a buffer 256 wide at page 392 (TEXCLUT)"
  (declare (type u32 row))
  (gs-write *g* #x1C (logior 4 (ash 0 6) (ash row 12)))
  (gs-write *g* #x06 (logior 8192 (ash 4 14) (ash #x13 20) (ash 8 26) (ash 8 30) (ash 1 34) (ash 1 35)
                             (ash (* 32 392) 37) (ash 2 51) (ash 1 55) (ash 1 61))))

(defun sprite (tme x y w h)
  "a sprite of W x H pixels at (X, Y); TME 1: its texels one to one from a random texel, UV at their centres"
  (declare (type u32 tme x y w h))
  (let ((u (rnd 200)) (v (rnd 200)))
    (gs-write *g* #x00 (logior 6 (ash tme 4) (ash 1 8)))
    (gs-write *g* #x01 (rnd32))
    (gs-write *g* #x03 (logior (+ (* 16 u) 8) (ash (+ (* 16 v) 8) 16)))
    (gs-write *g* #x05 (logior (* 16 (+ 2048 x)) (ash (* 16 (+ 2048 y)) 16)))
    (gs-write *g* #x03 (logior (+ (* 16 (+ u w)) 8) (ash (+ (* 16 (+ v h)) 8) 16)))
    (gs-write *g* #x05 (logior (* 16 (+ 2048 x w)) (ash (* 16 (+ 2048 y h)) 16)))))

(defun some-sprite ()
  "a textured sprite of 8 to 23 pixels a side at a random place in the frame"
  (sprite 1 (rnd 600) (rnd 400) (+ 8 (rnd 16)) (+ 8 (rnd 16))))

(defun ring-step (i)
  "step I: a CLUT loaded and a sprite with it; every fourth step a PSMT4 sprite with no load"
  (declare (type u32 i))
  (let ((r (rnd 3)))
    (cond ((= r 0) (tex0-8 (rnd 4)))
          ((= r 1) (tex0-4 (rnd 4) (rnd 16) 1))
          (t (tex0-8r (rnd 64))))
    (some-sprite)
    (when (= (logand i 3) 3)
      (tex0-4 (rnd 4) (rnd 16) 0)
      (some-sprite))))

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
     ;; random local memory, through one transfer of all of it; the reference's CLUT on the device
     (gs-write *g* #x50 (logior (ash 0 32) (ash 16 48) (ash 0 56)))
     (gs-write *g* #x51 0)
     (gs-write *g* #x52 (logior 1024 (ash 1024 32)))
     (gs-write *g* #x53 0)
     (dotimes (i 524288) (gs-hwreg *g* (logior (ash (rnd32) 32) (rnd32))))
     (sync)
     (gsvk-clut-put *g*)
     (context)
     (let ((d0 (gsvk-dispatches)) (b0 (gsvk-batches)) (l0 (gsvk-clut-loads)))
       (declare (type u64 d0 b0 l0))
       ;; A
       (dotimes (i 100) (ring-step i))
       ;; B: a sprite over the first 32-bit CLUT's 16 x 16 pixels, then that CLUT loaded
       (frame 384 1)
       (gs-write *g* #x00 6)
       (gs-write *g* #x01 (rnd32))
       (gs-write *g* #x05 (logior (* 16 2048) (ash (* 16 2048) 16)))
       (gs-write *g* #x05 (logior (* 16 (+ 2048 16)) (ash (* 16 (+ 2048 16)) 16)))
       (frame 0 10)
       (tex0-8 0)
       ;; C
       (dotimes (i 1100) (ring-step i))
       (check)
       (host-write-string "primitives ") (host-write-udec (gsvk-drawn)) (host-write-string ", declined ")
       (host-write-udec (gsvk-declined)) (host-write-string ", CLUT loads ") (host-write-udec (- (gsvk-clut-loads) l0))
       (host-write-string ", dispatches ") (host-write-udec (- (gsvk-dispatches) d0))
       (host-write-string " (batches ") (host-write-udec (- (gsvk-batches) b0))
       (host-write-string ": before a CLUT load of pages they write ") (host-write-udec (gsvk-batch-why 3))
       (host-write-string ", before a CLUT load into a row they read ") (host-write-udec (gsvk-batch-why 4))
       (host-write-string ")") (host-newline))
     (present-close))))
