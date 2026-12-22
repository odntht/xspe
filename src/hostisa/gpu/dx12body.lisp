;;;; dx12body.lisp - Direct3D 12 presenter shared state and constant DEFHOST bodies.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Declares device/presenter flags and counters shared with tools/ctil/resolute/dx12/ once in Lisp
;;;; via DEFINE-HOST-VAR and folds DX12P_IN_FLIGHT (2) as a compile-time constant.

(in-package :core)

(defstruct (host-dx12-state (:conc-name host-dx12-state-))
  (is-uma         0 :type u32)
  (is-cc-uma      0 :type u32)
  (tex-stage-used 0 :type u32)
  (upload-size    0 :type u32))

(declaim (type host-dx12-state *host-dx12-state*))
(defvar *host-dx12-state* (make-host-dx12-state))
(define-host-var *host-dx12-state* "dx12_state")

;; Matches DX12P_IN_FLIGHT (2u) in tools/ctil/resolute/dx12/present.c.
(defhost-if "HOST-DX12P-IN-FLIGHT" () 2)
(defhost-if "HOST-DX12-IS-UMA" () (host-dx12-state-is-uma *host-dx12-state*))
(defhost-if "HOST-DX12-IS-CC-UMA" () (host-dx12-state-is-cc-uma *host-dx12-state*))
(defhost-if "HOST-DX12P-TEX-STAGE-USED" () (host-dx12-state-tex-stage-used *host-dx12-state*))
(defhost-if "HOST-DX12P-UPLOAD-SIZE" () (host-dx12-state-upload-size *host-dx12-state*))
