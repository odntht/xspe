;;;; package.lisp - the ISA.SCANOUT package: a frame buffer in memory, scanned out by a display controller, as instructions.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :isa.scanout
  (:use :cl :core)
  (:export #:scan #:make-scan #:scan-insn #:scan-step #:scan-words #:+scan-steps+ #:+scan-room+
           #:+blank+ #:+xrgb8888+ #:+rgb565+ #:+rgb444+))
