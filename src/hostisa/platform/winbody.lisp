;;;; winbody.lisp - Win32 platform shared host state and constant/no-op DEFHOST bodies.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Declares state shared with tools/ctil/resolute/win32/win32.c once in Lisp via DEFINE-HOST-VAR
;;;; (sched_held, code_chain, control_arg, audio_played) and folds Win32 constants and no-ops
;;;; directly into the lowered kit.

(in-package :core)

(declaim (type u8 *host-sched-held*)
         (type u64 *host-control-arg*)
         (type host-code-chain *host-code-chain*))

(defvar *host-sched-held* 0)
(define-host-var *host-sched-held* "sched_held" :tls t)

(defvar *host-code-chain* (make-host-code-chain))
(define-host-var *host-code-chain* "code_chain" :tls t)

(defvar *host-control-arg* 0)
(define-host-var *host-control-arg* "control_arg")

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
(defhost-if "HOST-CONTROL-ARG" () *host-control-arg*)

;; Win32 constants and no-ops.
(defhost-if "HOST-STOP-REQUESTED" () 0)
(defhost-if "HOST-MEM-GUARD" (ea size on) -1)
(defhost-if "HOST-FS-NAME-MAX" () 255)
(defhost-if "HOST-HAND-CLOSE" () 0)
(defhost-if "HOST-SYNTH-OPEN" (chip) 0)
(defhost-if "HOST-SYNTH-PENDING" () 0)
(defhost-if "HOST-SYNTH-WRITE" (reg val frame) nil)
(defhost-if "HOST-FILE-CHMOD-EXEC" (path len) 0)
(defhost-if "HOST-FMEM-DISPLAY" (from size) nil)
