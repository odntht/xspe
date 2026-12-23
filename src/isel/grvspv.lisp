;;;; grvspv.lisp - the SPIR-V back end of grv: a graph of grv.lisp lowered to a GLCompute module, by the build's proved tables.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; grvadreno.lisp's sibling for a Vulkan device (read grvi915.lisp first: the passes are the same). What
;;;; the kit's build decides: grvrules.lisp proves each node kind's SPIR-V form and the two-node fusions on
;;;; the host table :spv-grv (below: spv.lisp's scalar tiles, floats as their bits; cmake/grvspv.lisp
;;;; writes them), and DEFINE-GRVSPV-PLANS turns that file into GRVSPV-EMIT-KIND and the fusions' switches.
;;;; A kind of no form that grvexp.lisp expands is registered as the back end :spv of grv's per-backend
;;;; expansion tables (GRV-POPULATE-EXPAND-TABLE, its slot +GRVSPV-EXPAND-SLOT+). What the run time does, in
;;;; linear passes over the graph:
;;;;
;;;;   1. the expansions (GRV-EXPAND-GRAPH), dead nodes, the structures' outputs (grvpass.lisp's GRV-P-OUTS);
;;;;   2. fusion: each node tried against the fusions of its kind (GRV-P-FUSE); an inner node only the fusion
;;;;      reads is not written;
;;;;   3. one walk in node order, region by region: each node's SPIR-V instructions, its value one id
;;;;      (*GS-ID*). SPIR-V is in SSA form, so there is no register allocation.
;;;;
;;;; Values: a u32 is an OpTypeInt 32 0, a bool an OpTypeBool; a float is a u32 of its bits (grv.lisp), made
;;;; an OpTypeFloat 32 by OpBitcast where a form takes one and back where it gives one. Constants are made
;;;; once (OpConstant, OpConstantTrue/False).
;;;;
;;;; Control flow is structured [SPIRV] 2.11: a γ is OpSelectionMerge and OpBranchConditional, each arm a
;;;; block that branches to the merge block, each output an OpPhi there of the arms' results; a θ is a loop
;;;; whose test is at its end: a header of an OpPhi per carried value (the initial value from the block
;;;; before, the next value from the continue block), OpLoopMerge, the body, then a continue block whose
;;;; OpBranchConditional goes back while the predicate holds. A θ's output is the last turn's next value.
;;;;
;;;; Memory: binding B is a storage buffer of u32 words (set 2, binding B unless *GS-SB-SET* and *GS-SB-BASE*
;;;; say otherwise: a Block of one runtime array),
;;;; its dword at byte address A element A >> 2; a load is OpAccessChain and OpLoad, a store OpStore. The
;;;; nodes are written in node order, which keeps every state edge (a store after the loads it joins). An
;;;; atomic is OpAtomicIAdd/And/Or (Device scope, relaxed), its old value OUT 0; a barrier OpControlBarrier
;;;; of the work group with acquire-release on uniform (storage buffer) memory. Parameter word K is
;;;; component K & 3 of vec4 K >> 2 of a uniform block (set 1, binding 0); the work group's id and the
;;;; invocation's are the built-ins WorkgroupId and LocalInvocationId. A work group is 2^*GRV-GROUP-LOG2*
;;;; invocations (LocalSize). tests/isel/gpurun.c binds this layout.
;;;;
;;;; A plan is a tree of forms (the host table's :trees, grvrules.lisp's GRV-PLAN-OK-P): f2i, for one, is
;;;; OpConvertFToS of the operand where it is in range, the saturated bounds and NaN's 0 by compares and selects.
;;;;
;;;; Floats, the exact model (docs/float.md, "The float model (grv)"): each form an exact tile; the tiles
;;;; whose SPIR-V meaning is only bounded ([VKSPEC] "Precision and Operation of SPIR-V Instructions":
;;;; spv-ulp, spv-inexact in src/isa/spirv) are :approx, a plan only of a kind of :approx-ok under the
;;;; unsafe model, and a module counts them (*GS-APPROX*). The module declares SignedZeroInfNanPreserve and
;;;; DenormPreserve for 32 bits (SPV_KHR_float_controls) when it has a float form, and each float form's
;;;; result is NoContraction. A NaN's payload is not fixed by SPIR-V (src/isa/spirv/flt.lisp): a kind whose
;;;; meaning makes a NaN of format F (its body's outer IEEE primitive) has its NaN results made F's quiet
;;;; NaN, three integer instructions (as gen 9's back end does, docs/float.md; not under the unsafe model,
;;;; which keeps the device's payload); a kind whose meaning passes an operand through (fmin2, fmax2) has
;;;; none. A device that flushes f32 denormals whatever the module
;;;; asks (lavapipe: shaderDenormPreserveFloat32 false) runs the float forms flushed: tests/isel/gpurun.c
;;;; counts those lanes instead of comparing them, and says so.
;;;;
;;;; Not lowered yet (*GRVSPV-WHY* 2, the kind in *GRVSPV-WHY-KIND*): the graphics stage's kinds (inputs,
;;;; outputs, kill, constant banks, samples, derivatives), images and 64-bit values.
;;;;
;;;;   (grvspv-compile)  the graph made (roots given) -> the module's words in *GS-WORDS*, or 0 (*GRVSPV-WHY*:
;;;;                     1 a kind of no plan, 2 a kind not lowered yet, 3 a binding past 15, 4 a capacity,
;;;;                     5 an operand with no value written)

(in-package :isel)

