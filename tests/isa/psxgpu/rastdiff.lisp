;;;; rastdiff.lisp - the GP0 commands and the reference rasterizer against xps1emu's GPU.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The random command stream rastdiff.c generated (loaded before this file
;;;; as rastcases.lisp, with the VRAM hashes xps1emu's gpu.c and
;;;; gpu_raster.c gave at each checkpoint) runs through GP0-WRITE; at each
;;;; checkpoint (a word FFFFFFFFh) all of VRAM is hashed and compared
;;;; (psxgpu_rastdiff: ctil --eval with run.lisp calling main;
;;;; lower_psxgpu_rastdiff: the same as C).

(in-package :isa.psxgpu)

(declaim (type prim *rd-gpu*))
(defvar *rd-gpu* (make-prim))

(define-entry main "main" ()
  (let ((g *rd-gpu*) (k 0) (bad 0))
    (declare (type u32 k bad))
    (gpu-reset g)
    (dotimes (i +rd-nwords+)
      (let ((w (aref *rd-words* i)))
        (if (= w #xFFFFFFFF)
            (let ((h (gpu-vram-hash g 0 0 1024 512)))
              (unless (= h (aref *rd-hashes* k))
                (setq bad (+ bad 1))
                (host-write-string "checkpoint ")
                (host-write-udec k)
                (host-write-string " differs at word ")
                (host-write-udec i)
                (host-newline))
              (setq k (+ k 1)))
            (gp0-write g w))))
    (host-write-string "checkpoints ")
    (host-write-udec k)
    (host-write-string ", differing ")
    (host-write-udec bad)
    (host-write-string ", primitives drawn ")
    (host-write-udec (gpu-draws g))
    (host-newline)))
#-ctil (main)
