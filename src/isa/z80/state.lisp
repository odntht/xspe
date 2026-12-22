;;;; state.lisp - the Z80's state: main and alternate registers, IX/IY, I/R, flags, interrupts, control flow.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; [Z80UM] "CPU Registers": main registers A F B C D E H L, alternate set
;;;; A' F' B' C' D' E' H' L', index registers IX and IY, SP, PC, interrupt
;;;; page I and memory refresh R. F holds S (7), Z (6), Y (5), H (4), X (3),
;;;; P/V (2), N (1), C (0). Interrupt flip-flops IFF1/IFF2 and mode IM 0/1/2.

(in-package :isa.z80)

(defisa z80 :insn-bytes :variable :width 8 :endian :little :state z80
  :doc "the Zilog Z80 CPU")

(defstruct (z80 (:conc-name z80-))
  (a 0 :type (unsigned-byte 8)) (f 0 :type (unsigned-byte 8))
  (b 0 :type (unsigned-byte 8)) (c 0 :type (unsigned-byte 8))
  (d 0 :type (unsigned-byte 8)) (e 0 :type (unsigned-byte 8))
  (h 0 :type (unsigned-byte 8)) (l 0 :type (unsigned-byte 8))
  (a2 0 :type (unsigned-byte 8)) (f2 0 :type (unsigned-byte 8))
  (b2 0 :type (unsigned-byte 8)) (c2 0 :type (unsigned-byte 8))
  (d2 0 :type (unsigned-byte 8)) (e2 0 :type (unsigned-byte 8))
  (h2 0 :type (unsigned-byte 8)) (l2 0 :type (unsigned-byte 8))
  (ix 0 :type (unsigned-byte 16))
  (iy 0 :type (unsigned-byte 16))
  (sp #xFFFF :type (unsigned-byte 16))
  (pc 0 :type (unsigned-byte 16))
  (npc 0 :type (unsigned-byte 16))
  (wz 0 :type (unsigned-byte 16))
  (q 0 :type (unsigned-byte 8))
  (i 0 :type (unsigned-byte 8))
  (r 0 :type (unsigned-byte 8))
  (iff1 0 :type (unsigned-byte 8))
  (iff2 0 :type (unsigned-byte 8))
  (im 0 :type (unsigned-byte 8))
  (eidelay 0 :type (unsigned-byte 8))
  (halt 0 :type (unsigned-byte 8))
  (irq 0 :type (unsigned-byte 8))
  (nmi 0 :type (unsigned-byte 8))
  (nmilast 0 :type (unsigned-byte 8))
  (ivec #xFF :type (unsigned-byte 8))
  (cycles 0 :type (unsigned-byte 64))
  (exc 0 :type (unsigned-byte 8))
  (refused 0 :type (unsigned-byte 8)))

(defconstant +flag-c+ #x01)
(defconstant +flag-n+ #x02)
(defconstant +flag-pv+ #x04)
(defconstant +flag-x+ #x08)
(defconstant +flag-h+ #x10)
(defconstant +flag-y+ #x20)
(defconstant +flag-z+ #x40)
(defconstant +flag-s+ #x80)
(defconstant +flag-xy+ #x28)

(defconstant +exc-refused+ 1)

(defregs z80
  (a :width 8) (b :width 8) (c :width 8) (d :width 8) (e :width 8) (h :width 8) (l :width 8)
  (a2 :width 8) (f2 :width 8) (b2 :width 8) (c2 :width 8) (d2 :width 8) (e2 :width 8) (h2 :width 8) (l2 :width 8)
  (f :width 8 :role :flags :codes t :fields ((cf 0) (nf 1) (pvf 2) (xf 3) (hf 4) (yf 5) (zf 6) (sf 7)))
  (q :width 8)
  (ix :width 16) (iy :width 16) (sp :width 16))

(defexceptions z80 :place (z80-exc cpu) :exit (return-from z80-sem 0)
  :kinds ((:not-described +exc-refused+)))

(defcontrol z80 :pc (z80-pc cpu) :npc (z80-npc cpu) :addr-width 16 :insn-bytes 1 :rel-base :pc)

(defmem z80 :order :le :addr-width 16 :bus z80-bus)
