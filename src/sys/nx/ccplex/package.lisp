;;;; package.lisp - the SYS.NX.CCPLEX package: the T210's four Cortex-A57s on the SoC's bus (lle).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :sys.nx.ccplex
  (:use :cl :core :lib :isa.a64 :dev :dev.irq.gic :sys.nx :sys.nx.soc)
  (:export #:+ccplex-cores+ #:*ccplex* #:*ccplex-insns* #:ccplex-reset #:ccplex-step #:ccplex-say-core #:ccplex-say-summary))
