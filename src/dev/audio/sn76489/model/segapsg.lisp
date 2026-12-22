;;;; segapsg.lisp - the PSG model segapsg: the one inside Sega's VDPs (Master System, Game Gear, Mega Drive).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; From the Mark III on the sound unit is a part of the VDP and no longer TI's: its noise register is 16 bits
;;;; long, white noise taps bits 0 and 3 ([PSGNOTES] "The Linear Feedback Shift Register": "for the SMS (1 and 2),
;;;; Genesis and Game Gear"; [MAME-PSG] gives the same: feedback #x8000, taps #x01 and #x08).

(in-package :dev.audio.sn76489)

(defmodel segapsg :family sn-psg :role :device
  :doc "the PSG of Sega's VDPs: a 16-bit noise register, white noise from bits 0 and 3"
  :noise-bits 16 :white-taps (0 3))
