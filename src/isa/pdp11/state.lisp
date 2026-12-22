;;;; state.lisp - the PDP-11 state: registers, register sets and stack pointers, PSW, control flow, traps, memory.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; One state for every model [PDP11AH] 2, 8, 9. The slots are the
;;;; programming model's; a model uses the ones it has (model.lisp):
;;;;
;;;;   r           R0-R6 as the program sees them now: R0-R5 of the register
;;;;               set in use, R6 the stack pointer of the current mode.
;;;;               Slot 7 is not used: R7 is the PC, the control flow's own
;;;;               place npc (below), as A32's R15 (src/isa/a32/state.lisp)
;;;;   rset        R0-R5 of the other register set (PSW bit 11, :regsets):
;;;;               a write of the PSW that changes the set exchanges them
;;;;   stk         the stack pointers by mode (0 kernel, 1 supervisor, 3
;;;;               user): the slot of the current mode is stale while R6
;;;;               holds it, and is saved and loaded at a mode change
;;;;   psw         C V Z N (bits 0-3), T (4), the priority (7-5), the
;;;;               register set (11), the previous mode (13-12) and the
;;;;               current mode (15-14); a model keeps the bits of :psw-mask
;;;;   pc npc ir   the instruction's address, R7 (the PC as the instruction
;;;;               advances it), the instruction's word
;;;;   undo        the register changes of the instruction's addressing
;;;;               modes, as MMR1 records them (mmu.lisp), on every model:
;;;;               an abort backs them out
;;;;   stklim pirq cpuerr    the stack limit, program interrupt request and
;;;;               CPU error registers (11/45, 11/70, J-11)
;;;;   mmr0-mmr3 par pdr     the MMU (mmu.lisp): 64 PARs and PDRs, indexed
;;;;               by mode (bits 5-4), D space (bit 3) and page (bits 2-0)
;;;;   ac fps fec fea        the FP11 (fpp.lisp): AC0-AC5 in the D format
;;;;               (64 bits), the status register, the exception code and
;;;;               address
;;;;   exc faddr   a pending exception (a raise) and its address
;;;;   treq        the trap requests, one bit per trap in priority order
;;;;               (exc.lisp): the step serves the highest before the next
;;;;               instruction
;;;;   stop refused WAIT's wait, a halt, and a refusal (exec.lisp)
;;;;   irq ivec    the bus request level the machine asserts (4-7, 0 none)
;;;;               and the vector its device gives
;;;;
;;;; Flags are fields of the PSW and of the FPS, one write each, as
;;;; docs/norm.md topic 2 says: C V Z N are four fields, which an
;;;; instruction writes only where the handbook writes them.
;;;;
;;;; Control flow (docs/norm.md topic 4): no delay slot. pc is the
;;;; instruction's address; npc is R7 (reg-n, set-reg-n), which the step
;;;; sets past the instruction word (step-begin 2) and which an index
;;;; word, an immediate or an absolute address advances, so that an
;;;; operand's PC is the address of the next word [PDP11AH] 3.4. A branch's offset is from
;;;; the updated PC (:rel-base :npc).
;;;;
;;;; Exceptions (docs/norm.md, topic 3): a body raises by kind; the code is
;;;; left in exc and the body is left at once (:exit). The step turns the
;;;; code into a trap request (exc.lisp). An abort (the red zone, an odd
;;;; address, a bus error, an MMU abort, parity) is precise, as the kit's
;;;; rule is (the maintainer chose this): the step backs out the register
;;;; changes the addressing modes made (undo) and sets R7 back to the
;;;; instruction, so the trap pushes the instruction's own address. The
;;;; processor leaves the registers stepped and the PC advanced
;;;; ([PDP11AH] Appendix B items 28-30); its MMR1 and MMR2 still record
;;;; what it records, for a handler that backs the instruction out itself.
;;;; A trap (an instruction's own, the yellow zone, the T bit, the FPP's)
;;;; is not an abort: the instruction has completed.
;;;;
;;;; Memory (topic 8): little-endian 16-bit words on the core's flat space,
;;;; physical addresses of up to 22 bits. A body reaches memory through a
;;;; virtual address and an address space (mmu.lisp): see "the accesses"
;;;; below.

