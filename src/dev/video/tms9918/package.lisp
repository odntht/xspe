;;;; package.lisp - the DEV.VIDEO.TMS9918 package: Texas Instruments TMS9918A VDP.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :dev.video.tms9918
  (:use :cl :core :lib)
  (:export
    #:+tms-w+ #:+tms-h+
    #:*tms-vram* #:*tms-regs* #:*tms-addr* #:*tms-latch* #:*tms-latch-hi*
    #:*tms-read-buf* #:*tms-status* #:*tms-palette*
    #:tms-reset #:tms-read-data #:tms-write-data #:tms-read-status #:tms-write-ctrl
    #:tms-irq-p #:tms-vblank #:tms-line #:tms-rows #:tms-pixel))
