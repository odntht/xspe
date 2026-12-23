;;;; state.lisp - the x86-64 machine state the semantics bodies read and write.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; x86-64 is never emulated: this state exists so that each form's semantics
;;;; is a function that can be run on sample values (the tests) and read by
;;;; ctil's selection. Sixteen general-purpose registers, sixteen vector
;;;; registers (the low 128 bits in XMM, the upper ones of a ymm in YMMH, YMM the view of both;
;;;; thirty-two with AVX-512, the bits 511-256 in ZMMH, ZMM the view of the three),
;;;; RFLAGS and MXCSR (flag registers with named fields), the x87 control,
;;;; status and tag words (FLDCW, FNSTCW, FNSTSW, FNINIT, FNCLEX), the fault a form
;;;; raised, and MVAL, the value of a memory-only operand (m64, m128): memory
;;;; itself is not modelled. The register files, the exceptions and the byte
;;;; order are declared with core's forms (docs/norm.md, topics 1-3 and 8);
;;;; the forms' bodies have the state type X86 in scope (WITH-ISA, defx86.lisp).

(in-package :isa.x86)

;; the ISA as the generic tools read it (find-isa: the state type of a guest's
;; proofs, src/isel/verify.lisp). An instruction is 1 to 15 bytes, so the
;; width is the unit of its encoding, the byte ([SDM] Vol. 2A, 2.1); its
;; encodings are over a normalised word (src/core/isa.lisp): each DEFX86
;; form is also an instruction of the ISA (REGISTER-X86-FORM), its word the
;; form's encoding word and the emitter's operands (X86-WORD-ENCODING), its
;; bytes the emitter's (X86-INSN-UNITS, enc.lisp). Its DEFINSN (the generated
;; forms, a hand-written DEFX86) expands through X86-DEFINER to the form's
;; machinery (defx86.lisp)
(defisa x86 :width 8 :endian :little :state x86 :doc "x86-64" :word 139 :encoder x86-insn-units
  :sizer isa.x86::x86-form-size :definer x86-definer)

