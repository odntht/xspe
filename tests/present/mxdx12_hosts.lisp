;;;; mxdx12_hosts.lisp - verify define-mx-dx12-xl exact-mode DXIL host selection for SM53 and SM86.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :isel)

(defun dx12-test-extract-hosts (form)
  (cond ((and (consp form) (eq (car form) 'progn))
         (let ((found nil))
           (dolist (sub (cdr form) found)
             (let ((h (dx12-test-extract-hosts sub)))
               (when h (setq found h))))))
        ((consp form)
         (let ((tail (member :hosts form)))
           (and tail (cadr tail))))
        (t nil)))

(defun dx12-test-any-host-p (hosts)
  (let ((found nil))
    (dolist (h hosts found)
      (when (search "-ANY" (symbol-name h))
        (setq found t)))))

(let ((saved-sm53 (gethash 'isa.nvsass::sm53 core::*isas*))
      (mode (build-value :mode :hle)))
  (dolist (isa-kind '(:sm53 :sm86))
    (if (eq isa-kind :sm53)
        (setf (gethash 'isa.nvsass::sm53 core::*isas*) (or saved-sm53 t))
        (remhash 'isa.nvsass::sm53 core::*isas*))
    (let* ((exp (macroexpand-1 '(define-mx-dx12-xl)))
           (hosts (dx12-test-extract-hosts exp))
           (has-any (dx12-test-any-host-p hosts)))
      (when (and (not (eq mode :hle)) has-any)
        (error "define-mx-dx12-xl leaked -any host for ~A in ~A: ~S" isa-kind mode hosts))
      (when (and (eq mode :hle) (not has-any))
        (error "define-mx-dx12-xl missing -any host for ~A in :hle: ~S" isa-kind hosts))
      (format t "dxil isa=~A mode=~A hosts=~S~%" isa-kind mode hosts)))
  (if saved-sm53
      (setf (gethash 'isa.nvsass::sm53 core::*isas*) saved-sm53)
      (remhash 'isa.nvsass::sm53 core::*isas*)))
