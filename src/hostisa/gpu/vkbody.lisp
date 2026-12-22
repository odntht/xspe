;;;; vkbody.lisp - Vulkan presenter shared telemetry state and constant DEFHOST bodies.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Declares presenter counters/flags shared with tools/ctil/resolute/vulkan/present.c once in Lisp
;;;; via DEFINE-HOST-VAR and folds UPLOAD_SIZE (256 MiB) as a compile-time constant.

(in-package :core)

(defstruct (host-vkp-state (:conc-name host-vkp-state-))
  (up-chunk  0 :type u32)
  (up-cached 0 :type u32)
  (hash-n    0 :type u32)
  (q-accum   0 :type u64))

(declaim (type host-vkp-state *host-vkp-state*))
(defvar *host-vkp-state* (make-host-vkp-state))
(define-host-var *host-vkp-state* "vkp_state")

;; Matches UPLOAD_SIZE (256u << 20) in tools/ctil/resolute/vulkan/present.c.
(defhost-if "HOST-VKP-UPLOAD-SIZE" () #x10000000)
(defhost-if "HOST-VKP-UPLOAD-CHUNK" () (host-vkp-state-up-chunk *host-vkp-state*))
(defhost-if "HOST-VKP-UPLOAD-CACHED" () (host-vkp-state-up-cached *host-vkp-state*))
(defhost-if "HOST-VKP-HASHES" () (host-vkp-state-hash-n *host-vkp-state*))
(defhost-if "HOST-VKP-QUERY-READ" () (host-vkp-state-q-accum *host-vkp-state*))
