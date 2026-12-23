;;;; grv.lisp - the run-time RVSDG of a shader or a region: declared node kinds, an arena of SoA nodes, hash-consing, folding, dead nodes, uniformity.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The graph a back end's code is made from (docs/meta.md, "Run time: an RVSDG per region"): nodes are
;;;; operations, edges values, side effects ordered by state values [RVSDG20]. It is shared: the GPU back
;;;; ends (i915's EU first, then Mali, Adreno, CUDA, DXIL, DXBC) and later the CPU's P3 build it, each
;;;; from its own node set. Nothing here is a back end's.
;;;;
;;;; Build time pays, run time does not. What can be decided when the kit is built is:
;;;;   - the node kinds: DEFGRV-KIND declares each (its operands, its result's type, its meaning in core's
;;;;     vocabulary, how uniformity passes through it, its node set: :base or a back end's); the set of a
;;;;     build is closed, each kind a number;
;;;;   - from the declarations, the per-kind dispatch, generated as flat tables and switches: the fold of a
;;;;     kind on constants (GRV-FOLD, a CASE over the kinds whose body is each kind's meaning), the
;;;;     uniformity rule (*GRV-UNIFORM-RULE*, a byte a kind), whether a kind has effects
;;;;     (*GRV-KIND-EFFECT*);
;;;;   - to come: the rewrite and fusion rules (proved by SAT, as the isel pairs' plans), the cost tables,
;;;;     the scheduling and register heuristics' tables.
;;;; At run time only linear passes that look these up:
;;;;   - construction (GRV-NODE): a node is (kind, type, immediate, up to three operands); an equal node
;;;;     already made is returned instead (hash-consing in an open-addressed table: CSE), and a node of a
;;;;     foldable kind on constants becomes the constant (folding);
;;;;   - GRV-DEAD: the nodes no root reaches are dead (one backward sweep: operands are made before their
;;;;     users, so node order is a topological order);
;;;;   - GRV-UNIFORM: a node's value is the same in every lane (one forward sweep of the kinds' rules):
;;;;     :always (a constant, a parameter word, the work group's id), :never (the invocation's id), or
;;;;     :operands (uniform when its operands are).
;;;;
;;;; The data: nodes in arrays of one field each (kind, type, flags, immediate, first operand, operand
;;;; count, region), node ids integers, operands in one array, all in an arena GRV-RESET empties: no
;;;; allocation per node. A capacity reached sets *GRV-FULL* and the graph is of no use (the caller falls
;;;; back), as egcore.lisp does.
;;;;
;;;; Types: +GRV-U32+ (a 32-bit lane), +GRV-BOOL+ (a lane's bit), +GRV-STATE+ (a memory's state: a load
;;;; takes one, a store takes one and gives the next). A load's or store's immediate is its binding.
;;;; A store comes after the loads that read the state it replaces: its state is a JOIN of that state and
;;;; those loads (GRV-JOIN), so nothing that orders by the graph puts the store first. The loads of one
;;;; state stay unordered among themselves (and equal ones one node). A join's loads are weak operands:
;;;; a load nothing else reads is dead, though the join is live.
;;;;
;;;; Regions [RVSDG20]: γ (a decision between two arms) and θ (a loop whose test is at its end), each a
;;;; node that owns its regions; a region's nodes are made between its opening and its closing, before
;;;; the node that owns it, and read the values of the regions around it directly. Equal nodes are found
;;;; in the regions around the current one; the kinds of no operands (constants, parameters, ids, the
;;;; first states) are made in region 0. A γ on a predicate that is not uniform has outputs that are not;
;;;; a θ's values are uniform when their initial and next values and its predicate are (a fixed point,
;;;; flags only falling). An effect in a region keeps the γ or θ around it.
;;;;
;;;; The rules (DEFGRV-RULE): a kind whose operands match constants is one of its operands, a constant, or,
;;;; for a γ, one of its arms. Declared here, each proved by SAT when the kit is built (grvrules.lisp's
;;;; GRV-PROVE-RULES; a γ's from its meaning: 1 the then arm), and written as one CASE: GRV-NODE looks a
;;;; node up in it after folding, GRV-GAMMA its predicate. A γ on a constant is no decision: the taken
;;;; arm's nodes join the region around it, GRV-OUT gives that arm's results, the other arm is dropped
;;;; (its effects are not kept).
;;;;
;;;; Floats (f32) are 32-bit lanes: an f32 value is a +GRV-U32+ of its bits, and each float kind's meaning
;;;; is core's (float.lisp's IEEE primitives, shade.lisp's transcendental helpers and packing), so GRV-FOLD
;;;; is exact and a back end can be checked node by node against it. Their plans are each host's float
;;;; forms; until a host has them, a float kind is not searched for (:float t) and its back end refuses.
;;;; The graphics stages' kinds (inputs, outputs, constant banks, kill, sample, ddx/ddy) are shared too:
;;;; their meanings are shade.lisp's (the inputs' and outputs' slots, SHADE-SAMPLE, SHADE-DERIVATIVE).
;;;;
;;;; 64-bit values (+GRV-U64+): 64-bit integers (add64, sub64, mul64, shifts, compares, sext64/zext64/trunc64/hi64/pack64)
;;;; and IEEE binary64 floats (fadd64, fsub64, fmul64, fmad64, ffma64, fdiv64, fsqrt64, fmin64/fmax64, ffloor64/ftrunc64/fround64,
;;;; compares, and conversions with f32, i32/u32 and i64/u64). Each folds through GRV-FOLD64 and its rules are
;;;; proved by SAT in GRV-PROVE-RULES. Back ends without 64-bit plans refuse them cleanly.

(in-package :core)

;;; ---- build time: the node kinds

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *grv-kinds* nil "((name :params ... :type ... :uniform ... :effect ... :set ... :body ...) ...), the last first")
  (defvar *grv-kinds-by-name* (make-hash-table :test 'equal) "name -> *GRV-KINDS* entry")
  (defvar *grv-kind-numbers* (make-hash-table :test 'equal) "name -> 1-based kind number")

  (defun grv-kind-list () (reverse *grv-kinds*))

  (defun grv-register-kind (entry)
    (let ((name (first entry))
          (old (gethash (first entry) *grv-kinds-by-name*)))
      (setq *grv-kinds* (cons entry (if old (remove name *grv-kinds* :key #'first :test #'string=) *grv-kinds*)))
      (setf (gethash name *grv-kinds-by-name*) entry)
      (if old
          (progn
            (clrhash *grv-kind-numbers*)
            (loop for k in (grv-kind-list) for i from 1 do (setf (gethash (first k) *grv-kind-numbers*) i)))
          (setf (gethash name *grv-kind-numbers*) (hash-table-count *grv-kinds-by-name*)))
      name))

  (defun grv-kind-number (name)
    "the number of kind NAME (from 1, in declaration order)"
    (or (gethash name *grv-kind-numbers*)
        (error "no grv node kind ~A (grv.lisp's DEFGRV-KIND)" name))))

(defmacro defgrv-kind (name params type &rest rest)
  "a node kind: NAME, its operands PARAMS (the immediate is IMM when it reads it), its result's TYPE (:u32
   :bool :state; :tuple for a node read through OUT nodes, :any for one whose builder gives the type),
   then :uniform (:operands :always :never, or :region: GRV-UNIFORM's rule for the regions' nodes),
   :effect t (a store), :set (:base, :lift, or a back end), :fold nil (not folded), :hoist t (no operands: made
   in region 0 wherever it is asked for), :cse nil (never found made: a region's node), :weak t (only
   operand 0 keeps its value live: the others only order), :float t (an f32 kind: no plan searched until
   the hosts have float forms), :approx-ok t (a non-primitive IEEE function: under the unsafe float model
   the host's fastest form, exact or not), :contract K (under the unsafe float model a plan of kind K
   serves too: fmad and ffma), and its meaning in core's vocabulary (the last form) on 32-bit lanes;
   :okinds the operands' kinds (all :u32 when absent)"
  (let ((uniform (getf (butlast rest) :uniform :operands)) (effect (getf (butlast rest) :effect))
        (set (getf (butlast rest) :set :base)) (fold (getf (butlast rest) :fold t))
        (hoist (getf (butlast rest) :hoist)) (cse (getf (butlast rest) :cse t)) (weak (getf (butlast rest) :weak))
        (float (getf (butlast rest) :float)) (approx-ok (getf (butlast rest) :approx-ok))
        (contract (getf (butlast rest) :contract))
        (okinds (getf (butlast rest) :okinds (mapcar (constantly :u32) params))) (body (car (last rest))))
    `(eval-when (:compile-toplevel :load-toplevel :execute)
       (grv-register-kind '(,name :params ,params :type ,type :uniform ,uniform :effect ,effect :set ,set
                                  :fold ,fold :hoist ,hoist :cse ,cse :weak ,weak :float ,float :approx-ok ,approx-ok
                                  :contract ,contract :okinds ,okinds :body ,body)))))

(defconstant +grv-u32+ 1)
(defconstant +grv-bool+ 2)
(defconstant +grv-state+ 3)
(defconstant +grv-tuple+ 4)
(defconstant +grv-u64+ 5)

;;; the base set: what every back end's graph is built of
(defgrv-kind "const" () :u32 :uniform :always :fold nil :hoist t imm)
(defgrv-kind "param" () :u32 :uniform :always :fold nil :hoist t 0)          ; word IMM of the dispatch's parameters
(defgrv-kind "group-id" () :u32 :uniform :always :fold nil :hoist t 0)       ; component IMM of the work group's id
(defgrv-kind "local-id" () :u32 :uniform :never :fold nil :hoist t 0)        ; component IMM of the invocation's id in it
(defgrv-kind "add" (a b) :u32 (wrap 32 (+ a b)))
(defgrv-kind "sub" (a b) :u32 (wrap 32 (- a b)))
(defgrv-kind "mul" (a b) :u32 (wrap 32 (* a b)))
(defgrv-kind "and" (a b) :u32 (logand a b))
(defgrv-kind "or" (a b) :u32 (logior a b))
(defgrv-kind "xor" (a b) :u32 (logxor a b))
(defgrv-kind "not" (a) :u32 (wrap 32 (lognot a)))
(defgrv-kind "shl" (a b) :u32 (if (>= b 32) (undefined-behavior) (wrap 32 (ash a b))))
(defgrv-kind "shr" (a b) :u32 (if (>= b 32) (undefined-behavior) (ash a (- b))))
(defgrv-kind "asr" (a b) :u32 (if (>= b 32) (undefined-behavior) (wrap 32 (ash (sext 32 a) (- b)))))
(defgrv-kind "udiv" (a b) :u32 (if (= b 0) (undefined-behavior) (floor a b)))
(defgrv-kind "urem" (a b) :u32 (if (= b 0) (undefined-behavior) (mod a b)))
(defgrv-kind "sdiv" (a b) :u32 (if (or (= b 0) (and (= a #x80000000) (= b #xFFFFFFFF))) (undefined-behavior)
                                   (wrap 32 (truncate (sext 32 a) (sext 32 b)))))
(defgrv-kind "srem" (a b) :u32 (if (or (= b 0) (and (= a #x80000000) (= b #xFFFFFFFF))) (undefined-behavior)
                                   (wrap 32 (rem (sext 32 a) (sext 32 b)))))
(defgrv-kind "eq" (a b) :bool (b2i (= a b)))
(defgrv-kind "ne" (a b) :bool (b2i (/= a b)))
(defgrv-kind "ult" (a b) :bool (b2i (< a b)))
(defgrv-kind "ule" (a b) :bool (b2i (<= a b)))
(defgrv-kind "slt" (a b) :bool (b2i (< (sext 32 a) (sext 32 b))))
(defgrv-kind "sle" (a b) :bool (b2i (<= (sext 32 a) (sext 32 b))))
(defgrv-kind "popcnt" (a) :u32 (logcount a))                     ; the bits set
(defgrv-kind "clz" (a) :u32 (- 32 (integer-length a)))           ; the zeros above the highest bit set (32 of 0)
(defgrv-kind "select" (c a b) :u32 :okinds (:bool :u32 :u32) (if (= c 1) a b))
;; a predicate's logic (bools: a flag's bit)
(defgrv-kind "band" (a b) :bool :okinds (:bool :bool) (logand a b))
(defgrv-kind "bor" (a b) :bool :okinds (:bool :bool) (logior a b))
(defgrv-kind "bxor" (a b) :bool :okinds (:bool :bool) (logxor a b))
(defgrv-kind "bnot" (a) :bool :okinds (:bool) (logxor a 1))
(defgrv-kind "load" (s a) :u32 :fold nil 0)                         ; the dword at A of binding IMM
(defgrv-kind "store" (s a v) :state :effect t :fold nil 0)          ; V to A of binding IMM: the next state
(defgrv-kind "state0" () :state :uniform :always :fold nil :hoist t 0)        ; binding IMM's state at the start
;; operand 0 a state, the others loads that read it: the same state, after them (weak: GRV-DEAD)
(defgrv-kind "join" () :state :fold nil :cse nil :weak t 0)
;; an image of binding IMM (a surface: on i915 a binding table entry, typed messages): texel (U, V)
(defgrv-kind "image-load" (s u v) :u32 :fold nil 0)
(defgrv-kind "image-store" () :state :effect t :fold nil :cse nil 0)     ; operands s u v value: the next state
;; the regions [RVSDG20]: a node of a region's kind owns its regions (GRV-REGION-OPEN ... -CLOSE)
(defgrv-kind "gamma" () :tuple :uniform :region :fold nil :cse nil 0)    ; operand the predicate; IMM then | else << 16
(defgrv-kind "theta" () :tuple :uniform :region :fold nil :cse nil 0)    ; operands the initial values; IMM the body
(defgrv-kind "out" (x) :any :uniform :region :fold nil 0)                ; output IMM of the tuple X
(defgrv-kind "arg" () :any :uniform :region :fold nil 0)                 ; a θ body's value IMM & #xFFFF (this turn's)
;; what takes every state: the work group's barrier (out k: state k), an atomic (out 0: the old value,
;; out k + 1: state k); operands the states of bindings 0 .. n - 1, then the atomic's address and value
(defgrv-kind "barrier" () :tuple :effect t :fold nil :cse nil 0)
(defgrv-kind "atomic-add" () :tuple :uniform :never :effect t :fold nil :cse nil 0) ; IMM the binding
(defgrv-kind "atomic-and" () :tuple :uniform :never :effect t :fold nil :cse nil 0) ; IMM the binding
(defgrv-kind "atomic-or" () :tuple :uniform :never :effect t :fold nil :cse nil 0)  ; IMM the binding

;;; f32 lanes: core's meanings, round to nearest even where the primitive rounds
(defgrv-kind "fadd" (a b) :u32 :float t (fadd :f32 :rne a b))
(defgrv-kind "fsub" (a b) :u32 :float t (fsub :f32 :rne a b))
(defgrv-kind "fmul" (a b) :u32 :float t (fmul :f32 :rne a b))
(defgrv-kind "fmad" (a b c) :u32 :float t :contract "ffma" (fadd :f32 :rne (fmul :f32 :rne a b) c))   ; A * B + C, two roundings
(defgrv-kind "ffma" (a b c) :u32 :float t :contract "fmad" (ffma :f32 :rne a b c))                    ; one rounding
(defgrv-kind "fdiv" (a b) :u32 :float t :approx-ok t (fdiv :f32 :rne a b))
(defgrv-kind "fsqrt" (a) :u32 :float t :approx-ok t (fsqrt :f32 :rne a))
;; minNum and maxNum (IEEE 754-2008): a quiet NaN gives the other operand, as GPUs' min and max
(defgrv-kind "fmin" (a b) :u32 :float t (fminnum :f32 a b))
(defgrv-kind "fmax" (a b) :u32 :float t (fmaxnum :f32 a b))
;; C's a > b ? a : b (the RSX's MIN and MAX, CL's MIN and MAX on floats): shade.lisp's FMIN2 and FMAX2, written
;; out. Not minNum: a NaN in either operand gives A, and of -0 and +0 the first
(defgrv-kind "fmin2" (a b) :u32 :float t (if (= (flt :f32 b a) 1) b a))
(defgrv-kind "fmax2" (a b) :u32 :float t (if (= (flt :f32 a b) 1) b a))
(defgrv-kind "frcp" (a) :u32 :float t :approx-ok t (fdiv :f32 :rne #x3F800000 a))                 ; 1 / A, correctly rounded
(defgrv-kind "frsq" (a) :u32 :float t :approx-ok t (fdiv :f32 :rne #x3F800000 (fsqrt :f32 :rne a))) ; 1 / sqrt(A), two roundings
;; shade.lisp's helpers: the host's function, exact at IEEE 754-2019 9.2's special values
(defgrv-kind "fex2" (a) :u32 :float t :approx-ok t (fexp2 :f32 a))
(defgrv-kind "flg2" (a) :u32 :float t :approx-ok t (flog2 :f32 a))
(defgrv-kind "fsin" (a) :u32 :float t :approx-ok t (fsin :f32 a))
(defgrv-kind "fcos" (a) :u32 :float t :approx-ok t (fcos :f32 a))
(defgrv-kind "ffloor" (a) :u32 :float t (fround-int :f32 :rdn a))
(defgrv-kind "ftrunc" (a) :u32 :float t (fround-int :f32 :rtz a))
(defgrv-kind "ffract" (a) :u32 :float t (fsub :f32 :rne a (fround-int :f32 :rdn a)))   ; A - floor(A)
;; to the nearest whole number, ties to even (roundEven): F2I of it is a rounding to the nearest integer
(defgrv-kind "fround" (a) :u32 :float t (fround-int :f32 :rne a))
;; A^B by the host's function (shade.lisp's FPOW: the RSX's LIT and LIF, sRGB's curves)
(defgrv-kind "fpow" (a b) :u32 :float t :approx-ok t (fpow :f32 a b))
;; the ordered comparisons: false where either is a NaN
(defgrv-kind "flt" (a b) :bool :float t (flt :f32 a b))
(defgrv-kind "fle" (a b) :bool :float t (fle :f32 a b))
(defgrv-kind "feq" (a b) :bool :float t (feq :f32 a b))
(defgrv-kind "fne" (a b) :bool :float t (if (or (= (funord :f32 a b) 1) (= (feq :f32 a b) 1)) 0 1))
;; conversions: to an integer toward zero, saturated, a NaN 0; from one to nearest even
(defgrv-kind "f2i" (a) :u32 :float t (wrap 32 (fcvt-to-int :f32 :rtz a -2147483648 2147483647)))
(defgrv-kind "f2u" (a) :u32 :float t (fcvt-to-int :f32 :rtz a 0 4294967295))
(defgrv-kind "i2f" (a) :u32 :float t (int-to-f :f32 :rne (sext 32 a)))
(defgrv-kind "u2f" (a) :u32 :float t (int-to-f :f32 :rne a))
;; binary16: A's f16 bits (low 16), the f32 of A's low 16 bits, and A through f16 (the RSX's H registers);
;; packHalf2x16 and its unpacking are these and integer shifts (shade.lisp's SHADE-PACK-HALF)
(defgrv-kind "f2h" (a) :u32 :float t :approx-ok t (fcvt :f16 :f32 :rne a))
(defgrv-kind "h2f" (a) :u32 :float t (fcvt :f32 :f16 :rne (logand a #xFFFF)))
(defgrv-kind "fquant16" (a) :u32 :float t (fcvt :f32 :f16 :rne (fcvt :f16 :f32 :rne a)))
;; one channel of packUnorm4x8 and unpackUnorm4x8 (shade.lisp's): round(clamp(A, 0, 1) * 255), A's low
;; byte / 255
(defgrv-kind "fpack-unorm8" (a) :u32 :float t (core::f32-round-even (fmul :f32 :rne (core::fsat a) (fconst :f32 255.0))))
(defgrv-kind "funpack-unorm8" (a) :u32 :float t (core::shade-unorm (logand a 255) 255.0))

;;; 64-bit integer lanes (+GRV-U64+): native 64-bit kinds, and conversions with 32-bit lanes
(defgrv-kind "sext64" (a) :u64 :okinds (:u32) (wrap 64 (sext 32 a)))
(defgrv-kind "zext64" (a) :u64 :okinds (:u32) a)
(defgrv-kind "trunc64" (a) :u32 :okinds (:u64) (wrap 32 a))
(defgrv-kind "hi64" (a) :u32 :okinds (:u64) (wrap 32 (ash a -32)))
(defgrv-kind "pack64" (lo hi) :u64 :okinds (:u32 :u32) (logior lo (ash hi 32)))
(defgrv-kind "add64" (a b) :u64 :okinds (:u64 :u64) (wrap 64 (+ a b)))
(defgrv-kind "sub64" (a b) :u64 :okinds (:u64 :u64) (wrap 64 (- a b)))
(defgrv-kind "mul64" (a b) :u64 :okinds (:u64 :u64) (wrap 64 (* a b)))
(defgrv-kind "and64" (a b) :u64 :okinds (:u64 :u64) (logand a b))
(defgrv-kind "or64" (a b) :u64 :okinds (:u64 :u64) (logior a b))
(defgrv-kind "xor64" (a b) :u64 :okinds (:u64 :u64) (logxor a b))
(defgrv-kind "not64" (a) :u64 :okinds (:u64) (wrap 64 (lognot a)))
(defgrv-kind "shl64" (a b) :u64 :okinds (:u64 :u32) (if (>= b 64) (undefined-behavior) (wrap 64 (ash a b))))
(defgrv-kind "shr64" (a b) :u64 :okinds (:u64 :u32) (if (>= b 64) (undefined-behavior) (ash a (- b))))
(defgrv-kind "asr64" (a b) :u64 :okinds (:u64 :u32) (if (>= b 64) (undefined-behavior) (wrap 64 (ash (sext 64 a) (- b)))))
(defgrv-kind "udiv64" (a b) :u64 :okinds (:u64 :u64) (if (= b 0) (undefined-behavior) (floor a b)))
(defgrv-kind "urem64" (a b) :u64 :okinds (:u64 :u64) (if (= b 0) (undefined-behavior) (mod a b)))
(defgrv-kind "sdiv64" (a b) :u64 :okinds (:u64 :u64)
  (if (or (= b 0) (and (= a #x8000000000000000) (= b #xFFFFFFFFFFFFFFFF))) (undefined-behavior)
      (wrap 64 (truncate (sext 64 a) (sext 64 b)))))
(defgrv-kind "srem64" (a b) :u64 :okinds (:u64 :u64)
  (if (or (= b 0) (and (= a #x8000000000000000) (= b #xFFFFFFFFFFFFFFFF))) (undefined-behavior)
      (wrap 64 (rem (sext 64 a) (sext 64 b)))))
(defgrv-kind "eq64" (a b) :bool :okinds (:u64 :u64) (b2i (= a b)))
(defgrv-kind "ne64" (a b) :bool :okinds (:u64 :u64) (b2i (/= a b)))
(defgrv-kind "ult64" (a b) :bool :okinds (:u64 :u64) (b2i (< a b)))
(defgrv-kind "ule64" (a b) :bool :okinds (:u64 :u64) (b2i (<= a b)))
(defgrv-kind "slt64" (a b) :bool :okinds (:u64 :u64) (b2i (< (sext 64 a) (sext 64 b))))
(defgrv-kind "sle64" (a b) :bool :okinds (:u64 :u64) (b2i (<= (sext 64 a) (sext 64 b))))
(defgrv-kind "select64" (c a b) :u64 :okinds (:bool :u64 :u64) (if (= c 1) a b))

;;; f64 lanes (+GRV-U64+ of their binary64 bits): core's IEEE 754 meanings, round to nearest even
(defgrv-kind "fadd64" (a b) :u64 :float t :okinds (:u64 :u64) (fadd :f64 :rne a b))
(defgrv-kind "fsub64" (a b) :u64 :float t :okinds (:u64 :u64) (fsub :f64 :rne a b))
(defgrv-kind "fmul64" (a b) :u64 :float t :okinds (:u64 :u64) (fmul :f64 :rne a b))
(defgrv-kind "fmad64" (a b c) :u64 :float t :contract "ffma64" :okinds (:u64 :u64 :u64)
  (fadd :f64 :rne (fmul :f64 :rne a b) c))
(defgrv-kind "ffma64" (a b c) :u64 :float t :contract "fmad64" :okinds (:u64 :u64 :u64) (ffma :f64 :rne a b c))
(defgrv-kind "fdiv64" (a b) :u64 :float t :approx-ok t :okinds (:u64 :u64) (fdiv :f64 :rne a b))
(defgrv-kind "fsqrt64" (a) :u64 :float t :approx-ok t :okinds (:u64) (fsqrt :f64 :rne a))
(defgrv-kind "fmin64" (a b) :u64 :float t :okinds (:u64 :u64) (fminnum :f64 a b))
(defgrv-kind "fmax64" (a b) :u64 :float t :okinds (:u64 :u64) (fmaxnum :f64 a b))
(defgrv-kind "ffloor64" (a) :u64 :float t :okinds (:u64) (fround-int :f64 :rdn a))
(defgrv-kind "ftrunc64" (a) :u64 :float t :okinds (:u64) (fround-int :f64 :rtz a))
(defgrv-kind "fround64" (a) :u64 :float t :okinds (:u64) (fround-int :f64 :rne a))
(defgrv-kind "flt64" (a b) :bool :float t :okinds (:u64 :u64) (flt :f64 a b))
(defgrv-kind "fle64" (a b) :bool :float t :okinds (:u64 :u64) (fle :f64 a b))
(defgrv-kind "feq64" (a b) :bool :float t :okinds (:u64 :u64) (feq :f64 a b))
(defgrv-kind "fne64" (a b) :bool :float t :okinds (:u64 :u64)
  (if (or (= (funord :f64 a b) 1) (= (feq :f64 a b) 1)) 0 1))
;; conversions between f64, f32, i64/u64 and i32/u32
(defgrv-kind "f2d" (a) :u64 :float t :okinds (:u32) (fcvt :f64 :f32 :rne a))
(defgrv-kind "d2f" (a) :u32 :float t :okinds (:u64) (fcvt :f32 :f64 :rne a))
(defgrv-kind "i2d" (a) :u64 :float t :okinds (:u32) (int-to-f :f64 :rne (sext 32 a)))
(defgrv-kind "u2d" (a) :u64 :float t :okinds (:u32) (int-to-f :f64 :rne a))
(defgrv-kind "d2i" (a) :u32 :float t :okinds (:u64) (wrap 32 (fcvt-to-int :f64 :rtz a -2147483648 2147483647)))
(defgrv-kind "d2u" (a) :u32 :float t :okinds (:u64) (fcvt-to-int :f64 :rtz a 0 4294967295))
(defgrv-kind "i64-to-d" (a) :u64 :float t :okinds (:u64) (int-to-f :f64 :rne (sext 64 a)))
(defgrv-kind "u64-to-d" (a) :u64 :float t :okinds (:u64) (int-to-f :f64 :rne a))
(defgrv-kind "d2i64" (a) :u64 :float t :okinds (:u64)
  (wrap 64 (fcvt-to-int :f64 :rtz a -9223372036854775808 9223372036854775807)))
(defgrv-kind "d2u64" (a) :u64 :float t :okinds (:u64) (fcvt-to-int :f64 :rtz a 0 18446744073709551615))
(defgrv-kind "i64-to-f" (a) :u32 :float t :okinds (:u64) (int-to-f :f32 :rne (sext 64 a)))
(defgrv-kind "u64-to-f" (a) :u32 :float t :okinds (:u64) (int-to-f :f32 :rne a))
(defgrv-kind "f2i64" (a) :u64 :float t :okinds (:u32)
  (wrap 64 (fcvt-to-int :f32 :rtz a -9223372036854775808 9223372036854775807)))
(defgrv-kind "f2u64" (a) :u64 :float t :okinds (:u32) (fcvt-to-int :f32 :rtz a 0 18446744073709551615))

;;; the graphics stages (shade.lisp's vocabulary); no back end lowers them yet
;; component IMM & 3 of the stage's input slot IMM >> 2 (each lane its own)
(defgrv-kind "input" () :u32 :uniform :never :fold nil :hoist t 0)
;; V to component IMM & 3 of the output slot IMM >> 2, after the state S (the outputs' binding): the next
(defgrv-kind "output" (s v) :state :effect t :fold nil 0)
;; dword I of constant bank IMM: a dynamic index (the vertex program's a0-relative c[]), uniform when I is
(defgrv-kind "cbank" (i) :u32 :fold nil 0)
;; the invocation ends where P holds (its outputs not written), after the state S: the next state
(defgrv-kind "kill" (s p) :state :effect t :fold nil :okinds (:state :bool) 0)
;; SHADE-SAMPLE: texture unit IMM & 255, dimensionality (IMM >> 8) & 15 (shade-dim), LOD kind (IMM >> 12)
;; & 15 (shade-lod), flags IMM >> 16 (+shade-sample-...+); operands s t r q, then the bias or level (bias,
;; explicit) or dx's s t r and dy's s t r (gradient), none (implicit): out k component k of the texel
(defgrv-kind "sample" () :tuple :uniform :never :fold nil :cse nil 0)
;; SHADE-DERIVATIVE along x and y: the 2x2 quad's difference (its helper lanes run to give it)
(defgrv-kind "ddx" (a) :u32 :uniform :never :fold nil 0)
(defgrv-kind "ddy" (a) :u32 :uniform :never :fold nil 0)

;;; operations GPUs have as one instruction, the set :lift: the guest IRs' lift reads them (grvop.lisp), the covers
;;; of the base set do not (declared last: the kinds before keep their numbers)
(defgrv-kind "brev" (a) :u32 :set :lift (bitrev 32 a))           ; the bits reversed
;; the N bits of A at O, N and O mod 32, the field cut at bit 31; zero-extended, or sign-extended from its top
;; bit (an empty field 0): Direct3D's ubfe and ibfe
(defgrv-kind "ubfe" (a o n) :u32 :set :lift (logand (ash a (- (logand o 31))) (wrap 32 (- (ash 1 (logand n 31)) 1))))
(defgrv-kind "ibfe" (a o n) :u32 :set :lift
  (if (= (logand n 31) 0) 0 (wrap 32 (ash (sext 32 (wrap 32 (ash a (- 32 (logand o 31) (min (logand n 31) (- 32 (logand o 31)))))))
                                          (- (min (logand n 31) (- 32 (logand o 31))) 32)))))
(defgrv-kind "fceil" (a) :u32 :float t :set :lift (fround-int :f32 :rup a))

;;; workgroup-shared memory, per-invocation local memory, and 4-component typed storage images (declared last: earlier kind numbers stay fixed)
(defgrv-kind "lds-load" (s a) :u32 :fold nil 0)                                 ; dword at byte A of workgroup memory
(defgrv-kind "lds-store" (s a v) :state :effect t :fold nil 0)                  ; V to byte A of workgroup memory
(defgrv-kind "image-load4" (s u v) :tuple :uniform :never :fold nil :cse nil 0) ; IMM = slot | fmt<<8; out 0..3 = rgba
(defgrv-kind "image-store4" () :state :effect t :fold nil :cse nil 0)           ; operands s u v r g b a; IMM = slot | fmt<<8
;; subgroup / 2x2 quad lane operations and per-invocation local memory (declared last: earlier kind numbers stay fixed)
(defgrv-kind "lane-id" () :u32 :uniform :never :fold nil :hoist t 0)            ; lane index within the 32-lane warp (0..31)
(defgrv-kind "quad-swap" (a) :u32 :uniform :never :fold nil :cse nil 0)         ; IMM = direction (0 horiz ^1, 1 vert ^2, 2 diag ^3)
(defgrv-kind "quad-bcast" (a) :u32 :uniform :never :fold nil :cse nil 0)        ; IMM = quad lane index (0..3)
(defgrv-kind "local-load" (s a) :u32 :fold nil 0)                               ; dword at A, a word's place in the invocation's own 16 KiB
(defgrv-kind "local-store" (s a v) :state :effect t :fold nil 0)                ; V to that place A of the same

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun grv-kind-prop (name key) (getf (rest (gethash name *grv-kinds-by-name*)) key))
  (defun grv-kind-table (fn)
    "a byte a kind (index its number; 0 unused) from FN of its declaration"
    (let ((a (make-array 256 :element-type '(unsigned-byte 8) :initial-element 0)))
      (loop for k in (grv-kind-list) for i from 1 do (setf (aref a i) (funcall fn k)))
      a)))

(defmacro grv-kind (name) "the number of node kind NAME" (grv-kind-number name))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun grv-kind-wide-p (k)
    "true when kind K takes or produces a 64-bit value (:u64)"
    (or (eq (getf (rest k) :type) :u64) (and (member :u64 (getf (rest k) :okinds)) t)))
  (defun grv-kw-type (kw)
    (ecase kw (:any 0) (:u32 1) (:bool 2) (:state 3) (:tuple 4) (:u64 5)))
  (defun grv-type-number (name) (grv-kw-type (grv-kind-prop name :type))))

(defmacro grv-type-of (name) "the type of kind NAME's result" (grv-type-number name))

;;; ---- build time: the rules

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *grv-rules* nil "((kind pattern result model) ...), the last first")
  ;; *GRV-FLOAT-MODEL*: the build's float model, set by fmodel<model>.lisp (XSPE_ISEL_GRV's first file)
  (defun grv-rule-active-p (r)
    "true when rule R is the build's: a rule of no model always, one of :unsafe in the unsafe float model only"
    (or (null (fourth r)) (eq (fourth r) *grv-float-model*)))
  (defun grv-rule-list () (reverse *grv-rules*))
  (defun grv-active-rule-list () (remove-if-not #'grv-rule-active-p (grv-rule-list))))

(defmacro define-grv-tables (type initial &rest tables)
  "a variable (NAME COUNT) for each of TABLES, an array of COUNT elements of TYPE that are INITIAL"
  `(progn (declaim ,@(loop for (name count) in tables collect `(type (simple-array ,type (,count)) ,name)))
          ,@(loop for (name count) in tables collect `(defvar ,name (make-array ,count :element-type ',type :initial-element ,initial)))))

(defmacro defgrv-rule (kind pattern result &key model)
  "a node of KIND whose operands match PATTERN is RESULT. A pattern's operand: _ any value, an integer (a
   constant of it), a symbol (a leaf: the same symbol twice the same node) or (kind operand ...) (a node of
   that kind, its operands matched in turn). RESULT: k its operand k, (:const n) the constant n of the
   kind's type, (:arm k) a γ's arm k (0 then, 1 else), or (:node kind x ...) a node made of the leaves,
   (:const n) and (:node ...) in turn. MODEL :unsafe: only under the unsafe float model (*GRV-FLOAT-MODEL*:
   a rewrite that is no equality, not proved, as FP contraction); none: every build's, proved"
  `(eval-when (:compile-toplevel :load-toplevel :execute)
     (grv-kind-number ,kind)
     (setq *grv-rules* (cons '(,kind ,pattern ,result ,model)
                             (remove-if (lambda (r) (and (string= (first r) ,kind) (equal (second r) ',pattern)))
                                        *grv-rules*)))
     ,kind))

;; identities of one operand constant (proved: GRV-PROVE-RULES)
(defgrv-rule "add" (_ 0) 0)
(defgrv-rule "add" (0 _) 1)
(defgrv-rule "sub" (_ 0) 0)
(defgrv-rule "sub" (a a) (:const 0))
(defgrv-rule "mul" (_ 1) 0)
(defgrv-rule "mul" (1 _) 1)
(defgrv-rule "mul" (_ 0) (:const 0))
(defgrv-rule "mul" (0 _) (:const 0))
(defgrv-rule "and" (_ 0) (:const 0))
(defgrv-rule "and" (0 _) (:const 0))
(defgrv-rule "and" (_ #xFFFFFFFF) 0)
(defgrv-rule "and" (#xFFFFFFFF _) 1)
(defgrv-rule "and" (a a) a)
(defgrv-rule "or" (_ 0) 0)
(defgrv-rule "or" (0 _) 1)
(defgrv-rule "or" (_ #xFFFFFFFF) (:const #xFFFFFFFF))
(defgrv-rule "or" (#xFFFFFFFF _) (:const #xFFFFFFFF))
(defgrv-rule "or" (a a) a)
(defgrv-rule "xor" (_ 0) 0)
(defgrv-rule "xor" (0 _) 1)
(defgrv-rule "xor" (a a) (:const 0))
(defgrv-rule "xor" (a #xFFFFFFFF) (:node "not" a))
(defgrv-rule "xor" (#xFFFFFFFF a) (:node "not" a))
(defgrv-rule "not" (("not" a)) a)
(defgrv-rule "shl" (_ 0) 0)
(defgrv-rule "shr" (_ 0) 0)
(defgrv-rule "asr" (_ 0) 0)
(defgrv-rule "udiv" (_ 1) 0)
(defgrv-rule "eq" (a a) (:const 1))
(defgrv-rule "ne" (a a) (:const 0))
(defgrv-rule "ult" (a a) (:const 0))
(defgrv-rule "ule" (a a) (:const 1))
(defgrv-rule "slt" (a a) (:const 0))
(defgrv-rule "sle" (a a) (:const 1))
(defgrv-rule "select" (1 _ _) 1)
(defgrv-rule "select" (0 _ _) 2)
(defgrv-rule "select" (_ a a) a)
(defgrv-rule "select" (("bnot" c) a b) (:node "select" c b a))
(defgrv-rule "band" (_ 1) 0)
(defgrv-rule "band" (1 _) 1)
(defgrv-rule "band" (_ 0) (:const 0))
(defgrv-rule "band" (0 _) (:const 0))
(defgrv-rule "band" (a a) a)
(defgrv-rule "bor" (_ 0) 0)
(defgrv-rule "bor" (0 _) 1)
(defgrv-rule "bor" (_ 1) (:const 1))
(defgrv-rule "bor" (1 _) (:const 1))
(defgrv-rule "bor" (a a) a)
(defgrv-rule "bxor" (_ 0) 0)
(defgrv-rule "bxor" (0 _) 1)
(defgrv-rule "bxor" (a a) (:const 0))
(defgrv-rule "bxor" (a 1) (:node "bnot" a))
(defgrv-rule "bxor" (1 a) (:node "bnot" a))
(defgrv-rule "bnot" (("bnot" a)) a)
;; a decision on a constant: its arm
(defgrv-rule "gamma" (1) (:arm 0))
(defgrv-rule "gamma" (0) (:arm 1))
;; FP contraction, the unsafe float model's only (docs/float.md, "The float model"): a product feeding a
;; sum or a difference is one fmad, whose plan is fmad's or ffma's, the cheaper (grv.lisp's :contract;
;; grvrules.lisp). A difference's negated operand is its sign flipped (fneg: an xor of the sign bit)
(defgrv-rule "fadd" (("fmul" a b) c) (:node "fmad" a b c) :model :unsafe)
(defgrv-rule "fadd" (c ("fmul" a b)) (:node "fmad" a b c) :model :unsafe)
(defgrv-rule "fsub" (("fmul" a b) c) (:node "fmad" a b (:node "xor" c (:const #x80000000))) :model :unsafe)
(defgrv-rule "fsub" (c ("fmul" a b)) (:node "fmad" (:node "xor" a (:const #x80000000)) b c) :model :unsafe)
;; 64-bit integer identities (proved by SAT in GRV-PROVE-RULES)
(defgrv-rule "add64" (_ 0) 0)
(defgrv-rule "add64" (0 _) 1)
(defgrv-rule "sub64" (_ 0) 0)
(defgrv-rule "sub64" (a a) (:const 0))
(defgrv-rule "mul64" (_ 1) 0)
(defgrv-rule "mul64" (1 _) 1)
(defgrv-rule "mul64" (_ 0) (:const 0))
(defgrv-rule "mul64" (0 _) (:const 0))
(defgrv-rule "and64" (_ 0) (:const 0))
(defgrv-rule "and64" (0 _) (:const 0))
(defgrv-rule "and64" (_ #xFFFFFFFFFFFFFFFF) 0)
(defgrv-rule "and64" (#xFFFFFFFFFFFFFFFF _) 1)
(defgrv-rule "and64" (a a) a)
(defgrv-rule "or64" (_ 0) 0)
(defgrv-rule "or64" (0 _) 1)
(defgrv-rule "or64" (_ #xFFFFFFFFFFFFFFFF) (:const #xFFFFFFFFFFFFFFFF))
(defgrv-rule "or64" (#xFFFFFFFFFFFFFFFF _) (:const #xFFFFFFFFFFFFFFFF))
(defgrv-rule "or64" (a a) a)
(defgrv-rule "xor64" (_ 0) 0)
(defgrv-rule "xor64" (0 _) 1)
(defgrv-rule "xor64" (a a) (:const 0))
(defgrv-rule "shl64" (_ 0) 0)
(defgrv-rule "shr64" (_ 0) 0)
(defgrv-rule "asr64" (_ 0) 0)
(defgrv-rule "select64" (1 _ _) 1)
(defgrv-rule "select64" (0 _ _) 2)
(defgrv-rule "select64" (_ a a) a)
(defgrv-rule "select64" (("bnot" c) a b) (:node "select64" c b a))
(defgrv-rule "trunc64" (("sext64" a)) a)
(defgrv-rule "trunc64" (("zext64" a)) a)
(defgrv-rule "trunc64" (("pack64" lo hi)) lo)
(defgrv-rule "hi64" (("pack64" lo hi)) hi)
(defgrv-rule "hi64" (("zext64" a)) (:const 0))
;; f64 FP contraction under the unsafe float model
(defgrv-rule "fadd64" (("fmul64" a b) c) (:node "fmad64" a b c) :model :unsafe)
(defgrv-rule "fadd64" (c ("fmul64" a b)) (:node "fmad64" a b c) :model :unsafe)
(defgrv-rule "fsub64" (("fmul64" a b) c) (:node "fmad64" a b (:node "xor64" c (:const #x8000000000000000))) :model :unsafe)
(defgrv-rule "fsub64" (c ("fmul64" a b)) (:node "fmad64" (:node "xor64" a (:const #x8000000000000000)) b c) :model :unsafe)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun grv-wildcard-p (p)
    "true when P is a wildcard symbol named \"_\" in any package"
    (and (symbolp p) (string= (symbol-name p) "_")))

  (defun grv-rule-match (pattern ops)
    "the tests that the operand forms OPS match PATTERN, in an order that reads a node's operands only after
     its kind is tested -> (values tests ((leaf . form) ...))"
    (let ((tests nil) (leaves nil))
      (labels ((walk (p o)
                 (cond ((grv-wildcard-p p) nil)
                       ((integerp p) (push `(and (grv-const-p ,o) (= (aref *grv-imm* ,o) ,p)) tests))
                       ((symbolp p) (let ((e (assoc p leaves)))
                                      (if e (push `(= ,o ,(cdr e)) tests) (setq leaves (acons p o leaves)))))
                       (t (push `(= (aref *grv-kind* ,o) ,(grv-kind-number (first p))) tests)
                          (push `(= (aref *grv-nargs* ,o) ,(length (rest p))) tests)
                          (loop for q in (rest p) for j from 0 do (walk q `(grv-arg-of ,o ,j)))))))
        (loop for p in pattern for o in ops do (walk p o)))
      (values (nreverse tests) leaves)))

  (defun grv-rule-tests (pattern ops)
    "the tests that the operands OPS match PATTERN"
    (nth-value 0 (grv-rule-match pattern ops)))

  (defun grv-rule-build (res leaves type)
    "the form that makes result RES ((:node ...) or (:const n)) of the leaves' forms LEAVES, of TYPE"
    (cond ((symbolp res) (or (cdr (assoc res leaves)) (error "grv: a rule's result reads ~S, no leaf" res)))
          ((eq (car res) :const) `(grv-make (grv-kind "const") ,type ,(second res) 0 0 0 0))
          ((eq (car res) :node)
           (let* ((kind (second res)) (args (cddr res)) (okinds (grv-kind-prop kind :okinds))
                  (forms (loop for a in args for ok in okinds
                               collect (grv-rule-build a leaves (grv-kw-type ok)))))
             `(grv-node ,(grv-kind-number kind) ,(grv-type-number kind) 0 ,(or (first forms) 0)
                        ,(or (second forms) 0) ,(or (third forms) 0) ,(length forms))))
          (t (error "grv: a rule's result ~S" res)))))

(defmacro grv-rules-case (kind type a b c n)
  "the node a rule makes of KIND on A B C (N operands) + 1, or 0: no rule (the build's float model's)"
  (let ((ops (list a b c)))
    `(case ,kind
       ,@(loop for name in (remove-duplicates (mapcar #'first (grv-active-rule-list)) :test #'string= :from-end t)
               for rules = (remove-if-not (lambda (r) (and (string= (first r) name)
                                                           (not (and (consp (third r)) (eq (car (third r)) :arm)))))
                                          (grv-active-rule-list))
               when rules
                 collect `(,(grv-kind-number name)
                           (cond ,@(loop for r in rules
                                         collect (let ((pat (second r)) (res (third r)))
                                                   (multiple-value-bind (tests leaves) (grv-rule-match pat ops)
                                                     `((and (= ,n ,(length pat)) ,@tests)
                                                       ,(cond ((integerp res) `(+ ,(nth res ops) 1))
                                                              ((and (consp res) (eq (car res) :const))
                                                               `(+ (grv-make (grv-kind "const") ,type ,(second res) 0 0 0 0) 1))
                                                              (t `(+ ,(grv-rule-build res leaves type) 1)))))))
                                 (t 0))))
       (t 0))))

(defmacro grv-arm-case (kind p)
  "the arm (+ 1) a rule takes of a node of region kind KIND on the predicate P, or 0"
  `(case ,kind
     ,@(loop for name in (remove-duplicates (mapcar #'first (grv-active-rule-list)) :test #'string= :from-end t)
             for rules = (remove-if-not (lambda (r) (and (string= (first r) name) (consp (third r))
                                                         (eq (car (third r)) :arm)))
                                        (grv-active-rule-list))
             when rules
               collect `(,(grv-kind-number name)
                         (cond ,@(loop for r in rules
                                       collect `((and ,@(grv-rule-tests (second r) (list p))) ,(+ 1 (second (third r)))))
                               (t 0))))
     (t 0)))

;;; ---- the store

(defconstant +grv-nodes+ 65536)
(defconstant +grv-args+ 196608)
(defconstant +grv-table+ 131072 "the hash table's slots: a power of two, twice +GRV-NODES+")
(defconstant +grv-roots+ 4096)

(defconstant +grv-uniform+ 1 "a flag: the value is the same in every lane")
(defconstant +grv-live+ 2 "a flag: a root reaches it")

(declaim (type (simple-array (unsigned-byte 16) (65536)) *grv-kind* *grv-region*)
         (type (simple-array (unsigned-byte 8) (65536)) *grv-type* *grv-flags* *grv-nargs*)
         (type (simple-array (unsigned-byte 32) (65536)) *grv-arg0*)
         (type (simple-array (unsigned-byte 64) (65536)) *grv-imm*)
         (type (simple-array (unsigned-byte 32) (196608)) *grv-args*)
         (type (simple-array (unsigned-byte 32) (131072)) *grv-table*)
         (type (simple-array (unsigned-byte 32) (4096)) *grv-root*)
         (type (simple-array (unsigned-byte 8) (256)) *grv-uniform-rule* *grv-kind-effect* *grv-kind-folds*
               *grv-kind-hoist* *grv-kind-cse* *grv-kind-weak* *grv-kind-float* *grv-kind-wide*)
         (type (simple-array (unsigned-byte 16) (4096)) *grv-rg-parent* *grv-rg-nres*)
         (type (simple-array (unsigned-byte 32) (4096)) *grv-rg-owner* *grv-rg-first* *grv-rg-end* *grv-rg-res*
               *grv-rg-args*)
         (type (simple-array (unsigned-byte 32) (256)) *grv-stage*)
         (type u32 *grv-n* *grv-nargs-used* *grv-nroots* *grv-full* *grv-cse* *grv-folded* *grv-nregions* *grv-cur*))
(defvar *grv-kind* (make-array 65536 :element-type '(unsigned-byte 16) :initial-element 0))
(defvar *grv-region* (make-array 65536 :element-type '(unsigned-byte 16) :initial-element 0))
(defvar *grv-type* (make-array 65536 :element-type '(unsigned-byte 8) :initial-element 0))
(defvar *grv-flags* (make-array 65536 :element-type '(unsigned-byte 8) :initial-element 0))
(defvar *grv-nargs* (make-array 65536 :element-type '(unsigned-byte 8) :initial-element 0))
(defvar *grv-arg0* (make-array 65536 :element-type '(unsigned-byte 32) :initial-element 0))
(defvar *grv-imm* (make-array 65536 :element-type '(unsigned-byte 64) :initial-element 0))
(defvar *grv-args* (make-array 196608 :element-type '(unsigned-byte 32) :initial-element 0))
(defvar *grv-table* (make-array 131072 :element-type '(unsigned-byte 32) :initial-element 0)
  "node + 1 in each used slot, 0 free")
(defvar *grv-root* (make-array 4096 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *grv-n* 0 "the nodes made")
(defparameter *grv-nargs-used* 0)
(defparameter *grv-nroots* 0)
(defparameter *grv-full* 0 "1 once a capacity was reached")
(declaim (type u32 *grv-group-log2*))
(defparameter *grv-group-log2* 4
  "a work group's invocations, log2: the back end's (gen 9's SIMD16 thread, 4; the Adreno's dispatch, 6)")
(defparameter *grv-cse* 0 "nodes found already made")
(defparameter *grv-folded* 0 "nodes folded to a constant")
(defparameter *grv-ruled* 0 "nodes a rule made another (or a γ an arm)")

;; the regions: 0 the graph's own, then each γ arm and θ body in the order opened. A region's nodes are
;; the nodes made from its opening to its closing (FIRST .. END) whose region column is it: so node order
;; stays a topological order, a region's nodes before the node that owns it.
(defconstant +grv-regions+ 4096)
(defconstant +grv-none+ #xFFFFFFFF)
(defvar *grv-rg-parent* (make-array 4096 :element-type '(unsigned-byte 16) :initial-element 0))
(defvar *grv-rg-nres* (make-array 4096 :element-type '(unsigned-byte 16) :initial-element 0)
  "its results: a γ arm's outputs; a θ body's next values, then the predicate (1: once more)")
(defvar *grv-rg-owner* (make-array 4096 :element-type '(unsigned-byte 32) :initial-element 0)
  "the γ or θ node that owns it, +GRV-NONE+ until made")
(defvar *grv-rg-first* (make-array 4096 :element-type '(unsigned-byte 32) :initial-element 0))
(defvar *grv-rg-end* (make-array 4096 :element-type '(unsigned-byte 32) :initial-element 0))
(defvar *grv-rg-res* (make-array 4096 :element-type '(unsigned-byte 32) :initial-element 0)
  "where its results start in *GRV-ARGS*")
(defvar *grv-rg-args* (make-array 4096 :element-type '(unsigned-byte 32) :initial-element 0)
  "a θ body's: where its ARG nodes start in *GRV-ARGS* (+GRV-NONE+ in a slot not made)")
(defvar *grv-stage* (make-array 256 :element-type '(unsigned-byte 32) :initial-element 0)
  "the operands of a node of many (GRV-STAGE), or a region's results")
(defparameter *grv-nregions* 1)
(defparameter *grv-cur* 0 "the region nodes are made in")

;; the per-kind tables, written when the kit is built
(defparameter *grv-uniform-rule*
  (grv-kind-table (lambda (k) (ecase (getf (rest k) :uniform) (:operands 0) (:always 1) (:never 2) (:region 3))))
  "a kind's uniformity: 0 uniform when its operands are, 1 always, 2 never, 3 the regions' rules")
(defparameter *grv-kind-effect* (grv-kind-table (lambda (k) (if (getf (rest k) :effect) 1 0)))
  "1: the kind has an effect (its node is kept whatever reads it)")
(defparameter *grv-kind-folds* (grv-kind-table (lambda (k) (if (getf (rest k) :fold) 1 0)))
  "1: the kind's meaning folds on constants")
(defparameter *grv-kind-hoist* (grv-kind-table (lambda (k) (if (getf (rest k) :hoist) 1 0)))
  "1: the kind is made in region 0")
(defparameter *grv-kind-cse* (grv-kind-table (lambda (k) (if (getf (rest k) :cse) 1 0)))
  "1: an equal node of the kind is found made")
(defparameter *grv-kind-weak* (grv-kind-table (lambda (k) (if (getf (rest k) :weak) 1 0)))
  "1: only the kind's operand 0 is live through it; the others order (a join's loads)")
(defparameter *grv-kind-float* (grv-kind-table (lambda (k) (if (getf (rest k) :float) 1 0)))
  "1: the kind is a float operation")
(defparameter *grv-kind-wide* (grv-kind-table (lambda (k) (if (grv-kind-wide-p k) 1 0)))
  "1: the kind takes or produces a 64-bit value (+GRV-U64+)")
(defconstant +grv-expand-slots+ 32 "slot 0 is :default (empty); slots 1..30 are per-backend; slot 31 is scratch")
(declaim (type (simple-array (unsigned-byte 8) (256)) *grv-kind-expand-default* *grv-kind-expand*)
         (type (simple-array (unsigned-byte 8) (8192)) *grv-kind-expand-bank*)
         (type u32 *grv-expand-slot* *grv-fold-ok*))
(defvar *grv-kind-expand-default* (make-array 256 :element-type '(unsigned-byte 8) :initial-element 0)
  "default (empty) 256-entry expand table used when no back-end table is bound")
(defvar *grv-kind-expand* *grv-kind-expand-default*
  "active 256-entry expand table for GRV-NODE (bound per back end in Lisp, never mutated globally)")
(defvar *grv-kind-expand-bank* (make-array (* +grv-expand-slots+ 256) :element-type '(unsigned-byte 8) :initial-element 0)
  "per-backend 256-byte expand tables (slot 0 is :default, slots 1..30 registered per backend)")
(defparameter *grv-expand-slot* 0 "active slot in *GRV-KIND-EXPAND-BANK* (0 = :default, no expansion)")
(defparameter *grv-fold-ok* 0 "1 when the last GRV-FOLD64 was defined, 0 when undefined")

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *grv-kind-expand-tables* (list (cons :default *grv-kind-expand-default*))
    "alist of (backend-key . 256-entry u8 expand table) for per-backend GRV expansion")
  (defvar *grv-kind-expand-slots* (list (cons :default 0))
    "alist of (backend-key . bank-slot) in *GRV-KIND-EXPAND-BANK*")
  (defvar *grv-kind-expand-vars* '((:default . *grv-kind-expand-default*))
    "alist of (backend-key . global-table-var-symbol)")
  (defvar *grv-expand-next-slot* 1)

  (defun grv-reserve-expand-slot (backend)
    "Return the fixed bank slot (1..30) for BACKEND, allocating one if needed (0 for :DEFAULT)."
    (let ((e (assoc backend *grv-kind-expand-slots*)))
      (if e
          (cdr e)
          (let ((slot *grv-expand-next-slot*))
            (when (>= slot (- +grv-expand-slots+ 1))
              (error "grv: out of per-backend expand slots (~D max)" (- +grv-expand-slots+ 2)))
            (incf *grv-expand-next-slot*)
            (push (cons backend slot) *grv-kind-expand-slots*)
            slot))))

  (defun grv-expand-slot-for (&optional (backend :default))
    "Return the registered bank slot for BACKEND, falling back to 0 (:DEFAULT)."
    (or (cdr (assoc backend *grv-kind-expand-slots*)) 0))

  (defun grv-expand-table-for (&optional (backend :default))
    "Return the 256-entry expand table registered for BACKEND, falling back to :DEFAULT."
    (or (cdr (assoc backend *grv-kind-expand-tables*))
        (cdr (assoc :default *grv-kind-expand-tables*))
        *grv-kind-expand-default*))

  (defun grv-register-expand-table (backend table &optional var-sym)
    "Register 256-entry expand TABLE under BACKEND (and optional global VAR-SYM) without mutating :DEFAULT."
    (when (eq backend :default)
      (error "grv: cannot overwrite :DEFAULT expand table"))
    (let ((slot (grv-reserve-expand-slot backend)))
      (dotimes (i 256)
        (setf (aref *grv-kind-expand-bank* (+ (ash slot 8) i)) (aref table i)))
      (let ((entry (assoc backend *grv-kind-expand-tables*)))
        (if entry
            (setf (cdr entry) table)
            (push (cons backend table) *grv-kind-expand-tables*)))
      (when var-sym
        (let ((ventry (assoc backend *grv-kind-expand-vars*)))
          (if ventry
              (setf (cdr ventry) var-sym)
              (push (cons backend var-sym) *grv-kind-expand-vars*))))
      table)))

(defmacro grv-expand-table (&optional (backend :default))
  "Resolve BACKEND's 256-entry expand table (C99-lowerable when BACKEND has a registered global var)."
  (let ((sym (and (symbolp backend) (cdr (assoc backend *grv-kind-expand-vars*)))))
    (or sym `(grv-expand-table-for ,backend))))

(defmacro with-grv-expand (backend &body body)
  "Evaluate BODY with active GRV expansion set to BACKEND's registered slot (falls back to :DEFAULT)."
  (let ((prev (gensym "PREV-SLOT"))
        (slot-expr (if (and (symbolp backend) (assoc backend *grv-kind-expand-slots*))
                       (cdr (assoc backend *grv-kind-expand-slots*))
                       `(grv-expand-slot-for ,backend))))
    `(let ((,prev *grv-expand-slot*))
       (declare (type u32 ,prev))
       (setq *grv-expand-slot* ,slot-expr)
       (prog1 (progn ,@body)
         (setq *grv-expand-slot* ,prev)))))

(defun grv-needs-expand-p (table &optional (live-only 0))
  "1 when any node (or live node when LIVE-ONLY is 1) has a kind marked 1 in TABLE, else 0."
  (declare (type (simple-array (unsigned-byte 8) (256)) table) (type u32 live-only))
  (dotimes (x *grv-n* 0)
    (when (and (or (= live-only 0) (/= (logand (aref *grv-flags* x) +grv-live+) 0))
               (= (aref table (aref *grv-kind* x)) 1))
      (return-from grv-needs-expand-p 1))))

(defmacro grv-fold-case (kind a b c)
  "the meaning of foldable 32-bit KIND on the constants A B C -> 2^32 + the value, or 0 where it is undefined"
  `(case ,kind
     ,@(loop for k in (grv-kind-list) for i from 1
             when (and (getf (rest k) :fold) (not (grv-kind-wide-p k)))
               collect (let ((params (getf (rest k) :params)))
                         `(,i (let (,@(mapcar #'list params (subseq (list a b c) 0 (length params))))
                                (declare (type u32 ,@params) (ignorable ,@params))
                                (grv-defined ,(getf (rest k) :body))))))
     (t 0)))

(defmacro grv-defined (body)
  "BODY's value + 2^32, or 0 where BODY is undefined: each (undefined-behavior) of it gives 0"
  (labels ((walk (f) (cond ((equal f '(undefined-behavior)) '(return-from grv-fold 0))
                           ((consp f) (mapcar #'walk f))
                           (t f))))
    `(logior #x100000000 (wrap 32 ,(walk body)))))

(defun grv-fold (kind a b c)
  "KIND's value on the constants A B C -> 2^32 + it, or 0 (undefined there)"
  (declare (type u32 kind a b c))
  (grv-fold-case kind a b c))

(defmacro grv-defined64 (body width)
  "BODY's value wrapped to WIDTH (32 or 64) with *GRV-FOLD-OK* set to 1, or 0 with *GRV-FOLD-OK* 0 where undefined"
  (labels ((walk (f) (cond ((equal f '(undefined-behavior)) '(progn (setq *grv-fold-ok* 0) (return-from grv-fold64 0)))
                           ((consp f) (mapcar #'walk f))
                           (t f))))
    `(progn (setq *grv-fold-ok* 1) (wrap ,width ,(walk body)))))

(defmacro grv-fold64-case (kind a b c)
  "the meaning of foldable wide KIND on the 64-bit constants A B C -> the value (*GRV-FOLD-OK* 1), or 0 (0)"
  `(case ,kind
     ,@(loop for k in (grv-kind-list) for i from 1
             when (and (getf (rest k) :fold) (grv-kind-wide-p k))
               collect (let* ((params (getf (rest k) :params)) (okinds (getf (rest k) :okinds))
                              (w (if (eq (getf (rest k) :type) :u64) 64 32))
                              (srcs (list a b c)))
                         `(,i (let (,@(loop for p in params for ok in okinds for s in srcs
                                            collect (list p (if (eq ok :u64) s `(wrap 32 ,s)))))
                                (declare ,@(loop for p in params for ok in okinds
                                                 collect `(type ,(if (eq ok :u64) 'u64 'u32) ,p))
                                         (ignorable ,@params))
                                (grv-defined64 ,(getf (rest k) :body) ,w)))))
     (t (setq *grv-fold-ok* 0) 0)))

(defun grv-fold64 (kind a b c)
  "wide KIND's value on the 64-bit constants A B C -> it (*GRV-FOLD-OK* 1), or 0 (*GRV-FOLD-OK* 0)"
  (declare (type u32 kind) (type u64 a b c))
  (grv-fold64-case kind a b c))

(defun grv-reset ()
  "an empty graph: the arena and the table cleared"
  (dotimes (k +grv-table+) (setf (aref *grv-table* k) 0))
  (setq *grv-n* 0 *grv-nargs-used* 0 *grv-nroots* 0 *grv-full* 0 *grv-cse* 0 *grv-folded* 0 *grv-ruled* 0
        *grv-nregions* 1 *grv-cur* 0)
  (setf (aref *grv-rg-owner* 0) +grv-none+ (aref *grv-rg-first* 0) 0 (aref *grv-rg-nres* 0) 0)
  nil)

(defun grv-visible-p (r)
  "1 when region R is the current region or encloses it (its nodes may be read there)"
  (declare (type u32 r))
  (let ((q *grv-cur*))
    (declare (type u32 q))
    (loop
      (when (= q r) (return 1))
      (when (= q 0) (return 0))
      (setq q (aref *grv-rg-parent* q)))))

(defun grv-hash (kind type imm a b c n)
  (declare (type u32 kind type a b c n) (type u64 imm))
  (let ((h (wrap 32 (+ (* kind 2654435761) (* type 40503) n))))
    (declare (type u32 h))
    (setq h (wrap 32 (* (logxor h (wrap 32 imm)) 2246822519)))
    (setq h (wrap 32 (* (logxor h (ash imm -32)) 3266489917)))
    (when (> n 0) (setq h (wrap 32 (* (logxor h a) 668265263))))
    (when (> n 1) (setq h (wrap 32 (* (logxor h b) 374761393))))
    (when (> n 2) (setq h (wrap 32 (* (logxor h c) 2654435761))))
    (logxor h (ash h -15))))

(defun grv-same-p (x kind type imm a b c n)
  "1 when node X is KIND of TYPE, IMM and the operands A B C (N of them)"
  (declare (type u32 x kind type a b c n) (type u64 imm))
  (let ((at (aref *grv-arg0* x)))
    (declare (type u32 at))
    (if (and (= (aref *grv-kind* x) kind) (= (aref *grv-type* x) type) (= (aref *grv-imm* x) imm)
             (= (aref *grv-nargs* x) n)
             (or (< n 1) (= (aref *grv-args* at) a))
             (or (< n 2) (= (aref *grv-args* (+ at 1)) b))
             (or (< n 3) (= (aref *grv-args* (+ at 2)) c))
             ;; made in a region that is read here (a hoisted kind's nodes are all in region 0)
             (or (= (aref *grv-region* x) *grv-cur*) (= (grv-visible-p (aref *grv-region* x)) 1)))
        1 0)))

(defun grv-make (kind type imm a b c n)
  "the node KIND of TYPE, IMM, operands A B C (N of them): the equal node if one was made, else a new one
   (0 and *GRV-FULL* when a capacity is reached)"
  (declare (type u32 kind type a b c n) (type u64 imm))
  (when (= *grv-full* 1) (return-from grv-make 0))
  (let ((slot (logand (grv-hash kind type imm a b c n) (- +grv-table+ 1))))
    (declare (type u32 slot))
    (loop
      (let ((e (aref *grv-table* slot)))
        (declare (type u32 e))
        (cond ((= e 0) (return))
              ((= (grv-same-p (- e 1) kind type imm a b c n) 1)
               (setq *grv-cse* (+ *grv-cse* 1))
               (return-from grv-make (- e 1)))
              (t (setq slot (logand (+ slot 1) (- +grv-table+ 1)))))))
    (when (or (>= *grv-n* +grv-nodes+) (> (+ *grv-nargs-used* n) +grv-args+))
      (setq *grv-full* 1)
      (return-from grv-make 0))
    (let ((x *grv-n*) (at *grv-nargs-used*))
      (declare (type u32 x at))
      (setf (aref *grv-kind* x) kind (aref *grv-type* x) type (aref *grv-imm* x) imm (aref *grv-nargs* x) n
            (aref *grv-arg0* x) at (aref *grv-flags* x) 0
            (aref *grv-region* x) (if (= (aref *grv-kind-hoist* kind) 1) 0 *grv-cur*))
      (when (> n 0) (setf (aref *grv-args* at) a))
      (when (> n 1) (setf (aref *grv-args* (+ at 1)) b))
      (when (> n 2) (setf (aref *grv-args* (+ at 2)) c))
      (setq *grv-n* (+ x 1) *grv-nargs-used* (+ at n))
      (setf (aref *grv-table* slot) (+ x 1))
      x)))

(defun grv-const-p (x) (declare (type u32 x)) (= (aref *grv-kind* x) (grv-kind "const")))
(defun grv-imm-of (x) "node X's immediate's low 32 bits" (declare (type u32 x)) (wrap 32 (aref *grv-imm* x)))
(defun grv-imm64-of (x) "node X's 64-bit immediate" (declare (type u32 x)) (aref *grv-imm* x))
(defun grv-const64 (v) "the 64-bit constant V" (declare (type u64 v)) (grv-make (grv-kind "const") +grv-u64+ v 0 0 0 0))
(defun grv-arg-of (x k) "operand K of node X" (declare (type u32 x k)) (aref *grv-args* (+ (aref *grv-arg0* x) k)))

(defun grv-rule (kind type a b c n)
  "the node a rule makes of KIND of TYPE on A B C (N operands) + 1, or 0 (GRV-RULES-CASE)"
  (declare (type u32 kind type a b c n))
  (grv-rules-case kind type a b c n))

(defun grv-arm (kind p)
  "the arm a rule takes of region kind KIND on the predicate P + 1 (1 then, 2 else), or 0"
  (declare (type u32 kind p))
  (grv-arm-case kind p))

(defun grv-node (kind type imm a b c n)
  "GRV-MAKE, the node folded to a constant first when its kind folds and its operands are constants"
  (declare (type u32 kind type a b c n) (type u64 imm))
  (when (and (= (aref *grv-kind-folds* kind) 1) (> n 0)
             (grv-const-p a) (or (< n 2) (grv-const-p b)) (or (< n 3) (grv-const-p c)))
    (if (= (aref *grv-kind-wide* kind) 1)
        (let ((v (grv-fold64 kind (aref *grv-imm* a) (if (> n 1) (aref *grv-imm* b) 0)
                             (if (> n 2) (aref *grv-imm* c) 0))))
          (declare (type u64 v))
          (when (= *grv-fold-ok* 1)
            (setq *grv-folded* (+ *grv-folded* 1))
            (return-from grv-node (grv-make (grv-kind "const") type (if (= type +grv-u64+) v (wrap 32 v)) 0 0 0 0))))
        (let ((v (grv-fold kind (wrap 32 (aref *grv-imm* a)) (if (> n 1) (wrap 32 (aref *grv-imm* b)) 0)
                           (if (> n 2) (wrap 32 (aref *grv-imm* c)) 0))))
          (declare (type u64 v))
          (when (/= v 0)
            (setq *grv-folded* (+ *grv-folded* 1))
            ;; the constant of the folded node's type: a comparison's is a bool
            (return-from grv-node (grv-make (grv-kind "const") type (wrap 32 v) 0 0 0 0))))))
  (let ((r (grv-rule kind type a b c n)))
    (declare (type u32 r))
    (when (/= r 0)
      (setq *grv-ruled* (+ *grv-ruled* 1))
      (return-from grv-node (- r 1))))
  ;; a kind the back end has no exact form of: its expansion (grvexp.lisp)
  (when (or (= (aref *grv-kind-expand* kind) 1)
            (and (/= *grv-expand-slot* 0)
                 (= (aref *grv-kind-expand-bank* (+ (ash *grv-expand-slot* 8) kind)) 1)))
    (return-from grv-node (grv-expand kind a b c)))
  (grv-make kind type imm a b c n))

(defmacro grv (name &rest operands)
  "(grv \"add\" a b): a node of kind NAME on OPERANDS; (grv \"const\" :imm 5), (grv \"load\" s a :imm 1)"
  (let* ((imm (getf (member :imm operands) :imm 0))
         (ops (subseq operands 0 (or (position :imm operands) (length operands))))
         (params (grv-kind-prop name :params)))
    (unless (= (length ops) (length params))
      (error "the grv kind ~A takes ~D operands, not ~D" name (length params) (length ops)))
    `(grv-node ,(grv-kind-number name) ,(grv-type-number name) ,imm
               ,(or (first ops) 0) ,(or (second ops) 0) ,(or (third ops) 0) ,(length ops))))

(defun grv-root (x)
  "node X is a result: what reaches it is kept"
  (declare (type u32 x))
  (if (>= *grv-nroots* +grv-roots+)
      (setq *grv-full* 1)
      (setf (aref *grv-root* *grv-nroots*) x *grv-nroots* (+ *grv-nroots* 1)))
  nil)

;;; ---- the regions: γ (a decision) and θ (a loop, its test at the end) [RVSDG20]
;;;
;;; A region's nodes read the values of the regions around it directly (a value made outside is there
;;; inside), so a γ or θ node takes no inputs other than its predicate or initial values. Built in order:
;;;   γ: (grv-region-open) the then arm, (grv-stage 0 v) ... (grv-region-close r n); the else arm the same
;;;      way, its results of the same types; then (grv-gamma p then else) and (grv-out g k type);
;;;   θ: r = (grv-theta-open n): its body, with (grv-arg r k type) this turn's value k; (grv-stage k next)
;;;      for k < n and (grv-stage n p) (1: once more), (grv-region-close r (+ n 1)); then the initial
;;;      values staged, (grv-theta r n), (grv-out t k type) the last turn's value k.
;;; Memory is ordered by a state value per binding: a load takes its binding's state, a store gives the
;;; next and takes the join of the state and the loads of it (GRV-JOIN); a region's results carry the
;;; states it changes. A barrier or an atomic takes every state (each joined with its loads).

(defun grv-stage (k x)
  "operand K of the next node of many (or result K of the region closed next) is X"
  (declare (type u32 k x))
  (if (< k 256)
      (setf (aref *grv-stage* k) x)
      (setq *grv-full* 1))
  x)

(defun grv-make-n (kind type imm n)
  "a node of N operands, *GRV-STAGE*'s first N, never found made (0 and *GRV-FULL* at a capacity)"
  (declare (type u32 kind type n) (type u64 imm))
  (when (or (= *grv-full* 1) (> n 256) (>= *grv-n* +grv-nodes+) (> (+ *grv-nargs-used* n) +grv-args+))
    (setq *grv-full* 1)
    (return-from grv-make-n 0))
  (let ((x *grv-n*) (at *grv-nargs-used*))
    (declare (type u32 x at))
    (setf (aref *grv-kind* x) kind (aref *grv-type* x) type (aref *grv-imm* x) imm (aref *grv-nargs* x) n
          (aref *grv-arg0* x) at (aref *grv-flags* x) 0 (aref *grv-region* x) *grv-cur*)
    (dotimes (k n) (setf (aref *grv-args* (+ at k)) (aref *grv-stage* k)))
    (setq *grv-n* (+ x 1) *grv-nargs-used* (+ at n))
    x))

(defun grv-region-open ()
  "a new region in the current one, now current -> its number (0 and *GRV-FULL* at a capacity)"
  (when (>= *grv-nregions* +grv-regions+)
    (setq *grv-full* 1)
    (return-from grv-region-open 0))
  (let ((r *grv-nregions*))
    (declare (type u32 r))
    (setf (aref *grv-rg-parent* r) *grv-cur* (aref *grv-rg-owner* r) +grv-none+ (aref *grv-rg-first* r) *grv-n*
          (aref *grv-rg-end* r) *grv-n* (aref *grv-rg-nres* r) 0 (aref *grv-rg-args* r) +grv-none+)
    (setq *grv-nregions* (+ r 1) *grv-cur* r)
    r))

(defun grv-region-close (r n)
  "region R ends, its results *GRV-STAGE*'s first N; its parent is current again"
  (declare (type u32 r n))
  (when (or (= r 0) (> n 256) (> (+ *grv-nargs-used* n) +grv-args+))
    (setq *grv-full* 1 *grv-cur* (aref *grv-rg-parent* r))
    (return-from grv-region-close nil))
  (let ((at *grv-nargs-used*))
    (declare (type u32 at))
    (dotimes (k n) (setf (aref *grv-args* (+ at k)) (aref *grv-stage* k)))
    (setf (aref *grv-rg-res* r) at (aref *grv-rg-nres* r) n (aref *grv-rg-end* r) *grv-n*)
    (setq *grv-nargs-used* (+ at n) *grv-cur* (aref *grv-rg-parent* r)))
  nil)

(defun grv-result (r k)
  "result K of region R"
  (declare (type u32 r k))
  (aref *grv-args* (+ (aref *grv-rg-res* r) k)))

(defconstant +grv-dropped+ #xFFFFFFFE "a region's owner: none, the region is not run (a γ's arm not taken)")

(defun grv-region-into (r to)
  "region R's nodes and the regions in it are region TO's"
  (declare (type u32 r to))
  (when (= r 0) (return-from grv-region-into nil))
  (let ((x (aref *grv-rg-first* r)))
    (declare (type u32 x))
    (loop
      (when (>= x (aref *grv-rg-end* r)) (return))
      (when (= (aref *grv-region* x) r) (setf (aref *grv-region* x) to))
      (setq x (+ x 1))))
  (let ((q (+ r 1)))
    (declare (type u32 q))
    (loop
      (when (>= q *grv-nregions*) (return))
      (when (= (aref *grv-rg-parent* q) r) (setf (aref *grv-rg-parent* q) to))
      (setq q (+ q 1))))
  nil)

(defun grv-gamma (p then else)
  "the decision on the bool P (1: THEN) between the closed regions THEN and ELSE -> its node; on a constant
   P (GRV-ARM's rule) the taken arm's nodes are the current region's, the other arm dropped"
  (declare (type u32 p then else))
  (grv-stage 0 p)
  (let ((g (grv-make-n (grv-kind "gamma") +grv-tuple+ (logior then (ash else 16)) 1))
        (arm (grv-arm (grv-kind "gamma") p)))
    (declare (type u32 g arm))
    (when (= *grv-full* 0)
      (when (/= then 0) (setf (aref *grv-rg-owner* then) g))
      (when (/= else 0) (setf (aref *grv-rg-owner* else) g))
      (when (/= arm 0)
        (setq *grv-ruled* (+ *grv-ruled* 1))
        (grv-region-into (if (= arm 1) then else) *grv-cur*)
        (let ((drop (if (= arm 1) else then)))
          (declare (type u32 drop))
          (when (/= drop 0) (setf (aref *grv-rg-owner* drop) +grv-dropped+)))))
    g))

(defun grv-theta-open (n)
  "a loop's body of N values carried, open -> its region"
  (declare (type u32 n))
  (let ((r (grv-region-open)))
    (declare (type u32 r))
    (when (or (= r 0) (> (+ *grv-nargs-used* n) +grv-args+))
      (setq *grv-full* 1)
      (return-from grv-theta-open r))
    (setf (aref *grv-rg-args* r) *grv-nargs-used*)
    (dotimes (k n) (setf (aref *grv-args* (+ *grv-nargs-used* k)) +grv-none+))
    (setq *grv-nargs-used* (+ *grv-nargs-used* n))
    r))

(defun grv-arg (r k type)
  "this turn's value K of the loop body R, of TYPE"
  (declare (type u32 r k type))
  (let ((x (grv-make (grv-kind "arg") type (logior k (ash r 16)) 0 0 0 0)))
    (declare (type u32 x))
    (when (and (/= r 0) (/= (aref *grv-rg-args* r) +grv-none+))
      (setf (aref *grv-args* (+ (aref *grv-rg-args* r) k)) x))
    x))

(defun grv-theta (r n)
  "the loop of the closed body R, its N initial values staged -> its node"
  (declare (type u32 r n))
  (let ((x (grv-make-n (grv-kind "theta") +grv-tuple+ r n)))
    (declare (type u32 x))
    (when (and (= *grv-full* 0) (/= r 0)) (setf (aref *grv-rg-owner* r) x))
    x))

(defun grv-out (x k type)
  "output K of the tuple X (a γ's, a θ's, a barrier's, an atomic's), of TYPE; of a γ a rule decided, its
   arm's result K; of a γ whose arms both give one value (made outside them), that value; of a θ whose
   body passes value K on unchanged, its initial value"
  (declare (type u32 x k type))
  (when (= (aref *grv-kind* x) (grv-kind "gamma"))
    (let ((arm (grv-arm (grv-kind "gamma") (grv-arg-of x 0)))
          (rt (logand (aref *grv-imm* x) #xFFFF)) (re (logand (ash (aref *grv-imm* x) -16) #xFFFF)))
      (declare (type u32 arm rt re))
      (when (and (/= arm 0) (< k (aref *grv-rg-nres* (if (= arm 1) rt re))))
        (return-from grv-out (grv-result (if (= arm 1) rt re) k)))
      (when (and (< k (aref *grv-rg-nres* rt)) (< k (aref *grv-rg-nres* re))
                 (= (grv-result rt k) (grv-result re k)))
        (return-from grv-out (grv-result rt k)))
      (when (and (= type +grv-bool+)
                 (< k (aref *grv-rg-nres* rt)) (< k (aref *grv-rg-nres* re)))
        (let ((vr (grv-result rt k)) (ve (grv-result re k)))
          (declare (type u32 vr ve))
          (when (and (grv-const-p vr) (grv-const-p ve)
                     (/= (if (= (grv-imm-of vr) 0) 0 1) 0)
                     (= (if (= (grv-imm-of ve) 0) 0 1) 0))
            (return-from grv-out (grv-arg-of x 0)))))))
  (when (= (aref *grv-kind* x) (grv-kind "theta"))
    (let ((r (wrap 32 (aref *grv-imm* x))))
      (declare (type u32 r))
      (when (and (/= (aref *grv-rg-args* r) +grv-none+) (< k (aref *grv-nargs* x)) (< k (aref *grv-rg-nres* r))
                 (= (grv-result r k) (aref *grv-args* (+ (aref *grv-rg-args* r) k))))
        (return-from grv-out (grv-arg-of x k)))))
  (grv-make (grv-kind "out") type k x 0 0 1))

(defun grv-image-store (binding s u v value)
  "VALUE to texel (U, V) of image BINDING after its state S -> the next state"
  (declare (type u32 binding s u v value))
  (grv-stage 0 s)
  (grv-stage 1 u)
  (grv-stage 2 v)
  (grv-stage 3 value)
  (grv-make-n (grv-kind "image-store") +grv-state+ binding 4))

(defun grv-join (n)
  "the state staged first, after the N - 1 loads staged next (each read it) -> the state a store takes;
   N 1: that state"
  (declare (type u32 n))
  (if (< n 2)
      (aref *grv-stage* 0)
      (grv-make-n (grv-kind "join") +grv-state+ 0 n)))

(defun grv-sample (unit dim lod-kind flags n)
  "texture UNIT sampled (DIM shade-dim, LOD-KIND shade-lod, FLAGS) at the N operands staged (s t r q, then
   the LOD's) -> its node (out k: component k)"
  (declare (type u32 unit dim lod-kind flags n))
  (grv-make-n (grv-kind "sample") +grv-tuple+
              (logior (logand unit 255) (ash (logand dim 15) 8) (ash (logand lod-kind 15) 12) (ash flags 16)) n))

(defun grv-sample-reads (imm)
  "the coordinates that a plain sample of immediate IMM reads, bit 0 s to bit 3 q: as many as the texture has dimensions, the
   layer behind them, the one that its texel is compared with (the third, a cube's the fourth), q where it divides"
  (declare (type u32 imm))
  (let* ((flags (ash imm -16)) (dim (logand (ash imm -8) 15))
         (n (+ (cond ((= dim (gfx-code shade-dim dim-1d)) 1) ((= dim (gfx-code shade-dim dim-2d)) 2) (t 3))
               (if (logtest flags +shade-sample-array+) 1 0))))
    (declare (type u32 flags dim n))
    (the u32 (logior (- (ash 1 n) 1) (if (logtest flags +shade-sample-shadow+) (ash 1 (max n 2)) 0)
                     (if (logtest flags +shade-sample-project+) 8 0)))))

(defun grv-barrier (n)
  "the work group's barrier on the N states staged (of bindings 0 .. N - 1) -> its node (out k: state k)"
  (declare (type u32 n))
  (grv-make-n (grv-kind "barrier") +grv-tuple+ 0 n))

(defun grv-atomic-add (binding n a v)
  "the atomic add of V to A of BINDING, on the N states staged -> its node (out 0 the old value, out k + 1
   state k)"
  (declare (type u32 binding n a v))
  (grv-stage n a)
  (grv-stage (+ n 1) v)
  (grv-make-n (grv-kind "atomic-add") +grv-tuple+ binding (+ n 2)))

(defun grv-atomic-and (binding n a v)
  "the atomic bitwise AND of V into A of BINDING, on the N states staged -> its node (out 0 the old value,
   out k + 1 state k)"
  (declare (type u32 binding n a v))
  (grv-stage n a)
  (grv-stage (+ n 1) v)
  (grv-make-n (grv-kind "atomic-and") +grv-tuple+ binding (+ n 2)))

(defun grv-atomic-or (binding n a v)
  "the atomic bitwise OR of V into A of BINDING, on the N states staged -> its node (out 0 the old value,
   out k + 1 state k)"
  (declare (type u32 binding n a v))
  (grv-stage n a)
  (grv-stage (+ n 1) v)
  (grv-make-n (grv-kind "atomic-or") +grv-tuple+ binding (+ n 2)))

;;; ---- passes

(defun grv-live-mark (x)
  (declare (type u32 x))
  (setf (aref *grv-flags* x) (logior (aref *grv-flags* x) +grv-live+))
  nil)

(defun grv-live-results (r)
  "region R's results are live"
  (declare (type u32 r))
  (dotimes (k (aref *grv-rg-nres* r)) (grv-live-mark (grv-result r k)))
  nil)

(defun grv-dropped-p (r)
  "1 when region R or one around it is not run"
  (declare (type u32 r))
  (let ((q r))
    (declare (type u32 q))
    (loop
      (when (= q 0) (return 0))
      (when (= (aref *grv-rg-owner* q) +grv-dropped+) (return 1))
      (setq q (aref *grv-rg-parent* q)))))

(defun grv-output-drop (k)
  "output K, which nobody reads, given the graph's first constant: its value is dead (GRV-DEAD), where nothing else uses it"
  (declare (type u32 k))
  (let ((c +grv-none+))
    (declare (type u32 c))
    (dotimes (x *grv-n*)
      (cond ((= (aref *grv-kind* x) (grv-kind "const")) (when (= c +grv-none+) (setq c x)))
            ((and (= (aref *grv-kind* x) (grv-kind "output")) (= (grv-imm-of x) k) (/= c +grv-none+))
             (setf (aref *grv-args* (+ (aref *grv-arg0* x) 1)) c)))))
  nil)

(defun grv-dead ()
  "the live flag of each node: a root's, an effect's (and the γ or θ nodes around it), and their operands'
   and regions' results -> the live nodes"
  (let ((live 0))
    (declare (type u32 live))
    (dotimes (x *grv-n*) (setf (aref *grv-flags* x) (logand (aref *grv-flags* x) #xFD)))
    ;; an effect is kept, and with it the regions' nodes it is in (their owners come after it)
    (dotimes (x *grv-n*)
      (when (and (= (aref *grv-kind-effect* (aref *grv-kind* x)) 1) (= (grv-dropped-p (aref *grv-region* x)) 0))
        (grv-live-mark x)
        (let ((r (aref *grv-region* x)))
          (declare (type u32 r))
          (loop
            (when (or (= r 0) (= (aref *grv-rg-owner* r) +grv-none+)) (return))
            (grv-live-mark (aref *grv-rg-owner* r))
            (setq r (aref *grv-rg-parent* r))))))
    (dotimes (r *grv-nroots*) (grv-live-mark (aref *grv-root* r)))
    ;; operands and a region's results come before their users: one sweep from the last node
    (let ((x *grv-n*))
      (declare (type u32 x))
      (loop
        (when (= x 0) (return))
        (setq x (- x 1))
        (when (/= (logand (aref *grv-flags* x) +grv-live+) 0)
          (setq live (+ live 1))
          (let ((at (aref *grv-arg0* x)) (kind (aref *grv-kind* x)))
            (declare (type u32 at kind))
            (dotimes (k (if (= (aref *grv-kind-weak* kind) 1) (min 1 (aref *grv-nargs* x)) (aref *grv-nargs* x)))
              (grv-live-mark (aref *grv-args* (+ at k))))
            (cond ((= kind (grv-kind "gamma"))
                   (grv-live-results (logand (aref *grv-imm* x) #xFFFF))
                   (grv-live-results (logand (ash (aref *grv-imm* x) -16) #xFFFF)))
                  ((= kind (grv-kind "theta")) (grv-live-results (wrap 32 (aref *grv-imm* x)))))))))
    live))

(defun grv-u (x) (declare (type u32 x)) (logand (aref *grv-flags* x) +grv-uniform+))

(defun grv-set-u (x u)
  (declare (type u32 x u))
  (setf (aref *grv-flags* x) (logior (logand (aref *grv-flags* x) #xFE) u))
  u)

(defun grv-uniform-range (first end)
  "the uniform flags of nodes FIRST .. END - 1 by their kinds' rules; a θ's body to its fixed point"
  (declare (type u32 first end))
  (let ((x first))
    (declare (type u32 x))
    (loop
      (when (>= x end) (return))
      (let* ((kind (aref *grv-kind* x)) (rule (aref *grv-uniform-rule* kind)) (at (aref *grv-arg0* x)))
        (declare (type u32 kind rule at))
        (cond ((= rule 1) (grv-set-u x 1))
              ((= rule 2) (grv-set-u x 0))
              ((= rule 0)
               (let ((all 1))
                 (declare (type u32 all))
                 (dotimes (k (aref *grv-nargs* x))
                   (when (= (grv-u (aref *grv-args* (+ at k))) 0) (setq all 0)))
                 (grv-set-u x all)))
              ;; an arg keeps the flag its θ gives it (1 before the first turn)
              ((= kind (grv-kind "arg")) nil)
              ;; a γ is as uniform as its predicate; its outputs see to their arms
              ((= kind (grv-kind "gamma")) (grv-set-u x (grv-u (aref *grv-args* at))))
              ((= kind (grv-kind "theta"))
               ;; value k is uniform when its initial value, its next value and the predicate are; a
               ;; value found not to be is cleared and the body swept again (flags only fall: at most
               ;; n + 1 sweeps)
               (let* ((r (wrap 32 (aref *grv-imm* x))) (n (aref *grv-nargs* x))
                      (p (grv-u (grv-result r n))) (again 1))
                 (declare (type u32 r n p again))
                 (loop
                   (when (= again 0) (return))
                   (setq again 0 p (grv-u (grv-result r n)))
                   (dotimes (k n)
                     (let* ((rargs (aref *grv-rg-args* r))
                            (a (if (/= rargs +grv-none+) (aref *grv-args* (+ rargs k)) +grv-none+)))
                       (declare (type u32 rargs a))
                       (when (and (/= a +grv-none+) (= (grv-u a) 1)
                                  (= (logand p (grv-u (aref *grv-args* (+ at k))) (grv-u (grv-result r k))) 0))
                         (grv-set-u a 0)
                         (setq again 1))))
                   (when (= again 1) (grv-uniform-range (aref *grv-rg-first* r) (aref *grv-rg-end* r))))
                 (grv-set-u x p)))
              ((= kind (grv-kind "out"))
               (let* ((y (aref *grv-args* at)) (yk (aref *grv-kind* y)) (k (wrap 32 (aref *grv-imm* x))))
                 (declare (type u32 y yk k))
                 (cond ((= yk (grv-kind "gamma"))
                        (let ((t0 (logand (aref *grv-imm* y) #xFFFF)) (e0 (logand (ash (aref *grv-imm* y) -16) #xFFFF)))
                          (declare (type u32 t0 e0))
                          (grv-set-u x (logand (grv-u y) (grv-u (grv-result t0 k)) (grv-u (grv-result e0 k))))))
                       ((= yk (grv-kind "theta"))
                        (let ((r (wrap 32 (aref *grv-imm* y))))
                          (declare (type u32 r))
                          (grv-set-u x (logand (grv-u y) (grv-u (aref *grv-args* (+ (aref *grv-arg0* y) k)))
                                               (grv-u (grv-result r k))))))
                       (t (grv-set-u x (grv-u y))))))
              (t (grv-set-u x 0))))
      (setq x (+ x 1))))
  nil)

(defun grv-uniform ()
  "the uniform flag of each node, by its kind's rule; a γ's outputs are not when its predicate is not, a
   θ's values not when its predicate is not -> the uniform nodes"
  (let ((n 0))
    (declare (type u32 n))
    (dotimes (x *grv-n*) (when (= (aref *grv-kind* x) (grv-kind "arg")) (grv-set-u x 1)))
    (grv-uniform-range 0 *grv-n*)
    (dotimes (x *grv-n*) (setq n (+ n (grv-u x))))
    n))

(defun grv-uniform-p (x) (declare (type u32 x)) (/= (logand (aref *grv-flags* x) +grv-uniform+) 0))
(defun grv-live-p (x) (declare (type u32 x)) (/= (logand (aref *grv-flags* x) +grv-live+) 0))

(defmacro grv-write-kind (k)
  "the name of kind number K, written"
  `(cond ,@(loop for kd in (grv-kind-list) for i from 1 collect `((= ,k ,i) (host-write-string ,(first kd))))
         (t (host-write-string "?"))))

(defun grv-write-node (x)
  "node X written: its number, kind, immediate, operands, flags (u uniform, l live)"
  (declare (type u32 x))
  (host-write-udec x)
  (host-write-string " ")
  (grv-write-kind (aref *grv-kind* x))
  (when (/= (aref *grv-imm* x) 0)
    (host-write-string " #")
    (host-write-hex (aref *grv-imm* x) (if (= (aref *grv-type* x) +grv-u64+) 16 8)))
  (let ((at (aref *grv-arg0* x)))
    (declare (type u32 at))
    (dotimes (k (aref *grv-nargs* x)) (host-write-string " %") (host-write-udec (aref *grv-args* (+ at k)))))
  (when (/= (aref *grv-region* x) 0) (host-write-string " r") (host-write-udec (aref *grv-region* x)))
  (when (grv-uniform-p x) (host-write-string " u"))
  (when (grv-live-p x) (host-write-string " l"))
  (host-newline))

;;; ---- shared arch-neutral translator graph builders & 64-bit address helpers -------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun grvxl-mask64-align4-p (x)
    "True when X clears bits 0..1 across 64 bits (-4, (lognot 3), or #xFFFFFFFFFFFFFFFC)."
    (or (and (integerp x) (= (ldb (byte 64 0) x) #xFFFFFFFFFFFFFFFC))
        (equal x '(lognot 3))))

  (defun grvxl-const-i64 (x)
    "Evaluate constant integer or (* k c) form to an integer, or NIL."
    (cond ((integerp x) x)
          ((and (consp x) (eq (car x) '*) (= (length x) 3) (integerp (second x)) (integerp (third x)))
           (* (second x) (third x)))
          (t nil)))

  (defun grvxl-split-ptr64 (base)
    "Split 64-bit base+offset AST BASE into (values lo hi off-form), or NIL."
    (cond ((or (integerp base)
               (and (consp base) (eq (car base) 'sext) (integerp (second base)) (<= (second base) 30)))
           (values 0 0 base))
          (t
           (let ((ptr base) (off 0))
             (when (and (consp base) (eq (car base) '+) (= (length base) 3))
               (let ((a (second base)) (b (third base)))
                 (cond ((or (integerp b)
                            (and (consp b) (eq (car b) 'sext) (integerp (second b)) (<= (second b) 30)))
                        (setq ptr a off b))
                       ((or (integerp a)
                            (and (consp a) (eq (car a) 'sext) (integerp (second a)) (<= (second a) 30)))
                        (setq ptr b off a)))))
             (cond ((and (consp ptr) (eq (car ptr) 'logior) (= (length ptr) 3))
                    (let ((p1 (second ptr)) (p2 (third ptr)))
                      (cond ((eql p2 0) (values p1 0 off))
                            ((eql p1 0) (values p2 0 off))
                            ((and (consp p2) (eq (car p2) 'ash) (= (length p2) 3) (eql (third p2) 32))
                             (values p1 (second p2) off))
                            ((and (consp p1) (eq (car p1) 'ash) (= (length p1) 3) (eql (third p1) 32))
                             (values p2 (second p1) off))
                            (t nil))))
                   (t (values ptr 0 off)))))))

  (defun grvxl-aligned-word64 (addr)
    "Normalize 64-bit word-aligned address ADDR to split (lo hi off32) form, or NIL."
    (when (and (consp addr) (eq (car addr) 'wrap) (= (length addr) 3) (eql (second addr) 64))
      (let ((cur (third addr)) (base nil) (delta 0))
        (loop while (and (consp cur) (eq (car cur) 'wrap) (= (length cur) 3) (eql (second cur) 64))
              do (setq cur (third cur)))
        (cond ((and (consp cur) (eq (car cur) 'logand) (= (length cur) 3) (grvxl-mask64-align4-p (third cur)))
               (setq base (second cur) delta 0))
              ((and (consp cur) (eq (car cur) '+) (= (length cur) 3))
               (let ((d3 (grvxl-const-i64 (third cur)))
                     (d2 (grvxl-const-i64 (second cur))))
                 (cond ((and d3 (= (logand d3 3) 0)
                             (consp (second cur)) (eq (car (second cur)) 'logand)
                             (= (length (second cur)) 3) (grvxl-mask64-align4-p (third (second cur))))
                        (setq base (second (second cur)) delta d3))
                       ((and d2 (= (logand d2 3) 0)
                             (consp (third cur)) (eq (car (third cur)) 'logand)
                             (= (length (third cur)) 3) (grvxl-mask64-align4-p (third (third cur))))
                        (setq base (second (third cur)) delta d2))))))
        (when base
          (multiple-value-bind (lo hi off) (grvxl-split-ptr64 base)
            (when lo
              (let ((off32 (cond ((and (integerp off) (<= (- (ash 1 30)) (+ off delta) (1- (ash 1 30))))
                                  (ldb (byte 32 0) (+ off delta)))
                                 ((and (consp off) (eq (car off) 'sext) (integerp (second off))
                                       (<= (second off) 30) (<= -64 delta 64))
                                  (if (= delta 0) `(wrap 32 ,off) `(wrap 32 (+ ,off ,delta))))
                                 (t nil))))
                (when off32
                  `(logand (wrap 64 (+ (logior (wrap 32 ,lo) (ash (wrap 32 ,hi) 32)) (sext 32 ,off32)))
                           #xFFFFFFFFFFFFFFFC)))))))))

  (defun grvxl-local-form (expr aligned)
    "EXPR, a 32-bit SMEM-READ or SMEM-WRITE of an invocation's own memory, with its address as a word's (ALIGNED gives it, or nil) and
     its value as 32 bits; or NIL where that is what it says already"
    (when (and (eql (second expr) 32) (= (length expr) (if (eq (car expr) 'smem-read) 4 5)))
      (destructuring-bind (op bits addr &rest more) expr
        (let* ((word (funcall aligned (if (and (consp addr) (eq (car addr) 'wrap)) addr `(wrap 32 ,addr))))
               (value (first more))
               (new `(,op ,bits ,(or word addr)
                          ,@(when (and (eq op 'smem-write) (not (and (consp value) (eq (car value) 'wrap) (eql (second value) 32))))
                              (setq more (rest more))
                              `((wrap 32 ,value)))
                          ,@more)))
          (unless (equal new expr) new)))))

  (defun grvxl-byte-addr64 (addr)
    "Normalize an unaligned 64-bit byte address ADDR to split (lo hi off32) form, or NIL."
    (when (and (consp addr) (eq (car addr) 'wrap) (= (length addr) 3) (eql (second addr) 64))
      (let ((cur (third addr)))
        (loop while (and (consp cur) (eq (car cur) 'wrap) (= (length cur) 3) (eql (second cur) 64))
              do (setq cur (third cur)))
        (unless (and (consp cur) (eq (car cur) '+) (= (length cur) 3)
                     (consp (third cur)) (eq (car (third cur)) 'sext) (eql (second (third cur)) 32))
          (multiple-value-bind (lo hi off) (grvxl-split-ptr64 cur)
            (when lo
              (let ((off32 (cond ((and (integerp off) (<= (- (ash 1 30)) off (1- (ash 1 30)))) (ldb (byte 32 0) off))
                                 ((and (consp off) (eq (car off) 'sext) (integerp (second off)) (<= (second off) 30)) `(wrap 32 ,off))
                                 (t nil))))
                (when off32
                  `(wrap 64 (+ (logior (wrap 32 ,lo) (ash (wrap 32 ,hi) 32)) (sext 32 ,off32))))))))))))

(defun grvxl-ubfe32 (a o w)
  "Emit UB-free 32-bit unsigned bitfield extract (allowing w=0 and w=32) in core:grv -> raw grv node."
  (declare (type u32 a o w))
  (let ((c0 (grv "const" :imm 0)) (c32 (grv "const" :imm 32)))
    (declare (type u32 c0 c32))
    (grv "select" (grv "eq" w c0) c0 (grv "select" (grv "eq" w c32) a (grv "ubfe" a o w)))))

(defun grvxl-ibfe32 (a o w)
  "Emit UB-free 32-bit signed bitfield extract (allowing w=0 and w=32) in core:grv -> raw grv node."
  (declare (type u32 a o w))
  (let ((c0 (grv "const" :imm 0)) (c32 (grv "const" :imm 32)))
    (declare (type u32 c0 c32))
    (grv "select" (grv "eq" w c0) c0 (grv "select" (grv "eq" w c32) a (grv "ibfe" a o w)))))

(defun grvxl-bfi (base ins off cnt)
  "Emit UB-free 32-bit bitfield insert (dpb ins (byte cnt off) base) in core:grv -> raw grv node."
  (declare (type u32 base ins off cnt))
  (let* ((c0 (grv "const" :imm 0)) (c1 (grv "const" :imm 1)) (c32 (grv "const" :imm 32))
         (full (grv "eq" cnt c32))
         (empty (grv "eq" cnt c0))
         (scnt (grv "and" cnt (grv "const" :imm 31)))
         (soff (grv "and" off (grv "const" :imm 31)))
         (m0 (grv "sub" (grv "shl" c1 scnt) c1))
         (mask (grv "shl" m0 soff))
         (ins-s (grv "shl" ins soff))
         (mid (grv "or" (grv "and" base (grv "not" mask)) (grv "and" ins-s mask))))
    (declare (type u32 c0 c1 c32 full empty scnt soff m0 mask ins-s mid))
    (grv "select" empty base (grv "select" full ins mid))))

(defun grvxl-umulhi (a b)
  "Emit pure 32-bit unsigned high-half multiply (a*b)>>32 in core:grv -> raw grv node."
  (declare (type u32 a b))
  (let* ((m16 (grv "const" :imm #xFFFF)) (c16 (grv "const" :imm 16))
         (a0 (grv "and" a m16)) (a1 (grv "shr" a c16))
         (b0 (grv "and" b m16)) (b1 (grv "shr" b c16))
         (p00 (grv "mul" a0 b0)) (p01 (grv "mul" a0 b1))
         (p10 (grv "mul" a1 b0)) (p11 (grv "mul" a1 b1))
         (mid (grv "add" (grv "add" (grv "shr" p00 c16) (grv "and" p01 m16)) (grv "and" p10 m16))))
    (declare (type u32 m16 c16 a0 a1 b0 b1 p00 p01 p10 p11 mid))
    (grv "add" (grv "add" p11 (grv "shr" p01 c16)) (grv "add" (grv "shr" p10 c16) (grv "shr" mid c16)))))

(defun grvxl-smulhi (a b)
  "Emit pure 32-bit signed high-half multiply (sext(a)*sext(b))>>32 in core:grv -> raw grv node."
  (declare (type u32 a b))
  (let* ((c0 (grv "const" :imm 0)) (c31 (grv "const" :imm 31))
         (hi (grvxl-umulhi a b))
         (sa (grv "ne" (grv "shr" a c31) c0))
         (sb (grv "ne" (grv "shr" b c31) c0)))
    (declare (type u32 c0 c31 hi sa sb))
    (grv "sub" (grv "sub" hi (grv "select" sa b c0)) (grv "select" sb a c0))))

(defun grvxl-flush-f32 (u)
  "Flush binary32 subnormal in u32 grv node U to signed zero -> raw grv node."
  (declare (type u32 u))
  (let* ((ab (grv "and" u (grv "const" :imm #x7FFFFFFF)))
         (sub (grv "ult" ab (grv "const" :imm #x00800000)))
         (sgn (grv "and" u (grv "const" :imm #x80000000))))
    (declare (type u32 ab sub sgn))
    (grv "select" sub sgn u)))

(defun grvxl-storage-at (idx)
  "Load u32 dword at word index IDX from storage-table binding 1 -> raw grv node (clamped by back end)."
  (declare (type u32 idx))
  (grv "load" (grv "state0" :imm 1) (grv "shl" idx (grv "const" :imm 2)) :imm 1))

(defun grvxl-storage-word (first size w)
  "Load word W from a bank entry at (FIRST, SIZE) in storage-table binding 1, returning 0 past SIZE."
  (declare (type u32 first size w))
  (let* ((base (grvxl-storage-at first))
         (n (grvxl-storage-at size))
         (in (grv "ult" w n))
         (v (grvxl-storage-at (grv "add" base w))))
    (declare (type u32 base n in v))
    (grv "select" in v (grv "const" :imm 0))))

(defun grvxl-window-load64 (lo hi off)
  "Emit pure-32-bit core:grv lookup for 64-bit byte address (LO + (HI<<32) + sext32(OFF)) & ~3
   against the global-memory descriptor table at words 310.. in storage-table binding 1 -> raw grv u32 node."
  (declare (type u32 lo hi off))
  (let* ((c0 (grv "const" :imm 0))
         (c1 (grv "const" :imm 1))
         (c2 (grv "const" :imm 2))
         (c3 (grv "const" :imm 3))
         (c31 (grv "const" :imm 31))
         (c32 (grv "const" :imm 32))
         (sum-lo (grv "add" lo off))
         (carry (grv "select" (grv "ult" sum-lo lo) c1 c0))
         (off-hi (grv "asr" off c31))
         (alo (grv "and" sum-lo (grv "const" :imm #xFFFFFFFC)))
         (ahi (grv "add" (grv "add" hi off-hi) carry))
         (raw-n (grvxl-storage-at (grv "const" :imm 310)))
         (cnt (grv "select" (grv "ult" raw-n c32) raw-n c32))
         (has-any (grv "ne" cnt c0))
         (rt (grv-region-open)))
    (declare (type u32 c0 c1 c2 c3 c31 c32 sum-lo carry off-hi alo ahi raw-n cnt has-any rt))
    (let* ((r (grv-theta-open 3))
           (k (grv-arg r 0 +grv-u32+))
           (acc (grv-arg r 1 +grv-u32+))
           (done (grv-arg r 2 +grv-u32+))
           (base (grv "add" (grv "const" :imm 312) (grv "shl" k c2)))
           (blo (grvxl-storage-at base))
           (bhi (grvxl-storage-at (grv "add" base c1)))
           (bsz (grvxl-storage-at (grv "add" base c2)))
           (bfirst (grvxl-storage-at (grv "add" base c3)))
           (dlo (grv "sub" alo blo))
           (brw (grv "select" (grv "ult" alo blo) c1 c0))
           (dhi (grv "sub" (grv "sub" ahi bhi) brw))
           (hit (grv "band" (grv "eq" dhi c0) (grv "ult" dlo bsz)))
           (take (grv "band" (grv "eq" done c0) hit))
           (widx (grv "add" bfirst (grv "shr" dlo c2)))
           (rht (grv-region-open))
           (val (grvxl-storage-at widx)))
      (declare (type u32 r k acc done base blo bhi bsz bfirst dlo brw dhi hit take widx rht val))
      (grv-stage 0 val)
      (grv-region-close rht 1)
      (let ((rhe (grv-region-open)))
        (declare (type u32 rhe))
        (grv-stage 0 acc)
        (grv-region-close rhe 1)
        (let* ((nacc (grv-out (grv-gamma take rht rhe) 0 +grv-u32+))
               (ndone (grv "select" take c1 done))
               (nk (grv "add" k c1))
               (rep (grv "band" (grv "eq" ndone c0) (grv "ult" nk cnt))))
          (declare (type u32 nacc ndone nk rep))
          (grv-stage 0 nk)
          (grv-stage 1 nacc)
          (grv-stage 2 ndone)
          (grv-stage 3 rep)
          (grv-region-close r 4)
          (grv-stage 0 c0)
          (grv-stage 1 c0)
          (grv-stage 2 c0)
          (let ((res (grv-out (grv-theta r 3) 1 +grv-u32+)))
            (declare (type u32 res))
            (grv-stage 0 res)
            (grv-region-close rt 1)))))
    (let ((re (grv-region-open)))
      (declare (type u32 re))
      (grv-stage 0 c0)
      (grv-region-close re 1)
      (grv-out (grv-gamma has-any rt re) 0 +grv-u32+))))

(defun grv-has-store-p (binding)
  "1 when any live store node in the active grv graph targets storage BINDING, else 0."
  (declare (type u32 binding))
  (let ((sk (grv-kind "store")) (found 0))
    (declare (type u32 sk found))
    (dotimes (x *grv-n*)
      (when (and (grv-live-p x) (= (aref *grv-kind* x) sk) (= (aref *grv-imm* x) binding))
        (setq found 1)))
    found))

(defun grvxl-subword-store (wb cur byte-off lane-addr val bits)
  "Race-free BITS-wide (8 or 16) store of VAL at byte BYTE-OFF (sub-word selected by LANE-ADDR) in WB via atomic OR+AND -> state node."
  (declare (type u32 wb cur byte-off lane-addr val bits))
  (let* ((c3 (grv "const" :imm 3))
         (ab (grv "and" byte-off (grv "const" :imm #xFFFFFFFC)))
         (am (grv "const" :imm (if (= bits 8) 3 2)))
         (mb (grv "const" :imm (if (= bits 8) #xFF #xFFFF)))
         (sh (grv "shl" (grv "and" lane-addr am) c3))
         (mask (grv "shl" mb sh))
         (ins (grv "and" (grv "shl" val sh) mask))
         (and-mask (grv "or" ins (grv "xor" mask (grv "const" :imm #xFFFFFFFF)))))
    (declare (type u32 c3 ab am mb sh mask ins and-mask))
    (grv-stage 0 cur)
    (let ((s1 (grv-out (grv-atomic-or wb 1 ab ins) 1 +grv-state+)))
      (declare (type u32 s1))
      (grv-stage 0 s1)
      (grv-out (grv-atomic-and wb 1 ab and-mask) 1 +grv-state+))))

(defun grvxl-guarded-store (mem guard addr val wb &optional (bits 32))
  "Emit a BITS-wide (8/16/32) store of VAL to byte address ADDR on storage WB, predicated by 1-based GUARD (0 = unconditional) -> state node."
  (declare (type u32 mem guard addr val wb bits))
  (flet ((emit (m)
           (if (= bits 32)
               (grv "store" m addr val :imm wb)
               (grvxl-subword-store wb m addr addr val bits))))
    (if (= guard 0)
        (emit mem)
        (let ((rt (grv-region-open)))
          (declare (type u32 rt))
          (grv-stage 0 (emit mem))
          (grv-region-close rt 1)
          (let ((re (grv-region-open)))
            (declare (type u32 re))
            (grv-stage 0 mem)
            (grv-region-close re 1)
            (grv-out (grv-gamma (- guard 1) rt re) 0 +grv-state+))))))

(defun grvxl-local-place (addr)
  "the byte address ADDR as a word's place in an invocation's own 16 KiB, in which it wraps"
  (declare (type u32 addr))
  (grv "and" addr (grv "const" :imm #x3FFC)))

(defun grvxl-local-load (mem addr)
  (declare (type u32 mem addr))
  (grv "local-load" mem (grvxl-local-place addr)))

(defun grvxl-guarded-local-store (mem guard addr val)
  "Emit a store of VAL to byte address ADDR of an invocation's own memory, predicated by 1-based GUARD (0 = unconditional) -> state node."
  (declare (type u32 mem guard addr val))
  (let ((at (grvxl-local-place addr)))
    (declare (type u32 at))
    (if (= guard 0)
        (grv "local-store" mem at val)
        (let ((rt (grv-region-open)))
          (declare (type u32 rt))
          (grv-stage 0 (grv "local-store" mem at val))
          (grv-region-close rt 1)
          (let ((re (grv-region-open)))
            (declare (type u32 re))
            (grv-stage 0 mem)
            (grv-region-close re 1)
            (grv-out (grv-gamma (- guard 1) rt re) 0 +grv-state+))))))

(defun grvxl-window-store64 (mem guard lo hi off val &optional (bits 32))
  "Emit pure-32-bit core:grv store of VAL (BITS 8/16/32; sub-word via atomic AND+OR) to 64-bit byte address
   (LO + (HI<<32) + sext32(OFF)) against the descriptor table at words 310.. in binding 1 -> updated state node."
  (declare (type u32 mem guard lo hi off val bits))
  (let* ((c0 (grv "const" :imm 0))
         (c1 (grv "const" :imm 1))
         (c2 (grv "const" :imm 2))
         (c3 (grv "const" :imm 3))
         (c31 (grv "const" :imm 31))
         (c32 (grv "const" :imm 32))
         (sum-lo (grv "add" lo off))
         (carry (grv "select" (grv "ult" sum-lo lo) c1 c0))
         (off-hi (grv "asr" off c31))
         (alo (grv "and" sum-lo (grv "const" :imm #xFFFFFFFC)))
         (ahi (grv "add" (grv "add" hi off-hi) carry))
         (raw-n (grvxl-storage-at (grv "const" :imm 310)))
         (cnt (grv "select" (grv "ult" raw-n c32) raw-n c32))
         (has-any (grv "ne" cnt c0))
         (active (if (= guard 0) has-any (grv "band" (- guard 1) has-any)))
         (rt (grv-region-open)))
    (declare (type u32 c0 c1 c2 c3 c31 c32 sum-lo carry off-hi alo ahi raw-n cnt has-any active rt))
    (let* ((r (grv-theta-open 3))
           (k (grv-arg r 0 +grv-u32+))
           (cur (grv-arg r 1 +grv-state+))
           (done (grv-arg r 2 +grv-u32+))
           (base (grv "add" (grv "const" :imm 312) (grv "shl" k c2)))
           (blo (grvxl-storage-at base))
           (bhi (grvxl-storage-at (grv "add" base c1)))
           (bsz (grvxl-storage-at (grv "add" base c2)))
           (bfirst (grvxl-storage-at (grv "add" base c3)))
           (dlo (grv "sub" alo blo))
           (brw (grv "select" (grv "ult" alo blo) c1 c0))
           (dhi (grv "sub" (grv "sub" ahi bhi) brw))
           (hit (grv "band" (grv "eq" dhi c0) (grv "ult" dlo bsz)))
           (take (grv "band" (grv "eq" done c0) hit))
           (widx (grv "add" bfirst (grv "shr" dlo c2)))
           (byte-off (grv "shl" widx c2))
           (rht (grv-region-open))
           (st1 (if (= bits 32)
                    (grv "store" cur byte-off val :imm 1)
                    (grvxl-subword-store 1 cur byte-off sum-lo val bits))))
      (declare (type u32 r k cur done base blo bhi bsz bfirst dlo brw dhi hit take widx rht st1))
      (grv-stage 0 st1)
      (grv-region-close rht 1)
      (let ((rhe (grv-region-open)))
        (declare (type u32 rhe))
        (grv-stage 0 cur)
        (grv-region-close rhe 1)
        (let* ((ncur (grv-out (grv-gamma take rht rhe) 0 +grv-state+))
               (ndone (grv "select" take c1 done))
               (nk (grv "add" k c1))
               (rep (grv "band" (grv "eq" ndone c0) (grv "ult" nk cnt))))
          (declare (type u32 ncur ndone nk rep))
          (grv-stage 0 nk)
          (grv-stage 1 ncur)
          (grv-stage 2 ndone)
          (grv-stage 3 rep)
          (grv-region-close r 4)
          (grv-stage 0 c0)
          (grv-stage 1 mem)
          (grv-stage 2 c0)
          (let ((res (grv-out (grv-theta r 3) 1 +grv-state+)))
            (declare (type u32 res))
            (grv-stage 0 res)
            (grv-region-close rt 1)))))
    (let ((re (grv-region-open)))
      (declare (type u32 re))
      (grv-stage 0 mem)
      (grv-region-close re 1)
      (grv-out (grv-gamma active rt re) 0 +grv-state+))))

(defun grvxl-corner-coord (slot axis v)
  "Scale normalized f32 coordinate V on AXIS (0 x, 1 y) by corner SLOT's share and clamp to edge."
  (declare (type u32 slot axis v))
  (let* ((base (+ 180 (* 8 slot)))
         (share (grvxl-storage-at (grv "const" :imm (+ base axis))))
         (edge (grvxl-storage-at (grv "const" :imm (+ base 2 axis)))))
    (declare (type u32 base share edge))
    (grv "fmin" (grv "fmul" v share) edge)))

(defun grvxl-in-i32-p (f stage in-attr-types slot)
  "1 when stage input SLOT of SHADE-IFACE F carries integer (i32/u32) data rather than float."
  (declare (type shade-iface f) (type u8 stage) (type u32 in-attr-types slot))
  (if (>= slot 32)
      0
      (let ((k (aref (sif-in-kind f) slot))
            (idx (aref (sif-in-index f) slot)))
        (declare (type u8 k idx))
        (cond ((or (= k (gfx-code shade-slot vertex-id))
                   (= k (gfx-code shade-slot instance-id))
                   (= k (gfx-code shade-slot front-facing)))
               1)
              ((and (= stage (gfx-code shade-stage vertex))
                    (= k (gfx-code shade-slot attribute))
                    (< idx 16)
                    (/= (logand (ash in-attr-types (- (* 2 idx))) 3) 0))
               1)
              (t 0)))))

(defun grvxl-tex-invalid-p (what dim mode flags frag int-p full-p)
  "1 when texture operation (WHAT 0=sample,1=fetch,2=gather,3=query,4=grad,5=lod) violates rules."
  (declare (type u32 what dim mode flags) (type u8 frag int-p full-p))
  (if (or (and (= full-p 0) (/= int-p 0) (logtest flags +shade-sample-shadow+))
          (and (= full-p 0) (/= what 3) (logtest flags +shade-sample-array+) (/= dim (gfx-code shade-dim dim-2d)))
          (case what
            (0 (or (and (= full-p 0) (/= int-p 0) (= dim (gfx-code shade-dim dim-cube)))
                   (= mode (gfx-code shade-lod gradient))))
            (1 (= dim (gfx-code shade-dim dim-cube)))
            (2 (or (= dim (gfx-code shade-dim dim-1d)) (= dim (gfx-code shade-dim dim-3d))))
            (4 (or (logtest flags (logior +shade-sample-shadow+ +shade-sample-project+ 8))
                   (and (= dim (gfx-code shade-dim dim-3d)) (logtest flags +shade-sample-array+))))
            (5 (or (= full-p 0) (= frag 0)))
            (t nil)))
      1 0))

(defun grvxl-array-at-cbank (nbanks shift mask max-words idx)
  "Emit core:grv select chain loading dword IDX from dynamic constant banks 0..NBANKS-1 -> raw grv node."
  (declare (type u32 nbanks shift mask max-words idx))
  (let* ((c0 (grv "const" :imm 0))
         (bank (grv "shr" idx (grv "const" :imm shift)))
         (w (grv "and" idx (grv "const" :imm mask)))
         (in-w (grv "ult" w (grv "const" :imm max-words)))
         (cw (grv "select" in-w w c0))
         (acc c0))
    (declare (type u32 c0 bank w in-w cw acc))
    (dotimes (b nbanks)
      (let ((val (grv "cbank" cw :imm b)))
        (declare (type u32 val))
        (setq acc (grv "select" (grv "eq" bank (grv "const" :imm b)) val acc))))
    (grv "select" in-w acc c0)))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (let ((syms '(*grv-kinds* grv-kind-list grv-kind-number defgrv-kind +grv-u32+ +grv-bool+ +grv-state+ +grv-tuple+
                +grv-u64+ grv-kind-prop grv-kind-table grv-kind grv-kind-wide-p grv-kw-type grv-type-number grv-type-of
                *grv-rules* grv-rule-active-p grv-rule-list grv-active-rule-list defgrv-rule grv-wildcard-p
                grv-rule-match grv-rule-tests grv-rule-build grv-rules-case grv-arm-case
                +grv-nodes+ +grv-args+ +grv-table+ +grv-roots+ +grv-uniform+ +grv-live+
                *grv-kind* *grv-region* *grv-type* *grv-flags* *grv-nargs* *grv-arg0* *grv-imm* *grv-args*
                *grv-table* *grv-root* *grv-n* *grv-nargs-used* *grv-nroots* *grv-full* *grv-group-log2* *grv-cse*
                *grv-folded* *grv-ruled* +grv-regions+ +grv-none+ *grv-rg-parent* *grv-rg-nres* *grv-rg-owner*
                *grv-rg-first* *grv-rg-end* *grv-rg-res* *grv-rg-args* *grv-stage* *grv-nregions* *grv-cur*
                *grv-uniform-rule* *grv-kind-effect* *grv-kind-folds* *grv-kind-hoist* *grv-kind-cse* *grv-kind-weak*
                *grv-kind-float* *grv-kind-wide* +grv-expand-slots+ *grv-kind-expand-default* *grv-kind-expand*
                *grv-kind-expand-bank* *grv-expand-slot* *grv-fold-ok* *grv-kind-expand-tables* *grv-kind-expand-slots*
                *grv-kind-expand-vars* *grv-expand-next-slot* grv-reserve-expand-slot grv-expand-slot-for
                grv-expand-table-for grv-register-expand-table grv-expand-table with-grv-expand grv-needs-expand-p
                grv-fold-case grv-defined grv-fold grv-defined64 grv-fold64-case grv-fold64 grv-reset grv-visible-p
                grv-hash grv-same-p grv-make grv-const-p grv-imm-of grv-imm64-of grv-const64 grv-arg-of grv-rule
                grv-arm grv-node grv grv-root grv-stage grv-make-n grv-region-open grv-region-close grv-result
                +grv-dropped+ grv-region-into grv-gamma grv-theta-open grv-arg grv-theta grv-out grv-image-store
                grv-join grv-sample grv-sample-reads grv-barrier grv-atomic-add grv-atomic-and grv-atomic-or grv-live-mark
                grv-live-results grv-dropped-p grv-output-drop grv-dead grv-u grv-set-u grv-uniform-range grv-uniform grv-uniform-p
                grv-live-p grv-has-store-p grv-write-kind grv-write-node
                grvxl-aligned-word64 grvxl-byte-addr64 grvxl-ubfe32 grvxl-ibfe32 grvxl-bfi grvxl-umulhi grvxl-smulhi grvxl-flush-f32
                grvxl-storage-at grvxl-storage-word grvxl-subword-store grvxl-guarded-store grvxl-guarded-local-store grvxl-local-load grvxl-local-form
                define-grv-tables grvxl-window-load64 grvxl-window-store64
                grvxl-corner-coord grvxl-in-i32-p
                grvxl-tex-invalid-p grvxl-array-at-cbank)))
    (export syms :core)
    (when (find-package :isel)
      (export syms :isel))))
