;;;; state.lisp - A64's state at EL0 and the accessors every semantics body uses (docs/norm.md).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The general registers X0-X30 and the stack pointer, one file of 32 as
;;;; ScarletNX's nx.sail keeps them (GPR, 31 the SP of EL0); the condition
;;;; flags NZCV (PSTATE.N Z C V, a flags register: Arm ARM D1.2.5); the pc.
;;;; Register number 31 is the zero register or the stack pointer as the
;;;; encoding says (Arm ARM C1.2.5): XREG reads it as zero, XREG-SP as the SP,
;;;; and SET-X drops a write to it, SET-X-SP writes the SP. A 32-bit (W)
;;;; result is zero-extended into the X register (Arm ARM C1.2.4,
;;;; SET-REG-EXT :zero). Memory is little-endian (nx.sail: no big-endian
;;;; data at EL0), at 64-bit addresses in the core's wide space of 39 bits
;;;; (src/core/mem.lisp), Horizon's address space; a machine with another
;;;; space declares DEFMEM again. The
;;;; exclusive monitor is ScarletNX's, value based (nx.sail's
;;;; GuestLoadExclusive, cpu.h's ldx and stx): a load-exclusive arms it with
;;;; its address, size and the value it read; a store-exclusive stores when
;;;; it is armed for that address and a size that covers the store's, and
;;;; the memory still holds that value; every store-exclusive clears it.
;;;; SVC raises :syscall and BRK :breakpoint with the pc on the instruction:
;;;; the machine reads the immediate from the word there. The EL0 system
;;;; registers are state slots (sys.lisp). The SIMD and FP registers V0-V31
;;;; are 128 bits each (Arm ARM B1.2.1): B, H, S, D and Q are their low 8,
;;;; 16, 32, 64 and 128 bits, and a write of a scalar or of a 64-bit vector
;;;; clears the bits above it (V_set's ZeroExtend, [SCARLETNX]'s nx.sail).
;;;; FPCR and FPSR are the Cortex-A57's ([A57TRM]): FPCR's AHP, DN, FZ and
;;;; RMode (no trap enables, no FZ16: the A57 has no FEAT_FP16), FPSR's
;;;; N Z C V (AArch32's, kept), QC and the cumulative flags (fp.lisp).

(in-package :isa.a64)

(defisa a64 :width 32 :insn-bytes 4 :endian :little :state a64
  :doc "AArch64 A64 at EL0: encodings from ScarletNX's a64.sail, docs/a64-from-sail.md")

(defmacro define-a64-state (&rest slots)
  `(defstruct (a64 (:conc-name a64-))
     ,@slots
     ,@(when (a64-has :el3) (a57-slots))
     ,@(when (a64-has :sve) (a64-sve-slots))))

;; the a57 model's state (el.lisp, mmu.lisp, sys.lisp): one struct per core
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun a57-slots ()
   `(;; PSTATE but NZCV, in SPSR_ELx's places: SP 0, EL 3-2, F I A D 6-9, IL 20, SS 21
      (pstate #x3CD :type (unsigned-byte 32))
      ;; SP_EL0 .. SP_EL3; the one PSTATE selects is X[31], its slot here stale
      (sp (make-array 4 :element-type '(unsigned-byte 64) :initial-element 0)
       :type (simple-array (unsigned-byte 64) (4)))
      ;; the system registers kept as they are written (sreg.lisp, +SR-<NAME>+)
      (sr (make-array ,(symbol-value (quote +a57-nsr+)) :element-type '(unsigned-byte 64) :initial-element 0)
       :type (simple-array (unsigned-byte 64) (,(symbol-value (quote +a57-nsr+)))))
      ;; set by the machine: MPIDR_EL1 (core n of the cluster), RVBAR_EL3 (the reset vector)
      (mpidr #x80000000 :type (unsigned-byte 64))
      (rvbar 0 :type (unsigned-byte 64))
      ;; the inputs the machine drives, 1 asserted: IRQ, FIQ, SError, and the GIC's virtual IRQ and FIQ
      (irq 0 :type (unsigned-byte 1))
      (fiq 0 :type (unsigned-byte 1))
      (serror 0 :type (unsigned-byte 1))
      (virq 0 :type (unsigned-byte 1))
      (vfiq 0 :type (unsigned-byte 1))
      ;; 0 running, 1 in WFI, 2 in WFE (el.lisp); the event register
      (wait 0 :type (unsigned-byte 2))
      (event 0 :type (unsigned-byte 1))
      ;; the core's warm reset request (WARMRSTREQ): RMR_EL3.RR written 1; the machine resets it (A64-WARM-RESET)
      (warm-req 0 :type (unsigned-byte 1))
      ;; the synchronous exception an instruction raised (:sync): EC, ISS, FAR (when FARV 1), the target EL
      ;; (0: the usual routing of A64-ROUTE-LOW), and 1 when it returns past the instruction
      (xec 0 :type (unsigned-byte 8))
      (xiss 0 :type (unsigned-byte 32))
      (xfar 0 :type (unsigned-byte 64))
      (xfarv 0 :type (unsigned-byte 1))
      (xel 0 :type (unsigned-byte 2))
      (xnext 0 :type (unsigned-byte 1))
      ;; what the description does not describe yet, when the step stopped on :not-described
      (refused 0 :type (unsigned-byte 8))
      ;; 1 while LDTR or STTR accesses memory as EL0 does (mmu.lisp)
      (unpriv 0 :type (unsigned-byte 1))
      ;; the TLB (mmu.lisp): 64 entries, direct mapped by the VA's page
      (tlb-va (make-array 64 :element-type '(unsigned-byte 64) :initial-element 0)
       :type (simple-array (unsigned-byte 64) (64)))
      (tlb-pa (make-array 64 :element-type '(unsigned-byte 64) :initial-element 0)
       :type (simple-array (unsigned-byte 64) (64)))
      (tlb-ctx (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0)
       :type (simple-array (unsigned-byte 32) (64)))
      ;; registers kept as set and clear pairs: the debug claim tags, the PMU's enables and overflows
      (claim 0 :type (unsigned-byte 8))
      (pmcnten 0 :type (unsigned-byte 32))
      (pmovs 0 :type (unsigned-byte 32))
      (pmint 0 :type (unsigned-byte 32)))))

;; SVE's predicate registers (sve.lisp): P0-P15 and FFR, VL/8 bits each, one bit a vector byte (the
;; 128-bit vector length described is 16)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun a64-sve-slots ()
    '((pred (make-array 16 :element-type '(unsigned-byte 16) :initial-element 0)
       :type (simple-array (unsigned-byte 16) (16)))
      (ffr 0 :type (unsigned-byte 16)))))

