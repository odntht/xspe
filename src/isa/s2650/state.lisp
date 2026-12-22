;;;; state.lisp - Signetics 2650 8-bit microprocessor architectural state.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Signetics 2650 8-bit microprocessor:
;;;;   - 7 general 8-bit registers: R0 (shared) + Bank 0 (R1..R3) + Bank 1 (R1'..R3')
;;;;   - PSU (Program Status Upper): S(7), F(6), II(5), SP2..0(2..0)
;;;;   - PSL (Program Status Lower): CC1..0(7..6), IDC(5), RS(4), WC(3), OVF(2), COM(1), C(0)
;;;;   - 15-bit paged PC (2-bit page 0..3 + 13-bit page offset 0000h..1FFFh)
;;;;   - 8-level 15-bit hardware Return Address Stack (RAS)

(in-package :isa.s2650)

(defisa s2650 :width 8 :endian :big :state s2650
  :doc "the Signetics 2650 8-bit microprocessor")

(defstruct (s2650 (:conc-name s2650-))
  ;; 0=R0, 1..3=Bank0 R1..R3, 4..6=Bank1 R1'..R3'
  (reg (make-array 7 :element-type '(unsigned-byte 8) :initial-element 0)
       :type (simple-array (unsigned-byte 8) (7)))
  (psu #x20 :type (unsigned-byte 8)) ; II=1 on reset
  (psl #x00 :type (unsigned-byte 8))
  (pc 0 :type (unsigned-byte 16))
  (npc 0 :type (unsigned-byte 16))
  (ras (make-array 8 :element-type '(unsigned-byte 16) :initial-element 0)
       :type (simple-array (unsigned-byte 16) (8)))
  (halt 0 :type (unsigned-byte 8))
  (irq 0 :type (unsigned-byte 8))
  (irq-vec 0 :type (unsigned-byte 8))
  (cycles 0 :type (unsigned-byte 64))
  (exc 0 :type (unsigned-byte 8))
  (refused 0 :type (unsigned-byte 8)))

(defconstant +psu-s+       #x80)
(defconstant +psu-f+       #x40)
(defconstant +psu-ii+      #x20)
(defconstant +psu-sp-mask+ #x07)

(defconstant +psl-cc-mask+ #xC0)
(defconstant +psl-idc+     #x20)
(defconstant +psl-rs+      #x10)
(defconstant +psl-wc+      #x08)
(defconstant +psl-ovf+     #x04)
(defconstant +psl-com+     #x02)
(defconstant +psl-c+       #x01)

(defconstant +io-ctrl+ #x100)
(defconstant +io-data+ #x101)

(defconstant +exc-refused+ 1)

(defregs s2650
  (psu :width 8 :role :flags :codes ()
       :fields ((sp0 0) (sp1 1) (sp2 2) (ii 5) (f 6) (s 7)))
  (psl :width 8 :role :flags :codes (c ovf idc cc0 cc1)
       :fields ((c 0) (com 1) (ovf 2) (wc 3) (rs 4) (idc 5) (cc0 6) (cc1 7))))

(defexceptions s2650 :place (s2650-exc cpu)
  :kinds ((:not-described +exc-refused+)))

(defcontrol s2650 :pc (s2650-pc cpu) :npc (s2650-npc cpu) :addr-width 15 :insn-bytes 1 :rel-base :pc)

(defmem s2650 :order :be :addr-width 15 :bus s2650-bus)
