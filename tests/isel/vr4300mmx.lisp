;; The VR4300's 64-bit values on a Pentium MMX (an HLE build's): what the IA-32 host's MMX class (src/isel/i386.lisp)
;; would give the pair, which keeps each 64-bit register as two 32-bit halves (src/isel/mipsi386.lisp). Each
;; instruction's value is covered whole as an MMX value (:mm64) with every tile, a guest register a 64-bit
;; operand read from the state (MOVQ mm, m64), the plan proved against the guest's value; then priced against
;; the halves' plans as the model's simulated block, the registers' loads and the results' stores counted alike.
;; The pair takes none of these yet: it has no 64-bit write, and the recompiler no MMX (nor EMMS)
(in-package :isel)

(defun vrm-2 (x) (let ((c (round (* 100 x)))) (format nil "~D.~2,'0D" (floor c 100) (mod c 100))))

(defun vrm-leaves (plans)
  "the distinct guest register leaves ((:reg x)) of PLANS"
  (let ((out nil))
    (labels ((walk (p)
               (cond ((null p))
                     ((eq (car p) :leaf) (when (and (consp (second p)) (eq (car (second p)) :reg))
                                           (pushnew (second p) out :test #'equal)))
                     ((eq (car p) :static) (walk (third p)) (walk (fourth p)))
                     (t (mapc #'walk (cddddr p))))))
      (mapc #'walk plans))
    out))

(defun vrm-block (plans kinds loads stores)
  "-> instructions and simulated cycles of PLANS (of KINDS), LOADS register loads before them, STORES stores
   after them (store k after plan k's root), on the model's machine"
  (let* ((um (i386-model-mca)) (insns nil) (roots nil))
    (dotimes (k loads) (push (append (i386-mca-entry :load um) (list -1 -1 -1)) insns))
    (loop for p in plans for kind in kinds
          do (let ((off (length insns)))
               (dolist (x (i386-plan-insns p kind um))
                 (push (append (subseq x 0 4) (mapcar (lambda (d) (if (>= d 0) (+ d off) -1)) (subseq x 4 7))) insns))
               (push (1- (length insns)) roots)))
    (setq roots (nreverse roots))
    (dotimes (k stores)
      (push (append (i386-mca-entry :store um) (list (nth (min k (1- (length roots))) roots) -1 -1)) insns))
    (setq insns (nreverse insns))
    (values (length insns) (if insns (first (mca-run (first um) (second um) (third um) (fourth um) insns nil)) 0))))

(defun vrm-mmx-cover (insn e)
  "the cheapest cover of E (INSN's 64-bit value) as an MMX value with every tile, a guest register a 64-bit
   operand; its proof"
  (let ((host (isel-host :i386)))
    (with-isel-host (host)
      (let* ((base *leaf-p*)
             (*tile-source* #'i386-all-tiles)
             (*leaf-p* (lambda (x kind leaves)
                         (if (and (eq kind :mm64) (consp x) (eq (car x) :reg)) t (funcall base x kind leaves))))
             (*uwidth-leaf* (lambda (x) (and (consp x) (eq (car x) :reg) 64)))
             (*field-widths* (mips-field-widths insn))
             (*static-p* #'static-p)
             (*assume* (guest-assumptions insn))
             (want (simp (width-tidy (simp `(wrap 64 ,e))))))
        (multiple-value-bind (cost plan) (cover want :mm64 nil (make-hash-table :test 'equal))
          (declare (ignore cost))
          (values plan
                  (and plan (car (prove-same `(wrap 64 ,e) `(wrap 64 ,(host-plan-expr plan host))
                                             :fields (mips-field-widths insn) :reg-width 64 :isa (insn-isa insn))))))))))

(let ((*print-pretty* nil) (rows 0) (covered 0) (proved 0) (cheaper 0) (fewer 0))
  (format t "vr4300 -> i386 ~(~A~)~{ +~(~A~)~} (~(~A~)): halves (insns, cycles) and MMX whole (plan, proof, insns, cycles)~%"
          (isa.i386::i386-model) isa.i386::*i386-extra-features* *cost-cpu*)
  (dolist (row (mips-rec-rows :i386 'isa.mips::vr4300))
    (let ((v (find-if-not #'mips-noop-variant-p (second row))))
      (when v
        (incf rows)
        (let* ((insn (find-insn 'isa.mips::vr4300 (first row)))
               (hplans (mapcar #'cdr (third v))))
          (multiple-value-bind (hn hc) (vrm-block hplans (mapcar (lambda (p) (declare (ignore p)) :i64) hplans)
                                                  (length (vrm-leaves hplans)) (length hplans))
            (multiple-value-bind (dest e traps ok) (mips-guest-raw insn)
              (declare (ignore dest))
              (multiple-value-bind (plan proof)
                  (if (and ok (null traps)) (with-mips-rec-leaves (:i386 insn) (vrm-mmx-cover insn e)) (values nil nil))
                (multiple-value-bind (mn mc) (if plan (vrm-block (list plan) '(:mm64) 0 1) (values 0 0))
                  (when plan (incf covered))
                  (when (eq proof :proved)
                    (incf proved)
                    (when (< mc hc) (incf cheaper))
                    (when (< mn hn) (incf fewer)))
                  (format t "~(~A~): halves ~D ~A; MMX ~A~%" (first row) hn (vrm-2 hc)
                          (if plan
                              (format nil "~{~(~A~)~^ ~} ~(~A~) ~D ~A" (plan-ssa plan) proof mn (vrm-2 mc))
                              "none"))))))))))
  (format t "~D instructions with a GPR result: ~D covered whole in MMX, ~D proved, ~D in fewer instructions, ~D in fewer cycles~%"
          rows covered proved fewer cheaper))
