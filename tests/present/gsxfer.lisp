;;;; gsxfer.lisp - the GS's host to local transfers queued and dispatched together on the device
;; SPDX-License-Identifier: GPL-3.0-or-later
;;
;; Host to local transfers (src/present/gsvk.lisp, GSVK-XFER-FLUSH, XQ-ADD, XQ-DISPATCH) made on the device and
;; by the reference (src/isa/gs/xfer.lisp), through GS register writes. Local memory is filled with random
;; words, then:
;;   A. 120 transfers back to back, each a random rectangle of one page in one of the 13 formats (24-bit
;;      pixels across words, two to sixteen pixels a word, the H formats' top bits); a new page each, but
;;      every fifth one on the page of the one before (its pixels may land on the same bits: the queue is
;;      dispatched before it, 24 times);
;;   B. 40 rounds of a 32-bit CLUT and a PSMT8 texture sent, the CLUT loaded from the page just sent (the
;;      queue is dispatched before the load) and a sprite drawn with them (the next round's first transfer
;;      draws it first: the primitives queued came before it);
;;   C. 10 transfers back to back of a whole page each (32, 24, 16, 8 and 4 bits), their words cut into
;;      chunks every 7 words (as a full buffer, a picture or a draw in the middle of a transfer cuts them),
;;      pixels across the cuts;
;;   D. 32 transfers of a row each into one buffer, PSMCT32 at page 450 (one page: pixels of their own, the
;;      queue takes them all), then one of two rows over two of them (the queue is dispatched before it);
;;   E. a row of a buffer 1024 wide at page 460, then the row 1024 rows below it, 512 pages on: the same
;;      page and the same bits (the queue is dispatched before it).
;; The transfers are 245 in 1631 chunks, which were a dispatch each; the queue's dispatches are 67: A's 24
;; splits, B's 40 loads (the first one takes A's last transfers too), D's and E's splits and the read back's.
;; The device's memory is read back and compared with the reference's word for word. Lowered with the unix
;; and vulkan resolutes and run on the real device (gpu.cmake); prints SKIP without one or without
;; shaderInt64 and shaderFloat64.

(defpackage :present-gsxfer-test
  (:use :cl :core :isa.gs :present :gsvk))

(in-package :present-gsxfer-test)

