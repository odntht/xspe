;;;; frontwide.lisp - the generic front's guest registers wider than the host's: each value as host-word limbs.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A guest whose general registers are wider than the host's (a 64-bit VR4300, PPU, A64 or RV64 on the
;;;; 32-bit IA-32; a 64-bit guest on the 60-bit CDC 6600) holds each such value as N limbs of the host's
;;;; word (split.lisp, WIDE-LIMB-SPEC: 64 on 32 is 2 x 32). The hand pairs did that each on its own
;;;; (mipsi386.lisp's VR4300 halves, ppci386.lisp); here the generic front (front.lisp) does it for every
;;;; DEFINSN guest and host, from their declarations alone (GUEST-WIDE-SPEC: the guest's :gpr width
;;;; against the host table's :gpr-width):
;;;;
;;;;   - guest register g is N host registers: (:reg g) its limb 0 and (:reg (+ (* k S) g)) its limb k,
;;;;     S the stride, the guest file's register count rounded up to a power of two (the recompiler's
;;;;     GPR numbers: 0-31 the low halves of MIPS's, 32-63 the high ones);
;;;;   - a slot wider than a limb (MIPS's HI and LO, PowerPC's LR and CTR) is N slots: (:slot s) its
;;;;     limb 0 and (:slot s-HI) (WIDE-HI-NAME) its limb 1, and so on. A write of it is N writes;
;;;;   - what an instruction writes to a register, V, is N writes, each limb of V covered alone
;;;;     (WIDE-GPR-WRITES); where the prover shows the upper limbs are the sign of limb 0 (most 32-bit
;;;;     operations of a 64-bit guest), each is a (:gpr-then ...) write: one SAR of the new limb 0
;;;;     (src/rec/gen.lisp);
;;;;   - a store of at most a limb's width (memory accesses are the host memory model's) takes the low
;;;;     limbs of its address and value;
;;;;   - a case with another write, or a value WIDE-SPLIT does not split (a 64-bit product's high half),
;;;;     is left out: the interpreter runs it, and the refusal says why.
;;;;
;;;; The proof (PROVE-GUEST-WIDE-VARIANT) holds each limb's plan to that limb of the guest's own value,
;;;; the guest's registers and wide slots viewed as their limbs (WIDE-REG-VIEW), by SAT, for every value
;;;; of the registers, slots and fields. The samples (VERIFY-GUEST-WIDE-VARIANT) put the limbs' plans
;;;; back together as one value of the guest's width for each place the guest writes, and run that
;;;; against the guest's interpreter (VERIFY-PLANS's :exprs).

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(guest-wide-spec guest-wide-slots guest-wide-uwidth guest-wide-front guest-wide-joined-targets
            wide-addr-slot-p prove-guest-wide-variant verify-guest-wide-variant)))

