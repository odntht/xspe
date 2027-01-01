;;;; gsspan.lisp - a host to local transfer's words into the upload buffer in one copy, across chunks and frames
;; SPDX-License-Identifier: GPL-3.0-or-later
;;
;; The GS's transfer words are held as 64-bit words (src/sys/ps2/gsqueue.lisp, GV-BUF) and copied into the upload
;; buffer by one HOST-VKP-PUT-SPAN64 a dispatch (XQ-DISPATCH), each word's low half first. The presenter is
;; opened as the PS2 opens it, its upload buffer never read back (mode 16): device memory the host writes where
;; the device has resizable BAR. Run with that buffer in chunks of 32 MB (--vk-upload-chunk), and again in host
;; memory (--vk-upload-host), with two or more frames in flight; both print the same:
;;   A. HOST-VKP-PUT-SPAN64 itself: random 64-bit words from an odd word of the span put at a page's upload
;;      room, uploaded (PRESENT-RASTER-UPLOAD) and read back: each the two 32-bit words it holds, low first;
;;      a span past its end puts nothing;
;;   B. 12 frames of two 24-bit transfers of 1024 x 496 pixels (248 pages, 190464 words each), the frame ending
;;      (the picture made, the frame ended) in the middle of the first, at a word that leaves a pixel's bits
;;      held: its chunks go to the next frame's part of the upload buffer, 36 MB over the run, across its chunks;
;;      the device's memory then equals the reference's word for word.
;; Lowered with the unix and vulkan resolutes and run on the real device (gpu.cmake); prints SKIP without one
;; or without shaderInt64 and shaderFloat64.

(defpackage :present-gsspan-test
  (:use :cl :core :isa.gs :present :gsvk))

(in-package :present-gsspan-test)

(declaim (type gsm *g*) (type u32 *seed*) (type (simple-array (unsigned-byte 8) (512)) *newer*)
         (type (simple-array (unsigned-byte 64) (524288)) *span*))
