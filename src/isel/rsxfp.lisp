;;;; rsxfp.lisp - the RSX host layer: its two programs' instructions on one component as tiles, all from their DEFINSNs.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; As ir3.lisp is the Adreno's, with no table of forms: a tile is what a DEFFP or a DEFVP (src/isa/rsx/fp.lisp, vp.lisp)
;;;; writes to one component when each source is one component in every lane (a swizzle of one letter), which
;;;; RSXGRV-COMPONENTS (rsxgrv.lisp) takes apart for the guest's direction already. A source may be negated, as the
;;;; program's operands are. *RSXFP-PROGRAMS* says where a program's instructions, operands and prices are; the vertex
;;;; program's come from both slots of its word, each tile one of them.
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

  (defparameter *rsxfp-programs*
    ;; no choice made in a word: every condition holds (SHADE-COND-MASK's 7), each component its own
    '((:rsx-fp :isas (isa.rsx::rsx-fp) :operand isa.rsx::fp-operand-lane :cost isa.rsx::rsx-fp-insn-cost
       :word (:egt 1 :eeq 1 :elt 1 :cswy 1 :cswz 2 :csww 3))
      (:rsx-vp :isas (isa.rsx::rsx-vpv isa.rsx::rsx-vps) :operand isa.rsx::vp-operand-value :cost isa.rsx::rsx-vp-insn-cost
       :word (:ccnd 7 :cswy 1 :cswz 2 :csww 3)))
    "(program :isas its instructions' ISAs :operand the lane that reads a source :cost an instruction word's price
     :word the fields of a word with no choice made)")
  (defun rsxfp-of (prog key) (getf (rest (or (assoc prog *rsxfp-programs*) (error "rsxfp: no program ~S" prog))) key))

  (defparameter *rsxfp-sources* '(s0 s1 s2))
  (defparameter *rsxfp-one* (f32-bits 1.0))

  (defun rsxfp-lane (name &rest choices)
    "the body of lane function NAME (*RSXGRV-LANES*) on X, the choices given ((parameter . value) ...) made, others 0"
    (let ((e (assoc name *rsxgrv-lanes*)))
      (static-fold (sublis (cons (cons (first (second e)) 'x)
                                 (mapcar (lambda (c) (cons c (or (cdr (assoc c choices :test #'string=)) 0))) (rest (second e))))
                           (fifth e)))))

  (defun rsxfp-negated (prog x)
    "the source X as PROG's operands read it with their negation alone"
    (subst x 'x (rsxfp-lane (rsxfp-of prog :operand) '(neg . 1))))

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

  (defun rsxfp-value-tiles (prog insn form)
    "the tiles of FORM on values: as it is, and with one source negated"
    (destructuring-bind (k body used) form
      (let ((kinds (mapcar (constantly :u32) used)))
        (loop for neg from -1 below (length used)
              for specs = (loop for nil in used for i from 0 collect (if (= i neg) (list :neg i) i))
              for b = (if (< neg 0) body (subst (rsxfp-negated prog (nth neg used)) (nth neg used) body))
              when used collect (rsxfp-tile insn k used specs :u32 used kinds b)
              when (and used (consp b) (rsxfp-bool-choice-p b))
                collect (rsxfp-tile insn k used specs :bool used kinds (rsxfp-as-bool b))))))

  (defun rsxfp-bool-tiles (insn form)
    "the tiles of FORM on bools: each source a bool, one negated, 0 or 1.0; those whose values are bools"
    (destructuring-bind (k body used) form
      (let ((fn (eval `(lambda ,used (declare (ignorable ,@used)) (wrap 32 ,body)))) (out nil))
        (dolist (kinds (tuples-of '(:p :n 0 1) (length used)) (nreverse out))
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
              (let* ((params (subseq '(p q) 0 n)) (truth (truth-table-form params table)))
                ;; not one that leaves a bool unread
                (when (every (lambda (v) (mentions-p truth (list v))) params) (push (rsxfp-tile insn k used
                                  (mapcar (lambda (kd) (case kd (:p (incf i)) (:n (list :neg (incf i))) (t (list :const (* kd *rsxfp-one*)))))
                                          kinds)
                                  :bool params (mapcar (constantly :bool) params) truth)
                      out)))))))))

  (defun rsxfp-insn-word (prog name)
    "the word of PROG's instruction NAME (a string) with no choice made"
    (let* ((sym (intern name :isa.rsx))
           (isa (or (find-if (lambda (isa) (find sym (isa-insn-list isa) :key #'insn-name)) (rsxfp-of prog :isas))
                    (error "rsxfp: ~S has no instruction ~A" prog name))))
      (apply #'isa-encode isa sym (rsxfp-of prog :word))))

  (defun rsxfp-tile-cost (prog op)
    "the clocks of PROG's tile OP; a choice is three instructions: the condition written, one value moved, the other over it"
    (let ((name (if (eq (first op) :select) (rsxfp-move prog) (first op))))
      (* (if (eq (first op) :select) 3 1) (cost-rtp (funcall (rsxfp-of prog :cost) (rsxfp-insn-word prog name))))))

  (defvar *rsxfp-tiles* nil "((program . tiles) ...), those asked for")

  (defun rsxfp-insns (prog) (mapcan (lambda (isa) (copy-list (isa-insn-list isa))) (rsxfp-of prog :isas)))

  (defun rsxfp-move (prog)
    "PROG's instruction that writes its source as it is"
    (symbol-name (insn-name (or (find-if (lambda (i) (equal (rsxfp-forms i) '((0 s0 (s0))))) (rsxfp-insns prog))
                                (error "rsxfp: no instruction of ~S moves its source" prog)))))

  (defun rsxfp-select-tile ()
    "(if C A B): A written over B under the condition that is C on the values of a bool, 1.0 and 0"
    (let ((code (or (loop for code from 1 to 6
                          for fn = (eval `(lambda (x) ,(rsxfp-lane 'shade-cond-lane (cons 'core::code code))))
                          when (and (= (funcall fn *rsxfp-one*) 1) (= (funcall fn 0) 0)) return code)
                    (error "rsxfp: no condition tells 1.0 from 0"))))
      (list :op (list :select code) :rkind :u32 :params '(p s0 s1) :okinds '(:bool :u32 :u32)
            :body '(if (= p 1) s0 s1) :lanes 1)))

  (defun rsxfp-tiles (prog)
    (or (cdr (assoc prog *rsxfp-tiles*))
        (let ((seen nil))
          ;; of tiles of one meaning the cheapest; of equal price one that gives its value in every component, so that
          ;; it may be written to any; then the first
          (dolist (insn (stable-sort (rsxfp-insns prog) #'< :key (lambda (i) (min 2 (length (rsxfp-forms i))))))
            (dolist (form (rsxfp-forms insn))
              (dolist (tl (append (rsxfp-value-tiles prog insn form) (rsxfp-bool-tiles insn form)))
                (let* ((key (list (getf tl :rkind) (getf tl :okinds) (getf tl :body)))
                       (e (assoc key seen :test #'equal)) (c (rsxfp-tile-cost prog (getf tl :op))))
                  (cond ((null e) (push (list key c tl) seen))
                        ((< c (second e)) (setf (second e) c (third e) tl)))))))
          (let ((tiles (cons (rsxfp-select-tile) (mapcar #'third (reverse seen)))))
            (push (cons prog tiles) *rsxfp-tiles*)
            tiles))))

  (defmacro define-rsxfp-host (prog)
    "the host table PROG, its tiles and their price functions of its own (a table names functions)"
    (let ((tiles (intern (format nil "~A-TILES" prog) :isel)) (cost (intern (format nil "~A-TILE-COST" prog) :isel)))
      `(progn (defun ,tiles () (rsxfp-tiles ,prog))
              (defun ,cost (op kind) (declare (ignore kind)) (rsxfp-tile-cost ,prog op))
              (define-isel-host ,prog
                :tiles ,tiles :leaf-p lane-leaf-p :cost ,cost :partial t :floats t
                :operand (lambda (kind x) (if (eq kind :u32) `(wrap 32 ,x) x))))))
  (define-rsxfp-host :rsx-fp)
  (define-rsxfp-host :rsx-vp))
