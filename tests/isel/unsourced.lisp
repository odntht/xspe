;;;; unsourced.lisp - (unsourced why) in isel: no plan of a case that reaches it, no host tile, the reason in the refusal.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; tests/core/unsisa.lisp's ISA as guest and as host. The decoder knows WHOLE; GUEST-PLANS refuses it with its reason;
;;;; PART, PART0 and VALUE are planned in the case a source gives, and the other is in the refusal as partial; STATE,
;;;; whose test no field decides, is refused. As a host each makes a tile only where the fields it fixes reach no
;;;; UNSOURCED: WHOLE, PART0 (its fields at 0) and STATE none. An UNSOURCED read as a value or dropped as no effect
;;;; (what an unknown function of the core package is) would plan WHOLE as nothing at cost 0.

(in-package :isel)

(format t "~A~%" (isa-listing 'isa.prb::prb (isa-encode 'isa.prb::prb 'isa.prb::whole :rd 3 :ra 1 :rb 2)))
(dolist (i (isa-insn-list 'isa.prb::prb))
  (let ((tl (insn-tile i)))
    (format t "host ~(~A~): ~:[no tile~;~:*~(~A~)~]~%" (insn-name i) (getf tl :body))))
(let ((sourced (remove-if-not (lambda (x) (member (getf x :op) '(isa.prb::plus isa.prb::minus))) (insn-tiles 'isa.prb::prb))))
  (setf (gethash 'isa.prb::prb *insn-tiles*) sourced))
(multiple-value-bind (plans refusals)
    (guest-plans 'isa.prb::prb (insn-host 'isa.prb::prb :memory '(:order :le :read le-mem :write le-store :address-width 32)))
  (dolist (p plans)
    (format t "guest ~(~A~):~{ ~(~A~)~}~%" (first p)
            (mapcar (lambda (v) (list (second v) (mapcar (lambda (w) (getf (rest w) :op)) (third v)))) (rest p))))
  (dolist (r refusals) (format t "refused ~(~A~): ~A~%" (first r) (second r))))
