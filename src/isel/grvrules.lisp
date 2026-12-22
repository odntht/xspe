;;;; grvrules.lisp - build time: grv's node kinds and two-node fusions on a back end's forms, each plan proved by SAT, written as the back end's tables.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Run when the kit is built (cmake/grvplans.lisp through cmake/isplans.cmake), never at run time
;;;; (docs/meta.md, "Build time pays, run time does not"). For a scalar host table (a GPU back end's
;;;; forms as tiles: :i915-scalar, src/isel/i915.lisp from src/isa/i915/eusem.lisp):
;;;;
;;;;   - each base kind of grv.lisp that has a meaning: its plan, matched by opmatch.lisp's OP-MATCH-ON
;;;;     (the cover, or the cheapest single form, proved equal by SAT);
;;;;   - the fusions: every pattern of two base nodes (an outer kind, one operand an inner kind on distinct
;;;;     values, the other operands leaves: two u32 values, two bools, the constant 0) that a form other
;;;;     than the two kinds' own computes for less than the two plans: candidates first filtered by their values on fixed samples (grv-fold for the
;;;;     pattern, the form's body for the form), then proved by SAT (OP-SAT-FIND-TILE). The kinds that are
;;;;     undefined for some operands (shifts, division) are not fused, nor are the forms that are.
;;;;
;;;; grv.lisp's rules (DEFGRV-RULE) are proved here too, once a build (GRV-PROVE-RULES): a rule's kind's
;;;; meaning with the pattern's constants put in is its result where the meaning is defined; a γ's arm
;;;; rules are its meaning (1 the then arm) and checked to name an arm of a constant 0 or 1.
;;;;
;;;; GRV-DUMP-HOST-PLANS writes them as one form the back end loads, (define-grv-host-plans HOST KINDS
;;;; FUSIONS):
;;;;   KINDS    ((kind cost plan) ...), a plan a form (name operand ...), an operand the kind's operand
;;;;            number, (:const n), or a plan in turn;
;;;;   FUSIONS  ((pattern cost plan) ...), a pattern (kind operand ...) whose operands are a leaf's number
;;;;            (in the order the leaves first appear), (:const n), or (kind leaf ...): one inner node.
;;;; The back end turns them into its switch (DEFINE-GRV-HOST-PLANS, its own file): a node's kind picks
;;;; its form; a fusion's root kind, its inner node's kind and its leaves' equalities are fixed tests.

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(grv-host-kind-plans grv-host-fusions grv-dump-host-plans grv-prove-rules
            grv-prove-rule grv-prove-float-rule grv-float-kind-legal-p grv-strip-all-undef))

  (defun grv-prove-rules ()
    "every rule of grv.lisp proved (a float model's checked) -> the count proved; cached in search-cache."
    (core:cached-search-eval
     "grv-rules" (list :v1 *grv-float-model* (grv-rule-list))
     (lambda () (count t (worker-map #'grv-prove-rule (grv-rule-list) :what "grv-prove-rules")))))

  (defun grv-strip-all-undef (expr)
    "strip all (if G (undefined-behavior) D) and (if G D (undefined-behavior)) guards inside EXPR ->
     (values defined-expr combined-assume)"
    (let ((assumes nil))
      (labels ((walk (f)
                 (cond ((atom f) f)
                       ((and (eq (car f) 'if) (= (length f) 4)
                             (consp (third f)) (member (car (third f)) '(undefined undefined-behavior)))
                        (push `(not ,(walk (second f))) assumes)
                        (walk (fourth f)))
                       ((and (eq (car f) 'if) (= (length f) 4)
                             (consp (fourth f)) (member (car (fourth f)) '(undefined undefined-behavior)))
                        (push (walk (second f)) assumes)
                        (walk (third f)))
                       (t (mapcar #'walk f)))))
        (let ((def (walk expr)))
          (values def (cond ((null assumes) nil)
                            ((null (cdr assumes)) (car assumes))
                            (t `(and ,@(nreverse assumes)))))))))

  (defun grv-f32-nan-p (bits)
    (> (logand bits #x7FFFFFFF) #x7F800000))

  (defun grv-f64-nan-p (bits)
    (> (logand bits #x7FFFFFFFFFFFFFFF) #x7FF0000000000000))

  (defun grv-eval-rule-expr (expr env &optional unfuse)
    "evaluate rule pattern or result EXPR on IEEE bit patterns in ENV using GRV-FOLD / GRV-FOLD64;
     when UNFUSE is true, evaluate fmad/ffma via fadd(fmul) and fmad64/ffma64 via fadd64(fmul64)"
    (cond ((integerp expr) expr)
          ((symbolp expr) (or (cdr (assoc expr env)) (error "grvrules: unbound symbol ~S" expr)))
          ((eq (car expr) :const) (second expr))
          ((eq (car expr) :node) (grv-eval-rule-expr (cons (second expr) (cddr expr)) env unfuse))
          (t (let* ((kind (first expr))
                    (vals (mapcar (lambda (x) (grv-eval-rule-expr x env unfuse)) (rest expr))))
               (cond ((and unfuse (member kind '("fmad" "ffma") :test #'string=))
                      (let ((p (logand (grv-fold (grv-kind-number "fmul") (first vals) (second vals) 0) #xFFFFFFFF)))
                        (logand (grv-fold (grv-kind-number "fadd") p (third vals) 0) #xFFFFFFFF)))
                     ((and unfuse (member kind '("fmad64" "ffma64") :test #'string=))
                      (let ((p (grv-fold64 (grv-kind-number "fmul64") (first vals) (second vals) 0)))
                        (grv-fold64 (grv-kind-number "fadd64") p (third vals) 0)))
                     ((grv-kind-wide-p (assoc kind *grv-kinds* :test #'string=))
                      (let ((r (grv-fold64 (grv-kind-number kind) (or (first vals) 0)
                                           (or (second vals) 0) (or (third vals) 0))))
                        (unless (= *grv-fold-ok* 1) (error "grvrules: undefined fold64 in ~S" expr))
                        r))
                     (t (let ((r (grv-fold (grv-kind-number kind) (or (first vals) 0)
                                           (or (second vals) 0) (or (third vals) 0))))
                          (when (= r 0) (error "grvrules: undefined fold in ~S" expr))
                          (logand r #xFFFFFFFF))))))))

  (defun grv-verify-float-contraction (r)
    "verify that float relaxation rule R preserves NaN propagation and matches exact two-rounding semantics
     (modulo signed-zero sign on exact zero cancellations) across IEEE-754 special and finite operands"
    (destructuring-bind (kind pat res &optional model) r
      (declare (ignore model))
      (let* ((wide (eq (grv-kind-prop kind :type) :u64))
             (samples (if wide
                          '(0 #x8000000000000000 #x0000000000000001 #x3FF0000000000000 #xBFF0000000000000
                            #x3FF8000000000000 #x4000000000000000 #x7FEFFFFFFFFFFFFF #x7FF0000000000000
                            #xFFF0000000000000 #x7FF8000000000000 #x7FF0000000000001)
                          '(0 #x80000000 #x00000001 #x3F800000 #xBF800000 #x3FC00000 #x40000000
                            #x7F7FFFFF #x7F800000 #xFF800000 #x7FC00000 #x7F800001)))
             (vars nil))
        (labels ((collect-vars (p)
                   (cond ((grv-wildcard-p p) (error "grvrules: wildcard _ not allowed in float rule ~S" r))
                         ((integerp p) nil)
                         ((symbolp p) (pushnew p vars))
                         ((consp p) (mapc #'collect-vars (rest p))))))
          (collect-vars (cons kind pat)))
        (setq vars (nreverse vars))
        (when (<= (length vars) 3)
          (dolist (v0 samples)
            (dolist (v1 (if (>= (length vars) 2) samples '(0)))
              (dolist (v2 (if (>= (length vars) 3) samples '(0)))
                (let* ((env (loop for vr in vars for val in (list v0 v1 v2) collect (cons vr val)))
                       (lhs (grv-eval-rule-expr (cons kind pat) env t))
                       (rhs (grv-eval-rule-expr (if (integerp res) (nth res pat) res) env t))
                       (nan-l (if wide (grv-f64-nan-p lhs) (grv-f32-nan-p lhs)))
                       (nan-r (if wide (grv-f64-nan-p rhs) (grv-f32-nan-p rhs)))
                       (zmask (if wide #x7FFFFFFFFFFFFFFF #x7FFFFFFF)))
                  (unless (eq nan-l nan-r)
                    (error "grvrules: float rule ~S violates NaN propagation on ~S" r env))
                  (unless (or nan-l (= lhs rhs) (and (= (logand lhs zmask) 0) (= (logand rhs zmask) 0)))
                    (error "grvrules: float rule ~S mismatches unfused value on ~S (~X vs ~X)" r env lhs rhs))))))))))

  (defun grv-float-kind-legal-p (kind &optional (model *grv-float-model*) &key approx contract)
    "true when float lowering for KIND under MODEL (:strict/:exact, :contract, or :unsafe) is legal given
     whether the lowering uses an approximate tile (:APPROX) or FMA contraction (:CONTRACT)"
    (unless (member model '(:strict :exact :contract :unsafe))
      (error "grvrules: unknown float model ~S" model))
    (unless (grv-kind-prop kind :float)
      (return-from grv-float-kind-legal-p (and (not approx) (not contract))))
    (cond ((or (eq model :strict) (eq model :exact))
           (and (not approx) (not contract)))
          ((eq model :contract)
           (not approx))
          ((eq model :unsafe)
           (or (not approx) (and (grv-kind-prop kind :approx-ok) t)))))

  (defun grv-prove-float-rule (r)
    "verify legality of float-model relaxation rule R: only :contract/:unsafe model, float kinds, matching
     widths/types, legal sign-bit negation xor masks, and IEEE special-value contraction/NaN legality"
    (destructuring-bind (kind pat res &optional model) r
      (unless (member model '(:contract :unsafe))
        (error "grvrules: unknown or illegal float model ~S in rule ~S" model r))
      (grv-rule-check-kinds r)
      (unless (grv-kind-prop kind :float)
        (error "grvrules: non-float kind ~A cannot use :model ~S in ~S" kind model r))
      (let ((rtype (grv-kind-prop kind :type))
            (sign-mask (if (eq (grv-kind-prop kind :type) :u64) #x8000000000000000 #x80000000))
            (has-fma nil))
        (labels ((check-res (x expect-ty)
                   (cond ((integerp x) nil)
                         ((symbolp x) nil)
                         ((and (consp x) (eq (car x) :const))
                        (when (and (eq expect-ty :bool) (not (member (second x) '(0 1))))
                          (error "grvrules: bool constant ~S out of range in ~S" x r)))
                         ((and (consp x) (eq (car x) :node))
                          (let* ((nk (second x)) (nty (grv-kind-prop nk :type)))
                            (unless (eq nty expect-ty)
                              (error "grvrules: float rule ~S result node ~S has type ~S, want ~S" r nk nty expect-ty))
                            (when (member nk '("fmad" "ffma" "fmad64" "ffma64") :test #'string=)
                              (setq has-fma t))
                            (cond ((grv-kind-prop nk :float)
                                   (loop for arg in (cddr x) for ok in (grv-kind-prop nk :okinds)
                                         do (check-res arg ok)))
                                  ((and (member nk '("xor" "xor64") :test #'string=)
                                        (= (length (cddr x)) 2)
                                        (equal (fourth x) (list :const sign-mask)))
                                   (check-res (third x) expect-ty))
                                  (t (error "grvrules: illegal non-float relaxation node ~S in ~S" x r)))))
                         (t (error "grvrules: bad float rule result ~S in ~S" x r)))))
          (check-res res rtype))
        (when (and (eq model :contract) (not has-fma))
          (error "grvrules: :contract float rule ~S must target FMA contraction" r)))
      (grv-verify-float-contraction r)
      t))

  (defun grv-prove-rule (r)
    "rule R of grv.lisp proved, or a float model's checked -> t when proved, nil when checked; a rule that does
     not hold is named in the error"
    (destructuring-bind (kind pat res &optional model) r
      (cond
        ;; a rule of a float model is checked for FMA/rounding/NaN relaxation legality, not proved equal
        (model (grv-prove-float-rule r))
        ;; a rule of nested patterns: the pattern's meaning and the result's, each kind's body put in
        ((or (some #'consp pat) (and (consp res) (eq (car res) :node)))
         (grv-prove-nested-rule r))
        ((and (consp res) (eq (car res) :arm))
          (unless (and (string= kind "gamma") (member (first pat) '(0 1)) (= (second res) (- 1 (first pat))))
            (error "grvrules: the rule ~S is not a γ's arm" r)))
        (t
          (let* ((params (grv-kind-prop kind :params)) (okinds (grv-kind-prop kind :okinds))
                 (rw (op-kind-width (grv-kind-prop kind :type)))
                 (sym-map nil) (subst nil) (fields nil))
            (loop for v in pat for p in params for k in okinds
                  do (cond ((integerp v) (push (cons p v) subst))
                           ((grv-wildcard-p v) (push (cons p (op-kind-width k)) fields))
                           ((symbolp v)
                            (let ((prev (assoc v sym-map)))
                              (if prev
                                  (push (cons p (cdr prev)) subst)
                                  (progn (push (cons v p) sym-map)
                                         (push (cons p (op-kind-width k)) fields)))))
                           (t (error "grvrules: bad pattern leaf ~S in ~S" v r))))
            (let* ((body (sublis subst (grv-kind-prop kind :body)))
                   (want (cond ((integerp res)
                                (let ((rp (nth res params)))
                                  (or (cdr (assoc rp subst)) rp)))
                               ((symbolp res)
                                (or (cdr (assoc res sym-map))
                                    (error "grvrules: no leaf ~S in rule ~S" res r)))
                               (t `(wrap ,rw ,(second res))))))
              (multiple-value-bind (def assume) (grv-strip-all-undef body)
                (unless (eq (car (op-prove-plan-eq `(wrap ,rw ,def) want fields assume)) :proved)
                  (error "grvrules: the rule ~S does not hold" r)))))))
      ;; a float model's rules are checked, not counted as proved
      (not model)))

  (defun grv-rule-check-kinds (r)
    "rule R's kinds, arities, leaf bindings, and operand/result types checked"
    (let ((leaf-types nil))
      (labels ((pat (p expect-ty)
                 (cond ((grv-wildcard-p p) nil)
                       ((integerp p) nil)
                       ((symbolp p)
                        (let ((prev (assoc p leaf-types)))
                          (if prev
                              (unless (eq (cdr prev) expect-ty)
                                (error "grvrules: leaf ~S type mismatch (~S vs ~S) in ~S" p (cdr prev) expect-ty r))
                              (push (cons p expect-ty) leaf-types))))
                       ((consp p)
                        (let ((params (grv-kind-prop (first p) :params))
                              (okinds (grv-kind-prop (first p) :okinds))
                              (ty (grv-kind-prop (first p) :type)))
                          (unless (= (length (rest p)) (length params))
                            (error "grvrules: ~S in the rule ~S: the kind takes ~D operands" p r (length params)))
                          (when (and expect-ty (not (eq ty expect-ty)))
                            (error "grvrules: ~S type ~S mismatches expected ~S in ~S" (first p) ty expect-ty r))
                          (loop for arg in (rest p) for ok in okinds do (pat arg ok))))
                       (t (error "grvrules: bad pattern element ~S in ~S" p r))))
               (res (x expect-ty)
                 (cond ((integerp x)
                        (unless (and (eq x (third r)) (< x (length (second r))))
                          (error "grvrules: operand index ~S out of range in ~S" x r)))
                       ((symbolp x)
                        (let ((prev (assoc x leaf-types)))
                          (unless prev (error "grvrules: unbound result leaf ~S in ~S" x r))
                          (when (and expect-ty (not (eq (cdr prev) expect-ty)))
                            (error "grvrules: result leaf ~S type ~S mismatches ~S in ~S" x (cdr prev) expect-ty r))))
                       ((and (consp x) (eq (car x) :const))
                        (when (and (eq expect-ty :bool) (not (member (second x) '(0 1))))
                          (error "grvrules: bool constant ~S out of range in ~S" x r)))
                       ((and (consp x) (eq (car x) :node))
                        (let ((params (grv-kind-prop (second x) :params))
                              (okinds (grv-kind-prop (second x) :okinds))
                              (ty (grv-kind-prop (second x) :type)))
                          (unless (= (length (cddr x)) (length params))
                            (error "grvrules: ~S in the rule ~S: the kind takes ~D operands" x r (length params)))
                          (when (and expect-ty (not (eq ty expect-ty)))
                            (error "grvrules: result node ~S type ~S mismatches ~S in ~S" (second x) ty expect-ty r))
                          (loop for arg in (cddr x) for ok in okinds do (res arg ok))))
                       ((and (consp x) (eq (car x) :arm)) nil)
                       (t (error "grvrules: bad result ~S in ~S" x r)))))
        (let ((root-ty (grv-kind-prop (first r) :type)))
          (pat (cons (first r) (second r)) root-ty)
          (res (third r) root-ty)))
      t))

  (defun grv-rule-meaning (p leaves)
    "the meaning of a rule's pattern or result P: kinds' bodies with their operands put in; LEAVES the
     symbols of the leaves"
    (cond ((integerp p) p)
          ((symbolp p) (if (member p leaves) p (error "grvrules: no leaf ~S" p)))
          ((eq (car p) :const) (second p))
          ((eq (car p) :node) (grv-rule-meaning (cons (second p) (cddr p)) leaves))
          (t (sublis (mapcar #'cons (grv-kind-prop (first p) :params)
                             (mapcar (lambda (x) (grv-rule-meaning x leaves)) (rest p)))
                     (grv-kind-prop (first p) :body)))))

  (defun grv-prove-nested-rule (r)
    "rule R of nested patterns or a made result: proved equal (leaves' widths from their kinds' :okinds)
     with full nested undefined-behavior stripping and RHS definedness checking"
    (grv-rule-check-kinds r)
    (destructuring-bind (kind pat res &optional model) r
      (declare (ignore model))
      (let* ((fields nil) (rw (op-kind-width (grv-kind-prop kind :type))))
        (labels ((walk (p ok)
                   (cond ((grv-wildcard-p p)
                          (let ((g (gensym "W")))
                            (push (cons g (op-kind-width ok)) fields)
                            g))
                         ((integerp p) p)
                         ((symbolp p)
                          (let ((w (op-kind-width ok)))
                            (unless (assoc p fields) (push (cons p w) fields)))
                          p)
                         ((consp p)
                          (cons (first p)
                                (loop for q in (rest p) for qk in (grv-kind-prop (first p) :okinds)
                                      collect (walk q qk)))))))
          (let* ((wpat (loop for p in pat for ok in (grv-kind-prop kind :okinds) collect (walk p ok)))
                 (leaves (mapcar #'car fields))
                 (lhs (grv-rule-meaning (cons kind wpat) leaves))
                 (rhs (if (integerp res) (grv-rule-meaning (nth res wpat) leaves) (grv-rule-meaning res leaves))))
            (multiple-value-bind (lhs-def lhs-assume) (grv-strip-all-undef lhs)
              (multiple-value-bind (rhs-def rhs-assume) (grv-strip-all-undef rhs)
                (when rhs-assume
                  (unless (eq (car (prove-same `(b2i ,rhs-assume) 1 :fields fields :assume lhs-assume)) :proved)
                    (error "grvrules: rule ~S result may introduce undefined behavior" r)))
                (unless (eq (car (op-prove-plan-eq `(wrap ,rw ,lhs-def) `(wrap ,rw ,rhs-def) fields lhs-assume))
                            :proved)
                  (error "grvrules: the rule ~S does not hold" r)))))))))

  (defun grv-kind-lambda (name)
    "kind NAME's meaning as (lambda params body)"
    `(lambda ,(grv-kind-prop name :params) ,(grv-kind-prop name :body)))

  (defun grv-rule-kinds (&optional wide64)
    "the kinds the fusions are searched among: the ones folded, not the floats (whose plans are proved
     by their bodies' canonical forms only: no SAT of the IEEE primitives), and not 64-bit unless WIDE64"
    (loop for k in (grv-kind-list)
          when (and (getf (rest k) :fold) (getf (rest k) :params) (not (getf (rest k) :float))
                    (or wide64 (not (grv-kind-wide-p k))))
            collect (first k)))

  (defun grv-plan-kinds (&optional wide64)
    "the kinds that have a meaning on their operands, a plan each: the ones folded (64-bit only when WIDE64)"
    (loop for k in (grv-kind-list)
          when (and (getf (rest k) :fold) (getf (rest k) :params)
                    (or wide64 (not (grv-kind-wide-p k))))
            collect (first k)))

  (defun grv-plan-tile (plan tiles)
    "the tile of form PLAN's name"
    (find (first plan) tiles :key (lambda (tl) (getf tl :op)) :test #'equal))

  (defun grv-plan-ok-p (name plan tiles &optional trees)
    "true when the written PLAN of kind NAME is one form (the back ends write one; TREES, a host table's
     :trees, a tree of forms: SPIR-V's) of exact tiles, or of approximate ones (:approx: gen 9's MATH) for a
     kind of :approx-ok under the unsafe float model"
    (and (consp plan)
         (or trees (every (lambda (x) (or (not (consp x)) (eq (car x) :const))) (rest plan)))
         (labels ((ok (p)
                    (or (not (consp p)) (eq (car p) :const)
                        (and (let ((tl (grv-plan-tile p tiles)))
                               (or (not (getf tl :approx))
                                   (and (eq *grv-float-model* :unsafe) (grv-kind-prop name :approx-ok))))
                             (every #'ok (rest p))))))
           (ok plan))))

  (defun grv-kind-undefined-p (name)
    (labels ((has (f) (or (equal f '(undefined-behavior)) (and (consp f) (some #'has f)))))
      (has (grv-kind-prop name :body))))

  (defun grv-plan-written (plan names)
    "a plan of OP-MATCH-ON (:op form rkind okinds sub ...) with its leaves NAMES -> (form operand ...)"
    (if (eq (car plan) :leaf)
        (let ((p (position (second plan) names)))
          (cond (p p) ((integerp (second plan)) (list :const (second plan)))
                (t (error "grvrules: a leaf ~S of no operand" (second plan)))))
        (cons (second plan) (mapcar (lambda (s) (grv-plan-written s names)) (cddddr plan)))))

  ;; A host whose lanes hold a bool as a mask (the host table's :bool-mask: x86's vector compares give 0 or
  ;; ~0, and its blends read a lane's top bit) has no bool kind: a kind is matched as one on u32 lanes, each
  ;; bool operand a mask (assumed 0 or ~0; read as its bit 0) and a bool result made one (-b).
  (defun grv-mask-lambda (name)
    "kind NAME's meaning on masks -> (values lambda okinds rkind)"
    (let* ((params (grv-kind-prop name :params)) (okinds (grv-kind-prop name :okinds))
           (bools (loop for p in params for k in okinds when (eq k :bool) collect p))
           (body (sublis (mapcar (lambda (p) (cons p `(logand ,p 1))) bools) (grv-kind-prop name :body)))
           (body (if (eq (grv-kind-prop name :type) :bool) `(wrap 32 (- 0 ,body)) body))
           (guard (and bools `(and ,@(mapcar (lambda (p) `(or (= ,p 0) (= ,p #xFFFFFFFF))) bools)))))
      (multiple-value-bind (def assume) (grv-strip-all-undef body)
        ;; a kind's own undefinedness and the masks' assumption, as one guard
        (let ((g (cond ((and guard assume) `(and ,guard ,assume)) (guard guard) (assume assume) (t nil))))
          (values `(lambda ,params ,(if g `(if (not ,g) (undefined-behavior) ,def) def))
                  (mapcar (constantly :u32) okinds) :u32)))))

  (defun grv-host-kind-plan (name host floats)
    "(cost plan) of kind NAME on HOST, or nil; with FLOATS (a back end of float forms: gen 9's) a plan the
     back end writes (GRV-PLAN-OK-P: one form, an approximate one only where the float model allows)"
    (multiple-value-bind (lam okinds rkind)
        (if (getf host :bool-mask)
            (grv-mask-lambda name)
            (values (grv-kind-lambda name) (grv-kind-prop name :okinds) (grv-kind-prop name :type)))
      ;; a host that flushes f32 denormals: a float kind's meaning as it computes it (src/isel/ir3.lisp)
      (when (and (getf host :flush-meaning) (grv-kind-prop name :float))
        (setq lam (funcall (host-entry host :flush-meaning) lam)))
      (multiple-value-bind (c plan status)
          (if (getf host :spellings)
              (grv-host-cheapest name lam rkind okinds host)
              (op-match-on lam rkind okinds host))
        (when (eq status :proved)
          (let ((w (grv-plan-written plan (grv-kind-prop name :params))))
            (when (or (not floats) (grv-plan-ok-p name w (funcall (host-entry host :tiles)) (getf host :trees)))
              (list c w)))))))

  (defvar *grv-host-expand* nil "GRV-HOST-KIND-PLANS's kinds of no plan that grvexp.lisp expands")
  (defvar *grv-host-none* nil "GRV-HOST-KIND-PLANS's kinds of no plan and no expansion: the back end refuses them")

  (defun grv-host-kind-plans (host &optional floats)
    "((kind cost plan) ...) of every kind with a meaning on HOST; a kind not matched is named in the error,
     or, on a host table with :partial, has no plan (cost and plan nil: the back end refuses a graph of it).
     FLOATS (gen 9's back end): the float kinds too, a kind of no plan an expansion (*GRV-HOST-EXPAND*,
     grvexp.lisp) or none (*GRV-HOST-NONE*: refused at run time); a host of :expand t has its integer kinds of no
     plan expanded too (grvexp.lisp's division, popcnt, clz); under the unsafe float model a kind of
     :contract takes its sibling's plan when that is cheaper"
    (setq *grv-host-expand* nil *grv-host-none* nil)
    (let* ((partial (getf host :partial)) (wide64 (getf host :wide64))
           (names (if floats (grv-plan-kinds wide64) (grv-rule-kinds wide64)))
           ;; each kind's search is independent: one kind an item of the workers (ctil --workers, docs/ctil.md)
           (found (mapcar #'cons names
                          (worker-map (lambda (name) (grv-host-kind-plan name host floats)) names
                                      :what "grv-host-kind-plans")))
           (out nil))
      (dolist (e found (nreverse out))
        (let* ((name (car e)) (p (cdr e))
               (cname (and floats (eq *grv-float-model* :unsafe) (grv-kind-prop name :contract)))
               (sib (and cname
                         (eq (grv-kind-prop name :type) (grv-kind-prop cname :type))
                         (equal (grv-kind-prop name :okinds) (grv-kind-prop cname :okinds))
                         (cdr (assoc cname found :test #'string=)))))
          (when (and sib (or (null p) (< (first sib) (first p))))
            (setq p sib))
          (cond (p (push (cons name p) out))
                ;; a kind the back end writes itself (:own): no plan, not expanded
                ((member name (getf host :own) :test #'string=) (push (list name nil nil) out))
                ((and (or floats (getf host :expand)) (member name (grv-expansion-kinds) :test #'string=))
                 (push name *grv-host-expand*))
                ((and floats (grv-kind-prop name :float)) (push name *grv-host-none*))
                (partial (push (list name nil nil) out))
                (t (error "grvrules: the kind ~A has no plan on this host" name)))))))

  (defun grv-rebind-params (form params)
    "rebind operand symbols in spelling FORM to PARAMS by symbol-name (package-agnostic across :core/:isel)"
    (labels ((walk (f)
               (cond ((null f) nil)
                     ((and (symbolp f) (not (keywordp f)))
                      (or (find (symbol-name f) params :key #'symbol-name :test #'string=) f))
                     ((consp f) (cons (car f) (mapcar #'walk (cdr f))))
                     (t f))))
      (walk form)))

  (defun grv-host-cheapest (name lam rkind okinds host)
    "the cheapest proved plan of kind NAME (its meaning LAM) on a host table with :spellings: the cover of
     the meaning, of each other spelling the table gives (each proved equal to the meaning first, under the
     meaning's definedness), and the cheapest single tile -> (values cost plan :proved), or nil"
    (let* ((params (second lam)) (fields (mapcar (lambda (p k) (cons p (op-kind-width k))) params okinds))
           (best nil) (best-plan nil))
      (multiple-value-bind (def assume) (grv-strip-all-undef (third lam))
        (flet ((try (c plan) (when (and plan (or (null best) (< c best))) (setq best c best-plan plan))))
          (multiple-value-bind (c plan status) (op-match-on lam rkind okinds host)
            (when (eq status :proved) (try c plan)))
          (dolist (raw-sp (funcall (host-entry host :spellings) name))
            (let ((sp (grv-rebind-params raw-sp params)))
              (when (eq (car (op-prove-plan-eq def sp fields assume)) :proved)
                (multiple-value-bind (c plan status)
                    (op-match-on `(lambda ,params ,(if assume `(if (not ,assume) (undefined-behavior) ,sp) sp)) rkind okinds host)
                  (when (eq status :proved) (try c plan))))))
          (multiple-value-bind (c plan)
              (op-sat-find-tile def rkind params okinds assume (funcall (host-entry host :tiles)) (host-entry host :cost))
            (try c plan))))
      (if best-plan (values best best-plan :proved) (values nil nil :unmatched))))

  ;; ---- the fusions

  (defparameter *grv-fuse-leaves* '((:u32 a b 0) (:bool p q)) "the leaves an operand of each kind may be")

  (defparameter *grv-fuse-samples*
    (let ((vs '(0 1 2 3 7 31 32 #x7FFFFFFF #x80000000 #xFFFFFFFF #xFFFFFFFE #x12345678 #x9ABCDEF0 5 100 #x80000001)))
      (loop for i below 48
            collect (list (nth (mod i 16) vs) (nth (mod (+ (* i 7) 3) 16) vs) (mod i 2) (mod (floor i 2) 2))))
    "(a b p q) values")

  (defun grv-fuse-inner (kind)
    "the inner nodes of result KIND: (name leaf ...) of the kinds fused, their leaves distinct values (an
     inner node of a constant or of one value twice is simplified by the rewrites, not fused)"
    (loop for name in (grv-rule-kinds)
          when (and (eq (grv-kind-prop name :type) kind) (not (grv-kind-undefined-p name)))
            append (remove-if-not (lambda (n) (and (notany #'integerp (rest n))
                                                   (= (length (remove-duplicates (rest n))) (length (rest n)))))
                                  (grv-leaf-tuples (grv-kind-prop name :okinds) (list name)))))

  (defun grv-leaf-tuples (okinds prefix)
    "PREFIX with each choice of leaves for OKINDS"
    (if (null okinds)
        (list prefix)
        (loop for l in (rest (assoc (car okinds) *grv-fuse-leaves*))
              append (grv-leaf-tuples (cdr okinds) (append prefix (list l))))))

  (defun grv-fuse-patterns ()
    "every pattern of an outer kind and one inner node, with at least one leaf that is not a constant"
    (let ((out nil))
      (dolist (name (grv-rule-kinds) (nreverse out))
        (unless (grv-kind-undefined-p name)
          (let ((oks (grv-kind-prop name :okinds)))
            (dotimes (i (length oks))
              (dolist (inner (grv-fuse-inner (nth i oks)))
                (dolist (pat (grv-leaf-tuples (append (subseq oks 0 i) (nthcdr (1+ i) oks)) (list name)))
                  (let ((p (append (subseq pat 0 (1+ i)) (list inner) (nthcdr (1+ i) pat))))
                    (unless (every (lambda (x) (eql x 0)) (grv-pattern-leaves p))
                      (push p out)))))))))))

  (defun grv-pattern-leaves (p)
    "P's leaves in order"
    (loop for x in (rest p) append (if (consp x) (rest x) (list x))))

  (defun grv-pattern-vars (p)
    "P's leaves that are not constants, each once, in the order they first appear"
    (let ((out nil))
      (dolist (x (grv-pattern-leaves p) (nreverse out))
        (when (and (symbolp x) (not (member x out))) (push x out)))))

  (defun grv-pattern-body (p)
    "P's meaning: the kinds' bodies with their operands put in"
    (if (consp p)
        (sublis (mapcar #'cons (grv-kind-prop (first p) :params) (mapcar #'grv-pattern-body (rest p)))
                (grv-kind-prop (first p) :body))
        p))

  (defun grv-pattern-value (p sample)
    "P's value on SAMPLE (a b p q) by grv-fold, or nil where undefined"
    (labels ((v (x) (cond ((consp x)
                           (let* ((ops (mapcar #'v (rest x))))
                             (if (member nil ops)
                                 nil
                                 (let ((r (grv-fold (grv-kind-number (first x)) (or (first ops) 0) (or (second ops) 0)
                                                    (or (third ops) 0))))
                                   (if (= r 0) nil (logand r #xFFFFFFFF))))))
                          ((integerp x) x)
                          (t (nth (position x '(a b p q)) sample)))))
      (v p)))

  (defvar *grv-form-fns* nil "(form . its body as a function), made once a build")

  (defun grv-form-fn (tl)
    "the function of tile TL's form, from its body (a form defined everywhere)"
    (let ((e (assoc (getf tl :op) *grv-form-fns* :test #'equal)))
      (if e
          (cdr e)
          (let ((f (eval `(lambda ,(getf tl :params) (wrap 32 ,(getf tl :body))))))
            (push (cons (getf tl :op) f) *grv-form-fns*)
            f))))

  (defun grv-plan-forms (plan)
    "the forms a written plan uses"
    (if (consp plan) (cons (first plan) (loop for x in (rest plan) when (consp x) append (grv-plan-forms x))) nil))

  (defun grv-pattern-mask-info (p bool-mask)
    "P's (values body rkind okinds assume) for fusion matching; when BOOL-MASK is true, bool operands are
     32-bit masks (0 or ~0, read via bit 0) and a bool result is a 32-bit mask (-b)"
    (let* ((vars (grv-pattern-vars p))
           (oks (mapcar (lambda (x) (if (member x '(p q)) :bool :u32)) vars))
           (rtype (grv-kind-prop (first p) :type))
           (body (grv-pattern-body p)))
      (if (not bool-mask)
          (values body rtype oks nil)
          (let* ((bools (loop for v in vars when (member v '(p q)) collect v))
                 (mbody (sublis (mapcar (lambda (v) (cons v `(logand ,v 1))) bools) body))
                 (mbody (if (eq rtype :bool) `(wrap 32 (- 0 ,mbody)) mbody))
                 (guard (and bools
                             (if (cdr bools)
                                 `(and ,@(mapcar (lambda (v) `(or (= ,v 0) (= ,v #xFFFFFFFF))) bools))
                                 `(or (= ,(car bools) 0) (= ,(car bools) #xFFFFFFFF))))))
            (values mbody :u32 (mapcar (constantly :u32) vars) guard)))))

  (defun grv-fuse-candidates (p tiles own &optional bool-mask)
    "the tiles whose values agree with P's on every sample, for some order of P's leaves; not the forms
     OWN (the two kinds' own: a pattern one of them computes alone is a rewrite, not a fusion)"
    (let* ((vars (grv-pattern-vars p)) (rtype (grv-kind-prop (first p) :type))
           (rkind (if bool-mask :u32 rtype))
           (vals (mapcar (lambda (s)
                           (let ((pv (grv-pattern-value p s)))
                             (if (and pv bool-mask (eq rtype :bool))
                                 (if (= pv 0) 0 #xFFFFFFFF)
                                 pv)))
                         *grv-fuse-samples*))
           (oks (mapcar (lambda (x) (if (and (not bool-mask) (member x '(p q))) :bool :u32)) vars)))
      (remove-if-not
       (lambda (tl)
         ;; a form undefined for some operands (division) is not a fusion's
         (and (eq (getf tl :rkind) rkind) (= (length (getf tl :params)) (length vars))
              (not (getf tl :approx))
              (not (member (getf tl :op) own :test #'equal))
              (null (nth-value 1 (tile-defined-body tl)))
              (some (lambda (order)
                      (let ((f (grv-form-fn tl)))
                        (loop for s in *grv-fuse-samples* for pv in vals
                              always (or (null pv)
                                         (eql pv (apply f (mapcar (lambda (x)
                                                                    (let ((v (nth (position x '(a b p q)) s)))
                                                                      (if (and bool-mask (member x '(p q)))
                                                                          (if (= v 0) 0 #xFFFFFFFF)
                                                                          v)))
                                                                  order)))))))
                    (op-operand-orders vars oks (getf tl :okinds)))))
       tiles)))

  (defun grv-host-fusions (host kind-plans)
    "((pattern cost plan) ...): the two-node patterns one form of HOST computes for less than their kinds'
     plans together, each proved"
    (let* ((tiles (funcall (host-entry host :tiles))) (cost (host-entry host :cost))
           (bool-mask (getf host :bool-mask)) (out nil)
           ;; each pattern's search is independent: one pattern an item of the workers (ctil --workers,
           ;; docs/ctil.md); the results kept in the patterns' order
           (found (worker-map (lambda (p) (grv-host-fusion p kind-plans tiles cost bool-mask)) (grv-fuse-patterns)
                              :what "grv-host-fusions")))
      (dolist (f found (nreverse out))
        ;; (ult a b) and (ult b a) are one pattern of leaves 0 and 1: the first kept
        (when (and f (not (member (first f) out :key #'first :test #'equal)))
          (push f out)))))

  (defun grv-host-fusion (p kind-plans tiles cost &optional bool-mask)
    "(pattern cost plan) of two-node pattern P when one form of TILES computes it for less than its kinds'
     plans together, proved; else nil"
    (let* ((inner (find-if #'consp (rest p)))
           (po (assoc (first p) kind-plans :test #'string=)) (pin (assoc (first inner) kind-plans :test #'string=))
           (own (unless bool-mask (append (grv-plan-forms (third po)) (grv-plan-forms (third pin)))))
           ;; both kinds with a plan (a host without one for a kind, SSE2's lanes for a multiply-high, calls it
           ;; out: no fusion of it)
           (cands (and (second po) (second pin) (grv-fuse-candidates p tiles own bool-mask))))
      (when cands
        (let ((vars (grv-pattern-vars p))
              (sum (+ (second po) (second pin))))
          (multiple-value-bind (body rkind oks assume) (grv-pattern-mask-info p bool-mask)
            (multiple-value-bind (c plan)
                (op-sat-find-tile body rkind vars oks assume cands cost)
              (when (and plan (< c sum))
                (list (grv-pattern-numbered p vars) c (grv-plan-written plan vars)))))))))

  (defun grv-pattern-numbered (p vars)
    "P with each leaf its number in VARS, a constant (:const n)"
    (cons (first p) (mapcar (lambda (x) (cond ((consp x) (grv-pattern-numbered x vars))
                                              ((integerp x) (list :const x))
                                              (t (position x vars))))
                            (rest p))))

  (defun grv-dump-host-plans (name host &optional (macro 'define-grv-host-plans))
    "print (MACRO NAME KINDS FUSIONS) of HOST (cached in search-cache by host tiles + grv specs)."
    (let* ((floats (or (eq macro 'define-grv-host-plans) (getf host :floats)))
           (rules (grv-prove-rules)) (w64 (getf host :wide64)) (cost-fn (host-entry host :cost))
           (ckey (list :v1 name macro floats *grv-float-model* (getf host :partial) w64
                       (getf host :expand) (getf host :bool-mask) (getf host :own) (grv-expansion-kinds)
                       (mapcar (lambda (k) (list k (grv-kind-prop k :meaning) (grv-kind-prop k :okinds)
                                                 (grv-kind-prop k :type) (grv-kind-prop k :contract)))
                               (grv-plan-kinds w64))
                       (mapcar (lambda (tl) (list (getf tl :op) (getf tl :rkind) (getf tl :okinds) (getf tl :body)
                                                  (funcall cost-fn (getf tl :op) (getf tl :rkind))))
                               (funcall (host-entry host :tiles)))))
           (res (core:cached-search-eval (format nil "grv-host-~(~A~)" name) ckey
                  (lambda ()
                    (let* ((ks (grv-host-kind-plans host floats))
                           (fs (grv-host-fusions host (remove-if (lambda (k) (grv-kind-prop (first k) :float)) ks))))
                      (list ks fs (reverse *grv-host-expand*) (reverse *grv-host-none*))))))
           (kinds (first res)) (fusions (second res)) (exp (third res)) (none (fourth res)) (*print-pretty* nil))
      (format t ";;;; the grv plans of ~(~S~), written by src/isel/grvrules.lisp when the kit is built~%" name)
      (format t ";;;; grv.lisp's ~D rules proved~:[~;; the float model ~(~A~)~]~%" rules floats *grv-float-model*)
      (when floats (format t ";;;; no plan, refused:~{ ~A~}~%" none))
      (format t "(in-package :isel)~%(~(~A~) ~S~%  (~{~S~^~%   ~})~%  (~{~S~^~%   ~})~:[~;~%  (~{~S~^ ~})~])~%"
              macro name kinds fusions (or floats exp) exp))))
