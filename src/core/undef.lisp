;;;; undef.lisp - undefined values, and what a model chooses where the architecture leaves it.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; docs/norm.md, topic 6. Two different things:
;;;;
;;;;   (undefined w)          the architecture leaves this W-bit value undefined
;;;;                          (any value is right); the reference gives 0
;;;;   (undefined-behavior)   nothing is guaranteed, not even a value; the
;;;;                          reference gives 0
;;;;   (model-choice x "src") implementation-defined (or undefined) and this
;;;;                          model gives X, as SRC (a citation) says: a real value
;;;;   (unsourced "why")      WE do not know what the instruction does here: no source
;;;;                          says it (WHY: what the source gives, "[KEY]: name and
;;;;                          encoding only"). A whole body, or the part of one that
;;;;                          no source covers: (if (= m 1) (unsourced "...") BODY)
;;;;
;;;; isel: a guest's (undefined w) may be covered by any host value, a host's
;;;; never covers a defined guest value, (undefined-behavior) never matches,
;;;; and (model-choice x) is x. The prover reads (undefined w) as a free input.
;;;; (unsourced why) is an effect no plan has: a guest's instruction is refused with
;;;; WHY in the cases that reach it, and a host's makes no tile there.
;;;; Its stop is a bound's trap: a compile with CTIL_UNCHECKED (a debugging aid) keeps the message alone.

(in-package :core)

(declaim (type (unsigned-byte 2) *undefined*))
(defvar *undefined* 0
  "Reference evaluation only: 1 once an undefined value was produced
   (UNDEFINED), 2 once behaviour was undefined (UNDEFINED-BEHAVIOR). Tests
   reset it.")

(defun undefined (w)
  "any (unsigned-byte W): the architecture leaves the value undefined; the
   reference gives 0"
  (declare (type (unsigned-byte 16) w) (ignorable w))
  (when (= *undefined* 0) (setq *undefined* 1))
  0)

(defun undefined-behavior ()
  "the architecture guarantees nothing, not even a value; the reference gives 0"
  (setq *undefined* 2)
  0)

(defmacro model-choice (x &optional source)
  "X: the value this model gives where the architecture leaves it to the
   implementation (SOURCE, a string, cites where that comes from)"
  (declare (ignore source))
  x)

(declaim (type (simple-array (unsigned-byte 8) (1)) *unsourced-end*) (type (unsigned-byte 32) *unsourced-at*))
(defvar *unsourced-end* (make-array 1 :element-type '(unsigned-byte 8) :initial-element 0))
(defvar *unsourced-at* 1 "an index past *UNSOURCED-END*: the lowered subset's one stop is a trap, here a bound's")

(defmacro unsourced (why &environment env)
  "no source says what the instruction does here (the header): run, it names the instruction and WHY (a
   constant string) and stops; it never gives a value"
  (unless (and (stringp why) (string/= why "")) (error "(unsourced ~S): a string that says what the source gives" why))
  `(progn (host-console-error 1)
          (host-write-string ,(format nil "~@[~(~A~) ~]~@[~(~A~): ~]unsourced: ~A" (second (macroexpand-1 '(%isa) env))
                                      (second (macroexpand-1 '(%insn) env)) why))
          (host-newline)
          (aref *unsourced-end* *unsourced-at*)))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(undef-form-p undef-transparent-op-p expr-undef-to-zero
            head-name flatten-args division-form-p))

  (defun head-name (x)
    (and (consp x) (symbolp (car x)) (symbol-name (car x))))

  (defun flatten-args (op args)
    "ARGS of an associative OP with each nested (OP ...) spliced in"
    (loop for a in args
          append (if (and (consp a) (eq (car a) op)) (flatten-args op (cdr a)) (list a))))

  (defun division-form-p (x)
    "does X divide (TRUNCATE, REM, FLOOR, MOD) by a divisor that is no constant? (A LET's bindings too)"
    (and (consp x) (not (eq (car x) 'quote))
         (or (and (member (car x) '(truncate rem floor mod)) (= (length x) 3) (not (integerp (third x))))
             (some #'division-form-p (if (symbolp (car x)) (cdr x) x)))))

  (defun undef-form-p (x)
    "is X an architectural (undefined ...) or (undefined-behavior) form?"
    (or (equal x '(undefined-behavior))
        (and (consp x) (symbolp (car x)) (string= (symbol-name (car x)) "UNDEFINED"))))

  (defun undef-transparent-op-p (op &optional name)
    "may an architectural (undefined w) inside a form headed by OP reach the
     form's result by bit placement or control choice alone (docs/norm.md, topic 6)?"
    (or (and name (or (string= name "UNDEFINED") (string= name "%PLAN-NODE")))
        (and (member op '(if cond case ecase when unless let let* progn the
                          wrap ldb dpb ash logior model-choice))
             t)))

  (defun expr-undef-to-zero (x)
    "materialize architectural (undefined w) forms in transparent bit-placement
     and control-choice positions of X to 0 (the reference value, docs/norm.md
     topic 6), leaving (undefined-behavior) and non-transparent positions intact"
    (cond
      ((atom x) x)
      ((and (symbolp (car x)) (string= (symbol-name (car x)) "UNDEFINED") (= (length x) 2)) 0)
      ((not (symbolp (car x))) x)
      (t
       (let ((op (car x)) (args (cdr x)))
         (cond
           ((and (eq op 'if) (<= 2 (length args) 3))
            `(if ,(first args) ,(expr-undef-to-zero (second args))
                 ,@(when (cddr args) (list (expr-undef-to-zero (third args))))))
           ((and (eq op 'wrap) (= (length args) 2))
            `(wrap ,(first args) ,(expr-undef-to-zero (second args))))
           ((and (eq op 'ldb) (= (length args) 2) (consp (first args))
                 (eq (caar args) 'byte) (eql (third (first args)) 0))
            `(ldb ,(first args) ,(expr-undef-to-zero (second args))))
           ((and (eq op 'dpb) (= (length args) 3) (consp (second args))
                 (eq (caadr args) 'byte)
                 (integerp (second (second args))) (integerp (third (second args))))
            `(dpb ,(expr-undef-to-zero (first args)) ,(second args)
                  ,(expr-undef-to-zero (third args))))
           ((and (eq op 'ash) (= (length args) 2) (integerp (second args)) (>= (second args) 0))
            `(ash ,(expr-undef-to-zero (first args)) ,(second args)))
           ((eq op 'logior) `(logior ,@(mapcar #'expr-undef-to-zero args)))
           ((and (member op '(let let*)) (consp (cdr args)))
            `(,op ,(first args) ,@(butlast (cdr args)) ,(expr-undef-to-zero (car (last args)))))
           ((and (eq op 'progn) (consp args))
            `(progn ,@(butlast args) ,(expr-undef-to-zero (car (last args)))))
           ((and (eq op 'the) (= (length args) 2))
            `(the ,(first args) ,(expr-undef-to-zero (second args))))
           ((and (eq op 'model-choice) (consp args))
            `(model-choice ,(expr-undef-to-zero (first args)) ,@(cdr args)))
           (t x)))))))
