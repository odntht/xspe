;;;; rspturnsrun.lisp - rspturns.lisp as a program of its own, in a build without host threads (lower_n64_rspturns).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.n64)

(define-entry main "main" ()
  (setq *fmt-verbose* 0)
  (n64-power-on)
  (turns-main)
  0)
