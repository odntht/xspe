;;;; search.lisp - one search driver for every pair: a guest instruction's variants, each write planned by a strategy.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A pair gives a front: for a guest instruction, its cases, each the field
;;;; values it is made under (ASSUME), what it writes there in the host's
;;;; terms ((target . expr) ...) and the field tests under which that holds
;;;; (GUARDS). SEARCH-VARIANTS plans every write of every case with one
;;;; strategy, and a case all of whose writes have a plan is a variant
;;;; (cost guards writes assume), the plans' static choices' conditions
;;;; added to its guards. The strategies, for any pair (Liz's choice 8):
;;;;
;;;;   :cover    the tree cover (tile.lisp): the cheapest tiling by dynamic
;;;;             programming, memoised per field widths
;;;;   :egraph   the e-graph (egraph.lisp): saturated with the axioms, then
;;;;             tiled over its classes
;;;;   :synth    CEGIS (synth.lisp): host programs found on samples and
;;;;             proved, for what the covers leave; the pair gives the proof
;;;;
;;;; under the cover's hooks as the pair bound them (WITH-ISEL-HOST and its
;;;; guest's).
;;;;
;;;; A block's liveness is an input of the search too (xspe#329): a pair may
;;;; say which writes a block may find dead (*WRITE-CONTRACT*: AArch32's
;;;; flags), each with the contract under which it is, a guard the
;;;; recompiler tests when it translates (CONTRACT-GUARD-P). A case with
;;;; such writes is first a variant without any of them, under all their
;;;; contracts (where they are all dead, nothing computes them); and one of
;;;; them that has no plan leaves the case a variant without it, its
;;;; contract among its guards, so the instruction is native where a later
;;;; one of its block writes that place before anything reads it, and
;;;; interpreted elsewhere. Every write a variant keeps is planned and
;;;; proved as any other.

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(search-variants cover-strategy normal-cover-strategy egraph-strategy synth-strategy one-write-result
            host-join-xfer-cost
            eg-tile *eg-rounds* *eg-limit* *p2-egraph-fuse-enabled* p2-feg-candidates
            *write-contract* contract-guard-p contract-dropped-p contract-dead-masks strip-contract-guards
            dead-fields *search-uncovered*))

  (defvar *search-uncovered* nil
    "nil, or a cell (a cons) whose car SEARCH-VARIANTS adds to: the target of
     the first write of each case it drops because STRATEGY has no plan for
     that write. A caller that binds it (GUEST-SEARCH :why) can say that an
     instruction lost a case, not only which variants it kept")

  (defvar *write-contract* nil
    "nil, or the pair's (target) -> the contract under which a block may
     leave TARGET's write out, (dead-fields SLOT MASK): the bits MASK of
     SLOT, which no later instruction of the block reads before one writes
     them (the recompiler's REC-FIELD-DEAD-P), or nil when it may not")

  (defun contract-guard-p (g) (and (consp g) (eq (car g) 'dead-fields)))

  (defun strip-contract-guards (guards)
    "GUARDS without their contracts: the field tests a proof or a sample holds"
    (remove-if #'contract-guard-p guards))

  (defun contract-dead-masks (guards)
    "((slot . mask) ...): the bits of each slot GUARDS' contracts say are dead, every slot once"
    (let ((out nil))
      (dolist (g guards (nreverse out))
        (when (contract-guard-p g)
          (let ((e (assoc (second g) out)))
            (if e (setf (cdr e) (logior (cdr e) (third g))) (push (cons (second g) (third g)) out)))))))

  (defun contract-dropped-p (target guards contract)
    "is TARGET a write a variant of GUARDS leaves out, its contract (CONTRACT's
     for it) among them?"
    (let ((g (and contract (funcall contract target))))
      (and g (member g guards :test #'equal) t)))

  (defvar *p2-egraph-fuse-enabled* t
    "When non-nil, COVER-STRATEGY also tries FUSE-SIMPLIFY-DEMANDED and the
     flat e-graph (FEG-REWRITE-ALTS with SAT-proved Ruler rules), keeping
     whichever plan has strictly lower cost (never worse than baseline cover).")

  (defun host-join-xfer-cost (&optional (host *isel-host*))
    "HOST's declared transfer cost per split-register (:join) pack or unpack, 0 when unset"
    (let ((c (and host (host-entry host :join-xfer-cost 0))))
      (if (functionp c) (funcall c) (or c 0))))

  (defun search-variants (insn front strategy)
    "-> INSN's variants (cost guards writes assume): each case of FRONT
     (insn -> ((assume effects guards [seed-guards [alt-effects]]) ...)) whose
     every write STRATEGY plans or leaves out under *WRITE-CONTRACT*. When
     ALT-EFFECTS is given (split writes beside a :join view), both are planned
     and the cheaper winning variant list is kept."
    (let ((variants nil) (*static-memo* (make-hash-table :test 'eq)) (*uwidth-memo* (make-hash-table :test 'eq))
          (*const-range-memo* (make-hash-table :test 'equal)) (*simp-memo* (list nil))
          (*simp-lane-leaves* (list nil)) (*mentions-memo* (make-hash-table :test 'eq))
          (*perm-memo* (make-hash-table :test 'equal)) (*port-cover-memo* (make-hash-table :test 'equal))
          (*plan-cost-scope* (list (insn-name insn))))
      (dolist (item (funcall front insn) (nreverse variants))
        (destructuring-bind (assume effects guards &optional seed-guards alt-effects) item
          (let* ((known :unset)
                 (guards-fn (lambda () (if (eq known :unset) (setq known (if (functionp guards) (funcall guards) guards)) known))))
            (flet ((plan-effs (effs note-uncovered)
                     (let ((planned nil) (ok t))
                       (dolist (e effs)
                         (when ok
                           (multiple-value-bind (c plan c0 plan0) (funcall strategy (car e) (cdr e) assume guards-fn)
                             (let ((contract (and *write-contract* (funcall *write-contract* (car e)))))
                               (cond (c (push (list (car e) c plan (or c0 c) (if c0 plan0 plan) contract) planned))
                                     (contract (push (list (car e) nil nil nil nil contract) planned))
                                     (t (setq ok nil)
                                        (when (and note-uncovered *search-uncovered*) (push (car e) (car *search-uncovered*)))))))))
                       (when ok
                         (loop for (kept contracts) in (case-variants (nreverse planned))
                               collect (case-variant kept contracts assume (funcall guards-fn) seed-guards))))))
              (let* ((vs1 (plan-effs effects (null alt-effects)))
                     (vs2 (and alt-effects (plan-effs alt-effects (null vs1)))))
                (dolist (v (if (and vs1 vs2 (< (first (car vs2)) (first (car vs1)))) vs2 (or vs1 vs2)))
                  (push v variants)))))))))

  (defun case-variants (planned)
    "the variants of a case whose writes PLANNED ((target cost plan cost0 plan0 contract) ..., a nil cost
     where the strategy has no plan, and then a contract) give, as (kept contracts): the one without every
     write under a contract, when there is one, then the one with every write planned (the case itself, or
     without the writes it has no plan for, under their contracts) when that differs"
    (let* ((unplanned (remove-if #'second planned))
           (all-out (and (some #'sixth planned)
                         (list (remove-if #'sixth planned) (mapcar #'sixth (remove-if-not #'sixth planned)))))
           (most (list (remove-if-not #'second planned) (mapcar #'sixth unplanned))))
      (if (and all-out (not (equal (first all-out) (first most))))
          (list all-out most)
          (list most))))

  (defun variant-writes-cost (costs writes)
    "the whole cost of WRITES given their strategy COSTS: on a host with
     whole-plan pricing (*PLAN-COST* or :share-saving), the sum less the
     cross-write sharing saving; on an additive host, WRITES-SHARED-COST
     directly, because lane and widened covers already return shared argument
     costs below WRITES-TREE-COST"
    (+ (if (or *plan-cost* (and *isel-host* (host-entry *isel-host* :share-saving nil)))
           (- (reduce #'+ costs :initial-value 0) (writes-share-saving writes #'write-kind))
           (writes-shared-cost writes #'write-kind))
       (let ((xc (host-join-xfer-cost)))
         (if (and (> xc 0) *prove-isa*)
             (* xc (join-xfer-count writes (mapcar #'first (join-views *prove-isa*))))
             0))))

  (defun leaf-values (expr)
    "what tells a static leaf from another by its value and not by how it is written: the low 32 bits of EXPR's
     value at a few values of the instruction's fields (*FIELD-WIDTHS*), each below 64, as a field may be a
     shift's count; EXPR itself where it is not static"
    (if (and (consp expr) *field-widths* (static-p expr))
        (list :static (loop for k in '(#x9E3779B97F4A7C15 #x5A3C96E1D2B4870F #x0123456789ABCDEF)
                            collect (let ((v (eval `(let ,(loop for (f . w) in *field-widths* for i from 1
                                                                when (tree-has f expr)
                                                                  collect (list f (ldb (byte (min w 6) (mod (* 7 i) 48)) k)))
                                                      ,expr))))
                                      (if (integerp v) (ldb (byte 32 0) v) v))))
        expr))

  (defun writes-one-form (cost costs writes)
    "-> COST and WRITES, or a cheaper set of the same values. Each write took its cheapest plan alone, so two of
     them may compute one thing in two forms (a 32-bit and a 64-bit SUB of the same registers, the result and its
     flags): where two operations of one kind have the same operands, one is written for both if it makes the
     whole cheaper and each write that changes is proved the same. Two that compute with floats in other ways (a
     product rounded up, one rounded down) are left as they are: to the prover each is a function it knows nothing
     of, so it answers :unknown, and after a second of a single-precision instruction's circuit. COSTS: the writes' own"
    (loop
      (let ((ids (plan-id-table (mapcar #'cdr writes))) (seen (make-hash-table :test 'eql))
            (keys (make-hash-table :test 'equal)) (groups nil) (won nil) (tiles nil))
        (labels ((walk (p)
                   (unless (or (null p) (member (car p) '(:leaf :call)) (gethash (gethash p ids) seen))
                     (setf (gethash (gethash p ids) seen) t)
                     (if (eq (car p) :static)
                         (progn (walk (third p)) (walk (fourth p)))
                         (let* ((key (cons (third p) (loop for c in (cddddr p) for k in (fourth p)
                                                           collect (if (consp k) :imm k)
                                                           collect (if (eq (car c) :leaf) (leaf-values (second c)) (gethash c ids)))))
                                (g (gethash key keys)))
                           (when (eq (third p) :i64)
                             (if g (push p (cdr g)) (push (setf (gethash key keys) (list key p)) groups)))
                           (mapc #'walk (cddddr p))))))
                 (whole-p (w) (eq (write-kind (car w)) :i64))
                 (with-form (p q)
                   (mapcar (lambda (w)
                             (if (whole-p w)
                                 (cons (car w) (core:dag-walk (lambda (x) (if (and (consp x) (eql (gethash x ids) (gethash p ids)))
                                                                              (values q t)
                                                                              (values nil nil)))
                                                              (cdr w)))
                                 w))
                           writes))
                 (proved-p (new old)
                   (let ((h (catch 'unprovable (host-plan-expr old *isel-host*))))
                     (and (not (and (consp h) (eq (car h) :unsupported)))
                          (port-prove-plan h :i64 64 new :fields *field-widths* :reg-width 64
                                                         :slots (port-active-slots) :isa *prove-isa*))))
                 (tile-of (op)
                   (find op (or tiles (setq tiles (host-plan-tiles *isel-host*))) :key (lambda (x) (getf x :op)) :test #'equal))
                 (float-forms (op)
                   (let ((out nil))
                     (labels ((walk (x) (when (consp x)
                                          (when (member (car x) '(fadd fsub fmul fdiv fsqrt ffma fcvt)) (pushnew (list (car x) (second x) (third x)) out :test #'equal))
                                          (mapc #'walk (if (consp (car x)) x (cdr x))))))
                       (walk (getf (tile-of op) :body)))
                     out))
                 (other-floats-p (p q)
                   (let ((a (float-forms (second p))) (b (float-forms (second q))))
                     (not (and (= (length a) (length b)) (every (lambda (x) (member x b :test #'equal)) a)))))
                 (plain-p (op)
                   (let ((tile (tile-of op))
                         (mem (host-entry *isel-host* :memory nil)))
                     (and tile (not (getf tile :finite)) (not (getf tile :widths))
                          (notany (lambda (k) (tree-has (getf mem k k) (getf tile :body))) '(:read :write :space-read :space-write)))))
                 ;; what a tile asks of an operand beside its value in the body (an address's upper bits are 0, a number
                 ;; is finite: the host's :bind-target) is no part of the proof of the whole: under a form that reads or
                 ;; writes memory, or asks such a thing, the operand itself stays the same, all 64 bits of it
                 (operands-p (new old q)
                   (or (eq new old) (eq new q)
                       (case (car new)
                         (:static (and (operands-p (third new) (third old) q) (operands-p (fourth new) (fourth old) q)))
                         (:op (loop with plain = (plain-p (second new))
                                    for n in (cddddr new) for o in (cddddr old) for k in (fourth new)
                                    always (or (eq n o)
                                               (and (eq k :i64) (or plain (proved-p n o)) (operands-p n o q))))))))
                 (same-p (new old q) (or (eq new old) (and (operands-p new old q) (proved-p new old)))))
          (dolist (w writes) (walk (cdr w)))
          (loop named pairs for (nil . forms) in (nreverse groups)
                do (dolist (q (reverse forms))
                     (dolist (p (reverse forms))
                       (unless (or (eq p q) (other-floats-p p q))
                         (let* ((new (with-form p q))
                                (new-costs (loop for w in new for old in writes for c in costs
                                                 collect (if (or (eq (cdr w) (cdr old)) (null *plan-cost*)) c
                                                             (funcall *plan-cost* (cdr w) :i64))))
                                (c (variant-writes-cost new-costs new)))
                           (when (and (< c cost) (every (lambda (w old) (same-p (cdr w) (cdr old) q)) new writes))
                             (setq cost c costs new-costs writes new won t)
                             (return-from pairs))))))))
        (unless won (return (values cost writes))))))

  (defun case-variant (kept contracts assume guards seed-guards)
    "the variant (cost guards writes assume) of the writes KEPT ((target cost plan cost0 plan0 contract) ...),
     the others left out under CONTRACTS, after the case's GUARDS and SEED-GUARDS"
    (let* ((writes (mapcar (lambda (k) (cons (first k) (third k))) kept))
           (writes0 (mapcar (lambda (k) (cons (first k) (fifth k))) kept))
           ;; a subplan several writes or forms read is computed once (tile.lisp), so the
           ;; engines' cheaper plan for one write may cost the variant a subplan the
           ;; cover's plans shared: the variant keeps whichever is cheaper whole
           (costs (mapcar #'second kept))
           (cost (variant-writes-cost costs writes)))
      (unless (equal writes0 writes)
        (let ((c0 (variant-writes-cost (mapcar #'fourth kept) writes0)))
          (when (< c0 cost) (setq cost c0 costs (mapcar #'fourth kept) writes writes0))))
      (when (and *isel-host* *p2-egraph-fuse-enabled* (isel-superopt-enabled-p))
        (multiple-value-setq (cost writes) (writes-one-form cost costs writes)))
      ;; a seed's guard (front.lisp) after the field tests: the strategies never saw it
      (list cost (append guards seed-guards (mapcan (lambda (w) (plan-static-guards (cdr w))) writes) contracts)
            writes assume)))

  (defun write-kind (target)
    "the cover's kind of a write to TARGET: the host table's :write-kind's
     (SPIR-V's view, spv.lisp), else :effect for memory, a register of one
     of the guest's other operand files its kind (host.lisp, FILE-KIND: :fpr
     for the :fpr file), :v128 for a 128-bit target (when *PROVE-ISA* or the target declares width 128), else :i64
     (a value a recompiler keeps in a host register, (:keep n), one)"
    (cond ((and *isel-host* (host-entry *isel-host* :write-kind nil))
           (funcall (host-entry *isel-host* :write-kind) target))
          ((eq (car target) :call) :call)
          ((eq (car target) :call-arg) :i64)
          ((member (car target) '(:store :sstore)) :effect)
          ((eq (car target) :keep) :i64)
          ((and (eq (car target) :rf) *prove-isa* (symbolp (second target)) (operand-file (second target) *prove-isa*))
           (file-kind (second target) *prove-isa*))
          ((and (eq (car target) :slot) (eql (third target) 128)) :v128)
          ;; a register of 128 bits by the leaf widths in scope: a DEFREGS :join view's (guest.lisp, JOIN-VIEWS)
          ((and (eq (car target) :rf) *uwidth-leaf* (eql (funcall *uwidth-leaf* target) 128)) :v128)
          ((member (car target) '(:gpr-then :gpr-seq)) :i64)
          ((and (eq (car target) :gpr) *isel-host* *prove-isa*
                (let ((hw (host-entry *isel-host* :gpr-width nil)))
                  (and (integerp hw) (< hw (target-width *prove-isa* target)))))
           :i64)
          ((and *prove-isa* (eql (target-width *prove-isa* target) 128)) :v128)
          (t :i64)))

  (defun p2-feg-candidates (expr) (port-feg-candidates expr))

  (defun engine-leaves-p (expr)
    "does EXPR read only places of 64 bits or less (*UWIDTH-LEAF*; one it
     gives no width passes)? The engines prove with registers of 64 bits: an
     SPU's 128-bit register read there had its preferred word read as 0, and
     bi's npc proved to be 0"
    (labels ((ok (x)
               (cond ((atom x) t)
                     ((eq (car x) 'quote) t)
                     ((member (car x) '(:reg :rf :slot :fpr))
                      (let ((w (and *uwidth-leaf* (funcall *uwidth-leaf* x))))
                        (or (not (integerp w)) (<= w 64))))
                     (t (every #'ok (cdr x))))))
      (ok expr)))

  (defun cover-shared (expr kind memo)
    "COVER-WHOLE of EXPR, its forms read two or more times each a temporary where it is large (core's
     DAG-COVER, #2949): a value of a known width of at most 64 bits (unsigned, as its :call-result says),
     no test, no place and not static, read as a register (:call-result (%dag k) w), w its width. Where
     the shared cover finds no plan (a temporary hides a fact a tile needs, as a float operand's finite
     range), the tree cover; and where that finds none, a fused single by the steps of its rounding to odd
     (fexact.lisp's FP-SINGLE-RULE-ALTERNATIVES)"
    (flet ((whole (x k) (cover-whole x k nil memo)))
      (multiple-value-bind (c p how)
          (dag-cover expr kind #'whole
                     (lambda (y) (and (not (keywordp (car y))) (not (member (car y) '(= /= < <= > >= and or not if)))
                                      (not (static-p y)) (let ((w (uwidth y))) (and w (<= w 64)))))
                     (lambda (y k) (list :call-result (list '%dag k) (uwidth y))))
        (multiple-value-bind (c p) (if (or (eq how :tree) (null p)) (whole expr kind) (values c p))
          (multiple-value-bind (top steps)
              (and (null c) (dag-replace (lambda (x) (fp-single-rule-alternatives x :steps)) expr))
            (if top (dag-cover-steps top steps kind #'whole) (values c p)))))))

  (defun cover-strategy (memo &optional slots (reg-width 64))
    "the tree cover as a strategy: a write's expression (wrapped to 64 or 128
     bits by target kind, its static choices lifted) covered with the memo
     table MEMO, else, for a register of a host whose registers are REG-WIDTH
     bits (a DEFINSN host's :gpr-width, from its DEFREGS: the 6600's 60), the
     expression wrapped to REG-WIDTH, as the host's tiles wrap theirs;
     when *P2-EGRAPH-FUSE-ENABLED* and ISEL-SUPEROPT-ENABLED-P are true,
     a write of 64 bits or less or a store to main memory that reads no
     place wider than 64 bits (ENGINE-LEAVES-P) also goes through the
     ported superoptimization engines (Pieces 2, 4, 5) with PROVE-SAME proof
     gating and host MCA cost comparison (Piece 1), proved with the guest's
     state SLOTS (the PPU's when nil)"
    (lambda (target e assume guards)
     (block cover-strategy-write
      (let* ((kind (write-kind target)) (at (and (eq kind :i64) (eq (car target) :slot) (<= (third target) 32) (word-place target))))
        ;; a narrow slot of a host that holds a scalar in a vector register: that register, 0 beside the word
        (when at
          (return-from cover-strategy-write
            (multiple-value-bind (c p) (funcall (cover-strategy memo slots reg-width) (list :slot (second target) 128)
                                                `(ash (wrap ,(third target) ,e) ,at) assume guards)
              (values c (and c (list :op :word :i64 '(:v128) p))))))
        (if (eq kind :call)
            (if (and (consp e) (eq (car e) :call) (core:find-call (second e)))
                (let ((cost (if *call-cost* (funcall *call-cost* (second e)) 1000)))
                  (values cost e))
                (values nil nil))
            (let* ((store (eq kind :effect))
                   (w (if (eq (car target) :slot) (third target) 64))
                   (raw (simp (if store e `(wrap ,(if (eq kind :v128) 128 64) ,e))))
                   (expr (static-split (or (and guards (lane-index-fields raw) (static-split-lanes raw (funcall guards) t)) raw))))
              (multiple-value-bind (best-c best-p)
                  (multiple-value-bind (c p)
                      (multiple-value-bind (c p) (cover-shared expr kind memo)
                        ;; no cover: try substituting guard-fixed fields first (avoids splitting
                        ;; remaining lane index fields when the host takes them directly), then
                        ;; STATIC-SPLIT-LANES over any remaining small lane-index fields
                        (let* ((gs (and (null c) guards (funcall guards)))
                               (fx (and (null c) gs (lane-index-fields expr)
                                        (let ((y (subst-guard-fields expr gs *field-widths* #'field-value-in)))
                                          (and (not (equal y expr)) (static-split (simp y)))))))
                          (multiple-value-bind (c p) (if fx (cover-whole fx kind nil memo) (values c p))
                            (let ((lx (and (null c) (lane-index-fields expr) (static-split-lanes expr gs))))
                              (if (and lx (cover-0 (static-split (loop with y = lx
                                                                       while (and (consp y) (eq (car y) 'if) (= (length y) 4)
                                                                                  *static-p* (funcall *static-p* (second y)))
                                                                       do (setq y (third y))
                                                                       finally (return y)))
                                                   kind nil memo))
                                  (cover-whole (static-split lx) kind nil memo)
                                  (values c p))))))
                    ;; no cover: the same value with its and-nots as masks (MASK-AND-NOT), the SPU's branch targets, and a
                    ;; shift's count as its low bits where a test bounds it (BOUNDED-COUNTS), ARM's shifts by a register
                    (let* ((m (and (null c) (mask-and-not (bounded-counts expr #'uwidth))))
                           (alt (and m (not (equal m expr)) (static-split (simp m)))))
                      (multiple-value-bind (c p) (if (and alt (not (equal alt expr))) (cover alt kind nil memo) (values c p))
                        ;; no cover: the value at the host's register width, which SIMP drops where the value
                        ;; fits (a host of 64-bit registers never comes here)
                        (let ((hx (and (null c) (eq kind :i64) (/= reg-width 64)
                                       (static-split (simp `(wrap ,reg-width ,e))))))
                          (multiple-value-bind (c p) (if (and hx (not (equal hx expr)))
                                                         (progn (setq expr hx) (cover hx kind nil memo))
                                                         (values c p))
                            ;; a next pc: also its spellings of branchsel.lisp, the cheaper kept
                            (cover-next-pc c p expr kind memo target))))))
                (cond
                  ;; the engines' pieces model integers of 64 bits or less and main memory's stores
                  ((and *p2-egraph-fuse-enabled* (isel-superopt-enabled-p)
                        (or (eq kind :i64) (eq (car target) :store))
                        (engine-leaves-p expr))
                   (multiple-value-bind (c p)
                       (port-improve-cover expr kind w best-c best-p
                                           :memo memo :fields *field-widths*
                                           :reg-width 64 :slots (or slots (port-active-slots))
                                           :isa *prove-isa* :guards-fn guards
                                           :allow-stoke t)
                     (values c p best-c best-p)))
                  ;; a vector write the cover found no plan for, or one dearer than the threshold: the forms
                  ;; whose immediate the hole engine solves (PORT-IMM-IMPROVE)
                  ((and *p2-egraph-fuse-enabled* (isel-superopt-enabled-p) (eq kind :v128)
                        (or (null best-c) (> best-c (port-stoke-threshold kind))))
                   (multiple-value-bind (c p)
                       (port-imm-improve expr kind 128 best-c best-p
                                         :memo memo :fields *field-widths* :slots (or slots (port-active-slots))
                                         :isa *prove-isa* :guards-fn guards)
                     (values c p best-c best-p)))
                  (t (values best-c best-p))))))))))

  (defun normal-cover-strategy (leaves)
    "the tree cover as a strategy for a front whose expressions are already
     in their normal form (a DEFINSN host's, WIDTH-NORMAL): covered as they
     are, LEAVES ((field . width) ...) the free operands, a fresh memo table
     per write"
    (lambda (target e assume guards-fn)
      (declare (ignore assume))
      (let* ((kind (write-kind target))
             (memo (make-hash-table :test 'equal))
             (w (if (eq (car target) :slot) (third target) 64)))
        (multiple-value-bind (best-c best-p) (multiple-value-bind (c p) (cover-whole e kind leaves memo)
                                               (cover-next-pc c p e kind memo target leaves))
          (if (and *p2-egraph-fuse-enabled* (isel-superopt-enabled-p))
              (multiple-value-bind (c p)
                  (port-improve-cover e kind w best-c best-p
                                      :memo memo :cover-leaves leaves
                                      :fields leaves :reg-width w
                                      :isa *prove-isa* :guards-fn guards-fn
                                      :allow-stoke (null best-c))
                (values c p best-c best-p))
              (values best-c best-p))))))

  (defun one-write-result (insn front strategy)
    "for a front of one case with one write ((:gpr dest) or (:store)):
     -> cost, plan and guards of its variant (SEARCH-VARIANTS), or nil"
    (let ((v (first (search-variants insn front strategy))))
      (and v (values (first v) (cdr (first (third v))) (second v)))))

  (defvar *eg-rounds* 4 "rounds of saturation per write's e-graph")
  (defvar *eg-limit* 1500 "nodes per write's e-graph")

  (defun eg-tile (x kind &optional also)
    "-> cost and plan of expression X as an operand of KIND (:i64, or
     :effect for a store), tiled over its e-graph: saturated with the
     axioms, seeded with the pair's spellings. ALSO: another spelling of X,
     put in its class first"
    (let* ((g (eg-new :fields *field-widths*)) (root (eg-add g x)))
      (when also (eg-union g root (eg-add g also)))
      (eg-saturate g :rounds *eg-rounds* :limit *eg-limit*)
      (eg-seed g kind)
      (eg-cover g root kind (make-hash-table :test 'equal))))

  (defun egraph-strategy ()
    "the e-graph as a strategy: a write's expression, the tree cover's
     spelling (static choices lifted) and the raw one in one class, tiled
     over its saturated e-graph"
    (lambda (target e assume guards)
      (declare (ignore assume guards))
      (let* ((kind (write-kind target))
             (store (eq kind :effect))
             (w (if (eq kind :v128) 128 64)))
        (eg-tile (static-split (simp (if store e `(wrap ,w ,e)))) kind
                 (and (not store) `(wrap ,w ,e))))))

  (defun synth-strategy (&key slots isa enumerate-only)
    "CEGIS as a strategy: a write's expression (wrapped to 64 bits, static
     choices lifted) synthesised from the host's tiles (the tree cover, then
     the e-graph, trying each subterm), every candidate proved against it at
     the width of its place, under the case's guards and the register fields
     it pins (SLOTS: the pair's (:slot s) widths; ISA: the guest's registers)"
    (lambda (target e assume guards-fn)
      (let* ((host *isel-host*) (guards (funcall guards-fn))
             (w (if (eq (car target) :slot) (third target) 64))
             (fields (mapcar #'car *field-widths*))
             (pins (remove-if-not (lambda (a) (member (car a) fields)) assume)))
        (flet ((pre (tests) `(and ,@guards ,@tests ,@(mapcar (lambda (a) `(= ,(car a) ,(cdr a))) pins))))
          (synth-plan (static-split (simp `(wrap 64 ,e))) w
                      :fields fields :widths *field-widths* :pins pins :enumerate-only enumerate-only
                      :cover-fn (lambda (y)
                                  (multiple-value-bind (c plan) (cover y :i64 nil (make-hash-table :test 'equal))
                                    (if c (values c plan) (eg-tile y :i64))))
                      :test-of (lambda (tests)
                                 (let ((fn (eval `(function (lambda ,fields (declare (ignorable ,@fields)) ,(pre tests))))))
                                   (lambda (vs) (apply fn vs))))
                      :prove (lambda (x xw plan tests)
                               (let ((h (catch 'unprovable (host-plan-expr plan host))))
                                 (if (and (consp h) (eq (car h) :unsupported))
                                     h
                                     (prove-same `(wrap ,xw ,x) `(wrap ,xw (wrap 64 ,h))
                                                 :fields *field-widths* :slots slots :assume (pre tests)
                                                 :isa isa))))))))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun same-plan-case-p (a b)
    "A cheaper variant must still apply to the same inputs and make the same writes."
    (and (equal (fourth a) (fourth b))
         (equal (second a) (second b))
         (equal (mapcar #'car (third a)) (mapcar #'car (third b)))))

  (defun best-proved-variant (old candidates prove)
    "Keep OLD on ties. Check only strict improvements, cheapest first, against the guest."
    (or (find-if (lambda (v)
                   (and (or (null old) (and (< (first v) (first old)) (same-plan-case-p old v)))
                        (eq :proved (car (funcall prove v)))))
                 (stable-sort (copy-list candidates) #'< :key #'first))
        old))

  (defun within-search-size-p (expr limit)
    "Stop at LIMIT even on a large shared lane DAG."
    (labels ((visit (x)
               (and (>= (decf limit) 0) (or (atom x) (every #'visit (cdr x))))))
      (visit expr)))

  (defun plan-synth-p (expr kind)
    ;; Enumeration has integer samples for scalar leaves. In particular a
    ;; 128-bit register is not an unconstrained 64-bit sample.
    (and (eq kind :i64) (within-search-size-p expr *synth-size*) (engine-leaves-p expr)
         (dynamic-leaves expr) (not (unsampled expr (mapcar #'car *field-widths*)))
         (every (lambda (op)
                  (member op '(wrap sext ash + - * logand logior logxor lognot logandc1 logandc2
                               b2i bit-at logbitp logtest if = /= < <= > >= zerop not and or
                               clz ctz logcount rotl rotr bswap ldb byte)))
                (form-ops expr))))

  (defun best-search-variants (insn items cover slots isa prove)
    "Compare complete cases after CASE-VARIANT prices shared subplans. An engine
     that misses a write may keep the cover for it. All use the emitter's tiles."
    (let ((eg (egraph-strategy)) (synth (synth-strategy :slots slots :isa isa :enumerate-only t))
          (memo (make-hash-table :test 'equal))
          (*synth-iterations* (min 2 *synth-iterations*))
          (*synth-pool* (min 8 *synth-pool*))
          (*synth-holes-enabled* nil) (*synth-stoke-enabled* nil)
          (*synth-stats* nil) (*seed* 12345))
      (labels ((choices (target e assume guards)
                 (let ((key (list target e assume)))
                   (or (gethash key memo)
                       (setf (gethash key memo)
                             (let* ((base (multiple-value-list (funcall cover target e assume guards)))
                                    (kind (write-kind target))
                                    (try (and (member kind '(:i64 :effect))
                                              (not (eql 0 (first base))) (within-search-size-p e 64))))
                               (flet ((candidate (strategy)
                                        (multiple-value-bind (cost plan) (funcall strategy target e assume guards)
                                          (if cost (list (port-plan-cost plan cost kind) plan) base))))
                                 (list base
                                       (if try (candidate eg) base)
                                       (if (and try (plan-synth-p e kind))
                                           (let ((*synth-bound* (min *synth-bound* (or (first base) *synth-bound*))))
                                             (candidate synth))
                                           base))))))))
               (run (item index)
                 (search-variants insn (lambda (i) (declare (ignore i)) (list item))
                                  (lambda (target e assume guards)
                                    (values-list (nth index (choices target e assume guards)))))))
        (loop for item in items append
          (let* ((base (run item 0))
                 (others (remove-duplicates (append (run item 1) (run item 2)) :test #'equal)))
            (if base
                (loop for old in base collect (best-proved-variant old others prove))
                (let ((new (best-proved-variant nil others prove)))
                  (and new (list new))))))))))
