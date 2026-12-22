;;;; state.lisp - the GameCube DSP's state: registers, stacks, memories, control flow, refusals.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The DSP of the GameCube, which the Wii and the Wii U keep for their audio:
;;;; a 16-bit DSP with two address spaces of 16-bit words, instruction memory
;;;; (IMEM) and data memory (DMEM) [GCDSPUM] 1.1. The facts the manual does
;;;; not give (the wrapping of an address register, the flags of each
;;;; result's width, the product's parts, the order of an extended opcode's
;;;; writes, which requests are masked) are Dolphin's [DOLPHINDSP], read as a
;;;; facts reference, never translated; each is cited where it is used.
;;;;
;;;; The registers [GCDSPUM] 2.1, by number (MRR, LRR and LRI name them so):
;;;;
;;;;   0-3   ar0-ar3     addressing registers
;;;;   4-7   ix0-ix3     indexing registers: what an address register steps by
;;;;   8-11  wr0-wr3     wrapping registers: the size - 1 of an address
;;;;                     register's circular buffer (#xFFFF: no wrapping)
;;;;   12-15 st0-st3     the tops of the four stacks: call, data, loop address,
;;;;                     loop counter (2.3); a read pops, a write pushes
;;;;   16 17 ac0.h ac1.h the 40-bit accumulators' high bytes, read sign-extended
;;;;   18    config      the high byte of LRS's, SRS's and SRSH's address (2.4)
;;;;   19    sr          the status register (2.5)
;;;;   20-23 prod.l prod.m1 prod.h prod.m2: the product (2.6)
;;;;   24-27 ax0.l ax1.l ax0.h ax1.h: the 32-bit accumulators' halves
;;;;   28-31 ac0.l ac1.l ac0.m ac1.m: the 40-bit accumulators' low and middle words
;;;;
;;;; Kept here as their whole values: ac (2 x 40 bits: h at 39-32, m at 31-16,
;;;; l at 15-0), ax (2 x 32 bits: h at 31-16, l at 15-0), the product's four
;;;; parts as the manual has them. The stacks keep their tops in st and the
;;;; values below in stk (stack k's entry i at 8k + i), sn the count of each;
;;;; their depths are the manual's: call 8, data 4, loop address 4, loop
;;;; counter 4 (2.3).
;;;;
;;;; Memories [GCDSPUM] 1.1, sized as Dolphin's [DOLPHINDSP] DSPCore.h:
;;;; IMEM: IRAM at #x0000-#x0FFF, IROM at #x8000-#x8FFF. DMEM: DRAM at
;;;; #x0000-#x0FFF, the coefficients (COEF) at #x1000-#x17FF, read-only, the
;;;; hardware registers (IFX) at #xFxxx. Dolphin's map (DSPMemoryMap.cpp)
;;;; reads IRAM and DRAM modulo 4096 words in their #x1000-word page and the
;;;; coefficients modulo 2048 in #x1xxx; elsewhere it logs an error. Here an
;;;; access the map has no memory for is refused, naming the address. The
;;;; ROMs' contents are the console's and are not in the tree: the machine
;;;; loads them, as it loads IRAM by DMA.
;;;;
;;;; The hardware registers are the machine's (the mailboxes, DMA, the
;;;; accelerator): a read or write at #xFxxx calls GCDSP-IFX-READ or
;;;; GCDSP-IFX-WRITE, which the machine defines again; here they refuse.
;;;;
;;;; Control flow (docs/norm.md topic 4): word addresses of 16 bits, no
;;;; delay slot. pc is the instruction; the step sets npc to pc + 1, and an
;;;; instruction of two words reads its second at npc and moves npc past it
;;;; (NEXT-WORD). HALT stops the DSP (halt = 1) with pc at itself.
;;;;
;;;; Refusal: what the description does not describe stops the step and is
;;;; named in refused (a +refused-...+), with the address in faddr where one
;;;; is involved; never a silent value.

(in-package :isa.gcdsp)

(defisa gcdsp :width 16 :endian :big :state gcdsp
  :doc "the GameCube DSP (Wii, Wii U): its opcodes, 16-bit words, from Duddie's manual")
(defisa gcdspx :width 8 :endian :big :state gcdsp
  :doc "the GameCube DSP's extended opcodes: the low byte of an opcode that allows one")

