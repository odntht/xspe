;;;; loops.lisp - the PS1 pixel's rules (pixel.lisp) as loops over a line of pixels (src/core/pixelloops.lisp).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The kit's build writes out what this defines (src/sys/ps1/machine.cmake, XSPE_MACHINE_LOOPS).

(in-package :isa.psxgpu)

(define-pixel-loops px-loops px :pixel (x y keep) :words ((unsigned-byte 64) 12))
