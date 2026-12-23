;;;; grvbody.lisp - a rule's body in whole numbers as steps on 32 bits (src/core/bodysteps.lisp, bodyplan.lisp): the rows, and bodies of the tree.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; 1. Every row of the two tables proved by SAT; rows made wrong on purpose are refuted, so the proof can fail.
;;;; 2. Bodies as their machines have them (the PICA200's declared equations; the 2D engine's effects and a GX
;;;;    stage as their manuals say them): each has a plan on grv's kinds, and SAT proves its steps equal
;;;;    to the body on every value of its operands' ranges, the ranges of the forms between included.
;;;; 3. A body whose step has no rule is refused, and the form that has none is named.

(in-package :isel)

;; what the search does for core's pass
(setq *body-range* (lambda (x facts) (let ((*range-facts* facts)) (const-range x)))
      *body-cover* (lambda (steps kinds) (grv-op-plan steps :u32 kinds))
      *body-prover* #'op-prove-plan-eq)

(format t "rows proved (words, rules): ~S~%" (body-prove))
(dolist (row '(((< a b) (b2i (< a b)) :signed :signed)
               ((ash a (- b)) (ash a (- (logand b 31))) :signed :count)
               ((floor a b) (floor a b) :signed :divisor)
               ((+ a b) (+ a b) :any :any)
               ((= a b) (b2i (= a b)) :any :any)
               ((mod a b) (mod a b) :signed :divisor)))
  (let ((r (body-prove-row (first row) (second row) (cddr row))))
    (format t "wrong row ~S ~S: ~A~%" (first row) (cddr row) (if (eq r t) "PROVED" (car (second r))))))

