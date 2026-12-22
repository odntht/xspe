;;;; rsxfp.lisp - the RSX host layer: the fragment program's instructions on one component as tiles, all from their DEFINSNs.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; As ir3.lisp is the Adreno's, with no table of forms: a tile is what a DEFFP (src/isa/rsx/fp.lisp) writes to one
;;;; component when each source is one component in every lane (a swizzle of one letter), which RSXGRV-COMPONENTS
;;;; (rsxgrv.lisp) takes apart for the guest's direction already. A source may be negated (FP-OPERAND-LANE).
;;;;
;;;; The chip has no bool: one is 1.0 or 0 in a component, what SLT and its kin write. So a form whose values are 1.0
;;;; and 0 alone is a :bool tile too, and a :bool operand is put in as 1.0 or 0. A form of bools and those two constants
;;;; is run on every value of its bools, which gives its truth table and proves it: the logic of bools is found among
;;;; the float operations. The choice between two values is a write under a condition (FP-MERGE, SHADE-COND-LANE).
;;;;
;;;; A tile's op says how it is written: (instruction component sources), each of the three sources the number of a
;;;; parameter, (:neg n), (:const bits), or nil where it is not read; (:select code) is the write where the condition
;;;; register's lane compares as CODE.
;;;; Its price is the instruction's reciprocal throughput in cost.lisp.

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(rsxfp-tiles rsxfp-tile-cost rsxfp-insn-word rsxfp-move))

  (defparameter *rsxfp-sources* '(s0 s1 s2))
  (defparameter *rsxfp-one* (f32-bits 1.0))

  (defun rsxfp-lane (name &rest choices)
    "the body of lane function NAME on X, its choices ((parameter . value) ...) made"
    (let ((e (rsxgrv-deflane name :u32)))
      (static-fold (sublis (cons (cons (first (second e)) 'x) choices) (fifth e)))))

  (defun rsxfp-negated (x)
    "the source X as FP-OPERAND-LANE reads it with its negation alone"
    (subst x 'x (rsxfp-lane 'isa.rsx::fp-operand-lane '(isa.rsx::prec . 0) '(isa.rsx::abs . 0) '(isa.rsx::neg . 1))))

  (defun rsxfp-forms (insn)
    "((component body sources) ...): the different values INSN writes to a component, source J the variable S<J>
     in every lane; SOURCES the variables read"
    (let ((out nil))
      (loop for c in (rsxgrv-components insn) for k from 0
            do (let ((body (sublis (loop for leaves in *rsxgrv-src-leaves* for s in *rsxfp-sources*
                                         append (mapcar (lambda (l) (cons l s)) leaves))
                                   c)))
                 (unless (member body out :key #'second :test #'equal)
                   (push (list k body (remove-if-not (lambda (s) (mentions-p body (list s))) *rsxfp-sources*)) out))))
      (nreverse out)))

  (defun rsxfp-bool-choice-p (body)
    "is BODY a choice of 1.0 and 0?"
    (cond ((integerp body) (or (= body 0) (= body *rsxfp-one*)))
          ((and (consp body) (eq (car body) 'if)) (and (rsxfp-bool-choice-p (third body)) (rsxfp-bool-choice-p (fourth body))))
          (t nil)))

  (defun rsxfp-as-bool (body)
    "BODY, a choice of 1.0 and 0, as the bool it stands for"
    (if (integerp body) (if (= body 0) 0 1) `(if ,(second body) ,(rsxfp-as-bool (third body)) ,(rsxfp-as-bool (fourth body)))))

  (defun rsxfp-tile (insn k used specs rkind params okinds body)
    "the tile of INSN's component K, SPECS what the sources USED are"
    (list :op (list (symbol-name (insn-name insn)) k
                    (mapcar (lambda (s) (let ((j (position s used))) (and j (nth j specs)))) *rsxfp-sources*))
          :rkind rkind :params params :okinds okinds :body (canon (let-inline (explicit-conditions body))) :lanes 1))

  (defun rsxfp-value-tiles (insn form)
    "the tiles of FORM on values: as it is, and with one source negated"
    (destructuring-bind (k body used) form
      (let ((kinds (mapcar (constantly :u32) used)))
        (loop for neg from -1 below (length used)
              for specs = (loop for nil in used for i from 0 collect (if (= i neg) (list :neg i) i))
              for b = (if (< neg 0) body (subst (rsxfp-negated (nth neg used)) (nth neg used) body))
              when used collect (rsxfp-tile insn k used specs :u32 used kinds b)
              when (and used (consp b) (rsxfp-bool-choice-p b))
                collect (rsxfp-tile insn k used specs :bool used kinds (rsxfp-as-bool b))))))

  (defun rsxfp-tuples (choices n)
    (if (= n 0) (list nil) (loop for c in choices append (mapcar (lambda (r) (cons c r)) (rsxfp-tuples choices (- n 1))))))

  (defun rsxfp-truth-body (params table)
    "the bool function of PARAMS whose value on the bits of N (parameter I bit I) is bit N of TABLE"
    (if (null params)
        (logand table 1)
        ;; the last parameter picks the half of the table
        (let* ((half (ash 1 (1- (length params)))) (rest (butlast params))
               (lo (rsxfp-truth-body rest (ldb (byte half 0) table))) (hi (rsxfp-truth-body rest (ash table (- half)))))
          (if (equal lo hi) lo `(if (= ,(car (last params)) 1) ,hi ,lo)))))

  (defun rsxfp-bool-tiles (insn form)
    "the tiles of FORM on bools: each source a bool, one negated, 0 or 1.0; those whose values are bools"
    (destructuring-bind (k body used) form
      (let ((fn (eval `(lambda ,used (declare (ignorable ,@used)) (wrap 32 ,body)))) (out nil))
        (dolist (kinds (rsxfp-tuples '(:p :n 0 1) (length used)) (nreverse out))
          (let ((n (count-if #'keywordp kinds)) (table 0) (i -1))
            (when (and (> n 0) (<= n 2)
                       (dotimes (bits (ash 1 n) t)
                         (let* ((j -1)
                                (v (apply fn (mapcar (lambda (kd)
                                                       (let ((x (if (integerp kd) (* kd *rsxfp-one*)
                                                                    (if (logbitp (incf j) bits) *rsxfp-one* 0))))
                                                         (if (eq kd :n) (fneg :f32 x) x)))
                                                     kinds))))
                           (cond ((= v *rsxfp-one*) (setq table (logior table (ash 1 bits))))
                                 ((/= v 0) (return nil))))))
              (let* ((params (subseq '(p q) 0 n)) (truth (rsxfp-truth-body params table)))
                ;; not one that leaves a bool unread
                (when (every (lambda (v) (mentions-p truth (list v))) params) (push (rsxfp-tile insn k used
                                  (mapcar (lambda (kd) (case kd (:p (incf i)) (:n (list :neg (incf i))) (t (list :const (* kd *rsxfp-one*)))))
                                          kinds)
                                  :bool params (mapcar (constantly :bool) params) truth)
                      out)))))))))

  (defun rsxfp-insn (name) (find-insn 'isa.rsx::rsx-fp (intern name :isa.rsx)))

  (defun rsxfp-insn-word (name)
    "the word of instruction NAME (a string) with no choice made: every condition holds (SHADE-COND-MASK's 7)"
    (isa-encode 'isa.rsx::rsx-fp (intern name :isa.rsx) :egt 1 :eeq 1 :elt 1 :cswy 1 :cswz 2 :csww 3))

  (defun rsxfp-tile-cost (op kind)
    "the clocks of tile OP; a choice is three instructions: the condition written, one value moved, the other over it"
    (declare (ignore kind))
    (let ((name (if (eq (first op) :select) (rsxfp-move) (first op))))
      (* (if (eq (first op) :select) 3 1) (rsxfp-insn-cost name))))

  (defun rsxfp-insn-cost (name) (cost-rtp (isa.rsx::rsx-fp-insn-cost (rsxfp-insn-word name))))

  (defvar *rsxfp-tiles* nil)

  (defun rsxfp-move ()
    "the instruction that writes its source as it is"
    (symbol-name (insn-name (or (find-if (lambda (i) (equal (rsxfp-forms i) '((0 s0 (s0))))) (isa-insn-list 'isa.rsx::rsx-fp))
                                (error "rsxfp: no instruction moves its source")))))

  (defun rsxfp-select-tile ()
    "(if C A B): A written over B under the condition that is C on the values of a bool, 1.0 and 0"
    (let ((code (or (loop for code from 1 to 6
                          for fn = (eval `(lambda (x) ,(rsxfp-lane 'shade-cond-lane (cons 'core::code code))))
                          when (and (= (funcall fn *rsxfp-one*) 1) (= (funcall fn 0) 0)) return code)
                    (error "rsxfp: no condition tells 1.0 from 0"))))
      (list :op (list :select code) :rkind :u32 :params '(p s0 s1) :okinds '(:bool :u32 :u32)
            :body '(if (= p 1) s0 s1) :lanes 1)))

  (defun rsxfp-tiles ()
    (or *rsxfp-tiles*
        (let ((out (list (rsxfp-select-tile))) (seen nil))
          ;; of tiles of one meaning the cheapest, the first of equal price
          (dolist (insn (isa-insn-list 'isa.rsx::rsx-fp))
            (dolist (form (rsxfp-forms insn))
              (dolist (tl (append (rsxfp-value-tiles insn form) (rsxfp-bool-tiles insn form)))
                (let* ((key (list (getf tl :rkind) (getf tl :okinds) (getf tl :body)))
                       (e (assoc key seen :test #'equal)) (c (rsxfp-tile-cost (getf tl :op) nil)))
                  (cond ((null e) (push (list key c tl) seen))
                        ((< c (second e)) (setf (second e) c (third e) tl)))))))
          (setq *rsxfp-tiles* (append out (mapcar #'third (reverse seen)))))))

  (defun rsxfp-leaf-p (expr kind leaves)
    "a lane is one of the values or a constant, which an instruction carries behind it"
    (and (member kind '(:u32 :bool)) (or (member expr leaves) (integerp expr))))

  (define-isel-host :rsx-fp
    :tiles rsxfp-tiles :leaf-p rsxfp-leaf-p :cost rsxfp-tile-cost :partial t :floats t
    :operand (lambda (kind x) (if (eq kind :u32) `(wrap 32 ,x) x))))
