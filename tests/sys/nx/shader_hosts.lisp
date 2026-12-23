;;;; shader_hosts.lisp - verify sm86-define-spv host selection for current build :mode.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :isa.nvsass)

(let* ((mode (build-value :mode :hle))
       (exp (macroexpand-1 '(isel::sm86-define-spv)))
       (hosts (test-extract-hosts exp))
       (has-any (test-any-host-p hosts)))
  (when (and (not (eq mode :hle)) has-any)
    (error "sm86-define-spv leaked -any host in ~A: ~S" mode hosts))
  (when (and (eq mode :hle) (not has-any))
    (error "sm86-define-spv missing -any host in :hle: ~S" hosts))
  (format t "sm86-spv mode=~A hosts=~S~%" mode hosts))
