;;;; atomic.lisp - architectural atomicity facts on DEFINSN and cheapest guaranteed-atomic selection.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; Copyright 2026 the ScarletNX contributors
;;;;
;;;; Each ISA's instructions declare their guaranteed single-copy atomicity or
;;;; read-modify-write semantics directly on DEFINSN via (:atomic ...):
;;;;
;;;;   :op      :load :store :ll :sc :cas :swap :add :and :clr :or :xor :smax :smin :umax :umin
;;;;   :width   access width in bits (8, 16, 32, 64, 128)
;;;;   :align   minimum alignment in bytes for guaranteed atomicity (default: width / 8)
;;;;   :order   fixed memory order: :relaxed (default), :acquire, :release, :acq-rel, :seq-cst
;;;;   :fields  encoding bitfields controlling order: ((:acquire FIELD) (:release FIELD))
;;;;   :rcsc    T when acquire+release fields (or :seq-cst) give RCsc sequential consistency
;;;;   :when    optional model feature keyword (or list) required for the guarantee (e.g. :lse2)
;;;;   :cost    relative cost when no cost model is given (plain load/store 1, RMW/CAS 2, LL/SC 3)
;;;;   :ref     specification citation string (docs/refs.md)
;;;;
;;;; ATOMIC-STRATEGY derives how a host ISA implements a requested atomic access
;;;; at the lowest price: a direct guaranteed-atomic instruction (or :clr with
;;;; inverted operand for :and), a same-width LL/SC pair, or a wider-container
;;;; subword LL/SC loop, together with the required ordering fields and fences.

