;;;; state.lisp - the IA-32 machine state (32-bit protected mode, a flat program) the semantics read and write.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; [SDM] Vol. 1, 3.4: eight 32-bit general-purpose registers (EAX ECX EDX
;;;; EBX ESP EBP ESI EDI, numbered as the ModRM byte numbers them), EFLAGS,
;;;; EIP; the x87 FPU's control, status and tag words and its eight data
;;;; registers (Vol. 1, 8.1), MMX's registers a view of their low bits; with
;;;; the :sse feature eight xmm registers and MXCSR (Vol. 1, 10.2). The state is
;;;; that of a flat 32-bit program (Vol. 3A, 3.2.1, "Basic Flat Model"): every
;;;; segment's base is 0 and its limit 4 GiB, but FS's and GS's bases, which
;;;; a program's thread data may use (FSBASE, GSBASE); the code and stack
;;;; segments are 32-bit (CS.D = SS.B = 1), so addresses and the stack
;;;; pointer are 32 bits. The register files, the exceptions, the memory and
;;;; the control flow are core's declarations (docs/norm.md); the forms'
;;;; bodies have the state type I386 in scope (defi386.lisp).

(in-package :isa.i386)

;; the ISA as the generic tools read it: its instructions are the DEFX86 forms of the mode :i386, each also an
;; instruction of the ISA over x86-64's normalised word (src/isa/x86/state.lisp), its bytes I386-EMIT's; its
;; DEFINSN expands through I386-DEFINER (defi386.lisp)
(defisa i386 :width 8 :endian :little :state i386 :doc "IA-32" :word 139 :encoder i386-insn-units
  :sizer isa.x86::x86-form-size :definer i386-definer)

