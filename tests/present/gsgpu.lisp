;; the GS's local memory on the device (src/present/gsvk.lisp) against the reference's (src/isa/gs): all 4 MiB
;; filled by one transfer, then rounds of random host to local transfers (every format, sizes, places,
;; widths, their words cut into pieces queued apart), local to local copies and sprites the reference
;; draws (their pages marked and uploaded, as src/sys/ps2/show.lisp does), and pictures of random display
;; settings (both circuits, their merge, every display format, the two fields of interlaced frame mode)
;; made on the device. At each checkpoint the device's memory is read back and compared with the
;; reference's word for word, and each picture pixel for pixel with GS-DISPLAY-PIXEL's. Lowered with the
;; unix and vulkan resolutes and run on the real device (gpu.cmake); prints SKIP without one or without
;; shaderInt64.

(defpackage :present-gsgpu-test
  (:use :cl :core :isa.gs :present :gsvk))

(in-package :present-gsgpu-test)

(declaim (type gsm *g*) (type u32 *seed*) (type (simple-array (unsigned-byte 8) (512)) *newer*)
         (type (simple-array (unsigned-byte 32) (1048576)) *rb*))
(defvar *g* (make-gsm))
(defparameter *seed* #x6A09E667)
(defvar *newer* (make-array 512 :element-type '(unsigned-byte 8) :initial-element 0))
(defvar *rb* (make-array 1048576 :element-type '(unsigned-byte 32) :initial-element 0))

(defun rnd (n)
  "a pseudo-random number below N (a 32-bit LCG, the high bits)"
  (declare (type u32 n))
  (setq *seed* (wrap 32 (+ (* *seed* 1664525) 1013904223)))
  (if (= n 0) 0 (mod (ash *seed* -8) n)))

(defun rnd32 () (logior (ash (rnd 65536) 16) (rnd 65536)))

(defun any-psm ()
  "one of the 13 formats"
  (case (rnd 13) (0 #x00) (1 #x01) (2 #x02) (3 #x0A) (4 #x13) (5 #x14) (6 #x1B) (7 #x24) (8 #x2C) (9 #x30)
    (10 #x31) (11 #x32) (t #x3A)))

(defun display-psm ()
  "a format a display circuit may read: the colour ones and, as the reference reads them too, the depth ones"
  (case (rnd 8) (0 #x00) (1 #x01) (2 #x02) (3 #x0A) (4 #x30) (5 #x31) (6 #x32) (t #x3A)))

;;; ---- the hooks, as the machine's binary has them -----------------------------------------------------

(defun gs-written (g bp bw psm x0 y0 x1 y1)
  (declare (type gsm g) (type u32 bp bw x0 y0 x1 y1) (type u8 psm) (ignorable g))
  (let* ((pw (if (or (= psm #x13) (= psm #x14)) 128 64))
         (ph (case psm ((#x02 #x0A #x32 #x3A #x13) 64) (#x14 128) (t 32)))
         (across (if (= pw 128) (ash bw -1) bw)) (base (ash bp -5)) (two (/= (logand bp 31) 0)))
    (loop for py from (floor y0 ph) to (floor y1 ph) do
      (loop for px from (floor x0 pw) to (floor x1 pw) do
        (let ((p (logand (+ base (* py across) px) 511)))
          (setf (aref *newer* p) 1)
          (when two (setf (aref *newer* (logand (+ p 1) 511)) 1))))))
  nil)

(defun gs-transfer-begun (g)
  "a host to local transfer: its words to the device, or, when the device does not take it, its pixels marked"
  (declare (type gsm g))
  (let ((bb (aref (gsm-reg g) #x50)) (pos (aref (gsm-reg g) #x51)) (reg (aref (gsm-reg g) #x52)))
    (unless (= (gsvk-xfer-begin bb pos reg) 0)
      (let* ((dbp (gsf bb 32 14)) (dbw (gsf bb 48 6)) (dpsm (gsf bb 56 6)) (dx (gsf pos 32 11)) (dy (gsf pos 48 11))
             (w (gsf reg 0 12)) (h (gsf reg 32 12))
             (w0 (min w (- 2048 dx))) (h0 (min h (- 2048 dy))) (w1 (- (min w 2048) w0)) (h1 (- (min h 2048) h0)))
        (gs-written g dbp dbw dpsm dx dy (+ dx w0 -1) (+ dy h0 -1))
        (when (> w1 0) (gs-written g dbp dbw dpsm 0 dy (- w1 1) (+ dy h0 -1)))
        (when (> h1 0) (gs-written g dbp dbw dpsm dx 0 (+ dx w0 -1) (- h1 1)))
        (when (and (> w1 0) (> h1 0)) (gs-written g dbp dbw dpsm 0 0 (- w1 1) (- h1 1))))))
  nil)

(defun gs-transfer-word (g value)
  (declare (type gsm g) (type u64 value) (ignorable g))
  (gsvk-xfer-word value)
  nil)

(defun sync ()
  "the marked pages up, runs together"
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

;;; ---- what the GS is given -----------------------------------------------------------------------------

(defun transfer (psm bp bw dx dy w h extra cut)
  "a host to local transfer of random data, W x H pixels of PSM at (DX, DY), EXTRA words past its end; CUT
   1: its held pixels queued every few words, as a picture or an upload in the middle of a transfer does"
  (declare (type u32 psm bp bw dx dy w h extra cut))
  (gs-write *g* #x50 (logior (ash bp 32) (ash bw 48) (ash psm 56)))
  (gs-write *g* #x51 (logior (ash dx 32) (ash dy 48)))
  (gs-write *g* #x52 (logior w (ash h 32)))
  (gs-write *g* #x53 0)
  (let ((words (+ extra (floor (+ (* w h (gs-psm-bits psm)) 63) 64))))
    (dotimes (i words)
      (gs-hwreg *g* (logior (ash (rnd32) 32) (rnd32)))
      (when (and (= cut 1) (= (rnd 7) 0))
        (gsvk-xfer-flush)))))

(defun local-copy ()
  "a local to local transfer of a random rectangle between random buffers of one format"
  (let* ((psm (case (rnd 4) (0 #x00) (1 #x02) (2 #x13) (t #x14))) (w (+ 1 (rnd 40))) (h (+ 1 (rnd 40))))
    (gs-write *g* #x50 (logior (rnd 16384) (ash (+ 1 (rnd 8)) 16) (ash psm 24)
                               (ash (rnd 16384) 32) (ash (+ 1 (rnd 8)) 48) (ash psm 56)))
    (gs-write *g* #x51 (logior (rnd 2048) (ash (rnd 2048) 16) (ash (rnd 2048) 32) (ash (rnd 2048) 48)))
    (gs-write *g* #x52 (logior w (ash h 32)))
    (gs-write *g* #x53 2)))

(defun sprite ()
  "an untextured sprite the reference draws into a random frame buffer"
  (let ((psm (case (rnd 4) (0 #x00) (1 #x01) (2 #x02) (t #x0A))) (x (rnd 1000)) (y (rnd 1000)))
    (gs-write *g* #x1A 1)                                                       ; PRMODECONT: PRIM's attributes
    (gs-write *g* #x4C (logior (rnd 512) (ash (+ 1 (rnd 16)) 16) (ash psm 24))) ; FRAME_1
    (gs-write *g* #x40 (logior 0 (ash 2047 16) (ash 0 32) (ash 2047 48)))       ; SCISSOR_1
    (gs-write *g* #x47 0) (gs-write *g* #x18 0) (gs-write *g* #x00 6)           ; TEST_1, XYOFFSET_1, PRIM sprite
    (gs-write *g* #x01 (rnd32))                                                 ; RGBAQ
    (gs-write *g* #x05 (logior (* 16 x) (ash (* 16 y) 16)))
    (gs-write *g* #x05 (logior (* 16 (+ x 1 (rnd 60))) (ash (* 16 (+ y 1 (rnd 60))) 16)))))

;;; ---- the checks ---------------------------------------------------------------------------------------

(defun check (k)
  "the device's memory against the reference's -> the words that differ"
  (declare (type u32 k))
  (sync)
  (gsvk-read 0 512)
  (gsvk-get-span *rb* 0 0 1048576)
  (let ((n 0) (first 0) (m (gsm-mem *g*)))
    (declare (type u32 n first))
    (dotimes (i 1048576)
      (unless (= (aref *rb* i) (aref m i))
        (when (= n 0) (setq first i))
        (setq n (+ n 1))))
    (host-write-string "memory ") (host-write-udec k)
    (if (= n 0)
        (host-write-string ": equal")
        (progn (host-write-string ": ") (host-write-udec n) (host-write-string " words differ, the first ")
               (host-write-hex first 5) (host-write-string " device ") (host-write-hex (aref *rb* first) 8)
               (host-write-string " reference ") (host-write-hex (aref m first) 8)))
    (host-newline)
    n))

(defun picture (k)
  "random display settings, the device's picture against GS-DISPLAY-PIXEL's -> the pixels that differ"
  (declare (type u32 k))
  (let* ((w (+ 16 (rnd 200))) (h (+ 16 (rnd 120)))
         (pmode (logior (+ 1 (rnd 3)) (ash (rnd 2) 5) (ash (rnd 256) 8))))
    (gs-priv-write *g* #x0000 pmode 64)
    (dotimes (c 2)
      ;; DISPFB1 at #x70, DISPFB2 at #x90; DISPLAY1 and 2 sixteen bytes after each
      (gs-priv-write *g* (+ #x70 (* 32 c)) (logior (rnd 512) (ash (+ 1 (rnd 16)) 9) (ash (display-psm) 15)
                                                  (ash (rnd 2048) 32) (ash (rnd 2048) 43))
                     64)
      (gs-priv-write *g* (+ #x80 (* 32 c)) (logior (ash (- w 1) 32) (ash (- h 1) 44)) 64))
    (sync)
    (let ((image (gsvk-picture *g* w h)) (n 0))
      (declare (type u32 n))
      (present-frame *present*)
      (host-vkp-read-image image w h 0 4)
      (present-flush *present*)
      (host-vkp-wait)
      (dotimes (y h)
        (dotimes (x w)
          (let ((p (host-vkp-get (* 4 (+ x (* y w))) 4)) (c (gs-display-pixel *g* x y)))
            (unless (= (logand p #xFFFFFF) (logand c #xFFFFFF))
              (setq n (+ n 1))))))
      (host-write-string "picture ") (host-write-udec k)
      (if (= n 0) (host-write-string ": equal") (progn (host-write-string ": ") (host-write-udec n) (host-write-string " pixels differ")))
      (host-newline)
      n)))

(define-entry main "main" ()
  (cond
    ((/= (present-open 64 32 2) 0)
     (host-write-string "SKIP: no Vulkan device") (host-newline))
    ((= (host-vkp-shader-int64) 0)
     (host-write-string "SKIP: the device has no shaderInt64") (host-newline)
     (present-close))
    ((/= (gsvk-open) 0)
     (host-write-string "the GS's memory on the device was not opened") (host-newline)
     (present-close))
    (t
     (gs-reset *g*)
     ;; all of local memory, in one transfer of 1024 x 1024 PSMCT32 pixels
     (transfer #x00 0 16 0 0 1024 1024 0 0)
     (check 0)
     (dotimes (round 4)
       (dotimes (i 120)
         (case (rnd 8)
           ((0 1 2 3 4)
            ;; most within their buffer's width, which the device takes; one in five anywhere, which it may not
            (let* ((psm (any-psm)) (big (= (rnd 10) 0)) (bw (+ 2 (* 2 (rnd 10))))
                   (w (+ 1 (rnd (if big 300 48)))) (h (+ 1 (rnd (if big 200 48))))
                   (wide (* 64 bw))
                   (dx (if (or (= (rnd 5) 0) (> w wide)) (rnd 2048) (rnd (+ 1 (- wide w))))))
              (transfer psm (rnd 16384) bw dx (rnd 1900) w h (rnd 3) (rnd 2))))
           (5 (local-copy))
           (t (sprite))))
       (check (+ round 1))
       (picture (+ round 1)))
     ;; interlaced frame mode (SMODE2 INT 1, FFMD 1): a field's rows on every other line, line doubled,
     ;; the even field (CSR.FIELD 0) then the odd one, a line lower
     (gs-priv-write *g* #x0020 3 64)
     (picture 5)
     (gs-vsync *g*)
     (picture 6)
     (gs-priv-write *g* #x0020 0 64)
     (host-write-string "dispatches ") (host-write-udec (gsvk-dispatches))
     (host-write-string ", transfers declined ") (host-write-udec (gsvk-xfer-declined))
     (host-write-string ", pages uploaded ") (host-write-udec (gsvk-uploaded-pages)) (host-newline)
     (present-close))))
