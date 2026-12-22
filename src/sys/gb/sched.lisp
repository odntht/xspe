;;;; sched.lisp - the Game Boy's clock: dots, M-cycles, frames, and the interrupt flags.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A dot is one period of the 2^22 Hz (4194304 Hz) clock; the CPU's M-cycle is
;;;; four dots in normal speed and two in the Color's double speed [PANDOCS
;;;; "Rendering overview"]. Every device moves with the CPU's M-cycles: each bus
;;;; access of the GBSM83 is one M-cycle, and the machine's memory map steps the
;;;; devices there (mem.lisp), so a run is a function of the image and the input
;;;; alone, which is what --deterministic says.
;;;;
;;;; A frame is 154 lines of 456 dots, 70224 dots [PANDOCS "Rendering overview",
;;;; "PPU modes"]; it ends when the PPU enters line 144, the vertical blank
;;;; (ppu.lisp), or every 70224 dots while the LCD is off, so that a program with
;;;; the LCD off still ends its frames.
;;;;
;;;; The interrupts [PANDOCS "Interrupts"]: IF's five bits are set on a source's
;;;; rising edge and the CPU clears the one it serves; IE says which may be served.
;;;; The upper three bits of IF read 1 (the table of "Power-Up Sequence", $E1).

(in-package :sys.gb)

;; where each memory sits in guest memory: the cartridge, the console's RAMs, the screen
(defconstant +vram+ #x00020000)         ; 8 KiB (16 KiB on the Color: bank 1 at +8 KiB)
(defconstant +oam+ #x00030000)          ; 160 bytes
(defconstant +screen+ #x00080000)       ; 160 x 144 pixels, 16 bits each: the shade (the Color: its RGB555)
(defconstant +screen-size+ (+ 160 (* 65536 144)))   ; its width + 65536 x its height
(defconstant +wram+ #x00010000)         ; 8 KiB (32 KiB on the Color)
(defconstant +hram+ #x00030100)         ; 127 bytes
(defconstant +bootrom+ #x00070000)      ; 256 bytes (2304 on the Color)
(defconstant +cart-rom+ #x01000000)     ; up to 8 MiB
(defconstant +cart-ram+ #x02000000)     ; up to 128 KiB, then what the save file has past it (SAVE-FILE-MAX)

(defconstant +irq-vblank+ 0)
(defconstant +irq-stat+ 1)
(defconstant +irq-timer+ 2)
(defconstant +irq-serial+ 3)
(defconstant +irq-joypad+ 4)
(defconstant +frame-dots+ 70224)

(declaim (type u64 *dots* *insns* *frames* *frame-limit* *insn-limit* *off-dots*)
         (type u8 *gb-stop* *frame-done* *if* *ie* *cgb* *double*))
(defparameter *dots* 0)                 ; dots since power on: the virtual clock
(defparameter *insns* 0)                ; instructions run (the summary's)
(defparameter *frames* 0)               ; frames ended
(defparameter *frame-limit* 0)          ; 0: none (machine-run sets it)
(defparameter *insn-limit* 0)
(defparameter *gb-stop* 0)              ; 1: a limit ended the run; 2: the program cannot go on
(defparameter *frame-done* 0)           ; 1: a frame ended (ppu.lisp); the run loop clears it
(defparameter *off-dots* 0)             ; dots since the last frame while the LCD is off
(defparameter *if* 0)                   ; IF's five bits
(defparameter *ie* 0)                   ; IE, all eight bits (it is plain memory at $FFFF)
(defparameter *cgb* 0)                  ; 1: the Color, in its own mode (a Game Boy build: 0)
(defparameter *double* 0)               ; 1: the Color's double speed

(defun irq-request (bit)
  "a source's request: its IF bit set"
  (declare (type u8 bit))
  (setq *if* (logior *if* (ash 1 bit)))
  nil)

(defun frame-end ()
  "a frame ended: counted, shown and hashed (present.lisp), and FRAME-DONE for the run loop"
  (setq *frames* (wrap 64 (+ *frames* 1)) *frame-done* 1 *off-dots* 0)
  (gb-frame)
  nil)

(defun gb-clock-usec ()
  "the machine's time in microseconds: a dot is 1000000/4194304 = 15625/65536 of one"
  (floor (* *dots* 15625) 65536))
