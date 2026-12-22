;;;; gena64.lisp - emitters made from isel plans, at build time: the A64 scalar, FP and NEON forms of a plan.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The host layer of gen.lisp for A64 (src/isel/a64.lisp + a64vec.lisp tiles, emita64.lisp + vec.lisp +
;;;; space.lisp runtime). A plan node is (:op op rkind okinds child...) or (:leaf x) or (:static test a b):
;;;;
;;;;   a form       its encoding (:insn), fixed fields (:fixed, :bits), operand fields (:fields), repeated
;;;;                fields (:same) and immediate expressions (:exprs); three-address into Rd (GPR for :i64,
;;;;                V register for :v128/:f32/:f64), with tied first operand copied into Rd first (MOVK, MLA,
;;;;                FMLA, BSL, INS)
;;;;   comparison   (:cc producer width cond imm consumer) for scalar integers and (:fcc fmt cond consumer)
;;;;                for scalar FP (FCMP + CSET/FCSEL)
;;;;   memory       (:mem :load/:store/:store-whole/:store-swap w) on flat [membase, Waddr, UXTW] (8..128 bits)
;;;;                and (:smem :load/:store w) on a declared secondary space (space.lisp), with :disp at an address
;;;;                plus a constant
;;;;   7-bit shift  (:shift7 :left/:right) via REC-A64-SHIFT7
;;;;
;;;; Shared subplans (gen.lisp's VARIANT-SHARE) are computed once and pinned in their GPR or V register until
;;;; their last reader, matching gen.lisp's SHARED-TEMPS and avoiding redundant memory reads.

(in-package :rec)

(eval-when (:compile-toplevel :load-toplevel :execute)

  (defun tile-of (op)
    "the A64 tile OP (src/isel/a64.lisp and a64vec.lisp)"
    (isel::a64-tile-of op))

  (define-rec-gen-defaults :tied t)

  (defun result-in-operand-p (plan)
    "does PLAN's form write its result into one of its operands? A64 forms write Rd, except tied ones (MOVK, MLA, BSL, INS)"
    (and (eq (car plan) :op) (stringp (second plan)) (getf (tile-of (second plan)) :tied) t))

  (defun tied-operand (plan)
    "the operand of PLAN's form that its result is written over: the first, for a :tied tile (MOVK, MLA,
     FMLA, BSL, INS); else nil"
    (and (result-in-operand-p plan) 0))

  (defun copy-units (kind)
    "A64's price of the copy of a value of KIND that a tied form takes (gen.lisp, SPILL-KEY-COST): the ORR that
     REC-VMOV (a V register) or REC-MOV (a general one) writes; 0 for another kind"
    (case kind
      (:v128 (isel::a64-cost "orr-advsimd-reg/q1" :v128))
      (:i64 (isel::a64-cost (getf (a64-glue-form :move '(0 (:reg isel::a)) '(:i64 :i64) '(logior 0 (:reg isel::a))) :op)
                            :i64))
      (t 0)))

  (defun a64-vec-kind-p (kind)
    "does KIND live in an A64 SIMD/FP V register?"
    (member kind '(:v128 :f32 :f64)))

  (defun gen-a64-op (p kind want new-var emit operands node const-slot)
    "A64 :op emitter callback for GEN-PLAN-CORE"
    (declare (ignore kind node const-slot))
    (labels ((free-operands (args okinds gpr-keep vec-keep)
               (loop for a in args for k in okinds
                     do (cond ((eq k :i64) (funcall emit `(rec-temp-free ,a ,gpr-keep)))
                              ((a64-vec-kind-p k) (funcall emit `(rec-vtemp-free ,a ,vec-keep))))))
             (cc-node ()
               (let ((tile (tile-of (second p))) (args (funcall operands p)) (r (funcall new-var 'u8)))
                 (funcall emit `(rec-a64 ,(a64-cc-word tile (first args) (second args))))
                 (funcall emit `(setq ,r (rec-dest ,want 255 255 255)))
                 (funcall emit `(rec-a64 ,(a64-consumer-word tile r args)))
                 (free-operands args (fourth p) r 255)
                 r))
             (fcc-node ()
               (let* ((tile (tile-of (second p)))
                      (args (funcall operands p))
                      (is-vec (a64-vec-kind-p (third p)))
                      (r (funcall new-var 'u8)))
                 (funcall emit `(rec-a64 ,(a64-fcc-word tile (first args) (second args))))
                 (funcall emit `(setq ,r ,(if is-vec
                                              `(rec-vdest ,want 255 255 255)
                                              `(rec-dest ,want 255 255 255))))
                 (funcall emit `(rec-a64 ,(a64-fconsumer-word tile r args)))
                 (free-operands args (fourth p) (if is-vec 255 r) (if is-vec r 255))
                 r))
             (mem-node ()
               (destructuring-bind ((m what w) rkind okinds &rest children) (cdr p)
                 (declare (ignore m children))
                 (let ((args (funcall operands p)) (is-vec (eq rkind :v128)))
                   (if (eq what :load)
                       (let ((r (funcall new-var 'u8)))
                         (funcall emit `(setq ,r ,(if is-vec
                                                      `(rec-vdest ,want 255 255 255)
                                                      `(rec-dest ,want 255 255 255))))
                         (funcall emit (if (= w 128)
                                           `(rec-a64-vmem 1 ,r ,(first args))
                                           `(rec-a64-mem 1 ,w ,r ,(first args))))
                         (free-operands args okinds (if is-vec 255 r) (if is-vec r 255))
                         r)
                       (progn
                         (funcall emit
                                  (cond ((= w 128) `(rec-a64-vmem 0 ,(first args) ,(second args)))
                                        ((eq what :store-swap)
                                         `(progn (rec-a64-rev16 17 ,(first args)) (rec-a64-mem 0 ,w 17 ,(second args))))
                                        (t `(rec-a64-mem 0 ,w ,(first args) ,(second args)))))
                         (free-operands args okinds 255 255)
                         nil)))))
             (smem-node ()
               (destructuring-bind ((m what w &optional at) rkind okinds &rest children) (cdr p)
                 (declare (ignore m children))
                 (let* ((args (funcall operands p)) (is-vec (eq rkind :v128))
                        ;; the constant beside the address, the last operand (isel's :disp)
                        (disp (and at `((sext 32 ,(car (last args)))))))
                   (if (eq what :load)
                       (let ((r (funcall new-var 'u8)))
                         (funcall emit `(setq ,r ,(if is-vec
                                                      `(rec-vdest ,want 255 255 255)
                                                      `(rec-dest ,want 255 255 255))))
                         (funcall emit `(rec-a64-space 1 ,w ,r ,(first args) ,@disp))
                         (free-operands args okinds (if is-vec 255 r) (if is-vec r 255))
                         r)
                       (progn
                         (funcall emit `(rec-a64-space 0 ,w ,(first args) ,(second args) ,@disp))
                         (funcall emit `(rec-space-stored ,(second args) ,(floor w 8)))
                         (when (a64-vec-kind-p (first okinds))
                           (funcall emit `(rec-vtemp-free ,(first args) 255)))
                         (when (eq (first okinds) :i64)
                           (funcall emit `(rec-temp-free ,(first args) ,(second args))))
                         nil)))))
             (shift7-node ()
               (let ((args (funcall operands p)) (r (funcall new-var 'u8)))
                 (funcall emit `(setq ,r (rec-dest ,want 255 255 255)))
                 (funcall emit `(rec-a64-shift7 ,(if (eq (second (second p)) :left) 1 0) ,r ,(first args) ,(second args)))
                 (free-operands args (fourth p) r 255)
                 r))
             (fp-node ()
               (let* ((tile (tile-of (second p)))
                      (inner-op (second (second p)))
                      (inner-tile (tile-of inner-op))
                      (widths (getf tile :widths))
                      (rwidth (getf tile :rwidth))
                      (okinds (fourth p))
                      (args (funcall operands p))
                      (vtemps nil)
                      (vargs (loop for a in args for w in widths
                                   collect (if w
                                               (let ((v (funcall new-var 'u8)))
                                                 (funcall emit `(setq ,v (rec-vtemp)))
                                                 (funcall emit `(rec-g2f ,w ,v ,a))
                                                 (push v vtemps)
                                                 v)
                                               a)))
                      (r (funcall new-var 'u8)))
                 (setq vtemps (nreverse vtemps))
                 (flet ((vdest ()
                          (or (first vtemps)
                              (let ((v (funcall new-var 'u8)))
                                (funcall emit `(setq ,v (rec-vtemp)))
                                (push v vtemps)
                                v))))
                   (cond
                     ((and (consp inner-op) (eq (car inner-op) :fcc))
                      (funcall emit `(rec-a64 ,(a64-fcc-word inner-tile (first vargs) (second vargs))))
                      (if rwidth
                          (let ((vr (vdest)))
                            (funcall emit `(rec-a64 ,(a64-fconsumer-word inner-tile vr vargs)))
                            (funcall emit `(setq ,r (rec-dest ,want 255 255 255)))
                            (funcall emit `(rec-f2g ,rwidth ,r ,vr)))
                          (progn
                            (funcall emit `(setq ,r (rec-dest ,want 255 255 255)))
                            (funcall emit `(rec-a64 ,(a64-fconsumer-word inner-tile r vargs))))))
                     (rwidth
                      (let ((vr (vdest)))
                        (funcall emit `(rec-a64 ,(a64-form-word inner-tile vr vargs)))
                        (funcall emit `(setq ,r (rec-dest ,want 255 255 255)))
                        (funcall emit `(rec-f2g ,rwidth ,r ,vr))))
                     (t
                      (funcall emit `(setq ,r (rec-dest ,want 255 255 255)))
                      (funcall emit `(rec-a64 ,(a64-form-word inner-tile r vargs))))))
                 (dolist (v vtemps) (funcall emit `(rec-vtemp-free ,v 255)))
                 (free-operands args okinds r 255)
                 r))
             (form-node ()
               (let* ((tile (tile-of (second p)))
                      (rkind (third p))
                      (okinds (fourth p))
                      (is-vec (a64-vec-kind-p rkind))
                      (args (funcall operands p))
                      (tied (getf tile :tied))
                      (same-class-regs (loop for a in args for k in okinds
                                             when (if is-vec (a64-vec-kind-p k) (eq k :i64))
                                               collect a))
                      (r (funcall new-var 'u8)))
                 (funcall emit `(setq ,r ,(if is-vec
                                              `(rec-vdest ,want ,(if tied (first args) 255)
                                                          ,(or (second same-class-regs) 255)
                                                          ,(or (third same-class-regs) 255))
                                              `(rec-dest ,want ,(if tied (first args) 255)
                                                         ,(or (second same-class-regs) 255)
                                                         ,(or (third same-class-regs) 255)))))
                 (funcall emit `(rec-a64 ,(a64-form-word tile r args)))
                 (free-operands args okinds (if is-vec 255 r) (if is-vec r 255))
                 r)))
      (cond
        ((and (consp (second p)) (eq (car (second p)) :cc)) (cc-node))
        ((and (consp (second p)) (eq (car (second p)) :fcc)) (fcc-node))
        ((and (consp (second p)) (eq (car (second p)) :xmm)) (fp-node))
        ((and (consp (second p)) (eq (car (second p)) :mem)) (mem-node))
        ((and (consp (second p)) (eq (car (second p)) :smem)) (smem-node))
        ((and (consp (second p)) (eq (car (second p)) :shift7)) (shift7-node))
        ((stringp (second p)) (form-node))
        (t (error "gena64: no emitter for the plan node ~S" (second p))))))

  (defun gen-a64-post-root (root kind want new-var emit)
    "gen.lisp commits :f32/:f64 roots via scalar rec-state-out (which expects a GPR):
     move the final scalar FP V-register result to a GPR via FMOV and free the V temp."
    (if (and root (member kind '(:f32 :f64)))
        (let ((g (funcall new-var 'u8)))
          (funcall emit `(setq ,g (rec-dest ,want 255 255 255)))
          (funcall emit `(rec-f2g ,(if (eq kind :f32) 32 64) ,g ,root))
          (funcall emit `(rec-vtemp-free ,root 255))
          g)
        root))

  (defun gen-plan (plan kind want &optional share path)
    "-> (values forms result-var vars) emitting PLAN on A64"
    (gen-plan-core plan kind want share path #'gen-a64-op
                   :share-kinds '(:i64 :v128) :post-root #'gen-a64-post-root)))
