;;;; sched.lisp - tests for src/lib/sched.lisp: run-until-frame-end, and what a late event's handler finds in *NOW*
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :lib)

(let ((stop 0) (frame-done 0) (insns 0) (insn-limit 0) (frames 0) (frame-limit 0) (ended 0))
  ;; 1. Normal frame completion without frame-limit leaves stop = 0
  (run-until-frame-end (stop frame-done insns insn-limit frames frame-limit)
      (progn
        (setq insns (+ insns 1))
        (when (= insns 3) (setq frame-done 1 frames (+ frames 1))))
    (setq ended (+ ended 1)))
  (format t "normal: stop=~D fd=~D insns=~D frames=~D ended=~D~%" stop frame-done insns frames ended)

  ;; 2. Reaching frame-limit when stop = 0 sets stop = 1
  (setq stop 0 frame-done 0 insns 0 insn-limit 0 frames 0 frame-limit 1 ended 0)
  (run-until-frame-end (stop frame-done insns insn-limit frames frame-limit)
      (progn
        (setq insns (+ insns 1))
        (when (= insns 2) (setq frame-done 1 frames (+ frames 1))))
    (setq ended (+ ended 1)))
  (format t "frame-limit: stop=~D fd=~D insns=~D frames=~D ended=~D~%" stop frame-done insns frames ended)

  ;; 3. Reaching insn-limit sets stop = 1 and does not run at-frame-end
  (setq stop 0 frame-done 0 insns 0 insn-limit 4 frames 0 frame-limit 0 ended 0)
  (run-until-frame-end (stop frame-done insns insn-limit frames frame-limit)
      (setq insns (+ insns 1))
    (setq ended (+ ended 1)))
  (format t "insn-limit: stop=~D fd=~D insns=~D frames=~D ended=~D~%" stop frame-done insns frames ended)

  ;; 4. Fault/exit stop code set in step is preserved even when frames >= frame-limit
  (setq stop 0 frame-done 0 insns 0 insn-limit 0 frames 1 frame-limit 1 ended 0)
  (run-until-frame-end (stop frame-done insns insn-limit frames frame-limit)
      (progn
        (setq insns (+ insns 1) stop 2)
        (return))
    (setq ended (+ ended 1)))
  (format t "fault-preserved: stop=~D fd=~D insns=~D frames=~D ended=~D~%" stop frame-done insns frames ended)

  ;; 5. Exit stop code set in at-frame-end is preserved even when frames >= frame-limit
  (setq stop 0 frame-done 0 insns 0 insn-limit 0 frames 0 frame-limit 1 ended 0)
  (run-until-frame-end (stop frame-done insns insn-limit frames frame-limit)
      (progn
        (setq insns (+ insns 1) frame-done 1 frames (+ frames 1)))
    (setq ended (+ ended 1) stop 3))
  (format t "exit-preserved: stop=~D fd=~D insns=~D frames=~D ended=~D~%" stop frame-done insns frames ended))

;;; ---- an event's clock: the machine looks at its slots every 7 cycles, one event comes every 10 and starts one
;;; more 3 cycles after itself; each handler notes its slot, *NOW* and what *NOW* is after the run

(defpackage :late-default (:use :common-lisp))
(defpackage :late-deadline (:use :common-lisp))
(defpackage :late-reached (:use :common-lisp))

(defmacro define-late-machine (name &optional clock)
  (let ((pkg (find-package name)))
    (flet ((s (x) (intern x pkg)))
      `(progn
         (defvar ,(s "SEEN") nil)
         (defvar ,(s "DUE") 10)
         (declaim (notinline ,(s "ONE-EVENT")))
         (defun ,(s "ONE-EVENT") (slot) slot)
         (define-event-slots ,(s "EV-COUNT") 2 ,(s "ONE-EVENT") ,@(and clock (list clock)))
         (defun ,(s "ONE-EVENT") (slot)
           (push (list slot ,(s "*NOW*")) ,(s "SEEN"))
           (when (= slot 0)
             (,(s "SCHED-IN") 1 3)
             (setq ,(s "DUE") (+ ,(s "DUE") 10))
             (,(s "SCHED-AT") 0 ,(s "DUE"))))
         (,(s "SCHED-RESET"))
         (,(s "SCHED-AT") 0 ,(s "DUE"))
         (dotimes (k 7)
           (setq ,(s "*NOW*") (* 7 k))
           (when (>= ,(s "*NOW*") ,(s "*NEXT-EVENT*")) (,(s "RUN-EVENTS")))
           (assert (= ,(s "*NOW*") (* 7 k))))
         (format t "~(~A~): (slot now) ~S, next ~D~%" ',name (reverse ,(s "SEEN")) ,(s "*NEXT-EVENT*"))))))

(define-late-machine :late-default)
(define-late-machine :late-deadline :deadline)
(define-late-machine :late-reached :reached)
