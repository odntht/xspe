;;;; flagbits.lisp - flags no two of which are ever set together, written as one choice (src/core/flagbits.lisp).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The two facts a choice stands on are found here by trying every A and B of -4 to 4 (isel proves them), and
;;;; each choice made is evaluated against the or it came from, on the same values. A register of a fact's own
;;;; (FLAG-FACT's (:reg (%flag k)), at most two here) is A or B.

(in-package :core)

(defun fb-value (x a b)
  "expression X's value (a test's: true or false) where A and B are these"
  (cond ((eq x 'a) a) ((eq x 'b) b) ((atom x) x)
        ((eq (car x) :reg) (if (= (second (second x)) 0) a b))
        (t (let ((v (lambda (y) (fb-value y a b))))
             (case (car x)
               (if (if (funcall v (second x)) (funcall v (third x)) (funcall v (fourth x))))
               (b2i (if (funcall v (second x)) 1 0))
               (not (not (funcall v (second x))))
               (and (every v (cdr x)))
               (or (some v (cdr x)))
               (< (< (funcall v (second x)) (funcall v (third x))))
               (> (> (funcall v (second x)) (funcall v (third x))))
               (<= (<= (funcall v (second x)) (funcall v (third x))))
               (>= (>= (funcall v (second x)) (funcall v (third x))))
               (= (= (funcall v (second x)) (funcall v (third x))))
               (ash (ash (funcall v (second x)) (funcall v (third x))))
               (* (* (funcall v (second x)) (funcall v (third x))))
               (logand (logand (funcall v (second x)) (funcall v (third x))))
               (logior (reduce #'logior (mapcar v (cdr x))))
               (t (error "fb-value: no ~S" (car x))))))))

(defun fb-every (fn) (loop for a from -4 to 4 always (loop for b from -4 to 4 always (funcall fn a b))))

(let ((*print-pretty* nil) (asked 0))
  (flet ((holds (test) (incf asked) (fb-every (lambda (a b) (fb-value test a b)))))
    (dolist (c '(("less, greater and equal, a carry beside them"
                  (logior (ash (b2i (< a b)) 3) (ash (b2i (> a b)) 2) (ash (b2i (= a b)) 1) (logand a 1)))
                 ("less and greater: neither may hold" (logior (ash (b2i (< a b)) 3) (ash (b2i (> a b)) 2)))
                 ("the ors nested, in a choice's two arms"
                  (if (= a 1) (logior (logior (if (< a b) 8 0) (b2i (= a b))) (ash (b2i (> a b)) 2)) (logand b 3)))
                 ("two pairs, each of its own compare"
                  (logior (b2i (< a 0)) (ash (b2i (< b 0)) 1) (ash (b2i (>= a 0)) 2) (ash (b2i (>= b 0)) 3)))
                 ("at most, at least: both hold where equal" (logior (ash (b2i (<= a b)) 3) (ash (b2i (>= a b)) 2)))
                 ("a product and 0" (logior (ash (b2i (< (* a b) 0)) 3) (ash (b2i (> (* a b) 0)) 2) (ash (b2i (= (* a b) 0)) 1)))
                 ("one flag alone" (logior (ash (b2i (< a b)) 3) (logand a 1)))))
      (setq asked 0)
      (let ((new (first (exclusive-flags (second c) #'holds))))
        (format t "~A:~%  ~(~S~)~%  ~:[stays~;~:*~(~S~)~], ~D fact~:P asked~%" (first c) (second c) new asked)
        (when (and new (not (fb-every (lambda (a b) (= (fb-value (second c) a b) (fb-value new a b))))))
          (error "~A: the choice has another value" (first c)))))
    ;; a fact is asked of any value in the place of one that is computed; a place, a field or a width stays
    (dolist (f '((not (and (< (* a b) 0) (= (* a b) 0))) (< (sext 64 (+ a b)) (sext 16 b)) (= (wrap 32 (:reg ra)) (- a b))))
      (format t "the fact ~(~S~) is asked as ~(~S~)~%" f (flag-fact f)))
    ;; a form read twice is written once
    (let* ((or2 (list 'logior '(b2i (< a b)) '(ash (b2i (> a b)) 1))) (new (first (exclusive-flags (list 'logand or2 (list 'ash or2 1)) #'holds))))
      (format t "an or read twice is one form in the answer: ~A~%" (if (eq (second new) (second (third new))) "yes" "no")))))

(let ((prices '((x 5 px) (y 3 py) (z 3 pz) (none nil nil))))
  (flet ((cover (e) (values-list (cdr (assoc e prices)))))
    (format t "the cheapest cover of a plan of 4 and x, y, z: ~(~S~)~%" (multiple-value-list (cheapest-cover 4 'p #'cover '(x y z))))
    (format t "of a plan of 3: ~(~S~); of no plan: ~(~S~); where none has one: ~(~S~)~%"
            (multiple-value-list (cheapest-cover 3 'p #'cover '(x y z))) (multiple-value-list (cheapest-cover nil nil #'cover '(none x)))
            (multiple-value-list (cheapest-cover nil nil #'cover '(none))))))
