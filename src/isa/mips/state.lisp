;;;; state.lisp - the one MIPS state every model runs on, and the accessors every semantics body uses.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; One abstract machine for every MIPS model (model.lisp): the state is the
;;;; union of what the models architect, and a model uses the part it has.
;;;; [MIPSIV] ch. 1 and [R3000] ch. 2: 32 general registers with r0 hard-wired
;;;; to 0, HI and LO, the pc; coprocessor 0 (system control), 1 (the FPU), 2
;;;; (a coprocessor of the implementation: the PS1's GTE, the PS2's VU0).
;;;;
;;;;  - gpr:   the 32 GPRs, 64 bits. In a model of :xlen 32 (R3000A) each
;;;;           holds a 32-bit value zero-extended (its high half is always 0);
;;;;           in a model of :xlen 64 (R5900) the full register. A 32-bit
;;;;           result is written through SET-GPR32, which in a 64-bit model
;;;;           sign-extends it ([MIPSIV] 1.4: "32-bit operations ... sign-
;;;;           extend"), so a MIPS I program computes the same 32-bit values on
;;;;           both: the PS1's code runs on the PS2's EE.
;;;;  - gprhi: the high 64 bits of each GPR of the R5900, which are 128 bits
;;;;           wide for its multimedia instructions (MMI, lq/sq) [EEUM].
;;;;  - hi lo: the multiply/divide results; hi1 lo1 the R5900's second
;;;;           pipeline's (mult1, div1 ...); sa the R5900's shift amount
;;;;           register (mtsa, qfsrv).
;;;;  - pc npc nnpc: the instruction executing, the next one (its delay slot
;;;;           when it is a branch) and the one after. A step moves npc to pc
;;;;           and nnpc to npc; a taken branch writes nnpc (BRANCH-TO), so the
;;;;           delay slot runs first; a branch-likely not taken skips its slot
;;;;           (NULLIFY). jmp: 1 if the instruction wrote nnpc; bd: 1 while
;;;;           the instruction executing is in a delay slot (Cause.BD).
;;;;  - ldr ldv: a load in flight in its load delay slot (the R3000A's: the
;;;;           next instruction still sees the old value) [R3000] 2.5.
;;;;  - cop0:  the coprocessor 0 registers (32 bits each).
;;;;  - fpr fcr31 facc: the R5900's single-precision FPU registers, its
;;;;           control/status register and its accumulator [EEUM] ch. 8.
;;;;  - cop2d cop2c: coprocessor 2's data and control registers as mfc2/cfc2
;;;;           number them (the GTE's [PSXSPX]; the VU0's integer and special
;;;;           registers vi0-vi15, status, MAC, clip, R, I, Q ... [VUUM]).
;;;;  - vf:    VU0's 32 floating-point vectors, lanes x y z w at 4r+0 ... 4r+3.
;;;;  - exc:   an exception left for the run loop (codes below).
;;;;  - lfr lfv: in a model with :load-delay, the load in flight while the
;;;;           instruction executes (ldr ldv as the step found them):
;;;;           lwl/lwr merge with it (mips1.lisp GPR-INFLIGHT). 0 outside a step.
;;;;  - bt:    1 while the instruction executing is in the delay slot of a
;;;;           branch that was taken (Cause.BT, [PSXSPX] "cop0r13"); in a
;;;;           model with :load-delay bd is then 1 for the slot of any branch,
;;;;           taken or not, as Cause.BD is (exec.lisp).
;;;;  - cpcond0: the R5900's coprocessor 0 condition (BC0F/BC0T), which its
;;;;           machine sets from the DMAC [EEUM] (cop0.lisp).
;;;;  - cop0x: the R5900's COP0 registers with their own moves: 1 IAB, 2
;;;;           IABM, 3 DAB, 4 DABM, 5 DVB, 6 DVBM, 8 PCR0, 9 PCR1 (cop0.lisp).
;;;;  - tlb:   the R5900's 48 TLB entries, 4 words each: PageMask, EntryHi,
;;;;           EntryLo0, EntryLo1 (cop0.lisp).
;;;;  - vacc:  VU0's accumulator ACC, lanes x y z w (vu0.lisp).
;;;;  - rspvr rspacc rspvco rspvcc rspvce rspdivin rspdivout rspdph: the
;;;;           N64 RSP's vector unit (rspvu.lisp): 32 vector registers of 8
;;;;           16-bit lanes (lane 0 the most significant), the 48-bit
;;;;           accumulator of each lane, the flags VCO VCC VCE as their
;;;;           control registers show them, the reciprocal unit's DivIn,
;;;;           DivOut and DPH.
;;;; The VR4300's (model vr4300; its 32-bit COP0 registers are cop0's):
;;;;  - cop0w: its 64-bit COP0 registers by number: 4 Context, 8 BadVAddr,
;;;;           10 EntryHi, 14 EPC, 17 LLAddr, 20 XContext, 30 ErrorEPC.
;;;;  - tlbw:  its 32 TLB entries, 4 doublewords each: EntryHi (VPN2 less
;;;;           the mask, R, ASID), EntryLo0, EntryLo1 (PFN C D V), PageMask
;;;;           with bit 0 the global bit G (mmu4k.lisp).
;;;;  - fpd:   its 32 FPRs of 64 bits (fpu4k.lisp; FCR31 is fcr31).
;;;;  - llbit: the LL/SC link; c0latch: the last value written to COP0
;;;;           (what an unimplemented register reads); cop2l: the latch
;;;;           behind every COP2 move (it has no COP2).
;;;;  - cycles: PClock cycles as Count sees them (Count is bits 32..1);
;;;;           retired: instructions executed (Random follows it);
;;;;           rndbase rndprev rndpwired: Random's restart after a Wired
;;;;           write (cop0r4k.lisp).
;;;;  - re:    7 while reverse endian applies (SR.RE in user mode), else 0.
;;;;  - ce:    Cause.CE of a pending exception other than coprocessor
;;;;           unusable (whose raise records its own): COP2's reserved
;;;;           encodings, CTC1's FPE (cop0r4k.lisp VR4300-TAKE-EXCEPTION).
;;;;  - cached lastva: the cache attribute and the virtual address of the
;;;;           last translated data access; ictag icdata dctag dcdata: the
;;;;           primary caches' tags and lines (cache4k.lisp, LLE).
;;;;  - why:   with +exc-unsupported+ pending, the gap that the kit refused;
;;;;           gaps: how many times each gap occurred (vrdefs.lisp
;;;;           VR4300-GAP).
;;;;  - pcx npcx nnpcx: the upper words of its 64-bit pc, npc and nnpc,
;;;;           XORed with the sign extension of the 32-bit slot: 0 for a
;;;;           sign-extended 32-bit address, so pc, npc and nnpc keep their
;;;;           meaning (an LLE build's; always 0 in HLE: VR-PC64 below).
;;;;
;;;; Slots may be added, never renamed (the recompiler addresses them by
;;;; offset, other areas read them by name).
;;;;
;;;; Memory: each model in its own byte order (model.lisp MIPS-ORDER): the
;;;; R3000A and the R5900 are used little-endian, so on the core's
;;;; big-endian guest memory (src/core/mem.lisp) their accesses are byte
;;;; swaps, as RV64's; the VR4300 is big-endian, as the memory is. For the
;;;; R3000A and the R5900 addresses are 32 bits (the R5900 runs in 32-bit
;;;; address mode) and mapping segments (kuseg, kseg0, kseg1) and devices
;;;; to memory is the machine's (src/sys). The VR4300 translates its own
;;;; (WITH-VADDR, mmu4k.lisp): its machine sees physical addresses.

(in-package :isa.mips)

(defstruct (mips (:conc-name mips-))
  (gpr (make-array 32 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (32)))
  (gprhi (make-array 32 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (32)))
  (hi 0 :type (unsigned-byte 64))
  (lo 0 :type (unsigned-byte 64))
  (hi1 0 :type (unsigned-byte 64))
  (lo1 0 :type (unsigned-byte 64))
  (sa 0 :type (unsigned-byte 32))
  (pc 0 :type (unsigned-byte 32))
  (npc 4 :type (unsigned-byte 32))
  (nnpc 8 :type (unsigned-byte 32))
  (bd 0 :type (unsigned-byte 8))
  (jmp 0 :type (unsigned-byte 8))
  (ldr 0 :type (unsigned-byte 8))
  (ldv 0 :type (unsigned-byte 64))
  (cop0 (make-array 32 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (32)))
  (fpr (make-array 32 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (32)))
  (fcr31 0 :type (unsigned-byte 32))
  (facc 0 :type (unsigned-byte 32))
  (cop2d (make-array 32 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (32)))
  (cop2c (make-array 32 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (32)))
  (vf (make-array 128 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (128)))
  (exc 0 :type (unsigned-byte 8))
  (lfr 0 :type (unsigned-byte 8))
  (lfv 0 :type (unsigned-byte 64))
  (bt 0 :type (unsigned-byte 8))
  ;; the R5900's (cop0.lisp, vu0.lisp)
  (cpcond0 0 :type (unsigned-byte 8))
  (cop0x (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (16)))
  (tlb (make-array 192 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (192)))
  (vacc (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (4)))
  ;; the RSP's vector unit (rspvu.lisp)
  (rspvr (make-array 32 :element-type '(unsigned-byte 128) :initial-element 0)
   :type (simple-array (unsigned-byte 128) (32)))
  (rspacch 0 :type (unsigned-byte 128))
  (rspaccm 0 :type (unsigned-byte 128))
  (rspaccl 0 :type (unsigned-byte 128))
  (rspvco 0 :type (unsigned-byte 16))
  (rspvcc 0 :type (unsigned-byte 16))
  (rspvce 0 :type (unsigned-byte 8))
  (rspdivin 0 :type (unsigned-byte 16))
  (rspdivout 0 :type (unsigned-byte 16))
  (rspdph 0 :type (unsigned-byte 8))
  ;; the VR4300's (cop0r4k.lisp, mmu4k.lisp, cache4k.lisp, fpu4k.lisp)
  (cop0w (make-array 32 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (32)))
  (tlbw (make-array 128 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (128)))
  (fpd (make-array 32 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (32)))
  (llbit 0 :type (unsigned-byte 8))
  (c0latch 0 :type (unsigned-byte 64))
  (cop2l 0 :type (unsigned-byte 64))
  (cycles 0 :type (unsigned-byte 64))
  (retired 0 :type (unsigned-byte 64))
  (rndbase 0 :type (unsigned-byte 64))
  (rndprev 0 :type (unsigned-byte 64))
  (rndpwired 0 :type (unsigned-byte 8))
  (re 0 :type (unsigned-byte 8))
  (cached 0 :type (unsigned-byte 8))
  (lastva 0 :type (unsigned-byte 64))
  (ictag (make-array 512 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (512)))
  (icdata (make-array 4096 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (4096)))
  (dctag (make-array 512 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (512)))
  (dcdata (make-array 2048 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (2048)))
  (ce 0 :type (unsigned-byte 8))
  (why 0 :type (unsigned-byte 8))
  (gaps (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (8)))
  (pcx 0 :type (unsigned-byte 32))
  (npcx 0 :type (unsigned-byte 32))
  (nnpcx 0 :type (unsigned-byte 32))
  ;; the Allegrex's (allegrex.lisp): its interrupt controller's enable (MFIC, MTIC); the FPU's
  ;; condition before the last compare, and the steps it stays what a BC1 sees; the kind of the
  ;; taken branch or jump whose delay slot runs next, and that slot's next address; its VFPU's 128
  ;; singles and 16 control registers (vfpu.lisp)
  (ic 0 :type (unsigned-byte 32))
  (fcco 0 :type (unsigned-byte 8))
  (fcch 0 :type (unsigned-byte 8))
  (slotk 0 :type (unsigned-byte 8))
  (slota 0 :type (unsigned-byte 32))
  (vfr (make-array 128 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (128)))
  (vfc (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (16)))
  ;; the Allegrex's debug registers (DR0=DRCNTL, DR1=DEPC, DR2-3=DDATA0-1, DR4=IBC, DR5=DBC,
  ;; DR8-9=IBA/IBAM, DR12-15=DBA/DBAM/DBD/DBDM; MFDR, MTDR, DBREAK, DRET)
  (dr (make-array 32 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (32)))
  ;; Cavium/Marvell Octeon multiplier and product registers (octeon.lisp)
  (mpl0 0 :type (unsigned-byte 64))
  (mpl1 0 :type (unsigned-byte 64))
  (mpl2 0 :type (unsigned-byte 64))
  (p0   0 :type (unsigned-byte 64))
  (p1   0 :type (unsigned-byte 64))
  (p2   0 :type (unsigned-byte 64))
  ;; the recompiler's spill area (rec/vec.lisp): what an instruction's plans hold past the scratch
  ;; registers, dead at the instruction's end; the interpreter never reads it
  (rec-spill (make-array 128 :element-type '(unsigned-byte 128) :initial-element 0)
   :type (simple-array (unsigned-byte 128) (128))))

;;; pending exceptions (mips-exc): the ExcCode of Cause [MIPSIV] 5.2, plus 1
;;; for "illegal" (reserved instruction: no instruction of the model has
;;; this encoding), so that 0 stays "none"
(defconstant +exc-none+ 0)
(defconstant +exc-illegal+ 1)           ; RI, ExcCode 10
(defconstant +exc-syscall+ 2)           ; Sys, 8
(defconstant +exc-break+ 3)             ; Bp, 9
(defconstant +exc-overflow+ 4)          ; Ov, 12
(defconstant +exc-adel+ 5)              ; AdEL, 4: a misaligned load or fetch
(defconstant +exc-ades+ 6)              ; AdES, 5: a misaligned store
(defconstant +exc-trap+ 7)              ; Tr, 13 (MIPS II on)
(defconstant +exc-cpu+ 8)               ; CpU, 11: a coprocessor unusable
(defconstant +exc-interrupt+ 9)         ; Int, 0: taken by a model's interrupt check
(defconstant +exc-ibe+ 10)              ; IBE, 6: a bus error on a fetch (raised by a machine's bus, bus.lisp)
(defconstant +exc-dbe+ 11)              ; DBE, 7: a bus error on a load or store (the same)
;; the VR4300's (mmu4k.lisp, fpu4k.lisp): its TLB exceptions, a miss (the
;; refill vector) apart from an invalid entry (the general vector)
(defconstant +exc-mod+ 12)              ; Mod, 1: a store to a page whose D is clear
(defconstant +exc-tlbl+ 13)             ; TLBL, 2: a load or fetch, the entry invalid
(defconstant +exc-tlbs+ 14)             ; TLBS, 3: a store, the entry invalid
(defconstant +exc-tlbl-miss+ 15)        ; TLBL, 2: a load or fetch, no entry (refill)
(defconstant +exc-tlbs-miss+ 16)        ; TLBS, 3: a store, no entry (refill)
(defconstant +exc-fpe+ 17)              ; FPE, 15: a floating-point exception
;; not the CPU's: the kit refuses a thing that it does not describe (the
;; VR4300's gaps, vrdefs.lisp: mips-why gives the reason); no exception
;; vector takes it, it stays in mips-exc and the machine stops
(defconstant +exc-unsupported+ 18)

;;; ---- registers -------------------------------------------------------------------
;;;
;;; The files every model has, for core's reg and set-reg (docs/norm.md,
;;; topic 1): (reg gpr n) reads GPR n (its 64-bit slot), (set-reg gpr n v)
;;; writes it unless n is 0; isel reads (reg gpr n) as the operand (:reg n).
;;; The GPRs, HI and LO are XLEN bits wide in 64-bit slots; the R5900's
;;; upper GPR halves, HI1, LO1 and SA, its FPU (fpr, fcr31 with its
;;; condition C, facc) and VU0 (vf: lanes x y z w of vf r at 4r+0 .. 4r+3;
;;; vacc) are its own; cop2d and cop2c are coprocessor 2's (the GTE's or
;;; VU0's, as mfc2/cfc2 number them).

(defregs mips
  (gpr :count 32 :width (model-value :xlen) :storage 64 :zero 0 :role :gpr)
  (gprhi :count 32 :width 64)
  ;; the R5900's 128-bit GPR, gpr below gprhi (ee.lisp, GPRQ): one register to a plan (isel's JOIN-VIEW-FOLD). Its
  ;; parts make 128 bits in a 64-bit model only: isel reads it in no other (JOIN-VIEWS)
  (gprq :count 32 :width 128 :join (gpr gprhi))
  (hi :width (model-value :xlen) :storage 64)
  (lo :width (model-value :xlen) :storage 64)
  (hi1 :width 64) (lo1 :width 64) (sa :width 32)
  (cop0 :count 32 :width 32)
  (cop0w :count 32 :width 64)
  (fpd :count 32 :width 64)
  (fpr :count 32 :width 32)
  (fcr31 :width 32 :fields ((c 23)))
  (facc :width 32)
  (cop2d :count 32 :width 32)
  (cop2c :count 32 :width 32)
  (vf :count 128 :width 32)
  (vacc :count 4 :width 32)
  (rspvr :count 32 :width 128)
  (rspacch :width 128) (rspaccm :width 128) (rspaccl :width 128)
  (rspvco :width 16 :role :vector) (rspvcc :width 16 :role :vector) (rspvce :width 8 :role :vector)
  (rspdivin :width 16 :role :vector) (rspdivout :width 16 :role :vector) (rspdph :width 1 :storage 8 :role :vector))

