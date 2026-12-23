;;;; spuplans.lisp - the RSP's plans on the SPU, each proved, as a kit with the writer takes them (src/rec/rspspu.lisp).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :isel)

(multiple-value-bind (plans refused) (guest-plans 'isa.mips::rsp (isel-host :spu))
  (let ((*print-pretty* nil))
    (format t "proved: ~{~(~A~)~^ ~}~%" (mapcar #'first plans))
    ;; an instruction with a plan and a refusal has cases without one
    (dolist (r refused) (format t "~(~A~): ~A~%" (first r) (let ((s (format nil "~A" (second r)))) (subseq s 0 (min 110 (length s))))))
    (format t "~D instructions with a proved plan, ~D without a refusal~%" (length plans) (count-if-not (lambda (p) (assoc (first p) refused)) plans))))
