;;;; package.lisp - the SYS.NES package: the Nintendo Entertainment System (the Famicom), an NTSC console.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The NES (src/sys/nes/README.md): its clocks (sched.lisp), the cartridge and its
;;;; mapper (cart.lisp), the 2C02 PPU (ppu.lisp), the 2A03's APU (apu.lisp), the
;;;; controllers (pad.lisp), the memory map under the CPU with its bus cycles and
;;;; the sprite DMA (mem.lisp), the picture (present.lisp), power on and reset
;;;; (boot.lisp) and the run loop (loop.lisp). The CPU is src/isa/m6502's
;;;; rp2a03 on the machine's bus (XSPE_M6502_BUS), as the Atari 2600's 6507 is.

(defpackage :sys.nes
  (:use :cl :core :lib :isa.m6502)
  (:export
    ;; the machine and its clocks (sched.lisp, loop.lisp, boot.lisp)
    #:*cpu* #:*cycles* #:*master* #:*insns* #:*frames* #:*frame-done* #:*nes-stop* #:*frame-limit* #:*insn-limit*
    #:*tv* #:tv-set
    #:nes-power-on #:nes-reset #:nes-run #:nes-clock-usec
    ;; memory (mem.lisp)
    #:nes-peek8 #:*bus* #:m6502-bus-read8 #:m6502-bus-write8 #:m6502-bus-peek8 #:m6502-bus-idle
    ;; the cartridge (cart.lisp)
    #:cart-load #:cart-say #:cart-save-load #:cart-save #:*saves* #:*mapper* #:*prg-size* #:*chr-size*
    ;; the PPU (ppu.lisp)
    #:*ppu-line* #:*ppu-dot* #:*ppu-ctrl* #:*ppu-mask*
    ;; the picture (present.lisp, show.lisp)
    #:+screen-size+ #:*hash-every* #:nes-frame-hash #:nes-show #:screen-pixel))