(in-package :isa.pdp11)

(defstruct (pdp11 (:conc-name pdp11-))
  (r (make-array 8 :element-type '(unsigned-byte 16) :initial-element 0)
   :type (simple-array (unsigned-byte 16) (8)))
  (rset (make-array 6 :element-type '(unsigned-byte 16) :initial-element 0)
   :type (simple-array (unsigned-byte 16) (6)))
  (stk (make-array 4 :element-type '(unsigned-byte 16) :initial-element 0)
   :type (simple-array (unsigned-byte 16) (4)))
  (psw 0 :type (unsigned-byte 16))
  (pc 0 :type (unsigned-byte 16))
  (npc 0 :type (unsigned-byte 16))
  (ir 0 :type (unsigned-byte 16))
  (undo 0 :type (unsigned-byte 16))
  (exc 0 :type (unsigned-byte 16))
  (faddr 0 :type (unsigned-byte 32))
  (treq 0 :type (unsigned-byte 16))
  (stop 0 :type (unsigned-byte 8))
  (refused 0 :type (unsigned-byte 8))
  (irq 0 :type (unsigned-byte 8))
  (ivec 0 :type (unsigned-byte 16))
  (stklim 0 :type (unsigned-byte 16))
  (pirq 0 :type (unsigned-byte 16))
  (cpuerr 0 :type (unsigned-byte 16))
  (resets 0 :type (unsigned-byte 32))      ; RESET instructions in kernel mode (the machine resets its devices)
  ;; the MMU's (mmu.lisp)
  (mmr0 0 :type (unsigned-byte 16))
  (mmr1 0 :type (unsigned-byte 16))
  (mmr2 0 :type (unsigned-byte 16))
  (mmr3 0 :type (unsigned-byte 16))
  (par (make-array 64 :element-type '(unsigned-byte 16) :initial-element 0)
   :type (simple-array (unsigned-byte 16) (64)))
  (pdr (make-array 64 :element-type '(unsigned-byte 16) :initial-element 0)
   :type (simple-array (unsigned-byte 16) (64)))
  ;; the FP11's (fpp.lisp)
  (ac (make-array 6 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (6)))
  (fps 0 :type (unsigned-byte 16))
  (fec 0 :type (unsigned-byte 16))
  (fea 0 :type (unsigned-byte 16))
  ;; PDP-11/60 microbreak register (LDUB, cis.lisp)
  (ubr 0 :type (unsigned-byte 16)))

;;; pending exceptions (pdp11-exc): 1 + the trap's number in the order of
;;; priority of [SIMH] (pdp11_defs.h TRAP_V_*, after the handbook's table
;;; of priorities [PDP11AH] 8.? *(unverified)*), 0 none; exc.lisp gives
;;; each its vector
(defconstant +exc-red+ 1)                 ; red zone stack abort: 4
(defconstant +exc-odd+ 2)                 ; odd address abort: 4
(defconstant +exc-nxm+ 3)                 ; nonexistent memory (a bus time-out): 4
(defconstant +exc-mme+ 4)                 ; MMU abort, or an MMU trap: 250
(defconstant +exc-par+ 5)                 ; parity error: 114
(defconstant +exc-prv+ 6)                 ; HALT outside kernel mode, JMP R (model.lisp): 4
(defconstant +exc-ill+ 7)                 ; a reserved instruction: 10
(defconstant +exc-bpt+ 8)                 ; BPT: 14
(defconstant +exc-iot+ 9)                 ; IOT: 20
(defconstant +exc-emt+ 10)                ; EMT: 30
(defconstant +exc-trap+ 11)               ; TRAP: 34
(defconstant +exc-trc+ 12)                ; the T bit: 14
(defconstant +exc-yel+ 13)                ; yellow zone stack trap: 4
(defconstant +exc-pwr+ 14)                ; power fail: 24
(defconstant +exc-fpe+ 15)                ; floating point exception: 244
(defconstant +exc-refused+ #x100)         ; not described yet: the step stops (pdp11-refused says what)

;;; what a refusal names (pdp11-refused): each a thing the description
;;; does not describe yet, with the reason in the file that refuses it
(defconstant +refused-undescribed+ 1)     ; an encoding of the table without semantics (exec.lisp)
(defconstant +refused-nested+ 2)          ; an abort while a trap's vector is read (exc.lisp)
(defconstant +refused-cis+ 3)             ; the commercial instruction set (exec.lisp)
(defconstant +refused-maint+ 4)           ; MMR0's maintenance mode, the MMU's own traps of the 11/45 (mmu.lisp)
(defconstant +refused-iopage+ 5)          ; an I/O page address that is not a processor register (mmu.lisp)
(defconstant +refused-fp-variant+ 6)      ; an FP11 behaviour of a variant not described (fpp.lisp)

;;; ---- registers -------------------------------------------------------------------
;;;
;;; docs/norm.md, topics 1 and 2. The PSW [PDP11AH] 2.? "Processor Status
;;; Word", [SIMH] pdp11_defs.h PSW_V_*; the FPS [FP11] *(unverified)*,
;;; [SIMH] pdp11_defs.h FPS_V_*.

(defregs pdp11
  (r :count 8 :width 16 :role :gpr)      ; slot 7 unused: R7 is npc (reg-n below)
  (rset :count 6 :width 16)
  (stk :count 4 :width 16)
  (psw :width 16 :role :flags :codes (c v z n)
       :fields ((c 0) (v 1) (z 2) (n 3) (tbit 4) (pri 5 3) (rs 11) (pm 12 2) (cm 14 2)))
  (stklim :width 16) (pirq :width 16) (cpuerr :width 16)
  (mmr0 :width 16) (mmr1 :width 16) (mmr2 :width 16) (mmr3 :width 16)
  (par :count 64 :width 16) (pdr :count 64 :width 16)
  (ac :count 6 :width 64)
  (fps :width 16 :fields ((fc 0) (fv 1) (fz 2) (fn 3) (ft 5) (fl 6) (fd 7)
                          (fic 8) (fiv 9) (fiu 10) (fiuv 11) (fid 14) (fer 15)))
  (fec :width 16) (fea :width 16) (ubr :width 16))

;; the processor modes, PSW bits 15-14 [PDP11AH] 9.?
(defconstant +kernel+ 0)
(defconstant +super+ 1)
(defconstant +user+ 3)

(defmacro cur-mode () `(reg-field psw cm))
(defmacro kernel-p () `(= (reg-field psw cm) +kernel+))

;;; ---- control flow ------------------------------------------------------------------

(defcontrol pdp11 :pc (pdp11-pc cpu) :npc (pdp11-npc cpu) :addr-width 16 :insn-bytes :variable
  :rel-base :npc)

;; ss and dd are operand specifiers: the mode in bits 5-3, the register in
;; bits 2-0 (ea.lisp); r, the register of XOR, JSR, SOB and the EIS, is
;; one with no mode bits: any of its values may name R7, the PC
(defspecifiers pdp11 (ss :reg 3 :mode 3) (dd :reg 3 :mode 3) (r :reg 3 :mode 0))

;; R_n as an instruction reads it: R7 is npc, the PC past the words read so far.
;; A field or a variable is used as it is, (reg r f), so that instruction
;; selection sees a register field (src/isel/guest.lisp). Not named GPR:
;; isel reads a GPR form as the register file's own register, which R7 is
;; not
(defmacro reg-n (n &environment env)
  (setq n (macroexpand n env))
  (cond
    ((integerp n) (if (= n 7) '(pdp11-npc cpu) `(reg r ,n)))
    ((symbolp n) `(if (= ,n 7) (pdp11-npc cpu) (reg r ,n)))
    (t
      (let ((g (gensym "N")))
        `(let ((,g ,n)) (if (= ,g 7) (pdp11-npc cpu) (reg r ,g)))))))

;; R_n <- V: a write of R7 is a jump (branch-to)
(defmacro set-reg-n (n v &environment env)
  (setq n (macroexpand n env))
  (cond
    ((integerp n) (if (= n 7) `(branch-to ,v) `(set-reg r ,n ,v)))
    ((symbolp n)
     (let ((x (gensym "V")))
       `(let ((,x ,v)) (if (= ,n 7) (branch-to ,x) (set-reg r ,n ,x)))))
    (t
      (let ((g (gensym "N")) (x (gensym "V")))
        `(let ((,g ,n) (,x ,v)) (if (= ,g 7) (branch-to ,x) (set-reg r ,g ,x)))))))

;;; ---- exceptions --------------------------------------------------------------------
;;;
;;; docs/norm.md, topic 3, with the kinds of the PDP-11 beyond the standard
;;; ones: :iot and :emt (the two trap instructions besides BPT and TRAP,
;;; which are :breakpoint and :syscall), :stack-red (the red zone abort),
;;; :parity, :power-fail, :not-described. :address-error is the odd
;;; address abort, :bus-error a nonexistent address, :page-fault an MMU
;;; abort, :privileged the trap to 4 of HALT and of JMP R (model.lisp).

(defexceptions pdp11 :place (pdp11-exc cpu)
  :record ((:address (pdp11-faddr cpu) 32))
  :exit (return-from pdp11-sem 0)
  :kinds ((:stack-red +exc-red+)
          (:address-error (:fetch +exc-odd+) (:load +exc-odd+) (:store +exc-odd+))
          (:bus-error (:fetch +exc-nxm+) (:load +exc-nxm+) (:store +exc-nxm+))
          (:page-fault (:fetch +exc-mme+) (:load +exc-mme+) (:store +exc-mme+))
          (:parity +exc-par+) (:privileged +exc-prv+) (:illegal +exc-ill+)
          (:breakpoint +exc-bpt+) (:iot +exc-iot+) (:emt +exc-emt+) (:syscall +exc-trap+)
          (:power-fail +exc-pwr+) (:float +exc-fpe+)
          (:not-described +exc-refused+)))

;; refuse what is not described yet: WHAT (a +refused-...+) recorded,
;; the step stops; never a silent wrong result (CLAUDE.md)
(defmacro refuse (what)
  `(progn (setf (pdp11-refused cpu) ,what) (raise :not-described)))

;; leave the body when a function it called raised (an access through the MMU)
(defmacro exit-if-raised () `(when (/= (pdp11-exc cpu) 0) (return-from pdp11-sem 0)))

;; request trap N (a +exc-...+ code) for the step to serve after the
;; instruction: a trap that does not stop the instruction (the yellow
;; zone, an MMU trap, the T bit)
(defmacro request-trap (code) `(setf (pdp11-treq cpu) (logior (pdp11-treq cpu) (ash 1 (- ,code 1)))))

;;; ---- memory ------------------------------------------------------------------------
;;;
;;; docs/norm.md, topic 8: little-endian, the core's flat space, physical
;;; addresses of 16 (the LSI-11), 18 or 22 bits. The accesses of a body
;;; (mmu.lisp defines them per model):
;;;
;;;   (rdw va sp) (rdb va sp)        a word or byte read at the 16-bit
;;;   (wrw va sp v) (wrb va sp v)    virtual address va, in the address
;;;                                  space sp: (space-i) the current mode's
;;;                                  instruction space, (space-d) its data
;;;                                  space, (space-of mode d) another mode's
;;;   (fetch-word)                   the word at the PC in instruction space; PC += 2
;;;
;;; A word access at an odd address is an odd address abort on a model
;;; with :odd-trap; the LSI-11 accesses the even word [SIMH] (HAS_ODD).

(defmem pdp11 :order :le :addr-width 22)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun env-model-prop (env key) (static-value `(model-value ,key) env))
  (defun env-model-has (env feature) (static-value `(model-has ,feature) env)))

;; an address space: the APR index of its first page, mode * 16 + D * 8
;; (mmu.lisp); I space of the current mode, its D space (when MMR3 enables
;; D space for the mode, on a model with I/D spaces), another mode's
(defmacro space-of (mode d) `(logior (ash ,mode 4) (ash ,d 3)))
(defmacro space-i () `(space-of (cur-mode) 0))
(defmacro space-d (&environment env)
  (if (member (env-model-prop env :mmu) '(:kt11c :kt11c22 :kdj11))
      `(mcall dspace (cur-mode))
      `(space-i)))

(defmacro rdw (va sp)
  (let ((v (gensym "V")))
    `(let ((,v (mcall read16 (wrap 16 ,va) ,sp))) (exit-if-raised) ,v)))
(defmacro rdb (va sp)
  (let ((v (gensym "V")))
    `(let ((,v (mcall read8 (wrap 16 ,va) ,sp))) (exit-if-raised) ,v)))
(defmacro wrw (va sp v) `(progn (mcall write16 (wrap 16 ,va) ,sp (wrap 16 ,v)) (exit-if-raised)))
(defmacro wrb (va sp v) `(progn (mcall write8 (wrap 16 ,va) ,sp (wrap 8 ,v)) (exit-if-raised)))

(defmacro fetch-word ()
  `(let ((w (rdw (reg-n 7) (space-i))))
     (set-reg-n 7 (+ (reg-n 7) 2))
     w))

;;; ---- the PSW --------------------------------------------------------------------
;;;
;;; A write of the PSW (RTI, RTT, a trap, MTPS, a MOV to 177776) keeps the
;;; model's bits (:psw-mask) and selects the stack and the register set:
;;; R6 is saved to the slot of the mode left and loaded from the slot of
;;; the mode entered, R0-R5 exchanged with rset when bit 11 changes
;;; [PDP11AH] 9.? *(unverified)*, [SIMH] PSW_wr, put_PSW.

(defpdpfn set-psw ((v (unsigned-byte 16)))
  (let* ((old (reg psw)) (new (logand v (model-value :psw-mask)))
         (ocm (bit-field old 14 2)) (ncm (bit-field new 14 2)))
    (when (/= ocm ncm)
      (set-reg stk ocm (reg-n 6))
      (set-reg-n 6 (reg stk ncm)))
    (when (and (model-has :regsets) (/= (bit-at old 11) (bit-at new 11)))
      (dotimes (i 6)
        (let ((x (reg-n i)))
          (set-reg-n i (reg rset i))
          (set-reg rset i x))))
    (set-reg psw new)
    0))

;; the stack pointer of MODE wherever it is: R6 when it is the current
;; mode, else its slot (MFPI SP, MTPI SP, a trap's pushes)
(defmacro mode-sp (mode) `(let ((m ,mode)) (if (= m (cur-mode)) (reg-n 6) (reg stk m))))
(defmacro set-mode-sp (mode v)
  `(let ((m ,mode) (x ,v)) (if (= m (cur-mode)) (set-reg-n 6 x) (set-reg stk m x))))

;;; ---- the kernel stack limit -----------------------------------------------------
;;;
;;; [PDP11AH] 8.? *(unverified)*, [SIMH] set_stack_trap: a kernel-mode
;;; reference through the stack (an autodecrement of R6, a push of JSR,
;;; MFPx, a trap) below the limit + 400 is a yellow zone trap after the
;;; instruction; with a stack limit register (:register) one below the
;;; limit + 340 is a red zone abort: its service sets the kernel SP to 4
;;; (exc.lisp).

(defmacro stack-check (adr &environment env)
  (ecase (env-model-prop env :stack-limit)
    ((nil) nil)
    (:fixed `(when (and (kernel-p) (< ,adr #o400)) (request-trap +exc-yel+)))
    (:register
     `(let ((a ,adr))
        (when (and (kernel-p) (< a (+ (reg stklim) #o400)))
          (if (>= a (+ (reg stklim) #o340))
              (request-trap +exc-yel+)
              (raise :stack-red)))))))

;; push V on the current mode's stack (JSR, MFPx): R6 stepped and noted
;; (MMR1, undo), the limit checked, the word written
(defmacro push-word (v)
  `(let ((sp (wrap 16 (- (reg-n 6) 2))) (x ,v))
     (set-reg-n 6 sp)
     (note-reg-change 6 -2)
     (stack-check sp)
     (wrw sp (space-d) x)))
