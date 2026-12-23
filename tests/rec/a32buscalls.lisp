;;;; a32buscalls.lisp - each Thumb load and store through a bus (src/rec/a32bus.lisp): has it a cover for its address and for the
;;;; value it stores, and what function of the address does a load give?
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :isel)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (let ((forms nil) (host (isel-host :x86)))
    (flet ((covered (i kept e) (if (a32-bus-cover i host kept e) "a plan" (if (static-p e) "known" "none"))))
      (dolist (i (isa-insn-list 'isa.a32::t16))
        (multiple-value-bind (rt a f) (a32-bus-load i)
          (when rt
            (let ((k (or (position f forms :test #'equal) (progn (setq forms (append forms (list f))) (1- (length forms))))))
              (format t "~(~A~): address ~A, value ~D~%" (insn-name i) (covered i 0 a) k))))
        (multiple-value-bind (n a v) (a32-bus-store i)
          (when n (format t "~(~A~): address ~A, ~D bits stored ~A~%" (insn-name i) (covered i 0 a) n (covered i 1 v))))))
    (loop for f in forms for k from 0 do (format t "value ~D: ~(~S~)~%" k f))))
