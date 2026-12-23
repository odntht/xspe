;;;; dag.lisp - an expression's shared forms as temporaries, so that a cover plans each one once.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A guest's expression is a DAG: a value read twice is one form (symexec, LET-INLINE, HASH-CONS). A
;;;; series of operations (the VU's EFU, src/isa/vu/micro.lisp) reads each step's value many times, so the
;;;; expression read as a tree is exponential in the number of steps. A cover that reads it as a tree (each
;;;; choice's branch under its own facts and memo) then covers each shared form once per path to it.
;;;;
;;;; DAG-COVER covers such an expression by its shared forms instead [CSE as in RVSDG20, hash-consed as in
;;;; EGG21]: each form read two or more times that the caller takes as a temporary (KEEP-P) is written as a
;;;; leaf, its NAME (a register value: the host reads it as it reads any other), the expression is covered
;;;; with those leaves, and each leaf of the plan is then the temporary's own plan at the kind the plan
;;;; reads it at, covered once for each kind. The plan is the whole instruction again: a later pass
;;;; (isel's WRITES-SSA) computes a subplan read twice once, and the prover and the samples check the
;;;; whole plan against the guest's semantics, as they check any other.
;;;;
;;;; A plan here is isel's (src/isel/tile.lisp): (:leaf x), (:call f), (:static test a b), or
;;;; (:op form kind (operand-kind ...) operand ...).

(in-package :core)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun dag-tree-size (x &optional (limit most-positive-fixnum))
    "the number of forms of X read as a tree (a form read twice counted twice), at most LIMIT"
    (let ((memo (make-hash-table :test 'eq)))
      (labels ((size (y)
                 (cond ((atom y) 0)
                       ((eq (car y) 'quote) 1)
                       ((gethash y memo))
                       (t (setf (gethash y memo)
                                (min limit (1+ (loop for z in (cdr y) sum (size z)))))))))
        (size x))))

  (defun dag-hoist (x keep-p name)
    "-> X with each form read two or more times in it that KEEP-P takes written as (NAME form k), k its
     number, and the bindings ((leaf . form) ...) of those forms, each written so too, an inner form
     before the forms that read it"
    (let ((refs (make-hash-table :test 'eq)) (order nil) (k 0))
      (labels ((count-refs (y)
                 (unless (or (atom y) (eq (car y) 'quote))
                   (when (= (incf (gethash y refs 0)) 1)
                     (mapc #'count-refs (cdr y))
                     (push y order)))))
        (count-refs x))
      (let ((leaves (make-hash-table :test 'eq)) (memo (make-hash-table :test 'eq)) (bindings nil))
        (dolist (y (reverse order))
          (when (and (not (eq y x)) (>= (gethash y refs) 2) (funcall keep-p y))
            (setf (gethash y leaves) (funcall name y (incf k)))))
        (labels ((rep (y top)
                   (cond ((or (atom y) (eq (car y) 'quote)) y)
                         ((and (not top) (gethash y leaves)))
                         ((gethash y memo))
                         (t (setf (gethash y memo)
                                  (let ((ops (mapcar (lambda (z) (rep z nil)) (cdr y))))
                                    (if (every #'eq ops (cdr y)) y (cons (car y) ops))))))))
          (dolist (y (reverse order))
            (let ((leaf (gethash y leaves)))
              (when leaf (push (cons leaf (rep y t)) bindings))))
          (values (rep x t) (nreverse bindings))))))

  (defun dag-plan-fill (plan kind fill)
    "PLAN, read at KIND, with each (:leaf x) whose plan at the kind it is read at FILL gives that plan; nil
     when FILL gives :fail for one. A part of PLAN met again at the same kind is filled once, so that a
     plan the cover gave as a DAG stays one"
    (let ((memo (make-hash-table :test 'eq)))
      (catch 'dag-fail
        (labels ((walk (p k)
                   (if (or (null p) (eq (car p) :call))
                       p
                       (let ((hit (assoc k (gethash p memo))))
                         (if hit
                             (cdr hit)
                             (let ((r (walk-1 p k)))
                               (push (cons k r) (gethash p memo))
                               r)))))
                 (walk-1 (p k)
                   (cond ((eq (car p) :leaf)
                          (let ((q (funcall fill (second p) k)))
                            (cond ((eq q :fail) (throw 'dag-fail nil)) (q q) (t p))))
                         ((eq (car p) :static) (list :static (second p) (walk (third p) k) (walk (fourth p) k)))
                         (t (list* (first p) (second p) (third p) (fourth p)
                                   (loop for c in (cddddr p) for i from 0
                                         collect (walk c (or (and (listp (fourth p)) (nth i (fourth p))) k))))))))
          (walk plan kind)))))

  (defun plan-tile-ops (plan)
    "the :op of each host tile in PLAN, a cover's plan or the (:writes (target . plan) ...) of several results"
    (let ((ops nil))
      (labels ((walk (p)
                 ;; a write (target . plan) is a list whose tail is the plan: each tail is read
                 (loop for x on p while (consp x)
                       do (when (and (eq (car x) :op) (consp (cdr x))) (pushnew (second x) ops :test #'equal))
                          (when (consp (car x)) (walk (car x))))))
        (walk plan)
        (nreverse ops))))

  (defun plans-ops-once (plans operands)
    "the operation of each step of PLANS, once, where it comes last in their post order (both branches of a static choice);
     OPERANDS: a step's plans, in order. Walked from the end, each shared piece once: only its last place counts, and a plan
     is a graph that as a tree may be a million times its size"
    (let ((seen (make-hash-table :test 'eq)) (known (make-hash-table :test 'equal)) (out nil))
      (labels ((walk (p)
                 (unless (or (null p) (member (car p) '(:leaf :call)) (gethash p seen))
                   (setf (gethash p seen) t)
                   (cond ((eq (car p) :static) (walk (fourth p)) (walk (third p)))
                         (t (unless (gethash (second p) known) (setf (gethash (second p) known) t) (push (second p) out))
                            (mapc #'walk (reverse (funcall operands p))))))))
        (mapc #'walk (reverse plans))
        out)))

  (defun dag-mentions-p (x forms)
    "does X hold a form that FORMS (an EQUAL hash table) holds?"
    (let ((seen (make-hash-table :test 'eq)))
      (labels ((walk (y)
                 (cond ((nth-value 1 (gethash y forms)) t)
                       ((or (atom y) (gethash y seen)) nil)
                       (t (setf (gethash y seen) t) (some #'walk y)))))
        (walk x))))

  (defun dag-cover (x kind cover keep-p name &optional (limit 50000))
    "-> X's plan at KIND as COVER (x kind -> cost, plan) gives it, with each shared form KEEP-P takes a
     temporary (DAG-HOIST, DAG-PLAN-FILL) when X read as a tree has more than LIMIT forms; nil, nil when a
     temporary has no plan at a kind it is read at, or a leaf of a plan holds one. The cost is the parts'
     sum. A third value :tree when X is smaller, or has no such form: the caller covers it as it is"
    (if (< (dag-tree-size x (1+ limit)) (1+ limit))
        (values nil nil :tree)
      (multiple-value-bind (top bindings) (dag-hoist x keep-p name)
        (if (null bindings)
            (values nil nil :tree)
            (dag-cover-steps top bindings kind cover)))))

  (defun dag-replace (fn x)
    "X with the first form that FN takes, (FN form) -> (NEW . MORE), written NEW wherever X holds it, and MORE;
     nil when FN takes none. FN is asked once for each shared form, and a form met again is written once: X's
     sharing stays (SUBST would write it as a tree)"
    (let ((seen (make-hash-table :test 'eq)) (taken nil) (written (make-hash-table :test 'eq)))
      (labels ((walk (y)
                 (cond ((or (atom y) (eq (car y) 'quote) (gethash y seen)) nil)
                       ((setq taken (funcall fn y)) y)
                       (t (setf (gethash y seen) t) (some #'walk (cdr y)))))
               (put (z old)
                 (cond ((atom z) z)
                       ((gethash z written))
                       (t (setf (gethash z written)
                                (if (equal z old)
                                    (car taken)
                                    (let ((a (put (car z) old)) (d (put (cdr z) old)))
                                      (if (and (eq a (car z)) (eq d (cdr z))) z (cons a d)))))))))
        (let ((y (walk x)))
          (and y (values (put x y) (cdr taken)))))))

  (defun dag-cover-steps (top bindings kind cover)
    "-> cost and plan at KIND of TOP, a form over the temporaries of BINDINGS ((leaf . form) ...), each covered
     once for each kind it is read at (DAG-COVER); nil, nil when one has no plan there"
    (let ((plans (make-hash-table :test 'equal)) (total 0) (names (make-hash-table :test 'equal)))
      (dolist (b bindings) (setf (gethash (car b) names) b))
      (labels ((fill (leaf k)
                 (let ((b (gethash leaf names)))
                   (cond ((null b) (if (dag-mentions-p leaf names) :fail nil))
                         (t (let ((key (cons leaf k)))
                              (multiple-value-bind (hit found) (gethash key plans)
                                (if found hit
                                    (setf (gethash key plans)
                                          (multiple-value-bind (c p) (funcall cover (cdr b) k)
                                            (if (null c) :fail
                                                (progn (incf total c)
                                                       (or (dag-plan-fill p k #'fill) :fail)))))))))))))
        (multiple-value-bind (c p) (funcall cover top kind)
          (let ((whole (and c (dag-plan-fill p kind #'fill))))
            (if whole (values (+ c total) whole) (values nil nil))))))))

;;; ---- a form rewritten as the DAG it is ------------------------------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun dag-walk (fn tree)
    "TREE with each part FN gives a value for (a second value true) as that value, the rest kept:
     each cons whose parts change nothing is TREE's own, and a cons met again is not walked again"
    (let ((memo nil) (n 0))
      (labels ((walk (x)
                 (multiple-value-bind (v hit) (funcall fn x)
                   (cond (hit v)
                         ((atom x) x)
                         ((and memo (nth-value 1 (gethash x memo))) (gethash x memo))
                         (t (let* ((a (walk (car x))) (d (walk (cdr x)))
                                   (r (if (and (eq a (car x)) (eq d (cdr x))) x (cons a d))))
                              ;; the table for a form past a few dozen conses: a small one is walked alone
                              (when (and (null memo) (> (setq n (1+ n)) 64))
                                (setq memo (make-hash-table :test 'eq)))
                              (when memo (setf (gethash x memo) r))
                              r))))))
        (walk tree))))

  (defun dag-rewrite (fn form &optional (memo (make-hash-table :test 'eq)))
    "FORM with each subform (head . operands) rewritten: (FN x walk) gives its value and true, or nil and
     nil for x with its operands walked (WALK, the walk itself, for FN's own operands); atoms and quoted
     forms are kept. A form whose operands change nothing is FORM's own, and a form met again is not
     walked again: a DAG stays one"
    (labels ((walk (x)
               (if (or (atom x) (eq (car x) 'quote))
                   x
                   (multiple-value-bind (hit found) (gethash x memo)
                     (if found
                         hit
                         (setf (gethash x memo)
                               (multiple-value-bind (v done) (funcall fn x #'walk)
                                 (if done
                                     v
                                     (let ((ops (mapcar #'walk (cdr x))))
                                       (if (every #'eq ops (cdr x)) x (cons (car x) ops)))))))))))
      (walk form)))

  (defun dag-subst (new old tree &key (test #'eql))
    "SUBST's answer, sharing (DAG-WALK)"
    (dag-walk (lambda (x) (if (funcall test old x) (values new t) (values nil nil))) tree))

  (defun dag-sublis (alist tree &key (test #'eql))
    "SUBLIS's answer, sharing (DAG-WALK)"
    (dag-walk (lambda (x) (let ((p (assoc x alist :test test))) (if p (values (cdr p) t) (values nil nil)))) tree)))
