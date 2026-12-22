;; A variant whose shared plans hold more XMM at once than the map's scratch and whose trees read the pool
;; past an instruction's share: interpreted with no spill area, native with one (src/rec/vec.lisp's spill
;; area, gen.lisp's VARIANT-SPILL): only as many repeated subplans as the 16 XMM need kept there, each
;; stored once by its first reader and loaded back for the other, the rest held in registers; the static
;; values it reads twice copied once.
(in-package :rec)

(defun op-node (op &rest children)
  (let ((tile (or (isel::x86-tile-of op) (error "no x86 tile ~S" op))))
    (list* :op op (getf tile :rkind) (getf tile :okinds) children)))

(defun count-forms (head tree)
  "how many forms of TREE begin with the symbol HEAD"
  (cond ((atom tree) 0)
        ((eq (car tree) head) (+ 1 (loop for x in (cdr tree) sum (count-forms head x))))
        (t (loop for x on tree while (consp x) sum (count-forms head (car x))))))

;; s(i) = ra & c(i), and rb & c(i - 10) from 10 on, 20 of them or'ed in one order then in the other, the two
;; xored: shared, all 20 are held from the first chain to the second; as trees each is computed twice, 40
;; reads of the pool. Under the spill each c is read twice, so it is copied once and read where the copy lies
(let* ((insn (find-insn 'isa.spu::spu 'isa.spu::a))
       (isel::*prove-isa* 'isa.spu::spu)
       (s (loop for i below 20
                collect (op-node 'isa.x86::pand.xmm.xmm/m128
                                 (if (< i 10) '(:leaf (:reg isa.spu::ra)) '(:leaf (:reg isa.spu::rb)))
                                 (list :leaf (+ #x30000 (mod i 10))))))
       (chain (lambda (xs) (reduce (lambda (a b) (op-node 'isa.x86::por.xmm.xmm/m128 a b)) xs)))
       (r (op-node 'isa.x86::pxor.xmm.xmm/m128 (funcall chain s) (funcall chain (reverse s))))
       (v (list 0 nil (list (cons '(:gpr isa.spu::rt) r)) nil)))
  (format t "the map's scratch XMM: ~D, an instruction's pool: ~D values ~D reads~%"
          +rec-nvscratch+ +rec-pool-insn+ +rec-pool-insn-loads+)
  (let ((*rec-gen-spill-slots* 0))
    (format t "no spill area: ~A~%" (or (rec-unfit-line insn (list v)) "fits")))
  (let* ((*rec-gen-spill-slots* 64)
         (*writes-pool-memo* (make-hash-table :test 'eq))
         (*writes-order-memo* (make-hash-table :test 'eq))
         (*variant-share-base-memo* (make-hash-table :test 'eq))
         (p1 (writes-pool-operands (third v)))
         (p2 (writes-pool-operands (third v)))
         (sp (variant-spill-need (third v))))
    (unless (and (eq p1 p2) (eq p1 (writes-pool-operands p1)))
      (error "writes-pool-operands memoization/idempotence failed"))
    (unless (equal (getf (cdr sp) :slots) (getf (cdr (variant-spill (third v))) :slots))
      (error "variant-spill / variant-spill-need slot mismatch"))
    (multiple-value-bind (o1 ws1 f1 pl1) (writes-order (third v))
      (multiple-value-bind (o2 ws2 f2 pl2) (writes-order (third v))
        (unless (and (eq o1 o2) (eq ws1 ws2) (eq f1 f2) (eq pl1 pl2) f1 pl1)
          (error "writes-order 4-value memoization failed"))))
    ;; regression: per-class plan-temps-memo and operand-order-memo agree with unmemoized calls
    (let* ((p (cdar (third v)))
           (k (plan-kind (caar (third v)) p)))
      (dolist (o *operand-orders*)
        (with-operand-order (o)
          (let ((u1 (multiple-value-list (plan-temps p k :i64)))
                (u2 (multiple-value-list (plan-temps p k :v128)))
                (uo (operand-order p))
                (*plan-temps-memo* (make-plan-temps-memo))
                (*operand-order-memo* (make-hash-table :test 'eq)))
            (unless (and (equal u1 (multiple-value-list (plan-temps p k :i64)))
                         (equal u2 (multiple-value-list (plan-temps p k :v128)))
                         (equal uo (operand-order p))
                         (equal uo (operand-order p)))
              (error "plan-temps/operand-order memoization mismatch"))))))
    (format t "a spill area of 64 slots: ~A~%" (or (rec-unfit-line insn (list v)) "fits"))
    (format t "the spill holds ~D XMM, reads ~D values ~D times, takes ~D slots~%"
            (getf (cdr sp) :vtemps) (getf (cdr sp) :values) (getf (cdr sp) :loads) (getf (cdr sp) :slots))
    (multiple-value-bind (emit count) (gen-variant (third v))
      (declare (ignore count))
      (format t "its code: ~D subplans stored, ~D loaded back, ~D values copied, ~D forms on a copy~%"
              (count-forms 'rec-spill-out emit) (count-forms 'rec-spill-in emit)
              (count-forms 'rec-spill-const emit) (count-forms 'rec-x86-spill emit))))
  ;; with too few slots it says so
  (let ((*rec-gen-spill-slots* 4))
    (format t "a spill area of 4 slots: ~A~%" (or (rec-unfit-line insn (list v)) "fits"))))

;; the scratch word a float flag tile's status goes through (genx86.lisp, REC-SCRATCH-OFF-FORM): the SPU's
;; state names none, so it is the last slot of its spill area, which no variant spills to
(format t "the SPU's spill slots: ~D, its scratch word: ~(~S~)~%"
        (rec-spill-slots 'isa.spu::spu) (rec-scratch-off-form 'isa.spu::spu))
