;;;; x86vec.lisp - the x86-64 host layer's lanes: the lane bodies of the :v128 tiles, a lane map covered through them.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A guest register held whole in an xmm register makes a guest lane map
;;;; (a VMAP: the SPU, VMX, the VUs) the same map of the xmm register's
;;;; lanes. The :v128 tiles (x86.lisp) carry their lane bodies (:lanes,
;;;; X86-FORM-LANES), and the cover takes a VMAP through them (the :x86
;;;; table's :lane-cover, X86-VEC-LANE-COVER): one table for whole registers
;;;; and lanes.
;;;;
;;;; A lane body is not written by hand: X86-LANE-BODY runs a form's SDM body
;;;; on symbols as a shared DAG (X86-DAG-RUN) and reads the bits of each lane
;;;; of its result off it (X86-LANE-FIELD: dpb chains, vmaps, the logic
;;;; operations, choices, the low bits of arithmetic); the form is a lane map
;;;; at width W when every lane is the same function of the operands' same
;;;; lane. A form the SDM writes per lane (PCMPGTD, PMULLD, PMADDWD) and one it
;;;; writes as a VMAP (PADDD) are found the same way; a form whose lane k reads
;;;; another lane (PSHUFD, PSRLDQ, PMOVSXWD) is no lane map.
;;;;
;;;; In a lane cover the kinds are :lane8 ... :lane64 (X86-LANE-KIND; keywords,
;;;; as the cover reads a list kind as an immediate's) and (:imm n :zext); a
;;;; lane known at translation (STATIC-P) is a constant vector loaded from
;;;; memory (priced as MOVDQA xmm, m128).
;;;;
;;;; X86-LANE-ALTERNATIVES are the other spellings of a lane body the cover
;;;; tries: the core vocabulary's lane identities, true on any host (tile.lisp,
;;;; LANE-ALTERNATIVES, proved in tests/isel/spux86l.lisp and checked with ucas
;;;; over their domains; the float lanes' NaN rules on the exact lane tiles,
;;;; fexact.lisp), and x86's own comparison masks.

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(x86-lane-body x86-form-lanes x86-vec-tiles x86-vec-width-tiles x86-vec-lane-cover
            x86-lane-alternatives x86-vec-leaf-cost))

  ;; ---- the lane body of an xmm form ----------------------------------------------

  (defvar *x86-vec-bits* 128
    "the vector register whose lanes are read: 128 (xmm, the :v128 tiles), 256 (ymm: grvx64.lisp's lanes)")

  (defun x86-vec-operand-p (o)
    "is operand O, (name role class width access . options), a vector register of *X86-VEC-BITS* (or its
     memory operand): an xmm one by default"
    (and (eq (third o) 'isa.x86::vec) (eql (fourth o) *x86-vec-bits*) (member (second o) '(:reg :rm :vvvv :is4))))

  (defun x86-imm-operand-p (o)
    (and (eq (third o) 'isa.x86::imm) (<= (fourth o) 8)))

  (defun x86-lane-rename (e vecs k w)
    "E (a lane's bits) with each bit range of a vector operand inside lane K
     of width W as that range of the lane variable named after the operand;
     throws NOT-LANES for a range outside lane K"
    (cond ((atom e) e)
          ((eq (car e) 'quote) e)
          ;; a whole lane of V at a position the operands give ((* w idx)):
          ;; PSHUFB's data operand, read whole by every lane
          ((and (eq (car e) 'bit-field) (member (second e) vecs) (not (integerp (third e)))
                (eql (fourth e) w) (consp (third e)) (eq (car (third e)) '*) (= (length (third e)) 3)
                (eql (second (third e)) w))
           `(lane-le ,w ,(second e) ,(x86-lane-rename (third (third e)) vecs k w)))
          ((and (eq (car e) 'bit-field) (member (second e) vecs))
           (unless (integerp (third e)) (throw 'not-lanes nil))
           (let ((q (- (third e) (* k w))) (r (fourth e)))
             (unless (and (>= q 0) (<= (+ q r) w)) (throw 'not-lanes nil))
             (if (and (= q 0) (= r w)) (second e) `(bit-field ,(second e) ,q ,r))))
          (t (cons (car e) (mapcar (lambda (y) (x86-lane-rename y vecs k w)) (cdr e))))))

  ;; A form's body is run on symbols by X86-DAG-RUN rather than SYMEXEC: a
  ;; form the SDM writes byte by byte (PCMPEQB, PBLENDVB) tests each byte of
  ;; the result so far, and a value that holds the previous one three times
  ;; over is a tree of 3^16 nodes for SYMEXEC's walks. Here each statement
  ;; only builds the value from the shared values before it (a DAG), and
  ;; X86-LANE-FIELD reads it once per node and bit range.

  (defun x86-dag-expr (e env)
    "expression E with each variable bound in ENV as its value (shared, not copied)"
    (cond ((symbolp e) (let ((b (assoc e env))) (if b (cdr b) e)))
          ((atom e) e)
          ((eq (car e) 'quote) e)
          ((eq (car e) 'lambda)
           (list* 'lambda (second e)
                  (mapcar (lambda (y) (x86-dag-expr y (remove-if (lambda (b) (member (car b) (second e))) env)))
                          (cddr e))))
          (t (cons (car e) (mapcar (lambda (y) (x86-dag-expr y env)) (cdr e))))))

  (defun x86-dag-set (env v value)
    "ENV with the innermost binding of V now VALUE"
    (let ((done nil))
      (unless (assoc v env) (throw 'not-lanes nil))
      (mapcar (lambda (b) (if (and (not done) (eq (car b) v)) (progn (setq done t) (cons v value)) b)) env)))

  (defun x86-dag-run (forms env)
    "ENV after the statements FORMS of a form's body (setq, let, if, when,
     unless, cond, progn); throws NOT-LANES on any other. A LET's
     declarations are none: sdmgen declares a temporary wider than 64 bits at
     its width for ctil's lowering, which SYMEXEC skips too"
    (dolist (f forms env)
      (unless (consp f) (throw 'not-lanes nil))
      (case (car f)
        (setq (loop for (v e) on (cdr f) by #'cddr
                    do (setq env (x86-dag-set env v (x86-dag-expr e env)))))
        (progn (setq env (x86-dag-run (cdr f) env)))
        ((let let*)
         (let ((inner env))
           (dolist (b (second f))
             (let ((v (if (consp b) (first b) b)) (e (if (consp b) (second b) nil)))
               (setq inner (acons v (x86-dag-expr e (if (eq (car f) 'let*) inner env)) inner))))
           (setq inner (x86-dag-run (remove-if #'declare-form-p (cddr f)) inner))
           ;; the let's own bindings go; what it set outside stays
           (dolist (b (second f))
             (let ((v (if (consp b) (first b) b)))
               (setq inner (remove (assoc v inner) inner :count 1))))
           (setq env inner)))
        ((if when unless)
         (let* ((c (x86-dag-expr (second f) env))
                (a (x86-dag-run (if (eq (car f) 'if) (list (third f)) (if (eq (car f) 'when) (cddr f) nil)) env))
                (b (x86-dag-run (if (eq (car f) 'if) (cdddr f) (if (eq (car f) 'unless) (cddr f) nil)) env)))
           (setq env (mapcar (lambda (x y) (if (eq (cdr x) (cdr y)) x (cons (car x) (list 'if c (cdr x) (cdr y)))))
                             a b))))
        (cond
          (setq env (x86-dag-run (list (reduce (lambda (clause rest) `(if ,(car clause) (progn ,@(cdr clause)) ,rest))
                                               (cdr f) :from-end t :initial-value nil))
                                 env)))
        (t (throw 'not-lanes nil)))))

  (defun x86-lane-canonicalize (e w)
    "E with full-lane bit-fields above bit 0 written as wrapped right shifts,
     matching VMAP-spelled lane bodies"
    (dag-rewrite (lambda (x walk)
                   (cond ((and (eq (car x) 'bit-field) (integerp (third x))
                               (eql (fourth x) w) (> (third x) 0))
                          (values `(wrap ,w (ash ,(funcall walk (second x)) ,(- (third x)))) t))
                         (t (values nil nil))))
                 e))

  (defun x86-lane-fits-p (x w)
    "Does X statically fit in W unsigned bits via leaf/constant/bitwise/if structure
     (preserving (wrap W (ash ...)) for shift templates)?"
    (cond ((integerp x) (<= 0 x (1- (ash 1 w))))
          ((symbolp x) (let ((u (uwidth x))) (and u (<= u w))))
          ((atom x) nil)
          ((member (car x) '(logand logior logxor))
           (every (lambda (a) (x86-lane-fits-p a w)) (cdr x)))
          ((and (eq (car x) 'if) (= (length x) 4))
           (and (x86-lane-fits-p (third x) w) (x86-lane-fits-p (fourth x) w)))
          ((and (eq (car x) 'wrap) (eql (second x) w) (= (length x) 3)) t)
          (t nil)))

  (defun x86-strip-lane-wrap (e w)
    "E with redundant (wrap W y) wrappers removed where Y statically fits in
     W bits without stripping (wrap W (ash ...)), preserving (sext W (wrap W ...))"
    (dag-rewrite (lambda (x walk)
                   (cond ((and (eq (car x) 'sext) (eql (second x) w) (= (length x) 3))
                          (values x t))
                         ((and (eq (car x) 'wrap) (eql (second x) w) (= (length x) 3))
                          (let ((y (funcall walk (third x))))
                            (values (if (x86-lane-fits-p y w) y `(wrap ,w ,y)) t)))
                         (t (values nil nil))))
                 e))

  (defun x86-lane-body (f w &optional (forms (isa.x86:x86f-body f)))
    "-> the lane parameters (its xmm operands it reads, then its immediates)
     and the lane body of form F (its semantics FORMS) at lane width W, when
     every W-bit lane of its result is that body of the operands' same lane;
     nil otherwise"
    (let* ((ops (isa.x86:x86f-operands f))
           (dest (find-if (lambda (o) (member (fifth o) '(:w :rw))) ops))
           (vecs (mapcar #'first (remove-if-not #'x86-vec-operand-p ops)))
           (imms (loop for o in ops when (x86-imm-operand-p o) collect (cons (first o) (fourth o)))))
      (catch 'not-lanes
        (let* ((*lane-field-memo* (make-hash-table :test 'eq))
               (outer-uwidth *uwidth-leaf*)
               (start (mapcar (lambda (o) (cons (first o) (first o))) ops))
               (env (x86-dag-run forms start)))
          ;; the destination is the one operand it writes
          (dolist (o ops)
            (unless (or (eq o dest) (eq (cdr (assoc (first o) env)) (first o))) (throw 'not-lanes nil)))
          (let ((e (cdr (assoc (first dest) env))) (body nil))
            (dotimes (k (floor *x86-vec-bits* w))
              (let ((l (let* ((*uwidth-leaf* outer-uwidth)
                              (s (simp (search-shape (x86-lane-canonicalize
                                                      (x86-lane-rename (lane-field e (* k w) w vecs imms) vecs k w)
                                                      w)))))
                         (let ((*uwidth-leaf* (lambda (x) (if (member x vecs) w (and outer-uwidth (funcall outer-uwidth x))))))
                           (x86-strip-lane-wrap s w)))))
                (if (= k 0) (setq body l) (unless (equal l body) (throw 'not-lanes nil)))))
            (when (or (free-flags-p body) (mentions-name-p body "UNDEFINED")) (throw 'not-lanes nil))
            (let ((lanes (remove-if-not (lambda (v) (mentions-p body (list v))) vecs)))
              (values (append lanes (remove-if-not (lambda (i) (mentions-p body (list i))) (mapcar #'car imms)))
                      body)))))))

  ;; ---- the tiles ---------------------------------------------------------------------

  (defun x86-form-lanes (f)
    "-> ((w params body okinds) ...): the lane bodies of xmm form F, one per
     lane width at which its result is a lane map; X86-TILE-VARIANT puts
     them on F's :v128 tile (its :lanes)"
    (let ((ops (isa.x86:x86f-operands f)) (out nil))
      (dolist (w *lane-widths* (nreverse out))
        (multiple-value-bind (params body) (x86-lane-body f w)
          (when params
            (push (list w params body
                        (mapcar (lambda (p)
                                  (let ((o (find p ops :key #'first)))
                                    (cond ((x86-imm-operand-p o) (list :imm (fourth o) :zext))
                                          ;; read only as a whole register, by lane index
                                          ((whole-only-p p body) :v128)
                                          (t (lane-kind w)))))
                                params))
                  out))))))

  ;; ---- float lane tiles: the float forms under MXCSR's reset value ------------------
  ;; A float form's semantics read MXCSR (rounding, DAZ, FTZ) and set its
  ;; flags. The kit never changes MXCSR (docs/float.md: no global float
  ;; state), so a recompiled float form runs under its reset value: round to
  ;; nearest even, no DAZ or FTZ, every exception masked, the flags no value
  ;; depends on. Under it a sum, difference, product,
  ;; fused multiply-add, quotient or square root form is the IEEE primitive
  ;; in :rne where its result is no NaN (where IEEE gives one, from a NaN
  ;; operand or an invalid operation such as an infinity less itself, x86's
  ;; NaN rule and its indefinite NaN may give another). Such a tile is
  ;; :finite: the lane cover binds it only to binary64 operands DOUBLE-FACTS
  ;; shows finite (a pair of infinities makes an invalid operation, which
  ;; the bind of one operand cannot see), and the prover leaves its result
  ;; free where it may be a NaN (prove.lisp's floats). An EVEX form with
  ;; embedded rounding (gen/avx512.lisp: x86-fp's :er) rounds in the mode
  ;; it names, with no flag and no exception (SAE): its tile is the same
  ;; primitive in that mode, a form only a build CPU with AVX-512F has
  ;; (X86-FORM-HOST-P).

  (defun x86-reset-mxcsr-form (x)
    "X, a float form's semantics, with each x86-fp and x86-fp-fma (fp.lisp)
     as its IEEE primitive in round to nearest even, or in the mode an EVEX
     form's embedded rounding (:er) names"
    (cond ((or (atom x) (eq (car x) 'quote)) x)
          ((and (symbolp (car x)) (string= (symbol-name (car x)) "X86-FP"))
           (destructuring-bind (op fmt args &key (er :rne)) (cdr x)
             `(,op ,fmt ,er ,@(mapcar #'x86-reset-mxcsr-form args))))
          ((and (symbolp (car x)) (string= (symbol-name (car x)) "X86-FP-FMA"))
           (destructuring-bind (fmt (a b c) &rest opts) (cdr x)
             (let ((a (x86-reset-mxcsr-form a)) (b (x86-reset-mxcsr-form b)) (c (x86-reset-mxcsr-form c))
                   (er (or (second (member :er opts)) :rne)))
               `(ffma ,fmt ,er ,(if (member :negate-product opts) `(fneg ,fmt ,a) a) ,b
                      ,(if (member :negate-addend opts) `(fneg ,fmt ,c) c)))))
          ;; a conversion between formats, and one of an integer: fcvt and int-to-f (a NaN converted is
          ;; x86's quieted one with its payload, which a :finite tile leaves free)
          ((and (symbolp (car x)) (string= (symbol-name (car x)) "X86-FP-CVT"))
           (destructuring-bind (to from (a) &key (er :rne)) (cdr x)
             `(fcvt ,to ,from ,er ,(x86-reset-mxcsr-form a))))
          ((and (symbolp (car x)) (string= (symbol-name (car x)) "X86-FP-FROM-INT"))
           (destructuring-bind (to (i) &key (er :rne)) (cdr x)
             `(int-to-f ,to ,er ,(x86-reset-mxcsr-form i))))
          ;; a conversion to a W-bit integer: toward zero (:truncate) or in the mode named, a NaN or a value
          ;; out of range the integer indefinite (fp.lisp, X86-FP-TO-INT-RESET-FORM)
          ((and (symbolp (car x)) (string= (symbol-name (car x)) "X86-FP-TO-INT"))
           (destructuring-bind (from w signedness &rest options-and-args) (cdr x)
             (let ((a (x86-reset-mxcsr-form (first (car (last options-and-args)))))
                   (mode (cond ((member :truncate options-and-args) :rtz)
                               ((member :er options-and-args) (second (member :er options-and-args)))
                               (t :rne))))
               (isa.x86:x86-fp-to-int-reset-form from w signedness mode a))))
          ;; a float comparison predicate (CMPPS/CMPPD/CMPSS/CMPSD and VEX forms: fp.lisp, X86-FP-CMP)
          ((and (symbolp (car x)) (string= (symbol-name (car x)) "X86-FP-CMP"))
           (destructuring-bind (fmt pred (a b)) (cdr x)
             (isa.x86:x86-fp-cmp-reset-form fmt (x86-reset-mxcsr-form pred)
                                            (x86-reset-mxcsr-form a) (x86-reset-mxcsr-form b))))
          ;; SDM comparison bodies test (if (eq cmpK t) ...): simplify boolean comparison against T
          ((and (eq (car x) 'eq) (= (length x) 3) (eq (third x) t))
           (x86-reset-mxcsr-form (second x)))
          ((symbolp (car x)) (cons (car x) (mapcar #'x86-reset-mxcsr-form (cdr x))))
          (t (mapcar #'x86-reset-mxcsr-form x))))

  (defun x86-exact-lane-body (body params)
    "BODY, a lane's (OP FMT MODE p1 p2) of PARAMS (fadd fsub fmul fdiv), (fsqrt FMT MODE p) or (ffma FMT MODE
     p q r), as x86's exact value of that lane (fp.lisp's X86-FP-EXACT-FORM, X86-FP-SQRT-EXACT-FORM,
     X86-FP-FMA-EXACT-FORM); nil for another body"
    (cond ((and (consp body) (member (car body) '(fadd fsub fmul fdiv)) (= (length body) 5)
                (member (second body) '(:f32 :f64)) (keywordp (third body)) (equal (cdddr body) params))
           (simp (isa.x86:x86-fp-exact-form (first body) (third body) (fourth body) (fifth body) (second body))))
          ((and (consp body) (eq (car body) 'fsqrt) (= (length body) 4)
                (member (second body) '(:f32 :f64)) (keywordp (third body)) (equal (cdddr body) params))
           (simp (isa.x86:x86-fp-sqrt-exact-form (third body) (fourth body) (second body))))
          ((and (consp body) (eq (car body) 'ffma) (= (length body) 6)
                (member (second body) '(:f32 :f64)) (keywordp (third body))
                (every (lambda (x) (member x params)) (cdddr body))
                (= (length (remove-duplicates (cdddr body))) 3))
           (destructuring-bind (fmt mode a b c) (cdr body)
             (simp (isa.x86:x86-fp-fma-exact-form mode a b c fmt))))))

  (defun x86-exact-v128-body (lanes body)
    "a float form's value BODY as the map of its one lane body (LANES, X86-FLOAT-TILES': each lane the same
     function of the operands' same lane, however the SDM writes it, a VMAP or a DPB chain) with each lane
     x86's exact value (X86-EXACT-LANE-BODY); BODY as it is for another form"
    (let ((exact (and (= (length lanes) 1)
                      (destructuring-bind (w params lane okinds) (first lanes)
                        (declare (ignore okinds))
                        (let ((e (x86-exact-lane-body lane params)))
                          (and e `(vmap ,w (lambda ,params ,e) ,@params)))))))
      (or exact body)))

  (defun x86-lane-cmp-alternatives (expr w)
    "a guest's binary32 lane mask of (flt X Y), (fle X Y) or (feq X Y) as each derived comparison tile's
     lane body (X86-FLOAT-TILES) of X, Y and the predicate whose truth is the guest's, written as that
     body is so the tile's unify binds its immediate. The table reads flt and feq both; the prover relates
     them to fle by the singles' bits (fexact.lisp, FEXACT-F32-COMPARE)"
    (when (and (= w 32) (eq (car expr) 'if) (= (length expr) 4) (eql (fourth expr) 0)
               (member (third expr) (list #xFFFFFFFF '(wrap 32 (ones 32))) :test #'equal)
               (consp (second expr)) (eq (car (second expr)) '=) (eql (third (second expr)) 1)
               (consp (second (second expr))) (member (car (second (second expr))) '(flt fle feq))
               (eq (second (second (second expr))) :f32))
      (destructuring-bind (op fmt x y) (second (second expr))
        (declare (ignore fmt))
        (let* ((nibble (ecase op (flt #b0010) (fle #b0110) (feq #b0100)))
               (p (loop for k from 0 below 8
                        when (= (ldb (byte 4 (* 4 k)) (isa.x86:x86-cmp-truth-table)) nibble) return k)))
          (when p
            (loop for tl in (x86-float-tiles)
                  when (and (getf tl :exact) (getf tl :lanes) (eql (first (first (getf tl :lanes))) 32)
                            (mentions-p (third (first (getf tl :lanes))) '(funord)))
                    collect (destructuring-bind (w params lane okinds) (first (getf tl :lanes))
                              (declare (ignore w okinds))
                              (sublis (list (cons (first params) x) (cons (second params) y) (cons (third params) p))
                                      lane))))))))

  (defvar *x86-float-tiles* nil)

  (defun x86-float-tiles ()
    "the :v128 tiles of the float forms of xmm operands under MXCSR's reset
     value (above), with their lane bodies: arithmetic forms :finite, comparisons
     (CMPPS/CMPPD/VCMPPS/VCMPPD, read through X86-FP-CMP) and conversions of a lane's
     width to an integer or from one (CVTTPS2DQ, CVTDQ2PS) :exact"
    (or *x86-float-tiles*
        (setq *x86-float-tiles*
              (let ((out nil))
                (dolist (f (isa.x86:x86-form-list) (nreverse out))
                  (let ((ops (isa.x86:x86f-operands f)))
                    (when (and (isa.x86:x86f-float f) (null (isa.x86:x86f-unread f)) (isa.x86:x86f-body f)
                               (eql (isa.x86:x86f-vlen f) 128)
                               (every (lambda (o) (or (x86-vec-operand-p o) (x86-imm-operand-p o))) ops)
                               (isa.x86:x86-form-host-p f)
                               (isa.x86::x86-form-cost-units (isa.x86:x86f-name f)))
                      (let* ((forms (x86-reset-mxcsr-form (isa.x86:x86f-body f)))
                             (lanes (loop for w in '(32 64)
                                          for (params body) = (multiple-value-list (x86-lane-body f w forms))
                                          when (and params (mentions-p body '(fadd fsub fmul ffma fdiv fsqrt funord fcvt-to-int int-to-f)))
                                            collect (list w params body
                                                          (mapcar (lambda (p) (if (x86-imm-operand-p (find p ops :key #'first))
                                                                                  (list :imm 8 :zext) (lane-kind w)))
                                                                  params)))))
                        (when lanes
                          (let* ((dest (find-if (lambda (o) (member (fifth o) '(:w :rw))) ops))
                                 ;; a write-only operand holds nothing the form reads: 0, so that a result
                                 ;; written lane by lane into it (an EVEX form's) names none of it
                                 (env (catch 'not-lanes
                                        (x86-dag-run forms (mapcar (lambda (o) (cons (first o) (if (eq (fifth o) :w) 0 (first o))))
                                                                   ops))))
                                 ;; a lane map of a comparison, or of a conversion to an integer or from one of
                                 ;; the lane's width (CVTTPS2DQ, CVTDQ2PS: x86's indefinite integer included,
                                 ;; every lane exact)
                                 (cmp-p (and (= (length lanes) 1)
                                             (or (mentions-p (third (first lanes)) '(funord))
                                                 (and (mentions-p (third (first lanes)) '(fcvt-to-int int-to-f))
                                                      (not (mentions-p (third (first lanes)) '(fadd fsub fmul ffma fdiv fsqrt fcvt)))))))
                                 ;; a lane map of a comparison or of a sum, difference, product or quotient: each
                                 ;; lane x86's exact value, NaNs included, which a plan through its lane tiles is
                                 (body (and env
                                            (if cmp-p
                                                (destructuring-bind (w params lane okinds) (first lanes)
                                                  (declare (ignore okinds))
                                                  (let ((vparams (remove-if-not (lambda (p) (x86-vec-operand-p (find p ops :key #'first)))
                                                                                params)))
                                                    `(vmap ,w (lambda ,vparams ,lane) ,@vparams)))
                                                (x86-exact-v128-body lanes (cdr (assoc (first dest) env))))))
                                 ;; the operands the body reads, which a plan through the lane tiles passes
                                 (params (remove-if-not (lambda (o) (and (or (x86-vec-operand-p o) (x86-imm-operand-p o))
                                                                         (mentions-p body (list (first o)))))
                                                        ops)))
                            (when env
                              (push (list :op (isa.x86:x86f-name f) :rkind :v128
                                          :params (mapcar #'first params)
                                          :okinds (mapcar (lambda (o) (if (x86-imm-operand-p o) (list :imm (fourth o) :zext) :v128))
                                                          params)
                                          :body body :lanes lanes (if cmp-p :exact :finite) t)
                                    out))))))))))))

  ;; ---- scalar float tiles ---------------------------------------------------------
  ;; A scalar float form (ADDSD, VFMADD213SS, CVTSD2SS, CVTSI2SD) computes
  ;; the low lane of its xmm result from its sources' low lanes. Its tile is
  ;; of kind :f64 or :f32, a binary64 or binary32 value in the low lane of an
  ;; xmm register (the bits above are not the value's), from operands of the
  ;; same kinds (:i64, a GPR, for an integer source), under MXCSR's reset
  ;; value as the lane tiles are (above): the IEEE primitive in :rne, or in
  ;; the mode an EVEX form's embedded rounding names; :finite as they are. A
  ;; guest's scalar float held in an xmm register (a PPU FPR) is that lane.
  ;; A conversion to an integer (CVTTSD2SI, VCVTTSS2USI) writes a 64-bit GPR:
  ;; its tile is of kind :i64, the integer x86 gives for the low lane, its
  ;; indefinite included. An EVEX form is a tile only where the build CPU has
  ;; AVX-512F (X86-FORM-HOST-P): code made for a CPU without it never holds one.

  (defparameter *x86-scalar-float-ops* '(fadd fsub fmul ffma fdiv fsqrt fcvt int-to-f fcvt-to-int funord)
    "the primitives a scalar float tile's body computes")

  (defun x86-float-kind (w)
    "the kind of a W-bit float in an xmm register's low lane, or nil"
    (case w (64 :f64) (32 :f32) (t nil)))

  (defun x86-fp-form-left-p (x)
    "does X still hold one of fp.lisp's forms (x86-fp-to-int: no reset form for it)?"
    (cond ((symbolp x) (let ((n (symbol-name x))) (and (>= (length n) 6) (string= (subseq n 0 6) "X86-FP"))))
          ((consp x) (and (not (eq (car x) 'quote)) (some #'x86-fp-form-left-p x)))
          (t nil)))

  (defun x86-scalar-rename (e vecs)
    "E, a lane's bits whose xmm operands VECS appear as (bit-field v 0 w), with each
     such field the variable V -> E and an alist (v . w); throws NOT-LANES for an
     operand read at another position, or at two widths"
    (let ((widths nil))
      (labels ((walk (x)
                 (cond ((atom x) (if (member x vecs) (throw 'not-lanes nil) x))
                       ((eq (car x) 'quote) x)
                       ((and (eq (car x) 'bit-field) (member (second x) vecs))
                        (unless (and (eql (third x) 0) (x86-float-kind (fourth x))) (throw 'not-lanes nil))
                        (let ((seen (assoc (second x) widths)))
                          (cond ((null seen) (push (cons (second x) (fourth x)) widths))
                                ((/= (cdr seen) (fourth x)) (throw 'not-lanes nil))))
                        (second x))
                       (t (cons (car x) (mapcar #'walk (cdr x)))))))
        (let ((body (walk e)))
          (values body widths)))))

  (defun x86-read-narrow-p (var form w)
    "is every read of VAR in FORM the operand of a (wrap k VAR) or (sext k VAR), k <= W: its low W bits
     alone?"
    (labels ((walk (x)
               (cond ((eq x var) nil)
                     ((atom x) t)
                     ((and (member (car x) '(wrap sext)) (integerp (second x)) (eq (third x) var)) (<= (second x) w))
                     (t (every #'walk (cdr x))))))
      (walk form)))

  (defun x86-scalar-float-tile (f)
    "form F's scalar float tile (above), or nil: F a scalar form (an SD or SS
     mnemonic: a packed one computes the other lanes too) of xmm operands of 128
     bits and GPR ones (an integer source), whose result's low 64 or 32 bits are
     a float primitive of its operands' low lanes; or a scalar conversion to an
     integer (SD2 or SS2 in its mnemonic) whose 64-bit GPR result is one"
    (let* ((ops (isa.x86:x86f-operands f))
           (m (isa.x86::x86-mnemonic f))
           (dest (find-if (lambda (o) (member (fifth o) '(:w :rw))) ops))
           (to-gpr (and dest (eq (x86-operand-kind dest) :i64) (eql (fourth dest) 64)
                        (or (search "sd2" m) (search "ss2" m))))
           (vecs (mapcar #'first (remove-if-not #'x86-vec-operand-p ops)))
           (gprs (loop for o in ops when (and (eq (x86-operand-kind o) :i64) (not (and to-gpr (eq o dest))))
                       collect (cons (first o) (fourth o))))
           (imms (loop for o in ops when (x86-imm-operand-p o) collect (cons (first o) (fourth o)))))
      (when (and dest (> (length m) 2)
                 (or to-gpr
                     (and (x86-vec-operand-p dest) (member (subseq m (- (length m) 2)) '("sd" "ss") :test #'string=)))
                 (every (lambda (o) (or (x86-vec-operand-p o) (eq (x86-operand-kind o) :i64) (x86-imm-operand-p o))) ops))
        (catch 'not-lanes
          (let* ((*lane-field-memo* (make-hash-table :test 'eq))
                 (forms (x86-reset-mxcsr-form (isa.x86:x86f-body f)))
                 (env (x86-dag-run forms (mapcar (lambda (o) (cons (first o) (first o))) ops)))
                 (e (cdr (assoc (first dest) env))))
            ;; nothing written but the destination
            (dolist (o ops)
              (unless (or (eq o dest) (eq (cdr (assoc (first o) env)) (first o))) (throw 'not-lanes nil)))
            ;; the result's low 64 bits, else its low 32 (a single's form leaves the next 32 its source's); a
            ;; GPR's 64
            (dolist (w (if to-gpr '(64) '(64 32)))
              (let ((tile
                      (catch 'not-lanes
                        (let ((lane (simp (lane-field e 0 w vecs (append gprs imms)))))
                          (when (and (mentions-p lane *x86-scalar-float-ops*) (not (x86-fp-form-left-p lane))
                                     (not (free-flags-p lane)) (not (mentions-name-p lane "UNDEFINED")))
                            (multiple-value-bind (body widths) (x86-scalar-rename lane vecs)
                              (let* ((params (append (remove-if-not (lambda (v) (assoc v widths)) vecs)
                                                     (remove-if-not (lambda (g) (mentions-p body (list g)))
                                                                    (mapcar #'car gprs))
                                                     (remove-if-not (lambda (i) (mentions-p body (list i)))
                                                                    (mapcar #'car imms))))
                                     (cmp-p (mentions-p body '(funord))))
                                (list* :op (isa.x86:x86f-name f) :rkind (if to-gpr :i64 (x86-float-kind w))
                                       :params params
                                       :okinds (mapcar (lambda (p)
                                                         (cond ((assoc p widths) (x86-float-kind (cdr (assoc p widths))))
                                                               ((assoc p imms) (list :imm (cdr (assoc p imms)) :zext))
                                                               (t :i64)))
                                                       params)
                                       ;; a primitive's value has its format's width: no wrap of it. A GPR
                                       ;; operand narrower than its register (VCVTUSI2SS's r32) is its low
                                       ;; bits, unless the body reads it so already (a signed one's sext)
                                       :body (let ((b (simp (sublis (loop for (g . gw) in gprs
                                                                          when (and (< gw 64) (mentions-p body (list g))
                                                                                    (not (x86-read-narrow-p g body gw)))
                                                                            collect (cons g `(wrap ,gw ,g)))
                                                                    body))))
                                               (if (and (consp b) (eq (car b) 'wrap) (eql (second b) w) (consp (third b))
                                                        (member (car (third b)) *x86-scalar-float-ops*))
                                                   (third b)
                                                   b))
                                       ;; comparisons are exact; a NaN x86 makes otherwise (an integer converted makes none)
                                       (if cmp-p
                                           '(:exact t)
                                           (list :finite (and (mentions-p body '(fadd fsub fmul ffma fdiv fsqrt fcvt)) t)))))))))))
                (when tile (return tile)))))))))

  (defvar *x86-scalar-float-tiles* nil "((form list . host features) . the tiles): X86-SCALAR-FLOAT-TILES' answer for those")

  (defun x86-scalar-float-tiles ()
    "the scalar float tiles (above) of the forms the build CPU runs and the cost model prices"
    (let ((key (cons isa.x86::*x86-form-list* (isa.x86:x86-host-features))))
      (unless (equal (car *x86-scalar-float-tiles*) key)
        (setq *x86-scalar-float-tiles*
              (cons key
                    (loop for f in (isa.x86:x86-form-list)
                          for tl = (and (isa.x86:x86f-float f) (null (isa.x86:x86f-unread f)) (isa.x86:x86f-body f)
                                        (eql (isa.x86:x86f-vlen f) 128)
                                        (isa.x86:x86-form-host-p f)
                                        (isa.x86::x86-form-cost-units (isa.x86:x86f-name f))
                                        (x86-scalar-float-tile f))
                          when tl collect tl))))
      (cdr *x86-scalar-float-tiles*)))

  ;; ---- scalar floats on general registers ---------------------------------------------
  ;; A guest's float register that is a 64-bit leaf (a PPU FPR, an :i64 the
  ;; state holds between instructions) reaches a scalar float tile through
  ;; general registers: X86-SCALAR-GPR-TILES makes each scalar float tile an
  ;; :i64 one, (:xmm FORM), the same body over the operands' bits (a single's
  ;; operand its low 32), which the emitter computes as VMOVQ (VMOVD for a
  ;; single) of each float operand into a scratch XMM register, the form, and
  ;; VMOVQ (VMOVD) of its result back (src/rec/gen.lisp, XMM-NODE); its price
  ;; is theirs (X86-COST). Values stay in the kinds the cover already has,
  ;; and a float value's tests and choices are integer ones on its bits.

  (defun x86-gpr-float-body (body params widths)
    "BODY of a scalar float tile over PARAMS read from general registers: a
     single's operand (width 32) the low 32 bits of its register"
    (sublis (loop for p in params for w in widths when (eql w 32) collect (cons p `(wrap 32 ,p))) body))

  (defun x86-singles (params)
    "PARAMS as a single's operands read from general registers: each its low 32 bits"
    (mapcar (lambda (p) `(wrap 32 ,p)) params))

  (defvar *x86-scalar-gpr-tiles* nil "((form list . host features) . the tiles): X86-SCALAR-GPR-TILES' answer")

  (defun x86-scalar-gpr-tiles ()
    "the scalar float tiles on general registers (above), including scalar comparisons derived
     through X86-FP-CMP: :widths, each operand's float width (64, 32) or nil for an integer or
     immediate one, :rwidth the result's"
    (let ((key (cons isa.x86::*x86-form-list* (isa.x86:x86-host-features))))
      (unless (equal (car *x86-scalar-gpr-tiles*) key)
        (setq *x86-scalar-gpr-tiles*
              (cons key
                    (loop for tl in (x86-scalar-float-tiles)
                          for params = (getf tl :params)
                          for widths = (mapcar (lambda (k) (case k (:f64 64) (:f32 32) (t nil))) (getf tl :okinds))
                          for body = (x86-gpr-float-body (getf tl :body) params widths)
                          ;; a sum, difference, product or quotient of doubles or singles, root, fused
                          ;; multiply-add, or conversion between formats: x86's exact reset-MXCSR value
                          ;; from src/isa/x86/fp.lisp, NaNs included
                          for exact = (cond ((and (consp body) (member (car body) '(fadd fsub fmul fdiv)) (= (length body) 5)
                                                  (eq (second body) :f64) (keywordp (third body))
                                                  (equal (cdddr body) params) (equal widths '(64 64)))
                                             (simp (isa.x86:x86-fp-exact-form (first body) (third body) (fourth body) (fifth body))))
                                            ((and (consp body) (member (car body) '(fadd fsub fmul fdiv)) (= (length body) 5)
                                                  (eq (second body) :f32) (keywordp (third body))
                                                  (equal (cdddr body) (x86-singles params)) (equal widths '(32 32)))
                                             (simp (isa.x86:x86-fp-exact-form (first body) (third body) (fourth body) (fifth body) :f32)))
                                            ;; a root, and a fused multiply-add of its three doubles as they are (a
                                            ;; form that negates one first is left :finite)
                                            ((and (consp body) (eq (car body) 'fsqrt) (= (length body) 4)
                                                  (eq (second body) :f64) (keywordp (third body))
                                                  (equal (cdddr body) params) (equal widths '(64)))
                                             (simp (isa.x86:x86-fp-sqrt-exact-form (third body) (fourth body))))
                                            ((and (consp body) (eq (car body) 'fsqrt) (= (length body) 4)
                                                  (eq (second body) :f32) (keywordp (third body))
                                                  (equal (cdddr body) (x86-singles params)) (equal widths '(32)))
                                             (simp (isa.x86:x86-fp-sqrt-exact-form (third body) (fourth body) :f32)))
                                            ((and (consp body) (eq (car body) 'ffma) (= (length body) 6)
                                                  (member (second body) '(:f64 :f32)) (keywordp (third body))
                                                  (let ((w (if (eq (second body) :f64) 64 32)))
                                                    (and (equal widths (list w w w))
                                                         (every (lambda (x)
                                                                  (or (member x params)
                                                                      (and (= w 32) (consp x) (eq (car x) 'wrap)
                                                                           (= (length x) 3) (eql (second x) 32)
                                                                           (member (third x) params))))
                                                                (cdddr body))
                                                         (= (length (remove-duplicates
                                                                     (mapcar (lambda (x) (if (consp x) (third x) x))
                                                                             (cdddr body))))
                                                            3))))
                                             (destructuring-bind (mode a b c) (cddr body)
                                               (simp (isa.x86:x86-fp-fma-exact-form mode a b c (second body)))))
                                            ((and (consp body) (eq (car body) 'fcvt) (= (length body) 5)
                                                  (member (list (second body) (third body)) '((:f32 :f64) (:f64 :f32))
                                                          :test #'equal)
                                                  (keywordp (fourth body)) (= (length params) 1))
                                             (simp (isa.x86:x86-fp-cvt-exact-form (second body) (third body) (fourth body) (fifth body)))))
                          collect (list* :op (list :xmm (getf tl :op)) :rkind :i64 :params params
                                         :okinds (mapcar (lambda (k) (if (and (consp k) (eq (car k) :imm)) k :i64))
                                                         (getf tl :okinds))
                                         :body (or exact body)
                                         :widths widths :rwidth (if (eq (getf tl :rkind) :f32) 32 64)
                                         (if (or exact (getf tl :exact)) '(:exact t) (list :finite (getf tl :finite))))))))
      (cdr *x86-scalar-gpr-tiles*)))

  (defun x86-cmp-gpr-tiles ()
    "kept for callers (x86.lisp); scalar comparisons now derive directly in X86-SCALAR-GPR-TILES"
    nil)

  (defun x86-expr-range (x)
    "-> (values lo hi) of X using CONST-RANGE with recursive n-ary *, negative-arg logxor/logior,
     and signed ash; nil when unbounded"
    (multiple-value-bind (lo hi) (const-range x)
      (when (and lo hi) (return-from x86-expr-range (values lo hi))))
    (when (consp x)
      (case (car x)
        (sext (when (and (= (length x) 3) (integerp (second x)) (> (second x) 0))
                (values (- (ash 1 (1- (second x)))) (1- (ash 1 (1- (second x)))))))
        (+ (let ((lo 0) (hi 0))
             (dolist (a (cdr x) (values lo hi))
               (multiple-value-bind (l h) (x86-expr-range a)
                 (unless l (return-from x86-expr-range (values nil nil)))
                 (incf lo l) (incf hi h)))))
        (- (cond ((= (length x) 2)
                  (multiple-value-bind (l h) (x86-expr-range (second x))
                    (and l (values (- h) (- l)))))
                 ((>= (length x) 3)
                  (multiple-value-bind (lo hi) (x86-expr-range (second x))
                    (and lo (dolist (a (cddr x) (values lo hi))
                              (multiple-value-bind (l h) (x86-expr-range a)
                                (unless l (return-from x86-expr-range (values nil nil)))
                                (decf lo h) (decf hi l))))))))
        (* (when (>= (length x) 3)
             (multiple-value-bind (lo hi) (x86-expr-range (second x))
               (and lo (dolist (a (cddr x) (values lo hi))
                         (multiple-value-bind (l h) (x86-expr-range a)
                           (unless l (return-from x86-expr-range (values nil nil)))
                           (let ((ps (list (* lo l) (* lo h) (* hi l) (* hi h))))
                             (setq lo (reduce #'min ps) hi (reduce #'max ps)))))))))
        (ash (when (and (= (length x) 3) (integerp (third x)) (<= -128 (third x) 128))
               (multiple-value-bind (l h) (x86-expr-range (second x))
                 (when l (values (ash l (third x)) (ash h (third x)))))))
        ((logxor logior logand)
         (let ((k 0))
           (dolist (a (cdr x) (values (- (ash 1 k)) (1- (ash 1 k))))
             (multiple-value-bind (l h) (x86-expr-range a)
               (unless l (return-from x86-expr-range (values nil nil)))
               (setq k (max k (integer-length (if (< l 0) (- -1 l) l)) (integer-length (if (< h 0) (- -1 h) h))))))))
        ((if) (when (= (length x) 4)
                (multiple-value-bind (l1 h1) (x86-expr-range (third x))
                  (multiple-value-bind (l2 h2) (x86-expr-range (fourth x))
                    (when (and l1 l2) (values (min l1 l2) (max h1 h2))))))))))

  (defun x86-signed64-range-p (x)
    "T when X's range fits within signed 64-bit two's complement [-2^63, 2^63 - 1]"
    (multiple-value-bind (lo hi) (x86-expr-range x)
      (and lo hi (>= lo (- (ash 1 63))) (< hi (ash 1 63)))))

  (defun x86-scalar-alternatives (expr kind)
    "the x86 host's scalar alternatives: the host-neutral core's (VOCABULARY-ALTERNATIVES, tile.lisp and
     fexact.lisp), a sign-bit count as a leading-zero count (bytefn.lisp's CLS-ALTERNATIVES: x86 has
     LZCNT, no CLS), and signed 64-bit scalar clamps/shifts/comparisons/multi-arg ops on :i64"
    (let ((out (append (vocabulary-alternatives expr kind) (and (eq kind :i64) (cls-alternatives expr)))))
      (when (and (eq kind :i64) (consp expr))
        (cond
          ;; (saturate lo hi x) and (wrap w (saturate lo hi x)) -> signed comparisons + conditional move
          ((and (eq (car expr) 'saturate) (= (length expr) 4)
                (integerp (second expr)) (integerp (third expr)))
           (let ((lo (second expr)) (hi (third expr)) (x (fourth expr)))
             (push `(if (< ,x ,lo) ,lo (if (> ,x ,hi) ,hi ,x)) out)))
          ((and (eq (car expr) 'wrap) (= (length expr) 3) (integerp (second expr)) (<= 1 (second expr) 64)
                (consp (third expr)) (eq (car (third expr)) 'saturate) (= (length (third expr)) 4)
                (integerp (second (third expr))) (integerp (third (third expr))))
           (let* ((w (second expr)) (s (third expr)) (lo (second s)) (hi (third s)) (x (fourth s)))
             (push `(wrap ,w (if (< ,x ,lo) ,(ldb (byte w 0) lo) (if (> ,x ,hi) ,(ldb (byte w 0) hi) ,x))) out)))
          ;; multi-argument arithmetic/logic inside (wrap 64 ...) -> nested binary (wrap 64 ...) ops
          ((and (eq (car expr) 'wrap) (eql (second expr) 64) (= (length expr) 3)
                (consp (third expr)) (member (car (third expr)) '(+ - * logand logior logxor))
                (cdddr (third expr)))
           (let* ((inner (third expr)) (op (car inner)) (args (cdr inner)))
             (push `(wrap 64 (,op (wrap 64 (,op ,(first args) ,(second args))) ,@(cddr args))) out)
             (when (member op '(+ * logand logior logxor))
               (push `(wrap 64 (,op ,(first args) (wrap 64 (,op ,@(cdr args))))) out))))
          ;; (wrap 64 (ash a (- k))) where A fits in signed 64 bits -> 64-bit SAR
          ((and (eq (car expr) 'wrap) (eql (second expr) 64) (= (length expr) 3)
                (consp (third expr)) (eq (car (third expr)) 'ash) (= (length (third expr)) 3)
                (let ((a (second (third expr))) (c (third (third expr))))
                  (when (and (null (uwidth a))
                             (not (and (consp a) (eq (car a) 'sext) (eql (second a) 64)))
                             (or (and (integerp c) (< -64 c 0))
                                 (and (consp c) (eq (car c) '-) (= (length c) 2)
                                      (integerp (second c)) (< 0 (second c) 64)))
                             (x86-signed64-range-p a))
                    (push `(wrap 64 (ash (sext 64 (wrap 64 ,a)) ,c)) out)))))
          ;; signed 64-bit comparison of bounded signed operands -> CMP (sext 64 (wrap 64 ...))
          ((and (member (car expr) '(< <= > >=)) (= (length expr) 3)
                (x86-signed64-range-p (second expr)) (x86-signed64-range-p (third expr)))
           (flet ((s64 (v)
                    (cond ((and (consp v) (eq (car v) 'sext) (eql (second v) 64)) v)
                          ((and (integerp v) (<= (- (ash 1 31)) v (1- (ash 1 31)))) v)
                          (t `(sext 64 (wrap 64 ,v))))))
             (let ((a (s64 (second expr))) (b (s64 (third expr))))
               (unless (and (eq a (second expr)) (eq b (third expr)))
                 (push `(,(car expr) ,a ,b) out)))))
          ;; signed 64-bit equality/inequality of bounded operands -> CMP (wrap 64 ...)
          ((and (member (car expr) '(= /=)) (= (length expr) 3)
                (or (null (uwidth (second expr))) (null (uwidth (third expr))))
                (x86-signed64-range-p (second expr)) (x86-signed64-range-p (third expr)))
           (let ((a (if (uwidth (second expr)) (second expr) (simp `(wrap 64 ,(second expr)))))
                 (b (if (uwidth (third expr)) (third expr) (simp `(wrap 64 ,(third expr))))))
             (unless (and (eq a (second expr)) (eq b (third expr)))
               (push `(,(car expr) ,a ,b) out))))
          ;; signed (if cond t f) without (uwidth expr) -> (wrap 64 (if cond ...)) for CMOVcc
          ((and (eq (car expr) 'if) (= (length expr) 4) (null (uwidth expr))
                (x86-signed64-range-p (third expr)) (x86-signed64-range-p (fourth expr)))
           (push `(wrap 64 (if ,(second expr) ,(simp `(wrap 64 ,(third expr))) ,(simp `(wrap 64 ,(fourth expr)))))
                 out))
          ;; (b2i (not c)) -> (if c 0 1) and (logxor (b2i c) 1)
          ((and (eq (car expr) 'b2i) (= (length expr) 2) (consp (second expr))
                (eq (car (second expr)) 'not) (= (length (second expr)) 2))
           (push `(if ,(second (second expr)) 0 1) out)
           (push `(logxor (b2i ,(second (second expr))) 1) out))
          ;; (bit-at x k) on signed/unbounded x -> bit test on (wrap 64 x)
          ((and (eq (car expr) 'bit-at) (= (length expr) 3) (integerp (third expr)) (<= 0 (third expr) 63)
                (null (uwidth (second expr))))
           (push `(bit-at (wrap 64 ,(second expr)) ,(third expr)) out))))
      (remove-duplicates (remove expr out :test #'equal) :test #'equal)))

  (defvar *x86-vec-tiles* nil "(x86 tiles . their lane tiles)")

  (defun x86-vec-tiles ()
    "the lane views of the :v128 tiles (X86-TILES): one tile per lane body,
     the same form, its result and operands lanes of that width"
    (let ((tiles (x86-tiles)))
      (unless (eq (car *x86-vec-tiles*) tiles)
        (setq *x86-vec-tiles*
              (cons tiles
                    (append
                     (loop for tl in tiles
                           append (loop for (w params body okinds) in (getf tl :lanes)
                                        for exact = (x86-exact-lane-body body params)
                                        collect (list :op (getf tl :op) :rkind (lane-kind w)
                                                      :params params :okinds okinds :body body
                                                      :finite (getf tl :finite))
                                        ;; beside it, a sum's, a difference's, a product's or a quotient's exact
                                        ;; lane (x86's NaN rule), no :finite; a plan of either is proved by the
                                        ;; :v128 tile's body, exact (X86-FLOAT-TILES)
                                        when exact
                                          collect (list :op (getf tl :op) :rkind (lane-kind w)
                                                        :params params :okinds okinds :body exact :exact t)))))))
      (cdr *x86-vec-tiles*)))

  (defun x86-vec-width-tiles (w)
    "the lane tiles of width W"
    (remove-if-not (lambda (tl) (eq (getf tl :rkind) (lane-kind w))) (x86-vec-tiles)))

  ;; ---- the cover's hooks --------------------------------------------------------------

  (defun x86-vec-leaf-cost (expr kind)
    "a lane known at translation is a constant vector loaded from memory
     (MOVDQA xmm, m128); a lane variable and an immediate are free"
    (if (and (lane-kind-width kind) (static-p expr))
        (or (isa.x86::x86-form-cost-units 'isa.x86::movdqa.xmm.xmm/m128) 1)
        0))

  ;; ---- other spellings of a lane body ----------------------------------------------------

  (defun x86-lane-alternatives (expr kind)
    "the other spellings of EXPR as a lane of KIND: the core vocabulary's lane identities (tile.lisp,
     LANE-ALTERNATIVES; the float lanes' NaN rules read from the exact lane tiles, fexact.lisp), with x86's
     comparison masks (X86-LANE-CMP-ALTERNATIVES) where the float rules are, deduplicated under lane width W"
    (let ((w (lane-kind-width kind)))
      (when (and w (consp expr))
        (let* ((outer *uwidth-leaf*)
               (*uwidth-leaf* (if *lane-leaves* (simp-lane-leaf w *lane-leaves* outer) outer))
               (core (mapcar (lambda (r)
                               (if *lane-leaves* (x86-strip-lane-wrap (x86-lane-canonicalize r w) w) r))
                             ;; with a sign-bit count as a leading-zero count (bytefn.lisp: VPLZCNTD, no CLS)
                             (append (lane-alternatives expr w nil) (cls-alternatives expr w))))
               (host (x86-lane-cmp-alternatives expr w)))
          (remove-duplicates (remove expr (append host core) :test #'equal) :test #'equal)))))

  ;; Compatibility wrappers for callers/tests naming the pre-lift helpers
  (defvar *x86-lane-memo* nil "compat memo binding for x86-form-bytes")
  (defun x86-finite-p (x) (finite-double-p x))
  (defun x86-finite-bind (outer) (vec-finite-bind outer))
  (defun x86-lane-field (e at w vecs imms)
    (let ((*lane-field-memo* (or *lane-field-memo* *x86-lane-memo*)))
      (lane-field e at w vecs imms)))
  (defun x86-lane-normal (x) (lane-normal x))
  (defun x86-lift-scalars (parts &optional (share t)) (lift-scalars parts share))

  ;; ---- a byte gather (the :lane-cover too) ---------------------------------------------
  ;; A 128-bit value each of whose bytes is a byte of one or two other values or 0 is a permute
  ;; (permute.lisp, for every host): the gather forms are found in the tiles by their semantics
  ;; (PSHUFB, VPERMB), their controls byte by byte from those semantics, the cheapest by the cost
  ;; model. The splat tiles below read a form's result bytes on symbols (X86-FORM-BYTES).

  (defun x86-form-bytes (f binds &optional only)
    "the 16 result bytes of form F with the operands of BINDS ((name . value) ...)
     put in, each read by X86-LANE-FIELD (with ONLY, that byte alone, the
     others nil); nil when they cannot be read"
    (let* ((ops (isa.x86:x86f-operands f))
           (dest (find-if (lambda (o) (member (fifth o) '(:w :rw))) ops))
           (vecs (remove-if (lambda (v) (assoc v binds)) (mapcar #'first (remove-if-not #'x86-vec-operand-p ops)))))
      (catch 'not-lanes
        (let* ((*x86-lane-memo* (make-hash-table :test 'eq))
               (start (mapcar (lambda (o) (cons (first o) (or (cdr (assoc (first o) binds)) (first o)))) ops))
               (env (x86-dag-run (isa.x86:x86f-body f) start))
               (e (cdr (assoc (first dest) env))))
          (loop for k below 16 collect (and (or (null only) (= k only)) (simp (x86-lane-field e (* 8 k) 8 vecs nil))))))))


  ;; ---- a splat of a value the registers give (the :lane-cover too) ------------------
  ;; (vsplat w X), X not known at translation, is X in a register's low lane
  ;; through a tile that copies its operand's lane 0 into every lane of width
  ;; w (VPBROADCASTB ..., as their SDM bodies say)

  (defvar *x86-splat-tiles* nil "(tiles . ((tile width) ...))")

  (defun x86-splat-tiles ()
    "((tile w) ...): the :v128 tiles of one :v128 operand each of whose
     w-bit lanes is that operand's lane 0"
    (let ((tiles (x86-tiles)))
      (unless (eq (car *x86-splat-tiles*) tiles)
        (setq *x86-splat-tiles*
              (cons tiles
                    (loop for tl in tiles
                          for f = (and (symbolp (getf tl :op)) (eq (getf tl :rkind) :v128)
                                       (equal (getf tl :okinds) '(:v128)) (null (getf tl :lanes))
                                       (isa.x86:find-x86-form (getf tl :op)))
                          for bytes = (and f (x86-form-bytes f nil))
                          for src = (first (getf tl :params))
                          for w = (and bytes
                                       (loop for w in *lane-widths*
                                             when (loop for k below 16 for b in bytes
                                                        always (equal b `(bit-field ,src ,(* 8 (mod k (floor w 8))) 8)))
                                               return w))
                          when w collect (list tl w)))))
      (cdr *x86-splat-tiles*)))

  (defun x86-vec-splat-cover (expr kind leaves memo)
    "-> cost and plan of EXPR, (vsplat w X) with X not known at translation,
     as a splat tile of width w on X held in a register's low lane"
    (when (and (eq kind :v128) (consp expr) (eq (car expr) 'vsplat) (integerp (second expr))
               (not (static-p (third expr))))
      (let ((w (second expr)) (best nil) (best-plan nil))
        (multiple-value-bind (xc xplan) (cover (simp `(wrap ,w ,(third expr))) :v128 leaves memo)
          (when xc
            (dolist (st (x86-splat-tiles) (values best best-plan))
              (when (= (second st) w)
                (let* ((cand (list :op (getf (first st) :op) :v128 '(:v128) xplan))
                       (c (if *plan-cost*
                              (funcall *plan-cost* cand :v128)
                              (+ xc (funcall *tile-cost* (getf (first st) :op) :v128)))))
                  (when (or (null best) (< c best))
                    (setq best c best-plan cand))))))))))

  (defun x86-vec-widened-cover (w params body arg-plans)
    "-> cost and plan of BODY, a W-bit lane (W in 8, 16, 32) over PARAMS (their
     operands' plans ARG-PLANS), computed in 2*W-bit lanes: each half (or even/odd)
     zero-extended, covered at 2*W bits, and packed back; the cost counts a
     repeated subplan once (WRITES-SHARED-COST)"
    (let* ((w2 (* 2 w))
           (wb (floor w 8))
           (half-lanes (floor 8 wb))
           (tiles (x86-vec-width-tiles w2))
           (outer-uwidth *uwidth-leaf*)
           (lane-uwidth (lambda (x) (if (member x params) w (and outer-uwidth (funcall outer-uwidth x)))))
           (lane (let ((*tile-source* (lambda () tiles))
                       (*leaf-p* #'vec-leaf-p) (*leaf-cost* #'x86-vec-leaf-cost)
                       (*alternatives* #'x86-lane-alternatives) (*lane-cover* nil) (*static-p* nil)
                       (*lane-leaves* params) (*constant-lanes* nil)
                       (*bind-target* (vec-finite-bind *bind-target*))
                       (*uwidth-leaf* lane-uwidth) (*range-leaf* lane-uwidth))
                   (multiple-value-list (cover body (lane-kind w2) params (make-hash-table :test 'equal)))))
           ;; the cheapest of the tiles whose lane body is the or of its two operands (POR, VPOR, ORPD ...: since
           ;; #906 their bodies are one spelling, so the first in the table is not the cheapest)
           (por (let ((best nil) (best-c nil))
                  (dolist (tl (x86-vec-width-tiles 64) best)
                    (when (equal (getf tl :body) (list 'logior (first (getf tl :params)) (second (getf tl :params))))
                      (let ((c (funcall *tile-cost* (getf tl :op) :v128)))
                        (when (or (null best-c) (< c best-c)) (setq best tl best-c c))))))))
      (when (and (first lane) por)
        (flet ((price (plan)
                 ;; its subplans priced once each, as a variant's are (tile.lisp's WALK-SHARED)
                 (writes-shared-cost (list (cons '(:v128) plan)) (lambda (target) (declare (ignore target)) :v128))))
          (let* ((eo (x86-vec-even-odd-plan w params body (second lane) arg-plans))
                 (ec (and eo (price eo))))
            (when (and eo (< w 32))
              (return-from x86-vec-widened-cover (values ec eo)))
            (flet ((half (k) (let ((m (make-list 16)))
                               (dotimes (j half-lanes)
                                 (dotimes (b wb)
                                   (setf (nth (+ (* 2 wb j) b) m) (+ (* 8 k) (* wb j) b))))
                               m))
                   (pack-map (base) (let ((m (make-list 16)))
                                      (dotimes (j half-lanes)
                                        (dotimes (b wb)
                                          (setf (nth (+ base (* wb j) b) m) (+ (* 2 wb j) b))))
                                      m))
                   (gplan (p m) (perm-plan (x86-tiles) p m)))
              (let* ((halves (loop for k below 2
                                   collect (let ((args (mapcar (lambda (ap) (cons (car ap) (gplan (cdr ap) (half k))))
                                                               arg-plans))
                                                 (*v128-plan-memo* (make-hash-table :test 'eq)))
                                             (and (every #'cdr args)
                                                  (lane-plan-v128 (second lane) (lane-kind w2) w2 args)))))
                     (lo (and (first halves) (gplan (first halves) (pack-map 0))))
                     (hi (and (second halves) (gplan (second halves) (pack-map 8))))
                     (plan (and lo hi (list :op (getf por :op) :v128 '(:v128 :v128) lo hi)))
                     (c (and plan (price plan))))
                (cond ((and ec (or (null c) (< ec c)))
                       (values ec eo))
                      (plan (values c plan))
                      (t (values nil nil))))))))))

  (defun x86-whole-plan (expr holes)
    "the plan of EXPR, a :v128 value over the plans HOLES ((register . plan) ...) stand for (each register a
     128-bit leaf of EXPR), covered whole, each register's leaf the plan it stands for; nil when EXPR has none"
    (let* ((outer *uwidth-leaf*)
           (*uwidth-leaf* (lambda (x) (if (assoc x holes :test #'equal) 128 (and outer (funcall outer x))))))
      (multiple-value-bind (c plan) (cover expr :v128 (mapcar #'car holes) (make-hash-table :test 'equal))
        (when c
          (let ((memo (make-hash-table :test 'eq)))
            (labels ((put (p)
                       (cond ((atom p) p)
                             ((and (eq (car p) :leaf) (assoc (second p) holes :test #'equal))
                              (cdr (assoc (second p) holes :test #'equal)))
                             ((eq (car p) :leaf) p)
                             (t (or (gethash p memo)
                                    (setf (gethash p memo)
                                          (if (eq (car p) :static)
                                              (list :static (second p) (put (third p)) (put (fourth p)))
                                              (list* (first p) (second p) (third p) (fourth p)
                                                     (mapcar #'put (cddddr p))))))))))
              (put plan)))))))

  (defun x86-vec-even-odd-plan (w params body lane arg-plans)
    "the plan of BODY, a W-bit lane of at most W bits over PARAMS, as LANE (its plan at 2*W bits) on the even
     lanes and on the odd ones: an operand's even lanes are its 2W-bit lanes' low halves (high ones cleared),
     its odd lanes their high halves shifted down; odd results shifted up and or'ed with even ones. Nil when
     BODY may be wider than W bits, its width is not written out in its form, or a part has no cover"
    (let* ((w2 (* 2 w))
           (mask (1- (ash 1 w)))
           (u (let* ((outer *uwidth-leaf*)
                     (*uwidth-leaf* (lambda (x) (if (member x params) w (and outer (funcall outer x))))))
                (uwidth body))))
      (when (and u (<= u w) (labels ((written (e)
                                        (cond ((integerp e) (and (<= 0 e) (integer-length e)))
                                              ((atom e) nil)
                                              ((eq (car e) 'wrap) (and (integerp (second e)) (second e)))
                                              ((eq (car e) 'bit-field) (and (integerp (fourth e)) (fourth e)))
                                              ((eq (car e) 'bit-at) 1)
                                              ((eq (car e) 'logand)
                                               (let ((ws (remove nil (mapcar #'written (cdr e))))) (and ws (reduce #'min ws))))
                                              ((member (car e) '(logior logxor))
                                               (let ((ws (mapcar #'written (cdr e)))) (and (every #'identity ws) (reduce #'max ws))))
                                              ((and (eq (car e) 'ash) (integerp (third e)))
                                               (let ((ww (written (second e)))) (and ww (max 0 (+ ww (third e))))))
                                              ((eq (car e) 'if)
                                               (let ((a (written (third e))) (b (written (fourth e)))) (and a b (max a b))))
                                              (t nil))))
                               (let ((wb (written body))) (and wb (<= wb w)))))
        (let* ((x '(:reg %wide-x)) (y '(:reg %wide-y))
               (halves
                 (loop for spell in (list `(vmap ,w2 (lambda (q) (logand q ,mask)) ,x)
                                          `(vmap ,w2 (lambda (q) (ash q ,(- w))) ,x))
                       collect (let ((args (mapcar (lambda (ap) (cons (car ap) (x86-whole-plan spell (list (cons x (cdr ap))))))
                                                   arg-plans))
                                     (*v128-plan-memo* (make-hash-table :test 'eq)))
                                 (and (every #'cdr args) (lane-plan-v128 lane (lane-kind w2) w2 args))))))
          (when (every #'identity halves)
            (x86-whole-plan `(logior ,x (vmap ,w2 (lambda (q) (wrap ,w2 (ash q ,w))) ,y))
                            (list (cons x (first halves)) (cons y (second halves)))))))))

  ;; ---- semantic discovery for bit-gather and bit-expand tiles ------------------------------
  ;; Replaces hardcoded x86 mnemonic lookups (VPSLLW/PSLLW, VPMOVB2M, VPMOVMSKB/PMOVMSKB,
  ;; KMOVW, VPMOVM2B) by recognizing each tile class directly from its derived semantics in
  ;; the active tile set (*TILE-SOURCE*). The forms with affine holes over GF(2)
  ;; (GF2P8AFFINEQB) are gf2.lisp's (GF2-HOLE-FORMS), for any host.

  (defvar *x86-vec-special-cache* nil "(tiles . plist) of semantically discovered special vector tiles")

  (defun x86-nondestructive-tile-p (tl)
    "T when tile TL's underlying x86 form writes a non-tied (:w) destination (VEX/EVEX preferred over legacy SSE)"
    (let* ((f (and (symbolp (getf tl :op)) (isa.x86:find-x86-form (getf tl :op))))
           (ops (and f (isa.x86:x86f-operands f))))
      (and ops (eq (fifth (first ops)) :w))))

  (defun x86-pick-special (cands)
    "Pick the best matching tile from CANDS: prefer non-destructive (VEX/EVEX) over destructive (SSE), then cheapest"
    (let ((best nil))
      (dolist (tl cands best)
        (when (or (null best)
                  (and (x86-nondestructive-tile-p tl) (not (x86-nondestructive-tile-p best)))
                  (and (eq (x86-nondestructive-tile-p tl) (x86-nondestructive-tile-p best))
                       (< (or (isa.x86::x86-form-cost-units (getf tl :op)) 1000000)
                          (or (isa.x86::x86-form-cost-units (getf best :op)) 1000000))))
          (setq best tl)))))

  (defun x86-bitgather-tile-p (tl)
    "T when tile TL (:v128 -> :k64 or :i64) gathers bit 7 of all 16 bytes into bits 0..15"
    (and (symbolp (getf tl :op))
         (equal (getf tl :okinds) '(:v128))
         (= (length (getf tl :params)) 1)
         (not (getf tl :finite))
         (let* ((p (first (getf tl :params)))
                (body (getf tl :body))
                (non-msb (logxor (1- (ash 1 128)) (loop for k below 16 sum (ash 1 (+ 7 (* 8 k)))))))
           (and (mentions-p body '(bit-at bit-field ash))
                (let ((fn (eval `(function (lambda (,p) ,body)))))
                  (and (eql (funcall fn 0) 0)
                       (eql (funcall fn non-msb) 0)
                       (loop for k below 16
                             always (eql (funcall fn (ash 1 (+ 7 (* 8 k)))) (ash 1 k)))))))))

  (defun x86-word-shl-imm-tile-p (tl)
    "T when tile TL (:v128 x (:imm 8 :zext) -> :v128) shifts each 16-bit lane left by imm"
    (and (symbolp (getf tl :op))
         (eq (getf tl :rkind) :v128)
         (equal (getf tl :okinds) '(:v128 (:imm 8 :zext)))
         (let ((l16 (assoc 16 (getf tl :lanes))))
           (and l16 (= (length (second l16)) 2)
                (let* ((ps (second l16))
                       (body (third l16))
                       (fn (eval `(function (lambda ,ps ,body)))))
                  (and (eql (funcall fn #x00FF 1) #x01FE)
                       (eql (funcall fn #x00FF 7) #x7F80)
                       (eql (funcall fn #xFFFF 8) #xFF00)
                       (eql (funcall fn #xFFFF 16) 0)))))))

  (defun x86-bitexpand-tile-p (tl)
    "T when tile TL (:k64 -> :v128) expands bits 0..15 into 16 bytes of 0xFF or 0"
    (and (symbolp (getf tl :op))
         (eq (getf tl :rkind) :v128)
         (equal (getf tl :okinds) '(:k64))
         (= (length (getf tl :params)) 1)
         (let* ((p (first (getf tl :params)))
                (fn (eval `(function (lambda (,p) ,(getf tl :body))))))
           (and (eql (funcall fn 0) 0)
                (eql (funcall fn #xFFFF) (1- (ash 1 128)))
                (loop for k below 16
                      always (eql (funcall fn (ash 1 k)) (ash #xFF (* 8 k))))))))

  (defun x86-vec-special-tiles ()
    "Discover word-shift, byte-bitgather (:k64/:i64), mask-to-GPR and byte-bitexpand tiles
     semantically from the active tile source (*TILE-SOURCE*), cached per tile list"
    (let ((tiles (funcall *tile-source*)))
      (unless (eq (car *x86-vec-special-cache*) tiles)
        (let ((shl16 nil) (b2m nil) (mskb nil) (k2r nil) (m2b nil))
          (dolist (tl tiles)
            (let ((rk (getf tl :rkind)) (ok (getf tl :okinds)))
              (cond ((and (eq rk :v128) (equal ok '(:v128 (:imm 8 :zext))) (x86-word-shl-imm-tile-p tl))
                     (push tl shl16))
                    ((and (eq rk :k64) (equal ok '(:v128)) (x86-bitgather-tile-p tl))
                     (push tl b2m))
                    ((and (eq rk :i64) (equal ok '(:v128)) (x86-bitgather-tile-p tl))
                     (push tl mskb))
                    ((and (symbolp (getf tl :op)) (eq rk :i64) (equal ok '(:k64)) (= (length (getf tl :params)) 1)
                          (let ((p (first (getf tl :params))) (b (getf tl :body)))
                            (or (eq b p) (equal b `(wrap 16 ,p)))))
                     (push tl k2r))
                    ((and (eq rk :v128) (equal ok '(:k64)) (x86-bitexpand-tile-p tl))
                     (push tl m2b)))))
          (setq *x86-vec-special-cache*
                (cons tiles (list :shl16 (x86-pick-special shl16)
                                  :b2m (x86-pick-special b2m)
                                  :mskb (x86-pick-special mskb)
                                  :k2r (x86-pick-special k2r)
                                  :m2b (x86-pick-special m2b))))))
      (cdr *x86-vec-special-cache*)))

  (defun x86-bitgather-byte-src (x pos)
    "if X reads LE byte POS (0..15) of a 128-bit value SRC, -> SRC"
    (let ((u (if (and (consp x) (eq (car x) 'wrap) (eql (second x) 8)) (third x) x)))
      (cond ((and (consp x) (eq (car x) 'lane-le) (eql (second x) 8) (eql (fourth x) pos))
             (third x))
            ((and (consp u) (eq (car u) 'ash) (eql (third u) (- (* 8 pos))))
             (second u))
            ((and (= pos 0) (not (and (consp u) (eq (car u) 'ash))))
             u)
            (t nil))))

  (defun x86-bitgather-term (tm)
    "if TM extracts bit B (0..7) of byte J (0..15) of SRC placed at bit J, -> (values J SRC B)"
    (let ((pos 0) (val tm))
      (when (and (consp tm) (eq (car tm) 'ash) (= (length tm) 3) (integerp (third tm)) (<= 0 (third tm) 15))
        (setq pos (third tm) val (second tm)))
      (flet ((lane-bit (x)
               (cond ((and (consp x) (eq (car x) 'bit-at) (= (length x) 3) (integerp (third x)))
                      (values (second x) (third x)))
                     ((and (consp x) (eq (car x) 'bit-field) (= (length x) 4)
                           (integerp (third x)) (eql (fourth x) 1))
                      (values (second x) (third x)))
                     (t (values nil nil)))))
        (multiple-value-bind (inner b) (lane-bit val)
          (let ((s (and inner (<= 0 b 7) (x86-bitgather-byte-src inner pos))))
            (cond (s (values pos s b))
                  ((and inner (>= b (* 8 pos)) (< b (+ (* 8 pos) 8)))
                   (values pos inner (- b (* 8 pos))))
                  (t (values nil nil nil))))))))

  (defun x86-vec-bitgather-cover (expr kind leaves memo)
    "-> cost and plan of EXPR gathering the same bit (0..7) of all 16 LE bytes
     of one 128-bit value into bits 0..15 of KIND (:k64 or :i64); nil otherwise"
    (when (and (member kind '(:k64 :i64)) (consp expr) (member (car expr) '(logior wrap)))
      (let ((inner (if (and (eq (car expr) 'wrap) (integerp (second expr)) (>= (second expr) 16))
                       (third expr)
                       expr)))
        (when (and (consp inner) (eq (car inner) 'logior))
          (let ((terms (flatten-args 'logior (cdr inner))))
            (when (= (length terms) 16)
              (let ((src nil) (bit nil) (seen 0) (ok t))
                (dolist (tm terms)
                  (multiple-value-bind (pos s b) (x86-bitgather-term tm)
                    (unless (and pos (not (logbitp pos seen)) (or (null src) (equal s src)) (or (null bit) (= b bit)))
                      (setq ok nil)
                      (return))
                    (setq src s bit b seen (logior seen (ash 1 pos)))))
                (when (and ok (= seen #xFFFF))
                  (let ((sp (x86-vec-special-tiles)))
                    (multiple-value-bind (sc splan) (cover src :v128 leaves memo)
                      (when sc
                        (let ((vcost sc) (vplan splan))
                          (when (< bit 7)
                            (let ((sh (getf sp :shl16)))
                              (unless sh (return-from x86-vec-bitgather-cover (values nil nil)))
                              (incf vcost (funcall *tile-cost* (getf sh :op) :v128))
                              (setq vplan (list :op (getf sh :op) :v128 '(:v128 (:imm 8 :zext))
                                                vplan (list :leaf (- 7 bit))))))
                          (cond ((eq kind :k64)
                                 (let ((bm (getf sp :b2m)))
                                   (when bm
                                     (values (+ vcost (funcall *tile-cost* (getf bm :op) :k64))
                                             (list :op (getf bm :op) :k64 '(:v128) vplan)))))
                                (t
                                 (let ((best nil) (best-plan nil)
                                       (msk (getf sp :mskb))
                                       (bm (getf sp :b2m))
                                       (km (getf sp :k2r)))
                                   (when msk
                                     (let ((c (+ vcost (funcall *tile-cost* (getf msk :op) :i64))))
                                       (setq best c best-plan (list :op (getf msk :op) :i64 '(:v128) vplan))))
                                   (when (and bm km)
                                     (let ((c (+ vcost (funcall *tile-cost* (getf bm :op) :k64)
                                                 (funcall *tile-cost* (getf km :op) :i64))))
                                       (when (or (null best) (< c best))
                                         (setq best c best-plan (list :op (getf km :op) :i64 '(:k64)
                                                                      (list :op (getf bm :op) :k64 '(:v128) vplan))))))
                                   (values best best-plan))))))))))))))))

  (defun x86-vec-bitexpand-cover (parts leaves memo)
    "-> cost and plan covering an 8-bit lane map whose byte k (0..15) is bit k of
     a 16-bit mask as 0xFF or 0 via a semantically discovered :k64 -> :v128 expand tile"
    (destructuring-bind (w params body args) parts
      (let ((m2b (and (= w 8) (getf (x86-vec-special-tiles) :m2b))))
        (when m2b
          (let ((b (lane-normal body)))
            (when (and (consp b) (eq (car b) 'if) (= (length b) 4) (eql (third b) 255) (eql (fourth b) 0))
              (let ((test (second b)) (idx nil) (mask nil))
                (cond ((and (consp test) (eq (car test) 'logbitp) (= (length test) 3))
                       (setq idx (second test) mask (third test)))
                      ((and (consp test) (eq (car test) '=) (= (length test) 3) (eql (third test) 1)
                            (consp (second test)) (eq (car (second test)) 'bit-at))
                       (setq idx (third (second test)) mask (second (second test)))))
                (when (and idx mask (not (mentions-p mask params))
                           (equal (lane-values idx 8 params args)
                                  '(0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15)))
                  (multiple-value-bind (mc mplan) (cover (simp `(wrap 16 ,mask)) :k64 leaves memo)
                    (when mc
                      (values (+ mc (funcall *tile-cost* (getf m2b :op) :v128))
                              (list :op (getf m2b :op) :v128 '(:k64) mplan))))))))))))

  ;; ---- a byte function as two nibble lookups (the :lane-cover too) ---------------------------------
  ;; A unary map of byte lanes that no lane tile computes (A64's CNT and RBIT, CLS and CLZ of bytes, on a
  ;; build CPU with no VPOPCNTB or GF2P8AFFINEQB) is one lane operation of two lookups of 16-byte tables, one
  ;; per nibble (bytefn.lisp, NIBBLE-SPLIT): each nibble put in its byte's low bits (the low ones an and, the
  ;; high ones a 16-bit shift and an and: x86 shifts no byte), looked up by the tile that reads a byte of its
  ;; table at each byte's low nibble (PSHUFB, found by its semantics, X86-BYTE-LOOKUP-TILE-P), the two joined
  ;; by the operation's lane tile. A sign-symmetric function (CLS) looks up the byte with its sign spread
  ;; xor'ed in (a compare with 0 and an exclusive or). The parts are the cover's (X86-WHOLE-PLAN); the plan
  ;; is proved as any is. Tried only where the lane tiles cover nothing.

  (defun x86-byte-lookup-tile-p (tl)
    "T when tile TL (:v128 x :v128 -> :v128) reads, for each byte of its second operand below 16, the byte of
     its first at that index: a lookup in a table of 16 bytes (PSHUFB)"
    (and (symbolp (getf tl :op))
         (eq (getf tl :rkind) :v128)
         (equal (getf tl :okinds) '(:v128 :v128))
         (= (length (getf tl :params)) 2)
         (not (getf tl :finite)) (not (getf tl :exact))
         ;; its byte lanes read a whole operand's lane at an index (X86-LANE-RENAME's lane-le): no other is run
         (let ((l8 (assoc 8 (getf tl :lanes))))
           (and l8 (mentions-p (third l8) '(lane-le))))
         (let ((fn (eval `(function (lambda ,(getf tl :params) ,(getf tl :body)))))
               (table #x8F7E6D5C4B3A29180716253443526170))
           (flet ((at (v k) (ldb (byte 8 (* 8 k)) v)))
             (loop for idx in (list #x000102030405060708090A0B0C0D0E0F #x0F0E0D0C0B0A09080706050403020100
                                    #x03030303070707070B0B0B0B0F0F0F0F #x0E0C0A0806040200010305070D0B0907)
                   always (let ((r (funcall fn table idx)))
                            (and (integerp r)
                                 (loop for k below 16 always (= (at r k) (at table (at idx k)))))))))))

  (defvar *x86-byte-lookup-cache* nil "(tiles . the byte lookup tile or nil)")

  (defun x86-byte-lookup-tile ()
    "the byte lookup tile (X86-BYTE-LOOKUP-TILE-P) of the x86 tiles, VEX before legacy SSE, then the cheapest"
    (let ((tiles (x86-tiles)))
      (unless (eq (car *x86-byte-lookup-cache*) tiles)
        (setq *x86-byte-lookup-cache*
              (cons tiles (x86-pick-special (remove-if-not #'x86-byte-lookup-tile-p tiles)))))
      (cdr *x86-byte-lookup-cache*)))

  (defun x86-vec-nibble-cover (parts leaves memo)
    "-> cost and plan of a unary map of byte lanes PARTS (w params body args) as two nibble lookups and a lane
     operation (above); nil when it is no such map, NIBBLE-SPLIT finds no split, or a part has no cover"
    (multiple-value-bind (parts whole) (lane-registers parts)
      (destructuring-bind (w params body args) parts
        (let* ((used (remove-if-not (lambda (p) (mentions-p body (list p))) params))
               (p (first used))
               (arg (and p (nth (position p params) args)))
               (look (and (= w 8) (null whole) (= (length used) 1) arg (not (integerp arg))
                          (x86-byte-lookup-tile)))
               (table (and look (byte-function-table body p))))
          (when table
            (let* ((fold nil)
                   (split (or (nibble-split table)
                              (and (nibble-sign-symmetric-p table)
                                   (setq fold t)
                                   (nibble-split table :highs 8)))))
              (when split
                (multiple-value-bind (ac aplan) (cover arg :v128 leaves memo)
                  (when ac
                    (destructuring-bind (op lt ht) split
                      (flet ((bytes (l) (loop for b in l for k from 0 sum (ash b (* 8 k))))
                             (cov (e holes) (x86-whole-plan e holes)))
                        (let* ((x '(:reg %nib-x)) (y '(:reg %nib-y)) (a '(:reg %nib-a)) (b '(:reg %nib-b))
                               (yplan (if fold
                                          (cov `(vmap 8 (lambda (q) (logxor q (if (> 0 (sext 8 q)) 255 0))) ,x)
                                                 (list (cons x aplan)))
                                          aplan))
                               (lo (and yplan (cov `(vmap 16 (lambda (q) (logand q 3855)) ,y) (list (cons y yplan)))))
                               (hi (and yplan (cov `(vmap 16 (lambda (q) (logand (ash q -4) 3855)) ,y)
                                                     (list (cons y yplan)))))
                               (ops (getf look :okinds))
                               (plan (and lo hi
                                          (cov `(vmap 8 (lambda (u v) ,(ecase op
                                                                            (:add '(wrap 8 (+ u v)))
                                                                            (:or '(logior u v))
                                                                            (:xor '(logxor u v))
                                                                            (:min '(min u v))
                                                                            (:max '(max u v))))
                                                        ,a ,b)
                                                 (list (cons a (list :op (getf look :op) :v128 ops (list :leaf (bytes lt)) lo))
                                                       (cons b (list :op (getf look :op) :v128 ops (list :leaf (bytes ht)) hi)))))))
                          (if plan
                              (values (writes-shared-cost (list (cons '(:v128) plan))
                                                          (lambda (target) (declare (ignore target)) :v128))
                                      plan)
                              (values nil nil))))))))))))))

  (defun x86-vec-lane-cover (expr kind leaves memo)
    "-> cost and plan of EXPR as a :v128 value (X86-VEC-LANE-COVER-1), or as a form with affine holes over
     GF(2) (GF2-COVER, gf2.lisp) when that is cheaper; nil when neither covers it"
    (multiple-value-bind (c p) (x86-vec-lane-cover-1 expr kind leaves memo)
      (multiple-value-bind (gc gp) (gf2-cover (x86-tiles) expr kind leaves memo c)
        (if gc (values gc gp) (values c p)))))

  (defun x86-vec-lane-cover-1 (expr kind leaves memo)
    "-> cost and plan of EXPR, (vmap w (lambda params body) args...) or a
     whole-register logic form over registers and 32-bit splats (read as a
     32-bit vmap, BITWISE-AS-LANES), as a :v128 value: BODY covered as a lane of width w with the :v128 tiles'
     lane bodies (X86-VEC-TILES) and X86-LANE-ALTERNATIVES, each operand
     covered whole; nil when one of them has no cover"
    (multiple-value-bind (sc splan) (x86-vec-splat-cover expr kind leaves memo)
      (when sc (return-from x86-vec-lane-cover-1 (values sc splan))))
    (multiple-value-bind (gc gplan) (perm-cover (x86-tiles) expr kind leaves memo)
      (when gc (return-from x86-vec-lane-cover-1 (values gc gplan))))
    (when (and (eq kind :v128) (consp expr) (member (car expr) '(dpb logior ash ldb bit-field wrap)))
      (multiple-value-bind (gc gplan) (perm-split-cover (x86-tiles) expr leaves memo)
        (when gc (return-from x86-vec-lane-cover-1 (values gc gplan)))))
    (multiple-value-bind (bgc bgplan) (x86-vec-bitgather-cover expr kind leaves memo)
      (when bgc (return-from x86-vec-lane-cover-1 (values bgc bgplan))))
    (let ((parts (and (eq kind :v128)
                      (vmap-parts (if (eq (car expr) 'vmap) expr (bitwise-as-lanes expr))))))
      (when (and parts (member (first parts) *lane-widths*))
        (multiple-value-bind (bc bplan) (x86-vec-bitexpand-cover parts leaves memo)
        (multiple-value-bind (c p)
            (vec-lane-cover-body parts leaves memo #'x86-vec-width-tiles #'x86-vec-leaf-cost
                                 #'x86-lane-alternatives
                                 (lambda (p b a) (x86-vec-widened-cover 32 p b a))
                                 #'x86-vec-widened-cover)
          (let ((best-c c) (best-p p))
            (when (and bc (or (null best-c) (< bc best-c)))
              (setq best-c bc best-p bplan))
            ;; no tile's lanes: two nibble lookups, or scalar 16-bit lane inserts (VPINSRW)
            (unless best-c
              (multiple-value-setq (best-c best-p) (x86-vec-nibble-cover parts leaves memo)))
            (when (and (null best-c) (= (first parts) 16))
              (destructuring-bind (w params body args) parts
                (declare (ignore w))
                (let* ((lane-forms
                         (loop for k below 8
                               for sub = (loop for p in params for a in args
                                               collect (cons p (if (integerp a)
                                                                   (ldb (byte 16 (* 16 k)) a)
                                                                   (if (= k 0) `(wrap 16 ,a) `(bit-field ,a ,(* 16 k) 16)))))
                               collect (simp (sublis sub body))))
                       (dpb-form (let ((acc 0))
                                   (dotimes (k 8 acc)
                                     (setq acc `(dpb ,(nth k lane-forms) (byte 16 ,(* 16 k)) ,acc))))))
                  (multiple-value-setq (best-c best-p) (cover dpb-form :v128 leaves memo)))))
            (if best-c (values best-c best-p) (values nil nil)))))))))
