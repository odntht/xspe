;;;; unsisa.lisp - prb, a small ISA with instructions no source describes, whole or in part (UNSOURCED, docs/norm.md, topic 6).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :isa.prb (:use :cl :core))
(in-package :isa.prb)

(defstruct (prb (:conc-name prb-))
  (gpr (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0) :type (simple-array (unsigned-byte 32) (8))))

(defisa prb :width 16 :endian :little :state prb)
(defregs prb (gpr :count 8 :width 32 :role :gpr))

(definsn prb plus "0001 rd:3 ra:3 rb:3 ..." (set-reg gpr rd (wrap 32 (+ (reg gpr ra) (reg gpr rb)))))
(definsn prb minus "0010 rd:3 ra:3 rb:3 ..." (set-reg gpr rd (wrap 32 (- (reg gpr ra) (reg gpr rb)))))
;; no source for the instruction
(definsn prb whole "0100 rd:3 ra:3 rb:3 ..." (unsourced "[KEY]: name and encoding only"))
;; no source for M 1; for M 0; for M 1's value alone
(definsn prb part "0110 rd:3 ra:3 rb:3 m:1 .."
  (if (= m 1) (unsourced "[KEY]: what M 1 does is not said") (set-reg gpr rd (wrap 32 (- (reg gpr ra) (reg gpr rb))))))
(definsn prb part0 "0111 rd:3 ra:3 rb:3 m:1 .."
  (if (= m 0) (unsourced "[KEY]: what M 0 does is not said") (set-reg gpr rd (wrap 32 (- (reg gpr ra) (reg gpr rb))))))
(definsn prb value "1000 rd:3 ra:3 rb:3 m:1 .."
  (set-reg gpr rd (if (= m 1) (unsourced "[KEY]: M 1's value is not said") (wrap 32 (- (reg gpr ra) (reg gpr rb))))))
;; no source where a register is 0: no case of the fields is free of it
(definsn prb state "1001 rd:3 ra:3 rb:3 ..."
  (set-reg gpr rd (if (= (reg gpr rb) 0) (unsourced "[KEY]: what 0 gives is not said") (wrap 32 (- (reg gpr ra) (reg gpr rb))))))

(define-executor prb-execute prb)
