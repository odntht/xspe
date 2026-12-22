;;;; state.lisp - the F8 state: A, W, the ISAR, the scratchpad, the address registers of the memory chips, the I/O ports.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; [F3850DS] "Device Organization", figures 2 to 4, and [F8GP77] chapter 2:
;;;;
;;;;   a       the accumulator, 8 bits
;;;;   w       the status register: SIGN bit 0, CARRY 1, ZERO 2, OVF 3, ICB 4
;;;;           (the interrupt control bit) ([F3850DS] figure 7)
;;;;   isar    the indirect scratchpad address register, 6 bits: two octal
;;;;           digits, of which only the low one counts up or down
;;;;   r       the 64 bytes of scratchpad (the register file PAD). Bytes 9 to 15 have names: J (9), H
;;;;           (10, 11), K (12, 13), Q (14, 15) ([F3850DS] figure 4)
;;;;   pc0     the program counter (core's pc: the instruction that runs)
;;;;   npc     the next pc0 (the step writes it, a branch overwrites it)
;;;;   pc1     the stack register (one level)
;;;;   dc0 dc1 the data counters; DC1 only on a model with :dc1 (model.lisp)
;;;;
;;;; The memory is 64 KiB of bytes, addressed by PC0 and DC0 ([F8GP77] 2.3:
;;;; "Up to 65,536 bytes of ROM and RAM"). The bytes of an address go high
;;;; byte first (DCI, PI and JMP take "ii" then "jj": [F3850DS] table 3).
;;;;
;;;; The I/O ports. Ports 0 and 1 are the 3850's own: each pin is the wire-AND
;;;; of an output latch and the outside ([F3850DS] figure 13). Ports 4 to 255
;;;; are on other chips (a PSU's ports, its timer and its interrupt control).
;;;; An input and an output are call effects (core's DEFCALL): F8-PORT-IN and
;;;; F8-PORT-OUT call F8-PORT-INPUT and F8-PORT-OUTPUT, which a machine
;;;; defines again. The reference here keeps the latches: an output to port 0
;;;; or 1 writes its latch, an input reads it back (no outside device pulls a
;;;; pin low); an output to another port writes a byte of IO, an input reads
;;;; it.
;;;;
;;;; HOLD: 1 after an instruction at whose end the CPU does not acknowledge an
;;;; interrupt (the "x" of [F3850DS] table 3, "Privileged Instruction" in
;;;; [F8GP77] appendix D). The step clears it and the instruction sets it.

(in-package :isa.f8)

(defstruct (f8 (:conc-name f8-))
  (a 0 :type (unsigned-byte 8))
  (w 0 :type (unsigned-byte 8))
  (isar 0 :type (unsigned-byte 8))
  (r (make-array 64 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (64)))
  (pc0 0 :type (unsigned-byte 16))
  (npc 0 :type (unsigned-byte 16))
  (pc1 0 :type (unsigned-byte 16))
  (dc0 0 :type (unsigned-byte 16))
  (dc1 0 :type (unsigned-byte 16))
  (latch (make-array 2 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (2)))
  (io (make-array 256 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (256)))
  (hold 0 :type (unsigned-byte 8))
  (exc 0 :type (unsigned-byte 8))
  (bad 0 :type (unsigned-byte 16)))

;;; the bits of W ([F3850DS] figure 7)
(defconstant +w-s+ 0)
(defconstant +w-c+ 1)
(defconstant +w-z+ 2)
(defconstant +w-o+ 3)
(defconstant +w-icb+ 4)

;;; pending exceptions (f8-exc)
(defconstant +exc-none+ 0)
(defconstant +exc-illegal+ 1)   ; an opcode that no table of the sources has

(defexceptions f8 :place (f8-exc cpu)
  :record ((:address (f8-bad cpu) 16))
  :kinds ((:illegal +exc-illegal+)))

(defregs f8
  (a :width 8 :slot f8-a)
  (w :width 5 :storage 8 :role :flags :codes (s c z o) :slot f8-w
     :fields ((s 0) (c 1) (z 2) (o 3) (icb 4)))
  (isar :width 6 :storage 8 :slot f8-isar)
  (pad :count 64 :width 8 :role :gpr :slot f8-r :doc "the scratchpad")
  (pc1 :width 16 :slot f8-pc1)
  (dc0 :width 16 :slot f8-dc0)
  (dc1 :width 16 :slot f8-dc1))

(defcontrol f8 :pc (f8-pc0 cpu) :npc (f8-npc cpu) :addr-width 16 :insn-bytes :variable :rel-base :pc)
(defmem f8 :order :be :addr-width 16)

;;; ---- I/O -------------------------------------------------------------------------------

;; a machine defines them again
(declaim (notinline f8-port-input f8-port-output))

(defun f8-port-input (cpu port)
  "the byte at input port PORT: the reference reads its latch (ports 0 and 1) or its byte of IO"
  (declare (type f8 cpu) (type (unsigned-byte 8) port))
  (if (< port 2)
      (aref (f8-latch cpu) port)
      (aref (f8-io cpu) port)))

(defun f8-port-output (cpu port v)
  "V out at port PORT: the reference writes its latch (ports 0 and 1) or its byte of IO"
  (declare (type f8 cpu) (type (unsigned-byte 8) port v))
  (if (< port 2)
      (setf (aref (f8-latch cpu) port) v)
      (setf (aref (f8-io cpu) port) v))
  nil)

(defcall f8-port-in (cpu f8) ((port u8)) u8
  (:memory nil :channels nil :blocking nil :registers nil :flags nil :end-block nil
   :doc "A byte from an I/O port (INS, IN)")
  (f8-port-input cpu port))

(defcall f8-port-out (cpu f8) ((port u8) (v u8)) nil
  (:memory nil :channels (:read nil :write (latch io)) :blocking nil :registers nil :flags nil :end-block nil
   :doc "A byte to an I/O port (OUTS, OUT)")
  (f8-port-output cpu port v))

;;; ---- for tests and machines -------------------------------------------------------------

(defun f8-peek (cpu addr)
  "the byte at ADDR"
  (declare (type f8 cpu) (type (unsigned-byte 16) addr) (ignore cpu))
  (with-isa (f8) (the (unsigned-byte 8) (mem 8 addr))))

(defun f8-poke (cpu addr v)
  "V into the byte at ADDR"
  (declare (type f8 cpu) (type (unsigned-byte 16) addr) (type (unsigned-byte 8) v) (ignore cpu))
  (with-isa (f8) (set-mem 8 addr v))
  nil)
