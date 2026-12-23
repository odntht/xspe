;;;; sched.lisp - a machine's event slots: each device's next event at a cycle of the machine's clock.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; (DEFINE-EVENT-SLOTS COUNT N [DISPATCH [CLOCK]]), in a machine's file, defines in
;;;; the package of COUNT's symbol (the machine's):
;;;;
;;;;   *NOW*, *NEXT-EVENT*     the clock (cycles, u64) and the earliest slot's cycle
;;;;   COUNT, EV-NEVER         N slots, numbered from 0; a slot at EV-NEVER waits for nothing
;;;;   *EV-AT*                 each slot's cycle
;;;;   SCHED-AT, SCHED-IN      a slot's event at a cycle, or CYCLES after *NOW*
;;;;   SCHED-CANCEL            a slot's event taken back
;;;;   SCHED-RESET             every slot empty
;;;;   SCHED-RECOMPUTE         *NEXT-EVENT* from the slots
;;;;   RUN-EVENTS              with DISPATCH (a function of the slot number): every event due by
;;;;                           *NOW*, in deadline order, each with its slot emptied first
;;;;
;;;; CLOCK is what a handler that runs late finds in *NOW*: :DEADLINE (the
;;;; default), the cycle it was due, and *NOW* goes back after the last one;
;;;; :REACHED, the cycle the machine is at, which nothing here moves. With
;;;; :REACHED a periodic event counts its next cycle from the one it was due,
;;;; which its device keeps, never from *NOW*, or each one's lateness adds up.
;;;;
;;;; *NEXT-EVENT* is the earliest slot's cycle after each of these, so a
;;;; machine's step loop compares one number with *NOW*. The N64, the PS1
;;;; and the GameCube keep their devices' time this way (src/sys/*/sched.lisp).

(in-package :lib)

(defmacro define-event-slots (count n &optional dispatch (clock :deadline))
  (unless (member clock '(:deadline :reached))
    (error "define-event-slots ~S: the clock is :deadline or :reached, not ~S" count clock))
  (let* ((pkg (symbol-package count))
         (now (intern "*NOW*" pkg)) (next (intern "*NEXT-EVENT*" pkg)) (slots (intern "*EV-AT*" pkg))
         (never (intern "EV-NEVER" pkg)) (recompute (intern "SCHED-RECOMPUTE" pkg))
         (sched-at (intern "SCHED-AT" pkg)) (sched-in (intern "SCHED-IN" pkg))
         (cancel (intern "SCHED-CANCEL" pkg)) (reset (intern "SCHED-RESET" pkg))
         (run (intern "RUN-EVENTS" pkg)))
    `(progn
       (defconstant ,count ,n)
       (defconstant ,never #xFFFFFFFFFFFFFFFF)
       (declaim (type u64 ,now ,next) (type (simple-array (unsigned-byte 64) (,n)) ,slots))
       (defparameter ,now 0)
       (defparameter ,next #xFFFFFFFFFFFFFFFF)
       (defparameter ,slots (make-array ,n :element-type '(unsigned-byte 64) :initial-element #xFFFFFFFFFFFFFFFF))
       (defun ,recompute ()
         (let ((m ,never))
           (declare (type u64 m))
           (dotimes (i ,count) (setq m (min m (aref ,slots i))))
           (setq ,next m))
         nil)
       (defun ,sched-at (slot at)
         "event SLOT at cycle AT (EV-NEVER: none)"
         (declare (type u8 slot) (type u64 at))
         (setf (aref ,slots slot) at)
         (if (< at ,next) (setq ,next at) (,recompute))
         nil)
       (defun ,sched-in (slot cycles)
         "event SLOT CYCLES from now"
         (declare (type u8 slot) (type u64 cycles))
         (,sched-at slot (+ ,now cycles)))
       (defun ,cancel (slot)
         (declare (type u8 slot))
         (setf (aref ,slots slot) ,never)
         (,recompute))
       (defun ,reset ()
         (dotimes (i ,count) (setf (aref ,slots i) ,never))
         (setq ,next ,never)
         nil)
       ,@(when dispatch
           (let ((limit (if (eq clock :deadline) 'target now)))
             `((defun ,run ()
                 "every event due at *NOW*, in deadline order"
                 (let ((target ,now))
                   (declare (type u64 target) (ignorable target))
                   (loop
                     (let ((slot 255) (due ,never))
                       (declare (type u8 slot) (type u64 due))
                       (dotimes (i ,count)
                         (when (and (<= (aref ,slots i) ,limit) (< (aref ,slots i) due))
                           (setq due (aref ,slots i) slot i)))
                       (when (= slot 255) (return))
                       (setf (aref ,slots slot) ,never)
                       ,@(when (eq clock :deadline) `((setq ,now due)))
                       (,dispatch slot)))
                   ,@(when (eq clock :deadline) `((setq ,now target)))
                   (,recompute))
                 nil)))))))

