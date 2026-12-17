;;;; spua64.lisp - SPU -> A64: the auto pair, every instruction searched, sampled and proved (autopair.lisp).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The SPU (src/isa/spu) as a guest and A64 as a host (a64.lisp, a64vec.lisp), the derived NEON/FP
;;;; counterpart of spux86.lisp. Its plans are the auto pair's: no list, each variant checked on samples
;;;; and proved by SAT. Its seed, the FPSCR's double-precision rounding modes (bits 104-107, 0 at reset:
;;;; round to nearest even), comes from the description (GUEST-SEEDS, seeds.lisp). It searches with :best
;;;; (each case's cheapest proved plan of the cover, the e-graph and enumeration: BEST-SEARCH-VARIANTS).
;;;; Each instruction's clock is an hour (DEFINE-AUTO-PAIR :limit 3600, matching spux86.lisp).

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(spu-a64-search spu-a64-tilings spu-a64-tilings-of verify-spu-a64
            prove-spu-a64-variant prove-spu-a64 print-spu-a64 print-spu-a64-proofs))

  (defvar *spu-a64-tilings* nil
    "SPU-A64-TILINGS, once known (a test sets it to the plans of some instructions alone)")

  (defun spu-a64-search (&optional names (strategy :best) &key (part 0) (parts 1))
    "SPU -> A64 variants via the generic DEFINSN front (GUEST-SEARCH), under the SPU's seeds"
    (guest-search 'isa.spu::spu (isel-host :a64) :names names :strategy strategy
                  :seeds (guest-seeds 'isa.spu::spu) :part part :parts parts))

  (defun spu-a64-tilings ()
    "the recompiler's plans: the auto pair's (SPUA64-PLANS, below), kept once in a run of ctil"
    (or *spu-a64-tilings* (setq *spu-a64-tilings* (spua64-plans))))

  (defun spu-a64-tilings-of (&optional names)
    "SPU-A64-TILINGS, or with NAMES the plans of those instructions alone, through the build's search
     cache too (PAIR-SEARCH): a test that asks for them again, or runs again on the same inputs, reads
     them back instead of searching again"
    (if names
        (pair-search (format nil "SPU -> A64:~{ ~(~A~)~}" names) (lambda () (spu-a64-search names)))
        (spu-a64-tilings)))

  (defun verify-spu-a64 (name variant samples)
    (verify-guest-variant 'isa.spu::spu (isel-host :a64) name variant samples))

  (defun prove-spu-a64-variant (name variant)
    (prove-guest-variant 'isa.spu::spu (isel-host :a64) name variant))

  (defun prove-spu-a64 (&optional (tilings (spu-a64-tilings)))
    (prove-guest-tilings 'isa.spu::spu (isel-host :a64) tilings))

  (defun print-spu-a64 (&optional (samples 0) names)
    "the plans of NAMES, or of every SPU instruction (one with none named among those not native: the auto
     pair's plans list only the planned)"
    (print-guest-tilings 'isa.spu::spu (isel-host :a64)
                         (if names
                             (spu-a64-tilings-of names)
                             (let ((plans (spu-a64-tilings)))
                               (loop for i in (isa-insn-list 'isa.spu::spu)
                                     collect (or (assoc (insn-name i) plans) (list (insn-name i))))))
                         :samples samples))

  (defun print-spu-a64-proofs (&optional names)
    (print-guest-proofs "spu -> a64" 'isa.spu::spu (isel-host :a64)
                        (spu-a64-tilings-of names))))

;; the recompiler's plans with no list; a kit searches them ahead (cmake/pairplans.cmake)
(define-auto-pair "spua64" :guest isa.spu::spu :host :a64 :var *spua64-auto* :strategy :best :limit 3600)
