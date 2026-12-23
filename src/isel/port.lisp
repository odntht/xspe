;;;; port.lisp - unified superoptimization search coordinator for isel plan search.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Connects the five ported ucas engines into isel's plan search entry points
;;;; (cover-strategy, normal-cover-strategy, lane-tilings, synth-cover):
;;;;   - Piece 1 (mca.lisp): host MCA cost model (*plan-cost*)
;;;;   - Piece 2 (feg.lisp, fuse.lisp, rules.lisp): demanded bits, flat e-graph, Ruler rules
;;;;   - Piece 3 (poly.lisp, prove.lisp): modular polynomial identity + AIG/CDCL SAT proof
;;;;   - Piece 4 (holes.lisp): constant-hole templates, GF(2) affine, O(1) snippet DB
;;;;   - Piece 5 (stoke.lisp, stokecore.lisp): STOKE MCMC, its chains core's PASSPLAN-LOOP-COUNT
;;;;
;;;; Every candidate proposed by any engine must be proved equivalent to the
;;;; original expression by PROVE-SAME (or PROVE-STORE-SAME for stores) before it
;;;; can win, and wins only when the active cost model says it is strictly cheaper
;;;; (or covers an expression baseline COVER left uncovered). Controlled by the
;;;; build switch XSPE_ISEL_SUPEROPT (:isel-superopt, default ON).

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(isel-superopt-enabled-p isel-stoke-backend isel-stoke-chains
            port-reset-stats port-stats port-wrap-arith port-prove-plan
            port-select-cheaper port-improve-cover port-stoke-synth-candidates
            *isel-superopt-enabled* *isel-stoke-backend* *isel-stoke-steps*
            *isel-stoke-nchains* *synth-stoke-enabled*
            *port-cover-memo* *isel-port-stats*))

  (defvar *isel-superopt-enabled* t
    "Dynamic switch for the ported superoptimization engines; ANDed with the
     build model's :isel-superopt switch when a build model is loaded.")
  (defvar *isel-stoke-backend* nil
    "Explicit override for STOKE backend (:cpu, :gpu, :auto); NIL: :cpu.")
  (defvar *isel-stoke-steps* 2000
    "Default MCMC proposals per chain when STOKE runs during isel plan search.")
  (defvar *isel-stoke-nchains* 8
    "STOKE's chains when no calibration prices them (the option isel-stoke-chains's default)")
  (defvar *synth-stoke-enabled* t
    "When non-nil (and ISEL-SUPEROPT-ENABLED-P), SYNTH-COVER also asks STOKE
     to propose candidates alongside enumeration and constant holes.")
  (defvar *port-cover-memo* nil
    "Optional hash table caching PORT-IMPROVE-COVER results across a search.")
  (defvar *isel-port-stats* nil
    "Telemetry plist: (:feg-wins N :fuse-wins N :holes-wins N :stoke-wins N
     :cost-rejected N :proof-rejected N :stoke-calls N).")

  (defun port-reset-stats ()
    (setq *isel-port-stats*
          (list :feg-wins 0 :fuse-wins 0 :holes-wins 0 :stoke-wins 0
                :cost-rejected 0 :proof-rejected 0 :stoke-calls 0)))

  (defun port-stats ()
    (or *isel-port-stats* (port-reset-stats)))

  (defun port-bump-stat (key)
    (unless *isel-port-stats* (port-reset-stats))
    (setf (getf *isel-port-stats* key) (1+ (or (getf *isel-port-stats* key) 0))))

  ;; ---- Build switch queries ----

  (defun isel-superopt-enabled-p ()
    "True when the ported superoptimization engines are enabled for plan search.
     Honors both *ISEL-SUPEROPT-ENABLED* and, when a build model (cmake/switch.cmake)
     is loaded, its :isel-superopt switch."
    (and *isel-superopt-enabled*
         (let ((bm (core::find-model 'core::build nil)))
           (or (null bm) (not (null (member :isel-superopt (core::build-features))))))))

  (defun isel-stoke-backend ()
    "STOKE backend for plan search: *ISEL-STOKE-BACKEND* if set, else :cpu"
    (or *isel-stoke-backend* :cpu))

  (defun isel-stoke-chains (&optional backend)
    "the chains of a STOKE search -> (values count why): core's PASSPLAN-LOOP-COUNT of the chain loop"
    (declare (ignore backend))
    (passplan-loop-count "STKC-SEARCH" :setting "isel-stoke-chains" :default *isel-stoke-nchains*
                         :hi +stk-chains+ :what "the chains of a STOKE search" :label "STOKE chains"))

  (defun port-active-slots ()
    "Return *PPU-SLOTS* when bound, without introducing a static reference for
     tests that load XSPE_ISEL_CORE without ppcx86.lisp."
    (let ((s (find-symbol "*PPU-SLOTS*" :isel)))
      (and s (boundp s) (symbol-value s))))

  ;; ---- Expression formatting for host tile matching ----

  (defun port-wrap-arith (expr width)
    "Left-nest n-ary arithmetic/bitwise ops and wrap +, -, *, lognot at WIDTH
     bits while keeping logand, logior, logxor unwrapped, matching lane hosts
     such as SPIR-V :u32."
    (labels ((nest-bin (op args wrap-p)
               (let ((acc (fmt (first args))))
                 (dolist (a (cdr args) acc)
                   (let ((call (list op acc (fmt a))))
                     (setq acc (if wrap-p (list 'wrap width call) call))))))
             (fmt (x)
               (cond
                 ((atom x) x)
                 ((member (car x) '(quote byte)) x)
                 ((and (eq (car x) 'wrap) (= (length x) 3) (eql (second x) width))
                  (fmt (third x)))
                 ((and (member (car x) '(+ *)) (>= (length (cdr x)) 2))
                  (nest-bin (car x) (cdr x) t))
                 ((and (eq (car x) '-) (= (length x) 2))
                  (list 'wrap width (list '- (fmt (second x)))))
                 ((and (eq (car x) '-) (>= (length (cdr x)) 2))
                  (nest-bin '- (cdr x) t))
                 ((and (eq (car x) 'lognot) (= (length x) 2))
                  (list 'wrap width (list 'lognot (fmt (second x)))))
                 ((and (member (car x) '(logand logior logxor)) (>= (length (cdr x)) 2))
                  (nest-bin (car x) (cdr x) nil))
                 (t (cons (car x) (mapcar #'fmt (cdr x)))))))
      (fmt expr)))

  ;; ---- Proof and cost gates (shared by every engine) ----

  (defun port-plan-cost (plan raw-cost kind)
    "Cost of PLAN under *PLAN-COST* when bound, else RAW-COST."
    (if (and plan *plan-cost*)
        (funcall *plan-cost* plan kind)
        raw-cost))

  (defun port-unstatic (x)
    "Convert (:static test a b) choices back to (if test a b) for PROVE-SAME."
    (cond
      ((atom x) x)
      ((member (car x) '(quote byte)) x)
      ((and (eq (car x) :static) (= (length x) 4))
       (list 'if (port-unstatic (second x)) (port-unstatic (third x)) (port-unstatic (fourth x))))
      (t (cons (car x) (mapcar #'port-unstatic (cdr x))))))

  (defun port-prove-plan (orig-expr kind width cand-plan &key fields reg-width slots isa guards-fn samples)
    "Prove CAND-PLAN's host semantics equal to ORIG-EXPR via PROVE-SAME (or
     PROVE-STORE-SAME for :effect). Returns T iff proved. SAMPLES: a value (no
     :effect) is first run on so many drawn inputs, and refused with no question
     where the two differ (SAMPLES-DIFFER-P; only without GUARDS-FN, under whose
     guards an input may not occur)."
    (when (and cand-plan *isel-host*)
      (let ((h (catch 'unprovable (host-plan-expr cand-plan *isel-host*))))
        (unless (and (consp h) (eq (car h) :unsupported))
          (let ((rw (or reg-width width))
                (orig (port-unstatic orig-expr)))
            (if (eq kind :effect)
                (let ((pr (prove-store-same orig h :fields fields :slots slots
                                            :isa isa :reg-width rw)))
                  (cond
                    ((eq (car pr) :proved) t)
                    ((and guards-fn (eq (car pr) :refuted))
                     (let ((gs (funcall guards-fn)))
                       (and gs
                            (eq (car (prove-store-same orig h :fields fields :slots slots
                                                       :isa isa :reg-width rw
                                                       :assume (cons 'and gs)))
                                :proved))))
                    (t nil)))
                (let* ((spec (list 'wrap width orig))
                       (got (list 'wrap width h))
                       (pr (if (and samples (null guards-fn)
                                    (samples-differ-p spec got :fields fields :reg-width rw
                                                               :slots slots :isa isa :samples samples))
                               '(:refuted)
                               (prove-same spec got :fields fields :reg-width rw
                                           :slots slots :isa isa))))
                  (cond
                    ((eq (car pr) :proved) t)
                    ((and guards-fn (eq (car pr) :refuted))
                     (let ((gs (funcall guards-fn)))
                       (and gs
                            (eq (car (prove-same spec got :fields fields :reg-width rw
                                                 :slots slots :isa isa
                                                 :assume (cons 'and gs)))
                                :proved))))
                    (t nil)))))))))

  (defun port-select-cheaper (orig-expr kind width best-c best-p cand-expr engine
                              &key memo cover-leaves fields reg-width slots isa guards-fn)
    "Cover CAND-EXPR, check strict cost improvement against BEST-C under the
     active cost model, and prove equivalence via PORT-PROVE-PLAN before accepting.
     Returns (values new-cost new-plan won-p)."
    (let ((try-forms
            (cond
              ((eq kind :u32)
               (let ((w (port-wrap-arith cand-expr width)))
                 (if (equal w cand-expr) (list cand-expr) (list w cand-expr))))
              ((eq kind :i64)
               (let ((s (static-split (simp cand-expr))))
                 (if (or (equal s cand-expr) (static-test-of cand-expr)) (list s) (list s cand-expr))))
              (t (list cand-expr))))
          (cur-c best-c)
          (cur-p best-p)
          (won nil))
      (dolist (f try-forms (values cur-c cur-p won))
        (unless (and cur-c (equal f orig-expr))
          (multiple-value-bind (rc rp)
              (cover f kind cover-leaves (or memo (make-hash-table :test 'equal)))
            (when rc
              (let ((c (port-plan-cost rp rc kind)))
                (cond
                  ((and cur-c (>= c cur-c))
                   (port-bump-stat :cost-rejected))
                  ((port-prove-plan orig-expr kind width rp
                                    :fields fields :reg-width reg-width
                                    :slots slots :isa isa :guards-fn guards-fn)
                   (setq cur-c c cur-p rp won t)
                   (case engine
                     (:feg   (port-bump-stat :feg-wins))
                     (:fuse  (port-bump-stat :fuse-wins))
                     (:holes (port-bump-stat :holes-wins))
                     (:stoke (port-bump-stat :stoke-wins))))
                  (t
                   (port-bump-stat :proof-rejected))))))))))

  ;; ---- Extended flat e-graph tree rewriter (wrap W and sext W modular cones) ----

  (defun port-feg-op-p (x)
    (and (consp x) (symbolp (car x))
         (or (member (car x) '(+ - * logand logior logxor lognot wrap sext))
             (and (eq (car x) 'ash) (= (length x) 3)
                  (integerp (third x)) (>= (third x) 0) (< (third x) 64)))))

  (defun port-feg-cone-p (x)
    (and (consp x) (member (car x) '(wrap sext)) (= (length x) 3)
         (member (second x) '(8 16 32 64))))

  (defun port-feg-clean-body (body rmemo)
    (cond
      ((or (atom body) (eq (car body) 'quote) (eq (car body) 'byte)) body)
      ((and (eq (car body) :static) (= (length body) 4))
       (list :static (second body)
             (port-feg-rewrite-tree (third body) rmemo)
             (port-feg-rewrite-tree (fourth body) rmemo)))
      ((keywordp (car body)) body)
      ((port-feg-op-p body)
       (cons (car body) (mapcar (lambda (y) (port-feg-clean-body y rmemo)) (cdr body))))
      (t (port-feg-rewrite-tree body rmemo))))

  (defun port-feg-rewrite-tree (expr &optional (rmemo (make-hash-table :test 'equal)))
    "Rewrite explicit modular (wrap W ...) and (sext W ...) subexpressions via
     FEG-REWRITE-ALTS, leaving unwrapped exact-integer regions intact."
    (when (or (atom expr) (member (car expr) '(quote byte let let* lambda)))
      (return-from port-feg-rewrite-tree expr))
    (when (and (keywordp (car expr)) (not (eq (car expr) :static)))
      (return-from port-feg-rewrite-tree expr))
    (multiple-value-bind (hit found) (gethash expr rmemo)
      (when found (return-from port-feg-rewrite-tree hit)))
    (let ((res
            (cond
              ((and (eq (car expr) :static) (= (length expr) 4))
               (list :static (second expr)
                     (port-feg-rewrite-tree (third expr) rmemo)
                     (port-feg-rewrite-tree (fourth expr) rmemo)))
              ((port-feg-cone-p expr)
               (let* ((cone (car expr))
                      (w (second expr))
                      (cleaned (port-feg-clean-body (third expr) rmemo))
                      (alts (if (port-feg-op-p cleaned)
                                (feg-rewrite-alts cleaned :width w :rounds 4 :max-nodes 4096 :max-alts 4)
                                (list cleaned))))
                 (list cone w (or (first alts) cleaned))))
              (t
               (cons (car expr) (mapcar (lambda (y) (port-feg-rewrite-tree y rmemo)) (cdr expr)))))))
      (setf (gethash expr rmemo) res)
      res))

  (defun port-feg-candidates (expr &optional (rmemo (make-hash-table :test 'equal)))
    "Candidate rewritten forms of EXPR from the flat e-graph (including sext W cones)."
    (let ((out nil))
      (cond
        ((and (port-feg-cone-p expr) (port-feg-op-p (third expr)))
         (let* ((cone (car expr)) (w (second expr))
                (cleaned (port-feg-clean-body (third expr) rmemo)))
           (dolist (a (if (port-feg-op-p cleaned)
                          (feg-rewrite-alts cleaned :width w :rounds 4 :max-nodes 4096 :max-alts 4)
                          (list cleaned)))
             (let ((wa (list cone w a)))
               (unless (or (equal wa expr) (member wa out :test #'equal)) (push wa out))))))
        (t
         (let ((rec (port-feg-rewrite-tree expr rmemo)))
           (unless (equal rec expr) (push rec out))
           (when (and (consp rec) (eq (car rec) :static) (= (length rec) 4))
             (let ((test (second rec)) (ta (third rec)) (tb (fourth rec)))
               (dolist (aa (port-feg-candidates ta rmemo))
                 (let ((s (list :static test aa tb)))
                   (unless (or (equal s expr) (member s out :test #'equal)) (push s out))))
               (dolist (bb (port-feg-candidates tb rmemo))
                 (let ((s (list :static test ta bb)))
                   (unless (or (equal s expr) (member s out :test #'equal)) (push s out)))))))))
      (nreverse out)))

  ;; ---- Pure integer eligibility & subterm collection (for Pieces 4 & 5) ----

  (defparameter *port-impure-heads*
    '(:static quote
      fadd fsub fmul fdiv fsqrt ffma fcmp f2i i2f fneg fabs
      fzero-p fnan-p finf-p fsign fdefault-nan fbits float-bits
      truncate floor ceiling round mod rem / undefined undefined-behavior
      let let* lambda progn setf))

  (defun port-pure-int-leaves (expr cover-leaves fields)
    "If EXPR is a pure integer expression over 1..3 dynamic leaves (and no fields,
     memory, floats, or partial division), return (values leaves t); else (values nil nil)."
    (let ((leaves nil) (ok t))
      (labels ((walk (x)
                 (when ok
                   (cond
                     ((integerp x))
                     ((null x) (setq ok nil))
                     ((eq x t) (setq ok nil))
                     ((symbolp x)
                      (cond
                        ((member x cover-leaves) (pushnew x leaves :test #'equal))
                        ((assoc x fields) (setq ok nil))
                        ;; a format or a rounding mode: the operand of a float primitive, whatever its name
                        ((keywordp x) (setq ok nil))
                        ((and (constantp x) (boundp x)))
                        (t (setq ok nil))))
                     ((not (consp x)) (setq ok nil))
                     ((synth-leaf-p x)
                      (if cover-leaves
                          (setq ok nil)
                          (pushnew x leaves :test #'equal)))
                     ((keywordp (car x)) (setq ok nil))
                     ;; a byte specifier's size and position are operands too (a field's place: (byte 4 (- 28 (* 4 bf))))
                     ((eq (car x) 'byte) (mapc #'walk (cdr x)))
                     ((or (member (car x) *port-impure-heads*)
                          (member (car x) *never-static*))
                      (setq ok nil))
                     ((and (symbolp (car x))
                           (or (string= (symbol-name (car x)) "LE-MEM")
                               (string= (symbol-name (car x)) "LE-STORE")))
                      (setq ok nil))
                     (t (mapc #'walk (cdr x)))))))
        (walk expr))
      (let ((ls (nreverse leaves)))
        (if (and ok (<= 1 (length ls) 3))
            (values ls t)
            (values nil nil)))))

  (defun port-collect-subterms (expr)
    (let ((out nil))
      (labels ((walk (x)
                 (when (and (consp x) (not (synth-leaf-p x)) (not (member (car x) '(quote byte))))
                   (dolist (a (cdr x)) (walk a))
                   (pushnew x out :test #'equal))))
        (walk expr))
      (nreverse out)))

  (defun port-stoke-threshold (kind)
    "Cost threshold above which STOKE runs to try to beat an already-covered plan."
    (if (eq kind :u32) 4100 500))

  (defun port-try-subterm-synth (orig-expr kind width cover-leaves memo fields reg-width slots isa guards-fn)
    "When baseline COVER fails on a pure integer expression, try synthesizing
     uncovered 1-2 leaf subterms via Piece 4 O(1) snippet DB + constant holes
     (fast, <0.1ms) and substituting them back, returning rewritten candidate
     expressions for the caller to cover and SAT-prove."
    (let ((subs nil))
      (dolist (st (port-collect-subterms orig-expr))
        (unless (equal st orig-expr)
          (multiple-value-bind (sc sp) (cover st kind cover-leaves memo)
            (declare (ignore sp))
            (unless sc
              (multiple-value-bind (sleaves pure) (port-pure-int-leaves st cover-leaves fields)
                (when (and pure (<= 1 (length sleaves) 2) (not (bool-expr-p st)))
                  (let* ((sfields (if cover-leaves
                                      (mapcar (lambda (p) (cons p width)) sleaves)
                                      fields))
                         (hits (synth-snip-candidates st sleaves width
                                                      :max-cost 2 :max-hits 4)))
                    (dolist (h hits)
                      (let* ((cand (first h))
                             (fmt (if (eq kind :u32) (port-wrap-arith cand width) cand)))
                        (multiple-value-bind (cc cp) (cover fmt kind cover-leaves memo)
                          (when (and cc (port-prove-plan st kind width cp
                                                         :fields sfields :reg-width reg-width
                                                         :slots slots :isa isa :guards-fn guards-fn))
                            (push (cons st fmt) subs)
                            (return))))))))))))
      (when subs
        (let ((rewritten (sublis subs orig-expr :test #'equal)))
          (unless (equal rewritten orig-expr)
            (list rewritten))))))

  ;; ---- Main unified cover improver (Pieces 1-5) ----

  (defun port-improve-cover (orig-expr kind width best-c best-p
                             &key memo cover-leaves fields reg-width slots isa
                                  guards-fn (allow-stoke t))
    "Run the ported superoptimization engines (Pieces 2, 4, 5) to propose
     candidates for ORIG-EXPR, accepting a candidate ONLY if it is strictly
     cheaper under the host cost model (Piece 1) and proved equivalent by
     PROVE-SAME (Piece 3). Returns (values best-c best-p)."
    (when (or (not (isel-superopt-enabled-p)) (eql best-c 0))
      (return-from port-improve-cover (values best-c best-p)))
    (let* ((pure-cacheable (or (null guards-fn)
                               (multiple-value-bind (ls pure)
                                   (port-pure-int-leaves orig-expr cover-leaves fields)
                                 (declare (ignore ls))
                                 pure)))
           (mkey (and *port-cover-memo* pure-cacheable (list orig-expr kind width best-c)))
           (mhit (and mkey (gethash mkey *port-cover-memo*))))
      (when mhit
        (return-from port-improve-cover (values (car mhit) (cdr mhit))))
      (let ((cur-c best-c)
            (cur-p best-p)
            (use-memo (or memo (make-hash-table :test 'equal)))
            (pfields (if (and cover-leaves (null fields))
                         (mapcar (lambda (p) (cons p width)) cover-leaves)
                         fields))
            (rw (or reg-width width)))
        (flet ((offer (cand engine)
                 (unless (or (equal cand orig-expr)
                             (and (consp cand) (eq (car cand) 'wrap) (eql (second cand) width)
                                  (equal (third cand) orig-expr)))
                   (multiple-value-bind (nc np won)
                       (port-select-cheaper orig-expr kind width cur-c cur-p cand engine
                                            :memo use-memo :cover-leaves cover-leaves
                                            :fields pfields :reg-width rw
                                            :slots slots :isa isa :guards-fn guards-fn)
                     (when won
                       (setq cur-c nc cur-p np))))))
          ;; 1. Piece 2: demanded-bit simplification + flat e-graph + Ruler rules
          (let ((dexpr (fuse-simplify-demanded orig-expr)))
            (offer dexpr :fuse)
            (dolist (cand (port-feg-candidates
                            (if (or (eq kind :effect)
                                    (and (consp dexpr) (member (car dexpr) '(wrap sext :static))))
                                dexpr
                                (list 'wrap width dexpr))))
              (offer cand :feg)))
          ;; 2. Piece 4: O(1) snippet DB + constant-hole templates (for pure modular exprs)
          (when (and (not (eq kind :effect)) (member width '(8 16 32 64)))
            (multiple-value-bind (leaves pure) (port-pure-int-leaves orig-expr cover-leaves fields)
              (when (and pure (not (bool-expr-p orig-expr)))
                (when (<= (length leaves) 2)
                  (dolist (h (synth-snip-candidates orig-expr leaves width
                                                    :max-cost 2 :max-hits 6))
                    (offer (first h) :holes)))
                ;; Uncovered expression: try fast Piece 4 subterm decomposition
                (when (null cur-c)
                  (dolist (sub-rew (port-try-subterm-synth orig-expr kind width cover-leaves
                                                           use-memo pfields rw slots isa guards-fn))
                    (offer sub-rew :holes)))
                ;; 3. Piece 5: STOKE MCMC (ISEL-STOKE-CHAINS's chains)
                ;; Runs when uncovered or multi-instruction (> threshold).
                (when (and allow-stoke
                           (or (null cur-c) (> cur-c (port-stoke-threshold kind))))
                  (port-bump-stat :stoke-calls)
                  (let* ((backend (isel-stoke-backend))
                         (nchains (isel-stoke-chains backend))
                         (op-costs (when (eq kind :u32)
                                     '((:shl . 8) (:shr . 8) (:sar . 8)))))
                    (multiple-value-bind (cand sc stats)
                        (stoke-search (list 'wrap width orig-expr) leaves width
                                      :len 6 :steps *isel-stoke-steps* :nchains nchains
                                      :bmi1 (eq kind :i64) :cmp-ops (eq kind :u32)
                                      :op-costs op-costs :backend backend :max-cegis 3
                                      :reg-width rw :fields pfields :slots slots :isa isa)
                      (declare (ignore sc stats))
                      (when cand
                        (offer cand :stoke)))))))))
        (when mkey
          (setf (gethash mkey *port-cover-memo*) (cons cur-c cur-p)))
        (values cur-c cur-p))))

  ;; ---- Piece 5 STOKE candidate proposer for SYNTH-COVER (src/isel/synth.lisp) ----

  (defun port-stoke-synth-candidates (spec leaves fields leaf-rows target width bound)
    "Propose host-covered (cost . plan) pairs for SYNTH-COVER via STOKE MCMC
     (ISEL-STOKE-CHAINS's chains) evaluated on LEAF-ROWS/TARGET.
     Caller (SYNTH-COVER) proves every candidate via PROVE-SAME."
    (when (and (null fields)
               (<= 1 (length leaves) 3)
               (member width '(8 16 32 64))
               (multiple-value-bind (ls pure) (port-pure-int-leaves spec nil nil)
                 (declare (ignore ls))
                 pure))
      #+ctil
      (let* ((np (length leaves))
             (ovec (coerce leaves 'vector))
             (tests (loop for row in leaf-rows for y in target
                          collect (cons (mapcar (lambda (v) (ldb (byte width 0) v)) row)
                                        (ldb (byte width 0) y))))
             (backend (isel-stoke-backend))
             (nchains (isel-stoke-chains backend))
             (raw (%stoke-search width np tests nil 5 *isel-stoke-steps* nchains
                                 1 #x570CE999 t nil nil backend))
             (hits (first raw))
             (out nil)
             (seen (make-hash-table :test 'equal)))
        (port-bump-stat :stoke-calls)
        (dolist (h hits (stable-sort out #'< :key #'car))
          (let* ((body (stoke-decode (first h) ovec width))
                 (ex (list 'wrap width body))
                 (dex (fuse-simplify-demanded ex)))
            (dolist (e (if (equal dex ex) (list ex) (list dex ex)))
              (multiple-value-bind (rc plan) (cover e :i64 nil (make-hash-table :test 'equal))
                (when rc
                  (let ((c (port-plan-cost plan rc :i64)))
                    (when (and (< c bound) (not (gethash plan seen)))
                      (setf (gethash plan seen) t)
                      (push (cons c plan) out)))))))))
      #-ctil
      (progn
        (declare (ignore leaf-rows target bound))
        nil))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(port-imm-improve port-imm-node port-bitwise-subterms port-bitwise-inputs port-imm-forms))

  ;; ---- host plans with a fixed immediate (Piece 4: holes) ----
  ;; A host form whose immediate picks the function it computes (VPTERNLOGD's truth table; GF2P8AFFINEQB's
  ;; matrix and VPERMI2B's control could follow) is a tile no cover reaches: the cover binds an immediate
  ;; only to a constant the guest expression holds. For a subterm of a write that is bitwise operations over
  ;; as many values as the form has vector operands (fewer: the last repeated), the form's body with its
  ;; vector operands those values and its immediate a hole is a sketch SYNTH-SAT-HOLES solves (CEGIS on
  ;; samples, then PROVE-SAME over every input). The solved form is a plan node with a fixed immediate,
  ;; the subterm's values covered under it and the rest of the write covered around it as a leaf; the
  ;; whole plan is proved again (PORT-PROVE-PLAN) and kept only when strictly cheaper.

  (defun port-imm-forms ()
    "the host forms whose immediate PORT-IMM-IMPROVE solves as a hole: the host table's :imm-forms (a function
     -> names), none without one; a build CPU without a form's features has no tile of it"
    (let ((f (and *isel-host* (host-entry *isel-host* :imm-forms nil))))
      (and f (funcall f))))

  (defparameter *port-bitwise-ops* '(logand logior logxor lognot logandc1 logandc2 lognand lognor logeqv
                                     logorc1 logorc2)
    "the operations a subterm PORT-IMM-IMPROVE offers a form for is made of, with WRAP")

  (defun port-bitwise-node-p (x width)
    (and (consp x)
         (or (member (car x) *port-bitwise-ops*)
             (and (eq (car x) 'wrap) (eql (second x) width)))))

  (defun port-bitwise-inputs (x width)
    "the maximal non-bitwise subterms of bitwise node X, each once in first-appearance order"
    (let ((ins nil) (seen (make-hash-table :test 'eq)) (have (make-hash-table :test 'equal)))
      (labels ((walk (y)
                 (cond ((integerp y) nil)
                       ((port-bitwise-node-p y width)
                        (unless (gethash y seen) (setf (gethash y seen) t)
                          (dolist (z (if (eq (car y) 'wrap) (cddr y) (cdr y))) (walk z))))
                       ((not (gethash y have)) (setf (gethash y have) t) (push y ins)))))
        (walk x))
      (nreverse ins)))

  (defun port-bitwise-subterms (x width)
    "maximal bitwise subterms of X (largest first, deduplicated under EQUAL); skips lane map bodies"
    (let ((out nil) (s0 (make-hash-table :test 'eq)) (s1 (make-hash-table :test 'eq)) (emit (make-hash-table :test 'equal)))
      (labels ((walk (y in-b)
                 (when (and (consp y) (not (member (car y) '(quote byte lambda function))))
                   (let ((s (if in-b s1 s0)))
                     (unless (gethash y s) (setf (gethash y s) t)
                       (let ((b (port-bitwise-node-p y width)))
                         (when (and b (not in-b) (not (gethash y emit))) (setf (gethash y emit) t) (push y out))
                         (dolist (z (cdr y)) (walk z b))))))))
        (walk x nil))
      (nreverse out)))

  (defun port-imm-tile (name)
    "the host tile of form NAME whose result is a whole vector register, or nil"
    (find-if (lambda (tl) (and (eq (getf tl :op) name) (eq (getf tl :rkind) :v128))) (funcall *tile-source*)))

  (defun port-imm-node (tile sub width leaves memo)
    "-> cost and plan of TILE computing SUB (a bitwise node), its immediate solved, or nil"
    (let* ((params (getf tile :params)) (okinds (getf tile :okinds))
           (vecs (loop for p in params for k in okinds when (eq k :v128) collect p))
           (imm (loop for p in params for k in okinds when (and (consp k) (eq (car k) :imm)) collect (cons p (second k))))
           (ins (port-bitwise-inputs sub width)))
      (when (and ins (= (length imm) 1) (<= (length ins) (min 8 (length vecs))))
        (let* ((syms (subseq '(in0 in1 in2 in3 in4 in5 in6 in7) 0 (length ins)))
               (bound (loop for v in vecs for i from 0 collect (cons v (nth (min i (1- (length syms))) syms))))
               (sketch (holes-subst-syms (getf tile :body)
                                         (cons (cons (car (first imm)) (list :hole 'imm (cdr (first imm)))) bound)))
               (spec (dag-sublis (mapcar #'cons ins syms) sub :test #'equal)))
          (multiple-value-bind (filled holes) (synth-sat-holes spec sketch (mapcar (lambda (s) (cons s width)) syms) width)
            (when filled
              (let ((total (funcall *tile-cost* (getf tile :op) :v128)) (plans nil) (ok t))
                (loop for p in params for k in okinds while ok
                      do (if (eq k :v128)
                             (multiple-value-bind (c plan)
                                 (cover (nth (position (cdr (assoc p bound)) syms) ins) :v128 leaves memo)
                               (if c (progn (incf total c) (push plan plans)) (setq ok nil)))
                             (push (list :leaf (cdr (assoc 'imm holes))) plans)))
                (when ok
                  (let ((node (list* :op (getf tile :op) :v128 okinds (nreverse plans))))
                    (values (port-plan-cost node total :v128) node))))))))))

  (defun port-imm-improve (orig-expr kind width best-c best-p &key memo leaves fields slots isa guards-fn)
    "PORT-IMPROVE-COVER's step for a vector write: each form of PORT-IMM-FORMS the host's tiles have,
     offered for each bitwise subterm of ORIG-EXPR with its immediate solved; a candidate is kept only when
     PORT-PROVE-PLAN proves it and it is strictly cheaper -> (values cost plan)"
    (let ((cur-c best-c) (cur-p best-p) (memo (or memo (make-hash-table :test 'equal))))
      (dolist (name (port-imm-forms) (values cur-c cur-p))
        (let ((tile (port-imm-tile name)))
          (when tile
            (dolist (sub (port-bitwise-subterms orig-expr width))
              (unless (static-p sub)
                (multiple-value-bind (nc node) (port-imm-node tile sub width leaves memo)
                  (when nc
                    (multiple-value-bind (c plan)
                        (if (equal sub orig-expr)
                            (values nc node)
                            (port-imm-cover-around orig-expr sub kind nc node leaves memo))
                      (cond ((null c))
                            ((and cur-c (>= c cur-c)) (port-bump-stat :cost-rejected))
                            ((port-prove-plan orig-expr kind width plan :fields fields :reg-width width
                                              :slots slots :isa isa :guards-fn guards-fn)
                             (setq cur-c c cur-p plan)
                             (port-bump-stat :holes-wins))
                            (t (port-bump-stat :proof-rejected)))))))))))))

  (defun port-imm-cover-around (expr sub kind cost node leaves memo)
    "-> cost and plan of EXPR with SUB computed by NODE (of COST): SUB a leaf of the cover, (:imm-plan 0),
     then NODE spliced in its place"
    (let* ((mark (list :imm-plan 0))
           (leaf-p *leaf-p*) (leaf-cost *leaf-cost*) (plan-cost *plan-cost*))
      ;; a host with no leaf hook (the cover's own leaf rule) has no place for the mark: only whole writes
      (unless leaf-p (return-from port-imm-cover-around nil))
      (flet ((splice (plan) (subst node (list :leaf mark) plan :test #'equal)))
        (let ((*leaf-p* (lambda (e k ls) (if (equal e mark) (eq k :v128) (funcall leaf-p e k ls))))
              (*leaf-cost* (lambda (e k) (cond ((equal e mark) cost) (leaf-cost (funcall leaf-cost e k)) (t 0))))
              (*plan-cost* (and plan-cost (lambda (plan &optional (k :i64)) (funcall plan-cost (splice plan) k)))))
          (multiple-value-bind (c plan) (cover (subst mark sub expr :test #'equal) kind leaves (make-hash-table :test 'equal))
            (and c (values c (splice plan)))))))))
