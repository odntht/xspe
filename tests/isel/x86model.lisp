;; A plan run by the x86 model: each tile's form by the function its SDM body
;; compiles to (MXCSR at its reset value), its static leaves and choices valued
;; on the instruction's fields; and an SPU instruction run by the interpreter.
;; The isel tests that check a plan against the interpreter outside the
;; prover (edge operands, every value of a field) load it.
(in-package :isel)

(defvar *model-fields* nil "alist: field -> value, for a plan's static leaves and choices")

(defun model-static-value (e)
  "E, an expression of the instruction's fields, valued (*MODEL-FIELDS*)"
  (eval `(let ,(mapcar (lambda (f) (list (car f) (cdr f))) *model-fields*) ,e)))

(defun x86-model-run (plan regs cpu &optional (memo (make-hash-table :test 'eq)))
  "PLAN's value, 128 bits or a :v256 node's, each tile's form run by its function on CPU (an x86
   model: MXCSR at its reset value); REGS: alist (:reg r) -> value. A subplan
   the plan repeats (the same list) runs once (MEMO), as the emitter computes it"
  (if (and (consp plan) (eq (car plan) :op))
      (multiple-value-bind (v found) (gethash plan memo)
        (if found v (setf (gethash plan memo) (x86-model-run-1 plan regs cpu memo))))
      (x86-model-run-1 plan regs cpu memo)))

(defun x86-model-run-1 (plan regs cpu memo)
  (cond
    ((eq (car plan) :leaf)
     (let ((x (second plan)))
       (cond ((integerp x) x)
             ((assoc x regs :test #'equal) (cdr (assoc x regs :test #'equal)))
             ;; a lane value splatted: an integer, a constant's name or an expression of fields
             ((and (consp x) (eq (car x) 'vsplat) (integerp (second x)))
              (let ((k (model-static-value (third x))) (r 0))
                (dotimes (i (floor 128 (second x)) r)
                  (setq r (logior r (ash (ldb (byte (second x) 0) k) (* i (second x))))))))
             ;; a field, a constant or an expression of fields (an immediate)
             ((and (or (symbolp x) (consp x)) (not (and (consp x) (keywordp (car x))))) (model-static-value x))
             (t (error "x86-model-run: a leaf it cannot value: ~S" x)))))
    ((eq (car plan) :op)
     (let* ((f (isa.x86:find-x86-form (second plan)))
            (tile (x86-tile-of (second plan)))
            (args (mapcar (lambda (a) (x86-model-run a regs cpu memo)) (cddddr plan)))
            (explicit (remove-if (lambda (o) (eq (second o) :fixed)) (isa.x86:x86f-operands f)))
            (dest (find-if (lambda (o) (member (fifth o) '(:w :rw))) explicit))
            (next 0) (dest-reg nil)
            (call-args
              (loop for o in explicit
                    collect (let ((k (position (first o) (getf tile :params))))
                              (if (x86-imm-operand-p o)
                                  (if k (nth k args) (error "x86-model-run: ~S's immediate ~S has no value" (second plan) (first o)))
                                  (let ((r (incf next)))
                                    (if (eq (third o) 'isa.x86::gpr)
                                        (setf (aref (isa.x86::x86-gprs cpu) r) (if k (nth k args) 0))
                                        (isa.x86::x86-set-vreg cpu r (fourth o) (if k (nth k args) 0) t))
                                    (when (eq o dest) (setq dest-reg r))
                                    r))))))
       (unless dest-reg (error "x86-model-run: ~S writes no xmm/gpr operand" (second plan)))
       (apply (symbol-function (isa.x86::x86-fn-name (second plan))) cpu call-args)
       (if (eq (third dest) 'isa.x86::gpr)
           (aref (isa.x86::x86-gprs cpu) dest-reg)
           (isa.x86::x86-vreg cpu dest-reg (fourth dest)))))
    ;; a choice on the fields
    ((eq (car plan) :static)
     (x86-model-run (if (model-static-value (second plan)) (third plan) (fourth plan)) regs cpu memo))
    (t (error "x86-model-run: a plan node it does not run: ~S" (car plan)))))

(defun spu-run-insn (insn regs)
  "rt (3) after INSN (an assembler list, its rt 3) run by the SPU interpreter
   with REGS ((gpr . value) ...) set first"
  (let ((cpu (isa.spu::make-spu)))
    (dolist (r regs) (setf (aref (isa.spu::spu-gpr cpu) (car r)) (cdr r)))
    (isa.spu::spu-load-program cpu (list insn '(isa.spu::stop 0)) 0)
    (isa.spu::spu-start cpu 0)
    (isa.spu::spu-run cpu 10)
    (aref (isa.spu::spu-gpr cpu) 3)))
