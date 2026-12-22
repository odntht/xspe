;;;; branchsel.lisp - a choice of two values on a host with no select: a flag, a mask, and an exclusive or.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A guest's conditional branch writes its next pc as (if TEST TARGET NEXT), both addresses known when the
;;;; instruction is translated. A host with a select (x86's CMOV, A64's CSEL) covers that with one tile. A host
;;;; with none (the PPU, the UNIVAC 1219: the report on RV32I on the 1219, gap G13) covered nothing, though
;;;; each of them computes a comparison as a flag (0 or 1), negates it and has logical operations. The same
;;;; value, for TARGET and NEXT of at most W bits:
;;;;
;;;;   (if TEST a b) = (logxor b (logand (wrap W (- (b2i TEST))) (logxor a b)))
;;;;
;;;; the flag's negation all ones or 0, the exclusive or of two known addresses a constant. The recompiler
;;;; then jumps to the address in a register (glue.lisp's :jump-reg). SELECT-AS-MASK gives that spelling to
;;;; the search (*NEXT-PC-SPELLINGS*, COVER-NEXT-PC): the strategies of search.lisp cover it on each write of
;;;; the next pc, beside the write as it is, and keep the cheaper by the build's cost model. A host with a
;;;; select keeps it where the select is cheaper (CMOV on the x86-64 models, CSEL); a model that prices the
;;;; select high gets the flag and the mask where they cost less; a host with none has the mask alone. Only
;;;; the next pc: on every write, A64's CRC32 on x86-64 ran past its search budget. Each plan is proved as
;;;; every plan is.
;;;;
;;;; A host's own control forms (HOST-CONTROL-FORMS): a skip (the 1219's SKP forms: the next instruction
;;;; passed over when a test holds) or a compare-and-branch, read from its semantics. A guest's choice of
;;;; the next pc maps onto one without a mask; *NEXT-PC-CONTROL-COVER* is where a host layer will cover it
;;;; so (the 1219's, with G1). Until then it is nil, and no plan uses a control form.

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(select-as-mask host-control-forms))

  (defvar *next-pc-spellings* nil
    "functions (expr kind) -> other spellings of a next pc's whole expression that the search's strategies
     (search.lisp) cover beside the expression itself, the cheaper kept (COVER-NEXT-PC): SELECT-AS-MASK")

  (defun select-as-mask (expr kind)
    "-> (the mask spelling) of EXPR, a dynamic choice (if TEST a b) of two values of known widths (or such
     a choice wrapped) wanted as a register (KIND :i64), or nil"
    (let ((e (if (and (consp expr) (eq (car expr) 'wrap) (= (length expr) 3)) (third expr) expr)))
      (and (eq kind :i64) (consp e) (eq (car e) 'if) (= (length e) 4)
           (let* ((test (second e)) (a (third e)) (b (fourth e)))
             (and (not (and *static-p* (funcall *static-p* test)))
                  (let ((wa (uwidth a)) (wb (uwidth b)))
                    (and wa wb
                         (let ((w (max wa wb 1)))
                           (list (simp `(logxor ,b (logand (wrap ,w (- (b2i ,test))) (logxor ,a ,b)))))))))))))

  (defun next-pc-target-p (target)
    "is TARGET the guest's next pc, the slot the front writes a branch to ((:slot npc w)), or an upper limb
     of it on a host of narrower registers ((:slot npc-hi w), frontwide.lisp)?"
    (and (consp target) (eq (car target) :slot) (symbolp (second target))
         (let ((n (symbol-name (second target))))
           (or (string= n "NPC") (string= n "NPC-HI") (eql 0 (search "NPC-L" n))))))

  (defun flags-as-choice (expr kind)
    "EXPR for a register or a slot (KIND :i64) in the spelling of core's EXCLUSIVE-FLAGS, each fact proved, or nil"
    (and (eq kind :i64)
         (exclusive-flags expr (lambda (test) (eq (car (prove-same `(b2i ,test) 1 :fields *field-widths* :slots (port-active-slots)))
                                                  :proved)))))

  (defvar *next-pc-control-cover* nil
    "nil, or a function (expr kind) -> the cost and the plan of a next pc EXPR with one of the host's own
     control forms (HOST-CONTROL-FORMS), or nil: COVER-NEXT-PC prices it beside the others. No host layer
     gives one yet (the 1219's skips come with its layer, G1)")

  (defun cover-next-pc (c p expr kind memo target &optional leaves)
    "the cheapest of C and P, a write's cover (nil when it has none), and the covers of EXPR's other spellings
     (KIND, LEAVES and MEMO as COVER's): FLAGS-AS-CHOICE's; for a write of the next pc (NEXT-PC-TARGET-P: a
     branch) those of *NEXT-PC-SPELLINGS* and *NEXT-PC-CONTROL-COVER*'s plan. A tie to the earlier"
    (let ((npc (next-pc-target-p target)))
      (multiple-value-setq (c p)
        (cheapest-cover c p (lambda (x) (cover x kind leaves memo))
                        (mapcan (lambda (f) (funcall f expr kind)) (if npc *next-pc-spellings* '(flags-as-choice)))))
      (if (and npc *next-pc-control-cover*)
          (cheapest-cover c p (lambda (x) (funcall *next-pc-control-cover* x kind)) (list expr))
          (values c p))))

  (defun next-pc-skip-distance (x)
    "K when X, a next pc a host instruction writes, is the next pc it had plus the constant K, else nil"
    (let ((x (simp x)))
      (when (and (consp x) (eq (car x) 'wrap)) (setq x (third x)))
      (and (consp x) (eq (car x) '+) (= (length x) 3)
           (let ((a (second x)) (b (third x)))
             (cond ((and (equal a '(:slot npc)) (integerp b)) b)
                   ((and (equal b '(:slot npc)) (integerp a)) a))))))

  (defun host-control-form (insn)
    "-> the control form of INSN, a host instruction whose one write is its next pc as a choice
     (if TEST X npc) (or (if TEST npc X), TEST negated), TEST reading its operands only, or nil:
     (:skip TEST K) when X is npc + K (a skip: the K units after it passed over),
     (:branch TEST X) otherwise (a compare-and-branch to X, of its fields)"
    (let* ((w (latest-writes (let ((*sx-state-view* t)) (guest-writes insn (guest-assumptions insn)))))
           (e (and (= (length w) 1) (equal (car (first w)) '(:place (:slot npc))) (cdr (first w)))))
      (when (and (consp e) (eq (car e) 'if) (= (length e) 4))
        (multiple-value-bind (test x)
            (cond ((equal (fourth e) '(:slot npc)) (values (second e) (third e)))
                  ((equal (third e) '(:slot npc)) (values `(not ,(second e)) (fourth e))))
          (when (and x (not (tree-has '(:slot npc) test)))
            (let ((k (next-pc-skip-distance x)))
              (if k (list :skip test k) (list :branch test (simp x)))))))))

  (defun host-control-forms (isa)
    "-> ((name . control-form) ...): the instructions of the DEFINSN ISA ISA that HOST-CONTROL-FORM reads
     as a skip or a compare-and-branch, in its order"
    (loop for i in (isa-insn-list isa)
          for f = (host-control-form i)
          when f collect (cons (insn-name i) f)))

  (pushnew 'select-as-mask *next-pc-spellings*))
