;;;; spua64.lisp - SPU -> A64: auto pair over front.lisp and derived A64 NEON/FP tiles (autopair.lisp).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(spu-a64-search spu-a64-tilings spu-a64-tilings-of verify-spu-a64
            prove-spu-a64-variant prove-spu-a64 print-spu-a64 print-spu-a64-proofs))

  (defvar *spu-a64-tilings* nil "precomputed or cached SPU -> A64 plans when set in this process")

  (defun spu-a64-search (&optional names (strategy :best) &key (part 0) (parts 1))
    "SPU -> A64 variants via GUEST-SEARCH under SPU's derived seeds (GUEST-SEEDS)"
    (guest-search 'isa.spu::spu (isel-host :a64) :names names :strategy strategy
                  :seeds (guest-seeds 'isa.spu::spu) :part part :parts parts))

  (defun spu-a64-tilings ()
    "the recompiler's auto-pair plans (SPUA64-PLANS), cached in *SPU-A64-TILINGS*"
    (or *spu-a64-tilings* (setq *spu-a64-tilings* (spua64-plans))))

  (defun spu-a64-tilings-of (&optional names)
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
    (print-guest-tilings 'isa.spu::spu (isel-host :a64)
                         (if names (spu-a64-tilings-of names)
                             (loop with p = (spu-a64-tilings) for i in (isa-insn-list 'isa.spu::spu)
                                   collect (or (assoc (insn-name i) p) (list (insn-name i)))))
                         :samples samples))

  (defun print-spu-a64-proofs (&optional names)
    (print-guest-proofs "spu -> a64" 'isa.spu::spu (isel-host :a64) (spu-a64-tilings-of names))))

(define-auto-pair "spua64" :guest isa.spu::spu :host :a64 :var *spua64-auto* :strategy :best :limit 3600)
