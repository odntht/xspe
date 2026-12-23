;;;; loop.lisp - the N64's run loop: the CPU's steps, Count, the RSP in step, the devices' events, interrupts.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; From [AETHER64] src/core/n64.c (n64_step, n64_run_frame), include/
;;;; aether64/n64.h (n64_advance) and src/core/scheduler.c
;;;; (sched_dispatch).
;;;;
;;;; A step: an interrupt the CPU can take is taken (vr4300-interrupt-p,
;;;; vr4300-take-interrupt: the MI's line is Cause.IP2, mi.lisp; Count's
;;;; match IP7), else instructions run (CPU-STEPS: one, vr4300-step, or a
;;;; recompiled block; an exception one leaves in mips-exc is taken,
;;;; vr4300-take-exception, and one that the description refuses,
;;;; +exc-unsupported+, stops the run); then *CPI* PClocks per instruction
;;;; pass: Count advances (vr4300-count), the RSP runs as many (sp.lisp),
;;;; and the
;;;; events due run (RUN-EVENTS), each with *NOW* at its own deadline, in
;;;; the order of their deadlines. The RDP runs when its list's end is
;;;; written (dp.lisp), from the CPU or the RSP.
;;;;
;;;; Not described (a gap): the VR4300's cycles per instruction (its
;;;; pipeline, cache misses, the multiplier's and FPU's latencies). Each
;;;; instruction takes *CPI* PClocks (--cpi, 1 by default), so time runs
;;;; at the instruction count, not the console's.
;;;;
;;;; LLE only: nothing.

(in-package :sys.n64)

;;; ---- the RSP on its own thread (rspthr.lisp): its unit's turns, and the CPU's side -------------------

;; src/core/sched's hooks for the RSP's unit (src/core/sched/hooks.lisp): a queued window is a turn
(build-case
 (:threads-host
  (defun sched:os-unit-ready-p (u) (declare (type u32 u)) (and (= u +rsp-unit+) (> *rsp-q-count* 0)))
  (defun sched:os-unit-begin (u)
    (declare (type u32 u))
    (when (= u +rsp-unit+)
      (setq *rsp-from* (aref *rsp-q-from* *rsp-q-head*)
            *rsp-quota* (aref *rsp-q-quota* *rsp-q-head*)))
    nil)
  (defun sched:os-unit-run (u max)
    (declare (type u32 u) (type u64 max) (ignore max))
    (if (= u +rsp-unit+)
        (let ((before *rsp-insns*))
          (declare (type u64 before))
          (rsp-run-cycles (wrap 32 *rsp-quota*))
          (- *rsp-insns* before))
        0))
  (defun sched:os-unit-end (u n)
    (declare (type u32 u) (type u64 n) (ignore n))
    (when (= u +rsp-unit+)
      (dotimes (l 6)
        (let ((op (aref *rsp-w-mi* l)))
          (unless (= op 0)
            (setf (aref *rsp-mi* l) op (aref *rsp-w-mi* l) 0)
            (setq *rsp-pending* 1))))
      (if (= *rsp-w-lines-full* 1)
          (setq *rsp-lines-full* 1 *rsp-w-lines-full* 0 *rsp-w-nlines* 0 *rsp-pending* 1)
          (when (> *rsp-w-nlines* 0)
            (setq *rsp-pending* 1)
            (if (= *rsp-lines-full* 0)
                (dotimes (k *rsp-w-nlines*)
                  (let ((line (aref *rsp-w-line* k)))
                    (declare (type u32 line))
                    (unless (and (> *rsp-nlines* 0) (= (aref *rsp-line* (- *rsp-nlines* 1)) line))
                      (if (< *rsp-nlines* +rsp-lines+)
                          (progn (setf (aref *rsp-line* *rsp-nlines*) line)
                                 (setq *rsp-nlines* (+ *rsp-nlines* 1)))
                          (setq *rsp-lines-full* 1)))))
                nil)
            (setq *rsp-w-nlines* 0)))
      (when (= *rsp-w-hle-take* 1)
        (setq *rsp-hle-take* 1 *rsp-w-hle-take* 0 *rsp-pending* 1))
      (setq *rsp-q-head* (logand (+ *rsp-q-head* 1) +rsp-lag-mask+)
            *rsp-q-count* (- *rsp-q-count* 1)
            *rsp-windows* (+ *rsp-windows* 1))
      (when (= *rsp-cpu-wait* 1)
        (sched:sched-lock-signal sched:thread-max)))
    nil))
 (t nil))

