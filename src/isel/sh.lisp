;;;; sh.lisp - the SuperH as an isel host: tiles from any model's DEFSH semantics, for any guest.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The host layer of src/isa/sh (docs/isa.md, "As a host"), written once
;;;; for every SuperH model: a model's tiles are made from its own
;;;; semantics by the builder of every host whose instructions write flags
;;;; (host.lisp: INSN-HOST). What to know of the SuperH's tiles:
;;;;
;;;;  - The T bit. A compare, ADDC, SHLL and others write T (and DIV0S, DIV1
;;;;    Q and M) besides a register: the tile says it clobbers SR
;;;;    (:clobbers (:sr)). An instruction that reads T (ADDC, ROTCL, MOVT)
;;;;    reads other state and is no tile; one that writes only T (CMP/EQ,
;;;;    TST) has no register result.
;;;;  - The registers R0-R15 are the GPRs (:reg n), 32 bits. A two-operand
;;;;    instruction reads Rn and writes it: its value reads (:reg n).
;;;;  - A store (MOV.L Rm,@Rn) is a tile with the effect mem-write; a load
;;;;    through the MMU of level 3 and 4 is a call symexec cannot see into
;;;;    (READ32 ...): such instructions are no tiles there. Gap: loads and
;;;;    stores of the SH-3 and SH-4 as tiles of physical memory.
;;;;
;;;; Prices: src/isa/sh/cost.lisp (each model's cycles, [MAME]'s timing).

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(sh-gpr-width sh-insn-result sh-host sh-tiles sh-tile-of))

  (defun sh-gpr-width (isa) (host-gpr-width isa))
  (defun sh-insn-result (insn) (host-insn-result insn))
  (defun sh-tiles (isa) (insn-tiles isa))
  (defun sh-tile-of (isa op) (insn-tile-of isa op))

  (defun sh-host (isa)
    "the host table (tile.lisp) of SuperH model ISA, its prices the model's cycles (src/isa/sh/cost.lisp)"
    (insn-host isa :cost (insn-unit-cost isa #'isa.sh:sh-insn-cost-units))))
