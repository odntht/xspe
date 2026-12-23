;;;; state3d.lisp - the 3D class's methods as places of the abstract graphics state, read both ways.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A program sets a part of the 3D engine's state by several methods. DEFINE-MX-STATE says what each of them gives:
;;;;
;;;;   (define-mx-state colour
;;;;     (set-blend (i 8) ((blend i enable) (field enable)))
;;;;     (set-blend-color-op ()
;;;;       ((blend :all color-op) (name blend-op v) (is set-blend-state-per-target enable false))) ...)
;;;;
;;;; A clause is a place of the state (src/core/gfx/gfx.lisp), the value that the method gives it, and the tests under
;;;; which it does. A place's element is the method's own (I), :ALL, every element, or a number. Values:
;;;;
;;;;   (field F)          the field as it is
;;;;   (bits F ...)       one-bit fields, the first the lowest bit
;;;;   (name KIND F)      a value with a name in the class header, as DEFINE-MX-NAMES gives it to a canonical one
;;;;   (low N F NAME)     the low N bits; the others are those of the value NAME
;;;;   (float F)          the bits of a single float
;;;;   (constant KIND X)  the value X of the canonical KIND, whatever the method holds
;;;;   (truth TEST)       1 where TEST holds of the method's own fields, else 0: (in F X ...), one of these values, and
;;;;                      AND, OR and NOT of such
;;;;
;;;; Tests: (is METHOD F X) and (is-not METHOD F X), X a value's name or a number; an array method's own element.
;;;; Method, field and value names are the class header's ([OPENGPUDOC]), looked up in the class tables (mxcls.lisp).
;;;;
;;;; Read forward it is the guest's: MX-STATE-DERIVE gives the state from a channel's registers. The build stops unless
;;;; exactly one clause gives each place, whatever the tested registers hold.
;;;;
;;;; Read backward it is the host's: MX-STATE-METHODS gives the methods that put a card in a state. A register that is
;;;; only tested is a switch. For each setting of the switches the build picks one clause for each place, and at run
;;;; time the shortest setting that can say the state is taken: one equation for all targets when they are equal, one
;;;; for each when not. A method that gives two places one value (a one-sided stencil's back face is the front's) can
;;;; say them when they are equal. A place that one of several methods gives, by what another method holds that is itself a
;;;; place's (the depth bias by the polygon mode), is given by all of them. For the TRUTHs of one method the build goes
;;;; through its fields' values and takes the first that give them, those of DEFINE-MX-STATE-PREFER before the others.
;;;; A place that shows nothing in this state is free (DEFINE-MX-STATE-FREE): the equation
;;;; of a target that does not blend need not be equal to the others', nor one that the class has. MX-STATE-KNOWN-P is 0
;;;; for a state that the class cannot say, as one with an operation of the RSX's own.
;;;;
;;;; The order of the methods. Each writes a register of its own, and nothing reads one before the draw, so any order
;;;; gives the same state. They go by their numbers, which makes the fewest headers. A method that acts by itself has no
;;;; clause here: MX-STATE-ONLY-STORES stops the build at one, as its place in the order would be its effect's to say.
;;;;
;;;; This file needs mxcls.lisp and core alone, so that a host back end can load it without the guest's engines.

(in-package :dev.gpu.nvgpu)

