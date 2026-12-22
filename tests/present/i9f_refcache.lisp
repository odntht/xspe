;;;; i9f_refcache.lisp - GPU-free test (present_i9f_refcache): Intel Gen9 i9fragment O(1) negative
;;;; refusal caching avoids re-running i9f-kernel on repeated draws with unsupported fragment programs.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :present-rsx-scene)

(setq isa.i915::*drm-trace* nil)
(present-open +w+ +h+ 2)

;; Run the shared scene (which includes a refused textured FP) 4 times on the i915 backend.
;; First run records the refused FP hash once; runs 2..4 short-circuit in O(1) via *I9F-REF-HT*.
(dotimes (i 4) (run-scene))

(format t "i9f-refcache: npipes=~D ref_n=~D ref_hits=~D~%"
        present::*i9r-npipes* present::*i9f-ref-n* present::*i9f-ref-hits*)
(unless (and (= present::*i9r-npipes* 1)
             (>= present::*i9f-ref-n* 1)
             (>= present::*i9f-ref-hits* 3))
  (error "present_i9f_refcache: expected O(1) negative refusal cache hits across repeated draws"))
