;;;; showgen.lisp - backend-neutral PS2 picture display through the presenter (Metal, future WebGPU).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Loaded by the binary only (XSPE_MACHINE_MAIN) when XSPE_GPU is not
;;;; Vulkan: presents the CPU GS display buffer via PRESENT-VIDEO-MODE,
;;;; PRESENT-PICTURE, PRESENT-PICTURE-GUEST, and PRESENT-SHOW, and refuses
;;;; --gs gpu cleanly until a GPU GS shader pair lands for the active host.

(in-package :sys.ps2)

(declaim (type u8 *gs-mode*)
         (type u64 *gs-checks* *gs-check-words* *gs-check-pictures* *gs-check-far* *gs-pulls*))
(defparameter *gs-mode* 0)
(define-run-variables *gs-mode* *pic-cpu*)   ; the run's, as in show.lisp: a loaded state leaves them
(defparameter *gs-check-far* 0)
(defparameter *gs-pulls* 0)
(defparameter *gs-checks* 0)
(defparameter *gs-check-words* 0)
(defparameter *gs-check-pictures* 0)

(defun gs-loaded () nil)

(defun gs-open ()
  -4)

(defun gs-written (g bp bw psm x0 y0 x1 y1)
  (declare (type gsm g) (type u32 bp bw x0 y0 x1 y1) (type u8 psm) (ignore g bp bw psm x0 y0 x1 y1))
  nil)

(defun gs-reading (g bp bw psm x0 y0 x1 y1)
  (declare (type gsm g) (type u32 bp bw x0 y0 x1 y1) (type u8 psm) (ignore g bp bw psm x0 y0 x1 y1))
  nil)

(defun gs-drawn-elsewhere (g)
  (declare (type gsm g) (ignore g))
  0)

(defun gs-transfer-begun (g)
  (declare (type gsm g) (ignore g))
  nil)

(defun gs-transfer-word (g value)
  (declare (type gsm g) (type u64 value) (ignore g value))
  nil)

(defun gs-want-all () nil)
(defun gs-pull () nil)

(defun ps2-show ()
  "Show the CPU-rendered GS picture through the backend-neutral presenter"
  (ps2-video-mode)
  (when (= (present:present-picture *pic-w* *pic-h*) 1)
    (present:present-picture-guest *pic-buf*)
    (present:present-show))
  nil)

(defun ps2-frame-hash ()
  *pic-hash*)

(defun ps2-gs-summary ()
  nil)
