;;;; a64.lisp - A64 host-neutral recompiler glue: emitters, state, step entries and run loops.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The host-neutral glue of the A64 guest (src/isa/a64, the models el0 and
;;;; a78c: a program at EL0 under Horizon), paired with its derived register
;;;; map (define-auto-regmap): its DEFINE-REC-GUEST (guest.lisp), its fetch,
;;;; step body and run loops; the rest of src/rec is guest-neutral
;;;; (docs/rec.md, "A64").
;;;;
;;;; The PowerPC's glue (ppc.lisp) is its model: one instruction set of
;;;; words, so blocks keyed by their address alone, translated by one host
;;;; thread at a time and run by several (Horizon's threads on host threads),
;;;; linked through their cells. What differs is memory: A64's is the wide
;;;; space (DEFMEM :space 39), which a block reads at [membase + address]
;;;; with the base of the wide space in membase (DEFINE-REC-WIDE-SPACE,
;;;; space.lisp; host-code-run-wide), each address masked to the space's bits
;;;; by its plan, as the interpreter masks it.
;;;;
;;;; (rec-run cpu stop max) is a drop-in for (a64-run cpu stop max)
;;;; (src/isa/a64/exec.lisp): run until pc = STOP, an exception is pending, or
;;;; MAX instructions ran -> the number run. Horizon's OS-RUN
;;;; (src/os/horizon/kernel/thread.lisp: a thread's code, up to an SVC, a
;;;; fault or a jump to 0) is redefined here to run it. An SVC (Horizon's,
;;;; or the nn hooks' trap) raises :syscall in its interpreter entry, which
;;;; leaves the block with the SVC counted and the pc on it, as a64-run
;;;; leaves it, so the kernel answers it between two runs.
;;;;
;;;; The a57 model (the Switch's lle: EL0 to EL3, the MMU, interrupts between
;;;; two instructions) is not translated: a build of it with this pair is
;;;; refused below; src/sys/nx/machine.cmake names no recompiler in lle.

(in-package :rec)

;; the guest's names (its state, decoder and interpreter) in REC
(eval-when (:compile-toplevel :load-toplevel :execute)
  (use-package :isa.a64 :rec)
  (when (isa.a64::a64-has :el3)
    (error "the A64 recompiler (src/rec/a64.lisp) runs EL0 code in the wide space (the models el0 and a78c); ~
            this build's model is ~(~A~), with exception levels, an MMU and interrupts it does not translate: ~
            -DXSPE_MACHINE_INTERP=ON interprets it"
           (isa-model 'isa.a64::a64))))

(define-rec-wide-space isa.a64::a64)

;;; ---- the emitters, from (rec-host-tilings 'a64 'a64) ----------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun a64-hook-p (insn)
    "no A64 instruction is a hook a run loop dispatches before a block: an SVC leaves its block by
     raising (the run returns with it pending)"
    (declare (ignore insn))
    nil)

  (defun a64-ends-block-p (insn)
    "does INSN change the flow of control: may it write the next pc (a branch), or does it always raise
     (SVC, BRK, HLT, UDF)? Ending blocks there only avoids translating code past them: an instruction
     that raises for some of its fields (an undefined shift, a system register EL0 has not) leaves its
     block at run time when it does, so it ends none, and the blocks of the code around it stay whole"
    (or (rec-names-npc-p insn 'a64) (rec-always-raises-p insn))))

(defmacro a64-step-body (fn)
  "Run one decoded EL0 instruction. Leave the block on a fault or a nonsequential next PC."
  ;; A64 has no delay slot. Keep the fall-through from step-begin and the
  ;; value committed by step-end in locals. State accessors can be calls
  ;; across compilation units, even for a single register move.
  (multiple-value-bind (pc exc bytes) (rec-step-facts 'a64)
    (let ((npc (rec-guest-place (getf (find-control 'a64) :npc) "npc (DEFCONTROL :npc)" 'a64)))
      `(let ((fallthrough (wrap 64 (+ ,pc ,bytes))))
         (setf ,npc fallthrough)
         (,fn cpu insn)
         (if (/= ,exc 0)
             t
             (let ((next ,npc))
               (setf ,pc next)
               (/= next fallthrough)))))))

;;; ---- the state and the step entry ----------------------------------------------------

(defun rec-fetch (addr)
  "the instruction word at ADDR, as a64-step fetches it (the wide space, the address masked)"
  (declare (type u64 addr))
  (with-isa (a64) (mem 32 addr)))

;; the interpreter for one instruction, called from recompiled code for a word no instruction
;; decodes: one step at (a64-pc cpu), which raises :illegal; true when the block must be left
(define-rec-step-entry a64 a64-step)

;; A64 as a guest of the recompiler (guest.lisp): its emitters from (rec-host-tilings 'a64 'a64), its block
;; ends, an interpreter entry per instruction (rec_step_<index>: a direct call the host predicts),
;; its translator and lookup, its blocks linked, and an exit after RET, BR or BLR whose cells name other blocks
;; going on through the table (its blocks are keyed by their address alone: the table probe, hosts.lisp)
(define-rec-guest :a64 :isa a64 :prefix rec :decode a64-decode :fetch rec-fetch
  :plans (rec-host-tilings 'a64 'a64) :ends-block-p a64-ends-block-p :hook-p a64-hook-p
  :step a64-step-body :step-default rec-step :chain t :probe t)

;; a block of A64 code: uint32_t (*)(a64 *cpu, uint8_t *wmem) -> the instructions run. A Lisp
;; runs no machine code: the reference interprets the guest instructions the block was made
;; from, with the block's exit rules (rec-reference-run), which is what the code must do
(defhost host-code-run-wide ((entry u32) (cpu a64)) u32
  (rec-reference-run entry cpu))

;; the block at ENTRY and those its normal exits link to, within LEFT instructions; the
;; reference follows the cells as the exits' code does
(defhost host-code-run-chain-wide ((entry u32) (cpu a64) (left u32)) u32
  (rec-reference-chain entry cpu left))

;;; ---- run loops ------------------------------------------------------------------------

;; the address-keyed run loops, their links and their reference (guest.lisp, DEFINE-REC-RUN-LOOPS): the
;; wide space's chain entry; Horizon never enters a block at 0, a thread's return (OS-RUN stops there), so a
;; run that stops at 0 may go on through links
(define-rec-run-loops :a64 :step a64-step :run-chain host-code-run-chain-wide :no-block-at (0))

;;; ---- Horizon's thread runs ------------------------------------------------------------

;; the kernel's OS-RUN (src/os/horizon/kernel/thread.lisp: a thread's A64 code up to an exception,
;; a jump to 0 or MAX instructions) runs blocks. Without the kernel (a build with the services
;; switch off) nothing would run them: the CPU would be interpreted while the run's first line says
;; recompiled, so that build is refused. Stale-code drops use *REC-STALE* and REC-DROP-STALE (block.lisp).
(defmacro define-os-run ()
  (let ((name (and (find-package :os.horizon.kernel) (find-symbol "OS-RUN" :os.horizon.kernel)))
        (gone (and (find-package :os.horizon.kernel) (find-symbol "OS-CODE-GONE" :os.horizon.kernel))))
    (unless name
      (error "the A64 recompiler runs Horizon's threads (OS-RUN of src/os/horizon/kernel/thread.lisp), and ~
              this build has no kernel (the services switch is off): -DXSPE_MACHINE_INTERP=ON interprets"))
    `(progn
       ;; a thread's run first drops the blocks of code that went: it holds no lock of the kernel here, as a
       ;; lookup that calls rec-room holds none
       (defun ,name (cpu max)
         (declare (type a64 cpu) (type u32 max))
         (when (/= *rec-stale* 0) (rec-drop-stale))
         (if (= *rec-enabled* 0)
             (a64-run cpu 0 max)
             (rec-run cpu 0 max)))
       ;; the kernel's OS-CODE-GONE (an SVC's or a service's, with the kernel's lock held): the drop waits for
       ;; the next run
       ,@(when gone
           `((defun ,gone (a size)
               (declare (type (unsigned-byte 64) a size) (ignorable a size))
               (rec-code-gone)
               nil))))))

(define-os-run)
