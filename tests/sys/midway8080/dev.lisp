;;;; dev.lisp - Midway 8080 B&W arcade board unit tests: barrel shifter, RAM mirror, rotated 1-bpp VRAM.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :sys.midway8080)

(defparameter *fails* 0)

(defun chk (name got want)
  (when (/= got want)
    (setq *fails* (+ *fails* 1))
    (say 0 "FAIL " name ": got " (hex got 8) " want " (hex want 8))))

(defun run-dev ()
  (setq *rom-size* 0 *audio-on* 0 *overlay* 0)
  (mw-power-on 1)

  ;; 1. 16-bit hardware barrel shifter (ports 2/4/3): shift(A5F0h, offset 4) -> (A5F0h >> 4) & FFh = 5Fh
  (isa.z80::z80-io-write8 2 4)
  (isa.z80::z80-io-write8 4 #xF0)
  (isa.z80::z80-io-write8 4 #xA5)
  (chk "shifter-4" (isa.z80::z80-io-read8 3) #x5F)
  (isa.z80::z80-io-write8 2 0)
  (chk "shifter-0" (isa.z80::z80-io-read8 3) #xA5)

  ;; 2. RAM/VRAM mirroring across 2000h-3FFFh and 4000h-5FFFh
  (isa.z80::z80-bus-write8 #x2010 #xC3)
  (chk "ram-mirror" (isa.z80::z80-bus-read8 #x4010) #xC3)

  ;; 3. Inputs & DIP switches & watchdog
  (mw-dip-set #x03)
  (mw-pad-set 0 #x0015) ; Coin (2) + Fire (0) + unused -> bits 0, 3, 4 set = 19h
  (chk "port1" (isa.z80::z80-io-read8 1) #x19)
  (chk "port2-dip" (logand (isa.z80::z80-io-read8 2) #x03) #x03)
  (isa.z80::z80-io-write8 6 0)
  (chk "watchdog" *watchdog-kicks* 1)

  ;; 4. Rotated 1-bpp VRAM: col 0, byte 0 bit 0 -> portrait (0, 255); col 5, byte 1 bit 7 -> (5, 240)
  (isa.z80::z80-bus-write8 #x2400 #x01)
  (isa.z80::z80-bus-write8 (+ #x2400 (* 5 32) 1) #x80)
  (mw-latch-picture)
  (chk "px-0-255" (screen-pixel 0 255) #xFFFFFF)
  (chk "px-0-254" (screen-pixel 0 254) #x000000)
  (chk "px-5-240" (screen-pixel 5 240) #xFFFFFF)

  (say 0 "midway8080_dev: " (udec *fails*) " failures"))

(run-dev)
