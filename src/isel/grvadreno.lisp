;;;; grvadreno.lisp - the Adreno back end of grv: a graph of grv.lisp lowered to an ir3 compute program, by the build's proved tables.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; grvi915.lisp's sibling (read it first: the passes are the same). What the kit's build decides:
;;;; grvrules.lisp proves each node kind's ir3 form and the two-node fusions on the :ir3-scalar host
;;;; (src/isel/ir3.lisp; cmake/grvadreno.lisp writes them), and DEFINE-GRVADRENO-PLANS turns that file into
;;;; GRVADRENO-EMIT-KIND and the fusions' switches. What the run time does, in linear passes over the graph:
;;;;
;;;;   1. the structures' outputs (an OUT node for each γ and θ value), dead nodes, uniform values (grv.lisp);
;;;;   2. fusion: each node tried against the fusions of its kind; an inner node only the fusion reads is
;;;;      not emitted;
;;;;   3. positions and last uses (a walk in emission order; a value read in a loop lives to its end);
;;;;   4. the same walk again: a full register component per value by linear scan, the instructions written
;;;;      by ir3-encode (src/isa/adreno/ir3.lisp's leaves, Mesa's ir3 description).
;;;;
;;;; ir3 runs each invocation as a fiber of a wave (SIMT): an instruction is one lane's, so there is no scalar
;;;; and vector class as on the EU; every value is one 32-bit component (r0.x .. r47.w). A bool is a
;;;; component of 0 or 1 (cmps writes them; sel.b32 tests one). Reserved: r0.x .. r0.z the invocation's local
;;;; id (SP_CS_WIE_CNTL_0's LOCALIDREGID), r48.x .. r48.z the work group's id: shared registers, read here and
;;;; never written (a write reaches a later read only after (ss): src/isa/adreno/README.md, "The raw compute
;;;; dispatch"). A parameter word K is the constant c[K] (src/isa/adreno/compute.lisp loads them).
;;;;
;;;; Sources: a cat2 instruction's are a register, a constant c[K], or an 11-bit immediate (the second
;;;; source alone: a commutative form's sources swapped, else the value moved to a temporary); a cat3
;;;; instruction's are registers (its second can be nothing else; the others are moved too). A constant past
;;;; 11 bits is a mov of its 32 bits.
;;;;
;;;; Latency (Mesa's ir3_legalize.c and ir3_delay.c, kept simple): an ALU result is read three cycles after
;;;; its instruction at the soonest, a predicate (p0.x) by a branch six; nops fill the gap ((rptN)nop). A load's
;;;; or an atomic's result is read under (sy); a register a pending load, store or atomic reads is written
;;;; under (ss)(sy). Each is a scoreboard of components, in cycles.
;;;;
;;;; Control flow: a γ is sel.b32 when its arms are a few nodes without effects and it carries no state, else
;;;; br !p0.x to its else arm, a jump over it at the then arm's end, (jp) at both joins; a θ is a loop whose br
;;;; p0.x goes back while its predicate holds, (jp) at its top and after it. Its values live in one component
;;;; each from before the loop to their last use; a γ's outputs in one component written at each arm's end.
;;;; BRANCHSTACK (SP_CS_CNTL_0) is the deepest nesting.
;;;;
;;;; Memory: binding B's dword at byte address A is element A / 4 of UAV B of bindless base 0 (a descriptor of
;;;; 32-bit elements a binding: compute.lisp's ADRENO-BUFFER-DESCRIPTOR): ldib.b, stib.b, atomic.b.add (its first
;;;; source a pair: the old value's register, then the value added). A barrier is fence.g.r.w then bar, as Mesa writes a workgroup
;;;; barrier. Images are not written yet: refused (why 5).
;;;;
;;;;   (grvadreno-compile)  the graph made (roots given) -> the program's instructions in *AD-CODE*, or 0
;;;;                        (*GRVADRENO-WHY* says why); *AD-FOOTPRINT* its full registers, *AD-STACK* its
;;;;                        branch stack

(in-package :isel)

;;; ---- build time: the plans file's form

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun ad-leaf-fields-at (name fields)
    "check that ir3 leaf NAME has FIELDS ((name low high) ...) where the emitters put them"
    (let ((leaf (isa.adreno:ir3-leaf name)))
      (dolist (f fields name)
        (let ((g (find (first f) (isa.adreno:ir3-leaf-fields leaf) :key #'first :test #'string=)))
          (unless (and g (= (second g) (second f)) (= (third g) (third f)))
            (error "grvadreno: ~A's field ~A is not at ~D..~D (gen/ir3.lisp)" name (first f) (second f) (third f)))))))

  (defun ad-form-word (op)
    "the fixed word of form OP (ir3.lisp's tile) and its category: 2 a cat2 of two sources, 1 a cat2 of one,
     3 a cat3 (sources all registers), 0 a cat4 (the SFU's: one source, a register)"
    (destructuring-bind (name cond &rest more) (ir3-tile-emit op)
      (declare (ignore more))
      (let* ((leaf (isa.adreno:ir3-leaf name))
             (chain (isa.adreno::ir3-leaf-prop leaf :chain))
             (cat3 (member "#instruction-cat3" chain :test #'string=))
             (cat4 (member "#instruction-cat4" chain :test #'string=))
             (one (member "#instruction-cat2-1src" chain :test #'string=)))
        (when cat4
          (ad-leaf-fields-at name '(("DST" 32 39) ("SRC" 0 15) ("FULL" 52 52)))
          (return-from ad-form-word (list (isa.adreno:ir3-encode-ct name :full 1) 0)))
        (if cat3
            (progn (ad-leaf-fields-at name '(("DST" 32 39) ("SRC1" 0 12) ("SRC2" 47 54) ("SRC3" 16 28)))
                   (list (isa.adreno:ir3-encode-ct name) 3))
            (progn (ad-leaf-fields-at name '(("DST" 32 39) ("SRC1" 0 15) ("FULL" 52 52)))
                   (unless one (ad-leaf-fields-at name '(("SRC2" 16 31))))
                   (list (if cond
                             (isa.adreno:ir3-encode-ct name :full 1 :cond cond)
                             (isa.adreno:ir3-encode-ct name :full 1))
                         (if one 1 2)))))))

  (defun ad-commutative-p (op)
    (member (first (ir3-tile-emit op))
            '("add.u" "and.b" "or.b" "xor.b" "min.u" "max.u" "min.s" "max.s"
              "add.f" "mul.f" "min.f" "max.f")
            :test #'string=))

  (defun ad-ref-form (spec bind)
    "an operand of a plan: a leaf (BIND gives its node's form) or (:const n) -> the form of its ref"
    (cond ((integerp spec) (funcall bind spec))
          ((and (consp spec) (eq (car spec) :const)) `(logior #x100000000 ,(second spec)))
          (t (error "grvadreno: a plan of more than one form (~S): ir3.lisp's forms give none yet" spec))))

  (defun ad-emit-call (plan x bind)
    (destructuring-bind (word cat) (ad-form-word (first plan))
      (destructuring-bind (name cond fl negs) (ir3-tile-emit (first plan))
        (declare (ignore name cond))
        (let ((refs (mapcar (lambda (s) (ad-ref-form s bind)) (rest plan))))
          `(ad-form ,word ,(+ cat (* 4 fl) (* 8 negs)) ,(if (ad-commutative-p (first plan)) 1 0) ,x ,(or (first refs) 0)
                    ,(or (second refs) 0) ,(or (third refs) 0))))))

  nil)

(defconstant +grvadreno-expand-slot+ (grv-reserve-expand-slot :adreno))
(declaim (type (simple-array (unsigned-byte 8) (256)) *grvadreno-expanded*))
(defvar *grvadreno-expanded* (make-array 256 :element-type '(unsigned-byte 8) :initial-element 0)
  "the kinds the Adreno back end expands")

(defmacro define-grvadreno-plans (host kinds fusions &optional expand)
  "the back end's switches from grvrules.lisp's plans (the file cmake/grvadreno.lisp writes); EXPAND the kinds of
   no form that grvexp.lisp expands (division, popcnt, clz); a kind of no plan and no expansion has no form here
   (the back end's own: mul; else refused)"
  (declare (ignore host))
  `(progn
     (grv-populate-backend-tables *grvadreno-expanded* :adreno ,kinds ,expand :extra-var isa.adreno:*adreno-grv-own-costs*)
     (defun grvadreno-emit-kind (x)
       "node X by its kind's form -> 1, or 0: no form"
       (declare (type u32 x))
       (let ((k (aref *grv-kind* x)))
         (declare (type u32 k))
         (cond ,@(loop for (name cost plan) in kinds
                       when plan
                         collect `((= k ,(grv-kind-number name))
                                   ,(ad-emit-call plan 'x (lambda (n) `(grv-arg-of x ,n)))
                                   1))
               (t 0))))
     (define-grv-fuse-switches grvadreno ,fusions ad-emit-call)))

;;; ---- the run time's state

(defconstant +ad-max-instr+ 8192 "the program's words at most")
(defconstant +ad-comps+ 192 "r0.x .. r47.w")
(defconstant +ad-p0+ #xf8 "p0.x")
(defconstant +ad-wgid+ #xc0 "r48.x: the work group's id")

(declaim (type (simple-array (unsigned-byte 32) (65536)) *ad-reg* *ad-cb-comp* *ad-out-reg*)
         (type (simple-array (unsigned-byte 32) (64)) *ad-out-cnt*)
         (type (simple-array (unsigned-byte 32) (4096)) *ad-sc-nodes* *ad-sc-out* *ad-sc-indeg* *ad-sc-ready*
               *ad-sc-head* *ad-sc-next* *ad-sc-to*)
         (type (simple-array (unsigned-byte 8) (4096)) *ad-sc-done*)
         (type (simple-array (unsigned-byte 8) (256)) *ad-slot* *ad-sy* *ad-war-sy* *ad-war-ss* *ad-ss*)
         (type (simple-array (unsigned-byte 32) (256)) *ad-ready* *ad-ready-far*)
         (type (simple-array (unsigned-byte 32) (1024)) *ad-act*)
         (type (simple-array (unsigned-byte 64) (8192)) *ad-code*)
         (type (simple-array (unsigned-byte 32) (64)) *ad-tmps*)
         (type u32 *ad-mode* *ad-p* *ad-pc* *ad-cycle* *ad-nact* *ad-why* *ad-flags* *ad-depth* *ad-stack*
               *ad-footprint* *ad-maxcomp*))
(defvar *ad-reg* (make-array 65536 :element-type '(unsigned-byte 32) :initial-element 0) "a value's component")
(defvar *ad-cb-comp* (make-array 65536 :element-type '(unsigned-byte 32) :initial-element 0)
  "a constant-indexed cbank node's c[K] component")
(defvar *ad-out-reg* (make-array 65536 :element-type '(unsigned-byte 32) :initial-element #xFFFFFFFF)
  "coalesced fragment output component for a single-use node, or +GRV-NONE+")
(defvar *ad-out-cnt* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0)
  "number of live output nodes targeting each fragment output component 0..63")
(defvar *ad-sc-nodes* (make-array 4096 :element-type '(unsigned-byte 32) :initial-element 0)
  "pure-run scheduler: input node ids")
(defvar *ad-sc-out* (make-array 4096 :element-type '(unsigned-byte 32) :initial-element 0)
  "pure-run scheduler: scheduled node ids")
(defvar *ad-sc-indeg* (make-array 4096 :element-type '(unsigned-byte 32) :initial-element 0)
  "pure-run scheduler: remaining in-run operand count per slot")
(defvar *ad-sc-ready* (make-array 4096 :element-type '(unsigned-byte 32) :initial-element 0)
  "pure-run scheduler: earliest zero-stall cycle per slot")
(defvar *ad-sc-head* (make-array 4096 :element-type '(unsigned-byte 32) :initial-element #xFFFFFFFF)
  "pure-run scheduler: adjacency list head per slot")
(defvar *ad-sc-next* (make-array 4096 :element-type '(unsigned-byte 32) :initial-element #xFFFFFFFF)
  "pure-run scheduler: adjacency list next edge")
(defvar *ad-sc-to* (make-array 4096 :element-type '(unsigned-byte 32) :initial-element 0)
  "pure-run scheduler: adjacency list consumer slot")
(defvar *ad-sc-done* (make-array 4096 :element-type '(unsigned-byte 8) :initial-element 0)
  "pure-run scheduler: 1 once slot is scheduled")
(defvar *ad-slot* (make-array 256 :element-type '(unsigned-byte 8) :initial-element 0) "1: the component is taken")
(defvar *ad-sy* (make-array 256 :element-type '(unsigned-byte 8) :initial-element 0) "1: a pending load/tex writes it")
(defvar *ad-war-sy* (make-array 256 :element-type '(unsigned-byte 8) :initial-element 0) "1: a pending cat5/cat6 op reads it")
(defvar *ad-war-ss* (make-array 256 :element-type '(unsigned-byte 8) :initial-element 0) "1: a pending cat4 SFU op reads it")
(defvar *ad-ss* (make-array 256 :element-type '(unsigned-byte 8) :initial-element 0) "1: a pending SFU op (cat4) writes it")
(defvar *ad-ready* (make-array 256 :element-type '(unsigned-byte 32) :initial-element 0) "cycle readable by ALU")
(defvar *ad-ready-far* (make-array 256 :element-type '(unsigned-byte 32) :initial-element 0) "cycle readable by cat4/5/6")
(defvar *ad-act* (make-array 1024 :element-type '(unsigned-byte 32) :initial-element 0) "the values in components")
(defvar *ad-code* (make-array 8192 :element-type '(unsigned-byte 64) :initial-element 0) "the program's words")
(defvar *ad-tmps* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0)
  "a θ's next values that alias another carried output, copied first")
(defparameter *ad-mode* 0 "0 the walk that numbers, 1 the walk that writes")
(defparameter *ad-p* 0 "the position")
(defparameter *ad-pc* 0 "the next instruction")
(defparameter *ad-cycle* 0 "the next instruction's cycle")
(defparameter *ad-nact* 0)
(defparameter *ad-flags* 0 "the sync flags the next instruction takes: 1 (sy), 2 (ss), 4 (jp)")
(defparameter *ad-depth* 0)
(defparameter *ad-stack* 0 "the deepest nesting of branches")
(defparameter *ad-footprint* 1 "full registers the program uses")
(defparameter *ad-maxcomp* 2)
(defparameter *ad-why* 0 "0, or why the graph was not lowered: 1 a kind with no form, 2 registers, 3 the program's
  size, 4 the graph's capacity, 5 a node kind the back end does not take, 6 a graphics stage's kind in a compute program (or an output slot past the counted), 7 a constant bank's word at a computed index (or past the constants), 8 a sample the stage does not take, 9 an input the draw does not give (*AD-INLOC*)")
(defparameter *grvadreno-why* 0)
(defparameter *grvadreno-why-kind* 0 "why 1, 6, 7, 8 or 9: the kind of the node refused")

;; a work group of 64 invocations (src/isa/adreno/compute.lisp's dispatch)
(setq *grv-group-log2* 6)

(defun ad-refuse (why) (declare (type u32 why)) (when (= *ad-why* 0) (setq *ad-why* why)) nil)

(defun ad-refuse-kind (x why)
  "AD-REFUSE of WHY, node X's kind kept for the saying (*GRVADRENO-WHY-KIND*)"
  (declare (type u32 x why))
  (when (= *ad-why* 0) (setq *grvadreno-why-kind* (aref *grv-kind* x)))
  (ad-refuse why))

(defmacro ad-k (name) `(grv-kind ,name))

;;; ---- components (outputs, aliases, and fusions are shared in grvpass.lisp)

(defun ad-valued-p (x)
  "1 when node X's value takes a component of its own (not a constant, a parameter, a cbank, an id, a state; an
   atomic's tuple has one: its old value, OUT 0's alias)"
  (declare (type u32 x))
  (let ((k (aref *grv-kind* x)) (ty (aref *grv-type* x)))
    (declare (type u32 k ty))
    (if (and (/= k (ad-k "atomic-add")) (/= k (ad-k "atomic-and")) (/= k (ad-k "atomic-or"))
             (or (= k (ad-k "const")) (= k (ad-k "param")) (= k (ad-k "cbank"))
                 (= k (ad-k "group-id")) (= k (ad-k "local-id"))
                 (= k (ad-k "arg")) (= ty +grv-state+) (= ty +grv-tuple+)))
        0 1)))

(defun ad-free-expired ()
  (let ((j 0))
    (declare (type u32 j))
    (dotimes (i *ad-nact*)
      (let ((x (aref *ad-act* i)))
        (declare (type u32 x))
        (if (< (aref *grv-p-end* x) *ad-p*)
            (setf (aref *ad-slot* (aref *ad-reg* x)) 0)
            (progn (setf (aref *ad-act* j) x) (setq j (+ j 1))))))
    (setq *ad-nact* j))
  nil)

(defun ad-alloc ()
  "a free component, from r0.w -> it, or +GRV-NONE+"
  (let ((c 3))
    (declare (type u32 c))
    (loop
      (when (>= c +ad-comps+) (return +grv-none+))
      (when (= (aref *ad-slot* c) 0)
        (setf (aref *ad-slot* c) 1)
        (when (> c *ad-maxcomp*) (setq *ad-maxcomp* c))
        (return c))
      (setq c (+ c 1)))))

(defun ad-def (x)
  "value X made here: its position (walk 0), its component (walk 1)"
  (declare (type u32 x))
  (if (= *ad-mode* 0)
      (grv-p-def-pos x *ad-p*)
      (when (= (ad-valued-p x) 1)
        (let ((co (aref *ad-out-reg* x)))
          (declare (type u32 co))
          (if (/= co +grv-none+)
              (progn
                (setf (aref *ad-reg* x) co)
                (when (> co *ad-maxcomp*) (setq *ad-maxcomp* co)))
              (progn
                (ad-free-expired)
                (let ((c (ad-alloc)))
                  (declare (type u32 c))
                  (if (or (= c +grv-none+) (>= *ad-nact* 1024))
                      (ad-refuse 2)
                      (setf (aref *ad-reg* x) c (aref *ad-act* *ad-nact*) x *ad-nact* (+ *ad-nact* 1)))))))))
  nil)

(defun ad-use (x)
  (declare (type u32 x))
  (when (= *ad-mode* 0) (grv-p-use-pos x *ad-p*))
  nil)

(defun ad-temp ()
  "a component for one instruction (freed by AD-TEMP-FREE)"
  (let ((c (ad-alloc)))
    (declare (type u32 c))
    (when (= c +grv-none+) (ad-refuse 2) (setq c 3))
    c))

(defun ad-temp-free (c) (declare (type u32 c)) (setf (aref *ad-slot* c) 0) nil)

;;; ---- the scoreboard and the words

(defun ad-put (word)
  "WORD at *AD-PC* (walk 1) with the pending sync flags; one cycle. A cat6 word has no (ss) (its bit 44 is the
   UAV's): a pending (ss) goes on a nop before it"
  (declare (type u64 word))
  (when (and (= (ldb (byte 3 61) word) 6) (/= (logand *ad-flags* 2) 0))
    (ad-put (isa.adreno:ir3-encode "nop")))
  (when (= *ad-mode* 1)
    (if (>= *ad-pc* +ad-max-instr+)
        (ad-refuse 3)
        (setf (aref *ad-code* *ad-pc*)
              (logior word (if (/= (logand *ad-flags* 1) 0) (ash 1 60) 0) (if (/= (logand *ad-flags* 2) 0) (ash 1 44) 0)
                      (if (/= (logand *ad-flags* 4) 0) (ash 1 59) 0)))))
  (setq *ad-flags* 0 *ad-pc* (+ *ad-pc* 1) *ad-cycle* (+ *ad-cycle* 1))
  nil)

(defun ad-nops-to (cycle)
  "nops until CYCLE: (rptN)nop, eight cycles at most each"
  (declare (type u32 cycle))
  (loop
    (when (>= *ad-cycle* cycle) (return))
    (let ((n (min 8 (- cycle *ad-cycle*))))
      (declare (type u32 n))
      (ad-put (isa.adreno:ir3-encode "nop" :repeat (- n 1)))
      (setq *ad-cycle* (+ *ad-cycle* (- n 1)))))
  nil)

(defun ad-clear-sy ()
  (dotimes (i 256) (setf (aref *ad-sy* i) 0 (aref *ad-war-sy* i) 0))
  nil)

(defun ad-clear-ss ()
  (dotimes (i 256) (setf (aref *ad-ss* i) 0 (aref *ad-war-ss* i) 0))
  nil)

(defun ad-read (c)
  "component C read by the next instruction: wait for it, (sy) when a load/tex writes it, (ss) when the SFU does"
  (declare (type u32 c))
  (when (< c 256)
    (when (= (aref *ad-sy* c) 1)
      (setq *ad-flags* (logior *ad-flags* 1))
      (ad-clear-sy))
    (when (= (aref *ad-ss* c) 1)
      (setq *ad-flags* (logior *ad-flags* 2))
      (ad-clear-ss))
    (ad-nops-to (aref *ad-ready* c)))
  nil)

(defun ad-read-far (c)
  "component C read by a non-ALU instruction (cat4, cat5, cat6): Mesa's ir3_delayslots requires 6 slots after
   an ALU producer (cat1-cat3); SFU/load/tex producers sync via (ss)/(sy) and initial regs need 0 extra slots"
  (declare (type u32 c))
  (ad-read c)
  (when (< c 256) (ad-nops-to (aref *ad-ready-far* c)))
  nil)

(defun ad-write-war (c)
  "wait before overwriting component C if a pending cat5/cat6 ((sy)) or cat4 SFU ((ss)) still reads it"
  (declare (type u32 c))
  (when (< c 256)
    (when (= (aref *ad-war-sy* c) 1)
      (setq *ad-flags* (logior *ad-flags* 1))
      (ad-clear-sy))
    (when (= (aref *ad-war-ss* c) 1)
      (setq *ad-flags* (logior *ad-flags* 2))
      (ad-clear-ss)))
  nil)

(defun ad-write (c delay)
  "component C written by an ALU/interp instruction, readable DELAY cycles after by ALU and 7 cycles after by cat4/5/6"
  (declare (type u32 c delay))
  (when (< c 256)
    (ad-write-war c)
    (setf (aref *ad-ready* c) (+ *ad-cycle* delay)
          (aref *ad-ready-far* c) (+ *ad-cycle* (max delay 7))))
  nil)

(defun ad-write-async (c)
  "component C written by a cat4 SFU, cat5 tex/deriv, or cat6 load/atomic (synced via (ss)/(sy), no extra ALU delay)"
  (declare (type u32 c))
  (when (< c 256)
    (ad-write-war c)
    (setf (aref *ad-ready* c) (+ *ad-cycle* 1)
          (aref *ad-ready-far* c) 0))
  nil)

;;; ---- operands

(defun ad-imm-ref-p (ref)
  "1 when REF is an immediate: a constant node or a value (bit 32)"
  (declare (type u64 ref))
  (cond ((>= ref #x200000000) 0)
        ((or (>= ref #x100000000) (grv-const-p (wrap 32 ref))) 1)
        (t 0)))

(defun ad-imm-value (ref)
  (declare (type u64 ref))
  (if (>= ref #x100000000) (wrap 32 ref) (grv-imm-of (wrap 32 ref))))

(defun ad-imm11-p (v)
  "1 when V (32 bits) is an 11-bit signed immediate"
  (declare (type u32 v))
  (if (or (< v 1024) (>= v #xFFFFFC00)) 1 0))

(defun ad-comp-of (ref)
  "REF's register component (a value's, an id's), or +GRV-NONE+ (a constant, a parameter, a cbank)"
  (declare (type u64 ref))
  (if (>= ref #x200000000)
      (wrap 32 ref)
      (let* ((x (aref *grv-p-alias* (wrap 32 ref))) (k (aref *grv-kind* x)))
        (declare (type u32 x k))
        (cond ((= k (ad-k "local-id")) (min 2 (grv-imm-of x)))
              ((= k (ad-k "group-id")) (+ +ad-wgid+ (min 2 (grv-imm-of x))))
              ((or (= k (ad-k "const")) (= k (ad-k "param")) (= k (ad-k "cbank"))) +grv-none+)
              (t (aref *ad-reg* x))))))

(defun ad-const-ref-p (ref)
  "1 when REF lives in constant file c[K]: a dispatch parameter or a constant-indexed cbank word"
  (declare (type u64 ref))
  (if (< ref #x100000000)
      (let ((k (aref *grv-kind* (aref *grv-p-alias* (wrap 32 ref)))))
        (declare (type u32 k))
        (if (or (= k (ad-k "param")) (= k (ad-k "cbank"))) 1 0))
      0))

(defun ad-const-slot (ref)
  "the c[K] component number of constant-file REF (param or cbank)"
  (declare (type u64 ref))
  (let* ((x (aref *grv-p-alias* (wrap 32 ref))) (k (aref *grv-kind* x)))
    (declare (type u32 x k))
    (if (= k (ad-k "cbank")) (aref *ad-cb-comp* x) (grv-imm-of x))))

(defun ad-mov-to (c ref)
  "component C := REF (an immediate, a parameter/cbank or a register)"
  (declare (type u32 c) (type u64 ref))
  (cond ((= (ad-imm-ref-p ref) 1)
         (ad-write c 4)
         (ad-put (isa.adreno:ir3-encode "mov-immed" :src_type 3 :dst_type 3 :dst c :src (ad-imm-value ref))))
        ((= (ad-const-ref-p ref) 1)
         (ad-write c 4)
         (ad-put (isa.adreno:ir3-encode "mov-const" :src_type 3 :dst_type 3 :dst c :src (ad-const-slot ref))))
        (t (let ((s (ad-comp-of ref)))
             (declare (type u32 s))
             (ad-read s)
             (ad-write c 4)
             (ad-put (isa.adreno:ir3-encode "mov-gpr" :src_type 3 :dst_type 3 :dst c :src s)))))
  nil)

(defun ad-src16 (ref imm-ok)
  "the 16-bit #multisrc of REF for a cat2 source: a register, c[K], or (IMM-OK 1) an 11-bit immediate; the caller
   moved anything else to a register. Its read waited for"
  (declare (type u64 ref) (type u32 imm-ok))
  (cond ((and (= imm-ok 1) (= (ad-imm-ref-p ref) 1))
         (isa.adreno:ir3-encode "#mulitsrc-immed" :immed (ad-imm-value ref)))
        ((= (ad-const-ref-p ref) 1)
         (isa.adreno:ir3-encode "#multisrc-const" :src (ad-const-slot ref)))
        (t (let ((c (ad-comp-of ref)))
             (declare (type u32 c))
             (ad-read c)
             (isa.adreno:ir3-encode "#multisrc-gpr" :src c)))))

(defun ad-cat3-src (ref)
  "the 13-bit #cat3-src of REF: c[K] (constant file) or GPR (its read waited for)"
  (declare (type u64 ref))
  (if (= (ad-const-ref-p ref) 1)
      (let ((slot (ad-const-slot ref)))
        (declare (type u32 slot))
        (isa.adreno:ir3-encode "#cat3-src-const-or-immed" :const (ash slot -2) :swiz (logand slot 3)))
      (let ((c (ad-comp-of ref)))
        (declare (type u32 c))
        (ad-read c)
        (isa.adreno:ir3-encode "#cat3-src-gpr" :src c))))

(defun ad-in-reg (ref)
  "REF as a register: itself, or a temporary it was moved to (bit 33)"
  (declare (type u64 ref))
  (if (and (< ref #x200000000) (or (= (ad-imm-ref-p ref) 1) (= (ad-const-ref-p ref) 1)))
      (let ((t0 (ad-temp)))
        (declare (type u32 t0))
        (ad-mov-to t0 ref)
        (logior #x200000000 t0))
      ref))

(defun ad-free-tmp (ref old)
  (declare (type u64 ref old))
  (unless (= ref old) (ad-temp-free (wrap 32 ref)))
  nil)

(defun ad-dst (x)
  "node X's component"
  (declare (type u32 x))
  (aref *ad-reg* (aref *grv-p-alias* x)))

(defun ad-sfu (word d c)
  "component D := the SFU's (cat4) WORD of component C: C read as by a non-ALU instruction (6 slots after an ALU result), D
   read under (ss), and C not written again before an (ss) either (the SFU may read it late)"
  (declare (type u64 word) (type u32 d c))
  (ad-read-far c)
  (ad-write-async d)
  (ad-put (logior word (ash d 32) (isa.adreno:ir3-encode "#multisrc-gpr" :src c)))
  (when (< d 256) (setf (aref *ad-ss* d) 1))
  (when (< c 256) (setf (aref *ad-war-ss* c) 1))
  nil)

(defun ad-mulf (d c src)
  "component D := component C times the cat2 source SRC, whose read was waited for"
  (declare (type u32 d c) (type u64 src))
  (ad-read c)
  (ad-write d 4)
  (ad-put (isa.adreno:ir3-encode "mul.f" :full 1 :dst d :src1 (isa.adreno:ir3-encode "#multisrc-gpr" :src c) :src2 src))
  nil)

(defun ad-form (word kind comm x r0 r1 r2)
  "node X by an ir3 form: its fixed WORD; KIND its category (bits 0-1: 2 a cat2 of two sources, 1 of one, 3 a
   cat3, 0 a cat4), bit 2 a float form (no immediate: ir3 reads one as no f32), bits 3-5 its sources' (neg); COMM 1 when its
   sources commute, the operands R0 R1 R2"
  (declare (type u64 word r0 r1 r2) (type u32 kind comm x))
  (let ((d (ad-dst x)) (cat (logand kind 3)) (fl (logand (ash kind -2) 1)) (negs (ash kind -3)))
    (declare (type u32 d cat fl negs))
    (cond
      ((= cat 0)
       (let ((a (ad-in-reg r0)))
         (declare (type u64 a))
         (ad-sfu word d (ad-comp-of a))
         (ad-free-tmp a r0)))
      ((= cat 3)
       ;; cat3: SRC2 must be a GPR; at most one of SRC1 and SRC3 may read c[K] directly
       (let* ((a-c (if (and (= (ad-const-ref-p r0) 1) (< (ad-const-slot r0) 2048)) 1 0))
              (c-c (if (and (= a-c 0) (= (ad-const-ref-p r2) 1) (< (ad-const-slot r2) 2048)) 1 0))
              (a (if (= a-c 1) r0 (ad-in-reg r0)))
              (b (ad-in-reg r1))
              (c (if (= c-c 1) r2 (ad-in-reg r2))))
         (declare (type u32 a-c c-c) (type u64 a b c))
         (let ((s1 (ad-cat3-src a)) (cb (ad-comp-of b)) (s3 (ad-cat3-src c)))
           (declare (type u64 s1 s3) (type u32 cb))
           (ad-read cb)
           (ad-write d 4)
           (ad-put (logior word (ash d 32) s1 (ash cb 47) (ash s3 16)
                           (if (/= (logand negs 1) 0) (ash 1 14) 0) (if (/= (logand negs 2) 0) (ash 1 30) 0)
                           (if (/= (logand negs 4) 0) (ash 1 31) 0))))
         (ad-free-tmp c r2) (ad-free-tmp b r1) (ad-free-tmp a r0)))
      ((= cat 1)
       (let* ((a (if (= (ad-imm-ref-p r0) 1) (ad-in-reg r0) r0))
              (s (logior (ad-src16 a 0) (if (/= (logand negs 1) 0) (ash 1 14) 0))))
         (declare (type u64 a s))
         (ad-write d 4)
         (ad-put (logior word (ash d 32) s))
         (ad-free-tmp a r0)))
      (t
       (let ((a r0) (b r1))
         (declare (type u64 a b))
         ;; an immediate or constant-file source only second where commutative; at most one non-GPR source in cat2
         (when (and (= comm 1) (= (ad-imm-ref-p b) 0) (= (ad-const-ref-p b) 0)
                    (or (= (ad-imm-ref-p a) 1) (= (ad-const-ref-p a) 1)))
           (setq a r1 b r0))
         (let* ((ta (if (= (ad-imm-ref-p a) 1) (ad-in-reg a) a))
                (tb (if (and (= (ad-imm-ref-p b) 1) (or (= fl 1) (= (ad-imm11-p (ad-imm-value b)) 0))) (ad-in-reg b) b)))
           (declare (type u64 ta tb))
           ;; ir3 cat2 allows at most one constant-file source per instruction (const + imm is valid)
           (when (and (= (ad-const-ref-p ta) 1) (= (ad-const-ref-p tb) 1))
             (setq ta (ad-in-reg ta)))
           (let ((s1 (logior (ad-src16 ta 0) (if (/= (logand negs 1) 0) (ash 1 14) 0)))
                 (s2 (logior (ad-src16 tb (- 1 fl)) (if (/= (logand negs 2) 0) (ash 1 14) 0))))
             (declare (type u64 s1 s2))
             (ad-write d 4)
             (ad-put (logior word (ash d 32) s1 (ash s2 16))))
           (ad-free-tmp tb b) (ad-free-tmp ta a))))))
  nil)

(defun ad-cov (x src-type dst-type round)
  "node X := native 1-instruction cat1 cov from SRC-TYPE to DST-TYPE with ROUND (0 rtz, 1 rte)"
  (declare (type u32 x src-type dst-type round))
  (let* ((a (grv-arg-of x 0)) (d (ad-dst x)))
    (declare (type u32 a d))
    (if (= (ad-const-ref-p a) 1)
        (progn
          (ad-write d 4)
          (ad-put (isa.adreno:ir3-encode "mov-const" :src_type src-type :dst_type dst-type
                                         :round round :dst d :src (ad-const-slot a))))
        (let* ((ra (ad-in-reg a)) (ca (ad-comp-of ra)))
          (declare (type u64 ra) (type u32 ca))
          (ad-read ca)
          (ad-write d 4)
          (ad-put (isa.adreno:ir3-encode "mov-gpr" :src_type src-type :dst_type dst-type
                                         :round round :dst d :src ca))
          (ad-free-tmp ra a))))
  nil)

(defun ad-clz (x a)
  "node X := clz(A) via native clz.b + min.u d, d, 32 (2 instructions, exact for all 2^32 values)"
  (declare (type u32 x) (type u64 a))
  (let* ((ta (if (= (ad-imm-ref-p a) 1) (ad-in-reg a) a))
         (s (ad-src16 ta 0)) (d (ad-dst x)))
    (declare (type u64 ta s) (type u32 d))
    (ad-write d 4)
    (ad-put (isa.adreno:ir3-encode "clz.b" :full 1 :dst d :src1 s))
    (ad-free-tmp ta a)
    (ad-read d)
    (ad-write d 4)
    (ad-put (isa.adreno:ir3-encode "min.u" :full 1 :dst d
                                   :src1 (isa.adreno:ir3-encode "#multisrc-gpr" :src d)
                                   :src2 (isa.adreno:ir3-encode "#mulitsrc-immed" :immed 32))))
  nil)

(defun ad-funpack-unorm8 (x a)
  "node X := (u2f (a & 255)) * (1.0f / 255.0f): 4 instructions instead of 3,260-instr software fdiv"
  (declare (type u32 x) (type u64 a))
  (let* ((ta (if (= (ad-imm-ref-p a) 1) (ad-in-reg a) a))
         (s (ad-src16 ta 0)) (d (ad-dst x)) (t0 (ad-temp)))
    (declare (type u64 ta s) (type u32 d t0))
    (ad-write d 4)
    (ad-put (isa.adreno:ir3-encode "and.b" :full 1 :dst d :src1 s
                                   :src2 (isa.adreno:ir3-encode "#mulitsrc-immed" :immed 255)))
    (ad-free-tmp ta a)
    (ad-mov-to t0 #x13B808081)
    (ad-read d)
    (ad-write d 4)
    (ad-put (isa.adreno:ir3-encode "mov-gpr" :src_type 3 :dst_type 1 :round 1 :dst d :src d))
    (ad-read t0)
    (ad-mulf d d (isa.adreno:ir3-encode "#multisrc-gpr" :src t0))
    (ad-temp-free t0))
  nil)

(defun ad-fpow (x a b)
  "node X := A^B as exp2(B * log2(A)) on the hardware SFU (3 instructions, :approx-ok)"
  (declare (type u32 x) (type u64 a b))
  (let* ((ra (ad-in-reg a)) (ca (ad-comp-of ra)) (tb (if (= (ad-imm-ref-p b) 1) (ad-in-reg b) b))
         (d (ad-dst x)) (t0 (ad-temp)) (t1 (ad-temp)))
    (declare (type u64 ra tb) (type u32 ca d t0 t1))
    (ad-sfu (isa.adreno:ir3-encode "log2" :full 1) t0 ca)
    (ad-mulf t1 t0 (ad-src16 tb 0))
    (ad-sfu (isa.adreno:ir3-encode "exp2" :full 1) d t1)
    (ad-temp-free t1) (ad-temp-free t0)
    (ad-free-tmp tb b) (ad-free-tmp ra a))
  nil)

(defun ad-half (x k)
  "node X of kind K, f2h, h2f or fquant16, by two cat1 covs through a half register (Mesa's f2f16_rtne: (even)):
   f2h f32 to f16 then u16 to u32 (the bits, zero-extended), h2f u32 to u16 (the low bits) then f16 to f32, fquant16
   f32 to f16 to f32. The half register is the temporary's (merged registers: half number 2c shares full component
   c, ir3_ra.h), both covs on the same one, whichever half it is"
  (declare (type u32 x k))
  (let* ((a (grv-arg-of x 0)) (ra (ad-in-reg a)) (ca (ad-comp-of ra)) (d (ad-dst x)) (t0 (ad-temp)) (h (* 2 t0))
         (h2f (if (= k (ad-k "h2f")) 1 0)) (f2h (if (= k (ad-k "f2h")) 1 0)))
    (declare (type u64 ra) (type u32 a ca d t0 h h2f f2h))
    (if (>= h 256)
        (ad-refuse 2)
        (progn
          (ad-read ca)
          (ad-write t0 4)
          ;; types: f16 0, f32 1, u16 2, u32 3 (instr-a3xx.h)
          (ad-put (isa.adreno:ir3-encode "mov-gpr" :src_type (if (= h2f 1) 3 1) :dst_type (if (= h2f 1) 2 0)
                                         :round (if (= h2f 1) 0 1) :dst h :src ca))
          (ad-read t0)
          (ad-write d 4)
          (ad-put (isa.adreno:ir3-encode "mov-gpr" :src_type (if (= f2h 1) 2 0) :dst_type (if (= f2h 1) 3 1)
                                         :dst d :src h))))
    (ad-temp-free t0)
    (ad-free-tmp ra a))
  nil)

(defun ad-fdiv (x a b)
  "node X := A / B as the GPU computes it: the SFU's rcp of B, times A (fdiv's :approx-ok, the Adreno's draws native)"
  (declare (type u32 x) (type u64 a b))
  (let* ((ta (if (= (ad-imm-ref-p a) 1) (ad-in-reg a) a))
         (rb (ad-in-reg b)) (d (ad-dst x)) (t0 (ad-temp)))
    (declare (type u64 ta rb) (type u32 d t0))
    (ad-sfu (isa.adreno:ir3-encode "rcp" :full 1) t0 (ad-comp-of rb))
    (ad-mulf d t0 (ad-src16 ta 0))
    (ad-temp-free t0) (ad-free-tmp rb b) (ad-free-tmp ta a))
  nil)

(defun ad-mul (x a b)
  "node X := A * B, 32 bits: mull.u, then madsh.m16 twice (Mesa's ir3_nir_imul.py: the low halves' product,
   each cross product's low half shifted up 16)"
  (declare (type u32 x) (type u64 a b))
  (let* ((ra (ad-in-reg a)) (rb (ad-in-reg b)) (ca (ad-comp-of ra)) (cb (ad-comp-of rb)) (d (ad-dst x)) (t0 (ad-temp)))
    (declare (type u64 ra rb) (type u32 ca cb d t0))
    (ad-read ca) (ad-read cb)
    (ad-write t0 4)
    (ad-put (isa.adreno:ir3-encode "mull.u" :full 1 :dst t0 :src1 (isa.adreno:ir3-encode "#multisrc-gpr" :src ca)
                        :src2 (isa.adreno:ir3-encode "#multisrc-gpr" :src cb)))
    (ad-read t0)
    (ad-write t0 4)
    (ad-put (isa.adreno:ir3-encode "madsh.m16" :dst t0 :src1 (isa.adreno:ir3-encode "#cat3-src-gpr" :src ca) :src2 cb
                        :src3 (isa.adreno:ir3-encode "#cat3-src-gpr" :src t0)))
    (ad-read t0)
    (ad-write d 4)
    (ad-put (isa.adreno:ir3-encode "madsh.m16" :dst d :src1 (isa.adreno:ir3-encode "#cat3-src-gpr" :src cb) :src2 ca
                        :src3 (isa.adreno:ir3-encode "#cat3-src-gpr" :src t0)))
    (ad-temp-free t0)
    (ad-free-tmp rb b) (ad-free-tmp ra a))
  nil)

(defun ad-pred (c inv)
  "p0.x := bool C is 1 (INV 1: is 0), ready for a branch"
  (declare (type u64 c) (type u32 inv))
  (let* ((rc (ad-in-reg c)) (s (ad-src16 rc 0)))
    (declare (type u64 rc s))
    (ad-write +ad-p0+ 7)
    (ad-put (isa.adreno:ir3-encode "cmps.u" :full 1 :cond (if (= inv 1) 4 5) :dst +ad-p0+ :src1 s
                        :src2 (isa.adreno:ir3-encode "#mulitsrc-immed" :immed 0)))
    (ad-read +ad-p0+)
    (ad-free-tmp rc c))
  nil)

;;; ---- memory: element A / 4 of UAV B of bindless base 0

(defun ad-index (a)
  "a temporary := byte address A / 4 -> it"
  (declare (type u64 a))
  (let ((t0 (ad-temp)))
    (declare (type u32 t0))
    (if (= (ad-imm-ref-p a) 1)
        (ad-mov-to t0 (logior #x100000000 (ash (ad-imm-value a) -2)))
        (let ((s (ad-src16 a 0)))
          (declare (type u64 s))
          (ad-write t0 4)
          (ad-put (isa.adreno:ir3-encode "shr.b" :full 1 :dst t0 :src1 s :src2 (isa.adreno:ir3-encode "#mulitsrc-immed" :immed 2)))))
    (ad-read-far t0)
    t0))

(defun ad-mem-pending (c)
  "component C read by a cat5/cat6 memory op now issued: written again only under (sy)"
  (declare (type u32 c))
  (when (< c 256) (setf (aref *ad-war-sy* c) 1))
  nil)

(defun ad-load (x)
  (declare (type u32 x))
  (let ((t0 (ad-index (grv-arg-of x 1))) (d (ad-dst x)))
    (declare (type u32 t0 d))
    (ad-write-async d)
    (ad-put (isa.adreno:ir3-encode "ldib.b" :type 3 :src1 d :src2 t0 :bindless 1 :base 0 :uav (logand (grv-imm-of x) #xFF)))
    (setf (aref *ad-sy* d) 1)
    (ad-mem-pending t0)
    (ad-temp-free t0))
  nil)

(defun ad-store (x)
  (declare (type u32 x))
  (let* ((t0 (ad-index (grv-arg-of x 1))) (v (ad-in-reg (grv-arg-of x 2))) (cv (ad-comp-of v)))
    (declare (type u32 t0 cv) (type u64 v))
    (ad-read-far cv)
    (ad-put (isa.adreno:ir3-encode "stib.b" :type 3 :src1 cv :src2 t0 :bindless 1 :base 0 :uav (logand (grv-imm-of x) #xFF)))
    (ad-mem-pending t0) (ad-mem-pending cv)
    (ad-free-tmp v (grv-arg-of x 2))
    (ad-temp-free t0))
  nil)

(defun ad-alloc-pair ()
  "two free components in a row (a register's .x .y, or any neighbours) -> the first"
  (let ((c 3))
    (declare (type u32 c))
    (loop
      (when (>= (+ c 1) +ad-comps+) (ad-refuse 2) (return 3))
      (when (and (= (aref *ad-slot* c) 0) (= (aref *ad-slot* (+ c 1)) 0))
        (setf (aref *ad-slot* c) 1 (aref *ad-slot* (+ c 1)) 1)
        (when (> (+ c 1) *ad-maxcomp*) (setq *ad-maxcomp* (+ c 1)))
        (return c))
      (setq c (+ c 1)))))

(defun ad-alloc-run (n)
  "N free components in a row -> the first, or +GRV-NONE+ (why 2)"
  (declare (type u32 n))
  (let ((c 3))
    (declare (type u32 c))
    (loop
      (when (> (+ c n) +ad-comps+) (ad-refuse 2) (return +grv-none+))
      (let ((free 1))
        (declare (type u32 free))
        (dotimes (i n) (unless (= (aref *ad-slot* (+ c i)) 0) (setq free 0)))
        (when (= free 1)
          (dotimes (i n) (setf (aref *ad-slot* (+ c i)) 1))
          (when (> (+ c n -1) *ad-maxcomp*) (setq *ad-maxcomp* (+ c n -1)))
          (return c)))
      (setq c (+ c 1)))))

(defun ad-atomic (x op)
  "X := each lane's old dword at its address, V combined by OP (0 add, 1 and, 2 or). Its first source is a pair
   (Mesa's emit_intrinsic_atomic_ssbo): .x the old value's register, .y the operand"
  (declare (type u32 x op))
  (let* ((n (- (aref *grv-nargs* x) 2)) (t0 (ad-index (grv-arg-of x n))) (p (ad-alloc-pair)) (d (ad-dst x))
         (uav (logand (grv-imm-of x) #xFF)))
    (declare (type u32 n t0 p d uav))
    (ad-mov-to (+ p 1) (grv-arg-of x (+ n 1)))
    (ad-read-far (+ p 1))
    (ad-write-async p)
    (ad-put (cond ((= op 1) (isa.adreno:ir3-encode "atomic.b.and" :type 3 :src1 p :src2 t0 :bindless 1 :base 0 :uav uav))
                  ((= op 2) (isa.adreno:ir3-encode "atomic.b.or" :type 3 :src1 p :src2 t0 :bindless 1 :base 0 :uav uav))
                  (t (isa.adreno:ir3-encode "atomic.b.add" :type 3 :src1 p :src2 t0 :bindless 1 :base 0 :uav uav))))
    (setf (aref *ad-sy* p) 1)
    (ad-mem-pending t0) (ad-mem-pending p) (ad-mem-pending (+ p 1))
    (ad-mov-to d (logior #x200000000 p))
    (ad-temp-free p) (ad-temp-free (+ p 1))
    (ad-temp-free t0))
  nil)

(defun ad-barrier ()
  "the work group's barrier: its memory fence, then bar, as Mesa writes it"
  (setq *ad-flags* (logior *ad-flags* 3))
  (ad-clear-sy)
  (ad-clear-ss)
  (ad-put (isa.adreno:ir3-encode "fence" :g 1 :r 1 :w 1))
  (ad-put (isa.adreno:ir3-encode "bar"))
  nil)

;;; ---- branches

(defun ad-branch (inv)
  "br !p0.x (INV 1) or br p0.x, its target patched later -> its index"
  (declare (type u32 inv))
  (let ((k *ad-pc*))
    (declare (type u32 k))
    (ad-put (isa.adreno:ir3-encode "br" :inv1 inv :comp1 0 :immed 0))
    k))

(defun ad-jump ()
  (let ((k *ad-pc*))
    (declare (type u32 k))
    (ad-put (isa.adreno:ir3-encode "jump" :immed 0))
    k))

(defun ad-patch (k target)
  "branch K's offset: TARGET - K instructions"
  (declare (type u32 k target))
  (when (and (= *ad-mode* 1) (< k +ad-max-instr+))
    (setf (aref *ad-code* k) (logior (logand (aref *ad-code* k) #xFFFFFFFF00000000) (wrap 32 (- target k)))))
  nil)

(defun ad-join ()
  "the next instruction is a join: (jp); every value is waited for (the paths' scoreboards differ)"
  (let ((m 0))
    (declare (type u32 m))
    (dotimes (c 256) (setq m (max m (aref *ad-ready* c))))
    (ad-nops-to m))
  (setq *ad-flags* (logior *ad-flags* 7))
  (ad-clear-sy)
  (ad-clear-ss)
  nil)

(defun ad-end-sync ()
  "drain only genuinely pending sync flags before end (no spurious (jp) or empty (sy)/(ss) stalls)"
  (let ((m 0) (sy 0) (ss 0))
    (declare (type u32 m sy ss))
    (dotimes (c 256)
      (setq m (max m (aref *ad-ready* c)))
      (when (or (= (aref *ad-sy* c) 1) (= (aref *ad-war-sy* c) 1)) (setq sy 1))
      (when (or (= (aref *ad-ss* c) 1) (= (aref *ad-war-ss* c) 1)) (setq ss 1)))
    (ad-nops-to m)
    (when (= sy 1) (setq *ad-flags* (logior *ad-flags* 1)))
    (when (= ss 1) (setq *ad-flags* (logior *ad-flags* 2))))
  (ad-clear-sy)
  (ad-clear-ss)
  nil)

;;; ---- the walk

(defun ad-pure-sched-p (x)
  "1 when node X is a pure ALU/float/SFU/conv value node safe to reorder within a basic-block run"
  (declare (type u32 x))
  (let ((k (aref *grv-kind* x)))
    (declare (type u32 k))
    (if (or (= k (ad-k "gamma")) (= k (ad-k "theta")) (= k (ad-k "load")) (= k (ad-k "store"))
            (= k (ad-k "atomic-add")) (= k (ad-k "atomic-and")) (= k (ad-k "atomic-or"))
            (= k (ad-k "barrier")) (= k (ad-k "kill")) (= k (ad-k "sample")) (= k (ad-k "output"))
            (= k (ad-k "ddx")) (= k (ad-k "ddy")) (= k (ad-k "image-load")) (= k (ad-k "image-store"))
            (= k (ad-k "input")) (= k (ad-k "cbank")) (= k (ad-k "out")) (= k (ad-k "arg"))
            (= k (ad-k "join")) (= k (ad-k "state0")) (= k (ad-k "const")) (= k (ad-k "param"))
            (= k (ad-k "group-id")) (= k (ad-k "local-id")))
        0 1)))

(defun ad-node-latency (x)
  "estimated ir3 latency cycles of pure node X (SFU/fdiv/fpow 10, mul 8, ALU 4)"
  (declare (type u32 x))
  (let ((k (aref *grv-kind* x)))
    (declare (type u32 k))
    (cond ((or (= k (ad-k "frcp")) (= k (ad-k "frsq")) (= k (ad-k "fsqrt")) (= k (ad-k "fex2"))
               (= k (ad-k "flg2")) (= k (ad-k "fsin")) (= k (ad-k "fcos"))
               (= k (ad-k "fdiv")) (= k (ad-k "fpow")))
           10)
          ((= k (ad-k "mul")) 8)
          (t 4))))

(defun ad-sched-arg-slot (run-len n)
  "find index of node N inside *AD-SC-NODES*[0..RUN-LEN-1], or +GRV-NONE+"
  (declare (type u32 run-len n))
  (let ((lo 0) (hi run-len))
    (declare (type u32 lo hi))
    (loop
      (when (>= lo hi) (return +grv-none+))
      (let* ((mid (ash (+ lo hi) -1)) (v (aref *ad-sc-nodes* mid)))
        (declare (type u32 mid v))
        (cond ((= v n) (return mid))
              ((< v n) (setq lo (+ mid 1)))
              (t (setq hi mid)))))))

(defun ad-sched-add-dep (slot dep edges)
  "record in-run dependency DEP -> SLOT in adjacency list -> updated EDGES"
  (declare (type u32 slot dep edges))
  (when (< edges 4096)
    (setf (aref *ad-sc-to* edges) slot
          (aref *ad-sc-next* edges) (aref *ad-sc-head* dep)
          (aref *ad-sc-head* dep) edges
          (aref *ad-sc-indeg* slot) (+ (aref *ad-sc-indeg* slot) 1))
    (setq edges (+ edges 1)))
  edges)

(defun ad-sched-run (m)
  "latency-hiding topological list schedule over *AD-SC-NODES*[0..M-1] -> *AD-SC-OUT*[0..M-1]"
  (declare (type u32 m))
  (when (or (<= m 2) (> m 512))
    (dotimes (i m) (setf (aref *ad-sc-out* i) (aref *ad-sc-nodes* i)))
    (return-from ad-sched-run nil))
  (let ((edges 0) (cyc 0) (emitted 0))
    (declare (type u32 edges cyc emitted))
    (dotimes (i m)
      (setf (aref *ad-sc-indeg* i) 0 (aref *ad-sc-ready* i) 0
            (aref *ad-sc-head* i) +grv-none+ (aref *ad-sc-done* i) 0))
    (dotimes (i m)
      (let* ((x (aref *ad-sc-nodes* i)) (f (aref *grv-p-fuse* x))
             (inn (if (and (/= f 0) (= (aref *grv-p-absorbed* (grvadreno-fuse-inner x f)) 1))
                      (grvadreno-fuse-inner x f) +grv-none+)))
        (declare (type u32 x f inn))
        (if (/= inn +grv-none+)
            (let ((k 0))
              (declare (type u32 k))
              (loop
                (let ((lf (grvadreno-fuse-leaf x f k)))
                  (declare (type u32 lf))
                  (when (= lf +grv-none+) (return))
                  (let ((d (ad-sched-arg-slot m (aref *grv-p-alias* lf))))
                    (declare (type u32 d))
                    (when (and (/= d +grv-none+) (/= d i))
                      (setq edges (ad-sched-add-dep i d edges)))))
                (setq k (+ k 1))))
            (dotimes (j (aref *grv-nargs* x))
              (let ((d (ad-sched-arg-slot m (aref *grv-p-alias* (grv-arg-of x j)))))
                (declare (type u32 d))
                (when (and (/= d +grv-none+) (/= d i))
                  (setq edges (ad-sched-add-dep i d edges))))))))
    (let ((first-open 0))
      (declare (type u32 first-open))
      (loop
        (when (>= emitted m) (return))
        (loop
          (when (or (>= first-open m) (= (aref *ad-sc-done* first-open) 0)) (return))
          (setq first-open (+ first-open 1)))
        ;; pick ready node within a bounded lookahead window (16 nodes) to hide latency without inflating GPRs
        (let ((best +grv-none+) (best-r #xFFFFFFFF) (lim (min m (+ first-open 16))))
          (declare (type u32 best best-r lim))
          (let ((i first-open))
            (declare (type u32 i))
            (loop
              (when (>= i lim) (return))
              (when (and (= (aref *ad-sc-done* i) 0) (= (aref *ad-sc-indeg* i) 0))
                (let ((r (aref *ad-sc-ready* i)))
                  (declare (type u32 r))
                  (when (or (= best +grv-none+) (< r best-r))
                    (setq best i best-r r)
                    (when (<= r cyc) (return)))))
              (setq i (+ i 1))))
          (when (= best +grv-none+)
            (dotimes (i m) (setf (aref *ad-sc-out* i) (aref *ad-sc-nodes* i)))
            (return))
          (when (> best-r cyc) (setq cyc best-r))
          (setf (aref *ad-sc-done* best) 1
                (aref *ad-sc-out* emitted) (aref *ad-sc-nodes* best))
          (let* ((lat (ad-node-latency (aref *ad-sc-nodes* best)))
                 (done-cyc (+ cyc lat))
                 (e (aref *ad-sc-head* best)))
            (declare (type u32 lat done-cyc e))
            (loop
              (when (= e +grv-none+) (return))
              (let ((to (aref *ad-sc-to* e)))
                (declare (type u32 to))
                (setf (aref *ad-sc-indeg* to) (- (aref *ad-sc-indeg* to) 1))
                (when (> done-cyc (aref *ad-sc-ready* to))
                  (setf (aref *ad-sc-ready* to) done-cyc)))
              (setq e (aref *ad-sc-next* e))))
          (setq cyc (+ cyc 1) emitted (+ emitted 1))))))
  nil)

(defun ad-region (r first end)
  (declare (type u32 r first end))
  (let ((x first) (run 0))
    (declare (type u32 x run))
    (loop
      (when (>= x end) (return))
      (when (and (= (aref *grv-region* x) r) (grv-live-p x) (= (aref *grv-p-absorbed* x) 0))
        (if (= (ad-pure-sched-p x) 1)
            (progn
              (when (>= run 512)
                (ad-sched-run run)
                (dotimes (i run) (ad-node (aref *ad-sc-out* i)))
                (setq run 0))
              (setf (aref *ad-sc-nodes* run) x)
              (setq run (+ run 1)))
            (progn
              (when (> run 0)
                (ad-sched-run run)
                (dotimes (i run) (ad-node (aref *ad-sc-out* i)))
                (setq run 0))
              (ad-node x))))
      (setq x (+ x 1)))
    (when (> run 0)
      (ad-sched-run run)
      (dotimes (i run) (ad-node (aref *ad-sc-out* i)))))
  nil)

(defun ad-arm (r)
  (declare (type u32 r))
  (ad-region r (aref *grv-rg-first* r) (aref *grv-rg-end* r)))

(defun ad-outs-write (g r)
  "γ G's outputs := region R's results"
  (declare (type u32 g r))
  (dotimes (k (aref *grv-rg-nres* r))
    (let ((res (grv-result r k)) (o (grv-p-out g k)))
      (declare (type u32 res o))
      (when (and (/= (aref *grv-type* res) +grv-state+) (= (grv-p-own-out-p g o) 1))
        (ad-use res)
        (when (= *ad-mode* 1) (ad-mov-to (aref *ad-reg* o) res)))))
  nil)

(defun ad-gamma (g)
  (declare (type u32 g))
  (let* ((then (logand (aref *grv-imm* g) #xFFFF)) (else (logand (ash (aref *grv-imm* g) -16) #xFFFF))
         (p (grv-arg-of g 0)) (nv (aref *grv-rg-nres* then)) (sel (grv-p-gamma-sel-p g 6)))
    (declare (type u32 then else p nv sel))
    (ad-use p)
    (if (= sel 1)
        (progn
          (ad-arm then)
          (ad-arm else)
          (setq *ad-p* (+ *ad-p* 1))
          (ad-use p)
          (dotimes (k nv)
            (let* ((a (grv-result then k)) (b (grv-result else k)) (o (grv-p-out g k)))
              (declare (type u32 a b o))
              (when (and (/= (aref *grv-type* a) +grv-state+) (= (grv-p-own-out-p g o) 1))
                (ad-use a) (ad-use b) (ad-def o)
                (when (= *ad-mode* 1)
                  (ad-form (isa.adreno:ir3-encode "sel.b32") 3 0 o a p b))))))
        (let ((br 0) (jmp 0))
          (declare (type u32 br jmp))
          (dotimes (k nv)
            (let ((o (grv-p-out g k)))
              (declare (type u32 o))
              (when (and (/= (aref *grv-type* (grv-result then k)) +grv-state+) (= (grv-p-own-out-p g o) 1))
                (ad-def o))))
          (when (= *ad-mode* 1) (ad-pred p 0))
          (setq br (ad-branch 1))
          (setq *ad-depth* (+ *ad-depth* 1) *ad-stack* (max *ad-stack* *ad-depth*))
          (setq *ad-p* (+ *ad-p* 1))
          (ad-arm then)
          (setq *ad-p* (+ *ad-p* 1))
          (ad-outs-write g then)
          (setq jmp (ad-jump))
          (ad-join)
          (ad-patch br *ad-pc*)
          (setq *ad-p* (+ *ad-p* 1))
          (ad-arm else)
          (setq *ad-p* (+ *ad-p* 1))
          (ad-outs-write g else)
          (dotimes (k nv)
            (let ((o (grv-p-out g k)))
              (declare (type u32 o))
              (when (and (/= (aref *grv-type* (grv-result then k)) +grv-state+) (= (grv-p-own-out-p g o) 1))
                (ad-use o))))
          (setq *ad-depth* (- *ad-depth* 1))
          (ad-join)
          (ad-patch jmp *ad-pc*))))
  nil)

(defun ad-theta (th)
  (declare (type u32 th))
  (let* ((r (wrap 32 (aref *grv-imm* th))) (n (aref *grv-nargs* th)) (start 0) (top 0))
    (declare (type u32 r n start top))
    (setq *ad-p* (+ *ad-p* 1) start *ad-p*)
    (dotimes (k n)
      (when (= (grv-p-theta-carry-p th k) 1)
        (let ((init (grv-arg-of th k)) (o (grv-p-out th k)))
          (declare (type u32 init o))
          (ad-use init)
          (ad-def o)
          (when (= *ad-mode* 1) (ad-mov-to (aref *ad-reg* o) init)))))
    (ad-join)
    (setq top *ad-pc*)
    (setq *ad-depth* (+ *ad-depth* 1) *ad-stack* (max *ad-stack* *ad-depth*))
    (setq *ad-p* (+ *ad-p* 1))
    (ad-arm r)
    (setq *ad-p* (+ *ad-p* 1))
    ;; when the continue predicate aliases a carried output that the back-edge overwrites,
    ;; save it into a temporary before any carried component is written
    (let ((p (grv-result r n)) (pred-clob (grv-p-theta-pred-clobbered-p th)) (ptmp +grv-none+) (tmps *ad-tmps*))
      (declare (type u32 p pred-clob ptmp) (type (simple-array (unsigned-byte 32) (64)) tmps))
      (ad-use p)
      (when (and (= *ad-mode* 1) (= pred-clob 1))
        (setq ptmp (ad-temp))
        (ad-mov-to ptmp p))
      ;; the next values: any aliasing another carried output first copied (they are read before any is written)
      (dotimes (k 64) (setf (aref tmps k) +grv-none+))
      (dotimes (k (min n 64))
        (when (= (grv-p-theta-carry-p th k) 1)
          (let ((nx (grv-result r k)))
            (declare (type u32 nx))
            (ad-use nx)
            (when (and (= *ad-mode* 1) (= (grv-p-theta-move-kind th k) 2))
              (let ((t0 (ad-temp)))
                (declare (type u32 t0))
                (ad-mov-to t0 nx)
                (setf (aref tmps k) t0))))))
      (when (= *ad-mode* 1)
        (dotimes (k (min n 64))
          (let ((mk (grv-p-theta-move-kind th k)))
            (declare (type u32 mk))
            (when (/= mk 0)
              (let ((nx (grv-result r k)) (o (grv-p-out th k)))
                (declare (type u32 nx o))
                (if (/= (aref tmps k) +grv-none+)
                    (progn (ad-mov-to (aref *ad-reg* o) (logior #x200000000 (aref tmps k)))
                           (ad-temp-free (aref tmps k)))
                    (ad-mov-to (aref *ad-reg* o) nx)))))))
      (when (> n 64) (ad-refuse 5))
      ;; back while the predicate holds
      (when (= *ad-mode* 1)
        (if (/= ptmp +grv-none+)
            (progn (ad-pred (logior #x200000000 ptmp) 0) (ad-temp-free ptmp))
            (ad-pred p 0)))
      (let ((b (ad-branch 0)))
        (declare (type u32 b))
        (ad-patch b top)))
    (setq *ad-depth* (- *ad-depth* 1))
    (ad-join)
    (when (= *ad-mode* 0) (grv-p-theta-extend th start *ad-p*)))
  nil)

;;; ---- the fragment stage (grvadreno-compile-fs): the barycentrics come in r0.x and r0.y (SP_REG_PROG_ID_1, the
;;; raw draw's: src/isa/adreno/draw.lisp); an input is bary.f of its component (an INPUT node's IMM: slot IMM >> 2,
;;; component IMM & 3; its VPC location *AD-INLOC*'s, which a presenter sets to where its varyings are), every one at
;;; the program's start, wherever its node is, so that every fiber runs the last
;;; one's (ei); output slot S is r(1 + S), component C its .C, moved there where the OUTPUT node is; a kill is kill
;;; on p0.x, whose lanes run on for the derivatives (grvrun.lisp's meaning); ddx and ddy are the quad's fine ones
;;; (grvrun.lisp's), Mesa's pair for them: dsxpp.1 then dsxpp.1.p (ir3_legalize.c's apply_fine_deriv_macro), dsypp.1
;;; likewise (cat5: their results under (sy)); a program with one runs its quads whole (*AD-FULL-QUAD*: the draw's
;;; LODPIXMASK). dsx and dsy alone are coarse: the device gave a quad's every lane its top row's difference. A
;;; constant bank's word at a constant index (the RSX's inline constants: bank 1, the program's own words, which a
;;; game rewrites between draws) is a constant of the program's: the n-th one asked is c[+AD-CB-BASE+ + n], its
;;; bank and index *AD-CB-SRC*'s n-th (bank << 16 | index), *AD-CB-N* of them, for the draw to load; one at an
;;; index the program computes is refused (why 7).
;;;
;;; A sample (grv.lisp's SAMPLE: unit, dimension, level-of-detail kind, flags; its operands s t r q, then the
;;; level's) is Mesa's emit_tex: the coordinates in consecutive registers, a bias or a level in a register of its
;;; own (samb, saml), a gradient's dP/dx and dP/dy after the coordinates padded to 4 (samgq); a projected one's s
;;; and t multiplied by rcp of q first, as Mesa's lower_txp ("a4xx seems to have *no* sam.p": the M3 sampled s as
;;; it was), the texel the hardware's fixed point picks; unit u's texture the bindless set 0's slot u and its sampler slot
;;; 8 + u (tex.lisp writes them), by immediate indices; its four results in consecutive registers, OUT k the k-th.
;;; A 2D texture of units 0 to 7 alone, with no shadow compare and no layers (why 8 otherwise, its kind named).
;;; The vertex stage: src/isa/adreno/README.md, "The vertex stage".

(declaim (type u32 *ad-stage* *ad-ninputs* *ad-input-at* *ad-out-end*))
(defparameter *ad-stage* 0 "0 a compute program, 1 a fragment program, 2 a vertex program")
(defparameter *ad-ninputs* 0 "the fragment stage's inputs, counted by walk 0")
(defparameter *ad-input-at* 0 "the inputs walk 1 wrote")
(defparameter *ad-out-end* 4 "the component after a graphics program's output slots")
(declaim (type u32 *ad-full-quad*))
(defparameter *ad-full-quad* 0 "1: the fragment program takes a fine derivative, its quads run whole")
(defconstant +ad-fs-out+ 4 "r1.x: output slot 0's first component")
(defconstant +ad-no-inloc+ 255 "an input the draw does not give")
(defvar *ad-inloc* (let ((a (make-array 64 :element-type 'u8 :initial-element 0))) (dotimes (k 64 a) (setf (aref a k) k)))
  "input component k's VPC location (bary.f's): k unless a presenter places its varyings otherwise; +AD-NO-INLOC+ for
   one the draw does not give. A vertex program's: the register component it comes in")
(defvar *ad-outloc* (make-array 64 :element-type 'u8 :initial-element 255)
  "a vertex program's output component k's register component; +AD-NO-INLOC+ for one nobody reads")
(defun ad-out-comp (k)
  "output component K's register component, or +AD-NO-INLOC+"
  (declare (type u32 k))
  (if (= *ad-stage* 1) (+ +ad-fs-out+ k) (aref *ad-outloc* k)))
(defconstant +ad-cb-base+ 16 "c4.x: a fragment program's first bank word (c0 .. c3 the parameters)")
(defconstant +ad-cb-max+ 1008 "the bank words a fragment program takes: c4 .. c255")
(declaim (type u32 *ad-cb-n*))
(defparameter *ad-cb-n* 0 "the bank words the program reads")
(defvar *ad-cb-src* (make-array 1008 :element-type 'u32 :initial-element 0) "each one's bank << 16 | index")

(defun ad-cb-slot (bank index)
  "the program's constant for BANK's word INDEX (taken once) -> its c component, or +GRV-NONE+ when there are too many"
  (declare (type u32 bank index))
  (let ((key (logior (ash bank 16) (logand index #xFFFF))) (at +grv-none+))
    (declare (type u32 key at))
    (dotimes (i *ad-cb-n*) (when (= (aref *ad-cb-src* i) key) (setq at i)))
    (when (and (= at +grv-none+) (< *ad-cb-n* +ad-cb-max+))
      (setf (aref *ad-cb-src* *ad-cb-n*) key)
      (setq at *ad-cb-n* *ad-cb-n* (+ *ad-cb-n* 1)))
    (if (= at +grv-none+) +grv-none+ (+ +ad-cb-base+ at))))

(defun ad-cbank-bind (x)
  "assign constant slot c[K] for constant-indexed cbank node X (folded directly into consumers, no mov-const)"
  (declare (type u32 x))
  (let ((c (ad-cb-slot (logand (grv-imm-of x) 1) (logand (ad-imm-value (grv-arg-of x 0)) 2047))))
    (declare (type u32 c))
    (if (= c +grv-none+)
        (ad-refuse 7)
        (setf (aref *ad-cb-comp* x) c)))
  nil)

(defun ad-input (x)
  "bary.f of input X's component at the barycentrics in r0.x; the last input (ei)"
  (declare (type u32 x))
  (let ((d (ad-dst x)) (last (if (= (+ *ad-input-at* 1) *ad-ninputs*) 1 0)))
    (declare (type u32 d last))
    (setq *ad-input-at* (+ *ad-input-at* 1))
    (ad-write d 6)
    (ad-put (isa.adreno:ir3-encode "bary.f" :full 1 :ei last :dst d
                                   :src1 (isa.adreno:ir3-encode "#mulitsrc-immed"
                                                                :immed (aref *ad-inloc* (logand (grv-imm-of x) 63)))
                                   :src2 (isa.adreno:ir3-encode "#multisrc-gpr" :src 0))))
  nil)

(defun ad-plan-out-coalesce ()
  "mark single-use same-region values to write directly into their output's component, a vertex program's inputs in theirs"
  (dotimes (x *grv-n*) (setf (aref *ad-out-reg* x) +grv-none+))
  (when (/= *ad-stage* 0)
    (dotimes (s 64) (setf (aref *ad-out-cnt* s) 0))
    (dotimes (x *grv-n*)
      (when (and (grv-live-p x) (= (aref *grv-kind* x) (ad-k "output")))
        (let ((s (logand (grv-imm-of x) 63)))
          (declare (type u32 s))
          (setf (aref *ad-out-cnt* s) (+ (aref *ad-out-cnt* s) 1))))
      (when (and (= *ad-stage* 2) (grv-live-p x) (= (aref *grv-kind* x) (ad-k "input")))
        (setf (aref *ad-out-reg* x) (aref *ad-inloc* (logand (grv-imm-of x) 63)))))
    (dotimes (x *grv-n*)
      (when (and (grv-live-p x) (= (aref *grv-kind* x) (ad-k "output")))
        (let* ((s (logand (grv-imm-of x) 63))
               (v (aref *grv-p-alias* (grv-arg-of x 1)))
               (vk (aref *grv-kind* v)))
          (declare (type u32 s v vk))
          (when (and (/= (ad-out-comp s) +ad-no-inloc+)
                     (= (aref *ad-out-cnt* s) 1)
                     (= (aref *grv-p-uses* v) 1)
                     (= (aref *grv-p-absorbed* v) 0)
                     (= (aref *grv-region* v) (aref *grv-region* x))
                     (= (ad-valued-p v) 1)
                     (/= vk (ad-k "out"))
                     (/= vk (ad-k "atomic-add")) (/= vk (ad-k "atomic-and")) (/= vk (ad-k "atomic-or"))
                     (= (aref *ad-out-reg* v) +grv-none+))
            (setf (aref *ad-out-reg* v) (ad-out-comp s)))))))
  nil)

(defun ad-output (x)
  "output X's value into its slot's component (elided when coalesced directly into the output register)"
  (declare (type u32 x))
  (let* ((dst (ad-out-comp (logand (grv-imm-of x) 63)))
         (v (grv-arg-of x 1))
         (sc (ad-comp-of v)))
    (declare (type u32 dst sc) (type u64 v))
    (unless (or (= sc dst) (= dst +ad-no-inloc+))
      (ad-mov-to dst v)))
  nil)

(defun ad-kill (x)
  "the lanes where kill X's predicate holds end"
  (declare (type u32 x))
  (ad-pred (grv-arg-of x 1) 0)
  (ad-put (isa.adreno:ir3-encode "kill" :comp1 0))
  nil)

(defun ad-derivative (x dy)
  "the fine ddx (DY 0) or ddy (DY 1) of X's operand, an f32: the pair dsxpp.1, dsxpp.1.p (dsypp.1)"
  (declare (type u32 x dy))
  (let* ((v (ad-in-reg (grv-arg-of x 0))) (s (ad-comp-of v)) (d (ad-dst x)))
    (declare (type u64 v) (type u32 s d))
    (ad-read-far s)
    (ad-write-async d)
    (setq *ad-full-quad* 1)
    (if (= dy 0)
        (progn (ad-put (isa.adreno:ir3-encode "dsxpp.1" :full 1 :type 1 :wrmask 1 :dst d :src1 s))
               (ad-put (isa.adreno:ir3-encode "dsxpp.1" :full 1 :type 1 :wrmask 1 :p 1 :dst d :src1 s)))
        (progn (ad-put (isa.adreno:ir3-encode "dsypp.1" :full 1 :type 1 :wrmask 1 :dst d :src1 s))
               (ad-put (isa.adreno:ir3-encode "dsypp.1" :full 1 :type 1 :wrmask 1 :p 1 :dst d :src1 s))))
    (setf (aref *ad-sy* d) 1)
    (ad-mem-pending s)
    (ad-free-tmp v (grv-arg-of x 0)))
  nil)

(defun ad-sample-ok (x)
  "1 when sample X is one the stage takes: a 2D texture of units 0 to 7, projected or not, its operands there"
  (declare (type u32 x))
  (let* ((imm (grv-imm-of x)) (lk (logand (ash imm -12) 15)) (n (aref *grv-nargs* x)))
    (declare (type u32 imm lk n))
    (if (and (= (logand (ash imm -8) 15) (gfx-code shade-dim dim-2d)) (< (logand imm 255) 8)
             (= (logand (ash imm -16) (lognot +shade-sample-project+)) 0)
             (>= n (cond ((= lk (gfx-code shade-lod gradient)) 9)
                         ((or (= lk (gfx-code shade-lod bias)) (= lk (gfx-code shade-lod explicit))) 5)
                         ((logtest (ash imm -16) +shade-sample-project+) 4)
                         (t 2))))
        1 0)))

(defun ad-sample-out (x k)
  "sample X's output K when the graph reads it, else +GRV-NONE+"
  (declare (type u32 x k))
  (let ((o (grv-p-out x k)))
    (declare (type u32 o))
    (if (and (/= o +grv-none+) (grv-live-p o)) o +grv-none+)))

(defun ad-sample (x)
  "sample X: its operands into a run of registers, then sam, samb, saml or samgq into four; each output read is
   its component"
  (declare (type u32 x))
  (ad-free-expired)
  (let* ((imm (grv-imm-of x)) (u (logand imm 255)) (lk (logand (ash imm -12) 15))
         (proj (if (logtest (ash imm -16) +shade-sample-project+) 1 0))
         (gq (if (= lk (gfx-code shade-lod gradient)) 1 0))
         (one (if (or (= lk (gfx-code shade-lod bias)) (= lk (gfx-code shade-lod explicit))) 1 0))
         (m (if (= gq 1) 8 2)) (src (ad-alloc-run m)) (lod 0) (dst 0) (mask 0))
    (declare (type u32 imm u lk proj gq one m src lod dst mask))
    (when (= src +grv-none+) (return-from ad-sample nil))
    (ad-mov-to src (grv-arg-of x 0))
    (ad-mov-to (+ src 1) (grv-arg-of x 1))
    (when (= proj 1)
      (let ((qt (ad-temp)) (rq (ad-temp)))
        (declare (type u32 qt rq))
        (ad-mov-to qt (grv-arg-of x 3))
        (ad-sfu (isa.adreno:ir3-encode "rcp" :full 1) rq qt)
        (dotimes (i 2)
          (ad-read rq)
          (ad-mulf (+ src i) (+ src i) (isa.adreno:ir3-encode "#multisrc-gpr" :src rq)))
        (ad-temp-free qt) (ad-temp-free rq)))
    (when (= gq 1)
      (ad-mov-to (+ src 2) #x100000000)
      (ad-mov-to (+ src 3) #x100000000)
      (ad-mov-to (+ src 4) (grv-arg-of x 4)) (ad-mov-to (+ src 5) (grv-arg-of x 5))
      (ad-mov-to (+ src 6) (grv-arg-of x 7)) (ad-mov-to (+ src 7) (grv-arg-of x 8)))
    (when (= one 1)
      (setq lod (ad-temp))
      (ad-mov-to lod (grv-arg-of x 4)))
    (dotimes (k 4) (unless (= (ad-sample-out x k) +grv-none+) (setq mask (logior mask (ash 1 k)))))
    (setq dst (ad-alloc-run 4))
    (when (= dst +grv-none+) (return-from ad-sample nil))
    (dotimes (i m) (ad-read-far (+ src i)))
    (when (= one 1) (ad-read-far lod))
    (dotimes (k 4) (ad-write-async (+ dst k)))
    ;; bindless by immediate indices (CAT5_BINDLESS_IMM, 6, in bits 29 to 31: the plain TEX field's top three), set 0
    (let ((tx (logior u #x60)))
      (declare (type u32 tx))
      (cond ((= gq 1)
             (ad-put (isa.adreno:ir3-encode "samgq" :full 1 :type 1 :wrmask mask :dst dst :src1 src
                                            :s2en_bindless 1 :samp (+ 8 u) :tex tx)))
            ((= lk (gfx-code shade-lod bias))
             (ad-put (isa.adreno:ir3-encode "samb" :full 1 :type 1 :wrmask mask :dst dst :src1 src :src2 lod
                                            :s2en_bindless 1 :samp (+ 8 u) :tex tx)))
            ((= lk (gfx-code shade-lod explicit))
             (ad-put (isa.adreno:ir3-encode "saml" :full 1 :type 1 :wrmask mask :dst dst :src1 src :src2 lod
                                            :s2en_bindless 1 :samp (+ 8 u) :tex tx)))
            (t
             (ad-put (isa.adreno:ir3-encode "sam" :full 1 :type 1 :wrmask mask :dst dst :src1 src
                                            :s2en_bindless 1 :samp (+ 8 u) :tex tx)))))
    ;; the results under (sy); the sources are read after the issue: a write to one waits (as a load's)
    (dotimes (k 4) (setf (aref *ad-sy* (+ dst k)) 1))
    (dotimes (i m) (ad-mem-pending (+ src i)) (ad-temp-free (+ src i)))
    (when (= one 1) (ad-mem-pending lod) (ad-temp-free lod))
    (dotimes (k 4)
      (let ((o (ad-sample-out x k)))
        (declare (type u32 o))
        (if (= o +grv-none+)
            (ad-temp-free (+ dst k))
            (if (>= *ad-nact* 1024)
                (ad-refuse 2)
                (setf (aref *ad-reg* o) (+ dst k) (aref *ad-act* *ad-nact*) o *ad-nact* (+ *ad-nact* 1))))))
    nil))

(defun ad-node (x)
  (declare (type u32 x))
  (let ((k (aref *grv-kind* x)))
    (declare (type u32 k))
    (setq *ad-p* (+ *ad-p* 1))
    (cond ((or (= (aref *grv-type* x) +grv-u64+) (= (aref *grv-kind-wide* k) 1))
           (ad-refuse-kind x 1))
          ((or (= k (ad-k "const")) (= k (ad-k "param")) (= k (ad-k "group-id")) (= k (ad-k "local-id"))
               (= k (ad-k "state0")) (= k (ad-k "out")) (= k (ad-k "arg")) (= k (ad-k "join")))
           nil)
          ((= k (ad-k "load")) (ad-use (grv-arg-of x 1)) (ad-def x) (when (= *ad-mode* 1) (ad-load x)))
          ((= k (ad-k "input"))
           (cond ((= *ad-stage* 0) (ad-refuse-kind x 6))
                 ((= (aref *ad-inloc* (logand (grv-imm-of x) 63)) +ad-no-inloc+) (ad-refuse-kind x 9))))
          ((= k (ad-k "output"))
           (if (/= *ad-stage* 0)
               (progn (ad-use (grv-arg-of x 1)) (when (= *ad-mode* 1) (ad-output x)))
               (ad-refuse-kind x 6)))
          ((= k (ad-k "kill"))
           (if (= *ad-stage* 1)
               (progn (ad-use (grv-arg-of x 1)) (when (= *ad-mode* 1) (ad-kill x)))
               (ad-refuse-kind x 6)))
          ((or (= k (ad-k "ddx")) (= k (ad-k "ddy")))
           (if (= *ad-stage* 1)
               (progn (grv-p-uses-of x grvadreno-fuse-inner grvadreno-fuse-leaf ad-use) (ad-def x)
                      (when (= *ad-mode* 1) (ad-derivative x (if (= k (ad-k "ddx")) 0 1))))
               (ad-refuse-kind x 6)))
          ((= k (ad-k "cbank"))
           (if (and (/= *ad-stage* 0) (= (ad-imm-ref-p (grv-arg-of x 0)) 1))
               (ad-cbank-bind x)
               (ad-refuse-kind x 7)))
          ((= k (ad-k "sample"))
           (if (and (= *ad-stage* 1) (= (ad-sample-ok x) 1))
               (progn (grv-p-uses-of x grvadreno-fuse-inner grvadreno-fuse-leaf ad-use)
                      (if (= *ad-mode* 0)
                          (dotimes (j 4)
                            (let ((o (ad-sample-out x j)))
                              (declare (type u32 o))
                              (unless (= o +grv-none+) (ad-def o))))
                          (ad-sample x)))
               (ad-refuse-kind x 8)))
          ((= k (ad-k "store")) (ad-use (grv-arg-of x 1)) (ad-use (grv-arg-of x 2)) (when (= *ad-mode* 1) (ad-store x)))
          ((or (= k (ad-k "image-load")) (= k (ad-k "image-store"))) (ad-refuse 5))
          ((= k (ad-k "gamma")) (ad-gamma x))
          ((= k (ad-k "theta")) (ad-theta x))
          ((= k (ad-k "barrier")) (when (= *ad-mode* 1) (ad-barrier)))
          ((or (= k (ad-k "atomic-add")) (= k (ad-k "atomic-and")) (= k (ad-k "atomic-or")))
           (let ((n (- (aref *grv-nargs* x) 2))
                 (op (cond ((= k (ad-k "atomic-and")) 1) ((= k (ad-k "atomic-or")) 2) (t 0))))
             (declare (type u32 n op))
             (ad-use (grv-arg-of x n))
             (ad-use (grv-arg-of x (+ n 1)))
             (ad-def x)
             (when (= *ad-mode* 1) (ad-atomic x op))))
          ((= k (ad-k "mul"))
           (grv-p-uses-of x grvadreno-fuse-inner grvadreno-fuse-leaf ad-use) (ad-def x)
           (when (= *ad-mode* 1) (ad-mul x (grv-arg-of x 0) (grv-arg-of x 1))))
          ((= k (ad-k "clz"))
           (grv-p-uses-of x grvadreno-fuse-inner grvadreno-fuse-leaf ad-use) (ad-def x)
           (when (= *ad-mode* 1) (ad-clz x (grv-arg-of x 0))))
          ((or (= k (ad-k "f2h")) (= k (ad-k "h2f")) (= k (ad-k "fquant16")))
           (grv-p-uses-of x grvadreno-fuse-inner grvadreno-fuse-leaf ad-use) (ad-def x)
           (when (= *ad-mode* 1) (ad-half x k)))
          ((= k (ad-k "f2i"))
           (grv-p-uses-of x grvadreno-fuse-inner grvadreno-fuse-leaf ad-use) (ad-def x)
           (when (= *ad-mode* 1) (ad-cov x 1 5 0)))
          ((= k (ad-k "f2u"))
           (grv-p-uses-of x grvadreno-fuse-inner grvadreno-fuse-leaf ad-use) (ad-def x)
           (when (= *ad-mode* 1) (ad-cov x 1 3 0)))
          ((= k (ad-k "i2f"))
           (grv-p-uses-of x grvadreno-fuse-inner grvadreno-fuse-leaf ad-use) (ad-def x)
           (when (= *ad-mode* 1) (ad-cov x 5 1 1)))
          ((= k (ad-k "u2f"))
           (grv-p-uses-of x grvadreno-fuse-inner grvadreno-fuse-leaf ad-use) (ad-def x)
           (when (= *ad-mode* 1) (ad-cov x 3 1 1)))
          ((= k (ad-k "fsub"))
           (grv-p-uses-of x grvadreno-fuse-inner grvadreno-fuse-leaf ad-use) (ad-def x)
           (when (= *ad-mode* 1)
             (ad-form (isa.adreno:ir3-encode "add.f" :full 1) (+ 2 4 (* 8 2)) 0 x (grv-arg-of x 0) (grv-arg-of x 1) 0)))
          ((= k (ad-k "fdiv"))
           (grv-p-uses-of x grvadreno-fuse-inner grvadreno-fuse-leaf ad-use) (ad-def x)
           (when (= *ad-mode* 1) (ad-fdiv x (grv-arg-of x 0) (grv-arg-of x 1))))
          ((= k (ad-k "fpow"))
           (grv-p-uses-of x grvadreno-fuse-inner grvadreno-fuse-leaf ad-use) (ad-def x)
           (when (= *ad-mode* 1) (ad-fpow x (grv-arg-of x 0) (grv-arg-of x 1))))
          ((= k (ad-k "funpack-unorm8"))
           (grv-p-uses-of x grvadreno-fuse-inner grvadreno-fuse-leaf ad-use) (ad-def x)
           (when (= *ad-mode* 1) (ad-funpack-unorm8 x (grv-arg-of x 0))))
          (t
           (grv-p-uses-of x grvadreno-fuse-inner grvadreno-fuse-leaf ad-use)
           (ad-def x)
           (when (= *ad-mode* 1)
             (let ((f (aref *grv-p-fuse* x)))
               (declare (type u32 f))
               (if (and (/= f 0) (= (aref *grv-p-absorbed* (grvadreno-fuse-inner x f)) 1))
                   (grvadreno-fuse-emit x f)
                   (when (= (grvadreno-emit-kind x) 0)
                     (when (= *ad-why* 0) (setq *grvadreno-why-kind* (aref *grv-kind* x)))
                     (ad-refuse 1))))))))
  nil)

(defun ad-walk (mode)
  (setq *ad-mode* mode *ad-p* 0 *ad-pc* 0 *ad-cycle* 0 *ad-nact* 0 *ad-flags* 0 *ad-depth* 0 *ad-stack* 0
        *ad-maxcomp* 2)
  ;; r0.x .. r0.z the ids (compute) or the barycentrics (fragment); a fragment program's output slots after them,
  ;; a vertex program's from r0.x
  (dotimes (c 256)
    (setf (aref *ad-slot* c) (if (or (< c 3) (and (= *ad-stage* 2) (= c 3)) (and (>= c 4) (< c *ad-out-end*))) 1 0)
          (aref *ad-ready* c) 0 (aref *ad-ready-far* c) 0
          (aref *ad-sy* c) 0 (aref *ad-war-sy* c) 0 (aref *ad-war-ss* c) 0 (aref *ad-ss* c) 0))
  (setq *ad-input-at* 0 *ad-cb-n* 0)
  (when (= mode 0) (setq *ad-ninputs* 0))
  ;; a graphics program's inputs first: a vertex program's are in their registers
  (when (/= *ad-stage* 0)
    (dotimes (x *grv-n*)
      (when (and (grv-live-p x) (= (aref *grv-kind* x) (ad-k "input")))
        (ad-def x)
        (cond ((= *ad-stage* 2) (setf (aref *ad-slot* (aref *ad-inloc* (logand (grv-imm-of x) 63))) 1))
              ((= mode 0) (setq *ad-ninputs* (+ *ad-ninputs* 1)))
              (t (ad-input x))))))
  (ad-region 0 0 *grv-n*)
  nil)

(defun ad-compile-stage (stage end)
  "GRVADRENO-COMPILE of a graphics program of STAGE whose output slots end before component END"
  (declare (type u32 stage end))
  (setq *ad-stage* stage *ad-out-end* end *ad-full-quad* 0)
  (let ((n (grvadreno-compile)))
    (declare (type u32 n))
    (setq *ad-stage* 0 *ad-out-end* 4)
    n))

(defun grvadreno-compile-fs ()
  "the graph, a fragment stage's (inputs, outputs, kill, derivatives), as an ir3 fragment program in *AD-CODE*:
   its colour in r1 (+AD-FS-OUT+), the barycentrics in r0.x -> its instructions, or 0 (*GRVADRENO-WHY*)"
  ;; the live outputs, counted before grvadreno-compile's own pass marks them
  (grv-dead)
  (let ((slots 1))
    (declare (type u32 slots))
    (dotimes (x *grv-n*)
      (when (and (grv-live-p x) (= (aref *grv-kind* x) (ad-k "output")))
        (setq slots (max slots (+ (ash (logand (grv-imm-of x) 63) -2) 1)))))
    (ad-compile-stage 1 (+ +ad-fs-out+ (* 4 slots)))))

(defun grvadreno-compile-vs (slots)
  "the graph, a vertex stage's (inputs, outputs), as an ir3 vertex program in *AD-CODE*, its
   SLOTS output slots from r0 -> its instructions, or 0 (*GRVADRENO-WHY*)"
  (declare (type u32 slots))
  ;; an output the draw does not read is not computed
  (dotimes (k 64) (when (= (aref *ad-outloc* k) +ad-no-inloc+) (grv-output-drop k)))
  (ad-compile-stage 2 (* 4 slots)))

(defun grvadreno-compile ()
  "the graph (its roots given) as an ir3 compute program in *AD-CODE* -> its instructions, or 0 (*GRVADRENO-WHY*)"
  (setq *ad-why* 0)
  (grv-expand-graph *grvadreno-expanded* +grvadreno-expand-slot+)
  (when (/= *grv-full* 0) (ad-refuse 4) (setq *grvadreno-why* *ad-why*) (return-from grvadreno-compile 0))
  (grv-dead)
  (when (= (grv-p-outs 1 1 1) 1) (ad-refuse 4))
  (when (/= *ad-why* 0) (setq *grvadreno-why* *ad-why*) (return-from grvadreno-compile 0))
  (grv-uniform)
  (grv-p-fuse grvadreno-fuse-match grvadreno-fuse-inner)
  (ad-plan-out-coalesce)
  (grv-p-liveness-reset)
  (ad-walk 0)
  (ad-walk 1)
  ;; drain only genuinely pending syncs before end (no spurious (jp)/(sy)/(ss))
  (ad-end-sync)
  (ad-put (isa.adreno:ir3-encode "end"))
  (setq *ad-footprint* (+ (ash (max *ad-maxcomp* (- *ad-out-end* 1)) -2) 1))
  (setq *grvadreno-why* *ad-why*)
  (if (= *ad-why* 0) *ad-pc* 0))
