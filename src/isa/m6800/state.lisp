;;;; state.lisp - Motorola MC6800/MC6801/MC6803 state: A/B (D), X, SP, CC, PC, interrupts.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Motorola MC6800 / MC6801 / MC6803 8/16-bit big-endian microprocessor:
;;;;   - 8-bit accumulators A and B (concatenated as 16-bit D = (A << 8) | B on 6801/6803)
;;;;   - 16-bit index register X and 16-bit stack pointer SP (points to next free slot)
;;;;   - 8-bit Condition Code register CC: 1(7) 1(6) H(5) I(4) N(3) Z(2) V(1) C(0)
;;;;   - 16-bit Program Counter PC
;;;;   - Vectors at FFF8h-FFFFh (IRQ, SWI, NMI, RESET) plus 6801/6803 internal vectors FFF0h-FFF7h

(in-package :isa.m6800)

(defisa m6800 :sizer m6800-form-bytes :width 8 :endian :big :state m6800
  :doc "the Motorola MC6800 / MC6801 / MC6803 CPU")

(defstruct (m6800 (:conc-name m6800-))
  (a 0 :type (unsigned-byte 8))
  (b 0 :type (unsigned-byte 8))
  (x 0 :type (unsigned-byte 16))
  (sp 0 :type (unsigned-byte 16))
  (cc #xD0 :type (unsigned-byte 8))
  (pc 0 :type (unsigned-byte 16))
  (npc 0 :type (unsigned-byte 16))
  (irq 0 :type (unsigned-byte 8))
  (nmi 0 :type (unsigned-byte 8))
  (nmilast 0 :type (unsigned-byte 8))
  ;; MC6801/MC6803 internal interrupt lines (ICF, OCF, TOF, SCI)
  (icf 0 :type (unsigned-byte 8))
  (ocf 0 :type (unsigned-byte 8))
  (tof 0 :type (unsigned-byte 8))
  (sci 0 :type (unsigned-byte 8))
  (wai 0 :type (unsigned-byte 8))
  (cycles 0 :type (unsigned-byte 64))
  (exc 0 :type (unsigned-byte 8))
  (refused 0 :type (unsigned-byte 8)))

(defconstant +cc-c+     #x01)
(defconstant +cc-v+     #x02)
(defconstant +cc-z+     #x04)
(defconstant +cc-n+     #x08)
(defconstant +cc-i+     #x10)
(defconstant +cc-h+     #x20)
(defconstant +cc-fixed+ #xC0)

(defconstant +vec-sci+   #xFFF0)
(defconstant +vec-tof+   #xFFF2)
(defconstant +vec-ocf+   #xFFF4)
(defconstant +vec-icf+   #xFFF6)
(defconstant +vec-irq+   #xFFF8)
(defconstant +vec-swi+   #xFFFA)
(defconstant +vec-nmi+   #xFFFC)
(defconstant +vec-reset+ #xFFFE)

(defconstant +exc-refused+ 1)

(defregs m6800
  (a :width 8) (b :width 8)
  (cc :width 8 :role :flags :codes (cf vf zf nf hf)
      :fields ((cf 0) (vf 1) (zf 2) (nf 3) (imf 4) (hf 5)))
  (x :width 16) (sp :width 16))

(defexceptions m6800 :place (m6800-exc cpu)
  :kinds ((:not-described +exc-refused+)))

(defcontrol m6800 :pc (m6800-pc cpu) :npc (m6800-npc cpu) :addr-width 16 :insn-bytes 1 :rel-base :pc)

(defmem m6800 :order :be :addr-width 16 :bus m6800-bus)
