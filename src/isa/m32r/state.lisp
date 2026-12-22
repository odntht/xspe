;;;; state.lisp - M32R/M32RX/M32R2 architected state, control registers and helpers.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Renesas M32R architecture [M32R2MAN] [BINUTILS]:
;;;; - 16 general-purpose 32-bit registers r0..r15 (r13 = fp, r14 = lr, r15 = sp).
;;;;   r15 aliases SPI (interrupt stack pointer, cr2) when PSW.SM = 0, and
;;;;   SPU (user stack pointer, cr3) when PSW.SM = 1.
;;;; - Control registers (mvfc / mvtc):
;;;;     cr0  PSW   16-bit: [15] BSM, [14] BIE, [8] BC, [7] SM, [6] IE, [0] C
;;;;     cr1  CBR   Condition bit register (bit 0 = PSW.C)
;;;;     cr2  SPI   Interrupt stack pointer (aliases r15 when SM = 0)
;;;;     cr3  SPU   User stack pointer (aliases r15 when SM = 1)
;;;;     cr5  EVB   Exception vector base (M32R2)
;;;;     cr6  BPC   Backup PC
;;;;     cr8  BBPSW Backup BPSW ([7] SM, [6] IE, [0] C)
;;;;     cr14 BBPC  Backup BPC
;;;; - 56-bit signed DSP accumulators: a0 (base M32R), a0 and a1 (M32RX / M32R2),
;;;;   stored sign-extended to 64 bits.
;;;; - Lock flag (lock / unlock atomic memory pair).
;;;; - Big-endian 32-bit flat byte-addressed memory; instructions are 16-bit
;;;;   (bit 15 = 0) or 32-bit (bit 31 = 1, 4-byte aligned), with M32RX/M32R2
;;;;   parallel 16+16 packets marked by bit 15 = 1 in the right halfword.

(in-package :isa.m32r)

(defisa m32r :width 32 :endian :big :state m32r
  :doc "Mitsubishi/Renesas 32-bit M32R/M32RX/M32R2 RISC architecture")

(defstruct (m32r (:conc-name m32r-))
  (r (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (16)))
  (a0 0 :type (unsigned-byte 64))       ; 56-bit signed accumulator a0, sign-extended to 64 bits
  (a1 0 :type (unsigned-byte 64))       ; 56-bit signed accumulator a1 (M32RX / M32R2)
  (psw 0 :type (unsigned-byte 16))      ; [15:8]=BPSW(BSM,BIE,BC), [7:0]=PSW(SM,IE,C), mask #xC1C1
  (bbpsw 0 :type (unsigned-byte 8))     ; backup BPSW, mask #xC1
  (spi 0 :type (unsigned-byte 32))      ; inactive interrupt SP when SM=1
  (spu 0 :type (unsigned-byte 32))      ; inactive user SP when SM=0
  (evb 0 :type (unsigned-byte 32))      ; exception vector base (cr5)
  (bpc 0 :type (unsigned-byte 32))      ; backup PC (cr6)
  (bbpc 0 :type (unsigned-byte 32))     ; backup BPC (cr14)
  (lock 0 :type (unsigned-byte 8))      ; atomic lock flag (0 or 1)
  (pc 0 :type (unsigned-byte 32))       ; current instruction byte address
  (npc 0 :type (unsigned-byte 32))      ; next instruction byte address
  (exc 0 :type (unsigned-byte 8))       ; pending exception, polled by run loop
  (trap-vec 0 :type (unsigned-byte 8))) ; last TRAP #uimm4 vector number

;;; pending exceptions (m32r-exc)
(defconstant +exc-none+ 0)
(defconstant +exc-illegal+ 1)
(defconstant +exc-trap+ 2)

(defexceptions m32r :place (m32r-exc cpu)
  :kinds ((:illegal +exc-illegal+) (:trap +exc-trap+)))

(defregs m32r
  (gpr :count 16 :width 32 :role :gpr :slot m32r-r)
  (psw :width 16 :role :flags :codes (c) :slot m32r-psw
       :fields ((c 0) (ie 6) (sm 7) (bc 8) (bie 14) (bsm 15)))
  (a0 :width 64 :slot m32r-a0)
  (a1 :width 64 :slot m32r-a1)
  (bbpsw :width 8 :slot m32r-bbpsw)
  (spi :width 32 :slot m32r-spi)
  (spu :width 32 :slot m32r-spu)
  (evb :width 32 :slot m32r-evb)
  (bpc :width 32 :slot m32r-bpc)
  (bbpc :width 32 :slot m32r-bbpc)
  (lock :width 8 :slot m32r-lock))

(defcontrol m32r :pc (m32r-pc cpu) :npc (m32r-npc cpu)
  :addr-width 32 :storage 32 :insn-bytes 2 :rel-base :current)

(defmem m32r :order :be :addr-width 32)

;;; ---- condition bit and PSW helpers ----------------------------------------

(defun m32r-cond (cpu)
  "Read PSW.C (condition bit, 0 or 1)."
  (declare (type m32r cpu))
  (logand (m32r-psw cpu) 1))

