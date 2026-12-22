;;;; grvrun.lisp - a grv graph run on eight lanes by its kinds' meanings: the frame of the CPU's lanes, and the reference the x86-64 back end is checked against.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A graphics graph (grv.lisp: inputs, outputs, constant banks, kill, sample, ddx/ddy) runs on the CPU
;;;; on eight lanes at once: a lane is a vertex or a fragment. Fragments come as two 2x2 quads, lanes
;;;; 0..3 the first (0 at (x, y), 1 at (x + 1, y), 2 at (x, y + 1), 3 at (x + 1, y + 1)), 4..7 the
;;;; second, so a derivative is a difference inside a quad; a lane that no primitive covers (a helper)
;;;; runs too and gives its values to the derivatives, but writes nothing.
;;;;
;;;; The frame (one a worker: a (simple-array u32 (8192))), the same for this reference and for the code
;;;; grvx64.lisp writes (host-code-run-grv):
;;;;
;;;;   +GF-IN+    input component k (an INPUT node's IMM, 0..63: slot k >> 2, component k & 3) of lane l
;;;;              at k * 8 + l
;;;;   +GF-OUT+   output component k of lane l at k * 8 + l (an OUTPUT node's IMM)
;;;;   +GF-SARG+  a sample's operands (up to 12) as they are asked: operand j of lane l at j * 8 + l
;;;;   +GF-SRES+  its result: component c of lane l at c * 8 + l
;;;;   +GF-CTL+   0 the lanes that run (a mask: covered and helper lanes), 1 the lanes covered (the ones
;;;;              an output or a kill is for), 2 out: the lanes killed, 3 the sample asked (its node's
;;;;              IMM), 4 its operands, 5 the lanes it is asked for, 6 out: the code's resume point
;;;;   +GF-PARAM+ the parameter words (PARAM nodes), 16
;;;;   +GF-SPILL+ the compiled code's own: values kept across a sample, and spills
;;;;
;;;; and the constant banks (a (simple-array u32 (4096))): bank b's dword i at b * 2048 + (i & 2047)
;;;; (CBANK). A sample is SHADE-SAMPLE's (grv.lisp's SAMPLE kind): GRVRUN-SAMPLE, which a presenter defines
;;;; again over its texture units, reads the operands from +GF-SARG+ and writes +GF-SRES+ for the lanes
;;;; asked. The derivatives are the quad's fine ones: ddx of lanes 0 and 1 is v1 - v0, of 2 and 3 v3 - v2;
;;;; ddy of lanes 0 and 2 is v2 - v0, of 1 and 3 v3 - v1, each an f32 difference rounded to nearest even
;;;; (the RSX's coarse or fine choice is not known: *(unverified)*).
;;;;
;;;; The run (GRVRUN): the graph's live nodes in order, each on every lane of the mask its region runs
;;;; under (SIMT: a γ runs each arm under the lanes that take it, a θ its body while some lane goes on, each
;;;; lane keeping its last turn's values), each kind by GRV-FOLD: an undefined value (a shift by 32 or more, a
;;;; division by 0) is counted, since a GPU may give any bits there (*GRVRUN-UNDEFINED*). Memory, images, barriers
;;;; and atomics are no graphics stage's: refused (*GRVRUN-WHY* 1).

(in-package :isel)

(defconstant +gf-in+ 0)
(defconstant +gf-out+ 512)
(defconstant +gf-sarg+ 1024)
(defconstant +gf-sres+ 1120)
(defconstant +gf-ctl+ 1152)
(defconstant +gf-param+ 1168)
(defconstant +gf-spill+ 2048)
(defconstant +gf-size+ 8192)
(defconstant +gf-bank+ 2048 "dwords a constant bank")

(declaim (type (simple-array u64 (524288)) *gr-val*)
         (type (simple-array u32 (65536)) *gr-next-out*)
         (type (simple-array u32 (4)) *gr-gid*)
         (type u32 *grvrun-why* *gr-local0* *gr-mem-ok* *grvrun-undefined* *grvrun-undefined-kind*)
         (type u64 *grvrun-undefined-as*))
(defvar *gr-val* (make-array 524288 :element-type 'u64 :initial-element 0) "node x's value in lane l at x * 8 + l")
(defvar *gr-next-out* (make-array 65536 :element-type 'u32 :initial-element 0)
  "a tuple's first OUT node, an OUT node the next of its tuple (+GRV-NONE+ at the end)")
(defvar *gr-gid* (make-array 4 :element-type 'u32 :initial-element 0) "work group id (x, y, z) for compute runs")
(defparameter *grvrun-why* 0 "0, or why the graph was not run: 1 a kind no graphics stage has")
(defparameter *grvrun-undefined* 0 "the undefined values read, one a lane, over all runs since the caller set it to 0")
(defparameter *grvrun-undefined-kind* 0 "the kind of the first of them")
(defparameter *grvrun-undefined-as* 0 "the bits they read as: a result that is the same with others here needs none")
(defparameter *gr-local0* 0 "lane 0's local-id x within its work group")
(defparameter *gr-mem-ok* 0 "1 when compute bindings (load, store, atomic-*, barrier) are active")

(defmacro gr-v (x l) `(aref *gr-val* (+ (* ,x 8) ,l)))

(declaim (notinline grvrun-sample grvrun-load grvrun-store grvrun-atomic))
(defun grvrun-sample (frame imm n mask)
  "sample IMM (grv-sample's: unit, dimensionality, LOD kind, flags) of the N operands in FRAME's +GF-SARG+
   for the lanes of MASK -> their texels in +GF-SRES+. Here (0 0 0 0), as core's SHADE-SAMPLE; a presenter
   defines it again"
  (declare (type (simple-array u32 (8192)) frame) (type u32 imm n mask) (ignorable imm n))
  (dotimes (l 8)
    (when (logbitp l mask)
      (dotimes (c 4) (setf (aref frame (+ +gf-sres+ (* c 8) l)) 0))))
  nil)

(defun grvrun-load (binding addr)
  "dword at byte ADDR of compute BINDING -> u32 (redefined by the caller for GRVRUN-WAVE)"
  (declare (type u32 binding addr) (ignorable binding addr))
  0)

(defun grvrun-store (binding addr val)
  "write u32 VAL to byte ADDR of compute BINDING (redefined by the caller for GRVRUN-WAVE)"
  (declare (type u32 binding addr val) (ignorable binding addr val))
  nil)

(defun grvrun-atomic (op binding addr val)
  "atomic OP (0 add, 1 and, 2 or) of VAL at byte ADDR of compute BINDING -> old u32 (redefined by the caller)"
  (declare (type u32 op binding addr val) (ignorable op binding addr val))
  0)

(defun gr-outs-link ()
  "each tuple's OUT nodes, linked"
  (dotimes (x *grv-n*) (setf (aref *gr-next-out* x) +grv-none+))
  (let ((x *grv-n*))
    (declare (type u32 x))
    (loop
      (when (= x 0) (return))
      (setq x (- x 1))
      (when (= (aref *grv-kind* x) (grv-kind "out"))
        (let ((g (grv-arg-of x 0)))
          (declare (type u32 g))
          (setf (aref *gr-next-out* x) (aref *gr-next-out* g) (aref *gr-next-out* g) x)))))
  nil)

(defun gr-undefined (k ty)
  "a value of kind K and type TY whose meaning is undefined, counted -> the bits it reads as"
  (declare (type u32 k ty))
  (when (= *grvrun-undefined* 0) (setq *grvrun-undefined-kind* k))
  (setq *grvrun-undefined* (wrap 32 (+ *grvrun-undefined* 1)))
  (logand *grvrun-undefined-as* (if (= ty +grv-bool+) 1 (if (= ty +grv-u64+) #xFFFFFFFFFFFFFFFF #xFFFFFFFF))))

(defun gr-node (x mask frame banks)
  "node X on the lanes of MASK"
  (declare (type u32 x mask) (type (simple-array u32 (8192)) frame) (type (simple-array u32 (4096)) banks))
  (let* ((k (aref *grv-kind* x)) (n (aref *grv-nargs* x)) (imm (grv-imm-of x))
         (a (if (> n 0) (grv-arg-of x 0) 0)) (b (if (> n 1) (grv-arg-of x 1) 0)) (c (if (> n 2) (grv-arg-of x 2) 0)))
    (declare (type u32 k n imm a b c))
    (cond ((= k (grv-kind "const")) (dotimes (l 8) (setf (gr-v x l) (aref *grv-imm* x))))
          ((= k (grv-kind "param")) (dotimes (l 8) (setf (gr-v x l) (aref frame (+ +gf-param+ (logand imm 15))))))
          ((= k (grv-kind "group-id")) (dotimes (l 8) (setf (gr-v x l) (aref *gr-gid* (logand imm 3)))))
          ((= k (grv-kind "local-id")) (dotimes (l 8) (setf (gr-v x l) (if (= imm 0) (+ *gr-local0* l) 0))))
          ((= k (grv-kind "input")) (dotimes (l 8) (setf (gr-v x l) (aref frame (+ +gf-in+ (* 8 (logand imm 63)) l)))))
          ((or (= k (grv-kind "state0")) (= k (grv-kind "join")) (= k (grv-kind "out")) (= k (grv-kind "arg"))) nil)
          ((= k (grv-kind "output"))
           (let ((cov (logand mask (aref frame (+ +gf-ctl+ 1)))))
             (declare (type u32 cov))
             (dotimes (l 8)
               (when (logbitp l cov) (setf (aref frame (+ +gf-out+ (* 8 (logand imm 63)) l)) (wrap 32 (gr-v b l)))))))
          ((= k (grv-kind "kill"))
           (dotimes (l 8)
             (when (and (logbitp l mask) (= (gr-v b l) 1))
               (setf (aref frame (+ +gf-ctl+ 2)) (logior (aref frame (+ +gf-ctl+ 2)) (ash 1 l))))))
          ((= k (grv-kind "cbank"))
           (dotimes (l 8)
             (setf (gr-v x l) (aref banks (+ (* +gf-bank+ (logand imm 1)) (logand (wrap 32 (gr-v a l)) (- +gf-bank+ 1)))))))
          ((or (= k (grv-kind "ddx")) (= k (grv-kind "ddy")))
           (let* ((step (if (= k (grv-kind "ddx")) 1 2)) (next (- 3 step)))   ; lanes STEP apart get their difference
             (declare (type u32 step next))
             (dotimes (i 4)
               (let* ((l (+ (* 4 (ash i -1)) (* next (logand i 1))))
                      (d (fsub :f32 :rne (wrap 32 (gr-v a (+ l step))) (wrap 32 (gr-v a l)))))
                 (declare (type u32 l d))
                 (setf (gr-v x l) d (gr-v x (+ l step)) d)))))
          ((= k (grv-kind "sample"))
           (dotimes (j (min n 12))
             (dotimes (l 8) (setf (aref frame (+ +gf-sarg+ (* 8 j) l)) (wrap 32 (gr-v (grv-arg-of x j) l)))))
           (grvrun-sample frame (wrap 32 (aref *grv-imm* x)) n mask)
           (let ((o (aref *gr-next-out* x)))
             (declare (type u32 o))
             (loop
               (when (= o +grv-none+) (return))
               (dotimes (l 8)
                 (when (logbitp l mask)
                   (setf (gr-v o l) (aref frame (+ +gf-sres+ (* 8 (logand (grv-imm-of o) 3)) l)))))
               (setq o (aref *gr-next-out* o)))))
          ((and (= *gr-mem-ok* 1) (= k (grv-kind "load")))
           (dotimes (l 8)
             (when (logbitp l mask)
               (setf (gr-v x l) (grvrun-load imm (wrap 32 (gr-v b l)))))))
          ((and (= *gr-mem-ok* 1) (= k (grv-kind "store")))
           (dotimes (l 8)
             (when (logbitp l mask)
               (grvrun-store imm (wrap 32 (gr-v b l)) (wrap 32 (gr-v c l))))))
          ((and (= *gr-mem-ok* 1) (= k (grv-kind "barrier"))) nil)
          ((and (= *gr-mem-ok* 1)
                (or (= k (grv-kind "atomic-add")) (= k (grv-kind "atomic-and")) (= k (grv-kind "atomic-or"))))
           (let ((op (cond ((= k (grv-kind "atomic-add")) 0) ((= k (grv-kind "atomic-and")) 1) (t 2)))
                 (aa (grv-arg-of x (- n 2))) (av (grv-arg-of x (- n 1)))
                 (o (aref *gr-next-out* x)) (out0 +grv-none+))
             (declare (type u32 op aa av o out0))
             (loop
               (when (= o +grv-none+) (return))
               (when (= (grv-imm-of o) 0) (setq out0 o) (return))
               (setq o (aref *gr-next-out* o)))
             (dotimes (l 8)
               (when (logbitp l mask)
                 (let ((old (grvrun-atomic op imm (wrap 32 (gr-v aa l)) (wrap 32 (gr-v av l)))))
                   (declare (type u32 old))
                   (unless (= out0 +grv-none+) (setf (gr-v out0 l) old)))))))
          ((= k (grv-kind "gamma")) (gr-gamma x mask frame banks))
          ((= k (grv-kind "theta")) (gr-theta x mask frame banks))
          ((= (aref *grv-kind-folds* k) 1)
           (macrolet ((lanes (value undefined result)
                        `(dotimes (l 8)
                           (when (logbitp l mask)
                             ;; past the kind's operands p, q, r are node 0's value, which its fold does not read
                             (let* ((p (gr-v a l)) (q (gr-v b l)) (r (gr-v c l)) (v ,value))
                               (declare (type u64 p q r v))
                               (setf (gr-v x l) (if ,undefined (gr-undefined k (aref *grv-type* x)) ,result)))))))
             (if (= (aref *grv-kind-wide* k) 1)
                 (if (= (aref *grv-type* x) +grv-u64+)
                     (lanes (grv-fold64 k p q r) (= *grv-fold-ok* 0) v)
                     (lanes (grv-fold64 k p q r) (= *grv-fold-ok* 0) (wrap 32 v)))
                 (lanes (grv-fold k (wrap 32 p) (wrap 32 q) (wrap 32 r)) (= v 0) (wrap 32 v)))))
          (t (setq *grvrun-why* 1))))
  nil)

(defun gr-region (r mask frame banks)
  "region R's live nodes on the lanes of MASK"
  (declare (type u32 r mask) (type (simple-array u32 (8192)) frame) (type (simple-array u32 (4096)) banks))
  (let ((x (aref *grv-rg-first* r)) (end (if (= r 0) *grv-n* (aref *grv-rg-end* r))))
    (declare (type u32 x end))
    (loop
      (when (>= x end) (return))
      (when (and (= (aref *grv-region* x) r) (grv-live-p x)) (gr-node x mask frame banks))
      (setq x (+ x 1))))
  nil)

(defun gr-gamma (g mask frame banks)
  (declare (type u32 g mask) (type (simple-array u32 (8192)) frame) (type (simple-array u32 (4096)) banks))
  (let* ((then (logand (aref *grv-imm* g) #xFFFF)) (else (logand (ash (aref *grv-imm* g) -16) #xFFFF))
         (p (grv-arg-of g 0)) (mt 0) (me 0))
    (declare (type u32 then else p mt me))
    (dotimes (l 8)
      (when (logbitp l mask) (if (= (gr-v p l) 1) (setq mt (logior mt (ash 1 l))) (setq me (logior me (ash 1 l))))))
    (unless (= mt 0) (gr-region then mt frame banks))
    (unless (= me 0) (gr-region else me frame banks))
    (let ((o (aref *gr-next-out* g)))
      (declare (type u32 o))
      (loop
        (when (= o +grv-none+) (return))
        (let ((rt (grv-result then (grv-imm-of o))) (re (grv-result else (grv-imm-of o))))
          (declare (type u32 rt re))
          (dotimes (l 8)
            (cond ((logbitp l mt) (setf (gr-v o l) (gr-v rt l)))
                  ((logbitp l me) (setf (gr-v o l) (gr-v re l))))))
        (setq o (aref *gr-next-out* o)))))
  nil)

(defun gr-theta (th mask frame banks)
  "θ TH: its body while some lane goes on; a lane that stops keeps its last turn's values (its OUT nodes')"
  (declare (type u32 th mask) (type (simple-array u32 (8192)) frame) (type (simple-array u32 (4096)) banks))
  (let* ((r (wrap 32 (aref *grv-imm* th))) (n (aref *grv-nargs* th)) (args (aref *grv-rg-args* r)) (act mask)
         (turns 0))
    (declare (type u32 r n args act turns))
    ;; the carried values live in the ARG nodes; an ARG not made reads nothing
    (when (/= args +grv-none+)
      (dotimes (k n)
        (let ((a (aref *grv-args* (+ args k))) (init (grv-arg-of th k)))
          (declare (type u32 a init))
          (unless (= a +grv-none+)
            (dotimes (l 8) (when (logbitp l mask) (setf (gr-v a l) (gr-v init l))))))))
    (loop
      (when (or (= act 0) (>= turns 1000000)) (return))
      (setq turns (+ turns 1))
      (gr-region r act frame banks)
      (let ((p (grv-result r n)) (next 0))
        (declare (type u32 p next))
        (dotimes (l 8) (when (and (logbitp l act) (= (gr-v p l) 1)) (setq next (logior next (ash 1 l)))))
        (dotimes (k n)
          (let ((res (grv-result r k)) (o (gr-theta-out th k)))
            (declare (type u32 res o))
            ;; the turn's next value k to the θ's output (a lane that stops keeps it)
            (unless (= o +grv-none+)
              (dotimes (l 8) (when (logbitp l act) (setf (gr-v o l) (gr-v res l)))))))
        (when (/= args +grv-none+)
          (dotimes (k n)
            (let ((a (aref *grv-args* (+ args k))) (o (gr-theta-out th k)))
              (declare (type u32 a o))
              ;; no OUT node: the body passes the value on unchanged (GRVRUN-OUTS)
              (unless (or (= a +grv-none+) (= o +grv-none+))
                (dotimes (l 8)
                  (when (logbitp l act) (setf (gr-v a l) (gr-v o l))))))))
        (setq act next))))
  nil)

(defun grvrun-outs ()
  "an OUT node for each value of each live θ (found or made: GRV-OUT), live: a turn's next values are
   written there first, so a value the body passes to another place is read before it is written. A value
   GRV-OUT gives as the initial one is passed on unchanged"
  (let ((n *grv-n*) (cur *grv-cur*))
    (declare (type u32 n cur))
    (dotimes (th n)
      (when (and (grv-live-p th) (= (aref *grv-kind* th) (grv-kind "theta")))
        (setq *grv-cur* (aref *grv-region* th))
        (dotimes (k (aref *grv-nargs* th))
          (let ((o (grv-out th k (aref *grv-type* (grv-arg-of th k)))))
            (declare (type u32 o))
            (setf (aref *grv-flags* o) (logior (aref *grv-flags* o) +grv-live+))))))
    (setq *grv-cur* cur))
  nil)

(defun gr-theta-out (th k)
  "θ TH's OUT node of value K, or +GRV-NONE+"
  (declare (type u32 th k))
  (let ((o (aref *gr-next-out* th)))
    (declare (type u32 o))
    (loop
      (when (or (= o +grv-none+) (= (grv-imm-of o) k)) (return o))
      (setq o (aref *gr-next-out* o)))))

(defun grvrun-prepare ()
  "prepare the current graph once for repeated GRVRUN-WAVE calls: live pass, theta outs, tuple links"
  (grv-dead)
  (grvrun-outs)
  (gr-outs-link)
  nil)

(defun grvrun-wave (frame banks gx gy gz local0)
  "run one prepared 8-lane compute wave at group (GX, GY, GZ), local lane base LOCAL0 -> 0 or *GRVRUN-WHY*"
  (declare (type (simple-array u32 (8192)) frame) (type (simple-array u32 (4096)) banks)
           (type u32 gx gy gz local0))
  (setq *grvrun-why* 0 *gr-local0* local0 *gr-mem-ok* 1)
  (setf (aref *gr-gid* 0) gx (aref *gr-gid* 1) gy (aref *gr-gid* 2) gz)
  (gr-region 0 (logand (aref frame +gf-ctl+) 255) frame banks)
  (setq *gr-mem-ok* 0 *gr-local0* 0)
  (setf (aref *gr-gid* 0) 0 (aref *gr-gid* 1) 0 (aref *gr-gid* 2) 0)
  *grvrun-why*)

(defun grvrun (frame banks)
  "the graph (GRV-DEAD run: its live flags) on the lanes of FRAME's mask -> 0, or *GRVRUN-WHY*"
  (declare (type (simple-array u32 (8192)) frame) (type (simple-array u32 (4096)) banks))
  (setq *grvrun-why* 0 *gr-mem-ok* 0 *gr-local0* 0)
  (setf (aref frame (+ +gf-ctl+ 2)) 0)
  (grvrun-outs)
  (gr-outs-link)
  (gr-region 0 (logand (aref frame +gf-ctl+) 255) frame banks)
  *grvrun-why*)
