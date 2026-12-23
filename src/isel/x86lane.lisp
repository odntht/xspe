;;;; x86lane.lisp - the x86-64 forms that move a lane between vector registers of two widths, and those on the wider one.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The host table's :lane-forms (x86.lisp, DEFINE-ISEL-HOST): what lanes.lisp proves and prices for a
;;;; value kept in a lane of a wider register (the upper half of a ymm).

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  ;; the forms that move a lane between vector registers of two widths (lanes.lisp, LANE-ACCESS): those of
  ;; register operands only, each a vector or an 8-bit immediate, one vector written, that the build's CPU
  ;; runs and its cost model prices; register forms (an r/m operand as a register)
  (defun x86-lane-forms ()
    (loop for f in (isa.x86:x86-form-list)
          for ops = (isa.x86:x86f-operands f)
          for outs = (remove-if-not (lambda (o) (member (fifth o) '(:w :rw))) ops)
          for ins = (remove-if-not (lambda (o) (member (fifth o) '(:r :rw))) ops)
          when (and (null (isa.x86:x86f-unread f)) (not (isa.x86:x86f-float f)) (isa.x86:x86f-body f)
                    (= (length outs) 1) (eq (third (first outs)) 'isa.x86::vec)
                    (member (second (first outs)) '(:reg :rm))
                    (every (lambda (o) (or (and (eq (third o) 'isa.x86::vec) (member (fourth o) '(128 256 512))
                                                (member (second o) '(:reg :rm :vvvv)))
                                           (and (eq (third o) 'isa.x86::imm) (= (fourth o) 8))))
                           ops)
                    (<= (count 'isa.x86::imm ops :key #'third) 1)
                    (isa.x86:x86-form-host-p f))
            collect (let ((f f) (ops ops) (dest (first outs))
                          (imm (first (find 'isa.x86::imm ops :key #'third))))
                      (list (isa.x86:x86f-name f)
                            (isa.x86::x86-form-cost-units (isa.x86:x86f-name f))
                            (cons (first dest) (fourth dest))
                            (loop for o in ins unless (eq (third o) 'isa.x86::imm) collect (cons (first o) (fourth o)))
                            imm
                            (lambda (i)
                              (multiple-value-bind (w env)
                                  (symexec (isa.x86:x86f-body f)
                                           (mapcar (lambda (o) (cons (first o) (if (eq (first o) imm) i (first o))))
                                                   ops))
                                (declare (ignore w))
                                (let ((e (second (assoc (first dest) env))))
                                  (and e (not (eq e (first dest))) (not (eq e :unknown))
                                       (not (mentions-p e '(:unknown))) (simp e)))))
                            ;; the registers its fields name: EVEX's 5 bits, else 4 (src/isa/x86/state.lisp,
                            ;; DEFREACH; encfit.lisp, X86-ROOM)
                            (if (= (isa.x86::x86e isa.x86::evex (isa.x86:x86f-enc f)) 1) 32 16)))))

  (defun x86-lane-form-runs-p (name model)
    "can CPU MODEL run lane form NAME (its :cpuid features)?"
    (let ((cpuid (isa.x86:x86f-cpuid (isa.x86:find-x86-form name))))
      (if model (core:model-has-all model cpuid) (null cpuid))))

  ;; ---- the forms on a ymm ------------------------------------------------------------
  ;; What a plan of lanes is written with where the lanes of both halves fit one register (core/laneplan.lisp,
  ;; VEC-WIDE-PLAN), each form's tile read off its own body. The search never tries them: no guest has a value
  ;; of :v256, and the plans of one that needs none are as they were.

  (defun x86-ymm-tile (f)
    "form F's tile on ymm registers, or nil: each lane one function of its operands' same lanes (:lanes, an xmm
     form's), or an xmm's W-bit lanes each with W zeros above (:widens W), or an xmm of the low halves of a ymm's
     2*W-bit lanes (:narrows W)"
    (let* ((ops (isa.x86:x86f-operands f)) (vecs (remove-if #'x86-imm-operand-p ops)) (dest (first ops)) (src (second vecs))
           (forms (if (isa.x86:x86f-float f) (x86-reset-mxcsr-form (isa.x86:x86f-body f)) (isa.x86:x86f-body f))))
      (flet ((kind (o) (cond ((x86-imm-operand-p o) (list :imm (fourth o) :zext)) ((eql (fourth o) 256) :v256) (t :v128)))
             (named (ps) (remove-if-not (lambda (o) (member (first o) ps)) ops)))
        (cond ((notevery (lambda (o) (and (eq (third o) 'isa.x86::vec) (member (second o) '(:reg :rm :vvvv)))) vecs) nil)
              ((every (lambda (o) (eql (fourth o) 256)) vecs)
               (let ((lanes (x86-form-lanes f forms)))
                 (when (and lanes (notany (lambda (l) (member :v128 (fourth l))) lanes))
                   (destructuring-bind (w params body okinds) (first lanes)
                     (declare (ignore okinds))
                     (let ((exact (x86-exact-lane-body body params))
                           (regs (remove-if-not (lambda (p) (find p vecs :key #'first)) params)))
                       (when (equal params (mapcar #'first (named params)))
                         (list* :op (isa.x86:x86f-name f) :rkind :v256 :params params :okinds (mapcar #'kind (named params))
                                :body (macroexpand-1 `(isa.x86::x86-vmap256 ,w (lambda ,regs ,(or exact body)) ,@regs))
                                :lanes lanes (and (isa.x86:x86f-float f) (not exact) '(:finite t)))))))))
              ((= (length ops) 2)
               (let* ((*lane-field-memo* (make-hash-table :test 'eq)) (x (first src)) (key (if (eq (kind dest) :v256) :widens :narrows))
                      (e (cdr (assoc (first dest) (x86-dag-run forms (list (cons (first dest) 0) (cons x x)))))))
                 (flet ((same (y yp z zp w) (equal (simp (lane-field y yp w (list x) nil)) (simp (lane-field z zp w (list x) nil)))))
                   (loop for w in '(8 16 32)
                         when (loop for k below (floor 128 w)
                                    always (if (eq key :widens)
                                               (and (same e (* 2 k w) x (* k w) w) (same e (+ (* 2 k w) w) 0 0 w))
                                               (same e (* k w) x (* 2 k w) w)))
                           return (list :op (isa.x86:x86f-name f) :rkind (kind dest) :params (list x)
                                        :okinds (list (kind src)) :body e key w)))))))))

  (defun x86-ymm-tiles ()
    "the tiles on ymm registers (above)"
    (x86-made-tiles :ymm 256 (lambda (f) (catch 'not-lanes (x86-ymm-tile f))))))
