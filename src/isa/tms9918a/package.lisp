;;;; package.lisp - the ISA.TMS9918A package: the picture of Texas Instruments' video display processor, as instructions.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :isa.tms9918a
  (:use :cl :core)
  (:export #:vdp #:make-vdp #:vdp-insn #:vdp-step #:+vdp-steps+ #:+graphics-1+ #:+graphics-2+ #:+multicolour+ #:+text+ #:+blank+ #:+bars+))