(defun gbt-nodes (p)
  "the different nodes of the plan P"
  (let ((seen nil))
    (labels ((walk (p) (cond ((or (atom p) (eq (car p) :leaf)) nil)
                             ((member p seen :test #'equal) nil)
                             (t (push p seen) (mapc #'walk (if (eq (car p) :gamma) (cdr p) (cddddr p)))))))
      (walk p))
    (length seen)))

(defvar *gbt-seed* 20261222)
(declaim (type u64 *gbt-seed*))
(defun gbt-any (n)
  (setq *gbt-seed* (ldb (byte 64 0) (+ (* *gbt-seed* 6364136223846793005) 1442695040888963407)))
  (mod (ash *gbt-seed* -20) n))
(defun gbt-agrees (x steps ranges)
  "the body X itself, before the pass has touched it, against STEPS: at both ends of every operand's range and at random
   values between -> how many points of how many are the same, and the first that is not"
  (let* ((names (mapcar #'first ranges)) (n (length ranges)) (points (+ (ash 1 n) 200)) (same 0) (wrong nil)
         (f (eval `(lambda ,names (declare (ignorable ,@names)) ,x))) (g (eval `(lambda ,names (declare (ignorable ,@names)) ,steps))))
    (dotimes (k points)
      (let* ((at (loop for (nil lo hi) in ranges for i from 0
                       collect (if (< k (ash 1 n)) (if (logbitp i k) hi lo)
                                   (case (gbt-any 4) (0 (max lo (min hi (- (gbt-any 9) 4)))) (t (+ lo (gbt-any (1+ (- hi lo))))))))))
        (if (= (ldb (byte 32 0) (apply f at)) (ldb (byte 32 0) (apply g (mapcar (lambda (v) (ldb (byte 32 0) v)) at))))
            (incf same)
            (unless wrong (setq wrong at)))))
    (format nil "~D of ~D~@[, not at ~S~]" same points wrong)))

(defun gbt-body (name x ranges)
  (let* ((steps (body-steps x ranges)) (plan (and steps (body-plan x ranges)))
         (value (loop for (v lo) in ranges collect (cons v (if (< lo 0) `(sext 32 ,v) v))))
         (assume (cons 'and (loop for (v lo hi) in ranges for e = (cdr (assoc v value))
                                  append (if (< lo 0) `((<= ,lo ,e) (<= ,e ,hi)) `((<= ,lo ,e) (<= ,e ,hi)))))))
    (format t "~A: ~:[no plan~;~:*~D nodes~], the points that are the body: ~A; its steps, the body written out: ~A~%" name (and plan (gbt-nodes plan))
            (and steps (gbt-agrees x steps ranges))
            (and steps (car (op-prove-plan-eq `(wrap 32 ,(sublis value (body-expand x))) steps
                                              (mapcar (lambda (r) (cons (first r) 32)) ranges) assume 32))))))

(defun gbt-here (x)
  "X, another package's form, with its variables here"
  (cond ((consp x) (cons (gbt-here (car x)) (gbt-here (cdr x))))
        ((and x (symbolp x) (eq (symbol-package x) (find-package :isa.pica))) (intern (symbol-name x) :isel))
        (t x)))

;;; ---- the PICA200's equations (src/isa/pica/frag.lisp), an operation each
(dolist (op '(0 1 2 3 4 5 8))
  (gbt-body (format nil "pica stage, operation ~D" op) (subst op 'op (gbt-here isa.pica::*pica-tev-op-expr*)) '((a 0 255) (b 0 255) (c 0 255))))
(gbt-body "pica scale 4" (subst 4 'scale (gbt-here isa.pica::*pica-tev-scale-expr*)) '((r 0 255)))
(dolist (e '(0 1 2 3))
  (gbt-body (format nil "pica blend ~D" e) (subst e 'eq (gbt-here isa.pica::*pica-blend-expr*)) '((s 0 255) (d 0 255) (sf 0 255) (df 0 255))))

;;; ---- the 2D engine of the GBA and the DS: its blend, its darkening, a layer that shows
(gbt-body "2D blend, 5 bits" '(min 31 (ash (+ (* a ea) (* b eb)) -4)) '((a 0 31) (b 0 31) (ea 0 16) (eb 0 16)))
(gbt-body "2D blend, 6 bits" '(min 63 (ash (+ (* a ea) (* b eb) 8) -4)) '((a 0 63) (b 0 63) (ea 0 16) (eb 0 16)))
(gbt-body "2D darker" '(- a (ash (+ (* a f) 7) -4)) '((a 0 63) (f 0 16)))
(gbt-body "2D a layer shows" '(if (and (/= c 0) (logbitp n m)) front behind)
          '((c 0 #x1FFFF) (m 0 63) (n 0 3) (front 0 #xFFFFFFFF) (behind 0 #xFFFFFFFF)))

;;; ---- a stage of GX: registers of 11 bits with a sign, a choice by CASE and COND, a halving that keeps the sign
(dolist (s '((0 0 0) (1 1 2) (3 1 1)))
  (destructuring-bind (scale sub bias) s
    (gbt-body (format nil "gx stage ~S" s)
              (sublis `((scale . ,scale) (sub . ,sub) (bias . ,bias))
                      '(let* ((a8 (logand a 255)) (b8 (logand b 255)) (c8 (logand c 255)) (cc (+ c8 (ash c8 -7)))
                              (lerp (+ (* a8 (- 256 cc)) (* b8 cc))) (shl (case scale (1 1) (2 2) (t 0)))
                              (tmp (ash (+ (ash lerp shl) (cond ((= scale 3) 0) ((= sub 1) 127) (t 128))) -8))
                              (dd (+ d (case bias (1 128) (2 -128) (t 0)))))
                        (max -1024 (min 1023 (ash (+ (ash dd shl) (if (= sub 1) (- tmp) tmp)) (if (= scale 3) -1 0))))))
              '((a -1024 1023) (b -1024 1023) (c -1024 1023) (d -1024 1023)))))

;;; ---- the forms that the cover does not read as they stand (found on the GS's rules)
(gbt-body "a bit compared with 1" '(if (= (ldb (byte 1 3) p) 1) 0 (logand q 1)) '((p 0 #xFFFFFFFF) (q 0 #xFFFFFFFF)))
(gbt-body "saturated, signed" '(satu 8 (- p q)) '((p 0 511) (q 0 511)))
;; two products after one another are past what SAT does in minutes: small operands here (the rows stand for all)
(gbt-body "a product of three, shifted down with its sign" '(ash (* (- p q) r s) -3) '((p 0 7) (q 0 7) (r 0 7) (s 0 7)))
(gbt-body "one of two tests" '(if (or (< p q) (not (<= q r))) 0 1) '((p 0 4095) (q 0 4095) (r 0 4095)))
(gbt-body "sign extended from 9 bits" '(+ (sext 9 p) 7) '((p 0 #xFFFFFFFF)))

;;; ---- a body that uses what its machine has: a sign that a test reads, a macro with bindings, a function read in place
(gbt-body "a sign tested" '(if (< (sext 32 p) 0) 0 (logand p 255)) '((p 0 #xFFFFFFFF)))
(defmacro gbt-tile (x y) `(let* ((column (ash ,x -3)) (row (ash ,y -3))) (+ (* row 32) column)))
(gbt-body "a macro with bindings" '(* 8 (gbt-tile x y)) '((x 0 255) (y 0 255)))
(defmacro gbt-place-form (x y) `(let ((line (* ,y 1024))) (+ line ,x)))
(defun gbt-place (x y) (gbt-place-form x y))
(setf (get 'gbt-place :in-place) 'gbt-place-form)
(gbt-body "a function read in place" '(gbt-place (+ x 16) y) '((x 0 255) (y 0 511)))
;; an ISA's function has the machine as its first argument, which is no value of the body
(defmacro gbt-less-form (a b) `(- ,a ,b))
(setf (get 'gbt-less :expansion) 'gbt-less-form)
(format t "an ISA's function read in place: ~S~%" (body-expand '(gbt-less cpu p q)))
(format t "one without a machine: ~S~%" (body-expand '(gbt-place p q)))
(gbt-body "a field put into a word" '(dpb (+ p 1) (byte 5 10) q) '((p 0 255) (q 0 #xFFFFFFFF)))
(gbt-body "the whole word put" '(dpb p (byte 32 0) q) '((p 0 #xFFFFFFFF) (q 0 #xFFFFFFFF)))

;;; ---- a division by a number that is not known, its range without 0
(gbt-body "a quotient by a number" '(floor p q) '((p 0 1000) (q 1 63)))
(gbt-body "one of a number below zero, held" '(max -100 (min 100 (truncate p q))) '((p -512 511) (q 1 31)))
(gbt-body "what is left" '(mod p q) '((p 0 255) (q 1 15)))

;;; ---- past 32 bits, and names: what a body is before the pass writes it out
(gbt-body "shifted right by 32" '(ash p -32) '((p 0 #xFFFFFFFF)))
(gbt-body "a field above the word" '(ldb (byte 8 32) p) '((p 0 #xFFFFFFFF)))
(gbt-body "shifted right by 40, with a sign" '(ash p -40) '((p -1024 1023)))
(gbt-body "a field put into a wide product" '(ash (dpb 1 (byte 8 0) (* p q)) -16) '((p 0 #xFFF) (q 0 #xFFFF)))
(gbt-body "in place, an operand named as what the form binds" '(gbt-place line y) '((line 0 255) (y 0 255)))
(gbt-body "one function in place in another" '(gbt-place (gbt-place line y) (+ line 1)) '((line 0 255) (y 0 255)))

;;; ---- refused, and why
(dolist (e '(("a product past 32 bits, compared" (if (< (* p q) 9) 1 0) ((p 0 #xFFFFFFFF) (q 0 #xFFFFFFFF)))
             ("a floor below zero" (floor (- p 5) 3) ((p 0 9)))
             ("a bit put into a number below zero, compared" (if (< (dpb 1 (byte 1 0) q) 0) 1 0) ((q -1024 1023)))
             ("a wide product, a field put into it, shifted down" (ash (dpb 1 (byte 8 0) (* p q)) -16) ((p 0 #xFFFFF) (q 0 #xFFFFF)))
             ("a float's operation" (fadd :f32 :rne p q) ((p 0 #xFFFFFFFF) (q 0 #xFFFFFFFF)))
             ("a divisor that can be 0" (floor p q) ((p 0 9) (q 0 9)))
             ("a word of no rule" (integer-length p) ((p 0 255)))))
  (destructuring-bind (name x ranges) e
    (format t "~A: ~A, ~A~%" name (if (body-steps x ranges) "STEPS" "refused") (let ((why (format nil "~S" *body-why*))) (subseq why 0 (min 160 (length why)))))))

;;; ---- a value read twice is one form
(let ((x '(let* ((a (logxor (+ p 1) (ash p -1))) (b (logxor (+ a 1) (ash a -1))) (c (logxor (+ b 1) (ash b -1))) (d (logxor (+ c 1) (ash c -1)))
                 (e (logxor (+ d 1) (ash d -1))) (f (logxor (+ e 1) (ash e -1)))) f))
      (seen (make-hash-table :test 'eq)) (tree 0))
  (labels ((walk (y) (when (consp y) (incf tree) (setf (gethash y seen) t) (mapc #'walk (cdr y)))))
    (walk (body-steps x '((p 0 #xFFFF)))))
  (format t "six values, each read twice: ~D forms, as a tree ~D~%" (hash-table-count seen) tree))
