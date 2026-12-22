;;;; main.lisp - the Game Boy Advance as a program: load a cartridge, start it where the BIOS's boot ends, run it a frame at a time.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The GBA's part of the emulator binary of XSPE_MACHINE=gba (src/sys/gba/
;;;; README.md); the shared options, the run loop and save states are the run
;;;; interface's (src/run/machine.lisp), the functions it calls that the DS has
;;;; too src/sys/gbads/runmain.lisp's (loaded after this file). IMAGE is a ROM
;;;; image (.gba). A frame is 228 lines of 1232 cycles at 16.777216 MHz:
;;;; 59.7275 frames a second of the guest's clock. The window is the screen,
;;;; 240 x 160.

(defpackage :sys.gba.main
  (:use :cl :core :lib :isa.a32 :sys.gbads :sys.gba :run))

(in-package :sys.gba.main)

(declaim (type u64 *opt-state-hash* *opt-hashes*))
(defparameter *opt-state-hash* 0)
(defparameter *opt-hashes* 0)

(define-machine-options "IMAGE: a GBA ROM image (.gba)"
  (:flag "--saves" *opt-saves* "the cartridge's save memory in a file: FS-ROOT/gba/<game code>.sav")
  (:flag "--frame-hashes" *opt-hashes* "say each frame's hash (its pixels)")
  (:flag "--state-hash" *opt-state-hash* "at the end: a hash of the CPU's registers and of the work RAMs"))

(defconstant +board-hz+ +cpu-hz+)

(defun board-state-hash ()
  "the CPU's registers, EWRAM and IWRAM, by 64-bit words (FNV-1a's step)"
  (let ((h +gfx-fnv-offset+) (c *cpu*) (a +ewram-base+))
    (declare (type u64 h a))
    (dotimes (i 15) (setq h (gfx-mix h (aref (arm-r c) i))))
    (setq h (gfx-mix h (arm-pc c)))
    (setq h (gfx-mix h (arm-cpsr c)))
    (loop while (< a (+ +ewram-base+ +ewram-size+))
          do (setq h (gfx-mix h (mem-read 64 a :le)))
             (setq a (+ a 8)))
    (setq a +iwram-base+)
    (loop while (< a (+ +iwram-base+ +iwram-size+))
          do (setq h (gfx-mix h (mem-read 64 a :le)))
             (setq a (+ a 8)))
    h))

;; the options are the run's, not the machine's state, and *TRAIL-SAID* is SAY-TRAIL's own. Version 2 has the Game
;; Boy's four sound channels (src/dev/audio/psg), which the states before it lack; version 3 has a trail of runs of
;; instructions (src/sys/gbads/cpu.lisp), where version 2 had one of addresses; version 4 has the cycles of each
;; region's accesses (*ACCESS-COSTS*), where version 3 had the cartridge's wait states; version 5 has the 2D engine's
;; AGB (src/isa/nds2d/state.lisp); version 6 has what the CPU's multiplies took beyond their least (ARM-IDLE) and how far
;; the cartridge's prefetch unit is (bus.lisp)
(define-state :packages (:dev.audio.psg :sys.gbads :sys.gba) :variables (*state-version*)
              :except (*opt-hashes* *opt-state-hash* *trail-said*))
(define-state-version 6)

(defun machine-size () (+ 240 (* 65536 160)))
(defun machine-title-id () (title-word-code sys.gba::*gamecode*))
(defun board-load () (gba-load-cart *opt-image*))
