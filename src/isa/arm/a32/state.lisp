;;;; state.lisp - AArch32's state at EL0 and the accessors every semantics body uses (docs/norm.md).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Three instruction sets on one state, as the MIPS models share theirs:
;;;; A32 (a word), T32 (a 32-bit Thumb instruction, its first halfword the
;;;; high one) and T16 (a halfword). The ISA in scope tells a body which
;;;; set it is in, so what differs is resolved at transpile time: R15 reads
;;;; the pc plus 8 in A32 and plus 4 in Thumb (Arm ARM E1.2.3, the Sail's
;;;; R_read), and an ALU write of the pc interworks in A32 only.
;;;;
;;;; The registers R0-R14 (user mode: no bank is ever selected, as
;;;; ScarletNX's arm.sail has it), the pc, the CPSR, the FP and Advanced
;;;; SIMD registers D0-D31 with the FPSCR, the EL0 thread registers of CP15
;;;; and the exclusive monitor. R15 is the pc place
;;;; (DEFCONTROL), never the file's slot 15: R reads it, the *-WRITE-PC
;;;; forms write it. The CPSR is one flags register with its fields at their
;;;; architectural places (Arm ARM G1.9.3): N Z C V Q, GE, the IT bits
;;;; (IT[1:0] at 26-25, IT[7:2] at 15-10), E, T (here THUMB) and M. The
;;;; model is ARMv8-A's AArch32 at EL0 (a 32-bit Switch program's
;;;; Cortex-A57): unaligned word and halfword accesses are allowed
;;;; (SCTLR.A = 0), data is little-endian (CPSR.E = 0, SETEND is not
;;;; described), and an UNPREDICTABLE encoding raises :unpredictable, which
;;;; a machine delivers as it chooses. What the Cortex-A9 (the a9 model)
;;;; does otherwise is its model's (model/a9.lisp).
;;;;
;;;; The FP and Advanced SIMD registers are one file of 32 doublewords, D0-D31
;;;; (VFPv3-D32, VFPv4-D32: Arm ARM A2.6.1): S0-S31 are the halves of D0-D15
;;;; (S2n the low one of Dn), Q0-Q15 the pairs of D0-D31 (Qn is D2n+1:D2n).
;;;; The FPSCR is a flags register: N Z C V (VCMP, read by VMRS APSR_nzcv),
;;;; QC (the Advanced SIMD saturation), AHP DN FZ RMode, Stride and Len, and
;;;; the cumulative exception flags IDC IXC UFC OFC DZC IOC; the trap enables
;;;; are RAZ/WI (neither core traps an FP exception: [A9FPU], [A57TRM]).
;;;; TPIDRURW and TPIDRURO are CP15's thread registers at EL0 (c13, 0, c0, 2
;;;; and 3); a machine sets TPIDRURO, which EL0 only reads. The exclusive
;;;; monitor is A64's (src/isa/a64/state.lisp): value based, one per state; a
;;;; machine that switches threads on a state clears it (ARM-CLEAR-EXCLUSIVE),
;;;; as an exception return does on the hardware.

(in-package :isa.a32)

(defisa a32 :width 32 :insn-bytes 4 :endian :little :state arm
  :doc "AArch32 A32 at EL0: encodings from sail-arm's instrs32.sail, docs/a32-from-sail.md")
(defisa t32 :width 32 :insn-bytes 4 :endian :little :state arm
  :doc "AArch32 T32 (32-bit Thumb) at EL0: the first halfword in the high bits")
(defisa t16 :width 16 :insn-bytes 2 :endian :little :state arm
  :doc "AArch32 T16 (16-bit Thumb) at EL0")
