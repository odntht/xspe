;;;; rsxgrv.lisp - RSX fragment and vertex programs -> grv graphs: the operations covered by grv's node kinds at build time, the structure (γ, θ) at run time.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The RSX's programs (src/isa/rsx/fp.lisp, vp.lisp) as grv graphs (grv.lisp), for the back ends that
;;;; run a graph (the CPU's eight lanes, grvx64.lisp; later the raw GPUs). The structure mirrors the
;;;; SPIR-V pair (rsxspv.lisp, rsxspvt.lisp), with grv's node kinds as the host:
;;;;
;;;; Build time (docs/meta.md, "Build time pays, run time does not"):
;;;;   - the tiles are grv's kinds of the base set that have a meaning (DEFGRV-KIND's body: core's
;;;;     vocabulary on 32-bit lanes; a float is its bits), each priced 1;
;;;;   - each FP operation's written value (its FP-WRITE form) is taken apart into its four components
;;;;     (RSXGRV-COMPONENTS: FMAP, swizzles, VEC4-BITS, VEC4-DOT and the shading vocabulary's helpers
;;;;     written out), and each component is covered by the tiles (tile.lisp's COVER), its leaves the
;;;;     sources' components: RSXGRV-FP-PLAN, a generated CASE that builds the nodes;
;;;;   - the lane functions around an operation (fp.lisp's DEFLANEs: a source's modifiers, a result's
;;;;     scale and precision; shade.lisp's SHADE-COND-LANE) are covered the same way, their choices
;;;;     static: RSXGRV-LANE-<NAME>;
;;;;   - the cover reads a few identities of core's vocabulary that the kinds do not spell
;;;;     (*RSXGRV-REWRITES*: an unsigned >= as a <= with its operands swapped, a narrow WRAP as a LOGAND,
;;;;     a float's "not equal" as FNE's meaning); each is proved by SAT in the test (isel_rsxgrv).
;;;; Every FP operation that writes a value is covered: LIT, LIF, PKG and UPG by the kind FPOW (the host's
;;;; power, as shade.lisp's FPOW), PK4 and PK16 by FROUND and F2I (*RSXGRV-REWRITES*' RSXGRV-RNE-INT), UP4
;;;; by shifts (*RSXGRV-SPELLINGS*). An operation with no cover would be refused when a program has it:
;;;; the presenter keeps the interpreter for that program.
;;;;
;;;; Run time (RSXGRV-FP-GRAPH): one pass over the program's slots. The registers are node ids: R0..R63
;;;; as 32-bit words (H registers are their halves, packed exactly as FP-WRITE-H packs them: F2H, a
;;;; shift, an OR; an H read where its half's value is known is FQUANT16 of it, so no unpacking is
;;;; made), the two condition registers, and the lane's flags (killed, done, each loop's break).
;;;;   - IFE is a γ on the lane's condition (FP-COND-ANY); its arms' results are the values the
;;;;     slots in it may change (a scan of its destinations);
;;;;   - LOOP and REP are θs: the values the body may change are carried, with the turn's count and
;;;;     the loop index aL; a lane goes on while turns remain and it has not left (BRK, RET). Loops
;;;;     are not unrolled: a graph grows with the program, not with its counts, and aL is a value;
;;;;   - KIL, RET and BRK set the lane's flags; a register write is a SELECT on the write's lanes,
;;;;     where the lane has not left (done or broken out), so a lane that is done does not change;
;;;;   - the end: one KILL of the killed flag, then the outputs as PRESENT-SW-FRAGMENT reads them.
;;;; The taint bookkeeping of FP-WRITE-RESULT changes no output and is left out.
;;;;
;;;; Refused (*RSXGRV-WHY*, *RSXGRV-REASONS*): CAL, the bump-mapped samples, operations with no cover,
;;;; structures that are not nested, more than 8 nested IFEs, a structure that changes more values than
;;;; a region's results hold, and a graph past grv's capacity.
;;;;
;;;; Vertex programs (RSXGRV-VP-GRAPH, below): both slots' operations covered the same way (DEFINE-RSXGRV-PLANS
;;;; on rsx-vpv and rsx-vps), the flow VP-RUN's per lane as predication (on, pend, steps), loops θs, calls
;;;; inlined down to VP-RUN's stack; docs/shade.md, "Vertex programs".

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(rsxgrv-fp-graph rsxgrv-fp-hash rsxgrv-fp-constants rsxgrv-vp-graph rsxgrv-vp-hash rsxgrv-vp-constants
            rsxgrv-vp-stage-graph rsxgrv-fp-stage-graph
            rsx-shade-key make-rsx-shade-key rsk-output-mask rsk-clip-control rsk-vtex-kind rsk-shader-control
            rsk-texcoord-control rsk-tex-kind rsk-tex-control rsk-tex-remap rsk-two-side rsk-flat rsk-targets
            rsk-alpha-test rsk-alpha-func rsk-window-origin rsk-srgb-output rsk-debug
            rsx-shade-key-hash rsx-fp-units rsx-vp-units rsx-mix +rsx-vp-params+ +rsx-fp-params+
            *rsxgrv-why* *rsxgrv-untranslated* rsxgrv-why-say
            *rsxgrv-reasons* rsxgrv-tiles rsxgrv-cover rsxgrv-components *rsxgrv-rewrites*
            *rsxgrv-spellings*)))

(defconstant +rsx-vp-params+ 512 "vertex parameters' vec4 index in constant bank 0")
(defconstant +rsx-fp-params+ 4 "vec4s of fragment parameters before the constants in bank 1")