;; The vector registers the build's CPU has ([SDM] Vol. 1, 15.1 *(unverified: Vol. 1 is not pinned)*; Vol. 2A,
;; 2.7.1): sixteen, xmm0-xmm15 and their ymm upper halves; with AVX-512 (the model HOST's :avx512f, hostcpu.lisp,
;; loaded before this file) thirty-two, each 512 bits: xmm, ymmh and zmmh, the bits 511-256 of zmm n.
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun x86-avx512-p ()
    "does the build's x86 model (HOST) have AVX-512's registers (:avx512f)?"
    (and (find-model 'host nil) (model-has-all 'host '(:avx512f)) t))

  (defun x86-nvec ()
    "the vector registers of the build's x86 model: 32 with AVX-512, else 16"
    (if (x86-avx512-p) 32 16)))

(defmacro define-x86-struct ()
 `(defstruct (x86 (:conc-name x86-))
  (gprs (make-array 16 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (16)))
  (xmm (make-array ,(x86-nvec) :element-type '(unsigned-byte 128) :initial-element 0)
   :type (simple-array (unsigned-byte 128) (,(x86-nvec))))
  (ymmh (make-array ,(x86-nvec) :element-type '(unsigned-byte 128) :initial-element 0)
   :type (simple-array (unsigned-byte 128) (,(x86-nvec))))
  ,@(when (x86-avx512-p)
      '((zmmh (make-array 32 :element-type '(unsigned-byte 256) :initial-element 0)
         :type (simple-array (unsigned-byte 256) (32)))))
  (k (make-array 8 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (8)))
  (rflags 2 :type u64)                            ; bit 1 is reserved and reads 1 ([SDM] Vol. 1, 3.4.3)
  (mxcsr #x1F80 :type u32)                        ; SSE/AVX control and status (fp.lisp): at reset
  ;; the x87 FPU's control, status and tag words ([SDM] Vol. 1, 8.1.5, 8.1.3, 8.1.7), as FNINIT sets them
  ;; (FINIT/FNINIT's Operation)
  (fcw #x37F :type u16)
  (fsw 0 :type u16)
  (ftw #xFFFF :type u16)
  ;; the x87's eight data registers R0-R7 (80 bits each; ST(i) is R((TOP + i) mod 8), TOP in FSW bits
  ;; 13-11: x87stack.lisp)
  (st (make-array 8 :element-type '(unsigned-byte 128) :initial-element 0)
   :type (simple-array (unsigned-byte 128) (8)))
  (fault 0 :type u8)
  (mval 0 :type (unsigned-byte 256))              ; a memory-only operand (m64 ... m256)
  ;; the guest role (src/isa/x86/guest.lisp): the instruction's address, the next one's (a branch
  ;; writes it), the FS and GS segment bases (Vol. 3A, 3.4.4: the only non-zero bases of 64-bit mode)
  (rip 0 :type u64)
  (nrip 0 :type u64)
  (fsbase 0 :type u64)
  (gsbase 0 :type u64)
  ;; User Interrupt Flag (TESTUI, UIRET) and PRNG state for default RDRAND/RDSEED hooks
  (uif 0 :type u8)
  (rng #x9E3779B97F4A7C15 :type u64)))
(define-x86-struct)

;; the register files ([SDM] Vol. 1, 3.4.1-3.4.3 and 10.2.3: RFLAGS's status
;; flags and MXCSR at their architectural positions, LSB-0)
(defmacro define-x86-regs ()
 `(defregs x86
  (gpr :count 16 :width 64 :role :gpr :slot x86-gprs
       :names (rax rcx rdx rbx rsp rbp rsi rdi r8 r9 r10 r11 r12 r13 r14 r15))
  (xmm :count ,(x86-nvec) :width 128 :slot x86-xmm)
  (ymmh :count ,(x86-nvec) :width 128 :slot x86-ymmh :doc "bits 255-128 of ymm n")
  ;; YMMn: XMMn in bits 127-0, YMMHn above ([SDM] Vol. 1, 14.1.1 *(unverified: Vol. 1 is not pinned)*;
  ;; Vol. 2A, 2.3.10: a VEX.128 write zeroes the bits above 127, a legacy SSE one keeps them)
  (ymm :count ,(x86-nvec) :width 256 :join (xmm ymmh))
  ;; with AVX-512, ZMMn: YMMn in bits 255-0, ZMMHn above ([SDM] Vol. 1, 15.1). No form reads or writes
  ;; bits 511-256 yet (README, "Coverage and TODO"): the file is the register's storage
  ,@(when (x86-avx512-p)
      '((zmmh :count 32 :width 256 :slot x86-zmmh :doc "bits 511-256 of zmm n")
        (zmm :count 32 :width 512 :join (xmm ymmh zmmh))))
  (k :count 8 :width 64 :slot x86-k :doc "AVX-512 opmask registers k0-k7")
  (rflags :width 64 :role :flags :codes (cf pf af zf sf of)
          :names (cf pf af zf sf df of)
          :fields ((cf 0) (pf 2) (af 4) (zf 6) (sf 7) (df 10) (of 11)))
  (mxcsr :width 32 :fields ((ie 0) (de 1) (ze 2) (oe 3) (ue 4) (pe 5) (daz 6)
                            (im 7) (dm 8) (zm 9) (om 10) (um 11) (pm 12) (rc 13 2) (ftz 15)))
  (fcw :width 16 :fields ((im 0) (dm 1) (zm 2) (om 3) (um 4) (pm 5) (pc 8 2) (rc 10 2)))
  (fsw :width 16 :fields ((ie 0) (de 1) (ze 2) (oe 3) (ue 4) (pe 5) (sf 6) (es 7) (c0 8) (c1 9) (c2 10)
                          (top 11 3) (c3 14) (b 15)))
  (ftw :width 16)
  (st :count 8 :width 80 :storage 128 :slot x86-st)
  ;; MMX's mm0-mm7: the low 64 bits of the x87's physical registers R0-R7 (Vol. 1, 9.5.1)
  (mm :count 8 :width 64 :alias (st 0))))
