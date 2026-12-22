;;;; symexec.lisp - what an instruction writes, as expressions over what it reads.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Method: symbolic execution [KING76]; see docs/refs.md.
;;;;
;;;; Matching needs "the new value of rt" as one expression over the inputs,
;;;; but semantics are written as programs: local variables (let, setq,
;;;; psetq), helper macros that write several places (a result register,
;;;; and flags depending on instruction fields), tests on fields. SYMEXEC
;;;; runs such a program symbolically:
;;;;
;;;;  - variables hold expressions; a let binds new cells, setq/psetq update
;;;;    them; (setf (:reg x) e) and other places are recorded as writes;
;;;;  - a test is folded when it is constant under the ISA's field
;;;;    assumptions (*ASSUME*: say, flag fields 0 and register fields nonzero
;;;;    and distinct);
;;;;    otherwise both branches run and a place or variable they leave
;;;;    different becomes (if test a b), the value each branch leaves (a
;;;;    place only one branch writes keeps its value before the test in the
;;;;    other: the initial writes a front-end passes, such as the PPU's next
;;;;    pc); a test on fields only is decided when the instruction is
;;;;    translated (tile.lisp);
;;;;  - calls to functions a front-end declares pure (*PURE-FNS*: its state
;;;;    struct's readers) are values, not effects;
;;;;  - CL macros (when, cond, case, and, or ...) are expanded as they come;
;;;;  - a DOTIMES whose count names a field (not a constant) with a small
;;;;    bound, is unrolled: the body for each pass k, under count > k; one
;;;;    of a constant count too, when no test in its body reads the pass
;;;;    (A64's LD1-LD4 and ST1-ST4: their registers and structure elements,
;;;;    straight-line work), while a loop that chooses by the pass (the
;;;;    PowerPC's eight CR fields, a register list's bits) stays unsupported;
;;;;  - a register's index, (:rf F idx), is read in its simplest form
;;;;    (SIMP) where it is built of fields and constants alone, so that one
;;;;    register is one place whichever sum of an unrolled pass names it;
;;;;  - a block is its body while no return-from in it is reached, (the
;;;;    type x) is x; any other special operator (loops, a return-from
;;;;    reached, flet ...) makes the whole program unsupported: every write
;;;;    and variable is :unknown;
;;;;  - a register written whole, (:rf F), and by fields, (:flag F f), is two
;;;;    places that hold one value: where a test's branches write it so (A64's
;;;;    CCMP sets NZCV's four flags where the condition holds and the whole of
;;;;    it where not), each branch's writes of it are first made one whole
;;;;    write, from its value at the test, when the front gives the fields'
;;;;    positions (*SX-FIELD-POSITION*), so that a branch that writes no field
;;;;    keeps the field's value there, not the one the instruction began with.
;;;;
;;;; The result is the alist of writes and the final variable values.

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)

  (defvar *assume* nil "alist: field -> value assumed when folding tests")
  (defvar *sx-seeds* nil "((slot pos width val) ...): mode-register seeds folded early during symexec")
  (defvar *sx-seeds-used* nil "(list-of-used-seeds): records seeds from *SX-SEEDS* folded during symexec")

  (defvar *sx-field-position* nil
    "nil, or a function of a place (:flag F f [i]) -> its width and position in F (FIELD-POSITION of
     the front's ISA), nil for none: a test whose branches write F both whole and by fields then merges
     one whole write of F (SX-FOLD-REGISTERS)")

  (defconstant +sx-unroll+ 16 "the most passes of a DOTIMES that SYMEXEC unrolls")

  (defun sx-tests-var-p (forms var)
    "does a test in FORMS (a loop's body) read the variable VAR: an IF's, WHEN's or UNLESS's test, a COND
     clause's, a CASE's key, an AND's or OR's operand (each but the last is a test)? A form met again in a
     DAG is not walked again"
    (let ((seen (make-hash-table :test 'eq)))
      (labels ((reads-p (x)
                 (cond ((eq x var) t)
                       ((atom x) nil)
                       ((eq (car x) 'quote) nil)
                       (t (some #'reads-p x))))
               (walk (x)
                 (cond ((atom x) nil)
                       ((eq (car x) 'quote) nil)
                       ((gethash x seen) nil)
                       (t (setf (gethash x seen) t)
                          (or (and (member (car x) '(if when unless case ecase ccase typecase etypecase))
                                   (consp (cdr x)) (reads-p (second x)))
                              (and (eq (car x) 'cond)
                                   (some (lambda (c) (and (consp c) (reads-p (car c)))) (cdr x)))
                              (and (member (car x) '(and or)) (some #'reads-p (butlast (cdr x))))
                              (some #'walk (if (listp (cdr x)) (cdr x) nil)))))))
        (some #'walk forms))))

  (defun sx-index (v)
    "V, the index of a register (:rf F V) or a field's lane, in its simplest form where it is built of fields
     and constants alone (PLAIN-CALLS-P): an unrolled pass's (+ rt (* 0 1) 0) and (+ rt 0) are one index"
    (if (and (consp v) (not (eq (car v) 'quote)) (plain-calls-p v)) (simp v) v))

  (defun cell (env var) (cdr (assoc var env)))

  (defun free-symbols-p (x)
    "does X mention a variable (a symbol that is not T, NIL or a keyword, in
     an argument position)? A form met again in a DAG is not walked again"
    (let ((seen nil) (n 0))
      (labels ((walk (x)
                 (cond ((null x) nil)
                       ((symbolp x) (not (or (eq x t) (keywordp x))))
                       ((atom x) nil)
                       ((eq (car x) 'quote) nil)
                       ((and seen (gethash x seen)) nil)
                       (t (when (and (null seen) (> (setq n (1+ n)) 64))
                            (setq seen (make-hash-table :test 'eq)))
                          (when seen (setf (gethash x seen) t))
                          (some #'walk (cdr x))))))
        (walk x))))

  (defun core-macro-p (f)
    "is F a macro of the core vocabulary with no effect (BIT-AT, BIT-FIELD,
     B2I ...), whose value on constants is a constant?"
    (and (symbolp f) (macro-function f) (symbol-package f)
         (string= (package-name (symbol-package f)) "CORE")
         (not (member (symbol-name f) *effectful-vocabulary* :test #'string=))))

  (defun plain-calls-p (x)
    "is X built only of calls to ordinary functions (or the core
     vocabulary's pure macros: a field's bit of a constant is one), numbers
     and quoted data?"
    (cond ((atom x) t)
          ((eq (car x) 'quote) t)
          (t (and (symbolp (car x)) (not (keywordp (car x))) (fboundp (car x))
                  (or (not (macro-function (car x))) (core-macro-p (car x)))
                  (not (special-operator-p (car x)))
                  (every #'plain-calls-p (cdr x))))))

  (defun fold-test (test)
    ":true, :false or :unknown, with the field assumptions substituted"
    (let ((x (sublis-shared *assume* test)))
      (if (or (free-symbols-p x) (not (consp x)) (not (plain-calls-p x)))
          (cond ((null x) :false) ((eq x t) :true) ((integerp x) :true) (t :unknown))
          (if (eval x) :true :false))))

  (defvar *sx-state-view* nil
    "the generic DEFINSN pair's wider view of an instruction, for a pair that binds it (c60c60.lisp): every
     operand file a class of operands (host.lisp's OPERAND-FILE), a scalar field of the state a slot
     (*SX-STATE-FIELDS*), DEFCONTROL's places PC and the slot NPC (*SX-CONTROL*), a call of a function whose
     definition is pure a value (PURE-DEFINITION-P), an exit of the instruction a raise, a rare path's slot
     a trap condition, and verification by the trap conditions (verify.lisp). A pair that binds it samples
     that state too (GUEST-SLOTS, OPERAND-FILES under it). Nil, every other reader (a front, a recompiler,
     the other pairs) keeps the places as the description writes them")

  (defvar *sx-state-fields* nil
    "((accessor . slot) ...): the scalar fields of the guest's state that no DEFREGS file or DEFCONTROL names
     (GUEST.LISP's STATE-FIELDS), each read (accessor cpu) as the leaf (:slot slot) and written as that place")

  (defvar *sx-control* nil
    "(pc-place . npc-place): the guest's DEFCONTROL places, or nil. Symexec reads the PC's as PC (the
     instruction's address, known when it is translated) and the NPC's as the slot (:slot npc), and writes the
     NPC's as that slot: a jump's target is a value as any result is")

  (defun sx-state-field (x)
    "the slot of X when X is (accessor cpu) of a field of *SX-STATE-FIELDS*, else nil"
    (and (consp x) (symbolp (car x)) (consp (cdr x)) (null (cddr x)) (symbolp (second x))
         (string= (symbol-name (second x)) "CPU")
         (cdr (assoc (car x) *sx-state-fields*))))

  (defun state-name-arg-p (form k)
    "is the K-th argument of FORM a name: the file of (:rf F n) or (:flag F
     f [i]), the field of the latter (docs/norm.md: names, not values)"
    (or (and (eq (car form) :rf) (= k 0))
        (and (eq (car form) :flag) (< k 2))))

  (defun sx-lane-binder-position (form)
    "the argument position (from 0) of the binding list (i) of FORM when FORM is one of core's lane maps
     (vec.lisp): 1 for (vlanes w (i) expr), 2 for (vlanes-le w n (i) expr); else nil"
    (let ((k (and (symbolp (car form)) (symbol-package (car form))
                  (string= (package-name (symbol-package (car form))) "CORE")
                  (cdr (assoc (symbol-name (car form)) '(("VLANES" . 1) ("VLANES-LE" . 2)) :test #'string=)))))
      (and k
           (= (length form) (+ k 3))
           (let ((b (nth (1+ k) form)))
             (and (consp b) (null (cdr b)) (symbolp (car b)) (car b) (not (keywordp (car b)))))
           k)))

  (defun snapshot (env) (mapcar (lambda (b) (cons (car b) (car (cdr b)))) env))
  (defun restore (env snap) (loop for b in env for s in snap do (setf (car (cdr b)) (cdr s))))

  (defun sx-body (forms env w)
    (let ((v nil))
      (dolist (f forms) (multiple-value-setq (v w) (sx f env w)))
      (values v w)))

  (defvar *static-path* nil
    "the static tests (or their negations) on the way to the form symexec
     runs, innermost first")

  (defun sx-own-store-p (w base)
    "does a branch whose writes are W (BASE the writes before the test) store to memory, a write of its own?"
    (some (lambda (p) (and (consp (car p)) (eq (caar p) :effect) (member (second (car p)) '(mem-write wmem-write smem-write))))
          (sx-writes-after w base)))

  (defvar *sx-count-tests* nil
    "nil, or a list cell whose car SYMEXEC pushes each static test onto whose two branches store into one
     space a different number of times: both store (A64's ST1-ST4: a lane's store for each element, their
     count by size), which MERGE-WRITES makes :UNKNOWN, or one does and is left out (a VU's SQ: a lane's
     store under its bit of DEST). A front plans each value of the fields it reads (front.lisp, GUEST-FRONT)")

  (defun sx-store-counts-differ-p (wa wb base)
    "do the branches whose writes are WA and WB (BASE the writes before the test) store into one space a
     different number of times?"
    (let ((na (sx-writes-after wa base)) (nb (sx-writes-after wb base)))
      (some (lambda (p)
              (and (consp (car p)) (eq (caar p) :effect) (member (second (car p)) '(mem-write wmem-write smem-write))
                   (/= (count (car p) na :key #'car :test #'equal) (count (car p) nb :key #'car :test #'equal))))
            (append na nb))))

  (defun sx-static-dead-p (tests)
    "do no values of the fields that TESTS (static tests, each to hold) read, each within its width
     (*FIELD-WIDTHS*; not the values *ASSUME* gives them, which a variant's guards widen), make them all hold?
     Nil when they read anything else or more than 8 bits of fields: a CASE on a 2-bit size that lists its
     four values has a fifth way that no size takes"
    (let* ((fields (remove-if-not (lambda (f) (static-mentions-p tests (car f))) *field-widths*))
           (bits (reduce #'+ fields :key #'cdr)))
      (and fields (integerp bits) (<= bits 8)
           (let ((vars (mapcar #'car fields)))
             (dotimes (k (ash 1 bits) t)
               (let* ((pos 0)
                      (alist (mapcar (lambda (f) (prog1 (cons (car f) (ldb (byte (cdr f) pos) k)) (incf pos (cdr f))))
                                     fields))
                      (xs (sublis alist tests)))
                 (unless (and (not (static-mentions-any-p xs vars)) (every #'sx-constant-test-p xs))
                   (return nil))
                 (when (every (lambda (x) (eval x)) xs)
                   (return nil))))))))

  (defun sx-constant-test-p (x)
    "is X a test of constants alone: numbers, quoted data, T and NIL, under ordinary functions (PLAIN-CALLS-P's)
     and IF, AND, OR, NOT (a CASE's or an AND's expansion)?"
    (cond ((member x '(t nil)) t)
          ((atom x) (not (symbolp x)))
          ((eq (car x) 'quote) t)
          ((member (car x) '(if and or not)) (every #'sx-constant-test-p (cdr x)))
          (t (and (plain-calls-p (cons (car x) (mapcar (lambda (y) (declare (ignore y)) 0) (cdr x))))
                  (every #'sx-constant-test-p (cdr x))))))

  (defun static-mentions-any-p (x names)
    "does X name one of NAMES out of a quote?"
    (some (lambda (n) (static-mentions-p x n)) names))

  (defun path-guard (path guard)
    "GUARD, taken for granted where the static tests PATH hold: it holds,
     or the way there is not taken (a SPR's case left out after the known
     ones: one of them, or this one)"
    (if (null path)
        guard
        `(or ,@(mapcar (lambda (p) (if (and (consp p) (eq (car p) 'not)) (second p) `(not ,p)))
                       (reverse path))
             ,guard)))

  (defun sx-values-form-p (x)
    "does X return a multi-value tuple directly (a VALUES form, or an IF with one)?"
    (and (consp x)
         (or (eq (car x) 'values)
             (and (eq (car x) 'if) (= (length x) 4)
                  (or (sx-values-form-p (third x)) (sx-values-form-p (fourth x)))))))

  (defun sx-single-value-p (x)
    "is X a symbolic expression that produces at most one value (not a VALUES
     form, a conditional, or a function call that may return multiple values)?"
    (or (atom x)
        (member (car x) '(quote :reg :rf :flag :slot))))

  (defun sx-primary (x)
    "X in a single-value position: unwraps a (values ...) or an IF whose
     branches return (values ...), leaving ordinary expressions untouched"
    (cond ((and (consp x) (eq (car x) 'values))
           (second x))
          ((and (consp x) (eq (car x) 'if) (= (length x) 4)
                (or (sx-values-form-p (third x)) (sx-values-form-p (fourth x))))
           (sx-choose (second x) (sx-primary (third x)) (sx-primary (fourth x))))
          (t x)))

  (defun sx-nth-value (k x)
    "the K-th (0-based) return value of symbolic expression X:
     - (values e0 e1 ...) -> eK (or NIL past the end);
     - (if test a b) -> (sx-choose test (sx-nth-value k a) (sx-nth-value k b));
     - a single-value atom/place -> X for k = 0, NIL for k > 0;
     - an opaque call (fn ...) -> a fresh outer cons for k = 0 (so DAG sharing
       never hoists a multi-value call into a single-value LET), and
       (nth-value k (fn ...)) for k > 0"
    (cond ((eq x :unknown) :unknown)
          ((and (consp x) (eq (car x) 'values))
           (nth k (cdr x)))
          ((and (consp x) (eq (car x) 'if) (= (length x) 4))
           (sx-choose (second x) (sx-nth-value k (third x)) (sx-nth-value k (fourth x))))
          ((sx-single-value-p x)
           (if (= k 0) x nil))
          ((= k 0)
           (cons (car x) (cdr x)))
          (t
           (list 'nth-value k (cons (car x) (cdr x))))))

  ;; ---- a lane map's writes: each lane's, one after another --------------------------------------
  ;; A lane map's body runs once for each lane (core's VLANES-LE, a VMAP's lambda), lane 0 first. Where
  ;; it writes state (A64's FP lanes or their flags into FPSR: src/isa/a64/fp.lisp's FP-RAISE), the write
  ;; after the map is that of every lane in turn. The body runs once here, its lane variables symbols; a
  ;; place it writes is read after the map as the lanes leave it when its value in the lane is the place's
  ;; value before the lane or-ed with a value D that does not read the place (a cumulative flag word, as
  ;; IEEE 754's flags are: SX-OR-DELTA): or being associative, commutative and idempotent, the lanes leave
  ;; the place's value before the map or-ed with each lane's D (that lane's index put for its variables),
  ;; in any order. A value that reads no lane variable and not the place is the same in each lane. Any
  ;; other write in a lane (a sum into the place, a lane's own memory store) is not modelled.

  (defvar *sx-fold-lane-writes* t
    "true: a lane map's writes are read as its lanes leave them (SX-LANE-WRITES); nil: as its body wrote
     them, once, as before that reading (host.lisp's TILE-WRITES binds it so: a host's tile is its
     instruction's value write, and the tile builders refuse an instruction by the writes they see)")

  (defun sx-holds-p (x sub)
    "does X hold SUB (EQUAL) as a subform, outside a quote? A form met again in a DAG is not walked again"
    (let ((seen (make-hash-table :test 'eq)))
      (labels ((walk (y)
                 (cond ((equal y sub) t)
                       ((atom y) nil)
                       ((eq (car y) 'quote) nil)
                       ((gethash y seen) nil)
                       (t (setf (gethash y seen) t)
                          (loop for tail on y thereis (walk (car tail)))))))
        (walk x))))

  (defun sx-logior (args)
    "(logior ARGS...) without its zeros and repeats, an or among ARGS put in: 0 for none, the one for one"
    (let ((xs (remove-duplicates (remove 0 (loop for a in args
                                                 append (if (and (consp a) (eq (car a) 'logior)) (cdr a) (list a))))
                                 :test #'equal :from-end t)))
      (cond ((null xs) 0) ((null (cdr xs)) (car xs)) (t (cons 'logior xs)))))

  (defun sx-or-clean (d)
    "D, a lane's added bits (SX-OR-DELTA), with each or in it and its choices' arms without zeros and repeats"
    (cond ((atom d) d)
          ((eq (car d) 'logior) (sx-logior (mapcar #'sx-or-clean (cdr d))))
          ((and (eq (car d) 'if) (= (length d) 4))
           (sx-choose (second d) (sx-or-clean (third d)) (sx-or-clean (fourth d))))
          (t d)))

  (defun sx-or-delta (v p0)
    "V as (logior P0 D), D not reading P0: D; or :none where V is not so written (a choice on a test
     that does not read P0 of two such values, P0 itself, an or of one such value and others, or a
     constant with each bit P0 can have set)"
    (cond ((equal v p0) 0)
          ;; a constant with every bit the place can hold (a one-bit flag set: A64's QC, simd.lisp's SET-QC)
          ((integerp v)
           (let ((n (or (and (consp p0) (eq (car p0) :flag) *sx-field-position* (funcall *sx-field-position* p0))
                        (uwidth p0))))
             (if (and (integerp n) (>= v 0) (= (logand v (1- (ash 1 n))) (1- (ash 1 n)))) v :none)))
          ((atom v) :none)
          ((and (eq (car v) 'logior) (cdr v))
           (let ((with (remove-if-not (lambda (a) (sx-holds-p a p0)) (cdr v))))
             (if (= (length with) 1)
                 (let ((d (sx-or-delta (car with) p0)))
                   (if (eq d :none) :none (sx-logior (cons d (remove (car with) (cdr v) :test #'eq)))))
                 :none)))
          ((and (eq (car v) 'if) (= (length v) 4) (not (sx-holds-p (second v) p0)))
           (let ((a (sx-or-delta (third v) p0)) (b (sx-or-delta (fourth v) p0)))
             (if (or (eq a :none) (eq b :none)) :none (sx-choose (second v) a b))))
          (t :none)))

  (defun sx-lane-writes (new base vars lanes lane-of)
    "BASE with the writes NEW a lane map's body made after it (pushed on it), as the map's LANES lanes
     leave them (the section's header): VARS the body's lane variables, LANE-OF a function of a lane's
     index k -> the alist of each variable to its value in lane k. A write it does not model (an effect,
     such as a call of an ISA's FP function that A64's tile derivation inlines itself: a64vec.lisp's
     A64-FILTER-FP-WRITES; a place written other than by an or) stays as the body wrote it, its
     readers' to judge: refusing it here took the tiles of A64's FP vector forms away"
    (let ((out nil) (done nil))
      (dolist (p new)
        (let ((key (car p)))
          ;; a place folded once, from its latest write in the lane: its earlier ones are that lane's steps
          (unless (member key done :test #'equal)
            (let* ((v (cdr p))
                   (place-p (and (consp key) (member (car key) '(:place :reg))))
                   (before (assoc key base :test #'equal))
                   (p0 (cond (before (cdr before)) ((and (consp key) (eq (car key) :place)) (second key)) (t key)))
                   (d (and place-p lanes (mentions-p v vars) (sx-or-delta v p0))))
              (if (and d (not (eq d :none)))
                  (let ((d (sx-or-clean d)))
                    (push key done)
                    (push (cons key (sx-logior (cons p0 (loop for k below lanes
                                                               collect (sublis (funcall lane-of k) d)))))
                          out))
                  (push p out))))))
      ;; the writes in the order the body made them, the latest first, as SX keeps them
      (append (nreverse out) base)))

  (defun sx (form env w)
    "-> value expression and writes, symbolically executing FORM in ENV
     (alist var -> (expr)); the cells of ENV are updated"
    ;; a step an effort budget counts (core's EFFORT-CHECK): a search's own work, as the cover's nodes
    (effort-check)
    (cond
      ((symbolp form)
       (let ((c (cell env form))) (values (if c (car c) form) w)))
      ((atom form) (values form w))
      ((eq (car form) 'quote) (values form w))
      ((eq (car form) 'progn) (sx-body (cdr form) env w))
      ;; a block: its body, when nothing in it leaves it (the 680x0's
      ;; M68K-SEM, whose only exit is a raise, read as a trap) or its exits
      ;; all lie on ways a folded test leaves out (the PDP-11's PDP11-SEM,
      ;; left after an access aborted, where each operand is a register); an
      ;; exit that is reached makes the program unsupported (RETURN-FROM is
      ;; a special operator, below)
      ((eq (car form) 'block)
       (sx-body (cddr form) env w))
      ;; (the type x): x's value
      ((eq (car form) 'the) (sx (third form) env w))
      ((member (car form) '(let let*))
       (let ((new env))
         (dolist (b (second form))
           (let ((var (if (consp b) (car b) b)) (init (if (consp b) (second b) nil)))
             (multiple-value-bind (v w2) (sx init (if (eq (car form) 'let*) new env) w)
               (setq w w2)
               (push (list var (sx-primary v)) new))))
         (sx-body (remove-if #'declare-form-p (cddr form)) new w)))
      ((and (eq (car form) 'multiple-value-bind) (consp (cdr form)) (listp (second form)) (consp (cddr form)))
       (multiple-value-bind (v w1) (sx (third form) env w)
         (let ((new env))
           (loop for var in (second form) for k from 0
                 do (push (list var (sx-nth-value k v)) new))
           (sx-body (remove-if #'declare-form-p (cdddr form)) new w1))))
      ((and (eq (car form) 'multiple-value-setq) (consp (cdr form)) (listp (second form)) (consp (cddr form)))
       (multiple-value-bind (v w1) (sx (third form) env w)
         (let ((w2 w1))
           (loop for var in (second form) for k from 0
                 for val = (sx-nth-value k v)
                 do (let ((c (cell env var)))
                      (if c (setf (car c) val) (push (cons var val) w2))))
           (values (sx-primary v) w2))))
      ((and (eq (car form) 'nth-value) (= (length form) 3))
       (multiple-value-bind (idx w1) (sx (second form) env w)
         (multiple-value-bind (v w2) (sx (third form) env w1)
           (let ((n (let ((x (sublis *assume* (sx-primary idx)))) (and (integerp x) (>= x 0) x))))
             (if n
                 (values (sx-nth-value n v) w2)
                 (throw 'unsupported :unsupported))))))
      ((eq (car form) 'values)
       (let ((vals nil))
         (dolist (a (cdr form))
           (multiple-value-bind (v w2) (sx a env w)
             (setq w w2)
             (push (sx-primary v) vals)))
         (values (cons 'values (nreverse vals)) w)))
      ((eq (car form) 'setq)
       (let ((v nil))
         (loop for (var e) on (cdr form) by #'cddr
               do (multiple-value-setq (v w) (sx e env w))
                  (setq v (sx-primary v))
                  (let ((c (cell env var)))
                    (if c (setf (car c) v) (push (cons var v) w))))
         (values v w)))
      ((eq (car form) 'psetq)
       (let ((vals nil))
         (loop for (var e) on (cdr form) by #'cddr
               do (multiple-value-bind (v w2) (sx e env w) (setq w w2) (push (cons var (sx-primary v)) vals)))
         (dolist (p (nreverse vals))
           (let ((c (cell env (car p))))
             (if c (setf (car c) (cdr p)) (push p w))))
         (values nil w)))
      ((eq (car form) 'setf)
       (let ((v nil))
         (loop for (place e) on (cdr form) by #'cddr
               do (multiple-value-setq (v w) (sx e env w))
                  (setq v (sx-primary v))
                  (let ((where (cond ((and (consp place) (eq (car place) :reg))
                                      (list :reg (sx-primary (sx (second place) env w))))
                                     ;; a scalar field of the state: its slot
                                     ((sx-state-field place) (list :place (list :slot (sx-state-field place))))
                                     ;; the next pc (DEFCONTROL): the slot NPC
                                     ((and *sx-control* (equal place (cdr *sx-control*)))
                                      (list :place (list :slot 'npc)))
                                     ;; the place itself, its arguments evaluated (a
                                     ;; register's and a field's names are names)
                                     ((consp place)
                                      (list :place (cons (car place)
                                                         (loop for a in (cdr place) for k from 0
                                                               collect (cond ((state-name-arg-p place k) a)
                                                                             ((member (car place) '(:rf :flag))
                                                                              (sx-index (sx-primary (sx a env w))))
                                                                             (t (sx-primary (sx a env w))))))))
                                     (t (list :place (sx-primary (sx place env w)))))))
                    (push (cons where v) w)))
         (values v w)))
      ((eq (car form) 'if)
       (multiple-value-bind (tv w1) (sx (second form) env w)
         (setq tv (sx-primary tv))
         (case (fold-test tv)
           (:true (sx (third form) env w1))
           (:false (sx (fourth form) env w1))
           (t
            ;; a trap on data, for a front that plans the trap conditions (*TRAP-PLACE*): the
            ;; instruction is the other branch, and the test is or'ed into the place
            ;; a test that reads no state (the fields, the instruction's word: A64's reserved encodings)
            ;; is decided when the instruction is translated, so it is no trap condition
            (when (and *trap-place* (not (and *static-test-p* (funcall *static-test-p* tv)))
                       (sx-reads-state-p tv))
              (cond ((trap-raise-p (third form))
                     (return-from sx (sx (fourth form) env (sx-trap tv w1))))
                    ((and (cdddr form) (trap-raise-p (fourth form)))
                     (return-from sx (sx (third form) env (sx-trap `(not ,tv) w1))))))
            (let* ((snap (snapshot env))
                   (static (and *static-test-p* (funcall *static-test-p* tv)))
                   (path *static-path*))
              (multiple-value-bind (a wa) (let ((*static-path* (if static (cons tv path) path)))
                                            (sx (third form) env w1))
                (let ((after-a (snapshot env)))
                  (restore env snap)
                  (multiple-value-bind (b wb) (let ((*static-path* (if static (cons `(not ,tv) path) path)))
                                                (sx (fourth form) env w1))
                    ;; a test on fields whose one branch has an effect the
                    ;; other has not: that branch is left out, and the test
                    ;; becomes a guard
                    (when static
                      (let ((ea (lone-effect-p wa wb w1)) (eb (lone-effect-p wb wa w1)))
                        ;; a branch with a store of its own, beside one that no value of the fields
                        ;; takes (a CASE on a 2-bit size listing its four values: the fifth way does
                        ;; nothing): the store's branch is the instruction, not left out for the other
                        (cond ((and ea (sx-own-store-p wa w1) (sx-static-dead-p (cons `(not ,tv) path)))
                               (restore env after-a)
                               (return-from sx (values a wa)))
                              ((and eb (sx-own-store-p wb w1) (sx-static-dead-p (cons tv path)))
                               (return-from sx (values b wb))))
                        ;; both branches have an effect of their own (a store beside a raise: A64's
                        ;; STR (SIMD&FP) by its size): the branch whose own effects only raise ends
                        ;; the instruction, and is the one left out
                        (when (and ea eb)
                          (let ((ra (lone-raise-only-p wa wb w1)) (rb (lone-raise-only-p wb wa w1)))
                            (cond ((and ra (not rb)) (setq eb nil))
                                  ((and rb (not ra)) (setq ea nil)))))
                        ;; the branches store a different number of times, and not because the one left out only
                        ;; raises: a front may split on the fields the test reads (*SX-COUNT-TESTS*)
                        (when (and *sx-count-tests* (sx-store-counts-differ-p wa wb w1)
                                   (or (eq (null ea) (null eb)) (sx-own-store-p (if ea wa wb) w1)))
                          (pushnew tv (car *sx-count-tests*) :test #'equal))
                        (cond ((and ea (not eb))
                               (push (path-guard path `(not ,tv)) *static-guards*)
                               (return-from sx (values b wb)))
                              ((and eb (not ea))
                               (restore env after-a)
                               (push (path-guard path tv) *static-guards*)
                               (return-from sx (values a wa))))))
                    ;; a trap condition (TRAP-COND) inside a data test: if one branch unconditionally traps
                    ;; (e.g. (trap-cond (= 1 1)) in CVTQL/V), that branch never completes normally, so the
                    ;; instruction is the other branch under that trap condition; if conditional, guard each
                    ;; branch's trap conditions by the test so MERGE-WRITES never turns them to :unknown
                    (when (not static)
                      (let* ((na (sx-writes-after wa w1)) (nb (sx-writes-after wb w1))
                             (ta (sx-always-traps-p na)) (tb (sx-always-traps-p nb)))
                        (cond ((and ta tb)
                               (return-from sx (values :unknown (cons (cons (list :effect 'trap-cond) (list 'trap-cond t)) w1))))
                              (ta
                               (return-from sx (values b (append nb (cons (cons (list :effect 'trap-cond) (list 'trap-cond tv)) w1)))))
                              (tb
                               (restore env after-a)
                               (return-from sx (values a (append na (cons (cons (list :effect 'trap-cond)
                                                                                (list 'trap-cond `(not ,tv)))
                                                                          w1))))))))
                    ;; a rare path (*SX-RARE-TRAPS*): a branch of a test on data that writes a slot the other
                    ;; branch does not (the CDC 6600 keeps an exit condition only where an address is out of
                    ;; range or an operand infinite) is the interpreter's, a trap condition, and the instruction
                    ;; is the other branch. The next pc is no such slot: a conditional jump writes it on one
                    ;; branch, and that is the jump (SX-LONE-SLOT-WRITES)
                    (when (and *sx-rare-traps* (not static))
                      (let ((ra (sx-lone-slot-writes wa wb w1)) (rb (sx-lone-slot-writes wb wa w1)))
                        (cond ((and ra (not rb))
                               (return-from sx (values b (cons (cons (list :effect 'trap-cond) (list 'trap-cond tv))
                                                               wb))))
                              ((and rb (not ra))
                               (restore env after-a)
                               (return-from sx (values a (cons (cons (list :effect 'trap-cond)
                                                                     (list 'trap-cond `(not ,tv)))
                                                               wa)))))))
                    ;; variables: equal in both branches, or chosen by the test
                    (loop for cell in env for x in after-a
                          unless (equal (car (cdr cell)) (cdr x))
                            do (setf (car (cdr cell)) (sx-choose tv (cdr x) (car (cdr cell)))))
                    (let* ((na (sx-writes-after wa w1)) (nb (sx-writes-after wb w1))
                           (has-tc (and (not static) (or (some #'sx-trap-cond-p na) (some #'sx-trap-cond-p nb)))))
                      (if has-tc
                          (let ((ta-list (remove-if-not #'sx-trap-cond-p na))
                                (tb-list (remove-if-not #'sx-trap-cond-p nb)))
                            (multiple-value-bind (na1 ga) (sx-guard-traps tv na)
                              (multiple-value-bind (nb1 gb) (sx-guard-traps `(not ,tv) nb)
                                (let ((traps (if (and (= (length ta-list) 1) (= (length tb-list) 1)
                                                      (equal (first ta-list) (first tb-list)))
                                                 ta-list
                                                 (append gb ga))))
                                  (multiple-value-bind (wa1 wb1)
                                      (sx-fold-registers (append na1 w1) (append nb1 w1) w1)
                                    (values (if (equal a b) a (sx-choose tv a b))
                                            (append traps (merge-writes tv wa1 wb1 w1))))))))
                          (multiple-value-bind (wa wb) (sx-fold-registers wa wb w1)
                            (values (if (equal a b) a (sx-choose tv a b))
                                    (merge-writes tv wa wb w1)))))))))))))
      ;; a lane map of core (vec.lisp: (vlanes w (i) expr), (vlanes-le w n (i) expr)): its binding list
      ;; names the lane variable, and is no call; the variable is itself in EXPR (an outer one of that
      ;; name hidden), and the form stays for the matcher, which reads it as a lane map
      ((sx-lane-binder-position form)
       (let* ((k (sx-lane-binder-position form))
              (var (first (nth (1+ k) form)))
              (args nil)
              (base nil))
         (loop for a in (cdr form) for j from 0
               do (when (= j (1+ k)) (setq base w))
                  (if (= j k)
                      (push a args)
                      (multiple-value-bind (v w2) (sx a (if (> j k) (cons (list var var) env) env) w)
                        (setq w w2)
                        (push (sx-primary v) args))))
         ;; what the body wrote, as its lanes leave it (SX-LANE-WRITES): VLANES-LE's count, VLANES' 128 bits
         (let ((new (sx-writes-after w base)))
           (when (and new *sx-fold-lane-writes*)
             (let* ((fwd (reverse args))
                    (n (if (= k 2) (sublis *assume* (second fwd)) (and (integerp (first fwd)) (floor 128 (first fwd)))))
                    (lanes (and (integerp n) (> n 0) n)))
               (setq w (sx-lane-writes new base (list var) lanes (lambda (i) (list (cons var i)))))
               ;; the value, its body now pure, as CANON reads a pure VLANES-LE (match.lisp): a lane map of
               ;; the 128 bits, its low W * N bits where the map has fewer lanes
               (let ((lw (first fwd)) (body (fourth fwd)))
                 (when (and (= k 2) (integerp lw) (> lw 0) lanes (zerop (mod 128 lw)) (<= (* lw lanes) 128)
                            (lane-body-pure-p body))
                   (let ((iota 0))
                     (dotimes (j (floor 128 lw)) (setq iota (logior iota (ash j (* lw j)))))
                     (let ((m (list 'vmap lw (list 'lambda (list var) body) iota)))
                       (return-from sx (values (if (= (* lw lanes) 128) m (list 'wrap (* lw lanes) m)) w)))))))))
         (values (cons (car form) (nreverse args)) w)))
      ;; a VMAP whose lane body writes state (CANON's lane map of a VLANES-LE: match.lisp): the body run with
      ;; its parameters as symbols, the map of its value, and its writes as its lanes leave them
      ((and *sx-fold-lane-writes*
            (eq (car form) 'vmap) (integerp (second form)) (consp (third form)) (eq (car (third form)) 'lambda)
            (consp (cdr (third form))) (listp (second (third form)))
            (= (length (second (third form))) (length (cdddr form)))
            (not (lane-body-pure-p (cddr (third form)))))
       (let* ((lw (second form))
              (params (second (third form)))
              (vectors (loop for a in (cdddr form)
                             collect (multiple-value-bind (v w2) (sx a env w) (setq w w2) (sx-primary v))))
              (base w))
         (multiple-value-bind (v w2) (sx-body (remove-if #'declare-form-p (cddr (third form)))
                                              (append (mapcar (lambda (p) (list p p)) params) env) w)
           (setq w (sx-lane-writes (sx-writes-after w2 base) base params (floor 128 lw)
                                   (lambda (i)
                                     (mapcar (lambda (p a)
                                               (cons p (if (integerp a)
                                                           (ldb (byte lw (* lw i)) a)
                                                           (list 'lane-le lw a i))))
                                             params vectors))))
           (values (list* 'vmap lw (list 'lambda params (sx-primary v)) vectors) w))))
      ;; a lambda (a lane map's) as written, its LET variables put in; where its body reads a place the
      ;; instruction wrote before it, the body run on those writes (VU's RNEXT: R written, then its lanes)
      ((eq (car form) 'lambda)
       (let ((ps (append (mapcar (lambda (p) (list p p)) (second form)) env)) (body (remove-if #'declare-form-p (cddr form))))
         (values (if (or (null w) (let ((*static-guards* nil)) (equal (sx-body body ps w) (sx-body body ps nil))))
                     (list* 'lambda (second form) (sublis (snapshot (remove-if (lambda (b) (member (car b) (second form))) env))
                                                          (cddr form)))
                     (list 'lambda (second form) (sx-primary (sx-body body ps w))))
                 w)))
      ;; a DOTIMES whose count is an expression of fields of at most
      ;; +SX-UNROLL+ (SM53's ALD and AST: SIZE + 1 words): its body for each k, under the
      ;; test count > k where the count is not a constant (a test on fields, which the
      ;; variants decide). Any other loop is not modelled (below)
      ((and (eq (car form) 'dotimes) (consp (second form)))
       (destructuring-bind (var count &optional result) (second form)
         (multiple-value-bind (n w1) (sx count env w)
           (let ((hi (if (integerp n)
                         n
                         (multiple-value-bind (lo hi) (const-range n) (and lo hi (>= lo 0) hi))))
                 (body (remove-if #'declare-form-p (cddr form))))
             ;; a constant count in the source is unrolled when no test in the body reads the pass
             ;; (SX-TESTS-VAR-P: A64's structure loads and stores, straight-line work); one that
             ;; chooses by the pass (the PPC's eight CR fields, which leave values undefined) stays
             ;; unsupported, as it is not modelled
             (when (or (null hi) (> hi +sx-unroll+)
                       (and (not (free-symbols-p (list nil count))) (sx-tests-var-p body var)))
               (throw 'unsupported :unsupported))
             (sx `(progn ,@(loop for k below hi
                                 collect (if (integerp n)
                                             `(let ((,var ,k)) ,@body)
                                             `(if (> ,n ,k) (let ((,var ,k)) ,@body) nil)))
                         ,result)
                 env w1)))))
      ((and (symbolp (car form)) (macro-function (car form))
            (eq (symbol-package (car form)) (find-package :cl)))
       (sx (macroexpand-1 form) env w))
      ;; LUT3 with a table that no assumption fixes: its sum of minterms, each
      ;; a guarded bit of the table, as the cover reads it (a known table is
      ;; folded where the call is simplified, SX-SIMP-CALL)
      ((and (member (car form) '(lut3 lut3-bits)) (= (length form) 6)
            (not (integerp (sublis *assume* (sublis (mapcar (lambda (b) (cons (car b) (cadr b))) env)
                                                     (third form))))))
       (sx (macroexpand-1 form) env w))
      ;; loops, non-local exits, local functions ...: not modelled; the
      ;; whole program has no symbolic result (a CL macro may expand to these
      ;; in one implementation and to something else in another, so refusing
      ;; them is also what keeps results the same everywhere)
      ((and (symbolp (car form)) (special-operator-p (car form)))
       (throw 'unsupported :unsupported))
      ((eq (car form) 'trap-cond)
       (multiple-value-bind (tv w1) (sx (second form) env w)
         (setq tv (sx-primary tv))
         (case (fold-test tv)
           (:false (values nil w1))
           (:true (values t (cons (cons '(:effect trap-cond) '(trap-cond t)) w1)))
           (t (values tv (cons (cons '(:effect trap-cond) (list 'trap-cond tv)) w1))))))
      ;; the instruction's address (DEFCONTROL's PC): PC, known when it is translated; the next pc: its slot
      ((and *sx-control* (equal form (car *sx-control*))) (values 'pc w))
      ((and *sx-control* (equal form (cdr *sx-control*)))
       (let ((written (assoc '(:place (:slot npc)) w :test #'equal)))
         (values (if written (cdr written) '(:slot npc)) w)))
      ;; a scalar field of the state read: its slot, what was written there before if anything
      ((sx-state-field form)
       (let* ((leaf (list :slot (sx-state-field form)))
              (written (assoc (list :place leaf) w :test #'equal)))
         (values (if written (cdr written) leaf) w)))
      (t
       (let ((args nil) (k 0))
         (dolist (a (cdr form))
           (if (state-name-arg-p form k)
               (push a args)
               (multiple-value-bind (v w2) (sx a env w)
                 (setq w w2)
                 (push (if (member (car form) '(:rf :flag)) (sx-index (sx-primary v)) (sx-primary v)) args)))
           (setq k (+ k 1)))
         (let ((call (sx-simp-call (cons (car form) (nreverse args)))))
           ;; a read of a place written before reads what was written
           (let ((written (and (consp call)
                               (or (member (car call) '(:reg :rf :flag)) (member (car call) *pure-fns*)
                                   (and (eq (car call) 'aref) (consp (second call))
                                        (member (car (second call)) *pure-fns*)))
                               (assoc (if (eq (car call) :reg) call (list :place call)) w :test #'equal))))
             (when written (return-from sx (values (cdr written) w))))
           ;; a call that may have an effect (a host function such as a
           ;; memory write, or any function that is neither CL's nor the core
           ;; vocabulary's) is recorded as a write, so it is never dropped
           ;; a call that is given the state (CPU) may read it through it: its definition does not make it a value
           (when (if (and (consp call) (some (lambda (a) (and (symbolp a) (string= (symbol-name a) "CPU"))) (cdr call)))
                     (effectful-by-name-p (car form))
                     (effectful-p (car form)))
             (let ((c (core:find-call (car form))))
               (when c
                 (let ((written (core:call-writes-slots c)))
                   (when written
                     (setq w (remove-if (lambda (p)
                                          (and (consp (car p)) (eq (caar p) :place)
                                               (let ((pl (second (car p))))
                                                 (some (lambda (sl)
                                                         (or (core::same-name-p pl sl)
                                                             (and (consp pl)
                                                                  (or (and (eq (car pl) :rf)
                                                                           (core::same-name-p (second pl) sl))
                                                                      (and (symbolp (car pl))
                                                                           (let ((sn (symbol-name (car pl)))
                                                                                 (tn (symbol-name sl)))
                                                                             (and (>= (length sn) (length tn))
                                                                                  (string= (subseq sn (- (length sn) (length tn))) tn))))))))
                                                       written))))
                                        w))))))
             (push (cons (list :effect (car form)) call) w))
           (values call w))))))

  (defvar *sx-rare-traps* nil
    "with it (SYMEXEC-TRAPS), a branch of a test on data that writes a slot the other does not is a trap
     condition (SX-LONE-SLOT-WRITES): what a rare path keeps beside the result is the interpreter's")

  (defun sx-writes-after (w base)
    "the writes W made after BASE (W is BASE with them pushed on)"
    (loop for tail on w until (eq tail base) collect (car tail)))

  (defun sx-trap-cond-p (p)
    "is write P a (trap-cond ...) effect?"
    (and (consp (car p)) (eq (caar p) :effect) (eq (second (car p)) 'trap-cond)))

  (defun sx-always-traps-p (writes)
    "does WRITES (a branch's writes after BASE) contain an unconditional (trap-cond TEST)?"
    (some (lambda (p)
            (and (sx-trap-cond-p p) (consp (cdr p)) (eq (fold-test (second (cdr p))) :true)))
          writes))

  (defun sx-guard-traps (test writes)
    "extract (trap-cond ...) entries from WRITES (newest first, after BASE), returning
     (values stripped-writes guarded-trap-entries) with each trap condition guarded by TEST"
    (let ((kept nil) (traps nil))
      (dolist (p writes)
        (if (sx-trap-cond-p p)
            (let ((cond (cond ((eq (cdr p) :unknown) :unknown)
                              ((eq (fold-test (second (cdr p))) :true) test)
                              (t `(and ,test ,(second (cdr p)))))))
              (push (cons (car p) (if (eq cond :unknown) :unknown (list 'trap-cond cond))) traps))
            (push p kept)))
      (values (nreverse kept) (nreverse traps))))

  (defun sx-lone-slot-writes (wa wb base)
    "the slots ((:place (:slot s))) WA writes after BASE that WB does not"
    (let ((nb (sx-writes-after wb base)))
      (loop for p in (sx-writes-after wa base)
            when (and (consp (car p)) (eq (caar p) :place) (consp (second (car p))) (eq (car (second (car p))) :slot)
                      (not (eq (second (second (car p))) 'npc))
                      (not (assoc (car p) nb :test #'equal)))
              collect (car p))))

  (defvar *trap-place* nil
    "a place form, or nil. With one, SYMEXEC reads (if TEST (raise ...) ELSE)
     whose TEST is not decided when the instruction is translated
     (*STATIC-TEST-P*) as SPLIT-TRAPS reads every such form (docs/norm.md,
     \"Trap conditions in isel\"): the instruction is ELSE, and the place is
     written with its value so far (the place itself: no condition yet) or'ed
     with (b2i TEST). A test on fields alone stays a guard (LONE-EFFECT-P)")

  (defun sx-reads-state-p (x)
    "does X read the guest's state at run time: a register (:reg, :rf, :flag), a place of the CPU (an
     accessor of CPU), or memory?"
    (cond ((eq x 'cpu) t)
          ((atom x) nil)
          ((eq (car x) 'quote) nil)
          ((member (car x) '(:reg :rf :flag :slot :fpr)) t)
          (t (or (sx-reads-state-p (car x)) (sx-reads-state-p (cdr x))))))

  (defun sx-trap (test w)
    "the writes W and one more trap condition TEST, in *TRAP-PLACE*"
    (let* ((key (list :place *trap-place*))
           (old (assoc key w :test #'equal)))
      (cons (cons key `(logior ,(if old (cdr old) *trap-place*) (b2i ,test))) w)))

  (defvar *static-test-p* nil
    "a function (test) -> true when TEST is decided when the instruction is
     translated (a front-end's: fields only); nil: none is")
  (defvar *static-guards* nil
    "the static tests (or their negations) symexec took for granted, leaving
     out a branch with an effect")

  (defun lone-effect-p (wx wy base)
    "does the branch whose writes are WX do an effect (a host call) that the
     branch with WY does not?"
    (some (lambda (p)
            (and (not (member p base :test #'eq))
                 (or (eq (car p) :unsupported)
                     (and (consp (car p)) (eq (caar p) :effect)
                          (not (member p wy :test #'equal))))))
          wx))

  (defun lone-raise-only-p (wx wy base)
    "is each effect the branch whose writes are WX does and the branch with WY does not a raise (core's
     RAISE), and is there one?"
    (let ((own (remove-if-not (lambda (p)
                                (and (not (member p base :test #'eq))
                                     (or (eq (car p) :unsupported)
                                         (and (consp (car p)) (eq (caar p) :effect)
                                              (not (member p wy :test #'equal))))))
                              wx)))
      (and own
           (every (lambda (p) (and (consp (car p)) (symbolp (second (car p)))
                                   (string= (symbol-name (second (car p))) "RAISE")))
                  own))))

  (defun sx-simp-call (call)
    "collapse redundant bit-field/dpb chains during symbolic execution so
     per-lane vector updates stay linear in the number of lanes"
    (cond
      ((and *sx-seeds* (member (car call) '(bit-at bit-field)))
       (seed-fold-rf-call call *sx-seeds* *sx-seeds-used*))
      ;; (dpb (wrap w x) (byte w 0) x) or (dpb (bit-field x p w) (byte w p) x) = x
      ((and (eq (car call) 'dpb) (= (length call) 4)
            (consp (third call)) (eq (car (third call)) 'byte)
            (integerp (second (third call))) (integerp (third (third call))))
       (let ((v (second call)) (w (second (third call))) (p (third (third call))) (old (fourth call)))
         (cond ((and (= p 0) (consp v) (eq (car v) 'wrap) (eql (second v) w) (equal (third v) old)) old)
               ((and (consp v) (eq (car v) 'bit-field) (equal (second v) old)
                     (eql (third v) p) (eql (fourth v) w))
                old)
               (t call))))
      ;; (bit-field (dpb v (byte w2 p2) old) p1 w1) skips disjoint dpb
      ((and (eq (car call) 'bit-field) (= (length call) 4)
            (integerp (third call)) (integerp (fourth call))
            (consp (second call)) (eq (car (second call)) 'dpb) (= (length (second call)) 4)
            (consp (third (second call))) (eq (car (third (second call))) 'byte)
            (integerp (second (third (second call)))) (integerp (third (third (second call)))))
       (let* ((d (second call)) (p1 (third call)) (w1 (fourth call))
              (w2 (second (third d))) (p2 (third (third d))))
         (if (or (<= (+ p1 w1) p2) (<= (+ p2 w2) p1))
             (sx-simp-call `(bit-field ,(fourth d) ,p1 ,w1))
             call)))
      ;; (wrap w1 (dpb v (byte w2 p2) old)) skips high dpb
      ((and (eq (car call) 'wrap) (= (length call) 3) (integerp (second call))
            (consp (third call)) (eq (car (third call)) 'dpb) (= (length (third call)) 4)
            (consp (third (third call))) (eq (car (third (third call))) 'byte)
            (integerp (third (third (third call)))) (>= (third (third (third call))) (second call)))
       (sx-simp-call `(wrap ,(second call) ,(fourth (third call)))))
      ;; (lut3 n table a b c) with a table that is a constant, or a field the
      ;; variant assumes: the plain logic operation of that table
      ;; (LUT3-EXPRESSION), so that the cover sees AND, OR, XOR and NOT and no
      ;; table (the Switch 2 plan's H7)
      ((and (member (car call) '(lut3 lut3-bits)) (= (length call) 6) (integerp (second call))
            (integerp (sublis *assume* (third call))) (<= 0 (sublis *assume* (third call)) 255))
       (lut3-expression (second call) (sublis *assume* (third call)) (fourth call) (fifth call) (sixth call)))
      (t call)))

  (defun sx-choose (test a b)
    "the value TEST chooses from A (true) and B; :unknown when either is"
    (cond ((or (eq a :unknown) (eq b :unknown)) :unknown)
          ((equal a b) a)
          ;; factor common DPB outer shell so sequential per-lane IF/SETQ stays
          ;; linear instead of doubling per lane (PSHUFB, BLENDV*, PBLENDW)
          ((and (consp a) (consp b) (eq (car a) 'dpb) (eq (car b) 'dpb)
                (equal (third a) (third b)) (equal (fourth a) (fourth b)))
           `(dpb ,(sx-choose test (second a) (second b)) ,(third a) ,(fourth a)))
          ((and (consp a) (eq (car a) 'dpb) (equal (fourth a) b)
                (consp (third a)) (eq (car (third a)) 'byte)
                (integerp (second (third a))) (integerp (third (third a))))
           (let ((w (second (third a))) (p (third (third a))))
             `(dpb ,(sx-choose test (second a) (sx-simp-call (if (= p 0) `(wrap ,w ,b) `(bit-field ,b ,p ,w))))
                   ,(third a) ,b)))
          ((and (consp b) (eq (car b) 'dpb) (equal (fourth b) a)
                (consp (third b)) (eq (car (third b)) 'byte)
                (integerp (second (third b))) (integerp (third (third b))))
           (let ((w (second (third b))) (p (third (third b))))
             `(dpb ,(sx-choose test (sx-simp-call (if (= p 0) `(wrap ,w ,a) `(bit-field ,a ,p ,w))) (second b))
                   ,(third b) ,a)))
          (t `(if ,test ,a ,b))))

  (defparameter *effectful-vocabulary*
    '("MEM-WRITE" "WMEM-WRITE" "SMEM-WRITE" "SET-MEM" "RAISE" "BRANCH-TO" "NULLIFY" "SET-REG-LOAD" "END-BLOCK"
      "PUSH-TOKEN" "POP-TOKEN" "UNSOURCED" "NO-CORE-BODY")
    "core vocabulary forms that have an effect (guest memory writes, an
     exception, a write of the next pc, the end of a block, a control
     stack's push and pop, what no source says: docs/norm.md)")

  (defparameter *guarded-effects* '("PUSH-TOKEN" "POP-TOKEN")
    "effects that a test may guard: where one branch of a test does such an
     effect and the other does not, the effect is (if test call :none), not
     :unknown (a translator follows a control stack's push and pop under
     their conditions: spvxl.lisp)")

  (defvar *pure-defs* (make-hash-table :test 'eq)
    "a function name -> :pure, :impure, or :pending while its definition is read (PURE-DEFINITION-P)")

  (defun pure-definition-p (f)
    "is F a function of values: its Lisp definition (%FN-LAMBDA) reads no state, writes nothing but its own
     variables and calls only such functions (the CDC 6600's floating point: (cdc60-fadd v1 v2 round double
     f175))? A call of one is a value for symexec, not an effect. A function that reads a global variable that
     is no constant, or names the state (CPU), is not; one being read is taken as pure (a recursion)"
    (let ((known (gethash f *pure-defs*)))
      (cond ((eq known :impure) nil)
            (known t)
            (t (let ((def (and (symbolp f) (fboundp f) #+ctil (%fn-lambda f) #-ctil nil)))
                 (setf (gethash f *pure-defs*) :pending)
                 (let ((ok (and def (pure-forms-p (cdr def) (lambda-list-variables (car def))))))
                   (setf (gethash f *pure-defs*) (if ok :pure :impure))
                   ok))))))

  (defun lambda-list-variables (ll)
    "the variables a lambda list binds (its keywords left out, a default's form not read)"
    (loop for x in ll
          unless (member x '(&optional &rest &key &aux &body &allow-other-keys))
            collect (if (consp x) (if (consp (car x)) (second (car x)) (car x)) x)))

  (defun pure-forms-p (forms locals)
    (every (lambda (x) (pure-form-p x locals)) forms))

  (defun pure-form-p (x locals)
    "does X, a form with the variables LOCALS bound, compute a value with no effect and no read of state?"
    (cond ((symbolp x) (or (null x) (eq x t) (keywordp x) (member x locals) (constantp x)))
          ((atom x) t)
          ((eq (car x) 'quote) t)
          ((member (car x) '(declare)) t)
          ((eq (car x) 'the) (pure-form-p (third x) locals))
          ((member (car x) '(progn if block)) (pure-forms-p (if (eq (car x) 'block) (cddr x) (cdr x)) locals))
          ((member (car x) '(return-from)) (pure-forms-p (cddr x) locals))
          ((member (car x) '(let let*))
           (let ((vars (mapcar (lambda (b) (if (consp b) (car b) b)) (second x))))
             (and (every (lambda (b) (or (atom b) (pure-form-p (second b) (if (eq (car x) 'let*) (append vars locals) locals))))
                         (second x))
                  (pure-forms-p (cddr x) (append vars locals)))))
          ((and (eq (car x) 'multiple-value-bind) (consp (cdr x)) (listp (second x)) (consp (cddr x)))
           (and (pure-form-p (third x) locals)
                (pure-forms-p (cdddr x) (append (second x) locals))))
          ((and (eq (car x) 'multiple-value-setq) (consp (cdr x)) (listp (second x)) (consp (cddr x)))
           (and (every (lambda (v) (member v locals)) (second x))
                (pure-form-p (third x) locals)))
          ((and (eq (car x) 'nth-value) (= (length x) 3))
           (and (pure-form-p (second x) locals)
                (pure-form-p (third x) locals)))
          ((eq (car x) 'setq)
           (loop for (v e) on (cdr x) by #'cddr always (and (member v locals) (pure-form-p e locals))))
          ((eq (car x) 'tagbody) (every (lambda (y) (or (atom y) (pure-form-p y locals))) (cdr x)))
          ((eq (car x) 'go) t)
          ((not (symbolp (car x))) nil)
          ((special-operator-p (car x)) nil)
          ((macro-function (car x)) (pure-form-p (macroexpand-1 x) locals))
          ;; a read of a mutable object it was given (a structure's slot, an array's element: the state passed
          ;; in, a CPU) is a read of state
          ((member (symbol-name (car x)) '("%STRUCT-REF" "AREF" "SVREF" "ELT" "SCHAR" "CHAR" "BIT" "SBIT")
                   :test #'string=)
           nil)
          ;; a call: its arguments, and a function that is CL's or the vocabulary's without effect, or one whose
          ;; own definition is pure
          (t (and (pure-forms-p (cdr x) locals)
                  (not (member (symbol-name (car x)) *effectful-vocabulary* :test #'string=))
                  (let ((p (symbol-package (car x))))
                    (if (and p (member (package-name p) '("COMMON-LISP" "CORE") :test #'string=))
                        (not (host-function-p (car x)))
                        (pure-definition-p (car x))))))))

  (defun effectful-by-name-p (f)
    "may a call of F have an effect, from what F is (a host function, the effectful vocabulary, any
     function outside CL and the core vocabulary), its definition not read"
    (and (symbolp f) (not (keywordp f)) (not (member f *pure-fns*))
         (or (core:find-call f)
             (member (symbol-name f) *effectful-vocabulary* :test #'string=)
             (let ((p (symbol-package f)))
               (not (and p (member (package-name p) '("COMMON-LISP" "CORE") :test #'string=)
                         (not (host-function-p f))))))))

  (defun effectful-p (f)
    "may a call of F have an effect: EFFECTFUL-BY-NAME-P, unless, under *SX-STATE-VIEW*, F is a function of
     the description (no host function, none of isel's own: TRAP-COND is a marker whose body does nothing)
     whose definition is pure (PURE-DEFINITION-P)"
    (and (effectful-by-name-p f)
         (not (and *sx-state-view* (not (core:find-call f))
                   (not (eq (symbol-package f) (find-package :isel)))
                   (pure-definition-p f)))))

  (defun host-function-p (f)
    (and (not (eq f 'core:host-tsc)) (member f core::*ctil-hosts* :key #'car)))

  (defun sx-register-place (p)
    "the register a write P is of, whole ((:place (:rf F))) or by a field ((:place (:flag F f ...))):
     (values F :whole or :field), nil for another write"
    (let ((x (and (consp (car p)) (eq (car (car p)) :place) (consp (second (car p))) (second (car p)))))
      (cond ((and x (eq (car x) :rf) (= (length x) 2)) (values (second x) :whole))
            ((and x (eq (car x) :flag) *sx-field-position* (funcall *sx-field-position* x))
             (values (second x) :field))
            (t nil))))

  (defun sx-register-value (f writes start)
    "register F after WRITES (oldest first) of it from START: a whole write replaces, a field write
     puts its bits in"
    (let ((v start))
      (dolist (p writes v)
        (multiple-value-bind (r kind) (sx-register-place p)
          (when (equal r f)
            (if (eq kind :whole)
                (setq v (cdr p))
                (multiple-value-bind (width pos) (funcall *sx-field-position* (second (car p)))
                  (setq v `(dpb ,(cdr p) (byte ,width ,pos) ,v)))))))))

  (defun sx-new-writes (w base)
    "the writes of W before its tail BASE (a branch's own, newest first)"
    (loop for tail on w until (eq tail base) collect (car tail)))

  (defun sx-fold-registers (wa wb base)
    "WA and WB, the writes after a test's two branches (each its own, newest first, before BASE),
     with each register a branch writes by fields, and either writes whole, made one whole write in
     each branch: its value at the test (BASE's writes of it) with the branch's writes of it in order"
    (if (null *sx-field-position*)
        (values wa wb)
        (let* ((na (sx-new-writes wa base)) (nb (sx-new-writes wb base)) (regs nil))
          (dolist (p (append na nb))
            (multiple-value-bind (f kind) (sx-register-place p)
              (when (and (eq kind :field)
                         (some (lambda (q) (multiple-value-bind (g k) (sx-register-place q)
                                             (and (equal g f) (eq k :whole))))
                               (append na nb base)))
                (pushnew f regs :test #'equal))))
          (dolist (f regs (values wa wb))
            (let ((at (sx-register-value f (reverse base) (list :rf f)))
                  (mine (lambda (p) (equal (sx-register-place p) f))))
              (flet ((fold (n)
                       (append (list (cons (list :place (list :rf f)) (sx-register-value f (reverse n) at)))
                               (remove-if mine n)
                               base)))
                (setq wa (fold (sx-new-writes wa base)) wb (fold (sx-new-writes wb base)))))))))

  (defun merge-writes (test wa wb base)
    "the writes after two branches: a place written differently is (if TEST a
     b); one written by one branch only keeps its old value in the other
     (the place itself: (:reg r), or the place form); a variable written by
     one branch only, or an effect done by one only, is :unknown. A store
     each branch does the same number of times (A64's STP: two stores of a
     size its opc chooses; STR (SIMD&FP): one of the size its size field
     chooses) is that many stores in their order, the k-th of one branch
     chosen with the k-th of the other"
    (let ((out base) (done nil))
      (dolist (p (append wa wb))
        (unless (or (member p base :test #'eq) (member (car p) done :test #'equal))
          (push (car p) done)
          (let* ((a (assoc (car p) wa :test #'equal)) (b (assoc (car p) wb :test #'equal))
                 ;; an effect's own occurrences in each branch, the oldest first
                 (store-p (and (consp (car p)) (eq (caar p) :effect)
                               (member (second (car p)) '(mem-write wmem-write smem-write))))
                 (own-pair (when store-p
                             (flet ((own (w) (reverse (remove-if-not (lambda (q) (equal (car q) (car p)))
                                                                     (sx-writes-after w base)))))
                               (cons (own wa) (own wb)))))
                 (many (and own-pair (car own-pair) (= (length (car own-pair)) (length (cdr own-pair))) own-pair))
                 (guarded-stores (and own-pair (not many)
                                      (or (and (car own-pair) (null (cdr own-pair)))
                                          (and (null (car own-pair)) (cdr own-pair)))
                                      (and *static-test-p* (not (funcall *static-test-p* test)))
                                      own-pair)))
            (cond
              (many
               (loop for x in (car many) for y in (cdr many)
                     do (push (cons (car p) (if (equal (cdr x) (cdr y)) (cdr x) (sx-choose test (cdr x) (cdr y))))
                              out)))
              (guarded-stores
               (let ((sa (car guarded-stores)))
                 (dolist (s (or sa (cdr guarded-stores)))
                   (push (cons (car p) (if sa (sx-choose test (cdr s) :none) (sx-choose test :none (cdr s)))) out))))
              (t (push (cons (car p)
                        (cond ((and a b (equal (cdr a) (cdr b))) (cdr a))
                              ((and (consp (car p)) (eq (caar p) :effect)
                                    (member (symbol-name (second (car p))) *guarded-effects* :test #'string=))
                               (sx-choose test (if a (cdr a) :none) (if b (cdr b) :none)))
                              ((and (consp (car p)) (eq (caar p) :effect)) :unknown)
                              ((and a b) (sx-choose test (cdr a) (cdr b)))
                              ;; written by one branch only: the other keeps the old value
                              ((and (consp (car p)) (eq (caar p) :reg))
                               (if a (sx-choose test (cdr a) (car p)) (sx-choose test (car p) (cdr b))))
                              ((and (consp (car p)) (eq (caar p) :place))
                               (let ((old (second (car p))))
                                 (if a (sx-choose test (cdr a) old) (sx-choose test old (cdr b)))))
                              (t :unknown)))
                       out))))))
      out))

  ;; ---- trap conditions, for every ISA (docs/norm.md, topic 3) -------------------
  ;; An instruction that raises on data is written (if TEST (raise ...) BODY):
  ;; SPLIT-TRAPS reads it as BODY under the trap condition TEST, so the value
  ;; is BODY's when no TEST holds and the plan carries the conditions (a
  ;; recompiler tests them and leaves for the interpreter, which raises).

  (defvar *sx-own-blocks* nil
    "the names of the blocks SPLIT-TRAPS is inside of: a RETURN-FROM to any other block leaves the instruction")

  (defun instruction-exit-p (x)
    "is X a RETURN-FROM of a block the instruction's body does not make (*SX-OWN-BLOCKS*): the instruction ends
     there (the CDC 6600's error exit ends its step so), what it wrote before kept"
    (and *sx-state-view* (consp x) (eq (car x) 'return-from) (consp (cdr x)) (not (member (second x) *sx-own-blocks*))))

  (defun trap-record-p (y)
    "is Y a write a raise records before it raises: a SETF, a memory write, or such writes under a test (the
     CDC 6600 writes its exit word only where RA is in memory)"
    (or (atom y) ; a value left: no effect (the CDC 6600's branch-to ends in NIL)
        (and (consp y)
         (or (eq (car y) 'setf)
             (and (symbolp (car y)) (member (symbol-name (car y)) '("MEM-WRITE") :test #'string=))
             (and (member (car y) '(when if)) (cddr y) (every #'trap-record-p (cddr y)))
             (and (eq (car y) 'progn) (every #'trap-record-p (cdr y)))))))

  (defun trap-raise-p (x)
    "a raise: core's (raise kind ...); the pre-norm (setf (X-exc cpu) code)
     of an ISA's own RAISE once expanded; an exit of the instruction
     (INSTRUCTION-EXIT-P); or a PROGN of state writes (TRAP-RECORD-P) ending
     in one (MIPS's RAISE-ADDRESS: BadVAddr, then the exception): what the
     exception records happens only when it is raised, so it belongs to the
     trap, not to the instruction's result"
    (and (consp x)
         (or (and (symbolp (car x)) (eq (symbol-package (car x)) (find-package :core))
                  (string= (symbol-name (car x)) "RAISE"))
             (and (eq (car x) 'setf) (= (length x) 3) (consp (second x)) (symbolp (car (second x)))
                  (let ((n (symbol-name (car (second x)))))
                    (and (> (length n) 4) (string= (subseq n (- (length n) 4)) "-EXC"))))
             (instruction-exit-p x)
             (and (eq (car x) 'progn) (cdr x)
                  (trap-raise-p (car (last x)))
                  ;; the writes before: under *SX-STATE-VIEW* any a raise records (TRAP-RECORD-P), else SETFs
                  (every (if *sx-state-view* #'trap-record-p (lambda (y) (and (consp y) (eq (car y) 'setf))))
                         (butlast (cdr x)))))))

  (defun trap-cond (test)
    "a marker: symexec records the call (with TEST over the instruction's
     inputs) as an effect, which SYMEXEC-TRAPS takes out as a trap condition"
    test)

  (defun split-traps (forms)
    "FORMS with each (if TEST (raise ...) ELSE) replaced by (progn
     (trap-cond TEST) ELSE), and (when TEST (raise ...)) by (trap-cond TEST);
     a raise whose TEST is false with no input read (an Alpha /V qualifier
     the encoding lacks: (when (= 0 1) ...)) is no trap, only ELSE"
    (labels ((never (test) (let ((*assume* nil)) (eq (fold-test test) :false)))
             (walk (x)
               (cond ((atom x) x)
                     ((eq (car x) 'quote) x)
                     ;; a block inside the body: a RETURN-FROM to it does not leave the instruction
                     ((and (eq (car x) 'block) (consp (cdr x)))
                      (let ((*sx-own-blocks* (cons (second x) *sx-own-blocks*)))
                        (list* 'block (second x) (mapcar #'walk (cddr x)))))
                     ((and (eq (car x) 'if) (= (length x) 4) (trap-raise-p (third x)))
                      (if (never (second x))
                          (walk (fourth x))
                          (list 'progn (list 'trap-cond (walk (second x))) (walk (fourth x)))))
                     ((and (eq (car x) 'if) (= (length x) 4) (trap-raise-p (fourth x)))
                      (let ((nt (list 'not (walk (second x)))))
                        (if (never nt)
                            (walk (third x))
                            (list 'progn (list 'trap-cond nt) (walk (third x))))))
                     ((and (member (car x) '(if when)) (= (length x) 3) (trap-raise-p (third x)))
                      (if (never (second x)) nil (list 'trap-cond (walk (second x)))))
                     (t (mapcar #'walk x)))))
      ;; a body that is one block is the instruction's own (the CDC 6600's C60-SEM): a RETURN-FROM to it ends
      ;; the instruction, so it is no block of the body's
      (if (and (= (length forms) 1) (consp (first forms)) (eq (car (first forms)) 'block) (consp (cdr (first forms))))
          (list (list* 'block (second (first forms)) (mapcar #'walk (cddr (first forms)))))
          (mapcar #'walk forms))))

  (defun symexec-traps (forms)
    "what the canonical FORMS write when no trap condition holds (SYMEXEC of
     SPLIT-TRAPS), latest first, and their trap conditions in order"
    (let ((w (let ((*sx-rare-traps* *sx-state-view*)) (symexec (split-traps forms)))))
      (values (remove-if (lambda (x) (equal (car x) '(:effect trap-cond))) w)
              (loop for x in (reverse w)
                    when (equal (car x) '(:effect trap-cond))
                      collect (if (eq (cdr x) :unknown) :unknown (second (cdr x)))))))

  (defun symexec (body &optional env)
    "-> the writes of BODY (alist place -> expression), latest first, and the
     final environment"
    (let* ((env (mapcar (lambda (b) (list (car b) (cdr b))) env))
           (w (catch 'unsupported
                (multiple-value-bind (v w) (sx-body body env nil)
                  (declare (ignore v))
                  (list w)))))
      (if (eq w :unsupported)
          (values (list (cons :unsupported :unknown))
                  (mapcar (lambda (b) (list (car b) :unknown)) env))
          (values (car w) env)))))
