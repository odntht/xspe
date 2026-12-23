;;;; gen.lisp - emitters made from isel plans, at build time: the host-neutral part.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Nobody writes a guest -> x86-64 (or IA-32) translation here. The isel (a pair's
;;;; front-end, src/isel/<guest>x86.lisp) finds, for each guest
;;;; instruction it can cover, variants: each the cheapest plans of x86-64
;;;; forms for what the instruction writes (a GPR, a state slot, guest
;;;; memory), checked against the guest semantics, and the field tests
;;;; (guards) under which they hold. GEN-EMITTER turns the variants into a
;;;; run-time function (a guest's pair glue, src/rec/<guest>x86.lisp,
;;;; defines one per instruction)
;;;;
;;;;   (rec-native/NAME insn emit) -> t, or nil when a guard fails
;;;;
;;;; which, with EMIT, writes the plan's forms for the decoded instruction
;;;; (emit.lisp places the guest registers), and without it counts the guest
;;;; registers the instruction would use (to choose the hot ones). A plan is
;;;; a tree: (:op form kind operand-kinds child...) or (:leaf x); its children
;;;; are the form's operands in the order of the tile's parameters, and the
;;;; form's operand list says which encoding role (reg, rm, vvvv, imm) each
;;;; one has. The generated code is post-order, the operands computed in that
;;;; order, or the heaviest first for a variant that does not fit so
;;;; (WRITES-ORDER):
;;;;
;;;;   leaf, register      (rec-gpr-in ra)          its alias, or loaded
;;;;   leaf, 64-bit const  (rec-const-in value)     MOV r64, imm64
;;;;   leaf, immediate     the value, as the form's imm
;;;;   leaf, state slot    (rec-state-in off width) loaded from the state
;;;;   leaf, float reg     (rec-state-in (rec-fpr-off f) 64): its bits, from
;;;;                       the state
;;;;   form                (rec-dest want rwin o1 o2), then x86-emit
;;;;                       (255: no register)
;;;;   128-bit operand     an XMM register (vec.lisp): a guest register
;;;;                       (rec-vec-in g), a state slot (rec-vstate-in off),
;;;;                       a static value from the block's constant pool
;;;;                       (rec-vconst-in hi lo); the form's result
;;;;                       (rec-vdest ...)
;;;;   float on GPRs       (:xmm form): each float operand VMOVQ (VMOVD) into
;;;;                       an XMM temporary, the form, its result VMOVQ (VMOVD)
;;;;                       back into a general register (XMM-NODE)
;;;;   float flags         (:fpflags form): the same, MXCSR's flags cleared
;;;;                       before the form and MXCSR read after it
;;;;                       through the scratch word, the spill area's last
;;;;                       slot (REC-SCRATCH-OFF-FORM)
;;;;   declared space      (:smem form): the r/m is the guest's space at the
;;;;                       address (rec-x86-space, the guest's
;;;;                       define-rec-space); after a store's instruction is
;;;;                       committed the space's write hook hears of it
;;;;                       (rec-space-store-check). (:smem form :disp): the
;;;;                       wide space at a register plus a 32-bit
;;;;                       displacement, the instruction's offset (:abs no
;;;;                       register, :index one scaled: space.lisp)
;;;;   static choice       (if test ...): decided when the instruction is
;;;;                       translated (its fields, its address PC)
;;;;
;;;; Every write's plan runs first (stores last: a load sees memory as the
;;;; instruction found it), then each root register becomes its target
;;;; (rec-gpr-out, rec-state-out), so no write clobbers what another reads.
;;;; A write whose plan is, under a static test, the target's own value is
;;;; left out then (mtspr writes one SPR of several).
;;;; An instruction with no plan, or whose guards fail, is not native: the
;;;; translator calls the interpreter for it (rec-emit-fallback).
;;;;
;;;; GEN-PLAN, which writes a plan's forms, and the questions only the host's forms answer (TILE-OF, a form's
;;;; result in an operand, the pool's operands, HOST-TILE-TRAPS-P) are the host's layer's: genx86.lisp for
;;;; x86-64 and IA-32 (the table above is theirs), gena64.lisp for A64.

(in-package :rec)

(eval-when (:compile-toplevel :load-toplevel :execute)

  (defmacro define-rec-gen-defaults (&key tied)
    "default build-time host hooks for a host without pool operands, EVEX bounces, fixed-register
     constraints, or trapping integer forms; with TIED nil, no form overwrites an operand either."
    `(progn
       (defun host-tile-traps-p (op) (declare (ignore op)) nil)
       (defun pool-operands (plan) plan)
       (defun writes-pool-operands (writes) writes)
       (defun non-evex-vec-bounce-count (plan) (declare (ignore plan)) 0)
       (defun fixed-temps (op) (declare (ignore op)) nil)
       (defun implicit-result-p (op) (declare (ignore op)) nil)
       ,@(unless tied
           '((defun result-in-operand-p (plan) (declare (ignore plan)) nil)
             (defun tied-operand (plan) (declare (ignore plan)) nil)))))

  (defun rec-gen-scalar-op (mem-fn space-fn emit-form-fn tied-index-fn
                            p kind want new-var emit operands node const-slot)
    "shared :op emitter callback for scalar-only GEN-PLAN-CORE hosts (RV64, PPC64): handles :mem, :smem,
     and single-tile emission with optional TIED-INDEX-FN (nil when the host has no tied operands)."
    (declare (ignore kind node const-slot))
    (labels ((free-operands (args okinds keep)
               (loop for a in args for k in okinds
                     when (eq k :i64) do (funcall emit `(rec-temp-free ,a ,keep))))
             (mem-node (space-p)
               (destructuring-bind ((m what w) rkind okinds &rest children) (cdr p)
                 (declare (ignore m rkind children))
                 (let ((args (funcall operands p))
                       (fn (if space-p space-fn mem-fn)))
                   (if (eq what :load)
                       (let ((r (funcall new-var 'u8)))
                         (funcall emit `(setq ,r (rec-dest ,want 255 255 255)))
                         (funcall emit `(,fn 1 ,w ,r ,(first args)))
                         (free-operands args okinds r)
                         r)
                       (progn
                         (funcall emit `(,fn 0 ,w ,(first args) ,(second args)))
                         (when space-p
                           (funcall emit `(rec-space-stored ,(second args) ,(floor w 8))))
                         (free-operands args okinds 255)
                         nil)))))
             (form-node ()
               (let* ((op (second p))
                      (tile (or (tile-of op) (error "gen: no scalar tile for ~S" op)))
                      (rkind (third p))
                      (okinds (fourth p))
                      (args (funcall operands p)))
                 (if (eq rkind :effect)
                     (progn
                       (funcall emit (funcall emit-form-fn tile nil args))
                       (free-operands args okinds 255)
                       nil)
                     (let* ((tidx (and tied-index-fn (funcall tied-index-fn tile)))
                            (rwin (if tidx (nth tidx args) 255))
                            (others (loop for a in args for k in okinds for idx from 0
                                          when (and (eq k :i64) (not (eql idx tidx))) collect a))
                            (r (funcall new-var 'u8)))
                       (funcall emit
                                (if (and (null tidx) (consp op) (eq (car op) :cc) (= (length okinds) 2))
                                    `(setq ,r (rec-scalar-cc-dest ,want
                                                                  ,(or (first others) 255)
                                                                  ,(or (second others) 255)))
                                    `(setq ,r (rec-dest ,want ,rwin
                                                        ,(or (first others) 255)
                                                        ,(or (second others) 255)))))
                       (funcall emit (if tidx
                                         (funcall emit-form-fn tile r args t)
                                         (funcall emit-form-fn tile r args)))
                       (free-operands args okinds r)
                       r)))))
      (cond
        ((and (consp (second p)) (eq (car (second p)) :mem)) (mem-node nil))
        ((and (consp (second p)) (eq (car (second p)) :smem)) (mem-node t))
        ((tile-of (second p)) (form-node))
        (t (error "gen: no scalar emitter for plan node ~S" (second p))))))



  (defun gen-steps (steps params args okinds want new-var emit call constraints widen)
    "the forms (through EMIT) of a tile that runs STEPS (isel's X86-TILE-STEPS: a flag pair, a form with
     fixed registers, an 8-bit result) on ARGS (its PARAMS' values, of OKINDS) -> the variable holding
     its result; WANT the preferred result register. The one allocator of such tiles, by each form's
     constraints (CONSTRAINTS of a form: isel's X86-CONSTRAINTS), whatever the form is:
       - a tied destination is a copy of its input made just before the form (REC-DEST-AVOIDING), or,
         when the form selects by the flags a form of only flags sets just before it (:select, CMOVcc
         after CMP), before that one, in a register neither reads; a destination only written is, after a
         form of only flags, one of the registers that form read (REC-CC-DEST: SETcc after CMP), else
         chosen as REC-DEST chooses; a result in a register the encoding does not name (:from) is
         moved out of it after the form;
       - a fixed register the form writes is kept on the stack around it (REC-SAVE-IF) unless what
         it holds dies there; an operand in a register written before the form reads it is copied
         out first (REC-COPY-AVOIDING); a register's value comes from its operand (REC-MOV), or is
         found in the register of an operand it may trade with (REC-PLACE-SWAP), or is set up by its
         form (CQO); no result is one of the fixed registers;
       - an 8-bit result is widened by WIDEN (MOVZX r32, r/m8), through register 0 when its register
         has no byte form (IA-32's ESI and EDI).
     NEW-VAR makes a variable of a type, CALL the form emitting a form on its operands' values (in its
     operand order)"
    (let* ((res (funcall new-var 'u8)) (mid nil) (prev nil) (early nil)
           (regs (loop for a in args for k in okinds when (and a (eq k :i64)) collect a))
           (mask (reduce #'logior
                         (loop for s in steps
                               for c = (funcall constraints (getf s :form))
                               append (mapcar (lambda (x) (ash 1 x))
                                              (append (mapcar #'car (getf s :ins)) (getf c :outs) (mapcar #'car (getf s :setup)))))
                         :initial-value 0)))
      (labels ((src (s)
                 (cond ((eq s :mid) mid)
                       ((eq s :out) res)
                       ((and (consp s) (eq (car s) :param))
                        (let ((i (position (second s) params)))
                          (unless i (error "the tile has no parameter ~S" (second s)))
                          (nth i args)))
                       (t (error "no source ~S" s))))
               (reg-src-p (s)
                 (or (member s '(:mid :out))
                     (eq (nth (position (second s) params) okinds) :i64)))
               (step-input (s)
                 ;; the register its tied destination's input is in, nil when none
                 (let* ((c (funcall constraints (getf s :form))) (dest (getf c :dest)))
                   (and dest (getf c :tied)
                        (let ((b (assoc dest (getf s :bind)))) (and b (consp (cdr b)) (src (cdr b)))))))
               (step-reads (s)
                 ;; the registers its form reads but its destination's input
                 (let ((dest (getf (funcall constraints (getf s :form)) :dest)))
                   (append (loop for o in (x86f-operands (getf s :form))
                                 for b = (assoc (first o) (getf s :bind))
                                 when (and b (not (eq (first o) dest)) (not (member (cdr b) '(:out :mid)))
                                           (reg-src-p (cdr b)))
                                   collect (src (cdr b)))
                           (mapcar (lambda (i) (src (cdr i))) (getf s :ins)))))
               (pad (l n)
                 (when (> (length l) n) (error "a step reads more than ~D registers: ~S" n l))
                 (append l (make-list (- n (length l)) :initial-element 255))))
        (when (> (length regs) 4) (error "a tile of more than four register operands: ~S" params))
        (loop for (s next) on steps
          do
          (let* ((f (getf s :form)) (c (funcall constraints f)) (ops (x86f-operands f))
                 (bind (getf s :bind)) (to (getf s :to)) (from (getf s :from))
                 (ins (getf s :ins)) (setup (getf s :setup)) (swap (getf s :swap))
                 (w (if (eq to :out) want 255))
                 (dest (getf c :dest))
                 (pre (shiftf early nil))
                 (target (cond (pre (when (eq to :mid) (setq mid pre)) pre)
                               (t (case to (:out res) (:mid (setq mid (funcall new-var 'u8))) (t nil)))))
                 (input (step-input s))
                 (reads (step-reads s))
                 (fixed (sort (remove-duplicates (append (mapcar #'car ins) (getf c :outs) (mapcar #'car setup))) #'<))
                 (clobber (reduce #'logior (mapcar (lambda (x) (ash 1 x))
                                                   (append (loop for i in ins unless (assoc (car i) swap) collect (car i))
                                                           (mapcar #'car setup)))
                                  :initial-value 0))
                 (saved nil) (copies nil) (named nil))
            ;; a form that writes only flags, by which the next one selects (CMOVcc): the next one's tied
            ;; destination is copied in before this form (a register neither form reads but as that input)
            (when (and (null target) next (getf c :flags-out))
              (let ((ninput (step-input next))
                    (nreads (append (step-reads next) reads)))
                (when (and ninput (getf (funcall constraints (getf next :form)) :select)
                           (member (getf next :to) '(:out :mid)) (null (getf next :ins)) (null (getf next :setup))
                           (<= (length nreads) 3))
                  (setq early (if (eq (getf next :to) :out) res (funcall new-var 'u8)))
                  (funcall emit `(setq ,early (rec-dest-avoiding ,(if (eq (getf next :to) :out) want 255) ,ninput
                                                                 ,@(pad nreads 3) ,mask))))))
            ;; the destination, chosen before the form
            (cond ((or (null target) from pre))
                  (input (funcall emit `(setq ,target (rec-dest-avoiding ,w ,input ,@(pad reads 3) ,mask))))
                  ((and dest prev) (funcall emit `(setq ,target (rec-cc-dest ,w ,@(pad (subseq prev 0 (min 2 (length prev))) 2)))))
                  (dest (funcall emit `(setq ,target (rec-dest-avoiding ,w 255 ,@(pad reads 3) ,mask)))))
            ;; the fixed registers it writes, kept around it
            (dolist (x fixed)
              (let ((sv (funcall new-var 'u8))
                    (written (if (or (member x (getf c :outs)) (assoc x setup))
                                 1
                                 `(if (= ,(src (cdr (assoc x ins))) ,x) 0 1))))
                (funcall emit `(setq ,sv (rec-save-if ,x ,written ,@(pad regs 4))))
                (push (cons x sv) saved)))
            ;; an operand in a register written before the form reads it: out of it first
            (when (/= clobber 0)
              (dolist (o ops)
                (let ((b (assoc (first o) bind)))
                  (when (and b (not (eq (first o) dest)) (consp (cdr b)) (reg-src-p (cdr b)))
                    (let ((d (funcall new-var 'u8)) (v (src (cdr b))))
                      (funcall emit `(setq ,d (rec-copy-avoiding ,v ,clobber ,mask)))
                      (push (cons (first o) d) named)
                      (push (cons d v) copies))))))
            ;; the fixed registers' values
            (dolist (i ins)
              (let ((e (cdr (assoc (car i) swap))))
                (if e
                    (let ((ev (funcall new-var 'u8)))
                      (funcall emit `(setq ,ev (rec-place-swap ,(car i) ,(src (cdr i))
                                                               ,(or (cdr (assoc e named)) (src (cdr (assoc e bind)))))))
                      (push (cons e ev) named))
                    (funcall emit `(rec-mov ,(car i) ,(src (cdr i)))))))
            (dolist (u setup)
              (funcall emit (funcall call (cdr u) (mapcar (constantly (car u)) (x86f-operands (cdr u))))))
            ;; the form
            (flet ((vals (dr)
                     (mapcar (lambda (o)
                               (let ((b (assoc (first o) bind)))
                                 (cond ((or (eq (first o) dest) (member (cdr b) '(:out :mid))) dr)
                                       ((assoc (first o) named) (cdr (assoc (first o) named)))
                                       (b (src (cdr b)))
                                       (t 0))))
                             ops)))
              (if (and target (getf c :byte))
                  (funcall emit `(if (rec-byte-reg-p ,target)
                                     (progn ,(funcall call f (vals target)) ,(funcall call widen (list target target)))
                                     (progn (rec-save-reg 0) ,(funcall call f (vals 0)) ,(funcall call widen (list target 0))
                                            (rec-restore-reg 0))))
                  (funcall emit (funcall call f (vals (or target 0))))))
            (when from
              (if (consp from)
                  (let ((lo (first from)) (hi (second from)) (comb (getf s :combine)))
                    (funcall emit (funcall call (first comb) (list hi 32)))
                    (funcall emit (funcall call (second comb) (list lo hi)))
                    (funcall emit `(setq ,target (rec-dest-avoiding ,w 255 255 255 255 ,mask)))
                    (funcall emit `(rec-mov ,target ,lo)))
                  (progn
                    (funcall emit `(setq ,target (rec-dest-avoiding ,w 255 255 255 255 ,mask)))
                    (funcall emit `(rec-mov ,target ,from)))))
            (loop for (d . v) in copies do (funcall emit `(unless (= ,d ,v) (rec-temp-free ,d ,target))))
            (loop for (x . sv) in saved do (funcall emit `(rec-restore-if ,x ,sv)))
            (setq prev (and (null target) (remove-if-not #'symbolp reads)))))
        (when mid (funcall emit `(rec-temp-free ,mid ,res)))
        (loop for a in args for k in okinds
              when (eq k :i64) do (funcall emit `(rec-temp-free ,a ,res)))
        res)))

  (defun mem-leaf-p (p)
    "a value of the pool a form reads from memory (POOL-OPERANDS)"
    (and (eq (car p) :leaf) (consp (second p)) (eq (car (second p)) :pool)))

  (defun kind-class (kind)
    "the class of scratch registers a value of KIND lives in: a :v256 value (isel's VEC-WIDE-PLAN) in a :v128
     one's, all of whose bits it takes; every other kind's own"
    (if (eq kind :v256) :v128 kind))

  (defun kind-slots (kind)
    "the 16-byte slots of the spill area a value of KIND takes"
    (if (eq kind :v256) 2 1))

  (defun spill-out-form (slot kind r)
    "the form that keeps register R, a value of KIND, in the spill area from SLOT on"
    (if (eq kind :v256) `(rec-wide-spill-out ,slot ,r) `(rec-spill-out ,slot ,(if (eq kind :v128) 1 0) ,r)))

  (defun spill-in-form (slot kind)
    "the form whose value is a temporary loaded with the value of KIND the spill area has from SLOT on"
    (if (eq kind :v256) `(rec-wide-spill-in ,slot) `(rec-spill-in ,slot ,(if (eq kind :v128) 1 0))))

  (defun wide-constant (x)
    "the 128-bit value both halves of the static :v256 leaf X hold (tile.lisp, LANE-PLAN-V128: (dpb V (byte 128
     128) V)), else nil"
    (and (consp x) (eq (car x) 'dpb) (equal (third x) '(byte 128 128)) (equal (second x) (fourth x)) (second x)))

  (defun pool-leaf-p (p kind)
    "a static leaf of a vector's kind: a value of the block's constant pool, loaded
     into a register or read where it lies (MEM-LEAF-P)"
    (and (eq (car p) :leaf) (eq (kind-class kind) :v128)
         (or (mem-leaf-p p) (not (and (consp (second p)) (keywordp (car (second p))))))))

  (defun pool-leaf-value (p)
    (if (mem-leaf-p p) (second (second p)) (second p)))





  (defvar *operand-order* nil
    "the order the emitter computes a form's operands in: nil, the tile's; :i64 or :v128, the one
     that needs the most scratch registers of that class less the one it holds after first, the
     tile's order between equals (Sethi and Ullman's order for trees), so the operands computed
     first hold their results the shortest time. WRITES-ORDER says which a variant takes")

  (defparameter *operand-orders* '(nil :i64 :v128)
    "the operand orders a variant's plans are tried in (*OPERAND-ORDER*), the
     tile's first: a variant that fits so is emitted as before")

  (defun weight-order (needs)
    "the indices of NEEDS ((n held) ...), heaviest first: N less HELD, largest first, stable"
    (mapcar #'car (stable-sort (loop for (n h) in needs for i from 0 collect (cons i (- n h))) #'> :key #'cdr)))

  (defun operand-order (p)
    "the indices of form P's operands in the order *OPERAND-ORDER* computes them"
    (if *operand-order*
        (if *operand-order-memo*
            (multiple-value-bind (hit found) (gethash p *operand-order-memo*)
              (if found hit
                  (setf (gethash p *operand-order-memo*)
                        (weight-order (loop for c in (cddddr p) for k in (fourth p)
                                            collect (multiple-value-list (plan-temps c k *operand-order*)))))))
            (weight-order (loop for c in (cddddr p) for k in (fourth p)
                                collect (multiple-value-list (plan-temps c k *operand-order*)))))
        (loop for i below (length (cddddr p)) collect i)))

  (defmacro with-operand-order ((order) &body body)
    "BODY with the operands computed in ORDER (*OPERAND-ORDER*), and isel's walks of the plans in it"
    `(let* ((*operand-order* ,order) (isel::*walk-order* (and *operand-order* #'operand-order)))
       ,@body))



  (defvar *plan-temps-memo* nil
    "per-class eq hash table list (i64 v128 k64) memoizing PLAN-TEMPS within a single *OPERAND-ORDER*")

  (defvar *operand-order-memo* nil
    "eq hash table memoizing OPERAND-ORDER within a single *OPERAND-ORDER*")

  (defun make-plan-temps-memo ()
    (list (make-hash-table :test 'eq) (make-hash-table :test 'eq) (make-hash-table :test 'eq)))

  (defun gen-join (file)
    "the file of the high part when FILE is a :join view of the guest (*PROVE-ISA*) whose low part is its GPR
     file (DEFREGS: the R5900's gprq, gpr below gprhi), its register n read and written as GPR n and that
     file's register n (vec.lisp, REC-VJOIN-IN and -OUT); nil for a file with storage"
    (let ((j (and isel::*prove-isa* (symbolp file)
                  (find file (isel::join-views isel::*prove-isa*) :key #'first :test #'core::same-name-p))))
      (when j
        (unless (eq (core::rf-role (core::regs-file isel::*prove-isa* (second j))) :gpr)
          (error "no emitter for the view ~S: its low part ~S is not the GPR file" file (second j)))
        (third j))))

  (defun plan-gprs (plan &optional (kind :i64) (class :i64))
    "the register fields a plan (a value of KIND) reads into CLASS (:i64 or :v128) registers"
    (let ((memo (make-hash-table :test 'eq)))
      (labels ((walk (p k)
                 (cond ((or (null p) (eq (car p) :call)) nil)
                       ((eq (car p) :leaf)
                        (let ((x (second p)))
                          (cond ((and (eq k class) (consp x) (eq (car x) :reg)) (list (second x)))
                                ;; a :join view's register whose low part is a GPR (GEN-JOIN): that GPR
                                ((and (eq class :i64) (consp x) (eq (car x) :rf) (cddr x) (gen-join (second x)))
                                 (list (third x))))))
                       (t (let ((hit (assoc k (gethash p memo))))
                            (if hit
                                (cdr hit)
                                (let ((v (if (eq (car p) :static)
                                             (remove-duplicates (append (walk (third p) k) (walk (fourth p) k)))
                                             (remove-duplicates
                                              (loop for c in (cddddr p) for ck in (fourth p) append (walk c ck))))))
                                  (push (cons k v) (gethash p memo))
                                  v)))))))
        (walk plan kind))))

  (defun word0-slot-leaf-p (x)
    "is X a narrow state slot held in VMX/SPU word 0 (bits 96..127): (ash (:slot S) 96)?"
    (and (consp x) (eq (car x) 'ash) (eql (third x) 96)
         (consp (second x)) (eq (car (second x)) :slot) (symbolp (second (second x)))))

  (defun word0-slot-write-p (target plan)
    "does writing PLAN to TARGET store a vector register's word 0 (:word) into a narrow state slot?"
    (and (consp target) (eq (car target) :slot) (symbolp (second target)) (integerp (third target))
         (<= (third target) 32)
         (consp plan) (eq (car plan) :op) (eq (second plan) :word) (consp (fifth plan))))

  (defun write-effective (w)
    "when W is a word-0 narrow slot write on a vector host, unwrap (:op :word ...) to its inner :v128 plan;
     otherwise return W unchanged. Returns (values effective-write kind)"
    (let ((target (car w)) (plan (cdr w)))
      (if (and (> +rec-nvscratch+ 0) (word0-slot-write-p target plan))
          (values (cons target (fifth plan)) :v128)
          (values w (plan-kind target plan)))))

  (defun plan-slots (plan &optional (kind :i64) (v128-p t))
    "the state slot names a plan (a value of KIND) reads at :v128 (V128-P true) or non-:v128 (V128-P nil)"
    (let ((memo (make-hash-table :test 'eq)))
      (labels ((walk (p k)
                 (cond ((or (null p) (eq (car p) :call)) nil)
                       ((eq (car p) :leaf)
                        (let ((x (second p)))
                          (cond ((and v128-p (eq k :v128) (word0-slot-leaf-p x))
                                 (list (second (second x))))
                                ((and (if v128-p (eq k :v128) (not (eq k :v128)))
                                      (consp x) (eq (car x) :slot) (symbolp (second x)))
                                 (list (second x))))))
                       (t (let ((hit (assoc k (gethash p memo))))
                            (if hit
                                (cdr hit)
                                (let ((v (if (eq (car p) :static)
                                             (remove-duplicates (append (walk (third p) k) (walk (fourth p) k)))
                                             (remove-duplicates
                                              (loop for c in (cddddr p) for ck in (fourth p) append (walk c ck))))))
                                  (push (cons k v) (gethash p memo))
                                  v)))))))
        (walk plan kind))))

  (defun plan-word0-slots (plan &optional (kind :i64))
    "the narrow state slot names a plan reads as word-0 vector leaves (ash (:slot S) 96)"
    (let ((memo (make-hash-table :test 'eq)))
      (labels ((walk (p k)
                 (cond ((or (null p) (eq (car p) :call)) nil)
                       ((eq (car p) :leaf)
                        (when (and (eq k :v128) (word0-slot-leaf-p (second p)))
                          (list (second (second (second p))))))
                       (t (let ((hit (assoc k (gethash p memo))))
                            (if hit
                                (cdr hit)
                                (let ((v (if (eq (car p) :static)
                                             (remove-duplicates (append (walk (third p) k) (walk (fourth p) k)))
                                             (remove-duplicates
                                              (loop for c in (cddddr p) for ck in (fourth p) append (walk c ck))))))
                                  (push (cons k v) (gethash p memo))
                                  v)))))))
        (walk plan kind))))

  (defun plan-vconst-leaves (plan &optional (kind :i64) (seen (make-hash-table :test 'eq)))
    "non-memory 128-bit constant leaf expressions in PLAN (walking each shared DAG node once)"
    (let ((out nil))
      (labels ((walk (p k)
                 (cond ((or (null p) (eq (car p) :call)) nil)
                       ((eq (car p) :leaf)
                        (when (and (eq k :v128) (pool-leaf-p p :v128) (not (mem-leaf-p p))
                                   (not (word0-slot-leaf-p (second p))))
                          (push (second p) out)))
                       ((member k (gethash p seen)) nil)
                       (t (push k (gethash p seen))
                          (if (eq (car p) :static)
                              (progn (walk (third p) k) (walk (fourth p) k))
                              (loop for c in (cddddr p) for ck in (fourth p) do (walk c ck)))))))
        (walk plan kind)
        (nreverse out))))

  (defun plan-vconst-counts (leaves)
    "group constant leaf expressions LEAVES into ((expr . count) ...) in first-seen order,
     normalising integer constants to 128 bits and clamping each count to 255"
    (let ((out nil))
      (dolist (x leaves)
        (let* ((k (if (integerp x) (wrap 128 x) x))
               (e (assoc k out :test #'equal)))
          (if e
              (when (< (cdr e) 255) (incf (cdr e)))
              (push (cons k 1) out))))
      (nreverse out)))

  (defun v128-state-slot-base (slot)
    "if SLOT (or a limb NAME-0 / NAME-1 of one) refers to a 128-bit state slot of *PROVE-ISA*,
     return that 128-bit slot's symbol, else nil"
    (when (and isel::*prove-isa* (symbolp slot))
      (let* ((slots (isel::guest-slots isel::*prove-isa*))
             (name (symbol-name slot))
             (direct (assoc name slots :key #'symbol-name :test #'string=)))
        (cond ((and direct (= (cdr direct) 128)) (car direct))
              (t (let ((dash (position #\- name :from-end t)))
                   (when (and dash (> dash 0) (< (1+ dash) (length name))
                              (every #'digit-char-p (subseq name (1+ dash))))
                     (let ((base (assoc (subseq name 0 dash) slots :key #'symbol-name :test #'string=)))
                       (when (and base (= (cdr base) 128)) (car base))))))))))

  (defun float-form-p (plan)
    "is form PLAN a scalar float form on general registers (XMM-NODE: genx86.lisp)?"
    (and (consp (second plan)) (member (car (second plan)) '(:xmm :fpflags)) t))

  (defun form-vec-temps (plan)
    "the vector scratch registers form PLAN, whose own result is in none, holds while it runs: an XMM register
     per float operand of a scalar float form on general registers, one when it has none; else the copies its
     operands need"
    (if (float-form-p plan)
        (max 1 (count-if #'identity (getf (tile-of (second plan)) :widths)))
        (non-evex-vec-bounce-count plan)))

  (defun plan-temps-1 (plan kind class memo)
    "-> the most scratch registers of CLASS PLAN (a value of KIND) holds at once,
     and how many its result holds (0 or 1), memoized in MEMO"
    (cond ((or (null plan) (eq (car plan) :call)) (values 0 0))
          ((eq (car plan) :leaf) (if (and (eq (kind-class kind) class) (not (mem-leaf-p plan))) (values 1 1) (values 0 0)))
          (t (let* ((mine (eq (kind-class kind) class)) (tab (cond ((eq class :i64) (first memo)) ((eq class :v128) (second memo)) (t (third memo))))
                    (hit (assoc kind (gethash plan tab))))
               (if hit
                   (values (cadr hit) (cddr hit))
                   (multiple-value-bind (r1 r2)
                       (if (eq (car plan) :static)
                           (let ((a (plan-temps-1 (third plan) kind class memo))
                                 (b (plan-temps-1 (fourth plan) kind class memo)))
                             (values (max a b) (if mine 1 0)))
                           (let* ((need 0) (held 0)
                                  (needs (loop for c in (cddddr plan) for k in (fourth plan)
                                               collect (multiple-value-list (plan-temps-1 c k class memo))))
                                  ;; ordered by this class's counts when that is the order's, without counting again
                                  (order (cond ((null *operand-order*) (loop for i below (length needs) collect i))
                                               ((eq *operand-order* class) (weight-order needs))
                                               (t (operand-order plan)))))
                             (dolist (i order)
                               (destructuring-bind (n h) (nth i needs)
                                 (setq need (max need (+ held n)) held (+ held h))))
                             ;; a scalar float form on general registers (XMM-NODE): an XMM register per float
                             ;; operand (one when it has none), whose general registers are free after them; the
                             ;; result in one of those, or beside an operand that is no float
                             (if (float-form-p plan)
                                 (if (eq class :v128)
                                     (values (max need (form-vec-temps plan)) 0)
                                     (values (max need held
                                                  (+ 1 (loop for (n h) in needs
                                                             for w in (getf (tile-of (second plan)) :widths)
                                                             unless w sum h)))
                                             (if mine 1 0)))
                                 (let ((vbounce (if (eq class :v128) (non-evex-vec-bounce-count plan) 0)))
                                   (cond ((not mine) (values (max need (+ held vbounce)) 0))
                                         ;; a form with fixed registers (MUL's RAX and RDX, a shift's CL): its
                                         ;; result passes over them, an operand may be copied out (FIXED-TEMPS)
                                         ((fixed-temps (second plan)) (values (max need (+ held (fixed-temps (second plan)))) 1))
                                         ;; the form's scratch destination and the flag's register
                                         ((and (consp (second plan)) (member (car (second plan)) '(:cfout1 :ofout1)))
                                          (values (max need (+ held 2)) 1))
                                         ;; the result in an operand's register: SETcc's after
                                         ;; the compare read them (REC-CC-DEST), a two-address
                                         ;; form's in its destination operand's (REC-DEST). Each
                                         ;; operand counts one register, an alias too, so when
                                         ;; the operands are aliases the new temporary is one of
                                         ;; those counted
                                         ((or (and (consp (second plan)) (eq (car (second plan)) :cc) (= (length (fourth plan)) 2))
                                              (result-in-operand-p plan))
                                          (values (max need held 1) 1))
                                         (t (values (max need (+ held 1 vbounce)) 1)))))))
                     (push (cons kind (cons r1 r2)) (gethash plan tab))
                     (values r1 r2)))))))


  (defun plan-temps (plan kind &optional (class :i64))
    "-> the most scratch registers of CLASS (:i64 the general ones, :v128
     the XMM ones) PLAN (a value of KIND) holds at once, and how many its
     result holds (0 or 1). A form's operands are computed in the order
     *OPERAND-ORDER* gives, each holding its register until the form reads
     it (then rec-temp-free, rec-vtemp-free); the result is taken after them"
    (if *plan-temps-memo*
        (plan-temps-1 plan kind class *plan-temps-memo*)
        (let ((*plan-temps-memo* (make-plan-temps-memo)))
          (plan-temps-1 plan kind class *plan-temps-memo*))))


  (defun then-write-p (w) (member (caar w) '(:gpr-then :gpr-seq :word-then)))

  (defun plan-kind (target plan)
    "the kind of the value PLAN computes for TARGET: :effect for a store,
     :call for a defcall, :i64 for a (:call-arg ...), (:gpr-then n), (:gpr-seq n) or (:goal ...),
     the plan's own for a form, else by the target's width in the guest
     (isel's *prove-isa*, which GEN-EMITTER and FITS-ON bind): asked with no guest bound it is refused, for a
     128-bit place would be counted among the general registers"
    (cond ((eq (car target) :store) :effect)
          ((eq (car target) :call) :call)
          ((eq (car target) :call-arg) :i64)
          ((member (car target) '(:gpr-then :gpr-seq :word :word-then :goal)) :i64)
          ((and plan (eq (car plan) :op)) (third plan))
          (isel::*prove-isa* (isel::write-kind target))
          (t (error "the kind of the value for ~S: no guest ISA is bound (isel::*prove-isa*)" target))))

  (defun writes-temps (writes &optional (class :i64))
    "the most scratch registers of CLASS a variant's WRITES hold at once:
     each plan's result is held until the commits; a (:gpr-then ...)
     write's plan runs after them, and a (:word-then ...) write's result
     is free again once it is committed. Around a (:call ...), argument
     temps are freed at the call and a returned scalar holds 1 temp into
     post-call writes."
    (let* ((calls (remove-if-not (lambda (w) (eq (caar w) :call)) writes))
           (has-ret (some (lambda (w) (and (consp (cdr w)) (eq (cadr w) :call) (fourth (cdr w)))) calls))
           (args (and calls (remove-if-not (lambda (w) (eq (caar w) :call-arg)) writes)))
           (rest (if calls (remove-if (lambda (w) (member (caar w) '(:call :call-arg))) writes) writes))
           (need 0) (held 0)
           (then (remove-if-not #'then-write-p rest))
           (main (remove-if #'then-write-p rest)))
      (when args
        (dolist (w args)
          (multiple-value-bind (n h) (plan-temps (cdr w) (plan-kind (car w) (cdr w)) class)
            (setq need (max need (+ held n)) held (+ held h))))
        (setq held (if (and has-ret (eq class :i64)) 1 0)
              need (max need held)))
      (when (and calls (not args) has-ret (eq class :i64))
        (setq held 1 need (max need 1)))
      (dolist (w (append (remove :store main :key #'caar)
                         (remove-if-not (lambda (w) (eq (caar w) :store)) main)))
        (multiple-value-bind (ew kind) (write-effective w)
          (multiple-value-bind (n h) (plan-temps (cdr ew) kind class)
            (setq need (max need (+ held n)) held (+ held h)))))
      ;; the others' results stay taken (a temporary is dead at the
      ;; instruction's end only)
      (dolist (w then need)
        (multiple-value-bind (n h) (plan-temps (cdr w) :i64 class)
          (setq need (max need (+ held n)))
          (unless (member (caar w) '(:word-then :gpr-seq)) (setq held (+ held h)))))))

  (defun plan-count (plan test)
    "how many nodes and leaves of PLAN satisfy TEST (a function of the node
     and the kind it is a value of)"
    (let ((memo (make-hash-table :test 'eq)))
      (labels ((walk (p kind)
                 (if (null p)
                     0
                     (let ((hit (assoc kind (gethash p memo))))
                       (if hit
                           (cdr hit)
                           (let ((v (cond ((member (car p) '(:leaf :call)) (if (funcall test p kind) 1 0))
                                          ((eq (car p) :static) (max (walk (third p) kind) (walk (fourth p) kind)))
                                          (t (+ (if (funcall test p kind) 1 0)
                                                (loop for c in (cddddr p) for k in (fourth p) sum (walk c k)))))))
                             (push (cons kind v) (gethash p memo))
                             v))))))
        (walk plan nil))))

  (defun space-store-p (p kind)
    (declare (ignore kind))
    (and (eq (car p) :op) (consp (second p)) (eq (car (second p)) :smem) (eq (third p) :effect)))

  (defun target-leaf (target)
    "the leaf that reads TARGET's own value"
    (case (car target)
      ((:gpr :gpr-then :gpr-seq) (list :reg (second target)))
      ((:word :word-then) (list :word (second target)))
      (:slot (list :slot (second target)))
      (:fpr (list :fpr (second target)))
      (:rf (list :rf (second target) (third target)))
      (t nil)))

  (defun writes-slot-reads (writes)
    "the state slots WRITES' plans read ((:slot name) anywhere in them), each once; a shared piece is walked once"
    (let ((out nil) (seen (make-hash-table :test 'eq)))
      (labels ((walk (x)
                 (cond ((or (atom x) (gethash x seen)))
                       ((and (eq (car x) :slot) (consp (cdr x)) (symbolp (second x)) (null (cddr x)))
                        (pushnew (second x) out))
                       (t (setf (gethash x seen) t) (walk (car x)) (walk (cdr x))))))
        (dolist (w writes) (walk (cdr w))))
      (nreverse out)))

  (defun plan-same (plan target)
    "a static test under which PLAN's value is TARGET's own (t: always), or nil"
    (cond ((null plan) nil)
          ((and (eq (car plan) :leaf) (target-leaf target) (equal (second plan) (target-leaf target))) t)
          ((eq (car plan) :static)
           (let ((a (plan-same (third plan) target)) (b (plan-same (fourth plan) target)) (c (second plan)))
             (cond ((and (eq a t) (eq b t)) t)
                   ((and (null a) (null b)) nil)
                   ((null a) (if (eq b t) `(not ,c) `(and (not ,c) ,b)))
                   ((null b) (if (eq a t) c `(and ,c ,a)))
                   (t `(if ,c ,a ,b)))))
          (t nil)))

  (defun static-leaf-expr-p (p)
    "is P a (:leaf expr) whose EXPR is a compile-time/decode-time static expression (not a guest register,
     slot, register file, pool constant, or call result)?"
    (and (consp p) (eq (car p) :leaf)
         (not (and (consp (second p)) (keywordp (car (second p)))))))

  (defun plan-select-targets (p)
    "when plan P (containing no :static nodes) always evaluates to one or two statically known expressions
     (a static leaf, or a :cc/:fcc conditional select whose selected operands are static), return a list of
     those 1 or 2 expressions; else nil"
    (cond ((static-leaf-expr-p p) (list (second p)))
          ((and (consp p) (eq (car p) :op) (consp (second p)) (member (car (second p)) '(:cc :fcc))
                (>= (length (cddddr p)) 3))
           (let* ((okinds (fourth p)) (ops (cddddr p)) (n (length ops)))
             (when (and (= n (length okinds))
                        (eq (nth (- n 2) okinds) :i64)
                        (eq (nth (- n 1) okinds) :i64))
               (let ((a (plan-select-targets (nth (- n 2) ops)))
                     (b (plan-select-targets (nth (- n 1) ops))))
                 (when (and a b)
                   (let ((both (remove-duplicates (append a b) :test #'equal)))
                     (when (<= (length both) 2) both)))))))
          (t nil)))

  (defun plan-npc-note-form (p)
    "emit-time form recording statically known exit target(s) for an NPC write plan P (splitting :static
     choices), or nil when P's target is dynamic"
    (cond ((null p) nil)
          ((eq (car p) :static)
           (let ((a (plan-npc-note-form (third p))) (b (plan-npc-note-form (fourth p))))
             (when (or a b) `(if ,(second p) ,a ,b))))
          (t (let ((ts (plan-select-targets p)))
               (case (length ts)
                 (1 `(rec-note-exit-1 (wrap 64 ,(first ts))))
                 (2 `(rec-note-exit-2 (wrap 64 ,(first ts)) (wrap 64 ,(second ts))))
                 (t nil))))))

  (defvar *shared-temps-trace* nil
    "nil, or a cons whose car SHARED-TEMPS pushes, for each node it walks, the most registers held while
     the node is computed: the live counts whose largest is the peak (spillsat.lisp reads them)")
  (defvar *shared-temps-ids* nil
    "optional precomputed PLAN-ID-TABLE for SHARED-TEMPS across repeated traces of one write list")

  (defun plan-kkey (kind id)
    "compact integer key for (KIND . PLAN-ID) to avoid consing and EQUAL hashing"
    (logior (ash id 2) (case (kind-class kind) (:i64 0) (:v128 1) (:k64 2) (t 3))))

  (defun make-kind-of (kinds)
    "O(1) target -> kind lookup function backed by an EQUAL hash table"
    (let ((h (make-hash-table :test 'equal)))
      (dolist (e kinds) (unless (nth-value 1 (gethash (car e) h)) (setf (gethash (car e) h) (cdr e))))
      (lambda (target) (gethash target h))))

  (defun shared-temps (writes kinds uses class)
    "the most scratch registers of CLASS the emitter holds at once for
     WRITES' plans when each subplan of USES ((key . occurrences) ...) that
     occurs twice is computed once: its register is held from its first
     occurrence to its last one's reader, to the instruction's end when it
     is a write's result. A form's operands hold theirs until it has its
     result (a new register: the copy of a held operand, at worst), a carry
     or flag node one more beside it, and every write's result until the
     commits"
    (let* ((live 0) (peak 0) (frames nil) (most 0)
           (ids (or *shared-temps-ids* (isel::plan-id-table (mapcar #'cdr writes))))
           (isel::*walk-shared-ids* ids)
           (kind-of (make-kind-of kinds))
           (left (make-hash-table :test 'eql))
           (shared (make-hash-table :test 'eql))
           (kept (make-hash-table :test 'eql)))
      (flet ((kkey (k p) (plan-kkey k (gethash p ids))))
        (dolist (e uses)
          (let ((kk (kkey (caar e) (cdar e))))
            (setf (gethash kk left) (cdr e))
            (when (> (cdr e) 1) (setf (gethash kk shared) t))))
        (dolist (w writes)
          (setf (gethash (kkey (funcall kind-of (car w)) (cdr w)) kept) t))
        (labels ((take (n) (incf live n) (setq peak (max peak live) most (max most live)))
                 (last-p (kk)
                   "count an occurrence of KK -> is it the last (its reader frees the register)?"
                   (let ((rem (1- (gethash kk left 0))))
                     (setf (gethash kk left) rem)
                     (when (> isel::*walk-static* 0)
                       (setf (gethash kk kept) t))
                     (let ((outer (and (= rem 0) (not (gethash kk kept))
                                       ;; an enclosing form still needs KK from an earlier operand:
                                       ;; defer freeing KK until that outermost enclosing form finishes
                                       (find-if (lambda (f) (member kk (first f) :test #'eql)) frames :from-end t))))
                       (when outer (incf (second outer)))
                       (prog1 (and (= rem 0) (not (gethash kk kept)) (null outer))
                         (when frames (push kk (first (first frames)))))))))
          (isel::walk-shared
           writes kind-of
           (lambda (p kind first args)
             ;; -> the registers of CLASS this value's reader frees after it
             (let* ((kk (kkey kind p))
                    ;; the form has run: nothing holds its operands for it any more
                    (popped (and first (not (eq first :static)) (not (eq (car p) :leaf)) (pop frames)))
                    (deferred (if popped (second popped) 0)))
               (setq most live)
               (prog1
                (cond ((eq first :static)
                       ;; its register is a branch's: freed by its reader only if either's would be
                       (if (eq (kind-class kind) class) (min (or (first args) 1) (or (second args) 1)) 0))
                      ((not (eq (kind-class kind) class))
                       (unless (or (eq (car p) :leaf) (null first))
                         (let ((vbounce (if (eq class :v128) (form-vec-temps p) 0)))
                           (take vbounce)
                           (decf live (+ vbounce (reduce #'+ (remove nil args))))))
                       0)
                      ((mem-leaf-p p) 0)
                      ;; a pool value is loaded where it is read, never held for a later reader
                      ((and (null first) (gethash kk shared)) (if (last-p kk) 1 0))
                      ((eq (car p) :leaf)
                       (take 1)
                       (if (gethash kk shared) (if (last-p kk) 1 0) 1))
                      (t
                       (let ((extra (+ (if (and (eq class :i64) (consp (second p))
                                                (member (car (second p)) '(:cfout :ofout :cfout1 :ofout1 :cf)))
                                           1 0)
                                       (if (eq class :v128) (non-evex-vec-bounce-count p) 0))))
                         (take (+ 1 extra))
                         (decf live (+ extra (reduce #'+ (remove nil args))))
                         (if (gethash kk shared) (if (last-p kk) 1 0) 1))))
                (when (> deferred 0) (decf live deferred))
                (when *shared-temps-trace* (push most (car *shared-temps-trace*))))))
           nil
           ;; a form's operands are read when it runs: what they gave it is held till then
           (lambda (p kind) (declare (ignore p kind)) (push (list nil 0) frames)))
          peak))))

  (defun count-bump (counts key)
    "COUNTS ((key . n) ...) with KEY's one more, COUNTS itself unchanged"
    (let ((e (assoc key counts :test #'equal)))
      (if e (acons key (1+ (cdr e)) (remove e counts :test #'eq)) (acons key 1 counts))))

  (defun count-max (a b)
    "the counts of A and B, each key's the larger: two exclusive branches"
    (let ((out (copy-list a)))
      (dolist (e b out)
        (let ((o (assoc (car e) out :test #'equal)))
          (cond ((null o) (push e out))
                ((> (cdr e) (cdr o)) (setq out (acons (car e) (cdr e) (remove o out :test #'eq)))))))))

  (defun count-sum (a b)
    "the counts of A and B, each key's added: one after the other"
    (let ((out (copy-list a)))
      (dolist (e b out)
        (let ((o (assoc (car e) out :test #'equal)))
          (setq out (acons (car e) (+ (cdr e) (if o (cdr o) 0)) (if o (remove o out :test #'eq) out)))))))

  (defun guest-read-p (p)
    "is plan node P a read of guest memory or of a declared space (a load, not a store)?"
    (and (eq (car p) :op) (consp (second p)) (member (car (second p)) '(:mem :smem)) (not (eq (third p) :effect))))

  (defun trees-reread-p (writes)
    "do WRITES' plans as trees compute one read of guest memory twice on a
     path through their static choices? As trees a repeated subplan is
     computed again, and another thread may store between the two reads:
     the instruction would see two values where the guest's reads one"
    (let ((ids (isel::plan-id-table (mapcar #'cdr writes)))
          (memo (make-hash-table :test 'eq)))
      (labels ((reads (p)
                 (cond ((or (null p) (member (car p) '(:leaf :call))) nil)
                       ((gethash p memo))
                       (t (setf (gethash p memo)
                                (if (eq (car p) :static)
                                    (count-max (reads (third p)) (reads (fourth p)))
                                    (let ((sum nil))
                                      (dolist (c (cddddr p)) (setq sum (count-sum sum (reads c))))
                                      (if (guest-read-p p) (count-bump sum (gethash p ids)) sum))))))))
        (let ((all nil))
          (dolist (w writes) (setq all (count-sum all (reads (cdr w)))))
          (some (lambda (e) (> (cdr e) 1)) all)))))

  (defun path-uses (writes kind-of)
    "((key . n) ...), KEY (kind . subplan): the most times each subplan of
     WRITES' plans occurs on one path through their static choices, met as
     WALK-SHARED meets them (a repeat's operands not again). The emitter
     writes one branch of a choice, so a subplan in each of two exclusive
     branches occurs once: shared, it would hold its register for a reader
     that is never written"
    (let ((ids (or *shared-temps-ids* (isel::plan-id-table (mapcar #'cdr writes))))
          (reps (make-hash-table :test 'eql))
          (korder nil)
          (seen (make-hash-table :test 'eql))
          (counts (make-hash-table :test 'eql)))
      (labels ((copy-ht (h)
                 (let ((out (make-hash-table :test 'eql)))
                   (maphash (lambda (k v) (setf (gethash k out) v)) h)
                   out))
               (bump (kk) (incf (gethash kk counts 0)))
               (walk (p kind undo)
                 (cond ((or (null p) (eq (car p) :call)) undo)
                       ((eq (car p) :static)
                        (let* ((saved (copy-ht counts))
                               (ua (walk (third p) kind nil))
                               (ca counts))
                          (dolist (k ua) (remhash k seen))
                          (setq counts saved)
                          (let ((ub (walk (fourth p) kind nil)))
                            (dolist (k ub) (remhash k seen))
                            (maphash (lambda (k v)
                                       (let ((o (gethash k counts 0)))
                                         (when (> v o) (setf (gethash k counts) v))))
                                     ca)
                            undo)))
                       ((not (member (kind-class kind) '(:i64 :v128 :k64)))
                        (if (eq (car p) :leaf) undo (walk-ops p undo)))
                       (t
                        (let ((kk (plan-kkey kind (gethash p ids))))
                          (unless (gethash kk reps)
                            (setf (gethash kk reps) (cons kind p))
                            (push kk korder))
                          (if (gethash kk seen)
                              (progn (unless (pool-leaf-p p kind) (bump kk)) undo)
                              (let ((u2 (if (eq (car p) :leaf) undo (walk-ops p undo))))
                                (unless (gethash kk seen)
                                  (setf (gethash kk seen) t)
                                  (push kk u2))
                                (unless (pool-leaf-p p kind) (bump kk))
                                u2))))))
               (walk-ops (p undo)
                 (dolist (o (isel::ordered-operands p) undo)
                   (setq undo (walk (second o) (third o) undo)))))
        (dolist (w (isel::write-order writes))
          (walk (cdr w) (funcall kind-of (car w)) nil))
        (let ((out nil))
          (dolist (kk korder out)
            (let ((n (gethash kk counts 0)))
              (when (> n 0) (push (cons (gethash kk reps) n) out))))))))

  (defvar *variant-share-base-memo* nil "Optional EQ hash table (writes -> (pwrites kinds uses nvalues loads) or NIL) memoizing operand-order-invariant VARIANT-SHARE-NEED analysis.")

  (defun variant-share-base (writes)
    "Operand-order-invariant base analysis for VARIANT-SHARE-NEED: -> (pwrites kinds uses nvalues loads) or nil when a guard fails. Memoized by EQ on WRITES in *VARIANT-SHARE-BASE-MEMO* when non-nil."
    (when *variant-share-base-memo*
      (multiple-value-bind (hit found) (gethash writes *variant-share-base-memo*)
        (when found (return-from variant-share-base hit))))
    (let* ((raw-pwrites (writes-pool-operands writes))
           (pwrites (mapcar (lambda (w) (nth-value 0 (write-effective w))) raw-pwrites))
           (kinds (mapcar (lambda (w)
                            (multiple-value-bind (ew kind) (write-effective w)
                              (cons (car ew) kind)))
                          raw-pwrites))
           (uses (path-uses pwrites (lambda (target) (cdr (assoc target kinds :test #'equal))))))
      (let ((result
              (and (some (lambda (e) (> (cdr e) 1)) uses)
                   ;; a write left out under a static test (PLAN-SAME): what it computes is not always there
                   (notany (lambda (w ew)
                             (and (eq w ew) (not (eq (car (car w)) :store))
                                  (let ((same (plan-same (cdr w) (car w)))) (and same (not (eq same t))))))
                           raw-pwrites pwrites)
                   (notany (lambda (w) (> (plan-count (cdr w) (lambda (p kind)
                                                                (declare (ignore kind))
                                                                (and (eq (car p) :op) (implicit-result-p (second p)))))
                                          0))
                           pwrites)
                   (let ((values nil) (loads 0))
                     ;; the pool's values it reads: a read each time a form that is emitted has one
                     (isel::walk-shared pwrites (lambda (target) (cdr (assoc target kinds :test #'equal)))
                                        (lambda (p kind first args)
                                          (declare (ignore first args))
                                          (when (pool-leaf-p p kind)
                                            (incf loads)
                                            (pushnew (pool-leaf-value p) values :test #'equal))
                                          nil))
                     (list pwrites kinds uses (length values) loads)))))
        (when *variant-share-base-memo*
          (setf (gethash writes *variant-share-base-memo*) result))
        result)))

  (defun variant-share-need (writes)
    "the subplans WRITES' plans repeat, for GEN-PLAN to compute each once
     ((:share :uses ((key . occurrences) ...) :defs nil :temps n :vtemps n
     :values n :loads n), KEY (kind . subplan); the scratch registers the
     shared plans hold at once (SHARED-TEMPS) and the pool values and reads
     of them), or nil: nothing repeats, or a plan has a result in an implicit register
     (GEN-STEPS takes its operands' registers), or a write is left out
     under a static test"
    (let ((base (variant-share-base writes)))
      (when base
        (destructuring-bind (pwrites kinds uses nvalues loads) base
          (list :share :uses uses :defs nil :temps (shared-temps pwrites kinds uses :i64) :vtemps (shared-temps pwrites kinds uses :v128)
                      :values nvalues :loads loads)))))

  (defun variant-share (writes)
    "VARIANT-SHARE-NEED of WRITES when the plans so shared fit the scratch
     registers and an instruction's share of the pool, else nil: the
     variant is then emitted as trees, if those fit"
    (let ((share (variant-share-need writes)))
      (and share
           (<= (getf (cdr share) :temps) +rec-nscratch+) (<= (getf (cdr share) :vtemps) +rec-nvscratch+)
           (<= (getf (cdr share) :values) +rec-pool-insn+) (<= (getf (cdr share) :loads) +rec-pool-insn-loads+)
           share)))

  (defun writes-op-count (writes &optional once)
    "the host operations of WRITES' plans on the longest path through their static choices: as trees, or with
     ONCE each repeated subplan counted where it is first computed alone. A choice met again on another path
     counts there what it did on the first: walked anew for each path to it, nested choices double the work"
    (let ((ids (isel::plan-id-table (mapcar #'cdr writes))) (memo (make-hash-table :test 'eql))
          (seen (make-hash-table :test 'eql)) (trail nil))
      (labels ((undo (mark) (loop until (eq trail mark) do (remhash (pop trail) seen)))
               (size (p)
                 (cond ((or (null p) (member (car p) '(:leaf :call))) 0)
                       (once (let ((id (gethash p ids)))
                               (cond ((gethash id seen) 0)
                                     ((eq (car p) :static)
                                      (let ((n (or (gethash id memo)
                                                   (let* ((mark trail) (a (size (third p))) (b (progn (undo mark) (size (fourth p)))))
                                                     (undo mark)
                                                     (setf (gethash id memo) (max a b))))))
                                        (setf (gethash id seen) t)
                                        (push id trail)
                                        n))
                                     (t (setf (gethash id seen) t)
                                        (push id trail)
                                        (1+ (loop for c in (cddddr p) sum (size c)))))))
                       ((gethash (gethash p ids) memo))
                       (t (setf (gethash (gethash p ids) memo)
                                (if (eq (car p) :static)
                                    (max (size (third p)) (size (fourth p)))
                                    (1+ (loop for c in (cddddr p) sum (size c)))))))))
        (loop for w in writes sum (size (cdr w))))))

  ;; ---- the spill (vec.lisp's spill area) ----------------------------------------------------------

  (defun rec-spill-slot (state)
    "the slot of guest state STATE that is its spill area: REC-SPILL, in STATE's package"
    (intern "REC-SPILL" (symbol-package state)))

  (defun rec-spill-slots (state)
    "how many 16-byte slots of STATE's spill area (its REC-SPILL, an array of 128-bit values) a variant
     may spill to; 0 when it has none. The last slot is kept for the recompiler's scratch word
     (REC-SCRATCH-OFF-FORM)"
    (let ((spec (find (symbol-name (rec-spill-slot state)) (core::struct-slot-specs state)
                      :key (lambda (sp) (symbol-name (first sp))) :test #'string=)))
      (cond ((null spec) 0)
            ((let ((ty (second spec)))
               (and (consp ty) (eq (car ty) 'simple-array) (equal (second ty) '(unsigned-byte 128))
                    (consp (third ty)) (= (length (third ty)) 1) (integerp (first (third ty)))))
             (let ((n (first (third (second spec)))))
               (if (> n 0) (1- n) n)))
            (t (error "~S's ~S has the type ~S: a spill area is a (simple-array (unsigned-byte 128) (n))"
                      state (first spec) (second spec))))))

  (defun rec-scratch-off-form (state)
    "the offset in STATE of the recompiler's scratch word (MXCSR stored and loaded back through it after a
     float flag tile, genx86.lisp): the last slot of STATE's spill area, which REC-SPILL-SLOTS leaves to
     no variant. Every guest with a spill area has one in the same place; no guest's state names a slot
     for it"
    (cond ((plusp (rec-spill-slots state))
           `(+ (slot-offset ,state ,(rec-spill-slot state)) ,(* 16 (rec-spill-slots state))))
          (t (error "~S has no scratch word for a float flag tile's status: it has no spill area (REC-SPILL)"
                    state))))

  (defvar *rec-gen-spill-slots* nil
    "the spill slots of the guest whose emitters are generated (REC-SPILL-SLOTS of its state, which
     REC-GUEST-EMITTERS binds), or nil: REC-GEN-SPILL-SLOTS's")

  (defvar *rec-gen-vec-files* nil
    "the 128-bit register files of the guest whose emitters are generated that its blocks may hold in vector
     aliases (its map's :vec-files, which REC-GUEST-EMITTERS binds): an element of one, at a static index, is a
     128-bit state slot of vec.lisp's (REC-VSLOT-IN, REC-VSLOT-OUT), counted as one; read or written other than
     whole (a lane, a float) it is kept in the state for the block (REC-VSLOT-BAN)")

  (defun vec-file-off (x)
    "the offset's form of the file element X, (:rf file index)"
    `(rec-file-off ,(second x) ,(third x)))

  (defun gen-vec-file-p (file)
    "is FILE one of *REC-GEN-VEC-FILES*?"
    (and (symbolp file) (member (symbol-name file) *rec-gen-vec-files* :key #'symbol-name :test #'string=)))

  (defun plan-vec-file-elems (plan &optional (kind :i64) (v128-p t))
    "the elements (:rf file index) of *REC-GEN-VEC-FILES* a plan (a value of KIND) reads at :v128 (V128-P true)
     or otherwise (V128-P nil), as PLAN-SLOTS the slots"
    (let ((memo (make-hash-table :test 'eq)))
      (labels ((walk (p k)
                 (cond ((or (null p) (eq (car p) :call)) nil)
                       ((eq (car p) :leaf)
                        (let ((x (second p)))
                          (when (and (if v128-p (eq k :v128) (not (eq k :v128)))
                                     (consp x) (eq (car x) :rf) (cddr x) (gen-vec-file-p (second x)))
                            (list x))))
                       (t (let ((hit (assoc k (gethash p memo))))
                            (if hit
                                (cdr hit)
                                (let ((v (if (eq (car p) :static)
                                             (remove-duplicates (append (walk (third p) k) (walk (fourth p) k))
                                                                :test #'equal)
                                             (remove-duplicates
                                              (loop for c in (cddddr p) for ck in (fourth p) append (walk c ck))
                                              :test #'equal))))
                                  (push (cons k v) (gethash p memo))
                                  v)))))))
        (walk plan kind))))

  (defun rec-gen-spill-slots ()
    "the spill slots a variant may take: the generated guest's (*REC-GEN-SPILL-SLOTS*), else, for a glue
     that asks before its emitters are generated, the fewest of the build's guests' (0 when one has no
     spill area)"
    (or *rec-gen-spill-slots*
        (if *rec-guest-states*
            (reduce #'min (mapcar (lambda (e) (rec-spill-slots (cdr e))) *rec-guest-states*))
            0)))

  (defun spill-pool-reads (writes kinds)
    "((value . reads) ...): each static 128-bit value WRITES' plans read and how many times, every
     subplan computed once (WALK-SHARED), in the order they are first read"
    (let ((out nil))
      (isel::walk-shared
       writes (lambda (target) (cdr (assoc target kinds :test #'equal)))
       (lambda (p kind first args)
         (declare (ignore first args))
         (let ((v (cond ((mem-leaf-p p) (second (second p)))
                        ((and (eq (car p) :leaf) (pool-leaf-p p kind)) (pool-leaf-value p))
                        (t '%none))))
           (unless (eq v '%none)
             (let ((e (assoc v out :test #'equal)))
               (if e (incf (cdr e)) (push (cons v 1) out)))))
         nil)
       nil nil)
      (reverse out)))

  (defun spill-key-p (key roots)
    "is the value KEY (kind . subplan) one the spill keeps in the spill area when it is read again: a
     general or XMM register's, not a leaf's (read again where it lives), nor a write's result (held for
     the commits)?"
    (and (member (kind-class (car key)) '(:i64 :v128)) (not (eq (car (cdr key)) :leaf))
         (not (member key roots :test #'equal))))

  (defun spill-operand-p (child kind roots first)
    "under the spill's second level, is form operand CHILD, a value of KIND (FIRST nil when it is a
     subplan read again), one stored as soon as it is computed and loaded back for its form, when it is
     not the form's last operand computed? A general or XMM register's value, computed here: not a leaf,
     a pool operand, a value read again (loaded where it is read) or a write's result (held)"
    (and (member (kind-class kind) '(:i64 :v128)) first (not (eq first :static))
         (not (member (car child) '(:leaf :call :static)))
         (not (member (cons kind child) roots :test #'equal))))

  (defun spill-temps (writes kinds roots class level)
    "-> the most scratch registers of CLASS the emitter holds at once for WRITES' plans under the spill
     at LEVEL, and the most spill slots its operands (level 2) take at once. Level 1: every subplan they
     read again (SPILL-KEY-P) is computed once, stored by its first reader and loaded into a register of
     its own for each other; every other value as SHARED-TEMPS holds it. Level 2 also stores each form's
     operands but its last one computed as soon as each is computed (SPILL-OPERAND-P), outside the static
     choices, and loads them back for the form"
    (let* ((ids (isel::plan-id-table (mapcar #'cdr writes)))
           (rootk (make-hash-table :test 'equal))
           (live 0) (peak 0) (depth 0) (deepest 0)
           (frames nil))            ; per form being computed: (static-level operands done spilled slots)
      (flet ((kkey (k p) (cons k (gethash p ids))))
        (dolist (r roots) (setf (gethash (kkey (car r) (cdr r)) rootk) t))
        (labels ((take (n) (incf live n) (setq peak (max peak live)))
                 (computed (p kind first r)
                   "operand P of the form on top, its value computed (R registers of CLASS): stored now,
                    under the second level, when another operand of the form comes after it"
                   (let ((f (first frames)))
                     (when (and f (= (first f) isel::*walk-static*))
                       (incf (third f))
                       (when (and (= level 2) (= isel::*walk-static* 0) (< (third f) (second f))
                                  (spill-operand-p p kind roots first))
                         (incf (fifth f) (kind-slots kind))
                         (setq depth (+ depth (kind-slots kind)) deepest (max deepest depth))
                         (when (eq (kind-class kind) class)
                           (decf live r)
                           (incf (fourth f) r))))))
                 (value (p kind first args)
                   (let ((kk (kkey kind p)))
                     (cond ((eq first :static) (if (eq (kind-class kind) class) (min (or (first args) 1) (or (second args) 1)) 0))
                           ((not (eq (kind-class kind) class))
                            (unless (or (member (car p) '(:leaf :call)) (null first))
                              (let ((vb (if (eq class :v128) (form-vec-temps p) 0)))
                                (take vb)
                                (decf live (+ vb (reduce #'+ (remove nil args))))))
                            0)
                           ((mem-leaf-p p) 0)
                           ;; read again: a write's result is still in its register; a leaf is read again
                           ;; where it lives, a subplan from the spill area, each into a register of its own
                           ((null first) (if (and (gethash kk rootk) (not (eq (car p) :leaf))) 0 (progn (take 1) 1)))
                           ((eq (car p) :leaf) (take 1) (if (gethash kk rootk) 0 1))
                           (t (let ((extra (+ (if (and (eq class :i64) (consp (second p))
                                                       (member (car (second p)) '(:cfout :ofout :cfout1 :ofout1 :cf)))
                                                  1 0)
                                              (if (eq class :v128) (non-evex-vec-bounce-count p) 0))))
                                (take (+ 1 extra))
                                (decf live (+ extra (reduce #'+ (remove nil args))))
                                (if (gethash kk rootk) 0 1)))))))
          (isel::walk-shared
           writes (lambda (target) (cdr (assoc target kinds :test #'equal)))
           (lambda (p kind first args)
             ;; a form's own frame: its stored operands loaded back before it runs
             (when (and first (not (eq first :static)) (not (member (car p) '(:leaf :call))))
               (let ((f (pop frames)))
                 (take (fourth f))
                 (decf depth (fifth f))))
             (let ((r (value p kind first args)))
               (computed p kind first r)
               r))
           nil
           (lambda (p kind)
             (declare (ignore kind))
             (push (list isel::*walk-static* (length (cddddr p)) 0 0 0) frames)))
          (values peak deepest)))))

  (defun spill-order (writes kinds uses roots)
    "WRITES' repeated subplans the spill may keep in the spill area (SPILL-KEY-P), (kind . subplan), in the
     order they are first computed"
    (let* ((ids (or *shared-temps-ids* (isel::plan-id-table (mapcar #'cdr writes))))
           (isel::*walk-shared-ids* ids)
           (use-by-kk (make-hash-table :test 'eql))
           (root-kks (make-hash-table :test 'eql))
           (seen-kk (make-hash-table :test 'eql))
           (order nil))
      (dolist (e uses)
        (let ((id (gethash (cdar e) ids)))
          (when id (setf (gethash (plan-kkey (caar e) id) use-by-kk) e))))
      (dolist (r roots)
        (let ((id (gethash (cdr r) ids)))
          (when id (setf (gethash (plan-kkey (car r) id) root-kks) t))))
      (isel::walk-shared writes (make-kind-of kinds)
                         (lambda (p kind first args)
                           (declare (ignore args))
                           (when (and first (not (eq first :static))
                                      (member (kind-class kind) '(:i64 :v128)) (not (eq (car p) :leaf)))
                             (let* ((kk (plan-kkey kind (gethash p ids)))
                                    (e (gethash kk use-by-kk)))
                               (when (and e (> (cdr e) 1) (not (gethash kk root-kks)) (not (gethash kk seen-kk)))
                                 (setf (gethash kk seen-kk) t)
                                 (push (car e) order))))
                           nil)
                         nil nil)
      (nreverse order)))

  (defun spill-needs (writes kinds uses keys)
    "(general XMM): the scratch registers WRITES' shared plans hold at once with KEYS kept in the spill
     area, each read again as a value of its own (SHARED-TEMPS)"
    (let* ((ids (or *shared-temps-ids* (isel::plan-id-table (mapcar #'cdr writes))))
           (*shared-temps-ids* ids)
           (isel::*walk-shared-ids* ids)
           (u (if (null keys) uses
                  (let ((ks (make-hash-table :test 'eql)))
                    (dolist (k keys) (setf (gethash (plan-kkey (car k) (gethash (cdr k) ids)) ks) t))
                    (mapcar (lambda (e)
                              (if (gethash (plan-kkey (caar e) (gethash (cdar e) ids)) ks) (cons (car e) 1) e))
                            uses)))))
      (list (shared-temps writes kinds u :i64) (shared-temps writes kinds u :v128))))

  (defun spill-select (writes kinds uses roots &optional (ncap +rec-nscratch+) (vcap +rec-nvscratch+) order all)
    "-> the fewest of WRITES' repeated subplans (SPILL-ORDER), the ones computed first first, that kept in
     the spill area let the rest of their shared plans fit the scratch registers (NCAP general, VCAP
     XMM), and what the plans then hold, general and XMM (SPILL-NEEDS), and t; nil, what they hold with
     all of them kept there, and nil when even that does not fit"
    (let* ((ids (or *shared-temps-ids* (isel::plan-id-table (mapcar #'cdr writes))))
           (*shared-temps-ids* ids)
           (isel::*walk-shared-ids* ids)
           (order (or order (spill-order writes kinds uses roots))))
      (labels ((needs (k) (spill-needs writes kinds uses (subseq order 0 k)))
               (fits (n) (and (<= (first n) ncap) (<= (second n) vcap))))
        (let ((all (or all (needs (length order)))))
          (if (not (fits all))
              (values nil (first all) (second all) nil)
              ;; the fewest that fit: a search over how many, from the first computed
              (let ((lo 0) (hi (length order)) (best all))
                (loop while (< lo hi)
                      do (let* ((mid (floor (+ lo hi) 2)) (n (needs mid)))
                           (if (fits n) (setq hi mid best n) (setq lo (1+ mid)))))
                (values (subseq order 0 hi) (first best) (second best) t)))))))

  (defun spill-applies-p (writes)
    "may WRITES' plans take the spill: the guest's state has a spill area, the host is x86-64, no write is
     a call's or a trap's, and no plan has a result in an implicit register or a division?"
    (and (> (rec-gen-spill-slots) 0) (eq (rec-host-key) :x86-64)
         (notany (lambda (w) (member (caar w) '(:call :call-arg :trap))) writes)
         (notany (lambda (w) (> (plan-count (cdr w) (lambda (p kind)
                                                      (declare (ignore kind))
                                                      (and (eq (car p) :op) (implicit-result-p (second p)))))
                                0))
                 writes)))

  (defun spill-kinds (writes)
    "((target . kind) ...) of WRITES"
    (mapcar (lambda (w) (cons (car w) (plan-kind (car w) (cdr w)))) writes))

  (defun spill-uses (writes kinds)
    "PATH-USES of WRITES, their KINDS"
    (path-uses writes (lambda (target) (cdr (assoc target kinds :test #'equal)))))

  (defun spill-roots (writes kinds)
    "the values of WRITES' results, (kind . plan)"
    (mapcar (lambda (w) (cons (cdr (assoc (car w) kinds :test #'equal)) (cdr w))) writes))

  (defun spill-trace-u (writes kinds u class)
    (let ((*shared-temps-trace* (list nil)))
      (shared-temps writes kinds u class)
      (coerce (reverse (car *shared-temps-trace*)) 'vector)))

  (defun spill-trace (writes kinds uses keys class)
    "the counts of CLASS registers WRITES' plans hold at each node, KEYS kept in the spill area: a vector"
    (spill-trace-u writes kinds
                   (mapcar (lambda (e) (if (member (car e) keys :test #'equal) (cons (car e) 1) e)) uses)
                   class))

  (defun spill-value-name (i) (intern (format nil "K~D" i) :keyword))

  (defun spill-key-file (key) (if (eq (kind-class (car key)) :v128) :v128 :i64))

  (defun spill-reduce-sparse (order names b spans spikes class &optional cap)
    "Single-pass sparse equivalent of SPILL-REDUCE-CLASS from SPANS/SPIKES.
     When CAP is non-nil, skips trivially satisfied steps (b + pos <= cap) and returns
     (values nil t) immediately if any step is unsatisfiable (b - neg > cap)."
    (let* ((len (length b))
           (nkeys (length order))
           (files (coerce (mapcar #'spill-key-file order) 'vector))
           (names-v (coerce names 'vector))
           (span-at (make-array (1+ len) :initial-element nil))
           (spike-at (make-array len :initial-element nil)))
      (dotimes (idx nkeys)
        (when (eq (svref files idx) class)
          (dolist (ev (svref spans idx))
            (let ((s (car ev)))
              (when (< s len) (push (cons idx (cdr ev)) (svref span-at s)))))
          (dolist (ev (svref spikes idx))
            (let ((s (car ev)))
              (when (< s len) (push (cons idx (cdr ev)) (svref spike-at s)))))))
      (let ((cur (make-array nkeys :initial-element 0))
            (active-ht (make-hash-table :test 'eql))
            (cur-pos 0) (cur-neg 0)
            (by-terms (make-hash-table :test 'equal))
            (torder nil) (dirty t) (cur-entry nil))
        (flet ((record-state (bi overrides)
                 (let ((ts nil) (iw nil) (pos 0) (neg 0) (mask 0) (cnt 0) (pos-only t) (all-one t)
                       (idxs nil))
                   (maphash (lambda (k v) (declare (ignore v)) (push k idxs)) active-ht)
                   (dolist (ov overrides)
                     (unless (gethash (car ov) active-ht) (push (car ov) idxs)))
                   (setq idxs (sort idxs #'<))
                   (dolist (idx idxs)
                     (let* ((ov (assoc idx overrides :test #'eql))
                            (w (if ov (cdr ov) (svref cur idx))))
                       (unless (= w 0)
                         (push (list* (svref names-v idx) (svref files idx) w) ts)
                         (push (cons idx w) iw)
                         (setq mask (logior mask (ash 1 idx)) cnt (1+ cnt))
                         (if (> w 0)
                             (progn (incf pos w) (when (/= w 1) (setq all-one nil)))
                             (progn (incf neg (- w)) (setq pos-only nil all-one nil))))))
                   (setq ts (nreverse ts) iw (nreverse iw))
                   (let ((old (gethash ts by-terms)))
                     (cond ((null old)
                            (let ((entry (vector bi ts iw mask cnt pos-only all-one pos neg)))
                              (setf (gethash ts by-terms) entry)
                              (push entry torder)
                              entry))
                           (t
                            (when (> bi (svref old 0)) (setf (svref old 0) bi))
                            old))))))
          (dotimes (i len)
            (let ((sevs (svref span-at i)))
              (when sevs
                (dolist (ev (nreverse sevs))
                  (let* ((idx (car ev)) (old (svref cur idx)) (nv (cdr ev)))
                    (when (> old 0) (decf cur-pos old))
                    (when (< old 0) (incf cur-neg old))
                    (when (> nv 0) (incf cur-pos nv))
                    (when (< nv 0) (decf cur-neg nv))
                    (setf (svref cur idx) nv)
                    (if (= nv 0) (remhash idx active-ht) (setf (gethash idx active-ht) nv))))
                (setq dirty t cur-entry nil)))
            (let* ((bi (svref b i))
                   (spks (svref spike-at i))
                   (ep cur-pos) (en cur-neg))
              (when spks
                (dolist (ov spks)
                  (let ((old (svref cur (car ov))) (nv (cdr ov)))
                    (when (> old 0) (decf ep old))
                    (when (< old 0) (incf en old))
                    (when (> nv 0) (incf ep nv))
                    (when (< nv 0) (decf en nv)))))
              (when (and cap (> (- bi en) cap))
                (return-from spill-reduce-sparse (values nil t)))
              (unless (and cap (<= (+ bi ep) cap))
                (cond (spks (record-state bi spks))
                      (dirty (setq cur-entry (record-state bi nil) dirty nil))
                      ((> bi (svref cur-entry 0)) (setf (svref cur-entry 0) bi)))))))
        ;; drop all-positive constraints dominated by another all-positive constraint with superset terms and >= max-b
        (let ((raw (nreverse torder)) (out nil))
          (values
           (dolist (pt raw (nreverse out))
             (let ((bi-a (svref pt 0)) (iw-a (svref pt 2)) (mask-a (svref pt 3))
                   (cnt-a (svref pt 4)) (pos-a (svref pt 5)) (one-a (svref pt 6)))
               (unless (and pos-a
                            (dolist (other raw nil)
                              (when (and (not (eq pt other)) (svref other 5)
                                         (>= (svref other 0) bi-a)
                                         (>= (svref other 4) cnt-a)
                                         (= (logand mask-a (svref other 3)) mask-a)
                                         (or one-a
                                             (let ((lb (svref other 2)))
                                               (loop for e in iw-a
                                                     for idx = (car e) for w = (cdr e)
                                                     do (loop while (and lb (< (caar lb) idx)) do (pop lb))
                                                     always (and lb (= (caar lb) idx) (>= (cdar lb) w))))))
                                (return t))))
                 (push (list bi-a (svref pt 1) (svref pt 7) (svref pt 8)) out))))
           nil)))))

  (defun spill-problem (writes kinds uses roots &key ncap vcap (want-delta (null ncap)))
    "-> (:order keys :names names :base ((class . counts) ...) :delta ((class . (counts-of-each-key ...)) ...)
      :reduced ((class . ((max-b terms pos neg) ...)) ...)), or nil when unsatisfiable under NCAP/VCAP.
     Computes the baseline trace and every key's delta in a single O(T) walk-shared pass per class."
    (let* ((ids (or *shared-temps-ids* (isel::plan-id-table (mapcar #'cdr writes))))
           (*shared-temps-ids* ids)
           (isel::*walk-shared-ids* ids)
           (kind-of (make-kind-of kinds))
           (order (spill-order writes kinds uses roots))
           (names (loop for i below (length order) collect (spill-value-name i)))
           (nkeys (length order))
           (order-kks (let ((h (make-hash-table :test 'eql)))
                        (dolist (k order h) (setf (gethash (plan-kkey (car k) (gethash (cdr k) ids)) h) t))))
           (use-by-kk (let ((h (make-hash-table :test 'eql)))
                        (dolist (e uses h) (setf (gethash (plan-kkey (caar e) (gethash (cdar e) ids)) h) (cdr e)))))
           (base nil) (delta nil) (reduced nil))
      (dolist (class '(:i64 :v128)
                     (list :order order :names names :base (nreverse base)
                           :delta (nreverse delta) :reduced (nreverse reduced)))
        (let* ((cap (if (eq class :i64) ncap vcap))
               (key-idx (make-hash-table :test 'eql))
               (left (make-hash-table :test 'eql))
               (kept (make-hash-table :test 'eql))
               (base-left (make-hash-table :test 'eql))
               (base-shared (make-hash-table :test 'eql))
               (base-kept (make-hash-table :test 'eql)))
          (dolist (e uses)
            (let ((kk (plan-kkey (caar e) (gethash (cdar e) ids)))
                  (n (cdr e)))
              (if (gethash kk order-kks)
                  (setf (gethash kk base-left) 1)
                  (progn
                    (setf (gethash kk base-left) n)
                    (when (> n 1) (setf (gethash kk base-shared) t))))))
          (loop for k in order for idx from 0
                when (eq (spill-key-file k) class)
                  do (let ((kk (plan-kkey (car k) (gethash (cdr k) ids))))
                       (setf (gethash kk key-idx) idx
                             (gethash kk left) (gethash kk use-by-kk 1))))
          (dolist (w writes)
            (let ((kk (plan-kkey (funcall kind-of (car w)) (gethash (cdr w) ids))))
              (setf (gethash kk kept) t (gethash kk base-kept) t)))
          (let* ((live 0) (most 0) (frames nil) (step 0)
                 (b-rev nil)
                 (dlive (make-array nkeys :initial-element 0))
                 (spans (make-array nkeys :initial-element nil))
                 (spikes (make-array nkeys :initial-element nil)))
            (labels ((take (n) (incf live n) (setq most (max most live)))
                     (record-span (kidx at nv)
                       (let ((prev (svref spans kidx)))
                         (if (and prev (= (caar prev) at))
                             (setf (cdr (car prev)) nv)
                             (push (cons at nv) (svref spans kidx)))))
                     (last-p-in (kk lht kht &optional delta-idx)
                       (let ((rem (1- (gethash kk lht 0))))
                         (setf (gethash kk lht) rem)
                         (when (> isel::*walk-static* 0)
                           (setf (gethash kk kht) t))
                         (let ((outer (and (= rem 0) (not (gethash kk kht))
                                           ;; an enclosing form still needs KK from an earlier operand:
                                           ;; defer freeing KK until that outermost enclosing form finishes
                                           (find-if (lambda (f) (member kk (first f) :test #'eql)) frames :from-end t))))
                           (when outer
                             (if delta-idx
                                 (push delta-idx (third outer))
                                 (incf (second outer))))
                           (prog1 (and (= rem 0) (not (gethash kk kht)) (null outer))
                             (when frames (push kk (first (first frames))))))))
                     (merge-drets (args)
                       (let ((acc nil))
                         (dolist (a args acc)
                           (when (consp a)
                             (dolist (dr (cdr a))
                               (let ((hit (assoc (car dr) acc :test #'eql)))
                                 (if hit (incf (cdr hit) (cdr dr)) (push (cons (car dr) (cdr dr)) acc)))))))))
              (isel::walk-shared
               writes kind-of
               (lambda (p kind first args)
                 (let* ((kk (plan-kkey kind (gethash p ids)))
                        (cur-step step)
                        (popped (and first (not (eq first :static)) (not (eq (car p) :leaf)) (pop frames)))
                        (deferred-base (if popped (second popped) 0))
                        (deferred-deltas (and popped (third popped))))
                   (setq most live)
                   (let ((ret-uall 0) (drets nil))
                     (cond
                       ((eq first :static)
                        (if (eq kind class)
                            (let* ((a1 (first args)) (a2 (second args))
                                   (u1 (if (consp a1) (car a1) 1))
                                   (u2 (if (consp a2) (car a2) 1))
                                   (d1 (and (consp a1) (cdr a1)))
                                   (d2 (and (consp a2) (cdr a2))))
                              (setq ret-uall (min u1 u2))
                              (let ((seen-idx nil))
                                (dolist (e d1) (pushnew (car e) seen-idx :test #'eql))
                                (dolist (e d2) (pushnew (car e) seen-idx :test #'eql))
                                (dolist (idx seen-idx)
                                  (let* ((k1 (+ u1 (or (cdr (assoc idx d1 :test #'eql)) 0)))
                                         (k2 (+ u2 (or (cdr (assoc idx d2 :test #'eql)) 0)))
                                         (dk (- (min k1 k2) ret-uall)))
                                    (unless (= dk 0) (push (cons idx dk) drets))))))
                            (setq ret-uall 0)))
                       ((not (eq kind class))
                        (unless (or (eq (car p) :leaf) (null first))
                          (let ((vbounce (if (eq class :v128) (form-vec-temps p) 0))
                                (sum-u 0) (md (merge-drets args)))
                            (dolist (a args) (when (consp a) (incf sum-u (car a))))
                            (take vbounce)
                            (decf live (+ vbounce sum-u))
                            (dolist (e md)
                              (let* ((idx (car e)) (old (svref dlive idx)) (nv (- old (cdr e))))
                                (unless (= nv old)
                                  (setf (svref dlive idx) nv)
                                  (record-span idx (1+ cur-step) nv))))))
                        (setq ret-uall 0))
                       ((mem-leaf-p p)
                        (setq ret-uall 0))
                       ((and (null first) (gethash kk base-shared))
                        (setq ret-uall (if (last-p-in kk base-left base-kept) 1 0)))
                       ((eq (car p) :leaf)
                        (let ((idx (gethash kk key-idx)))
                          (take 1)
                          (setq ret-uall (if (gethash kk base-shared) (if (last-p-in kk base-left base-kept) 1 0) 1))
                          (when idx
                            (if (null first)
                                (let* ((old (svref dlive idx)) (nv (- old 1)))
                                  (push (cons cur-step (- old 1)) (svref spikes idx))
                                  (setf (svref dlive idx) nv)
                                  (record-span idx (1+ cur-step) nv)
                                  (let ((rk (if (last-p-in kk left kept idx) 1 0)))
                                    (unless (= rk 1) (push (cons idx (- rk 1)) drets))))
                                (let ((rk (if (last-p-in kk left kept idx) 1 0)))
                                  (unless (= rk 1) (push (cons idx (- rk 1)) drets)))))))
                       (t
                        (let* ((idx (gethash kk key-idx))
                               (extra (+ (if (and (eq class :i64) (consp (second p))
                                                  (member (car (second p)) '(:cfout :ofout :cfout1 :ofout1 :cf)))
                                             1 0)
                                         (if (eq class :v128) (non-evex-vec-bounce-count p) 0)))
                               (sum-u 0) (md (merge-drets args)))
                          (dolist (a args) (when (consp a) (incf sum-u (car a))))
                          (take (+ 1 extra))
                          (decf live (+ extra sum-u))
                          (setq ret-uall (if (gethash kk base-shared) (if (last-p-in kk base-left base-kept) 1 0) 1))
                          (let ((next-deltas nil))
                            (dolist (e md) (push (cons (car e) (- (cdr e))) next-deltas))
                            (when idx
                              (if (null first)
                                  (progn
                                    (push (cons cur-step (- (svref dlive idx) (+ 1 extra))) (svref spikes idx))
                                    (let ((hit (assoc idx next-deltas :test #'eql)))
                                      (if hit (decf (cdr hit) 1) (push (cons idx -1) next-deltas)))
                                    (let ((rk (if (last-p-in kk left kept idx) 1 0)))
                                      (unless (= rk 1) (push (cons idx (- rk 1)) drets))))
                                  (let ((rk (if (last-p-in kk left kept idx) 1 0)))
                                    (unless (= rk 1) (push (cons idx (- rk 1)) drets)))))
                            (dolist (nd next-deltas)
                              (let* ((kidx (car nd)) (old (svref dlive kidx)) (nv (+ old (cdr nd))))
                                (unless (= nv old)
                                  (setf (svref dlive kidx) nv)
                                  (record-span kidx (1+ cur-step) nv))))))))
                     (push most b-rev)
                     (when (> deferred-base 0) (decf live deferred-base))
                     (dolist (kidx deferred-deltas)
                       (let ((nv (1- (svref dlive kidx))))
                         (setf (svref dlive kidx) nv)
                         (record-span kidx (1+ cur-step) nv)))
                     (incf step)
                     (cons ret-uall drets))))
               nil
               (lambda (p kind) (declare (ignore p kind)) (push (list nil 0 nil) frames))))
            (let* ((b (coerce (nreverse b-rev) 'vector))
                   (len (length b)))
              (dotimes (i nkeys) (setf (svref spans i) (nreverse (svref spans i))))
              (multiple-value-bind (red unsat) (spill-reduce-sparse order names b spans spikes class cap)
                (when unsat (return-from spill-problem nil))
                (push (cons class b) base)
                (when want-delta
                  (let* ((zero (make-array len :initial-element 0))
                         (ds (make-list nkeys :initial-element zero))
                         (tail ds) (idx 0))
                    (dolist (k order)
                      (when (eq (spill-key-file k) class)
                        (let ((d (make-array len :initial-element 0)) (cur 0) (pos 0))
                          (dolist (ev (svref spans idx))
                            (let ((s (min len (car ev))))
                              (when (/= cur 0) (loop for i from pos below s do (setf (svref d i) cur)))
                              (setq pos s cur (cdr ev))))
                          (when (/= cur 0) (loop for i from pos below len do (setf (svref d i) cur)))
                          (dolist (ev (svref spikes idx)) (setf (svref d (car ev)) (cdr ev)))
                          (setf (car tail) d)))
                      (setq tail (cdr tail) idx (1+ idx)))
                    (push (cons class ds) delta)))
                (push (cons class red) reduced))))))))

  (defun spill-solve-points (order names points ncap vcap ordered prices)
    "solve one set of active POINTS on ORDER/NAMES via SOLVE-PLACEMENT-SAT"
    (when (null points) (return-from spill-solve-points (values nil t)))
    ;; restrict to keys referenced by active points (folding skipped prefix prices when ORDERED)
    (let ((used (make-hash-table :test 'eq))
          (ak nil) (an nil) (ap nil) (aidx nil) (acc 0))
      (dolist (pt points)
        (dolist (e (getf pt :terms)) (setf (gethash (car e) used) t)))
      (loop for k in order for nm in names for i from 0
            for p = (if prices (nth i prices) 1)
            do (if (gethash nm used)
                   (progn (push k ak) (push nm an) (push (if ordered (+ acc p) p) ap) (push i aidx)
                          (setq acc 0))
                   (when ordered (incf acc p))))
      (setq ak (nreverse ak) an (nreverse an) ap (nreverse ap) aidx (nreverse aidx))
      (let* ((regs (lambda (n) (loop for i below (max 1 n) collect (spill-value-name i))))
             (model (isel:make-host-file-model
                     :name :spill
                     :files (list (isel:make-regfile-spec :name :i64 :width 64 :regs (funcall regs ncap) :roles '((:i64 . 0)))
                                  (isel:make-regfile-spec :name :v128 :width 128 :regs (funcall regs vcap) :roles '((:v128 . 0))))
                     :spill-cost 1))
             (profiles (loop for k in ak for nm in an for p in ap
                             collect (isel:make-guest-reg-profile :name nm :width (if (eq (spill-key-file k) :v128) 128 64)
                                                                  :uses (list (cons (spill-key-file k) p)))))
             (r (isel:solve-placement-sat model profiles :points (nreverse points) :order (and ordered an))))
        (if r
            (if ordered
                (let ((last nil))
                  (loop for nm in an for idx in aidx
                        when (eq (getf (find nm (getf r :assignments) :key (lambda (a) (getf a :name))) :file) :spill)
                          do (setq last idx))
                  (values (if last (subseq order 0 (1+ last)) nil) t))
                (values (loop for k in ak for nm in an
                              when (eq (getf (find nm (getf r :assignments) :key (lambda (a) (getf a :name))) :file) :spill)
                                collect k)
                        t))
            (values nil nil)))))

  (defun spill-solve (problem ncap vcap &key (ordered t) prices)
    "-> PROBLEM's keys SOLVE-PLACEMENT-SAT keeps in the spill area with NCAP general and VCAP XMM scratch
     registers, and t; nil and nil when none fits. ORDERED: SPILL-SELECT's order as ordering constraints (a
     key is kept there only when the one computed before it is). PRICES, one for each key in that order: the
     cost of keeping it there; else each costs 1. Of two sets of one price, the solver's answer is the same
     each time (satcore's steps are deterministic)"
    (let* ((order (getf problem :order))
           (names (getf problem :names))
           (class-pts nil))
      (dolist (class '(:i64 :v128))
        (let ((cap (if (eq class :i64) ncap vcap))
              (pts nil))
          (dolist (entry (cdr (assoc class (getf problem :reduced))))
            (let* ((c (- cap (first entry)))
                   (ts (second entry))
                   (pos (third entry))
                   (neg (fourth entry)))
              (cond ((<= pos c) nil)
                    ((< (+ c neg) 0) (return-from spill-solve (values nil nil)))
                    (t (push (list :cap c :terms ts) pts)))))
          (push (cons class pts) class-pts)))
      (if ordered
          (let ((all-pts (append (cdr (assoc :v128 class-pts)) (cdr (assoc :i64 class-pts)))))
            (spill-solve-points order names all-pts ncap vcap t prices))
          ;; unordered: :i64 and :v128 constraints share no keys, so solve each class independently
          ;; (keeping each class's own price GCD intact and avoiding cross-class adder coupling)
          (multiple-value-bind (ki oki)
              (spill-solve-points order names (cdr (assoc :i64 class-pts)) ncap vcap nil prices)
            (if (not oki)
                (values nil nil)
                (multiple-value-bind (kv okv)
                    (spill-solve-points order names (cdr (assoc :v128 class-pts)) ncap vcap nil prices)
                  (if (not okv)
                      (values nil nil)
                      (let ((chosen (append ki kv)))
                        (values (loop for k in order when (member k chosen :test #'eq) collect k) t)))))))))

  ;; ---- tied copies: a placement cost --------------------------------------------------------------
  ;;
  ;; A form that writes its result over one of its operands (the host's tie: A64's :tied tiles, MLA, BSL,
  ;; FMLA, INS; an x86 form whose destination is also an input, ADD r, r/m or a legacy SSE form) destroys
  ;; that operand's value. When the value lives on after the form, the emitter first copies it
  ;; (REC-DEST, REC-VDEST: the tied input RWIN copied into the result's register). Whether that happens
  ;; is not the tile's: it is where the value lives. A value held in a register past the form costs the
  ;; copy; a value read from memory (a key kept in the spill area, a guest register not in an alias) is
  ;; loaded into a register of its own, which the form may write. So the copy is a price of the value's
  ;; home, and the placement (SPILL-SOLVE) has it, from the host's tie facts (TIED-OPERAND) and its cost
  ;; model (COPY-UNITS), on every host.

  (defvar *tied-operand-memo* (make-hash-table :test 'equal) "a form's operation -> TIED-OPERAND of it")

  (defun plan-tied-operand (p)
    "TIED-OPERAND of form P, once for each operation"
    (multiple-value-bind (v hit) (gethash (second p) *tied-operand-memo*)
      (if hit v (setf (gethash (second p) *tied-operand-memo*) (tied-operand p)))))

  (defun plan-tied-reads (writes kinds)
    "each read of a register value (general or vector) by a form of WRITES' plans, in the order the forms
     are computed: ((key . tied) ...), KEY the value (kind . subplan), TIED true when the form writes its
     result over that operand (TIED-OPERAND) and is not a write's result. A write's result goes to its
     target: into the target's alias, where the copy is made (REC-DEST's WANT), or else from a temporary,
     which the commit moves into an alias; so a copy there is not one that a home in memory saves, and it is
     not counted. A value under a static choice is read in each branch"
    (let* ((out nil) (roots (mapcar #'cdr writes))
           (isel::*walk-shared-ids* (or *shared-temps-ids* isel::*walk-shared-ids*
                                        (isel::plan-id-table (mapcar #'cdr writes)))))
      (isel::walk-shared
       writes (make-kind-of kinds)
       (lambda (p kind first args)
         (declare (ignore kind args))
         (when (and first (not (eq first :static)) (eq (car p) :op))
           (let ((ti (and (not (member p roots :test #'eq)) (plan-tied-operand p))))
             (loop for c in (cddddr p) for k in (fourth p) for i from 0
                   when (member k '(:i64 :v128))
                     do (push (cons (cons k c) (eql i ti)) out))))
         nil)
       nil nil)
      (nreverse out)))

  (defun spill-tied-copies (writes kinds keys)
    "for each of KEYS, the copies its tied reads cost when it is held in a register: each read by a form that
     writes over it, but its last read (its register is free then, and the form takes it)"
    (let* ((ids (or *shared-temps-ids* (isel::plan-id-table (mapcar #'cdr writes))))
           (*shared-temps-ids* ids)
           (isel::*walk-shared-ids* ids)
           (reads (plan-tied-reads writes kinds))
           (tot (make-hash-table :test 'eql))
           (last-tied (make-hash-table :test 'eql)))
      (dolist (r reads)
        (let* ((id (gethash (cdar r) ids))
               (kk (and id (plan-kkey (caar r) id))))
          (when kk
            (when (cdr r) (incf (gethash kk tot 0)))
            (setf (gethash kk last-tied) (and (cdr r) t)))))
      (mapcar (lambda (k)
                (let* ((id (gethash (cdr k) ids))
                       (kk (and id (plan-kkey (car k) id))))
                  (if kk (- (gethash kk tot 0) (if (gethash kk last-tied) 1 0)) 0)))
              keys)))

  (defun spill-key-cost (key uses copies &optional count)
    "the price of KEY kept in the spill area over its price held in a register: its store and loads
     (SPILL-KEY-PRICE) less the COPIES of it that tied forms take in a register (COPY-UNITS each), which the
     spill area does not need (each read loads a register of its own); at least 1"
    (max 1 (- (spill-key-price (car key) (or count (cdr (assoc key uses :test #'equal))))
              (* copies (copy-units (car key))))))

  (defun spill-choose (writes kinds uses roots &optional (ncap +rec-nscratch+) (vcap +rec-nvscratch+) problem prices none all)
    "the repeated subplans of WRITES (SPILL-ORDER) kept in the spill area so that the rest fit NCAP general and
     VCAP XMM scratch registers, at the least price (SPILL-KEY-COST: a store and a load for each read again,
     less the tied copies a register would cost), any set of them: the exact placement (SPILL-SOLVE) -> the
     keys, the needs (general XMM), and t; else
     SPILL-SELECT's answer (no problem, as when the nodes walked differ with the keys held; no set fits; or
     the counts do not confirm the solver's set). With none kept there fitting, no problem is built"
    (let* ((ids (or *shared-temps-ids* (isel::plan-id-table (mapcar #'cdr writes))))
           (*shared-temps-ids* ids)
           (isel::*walk-shared-ids* ids)
           (order (if problem (getf problem :order) (spill-order writes kinds uses roots)))
           (none (or none (spill-needs writes kinds uses nil)))
           (fits (lambda (n) (and (<= (first n) ncap) (<= (second n) vcap)))))
      (if (funcall fits none)
          (values nil (first none) (second none) t)
          (let* ((problem (or problem (spill-problem writes kinds uses roots :ncap ncap :vcap vcap)))
                 (prices (and problem
                              (or prices
                                  (let ((use-by-kk (make-hash-table :test 'eql)))
                                    (dolist (e uses)
                                      (setf (gethash (plan-kkey (caar e) (gethash (cdar e) ids)) use-by-kk) (cdr e)))
                                    (mapcar (lambda (k c)
                                              (spill-key-cost k uses c
                                                              (gethash (plan-kkey (car k) (gethash (cdr k) ids)) use-by-kk)))
                                            order (spill-tied-copies writes kinds order)))))))
            (multiple-value-bind (keys ok) (if problem
                                               (spill-solve problem ncap vcap :ordered nil :prices prices)
                                               (values nil nil))
              (let ((n (and ok (spill-needs writes kinds uses keys))))
                (if (and n (funcall fits n))
                    (values keys (first n) (second n) t)
                    (spill-select writes kinds uses roots ncap vcap order all))))))))

  (defun variant-spill-prep (writes)
    "shared invariant analysis for VARIANT-SPILL-NEED across spill levels 0, 1, and 2"
    (let* ((writes (writes-pool-operands writes))
           (kinds (spill-kinds writes))
           (uses (spill-uses writes kinds))
           (roots (spill-roots writes kinds))
           (reads (spill-pool-reads writes kinds))
           (total-reads (loop for (nil . n) in reads sum n))
           ;; Copy repeated pool constants into the spill area only when direct pool reads would
           ;; overflow an instruction's pool-fixup share; otherwise read [rip+pool] directly and
           ;; save the runtime copy prologue (rec-spill-const) and spill slots.
           (consts (when (> total-reads +rec-pool-insn-loads+)
                     (loop for (v . n) in reads when (and (> n 1) (not (wide-constant v))) collect v)))
           (loads (loop for (v . n) in reads sum (if (member v consts :test #'equal) 1 n)))
           (shared (loop for e in uses when (and (> (cdr e) 1) (spill-key-p (car e) roots)) sum (kind-slots (caar e))))
           (opbase (+ (length consts) shared))
           (ktemps (shared-temps writes kinds uses :k64)))
      (values writes kinds uses roots reads consts loads shared opbase ktemps)))

  (defun variant-spill-need-1 (level writes kinds uses roots reads consts loads shared opbase ktemps)
    (when (= level 0)
      ;; the shared plans as VARIANT-SHARE-NEED holds them, every repeated subplan in its register,
      ;; only the pool's values copied: what keeps them from fitting is the pool's reads alone
      (return-from variant-spill-need-1
        (let ((sh (and consts (variant-share-need writes))))
          (and sh
               (list :share :uses (getf (cdr sh) :uses) :defs nil :spill 0 :roots roots :consts consts
                     :next (length consts) :opbase (length consts) :opnext (length consts)
                     :temps (getf (cdr sh) :temps) :vtemps (max (getf (cdr sh) :vtemps) (if consts 1 0))
                     :ktemps ktemps
                     :values (length reads) :loads loads :slots (length consts))))))
    (when (= level 1)
      ;; only as many repeated subplans as the registers need kept in the spill area, the others
      ;; held in their registers as the shared plans hold them
      (return-from variant-spill-need-1
        (multiple-value-bind (keys temps vtemps fit) (spill-choose writes kinds uses roots)
          (let ((n (+ (length consts) (loop for k in keys sum (kind-slots (car k))))))
            (list :share :uses uses :defs nil :spill 1 :spill-keys keys :roots roots :consts consts
                  :next (length consts) :opbase n :opnext n
                  :temps temps :vtemps (max vtemps (if consts 1 0))
                  :ktemps ktemps
                  :values (length reads) :loads loads
                  ;; none of them is enough: its needs are those with all of them kept there
                  :slots (if fit n (+ (length consts) shared)))))))
    (multiple-value-bind (temps deep) (spill-temps writes kinds roots :i64 level)
      (multiple-value-bind (vtemps vdeep) (spill-temps writes kinds roots :v128 level)
        (declare (ignore vdeep))
        (list :share :uses uses :defs nil :spill level :roots roots :consts consts :next (length consts)
              :opbase opbase :opnext opbase
              :temps (+ temps (if (find :field writes :key #'caar) 1 0))
              ;; a copy of a pool value goes through an XMM register before any plan holds one
              :vtemps (max vtemps (if consts 1 0))
              :ktemps ktemps
              :values (length reads) :loads loads :slots (+ opbase deep)))))

  (defun variant-spill-need (writes &optional (level 1))
    "what WRITES' plans need kept in the guest state's spill area (vec.lisp) under the spill at LEVEL:
     every static 128-bit value they read twice or more copied there first, so the pool is read once for
     each value; at level 0 that alone, their shared plans in registers as VARIANT-SHARE-NEED holds them;
     at level 1 also the fewest subplans they read again (SPILL-CHOOSE) that let the rest fit, each stored
     by its first reader and loaded back for the others; at level 2 (SPILL-TEMPS) every subplan read again
     so, and also each form's operands but the last, stored as computed and loaded back for it. (:share :uses :defs nil :spill LEVEL :roots :consts :next :opbase :opnext :temps
     :vtemps :ktemps :values :loads :slots), as VARIANT-SHARE-NEED's with what the spill adds; nil when the
     guest's state has no spill area, the host is not x86-64, a write is a call's or a trap's, or a plan has a
     result in an implicit register or a division (they take their operands' registers, as in
     VARIANT-SHARE-NEED)"
    (when (spill-applies-p writes)
      (multiple-value-bind (pwrites kinds uses roots reads consts loads shared opbase ktemps)
          (variant-spill-prep writes)
        (variant-spill-need-1 level pwrites kinds uses roots reads consts loads shared opbase ktemps))))

  (defun spill-fits-p (sp)
    "do the needs of spill SP fit the scratch registers, an instruction's share of the pool and the
     spill area?"
    (and sp
         (<= (getf (cdr sp) :temps) +rec-nscratch+) (<= (getf (cdr sp) :vtemps) +rec-nvscratch+)
         (<= (getf (cdr sp) :ktemps) 7)
         (<= (getf (cdr sp) :values) +rec-pool-insn+) (<= (getf (cdr sp) :loads) +rec-pool-insn-loads+)
         (<= (getf (cdr sp) :slots) (rec-gen-spill-slots))))

  (defun variant-spill (writes)
    "the first level of the spill whose needs fit (SPILL-FITS-P): 0, the shared plans in their
     registers with the pool's values copied; 1, as few of the subplans read again as fit kept in the
     spill area too; 2, all of them and a form's operands too; else nil. Each level moves more to memory, and memory costs cycles: the
     least that fits is taken"
    (when (spill-applies-p writes)
      (multiple-value-bind (pwrites kinds uses roots reads consts loads shared opbase ktemps)
          (variant-spill-prep writes)
        (dolist (level '(0 1 2) nil)
          (let ((sp (variant-spill-need-1 level pwrites kinds uses roots reads consts loads shared opbase ktemps)))
            (when (spill-fits-p sp) (return sp)))))))

  (defun spill-op-count (once spill)
    "about how many host operations SPILL (VARIANT-SPILL's of writes that are ONCE operations with each value
     computed once) writes: those, a store for each value kept in the spill area and a load for each time it is
     read again; at level 2 a store and a load for an operand of each form"
    (+ once
       (case (getf (cdr spill) :spill)
         (1 (loop for k in (getf (cdr spill) :spill-keys)
                  sum (or (cdr (assoc k (getf (cdr spill) :uses) :test #'equal)) 2)))
         (2 (* 2 once))
         (t 0))))

  (defun trees-or-spill (writes &optional (tree-count (writes-op-count writes)) (once (writes-op-count writes t)))
    "-> how WRITES' plans are emitted, in the operand order bound, where their repeated subplans computed once do
     not fit the registers, and its host operations: nil, as trees (WRITES-OP-COUNT), or VARIANT-SPILL's
     (SPILL-OP-COUNT), the fewer of those that fit; :none when neither does. A tree computes a repeated subplan
     again at each reader, and where the readers repeat too it multiplies: the PPU's fcmpu is 38 operations
     shared, 897 as trees. The two counts are TREE-COUNT and ONCE, the same in every order"
    (let* ((trees (and (writes-trees-fit-p writes) tree-count))
           (spill (and (or (null trees) (> trees once)) (variant-spill writes)))
           (spilled (and spill (spill-op-count once spill))))
      (cond ((and trees (or (null spilled) (<= trees spilled))) (values nil trees))
            (spill (values spill spilled))
            (t :none))))

  (defun needs-bounds ()
    "what the map, the pool and the state give a variant, in the order of a need list (VARIANT-NEEDS)"
    (list +rec-nscratch+ +rec-nvscratch+ +rec-pool-insn+ +rec-pool-insn-loads+ (rec-gen-spill-slots)))

  (defun needs-over (needs)
    "how far need list NEEDS is past what the map, the pool and the state give, in thousandths: the sum,
     over each bound it passes, of the need over the bound; 0 when it fits"
    (loop for need in needs
          for have in (needs-bounds)
          when (> need have) sum (floor (* 1000 need) (max have 1))))

  (defun needs-before (a b)
    "is need list A nearer to fitting than B (NEEDS-OVER), then with fewer XMM scratch registers, then
     fewer general ones? Trees that hold fewer XMM but read the pool thousands of times, their subplans
     computed again at each reader, are not what keeps a variant interpreted when its shared plans are near"
    (let ((oa (needs-over a)) (ob (needs-over b)))
      (or (< oa ob)
          (and (= oa ob)
               (or (< (second a) (second b)) (and (= (second a) (second b)) (< (first a) (first b))))))))

  (defun variant-needs (variant)
    "what the variant's plans need, as the emitter would write them in the
     operand and write orders nearest to fitting (NEEDS-BEFORE):
     (general-scratch xmm-scratch pool-values pool-reads spill-slots)"
    (first (sort (loop for ws in (write-orders (third variant))
                       append (mapcar (lambda (o)
                                        (with-operand-order (o)
                                          (let ((*plan-temps-memo* (make-plan-temps-memo))
                                                (*operand-order-memo* (make-hash-table :test 'eq)))
                                            (variant-needs-1 (list* (first variant) (second variant) ws (cdddr variant))))))
                                      *operand-orders*))
                 #'needs-before)))

  (defun variant-needs-1 (variant)
    "VARIANT-NEEDS in the operand order bound: of the shared plans', the
     spill's (VARIANT-SPILL-NEED) and the trees', the nearest to fitting
     (NEEDS-BEFORE), in that order between equals; not the trees' when they
     read guest memory twice and another is there. As WRITES-FIT-P takes
     them, the trees' every read of the pool may be a value of its own"
    (let* ((writes (writes-pool-operands (third variant)))
           (reads (loop for w in writes sum (plan-count (cdr w) #'pool-leaf-p)))
           (tree (list (writes-temps writes) (writes-temps writes :v128) reads reads 0))
           (share (variant-share-need (third variant)))
           (shared (and share (list (getf (cdr share) :temps) (getf (cdr share) :vtemps)
                                    (getf (cdr share) :values) (getf (cdr share) :loads) 0)))
           (spill (let ((levels (remove nil (list (variant-spill-need (third variant) 0)
                                                  (variant-spill-need (third variant) 1)
                                                  (variant-spill-need (third variant) 2)))))
                    (first (stable-sort (mapcar (lambda (sp) (list (getf (cdr sp) :temps) (getf (cdr sp) :vtemps)
                                                                   (getf (cdr sp) :values) (getf (cdr sp) :loads)
                                                                   (getf (cdr sp) :slots)))
                                                levels)
                                        #'needs-before))))
           (others (remove nil (list shared spill))))
      (first (stable-sort (if (and others (trees-reread-p writes)) others (append others (list tree)))
                          #'needs-before))))

  (defun rec-unfit-line (insn variants)
    "nil when a variant of INSN fits the map (or isel covers none); else the
     line that says the instruction stays interpreted, with what its variant
     nearest to fitting needs beside what the map and the pool give"
    (and variants (notany (fits-on (insn-isa insn)) variants)
         (let* ((isel::*prove-isa* (insn-isa insn))
                (needs (mapcar #'variant-needs variants))
                (best (first (sort (copy-list needs) #'needs-before)))
                (over (loop for need in best
                            for have in (needs-bounds)
                            for what in '("the map's ~D general scratch registers (needs ~D)"
                                          "the map's ~D scratch XMM (needs ~D)"
                                          "an instruction's ~D pool values (needs ~D)"
                                          "an instruction's ~D pool reads (needs ~D)"
                                          "the state's ~D spill slots (needs ~D)")
                            when (> need have) collect (format nil what have need))))
           (format nil "rec ~(~A~) ~(~A~): covered by isel, no variant fits ~{~A~^ and ~}: interpreted"
                   (insn-isa insn) (insn-name insn)
                   (or over (list "the map but as trees, which would read guest memory twice"))))))

  (defun rec-say-unfit (insn variants)
    "print REC-UNFIT-LINE where the emitters are generated -> does a variant fit?"
    (let ((line (rec-unfit-line insn variants)))
      (when line (format t "~A~%" line))
      (and variants (null line))))

  (defun variant-ops (writes)
    "the host operations the emitter of WRITES' plans writes, in order (in
     WRITES-ORDER's orders): a repeated subplan's once where VARIANT-SHARE
     shares (what a test of the emitted code expects)"
    (multiple-value-bind (order ordered fits plan) (writes-order writes)
      (declare (ignore fits))
      (with-operand-order (order) (variant-ops-1 ordered plan))))

  (defun variant-ops-1 (writes &optional (plan :compute))
    "VARIANT-OPS in the operand order bound, with :WHEN emitted between its
     condition and its conditional effect (matching GEN-PLAN's REC-COND-SKIP)"
    (let ((plan (if (eq plan :compute) (writes-plan writes) plan))
          (pw (writes-pool-operands writes)))
      (if (member plan '(nil :none))
          (labels ((ops (p)
                     (cond ((null p) nil)
                           ((member (car p) '(:leaf :call)) nil)
                           ((eq (car p) :static) (append (ops (third p)) (ops (fourth p))))
                           ((and (eq (car p) :op) (eq (second p) :when))
                            (append (ops (fifth p)) (list :when) (ops (sixth p))))
                           (t (append (mapcan (lambda (o) (ops (second o))) (isel::ordered-operands p))
                                      (list (second p)))))))
            (mapcan (lambda (w) (ops (cdr w))) (isel::write-order pw)))
          (let ((kinds (mapcar (lambda (w) (cons (car w) (plan-kind (car w) (cdr w)))) pw))
                (out nil))
            (isel::walk-shared
              pw (lambda (target) (cdr (assoc target kinds :test #'equal)))
              (lambda (p kind first args)
                (declare (ignore kind))
                (cond ((and first (eq (car p) :op) (eq (second p) :when))
                       (let ((after-cond (first args)))
                         (if (eq out after-cond)
                             (push :when out)
                             (let ((tail out))
                               (loop while (and tail (not (eq (cdr tail) after-cond)))
                                     do (setq tail (cdr tail)))
                               (if tail
                                   (setf (cdr tail) (cons :when after-cond))
                                   (push :when out))))))
                      ((and first (not (eq first :static)) (not (member (car p) '(:leaf :call))))
                       (push (second p) out)))
                out))
            (nreverse out)))))

  (defun rename-vars (alist tree)
    "TREE with every symbol key in ALIST ((old . new) ...) replaced, iterating over list tails"
    (cond ((symbolp tree) (let ((p (assoc tree alist :test #'eq))) (if p (cdr p) tree)))
          ((atom tree) tree)
          (t (let ((head nil) (tail nil) (cur tree))
               (loop while (consp cur)
                     do (let ((cell (list (rename-vars alist (car cur)))))
                          (if tail (rplacd tail cell) (setq head cell))
                          (setq tail cell))
                        (setq cur (cdr cur)))
               (when cur
                 (let ((rest (rename-vars alist cur)))
                   (if tail (rplacd tail rest) (setq head rest))))
               head))))

  (defun share-ensure-index (share writes)
    "Lazily attach EQ-keyed integer ID tables onto SHARE so GEN-PLAN-CORE avoids O(2^d) EQUAL on DAG subplans."
    (when (and share (not (getf (cdr share) :uses-ht)))
      (let* ((plans (append (mapcar #'cdr writes)
                            (mapcar #'cdar (getf (cdr share) :uses))
                            (mapcar #'cdr (getf (cdr share) :spill-keys))
                            (mapcar #'cdr (getf (cdr share) :roots))))
             (ids (or (getf (cdr share) :ids) (isel::plan-id-table plans)))
             (uses-ht (make-hash-table :test 'eql))
             (spill-ht (make-hash-table :test 'eql))
             (roots-ht (make-hash-table :test 'eql))
             (defs-ht (make-hash-table :test 'eql)))
        (dolist (e (getf (cdr share) :uses))
          (let ((id (gethash (cdar e) ids)))
            (when id (setf (gethash (plan-kkey (caar e) id) uses-ht) (cdr e)))))
        (dolist (k (getf (cdr share) :spill-keys))
          (let ((id (gethash (cdr k) ids)))
            (when id (setf (gethash (plan-kkey (car k) id) spill-ht) t))))
        (dolist (r (getf (cdr share) :roots))
          (let ((id (gethash (cdr r) ids)))
            (when id (setf (gethash (plan-kkey (car r) id) roots-ht) t))))
        (setf (getf (cdr share) :ids) ids
              (getf (cdr share) :uses-ht) uses-ht
              (getf (cdr share) :spill-ht) spill-ht
              (getf (cdr share) :roots-ht) roots-ht
              (getf (cdr share) :defs-ht) defs-ht)
        ;; the pool values' copies are the first definitions, made before any plan (no path), numbered as their slots
        (when (getf (cdr share) :spill)
          (dolist (x (getf (cdr share) :consts)) (declare (ignorable x)) (share-hold share nil)))))
    share)

  ;; What holds a value for its later readers (a pin, a store to its spill slot, a pool value's copy) is written where
  ;; the value is defined, before the readers are known, and only the static choices taken when the instruction is
  ;; translated say which of them come. So each such form ends in its definition's number (:held n), each read notes
  ;; the choices that lead from the definition to it (SHARE-READ), and SHARE-SETTLE puts the form under them.

  (defun share-reader-tests (path from)
    "the tests of the static choices that lead from the definition's place FROM to PATH, a tail of which it is (a
     run-time condition and a write left out under a test add none: the reader may come), :never where one is
     decided the other way on FROM already"
    (let ((tests nil))
      (loop for x on path
            until (eq x from)
            do (destructuring-bind (p branch) (car x)
                 (when (and (eq (car p) :static) (member branch '(1 2)))
                   (let ((known (find-if (lambda (e) (and (eq (car (first e)) :static) (equal (second (first e)) (second p))))
                                         from)))
                     (cond ((null known) (pushnew (if (= branch 1) (second p) `(not ,(second p))) tests :test #'equal))
                           ((/= (second known) branch) (return-from share-reader-tests :never)))))))
      tests))

  (defun share-hold (share path)
    "the number of a new definition at PATH, for the form that holds its value and for SHARE-READ"
    (let ((n (getf (cdr share) :held 0)))
      (setf (getf (cdr share) :held) (1+ n))
      (push (list n path) (getf (cdr share) :readers))
      n))

  (defun share-read (share n path)
    "definition N is read again at PATH"
    (let* ((e (assoc n (getf (cdr share) :readers))) (tests (share-reader-tests path (second e))) (readers (cdr e)))
      (unless (or (eq tests :never) (member tests (cdr readers) :test #'equal))
        (push tests (cdr readers)))))

  (defun share-settle (share forms)
    "FORMS, a variant's, each form that holds a value (:held n) under the tests of the readers it has: left out where
     it has none, as it is where one always comes"
    (labels ((settle (fs)
               (loop for f in fs
                     for held = (and (consp f) (member (car f) '(rec-pin rec-vpin rec-kpin rec-spill-out rec-wide-spill-out progn))
                                     (member :held f))
                     append (cond (held
                                   (let ((readers (cddr (assoc (second held) (getf (cdr share) :readers))))
                                         (form (subseq f 0 (- (length f) 2))))
                                     (cond ((null readers) nil)
                                           ((member nil readers) (list form))
                                           (t `((when (or ,@(mapcar (lambda (ts) (if (cdr ts) `(and ,@ts) (car ts))) readers))
                                                  ,form))))))
                                  ((and (consp f) (member (car f) '(if unless)))
                                   (list (list* (first f) (second f) (settle (cddr f)))))
                                  ((and (consp f) (eq (car f) 'progn)) (list (cons 'progn (settle (cdr f)))))
                                  (t (list f))))))
      (settle forms)))

  (defun gen-plan-core (plan kind want share path emit-op
                        &key share-want-p (share-kinds '(:i64 :v128 :k64)) post-root)
    "host-neutral plan emitter shared by genx86, gena64, and genrv64 -> (values forms root vars).
     Manages temporary variables, shared-subplan CSE/pinning/unpinning, level-1/level-2 spilling,
     :leaf (scalar, :space, :v128, :f32/:f64), :static choices, :when conditional effects, and
     root pin retention. EMIT-OP is called as (emit-op p kind want new-var emit operands node const-slot)
     for each host-specific :op node."
    (when share (share-ensure-index share (list (cons nil plan))))
    (let* ((forms nil) (vars nil) (n 0)
           (frames nil)
           (spill (and share (getf (cdr share) :spill)))
           (s-ids (and share (getf (cdr share) :ids)))
           (s-uses (and share (getf (cdr share) :uses-ht)))
           (s-spill (and share (getf (cdr share) :spill-ht)))
           (s-roots (and share (getf (cdr share) :roots-ht)))
           (s-defs (and share (getf (cdr share) :defs-ht)))
           (last-repeat nil))
      (labels ((emit (form) (push form forms))
               (const-slot (x)
                 (let ((slot (and spill (position x (getf (cdr share) :consts) :test #'equal))))
                   ;; its copy is the definition of its slot's number (GEN-VARIANT-1)
                   (when slot (share-read share slot path))
                   slot))
               (new-var (type)
                 (let ((v (intern (format nil "V~D" (incf n)) :rec)))
                   (push (cons v type) vars)
                   v))
               (operands (p &optional fn)
                 (let* ((fn (or fn (lambda (c k) (node c k 255))))
                        (out (make-list (length (cddddr p))))
                        (order (isel::ordered-operands p))
                        (static (some (lambda (e) (member (second e) '(1 2))) path))
                        (stored nil))
                   (loop for (i c k) in order for at from 1
                         do (setq last-repeat nil)
                            (let ((v (funcall fn c k)))
                              (setf (nth i out) v)
                              (when (and (eql spill 2) (not static) v (< at (length order))
                                         (spill-operand-p c k (getf (cdr share) :roots) (not last-repeat)))
                                (let ((slot (getf (cdr share) :opnext)))
                                  (setf (getf (cdr share) :opnext) (+ slot (kind-slots k)))
                                  (push (spill-out-form slot k v) forms)
                                  (push (if (eq (kind-class k) :v128) `(rec-vtemp-free ,v 255) `(rec-temp-free ,v 255)) forms)
                                  (push (list i slot k) stored)))))
                   (dolist (e (reverse stored))
                     (destructuring-bind (i slot k) e
                       (let ((w (new-var 'u8)))
                         (push `(setq ,w ,(spill-in-form slot k)) forms)
                         (setf (nth i out) w))))
                   (dolist (e stored) (decf (getf (cdr share) :opnext) (kind-slots (third e))))
                   out))
               (leaf (x kind &optional (want 255))
                 (cond
                   ((eq kind :space)
                    (let ((v (new-var 'u64)))
                      (push `(setq ,v ,(if (integerp x) x 0)) forms)
                      v))
                   ((eq kind :v256)
                    (let ((v (new-var 'u8)) (c (new-var '(unsigned-byte 128))))
                      (push `(setq ,c (wrap 128 ,(or (wide-constant x) (error "no emitter for the 256-bit leaf ~S" x)))) forms)
                      (push `(setq ,v (rec-wide-const-in (ldb (byte 64 64) ,c) (ldb (byte 64 0) ,c))) forms)
                      v))
                   ((and (eq kind :v128) (> +rec-nvscratch+ 0))
                    (let ((v (new-var 'u8)))
                      (cond ((and (consp x) (eq (car x) :reg))
                             (push `(setq ,v (rec-vec-in ,(second x))) forms))
                            ((and (consp x) (eq (car x) :slot))
                             (push `(setq ,v (rec-vslot-in (rec-state-off ,(second x)))) forms))
                            ((word0-slot-leaf-p x)
                             (let ((s (second (second x))))
                               (push `(setq ,v (rec-vslot-word0-in (rec-state-off ,s) (rec-state-width ,s))) forms)))
                            ((and (consp x) (eq (car x) :rf) (cddr x) (gen-join (second x)))
                             (push `(setq ,v (rec-vjoin-in ,(third x) (rec-file-off ,(gen-join (second x)) ,(third x))))
                                   forms))
                            ((and (consp x) (eq (car x) :rf) (cddr x) (gen-vec-file-p (second x)))
                             (push `(setq ,v (rec-vslot-in (rec-file-off ,(second x) ,(third x)))) forms))
                            ((and (consp x) (eq (car x) :rf) (cddr x))
                             (push `(setq ,v (rec-vstate-in (rec-file-off ,(second x) ,(third x)))) forms))
                            ((and (consp x) (keywordp (car x)))
                             (error "no emitter for the 128-bit leaf ~S" x))
                            ((const-slot x) (push `(setq ,v (rec-vstate-in (rec-spill-off ,(const-slot x)))) forms))
                            (t (let ((c (new-var '(unsigned-byte 128))))
                                 (push `(setq ,c (wrap 128 ,x)) forms)
                                 (push `(setq ,v (rec-vconst-in (ldb (byte 64 64) ,c) (ldb (byte 64 0) ,c)))
                                       forms))))
                      v))
                   ((member kind '(:f32 :f64))
                    (let ((v (new-var 'u8)) (fw (if (eq kind :f32) 32 64))
                          (fbytes (if (eq kind :f32) 4 8)))
                      (cond ((and (consp x) (eq (car x) :fpr))
                             (push `(setq ,v (rec-fstate-in (+ (rec-fpr-off ,(second x))
                                                               ,(rec-low-part-off 8 fbytes)) ,fw)) forms))
                            ((and (consp x) (eq (car x) :slot))
                             (push `(setq ,v (rec-fstate-in (+ (rec-state-off ,(second x))
                                                               (rec-low-part-bits (rec-state-width ,(second x)) ,fw)) ,fw)) forms))
                            ((and (consp x) (eq (car x) :rf) (cddr x))
                             (push `(setq ,v (rec-fstate-in (+ (rec-file-off ,(second x) ,(third x))
                                                               (rec-low-part-bits (rec-file-width ,(second x)) ,fw)) ,fw)) forms))
                            ((and (consp x) (keywordp (car x)))
                             (error "no emitter for ~S leaf ~S" kind x))
                            (t (push `(setq ,v (rec-fconst-in ,fw (wrap ,fw ,x))) forms)))
                      v))
                   (t
                    (multiple-value-bind (expr type) (rec-scalar-leaf x kind want)
                      (let ((v (new-var type)))
                        (push `(setq ,v ,expr) forms)
                        v)))))
               (branch (p kind want)
                 (let ((saved forms))
                   (setq forms nil)
                   (let* ((r (and p (node p kind want))) (mine (nreverse forms)))
                     (setq forms saved)
                     (values mine r))))
               (node (p kind want)
                 (let* ((pid (and s-ids (gethash p s-ids)))
                        (kk (and pid (plan-kkey kind pid)))
                        (uses (and kk (member (kind-class kind) share-kinds) (not (eq (car p) :static))
                                   (not (pool-leaf-p p kind))
                                   (gethash kk s-uses)))
                        ;; under the spill a leaf is read again where it lives, held by no register
                        (shared (and uses (> uses 1) (not (and (eql spill 2) (eq (car p) :leaf)))))
                        (spilled (and shared
                                      (case spill
                                        (1 (gethash kk s-spill))
                                        (2 (and (member (kind-class kind) '(:i64 :v128))
                                                (not (eq (car p) :leaf))
                                                (not (gethash kk s-roots)))))))
                        (kdefs (and shared (gethash kk s-defs)))
                        (def (and kdefs
                                  (find-if (lambda (d)
                                             (or (null (second d)) (loop for x on path thereis (eq x (second d)))))
                                           kdefs))))
                   (when def (share-read share (fifth def) path))
                   (cond ((and spilled def)
                          (let ((v (new-var 'u8)))
                            (push `(setq ,v ,(spill-in-form (third def) kind)) forms)
                            (setq last-repeat t)
                            v))
                         (spilled
                          (let* ((frame (list nil nil))
                                 (r (progn (push frame frames)
                                           (prog1 (node-1 p kind want) (pop frames)))))
                            (dolist (du (nreverse (second frame)))
                              (let ((dk (car du)) (dr (cdr du)))
                                (push `(,(ecase (kind-class dk) (:v128 'rec-vunpin) (:k64 'rec-kunpin) (:i64 'rec-unpin)) ,dr) forms)
                                (push `(,(ecase (kind-class dk) (:v128 'rec-vtemp-free) (:k64 'rec-ktemp-free) (:i64 'rec-temp-free))
                                        ,dr ,(if (and r (eq (kind-class dk) (kind-class kind))) r 255))
                                      forms)))
                            ;; computed where no definition reaches (one made in a static choice's other
                            ;; branch, or in a branch before this place): this is the one of the readers after
                            ;; it, as WALK-SHARED counts them, in the slot the value has already
                            (let* ((old (first (gethash kk s-defs)))
                                   (slot (if old (third old) (getf (cdr share) :next)))
                                   (entry (list (cons kind p) path slot :spill (share-hold share path))))
                              (unless old (setf (getf (cdr share) :next) (+ slot (kind-slots kind))))
                              (push `(,@(spill-out-form slot kind r) :held ,(fifth entry)) forms)
                              (push entry (gethash kk s-defs))
                              (push entry (getf (cdr share) :defs)))
                            (setq last-repeat nil)
                            r))
                         (def
                          (when path (setf (fourth def) nil))
                          (when (fourth def)
                            (decf (fourth def))
                            (when (= (fourth def) 0)
                              (let ((outer (find-if (lambda (f) (member kk (first f) :test #'eql)) frames :from-end t)))
                                (if outer
                                    (progn
                                      (setf (fourth def) nil)
                                      (push (cons kind (third def)) (second outer)))
                                    (push `(,(ecase (kind-class kind) (:v128 'rec-vunpin) (:k64 'rec-kunpin) (:i64 'rec-unpin))
                                            ,(third def))
                                          forms)))))
                          (when (and shared frames) (push kk (first (first frames))))
                          (setq last-repeat t)
                          (third def))
                         (t
                          (let* ((frame (list nil nil))
                                 (r (progn (push frame frames)
                                           (prog1 (node-1 p kind (if (and shared (not share-want-p)) 255 want))
                                             (pop frames)))))
                            (dolist (du (nreverse (second frame)))
                              (let ((dk (car du)) (dr (cdr du)))
                                (push `(,(ecase (kind-class dk) (:v128 'rec-vunpin) (:k64 'rec-kunpin) (:i64 'rec-unpin)) ,dr) forms)
                                (push `(,(ecase (kind-class dk) (:v128 'rec-vtemp-free) (:k64 'rec-ktemp-free) (:i64 'rec-temp-free))
                                        ,dr ,(if (and r (eq (kind-class dk) (kind-class kind))) r 255))
                                      forms)))
                            (when (and shared frames) (push kk (first (first frames))))
                            ;; a definition of its own here too, where none reaches (above)
                            (when shared
                              (let ((entry (list (cons kind p) path r (and (null path) (1- uses)) (share-hold share path))))
                                (push `(,(ecase (kind-class kind) (:v128 'rec-vpin) (:k64 'rec-kpin) (:i64 'rec-pin)) ,r
                                        :held ,(fifth entry))
                                      forms)
                                (push entry (gethash kk s-defs))
                                (push entry (getf (cdr share) :defs))))
                            (setq last-repeat nil)
                            r)))))
               (node-1 (p kind want)
                 (cond
                   ((eq (car p) :leaf) (leaf (second p) kind want))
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
                   ((eq (second p) :when)
                    (let ((cr (node (fifth p) :i64 255))
                          (skip (new-var 'u32))
                          (outer path))
                      (push `(setq ,skip (rec-cond-skip ,cr)) forms)
                      (push `(rec-temp-free ,cr 255) forms)
                      (setq path (cons (list p 1) outer))
                      (node (sixth p) :effect 255)
                      (setq path outer)
                      (push `(rec-patch-rel32 ,skip) forms)
                      nil))
                   (t (funcall emit-op p kind want #'new-var #'emit #'operands #'node #'const-slot)))))
        (let ((root (node plan kind want)))
          ;; a shared value that is this write's result: pinned to the commits
          (when (and share root)
            (dolist (d (getf (cdr share) :defs))
              (when (eq (third d) root)
                (setf (fourth d) nil)
                (share-read share (fifth d) (second d))
                (when (and forms (member (car (first forms)) '(rec-unpin rec-vunpin rec-kunpin)) (eq (second (first forms)) root))
                  (pop forms)))))
          (when post-root
            (setq root (funcall post-root root kind want #'new-var #'emit)))
          (values (nreverse forms) root (nreverse vars))))))

  (defun gen-variant (writes &optional cold-exact-p)
    "-> the forms that emit the variant's WRITES ((target . plan) ...), the
     forms that count its registers, and its variables, its operands in
     WRITES-ORDER's order. A (:gpr-then n) write (a VR4300's high half from
     its new low half: src/isel/mipsi386.lisp) is planned and committed
     after the others' commits"
    (multiple-value-bind (order ordered fits plan) (writes-order writes)
      (declare (ignore fits))
      (with-operand-order (order) (gen-variant-1 ordered plan cold-exact-p))))

  (defun gen-variant-1 (writes &optional (plan :compute) cold-exact-p)
    "GEN-VARIANT in the operand order bound"
    (let* ((writes (writes-pool-operands writes))
           (calls (remove-if-not (lambda (w) (eq (caar w) :call)) writes))
           (arg-writes (and calls
                            (sort (copy-list (remove-if-not (lambda (w) (eq (caar w) :call-arg)) writes))
                                  #'< :key (lambda (w) (third (car w))))))
           (rest-writes (if calls
                            (remove-if (lambda (w) (member (caar w) '(:call :call-arg))) writes)
                            writes))
           (main (remove-if #'then-write-p rest-writes))
           (single (and (not calls) (= (count :gpr main :key #'caar) 1) (null (remove :gpr main :key #'caar))
                        (member (plan-kind (car (first main)) (cdr (first main))) '(:i64 :v128))))
           (order (append (remove :store main :key #'caar) (remove-if-not (lambda (w) (eq (caar w) :store)) main)
                          (remove-if-not #'then-write-p rest-writes)))
           (stores (loop for w in writes sum (plan-count (cdr w) #'space-store-p)))
           (share (let ((plan (if (eq plan :compute) (writes-plan writes) plan))) (if (eq plan :none) nil (share-ensure-index plan writes))))
           ;; a trap condition (isel's (:trap) write): its value's register once its plan ran,
           ;; its register class (:i64 or :v128), and where its test's jump to the cold/interpreter way is
           (trap (and (find :trap writes :key #'caar) t)) (trap-root nil) (trap-kind :i64) (trap-tested nil)
           (slow (and trap (gensym "SLOW")))
           (use-cold (and trap (gensym "TCOLD")))
           (pre-dirty (and trap (gensym "PD")))
           (pre-vdirty (and trap (gensym "PVD")))
           (pre-fp (and trap (gensym "PFP")))
           ;; a host form that traps itself where the instruction's conditions hold (x86's DIV: isel's
           ;; :traps tiles) runs only once they are tested: the trap condition's plan first, and its test
           (early (and trap
                       (some (lambda (w)
                               (> (plan-count (cdr w) (lambda (p kind)
                                                        (declare (ignore kind))
                                                        (and (eq (car p) :op) (host-tile-traps-p (second p)))))
                                  0))
                             writes)))
           (has-gpr-write (and (> (length main) 1) (some (lambda (w) (eq (caar w) :gpr)) main)))
           (staged 0)
           (emit nil) (commit nil) (vars nil))
      ;; the hook of a space held in the state (DEFMEM :slot) hears of one store an instruction; the wide
      ;; space's (DEFMEM :space with no :slot: A64's STP and ST1-ST4) does nothing, so any number is taken
      (when (and (> stores 1)
                 (let ((m (and isel::*prove-isa* (core::find-mem isel::*prove-isa* nil))))
                   (not (and m (getf m :space) (null (getf m :slot))))))
        (error "a variant stores ~D times into a declared space with a write hook (~S's): one hook call an ~
                instruction" stores isel::*prove-isa*))
      (when (> (length calls) 1)
        (error "a variant makes ~D calls: at most one defcall per instruction" (length calls)))
      (labels ((emit-write (w &key no-commit)
                 (let* ((target (car w)) (raw-plan (cdr w))
                        (w0-p (and (not no-commit) (> +rec-nvscratch+ 0) (word0-slot-write-p target raw-plan)))
                        (plan (if w0-p (fifth raw-plan) raw-plan))
                        (kind (if w0-p :v128 (plan-kind target raw-plan)))
                        (effect (eq kind :effect))
                        (same (and (not effect) (not w0-p) (plan-same plan target))))
                   (unless (eq same t)
                     (multiple-value-bind (forms root vs)
                         (gen-plan plan kind
                                   (cond (single
                                          (if (eq kind :v128) `(rec-vec-want ,(second target)) `(rec-gpr-want ,(second target))))
                                         ((and (not trap) (not calls) (not no-commit) (not same)
                                               (eq kind :v128) (eq (car target) :slot)
                                               (not (member (second target)
                                                            (writes-slot-reads (remove w order :test #'eq))
                                                            :test #'eq)))
                                          `(rec-vslot-want (rec-state-off ,(second target))))
                                         (t 255))
                                   share
                                   ;; a write left out under a static test: what it computes is not there for the others
                                   (and same (list (list plan :same))))
                       ;; one plan's variables apart from another's
                       (let ((alist (mapcar (lambda (v) (cons (car v) (gensym (symbol-name (car v))))) vs)))
                         (setq forms (rename-vars alist forms) root (rename-vars alist root)
                               vars (append vars (mapcar (lambda (v) (cons (cdr (assoc (car v) alist)) (cdr v))) vs)))
                         ;; the shared registers this plan made, under their new names for the plans after it
                         (when share
                           (dolist (d (getf (cdr share) :defs))
                             (let ((new (cdr (assoc (third d) alist)))) (when new (setf (third d) new))))))
                         ;; A multi-target instruction with a :gpr commit may overwrite a hot GPR alias
                         ;; before a later commit reads it: stage (:leaf (:reg ...)) roots into fresh temps
                         (when (and has-gpr-write (not no-commit) (not (then-write-p w)) (eq kind :i64)
                                    (consp plan) (eq (car plan) :leaf) (consp (second plan)) (eq (car (second plan)) :reg))
                           (let ((sv (gensym "S")))
                             (push (cons sv 'u8) vars)
                             (setq forms (append forms `((setq ,sv (rec-temp)) (rec-mov ,sv ,root)))
                                   root sv
                                   staged (+ staged 1))))
                         (let ((out (unless no-commit
                                    (if (eq kind :v128)
                                        (case (car target)
                                          (:gpr `((rec-vec-out ,(second target) ,root)))
                                          (:slot (if w0-p
                                                     `((rec-vslot-word0-out (rec-state-off ,(second target)) ,(third target) ,root))
                                                     `((rec-vslot-out (rec-state-off ,(second target)) ,root))))
                                          (:rf (let ((hi (gen-join (second target))))
                                                 (cond
                                                   ((gen-vec-file-p (second target))
                                                    `((rec-vslot-out (rec-file-off ,(second target) ,(third target)) ,root)))
                                                   (hi
                                                    `((rec-vjoin-out ,(third target) (rec-file-off ,hi ,(third target)) ,root)))
                                                   (t
                                                    `((rec-vstate-out (rec-file-off ,(second target) ,(third target)) ,root))))))
                                          (:trap (setq trap-root root trap-kind :v128) nil)
                                          (t (error "no emitter for the 128-bit target ~S" target)))
                                        (case (car target)
                                          ((:gpr :gpr-then :gpr-seq) `((rec-gpr-out ,(second target) ,root)))
                                          ;; a 32-bit word of a guest register wider than the host's (spui386.lisp)
                                          ((:word :word-then) `((rec-word-out ,(second target) ,root)))
                                          (:slot (let ((note (and (not trap) (string= (symbol-name (second target)) "NPC")
                                                                  (plan-npc-note-form plan))))
                                                   (if note
                                                       `((rec-state-out (rec-state-off ,(second target)) ,(third target) ,root) ,note)
                                                       `((rec-state-out (rec-state-off ,(second target)) ,(third target) ,root)))))
                                          (:field `((rec-state-field-out (rec-state-off ,(second target)) ,(third target)
                                                                         ,(fourth target) ,root ,(if (cc-root-p plan) 1 0))))
                                          (:fpr `((rec-state-out (rec-fpr-off ,(second target)) 64 ,root)))
                                          (:rf `((rec-state-out (rec-file-off ,(second target) ,(third target))
                                                                (rec-file-width ,(second target)) ,root)))
                                          (:keep `((rec-keep ,(second target) ,root)))
                                          ;; a branch's goal in the state (guest.lisp, REC-PLANS-CONTROL-IN-STATE):
                                          ;; its slot the target, a static value of the fields and pc, where the
                                          ;; condition is 1
                                          (:goal (let ((skip (gensym "SKIP")))
                                                   `((let ((,skip (rec-cond-skip ,root)))
                                                       (declare (type u32 ,skip))
                                                       (rec-store-state-imm (rec-state-off ,(second target)) ,(third target)
                                                                            (wrap ,(third target) ,(fourth target)))
                                                       (rec-patch-rel32 ,skip)))))
                                          (:store nil)
                                          ;; no place: its value is tested (below)
                                          (:trap (setq trap-root root) nil)
                                          (t (error "no emitter for the target ~S" target)))))))
                         (if (and (not no-commit) (then-write-p w))
                             ;; after every other commit: its plan reads them
                             (let ((out (if (member (car target) '(:word-then :gpr-seq))
                                            ;; its result is dead once committed: the next word's plan may take it
                                            (append out `((rec-temp-free ,root 255)))
                                            out)))
                               (push (if same `(unless ,same ,@forms ,@out) `(progn ,@forms ,@out)) commit))
                             (let* ((dead (and (eq (car target) :field) (member (second target) *rec-note-slots*)
                                               (null share)
                                               `(rec-field-dead-p (rec-state-off ,(second target))
                                                                  ,(ash (- (ash 1 (fourth target)) 1) (third target)))))
                                    ;; a field whose commit is left out (emit.lisp) is not computed either, when no
                                    ;; other write reads what its plan computes (the variant shares nothing)
                                    (skip (cond ((and same dead) `(or ,same ,dead)) (same same) (t dead))))
                               (push (if skip `(unless ,skip ,@forms) `(progn ,@forms)) emit)
                               (when out (push (if same `(unless ,same ,@out) `(progn ,@out)) commit)))))
                       root)))))
        (when calls
          (let* ((arg-roots (mapcar (lambda (w) (emit-write w :no-commit t)) arg-writes))
                 (call-plan (cdr (first calls)))
                 (fn (second call-plan))
                 (rbits (fourth call-plan))
                 (cinfo (core:find-call fn t))
                 (em (core:call-exit-mask cinfo))
                 (nargs (length arg-roots))
                 (padded (loop for i below 5 collect (or (nth i arg-roots) 255))))
            (push `(rec-emit-call (entry-address ,fn) ,(if rbits 1 0)
                                  ,(if em `(rec-state-off ,(first em)) 0)
                                  ,(if em (second em) 0)
                                  ,nargs ,@padded)
                  emit)))
        ;; the spill's copies of the pool's values, before any plan holds a register (vec.lisp)
        (when (and share (getf (cdr share) :spill))
          (loop for x in (getf (cdr share) :consts) for slot from 0
                do (let ((c (gensym "C")))
                     (push (cons c '(unsigned-byte 128)) vars)
                     (push `(progn (setq ,c (wrap 128 ,x))
                                   (rec-spill-const ,slot (ldb (byte 64 64) ,c) (ldb (byte 64 0) ,c))
                                   :held ,slot)
                           emit))))
        (dolist (w (if early (cons (find :trap order :key #'caar) (remove :trap order :key #'caar)) order))
          ;; the trap conditions are tested once every value is computed, before the first store; first,
          ;; where a host form would trap itself (EARLY), and their register is free again then
          (when (and trap (eq (caar w) :store) (not trap-tested))
            (push `(setq ,slow ,(if (eq trap-kind :v128) `(rec-vtrap-check ,trap-root) `(rec-trap-check ,trap-root))) emit)
            (setq trap-tested t))
          (emit-write w)
          (when (and early (eq (caar w) :trap))
            (push `(setq ,slow ,(if (eq trap-kind :v128) `(rec-vtrap-check ,trap-root) `(rec-trap-check ,trap-root))) emit)
            (push (if (eq trap-kind :v128) `(rec-vtemp-free ,trap-root 255) `(rec-temp-free ,trap-root 255)) emit)
            (setq trap-tested t))))
      (let* ((gprs (remove-duplicates
                    (append (loop for w in writes
                                  when (and (member (caar w) '(:gpr :gpr-then :gpr-seq)) (eq (plan-kind (car w) (cdr w)) :i64))
                                    collect (second (car w))
                                  when (and (eq (caar w) :rf) (gen-join (second (car w)))) collect (third (car w)))
                            (mapcan (lambda (w) (plan-gprs (cdr w) (plan-kind (car w) (cdr w)) :i64)) writes))))
             (vreads (remove-duplicates
                      (mapcan (lambda (w) (plan-gprs (cdr w) (plan-kind (car w) (cdr w)) :v128)) writes)))
             (vwrites (remove-duplicates
                       (loop for w in writes
                             when (and (eq (caar w) :gpr) (eq (plan-kind (car w) (cdr w)) :v128))
                               collect (second (car w)))))
             (vgprs (remove-duplicates (append vwrites vreads)))
             (w0-reads (remove-duplicates
                        (mapcan (lambda (w) (plan-word0-slots (cdr w) (plan-kind (car w) (cdr w)))) writes)))
             (w0-writes (remove-duplicates
                         (loop for w in writes
                               when (and (> +rec-nvscratch+ 0) (word0-slot-write-p (car w) (cdr w)))
                                 collect (second (car w)))))
             (w0-all (remove-duplicates (append w0-writes w0-reads)))
             (vconsts (and (> +rec-nvscratch+ 0)
                           (let ((seen (make-hash-table :test 'eq)))
                             (plan-vconst-counts
                              (mapcan (lambda (w) (plan-vconst-leaves (cdr w) (plan-kind (car w) (cdr w)) seen))
                                      writes)))))
             ;; the 128-bit state slots its plans read and write whole, as their offsets' forms: the slots by name,
             ;; and the elements of the files the guest's blocks may alias (*REC-GEN-VEC-FILES*)
             (vslot-reads (remove-duplicates
                           (append (mapcar (lambda (s) `(rec-state-off ,s))
                                           (set-difference
                                            (mapcan (lambda (w) (plan-slots (cdr w) (plan-kind (car w) (cdr w)) t)) writes)
                                            w0-all))
                                   (mapcar #'vec-file-off
                                           (mapcan (lambda (w) (plan-vec-file-elems (cdr w) (plan-kind (car w) (cdr w)) t))
                                                   writes)))
                           :test #'equal))
             (vslot-writes (remove-duplicates
                            (loop for w in writes
                                  when (and (eq (caar w) :slot) (eq (plan-kind (car w) (cdr w)) :v128))
                                    collect `(rec-state-off ,(second (car w)))
                                  when (and (eq (caar w) :rf) (gen-vec-file-p (second (car w)))
                                            (eq (plan-kind (car w) (cdr w)) :v128))
                                    collect (vec-file-off (car w)))
                            :test #'equal))
             (vslot-cond-writes (remove-duplicates
                                 (loop for w in writes
                                       when (and (eq (caar w) :slot) (eq (plan-kind (car w) (cdr w)) :v128)
                                                 (plan-same (cdr w) (car w)))
                                         collect `(rec-state-off ,(second (car w)))
                                       when (and (eq (caar w) :rf) (gen-vec-file-p (second (car w)))
                                                 (eq (plan-kind (car w) (cdr w)) :v128) (plan-same (cdr w) (car w)))
                                         collect (vec-file-off (car w)))
                                 :test #'equal))
             (vslots (remove-duplicates (append vslot-writes vslot-reads) :test #'equal))
             (vslot-bans (remove-duplicates
                          (append
                           (mapcar (lambda (s) `(rec-state-off ,s))
                                   (remove nil
                                           (mapcar #'v128-state-slot-base
                                                   (append
                                                    (mapcan (lambda (w) (plan-slots (cdr w) (plan-kind (car w) (cdr w)) nil)) writes)
                                                    (loop for w in writes
                                                          when (or (and (eq (caar w) :slot) (not (eq (plan-kind (car w) (cdr w)) :v128))
                                                                        (not (word0-slot-write-p (car w) (cdr w))))
                                                                   (eq (caar w) :field))
                                                            collect (second (car w)))))))
                           ;; narrow state slots accessed as non-vector scalar (e.g. cfc2/ctc2 on rspvco/vcc/vce)
                           (mapcar (lambda (s) `(rec-state-off ,s))
                                   (remove-if-not
                                    (lambda (s)
                                      (and isel::*prove-isa* (symbolp s)
                                           (let ((d (assoc (symbol-name s) (isel::guest-slots isel::*prove-isa*)
                                                           :key #'symbol-name :test #'string=)))
                                             (and d (<= (cdr d) 16)))))
                                    (append
                                     (mapcan (lambda (w) (plan-slots (cdr w) (plan-kind (car w) (cdr w)) nil)) writes)
                                     (loop for w in writes
                                           when (and (eq (caar w) :slot) (not (eq (plan-kind (car w) (cdr w)) :v128))
                                                     (not (word0-slot-write-p (car w) (cdr w))))
                                             collect (second (car w))))))
                           ;; an aliased file's element read or written other than whole stays in the state
                           (mapcar #'vec-file-off
                                   (append
                                    (mapcan (lambda (w) (plan-vec-file-elems (cdr w) (plan-kind (car w) (cdr w)) nil)) writes)
                                    (loop for w in writes
                                          when (and (eq (caar w) :rf) (gen-vec-file-p (second (car w)))
                                                    (not (eq (plan-kind (car w) (cdr w)) :v128)))
                                            collect (car w)))))
                          :test #'equal)))
        ;; the wide values are dead once every write's is computed: none lives past its instruction, nor over a call
        (when (some (lambda (w) (> (plan-count (cdr w) (lambda (p kind) (declare (ignore p)) (eq kind :v256))) 0)) writes)
          (push '(rec-wide-end) emit))
        ;; a variant with no store: the test after its last plan
        (when (and trap (not trap-tested))
          (push `(setq ,slow ,(if (eq trap-kind :v128) `(rec-vtrap-check ,trap-root) `(rec-trap-check ,trap-root))) emit))
        (when trap
          (setq vars (append vars (list (cons slow 'u32) (cons use-cold 'u8)
                                        (cons pre-dirty 'u64) (cons pre-vdirty 'u32) (cons pre-fp 'u32)))))
        (values (append (and trap
                             `((setq ,use-cold (if (and (= *rec-tcold-on* 1) (= *rec-aot* 0) (< *rec-tcold-n* 64)) 1 0))
                               (when (= ,use-cold 0) (rec-trap-begin))
                               (setq ,pre-dirty *rec-dirty* ,pre-vdirty *rec-vdirty* ,pre-fp *rec-fp-cur-word*)))
                        (if share (share-settle share (nreverse emit)) (nreverse emit))
                        (if share (share-settle share (nreverse commit)) (nreverse commit))
                        (and calls '((rec-call-result-free)))
                        ;; the space's write hook, once the instruction's writes are in the state
                        (and (> stores 0) '((rec-space-store-check)))
                        ;; cold trap stub (deferred past exit, before pool) or inline fallback when full/AOT
                        (and trap
                             `((if (= ,use-cold 1)
                                   (rec-trap-queue ,slow insn ,pre-dirty ,pre-vdirty ,pre-fp ,(if cold-exact-p 1 0))
                                   (rec-trap-join ,slow insn)))))
                `(,@(and trap '((setq *rec-two-ways* 1)))
                  ,@(and (some (lambda (w) (> (plan-count (cdr w) (lambda (p kind) (declare (ignore p)) (eq kind :v256))) 0)) writes)
                         '((setq *rec-wide* 1)))
                  ,@(loop for w in writes
                          when (and (eq (caar w) :slot) (string= (symbol-name (second (car w))) "NPC"))
                            collect (let ((same (plan-same (cdr w) (car w))))
                                      (cond ((eq same t) nil)
                                            (same `(unless ,same (setq *rec-writes-npc* 1)))
                                            (t '(setq *rec-writes-npc* 1)))))
                  ;; the fields it writes of a slot its guest's glue follows through a block, and whether it reads
                  ;; that slot (*REC-NOTE-SLOTS*; emit.lisp, REC-NOTE-FIELD-WRITE)
                  ,@(loop for w in writes
                          when (and (eq (caar w) :field) (member (second (car w)) *rec-note-slots*))
                            collect (let ((same (plan-same (cdr w) (car w)))
                                          (note `(rec-note-field-write (rec-state-off ,(second (car w)))
                                                                       ,(ash (- (ash 1 (fourth (car w))) 1)
                                                                             (third (car w))))))
                                      (cond ((eq same t) nil)
                                            (same `(unless ,same ,note))
                                            (t note))))
                  ,@(mapcar (lambda (s) `(rec-note-slot-read (rec-state-off ,s)))
                            (intersection (writes-slot-reads writes) *rec-note-slots*))
                  (rec-need-temps ,(+ (if share (getf (cdr share) :temps) (writes-temps writes))
                                      ;; a field's commit copies an alias to a temporary
                                      (if (find :field writes :key #'caar) 1 0)
                                      staged))
                  (rec-need-vtemps ,(if share (getf (cdr share) :vtemps) (writes-temps writes :v128)))
                  ,@(mapcar (lambda (g) `(rec-count ,g)) gprs)
                  ,@(mapcar (lambda (g) `(rec-vcount ,g)) vgprs)
                  ,@(if (or trap calls)
                        (mapcar (lambda (g) `(rec-vread ,g)) vgprs)
                        (append (mapcar (lambda (g) `(rec-vread ,g)) vreads)
                                (mapcar (lambda (g) `(rec-vwrite ,g)) vwrites)))
                  ,@(mapcar (lambda (o) `(rec-vslot-count ,o)) vslots)
                  ,@(if (or trap calls)
                        (mapcar (lambda (o) `(rec-vslot-read ,o)) vslots)
                        (append (mapcar (lambda (o) `(rec-vslot-read ,o))
                                        (remove-duplicates (append vslot-reads vslot-cond-writes) :test #'equal))
                                (mapcar (lambda (o) `(rec-vslot-write ,o))
                                        (set-difference vslot-writes vslot-cond-writes :test #'equal))))
                  ,@(mapcar (lambda (s) `(rec-vslot-word0-count (rec-state-off ,s) (rec-state-width ,s))) w0-all)
                  ,@(mapcar (lambda (entry)
                              (let ((x (car entry)) (n (cdr entry)))
                                (if (integerp x)
                                    `(rec-vconst-count ,(ldb (byte 64 64) x) ,(ldb (byte 64 0) x) ,n)
                                    `(let ((c (wrap 128 ,x)))
                                       (declare (type (unsigned-byte 128) c))
                                       (rec-vconst-count (ldb (byte 64 64) c) (ldb (byte 64 0) c) ,n)))))
                            vconsts)
                  ,@(if (or trap calls)
                        (mapcar (lambda (s) `(rec-vslot-word0-read (rec-state-off ,s) (rec-state-width ,s))) w0-all)
                        (append (mapcar (lambda (s) `(rec-vslot-word0-read (rec-state-off ,s) (rec-state-width ,s))) w0-reads)
                                (mapcar (lambda (s) `(rec-vslot-word0-write (rec-state-off ,s) (rec-state-width ,s)))
                                        (set-difference w0-writes w0-reads))))
                  ,@(mapcar (lambda (o) `(rec-vslot-ban ,o)) vslot-bans))
                vars))))

  (defun cc-root-p (plan)
    "is PLAN's result a SETcc's (0 or 1)?"
    (and (consp plan) (eq (car plan) :op) (consp (second plan)) (eq (car (second plan)) :cc)
         (= (length (fourth plan)) 2)))

  (defun variant-vec-p (variant)
    "does the variant use XMM or opmask registers or a declared space (vec.lisp's state)? A float value is in an XMM
     register too, a constant on its way to a general one (A64's FMOV) among them"
    (let ((writes (writes-pool-operands (third variant))))
      (or (> (writes-temps writes :v128) 0)
          (> (writes-temps writes :k64) 0)
          (some (lambda (w) (> (plan-count (cdr w) (lambda (p kind) (declare (ignore p)) (member kind '(:f32 :f64)))) 0)) writes)
          (some (lambda (w) (> (plan-count (cdr w) #'pool-leaf-p) 0)) writes)
          (some (lambda (w) (> (plan-count (cdr w) #'space-store-p) 0)) writes))))

  (defun write-orders (writes)
    "WRITES as given, then with the writes other than the stores and the
     (:gpr-then n) ones in the reverse order: each write's plan runs before
     any commit, so their order changes what is held at once, not what they
     compute. Variants with (:call ...) keep their pre/call/post order."
    (if (find :call writes :key #'caar)
        (list writes)
        (flet ((last-p (w) (or (member (caar w) '(:store :sstore)) (then-write-p w))))
          (let ((rev (append (reverse (remove-if #'last-p writes)) (remove-if-not #'last-p writes))))
            (if (equal rev writes) (list writes) (list writes rev))))))

  (defvar *writes-pool-memo* nil
    "Optional EQ hash table (writes -> writes-pool-operands) memoizing WRITES-POOL-OPERANDS within REC-GUEST-EMITTERS.")

  (defvar *writes-order-memo* nil
    "Optional EQ hash table (writes -> (order ws fits)) memoizing WRITES-ORDER within REC-GUEST-EMITTERS.")

  (defun writes-order-1 (writes)
    (let ((orders (write-orders writes))
          (omemos (mapcar (lambda (o) (cons o (cons (make-plan-temps-memo) (make-hash-table :test 'eq))))
                          *operand-orders*)))
      (let ((best nil) (counts nil))
        (dolist (share '(t nil))
          (unless share (setq counts (list (writes-op-count writes) (writes-op-count writes t))))
          (dolist (ws orders)
            (dolist (om omemos)
              (with-operand-order ((car om))
                (let ((*plan-temps-memo* (cadr om))
                      (*operand-order-memo* (cddr om)))
                  (if share
                      (let ((sh (variant-share ws)))
                        (when sh (return-from writes-order-1 (values (car om) ws t sh))))
                      (multiple-value-bind (plan n)
                          ;; no order writes fewer than each value once
                          (and (or (null best) (> (first best) (second counts))) (apply #'trees-or-spill ws counts))
                        (when (and n (or (null best) (< n (first best))))
                          (setq best (list n (car om) ws plan))))))))))
        (if best
            (values (second best) (third best) t (fourth best))
            (values nil writes nil :none)))))

  (defun writes-order (writes)
    "-> an operand order of *OPERAND-ORDERS*, WRITES in an order of WRITE-ORDERS, t, and how their plans are
     emitted so (WRITES-PLAN); nil, WRITES, nil and :none when they fit in no order. The first orders in which
     their repeated subplans fit the registers, else those of the fewest host operations, as trees or with the
     spill area (TREES-OR-SPILL)"
    (when *writes-order-memo*
      (multiple-value-bind (hit found) (gethash writes *writes-order-memo*)
        (when found (return-from writes-order (values (first hit) (second hit) (third hit) (fourth hit))))))
    (multiple-value-bind (o ws fits plan) (writes-order-1 writes)
      (when *writes-order-memo*
        (setf (gethash writes *writes-order-memo*) (list o ws fits plan)))
      (values o ws fits plan)))

  (defun plans-static-tests (writes)
    "the tests of WRITES' plans' static choices ((:static test then else), a test of the instruction's
     fields), each once (EQUAL), in the order the plans meet them"
    (let ((tests nil) (seen (make-hash-table :test 'eq)))
      (labels ((walk (p)
                 (when (and (consp p) (not (gethash p seen)))
                   (setf (gethash p seen) t)
                   (case (car p)
                     ((:leaf :call) nil)
                     (:static (pushnew (second p) tests :test #'equal) (walk (third p)) (walk (fourth p)))
                     (t (mapc #'walk (cddddr p)))))))
        (dolist (w writes) (walk (cdr w))))
      (nreverse tests)))

  (defun plan-static-taken (plan test truth)
    "PLAN with each static choice on TEST its branch for TRUTH (nil: the plan has none there); a part
     with no such choice is PLAN's own, a part met again is taken once. A part with no plan (NONE inside,
     nil at the top) leaves no plan in the form that reads it, and no branch in a choice"
    (let ((memo (make-hash-table :test 'eq)) (none (list :none)))
      (labels ((take (p)
                 (if (or (atom p) (member (car p) '(:leaf :call)))
                     p
                     (multiple-value-bind (hit found) (gethash p memo)
                       (if found
                           hit
                           (setf (gethash p memo)
                                 (if (eq (car p) :static)
                                     (if (equal (second p) test)
                                         (take (if truth (third p) (fourth p)))
                                         (let ((a (take (third p))) (b (take (fourth p))))
                                           (cond ((and (eq a (third p)) (eq b (fourth p))) p)
                                                 ((and (member a (list nil none)) (member b (list nil none))) none)
                                                 (t (list :static (second p) (if (eq a none) nil a) (if (eq b none) nil b))))))
                                     (let ((ops (mapcar #'take (cddddr p))))
                                       (cond ((some (lambda (o) (or (null o) (eq o none))) ops) none)
                                             ((every #'eq ops (cddddr p)) p)
                                             (t (list* (first p) (second p) (third p) (fourth p) ops)))))))))))
        (let ((r (take plan))) (if (eq r none) nil r)))))

  (defparameter *variant-guards-most* 32
    "a variant of more guards than this has them worked out (GUARDS-WORKED-OUT); fewer are short as they are")

  (defun guard-cases (guards fields)
    "-> the cases that GUARDS tell apart by the instruction's FIELDS ((name pos width) ...) they read, each
     ((name . value) ...): every value of a field, but one that is only compared for equality with constants has
     those and one more for all the others, (name value . constants). Or :unknown: a guard reads what is no field
     and no constant, or the cases are more than 256"
    (let ((seen (make-hash-table :test 'eq)) (all nil) (equals nil))
      (labels ((note (x)
                 (cond ((consp x)
                        (unless (or (eq (car x) 'quote) (gethash x seen))
                          (setf (gethash x seen) t)
                          (if (and (member (car x) '(= /=)) (= (length x) 3) (assoc (second x) fields) (integerp (third x)))
                              (let ((e (or (assoc (second x) equals) (first (push (list (second x)) equals)))))
                                (pushnew (third x) (cdr e)))
                              (mapc #'note (cdr x)))))
                       ((or (not (symbolp x)) (member x '(t nil)) (keywordp x)) nil)
                       ((assoc x fields) (pushnew x all))
                       ((not (constantp x)) (return-from guard-cases :unknown)))))
        (mapc #'note guards)
        (let ((cases (list nil)) (n 1))
          (flet ((cross (name values)
                   (when (> (setq n (* n (length values))) 256) (return-from guard-cases :unknown))
                   (setq cases (loop for v in values append (mapcar (lambda (c) (cons (cons name v) c)) cases)))))
            (dolist (name all) (cross name (loop for v from 0 below (ash 1 (min 9 (third (assoc name fields)))) collect v)))
            (dolist (e equals cases)
              (unless (member (car e) all)
                (let ((other (loop for v from 0 below (ash 1 (third (assoc (car e) fields))) unless (member v (cdr e)) return v)))
                  (cross (car e) (append (cdr e) (and other (list (cons other (cdr e))))))))))))))

  (defun guard-holds-p (guard case memo)
    "does GUARD hold in CASE (GUARD-CASES)? MEMO, an EQ table of the case's, keeps the values of the forms that
     guards share. :unknown for a form whose value is not worked out here"
    (labels ((value (x)
               (cond ((or (integerp x) (null x) (eq x t)) x)
                     ((symbolp x) (let ((c (assoc x case))) (cond ((null c) (symbol-value x)) ((consp (cdr c)) (cadr c)) (t (cdr c)))))
                     ((atom x) (return-from guard-holds-p :unknown))
                     (t (multiple-value-bind (v found) (gethash x memo)
                          (if found v (setf (gethash x memo) (form x)))))))
             (form (x)
               (case (car x)
                 (and (every #'value (cdr x)))
                 (or (some #'value (cdr x)))
                 (not (not (value (second x))))
                 (if (if (value (second x)) (value (third x)) (value (fourth x))))
                 (wrap (ldb (byte (value (second x)) 0) (value (third x))))
                 (bit-field (ldb (byte (value (fourth x)) (value (third x))) (value (second x))))
                 (bit-at (ldb (byte 1 (value (third x))) (value (second x))))
                 (lane-le (let ((w (value (second x)))) (ldb (byte w (* w (value (fourth x)))) (value (third x)))))
                 ((= /= < > <= >= + - * ash logand logior logxor logandc2 lognot) (apply (car x) (mapcar #'value (cdr x))))
                 (t (return-from guard-holds-p :unknown)))))
      (and (value guard) t)))

  (defun guards-worked-out (guards fields)
    "GUARDS, more than *VARIANT-GUARDS-MOST*, as one (not (and ...)) for each case of FIELDS in which one of them
     fails; as they are when they are fewer, or a case is not worked out. The search gives a choice with no plan a
     guard for each path to it, so nested choices multiply them: the VU's ERSQRT, whose choices for VF00 depend on
     two bits, had 38,444, five million conses in its emitter and as many again for each variant of a split"
    (let* ((others (remove-if-not (lambda (g) (or (isel::contract-guard-p g) (isel::seed-guard-p g))) guards))
           (tests (remove-if (lambda (g) (member g others)) guards))
           (cases (if (> (length tests) *variant-guards-most*) (guard-cases tests fields) :unknown)))
      (if (eq cases :unknown)
          guards
          (append others
                  (loop for case in cases
                        for memo = (make-hash-table :test 'eq)
                        for failed = (loop for g in tests
                                           for h = (guard-holds-p g case memo)
                                           when (eq h :unknown) do (return-from guards-worked-out guards)
                                           unless h return t)
                        when failed
                          collect `(not (and ,@(loop for (name . v) in case
                                                     append (if (consp v)
                                                                (mapcar (lambda (c) `(/= ,name ,c)) (cdr v))
                                                                `((= ,name ,v)))))))))))

  (defparameter *variant-split-depth* 4
    "the most static tests VARIANTS-STATIC-SPLIT takes a variant apart on (2^n variants at most)")

  (defun variants-static-split (variants)
    "VARIANTS, each with static choices taken apart: for a test of its plans' static choices, a variant
     under the test with each choice's then branch and one under its negation with the else branches
     (a branch with no plan: no variant), to *VARIANT-SPLIT-DEPTH* tests. The fields are known when the
     instruction is translated, so the emitter of each holds the plans its fields take alone: what one
     instruction's plans share is then shared (VARIANT-SHARE), where the choices kept it apart"
    (labels ((split (v depth)
               (let ((test (and (< depth *variant-split-depth*) (first (plans-static-tests (third v))))))
                 (if (null test)
                     (list v)
                     (loop for truth in '(t nil)
                           append (let ((writes (mapcar (lambda (w) (cons (car w) (plan-static-taken (cdr w) test truth)))
                                                        (third v))))
                                    (and (every #'cdr writes)
                                         (split (list* (first v) (append (second v) (list (if truth test `(not ,test))))
                                                       writes (cdddr v))
                                                (1+ depth)))))))))
      (loop for v in variants append (split v 0))))

  (defun variant-spills-p (variant)
    "do the variant's plans fit through the spill area alone (WRITES-ORDER's :spill)?"
    (multiple-value-bind (order writes fits plan) (writes-order (third variant))
      (declare (ignore order writes))
      (and fits (consp plan) (getf (cdr plan) :spill) t)))

  (defun variants-split-spilled (variants)
    "VARIANTS, one whose plans need the spill area (VARIANT-SPILLS-P) taken apart on its static choices
     (VARIANTS-STATIC-SPLIT) where each part then fits without it. To fit is not to be cheap: a value that several
     choices read is computed in each of them, and a part has it once (the VU's ADD: 8.7 KiB whole, 1.7 a part)"
    (loop for v in variants
          append (let ((parts (and (variant-spills-p v) (variants-static-split (list v)))))
                   (if (and parts (every #'variant-fits-p parts) (notany #'variant-spills-p parts)) parts (list v)))))

  (defun variant-fits-p (variant)
    "do the variant's plans fit in some order (WRITES-ORDER)?"
    (multiple-value-bind (order writes fits) (writes-order (third variant))
      (declare (ignore order writes))
      fits))

  (defun fits-on (isa)
    "VARIANT-FITS-P for a variant of guest ISA's: the widths of its places are the guest's (PLAN-KIND)"
    (lambda (variant) (let ((isel::*prove-isa* isa)) (variant-fits-p variant))))

  (defun writes-trees-fit-p (writes)
    "do WRITES' plans, in the operand order bound, fit as trees in the
     scratch registers, general and XMM (a field's commit takes one more
     general one), and the static 128-bit values they load in an
     instruction's share of the pool, reading no guest memory twice?"
    (let ((writes (writes-pool-operands writes)))
      (and (<= (+ (writes-temps writes) (if (find :field writes :key #'caar) 1 0)) +rec-nscratch+)
           (<= (writes-temps writes :v128) +rec-nvscratch+)
           (<= (writes-temps writes :k64) 7)
           ;; as trees every read may be of a value of its own
           (<= (loop for w in writes sum (plan-count (cdr w) #'pool-leaf-p)) +rec-pool-insn+)
           (not (trees-reread-p writes)))))

  (defun writes-plan (writes)
    "how the emitter writes WRITES' plans in the operand order bound: VARIANT-SHARE's when their repeated
     subplans computed once fit the registers, else TREES-OR-SPILL's: nil (as trees), the spill (vec.lisp's
     spill area) or :none when nothing fits"
    (or (variant-share writes) (values (trees-or-spill writes))))

  (defun writes-fit-p (writes)
    "do WRITES' plans, in the operand order bound, fit the scratch registers
     and an instruction's share of the pool as trees, with their repeated
     subplans computed once, or with what they hold past those in the
     state's spill area (WRITES-PLAN)?"
    (not (eq (writes-plan writes) :none)))

  (defun gen-value-emitter (fn plan)
    "(FN emit) for PLAN, a 64-bit value of the guest's state (no fields):
     with EMIT its forms, -> the register holding it; without, the scratch
     registers it takes -> that count"
    (multiple-value-bind (forms root vars) (gen-plan plan :i64 255)
      `(defun ,fn (emit)
         (if emit
             (let ,(mapcar (lambda (v) `(,(car v) 0)) vars)
               (declare ,@(mapcar (lambda (v) `(type ,(cdr v) ,(car v))) vars)
                        (ignorable ,@(mapcar #'car vars)))
               ,@forms
               ,root)
             ,(plan-temps plan :i64)))))

  (defun seeded-emit (seeds emit)
    "EMIT, a seeded variant's forms, behind the test of its seeds (emit.lisp,
     REC-SEED-CHECK and REC-SEED-JOIN): one seed, of value 0 (FPSCR[RN]'s, the
     SPU's FPSCR rounding modes) or, of one bit, 1 (VSCR[NJ]'s), its field
     within one dword of its slot (the slot's bits 32k to 32k + 31 at its
     offset + 4k: a little-endian host); or seeds of value 0 all in one dword
     of one slot (A64's FPCR fields), tested as one field, their bits'"
    (let ((sds (mapcar #'cdr seeds)))
      (dolist (sd sds)
        (destructuring-bind (slot pos width value) sd
          (declare (ignore slot))
          (unless (or (eql value 0) (and (= width 1) (eql value 1) (= (length sds) 1)))
            (error "the seed ~S: the emitter tests fields for 0, or one bit for 1; this one is ~S of ~D bits"
                   sd value width))
          (unless (<= (+ (mod pos 32) width) 32)
            (error "the seed ~S: its bits ~D to ~D cross a dword, which one TEST does not read"
                   sd pos (+ pos width -1)))))
      (let ((slot (first (first sds))) (dword (floor (second (first sds)) 32)))
        (unless (every (lambda (sd) (and (eq (first sd) slot) (= (floor (second sd) 32) dword))) sds)
          (error "the seeds ~S: the emitter tests one dword of one slot" sds))
        (let ((slow (gensym "SLOW"))
              (mask (reduce #'logior (mapcar (lambda (sd) (ash (- (ash 1 (third sd)) 1) (mod (second sd) 32))) sds))))
          `((let ((,slow (rec-seed-check (+ (rec-state-off ,slot) ,(* 4 dword))
                                         ,mask ,(if (eql (fourth (first sds)) 0) 0 1))))
              (declare (type u32 ,slow))
              ,@emit
              (rec-seed-join ,slow insn)))))))

  (defun host-mode-guard-p (g)
    "is G a (host-mode SPEC) guard?"
    (and (consp g) (symbolp (car g)) (string= (symbol-name (car g)) "HOST-MODE")))

  (defun variant-host-mode-spec (guards)
    "the SPEC of the (host-mode SPEC) guard in GUARDS, or nil when none (reset mode)"
    (let ((g (find-if #'host-mode-guard-p guards)))
      (and g (second g))))

  (defun rec-host-mode-word (spec)
    "the u32 host FP control word for mode SPEC, :any for any mode, or nil when unsupported on this host"
    (cond ((null spec) nil)
          ((eq spec :any) :any)
          ((eq spec :reset) (rec-host-fp-reset-word))
          ((integerp spec) (wrap 32 spec))
          ((fboundp 'isel::host-mode-word) (isel::host-mode-word spec))
          (t nil)))

  (defun variant-reads-host-mode-p (writes)
    "does a variant with no host-mode guard depend on the host's FP control register?"
    (if (fboundp 'isel::writes-read-host-mode-p)
        (isel::writes-read-host-mode-p writes)
        ;; conservative fallback before isel exports writes-read-host-mode-p:
        ;; only variants that touch float/vector forms (zero overhead on integer blocks)
        (variant-vec-p (list 0 nil writes nil))))

  (defun variant-traps-p (v)
    "does variant V have a (:trap) write?"
    (and (find :trap (third v) :key #'caar) t))

  (defun gen-variant-mode-guards (variant)
    "runtime mode gate list for VARIANT's cond clause (empty when reset/:any, (nil) when unsupported)"
    (let ((spec (variant-host-mode-spec (second variant))))
      (cond ((null spec) nil)
            ((eq spec :any) nil)
            (t (let ((w (rec-host-mode-word spec)))
                 (cond ((null w) '(nil))
                       ((= w (rec-host-fp-reset-word)) nil)
                       (t `((= *rec-aot* 0) (= *rec-fp-chain-word* ,w)))))))))

  (defun gen-variant-mode-prefix (variant)
    "mode-switch form(s) to emit before VARIANT's body"
    (let ((spec (variant-host-mode-spec (second variant))))
      (cond ((eq spec :any) nil)
            ((null spec)
             (when (variant-reads-host-mode-p (third variant))
               '((rec-fp-ensure +rec-fp-reset+))))
            (t (let ((w (rec-host-mode-word spec)))
                 (cond ((null w) nil)
                       ((= w (rec-host-fp-reset-word)) '((rec-fp-ensure +rec-fp-reset+)))
                       (t `((rec-fp-ensure ,w)))))))))

  (defun gen-guard (g)
    "a variant's guard G as the translator tests it: a field test as it is;
     a contract (isel's (dead-fields SLOT MASK): the bits MASK of SLOT a
     later instruction of the block writes before anything reads them) as
     REC-FIELD-DEAD-P of the instruction's dead fields (*REC-DEAD-FIELDS*)"
    (if (isel::contract-guard-p g)
        (destructuring-bind (slot mask) (cdr g)
          (unless (member slot *rec-note-slots*)
            (error "a variant's contract ~S names the slot ~S, which the glue does not follow (*REC-NOTE-SLOTS* ~S)"
                   g slot *rec-note-slots*))
          `(rec-field-dead-p (rec-state-off ,slot) ,mask))
        g))
  (defvar *rec-gen-word-type* 'u32
    "the type of the instruction word of the guest GEN-EMITTER writes for (REC-WORD-TYPE)")

  (defun gen-variant-feature-guards (variant)
    "optional runtime feature gate list for VARIANT's cond clause (empty when baseline-only)"
    (let ((m (if (fboundp 'host-variant-feature-mask) (host-variant-feature-mask variant) 0)))
      (when (/= m 0)
        `((rec-host-features-allow-p ,m)))))

  (defun variant-cond-guards (v)
    "all non-seed runtime guards for variant V"
    (append (gen-variant-feature-guards v)
            (gen-variant-mode-guards v)
            (mapcar #'gen-guard
                    (remove-if (lambda (g) (or (isel::seed-guard-p g) (host-mode-guard-p g))) (second v)))))

  (defun gen-native-test (fn insn variants)
    "(FN insn) for INSN's VARIANTS: true when the guards of one that fits
     hold, the test by which (P-NATIVE insn emit) picks a variant
     (GEN-EMITTER), with nothing emitted and no register counted"
    (let ((fields (insn-fields insn)) (isel::*prove-isa* (insn-isa insn)))
      `(defun ,fn (insn)
         (declare (type ,*rec-gen-word-type* insn) (ignorable insn))
         (let ((isel::pc *rec-insn-pc*) ,@*rec-statics*
               ,@(mapcar (lambda (f) `(,(first f) (ldb (byte ,(third f) ,(second f)) insn))) fields))
           (declare (type u64 isel::pc ,@(mapcar #'first *rec-statics*))
                    (ignorable isel::pc ,@(mapcar #'first *rec-statics*) ,@(mapcar #'first fields)))
           (cond
             ,@(loop for v in variants
                     when (variant-fits-p v)
                       collect `((and ,@(variant-cond-guards v)) t))
             (t nil))))))

  (defun variants-have-cold-exact-p (insn variants)
    "true when VARIANTS has a fitting trapped variant followed by a fitting unconditional variant"
    (let* ((isel::*prove-isa* (insn-isa insn))
           (fit (remove-if-not #'variant-fits-p variants)))
      (loop for tail on fit
            thereis (and (variant-traps-p (car tail))
                         (some (lambda (u) (not (variant-traps-p u))) (cdr tail))))))

  (defun gen-emitter (fn insn variants)
    "(FN insn emit) for INSN's VARIANTS ((cost guards writes assume) ...):
     the first whose guards hold emits (EMIT) or counts its registers -> t;
     none -> nil. A variant under a contract counts itself when it emits
     (*REC-CONTRACT-NATIVES*)"
    (let* ((fields (insn-fields insn)) (isel::*prove-isa* (insn-isa insn))
           ;; the barriers an access with an order of its own asks for (core's order.lisp)
           (ordered (mapcar (lambda (m) (and (/= m 0) `((rec-emit-order ,m)))) (multiple-value-list (insn-ordering insn))))
           (fit (remove-if-not #'variant-fits-p variants)))
      `(defun ,fn (insn emit)
         (declare (type ,*rec-gen-word-type* insn) (ignorable insn))
         (let ((isel::pc *rec-insn-pc*) ,@*rec-statics*
               ,@(mapcar (lambda (f) `(,(first f) (ldb (byte ,(third f) ,(second f)) insn))) fields))
           (declare (type u64 isel::pc ,@(mapcar #'first *rec-statics*))
                    (ignorable isel::pc ,@(mapcar #'first *rec-statics*) ,@(mapcar #'first fields)))
           (cond
             ,@(loop for tail on fit
                     for v = (car tail)
                     for fallback = (and (variant-traps-p v)
                                         (find-if-not #'variant-traps-p (cdr tail)))
                     collect (multiple-value-bind (emit count vars) (gen-variant (third v) (and fallback t))
                               (let ((seeds (remove-if-not #'isel::seed-guard-p (second v)))
                                     (contract (some #'isel::contract-guard-p (second v)))
                                     (mode-pre (gen-variant-mode-prefix v))
                                     (fb-count (when fallback
                                                 (multiple-value-bind (fe fc fv) (gen-variant (third fallback))
                                                   (declare (ignore fe fv))
                                                   fc))))
                                 `((and ,@(variant-cond-guards v))
                                   (if emit
                                       (let ,(mapcar (lambda (v) `(,(car v) 0)) vars)
                                         (declare ,@(mapcar (lambda (v) `(type ,(cdr v) ,(car v))) vars)
                                                  (ignorable ,@(mapcar #'car vars)))
                                         (rec-begin-insn)
                                         ,@(first ordered)
                                         ,@(and contract '((setq *rec-contract-natives* (+ *rec-contract-natives* 1))))
                                         ,@(and (variant-vec-p v) '((rec-vec-begin)))
                                         ,@mode-pre
                                         ,@(if seeds (seeded-emit seeds emit) emit)
                                         ,@(second ordered))
                                       (progn ,@count ,@fb-count))
                                   t))))
             (t nil))))))

  (defun gen-cold-emitter (fn insn variants)
    "(FN insn) for INSN's unconditional fallback variants emitted in the block's cold end -> t, or nil"
    (let* ((fields (insn-fields insn)) (isel::*prove-isa* (insn-isa insn))
           (ordered (mapcar (lambda (m) (and (/= m 0) `((rec-emit-order ,m)))) (multiple-value-list (insn-ordering insn))))
           (uncond (remove-if #'variant-traps-p (remove-if-not #'variant-fits-p variants))))
      `(defun ,fn (insn)
         (declare (type ,*rec-gen-word-type* insn) (ignorable insn))
         (let ((isel::pc *rec-insn-pc*) ,@*rec-statics*
               ,@(mapcar (lambda (f) `(,(first f) (ldb (byte ,(third f) ,(second f)) insn))) fields))
           (declare (type u64 isel::pc ,@(mapcar #'first *rec-statics*))
                    (ignorable isel::pc ,@(mapcar #'first *rec-statics*) ,@(mapcar #'first fields)))
           (cond
             ,@(loop for v in uncond
                     collect (multiple-value-bind (emit count vars) (gen-variant (third v))
                               (declare (ignore count))
                               (let ((seeds (remove-if-not #'isel::seed-guard-p (second v)))
                                     (mode-pre (gen-variant-mode-prefix v)))
                                 `((and ,@(variant-cond-guards v))
                                   (let ,(mapcar (lambda (v) `(,(car v) 0)) vars)
                                     (declare ,@(mapcar (lambda (v) `(type ,(cdr v) ,(car v))) vars)
                                              (ignorable ,@(mapcar #'car vars)))
                                     (rec-begin-insn)
                                     ,@(first ordered)
                                     ,@(and (variant-vec-p v) '((rec-vec-begin)))
                                     ,@mode-pre
                                     ,@(if seeds (seeded-emit seeds emit) emit)
                                     ,@(second ordered))
                                   t))))
             (t nil)))))))

;;; ---- an emitter that runs out of scratch registers -----------------------------------------------------------
;;; An emitter takes at most what the count above says (tests/rec/needs.lisp checks each guest's), so one that asks for a
;;; register while every one is held means that a count fell short. A register still held must not be given out, and
;;; the run need not end: (with-rec-undo SAY FORM) runs FORM, an emitter's call (true: its code is written), and where
;;; REC-SCRATCH-EXHAUSTED noted such a request puts back what an emitter changes of its block's state, says the
;;; instruction once by name (SAY, DEFINE-REC-REFUSED's), counts it and is false: the glue then interprets it as one
;;; with no plan. The dispatch of a guest's emitters is so made (guest.lisp's P-NATIVE, mips.lisp's,
;;; a32.lisp's), and what writes more around it (P-GUARDED-NATIVE, the condition before the instruction) has one of its
;;; own, which takes the whole back: the inner one only says that it failed. In an ahead-of-time function's frame the
;;; request stops the run, a build's, as in a glue's own code: a load there may already have taken back the store
;;; before the instruction (emitx86.lisp, REC-X86-CTX-ACCESS).

(defmacro define-rec-undo (&rest vars)
  "*REC-UNDO*'s state: (rec-undo-save) keeps VARS ((name type) ...), (rec-undo-load) puts them back; one that a host
   layer of this build does not have is left out"
  (let ((vs (loop for (v type) in vars
                  when (boundp v)
                    collect (list v type (intern (format nil "*REC-UNDO-~A" (subseq (symbol-name v) 5)) :rec)))))
    `(progn
       (declaim ,@(mapcar (lambda (v) `(type ,(second v) ,(third v))) vs))
       (define-tls ,@(mapcar #'third vs))
       ,@(mapcar (lambda (v) `(defparameter ,(third v) 0)) vs)
       (defun rec-undo-save ()
         (setq *rec-undo* 1 *rec-overrun* 0 ,@(loop for v in vs append (list (third v) (first v))))
         nil)
       (defun rec-undo-load ()
         (setq *rec-undo* 0 ,@(loop for v in vs append (list (first v) (third v))))
         ;; its temporaries are free, as before the instruction
         (rec-begin-insn)
         nil))))

(define-rec-undo
  ;; the code, its aliases not stored yet, its pool, the cold stubs, FP mode state, an object's relocations
  (*rec-pos* u32) (*rec-dirty* u64) (*rec-vdirty* u32) (*rec-npool* u32) (*rec-nfix* u32) (*rec-scold-n* u32)
  (*rec-tcold-n* u32) (*rec-fp-cur-word* u32)
  (*rec-aot-nrel* u32)
  (*rec-store-pending* u8)
  ;; what the block's end reads of a branch
  (*rec-npc-set* u8) (*rec-writes-npc* u8) (*rec-no-sync* u8) (*rec-two-ways* u8)
  ;; the counts of what was written
  (*rec-field-commits* u64) (*rec-field-dead* u64) (*rec-contract-natives* u64))

(defmacro define-rec-refused (name isa)
  "(NAME ix): say, once an instruction, that the emitter of ISA's instruction IX (its decoder's index) was taken
   back (WITH-REC-UNDO)"
  (let* ((insns (isa-insn-list isa)) (said (intern (format nil "*~A-SAID*" (symbol-name name)) :rec))
         (n (max 1 (length insns)))) ; a machine's CPU may have none of a set (T32), and C has no empty array
    `(progn
       (declaim (type (simple-array u8 (,n)) ,said))
       (defparameter ,said (make-array ,n :element-type '(unsigned-byte 8) :initial-element 0))
       (defun ,name (ix)
         (declare (type u32 ix))
         (when (= (aref ,said ix) 0)
           (setf (aref ,said ix) 1)
           (host-write-string ,(format nil "rec: ~(~A~) " isa))
           (host-write-string
            (case ix
              ,@(loop for i in insns collect `(,(insn-index i) ,(string-downcase (symbol-name (insn-name i)))))
              (t "?")))
           (host-write-string " at ") (host-write-hex *rec-insn-pc* 16)
           (rec-say-overrun *rec-overrun*)
           (host-write-string ": interpreted")
           (host-newline))
         nil))))

(defmacro with-rec-undo (say form)
  "FORM, an emitter's call, taken back where it ran out of scratch registers (the section's header), and then SAY
   ((REFUSED ix), DEFINE-REC-REFUSED's) -> did it write the instruction?"
  `(let ((outer *rec-undo*) (written nil))
     (declare (type u8 outer))
     (when (and (= outer 0) (= *rec-aot-frame* 0)) (rec-undo-save))
     (setq written ,form)
     (cond ((= outer 1) (and written (= *rec-overrun* 0)))
           ((= *rec-overrun* 0) (setq *rec-undo* 0) written)
           (t (rec-undo-load)
              (setq *rec-overruns* (wrap 64 (+ *rec-overruns* 1)))
              ,say
              (setq *rec-overrun* 0)
              nil))))
