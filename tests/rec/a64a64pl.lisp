;;;; a64a64pl.lisp - rec_a64_a64's plans: a64plans.lisp's on an AArch64 host.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  ;; no cost baseline on this host: the states against the interpreter are the check
  (declaim (type (unsigned-byte 32) *a64diff-min-native* *a64diff-max-fallback* *a64diff-min-ran*))
  (defparameter *a64diff-min-native* 1)
  (defparameter *a64diff-max-fallback* #xFFFFFF)
  (defparameter *a64diff-min-ran* 1)

  (let ((names (mapcar (lambda (n) (intern n :isa.a64)) (append *a64diff-drawn* *a64diff-other*)))
        (what "a64 -> a64, rec_a64_a64's instructions"))
    (run-sharded-plans
     (list (list :key "a64a64" :what what :isa 'isa.a64::a64 :parts 8 :auto t
                 :var '*a64a64-auto*
                 :search (lambda (part parts cache-file)
                           (auto-pair-plans what 'isa.a64::a64 (isel-host :a64)
                                            :part part :parts parts :names names
                                            :cache-file cache-file)))))))
