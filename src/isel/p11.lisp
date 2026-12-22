;;;; p11.lisp - the PDP-11 as an isel host: tiles from any model's DEFPDP11 semantics, for any guest.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The host layer of src/isa/pdp11 (docs/isa.md, "As a host"; pair name
;;;; p11, src/isa/pdp11/files.cmake), written once for every PDP-11 model:
;;;; a model's tiles are made from its own semantics by the builder of every
;;;; host whose instructions write flags (host.lisp: INSN-HOST). What to
;;;; know of the PDP-11's tiles:
;;;;
;;;;  - The condition codes. An instruction that writes a register also
;;;;    writes N Z V C, fields of the PSW: the tile says it clobbers it
;;;;    (:clobbers (:psw)). An instruction that reads C (ADC, SBC, ROR,
;;;;    ROL) reads other state and is no tile.
;;;;  - R0-R6 are the GPRs, 16 bits; R7 is the PC (state.lisp), so a write
;;;;    of a register field is a branch when the field is 7: the guards
;;;;    (/= dd 7), (/= r 7) leave it out. Gap: a host register allocator
;;;;    must not give R6 or R7 to a tile's operand; no tile says so yet.
;;;;  - The operands. ss and dd are operand specifiers (DEFSPECIFIERS,
;;;;    guest.lisp): where the mode is 0 (the guard (< dd 8)) the body
;;;;    reads and writes the field's register (ea.lisp's WITH-OPERAND), so
;;;;    the register forms are tiles. Another mode goes through the
;;;;    model's M-OPERAND, a call symexec does not see into: no tile.
;;;;  - An instruction that traps in every instance the assumptions allow
;;;;    (WRTLCK, whose register mode is illegal) has no result.
;;;;
;;;; Prices: src/isa/pdp11/cost.lisp (each model's instruction times from
;;;; [PDP11PH] Appendix B, in ns; 1 where a model has no table).

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(p11-insn-result p11-host p11-tiles p11-tile-of p11-gpr-width))

  (defun p11-gpr-width (isa) (host-gpr-width isa))
  (defun p11-insn-result (insn) (host-insn-result insn))
  (defun p11-tiles (isa) (insn-tiles isa))
  (defun p11-tile-of (isa op) (insn-tile-of isa op))

  (defun p11-host (isa)
    "the host table (tile.lisp) of PDP-11 model ISA, its prices the model's times (src/isa/pdp11/cost.lisp), a
     register operand read as its 16 bits"
    (insn-host isa :cost (insn-unit-cost isa #'isa.pdp11:pdp11-insn-cost-units)
               :operand (lambda (kind x)
                          (if (eq kind :i64) `(wrap ,(host-gpr-width isa) ,x) (insn-operand-value kind x))))))
