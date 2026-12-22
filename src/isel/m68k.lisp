;;;; m68k.lisp - the 680x0 as an isel host: tiles from any model's DEFM68K semantics, for any guest.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The host layer of src/isa/m68k (docs/isa.md, "As a host"), written once
;;;; for every 680x0 model: a model's tiles are made from that model's own
;;;; semantics by the builder of every host whose instructions write flags
;;;; (host.lisp: INSN-HOST). What to know of the 680x0's tiles:
;;;;
;;;;  - The condition codes. Almost every 680x0 instruction that writes a
;;;;    data register also writes the CCR (X N Z V C), the low byte of SR:
;;;;    the tile says that it clobbers it. An instruction that reads a
;;;;    condition code (ADDX, ROXL: X) reads other state and is no tile.
;;;;  - The data registers are the GPRs (:reg f), 32 bits. A byte or word
;;;;    operation writes the low part and keeps the rest: its value is
;;;;    (dpb v (byte n 0) (:reg f)), which reads the register too.
;;;;  - The effective address. An instruction with a general operand (the
;;;;    field ea) computes it through its model's function M-EA (ea.lisp),
;;;;    a call symexec cannot see into: such instructions are no tiles yet.
;;;;    Gap: the register-direct forms of ADD, AND, MOVE ... (ea mode 0) are
;;;;    tiles only when the effective address is read symbolically.
;;;;
;;;; Prices: src/isa/m68k/cost.lisp (core's generic CPU model on each
;;;; instruction's semantics).

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(m68k-gpr-width m68k-insn-result m68k-host m68k-tiles m68k-tile-of))

  (defun m68k-gpr-width (isa) (host-gpr-width isa))
  (defun m68k-insn-result (insn) (host-insn-result insn))

  ;; the host table's tiles name the register, SR; what lists them for a reader says CCR, as the manuals do
  (defun m68k-tiles (isa) (subst :ccr :sr (insn-tiles isa)))
  (defun m68k-tile-of (isa op) (subst :ccr :sr (insn-tile-of isa op)))

  (defun m68k-host (isa)
    "the host table (tile.lisp) of 680x0 model ISA, its prices the generic CPU model's (src/isa/m68k/cost.lisp)"
    (insn-host isa :cost (insn-unit-cost isa #'isa.m68k:m68k-insn-cost-units))))