(eval-when (:compile-toplevel :load-toplevel :execute)

  (defun guest-wide-spec (isa host)
    "-> (values limb-width limbs stride) when ISA's general registers are wider than HOST's (a table's
     :gpr-width), else nil: the limbs of a guest register (split.lisp, WIDE-LIMB-SPEC) and the stride of
     their numbers (the guest file's register count, rounded up to a power of two)"
    (let* ((gpr (find :gpr (core::find-regs isa nil) :key #'core::rf-role))
           (gw (and gpr (or (guest-gpr-held-width isa) (host-gpr-width isa))))
           (hw (host-entry host :gpr-width nil)))
      (when (and (integerp gw) (integerp hw) (> gw hw))
        (multiple-value-bind (l n) (wide-limb-spec gw hw)
          (values l n (let ((c (or (core::rf-count gpr) 32)))
                        (ash 1 (integer-length (1- c)))))))))

  (defun wide-addr-slot-p (s addr-slots)
    "true when slot S matches any entry in ADDR-SLOTS (symbols or strings)"
    (and addr-slots
         (let ((name (symbol-name s)))
           (some (lambda (a) (string= name (if (symbolp a) (symbol-name a) a))) addr-slots))))

  (defun wide-addr-slot-names (addr-slots)
    "ADDR-SLOTS normalized to strings (for split.lisp's WIDE-SPLIT and WIDE-REG-VIEW)"
    (mapcar (lambda (a) (if (symbolp a) (symbol-name a) a)) addr-slots))

  (defun guest-wide-slots (slots limb-width limbs &key addr-slots)
    "SLOTS ((name . width) ...) with each slot wider than LIMB-WIDTH (except ADDR-SLOTS) as its LIMBS
     limbs: the slot itself and one of LIMB-WIDTH bits for each upper limb (WIDE-HI-NAME), the proof's and
     the cover's leaves"
    (append slots
            (loop for (s . w) in slots
                  when (and (integerp w) (> w limb-width) (not (wide-addr-slot-p s addr-slots)))
                    append (loop for k from 1 below limbs collect (cons (wide-hi-name s k) limb-width)))))

  (defun guest-wide-slot-limbs (slots &key addr-slots)
    "WIDE-SPLIT's :slot-limbs for SLOTS: a slot no wider than a limb or in ADDR-SLOTS is limb 0 alone
     (upper limbs 0), a wider one its limb 0 and its upper limbs' slots (GUEST-WIDE-SLOTS)"
    (lambda (s l n)
      (let ((w (cdr (assoc s slots))))
        (if (or (and (integerp w) (<= w l))
                (wide-addr-slot-p s addr-slots))
            (cons (list :slot s) (make-list (1- n) :initial-element 0))
            (cons `(wrap ,l (:slot ,s))
                  (loop for k from 1 below n collect (list :slot (wide-hi-name s k))))))))

  (defun guest-wide-rf-limbs (isa)
    "WIDE-SPLIT's :rf-limbs for ISA: a register of a file at a static index, (:rf F n), as its limbs. A file
     no wider than a limb (the VR4300's COP0) is limb 0 alone; a wider one has its limb 0 and no upper limbs
     ((:none)): no plan reads them, and a write that needs them does not split. The proof
     (PROVE-GUEST-WIDE-VARIANT) and the samples (GUEST-WIDE-VIEW) both read such a leaf whole, at its file's
     width, so limb 0 is the same value in both"
    (lambda (x l n)
      (let* ((f (and (static-p (third x)) (core::regs-file isa (second x) nil)))
             (w (and f (let ((core::*isa-context* isa)) (core::static-value (core::rf-width f) nil)))))
        (cond ((not (integerp w)) nil)
              ((<= w l) (cons x (make-list (1- n) :initial-element 0)))
              (t (cons `(wrap ,l ,x) (make-list (1- n) :initial-element '(:none))))))))

  (defun guest-wide-uwidth (base limb-width slots)
    "*UWIDTH-LEAF* of a split guest: a register's limb and a wide slot's LIMB-WIDTH bits, a narrower slot
     its own width, the rest as BASE (GUEST-UWIDTH-LEAF-FOR) says"
    (lambda (x)
      (cond ((and (consp x) (eq (car x) :reg)) limb-width)
            ((and (consp x) (eq (car x) :slot))
             (let ((w (cdr (assoc (second x) slots))))
               (if (integerp w) (min w limb-width) limb-width)))
            (t (funcall base x)))))

  (defun guest-wide-writes (isa insn effects limb-width limbs stride slots
                            &key addr-slots skip-unchanged-slot-hi (allow-wide-stores t))
    "EFFECTS ((target . expr) ..., GUEST-EFFECTS's in the host's memory model) of INSN as host-word writes
     (header), or :fail when one does not split"
    (let* ((fields (mapcar (lambda (f) (cons (first f) (third f))) (insn-fields insn)))
           (addr-names (wide-addr-slot-names addr-slots))
           (slot-limbs (guest-wide-slot-limbs slots :addr-slots addr-names))
           (rf-limbs (guest-wide-rf-limbs isa))
           (proof-slots (guest-wide-slots slots limb-width limbs :addr-slots addr-names))
           (norm (lambda (x) (wide-normal x insn :limb-width limb-width
                                                 :uwidth (guest-wide-uwidth (wide-uwidth insn limb-width)
                                                                            limb-width slots))))
           (split (lambda (x) (wide-split x :limb-width limb-width :limbs limbs :reg-stride stride
                                            :slot-limbs slot-limbs :rf-limbs rf-limbs
                                            :slots slots :addr-slots addr-names)))
           (out nil))
      (dolist (ef effects (nreverse out))
        (let ((target (car ef)) (v (cdr ef)))
          (case (car target)
            (:gpr
             (let ((ws (wide-gpr-writes insn (second target) v
                                        :limb-width limb-width :limbs limbs :reg-stride stride
                                        :slot-limbs slot-limbs :rf-limbs rf-limbs :slots proof-slots
                                        :addr-slots addr-names
                                        :fields fields :isa isa :normalizer norm :allow-sext-then t)))
               (unless ws (return :fail))
               (dolist (w ws) (push w out))))
            (:slot
             (let ((s (second target)) (sw (third target)))
               (cond ((<= sw limb-width)
                      (let ((parts (funcall split v)))
                        (unless (and parts (not (wide-split-none-p (first parts)))) (return :fail))
                        (push (cons target (funcall norm `(wrap ,sw ,(first parts)))) out)))
                     ((wide-addr-slot-p s addr-names)
                      (let ((parts (funcall split `(wrap ,sw ,v))))
                        (unless (and parts (not (wide-split-none-p (first parts)))) (return :fail))
                        (push (cons (list :slot s limb-width) (funcall norm `(wrap ,limb-width ,(first parts)))) out)))
                     (t
                      (let ((parts (funcall split `(wrap ,sw ,v))))
                        (unless (and parts (not (wide-split-none-p parts))) (return :fail))
                        (push (cons (list :slot s limb-width) (funcall norm `(wrap ,limb-width ,(first parts)))) out)
                        (loop for k from 1 below limbs
                              for hi = (nth k parts)
                              unless (and skip-unchanged-slot-hi
                                          (equal hi (list :slot (wide-hi-name s k))))
                                do (push (cons (list :slot (wide-hi-name s k) limb-width)
                                               (funcall norm `(wrap ,limb-width ,hi)))
                                         out)))))))
            (:store
             (unless (and (consp v) (eq (car v) 'le-store) (integerp (second v))
                          (or (<= (second v) limb-width)
                              (and allow-wide-stores (= (second v) (* limbs limb-width)))))
               (return :fail))
             (let ((a (funcall split (third v))) (d (funcall split (fourth v))))
               (unless (and a d (not (wide-split-none-p (list (first a) (first d))))) (return :fail))
               (if (<= (second v) limb-width)
                   (push (cons target (list 'le-store (second v)
                                            (funcall norm `(wrap ,limb-width ,(first a)))
                                            (funcall norm `(wrap ,(second v) ,(first d)))))
                         out)
                   ;; a store of the guest's width: a store of each limb, limb k at k host words past
                   ;; the address (the host's memory is little-endian: HOST-MEMORY-MODEL's le-store)
                   (loop for k below limbs
                         do (when (wide-split-none-p (nth k d)) (return-from guest-wide-writes :fail))
                            (push (cons (if (= k 0) target (list :store k))
                                        (list 'le-store limb-width
                                              (funcall norm `(wrap ,limb-width (+ ,(first a) ,(* k (floor limb-width 8)))))
                                              (funcall norm `(wrap ,limb-width ,(nth k d)))))
                                  out)))))
            ;; a call of the ISA's (DEFCALL) as it is; its arguments of at most a limb, their low limbs
            (:call (push ef out))
            ;; a branch goal's condition (frontflow.lisp), 0 or 1: its limb 0, the others 0
            ;; a branch goal's condition (frontflow.lisp) and the trap conditions (*TRAP-GUESTS*), 0 or 1
            ((:branch :trap :jump-reg)
             (let ((parts (funcall split v)))
               (unless (and parts (not (wide-split-none-p (first parts))) (every (lambda (x) (eql x 0)) (cdr parts)))
                 (return :fail))
               (push (cons target (funcall norm `(wrap ,limb-width ,(first parts)))) out)))
            (:call-arg
             (let ((parts (and (<= (fourth target) limb-width) (funcall split v))))
               (unless (and parts (not (wide-split-none-p (first parts)))) (return :fail))
               (push (cons target (funcall norm `(wrap ,(fourth target) ,(first parts)))) out)))
            (t (return :fail)))))))

  (defun guest-wide-front (isa front limb-width limbs stride slots &key addr-slots)
    "FRONT (GUEST-FRONT's) with each case's writes as host-word writes (GUEST-WIDE-WRITES); a case with a
     write that does not split is left out: *SEARCH-UNCOVERED* names it as (:wider-than-host target), so
     that the instruction's other cases are a partial plan, not a whole one, and *GUEST-EFFECTS-WHY* says
     so when no case is left"
    (lambda (insn)
      (let* (;; the guest's effects at the guest's widths (a register its 64 bits), not the limbs' that the
             ;; search binds: a value read at a limb's width would lose its sign extensions
             (items (let ((*uwidth-leaf* (guest-uwidth-leaf-for isa :slots slots))
                          (*uwidth-memo* (make-hash-table :test 'equal)))
                      (funcall front insn)))
             (lost nil)
             (*uwidth-memo* (make-hash-table :test 'equal))
             (out (loop for item in items
                        for writes = (guest-wide-writes isa insn (second item) limb-width limbs stride slots
                                                        :addr-slots addr-slots)
                        if (eq writes :fail)
                          do (push (list :wider-than-host
                                         (car (find-if (lambda (e)
                                                         (eq (guest-wide-writes isa insn (list e) limb-width limbs
                                                                                stride slots :addr-slots addr-slots)
                                                             :fail))
                                                       (second item))))
                                   lost)
                        else collect (list* (first item) writes (cddr item)))))
        (when (and lost *search-uncovered*)
          (dolist (x (reverse lost)) (push x (car *search-uncovered*))))
        (when (and items (null out))
          (setq *guest-effects-why*
                (format nil "a write that does not split into ~D-bit words: ~S" limb-width (second (car (last lost))))))
        out)))

  ;; ---- the limbs of a written place, and the place again ------------------------------

  (defun guest-wide-limb-of (target stride slots limbs limb-width &key addr-slots)
    "-> (values place k) for a host-word write TARGET: the guest's place it is limb K of, ((:gpr f) or
     (:slot s width) or (:store)), the guest's own width for a wide slot"
    (case (car target)
      ((:gpr :gpr-then)
       (let ((x (second target)))
         (if (and (consp x) (eq (car x) '+) (integerp (second x)))
             (values (list :gpr (third x)) (floor (second x) stride))
             (values (list :gpr x) 0))))
      (:slot
       (let ((s (second target)))
         ;; an upper limb's slot (WIDE-HI-NAME): the wide slot it is a limb of
         (loop for (base . w) in slots
               when (and (integerp w) (> w limb-width) (not (wide-addr-slot-p base addr-slots)))
                 do (loop for k from 1 below limbs
                          when (eq s (wide-hi-name base k))
                            do (return-from guest-wide-limb-of (values (list :slot base w) k))))
         (let ((w (cdr (assoc s slots))))
           (values (list :slot s (if (and (integerp w) (> w limb-width)) w (third target))) 0))))
      ;; a store of the guest's width as host words: (:store), then (:store k)
      (:store (values '(:store) (or (second target) 0)))
      (t (values target 0))))

  (defun guest-wide-joined-targets (writes stride slots limbs limb-width &key addr-slots)
    "the guest's places WRITES ((target . plan) ..., host-word writes) write, in their order, each once"
    (let ((out nil))
      (dolist (w writes (nreverse out))
        (let ((p (guest-wide-limb-of (car w) stride slots limbs limb-width :addr-slots addr-slots)))
          (unless (member p out :test #'equal) (push p out))))))

  (defun guest-wide-view (insn stride slots limbs limb-width &key addr-slots)
    "((host leaf) . its guest value) for each limb of INSN's register fields and of each wide slot: the
     samples' view of a plan, which reads the guest's places whole"
    (append (loop for f in (insn-fields insn)
                  append (loop for k below limbs
                               collect (cons (wide-reg-limb (first f) k stride)
                                             `(wrap ,limb-width (ash (:reg ,(first f)) ,(- (* k limb-width)))))))
            (loop for (s . w) in slots
                  when (and (integerp w) (> w limb-width))
                    append (cons (cons (list :slot s) `(wrap ,limb-width (:slot ,s)))
                                 (unless (wide-addr-slot-p s addr-slots)
                                   (loop for k from 1 below limbs
                                         collect (cons (list :slot (wide-hi-name s k))
                                                       `(wrap ,limb-width (ash (:slot ,s) ,(- (* k limb-width)))))))))))

  ;; ---- the proof and the samples --------------------------------------------------------

  (defun prove-guest-wide-variant (isa host name variant limb-width limbs stride &key slots files extra-readers fpr-compat addr-slots)
    "-> (values status pinned-p): each host-word write of VARIANT (cost guards writes assume) of ISA
     instruction NAME proved equal to its limb of what the instruction writes (symexec, the raw memory
     model), the guest's registers and wide slots as their limbs (WIDE-REG-VIEW), by SAT"
    (let ((sl (or slots (guest-slots isa)))
          (fl (if files files (guest-files isa)))
          (addr-names (wide-addr-slot-names addr-slots)))
      (destructuring-bind (cost guards writes assume) variant
        (declare (ignore cost))
        (let* ((insn (find-insn isa name))
               (fields (guest-field-widths isa insn))
               (*field-widths* fields)
               (*uwidth-leaf* (guest-uwidth-leaf-for isa :slots sl))
               (proof-slots (guest-wide-slots sl limb-width limbs :addr-slots addr-names))
               (joined (guest-wide-joined-targets writes stride sl limbs limb-width :addr-slots addr-names))
               (view (wide-reg-view insn :limb-width limb-width :limbs limbs :reg-stride stride
                                         :slots sl :addr-slots addr-names))
               (operand (host-entry host :operand))
               (wl (* limb-width limbs)))
          (multiple-value-bind (effects pin)
              (guest-proof-effects isa insn guards (mapcar #'list joined) assume :host host :slots sl :files fl
                                   :extra-readers extra-readers :fpr-compat fpr-compat)
            (if (or (eq effects :fail) (not (equal (mapcar #'car effects) joined)))
                (values (list :unsupported "symexec gives other writes") nil)
                (let* ((pre `(and ,@(remove-if #'seed-guard-p guards) ,@(and pin (list pin))))
                       ;; trap conditions (*TRAP-GUESTS*): their plan's value not 0 exactly where they hold,
                       ;; the other writes where none holds (PROVE-TRAP-WRITES)
                       (trap (let ((e (assoc *guest-trap-place* effects :test #'equal)))
                               (and e (sublis view (cdr e) :test #'equal))))
                       (quiet (if trap `(and ,pre (= ,trap 0)) pre)))
                  (values
                   (or (loop for (target . plan) in writes
                             for (place k) = (multiple-value-list (guest-wide-limb-of target stride sl limbs limb-width
                                                                                      :addr-slots addr-names))
                             for v = (sublis view (cdr (assoc place effects :test #'equal)) :test #'equal)
                             for p = (catch 'unprovable (host-plan-expr plan host))
                             for r = (cond
                                       ((eq (car target) :call)
                                        (prove-call-target target (cdr (assoc place effects :test #'equal)) plan))
                                       ((and (consp p) (eq (car p) :unsupported)) p)
                                       ((equal target *guest-trap-place*)
                                        (prove-same `(b2i (/= ,trap 0))
                                                    `(b2i (/= (wrap ,limb-width ,(funcall operand :i64 p)) 0))
                                                    :fields fields :slots proof-slots :assume pre :isa isa))
                                       ;; a store: its limbs' stores together, once (limb 0's turn), as the guest's
                                       ((and (eq (car target) :store) (> k 0)) (list :proved))
                                       ((eq (car target) :store)
                                        (let ((ps (loop for (tg . pl) in writes
                                                        when (eq (car tg) :store)
                                                          collect (funcall operand :effect
                                                                           (catch 'unprovable (host-plan-expr pl host))))))
                                          (prove-store-same v (if (cdr ps) `(progn ,@ps) (first ps))
                                                            :fields fields :slots proof-slots :assume quiet :isa isa
                                                            :reg-width limb-width)))
                                       (t
                                        (let* ((x (funcall operand :i64 p))
                                               ;; a (:gpr-then ...) plan reads the place's new limb 0
                                               (got (if (eq (car target) :gpr-then)
                                                        (subst `(wrap ,limb-width ,v) (wide-reg-limb (second place) 0 stride)
                                                               x :test #'equal)
                                                        x))
                                               (w (case (car place)
                                                    (:slot (min (third place) wl))
                                                    (:call-arg (fourth place))
                                                    (t wl))))
                                          (let ((r (prove-same `(wrap ,(min limb-width w) (ash (wrap ,w ,v) ,(- (* k limb-width))))
                                                               `(wrap ,(min limb-width w) ,got)
                                                               :fields fields :slots proof-slots :assume quiet :isa isa)))
                                            (cond ((not (and (eq (car r) :proved) (eq (car place) :slot) (= k 0) (> w limb-width)))
                                                   r)
                                                  ((wide-addr-slot-p (second place) addr-names)
                                                   (prove-same `(wrap ,(- w limb-width) (ash (wrap ,w ,v) ,(- limb-width)))
                                                               0
                                                               :fields fields :slots proof-slots :assume quiet :isa isa))
                                                  (t
                                                   (or (loop for m from 1 below limbs
                                                             for hi = (wide-hi-name (second place) m)
                                                             for mw = (min limb-width (- w (* m limb-width)))
                                                             when (and (> mw 0)
                                                                       (not (assoc (list :slot hi limb-width) writes :test #'equal)))
                                                               do (let ((hr (prove-same `(wrap ,mw (ash (wrap ,w ,v) ,(- (* m limb-width))))
                                                                                        `(wrap ,mw (:slot ,hi))
                                                                                        :fields fields :slots proof-slots :assume quiet :isa isa)))
                                                                    (unless (eq (car hr) :proved) (return hr))))
                                                       r)))))))
                             unless (eq (car r) :proved) return (append r (list target)))
                       (list :proved))
                   pin))))))))

  (defun guest-wide-exprs (writes host stride slots limbs limb-width view &key addr-slots)
    "((place . expression) ...): each guest place WRITES write, its limbs' plans (PLAN-EXPR, with the
     samples' keys) put back together, every leaf read through VIEW (GUEST-WIDE-VIEW)"
    (let ((parts nil))
      (dolist (w writes)
        (multiple-value-bind (place k)
            (guest-wide-limb-of (car w) stride slots limbs limb-width :addr-slots addr-slots)
          (let ((e (host-plan-expr (cdr w) host :uncovered '(throw 'uncovered :none) :traps t))
                (hit (assoc place parts :test #'equal)))
            (unless hit (setq hit (list place)) (push hit parts))
            (push (list k (car w) e) (cdr hit)))))
      (loop for (place . ls) in (nreverse parts)
            collect (cons place
                          (if (eq (car place) :store)
                              ;; the limbs' stores in their order (LS holds them last first)
                              (let ((ss (mapcar (lambda (x) (sublis view (third x) :test #'equal))
                                                (sort (copy-list ls) #'< :key #'first))))
                                (if (cdr ss) `(progn ,@ss) (first ss)))
                              (let* ((lo (sublis view (third (find 0 ls :key #'first)) :test #'equal))
                                     (lo-leaf (and (eq (car place) :gpr) (wide-reg-limb (second place) 0 stride)))
                                     (limb (lambda (k)
                                             (let ((x (find k ls :key #'first)))
                                               (cond ((null x) 0)
                                                     ((eq (car (second x)) :gpr-then)
                                                      (sublis view (subst '%wide-lo lo-leaf (third x) :test #'equal)
                                                              :test #'equal))
                                                     (t (sublis view (third x) :test #'equal)))))))
                                (subst `(wrap ,limb-width ,lo) '%wide-lo
                                       (wide-reassemble (cons lo (loop for k from 1 below limbs collect (funcall limb k)))
                                                        limb-width))))))))

  (defun verify-guest-wide-variant (isa host name variant samples limb-width limbs stride &key slots files extra-readers addr-slots)
    "VERIFY-PLANS of VARIANT of ISA instruction NAME on HOST, its host-word writes put back together as the
     guest's places (GUEST-WIDE-EXPRS)"
    (let ((sl (or slots (guest-slots isa)))
          (fl (if files files (guest-files isa)))
          (addr-names (wide-addr-slot-names addr-slots)))
      (destructuring-bind (cost guards writes assume) variant
        (declare (ignore cost))
        (let* ((insn (find-insn isa name))
               (*pure-fns* (guest-readers isa :extra extra-readers))
               (all (guest-wide-exprs writes host stride sl limbs limb-width
                                      (guest-wide-view insn stride sl limbs limb-width :addr-slots addr-names)
                                      :addr-slots addr-names))
               ;; the trap conditions' plan: where its value is not 0 the interpreter runs the instruction
               (trap (cdr (assoc *guest-trap-place* all :test #'equal)))
               (exprs (remove *guest-trap-place* all :key #'car :test #'equal)))
          (multiple-value-bind (canon base) (guest-address-map-sampling isa insn)
          (let ((*verify-base* (or base *verify-base*)))
          (verify-plans insn (mapcar (lambda (e) (list (car e))) exprs) samples
                        :canon canon
                        :traps (and trap (list `(b2i (/= (wrap ,limb-width ,trap) 0))))
                        :guards (remove-if #'seed-guard-p guards) :assume assume :host host :slots sl :files fl
                        :exprs exprs
                        :values (guest-branch-values isa insn assume (mapcar #'car exprs)
                                                     :slots sl :files fl :extra-readers extra-readers)
                        :clobbered (guest-branch-clobbered (mapcar #'car exprs))))))))))
