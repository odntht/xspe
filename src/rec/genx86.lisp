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

  (defun tile-of (op)
    "the host's tile OP (the register map's :host: x86.lisp's or i386.lisp's)"
    (or (funcall (find-symbol (if (rec-i386-p) "I386-TILE-OF" "X86-TILE-OF") :isel) op)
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
  (defun pool-operand-form-p (op i)
    "may operand I of the plain form OP be the block's pool, read where it
     lies: its r/m, 128 bits of memory there, only read, and no immediate
     after the displacement (REC-X86-POOL patches the code's last four
     bytes)?"
    (and (symbolp op)
         (let* ((tile (isel::x86-tile-of op))
                (form (and tile (not (getf tile :mem)) (x86-form-host-p op) (find-x86-form op)))
                (ops (and form (x86f-operands form)))
                (o (and ops (find (nth i (getf tile :params)) ops :key #'first))))
           (and o (eq o (isa.x86::x86-mem-operand ops)) (= (isa.x86::x86-mem-width o) 128)
                (not (member (fifth o) '(:w :rw)))
                (notany (lambda (f)
                          (destructuring-bind (w pos) (isa.x86::x86-enc-field f)
                            (/= (ldb (byte w pos) (x86f-enc form)) 0)))
                        '(isa.x86::imm isa.x86::imm2 isa.x86::is4))))))
  (defvar *op-steps* (make-hash-table :test 'equal) "tile operation -> OP-STEPS of it")
  (defun op-steps (op)
    "tile operation OP as the forms it runs with their constraints (isel's X86-TILE-STEPS), nil for a
     plain form, which the plain emitter writes"
    (multiple-value-bind (v hit) (gethash op *op-steps*)
      (if hit
          v
          (setf (gethash op *op-steps*)
                (and (not (and (consp op) (member (car op) '(:mem :smem :xmm :fpflags))))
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
                         (let* ((tile (isel::x86-tile-of op))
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
    "declarative bitwise class of 2-operand :v128 x86 tile OP, or nil"
    (if (not (symbolp op))
        nil
        (multiple-value-bind (v hit) (gethash op *bitwise-2-kind*)
          (if hit
              v
              (setf (gethash op *bitwise-2-kind*)
                    (let* ((tile (isel::x86-tile-of op))
                           (params (and tile (eq (getf tile :rkind) :v128) (not (getf tile :mem))
                                        (equal (getf tile :okinds) '(:v128 :v128))
                                        (getf tile :params))))
                      (and (= (length params) 2)
                           (bitwise-2-expr-kind (getf tile :body) (first params) (second params)))))))))
  (defun ternlog-available-p ()
    "does the build host support 128-bit EVEX VPTERNLOGD?"
    (and (not (rec-i386-p))
         (x86-form-host-p 'isa.x86::vpternlogd.xmm.xmm.xmm/m128.imm8)
         (isel::x86-tile-of 'isa.x86::vpternlogd.xmm.xmm.xmm/m128.imm8)
         t))
  (defun writes-refcount (writes)
    "EQ hash table mapping each plan node in WRITES to its parent reference count"
    (let ((rc (make-hash-table :test 'eq))
          (visited (make-hash-table :test 'eq)))
      (labels ((visit (p)
                 (when (consp p)
                   (incf (gethash p rc 0))
                   (unless (gethash p visited)
                     (setf (gethash p visited) t)
                     (cond ((eq (car p) :static)
                            (visit (third p))
                            (visit (fourth p)))
                           ((eq (car p) :op)
                            (dolist (c (cddddr p)) (visit c))))))))
        (dolist (w writes rc) (visit (cdr w))))))
  (defun ternlog-fuse-writes (writes)
    "collapse single-use 2+ op :v128 bitwise trees with <=3 inputs into a single VPTERNLOGD
     on AVX-512VL hosts whenever doing so strictly reduces x86 instruction count"
    (if (not (ternlog-available-p))
        writes
        (let ((rc (writes-refcount writes))
              (memo (make-hash-table :test 'eq)))
          (labels ((unpool (n)
                     (if (mem-leaf-p n) (list :leaf (second (second n))) n))
                   (bitop-p (n)
                     (and (consp n) (eq (car n) :op) (eq (third n) :v128)
                          (bitwise-2-kind (second n))))
                   (collapsible-p (n)
                     (and (bitop-p n) (<= (gethash n rc 0) 1)))
                   (collect (root)
                     "greedily expand collapsible bitwise children under ROOT while keeping <=3 inputs;
                      -> (values collapsed-set inputs old-ops extra-loads)"
                     (let ((collapsed (make-hash-table :test 'eq))
                           (inputs nil)
                           (pool-in nil)
                           (ops 0))
                       (setf (gethash root collapsed) t ops 1)
                       (labels ((add-in (n)
                                  (let ((u (unpool n)))
                                    (unless (member u inputs :test #'equal)
                                      (push u inputs))
                                    (when (and (mem-leaf-p n) (not (member u pool-in :test #'equal)))
                                      (push u pool-in))))
                                (leaves-of (n)
                                  (if (gethash n collapsed)
                                      (append (leaves-of (fifth n)) (leaves-of (sixth n)))
                                      (list n)))
                                (try-expand (n)
                                  ;; expand child N if collapsible and its two children keep total <=3 inputs
                                  (when (and (collapsible-p n) (not (gethash n collapsed)))
                                    (let* ((cur (remove (unpool n) inputs :test #'equal))
                                           (c0 (unpool (fifth n)))
                                           (c1 (unpool (sixth n)))
                                           (cand cur))
                                      (unless (member c0 cand :test #'equal) (push c0 cand))
                                      (unless (member c1 cand :test #'equal) (push c1 cand))
                                      (when (<= (length cand) 3)
                                        (setf (gethash n collapsed) t)
                                        (incf ops)
                                        (setq inputs nil pool-in nil)
                                        (dolist (lf (leaves-of root)) (add-in lf))
                                        t)))))
                         (add-in (fifth root))
                         (add-in (sixth root))
                         (let ((queue (list (fifth root) (sixth root))))
                           (loop while queue
                                 do (let ((n (pop queue)))
                                      (when (try-expand n)
                                        (setq queue (append queue (list (fifth n) (sixth n))))))))
                         (values collapsed (nreverse inputs) ops (length pool-in)))))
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
                                            (cond ((equal u x0) b0)
                                                  ((equal u x1) b1)
                                                  ((equal u x2) b2)
                                                  (t (error "ternlog: unknown input ~S" u)))))))
                             (when (= (ev root) 1)
                               (setq imm (logior imm (ash 1 bits)))))))))
                   (prefer-dest (in-list)
                     "place a non-shared computed :op input first so VPTERNLOGD overwrites it in-place"
                     (let ((best (find-if (lambda (x)
                                            (and (consp x) (eq (car x) :op) (<= (gethash x rc 0) 1)))
                                          in-list)))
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
                                     (multiple-value-bind (collapsed raw-ins old-ops extra-loads) (collect p)
                                       (if (and (>= old-ops 2) (>= (length raw-ins) 1) (<= (length raw-ins) 3)
                                                (< (+ 1 extra-loads) old-ops))
                                           (let* ((ins (prefer-dest raw-ins))
                                                  (x0 (first ins))
                                                  (x1 (or (second ins) x0))
                                                  (x2 (or (third ins) x1))
                                                  (imm (eval-tt p collapsed x0 x1 x2))
                                                  (r0 (fuse x0))
                                                  (r1 (if (equal x1 x0) r0 (fuse x1)))
                                                  (r2 (cond ((equal x2 x0) r0) ((equal x2 x1) r1) (t (fuse x2)))))
                                             (cond ((= imm #xF0) r0)
                                                   ((= imm #xCC) r1)
                                                   ((= imm #xAA) r2)
                                                   (t (list :op 'isa.x86::vpternlogd.xmm.xmm.xmm/m128.imm8
                                                            :v128 '(:v128 :v128 :v128 (:imm 8 :zext))
                                                            r0 r1 r2 (list :leaf imm)))))
                                           (destructuring-bind (op rkind okinds &rest children) (cdr p)
                                             (let ((new (mapcar #'fuse children)))
                                               (if (every #'eq new children) p (list* :op op rkind okinds new)))))))
                                    (t
                                     (destructuring-bind (op rkind okinds &rest children) (cdr p)
                                       (let ((new (mapcar #'fuse children)))
                                         (if (every #'eq new children) p (list* :op op rkind okinds new)))))))))))
            (mapcar (lambda (w) (cons (car w) (fuse (cdr w)))) writes)))))
  (defun writes-pool-operands (writes)
    (ternlog-fuse-writes (mapcar (lambda (w) (cons (car w) (pool-operands (cdr w)))) writes)))
  (defun byte-operands (ops mem)
    "a bit per 8-bit general register operand of a form's OPS: 1 its :reg,
     2 its :rm (not when MEM: the r/m is memory). On IA-32 such an operand
     must be one of EAX ECX EDX EBX (emit.lisp, REC-X86-BYTE)"
    (let ((b 0))
      (dolist (o ops b)
        (when (and (eq (third o) 'isa.x86::gpr) (eql (fourth o) 8))
          (cond ((eq (second o) :reg) (setq b (logior b 1)))
                ((and (eq (second o) :rm) (not mem)) (setq b (logior b 2))))))))
  (defun gen-plan (plan kind want &optional share path)
    "-> the forms emitting PLAN (a value of KIND), the variable holding its
     result register (nil for an effect), and the variables to bind (name .
     type); WANT: the preferred result register (a form). SHARE (a variant's,
     VARIANT-SHARE) makes a subplan the variant's plans repeat computed once:
     its first occurrence pins its register (rec-pin), a later one that the
     first always precedes (PATH: the static choices and conditional writes
     this plan is under) reads that register, and the last of all unpins it
     for its reader to take; a write's result stays pinned, the commits
     read it"
    (let* ((forms nil) (vars nil) (n 0)
           (frames nil)                 ; a list a form being read: the shared values its operands so far gave it
           (spill (and share (getf (cdr share) :spill))) ; VARIANT-SPILL's level: its values in the spill area
           (last-repeat nil))           ; the value NODE gave last was one computed before, read again
      (labels ((const-slot (x)
                 "under the spill, the slot the pool's value X is copied to (VARIANT-SPILL-NEED's :consts),
                  nil when it is read from the pool where it is read (once)"
                 (and spill (position x (getf (cdr share) :consts) :test #'equal)))
               (new-var (type)
                 (let ((v (intern (format nil "V~D" (incf n)) :rec)))
                   (push (cons v type) vars)
                   v))
               (operands (p fn)
                 "(FN operand kind) for form P's operands in the order they are computed (OPERAND-ORDER)
                  -> the results in the operands' own order. Under the spill's second level, outside the
                  static choices, each but the last one computed is stored as soon as it is computed
                  (SPILL-OPERAND-P) and loaded back before the form"
                 (let* ((out (make-list (length (cddddr p))))
                        (order (isel::ordered-operands p))
                        (static (some (lambda (e) (member (second e) '(1 2))) path))
                        (stored nil))
                   (loop for (i c k) in order for at from 1
                         do (setq last-repeat nil)
                            (let ((v (funcall fn c k)))
                              (setf (nth i out) v)
                              (when (and (eql spill 2) (not static) v (< at (length order))
                                         (spill-operand-p c k (getf (cdr share) :roots) (not last-repeat)))
                                (let ((slot (getf (cdr share) :opnext)) (code (if (eq k :v128) 1 0)))
                                  (setf (getf (cdr share) :opnext) (1+ slot))
                                  (push `(rec-spill-out ,slot ,code ,v) forms)
                                  (push (if (eq k :v128) `(rec-vtemp-free ,v 255) `(rec-temp-free ,v 255)) forms)
                                  (push (list i slot code) stored)))))
                   (dolist (e (reverse stored))
                     (destructuring-bind (i slot code) e
                       (let ((w (new-var 'u8)))
                         (push `(setq ,w (rec-spill-in ,slot ,code)) forms)
                         (setf (nth i out) w))))
                   (when stored (decf (getf (cdr share) :opnext) (length stored)))
                   out))
               (leaf (x kind)
                 (cond ((eq kind :v128)
                        (let ((v (new-var 'u8)))
                          (cond ((and (consp x) (eq (car x) :reg))
                                 (push `(setq ,v (rec-vec-in ,(second x))) forms))
                                ((and (consp x) (eq (car x) :slot))
                                 (push `(setq ,v (rec-vstate-in (rec-state-off ,(second x)))) forms))
                                ;; a :join view's register whose low part is a GPR (gen.lisp, GEN-JOIN): its parts
                                ((and (consp x) (eq (car x) :rf) (cddr x) (gen-join (second x)))
                                 (push `(setq ,v (rec-vjoin-in ,(third x) (rec-file-off ,(gen-join (second x)) ,(third x))))
                                       forms))
                                ((and (consp x) (eq (car x) :rf) (cddr x))
                                 (push `(setq ,v (rec-vstate-in (rec-file-off ,(second x) ,(third x)))) forms))
                                ((and (consp x) (keywordp (car x)))
                                 (error "no emitter for the 128-bit leaf ~S" x))
                                ;; a static value: from the spill area it was copied to, or the block's pool
                                ((const-slot x) (push `(setq ,v (rec-vstate-in (rec-spill-off ,(const-slot x)))) forms))
                                (t (let ((c (new-var '(unsigned-byte 128))))
                                     (push `(setq ,c (wrap 128 ,x)) forms)
                                     (push `(setq ,v (rec-vconst-in (ldb (byte 64 64) ,c) (ldb (byte 64 0) ,c)))
                                           forms))))
                          v))
                       ((and (consp x) (eq (car x) :reg))
                        (let ((v (new-var 'u8)))
                          (push `(setq ,v (rec-gpr-in ,(second x))) forms)
                          v))
                       ;; a 32-bit word of a guest register wider than the host's (spui386.lisp)
                       ((and (consp x) (eq (car x) :word))
                        (let ((v (new-var 'u8)))
                          (push `(setq ,v (rec-word-in ,(second x))) forms)
                          v))
                       ((and (consp x) (eq (car x) :fpr))
                        (let ((v (new-var 'u8)))
                          (push `(setq ,v (rec-state-in (rec-fpr-off ,(second x)) 64)) forms)
                          v))
                       ((and (consp x) (eq (car x) :slot))
                        (let ((v (new-var 'u8)))
                          (push `(setq ,v (rec-state-in (rec-state-off ,(second x)) (rec-state-width ,(second x))))
                                forms)
                          v))
                       ((and (consp x) (eq (car x) :rf) (cddr x))
                        (let ((v (new-var 'u8)))
                          (push `(setq ,v (rec-state-in (rec-file-off ,(second x) ,(third x)) (rec-file-width ,(second x))))
                                forms)
                          v))
                       ((and (consp x) (eq (car x) :call-result))
                        (let ((v (new-var 'u8)))
                          (push `(setq ,v (rec-call-result-in)) forms)
                          v))
                       ;; a place of the state this emitter cannot load is no constant
                       ((and (consp x) (keywordp (car x)))
                        (error "no emitter for the leaf ~S" x))
                       ((eq kind :i64)
                        (let ((v (new-var 'u8)))
                          (push `(setq ,v (rec-const-in (wrap 64 ,x))) forms)
                          v))
                       (t
                        (let ((v (new-var 'u64)))
                          (push `(setq ,v (wrap 64 ,x)) forms)
                          v))))
               (form-call (name vals)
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
               (steps-node (p want steps)
                 "a tile whose forms have constraints (a flag pair, a fixed register, an 8-bit result):
                  gen.lisp's one allocator of them (GEN-STEPS)"
                 (destructuring-bind (op rkind okinds &rest children) (cdr p)
                   (declare (ignore rkind children))
                   (gen-steps steps (getf (tile-of op) :params) (operands p (lambda (c k) (node c k 255))) okinds want
                              #'new-var (lambda (f) (push f forms))
                              (lambda (form vals) (form-call (x86f-name form) vals))
                              #'isel::x86-constraints
                              (and (some (lambda (s) (getf (isel::x86-constraints (getf s :form)) :byte)) steps)
                                   (widen-form (getf (first steps) :form))))))
               (xmm-node (p want)
                 "a scalar float form on values in general registers (:xmm form,
                  x86vec.lisp's X86-SCALAR-GPR-TILES): each float operand
                  copied into a scratch XMM register (VMOVQ, VMOVD for a
                  single's), the form on them (its destination the XMM
                  register of its own operand, else of the first float one,
                  else a new one; an operand the low lane does not read, the
                  merged source of VSQRTSD, that one too), its result copied
                  back (VMOVQ, VMOVD) into a general register; a conversion to
                  an integer (CVTTSD2SI) writes that register itself. A flag tile
                  (:fpflags form, x86flags.lisp): MXCSR's flags cleared before the
                  form, MXCSR stored after it into the state's scratch word and that
                  word loaded into the result's register (REC-FP-STATUS-CLEAR,
                  REC-FP-STATUS-READ)"
                 (destructuring-bind ((x name) rkind okinds &rest children) (cdr p)
                   (declare (ignore rkind okinds children))
                   (let* ((tile (tile-of (second p)))
                          (params (getf tile :params))
                          (widths (getf tile :widths))
                          (args (operands p (lambda (c k) (node c k 255))))
                          (form (rec-find-form name))
                          (ops (x86f-operands form))
                          (dest (find-if (lambda (o) (member (fifth o) '(:w :rw))) ops))
                          (xs (loop for w in widths collect (and w (new-var 'u8))))
                          (di (position (first dest) params))
                          (d (if (and di (nth di xs)) (nth di xs) (new-var 'u8)))
                          (flags (eq x :fpflags))
                          (to-gpr (and (not flags) (not (eq (third dest) 'isa.x86::vec))))
                          (r (new-var 'u8)))
                     (loop for a in args for w in widths for x in xs
                           when w
                             do (push `(setq ,x (rec-vtemp)) forms)
                                (push (form-call (if (= w 64) 'isa.x86::vmovq.xmm.r64/m64 'isa.x86::vmovd.xmm.r32/m32)
                                                 (list x a))
                                      forms)
                                (push `(rec-temp-free ,a 255) forms))
                     (unless (member d xs)
                       (push `(setq ,d ,(or (find-if #'identity xs) '(rec-vtemp))) forms))
                     (when (or to-gpr flags)
                       (push `(setq ,r (rec-dest ,want 255 255 255)) forms))
                     (when flags
                       (push `(rec-fp-status-clear ,r (rec-state-off rec-scratch) ,(getf tile :status-reset)) forms))
                     (push (form-call name (mapcar (lambda (o)
                                                     (let ((i (position (first o) params)))
                                                       ;; a flag tile's conversion to an integer writes the
                                                       ;; result's general register, which MXCSR's word then takes
                                                       (cond ((eq o dest) (if (or to-gpr (and flags (not (eq (third dest) 'isa.x86::vec)))) r d))
                                                             (i (or (nth i xs) (nth i args)))
                                                             ((eq (third o) 'isa.x86::vec) d)
                                                             (t 0))))
                                                   ops))
                           forms)
                     (when flags
                       (push `(rec-fp-status-read ,r (rec-state-off rec-scratch)) forms))
                     (unless (or to-gpr flags)
                       (push `(setq ,r (rec-dest ,want 255 255 255)) forms)
                       (push (form-call (if (eql (getf tile :rwidth) 32) 'isa.x86::vmovd.r32/m32.xmm 'isa.x86::vmovq.r64/m64.xmm)
                                        (list r d))
                             forms))
                     (loop for a in args for w in widths
                           unless w do (push `(rec-temp-free ,a ,r) forms))
                     (dolist (x (remove-duplicates (cons d (remove nil xs))))
                       (push `(rec-vtemp-free ,x 255) forms))
                     r)))
               (branch (p kind want)
                 "-> the forms of P (nil: none, a guard excludes it) and its result"
                 (let ((saved forms))
                   (setq forms nil)
                   (let* ((r (and p (node p kind want))) (mine (nreverse forms)))
                     (setq forms saved)
                     (values mine r))))
               (node (p kind want)
                 "P's result: computed (NODE-1), or the register of the same subplan computed before, or
                  under the spill (VARIANT-SPILL) that subplan loaded back from its slot"
                 (let* ((key (cons kind p))
                        (uses (and share (member kind '(:i64 :v128 :k64)) (not (eq (car p) :static))
                                   (cdr (assoc key (getf (cdr share) :uses) :test #'equal))))
                        ;; under the spill a leaf is read again where it lives, held by no register
                        (shared (and uses (> uses 1) (not (and (eql spill 2) (eq (car p) :leaf)))))
                        (spilled (and shared
                                      (case spill
                                        (1 (member key (getf (cdr share) :spill-keys) :test #'equal))
                                        (2 (spill-key-p key (getf (cdr share) :roots))))))
                        (def (and shared
                                  (find-if (lambda (d)
                                             (and (equal (first d) key)
                                                  (or (null (second d)) (loop for x on path thereis (eq x (second d))))))
                                           (getf (cdr share) :defs)))))
                   (cond ((and spilled def)
                          (let ((v (new-var 'u8)))
                            (push `(setq ,v (rec-spill-in ,(third def) ,(if (eq kind :v128) 1 0))) forms)
                            (setq last-repeat t)
                            v))
                         (spilled
                          ;; its first reader stores it, unless an earlier occurrence on another path
                          ;; has its slot: this one, which that does not always precede, is computed again.
                          ;; Its operands are read in a frame of its own, as any form computed here is: a
                          ;; value held for them is freed by its last reader inside it (SHARED-TEMPS's count)
                          (let ((r (progn (push (list nil) frames)
                                          (prog1 (node-1 p kind want) (pop frames)))))
                            (unless (find key (getf (cdr share) :defs) :key #'first :test #'equal)
                              (let ((slot (getf (cdr share) :next)))
                                (setf (getf (cdr share) :next) (1+ slot))
                                (push `(rec-spill-out ,slot ,(if (eq kind :v128) 1 0) ,r) forms)
                                (push (list key path slot :spill) (getf (cdr share) :defs))))
                            (setq last-repeat nil)
                            r))
                         (def
                          ;; its last reader may take the register, unless which reader is
                          ;; the last is decided when the instruction is translated (one
                          ;; under a static choice), or a form that has not run yet got it
                          ;; from an operand before this one, or it is a write's result,
                          ;; read again at the commits: FOURTH is then nil
                          (when path (setf (fourth def) nil))
                          (when (fourth def)
                            (decf (fourth def))
                            (when (= (fourth def) 0)
                              (if (some (lambda (f) (member key (car f) :test #'equal)) frames)
                                  (setf (fourth def) nil)
                                  (push `(,(ecase kind (:v128 'rec-vunpin) (:k64 'rec-kunpin) (:i64 'rec-unpin))
                                          ,(third def))
                                        forms))))
                          (when (and shared frames) (push key (car (first frames))))
                          (setq last-repeat t)
                          (third def))
                         (t
                          (let ((r (progn (push (list nil) frames)
                                          (prog1 (node-1 p kind want) (pop frames)))))
                            (when (and shared frames) (push key (car (first frames))))
                            ;; one register a shared value: an occurrence its first does not
                            ;; always precede is computed again, as a tree's
                            (when (and shared (not (find key (getf (cdr share) :defs) :key #'first :test #'equal)))
                              (push `(,(ecase kind (:v128 'rec-vpin) (:k64 'rec-kpin) (:i64 'rec-pin)) ,r) forms)
                              (push (list key path r (and (null path) (1- uses))) (getf (cdr share) :defs)))
                            (setq last-repeat nil)
                            r)))))
               (node-1 (p kind want)
                 (cond
                   ((eq (car p) :leaf) (leaf (second p) kind))
                   ((eq (car p) :static)
                    (let ((r (and (not (eq kind :effect)) (new-var 'u8))) (outer path))
                      (multiple-value-bind (fa ra) (progn (setq path (cons (list p 1) outer)) (branch (third p) kind want))
                        (multiple-value-bind (fb rb) (progn (setq path (cons (list p 2) outer)) (branch (fourth p) kind want))
                          (setq path outer)
                          (push `(if ,(second p)
                                     (progn ,@fa ,@(and r ra `((setq ,r ,ra))))
                                     (progn ,@fb ,@(and r rb `((setq ,r ,rb)))))
                                forms)))
                      r))
                   ((op-steps (second p))
                    (steps-node p want (op-steps (second p))))
                   ((and (consp (second p)) (member (car (second p)) '(:xmm :fpflags)))
                    (xmm-node p want))
                   ((and (consp (second p)) (not (member (car (second p)) '(:mem :smem))))
                    (error "no emitter for the plan node ~S" (second p)))
                   (t
                    ;; a form: each operand in the register class of its kind (a
                    ;; general register, an XMM one), its r/m a register, guest
                    ;; memory (:mem) or the guest's declared space (:smem)
                    (destructuring-bind (op rkind okinds &rest children) (cdr p)
                      (let* ((tile (tile-of op))
                             (space (and (consp op) (eq (car op) :smem)))
                             (name (if (consp op) (second op) op))
                             (params (getf tile :params))
                             (pool (find-if #'mem-leaf-p children))
                             (args (operands p (lambda (c k)
                                                 (if (or (eq k :space) (mem-leaf-p c)) nil (node c k 255)))))
                             ;; isel selects no form the host cannot run (hostcpu.lisp, the i386 model)
                             (form (rec-find-form name))
                             (ops (x86f-operands form))
                             (mem (getf tile :mem))
                             (addr (and mem (nth (position 'isel::addr params) args)))
                             ;; the wide space's displacement ((:smem name :disp)), its value at translation
                             (disp (let ((i (position 'isel::disp params))) (if i `(sext 64 ,(nth i args)) 0)))
                             (dest (find-if (lambda (o) (member (fifth o) '(:w :rw))) ops))
                             (store (and mem (eq mem (first dest))))
                             (vec (eq rkind :v128))
                             (kreg (eq rkind :k64))
                             (evex (and (> +rec-nvalias-extra+ 0) ; IA-32 builds have no EVEX field
                                         (= (isa.x86::x86e isa.x86::evex (isa.x86::x86f-enc form)) 1)))
                             (bounce (and (> +rec-nvalias-extra+ 0) (not evex) (or vec (member :v128 okinds))))
                             (call-args (if bounce
                                            (loop for a in args for k in okinds
                                                  collect (if (and a (eq k :v128)) (new-var 'u8) a))
                                            args))
                             ;; the inputs that share the result's class: the result may be none of them
                             (regargs (loop for a in call-args for k in okinds for pn in params
                                            when (and a (eq k rkind) (not (eq pn (first dest))))
                                              collect a))
                             (rwin (let ((i (position (first dest) params)))
                                     (if i (nth i call-args) 255)))
                             (r (if store nil (new-var 'u8)))
                             (spilled-pool (and pool (const-slot (second (second pool)))))
                             (c (and pool (not spilled-pool) (new-var '(unsigned-byte 128)))))
                        (when (> (length regargs) 2)
                          (error "~S: more than two register inputs" op))
                        ;; a form with no EVEX encoding names no XMM register from 16 up (a VEX one keeps the low
                        ;; four bits of the number): its operands there are copied below (rec-vlow), and its
                        ;; result is made below, which the commit moves into an alias there (rec-vec-out)
                        (when bounce
                          (loop for a in args for ca in call-args for k in okinds
                                when (and a (eq k :v128))
                                  do (push `(setq ,ca (rec-vlow ,a)) forms)))
                        (when c (push `(setq ,c (wrap 128 ,(second (second pool)))) forms))
                        (unless store
                          (push `(setq ,r (,(cond (vec 'rec-vdest) (kreg 'rec-kdest) (t 'rec-dest))
                                           ,(if (and bounce vec) `(rec-vlow-want ,want) want)
                                           ,rwin ,(or (first regargs) 255) ,(or (second regargs) 255)))
                                forms))
                        (flet ((role (role)
                                 (let ((o (or (find role ops :key #'second)
                                              ;; a register in the opcode (BSWAP r32) is the r/m's
                                              (and (eq role :rm) (find :opreg ops :key #'second)))))
                                   (cond ((null o) 0)
                                         ((eq o dest) (or r 0))
                                         (t (let ((i (position (first o) params)))
                                              (if i (nth i call-args) 0)))))))
                          (push (cond (spilled-pool
                                       ;; the r/m is the value where the spill copied it
                                       `(rec-x86-spill (x86-form-index ,name) ,(role :reg) ,spilled-pool ,(role :vvvv)))
                                      (pool
                                       ;; the r/m is the value in the block's pool
                                       `(rec-x86-pool (x86-form-index ,name) ,(role :reg)
                                                      (ldb (byte 64 64) ,c) (ldb (byte 64 0) ,c) ,(role :vvvv)))
                                      (space
                                       ;; the r/m is the declared space at addr (+ disp)
                                       `(rec-x86-space (rec-form-exact ,name) ,(role :reg) ,addr
                                                       ,(role :vvvv) ,(role :imm) ,disp))
                                      ((and mem (/= (byte-operands ops t) 0))
                                       ;; an 8-bit register operand (STB's): REC-X86-BYTE
                                       `(rec-x86-byte (rec-form-exact ,name) ,(role :reg) 0 ,(role :vvvv) ,(role :imm)
                                                      ,(byte-operands ops t) 1 ,addr))
                                      (mem
                                       ;; the r/m is the memory operand [membase + addr]
                                       `(,(if store 'rec-x86-mem *gen-mem-read*) (rec-form-exact ,name) ,(role :reg) ,addr
                                         ,(role :vvvv) ,(role :imm)))
                                      ((/= (byte-operands ops nil) 0)
                                       `(rec-x86-byte (rec-form-exact ,name) ,(role :reg) ,(role :rm)
                                                      ,(role :vvvv) ,(role :imm) ,(byte-operands ops nil) 0 0))
                                      (t
                                       `(rec-x86 (rec-form-exact ,name) ,(role :reg) ,(role :rm)
                                                 ,(role :vvvv) ,(role :imm))))
                                forms))
                        ;; a store into the space: its write hook hears of it once
                        ;; the instruction's writes are committed (gen-variant)
                        (when (and space store)
                          (push `(rec-space-stored ,addr ,(floor (second (getf tile :body)) 8)) forms))
                        ;; Release the register the form read. REC-VLOW can have copied
                        ;; a high alias into a low temporary for this form alone.
                        (loop for a in args for ca in call-args for k in okinds
                              do (cond ((null a))
                                       ((eq k :i64) (push `(rec-temp-free ,a ,(if (or vec kreg) 255 (or r 255))) forms))
                                       ((eq k :v128) (push `(rec-vtemp-free ,ca ,(if vec r 255)) forms))
                                       ((eq k :k64) (push `(rec-ktemp-free ,a ,(if kreg r 255)) forms))))
                        r))))))
        (let ((root (node plan kind want)))
          ;; a shared value that is this write's result: pinned to the commits
          (when (and share root)
            (dolist (d (getf (cdr share) :defs))
              (when (eq (third d) root)
                (setf (fourth d) nil)
                (when (and forms (member (car (first forms)) '(rec-unpin rec-vunpin rec-kunpin)) (eq (second (first forms)) root))
                  (pop forms)))))
          (values (nreverse forms) root (nreverse vars))))))
  (defun non-evex-vec-bounce-count (plan)
    "extra <16 XMM temporaries a non-EVEX form in PLAN needs to bounce
     xmm16..xmm31 inputs when EVEX vector aliases are configured"
    (let ((op (second plan)))
      (if (and (eq (car plan) :op)
               (> +rec-nvalias-extra+ 0)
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
      (and (not (and (consp op) (keywordp (car op))))
           (let* ((tile (tile-of op))
                  (params (getf tile :params))
                  (form (rec-find-form (if (consp op) (second op) op)))
                  (dest (find-if (lambda (o) (member (fifth o) '(:w :rw))) (x86f-operands form)))
                  (i (and dest (not (getf tile :mem)) (position (first dest) params))))
             (and i (eq (nth i (fourth plan)) :i64)))))))
