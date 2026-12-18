;;;; vuplans.lisp - the VU1 tests' plans (VU-UPPER -> x86-64, the auto pair "vux86"), searched in parts ahead.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Loaded right after the pair (XSPE_ISEL_VUX86) by isel_vux86, rec_vu1_x86, rec_bytes_vu1 and rec_spillsat_vu1,
;;;; and by their search fixtures (tests/rec/tests.cmake), one part of the auto pair's search each: a test finds
;;;; the parts' plans in the search cache under the same %input-digest keys, and none searches, samples and
;;;; proves every instruction of the pair in one process.

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (run-sharded-plans
   (list (list :key "vux86" :what "vu-upper -> x86, every instruction" :isa 'isa.vu::vu-upper :parts 16 :auto t
               :var '*vux86-auto*
               :search (lambda (part parts cache-file)
                         (auto-pair-plans "vu-upper -> x86, every instruction" 'isa.vu::vu-upper (isel-host :x86)
                                          :part part :parts parts :cache-file cache-file))))))
