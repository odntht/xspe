;;;; loops.lisp - the pixel's rules (rules.lisp) as loops over a line of pixels (src/core/pixelloops.lisp).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The kit's build writes out what this defines (src/sys/n64/machine.cmake, XSPE_MACHINE_LOOPS).

(in-package :isa.rdp)

(define-pixel-loops rdp-loops rdp-pixel :pixel (x y mask step keep st w zin attr) :wide (mask))
