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

;; Regression guard: deferred frame-pop unpin on nested repeated-operand reductions (e.g. vor(x, op(x, x)))
;; and word0-slot-write-p effective-plan accounting in writes-temps and shared-temps.
(let* ((isel::*prove-isa* 'isa.spu::spu)
       (x (op-node 'isa.x86::pand.xmm.xmm/m128 '(:leaf (:reg isa.spu::ra)) '(:leaf (:reg isa.spu::rb)))))
  (dotimes (i 12)
    (let ((inner (op-node 'isa.x86::pand.xmm.xmm/m128 x x)))
      (setq x (op-node 'isa.x86::por.xmm.xmm/m128 x inner))))
  (let* ((ws (list (cons '(:gpr isa.spu::rt) x)))
         (sh (variant-share-need ws))
         (vt (getf (cdr sh) :vtemps)))
    (unless (<= vt 6)
      (error "deferred unpin leaked vector registers across 12 reductions: vtemps=~D (expected <= 6)" vt))
    (multiple-value-bind (emit count) (gen-variant ws)
      (declare (ignore count))
      (let ((pins (count-forms 'rec-vpin emit))
            (unpins (count-forms 'rec-vunpin emit)))
        (unless (and (= pins 12) (= unpins 12))
          (error "deferred unpin mismatch on 12 reductions: pins=~D unpins=~D" pins unpins))))
    ;; SPILL-PROBLEM must match SHARED-TEMPS deferred frame-pop release for every prefix of ORDER
    ;; (both delta keys here and base-shared leaf keys below).
    (flet ((check-spill-problem-exact (writes label)
             (let* ((kinds (spill-kinds writes))
                    (uses (spill-uses writes kinds))
                    (roots (spill-roots writes kinds))
                    (prob (spill-problem writes kinds uses roots))
                    (order (getf prob :order))
                    (nkeys (length order))
                    (b0 (cdr (assoc :i64 (getf prob :base))))
                    (b1 (cdr (assoc :v128 (getf prob :base))))
                    (d0 (coerce (cdr (assoc :i64 (getf prob :delta))) 'vector))
                    (d1 (coerce (cdr (assoc :v128 (getf prob :delta))) 'vector))
                    (nb0 (length b0)) (nb1 (length b1))
                    (a0 (make-array nb0)) (a1 (make-array nb1)))
               (dotimes (i nb0) (setf (svref a0 i) (svref b0 i)))
               (dotimes (i nb1) (setf (svref a1 i) (svref b1 i)))
               (dotimes (j nkeys)
                 (let ((dj0 (svref d0 j)) (dj1 (svref d1 j)))
                   (dotimes (i nb0) (incf (svref a0 i) (svref dj0 i)))
                   (dotimes (i nb1) (incf (svref a1 i) (svref dj1 i)))))
               (dotimes (k (1+ nkeys))
                 (let ((p0 0) (p1 0)
                       (want (spill-needs writes kinds uses (subseq order 0 k))))
                   (dotimes (i nb0) (when (> (svref a0 i) p0) (setq p0 (svref a0 i))))
                   (dotimes (i nb1) (when (> (svref a1 i) p1) (setq p1 (svref a1 i))))
                   (unless (equal want (list p0 p1))
                     (error "spill-problem ~A prefix ~D mismatch: got ~S want ~S"
                            label k (list p0 p1) want)))
                 (when (< k nkeys)
                   (let ((dk0 (svref d0 k)) (dk1 (svref d1 k)))
                     (dotimes (i nb0) (decf (svref a0 i) (svref dk0 i)))
                     (dotimes (i nb1) (decf (svref a1 i) (svref dk1 i)))))))))
      (check-spill-problem-exact ws "12-reductions")
      ;; Base-shared leaf deferred release: ra/rb/rc each appear in outer por(r, pand(r, r)).
      (let* ((ra '(:leaf (:reg isa.spu::ra)))
             (rb '(:leaf (:reg isa.spu::rb)))
             (rc '(:leaf (:reg isa.spu::rc)))
             (l1 (op-node 'isa.x86::por.xmm.xmm/m128 ra (op-node 'isa.x86::pand.xmm.xmm/m128 ra ra)))
             (l2 (op-node 'isa.x86::por.xmm.xmm/m128 rb (op-node 'isa.x86::pand.xmm.xmm/m128 rb rb)))
             (l3 (op-node 'isa.x86::por.xmm.xmm/m128 rc (op-node 'isa.x86::pand.xmm.xmm/m128 rc rc)))
             (lws (list (cons '(:gpr isa.spu::rt)
                              (op-node 'isa.x86::pxor.xmm.xmm/m128 (op-node 'isa.x86::por.xmm.xmm/m128 l1 l2) l3)))))
        (check-spill-problem-exact lws "base-shared-leaves")))))

(let* ((isel::*prove-isa* 'isa.spu::spu)
       (base (op-node 'isa.x86::pand.xmm.xmm/m128 '(:leaf (:reg isa.spu::ra)) '(:leaf (:reg isa.spu::rb))))
       (w1 (cons '(:slot s1 16) (list :op :word :i64 '(:v128)
                                      (op-node 'isa.x86::por.xmm.xmm/m128 base '(:leaf (:reg isa.spu::ra))))))
       (w2 (cons '(:slot s2 16) (list :op :word :i64 '(:v128)
                                      (op-node 'isa.x86::pxor.xmm.xmm/m128 base '(:leaf (:reg isa.spu::rb))))))
       (w3 (cons '(:slot s3 16) (list :op :word :i64 '(:v128)
                                      (op-node 'isa.x86::por.xmm.xmm/m128 base '(:leaf (:reg isa.spu::rb))))))
       (ws (list w1 w2 w3))
       (sh (variant-share-need ws))
       (svt (getf (cdr sh) :vtemps))
       (tvt (writes-temps ws :v128)))
  (unless (and (>= svt 4) (>= tvt 4))
    (error "word0-slot-write-p undercounted held :v128 roots: shared=~D trees=~D (expected >= 4)" svt tvt)))

;; Values of 256 bits (isel's VEC-WIDE-PLAN) are held in the same registers and take two slots each: 20 of them, each
;; ra's or rb's lanes widened and a constant and'ed, or'ed in one order then in the other, as above
(let* ((insn (find-insn 'isa.spu::spu 'isa.spu::a))
       (isel::*prove-isa* 'isa.spu::spu)
       (wide (loop for r in '(isa.spu::ra isa.spu::rb)
                   collect (op-node 'isa.x86::vpmovzxdq.ymm.xmm/m128 `(:leaf (:reg ,r)))))
       (s (loop for i below 20
                collect (let ((c `(vsplat 64 ,(+ #x30000 (mod i 10)))))
                          (op-node 'isa.x86::vpand.ymm.ymm.ymm/m256 (nth (floor i 10) wide)
                                   `(:leaf (dpb ,c (byte 128 128) ,c))))))
       (chain (lambda (xs) (reduce (lambda (a b) (op-node 'isa.x86::vpaddq.ymm.ymm.ymm/m256 a b)) xs)))
       (r (op-node 'isa.x86::vpmovqd.xmm/m128.ymm
                   (op-node 'isa.x86::vpxor.ymm.ymm.ymm/m256 (funcall chain s) (funcall chain (reverse s)))))
       (v (list 0 nil (list (cons '(:gpr isa.spu::rt) r)) nil))
       (*rec-gen-spill-slots* 64) (sp (variant-spill-need (third v))))
  (format t "wide values, a spill area of 64 slots: ~A~%" (or (rec-unfit-line insn (list v)) "fits"))
  (format t "the spill holds ~D vector registers, reads ~D pool entries ~D times, keeps ~D values in ~D slots~%"
          (getf (cdr sp) :vtemps) (getf (cdr sp) :values) (getf (cdr sp) :loads)
          (length (getf (cdr sp) :spill-keys)) (getf (cdr sp) :slots))
  (multiple-value-bind (emit count) (gen-variant (third v))
    (format t "its code: ~D values stored, ~D loaded back; the block is one with wide values: ~A~%"
            (count-forms 'rec-wide-spill-out emit) (count-forms 'rec-wide-spill-in emit)
            (if (member '(setq *rec-wide* 1) count :test #'equal) "yes" "NO"))))
