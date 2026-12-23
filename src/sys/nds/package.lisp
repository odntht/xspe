;;;; package.lisp - the SYS.NDS package: the Nintendo DS machine.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The DS (src/sys/nds/README.md), on the area it shares with the GBA
;;;; (src/sys/gbads, whose package this one uses: the clock, the events, the
;;;; interrupts, the run loop, the BIOS calls both have): the constants of its
;;;; board (params.lisp), its event slots, interrupt bits and the HLE ARM7's
;;;; hooks (sched.lisp), its VRAM banks (vram.lisp), its memory map under the
;;;; ARM9 (bus.lisp), the registers at 04000000h (io.lisp and the devices'
;;;; files), the card image's loader (card.lisp, key1.lisp), the direct boot
;;;; (boot.lisp) and the ARM9's CP15 and events (cpu.lisp). The HLE areas
;;;; (bios/, arm7/) are in this package too, as the Vita's HLE is in SYS.VITA;
;;;; nothing outside them depends on them: the machine calls the hooks
;;;; src/sys/gbads/board.lisp and sched.lisp declare, which they define again.

(defpackage :sys.nds
  (:use :cl :core :lib :isa.a32 :sys.gbads)
  (:export
    ;; the board (params.lisp; its clock and run are src/sys/gbads's)
    #:+bus-hz+ #:+line-cycles+ #:+frame-lines+
    ;; the VRAM as the engines see it (vram.lisp): the GPU's interface
    #:nds-vram-read #:nds-vram-write #:nds-pal-read #:nds-oam-read
    #:+vram-bga+ #:+vram-obja+ #:+vram-bgb+ #:+vram-objb+ #:+vram-lcdc+ #:+vram-tex+ #:+vram-texpal+
    #:+vram-bgexta+ #:+vram-objexta+ #:+vram-bgextb+ #:+vram-objextb+
    ;; the GPU's side (gpu.lisp)
    #:nds-gpu-io-read #:nds-gpu-io-write #:nds-gpu-line #:nds-gpu-vblank #:nds-gpu-draw #:nds-gx-fifo-wants-dma
    ;; the card (card.lisp), the GBA slot's (gbaslot.lisp), the frame (gpu.lisp), the options main.lisp gives, the
    ;; memory the state hash reads
    #:nds-load-card #:nds-load-firmware #:nds-load-gba-card #:nds-frame-hash #:*opt-watch* #:*opt-bands* #:*opt-save-size*
    #:+main-base+ #:+main-size+))