(in-package :core)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun insn-atomic (insn)
    "the :atomic fact plist declared on INSN, or nil"
    (getf (insn-props insn) :atomic))

  (defun atomic-spec-align (spec)
    "required alignment in bytes for atomic SPEC (natural alignment when omitted)"
    (or (getf spec :align) (floor (getf spec :width) 8)))

  (defun atomic-spec-cost (spec)
    "default relative cost of atomic SPEC when no host cost function is supplied"
    (or (getf spec :cost)
        (case (getf spec :op)
          ((:load :store) 1)
          ((:ll :sc) 3)
          (t 2))))

  (defun atomic-when-ok-p (isa spec features)
    "true when SPEC's :when feature requirement holds under FEATURES (:model queries ISA's active model)"
    (let ((need (getf spec :when)))
      (if (null need)
          t
          (let ((reqs (if (listp need) need (list need))))
            (cond ((eq features :model)
                   (let ((m (isa-model isa nil)))
                     (and m (model-has-all m reqs))))
                  ((eq features :all) t)
                  (t (every (lambda (f) (member f features)) reqs)))))))

  (defun atomic-field-kw (sym)
    (intern (symbol-name sym) :keyword))

  (defun atomic-order-satisfies-p (have want)
    "true when fixed memory order HAVE is at least as strong as WANT"
    (ecase want
      (:relaxed t)
      (:acquire (member have '(:acquire :acq-rel :seq-cst)))
      (:release (member have '(:release :acq-rel :seq-cst)))
      (:acq-rel (member have '(:acq-rel :seq-cst)))
      (:seq-cst (eq have :seq-cst))))

  (defun atomic-order-fields (spec want-order)
    "-> (values ok field-plist) when SPEC can satisfy WANT-ORDER directly"
    (let ((fields (getf spec :fields)))
      (if fields
          (let* ((af (second (assoc :acquire fields)))
                 (rf (second (assoc :release fields)))
                 (ak (and af (atomic-field-kw af)))
                 (rk (and rf (atomic-field-kw rf))))
            (ecase want-order
              (:relaxed (values t (append (when ak (list ak 0)) (when rk (list rk 0)))))
              (:acquire (if ak (values t (append (list ak 1) (when rk (list rk 0)))) (values nil nil)))
              (:release (if rk (values t (append (when ak (list ak 0)) (list rk 1))) (values nil nil)))
              (:acq-rel (if (and ak rk) (values t (list ak 1 rk 1)) (values nil nil)))
              (:seq-cst (if (and ak rk (getf spec :rcsc)) (values t (list ak 1 rk 1)) (values nil nil)))))
          (let ((have (or (getf spec :order) :relaxed)))
            (if (atomic-order-satisfies-p have want-order)
                (values t nil)
                (values nil nil))))))

  (defun isa-atomic-insns (isa &key op width align (order :relaxed) (features :model) cost-fn)
    "all instructions of ISA whose :atomic fact satisfies OP, WIDTH, ALIGN, ORDER and FEATURES,
     returned as ((insn fields cost spec) ...) sorted by ascending cost then instruction index"
    (let ((req-align (or align (and width (floor width 8))))
          (out nil))
      (dolist (insn (isa-insn-list isa))
        (let ((spec (insn-atomic insn)))
          (when (and spec
                     (or (null op) (eq (getf spec :op) op))
                     (or (null width) (eql (getf spec :width) width))
                     (or (null req-align) (<= (atomic-spec-align spec) req-align))
                     (atomic-when-ok-p isa spec features))
            (multiple-value-bind (ok fvals) (atomic-order-fields spec order)
              (when ok
                (let ((c (if cost-fn (funcall cost-fn insn spec) (atomic-spec-cost spec))))
                  (push (list insn fvals c spec) out)))))))
      (sort out (lambda (a b)
                  (if (/= (third a) (third b))
                      (< (third a) (third b))
                      (< (insn-index (first a)) (insn-index (first b))))))))

  (defun choose-atomic-insn (isa &key op width align (order :relaxed) (features :model) cost-fn)
    "cheapest instruction of ISA satisfying OP, WIDTH, ALIGN, ORDER and FEATURES -> (values insn fields spec)"
    (let ((hit (first (isa-atomic-insns isa :op op :width width :align align :order order
                                        :features features :cost-fn cost-fn))))
      (when hit (values (first hit) (second hit) (fourth hit)))))

  (defun atomic-ll-sc-pair (isa width align order features cost-fn)
    "find the best LL/SC pair of ISA at WIDTH for ORDER -> (values ll ll-f sc sc-f fence)"
    ;; Prefer RCsc LL/SC when seq-cst is requested and supported (e.g. RV64A lr.aqrl/sc.aqrl),
    ;; then acquire LL + release SC (needs trailing fence for seq-cst, e.g. A64 ldaxr/stlxr),
    ;; then relaxed LL/SC (needs full fences around loop, e.g. PPC64 lwarx/stwcx.).
    (let ((trials (ecase order
                    (:relaxed '((:relaxed :relaxed nil)))
                    (:acquire '((:acquire :relaxed nil) (:relaxed :relaxed :after)))
                    (:release '((:relaxed :release nil) (:relaxed :relaxed :before)))
                    (:acq-rel '((:acquire :release nil) (:relaxed :relaxed :both)))
                    (:seq-cst '((:seq-cst :seq-cst nil) (:acquire :release :after) (:relaxed :relaxed :both))))))
      (dolist (tr trials (values nil nil nil nil nil))
        (multiple-value-bind (ll ll-f)
            (choose-atomic-insn isa :op :ll :width width :align align :order (first tr)
                                :features features :cost-fn cost-fn)
          (when ll
            (multiple-value-bind (sc sc-f)
                (choose-atomic-insn isa :op :sc :width width :align align :order (second tr)
                                    :features features :cost-fn cost-fn)
              (when sc
                (return-from atomic-ll-sc-pair (values ll ll-f sc sc-f (third tr))))))))))

  (defun atomic-strategy (isa &key op width align (order :seq-cst) (features :model) cost-fn)
    "derive the lowest-cost guaranteed-atomic implementation strategy on ISA for OP at WIDTH:
       (:kind :direct :insn I :fields F :spec S :fence KIND)
       (:kind :direct-clr :insn I :fields F :spec S :fence KIND)     ; :and via inverted :clr
       (:kind :ll-sc :width W :ll I1 :ll-fields F1 :sc I2 :sc-fields F2 :fence KIND)
       (:kind :subword-ll-sc :width W :ll I1 :ll-fields F1 :sc I2 :sc-fields F2 :fence KIND)
     or nil when ISA declares no guaranteed-atomic mechanism covering WIDTH"
    (let ((eff-align (or align (floor width 8))))
      ;; 1. Direct single instruction at requested order
      (multiple-value-bind (insn fvals spec)
          (choose-atomic-insn isa :op op :width width :align eff-align :order order
                              :features features :cost-fn cost-fn)
        (when insn
          (return-from atomic-strategy
            (list :kind :direct :insn insn :fields fvals :spec spec :fence nil))))
      ;; 2. Direct :clr (and-not) for :and at requested order
      (when (eq op :and)
        (multiple-value-bind (insn fvals spec)
            (choose-atomic-insn isa :op :clr :width width :align eff-align :order order
                                :features features :cost-fn cost-fn)
          (when insn
            (return-from atomic-strategy
              (list :kind :direct-clr :insn insn :fields fvals :spec spec :fence nil)))))
      ;; 3. Plain single-copy atomic load/store + barrier when ordering exceeds the instruction's own
      (when (member op '(:load :store))
        (multiple-value-bind (insn fvals spec)
            (choose-atomic-insn isa :op op :width width :align eff-align :order :relaxed
                                :features features :cost-fn cost-fn)
          (when insn
            (return-from atomic-strategy
              (list :kind :direct :insn insn :fields fvals :spec spec :fence order)))))
      ;; 4. Same-width LL/SC pair
      (multiple-value-bind (ll ll-f sc sc-f fence)
          (atomic-ll-sc-pair isa width eff-align order features cost-fn)
        (when ll
          (return-from atomic-strategy
            (list :kind :ll-sc :width width :ll ll :ll-fields ll-f :sc sc :sc-fields sc-f :fence fence))))
      ;; 5. Wider-container subword LL/SC (e.g. 8/16-bit via aligned 32-bit container)
      (dolist (cw '(32 64) nil)
        (when (> cw width)
          (multiple-value-bind (ll ll-f sc sc-f fence)
              (atomic-ll-sc-pair isa cw (floor cw 8) order features cost-fn)
            (when ll
              (return-from atomic-strategy
                (list :kind :subword-ll-sc :width cw :ll ll :ll-fields ll-f
                      :sc sc :sc-fields sc-f :fence fence)))))))))
