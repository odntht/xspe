;;;; arm926ej.lisp - the AArch32 model of the ARM926EJ-S (Wii Starlet, Wii U Starbuck): ARMv5TEJ.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; ARMv5TEJ [ARMARM5] as the ARM926EJ-S implements it (ARM926EJ-S TRM r0p5
;;;; *(unverified: from memory)*): ARMv5TE (arm946e.lisp: CLZ, BKPT, BLX
;;;; immediate and register, interworking PC loads, QADD/QSUB/QDADD/QDSUB,
;;;; halfword multiplies, LDRD, STRD, PLD, MCRR, MRRC, SWP, Thumb-1 with
;;;; two-half BL/BLX) plus Jazelle's BXJ (:jazelle, branch.lisp: behaves as
;;;; BX Rm while Jazelle hardware execution is disabled). No VFP, no Advanced
;;;; SIMD, nothing of ARMv6 (media instructions, exclusives, hints) and no
;;;; Thumb-2.
;;;;
;;;; Unlike the ARM946E-S (MPU), the ARM926EJ-S has an ARMv5 MMU: its CP15
;;;; (:cp15, cp15.lisp) holds MIDR #x41069265, control (c1, V high vectors,
;;;; B as the reset left it), TTBR (c2), DACR (c3), DFSR/IFSR (c5), FAR (c6),
;;;; cache maintenance and test-and-clean / WFI (c7), TLB maintenance (c8),
;;;; cache lockdown and TCM regions (c9), TLB lockdown (c10), and FCSE PID /
;;;; context ID (c13), reporting each write to the machine's hook
;;;; ARM-CP15-WRITTEN. It runs every processor mode (:privileged, mode.lisp).
;;;;
;;;; :user-store-in-sys: STM of the User registers (^) works in System mode,
;;;; whose registers they are. [ARMARM5] A4.1.98 calls it UNPREDICTABLE; the
;;;; start code of a console with this core saves a thread's registers so
;;;; (STMIB r1, {r0-r14}^, CPSR DFh), reads them back at the next switch and
;;;; goes on (2026-12-23, src/sys/wii/lle). It never loads so: LDM with ^
;;;; there stays refused.

(in-package :isa.a32)

(defmodel arm926ej :family a32 :isa (a32 t32 t16)
  :doc "ARM926EJ-S: ARMv5TEJ, ARM and Thumb-1, DSP additions, BXJ, ARMv5 MMU CP15, no VFP"
  :features (:armv3m :armv4 :armv4t :armv5t :armv5te :jazelle :privileged :cp15 :swp :bl-halves :user-store-in-sys))
