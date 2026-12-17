;;;; rules.lisp - identities of the normalized vocabulary: a table of proved rewrites that the selectors share.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; (defidentity NAME VARS PATTERN REPLACEMENT [:when (PREDICATE VAR ...)] [:simp T] [:cover T]): PATTERN,
;;;; over the variables VARS, equals REPLACEMENT with each variable's value put in, for every value of them
;;;; where (PREDICATE value ...) holds (each with no WHEN). Each one is proved (prove-same, for every value of
;;;; 64-bit variables and for both truth values of a test: tests/isel/corerules.lisp). Nothing here names an
;;;; ISA or a host. Two readers:
;;;;
;;;;   :simp t    a normal form: the selectors' simplifier (isel's SIMP) puts each match in the replacement's
;;;;              form (IDENTITY-REWRITE), so a rule must take a form one way only, to one no rule takes back;
;;;;   :cover t   one more form a cover may try (isel's *REWRITES*, IDENTITY-COVER-REWRITES), the
;;;;              expression kept as it was too; such a rule has no WHEN.
;;;;
;;;; The normal forms push a NOT down to the tests (De Morgan, a comparison's flip under it): a guard the
;;;; front writes as "raise unless (and A B C)" (isel's address maps, frontmem.lisp) is then an OR of
;;;; flipped comparisons, as a host's compares and flags cover it, where a NOT of a choice has no form. A
;;;; range of a 64-bit value between two constants is one unsigned compare of the value less the low bound.

(in-package :core)

(eval-when (:compile-toplevel :load-toplevel :execute)

  (defvar *identities* nil
    "((name vars pattern replacement when simp cover) ...), in the order DEFIDENTITY gave them")

  (defmacro defidentity (name vars pattern replacement &key when simp cover)
    `(eval-when (:compile-toplevel :load-toplevel :execute)
       (setq *identities* (append (remove ',name *identities* :key #'first)
                                  (list (list ',name ',vars ',pattern ',replacement ',when ,simp ,cover))))
       ',name))

  (defun identity-match (pattern x vars b)
    "the bindings B extended so that PATTERN (over VARS) is X, else :fail; a variable met twice binds one value"
    (cond ((eq b :fail) :fail)
          ((member pattern vars)
           (let ((e (assoc pattern b)))
             (cond ((null e) (acons pattern x b))
                   ((equal (cdr e) x) b)
                   (t :fail))))
          ((atom pattern) (if (eql pattern x) b :fail))
          ((atom x) :fail)
          ((/= (length pattern) (length x)) :fail)
          (t (loop for p in pattern for y in x
                   do (setq b (identity-match p y vars b))
                   until (eq b :fail)
                   finally (return b)))))

  (defun identity-apply (rule x)
    "RULE's replacement of X, or nil when its pattern or its WHEN does not hold"
    (destructuring-bind (name vars pattern replacement when &rest more) rule
      (declare (ignore name more))
      (let ((b (if (and (consp x) (listp (cdr (last x)))) (identity-match pattern x vars nil) :fail)))
        (and (not (eq b :fail))
             (or (null when) (apply (car when) (mapcar (lambda (v) (cdr (assoc v b))) (cdr when))))
             (sublis b replacement)))))

  (defun identity-rewrite (x)
    "X in the replacement's form of the first :simp identity that takes it, else nil (only X's own node: the
     simplifier calls it once X's operands are simplified)"
    (and (consp x)
         (loop for r in *identities*
               when (and (sixth r) (eq (car (third r)) (car x)))
                 do (let ((y (identity-apply r x))) (when y (return y))))))

  (defun identity-cover-rewrites ()
    "the :cover identities as isel's rewrites ((name vars pattern replacement) ...)"
    (loop for r in *identities* when (seventh r) collect (list (first r) (second r) (third r) (fourth r))))

  (defun identity-range-p (lo hi a)
    "are LO and HI integers of 64 bits, and A a value of 64 bits at most (a WRAP of 64 or fewer)?"
    (and (integerp lo) (integerp hi) (<= 0 lo) (< lo (ash 1 64)) (<= 0 hi) (< hi (ash 1 64))
         (consp a) (eq (car a) 'wrap) (integerp (second a)) (<= (second a) 64))))

;;; ---- a 0/1 value tested (once isel's rewrites, tile.lisp: tried by the cover beside the form) ----

;; a test of a 0/1 value against 1 is the test itself
(defidentity b2i-is-one (tt) (b2i (= (b2i tt) 1)) (b2i tt) :cover t)
;; 1 - a is 1 exactly when a is 0
(defidentity one-minus-is-one (a) (b2i (= (- 1 a) 1)) (b2i (= a 0)) :cover t)
;; a 0/1 value is 0 exactly when its test fails (one way: no identity makes (= (b2i x) 0))
(defidentity b2i-is-zero (tt) (b2i (= (b2i tt) 0)) (b2i (not tt)) :cover t)
(defidentity not-equal (a b) (b2i (not (= a b))) (b2i (/= a b)) :cover t)

;;; ---- NOT pushed down to the tests (normal forms) ----

(defidentity not-not (a) (not (not a)) a :simp t)
;; an AND and an OR as the choices AND and OR expand to
(defidentity not-of-and-choice (a b) (not (if a b nil)) (or (not a) (not b)) :simp t)
(defidentity not-of-or-choice (a b) (not (if a a b)) (and (not a) (not b)) :simp t)
(defidentity not-of-or-choice-t (a b) (not (if a t b)) (and (not a) (not b)) :simp t)
(defidentity not-of-and (a b) (not (and a b)) (or (not a) (not b)) :simp t)
(defidentity not-of-or (a b) (not (or a b)) (and (not a) (not b)) :simp t)
(defidentity not-less (a b) (not (< a b)) (>= a b) :simp t)
(defidentity not-less-equal (a b) (not (<= a b)) (> a b) :simp t)
(defidentity not-greater (a b) (not (> a b)) (<= a b) :simp t)
(defidentity not-greater-equal (a b) (not (>= a b)) (< a b) :simp t)
(defidentity not-equal-test (a b) (not (= a b)) (/= a b) :simp t)
(defidentity not-unequal (a b) (not (/= a b)) (= a b) :simp t)

;;; ---- a range between constants: one unsigned compare (normal forms) ----

;; LO <= A <= HI is A - LO, wrapped, below HI - LO + 1 (none when LO > HI: below a number not above 0)
(defidentity range-as-unsigned-below (a lo hi) (if (<= lo a) (<= a hi) nil)
  (< (wrap 64 (- a lo)) (- (+ hi 1) lo)) :when (identity-range-p lo hi a) :simp t)
(defidentity range-as-unsigned-below-and (a lo hi) (and (<= lo a) (<= a hi))
  (< (wrap 64 (- a lo)) (- (+ hi 1) lo)) :when (identity-range-p lo hi a) :simp t)
;; and outside it (the NOT of either, pushed down)
(defidentity outside-range-as-unsigned-at-least (a lo hi) (or (> lo a) (> a hi))
  (>= (wrap 64 (- a lo)) (- (+ hi 1) lo)) :when (identity-range-p lo hi a) :simp t)
