;;;; sched.lisp - the scheduler: the PPU threads run in turn on the virtual clock.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; (sched-run boot max) runs the process's threads for at most MAX
;;;; instructions in all and returns the number run, with the reason it
;;;; stopped in *SCHED-STOP* (the codes of the loader's ldr-run, plus
;;;; SCHED-STOP-DEADLOCK). The first call adopts BOOT, the ppu the loader
;;;; set the main thread up in, as thread slot 0. The loop is the thread
;;;; machinery's (src/core/sched/run.lisp); this file gives it LV2's policy:
;;;;
;;;;   * The next thread is the ready one of highest priority (lowest LV2
;;;;     number), least recently run among equals, but not the thread that
;;;;     ran the last slice if another is ready (os-pick). That models the
;;;;     Cell PPU's two hardware threads: the best two ready threads share
;;;;     the time, lower ones wait, as on LV2.
;;;;   * The waits of each kind end at their deadline as LV2 ends them
;;;;     (os-timeout); timers and the platform's devices keep their own
;;;;     deadlines (os-expire, os-next-deadline, os-tick).
;;;;   * The SPUs the HLE runs (spu.lisp) run after each slice, as many
;;;;     instructions as it ran; with no thread ready they run alone, a
;;;;     quantum a turn (os-busy-p, os-idle-run). In the host mode
;;;;     (host threads) they run on the run loop's thread, under the
;;;;     machine lock, whenever they have work; the PPU threads' calls come in
;;;;     between their turns.
;;;;   * HLE traps and sc are dispatched here, as ldr-run does, to stop at
;;;;     what is not implemented (os-call); the call has run (r3 holds
;;;;     *HLE-UNIMPLEMENTED-RESULT*), so calling sched-run again goes on.

(in-package :sys.ps3.lv2)

