;;;; sched.lisp - the N64's clock: PClock cycles, the devices' event slots, the machine's processors.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; From [AETHER64] include/aether64/scheduler.h, src/core/scheduler.c and
;;;; include/aether64/n64.h. Time is counted in the VR4300's pipeline clock
;;;; (PClock, 93.75 MHz) in *NOW*; the CPU moves it on, *CPI* cycles an
;;;; instruction (1, as [AETHER64]'s interpreter counts a step without
;;;; stalls). A device that does something at a time of its own (the VI's
;;;; next line, the end of a PI or SI DMA, a cartridge bus write going out,
;;;; the AI's buffer running out) keeps one slot: the cycle of its next
;;;; event, or none (src/lib/sched.lisp's slots, which the PS1 and the
;;;; GameCube share). *NEXT-EVENT* is the earliest; RUN-EVENTS runs every
;;;; event due once the CPU has reached it (RUN-EVENT, loop.lisp, dispatches
;;;; it), each with *NOW* at
;;;; its own deadline (so that events that arm themselves again do not
;;;; drift when the CPU overshoots), then *NOW* back where the CPU is.
;;;; COP0's Count and Compare are the CPU's own (vr4300-count, src/isa/mips),
;;;; not a slot here. The RCP's clock (62.5 MHz) is 2/3 of PClock.
;;;;
;;;; A run is the same for the same cartridge and input: the machine has
;;;; no other clock (what --deterministic means here).
;;;;
;;;; LLE only: nothing.

(in-package :sys.n64)

(defconstant +cpu-hz+ 93750000)         ; PClock [AETHER64] r4300.h CPU_CLOCK_HZ

;;; ---- the processors -------------------------------------------------------------------------

;; The VR4300 and the RSP are two models of the one MIPS description
;; (src/isa/mips, models vr4300 and rsp), each with the description's
;; state; the RDP is src/isa/rdp's (src/sys/n64/README.md, the contract).
(declaim (type mips *cpu* *rsp*) (type isa.rdp::rdpx *rdp*))
(defvar *cpu* (make-mips))
(defvar *rsp* (make-mips))
(defvar *rdp* (isa.rdp::make-rdpx))

(declaim (type u64 *insns* *frames* *frame-limit* *insn-limit*)
         (type u32 *cpi*) (type u8 *n64-stop*))
(defparameter *cpi* 1)                 ; PClock cycles an instruction
(defparameter *insns* 0)
(defparameter *frames* 0)              ; vertical periods the VI completed
(defparameter *frame-limit* 0)         ; 0: none
(defparameter *insn-limit* 0)          ; 0: none
(defparameter *n64-stop* 0)            ; 1: the run ends at a limit; 3 a fault of the CPU's; 4 one that was said where it was

;;; ---- events ------------------------------------------------------------------------------------

(defconstant ev-vi-line 0)              ; the VI finished a line
(defconstant ev-pi-dma 1)               ; a PI DMA completed
(defconstant ev-pi-io 2)                ; a CPU write to the cartridge bus has gone out
(defconstant ev-si-dma 3)               ; an SI DMA completed
(defconstant ev-ai-buffer 4)            ; the AI finished playing its buffer
(defconstant ev-sp-task 5)              ; an RSP task done in HLE ends (src/sys/n64/gfx)
(define-event-slots ev-count 6 run-event)
