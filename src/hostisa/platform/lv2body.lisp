;;;; lv2body.lisp - PS3 GameOS (LV2) platform shared host state and constant/no-op DEFHOST bodies.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Declares stop_signal shared with tools/ctil/resolute/lv2/lv2.c once in Lisp via DEFINE-HOST-VAR
;;;; and folds LV2 constants and no-ops directly into the lowered kit.

(in-package :core)

(declaim (type s32 *host-stop-signal*))
(defvar *host-stop-signal* 0)
(define-host-var *host-stop-signal* "stop_signal" :volatile t)

(defhost-if "HOST-STOP-REQUESTED" () *host-stop-signal*)

;; LV2 constants and no-ops.
(defhost-if "HOST-FS-ROOT-HOLD" (alone) 0)
(defhost-if "HOST-CONTROL-READ" (frame) 0)
(defhost-if "HOST-CONTROL-ARG" () 0)
(defhost-if "HOST-CONTROL-WAIT" (frame usec) 1)
(defhost-if "HOST-HAND-CLOSE" () 0)
(defhost-if "HOST-STATE-GIVEN" () 0)
(defhost-if "HOST-STATE-LOAD" () 1)
(defhost-if "HOST-NET-RESET" () nil)
(defhost-if "HOST-SCR-GUEST" (ea width height pitch fourcc buf) 0)
(defhost-if "HOST-SCR-GUEST-HELD" (buf) 0)
