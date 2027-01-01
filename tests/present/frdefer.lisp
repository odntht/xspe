;;;; frdefer.lisp - headless frames not waited for at their end: the next one records while the device runs it
;; SPDX-License-Identifier: GPL-3.0-or-later
;;
;; The device layer runs several frames in flight offscreen too (tools/ctil/resolute/vulkan/present.c,
;; host_vkp_frame_end): a frame's end submits it and returns, and the slot's next frame_begin, a read
;; (host_vkp_wait) or a reader of the shown frame's pixels (host_vkp_pixel, host_vkp_dump) waits for it. Eight
;; frames, each a GS frame buffer of one colour sent by a transfer and shown as the picture
;; (src/sys/ps2/gsqueue.lisp, GSVK-PICTURE), end one after another; after the fourth and the eighth the shown
;; frame's pixels are read: each is the colour of the last frame ended, not of one before it. Lowered with the
;; unix and vulkan resolutes and run on the real device (gpu.cmake); prints SKIP without one or without
;; shaderInt64.

(defpackage :present-frdefer-test
  (:use :cl :core :isa.gs :present :gsvk))

(in-package :present-frdefer-test)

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

(defun colour (k)
  "frame K's colour, A8B8G8R8"
  (declare (type u32 k))
  (logior (* 30 (+ k 1)) (ash (- 255 (* 20 k)) 8) (ash (logand (* 77 k) 255) 16)))

(defun frame (k)
  "frame K: the 64 x 32 PSMCT32 buffer at page 0 filled with its colour, shown by circuit 1, the frame ended"
  (declare (type u32 k))
  (gs-write *g* #x50 (logior (ash 0 32) (ash 1 48) (ash 0 56)))
  (gs-write *g* #x51 0)
  (gs-write *g* #x52 (logior 64 (ash 32 32)))
  (gs-write *g* #x53 0)
  (let ((c (colour k)))
    (dotimes (i 1024) (gs-hwreg *g* (logior (ash c 32) c))))
  (sync)
  (present-frame-end *present* (gsvk-picture *g* 64 32)))

(defun shown (k)
  "the shown frame's pixels against frame K's colour"
  (declare (type u32 k))
  (let ((apart 0) (c (colour k)))
    (declare (type u32 apart))
    (dotimes (y 32)
      (dotimes (x 64)
        (let ((p (host-vkp-pixel x y)))
          ;; R G B A from the top byte
          (unless (= (ash p -8) (logior (ash (logand c 255) 16) (ash (logand (ash c -8) 255) 8) (logand (ash c -16) 255)))
            (setq apart (+ apart 1))))))
    (host-write-string "after frame ") (host-write-udec k) (host-write-string ": pixels apart from its colour ")
    (host-write-udec apart) (host-newline))
  nil)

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
     (dotimes (k 4) (frame k))
     (shown 3)
     (dotimes (k 4) (frame (+ k 4)))
     (shown 7)
     (present-close))))
