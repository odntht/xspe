;;;; sched.lisp - Midway 8080 B&W arcade board timing, memory layout and shared state.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; CPU clock: 1.996800 MHz (19.968 MHz master / 10), 262 scanlines/frame,
;;;; 127 cycles/scanline (~33,274 cycles/frame, ~60.01 Hz).
;;;; Raster interrupts (IM 0):
;;;;   scanline  96 -> RST 1 (opcode CFh -> vector 0008h)
;;;;   scanline 224 -> RST 2 (opcode D7h -> vector 0010h, VBlank)
;;;; Portrait display: 224 x 256 (VRAM 256 x 224 rotated 90 degrees CCW).

(in-package :sys.midway8080)

(defconstant +cpu-hz+ 1996800)
(defconstant +cycles-per-line+ 127)
(defconstant +lines-per-frame+ 262)
(defconstant +irq-mid-line+ 96)
(defconstant +irq-vbl-line+ 224)
(defconstant +screen-w+ 224)
(defconstant +screen-h+ 256)

;; Guest flat-memory regions (well below stage-base 60000000h)
(defconstant +rom+    #x00000000)       ; 8 KiB Program ROM (0000h-1FFFh)
(defconstant +ram+    #x00002000)       ; 8 KiB Work RAM (000h-3FFh) + 1-bpp VRAM (400h-1FFFh)

(declaim (type z80 *cpu*))
(defvar *cpu* (make-z80))

(declaim (type u64 *cycles* *insns* *frames* *frame-limit* *insn-limit* *watchdog-kicks*)
         (type u32 *rom-size*)
         (type u16 *scanline* *line-cycles* *shift-reg*)
         (type u8 *mw-stop* *frame-done* *shift-off* *sound1* *sound2* *overlay*))

(defparameter *cycles* 0)
(defparameter *insns* 0)
(defparameter *frames* 0)
(defparameter *frame-limit* 0)
(defparameter *insn-limit* 0)
(defparameter *watchdog-kicks* 0)
(defparameter *rom-size* 0)
(defparameter *scanline* 0)
(defparameter *line-cycles* 0)
(defparameter *shift-reg* 0)
(defparameter *shift-off* 0)
(defparameter *mw-stop* 0)
(defparameter *frame-done* 0)
(defparameter *sound1* 0)
(defparameter *sound2* 0)
(defparameter *overlay* 0)              ; 0 = pure B&W, 1 = classic horizontal colour-gel overlay

(defun mw-clock-usec ()
  "machine time in microseconds (1.996800 MHz clock)"
  (floor (* *cycles* 1000000) +cpu-hz+))
