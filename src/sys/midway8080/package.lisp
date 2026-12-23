;;;; package.lisp - the SYS.MIDWAY8080 package: Midway 8080 B&W arcade board.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :sys.midway8080
  (:use :cl :core :lib :isa.z80)
  (:export
    #:*cpu* #:*cycles* #:*insns* #:*frames* #:*mw-stop* #:*frame-limit* #:*insn-limit*
    #:*scanline* #:*rom-size* #:*shift-reg* #:*shift-off*
    #:*sound1* #:*sound2* #:*watchdog-kicks* #:*overlay*
    #:+rom+ #:+ram+
    #:mw-clock-usec #:mw-power-on #:mw-step #:mw-run
    #:mw-peek8 #:mw-pad-set #:mw-dip-set #:mw-latch-picture #:*screen*
    #:*audio-on* #:*audio-samples* #:*audio-nonzero*
    #:mw-rom-load #:mw-rom-load-bytes
    #:mw-size #:screen-pixel #:mw-frame-hash #:mw-show #:*hash-every*))
