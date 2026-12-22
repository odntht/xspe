;;;; unixbody.lisp - Unix platform shared host state and constant/no-op DEFHOST bodies.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Declares state shared with tools/ctil/resolute/unix/unix.c once in Lisp via DEFINE-HOST-VAR
;;;; (stop_signal, sched_held, code_chain, dev_last_errno, control_arg) so the kit reads/writes
;;;; those fields inline without crossing a C function boundary, and folds Unix-side constants
;;;; and no-ops directly at lowering time.

(in-package :core)

(declaim (type s32 *host-stop-signal* *host-dev-last-errno*)
         (type u8 *host-sched-held*)
         (type u64 *host-control-arg*)
         (type host-code-chain *host-code-chain*))

(defvar *host-stop-signal* 0)
(define-host-var *host-stop-signal* "stop_signal" :volatile t)

(defvar *host-sched-held* 0)
(define-host-var *host-sched-held* "sched_held" :tls t)

(defvar *host-code-chain* (make-host-code-chain))
(define-host-var *host-code-chain* "code_chain" :tls t)

(defvar *host-dev-last-errno* 0)
(define-host-var *host-dev-last-errno* "dev_last_errno")

(defvar *host-control-arg* 0)
(define-host-var *host-control-arg* "control_arg")

(defhost-if "HOST-STOP-REQUESTED" () *host-stop-signal*)
(defhost-if "HOST-SCHED-HELD" () *host-sched-held*)
(defhost-if "HOST-REC-PENDING-SET" (cell pc gen)
  (setf (host-code-chain-pending-cell *host-code-chain*) cell
        (host-code-chain-pending-pc *host-code-chain*) pc
        (host-code-chain-pending-gen *host-code-chain*) gen)
  nil)
(defhost-if "HOST-REC-PENDING-CELL" () (host-code-chain-pending-cell *host-code-chain*))
(defhost-if "HOST-REC-PENDING-PC" () (host-code-chain-pending-pc *host-code-chain*))
(defhost-if "HOST-REC-PENDING-GEN" () (host-code-chain-pending-gen *host-code-chain*))
(defhost-if "HOST-CODE-CHAIN-NATIVE" () (host-code-chain-native *host-code-chain*))
(defhost-if "HOST-CODE-CHAIN-PROBED" () (host-code-chain-probed *host-code-chain*))
(defhost-if "HOST-CODE-LINK-PROBE-SET" (cell v) nil)
(defhost-if "HOST-DEV-ERRNO" () *host-dev-last-errno*)
(defhost-if "HOST-CONTROL-ARG" () *host-control-arg*)

;; Unix has no hardware OPL FM synth chip (only DOS oplhost.c does).
(defhost-if "HOST-SYNTH-OPEN" (chip) 0)
(defhost-if "HOST-SYNTH-PENDING" () 0)
(defhost-if "HOST-SYNTH-WRITE" (reg val frame) nil)