(declaim (type gsm *g*) (type u32 *seed*) (type (simple-array (unsigned-byte 8) (512)) *newer*))
(defvar *g* (make-gsm))
(defparameter *seed* #xBB67AE85)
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

;;; ---- the transfers and the primitives -------------------------------------------------------------

(defun any-psm ()
  "one of the 13 formats"
  (case (rnd 13) (0 #x00) (1 #x01) (2 #x02) (3 #x0A) (4 #x13) (5 #x14) (6 #x1B) (7 #x24) (8 #x2C) (9 #x30)
    (10 #x31) (11 #x32) (t #x3A)))

(defun page-w (psm) (declare (type u32 psm)) (if (or (= psm #x13) (= psm #x14)) 128 64))
(defun page-h (psm)
  (declare (type u32 psm))
  (case psm ((#x02 #x0A #x32 #x3A #x13) 64) (#x14 128) (t 32)))

(defun transfer-bw (psm page bw dx dy w h cut)
  "a host to local transfer of random data, W x H pixels of PSM at (DX, DY) of a buffer at PAGE, BW * 64
   pixels wide; CUT 1: its held pixels queued every 7 words"
  (declare (type u32 psm page bw dx dy w h cut))
  (gs-write *g* #x50 (logior (ash (* 32 page) 32) (ash bw 48) (ash psm 56)))
  (gs-write *g* #x51 (logior (ash dx 32) (ash dy 48)))
  (gs-write *g* #x52 (logior w (ash h 32)))
  (gs-write *g* #x53 0)
  (dotimes (i (floor (+ (* w h (gs-psm-bits psm)) 63) 64))
    (gs-hwreg *g* (logior (ash (rnd32) 32) (rnd32)))
    (when (and (= cut 1) (= (mod i 7) 6))
      (gsvk-xfer-flush))))

(defun transfer (psm page dx dy w h cut)
  "TRANSFER-BW into a buffer at PAGE one page wide"
  (declare (type u32 psm page dx dy w h cut))
  (transfer-bw psm page (if (= (page-w psm) 128) 2 1) dx dy w h cut))

(defun some-transfer (page)
  "a random rectangle of one page at PAGE, in a random format"
  (declare (type u32 page))
  (let* ((psm (any-psm)) (pw (page-w psm)) (ph (page-h psm)) (w (+ 1 (rnd pw))) (h (+ 1 (rnd ph))))
    (transfer psm page (rnd (+ 1 (- pw w))) (rnd (+ 1 (- ph h))) w h 0)))

(defun context ()
  "context 1: FRAME PSMCT32 at page 0, 640 wide; ZBUF not written; TEST ZTE, ALWAYS; no blending; TEX1
   nearest, CLAMP clamped"
  (gs-write *g* #x1A 1) (gs-write *g* #x18 (logior (ash 2048 4) (ash (ash 2048 4) 32)))
  (gs-write *g* #x40 (logior 0 (ash 639 16) (ash 0 32) (ash 447 48)))
  (gs-write *g* #x42 0) (gs-write *g* #x45 0) (gs-write *g* #x4A 0) (gs-write *g* #x22 0) (gs-write *g* #x49 0)
  (gs-write *g* #x4C (logior 0 (ash 10 16) (ash #x00 24)))
  (gs-write *g* #x4E (logior 140 (ash 1 24) (ash 1 32)))
  (gs-write *g* #x47 (logior (ash 1 16) (ash 1 17)))
  (gs-write *g* #x14 0) (gs-write *g* #x08 (logior 1 (ash 1 2))))

(defun round-b (r)
  "round R of B: a CLUT at page 300 + R and a PSMT8 texture (128 x 64) at page 350 + R sent, the CLUT loaded,
   a sprite of the texture's texels one to one at a random place"
  (declare (type u32 r))
  (transfer #x00 (+ 300 r) 0 0 16 16 0)
  (transfer #x13 (+ 350 r) 0 0 128 64 0)
  (gs-write *g* #x06 (logior (* 32 (+ 350 r)) (ash 2 14) (ash #x13 20) (ash 7 26) (ash 6 30) (ash 1 34) (ash 1 35)
                             (ash (* 32 (+ 300 r)) 37) (ash 0 51) (ash 1 61)))
  (let ((x (rnd 500)) (y (rnd 380)) (w (+ 8 (rnd 100))) (h (+ 8 (rnd 50))) (u (rnd 20)) (v (rnd 10)))
    (gs-write *g* #x00 (logior 6 (ash 1 4) (ash 1 8)))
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
     ;; random local memory, through one transfer of all of it, dispatched before the measured part
     (gs-write *g* #x50 (logior (ash 0 32) (ash 16 48) (ash 0 56)))
     (gs-write *g* #x51 0)
     (gs-write *g* #x52 (logior 1024 (ash 1024 32)))
     (gs-write *g* #x53 0)
     (dotimes (i 524288) (gs-hwreg *g* (logior (ash (rnd32) 32) (rnd32))))
     (sync)
     (gsvk-clut-put *g*)
     (context)
     (let ((d0 (gsvk-dispatches)) (x0 (gsvk-xfer-dispatches)) (c0 (gsvk-xfer-chunks)) (b0 (gsvk-batches))
           (l0 (gsvk-clut-loads)) (t0 (gsm-xfers *g*)) (n0 (gsvk-xfer-declined)) (page 99))
       (declare (type u64 d0 x0 c0 b0 l0 t0 n0) (type u32 page))
       ;; A
       (dotimes (i 120)
         (unless (= (mod i 5) 4) (setq page (+ page 1)))
         (some-transfer page))
       ;; B
       (dotimes (r 40) (round-b r))
       ;; C
       (dotimes (i 10)
         (let ((psm (case (mod i 5) (0 #x00) (1 #x01) (2 #x02) (3 #x13) (t #x14))))
           (transfer psm (+ 400 i) 0 0 (page-w psm) (page-h psm) 1)))
       ;; D
       (dotimes (i 32) (transfer #x00 450 0 i 64 1 0))
       (transfer #x00 450 0 10 64 2 0)
       ;; E
       (transfer-bw #x00 460 16 0 0 64 1 0)
       (transfer-bw #x00 460 16 0 1024 64 1 0)
       (check)
       (host-write-string "transfers ") (host-write-udec (- (gsm-xfers *g*) t0))
       (host-write-string ", dispatches ") (host-write-udec (- (gsvk-dispatches) d0))
       (host-write-string " (") (host-write-udec (- (gsvk-xfer-dispatches) x0))
       (host-write-string " of the transfers' ") (host-write-udec (- (gsvk-xfer-chunks) c0))
       (host-write-string " chunks, ") (host-write-udec (- (gsvk-clut-loads) l0))
       (host-write-string " CLUT loads, ") (host-write-udec (- (gsvk-batches) b0))
       (host-write-string " batches), declined ") (host-write-udec (- (gsvk-xfer-declined) n0))
       (host-newline))
     (present-close))))
