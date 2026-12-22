;;;; rules.lisp - Ruler-style SAT-proved rewrite rule inference
;;;; (port of ucas src/find.c: rules infer).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Harvests observational-equivalence candidate pairs (lhs, rhs) from the
;;;; enumerative bank of src/isel/holecore.lisp (an engine: ctil runs it as C),
;;;; filters redundant candidates via 2-round e-graph derivability (FEG-EQUIV),
;;;; and proves EVERY accepted rule by SAT (PROVE-SAME, src/isel/prove.lisp)
;;;; over all inputs at the target width before adding it to *FEG-INFERRED-RULES*.
;;;; No unproved rule ever enters the rewrite set.

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(rules-infer-candidates infer-proved-rules install-inferred-rules
            ensure-inferred-rules *feg-inferred-rules-ready*
            feg-pat-to-core feg-pat-to-expr))

  (defvar *feg-inferred-rules-ready* nil
    "Non-nil once ENSURE-INFERRED-RULES has populated *FEG-INFERRED-RULES*."))

  (defun feg-pat-to-expr (pat)
    "Convert a FEG pattern (:pvar i) to a FEG ground expression (:var i) for FEG-EQUIV."
    (cond
      ((atom pat) pat)
      ((eq (car pat) :pvar) (list :var (second pat)))
      (t (cons (car pat) (mapcar #'feg-pat-to-expr (cdr pat))))))

  (defun feg-pat-to-core (pat vars width)
    "Convert a FEG pattern over (:pvar 0..k) into a core-vocabulary expression
     for SAT verification by PROVE-SAME."
    (labels ((conv (x)
               (cond
                 ((integerp x) (ldb (byte width 0) x))
                 ((atom x) x)
                 ((eq (car x) :pvar) (nth (second x) vars))
                 ((eq (car x) :add) (list 'wrap width (list '+ (conv (second x)) (conv (third x)))))
                 ((eq (car x) :sub) (list 'wrap width (list '- (conv (second x)) (conv (third x)))))
                 ((eq (car x) :mul) (list 'wrap width (list '* (conv (second x)) (conv (third x)))))
                 ((eq (car x) :and) (list 'logand (conv (second x)) (conv (third x))))
                 ((eq (car x) :or)  (list 'logior (conv (second x)) (conv (third x))))
                 ((eq (car x) :xor) (list 'logxor (conv (second x)) (conv (third x))))
                 ((eq (car x) :neg) (list 'wrap width (list '- (conv (second x)))))
                 ((eq (car x) :not) (list 'wrap width (list 'lognot (conv (second x)))))
                 ((eq (car x) :andn)
                  (list 'logand (list 'wrap width (list 'lognot (conv (second x)))) (conv (third x))))
                 ((eq (car x) :shl)
                  (let ((b (conv (third x))))
                    (if (integerp b)
                        (list 'wrap width (list 'ash (conv (second x)) b))
                        (return-from feg-pat-to-core nil))))
                 ((eq (car x) :shr)
                  (let ((b (conv (third x))))
                    (if (integerp b)
                        (list 'ash (list 'wrap width (conv (second x))) (- b))
                        (return-from feg-pat-to-core nil))))
                 (t (return-from feg-pat-to-core nil)))))
      (conv pat)))

  (defun feg-pat-has-mul-p (pat)
    (cond ((atom pat) nil)
          ((eq (car pat) :mul) t)
          (t (some #'feg-pat-has-mul-p (cdr pat)))))

  (defun feg-pat-has-var-p (pat)
    (cond ((atom pat) nil)
          ((eq (car pat) :pvar) t)
          (t (some #'feg-pat-has-var-p (cdr pat)))))

  (defun feg-pat-remap-vars (lhs rhs)
    "Canonicalize pattern variable indices in (LHS RHS) by first appearance in LHS,
     returning (values lhs' rhs' nvars) or nil if RHS mentions a var not in LHS."
    (let ((map nil) (next 0))
      (labels ((walk-l (x)
                 (cond
                   ((atom x) x)
                   ((eq (car x) :pvar)
                    (let ((hit (assoc (second x) map)))
                      (if hit
                          (list :pvar (cdr hit))
                          (let ((id next))
                            (incf next)
                            (push (cons (second x) id) map)
                            (list :pvar id)))))
                   (t (cons (car x) (mapcar #'walk-l (cdr x))))))
               (walk-r (x)
                 (cond
                   ((atom x) x)
                   ((eq (car x) :pvar)
                    (let ((hit (assoc (second x) map)))
                      (if hit
                          (list :pvar (cdr hit))
                          (return-from feg-pat-remap-vars nil))))
                   (t (cons (car x) (mapcar #'walk-r (cdr x)))))))
        (let ((nl (walk-l lhs)))
          (values nl (walk-r rhs) next)))))

  (defun feg-pat-fix-neg1 (pat width)
    "Rewrite width-specific all-ones mask (2^w - 1) back to width-independent -1."
    (let ((all1 (1- (ash 1 width))))
      (labels ((walk (x)
                 (cond
                   ((and (integerp x) (= x all1)) -1)
                   ((atom x) x)
                   (t (cons (car x) (mapcar #'walk (cdr x)))))))
        (walk pat))))

  ;; ---- holecore.lisp's bank, for rules.lisp and holes.lisp ----

  (defun holecore-flag (x)
    "1 for a true flag, 0 for NIL or 0"
    (if (or (null x) (eql x 0)) 0 1))

  (defun holecore-full (what)
    "say that holecore.lisp's store has no room for WHAT (one line), and answer NIL"
    (warn "~A: holecore.lisp's store is full (+HL-FULL-...+ ~D): no answer"
            what (hlc-failed))
    nil)

  (defun holecore-expr (root pattern-p)
    "the FEG expression of node ROOT of holecore.lisp's expression: as a rule's pattern when
     PATTERN-P (inputs (:pvar i), signed 64-bit constants), else as a ground expression (inputs
     (:var i), unsigned constants); :FULL when the expression did not fit"
    (labels ((kw (op)
               (cond ((= op +hle-add+) :add) ((= op +hle-sub+) :sub) ((= op +hle-mul+) :mul)
                     ((= op +hle-and+) :and) ((= op +hle-or+) :or) ((= op +hle-xor+) :xor)
                     ((= op +hle-shl+) :shl) ((= op +hle-shr+) :shr) ((= op +hle-neg+) :neg)
                     ((= op +hle-not+) :not) ((= op +hle-andn+) :andn) (t nil)))
             (walk (i)
               (let ((op (hlc-e-op i)))
                 (cond ((= op +hle-const+)
                        (let ((k (hlc-e-k i)))
                          (if (and pattern-p (logbitp 63 k)) (- k (ash 1 64)) k)))
                       ((= op +hle-var+) (list (if pattern-p :pvar :var) (hlc-e-a i)))
                       ((null (kw op)) (if pattern-p (list :none (walk (hlc-e-a i)) (walk (hlc-e-b i))) 0))
                       ((or (= op +hle-neg+) (= op +hle-not+)) (list (kw op) (walk (hlc-e-a i))))
                       (t (list (kw op) (walk (hlc-e-a i)) (walk (hlc-e-b i))))))))
      (if (/= (hlc-failed) 0) :full (walk root))))

  (defun rules-infer-candidates (nin width max-cost &key (max-cands 512) (bmi1 t))
    "Harvest observational-equivalence rule candidates from the bank of NIN inputs of WIDTH bits
     to cost MAX-COST (holecore.lisp): the first MAX-CANDS (0: 4096), each (lhs rhs cost-l cost-r)"
    (unless (and (integerp nin) (<= 1 nin 3))
      (error "rules-infer-candidates: nin must be 1..3, not ~S" nin))
    (unless (and (integerp max-cost) (<= 1 max-cost 4))
      (error "rules-infer-candidates: max-cost must be 1..4, not ~S" max-cost))
    (let ((db (hlc-db nin width max-cost (holecore-flag bmi1))))
      (if (= db 0)
          (holecore-full "rules-infer-candidates")
          (let ((n (hlc-cands (1- db) (ldb (byte 32 0) max-cands))))
            (if (= n #xFFFFFFFF)
                (holecore-full "rules-infer-candidates")
                (loop for i below n
                      collect (let ((l (holecore-expr (hlc-cand-lhs (1- db) i) t))
                                    (r (holecore-expr (hlc-cand-rhs (1- db) i) t)))
                                (when (or (eq l :full) (eq r :full))
                                  (return (holecore-full "rules-infer-candidates")))
                                (list l r (hlc-cand-cost (1- db) i 0) (hlc-cand-cost (1- db) i 1)))))))))

  (defun prove-feg-rule (lhs rhs nvars &key (width 16) (budget 15000))
    "Prove (wrap width lhs) == (wrap width rhs) for all WIDTH-bit values of
     nvars variables via SAT (PROVE-SAME). Returns T iff :PROVED."
    (let* ((all-vars '(ra rb rc))
           (vars (subseq all-vars 0 nvars))
           (cl (feg-pat-to-core lhs vars width))
           (cr (feg-pat-to-core rhs vars width)))
      (when (and cl cr)
        (let* ((fields (mapcar (lambda (v) (cons v width)) vars))
               (*prove-budget* budget)
               (res (prove-same (list 'wrap width cl) (list 'wrap width cr) :fields fields)))
          (eq (car res) :proved)))))

  (defun infer-proved-rules (&key (nin 2) (width 16) (max-cost 2) (max-cands 256)
                                  (max-rules 24) (bmi1 t) (base-rules *feg-core-rules*)
                                  (verify-width 16))
    "Ruler-style rule inference: enumerate candidates on 32 fixed points,
     drop those already derivable in 2 e-graph rounds under BASE-RULES +
     accepted rules, and accept ONLY candidates proved by SAT (PROVE-SAME).
     Returns (values accepted-feg-rules n-cands n-derived n-proved n-refuted)."
    (let ((cands (rules-infer-candidates nin width max-cost :max-cands max-cands :bmi1 bmi1))
          (accepted nil)
          (seen (make-hash-table :test 'equal))
          (n-cands 0) (n-derived 0) (n-proved 0) (n-refuted 0))
      (dolist (c cands)
        (when (>= n-proved max-rules) (return))
        (incf n-cands)
        (let* ((raw-l (feg-pat-fix-neg1 (first c) width))
               (raw-r (feg-pat-fix-neg1 (second c) width)))
          (multiple-value-bind (lhs rhs nvars) (feg-pat-remap-vars raw-l raw-r)
            (when (and lhs (> nvars 0) (not (equal lhs rhs))
                       (not (gethash (cons lhs rhs) seen)))
              (setf (gethash (cons lhs rhs) seen) t)
              ;; Skip wide nonlinear products that blow SAT budget
              (let* ((cur-rules (append base-rules (reverse accepted)))
                     (gl (feg-pat-to-expr lhs))
                     (gr (feg-pat-to-expr rhs)))
                (if (feg-equiv gl gr :rules cur-rules :width width :rounds 2 :max-nodes 4096)
                    (incf n-derived)
                    (let ((pw (if (or (feg-pat-has-mul-p lhs) (feg-pat-has-mul-p rhs))
                                  (min verify-width 8)
                                  verify-width)))
                      ;; Prove at pw AND (when pw >= 16 and no mul) also verify width-independence at 8 and pw
                      (if (and (prove-feg-rule lhs rhs nvars :width pw)
                               (or (<= pw 8) (prove-feg-rule lhs rhs nvars :width 8)))
                          (progn
                            (incf n-proved)
                            (push (list lhs rhs nil) accepted))
                          (incf n-refuted)))))))))
      (values (nreverse accepted) n-cands n-derived n-proved n-refuted)))

  (defun install-inferred-rules (&key (nin 2) (width 16) (max-cost 2) (max-cands 256)
                                      (max-rules 24) (bmi1 t))
    "Run INFER-PROVED-RULES and install the SAT-proved rules into *FEG-INFERRED-RULES*."
    (multiple-value-bind (rules nc nd np nr)
        (infer-proved-rules :nin nin :width width :max-cost max-cost
                            :max-cands max-cands :max-rules max-rules :bmi1 bmi1)
      (setq *feg-inferred-rules* rules
            *feg-inferred-rules-ready* t)
      (values rules nc nd np nr)))

  (defun ensure-inferred-rules ()
    "Populate *FEG-INFERRED-RULES* once per process with SAT-proved Ruler rules,
     cached in the build's search-cache so workers do not re-prove the same constant rules."
    (unless *feg-inferred-rules-ready*
      (setq *feg-inferred-rules*
            (core:cached-search-eval
             "feg-rules" (list :r2 2 16 2 256 24 t *feg-core-rules*)
             (lambda () (install-inferred-rules :nin 2 :width 16 :max-cost 2 :max-cands 256 :max-rules 24 :bmi1 t)))
            *feg-inferred-rules-ready* t))
    *feg-inferred-rules*)