(defun rsp-drain-locked ()
  "under host-sched-lock: move finished RSP outputs into CPU-local buffers -> 1 if any"
  (if (= *rsp-pending* 0)
      0
      (progn
        (dotimes (l 6)
          (setf (aref *rsp-c-mi* l) (aref *rsp-mi* l)
                (aref *rsp-mi* l) 0))
        (setq *rsp-c-lines-full* *rsp-lines-full* *rsp-lines-full* 0
              *rsp-c-nlines* *rsp-nlines* *rsp-nlines* 0
              *rsp-c-hle-take* *rsp-hle-take* *rsp-hle-take* 0
              *rsp-pending* 0)
        (when (= *rsp-c-lines-full* 0)
          (dotimes (k *rsp-c-nlines*)
            (setf (aref *rsp-c-line* k) (aref *rsp-line* k))))
        1)))

(defun rsp-take ()
  "apply drained RSP outputs on the CPU's thread (unlocked)"
  (dotimes (l 6)
    (let ((op (aref *rsp-c-mi* l)))
      (unless (= op 0)
        (setf (aref *rsp-c-mi* l) 0)
        (if (= op 1) (mi-raise l) (mi-clear l)))))
  (if (= *rsp-c-lines-full* 1)
      (dotimes (k (ash *rdram-size* -8)) (code-write (ash k 8)))
      (dotimes (k *rsp-c-nlines*) (code-write (aref *rsp-c-line* k))))
  (setq *rsp-c-nlines* 0 *rsp-c-lines-full* 0)
  (when (= *rsp-c-hle-take* 1)
    (setq *rsp-c-hle-take* 0)
    (sched-in ev-sp-task 1))
  nil)

(defun rsp-wait ()
  "the CPU's thread: wait for all queued RSP windows to finish and apply what they left"
  (when (= *rsp-in-flight* 0) (return-from rsp-wait nil))
  (let ((has 0))
    (declare (type u8 has))
    (sched:sched-lock-enter sched:+sched-lc-unit-sync+)
    (when (> *rsp-q-count* 0)
      (setq *rsp-cpu-wait* 1)
      (loop while (> *rsp-q-count* 0) do (sched:sched-lock-wait sched:thread-max 0 sched:+sched-lc-unit-sync+))
      (setq *rsp-cpu-wait* 0))
    (setq has (rsp-drain-locked)
          *rsp-in-flight* 0)
    (sched:sched-lock-leave)
    (when (= has 1) (rsp-take)))
  nil)

(defun rsp-edge ()
  "the CPU's time reached an edge: drain any finished RSP outputs and enqueue the PClocks since
   the last edge (blocking only when the RSP lags +RSP-MAX-LAG+ windows behind)"
  (let ((from *rsp-given*) (has 0) (active 0))
    (declare (type u64 from) (type u8 has active))
    (setq *rsp-given* *now* *rsp-edge* (+ *now* +rsp-window+))
    (unless (or (= *now* from) (/= (logand *sp-status* sp-halt) 0) (build-case (:n64-gfx (= *rsp-hle* 1)) (t nil)))
      (setq active 1))
    (when (and (= active 0) (= *rsp-in-flight* 0))
      (return-from rsp-edge nil))
    (sched:sched-lock-enter sched:+sched-lc-unit-sync+)
    (when (and (= active 1) (>= *rsp-q-count* +rsp-max-lag+))
      (setq *rsp-cpu-wait* 1)
      (loop while (>= *rsp-q-count* +rsp-max-lag+) do (sched:sched-lock-wait sched:thread-max 0 sched:+sched-lc-unit-sync+))
      (setq *rsp-cpu-wait* 0))
    (setq has (rsp-drain-locked))
    (if (= active 1)
        (let ((quota (- *now* from))
              (prev (logand (+ *rsp-q-tail* +rsp-lag-mask+) +rsp-lag-mask+)))
          (declare (type u64 quota) (type u8 prev))
          ;; Coalesce into an already-queued (not yet running) tail window up to 65536 PClocks
          ;; so long RSP tasks run with fewer mutex/futex transitions without increasing first-window latency.
          (if (and (>= *rsp-q-count* 2)
                   (<= (+ (aref *rsp-q-quota* prev) quota) 65536))
              (setf (aref *rsp-q-quota* prev) (+ (aref *rsp-q-quota* prev) quota))
              (progn
                (setf (aref *rsp-q-from* *rsp-q-tail*) from
                      (aref *rsp-q-quota* *rsp-q-tail*) quota)
                (setq *rsp-q-tail* (logand (+ *rsp-q-tail* 1) +rsp-lag-mask+)
                      *rsp-q-count* (+ *rsp-q-count* 1))
                (when (= *rsp-q-count* 1)
                  (sched:sched-unit-wake +rsp-unit+))))
          (setq *rsp-in-flight* 1))
        (when (= *rsp-q-count* 0)
          (setq *rsp-in-flight* 0)))
    (sched:sched-lock-leave)
    (when (= has 1) (rsp-take)))
  nil)

