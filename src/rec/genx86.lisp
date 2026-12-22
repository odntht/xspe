;;;; genx86.lisp - emitters made from isel plans, at build time: the x86-64 and IA-32 forms of a plan.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The host layer of gen.lisp (its header) for the x86 family: GEN-PLAN writes the code of a plan's forms
;;;; (rec-dest, then x86-emit; two-address forms, flags pairs, the 128-bit registers, the block's pool), and the
;;;; plan's questions only the host's forms answer (TILE-OF, a form's result in an operand, the pool's operands).

(in-package :rec)

(eval-when (:compile-toplevel :load-toplevel :execute)

  (defun form-units (name)
    "the cost-model units of the host's form NAME (1 when it has no price)"
    (let ((f (and name (isa.x86::x86-form-named name)))) (or (and f (isa.x86::x86-form-cost-units f)) 1)))

  (defun spill-key-price (kind reads)
    "the cost-model units of a value of KIND (:i64, :v128) kept in the spill area and read READS times: its
     first reader stores it (rec-spill-out) and each other reader loads it (rec-spill-in), with the forms
     those emit on the build's host"
    (let ((store (form-units (if (eq kind :v128) (rec-vmove-form-name :store) (rec-glue-form-name :store 64))))
          (load (form-units (if (eq kind :v128) (rec-vmove-form-name :load) (rec-glue-form-name :load 64)))))
      (+ store (* (max 0 (1- reads)) load))))

  (defun copy-units (kind)
    "the cost-model units of the copy of a value of KIND (:i64, :v128) that a tied form takes (gen.lisp,
     SPILL-KEY-COST): the form REC-MOV or REC-VMOV writes on the build's host; 0 for another kind"
    (case kind
      (:v128 (form-units (rec-vmove-form-name :mov)))
      (:i64 (form-units (rec-glue-form-name :move nil)))
      (t 0)))

  (defun host-tile-traps-p (op)
    "does the host's form OP (x86-64's or IA-32's: the register map's :host) trap itself where the
     instruction's conditions hold (DIV: isel's :traps)?"
    (getf (funcall (find-symbol (if (rec-i386-p) "I386-TILE-OF" "X86-TILE-OF") :isel) op) :traps))

  (defun tile-lookup (op)
    "the host's tile OP (x86.lisp's or i386.lisp's), or nil"
    (funcall (find-symbol (if (rec-i386-p) "I386-TILE-OF" "X86-TILE-OF") :isel) op))

  (defun tile-of (op)
    "the host's tile OP (the register map's :host: x86.lisp's or i386.lisp's)"
    (or (tile-lookup op)
        (error "no ~(~A~) tile ~S" (rec-host-key) op)))
  (defun rec-find-form (name)
    "the host's form NAME (read in any package), which the build's host CPU
     runs: on IA-32 the build model has it (src/isa/i386/model.lisp)"
    (if (rec-i386-p)
        (let ((f (funcall (i386-sym "I386-FORM") (intern (symbol-name name) :isa.i386))))
          (unless (and f (funcall (i386-sym "I386-FORM-IN-MODEL-P") f))
            (error "the build's i386 model has no form ~S" name))
          f)
        (if (x86-form-host-p name)
            (find-x86-form name)
            (error "the build CPU cannot run ~S" name))))
  (defun form-imm-bytes (form)
    "trailing immediate bytes emitted after disp32 by X86-EMIT-MEM (X86-EMIT-TAIL)"
    (let ((e (x86f-enc form)))
      (+ (isa.x86::x86e isa.x86::imm e)
         (isa.x86::x86e isa.x86::imm2 e))))
  (defun pool-operand-form-p (op i)
    "may operand I of the plain form OP be the block's pool, read where it
     lies: its r/m, 128 bits of memory there, only read, with no second
     immediate or is4 register byte (REC-X86-POOL patches disp32 before
     any trailing immediate)?"
    (and (not (rec-i386-p)) (symbolp op)
         (let* ((tile (tile-lookup op))
                (form (and tile (not (getf tile :mem)) (x86-form-host-p op) (find-x86-form op)))
                (ops (and form (x86f-operands form)))
                (o (and ops (find (nth i (getf tile :params)) ops :key #'first))))
           (and o (eq o (isa.x86::x86-mem-operand ops)) (= (isa.x86::x86-mem-width o) 128)
                (not (member (fifth o) '(:w :rw)))
                (notany (lambda (f)
                          (destructuring-bind (w pos) (isa.x86::x86-enc-field f)
                            (/= (ldb (byte w pos) (x86f-enc form)) 0)))
                        '(isa.x86::imm2 isa.x86::is4))))))
  (defvar *op-steps* (make-hash-table :test 'equal) "tile operation -> OP-STEPS of it")
  (defun op-steps (op)
    "tile operation OP as the forms it runs with their constraints (isel's X86-TILE-STEPS), nil for a
     plain form, which the plain emitter writes"
    (multiple-value-bind (v hit) (gethash op *op-steps*)
      (if hit
          v
          (setf (gethash op *op-steps*)
                (and (not (eq op :when))
                     (not (and (consp op) (member (car op) '(:mem :smem :xmm :fpflags))))
                     (isel::x86-tile-steps op (tile-of op) #'rec-find-form))))))
  (defun fixed-temps (op)
    "the scratch registers a tile with fixed registers takes beyond its operands' (GEN-STEPS): its
     result, which passes over each fixed register, and each operand copied out of one; nil for a tile
     with none"
    (let ((steps (op-steps op)) (fixed nil) (copies 0))
      (dolist (s steps)
        (let ((c (isel::x86-constraints (getf s :form))))
          (setq fixed (remove-duplicates (append fixed (mapcar #'car (getf s :ins)) (getf c :outs) (mapcar #'car (getf s :setup)))))
          (when (or (getf s :setup) (some (lambda (i) (not (assoc (car i) (getf s :swap)))) (getf s :ins)))
            (incf copies (count-if (lambda (b) (and (consp (cdr b)) (not (eq (car b) (getf c :dest))))) (getf s :bind))))))
      (and fixed (+ 1 (length fixed) copies))))
  (defun implicit-result-p (op)
    "is tile OP's result in a register its form's encoding does not name (MUL's RDX)? Such a tile takes
     its operands' registers (GEN-STEPS): no variant shares or spills its values"
    (and (some (lambda (s) (getf s :from)) (op-steps op)) t))
  (defvar *widen-forms* nil "((mode . form) ...): WIDEN-FORM's answers")
  (defun widen-form (f)
    "the form of F's description that widens an 8-bit result (isel's X86-WIDEN-FORM), one the build's
     host runs"
    (let ((mode (isel::x86-form-mode f)))
      (or (cdr (assoc mode *widen-forms*))
          (let ((w (rec-find-form (x86f-name (isel::x86-widen-form f)))))
            (push (cons mode w) *widen-forms*)
            w))))
  (defun symmetric-2-expr-p (expr a b)
    "is EXPR structurally symmetric in A and B (pure bitwise, integer arithmetic, or equality)?"
    (cond ((not (consp expr)) nil)
          ((and (eq (car expr) 'core:wrap) (= (length expr) 3))
           (symmetric-2-expr-p (third expr) a b))
          ((and (eq (car expr) 'core:vmap) (= (length expr) 5)
                (consp (third expr)) (eq (first (third expr)) 'lambda)
                (= (length (second (third expr))) 2)
                (equal (fourth expr) a) (equal (fifth expr) b))
           (destructuring-bind (la lb) (second (third expr))
             (symmetric-2-expr-p (third (third expr)) la lb)))
          ((and (member (car expr) '(logand logior logxor + * min max)) (= (length expr) 3))
           (or (and (equal (second expr) a) (equal (third expr) b))
               (and (equal (second expr) b) (equal (third expr) a))))
          ((and (eq (car expr) 'if) (= (length expr) 4) (consp (second expr))
                (eq (car (second expr)) '=) (= (length (second expr)) 3))
           (let ((t1 (second (second expr))) (t2 (third (second expr))))
             (and (or (and (equal t1 a) (equal t2 b)) (and (equal t1 b) (equal t2 a)))
                  (not (or (equal (third expr) a) (equal (third expr) b)
                           (equal (fourth expr) a) (equal (fourth expr) b))))))
          (t nil)))
  (defvar *comm-pool-swap* (make-hash-table :test 'eq) "x86 op -> COMM-POOL-SWAP-P")
  (defun comm-pool-swap-p (op)
    "may a 2-operand x86 form OP commute its operands so a pool constant at operand 0 moves into
     operand 1's 128-bit memory operand (derived declaratively from the tile's :body)?"
    (if (not (symbolp op))
        nil
        (multiple-value-bind (v hit) (gethash op *comm-pool-swap*)
          (if hit
              v
              (setf (gethash op *comm-pool-swap*)
                    (and (not (pool-operand-form-p op 0))
                         (pool-operand-form-p op 1)
                         (let* ((tile (tile-lookup op))
                                (params (and tile (getf tile :params))))
                           (and (= (length params) 2)
                                (symmetric-2-expr-p (getf tile :body) (first params) (second params))))))))))
  (defvar *pool-operands* (make-hash-table :test 'eq)
    "plan node -> POOL-OPERANDS of it: a subplan the plans repeat as one list stays one list")
  (defun pool-operands (plan)
    "PLAN with each static 128-bit leaf a form may read from memory made
     (:leaf (:pool value)): an operand in the block's pool, no register.
     For commutative 2-operand forms whose operand 0 is a pool leaf and operand 1 is not,
     swap them so operand 0 folds directly into operand 1's memory operand"
    (cond ((or (null plan) (member (car plan) '(:leaf :call))) plan)
          ((gethash plan *pool-operands*))
          (t
           (setf (gethash plan *pool-operands*)
                 (if (eq (car plan) :static)
                     (let ((a (pool-operands (third plan))) (b (pool-operands (fourth plan))))
                       (if (and (eq a (third plan)) (eq b (fourth plan))) plan (list :static (second plan) a b)))
                     (destructuring-bind (op rkind okinds &rest children) (cdr plan)
                       (if (and (= (length children) 2)
                                (eq (first okinds) :v128) (eq (second okinds) :v128)
                                (pool-leaf-p (first children) :v128) (not (mem-leaf-p (first children)))
                                (not (pool-leaf-p (second children) :v128))
                                (comm-pool-swap-p op))
                           (list :op op rkind okinds (pool-operands (second children))
                                 (list :leaf (list :pool (second (first children)))))
                           (let ((new (loop for c in children for k in okinds for i from 0
                                            collect (if (and (eq k :v128) (pool-leaf-p c k) (not (mem-leaf-p c))
                                                             (pool-operand-form-p op i))
                                                        (list :leaf (list :pool (second c)))
                                                        (pool-operands c)))))
                             (if (every #'eq new children) plan (list* :op op rkind okinds new))))))))))
  (defvar *tile-tables* (make-hash-table :test 'equal) "(op . immediate or nil) -> TILE-TABLE's answer, or :none")
  (defun tile-table (op &optional imm)
    "the table of tile OP's result over its vector operands (lutcover.lisp), its immediate IMM, when OP is such a
     bitwise function, read from its semantics; else nil"
    (let* ((key (cons op imm)) (hit (gethash key *tile-tables*)))
      (unless hit
        (let* ((tile (and (symbolp op) (tile-lookup op))) (ks (getf tile :okinds)) (n (count :v128 ks)))
          (setf hit (or (and tile (eq (getf tile :rkind) :v128) (not (getf tile :mem)) (<= 1 n 3)
                             (= (length ks) (if imm (1+ n) n)) (every (lambda (k) (eq k :v128)) (subseq ks 0 n))
                             (let ((fn (eval `(function (lambda ,(getf tile :params) ,(getf tile :body))))))
                               (lut-table-of (lambda (&rest xs) (apply fn (if imm (append xs (list imm)) xs))) n)))
                        :none)
                (gethash key *tile-tables*) hit)))
      (and (integerp hit) hit)))
  (defvar *table-form* :unknown "TABLE-FORM's answer")
  (defun table-form ()
    "the build host's form of three vector registers, the first written over, whose 8-bit immediate is the table of its
     result (VPTERNLOGD), known by its semantics; nil without one"
    (when (eq *table-form* :unknown)
      (setq *table-form*
            (and (not (rec-i386-p))
                 (loop for f in (isa.x86:x86-form-list)
                       for ops = (x86f-operands f)
                       when (and (equal (mapcar #'second ops) '(:reg :vvvv :rm :imm)) (equal (mapcar #'fourth ops) '(128 128 128 8))
                                 (eq (fifth (first ops)) :rw) (x86-form-host-p f)
                                 (let* ((op (x86f-name f))
                                        (tile (find op (isel::x86-tile f) :key (lambda (tl) (getf tl :op)) :test #'equal)))
                                   (when tile
                                     (unless (assoc op isel::*x86-plan-tiles* :test #'equal) (push (cons op tile) isel::*x86-plan-tiles*))
                                     (loop for v in '(0 1 105 128 202 232 255) always (eql (tile-table op v) v)))))
                         return (x86f-name f)))))
    *table-form*)
  (defun bitwise-graph (writes)
    "the plans of WRITES as LUT-COVER reads them: -> the vectors of the nodes (each plan once, after its operands), of
     what each reads (:ZERO and :ONES for a constant of all zeros or ones, which is part of a table and no input) and
     of each bitwise form's table, and the node of each write"
    (let ((ids (isel::plan-id-table (mapcar #'cdr writes))) (index (make-hash-table :test 'eql))
          (nodes nil) (n 0) (ones (1- (ash 1 128))))
      (labels ((bits (p)
                 (let ((v (and (pool-leaf-p p :v128) (not (mem-leaf-p p)) (not (isel::free-symbols-p (second p))) (eval (second p)))))
                   (cond ((eql v 0) :zero) ((eql v ones) :ones))))
               (number (p)
                 (or (gethash (gethash p ids) index)
                     (let* ((args (case (car p) (:op (nthcdr 4 p)) (:static (cddr p))))
                            (imm (and (eq (car p) :op) (eq (second p) (table-form)) (second (car (last p)))))
                            (table (and (eq (car p) :op) (eq (third p) :v128) (tile-table (second p) (and (integerp imm) imm))))
                            (kids (if table
                                      (loop for c in args for k in (fourth p) when (eq k :v128) collect (or (bits c) (number c)))
                                      (mapcar #'number args))))
                       (push (list p kids table) nodes)
                       (setf (gethash (gethash p ids) index) (1- (incf n)))))))
        (let ((roots (mapcar (lambda (w) (number (cdr w))) writes)))
          (setq nodes (nreverse nodes))
          (values (map 'vector #'first nodes) (map 'vector #'second nodes) (map 'vector #'third nodes) roots)))))
  (defun table-cover-writes (writes)
    "WRITES with their bitwise forms covered by the host's table form where that takes fewer instructions (LUT-COVER,
     over all the writes at once): a constant past the first an operand reads from the pool is a load, and so is a
     register that the form would write over while something reads it later. Of covers that cost the same, the one whose
     tables read fewer registers"
    (if (null (table-form))
        writes
        (multiple-value-bind (nodes kids tables roots) (bitwise-graph writes)
          (let ((plain (loop for p across nodes for table across tables
                             when (and table (= (length (fourth p)) 2)) collect (list* (second p) (fourth p) table)))
                (memo (make-array (length nodes) :initial-element nil)) (ones (1- (ash 1 128))) (readers nil) (choice nil))
            (labels ((const-p (x) (pool-leaf-p (svref nodes x) :v128))
                     (free-p (x count) (and (eq (car (svref nodes x)) :op) (<= count 1)))
                     (own-p (i leaves table)
                       ;; does the node's own form read LEAVES and compute TABLE of them?
                       (let ((xs (remove-duplicates (remove-if #'keywordp (svref kids i)))))
                         (and (= (length xs) (length leaves)) (subsetp xs leaves)
                              (eql table (lut-apply (svref tables i) (lut-operands (svref kids i) leaves))))))
                     (plain-of (leaves table)
                       ;; a two-operand form of the plans that computes TABLE of LEAVES: (op okinds operands)
                       (when (= (length leaves) 2)
                         (loop for (op okinds . t2) in plain
                               for xs = (find-if (lambda (xs) (eql table (lut-apply t2 (lut-operands xs leaves)))) (list leaves (reverse leaves)))
                               when xs return (list op okinds xs))))
                     (price (i leaves table count)
                       (if (or (null leaves) (and (null (cdr leaves)) (= table #xF0)))
                           0
                           (+ 1 (* 0.02 (count-if-not #'const-p leaves)) (max 0 (1- (count-if #'const-p leaves)))
                              (if (or (own-p i leaves table) (plain-of leaves table) (some (lambda (x) (free-p x (funcall count x))) leaves))
                                  0 1))))
                     (table-plan (leaves table)
                       ;; the register written over is a value that nothing else reads, the one computed last in the plan (as a
                       ;; rule the longest chain, which then runs before the others hold a register), the last operand a
                       ;; constant. A place left over reads a constant too: a register that one form reads twice is held to the
                       ;; end (SHARED-TEMPS)
                       (let* ((const (find-if #'const-p leaves)) (rest (reverse (remove const leaves)))
                              (a (or (find-if (lambda (x) (free-p x (svref readers x))) rest) (first rest) const))
                              (b (or (find-if (lambda (x) (/= x a)) rest) a))
                              (c (or const (find-if (lambda (x) (and (/= x a) (/= x b))) rest))))
                         (list :op (table-form) :v128 '(:v128 :v128 :v128 (:imm 8 :zext))
                               (build a) (build b) (if c (build c) (list :leaf ones)) (list :leaf (lut-in-order table leaves (list a b c))))))
                     (build-1 (i p)
                       (destructuring-bind (&optional leaves &rest table) (svref choice i)
                         (cond ((null (svref choice i))
                                (case (car p)
                                  (:op (list* :op (second p) (third p) (fourth p) (mapcar #'build (svref kids i))))
                                  (:static (list* :static (second p) (mapcar #'build (svref kids i))))
                                  (t p)))
                               ((null leaves) (list :leaf (if (= table 0) 0 ones)))
                               ((and (null (cdr leaves)) (= table #xF0)) (build (first leaves)))
                               ((own-p i leaves table)
                                (let ((xs (copy-list (svref kids i))))
                                  (list* :op (second p) (third p) (fourth p)
                                         (loop for c in (nthcdr 4 p) for k in (fourth p)
                                               collect (let ((x (and (eq k :v128) (pop xs)))) (if (integerp x) (build x) c))))))
                               ((plain-of leaves table)
                                (destructuring-bind (op okinds xs) (plain-of leaves table)
                                  (list* :op op :v128 okinds (mapcar #'build xs))))
                               (t (table-plan leaves table)))))
                     (build (i) (or (svref memo i) (setf (svref memo i) (build-1 i (svref nodes i))))))
              (multiple-value-bind (best cost plain-cost) (lut-cover kids tables roots #'price)
                ;; (plans with operands in the pool already came through here)
                (cond ((and (< cost plain-cost) (notany #'mem-leaf-p nodes))
                       (setq choice best readers (lut-readers best kids tables roots))
                       (loop for w in writes for r in roots collect (cons (car w) (build r))))
                      (t writes))))))))
  (defun writes-pool-operands (writes)
    (when *writes-pool-memo*
      (multiple-value-bind (hit found) (gethash writes *writes-pool-memo*)
        (when found (return-from writes-pool-operands hit))))
    (let ((res (mapcar (lambda (w) (cons (car w) (pool-operands (cdr w)))) (table-cover-writes writes))))
      (when *writes-pool-memo*
        (setf (gethash writes *writes-pool-memo*) res
              (gethash res *writes-pool-memo*) res))
      res))
  (defun byte-operands (ops mem)
    "a bit per 8-bit general register operand of a form's OPS: 1 its :reg,
     2 its :rm (not when MEM: the r/m is memory). On IA-32 such an operand
     must be one of EAX ECX EDX EBX (emit.lisp, REC-X86-BYTE)"
    (let ((b 0))
      (dolist (o ops b)
        (when (and (eq (third o) 'isa.x86::gpr) (eql (fourth o) 8))
          (cond ((eq (second o) :reg) (setq b (logior b 1)))
                ((and (eq (second o) :rm) (not mem)) (setq b (logior b 2))))))))
  (defun rec-x86-op-feature-mask (op)
    "runtime *REC-HOST-FEATURES* bitmask required by a single x86-64 tile :op OP"
    (cond ((symbolp op) (rec-x86-form-feature-mask op))
          ((and (consp op) (member (car op) '(:xmm :fpflags :mem :smem)))
           (rec-x86-form-feature-mask (second op)))
          ((and (consp op) (eq (car op) :when)) 0)
          (t (let ((steps (op-steps op)) (sm 0))
               (dolist (s steps sm)
                 (setq sm (logior sm (rec-x86-form-feature-mask (getf s :form)))))))))

  (defun rec-x86-plan-feature-mask (plan &optional (memo (make-hash-table :test 'eq)))
    "bitwise OR of *REC-HOST-FEATURES* bits required by every x86-64 host form in PLAN (EQ-memoized on DAGs)"
    (cond ((or (null plan) (atom plan) (member (car plan) '(:leaf :call))) 0)
          ((gethash plan memo))
          (t (setf (gethash plan memo)
                   (cond ((eq (car plan) :static)
                          (logior (rec-x86-plan-feature-mask (third plan) memo)
                                  (rec-x86-plan-feature-mask (fourth plan) memo)))
                         ((eq (car plan) :op)
                          (destructuring-bind (op rkind okinds &rest children) (cdr plan)
                            (declare (ignore rkind okinds))
                            (let ((m (rec-x86-op-feature-mask op)))
                              (dolist (c children m)
                                (setq m (logior m (rec-x86-plan-feature-mask c memo)))))))
                         (t 0))))))

  (defun host-variant-feature-mask (variant)
    "runtime host CPU feature bitmask required by x86-64 VARIANT's emitted forms (0 = baseline x86-64/SSE2)"
    (if (rec-i386-p)
        0
        (let ((m 0) (memo (make-hash-table :test 'eq)))
          (dolist (w (writes-pool-operands (third variant)) m)
            (setq m (logior m (rec-x86-plan-feature-mask (cdr w) memo)))))))

  (defvar *rec-x86-baseline-host* nil
    "cached x86-64 isel host table restricted to baseline (SSE2, feature-mask 0) tiles")

  (defun rec-x86-baseline-host ()
    "x86-64 isel host table restricted to baseline x86-64/SSE2 tiles (feature mask 0)"
    (or *rec-x86-baseline-host*
        (let* ((h (copy-list (isel::isel-host :x86)))
               (keep (lambda (tl) (= (rec-x86-op-feature-mask (getf tl :op)) 0)))
               (base (remove-if-not keep (isel::x86-tiles)))
               (sbase (remove-if-not keep (isel::x86-scalar-tiles)))
               (tbase (remove-if-not keep (isel::x86-div-tiles))))
          (setf (getf h :tiles) (lambda () base)
                (getf h :narrow-tiles) (lambda () sbase)
                (getf h :search-tiles) (lambda () base)
                (getf h :trap-tiles) (lambda () tbase))
          (setq *rec-x86-baseline-host* h))))

  (defun host-baseline-variants (isa name)
    "baseline x86-64/SSE2 proved variants for ISA instruction NAME when an AOT build's primary variants require post-baseline CPU features"
    (when (and (not (rec-i386-p)) (member :cbc-native (core::build-features)))
      (let* ((what (format nil "~(~A~) -> x86-baseline: ~(~A~)" (core::isa-key isa) name))
             (plans (car (isel:auto-pair-plans what isa (rec-x86-baseline-host) :names (list name)))))
        (cdr (assoc name plans)))))

  (defun gen-x86-form-call (name vals)
    "FORM NAME with its operands (in the form's order) VALS"
    (let* ((form (rec-find-form name))
           (ops (x86f-operands form)))
      (flet ((role (role)
               (let ((i (or (position role ops :key #'second)
                            (and (eq role :rm) (position :opreg ops :key #'second)))))
                 (if i (nth i vals) 0))))
        (let ((b8 (byte-operands ops nil)))
          (if (= b8 0)
              `(rec-x86 (rec-form-exact ,name) ,(role :reg) ,(role :rm) ,(role :vvvv) ,(role :imm))
              `(rec-x86-byte (rec-form-exact ,name) ,(role :reg) ,(role :rm) ,(role :vvvv) ,(role :imm)
                             ,b8 0 0))))))

  (defun gen-x86-gpr-xmm-move (to-xmm width dst src)
    "emit GPR<->XMM scalar move: VEX vmovq/vmovd when :avx is built and allowed by *REC-HOST-FEATURES*, else SSE2 movq/movd"
    (let ((vex (if to-xmm
                   (if (= width 64) 'isa.x86::vmovq.xmm.r64/m64 'isa.x86::vmovd.xmm.r32/m32)
                   (if (= width 64) 'isa.x86::vmovq.r64/m64.xmm 'isa.x86::vmovd.r32/m32.xmm)))
          (sse (if to-xmm
                   (if (= width 64) 'isa.x86::movq.xmm.r/m64 'isa.x86::movd.xmm.r/m32)
                   (if (= width 64) 'isa.x86::movq.r/m64.xmm 'isa.x86::movd.r/m32.xmm))))
      (if (and (not (rec-i386-p)) (x86-form-host-p vex))
          `(if (rec-x86-has-feature-p :avx)
               ,(gen-x86-form-call vex (list dst src))
               ,(gen-x86-form-call sse (list dst src)))
          (gen-x86-form-call sse (list dst src)))))

  (defun commutative-2-expr-p (expr a b)
    "true when a 2-operand scalar tile body EXPR is symmetric in parameters A and B"
    (cond ((not (consp expr)) nil)
          ((and (member (car expr) '(core:wrap core:sext)) (= (length expr) 3))
           (commutative-2-expr-p (third expr) a b))
          ((and (= (length expr) 3)
                (member (car expr) '(+ * logand logior logxor)))
           (or (and (equal (second expr) a) (equal (third expr) b))
               (and (equal (second expr) b) (equal (third expr) a))))
          (t nil)))

  (defvar *commutative-2-i64* (make-hash-table :test 'eq) "x86 op -> T/NIL commutative 2-reg :i64")
  (defun commutative-2-i64-op-p (op)
    "declarative commutativity check for 2-operand :i64 x86 tile OP"
    (if (not (symbolp op))
        nil
        (multiple-value-bind (v hit) (gethash op *commutative-2-i64*)
          (if hit
              v
              (setf (gethash op *commutative-2-i64*)
                    (let* ((tile (tile-lookup op))
                           (params (and tile (eq (getf tile :rkind) :i64) (not (getf tile :mem))
                                        (equal (getf tile :okinds) '(:i64 :i64))
                                        (getf tile :params))))
                      (and (= (length params) 2)
                           (commutative-2-expr-p (getf tile :body) (first params) (second params)))))))))

  (defvar *imm0-identity-i64* (make-hash-table :test 'eq)
    "x86 op -> immediate width N when plain 2-operand :i64 reg-imm tile is identity at (ldb (byte N 0) imm) == 0, else nil")
  (defun imm0-identity-i64-width (op)
    "declarative check: for a plain 2-operand :i64 register-immediate tile OP whose :rw destination is the
     full-width register input (no zero-extension lost), return the immediate bit width N when substituting 0
     for the immediate simplifies the tile body to that register input, else nil"
    (if (not (symbolp op))
        nil
        (multiple-value-bind (v hit) (gethash op *imm0-identity-i64*)
          (if hit
              v
              (setf (gethash op *imm0-identity-i64*)
                    (let* ((tile (tile-lookup op))
                           (okinds (and tile (getf tile :okinds)))
                           (params (and tile (getf tile :params)))
                           (form (and tile (not (getf tile :mem)) (eq (getf tile :rkind) :i64)
                                      (= (length params) 2)
                                      (eq (first okinds) :i64)
                                      (consp (second okinds)) (eq (car (second okinds)) :imm)
                                      (rec-find-form op)))
                           (ops (and form (x86f-operands form)))
                           (dest (and ops (find-if (lambda (o) (member (fifth o) '(:w :rw))) ops)))
                           (imm-op (and ops (find :imm ops :key #'second)))
                           (imm-w (and imm-op (fourth imm-op)))
                           (w (if (rec-i386-p) 32 64)))
                      (when (and dest (eq (fifth dest) :rw) (eq (first dest) (first params))
                                 (integerp imm-w) (> imm-w 0)
                                 (eql (fourth dest) w))
                        (let ((s (isel::simp (subst 0 (second params) (getf tile :body)))))
                          (when (or (equal s (first params))
                                    (equal s `(core:wrap ,w ,(first params))))
                            imm-w)))))))))

  (defun gen-x86-op (p kind want new-var emit operands node const-slot)
    "x86-64/IA-32 :op emitter callback for GEN-PLAN-CORE"
    (declare (ignore kind))
    (cond
      ((op-steps (second p))
       (destructuring-bind (op rkind okinds &rest children) (cdr p)
         (declare (ignore rkind children))
         (let ((steps (op-steps op)))
           (gen-steps steps (getf (tile-of op) :params) (funcall operands p) okinds want
                      new-var emit
                      (lambda (form vals) (gen-x86-form-call (x86f-name form) vals))
                      #'isel::x86-constraints
                      (and (some (lambda (s) (getf (isel::x86-constraints (getf s :form)) :byte)) steps)
                           (widen-form (getf (first steps) :form)))))))
      ((and (consp (second p)) (member (car (second p)) '(:xmm :fpflags)))
       ;; scalar float form on values in general registers (:xmm form) or MXCSR flag tile (:fpflags form)
       (destructuring-bind ((x name) rkind okinds &rest children) (cdr p)
         (declare (ignore rkind children))
         (let* ((tile (tile-of (second p)))
                (params (getf tile :params))
                (widths (getf tile :widths))
                (args (funcall operands p))
                (form (rec-find-form name))
                (ops (x86f-operands form))
                (dest (find-if (lambda (o) (member (fifth o) '(:w :rw))) ops))
                (xs (loop for w in widths collect (and w (funcall new-var 'u8))))
                (di (position (first dest) params))
                (d (if (and di (nth di xs)) (nth di xs) (funcall new-var 'u8)))
                (flags (eq x :fpflags))
                (to-gpr (and (not flags) (not (eq (third dest) 'isa.x86::vec))))
                (r (funcall new-var 'u8)))
           (loop for a in args for w in widths for x in xs
                 when w
                   do (funcall emit `(setq ,x (rec-vtemp)))
                      (funcall emit (gen-x86-gpr-xmm-move t w x a))
                      (funcall emit `(rec-temp-free ,a 255)))
           (unless (member d xs)
             (funcall emit `(setq ,d ,(or (find-if #'identity xs) '(rec-vtemp)))))
           (when (or to-gpr flags)
             (funcall emit `(setq ,r (rec-dest ,want 255 255 255))))
           (when flags
             (funcall emit `(rec-fp-status-clear ,r (rec-state-off rec-scratch) ,(getf tile :status-reset))))
           (funcall emit (gen-x86-form-call
                          name
                          (mapcar (lambda (o)
                                    (let ((i (position (first o) params)))
                                      (cond ((eq o dest) (if (or to-gpr (and flags (not (eq (third dest) 'isa.x86::vec)))) r d))
                                            (i (or (nth i xs) (nth i args)))
                                            ((eq (third o) 'isa.x86::vec) d)
                                            (t 0))))
                                  ops)))
           (when flags
             (funcall emit `(rec-fp-status-read ,r (rec-state-off rec-scratch))))
           (unless (or to-gpr flags)
             (funcall emit `(setq ,r (rec-dest ,want 255 255 255)))
             (funcall emit (gen-x86-gpr-xmm-move nil (if (eql (getf tile :rwidth) 32) 32 64) r d)))
           (loop for a in args for w in widths for k in okinds
                 unless (or w (and (consp k) (eq (car k) :imm))) do (funcall emit `(rec-temp-free ,a ,r)))
           (dolist (x (remove-duplicates (cons d (remove nil xs))))
             (funcall emit `(rec-vtemp-free ,x 255)))
           r)))
      ((and (consp (second p)) (not (member (car (second p)) '(:mem :smem))))
       (error "no emitter for the plan node ~S" (second p)))
      (t
       ;; plain form, guest memory (:mem), or declared space (:smem)
       (destructuring-bind (op rkind okinds &rest children) (cdr p)
         (let* ((tile (tile-of op))
                (space (and (consp op) (eq (car op) :smem)))
                (name (if (consp op) (second op) op))
                (params (getf tile :params))
                (pool (find-if #'mem-leaf-p children))
                (args (funcall operands p (lambda (c k)
                                            (if (or (eq k :space) (mem-leaf-p c)) nil (funcall node c k 255)))))
                (form (rec-find-form name))
                (ops (x86f-operands form))
                (mem (getf tile :mem))
                (addr (and mem (let ((i (position 'isel::addr params))) (if i (nth i args) '(rec-no-index)))))
                (scale (let ((i (position 'isel::scale params))) (if i `(ash 1 ,(nth i args)) 1)))
                (disp (let ((i (position 'isel::disp params))) (if i `(sext 64 ,(nth i args)) 0)))
                (dest (find-if (lambda (o) (member (fifth o) '(:w :rw))) ops))
                (store (and mem (eq mem (first dest))))
                (vec (eq rkind :v128))
                (kreg (eq rkind :k64))
                (evex (and (> +rec-nvalias-extra+ 0)
                           (= (isa.x86::x86e isa.x86::evex (isa.x86::x86f-enc form)) 1)))
                (bounce (and (> +rec-nvalias-extra+ 0) (not evex) (or vec (member :v128 okinds))))
                (call-args (if bounce
                               (loop for a in args for k in okinds
                                     collect (if (and a (eq k :v128)) (funcall new-var 'u8) a))
                               args))
                (regargs (loop for a in call-args for k in okinds for pn in params
                               when (and a (eq k rkind) (not (eq pn (first dest))))
                                 collect a))
                (rwin (let ((i (position (first dest) params)))
                        (if i (nth i call-args) 255)))
                (comm (and (not store) (not mem) (not pool) (eq rkind :i64)
                           (= (length regargs) 1) (not (eql rwin 255))
                           (commutative-2-i64-op-p op)))
                (sw-rw (if comm (funcall new-var 'u8) rwin))
                (sw-o1 (if comm (funcall new-var 'u8) (or (first regargs) 255)))
                (r (if store nil (funcall new-var 'u8)))
                (spilled-pool (and pool (funcall const-slot (second (second pool)))))
                (c (and pool (not spilled-pool) (funcall new-var '(unsigned-byte 128)))))
           (when (> (length regargs) 2)
             (error "~S: more than two register inputs" op))
           (when bounce
             (loop for a in args for ca in call-args for k in okinds
                   when (and a (eq k :v128))
                     do (funcall emit `(setq ,ca (rec-vlow ,a)))))
           (when c (funcall emit `(setq ,c (wrap 128 ,(second (second pool))))))
           (when comm
             (let ((o1 (first regargs)))
               (funcall emit
                        `(if (and (/= ,rwin ,want)
                                  (or (= ,o1 ,want)
                                      (and (rec-temp-p ,o1) (not (rec-pinned-p ,o1))
                                           (or (not (rec-temp-p ,rwin)) (rec-pinned-p ,rwin)))))
                             (setq ,sw-rw ,o1 ,sw-o1 ,rwin)
                             (setq ,sw-rw ,rwin ,sw-o1 ,o1)))))
           (unless store
             (funcall emit `(setq ,r (,(cond (vec 'rec-vdest) (kreg 'rec-kdest) (t 'rec-dest))
                                      ,(if (and bounce vec) `(rec-vlow-want ,want) want)
                                      ,sw-rw ,sw-o1 ,(or (second regargs) 255)))))
           (flet ((role (role)
                    (let ((o (or (find role ops :key #'second)
                                 (and (eq role :rm) (find :opreg ops :key #'second)))))
                      (cond ((null o) 0)
                            ((eq o dest) (or r 0))
                            (comm sw-o1)
                            (t (let ((i (position (first o) params)))
                                 (if i (nth i call-args) 0)))))))
             (funcall emit
                      (cond (spilled-pool
                             `(rec-x86-spill (x86-form-index ,name) ,(role :reg) ,spilled-pool ,(role :vvvv) ,(role :imm)))
                            (pool
                             `(rec-x86-pool (x86-form-index ,name) ,(role :reg)
                                            (ldb (byte 64 64) ,c) (ldb (byte 64 0) ,c) ,(role :vvvv)
                                            ,(role :imm) ,(form-imm-bytes form)))
                            (space
                             `(rec-x86-space (rec-form-exact ,name) ,(role :reg) ,addr
                                             ,(role :vvvv) ,(role :imm) ,disp ,scale))
                            ((and mem (/= (byte-operands ops t) 0))
                             `(rec-x86-byte (rec-form-exact ,name) ,(role :reg) 0 ,(role :vvvv) ,(role :imm)
                                            ,(byte-operands ops t) 1 ,addr))
                            (mem
                             `(rec-x86-mem (rec-form-exact ,name) ,(role :reg) ,addr
                                           ,(role :vvvv) ,(role :imm)))
                            ((/= (byte-operands ops nil) 0)
                             `(rec-x86-byte (rec-form-exact ,name) ,(role :reg) ,(role :rm)
                                            ,(role :vvvv) ,(role :imm) ,(byte-operands ops nil) 0 0))
                            (t
                             (let ((id-w (and (not store) (not mem) (not pool) (not space) (not bounce)
                                              (imm0-identity-i64-width op))))
                               (if id-w
                                   (let ((iv (funcall new-var 'u64)))
                                     `(progn
                                        (setq ,iv (wrap 64 ,(role :imm)))
                                        (unless (= (ldb (byte ,id-w 0) ,iv) 0)
                                          (rec-x86 (rec-form-exact ,name) ,(role :reg) ,(role :rm)
                                                   ,(role :vvvv) ,iv))))
                                   `(rec-x86 (rec-form-exact ,name) ,(role :reg) ,(role :rm)
                                             ,(role :vvvv) ,(role :imm))))))))
           (when (and space store)
             (funcall emit `(rec-space-stored ,addr ,(floor (second (getf tile :body)) 8))))
           (loop for a in args for ca in call-args for k in okinds
                 do (cond ((null a))
                          ((eq k :i64) (funcall emit `(rec-temp-free ,a ,(if (or vec kreg) 255 (or r 255)))))
                          ((eq k :v128) (funcall emit `(rec-vtemp-free ,ca ,(if vec r 255))))
                          ((eq k :k64) (funcall emit `(rec-ktemp-free ,a ,(if kreg r 255))))))
           r)))))

  (defun gen-plan (plan kind want &optional share path)
    "-> (values forms result-var vars) emitting PLAN on x86-64 / IA-32"
    (gen-plan-core plan kind want share path #'gen-x86-op :share-want-p t))
  (defun non-evex-vec-bounce-count (plan)
    "extra <16 XMM temporaries a non-EVEX form in PLAN needs to bounce
     xmm16..xmm31 inputs when EVEX vector aliases are configured"
    (let ((op (second plan)))
      (if (and (eq (car plan) :op)
               (> +rec-nvalias-extra+ 0)
               (not (eq op :when))
               (not (and (consp op) (member (car op) '(:cc :cf :cfout :ofout :out :div :cfout1 :ofout1 :xmm :fpflags)))))
          (let* ((name (if (consp op) (second op) op))
                 (form (rec-find-form name)))
            (if (= (isa.x86::x86e isa.x86::evex (isa.x86::x86f-enc form)) 0)
                (loop for c in (cddddr plan) for k in (fourth plan)
                      count (and (eq k :v128) (not (mem-leaf-p c))))
                0))
          0)))
  (defun tied-operand (plan)
    "the operand of PLAN's form that its result is written over, or nil: the parameter of the form's
     destination when the destination is also an input (two-address forms, legacy SSE), as GEN-PLAN's RWIN
     takes it. Not a form with fixed registers (GEN-STEPS copies for its own constraints), a flags pair or
     a store"
    (let ((op (second plan)))
      (and (eq (car plan) :op)
           (not (eq op :when))
           (or (not (consp op)) (member (car op) '(:mem :smem)))
           (not (op-steps op))
           (let* ((tile (tile-of op))
                  (form (rec-find-form (if (consp op) (second op) op)))
                  (dest (find-if (lambda (o) (member (fifth o) '(:w :rw))) (x86f-operands form))))
             (and dest (not (and (getf tile :mem) (eq (getf tile :mem) (first dest))))
                  (position (first dest) (getf tile :params)))))))
  (defun result-in-operand-p (plan)
    "is PLAN a form (no flags pair, no implicit result) whose destination
     is one of its register operands (a two-address form: REC-DEST)?"
    (let ((op (second plan)))
      (and (not (eq op :when))
           (not (and (consp op) (keywordp (car op))))
           (let* ((tile (tile-of op))
                  (params (getf tile :params))
                  (form (rec-find-form (if (consp op) (second op) op)))
                  (dest (find-if (lambda (o) (member (fifth o) '(:w :rw))) (x86f-operands form)))
                  (i (and dest (not (getf tile :mem)) (position (first dest) params))))
             (and i (eq (nth i (fourth plan)) :i64)))))))
