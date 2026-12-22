;;;; state.lisp - Texas Instruments TMS9900 16-bit memory-to-memory CPU state.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; TI TMS9900 big-endian 16-bit workspace-register architecture:
;;;;   - WP (16-bit Workspace Pointer): base address of R0..R15 in RAM (WP + 2*r)
;;;;   - PC (16-bit Program Counter): even word-aligned instruction pointer
;;;;   - ST (16-bit Status Register):
;;;;       15=L> (logical greater), 14=A> (arithmetic greater), 13=EQ (equal),
;;;;       12=C (carry), 11=OV (overflow), 10=OP (odd parity), 9=X (XOP active),
;;;;       3..0=IM (4-bit interrupt mask: levels 0..IM enabled)
;;;;   - Hardware vectors: 0000h Reset (WP, PC), 0004h..003Ch IRQ levels 1..15,
;;;;       0040h..007Ch XOP 0..15.

(in-package :isa.tms9900)

(defisa tms9900 :width 16 :endian :big :state tms9900
  :doc "the Texas Instruments TMS9900 16-bit workspace-register microprocessor")

(defstruct (tms9900 (:conc-name tms9900-))
  (wp 0 :type (unsigned-byte 16))
  (pc 0 :type (unsigned-byte 16))
  (npc 0 :type (unsigned-byte 16))
  (st 0 :type (unsigned-byte 16))
  (idle 0 :type (unsigned-byte 8))
  (irq-pend 0 :type (unsigned-byte 8))
  (irq-level 15 :type (unsigned-byte 8))
  (cycles 0 :type (unsigned-byte 64))
  (exc 0 :type (unsigned-byte 8))
  (refused 0 :type (unsigned-byte 8)))

(defconstant +st-lgt+     #x8000)
(defconstant +st-agt+     #x4000)
(defconstant +st-eq+      #x2000)
(defconstant +st-c+       #x1000)
(defconstant +st-ov+      #x0800)
(defconstant +st-op+      #x0400)
(defconstant +st-x+       #x0200)
(defconstant +st-im-mask+ #x000F)

(defconstant +exc-refused+ 1)

(defregs tms9900
  (wp :width 16)
  (st :width 16 :role :flags :codes (op ov c eq agt lgt)
      :fields ((im0 0) (im1 1) (im2 2) (im3 3) (x 9) (op 10) (ov 11) (c 12) (eq 13) (agt 14) (lgt 15))))

(defexceptions tms9900 :place (tms9900-exc cpu) :exit (return-from tms9900-sem 0)
  :kinds ((:not-described +exc-refused+)))

(defcontrol tms9900 :pc (tms9900-pc cpu) :npc (tms9900-npc cpu) :addr-width 16 :insn-bytes 2 :rel-base :pc)

(defmem tms9900 :order :be :addr-width 16 :bus tms9900-bus)
