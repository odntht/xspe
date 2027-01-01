;;;; gshashlater.lisp - the device's picture hashed once its frame has run, not waited for
;; SPDX-License-Identifier: GPL-3.0-or-later
;;
;; --frame-hashes on the PS2's --gs gpu (src/sys/ps2/show.lisp) asks for each picture's hash without a wait
;; (src/sys/ps2/gsqueue.lisp, GSVK-PICTURE-HASH-LATER; tools/ctil/resolute/vulkan/present.c, host_vkp_hash_later):
;; the frame copies the picture into its slot's area of the write-back buffer, and the device layer hashes the
;; copy when that slot's fence is next waited for. Eight frames, two hash banks, each a GS frame buffer of
;; pixels of their own (a transfer) shown as the picture: after each frame's end, the hashes made by then
;; (none of the last two frames: their fences were not waited for) are taken, in the frames' order, each the
;; FNV-1a the CPU makes of that frame's picture (GS-DISPLAY-PIXEL, as src/sys/ps2/present.lisp does). Frame 5
;; is hashed at once instead (GSVK-PICTURE-HASH: its wait makes the hashes before it), and frame 6 asks twice
;; (the second is refused: one copy a frame). Then GSVK-HASHES-SETTLE makes the last ones. Lowered with the
;; unix and vulkan resolutes and run on the real device (gpu.cmake); prints SKIP without one or without
;; shaderInt64.

(defpackage :present-gshashlater-test
  (:use :cl :core :isa.gs :present :gsvk))

(in-package :present-gshashlater-test)

(declaim (type gsm *g*) (type (simple-array (unsigned-byte 8) (512)) *newer*)
         (type (simple-array (unsigned-byte 64) (8)) *want*) (type (simple-array (unsigned-byte 32) (8)) *asked*)
         (type (unsigned-byte 32) *asked-n* *taken*))
(defvar *g* (make-gsm))
(defvar *newer* (make-array 512 :element-type '(unsigned-byte 8) :initial-element 0))
(defvar *want* (make-array 8 :element-type '(unsigned-byte 64) :initial-element 0))   ; each frame's CPU hash
(defvar *asked* (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0))  ; the frames deferred, in order
(defparameter *asked-n* 0)
(defparameter *taken* 0)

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

;;; ---- the frames -----------------------------------------------------------------------------------------

(defun pixel (k n)
  "frame K's pixel N, A8B8G8R8: every pixel its own"
  (declare (type u32 k n))
  (logand (+ (* 40503 (+ k 1)) (* n #x010307) (ash k 24)) #xFFFFFFFF))

(defun cpu-hash ()
  "the FNV-1a of GS-DISPLAY-PIXEL's 64 x 32 picture, as present.lisp makes it"
  (let ((hash #xCBF29CE484222325))
    (declare (type u64 hash))
    (dotimes (y 32)
      (dotimes (x 64)
        (let ((c (gs-display-pixel *g* x y)))
          (setq hash (wrap 64 (* (logxor hash (logior (ash (ldb (byte 8 0) c) 16) (ash (ldb (byte 8 8) c) 8)
                                                      (ldb (byte 8 16) c)))
                                 #x100000001B3))))))
    hash))

(defun say-hash (k got)
  (declare (type u32 k) (type u64 got))
  (host-write-string "  hash of frame ") (host-write-udec k) (host-write-string " ") (host-write-hex got 16)
  (if (= got (aref *want* k))
      (host-write-string ", the CPU's")
      (progn (host-write-string ", the CPU's is ") (host-write-hex (aref *want* k) 16)))
  (host-newline))

(defun take ()
  "the hashes made by now: how many, then each, in the order they were asked for"
  (host-write-string "  hashes made ") (host-write-udec (gsvk-hashes)) (host-newline)
  (loop while (> (gsvk-hashes) 0) do
    (let ((h (gsvk-hash-take)))
      (if (< *taken* *asked-n*)
          (say-hash (aref *asked* *taken*) h)
          (progn (host-write-string "  a hash no frame asked for") (host-newline)))
      (setq *taken* (+ *taken* 1))))
  nil)

(defun frame (k)
  "frame K: the 64 x 32 PSMCT32 buffer at page 0 filled by a transfer, shown by circuit 1, its hash asked for
   later (frame 5: now; frame 6: twice), the frame ended"
  (declare (type u32 k))
  (gs-write *g* #x50 (logior (ash 0 32) (ash 1 48) (ash 0 56)))
  (gs-write *g* #x51 0)
  (gs-write *g* #x52 (logior 64 (ash 32 32)))
  (gs-write *g* #x53 0)
  (dotimes (i 1024) (gs-hwreg *g* (logior (ash (pixel k (+ (* 2 i) 1)) 32) (pixel k (* 2 i)))))
  (sync)
  (setf (aref *want* k) (cpu-hash))
  (let ((image (gsvk-picture *g* 64 32)))
    (host-write-string "frame ") (host-write-udec k)
    (if (= k 5)
        (let ((h (gsvk-picture-hash image 64 32)))
          (host-write-string ": hashed now") (host-newline)
          (take)
          (say-hash k h))
        (let ((r (gsvk-picture-hash-later image 64 32)))
          (host-write-string (if (= r 0) ": asked for later" ": refused")) (host-newline)
          (when (= r 0)
            (setf (aref *asked* *asked-n*) k)
            (setq *asked-n* (+ *asked-n* 1)))
          (when (= k 6)
            (host-write-string "  asked again in the frame:")
            (host-write-string (if (= (gsvk-picture-hash-later image 64 32) 0) " taken" " refused"))
            (host-newline))))
    (present-frame-end *present* image)
    (take)))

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
     (gs-priv-write *g* #x0000 1 64)                                       ; PMODE: circuit 1
     (gs-priv-write *g* #x0070 (logior 0 (ash 1 9) (ash 0 15)) 64)         ; DISPFB1: page 0, 64 wide, PSMCT32
     (gs-priv-write *g* #x0080 (logior (ash 63 32) (ash 31 44)) 64)       ; DISPLAY1: 64 x 32
     (let ((n (host-vkp-in-flight)))                                         ; the count is the host's
       (host-write-string "frames in flight in 2..8: ")
       (host-write-string (if (and (>= n 2) (<= n 8)) "yes" "no")) (host-newline))
     (dotimes (k 8) (frame k))
     (host-write-string "settled") (host-newline)
     (gsvk-hashes-settle)
     (take)
     (present-close))))
