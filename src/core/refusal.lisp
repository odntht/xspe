;;;; refusal.lisp - what a pair's search says of an instruction beside its plans: why it is refused, what a proof trusts.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A pair that searches each variant of an instruction (isel's auto pairs) keeps the variants that
;;;; hold and gives one reason for the rest. A variant whose check says "unsatisfiable guard" is under
;;;; a guard no field value satisfies: what is left of an instruction whose every real way fell.
;;;;
;;;; A proof may trust what it does not prove: a named exact case of the floats, sampled in the run
;;;; (isel's fexact.lisp), or a relaxed rounding. A kept plan's trusts are a note among the pair's
;;;; refusals, "warning: proved given CASE; CASE": the warnings are the notes on whole plans.

(in-package :core)

(defun refusal-reason (why kept trivial-p)
  "the refusal text of an instruction of WHY (its variants' and its dropped cases' reasons, in that order)
   and KEPT (its variants kept): the first reason, under \"trivial: \" when each kept variant is TRIVIAL-P,
   \"partial: \" when some other is kept. Where a variant is under an unsatisfiable guard, the reason is a
   dropped case's (the guard noted after it), else that no covering reaches a case a field value takes:
   the cover excluded each branch of its static choices with no cover, and only one no field value takes
   is left. A guard built wrong is refused so too: the unsatisfiable guard stays in the text"
  (let* ((real (find-if (lambda (r) (string/= r "unsatisfiable guard")) why))
         (reason (cond ((not (member "unsatisfiable guard" why :test #'string=)) (first why))
                       (real (format nil "~A (and a variant under an unsatisfiable guard)" real))
                       (t "no covering of a case a field value reaches (the variant left is under an unsatisfiable guard)"))))
    (cond ((not kept) reason)
          ((every trivial-p kept) (format nil "trivial: ~A" reason))
          (t (format nil "partial: ~A" reason)))))

(defun static-sides-proved (r1 r2)
  "the status of a proof in two parts (a static test's two values, two writes), R1 and R2 the status of each: the
   first not proved, else (:proved) with what both trust (:exact, :assume) and the first :lemma of either"
  (cond ((not (eq (car r1) :proved)) r1)
        ((not (eq (car r2) :proved)) r2)
        (t (let ((exact (union (getf (cdr r1) :exact) (getf (cdr r2) :exact) :test #'equal))
                 (assumed (or (getf (cdr r1) :assume) (getf (cdr r2) :assume)))
                 (lemma (or (getf (cdr r1) :lemma) (getf (cdr r2) :lemma))))
             (append (list :proved) (and assumed (list :assume assumed)) (and exact (list :exact exact))
                     (and lemma (list :lemma lemma)))))))

(defun proof-trusts (status)
  "what the proof of STATUS, (:proved ...), trusts, a text each: a relaxed rounding (:assume), its exact cases
   (:exact); nil when it trusts nothing or proves nothing. A :lemma is proved, so it is none"
  (and (eq (car status) :proved)
       (append (and (getf (cdr status) :assume) (list (format nil "~(~A~)" (getf (cdr status) :assume))))
               (getf (cdr status) :exact))))

(defparameter *trust-note* "warning: proved given " "what the text of a trust note starts with")

(defun trust-note (name trusts)
  "((NAME text)), the note that NAME's plans are proved given TRUSTS (PROOF-TRUSTS); nil when they trust nothing"
  (and trusts (list (list name (format nil "~A~{~A~^; ~}" *trust-note* trusts)))))

(defun checked-plans (checked partial)
  "(plans . refusals) of one instruction from CHECKED, (name plans-kept reasons-dropped unsampled-p trusts), and
   PARTIAL, the reason why some of its cases have no plan, or nil"
  (destructuring-bind (name kept why unsampled &optional trusts) checked
    (declare (ignore why))
    (cons (and kept (list (cons name kept)))
          (append (and partial (list (list name partial)))
                  (and kept unsampled (list (list name "warning: proved, 0 samples applied")))
                  (and kept (trust-note name trusts))))))

(defun plan-set-holds (set entry checked)
  "(name . (plans . refusals)) of ENTRY, a plan set's (name plan ...), where CHECKED (CHECKED-PLANS') kept each of its
   plans, else nil. The cases without a plan are SET's word; what the proof says is this build's"
  (and (consp checked) (eq (first checked) (first entry)) (second checked) (null (third checked))
       (cons (first entry)
             (checked-plans checked (second (find-if (lambda (x) (and (eq (first x) (first entry)) (not (eql 0 (search "warning: " (second x))))))
                                                     (cdr set)))))))

(defun note-trusts (note)
  "the trusts that NOTE, (name text), names; nil for another note or a refusal"
  (when (eql 0 (search *trust-note* (second note)))
    (loop with text = (second note)
          for from = (length *trust-note*) then (+ to 2)
          for to = (search "; " text :start2 from)
          collect (subseq text from to)
          while to)))

(defun trust-summary (notes)
  "how many instructions of NOTES (a pair's refusals) have plans proved given a trust, then how many each trust
   has, the most first; nil when none has"
  (let ((n 0) (each nil))
    (dolist (note notes)
      (let ((trusts (note-trusts note)))
        (when trusts (incf n))
        (dolist (x trusts)
          (let ((e (assoc x each :test #'string=))) (if e (incf (cdr e)) (push (cons x 1) each))))))
    (and each
         (format nil "~D proved given a case that is sampled, not proved:~{ ~A~^,~}" n
                 (mapcar (lambda (e) (format nil "~A (~D)" (car e) (cdr e)))
                         (stable-sort (nreverse each) #'> :key #'cdr))))))

(defun say-trusts (pair plans notes)
  "on stderr, how many of PLANS, the auto pair PAIR's, are proved given a trust that NOTES name (TRUST-SUMMARY)"
  (let ((given (trust-summary notes)))
    #-ctil (declare (ignorable pair plans given))
    #+ctil (when given (%say (format nil "isel: ~A: ~D instructions with a proved plan, ~A" pair (length plans) given)))
    given))

(defun plan-verdict (name plans notes)
  "one text for NAME of a pair's PLANS and NOTES (its refusals): \"proved\", \"proved given CASE\", with each other
   note after it, or \"none, REASON\""
  (let* ((mine (remove-if-not (lambda (x) (eq (first x) name)) notes))
         (given (find-if #'note-trusts mine)))
    (format nil "~:[none~;proved~]~@[ given ~{~A~^; ~}~]~{, ~A~}" (cdr (assoc name plans)) (and given (note-trusts given))
            (mapcar #'second (remove given mine)))))