(defstruct (gcdsp (:conc-name gcdsp-))
  (ar (make-array 4 :element-type '(unsigned-byte 16) :initial-element 0)
   :type (simple-array (unsigned-byte 16) (4)))
  (ix (make-array 4 :element-type '(unsigned-byte 16) :initial-element 0)
   :type (simple-array (unsigned-byte 16) (4)))
  (wr (make-array 4 :element-type '(unsigned-byte 16) :initial-element #xFFFF)
   :type (simple-array (unsigned-byte 16) (4)))
  (st (make-array 4 :element-type '(unsigned-byte 16) :initial-element 0)
   :type (simple-array (unsigned-byte 16) (4)))
  (stk (make-array 32 :element-type '(unsigned-byte 16) :initial-element 0)
   :type (simple-array (unsigned-byte 16) (32)))
  (sn (make-array 4 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (4)))
  (ac (make-array 2 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (2)))
  (ax (make-array 2 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (2)))
  (prodl 0 :type (unsigned-byte 16))
  (prodm1 0 :type (unsigned-byte 16))
  (prodh 0 :type (unsigned-byte 8))
  (prodm2 0 :type (unsigned-byte 16))
  (sr 0 :type (unsigned-byte 16))
  (cr #xFF :type (unsigned-byte 8))
  (pc 0 :type (unsigned-byte 16))
  (npc 0 :type (unsigned-byte 16))
  (ints 0 :type (unsigned-byte 8))         ; exception levels requested (bit n: level n), exec.lisp
  (halt 0 :type (unsigned-byte 8))         ; 1: stopped by HALT
  (exc 0 :type (unsigned-byte 8))          ; this instruction's refusal (+exc-refused+), or 0
  (refused 0 :type (unsigned-byte 8))      ; what was refused (+refused-...+), kept for the machine
  (faddr 0 :type (unsigned-byte 16))       ; the address a refusal names
  (wmask 0 :type (unsigned-byte 8))        ; the accumulator words the main opcode wrote (ext.lisp)
  (xn 0 :type (unsigned-byte 8))           ; an extended opcode's pending writes: their count,
  (xr (make-array 4 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (4)))          ; their register numbers
  (xv (make-array 4 :element-type '(unsigned-byte 16) :initial-element 0)
   :type (simple-array (unsigned-byte 16) (4)))         ; their values
  (iram (make-array 4096 :element-type '(unsigned-byte 16) :initial-element 0)
   :type (simple-array (unsigned-byte 16) (4096)))
  (irom (make-array 4096 :element-type '(unsigned-byte 16) :initial-element 0)
   :type (simple-array (unsigned-byte 16) (4096)))
  (dram (make-array 4096 :element-type '(unsigned-byte 16) :initial-element 0)
   :type (simple-array (unsigned-byte 16) (4096)))
  (coef (make-array 2048 :element-type '(unsigned-byte 16) :initial-element 0)
   :type (simple-array (unsigned-byte 16) (2048))))

;;; what the step does with an instruction (gcdsp-exc)
(defconstant +exc-refused+ 1)             ; not described: the step stops

;;; what a refusal names (gcdsp-refused)
(defconstant +refused-undescribed+ 1)     ; an encoding no opcode of the manual has (exec.lisp)
(defconstant +refused-unmapped-fetch+ 2)  ; an instruction fetched where IMEM has no memory (faddr)
(defconstant +refused-unmapped-read+ 3)   ; a data or ILRR read where the map has no memory (faddr)
(defconstant +refused-unmapped-write+ 4)  ; a write where DMEM has no RAM (faddr: the coefficients too)
(defconstant +refused-stack+ 5)           ; a stack pushed past its depth or popped empty (faddr: 12-15)
(defconstant +refused-ifx+ 6)             ; a hardware register with no machine to answer (faddr)

;;; the stacks' depths [GCDSPUM] 2.3
(defconstant +depth-call+ 8)
(defconstant +depth-data+ 4)
(defconstant +depth-loop+ 4)

;;; ---- registers (docs/norm.md, topics 1 and 2) ---------------------------------------
;;;
;;; sr's bits [GCDSPUM] 2.5: C 0, O 1, Z 2 (arithmetic zero), S 3 (sign),
;;; AS 4 (above s32), TB 5 (top two bits equal), LZ 6 (logic zero), OS 7
;;; (sticky overflow), bit 8 reads 0, IE 9 (interrupts), EIE 11 (the
;;; external interrupt), AM 13 (0: products times 2), SXM 14 (40-bit
;;; mode), SU 15 (unsigned products).

(defregs gcdsp
  (ar :count 4 :width 16) (ix :count 4 :width 16) (wr :count 4 :width 16)
  (st :count 4 :width 16)
  (ac :count 2 :width 40 :storage 64) (ax :count 2 :width 32)
  (prodl :width 16) (prodm1 :width 16) (prodh :width 8) (prodm2 :width 16)
  (sr :width 16 :role :flags :codes (cbit obit zbit sbit asbit tbbit lzbit osbit)
      :fields ((cbit 0) (obit 1) (zbit 2) (sbit 3) (asbit 4) (tbbit 5) (lzbit 6) (osbit 7)
               (ie 9) (eie 11) (am 13) (sxm 14) (su 15)))
  (cr :width 8)
  (wmask :width 8 :scratch t))

(defexceptions gcdsp :place (gcdsp-exc cpu)
  :record ((:address (gcdsp-faddr cpu) 16))
  :exit (return-from gcdsp-sem 0)
  :kinds ((:not-described +exc-refused+)))

(defcontrol gcdsp :pc (gcdsp-pc cpu) :npc (gcdsp-npc cpu) :addr-width 16 :insn-bytes 1 :rel-base :pc)

;; refuse WHAT (a +refused-...+) at ADDRESS: the step stops; never a silent wrong result
(defmacro refuse (what &optional (address 0))
  `(progn (setf (gcdsp-refused cpu) ,what) (raise :not-described :address ,address)))

;; leave the body when a function it called refused
(defmacro exit-if-refused () `(when (/= (gcdsp-exc cpu) 0) (return-from gcdsp-sem 0)))

;;; ---- memories ------------------------------------------------------------------------
;;;
;;; Functions, so that a machine's area may define the hardware registers'
;;; again; each sets gcdsp-exc when it refuses, and the caller's body
;;; leaves (EXIT-IF-REFUSED in the macros below).

(declaim (notinline gcdsp-ifx-read gcdsp-ifx-write))

(defun gcdsp-ifx-read (cpu a)
  "the hardware register at A (#xFxxx): the machine's; here refused"
  (declare (type gcdsp cpu) (type (unsigned-byte 16) a))
  (setf (gcdsp-refused cpu) +refused-ifx+ (gcdsp-faddr cpu) a (gcdsp-exc cpu) +exc-refused+)
  0)

(defun gcdsp-ifx-write (cpu a v)
  "write V to the hardware register at A (#xFxxx): the machine's; here refused"
  (declare (type gcdsp cpu) (type (unsigned-byte 16) a v) (ignore v))
  (setf (gcdsp-refused cpu) +refused-ifx+ (gcdsp-faddr cpu) a (gcdsp-exc cpu) +exc-refused+)
  nil)

(defun gcdsp-imem-read (cpu a)
  "the IMEM word at A: IRAM (#x0xxx) or IROM (#x8xxx); elsewhere refused"
  (declare (type gcdsp cpu) (type (unsigned-byte 16) a))
  (case (ash a -12)
    (0 (aref (gcdsp-iram cpu) (logand a #xFFF)))
    (8 (aref (gcdsp-irom cpu) (logand a #xFFF)))
    (t (setf (gcdsp-refused cpu) +refused-unmapped-read+ (gcdsp-faddr cpu) a (gcdsp-exc cpu) +exc-refused+)
       0)))

(defun gcdsp-dmem-read (cpu a)
  "the DMEM word at A: DRAM (#x0xxx), COEF (#x1xxx), a hardware register (#xFxxx); elsewhere refused"
  (declare (type gcdsp cpu) (type (unsigned-byte 16) a))
  (case (ash a -12)
    (0 (aref (gcdsp-dram cpu) (logand a #xFFF)))
    (1 (aref (gcdsp-coef cpu) (logand a #x7FF)))
    (15 (gcdsp-ifx-read cpu a))
    (t (setf (gcdsp-refused cpu) +refused-unmapped-read+ (gcdsp-faddr cpu) a (gcdsp-exc cpu) +exc-refused+)
       0)))

(defun gcdsp-dmem-write (cpu a v)
  "write V to the DMEM word at A: DRAM or a hardware register; the coefficients and the rest refuse"
  (declare (type gcdsp cpu) (type (unsigned-byte 16) a v))
  (case (ash a -12)
    (0 (setf (aref (gcdsp-dram cpu) (logand a #xFFF)) v) nil)
    (15 (gcdsp-ifx-write cpu a v))
    (t (setf (gcdsp-refused cpu) +refused-unmapped-write+ (gcdsp-faddr cpu) a (gcdsp-exc cpu) +exc-refused+)
       nil)))

;; a body's accesses: the word, the body left when the access refused
(defmacro dmem (a)
  (let ((v (gensym "V")))
    `(let ((,v (gcdsp-dmem-read cpu (wrap 16 ,a)))) (exit-if-refused) ,v)))
(defmacro set-dmem (a v) `(progn (gcdsp-dmem-write cpu (wrap 16 ,a) (wrap 16 ,v)) (exit-if-refused)))
(defmacro imem (a)
  (let ((v (gensym "V")))
    `(let ((,v (gcdsp-imem-read cpu (wrap 16 ,a)))) (exit-if-refused) ,v)))

;; the second word of a two-word opcode: read at npc, npc moved past it
(defmacro next-word ()
  (let ((v (gensym "W")))
    `(let ((,v (imem (gcdsp-npc cpu))))
       (setf (gcdsp-npc cpu) (wrap 16 (+ (gcdsp-npc cpu) 1)))
       ,v)))
