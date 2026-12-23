;;;; package.lisp - the ISA.MC6847 package: the picture of Motorola's video display generator, as instructions.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :isa.mc6847
  (:use :cl :core)
  (:export #:vdg #:make-vdg #:vdg-memory #:vdg-palette #:vdg-base #:vdg-x #:vdg-y #:vdg-rgb #:vdg-program #:vdg-steps
           #:vdg-step #:vdg-insn #:vdg-assemble #:+vdg-steps+ #:+vdg-width+ #:+vdg-height+ #:*vdg-colours* #:vdg-colour))
