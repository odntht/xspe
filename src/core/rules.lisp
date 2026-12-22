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
    "((name vars pattern replacement when simp cover widths) ...), in the order DEFIDENTITY gave them")

  (defvar *simp-identities-by-head* (make-hash-table :test 'eq)
    "pattern head symbol -> :simp identities whose pattern starts with that head, in DEFIDENTITY order")

  (defun register-identity (entry)
    (let ((name (first entry)))
      (setq *identities* (append (remove name *identities* :key #'first) (list entry)))
      (clrhash *simp-identities-by-head*)
      (dolist (r *identities*)
        (when (and (sixth r) (consp (third r)))
          (push r (gethash (car (third r)) *simp-identities-by-head*))))
      (maphash (lambda (k v) (setf (gethash k *simp-identities-by-head*) (nreverse v)))
               *simp-identities-by-head*)
      name))

  (defmacro defidentity (name vars pattern replacement &key when simp cover widths)
    `(eval-when (:compile-toplevel :load-toplevel :execute)
       (register-identity (list ',name ',vars ',pattern ',replacement ',when ,simp ,cover ',widths))))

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

  (defvar *identity-rewrite-hooks* nil
    "((name heads fn) ...) of solver rewrite hooks registered by later core modules (dioph)")

  (defvar *identity-rewrite-hooks-by-head* (make-hash-table :test 'eq)
    "head-symbol -> list of hook fns for O(1) dispatch inside IDENTITY-REWRITE")

  (defvar *dioph-rewrite-fn* nil
    "late-bound solver callback populated by src/core/dioph.lisp for DIOPH-TRY-REWRITE")

  (defun register-identity-rewrite-hook (name heads fn)
    "register (or replace) rewrite hook NAME dispatched only when (car x) is in HEADS.
     Hooks must be O(1)/bounded-cost, domain-exact, and strictly simplifying."
    (setq *identity-rewrite-hooks*
          (append (remove name *identity-rewrite-hooks* :key #'first)
                  (list (list name heads fn))))
    (clrhash *identity-rewrite-hooks-by-head*)
    (dolist (entry *identity-rewrite-hooks*)
      (destructuring-bind (hname hheads hfn) entry
        (declare (ignore hname))
        (dolist (hd hheads)
          (setf (gethash hd *identity-rewrite-hooks-by-head*)
                (append (gethash hd *identity-rewrite-hooks-by-head*) (list hfn))))))
    name)

  (defun identity-rewrite (x)
    "X in the replacement's form of the first :simp identity or registered core rewrite hook
     that takes it, else nil (only X's own node: the simplifier calls it once X's operands are simplified)"
    (and (consp x)
         (or (loop for r in (gethash (car x) *simp-identities-by-head*)
                   do (let ((y (identity-apply r x))) (when y (return y))))
             (let ((hooks (gethash (car x) *identity-rewrite-hooks-by-head*)))
               (when hooks
                 (loop for fn in hooks
                       do (let ((y (funcall fn x))) (when y (return y)))))))))

  (defun dioph-try-rewrite (expr &key (domain :exact) (bit-lower nil) (dioph-domain nil) (ring nil) width)
    "O(1)/bounded-cost algebraic, IEEE 754 float bit-hack, and Diophantine rational-interpolation
     rewrite entry point backed by src/core/dioph.lisp; returns rewritten IR or nil."
    (and *dioph-rewrite-fn*
         (funcall *dioph-rewrite-fn* expr
                  :domain domain :bit-lower bit-lower
                  :dioph-domain dioph-domain :ring ring :width width)))

  (defun identity-cover-rewrites ()
    "the :cover identities as isel's rewrites ((name vars pattern replacement [widths]) ...)"
    (loop for r in *identities*
          when (seventh r)
            collect (if (eighth r)
                        (list (first r) (second r) (third r) (fourth r) (eighth r))
                        (list (first r) (second r) (third r) (fourth r)))))

  (defun identity-mask-within-p (w m)
    "is M a non-negative integer whose bits all lie below bit W (0 <= M < 2^W)?"
    (and (integerp w) (> w 0) (integerp m) (>= m 0) (< m (ash 1 w))))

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
;; a conjunction or disjunction of tests (as AND / OR expand to choices, or written directly)
(defidentity b2i-of-and-choice (a b) (b2i (if a b nil)) (logand (b2i a) (b2i b)) :cover t)
(defidentity b2i-of-or-choice (a b) (b2i (if a t b)) (logior (b2i a) (b2i b)) :cover t)
(defidentity b2i-of-and (a b) (b2i (and a b)) (logand (b2i a) (b2i b)) :cover t)
(defidentity b2i-of-or (a b) (b2i (or a b)) (logior (b2i a) (b2i b)) :cover t)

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

;;; ---- redundant wraps on bitwise operations ----

;; a shift count masked by M (< 2^W) makes (wrap W X) redundant on the count
(defidentity ash-logand-wrap-mask (v w x m)
  (ash v (logand (wrap w x) m)) (ash v (logand x m))
  :when (identity-mask-within-p w m) :simp t)
(defidentity ash-neg-logand-wrap-mask (v w x m)
  (ash v (- (logand (wrap w x) m))) (ash v (- (logand x m)))
  :when (identity-mask-within-p w m) :simp t)

;; bitwise ops with wrapped sign-extended operands: when A fits in W unsigned bits,
;; (wrap W (sext K B)) is redundant under LOGAND and hoists outside LOGIOR/LOGXOR
(defidentity logand-wrap-sext-r (w k a b) (logand a (wrap w (sext k b))) (logand a (sext k b))
  :widths ((a w)) :cover t)
(defidentity logior-wrap-sext-r (w k a b) (logior a (wrap w (sext k b))) (wrap w (logior a (sext k b)))
  :widths ((a w)) :cover t)
(defidentity logxor-wrap-sext-r (w k a b) (logxor a (wrap w (sext k b))) (wrap w (logxor a (sext k b)))
  :widths ((a w)) :cover t)
(defidentity logior-wrap-sext-both (w k a b) (logior (wrap w a) (wrap w (sext k b))) (wrap w (logior a (sext k b)))
  :cover t)
(defidentity logxor-wrap-sext-both (w k a b) (logxor (wrap w a) (wrap w (sext k b))) (wrap w (logxor a (sext k b)))
  :cover t)

;;; ---- modular 3-term add / subtract-of-sum regrouping ----

;; modular addition and subtraction: wrap the inner pair at width W so narrow-width
;; immediate forms (e.g. 32-bit unsigned imm32) match directly without a wider load
(defidentity wrap-add-wrap-l (w a b c) (wrap w (+ (+ a b) c)) (wrap w (+ (wrap w (+ a b)) c)) :cover t)
(defidentity wrap-sub-add-r (w a b c) (wrap w (- a (+ b c))) (wrap w (- (wrap w (- a b)) c)) :cover t)
(defidentity wrap-sub-add-rc (w a b c) (wrap w (- a (+ b c))) (wrap w (- (wrap w (- a c)) b)) :cover t)

;;; ---- compound two-flag conditional selects (1-bit boolean algebra) ----

;; Two 1-bit flag tests combined in a choice collapse to a single test against 1
;; (matching explicit-conditions's (= cond 1) form directly for both CPU and GPU hosts).
(defidentity if-and-both-zero (a b x y) (if (if (= a 0) (= b 0) nil) x y) (if (= (logior a b) 1) y x)
  :widths ((a 1) (b 1)) :cover t)
(defidentity if-or-both-one (a b x y) (if (if (= a 1) (= a 1) (= b 1)) x y) (if (= (logior a b) 1) x y)
  :widths ((a 1) (b 1)) :cover t)
(defidentity if-and-both-one (a b x y) (if (if (= a 1) (= b 1) nil) x y) (if (= (logand a b) 1) x y)
  :widths ((a 1) (b 1)) :cover t)
(defidentity if-or-both-zero (a b x y) (if (if (= a 0) (= a 0) (= b 0)) x y) (if (= (logand a b) 1) y x)
  :widths ((a 1) (b 1)) :cover t)
(defidentity if-and-one-zero (a b x y) (if (if (= a 1) (= b 0) nil) x y) (if (= (- a b) 1) x y)
  :widths ((a 1) (b 1)) :cover t)
(defidentity if-and-zero-one (a b x y) (if (if (= a 0) (= b 1) nil) x y) (if (= (- b a) 1) x y)
  :widths ((a 1) (b 1)) :cover t)
(defidentity if-or-zero-one (a b x y) (if (if (= a 0) (= a 0) (= b 1)) x y) (if (= (- a b) 1) y x)
  :widths ((a 1) (b 1)) :cover t)
(defidentity if-or-one-zero (a b x y) (if (if (= a 1) (= a 1) (= b 0)) x y) (if (= (- b a) 1) y x)
  :widths ((a 1) (b 1)) :cover t)

;;; ---- IEEE 754 subnormal, sign and denormal-flush identities ----

(defidentity fsubnormal-p-32-bits (x a b)
  (if (fsubnormal-p :f32 x) a b)
  (if (if (/= (logand x #x7FFFFFFF) 0) (< (logand x #x7FFFFFFF) #x00800000) nil) a b)
  :cover t)
(defidentity fsubnormal-p-64-bits (x a b)
  (if (fsubnormal-p :f64 x) a b)
  (if (if (/= (logand x #x7FFFFFFFFFFFFFFF) 0) (< (logand x #x7FFFFFFFFFFFFFFF) #x0010000000000000) nil) a b)
  :cover t)
(defidentity b2i-fsubnormal-p-32-bits (x)
  (b2i (fsubnormal-p :f32 x))
  (b2i (if (/= (logand x #x7FFFFFFF) 0) (< (logand x #x7FFFFFFF) #x00800000) nil))
  :cover t)
(defidentity b2i-fsubnormal-p-64-bits (x)
  (b2i (fsubnormal-p :f64 x))
  (b2i (if (/= (logand x #x7FFFFFFFFFFFFFFF) 0) (< (logand x #x7FFFFFFFFFFFFFFF) #x0010000000000000) nil))
  :cover t)
(defidentity fsign-32-is-bit-31 (x) (fsign :f32 x) (bit-at x 31) :cover t)
(defidentity fsign-64-is-bit-63 (x) (fsign :f64 x) (bit-at x 63) :cover t)
