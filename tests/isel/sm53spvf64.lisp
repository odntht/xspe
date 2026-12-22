;;;; sm53spvf64.lisp - SM53 Float64 (Wave 2) SPIR-V coverage and module emission (isel_sm53spv_f64).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Covers SM53 64-bit floating-point arithmetic, min/max, comparisons,
;;;; DFMA (relaxed and OpFmaKHR), MUFU RCP64H/RSQ64H (fn=6,7), F2F F64
;;;; conversions, and end-to-end SPIR-V module emission with OpCapability
;;;; Float64 and SignedZeroInfNanPreserve 64.
(in-package :isel)

(defparameter *isa* 'isa.nvsass::sm53)

(dolist (spec '((:spv-float-flush isa.nvsass::dadd-r)
                (:spv-float-flush isa.nvsass::dmul-r)
                (:spv-float-flush isa.nvsass::dmnmx-r)
                (:spv-float-flush isa.nvsass::dsetp-r)
                (:spv-float-flush isa.nvsass::dset-r)
                (:spv-float-flush-any isa.nvsass::dfma-r)
                (:spv-float-flush-fma isa.nvsass::dfma-r)))
  (let* ((h (first spec)) (name (second spec)) (host (isel-host h))
         (plans (cdr (assoc name (guest-search *isa* host :names (list name) :combine isa.nvsass::*sm53-modifier-sets*)))))
    (with-isel-host (host)
      (let ((ok 0) (n 0))
        (dolist (v plans)
          (multiple-value-bind (o m) (verify-guest-sampled *isa* host name v 8)
            (incf ok o) (incf n m)))
        (format t "~(~A~) on ~(~S~): ~D plans, verified ~D/~D~%" name h (length plans) ok n)))))

(let* ((host (isel-host :spv-float-any))
       (mufu (cdr (assoc 'isa.nvsass::mufu (guest-search *isa* host :names '(isa.nvsass::mufu)))))
       (base (find-if (lambda (v)
                        (and (third v)
                             (eql (cdr (assoc 'isa.nvsass::sat (fourth v))) 0)
                             (eql (cdr (assoc 'isa.nvsass::neg-a (fourth v))) 0)
                             (eql (cdr (assoc 'isa.nvsass::abs-a (fourth v))) 0)))
                      mufu)))
  (labels ((tree-has (x target)
             (or (equal x target)
                 (and (consp x) (or (tree-has (car x) target) (tree-has (cdr x) target))))))
    (let ((has-fn6 (and base (tree-has (third base) '(:f64 "OpFDiv"))))
          (has-fn7 (and base (tree-has (third base) '(:f64 (glsl "InverseSqrt"))))))
      (format t "mufu64h: fn6=~A fn7=~A~%" (if has-fn6 "yes" "no") (if has-fn7 "yes" "no")))))

(let* ((host (isel-host :spv-float))
       (f2f (cdr (assoc 'isa.nvsass::f2f-r (guest-search *isa* host :names '(isa.nvsass::f2f-r)))))
       (base (find-if (lambda (v)
                        (and (third v)
                             (every (lambda (f) (eql (cdr (assoc (car f) (fourth v))) 0))
                                    '((isa.nvsass::sat . 0) (isa.nvsass::abs-b . 0) (isa.nvsass::neg-b . 0)
                                      (isa.nvsass::ftz . 0) (isa.nvsass::int-rnd . 0)))))
                      f2f)))
  (with-isel-host (host)
    (dolist (pair '((2 3) (3 2) (1 3) (3 3)))
      (let ((vv (list (first base) (second base) (third base)
                      (append (fourth base)
                              (list (cons 'isa.nvsass::src-fmt (first pair))
                                    (cons 'isa.nvsass::dst-fmt (second pair))
                                    (cons 'isa.nvsass::rnd 0))))))
        (multiple-value-bind (ok n) (verify-guest-sampled *isa* host 'isa.nvsass::f2f-r vv 8)
          (format t "f2f-r (~D->~D) verified ~D/~D~%" (first pair) (second pair) ok n))))))

(define-spv-translator sm53spv-w2 :isa isa.nvsass::sm53
  :hosts (:spv-float-flush-any)
  :decode isa.nvsass::sm53-decode :guard isa.nvsass::sm53-guard :skip isa.nvsass::sm53-sched-p
  :combine isa.nvsass::*sm53-modifier-sets*
  :arrays ((isa.nvsass::*sm53-cb* :bank-words 16384 :set 1))
  :names (isa.nvsass::exit isa.nvsass::fadd-r isa.nvsass::flo-r isa.nvsass::bfi-r
          isa.nvsass::dadd-r isa.nvsass::dmul-r isa.nvsass::dfma-r isa.nvsass::dmnmx-r
          isa.nvsass::dset-r isa.nvsass::dsetp-r isa.nvsass::f2f-r isa.nvsass::mufu))

(let* ((x (make-sm53spv-w2-xl))
       (prog (isa.nvsass::sm53-program
              '((isa.nvsass::flo-r :rd 1 :rb 2)
                (isa.nvsass::bfi-r :rd 3 :ra 1 :rb 2 :rc 4)
                (isa.nvsass::fadd-r :rd 20 :ra 1 :rb 2 :ftz 1)
                (isa.nvsass::dadd-r :rd 4 :ra 0 :rb 2 :neg-a 1)
                (isa.nvsass::dmul-r :rd 6 :ra 4 :rb 2 :neg-a 1)
                (isa.nvsass::dfma-r :rd 8 :ra 4 :rb 6 :rc 2 :neg-b 1)
                (isa.nvsass::dmnmx-r :rd 10 :ra 4 :rb 6 :pred-s 7)
                (isa.nvsass::dsetp-r :pred-d 0 :pred-dn 1 :ra 4 :rb 6 :cmp 1 :pred-s 7)
                (isa.nvsass::dset-r :rd 12 :ra 4 :rb 6 :cmp 4 :bf 1 :pred-s 7)
                (isa.nvsass::f2f-r :rd 14 :rb 1 :src-fmt 2 :dst-fmt 3 :ftz 1)
                (isa.nvsass::mufu :rd 16 :ra 5 :fn 6)
                (isa.nvsass::mufu :rd 17 :ra 5 :fn 7)
                (isa.nvsass::exit)))))
  (loop for w across prog for i from 0 do (setf (aref (sm53spv-w2-code x) i) w))
  (let ((n (sm53spv-w2-translate x (length prog) 0 1))
        (has-f64 nil))
    (loop with at = 5 while (< at n)
          for w = (aref (sm53spv-w2-words x) at)
          for len = (ash w -16) for op = (logand w #xFFFF)
          do (when (and (= op 17) (= (aref (sm53spv-w2-words x) (+ at 1)) 10))
               (setq has-f64 t))
             (incf at len))
    (format t "sm53spv-w2: ok=~:[no~;yes~] why=~D floats=~D cap-f64=~:[no~;yes~]~%"
            (> n 0) (sm53spv-w2-why x) (sm53spv-w2-floats x) has-f64)))
