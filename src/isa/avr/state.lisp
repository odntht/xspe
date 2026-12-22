;;;; state.lisp - AVR's architected state, memory spaces and helpers.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; [AVRISAM] chapters 2-4: 32 general-purpose 8-bit registers r0-r31
;;;; (register pairs X = r27:r26, Y = r29:r28, Z = r31:r30), 8-bit SREG
;;;; (I T H S V N Z C), 16-bit stack pointer SP (post-decrement on push,
;;;; pre-increment on pop), extended address registers RAMPD/RAMPX/RAMPY/RAMPZ
;;;; and EIND, and word-addressed program counter PC (16 or 22 bits).
;;;;
;;;; Harvard memory layout in core's 32-bit flat guest memory (matching GNU
;;;; binutils' AVR ELF LMA convention [BINUTILS]):
;;;;   #x000000..#x7FFFFF  program flash (little-endian 16-bit instruction words)
;;;;   #x800000..#x8FFFFF  data space (mapped GPRs/I/O + SRAM)
;;;; Standard AVR (:avr2): data #x00..#x1F map to r0..r31, #x20..#x5F to I/O
;;;; #x00..#x3F (RAMPD #x38, RAMPX #x39, RAMPY #x3A, RAMPZ #x3B, EIND #x3C,
;;;; SPL #x3D, SPH #x3E, SREG #x3F), and #x60+ to SRAM.
;;;; Reduced-core AVRrc (:tiny): data #x00..#x3F map to I/O #x00..#x3F and
;;;; #x40+ to SRAM (GPRs are not memory-mapped).

(in-package :isa.avr)

(defisa avr :width 16 :endian :little :state avr
  :doc "Atmel/Microchip 8-bit AVR RISC architecture")

(defstruct (avr (:conc-name avr-))
  (r (make-array 32 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (32)))
  (sreg 0 :type (unsigned-byte 8))      ; [7:0] = I T H S V N Z C
  (sp 0 :type (unsigned-byte 16))       ; stack pointer (SPL/SPH)
  (rampd 0 :type (unsigned-byte 8))     ; extended direct data address [23:16]
  (rampx 0 :type (unsigned-byte 8))     ; extended X pointer [23:16]
  (rampy 0 :type (unsigned-byte 8))     ; extended Y pointer [23:16]
  (rampz 0 :type (unsigned-byte 8))     ; extended Z pointer / ELPM [23:16]
  (eind 0 :type (unsigned-byte 8))      ; extended indirect jump/call [21:16]
  (pc 0 :type (unsigned-byte 32))       ; current instruction word address (up to 22 bits)
  (npc 0 :type (unsigned-byte 32))      ; next instruction word address
  (exc 0 :type (unsigned-byte 8))       ; pending exception/trap, polled by run loop
  (wdr-count 0 :type (unsigned-byte 32))) ; watchdog reset counter (WDR)

