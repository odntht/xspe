;;;; permute.lisp - lane moves of any host (byte gathers by a control), read from its own tiles' semantics.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A 128-bit value each of whose bytes is a byte of one or two other values or 0 (a byte swap, a rotate or a
;;;; shift by whole bytes, a merge, a pack, a splat, a funnel shift) is a permute: the GOAL is that map (PERM-GOAL).
;;;; The host's forms that do one are not named. They are the :v128 tiles whose body, read lane by lane on
;;;; symbols (LANE-FIELD), gives each result byte k as a function of byte k of a CONTROL operand and of bytes of
;;;; one or two DATA operands at positions that the control gives (x86's PSHUFB, VPERMB and VPERMI2B, A64's TBL,
;;;; the SPU's SHUFB): PERM-GATHER-FORMS; and those that move bytes by an immediate or by none (PERM-MOVE-FORMS).
;;;;
;;;; The LANE MAP of a gather form comes from its body by symbolic evaluation, not from a table: result byte k
;;;; is one small expression E_k (the body's bits 8k .. 8k + 7). The bits of the control that E_k reads
;;;; are its constant bit fields (PSHUFB: bits 0 to 3 and 7, so 32 cases, not 256). E_k with each value of
;;;; those bits put in, simplified (SIMP), is a data byte, 0 or neither. That gives the code of each control
;;;; byte and the lowest control byte for each code (PERM-LANE-TABLES). The control for a goal is then found
;;;; byte by byte (PERM-CONTROL), for each binding of the form's data operands to the goal's (PERM-BINDINGS),
;;;; priced as a constant leaf, and the cheapest form wins by the cost model of the build (*PLAN-COST*, else
;;;; *TILE-COST* and *LEAF-COST*). Each plan goes on to the proofs and samples of the pair, as every covering
;;;; does.
;;;;
;;;; A map that depends on a count known at translation is one map per value of the count, and the control or
;;;; the immediate the choice among theirs. A map that depends on a count in a register gets a control computed
;;;; from it (PERM-COUNT-CONTROLS): byte k is a k + b + c u modulo 256, or that modulo 16, A and C 1 or -1, an
;;;; iota vector plus or less U splatted, B found by trying it. U is the count, or the whole byte that holds it
;;;; where the form reads only the bits that are the count's. Every value is checked against the form's lane
;;;; tables. A gather of two values is one form over both, or the OR of the gather of each, the other's bytes 0
;;;; (PERM-BEST-OF).

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(perm-goal perm-gather-forms perm-control perm-cover perm-plan perm-warm
            bitgather-match perm-gather-bytes))

  ;; ---- the goal: each byte of a value as a byte of an operand, or 0 -------------------------------------

  (defvar *perm-memo* nil
    "while a search runs (SEARCH-VARIANTS, one instruction), an EQUAL table: a goal's key -> the context
     (uwidth-leaf field-widths sized-forms range-leaf) it was read in and its answer, so that the covers of
     one instruction read each goal once; nil: none kept")

  (defun perm-memo (key thunk)
    "THUNK's value, kept in *PERM-MEMO* for KEY with the context that SIMP, UWIDTH and CONST-RANGE read"
    (if *perm-memo*
        (let ((m (gethash key *perm-memo*)))
          (if (and m (eq (first m) *uwidth-leaf*) (eq (second m) *field-widths*) (eq (third m) *sized-forms*)
                   (eq (fourth m) *range-leaf*) (eq (fifth m) *range-facts*))
              (sixth m)
              (let ((v (funcall thunk)))
                (memo-keep *perm-memo* key (list *uwidth-leaf* *field-widths* *sized-forms* *range-leaf* *range-facts* v))
                v)))
        (funcall thunk)))

  (defvar *perm-opaque-memo* nil
    "nil, or an EQ table for one cover (its memo's :PERM-OPAQUE): a form -> (its kind, its opaque operands
     (PERM-OPAQUE-ENTRY) . its forms with them named, ((names . form) ...)), so that the gathers of a
     cover's nested forms read each form once, not once for each form above it")

  (defun perm-opaque-kind (x)
    "how PERM-GOAL reads X: :INT, :ALL (a byte-level form: each operand), :ASH or :ROTL (by a constant: the
     value operand), or :OPAQUE (a register, a load ...: an operand)"
    (cond ((integerp x) :int)
          ((and (consp x) (member (car x) '(dpb bit-field wrap ldb logand logior logxor lognot if bswap byte)))
           :all)
          ((and (consp x) (eq (car x) 'ash) (not (free-symbols-p (third x)))) :ash)
          ((and (consp x) (eq (car x) 'rotl) (not (free-symbols-p (fourth x)))) :rotl)
          (t :opaque)))

  (defun perm-opaque-union (a b)
    "A's opaque operands, then those of B that A does not hold (EQUAL), or :MANY past two"
    (if (or (eq a :many) (eq b :many))
        :many
        (let ((u a))
          (dolist (o b) (unless (member o u :test #'equal) (setq u (append u (list o)))))
          (if (> (length u) 2) :many u))))

  (defun perm-opaque-entry (x memo)
    "-> the entry of X in MEMO (*PERM-OPAQUE-MEMO*), made from its operands' entries: (kind operands .
     variants), the operands the subexpressions of X that are not byte-level forms in the order a walk
     from the left meets them, each once (EQUAL), or :MANY when there are more than two"
    (or (gethash x memo)
        (setf (gethash x memo)
              (let ((kind (perm-opaque-kind x)))
                (list* kind
                       (case kind
                         (:int nil)
                         (:opaque (list x))
                         (:all (let ((u nil))
                                 (dolist (c (cdr x) u)
                                   (setq u (perm-opaque-union u (perm-opaque-operands c memo))))))
                         (:ash (perm-opaque-operands (second x) memo))
                         (t (perm-opaque-operands (third x) memo)))
                       nil)))))

  (defun perm-opaque-operands (x memo)
    "the opaque operands of X (PERM-OPAQUE-ENTRY), or :MANY"
    (if (integerp x) nil (second (perm-opaque-entry x memo))))

  (defun perm-opaque-memo (memo)
    "the *PERM-OPAQUE-MEMO* of the cover whose memo is MEMO"
    (or (gethash :perm-opaque memo) (setf (gethash :perm-opaque memo) (make-hash-table :test 'eq))))

  (defun perm-opaque-name (i)
    "the symbol of a gather's opaque operand I (0 or 1: PERM-OPAQUE-UNION)"
    (nth i '(opq0 opq1)))

  (defun perm-opaque-form (x names memo)
    "X with each of its opaque operands as its symbol of NAMES ((operand . symbol) ...), kept in MEMO by the
     symbols of its own operands (two gathers that name them alike share the form)"
    (if (integerp x)
        x
        (let* ((entry (perm-opaque-entry x memo))
               (syms (mapcar (lambda (o) (cdr (assoc o names :test #'equal))) (second entry))))
          (if (eq (first entry) :opaque)
              (first syms)
              (let ((v (assoc syms (cddr entry) :test #'equal)))
                (if v
                    (cdr v)
                    (let ((form (case (first entry)
                                  (:all (cons (car x) (mapcar (lambda (c) (perm-opaque-form c names memo)) (cdr x))))
                                  (:ash (list 'ash (perm-opaque-form (second x) names memo) (third x)))
                                  (t (list 'rotl (second x) (perm-opaque-form (third x) names memo) (fourth x))))))
                      (setf (cdr (cdr entry)) (acons syms form (cddr entry)))
                      form)))))))

  (defun perm-byte (b widths)
    "B, a byte LANE-FIELD read, without what a LOGIOR of it ORs in that is 0: a 0, a byte of an operand at or
     past its width (WIDTHS: ((operand . width) ...)), which reads as 0"
    (flet ((zero-p (x) (or (eql x 0)
                           (and (consp x) (eq (car x) 'bit-field) (integerp (third x))
                                (let ((w (cdr (assoc (second x) widths)))) (and w (>= (third x) w)))))))
      (if (and (consp b) (eq (car b) 'logior))
          (let ((rest (remove-if #'zero-p (cdr b))))
            (cond ((null rest) 0) ((null (cdr rest)) (first rest)) (t (cons 'logior rest))))
          b)))

  (defconstant +perm-zero+ 32 "the code of a byte 0")
  (defconstant +perm-other+ 33 "a lane table's code of a result byte that is no byte of a data operand and not 0")

  (defun perm-code (b datas &optional widths)
    "the code of B, a byte simplified: 16 i + j for byte J of the I-th of DATAS, +PERM-ZERO+ for 0 (a byte of an
     operand at or past its bits, WIDTHS (128 each without them), too), else nil"
    (let* ((widths (or widths (mapcar (constantly 128) datas)))
           (b (perm-byte b (mapcar #'cons datas widths)))
           (i (and (consp b) (position (if (eq (car b) 'wrap) (third b) (second b)) datas))))
      (cond ((eql b 0) +perm-zero+)
            ((null i) nil)
            ((eq (car b) 'wrap) (and (eql (second b) 8) (* 16 i)))
            ((not (and (eq (car b) 'bit-field) (integerp (third b)))) nil)
            ((>= (third b) (nth i widths)) +perm-zero+)
            ((and (= (mod (third b) 8) 0) (eql (fourth b) 8) (<= 0 (third b) 120)) (+ (* 16 i) (floor (third b) 8))))))

  (defun perm-goal (expr)
    "-> the 16 bytes of EXPR as codes (PERM-CODE) over its opaque operands, and those operands, when EXPR reads
     one or two and each of its bytes is one of theirs or 0; else nil"
    (when (and (consp expr) (eq (car expr) 'vsplat) (member (second expr) '(8 16 32 64)))
      ;; the bytes of the value splatted, over and over
      (return-from perm-goal
        (let ((x (lane-as-field (third expr))))
          (multiple-value-bind (goal ops) (and (consp x) (not (static-p x)) (perm-goal x))
            (and goal (values (loop for k below 16 collect (nth (mod k (floor (second expr) 8)) goal)) ops))))))
    (let* ((memo (or *perm-opaque-memo* (make-hash-table :test 'eq)))
           (found (perm-opaque-operands expr memo)))
      (when (and (consp found) (notany (lambda (o) (and (consp o) (eq (car o) 'sext))) found))
        (let* ((pairs (loop for o in found for i from 0 collect (cons o (perm-opaque-name i))))
               (e (perm-opaque-form expr pairs memo)) (names (mapcar #'cdr pairs))
               ;; an operand's bits from its width up are 0 (a quadword shifted right)
               (widths (mapcar (lambda (o) (or (uwidth o) 1024)) found)))
          (catch 'not-lanes
            (let ((*lane-field-memo* (make-hash-table :test 'eq)))
              (values (loop for k below 16
                            collect (or (perm-code (simp (lane-field e (* 8 k) 8 names nil)) names widths)
                                        (throw 'not-lanes nil)))
                      found)))))))

  ;; ---- the forms: tiles that gather bytes by a control, and their lane maps -------------------------------

  (defun perm-reads (x var)
    "the bits of VAR that X reads, as a mask, when X reads VAR only through bit fields at constant places;
     :ANY when it reads it another way"
    (cond ((eq x var) :any)
          ((atom x) 0)
          ((eq (car x) 'quote) 0)
          ((and (eq (car x) 'wrap) (eq (third x) var) (integerp (second x)))
           (1- (ash 1 (second x))))
          ((and (eq (car x) 'bit-field) (eq (second x) var))
           (if (and (integerp (third x)) (integerp (fourth x)))
               (ash (1- (ash 1 (fourth x))) (third x))
               :any))
          (t (let ((m 0))
               (dolist (y (cdr x) m)
                 (let ((r (perm-reads y var)))
                   (when (eq r :any) (return :any))
                   (setq m (logior m r))))))))

  (defun perm-moves-p (x data)
    "does X read DATA at a place that is not constant (a gather, not a fixed move): a bit field, an LDB or a
     shift of it at a place that X computes?"
    (and (consp x) (not (eq (car x) 'quote))
         (or (and (eq (car x) 'bit-field) (eq (second x) data) (not (integerp (third x))))
             (and (eq (car x) 'ldb) (eq (third x) data) (consp (second x)) (not (integerp (third (second x)))))
             (and (eq (car x) 'ash) (tree-has data (second x)) (not (integerp (third x))))
             (and (eq (car x) 'lane-le) (eq (third x) data) (not (integerp (fourth x))))
             (some (lambda (y) (perm-moves-p y data)) (cdr x)))))

  (defun perm-byte-value (b control v datas)
    "B, a result byte over CONTROL and DATAS, with CONTROL the integer V: read again (LANE-FIELD folds the
     fields of a constant) and simplified; nil when it cannot be read"
    (catch 'not-lanes
      (let ((*lane-field-memo* nil))
        (simp (lane-field (dag-subst v control b) 0 8 datas nil)))))

  (defun perm-subsets (mask)
    "every value whose set bits are set bits of MASK, from the lowest"
    (let ((out (list 0)))
      (dotimes (b 128 (sort out #'<))
        (when (logbitp b mask)
          (setq out (append out (mapcar (lambda (v) (logior v (ash 1 b))) out)))))))

  (defun perm-lane-tables (bytes datas control)
    "-> (codes firsts) of a gather form whose result bytes are BYTES (each simplified, LANE-FIELD), or nil
     when it is none: CODES, at 256 k + v, the code of result byte k with control byte k v (PERM-CODE over
     DATAS); FIRSTS, at 33 k + code, the lowest control byte that gives the code there, or nil. Result byte k
     must read the control only in bits of its byte k (at most 8 of them), DATAS only at places the control
     gives or at constant ones, and nothing else"
    (let ((codes (make-array 4096 :initial-element +perm-other+))
          (firsts (make-array 528 :initial-element nil)))
      (loop for k below 16 for b in bytes
            do (let ((m (perm-reads b control)))
                 (unless (and (integerp m) (= m (logand m (ash 255 (* 8 k)))))
                   (return-from perm-lane-tables nil))
                 (let ((mask (ash m (- (* 8 k)))))
                   (dolist (v (perm-subsets mask))
                     (let ((code (or (perm-code (perm-byte-value b control (ash v (* 8 k)) datas) datas) +perm-other+)))
                       (when (and (< code +perm-other+) (null (svref firsts (+ (* 33 k) code))))
                         (setf (svref firsts (+ (* 33 k) code)) v))
                       ;; each control byte whose read bits are V: V and bits the byte does not read
                       (dotimes (u 256)
                         (when (= (logand u mask) v)
                           (setf (svref codes (+ (* 256 k) u)) code))))))))
      (list codes firsts)))

  (defun perm-lane-fields (x)
    "X with each lane read by index, (lane-le w r i), as the bit field it is, (bit-field r (* w i) w)"
    (cond ((atom x) x)
          ((eq (car x) 'quote) x)
          ((and (eq (car x) 'lane-le) (integerp (second x)) (= (length x) 4))
           `(bit-field ,(perm-lane-fields (third x)) (* ,(second x) ,(perm-lane-fields (fourth x))) ,(second x)))
          (t (cons (car x) (mapcar #'perm-lane-fields (cdr x))))))

  (defun perm-body-byte (body k vecs)
    "result byte K of BODY over the vector operands VECS (LANE-FIELD); a lane map (a VMAP: A64's TBL) read
     at its lane, each lane parameter the bit field of its operand"
    (let ((p (vmap-parts body)))
      (if (and p (<= 8 (first p) 128) (= (mod 128 (first p)) 0) (= (length (second p)) (length (fourth p))))
          (let* ((w (first p)) (l (floor (* 8 k) w))
                 (e (sublis (mapcar (lambda (v a) (cons v `(bit-field ,a ,(* w l) ,w))) (second p) (fourth p))
                            (third p))))
            (lane-field (perm-lane-fields e) (- (* 8 k) (* w l)) 8 vecs nil))
          (lane-field (perm-lane-fields body) (* 8 k) 8 vecs nil))))

  (defun perm-tile-bytes (tl)
    "the 16 result bytes of tile TL's body, each simplified (PERM-BODY-BYTE over its vector parameters), or nil"
    (catch 'not-lanes
      (let ((*lane-field-memo* (make-hash-table :test 'eq))
            (vecs (loop for p in (getf tl :params) for k in (getf tl :okinds) when (eq k :v128) collect p)))
        (loop for k below 16 collect (simp (perm-body-byte (getf tl :body) k vecs))))))

  (defun perm-gather-form (tl)
    "-> ((tile datas control codes firsts)) of tile TL: the first of its :v128 parameters, from the last, by which
     it gathers the bytes of the one or two others (PERM-LANE-TABLES); nil when none"
    (let ((params (getf tl :params)))
      (when (and (atom (getf tl :op)) (eq (getf tl :rkind) :v128) (<= 2 (length params) 3)
                 (every (lambda (k) (eq k :v128)) (getf tl :okinds)) (not (getf tl :finite)) (not (getf tl :mem))
                 ;; a cheap test first: the body reads a parameter at a place that is not constant
                 (some (lambda (p) (perm-moves-p (getf tl :body) p)) params))
        (let ((bytes (perm-tile-bytes tl)))
          (when bytes
            (loop for c in (reverse params) for ds = (remove c params)
                  for tables = (and (some (lambda (b) (some (lambda (d) (perm-moves-p b d)) ds)) bytes)
                                    (perm-lane-tables bytes ds c))
                  when tables return (list (list* tl ds c tables))))))))

  (defvar *perm-gather-forms* nil "((tiles . ((tile datas control codes firsts) ...)) ...), <= 8 cached tile sets")

  (defun perm-uncounted (thunk)
    "THUNK's value, its steps not counted by the effort budget (core's EFFORT-CHECK): the permute caches are
     facts of the host's tiles, made once in a process (or in a worker) at their first use. Counted, all of
     their steps went to the one search that used them first, which then could go past its budget (A64's
     ccmp-imm-32 on x86-64, isel_a64x86auto_2); each search counts only its own steps"
    (let ((used *effort-used*))
      (prog1 (let ((*effort-limit* nil)) (funcall thunk))
        (setq *effort-used* used))))

  (defun perm-gather-forms (tiles)
    "((tile data-params control-param codes firsts) ...): the tiles of TILES that gather the bytes of their data
     operands by the bytes of a control, each with its lane tables (PERM-LANE-TABLES), in the order of TILES"
    (let* ((ct (canonical-tiles tiles))
           (hit (assoc ct *perm-gather-forms* :test #'eq)))
      (if hit (cdr hit)
          (let ((forms (perm-uncounted (lambda () (loop for tl in ct append (perm-gather-form tl))))))
            (setq *perm-gather-forms* (cons (cons ct forms) (if (>= (length *perm-gather-forms*) 8) (subseq *perm-gather-forms* 0 7) *perm-gather-forms*)))
            forms))))

  (defun perm-warm (tiles)
    "make the permute forms of TILES and their tables before the workers of a search start, not once in each"
    (perm-gather-forms tiles)
    (perm-move-candidates tiles (make-list 16 :initial-element +perm-zero+) 1)
    nil)

  (defun perm-bound-code (code binding)
    "CODE over a form's data operands as a code over the goal's: BINDING gives each data operand a goal operand's
     index or :ZERO"
    (if (>= code +perm-zero+)
        code
        (let ((o (nth (floor code 16) binding)))
          (cond ((null o) +perm-other+) ((eq o :zero) +perm-zero+) (t (+ (* 16 o) (mod code 16)))))))

  (defun perm-control (gf goal &optional (binding '(0 1)))
    "the 128-bit control that makes gather form GF give GOAL (codes, PERM-GOAL) with its data operands bound by
     BINDING: byte by byte the lowest value that gives it (its FIRSTS); nil when a byte has none"
    (let ((c 0))
      (loop for k below 16 for want in goal
            do (let ((hit nil))
                 (dotimes (code +perm-other+)
                   (let ((v (svref (fifth gf) (+ (* 33 k) code))))
                     (when (and v (or (null hit) (< v hit)) (eql (perm-bound-code code binding) want)) (setq hit v))))
                 (unless hit (return-from perm-control nil))
                 (setq c (logior c (ash hit (* 8 k))))))
      c))

  ;; ---- moves by an immediate or by none: each form's maps over its data operands -------------------------
  ;; A form with one or two :v128 data operands and at most one immediate of at most 8 bits (x86's PSHUFD,
  ;; PALIGNR, SHUFPS, PBLENDW, PUNPCKLBW, PSRLDQ; A64's EXT, ZIP1, UZP1, TRN1) moves bytes when, for a value of
  ;; the immediate, each result byte is a byte of a data operand or 0. Its maps come from its body as the
  ;; gathers' do: result byte k read on symbols, the immediate's bits that it reads put in, each value
  ;; simplified (PERM-MOVE-MAPS). A body that reads the immediate other than by constant bit fields (a
  ;; shift by 8 times it: PALIGNR) is read again for each value of the immediate. A goal is then looked up
  ;; with each binding of the form's data operands to the goal's operands or to 0 (PERM-MOVE-CANDIDATES);
  ;; the cheapest candidate by the cost model wins against the gathers. A move taken so is a local choice
  ;; (NOTE-LOCAL-CHOICE, tile.lisp): COVER covers the write again without moves and keeps the cheaper whole.

  (defun perm-fold (x)
    "X with each subexpression of integers in the operations of a count or a test computed (SIMP leaves
     (if (> 3 15) 16 3) as it is)"
    (if (or (atom x) (eq (car x) 'quote) (eq (car x) 'lambda))
        x
        (let* ((args (mapcar #'perm-fold (cdr x)))
               (all (every #'integerp args)))
          (cond ((and (eq (car x) 'if) (= (length args) 3) (member (first args) '(t nil)))
                 (if (first args) (second args) (third args)))
                ((and (eq (car x) 'and) (member nil args)) nil)
                ((and (eq (car x) 'and) (every (lambda (a) (eq a t)) args)) t)
                ((and (eq (car x) 'or) (member t args)) t)
                ((and (eq (car x) 'or) (every #'null args)) nil)
                ((and (eq (car x) 'not) (member (first args) '(t nil))) (not (first args)))
                ((and all (member (car x) '(+ - 1- 1+ * ash logand logior logxor min max)))
                 (apply (symbol-function (car x)) args))
                ((and all (member (car x) '(> < = >= <= /=)))
                 (apply (symbol-function (car x)) args))
                ((and all (eq (car x) 'bit-field) (= (length args) 3))
                 (ldb (byte (third args) (second args)) (first args)))
                ((and all (eq (car x) 'wrap) (= (length args) 2))
                 (ldb (byte (first args) 0) (second args)))
                (t (cons (car x) args))))))

  (defun perm-split-counts (x imm)
    "X with each shift by a count that a few bits of the immediate IMM give, (ash y n), as the choice among
     the shifts by each value of those bits: (if (and (= (bit-field imm p 1) b) ...) (ash y c) ...), so
     that LANE-FIELD reads it (PSHUFD's dword k is SRC shifted down by 32 times two bits of the immediate)"
    (cond ((or (atom x) (eq (car x) 'quote)) x)
          ((and (eq (car x) 'ash) (not (integerp (third x))) (tree-has imm (third x)))
           (let ((m (perm-reads (third x) imm))
                 (y (perm-split-counts (second x) imm)))
             (if (and (integerp m) (<= (logcount m) 4))
                 (let ((bits (loop for b below 8 when (logbitp b m) collect b)))
                   (reduce (lambda (a rest)
                             (let ((n (perm-fold (dag-subst a imm (third x)))))
                               (if (and rest (integerp n))
                                   `(if (and ,@(mapcar (lambda (b) `(= (bit-field ,imm ,b 1) ,(ldb (byte 1 b) a))) bits))
                                        (ash ,y ,n) ,rest)
                                   (if (integerp n) `(ash ,y ,n) (return-from perm-split-counts x)))))
                           (perm-subsets m) :from-end t :initial-value nil))
                 (list 'ash y (third x)))))
          (t (cons (car x) (mapcar (lambda (y) (perm-split-counts y imm)) (cdr x))))))

  (defun perm-move-shape (tl)
    "-> data parameters and the immediate's (name . width) or nil, when tile TL may move bytes: a :v128 result
     of one or two :v128 operands and at most one immediate of at most 8 bits; else nil"
    (let ((ok (getf tl :okinds)))
      (when (and (atom (getf tl :op)) (eq (getf tl :rkind) :v128) (not (getf tl :mem)) (not (getf tl :finite))
                 (every (lambda (k) (or (eq k :v128) (and (consp k) (eq (car k) :imm) (<= (second k) 8)))) ok)
                 (<= 1 (count :v128 ok) 2) (<= (count-if #'consp ok) 1))
        (values (loop for p in (getf tl :params) for k in ok when (eq k :v128) collect p)
                (loop for p in (getf tl :params) for k in ok when (consp k) return (cons p (second k)))))))

  (defun perm-move-maps (tl)
    "-> ((imm . map) ...) of tile TL, MAP a vector of 16 codes (PERM-CODE), one for each map it gives
     with its lowest immediate (0 for a form with none); nil when none"
    (multiple-value-bind (datas imm) (perm-move-shape tl)
      (when datas
        (let* ((body (if imm (perm-split-counts (getf tl :body) (car imm)) (getf tl :body)))
               (n (if imm (ash 1 (cdr imm)) 1))
               (sym (catch 'not-lanes
                      (let ((*lane-field-memo* (make-hash-table :test 'eq)))
                        (loop for k below 16
                              collect (simp (perm-body-byte-imm body k datas (and imm (list imm))))))))
               (masks (and sym imm (mapcar (lambda (b) (perm-reads b (car imm))) sym)))
               (seen (make-hash-table :test 'equal))
               (out nil))
          ;; no immediate, or one read by constant bit fields: each byte's codes for its read bits
          (cond ((and sym (or (null imm) (every #'integerp masks)))
                 (let ((rows (loop for b in sym for k from 0
                                   collect (let ((m (if imm (nth k masks) 0)) (row (make-hash-table)))
                                             (dolist (a (perm-subsets m) (cons m row))
                                               (setf (gethash a row)
                                                     (perm-code (if imm (perm-move-value b (car imm) a datas) b)
                                                                     datas)))))))
                   (dotimes (v n)
                     (let ((map (loop for r in rows
                                      for c = (gethash (logand v (car r)) (cdr r))
                                      while c collect c)))
                       (when (= (length map) 16)
                         (perm-move-keep map v seen (lambda (x) (push x out))))))))
                ;; an immediate read another way: the body read again for each value
                ;; (a form that moves no bytes with the immediate 0 is taken for none: MPSADBW)
                ((and imm (some (lambda (d) (perm-moves-p body d)) datas) (perm-move-at body (car imm) 0 datas))
                 (dotimes (v n)
                   (let ((map (perm-move-at body (car imm) v datas)))
                     (when map
                       (perm-move-keep map v seen (lambda (x) (push x out))))))))
          (nreverse out)))))

  (defun perm-move-keep (map v seen keep)
    "call KEEP with (V . MAP) when MAP is new in SEEN"
    (unless (gethash map seen)
      (setf (gethash map seen) t)
      (funcall keep (cons v map))))

  (defun perm-move-at (body imm v datas)
    "the map (16 codes, PERM-CODE) of BODY with its immediate IMM the integer V, read whole; nil when a
     byte is no byte of DATAS and not 0"
    (catch 'not-lanes
      (let ((*lane-field-memo* (make-hash-table :test 'eq))
            (b (simp (perm-fold (dag-subst v imm body)))))
        (loop for k below 16
              for c = (perm-code (simp (perm-body-byte b k datas)) datas)
              unless c do (return nil)
              collect c))))

  (defun perm-body-byte-imm (body k vecs imms)
    "result byte K of BODY over VECS and the immediates IMMS ((name . width) ...), as PERM-BODY-BYTE"
    (let ((p (vmap-parts body)))
      (if (and p (<= 8 (first p) 128) (= (mod 128 (first p)) 0) (= (length (second p)) (length (fourth p))))
          (let* ((w (first p)) (l (floor (* 8 k) w))
                 (e (sublis (mapcar (lambda (v a) (cons v (if (assoc a imms) a `(bit-field ,a ,(* w l) ,w))))
                                    (second p) (fourth p))
                            (third p))))
            (lane-field (perm-lane-fields e) (- (* 8 k) (* w l)) 8 vecs imms))
          (lane-field (perm-lane-fields body) (* 8 k) 8 vecs imms))))

  (defun perm-move-value (b imm v datas)
    "B, a result byte over DATAS and the immediate IMM, with IMM the integer V, read again and simplified"
    (catch 'not-lanes
      (let ((*lane-field-memo* nil))
        (simp (lane-field (perm-fold (dag-subst v imm b)) 0 8 datas nil)))))

  (defun perm-move-forms (tiles)
    "((tile datas imm-param maps) ...): the tiles of TILES that move bytes (PERM-MOVE-MAPS), in their order"
    (loop for tl in tiles
          for maps = (perm-move-maps tl)
          when maps collect (multiple-value-bind (datas imm) (perm-move-shape tl)
                              (list tl datas (car imm) maps))))

  (defun perm-bindings (nd nops)
    "every binding of ND data operands to the NOPS goal operands (0 .. NOPS - 1) or :ZERO, each goal operand
     taken at least once"
    (let ((out (list nil)))
      (dotimes (i nd)
        (setq out (loop for b in out append (loop for x in (cons :zero (loop for o below nops collect o))
                                                  collect (append b (list x))))))
      (remove-if-not (lambda (b) (loop for o below nops always (member o b))) out)))

  (defvar *perm-move-index* nil
    "((tiles . #(index1 index2)) ...): <= 8 cached tile sets; goal codes -> ((form binding imm) ...)")

  (defun perm-move-candidates (tiles goal nops)
    "((form binding imm) ...): the moves of TILES that give GOAL (codes, PERM-GOAL) from NOPS operands"
    (let* ((ct (canonical-tiles tiles))
           (hit (assoc ct *perm-move-index* :test #'eq))
           (ix (if hit (cdr hit)
                   (let ((ix (vector (make-hash-table :test 'equal) (make-hash-table :test 'equal))))
                     (dolist (f (perm-uncounted (lambda () (perm-move-forms ct))))
                       (dolist (n '(1 2))
                         (dolist (b (perm-bindings (length (second f)) n))
                           (dolist (vm (fourth f))
                             (let* ((key (mapcar (lambda (c) (perm-bound-code c b)) (cdr vm))) (h (svref ix (1- n))) (old (gethash key h)))
                               (unless (and old (eq (first (first old)) f) (equal (second (first old)) b))
                                 (setf (gethash key h) (cons (list f b (car vm)) old))))))))
                     (dotimes (i 2) (maphash (lambda (k v) (setf (gethash k (svref ix i)) (nreverse v))) (svref ix i)))
                     (setq *perm-move-index* (cons (cons ct ix) (if (>= (length *perm-move-index*) 8) (subseq *perm-move-index* 0 7) *perm-move-index*)))
                     ix))))
      (gethash goal (svref ix (1- nops)))))

  ;; ---- the plans ------------------------------------------------------------------------------------------
  ;; MAPS is ((value . goal) ...): the goal for each value of a count N, or one with no count (N nil). OPERAND is
  ;; a function of a goal operand's index or :ZERO -> (cost plan), or (nil).

  (defun perm-cover-operand (ops leaves memo)
    "the OPERAND of a goal over OPS: each covered once, at its first use"
    (let ((got nil))
      (lambda (o)
        (or (cdr (assoc o got))
            (let ((cp (multiple-value-list (cover (if (eq o :zero) 0 (nth o ops)) :v128 leaves memo))))
              (push (cons o cp) got)
              cp)))))

  (defun perm-cheapest (tl datas binding operand others best)
    "BEST, (cost plan) or nil, or the plan of tile TL when it is cheaper: its parameters in DATAS the operands that
     BINDING names, its other one each of OTHERS, ((cost plan) ...)"
    (dolist (other others best)
      (let ((args (loop for p in (getf tl :params)
                        collect (let ((i (position p datas))) (if i (funcall operand (nth i binding)) other)))))
        (when (every #'first args)
          (let* ((cand (list* :op (getf tl :op) :v128 (getf tl :okinds) (mapcar #'second args)))
                 (cost (if *plan-cost*
                           (funcall *plan-cost* cand :v128)
                           (reduce #'+ (mapcar #'first args) :initial-value (funcall *tile-cost* (getf tl :op) :v128)))))
            (when (or (null best) (< cost (first best))) (setq best (list cost cand))))))))

  (defun perm-best-gather (tiles nops operand controls)
    "-> (cost plan) of the cheapest gather form of TILES, CONTROLS of a form and a binding of its data operands
     -> the controls' ((cost plan) ...); nil when none"
    (let ((best nil))
      (dolist (gf (perm-gather-forms tiles) best)
        (dolist (b (perm-bindings (length (second gf)) nops))
          (setq best (perm-cheapest (first gf) (second gf) b operand (funcall controls gf b) best))))))

  (defun perm-best-move (tiles maps nops operand n)
    "-> (cost plan) of the cheapest move of TILES that gives each of MAPS, its immediate the choice on N; nil when
     none (PERM-MOVE-CANDIDATES)"
    (let ((best nil))
      (dolist (c (perm-move-candidates tiles (cdr (first maps)) nops) best)
        (destructuring-bind (f b imm) c
          (declare (ignore imm))
          (let ((imms (loop for (v . goal) in maps
                            collect (cons v (third (find-if (lambda (x) (and (eq (first x) f) (equal (second x) b)))
                                                            (perm-move-candidates tiles goal nops)))))))
            (when (every #'cdr imms)
              (setq best (perm-cheapest (first f) (second f) b operand
                                        (list (list 0 (list :leaf (choice-by-value n imms)))) best))))))))

  (defun perm-best (tiles maps nops operand &optional n controls)
    "-> cost and plan of the cheaper of the gathers and the moves of TILES that give MAPS from NOPS operands; a gather
     on a tie. CONTROLS: PERM-BEST-GATHER's, for a count in a register; without it each control is a constant, or
     the choice on N among constants"
    (let ((gather (perm-best-gather
                   tiles nops operand
                   (or controls
                       (lambda (gf b)
                         (let ((cs (loop for (v . goal) in maps collect (cons v (perm-control gf goal b)))))
                           (when (every #'cdr cs)
                             (let ((c (choice-by-value n cs)))
                               (list (list (if *leaf-cost* (funcall *leaf-cost* c :v128) 0) (list :leaf c))))))))))
          (move (and (null controls) (not (local-choice-off-p :perm-move)) (perm-best-move tiles maps nops operand n))))
      (cond ((and move (or (null gather) (< (first move) (first gather))))
             (note-local-choice :perm-move (second move))
             (values (first move) (second move)))
            (t (values (first gather) (second gather))))))

  (defun perm-plan (tiles plan map)
    "PLAN's value through the cheapest gather form or move of TILES that gives MAP (each byte's source, or nil for
     0); nil when none"
    (second (multiple-value-list
             (perm-best tiles (list (cons nil (mapcar (lambda (j) (or j +perm-zero+)) map))) 1
                        (lambda (o) (if (eq o :zero)
                                        (multiple-value-list (cover 0 :v128 nil (make-hash-table :test 'equal)))
                                        (list 0 plan)))))))

  (defun perm-find-count (expr skip-p match-p)
    "the unique subexpression of EXPR (DAG walk) satisfying MATCH-P, skipping SKIP-P; nil if 0 or >1"
    (let ((found nil) (seen (make-hash-table :test 'eq)))
      (labels ((walk (x)
                 (cond ((or (cdr found) (funcall skip-p x)) nil)
                       ((and (consp x) (gethash x seen)) nil)
                       (t (when (consp x) (setf (gethash x seen) t))
                          (cond ((and (not (eq x expr)) (funcall match-p x)) (pushnew x found :test #'equal))
                                ((consp x) (mapc #'walk (cdr x))))))))
        (walk expr))
      (and (= (length found) 1) (first found))))

  (defun perm-static-count (expr)
    "the one subexpression of EXPR known at translation, not a constant, of at most 32 values, or nil"
    (perm-find-count expr
                     (lambda (x) (or (numberp x) (member x '(t nil)) (keywordp x)
                                     (and (consp x) (or (eq (car x) 'quote) (keywordp (car x))))))
                     (lambda (x) (and (static-p x) (free-symbols-p x)
                                      (multiple-value-bind (lo hi) (const-range x) (and lo (< lo hi) (<= (- hi lo) 31)))))))

  (defun perm-dynamic-count (expr)
    "the one dynamic subexpression of EXPR (not static, not EXPR itself) whose value lies in 0..31, or nil"
    (perm-find-count expr
                     (lambda (x) (or (atom x) (eq (car x) 'quote)))
                     (lambda (x) (and (not (static-p x))
                                      (multiple-value-bind (lo hi) (const-range x) (and lo (>= lo 0) (<= hi 31)))))))

  (defun perm-maps-by-count (expr n)
    "-> ((value . goal) ...) of EXPR for each value of N (its CONST-RANGE) and the one or two operands they share,
     or nil when a value gives no gather of those; kept while a search runs (PERM-MEMO)"
    (values-list (perm-memo (list :maps expr n)
                            (lambda () (multiple-value-list (perm-maps-by-count-1 expr n))))))

  (defun perm-maps-by-count-1 (expr n)
    "PERM-MAPS-BY-COUNT, without the memo: nil at the first value that gives no gather of the operands"
    (let ((ops nil))
      (multiple-value-bind (lo hi) (const-range n)
        (let ((maps (loop for v from lo to hi
                          collect (let ((x (simp (perm-fold (dag-subst v n expr :test #'equal)))))
                                    (multiple-value-bind (goal found)
                                        (if (eql x 0) (values (make-list 16 :initial-element +perm-zero+) nil) (perm-goal x))
                                      (dolist (o found) (unless (member o ops :test #'equal) (setq ops (append ops (list o)))))
                                      (when (or (null goal) (> (length ops) 2)) (return-from perm-maps-by-count-1 nil))
                                      (let ((binding (mapcar (lambda (o) (position o ops :test #'equal)) found)))
                                        (cons v (mapcar (lambda (c) (perm-bound-code c binding)) goal))))))))
          (and ops (values maps ops))))))

  (defun perm-count-byte (n)
    "-> a byte of a value, and N, a count, as a function of S, that byte, when N reads no other; else nil: the bit
     fields of one register, all in one byte of it (those of a negation cut to the bits that it keeps), or the low
     bits of any value. Of a vector register also that function mapped over its lanes, and the byte's place there"
    (let* ((n (simp (perm-lane-fields n))) (r nil) (q nil)
           (x (and (eq (car n) 'wrap) (consp (third n)) (eq (car (third n)) '-) (null (cddr (third n))) (second (third n))))
           (n (if (consp x) `(wrap ,(second n) (- (bit-field ,x 0 ,(second n)))) n)))
      (labels ((walk (x)
                 (cond ((atom x) x)
                       ((and (eq (car x) 'bit-field) (consp (second x)) (integerp (third x)) (integerp (fourth x)))
                        ;; a field of a lane, (ash r -96) or a field itself, is the register's own
                        (loop for y = (second x) for field = (eq (car y) 'bit-field)
                              while (and (or field (eq (car y) 'ash)) (integerp (third y)) (or field (<= (third y) 0)) (consp (second y)))
                              do (setq x (list 'bit-field (second y) (+ (third x) (if field (third y) (- (third y))))
                                               (if field (min (fourth x) (- (fourth y) (third x))) (fourth x)))))
                        (let ((at (floor (third x) 8)))
                          (when (or (and r (not (equal r (second x)))) (and q (/= q at)) (> (+ (mod (third x) 8) (fourth x)) 8))
                            (return-from perm-count-byte nil))
                          (setq r (second x) q at)
                          `(bit-field s ,(mod (third x) 8) ,(fourth x))))
                       ((keywordp (car x)) (return-from perm-count-byte nil))
                       (t (cons (car x) (mapcar #'walk (cdr x)))))))
        (let ((low (or (and (eq (car n) 'wrap) (third n))
                       (and (eq (car n) 'logand) (integerp (third n)) (<= 0 (third n) 255) (second n)))))
          (if (and low (not (tree-has 'bit-field low)))
              (values (simp `(wrap 8 ,low)) (if (eq (car n) 'wrap) `(wrap ,(second n) s) `(logand s ,(third n))))
              (let ((f (let ((f (walk n))) (if (equal f `(wrap ,(second n) (- (bit-field s 0 ,(second n))))) `(wrap ,(second n) (- s)) f))))
                (and r (values (simp `(bit-field ,r ,(* 8 q) 8)) f
                               (and (eql (uwidth r) 128) `(vmap 8 (lambda (s) ,f) ,r)) q))))))))

  (defun perm-count-controls (tiles n maps leaves memo)
    "PERM-BEST's CONTROLS for a count N in a register: byte k of the control is a k + b + c u modulo 256, or that
     modulo 16, with A and C 1 or -1 and u the count, or the byte that holds it, its other bits any (a form that
     reads only the control's low bits needs no mask): for each C and modulus the first A and B whose control
     gives every map by the form's tables. U splatted is covered apart: N; that byte; N as a lane map's byte"
    (multiple-value-bind (byte f mapped at) (perm-count-byte n)
      (let ((ways (append (list (list* maps (multiple-value-list (cover `(vsplat 8 ,n) :v128 leaves memo))))
                          (and mapped
                               (list (list* maps (multiple-value-list
                                                  (perm-best tiles (list (cons nil (make-list 16 :initial-element at))) 1
                                                             (perm-cover-operand (list mapped) leaves memo))))))
                          (and byte
                               (let ((fn (eval `(function (lambda (s) ,f)))))
                                 (list (list* (loop for u below 256 for m = (assoc (funcall fn u) maps)
                                                    collect (cons u (or (cdr m) (list nil))))
                                              (multiple-value-list (cover `(vsplat 8 ,byte) :v128 leaves memo)))))))))
        (lambda (gf binding)
          (let ((out nil))
            (loop for (maps cost plan) in ways
                  when cost
                    do (dolist (c '(1 -1))
                         (dolist (m '(255 15))
                           (block found
                             (dolist (a '(1 -1))
                               (dotimes (b 256)
                                 (when (loop for (v . goal) in maps
                                             always (loop for k below 16 for want in goal
                                                          always (eql want (perm-bound-code
                                                                            (svref (fourth gf) (+ (* 256 k) (logand (+ (* a k) b (* c v)) m)))
                                                                            binding))))
                                   (let ((sum `(wrap 8 (,(if (= c 1) '+ '-) i s))))
                                     (multiple-value-bind (p pc)
                                         (vec-whole-plan `(vmap 8 (lambda (i s) ,(if (= m 15) `(logand ,sum 15) sum))
                                                                ,(loop for k below 16 sum (ash (logand (+ (* a k) b) 255) (* 8 k)))
                                                                (:reg %count))
                                                         (list (cons '(:reg %count) plan)))
                                       (when p (push (list (+ cost pc) p) out))))
                                   (return-from found))))))))
            out)))))

  (defun perm-best-of (tiles maps ops n dynamic leaves memo)
    "PERM-BEST of MAPS over OPS, covered; of two operands also as the logior of each one's own gather (the other's
     bytes 0), when that is cheaper. DYNAMIC: the count N is in a register. A gather of two operands is a local choice
     (NOTE-LOCAL-CHOICE): cheaper here, it may compute again what the rest of the write holds in another register"
    (when (and (cdr ops) (local-choice-off-p :perm-two)) (return-from perm-best-of (values nil nil)))
    (flet ((best (maps ops)
             (multiple-value-list
              (perm-best tiles maps (length ops) (perm-cover-operand ops leaves memo) n
                         (and dynamic (perm-count-controls tiles n maps leaves memo))))))
      (let* ((whole (best maps ops))
             (halves (and (cdr ops)
                          (loop for o in ops for i from 0
                                collect (best (loop for (v . goal) in maps
                                                    collect (cons v (mapcar (lambda (c) (if (eql (floor c 16) i) (mod c 16) +perm-zero+)) goal)))
                                              (list o))))))
        (when (and halves (every #'first halves))
          (multiple-value-bind (plan c)
              (vec-whole-plan '(logior (:reg %half0) (:reg %half1))
                              (list (cons '(:reg %half0) (second (first halves))) (cons '(:reg %half1) (second (second halves)))))
            (let ((cost (and plan (if *plan-cost* (funcall *plan-cost* plan :v128) (+ c (first (first halves)) (first (second halves)))))))
              (when (and cost (or (null (first whole)) (< cost (first whole)))) (setq whole (list cost plan))))))
        (when (and (cdr ops) (second whole)) (note-local-choice :perm-two (second whole)))
        (values (first whole) (second whole)))))

  (defun perm-cover (tiles expr kind leaves memo)
    "-> cost and plan of EXPR, a byte gather of one or two values by a map known at translation, by one for each
     value of a count known then, or by a count in a register, as gather forms or moves of TILES; nil otherwise"
    (when (and (eq kind :v128) (consp expr) (member (car expr) '(bswap dpb logior ash ldb bit-field rotl wrap vsplat if)))
      (let ((*perm-opaque-memo* (perm-opaque-memo memo)))
        (flet ((by-count (n dynamic)
                 (when n
                   (multiple-value-bind (maps ops) (perm-maps-by-count expr n)
                     (when maps (return-from perm-cover (perm-best-of tiles maps ops n dynamic leaves memo)))))))
          (by-count (perm-static-count expr) nil)
          (multiple-value-bind (goal ops) (perm-goal expr)
            (cond ((and goal (not (loop for c in goal for k from 0 always (eql c k))))
                   (perm-best-of tiles (list (cons nil goal)) ops nil nil leaves memo))
                  ;; a count in a register in 0..31 (a rotate or a shift by bytes)
                  (t (by-count (perm-dynamic-count expr) t) nil)))))))

  (defun perm-gather-bytes (tiles src bytes leaves memo)
    "-> cost and plan covering 128-bit SRC with its 16 LE bytes ordered by BYTES; nil when uncovered"
    (if (loop for j in bytes for i from 0 always (eql j i))
        (cover src :v128 leaves memo)
        (perm-best tiles (list (cons nil bytes)) 1 (perm-cover-operand (list src) leaves memo))))

  ;; ---- lane maps that move whole lanes: their bytes --------------------------------------------------

  (defun perm-lane-source (x l v w)
    "the source of lane V (a number) of a lane map of width W whose lane index is L, X its body with its
     LETs put in: (R . k), lane K of R (R not reading L), when X there is that lane (a choice on the index
     taken where its test is known at lane V); :zero for 0; nil for anything else"
    (flet ((value (e)
             (let ((y (subst v l e)))
               (and (not (free-symbols-p y)) (plain-calls-p y) (let ((r (eval y))) (and (integerp r) r)))))
           ;; a register read, (:rf vreg rn) ...: a value computed from fields (an immediate) is no register,
           ;; and its map is no gather
           (reg-p (r) (and (consp r) (keywordp (car r)))))
      (cond ((eql x 0) :zero)
            ((atom x) nil)
            ((and (eq (car x) 'wrap) (= (length x) 3) (eql (second x) w))
             (let* ((y (third x)) (big (and (consp y) (eq (car y) 'lane-le) (= (length y) 4) (integerp (second y)) (second y))))
               (cond ((and (consp y) (eq (car y) 'ash) (= (length y) 3) (reg-p (second y)))
                      ;; SIMP's spelling of lane k: (wrap w (ash R -kw))
                      (let ((s (value (third y))))
                        (and s (<= s 0) (= (mod s w) 0) (< (- s) 128) (cons (second y) (floor (- s) w)))))
                     ((reg-p y) (cons y 0))
                     ;; the low bits of a wider lane (VMX's packs modulo)
                     ((and big (> big w) (= (mod big w) 0))
                      (perm-lane-source `(lane-le ,w ,(third y) (* ,(floor big w) ,(fourth y))) l v w))
                     (t (perm-lane-source y l v w)))))
            ((and (eq (car x) 'lane-le) (= (length x) 4) (eql (second x) w) (reg-p (third x)))
             (let ((k (value (fourth x))))
               (cond ((null k) nil)
                     ((and (>= k 0) (< k (floor 128 w))) (cons (third x) k))
                     ;; past a register of at most 128 bits: 0 (the lanes a 64-bit form's map leaves past
                     ;; its half, as A64's UZP1 with Q 0 reads them)
                     ((and (>= k (floor 128 w)) (let ((u (uwidth (third x)))) (and u (<= u 128)))) :zero)
                     (t nil))))
            ((and (eq (car x) 'if) (= (length x) 4))
             (let ((y (subst v l (second x))))
               (and (or (member y '(t nil)) (and (consp y) (not (free-symbols-p y)) (plain-calls-p y)))
                    (perm-lane-source (if (eval y) (third x) (fourth x)) l v w))))
            (t nil))))

  (defun perm-lane-sources (body l w index &optional normal)
    "the source of each lane of a lane map of width W, BODY of L, the lane of the constant INDEX there
     (PERM-LANE-SOURCE), or nil when a lane has none, or when they read more than two registers; NORMAL: BODY's
     LETs are already put in (LANE-NORMAL)"
    (let ((body (if normal body (lane-normal body))) (regs nil))
      (loop for k below (floor 128 w)
            for s = (perm-lane-source body l (ldb (byte w (* w k)) index) w)
            unless s return nil
            do (when (consp s) (pushnew (car s) regs :test #'equal))
               (when (> (length regs) 2) (return nil))
            collect s)))

  (defun perm-lane-gather-bytes (expr)
    "EXPR, a lane map over one constant vector, as a rule the lanes' indexes (from the bottom, or from the top as
     VMX's), each of whose lanes is a whole lane of one of at most two registers at an index the lane's own
     computes, or 0 (A64's UZP1, ZIP1, TRN1 ..., VMX's merges and packs, of any element size; a choice on the index
     is taken where the index makes its test known: the branch not taken, whose read may be out of its register
     there, is not read) -> the same value as its bytes moved, (logior (ash (wrap 8 (ash R (- 8j))) 8k) ...), which the host's byte gathers
     take (PERM-COVER); (wrap 128 R) for one that moves nothing; nil otherwise, or when the map does not read its index"
    (let ((p (vmap-parts expr)))
      (when (and p (member (first p) '(8 16 32 64)) (= (length (second p)) 1) (= (length (fourth p)) 1)
                 (integerp (first (fourth p))) (mentions-p (third p) (second p)))
        (let* ((w (first p)) (bw (floor w 8))
               (sources (perm-lane-sources (third p) (first (second p)) w (first (fourth p)))))
          (when (and sources (some #'consp sources))
            (let ((r (car (find-if #'consp sources))))
              (if (loop for s in sources for k from 0 always (equal s (cons r k)))
                  (list 'wrap 128 r)
                  (let ((terms (loop for s in sources for v from 0
                                     when (consp s)
                                       append (loop for j below bw
                                                    collect `(ash (wrap 8 (ash ,(car s) ,(- (* 8 (+ (* (cdr s) bw) j)))))
                                                                  ,(* 8 (+ (* v bw) j)))))))
                    (if (cdr terms) (cons 'logior terms) (first terms))))))))))

  (defun perm-lane-sources-still-p (sources)
    "do SOURCES (PERM-LANE-SOURCES) move no lane: each lane lane k of one register (the identity), or every lane
     one lane of one register (a splat)?"
    (let ((regs (remove-duplicates (mapcar #'car (remove-if-not #'consp sources)) :test #'equal)))
      (and (= (length regs) 1) (every #'consp sources)
           (or (loop for s in sources for k from 0 always (eql (cdr s) k))
               (every (lambda (s) (eql (cdr s) (cdr (first sources)))) sources)))))

  (defun perm-lane-gather-hoist (expr)
    "EXPR, a lane map of the lanes' indexes (as PERM-LANE-GATHER-BYTES) whose body computes its lane from
     values each of which is a lane gather (A64's pairwise ADDP, SMAXP, FADDP ...: elements 2e and 2e + 1 of
     Vm:Vn) -> the same map over those gathers, each its own lane map, the body a lane map of them; nil when
     the body reads the index other than through such gathers, or more than three, or when none of them moves
     lanes (each lane the same lane of one register, the identity, or one lane in every lane, a splat: A64's
     lane maps and by-element forms, which the lane covers take as they are)"
    (let ((p (vmap-parts expr)))
      (when (and p (member (first p) '(8 16 32 64)) (= (length (second p)) 1) (= (length (fourth p)) 1)
                 (eq (iota-p (first (fourth p)) (first p)) :le) (mentions-p (third p) (second p)))
        (let* ((w (first p)) (l (first (second p))) (iota (first (fourth p)))
               (body (lane-normal (third p))) (found nil) (n 0) (moves nil))
          (labels ((gather-p (x)
                     ;; a gather's top is a choice or a lane read (its LETs are already in: BODY's); one that
                     ;; moves lanes (not the identity, not a splat) noted
                     (let ((s (and (consp x) (member (car x) '(if lane-le wrap)) (perm-lane-sources x l w iota t))))
                       (when (and s (not (perm-lane-sources-still-p s)))
                         (setq moves t))
                       s))
                   (walk (x)
                     (cond ((not (mentions-p x (list l))) x)
                           ((and (not (eq x body)) (gather-p x))
                            (let ((hit (assoc x found :test #'equal)))
                              (if hit
                                  (cdr hit)
                                  (let ((g (intern (format nil "%G~D" (incf n)) :isel)))
                                    (push (cons x g) found)
                                    g))))
                           ((atom x) x)
                           ((eq (car x) 'quote) x)
                           (t (cons (car x) (mapcar #'walk (cdr x)))))))
            (let ((new (walk body)))
              (when (and found moves (<= (length found) 3) (not (mentions-p new (list l))))
                (let ((gs (reverse found)))
                  `(vmap ,w (lambda ,(mapcar #'cdr gs) ,new)
                         ,@(mapcar (lambda (g) `(vmap ,w (lambda (,l) (wrap ,w ,(car g))) ,iota)) gs)))))))))))
