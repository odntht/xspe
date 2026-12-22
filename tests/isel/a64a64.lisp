;;;; a64a64.lisp - A64 on the A64 table (the zero-file auto pair a64a64, cmake/pairplans.cmake): the wide space in
;;;; the host's accesses, a sample of the plans checked on samples and proved, NZCV kept lazy, mutants refuted.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The guest and the host are one ISA, but the guest's memory is the wide space (DEFMEM :space 39) at membase,
;;;; its registers the state's slots or the map's host registers, and its NZCV the state's: a plan is the host's
;;;; tiles around those, as on x86-64 (isel_a64x86). The sample is isel_a64x86's first group, the instructions
;;;; the recompiler took first; every A64 instruction is isel_a64a64auto_0 to _15's.

(in-package :isel)

(defparameter *a64-a64-sample*
  '(isa.a64::ldr-64-uimm isa.a64::ldrb-uimm isa.a64::ldrsw-uimm isa.a64::ldr-64-post
    isa.a64::str-64-uimm isa.a64::str-32-uimm isa.a64::strb-uimm
    isa.a64::add-addsub-imm-64 isa.a64::orr-log-shift-64 isa.a64::movz-64 isa.a64::movk-64
    isa.a64::ands-log-shift-64 isa.a64::cbz-64 isa.a64::tbz isa.a64::b-uncond isa.a64::b-cond
    isa.a64::csel-64))

(defun show (what r)
  (let ((*print-pretty* nil))
    (format t "~A: ~(~A~)~%" what (car r))))

;; 1. The wide space: the guest's address taken to the space's 39 bits, the host's access at the space's base
;;    (A64-SMEM :wide, src/isel/a64vec.lisp); its bytes are not the flat memory's.
(show "a load in the wide space is the host's at the masked address"
      (prove-same '(wmem-read 64 (ldb (byte 39 0) (+ (:reg a) 8)))
                  '(a64-smem 64 (logand (wrap 64 (+ (:reg a) 8)) #x7FFFFFFFFF) :wide)))
(show "the same without the mask (false)"
      (prove-same '(wmem-read 64 (ldb (byte 39 0) (:reg a))) '(a64-smem 64 (wrap 64 (:reg a)) :wide)))
(show "the wide space is not the flat memory (false)"
      (prove-same '(wmem-read 8 (wrap 32 (:reg a))) '(le-mem 8 (wrap 32 (:reg a)))))
(show "a store in the wide space"
      (prove-store-same '(wmem-write 32 (ldb (byte 39 0) (:reg a)) (:reg b))
                        '(a64-sstore 32 (wrap 39 (:reg a)) (wrap 32 (:reg b)) :wide)))

;; 2. The sample's plans: 8 samples each, every write proved, then 32 samples of every variant (a plan proved
;;    against effects that are not the instruction's fails its samples). The search is kept in the build's
;;    search cache (PAIR-SEARCH).
(defparameter *a64-a64-tilings*
  (pair-search "A64 -> A64, isel_a64a64's instructions"
               (lambda () (auto-pair-search 'isa.a64::a64 :a64 :names *a64-a64-sample*))))
(print-guest-tilings 'isa.a64::a64 (isel-host :a64) *a64-a64-tilings* :samples 8)
(print-guest-proofs "a64 -> a64" 'isa.a64::a64 (isel-host :a64) *a64-a64-tilings*)
(let ((n 0) (bad 0))
  (dolist (x *a64-a64-tilings*)
    (dolist (v (cdr x))
      (incf n)
      (multiple-value-bind (ok k) (verify-guest-sampled 'isa.a64::a64 (isel-host :a64) (car x) v 32)
        (unless (= ok k)
          (incf bad)
          (format t "~(~A~) fails ~D of ~D samples~%" (car x) (- k ok) k)))))
  (format t "a64 -> a64: ~D variants, ~D fail a sample~%" n bad))

;; 3. NZCV stays lazy: a variant with its flags dead keeps only its other writes.
(let ((isa 'isa.a64::a64) (host (isel-host :a64)) (*print-pretty* nil))
  (dolist (v (cdr (assoc 'isa.a64::ands-log-shift-64 *a64-a64-tilings*)))
    (let ((dead (variant-for-live-flags isa host v nil)))
      (format t "ands when~{ ~S~}: cost ~D with NZCV live, ~D dead (writes left:~{ ~S~})~%"
              (subseq (second v) 0 (min 3 (length (second v)))) (first v) (first dead) (mapcar #'car (third dead))))))

;; 4. Mutants: one instruction's plan against another's meaning must be refuted.
(dolist (m '((isa.a64::ldr-64-uimm . isa.a64::ldrsw-uimm) (isa.a64::str-64-uimm . isa.a64::str-32-uimm)
             (isa.a64::cbz-64 . isa.a64::cbnz-64) (isa.a64::movz-64 . isa.a64::movk-64)))
  (let ((v (second (assoc (car m) *a64-a64-tilings*))))
    (format t "~(~A~)'s plan as ~(~A~): ~(~A~)~%" (car m) (cdr m)
            (if v (car (prove-guest-variant 'isa.a64::a64 (isel-host :a64) (cdr m) v)) "no plan"))))
