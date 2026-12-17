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
;;;;                       displacement, the instruction's offset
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

  ;; A glue that runs a variant's code inside an access of its own (a MIPS load's plans, mips.lisp: the
  ;; machine's map tests each read, and the access's one way out to the interpreter) binds these two while
  ;; GEN-EMITTER writes the emitter; else they are the defaults below.
  (defvar *gen-trap-join* 'rec-trap-join
    "the function (SLOW INSN) a variant with trap conditions ends with, its interpreter's way (emit.lisp's
     REC-TRAP-JOIN)")
  (defvar *gen-mem-read* 'rec-x86-mem
    "the function (FORM REG ADDR VVVV IMM) a form that reads guest memory at the address in register ADDR is
     written with (emitx86.lisp's REC-X86-MEM); a store's form is always REC-X86-MEM's")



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
              (funcall emit `(setq ,target (rec-dest-avoiding ,w 255 255 255 255 ,mask)))
              (funcall emit `(rec-mov ,target ,from)))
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

  (defun pool-leaf-p (p kind)
    "a 128-bit static leaf: a value of the block's constant pool, loaded
     into a register or read where it lies (MEM-LEAF-P)"
    (and (eq (car p) :leaf) (eq kind :v128)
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
        (weight-order (loop for c in (cddddr p) for k in (fourth p)
                            collect (multiple-value-list (plan-temps c k *operand-order*))))
        (loop for i below (length (cddddr p)) collect i)))

  (defmacro with-operand-order ((order) &body body)
    "BODY with the operands computed in ORDER (*OPERAND-ORDER*), and isel's walks of the plans in it"
    `(let* ((*operand-order* ,order) (isel::*walk-order* (and *operand-order* #'operand-order)))
       ,@body))



  (defvar *plan-temps-memo* nil
    "eq hash table memoizing PLAN-TEMPS within a single *OPERAND-ORDER*")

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

  (defun plan-temps-1 (plan kind class memo)
    "-> the most scratch registers of CLASS PLAN (a value of KIND) holds at once,
     and how many its result holds (0 or 1), memoized in MEMO"
    (cond ((or (null plan) (eq (car plan) :call)) (values 0 0))
          ((eq (car plan) :leaf) (if (and (eq kind class) (not (mem-leaf-p plan))) (values 1 1) (values 0 0)))
          (t (let ((hit (assoc (cons kind class) (gethash plan memo) :test #'equal)))
               (if hit
                   (values (cadr hit) (cddr hit))
                   (multiple-value-bind (r1 r2)
                       (if (eq (car plan) :static)
                           (let ((a (plan-temps-1 (third plan) kind class memo))
                                 (b (plan-temps-1 (fourth plan) kind class memo)))
                             (values (max a b) (if (eq kind class) 1 0)))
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
                             ;; operand (one when it has none), its operands' general registers free after them,
                             ;; the result in one of those
                             (when (and (consp (second plan)) (member (car (second plan)) '(:xmm :fpflags)))
                               (return-from plan-temps-1
                                 (if (eq class :v128)
                                     (values (max need (max 1 (count-if #'identity (getf (tile-of (second plan)) :widths)))) 0)
                                     (values (max need held 1) (if (eq kind class) 1 0)))))
                             (let ((vbounce (if (eq class :v128) (non-evex-vec-bounce-count plan) 0)))
                             (cond ((not (eq kind class)) (values (max need (+ held vbounce)) 0))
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
                                   (t (values (max need (+ held 1 vbounce)) 1))))))
                     (push (cons (cons kind class) (cons r1 r2)) (gethash plan memo))
                     (values r1 r2)))))))


  (defun plan-temps (plan kind &optional (class :i64))
    "-> the most scratch registers of CLASS (:i64 the general ones, :v128
     the XMM ones) PLAN (a value of KIND) holds at once, and how many its
     result holds (0 or 1). A form's operands are computed in the order
     *OPERAND-ORDER* gives, each holding its register until the form reads
     it (then rec-temp-free, rec-vtemp-free); the result is taken after them"
    (if *plan-temps-memo*
        (plan-temps-1 plan kind class *plan-temps-memo*)
        (let ((*plan-temps-memo* (make-hash-table :test 'eq)))
          (plan-temps-1 plan kind class *plan-temps-memo*))))


  (defun then-write-p (w) (member (caar w) '(:gpr-then :word-then)))

  (defun plan-kind (target plan)
    "the kind of the value PLAN computes for TARGET: :effect for a store,
     :call for a defcall, :i64 for a (:call-arg ...) or (:gpr-then n),
     the plan's own for a form, else by the target's width where a guest
     is known (GEN-EMITTER binds isel's *prove-isa*)"
    (cond ((eq (car target) :store) :effect)
          ((eq (car target) :call) :call)
          ((eq (car target) :call-arg) :i64)
          ((member (car target) '(:gpr-then :word :word-then)) :i64)
          ((and plan (eq (car plan) :op)) (third plan))
          (isel::*prove-isa* (isel::write-kind target))
          (t :i64)))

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
        (multiple-value-bind (n h) (plan-temps (cdr w) (plan-kind (car w) (cdr w)) class)
          (setq need (max need (+ held n)) held (+ held h))))
      ;; the others' results stay taken (a temporary is dead at the
      ;; instruction's end only)
      (dolist (w then need)
        (multiple-value-bind (n h) (plan-temps (cdr w) :i64 class)
          (setq need (max need (+ held n)))
          (unless (eq (caar w) :word-then) (setq held (+ held h)))))))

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
      ((:gpr :gpr-then) (list :reg (second target)))
      ((:word :word-then) (list :word (second target)))
      (:slot (list :slot (second target)))
      (:fpr (list :fpr (second target)))
      (:rf (list :rf (second target) (third target)))
      (t nil)))

  (defun writes-slot-reads (writes)
    "the state slots WRITES' plans read ((:slot name) anywhere in them), each once"
    (let ((out nil))
      (labels ((walk (x)
                 (cond ((atom x))
                       ((and (eq (car x) :slot) (consp (cdr x)) (symbolp (second x)) (null (cddr x)))
                        (pushnew (second x) out))
                       (t (walk (car x)) (walk (cdr x))))))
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

  (defvar *shared-temps-trace* nil
    "nil, or a cons whose car SHARED-TEMPS pushes, for each node it walks, the most registers held while
     the node is computed: the live counts whose largest is the peak (spillsat.lisp reads them)")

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
           (ids (isel::plan-id-table (mapcar #'cdr writes)))
           (left (make-hash-table :test 'equal))
           (shared (make-hash-table :test 'equal))
           (kept (make-hash-table :test 'equal)))
      (flet ((kkey (k p) (cons k (gethash p ids))))
        (dolist (e uses)
          (let ((kk (kkey (caar e) (cdar e))))
            (setf (gethash kk left) (cdr e))
            (when (> (cdr e) 1) (setf (gethash kk shared) t))))
        (dolist (w writes)
          (setf (gethash (kkey (cdr (assoc (car w) kinds :test #'equal)) (cdr w)) kept) t))
        (labels ((take (n) (incf live n) (setq peak (max peak live) most (max most live)))
                 (last-p (kk)
                   "count an occurrence of KK -> is it the last (its reader frees the register)?"
                   (let ((rem (1- (gethash kk left 0))))
                     (setf (gethash kk left) rem)
                     (when (or (> isel::*walk-static* 0)
                               ;; a form that has not run yet got it from an operand before this one
                               (and (= rem 0) (some (lambda (f) (member kk (car f) :test #'equal)) frames)))
                       (setf (gethash kk kept) t))
                     (prog1 (and (= rem 0) (not (gethash kk kept)))
                       (when frames (push kk (car (first frames))))))))
          (isel::walk-shared
           writes (lambda (target) (cdr (assoc target kinds :test #'equal)))
           (lambda (p kind first args)
             ;; -> the registers of CLASS this value's reader frees after it
             (let ((kk (kkey kind p)))
               (setq most live)
               ;; the form has run: nothing holds its operands for it any more
               (when (and first (not (eq first :static)) (not (eq (car p) :leaf))) (pop frames))
               (prog1
                (cond ((eq first :static)
                       ;; its register is a branch's: freed by its reader only if either's would be
                       (if (eq kind class) (min (or (first args) 1) (or (second args) 1)) 0))
                      ((not (eq kind class))
                       (unless (or (eq (car p) :leaf) (null first))
                         (let ((vbounce (if (eq class :v128) (non-evex-vec-bounce-count p) 0)))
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
                (when *shared-temps-trace* (push most (car *shared-temps-trace*))))))
           nil
           ;; a form's operands are read when it runs: what they gave it is held till then
           (lambda (p kind) (declare (ignore p kind)) (push (list nil) frames)))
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
    (let ((ids (isel::plan-id-table (mapcar #'cdr writes)))
          (reps (make-hash-table :test 'equal)))
      (labels ((counted (p kind counts key)
                 (if (pool-leaf-p p kind) counts (count-bump counts key)))
               (operands (p seen counts)
                 (dolist (o (isel::ordered-operands p) (values seen counts))
                   (multiple-value-bind (s c) (walk (second o) (third o) seen counts)
                     (setq seen s counts c))))
               (walk (p kind seen counts)
                 "-> the subplans met on this path so far, and the counts"
                 (cond ((or (null p) (eq (car p) :call)) (values seen counts))
                       ((eq (car p) :static)
                        ;; after the choice only what was met before it is known (WALK-SHARED)
                        (multiple-value-bind (sa a) (walk (third p) kind seen counts)
                          (declare (ignore sa))
                          (multiple-value-bind (sb b) (walk (fourth p) kind seen counts)
                            (declare (ignore sb))
                            (values seen (count-max a b)))))
                       ((not (member kind '(:i64 :v128 :k64)))
                        (if (eq (car p) :leaf) (values seen counts) (operands p seen counts)))
                       (t
                        (let ((kk (cons kind (gethash p ids))))
                          (unless (gethash kk reps) (setf (gethash kk reps) (cons kind p)))
                          (if (member kk seen :test #'equal)
                              (values seen (counted p kind counts kk))
                              (multiple-value-bind (s c) (if (eq (car p) :leaf) (values seen counts) (operands p seen counts))
                                (values (cons kk s) (counted p kind c kk)))))))))
        (let ((seen nil) (counts nil))
          (dolist (w (isel::write-order writes)
                     (mapcar (lambda (e) (cons (gethash (car e) reps) (cdr e))) counts))
            (multiple-value-bind (s c) (walk (cdr w) (funcall kind-of (car w)) seen counts)
              (setq seen s counts c)))))))

  (defun variant-share-need (writes)
    "the subplans WRITES' plans repeat, for GEN-PLAN to compute each once
     ((:share :uses ((key . occurrences) ...) :defs nil :temps n :vtemps n
     :values n :loads n), KEY (kind . subplan); the scratch registers the
     shared plans hold at once (SHARED-TEMPS) and the pool values and reads
     of them), or nil: nothing repeats, or a plan has a result in an implicit register
     (GEN-STEPS takes its operands' registers), or a write is left out
     under a static test"
    (let* ((writes (writes-pool-operands writes))
           (kinds (mapcar (lambda (w) (cons (car w) (plan-kind (car w) (cdr w)))) writes))
           (uses (path-uses writes (lambda (target) (cdr (assoc target kinds :test #'equal))))))
      (and (some (lambda (e) (> (cdr e) 1)) uses)
           ;; a write left out under a static test (PLAN-SAME): what it computes is not always there
           (notany (lambda (w)
                     (and (not (eq (car (car w)) :store))
                          (let ((same (plan-same (cdr w) (car w)))) (and same (not (eq same t))))))
                   writes)
           (notany (lambda (w) (> (plan-count (cdr w) (lambda (p kind)
                                                        (declare (ignore kind))
                                                        (and (eq (car p) :op) (implicit-result-p (second p)))))
                                  0))
                   writes)
           (let ((temps (shared-temps writes kinds uses :i64)) (vtemps (shared-temps writes kinds uses :v128))
                 (values nil) (loads 0))
             ;; the pool's values it reads: a read each time a form that is emitted has one
             (isel::walk-shared writes (lambda (target) (cdr (assoc target kinds :test #'equal)))
                                (lambda (p kind first args)
                                  (declare (ignore first args))
                                  (when (pool-leaf-p p kind)
                                    (incf loads)
                                    (pushnew (pool-leaf-value p) values :test #'equal))
                                  nil))
             (list :share :uses uses :defs nil :temps temps :vtemps vtemps
                         :values (length values) :loads loads)))))

  (defun variant-share (writes)
    "VARIANT-SHARE-NEED of WRITES when the plans so shared fit the scratch
     registers and an instruction's share of the pool, else nil: the
     variant is then emitted as trees, if those fit"
    (let ((share (variant-share-need writes)))
      (and share
           (<= (getf (cdr share) :temps) +rec-nscratch+) (<= (getf (cdr share) :vtemps) +rec-nvscratch+)
           (<= (getf (cdr share) :values) +rec-pool-insn+) (<= (getf (cdr share) :loads) +rec-pool-insn-loads+)
           share)))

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
    (and (member (car key) '(:i64 :v128)) (not (eq (car (cdr key)) :leaf))
         (not (member key roots :test #'equal))))

  (defun spill-operand-p (child kind roots first)
    "under the spill's second level, is form operand CHILD, a value of KIND (FIRST nil when it is a
     subplan read again), one stored as soon as it is computed and loaded back for its form, when it is
     not the form's last operand computed? A general or XMM register's value, computed here: not a leaf,
     a pool operand, a value read again (loaded where it is read) or a write's result (held)"
    (and (member kind '(:i64 :v128)) first (not (eq first :static))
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
                         (incf (fifth f))
                         (setq depth (1+ depth) deepest (max deepest depth))
                         (when (eq kind class)
                           (decf live r)
                           (incf (fourth f) r))))))
                 (value (p kind first args)
                   (let ((kk (kkey kind p)))
                     (cond ((eq first :static) (if (eq kind class) (min (or (first args) 1) (or (second args) 1)) 0))
                           ((not (eq kind class))
                            (unless (or (member (car p) '(:leaf :call)) (null first))
                              (let ((vb (cond ((not (eq class :v128)) 0)
                                              ;; a scalar float form on general registers: an XMM
                                              ;; register per float operand while it runs (XMM-NODE)
                                              ((and (consp (second p)) (member (car (second p)) '(:xmm :fpflags)))
                                               (max 1 (count-if #'identity (getf (tile-of (second p)) :widths))))
                                              (t (non-evex-vec-bounce-count p)))))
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
    (let ((order nil))
      (isel::walk-shared writes (lambda (target) (cdr (assoc target kinds :test #'equal)))
                         (lambda (p kind first args)
                           (declare (ignore args))
                           (let ((e (and first (not (eq first :static))
                                         (assoc (cons kind p) uses :test #'equal))))
                             (when (and e (> (cdr e) 1) (spill-key-p (car e) roots)
                                        (not (member (car e) order :test #'equal)))
                               (push (car e) order)))
                           nil)
                         nil nil)
      (nreverse order)))

  (defun spill-needs (writes kinds uses keys)
    "(general XMM): the scratch registers WRITES' shared plans hold at once with KEYS kept in the spill
     area, each read again as a value of its own (SHARED-TEMPS)"
    (let ((u (mapcar (lambda (e) (if (member (car e) keys :test #'equal) (cons (car e) 1) e)) uses)))
      (list (shared-temps writes kinds u :i64) (shared-temps writes kinds u :v128))))

  (defun spill-select (writes kinds uses roots &optional (ncap +rec-nscratch+) (vcap +rec-nvscratch+))
    "-> the fewest of WRITES' repeated subplans (SPILL-ORDER), the ones computed first first, that kept in
     the spill area let the rest of their shared plans fit the scratch registers (NCAP general, VCAP
     XMM), and what the plans then hold, general and XMM (SPILL-NEEDS), and t; nil, what they hold with
     all of them kept there, and nil when even that does not fit"
    (let ((order (spill-order writes kinds uses roots)))
      (labels ((needs (k) (spill-needs writes kinds uses (subseq order 0 k)))
               (fits (n) (and (<= (first n) ncap) (<= (second n) vcap))))
        (let ((all (needs (length order))))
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

  (defun spill-trace (writes kinds uses keys class)
    "the counts of CLASS registers WRITES' plans hold at each node, KEYS kept in the spill area: a vector"
    (let ((*shared-temps-trace* (list nil)))
      (let ((u (mapcar (lambda (e) (if (member (car e) keys :test #'equal) (cons (car e) 1) e)) uses)))
        (shared-temps writes kinds u class))
      (coerce (reverse (car *shared-temps-trace*)) 'vector)))

  (defun spill-problem (writes kinds uses roots)
    "-> (:order keys :base ((class . counts) ...) :delta ((class . (counts-of-each-key ...)) ...)), or nil
     when the nodes walked differ with the keys held"
    (let* ((order (spill-order writes kinds uses roots))
           (base nil) (delta nil))
      (dolist (class '(:i64 :v128) (list :order order :base (nreverse base) :delta (nreverse delta)))
        (let ((b (spill-trace writes kinds uses order class)) (ds nil))
          (dolist (k order)
            (let ((h (spill-trace writes kinds uses (remove k order :test #'equal) class)))
              (unless (= (length h) (length b)) (return-from spill-problem nil))
              (let ((d (make-array (length b))))
                (dotimes (i (length b)) (setf (svref d i) (- (svref h i) (svref b i))))
                (push d ds))))
          (push (cons class b) base)
          (push (cons class (nreverse ds)) delta)))))

  (defun spill-value-name (i) (intern (format nil "K~D" i) :keyword))

  (defun spill-key-file (key) (if (eq (car key) :v128) :v128 :i64))

  (defun spill-solve (problem ncap vcap &key (ordered t) prices)
    "-> PROBLEM's keys SOLVE-PLACEMENT-SAT keeps in the spill area with NCAP general and VCAP XMM scratch
     registers, and t; nil and nil when none fits. ORDERED: SPILL-SELECT's order as ordering constraints (a
     key is kept there only when the one computed before it is). PRICES, one for each key in that order: the
     cost of keeping it there; else each costs 1. Of two sets of one price, the solver's answer is the same
     each time (satcore's steps are deterministic)"
    (let* ((order (getf problem :order))
           (names (loop for i below (length order) collect (spill-value-name i)))
           (regs (lambda (n) (loop for i below (max 1 n) collect (spill-value-name i))))
           (model (isel:make-host-file-model
                   :name :spill
                   :files (list (isel:make-regfile-spec :name :i64 :width 64 :regs (funcall regs ncap) :roles '((:i64 . 0)))
                                (isel:make-regfile-spec :name :v128 :width 128 :regs (funcall regs vcap) :roles '((:v128 . 0))))
                   :spill-cost 1))
           (profiles (loop for k in order for nm in names for i from 0
                           collect (isel:make-guest-reg-profile :name nm :width (if (eq (spill-key-file k) :v128) 128 64)
                                                                :uses (list (cons (spill-key-file k)
                                                                                  (if prices (nth i prices) 1))))))
           (points nil)
           (seen (make-hash-table :test 'equal)))
      (dolist (class '(:i64 :v128))
        (let ((b (cdr (assoc class (getf problem :base))))
              (ds (cdr (assoc class (getf problem :delta))))
              (cap (if (eq class :i64) ncap vcap)))
          (dotimes (i (length b))
            (let ((pt (list :cap (- cap (svref b i))
                            :terms (loop for k in order for nm in names for d in ds
                                         unless (= (svref d i) 0) collect (list* nm (spill-key-file k) (svref d i))))))
              (unless (or (gethash pt seen) (and (null (getf pt :terms)) (>= (getf pt :cap) 0)))
                (setf (gethash pt seen) t)
                (push pt points))))))
      (let ((r (isel:solve-placement-sat model profiles :points (nreverse points) :order (and ordered names))))
        (if r
            (values (loop for k in order for nm in names
                          when (eq (getf (find nm (getf r :assignments) :key (lambda (a) (getf a :name))) :file) :spill)
                            collect k)
                    t)
            (values nil nil)))))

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
    (let ((out nil) (roots (mapcar #'cdr writes)))
      (isel::walk-shared
       writes (lambda (target) (cdr (assoc target kinds :test #'equal)))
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
    (let ((reads (plan-tied-reads writes kinds)))
      (mapcar (lambda (k)
                (count-if #'cdr (butlast (remove-if-not (lambda (r) (equal (car r) k)) reads))))
              keys)))

  (defun spill-key-cost (key uses copies)
    "the price of KEY kept in the spill area over its price held in a register: its store and loads
     (SPILL-KEY-PRICE) less the COPIES of it that tied forms take in a register (COPY-UNITS each), which the
     spill area does not need (each read loads a register of its own); at least 1"
    (max 1 (- (spill-key-price (car key) (cdr (assoc key uses :test #'equal)))
              (* copies (copy-units (car key))))))

  (defun spill-choose (writes kinds uses roots &optional (ncap +rec-nscratch+) (vcap +rec-nvscratch+))
    "the repeated subplans of WRITES (SPILL-ORDER) kept in the spill area so that the rest fit NCAP general and
     VCAP XMM scratch registers, at the least price (SPILL-KEY-COST: a store and a load for each read again,
     less the tied copies a register would cost), any set of them: the exact placement (SPILL-SOLVE) -> the
     keys, the needs (general XMM), and t; else
     SPILL-SELECT's answer (no problem, as when the nodes walked differ with the keys held; no set fits; or
     the counts do not confirm the solver's set). With none kept there fitting, no problem is built"
    (let* ((order (spill-order writes kinds uses roots))
           (none (spill-needs writes kinds uses nil))
           (fits (lambda (n) (and (<= (first n) ncap) (<= (second n) vcap)))))
      (if (funcall fits none)
          (values nil (first none) (second none) t)
          (let* ((problem (spill-problem writes kinds uses roots))
                 (prices (mapcar (lambda (k c) (spill-key-cost k uses c))
                                 order (spill-tied-copies writes kinds order))))
            (multiple-value-bind (keys ok) (if problem
                                               (spill-solve problem ncap vcap :ordered nil :prices prices)
                                               (values nil nil))
              (let ((n (and ok (spill-needs writes kinds uses keys))))
                (if (and n (funcall fits n))
                    (values keys (first n) (second n) t)
                    (spill-select writes kinds uses roots ncap vcap))))))))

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
                       (loop for (v . n) in reads when (> n 1) collect v)))
             (loads (if consts (length reads) total-reads))
             (shared (count-if (lambda (e) (and (> (cdr e) 1) (spill-key-p (car e) roots))) uses))
             (opbase (+ (length consts) shared)))
        (when (= level 0)
          ;; the shared plans as VARIANT-SHARE-NEED holds them, every repeated subplan in its register,
          ;; only the pool's values copied: what keeps them from fitting is the pool's reads alone
          (return-from variant-spill-need
            (let ((sh (and consts (variant-share-need writes))))
              (and sh
                   (list :share :uses (getf (cdr sh) :uses) :defs nil :spill 0 :roots roots :consts consts
                         :next (length consts) :opbase (length consts) :opnext (length consts)
                         :temps (getf (cdr sh) :temps) :vtemps (max (getf (cdr sh) :vtemps) (if consts 1 0))
                         :ktemps (shared-temps writes kinds uses :k64)
                         :values (length reads) :loads loads :slots (length consts))))))
        (when (= level 1)
          ;; only as many repeated subplans as the registers need kept in the spill area, the others
          ;; held in their registers as the shared plans hold them
          (return-from variant-spill-need
            (multiple-value-bind (keys temps vtemps fit) (spill-choose writes kinds uses roots)
              (let ((n (+ (length consts) (length keys))))
                (list :share :uses uses :defs nil :spill 1 :spill-keys keys :roots roots :consts consts
                      :next (length consts) :opbase n :opnext n
                      :temps temps :vtemps (max vtemps (if consts 1 0))
                      :ktemps (shared-temps writes kinds uses :k64)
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
                  :ktemps (shared-temps writes kinds uses :k64)
                  :values (length reads) :loads loads :slots (+ opbase deep)))))))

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
    (dolist (level '(0 1 2) nil)
      (let ((sp (variant-spill-need writes level)))
        (when (spill-fits-p sp) (return sp)))))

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
                                          (let ((*plan-temps-memo* (make-hash-table :test 'eq)))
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
    (and variants (notany #'variant-fits-p variants)
         (let* ((needs (mapcar #'variant-needs variants))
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
    (multiple-value-bind (order ordered) (writes-order writes)
      (with-operand-order (order) (variant-ops-1 ordered))))

  (defun variant-ops-1 (writes)
    "VARIANT-OPS in the operand order bound"
    (let ((plan (writes-plan writes))
          (pw (writes-pool-operands writes)))
      (if (member plan '(nil :none))
          (mapcan (lambda (w) (isel::plan-ops (cdr w))) (isel::write-order pw))
          (let ((kinds (mapcar (lambda (w) (cons (car w) (plan-kind (car w) (cdr w)))) pw)))
            (isel::writes-ops pw (lambda (target) (cdr (assoc target kinds :test #'equal))))))))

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

  (defun gen-variant (writes)
    "-> the forms that emit the variant's WRITES ((target . plan) ...), the
     forms that count its registers, and its variables, its operands in
     WRITES-ORDER's order. A (:gpr-then n) write (a VR4300's high half from
     its new low half: src/isel/mipsi386.lisp) is planned and committed
     after the others' commits"
    (multiple-value-bind (order ordered) (writes-order writes)
      (with-operand-order (order) (gen-variant-1 ordered))))

  (defun gen-variant-1 (writes)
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
           (share (let ((plan (writes-plan writes))) (if (eq plan :none) nil plan)))
           ;; a trap condition (isel's (:trap) write): its value's register once its plan ran,
           ;; and where its test's jump to the interpreter's way is
           (trap (and (find :trap writes :key #'caar) t)) (trap-root nil) (trap-tested nil)
           (slow (and trap (gensym "SLOW")))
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
                 (let* ((target (car w)) (plan (cdr w)) (kind (plan-kind target plan)) (effect (eq kind :effect))
                        (same (and (not effect) (plan-same plan target))))
                   (unless (eq same t)
                     (multiple-value-bind (forms root vs)
                         (gen-plan plan kind
                                   (if single
                                       (if (eq kind :v128) `(rec-vec-want ,(second target)) `(rec-gpr-want ,(second target)))
                                       255)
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
                                          (:slot `((rec-vstate-out (rec-state-off ,(second target)) ,root)))
                                          (:rf (let ((hi (gen-join (second target))))
                                                 (if hi
                                                     `((rec-vjoin-out ,(third target) (rec-file-off ,hi ,(third target)) ,root))
                                                     `((rec-vstate-out (rec-file-off ,(second target) ,(third target)) ,root)))))
                                          (t (error "no emitter for the 128-bit target ~S" target)))
                                        (case (car target)
                                          ((:gpr :gpr-then) `((rec-gpr-out ,(second target) ,root)))
                                          ;; a 32-bit word of a guest register wider than the host's (spui386.lisp)
                                          ((:word :word-then) `((rec-word-out ,(second target) ,root)))
                                          (:slot `((rec-state-out (rec-state-off ,(second target)) ,(third target) ,root)))
                                          (:field `((rec-state-field-out (rec-state-off ,(second target)) ,(third target)
                                                                         ,(fourth target) ,root ,(if (cc-root-p plan) 1 0))))
                                          (:fpr `((rec-state-out (rec-fpr-off ,(second target)) 64 ,root)))
                                          (:rf `((rec-state-out (rec-file-off ,(second target) ,(third target))
                                                                (rec-file-width ,(second target)) ,root)))
                                          (:keep `((rec-keep ,(second target) ,root)))
                                          (:store nil)
                                          ;; no place: its value is tested (below)
                                          (:trap (setq trap-root root) nil)
                                          (t (error "no emitter for the target ~S" target)))))))
                         (if (and (not no-commit) (then-write-p w))
                             ;; after every other commit: its plan reads them
                             (let ((out (if (eq (car target) :word-then)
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
                                   (rec-spill-const ,slot (ldb (byte 64 64) ,c) (ldb (byte 64 0) ,c)))
                           emit))))
        (dolist (w (if early (cons (find :trap order :key #'caar) (remove :trap order :key #'caar)) order))
          ;; the trap conditions are tested once every value is computed, before the first store; first,
          ;; where a host form would trap itself (EARLY), and their register is free again then
          (when (and trap (eq (caar w) :store) (not trap-tested))
            (push `(setq ,slow (rec-trap-check ,trap-root)) emit)
            (setq trap-tested t))
          (emit-write w)
          (when (and early (eq (caar w) :trap))
            (push `(setq ,slow (rec-trap-check ,trap-root)) emit)
            (push `(rec-temp-free ,trap-root 255) emit)
            (setq trap-tested t))))
      (let* ((gprs (remove-duplicates
                    (append (loop for w in writes
                                  when (and (member (caar w) '(:gpr :gpr-then)) (eq (plan-kind (car w) (cdr w)) :i64))
                                    collect (second (car w))
                                  when (and (eq (caar w) :rf) (gen-join (second (car w)))) collect (third (car w)))
                            (mapcan (lambda (w) (plan-gprs (cdr w) (plan-kind (car w) (cdr w)) :i64)) writes))))
             (vreads (remove-duplicates
                      (mapcan (lambda (w) (plan-gprs (cdr w) (plan-kind (car w) (cdr w)) :v128)) writes)))
             (vwrites (remove-duplicates
                       (loop for w in writes
                             when (and (eq (caar w) :gpr) (eq (plan-kind (car w) (cdr w)) :v128))
                               collect (second (car w)))))
             (vgprs (remove-duplicates (append vwrites vreads))))
        ;; a variant with no store: the test after its last plan
        (when (and trap (not trap-tested))
          (push `(setq ,slow (rec-trap-check ,trap-root)) emit))
        (when trap (setq vars (append vars (list (cons slow 'u32)))))
        (values (append (and trap '((rec-trap-begin)))
                        (nreverse emit) (nreverse commit)
                        (and calls '((rec-call-result-free)))
                        ;; the space's write hook, once the instruction's writes are in the state
                        (and (> stores 0) '((rec-space-store-check)))
                        ;; the interpreter's way, where the trap conditions' test jumps
                        (and trap `((,*gen-trap-join* ,slow insn))))
                `(,@(and trap '((setq *rec-two-ways* 1)))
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
                                (mapcar (lambda (g) `(rec-vwrite ,g)) vwrites))))
                vars))))

  (defun cc-root-p (plan)
    "is PLAN's result a SETcc's (0 or 1)?"
    (and (consp plan) (eq (car plan) :op) (consp (second plan)) (eq (car (second plan)) :cc)
         (= (length (fourth plan)) 2)))

  (defun variant-vec-p (variant)
    "does the variant use XMM or opmask registers or a declared space (vec.lisp's state)?"
    (let ((writes (writes-pool-operands (third variant))))
      (or (> (writes-temps writes :v128) 0)
          (> (writes-temps writes :k64) 0)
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

  (defun writes-order (writes)
    "-> the first operand order of *OPERAND-ORDERS* and write order of
     WRITE-ORDERS in which WRITES' plans fit the registers and the pool
     shared or as trees, else the first in which they fit with the spill
     area (WRITES-PLAN), the writes in that order, and t; nil, WRITES and
     nil when none does. An order that needs no spill is taken over an
     earlier one that does: what fits so is emitted as before the spill"
    (dolist (spill '(nil t) (values nil writes nil))
      (dolist (ws (write-orders writes))
        (dolist (o *operand-orders*)
          (when (with-operand-order (o)
                  (let ((*plan-temps-memo* (make-hash-table :test 'eq)))
                    (if spill
                        (variant-spill ws)
                        (or (variant-share ws) (writes-trees-fit-p ws)))))
            (return-from writes-order (values o ws t)))))))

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
     with no such choice is PLAN's own, a part met again is taken once"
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
                                           (if (and (eq a (third p)) (eq b (fourth p))) p (list :static (second p) a b))))
                                     (let ((ops (mapcar #'take (cddddr p))))
                                       (cond ((some #'null ops) none)
                                             ((every #'eq ops (cddddr p)) p)
                                             (t (list* (first p) (second p) (third p) (fourth p) ops)))))))))))
        (let ((r (take plan))) (if (eq r none) nil r)))))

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

  (defun variant-fits-p (variant)
    "do the variant's plans fit in some order (WRITES-ORDER)?"
    (multiple-value-bind (order writes fits) (writes-order (third variant))
      (declare (ignore order writes))
      fits))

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
     subplans computed once fit, else nil (as trees) when the trees fit, else VARIANT-SPILL's (vec.lisp's
     spill area) when it fits; :none when nothing does"
    (cond ((variant-share writes))
          ((writes-trees-fit-p writes) nil)
          ((variant-spill writes))
          (t :none)))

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
                       collect `((and ,@(mapcar #'gen-guard (remove-if #'isel::seed-guard-p (second v)))) t))
             (t nil))))))

  (defun gen-emitter (fn insn variants)
    "(FN insn emit) for INSN's VARIANTS ((cost guards writes assume) ...):
     the first whose guards hold emits (EMIT) or counts its registers -> t;
     none -> nil. A variant under a contract counts itself when it emits
     (*REC-CONTRACT-NATIVES*)"
    (let ((fields (insn-fields insn)) (isel::*prove-isa* (insn-isa insn)))
      `(defun ,fn (insn emit)
         (declare (type ,*rec-gen-word-type* insn) (ignorable insn))
         (let ((isel::pc *rec-insn-pc*) ,@*rec-statics*
               ,@(mapcar (lambda (f) `(,(first f) (ldb (byte ,(third f) ,(second f)) insn))) fields))
           (declare (type u64 isel::pc ,@(mapcar #'first *rec-statics*))
                    (ignorable isel::pc ,@(mapcar #'first *rec-statics*) ,@(mapcar #'first fields)))
           (cond
             ,@(loop for v in variants
                     when (variant-fits-p v)
                       collect (multiple-value-bind (emit count vars) (gen-variant (third v))
                                 (let ((seeds (remove-if-not #'isel::seed-guard-p (second v)))
                                       (contract (some #'isel::contract-guard-p (second v))))
                                   `((and ,@(mapcar #'gen-guard (remove-if #'isel::seed-guard-p (second v))))
                                     (if emit
                                         (let ,(mapcar (lambda (v) `(,(car v) 0)) vars)
                                           (declare ,@(mapcar (lambda (v) `(type ,(cdr v) ,(car v))) vars)
                                                    (ignorable ,@(mapcar #'car vars)))
                                           (rec-begin-insn)
                                           ,@(and contract '((setq *rec-contract-natives* (+ *rec-contract-natives* 1))))
                                           ,@(and (variant-vec-p v) '((rec-vec-begin)))
                                           ,@(if seeds (seeded-emit seeds emit) emit))
                                         (progn ,@count))
                                     t))))
             (t nil)))))))
