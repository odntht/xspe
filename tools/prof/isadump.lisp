;;;; isadump.lisp - every ISA the files before it declare, a line an instruction: for tools/prof/guest_cost.py.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
(in-package :core)
(let ((names nil))
  (maphash (lambda (k v) (declare (ignore v)) (push k names)) *isas*)
  (dolist (k (sort names #'string< :key #'symbol-name))
    (let ((info (find-isa k)))
      (format t "isa ~A ~D ~A ~A~%" (symbol-name k) (isa-word-bits info) (isa-endian info) (isa-fixed-bytes info))
      (dolist (i (isa-insn-list k))
        (format t "i ~X ~X ~A~{ ~A~}~%" (insn-mask i) (insn-match i) (symbol-name (insn-name i))
                (mapcar (lambda (x) (format nil "~X/~X" (car x) (cdr x))) (insn-excludes i)))))))
