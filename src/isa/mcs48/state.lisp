;;;; state.lisp - Intel MCS-48 (8048/8049/8035/8039) architectural state.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Intel MCS-48 8-bit Harvard microcontroller:
;;;;   - 8-bit accumulator A
;;;;   - 8-bit PSW: CY(7) AC(6) F0(5) BS(4) 1(3) SP2..0(2:0)
;;;;   - 1-bit user flag F1 (separate from PSW)
;;;;   - 12-bit Program Counter PC (000h-FFFh) and 1-bit Memory Bank Flag DBF (bit 11)
;;;;   - 64/128/256-byte internal RAM: Bank 0 R0-R7 (00h-07h), 8-level stack (08h-17h),
;;;;     Bank 1 R0-R7 (18h-1Fh), general scratchpad (20h-3Fh / 7Fh / FFh)
;;;;   - 8-bit Timer/Counter T with 5-bit prescaler (/32 in timer mode) and T1 falling-edge mode
;;;;   - Quasi-bidirectional ports BUS, P1, P2 and 4-bit expander ports P4-P7
;;;;   - Vectors: 000h Reset, 003h External /INT, 007h Timer/Counter overflow

(in-package :isa.mcs48)

(defisa mcs48 :width 8 :endian :little :state mcs48
  :doc "the Intel MCS-48 (8048/8049/8035/8039) microcontroller")

(defstruct (mcs48 (:conc-name mcs48-))
  (a 0 :type (unsigned-byte 8))
  (psw #x08 :type (unsigned-byte 8))
  (f1 0 :type (unsigned-byte 8))
  (pc 0 :type (unsigned-byte 16))
  (npc 0 :type (unsigned-byte 16))
  (dbf 0 :type (unsigned-byte 8))
  (timer 0 :type (unsigned-byte 8))
  (tprescale 0 :type (unsigned-byte 8))
  (tmode 0 :type (unsigned-byte 8)) ; 0=stopped, 1=timer, 2=counter
  (tf 0 :type (unsigned-byte 8))
  (tirq-en 0 :type (unsigned-byte 8))
  (tirq-pend 0 :type (unsigned-byte 8))
  (irq-en 0 :type (unsigned-byte 8))
  (irq 0 :type (unsigned-byte 8))
  (in-irq 0 :type (unsigned-byte 8))
  (t0 0 :type (unsigned-byte 8))
  (t1 0 :type (unsigned-byte 8))
  (t1-last 0 :type (unsigned-byte 8))
  (p1 #xFF :type (unsigned-byte 8))
  (p2 #xFF :type (unsigned-byte 8))
  (bus #xFF :type (unsigned-byte 8))
  (ram-mask #x7F :type (unsigned-byte 8)) ; 3Fh = 64B (8048/8035), 7Fh = 128B (8049/8039)
  (ram (make-array 256 :element-type '(unsigned-byte 8) :initial-element 0)
       :type (simple-array (unsigned-byte 8) (256)))
  (cycles 0 :type (unsigned-byte 64))
  (exc 0 :type (unsigned-byte 8))
  (refused 0 :type (unsigned-byte 8)))

(defconstant +psw-cy+      #x80)
(defconstant +psw-ac+      #x40)
(defconstant +psw-f0+      #x20)
(defconstant +psw-bs+      #x10)
(defconstant +psw-fixed+   #x08)
(defconstant +psw-sp-mask+ #x07)

(defconstant +vec-reset+ #x000)
(defconstant +vec-irq+   #x003)
(defconstant +vec-timer+ #x007)

(defconstant +exc-refused+ 1)

(defregs mcs48
  (a :width 8) (timer :width 8) (f1 :width 8) (dbf :width 8)
  (p1 :width 8) (p2 :width 8) (bus :width 8)
  (psw :width 8 :role :flags :codes (ac cy)
       :fields ((sp0 0) (sp1 1) (sp2 2) (bs 4) (f0 5) (ac 6) (cy 7))))

(defexceptions mcs48 :place (mcs48-exc cpu)
  :kinds ((:not-described +exc-refused+)))

(defcontrol mcs48 :pc (mcs48-pc cpu) :npc (mcs48-npc cpu) :addr-width 12 :insn-bytes 1 :rel-base :pc)

(defmem mcs48 :order :le :addr-width 12 :bus mcs48-bus)
