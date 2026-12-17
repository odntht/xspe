;;;; n64.lisp - the N64's VR4300 recompiled: its code and RDRAM in the map, the step entry, the run loop.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The machine's part of the VR4300's recompiler (the MIPS glue is
;;;; mips.lisp, loaded before this). A block runs only from KSEG0 or KSEG1
;;;; code in RDRAM (an address whose physical one the CPU's mapping does not
;;;; change) and marks the 256-byte lines it read (sys.n64's *CODE-LINES*):
;;;; a write to one drops the blocks that may hold it before the next block
;;;; runs (REC-CODE-CHECK). The run loop (sys.n64's CPU-STEPS, redefined
;;;; here) steps the instructions no block holds, and one in a delay slot
;;;; when it starts there (bd), so Count is exact when an MFC0 reads it.
;;;; The blocks link (block.lisp's header): a block's normal end goes on into
;;;; the next within the run loop's budget, as REC-RUN-BLOCKS would run it,
;;;; since a normal end leaves what it asks before the next block: no
;;;; instruction to step (a device access leaves the block before it), no
;;;; delay slot, no exception and no interrupt to take (an interpreted
;;;; instruction that raises one leaves), RDRAM code (a linked block was made
;;;; at the loop's pc). A self-loop's block is never gone on into: the loop
;;;; runs it at once (REC-SELF-LOOP), and fills no cell at its pc.

(in-package :rec)

(defun rec-phys (pc)
  "the physical address of PC when it is KSEG0 or KSEG1 code in RDRAM, else
   #xFFFFFFFF. An unaligned PC is not code: its fetch raises an address
   error (the interpreter's), and no block starts there"
  (declare (type u64 pc))
  (let ((p (logand pc #x1FFFFFFF)))
    (if (and (>= pc #x80000000) (< pc #xC0000000) (< p sys.n64::*rdram-size*) (= (logand pc 3) 0))
        p
        #xFFFFFFFF)))

(defun rec-fetch (addr)
  "the instruction word at ADDR (a block's: KSEG0 or KSEG1 code in RDRAM); its page marked"
  (declare (type u64 addr))
  (let ((p (rec-phys addr)))
    (if (= p #xFFFFFFFF)
        0
        (progn (sys.n64::code-mark p)
               ;; a libultra function taken over inline: its block is the HLE's call (REC-STEP)
               (if (= (sys.n64.libultra:ultra-inline-site (wrap 32 addr)) 1)
                   sys.n64.libultra:+ultra-word+
                   (isa.mips::mips-bus-read32 p))))))

;; the word at an inline site ends its block: the HLE's call is its one instruction
(defun rec-ends-block-p (insn) (declare (type u32 insn)) (= insn sys.n64.libultra:+ultra-word+))

;;; A call's plan (src/rec/mips.lisp, REC-CALL-DECIDE): libultra's functions' :inline clauses
;;; (src/sys/n64/libultra.lisp, ULTRA-CALL-PLAN), on x86-64. The plan in host code, after the slot,
;;; the guest's registers in the state: each address a sign-extended 32-bit KSEG0 or KSEG1 one whose N
;;; bytes are in RDRAM, a move's destination not inside its source past its start (the guest's
;;; bcopy then copies backwards), else the call (nnpc 1: the jump taken). Then REP STOSB or REP MOVSB
;;; on the host's copy of RDRAM ([membase + physical], the guest's byte order), and the interpreter's
;;; entry with a word naming what was written (REC-STEP): the code lines in it, and the block left
;;; if there were any. The call's state otherwise: the link written (the JAL's), pc past the slot.
(defun rec-call-site-plan (target)
  (declare (type u32 target))
  (rec-host-case :x86-64 ((sys.n64.libultra:ultra-call-plan target)) :i386 (0)))

(declaim (type (simple-array u32 (8)) *rec-plan-fails*) (type u32 *rec-plan-nfails*))
(defparameter *rec-plan-fails* (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0)
  "the ends of a plan's jumps to the call (REC-EMIT-CALL-PLAN)")
(defparameter *rec-plan-nfails* 0)

(defun rec-plan-fail ()
  "the rel32 jump just emitted goes to the call"
  (setf (aref *rec-plan-fails* *rec-plan-nfails*) *rec-pos*)
  (setq *rec-plan-nfails* (+ *rec-plan-nfails* 1))
  nil)

(defun rec-plan-addr (g r n)
  "host register R = the physical address in guest GPR G (from the state), jumping to the call unless its
   N bytes are KSEG0/KSEG1 RDRAM"
  (declare (type u8 g r) (type u64 n))
  (rec-load-gpr r g)
  (rec-x86 (rec-form movsxd.r64.r/m32) 0 r 0 0)
  (rec-x86 (rec-form cmp.r/m64.r64) r 0 0 0)
  (rec-x86 (rec-form jne.rel32) 0 0 0 0)
  (rec-plan-fail)
  (rec-x86 (rec-form and.r/m32.imm32) 0 r 0 #xDFFFFFFF)
  (rec-x86 (rec-form sub.r/m32.imm32) 0 r 0 #x80000000)
  (rec-x86 (rec-form cmp.r/m32.imm32) 0 r 0 (- sys.n64::*rdram-size* n))
  (rec-x86 (rec-form ja.rel32) 0 0 0 0)
  (rec-plan-fail)
  nil)

(defun rec-emit-call-plan (plan n ra)
  (declare (type u64 plan n) (type u32 ra))
  (rec-host-case
    :x86-64
    ((let ((kind (ldb (byte 8 0) plan)) (dst (ldb (byte 8 8) plan)) (src (ldb (byte 8 16) plan)))
       (declare (type u8 kind dst src))
       (setq *rec-plan-nfails* 0)
       (rec-plan-addr dst 7 n)
       (when (= kind 2)
         (rec-plan-addr src 6 n)
         ;; the overlap a forward copy gets wrong (or the same address): dst - src below N
         (rec-mov 0 7)
         (rec-x86 (rec-form sub.r/m32.r32) 6 0 0 0)
         (rec-x86 (rec-form cmp.r/m32.imm32) 0 0 0 n)
         (rec-x86 (rec-form jb.rel32) 0 0 0 0)
         (rec-plan-fail)
         (rec-x86 (rec-form add.r/m64.r64) (rec-reg :membase) 6 0 0))
       (rec-x86 (rec-form add.r/m64.r64) (rec-reg :membase) 7 0 0)
       (rec-x86 (rec-form mov.r32.imm32) 0 1 0 n)
       (if (= kind 1)
           (progn (rec-x86 (rec-form mov.r32.imm32) 0 0 0 (ldb (byte 8 32) plan))
                  (setf (aref *rec-code* *rec-pos*) #xF3) (setq *rec-pos* (+ *rec-pos* 1))
                  (rec-x86 (rec-form stosb) 0 0 0 0))
           (progn (setf (aref *rec-code* *rec-pos*) #xF3) (setq *rec-pos* (+ *rec-pos* 1))
                  (rec-x86 (rec-form movsb) 0 0 0 0)))
       ;; what it wrote: the code lines (REC-STEP), the block left past the slot when it held code
       ;; This word describes the write. It is not the instruction at RA.
       (rec-emit-fallback ra *rec-insn-index* (logior #x0000000C (ash (logior #x80000 (ash dst 14) n) 6))
                          (entry-address rec-step))
       (rec-x86-ctx-imm (rec-form mov.r/m32.imm32) (rec-nnpc-off) 0)
       (rec-x86 (rec-form jmp.rel32) 0 0 0 0)
       (let ((done *rec-pos*))
         (declare (type u32 done))
         (dotimes (k *rec-plan-nfails*) (rec-patch-rel32 (aref *rec-plan-fails* k)))
         ;; the call
         (rec-x86-ctx-imm (rec-form mov.r/m32.imm32) (rec-nnpc-off) 1)
         (rec-patch-rel32 done))))
    :i386 (nil))
  nil)

;; a store through the map: none (mips.lisp, DEFINE-REC-RAM-WRITE: RDRAM holds code)
(define-rec-ram-write)

;;; A load from RDRAM. The machine's host map (src/sys/n64/rdram.lisp): a
;;; KSEG0 or KSEG1 address whose physical one is in RDRAM is at guest
;;; memory's host address + (address AND 1FFFFFFFh) (REC-X86-MEM's operand),
;;; its bytes in the guest's order (big-endian): ((va AND DFFFFFFFh) -
;;; 80000000h) below the RDRAM's size selects it. The block tests that the
;;; address is a sign-extended 32-bit one, aligned and in RDRAM, reads and
;;; swaps the bytes. The hosts differ in two places: x86-64 tests the
;;; address whole and reads a doubleword into one register; IA-32 has the
;;; address's low half and the base's guard from the plans
;;; (src/isel/mipsi386.lisp), tests the guard, and reads a doubleword as two
;;; words, the loaded bits' halves (:reg +LOADED-REG+) and (:reg
;;; +LOADED-HIGH-REG+).
(define-rec-ram-read :sext32 :align (:range #xDFFFFFFF #x80000000 sys.n64::*rdram-size*) :bswap)

;; a load's whole plans (mips.lisp, DEFINE-REC-PLAN-READ: the VR4300's auto pair's, where the host has no hand
;; pair): their physical address, KSEG0's or KSEG1's (src/isel/mipsx86.lisp's address map), in RDRAM
(define-rec-plan-read sys.n64::*rdram-size*)

;; the interpreter for one instruction, called from recompiled code: one
;; step at (mips-pc cpu) (pc, npc and nnpc made exact by the block); true
;; when the block must be left (an exception, the instruction went
;; elsewhere than the next one, it wrote translated code, or an interrupt
;; is to be taken: the run loop takes it before the next step).
(declaim (type u8 *rec-unrun* *rec-step-next*) (type u64 *rec-io-exits*))
(defparameter *rec-unrun* 0 "1: the block left before its last instruction (REC-STEP)")
(defparameter *rec-step-next* 0 "1: the run loop steps the next instruction (one a block left unrun)")
(defparameter *rec-io-exits* 0 "blocks left before a load or store not in RDRAM")
(declaim (type u64 *rec-ultra-inline*))
(defparameter *rec-ultra-inline* 0 "libultra HLE calls made inline, from a block")

(defun rec-io-p (insn cpu)
  "does INSN, a load or store, access anything but RDRAM through KSEG0 or
   KSEG1 (a device, the cartridge, a TLB-mapped address)? (1 from REC-VADDR:
   no access)"
  (declare (type u32 insn) (type isa.mips::mips cpu))
  (let ((v (rec-vaddr insn cpu)))
    (and (/= v 1)
         (or (/= v (wrap 64 (sext 32 v))) (= (rec-phys (wrap 32 v)) #xFFFFFFFF)))))

(defmacro rec-step-body (form)
  `(let ((pc (isa.mips::mips-pc cpu)))
     ;; a device access: the block leaves before it, so that the run loop
     ;; brings time, the RSP and the events up to it first and steps it
     (cond
       ;; an inline site's HLE (src/sys/n64/libultra.lisp): it returns to the caller, the block left; its charge
       ;; beyond this one instruction to the run loop (REC-RUN-BLOCKS). Declined, or the code no longer the
       ;; function's: the guest's own instruction, stepped
       ;; (the reference run of a Lisp, which runs no block, steps with no word: the site then)
       ((or (= insn sys.n64.libultra:+ultra-word+)
            (and (= insn 0) (= (sys.n64.libultra:ultra-inline-site (wrap 32 pc)) 1)))
        (let ((c (sys.n64.libultra:ultra-enter cpu)))
          (declare (type u32 c))
          (if (/= c 0)
              (progn (setq sys.n64.libultra:*ultra-extra* (+ sys.n64.libultra:*ultra-extra* (- c 1))
                           *rec-ultra-inline* (+ *rec-ultra-inline* 1))
                     t)
              (progn (isa.mips::vr4300-step cpu)
                     (or (/= (isa.mips::mips-exc cpu) 0) (/= (isa.mips::mips-pc cpu) (wrap 32 (+ pc 4)))
                         (/= sys.n64::*code-ndirty* 0) (/= sys.n64::*code-overflow* 0)
                         (isa.mips::vr4300-interrupt-p cpu))))))
       ;; after a call's plan wrote RDRAM (REC-EMIT-CALL-PLAN): its lines that hold code marked written, the
       ;; block left when there are any (the next instruction may be new)
       ((= (logand insn #xFFF8003F) (logior #x0000000C (ash #x80000 6)))
        (let* ((code (ldb (byte 20 6) insn)) (g (ldb (byte 5 14) code)) (n (ldb (byte 14 0) code))
               (p (logand (wrap 32 (aref (isa.mips::mips-gpr cpu) g)) #x1FFFFFFF)))
          (declare (type u32 code g n p))
          (loop for a of-type u32 from (logand p #xFFFFFF00) below (+ p n) by 256
                do (sys.n64::code-line-check a))
          (or (/= sys.n64::*code-ndirty* 0) (/= sys.n64::*code-overflow* 0))))
       ((rec-io-p insn cpu)
        (setq *rec-unrun* 1 *rec-io-exits* (+ *rec-io-exits* 1))
        t)
       (t
        ,form
        (or (/= (isa.mips::mips-exc cpu) 0) (/= (isa.mips::mips-pc cpu) (wrap 32 (+ pc 4)))
            ;; a store into translated code (the next instruction may be new), or
            ;; one that raised an interrupt the CPU takes before the next
            (/= sys.n64::*code-ndirty* 0) (/= sys.n64::*code-overflow* 0)
            (isa.mips::vr4300-interrupt-p cpu))))))

(define-entry rec-step "rec_step" (cpu insn)
  (declare (type isa.mips::mips cpu) (type u32 insn))
  (rec-step-body (isa.mips::vr4300-step cpu)))

(define-mips-rec-steps :vr4300 rec-step rec-step-body :pos nil :fetch t)

;; a block of VR4300 code: uint32_t (*)(mips *cpu, uint8_t *mem) -> the
;; instructions run. A Lisp runs no machine code: the reference interprets
;; the instructions the block was made from, with its exit rules.
(defhost host-code-run ((entry u32) (cpu isa.mips::mips)) u32
  (rec-reference-run entry cpu))

;; the blocks link (the header): the block at ENTRY and those its normal ends go on into, within LEFT
;; instructions (hosts.lisp)
(defun rec-links-p () t)
(defun rec-link-ways () 2)

(define-rec-reference-links isa.mips::mips (isa.mips::mips-pc cpu) (rec-step cpu 0) (= *rec-unrun* 1))

(defhost host-code-run-chain ((entry u32) (cpu isa.mips::mips) (left u32)) u32
  (rec-reference-links entry cpu left))

(defun rec-reference-run (entry cpu)
  (let* ((slot (rec-slot (isa.mips::mips-pc cpu))) (len (aref *rec-len* slot)) (n 0))
    (unless (= (aref *rec-entry* slot) entry)
      (error "no block at ~X has entry ~D" (isa.mips::mips-pc cpu) entry))
    (loop
      (when (>= n len) (return n))
      (setq n (+ n 1))
      (when (rec-step cpu 0) (return n)))))

;;; ---- the N64's run loop ------------------------------------------------------------------------

(declaim (type u8 *rec-enabled*))
(defparameter *rec-enabled* 1 "0: the machine interprets, as without src/rec")
(declaim (type u64 *rec-idle*))
(defparameter *rec-idle* 0 "instructions of self-loops run at once (REC-SELF-LOOP-P)")

;; the drop of the blocks of a written code line, from the machine's DEFINE-CODE-WATCH (block.lisp)
(define-rec-code-check :sys.n64 isa.mips::mips)

;; The self-loop: a branch or jump to its own address (B ., J to itself, or
;; a conditional branch with offset -1: a poll of a register, BEQ v0, r0, .)
;; whose delay slot is the canonical NOP (SLL r0, r0, 0, which writes r0:
;; nothing). Once it is taken, nothing in the loop changes what it reads (its
;; condition's registers; a link is the same value each time): each pair of
;; steps is the same until an interrupt. So the run loop runs an even number
;; of its instructions at once, as many as fit before the next thing the CPU
;; would see (N64-BUDGET): the same instructions, Count and events as
;; stepping them, in one step of the loop. A conditional one is stepped
;; once first (the branch and its slot), and runs at once only when it was
;; taken. A recognition of two words, named here (CLAUDE.md: a pattern only
;; where the description has no rule; [OPTN64] core/hle/unit.s finds
;; unconditional ones); what the words do is the description's, and the
;; branch is one the blocks hold (REC-BRANCH-KIND, its static target).
;; the recognition is mips.lisp's, any MIPS machine's (DEFINE-REC-SELF-LOOP), over RDRAM
(define-rec-self-loop sys.n64::*rdram-size*)

(defun rec-step-one (cpu)
  (declare (type isa.mips::mips cpu))
  (isa.mips::vr4300-step cpu)
  (sys.n64::n64-exception cpu)
  1)

;; sys.n64's CPU-STEPS (loop.lisp): a block at the pc when one may run there
;; and fits in the budget, else one step
(defun sys.n64::cpu-steps (cpu cpi)
  (declare (type isa.mips::mips cpu) (type u32 cpi))
  ;; the drop the RSP's thread wanted, before anything else (REC-ROOM-WANTED)
  (unless (= *rec-room-wanted* 0) (rec-room-wanted))
  (let ((pc (isa.mips::mips-pc cpu))
        ;; a libultra function taken over as a thunk (src/sys/n64/libultra.lisp), any when interpreting
        (h (sys.n64.libultra:ultra-step cpu *rec-enabled*)))
    (declare (type u32 h))
    (if (/= h 0)
      h
      (cond ((or (= *rec-enabled* 0) (/= (isa.mips::mips-bd cpu) 0) (= (rec-phys pc) #xFFFFFFFF)
                 (= *rec-step-next* 1))
             (setq *rec-step-next* 0)
             (rec-step-one cpu))
            ((/= (rec-self-loop pc) 0)
             (let ((b (sys.n64::n64-budget cpu cpi)))
               (cond ((< b 4) (rec-step-one cpu))
                     ((= (rec-self-loop pc) 1)
                      (let ((n (logand b #xFFFFFFFE))) (setq *rec-idle* (+ *rec-idle* n)) n))
                     (t
                      ;; the branch: taken, then its slot, then the rest at once
                      (rec-step-one cpu)
                      (if (or (= (isa.mips::mips-jmp cpu) 0) (/= (isa.mips::mips-pc cpu) (wrap 32 (+ pc 4))))
                          1
                          (progn
                            (rec-step-one cpu)
                            (if (/= (isa.mips::mips-pc cpu) pc)
                                2
                                (let ((n (logand (- b 2) #xFFFFFFFE)))
                                  (setq *rec-idle* (+ *rec-idle* n))
                                  (+ n 2)))))))))
            (t (rec-run-blocks cpu (sys.n64::n64-budget cpu cpi)))))))

;; The RSP's thread (src/sys/n64/rspthr.lisp, a run on host threads)
;; translates and runs blocks of its own (n64x86.lisp) while this thread runs
;; the VR4300's, in the same code region. A translation of either takes the
;; translation lock (N64-REC-LOOKUP here, the RSP's lookup there), and every
;; block is dropped only while the RSP's thread is out of its window:
;; REC-STOP-WORLD is RSP-SYNC, which waits for the window's end, and a block
;; the RSP's thread cannot fit drops nothing there: it asks this thread
;; (*REC-ROOM-WANTED*), which drops them at its next step (CPU-STEPS). In step
;; (--deterministic, a build without host threads) there is one thread and
;; RSP-SYNC does nothing.
(defun rec-stop-world () (sys.n64::rsp-sync) nil)
(defun rec-resume-world () nil)

(declaim (type u8 *rec-room-wanted*) (type u32 *rec-room-gen*))
(defparameter *rec-room-wanted* 0 "why the RSP's thread wanted every block dropped (rec-full-cause), 0: it did not")
(defparameter *rec-room-gen* 0 "the table's generation it found full")

(defun rec-room-wanted ()
  "the drop the RSP's thread wanted (above), on this thread: its window over first"
  (let ((cause *rec-room-wanted*) (gen *rec-room-gen*))
    (declare (type u8 cause) (type u32 gen))
    (setq *rec-room-wanted* 0)
    (rec-room gen cause))
  nil)

(defun n64-rec-lookup (pc)
  "the slot of the VR4300's block at PC, translated if need be under the
   translation lock; one that does not fit drops every block (rec-room,
   the RSP's thread out of its window) and is translated again"
  (declare (type u64 pc))
  (let ((slot (rec-slot pc)) (key (wrap 64 (+ pc 1))))
    (declare (type u32 slot) (type u64 key))
    (if (= (host-rec-tag *rec-tag* slot) key)
        slot
        (loop
          (rec-lock)
          (let* ((s (rec-slot pc))
                 (r (if (= (host-rec-tag *rec-tag* s) key) s (rec-translate-key pc pc 0)))
                 (gen *rec-gen*) (cause *rec-room-cause*))
            (declare (type u32 s r gen) (type u8 cause))
            (host-rec-unlock)
            (if (= r +rec-no-room+) (rec-room gen cause) (return r)))))))

;; Blocks one after the other, in one step of the run loop: as long as the
;; next block fits in what is left of BUDGET (nothing the CPU would see
;; happens before its end: N64-BUDGET) and the last one left nothing for
;; the loop to do: no exception, no interrupt to take, no instruction to
;; step (a device access, a delay slot, code outside RDRAM, a self-loop).
;; The RSP then runs after them all (as after one block, loop.lisp): what
;; the CPU sees of it comes through the devices, and each device access
;; first returns to the loop. A block's normal end goes on into the next
;; through its cell within the budget (the header), so a run here is
;; often many blocks; the loop's pc is never a self-loop's, so its fills
;; never name one.
(defun rec-run-blocks (cpu budget)
  "run blocks from the pc (above) -> the instructions run (one stepped
   when no block fits)"
  (declare (type isa.mips::mips cpu) (type u32 budget))
  (let ((total 0) (go t))
    (declare (type u32 total))
    (loop
      (unless go (return))
      (setq go nil)
      (rec-code-check)
      (let* ((pc (isa.mips::mips-pc cpu)) (slot (n64-rec-lookup pc)) (len (aref *rec-len* slot)))
        (rec-link-after pc slot len)
        (when (and (> len 0) (<= len (- budget total)))
          (let ((n (progn (setq *rec-entered* (+ *rec-entered* 1))
                          (host-code-run-chain (aref *rec-entry* slot) cpu (- budget total)))))
            (declare (type u32 n))
            (when (= *rec-unrun* 1)
              ;; it left before its last instruction, a device access
              (setq *rec-unrun* 0 n (- n 1) *rec-step-next* 1))
            (rec-count-chain len n (isa.mips::mips-pc cpu))
            ;; what inline HLE calls charged beyond their one instruction each
            (setq total (+ total n sys.n64.libultra:*ultra-extra*) sys.n64.libultra:*ultra-extra* 0)
            (if (/= (isa.mips::mips-exc cpu) 0)
                (sys.n64::n64-exception cpu)
                (let ((at (isa.mips::mips-pc cpu)))
                  (setq go (and (= *rec-step-next* 0) (= (isa.mips::mips-bd cpu) 0)
                                (/= (rec-phys at) #xFFFFFFFF) (= (rec-self-loop at) 0)
                                ;; a thunk site: the run loop's (CPU-STEPS)
                                (= (aref sys.n64.libultra::*ultra-at* (ash (logand at #x7FFFFF) -2)) 0)
                                (not (isa.mips::vr4300-interrupt-p cpu))))))))))
    (if (= total 0)
        (progn (setq *rec-step-next* 0) (rec-step-one cpu))
        total)))

(defun rec-summary ()
  "the recompiler's counts, after the run's summary"
  (rec-say-blocks) (rec-say-mips-code)
  (host-write-string ", device exits ") (host-write-udec *rec-io-exits*)
  (host-write-string "; ") (rec-say-chains)
  (host-write-string "), self-loops ") (host-write-udec *rec-idle*)
  (host-write-string ", stepped ") (host-write-udec (- sys.n64::*insns* (+ (rec-ran) *rec-idle*)))
  (host-newline)
  (host-write-string "libultra: sites ") (host-write-udec sys.n64.libultra:*ultra-sites*)
  (host-write-string ", HLE calls ") (host-write-udec sys.n64.libultra:*ultra-calls*)
  (host-write-string " (inline ") (host-write-udec *rec-ultra-inline*) (host-write-string ")")
  (host-newline)
  nil)