;; the last instruction word a slice saw (the report's), deterministic mode only
(declaim (type (unsigned-byte 32) *sched-insn*))
(defparameter *sched-insn* 0)

(defun ppu-copy-state (dst src)
  "copy every register of SRC into DST"
  (declare (type ppu dst src))
  (dotimes (i 32)
    (setf (aref (ppu-gpr dst) i) (aref (ppu-gpr src) i)
          (aref (ppu-fpr dst) i) (aref (ppu-fpr src) i)
          (aref (ppu-vr dst) i) (aref (ppu-vr src) i)))
  (setf (ppu-cr dst) (ppu-cr src) (ppu-lr dst) (ppu-lr src) (ppu-ctr dst) (ppu-ctr src)
        (ppu-xer dst) (ppu-xer src) (ppu-fpscr dst) (ppu-fpscr src) (ppu-vscr dst) (ppu-vscr src)
        (ppu-pc dst) (ppu-pc src) (ppu-npc dst) (ppu-npc src)
        (ppu-reserve-addr dst) (ppu-reserve-addr src) (ppu-reserve-valid dst) (ppu-reserve-valid src)
        (ppu-reserve-data dst) (ppu-reserve-data src)
        (isa.ppc::ppu-reserve-monitor dst) (isa.ppc::ppu-reserve-monitor src)
        (ppu-vrsave dst) (ppu-vrsave src)
        (ppu-exc dst) (ppu-exc src) (ppu-fpx dst) (ppu-fpx src))
  nil)

(defun thread-exit-lr ()
  "where a thread's entry function returns to: sys_ppu_thread_exit(r3)"
  (hle-thunk-address (hle-index "sysPrxForUser" "sys_ppu_thread_exit")))

;;; ---- deadlines ------------------------------------------------------------------------------

(defun os-timeout (w)
  "the deadline of waiting thread W has passed"
  (declare (type (unsigned-byte 32) w))
  (let ((kind (aref *thr-wait* w)))
    (cond ((= kind wait-sleep) (sched-wake w cell_ok))
          ((= kind wait-retry) (sched-resume w))
          ((= kind wait-lwmutex) (lwmutex-timeout w))
          ((= kind wait-lwcond) (lwcond-timeout w))
          ((= kind wait-cond) (cond-timeout w))
          ((= kind wait-eflag) (eflag-timeout w))
          (t (sched-wake w cell_etimedout)))))

(defun os-expire (now)
  "the timers due at NOW fire"
  (declare (type (unsigned-byte 64) now))
  (timer-expire now))

(defun os-next-deadline ()
  "the earliest deadline of a timer or the platform (plat.lisp), or NO-DEADLINE"
  (min (timer-next-deadline) (plat-next-deadline)))

;;; ---- choosing and running ------------------------------------------------------------------------

(defun sched-pick ()
  "the thread to run next, or PPU-THREAD-MAX when none is ready"
  (let ((best ppu-thread-max) (last ppu-thread-max))
    (declare (type (unsigned-byte 32) best last))
    (dotimes (i ppu-thread-max)
      (when (= (aref *thr-state* i) thread-ready)
        (cond ((= i *sched-last*) (setq last i))
              ((or (= best ppu-thread-max) (sched-runs-before i best)) (setq best i)))))
    (if (= best ppu-thread-max) last best)))

(defun os-pick ()
  "SCHED-PICK for the machinery: lv2's threads are its first PPU-THREAD-MAX slots, and its none is THREAD-MAX"
  (let ((s (sched-pick)))
    (declare (type (unsigned-byte 32) s))
    (if (< s ppu-thread-max) s thread-max)))

(defun ppu-timebase ()
  "the PPU's time base (mftb): on the deterministic scheduler, its virtual
   clock's at the model's frequency (the Cell's 79.8 MHz), so a run reads
   the same values every time; on host threads the host's, as the virtual
   clock is then the host's too"
  (if (sched-host-mode-p) (host-timebase) (clock-ticks +ppu-timebase-hz+)))

;; the ordinary (not HLE) instructions at pc, at most MAX (> 0) -> how many
;; ran. The interpreter steps one; the recompiler (src/rec, loaded after
;; this) redefines it to run a block of recompiled code. Blocks never hold
;; an HLE thunk or sc, so the slice still dispatches each of those itself.
(declaim (notinline sched-step))
(defun sched-step (cpu max)
  (declare (type ppu cpu) (type (unsigned-byte 64) max) (ignore max))
  (ppu-step cpu)
  1)

;; The code at [A, A + SIZE) is gone (a PRX unloaded or dynamic relocations patched live code,
;; prx.lisp): other code can come to the same addresses later. The interpreter keeps nothing of
;; guest code; the recompiler (src/rec/ppc.lisp) defines this again, to drop its blocks before
;; the next slice.
(declaim (notinline os-code-gone))
(defun os-code-gone (a size)
  (declare (type (unsigned-byte 64) a size) (ignorable a size))
  nil)

;; each thread's last call, for the watchdog's dump (lv2-stall-report): an HLE
;; function (bit 31 and its index) or a syscall's number, NO-CALL before any
(defconstant no-call #xFFFFFFFF)
(declaim (type (simple-array (unsigned-byte 32) (128)) *thr-last-call*))
(defparameter *thr-last-call* (make-array 128 :element-type '(unsigned-byte 32) :initial-element no-call))
;; what a call without the machine lock (os-call-weak) may touch: the thread's own registers and last call,
;; and the watch, set before the run
(weak-globals :own *thr-cpu* *thr-last-call*)
(weak-globals :frozen *watch-len*)

(defun os-setup (slot)
  "the registers of a thread that starts (ppu-thread-setup-cpu); it has made no call yet"
  (declare (type (unsigned-byte 32) slot))
  (setf (aref *thr-last-call* slot) no-call
        (aref *prx-once-depth* slot) 0)
  (ppu-thread-setup-cpu (thr-cpu slot) slot (thread-exit-lr)))

(defun os-call-p (slot)
  "T when thread SLOT is at an HLE thunk or an sc"
  (declare (type (unsigned-byte 32) slot))
  (let ((insn (mem-read 32 (ppu-pc (thr-cpu slot)))))
    (unless (sched-host-mode-p)
      (setq *sched-insn* insn))
    (or (>= (hle-trap-index insn) 0) (= (logand insn #xFC000002) #x44000002))))

(defun os-call (slot)
  "run the HLE function or the syscall thread SLOT is at -> 0, or the
   SCHED-STOP- code that ends the run"
  (declare (type (unsigned-byte 32) slot))
  (let* ((cpu (thr-cpu slot)) (pc (ppu-pc cpu)) (insn (mem-read 32 pc)) (k (hle-trap-index insn))
         (stop 0))
    (declare (type (unsigned-byte 8) stop))
    (setf (aref *thr-last-call* slot)
          (if (>= k 0) (logior #x80000000 (logand k #x7FFFFFFF)) (wrap 32 (aref (ppu-gpr cpu) 11))))
    (setf (ppu-npc cpu) (wrap 64 (+ pc 4)))
    (if (>= k 0)
        (let ((r (hle-call-index cpu k)))
          (setf (ppu-pc cpu) (ppu-npc cpu))
          (cond ((= r 1) (setq stop sched-stop-hle-todo))
                ((= r 2) (setq stop sched-stop-hle-unknown))))
        (let ((r (lv2-syscall cpu)))                      ; sc
          (setf (ppu-pc cpu) (ppu-npc cpu))
          (cond ((= r 1) (setq stop sched-stop-syscall-todo))
                ((= r 2) (setq stop sched-stop-syscall-unknown)))))
    (unless (= *watch-len* 0) (watch-check watch-ppu (ppu-thread-id slot) pc))
    (cond ((= *hle-stop* hle-stop-thread) (setq *hle-stop* hle-stop-none))
          ((= *hle-stop* hle-stop-process) (setq stop sched-stop-exit)))
    stop))

(defun os-call-weak (slot)
  "thread SLOT, on its host thread without the machine lock, is at a call:
   when it is the trap of a function with a path that needs no lock
   ((:lock :weak), abi.lisp), run it -> 0, or the SCHED-STOP- code that ends
   the run; any other call, and every call while a watch is set (its check
   reads each call's writes under the lock) -> OS-CALL-NOT-WEAK, nothing run.
   What os-call does after a call it does here once the call holds the lock;
   a call that never took it stopped nothing"
  (declare (type (unsigned-byte 32) slot))
  (let* ((cpu (thr-cpu slot)) (pc (ppu-pc cpu)) (k (hle-trap-index (mem-read 32 pc))))
    (cond ((or (< k 0) (/= *watch-len* 0)) os-call-not-weak)
          (t (setf (ppu-npc cpu) (wrap 64 (+ pc 4)))
             (cond ((hle-call-weak cpu (logand k #x3FFFFFF) slot)
                    (setf (aref *thr-last-call* slot) (logior #x80000000 (logand k #x7FFFFFFF))
                          (ppu-pc cpu) (ppu-npc cpu))
                    (if (sched-weak-held-p slot)
                        (strongly (machine)
                          (cond ((= *hle-stop* hle-stop-thread) (setq *hle-stop* hle-stop-none) 0)
                                ((= *hle-stop* hle-stop-process) sched-stop-exit)
                                (t 0)))
                        0))
                   (t os-call-not-weak))))))

(defun os-step (slot max)
  "run ordinary instructions of thread SLOT, at most MAX -> how many"
  (declare (type (unsigned-byte 32) slot) (type (unsigned-byte 64) max))
  (let* ((cpu (thr-cpu slot)) (pc (ppu-pc cpu)) (ran (sched-step cpu max)))
    (unless (or (sched-host-mode-p) (= *watch-len* 0)) (watch-check watch-ppu (ppu-thread-id slot) pc))
    ran))

(defun os-fault-p (slot)
  (declare (type (unsigned-byte 32) slot))
  (/= (ppu-exc (thr-cpu slot)) 0))

(defun os-exit-p ()
  "the process asked to end"
  (= *hle-stop* hle-stop-process))

(defun os-tick ()
  "before each pick: the platform (the RSX, vblanks, audio, handlers)"
  (let ((t0 (time-mark)))
    (plat-tick)
    (net-tick-woken)
    (setq *time-plat* (+ *time-plat* (- (time-mark) t0))))
  (unless (= *page-fault-open* 0) (page-fault-close-all))
  (unless (= *time-log* 0) (time-flip-check))
  (unless (= *watch-len* 0) (watch-check watch-platform 0 0)))

(defun os-slice-begin () (time-mark))

(defun os-slice-done (slot n t0)
  "after a slice: the profile, then the SPUs keep pace with the PPU (spu.lisp)"
  (declare (type (unsigned-byte 32) slot) (type (unsigned-byte 64) n t0))
  (when (= *sched-profile* 1)
    (sched-profile-count (wrap 32 (ppu-pc (thr-cpu slot))) slot))
  (let ((t1 (time-mark)))
    (spu-tick (max n 1))
    (setq *time-ppu* (+ *time-ppu* (- t1 t0)) *time-spu* (+ *time-spu* (- (time-mark) t1)))))

(defun os-busy-p () (spu-busy-p))

;; the host mode: each SPU of the pool is a unit of the machinery, on a host
;; thread of its own (spu.lisp, "The host mode")
(defun os-units-dispatch () (spurs-dispatch) (sputhr-dispatch))
(defun os-unit-ready-p (u) (declare (type (unsigned-byte 32) u)) (spu-runnable-p u))
;; a unit that is not ready and is about to sleep: an SPU that waits for a lost reservation has its line
;; watched from now (spu.lisp); the line has changed already: look again at once
(defun os-unit-recheck (u)
  (declare (type (unsigned-byte 32) u))
  (if (spu-line-watch u) 1 (spu-recheck-usec u)))
(defun os-unit-begin (u)
  (declare (type (unsigned-byte 32) u))
  (spu-line-unwatch u)
  (spu-slot-before u))
(defun os-unit-run (u max)
  (declare (type (unsigned-byte 32) u) (type (unsigned-byte 64) max))
  (spu-slot-timed-run u max))
(defun os-unit-end (u n)
  (declare (type (unsigned-byte 32) u) (type (unsigned-byte 64) n))
  (setq *time-spu* (+ *time-spu* (aref *spu-run-us* u)))
  (spu-slot-after u n)
  (sputhr-dispatch)                           ; an SPU thread that ended during the turn
  nil)

(defun os-idle-run ()
  "only SPUs run: a quantum of them -> the instructions they ran"
  (let* ((t0 (time-mark)) (n (spu-tick spu-quantum)))
    (setq *time-spu* (+ *time-spu* (- (time-mark) t0)))
    n))

;;; ---- a guest profile: where slices end -----------------------------------------------------
;;; With *SCHED-PROFILE* 1, the pc each slice ends at is counted in a small
;;; open-addressed table: a thread that spins (polls a label, retries a
;;; lock) ends its slices at the same few addresses, and shows at the top.

(defconstant sched-profile-size 4096)
(declaim (type (unsigned-byte 8) *sched-profile*)
         (type (simple-array (unsigned-byte 32) (4096)) *sched-profile-pc*)
         (type (simple-array (unsigned-byte 32) (4096)) *sched-profile-n*)
         (type (simple-array (unsigned-byte 8) (4096)) *sched-profile-slot*))
(defparameter *sched-profile* 0)
(defparameter *sched-profile-pc* (make-array 4096 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *sched-profile-n* (make-array 4096 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *sched-profile-slot* (make-array 4096 :element-type '(unsigned-byte 8) :initial-element 0))

(defun sched-profile-count (pc slot)
  (declare (type (unsigned-byte 32) pc slot))
  (let ((h (logand (ash (wrap 32 (* pc 2654435761)) -20) (- sched-profile-size 1))))
    (dotimes (k 16)
      (let ((i (logand (+ h k) (- sched-profile-size 1))))
        (cond ((= (aref *sched-profile-n* i) 0)
               (setf (aref *sched-profile-pc* i) pc (aref *sched-profile-n* i) 1
                     (aref *sched-profile-slot* i) (wrap 8 slot))
               (return))
              ((= (aref *sched-profile-pc* i) pc)
               (setf (aref *sched-profile-n* i) (wrap 32 (+ (aref *sched-profile-n* i) 1)))
               (return)))))))

(defun sched-profile-report (least)
  "print the pcs where at least LEAST slices ended, with the thread"
  (declare (type (unsigned-byte 32) least))
  (dotimes (i sched-profile-size)
    (when (and (> (aref *sched-profile-n* i) 0) (>= (aref *sched-profile-n* i) least))
      (host-write-string "slices ")
      (host-write-udec (aref *sched-profile-n* i))
      (host-write-string " pc ")
      (host-write-hex (aref *sched-profile-pc* i) 8)
      (host-write-string " thread ")
      (host-write-hex (ppu-thread-id (aref *sched-profile-slot* i)) 8)
      (host-newline))))

(defun sched-current-cpu ()
  "the ppu of the running (or last run) thread"
  (thr-cpu *thr-current*))

(defun sched-stop-cpu ()
  "the ppu of the thread whose own stop ended the run (its fault, its call), else of the thread that ran last"
  (thr-cpu (sched-stop-thread)))

(defun ppu-say-gprs (cpu)
  "CPU's registers, four a line from r0 to r31, then ctr, lr, cr and xer, each line opened by \"run:\""
  (declare (type ppu cpu))
  (dotimes (row 8)
    (host-write-string "run:  ")
    (dotimes (k 4)
      (let ((i (+ (* row 4) k)))
        (host-write-string (if (< i 10) "  r" " r"))
        (host-write-udec i)
        (host-write-string " ")
        (host-write-hex (aref (ppu-gpr cpu) i) 16)))
    (host-newline))
  (host-write-string "run:    ctr ")
  (host-write-hex (ppu-ctr cpu) 16)
  (host-write-string " lr ")
  (host-write-hex (ppu-lr cpu) 16)
  (host-write-string " cr ")
  (host-write-hex (ppu-cr cpu) 8)
  (host-write-string " xer ")
  (host-write-hex (ppu-xer cpu) 16)
  (host-newline))

(defun sched-stop-insn ()
  "the word the stop is at: the deterministic scheduler's last read, else the word at the stopping thread's pc"
  (if (sched-host-mode-p) (mem-read 32 (ppu-pc (sched-stop-cpu))) *sched-insn*))

(defun sched-report ()
  (host-write-string "sched: ")
  (host-write-udec *sched-ran*)
  (host-write-string " instructions, stop ")
  (host-write-dec *sched-stop*)
  (host-write-string ", clock ")
  (host-write-udec (clock-now))
  (host-write-string " us, threads created ")
  (host-write-udec *thr-created*)
  (host-write-string ", thread ")
  (host-write-hex (ppu-thread-id (sched-stop-thread)) 8)
  (host-write-string " pc ")
  (host-write-hex (ppu-pc (sched-stop-cpu)) 8)
  (host-write-string " insn ")
  (host-write-hex (sched-stop-insn) 8)
  (host-write-string " lr ")
  (host-write-hex (ppu-lr (sched-stop-cpu)) 8)
  (host-newline)
  ;; the threads, when the run ends for another reason than a missing function
  (dotimes (i (if (or (< *sched-stop* sched-stop-hle-todo) (> *sched-stop* sched-stop-syscall-unknown))
                  ppu-thread-max
                  0))
    (unless (= (aref *thr-state* i) thread-free)
      (host-write-string "  thread ")
      (host-write-hex (ppu-thread-id i) 8)
      (host-write-string " state ")
      (host-write-dec (aref *thr-state* i))
      (host-write-string " wait ")
      (host-write-dec (aref *thr-wait* i))
      (host-write-string " on ")
      (host-write-hex (aref *thr-wobj* i) 3)
      (host-write-string " prio ")
      (host-write-dec (aref *thr-prio* i))
      (host-write-string " pc ")
      (host-write-hex (ppu-pc (thr-cpu i)) 8)
      (host-write-string " lr ")
      (host-write-hex (ppu-lr (thr-cpu i)) 8)
      (host-newline)))
  ;; the event queues holding events nobody took
  (dotimes (i obj-max)
    (when (and (= (aref *obj-kind* i) obj-equeue) (> (eq-count i) 0))
      (lib:say 0 "  equeue " (hex (obj-id i) 8) " (name " (hex (aref *obj-name* i) 16) ") holds " (udec (eq-count i))
               " events")))
  (spu-report)
  (ll-report)
  (gcm-report))

(defun lv2-write-state (s)
  (declare (type (unsigned-byte 8) s))
  (host-write-string (cond ((= s thread-created) "created") ((= s thread-ready) "ready") ((= s thread-waiting) "waiting")
                           ((= s thread-zombie) "exited") (t "?"))))

(defun lv2-write-wait (w)
  (declare (type (unsigned-byte 8) w))
  (host-write-string (cond ((= w wait-sleep) "sleep") ((= w wait-join) "join") ((= w wait-mutex) "mutex")
                           ((= w wait-lwmutex) "lwmutex") ((= w wait-cond) "cond") ((= w wait-lwcond) "lwcond")
                           ((= w wait-sema) "semaphore") ((= w wait-rlock) "rwlock read") ((= w wait-wlock) "rwlock write")
                           ((= w wait-eflag) "event flag") ((= w wait-equeue) "event queue") ((= w wait-retry) "a retried call")
                           ((= w wait-spu-group) "SPU thread group") ((= w wait-once) "once")
                           ((= w wait-page-fault) "a page fault at")
                           (t "?"))))

(defun lv2-stall-body ()
  "the watchdog's dump: the scheduler, every PPU thread (its state, what it waits on, its pc and lr, its last
   call), the SPUs' units, the event queues holding events, the SPUs and the RSX. On host threads the caller
   holds the machine lock; a thread running its code then shows the pc of its last stop"
  (host-write-string (if (sched-host-mode-p) "  scheduler: host threads" "  scheduler: deterministic"))
  (lib:say 0 ", clock " (udec (clock-now)) " us, stop " (dec *sched-stop*) ", threads created " (udec *thr-created*)
           ", the last one run " (hex (ppu-thread-current-id) 8))
  (dotimes (i ppu-thread-max)
    (unless (= (aref *thr-state* i) thread-free)
      (let ((cpu (thr-cpu i)) (w (aref *thr-wait* i)))
        (host-write-string "  thread ") (host-write-hex (ppu-thread-id i) 8)
        (host-write-string " ") (lv2-write-state (aref *thr-state* i))
        (when (and (= (aref *thr-state* i) thread-waiting) (/= w wait-none))
          (host-write-string " on ") (lv2-write-wait w)
          (host-write-string " ") (host-write-hex (aref *thr-wobj* i) 8)
          ;; the game's own sys_lwmutex_t or sys_lwcond_t, which its code and a debugger know it by
          (when (or (= w wait-lwmutex) (= w wait-lwcond))
            (host-write-string " at ") (host-write-hex (ldb (byte 32 0) (aref *obj-c* (aref *thr-wobj* i))) 8))
          (unless (= (aref *thr-deadline* i) no-deadline)
            (host-write-string " until ") (host-write-udec (aref *thr-deadline* i)) (host-write-string " us")))
        (when (sched-host-mode-p)
          (host-write-string (if (= (aref *thr-host* i) 1) ", on a host thread" ", no host thread")))
        (host-write-string ", prio ") (host-write-dec (aref *thr-prio* i))
        (when (= i *plat-handler*) (host-write-string ", the RSX's handler call"))
        ;; the registers and the last call are the slot's last thread's until this one runs (os-setup)
        (if (= (aref *thr-fresh* i) 1)
            (progn (host-write-string ", not run yet, entry ") (host-write-hex (aref *thr-entry* i) 8))
            (progn
              (host-write-string ", pc ") (host-write-hex (ppu-pc cpu) 8)
              (host-write-string " lr ") (host-write-hex (ppu-lr cpu) 8)
              (host-write-string ", last call ")
              (if (= (aref *thr-last-call* i) no-call)
                  (host-write-string "none")
                  (hle-write-call-name (aref *thr-last-call* i)))))
        (host-newline))))
  (dotimes (u unit-max)
    (when (or (= (aref *unit-host* u) 1) (os-unit-ready-p u))
      (host-write-string "  unit ") (host-write-udec u)
      (host-write-string (if (os-unit-ready-p u) ": has code to run" ": nothing to run"))
      (when (= (aref *unit-host* u) 1) (host-write-string ", on a host thread"))
      (when (= (aref *unit-running* u) 1) (host-write-string ", running"))
      (when (= (aref *unit-parked* u) 1) (host-write-string ", parked"))
      (host-newline)))
  (dotimes (i obj-max)
    (when (and (= (aref *obj-kind* i) obj-equeue) (> (eq-count i) 0))
      (lib:say 0 "  equeue " (hex (obj-id i) 8) " (name " (hex (aref *obj-name* i) 16) ") holds " (udec (eq-count i))
               " events")))
  (spu-report)
  (ll-report)
  (gcm-report)
  nil)

(defun lv2-stall-report ()
  "the kit's machine-stall-dump: on the deterministic scheduler the dump now -> T; on host threads the run's
   next turn says it (os-stall-dump), as between runs every unit is parked -> NIL"
  (if (sched-host-mode-p)
      (progn
        (lib:say 0 "  (host threads: said in the run's next turn, with the units at work)")
        (setq *sched-dump* 1)
        nil)
      (progn (lv2-stall-body) t)))

(defun os-stall-dump ()
  "the host mode's loop, the lock held: the dump lv2-stall-report asked for"
  (lv2-stall-body)
  (lib:say 0 "run: watchdog: the run goes on")
  nil)

(defun lv2-stall-pending ()
  "a dump asked for whose run ended before its next turn: said as the run ended, the units parked"
  (unless (= *sched-dump* 0)
    (setq *sched-dump* 0)
    (lib:say 0 "run: watchdog: the run ended before its next turn; its threads as it ended, the units parked:")
    (when (sched-host-mode-p) (sched-lock-enter +sched-lc-stall+))
    (lv2-stall-body)
    (when (sched-host-mode-p) (sched-lock-leave)))
  nil)

(defun sched-run (boot max)
  "run the process's threads for at most MAX instructions -> the number
   run; *SCHED-STOP* says why it stopped"
  (declare (type ppu boot) (type (unsigned-byte 64) max))
  (when (= *sched-adopt* 1)
    (ppu-copy-state (thr-cpu 0) boot)
    (ppu-thread-init-tb (thr-cpu 0))
    (setq *sched-adopt* 0))
  (sched-loop max)
  (when (/= *sched-log* 0) (sched-report))
  *sched-ran*)