;;; ---- build time: the host table

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *grvspv-fenv* '(:denorm :preserve :nan :preserve)
    "the float environment the modules declare (SignedZeroInfNanPreserve, DenormPreserve): IEEE's")

  (defun grvspv-glsl-p (op)
    (and (consp op) (symbolp (car op)) (string= (symbol-name (car op)) "GLSL")))

  (defun grvspv-tile-approx-p (tl)
    "true when tile TL's SPIR-V meaning is only bounded (spv-ulp, spv-inexact: a precision, not an equality);
     and PackHalf2x16's (spv.lisp's :f32-to-half: [GLSL450] converts by the OpenGL specification's rules, which
     fix no rounding *(unverified)*): RADV (Mesa 26.2.6, RX 6700 XT) gives 65504 where the nearest even is an
     infinity, measured by isel_grvspv_gpu on 2026-12-16"
    (let ((op (getf tl :op)))
      (or (equal op '(:f32-to-half))
          (and (or (stringp op) (grvspv-glsl-p op))
               (member :f32 (cons (getf tl :rkind) (getf tl :okinds)))
               (mentions-p (isa.spirv:spv-sem-lambda op (spv-lane-type (getf tl :rkind) 1)
                                                     :ops (mapcar (lambda (k) (spv-lane-type k 1)) (getf tl :okinds))
                                                     :fenv *grvspv-fenv*)
                           '(isa.spirv::spv-ulp isa.spirv::spv-inexact))))))

  (defun grvspv-bits (k) (if (eq k :f32) :u32 k))

  (defvar *grvspv-tiles* nil)

  (defun grvspv-tiles ()
    "spv.lisp's scalar integer and float tiles (the float ones under *GRVSPV-FENV*) as grv sees them: a float
     operand or result a u32 of its bits (:spv-rkind, :spv-okinds keep the SPIR-V kinds, the emitter's
     OpBitcasts); OpBitcast itself is then no tile, and of two tiles of one form and kinds the first is kept. An
     integer tile of a form the float tiles have too (OpConvertSToF, OpConvertUToF: a float's bits as a uint)
     is the float one's, whose SPIR-V result is a float; OpSelect stays one of uints"
    (or *grvspv-tiles*
        (let* ((out nil) (floats (spv-scalar-float-tiles *grvspv-fenv*))
               (ints (remove-if (lambda (tl) (and (not (equal (getf tl :op) "OpSelect"))
                                                  (find (getf tl :op) floats :key (lambda (f) (getf f :op))
                                                                             :test #'equal)))
                                (spv-scalar-int-tiles))))
          (dolist (tl (append ints floats))
            (let ((op (getf tl :op)) (rk (getf tl :rkind)) (oks (getf tl :okinds)))
              (when (and (every (lambda (k) (member k '(:u32 :f32 :bool))) (cons rk oks))
                         (not (equal op "OpBitcast"))
                         (not (and (consp op) (eq (car op) :f64)))
                         (not (find-if (lambda (o) (and (equal (getf o :op) op)
                                                        (eq (getf o :rkind) (grvspv-bits rk))
                                                        (equal (getf o :okinds) (mapcar #'grvspv-bits oks))))
                                       out)))
                (push (append (list :op op :rkind (grvspv-bits rk) :okinds (mapcar #'grvspv-bits oks)
                                    :spv-rkind rk :spv-okinds oks)
                              (and (grvspv-tile-approx-p tl) (list :approx t))
                              (loop for (k v) on tl by #'cddr
                                    unless (member k '(:op :rkind :okinds)) append (list k v)))
                      out))))
          (setq *grvspv-tiles* (nreverse out)))))

  (defun grvspv-leaf-p (expr kind leaves)
    "a free operand of a cover: an operand of the kind (a u32 node's value; a float's bits) or a constant. A
     bool is no operand of a cover (the leaves' kinds are not known there, and a bool form on two u32 nodes is
     true of their values but no SPIR-V): a kind of bool operands is one tile, found by SAT with each operand
     of its kind (OP-SAT-FIND-TILE)"
    (or (and (eq kind :u32) (or (member expr leaves) (and (integerp expr) (<= 0 expr #xFFFFFFFF))))
        (and (eq kind :bool) (or (eql expr 0) (eql expr 1)))))

  (when (macro-function 'define-isel-host)
    (define-isel-host :spv-grv
      :tiles grvspv-tiles :leaf-p grvspv-leaf-p :cost spv-scalar-tile-cost :operand gpu-operand-value
      :bind-target spv-daz-bind-target :alternatives spv-scalar-exact-alternatives
      :partial t :expand t :floats t :trees t)))

;;; ---- build time: the plans file's form

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun grvspv-tile-of (op n)
    "the :spv-grv tile of plan form OP with N operands (derived from OP when spv.lisp is not loaded)"
    (if (fboundp 'spv-scalar-int-tiles)
        (or (find-if (lambda (tl) (and (equal (getf tl :op) op) (= (length (getf tl :okinds)) n))) (grvspv-tiles))
            (error "grvspv: no tile ~S of ~D operands" op n))
        (cond ((equal op '(:f32-to-half)) '(:spv-rkind :u32 :spv-okinds (:f32) :approx t))
              ((equal op '(:half-to-f32)) '(:spv-rkind :f32 :spv-okinds (:u32)))
              ((and (consp op) (eq (car op) :mulhi)) '(:spv-rkind :u32 :spv-okinds (:u32 :u32)))
              ((grvspv-glsl-p op)
               (if (member (second op) '("UMin" "UMax" "SMin" "SMax") :test #'string=)
                   '(:spv-rkind :u32 :spv-okinds (:u32 :u32))
                   (list :spv-rkind :f32 :spv-okinds (make-list n :initial-element :f32)
                         :approx (and (member (second op) '("Sqrt" "InverseSqrt" "Exp2" "Log2" "Sin" "Cos" "Pow") :test #'string=) t))))
              ((string= op "OpSelect") '(:spv-rkind :u32 :spv-okinds (:bool :u32 :u32)))
              ((or (string= op "OpConvertSToF") (string= op "OpConvertUToF")) '(:spv-rkind :f32 :spv-okinds (:u32)))
              ((or (string= op "OpConvertFToS") (string= op "OpConvertFToU")) '(:spv-rkind :u32 :spv-okinds (:f32)))
              ((or (member op '("OpIsNan" "OpIsInf") :test #'string=) (and (>= (length op) 6) (string= (subseq op 0 6) "OpFOrd"))
                   (and (>= (length op) 8) (string= (subseq op 0 8) "OpFUnord"))) (list :spv-rkind :bool :spv-okinds (make-list n :initial-element :f32)))
              ((and (>= (length op) 3) (string= (subseq op 0 3) "OpF"))
               (list :spv-rkind :f32 :spv-okinds (make-list n :initial-element :f32) :approx (string= op "OpFDiv")))
              ((and (>= (length op) 9) (string= (subseq op 0 9) "OpLogical"))
               (list :spv-rkind :bool :spv-okinds (make-list n :initial-element :bool)))
              ((member op '("OpIEqual" "OpINotEqual" "OpULessThan" "OpULessThanEqual" "OpUGreaterThan"
                            "OpUGreaterThanEqual" "OpSLessThan" "OpSLessThanEqual" "OpSGreaterThan" "OpSGreaterThanEqual")
                       :test #'string=)
               '(:spv-rkind :bool :spv-okinds (:u32 :u32)))
              (t (list :spv-rkind :u32 :spv-okinds (make-list n :initial-element :u32))))))

  (defun grvspv-type-form (k)
    (ecase k (:u32 '*gs-t-u32*) (:f32 '*gs-t-f32*) (:bool '*gs-t-bool*)))

  (defun grvspv-const-code (k) (ecase k (:u32 0) (:bool 1) (:f32 2)))

  (defparameter *grvspv-exact-ops*
    '("OpFAdd" "OpFSub" "OpFMul" "OpFDiv" "OpFRem" "OpFMod" "OpFmaKHR" "OpFNegate" "OpFConvert"
      "OpConvertSToF" "OpConvertUToF" "OpConvertFToS" "OpConvertFToU")
    "the arithmetic and conversions a module decorates NoContraction (as src/isa/spirv/shade.lisp does)")

  (defun grvspv-call (op rk args)
    "the form writing SPIR-V form OP of result kind RK on the operand ids ARGS -> its id"
    (cond ((stringp op)
           (let ((f `(isa.spirv:spv-op *gs-m* ,(intern (string-upcase op) :isa.spirv) ,(grvspv-type-form rk) :new
                                       ,@args)))
             (if (member op *grvspv-exact-ops* :test #'string=) `(gs-exact ,f) f)))
          ((grvspv-glsl-p op)
           `(isa.spirv:spv-op *gs-m* isa.spirv::OpExtInst ,(grvspv-type-form rk) :new *gs-glsl*
                              ,(isa.spirv::spvi-opcode (isa.spirv::spv-find-inst (second op) "GLSL.std.450"))
                              ,@args))
          ((and (consp op) (eq (car op) :mulhi))
           `(gs-mulhi ,(if (string= (second op) "OpSMulExtended") 1 0) ,@args))
          ((equal op '(:half-to-f32)) `(gs-unpack-half ,@args))
          ((equal op '(:f32-to-half)) `(gs-pack-half ,@args))
          (t (error "grvspv: no SPIR-V writing of the form ~S" op))))

  (defun grvspv-convert (form from to)
    "FORM's id of kind FROM as kind TO: a float's bits are an OpBitcast"
    (cond ((eq from to) form)
          ((and (eq from :f32) (eq to :u32)) `(gs-bitcast *gs-t-u32* ,form))
          ((and (eq from :u32) (eq to :f32)) `(gs-bitcast *gs-t-f32* ,form))
          (t (error "grvspv: a ~S value where a ~S is read" from to))))

  (defun grvspv-gen (plan want bind lkinds)
    "the form of PLAN's id as a value of kind WANT (:u32 :f32 :bool); BIND gives leaf N's id form, LKINDS the
     leaves' kinds (nil: not checked)"
    (cond ((integerp plan)
           (let ((lk (nth plan lkinds)))
             (when (and lk (if (eq lk :bool) (not (eq want :bool)) (eq want :bool)))
               (error "grvspv: leaf ~D is a ~S, the form reads a ~S" plan lk want))
             (grvspv-convert (funcall bind plan) (if (eq want :bool) :bool :u32) want)))
          ((eq (car plan) :const) `(gs-const ,(grvspv-const-code want) ,(second plan)))
          (t (let* ((tl (grvspv-tile-of (first plan) (length (rest plan))))
                    (rk (getf tl :spv-rkind))
                    (args (loop for o in (rest plan) for k in (getf tl :spv-okinds)
                                collect (grvspv-gen o k bind lkinds))))
               (grvspv-convert (grvspv-call (first plan) rk args) rk want)))))

  (defun grvspv-plan-tiles (plan)
    (if (and (consp plan) (not (eq (car plan) :const)))
        (cons (grvspv-tile-of (first plan) (length (rest plan))) (mapcan #'grvspv-plan-tiles (rest plan)))
        nil))

  (defun grvspv-plan-float-p (plan)
    "true when PLAN has a float form (the module then declares its float environment)"
    (some (lambda (tl) (member :f32 (cons (getf tl :spv-rkind) (getf tl :spv-okinds)))) (grvspv-plan-tiles plan)))

  (defun grvspv-plan-approx-p (plan)
    (some (lambda (tl) (getf tl :approx)) (grvspv-plan-tiles plan)))

  (defun grvspv-nan-format (name)
    "the format whose quiet NaN kind NAME's meaning gives for every NaN result (its body's outer IEEE
     primitive: the result's format), or nil: a kind whose result is no new float"
    (let ((body (grv-kind-prop name :body)))
      (and (consp body)
           (member (car body) '(fadd fsub fmul ffma fdiv fsqrt fminnum fmaxnum fexp2 flog2 fsin fcos fround-int
                                fpow fcvt))
           (member (second body) '(:f32 :f16))
           (second body))))

  (defun grvspv-kind-form (name plan)
    "the form writing kind NAME's node X by PLAN, its id set"
    (let* ((want (if (eq (grv-kind-prop name :type) :bool) :bool :u32))
           (f (grvspv-gen plan want (lambda (n) `(gs-val (grv-arg-of x ,n))) (grv-kind-prop name :okinds)))
           ;; the unsafe float model keeps the device's NaN payload (as gen 9's back end, docs/todo/gpu.md)
           (fmt (and (not (eq *grv-float-model* :unsafe)) (grvspv-nan-format name)))
           (f (case fmt (:f32 `(gs-canon-nan ,f #x7FFFFFFF #x7F800000 #x7FC00000))
                    (:f16 `(gs-canon-nan ,f #x7FFF #x7C00 #x7E00))
                    (t f))))
      `(progn ,@(and (grvspv-plan-float-p plan) '((setq *gs-float* 1)))
              ,@(and (grvspv-plan-approx-p plan) '((setq *gs-approx* (+ *gs-approx* 1))))
              (setf (aref *gs-id* x) ,f))))

  (defun grvspv-fuse-form (plan x bind)
    "a fusion's PLAN written at its root X (its leaves BIND's node forms), the root's id set"
    (let* ((tl (grvspv-tile-of (first plan) (length (rest plan))))
           (want (if (eq (getf tl :spv-rkind) :bool) :bool :u32)))
      `(setf (aref *gs-id* ,x) ,(grvspv-gen plan want (lambda (n) `(gs-val ,(funcall bind n))) nil)))))

(defconstant +grvspv-expand-slot+ (grv-reserve-expand-slot :spv))
(declaim (type (simple-array (unsigned-byte 8) (256)) *grvspv-expanded*))
(defvar *grvspv-expanded* (make-array 256 :element-type '(unsigned-byte 8) :initial-element 0)
  "the kinds the SPIR-V back end expands (grvexp.lisp), registered as :spv")

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(grvspv-plan-cost grvspv-kind-cost))
  (defvar *grvspv-kind-plans* nil "((kind . spirv-plan) ...): set by DEFINE-GRVSPV-PLANS")
  (defvar *grvspv-kind-cost-memo* nil "cache of (name *cost-gpu* lanes) -> cost")

  (defun grvspv-plan-cost (plan &optional (lanes 1))
    "cost of a grvrules SPIR-V PLAN tree under *COST-GPU* for LANES lanes"
    (if (or (atom plan) (eq (car plan) :const))
        0
        (let* ((op (first plan)) (tl (grvspv-tile-of op (length (rest plan))))
               (rk (if tl (getf tl :spv-rkind) :u32)))
          (+ (if (= lanes 1) (spv-scalar-tile-cost op rk) (spv-tile-cost op rk))
             (loop for a in (rest plan) sum (grvspv-plan-cost a lanes))))))

  (defun grvspv-kind-cost (name &optional (lanes 1))
    "cost of grv kind NAME lowered by grvspv under *COST-GPU* for LANES lanes, or nil"
    (let* ((key (list name *cost-gpu* lanes)) (hit (assoc key *grvspv-kind-cost-memo* :test #'equal)))
      (if hit (cdr hit)
          (let* ((p (cdr (assoc name *grvspv-kind-plans* :test #'string=)))
                 (c (cond
                      (p (grvspv-plan-cost p lanes))
                      ((and (boundp '*grvspv-expanded*) (fboundp 'grv-expand-graph)
                            (let ((k (grv-kind-number name))) (and k (/= (aref *grvspv-expanded* k) 0))))
                       (grv-op-expand-cost name nil *grvspv-expanded*
                                           (lambda (nm)
                                             (let ((kp (cdr (assoc nm *grvspv-kind-plans* :test #'string=))))
                                               (if kp (grvspv-plan-cost kp lanes) 0))))))))
            (push (cons key c) *grvspv-kind-cost-memo*)
            c)))))

(defmacro define-grvspv-plans (host kinds fusions &optional expand)
  "the back end's switches from grvrules.lisp's plans (the file cmake/grvspv.lisp writes); EXPAND the kinds of
   no form that grvexp.lisp expands; a kind of no plan and no expansion is refused (*GRVSPV-WHY* 1)"
  (declare (ignore host))
  `(progn
     (eval-when (:compile-toplevel :load-toplevel :execute)
       (setq *grvspv-kind-plans* ',(loop for (name cost plan) in kinds when plan collect (cons name plan))
             *grvspv-kind-cost-memo* nil))
     (grv-populate-backend-tables *grvspv-expanded* :spv ,kinds ,expand)
     (defun grvspv-emit-kind (x)
       "node X by its kind's plan -> 1, or 0: no plan"
       (declare (type u32 x))
       (let ((k (aref *grv-kind* x)))
         (declare (type u32 k))
         (cond ,@(loop for (name cost plan) in kinds
                       when plan
                         collect `((= k ,(grv-kind-number name)) ,(grvspv-kind-form name plan) 1))
               (t 0))))
     (define-grv-fuse-switches grvspv ,fusions grvspv-fuse-form)))

;;; ---- the run time's state

(defconstant +gs-bindings+ 16 "storage buffer bindings 0 .. 15")
(defconstant +gs-consts+ 1024 "constants made in a module at most (a power of two)")
(defconstant +gs-phis+ 4096 "θ values carried at once (nested loops' together)")

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(grvspv-compile grvspv-compile-stage grvspv-compile-iface grvspv-compile-spvxl grvspv-compile-vs grvspv-compile-fs
            *gs-iface* *gs-use-iface* *gs-harness* *gs-nan-preserve* *gs-denorm-preserve* *gs-allow-fpow*
            *gs-sb-set* *gs-sb-base* *gs-sb-readonly* *gs-sb-flat* *gs-const-pool-data* *gs-const-pool-words*
            *gs-priv-words* *gs-raster-mem-bits* *gs-int64* *gs-float64* *gs-img-set* *gs-img-base*
            *gs-lds-dwords* *gs-local-x* *gs-local-y* *gs-local-z* *gs-approx*
            *gs-words* *gs-words-n* *grvspv-why* *grvspv-why-kind*)))

(defmacro define-grvspv-module ()
  `(progn
     (declaim (type isa.spirv:spv-module *gs-m*)
              (type (simple-array (unsigned-byte 32) (,(isa.spirv::spv-total-words))) *gs-words*))
     (defvar *gs-m* (isa.spirv::make-spv-module))
     (defvar *gs-words* (isa.spirv::make-spv-words) "the module written (SPV-FINISH)")))
(define-grvspv-module)
(declaim (type shade-iface *gs-iface*)
         (type (simple-array u32 (65536)) *gs-id*)
         (type (simple-array u32 (16)) *gs-sb*)
         (type (simple-array u32 (32)) *gs-in-var* *gs-out-var* *gs-smp-var* *gs-smp-type* *gs-smp-img*
               *gs-dim-img* *gs-dim-si* *gs-dim-ptr* *gs-smp-pre-dim* *gs-smp-pre-flags*)
         (type (simple-array (unsigned-byte 8) (32)) *gs-out-dirty* *gs-smp-pre-seen*)
         (type (simple-array u32 (20)) *gs-cbank* *gs-cbank-used* *gs-cbank-size*)
         (type (simple-array u32 (8)) *gs-sto-var* *gs-sto-img*)
         (type (simple-array u32 (128)) *gs-out-comp*)
         (type (simple-array (unsigned-byte 64) (1024)) *gs-ckey*)
         (type (simple-array u32 (1024)) *gs-cid* *gs-const-pool-data* *gs-const-pool-ids*)
         (type (simple-array u64 (512)) *gs-c64val*)
         (type (simple-array u32 (512)) *gs-c64cid*)
         (type (simple-array u32 (4096)) *gs-phi-at*)
         (type u32 *grvspv-why* *grvspv-why-kind* *gs-block* *gs-cn* *gs-c64n* *gs-float* *gs-int64* *gs-float64*
               *gs-ban-srem* *gs-spec-wg* *gs-spec-wg-id* *gs-spec-wg-default* *gs-approx* *gs-phi-n* *gs-main*
               *gs-glsl* *gs-t-void* *gs-t-fn* *gs-t-u32* *gs-t-i32* *gs-t-u64* *gs-t-bool* *gs-t-f32* *gs-t-f64* *gs-t-v2f32*
               *gs-t-v3f32* *gs-t-v4f32* *gs-t-v2u32* *gs-t-v3u32* *gs-t-v4u32* *gs-t-v4i32* *gs-t-pair* *gs-p-sb-u32* *gs-p-uni-u32*
               *gs-p-uni-v4f32* *gs-p-uni-f32* *gs-p-in-v3u32* *gs-p-in-v4f32* *gs-p-in-v2f32* *gs-p-in-bool*
               *gs-p-in-u32* *gs-p-out-v4f32* *gs-p-out-f32* *gs-p-img-u32* *gs-params* *gs-wgid* *gs-lid* *gs-gid* *gs-sg-lid* *gs-harness-sb* *gs-p-harness-u32*
               *gs-clip-var* *gs-stage* *gs-use-iface* *gs-harness* *gs-nan-preserve* *gs-denorm-preserve* *gs-denorm*
               *gs-spvxl* *gs-fma* *gs-cap-fma* *gs-cap-subgroup* *gs-cap-quad* *gs-relaxed* *gs-reconverge* *gs-sb-clamp* *gs-cbank-set* *gs-cbank-range*
               *gs-allow-fpow* *gs-depth-out* *gs-clip-cap* *gs-demote* *gs-cap-1d* *gs-cap-cube-arr*
               *gs-cap-query* *gs-cap-ext-img* *gs-last-deriv* *gs-sb-readonly* *gs-sb-flat* *gs-const-pool-words* *gs-priv-words*
               *gs-pool-var* *gs-priv-var* *gs-p-priv-u32* *gs-raster-mem-bits* *gs-rmem-img* *gs-rmem-var*
               *gs-rout-img* *gs-rout-var* *gs-color-in-var* *gs-color-in-img*
               *gs-img-set* *gs-img-base* *gs-lds-dwords* *gs-lds-var* *gs-p-wg-u32*
               *gs-local-x* *gs-local-y* *gs-local-z* *gs-words-n* *gs-origin-bottom*))
(defmacro define-gs-arrays (&rest specs)
  `(progn ,@(loop for (ty len . names) in specs
                  append (loop for n in names collect `(defvar ,n (make-array ,len :element-type ',ty :initial-element 0))))))
(defvar *gs-iface* (make-shade-iface) "stage interface for graphics stages (populated automatically when *GS-USE-IFACE* is 0)")
(define-gs-arrays
  (u32 65536 *gs-id*)
  (u32 16 *gs-sb*)
  (u32 32 *gs-in-var* *gs-out-var* *gs-smp-var* *gs-smp-type* *gs-smp-img* *gs-dim-img* *gs-dim-si* *gs-dim-ptr*
          *gs-smp-pre-dim* *gs-smp-pre-flags*)
  (u32 20 *gs-cbank* *gs-cbank-used* *gs-cbank-size*)
  (u32 8 *gs-sto-var* *gs-sto-img*)
  (u32 128 *gs-out-comp*)
  ((unsigned-byte 8) 32 *gs-out-dirty* *gs-smp-pre-seen*)
  ((unsigned-byte 64) 1024 *gs-ckey*)
  (u32 1024 *gs-cid* *gs-const-pool-data* *gs-const-pool-ids*)
  (u64 512 *gs-c64val*)
  (u32 512 *gs-c64cid*)
  (u32 4096 *gs-phi-at*))
(defmacro define-gs-u32s (&rest names)
  `(progn ,@(loop for n in names collect `(defparameter ,n 0))))
(define-gs-u32s *grvspv-why* *grvspv-why-kind* *gs-block* *gs-cn* *gs-c64n* *gs-float* *gs-int64* *gs-float64*
  *gs-ban-srem* *gs-spec-wg* *gs-spec-wg-id* *gs-spec-wg-default* *gs-approx* *gs-phi-n* *gs-words-n*
  *gs-main* *gs-glsl* *gs-t-void* *gs-t-fn* *gs-t-u32* *gs-t-i32* *gs-t-u64* *gs-t-bool* *gs-t-f32* *gs-t-f64*
  *gs-t-v2f32* *gs-t-v3f32* *gs-t-v4f32* *gs-t-v2u32* *gs-t-v3u32* *gs-t-v4u32* *gs-t-v4i32* *gs-t-pair*
  *gs-p-sb-u32* *gs-p-uni-u32* *gs-p-uni-v4f32* *gs-p-uni-f32*
  *gs-p-in-v3u32* *gs-p-in-v4f32* *gs-p-in-v2f32* *gs-p-in-bool* *gs-p-in-u32* *gs-p-out-v4f32* *gs-p-out-f32* *gs-p-img-u32*
  *gs-params* *gs-wgid* *gs-lid* *gs-gid* *gs-sg-lid* *gs-harness-sb* *gs-p-harness-u32* *gs-clip-var* *gs-use-iface* *gs-harness* *gs-allow-fpow*
  *gs-denorm* *gs-spvxl* *gs-fma* *gs-cap-fma* *gs-cap-subgroup* *gs-cap-quad* *gs-relaxed* *gs-reconverge* *gs-sb-clamp* *gs-cbank-range*
  *gs-depth-out* *gs-clip-cap* *gs-demote* *gs-cap-1d* *gs-cap-cube-arr* *gs-cap-query* *gs-cap-ext-img* *gs-last-deriv*
  *gs-sb-readonly* *gs-sb-flat* *gs-const-pool-words* *gs-priv-words* *gs-pool-var* *gs-priv-var* *gs-p-priv-u32*
  *gs-raster-mem-bits* *gs-rmem-img* *gs-rmem-var* *gs-rout-img* *gs-rout-var*
  *gs-color-in-var* *gs-color-in-img* *gs-img-set* *gs-lds-dwords* *gs-lds-var* *gs-p-wg-u32*
  *gs-local-x* *gs-local-y* *gs-local-z* *gs-origin-bottom*)
(defparameter *gs-stage* (gfx-code shade-stage compute) "current stage (shade-stage code)")
(defparameter *gs-nan-preserve* 1 "1: emit SignedZeroInfNanPreserve for f32 when *GS-FLOAT* is 1")
(defparameter *gs-denorm-preserve* 1 "1: emit DenormPreserve for f32 when *GS-FLOAT* is 1")
(defparameter *gs-img-base* 20 "first binding number of 4-component typed storage images")
(defparameter *gs-cbank-set* 1 "descriptor set for constant bank Uniform blocks")

(defun gs-refuse (why kind)
  "refuse the graph: WHY (header), the kind KIND; the first reason is kept"
  (declare (type u32 why kind))
  (when (= *grvspv-why* 0) (setq *grvspv-why* why *grvspv-why-kind* kind))
  nil)

;;; ---- values, constants, types

(defun gs-val (x)
  "node X's id (5 when it has none: an operand not written)"
  (declare (type u32 x))
  (let ((id (aref *gs-id* x)))
    (declare (type u32 id))
    (when (= id 0) (gs-refuse 5 (aref *grv-kind* x)))
    id))

(defun gs-const (code bits)
  "the id of the constant BITS of kind CODE (0 u32, 1 bool, 2 f32), made once"
  (declare (type u32 code bits))
  (let ((key (logior (ash code 32) bits)) (h (logand (wrap 32 (* (logxor bits (* code 40503)) 2654435761)) 1023)))
    (declare (type (unsigned-byte 64) key) (type u32 h))
    (loop
      (when (= (aref *gs-cid* h) 0) (return))
      (when (= (aref *gs-ckey* h) key) (return-from gs-const (aref *gs-cid* h)))
      (setq h (logand (+ h 1) 1023)))
    (when (>= *gs-cn* (- +gs-consts+ 1))
      (gs-refuse 4 0)
      (return-from gs-const 0))
    (let ((id (cond ((= code 0) (isa.spirv:spv-op *gs-m* isa.spirv::OpConstant *gs-t-u32* :new bits))
                    ((= code 2) (isa.spirv:spv-op *gs-m* isa.spirv::OpConstant *gs-t-f32* :new bits))
                    ((= bits 0) (isa.spirv:spv-op *gs-m* isa.spirv::OpConstantFalse *gs-t-bool* :new))
                    (t (isa.spirv:spv-op *gs-m* isa.spirv::OpConstantTrue *gs-t-bool* :new)))))
      (declare (type u32 id))
      (setf (aref *gs-ckey* h) key (aref *gs-cid* h) id)
      (setq *gs-cn* (+ *gs-cn* 1))
      id)))

(defun gs-u32 (v) (declare (type u32 v)) (gs-const 0 v))

(defun gs-u64-type ()
  "64-bit unsigned integer SPIR-V type id, marking Int64 capability use"
  (when (= *gs-t-u64* 0)
    (setq *gs-int64* 1 *gs-t-u64* (isa.spirv:spv-op *gs-m* isa.spirv::OpTypeInt :new 64 0)))
  *gs-t-u64*)

(defun gs-f64-type ()
  "64-bit float SPIR-V type id, marking Float64 capability use"
  (when (= *gs-t-f64* 0)
    (setq *gs-float64* 1 *gs-t-f64* (isa.spirv:spv-op *gs-m* isa.spirv::OpTypeFloat :new 64)))
  *gs-t-f64*)

(defun gs-const64 (v)
  "the id of the 64-bit integer constant V, made once"
  (declare (type u64 v))
  (let ((t64 (gs-u64-type))
        (h (logand (wrap 32 (* (logxor (wrap 32 v) (wrap 32 (ash v -32))) 2654435761)) 511)))
    (declare (type u32 t64 h))
    (loop
      (when (= (aref *gs-c64cid* h) 0) (return))
      (when (= (aref *gs-c64val* h) v) (return-from gs-const64 (aref *gs-c64cid* h)))
      (setq h (logand (+ h 1) 511)))
    (when (>= *gs-c64n* 511)
      (gs-refuse 4 0)
      (return-from gs-const64 0))
    (let ((id (isa.spirv:spv-op *gs-m* isa.spirv::OpConstant t64 :new (:u64 v))))
      (declare (type u32 id))
      (setf (aref *gs-c64val* h) v (aref *gs-c64cid* h) id)
      (setq *gs-c64n* (+ *gs-c64n* 1))
      id)))

(defun gs-bitcast (type id)
  (declare (type u32 type id))
  (isa.spirv:spv-op *gs-m* isa.spirv::OpBitcast type :new id))

(defun gs-exact (id)
  "ID's instruction decorated NoContraction (no fusing, no reassociation by the driver) -> ID"
  (declare (type u32 id))
  (isa.spirv:spv-op *gs-m* isa.spirv::OpDecorate id 'isa.spirv::NoContraction)
  id)

(defun gs-canon-nan (id mag inf qnan)
  "the u32 ID with a NaN (ID & MAG above INF) made QNAN: the kit's quiet NaN of its format"
  (declare (type u32 id mag inf qnan))
  (let* ((a (isa.spirv:spv-op *gs-m* isa.spirv::OpBitwiseAnd *gs-t-u32* :new id (gs-u32 mag)))
         (nan (isa.spirv:spv-op *gs-m* isa.spirv::OpUGreaterThan *gs-t-bool* :new a (gs-u32 inf))))
    (declare (type u32 a nan))
    (isa.spirv:spv-op *gs-m* isa.spirv::OpSelect *gs-t-u32* :new nan (gs-u32 qnan) id)))

(defmacro define-gs-types (&rest specs)
  `(progn ,@(loop for (fn var op . args) in specs
                  collect `(defun ,fn ()
                             (when (= ,var 0) (setq ,var (isa.spirv:spv-op *gs-m* ,op :new ,@args)))
                             ,var))))
(define-gs-types
  (gs-i32-type *gs-t-i32* isa.spirv::OpTypeInt 32 1)
  (gs-v2f32 *gs-t-v2f32* isa.spirv::OpTypeVector *gs-t-f32* 2)
  (gs-v3f32 *gs-t-v3f32* isa.spirv::OpTypeVector *gs-t-f32* 3)
  (gs-v4f32 *gs-t-v4f32* isa.spirv::OpTypeVector *gs-t-f32* 4)
  (gs-v2u32 *gs-t-v2u32* isa.spirv::OpTypeVector *gs-t-u32* 2)
  (gs-v3u32 *gs-t-v3u32* isa.spirv::OpTypeVector *gs-t-u32* 3)
  (gs-v4u32 *gs-t-v4u32* isa.spirv::OpTypeVector *gs-t-u32* 4)
  (gs-v4i32 *gs-t-v4i32* isa.spirv::OpTypeVector (gs-i32-type) 4)
  (gs-p-in-v4f32 *gs-p-in-v4f32* isa.spirv::OpTypePointer 'isa.spirv::Input (gs-v4f32))
  (gs-p-in-v2f32 *gs-p-in-v2f32* isa.spirv::OpTypePointer 'isa.spirv::Input (gs-v2f32))
  (gs-p-in-bool *gs-p-in-bool* isa.spirv::OpTypePointer 'isa.spirv::Input *gs-t-bool*)
  (gs-p-in-u32 *gs-p-in-u32* isa.spirv::OpTypePointer 'isa.spirv::Input *gs-t-u32*)
  (gs-p-out-v4f32 *gs-p-out-v4f32* isa.spirv::OpTypePointer 'isa.spirv::Output (gs-v4f32))
  (gs-p-out-f32 *gs-p-out-f32* isa.spirv::OpTypePointer 'isa.spirv::Output *gs-t-f32*)
  (gs-p-uni-v4f32 *gs-p-uni-v4f32* isa.spirv::OpTypePointer 'isa.spirv::Uniform (gs-v4f32))
  (gs-p-uni-f32 *gs-p-uni-f32* isa.spirv::OpTypePointer 'isa.spirv::Uniform *gs-t-f32*)
  (gs-p-priv-u32 *gs-p-priv-u32* isa.spirv::OpTypePointer 'isa.spirv::Private *gs-t-u32*)
  (gs-p-img-u32 *gs-p-img-u32* isa.spirv::OpTypePointer 'isa.spirv::Image *gs-t-u32*))

(defun gs-mulhi (signed a b)
  "the high word of A * B (SIGNED 1: OpSMulExtended, else OpUMulExtended)"
  (declare (type u32 signed a b))
  (when (= *gs-t-pair* 0)
    (setq *gs-t-pair* (isa.spirv:spv-op *gs-m* isa.spirv::OpTypeStruct :new *gs-t-u32* *gs-t-u32*)))
  (let ((r (if (= signed 1)
               (isa.spirv:spv-op *gs-m* isa.spirv::OpSMulExtended *gs-t-pair* :new a b)
               (isa.spirv:spv-op *gs-m* isa.spirv::OpUMulExtended *gs-t-pair* :new a b))))
    (declare (type u32 r))
    (isa.spirv:spv-op *gs-m* isa.spirv::OpCompositeExtract *gs-t-u32* :new r 1)))

(defmacro gs-glsl-op (name)
  "the GLSL.std.450 opcode of NAME, resolved at macro-expansion time"
  (isa.spirv::spvi-opcode (isa.spirv::spv-find-inst name "GLSL.std.450")))

(defun gs-unpack-half (u)
  "the f32 of U's low 16 bits as a binary16 (UnpackHalf2x16's first component)"
  (declare (type u32 u))
  (setq *gs-float* 1)
  (let ((v (isa.spirv:spv-op *gs-m* isa.spirv::OpExtInst (gs-v2f32) :new *gs-glsl*
                             (gs-glsl-op "UnpackHalf2x16") u)))
    (declare (type u32 v))
    (isa.spirv:spv-op *gs-m* isa.spirv::OpCompositeExtract *gs-t-f32* :new v 0)))

(defun gs-pack-half (x)
  "the binary16 of the f32 X in the low 16 bits (PackHalf2x16 of X and 0)"
  (declare (type u32 x))
  (setq *gs-float* 1)
  (let ((v (isa.spirv:spv-op *gs-m* isa.spirv::OpCompositeConstruct (gs-v2f32) :new x (gs-const 2 0))))
    (declare (type u32 v))
    (isa.spirv:spv-op *gs-m* isa.spirv::OpExtInst *gs-t-u32* :new *gs-glsl*
                      (gs-glsl-op "PackHalf2x16") v)))

;;; ---- the interface: storage buffers, parameters, ids

(declaim (type u32 *gs-sb-set* *gs-sb-base*))
(defparameter *gs-sb-set* 2 "the descriptor set of the storage buffers")
(defparameter *gs-sb-base* 0 "binding B's binding number less B: a host's layout may put the buffers after others")

(defun gs-binding (b)
  "binding B's storage buffer (set *GS-SB-SET*, binding *GS-SB-BASE* + B), made at its first use; 0 past +GS-BINDINGS+"
  (declare (type u32 b))
  (when (>= b +gs-bindings+)
    (gs-refuse 3 b)
    (return-from gs-binding 0))
  (when (= (aref *gs-sb* b) 0)
    (let* ((m *gs-m*)
           (sc (if (= *gs-spvxl* 1) (isa.spirv::spv-enum StorageClass Uniform) (isa.spirv::spv-enum StorageClass StorageBuffer)))
           (dset (if (and (= *gs-spvxl* 1) (= b 0)) 2 *gs-sb-set*))
           (dbind (cond ((and (= *gs-spvxl* 1) (= b 0)) 0)
                        ((or (= *gs-sb-flat* 1) (= *gs-spvxl* 1)) *gs-sb-base*)
                        (t (+ *gs-sb-base* b))))
           (ro (and (= *gs-sb-readonly* 1) (not (and (= *gs-spvxl* 1) (= b 0)))))
           (rt (isa.spirv:spv-op m isa.spirv::OpTypeRuntimeArray :new *gs-t-u32*))
           (st (isa.spirv:spv-op m isa.spirv::OpTypeStruct :new rt))
           (p (isa.spirv:spv-op m isa.spirv::OpTypePointer :new sc st))
           (v (isa.spirv:spv-op-in m :types isa.spirv::OpVariable p :new sc)))
      (declare (type u32 sc dset dbind rt st p v))
      (isa.spirv:spv-op m isa.spirv::OpDecorate rt 'isa.spirv::ArrayStride 4)
      (isa.spirv:spv-op m isa.spirv::OpMemberDecorate st 0 'isa.spirv::Offset 0)
      (when ro (isa.spirv:spv-op m isa.spirv::OpMemberDecorate st 0 'isa.spirv::NonWritable))
      (isa.spirv:spv-op m isa.spirv::OpDecorate st (if (= *gs-spvxl* 1) (isa.spirv::spv-enum Decoration BufferBlock) (isa.spirv::spv-enum Decoration Block)))
      (isa.spirv:spv-op m isa.spirv::OpDecorate v 'isa.spirv::DescriptorSet dset)
      (isa.spirv:spv-op m isa.spirv::OpDecorate v 'isa.spirv::Binding dbind)
      (when (= *gs-p-sb-u32* 0)
        (setq *gs-p-sb-u32* (isa.spirv:spv-op m isa.spirv::OpTypePointer :new sc *gs-t-u32*)))
      (setf (aref *gs-sb* b) v)))
  (aref *gs-sb* b))

(defun gs-const-pool-var ()
  "Private u32[*GS-CONST-POOL-WORDS*] initialized from *GS-CONST-POOL-DATA*"
  (when (= *gs-pool-var* 0)
    (let* ((m *gs-m*) (n *gs-const-pool-words*)
           (ar (isa.spirv:spv-op m isa.spirv::OpTypeArray :new *gs-t-u32* (gs-u32 n)))
           (pt (isa.spirv:spv-op m isa.spirv::OpTypePointer :new 'isa.spirv::Private ar))
           (cid (isa.spirv::spv-id m)))
      (declare (type u32 n ar pt cid))
      (dotimes (k n) (setf (aref *gs-const-pool-ids* k) (gs-u32 (aref *gs-const-pool-data* k))))
      (let ((at (isa.spirv:spv-open m :types isa.spirv::OpConstantComposite)))
        (declare (type u32 at))
        (isa.spirv::spv-put m :types ar)
        (isa.spirv::spv-put m :types cid)
        (dotimes (k n) (isa.spirv::spv-put m :types (aref *gs-const-pool-ids* k)))
        (isa.spirv:spv-close m :types at))
      (setq *gs-pool-var* (isa.spirv:spv-op-in m :types isa.spirv::OpVariable pt :new 'isa.spirv::Private cid))))
  *gs-pool-var*)

(defun gs-priv-var ()
  "zero-initialized Private u32[*GS-PRIV-WORDS*] for per-invocation scratch"
  (when (= *gs-priv-var* 0)
    (let* ((m *gs-m*)
           (ar (isa.spirv:spv-op m isa.spirv::OpTypeArray :new *gs-t-u32* (gs-u32 *gs-priv-words*)))
           (pt (isa.spirv:spv-op m isa.spirv::OpTypePointer :new 'isa.spirv::Private ar))
           (z (isa.spirv:spv-op m isa.spirv::OpConstantNull ar :new)))
      (declare (type u32 ar pt z))
      (setq *gs-priv-var* (isa.spirv:spv-op-in m :types isa.spirv::OpVariable pt :new 'isa.spirv::Private z))))
  *gs-priv-var*)

(defun gs-word-ptr (b a)
  "a pointer to the dword at byte address id A of binding B"
  (declare (type u32 b a))
  (cond ((and (= b 2) (> *gs-const-pool-words* 0))
         (isa.spirv:spv-op *gs-m* isa.spirv::OpAccessChain (gs-p-priv-u32) :new (gs-const-pool-var)
                           (isa.spirv:spv-op *gs-m* isa.spirv::OpShiftRightLogical *gs-t-u32* :new a (gs-u32 2))))
        ((and (= b 3) (> *gs-priv-words* 0))
         (isa.spirv:spv-op *gs-m* isa.spirv::OpAccessChain (gs-p-priv-u32) :new (gs-priv-var)
                           (isa.spirv:spv-op *gs-m* isa.spirv::OpShiftRightLogical *gs-t-u32* :new a (gs-u32 2))))
        (t (let ((v (gs-binding b)))
             (declare (type u32 v))
             (if (= v 0)
                 0
                 (isa.spirv:spv-op *gs-m* isa.spirv::OpAccessChain *gs-p-sb-u32* :new v (gs-u32 0)
                                   (isa.spirv:spv-op *gs-m* isa.spirv::OpShiftRightLogical *gs-t-u32* :new a (gs-u32 2))))))))

(defun gs-param (k)
  "parameter word K: flat SSBO header word K-1 when *GS-SB-FLAT* /= 0, else Uniform block set 1 binding 0"
  (declare (type u32 k))
  (let ((m *gs-m*))
    (when (/= *gs-sb-flat* 0)
      (when (= k 0) (return-from gs-param (gs-u32 0)))
      (let* ((sb (gs-binding 1))
             (ptr (isa.spirv:spv-op m isa.spirv::OpAccessChain *gs-p-sb-u32* :new sb (gs-u32 0) (gs-u32 (- k 1)))))
        (declare (type u32 sb ptr))
        (return-from gs-param (isa.spirv:spv-op m isa.spirv::OpLoad *gs-t-u32* :new ptr))))
    (when (= (aref *gs-cbank-used* 0) 1)
      (let* ((v (gs-cbank-var 0))
             (ptr (isa.spirv:spv-op m isa.spirv::OpAccessChain (gs-p-uni-f32) :new v (gs-u32 0)
                                    (gs-u32 (logand (ash k -2) 3)) (gs-u32 (logand k 3)))))
        (declare (type u32 v ptr))
        (return-from gs-param (gs-bitcast *gs-t-u32* (isa.spirv:spv-op m isa.spirv::OpLoad *gs-t-f32* :new ptr)))))
    (when (= *gs-params* 0)
      (let* ((v4 (isa.spirv:spv-op m isa.spirv::OpTypeVector :new *gs-t-u32* 4))
             (ar (isa.spirv:spv-op m isa.spirv::OpTypeArray :new v4 (gs-u32 4)))
             (st (isa.spirv:spv-op m isa.spirv::OpTypeStruct :new ar))
             (p (isa.spirv:spv-op m isa.spirv::OpTypePointer :new 'isa.spirv::Uniform st)))
        (declare (type u32 v4 ar st p))
        (isa.spirv:spv-op m isa.spirv::OpDecorate ar 'isa.spirv::ArrayStride 16)
        (isa.spirv:spv-op m isa.spirv::OpMemberDecorate st 0 'isa.spirv::Offset 0)
        (isa.spirv:spv-op m isa.spirv::OpDecorate st 'isa.spirv::Block)
        (setq *gs-params* (isa.spirv:spv-op-in m :types isa.spirv::OpVariable p :new 'isa.spirv::Uniform)
              *gs-p-uni-u32* (isa.spirv:spv-op m isa.spirv::OpTypePointer :new 'isa.spirv::Uniform *gs-t-u32*))
        (isa.spirv:spv-op m isa.spirv::OpDecorate *gs-params* 'isa.spirv::DescriptorSet 1)
        (isa.spirv:spv-op m isa.spirv::OpDecorate *gs-params* 'isa.spirv::Binding 0)))
    (isa.spirv:spv-op m isa.spirv::OpLoad *gs-t-u32* :new
                      (isa.spirv:spv-op m isa.spirv::OpAccessChain *gs-p-uni-u32* :new *gs-params* (gs-u32 0)
                                        (gs-u32 (logand (ash k -2) 3)) (gs-u32 (logand k 3))))))

;;; ---- graphics interface: inputs, outputs, constant banks, textures, kill

(defun gs-harness-ptr (word-off)
  "pointer to dword (256 * GlobalInvocationId.x + WORD-OFF) in SSBO set 2 binding 0 (compute harness)"
  (declare (type u32 word-off))
  (let ((m *gs-m*))
    (when (= *gs-harness-sb* 0)
      (let* ((sc (if (= *gs-spvxl* 1) (isa.spirv::spv-enum StorageClass Uniform) (isa.spirv::spv-enum StorageClass StorageBuffer)))
             (rt (isa.spirv:spv-op m isa.spirv::OpTypeRuntimeArray :new *gs-t-u32*))
             (st (isa.spirv:spv-op m isa.spirv::OpTypeStruct :new rt))
             (p (isa.spirv:spv-op m isa.spirv::OpTypePointer :new sc st))
             (v (isa.spirv:spv-op-in m :types isa.spirv::OpVariable p :new sc)))
        (declare (type u32 sc rt st p v))
        (isa.spirv:spv-op m isa.spirv::OpDecorate rt 'isa.spirv::ArrayStride 4)
        (isa.spirv:spv-op m isa.spirv::OpMemberDecorate st 0 'isa.spirv::Offset 0)
        (isa.spirv:spv-op m isa.spirv::OpDecorate st (if (= *gs-spvxl* 1) (isa.spirv::spv-enum Decoration BufferBlock) (isa.spirv::spv-enum Decoration Block)))
        (isa.spirv:spv-op m isa.spirv::OpDecorate v 'isa.spirv::DescriptorSet 2)
        (isa.spirv:spv-op m isa.spirv::OpDecorate v 'isa.spirv::Binding 0)
        (setq *gs-harness-sb* v
              *gs-p-harness-u32* (isa.spirv:spv-op m isa.spirv::OpTypePointer :new sc *gs-t-u32*))))
    (when (= *gs-gid* 0)
      (when (= *gs-p-in-v3u32* 0)
        (setq *gs-p-in-v3u32* (isa.spirv:spv-op m isa.spirv::OpTypePointer :new 'isa.spirv::Input (gs-v3u32))))
      (setq *gs-gid* (isa.spirv:spv-op-in m :types isa.spirv::OpVariable *gs-p-in-v3u32* :new 'isa.spirv::Input))
      (isa.spirv:spv-op m isa.spirv::OpDecorate *gs-gid* 'isa.spirv::BuiltIn 'isa.spirv::GlobalInvocationId))
    (let* ((g (isa.spirv:spv-op m isa.spirv::OpCompositeExtract *gs-t-u32* :new
                                (isa.spirv:spv-op m isa.spirv::OpLoad (gs-v3u32) :new *gs-gid*) 0))
           (base (isa.spirv:spv-op m isa.spirv::OpShiftLeftLogical *gs-t-u32* :new g (gs-u32 8)))
           (idx (isa.spirv:spv-op m isa.spirv::OpIAdd *gs-t-u32* :new base (gs-u32 word-off))))
      (declare (type u32 g base idx))
      (isa.spirv:spv-op m isa.spirv::OpAccessChain *gs-p-harness-u32* :new *gs-harness-sb* (gs-u32 0) idx))))

(defun gs-cbank-var (b)
  "Uniform OpVariable for constant bank B (set *GS-CBANK-SET*, binding B: struct { vec4 c[N]; })"
  (declare (type u32 b))
  (when (>= b 20) (gs-refuse 3 b) (return-from gs-cbank-var 0))
  (when (= (aref *gs-cbank* b) 0)
    (let* ((m *gs-m*)
           (n (if (> *gs-cbank-range* 0) (max 1 (ash *gs-cbank-range* -4)) (max 1 (aref *gs-cbank-size* b))))
           (ar (isa.spirv:spv-op m isa.spirv::OpTypeArray :new (gs-v4f32) (gs-u32 n)))
           (st (isa.spirv:spv-op m isa.spirv::OpTypeStruct :new ar))
           (p (isa.spirv:spv-op m isa.spirv::OpTypePointer :new 'isa.spirv::Uniform st))
           (v (isa.spirv:spv-op-in m :types isa.spirv::OpVariable p :new 'isa.spirv::Uniform)))
      (declare (type u32 n ar st p v))
      (isa.spirv:spv-op m isa.spirv::OpDecorate ar 'isa.spirv::ArrayStride 16)
      (isa.spirv:spv-op m isa.spirv::OpMemberDecorate st 0 'isa.spirv::Offset 0)
      (isa.spirv:spv-op m isa.spirv::OpDecorate st 'isa.spirv::Block)
      (isa.spirv:spv-op m isa.spirv::OpDecorate v 'isa.spirv::DescriptorSet *gs-cbank-set*)
      (isa.spirv:spv-op m isa.spirv::OpDecorate v 'isa.spirv::Binding b)
      (setf (aref *gs-cbank* b) v)))
  (aref *gs-cbank* b))

(defun gs-cbank (x)
  "lower cbank node X (bank IMM, dword index arg 0) -> u32 bits in *GS-ID*"
  (declare (type u32 x))
  (let* ((m *gs-m*) (b (grv-imm-of x)) (idx-node (grv-arg-of x 0)) (var (gs-cbank-var b)))
    (declare (type u32 b idx-node var))
    (when (= var 0) (return-from gs-cbank nil))
    (if (= (aref *grv-kind* idx-node) (grv-kind "const"))
        (let* ((imm (grv-imm-of idx-node)) (row (ash imm -2)) (comp (logand imm 3))
               (ptr (isa.spirv:spv-op m isa.spirv::OpAccessChain (gs-p-uni-f32) :new var (gs-u32 0)
                                      (gs-u32 row) (gs-u32 comp)))
               (fv (isa.spirv:spv-op m isa.spirv::OpLoad *gs-t-f32* :new ptr)))
          (declare (type u32 imm row comp ptr fv))
          (setf (aref *gs-id* x) (gs-bitcast *gs-t-u32* fv)))
        (let* ((idx (gs-val idx-node))
               (row (isa.spirv:spv-op m isa.spirv::OpShiftRightLogical *gs-t-u32* :new idx (gs-u32 2)))
               (comp (isa.spirv:spv-op m isa.spirv::OpBitwiseAnd *gs-t-u32* :new idx (gs-u32 3)))
               (ptr (isa.spirv:spv-op m isa.spirv::OpAccessChain (gs-p-uni-v4f32) :new var (gs-u32 0) row))
               (vec (isa.spirv:spv-op m isa.spirv::OpLoad (gs-v4f32) :new ptr))
               (fv (isa.spirv:spv-op m isa.spirv::OpVectorExtractDynamic *gs-t-f32* :new vec comp)))
          (declare (type u32 idx row comp ptr vec fv))
          (setf (aref *gs-id* x) (gs-bitcast *gs-t-u32* fv)))))
  nil)

(defun gs-decorate-slot (var kind idx interp)
  (declare (type u32 var kind idx interp))
  (let ((m *gs-m*))
    (macrolet ((bi (&rest pairs)
                 `(cond ,@(loop for (s b) in pairs collect `((= kind (gfx-code shade-slot ,s)) (isa.spirv:spv-op m isa.spirv::OpDecorate var 'isa.spirv::BuiltIn ',b)))
                        (t (isa.spirv:spv-op m isa.spirv::OpDecorate var 'isa.spirv::Location idx)
                           (when (= interp (gfx-code shade-interp flat)) (isa.spirv:spv-op m isa.spirv::OpDecorate var 'isa.spirv::Flat))
                           (when (= interp (gfx-code shade-interp noperspective)) (isa.spirv:spv-op m isa.spirv::OpDecorate var 'isa.spirv::NoPerspective))))))
      (bi (position isa.spirv::Position) (point-size isa.spirv::PointSize) (frag-coord isa.spirv::FragCoord)
          (front-facing isa.spirv::FrontFacing) (vertex-id isa.spirv::VertexIndex) (instance-id isa.spirv::InstanceIndex)
          (point-coord isa.spirv::PointCoord) (depth isa.spirv::FragDepth))))
  nil)

(defun gs-in-var (slot)
  "lazily declare Input OpVariable for slot SLOT according to *GS-IFACE*"
  (declare (type u32 slot))
  (let* ((f *gs-iface*) (kind (aref (sif-in-kind f) slot)))
    (declare (type u32 kind))
    (when (= (aref *gs-in-var* slot) 0)
      (let* ((m *gs-m*)
             (ty (cond ((= kind (gfx-code shade-slot front-facing)) (gs-p-in-bool))
                       ((or (= kind (gfx-code shade-slot vertex-id)) (= kind (gfx-code shade-slot instance-id)))
                        (gs-p-in-u32))
                       ((= kind (gfx-code shade-slot point-coord)) (gs-p-in-v2f32))
                       (t (gs-p-in-v4f32))))
             (v (isa.spirv:spv-op-in m :types isa.spirv::OpVariable ty :new 'isa.spirv::Input)))
        (declare (type u32 ty v))
        (gs-decorate-slot v kind (aref (sif-in-index f) slot) (aref (sif-in-interp f) slot))
        (setf (aref *gs-in-var* slot) v)))
    (setf (sif-in-used f) (logior (sif-in-used f) (ash 1 slot)))
    (aref *gs-in-var* slot)))

(defun gs-input (x)
  "lower input node X (imm = 4*slot + comp) -> u32 bits in *GS-ID*"
  (declare (type u32 x))
  (let* ((m *gs-m*) (imm (grv-imm-of x)) (slot (ash imm -2)) (comp (logand imm 3)))
    (declare (type u32 imm slot comp))
    (when (= *gs-stage* (gfx-code shade-stage compute)) (return-from gs-input (gs-refuse 2 (aref *grv-kind* x))))
    (when (>= slot 32) (return-from gs-input (gs-refuse 3 slot)))
    (when (= *gs-harness* 1)
      (setf (sif-in-used *gs-iface*) (logior (sif-in-used *gs-iface*) (ash 1 slot))
            (aref *gs-id* x) (isa.spirv:spv-op m isa.spirv::OpLoad *gs-t-u32* :new (gs-harness-ptr imm)))
      (return-from gs-input nil))
    (let ((kind (aref (sif-in-kind *gs-iface*) slot)))
      (declare (type u32 kind))
      (when (or (and (/= *gs-stage* (gfx-code shade-stage fragment))
                     (or (= kind (gfx-code shade-slot frag-coord)) (= kind (gfx-code shade-slot front-facing)) (= kind (gfx-code shade-slot point-coord))))
                (and (/= *gs-stage* (gfx-code shade-stage vertex))
                     (or (= kind (gfx-code shade-slot vertex-id)) (= kind (gfx-code shade-slot instance-id)))))
        (return-from gs-input (gs-refuse 2 (aref *grv-kind* x))))
      (when (= kind (gfx-code shade-slot none)) (setf (aref *gs-id* x) (gs-u32 0)) (return-from gs-input nil))
      (when (= kind (gfx-code shade-slot y-direction)) (setf (aref *gs-id* x) (gs-u32 (if (= *gs-origin-bottom* 1) #xBF800000 #x3F800000))) (return-from gs-input nil))
      (when (= kind (gfx-code shade-slot color))
        (when (/= *gs-stage* (gfx-code shade-stage fragment)) (return-from gs-input (gs-refuse 2 (aref *grv-kind* x))))
        (when (= *gs-color-in-var* 0)
          (let* ((img (isa.spirv:spv-op m isa.spirv::OpTypeImage :new *gs-t-f32* (isa.spirv::spv-enum Dim SubpassData) 0 0 0 2 'isa.spirv::Unknown))
                 (ptr (isa.spirv:spv-op m isa.spirv::OpTypePointer :new 'isa.spirv::UniformConstant img))
                 (var (isa.spirv::spv-op-in m :types isa.spirv::OpVariable ptr :new 'isa.spirv::UniformConstant)))
            (declare (type u32 img ptr var))
            (isa.spirv:spv-op m isa.spirv::OpCapability 'isa.spirv::InputAttachment)
            (isa.spirv:spv-op m isa.spirv::OpDecorate var 'isa.spirv::DescriptorSet 0)
            (isa.spirv:spv-op m isa.spirv::OpDecorate var 'isa.spirv::Binding 20)
            (isa.spirv:spv-op m isa.spirv::OpDecorate var 'isa.spirv::InputAttachmentIndex 0)
            (setq *gs-color-in-img* img *gs-color-in-var* var)
            (setf (sif-reads-color *gs-iface*) 1)))
        (let* ((z (gs-u32 0)) (coord (isa.spirv:spv-op m isa.spirv::OpConstantComposite (gs-v2u32) :new z z))
               (im (isa.spirv:spv-op m isa.spirv::OpLoad *gs-color-in-img* :new *gs-color-in-var*))
               (v4 (isa.spirv:spv-op m isa.spirv::OpImageRead (gs-v4f32) :new im coord)))
          (declare (type u32 z coord im v4))
          (setq *gs-float* 1)
          (setf (aref *gs-id* x) (gs-bitcast *gs-t-u32* (isa.spirv:spv-op m isa.spirv::OpCompositeExtract *gs-t-f32* :new v4 comp))))
        (return-from gs-input nil))
      (let ((var (gs-in-var slot)))
        (declare (type u32 var))
        (setf (aref *gs-id* x)
              (cond ((= kind (gfx-code shade-slot front-facing))
                     (isa.spirv:spv-op m isa.spirv::OpSelect *gs-t-u32* :new (isa.spirv:spv-op m isa.spirv::OpLoad *gs-t-bool* :new var)
                                       (gs-u32 #x3F800000) (gs-u32 #xBF800000)))
                    ((or (= kind (gfx-code shade-slot vertex-id)) (= kind (gfx-code shade-slot instance-id)))
                     (isa.spirv:spv-op m isa.spirv::OpLoad *gs-t-u32* :new var))
                    ((= kind (gfx-code shade-slot point-coord))
                     (cond ((< comp 2) (gs-bitcast *gs-t-u32* (isa.spirv:spv-op m isa.spirv::OpCompositeExtract *gs-t-f32* :new (isa.spirv:spv-op m isa.spirv::OpLoad (gs-v2f32) :new var) comp)))
                           ((= comp 2) (gs-u32 0)) (t (gs-u32 #x3F800000))))
                    (t (gs-bitcast *gs-t-u32* (isa.spirv:spv-op m isa.spirv::OpCompositeExtract *gs-t-f32* :new (isa.spirv:spv-op m isa.spirv::OpLoad (gs-v4f32) :new var) comp))))))))
  nil)

(defun gs-clip-var ()
  "shared Output float[N] (at least 6) BuiltIn ClipDistance variable"
  (when (= *gs-clip-var* 0)
    (let ((m *gs-m*) (f *gs-iface*) (n 6))
      (declare (type u32 n))
      (dotimes (s 32)
        (when (= (aref (sif-out-kind f) s) (gfx-code shade-slot clip-distance))
          (let ((need (+ 1 (aref (sif-out-index f) s))))
            (declare (type u32 need))
            (when (> need n) (setq n need)))))
      (let* ((ar (isa.spirv:spv-op m isa.spirv::OpTypeArray :new *gs-t-f32* (gs-u32 n)))
             (p (isa.spirv:spv-op m isa.spirv::OpTypePointer :new 'isa.spirv::Output ar))
             (v (isa.spirv:spv-op-in m :types isa.spirv::OpVariable p :new 'isa.spirv::Output)))
        (declare (type u32 ar p v))
        (isa.spirv:spv-op m isa.spirv::OpDecorate v 'isa.spirv::BuiltIn 'isa.spirv::ClipDistance)
        (setq *gs-clip-var* v *gs-clip-cap* 1))))
  *gs-clip-var*)

(defun gs-out-var (slot)
  "lazily declare Output OpVariable for slot SLOT according to *GS-IFACE*"
  (declare (type u32 slot))
  (let* ((f *gs-iface*) (kind (aref (sif-out-kind f) slot)))
    (declare (type u32 kind))
    (when (= (aref *gs-out-var* slot) 0)
      (let ((v (if (= kind (gfx-code shade-slot clip-distance))
                   (gs-clip-var)
                   (let* ((scalar (or (= kind (gfx-code shade-slot point-size)) (= kind (gfx-code shade-slot depth))))
                          (ty (if scalar (gs-p-out-f32) (gs-p-out-v4f32)))
                          (nv (isa.spirv:spv-op-in *gs-m* :types isa.spirv::OpVariable ty :new 'isa.spirv::Output)))
                     (declare (type u32 ty nv))
                     (gs-decorate-slot nv kind (aref (sif-out-index f) slot) 0)
                     (when (= kind (gfx-code shade-slot depth)) (setq *gs-depth-out* 1))
                     nv))))
        (declare (type u32 v))
        (setf (aref *gs-out-var* slot) v)))
    (setf (sif-out-used f) (logior (sif-out-used f) (ash 1 slot)))
    (aref *gs-out-var* slot)))

(defun gs-output (x)
  "lower output node X (imm = 4*slot + comp, value arg 1)"
  (declare (type u32 x))
  (let* ((m *gs-m*) (imm (grv-imm-of x)) (slot (ash imm -2)) (comp (logand imm 3)) (val (gs-val (grv-arg-of x 1))))
    (declare (type u32 imm slot comp val))
    (when (= *gs-stage* (gfx-code shade-stage compute)) (return-from gs-output (gs-refuse 2 (aref *grv-kind* x))))
    (when (>= slot 32) (return-from gs-output (gs-refuse 3 slot)))
    (when (= *gs-harness* 1)
      (setf (sif-out-used *gs-iface*) (logior (sif-out-used *gs-iface*) (ash 1 slot)))
      (isa.spirv:spv-op m isa.spirv::OpStore (gs-harness-ptr (+ 128 imm)) val)
      (return-from gs-output nil))
    (let ((kind (aref (sif-out-kind *gs-iface*) slot)))
      (declare (type u32 kind))
      (when (or (and (/= *gs-stage* (gfx-code shade-stage vertex))
                     (or (= kind (gfx-code shade-slot position)) (= kind (gfx-code shade-slot point-size)) (= kind (gfx-code shade-slot clip-distance))))
                (and (/= *gs-stage* (gfx-code shade-stage fragment)) (= kind (gfx-code shade-slot depth))))
        (return-from gs-output (gs-refuse 2 (aref *grv-kind* x))))
      (when (= kind (gfx-code shade-slot none)) (return-from gs-output nil))
      (let ((var (gs-out-var slot)) (fv (gs-bitcast *gs-t-f32* val)))
        (declare (type u32 var fv))
        (cond ((or (= kind (gfx-code shade-slot point-size)) (= kind (gfx-code shade-slot depth)))
               (when (= comp 0) (isa.spirv:spv-op m isa.spirv::OpStore var fv)))
              ((= kind (gfx-code shade-slot clip-distance))
               (when (= comp 0)
                 (isa.spirv:spv-op m isa.spirv::OpStore (isa.spirv:spv-op m isa.spirv::OpAccessChain (gs-p-out-f32) :new var (gs-u32 (aref (sif-out-index *gs-iface*) slot))) fv)))
              ((= *gs-spvxl* 1)
               (setf (aref *gs-out-comp* (+ (* 4 slot) comp)) fv
                     (aref *gs-out-dirty* slot) 1))
              (t (isa.spirv:spv-op m isa.spirv::OpStore (isa.spirv:spv-op m isa.spirv::OpAccessChain (gs-p-out-f32) :new var (gs-u32 comp)) fv))))))
  nil)

(defun gs-flush-outputs ()
  "Flush buffered vec4 output slots as whole-vector OpStore (required by spvadapt.lisp)."
  (when (= *gs-spvxl* 1)
    (let ((m *gs-m*) (z (gs-const 2 0)))
      (declare (type u32 z))
      (dotimes (slot 32)
        (when (= (aref *gs-out-dirty* slot) 1)
          (let* ((base (* 4 slot))
                 (c0 (if (/= (aref *gs-out-comp* base) 0) (aref *gs-out-comp* base) z))
                 (c1 (if (/= (aref *gs-out-comp* (+ base 1)) 0) (aref *gs-out-comp* (+ base 1)) z))
                 (c2 (if (/= (aref *gs-out-comp* (+ base 2)) 0) (aref *gs-out-comp* (+ base 2)) z))
                 (c3 (if (/= (aref *gs-out-comp* (+ base 3)) 0) (aref *gs-out-comp* (+ base 3)) z))
                 (v4 (isa.spirv:spv-op m isa.spirv::OpCompositeConstruct (gs-v4f32) :new c0 c1 c2 c3)))
            (declare (type u32 base c0 c1 c2 c3 v4))
            (isa.spirv:spv-op m isa.spirv::OpStore (gs-out-var slot) v4))))))
  nil)

(defun gs-kill (x)
  "lower fragment kill node X (pred arg 1)"
  (declare (type u32 x))
  (when (/= *gs-stage* (gfx-code shade-stage fragment)) (gs-refuse 2 (aref *grv-kind* x)) (return-from gs-kill nil))
  (let* ((m *gs-m*) (pnode (grv-arg-of x 1)))
    (declare (type u32 pnode))
    (when (and (= (aref *grv-kind* pnode) (grv-kind "const")) (= (grv-imm-of pnode) 0)) (return-from gs-kill nil))
    (let ((pred (gs-val pnode)) (lk (isa.spirv::spv-id m)) (lm (isa.spirv::spv-id m)))
      (declare (type u32 pred lk lm))
      (setf (sif-kills *gs-iface*) 1)
      (isa.spirv:spv-op m isa.spirv::OpSelectionMerge lm 'isa.spirv::None)
      (isa.spirv:spv-op m isa.spirv::OpBranchConditional pred lk lm)
      (gs-label lk)
      (cond ((= *gs-harness* 1)
             (dotimes (c 4) (isa.spirv:spv-op m isa.spirv::OpStore (gs-harness-ptr (+ 252 c)) (gs-u32 #x3F800000)))
             (gs-branch lm))
            ((> *gs-last-deriv* x)
             (setq *gs-demote* 1)
             (isa.spirv:spv-op m isa.spirv::OpDemoteToHelperInvocation)
             (gs-branch lm))
            (t (isa.spirv:spv-op m isa.spirv::OpKill)))
      (gs-label lm)))
  nil)

(defun gs-sampler (unit dim shadow arrayed ms)
  "combined image sampler variable for texture UNIT (set 0, binding UNIT), loaded (or 0 on mismatch)"
  (declare (type u32 unit dim shadow arrayed ms))
  (let ((m *gs-m*) (f *gs-iface*)
        (fl (logior (if (= shadow 1) +shade-sample-shadow+ 0)
                    (if (= arrayed 1) +shade-sample-array+ 0)
                    (if (= ms 1) 8 0))))
    (declare (type u32 fl))
    (when (/= (aref *gs-smp-var* unit) 0)
      (when (and (= *gs-spvxl* 1) (< unit 20)
                 (or (/= (aref (sif-sampler-dim f) unit) dim)
                     (/= (logand (aref (sif-sampler-flags f) unit)
                                 (logior +shade-sample-shadow+ +shade-sample-array+ 8))
                         fl)))
        (gs-refuse 2 (grv-kind "sample"))
        (return-from gs-sampler 0)))
    (when (= (aref *gs-smp-var* unit) 0)
      (let* ((eff-dim (if (and (= *gs-spvxl* 1) (= dim (gfx-code shade-dim dim-1d)))
                          (gfx-code shade-dim dim-2d) dim))
             (k (+ (* 16 ms) (* 8 arrayed) (* 2 (min eff-dim 3)) shadow)))
        (declare (type u32 eff-dim k))
        (when (= (aref *gs-dim-img* k) 0)
          (when (= eff-dim (gfx-code shade-dim dim-1d)) (setq *gs-cap-1d* 1))
          (when (and (= eff-dim (gfx-code shade-dim dim-cube)) (= arrayed 1)) (setq *gs-cap-cube-arr* 1))
          (let* ((sd (cond ((= eff-dim (gfx-code shade-dim dim-1d)) (isa.spirv::spv-enum Dim "1D"))
                           ((= eff-dim (gfx-code shade-dim dim-3d)) (isa.spirv::spv-enum Dim "3D"))
                           ((= eff-dim (gfx-code shade-dim dim-cube)) (isa.spirv::spv-enum Dim Cube))
                           (t (isa.spirv::spv-enum Dim "2D"))))
                 (img (isa.spirv:spv-op m isa.spirv::OpTypeImage :new *gs-t-f32* sd shadow arrayed ms 1 'isa.spirv::Unknown))
                 (si (isa.spirv:spv-op m isa.spirv::OpTypeSampledImage :new img))
                 (ptr (isa.spirv:spv-op m isa.spirv::OpTypePointer :new 'isa.spirv::UniformConstant si)))
            (declare (type u32 sd img si ptr))
            (setf (aref *gs-dim-img* k) img (aref *gs-dim-si* k) si (aref *gs-dim-ptr* k) ptr)))
        (let* ((img (aref *gs-dim-img* k)) (si (aref *gs-dim-si* k)) (ptr (aref *gs-dim-ptr* k))
               (v (isa.spirv:spv-op-in m :types isa.spirv::OpVariable ptr :new 'isa.spirv::UniformConstant)))
          (declare (type u32 img si ptr v))
          (isa.spirv:spv-op m isa.spirv::OpDecorate v 'isa.spirv::DescriptorSet 0)
          (isa.spirv:spv-op m isa.spirv::OpDecorate v 'isa.spirv::Binding unit)
          (setf (aref *gs-smp-var* unit) v (aref *gs-smp-type* unit) si (aref *gs-smp-img* unit) img
                (sif-sampler-used f) (logior (sif-sampler-used f) (ash 1 unit)))
          (when (< unit 20)
            (setf (aref (sif-sampler-dim f) unit) dim
                  (aref (sif-sampler-flags f) unit) fl)))))
    (isa.spirv:spv-op m isa.spirv::OpLoad (aref *gs-smp-type* unit) :new (aref *gs-smp-var* unit))))

(defun gs-sample-arg (x i)
  "operand I of sample node X as f32 id, or 0.0f if missing"
  (declare (type u32 x i))
  (if (< i (aref *grv-nargs* x))
      (gs-bitcast *gs-t-f32* (gs-val (grv-arg-of x i)))
      (gs-const 2 0)))

(defun gs-sample-u32-arg (x i)
  "operand I of sample node X as u32 id, or 0u if missing"
  (declare (type u32 x i))
  (if (< i (aref *grv-nargs* x))
      (gs-val (grv-arg-of x i))
      (gs-u32 0)))

(defun gs-sample-vec (dim arrayed s tt r q)
  "coordinate vector matching DIM and ARRAYED from f32 ids S TT R Q"
  (declare (type u32 dim arrayed s tt r q))
  (let ((m *gs-m*))
    (if (= *gs-spvxl* 1)
        (let ((y (if (= dim (gfx-code shade-dim dim-1d)) (gs-const 2 #x3F000000) tt))
              (three (or (= dim (gfx-code shade-dim dim-3d)) (= dim (gfx-code shade-dim dim-cube)) (= arrayed 1))))
          (declare (type u32 y))
          (if three
              (isa.spirv:spv-op m isa.spirv::OpCompositeConstruct (gs-v3f32) :new s y r)
              (isa.spirv:spv-op m isa.spirv::OpCompositeConstruct (gs-v2f32) :new s y)))
        (cond ((= dim (gfx-code shade-dim dim-1d))
               (if (= arrayed 1) (isa.spirv:spv-op m isa.spirv::OpCompositeConstruct (gs-v2f32) :new s tt) s))
              ((= dim (gfx-code shade-dim dim-2d))
               (if (= arrayed 1) (isa.spirv:spv-op m isa.spirv::OpCompositeConstruct (gs-v3f32) :new s tt r)
                   (isa.spirv:spv-op m isa.spirv::OpCompositeConstruct (gs-v2f32) :new s tt)))
              ((= dim (gfx-code shade-dim dim-3d)) (isa.spirv:spv-op m isa.spirv::OpCompositeConstruct (gs-v3f32) :new s tt r))
              ((= arrayed 1) (isa.spirv:spv-op m isa.spirv::OpCompositeConstruct (gs-v4f32) :new s tt r q))
              (t (isa.spirv:spv-op m isa.spirv::OpCompositeConstruct (gs-v3f32) :new s tt r))))))

(defun gs-fetch-vec (dim arrayed s tt r)
  "integer coordinate vector matching DIM and ARRAYED from u32 ids S TT R"
  (declare (type u32 dim arrayed s tt r))
  (let ((m *gs-m*)
        (y (if (= dim (gfx-code shade-dim dim-1d)) (gs-u32 0) tt))
        (three (or (= dim (gfx-code shade-dim dim-3d)) (= dim (gfx-code shade-dim dim-cube)) (= arrayed 1))))
    (declare (type u32 y))
    (if three
        (isa.spirv:spv-op m isa.spirv::OpCompositeConstruct (gs-v3u32) :new s y r)
        (isa.spirv:spv-op m isa.spirv::OpCompositeConstruct (gs-v2u32) :new s y))))

(defun gs-sample (x)
  "lower sample tuple node X (what 0 sample, 1 fetch, 2 gather, 3 query, 4 grad, 5 lod) -> v4 id in *GS-ID*"
  (declare (type u32 x))
  (let* ((m *gs-m*) (imm (grv-imm-of x))
         (unit (logand imm #xFF)) (dim (logand (ash imm -8) 15))
         (lod (logand (ash imm -12) 15)) (flags (logand (ash imm -16) #xFF))
         (what (logand (ash imm -24) 7))
         (frag (= *gs-stage* (gfx-code shade-stage fragment))))
    (declare (type u32 imm unit dim lod flags what))
    (when (>= unit 32)
      (gs-refuse 3 unit)
      (return-from gs-sample nil))
    (cond
      ((= what 1) ; fetch
       (let ((ms (if (logtest flags 8) 1 0)) (arrayed (if (logtest flags +shade-sample-array+) 1 0)))
         (declare (type u32 ms arrayed))
         (when (= dim (gfx-code shade-dim dim-cube))
           (gs-refuse 2 (aref *grv-kind* x))
           (return-from gs-sample nil))
         (let ((si (gs-sampler unit dim 0 arrayed ms)))
           (declare (type u32 si))
           (when (= si 0) (return-from gs-sample nil))
           (setq *gs-float* 1)
           (let ((img (isa.spirv:spv-op m isa.spirv::OpImage (aref *gs-smp-img* unit) :new si))
                 (co (gs-fetch-vec dim arrayed (gs-sample-u32-arg x 0) (gs-sample-u32-arg x 1) (gs-sample-u32-arg x 2)))
                 (lv (gs-sample-u32-arg x 3)))
             (declare (type u32 img co lv))
             (setf (aref *gs-id* x)
                   (if (= ms 1)
                       (isa.spirv:spv-op m isa.spirv::OpImageFetch (gs-v4f32) :new img co 'isa.spirv::Sample lv)
                       (isa.spirv:spv-op m isa.spirv::OpImageFetch (gs-v4f32) :new img co 'isa.spirv::Lod lv)))))))
      ((= what 2) ; gather (lod nibble holds component)
       (when (or (= dim (gfx-code shade-dim dim-1d)) (= dim (gfx-code shade-dim dim-3d)))
         (gs-refuse 2 (aref *grv-kind* x))
         (return-from gs-sample nil))
       (let* ((shadow (if (logtest flags +shade-sample-shadow+) 1 0))
              (arrayed (if (logtest flags +shade-sample-array+) 1 0))
              (si (gs-sampler unit dim shadow arrayed 0)))
         (declare (type u32 shadow arrayed si))
         (when (= si 0) (return-from gs-sample nil))
         (setq *gs-float* 1)
         (let ((co (gs-sample-vec dim arrayed (gs-sample-arg x 0) (gs-sample-arg x 1) (gs-sample-arg x 2) (gs-const 2 0))))
           (declare (type u32 co))
           (setf (aref *gs-id* x)
                 (if (= shadow 1)
                     (isa.spirv:spv-op m isa.spirv::OpImageDrefGather (gs-v4f32) :new si co (gs-sample-arg x 3))
                     (isa.spirv:spv-op m isa.spirv::OpImageGather (gs-v4f32) :new si co (gs-u32 lod)))))))
      ((= what 3) ; query -> v4u32 (w, h, d, levels)
       (let* ((qdim (if (= (aref *gs-smp-pre-seen* unit) 1) (aref *gs-smp-pre-dim* unit) (gfx-code shade-dim dim-2d)))
              (qfl (if (= (aref *gs-smp-pre-seen* unit) 1) (aref *gs-smp-pre-flags* unit) 0))
              (shadow (if (logtest qfl +shade-sample-shadow+) 1 0))
              (arrayed (if (logtest qfl +shade-sample-array+) 1 0))
              (ms (if (logtest qfl 8) 1 0))
              (si (gs-sampler unit qdim shadow arrayed ms)))
         (declare (type u32 qdim qfl shadow arrayed ms si))
         (when (= si 0) (return-from gs-sample nil))
         (setq *gs-cap-query* 1)
         (let* ((img (isa.spirv:spv-op m isa.spirv::OpImage (aref *gs-smp-img* unit) :new si))
                (is-1d (and (= qdim (gfx-code shade-dim dim-1d)) (= arrayed 0)))
                (has-third (or (= qdim (gfx-code shade-dim dim-3d)) (= arrayed 1)))
                (sz-ty (if has-third (gs-v3u32) (gs-v2u32)))
                (sz (if (= ms 1)
                        (isa.spirv:spv-op m isa.spirv::OpImageQuerySize sz-ty :new img)
                        (isa.spirv:spv-op m isa.spirv::OpImageQuerySizeLod sz-ty :new img (gs-sample-u32-arg x 0))))
                (w (isa.spirv:spv-op m isa.spirv::OpCompositeExtract *gs-t-u32* :new sz 0))
                (h (if is-1d (gs-u32 1) (isa.spirv:spv-op m isa.spirv::OpCompositeExtract *gs-t-u32* :new sz 1)))
                (d (if has-third (isa.spirv:spv-op m isa.spirv::OpCompositeExtract *gs-t-u32* :new sz 2) (gs-u32 1)))
                (lvls (if (= ms 1) (gs-u32 1) (isa.spirv:spv-op m isa.spirv::OpImageQueryLevels *gs-t-u32* :new img))))
           (declare (type u32 img sz-ty sz w h d lvls))
           (setf (aref *gs-id* x) (isa.spirv:spv-op m isa.spirv::OpCompositeConstruct (gs-v4u32) :new w h d lvls)))))
      ((= what 4) ; explicit gradient (args: x y z dx0 dx1 dx2 dy0 dy1 dy2)
       (when (or (logtest flags (logior +shade-sample-shadow+ +shade-sample-project+ 8))
                 (and (= dim (gfx-code shade-dim dim-3d)) (logtest flags +shade-sample-array+)))
         (gs-refuse 2 (aref *grv-kind* x))
         (return-from gs-sample nil))
       (let* ((arrayed (if (logtest flags +shade-sample-array+) 1 0))
              (si (gs-sampler unit dim 0 arrayed 0)))
         (declare (type u32 arrayed si))
         (when (= si 0) (return-from gs-sample nil))
         (setq *gs-float* 1)
         (let* ((co (gs-sample-vec dim arrayed (gs-sample-arg x 0) (gs-sample-arg x 1) (gs-sample-arg x 2) (gs-const 2 0)))
                (is-1d (= dim (gfx-code shade-dim dim-1d)))
                (gx (if is-1d
                        (isa.spirv:spv-op m isa.spirv::OpCompositeConstruct (gs-v2f32) :new (gs-sample-arg x 3) (gs-const 2 0))
                        (gs-sample-vec dim 0 (gs-sample-arg x 3) (gs-sample-arg x 4) (gs-sample-arg x 5) (gs-const 2 0))))
                (gy (if is-1d
                        (isa.spirv:spv-op m isa.spirv::OpCompositeConstruct (gs-v2f32) :new (gs-sample-arg x 6) (gs-const 2 0))
                        (gs-sample-vec dim 0 (gs-sample-arg x 6) (gs-sample-arg x 7) (gs-sample-arg x 8) (gs-const 2 0)))))
           (declare (type u32 co gx gy))
           (setf (aref *gs-id* x) (isa.spirv:spv-op m isa.spirv::OpImageSampleExplicitLod (gs-v4f32) :new si co 'isa.spirv::Grad gx gy)))))
      ((= what 5) ; lod query -> v4u32 (int(unclamped*256), int(clamped*256), 0, 0)
       (when (not frag)
         (gs-refuse 2 (aref *grv-kind* x))
         (return-from gs-sample nil))
       (let* ((shadow (if (logtest flags +shade-sample-shadow+) 1 0))
              (arrayed (if (logtest flags +shade-sample-array+) 1 0))
              (si (gs-sampler unit dim shadow arrayed 0)))
         (declare (type u32 shadow arrayed si))
         (when (= si 0) (return-from gs-sample nil))
         (setq *gs-cap-query* 1 *gs-float* 1)
         (let* ((co (gs-sample-vec dim 0 (gs-sample-arg x 0) (gs-sample-arg x 1) (gs-sample-arg x 2) (gs-const 2 0)))
                (lv (isa.spirv:spv-op m isa.spirv::OpImageQueryLod (gs-v2f32) :new si co))
                (sc (gs-const 2 #x43800000))
                (lam (isa.spirv:spv-op m isa.spirv::OpFMul *gs-t-f32* :new (isa.spirv:spv-op m isa.spirv::OpCompositeExtract *gs-t-f32* :new lv 1) sc))
                (mip (isa.spirv:spv-op m isa.spirv::OpFMul *gs-t-f32* :new (isa.spirv:spv-op m isa.spirv::OpCompositeExtract *gs-t-f32* :new lv 0) sc))
                (i32 (gs-i32-type))
                (c0 (gs-bitcast *gs-t-u32* (isa.spirv:spv-op m isa.spirv::OpConvertFToS i32 :new lam)))
                (c1 (gs-bitcast *gs-t-u32* (isa.spirv:spv-op m isa.spirv::OpConvertFToS i32 :new mip)))
                (z0 (gs-u32 0)))
           (declare (type u32 co lv sc lam mip i32 c0 c1 z0))
           (setf (aref *gs-id* x) (isa.spirv:spv-op m isa.spirv::OpCompositeConstruct (gs-v4u32) :new c0 c1 z0 z0)))))
      (t ; what 0: sample
       (when (>= lod 4)
         (gs-refuse 2 (aref *grv-kind* x))
         (return-from gs-sample nil))
       (setq *gs-float* 1)
       (let* ((shadow (if (logtest flags +shade-sample-shadow+) 1 0))
              (arrayed (if (logtest flags +shade-sample-array+) 1 0))
              (unnorm (if (and (= *gs-spvxl* 0) (logtest flags 8)) 1 0))
              (proj (if (and (logtest flags +shade-sample-project+) (/= dim (gfx-code shade-dim dim-cube))) 1 0))
              (si (gs-sampler unit dim shadow arrayed 0))
              (s (gs-sample-arg x 0)) (tt (gs-sample-arg x 1))
              (r (gs-sample-arg x 2)) (q (gs-sample-arg x 3))
              (eff-lod (if (and (not frag) (or (= lod (gfx-code shade-lod implicit)) (= lod (gfx-code shade-lod bias))))
                           (gfx-code shade-lod explicit) lod))
              (lod-val (if (and (not frag) (= lod (gfx-code shade-lod implicit))) (gs-const 2 0) (gs-sample-arg x 4))))
         (declare (type u32 shadow arrayed unnorm proj si s tt r q eff-lod lod-val))
         (when (= si 0) (return-from gs-sample nil))
         (when (and frag (/= eff-lod (gfx-code shade-lod explicit)) (/= eff-lod (gfx-code shade-lod gradient)))
           (setf (sif-derivatives *gs-iface*) 1))
         (when (= unnorm 1)
           (setq *gs-cap-query* 1)
           (let* ((img (isa.spirv:spv-op m isa.spirv::OpImage (aref *gs-smp-img* unit) :new si))
                  (d1 (and (= dim (gfx-code shade-dim dim-1d)) (= arrayed 0)))
                  (d3 (or (= dim (gfx-code shade-dim dim-3d)) (= arrayed 1)))
                  (sz (isa.spirv:spv-op m isa.spirv::OpImageQuerySizeLod (cond (d1 *gs-t-u32*) (d3 (gs-v3u32)) (t (gs-v2u32))) :new img (gs-u32 0)))
                  (sf (isa.spirv:spv-op m isa.spirv::OpConvertUToF (cond (d1 *gs-t-f32*) (d3 (gs-v3f32)) (t (gs-v2f32))) :new sz)))
             (declare (type u32 img sz sf))
             (if d1
                 (setq s (isa.spirv:spv-op m isa.spirv::OpFDiv *gs-t-f32* :new s sf))
                 (progn
                   (setq s (isa.spirv:spv-op m isa.spirv::OpFDiv *gs-t-f32* :new s (isa.spirv:spv-op m isa.spirv::OpCompositeExtract *gs-t-f32* :new sf 0))
                         tt (isa.spirv:spv-op m isa.spirv::OpFDiv *gs-t-f32* :new tt (isa.spirv:spv-op m isa.spirv::OpCompositeExtract *gs-t-f32* :new sf 1)))
                   (when (= dim (gfx-code shade-dim dim-3d))
                     (setq r (isa.spirv:spv-op m isa.spirv::OpFDiv *gs-t-f32* :new r (isa.spirv:spv-op m isa.spirv::OpCompositeExtract *gs-t-f32* :new sf 2))))))))
         (when (= proj 1)
           (setq s (isa.spirv:spv-op m isa.spirv::OpFDiv *gs-t-f32* :new s q)
                 tt (isa.spirv:spv-op m isa.spirv::OpFDiv *gs-t-f32* :new tt q)
                 r (isa.spirv:spv-op m isa.spirv::OpFDiv *gs-t-f32* :new r q)))
         (let* ((coord (gs-sample-vec dim arrayed s tt r q)) (v4 (gs-v4f32))
                (grad (= eff-lod (gfx-code shade-lod gradient)))
                (gx (if grad (gs-sample-vec dim 0 (gs-sample-arg x 4) (gs-sample-arg x 5) (gs-sample-arg x 6) (gs-const 2 0)) 0))
                (gy (if grad (gs-sample-vec dim 0 (gs-sample-arg x 7) (gs-sample-arg x 8) (gs-sample-arg x 9) (gs-const 2 0)) 0)))
           (declare (type u32 coord v4 gx gy))
           (macrolet ((smp (imp exp ty &rest lead)
                        `(cond ((= eff-lod (gfx-code shade-lod implicit)) (isa.spirv:spv-op m ,imp ,ty :new ,@lead))
                               ((= eff-lod (gfx-code shade-lod bias)) (isa.spirv:spv-op m ,imp ,ty :new ,@lead 'isa.spirv::Bias lod-val))
                               (grad (isa.spirv:spv-op m ,exp ,ty :new ,@lead 'isa.spirv::Grad gx gy))
                               (t (isa.spirv:spv-op m ,exp ,ty :new ,@lead 'isa.spirv::Lod lod-val)))))
             (setf (aref *gs-id* x)
                   (if (= shadow 1)
                       (let* ((dref (cond ((= *gs-spvxl* 1) q)
                                          ((and (= dim (gfx-code shade-dim dim-1d)) (= arrayed 0)) tt)
                                          ((and (= dim (gfx-code shade-dim dim-2d)) (= arrayed 0)) r)
                                          (t q)))
                              (d (smp isa.spirv::OpImageSampleDrefImplicitLod isa.spirv::OpImageSampleDrefExplicitLod *gs-t-f32* si coord dref)))
                         (declare (type u32 dref d))
                         (isa.spirv:spv-op m isa.spirv::OpCompositeConstruct v4 :new d d d d))
                       (smp isa.spirv::OpImageSampleImplicitLod isa.spirv::OpImageSampleExplicitLod v4 si coord))))))))
    nil))

(defun gs-builtin-var (local)
  "the Input variable of LocalInvocationId (LOCAL 1) or WorkgroupId (0), made at its first use"
  (declare (type u32 local))
  (let ((m *gs-m*))
    (when (= *gs-p-in-v3u32* 0)
      (setq *gs-p-in-v3u32* (isa.spirv:spv-op m isa.spirv::OpTypePointer :new 'isa.spirv::Input (gs-v3u32))))
    (macrolet ((bi (var sym)
                 `(progn (when (= ,var 0)
                           (setq ,var (isa.spirv:spv-op-in m :types isa.spirv::OpVariable *gs-p-in-v3u32* :new 'isa.spirv::Input))
                           (isa.spirv:spv-op m isa.spirv::OpDecorate ,var 'isa.spirv::BuiltIn ',sym))
                         ,var)))
      (if (= local 1) (bi *gs-lid* isa.spirv::LocalInvocationId) (bi *gs-wgid* isa.spirv::WorkgroupId)))))

(defun gs-builtin (local c)
  "component C of LocalInvocationId (LOCAL 1) or WorkgroupId"
  (declare (type u32 local c))
  (let ((v (gs-builtin-var local)))
    (declare (type u32 v))
    (isa.spirv:spv-op *gs-m* isa.spirv::OpCompositeExtract *gs-t-u32* :new
                      (isa.spirv:spv-op *gs-m* isa.spirv::OpLoad (gs-v3u32) :new v) (logand c 3))))

;;; ---- blocks

(defun gs-label (l)
  "start the block L"
  (declare (type u32 l))
  (isa.spirv:spv-op *gs-m* isa.spirv::OpLabel l)
  (setq *gs-block* l)
  nil)

(defun gs-branch (l)
  (declare (type u32 l))
  (isa.spirv:spv-op *gs-m* isa.spirv::OpBranch l)
  nil)

;;; ---- the walk

(defun gs-type-of (x)
  "the SPIR-V type of node X's value, 0 a state (no value)"
  (declare (type u32 x))
  (let ((ty (aref *grv-type* x)))
    (declare (type u32 ty))
    (cond ((= ty +grv-u32+) *gs-t-u32*)
          ((= ty +grv-u64+) (gs-u64-type))
          ((= ty +grv-bool+) *gs-t-bool*)
          (t 0))))

(defun gs-own-out (g k)
  "output K of γ or θ G's own OUT node, or +GRV-NONE+ (a value GRV-OUT gave instead: no node)"
  (declare (type u32 g k))
  (let ((o (grv-p-out g k)))
    (declare (type u32 o))
    (if (= (grv-p-own-out-p g o) 1) o +grv-none+)))

(defun gs-gamma (g)
  "γ G: a structured selection, its outputs OpPhis at the merge"
  (declare (type u32 g))
  (let ((rt (logand (aref *grv-imm* g) #xFFFF)) (re (logand (ash (aref *grv-imm* g) -16) #xFFFF)))
    (declare (type u32 rt re))
    ;; an arm a rule took is the region around it already (GRV-GAMMA): nothing to choose
    (unless (and (= (aref *grv-rg-owner* rt) g) (= (aref *grv-rg-owner* re) g))
      (return-from gs-gamma nil))
    (let* ((m *gs-m*) (p (gs-val (grv-arg-of g 0)))
           (lt (isa.spirv::spv-id m)) (le (isa.spirv::spv-id m)) (lm (isa.spirv::spv-id m)) (et 0) (ee 0))
      (declare (type u32 p lt le lm et ee))
      (isa.spirv:spv-op m isa.spirv::OpSelectionMerge lm 'isa.spirv::None)
      (isa.spirv:spv-op m isa.spirv::OpBranchConditional p lt le)
      (gs-label lt)
      (gs-region rt)
      (setq et *gs-block*)
      (gs-branch lm)
      (gs-label le)
      (gs-region re)
      (setq ee *gs-block*)
      (gs-branch lm)
      (gs-label lm)
      (dotimes (k (aref *grv-rg-nres* rt))
        (let ((o (gs-own-out g k)))
          (declare (type u32 o))
          (when (and (/= o +grv-none+) (/= (gs-type-of o) 0))
            (setf (aref *gs-id* o)
                  (isa.spirv:spv-op m isa.spirv::OpPhi (gs-type-of o) :new (gs-val (grv-result rt k)) et
                                    (gs-val (grv-result re k)) ee))))))
    nil))

(defun gs-theta (th)
  "θ TH: a structured loop, its test at the end (the continue block); a carried value an OpPhi in the header"
  (declare (type u32 th))
  (let* ((m *gs-m*) (r (wrap 32 (aref *grv-imm* th))) (n (aref *grv-nargs* th)) (args (aref *grv-rg-args* r))
         (pre *gs-block*) (lh (isa.spirv::spv-id m)) (lb (isa.spirv::spv-id m)) (lc (isa.spirv::spv-id m))
         (lm (isa.spirv::spv-id m)) (base *gs-phi-n*))
    (declare (type u32 r n args pre lh lb lc lm base))
    (when (> (+ base n) +gs-phis+)
      (gs-refuse 4 (aref *grv-kind* th))
      (return-from gs-theta nil))
    (setq *gs-phi-n* (+ base n))
    (gs-branch lh)
    (gs-label lh)
    ;; this turn's values: the initial value from PRE, the next one (written after the body) from LC
    (dotimes (k n)
      (setf (aref *gs-phi-at* (+ base k)) +grv-none+)
      (when (/= args +grv-none+)
        (let ((a (aref *grv-args* (+ args k))))
          (declare (type u32 a))
          (when (and (/= a +grv-none+) (grv-live-p a) (/= (gs-type-of a) 0))
            (let ((id (isa.spirv::spv-id m)))
              (declare (type u32 id))
              (setf (aref *gs-phi-at* (+ base k)) (isa.spirv::spvm-code-n m))
              (isa.spirv:spv-op m isa.spirv::OpPhi (gs-type-of a) id (gs-val (grv-arg-of th k)) pre 0 lc)
              (setf (aref *gs-id* a) id))))))
    (isa.spirv:spv-op m isa.spirv::OpLoopMerge lm lc 'isa.spirv::None)
    (gs-branch lb)
    (gs-label lb)
    (gs-region r)
    (gs-branch lc)
    (gs-label lc)
    (isa.spirv:spv-op m isa.spirv::OpBranchConditional (gs-val (grv-result r n)) lh lm)
    (gs-label lm)
    ;; the OpPhis' next values; each output the last turn's
    (dotimes (k n)
      (let ((at (aref *gs-phi-at* (+ base k))))
        (declare (type u32 at))
        (when (and (/= at +grv-none+) (< (+ at 5) (isa.spirv::spvm-code-n m)))
          (setf (aref (isa.spirv::spvm-code m) (+ at 5)) (gs-val (grv-result r k)))))
      (let ((o (gs-own-out th k)))
        (declare (type u32 o))
        (when (and (/= o +grv-none+) (/= (gs-type-of o) 0))
          (setf (aref *gs-id* o) (gs-val (grv-result r k))))))
    (setq *gs-phi-n* base)
    nil))

(defun gs-raster-img (which)
  "raster 2D storage image variable: WHICH 0 = mem (set 0 binding 0, R16ui/R32ui), 2 = out (set 0 binding 2, Rgba8)"
  (declare (type u32 which))
  (let ((m *gs-m*))
    (macrolet ((mk (var img ty fmt bind)
                 `(progn
                    (when (= ,var 0)
                      (let* ((im (isa.spirv:spv-op m isa.spirv::OpTypeImage :new ,ty (isa.spirv::spv-enum Dim "2D") 0 0 0 2 ,fmt))
                             (p (isa.spirv:spv-op m isa.spirv::OpTypePointer :new 'isa.spirv::UniformConstant im))
                             (v (isa.spirv:spv-op-in m :types isa.spirv::OpVariable p :new 'isa.spirv::UniformConstant)))
                        (declare (type u32 im p v))
                        (isa.spirv:spv-op m isa.spirv::OpDecorate v 'isa.spirv::DescriptorSet 0)
                        (isa.spirv:spv-op m isa.spirv::OpDecorate v 'isa.spirv::Binding ,bind)
                        (setq ,img im ,var v)))
                    ,var)))
      (if (= which 0)
          (progn
            (when (= *gs-raster-mem-bits* 16) (setq *gs-cap-ext-img* 1))
            (mk *gs-rmem-var* *gs-rmem-img* *gs-t-u32*
                (if (= *gs-raster-mem-bits* 16) (isa.spirv::spv-enum ImageFormat R16ui) (isa.spirv::spv-enum ImageFormat R32ui)) 0))
          (mk *gs-rout-var* *gs-rout-img* *gs-t-f32* (isa.spirv::spv-enum ImageFormat Rgba8) 2)))))

(defun gs-atomic (x)
  "an atomic: OpAtomicIAdd, And or Or at its address (operand n - 2) of its value (n - 1); its id the old value"
  (declare (type u32 x))
  (let* ((m *gs-m*) (k (aref *grv-kind* x)) (n (aref *grv-nargs* x)) (b (grv-imm-of x)) (ptr 0))
    (declare (type u32 k n b ptr))
    (if (and (= b 0) (> *gs-raster-mem-bits* 0))
        (if (= *gs-raster-mem-bits* 16)
            (return-from gs-atomic (gs-refuse 2 k))
            (let* ((a (gs-val (grv-arg-of x (- n 2))))
                   (px (isa.spirv:spv-op m isa.spirv::OpBitwiseAnd *gs-t-u32* :new a (gs-u32 #xFFFF)))
                   (py (isa.spirv:spv-op m isa.spirv::OpShiftRightLogical *gs-t-u32* :new a (gs-u32 16)))
                   (coord (isa.spirv:spv-op m isa.spirv::OpCompositeConstruct (gs-v2u32) :new px py)))
              (declare (type u32 a px py coord))
              (setq ptr (isa.spirv:spv-op m isa.spirv::OpImageTexelPointer (gs-p-img-u32) :new (gs-raster-img 0) coord (gs-u32 0)))))
        (setq ptr (gs-word-ptr b (gs-val (grv-arg-of x (- n 2))))))
    (let ((v (gs-val (grv-arg-of x (- n 1)))) (dev (gs-u32 1)) (rel (gs-u32 0)))
      (declare (type u32 v dev rel))
      (setf (aref *gs-id* x)
            (cond ((= k (grv-kind "atomic-add")) (isa.spirv:spv-op m isa.spirv::OpAtomicIAdd *gs-t-u32* :new ptr dev rel v))
                  ((= k (grv-kind "atomic-and")) (isa.spirv:spv-op m isa.spirv::OpAtomicAnd *gs-t-u32* :new ptr dev rel v))
                  (t (isa.spirv:spv-op m isa.spirv::OpAtomicOr *gs-t-u32* :new ptr dev rel v))))))
  nil)

(defun gs-lds-ptr (a kind)
  "pointer to the Workgroup LDS dword at byte address id A (clamped to *GS-LDS-DWORDS* - 1), or 0 on refusal"
  (declare (type u32 a kind))
  (when (/= *gs-stage* (gfx-code shade-stage compute)) (gs-refuse 2 kind) (return-from gs-lds-ptr 0))
  (when (= *gs-lds-dwords* 0) (gs-refuse 3 0) (return-from gs-lds-ptr 0))
  (let ((m *gs-m*))
    (when (= *gs-lds-var* 0)
      (let* ((arr (isa.spirv:spv-op m isa.spirv::OpTypeArray :new *gs-t-u32* (gs-u32 *gs-lds-dwords*)))
             (ptr (isa.spirv:spv-op m isa.spirv::OpTypePointer :new 'isa.spirv::Workgroup arr)))
        (declare (type u32 arr ptr))
        (setq *gs-lds-var* (isa.spirv::spv-op-in m :types isa.spirv::OpVariable ptr :new 'isa.spirv::Workgroup)
              *gs-p-wg-u32* (isa.spirv:spv-op m isa.spirv::OpTypePointer :new 'isa.spirv::Workgroup *gs-t-u32*))))
    (let* ((dw (isa.spirv:spv-op m isa.spirv::OpShiftRightLogical *gs-t-u32* :new a (gs-u32 2)))
           (idx (isa.spirv:spv-op m isa.spirv::OpExtInst *gs-t-u32* :new *gs-glsl*
                                  (gs-glsl-op "UMin") dw (gs-u32 (- *gs-lds-dwords* 1)))))
      (declare (type u32 dw idx))
      (isa.spirv:spv-op m isa.spirv::OpAccessChain *gs-p-wg-u32* :new *gs-lds-var* idx))))

(defun gs-storage-img (slot fmt)
  "loaded 2D float storage image at (*GS-IMG-SET*, *GS-IMG-BASE* + SLOT) with ImageFormat FMT (1..5), or 0"
  (declare (type u32 slot fmt))
  (when (>= slot 8) (gs-refuse 3 slot) (return-from gs-storage-img 0))
  (let ((m *gs-m*))
    (when (= (aref *gs-sto-var* slot) 0)
      (let* ((sf (case fmt (2 (isa.spirv::spv-enum ImageFormat Rgba16f)) (3 (isa.spirv::spv-enum ImageFormat R32f))
                       (4 (isa.spirv::spv-enum ImageFormat Rgba8)) (5 (isa.spirv::spv-enum ImageFormat Rgba8Snorm))
                       (otherwise (isa.spirv::spv-enum ImageFormat Rgba32f))))
             (img (isa.spirv:spv-op m isa.spirv::OpTypeImage :new *gs-t-f32* (isa.spirv::spv-enum Dim "2D") 0 0 0 2 sf))
             (ptr (isa.spirv:spv-op m isa.spirv::OpTypePointer :new 'isa.spirv::UniformConstant img))
             (var (isa.spirv::spv-op-in m :types isa.spirv::OpVariable ptr :new 'isa.spirv::UniformConstant)))
        (declare (type u32 sf img ptr var))
        (isa.spirv:spv-op m isa.spirv::OpDecorate var 'isa.spirv::DescriptorSet *gs-img-set*)
        (isa.spirv:spv-op m isa.spirv::OpDecorate var 'isa.spirv::Binding (+ *gs-img-base* slot))
        (setf (aref *gs-sto-img* slot) img (aref *gs-sto-var* slot) var)))
    (isa.spirv:spv-op m isa.spirv::OpLoad (aref *gs-sto-img* slot) :new (aref *gs-sto-var* slot))))

(defun gs-out (x)
  "an OUT node: an atomic's OUT 0 its old value; a sample's or image-load4's OUT c component c; a γ's or θ's its own output"
  (declare (type u32 x))
  (let* ((g (grv-arg-of x 0)) (gk (aref *grv-kind* g)))
    (declare (type u32 g gk))
    (cond ((and (= (grv-p-atomic-kind-p gk) 1) (= (grv-imm-of x) 0))
           (setf (aref *gs-id* x) (gs-val g)))
          ((= gk (grv-kind "sample"))
           (let ((what (logand (ash (grv-imm-of g) -24) 7)) (c (logand (grv-imm-of x) 3)))
             (declare (type u32 what c))
             (if (or (= what 3) (= what 5))
                 (setf (aref *gs-id* x) (isa.spirv:spv-op *gs-m* isa.spirv::OpCompositeExtract *gs-t-u32* :new (gs-val g) c))
                 (let ((f (isa.spirv:spv-op *gs-m* isa.spirv::OpCompositeExtract *gs-t-f32* :new (gs-val g) c)))
                   (declare (type u32 f))
                   (setf (aref *gs-id* x) (gs-bitcast *gs-t-u32* f))))))
          ((= gk (grv-kind "image-load4"))
           (let ((f (isa.spirv:spv-op *gs-m* isa.spirv::OpCompositeExtract *gs-t-f32* :new
                                      (gs-val g) (logand (grv-imm-of x) 3))))
             (declare (type u32 f))
             (setf (aref *gs-id* x) (gs-bitcast *gs-t-u32* f))))))
  nil)

(defun gs-u64-emit (x k)
  "emit 64-bit integer/float node X of kind K; return 1 if handled, 0 if unsupported"
  (declare (type u32 x k))
  (let ((m *gs-m*))
    (macrolet ((kcond (&rest clauses)
                 `(cond
                    ,@(loop for c in clauses append
                            (case (car c)
                              (:kbin (destructuring-bind (_ ty &rest pairs) c
                                       (declare (ignore _))
                                       (loop for (nm op) in pairs
                                             collect `((= k (grv-kind ,nm))
                                                       (setf (aref *gs-id* x) (isa.spirv:spv-op m ,op ,ty :new (gs-val (grv-arg-of x 0)) (gs-val (grv-arg-of x 1)))) 1))))
                              (:fbin (destructuring-bind (_ exact &rest pairs) c
                                       (declare (ignore _))
                                       (loop for (nm op) in pairs
                                             collect `((= k (grv-kind ,nm))
                                                       (let* ((f64 (gs-f64-type)) (t64 (gs-u64-type))
                                                              (a (gs-bitcast f64 (gs-val (grv-arg-of x 0)))) (b (gs-bitcast f64 (gs-val (grv-arg-of x 1))))
                                                              (r ,(if exact `(gs-exact (isa.spirv:spv-op m ,op f64 :new a b)) `(isa.spirv:spv-op m ,op f64 :new a b))))
                                                         (declare (type u32 f64 t64 a b r))
                                                         (setf (aref *gs-id* x) (gs-bitcast t64 r)) 1)))))
                              (:fcmp (loop for (nm op) in (cdr c)
                                           collect `((= k (grv-kind ,nm))
                                                     (let ((f64 (gs-f64-type)))
                                                       (declare (type u32 f64))
                                                       (setf (aref *gs-id* x)
                                                             (isa.spirv:spv-op m ,op *gs-t-bool* :new
                                                                               (gs-bitcast f64 (gs-val (grv-arg-of x 0)))
                                                                               (gs-bitcast f64 (gs-val (grv-arg-of x 1))))) 1))))
                              (:fglsl (destructuring-bind (_ n &rest pairs) c
                                        (declare (ignore _))
                                        (loop for (nm op) in pairs
                                              collect `((= k (grv-kind ,nm))
                                                        (let ((f64 (gs-f64-type)))
                                                          (declare (type u32 f64))
                                                          (setf (aref *gs-id* x) (gs-bitcast (gs-u64-type) (isa.spirv:spv-op m isa.spirv::OpExtInst f64 :new *gs-glsl* (gs-glsl-op ,op) ,@(loop for i below n collect `(gs-bitcast f64 (gs-val (grv-arg-of x ,i))))))) 1)))))
                              (otherwise (list c)))))))
      (kcond
        ((= k (grv-kind "const")) (setf (aref *gs-id* x) (gs-const64 (grv-imm64-of x))) 1)
        ((= k (grv-kind "trunc64")) (setf (aref *gs-id* x) (isa.spirv:spv-op m isa.spirv::OpUConvert *gs-t-u32* :new (gs-val (grv-arg-of x 0)))) 1)
        ((= k (grv-kind "hi64"))
         (let ((t64 (gs-u64-type)))
           (declare (type u32 t64))
           (setf (aref *gs-id* x) (isa.spirv:spv-op m isa.spirv::OpUConvert *gs-t-u32* :new
                                                    (isa.spirv:spv-op m isa.spirv::OpShiftRightLogical t64 :new (gs-val (grv-arg-of x 0)) (gs-const64 32)))) 1))
        ((= k (grv-kind "zext64")) (setf (aref *gs-id* x) (isa.spirv:spv-op m isa.spirv::OpUConvert (gs-u64-type) :new (gs-val (grv-arg-of x 0)))) 1)
        ((= k (grv-kind "sext64")) (setf (aref *gs-id* x) (isa.spirv:spv-op m isa.spirv::OpSConvert (gs-u64-type) :new (gs-val (grv-arg-of x 0)))) 1)
        ((= k (grv-kind "pack64"))
         (let* ((t64 (gs-u64-type)) (lo (isa.spirv:spv-op m isa.spirv::OpUConvert t64 :new (gs-val (grv-arg-of x 0))))
                (hi (isa.spirv:spv-op m isa.spirv::OpShiftLeftLogical t64 :new (isa.spirv:spv-op m isa.spirv::OpUConvert t64 :new (gs-val (grv-arg-of x 1))) (gs-const64 32))))
           (declare (type u32 t64 lo hi))
           (setf (aref *gs-id* x) (isa.spirv:spv-op m isa.spirv::OpBitwiseOr t64 :new lo hi)) 1))
        ((= k (grv-kind "not64")) (setf (aref *gs-id* x) (isa.spirv:spv-op m isa.spirv::OpNot (gs-u64-type) :new (gs-val (grv-arg-of x 0)))) 1)
        ((= k (grv-kind "select64"))
         (setf (aref *gs-id* x) (isa.spirv:spv-op m isa.spirv::OpSelect (gs-u64-type) :new (gs-val (grv-arg-of x 0)) (gs-val (grv-arg-of x 1)) (gs-val (grv-arg-of x 2)))) 1)
        ((= k (grv-kind "srem64"))
         (let ((t64 (gs-u64-type)) (a0 (gs-val (grv-arg-of x 0))) (a1 (gs-val (grv-arg-of x 1))))
           (declare (type u32 t64 a0 a1))
           (setf (aref *gs-id* x)
                 (if (= *gs-ban-srem* 1)
                     (let* ((q (isa.spirv:spv-op m isa.spirv::OpSDiv t64 :new a0 a1))
                            (p (isa.spirv:spv-op m isa.spirv::OpIMul t64 :new q a1)))
                       (declare (type u32 q p))
                       (isa.spirv:spv-op m isa.spirv::OpISub t64 :new a0 p))
                     (isa.spirv:spv-op m isa.spirv::OpSRem t64 :new a0 a1))) 1))
        ((= k (grv-kind "f2d")) (setf (aref *gs-id* x) (gs-bitcast (gs-u64-type) (gs-exact (isa.spirv:spv-op m isa.spirv::OpFConvert (gs-f64-type) :new (gs-bitcast *gs-t-f32* (gs-val (grv-arg-of x 0))))))) 1)
        ((= k (grv-kind "d2f")) (setq *gs-float* 1) (setf (aref *gs-id* x) (gs-bitcast *gs-t-u32* (gs-exact (isa.spirv:spv-op m isa.spirv::OpFConvert *gs-t-f32* :new (gs-bitcast (gs-f64-type) (gs-val (grv-arg-of x 0))))))) 1)
        ((or (= k (grv-kind "i2d")) (= k (grv-kind "i64-to-d")))
         (setf (aref *gs-id* x) (gs-bitcast (gs-u64-type) (gs-exact (isa.spirv:spv-op m isa.spirv::OpConvertSToF (gs-f64-type) :new (gs-val (grv-arg-of x 0)))))) 1)
        ((= k (grv-kind "u2d"))
         (setf (aref *gs-id* x) (gs-bitcast (gs-u64-type) (gs-exact (isa.spirv:spv-op m isa.spirv::OpConvertUToF (gs-f64-type) :new (gs-val (grv-arg-of x 0)))))) 1)
        ((= k (grv-kind "i64-to-f")) (setq *gs-float* 1) (setf (aref *gs-id* x) (gs-bitcast *gs-t-u32* (gs-exact (isa.spirv:spv-op m isa.spirv::OpConvertSToF *gs-t-f32* :new (gs-val (grv-arg-of x 0)))))) 1)
        ((= k (grv-kind "d2i")) (setf (aref *gs-id* x) (gs-exact (isa.spirv:spv-op m isa.spirv::OpConvertFToS *gs-t-u32* :new (gs-bitcast (gs-f64-type) (gs-val (grv-arg-of x 0)))))) 1)
        ((= k (grv-kind "d2u")) (setf (aref *gs-id* x) (gs-exact (isa.spirv:spv-op m isa.spirv::OpConvertFToU *gs-t-u32* :new (gs-bitcast (gs-f64-type) (gs-val (grv-arg-of x 0)))))) 1)
        ((= k (grv-kind "d2i64")) (setf (aref *gs-id* x) (gs-exact (isa.spirv:spv-op m isa.spirv::OpConvertFToS (gs-u64-type) :new (gs-bitcast (gs-f64-type) (gs-val (grv-arg-of x 0)))))) 1)
        ((= k (grv-kind "f2i64")) (setq *gs-float* 1) (setf (aref *gs-id* x) (gs-exact (isa.spirv:spv-op m isa.spirv::OpConvertFToS (gs-u64-type) :new (gs-bitcast *gs-t-f32* (gs-val (grv-arg-of x 0)))))) 1)
        ((or (= k (grv-kind "fmad64")) (= k (grv-kind "ffma64")))
         (let* ((f64 (gs-f64-type))
                (a (gs-bitcast f64 (gs-val (grv-arg-of x 0))))
                (b (gs-bitcast f64 (gs-val (grv-arg-of x 1))))
                (c (gs-bitcast f64 (gs-val (grv-arg-of x 2))))
                (r (if (and (= k (grv-kind "ffma64")) (= *gs-fma* 1))
                       (progn (setq *gs-cap-fma* 1)
                              (gs-exact (isa.spirv:spv-op m isa.spirv::OpFmaKHR f64 :new a b c)))
                       (gs-exact (isa.spirv:spv-op m isa.spirv::OpFAdd f64 :new
                                                   (gs-exact (isa.spirv:spv-op m isa.spirv::OpFMul f64 :new a b)) c)))))
           (declare (type u32 f64 a b c r))
           (setf (aref *gs-id* x) (gs-bitcast (gs-u64-type) r)) 1))
        (:fglsl 1 ("ffloor64" "Floor") ("ftrunc64" "Trunc") ("fround64" "RoundEven") ("fsqrt64" "Sqrt"))
        (:fglsl 2 ("fmin64" "FMin") ("fmax64" "FMax"))
        (:kbin *gs-t-bool* ("eq64" isa.spirv::OpIEqual) ("ne64" isa.spirv::OpINotEqual) ("ult64" isa.spirv::OpULessThan)
               ("ule64" isa.spirv::OpULessThanEqual) ("slt64" isa.spirv::OpSLessThan) ("sle64" isa.spirv::OpSLessThanEqual))
        (:kbin (gs-u64-type) ("add64" isa.spirv::OpIAdd) ("sub64" isa.spirv::OpISub) ("mul64" isa.spirv::OpIMul)
               ("and64" isa.spirv::OpBitwiseAnd) ("or64" isa.spirv::OpBitwiseOr) ("xor64" isa.spirv::OpBitwiseXor)
               ("shl64" isa.spirv::OpShiftLeftLogical) ("shr64" isa.spirv::OpShiftRightLogical) ("asr64" isa.spirv::OpShiftRightArithmetic)
               ("udiv64" isa.spirv::OpUDiv) ("urem64" isa.spirv::OpUMod) ("sdiv64" isa.spirv::OpSDiv))
        (:fbin t ("fadd64" isa.spirv::OpFAdd) ("fsub64" isa.spirv::OpFSub) ("fmul64" isa.spirv::OpFMul))
        (:fbin nil ("fdiv64" isa.spirv::OpFDiv))
        (:fcmp ("feq64" isa.spirv::OpFOrdEqual) ("fne64" isa.spirv::OpFOrdNotEqual)
               ("flt64" isa.spirv::OpFOrdLessThan) ("fle64" isa.spirv::OpFOrdLessThanEqual))
        (t 0)))))

(defun gs-node (x)
  "node X's instructions, its id set"
  (declare (type u32 x))
  (let ((k (aref *grv-kind* x)) (m *gs-m*))
    (declare (type u32 k))
    (cond ((or (= k (grv-kind "state0")) (= k (grv-kind "join")) (= k (grv-kind "arg"))) nil)
          ((= k (grv-kind "out")) (gs-out x))
          ((= k (grv-kind "gamma")) (gs-gamma x))
          ((= k (grv-kind "theta")) (gs-theta x))
          ((or (= (aref *grv-type* x) +grv-u64+) (= (aref *grv-kind-wide* k) 1))
           (when (= (gs-u64-emit x k) 0) (gs-refuse 2 k)))
          ((= k (grv-kind "const"))
           (setf (aref *gs-id* x) (gs-const (if (= (aref *grv-type* x) +grv-bool+) 1 0) (grv-imm-of x))))
          ((= k (grv-kind "param")) (setf (aref *gs-id* x) (gs-param (grv-imm-of x))))
          ((= k (grv-kind "group-id")) (setf (aref *gs-id* x) (gs-builtin 0 (grv-imm-of x))))
          ((= k (grv-kind "local-id")) (setf (aref *gs-id* x) (gs-builtin 1 (grv-imm-of x))))
          ((= k (grv-kind "lane-id"))
           (setq *gs-cap-subgroup* 1)
           (when (= *gs-sg-lid* 0)
             (setq *gs-sg-lid* (isa.spirv:spv-op-in m :types isa.spirv::OpVariable (gs-p-in-u32) :new 'isa.spirv::Input))
             (isa.spirv:spv-op m isa.spirv::OpDecorate *gs-sg-lid* 'isa.spirv::BuiltIn 'isa.spirv::SubgroupLocalInvocationId)
             (when (and (= *gs-stage* (gfx-code shade-stage fragment)) (= *gs-harness* 0))
               (isa.spirv:spv-op m isa.spirv::OpDecorate *gs-sg-lid* 'isa.spirv::Flat)))
           (setf (aref *gs-id* x)
                 (isa.spirv:spv-op m isa.spirv::OpBitwiseAnd *gs-t-u32* :new
                                   (isa.spirv:spv-op m isa.spirv::OpLoad *gs-t-u32* :new *gs-sg-lid*) (gs-u32 31))))
          ((or (= k (grv-kind "quad-swap")) (= k (grv-kind "quad-bcast")))
           (setq *gs-cap-quad* 1)
           (when (= *gs-stage* (gfx-code shade-stage fragment)) (setf (sif-derivatives *gs-iface*) 1))
           (setf (aref *gs-id* x)
                 (if (= k (grv-kind "quad-swap"))
                     (isa.spirv:spv-op m isa.spirv::OpGroupNonUniformQuadSwap *gs-t-u32* :new
                                       (gs-u32 3) (gs-val (grv-arg-of x 0)) (gs-u32 (grv-imm-of x)))
                     (isa.spirv:spv-op m isa.spirv::OpGroupNonUniformQuadBroadcast *gs-t-u32* :new
                                       (gs-u32 3) (gs-val (grv-arg-of x 0)) (gs-u32 (grv-imm-of x))))))
          ((= k (grv-kind "load"))
           (let ((b (grv-imm-of x)) (a (gs-val (grv-arg-of x 1))))
             (declare (type u32 b a))
             (if (and (= *gs-sb-clamp* 1) (= b 1))
                 (let ((v (gs-binding b)))
                   (declare (type u32 v))
                   (unless (= v 0)
                     (let* ((dw (isa.spirv:spv-op m isa.spirv::OpShiftRightLogical *gs-t-u32* :new a (gs-u32 2)))
                            (len (isa.spirv:spv-op m isa.spirv::OpArrayLength *gs-t-u32* :new v 0))
                            (in (isa.spirv:spv-op m isa.spirv::OpULessThan *gs-t-bool* :new dw len))
                            (at (isa.spirv:spv-op m isa.spirv::OpSelect *gs-t-u32* :new in dw (gs-u32 0)))
                            (ptr (isa.spirv:spv-op m isa.spirv::OpAccessChain *gs-p-sb-u32* :new v (gs-u32 0) at))
                            (val (isa.spirv:spv-op m isa.spirv::OpLoad *gs-t-u32* :new ptr)))
                       (declare (type u32 dw len in at ptr val))
                       (setf (aref *gs-id* x) (isa.spirv:spv-op m isa.spirv::OpSelect *gs-t-u32* :new in val (gs-u32 0))))))
                 (let ((ptr (gs-word-ptr b a)))
                   (declare (type u32 ptr))
                   (unless (= ptr 0) (setf (aref *gs-id* x) (isa.spirv:spv-op m isa.spirv::OpLoad *gs-t-u32* :new ptr)))))))
          ((= k (grv-kind "store"))
           (let ((ptr (gs-word-ptr (grv-imm-of x) (gs-val (grv-arg-of x 1)))))
             (declare (type u32 ptr))
             (unless (= ptr 0) (isa.spirv:spv-op m isa.spirv::OpStore ptr (gs-val (grv-arg-of x 2))))))
          ((= k (grv-kind "barrier"))
           ;; the work group's, its memory side acquire-release on uniform (storage buffer) and (when LDS is present) workgroup memory
           (isa.spirv:spv-op m isa.spirv::OpControlBarrier (gs-u32 2) (gs-u32 2)
                             (gs-u32 (if (> *gs-lds-dwords* 0)
                                         (isa.spirv::spv-enum MemorySemantics AcquireRelease UniformMemory WorkgroupMemory)
                                         (isa.spirv::spv-enum MemorySemantics AcquireRelease UniformMemory)))))
          ((= k (grv-kind "lds-load"))
           (let ((ptr (gs-lds-ptr (gs-val (grv-arg-of x 1)) k)))
             (declare (type u32 ptr))
             (unless (= ptr 0) (setf (aref *gs-id* x) (isa.spirv:spv-op m isa.spirv::OpLoad *gs-t-u32* :new ptr)))))
          ((= k (grv-kind "lds-store"))
           (let ((ptr (gs-lds-ptr (gs-val (grv-arg-of x 1)) k)))
             (declare (type u32 ptr))
             (unless (= ptr 0) (isa.spirv:spv-op m isa.spirv::OpStore ptr (gs-val (grv-arg-of x 2))))))
          ((= k (grv-kind "image-load4"))
           (let* ((imm (grv-imm-of x)) (img (gs-storage-img (logand imm #xFF) (ash imm -8))))
             (declare (type u32 imm img))
             (unless (= img 0)
               (let ((coord (isa.spirv:spv-op m isa.spirv::OpCompositeConstruct (gs-v2u32) :new
                                              (gs-val (grv-arg-of x 1)) (gs-val (grv-arg-of x 2)))))
                 (declare (type u32 coord))
                 (setq *gs-float* 1)
                 (setf (aref *gs-id* x) (isa.spirv:spv-op m isa.spirv::OpImageRead (gs-v4f32) :new img coord))))))
          ((= k (grv-kind "image-store4"))
           (let* ((imm (grv-imm-of x)) (img (gs-storage-img (logand imm #xFF) (ash imm -8))))
             (declare (type u32 imm img))
             (unless (= img 0)
               (let ((coord (isa.spirv:spv-op m isa.spirv::OpCompositeConstruct (gs-v2u32) :new
                                              (gs-val (grv-arg-of x 1)) (gs-val (grv-arg-of x 2))))
                     (texel (isa.spirv:spv-op m isa.spirv::OpCompositeConstruct (gs-v4f32) :new
                                              (gs-bitcast *gs-t-f32* (gs-val (grv-arg-of x 3)))
                                              (gs-bitcast *gs-t-f32* (gs-val (grv-arg-of x 4)))
                                              (gs-bitcast *gs-t-f32* (gs-val (grv-arg-of x 5)))
                                              (gs-bitcast *gs-t-f32* (gs-val (grv-arg-of x 6))))))
                 (declare (type u32 coord texel))
                 (setq *gs-float* 1)
                 (isa.spirv:spv-op m isa.spirv::OpImageWrite img coord texel)))))
          ((= (grv-p-atomic-kind-p k) 1) (gs-atomic x))
          ((and (= *gs-ban-srem* 1) (= k (grv-kind "srem")))
           (let* ((a0 (gs-val (grv-arg-of x 0))) (a1 (gs-val (grv-arg-of x 1)))
                  (q (isa.spirv:spv-op m isa.spirv::OpSDiv *gs-t-u32* :new a0 a1))
                  (p (isa.spirv:spv-op m isa.spirv::OpIMul *gs-t-u32* :new q a1)))
             (declare (type u32 a0 a1 q p))
             (setf (aref *gs-id* x) (isa.spirv:spv-op m isa.spirv::OpISub *gs-t-u32* :new a0 p))))
          ((= k (grv-kind "input")) (gs-input x))
          ((= k (grv-kind "output")) (gs-output x))
          ((= k (grv-kind "cbank")) (gs-cbank x))
          ((= k (grv-kind "kill")) (gs-kill x))
          ((= k (grv-kind "sample")) (gs-sample x))
          ((or (= k (grv-kind "ddx")) (= k (grv-kind "ddy")))
           (if (/= *gs-stage* (gfx-code shade-stage fragment))
               (gs-refuse 2 k)
               (let* ((fv (gs-bitcast *gs-t-f32* (gs-val (grv-arg-of x 0))))
                      (dv (if (= k (grv-kind "ddx"))
                              (isa.spirv:spv-op m isa.spirv::OpDPdx *gs-t-f32* :new fv)
                              (isa.spirv:spv-op m isa.spirv::OpDPdy *gs-t-f32* :new fv))))
                 (declare (type u32 fv dv))
                 (setq *gs-float* 1)
                 (setf (sif-derivatives *gs-iface*) 1
                       (aref *gs-id* x) (gs-bitcast *gs-t-u32* dv)))))
          ((= k (grv-kind "image-load"))
           (if (and (= (grv-imm-of x) 0) (> *gs-raster-mem-bits* 0))
               (let* ((var (gs-raster-img 0))
                      (coord (isa.spirv:spv-op m isa.spirv::OpCompositeConstruct (gs-v2u32) :new (gs-val (grv-arg-of x 1)) (gs-val (grv-arg-of x 2))))
                      (img (isa.spirv:spv-op m isa.spirv::OpLoad *gs-rmem-img* :new var))
                      (v4 (isa.spirv:spv-op m isa.spirv::OpImageRead (gs-v4u32) :new img coord)))
                 (declare (type u32 var coord img v4))
                 (setf (aref *gs-id* x) (isa.spirv:spv-op m isa.spirv::OpCompositeExtract *gs-t-u32* :new v4 0)))
               (gs-refuse 2 k)))
          ((= k (grv-kind "image-store"))
           (let ((b (grv-imm-of x)))
             (declare (type u32 b))
             (cond ((and (= b 0) (> *gs-raster-mem-bits* 0))
                    (let* ((var (gs-raster-img 0)) (val (gs-val (grv-arg-of x 3)))
                           (coord (isa.spirv:spv-op m isa.spirv::OpCompositeConstruct (gs-v2u32) :new (gs-val (grv-arg-of x 1)) (gs-val (grv-arg-of x 2))))
                           (img (isa.spirv:spv-op m isa.spirv::OpLoad *gs-rmem-img* :new var))
                           (v4 (isa.spirv:spv-op m isa.spirv::OpCompositeConstruct (gs-v4u32) :new val val val val)))
                      (declare (type u32 var val coord img v4))
                      (isa.spirv:spv-op m isa.spirv::OpImageWrite img coord v4)))
                   ((and (= b 2) (> *gs-raster-mem-bits* 0))
                    (macrolet ((ch (sh)
                                 (let ((v (if (= sh 0) 'val `(isa.spirv:spv-op m isa.spirv::OpShiftRightLogical *gs-t-u32* :new val (gs-u32 ,sh)))))
                                   `(isa.spirv:spv-op m isa.spirv::OpFMul *gs-t-f32* :new
                                                      (isa.spirv:spv-op m isa.spirv::OpConvertUToF *gs-t-f32* :new
                                                                        (isa.spirv:spv-op m isa.spirv::OpBitwiseAnd *gs-t-u32* :new ,v (gs-u32 255))) sc))))
                      (let* ((var (gs-raster-img 2)) (val (gs-val (grv-arg-of x 3))) (sc (gs-const 2 (f32-bits (/ 1.0 255.0))))
                             (coord (isa.spirv:spv-op m isa.spirv::OpCompositeConstruct (gs-v2u32) :new (gs-val (grv-arg-of x 1)) (gs-val (grv-arg-of x 2))))
                             (v4 (isa.spirv:spv-op m isa.spirv::OpCompositeConstruct (gs-v4f32) :new (ch 0) (ch 8) (ch 16) (gs-const 2 #x3F800000)))
                             (img (isa.spirv:spv-op m isa.spirv::OpLoad *gs-rout-img* :new var)))
                        (declare (type u32 var val sc coord v4 img))
                        (setq *gs-float* 1)
                        (isa.spirv:spv-op m isa.spirv::OpImageWrite img coord v4))))
                   (t (gs-refuse 2 k)))))
          ((and (= *gs-spvxl* 1) (= k (grv-kind "ffma")))
           (let ((a (gs-bitcast *gs-t-f32* (gs-val (grv-arg-of x 0))))
                 (b (gs-bitcast *gs-t-f32* (gs-val (grv-arg-of x 1))))
                 (c (gs-bitcast *gs-t-f32* (gs-val (grv-arg-of x 2)))))
             (declare (type u32 a b c))
             (cond ((= *gs-fma* 1)
                    (setq *gs-float* 1 *gs-cap-fma* 1)
                    (setf (aref *gs-id* x) (gs-bitcast *gs-t-u32* (gs-exact (isa.spirv:spv-op m isa.spirv::OpFmaKHR *gs-t-f32* :new a b c)))))
                   ((= *gs-relaxed* 1)
                    (setq *gs-float* 1 *gs-approx* (+ *gs-approx* 1))
                    (setf (aref *gs-id* x) (gs-bitcast *gs-t-u32*
                                                       (gs-exact (isa.spirv:spv-op m isa.spirv::OpFAdd *gs-t-f32* :new
                                                                                   (gs-exact (isa.spirv:spv-op m isa.spirv::OpFMul *gs-t-f32* :new a b)) c)))))
                   (t (gs-refuse 1 k)))))
          ((and (= *gs-spvxl* 1) (or (= k (grv-kind "fex2")) (= k (grv-kind "flg2")) (= k (grv-kind "fsin")) (= k (grv-kind "fcos"))))
           (if (= *gs-relaxed* 1)
               (let* ((a (gs-bitcast *gs-t-f32* (gs-val (grv-arg-of x 0))))
                      (op (cond ((= k (grv-kind "fex2")) (gs-glsl-op "Exp2"))
                                ((= k (grv-kind "flg2")) (gs-glsl-op "Log2"))
                                ((= k (grv-kind "fsin")) (gs-glsl-op "Sin"))
                                (t (gs-glsl-op "Cos"))))
                      (r (isa.spirv:spv-op m isa.spirv::OpExtInst *gs-t-f32* :new *gs-glsl* op a)))
                 (declare (type u32 a op r))
                 (setq *gs-float* 1 *gs-approx* (+ *gs-approx* 1))
                 (setf (aref *gs-id* x) (gs-bitcast *gs-t-u32* r)))
               (gs-refuse 1 k)))
          ((/= (aref *grv-p-fuse* x) 0) (grvspv-fuse-emit x (aref *grv-p-fuse* x)))
          ((= (grvspv-emit-kind x) 0)
           (if (and (= k (grv-kind "fpow")) (= *gs-allow-fpow* 1))
               (let* ((a (gs-bitcast *gs-t-f32* (gs-val (grv-arg-of x 0))))
                      (b (gs-bitcast *gs-t-f32* (gs-val (grv-arg-of x 1))))
                      (r (isa.spirv:spv-op m isa.spirv::OpExtInst *gs-t-f32* :new *gs-glsl*
                                           (gs-glsl-op "Pow") a b)))
                 (declare (type u32 a b r))
                 (setq *gs-float* 1 *gs-approx* (+ *gs-approx* 1))
                 (setf (aref *gs-id* x) (gs-bitcast *gs-t-u32* r)))
               (gs-refuse 1 k))))
    nil))

(defun gs-region (r)
  "region R's live nodes in order (an inner node a fusion absorbed not written)"
  (declare (type u32 r))
  (let ((x (aref *grv-rg-first* r)) (end (if (= r 0) *grv-n* (aref *grv-rg-end* r))))
    (declare (type u32 x end))
    (loop
      (when (or (>= x end) (/= *grvspv-why* 0)) (return))
      (when (and (= (aref *grv-region* x) r) (grv-live-p x) (= (aref *grv-p-absorbed* x) 0))
        (gs-node x))
      (setq x (+ x 1))))
  nil)

;;; ---- the module

(defun gs-begin (stage)
  "an empty module for STAGE: its header, types, interface pre-scan, main's first block"
  (declare (type u32 stage))
  (let ((m *gs-m*))
    (isa.spirv::sps-clear-module m)
    (dotimes (i 1024) (setf (aref *gs-cid* i) 0 (aref *gs-ckey* i) 0))
    (dotimes (i 512) (setf (aref *gs-c64cid* i) 0 (aref *gs-c64val* i) 0))
    (dotimes (i +gs-bindings+) (setf (aref *gs-sb* i) 0))
    (dotimes (i 32)
      (setf (aref *gs-in-var* i) 0 (aref *gs-out-var* i) 0
            (aref *gs-smp-var* i) 0 (aref *gs-smp-type* i) 0 (aref *gs-smp-img* i) 0
            (aref *gs-dim-img* i) 0 (aref *gs-dim-si* i) 0 (aref *gs-dim-ptr* i) 0
            (aref *gs-out-dirty* i) 0 (aref *gs-smp-pre-seen* i) 0
            (aref *gs-smp-pre-dim* i) 0 (aref *gs-smp-pre-flags* i) 0))
    (dotimes (i 128) (setf (aref *gs-out-comp* i) 0))
    (dotimes (i 20) (setf (aref *gs-cbank* i) 0 (aref *gs-cbank-used* i) 0 (aref *gs-cbank-size* i) 0))
    (dotimes (i 8) (setf (aref *gs-sto-var* i) 0 (aref *gs-sto-img* i) 0))
    (dotimes (x *grv-n*) (setf (aref *gs-id* x) 0))
    (setq *gs-stage* stage *gs-cn* 0 *gs-c64n* 0 *gs-float* 0 *gs-int64* 0 *gs-float64* 0 *gs-approx* 0 *gs-phi-n* 0
          *gs-t-i32* 0 *gs-t-v2f32* 0 *gs-t-v3f32* 0 *gs-t-v4f32* 0 *gs-t-v2u32* 0 *gs-t-v3u32* 0 *gs-t-v4u32* 0 *gs-t-v4i32* 0
          *gs-t-pair* 0 *gs-t-u64* 0 *gs-t-f64* 0 *gs-p-sb-u32* 0 *gs-p-uni-u32* 0 *gs-p-uni-v4f32* 0 *gs-p-uni-f32* 0
          *gs-p-in-v3u32* 0 *gs-p-in-v4f32* 0 *gs-p-in-v2f32* 0 *gs-p-in-bool* 0 *gs-p-in-u32* 0
          *gs-p-out-v4f32* 0 *gs-p-out-f32* 0 *gs-p-img-u32* 0 *gs-params* 0 *gs-wgid* 0 *gs-lid* 0 *gs-gid* 0 *gs-sg-lid* 0 *gs-harness-sb* 0 *gs-p-harness-u32* 0 *gs-clip-var* 0
          *gs-depth-out* 0 *gs-clip-cap* 0 *gs-demote* 0 *gs-cap-1d* 0 *gs-cap-cube-arr* 0 *gs-cap-query* 0 *gs-cap-ext-img* 0
          *gs-cap-fma* 0 *gs-cap-subgroup* 0 *gs-cap-quad* 0 *gs-last-deriv* 0 *gs-color-in-var* 0 *gs-color-in-img* 0 *gs-lds-var* 0 *gs-p-wg-u32* 0
          *gs-pool-var* 0 *gs-priv-var* 0 *gs-p-priv-u32* 0 *gs-rmem-img* 0 *gs-rmem-var* 0 *gs-rout-img* 0 *gs-rout-var* 0)
    (if (= *gs-use-iface* 0)
        (let ((f *gs-iface*))
          (shade-iface-reset f stage)
          (cond ((= stage (gfx-code shade-stage vertex))
                 (dotimes (s 32)
                   (shade-iface-input f s (gfx-code shade-slot attribute) s 0)
                   (shade-iface-output f s (if (= s 0) (gfx-code shade-slot position) (gfx-code shade-slot varying)) s)))
                ((= stage (gfx-code shade-stage fragment))
                 (dotimes (s 32)
                   (shade-iface-input f s (if (= s 0) (gfx-code shade-slot frag-coord) (gfx-code shade-slot varying)) s 0))
                 (dotimes (s 8) (shade-iface-output f s (gfx-code shade-slot color) s))
                 (shade-iface-output f 8 (gfx-code shade-slot depth) 0)
                 (shade-iface-output f 16 (gfx-code shade-slot depth) 0))))
        (setf (sif-in-used *gs-iface*) 0 (sif-out-used *gs-iface*) 0 (sif-sampler-used *gs-iface*) 0
              (sif-kills *gs-iface*) 0 (sif-derivatives *gs-iface*) 0))
    ;; pre-scan live cbank usage/sizes and last derivative/implicit-sample node index
    (dotimes (x *grv-n*)
      (when (and (grv-live-p x) (= (aref *grv-p-absorbed* x) 0))
        (let ((k (aref *grv-kind* x)))
          (declare (type u32 k))
          (cond ((= k (grv-kind "cbank"))
                 (let ((b (grv-imm-of x)) (idx (grv-arg-of x 0)))
                   (declare (type u32 b idx))
                   (when (< b 20)
                     (setf (aref *gs-cbank-used* b) 1)
                     (if (= (aref *grv-kind* idx) (grv-kind "const"))
                         (let ((need (+ (ash (grv-imm-of idx) -2) 1)))
                           (declare (type u32 need))
                           (when (> need (aref *gs-cbank-size* b)) (setf (aref *gs-cbank-size* b) need)))
                         (when (< (aref *gs-cbank-size* b) 512) (setf (aref *gs-cbank-size* b) 512))))))
                ((or (= k (grv-kind "ddx")) (= k (grv-kind "ddy"))
                     (= k (grv-kind "quad-swap")) (= k (grv-kind "quad-bcast")))
                 (setq *gs-last-deriv* x))
                ((= k (grv-kind "sample"))
                 (let* ((imm (grv-imm-of x)) (unit (logand imm #xFF)) (dim (logand (ash imm -8) 15))
                        (lod (logand (ash imm -12) 15)) (flags (logand (ash imm -16) #xFF))
                        (what (logand (ash imm -24) 7)))
                   (declare (type u32 imm unit dim lod flags what))
                   (when (and (/= what 3) (< unit 32) (= (aref *gs-smp-pre-seen* unit) 0))
                     (setf (aref *gs-smp-pre-seen* unit) 1
                           (aref *gs-smp-pre-dim* unit) dim
                           (aref *gs-smp-pre-flags* unit)
                           (if (= what 1) (logand flags (lognot +shade-sample-shadow+)) flags)))
                   (when (and (= what 0) (= stage (gfx-code shade-stage fragment))
                              (or (= lod (gfx-code shade-lod implicit)) (= lod (gfx-code shade-lod bias))))
                     (setq *gs-last-deriv* x))))))))
    (dotimes (b 20)
      (when (= (aref *gs-cbank-used* b) 1)
        (let ((sz (if (and (= *gs-use-iface* 1) (< b 2)) (aref (sif-bank-size *gs-iface*) b) 0)))
          (declare (type u32 sz))
          (when (> sz (aref *gs-cbank-size* b)) (setf (aref *gs-cbank-size* b) sz))
          (when (= (aref *gs-cbank-size* b) 0) (setf (aref *gs-cbank-size* b) 16)))))
    (isa.spirv:spv-op m isa.spirv::OpCapability 'isa.spirv::Shader)
    (setq *gs-glsl* (isa.spirv:spv-op m isa.spirv::OpExtInstImport :new "GLSL.std.450"))
    (isa.spirv:spv-op m isa.spirv::OpMemoryModel 'isa.spirv::Logical 'isa.spirv::GLSL450)
    (setq *gs-main* (isa.spirv::spv-id m)
          *gs-t-void* (isa.spirv:spv-op m isa.spirv::OpTypeVoid :new)
          *gs-t-u32* (isa.spirv:spv-op m isa.spirv::OpTypeInt :new 32 0)
          *gs-t-bool* (isa.spirv:spv-op m isa.spirv::OpTypeBool :new)
          *gs-t-f32* (isa.spirv:spv-op m isa.spirv::OpTypeFloat :new 32))
    (when (= *gs-spvxl* 1)
      (gs-i32-type)
      (gs-v4f32)
      (gs-v4i32))
    (setq *gs-t-fn* (isa.spirv:spv-op m isa.spirv::OpTypeFunction :new *gs-t-void*))
    (isa.spirv:spv-op m isa.spirv::OpFunction *gs-t-void* *gs-main* 'isa.spirv::None *gs-t-fn*)
    (gs-label (isa.spirv::spv-id m))
    nil))

(defun gs-finish (spec-wg spec-wg-id spec-wg-default)
  "main ended, the entry point (its Input/Output interface), execution modes and capabilities: the
   module in *GS-WORDS* -> its words, 0 when a section was full"
  (declare (type u32 spec-wg spec-wg-id spec-wg-default))
  (let ((m *gs-m*)
        (is-compute (or (= *gs-stage* (gfx-code shade-stage compute)) (= *gs-harness* 1)))
        (is-frag (and (= *gs-stage* (gfx-code shade-stage fragment)) (= *gs-harness* 0))))
    (gs-flush-outputs)
    (isa.spirv:spv-op m isa.spirv::OpReturn)
    (isa.spirv:spv-op m isa.spirv::OpFunctionEnd)
    (let ((at (isa.spirv:spv-open m :entry isa.spirv::OpEntryPoint)))
      (isa.spirv::spv-put m :entry (cond (is-compute (isa.spirv::spv-enum ExecutionModel GLCompute))
                                         (is-frag (isa.spirv::spv-enum ExecutionModel Fragment))
                                         (t (isa.spirv::spv-enum ExecutionModel Vertex))))
      (isa.spirv::spv-put m :entry *gs-main*)
      (isa.spirv::spv-put m :entry #x6E69616D)       ; "main"
      (isa.spirv::spv-put m :entry 0)
      (unless (= *gs-wgid* 0) (isa.spirv::spv-put m :entry *gs-wgid*))
      (unless (= *gs-lid* 0) (isa.spirv::spv-put m :entry *gs-lid*))
      (unless (= *gs-gid* 0) (isa.spirv::spv-put m :entry *gs-gid*))
      (unless (= *gs-sg-lid* 0) (isa.spirv::spv-put m :entry *gs-sg-lid*))
      (dotimes (i 32)
        (let ((v (aref *gs-in-var* i)))
          (declare (type u32 v))
          (unless (= v 0) (isa.spirv::spv-put m :entry v))))
      (let ((clip-done 0))
        (declare (type u32 clip-done))
        (dotimes (i 32)
          (let ((v (aref *gs-out-var* i)))
            (declare (type u32 v))
            (when (and (/= v 0) (not (and (= v *gs-clip-var*) (= clip-done 1))))
              (when (= v *gs-clip-var*) (setq clip-done 1))
              (isa.spirv::spv-put m :entry v)))))
      (isa.spirv:spv-close m :entry at))
    (cond ((= *gs-harness* 1)
           (isa.spirv:spv-op m isa.spirv::OpExecutionMode *gs-main* 'isa.spirv::LocalSize 64 1 1))
          (is-compute
           (if (/= spec-wg 0)
               (let* ((wg-def (if (= spec-wg-default 0) 1 spec-wg-default))
                      (wg-x (isa.spirv:spv-op m isa.spirv::OpSpecConstant *gs-t-u32* :new wg-def))
                      (one (gs-u32 1))
                      (wg-v (isa.spirv:spv-op m isa.spirv::OpSpecConstantComposite (gs-v3u32) :new wg-x one one)))
                 (declare (type u32 wg-def wg-x one wg-v))
                 (isa.spirv:spv-op m isa.spirv::OpDecorate wg-x 'isa.spirv::SpecId spec-wg-id)
                 (isa.spirv:spv-op m isa.spirv::OpDecorate wg-v 'isa.spirv::BuiltIn 'isa.spirv::WorkgroupSize))
               (if (> *gs-local-x* 0)
                   (isa.spirv:spv-op m isa.spirv::OpExecutionMode *gs-main* 'isa.spirv::LocalSize
                                     *gs-local-x* (max 1 *gs-local-y*) (max 1 *gs-local-z*))
                   (isa.spirv:spv-op m isa.spirv::OpExecutionMode *gs-main* 'isa.spirv::LocalSize
                                     (ash 1 *grv-group-log2*) 1 1))))
          (is-frag
           (isa.spirv:spv-op m isa.spirv::OpExecutionMode *gs-main* 'isa.spirv::OriginUpperLeft)
           (when (= *gs-depth-out* 1)
             (isa.spirv:spv-op m isa.spirv::OpExecutionMode *gs-main* 'isa.spirv::DepthReplacing))))
    (macrolet ((cap (v c) `(when (= ,v 1) (isa.spirv:spv-op m isa.spirv::OpCapability ',c))))
      (cap *gs-int64* isa.spirv::Int64) (cap *gs-float64* isa.spirv::Float64)
      (cap *gs-cap-ext-img* isa.spirv::StorageImageExtendedFormats) (cap *gs-clip-cap* isa.spirv::ClipDistance)
      (cap *gs-cap-1d* isa.spirv::Sampled1D) (cap *gs-cap-cube-arr* isa.spirv::SampledCubeArray)
      (cap *gs-cap-query* isa.spirv::ImageQuery)
      (cap *gs-cap-subgroup* isa.spirv::GroupNonUniform)
      (cap *gs-cap-quad* isa.spirv::GroupNonUniformQuad))
    (when (= *gs-demote* 1)
      (isa.spirv:spv-op m isa.spirv::OpCapability 'isa.spirv::DemoteToHelperInvocation)
      (isa.spirv:spv-op m isa.spirv::OpExtension "SPV_EXT_demote_to_helper_invocation"))
    (when (= *gs-cap-fma* 1)
      (isa.spirv:spv-op m isa.spirv::OpCapability 'isa.spirv::FMAKHR)
      (isa.spirv:spv-op m isa.spirv::OpExtension "SPV_KHR_fma"))
    (when (= *gs-reconverge* 1)
      (isa.spirv:spv-op m isa.spirv::OpExtension "SPV_KHR_maximal_reconvergence")
      (isa.spirv:spv-op m isa.spirv::OpExecutionMode *gs-main* 'isa.spirv::MaximallyReconvergesKHR))
    (if (= *gs-spvxl* 1)
        (when (and (= *gs-float* 1) (or (= *gs-nan-preserve* 1) (/= *gs-denorm* 0)))
          (when (= *gs-nan-preserve* 1)
            (isa.spirv:spv-op m isa.spirv::OpCapability 'isa.spirv::SignedZeroInfNanPreserve)
            (isa.spirv:spv-op m isa.spirv::OpExecutionMode *gs-main* 'isa.spirv::SignedZeroInfNanPreserve 32)
            (when (= *gs-float64* 1)
              (isa.spirv:spv-op m isa.spirv::OpExecutionMode *gs-main* 'isa.spirv::SignedZeroInfNanPreserve 64)))
          (cond ((= *gs-denorm* 1)
                 (isa.spirv:spv-op m isa.spirv::OpCapability 'isa.spirv::DenormPreserve)
                 (isa.spirv:spv-op m isa.spirv::OpExecutionMode *gs-main* 'isa.spirv::DenormPreserve 32))
                ((= *gs-denorm* 2)
                 (isa.spirv:spv-op m isa.spirv::OpCapability 'isa.spirv::DenormFlushToZero)
                 (isa.spirv:spv-op m isa.spirv::OpExecutionMode *gs-main* 'isa.spirv::DenormFlushToZero 32)))
          (isa.spirv:spv-op m isa.spirv::OpExtension "SPV_KHR_float_controls"))
        (when (and (= *gs-float* 1) (or (= *gs-denorm-preserve* 1) (= *gs-nan-preserve* 1)))
          (when (= *gs-denorm-preserve* 1) (isa.spirv:spv-op m isa.spirv::OpCapability 'isa.spirv::DenormPreserve))
          (when (= *gs-nan-preserve* 1) (isa.spirv:spv-op m isa.spirv::OpCapability 'isa.spirv::SignedZeroInfNanPreserve))
          (isa.spirv:spv-op m isa.spirv::OpExtension "SPV_KHR_float_controls")
          (when (= *gs-denorm-preserve* 1) (isa.spirv:spv-op m isa.spirv::OpExecutionMode *gs-main* 'isa.spirv::DenormPreserve 32))
          (when (= *gs-nan-preserve* 1) (isa.spirv:spv-op m isa.spirv::OpExecutionMode *gs-main* 'isa.spirv::SignedZeroInfNanPreserve 32))))
    (isa.spirv:spv-finish m *gs-words*
                          (if (and (= *gs-spvxl* 1) (= *gs-cap-subgroup* 0) (= *gs-cap-quad* 0))
                              #x00010000 #x00010300))))

(defun grvspv-compile-stage-raw (stage spec-wg spec-wg-id spec-wg-default)
  "lower the active grv graph for STAGE (shade-stage code) -> words in *GS-WORDS*, or 0 (*GRVSPV-WHY*)"
  (declare (type u32 stage spec-wg spec-wg-id spec-wg-default))
  (setq *grvspv-why* 0 *grvspv-why-kind* 0 *gs-words-n* 0)
  (grv-expand-graph *grvspv-expanded* +grvspv-expand-slot+)
  (when (/= *grv-full* 0) (gs-refuse 4 0) (return-from grvspv-compile-stage-raw 0))
  (grv-dead)
  (when (= (grv-p-outs 1 0 1) 1) (gs-refuse 4 0) (return-from grvspv-compile-stage-raw 0))
  (grv-p-fuse grvspv-fuse-match grvspv-fuse-inner)
  (gs-begin stage)
  (gs-region 0)
  (when (/= *grvspv-why* 0) (return-from grvspv-compile-stage-raw 0))
  (let ((n (gs-finish spec-wg spec-wg-id spec-wg-default)))
    (declare (type u32 n))
    (when (= n 0) (gs-refuse 4 0))
    (setq *gs-words-n* n)
    n))

(defun grvspv-compile-stage (stage)
  "lower the active grv graph for STAGE (vertex, fragment, or compute) -> words in *GS-WORDS*, or 0"
  (declare (type u32 stage))
  (grvspv-compile-stage-raw stage *gs-spec-wg* *gs-spec-wg-id* *gs-spec-wg-default*))

(defun grvspv-compile-iface (stage &key (sb-set 0) (sb-base 0) (sb-readonly 1) (img-set 0) (img-base 20)
                                        (lds-dwords 0) (local-x 0) (local-y 0) (local-z 0)
                                        (nan-preserve 0) (allow-fpow 0))
  "lower the active grv graph using *GS-IFACE* with explicit binding/stage knobs -> words in *GS-WORDS*, or 0"
  (declare (type u32 stage sb-set sb-base sb-readonly img-set img-base lds-dwords local-x local-y local-z nan-preserve allow-fpow))
  (setq *gs-use-iface* 1 *gs-harness* 0 *gs-denorm-preserve* 0
        *gs-sb-set* sb-set *gs-sb-base* sb-base *gs-sb-readonly* sb-readonly
        *gs-sb-flat* 0 *gs-const-pool-words* 0 *gs-priv-words* 0 *gs-raster-mem-bits* 0
        *gs-img-set* img-set *gs-img-base* img-base
        *gs-lds-dwords* lds-dwords *gs-local-x* local-x *gs-local-y* local-y *gs-local-z* local-z
        *gs-nan-preserve* nan-preserve *gs-allow-fpow* allow-fpow)
  (prog1 (grvspv-compile-stage-raw stage 0 0 0) (setq *gs-use-iface* 0)))

(defun grvspv-compile-vs () (grvspv-compile-stage-raw (gfx-code shade-stage vertex) 0 0 0))
(defun grvspv-compile-fs () (grvspv-compile-stage-raw (gfx-code shade-stage fragment) 0 0 0))

(defmacro define-grvspv-spvxl ()
  `(progn
     (defun gs-copy-module (dst src)
       "Copy populated sections of spv-module SRC into DST in place."
       (declare (type isa.spirv:spv-module dst src))
       ,@(loop for s in isa.spirv::*spv-sections*
               for arr = (isa.spirv::spv-sec-sym (first s) "")
               for cnt = (isa.spirv::spv-sec-sym (first s) "-N")
               collect `(let ((n (,cnt src)))
                          (declare (type u32 n))
                          (setf (,cnt dst) n)
                          (dotimes (i n) (setf (aref (,arr dst) i) (aref (,arr src) i)))))
       (setf (isa.spirv::spvm-bound dst) (isa.spirv::spvm-bound src)
             (isa.spirv::spvm-overflow dst) (isa.spirv::spvm-overflow src))
       nil)
     (defun grvspv-compile-spvxl (stage sh out-words harness sb-set sb-base sb-readonly sb-clamp
                                        cbank-set cbank-range nan-preserve denorm fma relaxed reconverge force-float &optional (origin-bottom 0))
       "Lower the active grv graph into SPV-SHADER SH (module, iface, and adapter fields) and OUT-WORDS -> word count, or 0."
       (declare (type u32 stage harness sb-set sb-base sb-readonly sb-clamp cbank-set cbank-range
                      nan-preserve denorm fma relaxed reconverge force-float origin-bottom)
                (type isa.spirv::spv-shader sh)
                (type (simple-array (unsigned-byte 32) (,(isa.spirv::spv-total-words))) out-words))
       (let ((n 0))
         (declare (type u32 n))
         (shade-iface-copy *gs-iface* (isa.spirv::sps-iface sh))
         (setq *gs-spvxl* 1 *gs-use-iface* 1 *gs-harness* harness
               *gs-sb-set* sb-set *gs-sb-base* sb-base *gs-sb-readonly* sb-readonly *gs-sb-clamp* sb-clamp
               *gs-sb-flat* 0 *gs-const-pool-words* 0 *gs-priv-words* 0 *gs-raster-mem-bits* 0
               *gs-cbank-set* cbank-set *gs-cbank-range* cbank-range
               *gs-nan-preserve* nan-preserve *gs-denorm* denorm *gs-denorm-preserve* (if (= denorm 1) 1 0)
               *gs-fma* fma *gs-relaxed* relaxed *gs-reconverge* reconverge
               *gs-allow-fpow* relaxed *gs-lds-dwords* 0 *gs-local-x* 0 *gs-local-y* 0 *gs-local-z* 0 *gs-origin-bottom* origin-bottom)
         (setq *grvspv-why* 0 *grvspv-why-kind* 0 *gs-words-n* 0)
         (if (= relaxed 0)
             (grv-expand-graph (grv-exact-expand-fill *grvspv-expanded*) 0)
             (grv-expand-graph *grvspv-expanded* +grvspv-expand-slot+))
         (cond
           ((/= *grv-full* 0) (gs-refuse 4 0))
           (t
            (grv-dead)
            (when (= (grv-has-store-p 1) 1) (setq *gs-sb-readonly* 0))
            (if (= (grv-p-outs 1 0 1) 1)
                (gs-refuse 4 0)
                (progn
                  (grv-p-fuse grvspv-fuse-match grvspv-fuse-inner)
                  (gs-begin stage)
                  (gs-region 0)
                  (when (= *grvspv-why* 0)
                    (when (= force-float 1) (setq *gs-float* 1))
                    (setq n (gs-finish 0 0 0))
                    (when (= n 0) (gs-refuse 4 0))
                    (setq *gs-words-n* n))))))
         (when (> n 0)
           (gs-copy-module (isa.spirv::sps-m sh) *gs-m*)
           (shade-iface-copy (isa.spirv::sps-iface sh) *gs-iface*)
           (dotimes (i n) (setf (aref out-words i) (aref *gs-words* i)))
           (setf (isa.spirv::sps-stage sh) (logand stage #xFF)
                 (isa.spirv::sps-main sh) *gs-main*
                 (isa.spirv::sps-glsl-id sh) *gs-glsl*
                 (isa.spirv::sps-t-void sh) *gs-t-void*
                 (isa.spirv::sps-t-fn sh) *gs-t-fn*
                 (isa.spirv::sps-t-bool sh) *gs-t-bool*
                 (isa.spirv::sps-t-f32 sh) *gs-t-f32*
                 (isa.spirv::sps-t-i32 sh) *gs-t-i32*
                 (isa.spirv::sps-t-u32 sh) *gs-t-u32*
                 (isa.spirv::sps-t-v4f32 sh) *gs-t-v4f32*
                 (isa.spirv::sps-t-v4i32 sh) *gs-t-v4i32*
                 (isa.spirv::sps-t-v4u32 sh) *gs-t-v4u32*
                 (isa.spirv::sps-t-f64 sh) *gs-t-f64*
                 (isa.spirv::sps-harness sh) (logand harness 1)
                 (isa.spirv::sps-nan-preserve sh) (if (= *gs-float* 1) (logand nan-preserve 1) 0)
                 (isa.spirv::sps-denorm sh) (if (= *gs-float* 1) (logand denorm #xFF) 0)
                 (isa.spirv::sps-fma sh) (logand *gs-cap-fma* 1))
           (dotimes (i 32)
             (setf (aref (isa.spirv::sps-in-var sh) i) (aref *gs-in-var* i)
                   (aref (isa.spirv::sps-out-var sh) i) (aref *gs-out-var* i)))
           (dotimes (i 20)
             (setf (aref (isa.spirv::sps-sampler-var sh) i) (aref *gs-smp-var* i)
                   (aref (isa.spirv::sps-sampler-type sh) i) (aref *gs-smp-type* i)
                   (aref (isa.spirv::sps-image-type sh) i) (aref *gs-smp-img* i))))
         (setq *gs-spvxl* 0 *gs-use-iface* 0
               *gs-harness* 0 *gs-sb-clamp* 0 *gs-cbank-set* 1 *gs-cbank-range* 0
               *gs-fma* 0 *gs-relaxed* 0 *gs-reconverge* 0 *gs-denorm* 0 *gs-denorm-preserve* 1 *gs-origin-bottom* 0)
         n))))
(define-grvspv-spvxl)

(defun grvspv-compile (&key (spec-wg *gs-spec-wg*) (spec-wg-id *gs-spec-wg-id*) (spec-wg-default *gs-spec-wg-default*))
  "the graph (its roots given) as a GLCompute module in *GS-WORDS* -> its words, or 0 (*GRVSPV-WHY*)"
  (declare (type u32 spec-wg spec-wg-id spec-wg-default))
  (macrolet ((with-saved (binds &body body)
               (let ((sv (loop for (v _) in binds collect (gensym "S"))))
                 `(let ,(mapcar (lambda (s b) `(,s ,(first b))) sv binds)
                    (declare (type u32 ,@sv))
                    (setq ,@(loop for (v val) in binds append (list v val)))
                    (let ((r (progn ,@body)))
                      (declare (type u32 r))
                      (setq ,@(loop for (v _) in binds for s in sv append (list v s)))
                      r)))))
    (with-saved ((*gs-use-iface* 0) (*gs-harness* 0) (*gs-nan-preserve* 1) (*gs-denorm-preserve* 1)
                 (*gs-sb-readonly* 0) (*gs-lds-dwords* 0) (*gs-local-x* 0) (*gs-local-y* 0) (*gs-local-z* 0)
                 (*gs-sb-flat* 0) (*gs-const-pool-words* 0) (*gs-priv-words* 0) (*gs-raster-mem-bits* 0))
      (grvspv-compile-stage-raw (gfx-code shade-stage compute) spec-wg spec-wg-id spec-wg-default))))
