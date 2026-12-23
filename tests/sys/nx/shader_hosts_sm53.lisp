;;;; shader_hosts_sm53.lisp - verify mx-define-spv host selection before :sm86vk is loaded.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :isa.nvsass)

(defun test-extract-hosts (form)
  (let ((tail (member :hosts form)))
    (and tail (cadr tail))))

(defun test-any-host-p (hosts)
  (let ((found nil))
    (dolist (h hosts found)
      (when (search "-ANY" (symbol-name h))
        (setq found t)))))

(let ((mode (build-value :mode :hle)))
  (dolist (fma '(nil t))
    (setq isa.vk::*test-fma* fma)
    (let* ((exp (macroexpand-1 '(mx-define-spv)))
           (hosts (test-extract-hosts exp))
           (has-any (test-any-host-p hosts)))
      (when (and (not (eq mode :hle)) has-any)
        (error "mx-define-spv leaked -any host in ~A (fma=~A): ~S" mode fma hosts))
      (when (and (eq mode :hle) (not has-any))
        (error "mx-define-spv missing -any host in :hle (fma=~A): ~S" fma hosts))
      (format t "sm53-spv fma=~A mode=~A hosts=~S~%" fma mode hosts))))
