;;;; gspages.lisp - the pages of a primitive listed once each, and the reason a batch is drawn by its lowest page
;; SPDX-License-Identifier: GPL-3.0-or-later
;;
;; GSVK-DRAW and BATCH-ADMIT (src/present/gsvk.lisp) list each primitive's pages (GSVK-PAGE-MARK) and check
;; only those, not all 512. Here:
;;   A. GSVK-PAGE-MARK against GSVK-PAGES-OF on 4000 random rectangles of random buffers (bases within a page
;;      and past page 511, every format's page size, two rectangles into one array): the same pages marked,
;;      each listed once, and GSVK-PAGES-CLEAR leaves none;
;;   B. a primitive that samples a page the batch writes (page 0) and writes a page the batch reaches through
;;      another buffer (pages 4 and 5): the batch is drawn for the sampled page, the lower one;
;;   C. the other way round: another buffer at page 0, the sampled page at 5: drawn for the two buffers.
;; Each reason is the one a sweep of the pages in order finds first, whatever list holds the page. The
;; device's memory is then compared with the reference's word for word. Lowered with the unix and vulkan
;; resolutes and run on the real device (gpu.cmake); prints SKIP without one or without shaderInt64 and
;; shaderFloat64.

(defpackage :present-gspages-test
  (:use :cl :core :isa.gs :present :gsvk))

(in-package :present-gspages-test)

(declaim (type gsm *g*) (type u32 *seed*) (type (simple-array (unsigned-byte 8) (512)) *newer* *a* *b* *seen*)
         (type (simple-array (unsigned-byte 32) (512)) *pl*) (type (simple-array (unsigned-byte 64) (2)) *last*))
(defvar *g* (make-gsm))
(defparameter *seed* #x2545F491)
(defvar *newer* (make-array 512 :element-type '(unsigned-byte 8) :initial-element 0))
(defvar *a* (make-array 512 :element-type '(unsigned-byte 8) :initial-element 0))
(defvar *b* (make-array 512 :element-type '(unsigned-byte 8) :initial-element 0))
(defvar *seen* (make-array 512 :element-type '(unsigned-byte 8) :initial-element 0))
(defvar *pl* (make-array 512 :element-type '(unsigned-byte 32) :initial-element 0))
(defvar *last* (make-array 2 :element-type '(unsigned-byte 64) :initial-element 0))  ; the reasons' counts

(defun rnd (n)
  (declare (type u32 n))
  (setq *seed* (wrap 32 (+ (* *seed* 1664525) 1013904223)))
  (if (= n 0) 0 (mod (ash *seed* -8) n)))

(defun rnd32 () (logior (ash (rnd 65536) 16) (rnd 65536)))

;;; ---- A: the page lists ---------------------------------------------------------------------------------

(defun rnd-psm ()
  (let ((k (rnd 11)))
    (case k (0 #x00) (1 #x01) (2 #x02) (3 #x0A) (4 #x13) (5 #x14) (6 #x30) (7 #x31) (8 #x32) (9 #x3A) (t #x1B))))

(defun mark-one (n)
  "a random rectangle of a random buffer marked in *A* by GSVK-PAGES-OF and in *B* and *PL* (after its first
   N) by GSVK-PAGE-MARK -> the new count"
  (declare (type u32 n))
  (let* ((bp (rnd 16384)) (bw (+ 1 (rnd 63))) (psm (rnd-psm))
         (x0 (rnd 2048)) (y0 (rnd 2048)) (x1 (+ x0 (rnd (- 2048 x0)))) (y1 (+ y0 (rnd (min 300 (- 2048 y0))))))
    (declare (type u32 bp bw x0 y0 x1 y1))
    (gsvk-pages-of *a* bp bw psm x0 y0 x1 y1 1)
    (gsvk-page-mark *b* *pl* n bp bw psm x0 y0 x1 y1)))

(defun page-lists ()
  (let ((apart 0) (twice 0) (left 0) (seen *seen*))
    (declare (type u32 apart twice left))
    (dotimes (i 4000)
      (dotimes (p 512) (setf (aref *a* p) 0 (aref seen p) 0))
      (let* ((n (mark-one 0)) (m (if (= (logand i 1) 1) (mark-one n) n)) (on 0))
        (declare (type u32 n m on))
        (dotimes (p 512)
          (unless (= (aref *a* p) (aref *b* p)) (setq apart (+ apart 1)))
          (when (= (aref *a* p) 1) (setq on (+ on 1))))
        (dotimes (j m)
          (let ((p (aref *pl* j)))
            (when (= (aref seen p) 1) (setq twice (+ twice 1)))
            (setf (aref seen p) 1)))
        (unless (= on m) (setq apart (+ apart 1)))
        (gsvk-pages-clear *b* *pl* m)
        (dotimes (p 512) (unless (= (aref *b* p) 0) (setq left (+ left 1))))
        ;; cleared or not, the next rectangle's marks start from none
        (dotimes (p 512) (setf (aref *b* p) 0))))
    (host-write-string "page lists: 4000 rectangles, pages apart from GSVK-PAGES-OF's ") (host-write-udec apart)
    (host-write-string ", listed twice ") (host-write-udec twice)
    (host-write-string ", left after clearing ") (host-write-udec left) (host-newline))
  nil)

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

;;; ---- B and C: the reason of the lowest page ------------------------------------------------------------

(defun context (fbw)
  "context 1, 640 x 448: a PSMCT32 frame at page 0, FBW wide, and a PSMZ24 depth buffer at page 140, the depth
   test ALWAYS, depth written; no blending"
  (declare (type u32 fbw))
  (gs-write *g* #x1A 1) (gs-write *g* #x18 (logior (ash 2048 4) (ash (ash 2048 4) 32)))
  (gs-write *g* #x40 (logior 0 (ash 639 16) (ash 0 32) (ash 447 48)))
  (gs-write *g* #x46 1) (gs-write *g* #x4A 0) (gs-write *g* #x22 0) (gs-write *g* #x49 0) (gs-write *g* #x45 0)
  (gs-write *g* #x4C (logior 0 (ash fbw 16) (ash #x00 24)))
  (gs-write *g* #x4E (logior 140 (ash 1 24)))
  (gs-write *g* #x47 (logior (ash 1 16) (ash 1 17))))

(defun xy (x y)
  (declare (type u32 x y))
  (gs-write *g* #x05 (logior (* 16 (+ 2048 x)) (ash (* 16 (+ 2048 y)) 16) (ash #x8000 32))))

(defun flat-sprite (x0 x1)
  "an untextured sprite over pixels X0 to X1, rows 4 to 20"
  (declare (type u32 x0 x1))
  (gs-write *g* #x00 (logior 6 (ash 1 6)))
  (gs-write *g* #x01 (logior (rnd #x1000000) (ash #x80 24) (ash #x3F800000 32)))
  (xy x0 4) (xy x1 20))

(defun textured-sprite (tbp x0 x1)
  "a sprite over pixels X0 to X1, rows 4 to 20, of texel (0, 0) at its centre throughout (no float step moves
   it) of the 8 x 8 PSMCT32 texture at block TBP (one page), decal, clamped, nearest"
  (declare (type u32 tbp x0 x1))
  (gs-write *g* #x06 (logior tbp (ash 10 14) (ash #x00 20) (ash 3 26) (ash 3 30) (ash 1 34) (ash 1 35)))
  (gs-write *g* #x14 0) (gs-write *g* #x08 (logior 1 (ash 1 2)))
  (gs-write *g* #x00 (logior 6 (ash 1 4) (ash 1 6) (ash 1 8)))
  (gs-write *g* #x01 #x80808080)
  (gs-write *g* #x03 (logior 8 (ash 8 16))) (xy x0 4)
  (gs-write *g* #x03 (logior 8 (ash 8 16))) (xy x1 20))

(defun reasons (what)
  "the batches drawn for a sampled page and for two buffers since the last call, said after WHAT"
  (let ((s (gsvk-batch-why 8)) (k (gsvk-batch-why 9)))
    (declare (type u64 s k))
    (host-write-string what) (host-write-string ": batches drawn for a page sampled and written ")
    (host-write-udec (- s (aref *last* 0))) (host-write-string ", for a page reached through two buffers ")
    (host-write-udec (- k (aref *last* 1))) (host-newline)
    (setf (aref *last* 0) s (aref *last* 1) k))
  nil)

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
     (page-lists)
     (gs-reset *g*)
     ;; random local memory, through one transfer of all of it
     (gs-write *g* #x50 (logior (ash 0 32) (ash 16 48) (ash 0 56)))
     (gs-write *g* #x51 0)
     (gs-write *g* #x52 (logior 1024 (ash 1024 32)))
     (gs-write *g* #x53 0)
     (dotimes (i 524288) (gs-hwreg *g* (logior (ash (rnd32) 32) (rnd32))))
     (sync)
     (gsvk-flush)
     (setf (aref *last* 0) (gsvk-batch-why 8) (aref *last* 1) (gsvk-batch-why 9))
     ;; B: the batch writes pages 0 to 5 (640 wide); then a sprite samples page 0 and writes pages 4 and 5
     ;; through a frame 512 wide: the sampled page is the lower
     (context 10) (flat-sprite 4 380)
     (context 8) (textured-sprite 0 320 380)
     (reasons "sampled page 0, two buffers from page 4")
     (gsvk-flush)
     (setf (aref *last* 0) (gsvk-batch-why 8) (aref *last* 1) (gsvk-batch-why 9))
     ;; C: the batch writes pages 0 to 5 again; then a sprite samples page 5 and writes page 0 through
     ;; the frame 512 wide: the two buffers' page is the lower
     (context 10) (flat-sprite 4 380)
     (context 8) (textured-sprite 160 4 60)
     (reasons "two buffers from page 0, sampled page 5")
     (check)
     (host-write-string "declined ") (host-write-udec (gsvk-declined)) (host-newline)
     (present-close))))
