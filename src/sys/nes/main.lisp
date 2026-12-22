;;;; main.lisp - the NES as a program: boot a cartridge, run its frames, show its screen.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The entry of the emulator binary of a NES build (XSPE_MACHINE=nes,
;;;; docs/run.md). It reads the command line, loads the cartridge (cart.lisp),
;;;; powers the console on (boot.lisp), opens the presenter at the screen's
;;;; 256 x 240 and runs a frame at a time until a limit (--frames, --insns) or the
;;;; window's close. The shared options, the run loop, the control mode and save
;;;; states are the run interface's (src/run/machine.lisp); this file is the
;;;; machine's part.

(defpackage :sys.nes.main
  (:use :cl :core :lib :isa.m6502 :sys.nes :run))

(in-package :sys.nes.main)

(declaim (type u64 *opt-hash* *opt-saves* *opt-tv*))
(defparameter *opt-hash* 0)
(defparameter *opt-saves* 0)
(defparameter *opt-tv* 1)

(define-machine-options "IMAGE: a cartridge image (.nes, iNES; NROM is described)"
  (:flag "--saves" *opt-saves* "battery RAM kept in FS-ROOT/nes/NAME.sav, NAME the image's file name (default: none kept)")
  (:number "--frame-hash" *opt-hash* "N" "print a hash of the screen every N frames (default 0: never)")
  (:number "--tv" *opt-tv* "N" "the TV standard: 1 NTSC (default), 2 PAL"))

;; the machine's state, for save states: the 2A03, the PPU, the APU, the cartridge. Version 1 has the cartridge's RAM at
;; its new place; the states before it have no version
(define-state :packages (:sys.nes) :variables (*state-version*))
(define-state-version 1)

(defun apply-options ()
  "the options that set the machine's globals (again after a state is loaded)"
  (setq *fmt-verbose* (min *opt-log* 3) *hash-every* *opt-hash* *saves* (wrap 8 *opt-saves*))
  nil)

(defun tv-refused ()
  "--tv's standard set, or its value refused (said, with the standards there are) -> an error, or 0"
  (cond ((= *opt-tv* 1) (tv-set 1) 0)
        ((= *opt-tv* 2) (tv-set 2) (say 1 "run: TV PAL: the 2A07 and the 2C07") 0)
        (t
         (say 0 "run: --tv " (udec *opt-tv*) " is no TV standard of the NES: 1 NTSC or 2 PAL")
         fmt-e-format)))

;;; ---- the run interface's hooks (src/run/machine.lisp) --------------------------------------------

(defun virtual-usec () (nes-clock-usec))

(defun machine-size () +screen-size+)
(defun machine-frames () *frames*)
(defun machine-clock () (virtual-usec))
(defun machine-insns () *insns*)
(defun machine-peek (address)
  "four bytes from ADDRESS in the CPU's space, the lowest first: --peek 0x400 gives $400-$4FF"
  (declare (type u32 address))
  (logior (nes-peek8 (logand address #xFFFF)) (ash (nes-peek8 (logand (+ address 1) #xFFFF)) 8)
          (ash (nes-peek8 (logand (+ address 2) #xFFFF)) 16) (ash (nes-peek8 (logand (+ address 3) #xFFFF)) 24)))

(defun machine-boot ()
  (apply-options)
  (let ((r (tv-refused)))
    (if (/= r 0)
        r
        (let ((r (cart-load *opt-image*)))
          (when (= r 0)
            (cart-say)
            (nes-power-on)
            (setq r (cart-save-load)))
          r))))

(defun machine-open ()
  ;; the pixels' aspect: NTSC's 8:7, PAL's 2950000:2128137 [NESDEV "Overscan"]
  (if (= *tv* 2)
      (present:present-video-mode 256 240 (* 16 2950000) (* 15 2128137))
      (present:present-video-mode 256 240 128 105))
  0)

(defun machine-run (until)
  "a frame (to VBlank's start), or to the instruction limit"
  (declare (type u64 until) (ignore until))
  (setq *frame-limit* (wrap 64 (+ *frames* 1)) *insn-limit* *opt-insns* *nes-stop* 0)
  (nes-run)
  (if (= *nes-stop* 2) +run-fault+ +run-go+))

(defun machine-loaded ()
  (apply-options)
  nil)

(defun machine-status ()
  (say 0 "ok frame " (udec *frames*) " insns " (udec *insns*) " line " (udec *ppu-line*) " dot " (udec *ppu-dot*)
       " pc " (hex (m6502-pc *cpu*) 4))
  nil)

(defun machine-summary (real-us)
  (declare (type u64 real-us))
  (save-files-last (cart-save))
  (let ((virtual (virtual-usec)))
    (say 0 "run: instructions " (udec *insns*) ", frames " (udec *frames*) ", cycles " (udec *cycles*)
         " pc " (hex (m6502-pc *cpu*) 4))
    (say-run-times virtual real-us *frames* *insns*)
    (say 2 "run: IRQ sources " (hex sys.nes::*irq-sources* 2) ", the frame flag " (udec sys.nes::*fc-flag*)
         ", inhibit " (udec sys.nes::*fc-inhibit*) ", mode " (udec sys.nes::*fc-mode*) ", P "
         (hex (m6502-p *cpu*) 2) ", S " (hex (m6502-s *cpu*) 2)))
  nil)

(define-machine-entry)
