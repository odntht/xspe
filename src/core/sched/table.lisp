;;;; table.lisp - the thread table and the virtual clock.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A guest thread is a slot of this table, 0 to THREAD-MAX - 1. The
;;;; machinery keeps what every OS needs to run and block a thread, as
;;;; parallel arrays: its state, its priority (lower runs first, as on LV2 and
;;;; Horizon), its core and core mask, and the record of a wait. A system
;;;; keeps the rest beside it, in its own arrays by slot: the registers (its
;;;; ISA's state struct), the entry, the stack, the TLS, the join state.
;;;;
;;;; A wait is KIND (a system's WAIT- code, never WAIT-NONE) on OBJ (a
;;;; system's object: an object slot, a thread slot, a guest address) with up
;;;; to three words of context (WARG0..2) and a deadline on the virtual
;;;; clock. Waiters of one object are woken in FIFO order or by priority
;;;; (wait.lisp).
;;;;
;;;; The virtual clock counts microseconds. In the deterministic mode
;;;; (run.lisp) it is one microsecond per *CLOCK-IPUS*
;;;; instructions run by any thread, plus the time skipped while every thread
;;;; slept (the clock jumps to the next deadline). In the host mode
;;;; (host.lisp) it is the host's monotonic clock since the
;;;; reset.

(in-package :sched)

(defconstant thread-max 256)

;; units: what runs without a guest thread of its own (the PS3's SPUs). The
;; deterministic mode runs them between slices (os-slice-done, os-idle-run);
;; the host mode gives each a host thread (host.lisp). A unit's waits and
;; wakes go to UNIT-WHO, after the threads' slots and the run loop's.
(defconstant unit-max 16)
(defmacro unit-who (u) `(+ thread-max 1 ,u))

(defconstant thread-free 0)
(defconstant thread-created 1)            ; created, not started
(defconstant thread-ready 2)              ; runnable (or running)
(defconstant thread-waiting 3)            ; blocked, see the wait record
(defconstant thread-zombie 4)             ; exited, kept until the system forgets it

(defconstant wait-none 0)
(defconstant no-deadline #xFFFFFFFFFFFFFFFF)

;; T when this run's guest threads are host threads (host.lisp). A build
;; with the threads-host switch carries both schedulers and *SCHED-HOST*
;; picks one per run: the system's options set it before the boot
;; (--deterministic the deterministic one) and nothing changes it during the
;; run. A build without the switch has the deterministic one alone, and this
;; is NIL at its compile time (docs/design.md, "Build switches")
(declaim (type (unsigned-byte 8) *sched-host*))
(defparameter *sched-host* (if (build-has :threads-host) 1 0)
  "1: this run's guest threads are host threads (a build with the threads-host switch)")
(defmacro sched-host-mode-p () (if (build-has :threads-host) '(= *sched-host* 1) nil))
(defun sched-host-set (on)
  "this run's guest threads are host threads (ON 1), or take turns on one (0): core's barriers are told too (order.lisp)"
  (declare (type (unsigned-byte 8) on))
  (setq *sched-host* on *guests-at-once* on)
  nil)

(declaim (type (simple-array (unsigned-byte 8) (256)) *thr-state* *thr-fresh* *thr-wait* *thr-mark* *thr-host*
               *thr-core*)
         (type (simple-array (unsigned-byte 64) (256)) *thr-wobj* *thr-deadline* *thr-seq* *thr-stamp*
               *thr-warg0* *thr-warg1* *thr-warg2* *thr-mask*)
         (type (simple-array (signed-byte 32) (256)) *thr-prio*)
         (type (unsigned-byte 32) *thr-current*)
         (type (unsigned-byte 64) *sched-seq*)
         (type (unsigned-byte 8) *sched-switch*))

(declaim (type (simple-array (unsigned-byte 8) (16)) *unit-host* *unit-running* *unit-parked*))
(defparameter *unit-host* (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0)
  "1: the unit's host thread was started (the host mode)")
(defparameter *unit-running* (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0)
  "1: the unit's host thread runs its code now, the machine lock let go")
(defparameter *unit-parked* (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0)
  "1: the unit's host thread waits for a stopped run to go on")

;; one host thread alone (sched-stop-world, the host mode)
(declaim (type (unsigned-byte 8) *sched-world-stop* *thr-ready-dirty*)
         (type (unsigned-byte 32) *sched-world-who* *sched-unlocked* *sched-spawn-pending*)
         (type (unsigned-byte 64) *sched-core-busy* *sched-core-turn*)
         (type (simple-array (unsigned-byte 64) (4)) *thr-core-wait* *thr-waiting-bits* *thr-ready-bits* *thr-marked-bits*)
         (type (simple-array (unsigned-byte 64) (256)) *thr-wait-buckets*)
         (type (simple-array (signed-byte 32) (256)) *thr-held-core*))
(defparameter *sched-world-stop* 0 "1: one host thread runs alone; the others park at their safe points")
(defparameter *sched-world-who* 0 "that thread's who")
(defparameter *sched-unlocked* 0 "the host threads running guest or unit code now, the lock let go")
(defparameter *sched-spawn-pending* 1 "1: a thread became ready or a prior start failed; scan in sched-host-spawn")
(defparameter *thr-ready-dirty* 0 "1: *THR-STATE* may have received a direct THREAD-READY write; sync *THR-READY-BITS* before scanning")
(defparameter *sched-core-busy* 0 "bitmask of virtual guest cores currently running on a host thread (host mode)")
(defparameter *sched-core-turn* 0 "monotonic turn counter for per-core host scheduling fairness")
(defparameter *thr-core-wait* (make-array 4 :element-type '(unsigned-byte 64) :initial-element 0)
  "One bit per thread slot parked for a virtual core, protected by the host scheduler lock.")
(defparameter *thr-waiting-bits* (make-array 4 :element-type '(unsigned-byte 64) :initial-element 0)
  "Conservative bitmask of thread slots in THREAD-WAITING (stale bits cleared on scan).")
(defparameter *thr-ready-bits* (make-array 4 :element-type '(unsigned-byte 64) :initial-element 0)
  "Conservative bitmask of thread slots in THREAD-READY (stale bits cleared on scan; synced when *THR-READY-DIRTY* is 1).")
(defparameter *thr-marked-bits* (make-array 4 :element-type '(unsigned-byte 64) :initial-element 0)
  "Conservative bitmask of thread slots that may have a non-zero *THR-MARK* entry.")
(defparameter *thr-wait-buckets* (make-array 256 :element-type '(unsigned-byte 64) :initial-element 0)
  "64-bucket x 4-word conservative bitmask index of waiting threads keyed by (sched-wait-bucket kind obj).")
(defparameter *thr-held-core* (make-array 256 :element-type '(signed-byte 32) :initial-element -1)
  "Virtual guest core currently held by each slot in host mode (-1 when none).")

;; a call run without the machine lock (the weak-locks switch; host.lisp, sched-host-weak), by slot, each
;; element its own host thread's: 0 no such call, 1 the thread is in one and has not taken the lock, 2 it took
;; the lock on the way (STRONGLY) and holds it; and what that call returned for the run (a SCHED-STOP- code, or 0)
(declaim (type (simple-array (unsigned-byte 8) (256)) *thr-weak* *thr-weak-stop* *thr-conc-weak*)
         (type (simple-array (unsigned-byte 32) (256)) *thr-weak-ok*)
         (type (simple-array (unsigned-byte 64) (256)) *thr-wait-start*))
(defparameter *thr-weak* (make-array 256 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *thr-weak-stop* (make-array 256 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *thr-conc-weak* (make-array 256 :element-type '(unsigned-byte 8) :initial-element 1))
(defparameter *thr-weak-ok* (make-array 256 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *thr-wait-start* (make-array 256 :element-type '(unsigned-byte 64) :initial-element 0))
(weak-globals :own *thr-weak* *thr-weak-stop* *thr-conc-weak* *thr-weak-ok* *thr-held-core*)
;; the mode of a run and its host clock epoch are set before its boot/reset
(weak-globals :frozen *sched-host* *guests-at-once* *clock-host0*)

(defparameter *thr-state* (make-array 256 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *thr-fresh* (make-array 256 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *thr-wait* (make-array 256 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *thr-mark* (make-array 256 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *thr-host* (make-array 256 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *thr-core* (make-array 256 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *thr-wobj* (make-array 256 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *thr-deadline* (make-array 256 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *thr-seq* (make-array 256 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *thr-stamp* (make-array 256 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *thr-warg0* (make-array 256 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *thr-warg1* (make-array 256 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *thr-warg2* (make-array 256 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *thr-mask* (make-array 256 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *thr-prio* (make-array 256 :element-type '(signed-byte 32) :initial-element 0))
(defparameter *thr-current* 0)   ; the slot of the running thread (host mode: of the lock's holder)
(defparameter *sched-seq* 0)     ; blocking order, for FIFO wake-ups
(defparameter *sched-switch* 0)  ; 1: end the running thread's slice

;;; ---- the virtual clock ------------------------------------------------------------------

(declaim (type (unsigned-byte 64) *sched-steps* *clock-skip-steps* *clock-host0*)
         (type (unsigned-byte 32) *clock-ipus*))
(defparameter *sched-steps* 0)      ; instructions run by every thread since the reset
(defparameter *clock-skip-steps* 0) ; the time skipped while every thread slept, in instructions' time
(defparameter *clock-ipus* 100)     ; instructions per microsecond of guest time
(defparameter *clock-host0* 0)      ; host mode: the host's clock at the reset

;; The deterministic clock counts in instructions' time, 1/*clock-ipus* us:
;; the instructions run and the time skipped. A jump to a deadline lands on
;; it exactly, whatever part of a microsecond the clock was in.
(defun clock-steps ()
  "the deterministic clock in instructions' time since the reset"
  (wrap 64 (+ *clock-skip-steps* *sched-steps*)))

(defun clock-now ()
  "the virtual clock: microseconds since the reset"
  (if (sched-host-mode-p)
      (wrap 64 (- (host-sched-usec) *clock-host0*))
      (strongly (machine) (floor (clock-steps) *clock-ipus*))))

(defun clock-ticks (hz)
  "the virtual clock in ticks of HZ (a counter's frequency): finer than
   clock-now, from the instructions' time since its last microsecond. The
   deterministic mode's: the host mode's clock is the host's own"
  (declare (type (unsigned-byte 32) hz))
  (let* ((us (floor (clock-steps) *clock-ipus*))
         (part (mod (clock-steps) *clock-ipus*)))
    (declare (type (unsigned-byte 64) us part))
    (wrap 64 (+ (* (floor us 1000000) hz) (floor (* (mod us 1000000) hz) 1000000)
                (floor (* part hz) (* *clock-ipus* 1000000))))))

(defun clock-advance-to (when)
  "let the clock jump forward to the start of microsecond WHEN (nothing ran
   meanwhile); the host's clock does not jump"
  (declare (type (unsigned-byte 64) when))
  (unless (sched-host-mode-p)
    (let ((at (if (> when (floor #xFFFFFFFFFFFFFFFF *clock-ipus*))
                  #xFFFFFFFFFFFFFFFF
                  (* when *clock-ipus*))))
      (declare (type (unsigned-byte 64) at))
      (when (> at (clock-steps))
        (setq *clock-skip-steps* (wrap 64 (- at *sched-steps*)))))))

(defun clock-skip (us)
  "the deterministic clock goes US microseconds on with nothing run"
  (declare (type (unsigned-byte 64) us))
  (unless (sched-host-mode-p)
    (setq *clock-skip-steps* (wrap 64 (+ *clock-skip-steps* (* us *clock-ipus*))))))

(defun clock-now-up ()
  "the clock rounded up to a whole microsecond: a wait of T from it ends no
   sooner than T after now. The deterministic clock is between two while
   the instructions of its last microsecond are not all run; the host's
   counts finer than microseconds, so it is between two all the time"
  (if (sched-host-mode-p)
      (wrap 64 (+ (clock-now) 1))
      (ceiling (clock-steps) *clock-ipus*)))

(defun clock-deadline (timeout)
  "the deadline of a wait of TIMEOUT microseconds from now; 0 waits forever"
  (declare (type (unsigned-byte 64) timeout))
  (if (= timeout 0) no-deadline (min no-deadline (+ (clock-now-up) timeout))))

(defun clock-reset ()
  (setq *sched-steps* 0 *clock-skip-steps* 0)
  (when (sched-host-mode-p)
    (setq *clock-host0* (host-sched-usec))))

;;; ---- the save state -------------------------------------------------------------------

;; (define-machine-state :packages (pkg ...) :variables (sym ...) :except (sym ...)): define-state for a system
;; on this machinery. Its threads, their waits and the clock are the machine's too, so SCHED's globals go in the
;; state, less the host mode's bookkeeping (a state is saved and loaded on the deterministic scheduler only), the
;; run loop's controls, which each run sets again, and the reference's clock.
(defmacro define-machine-state (&key packages variables except)
  `(define-state :packages (,@packages :sched) :variables ,variables
                 :except (,@except *sched-host* *thr-host* *thr-weak* *thr-weak-stop* *thr-conc-weak* *thr-weak-ok*
                          *thr-wait-start* *unit-host* *unit-running* *unit-parked*
                          *sched-world-stop* *sched-world-who* *sched-unlocked* *sched-spawn-pending* *clock-host0*
                          *sched-core-busy* *sched-core-turn* *thr-core-wait* *thr-held-core*
                          *sched-quantum* *sched-stop* *sched-ran* *sched-idle* *sched-dump* *sched-until*
                          *sched-conc-table* *sched-conc-state* *sched-conc-calibrated*
                          *sched-conc-exec-packed* *sched-conc-lock-mode* *sched-conc-weak-probe*
                          *sched-conc-slot-lock-mode* *sched-conc-slot-weak-probe*
                          *sched-conc-spin-hits* *sched-conc-futex-sleeps* *sched-conc-ntsync-sleeps*
                          *sched-conc-ntsync-nosleep-ns* *sched-conc-ntsync-wait-ns* *sched-conc-ntsync-p99-ns*
                          *sched-conc-weak-hits* *sched-conc-weak-upgrades* *sched-conc-weak-bypasses*
                          *sched-conc-pinned* *sched-conc-kind-lw* *sched-conc-kind-mux*
                          *sched-conc-cl-mask-lo* *sched-conc-cl-mask-hi*
                          *sched-probe-active* *sched-probe-cmd* *sched-probe-turn* *sched-probe-ready*
                          *sched-probe-done* *sched-probe-ev-w* *sched-probe-ev-m* *sched-probe-samples*
                          *sched-lock-prof* *sched-lock-held-active* *sched-lock-held-since* *sched-lock-held-caller*
                          *sched-lock-calls* *sched-lock-hold-us* *sched-lock-max-us* *sched-lock-wait-us*
                          *sched-lock-wake-us* *sched-lock-sig-us*
                          *ref-sched-usec*)))

;;; ---- the reset ------------------------------------------------------------------------

(defun sched-threads-reset ()
  "every slot free, no thread running"
  (dotimes (i (length *thr-core-wait*))
    (setf (aref *thr-core-wait* i) 0
          (aref *thr-waiting-bits* i) 0
          (aref *thr-ready-bits* i) 0
          (aref *thr-marked-bits* i) 0))
  (dotimes (i (length *thr-wait-buckets*))
    (setf (aref *thr-wait-buckets* i) 0))
  (dotimes (i thread-max)
    (setf (aref *thr-state* i) thread-free (aref *thr-fresh* i) 0 (aref *thr-wait* i) wait-none
          (aref *thr-mark* i) 0 (aref *thr-wobj* i) 0 (aref *thr-deadline* i) no-deadline
          (aref *thr-seq* i) 0 (aref *thr-stamp* i) 0 (aref *thr-warg0* i) 0
          (aref *thr-warg1* i) 0 (aref *thr-warg2* i) 0 (aref *thr-prio* i) 0
          (aref *thr-core* i) 0 (aref *thr-mask* i) 0 (aref *thr-held-core* i) -1
          (aref *thr-wait-start* i) 0 (aref *thr-weak-ok* i) 0 (aref *thr-conc-weak* i) 1))
  (setq *thr-current* 0 *sched-seq* 0 *sched-switch* 0 *sched-core-busy* 0 *sched-core-turn* 0
        *sched-spawn-pending* 1 *thr-ready-dirty* 0))
