;;;; planwalk.lisp - walks over plans, each shared piece once (src/core/bits.lisp, EQUAL-LISTS-WALK; src/core/dag.lisp, PLANS-OPS-ONCE)
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A plan is a graph: one of 60 steps that each take the step before twice has 2^60 ways to its leaf. A walk of the tree
;;;; does not come to an end on it. The results are held to the ones of the plain walks on small plans.
(in-package :core)

(defun walk-check (what got want)
  (format t "~A ~A~@[: ~S~]~%" (if (equal got want) "ok" "FAIL") what (and (not (equal got want)) got)))

(defun diamond (n leaf)
  "N steps, each of the one before twice"
  (let ((p leaf)) (dotimes (i n p) (setq p (list :op (if (evenp i) 'even 'odd) :v128 '(:v128 :v128) p p)))))

(defun ops-as-a-tree (p)
  "PLANS-OPS-ONCE's operations of P with every repeat, in post order"
  (cond ((or (null p) (member (car p) '(:leaf :call))) nil)
        ((eq (car p) :static) (append (ops-as-a-tree (third p)) (ops-as-a-tree (fourth p))))
        (t (append (loop for c in (cddddr p) append (ops-as-a-tree c)) (list (second p))))))

(let ((x (list 1 "ab" (vector 1 (list 2 "c")) 'q 1.5 nil)) (y (list 1 (copy-seq "ab") (vector 1 (list 2 "c")) 'q 1.5 nil)))
  (walk-check "the same: numbers, strings, vectors and lists" (same-plans-p x y) t)
  (walk-check "not the same: a longer list, a dotted one, a float, a letter's case, a vector's element, a vector and a list, another shape"
              (list (same-plans-p x (append y '(1))) (same-plans-p '(1 . 2) '(1 2)) (same-plans-p '(1) '(1.0)) (same-plans-p "a" "A")
                    (same-plans-p (vector 1 2) (vector 1 3)) (same-plans-p (vector 1 2) '(1 2)) (same-plans-p '(a (b)) '((a) b)))
              '(nil nil nil nil nil nil nil)))
(walk-check "two plans of 60 steps, made apart" (same-plans-p (diamond 60 (list :leaf 'x)) (diamond 60 (list :leaf 'x))) t)
(walk-check "and with another leaf" (same-plans-p (diamond 60 (list :leaf 'x)) (diamond 60 (list :leaf 'y))) nil)
(walk-check "a list of 100000" (let ((l (loop for i below 100000 collect i))) (same-plans-p l (copy-list l))) t)
(flet ((ops (plans) (plans-ops-once plans #'cddddr)))
  (walk-check "the operations of 60 steps" (ops (list (diamond 60 '(:leaf x)))) '(even odd))
  (let* ((a (list :op 'a :i64 '(:i64) '(:leaf x))) (b (list :op 'b :i64 '(:i64 :i64) a '(:call f))) (s (list :static '(= f 0) b a))
         (plans (list (list :op 'c :i64 '(:i64 :i64) b a) (list :op 'd :i64 '(:i64 :i64) s b) nil a (list :op 'c :i64 '(:i64) s))))
    (walk-check "each once, where it comes last" (ops plans) (remove-duplicates (mapcan #'ops-as-a-tree plans) :test #'equal))
    (walk-check "in another order of the plans" (ops (reverse plans)) (remove-duplicates (mapcan #'ops-as-a-tree (reverse plans)) :test #'equal))))
