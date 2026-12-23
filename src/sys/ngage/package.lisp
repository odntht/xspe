;;;; package.lisp - the SYS.NGAGE package: ARMv4T, 176x208 LCD, keypad, audio, Symbian E32 loader and SWI HLE.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :sys.ngage
  (:use :cl :core :lib :isa.a32 :dev.video.fbpicture)
  (:export
    ;; CPU and clock (sched.lisp, loop.lisp)
    #:*cpu* #:*now* #:*insns* #:*frames* #:*frame-limit* #:*insn-limit* #:*ngage-stop* #:*exit-code*
    #:+cpu-hz+ #:+screen-w+ #:+screen-h+ #:+device-uid+
    #:ngage-clock-usec #:ngage-reset #:ngage-boot #:ngage-run
    ;; memory & MMIO (sched.lisp, hw.lisp, bus.lisp)
    #:+sdram-base+ #:+sdram-size+ #:+vram-base+ #:+code-base+
    #:*lcd-ctrl* #:*lcd-fb-addr* #:*lcd-vbl* #:*keypad-state* #:*audio-samples*
    #:ng-read8 #:ng-read16 #:ng-read32 #:ng-write8 #:ng-write16 #:ng-write32
    #:ng-peek32 #:*ng-unmapped*
    ;; picture (present.lisp)
    #:ngage-size #:screen-pixel #:ngage-frame-hash #:ngage-show #:ngage-frame #:*hash-every*
    ;; Symbian HLE & loader (symbian.lisp, loader.lisp)
    #:*symbian-calls* #:*heap-ptr* #:*ng-entry* #:*ng-image-kind* #:*e32-uid1* #:*e32-uid3*
    #:ngage-load-bytes #:ngage-load-file))
