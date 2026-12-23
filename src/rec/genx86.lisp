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
    (let ((store (form-units (if (eq (kind-class kind) :v128) (rec-vmove-form-name :store kind) (rec-glue-form-name :store 64))))
          (load (form-units (if (eq (kind-class kind) :v128) (rec-vmove-form-name :load kind) (rec-glue-form-name :load 64)))))
      (+ store (* (max 0 (1- reads)) load))))

  (defun copy-units (kind)
    "the cost-model units of the copy of a value of KIND (:i64, :v128) that a tied form takes (gen.lisp,
     SPILL-KEY-COST): the form REC-MOV or REC-VMOV writes on the build's host; 0 for another kind"
    (case kind
      ((:v128 :v256) (form-units (rec-vmove-form-name :mov kind)))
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
     lies: its r/m, a whole register's bits of memory there, only read, with no second
     immediate or is4 register byte (REC-X86-POOL patches disp32 before
     any trailing immediate)?"
    (and (not (rec-i386-p)) (symbolp op)
         (let* ((tile (tile-lookup op))
                (form (and tile (not (getf tile :mem)) (x86-form-host-p op) (find-x86-form op)))
                (ops (and form (x86f-operands form)))
                (o (and ops (find (nth i (getf tile :params)) ops :key #'first))))
           (and o (eq o (isa.x86::x86-mem-operand ops)) (member (fourth o) '(128 256)) (= (isa.x86::x86-mem-width o) (fourth o))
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
  (defun tile-expr (tile)
    "what TILE computes, as an expression to read: a wide one's lane, the same in each (isel's X86-YMM-TILES)"
    (if (eq (getf tile :rkind) :v256) (third (first (getf tile :lanes))) (getf tile :body)))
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
                                (symmetric-2-expr-p (tile-expr tile) (first params) (second params))))))))))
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
                                (eq (kind-class (first okinds)) :v128) (eq (kind-class (second okinds)) :v128)
                                (pool-leaf-p (first children) :v128) (not (mem-leaf-p (first children)))
                                (not (pool-leaf-p (second children) :v128))
                                (comm-pool-swap-p op))
                           (list :op op rkind okinds (pool-operands (second children))
                                 (list :leaf (list :pool (second (first children)))))
                           (let ((new (loop for c in children for k in okinds for i from 0
                                            collect (if (and (pool-leaf-p c k) (not (mem-leaf-p c))
                                                             (pool-operand-form-p op i))
                                                        (list :leaf (list :pool (second c)))
                                                        (pool-operands c)))))
                             (if (every #'eq new children) plan (list* :op op rkind okinds new))))))))))
  (defun bitwise-2-expr-kind (expr a b)
    "classify a 2-operand :v128 bitwise tile body EXPR over params A, B:
     :and, :or, :xor, :andn ((~a)&b), :andn-rev (a&(~b)), or nil"
    (labels ((not-of (e v)
               (cond ((and (consp e) (eq (car e) 'core:wrap) (= (length e) 3)) (not-of (third e) v))
                     ((and (consp e) (eq (car e) 'lognot) (= (length e) 2)) (equal (second e) v))
                     (t nil))))
      (cond ((not (consp expr)) nil)
            ((and (eq (car expr) 'core:wrap) (= (length expr) 3))
             (bitwise-2-expr-kind (third expr) a b))
            ((and (eq (car expr) 'core:vmap) (= (length expr) 5)
                  (consp (third expr)) (eq (first (third expr)) 'lambda)
                  (= (length (second (third expr))) 2)
                  (equal (fourth expr) a) (equal (fifth expr) b))
             (destructuring-bind (la lb) (second (third expr))
               (bitwise-2-expr-kind (third (third expr)) la lb)))
            ((/= (length expr) 3) nil)
            ((eq (car expr) 'logior)
             (when (or (and (equal (second expr) a) (equal (third expr) b))
                       (and (equal (second expr) b) (equal (third expr) a)))
               :or))
            ((eq (car expr) 'logxor)
             (when (or (and (equal (second expr) a) (equal (third expr) b))
                       (and (equal (second expr) b) (equal (third expr) a)))
               :xor))
            ((eq (car expr) 'logand)
             (let ((e1 (second expr)) (e2 (third expr)))
               (cond ((or (and (equal e1 a) (equal e2 b)) (and (equal e1 b) (equal e2 a))) :and)
                     ((or (and (not-of e1 a) (equal e2 b)) (and (equal e1 b) (not-of e2 a))) :andn)
                     ((or (and (not-of e1 b) (equal e2 a)) (and (equal e1 a) (not-of e2 b))) :andn-rev)
                     (t nil))))
            (t nil))))
  (defvar *bitwise-2-kind* (make-hash-table :test 'eq) "x86 op -> BITWISE-2-EXPR-KIND")
  (defun bitwise-2-kind (op)
    "declarative bitwise class of x86 tile OP of two whole vector registers, or nil"
    (if (not (symbolp op))
        nil
        (multiple-value-bind (v hit) (gethash op *bitwise-2-kind*)
          (if hit
              v
              (setf (gethash op *bitwise-2-kind*)
                    (let* ((tile (tile-lookup op))
                           (v (getf tile :rkind))
                           (params (and tile (eq (kind-class v) :v128) (not (getf tile :mem))
                                        (equal (getf tile :okinds) (list v v))
                                        (getf tile :params))))
                      (and (= (length params) 2)
                           (bitwise-2-expr-kind (tile-expr tile) (first params) (second params)))))))))
  (defvar *ternlog-available* :unknown "cached T/NIL for TERNLOG-AVAILABLE-P")
  (defun ternlog-available-p ()
    "does the build host support 128-bit EVEX VPTERNLOGD?"
    (if (not (eq *ternlog-available* :unknown))
        *ternlog-available*
        (setq *ternlog-available*
              (let ((op 'isa.x86::vpternlogd.xmm.xmm.xmm/m128.imm8))
                (and (not (rec-i386-p))
                     (x86-form-host-p op)
                     (or (cdr (assoc op isel::*x86-plan-tiles* :test #'equal))
                         (let* ((f (isa.x86:find-x86-form op))
                                (tile (and f (find op (isel::x86-tile f)
                                                   :key (lambda (ti) (getf ti :op)) :test #'equal))))
                           (when tile
                             (push (cons op tile) isel::*x86-plan-tiles*)
                             t)))
                     t)))))
  (defun writes-refcount (writes)
    "EQ hash table mapping each plan node in WRITES to its structural parent reference count
     (using ISEL::PLAN-ID-TABLE so structurally shared subplans match GEN.LISP's SHARED-TEMPS)"
    (let* ((ids (isel::plan-id-table (mapcar #'cdr writes)))
           (id-rc (make-hash-table :test 'eql))
           (visited (make-hash-table :test 'eql))
           (rc (make-hash-table :test 'eq)))
      (labels ((visit (p)
                 (when (consp p)
                   (let ((id (gethash p ids)))
                     (when id
                       (incf (gethash id id-rc 0))
                       (unless (gethash id visited)
                         (setf (gethash id visited) t)
                         (cond ((eq (car p) :static)
                                (visit (third p))
                                (visit (fourth p)))
                               ((eq (car p) :op)
                                (dolist (c (cddddr p)) (visit c))))))))))
        (dolist (w writes) (visit (cdr w)))
        (maphash (lambda (p id)
                   (setf (gethash p rc) (gethash id id-rc 0)))
                 ids)
        (values rc ids))))
  (defun ternlog-fuse-writes (writes)
    "collapse single-use 2+ op :v128 bitwise trees with <=3 inputs into a single VPTERNLOGD
     on AVX-512VL hosts whenever doing so strictly reduces x86 instruction count"
    (if (not (ternlog-available-p))
        writes
        (multiple-value-bind (rc ids) (writes-refcount writes)
          (let ((memo (make-hash-table :test 'eq)))
            (labels ((unpool (n)
                       (if (mem-leaf-p n) (list :leaf (second (second n))) n))
                     (node-id (n)
                       (let ((u (unpool n)))
                         (or (gethash u ids) u)))
                     (same-node-p (a b)
                       (equal (node-id a) (node-id b)))
                   (bitop-p (n)
                     (and (consp n) (eq (car n) :op) (eq (kind-class (third n)) :v128)
                          (bitwise-2-kind (second n))))
                   (collapsible-p (n)
                     (and (bitop-p n) (<= (gethash n rc 0) 1)))
                   (collect (root)
                     "greedily expand collapsible bitwise children under ROOT while keeping <=3 inputs;
                      -> (values collapsed-set inputs old-ops old-loads)"
                     (let ((collapsed (make-hash-table :test 'eq))
                           (inputs nil)
                           (bare-pool nil)
                           (ops 0))
                       (setf (gethash root collapsed) t ops 1)
                       (labels ((add-in (n)
                                  (let ((u (unpool n)))
                                    (unless (member u inputs :test #'same-node-p)
                                      (push u inputs))
                                    (when (and (not (mem-leaf-p n)) (pool-leaf-p u :v128)
                                               (not (member u bare-pool :test #'same-node-p)))
                                      (push u bare-pool))))
                                (leaves-of (n)
                                  (if (gethash n collapsed)
                                      (append (leaves-of (fifth n)) (leaves-of (sixth n)))
                                      (list n)))
                                (try-expand (n)
                                  ;; expand child N if collapsible and its two children keep total <=3 inputs
                                  (when (and (collapsible-p n) (not (gethash n collapsed)))
                                    (let* ((cur (remove (unpool n) inputs :test #'same-node-p))
                                           (c0 (unpool (fifth n)))
                                           (c1 (unpool (sixth n)))
                                           (cand cur))
                                      (unless (member c0 cand :test #'same-node-p) (push c0 cand))
                                      (unless (member c1 cand :test #'same-node-p) (push c1 cand))
                                      (when (<= (length cand) 3)
                                        (setf (gethash n collapsed) t)
                                        (incf ops)
                                        (setq inputs nil bare-pool nil)
                                        (dolist (lf (leaves-of root)) (add-in lf))
                                        t)))))
                         (add-in (fifth root))
                         (add-in (sixth root))
                         (let ((queue (list (fifth root) (sixth root))))
                           (loop while queue
                                 do (let ((n (pop queue)))
                                      (when (try-expand n)
                                        (setq queue (append queue (list (fifth n) (sixth n))))))))
                         (values collapsed (nreverse inputs) ops (length bare-pool)))))
                   (eval-tt (root collapsed x0 x1 x2)
                     (let ((imm 0))
                       (dotimes (bits 8 imm)
                         (let ((b0 (ldb (byte 1 2) bits))
                               (b1 (ldb (byte 1 1) bits))
                               (b2 (ldb (byte 1 0) bits)))
                           (labels ((ev (n)
                                      (if (gethash n collapsed)
                                          (let ((va (ev (fifth n))) (vb (ev (sixth n))))
                                            (ecase (bitwise-2-kind (second n))
                                              (:and (logand va vb))
                                              (:or (logior va vb))
                                              (:xor (logxor va vb))
                                              (:andn (logand (logxor va 1) vb))
                                              (:andn-rev (logand va (logxor vb 1)))))
                                          (let ((u (unpool n)))
                                            (cond ((same-node-p u x0) b0)
                                                  ((same-node-p u x1) b1)
                                                  ((same-node-p u x2) b2)
                                                  (t (error "ternlog: unknown input ~S" u)))))))
                             (when (= (ev root) 1)
                               (setq imm (logior imm (ash 1 bits)))))))))
                   (free-dest-p (x)
                     "will VPTERNLOGD's tied x0 operand be overwritten in-place without a copy or extra temp?"
                     (or (and (consp x) (eq (car x) :op) (<= (gethash x rc 0) 1))
                         (pool-leaf-p x :v128)))
                   (prefer-dest (in-list)
                     "place a non-shared computed :op (or fresh pool temp) first so VPTERNLOGD overwrites it in-place"
                     (let ((best (or (find-if (lambda (x)
                                                (and (consp x) (eq (car x) :op) (<= (gethash x rc 0) 1)))
                                              in-list)
                                     (find-if (lambda (x) (pool-leaf-p x :v128)) in-list))))
                       (if best (cons best (remove best in-list :test #'eq :count 1)) in-list)))
                   (fuse (p)
                     (cond ((or (null p) (member (car p) '(:leaf :call))) p)
                           ((gethash p memo))
                           (t
                            (setf (gethash p memo)
                                  (cond
                                    ((eq (car p) :static)
                                     (let ((a (fuse (third p))) (b (fuse (fourth p))))
                                       (if (and (eq a (third p)) (eq b (fourth p)))
                                           p (list :static (second p) a b))))
                                    ((bitop-p p)
                                     (multiple-value-bind (collapsed raw-ins old-ops old-loads) (collect p)
                                       (let* ((pool-cand (and (> (length raw-ins) 1)
                                                              (find-if (lambda (u) (pool-leaf-p u :v128)) raw-ins)))
                                              (rest-ins (if pool-cand
                                                            (remove pool-cand raw-ins :test #'same-node-p :count 1)
                                                            raw-ins))
                                              (ord (prefer-dest rest-ins))
                                              (x0 (first ord))
                                              (x1 (or (second ord) x0))
                                              (x2 (or pool-cand (third ord) x1))
                                              (fold-x2 (and pool-cand t))
                                              (new-loads (count-if (lambda (u) (pool-leaf-p u :v128))
                                                                   (remove-duplicates (list x0 x1) :test #'same-node-p)))
                                              (copy-cost (if (free-dest-p x0) 0 1))
                                              (old-cost (+ old-ops old-loads))
                                              (new-cost (+ 1 new-loads copy-cost)))
                                         (if (and (>= old-ops 2) (>= (length raw-ins) 1) (<= (length raw-ins) 3)
                                                  (< new-cost old-cost))
                                             (let* ((imm (eval-tt p collapsed x0 x1 x2))
                                                    (r0 (fuse x0))
                                                    (r1 (if (same-node-p x1 x0) r0 (fuse x1)))
                                                    (r2 (cond (fold-x2 (list :leaf (list :pool (second x2))))
                                                              ((same-node-p x2 x0) r0)
                                                              ((same-node-p x2 x1) r1)
                                                              (t (fuse x2)))))
                                               (cond ((= imm #xF0) r0)
                                                     ((= imm #xCC) r1)
                                                     ((= imm #xAA) (if fold-x2 (fuse x2) r2))
                                                     (t (let ((v (third p)))
                                                          (list :op (if (eq v :v256)
                                                                        'isa.x86::vpternlogd.ymm.ymm.ymm/m256.imm8
                                                                        'isa.x86::vpternlogd.xmm.xmm.xmm/m128.imm8)
                                                                v (list v v v '(:imm 8 :zext))
                                                                r0 r1 r2 (list :leaf imm))))))
                                             (destructuring-bind (op rkind okinds &rest children) (cdr p)
                                               (let ((new (mapcar #'fuse children)))
                                                 (if (every #'eq new children) p (list* :op op rkind okinds new))))))))
                                    (t
                                     (destructuring-bind (op rkind okinds &rest children) (cdr p)
                                       (let ((new (mapcar #'fuse children)))
                                         (if (every #'eq new children) p (list* :op op rkind okinds new)))))))))))
            (mapcar (lambda (w) (cons (car w) (fuse (cdr w)))) writes))))))
  (defun writes-pool-operands (writes)
    (when *writes-pool-memo*
      (multiple-value-bind (hit found) (gethash writes *writes-pool-memo*)
        (when found (return-from writes-pool-operands hit))))
    (let ((res (ternlog-fuse-writes
                (mapcar (lambda (w) (cons (car w) (pool-operands (cdr w)))) writes))))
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
                (vec (eq (kind-class rkind) :v128))
                (wide (eq rkind :v256))
                (kreg (eq rkind :k64))
                (evex (and (> +rec-nvalias-extra+ 0)
                           (= (isa.x86::x86e isa.x86::evex (isa.x86::x86f-enc form)) 1)))
                (bounce (and (> +rec-nvalias-extra+ 0) (not evex) (or (eq rkind :v128) (member :v128 okinds))))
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
           (when c
             (let ((x (second (second pool)))) (funcall emit `(setq ,c (wrap 128 ,(or (wide-constant x) x))))))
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
             (funcall emit `(setq ,r (,(cond (wide 'rec-wide-dest) (vec 'rec-vdest) (kreg 'rec-kdest) (t 'rec-dest))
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
                             `(,(if (wide-constant (second (second pool))) 'rec-x86-pool-wide 'rec-x86-pool)
                                            (x86-form-index ,name) ,(role :reg)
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
                          ((eq (kind-class k) :v128) (funcall emit `(rec-vtemp-free ,ca ,(if vec r 255))))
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
