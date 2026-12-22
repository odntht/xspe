;; A guest's barrier in a build whose guest threads never run at once (no threads-host switch): an instruction that says
;; ORDER-ACCESSES itself is native and writes no host barrier (src/rec/guest.lisp, REC-INSN-ORDER), as the macro is
;; nothing in the interpreter there. One that does more than order accesses is no barrier. tests/rec/order.lisp has the
;; build whose threads do.
(in-package :rec)

(defun order-of (&rest body) (rec-insn-order (make-insn-info :name 'barrier :isa 'isa.spu::spu :body body)))
(format t "threads at once: ~:[no~;yes~]~%" (build-has :threads-host))
(format t "store-store: ~S~%" (order-of '(order-accesses :ss)))
(format t "by a field of the word: ~S~%"
        (order-of '(case (ldb (byte 2 21) insn) (1 (order-accesses :ll :ls :ss)) (t (order-accesses :ll :ls :ss :sl)))))
(format t "a barrier and a write: ~S~%" (order-of '(order-accesses :ss) '(setf (isa.spu::spu-pc cpu) 0)))
(format t "nothing at all: ~S~%" (order-of))
;; and in a build whose threads do run at once, a run in which they take turns (--deterministic): its blocks have none
(dolist (at-once '(1 0))
  (setq *guests-at-once* at-once *rec-pos* 0)
  (rec-emit-order 15)
  (format t "guest threads ~:[in turn~;at once~], a full barrier: ~D bytes~%" (= at-once 1) *rec-pos*))