(define-x86-regs)

;; the register fields of 64-bit mode's encodings ([SDM] Vol. 2A, 2.1.5, 2.2.1, 2.3.5, 2.7.1): ModRM's reg
;; and r/m are 3 bits, and REX.R and REX.B make them 4 (a legacy form, :rex); VEX.R, VEX.B and VEX.vvvv
;; name 16 vector registers; EVEX's R' and V' make them 5, the 32 of AVX-512, an xmm operand of an
;; EVEX.128 form with AVX512VL. The emitter refuses a register past these (encfit.lisp, X86-ROOM)
(defreach x86
  (gpr :rex 4)
  (xmm :rex 4) (xmm :vex 4) (xmm :evex 5 :features (:avx512f :avx512vl)))

;; the faults a form raises, by meaning ((raise kind) in a body: docs/norm.md,
;; topic 3), with the code X86-FAULT records: the vector + 1 of [SDM] Vol. 3A,
;; Table 6-1 *(unverified: Vol. 3A is not pinned)*: #DE 0, #DB 1, NMI 2, #BP 3, #OF 4, #BR 5, #UD 6, #NM 7, #DF 8,
;; the coprocessor segment overrun 9, #TS 10, #NP 11, #SS 12, #GP 13, #PF 14,
;; (15 reserved), #MF 16 (the x87's), #AC 17, #MC 18, #XM 19 (SSE's), #VE 20,
;; #CP 21 (the pinned Vol. 2's pages name #MF 16 and #XM 19; the same codes as
;; src/isa/i386/state.lisp). Nothing is written back after a raise: the body
;; leaves its block.
(defexceptions x86
  :place (x86-fault cpu)
  :exit (return-from x86-sem nil)
  :kinds ((:divide-error 1) (:debug 2) (:interrupt 3) (:breakpoint 4) (:overflow 5) (:bound 6)
          (:illegal 7) (:cop-unusable 8) (:double-fault 9) (:cop-overrun 10) (:invalid-tss 11)
          (:segment-not-present 12) (:stack-fault 13) (:protection 14) (:page-fault 15)
          (:x87-float 17) (:alignment 18) (:machine-check 19) (:float 20) (:virtualization 21)
          (:control-protection 22)))

