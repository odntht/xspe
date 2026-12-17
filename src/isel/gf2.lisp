;;;; gf2.lisp - affine holes over GF(2): a host form's constant operands found by Gaussian elimination.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A 128-bit guest value that is an affine map over GF(2) of one operand X (each result bit the XOR of
;;;; some bits of X and of a constant: a bit reversal, a bit permutation, a shift by a constant, the parity
;;;; of a byte) is a SPEC (GF2-SPEC). A host form some of whose operands are constants (an immediate, a
;;;; constant vector) is a form with AFFINE HOLES when, for each value of its one data operand, its result
;;;; is affine in those constants: x86's GF2P8AFFINEQB (its matrix and its imm8), a bitwise form with a
;;;; constant operand. Such a form F computes the spec when its holes h satisfy, for each sample x of X,
;;;;
;;;;   F(x, 0) XOR (the XOR, over the hole bits u that h sets, of F(x, e_u) XOR F(x, 0)) = SPEC(x)
;;;;
;;;; one equation over GF(2) for each bit of the result. The holes come from Gaussian elimination
;;;; (GF2-SOLVE), not from a search: docs/meta.md, "The search", step 3 (holes). The samples are
;;;; pseudo-random values, one more each time the solution misses a fresh one: the loop of CEGIS [SKETCH06]
;;;; with the elimination as its solver (GF2-FIT-HOLES). A form whose result is not affine in its holes for
;;;; some sample gives a solution that misses that sample, and no fit.
;;;;
;;;; The forms are read from the host's tiles by their semantics (GF2-HOLE-FORMS), not named: a :v128 tile
;;;; whose operands are vectors and zero-extended immediates, one vector the data, is kept when its body,
;;;; evaluated on pseudo-random operands, is affine in the others and in the data. GF2-COVER covers a spec
;;;; with each such form whose holes move and mix bits (GF2-MOVING-FORMS: GF2P8AFFINEQB), its holes solved
;;;; and put in as constant leaves, its data covered as the host covers any value, priced by the build's
;;;; cost model. A fixed map plus a constant, a bitwise form and a gather by a control (VPERMILPD) are left
;;;; to the tiles' own cover and to permute.lisp. A spec that moves no bit is not tried, a form only when
;;;; the spec moves no bit past where the form can move it (GF2-REACH), and each spec's fits are kept for
;;;; the process. What is run on samples is first read for operations with a value on every sample and
;;;; that can be affine (GF2-WALK): the core's IGNORE-ERRORS catches no error. The plan is only a
;;;; candidate: the pair proves it by SAT, as every covering (PROVE-SAME).
;;;;
;;;; This replaces the x86 host's GF2P8AFFINEQB cover (x86vec.lisp, #342: an 8-bit lane map's table of 256
;;;; values, HOLES-GF2-AFFINE, and a probe of the form by its matrix), which reached only a lane map of one
;;;; register: a guest's write of the low 64 bits (an A64 vector of 8 lanes), or a lane map over the lane
;;;; index, was no spec of it.

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(gf2-solve gf2-affine-map gf2-fit-holes gf2-hole-forms gf2-moving-forms gf2-spec gf2-cover
            *gf2-cover-enabled*))

  (defvar *gf2-cover-enabled* t
    "when nil, GF2-COVER offers no plan (a test's comparison with the covers without it)")

  ;; ---- linear equations over GF(2) ---------------------------------------------------------------------

  (defun gf2-solve (rows nvars)
    "ROWS: equations over GF(2), each an integer: bit j (j < NVARS) the coefficient of unknown j, bit NVARS
     the right side. -> (values X RANK): X an integer whose bit j is unknown j (a free unknown 0), RANK the
     rank of the coefficients; (values nil RANK) when the equations contradict"
    (let* ((m (coerce rows 'vector)) (n (length m)) (rank 0) (pivots nil))
      (dotimes (col nvars)
        (let ((p (loop for r from rank below n when (logbitp col (svref m r)) return r)))
          (when p
            (rotatef (svref m rank) (svref m p))
            (let ((prow (svref m rank)))
              (dotimes (r n)
                (when (and (/= r rank) (logbitp col (svref m r)))
                  (setf (svref m r) (logxor (svref m r) prow)))))
            (push (cons col rank) pivots)
            (incf rank))))
      ;; a row left with no coefficient and a right side of 1 says 0 = 1
      (loop for r from rank below n
            when (logbitp nvars (svref m r)) do (return-from gf2-solve (values nil rank)))
      (let ((x 0))
        (dolist (pv pivots (values x rank))
          (when (logbitp nvars (svref m (cdr pv)))
            (setq x (logior x (ash 1 (car pv)))))))))

  ;; ---- samples ---------------------------------------------------------------------------------------------

  (defun gf2-sampler (seed)
    "a function (width) -> the next pseudo-random WIDTH-bit value of a xorshift64 stream from SEED (not 0)"
    (let ((st (logior 1 (ldb (byte 64 0) seed))) (m64 (1- (ash 1 64))))
      (lambda (width)
        (let ((v 0))
          (dotimes (k (ceiling width 64) (ldb (byte width 0) v))
            (setq st (logand (logxor st (ash st 13)) m64)
                  st (logxor st (ash st -7))
                  st (logand (logxor st (ash st 17)) m64)
                  v (logior v (ash st (* 64 k)))))))))

  ;; ---- the map of a function, when it is affine -----------------------------------------------------------

  (defun gf2-affine-map (fn width &key (checks 8) (seed #x9E3779B97F4A7C15))
    "-> (values COLS C0) when FN, a function of one WIDTH-bit integer, is affine over GF(2): C0 = FN(0),
     COLS a vector of WIDTH integers, FN(e_j) XOR C0. FN(x) is then C0 XOR the COLS of x's set bits: checked on
     every x when WIDTH is at most 8, else on CHECKS pseudo-random values. nil when not affine (or when FN
     has no integer value)"
    (let* ((c0 (funcall fn 0)) (cols (make-array width)))
      (unless (integerp c0) (return-from gf2-affine-map nil))
      (dotimes (j width)
        (let ((v (funcall fn (ash 1 j))))
          (unless (integerp v) (return-from gf2-affine-map nil))
          (setf (svref cols j) (logxor v c0))))
      (flet ((at (x)
               (let ((r c0))
                 (dotimes (j width r)
                   (when (logbitp j x) (setq r (logxor r (svref cols j))))))))
        (if (<= width 8)
            (dotimes (x (ash 1 width))
              (unless (eql (funcall fn x) (at x)) (return-from gf2-affine-map nil)))
            (let ((next (gf2-sampler seed)))
              (dotimes (k checks)
                (let ((x (funcall next width)))
                  (unless (eql (funcall fn x) (at x)) (return-from gf2-affine-map nil))))))
        (values cols c0))))

  ;; ---- the holes of a sketch -----------------------------------------------------------------------------

  (defun gf2-fit-holes (sketch spec in-width hole-widths out-width &key (rounds 6) (fresh 3) (seed #x2545F4914F6CDD1D))
    "SKETCH: a function (x h1 ... hk) -> integer, affine over GF(2) in the holes H for each x; SPEC: a
     function (x) -> integer; X of IN-WIDTH bits, hole i of the i-th of HOLE-WIDTHS bits, results compared
     on OUT-WIDTH bits. -> the hole values (a list) with which SKETCH equals SPEC on every sample and on
     FRESH pseudo-random values more, or nil. Each sample gives OUT-WIDTH equations in the hole bits
     (GF2-SOLVE), at the price of one call of SKETCH for each hole bit; a solution that misses a fresh value
     adds it as a sample, at most ROUNDS times"
    (let* ((k (length hole-widths)) (m (reduce #'+ hole-widths)) (omask (1- (ash 1 out-width)))
           (next (gf2-sampler seed)) (rows nil) (samples nil)
           (zero (make-list k :initial-element 0))
           ;; unknown u: bit B of hole J, the holes' bits in order
           (units (loop for w in hole-widths for j from 0
                        nconc (loop for b below w
                                    collect (loop for i below k collect (if (= i j) (ash 1 b) 0))))))
      (labels ((value (x holes)
                 (let ((v (apply sketch x holes)))
                   (and (integerp v) (logand omask v))))
               (want (x)
                 (let ((v (funcall spec x)))
                   (and (integerp v) (logand omask v))))
               (add (x)
                 (let ((base (value x zero)) (w (want x)))
                   (unless (and base w) (return-from gf2-fit-holes nil))
                   (let ((cols (mapcar (lambda (h)
                                         (let ((v (value x h)))
                                           (unless v (return-from gf2-fit-holes nil))
                                           (logxor v base)))
                                       units))
                         (rhs (logxor base w)))
                     (push x samples)
                     (dotimes (i out-width)
                       (let ((row (if (logbitp i rhs) (ash 1 m) 0)))
                         (loop for c in cols for u from 0
                               when (logbitp i c) do (setq row (logior row (ash 1 u))))
                         (unless (zerop row) (push row rows)))))))
               (holes-of (bits)
                 (let ((pos 0))
                   (mapcar (lambda (w) (prog1 (ldb (byte w pos) bits) (incf pos w))) hole-widths)))
               (fits (x holes) (eql (value x holes) (want x))))
        ;; one sample first: a hole value no sample allows shows at once (no equation of 0 is needed)
        (add (funcall next in-width))
        (dotimes (r rounds nil)
          (let ((bits (gf2-solve rows m)))
            (unless bits (return nil))
            (let* ((holes (holes-of bits))
                   (miss (or (find-if-not (lambda (x) (fits x holes)) samples)
                             (loop repeat fresh
                                   for x = (funcall next in-width)
                                   unless (fits x holes) return x))))
              (cond ((null miss) (return holes))
                    ;; a sample that the solution misses: the sketch is not affine in its holes there
                    ((member miss samples) (return nil))
                    (t (add miss)))))))))

  ;; ---- the host's forms with affine holes ----------------------------------------------------------------

  (defvar *gf2-forms-cache* nil "(tiles . forms) of the last tile list GF2-HOLE-FORMS read")

  (defun gf2-hole-width (okind)
    "the bits of a hole of operand kind OKIND: 128 for a vector, N for a zero-extended N-bit immediate; else nil"
    (cond ((eq okind :v128) 128)
          ((and (consp okind) (eq (car okind) :imm) (integerp (second okind)) (<= 1 (second okind) 64)
                (member :zext (cddr okind)))
           (second okind))
          (t nil)))

  (defun gf2-affine-in-p (fn arity pos widths next &key (tries 3))
    "is FN (of ARITY operands, of WIDTHS) affine over GF(2) in the operands at positions POS (jointly), the
     others fixed, on TRIES pseudo-random draws; and does it depend on them?"
    (let ((moved nil))
      (flet ((draw () (loop for w in widths collect (funcall next w)))
             (call (args) (apply fn args)))
        (dotimes (k tries moved)
          (let* ((a (draw)) (b (draw))
                 (z (loop for i below arity for v in a collect (if (member i pos) 0 v)))
                 (b2 (loop for i below arity for v in a for u in b collect (if (member i pos) u v)))
                 (ab (loop for i below arity for v in a for u in b collect (if (member i pos) (logxor u v) v)))
                 (fa (call a)) (fb (call b2)) (fz (call z)) (fab (call ab)))
            (unless (and (integerp fa) (integerp fb) (integerp fz) (integerp fab)
                         (zerop (logxor fa fb fz fab)))
              (return nil))
            (unless (= fa fz) (setq moved t)))))))

  (defun gf2-separable-p (call widths next &key (tries 3))
    "does CALL (data holes) -> value have no term that reads the data and the holes together (its value
     F(x, h) = F(x, 0) XOR F(0, h) XOR F(0, 0)), on TRIES pseudo-random draws? Such a form's map of the data
     is the same for every hole value"
    (let ((z (mapcar (lambda (w) (declare (ignore w)) 0) widths)))
      (dotimes (k tries t)
        (let ((x (funcall next 128)) (h (mapcar (lambda (w) (funcall next w)) widths)))
          (unless (eql 0 (logxor (funcall call x h) (funcall call x z) (funcall call 0 h) (funcall call 0 z)))
            (return nil))))))

  (defun gf2-reach (call widths next &key (tries 3))
    "-> (values REACH MIXES): REACH a vector of 128 masks, mask j the result bits that data bit j moved,
     CALL (data holes) run with unit data and with the holes 0, all ones and TRIES pseudo-random values:
     the bits a bilinear form can move bit j to, as far as those values show; MIXES true when, for one of
     those hole values, a result bit took two data bits (an XOR of bits: GF2P8AFFINEQB's matrix), not when
     each result bit is one data bit or 0 (a gather by a control, VPERMILPD's: permute.lisp's). A spec whose
     bit j reaches a bit past mask j is not tried on the form (GF2-COVER): a filter of the search, which the
     fit and the proof do not rely on"
    (let* ((hs (append (list (mapcar (lambda (w) (declare (ignore w)) 0) widths)
                             (mapcar (lambda (w) (1- (ash 1 w))) widths))
                       (loop repeat tries collect (mapcar (lambda (w) (funcall next w)) widths))))
           (bases (mapcar (lambda (h) (funcall call 0 h)) hs))
           (seen (make-list (length hs) :initial-element 0))
           (mixes nil)
           (r (make-array 128 :initial-element 0)))
      (dotimes (j 128 (values r mixes))
        (loop for h in hs for b in bases for cell on seen
              for v = (logxor (funcall call (ash 1 j) h) b)
              do (setf (svref r j) (logior (svref r j) v))
                 (unless (zerop (logand (car cell) v)) (setq mixes t))
                 (setf (car cell) (logior (car cell) v))))))

  (defun gf2-hole-forms (tiles)
    "the forms of TILES with affine holes: ((tile call hole-positions hole-widths separable reach) ...), CALL a
     function (data holes) -> the tile's value, for each :v128 tile whose operands are vectors and
     zero-extended immediates, each vector operand as the data, its result affine over GF(2) in the other
     operands and in the data, and moved by both (GF2-AFFINE-IN-P on pseudo-random operands); SEPARABLE
     (GF2-SEPARABLE-P) when the holes only add a constant; REACH a cell for GF2-REACH's answer, made at
     its first use. A body is run only when GF2-WALK finds a value for every operand value. In the order of the tiles'
     prices (*TILE-COST*), kept for the last TILES (EQ)"
    (unless (eq (car *gf2-forms-cache*) tiles)
      (let ((out nil) (next (gf2-sampler #x5851F42D4C957F2D)))
        (dolist (tl tiles)
          (let* ((params (getf tl :params)) (okinds (getf tl :okinds))
                 (widths (mapcar #'gf2-hole-width okinds)))
            (when (and (symbolp (getf tl :op)) (eq (getf tl :rkind) :v128) (not (getf tl :finite))
                       (>= (length params) 2) (= (length params) (length okinds))
                       (every #'identity widths) (member :v128 okinds)
                       ;; a body with a value for every operand value, reading only its operands
                       (null (gf2-walk (getf tl :body) (mapcar (lambda (p) (cons p t)) params))))
              (let ((fn (eval `(function (lambda ,params (declare (ignorable ,@params)) ,(getf tl :body)))))
                    (n (length params)))
                (when fn
                  (loop for p below n
                        when (eq (nth p okinds) :v128)
                          do (let ((holes (loop for i below n unless (= i p) collect i)))
                               (when (and (gf2-affine-in-p fn n holes widths next)
                                          (gf2-affine-in-p fn n (list p) widths next))
                                 (let* ((hw (mapcar (lambda (i) (nth i widths)) holes))
                                        (call (let ((p p) (holes holes))
                                                (lambda (d hv)
                                                  (let ((args (make-list n)))
                                                    (setf (nth p args) d)
                                                    (loop for i in holes for h in hv do (setf (nth i args) h))
                                                    (apply fn args))))))
                                   (push (list tl call holes hw (gf2-separable-p call hw next) (list nil))
                                         out))))))))))
        (setq *gf2-forms-cache*
              (cons tiles (stable-sort (nreverse out) #'<
                                       :key (lambda (f) (funcall *tile-cost* (getf (first f) :op) :v128)))))))
    (cdr *gf2-forms-cache*))

  ;; ---- the spec ----------------------------------------------------------------------------------------------

  (defparameter *gf2-free-ops*
    '("LOGAND" "LOGIOR" "LOGXOR" "LOGNOT" "LOGANDC1" "LOGANDC2" "LOGEQV" "LOGNAND" "LOGNOR" "LOGORC1" "LOGORC2"
      "LOGCOUNT" "LOGBITP" "LOGTEST" "=" "/=" "EQL" "EQ" "ZEROP" "ODDP" "EVENP" "NOT" "AND" "OR" "IF" "WHEN"
      "UNLESS" "PROGN" "B2I" "LDB" "DPB")
    "the operations GF2-WALK lets a value read in any operand: each has a value of a bounded size for any
     integers, and each can be affine over GF(2) in the value (a bit test in a select, the parity of a
     count)")

  (defparameter *gf2-arith-ops*
    '("+" "-" "*" "1+" "1-" "<" ">" "<=" ">=" "MIN" "MAX" "ABS" "PLUSP" "MINUSP" "INTEGER-LENGTH" "CLZ" "CTZ")
    "the operations GF2-WALK lets read only what no operand gives (a lane index, a width): on a value they
     carry or compare, never affine over GF(2) in it, so such an expression is no spec and is not run")

  (defparameter *gf2-static-args*
    '(("WRAP" 0) ("SEXT" 0) ("BITREV" 0) ("BSWAP" 0) ("POPCNT" 0) ("ROTL" 0) ("ROTR" 0)
      ("VSPLAT" 0) ("LANE" 0 2) ("LANE-LE" 0 2) ("LANE-BE" 0 2 3) ("SET-LANE" 0 2) ("SET-LANE-LE" 0 2)
      ("ASH" 1) ("BIT-FIELD" 1 2) ("BIT-AT" 1) ("BYTE" 0 1))
    "(operation position...): the operations GF2-WALK lets a value read, the operands at those positions
     (a width, a count, a place) not read from the value: a shift by a count the value gives could make an
     integer of any size")

  (defun gf2-walk (expr env)
    "the operands of EXPR (its register and memory reads: a form whose head is a keyword or one of
     *NEVER-STATIC*, each once, EQUAL), when EXPR, its variables bound as ENV says ((var . read-from-an-operand)
     ...), is made of operations with a value for every operand value that can be affine over GF(2) in it
     (*GF2-FREE-OPS*, *GF2-STATIC-ARGS*, *GF2-ARITH-OPS* on what no operand gives, a division by a nonzero
     constant, LET, LET*, VMAP, VLANES, VLANES-LE, THE); :NONE when not, or when it reads a field or a free
     variable, whose value no sample gives. The core's IGNORE-ERRORS catches no error
     (tools/ctil/lisp/prelude.lisp), so what GF2-SPEC and GF2-HOLE-FORMS run must have a value"
    (let ((ops nil))
      (labels ((no () (return-from gf2-walk :none))
               (static (x env) (when (walk x env) (no)))
               (all (xs env) (let ((r nil)) (dolist (y xs r) (when (walk y env) (setq r t)))))
               (walk (x env)
                 (cond ((or (null x) (eq x t) (integerp x)) nil)
                       ((symbolp x)
                        (let ((b (assoc x env)))
                          (cond (b (cdr b))
                                ((or (keywordp x) (and (boundp x) (constantp x))) nil)
                                (t (no)))))
                       ((not (consp x)) (no))
                       ((or (keywordp (car x)) (member (car x) *never-static*))
                        (unless (member x ops :test #'equal) (push x ops))
                        t)
                       ((not (symbolp (car x))) (no))
                       (t
                        (let* ((op (symbol-name (car x))) (args (cdr x)) (st (assoc op *gf2-static-args* :test #'string=)))
                          (cond ((member op '("QUOTE" "DECLARE") :test #'string=) nil)
                                ((string= op "THE") (walk (second args) env))
                                ((member op '("LET" "LET*") :test #'string=)
                                 (let ((e env))
                                   (dolist (b (first args))
                                     (unless (and (consp b) (symbolp (car b))) (no))
                                     (push (cons (car b) (walk (second b) (if (string= op "LET*") e env))) e))
                                   (all (rest args) e)))
                                ((string= op "VMAP")
                                 (static (first args) env)
                                 (let ((lam (second args)) (vecs (cddr args)))
                                   (unless (and (consp lam) (eq (car lam) 'lambda) (listp (second lam))
                                                (= (length (second lam)) (length vecs)))
                                     (no))
                                   (let ((ts (mapcar (lambda (v) (walk v env)) vecs)))
                                     (or (all (cddr lam) (append (mapcar #'cons (second lam) ts) env))
                                         (some #'identity ts)))))
                                ((member op '("VLANES" "VLANES-LE") :test #'string=)
                                 (let ((n (if (string= op "VLANES") 1 2)))
                                   (dolist (h (subseq args 0 n)) (static h env))
                                   (let ((iv (nth n args)))
                                     (unless (and (consp iv) (symbolp (car iv))) (no))
                                     (all (nthcdr (1+ n) args) (cons (cons (car iv) nil) env)))))
                                ;; a division by a power of two is a shift, its remainder a mask; by another
                                ;; constant, of what no operand gives
                                ((member op '("FLOOR" "TRUNCATE" "MOD" "REM" "CEILING" "ROUND") :test #'string=)
                                 (let ((d (second args)))
                                   (cond ((null (cdr args)) (static (first args) env))
                                         ((not (and (integerp d) (/= d 0))) (no))
                                         ((and (> d 0) (= (logcount d) 1)
                                               (member op '("FLOOR" "MOD") :test #'string=))
                                          (walk (first args) env))
                                         (t (static (first args) env)))))
                                ((member op *gf2-arith-ops* :test #'string=)
                                 (dolist (a args nil) (static a env)))
                                (st (let ((r nil))
                                      (loop for a in args for k from 0
                                            do (if (member k (cdr st)) (static a env) (when (walk a env) (setq r t))))
                                      r))
                                ((member op *gf2-free-ops* :test #'string=) (all args env))
                                (t (no))))))))
        (walk expr env))
      (nreverse ops)))

  (defun gf2-operands (expr)
    "the operands of EXPR as GF2-SPEC reads it (GF2-WALK), or :NONE"
    (gf2-walk expr nil))

  (defvar *gf2-spec-memo* (make-hash-table :test 'equal)
    "an expression -> (operand fn cols c0 fits) of GF2-SPEC, or :NONE; FITS an EQ table, a form of
     GF2-HOLE-FORMS -> its holes for the spec (GF2-FIT-HOLES), or :NONE, shared by the expressions of one map
     (*GF2-MAP-FITS*). The answers hold for the process: a spec's map is its expression's, and a form's fit
     its body's")

  (defvar *gf2-map-fits* (make-hash-table :test 'equal)
    "(operand c0 . cols) -> the FITS table of every spec of that map (*GF2-SPEC-MEMO*): another expression
     of the same map (the same bit moved, written another way) is not fitted again")

  (defun gf2-spec-entry (expr)
    "GF2-SPEC's answer for EXPR at 128 bits and the fits found for its map, kept (*GF2-SPEC-MEMO*); nil for none"
    (let ((e (gethash expr *gf2-spec-memo*)))
      (unless e
        (setq e (multiple-value-bind (x fn cols c0) (gf2-spec expr)
                  (if x
                      (let ((key (list* x c0 (coerce cols 'list))))
                        (list x fn cols c0 (or (gethash key *gf2-map-fits*)
                                               (memo-keep *gf2-map-fits* key (make-hash-table :test 'eq)))))
                      :none)))
        (memo-keep *gf2-spec-memo* expr e))
      (and (consp e) e)))

  (defun gf2-spec (expr &key (width 128))
    "-> (values X FN COLS C0) when EXPR reads one operand X and is, as a function FN of its WIDTH-bit value,
     affine over GF(2) and moved by it (GF2-AFFINE-MAP: COLS and C0 its map); else nil. EXPR is run only
     when GF2-WALK finds it a value for every operand value"
    (let ((ops (gf2-operands expr)))
      (when (and (consp ops) (null (cdr ops)))
        (let* ((x (car ops)) (v (gensym "GF2-X"))
               (fn (eval `(function (lambda (,v) ,(subst v x expr :test #'equal)))))
               (next (gf2-sampler #x7F4A7C159E3779B9)))
          ;; a cheap test before the map: f(a) ^ f(b) ^ f(0) = f(a ^ b) on two draws
          (when (dotimes (k 2 t)
                  (let* ((a (funcall next width)) (b (funcall next width))
                         (fa (funcall fn a)) (fb (funcall fn b)) (f0 (funcall fn 0)) (fab (funcall fn (logxor a b))))
                    (unless (and (integerp fa) (integerp fb) (integerp f0) (integerp fab)
                                 (zerop (logxor fa fb f0 fab)))
                      (return nil))))
            (multiple-value-bind (cols c0) (gf2-affine-map fn width)
              (when (and cols (some (lambda (c) (/= c 0)) cols))
                (values x fn cols c0))))))))

  ;; ---- the cover -----------------------------------------------------------------------------------------

  (defvar *gf2-moving-cache* nil "(tiles . forms) of the last tile list GF2-MOVING-FORMS read")

  (defun gf2-moving-forms (tiles)
    "the forms of GF2-HOLE-FORMS whose holes move and mix bits: ((form . reach) ...), each form not
     separable, with a data bit whose reach (GF2-REACH) holds another result bit, and a result bit made of
     two data bits for some hole value (GF2P8AFFINEQB). A separable form (a fixed map of the data, the holes
     a constant added: an unpack with a constant), a bitwise one (an AND with a constant: each bit in its
     place) and a gather by a control (VPERMILPD: each result bit one data bit) are left to the tiles' own
     cover and to permute.lisp. Kept for the last TILES (EQ)"
    (unless (eq (car *gf2-moving-cache*) tiles)
      (let ((out nil))
        (dolist (form (gf2-hole-forms tiles))
          (destructuring-bind (tl call holes widths separable reach) form
            (declare (ignore tl holes))
            (unless separable
              (unless (car reach)
                (setf (car reach) (multiple-value-list (gf2-reach call widths (gf2-sampler #x1B873593)))))
              (destructuring-bind (r mixes) (car reach)
                (when (and mixes
                           (dotimes (j 128 nil)
                             (unless (zerop (logandc2 (svref r j) (ash 1 j))) (return t))))
                  (push (cons form r) out))))))
        (setq *gf2-moving-cache* (cons tiles (nreverse out)))))
    (cdr *gf2-moving-cache*))

  (defun gf2-cover (tiles expr kind leaves memo &optional bound)
    "-> cost and plan of EXPR (KIND :v128), a spec (GF2-SPEC), as one of TILES' forms whose affine holes
     move and mix bits (GF2-MOVING-FORMS): the holes solved (GF2-FIT-HOLES) and put in as constant leaves, the data
     covered; the cheapest by the build's cost model (*PLAN-COST*, else *TILE-COST* and *LEAF-COST*), below
     BOUND when given. A spec that moves no bit is left to the bitwise forms, one of an operand narrower
     than a vector to the scalar cover, and a form is solved only when the spec moves no bit past the
     form's reach (GF2-REACH). nil when no form fits"
    (unless (and *gf2-cover-enabled* (eq kind :v128) (consp expr))
      (return-from gf2-cover (values nil nil)))
    (let ((all (gf2-moving-forms tiles)))
      ;; the forms are in the order of their prices: none, or none below BOUND, no plan
      (when (or (null all) (and bound (<= bound (funcall *tile-cost* (getf (car (car (first all))) :op) :v128))))
        (return-from gf2-cover (values nil nil)))
      ;; an operand narrower than a vector (a GPR, a flag) is the scalar cover's: its maps of bits (a
      ;; flag's bit tests, a shift by a constant) would each try the vector forms
      (let ((ops (gf2-operands expr)))
        (unless (and (consp ops) (null (cdr ops))
                     (let ((u (uwidth (car ops)))) (or (null u) (>= u 128))))
          (return-from gf2-cover (values nil nil))))
      (let ((entry (gf2-spec-entry expr)))
        (unless entry (return-from gf2-cover (values nil nil)))
        (destructuring-bind (x spec cols c0 fits) entry
          (declare (ignore c0))
          ;; a spec that moves no bit (each result bit from its own operand bit: an AND, an XOR or a select
          ;; with constants) is the bitwise forms' and needs no form that moves bits
          (when (dotimes (j 128 t) (unless (zerop (logandc2 (svref cols j) (ash 1 j))) (return nil)))
            (return-from gf2-cover (values nil nil)))
          (let ((forms (remove-if-not (lambda (fr)
                                        (let ((r (cdr fr)))
                                          (dotimes (j 128 t)
                                            (unless (zerop (logandc2 (svref cols j) (svref r j))) (return nil)))))
                                      all)))
            (unless forms (return-from gf2-cover (values nil nil)))
            (multiple-value-bind (dc dplan) (cover x :v128 leaves memo)
              (unless dc (return-from gf2-cover (values nil nil)))
              (let ((best-c nil) (best-p nil))
                (dolist (fr forms (values best-c best-p))
                  (destructuring-bind (tl call holes widths &rest more) (car fr)
                    (declare (ignore more))
                    (let ((tc (funcall *tile-cost* (getf tl :op) :v128))
                          (limit (or best-c bound)))
                      (when (or (null limit) (< tc limit))
                        (let ((fit (gethash (car fr) fits)))
                          (unless fit
                            (setq fit (or (gf2-fit-holes (lambda (d &rest hv) (funcall call d hv)) spec 128 widths 128)
                                          :none))
                            (setf (gethash (car fr) fits) fit))
                          (unless (eq fit :none)
                            (let* ((okinds (getf tl :okinds))
                                   (plans (loop for i below (length okinds)
                                                collect (let ((k (position i holes)))
                                                          (if k (list :leaf (nth k fit)) dplan))))
                                   (plan (list* :op (getf tl :op) :v128 okinds plans))
                                   (cost (if *plan-cost*
                                             (funcall *plan-cost* plan :v128)
                                             (+ dc tc
                                                (if *leaf-cost*
                                                    (loop for i in holes for h in fit
                                                          sum (funcall *leaf-cost* h (nth i okinds)))
                                                    0)))))
                              (when (and (or (null best-c) (< cost best-c)) (or (null bound) (< cost bound)))
                                (setq best-c cost best-p plan)))))))))))))))))
