;;;; ps1.lisp - the PS1's R3000A recompiled: its code and RAM in the map, the time a block takes, the run loop.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The machine's part of the R3000A's recompiler (the MIPS glue is
;;;; mips.lisp, loaded before this). A recompiled run is the interpreter's
;;;; run instruction for instruction, its time too (src/sys/ps1/sched.lisp):
;;;;
;;;;  - Code. A block runs from RAM's first 2 MiB through KUSEG (00000000h),
;;;;    KSEG0 (80000000h) or KSEG1 (A0000000h), never within a block's
;;;;    length of its end (REC-PHYS), and marks the 256-byte lines it read
;;;;    (sys.ps1's *CODE-LINES*): a write to one (any RAM-WRITE: the CPU, DMA,
;;;;    the HLE BIOS) drops the blocks that may hold it before the next block
;;;;    runs (REC-CODE-CHECK), and a store a block makes into one leaves it.
;;;;  - Loads. A load whose address is in RAM (any mirror and segment but
;;;;    KSEG2) reads it natively (REC-MEM-READ); the scratchpad and anything
;;;;    else go to the interpreter's way, which a device's access (a port,
;;;;    the ROM, the expansion regions, KSEG2) leaves the block before: the
;;;;    run loop brings time and the events up to it and steps it (REC-STEP).
;;;;  - The stack. The PS1's programs keep their stack in RAM (its ABI's sp,
;;;;    machine.cmake's XSPE_MACHINE_STACK_RAM): a load or store at a static
;;;;    offset from sp is one host access from the map's :stack-host (mips.lisp,
;;;;    "The direct guest stack"). The run loop gives blocks the RAM range sp is
;;;;    in (REC-SP-MODE), a store tells the code lines first
;;;;    (REC-STACK-STORE-CHECK), and a block that wrote sp otherwise than by an
;;;;    aligned ADDIU tests it before it goes on into another (REC-EMIT-LINK-GUARD).
;;;;  - Time. Each instruction costs what the interpreter's step charges: its
;;;;    fetch through the instruction cache (sys.ps1's FETCH-CYCLES, the
;;;;    cache's tags changed as the fetches go), its loads' wait (6 for RAM),
;;;;    the multiplier's and the GTE's waits. A block's native instructions
;;;;    are charged after they ran, in order, from the block's start
;;;;    (REC-ACCOUNT): before each instruction the interpreter runs inside
;;;;    the block, which then runs and is charged as a step is (so *NOW* is
;;;;    exact when the multiplier or the GTE reads it), and at the block's
;;;;    end. Nothing else reads the time or the cache inside a block: a
;;;;    device's access leaves it first.
;;;;  - Events and interrupts. A block runs only when the most its
;;;;    instructions but the last could cost (REC-WORST: 7 cycles a fetch, an
;;;;    uncached RAM word; 6 more a load; 45 more an instruction that waits
;;;;    for the multiplier or the GTE, which keep themselves busy 36 and 44
;;;;    cycles at the most, a divide and NCDT, timing3k.lisp) ends
;;;;    before the next event, so every event falls between two blocks as
;;;;    between the same two steps; when no interrupt is pending, no DMA
;;;;    burst runs (a CPU read would wait for it), the cache is not isolated
;;;;    (SR.IsC), no load is in flight (lfv is ldv, as the step leaves it but
;;;;    after a load to r0) and the pc is no delay slot. Inside,
;;;;    only an instruction the interpreter runs can make an interrupt
;;;;    pending (MTC0, RFE): the block leaves after it.
;;;;  - Links. A block's normal end goes on into the next block through its
;;;;    cell (block.lisp's header) when the next one's worst cost, all its
;;;;    instructions' (REC-CHAIN-COST), fits in what is left of the cycles
;;;;    before the next event, each block before it counted at its own worst
;;;;    (the run loop gives the run those cycles, less one: every instruction
;;;;    of a linked block starts before the event), and when the state is
;;;;    what REC-MAY-RUN-P asks: no load in flight (the block's last
;;;;    instruction may be a load) and the cache not isolated (an interpreted
;;;;    MTC0 may set SR.IsC), which the exit tests (REC-EMIT-LINK-GUARD); the
;;;;    rest a normal end leaves (no delay slot, no device access, no
;;;;    interrupt pending: an instruction that would leave the state otherwise
;;;;    leaves the block). The time of a run of several blocks is charged as a
;;;;    block's, in order, the blocks found by their cells (REC-ACCOUNT), and
;;;;    an interpreted instruction knows its place in the run (block.lisp's
;;;;    REC-STEP-POS-P).
;;;;
;;;; The run loop's step (sys.ps1's PS1-CPU-RUN, redefined here) runs one
;;;; block and those it links to, or one step when none may run.

(in-package :rec)

(defun rec-phys (pc)
  "the physical address of PC when a block may start there: aligned code in
   RAM's first 2 MiB through KUSEG, KSEG0 or KSEG1, a whole block's length
   (+rec-max-insns+ words) before its end, else #xFFFFFFFF"
  (declare (type u64 pc))
  (let ((seg (logand pc #xE0000000)) (p (logand pc #x1FFFFFFF)))
    (if (and (or (= seg 0) (= seg #x80000000) (= seg #xA0000000))
             (< p (- #x200000 (* 4 +rec-max-insns+))) (= (logand pc 3) 0))
        p
        #xFFFFFFFF)))

(defun rec-fetch (addr)
  "the instruction word at ADDR (a block's: RAM, REC-PHYS); its line marked"
  (declare (type u64 addr))
  (let ((p (logand addr #x1FFFFC)))
    (sys.ps1::code-mark p)
    (sys.ps1::ram-read32 p)))

;;; A load from RAM. The machine's map (src/sys/ps1/bus.lisp): an address
;;; below C0000000h whose physical one (AND 1FFFFFFFh) is below 800000h is
;;; RAM, mirrored every 2 MiB: guest memory's host address + (address AND
;;; 1FFFFFh) (REC-X86-MEM's operand), its bytes in the guest's order, which
;;; is the host's (little-endian). The read is zero-extended, as the value's
;;; plans take it (:reg +LOADED-REG+).
(define-rec-ram-read (:below #xC0000000) (:clear #x1F800000) :align (:mask #x1FFFFF))
;; A store through the map: none (mips.lisp, DEFINE-REC-RAM-WRITE: RAM holds code); a store through the stack
;; pointer is native, the direct stack's (below)
(define-rec-ram-write)

;;; ---- the direct stack (mips.lisp, "The direct guest stack") ------------------------------------------

;; the host address of the code lines (sys.ps1's *CODE-LINES*), which a block's store through sp reads; the
;; reference runs no machine code
(define-rec-lines-at :sys.ps1)

(defun rec-stack-store-check (off v)
  "before a store at OFF from H (V the register stored, kept): out to the interpreter's way (REC-OUT) when its
   address is in a code line (a block holds code of it: the interpreter's store drops them)"
  (declare (type (signed-byte 32) off) (type u8 v))
  (let ((k (rec-temp-avoiding v v)) (l (rec-temp-avoiding v v)))
    (declare (type u8 k l))
    (rec-emit-m (rec-form lea.r64.m) k (rec-reg :stack-host) (rec-no-index) 1 off 0 0)   ; k: its host address
    (rec-x86 (rec-form sub.r64.r/m64) k (rec-reg :membase) 0 0)                         ; its physical one
    (rec-x86 (rec-form shr.r/m64.imm8) 0 k 0 8)                                         ; its line
    (rec-x86 (rec-form mov.r64.imm64) 0 l 0 (host-rec-lines-at sys.ps1::*code-lines*))
    (rec-bytes-address 8)
    (rec-emit-m (rec-form cmp.r/m8.imm8) 0 l k 1 0 0 0)
    (rec-out (rec-form jne.rel32)))
  nil)

;; The run loop's side of the facts: blocks translated while *REC-SP-DIRECT* is 1 take sp to be in the RAM range
;; *REC-SP-BASE*, aligned. Before a run the pointer is tested; where it left the range, every block is dropped and
;; the range it is in now (or none: the generic way) given to the next ones, at most +REC-SP-MODES+ times, then
;; the generic way for good (as xps1emu does at once: a stack in the scratchpad)
(defconstant +rec-sp-modes+ 16)
(declaim (type u32 *rec-sp-switches*))
(defparameter *rec-sp-switches* 0 "times the run loop changed the RAM range blocks take sp to be in")

(defmacro rec-sp-range-of (sp base size)
  "BASE and SIZE set to the machine's RAM range (the build's :stack-ram) that holds SP aligned, left 0 for none"
  `(cond ,@(mapcar (lambda (r) `((rec-sp-in ,sp ,(car r) ,(cdr r)) (setq ,base ,(car r) ,size ,(cdr r))))
                   (getf (find-model 'build nil) :stack-ram))))

(defun rec-sp-in (sp base size)
  (declare (type u32 sp base size))
  (= (logand (wrap 32 (- sp base)) (logior (wrap 32 (lognot (- size 1))) (- (rec-sp-align) 1))) 0))

(defun rec-sp-mode (cpu)
  "before a run: the facts' range still holds sp, or the blocks are dropped and the range changed (above)"
  (declare (type isa.mips::mips cpu))
  (rec-stack-if
   (let ((sp (wrap 32 (aref (isa.mips::mips-gpr cpu) (rec-sp-reg)))))
     (declare (type u32 sp))
     (unless (and (= *rec-sp-direct* 1) (rec-sp-in sp *rec-sp-base* *rec-sp-size*))
       (let ((base 0) (size 0))
         (declare (type u32 base size))
         (rec-sp-range-of sp base size)
         (when (and (< *rec-sp-switches* +rec-sp-modes+)
                    (or (= *rec-sp-direct* 1) (/= size 0)))
           (setq *rec-sp-switches* (+ *rec-sp-switches* 1))
           (rec-reset)
           (if (= size 0)
               (setq *rec-sp-direct* 0)
               (setq *rec-sp-direct* 1 *rec-sp-base* base *rec-sp-size* size))
           (when (= *rec-sp-switches* +rec-sp-modes+) (setq *rec-sp-direct* 0))))))
   nil)
  nil)

;;; ---- time ----------------------------------------------------------------------------------------

(declaim (type u32 *rec-acc* *rec-acc-slot* *rec-acc-base* *rec-acc-end* *rec-acc-pc*) (type u64 *rec-acc-loads*))
(defparameter *rec-acc* 0 "the run's instructions charged so far (REC-ACCOUNT)")
(defparameter *rec-acc-slot* 0 "the slot of the block of the run the next of them is in")
(defparameter *rec-acc-base* 0 "the run's instructions before that block")
(defparameter *rec-acc-end* 0 "and to its end")
(defparameter *rec-acc-pc* 0 "its address")
(defparameter *rec-acc-loads* 0 "its loads with a native way (*REC-LOADS*)")

(defun rec-acc-block (slot base)
  "the run's block in SLOT starts after BASE of its instructions: REC-ACCOUNT's place set to it"
  (declare (type u32 slot base))
  (setq *rec-acc-slot* slot *rec-acc-base* base *rec-acc-end* (+ base (aref *rec-len* slot))
        *rec-acc-pc* (wrap 32 (- (aref *rec-tag* slot) 1)) *rec-acc-loads* (aref *rec-loads* slot))
  nil)

(defmacro define-ps1-slot-tables ()
  "a block's loads with a native way and its worst costs (REC-WORST), by its slot in the table"
  (let ((n (ash 1 (rec-slot-bits))))
    `(progn
       (declaim (type (simple-array u64 (,n)) *rec-loads*) (type (simple-array u32 (,n)) *rec-worst* *rec-worst-all*))
       (defparameter *rec-loads* (make-array ,n :element-type '(unsigned-byte 64) :initial-element 0)
         "the loads with a native way of the block in each slot (bit i: its i-th instruction)")
       (defparameter *rec-worst* (make-array ,n :element-type '(unsigned-byte 32) :initial-element 0)
         "the most cycles the instructions of the block in each slot but its last may take (REC-WORST)")
       (defparameter *rec-worst-all* (make-array ,n :element-type '(unsigned-byte 32) :initial-element 0)
         "the most cycles all its instructions may take, its share of a linked run's cycles (REC-CHAIN-COST)"))))

(define-ps1-slot-tables)

(defun rec-account (upto)
  "the run's instructions from *REC-ACC* to UPTO (not included) ran
   natively: each one's cycles on *NOW*, as the interpreter's step charges
   them (sys.ps1's PS1-CPU-CHARGE): its fetch through the cache, and a
   load's 6 (RAM's); with --cpi N, N. The blocks of the run, from its first
   (*REC-ACC-SLOT* at the run's start), one after the other through the
   cells their normal ends went on through, as the run loop last filled
   them (no fill comes in a run). The step's own record of the last one (its
   fetch's and its loads' cycles, its word) as the step leaves it"
  (declare (type u32 upto))
  (let ((f 0) (d 0) (a 0) (i 0) (n 0) (c 0))
    (declare (type u32 f d a i n c))
    (loop
      (when (>= *rec-acc* upto) (return))
      ;; past the block's end: the run went on into the block its cell names
      (loop
        (when (< *rec-acc* *rec-acc-end*) (return))
        (let ((to (aref *rec-cell-to* (aref *rec-cell* *rec-acc-slot*))))
          (declare (type u32 to))
          (when (= to 0)
            ;; a run goes on only through a cell the run loop filled: none here is a fault of the links, said
            ;; with where, and the run's time left as charged so far
            (host-write-string "rec: the run's time is charged up to instruction ") (host-write-udec *rec-acc*)
            (host-write-string " of ") (host-write-udec upto) (host-write-string ": it went past the block at ")
            (host-write-hex (wrap 32 (- (aref *rec-tag* *rec-acc-slot*) 1)) 8)
            (host-write-string " (") (host-write-udec (aref *rec-len* *rec-acc-slot*))
            (host-write-string " instructions), whose cell names no block") (host-newline)
            (setq *rec-acc* upto)
            (return-from rec-account nil))
          (rec-acc-block (- to 1) *rec-acc-end*)))
      (setq i (- *rec-acc* *rec-acc-base*) n (- *rec-acc-end* *rec-acc*)
            c (if (and (= i 0) (>= upto *rec-acc-end*) (= sys.ps1::*cpi* 0))
                  (sys.ps1::fetch-run-cycles *rec-acc-pc* (logand *rec-acc-pc* #x1FFFFFFF) n)
                  0))
      (if (/= c 0)
          ;; the whole block at once: each fetch costs C and changes no tag (SYS.PS1::FETCH-RUN-CYCLES), each load
          ;; 6 more; the last instruction's record as the one-by-one way leaves it
          (setq i (- n 1)
                a (wrap 32 (+ *rec-acc-pc* (* 4 i)))
                f c
                d (if (logbitp i *rec-acc-loads*) 6 0)
                sys.ps1::*now* (wrap 64 (+ sys.ps1::*now* (* c n) (* 6 (logcount *rec-acc-loads*))))
                *rec-acc* *rec-acc-end*)
          (progn
            (setq a (wrap 32 (+ *rec-acc-pc* (* 4 i)))
                  f (sys.ps1::fetch-cycles a (logand a #x1FFFFFFF))
                  d (if (logbitp i *rec-acc-loads*) 6 0))
            (setq sys.ps1::*now* (wrap 64 (+ sys.ps1::*now* (if (= sys.ps1::*cpi* 0) (+ f d) sys.ps1::*cpi*))))
            (setq *rec-acc* (+ *rec-acc* 1)))))
    (unless (= f 0)
      (setq sys.ps1::*fetch-cycles* f sys.ps1::*data-cycles* d
            sys.ps1::*fetch-word* (sys.ps1::ram-read32 (logand a #x1FFFFC)))))
  nil)

(defun rec-worst (pc len)
  "the most cycles the first LEN - 1 instructions of the block at PC may
   take (header): with --cpi N, N each"
  (declare (type u64 pc) (type u32 len))
  (let ((sum 0))
    (declare (type u32 sum))
    (dotimes (j (- len 1))
      (let* ((w (rec-fetch (wrap 32 (+ pc (* 4 j))))) (op (ash w -26)))
        (declare (type u32 w op))
        (setq sum (+ sum (if (= sys.ps1::*cpi* 0)
                             (+ 7
                                ;; a load (LB LH LWL LW LBU LHU LWR, LWC2)
                                (if (or (and (>= op #x20) (<= op #x26)) (= op #x32)) 6 0)
                                (if (or (= (isa.mips::r3k-reads-hilo w) 1) (= (isa.mips::r3k-waits-gte w) 1)) 45 0))
                             sys.ps1::*cpi*)))))
    sum))

;;; ---- the step entry ----------------------------------------------------------------------------------

;; the interpreter for one instruction, called from recompiled code: one
;; step at (mips-pc cpu) (pc, npc and nnpc made exact by the block), with
;; the run's native instructions before it (POS of the run's before it)
;; charged first and its own cycles after it (header); true when the block
;; must be left: an exception, the instruction went elsewhere than the next
;; one, it wrote translated code, or an interrupt is pending (the run loop
;; takes it before the next step). The block leaves before a device access.
(declaim (type u8 *rec-unrun* *rec-step-next*) (type u64 *rec-io-exits* *rec-worst-steps*))
(defparameter *rec-unrun* 0 "1: the block left before its last instruction (REC-STEP)")
(defparameter *rec-step-next* 0 "1: the run loop steps the next instruction (one a block left unrun)")
(defparameter *rec-io-exits* 0 "blocks left before a load or store of a device")
(defparameter *rec-worst-steps* 0 "steps run because a block's worst cost passed the next event")

(defun rec-io-p (insn cpu)
  "does INSN, a load or store, access anything but RAM and the scratchpad (a
   port, the ROM, an expansion region, KSEG2)? (1 from REC-VADDR: no access)"
  (declare (type u32 insn) (type isa.mips::mips cpu))
  (let ((v (rec-vaddr insn cpu)))
    (declare (type u64 v))
    (and (/= v 1)
         (let ((a (wrap 32 v)))
           (or (>= a #xC0000000)
               (let ((p (logand a #x1FFFFFFF)))
                 (not (or (< p #x800000) (and (>= p #x1F800000) (< p #x1F800400))))))))))

(defmacro rec-step-body (form)
  `(let ((pc (isa.mips::mips-pc cpu)))
     (declare (type u32 pc))
     (rec-account pos)
     (if (rec-io-p insn cpu)
         (progn (setq *rec-unrun* 1 *rec-io-exits* (+ *rec-io-exits* 1))
                t)
         (progn
           (setq sys.ps1::*fetch-cycles* 1 sys.ps1::*data-cycles* 0 sys.ps1::*fetch-word* 0)
           ,form
           (sys.ps1::ps1-cpu-charge cpu)
           (setq *rec-acc* (+ pos 1))
           (or (/= (isa.mips::mips-exc cpu) 0) (/= (isa.mips::mips-pc cpu) (wrap 32 (+ pc 4)))
               ;; a store into translated code (the next instruction may be new)
               (/= sys.ps1::*code-ndirty* 0) (/= sys.ps1::*code-overflow* 0)
               (isa.mips::r3000a-interrupt-pending-p cpu))))))

(define-entry rec-step "rec_step" (cpu insn pos)
  (declare (type isa.mips::mips cpu) (type u32 insn pos))
  (rec-step-body (isa.mips::r3000a-step cpu)))

(define-mips-rec-steps :r3000a rec-step rec-step-body :fetch t)

;; a block of R3000A code: uint32_t (*)(mips *cpu, uint8_t *mem, chain *c) ->
;; the instructions run, its own and those of the blocks its normal end went
;; on into (the header; hosts.lisp). A Lisp runs no machine code: the
;; reference interprets the instructions the blocks were made from, with
;; their exit rules.
(defun rec-links-p () t)
(defun rec-step-pos-p () t)

(defun rec-chain-cost (pc n)
  "the block's share of a run's cycles before the next event: the most its N instructions may take (header)"
  (declare (type u64 pc) (type u32 n))
  (rec-worst pc (+ n 1)))

(defun rec-link-guard-regs ()
  "the registers the guard below writes besides RAX (EAX): R8 on x86-64, caller-saved; EBX on IA-32, which cdecl's
   callee keeps, so a block that links saves it at its entry (emitx86.lisp, rec-choose-saved) even when its own
   instructions take fewer than four temporaries"
  (rec-host-case :x86-64 ((ash 1 8)) :i386 ((ash 1 3))))

(defun rec-emit-link-guard ()
  "before an exit goes on (emit.lisp, RCX and RDX kept, ECX and EDX on IA-32): back to the run loop unless no
   load is in flight (ldr 0, lfv as ldv) and SR.IsC is clear (header), the three tested at once in RAX, R8 a
   scratch (EAX and EBX on IA-32)"
  (rec-load-boundary cpu :emit t)
  (rec-host-case
    :x86-64 ((rec-x86-ctx (rec-form mov.r32.r/m32) 8 (+ (slot-offset isa.mips::mips isa.mips::cop0) (* 4 12))) ; r8d: SR
             (rec-x86 (rec-form and.r/m32.imm32) 0 8 0 #x10000)                           ; its IsC
             (rec-x86 (rec-form or.r64.r/m64) 0 8 0 0))
    :i386 ((rec-x86-ctx (rec-form mov.r32.r/m32) 3 (+ (slot-offset isa.mips::mips isa.mips::cop0) (* 4 12))) ; ebx: SR
           (rec-x86 (rec-form and.r/m32.imm32) 0 3 0 #x10000)
           (rec-x86 (rec-form or.r32.r/m32) 0 3 0 0)))
  (rec-stack-if
   (when (and (= *rec-sp-direct* 1) (= *rec-sp-known* 0))
     ;; a block that wrote sp otherwise than by an aligned ADDIU: sp in the facts' RAM range, aligned
     (rec-load-gpr 8 (rec-sp-reg))                                              ; r8d: sp
     (rec-x86 (rec-form sub.r/m32.imm32) 0 8 0 *rec-sp-base*)
     (rec-x86 (rec-form and.r/m32.imm32) 0 8 0
              (logior (wrap 32 (lognot (- *rec-sp-size* 1))) (- (rec-sp-align) 1)))
     (rec-x86 (rec-form or.r64.r/m64) 0 8 0 0)))
  (rec-x86 (rec-form jne.rel32) 0 0 0 0)
  *rec-pos*)

(define-rec-reference-links isa.mips::mips (isa.mips::mips-pc cpu)
  (rec-step cpu (rec-fetch (isa.mips::mips-pc cpu)) n) (= *rec-unrun* 1) (aref *rec-worst-all* slot))

(defhost host-code-run-chain ((entry u32) (cpu isa.mips::mips) (left u32)) u32
  (rec-reference-links entry cpu left))

;;; ---- the PS1's run loop ------------------------------------------------------------------------

(declaim (type u8 *rec-enabled*))
(defparameter *rec-enabled* 1 "0: the machine interprets, as without src/rec")

;; the drop of the blocks of a written code line, from the machine's DEFINE-CODE-WATCH (block.lisp)
(define-rec-code-check :sys.ps1 isa.mips::mips)

(defun rec-may-run-p (cpu)
  "may a block run at the pc (header)?"
  (declare (type isa.mips::mips cpu))
  (and (= *rec-enabled* 1) (= *rec-step-next* 0)
       (rec-boundary-clear-p isa.mips::mips cpu)
       ;; lfv is the step's copy of ldv: they differ only after a load to r0, which the next step evens
       (rec-load-boundary cpu)
       (/= (rec-phys (isa.mips::mips-pc cpu)) #xFFFFFFFF)
       (not (logbitp 16 (aref (isa.mips::mips-cop0 cpu) 12)))
       (<= sys.ps1::*dma-busy-until* sys.ps1::*now*)
       (not (isa.mips::r3000a-interrupt-pending-p cpu))))

(defun rec-run-block (cpu)
  "the block at the pc and those it links to, when its worst cost ends before
   the next event, else one step: their instructions charged and counted, an
   exception they left taken"
  (declare (type isa.mips::mips cpu))
  (rec-code-check)
  (rec-sp-mode cpu)
  (let* ((pc (isa.mips::mips-pc cpu)) (made *rec-blocks*) (slot (rec-lookup pc)) (len (aref *rec-len* slot)))
    (declare (type u32 pc slot len) (type u64 made))
    (unless (= made *rec-blocks*)
      ;; translated now: its loads and its worst costs
      (setf (aref *rec-loads* slot) *rec-load-mask*
            (aref *rec-worst* slot) (rec-worst pc len)
            (aref *rec-worst-all* slot) (rec-worst pc (+ len 1))))
    (rec-link-after pc slot (aref *rec-worst-all* slot))
    (cond
      ;; an instruction no block holds (JR, a branch with no plan) at the pc
      ((= len 0) (sys.ps1::ps1-cpu-step cpu))
      ((>= (+ sys.ps1::*now* (aref *rec-worst* slot)) sys.ps1::*next-event*)
       (setq *rec-worst-steps* (+ *rec-worst-steps* 1))
       (sys.ps1::ps1-cpu-step cpu))
      (t
       (setq *rec-acc* 0 *rec-entered* (+ *rec-entered* 1))
       (rec-acc-block slot 0)
       ;; the run's cycles: those before the next event less one (header), at least this block's worst, which its
       ;; normal end takes from them (it runs on the worst of all but its last instruction)
       (let* ((room (- sys.ps1::*next-event* sys.ps1::*now* 1))
              (left (min #xFFFFFFFF (max room (aref *rec-worst-all* slot))))
              (n (host-code-run-chain (aref *rec-entry* slot) cpu left)))
         (declare (type u64 room left) (type u32 n))
         (cond ((= *rec-unrun* 1)
                ;; it left before its last instruction, a device's access
                (setq *rec-unrun* 0 n (- n 1) *rec-step-next* 1))
               ((= *rec-prefix-exited* 1)
                ;; it left at an out-of-window / unaligned load's prefix
                (setq *rec-prefix-exited* 0 *rec-step-next* 1)))
         (rec-account n)
         (rec-count-chain len n (isa.mips::mips-pc cpu))
         (setq sys.ps1::*insns* (+ sys.ps1::*insns* n))
         (unless (= (isa.mips::mips-exc cpu) 0)
           (isa.mips::r3000a-take-exception cpu))))))
  nil)

;; sys.ps1's PS1-CPU-RUN (sched.lisp): a block when one may run, else one step
(defun sys.ps1::ps1-cpu-run (cpu)
  (declare (type isa.mips::mips cpu))
  (if (rec-may-run-p cpu)
      (rec-run-block cpu)
      (progn (setq *rec-step-next* 0)
             (rec-link-forget)
             (sys.ps1::ps1-cpu-step cpu))))

(defun rec-summary ()
  "the recompiler's counts, after the run's summary"
  (rec-say-blocks) (rec-say-mips-code)
  (host-write-string ", device exits ") (host-write-udec *rec-io-exits*)
  (host-write-string "; ") (rec-say-chains)
  (host-write-string "), stepped ") (host-write-udec (- sys.ps1::*insns* (rec-ran)))
  (host-write-string " (for an event ") (host-write-udec *rec-worst-steps*) (host-write-string ")")
  (rec-stack-if
   (progn (host-write-string "; through sp: loads ") (host-write-udec *rec-sp-loads*)
          (host-write-string ", stores ") (host-write-udec *rec-sp-stores*)
          (host-write-string " direct, ") (host-write-udec *rec-sp-generic*)
          (host-write-string " generic; sp ranges changed ") (host-write-udec *rec-sp-switches*)))
  (rec-syscall-summary)
  (host-newline)
  nil)
