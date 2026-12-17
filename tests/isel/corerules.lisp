;;;; corerules.lisp - core's identities (src/core/rules.lisp) proved, and SIMP's normal forms of a NOT of tests.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Each identity of core's table is proved with PROVE-SAME: its pattern against its replacement, a variable
;;;; that is a test (an operand of NOT, AND, OR, B2I or of a choice) as (/= v 0) of a 64-bit field (both truth
;;;; values), any other a 64-bit field. A range identity is proved for every 64-bit bound, its WHEN aside.
;;;; Then SIMP of a guard written as "not (and kernel-mode in-range aligned)" (isel's address maps): no NOT
;;;; of a choice is left, and its range is one unsigned compare.

(in-package :isel)

(defun corerules-test-vars (pattern vars)
  "the VARS of PATTERN that are tests: an operand of NOT, AND, OR, B2I or of an IF"
  (let ((out nil))
    (labels ((walk (x)
               (when (consp x)
                 (when (member (car x) '(not and or b2i if))
                   (dolist (y (cdr x)) (when (member y vars) (pushnew y out))))
                 (mapc #'walk (cdr x)))))
      (walk pattern))
    out))

(dolist (r *identities*)
  (destructuring-bind (name vars pattern replacement &rest more) r
    (declare (ignore more))
    (let* ((tests (corerules-test-vars pattern vars))
           (al (mapcar (lambda (v) (cons v `(/= ,v 0))) tests))
           ;; a test is a truth value: as a value, its 0/1 (B2I), the form a selector reads
           (wrap-test (lambda (e) (if (and (consp e) (member (car e) '(not and or if < <= > >= = /=))) `(b2i ,e) e)))
           (res (prove-same (funcall wrap-test (sublis al pattern)) (funcall wrap-test (sublis al replacement))
                            :fields (mapcar (lambda (v) (cons v 64)) vars))))
      (format t "~(~A~): ~(~S~)~%" name (car res))
      (unless (eq (car res) :proved) (error "core identity ~A: ~S" name res)))))

(let* ((va '(wrap 64 (+ (:reg rs) (sext 16 imm))))
       (guard `(b2i (not (if (if (/= (logand (:reg st) 6) 0) (/= (logand (:reg st) 6) 0)
                                 (= (logand (:reg st) 24) 0))
                             (if (if (<= #xFFFFFFFF80000000 ,va) (<= ,va #xFFFFFFFFBFFFFFFF) nil)
                                 (= (logand ,va 3) 0)
                                 nil)
                             nil))))
       (s (simp guard)))
  (format t "simp of the guard: ~S~%" s)
  (when (mentions-p s '(not)) (error "a NOT is left: ~S" s))
  (unless (mentions-p s '(>=)) (error "the range is not one unsigned compare: ~S" s))
  (let ((res (prove-same guard s :fields '((imm . 16)))))
    (format t "the guard and its normal form: ~(~S~)~%" (car res))
    (unless (eq (car res) :proved) (error "the guard's normal form: ~S" res))))
