;;;; dagchain.lisp - a chain of bindings read as a DAG: canon, symexec and the static fold share it.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; CHN (added to tests/core/nisa.lisp's test ISA at opcode 1111, which it leaves free) binds 24 values,
;;;; each the sum of the one before with itself, and tests the last: a series as the VU's EFU describes
;;;; its functions (src/isa/vu/micro.lisp). As a tree its value has about 2^24 nodes; each step below
;;;; keeps it a DAG of about 24:
;;;;  - core LET-INLINE shares each bound value where it is read;
;;;;  - SYMEXEC takes the test on it to a guard (FOLD-TEST substitutes the assumptions with
;;;;    core SUBLIS-SHARED);
;;;;  - STATIC-FOLD walks each form once.
;;;; Before, each of these copied the tree and filled the cons container.

(in-package :core)

(defmacro def-chn ()
  (let ((names (loop for i from 1 to 24 collect (intern (format nil "A~D" i)))))
    `(definsn nrm chn "1111 rd:3 ra:3 ..0110"
       (let* ((,(first names) (wrap 32 (+ (reg gpr ra) (reg gpr ra))))
              ,@(loop for (p n) on names while n collect `(,n (wrap 32 (+ ,p ,p)))))
         (if (= ,(car (last names)) 0) (set-reg gpr rd 1) (set-reg gpr rd ,(car (last names))))))))

(def-chn)

;; CHS: each value read twice, each read written apart, a sum with its constant first (+ 1 a): SIMP writes each
;; anew, constant last, and its shallow hash-consing (core's MAKE-HCONS, #2959) gives the two reads one form
(defmacro def-chs ()
  (let ((names (loop for i from 1 to 24 collect (intern (format nil "B~D" i)))))
    `(definsn nrm chs "1111 rd:3 ra:3 ..0111"
       (let* ((,(first names) (wrap 32 (+ 1 (reg gpr ra))))
              ,@(loop for (p n) on names while n collect `(,n (wrap 32 (logand (+ 1 ,p) (logior 3 (+ 1 ,p)))))))
         (if (= ,(car (last names)) 0) (set-reg gpr rd 1) (set-reg gpr rd ,(car (last names))))))))

(def-chs)

(in-package :isel)

(defun chn-dag-size (x)
  (let ((h (make-hash-table :test 'eq)))
    (labels ((w (y) (when (and (consp y) (not (gethash y h))) (setf (gethash y h) t) (w (car y)) (w (cdr y)))))
      (w x))
    (hash-table-count h)))

(dolist (name '(core::chn core::chs))
(let* ((insn (find-insn 'core::nrm name))
       (*field-widths* (guest-field-widths 'core::nrm insn))
       (*pure-fns* (guest-readers 'core::nrm))
       (*static-test-p* #'static-p)
       ;; the memos a search binds (SEARCH-INSN)
       (*static-memo* (make-hash-table :test 'eq)) (*uwidth-memo* (make-hash-table :test 'eq))
       (*const-range-memo* (make-hash-table :test 'equal)) (*simp-memo* (list nil))
       (*simp-lane-leaves* (list nil)) (*mentions-memo* (make-hash-table :test 'eq))
       (canon (insn-canon insn)))
  (format t "~(~A~): let-inline ~:[over~;at most~] 400 conses~%" name (<= (chn-dag-size (let-inline canon)) 400))
  (let* ((*assume* (guest-assumptions insn))
         (*static-guards* nil)
         (writes (symexec canon)))
    (format t "  symexec: writes ~S, ~:[over~;at most~] 400 conses~%" (mapcar #'car writes) (<= (chn-dag-size writes) 400))
    (format t "  static-fold: ~:[over~;at most~] 400 conses~%"
            (<= (chn-dag-size (static-fold (cdr (first writes)))) 400)))))

;; DAG-COVER (core's dag.lisp, #2949): the chain of CHS's values, each read twice, covered by a cover that
;; reads its expression as a tree (TOY-COVER: a leaf, or a host op of the operator over its operands' plans).
;; Its shared forms are temporaries: the cover is called once for each, and the plan as SSA (WRITES-SSA) has
;; one host op for each form of the DAG, none twice.
(let* ((calls 0)
       (x (let ((v '(:reg ra))) (dotimes (i 24 v) (setq v (list 'logand v (list 'logior 3 v))))))
       (toy-cover (lambda (e k)
                    (incf calls)
                    (labels ((cv (y) (if (or (atom y) (keywordp (car y)))
                                         (list :leaf y)
                                         (list* :op (car y) k (mapcar (lambda (z) (declare (ignore z)) k) (cdr y))
                                                (mapcar #'cv (cdr y))))))
                      (values 1 (cv e))))))
  (multiple-value-bind (c plan how)
      (dag-cover x :i64 toy-cover (lambda (y) (not (keywordp (car y))))
                 (lambda (y k) (declare (ignore y)) (list :call-result (list '%dag k) 64)))
    (let ((ssa (plan-ssa plan)))
      (format t "dag-cover: tree ~:[at most~;over~] 50000 forms, ~:[no plan~;a plan~] (~S), ~D covers, ~D host ops~%"
              (> (dag-tree-size x 50001) 50000) c how calls (count-if (lambda (i) (member (second i) '(logand logior))) ssa)))))

;; DAG-PLAN-FILL keeps a plan the cover gave as a DAG one: a chain of 24 host ops, each reading the one
;; before twice (2^24 nodes as a tree), filled at its leaves, stays some 100 conses.
(let ((p '(:leaf (:reg ra))))
  (dotimes (i 24) (setq p (list :op 'logand :i64 '(:i64 :i64) p p)))
  (format t "dag-plan-fill: a shared plan ~:[unfolds~;stays shared~]~%"
          (<= (chn-dag-size (dag-plan-fill p :i64 (lambda (x k) (declare (ignore x k)) nil))) 400)))

;; DAG-REPLACE writes a form anew wherever a chain of 24 values holds it, each read twice, and leaves the chain a DAG;
;; FN is asked once for each form up to the one it takes.
(let ((x '(mark (:reg ra))) (asked 0))
  (dotimes (i 24) (setq x (list 'logand (list 'logior 3 x) x)))
  (multiple-value-bind (new more) (dag-replace (lambda (y) (incf asked) (and (eq (car y) 'mark) (list '(taken) 'more))) x)
    (format t "dag-replace: ~:[over~;at most~] 400 conses, ~:[the form is left~;the form is gone~], more ~S, ~D forms asked~%"
            (<= (chn-dag-size new) 400) (not (dag-mentions-p new (let ((h (make-hash-table :test 'equal))) (setf (gethash '(mark (:reg ra)) h) t) h)))
            more asked)
    (format t "  a form not there: ~S~%" (dag-replace (lambda (y) (and (eq (car y) 'none) (list '(taken)))) new))))

;; COND-AS-IF: a clause that is its test alone gives what the test gives, as COND does.
(format t "cond-as-if: ~S, a clause of its test alone ~S~%" (cond-as-if '(cond ((= a 1) 2) (t 3)))
        (cond-as-if '(cond ((= a 1)) (t (= b 2)))))
