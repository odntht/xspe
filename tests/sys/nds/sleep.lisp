;;;; sleep.lisp - HALTCNT's sleep (arm7cpu.lisp): neither CPU runs, frames pass, the ARM7's interrupts wake it.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Only the static subset (docs/lisp.md): ctil evaluates it (nds_sleep, with
;;;; runboot.lisp) and lowers it to C (lower_nds_sleep); both must print
;;;; tests/golden/nds_sleep.out. Both CPUs run a branch to itself in main
;;;; memory, the board's loop bounded by the ARM9's instructions; this file
;;;; writes the ARM7's registers itself. Each line: whether each CPU ran (1),
;;;; the bus cycles that passed (awake: 1 for some), the frames counted, the
;;;; line of the display and whether the board sleeps. Awake; then asleep for
;;;; three frames; a key KEYCNT does not name and an interrupt IE has not,
;;;; which leave it asleep; the key KEYCNT names, which wakes it. Then asleep
;;;; again with the RTC's 1 Hz interrupt alone, which wakes it a guest second
;;;; after the boot: in the 60th frame slept, of both sleeps.

(in-package :sys.nds)

(defun t-write7 (width a v)
  (declare (type u8 width) (type u32 a v))
  (board-cpu-switch 1)
  (bus7-write width a v)
  (board-cpu-switch 0)
  nil)

(defun t-flag (name v)
  (declare (type u64 v))
  (host-write-string name)
  (host-write-udec v)
  nil)

(defun t-run (name runs)
  "the board's loop RUNS times, or until the RTC woke it (RUNS 0), each to a frame's end or 400 more instructions
   of the ARM9"
  (declare (type u32 runs))
  (let ((insns *insns*) (insns7 *arm7-insns*) (cycles *cycles*) (frames *frames*) (n 0))
    (declare (type u64 insns insns7 cycles frames) (type u32 n))
    (loop while (if (= runs 0) (and (= *board-asleep* 1) (< n 100)) (< n runs))
          do (setq *board-stop* 0 *insn-limit* (+ *insns* 400) n (+ n 1))
             (board-run-frame))
    (host-write-string name)
    (t-flag ": arm9 " (if (> *insns* insns) 1 0))
    (t-flag ", arm7 " (if (> *arm7-insns* insns7) 1 0))
    (t-flag ", cycles " (if (> *cycles* cycles) 1 0))
    (t-flag ", frames " (- *frames* frames))
    (t-flag ", line " *vcount*)
    (t-flag ", asleep " *board-asleep*)
    (host-newline))
  nil)

(defun t-keys (name keys)
  "KEYINPUT becomes KEYS, as a frame's poll finds it"
  (declare (type u16 keys))
  (let ((before *keyinput*))
    (declare (type u16 before))
    (setq *keyinput* keys)
    (keypad7-irq-check before))
  (t-run name 1)
  nil)

(define-entry main "main" ()
  (setq *fmt-verbose* 0 *board-deterministic* 1)
  (board-power-on)
  (devices-reset)
  (ipc2-reset)
  (io7-reset)
  (setq *arm7-lle* 1 *others-at* 0)
  (mem-write 32 +main-base+ #xEAFFFFFE :le)     ; b . at 02000000h, both CPUs'
  (arm-reset *cpu*)
  (arm-write-cpsr *cpu* #x1F)
  (cpu-jump #x02000000)
  (arm7-boot #x02000000)
  (t-run "awake" 1)
  (t-write7 16 #x04000132 #x4001)               ; KEYCNT: A's interrupt
  (t-write7 32 #x04000210 #x1000)               ; IE: the keypad's alone, IME off
  (t-write7 8 #x04000301 #xC0)
  (t-run "HALTCNT C0h" 3)
  (t-keys "B, not in KEYCNT" #x3FD)
  (board-irq-raise-cpu 1 +irq-vblank+)
  (t-run "VBlank, not in IE" 1)
  (t-keys "A" #x3FC)
  (t-write7 16 #x04000134 #x8100)               ; RCNT: the RTC's interrupt through
  (t-write7 32 #x04000210 #x80)
  (setf (aref *rtc-alarms* 2) 1)                ; alarm 1's byte: 1 Hz
  (rtc-status2-write 1)
  (t-write7 8 #x04000301 #xC0)
  (t-run "the RTC" 0)
  (t-write7 32 #x04000210 #x01)                 ; the vertical blank's alone: nothing can wake it, said
  (t-write7 8 #x04000301 #xC0)
  (t-run "nothing in IE to wake it" 1)
  0)
