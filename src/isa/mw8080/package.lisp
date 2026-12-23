;;;; package.lisp - the ISA.MW8080 package: the picture of Midway's 8080 boards, as instructions.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :isa.mw8080
  (:use :cl :core)
  (:export #:screen #:make-screen #:screen-memory #:screen-x #:screen-y #:screen-rgb #:screen-insn #:screen-step #:screen-pixel
           #:+screen-steps+ #:+screen-width+ #:+screen-height+ #:+screen-bytes+))
