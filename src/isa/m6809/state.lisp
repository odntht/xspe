;;;; state.lisp - the Motorola MC6809 state: A/B (D), X/Y/U/S, DP, CC, PC, interrupts.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Motorola MC6809/MC6809E 8/16-bit big-endian microprocessor:
;;;;   - 8-bit accumulators A and B, concatenated as 16-bit D = (A << 8) | B
;;;;   - 16-bit index/stack pointers X, Y, U (user stack), S (hardware stack)
;;;;   - 8-bit Direct Page register DP (high byte for direct addressing)
;;;;   - 8-bit Condition Code register CC: E(7) F(6) H(5) I(4) N(3) Z(2) V(1) C(0)
;;;;   - 16-bit Program Counter PC
;;;;   - Vectors at FFF2h-FFFFh (SWI3, SWI2, FIRQ, IRQ, SWI, NMI, RESET)

(in-package :isa.m6809)

(defisa m6809 :sizer m6809-form-bytes :width 8 :endian :big :state m6809
  :doc "the Motorola MC6809 CPU")

(defstruct (m6809 (:conc-name m6809-))
  (a 0 :type (unsigned-byte 8))
  (b 0 :type (unsigned-byte 8))
  (x 0 :type (unsigned-byte 16))
  (y 0 :type (unsigned-byte 16))
  (u 0 :type (unsigned-byte 16))
  (s 0 :type (unsigned-byte 16))
  (dp 0 :type (unsigned-byte 8))
  (cc #x50 :type (unsigned-byte 8))
  (pc 0 :type (unsigned-byte 16))
  (npc 0 :type (unsigned-byte 16))
  (irq 0 :type (unsigned-byte 8))
  (firq 0 :type (unsigned-byte 8))
  (nmi 0 :type (unsigned-byte 8))
  (nmilast 0 :type (unsigned-byte 8))
  (nmi-armed 0 :type (unsigned-byte 8))
  (cwai 0 :type (unsigned-byte 8))
  (sync 0 :type (unsigned-byte 8))
  (cycles 0 :type (unsigned-byte 64))
  (exc 0 :type (unsigned-byte 8))
  (refused 0 :type (unsigned-byte 8)))

(defconstant +cc-c+ #x01)
(defconstant +cc-v+ #x02)
(defconstant +cc-z+ #x04)
(defconstant +cc-n+ #x08)
(defconstant +cc-i+ #x10)
(defconstant +cc-h+ #x20)
(defconstant +cc-f+ #x40)
(defconstant +cc-e+ #x80)

(defconstant +vec-swi3+  #xFFF2)
(defconstant +vec-swi2+  #xFFF4)
(defconstant +vec-firq+  #xFFF6)
(defconstant +vec-irq+   #xFFF8)
(defconstant +vec-swi+   #xFFFA)
(defconstant +vec-nmi+   #xFFFC)
(defconstant +vec-reset+ #xFFFE)

(defconstant +exc-refused+ 1)

(defregs m6809
  (a :width 8) (b :width 8) (dp :width 8)
  (cc :width 8 :role :flags :codes (cf vf zf nf hf)
      :fields ((cf 0) (vf 1) (zf 2) (nf 3) (imf 4) (hf 5) (fmf 6) (ef 7)))
  (x :width 16) (y :width 16) (u :width 16) (s :width 16))

(defexceptions m6809 :place (m6809-exc cpu)
  :kinds ((:not-described +exc-refused+)))

(defcontrol m6809 :pc (m6809-pc cpu) :npc (m6809-npc cpu) :addr-width 16 :insn-bytes 1 :rel-base :pc)

(defmem m6809 :order :be :addr-width 16 :bus m6809-bus)
