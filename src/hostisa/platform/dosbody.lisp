;;;; dosbody.lisp - MS-DOS platform shared host state and constant/no-op DEFHOST bodies.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Declares state shared with tools/ctil/resolute/dos/dos.c once in Lisp via DEFINE-HOST-VAR
;;;; (code_chain, code_used, code_resets) and folds single-threaded MS-DOS constants and no-ops
;;;; directly into the lowered kit.

(in-package :core)

(declaim (type u32 *host-code-used* *host-code-resets*)
         (type host-code-chain *host-code-chain*))

(defvar *host-code-chain* (make-host-code-chain))
(define-host-var *host-code-chain* "code_chain")

(defvar *host-code-used* 0)
(define-host-var *host-code-used* "code_used")

(defvar *host-code-resets* 0)
(define-host-var *host-code-resets* "code_resets")

(defhost-if "HOST-REC-PENDING-SET" (cell pc gen)
  (setf (host-code-chain-pending-cell *host-code-chain*) cell
        (host-code-chain-pending-pc *host-code-chain*) pc
        (host-code-chain-pending-gen *host-code-chain*) gen)
  nil)
(defhost-if "HOST-REC-PENDING-CELL" () (host-code-chain-pending-cell *host-code-chain*))
(defhost-if "HOST-REC-PENDING-PC" () (host-code-chain-pending-pc *host-code-chain*))
(defhost-if "HOST-REC-PENDING-GEN" () (host-code-chain-pending-gen *host-code-chain*))
(defhost-if "HOST-CODE-CHAIN-NATIVE" () (host-code-chain-native *host-code-chain*))
(defhost-if "HOST-CODE-CHAIN-PROBED" () 0)
(defhost-if "HOST-CODE-LINK-PROBE-SET" (cell v) nil)
(defhost-if "HOST-CODE-USED" () *host-code-used*)
(defhost-if "HOST-CODE-RESETS" () *host-code-resets*)

;; Single-threaded freestanding MS-DOS constants and no-ops.
(defhost-if "HOST-STOP-REQUESTED" () 0)
(defhost-if "HOST-SCHED-HELD" () 1)
(defhost-if "HOST-SCHED-LOCK" () nil)
(defhost-if "HOST-SCHED-UNLOCK" () nil)
(defhost-if "HOST-SCHED-SIGNAL" (who) nil)
(defhost-if "HOST-SCHED-BROADCAST" () nil)
(defhost-if "HOST-CAS-LOCK" () nil)
(defhost-if "HOST-CAS-UNLOCK" () nil)
(defhost-if "HOST-REC-UNLOCK" () nil)
(defhost-if "HOST-WAIT-LATE" () 0)
(defhost-if "HOST-TSC-SCALE" (hz) 0)
(defhost-if "HOST-TSC-OFFSET" (hz) 0)
(defhost-if "HOST-CONSOLE-ERROR" (on) nil)
(defhost-if "HOST-SETTING-FRESH-DIR" (name) -1)
(defhost-if "HOST-FS-ROOT-HOLD" (alone) 0)
(defhost-if "HOST-FS-GUEST-TIME" (seconds) nil)
(defhost-if "HOST-EXEC-RUN" (ea len) -3)
(defhost-if "HOST-FILE-CHMOD-EXEC" (path len) 0)
(defhost-if "HOST-DISC-KEY" (ea) -1)
(defhost-if "HOST-NPDRM-LICENSE" (cid ea) -1)
(defhost-if "HOST-CONTROL-READ" (frame) 0)
(defhost-if "HOST-CONTROL-ARG" () 0)
(defhost-if "HOST-CONTROL-WAIT" (frame usec) 1)
(defhost-if "HOST-HAND-CLOSE" () 0)
(defhost-if "HOST-STATE-GIVEN" () 0)
(defhost-if "HOST-STATE-LOAD" () 1)
(defhost-if "HOST-AUDIO-BLOCK" (port ea channels level) nil)
(defhost-if "HOST-AUDIO-PERIOD" (counter) nil)
(defhost-if "HOST-FMEM-DISPLAY" (from size) nil)
