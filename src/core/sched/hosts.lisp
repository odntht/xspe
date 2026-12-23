;;;; hosts.lisp - the host interfaces of the thread machinery: host threads, the machine lock, waits.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Only a run on host threads calls these (host.lisp). Each guest
;;;; thread is then a host thread, and one machine lock guards the kernel and
;;;; HLE state: a guest thread takes it for each call (an SVC, a syscall, an
;;;; HLE function) and lets it go while it runs guest code.
;;;;
;;;;   (host-sched-start slot)      a host thread that runs the entry
;;;;                                sched_thread (host.lisp) with SLOT -> 0,
;;;;                                or -1 when the host has no thread for it
;;;;   (host-sched-lock)            take the machine lock
;;;;   (host-sched-unlock)          let it go
;;;;   (host-sched-wait who usec)   with the lock held: let it go and sleep
;;;;                                until a signal to WHO (a slot, or
;;;;                                THREAD-MAX for the run loop) or USEC
;;;;                                microseconds (0: no limit), then take it
;;;;                                again. A wake can come with no signal: the
;;;;                                caller looks again at what it waits for.
;;;;   (host-sched-signal who)      wake WHO (the lock held)
;;;;   (host-sched-broadcast)       wake every slot and the run loop
;;;;   (host-sched-self)            the who of the calling host thread: its
;;;;                                slot, a unit's, thread-max for the run loop
;;;;   (host-sched-usec)            the host's monotonic clock, microseconds
;;;;   (host-sched-affinity lo hi)  pin the calling host thread to the CPUs
;;;;                                of the bits of LO (0-63) and HI (64-127),
;;;;                                the placement's (src/core/cputopo.lisp):
;;;;                                0, or -1 where the host has no affinity
;;;;                                (an i486 under DOS, macOS) or refuses it
;;;;   (host-sched-held)            1 when the calling host thread holds the
;;;;                                machine lock, else 0: for code that runs
;;;;                                on both sides of it (a reservation store
;;;;                                that wakes a unit: guest code holds none,
;;;;                                the HLE does)
;;;;
;;;; The references have no threads: ctil --eval and ECL run the
;;;; deterministic scheduler only (docs/tests.md). They do what one thread
;;;; can do: no lock to take, no thread to start, no wait.

(in-package :sched)

(defhost host-sched-start ((slot (unsigned-byte 32))) (signed-byte 32)
  -1)

(defhost host-sched-lock () nil
  nil)

(defhost host-sched-unlock () nil
  nil)

(defhost host-sched-wait ((who (unsigned-byte 32)) (usec (unsigned-byte 64))) nil
  nil)

(defhost host-sched-signal ((who (unsigned-byte 32))) nil
  nil)

(defhost host-sched-self () (unsigned-byte 32)
  thread-max)

(defhost host-sched-broadcast () nil
  nil)

;; the references run one thread: no affinity
(defhost host-sched-affinity ((lo (unsigned-byte 64)) (hi (unsigned-byte 64))) (signed-byte 32)
  -1)

;; one thread has nobody to keep out: the references hold the lock always
(defhost host-sched-held () (unsigned-byte 8)
  1)

(defvar *ref-sched-usec* 0 "Reference only: the clock, one millisecond a reading")

(defhost host-sched-usec () (unsigned-byte 64)
  (setq *ref-sched-usec* (+ *ref-sched-usec* 1000)))

;; In-kernel multi-object syncpoint wait primitives (tools/ctil/resolute/unix/ntsync.h):
;; availability probe, event/semaphore creation and signaling, and wait-any / wait-all
;; over up to 4 handles. timeout-us: 0 = non-blocking poll, #xFFFFFFFFFFFFFFFF = infinite,
;; else relative microseconds. Wait returns ready index 0..count-1 (0 for wait-all),
;; -1 on timeout, -2 on error/unavailable. Reference implementations have no kernel device.
(defhost host-ntsync-avail () (unsigned-byte 8)
  0)

(defhost host-ntsync-event-create ((manual (unsigned-byte 8)) (signaled (unsigned-byte 8))) (signed-byte 32)
  -1)

(defhost host-ntsync-sem-create ((count (unsigned-byte 32)) (max-count (unsigned-byte 32))) (signed-byte 32)
  -1)

(defhost host-ntsync-close ((handle (signed-byte 32))) (signed-byte 32)
  -1)

(defhost host-ntsync-event-set ((handle (signed-byte 32))) (signed-byte 32)
  -1)

(defhost host-ntsync-event-reset ((handle (signed-byte 32))) (signed-byte 32)
  -1)

(defhost host-ntsync-sem-release ((handle (signed-byte 32)) (count (unsigned-byte 32))) (signed-byte 32)
  -1)

(defhost host-ntsync-wait ((wait-all (unsigned-byte 8))
                           (h0 (signed-byte 32)) (h1 (signed-byte 32))
                           (h2 (signed-byte 32)) (h3 (signed-byte 32))
                           (count (unsigned-byte 32))
                           (timeout-us (unsigned-byte 64))) (signed-byte 32)
  -1)

;; The machine lock is one a build may weaken (src/core/lock.lisp, weaken.lisp): where the build has
;; the weak-locks switch, a guest thread runs a call's uncontended path
;; without it (host.lisp, sched-host-weak), and a STRONGLY there takes it
;; (sched-strengthen). The clock, the thread's own who, and syncpoint handles
;; need no machine lock.
(defweakening machine-lock
  :what (:lock machine)
  :when :uncontended
  :checked-by :ctil
  :switch :weak-locks
  :page "The machine lock")
(deflock machine :take host-sched-lock :release host-sched-unlock
  :waits (host-sched-wait host-sched-signal host-sched-broadcast)
  :upgrade sched-strengthen :weakening machine-lock)
(lock-free-hosts host-sched-self host-sched-usec host-sched-held
                 host-ntsync-avail host-ntsync-event-create host-ntsync-sem-create
                 host-ntsync-close host-ntsync-event-set host-ntsync-event-reset
                 host-ntsync-sem-release host-ntsync-wait)
