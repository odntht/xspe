;;;; lock.lisp - the host locks ctil knows, and the sections that run without one.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A lock is declared once, where its host interface is:
;;;;
;;;;   (deflock machine :take host-sched-lock :release host-sched-unlock
;;;;     :waits (host-sched-wait host-sched-signal host-sched-broadcast)
;;;;     :upgrade sched-strengthen :weakening machine-lock)
;;;;   (deflock line :take host-line-lock :release host-line-unlock)
;;;;
;;;; A lock with no :WEAKENING is always taken: the stripes of the lines
;;;; are the guest hardware's own atomicity, in every mode. One that names a weakening (DEFWEAKENING, weaken.lisp)
;;;; guards the description's globals, and a build where that counts (hle, with the weak-locks switch: docs/design.md,
;;;; "Build switches") may run code without it:
;;;;
;;;;   (weak-section (machine) form else)
;;;;       FORM, run without the lock, where the lock is weakened; ELSE
;;;;       alone in every other build, where FORM is not in the program.
;;;;   (strongly (machine) body...)
;;;;       BODY needs the lock: reached without it (inside a weak section),
;;;;       the lock's :upgrade function takes it, and it stays taken to the
;;;;       section's end. With the lock held already, and in a build that
;;;;       does not weaken it, BODY alone.
;;;;
;;;; So a function is written once: what it does before any STRONGLY is its
;;;; uncontended path, and ctil proves that path may run unlocked. Lowering a
;;;; weak section, it walks every function the section reaches and refuses
;;;; the program, naming the chain of calls, when code outside a STRONGLY
;;;;
;;;;   * calls a host function that is not lock free: the lock's own :take,
;;;;     :release and :waits, or any not listed by LOCK-FREE-HOSTS;
;;;;   * refers to a global that no WEAK-GLOBALS form declares, or assigns
;;;;     (SETQ) one declared :frozen.
;;;;
;;;;   (weak-globals :frozen sym...)   changes only while no weak section
;;;;                                   runs (the boot, between runs)
;;;;   (weak-globals :own sym...)      an array by thread: each element is
;;;;                                   its thread's alone
;;;;   (lock-free-hosts name...)       host functions safe from any thread
;;;;                                   with no lock (guest memory, the clock)
;;;;
;;;; The rule is lexical: code after an IF one of whose branches is a
;;;; STRONGLY counts as outside it. What the proof does not cover is the
;;;; author's: that an :own element is the running thread's, that a :frozen
;;;; array's elements are not stored through SETF, that guest memory is
;;;; changed only by compare-and-swap or in fields a compare-and-swap made
;;;; the thread's own, and that a STRONGLY body checks again, under the lock,
;;;; what was read before it (the futex form, src/core/sched/wait.lisp).

(in-package :core)

(defvar *ctil-locks* nil
  "The locks: ((name :take f :release f :waits (f...) :upgrade f :weakening name) ...).")
(defvar *ctil-lock-free-hosts* nil
  "Host functions a weak section may call.")
(defvar *ctil-weak-globals* nil
  "Globals a weak section may refer to: ((symbol . :frozen) (symbol . :own) ...).")

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun find-lock (name form)
    (or (assoc name *ctil-locks* :test #'same-name-p)
        (error "~S: no lock ~S is declared (DEFLOCK)" form name)))

  (defun lock-weakened-p (name form)
    "is the lock NAME run without in this build?"
    (let ((weakening (getf (cdr (find-lock name form)) :weakening)))
      (and weakening (weakening-counts-p weakening)))))

(defmacro deflock (name &key take release waits upgrade weakening)
  (when weakening
    (unless (eq (first (getf (find-weakening weakening) :what)) :lock)
      (error "DEFLOCK ~S: the weakening ~S is of no lock" name weakening))
    (unless upgrade (error "DEFLOCK ~S: a lock with the weakening ~S needs its :upgrade function" name weakening)))
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (setq *ctil-locks*
           (cons (list ',name :take ',take :release ',release :waits ',waits :upgrade ',upgrade
                       :weakening ',weakening)
                 (remove ',name *ctil-locks* :key #'car :test #'same-name-p)))
     ',name))

(defmacro lock-free-hosts (&rest names)
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (dolist (n ',names) (pushnew n *ctil-lock-free-hosts*))
     nil))

(defmacro weak-globals (class &rest symbols)
  (unless (member class '(:frozen :own))
    (error "WEAK-GLOBALS: the class ~S is not :frozen or :own" class))
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (dolist (s ',symbols)
       (setq *ctil-weak-globals* (cons (cons s ,class) (remove s *ctil-weak-globals* :key #'car))))
     nil))

;; ctil lowers WEAK-SECTION by name (tools/btil/src/lower.c, "weak sections"):
;; it checks FORM before lowering it, and its check passes over a STRONGLY
(defmacro weak-section ((lock) form else)
  (if (lock-weakened-p lock `(weak-section (,lock))) form else))

(defmacro strongly ((lock) &body body)
  (if (lock-weakened-p lock `(strongly (,lock)))
      `(progn (,(getf (cdr (find-lock lock `(strongly (,lock)))) :upgrade)) ,@body)
      `(progn ,@body)))

;; guest memory was never under a lock of the description's: the guest's own
;; code reads and writes it from every thread
(lock-free-hosts host-mem-read8 host-mem-read16 host-mem-read32 host-mem-read64 host-mem-read128
                 host-mem-write8 host-mem-write16 host-mem-write32 host-mem-write64 host-mem-write128
                 host-mem-zero host-mem-move
                 host-mem-cas32 host-mem-cas64
                 host-wmem-read8 host-wmem-read16 host-wmem-read32 host-wmem-read64 host-wmem-read128
                 host-wmem-write8 host-wmem-write16 host-wmem-write32 host-wmem-write64 host-wmem-write128
                 host-wmem-cas8 host-wmem-cas16 host-wmem-cas32 host-wmem-cas64 host-wmem-cas128
                 host-wmem-rmw8 host-wmem-rmw16 host-wmem-rmw32 host-wmem-rmw64 host-wmem-cmpxchg128)

(deflock line :take host-line-lock :release host-line-unlock)
