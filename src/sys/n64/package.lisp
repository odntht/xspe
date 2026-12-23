;;;; package.lisp - the SYS.N64 package: the Nintendo 64's hardware around its CPU, RSP and RDP.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :sys.n64
  (:use :cl :core :lib :isa.mips :isa.rdp)
  (:export
    ;; the machine and its clock (sched.lisp, loop.lisp)
    #:*cpu* #:*rsp* #:*rdp* #:*now* #:*insns* #:*frames* #:*cpi* #:*n64-stop* #:*frame-limit*
    #:*insn-limit* #:+cpu-hz+ #:*trace-at* #:*trace-left* #:*idle-skip* #:*idle-skips* #:*idle-insns*
    #:*rsp-idle-skips* #:*rsp-idle-insns*
    #:n64-run #:n64-reset #:run-events
    ;; interrupts (mi.lisp)
    #:mi-raise #:mi-clear #:+mi-sp+ #:+mi-si+ #:+mi-ai+ #:+mi-vi+ #:+mi-pi+ #:+mi-dp+ #:*mi-intr* #:*mi-mask*
    #:*mi-mode*
    ;; memory (rdram.lisp, bus.lisp)
    #:*rdram-size* #:+dmem+ #:+imem+ #:+rom-base+ #:+pif-rom+ #:+pif-ram+ #:bus-read32 #:bus-write32
    ;; the cartridge (cart.lisp)
    #:cart-load #:*rom-size* #:*cic* #:*tv* #:*save-type* #:cart-crc1 #:cart-entry #:cart-say
    #:cart-resolve
    ;; power on, boot, saves (boot.lisp, save.lisp)
    #:n64-power-on #:n64-hle-boot #:n64-load-pif #:n64-saves-open #:n64-saves-flush #:*rsp-insns*
    ;; the picture (present.lisp)
    #:n64-frame-hash #:n64-vi-shot #:n64-show #:n64-show-close #:*hash-every* #:*present-every*
    ;; audio (interfaces.lisp)
    #:*audio-on*
    ;; for the HLE of RSP tasks (src/sys/n64/gfx): the SP and DP registers, the task's event
    #:*rsp-hle* #:rsp-hle-start #:rsp-hle-booted #:rsp-hle-finish #:rsp-break
    #:*sp-status* #:*sp-mem-addr* #:*sp-dram-addr* #:*sp-rd-len* #:*sp-wr-len*
    #:*dpc-start* #:*dpc-end* #:*dpc-current* #:*dpc-status* #:*dp-capture* #:dp-capture
    #:sched-in #:ev-sp-task #:mi-update #:sp-dma-written #:rsp-hle-event
    ;; the RSP on its own thread (rspthr.lisp)
    #:*rsp-thread* #:*rsp-windows* #:+rsp-window+ #:rsp-thread-start #:rsp-threaded-p #:rsp-windowed-p
    #:*rsp-turns* #:*rsp-given* #:*rsp-edge*
    ;; the RSP on an SPU (rspspu.lisp)
    #:rsp-spu-open #:rsp-spu-close))
