;;;; bake.lisp - a GPU host's registers baked as affine or enumerated forms of run-time values, from its state planner.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The planners (a GPU host's inversion of its derivation: src/isa/pica/
;;;; splan.lisp's PICA-STATE-PLAN, src/isa/voodoo/splan.lisp's) run when the
;;;; presenter is built, never at run time. A state that changes at run time
;;;; (a scissor, a blend mode) is planned at a few values of each variable
;;;; and baked: each register a base plus, per variable, an enumerated or a
;;;; linear change, checked against the planner at the domains' other ends
;;;; (a register that is not affine stops the build, named).
;;;;
;;;;   (present-bake plan fixed vars [:what name])  -> (registers base deltas), searched once (the
;;;;                                    build's search cache keeps it under NAME: PRESENT-SEARCH)
;;;;   (present-bake-form v d j)        -> the run-time form of var V's change to register J
;;;;
;;;; PLAN is a function: wants ((place value) ...) -> ((register . value) ...),
;;;; the build stopping on a refusal. A VAR is (name place kind domain):
;;;; :enum (value ...) whose index is the run-time value, or :linear (p0 p1 ...)
;;;; whose run-time value is the place's value. PLACE (:each place ...) with
;;;; :enum values that are lists sets several places together (a blend's
;;;; equation, factors and constant: one value of the tuple per place). One mechanism for every
;;;; described GPU host: the Voodoo's DEFINE-VP-STATE (vdraster.lisp) and the
;;;; PICA's DEFINE-PC-STATE (pcraster.lisp) both bake through it.

(in-package :present)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun bake-var-at (var k)
    (ecase (third var) (:enum (nth k (fourth var))) (:linear k)))

  (defun bake-var-base (var)
    (ecase (third var) (:enum 0) (:linear (first (fourth var)))))

  (defun bake-wants (fixed vars ks)
    "FIXED and each var's wants at its run-time value; a var whose place is (:each place ...) wants a tuple:
     its :enum values are lists, one value for each place"
    (append fixed
            (loop for v in vars for k in ks
                  append (let ((place (second v)) (value (bake-var-at v k)))
                           (if (and (consp place) (eq (first place) :each))
                               (mapcar #'list (rest place) value)
                               (list (list place value)))))))

  (defun bake-reg-of (writes reg) (or (cdr (assoc reg writes :test #'equal)) 0))

  (defun present-search (what search)
    "SEARCH's result, kept in the build's search cache under WHAT and the digest of what ctil read so far
     (docs/isel.md 'The search cache', as src/isel/front.lisp's PAIR-SEARCH keeps a pair's plans): a build
     or a test that read the same takes it from there"
    ;; the same files as PAIR-SEARCH's, written and read as there; without isel loaded (the presenter's own tests)
    (let ((dir (%setting "search-cache")))
      (kept-search what (and dir (string/= dir "") (format nil "~A/~A.lisp" dir (%input-digest what))) search)))

  (defun present-bake (plan fixed vars &key what)
    "-> (registers base deltas): DELTAS per var, (:enum ((k d_reg ...) ...)) or (:linear (a_reg ...)); WHAT
     a name: the result kept in the search cache (PRESENT-SEARCH)"
    (if what
        (present-search (format nil "present-bake ~A" what) (lambda () (present-bake plan fixed vars)))
        (present-bake-1 plan fixed vars)))

  (defun present-bake-1 (plan fixed vars)
    (let* ((ks0 (mapcar #'bake-var-base vars))
           (base (funcall plan (bake-wants fixed vars ks0)))
           (regs (mapcar #'car base))
           (deltas nil))
      (loop for v in vars for i from 0
            do (flet ((at (k) (let ((ks (copy-list ks0)))
                                (setf (nth i ks) k)
                                (let ((w (funcall plan (bake-wants fixed vars ks))))
                                  (dolist (r w)
                                    (unless (member (car r) regs :test #'equal)
                                      (error "present: register ~S is planned only when ~A is ~S" (car r) (first v) k)))
                                  (mapcar (lambda (r) (- (bake-reg-of w r) (bake-reg-of base r))) regs)))))
                 (push (ecase (third v)
                         (:enum (list :enum (loop for k below (length (fourth v)) collect (cons k (at k)))))
                         (:linear (list :linear (at (+ (first (fourth v)) 1)))))
                       deltas)))
      (setq deltas (nreverse deltas))
      (let* ((ks (mapcar (lambda (v) (ecase (third v) (:enum (- (length (fourth v)) 1)) (:linear (car (last (fourth v))))))
                         vars))
             (w (funcall plan (bake-wants fixed vars ks))))
        (loop for r in regs for j from 0
              do (let ((v (+ (bake-reg-of base r)
                             (loop for var in vars for d in deltas for k in ks
                                   sum (ecase (first d)
                                         (:enum (nth j (cdr (assoc k (second d)))))
                                         (:linear (* (nth j (second d)) (- k (bake-var-base var)))))))))
                   (unless (= (ldb (byte 32 0) v) (bake-reg-of w r))
                     (error "present: register ~S is not affine in ~S (~X planned, ~X baked)"
                            r (mapcar #'first vars) (bake-reg-of w r) v)))))
      (list regs (mapcar (lambda (r) (bake-reg-of base r)) regs) deltas)))

  (defun present-bake-form (v d j)
    "the run-time form of var V's change to register J (D its deltas)"
    (ecase (first d)
      (:enum `(case ,(first v)
                ,@(loop for (k . ds) in (second d)
                        unless (= (nth j ds) 0)
                          collect (list k (nth j ds)))
                (t 0)))
      (:linear (let ((a (nth j (second d))))
                 (if (= a 0) 0 `(* ,a (- ,(first v) ,(bake-var-base v)))))))))
