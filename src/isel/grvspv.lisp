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
;;;; Memory: binding B is a storage buffer of u32 words (set 2, binding B: a Block of one runtime array),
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

  (define-isel-host :spv-grv
    :tiles grvspv-tiles :leaf-p grvspv-leaf-p :cost spv-scalar-tile-cost :operand gpu-operand-value
    :bind-target spv-daz-bind-target :alternatives spv-scalar-exact-alternatives
    :partial t :expand t :floats t :trees t))

;;; ---- build time: the plans file's form

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun grvspv-tile-of (op n)
    "the :spv-grv tile of plan form OP with N operands"
    (or (find-if (lambda (tl) (and (equal (getf tl :op) op) (= (length (getf tl :okinds)) n))) (grvspv-tiles))
        (error "grvspv: no tile ~S of ~D operands" op n)))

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

(defmacro define-grvspv-plans (host kinds fusions &optional expand)
  "the back end's switches from grvrules.lisp's plans (the file cmake/grvspv.lisp writes); EXPAND the kinds of
   no form that grvexp.lisp expands; a kind of no plan and no expansion is refused (*GRVSPV-WHY* 1)"
  (declare (ignore host))
  `(progn
     (grv-populate-expand-table *grvspv-expanded* :spv ,@expand)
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
(defconstant +gs-samplers+ 32 "combined image sampler bindings 0 .. 31")
(defconstant +gs-io-slots+ 32 "graphics stage input/output slots 0 .. 31")
(defconstant +gs-consts+ 1024 "constants made in a module at most (a power of two)")
(defconstant +gs-phis+ 4096 "θ values carried at once (nested loops' together)")

(defmacro define-grvspv-module ()
  `(progn
     (declaim (type isa.spirv:spv-module *gs-m*)
              (type (simple-array (unsigned-byte 32) (,(isa.spirv::spv-total-words))) *gs-words*))
     (defvar *gs-m* (isa.spirv::make-spv-module))
     (defvar *gs-words* (isa.spirv::make-spv-words) "the module written (SPV-FINISH)")))
(define-grvspv-module)
(declaim (type (simple-array u32 (65536)) *gs-id*)
         (type (simple-array u32 (16)) *gs-sb* *gs-cbank* *gs-cb-ptr* *gs-cbank-size*)
         (type (simple-array u32 (32)) *gs-in-var* *gs-out-var* *gs-sampler-var* *gs-sampler-type* *gs-image-type*)
         (type (simple-array u32 (16)) *gs-dim-image* *gs-dim-sampled*)
         (type (simple-array u8 (32)) *gs-in-kind* *gs-in-index* *gs-in-interp* *gs-out-kind* *gs-out-index*)
         (type (simple-array (unsigned-byte 64) (1024)) *gs-ckey*)
         (type (simple-array u32 (1024)) *gs-cid*)
         (type (simple-array u64 (512)) *gs-c64val*)
         (type (simple-array u32 (512)) *gs-c64cid*)
         (type (simple-array u32 (4096)) *gs-phi-at*)
         (type u32 *grvspv-why* *grvspv-why-kind* *gs-stage* *gs-block* *gs-cn* *gs-c64n* *gs-float* *gs-int64*
               *gs-ban-srem* *gs-spec-wg* *gs-spec-wg-id* *gs-spec-wg-default* *gs-approx* *gs-phi-n* *gs-main*
               *gs-glsl* *gs-t-void* *gs-t-fn* *gs-t-u32* *gs-t-u64* *gs-t-bool* *gs-t-f32* *gs-t-v2f32*
               *gs-t-v3f32* *gs-t-v4f32* *gs-t-v2u32* *gs-t-v3u32* *gs-t-pair* *gs-p-sb-u32* *gs-p-uni-u32*
               *gs-p-in-v3u32* *gs-p-in-v4f32* *gs-p-in-f32* *gs-p-in-bool* *gs-p-out-v4f32* *gs-p-out-f32*
               *gs-clip-var* *gs-depth-used* *gs-image-query* *gs-harness* *gs-cbank-set* *gs-iface-custom*
               *gs-in-used* *gs-out-used* *gs-sampler-mask* *gs-words-n*))
