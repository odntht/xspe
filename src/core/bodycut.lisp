;;;; bodycut.lisp - an instruction's body cut at its memory reads: values, reads and writes as steps in their order.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A pixel's rule reads its memories where its manual says so: (reg clut (logand (ash (reg vram a) (- s)) 15)). What
;;;; computes the arithmetic of such a body (bodysteps.lisp, then a host's search) knows no memory, and a host reads each
;;;; memory in a way of its own: a buffer, a texture, a table of constants, its own target. So the body is cut into
;;;; steps, each arithmetic alone or one access:
;;;;
;;;;   (:value v form)              V is FORM, of the operands and the V of steps before
;;;;   (:read v memory place when)  V is the memory's word at PLACE, a V, an operand or a number; the body reads it only
;;;;                                where the test WHEN, a form, holds (nil: always), and V counts only there
;;;;   (:write register v)          the register's new value; REGISTER (file . number), number nil for a file of one
;;;;   (:store memory place v when) the memory's word at PLACE is V where WHEN, a V, is not 0 (nil: always)
;;;;
;;;; A state's files are DEFREGS's. A file read at a computed place is a memory; one register, or one at a constant
;;;; number, is an operand. A second name is a view (:alias) of the first: a register's is the first, a memory's steps
;;;; keep the name that the body uses, and the order is that of the storage behind it.
;;;;
;;;; Refused, with the reason in *BODY-CUT-WHY*, because a wrong pixel would be all that shows it:
;;;;   - a memory read after a write of the same storage in one body: whether the two places are one is not known here.
;;;;     Bodies take all their values before they write;
;;;;   - two files of one :slot: what one name writes, the other would not see. The second is to be a view;
;;;;   - a view of a part of a word, or of two: a write by it would change the other name's word in part;
;;;;   - a register by a number that its file does not have, also under a test that never holds: an operand is read always;
;;;;   - a form that is no value and no write.

(in-package :core)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(body-cut body-storage *body-cut-why*))

  (defvar *body-cut-why* nil "why the last body was not cut")

  (defun body-cut-refuse (&rest why) (setq *body-cut-why* why) (throw 'body-cut nil))

  (defun body-storage (key file)
    "the name of the file whose storage FILE of KEY is, itself or what it is a view of, all of its bits"
    (let ((f (regs-file key file)))
      (cond ((rf-alias f)
             (let ((base (regs-file key (first (rf-alias f)))))
               (unless (and (eql (second (rf-alias f)) 0) (= (rf-width f) (rf-width base)))
                 (body-cut-refuse "a view of a part of a word" (rf-name f) (rf-name base)))
               (body-storage key (rf-name base))))
            ((rf-join f) (body-cut-refuse "a view of two files" (rf-name f)))
            (t (dolist (g (find-regs key) (rf-name f))
                 (when (and (not (eq f g)) (same-name-p (rf-slot f) (rf-slot g)))
                   (body-cut-refuse "two files of one :slot, the second should be a view (:alias)" (rf-name f) (rf-name g))))))))

  (defparameter *body-cut-kept* '(let let* progn when unless if cond case and or not reg set-reg wrap sext satu sats)
    "the operators read as they stand, here or by bodysteps.lisp; another macro is written out")

  (defun body-cut (forms key)
    "-> the steps of the body FORMS of an instruction whose state is KEY's, and its operands (((file . number) . v) ...);
     nil when it is refused (*BODY-CUT-WHY*)"
    (setq *body-cut-why* nil)
    (let ((steps nil) (operands nil) (now nil) (stored nil) (guard nil) (n 0))
      (labels
          ((name (prefix) (intern (format nil "%~A~D" prefix (incf n)) :core))
           (register (file number)
             "the register's value where the body stands: what it wrote, or an operand"
             (unless (or (null number) (< -1 number (or (rf-count (regs-file key file)) 1))) (body-cut-refuse "a number that the file does not have" file number))
             (let ((k (cons file number)))
               (or (cdr (assoc k now :test #'equal)) (cdr (assoc k operands :test #'equal))
                   (let ((v (name (symbol-name file)))) (setq operands (append operands (list (cons k v)))) v))))
           (file (x) (let ((f (regs-file key (second x)))) (unless f (body-cut-refuse "no such file" x)) (rf-name f)))
           (step-of (form prefix)
             "FORM as a V: a step of its own when it is more than a name or a number"
             (cond ((atom form) form)
                   (t (let ((old (find-if (lambda (s) (and (eq (car s) :value) (equal (third s) form))) steps)))
                        (if old (second old)
                            (let ((v (name prefix))) (push (list :value v form) steps) v))))))
           (only (forms x)
             "the one form of FORMS, declarations aside: what a value's other forms do would be lost"
             (let ((l (remove-if (lambda (f) (and (consp f) (eq (car f) 'declare))) forms)))
               (unless (= (length l) 1) (body-cut-refuse "a value of more than one form" x))
               (first l)))
           (under (test x env)
             "the form of X, which is worth something only where TEST holds"
             (let ((outer guard))
               (setq guard (both guard test))
               (prog1 (value x env) (setq guard outer))))
           (value (x env)
             "the form of X without its registers and reads: names of operands and steps"
             (cond ((symbolp x) (let ((e (assoc x env))) (cond (e (cdr e)) ((or (keywordp x) (not (constantp x))) x) (t (symbol-value x)))))
                   ((atom x) x)
                   ((eq (car x) 'quote) x)
                   ((eq (car x) 'reg)
                    (let ((place (and (cddr x) (value (third x) env))))
                      (if (or (null (cddr x)) (integerp place)) (register (body-storage key (file x)) place) (fetch (file x) place))))
                   ((member (car x) '(let let*))
                    (let ((inner env))
                      (dolist (b (second x))
                        (push (cons (first b) (value (second b) (if (eq (car x) 'let*) inner env))) inner))
                      (value (only (cddr x) x) inner)))
                   ((and (macro-function (car x)) (not (member (car x) *body-cut-kept*))) (value (macroexpand-1 x) env))
                   ((eq (car x) 'if)
                    (let ((c (value (second x) env)))
                      (list 'if c (under c (third x) env) (under `(not ,c) (fourth x) env))))
                   ((member (car x) '(when unless))
                    (let ((c (value (if (eq (car x) 'when) (second x) `(not ,(second x))) env)))
                      (list 'if c (under c (only (cddr x) x) env) 0)))
                   ((eq (car x) 'cond)
                    (dolist (c (cdr x)) (when (cddr c) (only (cdr c) x)))
                    (value (cond-as-if x) env))
                   ;; a CASE's keys are no values
                   ((eq (car x) 'case)
                    (list* 'case (value (second x) env) (mapcar (lambda (c) (list (first c) (value (only (cdr c) x) env))) (cddr x))))
                   (t (cons (car x) (mapcar (lambda (y) (value y env)) (cdr x))))))
           (fetch (memory place)
             (when (member (body-storage key memory) stored)
               (body-cut-refuse "a read after a write of the same memory" memory place))
             (let* ((p (step-of place "AT"))
                    (old (find-if (lambda (s) (and (eq (car s) :read) (eq (third s) memory) (eql (fourth s) p)
                                                   (or (null (fifth s)) (equal (fifth s) guard))))
                                  steps)))
               (if old (second old)
                   (let ((v (name (symbol-name memory)))) (push (list :read v memory p guard) steps) v))))
           (test-p (x) (and (consp x) (member (car x) '(= /= < <= > >= and or not logbitp logtest))))
           (both (c d) (if c `(and ,c ,d) d))
           (run (x env c)
             "the form X for its writes, where the test C holds (nil: always)"
             (cond ((atom x) nil)
                   ((eq (car x) 'progn) (dolist (y (cdr x)) (run y env c)))
                   ((member (car x) '(let let*))
                    (let ((inner env))
                      (dolist (b (second x))
                        ;; a test is no value of 32 bits: it stands where it is read
                        (let ((v (value (second b) (if (eq (car x) 'let*) inner env))))
                          (push (cons (first b) (if (test-p v) v (step-of v (symbol-name (first b))))) inner)))
                      (dolist (y (cddr x)) (unless (and (consp y) (eq (car y) 'declare)) (run y inner c)))))
                   ((eq (car x) 'when) (let ((d (both c (value (second x) env)))) (dolist (y (cddr x)) (run y env d))))
                   ((eq (car x) 'unless) (let ((d (both c `(not ,(value (second x) env))))) (dolist (y (cddr x)) (run y env d))))
                   ((eq (car x) 'if)
                    (let ((d (value (second x) env)))
                      (run (third x) env (both c d)) (run (fourth x) env (both c `(not ,d)))))
                   ((eq (car x) 'set-reg)
                    (let* ((file (file x)) (s (body-storage key file)) (place (and (cdddr x) (value (third x) env))) (v (value (car (last x)) env)))
                      (if (or (null (cdddr x)) (integerp place))
                          ;; under a test the register keeps what it had
                          (let ((v (step-of (if c `(if ,c ,v ,(register s place)) v) (symbol-name file))))
                            (push (cons (cons s place) v) now)
                            (push (list :write (cons s place) v) steps))
                          (progn
                            (push (list :store file (step-of place "AT") (step-of v "WORD") (and c (step-of `(if ,c 1 0) "WHEN"))) steps)
                            (push s stored)))))
                   ((and (macro-function (car x)) (not (member (car x) *body-cut-kept*))) (run (macroexpand-1 x) env c))
                   (t (body-cut-refuse "neither a value nor a write" x)))))
        (catch 'body-cut
          (dolist (x forms) (run x nil nil))
          (values (nreverse steps) operands))))))
