;;;; sched.lisp - the Mega Drive's clocks: the master clock, the 68000's bus cycles, the VDP's lines, the frames, the 68000's interrupt level.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; [GENSOFT] "System": the master clock of an NTSC console is 53.693175 MHz
;;;; (a PAL one's 53.203424 MHz); the 68000 runs at a seventh of it, the Z80
;;;; at a fifteenth. The machine counts master clocks in *NOW* (lib's event
;;;; slots, src/lib/sched.lisp). [MDVDP] "Timing": a line is 3420 master
;;;; clocks in both of the VDP's widths; a frame is 262 lines on NTSC, 313 on
;;;; PAL.
;;;;
;;;; The 68000 has no cycle model yet (src/isa/m68k/README.md). Each of its
;;;; bus cycles is 4 of its clocks, 28 master clocks [MC68000UM]
;;;; *(unverified)*, and the memory map (mem.lisp) moves the clock by that
;;;; much at each access, so time is the bus's cycles: an instruction's
;;;; internal cycles (a MULU's, a DIVU's, a shift's per bit) are not counted,
;;;; a gap the README names. Nothing runs ahead of the CPU: the VDP's lines
;;;; are events at their master clock (vdp.lisp), run when an access passes
;;;; them.
;;;;
;;;; The 68000's interrupt level is the highest the VDP asserts that its
;;;; register enables: 6 the vertical interrupt, 4 the horizontal one
;;;; [GENSOFT] "VDP" *(unverified: read from memory)*. Level 2, the
;;;; external one (a pad port's TH pin), is not described.

(in-package :sys.md)

;; where each memory sits in guest memory
(defconstant +ram+ #x00010000)          ; 64 KiB, the 68000's work RAM at FF0000h
(defconstant +zram+ #x00020000)         ; 8 KiB, the Z80's RAM at A00000h
(defconstant +vram+ #x00030000)         ; 64 KiB, the VDP's VRAM, its words big-endian
(defconstant +cram+ #x00040000)         ; 64 words, the colours
(defconstant +vsram+ #x00040100)        ; 40 words, the vertical scroll (64 kept)
(defconstant +sram+ #x02000000)         ; up to 64 KiB, a cartridge's battery RAM, then what the save file has past it
(defconstant +screen+ #x00080000)       ; 320 x 240 pixels, 16 bits each: the colour (BGR333) and the shade
(defconstant +rom+ #x01000000)          ; up to 4 MiB, the cartridge's ROM

(defconstant +line-clocks+ 3420)        ; master clocks a line
(defconstant +bus-clocks+ 28)           ; master clocks a 68000 bus cycle: 4 clocks of 7

(declaim (type m68k *cpu*))
(defvar *cpu* (make-m68k))

(declaim (type u64 *insns* *frames* *frame-limit* *insn-limit*)
         (type u8 *md-stop* *frame-done* *pal* *overseas*))
(defparameter *insns* 0)                ; instructions run (the summary's)
(defparameter *frames* 0)               ; frames ended (the VBlank's start)
(defparameter *frame-limit* 0)          ; 0: none (machine-run sets it)
(defparameter *insn-limit* 0)
(defparameter *md-stop* 0)              ; 1: a limit ended the run; 2: the program cannot go on
(defparameter *frame-done* 0)           ; 1: a frame ended (vdp.lisp); the run loop clears it
(defparameter *pal* 0)                  ; 1: a PAL console (the version register's bit 6, 313 lines)
(defparameter *overseas* 1)             ; 1: an export console (the version register's bit 7)

;; the events: a line's start (its counters and interrupts, its picture) and its HBlank's start (vdp.lisp)
(defconstant ev-line 0)
(defconstant ev-hblank 1)
(define-event-slots ev-count 2 run-event)

(defun md-clock-usec ()
  "the machine's time in microseconds: an NTSC master clock is 1/53.693175 of one, a PAL one 1/53.203424"
  (if (= *pal* 1) (floor (* *now* 1000000) 53203424) (floor (* *now* 1000000) 53693175)))

(defun md-cycles (n)
  "N master clocks pass (a bus cycle, a DMA's halt): the events due by then run"
  (declare (type u64 n))
  (setq *now* (+ *now* n))
  (when (>= *now* *next-event*)
    (run-events))
  nil)