;; (run-until-frame-end (STOP FRAME-DONE INSNS INSN-LIMIT FRAMES FRAME-LIMIT) STEP AT-FRAME-END...):
;; a machine's run of one frame, its variables named: STEP over and over until STOP is set or
;; FRAME-DONE is (a device ends the frame), STOP set to 1 once INSNS reaches INSN-LIMIT (0: none);
;; then, if the frame ended, FRAME-DONE cleared and AT-FRAME-END run, and STOP set to 1 (when still 0)
;; once FRAMES reaches FRAME-LIMIT (0: none). STEP may stop the run itself, setting STOP and returning from
;; the loop with (return). The Game Boy and the Atari 2600 run this way (src/sys/*/loop.lisp).
(defmacro run-until-frame-end ((stop frame-done insns insn-limit frames frame-limit) step &body at-frame-end)
  `(progn
     (loop
       (when (or (/= ,stop 0) (/= ,frame-done 0)) (return))
       (when (and (/= ,insn-limit 0) (>= ,insns ,insn-limit))
         (setq ,stop 1)
         (return))
       ,step)
     (when (/= ,frame-done 0)
       (setq ,frame-done 0)
       ,@at-frame-end)
     (when (and (= ,stop 0) (/= ,frame-limit 0) (>= ,frames ,frame-limit))
       (setq ,stop 1))
     nil))

;; (run-frames (STOP FRAMES FRAME-LIMIT) RUN-FRAME):
;; run frames via RUN-FRAME until STOP is set or FRAMES reaches FRAME-LIMIT (0: none), setting
;; STOP to 1 when FRAME-LIMIT is reached.
(defmacro run-frames ((stop frames frame-limit) run-frame)
  `(loop while (= ,stop 0) do
     (when (and (/= ,frame-limit 0) (>= ,frames ,frame-limit))
       (setq ,stop 1)
       (return))
     ,run-frame))

;; (run-slice (STOP SLICE-DONE INSNS INSN-LIMIT SLICES SLICE-LIMIT MAX-STEPS)
;;            HALT-P FAULT-P STEP):
;; run up to MAX-STEPS instructions via RUN-UNTIL-FRAME-END, setting STOP to 3 on FAULT-P,
;; 2 on HALT-P, or SLICE-DONE to 1 at MAX-STEPS -> steps executed (u32).
(defmacro run-slice ((stop slice-done insns insn-limit slices slice-limit max-steps)
                     halt-p fault-p step)
  (let ((n (gensym "N")))
    `(let ((,n 0))
       (declare (type u32 ,n))
       (setq ,stop 0 ,slice-done 0)
       (run-until-frame-end (,stop ,slice-done ,insns ,insn-limit ,slices ,slice-limit)
           (cond (,fault-p
                  (setq ,stop 3)
                  (return))
                 (,halt-p
                  (setq ,stop 2)
                  (return))
                 ((>= ,n ,max-steps)
                  (setq ,slice-done 1))
                 (t
                  ,step
                  (setq ,n (+ ,n 1)))))
       ,n)))
