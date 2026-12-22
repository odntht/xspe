;;;; flagbits.lisp - flags of which no two are ever set together, as one choice.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A guest's compare writes its answer as bits, each a test of its own: PowerPC's CR field is less, greater and
;;;; equal of the same two operands, or'ed. A cover then makes each bit alone (a compare, the flag as 0 or 1, a
;;;; shift, an or), for no tile says that one of them being set clears the others. Said, the or is a choice:
;;;;
;;;;   (logior (if A x 0) (if B y 0) (if C z 0)) = (if A x (if B y (if C z 0))), no two of A, B, C ever true
;;;;                                             = (if A x (if B y z)), and one of them always is
;;;;
;;;; which a host's selects cover, a move for each value. EXCLUSIVE-FLAGS writes an expression so, each of the
;;;; two facts proved by its caller (isel: PROVE-SAME); CHEAPEST-COVER keeps the cheaper of the spellings. A fact
;;;; is asked of any operand, not of the one computed (FLAG-FACT): that a product is not both less and greater
;;;; than 0 needs no multiplier in the proof. The plan made of the choice is proved whole, as any plan is.

(in-package :core)

(eval-when (:compile-toplevel :load-toplevel :execute)

  (defun flag-term (x)
    "-> (TEST . c) when X is the constant c where TEST holds and 0 where not: (b2i TEST), (if TEST c 0), or one
     of them shifted left by a constant; else nil"
    (cond ((atom x) nil)
          ((and (eq (car x) 'b2i) (= (length x) 2)) (cons (second x) 1))
          ((and (eq (car x) 'if) (= (length x) 4) (integerp (third x)) (eql (fourth x) 0)) (cons (second x) (third x)))
          ((and (eq (car x) 'ash) (= (length x) 3) (integerp (third x)) (<= 0 (third x) 63))
           (let ((f (flag-term (second x)))) (and f (cons (car f) (ash (cdr f) (third x))))))))

  (defun flag-fact (test)
    "TEST with each value it computes and then compares, or takes to a width, a register of its own (:reg (%flag
     k)), the same value the same register: a test that holds so holds of what is computed. A change of width, a
     place or a field is no such value"
    (let ((values nil))
      (labels ((note (y)
                 (when (consp y)
                   (dolist (z (cdr y))
                     (if (and (member (car y) '(< > <= >= = /= sext wrap)) (consp z)
                              (not (keywordp (car z))) (not (member (car z) '(sext wrap))))
                         (pushnew z values :test #'equal)
                         (note z)))))
               (put (y)
                 (let ((k (and (consp y) (position y values :test #'equal))))
                   (cond (k `(:reg (%flag ,k))) ((atom y) y) (t (cons (car y) (mapcar #'put (cdr y))))))))
        (note test)
        (put test))))

  (defun cheapest-cover (cost plan cover exprs)
    "COST and PLAN, or the cheapest of what COVER (expr -> cost, plan; nil: none) gives EXPRS, a tie to the earlier"
    (dolist (x exprs (values cost plan))
      (multiple-value-bind (c p) (funcall cover x)
        (when (and c (or (null cost) (< c cost))) (setq cost c plan p)))))

  (defun exclusive-flags (x holds)
    "-> (X with the terms of each logical or in it that are flags (FLAG-TERM), no two of them ever set together,
     as one choice), or nil when it has none. (HOLDS test): is TEST proved to hold always? A form read twice is
     written once (X's sharing stays)"
    (let ((memo (make-hash-table :test 'eq)))
      (labels ((terms (y) (if (and (consp y) (eq (car y) 'logior)) (mapcan #'terms (cdr y)) (list y)))
               (choice (flags)
                 (let ((last (if (funcall holds (flag-fact (cons 'or (mapcar #'car flags)))) (cdar (last flags))
                                 (list 'if (caar (last flags)) (cdar (last flags)) 0))))
                   (reduce (lambda (f rest) (list 'if (car f) (cdr f) rest)) (butlast flags) :from-end t :initial-value last)))
               (join (ys)
                 "the terms YS, each group of two flags or more a choice in its first one's place"
                 (let* ((f (and ys (flag-term (first ys)))) (group (and f (list f))) (others nil))
                   (when f
                     (dolist (y (rest ys))
                       (let ((g (flag-term y)))
                         (if (and g (every (lambda (h) (funcall holds (flag-fact `(not (and ,(car h) ,(car g)))))) group)) (push g group) (push y others)))))
                   (cond ((null ys) nil)
                         ((rest group) (cons (choice (nreverse group)) (join (nreverse others))))
                         (t (cons (first ys) (join (rest ys)))))))
               (walk (y)
                 (cond ((or (atom y) (eq (car y) 'quote)) y)
                       ((gethash y memo))
                       (t (setf (gethash y memo)
                                (let* ((old (and (eq (car y) 'logior) (terms y)))
                                       (new (and (> (count-if #'flag-term old) 1) (join old))))
                                  (cond ((= (length new) 1) (first new))
                                        ((< 1 (length new) (length old)) (cons 'logior (mapcar #'walk new)))
                                        (t (let ((zs (mapcar #'walk (cdr y)))) (if (every #'eq zs (cdr y)) y (cons (car y) zs)))))))))))
        (let ((new (walk x))) (and (not (eq new x)) (list new)))))))