(defun rsp-turn ()
  "the RSP's turn on the CPU's thread: it runs the PClocks since its last one, up to *NOW*. None when it has had them: an
   event runs with *NOW* at its deadline (RUN-EVENTS), which the CPU and the RSP may both have passed"
  (let ((from *rsp-given*))
    (declare (type u64 from))
    (when (> *now* from)
      (setq *rsp-given* *now* *rsp-edge* (+ *now* +rsp-window+))
      (when (= (logand *sp-status* sp-halt) 0)
        (setq *rsp-windows* (+ *rsp-windows* 1))
        (rsp-run-cycles (wrap 32 (- *now* from))))))
  nil)

(defun rsp-thread-start ()
  "at the boot: in a run on host threads without a GPU-paired RDP, start the RSP's host thread (parked until its
   first window). When the RDP draws through a GPU presenter (rdp-pair = 1), keep the RSP in step on the CPU thread
   so GPU submissions and scanout stay single-threaded without cross-core cache/futex overhead. Where there is no
   host thread for it, the RSP takes turns with the CPU (*RSP-TURNS*)."
  (setq *rsp-thread* (if (= *rsp-turns* 1) 2 0) *rsp-given* *now* *rsp-edge* (+ *now* +rsp-window+))
  (build-case
   (:threads-host
    (when (and (sched:sched-host-mode-p) (= (isa.rdp::rdp-pair *rdp*) 0))
      (setq sched:*sched-stop* sched:sched-stop-running)
      (sched:sched-lock-enter sched:+sched-lc-unit-sync+)
      (setq *rsp-thread* (cond ((= (aref sched:*unit-host* +rsp-unit+) 1) 1)
                               ((>= (sched::host-sched-start (sched::unit-who +rsp-unit+)) 0)
                                (setf (aref sched:*unit-host* +rsp-unit+) 1)
                                1)
                               (t 2)))
      (sched:sched-lock-leave)
      (when (= *rsp-thread* 2)
        (say 0 "n64: the host started no thread for the RSP: it takes turns with the CPU on the CPU's thread"))))
   (t nil))
  nil)

(defun run-event (slot)
  (declare (type u8 slot))
  (case slot
    (0 (vi-line-event))
    (1 (pi-dma-event))
    (2 (pi-io-event))
    (3 (si-dma-event))
    (4 (ai-buffer-event))
    ;; the HLE's task changes the SP's and MI's registers: the RSP's window first ends (rspthr.lisp)
    (t (rsp-sync) (rsp-hle-finish)))
  nil)

(defun n64-limits ()
  (when (or (and (/= *frame-limit* 0) (>= *frames* *frame-limit*))
            (and (/= *insn-limit* 0) (>= *insns* *insn-limit*)))
    (when (= *n64-stop* 0) (setq *n64-stop* 1)))
  nil)

(declaim (type u64 *trace-at* *trace-left*))
(defparameter *trace-at* 0)             ; --trace-at: the instruction count the trace starts at
(defparameter *trace-left* 0)           ; --trace: instructions still to print