(defstruct (rsx-shade-key (:conc-name rsk-))
  ;; vertex
  (output-mask #xFFFFFFFF :type u32)
  (clip-control 0 :type u32)
  (vtex-kind (make-array 4 :element-type '(unsigned-byte 8) :initial-element 1)
   :type (simple-array (unsigned-byte 8) (4)))
  ;; fragment
  (shader-control #x40 :type u32)
  (texcoord-control (make-array 10 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (10)))
  (tex-kind (make-array 16 :element-type '(unsigned-byte 8) :initial-element 1)
   :type (simple-array (unsigned-byte 8) (16)))
  (tex-control (make-array 16 :element-type '(unsigned-byte 16) :initial-element 0)
   :type (simple-array (unsigned-byte 16) (16)))
  (tex-remap (make-array 16 :element-type '(unsigned-byte 16) :initial-element #x0D63)
   :type (simple-array (unsigned-byte 16) (16)))
  (two-side 0 :type u1)
  (flat 0 :type u1)
  (targets 1 :type u8)
  (alpha-test 0 :type u1)
  (alpha-func 7 :type u8)
  (window-origin 0 :type u1)
  (srgb-output 0 :type u1)
  (debug 0 :type u8))

;;; ---- build time: grv's kinds as tiles

(eval-when (:compile-toplevel :load-toplevel :execute)

  ;; a signed byte of a lane: shifted to the top, shifted down arithmetically (SHL, ASR); the cover
  ;; reads this spelling where it does not read (sext 8 (ldb ...)) under a conversion (the simplifier drops
  ;; the wraps a rewrite's result would keep). Proved in the test
  (defun rsxgrv-sext8 (a p)
    `(sext 32 (wrap 32 (ash (sext 32 ,(if (= p 24) a `(wrap 32 (ash ,a ,(- 24 p))))) -24))))

  (defparameter *rsxgrv-spellings*
    (loop for p in '(0 8 16 24)
          collect (list (intern (format nil "RSXGRV-SEXT8-~D" p) :isel) '(a) `(sext 8 (ldb (byte 8 ,p) a)) (rsxgrv-sext8 'a p)))
    "(name vars form spelling): the vocabulary's spellings of core's forms, each proved equal in the test")

  ;; the shading vocabulary's helpers (shade.lisp's DEFUNs, which a cover cannot read) written out as
  ;; their bodies are, on components: (name :sca params body) a scalar function; (name :vec-in (v) body)
  ;; a scalar of a vec4, (%c v k) its component k; (name :vec-out (u) (c0 c1 c2 c3)) a vec4 of a scalar.
  ;; The test checks every operation built from them against FP-RUN.
  (defparameter *rsxgrv-vocab*
    `((fsat :sca (x) (if (= (flt :f32 ,(f32-bits 1.0) x) 1) ,(f32-bits 1.0) (if (= (flt :f32 0 x) 1) x 0)))
      (fmax2 :sca (a b) (if (= (flt :f32 a b) 1) b a))
      (fmin2 :sca (a b) (if (= (flt :f32 b a) 1) b a))
      (fclamp :sca (x lo hi) (fmin2 (fmax2 x lo) hi))
      ;; read as a lane's 32 bits (each use packs it into a u32: the same bits)
      (f32-round-even :sca (x) (wrap 32 (fcvt-to-int :f32 :rne x -2147483648 2147483647)))
      (shade-unorm :sca (i d) (fdiv :f32 :rne (int-to-f :f32 :rne i) (fconst :f32 d)))
      (shade-pack-half :vec-in (v) (logior (fcvt :f16 :f32 :rne (%c v 0)) (wrap 32 (ash (fcvt :f16 :f32 :rne (%c v 1)) 16))))
      (shade-pack-unorm8 :vec-in (v)
       (logior (logior (logior (f32-round-even (fmul :f32 :rne (fsat (%c v 0)) ,(f32-bits 255.0)))
                               (wrap 32 (ash (f32-round-even (fmul :f32 :rne (fsat (%c v 1)) ,(f32-bits 255.0))) 8)))
                       (wrap 32 (ash (f32-round-even (fmul :f32 :rne (fsat (%c v 2)) ,(f32-bits 255.0))) 16)))
               (wrap 32 (ash (f32-round-even (fmul :f32 :rne (fsat (%c v 3)) ,(f32-bits 255.0))) 24))))
      ;; (fnan-p x) is (feq x x) false: a NaN is unordered with itself
      (shade-pack-snorm8 :vec-in (v)
       ,(let ((bytes (loop for k below 4
                           collect `(wrap 32 (ash (wrap 8 (f32-round-even
                                                           (fmul :f32 :rne (if (= (feq :f32 (%c v ,k) (%c v ,k)) 1)
                                                                                (fclamp (%c v ,k) ,(f32-bits -1.0) ,(f32-bits 1.0))
                                                                                0)
                                                                 ,(f32-bits 127.0))))
                                              ,(* 8 k))))))
          `(logior (logior (logior ,(first bytes) ,(second bytes)) ,(third bytes)) ,(fourth bytes))))
      (shade-srgb-encode :sca (x)
       (if (= (fle :f32 (fsat x) (fconst :f32 0.0031308)) 1)
           (fmul :f32 :rne (fsat x) (fconst :f32 12.92))
           (fsub :f32 :rne (fmul :f32 :rne (fconst :f32 1.055) (fpow :f32 (fsat x) (fdiv :f32 :rne (fconst :f32 1.0) (fconst :f32 2.4))))
                 (fconst :f32 0.055))))
      (shade-srgb-decode :sca (x)
       (if (= (fle :f32 x (fconst :f32 0.04045)) 1)
           (fdiv :f32 :rne x (fconst :f32 12.92))
           (fpow :f32 (fdiv :f32 :rne (fadd :f32 :rne x (fconst :f32 0.055)) (fconst :f32 1.055)) (fconst :f32 2.4))))
      (shade-pack-unorm16 :vec-in (v)
       (logior (f32-round-even (fmul :f32 :rne (fsat (%c v 0)) ,(f32-bits 65535.0)))
               (wrap 32 (ash (f32-round-even (fmul :f32 :rne (fsat (%c v 1)) ,(f32-bits 65535.0))) 16))))
      (shade-unpack-half :vec-out (u)
       ((fcvt :f32 :f16 :rne (ldb (byte 16 0) u)) (fcvt :f32 :f16 :rne (ldb (byte 16 16) u))
        (fcvt :f32 :f16 :rne (ldb (byte 16 0) u)) (fcvt :f32 :f16 :rne (ldb (byte 16 16) u))))
      (shade-unpack-unorm8 :vec-out (u)
       ((shade-unorm (ldb (byte 8 0) u) 255.0) (shade-unorm (ldb (byte 8 8) u) 255.0)
        (shade-unorm (ldb (byte 8 16) u) 255.0) (shade-unorm (ldb (byte 8 24) u) 255.0)))
      (shade-unpack-unorm16 :vec-out (u)
       ((shade-unorm (ldb (byte 16 0) u) 65535.0) (shade-unorm (ldb (byte 16 16) u) 65535.0)
        (shade-unorm (ldb (byte 16 0) u) 65535.0) (shade-unorm (ldb (byte 16 16) u) 65535.0)))
      ;; a signed byte as *RSXGRV-SPELLINGS*' RSXGRV-SEXT8-<p> spells it (proved in the test)
      (shade-unpack-snorm8 :vec-out (u)
       ,(loop for k below 4
              collect `(fmax2 (fdiv :f32 :rne (int-to-f :f32 :rne ,(rsxgrv-sext8 'u (* 8 k))) ,(f32-bits 127.0))
                              ,(f32-bits -1.0))))))

  (defvar *rsxgrv-bad* nil "set when a form is not taken apart (RSXGRV-NOT)")

  (defun rsxgrv-not (what x)
    "a form not taken apart: *RSXGRV-BAD* set, four zeros in its place"
    (setq *rsxgrv-bad* (list what x))
    (list 0 0 0 0))

  (defun rsxgrv-vocab (head)
    (find (symbol-name head) *rsxgrv-vocab* :key (lambda (e) (symbol-name (first e))) :test #'string=))

  (defun rsxgrv-head-p (x name) (and (consp x) (symbolp (car x)) (string= (symbol-name (car x)) name)))

  (defun rsxgrv-scalar (x env)
    "the scalar form X with ENV's variables put in ((var :sca form) or (var :vec comps)), the vocabulary's
     helpers written out, VEC4-REF and VEC4-DOT on components, float constants their bits"
    (cond ((symbolp x) (let ((b (assoc x env))) (cond ((null b) x)
                                                       ((eq (second b) :sca) (third b))
                                                       (t (first (rsxgrv-not "a vec4 read as a scalar" x))))))
          ((atom x) x)
          ((eq (car x) 'quote) x)
          ((eq (car x) 'fconst) (f32-bits (float (third x) 1.0)))
          ((rsxgrv-head-p x "VEC4-REF") (nth (third x) (rsxgrv-vector (second x) env)))
          ((rsxgrv-head-p x "VEC4-DOT")
           (destructuring-bind (n a b) (rest x)
             (let ((va (rsxgrv-vector a env)) (vb (rsxgrv-vector b env)))
               ;; core's VEC4-DOT: x first, each step rounded
               (let ((s `(fmul :f32 :rne ,(nth 0 va) ,(nth 0 vb))))
                 (loop for k from 1 below n do (setq s `(fadd :f32 :rne ,s (fmul :f32 :rne ,(nth k va) ,(nth k vb)))))
                 s))))
          ((member (car x) '(let let*))
           (rsxgrv-scalar (car (last x)) (rsxgrv-bind x env)))
          ;; COND as the IFs it is (vp.lisp's RCC); a clause of one form, the last T
          ((eq (car x) 'cond)
           (rsxgrv-scalar (reduce (lambda (clause rest)
                                    (unless (= (length clause) 2) (rsxgrv-not "a COND clause not of one form" x))
                                    (if (eq (first clause) t) (second clause) `(if ,(first clause) ,(second clause) ,rest)))
                                  (rest x) :from-end t :initial-value 0)
                          env))
          ((rsxgrv-vocab (car x))
           (destructuring-bind (name kind params body) (rsxgrv-vocab (car x))
             (declare (ignore name))
             (ecase kind
               (:sca (rsxgrv-scalar (sublis (mapcar #'cons params (mapcar (lambda (a) (rsxgrv-scalar a env)) (rest x)))
                                            body)
                                    nil))
               (:vec-in (let ((v (rsxgrv-vector (second x) env)))
                          (rsxgrv-scalar (rsxgrv-put-components body (first params) v) nil))))))
          (t (cons (car x) (mapcar (lambda (a) (if (keywordp a) a (rsxgrv-scalar a env))) (cdr x))))))

  (defun rsxgrv-put-components (body v comps)
    (cond ((atom body) body)
          ((and (eq (car body) '%c) (eq (second body) v)) (nth (third body) comps))
          (t (mapcar (lambda (b) (rsxgrv-put-components b v comps)) body))))

  (defun rsxgrv-bind (form env)
    "ENV with the bindings of the LET or LET* FORM"
    (let ((new env))
      (dolist (b (second form) new)
        (let* ((at (if (eq (car form) 'let*) new env))
               (v (rsxgrv-vector-p (second b) at)))
          (push (if v (list (first b) :vec (rsxgrv-vector (second b) at))
                    (list (first b) :sca (rsxgrv-scalar (second b) at)))
                new)))))

  (defun rsxgrv-vector-p (x env)
    "is X a vec4 form?"
    (cond ((symbolp x) (eq (second (assoc x env)) :vec))
          ((atom x) nil)
          ((member (car x) '(let let*)) (rsxgrv-vector-p (car (last x)) (rsxgrv-bind x env)))
          ((eq (car x) 'if) (rsxgrv-vector-p (third x) env))
          ((some (lambda (n) (rsxgrv-head-p x n))
                 '("FP-SRC" "FP-SRCX" "VP-SRC" "VP-SRCX" "FMAP" "VMAP" "VEC4-SPLAT" "VSPLAT" "VEC4-BITS"
                   "VEC4-SWIZZLE")))
          ((let ((e (rsxgrv-vocab (car x)))) (and e (eq (second e) :vec-out))))
          (t nil)))

  (defparameter *rsxgrv-src-leaves*
    '((s0x s0y s0z s0w) (s1x s1y s1z s1w) (s2x s2y s2z s2w))
    "the sources' components, the leaves of an operation's cover: (aref s (+ (* 4 k) c)) at run time")

  (defun rsxgrv-vector (x env)
    "-> the four scalar forms of the vec4 form X; RSXGRV-NOT's for a form it does not know"
    (cond ((symbolp x) (let ((b (assoc x env)))
                         (if (and b (eq (second b) :vec)) (third b) (rsxgrv-not "no vec4" x))))
          ((atom x) (rsxgrv-not "no vec4" x))
          ((or (rsxgrv-head-p x "FP-SRC") (rsxgrv-head-p x "VP-SRC")) (nth (second x) *rsxgrv-src-leaves*))
          ((or (rsxgrv-head-p x "FP-SRCX") (rsxgrv-head-p x "VP-SRCX")) (let ((s (first (nth (second x) *rsxgrv-src-leaves*)))) (list s s s s)))
          ((member (car x) '(let let*)) (rsxgrv-vector (car (last x)) (rsxgrv-bind x env)))
          ((eq (car x) 'if)
           (let ((test (rsxgrv-scalar (second x) env)) (a (rsxgrv-vector (third x) env)) (b (rsxgrv-vector (fourth x) env)))
             (mapcar (lambda (p q) `(if ,test ,p ,q)) a b)))
          ((or (rsxgrv-head-p x "FMAP") (rsxgrv-head-p x "VMAP"))
           (destructuring-bind (params body vectors)
               (if (rsxgrv-head-p x "FMAP")
                   (list (second x) (third x) (cdddr x))
                   (progn (unless (eql (second x) 32) (rsxgrv-not "a VMAP not of 32-bit lanes" x))
                          (list (second (third x)) (third (third x)) (cdddr x))))
             (let ((vs (mapcar (lambda (v) (rsxgrv-vector v env)) vectors)))
               (loop for k below 4
                     collect (rsxgrv-scalar body (append (mapcar (lambda (p v) (list p :sca (nth k v))) params vs) env))))))
          ((rsxgrv-head-p x "VEC4-SPLAT") (let ((s (rsxgrv-scalar (second x) env))) (list s s s s)))
          ((rsxgrv-head-p x "VSPLAT") (let ((s (rsxgrv-scalar (third x) env))) (list s s s s)))
          ((rsxgrv-head-p x "VEC4-BITS") (mapcar (lambda (a) (rsxgrv-scalar a env)) (rest x)))
          ((rsxgrv-head-p x "VEC4-SWIZZLE")
           (let ((v (rsxgrv-vector (second x) env)) (sel (third x)))
             (if (integerp sel)
               (loop for k below 4 collect (nth (ldb (byte 2 (* 2 k)) sel) v))
               (rsxgrv-not "a swizzle not known when built" x))))
          ((and (rsxgrv-vocab (car x)) (eq (second (rsxgrv-vocab (car x))) :vec-out))
           (destructuring-bind (name kind params comps) (rsxgrv-vocab (car x))
             (declare (ignore name kind))
             (let ((u (rsxgrv-scalar (second x) env)))
               (mapcar (lambda (c) (rsxgrv-scalar (subst u (first params) c) nil)) comps))))
          (t (rsxgrv-not "no vec4 form" x))))

  (defun rsxgrv-find-write (body)
    "the value of BODY's FP-WRITE (VP-VEC-WRITE, VP-SCA-WRITE), its LETs around it kept, or nil"
    (cond ((atom body) nil)
          ((some (lambda (h) (rsxgrv-head-p body h)) '("FP-WRITE" "VP-VEC-WRITE" "VP-SCA-WRITE")) (second body))
          ((member (car body) '(let let*))
           (let ((v (rsxgrv-find-write (car (last body)))))
             (and v (list (car body) (second body) v))))
          (t nil)))

  (defun rsxgrv-components (insn)
    "-> the four scalar forms of what FP instruction INSN writes (sources' components as leaves), or nil:
     no FP-WRITE, or one of forms these do not take apart (a sample, a derivative)"
    (let* ((body (insn-body insn))
           (v (and (= (length body) 1) (rsxgrv-find-write (first body)))))
      (and v (let* ((*rsxgrv-bad* nil) (comps (rsxgrv-vector v nil))) (and (null *rsxgrv-bad*) comps)))))

  ;; ---- the tiles and the cover

  (defparameter *rsxgrv-rewrites*
    `((rsxgrv-uge (a b) (b2i (>= a b)) (b2i (<= b a)))
      (rsxgrv-ugt (a b) (b2i (> a b)) (b2i (< b a)))
      ,@(loop for n in '(8 16 31) collect `(,(intern (format nil "RSXGRV-WRAP~D" n)) (a) (wrap ,n a) (logand a ,(1- (ash 1 n)))))
      ;; a field of a lane: shifted down, masked (the packed bytes and halves)
      ,@(loop for (n p) in '((8 0) (8 8) (8 16) (8 24) (16 0) (16 16))
              collect `(,(intern (format nil "RSXGRV-LDB~D-~D" n p)) (a) (ldb (byte ,n ,p) a)
                        ,(if (= p 0) `(logand a ,(1- (ash 1 n))) `(logand (ash a (- ,p)) ,(1- (ash 1 n))))))
      ;; a half's field read by H2F, which masks its operand
      (rsxgrv-h2f-lo (a) (fcvt :f32 :f16 :rne (ldb (byte 16 0) a)) (fcvt :f32 :f16 :rne (logand a 65535)))
      (rsxgrv-h2f-hi (a) (fcvt :f32 :f16 :rne (ldb (byte 16 16) a)) (fcvt :f32 :f16 :rne (logand (ash a (- 16)) 65535)))
      ;; a rounding to the nearest integer: the nearest whole number (FROUND), then F2I's;
      ;; proved by SAT via BLAST-FCVT-TO-INT and BLAST-FROUND-INT in prove.lisp
      (rsxgrv-rne-int (a) (wrap 32 (fcvt-to-int :f32 :rne a -2147483648 2147483647))
                      (wrap 32 (fcvt-to-int :f32 :rtz (fround-int :f32 :rne a) -2147483648 2147483647)))
      (rsxgrv-fne (a b) (- 1 (logior (funord :f32 a b) (feq :f32 a b)))
                  (if (or (= (funord :f32 a b) 1) (= (feq :f32 a b) 1)) 0 1)))
    "identities of core's vocabulary the cover reads (DEFREWRITE's form), proved in the test")

  (defun rsxgrv-normal (body)
    "a form as the cover reads it: the vocabulary's helpers written out, then canonical, conditions explicit"
    (explicit-conditions (canon (float-literals (rsxgrv-scalar body nil)))))

  (defvar *rsxgrv-tiles* nil)

  (defun rsxgrv-tiles ()
    "grv's kinds that have a meaning on their operands, as tiles: a :u32 or :bool result"
    (or *rsxgrv-tiles*
        (setq *rsxgrv-tiles*
              (loop for k in (grv-kind-list)
                    for p = (rest k)
                    when (and (getf p :fold) (getf p :params) (eq (getf p :set) :base))
                      collect (list :op (first k) :rkind (if (eq (getf p :type) :bool) :bool :u32)
                                    :params (getf p :params)
                                    :okinds (mapcar (lambda (o) (if (eq o :bool) :bool :u32)) (getf p :okinds))
                                    :body (rsxgrv-tile-body (getf p :body)))))))

  (defun rsxgrv-tile-body (body)
    "a kind's meaning as the cover reads it (RSXGRV-NORMAL); where it is undefined, (if GUARD
     (undefined-behavior) DEFINED), its guard as it is (tile.lisp's TILE-DEFINED-BODY reads it)"
    (if (and (consp body) (eq (car body) 'if) (equal (third body) '(undefined-behavior)))
        `(if ,(canon (second body)) (undefined-behavior) ,(rsxgrv-normal (fourth body)))
        (rsxgrv-normal body)))

  (defun rsxgrv-leaf-p (expr kind leaves)
    (case kind
      (:u32 (or (member expr leaves) (and (integerp expr) (<= 0 expr #xFFFFFFFF))))
      (:bool (and (integerp expr) (<= 0 expr 1)))))

  (defun rsxgrv-unify-hook (pattern subject vars bindings)
    "a kind's (- b) (SHR's count) reads a negative constant shift -n as b = n"
    (if (and (eq (car pattern) '-) (= (length pattern) 2) (member (second pattern) vars) (integerp subject) (< subject 0))
        (unify (second pattern) (- subject) vars bindings)
        :none))

  (defun rsxgrv-host ()
    (list :tiles #'rsxgrv-tiles :leaf-p #'rsxgrv-leaf-p :cost (lambda (op kind) (declare (ignore op kind)) 1)
          :unify-hook #'rsxgrv-unify-hook
          :operand (lambda (kind x) (if (eq kind :u32) `(wrap 32 ,x) x))))

  (defun rsxgrv-cover (body kind lanes)
    "-> cost and plan of BODY (core's vocabulary) as a lane of KIND on the lane variables LANES, every other
     variable a choice made when the program is translated"
    (with-isel-host ((rsxgrv-host))
      (let ((*rewrites* (append *rewrites* *rsxgrv-rewrites*)) (*uwidth-leaf* nil) (*cover-retry-cycles* t)
            (*static-p* (lambda (test) (not (mentions-p test lanes)))))
        (cover (rsxgrv-normal body) kind lanes (make-hash-table :test 'equal)))))

  (defun rsxgrv-uncovered (plan &optional path)
    "the static tests on the way to the first choice of PLAN with no cover, or nil"
    (cond ((null plan) (or (reverse path) '(t)))
          ((eq (car plan) :leaf) nil)
          ((eq (car plan) :static) (or (rsxgrv-uncovered (third plan) (cons (second plan) path))
                                       (rsxgrv-uncovered (fourth plan) (cons (list 'not (second plan)) path))))
          (t (some (lambda (p) (rsxgrv-uncovered p path)) (cddddr plan)))))

  (defun rsxgrv-plan-form (plan kind leafmap)
    "the form building PLAN's nodes (a result of KIND), each step once, a static choice an IF; LEAFMAP
     ((variable . form) ...) the leaves' node ids"
    (let ((done nil) (bindings nil) (n 0))
      (labels ((emit (p kind)
                 (or (cdr (assoc (cons p kind) done :test #'equal))
                     (let ((form
                             (case (car p)
                               (:leaf (let ((x (second p)))
                                        (cond ((integerp x) (if (eq kind :bool) `(rsxgrv-b ,x) `(rsxgrv-c ,x)))
                                              ((assoc x leafmap) (cdr (assoc x leafmap)))
                                              (t (error "rsxgrv: a leaf ~S of no lane" x)))))
                               (:static `(if ,(second p) ,(rsxgrv-plan-form (third p) kind leafmap)
                                             ,(rsxgrv-plan-form (fourth p) kind leafmap)))
                               (t `(grv ,(second p) ,@(mapcar #'emit (cddddr p) (fourth p)))))))
                       (if (atom form)
                           form
                           (let ((v (intern (format nil "%G~D" (incf n)) :isel)))
                             (push (list v form) bindings)
                             (push (cons (cons p kind) v) done)
                             v))))))
        (when (null plan) (error "rsxgrv: a choice with no cover"))
        (let ((result (emit plan kind)))
          (if bindings `(let* ,(reverse bindings) (declare (type u32 ,@(mapcar #'first bindings))) ,result) result)))))

  ;; the lane functions the translator builds: (name lanes kind body): fp.lisp's DEFLANEs (the first
  ;; parameter the lane, the others choices), SHADE-COND-LANE (a bool), and the input and sample forms of
  ;; fp.lisp's FP-INPUT and FP-SAMPLE (an FMAP's lambda)
  (defun rsxgrv-deflane (name kind)
    (let ((entry (or (assoc name *shade-lanes*) (error "rsxgrv: ~S is no lane function" name))))
      (labels ((walk (x)
                 (cond ((atom x) x)
                       ((eq (car x) 'quote) x)
                       ((eq (car x) 'fconst) (f32-bits (float (third x) 1.0)))
                       ((assoc (car x) *shade-lanes*)
                        (destructuring-bind (params body) (rest (assoc (car x) *shade-lanes*))
                          (walk (sublis (mapcar #'cons params (mapcar #'walk (rest x))) body))))
                       (t (mapcar #'walk x)))))
        (list name (second entry) 1 kind (walk (third entry))))))

  ;; a DEFVEC's lane map (its FMAP's lambda): the FMAP's variables the lanes, the vector function's other
  ;; parameters its body reads the choices (vp.lisp's VP-OPERAND-VALUE: (x abs neg))
  (defun rsxgrv-vec-lane (name kind)
    (let* ((entry (or (assoc name *shade-vecs*) (error "rsxgrv: ~S is no vector function" name)))
           (fm (labels ((find-fmap (x) (cond ((atom x) nil)
                                             ((rsxgrv-head-p x "FMAP") x)
                                             (t (some #'find-fmap x)))))
                 (or (find-fmap (third entry)) (error "rsxgrv: ~S has no FMAP" name))))
           (vars (second fm)) (body (third fm))
           (choices (loop for p in (second entry)
                          for n = (if (consp p) (first p) p)
                          when (mentions-p body (list n)) collect n)))
      (list name (append vars choices) (length vars) kind body)))

  (defparameter *rsxgrv-lanes*
    (list (rsxgrv-deflane 'isa.rsx::fp-operand-lane :u32)
          (rsxgrv-vec-lane 'isa.rsx::vp-operand-value :u32)
          (rsxgrv-deflane 'isa.rsx::fp-scale-lane :u32)
          (rsxgrv-deflane 'isa.rsx::fp-half-if :u32)
          (rsxgrv-deflane 'isa.rsx::fp-result-precision :u32)
          (rsxgrv-deflane 'shade-cond-lane :bool)
          ;; FP-INPUT: COL0 and COL1 clamped, (fmap (x) (fsat x) v); an input times WPOS.w
          '(rsxgrv-sat (x) 1 :u32 (fsat x))
          '(rsxgrv-persp (x w) 2 :u32 (fmul :f32 :rne x w))
          ;; FP-SAMPLE's bx2: x * 2 - 1
          `(rsxgrv-bx2 (x) 1 :u32 (fsub :f32 :rne (fmul :f32 :rne x ,(f32-bits 2.0)) ,(f32-bits 1.0)))
          ;; SET_SHADER_PACKER sRGB output encoding
          '(rsxgrv-srgb-encode (x) 1 :u32 (shade-srgb-encode x)))
    "(name params lanes kind body): the first LANES parameters lanes, the others choices"))

(defun rsxgrv-c (x) "the u32 constant X" (declare (type u32 x)) (grv "const" :imm x))
(defun rsxgrv-b (x)
  "the bool constant X"
  (declare (type u32 x))
  (grv-node (grv-kind "const") +grv-bool+ x 0 0 0 0))

;; (define-rsxgrv-lanes): (RSXGRV-LANE-<NAME> lane... choice...) -> the node of the lane function on the
;; lanes' nodes, as covered
(defmacro define-rsxgrv-lanes ()
  `(progn
     ,@(mapcar (lambda (e)
                 (destructuring-bind (name params nlanes kind body) e
                   (let ((lanes (subseq params 0 nlanes)))
                     (multiple-value-bind (cost plan) (rsxgrv-cover body kind lanes)
                       (unless cost (error "rsxgrv: no cover of lane function ~S" name))
                       (let ((miss (rsxgrv-uncovered plan)))
                         (when miss (error "rsxgrv: lane function ~S has no cover where ~S" name miss)))
                       `(defun ,(intern (format nil "RSXGRV-LANE-~A" (symbol-name name)) :isel) ,params
                          ,(format nil "~(~A~) as grv nodes, as covered (~D nodes at most)" name cost)
                          (declare (type u32 ,@params) (ignorable ,@params))
                          ,(rsxgrv-plan-form plan kind (mapcar (lambda (l) (cons l l)) lanes)))))))
               *rsxgrv-lanes*)))

(define-rsxgrv-lanes)

;; (define-rsxgrv-plans isa tag what): (RSXGRV-<TAG>-PLAN index k s) -> the node of component K of what
;; instruction INDEX of ISA (its decoder's number) writes, its sources' components in S (source j's component
;; c at 4j + c), or +GRV-NONE+ when it has no plan; (RSXGRV-<TAG>-USES index) the sources it reads (bit j:
;; source j); *RSXGRV-<TAG>-PLANNED* the instructions covered. The FP's (tag FP), and the vertex program's two
;; slots (VPV the vector operations, VPS the scalar ones: VP-VEC-WRITE and VP-SCA-WRITE are their writes)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun rsxgrv-plans (isa)
    "((insn plans uses) ...): for each instruction of ISA whose written value is taken apart, its four
     components' plans (nil where no cover), the sources they read"
    (loop for insn in (isa-insn-list isa)
          for comps = (rsxgrv-components insn)
          when comps
            collect (let* ((leaves (reduce #'append *rsxgrv-src-leaves*))
                           (plans (mapcar (lambda (c)
                                            (multiple-value-bind (cost plan) (rsxgrv-cover c :u32 leaves)
                                              (and cost (null (rsxgrv-uncovered plan)) plan)))
                                          comps))
                           (uses (loop for j below 3
                                       when (mentions-p comps (nth j *rsxgrv-src-leaves*)) sum (ash 1 j))))
                      (list insn plans uses)))))

(defmacro define-rsxgrv-plans (isa tag what)
  (let ((ps (rsxgrv-plans isa))
        (leafmap (loop for l in (reduce #'append *rsxgrv-src-leaves*) for i from 0 collect (cons l `(aref s ,i))))
        (plan (intern (format nil "RSXGRV-~A-PLAN" tag) :isel)) (covered (intern (format nil "RSXGRV-~A-COVERED" tag) :isel))
        (uses-fn (intern (format nil "RSXGRV-~A-USES" tag) :isel))
        (planned (intern (format nil "*RSXGRV-~A-PLANNED*" tag) :isel)))
    `(progn
       (defun ,plan (index k s)
         ,(format nil "the node of component K of what ~A INDEX writes, on its sources' components S" what)
         (declare (type s32 index) (type u32 k) (type (simple-array u32 (12)) s) (ignorable s))
         (case index
           ,@(loop for (insn plans) in ps
                   when (every #'identity plans)
                     collect `(,(insn-index insn)
                               (case k ,@(loop for p in plans for c from 0
                                               collect `(,c ,(rsxgrv-plan-form p :u32 leafmap)))
                                 (otherwise +grv-none+))))
           (otherwise +grv-none+)))
       (defun ,covered (index)
         ,(format nil "1 when ~A INDEX has a plan" what)
         (declare (type s32 index))
         (case index ,@(loop for (insn plans) in ps when (every #'identity plans) collect `(,(insn-index insn) 1))
           (otherwise 0)))
       (defun ,uses-fn (index)
         ,(format nil "the sources ~A INDEX's plan reads (bit j: source j)" what)
         (declare (type s32 index))
         (case index ,@(loop for (insn plans uses) in ps when (every #'identity plans) collect `(,(insn-index insn) ,uses))
           (otherwise 0)))
       (defparameter ,planned ',(loop for (insn plans) in ps when (every #'identity plans)
                                      collect (insn-name insn))
         ,(format nil "the ~As covered (for the docs and the test)" what)))))

(define-rsxgrv-plans isa.rsx::rsx-fp fp "FP instruction")
(define-rsxgrv-plans isa.rsx::rsx-vpv vpv "VP vector operation")
(define-rsxgrv-plans isa.rsx::rsx-vps vps "VP scalar operation")

;;; ---- run time: the reasons a program is refused

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *rsxgrv-reasons*
    '((+rsxgrv-r-op+ "an operation the decoder does not know")
      (+rsxgrv-r-cover+ "an operation no grv kind covers")
      (+rsxgrv-r-cal+ "CAL: not done (the Cg compiler does not use it)")
      (+rsxgrv-r-bem+ "a bump-mapped sample (TEXBEM TXPBEM BEMLUM TIMESWTEX): not done")
      (+rsxgrv-r-end+ "no end bit within 4096 slots")
      (+rsxgrv-r-nest+ "a structure (IFE, LOOP, REP) that is not nested in the one around it, or a jump back")
      (+rsxgrv-r-ifs+ "more than 8 IFEs nested")
      (+rsxgrv-r-values+ "a structure that changes more values than a region's results hold (252)")
      (+rsxgrv-r-full+ "a graph past grv's capacity")
      (+rsxgrv-r-vp-bra+ "VP BRA: a branch to the address register's value, a slot each lane computes")
      (+rsxgrv-r-vp-op+ "a vertex operation no grv kind covers")
      (+rsxgrv-r-vp-loops+ "VP backward branches whose loops overlap without nesting")
      (+rsxgrv-r-vp-deep+ "VP loops and calls nested deeper than 31"))
    "(name text): why a program is not a graph; *RSXGRV-WHY* is a name's number + 1"))

(defmacro define-rsxgrv-reasons ()
  `(progn ,@(loop for (name) in *rsxgrv-reasons* for i from 1 collect `(defconstant ,name ,i))))
(define-rsxgrv-reasons)

(defmacro rsxgrv-why-text (i)
  `(case ,i ,@(loop for (nil text) in *rsxgrv-reasons* for k from 1 collect `(,k (host-write-string ,text)))
     (otherwise (host-write-string "none"))))

(defun rsxgrv-why-say (i)
  "reason I written"
  (declare (type u32 i))
  (rsxgrv-why-text i)
  nil)

(declaim (type u32 *rsxgrv-why* *rsxgrv-untranslated*))
(defparameter *rsxgrv-why* 0 "0, or why the last program was not made a graph (a +RSXGRV-R-...+)")
(defparameter *rsxgrv-untranslated* 0 "instructions skipped as untranslated in stage-key mode")

(defun rsxgrv-refuse (i)
  "the program is refused for reason I (the first reason kept)"
  (declare (type u32 i))
  (when (= *rsxgrv-why* 0) (setq *rsxgrv-why* i))
  nil)

;;; ---- run time: the program's state as node ids
;;;
;;; A slot of the state: 0..255 R0..R63's words (component c of R n at 4n + c, the bits), 256..263 the
;;; condition registers, 264 the lane killed (a bool), 265 done (RET), 266..269 broken out of loop
;;; level l (BRK). A half's value (H): *RG-HX* 2w + h, the f32 node word w's half h was packed from
;;; (its bits F2H of it), or +GRV-NONE+ (the bits are the word's).

(defconstant +rg-cc+ 256)
(defconstant +rg-killed+ 264)
(defconstant +rg-done+ 265)
(defconstant +rg-broke+ 266)
(defconstant +rg-slots+ 270)
(defconstant +rg-levels+ 16 "IFEs (8) and loops (4) nested, and the top")

(declaim (type (simple-array u32 (270)) *rg-st*) (type (simple-array u32 (512)) *rg-hx*)
         (type (simple-array u32 (4320)) *rg-save* *rg-list*) (type (simple-array u32 (8192)) *rg-save-hx*)
         (type (simple-array u8 (270)) *rg-mark*) (type (simple-array u32 (4)) *rg-al*)
         (type (simple-array u32 (12)) *rg-s*) (type (simple-array u32 (16)) *rg-scan-end*)
         (type (simple-array (unsigned-byte 16) (1024)) *rg-slot-const*)
         (type rsx-shade-key *rg-key*)
         (type u32 *rg-address* *rg-ip* *rg-loops* *rg-ifs* *rg-level* *rg-off* *rg-on* *rg-key-mode* *rg-const-count*))
(defvar *rg-st* (make-array 270 :element-type 'u32 :initial-element 0))
(defvar *rg-hx* (make-array 512 :element-type 'u32 :initial-element 0))
(defvar *rg-save* (make-array 4320 :element-type 'u32 :initial-element 0) "a level's state saved")
(defvar *rg-save-hx* (make-array 8192 :element-type 'u32 :initial-element 0))
(defvar *rg-list* (make-array 4320 :element-type 'u32 :initial-element 0)
  "a level's slots a structure may change, in order (RG-SCAN)")
(defvar *rg-mark* (make-array 270 :element-type 'u8 :initial-element 0))
(defvar *rg-al* (make-array 4 :element-type 'u32 :initial-element 0) "loop level l's index aL, a node")
(defvar *rg-s* (make-array 12 :element-type 'u32 :initial-element 0) "the sources' components of an operation")
(defvar *rg-scan-end* (make-array 16 :element-type 'u32 :initial-element 0))
(defvar *rg-slot-const* (make-array 1024 :element-type '(unsigned-byte 16) :initial-element 0))
(defvar *rg-key* (make-rsx-shade-key))
(defparameter *rg-address* 0)
(defparameter *rg-ip* 0 "the slot being translated")
(defparameter *rg-loops* 0)
(defparameter *rg-ifs* 0)
(defparameter *rg-level* 0)
(defparameter *rg-off* 0 "the lanes that have left (done, or broken out of a loop): a bool node")
(defparameter *rg-on* 0 "its negation")
(defparameter *rg-key-mode* 0 "1: translating with RSX-SHADE-KEY (packed FP constants, tex-control, two-side, origin)")
(defparameter *rg-const-count* 0)

(defmacro rsxgrv-ix (name)
  "the FP decoder's number of instruction NAME"
  (insn-index (find-insn 'isa.rsx::rsx-fp (intern (symbol-name name) :isa.rsx))))

(defun rg-const-p (x v) (declare (type u32 x v)) (and (grv-const-p x) (= (grv-imm-of x) v)))

(defun rg-slot-type (slot) (declare (type u32 slot)) (if (>= slot +rg-killed+) +grv-bool+ +grv-u32+))

(defun rg-refresh ()
  "*RG-OFF* and *RG-ON* from the flags: done, or broken out of a loop around"
  (let ((off (aref *rg-st* +rg-done+)))
    (declare (type u32 off))
    (dotimes (l *rg-loops*) (setq off (grv "bor" off (aref *rg-st* (+ +rg-broke+ l)))))
    (setq *rg-off* off *rg-on* (grv "bnot" off)))
  nil)

(defun rg-set-word (w v)
  "word W := V, its halves' values no longer known"
  (declare (type u32 w v))
  (setf (aref *rg-st* w) v (aref *rg-hx* (* 2 w)) +grv-none+ (aref *rg-hx* (+ (* 2 w) 1)) +grv-none+)
  nil)

;;; ---- the halves (FP-READ-H, FP-WRITE-H)

(defun rg-half-bits (w h)
  "the f16 bits of word W's half H (0 low)"
  (declare (type u32 w h))
  (let ((x (aref *rg-hx* (+ (* 2 w) h))) (v (aref *rg-st* w)))
    (declare (type u32 x v))
    (cond ((/= x +grv-none+) (grv "f2h" x))
          ((= h 0) (grv "and" v (rsxgrv-c #xFFFF)))
          (t (grv "shr" v (rsxgrv-c 16))))))

(defun rg-read-h (hreg c)
  "component C of half register HREG as an f32: its value through f16 where known, else its bits"
  (declare (type u32 hreg c))
  (let* ((w (+ (* 4 (ash hreg -1)) (* 2 (logand hreg 1)) (ash c -1))) (h (logand c 1))
         (x (aref *rg-hx* (+ (* 2 w) h))))
    (declare (type u32 w h x))
    (cond ((/= x +grv-none+) (grv "fquant16" x))
          ((= h 0) (grv "h2f" (aref *rg-st* w)))
          (t (grv "h2f" (grv "shr" (aref *rg-st* w) (rsxgrv-c 16)))))))

(defun rg-write-h (hreg c v wc)
  "component C of half register HREG := the f32 V through f16, where the bool WC holds"
  (declare (type u32 hreg c v wc))
  (let* ((w (+ (* 4 (ash hreg -1)) (* 2 (logand hreg 1)) (ash c -1))) (h (logand c 1))
         (at (+ (* 2 w) h)) (old (aref *rg-hx* at)) (other (rg-half-bits w (- 1 h))) (bits 0))
    (declare (type u32 w h at old other bits))
    (cond ((rg-const-p wc 1) (setf (aref *rg-hx* at) v) (setq bits (grv "f2h" v)))
          ((/= old +grv-none+)
           (let ((x (grv "select" wc v old)))
             (declare (type u32 x))
             (setf (aref *rg-hx* at) x)
             (setq bits (grv "f2h" x))))
          (t (setq bits (grv "select" wc (grv "f2h" v) (rg-half-bits w h)))))
    (setf (aref *rg-st* w)
          (if (= h 0)
              (grv "or" bits (grv "shl" other (rsxgrv-c 16)))
              (grv "or" other (grv "shl" bits (rsxgrv-c 16))))))
  nil)

;;; ---- sources (FP-OPERAND, FP-INPUT) and conditions

(declaim (type u32 *rsxgrv-wpos-w-input*))
(defparameter *rsxgrv-wpos-w-input* 0
  "0: WPOS.w is input 3, the window position's as the rasterizer gives it (1 / w, linear on the screen); else the
   reciprocal of input N: a GPU host that interpolates each vertex's clip w with perspective there (a8raster.lisp),
   whose interpolation of w is 1 / (1 / w linear)")

(defun rg-wpos-w ()
  "WPOS.w, the input FP-INPUT multiplies a perspective texture coordinate by"
  (if (= *rsxgrv-wpos-w-input* 0) (grv "input" :imm 3) (grv "frcp" (grv "input" :imm *rsxgrv-wpos-w-input*))))

(defun rg-input-raw (i c insn)
  "component C of input I as FP-INPUT gives it (I < 15)"
  (declare (type u32 i c) (type (unsigned-byte 128) insn))
  (let ((v (cond ((and (= i 0) (= c 3)) (rg-wpos-w))
                 ((and (= *rg-key-mode* 1) (= i 0) (= c 1) (= (rsk-window-origin *rg-key*) 1))
                  (grv "fsub" (grv "cbank" (rsxgrv-c 1) :imm 1) (grv "input" :imm 1)))
                 ((and (= *rg-key-mode* 1) (or (= i 1) (= i 2)) (= (rsk-two-side *rg-key*) 1))
                  (grv "select" (grv "flt" (rsxgrv-c 0) (grv "input" :imm 56))
                       (grv "input" :imm (+ (* 4 i) c))
                       (grv "input" :imm (+ (* 4 (+ i 14)) c))))
                 (t (grv "input" :imm (+ (* 4 i) c))))))
    (declare (type u32 v))
    (cond ((or (= i 1) (= i 2)) (rsxgrv-lane-rsxgrv-sat v))
          ((and (>= i 4) (<= i 13) (= (ldb (byte 1 31) insn) 1)) (rsxgrv-lane-rsxgrv-persp v (rg-wpos-w)))
          (t v))))

(defun rg-src (insn k)
  "source K of INSN, its components to *RG-S* 4K .. 4K + 3 (FP-OPERAND)"
  (declare (type (unsigned-byte 128) insn) (type u32 k))
  (let* ((at (case k (0 64) (1 32) (otherwise 0)))
         (operand (ldb (byte 18 at) insn))
         (type (ldb (byte 2 0) operand)) (index (ldb (byte 6 2) operand)) (fp16 (ldb (byte 1 8) operand))
         (sel (ldb (byte 8 9) operand)) (neg (ldb (byte 1 17) operand))
         (prec (ldb (byte 3 (case k (0 51) (1 54) (otherwise 57))) insn))
         (abs (ldb (byte 1 (case k (0 93) (1 50) (otherwise 18))) insn)))
    (declare (type u32 operand type index fp16 sel neg prec abs))
    (when (and (= type 0) (= fp16 1) (= prec 1)) (setq prec 0))
    (dotimes (c 4)
      (let ((j (ldb (byte 2 (* 2 c)) sel)) (v 0))
        (declare (type u32 j v))
        (cond ((= type 0)
               (setq v (rsxgrv-lane-fp-operand-lane (if (= fp16 1) (rg-read-h index j) (aref *rg-st* (+ (* 4 index) j)))
                                                    prec abs neg)))
              ((= type 1)
               (if (= (ldb (byte 1 30) insn) 0)
                   (let ((i (ldb (byte 4 109) insn)))
                     (declare (type u32 i))
                     (setq v (rsxgrv-lane-fp-operand-lane (if (< i 15) (rg-input-raw i j insn) (rsxgrv-c 0))
                                                          (if (or (< i 4) (> i 13)) 0 prec) abs neg)))
                   ;; TEX(areg + aL): the innermost loop's index (0 outside loops); 4 + areg + aL an input
                   ;; while it is below 15 (aL an unsigned word: no wrap), each input's value chosen
                   (let* ((areg (ldb (byte 11 19) insn))
                          (al (if (> *rg-loops* 0) (aref *rg-al* (- *rg-loops* 1)) (rsxgrv-c 0)))
                          (i (grv "add" al (rsxgrv-c (+ 4 areg)))))
                     (declare (type u32 areg al i))
                     (setq v (rsxgrv-lane-fp-operand-lane (rsxgrv-c 0) 0 abs neg))
                     (when (<= areg 10)
                       (let ((in (grv "ule" al (rsxgrv-c (- 10 areg)))))
                         (declare (type u32 in))
                         (dotimes (n 15)
                           (when (>= n (+ 4 areg))
                             (setq v (grv "select" (grv "band" in (grv "eq" i (rsxgrv-c n)))
                                          (rsxgrv-lane-fp-operand-lane (rg-input-raw n j insn)
                                                                       (if (or (< n 4) (> n 13)) 0 prec) abs neg)
                                          v)))))))))
              ((= type 2)
               (let ((ci (if (= *rg-key-mode* 1)
                             (+ (* 4 (+ +rsx-fp-params+ (aref *rg-slot-const* (min (+ *rg-ip* 1) 1023)))) j)
                             (+ (* 4 (logand (+ *rg-ip* 1) 511)) j))))
                 (declare (type u32 ci))
                 (setq v (rsxgrv-lane-fp-operand-lane (grv "cbank" (rsxgrv-c ci) :imm 1) prec abs neg))))
              (t (setq v (rsxgrv-lane-fp-operand-lane (rsxgrv-c 0) prec abs neg))))
        (setf (aref *rg-s* (+ (* 4 k) c)) v))))
  nil)

(defun rg-cond-lane (insn c)
  "component C of INSN's condition (FP-COND-LANES): a bool node"
  (declare (type (unsigned-byte 128) insn) (type u32 c))
  (let ((code (ldb (byte 3 82) insn)))
    (declare (type u32 code))
    (cond ((= code 7) (rsxgrv-b 1))
          ((= code 0) (rsxgrv-b 0))
          (t (rsxgrv-lane-shade-cond-lane
              (aref *rg-st* (+ +rg-cc+ (* 4 (ldb (byte 1 95) insn)) (ldb (byte 2 (+ 85 (* 2 c))) insn))) code)))))

(defun rg-cond-any (insn)
  "a flow operation's condition: any component (FP-COND-ANY)"
  (declare (type (unsigned-byte 128) insn))
  (grv "bor" (grv "bor" (rg-cond-lane insn 0) (rg-cond-lane insn 1))
       (grv "bor" (rg-cond-lane insn 2) (rg-cond-lane insn 3))))

;;; ---- the writeback (FP-WRITE-RESULT), V's components in *RG-S* 0..3

(defun rg-write (insn)
  (declare (type (unsigned-byte 128) insn))
  (when (= (ldb (byte 3 82) insn) 0) (return-from rg-write nil))
  (let ((scale (ldb (byte 3 60) insn)) (mask (ldb (byte 4 105) insn)) (ccm (ldb (byte 1 94) insn))
        (setcc (ldb (byte 1 104) insn)) (dh (ldb (byte 1 103) insn)) (prec (ldb (byte 2 118) insn))
        (sat (ldb (byte 1 127) insn)) (ex (if (isa.rsx::fp-exempt-p (isa.rsx:fp-opcode insn)) 1 0))
        (dreg (ldb (byte 6 97) insn)) (nodst (ldb (byte 1 126) insn)))
    (declare (type u32 scale mask ccm setcc dh prec sat ex dreg nodst))
    ;; the write's lanes, all read before the condition register is written
    (dotimes (c 4) (setf (aref *rg-s* (+ 4 c)) (grv "band" (rg-cond-lane insn c) *rg-on*)))
    (dotimes (c 4)
      (when (logbitp c mask)
        (let* ((v (aref *rg-s* c)) (wc (aref *rg-s* (+ 4 c)))
               (scaled (rsxgrv-lane-fp-scale-lane v scale)))
          (declare (type u32 v wc scaled))
          ;; the condition register gets the scaled value (no destination) or the register's result
          (when (= nodst 0)
            (let ((r (rsxgrv-lane-fp-result-precision (rsxgrv-lane-fp-half-if scaled dh) dh prec sat ex)))
              (declare (type u32 r))
              (if (= dh 1)
                  (rg-write-h dreg c r wc)
                  (let ((w (+ (* 4 dreg) c)))
                    (declare (type u32 w))
                    (rg-set-word w (grv "select" wc r (aref *rg-st* w)))))
              (setq scaled r)))
          (when (= setcc 1)
            (let ((w (+ +rg-cc+ (* 4 ccm) c)))
              (declare (type u32 w))
              (setf (aref *rg-st* w) (grv "select" wc scaled (aref *rg-st* w)))))))))
  nil)

;;; ---- one operation

(defun rsx-copy-key (dst src)
  "copy RSX-SHADE-KEY fields from SRC into DST (ctil does not replace struct globals)"
  (declare (type rsx-shade-key dst src))
  (setf (rsk-output-mask dst) (rsk-output-mask src)
        (rsk-clip-control dst) (rsk-clip-control src)
        (rsk-shader-control dst) (rsk-shader-control src)
        (rsk-two-side dst) (rsk-two-side src)
        (rsk-flat dst) (rsk-flat src)
        (rsk-targets dst) (rsk-targets src)
        (rsk-alpha-test dst) (rsk-alpha-test src)
        (rsk-alpha-func dst) (rsk-alpha-func src)
        (rsk-window-origin dst) (rsk-window-origin src)
        (rsk-srgb-output dst) (rsk-srgb-output src)
        (rsk-debug dst) (rsk-debug src))
  (dotimes (i 4) (setf (aref (rsk-vtex-kind dst) i) (aref (rsk-vtex-kind src) i)))
  (dotimes (i 10) (setf (aref (rsk-texcoord-control dst) i) (aref (rsk-texcoord-control src) i)))
  (dotimes (i 16)
    (setf (aref (rsk-tex-kind dst) i) (aref (rsk-tex-kind src) i)
          (aref (rsk-tex-control dst) i) (aref (rsk-tex-control src) i)
          (aref (rsk-tex-remap dst) i) (aref (rsk-tex-remap src) i)))
  nil)

(defun rg-srgb-decode (x)
  "sRGB to linear on f32 bits node X (SHADE-SRGB-DECODE)"
  (declare (type u32 x))
  (let* ((lo (grv "fdiv" x (rsxgrv-c #x414EB852)))
         (hi (grv "fpow" (grv "fdiv" (grv "fadd" x (rsxgrv-c #x3D6147AE)) (rsxgrv-c #x3F870A3D)) (rsxgrv-c #x4019999A))))
    (declare (type u32 lo hi))
    (grv "select" (grv "fle" x (rsxgrv-c #x3D25AEC3)) lo hi)))

(defun rg-kind-dim (kind)
  (declare (type u32 kind))
  (case kind (2 (gfx-code shade-dim dim-3d)) ((3 5) (gfx-code shade-dim dim-cube)) (otherwise (gfx-code shade-dim dim-2d))))

(defun rg-kind-flags (kind)
  (declare (type u32 kind))
  (if (or (= kind 4) (= kind 5)) +shade-sample-shadow+ 0))

(defun rg-sample (insn index)
  "TEX TXP TXD TXL TXB (FP-SAMPLE): the components to *RG-S* 0..3"
  (declare (type (unsigned-byte 128) insn) (type s32 index))
  (rg-src insn 0)
  (let* ((unit (ldb (byte 4 113) insn))
         (dim (if (= *rg-key-mode* 1) (rg-kind-dim (aref (rsk-tex-kind *rg-key*) unit)) (gfx-code shade-dim dim-2d)))
         (ctl (if (= *rg-key-mode* 1) (aref (rsk-tex-control *rg-key*) unit) 0))
         (lod (gfx-code shade-lod implicit))
         (flags (if (= *rg-key-mode* 1)
                    (logior (rg-kind-flags (aref (rsk-tex-kind *rg-key*) unit)) (if (logbitp 12 ctl) +shade-sample-texels+ 0))
                    0))
         (n 4))
    (declare (type u32 unit dim ctl lod flags n))
    (cond ((= index (rsxgrv-ix txp)) (setq flags (logior flags +shade-sample-project+)))
          ((= index (rsxgrv-ix txd)) (rg-src insn 1) (rg-src insn 2) (setq lod (gfx-code shade-lod gradient) n 10))
          ((= index (rsxgrv-ix txl)) (rg-src insn 1) (setq lod (gfx-code shade-lod explicit) n 5))
          ((= index (rsxgrv-ix txb)) (rg-src insn 1) (setq lod (gfx-code shade-lod bias) n 5)))
    ;; s t r q, then the level or bias (source 1's x), or dx's s t r (source 1) and dy's (source 2)
    (dotimes (k 4) (grv-stage k (aref *rg-s* k)))
    (cond ((= n 5) (grv-stage 4 (aref *rg-s* 4)))
          ((= n 10) (dotimes (k 3) (grv-stage (+ 4 k) (aref *rg-s* (+ 4 k))) (grv-stage (+ 7 k) (aref *rg-s* (+ 8 k))))))
    (let ((smp (grv-sample unit dim lod flags n)))
      (declare (type u32 smp))
      (dotimes (c 4) (setf (aref *rg-s* c) (grv-out smp c +grv-u32+)))
      (when (= *rg-key-mode* 1)
        (when (logbitp 14 ctl)
          (let* ((p (grv "fmul" (rsxgrv-lane-rsxgrv-sat (aref *rg-s* 0)) (rsxgrv-c #x4B7FFFFF))) ; F32-ROUND-HALF-UP of it:
                 (z24 (grv "f2u" (grv "select" (grv "flt" p (rsxgrv-c #x4B000000)) (grv "fadd" p (rsxgrv-c #x3F000000)) p)))
                 (inv (rsxgrv-c #x3B808081))
                 (rf (grv "fmul" (grv "u2f" (grv "and" (grv "shr" z24 (rsxgrv-c 8)) (rsxgrv-c 255))) inv))
                 (gf (grv "fmul" (grv "u2f" (grv "and" z24 (rsxgrv-c 255))) inv))
                 (bf (rsxgrv-c 0))
                 (af (if (logbitp 15 ctl)
                         (rsxgrv-c #x3F800000)
                         (grv "fmul" (grv "u2f" (grv "and" (grv "shr" z24 (rsxgrv-c 16)) (rsxgrv-c 255))) inv)))
                 (rm (aref (rsk-tex-remap *rg-key*) unit)))
            (declare (type u32 p z24 inv rf gf bf af rm))
            (dotimes (c 4)
              (setf (aref *rg-s* c)
                    (case (ldb (byte 3 (* 3 c)) rm)
                      (2 (rsxgrv-c #x3F800000)) (3 rf) (4 gf) (5 bf) (6 af) (otherwise (rsxgrv-c 0)))))))
        (unless (= (ldb (byte 4 4) ctl) 0)
          (dotimes (c 4)
            (when (logbitp (+ 4 c) ctl)
              (let* ((b (grv "fmul" (aref *rg-s* c) (rsxgrv-c #x437F0000)))
                     (s (grv "select" (grv "fle" (rsxgrv-c #x42FF0000) b) (grv "fsub" b (rsxgrv-c #x43800000)) b)))
                (declare (type u32 b s))
                (setf (aref *rg-s* c) (grv "fmax2" (grv "fdiv" s (rsxgrv-c #x42FE0000)) (rsxgrv-c #xBF800000)))))))
        (unless (= (ldb (byte 4 8) ctl) 0)
          (dotimes (c 4)
            (when (logbitp (+ 8 c) ctl)
              (setf (aref *rg-s* c) (rg-srgb-decode (aref *rg-s* c)))))))
      (let ((bx (logior (ldb (byte 4 0) ctl) (if (= (ldb (byte 1 117) insn) 1) 15 0))))
        (declare (type u32 bx))
        (unless (= bx 0)
          (dotimes (c 4)
            (when (logbitp c bx) (setf (aref *rg-s* c) (rsxgrv-lane-rsxgrv-bx2 (aref *rg-s* c)))))))
      (when (logbitp 13 ctl)
        (setf (aref *rg-st* +rg-killed+)
              (grv "bor" (aref *rg-st* +rg-killed+) (grv "band" (grv "feq" (aref *rg-s* 3) (rsxgrv-c 0)) *rg-on*))))))
  nil)

(defun rg-op (insn)
  "an operation that is not flow"
  (declare (type (unsigned-byte 128) insn))
  (let ((index (isa.rsx:fp-decode insn)))
    (declare (type s32 index))
    (cond ((< index 0) (rsxgrv-refuse +rsxgrv-r-op+))
          ((or (= index (rsxgrv-ix nop)) (= index (rsxgrv-ix fenct)) (= index (rsxgrv-ix fencb))) nil)
          ((= (ldb (byte 3 82) insn) 0) nil)     ; never written
          ((or (= index (rsxgrv-ix texbem)) (= index (rsxgrv-ix txpbem)) (= index (rsxgrv-ix bemlum))
               (= index (rsxgrv-ix timeswtex)))
           (if (= *rg-key-mode* 1)
               (setq *rsxgrv-untranslated* (+ *rsxgrv-untranslated* 1))
               (rsxgrv-refuse +rsxgrv-r-bem+)))
          ((or (= index (rsxgrv-ix tex)) (= index (rsxgrv-ix txp)) (= index (rsxgrv-ix txd))
               (= index (rsxgrv-ix txl)) (= index (rsxgrv-ix txb)))
           (rg-sample insn index)
           (rg-write insn))
          ((or (= index (rsxgrv-ix ddx)) (= index (rsxgrv-ix ddy)))
           (rg-src insn 0)
           (dotimes (c 4)
             (setf (aref *rg-s* c) (if (= index (rsxgrv-ix ddx)) (grv "ddx" (aref *rg-s* c)) (grv "ddy" (aref *rg-s* c)))))
           (rg-write insn))
          (t (let ((uses (rsxgrv-fp-uses index)))
               (declare (type u32 uses))
               (if (= (rsxgrv-fp-covered index) 0)
                   (rsxgrv-refuse +rsxgrv-r-cover+)
                   (progn
                     (dotimes (k 3) (when (logbitp k uses) (rg-src insn k)))
                     (let ((v0 (rsxgrv-fp-plan index 0 *rg-s*)) (v1 (rsxgrv-fp-plan index 1 *rg-s*))
                           (v2 (rsxgrv-fp-plan index 2 *rg-s*)) (v3 (rsxgrv-fp-plan index 3 *rg-s*)))
                       (declare (type u32 v0 v1 v2 v3))
                       (setf (aref *rg-s* 0) v0 (aref *rg-s* 1) v1 (aref *rg-s* 2) v2 (aref *rg-s* 3) v3))
                     (rg-write insn)))))))
  nil)

;;; ---- the structures

(defun rg-mark-insn (insn depth)
  "mark the slots INSN may change (DEPTH: the loops around it inside the range scanned, 0 none)"
  (declare (type (unsigned-byte 128) insn) (type u32 depth))
  (let ((op (isa.rsx:fp-opcode insn)) (mask (ldb (byte 4 105) insn)))
    (declare (type u32 op mask))
    (cond ((= op #x12) (setf (aref *rg-mark* +rg-killed+) 1))
          ((= op #x45) (setf (aref *rg-mark* +rg-done+) 1))
          ((= op #x40) (when (and (= depth 0) (> *rg-loops* 0)) (setf (aref *rg-mark* (+ +rg-broke+ *rg-loops* -1)) 1)))
          ((isa.rsx:fp-flow-p op) nil)
          (t (dotimes (c 4)
               (when (logbitp c mask)
                 (when (= (ldb (byte 1 126) insn) 0)
                   (let ((d (ldb (byte 6 97) insn)))
                     (declare (type u32 d))
                     (setf (aref *rg-mark* (if (= (ldb (byte 1 103) insn) 1)
                                               (+ (* 4 (ash d -1)) (* 2 (logand d 1)) (ash c -1))
                                               (+ (* 4 d) c)))
                           1)))
                 (when (= (ldb (byte 1 104) insn) 1)
                   (setf (aref *rg-mark* (+ +rg-cc+ (* 4 (ldb (byte 1 94) insn)) c)) 1)))))))
  nil)

(defun rg-scan (from to level)
  "the slots the code of slots FROM .. TO - 1 may change, to *RG-LIST* of LEVEL -> their count"
  (declare (type u32 from to level))
  (dotimes (k +rg-slots+) (setf (aref *rg-mark* k) 0))
  (let ((s from) (depth 0) (n 0))
    (declare (type u32 s depth n))
    (loop
      (when (>= s to) (return))
      (loop (if (and (> depth 0) (>= s (aref *rg-scan-end* (- depth 1)))) (setq depth (- depth 1)) (return)))
      (let* ((insn (isa.rsx:fp-fetch *rg-address* s)) (op (isa.rsx:fp-opcode insn)))
        (declare (type u32 op))
        (rg-mark-insn insn depth)
        (when (and (or (= op #x43) (= op #x44)) (< depth 16))
          (setf (aref *rg-scan-end* depth) (ash (ldb (byte 32 0) insn) -2))
          (setq depth (+ depth 1)))
        (setq s (+ s 1 (isa.rsx:fp-has-constant insn)))))
    (dotimes (k +rg-slots+)
      (when (= (aref *rg-mark* k) 1)
        (setf (aref *rg-list* (+ (* level +rg-slots+) n)) k)
        (setq n (+ n 1))))
    n))

(defun rg-save (level)
  (declare (type u32 level))
  (dotimes (k +rg-slots+) (setf (aref *rg-save* (+ (* level +rg-slots+) k)) (aref *rg-st* k)))
  (dotimes (k 512) (setf (aref *rg-save-hx* (+ (* level 512) k)) (aref *rg-hx* k)))
  nil)

(defun rg-restore (level)
  (declare (type u32 level))
  (dotimes (k +rg-slots+) (setf (aref *rg-st* k) (aref *rg-save* (+ (* level +rg-slots+) k))))
  (dotimes (k 512) (setf (aref *rg-hx* k) (aref *rg-save-hx* (+ (* level 512) k))))
  (rg-refresh)
  nil)

(defun rg-stage-list (level n)
  "the current values of LEVEL's N slots staged"
  (declare (type u32 level n))
  (dotimes (k n) (grv-stage k (aref *rg-st* (aref *rg-list* (+ (* level +rg-slots+) k)))))
  nil)

(defun rg-take-outs (level n x)
  "LEVEL's N slots := the outputs of the γ or θ X; a word that changed has no half values known"
  (declare (type u32 level n x))
  (dotimes (k n)
    (let* ((slot (aref *rg-list* (+ (* level +rg-slots+) k))) (v (grv-out x k (rg-slot-type slot))))
      (declare (type u32 slot v))
      (unless (= v (aref *rg-st* slot))
        (if (< slot +rg-cc+) (rg-set-word slot v) (setf (aref *rg-st* slot) v)))))
  (rg-refresh)
  nil)

(defun rg-ife (insn next to)
  "IFE at the slot before NEXT, in a range ending at TO -> the slot after it"
  (declare (type (unsigned-byte 128) insn) (type u32 next to))
  (let* ((else (ash (ldb (byte 31 32) insn) -2)) (end (ash (ldb (byte 32 0) insn) -2)) (cont (max else end))
         (level *rg-level*))
    (declare (type u32 else end cont level))
    (when (or (< else next) (> cont to) (>= level (- +rg-levels+ 1)))
      (rsxgrv-refuse +rsxgrv-r-nest+)
      (return-from rg-ife to))
    (when (and (< else end) (>= *rg-ifs* 8))
      (rsxgrv-refuse +rsxgrv-r-ifs+)
      (return-from rg-ife to))
    (let ((n (rg-scan next cont level)) (p (grv "band" (rg-cond-any insn) *rg-on*)))
      (declare (type u32 n p))
      (when (> n 252) (rsxgrv-refuse +rsxgrv-r-values+) (return-from rg-ife to))
      (rg-save level)
      (setq *rg-level* (+ level 1) *rg-ifs* (+ *rg-ifs* (if (< else end) 1 0)))
      ;; FP-RUN: where the condition holds, NEXT .. ELSE (then END); else ELSE .. END
      (let ((then (grv-region-open)) (other 0))
        (declare (type u32 then other))
        (rg-range next else)
        (rg-stage-list level n)
        (grv-region-close then n)
        (rg-restore level)
        (setq other (grv-region-open))
        (rg-range else cont)
        (rg-stage-list level n)
        (grv-region-close other n)
        (rg-restore level)
        (setq *rg-level* level *rg-ifs* (- *rg-ifs* (if (< else end) 1 0)))
        (rg-take-outs level n (grv-gamma p then other))))
    cont))

(defun rg-loop (insn next to)
  "LOOP or REP at the slot before NEXT -> the slot after it"
  (declare (type (unsigned-byte 128) insn) (type u32 next to))
  (let* ((end (ash (ldb (byte 32 0) insn) -2)) (count (ldb (byte 8 34) insn)) (start (ldb (byte 8 42) insn))
         (step (wrap 32 (sext 8 (ldb (byte 8 51) insn)))) (level *rg-level*) (d *rg-loops*))
    (declare (type u32 end count start step level d))
    (when (or (< end next) (> end to) (>= level (- +rg-levels+ 1)))
      (rsxgrv-refuse +rsxgrv-r-nest+)
      (return-from rg-loop to))
    ;; FP-ENTER-LOOP: no turn for a count of 0 or a fifth loop; else a lane enters where the condition holds
    (when (or (= count 0) (>= d 4)) (return-from rg-loop end))
    (let ((entry (rg-cond-any insn)))
      (declare (type u32 entry))
      (when (rg-const-p entry 0) (return-from rg-loop end))
      ;; a BRK in the body (not in a loop inside it) is the loop's own: its flag is carried apart
      (setq *rg-loops* 0)
      (let* ((nl (rg-scan next end level)) (n (+ nl 3)) (own (+ +rg-broke+ d)))
        (declare (type u32 nl n own))
        (setq *rg-loops* d)
        (when (> (+ n 1) 252) (rsxgrv-refuse +rsxgrv-r-values+) (return-from rg-loop end))
        (rg-save level)
        (setq *rg-level* (+ level 1))
        ;; the body: the slots it changes, its own break flag, the turn's count, aL
        (let ((r (grv-theta-open n)))
          (declare (type u32 r))
          (dotimes (k nl)
            (let ((slot (aref *rg-list* (+ (* level +rg-slots+) k))))
              (declare (type u32 slot))
              (if (< slot +rg-cc+)
                  (rg-set-word slot (grv-arg r k +grv-u32+))
                  (setf (aref *rg-st* slot) (grv-arg r k (rg-slot-type slot))))))
          (setf (aref *rg-st* own) (grv-arg r nl +grv-bool+))
          (let ((turn (grv-arg r (+ nl 1) +grv-u32+)) (al (grv-arg r (+ nl 2) +grv-u32+)))
            (declare (type u32 turn al))
            (setf (aref *rg-al* d) al)
            (setq *rg-loops* (+ d 1))
            (rg-refresh)
            (rg-range next end)
            (let* ((turn1 (grv "add" turn (rsxgrv-c 1))) (al1 (grv "add" al (rsxgrv-c step)))
                   (go (grv "band" (grv "ult" turn1 (rsxgrv-c count)) *rg-on*)))
              (declare (type u32 turn1 al1 go))
              (rg-stage-list level nl)
              (grv-stage nl (aref *rg-st* own))
              (grv-stage (+ nl 1) turn1)
              (grv-stage (+ nl 2) al1)
              (grv-stage n go)
              (grv-region-close r (+ n 1))))
          ;; the initial values: the state before, the lane not entered (broken out), turn 0, aL = start
          (setq *rg-loops* d)
          (rg-restore level)
          (let ((notin (grv "bnot" entry)) (c0 (rsxgrv-c 0)) (cs (rsxgrv-c start)))
            (declare (type u32 notin c0 cs))
            (rg-stage-list level nl)
            (grv-stage nl notin)
            (grv-stage (+ nl 1) c0)
            (grv-stage (+ nl 2) cs))
          (setq *rg-level* level)
          (rg-take-outs level nl (grv-theta r n)))))
    end))

(defun rg-range (from to)
  "translate slots FROM .. TO - 1: IFE and LOOP recurse"
  (declare (type u32 from to))
  (let ((s from))
    (declare (type u32 s))
    (loop
      (when (or (>= s to) (/= *rsxgrv-why* 0)) (return))
      (let* ((insn (isa.rsx:fp-fetch *rg-address* s)) (op (isa.rsx:fp-opcode insn))
             (next (+ s 1 (isa.rsx:fp-has-constant insn))))
        (declare (type u32 op next))
        (setq *rg-ip* s)
        (cond ((= op #x42) (setq next (rg-ife insn next to)))
              ((or (= op #x43) (= op #x44)) (setq next (rg-loop insn next to)))
              ((= op #x41) (unless (= *rg-key-mode* 1) (rsxgrv-refuse +rsxgrv-r-cal+)))
              ((= op #x12)
               (setf (aref *rg-st* +rg-killed+)
                     (grv "bor" (aref *rg-st* +rg-killed+) (grv "band" (rg-cond-any insn) *rg-on*))))
              ((= op #x45)
               (setf (aref *rg-st* +rg-done+) (grv "bor" (aref *rg-st* +rg-done+) (grv "band" (rg-cond-any insn) *rg-on*)))
               (rg-refresh))
              ((= op #x40)
               (when (> *rg-loops* 0)
                 (let ((b (+ +rg-broke+ *rg-loops* -1)))
                   (declare (type u32 b))
                   (setf (aref *rg-st* b) (grv "bor" (aref *rg-st* b) (grv "band" (rg-cond-any insn) *rg-on*)))
                   (rg-refresh))))
              (t (rg-op insn)))
        (setq s next))))
  nil)

;;; ---- the program

(defun rsxgrv-fp-graph (address control)
  "the fragment program at ADDRESS (SET_SHADER_CONTROL CONTROL) as a grv graph (GRV-RESET first; its
   roots given) -> 1, or 0 with *RSXGRV-WHY* the reason"
  (declare (type u32 address control))
  (grv-reset)
  (setq *rsxgrv-why* 0 *rg-address* address *rg-loops* 0 *rg-ifs* 0 *rg-level* 0)
  (let ((z (rsxgrv-c 0)) (f (rsxgrv-b 0)))
    (declare (type u32 z f))
    (dotimes (k +rg-cc+) (setf (aref *rg-st* k) z))
    (dotimes (k 8) (setf (aref *rg-st* (+ +rg-cc+ k)) z))
    (dotimes (k 6) (setf (aref *rg-st* (+ +rg-killed+ k)) f))
    (dotimes (k 512) (setf (aref *rg-hx* k) +grv-none+)))
  (rg-refresh)
  (let ((n (isa.rsx:fp-length address 4096)))
    (declare (type u32 n))
    ;; FP-LENGTH gives its limit when no slot has the end bit
    (if (>= n 4096)
        (rsxgrv-refuse +rsxgrv-r-end+)
        (rg-range 0 n)))
  (when (/= *rsxgrv-why* 0) (return-from rsxgrv-fp-graph 0))
  ;; the effects: the kill, then the outputs as PRESENT-SW-FRAGMENT reads them
  (let ((s (grv "state0" :imm 0)) (killed (aref *rg-st* +rg-killed+))
        (wide (logtest control #x40))
        (srgb (and (not (logtest control #x40)) (logtest control #x100000))))
    (declare (type u32 s killed))
    (unless (rg-const-p killed 0) (setq s (grv "kill" s killed)))
    (dotimes (tg 4)
      (let ((r (if (= tg 0) 0 (+ tg 1))))
        (declare (type u32 r))
        (dotimes (c 4)
          (let ((v (if wide (aref *rg-st* (+ (* 4 r) c)) (rg-read-h (* 2 r) c))))
            (declare (type u32 v))
            (when (and srgb (< c 3)) (setq v (rsxgrv-lane-rsxgrv-srgb-encode v)))
            (setq s (grv "output" s v :imm (+ (* 4 tg) c)))))))
    (when (logtest control #x0E) (setq s (grv "output" s (aref *rg-st* 6) :imm 16)))
    (grv-root s))
  (when (= *grv-full* 1) (rsxgrv-refuse +rsxgrv-r-full+) (return-from rsxgrv-fp-graph 0))
  1)

(defun rsxgrv-mix (h v)
  (declare (type u64 h) (type u32 v))
  (wrap 64 (* (logxor h v) #x100000001B3)))

(defun rsx-mix (h v)
  (declare (type u64 h v))
  (wrap 64 (* (logxor h v) #x100000001B3)))

(defun rsx-shade-key-hash (k fragment units)
  "the hash of the parts of K the stage (FRAGMENT 1) is translated with; of the textures, only UNITS"
  (declare (type rsx-shade-key k) (type u32 fragment units))
  (let ((h #xCBF29CE484222325))
    (declare (type u64 h))
    (if (= fragment 0)
        (progn (setq h (rsx-mix h (rsk-output-mask k)) h (rsx-mix h (rsk-clip-control k)))
               (dotimes (i 4)
                 (when (logbitp i units) (setq h (rsx-mix h (logior (ash i 8) (aref (rsk-vtex-kind k) i)))))))
        (progn
          (setq h (rsx-mix h (rsk-shader-control k)))
          (dotimes (i 10) (setq h (rsx-mix h (aref (rsk-texcoord-control k) i))))
          (dotimes (i 16)
            (when (logbitp i units)
              (let ((tc (aref (rsk-tex-control k) i)))
                (declare (type u32 tc))
                (setq h (rsx-mix h (logior (ash i 32) (aref (rsk-tex-kind k) i) (ash tc 8))))
                (when (logbitp 14 tc) (setq h (rsx-mix h (aref (rsk-tex-remap k) i)))))))
          (setq h (rsx-mix h (logior (rsk-two-side k) (ash (rsk-flat k) 1) (ash (rsk-targets k) 2)
                                     (ash (rsk-alpha-test k) 8) (ash (rsk-alpha-func k) 9)
                                     (ash (rsk-window-origin k) 12) (ash (rsk-debug k) 13)
                                     (ash (rsk-srgb-output k) 21))))))
    h))

(defun rsx-fp-units (address)
  "the texture units the fragment program at ADDRESS samples (bit u: unit u)"
  (declare (type u32 address))
  (let ((s 0) (units 0))
    (declare (type u32 s units))
    (loop
      (when (>= s 1023) (return units))
      (let* ((insn (isa.rsx:fp-fetch address s)) (op (isa.rsx:fp-opcode insn)))
        (declare (type u32 op))
        (when (or (= op #x17) (= op #x18) (= op #x19) (= op #x2F) (= op #x31) (= op #x33) (= op #x34))
          (setq units (logior units (ash 1 (ldb (byte 4 113) insn)))))
        (setq s (+ s 1 (isa.rsx:fp-has-constant insn)))
        (when (= (ldb (byte 1 96) insn) 1) (return units))))))

(defun rsxgrv-fp-stage-graph (address key iface const-slot)
  "RSX fragment program at ADDRESS under KEY as a grv graph, populating IFACE and CONST-SLOT -> const count
   (or #xFFFFFFFF on refusal)"
  (declare (type u32 address) (type rsx-shade-key key) (type shade-iface iface)
           (type (simple-array u32 (256)) const-slot))
  (grv-reset)
  (rsx-copy-key *rg-key* key)
  (setq *rsxgrv-why* 0 *rsxgrv-untranslated* 0 *rg-address* address *rg-loops* 0 *rg-ifs* 0 *rg-level* 0
        *rg-key-mode* 1 *rg-const-count* 0)
  (let ((col (if (= (rsk-flat key) 1) (gfx-code shade-interp flat) (gfx-code shade-interp smooth))))
    (declare (type u32 col))
    (shade-iface-reset iface (gfx-code shade-stage fragment))
    (shade-iface-input iface 0 (gfx-code shade-slot frag-coord) 0 0)
    (shade-iface-input iface 1 (gfx-code shade-slot varying) 1 col)
    (shade-iface-input iface 2 (gfx-code shade-slot varying) 2 col)
    (shade-iface-input iface 3 (gfx-code shade-slot varying) 5 0)
    (dotimes (k 8) (shade-iface-input iface (+ 4 k) (gfx-code shade-slot varying) (+ 7 k) 0))
    (shade-iface-input iface 12 (gfx-code shade-slot varying) 15 0)
    (shade-iface-input iface 13 (gfx-code shade-slot varying) 6 0)
    (shade-iface-input iface 14 (gfx-code shade-slot front-facing) 0 0)
    (shade-iface-input iface 15 (gfx-code shade-slot varying) 3 col)
    (shade-iface-input iface 16 (gfx-code shade-slot varying) 4 col)
    (dotimes (i 4) (shade-iface-output iface i (gfx-code shade-slot color) i))
    (shade-iface-output iface 4 (gfx-code shade-slot depth) 0))
  (let ((z (rsxgrv-c 0)) (f (rsxgrv-b 0)))
    (declare (type u32 z f))
    (dotimes (k +rg-cc+) (setf (aref *rg-st* k) z))
    (dotimes (k 8) (setf (aref *rg-st* (+ +rg-cc+ k)) z))
    (dotimes (k 6) (setf (aref *rg-st* (+ +rg-killed+ k)) f))
    (dotimes (k 512) (setf (aref *rg-hx* k) +grv-none+)))
  (rg-refresh)
  ;; scan program length and packed constant slots
  (let ((s 0) (n (isa.rsx:fp-length address 4096)))
    (declare (type u32 s n))
    (if (>= n 4096)
        (rsxgrv-refuse +rsxgrv-r-end+)
        (progn
          (loop
            (when (>= s n) (return))
            (let ((c (isa.rsx:fp-has-constant (isa.rsx:fp-fetch address s))))
              (declare (type u32 c))
              (when (and (= c 1) (< *rg-const-count* 252) (< (+ s 1) 1024))
                (setf (aref const-slot *rg-const-count*) (+ s 1)
                      (aref *rg-slot-const* (+ s 1)) *rg-const-count*
                      *rg-const-count* (+ *rg-const-count* 1)))
              (setq s (+ s 1 c))))
          (setf (aref (sif-bank-size iface) 1) (+ +rsx-fp-params+ *rg-const-count*))
          (rg-range 0 n))))
  (when (/= *rsxgrv-why* 0) (setq *rg-key-mode* 0) (return-from rsxgrv-fp-stage-graph #xFFFFFFFF))
  (let* ((s (grv "state0" :imm 0)) (killed (aref *rg-st* +rg-killed+))
         (ctl (rsk-shader-control key)) (wide (logtest ctl #x40))
         (srgb (and (not wide) (= (rsk-srgb-output key) 1)))
         (ntg (min 4 (max 1 (rsk-targets key))))
         (dbg (rsk-debug key))
         (t0a (if wide (aref *rg-st* 3) (rg-read-h 0 3))))
    (declare (type u32 s killed ctl ntg dbg t0a))
    (when (and (= (rsk-alpha-test key) 1) (/= (rsk-alpha-func key) 7))
      (let* ((ref (grv "cbank" (rsxgrv-c 0) :imm 1))
             (pass (case (rsk-alpha-func key)
                     (0 (rsxgrv-b 0))
                     (1 (grv "flt" t0a ref))
                     (2 (grv "feq" t0a ref))
                     (3 (grv "fle" t0a ref))
                     (4 (grv "flt" ref t0a))
                     (5 (grv "fne" t0a ref))
                     (otherwise (grv "fle" ref t0a)))))
        (declare (type u32 ref pass))
        (setq killed (grv "bor" killed (grv "bnot" pass)))))
    (unless (rg-const-p killed 0) (setq s (grv "kill" s killed)))
    (dotimes (tg ntg)
      (let ((r (if (= tg 0) 0 (+ tg 1))))
        (declare (type u32 r))
        (dotimes (c 4)
          (let ((v (if wide (aref *rg-st* (+ (* 4 r) c)) (rg-read-h (* 2 r) c))))
            (declare (type u32 v))
            (when (and srgb (< c 3)) (setq v (rsxgrv-lane-rsxgrv-srgb-encode v)))
            (cond ((= dbg 1) (setq v (rsxgrv-c (if (or (= c 0) (= c 2) (= c 3)) #x3F800000 0))))
                  ((= dbg 2)
                   (setq v (cond ((< c 2) (grv "input" :imm 2))
                                 ((= c 2) (if wide (aref *rg-st* (+ (* 4 r) 3)) (rg-read-h (* 2 r) 3)))
                                 (t (rsxgrv-c #x3F800000))))))
            (setq s (grv "output" s v :imm (+ (* 4 tg) c)))))))
    (when (logtest ctl #x0E) (setq s (grv "output" s (aref *rg-st* 6) :imm 16)))
    (grv-root s))
  (setq *rg-key-mode* 0)
  (when (= *grv-full* 1) (rsxgrv-refuse +rsxgrv-r-full+) (return-from rsxgrv-fp-stage-graph #xFFFFFFFF))
  *rg-const-count*)

(defun rsxgrv-fp-hash (address control)
  "a hash of the fragment program's instruction slots (not its constants) and CONTROL"
  (declare (type u32 address control))
  (let ((h #xCBF29CE484222325) (s 0) (n (isa.rsx:fp-length address 4096)))
    (declare (type u64 h) (type u32 s n))
    (loop
      (when (>= s n) (return))
      (dotimes (k 4) (setq h (rsxgrv-mix h (isa.rsx:fp-fetch-word (wrap 32 (+ address (* 16 s) (* 4 k)))))))
      (setq s (+ s 1 (isa.rsx:fp-has-constant (isa.rsx:fp-fetch address s)))))
    (rsxgrv-mix (rsxgrv-mix h n) control)))

(defun rsxgrv-fp-constants (address banks)
  "the fragment program's constants into bank 1 of BANKS: slot s's component c at dword 4s + c (s the
   constant's FP-RUN index, the slot after its instruction mod 512)"
  (declare (type u32 address) (type (simple-array u32 (4096)) banks))
  (let ((s 0) (n (isa.rsx:fp-length address 4096)))
    (declare (type u32 s n))
    (loop
      (when (>= s n) (return))
      (let ((c (isa.rsx:fp-has-constant (isa.rsx:fp-fetch address s))))
        (declare (type u32 c))
        (when (= c 1)
          (let ((slot (logand (+ s 1) 511)))
            (declare (type u32 slot))
            (dotimes (k 4)
              (setf (aref banks (+ 2048 (* 4 slot) k))
                    (isa.rsx:fp-fetch-word (wrap 32 (+ address (* 16 (+ s 1)) (* 4 k))))))))
        (setq s (+ s 1 c)))))
  nil)

;;; ---- run time: vertex programs (RSXGRV-VP-GRAPH)
;;;
;;; A slot of the VP state: 0..255 R0..R63's words (component c of R n at 4n + c), 256..319 o[0..15],
;;; 320..327 the condition registers, 328..335 the address registers (s32 lanes), 336 the lane's "on" (a
;;; bool: it runs the slot being translated), 337 its "pend" (where a lane that is not on goes on: a slot, or
;;; +RV-RET+ returned from its frame, or +RV-NONE+ done), 338 the instructions it has run (VP-RUN's steps).
;;;
;;; The program's flow is VP-RUN's on each lane, as predication over the slots in order (docs/shade.md):
;;;   - a frame's code (the slots reachable from its entry: RV-SCAN) is translated once, in slot order; a lane
;;;     runs a slot where it is on; a branch that a lane takes makes it not on, its pend the target; a slot that
;;;     is a branch's target turns on the lanes whose pend it is;
;;;   - a backward branch makes a loop of its target (the head) to the last slot that branches back to it: a θ
;;;     that carries the values its code may change (with on, pend and steps) and goes on for the lanes that
;;;     branched back to its head; loops nest (else refused);
;;;   - CAL CLI CLB: the callee's frame inlined at the call, its lanes the ones that call, down to VP-RUN's
;;;     stack of 16 (a call deeper makes the lane done, as VP-RUN does); RET in a callee returns (the caller's
;;;     lanes go on after the call), in the program's own frame it ends the lane;
;;;   - BRB CLB test the transform branch bits, parameter word 0 (uniform);
;;;   - VP-RUN's limit of steps: where the instructions translated so far may reach it (in and after a loop),
;;;     each slot tests the lane's count first.

(defconstant +rv-out+ 256)
(defconstant +rv-cc+ 320)
(defconstant +rv-addr+ 328)
(defconstant +rv-on+ 336)
(defconstant +rv-pend+ 337)
(defconstant +rv-steps+ 338)
(defconstant +rv-slots+ 339)
(defconstant +rv-none+ #xFFFFFFFF "pend: the lane is done")
(defconstant +rv-ret+ #xFFFFFFFE "pend: the lane returned from its frame")
(defconstant +rv-levels+ 32 "θs nested")
(defconstant +rv-frames+ 17 "the program's frame and VP-RUN's stack of 16 calls")

(declaim (type (simple-array u32 (339)) *rv-st*) (type (simple-array u8 (339)) *rv-mark*)
         (type (simple-array u32 (10848)) *rv-save* *rv-list*)
         (type (simple-array u8 (9248)) *rv-flags*) (type (simple-array u32 (9248)) *rv-lend*)
         (type (simple-array u32 (17)) *rv-lo* *rv-hi*)
         (type (simple-array u8 (544)) *rv-seen*) (type (simple-array u32 (1088)) *rv-work*)
         (type (simple-array u32 (12)) *rv-s*) (type (simple-array u32 (4)) *rv-w*)
         (type (simple-array u32 (2176)) *rv-program*)
         (type rsx-shade-key *rv-key*)
         (type u32 *rv-level* *rv-limit* *rv-smax* *rv-budget* *rv-key-mode*))
(defvar *rv-st* (make-array 339 :element-type 'u32 :initial-element 0))
(defvar *rv-mark* (make-array 339 :element-type 'u8 :initial-element 0))
(defvar *rv-save* (make-array 10848 :element-type 'u32 :initial-element 0) "a θ level's state saved")
(defvar *rv-list* (make-array 10848 :element-type 'u32 :initial-element 0) "a θ level's slots carried")
(defvar *rv-flags* (make-array 9248 :element-type 'u8 :initial-element 0)
  "frame f's slot s at 544 f + s: bit 0 reachable, 1 a branch's target (or the entry), 2 a loop's head")
(defvar *rv-lend* (make-array 9248 :element-type 'u32 :initial-element 0) "a loop head's last slot")
(defvar *rv-lo* (make-array 17 :element-type 'u32 :initial-element 0) "a frame's first slot reachable")
(defvar *rv-hi* (make-array 17 :element-type 'u32 :initial-element 0) "and its last")
(defvar *rv-seen* (make-array 544 :element-type 'u8 :initial-element 0))
(defvar *rv-work* (make-array 1088 :element-type 'u32 :initial-element 0))
(defvar *rv-s* (make-array 12 :element-type 'u32 :initial-element 0) "the sources' components of an operation")
(defvar *rv-w* (make-array 4 :element-type 'u32 :initial-element 0) "a write's lanes, a component each")
(defvar *rv-program* (make-array 2176 :element-type 'u32 :initial-element 0))
(defvar *rv-key* (make-rsx-shade-key))
(defparameter *rv-level* 0)
(defparameter *rv-limit* 0 "VP-RUN's limit of instructions")
(defparameter *rv-smax* 0 "the most instructions a lane may have run here (at most *RV-LIMIT*)")
(defparameter *rv-budget* 0 "slots translated (inlined calls each again): past 32768 the graph is too big")
(defparameter *rv-key-mode* 0 "1: translating with RSX-SHADE-KEY (c[512] params, vtex-kind, output-mask, clips, window)")

(defmacro rsxgrv-vpv-ix (name)
  "the VP vector decoder's number of operation NAME"
  (insn-index (find-insn 'isa.rsx::rsx-vpv (intern (symbol-name name) :isa.rsx))))
(defmacro rsxgrv-vps-ix (name)
  "the VP scalar decoder's number of operation NAME"
  (insn-index (find-insn 'isa.rsx::rsx-vps (intern (symbol-name name) :isa.rsx))))

(defun rv-word (s) (declare (type u32 s)) (isa.rsx:vp-word *rv-program* s))

(defun rv-flow (insn)
  "INSN's scalar operation as flow: 0 none, 1 BRI BRB (to VP-TARGET), 2 CAL CLI CLB, 3 RET, 4 BRA; +4 for
   a static condition (BRB CLB: the transform branch bits)"
  (declare (type (unsigned-byte 128) insn))
  (let ((si (isa.rsx:vp-decode-sca insn)))
    (declare (type s32 si))
    (cond ((= si (rsxgrv-vps-ix sbri)) 1)
          ((= si (rsxgrv-vps-ix sbrb)) 5)
          ((or (= si (rsxgrv-vps-ix scal)) (= si (rsxgrv-vps-ix scli))) 2)
          ((= si (rsxgrv-vps-ix sclb)) 6)
          ((= si (rsxgrv-vps-ix sret)) 3)
          ((= si (rsxgrv-vps-ix sbra)) 4)
          (t 0))))

(defun rv-may-take (insn)
  "1 when INSN's flow may be taken: a static condition may, a lane's never with condition 0"
  (declare (type (unsigned-byte 128) insn))
  (if (or (> (rv-flow insn) 4) (/= (ldb (byte 3 106) insn) 0)) 1 0))

(defun rv-may-fall (insn)
  "1 when a lane may go on to the next slot after INSN: not past an end bit, an unconditional branch or
   return (a call returns there)"
  (declare (type (unsigned-byte 128) insn))
  (let ((fl (rv-flow insn)))
    (declare (type u32 fl))
    (cond ((= (ldb (byte 1 0) insn) 1) 0)
          ((and (or (= fl 1) (= fl 3) (= fl 4)) (= (ldb (byte 3 106) insn) 7)) 0)
          (t 1))))

(defun rv-push (f s n)
  "slot S reachable in frame F: to the work list of N entries -> its new count"
  (declare (type u32 f s n))
  (if (logbitp 0 (aref *rv-flags* (+ (* 544 f) s)))
      n
      (progn (setf (aref *rv-flags* (+ (* 544 f) s)) (logior (aref *rv-flags* (+ (* 544 f) s)) 1)
                   (aref *rv-work* n) s)
             (+ n 1))))

(defun rv-scan (entry f)
  "frame F's code from slot ENTRY (below 544): the slots reachable, the branches' targets, the loops'
   heads and ends, the first and last slot -> 1, or 0 refused (BRA, loops that do not nest)"
  (declare (type u32 entry f))
  (let ((base (* 544 f)) (n 0) (lo 543) (hi 0))
    (declare (type u32 base n lo hi))
    (dotimes (s 544) (setf (aref *rv-flags* (+ base s)) 0 (aref *rv-lend* (+ base s)) 0))
    (setq n (rv-push f entry 0))
    (setf (aref *rv-flags* (+ base entry)) (logior (aref *rv-flags* (+ base entry)) 2))
    (loop
      (when (= n 0) (return))
      (setq n (- n 1))
      (let* ((s (aref *rv-work* n)) (insn (rv-word s)) (fl (rv-flow insn)))
        (declare (type u32 s fl))
        (setq lo (min lo s) hi (max hi s))
        (when (and (= fl 4) (= (rv-may-take insn) 1))
          (rsxgrv-refuse +rsxgrv-r-vp-bra+)
          (return-from rv-scan 0))
        (when (and (or (= fl 1) (= fl 5)) (= (rv-may-take insn) 1) (= (ldb (byte 1 0) insn) 0))
          (let ((tg (isa.rsx:vp-target insn)))
            (declare (type u32 tg))
            (when (< tg 544)
              (setf (aref *rv-flags* (+ base tg)) (logior (aref *rv-flags* (+ base tg)) 2))
              (setq n (rv-push f tg n))
              (when (<= tg s)
                (setf (aref *rv-flags* (+ base tg)) (logior (aref *rv-flags* (+ base tg)) 4)
                      (aref *rv-lend* (+ base tg)) (max (aref *rv-lend* (+ base tg)) s))))))
        (when (and (= (rv-may-fall insn) 1) (< (+ s 1) 544))
          (setq n (rv-push f (+ s 1) n)))))
    (setf (aref *rv-lo* f) lo (aref *rv-hi* f) hi)
    ;; the loops nest: a head inside a loop ends inside it too (the ends open, a stack)
    (let ((depth 0) (s lo))
      (declare (type u32 depth s))
      (loop
        (when (> s hi) (return))
        (loop (if (and (> depth 0) (< (aref *rv-work* (- depth 1)) s)) (setq depth (- depth 1)) (return)))
        (when (logbitp 2 (aref *rv-flags* (+ base s)))
          (when (and (> depth 0) (> (aref *rv-lend* (+ base s)) (aref *rv-work* (- depth 1))))
            (rsxgrv-refuse +rsxgrv-r-vp-loops+)
            (return-from rv-scan 0))
          (setf (aref *rv-work* depth) (aref *rv-lend* (+ base s)))
          (setq depth (+ depth 1)))
        (setq s (+ s 1))))
    1))

;;; ---- sources, conditions, writes (VP-OPERAND, VP-MERGE, VP-WRITE-VEC, VP-WRITE-SCA)

(defun rv-src (insn k)
  "source K of INSN, its components to *RV-S* 4K .. 4K + 3 (VP-OPERAND): a temporary's node, an INPUT, a
   constant (CBANK bank 0, its dword 4 i + c; through an address register a node's index, mod 512; a direct
   index past 467 reads 0), swizzled, absolute, negated"
  (declare (type (unsigned-byte 128) insn) (type u32 k))
  (let* ((operand (ldb (byte 17 (case k (0 55) (1 38) (otherwise 21))) insn))
         (abs (ldb (byte 1 (+ 117 k)) insn)) (neg (ldb (byte 1 16) operand)) (type (ldb (byte 2 0) operand))
         (sel (isa.rsx:vp-swizzle-sel operand)) (base +grv-none+))
    (declare (type u32 operand abs neg type sel base))
    (when (= type 3)
      (let ((csrc (ldb (byte 10 76) insn)))
        (declare (type u32 csrc))
        (if (= (ldb (byte 1 1) insn) 1)
            (setq base (grv "shl" (grv "and" (grv "add" (aref *rv-st* (+ +rv-addr+ (* 4 (ldb (byte 1 120) insn))
                                                                          (ldb (byte 2 96) insn)))
                                                    (rsxgrv-c csrc))
                                         (rsxgrv-c 511))
                            (rsxgrv-c 2)))
            (when (< csrc 468) (setq base (rsxgrv-c (* 4 csrc)))))))
    (dotimes (c 4)
      (let ((j (ldb (byte 2 (* 2 c)) sel)) (raw 0))
        (declare (type u32 j raw))
        (setq raw (cond ((= type 1) (aref *rv-st* (+ (* 4 (ldb (byte 6 2) operand)) j)))
                        ((= type 2) (grv "input" :imm (+ (* 4 (ldb (byte 4 72) insn)) j)))
                        ((and (= type 3) (/= base +grv-none+)) (grv "cbank" (grv "or" base (rsxgrv-c j)) :imm 0))
                        (t (rsxgrv-c 0))))
        (setf (aref *rv-s* (+ (* 4 k) c)) (rsxgrv-lane-vp-operand-value raw abs neg)))))
  nil)

(defun rv-cond-lane (insn c)
  "component C of INSN's condition (VP-COND-LANES, SHADE-COND-MASK): a bool node"
  (declare (type (unsigned-byte 128) insn) (type u32 c))
  (let ((code (ldb (byte 3 106) insn)))
    (declare (type u32 code))
    (cond ((= code 7) (rsxgrv-b 1))
          ((= code 0) (rsxgrv-b 0))
          (t (rsxgrv-lane-shade-cond-lane
              (aref *rv-st* (+ +rv-cc+ (* 4 (ldb (byte 1 121) insn)) (ldb (byte 2 (- 104 (* 2 c))) insn))) code)))))

(defun rv-write-lanes (insn)
  "the lanes each component of INSN's write takes (SHADE-WRITE-MERGE's condition; on), to *RV-W*"
  (declare (type (unsigned-byte 128) insn))
  (dotimes (c 4)
    (setf (aref *rv-w* c) (if (= (ldb (byte 1 109) insn) 0)
                              (aref *rv-st* +rv-on+)
                              (grv "band" (rv-cond-lane insn c) (aref *rv-st* +rv-on+)))))
  nil)

(defun rv-merge (slot c v)
  "SLOT := V where component C's write lanes hold"
  (declare (type u32 slot c v))
  (setf (aref *rv-st* slot) (grv "select" (aref *rv-w* c) v (aref *rv-st* slot)))
  nil)

(defun rv-write (insn sca)
  "the result in *RV-S* 0..3 written (VP-WRITE-VEC, or VP-WRITE-SCA when SCA is 1): saturated, under the
   mask, to the temporary, the output or the condition register"
  (declare (type (unsigned-byte 128) insn) (type u32 sca))
  (rv-write-lanes insn)
  (let ((mask 0) (tmp (if (= sca 1) (ldb (byte 6 7) insn) (ldb (byte 6 111) insn)))
        (dst (ldb (byte 5 2) insn)) (vres (ldb (byte 1 126) insn)) (ccs (ldb (byte 1 121) insn)))
    (declare (type u32 mask tmp dst vres ccs))
    (dotimes (c 4) (when (logbitp (- (if (= sca 1) 20 16) c) insn) (setq mask (logior mask (ash 1 c)))))
    (dotimes (c 4)
      (when (logbitp c mask)
        (let ((v (aref *rv-s* c)))
          (declare (type u32 v))
          (when (= (ldb (byte 1 122) insn) 1) (setq v (rsxgrv-lane-rsxgrv-sat v)))
          (if (= sca 0)
              (progn
                (unless (= tmp 63) (rv-merge (+ (* 4 tmp) c) c v))
                (when (and (= vres 1) (< dst 16)) (rv-merge (+ +rv-out+ (* 4 dst) c) c v))
                (when (and (= tmp 63) (= vres 0)) (rv-merge (+ +rv-cc+ (* 4 ccs) c) c v)))
              (cond ((/= tmp 63) (rv-merge (+ (* 4 tmp) c) c v))
                    ((= vres 0) (when (< dst 16) (rv-merge (+ +rv-out+ (* 4 dst) c) c v)))
                    (t (rv-merge (+ +rv-cc+ (* 4 ccs) c) c v))))))))
  nil)

(defun rv-arl (x)
  "VARL's lane: (wrap 32 (fcvt-to-int :f32 :rdn x -2^62 2^62)), written out. Below 2^31 in magnitude the
   floor converted (F2I of FFLOOR, exact there); else X is whole and its integer is the significand (with
   its hidden bit) shifted left by the exponent less 150 (8 to 31 for an exponent of 158 to 181), negated
   for a negative X, its low 32 bits; from 2^55 on (and an infinity, saturated to 2^62) the low 32 bits
   are 0, and a NaN (core's conversion of one: 0) too: its exponent is 255"
  (declare (type u32 x))
  (let* ((sh (grv "sub" (grv "and" (grv "shr" x (rsxgrv-c 23)) (rsxgrv-c 255)) (rsxgrv-c 150)))
         (big (grv "select" (grv "ult" sh (rsxgrv-c 32))
                   (grv "shl" (grv "or" (grv "and" x (rsxgrv-c #x7FFFFF)) (rsxgrv-c #x800000)) (grv "and" sh (rsxgrv-c 31)))
                   (rsxgrv-c 0))))
    (declare (type u32 sh big))
    (grv "select" (grv "flt" (grv "and" x (rsxgrv-c #x7FFFFFFF)) (rsxgrv-c #x4F000000))
         (grv "f2i" (grv "ffloor" x))
         (grv "select" (grv "ult" x (rsxgrv-c #x80000000)) big (grv "sub" (rsxgrv-c 0) big)))))

;;; ---- one slot

(defun rv-vec (insn)
  "INSN's vector operation"
  (declare (type (unsigned-byte 128) insn))
  (let ((vi (isa.rsx:vp-decode-vec insn)))
    (declare (type s32 vi))
    (cond ((< vi 0) (rsxgrv-refuse +rsxgrv-r-op+))
          ((= vi (rsxgrv-vpv-ix vnop)) nil)
          ((= vi (rsxgrv-vpv-ix varl))
           ;; the address register of dtmp's bit 0, under the vector mask, unsaturated (VP-MERGE)
           (rv-src insn 0)
           (rv-write-lanes insn)
           (let ((a (+ +rv-addr+ (* 4 (ldb (byte 1 111) insn)))))
             (declare (type u32 a))
             (dotimes (c 4)
               (when (logbitp (- 16 c) insn) (rv-merge (+ a c) c (rv-arl (aref *rv-s* c)))))))
          ((= vi (rsxgrv-vpv-ix vtxl))
           ;; vertex texture unit 16 + source 1's bits 2..3 at source 0, its level the w (explicit)
           (rv-src insn 0)
           (dotimes (k 4) (grv-stage k (aref *rv-s* k)))
           (grv-stage 4 (aref *rv-s* 3))
           (let* ((u (ldb (byte 2 40) insn))
                  (kind (if (= *rv-key-mode* 1) (aref (rsk-vtex-kind *rv-key*) u) 1))
                  (smp (grv-sample (+ 16 u) (rg-kind-dim kind) (gfx-code shade-lod explicit) (rg-kind-flags kind) 5)))
             (declare (type u32 u kind smp))
             (dotimes (c 4) (setf (aref *rv-s* c) (grv-out smp c +grv-u32+))))
           (rv-write insn 0))
          ((= (rsxgrv-vpv-covered vi) 0) (rsxgrv-refuse +rsxgrv-r-vp-op+))
          (t (let ((uses (rsxgrv-vpv-uses vi)))
               (declare (type u32 uses))
               (dotimes (k 3) (when (logbitp k uses) (rv-src insn k)))
               (let ((v0 (rsxgrv-vpv-plan vi 0 *rv-s*)) (v1 (rsxgrv-vpv-plan vi 1 *rv-s*))
                     (v2 (rsxgrv-vpv-plan vi 2 *rv-s*)) (v3 (rsxgrv-vpv-plan vi 3 *rv-s*)))
                 (declare (type u32 v0 v1 v2 v3))
                 (setf (aref *rv-s* 0) v0 (aref *rv-s* 1) v1 (aref *rv-s* 2) v2 (aref *rv-s* 3) v3))
               (rv-write insn 0)))))
  nil)

(defun rv-taken (insn)
  "the lanes that take INSN's flow: on, and its condition (VP-DYNAMIC-P: any component), or the transform
   branch bit (VP-STATIC-P: parameter word 0) for BRB and CLB"
  (declare (type (unsigned-byte 128) insn))
  (let ((on (aref *rv-st* +rv-on+)))
    (declare (type u32 on))
    (if (> (rv-flow insn) 4)
        (let* ((src2 (ldb (byte 17 21) insn))
               (bits (if (= *rv-key-mode* 1)
                         (grv "cbank" (rsxgrv-c (+ (* 4 +rsx-vp-params+) 1)) :imm 0)
                         (grv "param" :imm 0))))
          (declare (type u32 src2 bits))
          (grv "band" on (grv "eq" (grv "and" (grv "shr" bits (rsxgrv-c (ldb (byte 5 2) src2))) (rsxgrv-c 1))
                              (rsxgrv-c (ldb (byte 1 7) src2)))))
        (grv "band" on (grv "bor" (grv "bor" (rv-cond-lane insn 0) (rv-cond-lane insn 1))
                            (grv "bor" (rv-cond-lane insn 2) (rv-cond-lane insn 3)))))))

(defun rv-leave (p to)
  "the lanes of P are no longer on, their pend TO (a node)"
  (declare (type u32 p to))
  (setf (aref *rv-st* +rv-pend+) (grv "select" p to (aref *rv-st* +rv-pend+))
        (aref *rv-st* +rv-on+) (grv "band" (aref *rv-st* +rv-on+) (grv "bnot" p)))
  nil)

(defun rv-call (tg p f)
  "the lanes of P call slot TG from frame F: the callee's frame inlined; the lanes that return go on in F"
  (declare (type u32 tg p f))
  (let ((on0 (aref *rv-st* +rv-on+)) (pend0 (aref *rv-st* +rv-pend+)) (g (+ f 1)))
    (declare (type u32 on0 pend0 g))
    (when (= (rv-scan tg g) 0) (return-from rv-call nil))
    (if (= (aref *rv-lo* g) tg)
        (setf (aref *rv-st* +rv-on+) p (aref *rv-st* +rv-pend+) (rsxgrv-c +rv-none+))
        (setf (aref *rv-st* +rv-on+) (rsxgrv-b 0) (aref *rv-st* +rv-pend+) (grv "select" p (rsxgrv-c tg) (rsxgrv-c +rv-none+))))
    (rv-range (aref *rv-lo* g) (+ (aref *rv-hi* g) 1) g 0)
    ;; a lane on past slot 543 is done (VP-RUN's end); a lane whose pend is RET returns
    (let ((ret (grv "band" (grv "bnot" (aref *rv-st* +rv-on+)) (grv "eq" (aref *rv-st* +rv-pend+) (rsxgrv-c +rv-ret+)))))
      (declare (type u32 ret))
      (setf (aref *rv-st* +rv-on+) (grv "bor" (grv "band" on0 (grv "bnot" p)) ret)
            (aref *rv-st* +rv-pend+) (grv "select" p (rsxgrv-c +rv-none+) pend0))))
  nil)

(defun rv-sca (insn f)
  "INSN's scalar operation in frame F (after the vector one: it reads what that wrote)"
  (declare (type (unsigned-byte 128) insn) (type u32 f))
  (let ((si (isa.rsx:vp-decode-sca insn)) (fl (rv-flow insn)) (end (ldb (byte 1 0) insn)))
    (declare (type s32 si) (type u32 fl end))
    (cond ((< si 0) (rsxgrv-refuse +rsxgrv-r-op+))
          ((= si (rsxgrv-vps-ix snop)) nil)
          ((or (= si (rsxgrv-vps-ix spsh)) (= si (rsxgrv-vps-ix spop)))
           (when (= *rv-key-mode* 1) (setq *rsxgrv-untranslated* (+ *rsxgrv-untranslated* 1))))
          ((= fl 4) (when (= (rv-may-take insn) 1) (rsxgrv-refuse +rsxgrv-r-vp-bra+)))
          ((or (= fl 1) (= fl 5))
           (let ((tg (isa.rsx:vp-target insn)))
             (declare (type u32 tg))
             (rv-leave (rv-taken insn) (rsxgrv-c (if (< tg 544) tg +rv-none+)))))
          ((or (= fl 2) (= fl 6))
           ;; with the end bit the lane ends before the callee runs (VP-RUN); a call past the stack, or to no
           ;; slot, ends it too
           (let ((tg (isa.rsx:vp-target insn)) (p (rv-taken insn)))
             (declare (type u32 tg p))
             (unless (or (= end 1) (rg-const-p p 0))
               (if (or (>= f (- +rv-frames+ 1)) (>= tg 544))
                   (rv-leave p (rsxgrv-c +rv-none+))
                   (rv-call tg p f)))))
          ((= fl 3) (rv-leave (rv-taken insn) (rsxgrv-c (if (= f 0) +rv-none+ +rv-ret+))))
          ((= (rsxgrv-vps-covered si) 0) (rsxgrv-refuse +rsxgrv-r-vp-op+))
          (t (when (logbitp 2 (rsxgrv-vps-uses si)) (rv-src insn 2))
             (let ((v0 (rsxgrv-vps-plan si 0 *rv-s*)) (v1 (rsxgrv-vps-plan si 1 *rv-s*))
                   (v2 (rsxgrv-vps-plan si 2 *rv-s*)) (v3 (rsxgrv-vps-plan si 3 *rv-s*)))
               (declare (type u32 v0 v1 v2 v3))
               (setf (aref *rv-s* 0) v0 (aref *rv-s* 1) v1 (aref *rv-s* 2) v2 (aref *rv-s* 3) v3))
             (rv-write insn 1))))
  nil)

(defun rv-slot (s f)
  "slot S of frame F (VP-RUN's turn: the limit, the vector then the scalar operation unless a condition test
   that can never hold, the count, the end bit)"
  (declare (type u32 s f))
  (let ((insn (rv-word s)))
    (when (logbitp 1 (aref *rv-flags* (+ (* 544 f) s)))
      (setf (aref *rv-st* +rv-on+) (grv "bor" (aref *rv-st* +rv-on+) (grv "eq" (aref *rv-st* +rv-pend+) (rsxgrv-c s)))))
    (when (>= *rv-smax* *rv-limit*)
      (rv-leave (grv "band" (aref *rv-st* +rv-on+) (grv "bnot" (grv "ult" (aref *rv-st* +rv-steps+) (rsxgrv-c *rv-limit*))))
                (rsxgrv-c +rv-none+)))
    (let ((start (aref *rv-st* +rv-on+)))
      (declare (type u32 start))
      (setf (aref *rv-st* +rv-steps+)
            (grv "select" start (grv "add" (aref *rv-st* +rv-steps+) (rsxgrv-c 1)) (aref *rv-st* +rv-steps+)))
      (setq *rv-smax* (min *rv-limit* (+ *rv-smax* 1)))
      (unless (or (rg-const-p start 0) (and (= (ldb (byte 1 109) insn) 1) (= (ldb (byte 3 106) insn) 0)))
        (rv-vec insn)
        (rv-sca insn f))
      (when (= (ldb (byte 1 0) insn) 1)
        (setf (aref *rv-st* +rv-pend+) (grv "select" start (rsxgrv-c +rv-none+) (aref *rv-st* +rv-pend+))
              (aref *rv-st* +rv-on+) (grv "band" (aref *rv-st* +rv-on+) (grv "bnot" start))))))
  nil)

;;; ---- loops

(defun rv-mark-dst (insn)
  "mark the slots INSN's vector and scalar operations may write"
  (declare (type (unsigned-byte 128) insn))
  (let ((vi (isa.rsx:vp-decode-vec insn)) (si (isa.rsx:vp-decode-sca insn)) (dtmp (ldb (byte 6 111) insn))
        (stmp (ldb (byte 6 7) insn)) (dst (ldb (byte 5 2) insn)) (vres (ldb (byte 1 126) insn))
        (ccs (ldb (byte 1 121) insn)))
    (declare (type s32 vi si) (type u32 dtmp stmp dst vres ccs))
    (dotimes (c 4)
      (when (logbitp (- 16 c) insn)
        (cond ((= vi (rsxgrv-vpv-ix vnop)) nil)
              ((= vi (rsxgrv-vpv-ix varl)) (setf (aref *rv-mark* (+ +rv-addr+ (* 4 (logand dtmp 1)) c)) 1))
              (t (unless (= dtmp 63) (setf (aref *rv-mark* (+ (* 4 dtmp) c)) 1))
                 (when (and (= vres 1) (< dst 16)) (setf (aref *rv-mark* (+ +rv-out+ (* 4 dst) c)) 1))
                 (when (and (= dtmp 63) (= vres 0)) (setf (aref *rv-mark* (+ +rv-cc+ (* 4 ccs) c)) 1)))))
      (when (and (logbitp (- 20 c) insn) (= (rv-flow insn) 0)
                 (not (or (= si (rsxgrv-vps-ix snop)) (= si (rsxgrv-vps-ix spsh)) (= si (rsxgrv-vps-ix spop)))))
        (cond ((/= stmp 63) (setf (aref *rv-mark* (+ (* 4 stmp) c)) 1))
              ((= vres 0) (when (< dst 16) (setf (aref *rv-mark* (+ +rv-out+ (* 4 dst) c)) 1)))
              (t (setf (aref *rv-mark* (+ +rv-cc+ (* 4 ccs) c)) 1))))))
  nil)

(defun rv-mark-range (from to level)
  "the slots the code of slots FROM .. TO - 1 may change, and the code it calls (all it may reach), to
   *RV-LIST* of LEVEL -> their count"
  (declare (type u32 from to level))
  (dotimes (k +rv-slots+) (setf (aref *rv-mark* k) 0))
  (dotimes (s 544) (setf (aref *rv-seen* s) 0))
  (setf (aref *rv-mark* +rv-on+) 1 (aref *rv-mark* +rv-pend+) 1 (aref *rv-mark* +rv-steps+) 1)
  (let ((n 0))
    (declare (type u32 n))
    (let ((s from))
      (declare (type u32 s))
      (loop
        (when (>= s to) (return))
        (let* ((insn (rv-word s)) (fl (rv-flow insn)) (tg (isa.rsx:vp-target insn)))
          (declare (type u32 fl tg))
          (rv-mark-dst insn)
          (when (and (or (= fl 2) (= fl 6)) (< tg 544) (= (aref *rv-seen* tg) 0))
            (setf (aref *rv-seen* tg) 1 (aref *rv-work* n) tg)
            (setq n (+ n 1))))
        (setq s (+ s 1))))
    ;; the code called: every slot reachable from the targets, through branches and calls
    (loop
      (when (= n 0) (return))
      (setq n (- n 1))
      (let* ((s (aref *rv-work* n)) (insn (rv-word s)) (fl (rv-flow insn)) (tg (isa.rsx:vp-target insn)))
        (declare (type u32 s fl tg))
        (rv-mark-dst insn)
        (when (and (or (= fl 1) (= fl 2) (= fl 5) (= fl 6)) (< tg 544) (= (aref *rv-seen* tg) 0))
          (setf (aref *rv-seen* tg) 1 (aref *rv-work* n) tg)
          (setq n (+ n 1)))
        (when (and (= (ldb (byte 1 0) insn) 0) (< (+ s 1) 544) (= (aref *rv-seen* (+ s 1)) 0))
          (setf (aref *rv-seen* (+ s 1)) 1 (aref *rv-work* n) (+ s 1))
          (setq n (+ n 1))))))
  (let ((n 0))
    (declare (type u32 n))
    (dotimes (k +rv-slots+)
      (when (= (aref *rv-mark* k) 1)
        (setf (aref *rv-list* (+ (* level +rv-slots+) n)) k)
        (setq n (+ n 1))))
    n))

(defun rv-slot-type (k) (declare (type u32 k)) (if (= k +rv-on+) +grv-bool+ +grv-u32+))

(defun rv-loop (head end f)
  "the loop of frame F from HEAD to END (its last slot) as a θ"
  (declare (type u32 head end f))
  (let ((level *rv-level*))
    (declare (type u32 level))
    (when (>= level (- +rv-levels+ 1)) (rsxgrv-refuse +rsxgrv-r-vp-deep+) (return-from rv-loop nil))
    (let ((n (rv-mark-range head (+ end 1) level)))
      (declare (type u32 n))
      (when (> (+ n 1) 252) (rsxgrv-refuse +rsxgrv-r-values+) (return-from rv-loop nil))
      (dotimes (k +rv-slots+) (setf (aref *rv-save* (+ (* level +rv-slots+) k)) (aref *rv-st* k)))
      (setq *rv-level* (+ level 1))
      (let ((r (grv-theta-open n)))
        (declare (type u32 r))
        (dotimes (k n)
          (let ((slot (aref *rv-list* (+ (* level +rv-slots+) k))))
            (declare (type u32 slot))
            (setf (aref *rv-st* slot) (grv-arg r k (rv-slot-type slot)))))
        ;; a turn may follow any other: the count is not known
        (setq *rv-smax* *rv-limit*)
        (rv-range head (+ end 1) f 1)
        ;; the lanes that branched back to the head go on
        (let ((go (grv "band" (grv "bnot" (aref *rv-st* +rv-on+)) (grv "eq" (aref *rv-st* +rv-pend+) (rsxgrv-c head)))))
          (declare (type u32 go))
          (dotimes (k n) (grv-stage k (aref *rv-st* (aref *rv-list* (+ (* level +rv-slots+) k)))))
          (grv-stage n go)
          (grv-region-close r (+ n 1)))
        (dotimes (k +rv-slots+) (setf (aref *rv-st* k) (aref *rv-save* (+ (* level +rv-slots+) k))))
        (dotimes (k n) (grv-stage k (aref *rv-st* (aref *rv-list* (+ (* level +rv-slots+) k)))))
        (let ((x (grv-theta r n)))
          (declare (type u32 x))
          (dotimes (k n)
            (let ((slot (aref *rv-list* (+ (* level +rv-slots+) k))))
              (declare (type u32 slot))
              (setf (aref *rv-st* slot) (grv-out x k (rv-slot-type slot))))))
        (setq *rv-level* level))))
  nil)

(defun rv-range (from to f skip)
  "translate frame F's slots FROM .. TO - 1: a loop's head opens its θ (but FROM itself when SKIP is 1: the
   θ being translated), a slot no lane reaches is left out"
  (declare (type u32 from to f skip))
  (let ((s from))
    (declare (type u32 s))
    (loop
      (when (or (>= s to) (/= *rsxgrv-why* 0)) (return))
      (when (or (= *grv-full* 1) (>= *rv-budget* 32768)) (rsxgrv-refuse +rsxgrv-r-full+) (return))
      (let ((fl (aref *rv-flags* (+ (* 544 f) s))))
        (declare (type u32 fl))
        (cond ((and (logbitp 2 fl) (not (and (= s from) (= skip 1))))
               (rv-loop s (aref *rv-lend* (+ (* 544 f) s)) f)
               (setq s (+ (aref *rv-lend* (+ (* 544 f) s)) 1)))
              (t (when (logbitp 0 fl) (setq *rv-budget* (+ *rv-budget* 1)) (rv-slot s f))
                 (setq s (+ s 1)))))))
  nil)

;;; ---- the program

(defun rsxgrv-vp-graph (program start limit)
  "the vertex program of PROGRAM (544 slots of 4 words, D0 first) from slot START, VP-RUN's LIMIT of
   instructions, as a grv graph (GRV-RESET first; its roots given): inputs 4 i + c, constants bank 0
   (RSXGRV-VP-CONSTANTS), the transform branch bits parameter word 0, outputs o[k] at 4 k + c -> 1, or 0
   with *RSXGRV-WHY* the reason"
  (declare (type (simple-array u32 (2176)) program) (type u32 start limit))
  (grv-reset)
  (setq *rsxgrv-why* 0 *rv-level* 0 *rv-limit* limit *rv-smax* 0 *rv-budget* 0)
  (dotimes (k 2176) (setf (aref *rv-program* k) (aref program k)))
  (let ((z (rsxgrv-c 0)))
    (declare (type u32 z))
    (dotimes (k +rv-slots+) (setf (aref *rv-st* k) z))
    ;; SHADE-RESET's outputs: (0 0 0 1)
    (dotimes (o 16) (setf (aref *rv-st* (+ +rv-out+ (* 4 o) 3)) (rsxgrv-c #x3F800000))))
  (setf (aref *rv-st* +rv-on+) (rsxgrv-b 0) (aref *rv-st* +rv-pend+) (rsxgrv-c +rv-none+))
  ;; VP-RUN from START: nothing below slot 544 runs nothing
  (when (and (< start 544) (= (rv-scan start 0) 1))
    (if (= (aref *rv-lo* 0) start)
        (setf (aref *rv-st* +rv-on+) (rsxgrv-b 1))
        (setf (aref *rv-st* +rv-pend+) (rsxgrv-c start)))
    (rv-range (aref *rv-lo* 0) (+ (aref *rv-hi* 0) 1) 0 0))
  (when (/= *rsxgrv-why* 0) (return-from rsxgrv-vp-graph 0))
  (let ((s (grv "state0" :imm 0)))
    (declare (type u32 s))
    (dotimes (k 64) (setq s (grv "output" s (aref *rv-st* (+ +rv-out+ k)) :imm k)))
    (grv-root s))
  (when (= *grv-full* 1) (rsxgrv-refuse +rsxgrv-r-full+) (return-from rsxgrv-vp-graph 0))
  1)

(defun rsxgrv-vp-hash (program start limit)
  "a hash of the vertex program's slots, START and LIMIT"
  (declare (type (simple-array u32 (2176)) program) (type u32 start limit))
  (let ((h #xCBF29CE484222325))
    (declare (type u64 h))
    (dotimes (k 2176) (setq h (rsxgrv-mix h (aref program k))))
    (rsxgrv-mix (rsxgrv-mix h start) limit)))

(defun rsx-vp-units (program start)
  "the vertex texture units the vertex program from START samples (bit u: unit u)"
  (declare (type (simple-array u32 (2176)) program) (type u32 start))
  (let ((s start) (units 0))
    (declare (type u32 s units))
    (loop
      (when (>= s 544) (return units))
      (let ((insn (isa.rsx:vp-word program s)))
        (when (= (isa.rsx:vp-decode-vec insn) (rsxgrv-vpv-ix vtxl))
          (setq units (logior units (ash 1 (ldb (byte 2 40) insn)))))
        (when (= (ldb (byte 1 0) insn) 1) (return units)))
      (setq s (+ s 1)))))

(defun rsxgrv-vp-stage-graph (program start limit key iface harness)
  "RSX vertex program from START under KEY as a grv graph, populating IFACE -> 1, or 0 on refusal"
  (declare (type (simple-array u32 (2176)) program) (type u32 start limit harness)
           (type rsx-shade-key key) (type shade-iface iface))
  (grv-reset)
  (rsx-copy-key *rv-key* key)
  (setq *rsxgrv-why* 0 *rsxgrv-untranslated* 0 *rv-level* 0 *rv-limit* limit *rv-smax* 0 *rv-budget* 0
        *rv-key-mode* 1)
  (shade-iface-reset iface (gfx-code shade-stage vertex))
  (dotimes (i 16) (shade-iface-input iface i (gfx-code shade-slot attribute) i 0))
  (shade-iface-output iface 0 (gfx-code shade-slot position) 0)
  (dotimes (k 15) (shade-iface-output iface (+ k 1) (gfx-code shade-slot varying) (+ k 1)))
  (shade-iface-output iface 16 (gfx-code shade-slot point-size) 0)
  (dotimes (i 6) (shade-iface-output iface (+ 17 i) (gfx-code shade-slot clip-distance) i))
  (setf (aref (sif-bank-size iface) 0) (+ +rsx-vp-params+ 4))
  (dotimes (k 2176) (setf (aref *rv-program* k) (aref program k)))
  (let ((z (rsxgrv-c 0)))
    (declare (type u32 z))
    (dotimes (k +rv-slots+) (setf (aref *rv-st* k) z))
    (dotimes (o 16) (setf (aref *rv-st* (+ +rv-out+ (* 4 o) 3)) (rsxgrv-c #x3F800000))))
  (setf (aref *rv-st* +rv-on+) (rsxgrv-b 0) (aref *rv-st* +rv-pend+) (rsxgrv-c +rv-none+))
  (when (and (< start 544) (= (rv-scan start 0) 1))
    (if (= (aref *rv-lo* 0) start)
        (setf (aref *rv-st* +rv-on+) (rsxgrv-b 1))
        (setf (aref *rv-st* +rv-pend+) (rsxgrv-c start)))
    (rv-range (aref *rv-lo* 0) (+ (aref *rv-hi* 0) 1) 0 0))
  (when (/= *rsxgrv-why* 0) (setq *rv-key-mode* 0) (return-from rsxgrv-vp-stage-graph 0))
  (let ((s (grv "state0" :imm 0)))
    (declare (type u32 s))
    (if (= harness 1)
        (dotimes (k 64) (setq s (grv "output" s (aref *rv-st* (+ +rv-out+ k)) :imm k)))
        (let* ((mask (rsk-output-mask key)) (cc (rsk-clip-control key))
               (p0 (aref *rv-st* +rv-out+)) (p1 (aref *rv-st* (+ +rv-out+ 1)))
               (p2 (aref *rv-st* (+ +rv-out+ 2))) (p3 (aref *rv-st* (+ +rv-out+ 3)))
               (ax (grv "cbank" (rsxgrv-c (* 4 (+ +rsx-vp-params+ 1))) :imm 0))
               (ay (grv "cbank" (rsxgrv-c (+ (* 4 (+ +rsx-vp-params+ 1)) 1)) :imm 0))
               (bx (grv "cbank" (rsxgrv-c (* 4 (+ +rsx-vp-params+ 2))) :imm 0))
               (by (grv "cbank" (rsxgrv-c (+ (* 4 (+ +rsx-vp-params+ 2)) 1)) :imm 0))
               (nx (grv "fadd" (grv "fmul" p0 ax) (grv "fmul" p3 bx)))
               (ny (grv "fadd" (grv "fmul" p1 ay) (grv "fmul" p3 by))))
          (declare (type u32 mask cc p0 p1 p2 p3 ax ay bx by nx ny))
          (setq s (grv "output" s nx :imm 0) s (grv "output" s ny :imm 1)
                s (grv "output" s p2 :imm 2) s (grv "output" s p3 :imm 3))
          (dotimes (k 15)
            (let* ((o (+ k 1))
                   (bit (case o (1 0) (2 1) (3 2) (4 3) (5 4) (6 13) (15 12) (otherwise (+ o 7)))))
              (declare (type u32 o bit))
              (dotimes (c 4)
                (let ((v (if (logbitp bit mask)
                             (aref *rv-st* (+ +rv-out+ (* 4 o) c))
                             (rsxgrv-c (if (= c 3) #x3F800000 0)))))
                  (declare (type u32 v))
                  (setq s (grv "output" s v :imm (+ (* 4 o) c)))))))
          (let ((ps (if (logbitp 5 mask)
                        (aref *rv-st* (+ +rv-out+ 24))
                        (grv "cbank" (rsxgrv-c (* 4 +rsx-vp-params+)) :imm 0))))
            (declare (type u32 ps))
            (setq s (grv "output" s ps :imm 64)))
          (dotimes (i 6)
            (let ((mode (ldb (byte 4 (* 4 i)) cc)))
              (declare (type u32 mode))
              (when (or (= mode 1) (= mode 2))
                (let* ((src (aref *rv-st* (+ +rv-out+ (* 4 (if (< i 3) 5 6)) (+ 1 (mod i 3)))))
                       (d (if (= mode 1) (grv "xor" src (rsxgrv-c #x80000000)) src)))
                  (declare (type u32 src d))
                  (setq s (grv "output" s d :imm (* 4 (+ 17 i))))))))))
    (grv-root s))
  (setq *rv-key-mode* 0)
  (when (= *grv-full* 1) (rsxgrv-refuse +rsxgrv-r-full+) (return-from rsxgrv-vp-stage-graph 0))
  1)

(defun rsxgrv-vp-constants (constants banks)
  "the vertex program's constants c[0..467] (CONSTANTS, 4 words each) into bank 0 of BANKS, c[468..511] 0"
  (declare (type (simple-array u32 (1872)) constants) (type (simple-array u32 (4096)) banks))
  (dotimes (k 1872) (setf (aref banks k) (aref constants k)))
  (dotimes (k 176) (setf (aref banks (+ 1872 k)) 0))
  nil)