;; The helpers below depend on the model: each reads it, through its
;; &environment, where it expands (a DEFINSN body, WITH-MIPS-MODEL)

;; the XLEN-bit register value: (wrap 32 ...) of a 32-bit model's, a 64-bit model's whole
(defmacro xgpr (n &environment env) `(wrap ,(env-xlen env) (reg gpr ,n)))

;; the register's value read as a signed XLEN-bit integer (slt, branches on sign)
(defmacro sgpr (n &environment env) `(sext ,(env-xlen env) (reg gpr ,n)))

;; V cut to XLEN bits
(defmacro xwrap (v &environment env) `(wrap ,(env-xlen env) ,v))

;; write V's low 32 bits as a 32-bit result: as it is in a 32-bit model,
;; sign-extended to 64 bits in a 64-bit model [MIPSIV] 1.4
(defmacro set-gpr32 (n v) `(set-reg-ext gpr ,n 32 ,v :sign))

;; write an XLEN-bit result (logical operations, which keep the width)
(defmacro set-gprx (n v &environment env) `(set-reg gpr ,n (wrap ,(env-xlen env) ,v)))

;; a value as an XLEN-bit register value: an address (pc + 8, link) or a
;; 32-bit word, sign-extended in a 64-bit model
(defmacro reg32 (v &environment env)
  (if (= (env-xlen env) 32) `(wrap 32 ,v) `(wrap 64 (sext 32 ,v))))


;;; ---- memory ------------------------------------------------------------------------
;;;
;;; docs/norm.md, topic 8: the model's byte order (MIPS-ORDER, model.lisp),
;;; 32-bit addresses; instructions use core's mem and set-mem. A machine
;;; with a memory map declares the memory again with its bus (bus.lisp). The
;;; bus is a model form: an LLE build's VR4300 reads and writes its data
;;; through its data cache (cache4k.lisp), whose lines then reach the bus.

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *mips-bus* nil "the prefix of the machine's bus functions (bus.lisp), or nil: the flat memory"))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun mips-bus-prefix (env)
    "the prefix of the functions core's MEM and SET-MEM call for the model
     in ENV, or nil"
    (if (and (eq (env-mips-model env) :vr4300) (not (build-has :hle)))
        'vr4300-cache
        *mips-bus*)))

;; the prefix of the functions core's MEM and SET-MEM call, or nil
(defmacro mips-mem-bus (&environment env) `',(mips-bus-prefix env))

(defmem mips :order (mips-order) :addr-width 32 :bus (mips-mem-bus))

;; the shift of the lanes of an access of BYTES bytes (1 or 2) at the
;; address A in the 32-bit word on the data lines, in the model's byte
;; order (big-endian: byte 0 is the most significant)
(defmacro lane-shift (bytes a &environment env)
  (let ((m (- 4 bytes)))
    (if (eq (env-mips-order env) :le)
        `(* 8 (logand ,a ,m))
        `(* 8 (- ,m (logand ,a ,m))))))

;; (set-mem-lanes n a v): the store of SB (N 8) or SH (N 16) of the
;; register value V at the address A. [MIPSIV] SB: "dataword <-
;; GPR[rt]63-8*bytesel..0 || 0^(8*bytesel); StoreMemory(uncached, BYTE,
;; dataword, pAddr, vAddr, DATA)": the CPU drives the register shifted to
;; A's byte lanes on the data lines, and the access length selects the
;; lanes that memory takes. A bus (bus.lisp; an LLE VR4300's data cache)
;; receives the data lines: (PREFIX-writeN A LINES), LINES the 32-bit word
;; (wrap 32 (ash V (lane-shift N/8 A))). Memory takes A's lanes of it; a
;; device that latches all 32 lines (the N64's RCP) takes the whole word.
;; Without a bus, the flat memory's N-bit write.
(defmacro set-mem-lanes (n a v &environment env)
  (let ((prefix (mips-bus-prefix env)))
    (if prefix
        (let ((g (gensym "A")))
          `(let ((,g (wrap 32 ,a)))
             (,(intern (format nil "~A-WRITE~D" (symbol-name prefix) n) (symbol-package prefix))
              ,g (wrap 32 (ash (wrap 32 ,v) (lane-shift ,(/ n 8) ,g))))))
        `(set-mem ,n ,a (wrap ,n ,v)))))

;; an N-bit access at address A for code outside an instruction (loaders,
;; tests), in the build's models' byte order, at a physical address
(defmacro mips-load (n a) `(with-isa (mips) (mem ,n ,a)))
(defmacro mips-store (n a v)
  (if (< n 32)
      `(with-isa (mips) (set-mem-lanes ,n ,a ,v))   ; a bus's narrow write takes the data lines
      `(with-isa (mips) (set-mem ,n ,a ,v))))

;; the effective address base + sign-extended offset [MIPSIV] 3.1: 32 bits,
;; or for a model that translates its addresses (the VR4300) the 64-bit
;; virtual address, which WITH-VADDR turns into a physical one
(defmacro vaddr (base offset &environment env)
  (if (static-value '(model-has :translate) env)
      `(wrap 64 (+ (reg gpr ,base) (sext 16 ,offset)))
      `(ea (+ (reg gpr ,base) (sext 16 ,offset)))))

;; (with-vaddr (a va access bytes [:aligned t] [:fault named]) body...):
;; BODY with A the address of the access of BYTES bytes (1 2 4 8) at the
;; virtual address VA, ACCESS :load or :store. A model that does not
;; translate (the R3000A, the R5900) raises an address error (BadVAddr) for
;; a VA not aligned to BYTES, unless :aligned says it is (the word of an
;; unaligned load), and A is VA. The VR4300 translates VA (mmu4k.lisp
;; VR4300-TRANSLATE: the alignment, the segment, the TLB; NAMED, by default
;; VA, is the address its exceptions report) and runs BODY only when that
;; raised nothing, A the physical address. Either way BODY writes nothing
;; when the access raises (docs/norm.md, topic 3).
(defmacro with-vaddr ((a va access bytes &key aligned (fault nil faultp)) &body body &environment env)
  (let ((body1 (if (cdr body) `(progn ,@body) (car body))))
    (cond ((static-value '(model-has :translate) env)
           (let ((v (gensym "VA")))
             `(let* ((,v ,va)
                     (,a (vr4300-translate cpu ,v ,(ecase access (:load 0) (:store 1)) ,bytes
                                           ,(if faultp fault v))))
                (when (= (mips-exc cpu) 0) ,body1))))
          ((or aligned (= bytes 1)) `(let ((,a ,va)) ,body1))
          (t `(let ((,a ,va))
                (if (/= (wrap ,(integer-length (1- bytes)) ,a) 0)
                    (raise :address-error :address ,a :access ,access)
                    ,body1))))))

;; the position, counted in bytes from the least significant, of the byte
;; at address A in the 2^K-byte word holding it as MEM reads that word: A's
;; low K bits in a little-endian model, their complement in a big-endian
;; one (lwl, lwr, ldl ... are written with it once for both orders). The
;; VR4300's reverse endian (SR.RE in user mode, an LLE build) mirrors it
;; (mips-re, cop0r4k.lisp).
(defmacro byte-lane (k a &environment env)
  (let ((mask (1- (ash 1 k))))
    (cond ((eq (env-mips-order env) :le) `(wrap ,k ,a))
          ((static-value '(model-has :translate) env)
           `(build-case (:hle (logxor (wrap ,k ,a) ,mask))
                        ;; LLE: reverse endian mirrors the lane (no game runs in user mode)
                        (t (logxor (wrap ,k ,a) ,mask (logand (mips-re cpu) ,mask)))))
          (t `(logxor (wrap ,k ,a) ,mask)))))

;;; ---- control flow ------------------------------------------------------------------
;;;
;;; docs/norm.md, topic 4: one branch delay slot (a taken branch writes nnpc
;;; and taken, core's branch-to; a branch-likely not taken skips its slot,
;;; nullify), the delay slot's address as a relative branch's base (pc-rel),
;;; the return address past the slot (link-address), and in a model with
;;; :load-delay the load in flight (set-reg-load, exec.lisp)

(defcontrol mips :pc (mips-pc cpu) :npc (mips-npc cpu) :nnpc (mips-nnpc cpu) :taken (mips-jmp cpu)
  :delay 1
  ;; A slot records either the condition or a constant marker. With a load
  ;; delay the taken bit is separate. A slot with a kind also keeps its target.
  :delay-state (:flag (mips-bd cpu) :taken-only (model-has :bd-taken) :taken (mips-bt cpu)
                :kind (mips-slotk cpu) :target (mips-slota cpu) :when (model-has :slot-target))
  :load-delay (:reg (mips-ldr cpu) :value (mips-ldv cpu) :copy (mips-lfv cpu) :when (model-has :load-delay))
  :addr-width 32 :insn-bytes 4 :rel-base (mips-rel-base)
  ;; what a step leaves for the next instruction (above): a delay slot (bd; bt, the R3000A's taken one), a load in
  ;; flight (ldr), the Allegrex's branch kind in a slot (slotk) and FPU compare hazard (fcch); 0 in a model
  ;; without them
  :carried ((mips-bd cpu) (mips-bt cpu) (mips-ldr cpu) (mips-slotk cpu) (mips-fcch cpu)))

;; the base of a relative target and of a link: the delay slot's address as
;; the branch's own plus 4 (:next), or with :rel-npc the next instruction's
;; address (:npc; vr4300.lisp)
(defmacro mips-rel-base (&environment env)
  (if (static-value '(model-has :rel-npc) env) :npc :next))

;;; The 64-bit pc of :pc64 (the VR4300). Its pc, npc and nnpc are 64-bit
;;; addresses, held as the 32-bit slots and the words pcx, npcx, nnpcx: the
;;; address is (sign_extend(slot) XOR (x << 32)), so x is 0 for a
;;; sign-extended 32-bit address. An LLE build describes them (exec.lisp
;;; keeps the x words in step with the slots, VR4300-PC-TARGET sets a
;;; branch's); an HLE build describes 32-bit addresses only (x stays 0, and
;;; a target that is not sign-extended is refused, vrdefs.lisp).

;; the 64-bit address of the slot value LO with its x word X
(defmacro vr-pc64 (lo x)
  `(build-case (:hle (wrap 64 (sext 32 ,lo)))
               ;; LLE: the 64-bit pc (no game runs from a 64-bit address)
               (t (wrap 64 (logxor (sext 32 ,lo) (ash ,x 32))))))

;; the x word of the 64-bit address V
(defmacro vr-x (v) (let ((g (gensym "V"))) `(let ((,g ,v)) (wrap 32 (ash (logxor ,g (wrap 64 (sext 32 ,g))) -32)))))

;; the x word of the address 4 past the slot value LO with x word X
(defmacro vr-seq-x (lo x) `(vr-x (wrap 64 (+ (vr-pc64 ,lo ,x) 4))))

;; a PC-relative branch's target: the delay slot's address plus offset * 4.
;; With :pc64 (the VR4300) the address is 64 bits, the next instruction's
;; 64-bit address (npc, :rel-npc) plus the offset (JUMP-TARGET)
(defmacro branch-target (offset &environment env)
  (if (static-value '(model-has :pc64) env)
      `(jump-target (wrap 64 (+ (vr-pc64 (mips-npc cpu) (mips-npcx cpu)) (sext 18 (ash ,offset 2)))))
      `(pc-rel (ash (sext 16 ,offset) 2))))

;; a jump's target V (a register's value, a branch's address): itself, or
;; with :pc64 its 32-bit pc slot value, its x word in nnpcx (vrdefs.lisp
;; VR4300-PC-TARGET), or with :jr-align its low two bits dropped
(defmacro jump-target (v &environment env)
  (cond ((static-value '(model-has :pc64) env) `(vr4300-pc-target cpu ,v))
        ((static-value '(model-has :jr-align) env) `(logandc2 ,v 3))
        (t v)))

;; J's and JAL's target: "PC <- PC(GPRLEN-1)..28 || instr_index || 0^2",
;; PC the delay slot's (PC-REL: the next instruction's with :rel-npc), all
;; 64 bits of it with :pc64
(defmacro j-target (index &environment env)
  (if (static-value '(model-has :pc64) env)
      `(jump-target (logior (logand (vr-pc64 (mips-npc cpu) (mips-npcx cpu)) #xFFFFFFFFF0000000) (ash ,index 2)))
      `(logior (logand (pc-rel 0) #xF0000000) (ash ,index 2))))

;; the return address a link writes: the address past the delay slot, as
;; an XLEN-bit register value; with :pc64 the 64-bit npc plus 4
(defmacro link-value (&environment env)
  (if (static-value '(model-has :pc64) env)
      `(build-case (:hle (reg32 (link-address)))
                   ;; LLE: the 64-bit pc
                   (t (wrap 64 (+ (vr-pc64 (mips-npc cpu) (mips-npcx cpu)) 4))))
      `(reg32 (link-address))))

;;; ---- exceptions ----------------------------------------------------------------
;;;
;;; docs/norm.md, topic 3: a body raises by kind (core's raise); the code is
;;; left in mips-exc for the run loop, an address error's address in
;;; BadVAddr (coprocessor 0 register 8) and a coprocessor-unusable's unit in
;;; Cause.CE (register 13, bits 29..28)

(defexceptions mips :place (mips-exc cpu)
  :record ((:address (aref (mips-cop0 cpu) 8) 32)
           (:unit (aref (mips-cop0 cpu) 13) 2 28))
  :kinds ((:illegal +exc-illegal+) (:syscall +exc-syscall+) (:breakpoint +exc-break+)
          (:overflow +exc-overflow+) (:trap +exc-trap+) (:cop-unusable +exc-cpu+)
          (:address-error (:fetch +exc-adel+) (:load +exc-adel+) (:store +exc-ades+))
          (:bus-error (:fetch +exc-ibe+) (:load +exc-dbe+) (:store +exc-dbe+))
          (:tlb-refill (:fetch +exc-tlbl-miss+) (:load +exc-tlbl-miss+) (:store +exc-tlbs-miss+))
          (:tlb-invalid (:fetch +exc-tlbl+) (:load +exc-tlbl+) (:store +exc-tlbs+))
          (:tlb-modified +exc-mod+) (:float +exc-fpe+) (:unsupported +exc-unsupported+)))
