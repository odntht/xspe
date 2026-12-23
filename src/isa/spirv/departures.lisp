;;;; departures.lisp - SPIR-V driver departures from the specification (#3988).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Initial slice: the three :off instructions from tools/ctil/resolute/vulkan/bans.h.

(in-package :isa.spirv)

(defdeparture isa.spirv "OpConvertSToF" (a)
  :driver "turnip" :versions "*" :off t
  :seen "Amberlith intmath on Adreno 610, 2026-11-11 (bans.h line 85)")

(defdeparture isa.spirv "OpConvertUToF" (a)
  :driver "turnip" :versions "*" :off t
  :seen "Amberlith intmath on Adreno 610, 2026-11-11 (bans.h line 86)")

(defdeparture isa.spirv "OpSRem" (a b)
  :driver "nvidia" :versions ">= 621.1.0" :off t
  :seen "xspe #769, RTX 4090 driver 621.01 (bans.h)")
