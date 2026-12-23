;;;; package.lisp - the SYS.GBADS package: what the Game Boy Advance and the DS share.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; src/sys/gbads is the base area of XSPE_MACHINE=gba and nds
;;;; (XSPE_MACHINE_BASE, as src/os/orbis is the PS4's and the PS5's): the
;;;; board's clock, events and interrupts and the hooks the machine defines
;;;; again (board.lisp), the CPU's privileged state for the machine, its stop
;;;; and the run loop (cpu.lisp), the four timers (timers.lisp), the BIOS's
;;;; interrupt entry, its waits and the calls both BIOSes have (bios.lisp), and
;;;; the run interface's functions (runmain.lisp, loaded with the machine's
;;;; entry). The machine's parameters (XSPE_GBADS_PARAMS: src/sys/gba/base.lisp,
;;;; src/sys/nds/base.lisp) come right after this file. SYS.GBA and SYS.NDS use
;;;; this package: a function they define with one of its names is that hook.

(defpackage :sys.gbads
  (:use :cl :core :lib :isa.a32)
  (:export
    ;; the machine's parameters (base.lisp of each)
    #:*board-name* #:*board-cpu* #:+ev-count+ #:+irq-mask+ #:+bios-start+ #:+bios-end+ #:+bios-fetch-cycles+
    #:+insns-per-cycle+ #:+board-hz+ #:+board-cpus+ #:+ev-timer7+ #:+bios-idle-irq-cycles+ #:+bios-flags-width+ #:+bios-wait-regs+
    ;; the GBA cartridge's save memory (savemem.lisp)
    #:save-tag #:+save-none+ #:+save-sram+ #:+save-flash64+ #:+save-flash128+ #:+save-eeprom+
    #:+flash-none+ #:save-chip-bytes #:define-save-chip
    ;; the board (board.lisp)
    #:board-say #:*cpu* #:*arm7* #:running-arm #:gr #:+ev-never+ #:*cycles* #:*next-event* #:*ev-at* #:*insns* #:*frames* #:*board-stop*
    #:*frame-done* #:*halted* #:*half* #:board-schedule #:*ime* #:*ie* #:*if* #:board-irq-raise #:irq-pending-p
    #:*running-cpu* #:board-cpu-switch #:board-irq-raise-cpu #:+board-slice+ #:board-run-others #:*others-at*
    #:*irq-bank* #:*board-asleep* #:*board-slept* #:board-sleep
    #:once #:*opt-saves* #:*board-deterministic* #:+ev-timer0+ #:+irq-timer0+
    ;; the hooks the machine defines again (board.lisp)
    #:io-read #:io-write #:cpu-read #:cpu-write #:peek #:board-event #:bios-call #:bios-reset #:bios-say-summary
    #:timer-fifo
    ;; the recompiler's hooks (board.lisp): CPU-BLOCK its own, the others the machine's bus's
    #:cpu-block #:cpu-block-say #:fetch-cycles #:fetch-take #:fetch-costs #:fetch-costs-gone #:fetch-follows-p
    #:*fetching* #:fetches-idle #:fetch-took #:fetch-refill
    #:fetch-unit-cycles #:fetch-unit-walk #:fetch-unit-took #:fetch-unit-again #:fetch-unit-at #:define-access-costs #:access-cycles #:access-cycles-in-window #:*access-costs* #:code-block-p #:code-line #:code-line-address
    #:plain-memory-case #:*plain-memory* #:mem-rd #:mem-wr
    ;; the recompiler's lines of code (board.lisp)
    #:+code-lines+ #:+code-line-shift+ #:code-mark #:code-store #:code-all-changed #:code-dirty-next #:+code-none+ #:+code-all+
    #:*code-stored*
    ;; the timers (timers.lisp)
    #:timer-read #:timer-write #:timer-written #:timer-event #:timers-reset
    ;; the CPU and the run loop (cpu.lisp)
    #:cpu-mode-set #:cpu-cpsr-set #:cpu-spsr #:cpu-jump #:*cpu-trail* #:*trail-said* #:say-trail
    #:*swi-count* #:*irq-count* #:say-regs #:say-stop #:*insn-limit* #:run-events #:cpu-step #:irq-taken-p #:board-run-frame
    #:cpu-step-one #:cpu-exception
    #:cpu-due #:cpu-block-fits #:cpu-block-ran #:cpu-loop-acts-p
    ;; the BIOS's calls (bios.lisp)
    #:cr8 #:cr16 #:cr32 #:cw8 #:cw16 #:cw32 #:s32 #:bios-div #:bios-sqrt #:bios-cpu-set #:bios-bit-unpack
    #:out-start #:out-put #:bios-lz77 #:bios-huffman #:bios-run-length #:bios-unfilter
    #:*bios-src-end* #:*bios-dst-end*
    ;; the BIOS's interrupt entry, its waits' frames, IntrWait's check, and the machine's hooks for them (bios.lisp)
    #:*bios-calls* #:*bios-unknown* #:*bios-unknown-last* #:*bios-irqs* #:+bios-left-irq+ #:+bios-left-irq-return+
    #:+bios-left-swi+ #:bios-handler-slot #:bios-irq-r0 #:bios-irq-return-at #:bios-swi-return-at #:bios-flags-at
    #:bios-left #:bios-irq-enter #:bios-irq-return #:bios-wait-enter #:bios-wait-return #:intr-check
    ;; what the machine's entry gives runmain.lisp
    #:*opt-hashes* #:*opt-state-hash* #:board-power-on #:board-load #:board-load-say #:board-boot #:board-loaded
    #:board-keys-update #:board-frame-hash #:board-say-summary #:board-state-hash))
