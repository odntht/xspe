;;;; vux86.lisp - VU-UPPER -> x86-64: the auto pair, every instruction searched, sampled and proved (autopair.lisp).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The PS2 vector units' upper instructions (src/isa/vu/micro.lisp) as a guest and x86-64 as a host.
;;;; VF and ACC are 128-bit registers (src/isa/vu/state.lisp), an FMAC operation a map of their lanes
;;;; (VU-FMAC), its arithmetic the EE's (src/isa/mips/eefloat.lisp's -FORM macros). Its plans are the auto
;;;; pair's: no list, each variant checked on samples and proved by SAT.

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(vu-x86-search vu-x86-tilings vu-x86-tilings-of verify-vu-x86 prove-vu-variant print-vu-x86
            print-vu-x86-proofs))

  (defvar *vu-x86-tilings* nil
    "VU-X86-TILINGS, once known (a test sets it to the plans of some instructions alone)")

  (defun vu-x86-search (&optional names (strategy :cover) &key (part 0) (parts 1))
    "VU-UPPER -> x86-64 variants via the generic DEFINSN front (GUEST-SEARCH)"
    (guest-search 'isa.vu::vu-upper (isel-host :x86) :names names :strategy strategy
                  :seeds (guest-seeds 'isa.vu::vu-upper) :part part :parts parts))

  (defun vu-x86-tilings ()
    "the recompiler's plans: the auto pair's (VUX86-PLANS, below), kept once in a run of ctil"
    (or *vu-x86-tilings* (setq *vu-x86-tilings* (vux86-plans))))

  (defun vu-x86-tilings-of (&optional names)
    "VU-X86-TILINGS, or with NAMES the plans of those instructions alone, through the build's search
     cache too (PAIR-SEARCH): a test that asks for them again, or runs again on the same inputs, reads
     them back instead of searching again"
    (if names
        (pair-search (format nil "VU-UPPER -> x86-64:~{ ~(~A~)~}" names) (lambda () (vu-x86-search names)))
        (vu-x86-tilings)))

  (defun verify-vu-x86 (name variant samples)
    (verify-guest-variant 'isa.vu::vu-upper (isel-host :x86) name variant samples))

  (defun prove-vu-variant (name variant)
    (prove-guest-variant 'isa.vu::vu-upper (isel-host :x86) name variant))

  (defun print-vu-x86 (&optional (samples 0) names)
    "the plans of NAMES, or of every VU-UPPER instruction (one with none named among those not native:
     the auto pair's plans list only the planned)"
    (print-guest-tilings 'isa.vu::vu-upper (isel-host :x86)
                         (if names
                             (vu-x86-tilings-of names)
                             (let ((plans (vu-x86-tilings)))
                               (loop for i in (isa-insn-list 'isa.vu::vu-upper)
                                     collect (or (assoc (insn-name i) plans) (list (insn-name i))))))
                         :samples samples))

  (defun print-vu-x86-proofs (&optional names)
    (print-guest-proofs "vu-upper -> x86-64" 'isa.vu::vu-upper (isel-host :x86)
                        (vu-x86-tilings-of names))))

;; the recompiler's plans with no list; a kit searches them ahead (cmake/pairplans.cmake)
(define-auto-pair "vux86" :guest isa.vu::vu-upper :host :x86 :var *vux86-auto*)