(eval-when (:compile-toplevel :load-toplevel :execute)

  (defvar *mx-names* nil "((kind function (method field) (what fallback) (canonical name...) ...) ...)")
  (defvar *mx-state-prefer* nil "((group (method (field value...) ...) ...) ...): the values that a host sends first")
  (defvar *mx-state* nil "((group (method count clause...) ...) ...); a clause (place value test...)")

  (defvar *mx-state-free* nil "((group ((group field...) (group field value)...) ...) ...): when places show nothing")
  (defvar *mx-state-gates* nil "((group (group field gate) ...) ...): a place that is 0 where the field GATE is 0")

  (defun mx-same-name (a b) (string= (symbol-name a) (symbol-name b)))
  (defun mx-named (x alist) (find x alist :key #'first :test #'mx-same-name))
  (defun mx-is-word (x name) (and (symbolp x) x (string= (symbol-name x) name)))

  (defun mx-number-of (engine method field x)
    "X, a number or a name of the values of METHOD's FIELD, as a number"
    (if (integerp x)
        x
        (or (second (mx-named x (cdddr (mx-field-find engine method field))))
            (error "~S ~A ~A has no value ~A" engine method field x))))

  ;; the names
  (defun mx-names-of (kind) (or (mx-named kind *mx-names*) (error "no DEFINE-MX-NAMES of ~A" kind)))
  (defun mx-names-codes (engine kind)
    "((canonical code, number...) ...)"
    (destructuring-bind (k fn (method field) odd &rest rows) (mx-names-of kind)
      (declare (ignore fn odd))
      (mapcar (lambda (r) (cons (gfx-enum-code k (symbol-name (first r)))
                                (mapcar (lambda (n) (mx-number-of engine method field n)) (rest r))))
              rows)))

  ;; the clauses
  (defun mx-method-row (m) "(METHOD () ...) or (METHOD (I count) ...) as (METHOD count ...)"
    (list* (first m) (second (second m)) (cddr m)))
  (defun mx-state-group (group) (rest (or (mx-named group *mx-state*) (error "no DEFINE-MX-STATE of ~A" group))))
  (defun mx-state-count (group method)
    "the elements of METHOD in GROUP, nil when it is no array"
    (second (mx-named method (mx-state-group group))))
  (defun mx-place-key (place)
    "(group field), and the element when it is a number: what names a place"
    (list* (symbol-name (first place)) (symbol-name (car (last place)))
           (and (integerp (second place)) (list (second place)))))
  (defun mx-state-places (group)
    "((key (method clause) ...) ...): each place's writers"
    (let ((out nil))
      (dolist (m (mx-state-group group) (reverse out))
        (dolist (c (cddr m))
          (let* ((key (mx-place-key (first c))) (at (assoc key out :test #'equal)))
            (if at
                (setf (cdr at) (append (cdr at) (list (list m c))))
                (push (list key (list m c)) out)))))))
  (defun mx-place-field (key) (gfx-find-field (intern (first key) :core) (intern (second key) :core)))
  (defun mx-array-p (key) "the elements of KEY's place, nil for one place"
    (and (null (third key)) (core::gff-index (mx-place-field key))))
  (defun mx-place-form (gfx key element)
    "the place of KEY in the form GFX, at ELEMENT of an array"
    `(gfx-ref ,gfx ,(intern (first key) :core)
              ,@(cond ((third key) (list (third key))) ((mx-array-p key) (list element)))
              ,(intern (second key) :core)))

  (defun mx-free-form (group gfx key element)
    "a test, true where KEY's place shows nothing in GFX, or nil when it always does"
    (dolist (row (rest (mx-named group *mx-state-free*)) nil)
      (destructuring-bind ((g &rest fields) &rest tests) row
        (when (and (string= (symbol-name g) (first key))
                   (or (null fields) (member (second key) fields :key #'symbol-name :test #'string=)))
          (return `(or ,@(mapcar (lambda (x)
                                   `(= ,(mx-place-form gfx (list (symbol-name (first x)) (symbol-name (second x))) element)
                                       ,(third x)))
                                 tests)))))))
  (defun mx-gate-of (group key)
    "the key of the field that turns KEY's place off, or nil"
    (dolist (row (rest (mx-named group *mx-state-gates*)) nil)
      (destructuring-bind (g field gate) row
        (when (and (string= (symbol-name g) (first key)) (string= (symbol-name field) (second key)))
          (return (list (first key) (symbol-name gate)))))))
  (defun mx-said-form (group gfx key element)
    "what a host says of KEY's place: its value, or 0 where its gate is off"
    (let ((gate (mx-gate-of group key)) (place (mx-place-form gfx key element)))
      (if gate `(if (= ,(mx-place-form gfx gate element) 0) 0 ,place) place)))

  ;; what is tested
  (defun mx-test-key (test) (list (symbol-name (second test)) (symbol-name (third test))))
  (defun mx-state-tests (group)
    "the distinct (method field) that GROUP's clauses test"
    (let ((out nil))
      (dolist (m (mx-state-group group) (reverse out))
        (dolist (c (cddr m))
          (dolist (x (cddr c))
            (pushnew (list (second x) (third x)) out :test (lambda (a b) (every #'mx-same-name a b))))))))
  (defun mx-tested-values (engine group what)
    "the numbers that GROUP's clauses test WHAT, a (method field), for"
    (let ((out nil))
      (dolist (m (mx-state-group group) (reverse out))
        (dolist (c (cddr m))
          (dolist (x (cddr c))
            (when (every #'mx-same-name what (list (second x) (third x)))
              (pushnew (mx-number-of engine (second x) (third x) (fourth x)) out)))))))
  (defun mx-test-holds (engine test env)
    "does TEST hold where ENV, ((key . number) ...), has the tested field's values?"
    (let ((same (eql (cdr (assoc (mx-test-key test) env :test #'equal))
                     (mx-number-of engine (second test) (third test) (fourth test)))))
      (if (mx-is-word (first test) "IS") same (not same))))
  (defun mx-environments (engine group what)
    "every ENV of the fields WHAT: each of the tested numbers, and one more where the field has more"
    (if (null what)
        (list nil)
        (let* ((w (first what)) (f (mx-field-find engine (first w) (second w)))
               (tested (mx-tested-values engine group w))
               (more (loop for k from 0 unless (member k tested) return k))
               (all (if (< more (ash 1 (+ 1 (- (second f) (third f))))) (append tested (list more)) tested)))
          (loop for e in (mx-environments engine group (rest what))
                append (mapcar (lambda (v) (cons (cons (mapcar #'symbol-name w) v) e)) all)))))
  (defun mx-values-check (engine group)
    "stop when a method's own names are not the ones that its clause's value takes for it"
    (dolist (m (mx-state-group group))
      (dolist (c (cddr m))
        (let ((k (symbol-name (first (second c)))))
          (let ((a (second (second c))) (b (third (second c))) (name (fourth (second c))))
            (cond ((string= k "NAME")
                   ;; each value is the one of that name in KIND's own method: a method may lack some
                   (destructuring-bind (of field) (third (mx-names-of a))
                     (dolist (x (cdddr (mx-field-find engine (first m) b)))
                       (unless (member x (cdddr (mx-field-find engine of field)) :test #'equal)
                         (error "the value ~A of ~A is not that of ~A" x (first m) of)))))
                  ((string= k "LOW")
                   (let ((base (mx-number-of engine (first m) b name)))
                     (unless (and (= (ldb (byte a 0) base) 0)
                                  (every (lambda (x) (= (ash (second x) (- a)) (ash base (- a))))
                                         (cdddr (mx-field-find engine (first m) b))))
                       (error "the values of ~A are not ~X and the ~D bits below it" (first m) base a))))))))))
  (defun mx-state-check (engine group)
    "stop unless exactly one clause gives each place"
    (dolist (env (mx-environments engine group (mx-state-tests group)))
      (dolist (p (mx-state-places group))
        (let ((n (count-if (lambda (w) (every (lambda (x) (mx-test-holds engine x env)) (cddr (second w)))) (rest p))))
          (unless (= n 1) (error "~D clauses give ~S where ~S" n (first p) env))))))

  ;; forward
  (defun mx-array-method-p (engine method) (and (second (mx-method-find engine method)) t))
  (defun mx-reg-form (engine group method ch element)
    `(mx-r3d ,ch (mxr ,engine ,method
                      ,@(and (or (mx-state-count group method)
                                 (and (mx-switch-p group method) (mx-array-method-p engine method)))
                             (list element)))))
  (defun mx-truth-form (test method field)
    "TEST of a (truth TEST), FIELD as in MX-VALUE-FORM"
    (let ((k (symbol-name (first test))))
      (cond ((string= k "IN")
             (let ((numbers (mapcar (lambda (x) (mx-number-of :3d method (second test) x)) (cddr test))))
               `(or ,@(mapcar (lambda (n) `(= ,(funcall field (second test)) ,n)) numbers))))
            ((string= k "AND") `(and ,@(mapcar (lambda (x) (mx-truth-form x method field)) (rest test))))
            ((string= k "OR") `(or ,@(mapcar (lambda (x) (mx-truth-form x method field)) (rest test))))
            ((string= k "NOT") `(not ,(mx-truth-form (second test) method field)))
            (t (error "no test ~S" test)))))
  (defun mx-constant-code (value) (gfx-enum-code (second value) (symbol-name (third value))))
  (defun mx-value-form (value method field)
    "a clause's VALUE of METHOD, FIELD a function from a field's name to its form"
    (let ((k (symbol-name (first value))) (f (rest value)))
      (cond ((string= k "FIELD") (funcall field (first f)))
            ((string= k "BITS") `(logior ,@(loop for x in f for n from 0 collect `(ash ,(funcall field x) ,n))))
            ((string= k "NAME") `(,(second (mx-names-of (first f))) ,(funcall field (second f))))
            ((string= k "LOW") `(ldb (byte ,(first f) 0) ,(funcall field (second f))))
            ((string= k "FLOAT") `(mx-f32 ,(funcall field (first f))))
            ((string= k "CONSTANT") (mx-constant-code value))
            ((string= k "TRUTH") `(if ,(mx-truth-form (first f) method field) 1 0))
            (t (error "no value ~S" value)))))

  ;; backward: which clause gives each place under a setting of the switches
  (defun mx-switch-p (group method) (null (cddr (mx-named method (mx-state-group group)))))
  (defun mx-asked-once-p (group method)
    "a switch for all elements, and not one that each element has its own of"
    (and (mx-switch-p group method) (not (mx-array-method-p :3d method))))
  (defun mx-value-fields (value)
    (let ((k (symbol-name (first value))))
      (cond ((string= k "BITS") (rest value)) ((string= k "NAME") (list (third value)))
            ((string= k "LOW") (list (third value)))
            ;; no field of its own; and MX-TRUTH-FIELDS works out all of a method's together
            ((or (string= k "CONSTANT") (string= k "TRUTH")) nil)
            (t (list (second value))))))
  (defun mx-test-fields (test)
    "the fields that TEST of a (truth TEST) reads"
    (if (mx-is-word (first test) "IN")
        (list (second test))
        (remove-duplicates (loop for x in (rest test) append (mx-test-fields x)) :test #'mx-same-name)))
  (defun mx-test-true (engine method test values)
    "TEST where VALUES, ((field . number) ...), are what METHOD holds"
    (let ((k (symbol-name (first test))))
      (cond ((string= k "IN")
             (let ((v (cdr (mx-named (second test) values))))
               (and (member v (mapcar (lambda (x) (mx-number-of engine method (second test) x)) (cddr test))) t)))
            ((string= k "AND") (every (lambda (x) (mx-test-true engine method x values)) (rest test)))
            ((string= k "OR") (and (some (lambda (x) (mx-test-true engine method x values)) (rest test)) t))
            (t (not (mx-test-true engine method (second test) values))))))
  (defun mx-field-choices (engine group method fields)
    "((field . number) ...) for every setting of FIELDS by the header's named values, the preferred ones first"
    (if (null fields)
        (list nil)
        (let* ((f (first fields)) (named (mapcar #'second (cdddr (mx-field-find engine method f))))
               (first-ones (mapcar (lambda (x) (mx-number-of engine method f x))
                                   (rest (mx-named f (rest (mx-named method (rest (mx-named group *mx-state-prefer*))))))))
               (all (append first-ones (remove-if (lambda (n) (member n first-ones)) named)))
               (others (mx-field-choices engine group method (rest fields))))
          (loop for v in all append (mapcar (lambda (o) (cons (cons f v) o)) others)))))
  (defun mx-truth-fields (engine group method truths)
    "((field form) ...) of METHOD so that each of TRUTHS, ((test place's form) ...), holds what its place does"
    (let* ((fields (remove-duplicates (loop for x in truths append (mx-test-fields (first x))) :test #'mx-same-name))
           (choices (mx-field-choices engine group method fields))
           (settings (loop for bits from 0 below (ash 1 (length truths))
                           collect (or (find-if (lambda (c)
                                                  (loop for x in truths for n from 0
                                                        always (eq (mx-test-true engine method (first x) c) (logbitp n bits))))
                                                choices)
                                       (error "no value of ~A gives its ~D truths the bits ~B" method (length truths) bits))))
           (held `(logior ,@(loop for x in truths for n from 0 collect `(ash (ldb (byte 1 0) ,(second x)) ,n)))))
      (mapcar (lambda (f)
                (list f `(case ,held
                           ,@(loop for s in (rest settings) for bits from 1 collect (list bits (cdr (mx-named f s))))
                           (otherwise ,(cdr (mx-named f (first settings)))))))
              fields)))
  (defun mx-usable-with-others (engine group writer env)
    "can WRITER give its place under ENV beside the others that give it? Its tests are on switches that hold, and on
     places that other methods give"
    (destructuring-bind (m (place value &rest tests)) writer
      (declare (ignore place value))
      (every (lambda (x) (if (mx-switch-p group (second x))
                             (mx-test-holds engine x env)
                             (not (mx-same-name (second x) (first m)))))
             tests)))
  (defun mx-usable (engine group writer env)
    "can WRITER give its place under ENV, by its own value alone?"
    (destructuring-bind (m (place value &rest tests)) writer
      (declare (ignore place))
      (every (lambda (x)
               (cond ((mx-switch-p group (second x)) (mx-test-holds engine x env))
                     ;; its own field that must not hold a number, which no name has
                     ((and (mx-is-word (first x) "IS-NOT") (mx-same-name (second x) (first m))
                           (mx-is-word (first value) "NAME"))
                      (notany (lambda (r) (member (mx-number-of engine (second x) (third x) (fourth x)) (rest r)))
                              (mx-names-codes engine (second value))))
                     (t nil)))
             tests)))
  (defun mx-choose (engine group places env used)
    "((key method clause) ...), a field of a method twice only for one value; :none when there is no such choice"
    (if (null places)
        nil
        ;; one writer, or all that hang on another method's place
        (dolist (ws (append (mapcar #'list (remove-if-not (lambda (w) (mx-usable engine group w env)) (rest (first places))))
                            (let ((all (remove-if-not (lambda (w) (mx-usable-with-others engine group w env)) (rest (first places)))))
                              (and (rest all) (list all))))
                    :none)
          (let ((mine (loop for w in ws
                            append (mapcar (lambda (f) (list (symbol-name (first (first w))) (symbol-name f) (second (second w))))
                                           (mx-value-fields (second (second w)))))))
            (when (notany (lambda (x) (some (lambda (u) (and (equal (first x) (first u))
                                                             (equal (second x) (second u))
                                                             (not (equal (third x) (third u)))))
                                            used))
                          mine)
              (let ((others (mx-choose engine group (rest places) env (append mine used))))
                (unless (eq others :none) (return (append (mapcar (lambda (w) (list* (first (first places)) w)) ws) others)))))))))
  (defun mx-field-forms (engine method value p)
    "((field form) ...): the fields of METHOD that give VALUE where the place's form is P"
    (let ((k (symbol-name (first value))) (f (rest value)))
      (cond ((string= k "FIELD")
             ;; a free place may hold more than the field has bits for: they stay out of the word's other fields
             (let ((x (mx-field-find engine method (first f))))
               (list (list (first f) `(ldb (byte ,(+ 1 (- (second x) (third x))) 0) ,p)))))
            ((string= k "BITS") (loop for x in f for n from 0 collect (list x `(ldb (byte 1 ,n) ,p))))
            ((string= k "NAME")
             (list (list (second f) `(case ,p
                                       ,@(mapcar (lambda (r) (list (first r) (second r)))
                                                 (mx-names-codes engine (first f)))
                                       ;; a free place may hold what the class has not: any value that it has
                                       (otherwise ,(second (first (mx-names-codes engine (first f)))))))))
            ((string= k "LOW")
             (list (list (second f) `(logior ,(logandc2 (mx-number-of engine method (second f) (third f))
                                                         (- (ash 1 (first f)) 1))
                                             (ldb (byte ,(first f) 0) ,p)))))
            ((string= k "FLOAT") (list (list (first f) `(f32-bits ,p)))))))
  (defun mx-word-form (engine method fields)
    `(logior ,@(mapcar (lambda (f) (if (= (third (mx-field-find engine method (first f))) 0)
                                       (second f)
                                       `(ash ,(second f) ,(third (mx-field-find engine method (first f))))))
                       fields)))
  (defun mx-setting (engine group env gfx)
    "the methods under ENV: (conditions runs), RUNS as MX-RUNS gives them; nil when a place has no clause. A condition:
     (key), its place equal in all elements, (key other), equal to that of OTHER, or (key (:is n)), equal to N"
    (let ((choice (mx-choose engine group (mx-state-places group) env nil)) (sent nil) (shared nil) (truths nil))
      (unless (eq choice :none)
        (dolist (c choice)
          (destructuring-bind (key m (place value &rest tests)) c
            (declare (ignore tests))
            (let* ((all (and (= (length place) 3) (mx-is-word (second place) "ALL")))
                   (each (and (second m) (not all)))
                   (said (mx-said-form group gfx key
                                       (cond (each 'mx-i) ((mx-free-form group gfx key 0) 'mx-used) (t 0))))
                   (fields (mx-field-forms engine (first m) value said))
                   (at (find-if (lambda (s) (mx-same-name (first s) (first m))) sent))
                   ;; the place that this method gives the same value already
                   (twin (find-if (lambda (o) (and (eq (second o) m) (not (equal (first o) key))
                                                   (equal (second (third o)) value)))
                                  (subseq choice 0 (position c choice)))))
              (when all (push (list key) shared))
              (cond ((mx-is-word (first value) "CONSTANT")
                     (when (mx-array-p key) (error "a constant for each element of ~S has no way back yet" key))
                     (push (list key (list :is (mx-constant-code value))) shared))
                    ((mx-is-word (first value) "TRUTH")
                     (let ((has (find-if (lambda (s) (mx-same-name (first s) (first m))) truths)))
                       (if has
                           (setf (third has) (append (third has) (list (list (second value) said))))
                           (push (list (first m) each (list (list (second value) said))) truths))))
                    (twin (push (list key (first twin)) shared))
                    (at (setf (third at) (append (third at) fields)))
                    (t (push (list (first m) each fields) sent))))))
        (dolist (s truths)
          (let ((at (find-if (lambda (o) (mx-same-name (first o) (first s))) sent))
                (fields (mx-truth-fields engine group (first s) (third s))))
            (cond ((null at) (push (list (first s) (second s) fields) sent))
                  ((some (lambda (f) (mx-named (first f) (third at))) fields)
                   (error "a field of ~A is a truth's and another value's" (first s)))
                  (t (setf (third at) (append (third at) fields))))))
        (dolist (e env)
          (let ((name (intern (first (car e)) :dev.gpu.nvgpu)))
            ;; an array's switch is held the same in all elements
            (push (list name (mx-array-method-p engine name) (list (list (intern (second (car e)) :dev.gpu.nvgpu) (cdr e))))
                  sent)))
        (let ((methods (mapcar (lambda (s)
                                 (destructuring-bind (name each fields) s
                                   (list (mx-method-index engine name)
                                         (and each (first (second (mx-method-find engine name))))
                                         (mx-word-form engine name fields))))
                               sent)))
          (list shared (mx-runs (sort methods #'< :key #'first)))))))
  (defun mx-runs (methods)
    "METHODS as ((stride number word...) ...): each with one header, for each element where STRIDE is more than 1"
    (let ((out nil))
      (dolist (m methods (reverse out))
        (destructuring-bind (number stride word) m
          (let ((r (first out)))
            (if (and r (eql (first r) stride) (not (eql stride 1)) (= number (+ (second r) (length (cddr r)))))
                (setf (cdr (cdr r)) (append (cddr r) (list word)))
                (push (list stride number word) out)))))))
  (defun mx-runs-words (runs)
    "the words of RUNS for 8 elements"
    (reduce #'+ (mapcar (lambda (r)
                          (let ((n (+ 1 (length (cddr r)))))
                            (case (first r) ((nil) n) (1 9) (t (* 8 n)))))
                        runs)))
  (defun mx-needed-by (place settings)
    "for each of SETTINGS, does the condition PLACE have to hold?"
    (mapcar (lambda (s) (and (member place (first s) :test #'equal) t)) settings))
  (defun mx-settings (engine group gfx)
    "(shared runs) of each setting of the switches: those that say a place by a constant first, since the others may
     lack that value, then the shortest"
    (let* ((switches (remove-if-not (lambda (w) (mx-switch-p group (first w))) (mx-state-tests group)))
           ;; a switch that DEFINE-MX-STATE-PREFER names is no choice: the state does not say what else it does
           (held (loop for w in switches
                       for f = (mx-named (second w) (rest (mx-named (first w) (rest (mx-named group *mx-state-prefer*)))))
                       when f collect (cons (mapcar #'symbol-name w) (mx-number-of engine (first w) (second w) (second f)))))
           (all (remove nil (mapcar (lambda (env) (mx-setting engine group env gfx))
                                    (remove-if-not (lambda (env) (every (lambda (h) (member h env :test #'equal)) held))
                                                   (mx-environments engine group switches))))))
      (mapcar #'cdr
              (sort (loop for s in all for n from 0
                          collect (cons (+ (if (some #'mx-constant-condition-p (first s)) 0 1000000)
                                           (* 1000 (mx-runs-words (second s))) n)
                                        s))
                    #'< :key #'car))))
  (defun mx-constant-condition-p (c) (and (second c) (eq (first (second c)) :is))))

(defmacro define-mx-names (kind (function method field what fallback) &rest rows)
  "the canonical values of KIND by the header's names of METHOD's FIELD: (canonical name ...), the first name the one a
   host sends. MX-NAMES-FUNCTION defines FUNCTION; an unnamed number counts as WHAT (MX-ODD-VALUE; nil: not at all) and
   is FALLBACK"
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (setq *mx-names* (cons '(,kind ,function (,method ,field) (,what ,fallback) ,@rows)
                            (remove ',kind *mx-names* :key #'first :test #'mx-same-name)))))

(defmacro mx-names-function (kind doc)
  "the guest's function from a number to the canonical value of KIND"
  (destructuring-bind (k fn at (what fallback) &rest rows) (mx-names-of kind)
    (declare (ignore at rows))
    `(defun ,fn (v)
       ,doc
       (declare (type (unsigned-byte 32) v))
       (case v
         ,@(mapcar (lambda (r) (list (rest r) (first r))) (mx-names-codes :3d kind))
         (otherwise ,@(and what `((mx-odd-value ,what v 0))) ,(gfx-enum-code k (symbol-name fallback)))))))

(defmacro define-mx-state (group &rest methods)
  "GROUP's methods, (METHOD () clause...) or (METHOD (I count) clause...), added to those it has"
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (let ((had (mx-named ',group *mx-state*)) (new ',(mapcar #'mx-method-row methods)))
       (setq *mx-state* (cons (cons ',group (append (remove-if (lambda (m) (mx-named (first m) new)) (rest had)) new))
                              (remove had *mx-state*))))))

(defmacro define-mx-state-free (group &rest rows)
  "places of GROUP that show nothing in some states: ((group field ...) (group field value) ...), the fields, all of the
   group's when none is named, where any of the tests holds, for an array's place at its own element"
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (setq *mx-state-free* (cons '(,group ,@rows) (remove ',group *mx-state-free* :key #'first :test #'mx-same-name)))))

(defmacro define-mx-state-prefer (group &rest rows)
  "(method (field value ...) ...): which of a field's values a host takes first for the TRUTHs of METHOD; and of a switch,
   the only one that it sends"
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (setq *mx-state-prefer* (cons '(,group ,@rows) (remove ',group *mx-state-prefer* :key #'first :test #'mx-same-name)))))

(defmacro define-mx-state-gates (group &rest rows)
  "(group field gate): a host says 0 for FIELD where GATE is 0, a field that no method gives"
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (setq *mx-state-gates* (cons '(,group ,@rows) (remove ',group *mx-state-gates* :key #'first :test #'mx-same-name)))))

(defmacro mx-state-derive (group ch gfx)
  "GROUP's places in GFX, from the registers of the guest's channel CH. The switches are asked once; what a method
   gives all elements is worked out once, and so is a value that two places take"
  (mx-state-check :3d group)
  (mx-values-check :3d group)
  (let* ((switches (remove-if-not (lambda (w) (mx-asked-once-p group (first w))) (mx-state-tests group)))
         (switch-vars (loop for w in switches for k from 0
                            collect (list (intern (format nil "MX-SWITCH-~D" k) :dev.gpu.nvgpu) w)))
         (names 0) (stored nil))                          ; STORED: ((writer key) ...), places that have theirs
    (labels ((field (m f element) `(mxf :3d ,m ,f ,(mx-reg-form :3d group m ch element)))
             (all-p (w) (or (null (second (first w))) (mx-is-word (second (first (second w))) "ALL")))
             (switches-of (p)
               (let ((tested (loop for x in (rest p) append (mapcar #'mx-test-key (cddr (second x))))))
                 (remove-if-not (lambda (w) (member (mapcar #'symbol-name w) tested :test #'equal)) switches)))
             (own-tests (w) (remove-if (lambda (x) (mx-asked-once-p group (second x))) (cddr (second w))))
             (test (x)
               `(,(if (mx-is-word (first x) "IS") '= '/=) ,(field (second x) (third x) 'mx-i)
                 ,(mx-number-of :3d (second x) (third x) (fourth x))))
             (same-value (w rows)
               "the row of ROWS, ((writer ...) ...), whose writer gives what W does"
               (find-if (lambda (k) (and (eq (first (first k)) (first w)) (eq (all-p (first k)) (all-p w))
                                         (equal (second (second (first k))) (second (second w)))))
                        rows))
             (value (w known)
               ;; KNOWN: ((writer variable) ...), the values that there are already
               (or (second (same-value w known))
                   (let ((at (same-value w stored))) (and at (mx-place-form gfx (second at) 0)))
                   (mx-value-form (second (second w)) (first (first w)) (lambda (f) (field (first (first w)) f (if (all-p w) 0 'mx-i))))))
             (var () (intern (format nil "MX-VALUE-~D" (incf names)) :dev.gpu.nvgpu))
             (bound (vars body)
               (if vars
                   `((let* ,(mapcar (lambda (v) (list (first v) (third v))) vars)
                       (declare ,@(mapcar (lambda (v) `(type ,(second v) ,(first v))) vars))
                       ,@body))
                   body))
             (type-of-key (key)
               (if (eq (core::gff-type (mx-place-field key)) 'core::f32) 'single-float '(unsigned-byte 32)))
             (under (places env)
               ;; the places' stores where ENV is what the switches hold
               (let ((known nil) (once nil) (each nil) (in-loop nil) (after nil))
                 (flet ((give (p writers)
                          (let* ((w (first writers)) (key (first p)) (v (var)) (all (every #'all-p writers))
                                 (form (if (rest writers)
                                           ;; one of them holds, so the last needs no test
                                           `(cond ,@(mapcar (lambda (x)
                                                              `((and ,@(mapcar #'test (own-tests x))) ,(value x known)))
                                                            (butlast writers))
                                                  (t ,(value (car (last writers)) known)))
                                           (value w known)))
                                 (row (list v (type-of-key key) form)))
                            (if all (push row once) (push row each))
                            (unless (rest writers) (push (list w v) known))
                            (let ((store (list (mx-place-form gfx key 'mx-i) v)))
                              (if (mx-array-p key) (push store in-loop) (push store after))))))
                   (let ((left (mapcar (lambda (p)
                                         (list p (remove-if-not
                                                  (lambda (w)
                                                    (every (lambda (x) (or (not (mx-asked-once-p group (second x)))
                                                                           (mx-test-holds :3d x env)))
                                                           (cddr (second w))))
                                                  (rest p))))
                                       places)))
                     ;; the places with one writer first: the others may take their values
                     (dolist (l left) (unless (rest (second l)) (give (first l) (second l))))
                     (dolist (l left) (when (rest (second l)) (give (first l) (second l)))))
                   (bound (reverse once)
                          `(,@(and in-loop
                                   `((dotimes (mx-i ,(some (lambda (p) (mx-array-p (first p))) places))
                                       ,@(bound (reverse each)
                                                `((setf ,@(loop for x in (reverse in-loop) append x)))))))
                            ,@(and after `((setf ,@(loop for x in (reverse after) append x)))))))))
             (switch-tests (env)
               (mapcar (lambda (e)
                         `(= ,(first (find-if (lambda (v) (equal (mapcar #'symbol-name (second v)) (car e)))
                                                 switch-vars))
                             ,(cdr e)))
                       env)))
      (let ((parts nil))
        ;; the places that hang on the same switches together
        (dolist (p (mx-state-places group))
          (let* ((w (switches-of p)) (at (assoc w parts :test #'equal)))
            (if at (setf (cdr at) (append (cdr at) (list p))) (push (list w p) parts))))
        `(let ,(mapcar (lambda (v) (list (first v) (field (first (second v)) (second (second v)) 0))) switch-vars)
           (declare (type (unsigned-byte 32) ,@(mapcar #'first switch-vars)))
           ,@(loop for (w . places) in (reverse parts)
                   append (if (null w)
                              (prog1 (under places nil)
                                (dolist (p places)
                                  (unless (or (rest (rest p)) (mx-array-p (first p)))
                                    (push (list (second p) (first p)) stored))))
                              (let ((envs (mx-environments :3d group w)))
                                `((cond ,@(mapcar (lambda (e) `((and ,@(switch-tests e)) ,@(under places e)))
                                                  (butlast envs))
                                        (t ,@(under places (car (last envs)))))))))
           nil)))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun mx-state-acting ()
    "((group method the acting method's name) ...): the clauses' methods that act by themselves"
    (let ((out nil))
      (dolist (g *mx-state* (reverse out))
        (dolist (m (rest g))
          (let ((stride (if (second m) (first (second (mx-method-find :3d (first m)))) 0)))
            (dotimes (i (or (second m) 1))
              (let* ((k (+ (mx-method-index :3d (first m)) (* i stride)))
                     (e (find-if (lambda (e) (and (>= k (mxm-base e)) (< k (+ (mxm-base e) (mxm-count e)))))
                                 (mx-engine-methods :3d))))
                (when e (pushnew (list (first g) (first m) (mxm-name e)) out :test #'equal))))))))))

(defmacro mx-state-only-stores ()
  "stop at a clause's method that acts by itself: after the last DEFMETHOD-MX and DEFINE-MX-UNRUN"
  (let ((acting (mx-state-acting)))
    (when acting (error "a clause's method acts by itself, so its number does not say when a host sends it: ~S" acting))
    nil))

(defmacro mx-state-known-p (group engine gfx n)
  "1 when the class ENGINE can say GROUP's state in GFX, elements 0 to N - 1; a field that no method gives must be as
   in a fresh state"
  (let ((each nil) (one nil) (seen nil))
    (flet ((need (key test)
             (let* ((free (mx-free-form group gfx key 'mx-i)) (test (if free `(or ,free ,test) test)))
               (if (mx-array-p key) (push test each) (push test one)))))
      (dolist (p (mx-state-places group))
        (let* ((key (first p)) (form (mx-place-form gfx key 'mx-i)) (value (second (second (second p))))
               (k (symbol-name (first value))) (values (mapcar (lambda (w) (second (second w))) (rest p)))
               (named (find-if (lambda (v) (mx-is-word (first v) "NAME")) values)))
          (pushnew (first key) seen :test #'string=)
          (cond (named
                 (need key `(case ,form
                              (,(append (mapcar #'first (mx-names-codes engine (second named)))
                                        (loop for v in values when (mx-is-word (first v) "CONSTANT") collect (mx-constant-code v)))
                               t)
                              (otherwise nil))))
                ((string= k "TRUTH")
                 (when (> (core::gfx-type-width (core::gff-type (mx-place-field key))) 1) (need key `(< ,form 2))))
                ((string= k "LOW") (need key `(< ,form ,(ash 1 (second value)))))
                ;; a place wider than the field
                ((string= k "FIELD")
                 (let* ((f (mx-field-find engine (first (first (second p))) (second value)))
                        (w (+ 1 (- (second f) (third f)))))
                   (when (< w (core::gfx-type-width (core::gff-type (mx-place-field key))))
                     (need key `(< ,form ,(ash 1 w)))))))))
      (dolist (f core::*gfx-fields*)
        (let ((key (list (symbol-name (core::gff-group f)) (symbol-name (core::gff-name f)))))
          (when (and (member (first key) seen :test #'string=) (not (core::gff-count f))
                     (notany (lambda (p) (and (string= (first key) (first (first p)))
                                              (string= (second key) (second (first p)))))
                             (mx-state-places group))
                     (notany (lambda (p) (equal key (mx-gate-of group (first p)))) (mx-state-places group)))
            (need key `(= ,(mx-place-form gfx key 'mx-i) ,(or (core::gff-default f) 0)))))))
    `(let ((known 1))
       (declare (type (unsigned-byte 8) known))
       ,@(and each `((dotimes (mx-i ,n) (unless (and ,@(reverse each)) (setq known 0)))))
       (unless (and ,@(reverse one)) (setq known 0))
       known)))

(defmacro mx-state-methods ((group engine gfx n) head word)
  "the methods of the class ENGINE that give GROUP's state in GFX, elements 0 to N - 1: (HEAD method count), then
   (WORD value) COUNT times, for each run of methods. The state is one that MX-STATE-KNOWN-P takes"
  (mx-values-check engine group)
  (let* ((settings (mx-settings engine group gfx))
         (places (remove-duplicates (loop for s in settings append (first s)) :test #'equal))
         ;; the places that the same settings need equal are compared together
         (kinds (remove-duplicates (mapcar (lambda (p) (mx-needed-by p settings)) places) :test #'equal))
         (vars (loop for k in kinds for i from 0
                     collect (cons k (intern (format nil "MX-EQUAL-~D" i) :dev.gpu.nvgpu))))
         ;; an array's place that one method gives all elements, and that some of them do not show
         (free-ones (remove-if-not (lambda (p) (and (null (second p)) (mx-free-form group gfx (first p) 0))) places))
         (free (first (first free-ones))))
    ;; MX-USED is one element for all of them
    (when (rest (remove-duplicates (mapcar (lambda (p) (mx-free-form group gfx (first p) 0)) free-ones) :test #'equal))
      (error "~A's shared places show nothing by different rules (DEFINE-MX-STATE-FREE): ~S" group (mapcar #'first free-ones)))
    (labels ((run (r)
               (destructuring-bind (stride number &rest words) r
                 (cond ((null stride) `((,head ,number ,(length words)) ,@(mapcar (lambda (w) (list word w)) words)))
                       ((= stride 1) `((,head ,number ,n) (dotimes (mx-i ,n) (,word ,(first words)))))
                       (t `((dotimes (mx-i ,n) (,head (+ ,number (* mx-i ,stride)) ,(length words))
                              ,@(mapcar (lambda (w) (list word w)) words))))))))
      (when (first (car (last settings))) (error "no methods of ~A give each element its own state" group))
      `(let (,@(mapcar (lambda (v) (list (cdr v) 1)) vars)
             ,@(and free `((mx-used 0))))
         (declare (type (unsigned-byte 8) ,@(mapcar #'cdr vars)) ,@(and free '((type (unsigned-byte 32) mx-used))))
         ;; the first element that shows its equation, or 0: what the others are compared with, and what all are given
         ,@(and free `((loop while (and (< mx-used ,n) ,(mx-free-form group gfx free 'mx-used)) do (setq mx-used (+ mx-used 1)))
                       (when (= mx-used ,n) (setq mx-used 0))))
         ,@(loop for v in vars
                 for mine = (remove-if-not (lambda (p) (equal (mx-needed-by p settings) (car v))) places)
                 for all = (remove-if #'second mine)
                 for pairs = (remove-if #'mx-constant-condition-p (remove-if-not #'second mine))
                 for constants = (remove-if-not #'mx-constant-condition-p mine)
                 when constants
                   collect `(unless (and ,@(mapcar (lambda (p) `(= ,(mx-place-form gfx (first p) 0) ,(second (second p)))) constants))
                              (setq ,(cdr v) 0))
                 when all
                   collect `(dotimes (mx-i ,n)
                              (unless (and ,@(mapcar (lambda (p)
                                                       (let ((is-free (mx-free-form group gfx (first p) 'mx-i)))
                                                         (if is-free
                                                             `(or ,is-free (= ,(mx-said-form group gfx (first p) 'mx-i)
                                                                              ,(mx-said-form group gfx (first p) 'mx-used)))
                                                             `(= ,(mx-said-form group gfx (first p) 'mx-i)
                                                                 ,(mx-said-form group gfx (first p) 0)))))
                                                     all))
                                (setq ,(cdr v) 0)))
                 ;; two places that one method gives: of an array in each element, else once
                 append (loop for (in-each of-kind) in (list (list t (remove-if-not (lambda (p) (mx-array-p (first p))) pairs))
                                                             (list nil (remove-if (lambda (p) (mx-array-p (first p))) pairs)))
                              for at = (if in-each 'mx-i 0)
                              for test = `(unless (and ,@(mapcar (lambda (p)
                                                                   (let ((is-free (mx-free-form group gfx (first p) at))
                                                                         (same `(= ,(mx-place-form gfx (first p) at)
                                                                                   ,(mx-place-form gfx (second p) at))))
                                                                     (if is-free `(or ,is-free ,same) same)))
                                                                 of-kind))
                                            (setq ,(cdr v) 0))
                              when of-kind collect (if in-each `(dotimes (mx-i ,n) ,test) test)))
         (cond ,@(loop for s in settings for i from 0
                       collect `(,(if (first s)
                                      `(and ,@(loop for v in vars when (nth i (car v)) collect `(= ,(cdr v) 1)))
                                      t)
                                 ,@(mapcan #'run (second s)))
                       while (first s)))
         nil))))

;;; ---- the colour output: blending, the write masks, the logic operation ---------------------------------------------

;; D3D's BOTHSRCALPHA and BOTHINVSRCALPHA (a factor that also sets the other side's) have no canonical value: they are
;; ONE, as ScarletNX takes them
(define-mx-names blend-factor (mx-blend-factor set-blend-color-source-coeff v 2 one)
  (zero ogl-zero d3d-zero) (one ogl-one d3d-one)
  (src-color ogl-src-color d3d-srccolor) (one-minus-src-color ogl-one-minus-src-color d3d-invsrccolor)
  (src-alpha ogl-src-alpha d3d-srcalpha) (one-minus-src-alpha ogl-one-minus-src-alpha d3d-invsrcalpha)
  (dst-alpha ogl-dst-alpha d3d-destalpha) (one-minus-dst-alpha ogl-one-minus-dst-alpha d3d-invdestalpha)
  (dst-color ogl-dst-color d3d-destcolor) (one-minus-dst-color ogl-one-minus-dst-color d3d-invdestcolor)
  (src-alpha-saturate ogl-src-alpha-saturate d3d-srcalphasat)
  (constant-color ogl-constant-color d3d-blendfactor)
  (one-minus-constant-color ogl-one-minus-constant-color d3d-invblendfactor)
  (constant-alpha ogl-constant-alpha) (one-minus-constant-alpha ogl-one-minus-constant-alpha)
  (src1-color ogl-src1color d3d-src1color) (one-minus-src1-color ogl-invsrc1color d3d-invsrc1color)
  (src1-alpha ogl-src1alpha d3d-src1alpha) (one-minus-src1-alpha ogl-invsrc1alpha d3d-invsrc1alpha))
(define-mx-names blend-op (mx-blend-op set-blend-color-op v 3 add)
  (add ogl-func-add d3d-add) (subtract ogl-func-subtract d3d-subtract)
  (reverse-subtract ogl-func-reverse-subtract d3d-revsubtract) (min ogl-min d3d-min) (max ogl-max d3d-max))

;; the blend equation, for all targets or for each. Without SET_BLEND_SEPARATE_FOR_ALPHA the alpha's is the colour's, on
;; the alpha, whatever the alpha's own methods hold (measured on a GTX 1050: tests/hostisa/nvrm/blend3d.lisp)
(macrolet ((equation (own separate elements at op source dest alpha-op alpha-source alpha-dest)
             `(define-mx-state colour
                ,@(loop for (method alpha kind place alpha-place)
                          in `((,op ,alpha-op blend-op color-op alpha-op)
                               (,source ,alpha-source blend-factor src-color src-alpha)
                               (,dest ,alpha-dest blend-factor dst-color dst-alpha))
                        collect `(,method ,elements
                                   ((blend ,at ,place) (name ,kind v) (is set-blend-state-per-target enable ,own))
                                   ((blend ,at ,alpha-place) (name ,kind v) (is set-blend-state-per-target enable ,own)
                                                                            (is ,separate enable false)))
                        collect `(,alpha ,elements
                                   ((blend ,at ,alpha-place) (name ,kind v) (is set-blend-state-per-target enable ,own)
                                                                            (is ,separate enable true)))))))
  (equation true set-blend-per-target-separate-for-alpha (i 8) i set-blend-per-target-color-op set-blend-per-target-color-source-coeff
            set-blend-per-target-color-dest-coeff set-blend-per-target-alpha-op set-blend-per-target-alpha-source-coeff
            set-blend-per-target-alpha-dest-coeff)
  (equation false set-blend-separate-for-alpha () :all set-blend-color-op set-blend-color-source-coeff set-blend-color-dest-coeff
            set-blend-alpha-op set-blend-alpha-source-coeff set-blend-alpha-dest-coeff))
(define-mx-state colour
  (set-blend (i 8) ((blend i enable) (field enable)))
  ;; one mask for all targets is target 0's
  (set-ct-write (i 8)
    ((blend i write-mask) (bits r-enable g-enable b-enable a-enable) (is set-single-ct-write-control enable false))
    ((blend :all write-mask) (bits r-enable g-enable b-enable a-enable) (is set-single-ct-write-control enable true)))
  (set-blend-const-red () ((blend-constant r) (float v)))
  (set-blend-const-green () ((blend-constant g) (float v)))
  (set-blend-const-blue () ((blend-constant b) (float v)))
  (set-blend-const-alpha () ((blend-constant a) (float v)))
  (set-logic-op () ((logic-op enable) (field enable)))
  ;; the values are OpenGL's, CLEAR to SET, in the canonical order
  (set-logic-op-func () ((logic-op op) (low 4 v clear))))

;; the equation shows nothing on a target that does not blend or does not write, the operation when it is off
(define-mx-state-free colour
  ((blend src-color dst-color color-op src-alpha dst-alpha alpha-op) (blend enable 0) (blend write-mask 0) (blend write-enable 0))
  ((logic-op op) (logic-op enable 0)))
(define-mx-state-gates colour (blend write-mask write-enable))

;;; ---- the tests: depth, stencil, alpha ------------------------------------------------------------------------------

(define-mx-names compare-op (mx-compare set-depth-func v 0 always)
  (never ogl-never d3d-never) (less ogl-less d3d-less) (equal ogl-equal d3d-equal)
  (less-or-equal ogl-lequal d3d-lessequal) (greater ogl-greater d3d-greater) (not-equal ogl-notequal d3d-notequal)
  (greater-or-equal ogl-gequal d3d-greaterequal) (always ogl-always d3d-always))
(define-mx-names stencil-op (mx-stencil-op set-stencil-op-fail v 1 zero)
  (keep ogl-keep d3d-keep) (zero ogl-zero d3d-zero) (replace ogl-replace d3d-replace)
  (increment-and-clamp ogl-incrsat d3d-incrsat) (decrement-and-clamp ogl-decrsat d3d-decrsat)
  (invert ogl-invert d3d-invert) (increment-and-wrap ogl-incr d3d-incr) (decrement-and-wrap ogl-decr d3d-decr))

(define-mx-state tests
  (set-depth-test () ((depth test) (field enable)))
  (set-depth-write () ((depth write) (field enable)))
  (set-depth-func () ((depth compare) (name compare-op v)))
  (set-depth-bounds-test () ((depth bounds-test) (field enable)))
  (set-depth-bounds-min () ((depth bounds-min) (float v)))
  (set-depth-bounds-max () ((depth bounds-max) (float v)))
  (set-stencil-test () ((stencil test) (field enable)))
  (set-alpha-test () ((alpha-test enable) (field enable)))
  (set-alpha-func () ((alpha-test compare) (name compare-op v)))
  (set-alpha-ref () ((alpha-test reference) (float v))))
;; a stencil test of one side is the front's on both faces
(macrolet ((faces (&rest rows)
             `(define-mx-state tests
                ,@(loop for (place front back . value) in rows
                        collect `(,front () ((stencil-face 0 ,place) ,value)
                                            ((stencil-face 1 ,place) ,value
                                             (is set-two-sided-stencil-test enable false)))
                        collect `(,back () ((stencil-face 1 ,place) ,value
                                            (is set-two-sided-stencil-test enable true)))))))
  (faces (fail-op set-stencil-op-fail set-back-stencil-op-fail name stencil-op v)
         (depth-fail-op set-stencil-op-zfail set-back-stencil-op-zfail name stencil-op v)
         (pass-op set-stencil-op-zpass set-back-stencil-op-zpass name stencil-op v)
         (compare set-stencil-func set-back-stencil-func name compare-op v)
         (reference set-stencil-func-ref set-back-stencil-func-ref field v)
         (compare-mask set-stencil-func-mask set-back-stencil-func-mask field v)
         (write-mask set-stencil-mask set-back-stencil-mask field v)))
(define-mx-state-free tests
  ((depth compare) (depth test 0))
  ((depth bounds-min bounds-max) (depth bounds-test 0))
  ((alpha-test compare reference) (alpha-test enable 0))
  ((stencil-face) (stencil test 0)))
;;; ---- the rasterizer: the faces, the polygon modes, the depth's clip and bias ---------------------------------------

(define-mx-names polygon-mode (mx-polygon-mode set-front-polygon-mode v nil fill) (point point) (line line) (fill fill))
(define-mx-names cull-mode (mx-cull-mode ogl-set-cull-face v nil back)
  (front front) (back back) (front-and-back front-and-back))

(define-mx-state raster
  (set-raster-enable () ((raster discard) (truth (in v false))))
  (ogl-set-cull-face () ((raster cull-mode) (constant cull-mode none) (is ogl-set-cull enable false))
                        ((raster cull-mode) (name cull-mode v) (is ogl-set-cull enable true)))
  ;; FLIP-Y mirrors the window's rows, and so the winding. A host leaves it off, and its window begins at the upper left
  (ogl-set-front-face () ((raster front-face) (truth (in v cw)) (is set-window-origin flip-y false))
                         ((raster front-face) (truth (not (in v cw))) (is set-window-origin flip-y true)))
  (set-front-polygon-mode () ((raster polygon-mode-front) (name polygon-mode v)))
  (set-back-polygon-mode () ((raster polygon-mode-back) (name polygon-mode v)))
  (set-provoking-vertex () ((raster provoking-vertex) (truth (in v last))))
  (set-point-size () ((raster point-size) (float v)))
  (set-aliased-line-width-float () ((raster line-width) (float v) (is set-anti-aliased-line enable false)))
  (set-line-width-float () ((raster line-width) (float v) (is set-anti-aliased-line enable true)))
  ;; ScarletNX's: PASSTHRU, FRUSTUM_XYZ_CLIP and FRUSTUM_Z_CLIP clip the geometry's depth, the others clamp it; a depth
  ;; past both ends of the clip range that the pixels clamp is no clip
  (set-viewport-clip-control ()
    ((raster depth-clamp) (truth (not (in geometry-clip passthru frustum-xyz-clip frustum-z-clip))))
    ((raster depth-clip) (truth (or (in geometry-clip frustum-xyz-clip frustum-z-clip)
                                    (not (and (in pixel-min-z clamp) (in pixel-max-z clamp)))))))
  (set-viewport-z-clip () ((raster depth-negative-one) (truth (in range negative-w-to-positive-w))))
  ;; the depth bias is the front faces' polygon mode's
  (set-poly-offset-point () ((depth-bias enable) (field enable) (is set-front-polygon-mode v point)))
  (set-poly-offset-line () ((depth-bias enable) (field enable) (is set-front-polygon-mode v line)))
  (set-poly-offset-fill () ((depth-bias enable) (field enable) (is-not set-front-polygon-mode v point)
                                                               (is-not set-front-polygon-mode v line)))
  (set-depth-bias () ((depth-bias constant) (float v)))
  (set-slope-scale-depth-bias () ((depth-bias slope) (float v)))
  (set-depth-bias-clamp () ((depth-bias clamp) (float v))))
(define-mx-state-prefer raster
  (set-viewport-clip-control (geometry-clip frustum-xyz-clip frustum-xy-clip) (pixel-min-z clip) (pixel-max-z clip))
  (set-window-origin (flip-y false))
  (set-anti-aliased-line (enable false)))
(define-mx-state-free raster
  ((depth-bias constant slope clamp) (depth-bias enable 0)))
;;; ---- the viewports and the scissors, for a host ---------------------------------------------------------------------

;; A viewport is a corner and a size in the state and a centre and half a size in the class, so the two ways are
;; functions: MX-DERIVE-VIEWPORTS (draw.lisp) gives the state from a guest's registers, and this the methods from a state.
;; The window begins at the upper left (the rasterizer's SET_WINDOW_ORIGIN) and the transform is on. A pixel outside the
;; viewport's own rectangle is not drawn either (SET_VIEWPORT_CLIP), whatever the guard band lets through
(defun mx-window-edge (v up)
  "V, or the next whole number up with UP 1, as a window coordinate of 16 bits"
  (declare (type f32 v) (type (unsigned-byte 32) up))
  (cond ((not (> v 0.0)) 0)
        ((>= v 65535.0) 65535)
        (t (let ((n (truncate v)))
             (declare (type (unsigned-byte 32) n))
             (if (and (= up 1) (< (float n 1.0) v)) (+ n 1) n)))))

(defmacro mx-viewport-methods ((engine gfx n) head word)
  "the methods of the class ENGINE that give GFX's viewports and scissors 0 to N - 1: as MX-STATE-METHODS"
  (flet ((at (m &optional (i 0)) (mx-method-index engine m i)) (stride (m) (first (second (mx-method-find engine m)))))
    ;; the runs that go under one header
    (loop for (first-one . names) in '((set-viewport-scale-x set-viewport-scale-y set-viewport-scale-z set-viewport-offset-x
                                        set-viewport-offset-y set-viewport-offset-z set-viewport-coordinate-swizzle)
                                       (set-viewport-clip-horizontal set-viewport-clip-vertical set-viewport-clip-min-z
                                        set-viewport-clip-max-z)
                                       (set-scissor-enable set-scissor-horizontal set-scissor-vertical))
          do (loop for m in names for k from 1
                   unless (= (at m) (+ (at first-one) k)) do (error "~A does not follow ~A" m first-one)))
    `(progn
       (,head ,(mx-method-index engine 'set-viewport-scale-offset) 1)
       (,word (mxw ,engine set-viewport-scale-offset (enable true)))
       (dotimes (mx-i ,n)
         (let* ((x (gfx-ref ,gfx viewport mx-i x)) (w (gfx-ref ,gfx viewport mx-i width))
                (y (gfx-ref ,gfx viewport mx-i y)) (h (gfx-ref ,gfx viewport mx-i height))
                (near (gfx-ref ,gfx viewport mx-i min-depth)) (far (gfx-ref ,gfx viewport mx-i max-depth))
                (half (= (gfx-ref ,gfx raster depth-negative-one) 1))
                (x0 (mx-window-edge (min x (+ x w)) 0)) (x1 (mx-window-edge (max x (+ x w)) 1))
                (y0 (mx-window-edge (min y (+ y h)) 0)) (y1 (mx-window-edge (max y (+ y h)) 1)))
           (declare (type f32 x w y h near far) (type (unsigned-byte 32) x0 x1 y0 y1))
           (,head (+ ,(at 'set-viewport-scale-x) (* mx-i ,(stride 'set-viewport-scale-x))) 7)
           (,word (f32-bits (* 0.5 w)))
           (,word (f32-bits (* 0.5 h)))
           (,word (f32-bits (if half (* 0.5 (- far near)) (- far near))))
           (,word (f32-bits (+ x (* 0.5 w))))
           (,word (f32-bits (+ y (* 0.5 h))))
           (,word (f32-bits (if half (* 0.5 (+ far near)) near)))
           (,word (mxw ,engine set-viewport-coordinate-swizzle (x pos-x) (y pos-y) (z pos-z) (w pos-w)))
           (,head (+ ,(at 'set-viewport-clip-horizontal) (* mx-i ,(stride 'set-viewport-clip-horizontal))) 4)
           (,word (logior x0 (ash (- x1 x0) 16)))
           (,word (logior y0 (ash (- y1 y0) 16)))
           (,word (f32-bits (min near far)))
           (,word (f32-bits (max near far))))
         (let* ((x0 (max 0 (gfx-ref ,gfx scissor mx-i x))) (y0 (max 0 (gfx-ref ,gfx scissor mx-i y)))
                (x1 (max 0 (+ (gfx-ref ,gfx scissor mx-i x) (gfx-ref ,gfx scissor mx-i width))))
                (y1 (max 0 (+ (gfx-ref ,gfx scissor mx-i y) (gfx-ref ,gfx scissor mx-i height)))))
           (declare (type (signed-byte 32) x0 y0) (type (signed-byte 64) x1 y1))
           (,head (+ ,(at 'set-scissor-enable) (* mx-i ,(stride 'set-scissor-enable))) 3)
           (,word (mxw ,engine set-scissor-enable (v true)))
           ;; the end is not in it; a rectangle that ends before the window has no pixels
           (,word (logior (min x0 65535) (ash (min 65535 x1) 16)))
           (,word (logior (min y0 65535) (ash (min 65535 y1) 16)))))
       nil)))
