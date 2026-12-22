;;;; arm946e.lisp - the AArch32 model of the ARM946E-S (the Nintendo DS's ARM9): ARMv5TE.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; ARMv5TE [ARMARM5] as the ARM946E-S implements it [ARM946TRM]: ARMv4T
;;;; with CLZ, BKPT, BLX (immediate and register), the load of the pc that
;;;; interworks, and the DSP additions (QADD, QSUB, QDADD, QDSUB, the
;;;; halfword multiplies, LDRD, STRD, PLD, MCRR, MRRC): arch.lisp's :armv5t
;;;; and :armv5te. No VFP, no Advanced SIMD, nothing of ARMv6 (the media
;;;; instructions, the exclusives, the hints) and no Thumb-2: Thumb's BL
;;;; and BLX (immediate) are two 16-bit instructions (:bl-halves). The
;;;; ARM946E-S's CP15 (:cp15: its control register, protection unit, TCM
;;;; regions and wait for interrupt) is described in cp15.lisp; what it does
;;;; to the memory map is the machine's hook, ARM-CP15-WRITTEN. It runs
;;;; every processor mode (:privileged, mode.lisp). The
;;;; differences are tabled in docs/a32-from-sail.md ("The models").
;;;; Its internal cycles are not the ARM7TDMI's and have no counts in
;;;; cycles.lisp: the DS's board takes two instructions a bus cycle.

(in-package :isa.a32)

(defmodel arm946e :family a32 :isa (a32 t32 t16)
  :doc "ARM946E-S: ARMv5TE, ARM and Thumb-1, the DSP additions, no VFP"
  :features (:armv3m :armv4 :armv4t :armv5t :armv5te :privileged :cp15 :swp :bl-halves))
