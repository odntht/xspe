;;;; a64plans.lisp - rec_a64_x86's plans: those of the instructions its programs have, with no list of the pair.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The recompiler takes every A64 instruction's plan (A64X86-PLANS, src/isel/autopair.lisp): a build
;;;; searches them ahead in parts. This test loads before the recompiler's glue and gives it the plans of
;;;; the instructions a64diff.lisp draws, made the same way (each searched alone, sampled and proved), so
;;;; that its search is a part of the whole and not all of it.

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  ;; the x86 cost baseline a64diff.lisp checks: least native, most fallbacks, least run natively
  (declaim (type (unsigned-byte 32) *a64diff-min-native* *a64diff-max-fallback* *a64diff-min-ran*))
  (defparameter *a64diff-min-native* 2739)
  (defparameter *a64diff-max-fallback* 463)
  (defparameter *a64diff-min-ran* 2710)

  (let ((names (mapcar (lambda (n) (intern n :isa.a64)) (append *a64diff-drawn* *a64diff-other*)))
        (what "a64 -> x86-64, rec_a64_x86's instructions"))
    (run-sharded-plans
     (list (list :key "a64x86" :what what :isa 'isa.a64::a64 :parts 8 :auto t
                 :var '*a64x86-auto*
                 :search (lambda (part parts cache-file)
                           (auto-pair-plans what 'isa.a64::a64 (isel-host :x86)
                                            :part part :parts parts :names names
                                            :cache-file cache-file)))))))