(defstruct (i386 (:conc-name i386-))
  (gprs (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (8)))
  (xmm (make-array 8 :element-type '(unsigned-byte 128) :initial-element 0)
   :type (simple-array (unsigned-byte 128) (8)))
  (eflags 2 :type u32)                            ; bit 1 is reserved and reads 1 ([SDM] Vol. 1, 3.4.3)
  (mxcsr #x1F80 :type u32)                        ; SSE control and status, at reset (Vol. 1, 10.2.3)
  ;; the x87 FPU's control, status and tag words, as FNINIT sets them (FINIT/FNINIT's Operation)
  (fcw #x37F :type u16)
  (fsw 0 :type u16)
  (ftw #xFFFF :type u16)
  ;; the x87's eight data registers R0-R7 (80 bits each; ST(i) is R((TOP + i) mod 8), TOP in FSW bits
  ;; 13-11, src/isa/x86/x87stack.lisp); MMX's mm0-mm7 are their low 64 bits (mmx.lisp)
  (st (make-array 8 :element-type '(unsigned-byte 128) :initial-element 0)
   :type (simple-array (unsigned-byte 128) (8)))
  (fault 0 :type u8)
  ;; the current privilege level as the processor holds it: CS's RPL when a load of CS in protected mode
  ;; sets it; real-address mode leaves it as it is, so that it is still 0 after MOV CR0 sets PE and before
  ;; the far jump loads CS (Vol. 3A, 10.9.1: real-address mode runs at CPL 0; Vol. 3C, 25.4.1: the DPL of
  ;; SS is always the CPL, not CS's selector)
  (pl 0 :type u8)
  (mval 0 :type (unsigned-byte 128))              ; a memory-only operand of the register function
  ;; the guest role: the instruction's address, the next one's (a branch writes it), the FS and GS
  ;; segment bases
  (eip 0 :type u32)
  (neip 0 :type u32)
  (fsbase 0 :type u32)
  (gsbase 0 :type u32)
  ;; the system level (sys.lisp, a build with the i386-sys switch): a flat program keeps these at their
  ;; values here and no form of its build reads them. The segment registers ES CS SS DS FS GS (0..5, the
  ;; order of the ModRM's Sreg field, [SDM] Vol. 2A, MOV's notes *(unverified)*): the visible selector and the
  ;; hidden part a load fills, the base, the limit (in bytes) and the descriptor's attribute bits 40-55
  ;; (type, S, DPL, P in 7:0, AVL, L, D/B, G in 15:12; Vol. 3A, 3.4.5)
  (sel (make-array 6 :element-type '(unsigned-byte 16) :initial-element 0)
   :type (simple-array (unsigned-byte 16) (6)))
  (sbase (make-array 6 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (6)))
  (slimit (make-array 6 :element-type '(unsigned-byte 32) :initial-element #xFFFFFFFF)
   :type (simple-array (unsigned-byte 32) (6)))
  (sattr (make-array 6 :element-type '(unsigned-byte 16) :initial-element #x4093)
   :type (simple-array (unsigned-byte 16) (6)))
  ;; the control registers CR0, CR2, CR3, CR4 (Vol. 3A, 2.5); the descriptor-table registers GDTR, IDTR
  ;; (base and limit), LDTR and TR (selector, base, limit; TR's attributes) (Vol. 3A, 2.4)
  ;; CR2, CR3 and the tables' bases are of 64 bits: IA-32e mode's linear and physical addresses (Vol. 3A,
  ;; 2.4, 2.5); the legacy modes keep their high halves 0
  (cr0 #x00000011 :type u32)                       ; PE and ET: a flat program runs in protected mode
  (cr2 0 :type u64)
  (cr3 0 :type u64)
  (cr4 0 :type u32)
  (gdtb 0 :type u64) (gdtl #xFFFF :type u32)
  (idtb 0 :type u64) (idtl #x3FF :type u32)
  (ldts 0 :type u16) (ldtb 0 :type u64) (ldtl #xFFFF :type u32)
  (trs 0 :type u16) (trb 0 :type u64) (trl #xFFFF :type u32) (tra #x008B :type u16)
  ;; the debug registers DR0-DR7 (Vol. 3B, 20.2), kept and read back: no breakpoint is described
  (dr (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (8)))
  ;; the model-specific registers the system level keeps (sys.lisp, I386-RDMSR): IA32_EFER, the
  ;; SYSENTER MSRs, IA32_PAT, IA32_APIC_BASE, the time-stamp counter's offset from the machine's clock
  (efer 0 :type u64)
  ;; IA-32e mode's (long.lisp, a model with :lm): the SYSCALL MSRs IA32_STAR, IA32_LSTAR, IA32_CSTAR,
  ;; IA32_FMASK, the 64-bit FS and GS bases (IA32_FS_BASE, IA32_GS_BASE: a load of FS or GS sets them to
  ;; the descriptor's base) and IA32_KERNEL_GS_BASE, which SWAPGS exchanges with GS's (Vol. 3A, 2.2.1,
  ;; 5.8.8; Vol. 4, Table 2-2)
  (star 0 :type u64) (lstar 0 :type u64) (cstar 0 :type u64) (fmask 0 :type u64)
  (fsb64 0 :type u64) (gsb64 0 :type u64) (kgsbase 0 :type u64)
  (sysenter-cs 0 :type u32) (sysenter-esp 0 :type u32) (sysenter-eip 0 :type u32)
  (pat #x0007040600070406 :type u64)
  (apicbase #xFEE00900 :type u64)
  (tscoff 0 :type u64)
  ;; the instruction being run, as the step decoded it: its operand and address sizes (16 or 32), its
  ;; data segment (DS or a prefix's), its effective address (the offset in the segment, LEA's); a far
  ;; transfer that set EIP to an offset of its own code segment (FARX 1: the step leaves NEIP as it is)
  (osize 32 :type u8) (asize 32 :type u8) (dseg 3 :type u8) (eoff 0 :type u32) (farx 0 :type u8)
  ;; the exception being delivered: its error code and whether it has one (Vol. 3A, 7.13)
  (errcode 0 :type u32) (haserr 0 :type u8)
  ;; HLT's state ([SDM] Vol. 2A, HLT: the processor waits for an interrupt), and the instruction after
  ;; MOV SS, POP SS and STI, which no maskable interrupt comes before (Vol. 3A, 7.8.3; Vol. 2B, STI)
  (halted 0 :type u8) (shadow 0 :type u8)
  ;; 1 while the processor reads a descriptor table or the TSS for itself: a supervisor-mode access
  ;; whatever the CPL (Vol. 3A, 5.6, "implicit supervisor-mode accesses")
  (sysacc 0 :type u8)
  ;; system-management mode ([SDM3] 34): SMBASE, 1 in SMM (the rest of the state is in the state save map,
  ;; sys.lisp)
  (smbase #x30000 :type u32) (smm 0 :type u8)
  ;; PRNG state for default RDRAND/RDSEED hooks
  (rng #x9E3779B97F4A7C15 :type u64))

;; the register files ([SDM] Vol. 1, 3.4.1-3.4.3, 8.1, 10.2.3: EFLAGS's status flags and DF, MXCSR and
;; the x87 words at their architectural positions, LSB-0)
(defregs i386
  (gpr :count 8 :width 32 :role :gpr :slot i386-gprs
       :names (eax ecx edx ebx esp ebp esi edi))
  (xmm :count 8 :width 128 :slot i386-xmm)
  (eflags :width 32 :role :flags :codes (cf pf af zf sf of)
          :names (cf pf af zf sf df of)
          :fields ((cf 0) (pf 2) (af 4) (zf 6) (sf 7) (df 10) (of 11)))
  (mxcsr :width 32 :fields ((ie 0) (de 1) (ze 2) (oe 3) (ue 4) (pe 5) (daz 6)
                            (im 7) (dm 8) (zm 9) (om 10) (um 11) (pm 12) (rc 13 2) (ftz 15)))
  (fcw :width 16 :fields ((im 0) (dm 1) (zm 2) (om 3) (um 4) (pm 5) (pc 8 2) (rc 10 2)))
  (fsw :width 16 :fields ((ie 0) (de 1) (ze 2) (oe 3) (ue 4) (pe 5) (sf 6) (es 7) (c0 8) (c1 9) (c2 10)
                          (top 11 3) (c3 14) (b 15)))
  (ftw :width 16)
  (st :count 8 :width 80 :storage 128 :slot i386-st)
  ;; MMX's mm0-mm7: the low 64 bits of the x87's physical registers R0-R7, not of ST(i) (Vol. 1, 9.5.1
  ;; *(unverified: Vol. 1 is not pinned)*; the host's MMX agrees, i386_x87diff): one storage, so a value
  ;; written as one is read as the other (mmx.lisp says what else an MMX write changes)
  (mm :count 8 :width 64 :alias (st 0)))

;; the faults a form raises, by meaning, with the code I386-FAULT records: the vector + 1 of [SDM]
;; Vol. 3A, Table 6-1 *(unverified: the kit pins Vol. 2; the vectors the pinned Vol. 2's pages name
;; agree: #MF 16, #XM 19)*: #DE 0, #DB 1, NMI 2, #BP 3, #OF 4, #BR 5, #UD 6, #NM 7, #DF 8, the
;; coprocessor segment overrun 9, #TS 10, #NP 11, #SS 12, #GP 13, #PF 14, #MF 16 (the x87's), #AC 17,
;; #MC 18, #XM 19 (SSE's), #VE 20, #CP 21
(defexceptions i386
  :place (i386-fault cpu)
  :exit (return-from isa.x86::x86-sem nil)
  :kinds ((:divide-error 1) (:debug 2) (:interrupt 3) (:breakpoint 4) (:overflow 5) (:bound 6)
          (:illegal 7) (:cop-unusable 8) (:double-fault 9) (:cop-overrun 10) (:invalid-tss 11)
          (:segment-not-present 12) (:stack-fault 13) (:protection 14) (:page-fault 15)
          (:x87-float 17) (:alignment 18) (:machine-check 19) (:float 20) (:virtualization 21)
          (:control-protection 22)))

;; memory is little-endian, 32-bit addresses ([SDM] Vol. 1, 1.3.1 and 3.3.4)
(defmem i386 :order :le :addr-width 32)

;; the control flow of the guest role: EIP the instruction, NEIP the next one, which the step sets from
;; the decoded length and a branch writes; while an instruction runs, EIP as the SDM reads it is NEIP
(defcontrol i386 :pc (i386-eip cpu) :npc (i386-neip cpu) :addr-width 32 :insn-bytes :variable)

;; an operand of W bits in memory at EA, and its store
(defmacro x86-load (w ea) `(mem ,w ,ea))
(defmacro x86-store (w ea v) `(set-mem ,w ,ea ,v))

;; the time-stamp counter RDTSC/RDTSCP read ([SDM] Vol. 3B, 18.17), IA32_TSC_AUX (RDTSCP, RDPID),
;; hardware RNG (RDRAND, RDSEED), RTM active state, XCR0 (XGETBV, XSETBV), and PMC counters (RDPMC):
;; the machine's (a machine defines them again); deterministic defaults here
(declaim (notinline x86-tsc x86-tsc-aux x86-rdrand x86-rdseed x86-rtm-active x86-xcr x86-set-xcr x86-pmc))
(defun x86-tsc (cpu)
  (declare (type i386 cpu) (ignorable cpu))
  0)
(defun x86-tsc-aux (cpu)
  (declare (type i386 cpu) (ignorable cpu))
  0)
(defun x86-rdrand (cpu)
  (declare (type i386 cpu))
  (let* ((s (wrap 64 (+ (i386-rng cpu) #x9E3779B97F4A7C15)))
         (z (wrap 64 (* (logxor s (ash s -30)) #xBF58476D1CE4E5B9))))
    (declare (type u64 s z))
    (setf (i386-rng cpu) s)
    (setq z (wrap 64 (* (logxor z (ash z -27)) #x94D049BB133111EB)))
    (logxor z (ash z -31))))
(defun x86-rdseed (cpu)
  (declare (type i386 cpu))
  (x86-rdrand cpu))
(defun x86-rtm-active (cpu)
  (declare (type i386 cpu) (ignorable cpu))
  0)
(defun x86-xcr (cpu n)
  (declare (type i386 cpu) (type u32 n) (ignorable cpu))
  (if (= n 0) 3 0))
(defun x86-set-xcr (cpu n v)
  (declare (type i386 cpu) (type u32 n) (type u64 v) (ignorable cpu n v))
  nil)
(defun x86-pmc (cpu idx)
  (declare (type i386 cpu) (type u32 idx) (ignorable cpu idx))
  0)

;; the segment registers (ES CS SS DS FS GS: 0..5) as MOV r/m16, Sreg and MOV Sreg, r/m16 see them: a flat
;; program's selectors are not modelled (a selector reads 0, a load changes nothing); a machine defines
;; them again when its software reads real selectors
;; the I/O address space ([SDM] Vol. 1, 20.3: 65536 8-bit ports; IN and OUT's port, DX or an imm8):
;; W bits (8, 16, 32) at PORT, from and to the machine's devices. A machine defines I386-PORT-IN and
;; I386-PORT-OUT again; these refuse the port by its name: the access is noted in *I386-PORT-REFUSED*
;; (1 + the port + W << 16 + 1 << 24 for OUT), and the step stops with +I386-PORT+ before the
;; instruction's end (guest.lisp)
(declaim (type u32 *i386-port-refused*))
(defparameter *i386-port-refused* 0)
(declaim (notinline i386-port-in i386-port-out))
(defun i386-port-in (cpu w port)
  (declare (type i386 cpu) (type u8 w) (type u32 port) (ignorable cpu))
  (setq *i386-port-refused* (+ 1 port (ash w 16)))
  0)
(defun i386-port-out (cpu w port v)
  (declare (type i386 cpu) (type u8 w) (type u32 port v) (ignorable cpu v))
  (setq *i386-port-refused* (+ 1 port (ash w 16) (ash 1 24)))
  nil)
;; the I/O permission check (sys.lisp defines it again: IOPL and the TSS's bit map); a refused access
;; raises #GP(0) and is not made
(declaim (notinline i386-io-ok))
(defun i386-io-ok (cpu w port) (declare (type i386 cpu) (type u8 w) (type u32 port) (ignorable cpu w port)) t)
(defmacro x86-port-in (cpu w port)
  `(if (i386-io-ok ,cpu ,w ,port) (i386-port-in ,cpu ,w ,port) 0))
(defmacro x86-port-out (cpu w port v)
  `(when (i386-io-ok ,cpu ,w ,port) (i386-port-out ,cpu ,w ,port ,v)))

(declaim (notinline x86-sreg x86-set-sreg))
(defun x86-sreg (cpu n)
  (declare (type i386 cpu) (type u8 n) (ignorable cpu n))
  0)
(defun x86-set-sreg (cpu n v)
  (declare (type i386 cpu) (type u8 n) (ignorable cpu n v))
  nil)

;; vector register N (128 bits: no VEX form in IA-32's models), and its write
(defun x86-vreg (cpu n w)
  (declare (type i386 cpu) (ignorable w))
  (with-isa (i386) (reg xmm n)))
(defun x86-set-vreg (cpu n w v vex)
  (declare (type i386 cpu) (ignorable w vex))
  (with-isa (i386) (set-reg xmm n (wrap 128 v)))
  nil)

;; the memory-only operand's value as W bits, and its write
(defmacro x86-mem (cpu w) `(ldb (byte ,w 0) (i386-mval ,cpu)))
(defmacro x86-set-mem (cpu w v) `(progn (setf (i386-mval ,cpu) (ldb (byte ,w 0) ,v)) nil))

;; outside a body (tests): register N as W bits, its write, a status flag
(defun i386-reg (cpu n w)
  (declare (type i386 cpu))
  (with-isa (i386) (wrap w (reg gpr n))))
(defun i386-set-reg (cpu n w v)
  (declare (type i386 cpu))
  (with-isa (i386)
    (if (= w 32) (set-reg-ext gpr n 32 v :zero) (set-reg-ext gpr n w v :keep))))
(defun i386-flag (cpu name)
  "the status flag NAME (cf pf af zf sf of) of CPU"
  (declare (type i386 cpu))
  (ldb (byte 1 (ecase name (cf 0) (pf 2) (af 4) (zf 6) (sf 7) (of 11))) (i386-eflags cpu)))
