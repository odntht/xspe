;;;; sn76489.lisp - the PSG model sn76489: Texas Instruments' own chip, the default.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The SG-1000, the SC-3000, the ColecoVision and the BBC Micro have it: its noise register is 15 bits long,
;;;; white noise taps bits 0 and 1 ([PSGNOTES] "The Linear Feedback Shift Register"; [MAME-PSG] gives the same:
;;;; feedback #x4000, taps #x01 and #x02). The TI-99/4A's TMS9919 is the same part to [MAME-PSG].

(in-package :dev.audio.sn76489)

(defmodel sn76489 :family sn-psg :role :device
  :doc "the discrete SN76489: a 15-bit noise register, white noise from bits 0 and 1"
  :noise-bits 15 :white-taps (0 1))
