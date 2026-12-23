;;;; dev.lisp - TI-99/4A hardware unit tests: scratchpad/expansion RAM, VDP, PSG, TMS5220, CRU.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.ti99)

(defparameter *fails* 0)

(defun chk (name got want)
  (when (/= got want)
    (setq *fails* (+ *fails* 1))
    (format t "FAIL ~A: got ~X want ~X~%" name got want)))

(defun run-tests ()
  (setq *audio-on* 0)
  (ti99-power-on 1)
  ;; 1. Scratchpad RAM mirroring (8000h..83FFh) and 32 KiB expansion RAM
  (ti99-write8 #x8300 #x5A)
  (chk "scratch-mirror" (ti99-read8 #x8000) #x5A)
  (ti99-write8 #x2000 #xA5)
  (ti99-write8 #xA000 #x3C)
  (chk "low-ram" (ti99-read8 #x2000) #xA5)
  (chk "high-ram" (ti99-read8 #xA000) #x3C)

  ;; 2. CRU keyboard matrix (TMS9901 col select bits 18..20, rows bits 3..10)
  (ti99-key-set 2 4 1)
  (isa.tms9900::tms9900-cru-write 18 0)
  (isa.tms9900::tms9900-cru-write 19 1)
  (isa.tms9900::tms9900-cru-write 20 0)
  (chk "kbd-pressed" (isa.tms9900::tms9900-cru-read (+ 3 4)) 0)
  (chk "kbd-unpressed" (isa.tms9900::tms9900-cru-read (+ 3 5)) 1)

  ;; 3. TMS9918A VDP memory-mapped at 8C00h/8C02h & 8800h/8802h
  (ti99-write8 #x8C02 #x04) (ti99-write8 #x8C02 #x87) ; R7 = 4 (Dark Blue backdrop)
  (ti99-write8 #x8C02 #xE0) (ti99-write8 #x8C02 #x81) ; R1 = E0h (Display + IRQ on)
  (tms-line 0)
  (chk "vdp-backdrop" (tms-pixel 10 0) (aref *tms-palette* 4))

  ;; 4. SN76489 PSG (8400h) + TMS5220 Speech (9400h/9000h)
  (ti99-write8 #x8400 #x80) (ti99-write8 #x8400 #x04) (ti99-write8 #x8400 #x90)
  (ti99-write8 #x9400 #x60) ; SPEAK EXTERNAL
  (chk "tms5220-ts" (if (/= (logand (ti99-read8 #x9000) +tms5220-ts+) 0) 1 0) 1)
  (ti99-audio-advance 50000)
  (chk "audio-nz" (if (> *audio-nonzero* 0) 1 0) 1)

  (format t "ti99_dev: ~D failures~%" *fails*)
  (when (> *fails* 0) (error "ti99_dev failed")))

(run-tests)
