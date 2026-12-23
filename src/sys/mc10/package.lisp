;;;; package.lisp - the SYS.MC10 package: TRS-80 MC-10 Micro Color Computer.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :sys.mc10
  (:use :cl :core :lib :isa.m6800)
  (:export
    #:+iram+ #:+ram+ #:+rom+ #:+screen-w+ #:+screen-h+
    #:*cpu* #:*cycles* #:*insns* #:*frames* #:*frame-limit* #:*insn-limit*
    #:*scanline* #:*mc10-stop* #:*frame-done* #:*entry-addr* #:*rom-size*
    #:*vdg-latch* #:vdg-pins #:*sound-bit* #:*tcsr* #:*timer-cnt* #:*timer-ocr*
    #:*hash-every* #:*audio-on* #:*audio-samples* #:*audio-nonzero*
    #:vdg-pixel #:mc10-read8 #:mc10-write8 #:mc10-clock-usec
    #:mc10-load #:mc10-power-on #:mc10-step #:mc10-run
    #:mc10-size #:mc10-frame-hash #:mc10-show #:mc10-frame))