;; memory is little-endian, 64-bit addresses ([SDM] Vol. 1, 1.3.1). A form's
;; register function reads no memory (MVAL stands for a memory-only operand);
;; its memory function (X86M/<name>, defx86.lisp) and the stack, string and
;; branch forms read and write it (MEM, SET-MEM; x86-load, x86-store for an
;; operand of 256 bits). isel's guest-memory model reads this order.
;; Under the build's wide guest memory (:mem-wide, src/core/mem.lisp) the space is 39 bits, its first 4 GiB the flat
;; memory's bytes, as A64's user model's (src/isa/a64/state.lisp, define-a64-mem): a Windows program's heaps past 4 GiB
;; a canonical address of 64-bit mode with 4-level paging: bits 63:47 all equal ([SDM] Vol. 1, 3.3.7.1, the 48-bit
;; linear address; 5-level paging's 57 bits are not described here *(unverified: Vol. 1 is not pinned)*). A branch to
;; a non-canonical target raises #GP(0) at the branch (defx86.lisp, X86-SEMANTICS; [SDM] Vol. 2A, JMP, CALL, Jcc;
;; Vol. 2B, RET: "IF tempRIP is not canonical THEN #GP(0)"); IA-32e mode's system forms read it too (ia32/)
(defmacro canonical-p (v)
  "V is a canonical address of 48 bits: bits 63:47 all equal"
  `(let ((top (ash (wrap 64 ,v) -47))) (or (= top 0) (= top #x1FFFF))))

;; T when the machine's bus (bus.lisp, XSPE_X86_BUS) is loaded: its functions may fault an access, and the forms and
;; the step check for it (defx86.lisp, guest.lisp); a constant of the build's file list
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *x86-bus-on* nil))

(defmacro define-x86-mem ()
  (if (mem-wide-p)
      `(defmem x86 :order :le :addr-width 64 :space ,+mem-wide-bits+)
      '(defmem x86 :order :le :addr-width 64)))
(define-x86-mem)

;; the control flow of the guest role ([SDM] Vol. 1, 3.5): RIP is the
;; instruction, NRIP the next one, which the step sets from the decoded
;; length (instructions are of variable length) and a branch writes; while an
;; instruction runs, RIP as the SDM reads it is NRIP (link-address)
(defcontrol x86 :pc (x86-rip cpu) :npc (x86-nrip cpu) :addr-width 64 :insn-bytes :variable)

;; an operand of W bits in memory at EA, and its store: 256 and 512 bits as 128-bit lanes
(defmacro x86-load (w ea)
  (cond ((= w 512)
         `(logior (mem 128 ,ea)
                  (ash (mem 128 (+ ,ea 16)) 128)
                  (ash (mem 128 (+ ,ea 32)) 256)
                  (ash (mem 128 (+ ,ea 48)) 384)))
        ((= w 256)
         `(dpb (mem 128 (+ ,ea 16)) (byte 128 128) (mem 128 ,ea)))
        (t `(mem ,w ,ea))))
(defmacro x86-store (w ea v)
  (cond ((= w 512)
         `(progn (set-mem 128 ,ea (wrap 128 ,v))
                 (set-mem 128 (+ ,ea 16) (bit-field ,v 128 128))
                 (set-mem 128 (+ ,ea 32) (bit-field ,v 256 128))
                 (set-mem 128 (+ ,ea 48) (bit-field ,v 384 128))))
        ((= w 256)
         `(progn (set-mem 128 ,ea (wrap 128 ,v)) (set-mem 128 (+ ,ea 16) (bit-field ,v 128 128))))
        (t `(set-mem ,w ,ea ,v))))

;; the time-stamp counter RDTSC/RDTSCP read ([SDM] Vol. 3B, 18.17) and IA32_TSC_AUX (RDTSCP, RDPID):
;; the machine's (a machine defines them again); 0 here
(declaim (notinline x86-tsc x86-tsc-aux x86-rdrand x86-rdseed x86-rtm-active))
(defun x86-tsc (cpu)
  (declare (type x86 cpu) (ignorable cpu))
  0)
(defun x86-tsc-aux (cpu)
  (declare (type x86 cpu) (ignorable cpu))
  0)
;; RDRAND and RDSEED hardware random generators: deterministic SplitMix64 step on the state's RNG slot
;; by default so ctil and ECL agree; a machine may define them again for host entropy
(defun x86-rdrand (cpu)
  (declare (type x86 cpu))
  (let* ((s (wrap 64 (+ (x86-rng cpu) #x9E3779B97F4A7C15)))
         (z (wrap 64 (* (logxor s (ash s -30)) #xBF58476D1CE4E5B9))))
    (declare (type u64 s z))
    (setf (x86-rng cpu) s)
    (setq z (wrap 64 (* (logxor z (ash z -27)) #x94D049BB133111EB)))
    (logxor z (ash z -31))))
(defun x86-rdseed (cpu)
  (declare (type x86 cpu))
  (x86-rdrand cpu))
;; TSX RTM active state (XTEST, XABORT, XEND, XSUSLDTRK, XRESLDTRK): 0 outside a transaction
(defun x86-rtm-active (cpu)
  (declare (type x86 cpu) (ignorable cpu))
  0)

;; CPUID's answer ([SDM] Vol. 2A, CPUID; tools/sdmgen/sdm/CPUID.sdm): register REG (0 EAX, 1 EBX,
;; 2 ECX, 3 EDX) of leaf LEAF, subleaf SUB, the machine's processor (a machine defines it again);
;; here a processor with no leaf: 0 for each
(declaim (notinline x86-cpuid x86-xcr))
(defun x86-cpuid (cpu leaf sub reg)
  (declare (type x86 cpu) (type u64 leaf sub reg) (ignorable cpu leaf sub reg))
  0)

;; XGETBV's extended control register N ([SDM] Vol. 2D, XGETBV; tools/sdmgen/sdm/XGETBV.sdm): the
;; machine's operating system sets them (a machine defines it again); XCR0 here says the x87 and
;; SSE states enabled (bits 0 and 1, [SDM] Vol. 1, 13.3), the others read 0
(defun x86-xcr (cpu n)
  (declare (type x86 cpu) (type u64 n) (ignorable cpu))
  (if (= n 0) 3 0))

;; the segment registers (ES CS SS DS FS GS: 0..5), as MOV r/m16, Sreg and MOV Sreg, r/m16 see them:
;; 64-bit mode's segments are flat, their bases 0 but FS's and GS's (Vol. 3A, 3.4.4), which the guest
;; role keeps apart (fsbase, gsbase); a selector reads 0 and a load changes nothing. A machine
;; defines them again when its software reads real selectors.
(declaim (notinline x86-sreg x86-set-sreg))
(defun x86-sreg (cpu n)
  (declare (type x86 cpu) (type u8 n) (ignorable cpu n))
  0)
(defun x86-set-sreg (cpu n v)
  (declare (type x86 cpu) (type u8 n) (ignorable cpu n v))
  nil)

;; deprecated: the fault names (de ud gp xm...) of (x86-raise de), as kinds
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *x86-faults*
    '((de :divide-error) (db :debug) (nmi :interrupt) (bp :breakpoint) (of :overflow) (br :bound)
      (ud :illegal) (nm :cop-unusable) (df :double-fault) (mf :x87-float) (ts :invalid-tss)
      (np :segment-not-present) (ss :stack-fault) (gp :protection) (pf :page-fault) (ac :alignment)
      (mc :machine-check) (xm :float) (ve :virtualization) (cp :control-protection)))
  (defun x86-fault-kind (name)
    (or (second (assoc (symbol-name name) *x86-faults* :key #'symbol-name :test #'string=))
        (error "unknown x86 fault ~S" name))))

;; general-purpose register N as W bits (8: its low byte; AH..BH are not modelled)
(defun x86-reg (cpu n w)
  (declare (type x86 cpu))
  (with-isa (x86) (wrap w (reg gpr n))))

;; a W-bit write of register N: a 32-bit write zero extends to 64 bits, an
;; 8- or 16-bit one keeps the rest ([SDM] Vol. 1, 3.4.1.1). defx86's
;; write-back spells it SET-REG-EXT with the operand's width.
(defun x86-set-reg (cpu n w v)
  (declare (type x86 cpu))
  (with-isa (x86)
    (case w
      (64 (set-reg-ext gpr n 64 v :zero))
      (32 (set-reg-ext gpr n 32 v :zero))
      (16 (set-reg-ext gpr n 16 v :keep))
      (t (set-reg-ext gpr n 8 v :keep)))))

;; a W-bit write of vector register N: a VEX or EVEX form zeroes the bits above W up to the register's
;; width (MAXVL: 512 with AVX-512, zmmh too: Vol. 2A, 2.3.10, and the EVEX forms' Operation, 'DEST[MAXVL-1:VL]
;; := 0'), a legacy SSE form keeps them
(defmacro x86-zero-zmmh (n)
  (if (x86-avx512-p) `(set-reg zmmh ,n 0) nil))

(defmacro x86-read-zmm (n)
  (if (x86-avx512-p)
      `(logior (reg xmm ,n) (ash (reg ymmh ,n) 128) (ash (reg zmmh ,n) 256))
      `(reg ymm ,n)))
(defmacro x86-write-zmm (n v)
  (if (x86-avx512-p)
      (let ((g (gensym "V")))
        `(let ((,g ,v))
           (set-reg xmm ,n (ldb (byte 128 0) ,g))
           (set-reg ymmh ,n (ldb (byte 128 128) ,g))
           (set-reg zmmh ,n (ldb (byte 256 256) ,g))))
      `(set-reg ymm ,n (wrap 256 ,v))))

(defun x86-vreg (cpu n w)
  (declare (type x86 cpu))
  (with-isa (x86)
    (if (= w 256) (reg ymm n) (reg xmm n))))

(defun x86-set-vreg (cpu n w v vex)
  (declare (type x86 cpu))
  (with-isa (x86)
    (cond ((= w 256) (set-reg ymm n (wrap 256 v))
                     (when vex (x86-zero-zmmh n)))
          (t (set-reg xmm n (wrap 128 v))
             (when vex (set-reg ymmh n 0) (x86-zero-zmmh n)))))
  nil)

(defun x86-vreg512 (cpu n)
  (declare (type x86 cpu))
  (with-isa (x86)
    (x86-read-zmm n)))

(defun x86-set-vreg512 (cpu n v)
  (declare (type x86 cpu))
  (with-isa (x86)
    (x86-write-zmm n v))
  nil)

;; the memory-only operand's value as W bits, and its write
(defmacro x86-mem (cpu w)
  `(ldb (byte ,w 0) (x86-mval ,cpu)))
(defmacro x86-set-mem (cpu w v)
  `(progn (setf (x86-mval ,cpu) (ldb (byte ,w 0) ,v)) nil))

;; RFLAGS's status flags one by one, outside a body (tests): deprecated
;; readers of the six slots there were, (reg-field rflags cf) in a body
(defun x86-flag (cpu name)
  "the status flag NAME (cf pf af zf sf of) of CPU"
  (declare (type x86 cpu))
  (ldb (byte 1 (ecase name (cf 0) (pf 2) (af 4) (zf 6) (sf 7) (of 11))) (x86-rflags cpu)))
(defun x86-set-flag (cpu name v)
  (declare (type x86 cpu))
  (setf (x86-rflags cpu)
        (dpb v (byte 1 (ecase name (cf 0) (pf 2) (af 4) (zf 6) (sf 7) (of 11))) (x86-rflags cpu))))
(defun x86-cf (cpu) (x86-flag cpu 'cf))
(defun x86-pf (cpu) (x86-flag cpu 'pf))
(defun x86-af (cpu) (x86-flag cpu 'af))
(defun x86-zf (cpu) (x86-flag cpu 'zf))
(defun x86-sf (cpu) (x86-flag cpu 'sf))
(defun x86-of (cpu) (x86-flag cpu 'of))

;;; ---- ABI relocation facts (src/core/reloc.lisp) ---------------------------

(defabi-relocs sysv-x86-64
  :isa x86-64
  :ref "[X86PSABI] 4.4 (Relocation)"
  :elf (:machine 62 :abs64 1 :call-reloc 4 :call-addend -4
        :addr-reloc 2 :addr-addend -4 :addr-lo-reloc nil :addr-lo-pcrel nil :pad-byte #xCC)
  :entries nil)

(defabi-relocs win64
  :isa x86-64
  :ref "[MSX64ABI], [X86PSABI] 4.4"
  :elf (:machine 62 :abs64 1 :call-reloc 4 :call-addend -4
        :addr-reloc 2 :addr-addend -4 :addr-lo-reloc nil :addr-lo-pcrel nil :pad-byte #xCC)
  :entries nil)