(defvar *g* (make-gsm))
(defparameter *seed* #xA54FF53A)
(defvar *newer* (make-array 512 :element-type '(unsigned-byte 8) :initial-element 0))
(defvar *span* (make-array 524288 :element-type '(unsigned-byte 64) :initial-element 0))

(defun rnd (n)
  (declare (type u32 n))
  (setq *seed* (wrap 32 (+ (* *seed* 1664525) 1013904223)))
  (if (= n 0) 0 (mod (ash *seed* -8) n)))

(defun rnd32 () (logior (ash (rnd 65536) 16) (rnd 65536)))

;;; ---- the hooks: both store; what only the reference writes goes up -----------------------------------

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

;;; ---- A: the copy itself --------------------------------------------------------------------------------

(defun span-check ()
  "1024 random words from word 4097 of the span put as page 7, and a span past its end put as page 8 over
   page 8's words; both read back"
  (dotimes (i 524288) (setf (aref *span* i) (logior (ash (rnd32) 32) (rnd32))))
  (let ((at (present-raster-upload-begin 1024 2)))
    (host-vkp-put-span64 at *span* 4097 1024)
    (present-raster-upload 0 14 1024 2 at))
  (let ((at (present-raster-upload-begin 1024 2)))
    ;; the room's words first, as the machine's page 8 holds them; then a span that does not fit: nothing put
    (dotimes (i 2048) (host-vkp-put32 (+ at (* 4 i)) (aref (gsm-mem *g*) (+ (* 8 2048) i))))
    (host-vkp-put-span64 at *span* 523265 1024)
    (present-raster-upload 0 16 1024 2 at))
  (gsvk-read 7 2)
  (let ((apart 0) (kept 0))
    (declare (type u32 apart kept))
    (dotimes (i 1024)
      (let ((w (aref *span* (+ 4097 i))))
        (unless (and (= (gsvk-word (* 2 i)) (ldb (byte 32 0) w)) (= (gsvk-word (+ (* 2 i) 1)) (ldb (byte 32 32) w)))
          (setq apart (+ apart 1)))))
    (dotimes (i 2048)
      (when (= (gsvk-word (+ 2048 i)) (aref (gsm-mem *g*) (+ (* 8 2048) i))) (setq kept (+ kept 1))))
    (host-write-string "A: words put apart from the span's ") (host-write-udec apart)
    (host-write-string ", words of a page kept by a span past its end ") (host-write-udec kept) (host-newline))
  ;; the machine's pages 7 and 8 as the device's now
  (let ((m (gsm-mem *g*)))
    (dotimes (i 2048)
      (let ((w (aref *span* (+ 4097 (ash i -1)))))
        (setf (aref m (+ (* 7 2048) i)) (if (= (logand i 1) 0) (ldb (byte 32 0) w) (ldb (byte 32 32) w)))))))

;;; ---- B: transfers across frames ------------------------------------------------------------------------

(defun begin-24 (page)
  "a 24-bit transfer of 1024 x 496 pixels into a buffer 1024 wide at PAGE"
  (declare (type u32 page))
  (gs-write *g* #x50 (logior (ash (* 32 page) 32) (ash 16 48) (ash #x01 56)))
  (gs-write *g* #x51 0)
  (gs-write *g* #x52 (logior 1024 (ash 496 32)))
  (gs-write *g* #x53 0))

(defun send (n)
  (declare (type u32 n))
  (dotimes (i n) (gs-hwreg *g* (logior (ash (rnd32) 32) (rnd32)))))

(defun frame-end ()
  "the picture of the 64 x 32 display made, the queued primitives drawn, the frame ended"
  (sync)
  (let ((image (gsvk-picture *g* 64 32)))
    (gsvk-flush)
    (present-frame-end *present* image)))

(define-entry main "main" ()
  (cond
    ((/= (present-open 64 32 (logior 2 16)) 0)
     (host-write-string "SKIP: no Vulkan device") (host-newline))
    ((or (= (host-vkp-shader-int64) 0) (= (host-vkp-shader-float64) 0))
     (host-write-string "SKIP: the device has no shaderInt64 or no shaderFloat64") (host-newline)
     (present-close))
    ((/= (gsvk-open) 0)
     (host-write-string "the GS's memory on the device was not opened") (host-newline)
     (present-close))
    (t
     (gs-reset *g*)
     (gs-priv-write *g* #x0000 1 64)                                       ; PMODE: circuit 1
     (gs-priv-write *g* #x0070 (logior 0 (ash 1 9) (ash 0 15)) 64)         ; DISPFB1: page 0, 64 wide, PSMCT32
     (gs-priv-write *g* #x0080 (logior (ash 63 32) (ash 31 44)) 64)       ; DISPLAY1: 64 x 32
     (let ((n (host-vkp-in-flight)))                                         ; the count is the host's
       (host-write-string "frames in flight in 2..8: ")
       (host-write-string (if (and (>= n 2) (<= n 8)) "yes" "no")) (host-newline))
     (let ((m (gsm-mem *g*))) (dotimes (i 1048576) (setf (aref m i) (rnd32))))
     (dotimes (p 512) (setf (aref *newer* p) 1))
     (sync)
     (span-check)
     (let ((x0 (gsvk-xfer-dispatches)) (c0 (gsvk-xfer-chunks)) (t0 (gsm-xfers *g*)))
       (declare (type u64 x0 c0 t0))
       (dotimes (k 12)
         ;; 3 words hold 8 pixels: a cut at 3 j + 1 words leaves 16 bits of a pixel held
         (begin-24 0)
         (send (+ 1 (* 3 (+ 20000 (* 1000 k)))))
         (frame-end)
         (send (- 190464 (+ 1 (* 3 (+ 20000 (* 1000 k))))))
         (begin-24 256)
         (send 190464))
       (frame-end)
       (sync)
       (gsvk-read 0 512)
       (let ((apart 0) (m (gsm-mem *g*)))
         (declare (type u32 apart))
         (dotimes (i 1048576) (unless (= (gsvk-word i) (aref m i)) (setq apart (+ apart 1))))
         (host-write-string "B: words apart from the reference's ") (host-write-udec apart) (host-newline))
       (host-write-string "B: transfers ") (host-write-udec (- (gsm-xfers *g*) t0))
       (host-write-string ", dispatches ") (host-write-udec (- (gsvk-xfer-dispatches) x0))
       (host-write-string " of their ") (host-write-udec (- (gsvk-xfer-chunks) c0)) (host-write-string " chunks")
       (host-newline))
     (present-close))))