;; the ISAs of the build's later models (package.lisp), on the same state
(with-family-models (m a32)
  `(progn
     ,@(unless (eq (a32-isa 'a32 m) 'a32)
         (loop for (set width) in '((a32 32) (t32 32) (t16 16))
               collect `(defisa ,(a32-isa set m) :width ,width :insn-bytes ,(/ width 8) :endian :little :state arm
                          :doc ,(format nil "AArch32 ~A of the model ~(~A~)" (symbol-name set) m))))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun a32-has (&rest features)
    "does the build's AArch32 model (its first) have FEATURES? (a constant at transpile time)"
    (model-has-all (isa-model 'a32) features))

  (defun a32-any-has (&rest features)
    "does one of the build's AArch32 models have FEATURES? (the state's places, the functions they need)"
    (some (lambda (m) (model-has-all m features)) (a32-models)))

  (defun a32-env-model (env)
    "the model of the AArch32 ISA in scope in the macro environment ENV (a body's), else the build's first (code
     outside an instruction, where %ISA gives NIL: the recompiler's fetch)"
    (let* ((x (macroexpand-1 '(core::%isa) env))
           (isa (and (consp x) (eq (car x) 'quote) (second x))))
      (isa-model (or isa 'a32))))

  (defun a32-has-in (env &rest features)
    "does the model of the ISA in scope in ENV have FEATURES? (a constant at transpile time)"
    (model-has-all (a32-env-model env) features))

  (defun a32-model-name (base model)
    "BASE's name for MODEL: BASE for the build's first model, BASE-<MODEL> for another"
    (if (or (null (a32-models)) (null model) (string= (symbol-name model) (symbol-name (first (a32-models)))))
        base
        (intern (format nil "~A-~A" (symbol-name base) (symbol-name model)) :isa.a32)))

  (defun a32-model-defun (name features args body model)
    "the DEFUN of NAME for MODEL, its body in that model's A32; nil where MODEL lacks one of FEATURES"
    (when (or (null features) (model-has-all model features))
      (let ((head (loop while (or (stringp (first body)) (and (consp (first body)) (eq (car (first body)) 'declare)))
                        collect (pop body))))
        `(defun ,(a32-model-name name model) ,args ,@head
           (with-isa (,(a32-isa 'a32 model)) ,@body))))))

;; a function outside an instruction whose body asks for its CPU's model (a CP15 register, an exception's entry):
;; one for each of the build's models with every FEATURE (A32-MODEL-NAME), and (of-model name arg...), in a body
;; with an AArch32 ISA in scope, a call of that model's
(defmacro defun-each-model (name (&rest features) args &body body)
  `(with-family-models (m a32) (a32-model-defun ',name ',features ',args ',body m)))
(defmacro of-model (name &rest args &environment env)
  `(,(a32-model-name name (a32-env-model env)) ,@args))

;; the state; a model with :privileged has the banked registers, the SPSRs,
;; the IRQ and FIQ lines, the vector base and CP15's registers too
;; (mode.lisp, cp15.lisp), the others (a9, a57) not
(defmacro define-arm-state (&rest slots)
  `(defstruct (arm (:conc-name arm-))
     ,@slots
     ,@(when (a32-any-has :privileged)
         '((bank (make-array 22 :element-type '(unsigned-byte 32) :initial-element 0)
            :type (simple-array (unsigned-byte 32) (22)))  ; R8-R14 of the other modes (mode.lisp)
           (spsr (make-array 6 :element-type '(unsigned-byte 32) :initial-element 0)
            :type (simple-array (unsigned-byte 32) (6)))   ; the SPSR of banks 1-5
           (irq-line 0 :type (unsigned-byte 1))
           (fiq-line 0 :type (unsigned-byte 1))
           (vbase 0 :type (unsigned-byte 32))
           (halted 0 :type (unsigned-byte 1))))  ; waiting for an interrupt (mode.lisp)
     ,@(when (a32-any-has :privileged :vfp)
         '((fpexc 0 :type (unsigned-byte 32))))  ; FPEXC: EX, EN (vfpldst.lisp)
     ,@(when (build-has :a32-cycles)
         '((idle 0 :type (unsigned-byte 32))))  ; cycles its multiplies took beyond their least (cycles.lisp)
     ,@(when (a32-any-has :cp15)
         '((cp15 (make-array 32 :element-type '(unsigned-byte 32) :initial-element 0)
            :type (simple-array (unsigned-byte 32) (32)))))))  ; CP15's registers (cp15.lisp)

(define-arm-state
  (r (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (16)))   ; R0-R14; slot 15 is not used (the pc)
  (cpsr #x10 :type (unsigned-byte 32))              ; user mode, A32, IT 0
  (pc 0 :type (unsigned-byte 32))
  (npc 0 :type (unsigned-byte 32))
  (exc 0 :type (unsigned-byte 8))
  (d (make-array 32 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (32)))   ; D0-D31
  (fpscr 0 :type (unsigned-byte 32))
  (tpidrurw 0 :type (unsigned-byte 32))
  (tpidruro 0 :type (unsigned-byte 32))
  ;; the exclusive monitor: armed, its address, log2 of the bytes, the value read
  (excl-on 0 :type (unsigned-byte 1))
  (excl-addr 0 :type (unsigned-byte 32))
  (excl-size 0 :type (unsigned-byte 8))
  (excl-value 0 :type (unsigned-byte 64)))

(defconstant +exc-none+ 0)
(defconstant +exc-illegal+ 1)
(defconstant +exc-unpredictable+ 2)
(defconstant +exc-syscall+ 3)
(defconstant +exc-breakpoint+ 4)
(defconstant +exc-alignment+ 5)

;; with the a32-cycles switch, what the multiplies took beyond their least too (cycles.lisp)
(defmacro define-arm-regs (&rest regs)
  `(defregs arm
     ,@regs
     ,@(when (build-has :a32-cycles) '((idle :width 32 :slot arm-idle)))))

(define-arm-regs
  (gpr :count 16 :width 32 :role :gpr :slot arm-r)
  (cpsr :width 32 :role :flags :codes (n z c v q ge) :slot arm-cpsr
        :fields ((n 31) (z 30) (c 29) (v 28) (q 27) (it-lo 25 2) (ge 16 4) (it-hi 10 6)
                 (e 9) (a 8) (i 7) (f 6) (thumb 5) (m 0 5)))
  (d :count 32 :width 64 :slot arm-d)
  (fpscr :width 32 :role :flags :codes (n z c v qc idc ixc ufc ofc dzc ioc) :slot arm-fpscr
         :fields ((n 31) (z 30) (c 29) (v 28) (qc 27) (ahp 26) (dn 25) (fz 24) (rmode 22 2)
                  (stride 20 2) (len 16 3) (idc 7) (ixc 4) (ufc 3) (ofc 2) (dzc 1) (ioc 0)))
  (tpidrurw :width 32 :slot arm-tpidrurw)
  (tpidruro :width 32 :slot arm-tpidruro))

;; :unpredictable is AArch32's own kind: an encoding the Arm ARM calls
;; UNPREDICTABLE (the Sail's Error_Unpredictable) does nothing here and
;; leaves the choice to the machine
(defexceptions arm :place (arm-exc cpu)
  :kinds ((:illegal +exc-illegal+) (:unpredictable +exc-unpredictable+) (:syscall +exc-syscall+)
          (:breakpoint +exc-breakpoint+) (:alignment +exc-alignment+)))
;; the length is the step's (2 or 4 bytes): LINK-ADDRESS is the next instruction's address
(defcontrol arm :pc (arm-pc cpu) :npc (arm-npc cpu) :addr-width 32 :insn-bytes :variable :rel-base :pc)
(defmem arm :order :le :addr-width 32)

;;; ---- the instruction set in scope ------------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun thumb-in-scope-p (env)
    (ecase (a32-set-of (isa-in-scope env '(thumb-p)))
      (a32 nil)
      ((t32 t16) t))))

;; CurrentInstrSet() == InstrSet_A32, a constant of the body's ISA
(defmacro a32-p (&environment env) (if (thumb-in-scope-p env) nil t))

;;; ---- the registers ---------------------------------------------------------------

;; R_read(15): the instruction's address plus 8 (A32) or 4 (Thumb)
(defmacro pc-value (&environment env)
  `(wrap 32 (+ (insn-pc) ,(if (thumb-in-scope-p env) 4 8))))
;; Align(PC, 4): Thumb's base of a literal address and of ADR
(defmacro pc-align4 () `(logand (pc-value) #xFFFFFFFC))

;; R_read(n)
(defmacro r (n)
  (if (integerp n)
      (if (= n 15) `(pc-value) `(reg gpr ,n))
      (let ((g (gensym "N")))
        `(let ((,g ,n)) (if (= ,g 15) (pc-value) (reg gpr ,g))))))
;; R_set(n, v), n not 15 (the Sail's callers write the pc through the *-WRITE-PC forms)
(defmacro set-r (n v) `(set-reg gpr ,n ,v))

;;; ---- writes of the pc (Arm ARM E1.2.3, the Sail's v8_base) ------------------------

;; BranchWritePC: to the address with bit 0 (Thumb) or bits 1-0 (A32) cleared
(defmacro branch-write-pc (address &environment env)
  `(branch-to (logand ,address ,(if (thumb-in-scope-p env) #xFFFFFFFE #xFFFFFFFC))))

;; BXWritePC: bit 0 selects Thumb (1) or A32 (0) and is cleared. An A32
;; target's bit 1 stays (Unpredictable_A32FORCEALIGNPC false): the fetch at
;; it raises :alignment (exec.lisp)
(defmacro bx-write-pc (address)
  (let ((a (gensym "A")))
    `(let ((,a ,address))
       (set-reg-field cpsr thumb (bit-at ,a 0))
       (branch-to (logand ,a #xFFFFFFFE)))))

;; ALUWritePC: interworking in A32 (where Thumb exists), a branch in Thumb or on ARMv3
(defmacro alu-write-pc (address &environment env)
  (if (or (thumb-in-scope-p env) (not (a32-has-in env :armv4t)))
      `(branch-write-pc ,address)
      `(bx-write-pc ,address)))

;; LoadWritePC: interworking (ARMv5T and later); ARMv4T's load of the pc
;; is a branch in the current state, bit 0 or bits 1-0 ignored ([ARMARM5]
;; A4.1.23: LDR, LDM, Thumb's POP)
(defmacro load-write-pc (address &environment env)
  (if (a32-has-in env :armv5t) `(bx-write-pc ,address) `(branch-write-pc ,address)))

;;; ---- the IT block (Arm ARM E1.2.4; the Sail's ITSTATE, PSTATE.IT) ------------------

(defmacro itstate () `(logior (ash (reg-field cpsr it-hi) 2) (reg-field cpsr it-lo)))
(defmacro set-itstate (v)
  (let ((g (gensym "V")))
    `(let ((,g ,v)) (set-reg-fields cpsr it-hi (ash ,g -2) it-lo (logand ,g 3)))))
;; InITBlock(): Thumb only (A32's ITSTATE is 0)
(defmacro in-it-block () `(/= (logand (itstate) 15) 0))
(defmacro last-in-it-block () `(= (logand (itstate) 15) 8))

;;; ---- the condition (Arm ARM F1.3, the Sail's ConditionHolds) ------------------------

;; COND<3:1> picks a test of NZCV, COND<0> negates it, except for 1111 (always)
(defmacro condition-holds (cond)
  (let ((c (gensym "C")) (r (gensym "R")))
    `(let* ((,c ,cond)
            (,r (case (ash ,c -1)
                  (0 (reg-field cpsr z))
                  (1 (reg-field cpsr c))
                  (2 (reg-field cpsr n))
                  (3 (reg-field cpsr v))
                  (4 (logand (reg-field cpsr c) (- 1 (reg-field cpsr z))))
                  (5 (b2i (= (reg-field cpsr n) (reg-field cpsr v))))
                  (6 (logand (b2i (= (reg-field cpsr n) (reg-field cpsr v))) (- 1 (reg-field cpsr z))))
                  (t 1))))
       (= (if (and (= (bit-at ,c 0) 1) (/= ,c 15)) (- 1 ,r) ,r) 1))))

;; Thumb's ConditionPassed(): CurrentCond is ITSTATE<7:4> in an IT block, else AL
(defmacro it-condition-passed ()
  `(or (not (in-it-block)) (condition-holds (ash (itstate) -4))))

;; Predicated execution for A32 (cond field), Thumb branches (:own-cond), and Thumb IT blocks (ITSTATE)
(defpredicate arm
  :field cond
  :width 4
  :uncond 14
  :test condition-holds
  :pass-field 0
  :pass-slots ((cpsr z 1))
  :live-flags ((cpsr n z c v q ge))
  :carried (:name itstate
            :width 8
            :fields ((cpsr it-hi 2) (cpsr it-lo 0))
            :active-mask 15
            :cond-shift 4
            :advance it-advance
            :cases ((0 ((= (logand itstate 15) 0)))
                    (#xE8 ((= (logand itstate 15) 8)))
                    (#xE4 ((/= (logand itstate 15) 0) (/= (logand itstate 15) 8))))
            :active-guard (/= (logand itstate 15) 0)))

;;; ---- the flags ------------------------------------------------------------------------

;; AddWithCarry's NZCV (Arm ARM J1.1.3): of the 32-bit result r of a + b + cin
(defmacro set-nzcv-add (r a b cin)
  `(set-reg-fields cpsr n (bit-at ,r 31) z (b2i (= ,r 0))
                        c (carry-out 32 ,a ,b ,cin) v (add-overflow 32 ,a ,b ,cin)))
;; a logical result's N Z, and the shifter's carry; V kept
(defmacro set-nzc (r carry)
  `(set-reg-fields cpsr n (bit-at ,r 31) z (b2i (= ,r 0)) c ,carry))
;; N and Z alone (MUL, MLA ...: C and V kept, Arm ARM ARMv6 and later)
(defmacro set-nz (r)
  `(set-reg-fields cpsr n (bit-at ,r 31) z (b2i (= ,r 0))))

;;; ---- the FP and Advanced SIMD registers (Arm ARM A2.6.1; the Sail's S, D, Q) ---------

;; D[n], D[n] = v
(defmacro dreg (n) `(reg d ,n))
(defmacro set-dreg (n v) `(set-reg d ,n ,v))
;; S[n]: the low (n even) or high (n odd) word of D[n >> 1]
(defmacro sreg (n)
  (let ((g (gensym "N")))
    `(let ((,g ,n)) (bit-field (reg d (ash ,g -1)) (* 32 (logand ,g 1)) 32))))
(defmacro set-sreg (n v)
  (let ((g (gensym "N")) (x (gensym "V")))
    `(let ((,g ,n) (,x ,v))
       (set-reg d (ash ,g -1) (dpb ,x (byte 32 (* 32 (logand ,g 1))) (reg d (ash ,g -1)))))))

;; the FPSCR bits a VMSR writes: N Z C V QC AHP DN FZ RMode, the cumulative
;; flags; Stride and Len where the model has the short vectors' fields
;; (ARMv7: a nonzero length makes the VFP's data processing UNDEFINED), RES0
;; in ARMv8 (Arm ARM G8.2.73)
(defmacro fpscr-write-mask () `(feature-case (:armv8 #xFFC0009F) (t #xFFF7009F)))

;;; ---- the exclusive monitor ------------------------------------------------------------

;; a machine's thread switch on a state, as an exception return on the
;; hardware (Arm ARM A3.4.4): the next store-exclusive fails
(defun arm-clear-exclusive (cpu)
  (declare (type arm cpu))
  (setf (arm-excl-on cpu) 0))
