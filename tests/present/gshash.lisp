;;;; gshash.lisp - the device's picture hashed by the device layer: one call, the CPU's hash
;; SPDX-License-Identifier: GPL-3.0-or-later
;;
;; The PS2's picture hash (--frame-hashes, the run's summary) of a picture made on the device
;; (src/present/gsvk.lisp, GSVK-PICTURE-HASH) is the device layer's FNV-1a of the write-back buffer
;; (tools/ctil/resolute/vulkan/present.c, host_vkp_hash_rgb): one call for the picture, not a host_vkp_get a
;; pixel. Four frames, each a GS frame buffer of pixels of their own (a transfer) shown as the picture: its
;; hash, and the hash of its second row alone (an offset and a length), each against the FNV-1a the CPU makes
;; of GS-DISPLAY-PIXEL's pixels as src/sys/ps2/present.lisp does. Lowered with the unix and vulkan resolutes
;; and run on the real device (gpu.cmake); prints SKIP without one or without shaderInt64.

(defpackage :present-gshash-test
  (:use :cl :core :isa.gs :present :gsvk))

(in-package :present-gshash-test)

(declaim (type gsm *g*) (type (simple-array (unsigned-byte 8) (512)) *newer*))
(defvar *g* (make-gsm))
(defvar *newer* (make-array 512 :element-type '(unsigned-byte 8) :initial-element 0))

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

(defun cpu-hash (y0 rows)
  "the FNV-1a of rows Y0 .. Y0 + ROWS - 1 of GS-DISPLAY-PIXEL's 64-wide picture, as present.lisp makes it"
  (declare (type u32 y0 rows))
  (let ((hash #xCBF29CE484222325))
    (declare (type u64 hash))
    (dotimes (y rows)
      (dotimes (x 64)
        (let ((c (gs-display-pixel *g* x (+ y0 y))))
          (setq hash (wrap 64 (* (logxor hash (logior (ash (ldb (byte 8 0) c) 16) (ash (ldb (byte 8 8) c) 8)
                                                      (ldb (byte 8 16) c)))
                                 #x100000001B3))))))
    hash))

(defun say-hash (what got want)
  (declare (type u64 got want))
  (host-write-string what) (host-write-hex got 16)
  (host-write-string (if (= got want) ", the CPU's" ", the CPU's is "))
  (unless (= got want) (host-write-hex want 16))
  (host-newline))

(defun frame (k)
  "frame K: the 64 x 32 PSMCT32 buffer at page 0 filled by a transfer, shown by circuit 1, hashed, the frame ended"
  (declare (type u32 k))
  (gs-write *g* #x50 (logior (ash 0 32) (ash 1 48) (ash 0 56)))
  (gs-write *g* #x51 0)
  (gs-write *g* #x52 (logior 64 (ash 32 32)))
  (gs-write *g* #x53 0)
  (dotimes (i 1024) (gs-hwreg *g* (logior (ash (pixel k (+ (* 2 i) 1)) 32) (pixel k (* 2 i)))))
  (sync)
  (let ((image (gsvk-picture *g* 64 32)))
    (host-write-string "frame ") (host-write-udec k) (host-newline)
    (say-hash "  picture hash " (gsvk-picture-hash image 64 32) (cpu-hash 0 32))
    ;; the write-back buffer holds the picture: its second row alone
    (say-hash "  row 1 hash " (host-vkp-hash-rgb (* 4 64) 64) (cpu-hash 1 1))
    (present-frame-end *present* image)))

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
     (dotimes (k 4) (frame k))
     (present-close))))
