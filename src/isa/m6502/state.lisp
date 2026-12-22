;;;; state.lisp - the 6502 family's state: registers, status flags, pins, control flow, memory, exceptions.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; One state for every model ([MCS6500] 1.3, [W65C02S] 2, [W65C816S] 2,
;;;; [HUC6280] 2); a model uses the slots it has (model.lisp):
;;;;
;;;;   r          A, X, Y and the 65CE02's Z (+RA+ +RX+ +RY+ +RZ+), 16 bits
;;;;              wide for the 65C816's (an 8-bit model's high byte stays 0)
;;;;   s          the stack pointer: its low byte on page 1 for the 6502
;;;;   p          the status register N V - B D I Z C (bit 7 to bit 0). The
;;;;              6502 has no latch for bits 5 and 4: they read as 1 in this
;;;;              slot, and a push writes bit 4 as the B of BRK and PHP (1)
;;;;              or of an interrupt (0) [64DOC] "the B flag"
;;;;   pc npc     the instruction's address and the next one's (the step
;;;;              sets npc from the instruction's length; a branch writes it)
;;;;   pbr dbr d e  the 65C816's program and data banks, direct page and the
;;;;              emulation bit (the 65CE02's base page is b)
;;;;   mpr spd    the HuC6280's eight memory page registers and its speed
;;;;   ddr por pin  the 6510's port: direction, output latch, and the input
;;;;              the machine drives on the pins
;;;;   cyc        the cycles run: each bus cycle and each internal one
;;;;   irq nmi rst  the lines a machine drives: IRQ (a level: nonzero is
;;;;              asserted), an NMI edge seen (the machine sets it on the
;;;;              falling edge, the CPU clears it when it takes the NMI),
;;;;              RESET (nonzero: asserted; the step runs the reset sequence)
;;;;   rdy held   RDY, the line a machine drives low to hold the CPU (nonzero:
;;;;              ready): on a machine's bus a read cycle is repeated, the
;;;;              address held, while it is low; a write is never held
;;;;              [MCS6500] "Ready". HELD is 1 when the last read cycle was
;;;;              held, by RDY or by a machine that holds the CPU in its own
;;;;              read function (the NES's DMAs set it there)
;;;;   ipoll      the interrupt poll: what the lines and I said at the start
;;;;              of the last cycle (cycle.lisp TICK); the step takes an
;;;;              interrupt after an instruction when it is set
;;;;   halt       +HALT-RUN+, or why the CPU does not fetch: WAI (until an
;;;;              interrupt line), STP or an NMOS JAM (until RESET)
;;;;   exc        an exception for the caller: only :illegal, an opcode the
;;;;              build's description refuses (none of the models leaves one)
;;;;
;;;; The declarations are docs/norm.md's: DEFREGS (A, X, Y, Z as the GPR file;
;;;; P's fields; cyc and ipoll as :scratch, the interpreter's timing, which
;;;; no instruction's result is, so isel drops their writes and a recompiler
;;;; counts cycles from the facts of defop.lisp), DEFCONTROL (variable length:
;;;; the step gives the length; relative targets from the next instruction's
;;;; address, npc [MCS6500] 4.1.1 "the relative address is added to the
;;;; program counter which points at the next instruction"), DEFMEM
;;;; (little-endian [MCS6500] 3.4; addresses up to 24 bits, each body forms
;;;; its own: cycle.lisp) and DEFEXCEPTIONS.

(in-package :isa.m6502)

(defstruct (m6502 (:conc-name m6502-) (:predicate m6502-state-p))
  (r (make-array 4 :element-type '(unsigned-byte 16) :initial-element 0)
   :type (simple-array (unsigned-byte 16) (4)))
  (s #xFD :type (unsigned-byte 16))
  (p #x34 :type (unsigned-byte 8))
  (pc 0 :type (unsigned-byte 16))
  (npc 0 :type (unsigned-byte 16))
  (pbr 0 :type (unsigned-byte 8))
  (dbr 0 :type (unsigned-byte 8))
  (d 0 :type (unsigned-byte 16))
  (e 1 :type (unsigned-byte 8))
  (b 0 :type (unsigned-byte 8))
  (mpr (make-array 8 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (8)))
  (spd 0 :type (unsigned-byte 8))
  (ddr 0 :type (unsigned-byte 8))
  (por 0 :type (unsigned-byte 8))
  (pin #xFF :type (unsigned-byte 8))
  (cyc 0 :type (unsigned-byte 64))
  (irq 0 :type (unsigned-byte 8))
  (nmi 0 :type (unsigned-byte 8))
  (rst 0 :type (unsigned-byte 8))
  (rdy 1 :type (unsigned-byte 8))
  (held 0 :type (unsigned-byte 8))
  (ipoll 0 :type (unsigned-byte 8))
  (halt 0 :type (unsigned-byte 8))
  (exc 0 :type (unsigned-byte 8)))

;;; the GPR file's registers
(defconstant +ra+ 0)
(defconstant +rx+ 1)
(defconstant +ry+ 2)
(defconstant +rz+ 3)

;;; halt
(defconstant +halt-run+ 0)
(defconstant +halt-wai+ 1)              ; WAI: until IRQ, NMI or RESET [W65C02S] 7.18
(defconstant +halt-stp+ 2)              ; STP: until RESET [W65C02S] 7.17
(defconstant +halt-jam+ 3)              ; an NMOS JAM opcode: until RESET [NMOS-NMS] "JAM"

;;; exceptions for the caller
(defconstant +exc-none+ 0)
(defconstant +exc-illegal+ 1)
(defexceptions m6502 :place (m6502-exc cpu) :kinds ((:illegal +exc-illegal+)))

(defregs m6502
  (gpr :count 4 :width (model-value :rwidth) :storage 16 :role :gpr :slot m6502-r
       :doc "A X Y and the 65CE02's Z")
  (s :width 16 :slot m6502-s)
  (p :width 8 :role :flags :codes (c z v n) :slot m6502-p
     :fields ((c 0) (z 1) (i 2) (d 3) (b 4) (u 5) (v 6) (n 7)
              (xw 4) (mw 5)                          ; the 65C816's X and M (native mode)
              (tf 5)))                               ; the HuC6280's T
  (pbr :width 8 :slot m6502-pbr)
  (dbr :width 8 :slot m6502-dbr)
  (dp :width 16 :slot m6502-d)
  (bp :width 8 :slot m6502-b)
  (cyc :width 64 :slot m6502-cyc :scratch t :doc "the cycles run: the interpreter's timing")
  (ipoll :width 8 :slot m6502-ipoll :scratch t :doc "the interrupt poll of the last cycle"))

(defcontrol m6502 :pc (m6502-pc cpu) :npc (m6502-npc cpu) :addr-width 16 :insn-bytes :variable
  :rel-base :npc)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *m6502-bus* nil "the prefix of a machine's bus functions (bus.lisp), or nil: the flat memory"))

(defmem m6502 :order :le :addr-width 24)

;;; the registers in a body, at the width a 6502 model gives them
(defmacro reg-a () `(reg gpr +ra+))
(defmacro reg-x () `(reg gpr +rx+))
(defmacro reg-y () `(reg gpr +ry+))
(defmacro set-r8 (r v)
  "an 8-bit result into register R: on the 65C816 the high byte stays"
  `(set-reg-ext gpr ,r 8 ,v :keep))
(defmacro flag (f) `(reg-field p ,f))
