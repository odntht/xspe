;;;; gsclut.lisp - the GS's CLUT on the device: loaded there, not copied into the upload space
;; SPDX-License-Identifier: GPL-3.0-or-later
;;
;; Sprites of indexed textures (src/present/gsvk.lisp, GSVK-DRAW, QUEUE and GSVK-FLUSH) drawn on the device and
;; by the reference (src/isa/gs/draw.lisp), through GS register writes: local memory filled with random words,
;; then 100 sprites of a PSMT8 texture whose TEX0 loads CLUT A again before each one (the same entries each
;; time), 50 sprites with no texture, 100 sprites of a PSMT4 texture with CLUT B (16-bit entries, CSA 5). Each
;; CLUT load is a dispatch on the device (GSVK-CLUT-LOAD, 101 of them) that reads the entries from the
;; device's memory into the next CLUT row of its ring; the sprites read their own rows, so all 250 stay
;; queued. The bytes of the upload space those 101 dispatches took: a block of parameters (512 bytes) for
;; each CLUT load: no CLUT goes into the upload space, not 1 KiB of CLUT room each dispatch.
;; Then the frame is submitted (as a picture or a full space does): 50 sprites with CLUT B, CLUT A loaded
;; again, 50 sprites with it (102 loads in all), the CLUT rows kept over the frame. The device's memory is
;; read back and compared with the reference's word for word: the sprites map texels one to one at their
;; centres, so no float step of the device moves a texel, and the memory is equal. Lowered with the unix and
;; vulkan resolutes and run on the real device (gpu.cmake); prints SKIP without one or without shaderInt64
;; and shaderFloat64.

(defpackage :present-gsclut-test
  (:use :cl :core :isa.gs :present :gsvk))

(in-package :present-gsclut-test)

(declaim (type gsm *g*) (type u32 *seed*) (type (simple-array (unsigned-byte 8) (512)) *newer*))
(defvar *g* (make-gsm))
(defparameter *seed* #x2545F491)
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

(defun context ()
  "context 1: FRAME PSMCT32 at block 0, 640 wide; ZBUF not written; TEST ZTE, ALWAYS; no blending; TEX1
   nearest, CLAMP clamped"
  (gs-write *g* #x1A 1) (gs-write *g* #x18 (logior (ash 2048 4) (ash (ash 2048 4) 32)))
  (gs-write *g* #x40 (logior 0 (ash 639 16) (ash 0 32) (ash 447 48)))
  (gs-write *g* #x42 0) (gs-write *g* #x45 0) (gs-write *g* #x4A 0) (gs-write *g* #x22 0) (gs-write *g* #x49 0)
  (gs-write *g* #x4C (logior 0 (ash 10 16) (ash #x00 24)))
  (gs-write *g* #x4E (logior 140 (ash 1 24) (ash 1 32)))
  (gs-write *g* #x47 (logior (ash 1 16) (ash 1 17)))
  (gs-write *g* #x14 0) (gs-write *g* #x08 (logior 1 (ash 1 2))))

(defun tex0-a ()
  "PSMT8 at block 8192, 256 x 256, decal; CLUT A: PSMCT32 at block 12288, CSM1, loaded (CLD 1)"
  (gs-write *g* #x06 (logior 8192 (ash 4 14) (ash #x13 20) (ash 8 26) (ash 8 30) (ash 1 34) (ash 1 35)
                             (ash 12288 37) (ash 0 51) (ash 1 61))))

(defun tex0-b ()
  "PSMT4 at block 10240, 256 x 256, decal; CLUT B: PSMCT16 at block 12352, CSA 5, loaded (CLD 1)"
  (gs-write *g* #x06 (logior 10240 (ash 4 14) (ash #x14 20) (ash 8 26) (ash 8 30) (ash 1 34) (ash 1 35)
                             (ash 12352 37) (ash 2 51) (ash 5 56) (ash 1 61))))

(defun sprite (tme)
  "a sprite of 8 to 39 pixels a side at a random place; TME 1: its texels one to one from a random texel,
   UV at their centres"
  (declare (type u32 tme))
  (let ((x (rnd 600)) (y (rnd 400)) (w (+ 8 (rnd 32))) (h (+ 8 (rnd 32))) (u (rnd 200)) (v (rnd 200)))
    (gs-write *g* #x00 (logior 6 (ash tme 4) (ash 1 8)))
    (gs-write *g* #x01 (rnd32))
    (gs-write *g* #x03 (logior (+ (* 16 u) 8) (ash (+ (* 16 v) 8) 16)))
    (gs-write *g* #x05 (logior (* 16 (+ 2048 x)) (ash (* 16 (+ 2048 y)) 16)))
    (gs-write *g* #x03 (logior (+ (* 16 (+ u w)) 8) (ash (+ (* 16 (+ v h)) 8) 16)))
    (gs-write *g* #x05 (logior (* 16 (+ 2048 x w)) (ash (* 16 (+ 2048 y h)) 16)))))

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
     ;; random local memory, through one transfer of all of it
     (gs-write *g* #x50 (logior (ash 0 32) (ash 16 48) (ash 0 56)))
     (gs-write *g* #x51 0)
     (gs-write *g* #x52 (logior 1024 (ash 1024 32)))
     (gs-write *g* #x53 0)
     (dotimes (i 524288) (gs-hwreg *g* (logior (ash (rnd32) 32) (rnd32))))
     (sync)
     (context)
     ;; the measured part: a new frame's space, its first offset, the dispatches' bytes after it
     (present-flush *present*)
     (present-frame *present*)
     (let ((at0 (pr-upload *present*)) (d0 (gsvk-dispatches)))
       (declare (type u32 at0) (type u64 d0))
       (dotimes (i 100) (tex0-a) (sprite 1))
       (dotimes (i 50) (sprite 0))
       (tex0-b)
       (dotimes (i 100) (sprite 1))
       (host-write-string "dispatches ") (host-write-udec (- (gsvk-dispatches) d0))
       (host-write-string ", upload space taken ") (host-write-udec (- (pr-upload *present*) at0))
       (host-write-string " bytes") (host-newline))
     ;; the frame submitted: the CLUT row stays
     (present-flush *present*)
     (dotimes (i 50) (sprite 1))
     (tex0-a)
     (dotimes (i 50) (sprite 1))
     (host-write-string "drawn there ") (host-write-udec (gsvk-drawn)) (host-write-string ", declined ")
     (host-write-udec (gsvk-declined)) (host-write-string ", CLUT loads ") (host-write-udec (gsvk-clut-loads))
     (host-newline)
     (check)
     (present-close))))
