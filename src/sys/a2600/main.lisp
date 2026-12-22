;;;; main.lisp - the Atari 2600 as a program: boot a cartridge, run its frames, show its window.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The entry of the emulator binary of an Atari 2600 build (XSPE_MACHINE=a2600,
;;;; docs/run.md). It reads the command line, boots the cartridge (cart.lisp: a
;;;; 2 KiB or a 4 KiB image, for the cartridge is the program and its reset
;;;; vector at $FFFC, which the 6507 sees at $1FFC, starts it), opens the
;;;; presenter at the picture window's size and runs a frame at a time until a
;;;; limit (--frames, --insns) or the window's close.
;;;;
;;;; The picture is drawn one colour clock at a time and reaches the presenter
;;;; through the window's size; the sound is not modelled yet (README.md,
;;;; "What is not described yet"), and the frames count. The shared options,
;;;; the run loop, the control mode and save states are the run interface's
;;;; (src/run/machine.lisp); this file is the machine's part: its options,
;;;; boot, a frame's run, its status and summary lines (which start with "run:").
;;;;
;;;; The console's switches are the program's to read: the two difficulty
;;;; switches and the colour / black and white one are set here (the run's
;;;; options), and game select and game reset are the host pad's select and
;;;; start buttons, held for as long as the script or the window presses them
;;;; (docs/run.md, "Window, pad and audio").

(defpackage :sys.a2600.main
  (:use :cl :core :lib :isa.m6502 :sys.a2600 :run))

(in-package :sys.a2600.main)

(declaim (type u64 *opt-tv* *opt-difficulty* *opt-bw* *opt-p0* *opt-p1* *opt-mapper*))
(defparameter *opt-tv* 1)
(defparameter *opt-difficulty* 0)
(defparameter *opt-bw* 0)
(defparameter *opt-p0* 0)
(defparameter *opt-p1* 0)
(defparameter *opt-mapper* 0)

(define-machine-options "a cartridge image (2 KiB to 64 KiB; F8/F6/F4/FA auto-detected by size, or --mapper)"
    (:number "--mapper" *opt-mapper* "N" "the cartridge board: 0 auto by size (default), 1 CV, 2 F8, 3 F6, 4 F4, 5 FA, 6 E0, 7 3F, 8 E7, 9 FE")
    (:number "--tv" *opt-tv* "N" "the TV standard: 1 NTSC (default), 2 PAL, 3 SECAM")
    (:number "--difficulty" *opt-difficulty* "N" "the console's difficulty switches: bit 0 player 0, bit 1 player 1; a bit set is pro (A)")
    (:flag "--bw" *opt-bw* "the colour / black and white switch at black and white")
    (:number "--p0" *opt-p0* "N" "the left port's controller: 0 joystick (default), 1 paddles")
    (:number "--p1" *opt-p1* "N" "the right port's controller: 0 joystick (default), 1 paddles"))

;; the picture window (region.md, section 3: no source gives the lines a television shows,
;; and the window is a choice): 160 pixels of 228 colour clocks, with the picture lines and
;; a margin above and below them; its size comes from tia.lisp (+win-w+, win-height)

;; the machine's state, for save states: the processors, the devices, the cartridge
(define-state :packages (:dev.audio.tiasound :sys.a2600))

(defun apply-options ()
  "the options that set the machine's globals (again after a state is loaded)"
  (setq *cart-mapper* (wrap 8 *opt-mapper*)
        *region* (cond ((= *opt-tv* 2) +pal+)
                       ((= *opt-tv* 3) +secam+)
                       (t +ntsc+))
        *sw-colour* (if (= *opt-bw* 1) 0 1)
        *sw-difficulty-p0* (logand *opt-difficulty* 1)
        *sw-difficulty-p1* (logand (ash *opt-difficulty* -1) 1)
        *ctrl-p0* (if (= *opt-p0* 1) +ctrl-paddle+ +ctrl-joy+)
        *ctrl-p1* (if (= *opt-p1* 1) +ctrl-paddle+ +ctrl-joy+))
  nil)

(defun virtual-usec ()
  "the machine's time in microseconds (sched.lisp's)"
  (a2600-clock-usec))

;;; ---- the run interface's hooks (src/run/machine.lisp) --------------------------------------------

(defun machine-size ()
  (+ +win-w+ (* 65536 (win-height))))

(define-machine-counters :frames *frames* :insns *insns* :clock (virtual-usec) :loaded ((apply-options)))
(defun machine-peek (address) (declare (type u32 address)) (m6502-bus-peek8 (wrap 13 address)))

(defun machine-boot ()
  (apply-options)
  (a2600-power-on)
  (let ((r (cart-load *opt-image*)))
    (when (= r 0)
      (cart-say)
      (a2600-reset))
    r))


(defun machine-run (until)
  "a frame (the program's VSYNC, or 400 lines), or to the instruction limit"
  (declare (type u64 until) (ignore until))
  (setq *frame-limit* (wrap 64 (+ *frames* 1)) *insn-limit* *opt-insns* *a2600-stop* 0)
  (a2600-run)
  +run-go+)


(defun machine-status ()
  (say 0 "ok frame " (udec *frames*) " insns " (udec *insns*) " line " (udec *frame-lines*)
       " clock " (udec *hclk*) " pc " (hex (m6502-pc *cpu*) 4))
  nil)

(defun machine-summary (real-us)
  (declare (type u64 real-us))
  (let ((virtual (virtual-usec)))
    (say 0 "run: instructions " (udec *insns*) ", frames " (udec *frames*)
         ", cycles " (udec *cycles*) " pc " (hex (m6502-pc *cpu*) 4))
    (say-run-times virtual real-us *frames* *insns*)
    nil))

(define-machine-entry)
