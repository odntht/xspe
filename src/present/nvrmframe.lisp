;;;; nvrmframe.lisp - what Linux gives the raw NVIDIA presenter, nvframe.lisp (XSPE_GPU=nvrm).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A machine's 3D clears and draws are not run by the card here: the CPU draws them (swraster.lisp; nvrmsw.lisp says
;;;; why). PRESENT-NV-CLEAR and PRESENT-NV-DRAW stay for the tests and for the 3D class to come.

(in-package :gpucard)
(define-cards (0 :hostisa.nvrm))

(in-package :present)

(defmacro nv-label () "nvrm")
(defconstant +nv-kinds+ (logior +work-compute+ +work-3d+))
;; the workspace, block 1: the channel's own words end at #x3000, and #x40000 asked for make one of #x43000
(defconstant +nv-workspace-bytes+ #x40000)
(defconstant +nv-kern-off+ #x3400 "a caller's kernel (3 KiB)")
(defconstant +nv-cb0-off+ #x4000 "constant buffer 0 (1 KiB)")
(defconstant +nv-qring-off+ #x8000 "the ring of 16 batches (16 KiB)")
(defconstant +nv-staging-bytes+ 0 "no block of its own: the workspace's end")
(defconstant +nv-buf-off+ #xC000)
(defconstant +nv-buf-cap+ #x34000 "208 KiB")
;; the presenter's own kernels: a block of their own. In its first 64 KiB, so that none crosses a 4 GiB boundary: Pascal's
;; QMD gives 32 bits of the address, SET_PROGRAM_REGION the rest
(defconstant +nv-heap-bytes+ #x10000)
(defconstant +nv-fill-off+ 0)
(defconstant +nv-blit-off+ #x1000)
(defconstant +nv-tri-off+ #x2000)

(defun nv-draws-status () (present-nv-sw-status) nil)