(defun m32r-set-cond (cpu bit)
  "Write PSW.C (condition bit, 0 or 1)."
  (declare (type m32r cpu) (type (unsigned-byte 8) bit))
  (setf (m32r-psw cpu)
        (logior (logand (m32r-psw cpu) #xFFFE) (logand bit 1)))
  nil)

(defun m32r-write-psw-raw (cpu new-psw)
  "Update PSW (masked to #xC1C1), banking r15 between SPI (SM=0) and SPU (SM=1)."
  (declare (type m32r cpu) (type (unsigned-byte 16) new-psw))
  (let* ((old (m32r-psw cpu))
         (val (logand new-psw #xC1C1))
         (old-sm (logand (ash old -7) 1))
         (new-sm (logand (ash val -7) 1)))
    (when (/= old-sm new-sm)
      (let ((cur-sp (aref (m32r-r cpu) 15)))
        (if (= old-sm 0)
            (progn (setf (m32r-spi cpu) cur-sp)
                   (setf (aref (m32r-r cpu) 15) (m32r-spu cpu)))
            (progn (setf (m32r-spu cpu) cur-sp)
                   (setf (aref (m32r-r cpu) 15) (m32r-spi cpu))))))
    (setf (m32r-psw cpu) val))
  nil)

(defun m32r-cr-read (cpu idx)
  "Read M32R control register CR[IDX] (0..15)."
  (declare (type m32r cpu) (type (unsigned-byte 8) idx))
  (case (logand idx #xF)
    (0 (m32r-psw cpu))
    (1 (m32r-cond cpu))
    (2 (if (= (logand (ash (m32r-psw cpu) -7) 1) 0)
           (aref (m32r-r cpu) 15)
           (m32r-spi cpu)))
    (3 (if (/= (logand (ash (m32r-psw cpu) -7) 1) 0)
           (aref (m32r-r cpu) 15)
           (m32r-spu cpu)))
    (5 (m32r-evb cpu))
    (6 (m32r-bpc cpu))
    (8 (m32r-bbpsw cpu))
    (14 (m32r-bbpc cpu))
    (t 0)))

(defun m32r-cr-write (cpu idx val)
  "Write M32R control register CR[IDX] (0..15)."
  (declare (type m32r cpu) (type (unsigned-byte 8) idx) (type (unsigned-byte 32) val))
  (case (logand idx #xF)
    (0 (m32r-write-psw-raw cpu (wrap 16 val)))
    (1 (m32r-set-cond cpu (logand val 1)))
    (2 (if (= (logand (ash (m32r-psw cpu) -7) 1) 0)
           (setf (aref (m32r-r cpu) 15) val)
           (setf (m32r-spi cpu) val)))
    (3 (if (/= (logand (ash (m32r-psw cpu) -7) 1) 0)
           (setf (aref (m32r-r cpu) 15) val)
           (setf (m32r-spu cpu) val)))
    (5 (setf (m32r-evb cpu) (logand val #xFFFFFFFC)))
    (6 (setf (m32r-bpc cpu) (logand val #xFFFFFFFC)))
    (8 (setf (m32r-bbpsw cpu) (logand val #xC1)))
    (14 (setf (m32r-bbpc cpu) (logand val #xFFFFFFFC)))
    (t nil))
  nil)

;;; ---- 56-bit accumulator helpers -------------------------------------------

(defun m32r-acc-read (cpu idx)
  "Read accumulator IDX (0 = a0, 1 = a1) as a signed 56-bit integer (in signed-byte 64)."
  (declare (type m32r cpu) (type (unsigned-byte 8) idx))
  (let ((raw (if (= (logand idx 1) 0) (m32r-a0 cpu) (m32r-a1 cpu))))
    (the (signed-byte 64) (sext 56 raw))))

(defun m32r-acc-write (cpu idx val)
  "Write signed 64-bit VAL truncated to 56 bits and sign-extended to 64 bits into accumulator IDX."
  (declare (type m32r cpu) (type (unsigned-byte 8) idx) (type (signed-byte 64) val))
  (let ((u (wrap 64 (sext 56 val))))
    (if (= (logand idx 1) 0)
        (setf (m32r-a0 cpu) u)
        (setf (m32r-a1 cpu) u)))
  nil)

;;; ---- 32-bit signed/unsigned division helpers ------------------------------

(defun m32r-sdiv (a b)
  "Signed 32-bit quotient A / B (truncating toward zero); INT_MIN / -1 wraps to INT_MIN."
  (declare (type (signed-byte 32) a b))
  (if (and (= a -2147483648) (= b -1))
      #x80000000
      (wrap 32 (truncate a b))))

(defun m32r-srem (a b)
  "Signed 32-bit remainder A % B (sign follows dividend); INT_MIN % -1 is 0."
  (declare (type (signed-byte 32) a b))
  (if (and (= a -2147483648) (= b -1))
      0
      (wrap 32 (rem a b))))