(define-a64-state
  (x (make-array 32 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (32)))   ; X0-X30, and the SP at 31
  ;; ---- the SIMD and FP registers (branch a64-simd) ----
  (v (make-array 32 :element-type '(unsigned-byte 128) :initial-element 0)
   :type (simple-array (unsigned-byte 128) (32)))  ; V0-V31
  ;; ---- end of the SIMD and FP registers ----
  (nzcv 0 :type (unsigned-byte 4))
  (pc 0 :type (unsigned-byte 64))
  (npc 0 :type (unsigned-byte 64))
  (exc 0 :type (unsigned-byte 8))
  ;; the exclusive monitor: armed, its address, its size (log2 of the bytes
  ;; of one register, +16 for a pair) and the value read (a pair of
  ;; doublewords: lo the first, hi the second)
  (excl-on 0 :type (unsigned-byte 1))
  (excl-addr 0 :type (unsigned-byte 64))
  (excl-size 0 :type (unsigned-byte 8))
  (excl-lo 0 :type (unsigned-byte 64))
  (excl-hi 0 :type (unsigned-byte 64))
  ;; the EL0 system registers that hold state (sys.lisp): TPIDR_EL0 (the
  ;; thread pointer, read and written), TPIDRRO_EL0 (read only at EL0: the
  ;; system sets it), FPCR and FPSR (the bits the Cortex-A57 keeps)
  (tpidr 0 :type (unsigned-byte 64))
  (tpidrro 0 :type (unsigned-byte 64))
  (fpcr 0 :type (unsigned-byte 32))
  (fpsr 0 :type (unsigned-byte 32))
  ;; the recompiler's spill area (rec/vec.lisp): what an instruction's plans hold past the scratch
  ;; registers (an FP instruction's value and its FPSR flags), dead at the instruction's end; the
  ;; interpreter never reads it
  (rec-spill (make-array 128 :element-type '(unsigned-byte 128) :initial-element 0)
   :type (simple-array (unsigned-byte 128) (128))))

(defconstant +exc-none+ 0)
(defconstant +exc-illegal+ 1)
(defconstant +exc-syscall+ 2)
(defconstant +exc-breakpoint+ 3)
(defconstant +exc-sync+ 4)          ; a57: the exception the record slots describe (el.lisp)
(defconstant +exc-refused+ 5)       ; a57: not described yet, A64-REFUSED says what; the step stops

(defregs a64
  (gpr :count 32 :width 64 :role :gpr :slot a64-x)
  ;; PSTATE's N Z C V, here as the bits 3 2 1 0 (NZCV's 31-28)
  (nzcv :width 4 :role :flags :codes t :slot a64-nzcv :fields ((v 0) (c 1) (z 2) (n 3)))
  ;; V0-V31, and FPCR and FPSR at their architectural bits (Arm ARM D19)
  (vreg :count 32 :width 128 :slot a64-v)
  ;; the views of Vn by width (Arm ARM A1.4, "SIMD and floating-point registers"): Qn its 128 bits, Dn,
  ;; Sn, Hn and Bn its low 64, 32, 16 and 8
  (q :count 32 :width 128 :alias (vreg 0))
  (d :count 32 :width 64 :alias (vreg 0))
  (s :count 32 :width 32 :alias (vreg 0))
  (h :count 32 :width 16 :alias (vreg 0))
  (b :count 32 :width 8 :alias (vreg 0))
  (fpcr :width 32 :slot a64-fpcr :fields ((ahp 26) (dn 25) (fz 24) (rmode 22 2)))
  (fpsr :width 32 :role :flags :codes (n z c v qc idc ixc ufc ofc dzc ioc) :slot a64-fpsr
        :fields ((n 31) (z 30) (c 29) (v 28) (qc 27) (idc 7) (ixc 4) (ufc 3) (ofc 2) (dzc 1) (ioc 0)))
  ;; the exclusive monitor (the slots above): state as the registers are, so that a load- or
  ;; store-exclusive's writes of it are a pair's slot writes
  (excl-on :width 1 :slot a64-excl-on)
  (excl-addr :width 64 :slot a64-excl-addr)
  (excl-size :width 8 :slot a64-excl-size)
  (excl-lo :width 64 :slot a64-excl-lo)
  (excl-hi :width 64 :slot a64-excl-hi)
  ;; SVE's predicate registers P0-P15 and FFR, only in a model that has SVE: VL/8 bits each, one a byte of
  ;; the vector (the 128-bit vector length described is 16; sve.lisp refuses another)
  (:when (model-has-all (isa-model 'a64) '(:sve))
    (p :count 16 :width 16 :slot a64-pred)
    (ffr :width 16 :slot a64-ffr)))

;; the register fields of the encodings: Rd, Rn, Rm, Rt (and Ra, Rt2) are 5 bits, for the general registers
;; and the SIMD and floating-point ones alike (Arm ARM C4.1)
(defreach a64 (gpr :base 5) (vreg :base 5))

(defmacro define-a64-exceptions ()
  (if (a64-has :el3)
      ;; a57: a raise leaves the body at once (DEFA64's block A64-SEM), so a fault writes nothing more
      '(defexceptions a64 :place (a64-exc cpu) :exit (return-from a64-sem 0)
        :kinds ((:illegal +exc-illegal+) (:syscall +exc-syscall+) (:breakpoint +exc-breakpoint+)
                (:sync +exc-sync+) (:not-described +exc-refused+)))
      '(defexceptions a64 :place (a64-exc cpu)
        :kinds ((:illegal +exc-illegal+) (:syscall +exc-syscall+) (:breakpoint +exc-breakpoint+)))))
(define-a64-exceptions)
(defcontrol a64 :pc (a64-pc cpu) :npc (a64-npc cpu) :addr-width 64 :rel-base :pc)
(defmacro define-a64-mem ()
  (if (a64-has :mmu)
      ;; a57: every access a body makes is a virtual address, translated (mmu.lisp's A64-VA-READ8 ..)
      '(defmem a64 :order :le :addr-width 64 :bus a64-va)
      '(defmem a64 :order :le :addr-width 64 :space 39)))
(define-a64-mem)

;;; register 31 by the encoding: the zero register, or the stack pointer
(defmacro xreg (n w)
  (let ((g (gensym "N")))
    `(let ((,g ,n)) (wrap ,w (if (= ,g 31) 0 (reg gpr ,g))))))
(defmacro xreg-sp (n w) `(wrap ,w (reg gpr ,n)))
(defmacro set-x (n w v)
  (let ((g (gensym "N")))
    `(let ((,g ,n)) (unless (= ,g 31) (set-reg-ext gpr ,g ,w ,v :zero)))))
(defmacro set-x-sp (n w v) `(set-reg-ext gpr ,n ,w ,v :zero))

;;; the SIMD and FP registers: V[n] whole, its low W bits (B H S D Q), a
;;; W-bit write (the bits above W cleared)
(defmacro vreg (n) `(reg vreg ,n))
(defmacro vget (n w) (if (= w 128) `(reg vreg ,n) `(wrap ,w (reg vreg ,n))))
(defmacro set-v (n w v) `(set-reg vreg ,n ,(if (= w 128) v `(wrap ,w ,v))))

;;; the flags of a W-bit result r of a + b + cin (AddWithCarry, Arm ARM J1.1.3),
;;; and of a logical result (C and V 0)
(defmacro set-nzcv-add (w r a b cin)
  `(set-reg-fields nzcv n (bit-at ,r ,(- w 1)) z (b2i (= ,r 0))
                        c (carry-out ,w ,a ,b ,cin) v (add-overflow ,w ,a ,b ,cin)))
(defmacro set-nzcv-logic (w r)
  `(set-reg-fields nzcv n (bit-at ,r ,(- w 1)) z (b2i (= ,r 0)) c 0 v 0))

;;; ---- Linux/Android AT_HWCAP / AT_HWCAP2 feature decoding (matches cmake/hostcpu.c & cpuidrt.h) ----------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *a64-hwcap-feature-order*
    '(:fp16 :lse :rdm :jscvt :rcpc :dotprod :flagm :rcpc2 :pauth
      :sve :sve2 :i8mm :bf16 :bti :mte :frintts :dgh :lse2)
    "bit-order of normalized A64 host features in HOST-A64-FEATURES-FROM-HWCAP (cpuidrt.h)")

  (defun a64-hwcap-feature-mask (h1 h2)
    "normalized 18-bit A64 feature bitmask from Linux/Android AT_HWCAP (H1) and AT_HWCAP2 (H2)"
    (let ((f 0))
      (when (and (logbitp 9 h1) (logbitp 10 h1)) (setq f (logior f (ash 1 0))))  ; :fp16
      (when (logbitp 8 h1)  (setq f (logior f (ash 1 1))))                        ; :lse
      (when (logbitp 12 h1) (setq f (logior f (ash 1 2))))                        ; :rdm
      (when (logbitp 13 h1) (setq f (logior f (ash 1 3))))                        ; :jscvt
      (when (logbitp 15 h1) (setq f (logior f (ash 1 4))))                        ; :rcpc
      (when (logbitp 20 h1) (setq f (logior f (ash 1 5))))                        ; :dotprod
      (when (logbitp 27 h1) (setq f (logior f (ash 1 6))))                        ; :flagm (HWCAP_FLAGM; bit 24 is DIT)
      (when (logbitp 26 h1) (setq f (logior f (ash 1 7))))                        ; :rcpc2
      (when (and (logbitp 30 h1) (logbitp 31 h1)) (setq f (logior f (ash 1 8)))) ; :pauth
      (when (logbitp 22 h1) (setq f (logior f (ash 1 9))))                        ; :sve
      (when (logbitp 1 h2)  (setq f (logior f (ash 1 10))))                       ; :sve2
      (when (or (logbitp 9 h2) (logbitp 13 h2)) (setq f (logior f (ash 1 11))))   ; :i8mm
      (when (or (logbitp 12 h2) (logbitp 14 h2)) (setq f (logior f (ash 1 12))))  ; :bf16
      (when (logbitp 17 h2) (setq f (logior f (ash 1 13))))                       ; :bti
      (when (logbitp 18 h2) (setq f (logior f (ash 1 14))))                       ; :mte
      (when (logbitp 8 h2)  (setq f (logior f (ash 1 15))))                       ; :frintts
      (when (logbitp 15 h2) (setq f (logior f (ash 1 16))))                       ; :dgh
      (when (logbitp 25 h1) (setq f (logior f (ash 1 17))))                       ; :lse2 (HWCAP_USCAT)
      f))

  (defun a64-hwcap-features (h1 h2)
    "feature keywords decoded from Linux/Android AT_HWCAP (H1) and AT_HWCAP2 (H2)"
    (let ((mask (a64-hwcap-feature-mask h1 h2)))
      (loop for feat in *a64-hwcap-feature-order* for bit from 0
            when (logbitp bit mask) collect feat))))
