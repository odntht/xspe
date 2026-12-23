;;;; d3dkmtframe.lisp - what Windows gives the raw NVIDIA presenter, nvframe.lisp (XSPE_GPU=d3dkmt_nv).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :gpucard)
(define-cards (0 :hostisa.d3dkmt.nv))

(in-package :present)

(defmacro nv-label () "d3dkmt_nv")
(defconstant +nv-kinds+ +work-compute+ "the 3D class was never tried on this channel")
;; the workspace, block 1: 64 KiB asked for make one of 128 KiB
(defconstant +nv-workspace-bytes+ #x10000)
(defconstant +nv-kern-off+ #x0400 "a caller's kernel (3 KiB)")
(defconstant +nv-cb0-off+ #x1000 "constant buffer 0 (512 bytes)")
(defconstant +nv-qring-off+ #x6000 "the ring of 16 batches (16 KiB)")
;; UNVERIFIED: a lock of an allocation over 64 KiB gives 64 KiB alone, so no block is larger
(defconstant +nv-staging-bytes+ #x10000)
(defconstant +nv-buf-off+ #xA000 "in the workspace, when the staging buffer has no block of its own")
(defconstant +nv-buf-cap+ #x6000 "24 KiB")
;; the presenter's own kernels lie in the workspace
(defconstant +nv-heap-bytes+ 0)
(defconstant +nv-fill-off+ 0)
(defconstant +nv-blit-off+ #x4000 "2 KiB")
(defconstant +nv-tri-off+ #x4800 "6 KiB")

(defun nv-draws-status () nil)

;; a machine's clears and draws are the card's here
(defun present-clear (p gfx)
  (declare (type present p) (type gfx gfx))
  (present-nv-clear p gfx)
  nil)
(defun present-draw (p gfx)
  (declare (type present p) (type gfx gfx))
  (present-nv-draw p gfx)
  nil)
(defun present-skip (p reason)
  (declare (type present p) (type u32 reason))
  (present-nv-skip p reason)
  nil)
