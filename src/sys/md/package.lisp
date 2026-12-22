;;;; package.lisp - the SYS.MD package: the Sega Mega Drive (Genesis), its hardware around its 68000.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The Mega Drive (src/sys/md/README.md): its clocks (sched.lisp), the
;;;; cartridge (cart.lisp), the picture (present.lisp), the VDP (vdp.lisp) and
;;;; its lines' picture (render.lisp), the I/O chip and the pads (io.lisp),
;;;; the YM2612's timers (ym.lisp), the memory map under the 68000 with its
;;;; bus cycles (mem.lisp), power on (boot.lisp) and the run loop
;;;; (loop.lisp). The CPU is src/isa/m68k's m68000 on the machine's bus (the
;;;; m68k-bus switch).

(defpackage :sys.md
  (:use :cl :core :lib :isa.m68k :isa.z80 :dev.audio.sn76489)
  (:export
    ;; the machine and its clocks (sched.lisp, loop.lisp, boot.lisp, z80bus.lisp)
    #:*cpu* #:*z80* #:*insns* #:*z80-insns* #:*frames* #:*frame-done* #:*md-stop* #:*frame-limit* #:*insn-limit*
    #:*pal* #:*overseas* #:md-power-on #:md-run #:md-clock-usec #:md-cycles #:z80-catch-up
    ;; the cartridge (cart.lisp)
    #:cart-load #:cart-say #:cart-save-load #:cart-save #:header-regions #:*rom-size* #:*saves*
    ;; the VDP (vdp.lisp, render.lisp)
    #:*vline* #:*vreg* #:vdp-ctrl-write #:vdp-data-write #:vdp-data-read #:vdp-status-read #:vdp-hv-read
    ;; the I/O chip, the PSG and the YM2612 (io.lisp, psg.lisp, ym.lisp)
    #:pad-set #:*pad* #:port-read #:psg-write #:ym-read #:ym-write #:*audio-on*
    ;; memory (mem.lisp)
    #:md-read8 #:md-read16 #:md-write8 #:md-write16 #:md-peek16 #:*unmapped*
    ;; the picture (present.lisp, show.lisp)
    #:md-size #:*hash-every* #:md-frame-hash #:md-show #:screen-pixel))
