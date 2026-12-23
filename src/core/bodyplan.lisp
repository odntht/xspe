;;;; bodyplan.lisp - a rule's body in whole numbers: its plan on grv's kinds, and the proof of the tables that make its steps.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; bodysteps.lisp writes a body as steps on 32 bits, a row of its tables each. What a search has to do for it comes in
;;;; as functions, given by who loads this after one:
;;;;
;;;;   *BODY-RANGE*     the range of a form (isel's CONST-RANGE)
;;;;   *BODY-COVER*     the cover of steps by grv's kinds (isel's GRV-OP-PLAN)
;;;;   *BODY-PROVER*    the proof that two forms are one (isel's OP-PROVE-PLAN-EQ)
;;;;   *BODY-NODES*     a plan as the form that makes its nodes (isel's GRV-OP-FORM), for grvpixel.lisp
;;;;
;;;;   (body-plan x ranges)  the proved plan of BODY-STEPS of X, or nil (*BODY-WHY*)
;;;;   (body-prove)          every row proved, on all of an operand's values in the range the row asks for

(in-package :core)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(body-plan body-prove body-prove-row *body-cover* *body-prover* *body-nodes*))

  (defvar *body-cover* nil "(lambda-form kinds) -> the plan of the steps LAMBDA-FORM on grv's kinds, its operands of KINDS, or nil")
  (defvar *body-nodes* nil "(plan leafmap) -> the form of the plan's result, and the bindings ((var form) ...) of its nodes")
  (defvar *body-prover* nil "(a b fields assume width) -> (:proved ...) when A and B are one on every value of FIELDS where ASSUME holds")

  (defun body-names (x names)
    "those of NAMES that the form X reads"
    (remove-if-not (lambda (n) (labels ((in (y) (if (consp y) (some #'in (cdr y)) (eq y n)))) (in x))) names))

  (defun body-cover (x names)
    "the plan of the steps X, whose operands are of NAMES"
    (if (atom x)
        (list :leaf x)
        (let ((used (body-names x names))) (funcall *body-cover* `(lambda ,used ,x) (mapcar (constantly :u32) used)))))

  (defparameter *body-quotients*
    '(((floor a b) (if (= b 0) (undefined-behavior) (floor a b)))
      ((mod a b) (if (= b 0) (undefined-behavior) (mod a b)))
      ((wrap 32 (truncate (sext 32 a) (sext 32 b)))
       (if (or (= b 0) (and (= a #x80000000) (= b #xFFFFFFFF))) (undefined-behavior) (wrap 32 (truncate (sext 32 a) (sext 32 b))))))
    "(step meaning): a division as its kind means it, without a value where the divisor is what BODY-DIVISOR never gives")

  (defun body-quotient (x)
    "the row of *BODY-QUOTIENTS* that the step X is, by a divisor that is no constant, and its two operands"
    (dolist (row *body-quotients*)
      (let ((env nil))
        (labels ((same (p y)
                   (cond ((member p '(a b)) (push (cons p y) env) t)
                         ((atom p) (eql p y))
                         (t (and (consp y) (= (length p) (length y)) (every #'same p y))))))
          (when (and (same (first row) x) (not (integerp (cdr (assoc 'b env)))))
            (return (values row (cdr (assoc 'a env)) (cdr (assoc 'b env)))))))))

  (defun body-plan (x ranges)
    "the body X's plan on grv's kinds (*BODY-COVER* of its steps), its operands RANGES' in their order; nil when none. A
     division has a plan of its own, in which its divisor is an operand, and the plans are put together"
    (let ((b (body-steps x ranges)) (names (mapcar #'first ranges)) (cuts nil))
      (labels ((cut (y)
                 "Y with each division a name; CUTS ((name form plan) ...), the last first"
                 (if (atom y) y
                     (multiple-value-bind (row n d) (body-quotient y)
                       (if (null row)
                           (cons (car y) (mapcar #'cut (cdr y)))
                           (let ((e (find y cuts :key #'second :test #'equal)))
                             (if e (first e)
                                 (let* ((n (cut n)) (d (cut d)) (known (append (mapcar #'first cuts) names))
                                        (whole (funcall *body-cover* `(lambda (a b) ,(second row)) '(:u32 :u32)))
                                        (pn (body-cover n known)) (pd (body-cover d known)) (name (gensym "Q")))
                                   (unless (and whole pn pd) (return-from body-plan nil))
                                   (push (list name y (sublis (list (cons '(:leaf a) pn) (cons '(:leaf b) pd)) whole :test #'equal)) cuts)
                                   name))))))))
        (when b
          (let* ((x (cut b)) (plan (body-cover x (append (mapcar #'first cuts) names))))
            (and plan (reduce (lambda (p c) (subst (third c) (list :leaf (first c)) p :test #'equal)) cuts :initial-value plan)))))))

  (defun body-prove-row (form step classes)
    "is STEP the low bits of FORM (a lane of them; a test: its bit) on every value of the operands in CLASSES? -> t, or what failed"
    (let* ((operands (body-row-operands form))
           (whole (sublis (mapcar (lambda (x c) (cons x (body-value x c))) operands classes) form))
           (fields (loop for x in operands for c in classes
                         collect (cons x (if (eq c :count) (1- (integer-length *body-lane*)) *body-lane*)) when (eq c :any) collect (cons (body-above x) 8)))
           (assume (loop for x in operands for c in classes when (eq c :divisor) return `(and (< 0 ,x) (< ,x ,(ash 1 (1- *body-lane*))))))
           (r (funcall *body-prover* (if (member (car form) '(= /= < <= > >=)) `(b2i ,whole) `(wrap ,*body-lane* ,whole)) step fields assume (+ *body-lane* 8))))
      (if (eq (car r) :proved) t (list whole r))))

  (defun body-prove-word (word form)
    "is FORM the word WORD on every whole number of 33 bits, which both readings of 32 bits are? A width: each below 32"
    (let ((n 0))
      (dolist (w (if (member :w word) (loop for w from 1 to 31 collect w) '(nil)) n)
        (let* ((names (remove :w (cdr word)))
               (env (mapcar (lambda (o) (cons o `(sext 33 ,o))) names))
               (whole (sublis env (macroexpand-1 (subst w :w word)))) (other (sublis env (if w (body-widths form w) form)))
               (r (funcall *body-prover* `(wrap 34 ,whole) `(wrap 34 ,other) (mapcar (lambda (o) (cons o 33)) names) nil 34)))
          (unless (eq (car r) :proved) (error "bodyplan: the word ~S is not ~S: ~S" whole other r))
          (incf n)))))

  (defun body-prove ()
    "every row of core's two tables proved, and that a divisor is never 0 nor below zero -> the tables' counts (words, a
     width each; rules); an error names the row that fails"
    (let ((d (body-divisor 'd)))
      (dolist (f (list `(b2i (= ,d 0)) `(ash ,d -31)))
        (unless (eq (car (funcall *body-prover* f 0 '((d . 32)) nil 32)) :proved) (error "bodyplan: the divisor ~S can be what it must not" d))))
    (list (loop for (word form) in *body-words* sum (body-prove-word word form))
          (loop for lane in '(32 16)
                sum (let ((*body-lane* lane))
                      (loop for (form step . classes) in (body-lane-rules)
                            for r = (body-prove-row form step classes)
                            do (unless (eq r t) (error "bodyplan: the rule ~S does not hold in ~D bits: ~S" form lane r))
                            count t))))))