(defun trace-line (cpu)
  "the instruction about to run: count, pc, its word (through vr4300-vtop), the pending exception"
  (let* ((pc (mips-pc cpu)) (p (vr4300-vtop cpu (wrap 64 (sext 32 pc)))))
    (say 0 "trace " (udec *insns*) " pc " (hex pc 8) " insn "
         (hex (if (< p #x100000000) (mips-bus-read32 (wrap 32 p)) 0) 8)
         " sr " (hex (aref (mips-cop0 cpu) 12) 8) " cause " (hex (aref (mips-cop0 cpu) 13) 8)
         " bad " (hex (aref (mips-cop0 cpu) 8) 8) " ra " (hex (wrap 32 (aref (mips-gpr cpu) 31)) 8)))
  (setq *trace-left* (- *trace-left* 1))
  nil)

(defun n64-exception (cpu)
  "take the exception the CPU's last instruction left in mips-exc, if any"
  (declare (type mips cpu))
  (when (/= (mips-exc cpu) 0)
    (vr4300-take-exception cpu)
    ;; a thing the CPU's description refuses (said, src/isa/mips/README.md): a fault
    (when (= (mips-exc cpu) +exc-unsupported+) (setq *n64-stop* 3)))
  nil)

(declaim (type u8 *cpu-counted* *cpu-rsp-one*))
(defparameter *cpu-counted* 0 "1 when CPU-INTERP-STEPS already ran VR4300-COUNT after an MTC0 Count")
(defparameter *cpu-rsp-one* 0 "1 when an in-step batch unhalted the RSP on its final instruction")

;; A program that waits: it reads a device's register until it changes, or only branches to itself. One turn of its loop is
;; run and proved to change nothing (core/waitturn.lisp), and the turns up to N64-BUDGET, before which nothing from outside
;; comes, are counted at once: the instructions (retired too, which Random follows) and their time passed, as if each had
;; run. What begins a turn: the bus, when a quiet register is asked again (*WAIT-HINT*), and a branch back to the pc of
;; two instructions before.
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun vr4300-expanded (body) (isa.mips::mips-expand-own body 'isa.mips::vr4300)))
(define-wait-insns vr4300-waits-p isa.mips::vr4300 :files (gpr hi lo) :decode isa.mips::vr4300-decode :expand vr4300-expanded
  :calls (vr4300-translate vr4300-pc-target vr4300-address-error vr4300-mode vr4300-wide-p))

(defun wait-word (cpu)
  "the word at the pc, read from RDRAM alone and without an exception; FFFFFFFFh, no instruction, for another place"
  (declare (type mips cpu))
  (let ((p (vr4300-vtop cpu (wrap 64 (sext 32 (mips-pc cpu))))))
    (declare (type (unsigned-byte 64) p))
    (if (and (< p #x00800000) (< p *rdram-size*)) (mips-bus-read32 (wrap 32 p)) #xFFFFFFFF)))

(defun wait-stop-p (cpu)
  "the turn is over after a step: an exception, taken here as every step's is, or a libultra function that is done in HLE"
  (declare (type mips cpu))
  (if (/= (mips-exc cpu) 0)
      (progn (n64-exception cpu) t)
      (sys.n64.libultra:ultra-site-pending-p cpu)))

(define-wait-turn vr4300-wait-turn (cpu mips) isa.mips::vr4300 :files (gpr hi lo)
  :slots ((mips-npc cpu) (mips-nnpc cpu) (mips-bd cpu) (mips-jmp cpu))
  :pc (mips-pc cpu) :fetch (wait-word cpu) :insns vr4300-waits-p :step (vr4300-step cpu) :stop (wait-stop-p cpu))

(declaim (type u8 *idle-skip*) (type u64 *idle-skips* *idle-insns*))
(defparameter *idle-skip* 1 "1: a waiting loop's turns up to the budget are counted at once (--no-idle-skip: 0)")
(defparameter *idle-skips* 0 "how often")
(defparameter *idle-insns* 0 "the instructions counted without running")

(defun wait-turns (cpu budget)
  "a turn of the loop at the pc, and those that it proves the same -> the instructions run or counted, 0 for none"
  (declare (type mips cpu) (type u32 budget))
  (let ((n (if (or (= *idle-skip* 0) (repeat-armed-p)) 0 (vr4300-wait-turn cpu budget))))
    (declare (type u32 n))
    (setq *wait-hint* 0)
    (when (and (> n 0) (> *wait-counted* 0))
      (setq *idle-skips* (wrap 64 (+ *idle-skips* 1)) *idle-insns* (wrap 64 (+ *idle-insns* *wait-counted*)))
      (setf (mips-retired cpu) (wrap 64 (+ (mips-retired cpu) *wait-counted*))))
    n))

(defun wait-hinted (cpu cpi)
  "WAIT-TURNS after the bus's hint. An RSP in windows does nothing to the CPU before the next edge, where N64-BUDGET ends; one
   that runs in step may raise its interrupt at any instruction: then none"
  (declare (type mips cpu) (type u32 cpi))
  (setq *wait-hint* 0)
  (if (and (or (rsp-windowed-p) (/= (logand *sp-status* sp-halt) 0)) (wait-worth-p))
      (wait-turns cpu (n64-budget cpu cpi))
      0))

;; While the RSP is at work in step with the CPU, a turn of a waiting loop is none to be counted: the RSP may raise its
;; interrupt at any instruction. But a CPU in a branch to itself, the canonical nop in its slot, sees only what the RSP does
;; to it: the RSP runs alone up to that (RSP-IDLE-ADVANCE). Two turns in a row at the same pc show that the loop is one.
(declaim (type u8 *rsp-idle-phase*) (type u32 *rsp-idle-pc* *rsp-idle-word*) (type u64 *rsp-idle-skips* *rsp-idle-insns*))
(defparameter *rsp-idle-pc* 1 "branch pc of a candidate/confirmed CPU idle loop while the RSP runs in step (1: none)")
(defparameter *rsp-idle-word* 0 "branch instruction word at *RSP-IDLE-PC* observed when phase 3 began")
(defparameter *rsp-idle-phase* 0 "0 none, 1 first branch, 2 first turn done, 3 second branch, 4 confirmed idle")
(defparameter *rsp-idle-skips* 0 "idle batches fast-forwarded while the RSP ran alone in step")
(defparameter *rsp-idle-insns* 0 "CPU idle instructions counted without running while the RSP ran alone in step")

(defun rsp-idle-reset ()
  (setq *rsp-idle-pc* 1 *rsp-idle-word* 0 *rsp-idle-phase* 0)
  nil)

(defun idle-delay-nop-p (cpu va)
  "1 when the word at the CPU's virtual address VA is the canonical nop (0), read from RDRAM without an
   exception or a device's read; else 0"
  (declare (type mips cpu) (type u32 va))
  (let ((p (vr4300-vtop cpu (wrap 64 (sext 32 va)))))
    (declare (type (unsigned-byte 64) p))
    (if (and (< p #x00800000) (= (mips-bus-read32 (wrap 32 p)) 0)) 1 0)))

(defun rsp-idle-track (cpu pc0 jmp0)
  "track two consecutive idle-loop turns across 1-step in-step RSP turns -> sets *RSP-IDLE-PHASE* to 4 once confirmed"
  (declare (type mips cpu) (type u32 pc0) (type u8 jmp0))
  (let ((pc1 (mips-pc cpu)) (jmp1 (mips-jmp cpu)) (next0 (wrap 32 (+ pc0 4))))
    (declare (type u32 pc1 next0) (type u8 jmp1))
    (cond
      ((and (= *rsp-idle-phase* 0) (= jmp0 0) (= jmp1 1) (= pc1 next0) (= (mips-nnpc cpu) pc0)
            (< (vr4300-vtop cpu (wrap 64 (sext 32 pc0))) #x00800000)
            (= (idle-delay-nop-p cpu next0) 1))
       (setq *rsp-idle-pc* pc0 *rsp-idle-phase* 1))
      ((and (= *rsp-idle-phase* 1) (= pc0 (wrap 32 (+ *rsp-idle-pc* 4))) (= pc1 *rsp-idle-pc*) (= jmp1 0))
       (setq *rsp-idle-phase* 2))
      ((and (= *rsp-idle-phase* 2) (= pc0 *rsp-idle-pc*) (= jmp0 0) (= jmp1 1) (= pc1 next0)
            (= (mips-nnpc cpu) pc0) (= (idle-delay-nop-p cpu next0) 1))
       (let ((p0 (vr4300-vtop cpu (wrap 64 (sext 32 pc0)))))
         (declare (type u64 p0))
         (if (< p0 #x00800000)
             (setq *rsp-idle-word* (mips-bus-read32 (wrap 32 p0)) *rsp-idle-phase* 3)
             (rsp-idle-reset))))
      ((and (= *rsp-idle-phase* 3) (= pc0 (wrap 32 (+ *rsp-idle-pc* 4))) (= pc1 *rsp-idle-pc*) (= jmp1 0))
       (setq *rsp-idle-phase* 4))
      (t (rsp-idle-reset))))
  nil)

(defun cpu-interp-steps (cpu cpi)
  "batched interpreter: step up to (N64-BUDGET cpu CPI) instructions, keeping mips-cycles exact for
   MFC0 Count and stopping on any exception, MTC0 Count, COP0/interrupt/event/SP change, or libultra site,
   and where a loop may only wait (*WAIT-HINT*)"
  (declare (type mips cpu) (type u32 cpi))
  (let* ((limit (n64-budget cpu cpi))
         (cop0 (mips-cop0 cpu))
         (sr (aref cop0 12))
         (cause (aref cop0 13))
         (cmp (aref cop0 11))
         (start-cyc (mips-cycles cpu))
         (cur-cyc start-cyc)
         (ev *next-event*)
         (spst *sp-status*)
         (rsp-step-mode (and (not (rsp-windowed-p)) (= (logand spst sp-halt) 0)
                             (build-case (:n64-gfx (/= *rsp-hle* 1)) (t t))))
         (ran 0)
         ;; the pcs the last two steps began at (1: none, no pc is odd)
         (pc-before 1)
         (pc-this 1))
    (declare (type u32 limit sr cause cmp spst ran pc-before pc-this) (type u64 start-cyc cur-cyc ev))
    ;; When the RSP runs in step on the CPU's thread and is active, keep 1-step granularity
    ;; until two consecutive idle turns confirm the CPU is in a branch-to-self + nop loop.
    (if rsp-step-mode
        (setq limit 1)
        (rsp-idle-reset))
    (loop
      (let ((jmp0 (mips-jmp cpu)))
        (declare (type u8 jmp0))
        (setq pc-before pc-this pc-this (mips-pc cpu))
        (vr4300-step cpu)
        (setq ran (+ ran 1))
        (when (/= (mips-exc cpu) 0)
          (rsp-idle-reset)
          (n64-exception cpu)
          (setf (mips-cycles cpu) start-cyc)
          (return ran))
        ;; MTC0 Count overwrote mips-cycles: apply this instruction's count advance directly
        ;; so n64-run does not add the preceding batch's cycles onto the newly written Count.
        (when (/= (mips-cycles cpu) cur-cyc)
          (rsp-idle-reset)
          (vr4300-count cpu cpi)
          (setq *cpu-counted* 1)
          (return ran))
        (setq cur-cyc (wrap 64 (+ cur-cyc cpi)))
        (setf (mips-cycles cpu) cur-cyc)
        (let ((changed (or (/= (aref cop0 12) sr)
                           (/= (aref cop0 13) cause)
                           (/= (aref cop0 11) cmp)
                           (/= *next-event* ev)
                           (/= *sp-status* spst)
                           (sys.n64.libultra:ultra-site-pending-p cpu))))
          (when (or (>= ran limit) changed (= *wait-hint* 1))
            (if (and rsp-step-mode (not changed) (= *idle-skip* 1) (= *trace-left* 0))
                (rsp-idle-track cpu pc-this jmp0)
                (rsp-idle-reset))
            (when (and (not (rsp-windowed-p)) (> ran 1) (/= *sp-status* spst)
                       (= (logand *sp-status* sp-halt) 0))
              (setq *cpu-rsp-one* 1))
            (setf (mips-cycles cpu) start-cyc)
            (return ran))))
      ;; a branch back to where the step before began: a loop of two instructions
      (when (and (= *idle-skip* 1) (= (mips-pc cpu) pc-before))
        (setf (mips-cycles cpu) start-cyc)
        (setq *wait-hint* 1)
        (return ran)))))

(defun rsp-idle-advance (cpu cpi)
  "when the CPU is confirmed in an idle loop while the RSP runs in step, advance the RSP alone up to
   the current budget or its first CPU-observable event (halt, MI change, RDRAM DMA, HLE take) and
   credit the exact matching CPU instructions -> 1 if handled, 0 to fall back to a normal step"
  (declare (type mips cpu) (type u32 cpi))
  (unless (and (= *rsp-idle-phase* 4) (= *idle-skip* 1) (= *trace-left* 0)
               (not (rsp-windowed-p)) (= (logand *sp-status* sp-halt) 0)
               (build-case (:n64-gfx (/= *rsp-hle* 1)) (t t))
               (= (mips-pc cpu) *rsp-idle-pc*) (= (mips-jmp cpu) 0)
               (not (sys.n64.libultra:ultra-site-pending-p cpu))
               (= (idle-delay-nop-p cpu (wrap 32 (+ *rsp-idle-pc* 4))) 1))
    (return-from rsp-idle-advance 0))
  (let* ((p0 (vr4300-vtop cpu (wrap 64 (sext 32 *rsp-idle-pc*))))
         (k (logand (n64-budget cpu cpi) (lognot 1))))
    (declare (type u64 p0) (type u32 k))
    (when (or (>= p0 #x00800000) (< k 2))
      (return-from rsp-idle-advance 0))
    (let ((w0 (mips-bus-read32 (wrap 32 p0))))
      (declare (type u32 w0))
      (when (/= w0 *rsp-idle-word*)
        (rsp-idle-reset)
        (return-from rsp-idle-advance 0))
      ;; Keep (+ b0 (* 2 k cpi)) / 3 within u32 for large synthetic CPIs (e.g. cpi = 997).
      (let* ((b0 *rsp-budget*)
             (den (* (the u64 2) cpi))
             (max-k (floor #x7FFFFFFE (max 1 den))))
        (declare (type u64 b0 den max-k))
        (when (> k max-k) (setq k (logand (wrap 32 max-k) (lognot 1))))
        (when (< k 2) (return-from rsp-idle-advance 0))
        (let* ((max-rcp (wrap 32 (floor (+ b0 (* den k)) 3)))
               (r (rsp-run-until-obs max-rcp (wrap 32 b0) cpi)))
          (declare (type u32 max-rcp r))
          (if (= *rsp-idle-stopped* 0)
              (progn
                (setq *rsp-budget* (wrap 32 (- (+ b0 (* den k)) (* (the u64 3) r)))
                      *idle-skips* (wrap 64 (+ *idle-skips* 1))
                      *idle-insns* (wrap 64 (+ *idle-insns* k))
                      *rsp-idle-skips* (wrap 64 (+ *rsp-idle-skips* 1))
                      *rsp-idle-insns* (wrap 64 (+ *rsp-idle-insns* k)))
                (setf (mips-retired cpu) (wrap 64 (+ (mips-retired cpu) k)))
                (vr4300-count cpu (* k cpi))
                (setq *now* (+ *now* (* (the u64 k) cpi))
                      *insns* (+ *insns* k))
                1)
              (let* ((need (- (* (the u64 3) r) b0))
                     (n (wrap 32 (floor (+ need (- den 1)) den)))
                     (skip (logand n (lognot 1))))
                (declare (type u64 need) (type u32 n skip))
                (if (or (/= (logand *sp-status* sp-halt) 0)
                        (build-case (:n64-gfx (= *rsp-hle* 1)) (t nil)))
                    (setq *rsp-budget* 0)
                    (let ((rem (- (+ b0 (* den n)) (* (the u64 3) r))))
                      (declare (type u64 rem))
                      (setq *rsp-budget* (wrap 32 rem))
                      ;; When cpi >= 2 and the RSP did not halt, finish any remaining RCP cycles of CPU step n.
                      (when (>= *rsp-budget* 3)
                        (let ((t0 *now*))
                          (declare (type u64 t0))
                          (setq *now* (+ t0 (* (the u64 (- n 1)) cpi)))
                          (rsp-run-cycles 0)
                          (setq *now* t0)))))
                (when (> skip 0)
                  (setq *idle-skips* (wrap 64 (+ *idle-skips* 1))
                        *idle-insns* (wrap 64 (+ *idle-insns* skip))
                        *rsp-idle-skips* (wrap 64 (+ *rsp-idle-skips* 1))
                        *rsp-idle-insns* (wrap 64 (+ *rsp-idle-insns* skip)))
                  (setf (mips-retired cpu) (wrap 64 (+ (mips-retired cpu) skip))))
                (when (= (logand n 1) 1)
                  ;; Odd step n executed the idle branch right before rsp-advance triggered the observable event.
                  ;; Preserve w0 across that step in case an RSP DMA overwrote p0 during the same step's rsp-advance.
                  (let ((cyc-save (mips-cycles cpu)) (w-now (mips-bus-read32 (wrap 32 p0))))
                    (declare (type u64 cyc-save) (type u32 w-now))
                    (setf (mips-cycles cpu) (wrap 64 (+ cyc-save (* (the u64 skip) cpi))))
                    (when (/= w-now w0) (mem-write 32 (wrap 32 p0) w0))
                    (vr4300-step cpu)
                    (when (/= (mips-exc cpu) 0) (n64-exception cpu))
                    (when (/= w-now w0) (mem-write 32 (wrap 32 p0) w-now))
                    (setf (mips-cycles cpu) cyc-save)))
                (vr4300-count cpu (* n cpi))
                (setq *now* (+ *now* (* (the u64 n) cpi))
                      *insns* (+ *insns* n))
                (rsp-idle-reset)
                1)))))))

(defun interp-steps (cpu cpi)
  "the interpreter's next instructions, or the turns of a loop that only waits: the one way for a build that interprets and
   for a run of a recompiled one that does (--interp)"
  (declare (type mips cpu) (type u32 cpi))
  (let ((n (if (= *wait-hint* 1) (wait-hinted cpu cpi) 0)))
    (declare (type u32 n))
    (if (/= n 0) (progn (rsp-idle-reset) n) (cpu-interp-steps cpu cpi))))

;; The instructions at the pc: at most (N64-BUDGET cpu CPI) of them, each
;; exception taken -> how many ran. The interpreter batches via CPU-INTERP-STEPS;
;; the recompiler (src/rec/n64.lisp, loaded after this) redefines it to run blocks.
(declaim (notinline cpu-steps))
(defun cpu-steps (cpu cpi)
  (declare (type mips cpu) (type u32 cpi))
  ;; a libultra function's HLE at its site (src/sys/n64/libultra.lisp), else a batched run
  (let ((h (sys.n64.libultra:ultra-step cpu 0)))
    (declare (type u32 h))
    (if (/= h 0)
        (progn (rsp-idle-reset) h)
        (interp-steps cpu cpi))))

(defun n64-budget (cpu cpi)
  "the instructions the CPU may run before something it would see happens:
   the next event, Count's match with Compare (IP7), the limits, a trace"
  (declare (type mips cpu) (type u32 cpi))
  (let* ((cycles (if (> *next-event* *now*) (- *next-event* *now*) 1))
         (n (if (= cpi 1) cycles (ceiling cycles cpi)))
         ;; Count is half the PClocks (vr4300-count): the cycles to its match
         (old (wrap 32 (ash (mips-cycles cpu) -1)))
         (to (wrap 32 (- (aref (mips-cop0 cpu) 11) old))))
    (declare (type u64 cycles n) (type u32 old to))
    (when (/= to 0)
      (let ((c (- (* 2 to) (logand (mips-cycles cpu) 1))))
        (declare (type u64 c))
        (setq n (min n (max 1 (if (= cpi 1) c (ceiling c cpi)))))))
    (when (/= *insn-limit* 0)
      (setq n (min n (if (> *insn-limit* *insns*) (- *insn-limit* *insns*) 1))))
    (when (/= *trace-left* 0) (setq n 1))
    ;; the RSP in windows: only clamp to the next edge when the RSP is active or has in-flight work
    (when (and (rsp-windowed-p)
               (or (= *rsp-in-flight* 1) (= (logand *sp-status* sp-halt) 0)))
      (let ((c (if (> *rsp-edge* *now*) (- *rsp-edge* *now*) 1)))
        (declare (type u64 c))
        (setq n (min n (if (= cpi 1) c (ceiling c cpi))))))
    (max 1 (min n #xFFFF))))

(defun n64-run ()
  "run the machine until a limit (*FRAME-LIMIT*, *INSN-LIMIT*): *N64-STOP* then says why"
  (let ((cpu *cpu*) (cpi *cpi*))
    (declare (type u32 cpi))
    (rsp-idle-reset)
    (loop
      (when (/= *n64-stop* 0) (return))
      (when (and (/= *trace-left* 0) (>= *insns* *trace-at*)) (trace-line cpu))
      (if (vr4300-interrupt-p cpu)
          (progn
            (rsp-idle-reset)
            (vr4300-take-interrupt cpu)
            (vr4300-count cpu cpi)
            (unless (rsp-windowed-p) (rsp-advance cpi))
            (setq *now* (+ *now* cpi) *insns* (+ *insns* 1)))
          (when (= (rsp-idle-advance cpu cpi) 0)
            (let ((n 1))
              (declare (type u32 n))
              (setq *cpu-counted* 0 *cpu-rsp-one* 0)
              (setq n (cpu-steps cpu cpi))
              ;; the time the N instructions took: Count, the RSP in step (or at the edges, in windows),
              ;; the events
              (when (= *cpu-counted* 0) (vr4300-count cpu (* n cpi)))
              (unless (rsp-windowed-p) (rsp-advance (if (= *cpu-rsp-one* 1) cpi (* n cpi))))
              (setq *now* (+ *now* (* n cpi)) *insns* (+ *insns* n)))))
      (when (and (rsp-windowed-p) (>= *now* *rsp-edge*)
                 (or (= *rsp-in-flight* 1) (= (logand *sp-status* sp-halt) 0)))
        (if (rsp-threaded-p) (rsp-edge) (rsp-turn)))
      (when (>= *now* *next-event*)
        (run-events)
        (n64-limits))
      (when (and (/= *insn-limit* 0) (>= *insns* *insn-limit*)) (n64-limits))))
  ;; the RSP caught up with the CPU, what it left taken: the run's caller sees the machine at one time
  (when (rsp-windowed-p)
    (if (rsp-threaded-p)
        (progn (rsp-edge) (rsp-wait))
        (rsp-turn)))
  nil)
