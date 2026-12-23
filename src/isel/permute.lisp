;;;; permute.lisp - lane moves of any host (byte gathers by a control), read from its own tiles' semantics.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A 128-bit value each of whose bytes is a byte of one other value or 0, by a map known when the guest
;;;; instruction is translated (a byte swap, a rotate or a shift by whole bytes), is a permute: the GOAL is
;;;; that map (PERM-GOAL, PERM-GOAL2). The host's forms that do one are not named. They are the :v128 tiles
;;;; whose body, read lane by lane on symbols (LANE-FIELD), gives each result byte k as a function of byte k
;;;; of a CONTROL operand and of bytes of a DATA operand at positions that the control gives (x86's PSHUFB
;;;; and VPERMB, A64's TBL, the SPU's SHUFB on one table): PERM-GATHER-FORMS.
;;;;
;;;; The LANE MAP of such a form comes from its body by symbolic evaluation, not from a table: result byte k
;;;; is one small expression E_k (the body's bits 8k .. 8k + 7). The bits of the control that E_k reads
;;;; are its constant bit fields (PSHUFB: bits 0 to 3 and 7, so 32 cases, not 256). E_k with each value of
;;;; those bits put in, simplified (SIMP), is a data byte, 0 or neither. That gives the code of each control
;;;; byte and the lowest control byte for each code (PERM-LANE-TABLES). The control for a goal is then found
;;;; byte by byte (PERM-CONTROL), priced as a constant leaf, and the cheapest form wins by the cost model of
;;;; the build (*PLAN-COST*, else *TILE-COST* and *LEAF-COST*). Each plan goes on to the proofs and samples
;;;; of the pair, as every covering does.
;;;;
;;;; A map that depends on a count known at translation is one map per value of the count, and the control a
;;;; choice among their controls (PERM-STATIC-PLAN). A map that depends on a count in a register gets a
;;;; control computed from the count (PERM-DYNAMIC-PLAN): byte k of it is (k * a + b + s * n) modulo 256, or
;;;; that modulo 16, an iota vector plus or less the count splatted. Every value of the count is checked
;;;; against the form's lane tables. A gather of two values is the OR of the gather of each, the other's
;;;; bytes 0 (PERM-SPLIT-COVER).
;;;;
;;;; This replaces the x86 host's gather tables of #1736 (x86vec.lisp, gen/x86tiles.lisp): the tables are
;;;; now cheap enough to make in each process, at the first use, for any host's tiles.

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(perm-goal perm-goal2 perm-gather-forms perm-control perm-cover perm-split-cover perm-plan perm-warm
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

  (defun perm-goal-bytes (expr n)
    "-> the 16 source bytes of EXPR, each (i . j) (byte j of operand i) or nil (a byte 0), and its N opaque
     operands, when EXPR reads exactly N opaque operands and each byte is one of theirs or 0; else nil"
    (let* ((memo (or *perm-opaque-memo* (make-hash-table :test 'eq)))
           (found (perm-opaque-operands expr memo)))
      (when (and (listp found) (= (length found) n)
                 (notany (lambda (o) (and (consp o) (eq (car o) 'sext))) found))
        (let* ((pairs (loop for o in found for i from 0 collect (cons o (perm-opaque-name i))))
               (e (perm-opaque-form expr pairs memo))
               (ops (mapcar #'cdr pairs)))
          (catch 'not-lanes
            (let ((*lane-field-memo* (make-hash-table :test 'eq)) (map nil)
                  ;; an operand's bits from its width up are 0 (a quadword shifted right)
                  (us (mapcar (lambda (p) (uwidth (car p))) pairs)))
              (dotimes (k 16)
                (let* ((b (perm-byte (simp (lane-field e (* 8 k) 8 ops nil)) (mapcar #'cons ops us)))
                       (i (and (consp b) (eq (car b) 'bit-field) (position (second b) ops))))
                  (cond ((eql b 0) (push nil map))
                        ((and i (integerp (third b)) (eql (fourth b) 8) (= (mod (third b) 8) 0))
                         (let ((u (nth i us)))
                           (cond ((and u (>= (third b) u)) (push nil map))
                                 ((< (third b) 128) (push (cons i (floor (third b) 8)) map))
                                 (t (throw 'not-lanes nil)))))
                        (t (throw 'not-lanes nil)))))
              (values (nreverse map) (mapcar #'car pairs))))))))

  (defun perm-goal (expr)
    "-> the 16 source bytes of EXPR (byte k from byte j of the one operand: j, or nil for a byte 0) and that
     operand, when EXPR is such a byte gather"
    (multiple-value-bind (map ops) (perm-goal-bytes expr 1)
      (and map (values (mapcar (lambda (m) (and m (cdr m))) map) (first ops)))))

  (defun perm-goal2 (expr)
    "-> the 16 source bytes of EXPR, each (i . j), byte j of operand i (0 or 1), or nil for a byte 0, and the
     two operands, when EXPR is a byte gather of two values (each byte one of theirs or 0), else nil"
    (perm-goal-bytes expr 2))

  ;; ---- the forms: tiles that gather bytes by a control, and their lane maps -------------------------------

  (defconstant +perm-zero+ 16 "a lane table's code of a result byte 0")
  (defconstant +perm-other+ 17 "a lane table's code of a result byte that is no data byte and not 0")

  (defun perm-data-code (b data)
    "the code of B, a result byte simplified: J for byte J of DATA, +PERM-ZERO+ for 0, else +PERM-OTHER+"
    (cond ((eql b 0) +perm-zero+)
          ((and (consp b) (eq (car b) 'bit-field) (eq (second b) data)
                (integerp (third b)) (= (mod (third b) 8) 0) (eql (fourth b) 8) (<= 0 (third b) 120))
           (floor (third b) 8))
          ((and (consp b) (eq (car b) 'wrap) (eql (second b) 8) (eq (third b) data)) 0)
          (t +perm-other+)))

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

  (defun perm-byte-value (b control v data)
    "B, a result byte over CONTROL and DATA, with CONTROL the integer V: read again (LANE-FIELD folds the
     fields of a constant) and simplified; nil when it cannot be read"
    (catch 'not-lanes
      (let ((*lane-field-memo* nil))
        (simp (lane-field (dag-subst v control b) 0 8 (list data) nil)))))

  (defun perm-subsets (mask)
    "every value whose set bits are set bits of MASK, from the lowest"
    (let ((out (list 0)))
      (dotimes (b 128 (sort out #'<))
        (when (logbitp b mask)
          (setq out (append out (mapcar (lambda (v) (logior v (ash 1 b))) out)))))))

  (defun perm-lane-tables (bytes data control)
    "-> (codes firsts) of a gather form whose result bytes are BYTES (each simplified, LANE-FIELD), or nil
     when it is none: CODES, at 256 k + v, the code of result byte k with control byte k v (PERM-DATA-CODE);
     FIRSTS, at 17 k + code, the lowest control byte that gives the code there, or nil. Result byte k must
     read the control only in bits of its byte k (at most 8 of them), DATA only at places the control gives
     or at constant ones, and nothing else"
    (let ((codes (make-array 4096 :initial-element +perm-other+))
          (firsts (make-array 272 :initial-element nil)))
      (loop for k below 16 for b in bytes
            do (let ((m (perm-reads b control)))
                 (unless (and (integerp m) (= m (logand m (ash 255 (* 8 k)))))
                   (return-from perm-lane-tables nil))
                 (let ((mask (ash m (- (* 8 k)))))
                   (dolist (v (perm-subsets mask))
                     (let ((code (perm-data-code (perm-byte-value b control (ash v (* 8 k)) data) data)))
                       (when (and (< code +perm-other+) (null (svref firsts (+ (* 17 k) code))))
                         (setf (svref firsts (+ (* 17 k) code)) v))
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
    "-> ((tile data control codes firsts) ...) of tile TL: one entry for each order of its two :v128
     parameters in which it is a gather (PERM-LANE-TABLES), the first only"
    (when (and (atom (getf tl :op)) (eq (getf tl :rkind) :v128)
               (equal (getf tl :okinds) '(:v128 :v128)) (not (getf tl :finite)) (not (getf tl :mem))
               ;; a cheap test first: the body reads a parameter at a place that is not constant
               (some (lambda (p) (perm-moves-p (getf tl :body) p)) (getf tl :params)))
      (let ((bytes (perm-tile-bytes tl)))
        (when bytes
          (loop for (d c) in (list (getf tl :params) (reverse (getf tl :params)))
                for tables = (and (some (lambda (b) (perm-moves-p b d)) bytes) (perm-lane-tables bytes d c))
                when tables return (list (list* tl d c tables)))))))

  (defvar *perm-gather-forms* nil "((tiles . ((tile data control codes firsts) ...)) ...), <= 8 cached tile sets")

  (defun perm-uncounted (thunk)
    "THUNK's value, its steps not counted by the effort budget (core's EFFORT-CHECK): the permute caches are
     facts of the host's tiles, made once in a process (or in a worker) at their first use. Counted, all of
     their steps went to the one search that used them first, which then could go past its budget (A64's
     ccmp-imm-32 on x86-64, isel_a64x86auto_2); each search counts only its own steps"
    (let ((used *effort-used*))
      (prog1 (let ((*effort-limit* nil)) (funcall thunk))
        (setq *effort-used* used))))

  (defun perm-gather-forms (tiles)
    "((tile data-param control-param codes firsts) ...): the tiles of TILES that gather the bytes of DATA by
     the bytes of CONTROL, each with its lane tables (PERM-LANE-TABLES), in the order of TILES"
    (let* ((ct (canonical-tiles tiles))
           (hit (assoc ct *perm-gather-forms* :test #'eq)))
      (if hit (cdr hit)
          (let ((forms (perm-uncounted (lambda () (loop for tl in ct append (perm-gather-form tl))))))
            (setq *perm-gather-forms* (cons (cons ct forms) (if (>= (length *perm-gather-forms*) 8) (subseq *perm-gather-forms* 0 7) *perm-gather-forms*)))
            forms))))

  (defun perm-warm (tiles)
    "make the permute forms of TILES and their tables before the workers of a search start, not once in each"
    (perm-gather-forms tiles)
    (perm-move-candidates tiles (make-list 16) 1)
    nil)

  (defun perm-code (want)
    "the code of a lane table for WANT, a data byte or nil for 0; nil for no byte"
    (cond ((null want) +perm-zero+)
          ((and (integerp want) (<= 0 want 15)) want)
          (t nil)))

  (defun perm-control (gf map)
    "the 128-bit control that makes gather form GF give MAP (PERM-GOAL): byte by byte the lowest byte value
     that gives it (its FIRSTS); nil when a byte has none"
    (let ((c 0))
      (loop for k below 16 for want in map
            do (let* ((code (perm-code want))
                      (hit (and code (svref (fifth gf) (+ (* 17 k) code)))))
                 (unless hit (return-from perm-control nil))
                 (setq c (logior c (ash hit (* 8 k))))))
      c))

  (defun perm-byte-gives (gf k v want)
    "does gather form GF, with control byte V in lane K, give WANT (a data byte 0 .. 15, or nil for 0)?"
    (let ((code (perm-code want)))
      (and code (eql code (svref (fourth gf) (+ (* 256 k) v))))))

  ;; ---- moves by an immediate or by none: each form's maps over its data operands -------------------------
  ;; A form with one or two :v128 data operands and at most one immediate of at most 8 bits (x86's PSHUFD,
  ;; PALIGNR, SHUFPS, PBLENDW, PUNPCKLBW, PSRLDQ; A64's EXT, ZIP1, UZP1, TRN1) moves bytes when, for a value of
  ;; the immediate, each result byte is a byte of a data operand or 0. Its maps come from its body as the
  ;; gathers' do: result byte k read on symbols, the immediate's bits that it reads put in, each value
  ;; simplified (PERM-MOVE-CODES). A body that reads the immediate other than by constant bit fields (a
  ;; shift by 8 times it: PALIGNR) is read again for each value of the immediate. A goal is then looked up
  ;; with each binding of the form's data operands to the goal's operands or to 0 (PERM-MOVE-CANDIDATES);
  ;; the cheapest candidate by the cost model wins against the gathers. A move taken so is a local choice
  ;; (NOTE-LOCAL-CHOICE, tile.lisp): COVER covers the write again without moves and keeps the cheaper whole.

  (defconstant +perm-move-zero+ 32 "a move map's code of a result byte 0")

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
                ((and all (member (car x) '(+ - * ash logand logior logxor min max)))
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

  (defun perm-move-code (b datas)
    "the code of B, a result byte simplified: 16 i + j for byte J of the I-th of DATAS, +PERM-MOVE-ZERO+ for 0
     (a byte of a data operand past its 128 bits too), else nil"
    (setq b (perm-byte b (mapcar (lambda (d) (cons d 128)) datas)))
    (cond ((eql b 0) +perm-move-zero+)
          ((and (consp b) (eq (car b) 'bit-field) (member (second b) datas) (integerp (third b)) (>= (third b) 128))
           +perm-move-zero+)
          ((and (consp b) (eq (car b) 'bit-field) (member (second b) datas)
                (integerp (third b)) (= (mod (third b) 8) 0) (eql (fourth b) 8) (<= 0 (third b) 120))
           (+ (* 16 (position (second b) datas)) (floor (third b) 8)))
          ((and (consp b) (eq (car b) 'wrap) (eql (second b) 8) (member (third b) datas))
           (* 16 (position (third b) datas)))
          (t nil)))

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
    "-> ((imm . map) ...) of tile TL, MAP a vector of 16 codes (PERM-MOVE-CODE), one for each map it gives
     with its lowest immediate (0 for a form with none), not a copy of one operand; nil when none"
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
                                                     (perm-move-code (if imm (perm-move-value b (car imm) a datas) b)
                                                                     datas)))))))
                   (dotimes (v n)
                     (let ((map (loop for r in rows
                                      for c = (gethash (logand v (car r)) (cdr r))
                                      while c collect c)))
                       (when (= (length map) 16)
                         (perm-move-keep map v datas seen (lambda (x) (push x out))))))))
                ;; an immediate read another way: the body read again for each value
                ;; (a form that moves no bytes with the immediate 0 is taken for none: MPSADBW)
                ((and imm (some (lambda (d) (perm-moves-p body d)) datas) (perm-move-at body (car imm) 0 datas))
                 (dotimes (v n)
                   (let ((map (perm-move-at body (car imm) v datas)))
                     (when map
                       (perm-move-keep map v datas seen (lambda (x) (push x out))))))))
          (nreverse out)))))

  (defun perm-move-keep (map v datas seen keep)
    "call KEEP with (V . MAP) when MAP is new in SEEN and no copy of one of DATAS"
    (unless (or (gethash map seen)
                (loop for i below (length datas)
                      thereis (loop for c in map for k from 0 always (eql c (+ (* 16 i) k)))))
      (setf (gethash map seen) t)
      (funcall keep (cons v map))))

  (defun perm-move-at (body imm v datas)
    "the map (16 codes, PERM-MOVE-CODE) of BODY with its immediate IMM the integer V, read whole; nil when a
     byte is no byte of DATAS and not 0"
    (catch 'not-lanes
      (let ((*lane-field-memo* (make-hash-table :test 'eq))
            (b (simp (perm-fold (dag-subst v imm body)))))
        (loop for k below 16
              for c = (perm-move-code (simp (perm-body-byte b k datas)) datas)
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

  (defun perm-bound-map (map binding)
    "move MAP (codes over the form's data operands) as codes over the goal's operands by BINDING"
    (mapcar (lambda (c)
              (if (= c +perm-move-zero+)
                  c
                  (let ((o (nth (floor c 16) binding)))
                    (if (eq o :zero) +perm-move-zero+ (+ (* 16 o) (mod c 16))))))
            map))

  (defun perm-goal-codes (goal)
    "GOAL (16 (operand . byte) or nil) as move codes"
    (mapcar (lambda (g) (if g (+ (* 16 (car g)) (cdr g)) +perm-move-zero+)) goal))

  (defvar *perm-move-index* nil
    "((tiles . #(index1 index2)) ...): <= 8 cached tile sets; goal codes -> ((form binding imm) ...)")

  (defun perm-move-candidates (tiles goal nops)
    "((form binding imm) ...): the moves of TILES that give GOAL (16 (operand . byte) or nil) from NOPS operands"
    (let* ((ct (canonical-tiles tiles))
           (hit (assoc ct *perm-move-index* :test #'eq))
           (ix (if hit (cdr hit)
                   (let ((ix (vector (make-hash-table :test 'equal) (make-hash-table :test 'equal))))
                     (dolist (f (perm-uncounted (lambda () (perm-move-forms ct))))
                       (dolist (n '(1 2))
                         (dolist (b (perm-bindings (length (second f)) n))
                           (dolist (vm (fourth f))
                             (let* ((key (perm-bound-map (cdr vm) b)) (h (svref ix (1- n))) (old (gethash key h)))
                               (unless (and old (eq (first (first old)) f) (equal (second (first old)) b))
                                 (setf (gethash key h) (cons (list f b (car vm)) old))))))))
                     (dotimes (i 2) (maphash (lambda (k v) (setf (gethash k (svref ix i)) (nreverse v))) (svref ix i)))
                     (setq *perm-move-index* (cons (cons ct ix) (if (>= (length *perm-move-index*) 8) (subseq *perm-move-index* 0 7) *perm-move-index*)))
                     ix))))
      (gethash (perm-goal-codes goal) (svref ix (1- nops)))))

  (defun perm-best-move (tiles goal operand)
    "-> cost and plan of GOAL (16 (operand . byte) or nil) by the cheapest move of TILES that gives it
     (PERM-MOVE-CANDIDATES); OPERAND of a goal operand's index or :ZERO -> its cost and plan, or nil"
    (let ((nops (1+ (or (loop for g in goal when g maximize (car g)) 0))) (best nil) (best-plan nil) (got nil))
      (flet ((arg (o)
               (let ((hit (assoc o got)))
                 (if hit (cdr hit)
                     (let ((cp (multiple-value-list (funcall operand o))))
                       (push (cons o cp) got)
                       cp)))))
        (dolist (c (perm-move-candidates tiles goal nops) (values best best-plan))
          (destructuring-bind (f binding imm) c
            (let* ((tl (first f))
                   (args (loop for p in (getf tl :params)
                               collect (let ((i (position p (second f))))
                                         (if i (arg (nth i binding)) (list 0 (list :leaf imm)))))))
              (when (every #'first args)
                (let* ((cand (list* :op (getf tl :op) :v128 (getf tl :okinds) (mapcar #'second args)))
                       (cost (if *plan-cost*
                                 (funcall *plan-cost* cand :v128)
                                 (+ (funcall *tile-cost* (getf tl :op) :v128) (reduce #'+ (mapcar #'first args))))))
                  (when (or (null best) (< cost best))
                    (setq best cost best-plan cand))))))))))

  (defun perm-cover-operand (ops leaves memo)
    "a function of a goal operand's index or :ZERO -> the cost and plan of that operand of OPS (or of 0) covered"
    (lambda (o) (cover (if (eq o :zero) 0 (nth o ops)) :v128 leaves memo)))


  ;; ---- the plans ------------------------------------------------------------------------------------------

  (defun perm-candidate (gf dplan cplan)
    "the plan of gather form GF on the data plan DPLAN and the control plan CPLAN"
    (let ((tl (first gf)))
      (list* :op (getf tl :op) :v128 '(:v128 :v128)
             (mapcar (lambda (p) (if (eq p (second gf)) dplan cplan)) (getf tl :params)))))

  (defun perm-price (gf cand data-cost control-cost)
    "the cost of CAND, a plan of gather form GF: the model's (*PLAN-COST*), else the tile's and its operands'"
    (if *plan-cost*
        (funcall *plan-cost* cand :v128)
        (+ data-cost control-cost (funcall *tile-cost* (getf (first gf) :op) :v128))))

  (defun perm-leaf-cost (c)
    "the cost of the control C as a constant leaf"
    (if *leaf-cost* (funcall *leaf-cost* c :v128) 0))

  (defun perm-best-const (tiles map dplan data-cost)
    "-> cost and plan of DPLAN's value through the cheapest gather form of TILES whose control gives MAP"
    (let ((best nil) (best-plan nil))
      (dolist (gf (perm-gather-forms tiles) (values best best-plan))
        (let ((ctl (perm-control gf map)))
          (when ctl
            (let* ((cand (perm-candidate gf dplan (list :leaf ctl)))
                   (c (perm-price gf cand data-cost (perm-leaf-cost ctl))))
              (when (or (null best) (< c best))
                (setq best c best-plan cand))))))))

  (defun perm-map-goal (map)
    "MAP (16 bytes of one operand, or nil) as a goal: 16 (0 . byte) or nil"
    (mapcar (lambda (j) (and j (cons 0 j))) map))

  (defun perm-best-one (tiles map dplan data-cost operand)
    "-> cost and plan of MAP of one operand, its plan DPLAN of cost DATA-COST: the cheaper of the gather forms
     (PERM-BEST-CONST) and the moves (PERM-BEST-MOVE, OPERAND as there); a gather on a tie"
    (multiple-value-bind (gc gplan) (perm-best-const tiles map dplan data-cost)
      (multiple-value-bind (mc mplan) (if (local-choice-off-p :perm-move)
                                          (values nil nil)
                                          (perm-best-move tiles (perm-map-goal map) operand))
        (cond ((and mc (or (null gc) (< mc gc)))
               (note-local-choice :perm-move mplan)
               (values mc mplan))
              (t (values gc gplan))))))

  (defun perm-plan (tiles plan map)
    "PLAN's value through the cheapest gather form or move of TILES that gives MAP; nil when none"
    (second (multiple-value-list
             (perm-best-one tiles map plan 0
                            (lambda (o) (if (eq o :zero)
                                            (cover 0 :v128 nil (make-hash-table :test 'equal))
                                            (values 0 plan)))))))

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
    "-> ((value . map) ...) of EXPR for each value of N (its CONST-RANGE) and the one operand they share, or
     nil when a value gives no gather of that operand; kept while a search runs (PERM-MEMO)"
    (values-list (perm-memo (list :maps expr n)
                            (lambda () (multiple-value-list (perm-maps-by-count-1 expr n))))))

  (defun perm-maps-by-count-1 (expr n)
    "PERM-MAPS-BY-COUNT, without the memo: nil at the first value that gives no gather of the operand"
    (let ((operand nil))
      (multiple-value-bind (lo hi) (const-range n)
        (let ((maps (loop for v from lo to hi
                          collect (multiple-value-bind (m o) (perm-goal (simp (dag-subst v n expr :test #'equal)))
                                    (unless (and m o (or (null operand) (equal o operand)))
                                      (return-from perm-maps-by-count-1 nil))
                                    (setq operand o)
                                    (cons v m)))))
          (and operand (values maps operand))))))

  (defun perm-static-plan (tiles maps n operand leaves memo)
    "-> cost and plan of OPERAND through the cheapest gather form whose controls give each map of MAPS
     ((value . map) ...), the control the choice on N among them ((if (= n v) c ...))"
    (multiple-value-bind (oc oplan) (cover operand :v128 leaves memo)
      (when oc
        (let ((best nil) (best-plan nil))
          (dolist (gf (perm-gather-forms tiles) (values best best-plan))
            (let ((ctls (mapcar (lambda (vm) (perm-control gf (cdr vm))) maps)))
              (when (every #'identity ctls)
                (let* ((ctl (reduce (lambda (vc rest) `(if (= ,n ,(car vc)) ,(cdr vc) ,rest))
                                    (butlast (mapcar #'cons (mapcar #'car maps) ctls))
                                    :from-end t :initial-value (car (last ctls))))
                       (cand (perm-candidate gf oplan (list :leaf ctl)))
                       (c (perm-price gf cand oc (perm-leaf-cost ctl))))
                  (when (or (null best) (< c best))
                    (setq best c best-plan cand))))))))))

  (defun perm-dynamic-controls (n)
    "((function . expression) ...): controls computed from the count N, byte k of each (FUNCTION k n): an
     iota vector plus or less N splatted, modulo 256 or 16 (the rotate's, the shifts', the reversed ones')"
    (flet ((iota (f) (loop for k below 16 sum (ash (logand (funcall f k) 255) (* 8 k)))))
      (list
       ;; rotate left by n bytes: (k - n) mod 16
       (cons (lambda (k v) (logand (- k v) 15))
             `(vmap 8 (lambda (i s) (logand (wrap 8 (- i s)) 15)) ,(iota #'identity) (vsplat 8 ,n)))
       ;; shift left by n bytes: (k - n) mod 256, bit 7 set where k < n
       (cons (lambda (k v) (logand (- k v) 255))
             `(vmap 8 (lambda (i s) (wrap 8 (- i s))) ,(iota #'identity) (vsplat 8 ,n)))
       ;; shift right by n bytes: (#x70 + k + n) mod 256, bit 7 set where k + n >= 16
       (cons (lambda (k v) (logand (+ #x70 k v) 255))
             `(vmap 8 (lambda (i s) (wrap 8 (+ i s))) ,(iota (lambda (k) (+ #x70 k))) (vsplat 8 ,n)))
       ;; reversed, then shifted left by n (the Cell's lvlx): (#x7F - k + n) mod 256
       (cons (lambda (k v) (logand (+ (- #x7F k) v) 255))
             `(vmap 8 (lambda (i s) (wrap 8 (+ i s))) ,(iota (lambda (k) (- #x7F k))) (vsplat 8 ,n)))
       ;; reversed, then shifted right by n (lvrx): (15 - k - n) mod 256
       (cons (lambda (k v) (logand (- 15 k v) 255))
             `(vmap 8 (lambda (i s) (wrap 8 (- i s))) ,(iota (lambda (k) (- 15 k))) (vsplat 8 ,n))))))

  (defun perm-dynamic-plan (tiles maps n operand leaves memo)
    "-> cost and plan of OPERAND through the cheapest gather form whose control, computed from N
     (PERM-DYNAMIC-CONTROLS), gives each map of MAPS ((value . map) ...) by its lane tables; nil when none"
    (multiple-value-bind (oc oplan) (cover operand :v128 leaves memo)
      (when oc
        (let ((best nil) (best-plan nil))
          (dolist (gf (perm-gather-forms tiles) (values best best-plan))
            (dolist (cand (perm-dynamic-controls n))
              (when (loop for (v . m) in maps
                          always (loop for k below 16 for want in m
                                       always (perm-byte-gives gf k (funcall (car cand) k v) want)))
                (multiple-value-bind (cc cplan) (cover (cdr cand) :v128 leaves memo)
                  (when cc
                    (let* ((plan (perm-candidate gf oplan cplan))
                           (c (perm-price gf plan oc cc)))
                      (when (or (null best) (< c best))
                        (setq best c best-plan plan))))))))))))

  (defparameter *perm-identity* '(0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15))

  (defun perm-cover (tiles expr kind leaves memo)
    "-> cost and plan of EXPR, a byte gather of one value by a map known at translation (or by a count in a
     register), as a gather form of TILES on that value; nil otherwise"
    (when (and (eq kind :v128) (consp expr) (member (car expr) '(bswap dpb logior ash ldb bit-field rotl wrap)))
      (let ((*perm-opaque-memo* (perm-opaque-memo memo)) (map nil) (operand nil))
        ;; a map that depends on a count known at translation: one per value
        ;; (the whole expression reads as one opaque operand otherwise: its own map is not read)
        (let ((n (perm-static-count expr)))
          (if n
              (multiple-value-bind (maps o) (perm-maps-by-count expr n)
                (when maps
                  (return-from perm-cover (perm-static-plan tiles maps n o leaves memo))))
              (multiple-value-setq (map operand) (perm-goal expr))))
        ;; a count in a register in 0..31 (a rotate or a shift by bytes)
        (when (or (null map) (equal map *perm-identity*))
          (let ((n (perm-dynamic-count expr)))
            (when n
              (setq map nil operand nil)
              (multiple-value-bind (maps o) (perm-maps-by-count expr n)
                (when maps
                  (return-from perm-cover (perm-dynamic-plan tiles maps n o leaves memo)))))))
        (when (and map (not (equal map *perm-identity*)))
          (multiple-value-bind (oc oplan) (cover operand :v128 leaves memo)
            (when oc
              (perm-best-one tiles map oplan oc (perm-cover-operand (list operand) leaves memo))))))))

  ;; ---- a gather of two registers by a control in a third (the SPU's SHUFB, VMX's VPERM) --------------------

  (defvar *perm-two-tables* (make-hash-table :test 'eq) "tiles -> (tile datas control bytes . table) of their two-register gather, or :none")

  (defun perm-map-byte (parts k vecs)
    "result byte K of the lane map PARTS, (w params body args), over the vectors VECS, simplified: an index vector's
     lane as the number it is there; throws NOT-LANES as LANE-FIELD does"
    (destructuring-bind (w params body args) parts
      (let* ((l (floor (* 8 k) w)) (*lane-field-memo* nil)
             (e (dag-sublis (mapcar (lambda (p a) (cons p (if (integerp a) (ldb (byte w (* w l)) a) `(bit-field ,a ,(* w l) ,w)))) params args)
                            body)))
        (simp (perm-fold (lane-field (perm-fold (perm-lane-fields e)) (- (* 8 k) (* w l)) 8 vecs nil))))))

  (defun perm-two-table (tiles)
    "the first tile of TILES whose result bytes are bytes of two :v128 operands at places that a third gives, as
     (tile datas control bytes . table), TABLE ((k . code) -> control byte) filled as it is asked; nil for none"
    (let* ((ct (canonical-tiles tiles)) (hit (gethash ct *perm-two-tables*)))
      (unless hit
        (setq hit (perm-uncounted
                   (lambda ()
                     (or (loop for tl in ct
                               for m = (and (equal (getf tl :okinds) '(:v128 :v128 :v128)) (eq (getf tl :rkind) :v128) (vmap-parts (getf tl :body)))
                               for bytes = (and m (setq m (list (first m) (second m) (lane-normal (third m)) (fourth m)))
                                                (catch 'not-lanes (loop for k below 16 collect (perm-map-byte m k (getf tl :params)))))
                               for ps = (and bytes (remove-if-not (lambda (p) (some (lambda (b) (perm-moves-p b p)) bytes)) (getf tl :params)))
                               when (= (length ps) 2)
                                 return (list* tl ps (first (set-difference (getf tl :params) ps)) bytes (make-hash-table :test 'equal)))
                         :none))))
        (setf (gethash ct *perm-two-tables*) hit))
      (and (consp hit) hit)))

  (defun perm-two-control (form map)
    "the control of FORM (PERM-TWO-TABLE) that gives MAP, 16 codes (PERM-MOVE-CODE); nil when a byte has none"
    (destructuring-bind (tl datas control bytes . table) form
      (declare (ignore tl))
      (let ((c 0))
        (loop for want in map for k from 0 for b in bytes
              do (multiple-value-bind (v found) (gethash (cons k want) table)
                   (unless found
                     (setq v (loop for v below 256
                                   when (eql want (perm-move-code (catch 'not-lanes
                                                                    (let ((*lane-field-memo* nil))
                                                                      (simp (lane-field (dag-subst (ash v (* 8 k)) control b) 0 8 datas nil))))
                                                                  datas))
                                     return v))
                     (setf (gethash (cons k want) table) v))
                   (unless v (return-from perm-two-control nil))
                   (setq c (logior c (ash v (* 8 k))))))
        c)))

  (defun perm-two-goal (parts)
    "PARTS, (w params body args), as a gather -> its map, 16 codes (PERM-MOVE-CODE), and its one or two operands:
     a map of whole lanes read at places its index vectors give, or one whose lanes are put together from bytes of
     one or two values computed in the same lane, each then a lane map of its own, and the vectors both of these read;
     nil for neither"
    (destructuring-bind (w params body args) parts
      (let ((body (lane-normal body)) (regs nil))
        (if (every #'integerp args)
            (let* ((e (dag-rewrite (lambda (x walk)
                                     (cond ((and (eq (car x) 'lane-le) (= (length x) 4) (not (free-mention-p (third x) params)))
                                            (values (list 'lane-le (second x)
                                                          (if (integerp (third x)) (third x)
                                                              (let ((i (or (position (third x) regs :test #'equal)
                                                                           (progn (setq regs (append regs (list (third x)))) (1- (length regs))))))
                                                                (if (< i 2) (perm-opaque-name i) (return-from perm-two-goal nil))))
                                                          (funcall walk (fourth x)))
                                                    t))
                                           (t (values nil nil))))
                                   body))
                   (vecs (loop for nil in regs for i from 0 collect (perm-opaque-name i)))
                   (map (and regs (catch 'not-lanes
                                    (loop for k below 16 for c = (perm-move-code (perm-map-byte (list w params e args) k vecs) vecs)
                                          unless c do (return nil) collect c)))))
              (and map (values map regs)))
            (let* ((n (floor w 8)) (memo (make-hash-table :test 'eq))
                   (found (and (consp body) (eq (car body) 'logior) (perm-opaque-operands body memo))))
              (when (and (consp found) (> n 1) (notany (lambda (o) (or (atom o) (eq (car o) 'sext))) found))
                (let* ((pairs (loop for o in found for i from 0 collect (cons o (perm-opaque-name i)))) (ops (mapcar #'cdr pairs))
                       (e (perm-opaque-form body pairs memo))
                       (lane (catch 'not-lanes
                               (let ((*lane-field-memo* nil))
                                 (loop for k below n for c = (perm-move-code (lane-no-zeros (simp (lane-field e (* 8 k) 8 ops nil))) ops)
                                       unless (and c (or (= c +perm-move-zero+) (< (mod c 16) n))) do (return nil) collect c)))))
                  (when lane
                    (values (loop for l below (floor 16 n)
                                  append (mapcar (lambda (c) (if (= c +perm-move-zero+) c (+ c (* l n)))) lane))
                            (mapcar (lambda (o) `(vmap ,w (lambda ,params (wrap ,w ,o)) ,@args)) found)
                            ;; what both of them read is computed once
                            (and (cdr found) (loop for p in params for a in args when (every (lambda (o) (mentions-p o (list p))) found) collect a)))))))))))

  (defun perm-two-cover (tiles parts leaves memo)
    "-> cost and plan of the lane map PARTS as one gather of one or two registers (PERM-TWO-GOAL, PERM-TWO-TABLE)"
    (let ((form (perm-two-table tiles)))
      (when form
        (multiple-value-bind (map ops shared) (perm-two-goal parts)
          (when (equal map *perm-identity*) (return-from perm-two-cover (cover (first ops) :v128 leaves memo)))
          ;; a gather with no code for a byte 0 (VMX's) takes it from a register of 0 beside the one it reads
          (let ((ctl (and map (or (perm-two-control form map)
                                  (and (null (cdr ops)) (member +perm-move-zero+ map)
                                       (progn (setq ops (list (first ops) 0)) (perm-two-control form (substitute 16 +perm-move-zero+ map))))))))
            (when ctl
              (let ((args (mapcar (lambda (o) (multiple-value-list (cover o :v128 leaves memo))) (list (first ops) (or (second ops) (first ops)))))
                    (tl (first form)))
                (when (every #'first args)
                  (let ((cand (list* :op (getf tl :op) :v128 (getf tl :okinds)
                                     (mapcar (lambda (p) (let ((i (position p (second form)))) (if i (second (nth i args)) (list :leaf ctl))))
                                             (getf tl :params)))))
                    (values (perm-price (list tl) cand (- (+ (first (first args)) (if (second ops) (first (second args)) 0))
                                                            (loop for a in shared sum (or (cover a :v128 leaves memo) 0)))
                                        (perm-leaf-cost ctl))
                            cand))))))))))

  (defvar *perm-split* nil "true while the halves of a two-value gather are covered (no split again)")

  (defun perm-split-cover (tiles expr leaves memo)
    "-> cost and plan of EXPR, a byte gather of two values by a known map (PERM-GOAL2), as the logior of each
     value's own gather (the other's bytes 0); nil otherwise"
    (unless *perm-split*
      (multiple-value-bind (map ops) (let ((*perm-opaque-memo* (perm-opaque-memo memo))) (perm-goal2 expr))
        (when (and map (some (lambda (m) (and m (= (car m) 0))) map) (some (lambda (m) (and m (= (car m) 1))) map))
          (flet ((half (i)
                   (cons 'logior (loop for m in map for k from 0
                                       when (and m (= (car m) i))
                                         collect `(ash (wrap 8 (ash ,(nth i ops) ,(- (* 8 (cdr m))))) ,(* 8 k))))))
            (multiple-value-bind (sc splan) (let ((*perm-split* t))
                                              (cover `(logior ,(half 0) ,(half 1)) :v128 leaves memo))
              ;; one move of both (PUNPCKLBW, SHUFPS, PALIGNR) when it is cheaper
              (multiple-value-bind (mc mplan) (if (local-choice-off-p :perm-move)
                                                  (values nil nil)
                                                  (perm-best-move tiles map (perm-cover-operand ops leaves memo)))
                (cond ((and mc (or (null sc) (< mc sc)))
                       (note-local-choice :perm-move mplan)
                       (values mc mplan))
                      (t (values sc splan))))))))))

  (defun perm-gather-bytes (tiles src bytes leaves memo)
    "-> cost and plan covering 128-bit SRC with its 16 LE bytes ordered by BYTES; nil when uncovered"
    (multiple-value-bind (sc splan) (cover src :v128 leaves memo)
      (when sc
        (if (loop for j in bytes for i from 0 always (eql j i))
            (values sc splan)
            (perm-best-one tiles bytes splan sc
                           (lambda (o)
                             (if (eq o :zero)
                                 (cover 0 :v128 leaves memo)
                                 (values sc splan))))))))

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
             (let ((y (third x)))
               (cond ((and (consp y) (eq (car y) 'ash) (= (length y) 3) (reg-p (second y)))
                      ;; SIMP's spelling of lane k: (wrap w (ash R -kw))
                      (let ((s (value (third y))))
                        (and s (<= s 0) (= (mod s w) 0) (< (- s) 128) (cons (second y) (floor (- s) w)))))
                     ((reg-p y) (cons y 0))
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

  (defun perm-lane-sources (body l w &optional normal)
    "the source of each lane of a lane map of width W, BODY of lane index L (PERM-LANE-SOURCE), or nil
     when a lane has none, or when they read more than two registers; NORMAL: BODY's LETs are already put
     in (LANE-NORMAL)"
    (let ((body (if normal body (lane-normal body))) (regs nil))
      (loop for v below (floor 128 w)
            for s = (perm-lane-source body l v w)
            unless s return nil
            do (when (consp s) (pushnew (car s) regs :test #'equal))
               (when (> (length regs) 2) (return nil))
            collect s)))

  (defun perm-lane-gather-bytes (expr)
    "EXPR, a lane map of the lanes' indexes (VMAP W of one lane index over the LSB-0 index vector) each of
     whose lanes is a whole lane of one of at most two registers at an index the lane's own computes, or 0
     (A64's UZP1, ZIP1, TRN1 ... of any element size, a choice on the index taken where the index makes its
     test known: the branch not taken, whose read may be out of its register there, is not read) -> the same
     value as its bytes moved, (logior (ash (wrap 8 (ash R (- 8j))) 8k) ...), which the host's byte gathers
     take (PERM-COVER, PERM-SPLIT-COVER); nil otherwise, or for a map that moves nothing (nor reads its index)"
    (let ((p (vmap-parts expr)))
      (when (and p (member (first p) '(8 16 32 64)) (= (length (second p)) 1) (= (length (fourth p)) 1)
                 (eq (iota-p (first (fourth p)) (first p)) :le) (mentions-p (third p) (second p)))
        (let* ((w (first p)) (bw (floor w 8))
               (sources (perm-lane-sources (third p) (first (second p)) w)))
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
                     (let ((s (and (consp x) (member (car x) '(if lane-le wrap)) (perm-lane-sources x l w t))))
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
