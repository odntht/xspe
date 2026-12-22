;;;; state.lisp - ARC architected state shared by the 16-bit and 32-bit ISAs.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Two instruction sets, one state (the same arrangement as AArch32's A32
;;;; and T16). Data memory is little-endian. An instruction is one or two
;;;; little-endian halfwords, and the high halfword of a 32-bit instruction
;;;; is stored first (middle-endian; gas md_number_to_chars_midend). The
;;;; fetch is in exec.lisp. defmem is one declaration for the state, so both
;;;; ISAs share it.
;;;;
;;;; r0-r31 are the general registers (r26 gp, r27 fp, r28 sp, r29 ilink1,
;;;; r30 ilink2, r31 blink). r60 is LP_COUNT. r61 is reserved. r62 is the
;;;; LIMM marker and a write to it is ignored. A read of r63 is the PCL,
;;;; (pc & ~3), and a write to it is ignored. The file has 64 slots so those
;;;; numbers are indices. LP_START and LP_END are their own places, also
;;;; visible to LR/SR. STATUS32 is the flags register. Z N C V are bits
;;;; 11 10 9 8 on every model here. DE L IE are the delay, loop-disable and
;;;; interrupt-enable bits the step and the control instructions use.
;;;;
;;;; Aux registers are a fixed array of 4096 words. An address at or above
;;;; 4096 is the exception :aux. STATUS32, LP_START, LP_END, PC, IDENTITY
;;;; and the exception registers are views of the places below, not a second
;;;; copy in the array. SR to PC and to IDENTITY is ignored.

(in-package :isa.arc)

(defisa arc32 :width 32 :endian :little :state arc
  :doc "32-bit ARC instruction. The high halfword is the first in memory")
(defisa arc16 :width 16 :endian :little :state arc
  :doc "16-bit ARC instruction, one little-endian halfword")

(defstruct (arc (:conc-name arc-))
  (gpr (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (64)))
  (status 0 :type (unsigned-byte 32))
  (pc 0 :type (unsigned-byte 32))
  (npc 0 :type (unsigned-byte 32))
  (exc 0 :type (unsigned-byte 8))
  (aux (make-array 4096 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (4096)))
  (limm0 0 :type (unsigned-byte 32))
  (limm1 0 :type (unsigned-byte 32))
  (dly 0 :type (unsigned-byte 8))
  (dtarget 0 :type (unsigned-byte 32))
  (dtaken 0 :type (unsigned-byte 8))
  (dcall 0 :type (unsigned-byte 8))
  (indelay 0 :type (unsigned-byte 8))
  (lp-start 0 :type (unsigned-byte 32))
  (lp-end 0 :type (unsigned-byte 32))
  (res-addr 0 :type (unsigned-byte 32))
  (res-ok 0 :type (unsigned-byte 8))
  (eret 0 :type (unsigned-byte 32))
  (erstatus 0 :type (unsigned-byte 32))
  (ecr 0 :type (unsigned-byte 32))
  (efa 0 :type (unsigned-byte 32)))

(defconstant +exc-none+ 0)
(defconstant +exc-illegal+ 1)
(defconstant +exc-div0+ 2)
(defconstant +exc-break+ 3)
(defconstant +exc-swi+ 4)
(defconstant +exc-trap+ 5)
(defconstant +exc-sleep+ 6)
(defconstant +exc-align+ 7)
(defconstant +exc-aux+ 8)

(defexceptions arc :place (arc-exc cpu)
  :kinds ((:illegal +exc-illegal+) (:div0 +exc-div0+) (:break +exc-break+)
          (:swi +exc-swi+) (:trap +exc-trap+) (:sleep +exc-sleep+)
          (:align +exc-align+) (:aux +exc-aux+)))

(defregs arc
  (gpr :count 64 :width 32 :role :gpr :slot arc-gpr)
  (status32 :width 32 :role :flags :codes (v c n z) :slot arc-status
            :fields ((h 0) (ae 5) (de 6) (u 7) (v 8) (c 9) (n 10) (z 11)
                     (l 12) (dz 13) (sc 14) (es 15) (ad 19) (us 20) (ie 31))))

;; Delay is handled by the step (exec.lisp), so :delay stays 0. A branch
;; body that used core's delay would add insn-bytes, and that is :variable.
(defcontrol arc :pc (arc-pc cpu) :npc (arc-npc cpu)
  :addr-width 32 :insn-bytes :variable :delay 0)

(defmem arc :order :le :addr-width 32)
