;;;; state.lisp - Sony SPC700 architectural state: A, X, Y (YA), SP, PSW, PC.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Sony SPC700 / S-SMP 8-bit little-endian audio microprocessor:
;;;;   - 8-bit accumulators/indices A, X, Y (16-bit YA = (Y << 8) | A)
;;;;   - 8-bit stack pointer SP addressing page 1 (0100h + SP)
;;;;   - 8-bit PSW: N(7) V(6) P(5) B(4) H(3) I(2) Z(1) C(0)
;;;;     (P selects direct page 0000h vs 0100h)
;;;;   - 16-bit Program Counter PC; Reset vector at FFFEh, BRK at FFDEh, TCALL 0..15 at FFDEh..FFC0h

(in-package :isa.spc700)

(defisa spc700 :width 8 :endian :little :state spc700
  :doc "the Sony SPC700 8-bit audio CPU")

(defstruct (spc700 (:conc-name spc700-))
  (a 0 :type (unsigned-byte 8))
  (x 0 :type (unsigned-byte 8))
  (y 0 :type (unsigned-byte 8))
  (sp #xEF :type (unsigned-byte 8))
  (psw #x02 :type (unsigned-byte 8))
  (pc 0 :type (unsigned-byte 16))
  (npc 0 :type (unsigned-byte 16))
  (stopped 0 :type (unsigned-byte 8))
  (cycles 0 :type (unsigned-byte 64))
  (exc 0 :type (unsigned-byte 8))
  (refused 0 :type (unsigned-byte 8)))

(defconstant +psw-c+ #x01)
(defconstant +psw-z+ #x02)
(defconstant +psw-i+ #x04)
(defconstant +psw-h+ #x08)
(defconstant +psw-b+ #x10)
(defconstant +psw-p+ #x20)
(defconstant +psw-v+ #x40)
(defconstant +psw-n+ #x80)

(defconstant +vec-brk+   #xFFDE)
(defconstant +vec-reset+ #xFFFE)

(defconstant +exc-refused+ 1)

(defregs spc700
  (a :width 8) (x :width 8) (y :width 8) (sp :width 8)
  (psw :width 8 :role :flags :codes (cf zf hf vf nf)
       :fields ((cf 0) (zf 1) (imf 2) (hf 3) (bf 4) (pf 5) (vf 6) (nf 7))))

(defexceptions spc700 :place (spc700-exc cpu) :exit (return-from spc700-sem 0)
  :kinds ((:not-described +exc-refused+)))

(defcontrol spc700 :pc (spc700-pc cpu) :npc (spc700-npc cpu) :addr-width 16 :insn-bytes 1 :rel-base :pc)

(defmem spc700 :order :le :addr-width 16 :bus spc700-bus)
