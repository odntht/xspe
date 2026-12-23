;;;; vuplans.lisp - the VU1 tests' plans (VU-UPPER and VU-LOWER -> x86-64, the auto pair "vux86"), searched in parts ahead.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Loaded right after the pair (XSPE_ISEL_VUX86) by isel_vux86, rec_vu1_x86, rec_bytes_vu1 and rec_spillsat_vu1,
;;;; and by their search fixtures (tests/rec/tests.cmake), one part of the upper's search each: a test finds the
;;;; parts' plans in the search cache under the same %input-digest keys, and none searches, samples and proves
;;;; every upper instruction in one process. The lower's search is one part, short, and runs where no fixture
;;;; ran it. The pair has two guest ISAs (its :GUESTS, cmake/pairplans.cmake): its plans are each ISA's, the ISA
;;;; second in each entry, as DEFINE-AUTO-PAIR keeps them.

(in-package :isel)

(defvar *vux86-upper* nil "the upper's plans and refusals: (plans . refusals)")
(defvar *vux86-lower* nil "the lower's plans and refusals: (plans . refusals)")

;; the uppers searched, nil: all (vuflags.lisp, where it is loaded, names a few)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun vuplans-few () (and (boundp '*vuplans-few*) (symbol-value '*vuplans-few*))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (when (run-sharded-plans
         (list (list :key "vux86" :what "vu-upper -> x86, every instruction" :isa 'isa.vu::vu-upper :parts (if (vuplans-few) 4 16) :auto t
                     :var '*vux86-upper* :limit 3600
                     :search (lambda (part parts cache-file)
                               (auto-pair-plans "vu-upper -> x86, every instruction" 'isa.vu::vu-upper
                                                (isel-host :x86) :part part :parts parts :limit 3600
                                                :names (vuplans-few) :cache-file cache-file)))
               (list :key "vux86-lower" :what "vu-lower -> x86, every instruction" :isa 'isa.vu::vu-lower :parts 1
                     :auto t :var '*vux86-lower* :limit 3600
                     :search (lambda (part parts cache-file)
                               (auto-pair-plans "vu-lower -> x86, every instruction" 'isa.vu::vu-lower
                                                (isel-host :x86) :part part :parts parts :limit 3600
                                                :cache-file cache-file)))))
    (let ((isas '(isa.vu::vu-upper isa.vu::vu-lower)))
      (flet ((tag (g entries) (mapcar (lambda (e) (list* (first e) g (cdr e))) entries)))
        (setq *vux86-auto*
              (cons (sort-multi-plans-by-insn isas (append (tag (first isas) (car *vux86-upper*))
                                                           (tag (second isas) (car *vux86-lower*))))
                    (sort-multi-plans-by-insn isas (append (tag (first isas) (cdr *vux86-upper*))
                                                           (tag (second isas) (cdr *vux86-lower*))))))))))
