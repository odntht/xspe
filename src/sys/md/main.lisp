;;;; main.lisp - the Mega Drive as a program: boot a cartridge, run its frames, show its screen.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The entry of the emulator binary of a Mega Drive build (XSPE_MACHINE=md,
;;;; docs/run.md). It reads the command line, loads the cartridge (cart.lisp),
;;;; chooses the console's region, powers the console on (boot.lisp), opens
;;;; the presenter at 320 x 224 and runs a frame at a time until a limit
;;;; (--frames, --insns) or the window's close. The shared options, the run
;;;; loop, the control mode and save states are the run interface's
;;;; (src/run/machine.lisp); this file is the machine's part.

(defpackage :sys.md.main
  (:use :cl :core :lib :isa.m68k :dev.audio.sn76489 :sys.md :run))

(in-package :sys.md.main)

(declaim (type u64 *opt-hash* *opt-region* *opt-saves*))
(defparameter *opt-hash* 0)
(defparameter *opt-region* 0)
(defparameter *opt-saves* 0)

(define-machine-options "IMAGE: a cartridge's ROM image (.md, .bin: the ROM as the 68000 sees it)"
  (:flag "--saves" *opt-saves* "battery RAM kept in FS-ROOT/md/NAME.sav, NAME the image's file name (default: none kept)")
  (:number "--frame-hash" *opt-hash* "N" "print a hash of the screen every N frames (default 0: never)")
  (:word "--region" *opt-region* "R" "the console: auto, from the header's regions (the Americas, else Europe, else Japan); us, an NTSC export console; eu, a PAL one; jp, a Japanese one (default auto)"
         ("auto" "us" "eu" "jp")))

;; the machine's state, for save states: the 68000, the VDP, the I/O chip, the YM2612's registers, the cartridge
;; version 2 has the PSG in its device's globals (src/dev/audio/sn76489), not in the machine's; version 3 the
;; cartridge's battery RAM at its new place
(define-state :packages (:dev.audio.sn76489 :sys.md) :variables (*state-version*))
(define-state-version 3)

(defun apply-options ()
  "the options that set the machine's globals (again after a state is loaded)"
  (setq *fmt-verbose* (min *opt-log* 3) *hash-every* *opt-hash* *saves* (wrap 8 *opt-saves*))
  nil)

(defun region-set ()
  "--region's console, or the header's: the version register's bits and the clocks"
  (let* ((r (header-regions))
         (which (if (/= *opt-region* 0) *opt-region*
                    (cond ((logbitp 2 r) 1) ((logbitp 3 r) 2) ((logbitp 0 r) 3) (t 1)))))
    (declare (type u8 r) (type u64 which))
    (setq *overseas* (if (= which 3) 0 1) *pal* (if (= which 2) 1 0))
    (cond ((= which 1) (say-on 1 "run: console us (NTSC, export)"))
          ((= which 2) (say-on 1 "run: console eu (PAL, export)"))
          (t (say-on 1 "run: console jp (NTSC, Japan)")))
    (if (= *opt-region* 0) (say 1 ", from the header") (say 1 ", --region")))
  nil)

;;; ---- the run interface's hooks (src/run/machine.lisp) --------------------------------------------

(defun virtual-usec () (md-clock-usec))

(defun machine-size () (md-size))
(defun machine-title-id ()
  (and (>= *rom-size* #x190) (sys.md::sega-at-100-p) (title-bytes (+ sys.md::+rom+ #x180) 14)))
(define-machine-counters :frames *frames* :insns *insns* :clock (virtual-usec) :loaded ((apply-options)))
(defun machine-peek (address)
  "the 68000's long at ADDRESS (the cartridge and the work RAM; 0 elsewhere)"
  (declare (type u32 address))
  (logior (ash (md-peek16 (logand address #xFFFFFE)) 16) (md-peek16 (logand (+ address 2) #xFFFFFE))))

(defun machine-boot ()
  (apply-options)
  (let ((r (cart-load *opt-image*)))
    (when (= r 0)
      (cart-say)
      (region-set)
      (md-power-on)
      (setq r (cart-save-load)))
    r))

(defun machine-open ()
  (present:present-video-mode 320 224 4 3)
  0)

(defun machine-run (until)
  "a frame (to the vertical blank's start), or to the instruction limit"
  (declare (type u64 until) (ignore until))
  (setq *frame-limit* (wrap 64 (+ *frames* 1)) *insn-limit* *opt-insns* *md-stop* 0)
  (md-run)
  (if (= *md-stop* 2) +run-fault+ +run-go+))

(defun machine-status ()
  (say 0 "ok frame " (udec *frames*) " insns " (udec *insns*) " line " (udec *vline*) " pc " (hex (m68k-pc *cpu*) 6))
  nil)

(defmacro md-rec-summary ()
  (when (and (find-package :rec) (find-symbol "REC-SUMMARY" :rec))
    `(when (= *opt-interp* 0) (,(find-symbol "REC-SUMMARY" :rec)))))

(defun machine-summary (real-us)
  (declare (type u64 real-us))
  (save-files-last (cart-save))
  (let ((virtual (virtual-usec)))
    (say 0 "run: instructions " (udec *insns*) ", Z80 instructions " (udec *z80-insns*) ", frames " (udec *frames*)
         ", pc " (hex (m68k-pc *cpu*) 6) ", unmapped accesses " (udec *unmapped*) ", PSG writes " (udec *sn-writes*))
    (say-run-times virtual real-us *frames* *insns*)
    (md-rec-summary))
  nil)

(define-machine-entry)
