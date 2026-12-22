;;;; spv.lisp - the SPIR-V host layer: SPIR-V operations on four 32-bit lanes as tiles, for every guest.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A pair onto SPIR-V (rsxspv.lisp) or grvspv.lisp covers a guest's lane
;;;; body (one lane of a VMAP: LANE-MAP, guest.lisp) with these tiles. A tile
;;;; is one SPIR-V operation instance on a four-lane vector, its lane body
;;;; taken from the operation's DEFSPV semantics (SPV-SEM-LAMBDA), with a
;;;; lane kind for its result and each operand:
;;;;
;;;;   :u32   a 32-bit integer lane (uvec4)
;;;;   :f32   a 32-bit float lane, as its bits (vec4)
;;;;   :bool  a boolean lane, 0 or 1 (bvec4)
;;;;
;;;; priced by the build's GPU cost model (docs/cost.md), an operation it
;;;; cannot run priced out. The integer set (SPV-INT-TILES) and the float set
;;;; (SPV-FLOAT-TILES, under the float environment a pair's modules declare)
;;;; come from the one builder (SPV-TILE). GPU-OPERAND-VALUE is how a tile
;;;; sees an operand (PLAN-EXPR's OPERAND).
;;;;
;;;; Scalar tiles: the same operations on one lane (LANES 1: uint, float,
;;;; bool), for a guest whose invocation is one lane (SM53: one 32-bit lane
;;;; for each invocation). Their bodies are the operations' DEFSPV semantics
;;;; on the scalar type, so the cover matches them as the vector ones; their
;;;; price is the scalar type's.
;;;;
;;;; The scalar host (SPV-SCALAR-HOST, the table :spv-scalar) is the SPIR-V
;;;; view of a DEFINSN guest for the generic front (front.lisp): its tiles
;;;; on the guest view every scalar GPU host shares (host-gpu.lisp: what a
;;;; leaf is, the identities the cover also tries, the kind of a write).
;;;; Where a value lives is the run-time translator's choice, not the
;;;; view's: spvxl.lisp's (step 9c) keeps each register and slot in a
;;;; Private variable.

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(spv-lane-type spv-tile spirv-int-ops spv-int-tiles spv-float-tiles spv-tile-cost
            *spv-float-rules* spv-float-body spv-float-leaf-p spv-emit-step spv-float-host
            spv-scalar-int-tiles spv-scalar-float-tiles spv-scalar-tile-cost
            spv-scalar-host spv-window-tiles spv-scalar-mem-tiles spv-image-tiles
            float-relax float-relaxations spv-relaxed-p spv-float-insn-p))

  ;; SPIR-V's SPV-VMAP, a vmap of any lane count and widths, counts as
  ;; vocabulary: it is a core candidate
  (pushnew "SPV-VMAP" *vocabulary-macros* :test #'string=)

  (defun spv-lane-type (kind &optional (lanes 4))
    "the SPIR-V type of lane KIND: a vector of four, or with LANES 1 the scalar"
    (if (= lanes 1)
        (ecase kind (:u32 'isa.spirv::i32) (:f32 'isa.spirv::f32) (:f64 'isa.spirv::f64) (:bool 'isa.spirv::bool))
        (ecase kind (:u32 'isa.spirv::v4i32) (:f32 'isa.spirv::v4f32) (:bool 'isa.spirv::v4bool))))

  (defun spv-lambda-body (l lanes)
    "-> the params and the body of one lane of L, an instantiated semantics
     (SPV-SEM-LAMBDA): its vmap's lane (LANE-LAMBDA), or with LANES 1 the
     lambda's own"
    (let ((form (car (last (cddr l)))))
      (if (= lanes 1)
          (values (second l) form)
          (lane-lambda form))))

  (defparameter *spv-float-rules*
    `((precision (w n x) (isa.spirv::spv-ulp w n x) x)
      (inherited (w x) (isa.spirv::spv-inexact w x) x)
      ;; a guard whose result is the operation's own (x / 0, 1 / sqrt(0))
      (same-result (c x) (if c x x) x)
      (square-root (f x) (if (and (= (fsign f x) 1) (not (fzero-p f x))) (fdefault-nan f) (fsqrt f :rne x))
       (fsqrt f :rne x))
      ;; the class of a flushed operand (the :flush environment's FDAZ) is the operand's: a
      ;; subnormal flushes to a zero, and neither is a NaN or an infinity
      (nan-flushed (f x) (fnan-p f (fdaz f x)) (fnan-p f x))
      (inf-flushed (f x) (finf-p f (fdaz f x)) (finf-p f x))
      ;; Log2's log(1.0) = +0 [GLSL450R17]: core's FLOG2 of 1.0 is +0
      (log2-one (x) (if (= (feq :f32 x (fconst :f32 1.0)) 1) 0 (flog2 :f32 x)) (flog2 :f32 x))
      ;; Under :flush, the special-value guard results are Inf, NaN or 0 (never subnormal), so fftz is identity
      (fdiv-zero-fftz (a b)
       (if (fzero-p :f32 (fdaz :f32 b))
           (fdiv :f32 :rne (fdaz :f32 a) (fdaz :f32 b))
           (fftz :f32 (fdiv :f32 :rne (fdaz :f32 a) (fdaz :f32 b))))
       (fftz :f32 (fdiv :f32 :rne (fdaz :f32 a) (fdaz :f32 b))))
      (rsqrt-guard-fftz (x)
       (if (or (fzero-p :f32 (fdaz :f32 x)) (= (fsign :f32 (fdaz :f32 x)) 1))
           (fdiv :f32 :rne (fconst :f32 1.0) (fsqrt :f32 :rne (fdaz :f32 x)))
           (fftz :f32 (fdiv :f32 :rne (fconst :f32 1.0) (fsqrt :f32 :rne (fdaz :f32 x)))))
       (fftz :f32 (fdiv :f32 :rne (fconst :f32 1.0) (fsqrt :f32 :rne (fdaz :f32 x)))))
      (square-root-fftz (x)
       (if (and (= (fsign :f32 (fdaz :f32 x)) 1) (not (fzero-p :f32 (fdaz :f32 x))))
           (fdefault-nan :f32)
           (fftz :f32 (fsqrt :f32 :rne (fdaz :f32 x))))
       (fftz :f32 (fsqrt :f32 :rne (fdaz :f32 x))))
      (exp2-inf-fftz (x)
       (if (finf-p :f32 x)
           (fexp2 :f32 (fdaz :f32 x))
           (fftz :f32 (fexp2 :f32 (fdaz :f32 x))))
       (fftz :f32 (fexp2 :f32 (fdaz :f32 x))))
      (log2-guard-fftz (x)
       (if (or (fzero-p :f32 (fdaz :f32 x)) (= (fsign :f32 (fdaz :f32 x)) 1) (finf-p :f32 x)
               (= (feq :f32 (fdaz :f32 x) (fconst :f32 1.0)) 1))
           (flog2 :f32 (fdaz :f32 x))
           (fftz :f32 (flog2 :f32 (fdaz :f32 x))))
       (fftz :f32 (flog2 :f32 (fdaz :f32 x))))
      (sin-inf-fftz (x)
       (if (finf-p :f32 x)
           (fsin :f32 (fdaz :f32 x))
           (fftz :f32 (fsin :f32 (fdaz :f32 x))))
       (fftz :f32 (fsin :f32 (fdaz :f32 x))))
      (cos-inf-fftz (x)
       (if (finf-p :f32 x)
           (fcos :f32 (fdaz :f32 x))
           (fftz :f32 (fcos :f32 (fdaz :f32 x))))
       (fftz :f32 (fcos :f32 (fdaz :f32 x))))
      ;; OpConvertFToU / OpConvertFToS: collapse outer Inf/NaN guard and inner integer-bounds check
      ;; into one range guard matching the IEEE binary32 truncation domain (-1 < x < 2^32, -2^31 <= x < 2^31)
      (fcvt-u32-guard (v x)
       (if (or (finf-p :f32 v) (fnan-p :f32 v))
           (undefined-behavior)
           (if (<= 0 (fcvt-to-int :f32 :rtz x -1 4294967296) (ones 32))
               (fcvt-to-int :f32 :rtz x -1 4294967296)
               (undefined-behavior)))
       (if (not (and (= (flt :f32 #xBF800000 x) 1) (= (flt :f32 x #x4F800000) 1)))
           (undefined-behavior)
           (fcvt-to-int :f32 :rtz x 0 4294967295)))
      (fcvt-s32-guard (v x)
       (if (or (finf-p :f32 v) (fnan-p :f32 v))
           (undefined-behavior)
           (if (<= -2147483648 (fcvt-to-int :f32 :rtz x -2147483649 2147483648) 2147483647)
               (wrap 32 (fcvt-to-int :f32 :rtz x -2147483649 2147483648))
               (undefined-behavior)))
       (if (not (and (= (fle :f32 #xCF000000 x) 1) (= (flt :f32 x #x4F000000) 1)))
           (undefined-behavior)
           (wrap 32 (fcvt-to-int :f32 :rtz x -2147483648 2147483647)))))
    "(name vars pattern replacement): the SPIR-V float semantics under a
     module's float environment (denormals and NaNs preserved) in the
     spelling of the plain primitive; each is an IEEE identity (checked by
     tests/isel/rsxspv.lisp)")

  (defun apply-float-rules (x)
    (let ((x (if (and (consp x) (not (eq (car x) 'quote))) (mapcar #'apply-float-rules x) x)))
      (dolist (r *spv-float-rules* x)
        (destructuring-bind (name vars pattern replacement) r
          (declare (ignore name))
          (let ((b (unify pattern x vars nil)))
            (unless (eq b :fail)
              (return (apply-float-rules (sublis b replacement)))))))))

  (defun spv-float-body (op rtype ops fenv &optional (lanes 4))
    "-> params and the lane body of SPIR-V operation OP, under the float
     environment FENV, as the matcher sees it: *SPV-FLOAT-RULES* applied,
     float constants as their bits; LANES 1 for a scalar RTYPE"
    (let* ((l (isa.spirv:spv-sem-lambda op rtype :ops ops :fenv fenv))
           ;; a scalar body's LETs (the :flush environment's operands given FDAZ) written in, as a
           ;; guest's are, before the rules read it
           (l (canon (apply-float-rules (if (= lanes 1) (let-inline l) l)))))
      (multiple-value-bind (params body) (spv-lambda-body l lanes)
        (and params (values params (float-literals body))))))

  (defun spv-extract-daz-either (body params)
    "Rewrite (spv-either v (fdaz f v)) for V in PARAMS inside BODY to V,
     returning (values new-body daz-vars).  Operations with :daz :any only
     guarantee flushed-input semantics when V is already free of subnormals."
    (let ((daz nil))
      (labels ((walk (x)
                 (cond ((or (atom x) (eq (car x) 'quote)) x)
                       ((and (consp x) (symbolp (car x)) (string= (symbol-name (car x)) "SPV-EITHER")
                             (= (length x) 3) (member (second x) params)
                             (consp (third x)) (eq (car (third x)) 'fdaz) (= (length (third x)) 3)
                             (eq (third (third x)) (second x)))
                        (pushnew (second x) daz)
                        (second x))
                       (t (mapcar #'walk x)))))
        (values (walk body) (nreverse daz)))))

  (defun spv-tile (op rkind okinds &key fenv (lanes 4) (ops (mapcar (lambda (k) (spv-lane-type k lanes)) okinds))
                                       guarded)
    "the tile of SPIR-V operation OP with result lane RKIND and operand
     lanes OKINDS (nil: as many RKIND lanes as its lane body takes; OPS: the
     operand types its semantics is instantiated with, nil for the result's;
     FENV: the float environment, for a float operation; LANES: 4, or 1 for
     the scalar operation; GUARDED: allow a guarded UB body when only the
     outer guard holds undefined-behavior), or nil when its lane body is
     not one form or, for a float operation, is undefined"
    (multiple-value-bind (params body)
        (if fenv
            (spv-float-body op (spv-lane-type rkind lanes) ops fenv lanes)
            (spv-lambda-body (canon (isa.spirv:spv-sem-lambda op (spv-lane-type rkind lanes) :ops ops)) lanes))
      (multiple-value-bind (body daz-inputs) (spv-extract-daz-either body params)
        (and params
             (or (not fenv)
                 (and (not (mentions-p body '(isa.spirv::spv-either)))
                      (or (not (mentions-p body '(undefined undefined-behavior)))
                          (and guarded (consp body) (eq (car body) 'if) (= (length body) 4)
                               (consp (third body)) (eq (car (third body)) 'undefined-behavior)
                               (not (mentions-p (second body) '(undefined undefined-behavior)))
                               (not (mentions-p (fourth body) '(undefined undefined-behavior)))))))
             (append (list :op op :rkind rkind :params params
                           :okinds (or okinds (mapcar (constantly rkind) params)) :body body)
                     (and daz-inputs (list :daz-inputs daz-inputs))
                     (and (= lanes 1) (list :lanes 1)))))))

  (defun spirv-int-ops (&optional (type 'isa.spirv::v4i32))
    "(name . lambda) of the SPIR-V operations with integer lane semantics on
     a uvec4 (or TYPE, the scalar uint), one type for operands and result,
     sorted by name"
    (let ((r nil))
      (dolist (i isa.spirv::*spv-inst-list*)
        (let ((sem (isa.spirv::spvi-sem i)))
          (when (and sem (null (isa.spirv::spvi-set i))
                     ;; Vulkan Shader modules only declare Shader (no Kernel or vendor extensions)
                     (null (isa.spirv::spvi-exts i))
                     (or (null (isa.spirv::spvi-caps i))
                         (member "Shader" (isa.spirv::spvi-caps i) :test #'string=))
                     (assoc :int (isa.spirv::spvs-clauses sem))
                     (null (isa.spirv::spvs-expander sem))
                     (null (isa.spirv::spvs-reference sem))
                     ;; comparisons yield bool vectors, not a uvec4
                     (not (search "Relational" (isa.spirv::spvi-class i)))
                     ;; one type for operands and result (conversions need two)
                     (not (eq (third (assoc :int (isa.spirv::spvs-clauses sem))) :require))
                     (not (mentions-p (isa.spirv::spvs-clauses sem)
                                      (list (find-symbol "SPV-MEMBERS" :isa.spirv))))
                     (every (lambda (p) (and (not (isa.spirv::spv-literal-kind-p (second p)))
                                             (not (eq (third p) :rest))))
                            (isa.spirv::spvs-params sem)))
            (push (cons (isa.spirv::spvi-name i)
                        (canon (isa.spirv:spv-sem-lambda (isa.spirv::spvi-name i) type)))
                  r))))
      (sort r #'string< :key #'car)))

  (defvar *spv-int-tiles* nil)

  (defun spv-int-tiles ()
    "integer operations on uvec4, comparisons to bvec4, selects and logical
     operations on bvec4"
    (or *spv-int-tiles*
        (setq *spv-int-tiles*
              (remove nil
                      (append
                       (mapcar (lambda (o)
                                 (multiple-value-bind (params body) (lane-lambda (car (last (cddr (cdr o)))))
                                   (and params (list :op (car o) :rkind :u32 :params params
                                                     :okinds (mapcar (constantly :u32) params) :body body))))
                               (spirv-int-ops))
                       (mapcar (lambda (op) (spv-tile op :bool '(:u32 :u32)))
                               '("OpIEqual" "OpINotEqual" "OpUGreaterThan" "OpUGreaterThanEqual"
                                 "OpULessThan" "OpULessThanEqual" "OpSGreaterThan" "OpSGreaterThanEqual"
                                 "OpSLessThan" "OpSLessThanEqual"))
                       (list (spv-tile "OpSelect" :u32 '(:bool :u32 :u32))
                             (spv-tile "OpLogicalNot" :bool '(:bool) :ops nil)
                             (spv-tile "OpLogicalAnd" :bool '(:bool :bool) :ops nil)
                             (spv-tile "OpLogicalOr" :bool '(:bool :bool) :ops nil)))))))

  (defvar *spv-float-tiles* nil "((fenv . tiles) ...)")

  (defun spv-float-tiles (fenv)
    "float operations on vec4, ordered comparisons to bvec4, the select, the logical operations on bvec4,
     under the float environment FENV"
    (or (cdr (assoc fenv *spv-float-tiles* :test #'equal))
        (let ((tiles (remove nil
                             (append
                              (mapcar (lambda (op) (spv-tile op :f32 '(:f32 :f32) :fenv fenv))
                                      '("OpFAdd" "OpFSub" "OpFMul" "OpFDiv" (glsl "Pow")))
                              (mapcar (lambda (op) (spv-tile op :f32 '(:f32) :fenv fenv))
                                      '("OpFNegate" (glsl "FAbs") (glsl "Floor") (glsl "Sqrt") (glsl "InverseSqrt")
                                        (glsl "Exp2") (glsl "Log2") (glsl "Sin") (glsl "Cos")))
                              (mapcar (lambda (op) (spv-tile op :bool '(:f32 :f32) :fenv fenv))
                                      '("OpFOrdEqual" "OpFOrdNotEqual" "OpFUnordNotEqual" "OpFOrdLessThan"
                                        "OpFOrdGreaterThan" "OpFOrdLessThanEqual" "OpFOrdGreaterThanEqual"))
                              (list (spv-tile "OpSelect" :f32 '(:bool :f32 :f32) :fenv fenv)
                                    ;; the logical operations on the comparisons' bvec4s
                                    (spv-tile "OpLogicalNot" :bool '(:bool) :ops nil)
                                    (spv-tile "OpLogicalAnd" :bool '(:bool :bool) :ops nil)
                                    (spv-tile "OpLogicalOr" :bool '(:bool :bool) :ops nil))))))
          (push (cons fenv tiles) *spv-float-tiles*)
          tiles)))

  (defun spv-tile-cost (op kind)
    "the build-time GPU cost model (docs/cost.md), in cost units, of SPIR-V
     operation OP with result lane KIND; an operation the model cannot run
     is priced out"
    (let ((f (find-symbol "SPV-OP-COST-UNITS" :isa.spirv)))
      (if (and f (fboundp f))
          (or (funcall f op (spv-lane-type kind)) 1000000)
          1)))

  (defun spv-float-leaf-p (expr kind leaves)
    "a free operand of a float lane: a lane variable or a constant's bits"
    (and (eq kind :f32) (or (member expr leaves) (integerp expr))))

  (defun spv-emit-step (step type-of)
    "the form writing one SSA step (%n op args...) of a plan in the SPIR-V
     module of SH (a shade builder), its result type (TYPE-OF op)"
    (destructuring-bind (var op &rest args) step
      (declare (ignore var))
      (when (and (consp op) (member (car op) '(:window :tex)))
        (error "the window's accesses and the texture tiles are emitted by the run-time translator (spvxl.lisp)"))
      (let ((type (funcall type-of op)))
        (if (consp op)
            `(isa.spirv::sps-glsl sh ,(intern (string-upcase (second op)) :isel) ,type ,@args)
            `(isa.spirv:spv-op (isa.spirv::sps-m sh) ,(intern (string-upcase op) :isa.spirv) ,type :new ,@args)))))

  ;; the host tables (tile.lisp): the integer set, and the float set under a
  ;; module's float environment
  (define-isel-host :spv-int
    :tiles spv-int-tiles :cost spv-tile-cost :operand gpu-operand-value :emitter spv-emit-step)

  (defun spv-daz-flushed-p (expr)
    "Is binary32 float EXPR provably invariant under FDAZ (zero, normal, Inf, NaN)?"
    (cond ((integerp expr)
           (or (= (ldb (byte 31 0) expr) 0) (>= (ldb (byte 8 23) expr) 1)))
          ((not (consp expr)) nil)
          ((and (member (car expr) '(fdaz fftz fround-int int-to-f)) (eq (second expr) :f32)) t)
          ((and (member (car expr) '(fneg fabs)) (eq (second expr) :f32) (= (length expr) 3))
           (spv-daz-flushed-p (third expr)))
          ((and (eq (car expr) 'wrap) (= (length expr) 3) (eql (second expr) 31))
           (spv-daz-flushed-p (third expr)))
          ((and (eq (car expr) 'logxor) (= (length expr) 3) (eql (third expr) #x80000000))
           (spv-daz-flushed-p (second expr)))
          ((and (eq (car expr) 'if) (= (length expr) 4))
           (and (spv-daz-flushed-p (third expr)) (spv-daz-flushed-p (fourth expr))))
          (t nil)))

  (defun spv-daz-bind-target (tile p k target)
    "Reject raw subnormal-capable targets on parameters marked :daz-inputs so
     the cover inserts an explicit flush before Trunc/Floor/Ceil/RoundEven,
     reject OpConvertUToF targets not provably in [0, 2^32), and reject
     potentially negative operands on unsigned shift counts, bitfield
     offsets/counts, and OpUMulExtended inputs."
    (declare (ignore k))
    (let ((op (getf tile :op)))
      (cond ((and (member p (getf tile :daz-inputs)) (not (spv-daz-flushed-p target)))
             :reject)
            ((and (equal op "OpConvertUToF")
                  (not (let ((w (gpu-scalar-width target))) (and w (<= w 32)))))
             :reject)
            ((and (equal op '(:u32x2-to-f64))
                  (not (let ((w (gpu-scalar-width target))) (and w (<= w 32)))))
             :reject)
            ((and (member op '((:f64-to-lo) (:f64-to-hi)) :test #'equal)
                  (not (or (mentions-p target '(:f64))
                           (let ((w (uwidth target)))
                             (and w (> w 32) (not (and (consp target) (member (car target) '(+ - *)))))))))
             :reject)
            ((or (equal op '(:mulhi "OpUMulExtended"))
                 (and (member op '("OpShiftLeftLogical" "OpShiftRightLogical" "OpShiftRightArithmetic")
                              :test #'equal)
                      (eq p (second (getf tile :params))))
                 (and (member op '("OpBitFieldInsert" "OpBitFieldUExtract" "OpBitFieldSExtract")
                              :test #'equal)
                      (member p (cddr (getf tile :params)))))
             (multiple-value-bind (lo hi) (const-range target)
               (declare (ignore hi))
               (if (and lo (>= lo 0)) target :reject)))
            (t target))))

  (defun spv-float-host (fenv)
    "the host table of the float tiles under the float environment FENV"
    (list :tiles (lambda () (spv-float-tiles fenv)) :leaf-p #'spv-float-leaf-p :cost #'spv-tile-cost
          :operand #'gpu-operand-value :bind-target #'spv-daz-bind-target :emitter #'spv-emit-step))

  ;; ---- scalar tiles (header) -----------------------------------------------------

  (defvar *spv-scalar-int-tiles* nil)

  (defun spv-scalar-int-tiles ()
    "SPV-INT-TILES's set on the scalar types: integer operations on uint,
     comparisons to bool, the select and the logical operations on bool"
    (or *spv-scalar-int-tiles*
        (setq *spv-scalar-int-tiles*
              (remove nil
                      (append
                       (mapcar (lambda (o)
                                 (multiple-value-bind (params body) (spv-lambda-body (cdr o) 1)
                                   ;; OpBitFieldSExtract's DEFSPV binds (let ((f ...))) and spells sext
                                   ;; with logbitp; normalize it to (sext count ...) so guest sext forms
                                   ;; cover cleanly through tile-defined-body's outer undefined guard.
                                   (when (and params (string= (car o) "OpBitFieldSExtract"))
                                     (destructuring-bind (base offset count) params
                                       (setq body `(if (> (+ ,offset ,count) 32)
                                                       (undefined 32)
                                                       (if (= ,count 0)
                                                           0
                                                           (wrap 32 (sext ,count (bit-field ,base ,offset ,count))))))))
                                   (and params (list :op (car o) :rkind :u32 :params params
                                                     :okinds (mapcar (constantly :u32) params) :body body
                                                     :lanes 1))))
                               (spirv-int-ops 'isa.spirv::i32))
                       (mapcar (lambda (op) (spv-tile op :bool '(:u32 :u32) :lanes 1))
                               '("OpIEqual" "OpINotEqual" "OpUGreaterThan" "OpUGreaterThanEqual"
                                 "OpULessThan" "OpULessThanEqual" "OpSGreaterThan" "OpSGreaterThanEqual"
                                 "OpSLessThan" "OpSLessThanEqual"))
                       (list (spv-tile "OpSelect" :u32 '(:bool :u32 :u32) :lanes 1)
                             (spv-tile "OpLogicalNot" :bool '(:bool) :ops nil :lanes 1)
                             (spv-tile "OpLogicalAnd" :bool '(:bool :bool) :ops nil :lanes 1)
                             (spv-tile "OpLogicalOr" :bool '(:bool :bool) :ops nil :lanes 1)
                             (spv-tile "OpLogicalNotEqual" :bool '(:bool :bool) :ops nil :lanes 1)
                             ;; Non-zero count specialization of OpBitFieldSExtract so constant-width
                             ;; sign extensions (e.g. I2F S8/S16) match without an explicit (= count 0) guard.
                             (list :op "OpBitFieldSExtract" :rkind :u32 :lanes 1
                                   :params '(isa.spirv::base isa.spirv::offset isa.spirv::count)
                                   :okinds '(:u32 :u32 :u32)
                                   :body '(if (or (= isa.spirv::count 0)
                                                  (> (+ isa.spirv::offset isa.spirv::count) 32))
                                              (undefined 32)
                                              (wrap 32 (sext isa.spirv::count
                                                             (bit-field isa.spirv::base isa.spirv::offset
                                                                        isa.spirv::count))))))
                       (mapcar (lambda (op) (spv-tile op :u32 '(:u32 :u32) :lanes 1))
                               '((glsl "UMin") (glsl "UMax") (glsl "SMin") (glsl "SMax")))
                       (mapcar (lambda (op) (spv-tile op :u32 '(:u32) :lanes 1))
                               '((glsl "SAbs") (glsl "FindILsb") (glsl "FindUMsb") (glsl "FindSMsb")))
                       (list (list :op '(:mulhi "OpUMulExtended") :rkind :u32
                                   :params '(a b) :okinds '(:u32 :u32)
                                   :body '(bit-field (* a b) 32 32) :lanes 1)
                             (list :op '(:mulhi "OpSMulExtended") :rkind :u32
                                   :params '(a b) :okinds '(:u32 :u32)
                                   :body '(bit-field (* (sext 32 a) (sext 32 b)) 32 32) :lanes 1)))))))

  (defvar *spv-scalar-float-tiles* nil "((fenv . tiles) ...)")

  (defun spv-scalar-float-tiles (fenv)
    "SPV-FLOAT-TILES's set on the scalar types, under the float environment FENV"
    (or (cdr (assoc fenv *spv-scalar-float-tiles* :test #'equal))
        (let ((tiles (remove nil
                             (append
                              (mapcar (lambda (op) (spv-tile op :f32 '(:f32 :f32) :fenv fenv :lanes 1))
                                      '("OpFAdd" "OpFSub" "OpFMul" "OpFDiv" (glsl "Pow")))
                              (mapcar (lambda (op) (spv-tile op :f32 '(:f32) :fenv fenv :lanes 1))
                                      '("OpFNegate" (glsl "FAbs") (glsl "Floor") (glsl "Ceil") (glsl "Trunc")
                                        (glsl "RoundEven") (glsl "Sqrt") (glsl "InverseSqrt")
                                        (glsl "Exp2") (glsl "Log2") (glsl "Sin") (glsl "Cos")))
                              (mapcar (lambda (op) (spv-tile op :bool '(:f32 :f32) :fenv fenv :lanes 1))
                                      '("OpFOrdEqual" "OpFUnordEqual" "OpFOrdNotEqual" "OpFUnordNotEqual"
                                        "OpFOrdLessThan" "OpFUnordLessThan"
                                        "OpFOrdGreaterThan" "OpFUnordGreaterThan"
                                        "OpFOrdLessThanEqual" "OpFUnordLessThanEqual"
                                        "OpFOrdGreaterThanEqual" "OpFUnordGreaterThanEqual"))
                              (mapcar (lambda (op) (spv-tile op :bool '(:f32) :fenv fenv :lanes 1))
                                      '("OpIsNan" "OpIsInf"))
                              ;; a fused host's (FENV :fma t): OpFmaKHR, one rounding ([SPVFMA])
                              (and (getf fenv :fma)
                                   (list (spv-tile "OpFmaKHR" :f32 '(:f32 :f32 :f32) :fenv fenv :lanes 1)))
                              (mapcar (lambda (op) (spv-tile op :u32 '(:f32) :fenv fenv :lanes 1 :guarded t))
                                      '("OpConvertFToU" "OpConvertFToS"))
                              (mapcar (lambda (op) (spv-tile op :f32 '(:u32) :fenv fenv :lanes 1 :ops '(isa.spirv::i32)))
                                      '("OpConvertSToF" "OpConvertUToF"))
                              (list (spv-tile "OpSelect" :f32 '(:bool :f32 :f32) :fenv fenv :lanes 1)
                                    (spv-scalar-bitcast-tile)
                                    (list :op '(:half-to-f32) :rkind :f32 :params '(u) :okinds '(:u32)
                                          :body '(fcvt :f32 :f16 :rne (bit-field u 0 16)) :lanes 1)
                                    (list :op '(:f32-to-half) :rkind :u32 :params '(x) :okinds '(:f32)
                                          :body (if (eq (getf fenv :denorm) :flush)
                                                    '(fcvt :f16 :f32 :rne (fdaz :f32 x))
                                                    '(fcvt :f16 :f32 :rne x))
                                          :lanes 1))
                              ;; 64-bit float operations (tagged :f64 so plan-expr lookup stays distinct from :f32)
                              (mapcar (lambda (op)
                                        (let ((tl (spv-tile op :f64 '(:f64 :f64) :fenv fenv :lanes 1)))
                                          (when tl (list* :op (list :f64 op) (cddr tl)))))
                                      '("OpFAdd" "OpFSub" "OpFMul" "OpFDiv"))
                              (mapcar (lambda (op)
                                        (let ((tl (spv-tile op :f64 '(:f64) :fenv fenv :lanes 1)))
                                          (when tl (list* :op (list :f64 op) (cddr tl)))))
                                      '("OpFNegate" (glsl "FAbs") (glsl "Floor") (glsl "Ceil") (glsl "Trunc")
                                        (glsl "RoundEven") (glsl "Sqrt") (glsl "InverseSqrt")))
                              (mapcar (lambda (op)
                                        (let ((tl (spv-tile op :bool '(:f64 :f64) :fenv fenv :lanes 1)))
                                          (when tl (list* :op (list :f64 op) (cddr tl)))))
                                      '("OpFOrdEqual" "OpFUnordEqual" "OpFOrdNotEqual" "OpFUnordNotEqual"
                                        "OpFOrdLessThan" "OpFUnordLessThan"
                                        "OpFOrdGreaterThan" "OpFUnordGreaterThan"
                                        "OpFOrdLessThanEqual" "OpFUnordLessThanEqual"
                                        "OpFOrdGreaterThanEqual" "OpFUnordGreaterThanEqual"))
                              (mapcar (lambda (op)
                                        (let ((tl (spv-tile op :bool '(:f64) :fenv fenv :lanes 1)))
                                          (when tl (list* :op (list :f64 op) (cddr tl)))))
                                      '("OpIsNan" "OpIsInf"))
                              (and (getf fenv :fma)
                                   (let ((tl (spv-tile "OpFmaKHR" :f64 '(:f64 :f64 :f64) :fenv fenv :lanes 1)))
                                     (and tl (list (list* :op '(:f64 "OpFmaKHR") (cddr tl))))))
                              (let ((up (spv-tile "OpFConvert" :f64 '(:f32) :fenv fenv :lanes 1))
                                    (dn (spv-tile "OpFConvert" :f32 '(:f64) :fenv fenv :lanes 1))
                                    (sel (spv-tile "OpSelect" :f64 '(:bool :f64 :f64) :fenv fenv :lanes 1)))
                                (remove nil
                                        (list (and up (list* :op '(:f64 "OpFConvert") (cddr up)))
                                              (and dn (list* :op '(:f64-to-f32 "OpFConvert") (cddr dn)))
                                              (and sel (list* :op '(:f64 "OpSelect") (cddr sel)))
                                              (list :op '(:u32x2-to-f64) :rkind :f64 :params '(lo hi) :okinds '(:u32 :u32)
                                                    :body '(logior lo (ash hi 32)) :lanes 1)
                                              (list :op '(:f64-to-lo) :rkind :u32 :params '(d) :okinds '(:f64)
                                                    :body '(wrap 32 d) :lanes 1)
                                              (list :op '(:f64-to-hi) :rkind :u32 :params '(d) :okinds '(:f64)
                                                    :body '(ash d -32) :lanes 1))))))))
          (push (cons fenv tiles) *spv-scalar-float-tiles*)
          tiles)))

  (defun spv-scalar-bitcast-tile ()
    "OpBitcast of a float to a uint, from its DEFSPV: the same bits. A
     register of the SPIR-V view is a uint, so a float result is written
     through it; a float operand reads a register as a float leaf
     (GPU-SCALAR-LEAF-P). There is no tile back from a uint to a float:
     the two would make a cycle the cover pays for at each node (a test
     of a float computed as a uint is written on its bits instead,
     FLOAT-ALTERNATIVES)"
    (multiple-value-bind (params body)
        (spv-lambda-body (canon (isa.spirv:spv-sem-lambda "OpBitcast" 'isa.spirv::i32 :ops '(isa.spirv::f32))) 1)
      (list :op "OpBitcast" :rkind :u32 :params params :okinds '(:f32) :body body :lanes 1)))

  (defun spv-scalar-tile-cost (op kind)
    "SPV-TILE-COST of OP on the scalar type of KIND; a window tile's
     (:window op...) the sum of its operations' on uint"
    (let ((f (find-symbol "SPV-OP-COST-UNITS" :isa.spirv)))
      (cond ((not (and f (fboundp f))) 1)
            ((and (consp op) (eq (car op) :mulhi))
             (+ (or (funcall f (second op) 'isa.spirv::i32) 1)
                (or (funcall f "OpCompositeExtract" 'isa.spirv::i32) 1)))
            ((and (consp op) (eq (car op) :half-to-f32))
             (+ (or (funcall f '(glsl "UnpackHalf2x16") 'isa.spirv::v2f32) 1)
                (or (funcall f "OpCompositeExtract" 'isa.spirv::f32) 1)))
            ((and (consp op) (eq (car op) :f32-to-half))
             (or (funcall f '(glsl "PackHalf2x16") 'isa.spirv::i32) 1))
            ((and (consp op) (member (car op) '(:f64 :f64-to-f32)))
             (spv-scalar-tile-cost (second op) kind))
            ((and (consp op) (eq (car op) :u32x2-to-f64))
             (+ (or (funcall f "OpCompositeConstruct" 'isa.spirv::v2u32) 1)
                (or (funcall f '(glsl "PackDouble2x32") 'isa.spirv::f64) 1)))
            ((and (consp op) (member (car op) '(:f64-to-lo :f64-to-hi)))
             (+ (or (funcall f '(glsl "UnpackDouble2x32") 'isa.spirv::v2u32) 1)
                (or (funcall f "OpCompositeExtract" 'isa.spirv::i32) 1)))
            ((and (consp op) (eq (car op) :window))
             (reduce #'+ (mapcar (lambda (o) (or (funcall f o 'isa.spirv::i32) 1000000)) (cdr op))))
            ;; a texture tile: one component of its operation's vec4, which the translator writes once
            ((and (consp op) (eq (car op) :tex))
             (+ (or (funcall f (ecase (second op) (:sample "OpImageSampleImplicitLod") (:fetch "OpImageFetch")
                                  (:gather "OpImageGather") (:query "OpImageQuerySizeLod")
                                  (:grad "OpImageSampleExplicitLod") (:lod "OpImageQueryLod"))
                             (if (member (second op) '(:query :lod)) 'isa.spirv::v4u32 'isa.spirv::v4f32))
                    16)
                (or (funcall f "OpCompositeExtract" 'isa.spirv::f32) 1)))
            (t (or (funcall f op (spv-lane-type kind 1)) 1000000)))))

  ;; ---- the texture tiles (step 9's G10) --------------------------------------------
  ;; A guest's sample by a handle is the core's SHADE-TEX-SAMPLE, -FETCH or
  ;; -GATHER (src/core/shade.lisp): one component's bits. The tile of each is
  ;; that form with its static arguments (the component, the dimension, the
  ;; level's kind, the flags, a gather's component) as constants, and its
  ;; other arguments as operands: the handle (:handle, a leaf the translator
  ;; makes a texture unit of), the coordinates, reference and level (floats;
  ;; a fetch's integers). Its meaning is the image instructions' own: a
  ;; sample of the unit's image and sampler ([SPIRV] OpImageSample*,
  ;; OpImageFetch, OpImageGather, which a host's image tiles model as the
  ;; same core form), then OpCompositeExtract of the component. Which image
  ;; and sampler a unit holds is the draw's (src/sys/nx/gpudraw.lisp), so the
  ;; tile is an identity of the core form, by construction.

  (defvar *spv-image-tiles* nil)

  (defun spv-image-tiles ()
    "the texture tiles (above)"
    (or *spv-image-tiles*
        (setq *spv-image-tiles*
              (let ((out nil))
                (dotimes (dim 4)
                  (dolist (flags '(0 2 4 6))
                    (dotimes (k 4)
                      (dolist (lod-kind '(0 1 2))
                        (push (list :op (list :tex :sample dim lod-kind flags k) :rkind :u32 :lanes 1
                                    :params '(h x y z ref lod) :okinds '(:handle :f32 :f32 :f32 :f32 :f32)
                                    :body `(shade-tex-sample ,k h ,dim ,lod-kind ,flags x y z ref lod))
                              out))
                      (when (member flags '(0 4))
                        (push (list :op (list :tex :fetch dim 0 flags k) :rkind :u32 :lanes 1
                                    :params '(h x y z lod) :okinds '(:handle :u32 :u32 :u32 :u32)
                                    :body `(shade-tex-fetch ,k h ,dim ,flags x y z lod))
                              out)
                        (push (list :op (list :tex :grad dim 0 flags k) :rkind :u32 :lanes 1
                                    :params '(h x y z dx0 dx1 dx2 dy0 dy1 dy2)
                                    :okinds '(:handle :f32 :f32 :f32 :f32 :f32 :f32 :f32 :f32 :f32)
                                    :body `(shade-tex-grad ,k h ,dim ,flags x y z dx0 dx1 dx2 dy0 dy1 dy2))
                              out))
                      (when (member flags '(0 2 4 6))
                        (dotimes (comp 4)
                          (push (list :op (list :tex :gather dim comp flags k) :rkind :u32 :lanes 1
                                      :params '(h x y z ref) :okinds '(:handle :f32 :f32 :f32 :f32)
                                      :body `(shade-tex-gather ,k h ,dim ,flags ,comp x y z ref))
                                out))))))
                (dotimes (k 4)
                  (push (list :op (list :tex :query 0 0 0 k) :rkind :u32 :lanes 1
                              :params '(h lod) :okinds '(:handle :u32)
                              :body `(shade-tex-query ,k h lod))
                        out))
                (dotimes (dim 4)
                  (dolist (flags '(0 4))
                    (dotimes (k 4)
                      (push (list :op (list :tex :lod dim 0 flags k) :rkind :u32 :lanes 1
                                  :params '(h x y z) :okinds '(:handle :f32 :f32 :f32)
                                  :body `(shade-tex-lod ,k h ,dim ,flags x y z))
                            out))))
                (nreverse out)))))

  ;; ---- the storage-buffer window (header, isa/spirv/mem.lisp) -------------------
  ;; The guest's flat memory is a storage buffer of one uint run-time array
  ;; at offset 0 (step 9's Q9 (a)): its byte at offset a is the guest's at
  ;; address a, little-endian as the guest's (DEFMEM :order :le). A word
  ;; access is OpShiftRightLogical of the address by 2, OpAccessChain to that
  ;; element, and OpLoad or OpStore; its meaning comes from those DEFSPVs
  ;; composed, and its reads and writes of the window are the host memory
  ;; forms the prover and HOST-MEMORY-MODEL know (host.lisp's LE-MEM and
  ;; LE-STORE: the w-bit little-endian value at a guest offset, which the
  ;; window is). So a word access is at A's word, A with its low two bits
  ;; clear: a guest access the cover cannot show aligned is not covered.

  (defparameter *spv-window-ptr* '(:ptr :storage-buffer (:struct (:array 0 isa.spirv::i32))))

  (defun spv-window-address (a)
    "the offset of the word OpShiftRightLogical A by 2 and OpAccessChain lead to"
    (let ((shr (canon (isa.spirv:spv-sem-lambda "OpShiftRightLogical" 'isa.spirv::i32)))
          (chain (isa.spirv:spv-sem-lambda "OpAccessChain" '(:ptr :storage-buffer isa.spirv::i32)
                                           :ops (list *spv-window-ptr* 'isa.spirv::i32 'isa.spirv::i32)
                                           :lits '(0 nil))))
      (sublis (list (cons (first (second chain)) 0)
                    (cons (third (second chain)) (sublis (mapcar #'cons (second shr) (list a 2))
                                                         (car (last shr)))))
              (car (last chain)))))

  (defun spv-window-form (form)
    "FORM with the window's reads and writes (SPV-SPACE-READ and -WRITE of
     :storage-buffer) as the host memory forms (header)"
    (cond ((atom form) form)
          ((and (eq (car form) 'isa.spirv::spv-space-read) (eq (second form) :storage-buffer))
           `(le-mem ,(third form) ,(spv-window-form (fourth form))))
          ((and (eq (car form) 'isa.spirv::spv-space-write) (eq (second form) :storage-buffer))
           `(le-store ,(third form) ,(spv-window-form (fourth form)) ,(spv-window-form (fifth form))))
          (t (mapcar #'spv-window-form form))))

  (defun spv-window-tiles ()
    "the word load and the word store through the window (header): a load's
     operand is the address, a store's the address and the value"
    (let* ((addr (spv-window-address 'addr))
           (load (isa.spirv:spv-sem-lambda "OpLoad" 'isa.spirv::i32 :ops '((:ptr :storage-buffer isa.spirv::i32))))
           (store (isa.spirv:spv-sem-lambda "OpStore" 'isa.spirv::void
                                            :ops '((:ptr :storage-buffer isa.spirv::i32) isa.spirv::i32))))
      ;; :spec the DEFSPVs composed, :body the same with the address as
      ;; A's word (proved equal in the test isel_sm53spv), the form a
      ;; guest's aligned access has
      (list (list :op '(:window "OpShiftRightLogical" "OpAccessChain" "OpLoad") :rkind :u32
                  :params '(addr) :okinds '(:u32) :lanes 1
                  :spec (spv-window-form (sublis (list (cons (first (second load)) addr)) (car (last load))))
                  :body '(le-mem 32 (logand (wrap 32 addr) #xFFFFFFFC)))
            (list :op '(:window "OpShiftRightLogical" "OpAccessChain" "OpStore") :rkind :effect
                  :params '(addr value) :okinds '(:u32 :u32) :lanes 1
                  :spec (spv-window-form
                         (sublis (list (cons (first (second store)) addr) (cons (second (second store)) 'value))
                                 ;; OpStore's form is (progn writes nil): the effect is the write
                                 (second (car (last store)))))
                  :body '(le-store 32 (logand (wrap 32 addr) #xFFFFFFFC) (wrap 32 value))))))

  ;; ---- the float policy of a pair (step 9's Q4) -------------------------------------
  ;; :exact (mle): a plan gives the guest's value bit for bit: its canonical
  ;; NaN, and no function a declared bound (core's FAPPROX) does not cover.
  ;; No SPIR-V function has a bound as tight as SM53's MUFU's ([VKSPEC]'s
  ;; table against [PTXISA]'s), so MUFU has no plan. :any-nan (hle): a NaN
  ;; result may be any NaN, and an approximate function of the guest is its
  ;; exact value, which the host's function approximates: the run-time
  ;; translator counts the instructions it writes so (spvxl.lisp). Each is
  ;; one more alternative of the cover, not a change of the guest's meaning.
  ;;
  ;; A fused multiply-add rounded to nearest is a third, on a host with no
  ;; OpFmaKHR (no shaderFmaFloat32, [SPVFMA]): GLSL.std.450 Fma's precision
  ;; is OpFMul's then OpFAdd's, the driver may split it ([VKSPEC]), so
  ;; :any-nan takes the guest's FFMA as the product rounded, then the sum
  ;; rounded, the product flushed where the operands are (FTZ). The two
  ;; differ only where the product is not exact in the format, or is
  ;; subnormal. A fused host (-fma) writes OpFmaKHR, the guest's value.

  ;; FLOAT-RELAX, FLOAT-RELAXATIONS, FNAN-BITS-P and *FLOAT-RELAX-FFMA* live in
  ;; host-gpu.lisp so every GPU host (SPIR-V, DXIL) shares them.

  (defun spv-flush-fapprox-alternatives (expr)
    "Under :any-nan + :flush, MUFU hardware flushes denormal operands and results (matching DenormFlushToZero)."
    (when (mentions-p expr '(fapprox))
      (let* ((rw (grv-flush-fapprox-form expr))
             (r (and rw (float-literals (float-relax rw)))))
        (when (and r (not (equal r expr))) (list r)))))

  (defun spv-scalar-leaf-p (expr kind leaves)
    "GPU-SCALAR-LEAF-P plus 64-bit integer constants for :f64 leaves."
    (or (gpu-scalar-leaf-p expr kind leaves)
        (and (eq kind :f64) (integerp expr) (<= 0 expr #xFFFFFFFFFFFFFFFF))))

  (defun spv-f64-alternatives (expr kind)
    "SPIR-V :f64 scalar identities: zero-low-word shift packing, abs/neg, widening fcvt, and unordered compares."
    (when (consp expr)
      (let ((out nil))
        (when (and (eq kind :f64) (mentions-p expr '(fconst)))
          (let ((fl (float-literals expr)))
            (unless (equal fl expr) (push fl out))))
        (cond ((and (eq kind :f64) (eq (car expr) 'ash) (= (length expr) 3) (eql (third expr) 32))
               (push `(logior 0 (ash ,(second expr) 32)) out))
              ((and (eq kind :f64) (eq (car expr) 'wrap) (= (length expr) 3) (eql (second expr) 63))
               (push `(fabs :f64 ,(third expr)) out))
              ((and (eq kind :f64) (eq (car expr) 'logxor) (= (length expr) 3)
                    (or (eql (third expr) #x8000000000000000) (eql (second expr) #x8000000000000000)))
               (let ((x (if (eql (third expr) #x8000000000000000) (second expr) (third expr))))
                 (push `(fneg :f64 ,x) out)))
              ((and (eq kind :f64) (eq (car expr) 'fftz) (eq (second expr) :f64) (= (length expr) 3)
                    (consp (third expr)) (eq (car (third expr)) 'fcvt)
                    (eq (second (third expr)) :f64) (member (third (third expr)) '(:f16 :f32)))
               (push (third expr) out))
              ((and (eq kind :f64) (eq (car expr) 'fcvt) (= (length expr) 5) (eq (second expr) :f64))
               (cond ((eq (third expr) :f16)
                      (push `(fcvt :f64 :f32 :rne (fcvt :f32 :f16 :rne ,(fifth expr))) out))
                     ((and (eq (third expr) :f32) (not (member (fourth expr) '(0 :rne))))
                      (push `(fcvt :f64 :f32 :rne ,(fifth expr)) out))))
              ((and (eq (car expr) 'funord) (eq (second expr) :f64) (= (length expr) 4))
               (push `(logior (b2i (fnan-p :f64 ,(third expr))) (b2i (fnan-p :f64 ,(fourth expr)))) out))
              ((and (eq kind :f64) (member (car expr) '(fmin fmax)) (eq (second expr) :f64) (= (length expr) 4))
               (destructuring-bind (a b) (cddr expr)
                 (let ((lo (if (eq (car expr) 'fmin) a b)) (hi (if (eq (car expr) 'fmin) b a)))
                   (push `(if (fnan-p :f64 ,a) #x7FF8000000000000
                              (if (fnan-p :f64 ,b) #x7FF8000000000000
                                  (if (= (flt :f64 ,a ,b) 1) ,lo
                                      (if (= (flt :f64 ,b ,a) 1) ,hi
                                          (if (= (bit-field (ash ,a -32) 31 1) 1) ,lo ,hi)))))
                         out)))))
        out)))

  (defun spv-i2f-alternatives (expr kind)
    "Widen sub-32-bit signed integers in int-to-f to 32-bit sext so OpConvertSToF matches."
    (declare (ignore kind))
    (when (and (consp expr) (eq (car expr) 'int-to-f) (= (length expr) 4)
               (member (second expr) '(:f32 :f64))
               (consp (fourth expr)) (eq (car (fourth expr)) 'sext)
               (integerp (second (fourth expr))) (< (second (fourth expr)) 32))
      (list `(int-to-f ,(second expr) ,(third expr) (sext 32 (wrap 32 ,(fourth expr)))))))

  (defun spv-scalar-exact-alternatives (expr kind)
    (append (spv-i2f-alternatives expr kind) (spv-f64-alternatives expr kind) (gpu-scalar-alternatives expr kind)))

  (defun spv-scalar-any-nan-alternatives (expr kind)
    "GPU-SCALAR-ALTERNATIVES and the :any-nan policy's FLOAT-RELAXATIONS, an
     FFMA as the rounded product, then the rounded sum (no OpFmaKHR)"
    (let ((*float-relax-ffma* t))
      (append (spv-i2f-alternatives expr kind) (spv-f64-alternatives expr kind) (float-relaxations expr)
              (gpu-scalar-alternatives expr kind))))

  (defun spv-scalar-any-nan-fused-alternatives (expr kind)
    "SPV-SCALAR-ANY-NAN-ALTERNATIVES on a fused host: an FFMA is OpFmaKHR's"
    (append (spv-i2f-alternatives expr kind) (spv-f64-alternatives expr kind) (float-relaxations expr)
            (gpu-scalar-alternatives expr kind)))

  (defun spv-scalar-any-nan-flush-alternatives (expr kind)
    "SPV-SCALAR-ANY-NAN-ALTERNATIVES under :denorm :flush."
    (let ((*float-relax-ffma* t))
      (append (spv-i2f-alternatives expr kind)
              (spv-f64-alternatives expr kind)
              (spv-flush-fapprox-alternatives expr)
              (float-relaxations expr)
              (gpu-scalar-alternatives expr kind))))

  (defun spv-scalar-any-nan-fused-flush-alternatives (expr kind)
    "SPV-SCALAR-ANY-NAN-FUSED-ALTERNATIVES under :denorm :flush."
    (append (spv-i2f-alternatives expr kind)
            (spv-f64-alternatives expr kind)
            (spv-flush-fapprox-alternatives expr)
            (float-relaxations expr)
            (gpu-scalar-alternatives expr kind)))

  (defun spv-body-mentions-p (form package names)
    "does FORM, an instruction's body as written (INSN-BODY), name an
     operation of NAMES (symbol names)? The macros of PACKAGE, the ISA's,
     are expanded to see"
    (cond ((atom form) nil)
          ((eq (car form) 'quote) nil)
          ((and (symbolp (car form)) (member (symbol-name (car form)) names :test #'string=)) t)
          ((and (symbolp (car form)) (eq (symbol-package (car form)) package) (macro-function (car form)))
           (spv-body-mentions-p (macroexpand-1 form) package names))
          (t (loop for f on form thereis (spv-body-mentions-p (car f) package names)))))

  (defun spv-relaxed-p (form package &optional ffma)
    "does FORM, an instruction's body (SPV-BODY-MENTIONS-P), have what the
     :any-nan policy relaxes: a FAPPROX, a NaN made canonical (a macro
     named CANON), with FFMA (a host with no OpFmaKHR) an FFMA, or under
     *GRV-FLOAT-MODEL* = :UNSAFE directed float rounding?"
    (or (spv-body-mentions-p form package (if ffma '("FAPPROX" "CANON" "FFMA") '("FAPPROX" "CANON")))
        (and (eq *grv-float-model* :unsafe)
             (gpu-body-directed-rounding-p form package))))

  (defun spv-float-insn-p (form package)
    "does FORM, an instruction's body (SPV-BODY-MENTIONS-P), compute with a
     float primitive?"
    (spv-body-mentions-p form package '("FADD" "FSUB" "FMUL" "FFMA" "FDIV" "FSQRT" "FAPPROX" "FCVT" "INT-TO-F"
                                        "FCVT-TO-INT" "FROUND-INT" "FLT" "FLE" "FEQ" "FUNORD" "FMIN" "FMAX")))

  (defun spv-preserve-combine-ok-p (diff base-effects single-effects)
    "On :denorm :preserve hosts, skip expensive multi-modifier combinations that emulate
     denorm flush alongside saturation or 3+ modifiers (handled natively on :flush hosts,
     keeping 2-modifier input pairs like (neg-a ftz), (abs-a ftz), (neg-b ftz), (ftz int-rnd))."
    (let ((base-flush (mentions-p base-effects '(fdaz fftz))))
      (if (and (not base-flush)
               (some (lambda (a)
                       (let ((e (cdr (assoc a single-effects :test #'equal))))
                         (and e (mentions-p e '(fdaz fftz)))))
                     diff))
          (and (<= (length diff) 2)
               (not (some (lambda (a)
                            (let ((e (cdr (assoc a single-effects :test #'equal))))
                              (and e (mentions-p e '(fsat)))))
                          diff)))
          t)))

  (defun spv-scalar-host (&optional fenv (policy :exact))
    "the host table of the SPIR-V view (header): the scalar integer tiles,
     and with the float environment FENV the scalar float tiles, under the
     float POLICY (:exact or :any-nan, above)"
    (check-type policy (member :exact :any-nan))
    (list :tiles (if fenv
                     (lambda () (append (spv-scalar-int-tiles) (spv-window-tiles) (spv-scalar-float-tiles fenv)
                                        (spv-image-tiles)))
                     #'spv-scalar-mem-tiles)
          :leaf-p #'spv-scalar-leaf-p :cost #'spv-scalar-tile-cost :operand #'gpu-operand-value
          :bind-target #'spv-daz-bind-target
          :write-kind #'gpu-scalar-write-kind
          :combine-ok (and fenv (eq (getf fenv :denorm) :preserve) #'spv-preserve-combine-ok-p)
          :alternatives (cond ((not (eq policy :any-nan)) #'spv-scalar-exact-alternatives)
                              ((and (eq (getf fenv :denorm) :flush) (getf fenv :fma))
                               #'spv-scalar-any-nan-fused-flush-alternatives)
                              ((eq (getf fenv :denorm) :flush)
                               #'spv-scalar-any-nan-flush-alternatives)
                              ((getf fenv :fma) #'spv-scalar-any-nan-fused-alternatives)
                              (t #'spv-scalar-any-nan-alternatives))
          :emitter #'spv-emit-step
          :memory '(:order :le :read le-mem :write le-store :address-width 32)
          :fenv fenv :policy policy))

  (defvar *spv-scalar-mem-tiles* nil)

  (defun spv-scalar-mem-tiles ()
    "the scalar integer tiles, the window's, and the texture tiles"
    (or *spv-scalar-mem-tiles*
        (setq *spv-scalar-mem-tiles* (append (spv-scalar-int-tiles) (spv-window-tiles) (spv-image-tiles)))))

  (define-isel-host :spv-scalar
    :tiles spv-scalar-mem-tiles :leaf-p gpu-scalar-leaf-p :cost spv-scalar-tile-cost
    :operand gpu-operand-value :bind-target spv-daz-bind-target :write-kind gpu-scalar-write-kind
    :alternatives gpu-scalar-alternatives :emitter spv-emit-step
    :memory (:order :le :read le-mem :write le-store :address-width 32))

  ;; the float hosts of the run-time translator (spvxl.lisp): each module
  ;; declares SignedZeroInfNanPreserve and its denormal mode (step 9's G9),
  ;; :preserve (DenormPreserve) or :flush (DenormFlushToZero); mle's
  ;; policy, or hle's. A fused host (-fma) also has OpFmaKHR ([SPVFMA]), for
  ;; a device that has shaderFmaFloat32: its modules declare FMAKHR
  (defvar *spv-float-hosts*
    (loop for (name denorm policy fma)
            in '((:spv-float :preserve :exact nil) (:spv-float-flush :flush :exact nil)
                 (:spv-float-any :preserve :any-nan nil) (:spv-float-flush-any :flush :any-nan nil)
                 (:spv-float-fma :preserve :exact t) (:spv-float-flush-fma :flush :exact t)
                 (:spv-float-any-fma :preserve :any-nan t) (:spv-float-flush-any-fma :flush :any-nan t))
          collect (cons name (spv-scalar-host (append (list :denorm denorm :nan :preserve) (and fma '(:fma t)))
                                              policy))))

  (dolist (h *spv-float-hosts*)
    (setq *isel-hosts* (cons h (remove (car h) *isel-hosts* :key #'car)))))

;;; ---- SPIR-V's integer operations matched on a scalar host, each plan proved (opmatch.lisp's OP-MATCH-ON)
;;;
;;; grvop.lisp uses SPV-OP-LAMBDA; spvcuda.lisp has a copy of its own still (a gap,
;;; src/isa/i915/README.md).

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(spv-match-int-on spv-op-lambda))

  (defun spv-op-lambda (op rkind okinds)
    "the SPIR-V operation OP at RKIND, OKINDS as a lambda in core's vocabulary: a float one's in the IEEE
     environment grv's back ends declare (SPV-FLOAT-BODY), as a guest's (grvop.lisp)"
    (let ((ops (mapcar (lambda (k) (spv-lane-type k 1)) okinds)))
      (if (or (eq rkind :f32) (member :f32 okinds))
          (multiple-value-bind (params body)
              (spv-float-body op (spv-lane-type rkind 1) ops '(:denorm :preserve :nan :preserve) 1)
            (and params `(lambda ,params ,body)))
          (isa.spirv:spv-sem-lambda op (spv-lane-type rkind 1) :ops ops))))

  (defun spv-match-int-on (op rkind okinds host)
    "SPIR-V integer or bool operation OP on HOST (a scalar host table: :tiles, :cost) -> (values cost plan
     :proved), or (values nil nil :unmatched)"
    (op-match-on (spv-op-lambda op rkind okinds) rkind okinds host)))