(defconstant +avr-data-base+ #x800000)

;;; pending exceptions / traps (avr-exc)
(defconstant +exc-none+ 0)
(defconstant +exc-illegal+ 1)
(defconstant +exc-break+ 2)
(defconstant +exc-sleep+ 3)
(defconstant +exc-spm+ 4)

(defexceptions avr :place (avr-exc cpu)
  :kinds ((:illegal +exc-illegal+) (:break +exc-break+)
          (:sleep +exc-sleep+) (:spm +exc-spm+)))

(defregs avr
  (gpr :count 32 :width 8 :role :gpr :slot avr-r)
  (sreg :width 8 :role :flags :codes (c z n v s h) :slot avr-sreg
        :fields ((c 0) (z 1) (n 2) (v 3) (s 4) (h 5) (t 6) (i 7)))
  (sp :width 16 :slot avr-sp)
  (rampd :width 8 :slot avr-rampd)
  (rampx :width 8 :slot avr-rampx)
  (rampy :width 8 :slot avr-rampy)
  (rampz :width 8 :slot avr-rampz)
  (eind :width 8 :slot avr-eind))

;; PC is a word address (up to 22 bits): insn-bytes = 1 word, rel-base = :next (PC + 1 + offset)
(defcontrol avr :pc (avr-pc cpu) :npc (avr-npc cpu)
  :addr-width 22 :storage 32 :insn-bytes 1 :rel-base :next)

(defmem avr :order :le :addr-width 32)

;;; ---- program flash accessors (byte-addressed; word at 2*word-addr) --------

(defun avr-flash-read8 (byte-addr)
  (declare (type (unsigned-byte 32) byte-addr))
  (with-isa (avr) (mem 8 (logand byte-addr #x7FFFFF))))

(defun avr-flash-write8 (byte-addr val)
  (declare (type (unsigned-byte 32) byte-addr) (type (unsigned-byte 8) val))
  (with-isa (avr) (set-mem 8 (logand byte-addr #x7FFFFF) val)))

(defun avr-flash-read16 (word-addr)
  (declare (type (unsigned-byte 32) word-addr))
  (with-isa (avr) (mem 16 (logand (ash word-addr 1) #x7FFFFE))))

(defun avr-flash-write16 (word-addr val)
  (declare (type (unsigned-byte 32) word-addr) (type (unsigned-byte 16) val))
  (with-isa (avr) (set-mem 16 (logand (ash word-addr 1) #x7FFFFE) val)))

;;; ---- I/O and data memory accessors ----------------------------------------

(defun avr-io-read (cpu io-addr)
  "Read 8-bit I/O register IO-ADDR (0..63)."
  (declare (type avr cpu) (type (unsigned-byte 8) io-addr))
  (let ((a (logand io-addr #x3F)))
    (case a
      (#x38 (avr-rampd cpu))
      (#x39 (avr-rampx cpu))
      (#x3A (avr-rampy cpu))
      (#x3B (avr-rampz cpu))
      (#x3C (avr-eind cpu))
      (#x3D (bit-field (avr-sp cpu) 0 8))
      (#x3E (bit-field (avr-sp cpu) 8 8))
      (#x3F (avr-sreg cpu))
      (t (with-isa (avr)
           (mem 8 (+ +avr-data-base+
                     (feature-case (:tiny a) (t (+ #x20 a))))))))))

(defun avr-io-write (cpu io-addr val)
  "Write 8-bit I/O register IO-ADDR (0..63)."
  (declare (type avr cpu) (type (unsigned-byte 8) io-addr) (type (unsigned-byte 8) val))
  (let ((a (logand io-addr #x3F)) (v (wrap 8 val)))
    (case a
      (#x38 (setf (avr-rampd cpu) v))
      (#x39 (setf (avr-rampx cpu) v))
      (#x3A (setf (avr-rampy cpu) v))
      (#x3B (setf (avr-rampz cpu) v))
      (#x3C (setf (avr-eind cpu) v))
      (#x3D (setf (avr-sp cpu) (logior (logand (avr-sp cpu) #xFF00) v)))
      (#x3E (setf (avr-sp cpu) (logior (ash v 8) (logand (avr-sp cpu) #x00FF))))
      (#x3F (setf (avr-sreg cpu) v))
      (t (with-isa (avr)
           (set-mem 8 (+ +avr-data-base+
                         (feature-case (:tiny a) (t (+ #x20 a)))) v)))))
  nil)

(defun avr-data-read (cpu addr)
  "Read 8-bit value from AVR data address space."
  (declare (type avr cpu) (type (unsigned-byte 32) addr))
  (with-isa (avr)
    (let ((a (logand addr #xFFFFFF)))
      (feature-case
        (:tiny
         (if (< a #x40)
             (avr-io-read cpu (wrap 8 a))
             (mem 8 (+ +avr-data-base+ a))))
        (t
         (cond ((< a #x20) (aref (avr-r cpu) a))
               ((< a #x60) (avr-io-read cpu (wrap 8 (- a #x20))))
               (t (mem 8 (+ +avr-data-base+ a)))))))))

(defun avr-data-write (cpu addr val)
  "Write 8-bit value to AVR data address space."
  (declare (type avr cpu) (type (unsigned-byte 32) addr) (type (unsigned-byte 8) val))
  (with-isa (avr)
    (let ((a (logand addr #xFFFFFF)) (v (wrap 8 val)))
      (feature-case
        (:tiny
         (if (< a #x40)
             (avr-io-write cpu (wrap 8 a) v)
             (set-mem 8 (+ +avr-data-base+ a) v)))
        (t
         (cond ((< a #x20) (setf (aref (avr-r cpu) a) v))
               ((< a #x60) (avr-io-write cpu (wrap 8 (- a #x20)) v))
               (t (set-mem 8 (+ +avr-data-base+ a) v)))))))
  nil)

;;; ---- pointer pair, stack, 2-word fetch and skip helpers -------------------

(defun avr-pair-read (cpu lo-reg)
  "Read 16-bit little-endian register pair r[LO-REG+1]:r[LO-REG]."
  (declare (type avr cpu) (type (unsigned-byte 8) lo-reg))
  (logior (aref (avr-r cpu) lo-reg)
          (ash (aref (avr-r cpu) (+ lo-reg 1)) 8)))

(defun avr-pair-write (cpu lo-reg val)
  "Write 16-bit little-endian register pair r[LO-REG+1]:r[LO-REG]."
  (declare (type avr cpu) (type (unsigned-byte 8) lo-reg) (type (unsigned-byte 16) val))
  (setf (aref (avr-r cpu) lo-reg) (bit-field val 0 8))
  (setf (aref (avr-r cpu) (+ lo-reg 1)) (bit-field val 8 8))
  nil)

(defun avr-push8 (cpu val)
  "Push one byte onto the stack (post-decrement SP, [AVRISAM] PUSH)."
  (declare (type avr cpu) (type (unsigned-byte 8) val))
  (let ((sp (avr-sp cpu)))
    (avr-data-write cpu sp val)
    (setf (avr-sp cpu) (wrap 16 (- sp 1))))
  nil)

(defun avr-pop8 (cpu)
  "Pop one byte from the stack (pre-increment SP, [AVRISAM] POP)."
  (declare (type avr cpu))
  (let ((sp (wrap 16 (+ (avr-sp cpu) 1))))
    (setf (avr-sp cpu) sp)
    (avr-data-read cpu sp)))

(defun avr-push-pc (cpu ret-pc)
  "Push return word address onto stack (low byte first, [AVRISAM] CALL/RCALL)."
  (declare (type avr cpu) (type (unsigned-byte 32) ret-pc))
  (avr-push8 cpu (bit-field ret-pc 0 8))
  (avr-push8 cpu (bit-field ret-pc 8 8))
  (with-isa (avr)
    (feature-case
      (:eind (avr-push8 cpu (bit-field ret-pc 16 6)))
      (t nil)))
  nil)

(defun avr-pop-pc (cpu)
  "Pop return word address from stack (high byte first, [AVRISAM] RET/RETI)."
  (declare (type avr cpu))
  (with-isa (avr)
    (feature-case
      (:eind
       (let* ((b2 (avr-pop8 cpu))
              (b1 (avr-pop8 cpu))
              (b0 (avr-pop8 cpu)))
         (logior (ash (logand b2 #x3F) 16) (ash b1 8) b0)))
      (t
       (let* ((b1 (avr-pop8 cpu))
              (b0 (avr-pop8 cpu)))
         (logior (ash b1 8) b0))))))

(defun avr-next-word (cpu)
  "Fetch the extension word of a 32-bit instruction at npc and advance npc by 1 word."
  (declare (type avr cpu))
  (let* ((at (avr-npc cpu))
         (w (avr-flash-read16 at)))
    (setf (avr-npc cpu) (wrap 22 (+ at 1)))
    w))

(defun avr-two-word-p (word)
  "True if 16-bit opcode WORD is the first word of a 2-word instruction (JMP, CALL, LDS, STS)."
  (declare (type (unsigned-byte 16) word))
  (with-isa (avr)
    (feature-case
      (:tiny nil)
      (t (or (= (logand word #xFE0C) #x940C)
             (= (logand word #xFC0F) #x9000))))))

(defun avr-skip-next (cpu)
  "Skip the instruction at npc (1 word, or 2 words for JMP/CALL/LDS/STS)."
  (declare (type avr cpu))
  (let* ((at (avr-npc cpu))
         (w (avr-flash-read16 at))
         (len (if (avr-two-word-p w) 2 1)))
    (setf (avr-npc cpu) (wrap 22 (+ at len))))
  nil)

;;; ---- field assembly helpers (matching gen/opcodes.lisp field names) -------

(defmacro avr-rr () `(logior (ash r1 4) r0))
(defmacro avr-rd4 () `(+ 16 rd4))
(defmacro avr-rr4 () `(+ 16 rr4))
(defmacro avr-rd3 () `(+ 16 rd3))
(defmacro avr-rr3 () `(+ 16 rr3))
(defmacro avr-rw () `(+ 24 (ash rw 1)))
(defmacro avr-k8 () `(logior (ash k1 4) k0))
(defmacro avr-k6 () `(logior (ash k1 4) k0))
(defmacro avr-io6 () `(logior (ash p1 4) p0))
(defmacro avr-q6 () `(logior (ash q2 5) (ash q1 3) q0))
;; AVRTINY 16-bit LDS/STS 7-bit address in 0x40..0xBF ([BINUTILS] opcodes/avr-dis.c)
(defmacro avr-tiny-addr ()
  `(logior (ash (logxor 1 (bit-at k1 0)) 7)
           (ash (bit-at k1 0) 6)
           (ash (bit-field k1 1 2) 4)
           k0))
