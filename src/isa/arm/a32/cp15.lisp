;;;; cp15.lisp - CP15, the system control coprocessor, of the privileged models: its registers, and the machine's hook.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A model with :cp15 describes its CP15 here: MRC and MCR to p15 (sync.lisp)
;;;; read and write these registers. A register is a word of the state's
;;;; CP15 array, its index a constant of the model (+CP15-...+). What a
;;;; register does to the machine (the memory map of a TCM, the protection
;;;; unit, a cache) is the machine's: after each MCR that writes a register,
;;;; and after a wait for interrupt, the step calls
;;;;
;;;;   (arm-cp15-written cpu key value)
;;;;
;;;; KEY is opc1:crn:crm:opc2 as #xOCMP (opc1 << 12 | crn << 8 | crm << 4 |
;;;; opc2: #x0910 is c9, c1, 0), VALUE the word as the register holds it.
;;;; The default does nothing; a machine area loaded after this redefines it
;;;; (as A32-COUNTER, sync.lisp). The ISA itself gives what is the
;;;; processor's: the control register's V bit sets ARM-VBASE (the high
;;;; vectors), and a wait for interrupt sets ARM-HALTED (mode.lisp: the step
;;;; runs nothing until the IRQ or FIQ line is 1).
;;;;
;;;; A register a model does not have is UNDEFINED (:illegal); every CP15
;;;; access in User mode is UNDEFINED but those a model lets User mode make
;;;; (the arm11's thread registers and barriers). MRC with Rt 15 sets N Z C
;;;; V from the value's bits 31-28 ([ARMARM5] A4.1.32).
;;;;
;;;; ---- the ARM946E-S ([ARM946TRM] chapter 2; the values and write masks as
;;;; [SCARLETNX]'s src/nds/cpu/cpu.c has them *(unverified against the TRM)*)
;;;;
;;;;   c0, c0, 0     main ID           read #x41059461
;;;;   c0, c0, 1     cache type        read #x0F0D2112
;;;;   c0, c0, 2     TCM size          read #x00140180
;;;;   c1, c0, 0     control           bits #x000FF085 written, #x78 read as 1:
;;;;                                   0 the protection unit, 2 the data cache,
;;;;                                   7 big-endian (refused: :unpredictable),
;;;;                                   12 the instruction cache, 13 V (the high
;;;;                                   vectors), 14 round-robin, 15 ARMv4
;;;;                                   loads of the pc, 16 DTCM enable, 17 DTCM
;;;;                                   load mode, 18 ITCM enable, 19 ITCM load mode
;;;;   c2, c0, 0-1   cacheable bits (data, instruction)
;;;;   c3, c0, 0     write buffer bits
;;;;   c5, c0, 0-3   access permissions (data, instruction; the extended ones)
;;;;   c6, cN, 0-1   the protection region N (0-7): base, size, enable
;;;;   c7, ...       cache operations: no effect here; c7, c0, 4 and c7, c8, 2
;;;;                 wait for interrupt
;;;;   c9, c0, 0-1   cache lockdown (data, instruction)
;;;;   c9, c1, 0     the DTCM region: base (31-12), size (5-1), mask #xFFFFF03E
;;;;   c9, c1, 1     the ITCM region: size (5-1), mask #x0000003E (its base is 0)
;;;;   c13, cN, 1    the trace process ID
;;;;
;;;; ---- the ARM926EJ-S (ARM926EJ-S TRM r0p5 chapter 2 *(unverified: from memory)*)
;;;;
;;;;   c0, c0, 0     main ID           read #x41069265 (r0p5, ARMv5TEJ)
;;;;   c0, c0, 1     cache type        read #x1D112152 (Harvard 16 KiB I / 8 KiB D, 4-way, 32 B)
;;;;   c0, c0, 2     TCM status        read #x00000000 (no TCM present by default)
;;;;   c1, c0, 0     control           bits #x0005F387 written, #x78 read as 1:
;;;;                                   0 MMU, 1 A, 2 data cache, 7 big-endian (B: as
;;;;                                   the reset left it, the pin BIGENDINIT, which is
;;;;                                   the machine's, as its bus's byte order is; a
;;;;                                   write that changes it is refused: :unpredictable), 8 S, 9 R, 12 instruction cache,
;;;;                                   13 V (the high vectors), 14 round-robin, 15 L4,
;;;;                                   16 DTCM enable, 18 ITCM enable
;;;;   c2, c0, 0     TTBR              mask #xFFFFC000 (16 KiB-aligned L1 table base)
;;;;   c3, c0, 0     DACR              domain access control
;;;;   c5, c0, 0-1   DFSR, IFSR        fault status (data, instruction)
;;;;   c6, c0, 0     FAR               fault address
;;;;   c7, ...       cache operations: no effect here; c7, c0, 4 wait for interrupt;
;;;;                 MRC c7, c10, 3 and c7, c14, 3 (test & clean / invalidate DCache)
;;;;                 read #x40000000 (Z set: cache clean)
;;;;   c8, ...       TLB operations: no effect here
;;;;   c9, c0, 0-1   cache lockdown (data, instruction)
;;;;   c9, c1, 0-1   DTCM, ITCM region registers, mask #xFFFFF03F
;;;;   c10, c0, 0    TLB lockdown
;;;;   c13, c0, 0-1  FCSE PID, context ID
;;;;
;;;; ---- the ARM11 MPCore ([ARM11MPTRM] chapter 3 *(unverified: the IDs and
;;;; the bits read as 1 from memory)*; [ARMARM7] B4 for ARMv6's registers)
;;;;
;;;;   c0, c0, 0     main ID           read #x410FB025
;;;;   c0, c0, 1     cache type        read #x1D192992
;;;;   c0, c0, 3     TLB type          read #x00000800
;;;;   c0, c0, 5     CPU ID            +CP15-MPIDR+: the machine writes the core's number
;;;;   c1, c0, 0     control           written whole, #x00050078 read as 1: 0 the
;;;;                                   MMU, 1 A, 2 the data cache, 7 B and 25 EE
;;;;                                   (big-endian: refused, :unpredictable),
;;;;                                   11 branch prediction, 12 the instruction
;;;;                                   cache, 13 V (the high vectors), 22 U, 23 XP
;;;;   c1, c0, 1-2   auxiliary control, coprocessor access control
;;;;   c2, c0, 0-2   TTBR0, TTBR1, TTBCR   c3, c0, 0  DACR
;;;;   c5, c0, 0-1   DFSR, IFSR            c6, c0, 0-1  FAR, WFAR
;;;;   c7, ...       the cache operations: nothing; c7, c0, 4 wait for
;;;;                 interrupt; c7, c5, 4 (ISB), c7, c10, 4 (DSB), c7,
;;;;                 c10, 5 (DMB): barriers, User mode too
;;;;   c8, ...       the TLB operations: nothing
;;;;   c10, c2, 0-1  PRRR, NMRR
;;;;   c13, c0, 0-4  FCSE PID, context ID, TPIDRURW (User mode reads and
;;;;                 writes), TPIDRURO (User mode reads), TPIDRPRW
;;;;   c15, c12, 0-3 the performance monitor ([LIBN3DS] performance_monitor.h,
;;;;                 after [ARM11MPTRM]): its control register (0 the three
;;;;                 counters on, 1 the count registers := 0, 2 the cycle
;;;;                 counter := 0, 3 divide by 64, 4-6 the interrupts, 8-10
;;;;                 the overflow flags, 12-19 and 20-27 the events), the
;;;;                 cycle counter, count registers 0 and 1. Off, they keep
;;;;                 what is written; a write that turns them on is refused
;;;;                 (:unpredictable), since nothing here counts cycles
;;;;
;;;; ---- the Cortex-A9 at PL1 (a9sys: [A9TRM] 4.2-4.3, the ARMv7 VMSA's
;;;; registers [ARMARM7] B4.1; the IDs and the cache geometry as [A9TRM]
;;;; 4.3 gives them for r4p1 *(unverified: read from memory)*)
;;;;
;;;;   c0, c0, 0-6   MIDR #x414FC091, CTR #x83338003, TCMTR 0, TLBTR 0,
;;;;                 MPIDR (+CP15-MPIDR+: the machine writes it), REVIDR 0
;;;;   c0, c1-c2     ID_PFR0-1, ID_DFR0, ID_AFR0, ID_MMFR0-3, ID_ISAR0-5
;;;;   1:c0, c0, 0-1 CCSIDR (of the cache CSSELR selects: 32 KiB, 4 ways, 32-byte
;;;;                 lines), CLIDR #x09200003 (L1 instruction and data)
;;;;   2:c0, c0, 0   CSSELR
;;;;   c1, c0, 0-2   SCTLR (written whole; U (22) and bits #x00C50078 read as 1;
;;;;                 EE (25) and B (7) refused: big-endian), ACTLR, CPACR
;;;;   c1, c1, 0-2   SCR, SDER, NSACR
;;;;   c2, c3        TTBR0, TTBR1, TTBCR, DACR
;;;;   c5, c6        DFSR, IFSR, ADFSR, AIFSR; DFAR, IFAR
;;;;   c7            the cache maintenance: nothing; PAR (c7, c4, 0); the
;;;;                 address translations (c7, c8, 0-7) put the address with
;;;;                 the MMU off in PAR, the machine's hook may say otherwise;
;;;;                 the barriers (c7, c5, 4; c7, c10, 4-5), User mode too;
;;;;                 c7, c0, 4 wait for interrupt
;;;;   c8            the TLB maintenance: nothing here, the machine's hook
;;;;   c9            PMCR kept; the other performance monitors read 0
;;;;   c10           PRRR, NMRR, the TLB lockdown
;;;;   c12           VBAR (the vectors' base where SCTLR.V is 0), MVBAR, ISR
;;;;                 (0: the machine's lines are ARM-IRQ-LINE, ARM-FIQ-LINE)
;;;;   c13           FCSE PID, CONTEXTIDR, TPIDRURW, TPIDRURO, TPIDRPRW
;;;;   c15, c0, 0-1  the power control and diagnostic registers, kept
;;;;   4:c15, c0, 0  CBAR, the private memory region's base (+CP15-CBAR+: the
;;;;                 machine writes it); the rest of c15 reads 0, ignores writes
;;;;
;;;; Each function below is one for each of the build's models with :cp15
;;;; (DEFUN-EACH-MODEL, state.lisp): a machine with two such CPUs (the 3DS's
;;;; ARM11 and ARM9) has the registers of each.
;;;;
;;;; The registers are stored: the MMU, the caches and the TLB are not
;;;; described (the memory is the machine's flat map), nor the control
;;;; register's U and A (the alignment is the model's: ARMv6 with U 0).
;;;; The coprocessor access register does not gate the VFP.
;;;;
;;;; A TCM region's size is 512 << size bytes (ARM-TCM-SIZE); its base is
;;;; the register's bits 31-12 (ARM-TCM-BASE). The machine maps a TCM where
;;;; ARM-CP15-WRITTEN tells it the region or the control register changed.

(in-package :isa.a32)

;; the CP15 array's words (a :cp15 model's): the arm946e's
(defconstant +cp15-control+ 0)
(defconstant +cp15-dcacheable+ 1)
(defconstant +cp15-icacheable+ 2)
(defconstant +cp15-bufferable+ 3)
(defconstant +cp15-dap+ 4)            ; c5, c0, 0-3: 4-7
(defconstant +cp15-region+ 8)         ; c6, c0-c7: 8-15
(defconstant +cp15-dlock+ 16)
(defconstant +cp15-ilock+ 17)
(defconstant +cp15-dtcm+ 18)
(defconstant +cp15-itcm+ 19)
(defconstant +cp15-trace+ 20)
;; the arm11's and the a9sys's
(defconstant +cp15-auxctrl+ 1)
(defconstant +cp15-cpacr+ 2)
(defconstant +cp15-ttbr0+ 3)
(defconstant +cp15-ttbr1+ 4)
(defconstant +cp15-ttbcr+ 5)
(defconstant +cp15-dacr+ 6)
(defconstant +cp15-dfsr+ 7)
(defconstant +cp15-ifsr+ 8)
(defconstant +cp15-far+ 9)
(defconstant +cp15-wfar+ 10)
(defconstant +cp15-prrr+ 11)
(defconstant +cp15-nmrr+ 12)
(defconstant +cp15-fcse+ 13)
(defconstant +cp15-contextid+ 14)
(defconstant +cp15-tpidrprw+ 15)
(defconstant +cp15-mpidr+ 16)
;; the arm11's performance monitor
(defconstant +cp15-pmnc+ 17)
(defconstant +cp15-ccnt+ 18)
(defconstant +cp15-pmn0+ 19)
(defconstant +cp15-pmn1+ 20)
;; the a9sys's (+cp15-wfar+ is its IFAR)
(defconstant +cp15-vbar+ 17)
(defconstant +cp15-scr+ 18)
(defconstant +cp15-sder+ 19)
(defconstant +cp15-nsacr+ 20)
(defconstant +cp15-csselr+ 21)
(defconstant +cp15-par+ 22)
(defconstant +cp15-adfsr+ 23)
(defconstant +cp15-aifsr+ 24)
(defconstant +cp15-pmcr+ 25)
(defconstant +cp15-mvbar+ 26)
(defconstant +cp15-power+ 27)
(defconstant +cp15-diag+ 28)
(defconstant +cp15-tlblock+ 29)
(defconstant +cp15-cbar+ 30)

;; ARMv6's alignment (the arm11: a model with :armv6 and :cp15), from the
;; control register: U (bit 22) 1, LDR, STR, LDRH, STRH ... reach any
;; address and LDM, STM, SWP (and LDRD, STRD, the exclusives: always) need
;; a word-aligned one, else :alignment; U 0, the legacy behaviour of the
;; older models (ldst.lisp, ldm.lisp); A (bit 1) 1, every unaligned access
;; raises :alignment ([ARMARM7] appendix "ARMv6 differences", the
;; alignment table *(unverified: the section from memory)*). The machine
;; sets U (the 3DS's kernel boots with it 1). The arm7tdmi, arm946e, a9 and
;; a57 read neither.
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun v6-align-p (env) (a32-has-in env :armv6 :cp15)))
(defmacro sctlr-u () `(ldb (byte 1 22) (aref (arm-cp15 cpu) +cp15-control+)))
(defmacro sctlr-a () `(ldb (byte 1 1) (aref (arm-cp15 cpu) +cp15-control+)))

;; a TCM region register's base and size in bytes
(defmacro arm-tcm-base (reg) `(logand ,reg #xFFFFF000))
(defmacro arm-tcm-size (reg) `(ash 512 (logand (ash ,reg -1) 31)))

(when-a32-has (:cp15)

(declaim (notinline arm-cp15-written))
(defun arm-cp15-written (cpu key value)
  "a CP15 register written by MCR (or a wait for interrupt, KEY #x0704 or #x0782):
   the machine's hook (the header); this default does nothing"
  (declare (type arm cpu) (type (unsigned-byte 16) key) (type (unsigned-byte 32) value) (ignore cpu key value))
  nil)

;; the CP15 array's index of KEY (a register the model stores), else -1
(defun-each-model arm-cp15-index (:cp15) (key)
  (declare (type (unsigned-byte 16) key))
  (let ((crn (logand (ash key -8) 15)) (crm (logand (ash key -4) 15)) (op2 (logand key 7)))
    (model-case
      (:arm946e
       (cond ((>= key #x1000) -1)
             ((= key #x0100) +cp15-control+)
             ((= key #x0200) +cp15-dcacheable+)
             ((= key #x0201) +cp15-icacheable+)
             ((= key #x0300) +cp15-bufferable+)
             ((and (= crn 5) (= crm 0) (< op2 4)) (+ +cp15-dap+ op2))
             ((and (= crn 6) (< op2 2)) (+ +cp15-region+ (logand crm 7)))
             ((= key #x0900) +cp15-dlock+)
             ((= key #x0901) +cp15-ilock+)
             ((= key #x0910) +cp15-dtcm+)
             ((= key #x0911) +cp15-itcm+)
             ((and (= crn 13) (= op2 1) (< crm 2)) +cp15-trace+)
             (t -1)))
      (:arm926ej
       (cond ((>= key #x1000) -1)
             ((= key #x0100) +cp15-control+)
             ((= key #x0200) +cp15-ttbr0+)
             ((= key #x0300) +cp15-dacr+)
             ((= key #x0500) +cp15-dfsr+)
             ((= key #x0501) +cp15-ifsr+)
             ((= key #x0600) +cp15-far+)
             ((= key #x0900) +cp15-dlock+)
             ((= key #x0901) +cp15-ilock+)
             ((= key #x0910) +cp15-dtcm+)
             ((= key #x0911) +cp15-itcm+)
             ((= key #x0A00) +cp15-tlblock+)
             ((= key #x0D00) +cp15-fcse+)
             ((= key #x0D01) +cp15-contextid+)
             (t -1)))
      (:arm11
       (cond ((= key #x0005) +cp15-mpidr+)
             ((= key #x0100) +cp15-control+)
             ((= key #x0101) +cp15-auxctrl+)
             ((= key #x0102) +cp15-cpacr+)
             ((= key #x0200) +cp15-ttbr0+)
             ((= key #x0201) +cp15-ttbr1+)
             ((= key #x0202) +cp15-ttbcr+)
             ((= key #x0300) +cp15-dacr+)
             ((= key #x0500) +cp15-dfsr+)
             ((= key #x0501) +cp15-ifsr+)
             ((= key #x0600) +cp15-far+)
             ((= key #x0601) +cp15-wfar+)
             ((= key #x0A20) +cp15-prrr+)
             ((= key #x0A21) +cp15-nmrr+)
             ((= key #x0D00) +cp15-fcse+)
             ((= key #x0D01) +cp15-contextid+)
             ((= key #x0D04) +cp15-tpidrprw+)
             ((= (logand key #xFFFC) #x0FC0) (+ +cp15-pmnc+ op2))
             (t -1)))
      (:a9sys
       (cond ((= key #x0005) +cp15-mpidr+)
             ((= key #x2000) +cp15-csselr+)
             ((= key #x0100) +cp15-control+)
             ((= key #x0101) +cp15-auxctrl+)
             ((= key #x0102) +cp15-cpacr+)
             ((= key #x0110) +cp15-scr+)
             ((= key #x0111) +cp15-sder+)
             ((= key #x0112) +cp15-nsacr+)
             ((= key #x0200) +cp15-ttbr0+)
             ((= key #x0201) +cp15-ttbr1+)
             ((= key #x0202) +cp15-ttbcr+)
             ((= key #x0300) +cp15-dacr+)
             ((= key #x0500) +cp15-dfsr+)
             ((= key #x0501) +cp15-ifsr+)
             ((= key #x0510) +cp15-adfsr+)
             ((= key #x0511) +cp15-aifsr+)
             ((= key #x0600) +cp15-far+)
             ((= key #x0602) +cp15-wfar+)
             ((= key #x0740) +cp15-par+)
             ((= key #x09C0) +cp15-pmcr+)
             ((= key #x0A00) +cp15-tlblock+)
             ((= key #x0A20) +cp15-prrr+)
             ((= key #x0A21) +cp15-nmrr+)
             ((= key #x0C00) +cp15-vbar+)
             ((= key #x0C01) +cp15-mvbar+)
             ((= key #x0D00) +cp15-fcse+)
             ((= key #x0D01) +cp15-contextid+)
             ((= key #x0D04) +cp15-tpidrprw+)
             ((= key #x0F00) +cp15-power+)
             ((= key #x0F01) +cp15-diag+)
             ((= key #x4F00) +cp15-cbar+)
             (t -1)))
      (t -1))))

;; the bits of a register that MCR writes, and those that read as 1
(defun-each-model arm-cp15-mask (:cp15) (index)
  (declare (type (signed-byte 16) index))
  (model-case
    (:arm946e (cond ((= index +cp15-control+) #x000FF085)
                    ((= index +cp15-dtcm+) #xFFFFF03E)
                    ((= index +cp15-itcm+) #x0000003E)
                    (t #xFFFFFFFF)))
    (:arm926ej (cond ((= index +cp15-control+) #x0005F387)
                     ((= index +cp15-ttbr0+) #xFFFFC000)
                     ((or (= index +cp15-dtcm+) (= index +cp15-itcm+)) #xFFFFF03F)
                     (t #xFFFFFFFF)))
    (:arm11 (if (= index +cp15-mpidr+) 0 #xFFFFFFFF))
    (:a9sys (cond ((or (= index +cp15-mpidr+) (= index +cp15-cbar+)) 0)
                  ((or (= index +cp15-vbar+) (= index +cp15-mvbar+)) #xFFFFFFE0)
                  ((= index +cp15-csselr+) #xF)
                  (t #xFFFFFFFF)))
    (t #xFFFFFFFF)))
(defun-each-model arm-cp15-ones (:cp15) (index)
  (declare (type (signed-byte 16) index))
  (model-case
    (:arm946e (if (= index +cp15-control+) #x78 0))
    (:arm926ej (if (= index +cp15-control+) #x78 0))
    (:arm11 (if (= index +cp15-control+) #x00050078 0))
    (:a9sys (if (= index +cp15-control+) #x00C50078 0))
    (t 0)))
;; does V, written where the control register holds NOW, ask for data in the other byte order? (refused)
(defun-each-model arm-cp15-big-endian (:cp15) (v now)
  (declare (type (unsigned-byte 32) v now) (ignorable now))
  (model-case
    (:arm926ej (/= (logand (logxor v now) #x80) 0))
    (:arm11 (/= (logand v #x02000080) 0))
    (:a9sys (/= (logand v #x02000080) 0))
    (t (/= (logand v #x80) 0))))

(defun-each-model arm-cp15-read (:cp15) (cpu key)
  "MRC p15: the register KEY's value; an UNDEFINED one raises :illegal"
  (declare (type arm cpu) (type (unsigned-byte 16) key))
  (let ((i (of-model arm-cp15-index key)) (user (= (logand (arm-cpsr cpu) 31) +mode-usr+)))
    (model-case
      (:arm946e
       (cond (user (raise :illegal) 0)
             ((>= i 0) (logior (aref (arm-cp15 cpu) i) (of-model arm-cp15-ones i)))
             ((= key #x0000) #x41059461)
             ((= key #x0001) #x0F0D2112)
             ((= key #x0002) #x00140180)
             (t (raise :illegal) 0)))
      (:arm926ej
       (cond (user (raise :illegal) 0)
             ((>= i 0) (logior (aref (arm-cp15 cpu) i) (of-model arm-cp15-ones i)))
             ((= key #x0000) #x41069265)
             ((= key #x0001) #x1D112152)
             ((= key #x0002) #x00000000)
             ((or (= key #x07A3) (= key #x07E3)) #x40000000)
             (t (raise :illegal) 0)))
      (:arm11
       (cond ((= key #x0D02) (arm-tpidrurw cpu))
             ((= key #x0D03) (arm-tpidruro cpu))
             (user (raise :illegal) 0)
             ((>= i 0) (logior (aref (arm-cp15 cpu) i) (of-model arm-cp15-ones i)))
             ((= key #x0000) #x410FB025)
             ((= key #x0001) #x1D192992)
             ((= key #x0003) #x00000800)
             (t (raise :illegal) 0)))
      (:a9sys
       (cond ((= key #x0D02) (arm-tpidrurw cpu))
             ((= key #x0D03) (arm-tpidruro cpu))
             (user (raise :illegal) 0)
             ((>= i 0) (logior (aref (arm-cp15 cpu) i) (of-model arm-cp15-ones i)))
             ((= key #x0000) #x414FC091)
             ((= key #x0001) #x83338003)
             ((or (= key #x0002) (= key #x0003) (= key #x0006)) 0)
             ((= key #x0004) #x414FC091)        ; c0, c0, 4 and 7: aliases of MIDR ([ARMARM7] B4.1.105)
             ((= key #x0007) #x414FC091)
             ((= key #x0010) #x00001031)        ; ID_PFR0
             ((= key #x0011) #x00000011)        ; ID_PFR1
             ((= key #x0012) #x00010444)        ; ID_DFR0
             ((= key #x0013) 0)                 ; ID_AFR0
             ((= key #x0014) #x00100103)        ; ID_MMFR0
             ((= key #x0015) #x20000000)        ; ID_MMFR1
             ((= key #x0016) #x01230000)        ; ID_MMFR2
             ((= key #x0017) #x00102111)        ; ID_MMFR3
             ((= key #x0020) #x00101111)        ; ID_ISAR0
             ((= key #x0021) #x13112111)        ; ID_ISAR1
             ((= key #x0022) #x21232041)        ; ID_ISAR2
             ((= key #x0023) #x11112131)        ; ID_ISAR3
             ((= key #x0024) #x00011142)        ; ID_ISAR4
             ((< key #x0030) 0)                 ; the rest of c0, c1-c2: reserved, RAZ
             ;; CCSIDR of the cache CSSELR selects: the data (0) or instruction (1) cache, 32 KiB, 4 ways,
             ;; 32-byte lines: NumSets 255, Associativity 3, LineSize 1; WT WB RA WA for the data cache
             ((= key #x1000) (if (logbitp 0 (aref (arm-cp15 cpu) +cp15-csselr+)) #x200FE019 #xE00FE019))
             ((= key #x1001) #x09200003)        ; CLIDR: L1 separate, LoUU 1, LoC 1
             ((= key #x1007) 0)                 ; AIDR
             ((= (logand key #x0F00) #x0900) 0)  ; the other performance monitors and c9's
             ((= key #x0C10) 0)                 ; ISR
             ((= (logand key #x0F00) #x0F00) 0) ; the rest of c15
             (t (raise :illegal) 0)))
      (t (raise :illegal) 0))))

(defun-each-model arm-cp15-write (:cp15) (cpu key value)
  "MCR p15: VALUE into the register KEY, or the operation KEY; then the machine's hook.
   An UNDEFINED one raises :illegal"
  (declare (type arm cpu) (type (unsigned-byte 16) key) (type (unsigned-byte 32) value))
  (let ((i (of-model arm-cp15-index key)) (user (= (logand (arm-cpsr cpu) 31) +mode-usr+))
        (crn (logand (ash key -8) 15)))
    (cond ((model-case (:arm11 (= key #x0D02)) (:a9sys (= key #x0D02)) (t nil))
           (setf (arm-tpidrurw cpu) value)
           (arm-cp15-written cpu key value))
          ;; the arm11's barriers, User mode too: nothing more on one thread (sync.lisp)
          ((model-case (:arm11 (or (= key #x0754) (= key #x07A4) (= key #x07A5)))
                       (:a9sys (or (= key #x0754) (= key #x07A4) (= key #x07A5))) (t nil)) nil)
          (user (raise :illegal))
          ((= key #x0D03) (model-case (:arm11 (setf (arm-tpidruro cpu) value) (arm-cp15-written cpu key value))
                                      (:a9sys (setf (arm-tpidruro cpu) value) (arm-cp15-written cpu key value))
                                      (t (raise :illegal))))
          ;; the arm11's performance monitor: the counters cleared, never on (the header)
          ((model-case (:arm11 (= key #x0FC0)) (t nil))
           (if (logbitp 0 value)
               (raise :unpredictable)
               (let ((c (arm-cp15 cpu)))
                 (when (logbitp 1 value) (setf (aref c +cp15-pmn0+) 0 (aref c +cp15-pmn1+) 0))
                 (when (logbitp 2 value) (setf (aref c +cp15-ccnt+) 0))
                 (setf (aref c +cp15-pmnc+) (logand value #x0FFFF078))
                 (arm-cp15-written cpu key value))))
          ((and (>= i 0) (/= (of-model arm-cp15-mask i) 0))
           (let ((v (logior (logand value (of-model arm-cp15-mask i)) (of-model arm-cp15-ones i))))
             (if (and (= i +cp15-control+) (of-model arm-cp15-big-endian v (aref (arm-cp15 cpu) i)))
                 (raise :unpredictable)          ; big-endian data: refused (the header)
                 (progn
                   (setf (aref (arm-cp15 cpu) i) v)
                   ;; the vectors: SCTLR.V's high ones, else 0 (the a9sys: VBAR)
                   (when (or (= i +cp15-control+) (model-case (:a9sys (= i +cp15-vbar+)) (t nil)))
                     (let ((c (aref (arm-cp15 cpu) +cp15-control+)))
                       (setf (arm-vbase cpu)
                             (if (= (logand c #x2000) 0)
                                 (model-case (:a9sys (aref (arm-cp15 cpu) +cp15-vbar+)) (t 0))
                                 #xFFFF0000))))
                   (arm-cp15-written cpu key v)))))
          ;; wait for interrupt
          ((or (= key #x0704) (model-case (:arm946e (= key #x0782)) (t nil)))
           (setf (arm-halted cpu) 1)
           (arm-cp15-written cpu key value))
          ;; the a9sys's address translations (c7, c8, 0-7): PAR the address as the MMU off gives it (the
          ;; machine's hook may set it otherwise)
          ((model-case (:a9sys (= (logand key #xFFF8) #x0780)) (t nil))
           (setf (aref (arm-cp15 cpu) +cp15-par+) (logand value #xFFFFF000))
           (arm-cp15-written cpu key value))
          ;; the cache operations (c7), and the arm11's TLB operations (c8): no cache, no TLB here; the
          ;; a9sys's TLB operations and the rest of its c9 and c15 told to the machine's hook
          ((and (= crn 7) (< key #x1000)) nil)
          ((model-case ((:arm926ej :arm11) (and (= crn 8) (< key #x1000))) (t nil))
           (arm-cp15-written cpu key value))
          ((model-case (:a9sys (and (or (= crn 8) (= crn 9) (= crn 15)) (< key #x8000))) (t nil))
           (arm-cp15-written cpu key value))
          (t (raise :illegal)))))

) ; when-a32-has