(defvar *gs-id* (make-array 65536 :element-type 'u32 :initial-element 0) "a node's value: its SPIR-V id, 0 none")
(defvar *gs-sb* (make-array 16 :element-type 'u32 :initial-element 0) "binding B's variable, 0 not made")
(defvar *gs-cbank* (make-array 16 :element-type 'u32 :initial-element 0))
(defvar *gs-cb-ptr* (make-array 16 :element-type 'u32 :initial-element 0))
(defvar *gs-cbank-size* (make-array 16 :element-type 'u32 :initial-element 4096))
(defvar *gs-in-var* (make-array 32 :element-type 'u32 :initial-element 0))
(defvar *gs-out-var* (make-array 32 :element-type 'u32 :initial-element 0))
(defvar *gs-sampler-var* (make-array 32 :element-type 'u32 :initial-element 0))
(defvar *gs-sampler-type* (make-array 32 :element-type 'u32 :initial-element 0))
(defvar *gs-image-type* (make-array 32 :element-type 'u32 :initial-element 0))
(defvar *gs-dim-image* (make-array 16 :element-type 'u32 :initial-element 0))
(defvar *gs-dim-sampled* (make-array 16 :element-type 'u32 :initial-element 0))
(defvar *gs-in-kind* (make-array 32 :element-type 'u8 :initial-element 0))
(defvar *gs-in-index* (make-array 32 :element-type 'u8 :initial-element 0))
(defvar *gs-in-interp* (make-array 32 :element-type 'u8 :initial-element 0))
(defvar *gs-out-kind* (make-array 32 :element-type 'u8 :initial-element 0))
(defvar *gs-out-index* (make-array 32 :element-type 'u8 :initial-element 0))
(defvar *gs-ckey* (make-array 1024 :element-type '(unsigned-byte 64) :initial-element 0)
  "a constant's key: its kind (0 u32, 1 bool, 2 f32) << 32 | its bits")
(defvar *gs-cid* (make-array 1024 :element-type 'u32 :initial-element 0) "its id, 0 a free slot")
(defvar *gs-c64val* (make-array 512 :element-type 'u64 :initial-element 0) "64-bit constant values")
(defvar *gs-c64cid* (make-array 512 :element-type 'u32 :initial-element 0) "64-bit constant ids, 0 a free slot")
(defvar *gs-phi-at* (make-array 4096 :element-type 'u32 :initial-element 0)
  "a θ header's OpPhi: its first word in the code section (its next value written after the body)")
(defparameter *grvspv-why* 0 "0, or why the last graph was refused (header)")
(defparameter *grvspv-why-kind* 0 "the kind refused (*GRVSPV-WHY* 1 and 2)")
(defparameter *gs-stage* (gfx-code shade-stage compute) "active shade-stage (compute, vertex, or fragment)")
(defparameter *gs-block* 0 "the label of the block being written")
(defparameter *gs-cn* 0)
(defparameter *gs-c64n* 0)
(defparameter *gs-float* 0 "1: the module has a float form")
(defparameter *gs-int64* 0 "1: the module uses 64-bit integer types or ops (OpCapability Int64)")
(defparameter *gs-ban-srem* 0 "1: expand signed OpSRem via OpSDiv/OpIMul/OpISub when active slot bans OpSRem (bans.h)")
(defparameter *gs-spec-wg* 0 "1: emit SpecId specialization-constant BuiltIn WorkgroupSize instead of LocalSize")
(defparameter *gs-spec-wg-id* 0 "SpecId for BuiltIn WorkgroupSize X component when *GS-SPEC-WG* is 1")
(defparameter *gs-spec-wg-default* 0 "default WorkgroupSize X specialization constant value when *GS-SPEC-WG* is 1 (0 = runtime/subgroup specialization)")
(defparameter *gs-approx* 0 "the nodes written by an approximate form (the unsafe float model)")
(defparameter *gs-phi-n* 0)
(defparameter *gs-words-n* 0 "the words of the module written last")
(defparameter *gs-main* 0)
(defparameter *gs-glsl* 0 "GLSL.std.450's id")
(defparameter *gs-t-void* 0)
(defparameter *gs-t-fn* 0)
(defparameter *gs-t-u32* 0)
(defparameter *gs-t-u64* 0)
(defparameter *gs-t-bool* 0)
(defparameter *gs-t-f32* 0)
(defparameter *gs-t-v2f32* 0 "made at its first use, as the others below")
(defparameter *gs-t-v3f32* 0) (defparameter *gs-t-v4f32* 0)
(defparameter *gs-t-v2u32* 0) (defparameter *gs-t-v3u32* 0)
(defparameter *gs-t-pair* 0 "struct { u32, u32 } (OpUMulExtended's)")
(defparameter *gs-p-sb-u32* 0 "a pointer to a storage buffer's word")
(defparameter *gs-p-uni-u32* 0 "a pointer to a parameter word")
(defparameter *gs-p-in-v3u32* 0) (defparameter *gs-p-in-v4f32* 0)
(defparameter *gs-p-in-f32* 0) (defparameter *gs-p-in-bool* 0)
(defparameter *gs-p-out-v4f32* 0) (defparameter *gs-p-out-f32* 0)
(defparameter *gs-params* 0 "the parameters' variable")
(defparameter *gs-wgid* 0 "WorkgroupId's variable")
(defparameter *gs-lid* 0 "LocalInvocationId's variable")
(defparameter *gs-gid* 0 "GlobalInvocationId's variable")
(defparameter *gs-clip-var* 0 "ClipDistance output array variable")
(defparameter *gs-depth-used* 0 "1: module writes a depth output")
(defparameter *gs-image-query* 0 "1: module emitted OpCapability ImageQuery")
(defparameter *gs-harness* 0 "1: compile graphics stage as GLCompute harness over storage buffer 0")
(defparameter *gs-cbank-set* 1 "DescriptorSet for cbank uniform buffers")
(defparameter *gs-iface-custom* 0 "1: custom stage interface slots configured")
(defparameter *gs-in-used* 0 "bitmask of input slots read by the compiled module")
(defparameter *gs-out-used* 0 "bitmask of output slots written by the compiled module")
(defparameter *gs-sampler-mask* 0 "bitmask of texture units sampled by the compiled module")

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
    (setq *gs-int64* 1
          *gs-t-u64* (isa.spirv:spv-op *gs-m* isa.spirv::OpTypeInt :new 64 0)))
  *gs-t-u64*)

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

(defun gs-v2f32 ()
  (when (= *gs-t-v2f32* 0) (setq *gs-t-v2f32* (isa.spirv:spv-op *gs-m* isa.spirv::OpTypeVector :new *gs-t-f32* 2)))
  *gs-t-v2f32*)

(defun gs-v3u32 ()
  (when (= *gs-t-v3u32* 0) (setq *gs-t-v3u32* (isa.spirv:spv-op *gs-m* isa.spirv::OpTypeVector :new *gs-t-u32* 3)))
  *gs-t-v3u32*)

(defun gs-mulhi (signed a b)
  "the high word of A * B (SIGNED 1: OpSMulExtended, else OpUMulExtended)"
  (declare (type u32 signed a b))
  (when (= *gs-t-pair* 0)
    (setq *gs-t-pair* (isa.spirv:spv-op *gs-m* isa.spirv::OpTypeStruct :new *gs-t-u32* *gs-t-u32*)))
      (let ((r (if (= signed 1) (isa.spirv:spv-op *gs-m* isa.spirv::OpSMulExtended *gs-t-pair* :new a b)
                   (isa.spirv:spv-op *gs-m* isa.spirv::OpUMulExtended *gs-t-pair* :new a b))))
        (declare (type u32 r)) (isa.spirv:spv-op *gs-m* isa.spirv::OpCompositeExtract *gs-t-u32* :new r 1)))

(defun gs-unpack-half (u)
  "the f32 of U's low 16 bits as a binary16 (UnpackHalf2x16's first component)"
  (declare (type u32 u))
  (setq *gs-float* 1)
  (let ((v (isa.spirv:spv-op *gs-m* isa.spirv::OpExtInst (gs-v2f32) :new *gs-glsl*
                             (isa.spirv::spvi-opcode (isa.spirv::spv-find-inst "UnpackHalf2x16" "GLSL.std.450")) u)))
    (declare (type u32 v))
    (isa.spirv:spv-op *gs-m* isa.spirv::OpCompositeExtract *gs-t-f32* :new v 0)))

(defun gs-pack-half (x)
  "the binary16 of the f32 X in the low 16 bits (PackHalf2x16 of X and 0)"
  (declare (type u32 x))
  (setq *gs-float* 1)
  (let ((v (isa.spirv:spv-op *gs-m* isa.spirv::OpCompositeConstruct (gs-v2f32) :new x (gs-const 2 0))))
    (declare (type u32 v))
    (isa.spirv:spv-op *gs-m* isa.spirv::OpExtInst *gs-t-u32* :new *gs-glsl*
                      (isa.spirv::spvi-opcode (isa.spirv::spv-find-inst "PackHalf2x16" "GLSL.std.450")) v)))

;;; ---- the interface: storage buffers, parameters, ids

(defun gs-binding (b)
  "binding B's storage buffer variable (set 2, binding B), made at its first use; 0 past +GS-BINDINGS+"
  (declare (type u32 b))
  (when (>= b +gs-bindings+)
    (gs-refuse 3 b)
    (return-from gs-binding 0))
  (when (= (aref *gs-sb* b) 0)
    (let* ((m *gs-m*)
           (rt (isa.spirv:spv-op m isa.spirv::OpTypeRuntimeArray :new *gs-t-u32*))
           (st (isa.spirv:spv-op m isa.spirv::OpTypeStruct :new rt))
           (p (isa.spirv:spv-op m isa.spirv::OpTypePointer :new 'isa.spirv::StorageBuffer st))
           (v (isa.spirv:spv-op-in m :types isa.spirv::OpVariable p :new 'isa.spirv::StorageBuffer)))
      (declare (type u32 rt st p v))
      (isa.spirv:spv-op m isa.spirv::OpDecorate rt 'isa.spirv::ArrayStride 4)
      (isa.spirv:spv-op m isa.spirv::OpMemberDecorate st 0 'isa.spirv::Offset 0)
      (isa.spirv:spv-op m isa.spirv::OpDecorate st 'isa.spirv::Block)
      (isa.spirv:spv-op m isa.spirv::OpDecorate v 'isa.spirv::DescriptorSet 2)
      (isa.spirv:spv-op m isa.spirv::OpDecorate v 'isa.spirv::Binding b)
      (when (= *gs-p-sb-u32* 0)
        (setq *gs-p-sb-u32* (isa.spirv:spv-op m isa.spirv::OpTypePointer :new 'isa.spirv::StorageBuffer *gs-t-u32*)))
      (setf (aref *gs-sb* b) v)))
  (aref *gs-sb* b))

(defun gs-word-ptr (b a)
  "a pointer to the dword at byte address id A of binding B"
  (declare (type u32 b a))
  (let ((v (gs-binding b)))
    (declare (type u32 v))
    (if (= v 0)
        0
        (isa.spirv:spv-op *gs-m* isa.spirv::OpAccessChain *gs-p-sb-u32* :new v (gs-u32 0)
                          (isa.spirv:spv-op *gs-m* isa.spirv::OpShiftRightLogical *gs-t-u32* :new a (gs-u32 2))))))

(defun gs-param (k)
  "parameter word K: component K & 3 of vec4 K >> 2 of the uniform block (set 1, binding 0)"
  (declare (type u32 k))
  (let ((m *gs-m*))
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

(defun gs-builtin-var (local)
  "the Input variable of LocalInvocationId (LOCAL 1) or WorkgroupId (0), made at its first use"
  (declare (type u32 local))
  (let ((m *gs-m*))
    (when (= *gs-p-in-v3u32* 0)
      (setq *gs-p-in-v3u32* (isa.spirv:spv-op m isa.spirv::OpTypePointer :new 'isa.spirv::Input (gs-v3u32))))
    (if (= local 1)
        (progn
          (when (= *gs-lid* 0)
            (setq *gs-lid* (isa.spirv:spv-op-in m :types isa.spirv::OpVariable *gs-p-in-v3u32* :new 'isa.spirv::Input))
            (isa.spirv:spv-op m isa.spirv::OpDecorate *gs-lid* 'isa.spirv::BuiltIn 'isa.spirv::LocalInvocationId))
          *gs-lid*)
        (progn
          (when (= *gs-wgid* 0)
            (setq *gs-wgid* (isa.spirv:spv-op-in m :types isa.spirv::OpVariable *gs-p-in-v3u32* :new 'isa.spirv::Input))
            (isa.spirv:spv-op m isa.spirv::OpDecorate *gs-wgid* 'isa.spirv::BuiltIn 'isa.spirv::WorkgroupId))
          *gs-wgid*))))

(defun gs-builtin (local c)
  "component C of LocalInvocationId (LOCAL 1) or WorkgroupId"
  (declare (type u32 local c))
  (let ((v (gs-builtin-var local)))
    (declare (type u32 v))
    (isa.spirv:spv-op *gs-m* isa.spirv::OpCompositeExtract *gs-t-u32* :new
                      (isa.spirv:spv-op *gs-m* isa.spirv::OpLoad (gs-v3u32) :new v) (logand c 3))))

;;; ---- graphics stages: inputs, outputs, constant banks, kill, derivatives, samples

(defun grvspv-reset-iface ()
  "Reset custom graphics stage interface slots, cbank sizes, and harness flag to defaults."
  (setq *gs-iface-custom* 0 *gs-harness* 0 *gs-cbank-set* 1)
  (dotimes (i +gs-io-slots+)
    (setf (aref *gs-in-kind* i) 0 (aref *gs-in-index* i) 0 (aref *gs-in-interp* i) 0
          (aref *gs-out-kind* i) 0 (aref *gs-out-index* i) 0))
  (dotimes (i +gs-bindings+) (setf (aref *gs-cbank-size* i) 4096))
  nil)

(defun grvspv-in-slot (slot kind index interp)
  "Configure graphics input SLOT as KIND (shade-slot), INDEX (location), and INTERP (shade-interp)."
  (declare (type u32 slot kind index interp))
  (when (< slot +gs-io-slots+)
    (setq *gs-iface-custom* 1)
    (setf (aref *gs-in-kind* slot) kind (aref *gs-in-index* slot) index (aref *gs-in-interp* slot) interp))
  nil)

(defun grvspv-out-slot (slot kind index)
  "Configure graphics output SLOT as KIND (shade-slot) and INDEX (location or clip plane)."
  (declare (type u32 slot kind index))
  (when (< slot +gs-io-slots+)
    (setq *gs-iface-custom* 1)
    (setf (aref *gs-out-kind* slot) kind (aref *gs-out-index* slot) index))
  nil)

(defun grvspv-cbank-size (bank size)
  "Configure constant bank BANK vec4 array capacity SIZE."
  (declare (type u32 bank size))
  (when (< bank +gs-bindings+) (setf (aref *gs-cbank-size* bank) (max 1 size)))
  nil)

(defun gs-v3f32 ()
  (when (= *gs-t-v3f32* 0) (setq *gs-t-v3f32* (isa.spirv:spv-op *gs-m* isa.spirv::OpTypeVector :new *gs-t-f32* 3)))
  *gs-t-v3f32*)

(defun gs-v4f32 ()
  (when (= *gs-t-v4f32* 0) (setq *gs-t-v4f32* (isa.spirv:spv-op *gs-m* isa.spirv::OpTypeVector :new *gs-t-f32* 4)))
  *gs-t-v4f32*)

(defun gs-v2u32 ()
  (when (= *gs-t-v2u32* 0) (setq *gs-t-v2u32* (isa.spirv:spv-op *gs-m* isa.spirv::OpTypeVector :new *gs-t-u32* 2)))
  *gs-t-v2u32*)

(defun gs-gid-var ()
  "Input GlobalInvocationId variable, made on first use."
  (let ((m *gs-m*))
    (when (= *gs-p-in-v3u32* 0)
      (setq *gs-p-in-v3u32* (isa.spirv:spv-op m isa.spirv::OpTypePointer :new 'isa.spirv::Input (gs-v3u32))))
    (when (= *gs-gid* 0)
      (setq *gs-gid* (isa.spirv:spv-op-in m :types isa.spirv::OpVariable *gs-p-in-v3u32* :new 'isa.spirv::Input))
      (isa.spirv:spv-op m isa.spirv::OpDecorate *gs-gid* 'isa.spirv::BuiltIn 'isa.spirv::GlobalInvocationId))
    *gs-gid*))

(defun gs-harness-ptr (slot comp)
  "Pointer to dword COMP of harness storage-buffer vec4 64 * gid + SLOT (set 2, binding 0)."
  (declare (type u32 slot comp))
  (let* ((m *gs-m*)
         (gid (isa.spirv:spv-op m isa.spirv::OpCompositeExtract *gs-t-u32* :new
                                (isa.spirv:spv-op m isa.spirv::OpLoad (gs-v3u32) :new (gs-gid-var)) 0))
         (base (isa.spirv:spv-op m isa.spirv::OpIMul *gs-t-u32* :new gid (gs-u32 256)))
         (idx (isa.spirv:spv-op m isa.spirv::OpIAdd *gs-t-u32* :new base (gs-u32 (+ (* 4 slot) comp)))))
    (declare (type u32 gid base idx))
    (gs-word-ptr 0 idx)))

(defun gs-clip-var ()
  "Shared Output float ClipDistance[N] variable for clip-distance slots."
  (when (= *gs-clip-var* 0)
    (let ((m *gs-m*) (n 6))
      (declare (type u32 n))
      (dotimes (s +gs-io-slots+)
        (when (= (aref *gs-out-kind* s) (gfx-code shade-slot clip-distance))
          (let ((need (+ 1 (aref *gs-out-index* s))))
            (declare (type u32 need))
            (when (> need n) (setq n need)))))
      (let* ((arr (isa.spirv:spv-op m isa.spirv::OpTypeArray :new *gs-t-f32* (gs-u32 n)))
             (ptr (isa.spirv:spv-op m isa.spirv::OpTypePointer :new 'isa.spirv::Output arr)))
        (declare (type u32 arr ptr))
        (setq *gs-clip-var* (isa.spirv:spv-op-in m :types isa.spirv::OpVariable ptr :new 'isa.spirv::Output))
        (isa.spirv:spv-op m isa.spirv::OpCapability 'isa.spirv::ClipDistance)
        (isa.spirv:spv-op m isa.spirv::OpDecorate *gs-clip-var* 'isa.spirv::BuiltIn 'isa.spirv::ClipDistance))))
  *gs-clip-var*)

(defun gs-decorate-io (var kind index interp)
  (declare (type u32 var kind index interp))
  (let ((m *gs-m*))
    (cond ((= kind (gfx-code shade-slot position)) (isa.spirv:spv-op m isa.spirv::OpDecorate var 'isa.spirv::BuiltIn 'isa.spirv::Position))
          ((= kind (gfx-code shade-slot point-size)) (isa.spirv:spv-op m isa.spirv::OpDecorate var 'isa.spirv::BuiltIn 'isa.spirv::PointSize))
          ((= kind (gfx-code shade-slot frag-coord)) (isa.spirv:spv-op m isa.spirv::OpDecorate var 'isa.spirv::BuiltIn 'isa.spirv::FragCoord))
          ((= kind (gfx-code shade-slot front-facing)) (isa.spirv:spv-op m isa.spirv::OpDecorate var 'isa.spirv::BuiltIn 'isa.spirv::FrontFacing))
          ((= kind (gfx-code shade-slot depth)) (isa.spirv:spv-op m isa.spirv::OpDecorate var 'isa.spirv::BuiltIn 'isa.spirv::FragDepth))
          (t (isa.spirv:spv-op m isa.spirv::OpDecorate var 'isa.spirv::Location index)
             (when (= interp (gfx-code shade-interp flat)) (isa.spirv:spv-op m isa.spirv::OpDecorate var 'isa.spirv::Flat))
             (when (= interp (gfx-code shade-interp noperspective)) (isa.spirv:spv-op m isa.spirv::OpDecorate var 'isa.spirv::NoPerspective)))))
  nil)

(defun gs-io (x out)
  "Emit input load (OUT 0) or output store (OUT 1) for component IMM & 3 of slot IMM >> 2."
  (declare (type u32 x out))
  (let* ((imm (grv-imm-of x)) (slot (ash imm -2)) (comp (logand imm 3)) (m *gs-m*)
         (sh (or (and (= out 1) (= *gs-stage* (gfx-code shade-stage vertex)))
                 (and (= out 0) (= *gs-stage* (gfx-code shade-stage fragment))))))
    (declare (type u32 imm slot comp))
    (when (or (= *gs-stage* (gfx-code shade-stage compute)) (>= slot +gs-io-slots+))
      (return-from gs-io (gs-refuse 2 (aref *grv-kind* x))))
    (if (= out 1)
        (setq *gs-out-used* (logior *gs-out-used* (ash 1 slot)))
        (setq *gs-in-used* (logior *gs-in-used* (ash 1 slot))))
    (when (= *gs-harness* 1)
      (if (= out 1)
          (isa.spirv:spv-op m isa.spirv::OpStore (gs-harness-ptr (+ 32 slot) comp) (gs-val (grv-arg-of x 1)))
          (setf (aref *gs-id* x) (isa.spirv:spv-op m isa.spirv::OpLoad *gs-t-u32* :new (gs-harness-ptr slot comp))))
      (return-from gs-io nil))
    (let ((kind 0) (index 0) (interp 0) (v (if (= out 1) (aref *gs-out-var* slot) (aref *gs-in-var* slot))))
      (declare (type u32 kind index interp v))
      (if (= *gs-iface-custom* 1)
          (if (= out 1)
              (setq kind (aref *gs-out-kind* slot) index (aref *gs-out-index* slot))
              (setq kind (aref *gs-in-kind* slot) index (aref *gs-in-index* slot) interp (aref *gs-in-interp* slot)))
          (if (and sh (= slot 0))
              (setq kind (if (= out 1) (gfx-code shade-slot position) (gfx-code shade-slot frag-coord)))
              (setq kind (if (= out 1) (gfx-code shade-slot varying) (gfx-code shade-slot attribute))
                    index (if sh (- slot 1) slot))))
      (when (= v 0)
        (if (= out 1)
            (let ((scalar (or (= kind (gfx-code shade-slot point-size)) (= kind (gfx-code shade-slot depth)))))
              (cond ((= kind (gfx-code shade-slot clip-distance)) (setq v (gs-clip-var)))
                    (scalar
                     (when (= *gs-p-out-f32* 0) (setq *gs-p-out-f32* (isa.spirv:spv-op m isa.spirv::OpTypePointer :new 'isa.spirv::Output *gs-t-f32*)))
                     (setq v (isa.spirv:spv-op-in m :types isa.spirv::OpVariable *gs-p-out-f32* :new 'isa.spirv::Output))
                     (gs-decorate-io v kind index 0))
                    (t (when (= *gs-p-out-v4f32* 0) (setq *gs-p-out-v4f32* (isa.spirv:spv-op m isa.spirv::OpTypePointer :new 'isa.spirv::Output (gs-v4f32))))
                       (setq v (isa.spirv:spv-op-in m :types isa.spirv::OpVariable *gs-p-out-v4f32* :new 'isa.spirv::Output))
                       (gs-decorate-io v kind index 0)))
              (setf (aref *gs-out-var* slot) v)
              (when (= kind (gfx-code shade-slot depth)) (setq *gs-depth-used* 1)))
            (progn
              (if (= kind (gfx-code shade-slot front-facing))
                  (progn (when (= *gs-p-in-bool* 0) (setq *gs-p-in-bool* (isa.spirv:spv-op m isa.spirv::OpTypePointer :new 'isa.spirv::Input *gs-t-bool*)))
                         (setq v (isa.spirv:spv-op-in m :types isa.spirv::OpVariable *gs-p-in-bool* :new 'isa.spirv::Input)))
                  (progn (when (= *gs-p-in-v4f32* 0) (setq *gs-p-in-v4f32* (isa.spirv:spv-op m isa.spirv::OpTypePointer :new 'isa.spirv::Input (gs-v4f32))))
                         (setq v (isa.spirv:spv-op-in m :types isa.spirv::OpVariable *gs-p-in-v4f32* :new 'isa.spirv::Input))))
              (gs-decorate-io v kind index interp)
              (setf (aref *gs-in-var* slot) v))))
      (if (= out 1)
          (let ((fval (gs-bitcast *gs-t-f32* (gs-val (grv-arg-of x 1)))))
            (declare (type u32 fval))
            (when (= *gs-p-out-f32* 0) (setq *gs-p-out-f32* (isa.spirv:spv-op m isa.spirv::OpTypePointer :new 'isa.spirv::Output *gs-t-f32*)))
            (cond ((= kind (gfx-code shade-slot clip-distance))
                   (when (= comp 0) (isa.spirv:spv-op m isa.spirv::OpStore (isa.spirv:spv-op m isa.spirv::OpAccessChain *gs-p-out-f32* :new v (gs-u32 index)) fval)))
                  ((or (= kind (gfx-code shade-slot point-size)) (= kind (gfx-code shade-slot depth)))
                   (when (= comp 0) (isa.spirv:spv-op m isa.spirv::OpStore v fval)))
                  (t (isa.spirv:spv-op m isa.spirv::OpStore (isa.spirv:spv-op m isa.spirv::OpAccessChain *gs-p-out-f32* :new v (gs-u32 comp)) fval))))
          (if (= kind (gfx-code shade-slot front-facing))
              (let ((b (isa.spirv:spv-op m isa.spirv::OpLoad *gs-t-bool* :new v)))
                (declare (type u32 b))
                (setf (aref *gs-id* x) (isa.spirv:spv-op m isa.spirv::OpSelect *gs-t-u32* :new b (gs-u32 #x3F800000) (gs-u32 #xBF800000))))
              (progn
                (when (= *gs-p-in-f32* 0) (setq *gs-p-in-f32* (isa.spirv:spv-op m isa.spirv::OpTypePointer :new 'isa.spirv::Input *gs-t-f32*)))
                (setf (aref *gs-id* x)
                      (gs-bitcast *gs-t-u32* (isa.spirv:spv-op m isa.spirv::OpLoad *gs-t-f32* :new
                                                               (isa.spirv:spv-op m isa.spirv::OpAccessChain *gs-p-in-f32* :new v (gs-u32 comp))))))))))
  nil)

(defun gs-cbank (x)
  "Load dword operand 0 from constant bank IMM (DescriptorSet *GS-CBANK-SET*, Binding b)."
  (declare (type u32 x))
  (let* ((m *gs-m*) (b (grv-imm-of x)) (idx-node (grv-arg-of x 0)) (sz (max 1 (aref *gs-cbank-size* b))))
    (declare (type u32 b idx-node sz))
    (when (>= b +gs-bindings+) (return-from gs-cbank (gs-refuse 3 b)))
    (when (= (aref *gs-cbank* b) 0)
      (when (= (aref *gs-cb-ptr* b) 0)
        (let* ((v4 (isa.spirv:spv-op m isa.spirv::OpTypeVector :new *gs-t-u32* 4))
               (ar (isa.spirv:spv-op m isa.spirv::OpTypeArray :new v4 (gs-u32 sz)))
               (st (isa.spirv:spv-op m isa.spirv::OpTypeStruct :new ar)))
          (declare (type u32 v4 ar st))
          (isa.spirv:spv-op m isa.spirv::OpDecorate ar 'isa.spirv::ArrayStride 16)
          (isa.spirv:spv-op m isa.spirv::OpMemberDecorate st 0 'isa.spirv::Offset 0)
          (isa.spirv:spv-op m isa.spirv::OpDecorate st 'isa.spirv::Block)
          (setf (aref *gs-cb-ptr* b) (isa.spirv:spv-op m isa.spirv::OpTypePointer :new 'isa.spirv::Uniform st))))
      (when (= *gs-p-uni-u32* 0)
        (setq *gs-p-uni-u32* (isa.spirv:spv-op m isa.spirv::OpTypePointer :new 'isa.spirv::Uniform *gs-t-u32*)))
      (let ((v (isa.spirv:spv-op-in m :types isa.spirv::OpVariable (aref *gs-cb-ptr* b) :new 'isa.spirv::Uniform)))
        (declare (type u32 v))
        (isa.spirv:spv-op m isa.spirv::OpDecorate v 'isa.spirv::DescriptorSet *gs-cbank-set*)
        (isa.spirv:spv-op m isa.spirv::OpDecorate v 'isa.spirv::Binding b)
        (setf (aref *gs-cbank* b) v)))
    (let* ((cp (= (aref *grv-kind* idx-node) (grv-kind "const")))
           (row (if cp (gs-u32 (rem (ash (grv-imm-of idx-node) -2) sz))
                    (isa.spirv:spv-op m isa.spirv::OpShiftRightLogical *gs-t-u32* :new (gs-val idx-node) (gs-u32 2))))
           (comp (if cp (gs-u32 (logand (grv-imm-of idx-node) 3))
                     (isa.spirv:spv-op m isa.spirv::OpBitwiseAnd *gs-t-u32* :new (gs-val idx-node) (gs-u32 3)))))
      (declare (type u32 row comp))
      (setf (aref *gs-id* x)
            (isa.spirv:spv-op m isa.spirv::OpLoad *gs-t-u32* :new
                              (isa.spirv:spv-op m isa.spirv::OpAccessChain *gs-p-uni-u32* :new (aref *gs-cbank* b) (gs-u32 0) row comp)))))
  nil)

(defun gs-kill (x)
  "Discard fragment invocation when predicate operand 1 holds."
  (declare (type u32 x))
  (when (/= *gs-stage* (gfx-code shade-stage fragment)) (return-from gs-kill (gs-refuse 2 (aref *grv-kind* x))))
  (let* ((m *gs-m*) (lk (isa.spirv::spv-id m)) (lm (isa.spirv::spv-id m))) (declare (type u32 lk lm))
    (isa.spirv:spv-op m isa.spirv::OpSelectionMerge lm 'isa.spirv::None)
    (isa.spirv:spv-op m isa.spirv::OpBranchConditional (gs-val (grv-arg-of x 1)) lk lm)
    (gs-label lk)
    (if (= *gs-harness* 1)
        (progn (dotimes (c 4) (isa.spirv:spv-op m isa.spirv::OpStore (gs-harness-ptr 63 c) (gs-u32 #x3F800000)))
               (isa.spirv:spv-op m isa.spirv::OpReturn))
        (isa.spirv:spv-op m isa.spirv::OpKill))
    (gs-label lm))
  nil)

(defun gs-deriv (x dy)
  "Emit OpDPdx (DY 0) or OpDPdy (1) on float-bits operand 0."
  (declare (type u32 x dy))
  (when (/= *gs-stage* (gfx-code shade-stage fragment)) (return-from gs-deriv (gs-refuse 2 (aref *grv-kind* x))))
  (let ((m *gs-m*) (f (gs-bitcast *gs-t-f32* (gs-val (grv-arg-of x 0))))) (declare (type u32 f))
    (setq *gs-float* 1)
    (setf (aref *gs-id* x) (gs-bitcast *gs-t-u32* (if (= dy 0) (isa.spirv:spv-op m isa.spirv::OpDPdx *gs-t-f32* :new f) (isa.spirv:spv-op m isa.spirv::OpDPdy *gs-t-f32* :new f))))) nil)

(defun gs-ensure-sampler-type (dim shadow arrayed)
  "Declare or reuse OpTypeImage and OpTypeSampledImage for DIM, SHADOW, ARRAYED -> index."
  (declare (type u32 dim shadow arrayed))
  (let* ((m *gs-m*)
         (d (cond ((= dim (gfx-code shade-dim dim-3d)) (isa.spirv::spv-enum Dim "3D"))
                  ((= dim (gfx-code shade-dim dim-cube)) (isa.spirv::spv-enum Dim Cube))
                  (t (isa.spirv::spv-enum Dim "2D"))))
         (dim-k (if (= dim (gfx-code shade-dim dim-1d)) (gfx-code shade-dim dim-2d) (min dim 3)))
         (k (+ (* 8 arrayed) (* 2 dim-k) shadow)))
    (declare (type u32 d dim-k k))
    (when (= (aref *gs-dim-image* k) 0)
      (setf (aref *gs-dim-image* k)
            (isa.spirv:spv-op m isa.spirv::OpTypeImage :new *gs-t-f32* d shadow arrayed 0 1 'isa.spirv::Unknown)))
    (when (= (aref *gs-dim-sampled* k) 0)
      (setf (aref *gs-dim-sampled* k)
            (isa.spirv:spv-op m isa.spirv::OpTypeSampledImage :new (aref *gs-dim-image* k))))
    k))

(defun gs-sampler (unit dim shadow arrayed)
  "Combined image sampler variable of UNIT (set 0, binding UNIT), loaded -> sampled-image id."
  (declare (type u32 unit dim shadow arrayed))
  (when (>= unit +gs-samplers+) (gs-refuse 3 unit) (return-from gs-sampler 0))
  (let ((m *gs-m*))
    (when (= (aref *gs-sampler-var* unit) 0)
      (let* ((k (gs-ensure-sampler-type dim shadow arrayed))
             (img (aref *gs-dim-image* k))
             (si (aref *gs-dim-sampled* k))
             (ptr (isa.spirv:spv-op m isa.spirv::OpTypePointer :new 'isa.spirv::UniformConstant si))
             (var (isa.spirv:spv-op-in m :types isa.spirv::OpVariable ptr :new 'isa.spirv::UniformConstant)))
        (declare (type u32 k img si ptr var))
        (isa.spirv:spv-op m isa.spirv::OpDecorate var 'isa.spirv::DescriptorSet 0)
        (isa.spirv:spv-op m isa.spirv::OpDecorate var 'isa.spirv::Binding unit)
        (setf (aref *gs-sampler-var* unit) var
              (aref *gs-sampler-type* unit) si
              (aref *gs-image-type* unit) img
              *gs-sampler-mask* (logior *gs-sampler-mask* (ash 1 unit)))))
    (isa.spirv:spv-op m isa.spirv::OpLoad (aref *gs-sampler-type* unit) :new (aref *gs-sampler-var* unit))))

(defun gs-sample-coords (dim project fs ft fr fq)
  "Construct SPIR-V coordinate vector of DIM (and PROJECT) from f32 ids FS FT FR FQ."
  (declare (type u32 dim project fs ft fr fq))
  (let ((m *gs-m*)
        (three (or (= dim (gfx-code shade-dim dim-3d)) (= dim (gfx-code shade-dim dim-cube)))))
    (cond ((and three (= project 1)) (isa.spirv:spv-op m isa.spirv::OpCompositeConstruct (gs-v4f32) :new fs ft fr fq))
          (three (isa.spirv:spv-op m isa.spirv::OpCompositeConstruct (gs-v3f32) :new fs ft fr))
          ((= project 1) (isa.spirv:spv-op m isa.spirv::OpCompositeConstruct (gs-v3f32) :new fs ft fq))
          (t (isa.spirv:spv-op m isa.spirv::OpCompositeConstruct (gs-v2f32) :new fs ft)))))

(defun gs-sample (x)
  "Emit OpImageSample* for sample node X (unit, dim, lod-kind, flags in imm)."
  (declare (type u32 x))
  (when (= *gs-stage* (gfx-code shade-stage compute))
    (return-from gs-sample (gs-refuse 2 (aref *grv-kind* x))))
  (let* ((m *gs-m*) (imm (grv-imm-of x)) (unit (logand imm 255))
         (dim (logand (ash imm -8) 15)) (lod-kind (logand (ash imm -12) 15)) (flags (ash imm -16))
         (project (if (and (logtest flags +shade-sample-project+) (/= dim (gfx-code shade-dim dim-cube))) 1 0))
         (shadow (if (logtest flags +shade-sample-shadow+) 1 0))
         (arrayed (if (logtest flags +shade-sample-array+) 1 0))
         (unnorm (if (logtest flags +shade-sample-unnorm+) 1 0))
         (nargs (aref *grv-nargs* x))
         (si (gs-sampler unit dim shadow arrayed)))
    (declare (type u32 imm unit dim lod-kind flags project shadow arrayed unnorm nargs si))
    (when (= si 0) (return-from gs-sample nil))
    (setq *gs-float* 1)
    (let ((fs (gs-bitcast *gs-t-f32* (gs-val (grv-arg-of x 0))))
          (ft (if (>= nargs 2) (gs-bitcast *gs-t-f32* (gs-val (grv-arg-of x 1))) (gs-const 2 0)))
          (fr (if (>= nargs 3) (gs-bitcast *gs-t-f32* (gs-val (grv-arg-of x 2))) (gs-const 2 0)))
          (fq (if (>= nargs 4) (gs-bitcast *gs-t-f32* (gs-val (grv-arg-of x 3))) (gs-const 2 #x3F800000))))
      (declare (type u32 fs ft fr fq))
      (when (= unnorm 1)
        (let* ((is3d (= dim (gfx-code shade-dim dim-3d)))
               (img (isa.spirv:spv-op m isa.spirv::OpImage (aref *gs-image-type* unit) :new si))
               (sz-i (isa.spirv:spv-op m isa.spirv::OpImageQuerySizeLod (if is3d (gs-v3u32) (gs-v2u32)) :new img (gs-u32 0)))
               (sz-f (isa.spirv:spv-op m isa.spirv::OpConvertUToF (if is3d (gs-v3f32) (gs-v2f32)) :new sz-i))
               (w (isa.spirv:spv-op m isa.spirv::OpCompositeExtract *gs-t-f32* :new sz-f 0))
               (h (isa.spirv:spv-op m isa.spirv::OpCompositeExtract *gs-t-f32* :new sz-f 1)))
          (declare (type u32 img sz-i sz-f w h))
          (when (= *gs-image-query* 0)
            (setq *gs-image-query* 1)
            (isa.spirv:spv-op m isa.spirv::OpCapability 'isa.spirv::ImageQuery))
          (setq fs (gs-exact (isa.spirv:spv-op m isa.spirv::OpFDiv *gs-t-f32* :new fs w))
                ft (gs-exact (isa.spirv:spv-op m isa.spirv::OpFDiv *gs-t-f32* :new ft h)))
          (when is3d
            (let ((d (isa.spirv:spv-op m isa.spirv::OpCompositeExtract *gs-t-f32* :new sz-f 2)))
              (declare (type u32 d))
              (setq fr (gs-exact (isa.spirv:spv-op m isa.spirv::OpFDiv *gs-t-f32* :new fr d)))))))
      (let* ((c (gs-sample-coords dim project fs ft fr fq))
             (nonfrag (or (/= *gs-stage* (gfx-code shade-stage fragment)) (= *gs-harness* 1)))
             (lk (if (and nonfrag (or (= lod-kind (gfx-code shade-lod implicit)) (= lod-kind (gfx-code shade-lod bias))))
                     (gfx-code shade-lod explicit) lod-kind))
             (lod (cond ((and nonfrag (= lod-kind (gfx-code shade-lod implicit))) (gs-const 2 0))
                        ((or (= lk (gfx-code shade-lod bias)) (= lk (gfx-code shade-lod explicit)))
                         (if (>= nargs 5) (gs-bitcast *gs-t-f32* (gs-val (grv-arg-of x 4))) (gs-const 2 0)))
                        (t 0)))
             (grad (= lk (gfx-code shade-lod gradient)))
             (gx (if grad
                     (gs-sample-coords dim 0 (gs-bitcast *gs-t-f32* (gs-val (grv-arg-of x 4)))
                                       (gs-bitcast *gs-t-f32* (gs-val (grv-arg-of x 5)))
                                       (if (>= nargs 7) (gs-bitcast *gs-t-f32* (gs-val (grv-arg-of x 6))) (gs-const 2 0)) 0)
                     0))
             (gy (if grad
                     (gs-sample-coords dim 0 (gs-bitcast *gs-t-f32* (gs-val (grv-arg-of x 7)))
                                       (gs-bitcast *gs-t-f32* (gs-val (grv-arg-of x 8)))
                                       (if (>= nargs 10) (gs-bitcast *gs-t-f32* (gs-val (grv-arg-of x 9))) (gs-const 2 0)) 0)
                     0)))
        (declare (type u32 c lk lod gx gy))
        (if (= shadow 1)
            (let* ((ref (if (= dim (gfx-code shade-dim dim-cube)) fq fr))
                   (r (cond ((= lk (gfx-code shade-lod implicit))
                             (if (= project 1) (isa.spirv:spv-op m isa.spirv::OpImageSampleProjDrefImplicitLod *gs-t-f32* :new si c ref)
                                 (isa.spirv:spv-op m isa.spirv::OpImageSampleDrefImplicitLod *gs-t-f32* :new si c ref)))
                            ((= lk (gfx-code shade-lod bias))
                             (if (= project 1) (isa.spirv:spv-op m isa.spirv::OpImageSampleProjDrefImplicitLod *gs-t-f32* :new si c ref 'isa.spirv::Bias lod)
                                 (isa.spirv:spv-op m isa.spirv::OpImageSampleDrefImplicitLod *gs-t-f32* :new si c ref 'isa.spirv::Bias lod)))
                            (grad
                             (if (= project 1) (isa.spirv:spv-op m isa.spirv::OpImageSampleProjDrefExplicitLod *gs-t-f32* :new si c ref 'isa.spirv::Grad gx gy)
                                 (isa.spirv:spv-op m isa.spirv::OpImageSampleDrefExplicitLod *gs-t-f32* :new si c ref 'isa.spirv::Grad gx gy)))
                            (t (if (= project 1) (isa.spirv:spv-op m isa.spirv::OpImageSampleProjDrefExplicitLod *gs-t-f32* :new si c ref 'isa.spirv::Lod lod)
                                   (isa.spirv:spv-op m isa.spirv::OpImageSampleDrefExplicitLod *gs-t-f32* :new si c ref 'isa.spirv::Lod lod))))))
              (declare (type u32 ref r))
              (setf (aref *gs-id* x) (gs-bitcast *gs-t-u32* r)))
            (let ((v4 (gs-v4f32)))
              (declare (type u32 v4))
              (setf (aref *gs-id* x)
                    (cond ((= lk (gfx-code shade-lod implicit))
                           (if (= project 1) (isa.spirv:spv-op m isa.spirv::OpImageSampleProjImplicitLod v4 :new si c)
                               (isa.spirv:spv-op m isa.spirv::OpImageSampleImplicitLod v4 :new si c)))
                          ((= lk (gfx-code shade-lod bias))
                           (if (= project 1) (isa.spirv:spv-op m isa.spirv::OpImageSampleProjImplicitLod v4 :new si c 'isa.spirv::Bias lod)
                               (isa.spirv:spv-op m isa.spirv::OpImageSampleImplicitLod v4 :new si c 'isa.spirv::Bias lod)))
                          (grad
                           (if (= project 1) (isa.spirv:spv-op m isa.spirv::OpImageSampleProjExplicitLod v4 :new si c 'isa.spirv::Grad gx gy)
                               (isa.spirv:spv-op m isa.spirv::OpImageSampleExplicitLod v4 :new si c 'isa.spirv::Grad gx gy)))
                          (t (if (= project 1) (isa.spirv:spv-op m isa.spirv::OpImageSampleProjExplicitLod v4 :new si c 'isa.spirv::Lod lod)
                                 (isa.spirv:spv-op m isa.spirv::OpImageSampleExplicitLod v4 :new si c 'isa.spirv::Lod lod))))))))))
  nil)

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

(defun gs-atomic (x)
  "an atomic: OpAtomicIAdd, And or Or at its address (operand n - 2) of its value (n - 1); its id the old value"
  (declare (type u32 x))
  (let* ((m *gs-m*) (k (aref *grv-kind* x)) (n (aref *grv-nargs* x))
         (ptr (gs-word-ptr (grv-imm-of x) (gs-val (grv-arg-of x (- n 2)))))
         (v (gs-val (grv-arg-of x (- n 1)))) (dev (gs-u32 1)) (rel (gs-u32 0)))
    (declare (type u32 k n ptr v dev rel))
    (setf (aref *gs-id* x)
          (cond ((= k (grv-kind "atomic-add")) (isa.spirv:spv-op m isa.spirv::OpAtomicIAdd *gs-t-u32* :new ptr dev rel v))
                ((= k (grv-kind "atomic-and")) (isa.spirv:spv-op m isa.spirv::OpAtomicAnd *gs-t-u32* :new ptr dev rel v))
                (t (isa.spirv:spv-op m isa.spirv::OpAtomicOr *gs-t-u32* :new ptr dev rel v))))
    nil))

(defun gs-out (x)
  "an OUT node: an atomic's OUT 0 its old value; a sample's OUT k component k; a γ's or θ's its own output (written by its owner)"
  (declare (type u32 x))
  (let* ((g (grv-arg-of x 0)) (gk (aref *grv-kind* g)))
    (declare (type u32 g gk))
    (cond ((and (= (grv-p-atomic-kind-p gk) 1) (= (grv-imm-of x) 0))
           (setf (aref *gs-id* x) (gs-val g)))
          ((= gk (grv-kind "sample"))
           (let ((gv (gs-val g)))
             (declare (type u32 gv))
             (unless (= gv 0)
               (setf (aref *gs-id* x)
                     (if (logtest (ash (grv-imm-of g) -16) +shade-sample-shadow+)
                         gv
                         (gs-bitcast *gs-t-u32*
                                     (isa.spirv:spv-op *gs-m* isa.spirv::OpCompositeExtract *gs-t-f32*
                                                       :new gv (logand (grv-imm-of x) 3))))))))))
  nil)

(defun gs-u64-emit (x k)
  "emit 64-bit integer node X of kind K; return 1 if handled, 0 if unsupported (e.g. f64)"
  (declare (type u32 x k))
  (let ((m *gs-m*))
    (cond
      ((= k (grv-kind "const"))
       (setf (aref *gs-id* x) (gs-const64 (grv-imm64-of x)))
       1)
      ((= k (grv-kind "trunc64"))
       (setf (aref *gs-id* x)
             (isa.spirv:spv-op m isa.spirv::OpUConvert *gs-t-u32* :new (gs-val (grv-arg-of x 0))))
       1)
      ((= k (grv-kind "hi64"))
       (let ((t64 (gs-u64-type)))
         (declare (type u32 t64))
         (setf (aref *gs-id* x)
               (isa.spirv:spv-op m isa.spirv::OpUConvert *gs-t-u32* :new
                                 (isa.spirv:spv-op m isa.spirv::OpShiftRightLogical t64 :new
                                                   (gs-val (grv-arg-of x 0)) (gs-const64 32))))
         1))
      ((= k (grv-kind "zext64"))
       (setf (aref *gs-id* x)
             (isa.spirv:spv-op m isa.spirv::OpUConvert (gs-u64-type) :new (gs-val (grv-arg-of x 0))))
       1)
      ((= k (grv-kind "sext64"))
       (setf (aref *gs-id* x)
             (isa.spirv:spv-op m isa.spirv::OpSConvert (gs-u64-type) :new (gs-val (grv-arg-of x 0))))
       1)
      ((= k (grv-kind "pack64"))
       (let* ((t64 (gs-u64-type))
              (lo (isa.spirv:spv-op m isa.spirv::OpUConvert t64 :new (gs-val (grv-arg-of x 0))))
              (hi (isa.spirv:spv-op m isa.spirv::OpShiftLeftLogical t64 :new
                                    (isa.spirv:spv-op m isa.spirv::OpUConvert t64 :new (gs-val (grv-arg-of x 1)))
                                    (gs-const64 32))))
         (declare (type u32 t64 lo hi))
         (setf (aref *gs-id* x) (isa.spirv:spv-op m isa.spirv::OpBitwiseOr t64 :new lo hi))
         1))
      ((= k (grv-kind "not64"))
       (setf (aref *gs-id* x)
             (isa.spirv:spv-op m isa.spirv::OpNot (gs-u64-type) :new (gs-val (grv-arg-of x 0))))
       1)
      ((= k (grv-kind "select64"))
       (setf (aref *gs-id* x)
             (isa.spirv:spv-op m isa.spirv::OpSelect (gs-u64-type) :new
                               (gs-val (grv-arg-of x 0)) (gs-val (grv-arg-of x 1)) (gs-val (grv-arg-of x 2))))
       1)
      ((or (= k (grv-kind "eq64")) (= k (grv-kind "ne64")) (= k (grv-kind "ult64"))
           (= k (grv-kind "ule64")) (= k (grv-kind "slt64")) (= k (grv-kind "sle64")))
       (let ((a0 (gs-val (grv-arg-of x 0))) (a1 (gs-val (grv-arg-of x 1))))
         (declare (type u32 a0 a1))
         (setf (aref *gs-id* x)
               (cond ((= k (grv-kind "eq64")) (isa.spirv:spv-op m isa.spirv::OpIEqual *gs-t-bool* :new a0 a1))
                     ((= k (grv-kind "ne64")) (isa.spirv:spv-op m isa.spirv::OpINotEqual *gs-t-bool* :new a0 a1))
                     ((= k (grv-kind "ult64")) (isa.spirv:spv-op m isa.spirv::OpULessThan *gs-t-bool* :new a0 a1))
                     ((= k (grv-kind "ule64")) (isa.spirv:spv-op m isa.spirv::OpULessThanEqual *gs-t-bool* :new a0 a1))
                     ((= k (grv-kind "slt64")) (isa.spirv:spv-op m isa.spirv::OpSLessThan *gs-t-bool* :new a0 a1))
                     (t (isa.spirv:spv-op m isa.spirv::OpSLessThanEqual *gs-t-bool* :new a0 a1))))
         1))
      ((or (= k (grv-kind "add64")) (= k (grv-kind "sub64")) (= k (grv-kind "mul64"))
           (= k (grv-kind "and64")) (= k (grv-kind "or64")) (= k (grv-kind "xor64"))
           (= k (grv-kind "shl64")) (= k (grv-kind "shr64")) (= k (grv-kind "asr64"))
           (= k (grv-kind "udiv64")) (= k (grv-kind "urem64")) (= k (grv-kind "sdiv64"))
           (= k (grv-kind "srem64")))
       (let ((t64 (gs-u64-type)) (a0 (gs-val (grv-arg-of x 0))) (a1 (gs-val (grv-arg-of x 1))))
         (declare (type u32 t64 a0 a1))
         (setf (aref *gs-id* x)
               (cond ((= k (grv-kind "add64")) (isa.spirv:spv-op m isa.spirv::OpIAdd t64 :new a0 a1))
                     ((= k (grv-kind "sub64")) (isa.spirv:spv-op m isa.spirv::OpISub t64 :new a0 a1))
                     ((= k (grv-kind "mul64")) (isa.spirv:spv-op m isa.spirv::OpIMul t64 :new a0 a1))
                     ((= k (grv-kind "and64")) (isa.spirv:spv-op m isa.spirv::OpBitwiseAnd t64 :new a0 a1))
                     ((= k (grv-kind "or64")) (isa.spirv:spv-op m isa.spirv::OpBitwiseOr t64 :new a0 a1))
                     ((= k (grv-kind "xor64")) (isa.spirv:spv-op m isa.spirv::OpBitwiseXor t64 :new a0 a1))
                     ((= k (grv-kind "shl64")) (isa.spirv:spv-op m isa.spirv::OpShiftLeftLogical t64 :new a0 a1))
                     ((= k (grv-kind "shr64")) (isa.spirv:spv-op m isa.spirv::OpShiftRightLogical t64 :new a0 a1))
                     ((= k (grv-kind "asr64")) (isa.spirv:spv-op m isa.spirv::OpShiftRightArithmetic t64 :new a0 a1))
                     ((= k (grv-kind "udiv64")) (isa.spirv:spv-op m isa.spirv::OpUDiv t64 :new a0 a1))
                     ((= k (grv-kind "urem64")) (isa.spirv:spv-op m isa.spirv::OpUMod t64 :new a0 a1))
                     ((= k (grv-kind "sdiv64")) (isa.spirv:spv-op m isa.spirv::OpSDiv t64 :new a0 a1))
                     ((= *gs-ban-srem* 1)
                      (let* ((q (isa.spirv:spv-op m isa.spirv::OpSDiv t64 :new a0 a1))
                             (p (isa.spirv:spv-op m isa.spirv::OpIMul t64 :new q a1)))
                        (declare (type u32 q p))
                        (isa.spirv:spv-op m isa.spirv::OpISub t64 :new a0 p)))
                     (t (isa.spirv:spv-op m isa.spirv::OpSRem t64 :new a0 a1))))
         1))
      (t 0))))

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
          ((= k (grv-kind "load"))
           (let ((ptr (gs-word-ptr (grv-imm-of x) (gs-val (grv-arg-of x 1)))))
             (declare (type u32 ptr))
             (unless (= ptr 0) (setf (aref *gs-id* x) (isa.spirv:spv-op m isa.spirv::OpLoad *gs-t-u32* :new ptr)))))
          ((= k (grv-kind "store"))
           (let ((ptr (gs-word-ptr (grv-imm-of x) (gs-val (grv-arg-of x 1)))))
             (declare (type u32 ptr))
             (unless (= ptr 0) (isa.spirv:spv-op m isa.spirv::OpStore ptr (gs-val (grv-arg-of x 2))))))
          ((= k (grv-kind "barrier"))
           ;; the work group's, its memory side acquire-release on uniform (storage buffer) memory
           (isa.spirv:spv-op m isa.spirv::OpControlBarrier (gs-u32 2) (gs-u32 2)
                             (gs-u32 (isa.spirv::spv-enum MemorySemantics AcquireRelease UniformMemory))))
          ((= (grv-p-atomic-kind-p k) 1) (gs-atomic x))
          ((and (= *gs-ban-srem* 1) (= k (grv-kind "srem")))
           (let* ((a0 (gs-val (grv-arg-of x 0))) (a1 (gs-val (grv-arg-of x 1)))
                  (q (isa.spirv:spv-op m isa.spirv::OpSDiv *gs-t-u32* :new a0 a1))
                  (p (isa.spirv:spv-op m isa.spirv::OpIMul *gs-t-u32* :new q a1)))
             (declare (type u32 a0 a1 q p))
             (setf (aref *gs-id* x) (isa.spirv:spv-op m isa.spirv::OpISub *gs-t-u32* :new a0 p))))
          ((= k (grv-kind "input")) (gs-io x 0))
          ((= k (grv-kind "output")) (gs-io x 1))
          ((= k (grv-kind "cbank")) (gs-cbank x))
          ((= k (grv-kind "kill")) (gs-kill x))
          ((= k (grv-kind "ddx")) (gs-deriv x 0))
          ((= k (grv-kind "ddy")) (gs-deriv x 1))
          ((= k (grv-kind "sample")) (gs-sample x))
          ((or (= k (grv-kind "image-load")) (= k (grv-kind "image-store")))
           (gs-refuse 2 k))
          ((/= (aref *grv-p-fuse* x) 0) (grvspv-fuse-emit x (aref *grv-p-fuse* x)))
          ((= (grvspv-emit-kind x) 0) (gs-refuse 1 k)))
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

(defun gs-begin ()
  "an empty module: its header, the types every graph reads, main's first block"
  (let ((m *gs-m*))
    (isa.spirv::sps-clear-module m)
    (dotimes (i 1024) (setf (aref *gs-cid* i) 0 (aref *gs-ckey* i) 0))
    (dotimes (i 512) (setf (aref *gs-c64cid* i) 0 (aref *gs-c64val* i) 0))
    (dotimes (i +gs-bindings+) (setf (aref *gs-sb* i) 0 (aref *gs-cbank* i) 0 (aref *gs-cb-ptr* i) 0))
    (dotimes (i +gs-io-slots+) (setf (aref *gs-in-var* i) 0 (aref *gs-out-var* i) 0))
    (dotimes (i +gs-samplers+) (setf (aref *gs-sampler-var* i) 0 (aref *gs-sampler-type* i) 0 (aref *gs-image-type* i) 0))
    (dotimes (i 16) (setf (aref *gs-dim-image* i) 0 (aref *gs-dim-sampled* i) 0))
    (dotimes (x *grv-n*) (setf (aref *gs-id* x) 0))
    (setq *gs-cn* 0 *gs-c64n* 0 *gs-float* 0 *gs-int64* 0 *gs-approx* 0 *gs-phi-n* 0 *gs-t-v2f32* 0
          *gs-t-v3f32* 0 *gs-t-v4f32* 0 *gs-t-v2u32* 0 *gs-t-v3u32* 0 *gs-t-pair* 0 *gs-t-u64* 0
          *gs-p-sb-u32* 0 *gs-p-uni-u32* 0
          *gs-p-in-v3u32* 0 *gs-p-in-v4f32* 0 *gs-p-in-f32* 0 *gs-p-in-bool* 0 *gs-p-out-v4f32* 0 *gs-p-out-f32* 0
          *gs-params* 0 *gs-wgid* 0 *gs-lid* 0 *gs-gid* 0 *gs-clip-var* 0 *gs-depth-used* 0 *gs-image-query* 0
          *gs-in-used* 0 *gs-out-used* 0 *gs-sampler-mask* 0)
    (isa.spirv:spv-op m isa.spirv::OpCapability 'isa.spirv::Shader)
    (setq *gs-glsl* (isa.spirv:spv-op m isa.spirv::OpExtInstImport :new "GLSL.std.450"))
    (isa.spirv:spv-op m isa.spirv::OpMemoryModel 'isa.spirv::Logical 'isa.spirv::GLSL450)
    (setq *gs-main* (isa.spirv::spv-id m)
          *gs-t-void* (isa.spirv:spv-op m isa.spirv::OpTypeVoid :new)
          *gs-t-u32* (isa.spirv:spv-op m isa.spirv::OpTypeInt :new 32 0)
          *gs-t-bool* (isa.spirv:spv-op m isa.spirv::OpTypeBool :new)
          *gs-t-f32* (isa.spirv:spv-op m isa.spirv::OpTypeFloat :new 32))
    (setq *gs-t-fn* (isa.spirv:spv-op m isa.spirv::OpTypeFunction :new *gs-t-void*))
    (isa.spirv:spv-op m isa.spirv::OpFunction *gs-t-void* *gs-main* 'isa.spirv::None *gs-t-fn*)
    (gs-label (isa.spirv::spv-id m))
    nil))

(defun gs-finish (spec-wg spec-wg-id spec-wg-default)
  "main ended, the entry point (its Input built-ins), WorkgroupSize/LocalSize and the float environment: the
   module in *GS-WORDS* -> its words, 0 when a section was full"
  (declare (type u32 spec-wg spec-wg-id spec-wg-default))
  (let ((m *gs-m*))
    (isa.spirv:spv-op m isa.spirv::OpReturn)
    (isa.spirv:spv-op m isa.spirv::OpFunctionEnd)
    (let ((at (isa.spirv:spv-open m :entry isa.spirv::OpEntryPoint)))
      (isa.spirv::spv-put m :entry
                          (cond ((or (= *gs-harness* 1) (= *gs-stage* (gfx-code shade-stage compute)))
                                 (isa.spirv::spv-enum ExecutionModel GLCompute))
                                ((= *gs-stage* (gfx-code shade-stage vertex)) (isa.spirv::spv-enum ExecutionModel Vertex))
                                (t (isa.spirv::spv-enum ExecutionModel Fragment))))
      (isa.spirv::spv-put m :entry *gs-main*)
      (isa.spirv::spv-put m :entry #x6E69616D)       ; "main"
      (isa.spirv::spv-put m :entry 0)
      (unless (= *gs-wgid* 0) (isa.spirv::spv-put m :entry *gs-wgid*))
      (unless (= *gs-lid* 0) (isa.spirv::spv-put m :entry *gs-lid*))
      (unless (= *gs-gid* 0) (isa.spirv::spv-put m :entry *gs-gid*))
      (dotimes (i +gs-io-slots+)
        (unless (= (aref *gs-in-var* i) 0) (isa.spirv::spv-put m :entry (aref *gs-in-var* i))))
      (dotimes (i +gs-io-slots+)
        (let ((v (aref *gs-out-var* i)))
          (declare (type u32 v))
          (unless (or (= v 0) (dotimes (j i nil) (when (= (aref *gs-out-var* j) v) (return t))))
            (isa.spirv::spv-put m :entry v))))
      (isa.spirv:spv-close m :entry at))
    (cond ((= *gs-harness* 1)
           (isa.spirv:spv-op m isa.spirv::OpExecutionMode *gs-main* 'isa.spirv::LocalSize 64 1 1))
          ((= *gs-stage* (gfx-code shade-stage fragment))
           (isa.spirv:spv-op m isa.spirv::OpExecutionMode *gs-main* 'isa.spirv::OriginUpperLeft)
           (when (= *gs-depth-used* 1)
             (isa.spirv:spv-op m isa.spirv::OpExecutionMode *gs-main* 'isa.spirv::DepthReplacing)))
          ((= *gs-stage* (gfx-code shade-stage vertex)) nil)
          ((/= spec-wg 0)
           (let* ((wg-def (if (= spec-wg-default 0) 1 spec-wg-default))
                  (wg-x (isa.spirv:spv-op m isa.spirv::OpSpecConstant *gs-t-u32* :new wg-def))
                  (one (gs-u32 1))
                  (wg-v (isa.spirv:spv-op m isa.spirv::OpSpecConstantComposite (gs-v3u32) :new wg-x one one)))
             (declare (type u32 wg-def wg-x one wg-v))
             (isa.spirv:spv-op m isa.spirv::OpDecorate wg-x 'isa.spirv::SpecId spec-wg-id)
             (isa.spirv:spv-op m isa.spirv::OpDecorate wg-v 'isa.spirv::BuiltIn 'isa.spirv::WorkgroupSize)))
          (t (isa.spirv:spv-op m isa.spirv::OpExecutionMode *gs-main* 'isa.spirv::LocalSize (ash 1 *grv-group-log2*) 1 1)))
    (when (= *gs-int64* 1)
      (isa.spirv:spv-op m isa.spirv::OpCapability 'isa.spirv::Int64))
    (when (= *gs-float* 1)
      (isa.spirv:spv-op m isa.spirv::OpCapability 'isa.spirv::DenormPreserve)
      (isa.spirv:spv-op m isa.spirv::OpCapability 'isa.spirv::SignedZeroInfNanPreserve)
      (isa.spirv:spv-op m isa.spirv::OpExtension "SPV_KHR_float_controls")
      (isa.spirv:spv-op m isa.spirv::OpExecutionMode *gs-main* 'isa.spirv::DenormPreserve 32)
      (isa.spirv:spv-op m isa.spirv::OpExecutionMode *gs-main* 'isa.spirv::SignedZeroInfNanPreserve 32))
    (isa.spirv:spv-finish m *gs-words* #x00010300)))

(defun grvspv-compile-stage (stage &key (spec-wg *gs-spec-wg*) (spec-wg-id *gs-spec-wg-id*) (spec-wg-default *gs-spec-wg-default*))
  "the graph (its roots given) as a SPIR-V module of STAGE (compute, vertex, fragment) in *GS-WORDS* -> its words, or 0 (*GRVSPV-WHY*)"
  (declare (type u32 stage spec-wg spec-wg-id spec-wg-default))
  (setq *grvspv-why* 0 *grvspv-why-kind* 0 *gs-words-n* 0 *gs-stage* stage)
  (let ((n 0))
    (declare (type u32 n))
    (grv-expand-graph *grvspv-expanded* +grvspv-expand-slot+)
    (cond ((/= *grv-full* 0) (gs-refuse 4 0))
          (t (grv-dead)
             (cond ((= (grv-p-outs 1 1 1) 1) (gs-refuse 4 0))
                   (t (grv-p-fuse grvspv-fuse-match grvspv-fuse-inner)
                      (gs-begin)
                      (gs-region 0)
                      (when (= *grvspv-why* 0)
                        (setq n (gs-finish spec-wg spec-wg-id spec-wg-default))
                        (when (= n 0) (gs-refuse 4 0))
                        (setq *gs-words-n* n))))))
    (grvspv-reset-iface)
    n))

(defun grvspv-compile (&key (spec-wg *gs-spec-wg*) (spec-wg-id *gs-spec-wg-id*) (spec-wg-default *gs-spec-wg-default*))
  "the graph (its roots given) as a GLCompute module in *GS-WORDS* -> its words, or 0 (*GRVSPV-WHY*)"
  (declare (type u32 spec-wg spec-wg-id spec-wg-default))
  (grvspv-compile-stage (gfx-code shade-stage compute) :spec-wg spec-wg :spec-wg-id spec-wg-id :spec-wg-default spec-wg-default))
(defun grvspv-compile-vs () "the active grv vertex graph as a SPIR-V Vertex module in *GS-WORDS* -> words, or 0."
  (grvspv-compile-stage (gfx-code shade-stage vertex)))
(defun grvspv-compile-ps () "the active grv fragment graph as a SPIR-V Fragment module in *GS-WORDS* -> words, or 0."
  (grvspv-compile-stage (gfx-code shade-stage fragment)))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(grvspv-compile-stage grvspv-compile grvspv-compile-vs grvspv-compile-ps
            grvspv-reset-iface grvspv-in-slot grvspv-out-slot grvspv-cbank-size
            *gs-words* *gs-words-n* *grvspv-why* *grvspv-why-kind*
            *gs-in-used* *gs-out-used* *gs-sampler-mask* *gs-harness* *gs-cbank-set*)))
