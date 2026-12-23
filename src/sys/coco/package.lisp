;;;; package.lisp - the SYS.COCO package: TRS-80 Color Computer (MC6809 + MC6847 + dual MC6821).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :sys.coco
  (:use :cl :core :lib :isa.m6809 :dev.io.m6821)
  (:export
    #:*cpu* #:*pia0* #:*pia1*
    #:*cycles* #:*insns* #:*frames* #:*scanline*
    #:*frame-limit* #:*insn-limit* #:*coco-stop* #:*hash-every*
    #:*audio-on* #:*audio-samples* #:*audio-nonzero*
    #:*sam-vbase* #:*sam-vmode* #:*sam-allram* #:*vdg-ctrl*
    #:*entry-addr* #:*rom-size*
    #:+ram+ #:+rom+ #:+screen-w+ #:+screen-h+
    #:coco-clock-usec #:coco-size #:screen-pixel #:coco-frame-hash #:coco-show
    #:coco-power-on #:coco-step #:coco-run #:coco-peek8
    #:coco-line
    #:bin-load #:bin-load-bytes))
