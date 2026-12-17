;;;; n64x86m.lisp - the N64's RSP on x86-64: its host register map.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The RSP (the N64's other MIPS, the model rsp) is a second guest of the
;;;; N64 build on x86-64, beside the VR4300 (mipsx86m.lisp's :mips); its glue
;;;; is n64x86.lisp. The same roles, as the guests of a build share them,
;;;; and the same aliases; its GPRs are 32 bits, each the low word of its
;;;; 64-bit slot in the same state struct, held zero-extended in a host
;;;; register (as the R3000A's; its plans the auto pair "rspx86"); its pc a
;;;; 12-bit offset in IMEM. IA-32 has no map of it: there the RSP runs in
;;;; its interpreter.

(in-package :rec)

(define-derived-regmap :rsp :keys ((:gpr-bits 32) (:pc-bits 32) (:npc-step 4)))
