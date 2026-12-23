;;;; package.lisp - the ISA.PSXGPU package: the PS1's GPU (GP0/GP1 commands) described as an ISA.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :isa.psxgpu
  (:use :cl :core)
  (:export
    ;; the machine (state.lisp)
    #:gpu #:make-gpu #:gpu-p #:gpu-vram #:gpu-gfx #:gpu-stat #:gpu-fifo #:gpu-count #:gpu-need
    #:gpu-mode #:gpu-irq #:gpu-draws #:gpu-pixels #:gpu-flips #:gpu-work
    #:gpu-disp-x #:gpu-disp-y #:gpu-hr1 #:gpu-hr2 #:gpu-vr1 #:gpu-vr2 #:gpu-dmode
    #:gpu-drawing #:gpu-drawn #:gpu-written #:gpu-reset #:gpu-status #:gpu-display-width #:gpu-display-height #:gpu-pal-p #:gpu-24bit-p
    #:gpu-display-enabled-p #:gpu-vram-hash
    #:+gpu-vram-words+ #:vram-ref #:vram-set
    ;; the commands (defgpu.lisp, gp0.lisp, gp1.lisp)
    #:*gp0-trace* #:defgp0 #:gp0-words #:gp0-execute #:gp0-write #:gp1-write #:gpu-read #:gp0-command-name
    ;; the reference rasterizer (raster.lisp)
    #:raster-triangle #:raster-line #:raster-rect #:raster-fill #:raster-copy
    #:gpu-dither #:gpu-blend
    ;; a primitive by its rules (prim.lisp, pixel.lisp)
    #:prim #:make-prim #:px-take #:do-px-draws #:*px-draws*
    ;; the RGB of a pixel (present, tests)
    #:vram-rgb #:display-rgb))
