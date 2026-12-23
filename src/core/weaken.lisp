;;;; weaken.lisp - what an HLE build may take less than exactly: each thing with a name, and one place that asks for the mode.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A weakening stands beside what it weakens (an ISA's register, a lock, a float's rule):
;;;;
;;;;   (defweakening vu-status
;;;;     :what (:field vu status)          what a build may leave out or change, by its kind:
;;;;                                         :field  a write of a register or of its fields is left out
;;;;                                         :lock   a path runs without a lock
;;;;                                         :value  a result may be another one, within a rule
;;;;     :when :unless-read-by-program     the condition it holds under, a word of *WEAKENING-CONDITIONS*
;;;;     :checked-by :rec-vu1              who checks the condition, for each program or each use
;;;;     :switch nil                       a switch of the build it hangs on beside the mode (:weak-locks), or none
;;;;     :page "The VU's status flags")    its section in docs/relaxations.md: assumed, where, buys, if broken
;;;;
;;;; (weakened-p NAME), a constant of the build, says whether the name counts: in an hle build alone, and with its switch
;;;; on. In mle and lle it is nil, so code under it is in no such kit and no plan there leaves the exact way. Nothing else
;;;; asks for the mode. (weakenings-taken) names those that this build really takes, for a run's first lines: a lock's
;;;; where it counts, another's once something says so (NOTE-WEAKENING: a plan of the kit that has it in its record).
;;;; A name nobody declared is an error. A condition that nobody checks is said openly: :ALWAYS, with no :CHECKED-BY.
;;;; tools/ci/check-weakenings.py holds the names and the page together, both ways.

(in-package :core)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(defweakening weakened-p find-weakening weakenings note-weakening weakenings-taken))

  (defparameter *weakening-kinds* '(:field :lock :value) "what a weakening's :WHAT may begin with")
  (defparameter *weakening-conditions*
    '((:unless-read-by-program . "no instruction of the guest's program that is loaded reads it")
      (:uncontended . "nobody else holds or waits for it")
      (:always . "no build checks it"))
    "the conditions a weakening may hold under, and what each means")

  (defvar *weakenings* nil "((name :what w :when c :checked-by k :switch s :page title) ...), by name")
  (defvar *weakenings-noted* nil "the names something of this build said it takes (NOTE-WEAKENING)")

  (defun weakenings () "every weakening declared, by name" *weakenings*)

  (defun find-weakening (name)
    "the properties of the weakening NAME (a symbol of any package), or an error that names those there are"
    (cdr (or (assoc name *weakenings* :test #'same-name-p)
             (error "no weakening ~S is declared (DEFWEAKENING): there ~:[are~;is~] ~{~(~A~)~^, ~}" name
                    (= (length *weakenings*) 1) (or (mapcar #'car *weakenings*) '(none))))))

  (defun weakening-problem (name what when checked-by page &optional switch)
    "why this is no declaration of a weakening NAME, a text, or nil"
    (cond ((assoc name *weakenings* :test #'same-name-p) "declared twice")
          ((not (and (consp what) (member (first what) *weakening-kinds*) (rest what)))
           (format nil ":what ~S is not (KIND what...), KIND one of ~{~S~^, ~}" what *weakening-kinds*))
          ((not (assoc when *weakening-conditions*))
           (format nil ":when ~S is none of ~{~S~^, ~}" when (mapcar #'car *weakening-conditions*)))
          ((and (eq when :always) checked-by)
           (format nil ":checked-by ~S, but :when :always says that nobody checks" checked-by))
          ((not (or (eq when :always) checked-by)) (format nil "no :checked-by for the condition ~S" when))
          ((not (or (null switch) (keywordp switch))) (format nil ":switch ~S is no switch of the build" switch))
          ((not (and (stringp page) (plusp (length page)))) (format nil ":page ~S names no section of docs/relaxations.md" page))))

  (defun register-weakening (name what when checked-by page switch)
    (let ((problem (weakening-problem name what when checked-by page switch)))
      (when problem (error "DEFWEAKENING ~(~A~): ~A" name problem)))
    (setq *weakenings*
          (sort (cons (list name :what what :when when :checked-by checked-by :switch switch :page page) (copy-list *weakenings*))
                #'string< :key (lambda (w) (symbol-name (car w)))))
    name)

  (defun weakening-counts-p (name)
    "does the weakening NAME count in this build? The one place that asks for the mode"
    (let ((switch (getf (find-weakening name) :switch)))
      (and (eq (getf (find-model 'build nil) :mode) :hle)
           (or (null switch) (member switch (build-features)))
           t)))

  (defun note-weakening (name)
    "something of this build takes the weakening NAME, which has to count in it"
    (unless (weakening-counts-p name) (error "the weakening ~(~A~) is taken in a build where it does not count" name))
    (pushnew (car (assoc name *weakenings* :test #'same-name-p)) *weakenings-noted*)
    name)

  (defun weakening-label (name)
    "NAME as a run's first lines say it: marked where it holds always, with no condition to fall back on"
    (format nil "~(~A~)~:[~; (always)~]" name (eq (getf (find-weakening name) :when) :always)))

  (defun weakenings-taken ()
    "the names of the weakenings that this build takes, in their order"
    (loop for (name . w) in *weakenings*
          when (and (weakening-counts-p name) (or (eq (first (getf w :what)) :lock) (member name *weakenings-noted*)))
            collect name)))

(defmacro defweakening (name &key what when checked-by switch page)
  "declare that an hle build may weaken WHAT under the condition WHEN (this file's header)"
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (register-weakening ',name ',what ',when ',checked-by ',page ',switch)))

(defmacro weakened-p (name)
  "t where the weakening NAME counts in this build, else nil: a constant"
  (weakening-counts-p name))
