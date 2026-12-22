;;;; cost.lisp - the generic CPU model (src/core/cost/generic.lisp) and pricing by semantics.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :core)

(dolist (row *cost-sem-kinds*)
  (dolist (op (cdr row))
    (unless (eq (cost-sem-op-kind (intern (symbol-name op) :keyword)) (car row))
      (error "wrong cost class for ~S" op))))
(let ((*cost-sem-kinds* '((:first +) (:second +))))
  (unless (and (eq (cost-sem-op-kind :+) :first) (null (cost-sem-op-kind '-))
               (null (cost-sem-op-kind 1)))
    (error "cost lookup ignored the active operator table")))

(let ((m (find-cost-model 'generic-cpu)))
  (format t "generic-cpu: ~(~a~) ~(~a~), median of ~{~a~^ ~}~%" (costm-isa m) (costm-role m)
          (getf (costm-props m) :ucas-median))
  (dolist (row (getf (costm-props m) :kinds))
    (let ((x (cost-class-entry m (car row) :x)) (y (cost-class-entry m (car row) :y)))
      (format t "  ~(~a~) from~{ ~(~a~)~}: lat ~a rtp ~a uops ~a ~(~a~) units ~d~@[ (:y units ~d)~]~%"
              (car row) (cdr row) (cost-lat x) (cost-rtp x) (cost-uops x) (cost-src x) (cost-units x)
              (cost-units y)))))

;; kinds by semantics, and the price: the dearest operation
(dolist (body '(((set-reg gpr rd (wrap 64 (+ (reg gpr rs1) (reg gpr rs2)))))
                ((set-reg gpr rd (wrap 64 (ash (reg gpr rs1) (wrap 6 (reg gpr rs2))))))
                ((set-reg gpr rd (mem 64 (+ (reg gpr rs1) (i-imm)))))
                ((set-mem 64 (+ (reg gpr rs1) (s-imm)) (reg gpr rs2)))
                ((when (/= (reg gpr rs1) (reg gpr rs2)) (branch-to (pc-rel (b-imm)))))
                ((set-reg gpr rd (wrap 64 (* (reg gpr rs1) (reg gpr rs2)))))
                ((set-reg gpr rd (sext 32 (truncate (sext 32 (reg gpr rs1)) (sext 32 (reg gpr rs2))))))
                ((set-reg gpr rd (truncate (reg gpr rs1) (reg gpr rs2))))
                ((set-reg gpr rd (b2i (< (reg gpr rs1) (reg gpr rs2)))))
                ((set-reg fpr rd (fdiv :f64 rm (reg fpr rs1) (reg fpr rs2))))
                ((set-reg fpr rd (fsqrt :f32 rm (reg fpr rs1))))
                ((set-reg gpr rd (reg gpr rs1)))
                ((set-reg gpr rd 'mem))))
  (multiple-value-bind (e kind) (cost-sem-entry body)
    (format t "~s: ~(~a~) -> ~(~a~) units ~d~%" body (cost-sem-kinds body) kind (cost-units e))))

;; the walker sees a load in a LET's bindings, a load inside an ISA's own
;; macro (expanded) and a load in a COND clause's test; before, the three
;; bodies priced as :alu
(defpackage :costt (:use :common-lisp))
(defmacro costt::ld64 (a) `(mem 64 ,a))
(dolist (body '(((let ((v (mem 64 (reg gpr rs1)))) (set-reg gpr rd v)))
                ((set-reg gpr rd (costt::ld64 (reg gpr rs1))))
                ((cond ((= (mem 8 (reg gpr rs1)) 0) (set-reg gpr rd 0))))
                ;; a constant power of two: a mask and a shift, not a divide
                ((set-reg gpr rd (mod (reg gpr rs1) 32)))
                ((set-reg gpr rd (floor (reg gpr rs1) 8)))
                ((set-reg gpr rd (mod (reg gpr rs1) 24)))))
  (multiple-value-bind (e kind) (cost-sem-entry body)
    (format t "~s: ~(~a~) -> ~(~a~) units ~d~%" body (cost-sem-kinds body) kind (cost-units e))))

;; a LAMBDA's parameters are the values it is applied to: a VMAP of register lanes (:rf, a register file's
;; register) is its operation's kind, not :alu (an SPU multiply, a reciprocal's divide, a funcall's square);
;; a VMAP of a constant vector's lanes (A64's lane index) keeps its index arithmetic the decoder's
(dolist (body '(((set-reg vreg rt (vmap 32 (lambda (x y) (wrap 32 (* (sext 16 x) (sext 16 y))))
                                      (:rf vreg ra) (:rf vreg rb))))
                ((set-reg vreg rt (vmap 32 (lambda (x) (fdiv :f32 rm 1065353216 x)) (:rf vreg ra))))
                ((set-reg gpr rd (funcall (lambda (v) (wrap 64 (* v v))) (reg gpr rs1))))
                ((set-reg vreg rd (vmap 8 (lambda (e) (lane-le 8 (:rf vreg rn) (* 2 e)))
                                        20011376718272490338853433276725592320)))))
  (multiple-value-bind (e kind) (cost-sem-entry body)
    (format t "~s: ~(~a~) -> ~(~a~) units ~d~%" body (cost-sem-kinds body) kind (cost-units e))))

;; an operation on state keeps its kind whatever its operands: a load from an absolute address and a
;; branch to an absolute target (the SPU's lqa and bra), unlike a value computed from constants alone
(dolist (body '(((set-reg gpr rd (mem 64 4096)))
                ((branch-to 4096))
                ((set-mem 64 4096 (reg gpr rs1)))
                ((set-reg gpr rd (wrap 64 (* 4096 16))))))
  (multiple-value-bind (e kind) (cost-sem-entry body)
    (format t "~s: ~(~a~) -> ~(~a~) units ~d~%" body (cost-sem-kinds body) kind (cost-units e))))

;; a variable the body binds is what its binding makes it: a field shadowed by a LET or a LAMBDA of the
;; same name bound to a value is a value, and so is a temporary set to one after its binding (x86's CMPS
;; and SCAS: TEMP bound to 0, then PSETQ'd to a difference of loads); arithmetic on fields alone is free
(dolist (body '(((set-reg gpr rd (wrap 64 (+ (reg gpr rn) (* imm12 (ash 1 (* 12 sh)))))))
                ((let ((sh (reg gpr rn))) (set-reg gpr rd (wrap 64 (* sh 12)))))
                ((set-reg gpr rd (funcall (lambda (sh) (wrap 64 (* sh 12))) (reg gpr rn))))
                ((let ((temp 0)) (psetq temp (reg gpr rn)) (set-reg gpr rd (b2i (= temp 0)))))))
  (multiple-value-bind (e kind) (cost-sem-entry body)
    (format t "~s: ~(~a~) -> ~(~a~) units ~d~%" body (cost-sem-kinds body) kind (cost-units e))))

;; a declared register (:names / file) and a non-immediate operand (:rm, :fixed gpr) are values, while an
;; encoding field (even sharing a register's name, e.g. Q), an :imm operand, and a DOTIMES loop index over a
;; static count stay constants of the encoding
(defisa costt-isa :width 32 :endian :little :state costt-cpu)
(defregs costt-cpu
  (r :count 4 :width 64 :role :gpr :names (ax))
  (q :count 4 :width 64)
  (flags :width 64 :role :flags :codes (cf zf) :names (cf) :fields ((cf 0) (zf 6)))
  (r32 :count 4 :width 32 :alias (r 0)))
(dolist (spec
         '((col-field "00000000000000000000000000 q:1 rd:5" nil ((set-reg r rd (* q 2))))
           (reg-name  "000000000000000000000000000 rd:5" nil ((set-reg r rd (* ax 3))))
           (reg-cf    "000000000000000000000000000 rd:5" nil ((set-reg r rd (+ cf 1))))
           (reg-field "000000000000000000000000000 rd:5" nil ((set-reg r rd (* zf 3))))
           (reg-view  "000000000000000000000000000 rd:5" nil ((set-reg r rd (* r32 3))))
           (cond-enc  "0000000000000000000000000 sz:2 rd:5" nil
                      ((set-reg r rd (* 8 (cond ((= sz 0) 1) ((= sz 1) 2) (t 4))))))
           (case-enc  "0000000000000000000000000 sz:2 rd:5" nil
                      ((set-reg r rd (* 8 (case sz (0 1) (1 2) (t 4))))))
           (case-dyn  "000000000000000000000000000 rd:5" nil
                      ((set-reg r rd (* 8 (case ax (0 1) (t 4))))))
           (imul-op   "000000000000000000000000000 rd:5"
                      ((dest :rm gpr 16 :rw))
                      ((set-reg r rd (* (sext 16 ax) (sext 16 dest)))))
           (rot-cl    "000000000000000000000000000 rd:5"
                      ((dest :rm gpr 8 :w) (src :fixed gpr 8 :r :fixed 1))
                      ((mod (logand src 31) 9)))
           (rot-imm   "000000000000000000000000000 rd:5"
                      ((dest :rm gpr 8 :w) (src :imm imm 8 :r))
                      ((mod (logand src 31) 9)))
           (movep-k   "000000000000000000000000000 rd:5" nil
                      ((let ((v 0)) (dotimes (k (ash 16 -3)) (setq v (logior (ash v 8) (* 2 k)))) v)))))
  (destructuring-bind (name enc ops body) spec
    (let ((i (register-insn 'costt-isa name enc nil nil body ops)))
      (multiple-value-bind (e kind) (cost-sem-entry i)
        (format t "~(~a~): ~(~a~) -> ~(~a~) units ~d~%" name (cost-sem-kinds i) kind (cost-units e))))))

;; Free register names cross package boundaries. Local bindings still take precedence.
(let ((names (cost-sem-insn-values 'costt-isa nil))
      (ref (make-symbol "AX")))
  (when (or (cost-sem-var-static-p ref nil names)
            (not (cost-sem-var-static-p ref (list (cons ref :static)) names)))
    (error "runtime register lookup or local shadowing failed")))
