;;;; tile.lisp - covering a guest operation with several host operations, cheapest first.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Method: costed tree tiling [BURS88], dynamic programming [AGT89], rewrites as
;;;; equality axioms [DENALI02]; see docs/refs.md.
;;;;
;;;; MATCH.LISP finds a single host operation with the same meaning. Most guest
;;;; operations need several ("compare, then select all-ones or zero", "not,
;;;; then and"). COVER covers the body of a guest operation with host
;;;; operation tiles, which a pair's front-end (src/isel/<guest><host>.lisp)
;;;; supplies:
;;;;
;;;;  - a tile is one host operation instance: its body (an expression over
;;;;    its operands, in the core vocabulary), a kind for its result and for
;;;;    each operand (a lane kind such as :u32 or :bool, a register kind such
;;;;    as :i64, an immediate's range);
;;;;  - a pattern variable may bind any subtree, which is then covered in turn
;;;;    with the operand's kind;
;;;;  - the guest's registers and immediates are free leaves (an immediate
;;;;    becomes a constant operand);
;;;;  - the cheapest cover wins (*TILE-COST*: the build-time cost model of the
;;;;    host, docs/cost.md, in cost units), memoised per subtree.
;;;;
;;;; Rewrites (DEFREWRITE) are identities of the core vocabulary that let a
;;;; guest form be covered by operations of a different shape, such as
;;;; (carry-out w a b) = (b2i (< (wrap w (+ a b)) a)) where a fits in w bits
;;;; (DEFREWRITE's :widths). Each is
;;;; checked on sample values by tests/isel (ECL and ctil), so a wrong rule
;;;; cannot hide: COVER tries a node as written, then each rewrite of it.
;;;;
;;;; One rewrite makes conditions explicit: a guest (if TEST a b) is read as
;;;; (if (= (b2i TEST) 1) a b), the shape of a select on a boolean lane, so
;;;; that TEST is covered by a comparison returning a boolean lane.

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)

  (defvar *tile-cost* (lambda (op kind) (declare (ignore op kind)) 1)
    "the cost of one host operation of result KIND (a pair binds its host's
     cost model)")

  (defvar *plan-cost* nil
    "nil, or a function (plan) -> integer cost of a whole host plan (block MCA):
     replaces additive tile+child sums in COVER and EG-COVER when bound")

  (defvar *plan-cost-scope* nil
    "what a host's memos of whole-plan prices (*PLAN-COST*'s) hold their prices for: SEARCH-VARIANTS makes
     a new one for each instruction, so those memos keep every candidate of one instruction's search, priced
     many times over, and let them go at the next; nil outside a search")

  (defvar *rewrites* nil
    "((name pattern-vars pattern replacement [widths]) ...): WIDTHS, a DEFREWRITE's :widths, when it has one")

  (defmacro defrewrite (name vars pattern replacement &key widths)
    "PATTERN (over VARS) may be replaced by REPLACEMENT: an identity. WIDTHS
     ((var w) ...): the identity holds only where each VAR's value fits in W
     bits (W an integer or a variable of VARS), and the cover and the
     e-graph apply it only where the value's unsigned width (UWIDTH, the
     class's in the e-graph) proves that; tests/isel/egraph.lisp proves it
     for operands of those widths"
    `(eval-when (:compile-toplevel :load-toplevel :execute)
       (setq *rewrites* (append (remove ',name *rewrites* :key #'first)
                                (list (list ',name ',vars ',pattern ',replacement ,@(and widths `(',widths))))))
       ',name))

  (defun rewrite-widths-hold-p (widths value-of width-of)
    "do WIDTHS ((var w) ...) hold: VALUE-OF (var) -> the variable's integer, or nil; WIDTH-OF (var) -> its
     value's unsigned width, or nil (not known)"
    (every (lambda (g)
             (let ((w (if (integerp (second g)) (second g) (funcall value-of (second g))))
                   (u (funcall width-of (first g))))
               (and (integerp w) u (<= u w))))
           widths))

  (defun rewrite-applies (vars pattern widths expr)
    "the binding of PATTERN (over VARS) to EXPR where the rewrite's WIDTHS hold (UWIDTH), else :fail"
    (let ((b (unify pattern expr vars nil)))
      (if (or (eq b :fail) (null widths)
              (rewrite-widths-hold-p widths
                                     (lambda (v) (let ((x (cdr (assoc v b)))) (and (integerp x) x)))
                                     (lambda (v) (uwidth (cdr (assoc v b))))))
          b
          :fail)))

  ;; ---- the match batch (matchcore.lisp) ------------------------------------------------------
  ;; A node's candidates (tiles or rewrites) are matched as one batch on the engine: their patterns are
  ;; loaded into its pool once (MATCH-ENTRY's row), and the node's parts are put once for each batch. Each
  ;; candidate's answer is UNIFY's (matchcore.lisp): MATCH with its bindings, FAIL, or ASK, which UNIFY
  ;; decides in Lisp. Where the engine cannot hold a batch, its candidates whose shape fits (SHAPE-FITS-P)
  ;; are asked.

  ;; Which path a batch takes is the cost model's choice: the Lisp match (a price per candidate) or the
  ;; engine's batch (a launch: putting the node and the pool's dispatch; a price per item). The engine's
  ;; dispatch waits for its items, so the two run one after the other: the engine takes the batch where
  ;; its launch and items cost less than the Lisp path's candidates. (A device that runs the items beside
  ;; the CPU, the kernel dispatch to come, is a split among slots instead: core's GPU-SPLIT.) A model with no
  ;; entry here takes the Lisp path. The prices are measured, as src/core/cost/pool.lisp's are, in the
  ;; model's unit (cycles of the core):
  ;;   :lisp-item    a candidate matched in Lisp: its shape checked, UNIFY where it fits: the time of the
  ;;                 cover's matches over the candidates tried
  ;;   :batch-start  a batch's dispatch: MTCG-RUN's time over its calls (the pool's wake, the run, the
  ;;                 count)
  ;;   :batch-item   an item more: putting the node's parts, the item, its answer read back, UNIFY on ASK
  ;; How: isel_a64x86auto_8, cold, 8 workers, ctil --profile and a count of each in COVER-1 (#2381). The
  ;; machine was loaded (load 14 to 23 on 32 threads): repeat it on an idle machine.
  (defparameter *match-costs*
    '(;; AMD Ryzen 9 9950X3D (Zen 5, 16 cores / 32 threads), Linux 7.3, 2026-12-16: 1.45 us a candidate in
      ;; Lisp (53.9 s over 37.2M); 17.6 us a dispatch (24 s over about 1.36M: two batches for each of the
      ;; 678k nodes with candidates); 2.86 us an item (136 s over
      ;; 47.5M); at 4.8 cycles/ns
      ("ZNVER5" :lisp-item 7000 :batch-start 85000 :batch-item 13700
       :machine "Ryzen 9 9950X3D, Linux 7.3, isel_a64x86auto_8 2026-12-16"))
    "(model :lisp-item L :batch-start S :batch-item I :machine TEXT) for each cost model measured; the
     header above says what each is and how it was measured")

  (defun match-batch-p (n)
    "does a batch of N candidates go to the engine: the build CPU's model (*MATCH-COSTS*) prices its launch
     and items below the Lisp path's candidates"
    (let ((c (and *cost-cpu* (cdr (assoc (string-upcase (string *cost-cpu*)) *match-costs* :test #'string=)))))
      (and c (> n 0)
           (< (+ (getf c :batch-start) (* n (getf c :batch-item))) (* n (getf c :lisp-item))))))

  (defvar *match-atoms* (make-hash-table :test 'equal) "an atom of a pattern loaded -> its id (1, 2, ...)")
  (defvar *match-epoch* 0 "how many times the engine's pool was emptied: an entry's row holds in its epoch")
  (defvar *match-depth* 0
    "one more than the depth of the deepest rigid form of the patterns loaded in this epoch: a node's
     parts deeper than it are not put, a form there being one part")

  (defun match-entry (item pattern vars opens)
    "a candidate: (item pattern vars shape opens epoch row), its pattern over VARS under the hook of OPENS,
     SHAPE its UNIFY-SHAPE, ROW its row in the pool in EPOCH (none yet)"
    (list item pattern vars (unify-shape pattern vars opens) opens -1 0))

  (defun match-atom-id (x)
    "atom X's id in the engine's pool"
    (or (gethash x *match-atoms*) (setf (gethash x *match-atoms*) (1+ (hash-table-count *match-atoms*)))))

  (defun match-reset ()
    "the engine's pool emptied: a new epoch"
    (mtcg-reset)
    (setq *match-epoch* (1+ *match-epoch*) *match-depth* 0))

  (defun match-load-pattern (p vars opens)
    "load pattern P over VARS, under the hook of OPENS, into the pool -> its first node"
    (labels ((load (p depth)
               (cond ((member p vars) (mtcg-node +mtc-var+ (position p vars)))
                     ((atom p) (mtcg-node +mtc-atom+ (match-atom-id p)))
                     ((not (unify-rigid-p p vars opens)) (mtcg-node +mtc-open+ 0))
                     (t (setq *match-depth* (max *match-depth* (1+ depth)))
                        (let ((i (mtcg-node +mtc-form+ (length p))))
                          (dolist (x p) (load x (1+ depth)))
                          (mtcg-skip i (mtcg-pool-count))
                          i)))))
      (load p 0)))

  (defun entries-load (buckets)
    "load the entries of BUCKETS that this epoch has not, in a pool emptied first when they do not fit
     -> true when all are loaded together"
    (flet ((all ()
             (let ((epoch *match-epoch*))
               (dolist (b buckets (and (= (mtcg-failed) 0) (= epoch *match-epoch*)))
                 (dolist (e b)
                   (unless (= (sixth e) epoch)
                     (let ((r (mtcg-row (match-load-pattern (second e) (third e) (fifth e)) (length (third e)))))
                       (setf (sixth e) epoch (seventh e) r))))))))
      (or (all) (progn (match-reset) (all)))))

  (defun match-put-node (x box ids)
    "put X's parts after the batch's last (BOX, (count . parts): the batch's parts, the last first; IDS,
     EQUAL parts' ids) -> its first part, or nil when the batch is full"
    (let ((deep *match-depth*) (root (car box)))
      (labels ((id (x) (or (gethash x ids) (setf (gethash x ids) (hash-table-count ids))))
               (put (x depth)
                 (push x (cdr box))
                 (setf (car box) (1+ (car box)))
                 (if (and (consp x) (< depth deep) (listp (cdr (last x))))
                     (let ((i (mtcg-part +mtc-form+ (length x) (id x))))
                       (dolist (y x) (put y (1+ depth)))
                       (mtcg-part-skip i (car box)))
                     (mtcg-part +mtc-atom+ (if (consp x) 0 (gethash x *match-atoms* 0)) (id x)))))
        (put x 0)
        (and (= (mtcg-failed) 0) root))))

  (defun batch-match (buckets expr)
    "((entry . answer) ...): the entries (MATCH-ENTRY) of BUCKETS, lists of them, in their order, whose
     pattern may match EXPR: ANSWER the bindings, or :ask where UNIFY decides. In Lisp, or as one batch of
     the engine (MATCH-BATCH-P): EXPR's parts, and an item for each entry"
    (let ((out nil))
      (unless (match-batch-p (loop for b in buckets sum (length b)))
        (dolist (b buckets)
          (dolist (e b)
            (when (shape-fits-p (fourth e) expr) (push (cons e :ask) out))))
        (return-from batch-match (nreverse out)))
      (when (some #'identity buckets)
        (let* ((box (cons 0 nil))
               (items nil)
               (ok (and (entries-load buckets)
                        (progn (mtcg-batch) t)
                        (let ((root (match-put-node expr box (make-hash-table :test 'equal))))
                          (and root
                               (dolist (b buckets t)
                                 (dolist (e b) (mtcg-item (seventh e) root) (push e items)))
                               (= (mtcg-failed) 0)))))
               (parts (coerce (reverse (cdr box)) 'vector))
               (items (coerce (nreverse items) 'vector)))
          (if (not ok)
              (progn
                (mtcg-batch)
                (dolist (b buckets)
                  (dolist (e b)
                    (when (shape-fits-p (fourth e) expr) (push (cons e :ask) out)))))
              (let ((n (length items)))
                (unless (= (mtcg-run) 0)
                  (loop for i = (mtcg-hit 0) then (mtcg-hit (1+ i))
                        while (< i n)
                        do (let ((e (aref items i)))
                             (push (cons e (if (= (mtcg-code i) +mtc-ask+)
                                               :ask
                                               (let ((bs nil))
                                                 (loop for v in (third e) for k from 0
                                                       for part = (mtcg-bind i k)
                                                       unless (= part +mtc-unset+)
                                                         do (push (cons v (aref parts part)) bs))
                                                 bs)))
                                   out))))))))
      (nreverse out)))

  (defvar *rewrite-index* nil
    "(rewrites opens table any): *REWRITES* (the list REWRITE-INDEX was made from) under the unify hook
     whose UNIFY-HOOK-OPENS is OPENS, by what their pattern needs of a form: TABLE (head . length) -> the
     entries (MATCH-ENTRY) of the rewrites whose pattern is such a form, ANY those of the others; an
     entry's item (i . rewrite), I its place in *REWRITES*")

  (defun rewrite-index ()
    "*REWRITE-INDEX*, made again when *REWRITES* or the unify hook changed"
    (let ((opens (unify-hook-opens)))
      (unless (and *rewrite-index* (eq (first *rewrite-index*) *rewrites*) (eq (second *rewrite-index*) opens))
        (let ((table (make-hash-table :test 'equal)) (any nil) (i 0))
          (dolist (r *rewrites*)
            (destructuring-bind (name vars pattern &rest more) r
              (declare (ignore name more))
              (let* ((e (match-entry (cons i r) pattern vars opens))
                     (shape (fourth e)))
                (if (and (eq (car shape) :form) (eq (car (third shape)) :eq) (symbolp (second (third shape))))
                    (push e (gethash (cons (second (third shape)) (second shape)) table))
                    (push e any))))
            (incf i))
          (maphash (lambda (k v) (setf (gethash k table) (nreverse v))) table)
          (setq *rewrite-index* (list *rewrites* opens table (nreverse any)))))
      *rewrite-index*))

  (defun rewrites-of (expr)
    "the forms EXPR rewrites to: those of the rewrites whose pattern binds EXPR (REWRITE-APPLIES), in the
     order of *REWRITES*, matched as one batch (BATCH-MATCH)"
    (let* ((index (rewrite-index))
           (mine (and (consp expr) (symbolp (car expr)) (listp (cdr (last expr)))
                      (gethash (cons (car expr) (length expr)) (third index))))
           (hits (sort (batch-match (list mine (fourth index)) expr) #'< :key (lambda (h) (car (first (car h)))))))
      (loop for (e . answer) in hits
            for b = (destructuring-bind (name vars pattern replacement &optional widths) (cdr (first e))
                      (declare (ignore name replacement))
                      (cond ((eq answer :ask) (rewrite-applies vars pattern widths expr))
                            ((or (null widths)
                                 (rewrite-widths-hold-p
                                  widths
                                  (lambda (v) (let ((x (cdr (assoc v answer)))) (and (integerp x) x)))
                                  (lambda (v) (uwidth (cdr (assoc v answer))))))
                             answer)
                            (t :fail)))
            unless (eq b :fail)
              collect (sublis b (fourth (cdr (first e)))))))

  (defun rewrite-normal (expr names)
    "EXPR with the rewrites NAMES applied bottom-up wherever they match (the
     first that matches at each node): a normal form for an expression whose
     parts the cover sees only under views it cannot see through"
    (if (or (atom expr) (eq (car expr) 'quote))
        expr
        (let ((x (cons (car expr) (mapcar (lambda (y) (rewrite-normal y names)) (cdr expr)))))
          (loop for (name vars pattern replacement widths) in *rewrites*
                when (member name names)
                  do (let ((b (rewrite-applies vars pattern widths x)))
                       (unless (eq b :fail) (return-from rewrite-normal (rewrite-normal (sublis b replacement) names)))))
          x)))

  (defun explicit-conditions (form)
    "(if TEST a b) as (if (= (b2i TEST) 1) a b), recursively"
    (cond ((atom form) form)
          ((eq (car form) 'quote) form)
          ((and (eq (car form) 'if) (= (length form) 4)
                (not (and (consp (second form)) (eq (car (second form)) '=)
                          (eql (third (second form)) 1))))
           (list 'if (list '= (list 'b2i (explicit-conditions (second form))) 1)
                 (explicit-conditions (third form)) (explicit-conditions (fourth form))))
          (t (mapcar #'explicit-conditions form))))

  (defvar *tile-source* (lambda () nil) "a function returning the tile set (a pair binds its own)")
  (defvar *bind-target* nil
    "a function (tile var kind subtree) -> the expression to cover for an
     operand bound to SUBTREE, or :reject; nil: the subtree itself")
  (defvar *leaf-p* nil
    "a function (expr kind leaves) -> true when EXPR is a free operand of
     KIND; nil: lane leaves and immediates of kind :u32")
  (defvar *alternatives* 'vocabulary-alternatives
    "a function (expr kind) -> other spellings of EXPR with the same value as
     an operand of KIND (a 64-bit value is its own (wrap 64 ...)): the core's
     identities (VOCABULARY-ALTERNATIVES); nil: none")

  (defvar *cover-retry-cycles* nil
    "true for a host whose tiles turn a lane of one kind into the same lane of another (a
     bitcast: a tile whose body is its operand): there a cover can meet the expression it is
     covering (the cycle guard), and a failure met that way is not the expression's for good, so
     it is not kept. Other hosts keep every failure, which is cheaper")

  (defvar *cover-cycle* nil
    "set when a cover met an expression whose own cover was under way")

  (defvar *cover-cycle-keys* nil
    "the pending tokens ((:pending . key) ...) of the covers under way that the
     cover being made met (a cycle), its own left out: what a cover kept in
     *COVER-SCRATCH* depends on")

  (defvar *cover-scratch* nil
    "((memo . table) ...), an entry for each memo table that has a cover from
     the top (COVER) under way: the covers that met a cycle during it (TABLE
     is nil until the first is kept). Such a cover left out the ways through
     an expression whose cover was under way, so it is true only there. Each
     keeps the covers under way that it met (*COVER-CYCLE-KEYS*). A failure is
     covered again at most once where one of those has found a plan since
     (COVER-FOUND-P), as the way through that one is open now: the SPU's SFX on
     A64, (- y x (- 1 c)), its y - x first met under the cover of
     (wrap 32 (- y x)), kept no cover, and the subtraction lost to
     SUB-IS-ADD-COMPLEMENT's add of the complement, 4516 -> 6273 (4015 with the
     failure covered again). The memo table keeps only the other covers, so a
     cover from the top gives the same plan whatever was covered before. A
     cover with another memo table (a lane's body, with its own operands) is a
     cover from the top of its own: it does not read these")

  (defvar *cover-revalidate* t
    "nil while a failure kept in *COVER-SCRATCH* is covered again (COVER-1): the
     covers under it read what is kept. A cover from the top of another memo
     table (COVER-0) covers its own failures again: it is the same cover there
     as anywhere, and the memo table under way may keep what it gave")

  (defun merge-cycle-keys (keys into)
    "add each still-pending token in KEYS to INTO, deduplicated by EQ"
    (dolist (k keys into)
      (when (eq (car k) :pending)
        (pushnew k into :test #'eq))))

  (defun cover-found-p (memo scratch key)
    "has the cover of KEY, under way when a failure kept in SCRATCH met it, found a plan since: in MEMO or in
     SCRATCH, with a cost"
    (let ((m (gethash key memo)))
      (or (and (consp m) (not (eq (car m) :pending)) (car m) t)
          (let ((s (gethash key scratch))) (and s (first s) t)))))

  (defun cover-keep (memo key cost plan)
    "keep the cover of KEY: in MEMO when it met no cycle, else in MEMO's table
     of *COVER-SCRATCH* with the still-pending covers under way it met and
     whether it was already revalidated (a failure met that way not at all
     when *COVER-RETRY-CYCLES*)"
    (cond ((not *cover-cycle*)
           (setf (gethash key memo) (cons cost plan)))
          (t
           (remhash key memo)
           (unless (and (null cost) *cover-retry-cycles*)
             (let ((entry (assoc memo *cover-scratch* :test #'eq))
                   (deps (and *cover-cycle-keys* (merge-cycle-keys *cover-cycle-keys* nil))))
               (setf (gethash key (or (cdr entry) (setf (cdr entry) (make-hash-table :test 'equal))))
                     (list cost plan deps (not *cover-revalidate*))))))))

  (defvar *static-p* nil
    "a function (expr) -> true when EXPR is known when a guest instruction is
     translated (built of its fields); nil: nothing is. A (if TEST a b) whose
     TEST is static is covered as (:static TEST plan-a plan-b): the emitter
     decides, and a branch with no cover (nil) makes the instruction not
     native when it is the one taken")

  (defvar *leaf-cost* nil
    "a function (expr kind) -> what using leaf EXPR as an operand of KIND
     costs (a constant in a register must be loaded); nil: leaves are free")

  (defvar *call-cost* nil
    "a function (fn) -> what calling helper FN costs (a host table's :call-cost);
     nil: 1000")

  (defvar *never-static*
    '(mem-read mem-write wmem-read wmem-write smem-read smem-write le-mem le-store word-mem word-store)
    "forms whose value is not known when an instruction is translated; host
     layers add their own secondary-space memory forms via REGISTER-HOST-SPACE-MEMORY")

  (defvar *host-space-reads* nil
    "((op-name . address-width) ...): host linear secondary-space load forms
     registered by host layers (REGISTER-HOST-SPACE-MEMORY)")

  (defvar *host-space-writes* nil
    "((op-name . address-width) ...): host linear secondary-space store forms
     registered by host layers (REGISTER-HOST-SPACE-MEMORY)")

  (defun register-host-space-memory (read-op write-op &key (address-width 64))
    "register READ-OP and WRITE-OP as a host's linear secondary-space memory
     access forms: marks READ-OP sized (*SIZED-FORMS*), both non-static
     (*NEVER-STATIC*), and records their address width for prove.lisp and region.lisp"
    (when read-op
      (pushnew read-op *sized-forms*)
      (pushnew read-op *never-static*)
      (let ((n (symbol-name read-op)))
        (setq *host-space-reads* (cons (cons n address-width)
                                       (remove-if (lambda (e) (string= (car e) n)) *host-space-reads*)))))
    (when write-op
      (pushnew write-op *never-static*)
      (let ((n (symbol-name write-op)))
        (setq *host-space-writes* (cons (cons n address-width)
                                        (remove-if (lambda (e) (string= (car e) n)) *host-space-writes*)))))
    (values read-op write-op))

  (defun host-space-read-bits (name)
    "address width in bits of registered host secondary-space load form NAME (a string), or nil"
    (when (stringp name)
      (dolist (e *host-space-reads* nil)
        (when (string= (car e) name) (return (cdr e))))))

  (defun host-space-write-bits (name)
    "address width in bits of registered host secondary-space store form NAME (a string), or nil"
    (when (stringp name)
      (dolist (e *host-space-writes* nil)
        (when (string= (car e) name) (return (cdr e))))))

  (defvar *tile-index* nil
    "(tiles opens table): the tiles of *TILE-SOURCE* (TILES) under the unify hook whose UNIFY-HOOK-OPENS is
     OPENS, by their result kind and the shape of their body (TILE-KEY): (kind key) -> their entries
     (MATCH-ENTRY, TILE-ENTRY)")

  ;; ---- host tables ---------------------------------------------------------------
  ;; A host ISA declares once, as a table, what every pair onto it uses
  ;; (Liz's choices 1 and 10); the cover's hooks above are bound from it
  ;; (WITH-ISEL-HOST). The keys, each a function or a symbol naming one:
  ;;
  ;;   :tiles         () -> the tiles the cover chooses from
  ;;   :search-tiles  () -> every tile a plan may hold (the search's and the
  ;;                  prover's: x86's forms the recompiler cannot emit yet);
  ;;                  :tiles when absent
  ;;   :lane-cover    (expr kind leaves memo) -> cost and plan of EXPR, a
  ;;                  VMAP or a whole-register logic form, covered lane by
  ;;                  lane with the tiles' lane bodies
  ;;                  (*LANE-COVER*); absent: a vmap is matched whole only
  ;;   :leaf-p :cost :leaf-cost :call-cost :unify-hook :bind-target
  ;;                  *LEAF-P*, *TILE-COST*, *LEAF-COST*, *CALL-COST*, *UNIFY-HOOK*,
  ;;                  *BIND-TARGET*
  ;;   :tile-local-choice (tile bindings) -> the name of the local choice
  ;;                  (NOTE-LOCAL-CHOICE) a match of TILE under BINDINGS is, or nil
  ;;                  (*TILE-LOCAL-CHOICE*); absent: no tile's match is one
  ;;   :operand       (kind expr) -> the operand as a tile sees it (PLAN-EXPR)
  ;;   :memory        (:order o :read r :write w :address-width n [:word-bits wb :word-bytes kb] [:base b :offset-width ow]):
  ;;                  the host's accesses to guest memory. Byte-addressed hosts use (r n a) and
  ;;                  (w n a v) in byte order O at N-bit addresses (with :base B, at the host
  ;;                  address (wrap N (+ (:reg B) (wrap OW a))), e.g. the PPU's lwzx and lwbrx);
  ;;                  word-addressed hosts declare :word-bits WB (and optionally :word-bytes KB,
  ;;                  defaulting to the largest power of 2 <= floor(WB/8)), lowering sub-word
  ;;                  loads to shift/mask reads and sub-word stores to read-modify-write stores
  ;;                  (HOST-MEMORY-MODEL)
  ;;   :write-kind    (target) -> the cover's kind of a write to TARGET
  ;;                  (WRITE-KIND); absent: the kind from the target's form
  ;;   :trap-tiles    () -> tiles that trap themselves (their :traps: x86's
  ;;                  DIV), offered only to an instruction with trap
  ;;                  conditions (front.lisp, *TRAP-GUESTS*); absent: none
  ;;   :trap-extend   (trap effects) -> TRAP, an instruction's trap conditions,
  ;;                  with the host's own where it leaves the instruction to
  ;;                  the interpreter (x86: -2^63 by -1); absent: TRAP
  ;;   :emitter       what writes a plan as host code (x86: the recompiler's
  ;;                  GEN-EMITTER; SPIR-V: one SSA step's instruction)
  ;;   :fenv :policy  a SPIR-V host's float environment and policy (spv.lisp),
  ;;                  read by the run-time translator
  ;;   :tile-bytes    (op) -> the bytes of tile operation OP's host code, from
  ;;                  the host's encoder (x86, i386) or its forms times the
  ;;                  fixed length its DEFCONTROL declares (A64,
  ;;                  FIXED-INSN-BYTES), nil when it does not know them
  ;;                  (PLAN-BYTES, the last rule of a tie: COVER-BETTER-P);
  ;;                  absent: no tie is decided by length
  ;;
  ;; A function loaded after isel (the recompiler's) is named (package name).

  (defvar *isel-hosts* nil "((name . table) ...): the hosts DEFINE-ISEL-HOST declared")
  (defvar *isel-host-entries* nil "((name key value) ...): host-table entries attached via DEFINE-ISEL-HOST-ENTRY")

  (defun merge-host-entries (name table)
    "TABLE with any DEFINE-ISEL-HOST-ENTRY entries for NAME whose key TABLE does not already bind"
    (let ((out table))
      (dolist (e *isel-host-entries* out)
        (when (and (eq (first e) name) (eq (getf out (second e) :absent) :absent))
          (setq out (list* (second e) (third e) out))))))

  (defun register-host-memory-ops (table)
    "register any :space-read / :space-write ops declared in TABLE's :memory plist"
    (let ((mem (getf table :memory)))
      (when (and (consp mem) (or (getf mem :space-read) (getf mem :space-write)))
        (register-host-space-memory (getf mem :space-read) (getf mem :space-write)
                                    :address-width (or (getf mem :space-address-width) 64)))))

  (defun define-isel-host-entry (name key value)
    "attach KEY -> VALUE to host NAME's table (immediately when defined, and merged by DEFINE-ISEL-HOST)"
    (setq *isel-host-entries*
          (cons (list name key value)
                (remove-if (lambda (e) (and (eq (first e) name) (eq (second e) key))) *isel-host-entries*)))
    (let ((hit (assoc name *isel-hosts*)))
      (when (and hit (eq (getf (cdr hit) key :absent) :absent))
        (setf (cdr hit) (list* key value (cdr hit)))))
    value)

  (defmacro define-isel-host (name &rest table)
    "declare host NAME's table (the keys above)"
    `(eval-when (:compile-toplevel :load-toplevel :execute)
       (let ((tbl (merge-host-entries ',name
                                      (list ,@(loop for (k v) on table by #'cddr
                                                    append (list k (if (keywordp k) `',v v)))))))
         (register-host-memory-ops tbl)
         (setq *isel-hosts* (cons (cons ',name tbl)
                                  (remove ',name *isel-hosts* :key #'car))))
       ',name))

  (defun isel-host (name)
    "the table of host NAME (DEFINE-ISEL-HOST)"
    (or (cdr (assoc name *isel-hosts*))
        (error "no host table ~S: the hosts are ~S" name (mapcar #'car *isel-hosts*))))

  (defun host-entry (host key &optional (default nil default-p))
    "HOST's (a table) entry KEY as a function, DEFAULT when it has none"
    (let ((v (getf host key :absent)))
      (cond ((and (consp v) (= (length v) 2) (stringp (second v)))
             (let ((s (and (find-package (first v)) (find-symbol (second v) (first v)))))
               (unless (and s (fboundp s))
                 (error "the host table's ~S is ~A::~A, which is not loaded" key (first v) (second v)))
               (symbol-function s)))
            ((not (eq v :absent)) (if (and v (symbolp v)) (symbol-function v) v))
            (default-p default)
            (t (error "the host table has no ~S: its keys are ~S" key
                      (loop for k in host by #'cddr collect k))))))

  (defvar *isel-host* nil "the host table WITH-ISEL-HOST bound")

  (defvar *lane-cover* nil
    "a function (expr kind leaves memo) -> cost and plan of a VMAP covered lane
     by lane (a host table's :lane-cover); nil: none")

  (defvar *tile-local-choice* nil
    "a function (tile bindings) -> the name of the local choice (NOTE-LOCAL-CHOICE) a match of TILE under
     BINDINGS is, or nil (a host table's :tile-local-choice): COVER-1 notes it when the tile's cover is the
     best of its node, and takes no such match while the choice is off (COVER's second cover); nil: none")

  (defmacro with-isel-host ((host) &body body)
    "BODY with the cover's hooks bound from HOST, a table (*ISEL-HOST*)"
    (let ((h (gensym "HOST")))
      `(let* ((,h ,host) (*isel-host* ,h)
              (*tile-source* (host-entry ,h :tiles))
              (*leaf-p* (host-entry ,h :leaf-p nil))
              (*tile-cost* (host-entry ,h :cost *tile-cost*))
              (*plan-cost* (host-entry ,h :plan-cost nil))
              (*leaf-cost* (host-entry ,h :leaf-cost nil))
              (*call-cost* (host-entry ,h :call-cost nil))
              (*unify-hook* (host-entry ,h :unify-hook nil))
              (*tile-local-choice* (host-entry ,h :tile-local-choice nil))
              (*bind-target* (host-entry ,h :bind-target nil))
              (*lane-cover* (host-entry ,h :lane-cover nil))
              (*alternatives* (host-entry ,h :alternatives *alternatives*)))
         ,@body)))

  (defun host-memory-model (x host &optional guest)
    "X, an expression of the ISA GUEST, with its accesses to memory
     (MEM-READ, MEM-WRITE in flat memory; WMEM-READ, WMEM-WRITE and
     SMEM-READ, SMEM-WRITE in a declared secondary space DEFMEM :space)
     written as HOST's (its table's :memory): at the address wrapped to the
     space's width, swapped when the orders differ. With :base, a flat access
     uses the base register plus the guest's address wrapped to :offset-width
     bits. When :memory declares :word-bits (a word-addressed host), flat
     byte/halfword/word accesses lower to word loads with shift/mask and
     read-modify-write word stores"
    (let ((mem (getf host :memory)))
      (unless mem (return-from host-memory-model x))
      (destructuring-bind (&key ((:order horder)) read write address-width
                                word-bits word-bytes space-read space-write base offset-width)
          mem
        (let* ((gspace (and guest (let ((m (core::find-mem guest nil))) (and m (getf m :space)))))
               (horder (or horder :le))
               (aw (or address-width 32))
               (wread (or read 'word-mem))
               (wwrite (or write 'word-store))
               (k (and word-bits
                       (or word-bytes
                           (let ((b (floor word-bits 8)))
                             (if (<= b 1) 1 (ash 1 (1- (integer-length b))))))))
               (pow2-p (and k (> k 0) (= (logand k (1- k)) 0)))
               (shift-k (and pow2-p (1- (integer-length k)))))
          (labels ((order (o default) (if o (let ((core::*isa-context* guest)) (core::mem-order-key o nil)) default))
                   (swap (n o default v) (if (or (= n 8) (eq (order o default) horder)) v `(bswap ,n ,v)))
                   (wrap-if (w e) (if (and (consp e) (eq (car e) 'wrap) (integerp (second e)) (<= (second e) w))
                                      e
                                      `(wrap ,w ,e)))
                   (at (a) (if base
                               `(wrap ,address-width (+ (:reg ,base) ,(wrap-if (or offset-width address-width) a)))
                               (wrap-if address-width a)))
                   (waddr (a)
                     (let ((a (if aw `(wrap ,aw ,a) a)))
                       (cond ((= k 1) a)
                             (pow2-p `(ash ,a ,(- shift-k)))
                             (t `(floor ,a ,k)))))
                   (wlane (a)
                     (let ((a (if aw `(wrap ,aw ,a) a)))
                       (cond ((= k 1) 0)
                             (pow2-p `(wrap ,shift-k ,a))
                             (t `(mod ,a ,k)))))
                   (wshift (n a)
                     (let ((bytes (floor n 8)))
                       (cond ((= bytes k) 0)
                             ((eq horder :be) `(ash (- ,(- k bytes) ,(wlane a)) 3))
                             (t `(ash ,(wlane a) 3)))))
                   (word-read-form (n a gorder)
                     (let ((wb (* 8 k)))
                       (cond
                         ((<= n wb)
                          (let* ((wa (waddr a))
                                 (wval `(,wread ,word-bits ,k ,horder ,wa))
                                 (raw (if (= n wb)
                                          (if (= n word-bits) wval `(wrap ,n ,wval))
                                          `(wrap ,n (ash ,wval (- ,(wshift n a)))))))
                            (swap n gorder :be raw)))
                         ((= (mod n wb) 0)
                          ;; Multi-word guest read (e.g. 64-bit load across two 4-byte packed words)
                          (let* ((m (floor n wb))
                                 (wa (waddr a))
                                 (parts (loop for i below m
                                              for wi = (if (= i 0) wa `(+ ,wa ,i))
                                              for pos = (if (eq horder :be) (- m 1 i) i)
                                              for piece = `(wrap ,wb (,wread ,word-bits ,k ,horder ,wi))
                                              collect (if (= pos 0) piece `(ash ,piece ,(* pos wb))))))
                            (swap n gorder :be (cons 'logior parts))))
                         (t `(mem-read ,n ,a ,gorder)))))
                   (word-write-form (n a v gorder)
                     (let ((wb (* 8 k)))
                       (if (<= n wb)
                           (let* ((wa (waddr a))
                                  (v0 (if (= n 8) `(wrap 8 ,v) (swap n gorder :be `(wrap ,n ,v)))))
                             (if (= n wb)
                                 `(,wwrite ,word-bits ,k ,horder ,wa
                                           ,(if (= n word-bits) v0 `(wrap ,word-bits ,v0)))
                                 (let* ((sh (wshift n a))
                                        (mask (1- (ash 1 n)))
                                        (old `(,wread ,word-bits ,k ,horder ,wa)))
                                   `(,wwrite ,word-bits ,k ,horder ,wa
                                             (wrap ,word-bits
                                                   (logior (wrap ,word-bits
                                                                 (logand ,old (wrap ,word-bits (lognot (ash ,mask ,sh)))))
                                                           (wrap ,word-bits (ash ,v0 ,sh))))))))
                           `(mem-write ,n ,a ,v ,gorder))))
                   (walk (y)
                     (cond ((atom y) y)
                           ((eq (car y) 'quote) y)
                           ((and word-bits (eq (car y) 'mem-read) (integerp (second y)) (= (mod (second y) 8) 0))
                            (word-read-form (second y) (walk (third y)) (fourth y)))
                           ((and word-bits (eq (car y) 'mem-write) (integerp (second y)) (= (mod (second y) 8) 0))
                            (word-write-form (second y) (walk (third y)) (walk (fourth y)) (fifth y)))
                           ((and (eq (car y) 'mem-read) (integerp (second y)))
                            (swap (second y) (fourth y) :be
                                  `(,read ,(second y) ,(at (walk (third y))))))
                           ((and (eq (car y) 'mem-write) (integerp (second y)))
                            (let ((n (second y)))
                              `(,write ,n ,(at (walk (third y)))
                                       ,(if (= n 8) (wrap-if 8 (walk (fourth y))) (swap n (fifth y) :be (walk (fourth y)))))))
                           ((and space-read (eq (car y) 'wmem-read) (integerp (second y)))
                            (let ((a (walk (third y))))
                              (swap (second y) (fourth y) :le
                                    `(,space-read ,(second y) ,(if gspace `(wrap ,gspace ,a) `(wrap 64 ,a)) :wide))))
                           ((and space-write (eq (car y) 'wmem-write) (integerp (second y)))
                            (let ((n (second y)) (a (walk (third y))))
                              `(,space-write ,n ,(if gspace `(wrap ,gspace ,a) `(wrap 64 ,a))
                                             ,(if (= n 8) `(wrap 8 ,(walk (fourth y))) (swap n (fifth y) :le (walk (fourth y))))
                                             :wide)))
                           ((and space-read (eq (car y) 'smem-read) (integerp (second y)) (integerp (fourth y)))
                            (let ((n (second y)) (bits (fourth y)))
                              (swap n (fifth y) :le
                                    `(,space-read ,n (wrap ,bits ,(walk (third y))) ,bits))))
                           ((and space-write (eq (car y) 'smem-write) (integerp (second y)) (integerp (fifth y)))
                            (let ((n (second y)) (bits (fifth y)))
                              `(,space-write ,n (wrap ,bits ,(walk (third y)))
                                             ,(if (= n 8) `(wrap 8 ,(walk (fourth y))) (swap n (sixth y) :le (walk (fourth y))))
                                             ,bits)))
                           (t (cons (car y) (mapcar #'walk (cdr y)))))))
            (walk x))))))

  (defun tile-key (b)
    "a body's shape for the index: its head, and the head of its first
     operand, or of the second after a constant width ((b2i (< ...)) ->
     (b2i . <), (wrap 64 (rotl ...)) -> (wrap . rotl)); :any for an
     operand"
    (cond ((not (consp b)) :any)
          ((not (consp (cdr b))) (cons (car b) :any))
          (t (let ((sub (if (and (integerp (second b)) (consp (cddr b))) (third b) (second b))))
               (cons (car b)
                     ;; a view of an operand ((wrap 5 v), (sext 32 v)) may
                     ;; match a constant of another shape (the unify hook)
                     (if (and (consp sub) (symbolp (car sub)) (not (keywordp (car sub)))
                              (not (member (car sub) '(wrap sext logand)))
                              (not (and (eq (car sub) 'if) (consp (second sub)) (eq (car (second sub)) '=)
                                        (consp (second (second sub))) (eq (car (second (second sub))) 'bit-at))))
                         (car sub)
                         :any))))))

  ;; A host operation undefined for some operands, (if GUARD (undefined w) DEFINED), still covers a guest
  ;; form whose operands are provably outside GUARD: DEFINED is the pattern, and the guard under the
  ;; binding must be false for every value of the bound operands (a shift by (logand b 31) is below the
  ;; width). Otherwise it never matches (match.lisp: a defined guest result is never made undefined).
  (defun tile-defined-body (tile)
    "-> the body a tile matches with, and the guard under which it is undefined (nil: none)"
    (let ((b (getf tile :body)))
      (if (and (consp b) (eq (car b) 'if) (= (length b) 4) (consp (third b))
               (member (car (third b)) '(undefined undefined-behavior)))
          (values (fourth b) (second b))
          (values b nil))))

  (defvar *branch-facts* nil
    "((expr lo lo-strict hi hi-strict) ...): finite binary32 float intervals
     known along the current runtime IF branch (COVER-1 -> GUARD-FALSE-P)")

  (defun f32-bits-real (u)
    "monotonic signed integer order of finite binary32 pattern U (-0 and +0 both 0), or nil for Inf/NaN"
    (when (and (integerp u) (<= 0 u #xFFFFFFFF) (< (ldb (byte 31 0) u) #x7F800000))
      (let ((mag (ldb (byte 31 0) u)))
        (if (logbitp 31 u) (- mag) mag))))

  (defun f32-bits-const (x)
    "exact rational value if X is a finite binary32 constant (or FDAZ of one), else nil"
    (cond ((integerp x) (f32-bits-real x))
          ((and (consp x) (eq (car x) 'fdaz) (eq (second x) :f32) (= (length x) 3) (integerp (third x)))
           (let ((c (third x)))
             (and (<= 0 c #xFFFFFFFF)
                  (f32-bits-real (if (< 0 (ldb (byte 31 0) c) #x00800000) (logand c #x80000000) c)))))
          (t nil)))

  (defun strip-invariant-fdaz (x)
    "strip outer FDAZ layers whose operand is already flushed or integral (never subnormal)"
    (if (and (consp x) (eq (car x) 'fdaz) (eq (second x) :f32) (= (length x) 3)
             (consp (third x)) (member (car (third x)) '(fround-int fdaz fftz))
             (eq (second (third x)) :f32))
        (strip-invariant-fdaz (third x))
        x))

  (defun interval-intersect (f1 f2)
    (destructuring-bind (lo1 ls1 hi1 hs1) f1
      (destructuring-bind (lo2 ls2 hi2 hs2) f2
        (let ((lo lo1) (ls ls1) (hi hi1) (hs hs1))
          (when lo2
            (cond ((null lo) (setq lo lo2 ls ls2))
                  ((> lo2 lo) (setq lo lo2 ls ls2))
                  ((and (= lo2 lo) ls2) (setq ls t))))
          (when hi2
            (cond ((null hi) (setq hi hi2 hs hs2))
                  ((< hi2 hi) (setq hi hi2 hs hs2))
                  ((and (= hi2 hi) hs2) (setq hs t))))
          (list lo ls hi hs)))))

  (defun interval-hull (a b)
    (destructuring-bind (lo1 ls1 hi1 hs1) a
      (destructuring-bind (lo2 ls2 hi2 hs2) b
        (let ((lo (and lo1 lo2 (cond ((< lo1 lo2) lo1) ((> lo1 lo2) lo2) (t lo1))))
              (ls (and lo1 lo2 (cond ((< lo1 lo2) ls1) ((> lo1 lo2) ls2) (t (and ls1 ls2)))))
              (hi (and hi1 hi2 (cond ((> hi1 hi2) hi1) ((< hi1 hi2) hi2) (t hi1))))
              (hs (and hi1 hi2 (cond ((> hi1 hi2) hs1) ((< hi1 hi2) hs2) (t (and hs1 hs2))))))
          (values lo ls hi hs)))))

  (defun float-branch-facts (test truth)
    "finite float interval facts implied when TEST evaluates to TRUTH (only T: an
     ordered compare false can still be a NaN)"
    (when (and truth (consp test))
      (let ((c (if (and (eq (car test) '=) (= (length test) 3) (eql (third test) 1)) (second test) test)))
        (when (and (consp c) (eq (car c) 'b2i) (= (length c) 2)) (setq c (second c)))
        (cond ((and (consp c) (member (car c) '(and logand)))
               (loop for sub in (cdr c) append (float-branch-facts sub t)))
              ((and (consp c) (member (car c) '(flt fle)) (eq (second c) :f32) (= (length c) 4))
               (let* ((strict (eq (car c) 'flt))
                      (a (third c)) (b (fourth c))
                      (ra (f32-bits-const a)) (rb (f32-bits-const b)))
                 (cond ((and rb (not ra)) (list (list (strip-invariant-fdaz a) nil nil rb strict)))
                       ((and ra (not rb)) (list (list (strip-invariant-fdaz b) ra strict nil nil)))
                       (t nil))))
              (t nil)))))

  (defun float-interval-of (x)
    "-> (values lo lo-strict hi hi-strict) for binary32 form X, from *BRANCH-FACTS*,
     constants, safe (if cond a b) selects, or FDAZ preserving an interval containing 0"
    (let ((cval (f32-bits-const x)))
      (when cval
        (return-from float-interval-of (values cval nil cval nil))))
    (let ((k (strip-invariant-fdaz x)))
      (when (and (consp k) (eq (car k) 'fdaz) (eq (second k) :f32) (= (length k) 3))
        (when (and (consp (third k)) (eq (car (third k)) 'if) (= (length (third k)) 4))
          (return-from float-interval-of
            (float-interval-of `(if ,(second (third k))
                                    (fdaz :f32 ,(third (third k)))
                                    (fdaz :f32 ,(fourth (third k)))))))
        (multiple-value-bind (lo ls hi hs) (float-interval-of (third k))
          (when (and lo hi (or (< lo 0) (and (= lo 0) (not ls)))
                     (or (> hi 0) (and (= hi 0) (not hs))))
            (return-from float-interval-of (values lo ls hi hs)))))
      (when (and (consp k) (eq (car k) 'if) (= (length k) 4))
        (let ((facts (float-branch-facts (second k) t)))
          (when facts
            (multiple-value-bind (lo1 ls1 hi1 hs1)
                (let ((*branch-facts* (append facts *branch-facts*)))
                  (float-interval-of (third k)))
              (multiple-value-bind (lo2 ls2 hi2 hs2) (float-interval-of (fourth k))
                (multiple-value-bind (lo ls hi hs)
                    (interval-hull (list lo1 ls1 hi1 hs1) (list lo2 ls2 hi2 hs2))
                  (when (or lo hi)
                    (return-from float-interval-of (values lo ls hi hs)))))))))
      (let ((cur (list nil nil nil nil)))
        (dolist (f *branch-facts* (values (first cur) (second cur) (third cur) (fourth cur)))
          (when (equal (first f) k)
            (setq cur (interval-intersect cur (cdr f))))))))

  (defun guard-true-p (g)
    "is guard expression G provably true under *BRANCH-FACTS*?"
    (cond ((not (consp g)) nil)
          ((eq (car g) 'not) (guard-false-p (second g)))
          ((eq (car g) 'and) (every #'guard-true-p (cdr g)))
          ((eq (car g) 'or) (some #'guard-true-p (cdr g)))
          ((and (eq (car g) '=) (= (length g) 3) (eql (third g) 1)
                (consp (second g)) (member (car (second g)) '(flt fle))
                (eq (second (second g)) :f32) (= (length (second g)) 4))
           (let* ((cmp (second g)) (strict (eq (car cmp) 'flt))
                  (ra (f32-bits-const (third cmp))) (rb (f32-bits-const (fourth cmp))))
             (cond ((and ra rb) (if strict (< ra rb) (<= ra rb)))
                   ((and ra (not rb))
                    (multiple-value-bind (lo ls hi hs) (float-interval-of (fourth cmp))
                      (declare (ignore hi hs))
                      (and lo (or (> lo ra) (and (= lo ra) (or (not strict) ls))))))
                   ((and rb (not ra))
                    (multiple-value-bind (lo ls hi hs) (float-interval-of (third cmp))
                      (declare (ignore lo ls))
                      (and hi (or (< hi rb) (and (= hi rb) (or (not strict) hs))))))
                   (t nil))))
          (t nil)))

  (defun guard-false-p (g)
    "G (a guard with the operands bound) is false for every value: (>= x n)
     with x provably below n, (> x n) with x provably n or below (SPIR-V's
     OpBitFieldUExtract at a static offset and count); (= x k) for unequal
     integer constants (including (ones w)), float bounds from *BRANCH-FACTS*,
     and (not ...)/(and ...)/(or ...) composed from them"
    (flet ((const-int (x)
             (let ((s (simp x)))
               (cond ((integerp s) s)
                     ((and (consp s) (eq (car s) 'ones) (integerp (second s)))
                      (1- (ash 1 (second s))))
                     (t nil)))))
      (cond ((not (consp g)) nil)
            ((eq (car g) 'not) (guard-true-p (second g)))
            ((eq (car g) 'or) (every #'guard-false-p (cdr g)))
            ((eq (car g) 'and) (some #'guard-false-p (cdr g)))
            ((and (eq (car g) 'fnan-p) (eq (second g) :f32) (= (length g) 3))
             (multiple-value-bind (lo ls hi hs) (float-interval-of (third g))
               (declare (ignore ls hs))
               (or lo hi)))
            ((and (eq (car g) 'finf-p) (eq (second g) :f32) (= (length g) 3))
             (multiple-value-bind (lo ls hi hs) (float-interval-of (third g))
               (declare (ignore ls hs))
               (and lo hi)))
            ((and (eq (car g) '=) (= (length g) 3))
             (let ((a (const-int (second g))) (b (const-int (third g))))
               (and a b (/= a b))))
            ((and (member (car g) '(>= >)) (integerp (third g)))
             (let ((x (simp (second g))) (n (third g)) (strict (eq (car g) '>)))
               (if (integerp x)
                   (if strict (<= x n) (< x n))
                   (or (let ((w (uwidth x))) (and w (if strict (<= (1- (ash 1 w)) n) (<= (ash 1 w) n))))
                       (multiple-value-bind (lo hi) (const-range x)
                         (declare (ignore lo))
                         (and hi (if strict (<= hi n) (< hi n))))))))
            ((and (member (car g) '(< <=)) (integerp (third g)))
             (let ((x (simp (second g))) (n (third g)) (strict (eq (car g) '<)))
               (if (integerp x)
                   (if strict (>= x n) (> x n))
                   (or (let ((w (uwidth x))) (and w (if strict (>= 0 n) (> 0 n))))
                       (multiple-value-bind (lo hi) (const-range x)
                         (declare (ignore hi))
                         (and lo (if strict (>= lo n) (> lo n))))))))
            (t nil))))

  (defvar *tile-entries* (make-hash-table :test 'eq)
    "tile -> its entry (MATCH-ENTRY), made once for a tile that many sets hold (a lane cover's tiles are a
     set made again at each cover, of the same tiles), again where the hook changed")

  (defun tile-entry (tile body opens)
    "TILE's entry (MATCH-ENTRY): BODY over its params under the hook of OPENS (*TILE-ENTRIES*)"
    (let ((e (gethash tile *tile-entries*)))
      (if (and e (eq (fifth e) opens))
          e
          (setf (gethash tile *tile-entries*) (match-entry tile body (getf tile :params) opens)))))

  (defun tile-buckets (expr kind)
    "the entries (MATCH-ENTRY) of the tiles of result KIND whose body could match EXPR, as lists: those
     of its shape, those whose first operand is an operand (any shape below the head), and bare operands,
     in that order. A tile whose body is an operand's view matches more than its shape (the unify hook):
     those are kept with every head they can match"
    (let ((tiles (funcall *tile-source*)) (opens (unify-hook-opens)))
      (unless (and *tile-index* (eq (first *tile-index*) tiles) (eq (second *tile-index*) opens))
        (let ((table (make-hash-table :test 'equal)))
          (dolist (tl (reverse tiles))
            (let* ((body (tile-defined-body tl))
                   (k (tile-key body)))
              (push (tile-entry tl body opens) (gethash (list (getf tl :rkind) k) table))))
          (setq *tile-index* (list tiles opens table))))
      (let ((k (tile-key expr)) (table (third *tile-index*)))
        (if (eq k :any)
            (list (gethash (list kind :any) table))
            (list (gethash (list kind k) table)
                  (and (not (eq (cdr k) :any)) (gethash (list kind (cons (car k) :any)) table))
                  (gethash (list kind :any) table))))))

  (defun tiles-by-op (tiles &optional memo)
    "MEMO when it is the table of TILES, else TILES's table: (TILES . an EQUAL table of each operation's
     first tile), the tile a search of TILES finds"
    (if (and memo (eq (car memo) tiles))
        memo
        (let ((by-op (make-hash-table :test 'equal)))
          (dolist (tl (reverse tiles) (cons tiles by-op))
            (setf (gethash (getf tl :op) by-op) tl)))))

  (defvar *length-ties* t "may COVER-BETTER-P decide a tie by length (PLAN-SHORTER-P)")
  (defvar *length-tie-count* 0 "how many ties COVER-BETTER-P decided by length")
  (defvar *cover-top* t "is the next COVER one from the top, not a subtree's of a cover under way")
  (defvar *local-choices* nil
    "the names of the choices a cover hook made in this cover by a subtree's price alone (NOTE-LOCAL-CHOICE)")
  (defvar *local-choices-off* nil "the names of the local choices a cover hook must not make (COVER's second cover)")

  (defvar *local-choice-plans* nil "the plans the local choices of this cover gave (NOTE-LOCAL-CHOICE)")

  (defun note-local-choice (name plan)
    "a cover hook took choice NAME (permute.lisp: a byte move for a gather) because its subtree, PLAN, is
     cheaper: COVER covers again from the top without it, when its whole plan holds PLAN, and keeps the
     cheaper whole plan"
    (push plan *local-choice-plans*)
    (pushnew name *local-choices*))

  (defun plan-holds-p (plan parts)
    "is one of PARTS (an EQUAL table of plans, or nil) a subplan of PLAN?"
    (let ((seen (make-hash-table :test 'eq)))
      (labels ((walk (p)
                 (cond ((null parts) nil)
                       ((gethash p parts) t)
                       ((or (atom p) (gethash p seen)) nil)
                       (t (setf (gethash p seen) t)
                          (some #'walk (cdr p))))))
        (walk plan))))

  (defun local-choice-off-p (name)
    "must a cover hook not take choice NAME now (COVER's second cover)?"
    (and (member name *local-choices-off*) t))

  (defun cover-better-p (cost plan best best-plan kind &optional over-rewrite rewrite)
    "is a cover of COST by PLAN better than BEST's, BEST-PLAN's: cheaper, or at the same cost:
     cheaper as a tree (WRITES-TREE-COST) where the host prices a plan as a block
     (*PLAN-COST*), as the block can hide what one more form costs where the rest of the write's forms
     pay for it (the SPU's CBX: its mask as VPAND with a vector constant and as AND r64, imm32 before its
     VMOVQ price 3016 both, the write then 4363 and 4030); and at the same cost and tree cost, a tile's
     cover over a rewritten spelling's (OVER-REWRITE: BEST came from REWRITES-OF), which a tie must not
     choose (REWRITE: PLAN came from REWRITES-OF); last, of two plans that tie on all these, the shorter
     host code (PLAN-SHORTER-P: the PPU's VSRO, its AND 15 as AND r/m64, imm8 and as AND r/m64, imm32,
     the same price, the first three bytes shorter; COVER keeps such a tie only where the whole costs
     no more)"
    (or (null best) (< cost best)
        (and (= cost best) best-plan
             (let ((tree (and *plan-cost*
                              (flet ((tree (p) (writes-tree-cost (list (cons nil p))
                                                                 (lambda (target) (declare (ignore target)) kind))))
                                (- (tree plan) (tree best-plan))))))
               (or (and tree (< tree 0))
                   (and (or (null tree) (= tree 0))
                        (or over-rewrite
                            (and *length-ties* (not rewrite) (plan-shorter-p plan best-plan kind)
                                 (incf *length-tie-count*)))))))))

  (defun fixed-insn-bytes (isa)
    "-> the bytes of each instruction of ISA, the :insn-bytes of its DEFCONTROL (src/core/flow.lisp), or nil for
     an ISA of variable-length instructions (:variable) or of no declared control flow"
    (let ((b (getf (find-control isa nil) :insn-bytes)))
      (and (integerp b) b)))

  (defun plan-bytes-1 (plan kind)
    "PLAN-BYTES's walk: -> the bytes, the operations of no known length, and the leaves (:leaf x kind)
     that the plan loads, not yet sorted by *LEAF-COST* (the price of a leaf is asked only where two
     lengths differ: most of a cover's ties are of leaves, and on a host with no :plan-cost, A64, the
     prices took about 70% more time in isel_spua64's search); nil when the host gives no length. A plan that
     is a leaf alone is not walked"
    (let ((f (and *isel-host* (host-entry *isel-host* :tile-bytes nil))) (unknown nil) (leaves nil))
      (cond
        ((null f) nil)
        ((eq (car plan) :leaf) (values 0 nil (list (list :leaf (second plan) kind))))
        (t
         (values (reduce #'+ (walk-shared (list (cons nil plan)) (lambda (target) (declare (ignore target)) kind)
                                          (lambda (p k first args)
                                            (cond ((eq first :static) (max (or (first args) 0) (or (second args) 0)))
                                                  ((null first) 0)
                                                  ((eq (car p) :leaf) (push (list :leaf (second p) k) leaves) 0)
                                                  ((eq (car p) :call) (push p unknown) 0)
                                                  (t (let ((n (funcall f (second p))))
                                                       (unless n (push (second p) unknown))
                                                       (+ (or n 0) (reduce #'+ args :initial-value 0)))))))
                         :initial-value 0)
                 unknown leaves)))))

  (defun priced-leaves (leaves)
    "the leaves (:leaf x kind) of LEAVES that the host prices (*LEAF-COST* > 0: a constant loaded into a
     register), whose length is not known"
    (and *leaf-cost* (remove-if-not (lambda (l) (> (funcall *leaf-cost* (second l) (third l)) 0)) leaves)))

  (defun plan-bytes (plan kind)
    "-> the bytes of PLAN's host code (a value of KIND) by the host's :tile-bytes, and the operations
     of no known length, or nil when the host gives no length: a subplan computed again counted once
     (WALK-SHARED), a static choice its longer branch, a free leaf none (a register, an immediate), a
     leaf the host prices (*LEAF-COST*: a constant loaded into a register) of no known length"
    (multiple-value-bind (n unknown leaves) (plan-bytes-1 plan kind)
      (and n (values n (append (priced-leaves leaves) unknown)))))

  (defun plan-shorter-p (plan other kind)
    "is PLAN's host code shorter than OTHER's (PLAN-BYTES), where the host knows the length of each
     operation of both, or both have the same operations of no known length"
    (multiple-value-bind (a ua la) (plan-bytes-1 plan kind)
      (multiple-value-bind (b ub lb) (plan-bytes-1 other kind)
        (and a b (< a b)
             (let ((ua (append (priced-leaves la) ua)) (ub (append (priced-leaves lb) ub)))
               (and (= (length ua) (length ub))
                    (every (lambda (u) (= (count u ua :test #'equal) (count u ub :test #'equal))) ua)))))))

  (defun cover (expr kind leaves memo)
    "-> cost and plan of the cheapest cover of EXPR as a lane of KIND; LEAVES
     are the free operands. A plan is (:leaf x) or (:op name kind plan...).
     From the top, where a tie was decided by length (in MEMO's covers, its key :LENGTH-TIE): the
     cover again without those ties, kept when it is cheaper. A tie decides a subtree alone, and the
     host's price of the whole (*PLAN-COST*) can count a subplan two forms share once: the shorter
     subtree can share less (an M68K NOT.B's Z and N flags: MOVZX then XOR, and NOT then AND, tie,
     but only NOT is the Z test's operand too).
     The same for a choice a cover hook made by its subtree's price (NOTE-LOCAL-CHOICE): the host's price
     of the whole is not the sum of its subtrees' (x86's MCA), so a subtree that is cheaper alone can
     make the whole dearer (the SPU's ROTQBY: its count's byte moved by VPALIGNR, not read by VPEXTRD;
     a tile's match the host names so too, *TILE-LOCAL-CHOICE*: x86's byte shift by a static count).
     When the whole plan holds such a subtree, the cover again without those choices (*LOCAL-CHOICES-OFF*),
     kept when its whole price is lower"
    (if (not *cover-top*)
        (cover-0 expr kind leaves memo)
        (unwind-protect
             (let ((*cover-top* nil) (n *length-tie-count*) (*local-choices* nil) (*local-choice-plans* nil))
               (multiple-value-bind (c p) (cover-0 expr kind leaves memo)
                 (when (> *length-tie-count* n) (setf (gethash :length-tie memo) t))
                 (when *local-choices*
                   (setf (gethash :local-choices memo) (union *local-choices* (gethash :local-choices memo)))
                   (let ((h (or (gethash :local-plans memo)
                                (setf (gethash :local-plans memo) (make-hash-table :test 'equal)))))
                     (dolist (lp *local-choice-plans*) (setf (gethash lp h) t))))
                 (multiple-value-bind (c p)
                     (if (and c (gethash :length-tie memo))
                         (multiple-value-bind (c0 p0)
                             (let ((*length-ties* nil)) (cover-0 expr kind leaves (make-hash-table :test 'equal)))
                           (if (and c0 (< c0 c)) (values c0 p0) (values c p)))
                         (values c p))
                   ;; (only when the whole plan holds what a local choice gave: a choice the plan does not use
                   ;; did not make it dearer, and a second cover costs as much as the first)
                   (let ((off (and c (plan-holds-p p (gethash :local-plans memo))
                                   (set-difference (gethash :local-choices memo) *local-choices-off*))))
                     (if (and c off)
                         (multiple-value-bind (c1 p1)
                             (let ((*local-choices-off* (append off *local-choices-off*)))
                               (cover-0 expr kind leaves (make-hash-table :test 'equal)))
                           (if (and c1 (if *plan-cost*
                                           (< (funcall *plan-cost* p1 kind) (funcall *plan-cost* p kind))
                                           (< c1 c)))
                               (values c1 p1)
                               (values c p)))
                         (values c p))))))
          (when (and (null *cover-scratch*) (>= (hash-table-count memo) *memo-limit*))
            (clrhash memo)))))

  (defun cover-0 (expr kind leaves memo)
    "COVER's cover of EXPR, with MEMO's table of the covers that meet a cycle (*COVER-SCRATCH*)"
    (if (assoc memo *cover-scratch* :test #'eq)
        (cover-1 expr kind leaves memo)
        ;; (the covers under way it meets are its memo's, which another memo's covers do not depend on; and it
        ;; covers its own failures again even while another memo's failure is covered again: the cover that
        ;; asked for it may keep what it gives in that memo, so it must give its plan alone, isel_coverreval)
        (let ((*cover-scratch* (cons (cons memo nil) *cover-scratch*))
              (*cover-cycle* nil)
              (*cover-cycle-keys* nil)
              (*cover-revalidate* t))
          (cover-1 expr kind leaves memo))))

  (defvar *held-leaves* nil
    "the leaves ((kind . leaf-plan) ...) that the rest of the plan holds already (COVER-WHOLE): a host
     whose plan cost prices a constant's load (x86's pool constants) prices these as free, as the plan
     loads each once")

  (defun cover-whole (expr kind leaves memo)
    "COVER of EXPR, then, for a host that names the leaves a plan loads (:held-leaves, a function
     (plan kind) -> ((kind . leaf-plan) ...)), the cover again with those leaves held (*HELD-LEAVES*):
     the cover chooses one subtree at a time, so a subtree priced with a constant that the rest of the
     plan loads anyway pays for it again, and can lose to a path that shares nothing. The cheaper of the
     two plans by the host's whole-plan price, which loads each constant once, at the same price the
     shorter (PLAN-SHORTER-P)"
    (multiple-value-bind (c p) (cover expr kind leaves memo)
      (let* ((f (and c *plan-cost* *isel-host* (host-entry *isel-host* :held-leaves nil)))
             (held (and f (funcall f p kind))))
        (if (null held)
            (values c p)
            (multiple-value-bind (c2 p2)
                (let ((*held-leaves* held)) (cover expr kind leaves (make-hash-table :test 'equal)))
              (if (and c2 (not (equal p2 p)))
                  (let ((whole (funcall *plan-cost* p kind)) (whole2 (funcall *plan-cost* p2 kind)))
                    (if (or (< whole2 whole) (and (= whole2 whole) (plan-shorter-p p2 p kind)))
                        (values (+ c (- whole2 whole)) p2)
                        (values c p)))
                  (values c p)))))))

  (defun cover-branch (x test truth kind leaves memo)
    "COVER of X, a branch of a choice on the static TEST taken when TEST is TRUTH: under what the test
     says of the ranges of what it compares (TEST-RANGES, *RANGE-FACTS*: a shift count below 32 there is
     its five low bits, UNIFY), in a memo of its own when it says something, as a cover made under it is
     true only in that branch"
    (let ((facts (test-ranges test truth)))
      (if facts
          (let ((*range-facts* (append facts *range-facts*)))
            (cover x kind leaves (make-hash-table :test 'equal)))
          (cover x kind leaves memo))))

  (defun tile-match (tile expr &optional (b :ask))
    "the bindings under which TILE's body is EXPR (UNIFY under the pair's hook where B is :ask, else B),
     where the tile is defined there (its guard false: TILE-DEFINED-BODY), else :fail"
    (multiple-value-bind (body guard) (tile-defined-body tile)
      (let ((b (if (eq b :ask)
                   (let ((*unify-expr* expr))
                     (unify body expr (getf tile :params) nil))
                   b)))
        (if (or (eq b :fail) (null guard) (guard-false-p (sublis b guard))) b :fail))))

  (defun tile-matches (expr kind)
    "((tile . bindings) ...): the tiles of result KIND that match EXPR (TILE-MATCH), in the order of
     TILE-BUCKETS, matched as one batch (BATCH-MATCH): the match of each candidate reads EXPR, the tile
     and the pair's hooks alone, never a cover or what the match of another candidate left, so the
     items may be matched in any order with the same answers. COVER-1 then covers each match's
     operands in this order, and a later match replaces the best only where it is better
     (COVER-BETTER-P): of two equal covers the first tile in this order wins, a canonical order that no
     match changes"
    (loop for (e . answer) in (batch-match (tile-buckets expr kind) expr)
          for b = (tile-match (first e) expr answer)
          unless (eq b :fail)
            collect (cons (first e) b)))

  (defun cover-1 (expr kind leaves memo)
    (let ((key (list expr kind)))
      (multiple-value-bind (hit found) (gethash key memo)
        (when found
          (when (and (consp hit) (eq (car hit) :pending))
            (setq *cover-cycle* t)
            (pushnew hit *cover-cycle-keys* :test #'eq)
            (return-from cover-1 (values nil nil)))
          (return-from cover-1 (values (car hit) (cdr hit)))))
      ;; a node the cover computes: work an effort budget counts (core's EFFORT-CHECK, worker.lisp)
      (effort-check)
      (let ((scratch (cdr (assoc memo *cover-scratch* :test #'eq))))
        (when scratch
          (multiple-value-bind (hit found) (gethash key scratch)
            (when found
              ;; a failure: true only while no cover under way that it met has since found a plan
              ;; (covered again at most once: FOURTH HIT marks already revalidated; what that cover
              ;; reads is kept as it is)
              (if (or (first hit) (fourth hit) (not *cover-revalidate*)
                      (notany (lambda (k) (and (null (car k)) (cover-found-p memo scratch (cdr k))))
                              (third hit)))
                  (progn
                    (setq *cover-cycle* t)
                    (when (third hit)
                      (setq *cover-cycle-keys* (merge-cycle-keys (third hit) *cover-cycle-keys*)))
                    (return-from cover-1 (values (first hit) (second hit))))
                  (progn
                    (remhash key scratch)
                    (let ((*cover-revalidate* nil))
                      (return-from cover-1 (cover-1 expr kind leaves memo)))))))))
      (let ((pending (cons :pending key)))
        (setf (gethash key memo) pending) ; cycle guard
        (let ((best nil) (best-plan nil) (outer *cover-cycle*) (outer-keys *cover-cycle-keys*) (rewritten nil))
          (setq *cover-cycle* nil *cover-cycle-keys* nil)
          (when (if *leaf-p*
                    (funcall *leaf-p* expr kind leaves)
                    (and (eq kind :u32)
                         (or (member expr leaves) (integerp expr)
                             (and (consp expr) (not (mentions-p expr leaves))
                                  (not (mentions-p expr '(if)))))))
            (let ((lp (list :leaf expr)))
              (setq best (if *plan-cost*
                             (funcall *plan-cost* lp kind)
                             (if *leaf-cost* (funcall *leaf-cost* expr kind) 0))
                    best-plan lp)))
          ;; an immediate that does not fit; a register of an operand file (a kind (:rf F w), host.lisp) is
          ;; covered by tiles as a GPR is
          (when (and (consp kind) (not (eq (car kind) :rf)) (null best))
            (setf (car pending) nil
                  (gethash key memo) (cons nil nil)
                  *cover-cycle* outer
                  *cover-cycle-keys* outer-keys)
            (return-from cover-1 (values nil nil)))
          ;; a choice made when the instruction is translated
          (when (and (null best) *static-p* (consp expr) (eq (car expr) 'if) (= (length expr) 4)
                     (funcall *static-p* (second expr)))
            (multiple-value-bind (ca pa) (cover-branch (third expr) (second expr) t kind leaves memo)
              (multiple-value-bind (cb pb) (cover-branch (fourth expr) (second expr) nil kind leaves memo)
                (let ((c (and (or ca cb) (max (or ca 0) (or cb 0)))))
                  (setf (car pending) nil)
                  (cover-keep memo key c (and c (list :static (second expr) pa pb)))
                  (setq *cover-cycle* (or outer *cover-cycle*)
                        *cover-cycle-keys* (if *cover-cycle-keys*
                                               (merge-cycle-keys *cover-cycle-keys* outer-keys)
                                               outer-keys))
                  (return-from cover-1 (values c (and c (list :static (second expr) pa pb))))))))
          ;; a 0/1 flag as a lane: select 1 or 0 on the condition
          (when (and (eq kind :u32) (consp expr) (eq (car expr) 'b2i))
            (multiple-value-bind (c plan) (cover `(if (= ,expr 1) 1 0) kind leaves memo)
              (when (and c (cover-better-p c plan best best-plan kind))
                (setq best c best-plan plan))))
          ;; a lane map (or a whole-register logic form), lane by lane with the
          ;; tiles' lane bodies
          (when (and *lane-cover* (consp expr) (member (car expr) '(vmap vsplat logand logior logxor wrap bswap dpb ash ldb bit-field rotl)))
            (multiple-value-bind (c plan) (funcall *lane-cover* expr kind leaves memo)
              ;; priced as the tiles' plans below are, by the host's plan cost when it has one
              (let ((c (if (and c *plan-cost*) (funcall *plan-cost* plan kind) c)))
                (when (and c (cover-better-p c plan best best-plan kind))
                  (setq best c best-plan plan)))))
          (when *alternatives*
            (dolist (r (funcall *alternatives* expr kind))
              (multiple-value-bind (c plan) (cover r kind leaves memo)
                (when (and c (cover-better-p c plan best best-plan kind))
                  (setq best c best-plan plan)))))
          ;; (each simplified before its tests are made explicit: a test the simplifier decides, a constant
          ;; divisor's zerop, is gone rather than a select the host may have no tile for)
          (dolist (r (rewrites-of expr))
            (multiple-value-bind (c plan) (cover (simp (explicit-conditions (simp r))) kind leaves memo)
              (when (and c (cover-better-p c plan best best-plan kind nil t))
                (setq best c best-plan plan rewritten t))))
          (unless (eql best 0)
            (dolist (m (tile-matches expr kind))
              (let* ((tile (car m)) (b (cdr m))
                     ;; a match the host names a local choice (*TILE-LOCAL-CHOICE*): none while it is off
                     (lc (and *tile-local-choice* (funcall *tile-local-choice* tile b))))
                (let ((total (funcall *tile-cost* (getf tile :op) (getf tile :rkind))) (plans nil)
                      (ok (not (and lc (local-choice-off-p lc)))))
                  (loop for p in (getf tile :params) for k in (getf tile :okinds)
                        while ok
                        do (let* ((sub (assoc p b))
                                  (target (and sub (if *bind-target*
                                                       (funcall *bind-target* tile p k (cdr sub))
                                                       (cdr sub)))))
                             (if (or (null sub) (eq target :reject))
                                 (setq ok nil)
                                 (multiple-value-bind (c plan) (cover target k leaves memo)
                                   (if c (progn (incf total c) (push plan plans)) (setq ok nil))))))
                  (when ok
                    (let* ((cand (list* :op (getf tile :op) kind (getf tile :okinds) (nreverse plans)))
                           (cost (if *plan-cost* (funcall *plan-cost* cand kind) total)))
                      (when (cover-better-p cost cand best best-plan kind rewritten)
                        (setq best cost best-plan cand rewritten nil)
                        (when lc (note-local-choice lc cand)))))))))
          (setf (car pending) nil)
          (cover-keep memo key best best-plan)
          (setq *cover-cycle* (or outer *cover-cycle*)
                *cover-cycle-keys* (if *cover-cycle-keys*
                                       (merge-cycle-keys *cover-cycle-keys* outer-keys)
                                       outer-keys))
          (values best best-plan)))))
  (defun plan-children (plan)
    "the sub-plans of PLAN: a form's operands, a static choice's branches"
    (case (car plan)
      (:leaf nil)
      (:static (remove nil (cddr plan)))
      (t (cddddr plan))))

  ;; ---- subplans a variant computes once -----------------------------------------
  ;; The tree cover plans each write as a tree, so a value two forms read (a
  ;; compare's operands under each of its bits, a mask under each blend) is
  ;; in it twice. Whoever walks a variant's plans (its cost, its listing, the
  ;; recompiler's emitters) takes a repeated subplan once: WALK-SHARED says
  ;; which occurrence is the first. Only a value held in a register is
  ;; shared (an operand of kind :i64 or :v128, leaves too: a guest register
  ;; or a constant loaded once), and only where the first occurrence is
  ;; always computed before: not from inside a static choice's branch to
  ;; outside it.

  (defun write-order (writes)
    "WRITES as they are computed: the stores last"
    (append (remove-if (lambda (w) (member (caar w) '(:store :sstore))) writes)
            (remove-if-not (lambda (w) (member (caar w) '(:store :sstore))) writes)))

  (defvar *walk-static* 0 "inside WALK-SHARED: how many static choices' branches the node being walked is in")

  (defvar *walk-order* nil
    "the order WALK-SHARED and PLAN-OPS take a form's operands in: nil, the tile's; else a function of
     the form -> its operands' indices in the order they are computed (the emitter's: src/rec/gen.lisp)")

  (defun ordered-operands (p)
    "form P's operands as (index operand kind), in the order *WALK-ORDER* computes them"
    (let ((ops (loop for c in (cddddr p) for k in (fourth p) for i from 0 collect (list i c k))))
      (if *walk-order* (mapcar (lambda (i) (nth i ops)) (funcall *walk-order* p)) ops)))

  (defun plan-id-table (plans)
    "eq hash table mapping every subplan node in PLANS to a canonical integer ID
     so structurally EQUAL subplans share the same ID in O(DAG) time"
    (let ((ids (make-hash-table :test 'eq))
          (interned (make-hash-table :test 'equal))
          (next 0))
      (labels ((id-of (p)
                 (cond ((null p) 0)
                       ((gethash p ids))
                       ;; a call is one value, as WALK-SHARED walks it: no operands to number
                       ((member (car p) '(:leaf :call))
                        (setf (gethash p ids)
                              (or (gethash p interned) (setf (gethash p interned) (incf next)))))
                       ((eq (car p) :static)
                        (let ((key (list :static (second p) (id-of (third p)) (id-of (fourth p)))))
                          (setf (gethash p ids)
                                (or (gethash key interned) (setf (gethash key interned) (incf next))))))
                       (t
                        (let ((key (list* (second p) (third p) (fourth p)
                                          (mapcar #'id-of (cddddr p)))))
                          (setf (gethash p ids)
                                (or (gethash key interned) (setf (gethash key interned) (incf next)))))))))
        (dolist (p plans ids) (id-of p)))))

  (defun walk-shared (writes kind-of fn &optional start enter)
    "walk the plans of WRITES ((target . plan) ...) in the order they are
     computed, calling (FN node kind first args) at each form and leaf after
     its operands: KIND the kind it is a value of (KIND-OF gives a target's),
     FIRST nil when the same value was computed before on every path here
     (its operands are then not walked), ARGS what FN returned for each
     operand. A static choice calls (FN node kind :static (a b)), and its
     branches are walked with *WALK-STATIC* one more. START,
     when given, is called with each write before its plan, ENTER with a
     form and its kind before its operands are walked. -> FN's result
     for each write's root"
    (let ((seen (make-hash-table :test 'equal))
          (ids (plan-id-table (mapcar #'cdr writes))))
      (labels ((before-p (def path) (loop for x on path thereis (eq x def)))
               (key-of (kind p) (cons kind (gethash p ids)))
               (known (key path)
                 (some (lambda (def) (or (null def) (before-p def path))) (gethash key seen)))
               (operands (p path)
                 "FN's results for form P's operands, walked in the order they are computed, in their own order"
                 (let ((out (make-list (length (cddddr p)))))
                   (loop for (i c k) in (ordered-operands p) do (setf (nth i out) (walk c k path)))
                   out))
               (walk (p kind path)
                 (cond ((null p) nil)
                       ((eq (car p) :static)
                        (funcall fn p kind :static
                                 (let ((*walk-static* (1+ *walk-static*)))
                                   (list (walk (third p) kind (cons (list p 1) path))
                                         (walk (fourth p) kind (cons (list p 2) path))))))
                       ((not (member kind '(:i64 :v128)))
                        (when (and enter (not (member (car p) '(:leaf :call)))) (funcall enter p kind))
                        (funcall fn p kind t (and (not (member (car p) '(:leaf :call))) (operands p path))))
                       ((known (key-of kind p) path) (funcall fn p kind nil nil))
                       (t
                        (when (and enter (not (member (car p) '(:leaf :call)))) (funcall enter p kind))
                        (let ((args (and (not (member (car p) '(:leaf :call))) (operands p path))))
                          (push path (gethash (key-of kind p) seen))
                          (funcall fn p kind t args))))))
        (loop for w in (write-order writes)
              collect (progn (when start (funcall start w))
                             (walk (cdr w) (funcall kind-of (car w)) nil))))))

  (defun writes-tree-cost (writes kind-of)
    "the cost of WRITES' plans as trees under the host's cost model
     (*TILE-COST*, *LEAF-COST*); a static choice costs its dearer branch"
    (labels ((cost (p kind)
               (cond ((null p) 0)
                     ((eq (car p) :leaf) (if *leaf-cost* (funcall *leaf-cost* (second p) kind) 0))
                     ((eq (car p) :call) (if *tile-cost* (funcall *tile-cost* (list :call (second p)) kind) 0))
                     ((eq (car p) :static) (max (cost (third p) kind) (cost (fourth p) kind)))
                     (t (+ (funcall *tile-cost* (second p) (third p))
                           (loop for c in (cddddr p) for k in (fourth p) sum (cost c k)))))))
      (loop for w in writes sum (cost (cdr w) (funcall kind-of (car w))))))

  (defun writes-share-saving (writes kind-of)
    "what computing WRITES' repeated subplans once saves, at least 0: the
     host's measure (:share-saving, a host that prices a plan as a block),
     else the tile costs of the repeated work"
    (let ((f (and *isel-host* (host-entry *isel-host* :share-saving nil))))
      (max 0 (if f
                 (funcall f writes kind-of)
                 (- (writes-tree-cost writes kind-of) (writes-shared-cost writes kind-of))))))

  (defun writes-shared-cost (writes kind-of)
    "the cost of WRITES' plans under the host's cost model (*TILE-COST*,
     *LEAF-COST*), a repeated subplan counted once; a static choice costs
     its dearer branch"
    (let ((total 0))
      (dolist (c (walk-shared writes kind-of
                              (lambda (p kind first args)
                                (cond ((eq first :static) (list :max (first args) (second args)))
                                      ((null first) 0)
                                      ((eq (car p) :leaf) (if *leaf-cost* (funcall *leaf-cost* (second p) kind) 0))
                                      ((eq (car p) :call) (if *tile-cost* (funcall *tile-cost* (list :call (second p)) kind) 0))
                                      (t (cons (funcall *tile-cost* (second p) (third p)) args)))))
                 total)
        (labels ((sum (x)
                   (cond ((null x) 0)
                         ((numberp x) x)
                         ((eq (car x) :max) (max (sum (second x)) (sum (third x))))
                         (t (reduce #'+ (mapcar #'sum x))))))
          (incf total (sum c))))))

  (defun writes-ssa (writes kind-of)
    "WRITES' plans as SSA, one list a write in the order given: ((%n op
     operand...) ...), operands %m or leaves, a static choice (%n :static
     test %a %b); a subplan computed before is its %m, in any later write
     too (WALK-SHARED)"
    (let ((n 0) (names nil) (lists nil))
      (walk-shared writes kind-of
                   (lambda (p kind first args)
                     (flet ((name () (intern (format nil "%~D" (incf n)) :isel)))
                       (cond ((eq first :static)
                              (let ((v (name)))
                                (push (list v :static (second p) (first args) (second args)) (cdr (first lists)))
                                v))
                             ((eq (car p) :leaf) (second p))
                             ((eq (car p) :call)
                              (let ((v (list :call (second p))))
                                (push v (cdr (first lists)))
                                v))
                             ((null first) (cdr (assoc (cons kind p) names :test #'equal)))
                             (t (let ((v (name)))
                                  (push (list* v (second p) args) (cdr (first lists)))
                                  (push (cons (cons kind p) v) names)
                                  v)))))
                   (lambda (w) (push (list w) lists)))
      (mapcar (lambda (w) (reverse (cdr (assoc w lists :test #'eq)))) writes)))

  (defun plan-ssa (plan)
    "one plan as SSA (WRITES-SSA of it alone, a value in a general register)"
    (first (writes-ssa (list (cons '(:gpr nil) plan)) (lambda (target) (declare (ignore target)) :i64))))

  (defun writes-ops (writes kind-of)
    "the host operations WRITES' plans compute, in order, a repeated subplan's once"
    (let ((out nil))
      (walk-shared writes kind-of
                   (lambda (p kind first args)
                     (declare (ignore kind args))
                     (when (and first (not (eq first :static)) (not (member (car p) '(:leaf :call))))
                       (push (second p) out))
                     nil))
      (nreverse out)))

  (defun plan-ops (plan)
    "the host operations of PLAN, in post order (both branches of a static choice)"
    (cond ((null plan) nil)
          ((member (car plan) '(:leaf :call)) nil)
          ((eq (car plan) :static) (append (plan-ops (third plan)) (plan-ops (fourth plan))))
          (t (append (mapcan (lambda (o) (plan-ops (second o))) (ordered-operands plan)) (list (second plan))))))

  (defun plan-static-guards (plan)
    "the conditions under which PLAN has a cover: for each static choice with
     a missing branch, along the choices that lead to it"
    (let ((out nil))
      (labels ((walk (p path)
                 (when (and p (eq (car p) :static))
                   (let ((c (second p)))
                     (cond ((null (third p)) (push (if path `(or (not (and ,@path)) (not ,c)) `(not ,c)) out))
                           ((null (fourth p)) (push (if path `(or (not (and ,@path)) ,c) c) out)))
                     (walk (third p) (cons c path))
                     (walk (fourth p) (cons `(not ,c) path))))
                 (when (and p (not (member (car p) '(:leaf :call :static))))
                   (dolist (q (cddddr p)) (walk q path)))))
        (walk plan nil))
      (nreverse out)))

  (defun sublis-leaves (alist plan)
    (cond ((null plan) nil)
          ((eq (car plan) :leaf) (list :leaf (sublis alist (second plan))))
          ((eq (car plan) :call) plan)
          ((eq (car plan) :static)
           (list :static (sublis alist (second plan)) (sublis-leaves alist (third plan))
                 (sublis-leaves alist (fourth plan))))
          (t (list* (first plan) (second plan) (third plan) (fourth plan)
                    (mapcar (lambda (p) (sublis-leaves alist p)) (cddddr plan))))))

  ;; ---- verification: run the guest instruction and the plan on samples ----

  (defvar *seed* 12345)
  (defun rnd (bits)
    "a deterministic pseudo-random integer of BITS bits (ECL and ctil agree): takes the upper 16 bits of
     each 31-bit LCG step so small-field draws do not lock into period 2^k"
    (let ((r 0))
      (loop for i below (ceiling bits 16)
            do (setq *seed* (mod (+ (* *seed* 1103515245) 12345) 2147483648)
                     r (logior (ash r 16) (ash *seed* -15))))
      (ldb (byte bits 0) r))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *pure-fns* nil "functions whose calls are values (a front-end's state readers, symexec.lisp)")

  ;; ---- constants and their ranges ------------------------------------------

  (defvar *field-widths* nil
    "alist: PPU field -> width, for CONST-RANGE; PC (the instruction's
     address, known when it is translated) too")

  (defvar *range-leaf* nil
    "a function (x) -> n when the symbol leaf X lies in [0, 2^n) for CONST-RANGE (a lane
     cover's lane variables and the scalars it lifted), or nil")

  (defvar *const-range-memo* nil
    "hash table caching CONST-RANGE-1 results when *RANGE-FACTS* is nil")

  ;; ---- field immediates ------------------------------------------------------
  ;; A value built of an instruction's fields alone (A64's DecodeBitMasks: the masks of N, imms and immr)
  ;; is an immediate the translator computes when it translates the word. Few bits of fields take few
  ;; values, so its range is found exactly by computing it at each of them (FIELD-IMMEDIATE-RANGE), where
  ;; a range of its forms only bounds it: a replication, (* x (floor (ones 64) (ones e))), is below 2^64,
  ;; and the product of its operands' ranges is not.

  (defparameter *field-immediate-bits* 13
    "the most bits of fields an expression may read for FIELD-IMMEDIATE-RANGE to compute it at each of
     their values: 2^13 computations, the fields of a bitmask immediate (A64's N, immr, imms)")

  (defparameter *field-immediate-forms*
    '(+ - * 1+ 1- ash logand logior logxor lognot logcount integer-length ones wrap sext bit-at bit-field
      ldb byte if not and or = /= < <= > >= b2i min max abs floor truncate mod rem)
    "the forms FIELD-IMMEDIATE-RANGE computes: integer functions of integers, each defined at every value
     but a division by 0")

  (defparameter *field-immediate-divisions* '(floor truncate mod rem)
    "the forms of *FIELD-IMMEDIATE-FORMS* not defined at every value: a divisor of 0")

  (defparameter *field-immediate-rangeless* '(ones integer-length logcount floor truncate mod rem min max abs)
    "the forms of *FIELD-IMMEDIATE-FORMS* that CONST-RANGE-FORMS has no rule for: an expression with one of
     them and no range by its forms is computed (CONST-RANGE-1); one whose forms all have a rule keeps what
     they give, none included")

  (defparameter *field-immediate-max-bits* 512
    "the widest value FIELD-IMMEDIATE-RANGE computes: a shift or a product past it (a field as the count of
     a shift of a shift) stops the computation, and the expression has no range so")

  (defun field-immediate-reads (x &key (divisions t))
    "the fields X reads ((name . width) ..., of *FIELD-WIDTHS*), or :no when X is no field immediate: it
     reads something else (a register, a variable, the pc past *FIELD-IMMEDIATE-BITS*), has a form not of
     *FIELD-IMMEDIATE-FORMS* (with DIVISIONS nil, one of *FIELD-IMMEDIATE-DIVISIONS*), or a width that is
     no constant up to *FIELD-IMMEDIATE-MAX-BITS* (of WRAP, SEXT, BIT-FIELD, BYTE)"
    (let ((out nil))
      (labels ((no () (return-from field-immediate-reads :no))
               (width-ok (w) (and (integerp w) (<= 0 w *field-immediate-max-bits*)))
               (walk (y)
                 (cond ((integerp y))
                       ((member y '(t nil)))
                       ((symbolp y)
                        (let ((f (assoc y *field-widths*)))
                          (cond (f (unless (member f out :test #'eq) (push f out)))
                                ((and (not (keywordp y)) (constantp y) (integerp (symbol-value y))))
                                (t (no)))))
                       ((atom y) (no))
                       ((not (member (car y) *field-immediate-forms*)) (no))
                       ((and (not divisions) (member (car y) *field-immediate-divisions*)) (no))
                       ((and (member (car y) '(wrap sext)) (not (width-ok (second y)))) (no))
                       ((and (member (car y) '(bit-field)) (not (width-ok (fourth y)))) (no))
                       ((and (eq (car y) 'byte) (not (width-ok (second y)))) (no))
                       (t (mapc #'walk (cdr y))))))
        (walk x)
        (nreverse out))))

  (defun field-immediate-total (x)
    "X as FIELD-IMMEDIATE-RANGE computes it: each division (*FIELD-IMMEDIATE-DIVISIONS*) by 0 as 0, and a
     shift or a product whose value would pass *FIELD-IMMEDIATE-MAX-BITS* a throw to FIELD-IMMEDIATE"
    (labels ((wide (bits form)
               `(if (> ,bits ,*field-immediate-max-bits*) (throw 'field-immediate nil) ,form))
             (walk (x)
               (cond ((atom x) x)
                     ((eq (car x) 'ones)
                      (walk `(ash (lognot (ash -1 ,(second x))) ,(or (third x) 0))))
                     ((and (member (car x) *field-immediate-divisions*) (= (length x) 3))
                      (let ((d (gensym "D")))
                        `(let ((,d ,(walk (third x))))
                           (if (= ,d 0) 0 (,(car x) ,(walk (second x)) ,d)))))
                     ((and (eq (car x) 'ash) (= (length x) 3))
                      (let ((a (gensym "A")) (k (gensym "K")))
                        `(let ((,a ,(walk (second x))) (,k ,(walk (third x))))
                           ,(wide `(+ (integer-length ,a) ,k) `(ash ,a ,k)))))
                     ((and (eq (car x) '*) (cddr x))
                      (reduce (lambda (acc y)
                                (let ((a (gensym "A")) (b (gensym "B")))
                                  `(let ((,a ,acc) (,b ,(walk y)))
                                     ,(wide `(+ (integer-length ,a) (integer-length ,b)) `(* ,a ,b)))))
                              (cddr x) :initial-value (walk (second x))))
                     (t (cons (car x) (mapcar #'walk (cdr x)))))))
      (walk x)))

  (defun field-immediate-range (x &key (divisions t))
    "-> lo, hi of X, a field immediate (FIELD-IMMEDIATE-READS) of at most *FIELD-IMMEDIATE-BITS* bits of
     fields: X computed at each of their values, a division by 0 as 0 (DIVISIONS nil: none taken); nil
     when X is none, a value of it is no integer, or one passes *FIELD-IMMEDIATE-MAX-BITS*"
    (let ((fields (and (consp x) (field-immediate-reads x :divisions divisions))))
      (when (and (listp fields) (<= (reduce #'+ fields :key #'cdr) *field-immediate-bits*))
        (let* ((vars (mapcar #'car fields)) (widths (mapcar #'cdr fields))
               (fn (eval `(function (lambda ,vars (declare (ignorable ,@vars)) ,(field-immediate-total x)))))
               (lo nil) (hi nil))
          (catch 'field-immediate
            (dotimes (k (ash 1 (reduce #'+ widths)) (values lo hi))
              (let ((r (apply fn (let ((pos 0))
                                   (mapcar (lambda (w) (prog1 (ldb (byte w pos) k) (incf pos w))) widths)))))
                (unless (and (integerp r) (<= (integer-length r) *field-immediate-max-bits*)) (return nil))
                (setq lo (if lo (min lo r) r) hi (if hi (max hi r) r)))))))))

  (defun const-range (x)
    "-> lo, hi of the expression X (a constant's, a field's, a sum's of them ...), or nil when
     unknown; within what *RANGE-FACTS* say of X where a choice's test bounds it"
    (let ((fact (and *range-facts* (consp x) (cdr (assoc x *range-facts* :test #'equal)))))
      (if (null fact)
          (if (and *const-range-memo* (consp x) (null *range-facts*))
              (let ((m (gethash x *const-range-memo*)))
                (if (and m (eq (first m) *uwidth-leaf*) (eq (second m) *field-widths*) (eq (third m) *range-leaf*))
                    (values (fourth m) (fifth m))
                    (multiple-value-bind (lo hi) (const-range-1 x)
                      (memo-keep *const-range-memo* x (list *uwidth-leaf* *field-widths* *range-leaf* lo hi))
                      (values lo hi))))
              (const-range-1 x))
          (multiple-value-bind (lo hi) (const-range-1 x)
            (let ((lo (if (and lo (car fact)) (max lo (car fact)) (or lo (car fact))))
                  (hi (if (and hi (cdr fact)) (min hi (cdr fact)) (or hi (cdr fact)))))
              (and lo hi (values lo hi)))))))

  (defun test-ranges (test truth)
    "-> ((expr lo . hi) ...): what TEST being true (TRUTH) or false says of each expression it
     compares with a constant, through AND, OR and NOT (symexec writes (and p q) as (if p q nil)
     and (or p q) as (if p t q) or (if p p q))"
    (cond ((atom test) nil)
          ((and (eq (car test) 'if) (= (length test) 4))
           (destructuring-bind (p q r) (cdr test)
             (cond ((and (null r) truth) (append (test-ranges p t) (test-ranges q t)))
                   ((and (or (eq q t) (equal q p)) (not truth)) (append (test-ranges p nil) (test-ranges r nil)))
                   (t nil))))
          ((eq (car test) 'and) (and truth (loop for c in (cdr test) append (test-ranges c t))))
          ((eq (car test) 'or) (and (not truth) (loop for c in (cdr test) append (test-ranges c nil))))
          ((eq (car test) 'not) (test-ranges (second test) (not truth)))
          ((and (member (car test) '(> < >= <= =)) (= (length test) 3))
           (destructuring-bind (op a b) test
             ;; the constant on the right; with it on the left the comparison reads the other way
             (when (and (integerp a) (not (integerp b)))
               (psetq a b b a op (case op (> '<) (< '>) (>= '<=) (<= '>=) (t op))))
             (let ((eff (if truth op (case op (> '<=) (< '>=) (>= '<) (<= '>) (t nil)))))
               (cond ((and (integerp b) (consp a))
                      (case eff
                        (> (list (list* a (1+ b) nil)))
                        (>= (list (list* a b nil)))
                        (< (list (list* a nil (1- b))))
                        (<= (list (list* a nil b)))
                        (= (list (list* a b b)))
                        (t nil)))
                     ((and (member eff '(< <=))
                           (consp b) (eq (car b) '-) (= (length b) 3) (integerp (second b)))
                      (let* ((n (second b)) (x (third b))
                             (hi (if (eq eff '<) (1- n) n)))
                        (list (list* (list '+ x a) nil hi)
                              (list* (list '+ a x) nil hi))))
                     (t nil)))))
          (t nil)))

  (defun range-assume (x)
    "X with each sum or difference in it that is never negative where it stands, by the tests
     of the choices of X around it (TEST-RANGES), and whose width is not known without them,
     written (wrap w ...), w the width of its largest value there. The same value for every
     input: the wrap changes nothing in the branch it stands in, and the other branch does not
     read it. So a cover that reads one expression at a time knows the width a path gives"
    (cond ((or (atom x) (eq (car x) 'quote)) x)
          ((and (eq (car x) 'if) (= (length x) 4))
           ;; the test stands in the branch around this choice: read under that branch's facts
           (list 'if (range-assume (second x))
                 (let ((*range-facts* (append (test-ranges (second x) t) *range-facts*))) (range-assume (third x)))
                 (let ((*range-facts* (append (test-ranges (second x) nil) *range-facts*))) (range-assume (fourth x)))))
          ;; a sum already written with a width keeps it (the form this function makes)
          ((and (eq (car x) 'wrap) (integerp (second x)) (consp (third x)) (member (car (third x)) '(+ -)))
           (list 'wrap (second x) (cons (car (third x)) (mapcar #'range-assume (cdr (third x))))))
          (t (let ((y (cons (car x) (mapcar #'range-assume (cdr x)))))
               (if (and *range-facts* (member (car x) '(+ -)) (not (let ((*range-facts* nil)) (uwidth x))))
                   (multiple-value-bind (lo hi) (const-range x)
                     (if (and lo (>= lo 0)) (list 'wrap (max 1 (integer-length hi)) y) y))
                   y)))))

  (defun const-range-1 (x)
    "CONST-RANGE without the facts of the choices around X: the range of its forms (CONST-RANGE-FORMS),
     or a field immediate's own (FIELD-IMMEDIATE-RANGE) where they give one past 64 bits, or none and X has
     a form they have no rule for (*FIELD-IMMEDIATE-RANGELESS*)"
    (multiple-value-bind (lo hi) (const-range-forms x)
      (multiple-value-bind (l h) (and (consp x)
                                      (if lo
                                          (or (< lo (- (ash 1 63))) (>= hi (ash 1 64)))
                                          (mentions-p x *field-immediate-rangeless*))
                                      (field-immediate-range x))
        (cond (l (values l h))
              (lo (values lo hi))
              (t nil)))))

  (defun const-range-forms (x)
    "CONST-RANGE-1 by X's forms alone"
    (cond ((integerp x) (values x x))
          ((symbolp x)
           (let ((w (cdr (assoc x *field-widths*))))
             (cond (w (values 0 (1- (ash 1 w))))
                   ((and (not (keywordp x)) (constantp x) (integerp (symbol-value x)))
                    (values (symbol-value x) (symbol-value x)))
                   (t (let ((u (and *range-leaf* (funcall *range-leaf* x))))
                        (and u (values 0 (1- (ash 1 u)))))))))
          ((not (consp x)) nil)
          ((and (member (car x) '(:reg :rf :slot aref)) *uwidth-leaf* (funcall *uwidth-leaf* x))
           (let ((u (funcall *uwidth-leaf* x)))
             (values 0 (1- (ash 1 u)))))
          ((and (eq (car x) 'sext) (integerp (second x)))
           (values (- (ash 1 (1- (second x)))) (1- (ash 1 (1- (second x))))))
          ((and (eq (car x) 'wrap) (integerp (second x)))
           (multiple-value-bind (lo hi) (const-range (third x))
             (if (and lo (>= lo 0) (< hi (ash 1 (second x))))
                 (values lo hi)
                 (values 0 (1- (ash 1 (second x)))))))
          ((and (eq (car x) 'mod) (= (length x) 3) (integerp (third x)) (> (third x) 0))
           (multiple-value-bind (lo hi) (const-range (second x))
             (if (and lo (>= lo 0) (< hi (third x)))
                 (values lo hi)
                 (values 0 (1- (third x))))))
          ;; a bit, a test as an integer, and a float sign or comparison (0 or 1)
          ((or (member (car x) '(bit-at b2i))
               (and (member (car x) '(fsign flt fle feq funord)) (keywordp (second x))))
           (values 0 1))
          ((and (member (car x) '(bit-field)) (integerp (fourth x)))
           (values 0 (1- (ash 1 (fourth x)))))
          ;; a count of leading zeros of an n-bit value: at most n, at least n less the value's width
          ((and (eq (car x) 'clz) (integerp (second x)))
           (let ((w (uwidth (third x))))
             (values (if (and w (< w (second x))) (- (second x) w) 0) (second x))))
          ;; a shift by a constant, left or right: ASH is monotone in its value (a right shift
          ;; rounds down), so the range's ends shift to the new range's ends
          ((and (eq (car x) 'ash) (integerp (third x)))
           (multiple-value-bind (lo hi) (const-range (second x))
             (and lo (values (ash lo (third x)) (ash hi (third x))))))
          ;; a nonnegative value shifted left by a count known in a range (a field's: a CR field's
          ;; place): from the least shifted least to the most shifted most
          ((and (eq (car x) 'ash) (not (integerp (third x))))
           (multiple-value-bind (lo hi) (const-range (second x))
             (multiple-value-bind (klo khi) (const-range (third x))
               (and lo klo (>= lo 0) (>= klo 0) (<= khi 64)
                    (values (ash lo klo) (ash hi khi))))))
          ((eq (car x) '+)
           (labels ((clamp-diff-p (term a)
                      ;; a + min(w, n - a) <= n whenever 0 <= a <= n and w >= 0 (BFE/BFI bounds)
                      (and (consp term) (eq (car term) 'if) (= (length term) 4)
                           (consp (second term)) (eq (car (second term)) '<) (= (length (second term)) 3)
                           (let* ((w (second (second term)))
                                  (lim (third (second term))))
                             (and (consp lim) (eq (car lim) '-) (= (length lim) 3)
                                  (integerp (second lim)) (equal (third lim) a)
                                  (equal (third term) w) (equal (fourth term) lim)
                                  (multiple-value-bind (la ha) (const-range a)
                                    (multiple-value-bind (lw hw) (const-range w)
                                      (declare (ignore hw))
                                      (and la lw (>= la 0) (>= lw 0) (<= ha (second lim))
                                           (values la (second lim)))))))))
                    (comp-sum-p (a b)
                      ;; a + (n - a) = n whenever 0 <= a <= n
                      (and (consp b) (eq (car b) '-) (= (length b) 3)
                           (integerp (second b)) (equal (third b) a)
                           (multiple-value-bind (la ha) (const-range a)
                             (and la (>= la 0) (<= ha (second b))
                                  (values (second b) (second b))))))
                    (sum-pair (a b)
                      (or (multiple-value-bind (lc hc) (clamp-diff-p b a)
                            (and lc (return-from sum-pair (values lc hc))))
                          (multiple-value-bind (lc hc) (clamp-diff-p a b)
                            (and lc (return-from sum-pair (values lc hc))))
                          (multiple-value-bind (lc hc) (comp-sum-p a b)
                            (and lc (return-from sum-pair (values lc hc))))
                          (multiple-value-bind (lc hc) (comp-sum-p b a)
                            (and lc (return-from sum-pair (values lc hc))))
                          (when (and (consp b) (eq (car b) 'if) (= (length b) 4))
                            (multiple-value-bind (l1 h1) (sum-pair a (third b))
                              (multiple-value-bind (l2 h2) (sum-pair a (fourth b))
                                (when (and l1 l2) (return-from sum-pair (values (min l1 l2) (max h1 h2)))))))
                          (multiple-value-bind (la ha) (const-range a)
                            (multiple-value-bind (lb hb) (const-range b)
                              (and la lb (values (+ la lb) (+ ha hb))))))))
             (if (= (length (cdr x)) 2)
                 (sum-pair (second x) (third x))
                 (let ((lo 0) (hi 0))
                   (dolist (a (cdr x) (values lo hi))
                     (multiple-value-bind (l h) (const-range a)
                       (unless l (return nil))
                       (incf lo l) (incf hi h)))))))
          ((and (eq (car x) '-) (= (length x) 2))
           (multiple-value-bind (l h) (const-range (second x)) (and l (values (- h) (- l)))))
          ;; a complement: -x - 1 (a mask of alignment, (lognot 15))
          ((and (eq (car x) 'lognot) (= (length x) 2))
           (multiple-value-bind (l h) (const-range (second x)) (and l (values (- -1 h) (- -1 l)))))
          ;; one less or one more: a mask of a field's width, (1- (ash 1 n))
          ((and (member (car x) '(1- 1+)) (= (length x) 2))
           (let ((d (if (eq (car x) '1-) -1 1)))
             (multiple-value-bind (l h) (const-range (second x)) (and l (values (+ l d) (+ h d))))))
          ((eq (car x) '-)
           (multiple-value-bind (lo hi) (const-range (second x))
             (and lo
                  (dolist (a (cddr x) (values lo hi))
                    (multiple-value-bind (l h) (const-range a)
                      (unless l (return nil))
                      (decf lo h) (decf hi l))))))
          ((and (eq (car x) '*) (= (length x) 3))
           (multiple-value-bind (l1 h1) (const-range (second x))
             (multiple-value-bind (l2 h2) (const-range (third x))
               (and l1 l2
                    (let ((c (list (* l1 l2) (* l1 h2) (* h1 l2) (* h1 h2))))
                      (values (reduce #'min c) (reduce #'max c)))))))
          ((member (car x) '(logior logxor))
           (let ((his (loop for a in (cdr x)
                            for (l h) = (multiple-value-list (const-range a))
                            collect (and l (>= l 0) h))))
             (and (every #'identity his)
                  (values 0 (1- (ash 1 (reduce #'max (mapcar #'integer-length his))))))))
          ((eq (car x) 'logand)
           ;; below any operand known to be nonnegative
           (let ((his (loop for a in (cdr x)
                            for (l h) = (multiple-value-list (const-range a))
                            when (and l (>= l 0)) collect h)))
             (and his (values 0 (reduce #'min his)))))
          ((and (eq (car x) 'if) (= (length x) 4))
           (multiple-value-bind (l1 h1) (const-range (third x))
             (multiple-value-bind (l2 h2) (const-range (fourth x))
               (when (and l1 l2)
                 ;; (if (< a b) a b) and (if (> a b) b a) compute min(a, b);
                 ;; (if (< a b) b a) and (if (> a b) a b) compute max(a, b).
                 (let ((c (second x)))
                   (cond ((and (consp c) (= (length c) 3)
                               (or (and (member (car c) '(< <=))
                                        (equal (second c) (third x)) (equal (third c) (fourth x)))
                                   (and (member (car c) '(> >=))
                                        (equal (second c) (fourth x)) (equal (third c) (third x)))))
                          (values (min l1 l2) (min h1 h2)))
                         ((and (consp c) (= (length c) 3)
                               (or (and (member (car c) '(< <=))
                                        (equal (second c) (fourth x)) (equal (third c) (third x)))
                                   (and (member (car c) '(> >=))
                                        (equal (second c) (third x)) (equal (third c) (fourth x)))))
                          (values (max l1 l2) (max h1 h2)))
                         (t (values (min l1 l2) (max h1 h2)))))))))
          (t nil)))

  (defun regs-in-p (x)
    (cond ((and (consp x) (eq (car x) :reg)) t)
          ((consp x) (some #'regs-in-p x))
          (t nil)))

  (defvar *static-leaves* nil
    "forms other than the fields that a pair knows when it translates one instruction word (a decoded
     operand's type, which the word alone gives): STATIC-P counts each one (EQUAL) as static")

  (defvar *static-memo* nil
    "STATIC-P's answers for the forms of the instruction being searched (an EQ hash table, or nil: none
     kept), each with the *FIELD-WIDTHS*, *PURE-FNS*, *NEVER-STATIC* and *STATIC-LEAVES* it was found under")

  (defun static-p (x)
    "is X known when the instruction is translated: built of its fields
     (*FIELD-WIDTHS*, with PC), constants and pure functions of them?"
    (if (and *static-memo* (consp x))
        (let ((m (gethash x *static-memo*)))
          (if (and m (eq (first m) *field-widths*) (eq (second m) *pure-fns*) (eq (third m) *never-static*)
                   (eq (fifth m) *static-leaves*))
              (fourth m)
              (let ((v (static-p-1 x)))
                (memo-keep *static-memo* x (list *field-widths* *pure-fns* *never-static* v *static-leaves*))
                v)))
        (static-p-1 x)))

  (defun static-p-1 (x)
    "STATIC-P, without the memo"
    (cond ((integerp x) t)
          ((member x '(t nil)) t)
          ((symbolp x) (or (and (assoc x *field-widths*) t)
                           (and (not (keywordp x)) (constantp x) (integerp (symbol-value x)))))
          ((atom x) nil)
          ((eq (car x) 'quote) t)
          ((and *static-leaves* (member x *static-leaves* :test #'equal)) t)
          ((or (not (symbolp (car x))) (keywordp (car x))) nil)
          ((member (car x) *never-static*) nil)
          ((member (car x) *pure-fns*) nil)
          ((and (eq (car x) 'byte) (= (length x) 3)) (and (static-p (second x)) (static-p (third x))))
          ;; a choice of static values on a static test (CL's OR and AND expand to it)
          ((and (eq (car x) 'if) (<= 3 (length x) 4)) (every #'static-p (cdr x)))
          (t (and (fboundp (car x)) (every #'static-p (cdr x))))))

  ;; ---- decisions made at translation ----------------------------------------
  ;; A guest instruction's fields are known when it is translated, so every
  ;; test on them is decided then. STATIC-SPLIT lifts the static tests of an
  ;; expression to its top, as a tree of choices, and simplifies each
  ;; branch knowing the test's outcome (a bit of a field compared with
  ;; something else counts as a test of its value): bc's BO bits pick one
  ;; of its shapes, each covered on its own.

  (defun static-decided (x)
    "t, nil, or :unknown: the value of the static test X from the ranges of
     its operands"
    (if (and (consp x) (member (car x) '(< <= > >= = /=)) (= (length x) 3)
             (static-p (second x)) (static-p (third x)))
        (multiple-value-bind (l1 h1) (const-range (second x))
          (multiple-value-bind (l2 h2) (const-range (third x))
            (if (and l1 l2)
                (case (car x)
                  (< (cond ((< h1 l2) t) ((>= l1 h2) nil) (t :unknown)))
                  (<= (cond ((<= h1 l2) t) ((> l1 h2) nil) (t :unknown)))
                  (> (cond ((> l1 h2) t) ((<= h1 l2) nil) (t :unknown)))
                  (>= (cond ((>= l1 h2) t) ((< h1 l2) nil) (t :unknown)))
                  (= (cond ((and (= l1 h1 l2 h2)) t) ((or (< h1 l2) (> l1 h2)) nil) (t :unknown)))
                  (/= (cond ((and (= l1 h1 l2 h2)) nil) ((or (< h1 l2) (> l1 h2)) t) (t :unknown))))
                :unknown)))
        :unknown))

  (defun static-fold (x)
    "X with its choices on constant tests made and static tests the ranges
     decide replaced by their value"
    (cond ((atom x) x)
          ((eq (car x) 'quote) x)
          (t (let ((x (keep-same x (cons (car x) (mapcar #'static-fold (cdr x))))))
               (cond ((and (eq (car x) 'if) (= (length x) 4) (member (second x) '(t nil)))
                      (if (second x) (third x) (fourth x)))
                     ((and (eq (car x) 'not) (member (second x) '(t nil))) (not (second x)))
                     ((and (member (car x) '(< <= > >= = /=)) (= (length x) 3)
                           (integerp (second x)) (integerp (third x)))
                      (and (funcall (car x) (second x) (third x)) t))
                     ((and (eq (car x) 'b2i) (member (second x) '(t nil))) (if (second x) 1 0))
                     ((not (eq (static-decided x) :unknown)) (static-decided x))
                     (t (simp x)))))))

  (defun static-test-of (x)
    "the first static test X decides on: an (if test ...)'s, or (= bit 1)
     for a static bit compared with what is not static; nil when none"
    (cond ((atom x) nil)
          ((eq (car x) 'quote) nil)
          ((and (eq (car x) 'if) (= (length x) 4) (not (member (second x) '(t nil))) (static-p (second x)))
           (second x))
          ((and (member (car x) '(= /=)) (= (length x) 3))
           (flet ((bit-p (y) (and (static-p y) (not (integerp y))
                                  (multiple-value-bind (lo hi) (const-range y) (and lo (= lo 0) (= hi 1))))))
             (cond ((and (bit-p (third x)) (not (static-p (second x)))) `(= ,(third x) 1))
                   ((and (bit-p (second x)) (not (static-p (third x)))) `(= ,(second x) 1))
                   (t (some #'static-test-of (cdr x))))))
          (t (some #'static-test-of (cdr x)))))

  (defun static-assume (x test value)
    "X with TEST known to be VALUE (t or nil); for a test (= b 1), b itself
     is 1 when the test holds, and 0 when it does not only for a bit b (its
     range 0 to 1): a wider b (a shift type of 0 to 4) is then any value but 1"
    (let ((bit (and (consp test) (eq (car test) '=) (eql (third test) 1)
                    (or value
                        (multiple-value-bind (lo hi) (const-range (second test)) (and lo (= lo 0) (= hi 1))))
                    (second test))))
      ;; a DAG walked once: a form met again gives the same answer (SEEN)
      (let ((seen (make-hash-table :test 'eq)))
        (labels ((walk (y)
                   (cond ((equal y test) value)
                         ((and bit (equal y bit)) (if value 1 0))
                         ((atom y) y)
                         ((eq (car y) 'quote) y)
                         (t (multiple-value-bind (v found) (gethash y seen)
                              (if found
                                  v
                                  (setf (gethash y seen) (keep-same y (cons (car y) (mapcar #'walk (cdr y)))))))))))
          (walk x)))))

  (defun saturation-flags-differ (v)
    "V a lane map of saturation flags, (vmap w (lambda (p...) (wrap w (satu-p k x))) a...) or SATS-P's (the wrap
     simplified away or not; the flag may be bound by LETs, or be a test that it is 1), k <= w,
     -> the exclusive or of the lanes clamped, (wrap w (satu k x)), and the lanes wrapped, (wrap w x), which is
     nonzero exactly where V is: x out of the clamp's range [lo, hi] is not lo or hi modulo 2^w where x's own
     range (its lanes w-bit numbers, CONST-RANGE) stays within (lo - 2^w, hi + 2^w); nil otherwise"
    (let ((p (vmap-parts v)))
      (when p
        (destructuring-bind (w params body args) p
          (let ((flag (let-inline (if (and (consp body) (eq (car body) 'wrap) (eql (second body) w)) (third body) body))))
            ;; a test that the flag is 1, as a value: the flag
            (when (and (consp flag) (eq (car flag) 'b2i) (consp (second flag)) (eq (car (second flag)) '=)
                       (eql (third (second flag)) 1))
              (setq flag (second (second flag))))
            (when (and (consp flag) (member (car flag) '(satu-p sats-p)) (= (length flag) 3) (integerp (second flag))
                       (<= (second flag) w))
              (let* ((k (second flag)) (x (third flag))
                     (lo (if (eq (car flag) 'satu-p) 0 (- (ash 1 (1- k)))))
                     (hi (if (eq (car flag) 'satu-p) (1- (ash 1 k)) (1- (ash 1 (1- k))))))
                (multiple-value-bind (xl xh)
                    ;; a lane read off a vector by its index, (lane-le k v i), is a k-bit number: a name of k bits
                    (let* ((reads nil)
                           (xr (labels ((walk (y)
                                          (cond ((atom y) y)
                                                ((and (eq (car y) 'lane-le) (integerp (second y)))
                                                   (let ((g (or (cdr (assoc y reads :test #'equal))
                                                                (cdar (push (cons y (gensym "L")) reads)))))
                                                     g))
                                                (t (cons (car y) (mapcar #'walk (cdr y)))))))
                                 (walk x)))
                           (*field-widths* (append (mapcar (lambda (q) (cons q w)) params)
                                                   (mapcar (lambda (r) (cons (cdr r) (second (car r)))) reads)
                                                   *field-widths*))
                           (*range-facts* nil))
                      (const-range xr))
                  (when (and xl (> xl (- lo (ash 1 w))) (< xh (+ hi (ash 1 w))))
                    `(logxor (vmap ,w (lambda ,params (wrap ,w (,(if (eq (car flag) 'satu-p) 'satu 'sats) ,k ,x))) ,@args)
                             (vmap ,w (lambda ,params (wrap ,w ,x)) ,@args)))))))))))

  ;; ---- fields of one value, moved and summed ---------------------------------------------
  ;; A description that assembles a value field by field (a float's sign, exponent and fraction, each
  ;; read off another value, moved and or'ed in) reads the same bits a cover could take in one go: two
  ;; fields of one value, adjacent there and moved by the same count, are one field moved; a constant
  ;; added to a field before it is moved is a constant added after; an or of values that share no bit
  ;; is their sum. FIELD-SUM-ALTERNATIVES spells such a sum with its fields merged, and
  ;; FIELD-MOVE-ALTERNATIVES a field moved as one mask and one shift. Both are identities on integers.

  (defun field-of (x)
    "X as a field (source position size): (bit-field v p s), (bit-at v p), (ldb (byte s p) v), (wrap s v);
     nil when it is none"
    (cond ((atom x) nil)
          ((and (eq (car x) 'bit-field) (= (length x) 4) (integerp (third x)) (integerp (fourth x))
                (>= (third x) 0) (> (fourth x) 0))
           (list (second x) (third x) (fourth x)))
          ((and (eq (car x) 'bit-at) (= (length x) 3) (integerp (third x)) (>= (third x) 0))
           (list (second x) (third x) 1))
          ((and (eq (car x) 'ldb) (= (length x) 3) (consp (second x)) (eq (car (second x)) 'byte)
                (integerp (second (second x))) (integerp (third (second x))) (> (second (second x)) 0)
                (>= (third (second x)) 0))
           (list (third x) (third (second x)) (second (second x))))
          ((and (eq (car x) 'wrap) (= (length x) 3) (integerp (second x)) (> (second x) 0))
           (list (third x) 0 (second x)))
          (t nil)))

  (defun field-low-zeros (x)
    "how many low bits of X are 0 whatever its operands' values (at most 4096)"
    (cond ((integerp x) (if (zerop x) 4096 (1- (integer-length (logand x (- x))))))
          ((atom x) 0)
          ((and (eq (car x) 'ash) (= (length x) 3) (integerp (third x)) (>= (third x) 0))
           (min 4096 (+ (field-low-zeros (second x)) (third x))))
          ((and (member (car x) '(+ - logior logxor)) (cdr x)) (reduce #'min (mapcar #'field-low-zeros (cdr x))))
          ((and (eq (car x) 'logand) (cdr x)) (reduce #'max (mapcar #'field-low-zeros (cdr x))))
          ((and (eq (car x) 'if) (= (length x) 4)) (min (field-low-zeros (third x)) (field-low-zeros (fourth x))))
          (t 0)))

  (defun bits-below-p (q p)
    "is Q a value of no more bits than P has 0 at its bottom (so that Q or'ed with P is their sum)?"
    (let ((u (or (uwidth q) (multiple-value-bind (lo hi) (const-range q) (and lo (>= lo 0) (integer-length hi))))))
      (and u (<= u (field-low-zeros p)))))

  (defun disjoint-bits-p (p q)
    (or (bits-below-p q p) (bits-below-p p q)))

  (defun field-sum-terms (x shift)
    "X moved left by SHIFT as a sum: -> its terms ((form . shift) ...) and its constant"
    (let ((terms nil) (k 0))
      (labels ((walk (x s)
                 (cond ((integerp x) (incf k (ash x s)))
                       ((and (consp x) (eq (car x) '+) (cdr x)) (dolist (y (cdr x)) (walk y s)))
                       ((and (consp x) (eq (car x) '-) (= (length x) 3) (integerp (third x)))
                        (walk (second x) s) (decf k (ash (third x) s)))
                       ((and (consp x) (eq (car x) 'ash) (= (length x) 3) (integerp (third x)) (>= (third x) 0))
                        (walk (second x) (+ s (third x))))
                       ((and (consp x) (eq (car x) 'logior) (cddr x)
                             (loop for (a . rest) on (cdr x) always (every (lambda (b) (disjoint-bits-p a b)) rest)))
                        (dolist (y (cdr x)) (walk y s)))
                       (t (push (cons x s) terms)))))
        (walk x shift))
      (values (nreverse terms) k)))

  (defun field-merge (terms)
    "TERMS ((form . shift) ...) with each two fields of one value that lie next to each other there, and are
     moved by the same count, one field -> the terms, and whether two were merged"
    (let ((merged nil))
      (loop
        (let ((hit nil))
          (loop for a in terms until hit
                do (let ((fa (field-of (car a))))
                     (when fa
                       (loop for b in terms until hit
                             do (let ((fb (field-of (car b))))
                                  (when (and fb (not (eq a b)) (equal (first fa) (first fb))
                                             (= (second fb) (+ (second fa) (third fa)))
                                             (= (cdr b) (+ (cdr a) (third fa))))
                                    (setq hit (list a b (cons `(bit-field ,(first fa) ,(second fa) ,(+ (third fa) (third fb)))
                                                              (cdr a))))))))))
          (if hit
              (setq merged t terms (substitute (third hit) (first hit) (remove (second hit) terms :test #'eq) :test #'eq))
              (return (values terms merged)))))))

  (defun field-sum-alternatives (expr)
    "EXPR, a sum or an or of moved values, with the fields of one value it moves next to each other merged
     (FIELD-MERGE): the merged fields, the other terms and the constant summed; an or whose operands share
     bits keeps them out of the sum, an or of what is left. Nil when no two fields merge"
    (when (and (consp expr) (member (car expr) '(+ logior ash -)))
      (flet ((spell (terms k)
               (let ((parts (append (mapcar (lambda (tm) (if (eql (cdr tm) 0) (car tm) `(ash ,(car tm) ,(cdr tm)))) terms)
                                    (if (zerop k) nil (list k)))))
                 (cond ((null parts) 0)
                       ((null (cdr parts)) (car parts))
                       (t (reduce (lambda (a b) (list '+ a b)) parts))))))
        (let ((out nil))
          (multiple-value-bind (terms k) (field-sum-terms expr 0)
            (multiple-value-bind (m merged) (field-merge terms)
              (when merged (push (spell m k) out))))
          ;; an or of more than two operands, some of which share bits: a group of them that share none
          ;; summed, or'ed with the rest
          (when (and (eq (car expr) 'logior) (cdddr expr) (null out))
            (let ((ops (cdr expr)))
              (dolist (a ops)
                (let ((group (list a)))
                  (dolist (b ops)
                    (when (and (not (eq a b)) (every (lambda (c) (disjoint-bits-p b c)) group))
                      (setq group (append group (list b)))))
                  (when (and (cdr group) (< (length group) (length ops)) (null out))
                    (multiple-value-bind (terms k) (field-sum-terms (cons '+ group) 0)
                      (multiple-value-bind (m merged) (field-merge terms)
                        (when merged
                          (push (reduce (lambda (x y) (list 'logior x y))
                                        (append (remove-if (lambda (c) (member c group :test #'eq)) ops)
                                                (list (spell m k))))
                                out)))))))))
          out))))

  (defun field-move-alternatives (expr)
    "(ash F n), F a field of size s at p of V and n >= 0: V masked where the field is, then moved by n - p;
     or V moved by n - p, then masked where the field lands. A field F alone is (ash F 0): SIMP drops a
     shift by 0, so a bit inserted at bit 0 (an M68K shift's carry into SR's C) is the field alone, and
     must have the same spelling (V shifted down by p and masked) as the field moved anywhere else"
    (multiple-value-bind (field n)
        (cond ((and (consp expr) (eq (car expr) 'ash) (= (length expr) 3) (integerp (third expr)) (>= (third expr) 0))
               (values (second expr) (third expr)))
              ((and (consp expr) (member (car expr) '(bit-field bit-at ldb)))
               (values expr 0)))
      (let ((f (and field (field-of field))))
        (when (and f (not (eq (car field) 'wrap)))
          (destructuring-bind (v p s) f
            (let ((mask (1- (ash 1 s))))
              (list (cond ((= n p) `(logand ,v ,(ash mask p)))
                          ((> n p) `(ash (logand ,v ,(ash mask p)) ,(- n p)))
                          (t `(logand (ash ,v ,(- n p)) ,(ash mask n)))))))))))

  (defun choice-common-alternatives (expr)
    "(if c A B) where A and B are sums, ors or exclusive ors with an operand in common (or one of them that
     operand): the operation of that operand and the choice of the rest, 0 for an arm it is all of"
    (when (and (consp expr) (eq (car expr) 'if) (= (length expr) 4))
      (destructuring-bind (c a0 b0) (cdr expr)
        ;; an arm cut to n bits (a lane's body), the other one too or of n bits at most: the choice of the
        ;; arms as they are, cut
        (let* ((n (some (lambda (x) (and (consp x) (eq (car x) 'wrap) (integerp (second x)) (second x))) (list a0 b0)))
               (ok (or (null n)
                       (every (lambda (x) (if (and (consp x) (eq (car x) 'wrap) (integerp (second x)))
                                              (eql (second x) n)
                                              (let ((u (uwidth x))) (and u (<= u n)))))
                              (list a0 b0))))
               (a (if (and n (consp a0) (eq (car a0) 'wrap)) (third a0) a0))
               (b (if (and n (consp b0) (eq (car b0) 'wrap)) (third b0) b0)))
        (when ok
        (labels ((ops-of (x op) (if (and (consp x) (eq (car x) op) (cdr x))
                                    (mapcan (lambda (y) (ops-of y op)) (cdr x))
                                    (list x)))
                 (rest-of (ops x op)
                   (let ((r (remove x ops :test #'equal :count 1)))
                     (cond ((null r) 0) ((null (cdr r)) (car r)) (t (reduce (lambda (p q) (list op p q)) r))))))
          (let ((out nil))
            (dolist (op '(+ logior logxor) out)
              (let ((as (ops-of a op)) (bs (ops-of b op)))
                (when (or (cdr as) (cdr bs))
                  (let ((x (find-if (lambda (y) (member y bs :test #'equal)) as)))
                    (when x
                      (push (let ((y (list op x (list 'if c (rest-of as x op) (rest-of bs x op)))))
                              (if n (list 'wrap n y) y))
                            out)))))))))))))

  ;; ---- the lane identities of the core vocabulary ----------------------------------------
  ;; A lane map's body (a guest's vector instruction, one lane of it) is covered lane by lane with a host's lane
  ;; tiles. The identities below give other spellings of a lane value, true on any host: a lane of w bits holds
  ;; its value modulo 2^w, a shift past the lane is 0 (or the sign), an unsigned comparison is a signed one of
  ;; the values with their sign bits flipped, and so on. A host's lane cover (x86vec.lisp) binds the lane
  ;; variables (*LANE-LEAVES*) and the lanes its constant operands give (*CONSTANT-LANES*), and takes
  ;; LANE-ALTERNATIVES as its *ALTERNATIVES*; the float lanes' NaN rules are read from the host's own exact
  ;; lane tiles (fexact.lisp, FP-LANE-ALTERNATIVES).

  (defvar *lane-leaves* nil "the lane variables of the body being covered (each a w-bit value)")

  (defvar *constant-lanes* nil
    "((param . constant vector) ...): the lane variables of the map being covered whose operand is a constant
     (an index vector)")

  (defun lane-constant-p (expr)
    "is EXPR, a lane's value, a function of constant lanes and values known at translation only (so a constant
     vector, LANE-CONSTANT)?"
    (and *constant-lanes* (mentions-p expr (mapcar #'car *constant-lanes*))
         (static-p (sublis (mapcar (lambda (c) (cons (car c) 0)) *constant-lanes*) expr))))

  (defun eval-safe-p (x)
    "is X safe to pass to EVAL: PLAIN-CALLS-P plus IF/AND/OR conditionals?"
    (cond ((atom x) t)
          ((eq (car x) 'quote) t)
          ((member (car x) '(if and or)) (every #'eval-safe-p (cdr x)))
          (t (and (symbolp (car x)) (not (keywordp (car x))) (fboundp (car x))
                  (or (not (macro-function (car x))) (core-macro-p (car x)))
                  (not (special-operator-p (car x)))
                  (every #'eval-safe-p (cdr x))))))

  (defun lane-constant (expr w)
    "the 128-bit vector whose every w-bit lane is EXPR of the constant lanes' lanes (a value known at
     translation as an expression of the fields)"
    (let* ((cs *constant-lanes*)
           (lanes (loop for k below (floor 128 w)
                        collect (sublis (mapcar (lambda (c) (cons (car c) (ldb (byte w (* w k)) (cdr c)))) cs) expr))))
      (if (every (lambda (l) (and (not (free-symbols-p l)) (eval-safe-p l))) lanes)
          (let ((v 0))
            (loop for l in lanes for k from 0 do (setq v (logior v (ash (ldb (byte w 0) (eval l)) (* w k)))))
            v)
          (cons 'logior (loop for l in lanes for k from 0 collect `(ash (wrap ,w ,l) ,(* w k)))))))

  (defun lane-range (expr w)
    "the least and greatest value of EXPR, a lane's: over its lanes where it is a constant vector
     (LANE-CONSTANT-P: an index the index vectors give), else CONST-RANGE's"
    (if (lane-constant-p expr)
        (let ((v (lane-constant expr w)))
          (if (integerp v)
              (let ((ls (loop for k below (floor 128 w) collect (ldb (byte w (* w k)) v))))
                (values (reduce #'min ls) (reduce #'max ls)))
              (const-range expr)))
        (const-range expr)))

  (defun lane-uwidth (x)
    "UWIDTH of a lane value, a choice the wider of its outcomes (simp moves a narrowing into the branches of a
     choice)"
    (if (and (consp x) (eq (car x) 'if) (= (length x) 4))
        (let ((a (lane-uwidth (third x))) (b (lane-uwidth (fourth x)))) (and a b (max a b)))
        (uwidth x)))

  (defun lane-round-right-shift (expr w fits-p count-p)
    "If EXPR is a w-bit rounding right shift by N >= 1, return the unrounded
     shift plus bit N-1 identity, else nil."
    (let ((inner (if (and (eq (car expr) 'wrap) (eql (second expr) w)) (third expr) expr)))
      (when (and (consp inner) (eq (car inner) 'ash) (= (length inner) 3)
                 (consp (second inner)) (eq (car (second inner)) '+) (= (length (second inner)) 3))
        (let* ((sum (second inner)) (x (second sum)) (rnd (third sum)) (cnt (third inner))
               (n (cond ((and (integerp cnt) (< cnt 0)) (- cnt))
                        ((and (consp cnt) (eq (car cnt) '-) (= (length cnt) 2) (funcall count-p (second cnt)))
                         (second cnt)))))
          (when (and n
                     (or (and (integerp n) (>= n 1))
                         (multiple-value-bind (lo) (const-range n) (and lo (>= lo 1))))
                     (or (funcall fits-p x)
                         (and (consp x) (eq (car x) 'sext) (eql (second x) w) (funcall fits-p (third x))))
                     (if (integerp n)
                         (eql rnd (ash 1 (1- n)))
                         (equal rnd `(ash 1 (- ,n 1)))))
            (let ((n1 (if (integerp n) (1- n) `(- ,n 1))))
              `(wrap ,w (+ (wrap ,w (ash ,x (- ,n))) (logand (wrap ,w (ash ,x (- ,n1))) 1)))))))))

  (defun lane-signed-var-shift (expr w fits-p)
    "If EXPR is a w-bit signed-count lane shift (left when S >= 0, right or
     rounding-right when S < 0, S clamped from an 8-bit count), decompose it
     into unsigned variable shifts and a sign-bit mask select; else nil."
    (let* ((wrapped (and (eq (car expr) 'wrap) (eql (second expr) w)))
           (body (if wrapped (third expr) expr)))
      (when (and (consp body) (eq (car body) 'if) (= (length body) 4)
                 (consp (second body)) (eq (car (second body)) '<)
                 (= (length (second body)) 3) (eql (third (second body)) 0))
        (let* ((s (second (second body))) (rb (third body)) (lb (fourth body))
               (rw (and (consp rb) (eq (car rb) 'wrap) (eql (second rb) w)))
               (lw (and (consp lb) (eq (car lb) 'wrap) (eql (second lb) w))))
          (when (and (or wrapped (and rw lw))
                     (consp s) (eq (car s) 'max) (= (length s) 3) (eql (second s) (- (1+ w)))
                     (consp (third s)) (eq (car (third s)) 'min) (= (length (third s)) 3)
                     (eql (third (third s)) w)
                     (consp (second (third s))) (eq (car (second (third s))) 'sext)
                     (eql (second (second (third s))) 8))
            (let* ((y8 (third (second (third s))))
                   (y (cond ((and (consp y8) (eq (car y8) 'logand) (= (length y8) 3)
                                  (eql (third y8) 255) (symbolp (second y8))
                                  (member (second y8) *lane-leaves*))
                             (second y8))
                            ((and (symbolp y8) (member y8 *lane-leaves*)
                                  (or (= w 8) (let ((u (uwidth y8))) (and u (<= u 8)))))
                             y8)))
                   (ur (if rw (third rb) rb))
                   (ul (if lw (third lb) lb)))
              (when (and y (consp ul) (eq (car ul) 'ash) (= (length ul) 3) (equal (third ul) s)
                         (consp ur) (eq (car ur) 'ash) (= (length ur) 3)
                         (or (equal (third ur) s) (equal (third ur) `(- (- ,s)))))
                (let* ((lx (second ul))
                       (vx (if (and (consp lx) (eq (car lx) 'sext) (eql (second lx) w)) (third lx) lx))
                       (rval (second ur))
                       (rnd (and (consp rval) (eq (car rval) '+) (= (length rval) 3)
                                 (or (equal (third rval) `(ash 1 (- (- ,s) 1)))
                                     (equal (third rval) `(ash 1 (- (- (- ,s)) 1))))))
                       (rx (cond (rnd (second rval))
                                 ((and (consp rval) (eq (car rval) '+) (= (length rval) 3) (eql (third rval) 0))
                                  (second rval))
                                 (t rval)))
                       (signed (and (consp rx) (eq (car rx) 'sext) (eql (second rx) w)
                                    (equal (third rx) vx))))
                  (when (and (funcall fits-p vx) (or signed (equal rx vx)))
                    (let* ((r8 (if (= w 8) `(wrap 8 (- 0 ,y)) `(logand (wrap ,w (- 0 ,y)) 255)))
                           (r8m1 `(logxor ,y8 255))
                           (mask `(if (> (sext ,w 0) (sext ,w ,(if (= w 8) y `(wrap ,w (ash ,y ,(- w 8))))))
                                      ,(1- (ash 1 w)) 0))
                           (l-expr `(if (< ,y8 ,w) (wrap ,w (ash ,vx ,y8)) 0))
                           (r-base (if signed
                                       `(wrap ,w (ash (sext ,w ,vx) (- ,r8)))
                                       `(if (> ,r8 ,(1- w)) 0 (wrap ,w (ash ,vx (- ,r8))))))
                           (r-expr (if rnd
                                       (let ((rb2 (if signed
                                                      `(wrap ,w (ash (sext ,w ,vx) (- ,r8m1)))
                                                      `(if (> ,r8m1 ,(1- w)) 0 (wrap ,w (ash ,vx (- ,r8m1)))))))
                                         `(wrap ,w (+ ,r-base (logand ,rb2 1))))
                                       r-base)))
                      `(logior (logand ,mask ,r-expr) ,l-expr)))))))))))

  (defun lane-alternatives (expr w &optional host)
    "other spellings of EXPR as a lane of w bits: identities of the
     core vocabulary, true on any host, over w-bit lane values (proved in
     tests/isel/spux86.lisp, and on A64's lanes in tests/isel/a64x86.lisp):
       a count n >= 0 known at translation: (wrap w (ash x n)) is 0 past
       the lane, (ash x (- n)) of a w-bit x too, and (ash (sext w x) (- n))
       is the sign past it;
       (> x y) of w-bit x, y is the signed comparison of x and y with their
       sign bits flipped, (< x y) likewise;
       (sext k x) of a lane is x shifted left by w - k, then arithmetically
       right by as much;
       (rotl w x n) is (logior (ash x n) (ash x (- n w))) cut to the lane;
       a rounded average is the sum and 1 halved, or the or less half the exclusive or;
       a halved sum of two lanes, x + y halved, is (logand x y) plus half of (logxor x y), and
       a halved difference half of (logxor x y) less (logand (lognot x) y), each half signed
       where the lanes are read so; a signed rounded one is (logior x y) less that half;
       (max x y) and (min x y) are the operand their comparison takes;
       (abs (sext w x)) is the greater of x and (- 0 x) compared as signed
       lanes, (abs (- (sext w x) (sext w y))) the signed maximum of x and y
       less their signed minimum, (abs (- x y)) of w-bit x, y the unsigned
       ones', each branch spelled as the lane and as the lane cut to w (the
       forms a host's manual writes lane by lane read the one, those it writes as a
       map the other), and (- (sext w x)) is (- 0 x): the lane holds the same
       bits as its sign extension. HOST: the host's own spellings of EXPR (x86vec.lisp's comparison masks), tried
     where the float rules are"
    (when (consp expr)
      (let* ((top (ash 1 (1- w)))
             ;; the float exact cases (fexact.lisp)
             (out (append (and (= w 64) (reverse (fexact-alternatives expr)))
                          (fp-lane-flush-alternatives expr w)
                          (fp-lane-default-nan-alternatives expr w)
                          (fp-lane-nan-rule-alternatives expr w)
                          (fp-lane-mode-nan-alternatives expr w)
                          (fp-lane-mode-fma-alternatives expr w)
                          (fp-lane-fma-rule-alternatives expr w)
                          ;; a lane converted to an integer of its width, saturated (CVTTPS2DQ repaired)
                          (lane-saturating-cvt-alternatives expr w)
                          host
                          ;; fields of one value moved and summed (tile.lisp)
                          (field-sum-alternatives expr)
                          (field-move-alternatives expr)
                          (choice-common-alternatives expr)
                          ;; a choice on (and p q), (or p q), (not p) as choices on p and q, as a scalar's
                          ;; (the lane's masks are then and-ed: the choice with 0 below)
                          (choice-alternatives expr))))
        ;; a reader of single precision off the quotient to nearest even
        ;; (fexact.lisp): its value is no binary64, so a lane of any width,
        ;; and in a choice's test as well
        (let ((read (fexact-single-read expr)))
          (when read (push read out)))
        ;; a clamp to a range of k bits (SATS, SATU) is core/bits.lisp's SATURATE of that range's bounds, as the
        ;; saturating forms write it (x86's PADDS*, for one)
        (when (and (eq (car expr) 'wrap) (eql (second expr) w) (consp (third expr))
                   (member (car (third expr)) '(sats satu)) (= (length (third expr)) 3) (integerp (second (third expr))))
          (destructuring-bind (op k x) (third expr)
            (push (if (eq op 'satu)
                      `(wrap ,w (saturate 0 ,(1- (ash 1 k)) ,x))
                      `(wrap ,w (saturate ,(- (ash 1 (1- k))) ,(1- (ash 1 (1- k))) ,x)))
                  out)))
        (when (and (eq (car expr) 'if) (= (length expr) 4))
          (let ((test (fexact-single-read-test (second expr))))
            (when test (push `(if ,test ,(third expr) ,(fourth expr)) out))))
        (labels ((fits (x)
                   ;; a value of at most w bits
                   (cond ((member x *lane-leaves*) t)
                         ((integerp x) (<= 0 x (1- (ash 1 w))))
                         ((and (consp x) (eq (car x) 'if) (= (length x) 4)) (and (fits (third x)) (fits (fourth x))))
                         (t (let ((u (uwidth x))) (and u (<= u w))))))
                 (count-p (n) (or (fits n) (multiple-value-bind (lo) (const-range n) (and lo (>= lo 0)))))
                 (neg-count (y) (cond ((and (integerp y) (< y 0)) (- y))
                                      ((and (consp y) (eq (car y) '-) (= (length y) 2) (count-p (second y)))
                                       (second y)))))
          ;; a choice of a lane and 0 is the lane and-ed with the test's mask (all ones where it holds):
          ;; (if p x 0) = (logand (if p ones 0) x), (if p 0 x) = (logand (logxor (if p ones 0) ones) x), x of w
          ;; bits; a test of two tests is then the and of their masks (a host's compares give masks, PAND
          ;; joins them)
          (when (and (eq (car expr) 'if) (= (length expr) 4) (consp (second expr)))
            (let ((ones (1- (ash 1 w))) (p (second expr)) (a (third expr)) (b (fourth expr)))
              (cond ((and (eql b 0) (not (eql a ones)) (not (eql a 0)) (fits a))
                     (push `(logand (if ,p ,ones 0) ,a) out))
                    ((and (eql a 0) (not (eql b ones)) (not (eql b 0)) (fits b))
                     (push `(logand (logxor (if ,p ,ones 0) ,ones) ,b) out)))))
          ;; left shift
          (when (and (eq (car expr) 'wrap) (eql (second expr) w) (consp (third expr))
                     (eq (car (third expr)) 'ash) (count-p (third (third expr))))
            (let ((x (second (third expr))) (n (third (third expr))))
              (push `(if (> ,n ,(1- w)) 0 (wrap ,w (ash ,x ,n))) out)
              (push `(if (< ,n ,w) (wrap ,w (ash ,x ,n)) 0) out)))
          ;; narrow shifts widened into a wider lane w > k (e.g. 8-bit ops in 16-bit lanes)
          (when (and (eq (car expr) 'if) (= (length expr) 4)
                     (consp (second expr)) (= (length (second expr)) 3))
            (destructuring-bind (cmp a b) (second expr)
              (let ((th (third expr)) (el (fourth expr)))
                (when (and (eq cmp '<) (eql el 0) (consp th) (eq (car th) 'wrap)
                           (integerp b) (eql (second th) b) (consp (third th)) (eq (car (third th)) 'ash)
                           (fits (second (third th))) (equal (third (third th)) a) (count-p a))
                  (cond ((= b w)
                         (push `(if (> ,a ,(1- w)) 0 (wrap ,w (ash ,(second (third th)) ,a))) out))
                        ((< b w)
                         (push `(logand (if (> ,a ,(1- w)) 0 (wrap ,w (ash ,(second (third th)) ,a)))
                                        ,(1- (ash 1 b)))
                               out))))
                (when (and (eq cmp '<) (eql el 0) (consp th) (eq (car th) 'wrap)
                           (integerp b) (eql (second th) b) (= b w) (consp (third th)) (eq (car (third th)) 'ash)
                           (fits (second (third th))) (neg-count (third (third th))))
                  (let ((n (neg-count (third (third th)))))
                    (push `(if (> ,n ,(1- w)) 0 (wrap ,w (ash ,(second (third th)) (- ,n)))) out)))
                (when (and (eq cmp '>) (eql th 0) (integerp b) (consp el) (eq (car el) 'wrap)
                           (eql (second el) (1+ b)) (< (1+ b) w) (consp (third el)) (eq (car (third el)) 'ash)
                           (let ((u (uwidth (second (third el))))) (and u (<= u (1+ b))))
                           (eql (neg-count (third (third el))) a) (count-p a))
                  (push `(if (> ,a ,(1- w)) 0 (wrap ,w (ash ,(second (third el)) (- ,a)))) out))
                (when (and (eq cmp '>) (eql el 0) (eql th (1- (ash 1 w)))
                           (consp a) (eq (car a) 'sext) (integerp (second a)) (< (second a) w)
                           (consp b) (eq (car b) 'sext) (eql (second b) (second a))
                           (fits (third a)) (fits (third b)))
                  ;; narrow signed > in w bits by shifting both operands to the lane's top bits
                  (let ((k (second a)) (sh (- w (second a))))
                    (push `(if (> (sext ,w ,(if (eql (third a) 0) 0 `(wrap ,w (ash ,(third a) ,sh))))
                                  (sext ,w ,(if (eql (third b) 0) 0 `(wrap ,w (ash ,(third b) ,sh)))))
                               ,(1- (ash 1 w)) 0)
                          out)))
                (when (and (eq cmp '>) (eql el 0) (integerp th)
                           (consp a) (eq (car a) 'sext) (integerp (second a)) (< (second a) w)
                           (eql th (1- (ash 1 (second a))))
                           (consp b) (eq (car b) 'sext) (eql (second b) (second a))
                           (fits (third a)) (fits (third b)))
                  (push `(logand (if ,expr ,(1- (ash 1 w)) 0) ,th) out)))))
          ;; logical right shift of a lane
          (when (and (eq (car expr) 'ash) (neg-count (third expr)) (fits (second expr)))
            (let ((n (neg-count (third expr))))
              (push `(if (> ,n ,(1- w)) 0 (wrap ,w (ash ,(second expr) (- ,n)))) out)
              (push `(if (< ,n ,w) (wrap ,w (ash ,(second expr) (- ,n))) 0) out)
              (push `(wrap ,w (ash ,(second expr) (- ,n))) out)))
          ;; arithmetic right shift of a lane: the count clamped to w, once (a
          ;; count already clamped is not again: an if of known values is
          ;; itself known, and the clamp of a clamp would nest without end)
          (when (and (eq (car expr) 'wrap) (eql (second expr) w) (consp (third expr))
                     (eq (car (third expr)) 'ash) (neg-count (third (third expr)))
                     (consp (second (third expr))) (eq (car (second (third expr))) 'sext)
                     (eql (second (second (third expr))) w))
            (let ((x (second (third expr))) (n (neg-count (third (third expr)))))
              (unless (and (consp n) (eq (car n) 'if) (= (length n) 4) (equal (second n) `(> ,(fourth n) ,(1- w)))
                           (eql (third n) w))
                (push `(wrap ,w (ash ,x (- (if (> ,n ,(1- w)) ,w ,n)))) out)
                (unless (integerp n)
                  (push `(if (< ,n ,w) (wrap ,w (ash ,x (- ,n)))
                             (if (/= (bit-field ,(third x) ,(1- w) 1) 0) ,(1- (ash 1 w)) 0))
                        out)))))
          ;; narrow arithmetic right shift widened to lane w > k
          (when (and (eq (car expr) 'wrap) (integerp (second expr)) (< (second expr) w)
                     (consp (third expr)) (eq (car (third expr)) 'ash)
                     (consp (second (third expr))) (eq (car (second (third expr))) 'sext)
                     (eql (second (second (third expr))) (second expr))
                     (fits (third (second (third expr)))))
            (let* ((k (second expr)) (vx (third (second (third expr)))) (cnt (third (third expr)))
                   (n (cond ((and (consp cnt) (eq (car cnt) '-) (= (length cnt) 2)
                                  (consp (second cnt)) (eq (car (second cnt)) 'if)
                                  (= (length (second cnt)) 4)
                                  (equal (second (second cnt)) `(> ,(fourth (second cnt)) ,(1- k)))
                                  (eql (third (second cnt)) k) (count-p (fourth (second cnt))))
                             (fourth (second cnt)))
                            (t (neg-count cnt)))))
              (when n
                (push `(logand (wrap ,w (ash (sext ,w (sext ,k ,vx)) (- (if (> ,n ,(1- w)) ,w ,n))))
                               ,(1- (ash 1 k)))
                      out))))
          ;; rounding right shift and signed per-lane variable shifts
          (let ((rs (lane-round-right-shift expr w #'fits #'count-p)))
            (when rs (push rs out)))
          (let ((sv (lane-signed-var-shift expr w #'fits)))
            (when sv (push sv out)))
          ;; unsigned comparisons of w-bit values as signed ones of the
          ;; values with their sign bits flipped
          (when (and (eq (car expr) 'if) (= (length expr) 4) (consp (second expr))
                     (member (car (second expr)) '(> <)) (= (length (second expr)) 3))
            (destructuring-bind (op a b) (second expr)
              (flet ((lane-p (v) (or (member v *lane-leaves*)
                                     (and (consp v) (eq (car v) 'wrap) (integerp (second v)) (<= (second v) w))))
                     (flip (v) `(sext ,w (logxor ,v ,top))))
                (when (and (lane-p a) (lane-p b))
                  (push `(if (,op ,(flip a) ,(flip b)) ,(third expr) ,(fourth expr)) out)))))
          ;; a rounded average of two lanes (the core's avgr): their sum and 1 halved, and at any width
          ;; their or less half their exclusive or, which never carries out of the lane; a signed one is
          ;; the unsigned average of the operands with their sign bits flipped, flipped back
          (let ((av (if (and (eq (car expr) 'wrap) (eql (second expr) w)) (third expr) expr)))
            (when (and (consp av) (eq (car av) 'avgr) (eql (second av) w) (member (length av) '(4 5))
                       (fits (third av)) (fits (fourth av)))
              (let ((x (third av)) (y (fourth av)))
                (if (eq (fifth av) :signed)
                    (push `(logxor (wrap ,w (avgr ,w (logxor ,x ,top) (logxor ,y ,top))) ,top) out)
                    (progn (push `(wrap ,w (ash (+ ,x ,y 1) -1)) out)
                           (push `(wrap ,w (- (logior ,x ,y) (ash (logxor ,x ,y) -1))) out))))))
          ;; a halved sum or difference of two lanes, which carries a bit out of the lane before it is
          ;; halved: the sum is twice the and plus the exclusive or, the difference the exclusive or less
          ;; twice the and of the first's complement and the second, so the half is the half of the
          ;; exclusive or (as signed where the lanes are read so), plus the and or less that other and; a
          ;; sum with 1 added is the or less that half
          (let ((hv (if (and (eq (car expr) 'wrap) (eql (second expr) w)) (third expr) expr)))
            (when (and (consp hv) (eq (car hv) 'ash) (eql (third hv) -1) (consp (second hv))
                       (member (car (second hv)) '(+ -)))
              (let* ((sum (second hv)) (op (car sum)) (terms (cdr sum))
                     (round (and (eq op '+) (= (length terms) 3) (eql (third terms) 1)))
                     (ops (if round (butlast terms) terms)))
                (when (= (length ops) 2)
                  (flet ((lane (o) (cond ((and (consp o) (eq (car o) 'sext) (eql (second o) w) (fits (third o)))
                                          (third o))
                                         ((fits o) o))))
                    (let* ((signed (and (consp (first ops)) (eq (car (first ops)) 'sext)))
                           (a (lane (first ops))) (b (lane (second ops))))
                      ;; (the unsigned sum with 1 added is the rounded average, which has its own spellings above)
                      (when (and a b (eq signed (and (consp (second ops)) (eq (car (second ops)) 'sext)))
                                 (or signed (not round)))
                        (let ((half (if signed
                                        `(ash (sext ,w (logxor ,a ,b)) -1)
                                        `(ash (wrap ,w (logxor ,a ,b)) -1))))
                          (push (cond (round `(wrap ,w (- (logior ,a ,b) ,half)))
                                      ((eq op '+) `(wrap ,w (+ (logand ,a ,b) ,half)))
                                      (t `(wrap ,w (- ,half (logand (wrap ,w (lognot ,a)) ,b)))))
                                out)))))))))
          ;; a negation: a difference from 0
          (when (and (eq (car expr) '-) (= (length expr) 2))
            (push `(- 0 ,(second expr)) out))
          ;; of a lane's bits, a value sign-extended from the lane's width is the lane: its negation
          (let ((ng (if (and (eq (car expr) 'wrap) (eql (second expr) w)) (third expr) expr)))
            (when (and (consp ng) (eq (car ng) '-) (= (length ng) 2) (consp (second ng))
                       (eq (car (second ng)) 'sext) (eql (second (second ng)) w) (fits (third (second ng))))
              (push `(wrap ,w (- 0 ,(third (second ng)))) out)))
          ;; a maximum or a minimum of two values: the one its comparison takes, its bits the lane's,
          ;; spelled both ways a host's lane bodies may be: each branch the lane as it is (a form its manual
          ;; writes lane by lane, x86's VPMAXUB) and cut to the lane (one it writes as a map, VPMAXSD)
          (let ((mm (if (and (eq (car expr) 'wrap) (eql (second expr) w)) (third expr) expr)))
            (when (and (consp mm) (member (car mm) '(max min)) (= (length mm) 3))
              (destructuring-bind (a b) (cdr mm)
                (let ((op (if (eq (car mm) 'max) '> '<))
                      (la (if (and (consp a) (eq (car a) 'sext) (eql (second a) w)) (third a) a))
                      (lb (if (and (consp b) (eq (car b) 'sext) (eql (second b) w)) (third b) b)))
                  (push `(if (,op ,a ,b) ,la ,lb) out)
                  (push `(if (,op ,a ,b) (wrap ,w ,la) (wrap ,w ,lb)) out)))))
          ;; an associative operation of more than two operands: nested pairs
          (when (and (member (car expr) '(logand logior logxor + * -)) (> (length expr) 3))
            (push (reduce (lambda (a b) (list (car expr) a b)) (cdr expr)) out))
          ;; a commutative operation's two operands the other way round
          (when (and (member (car expr) '(logand logior logxor + *)) (= (length expr) 3))
            (push (list (car expr) (third expr) (second expr)) out))
          (when (and (eq (car expr) 'wrap) (eql (second expr) w) (consp (third expr))
                     (member (car (third expr)) '(+ *)) (= (length (third expr)) 3))
            (push `(wrap ,w (,(car (third expr)) ,(third (third expr)) ,(second (third expr)))) out))
          (when (and (eq (car expr) 'if) (= (length expr) 4) (consp (second expr))
                     (eq (car (second expr)) '=) (= (length (second expr)) 3))
            (push `(if (= ,(third (second expr)) ,(second (second expr))) ,(third expr) ,(fourth expr)) out))
          ;; a complement is an exclusive or with all ones
          (when (and (eq (car expr) 'wrap) (eql (second expr) w) (consp (third expr))
                     (eq (car (third expr)) 'lognot))
            (push `(logxor ,(second (third expr)) ,(1- (ash 1 w))) out))
          ;; a bit field of a lane: a right shift, then a mask
          (when (and (eq (car expr) 'bit-field) (integerp (third expr)) (integerp (fourth expr))
                     (<= (+ (third expr) (fourth expr)) w))
            (let ((x (second expr)) (k (third expr)) (m (fourth expr)))
              (cond ((= (+ k m) w) (push `(wrap ,w (ash ,x (- ,k))) out))
                    ((= k 0) (push `(logand ,x ,(1- (ash 1 m))) out))
                    (t (push `(logand (wrap ,w (ash ,x (- ,k))) ,(1- (ash 1 m))) out)))))
          (when (and (eq (car expr) 'wrap) (integerp (second expr)) (< (second expr) w))
            (push `(logand ,(third expr) ,(1- (ash 1 (second expr)))) out)
            (push `(logand (wrap ,w ,(third expr)) ,(1- (ash 1 (second expr)))) out))
          ;; a signed comparison read the other way round
          (when (and (eq (car expr) 'if) (= (length expr) 4) (consp (second expr))
                     (eq (car (second expr)) '<) (= (length (second expr)) 3))
            (push `(if (> ,(third (second expr)) ,(second (second expr))) ,(third expr) ,(fourth expr)) out))
          ;; the sign extension of a lane's top k bits: an arithmetic right shift
          (let ((se (if (and (eq (car expr) 'wrap) (eql (second expr) w)) (third expr) expr)))
            (when (and (consp se) (eq (car se) 'sext) (integerp (second se)) (< (second se) w)
                       (consp (third se)) (eq (car (third se)) 'bit-field)
                       (eql (third (third se)) (- w (second se))) (eql (fourth (third se)) (second se)))
              (push `(wrap ,w (ash (sext ,w ,(second (third se))) (- ,(- w (second se))))) out)))
          ;; a narrow sign extension
          (let ((se (if (and (eq (car expr) 'wrap) (eql (second expr) w)) (third expr) expr)))
            (when (and (consp se) (eq (car se) 'sext) (integerp (second se)) (< (second se) w))
              (let ((k (second se)) (x (third se)))
                (push `(wrap ,w (ash (sext ,w (wrap ,w (ash ,x ,(- w k)))) (- ,(- w k)))) out)
                (when (= w 64)
                  (push `(wrap ,w (- (logxor (logand ,x ,(1- (ash 1 k))) ,(ash 1 (1- k))) ,(ash 1 (1- k)))) out)))))
          ;; the absolute value of a lane read as signed: the greater of the lane and its negation,
          ;; compared as lanes (at the least value both are it); the absolute difference of two lanes
          ;; read as signed: their maximum less their minimum
          (let ((ab (if (and (eq (car expr) 'wrap) (eql (second expr) w)) (third expr) expr)))
            (when (and (consp ab) (eq (car ab) 'abs) (= (length ab) 2) (consp (second ab)))
              (let ((x (second ab)))
                (when (and (eq (car x) 'sext) (eql (second x) w) (fits (third x)))
                  ;; (the negation as a lane, the operand of both the test and its branch)
                  (let* ((v (third x)) (neg `(wrap ,w (- 0 ,v))))
                    (push `(if (> (sext ,w ,v) (sext ,w ,neg)) ,v ,neg) out)
                    (push `(if (> (sext ,w ,v) (sext ,w ,neg)) (wrap ,w ,v) ,neg) out)))
                (when (and (eq (car x) '-) (= (length x) 3)
                           (every (lambda (o) (and (consp o) (eq (car o) 'sext) (eql (second o) w) (fits (third o))))
                                  (cdr x)))
                  (let ((a (third (second x))) (b (third (third x))))
                    (push `(wrap ,w (- (if (> (sext ,w ,a) (sext ,w ,b)) ,a ,b)
                                       (if (< (sext ,w ,a) (sext ,w ,b)) ,a ,b)))
                          out)
                    (push `(wrap ,w (- (if (> (sext ,w ,a) (sext ,w ,b)) (wrap ,w ,a) (wrap ,w ,b))
                                       (if (< (sext ,w ,a) (sext ,w ,b)) (wrap ,w ,a) (wrap ,w ,b))))
                          out))))))
          ;; absolute difference of two unsigned lanes: max - min (x86's pmaxub/pminub + psubb); one already cut
          ;; to the lane (A64's a64-vmap) the same, its branches also cut as the forms written as maps have them
          (let ((ud (if (and (eq (car expr) 'wrap) (eql (second expr) w)) (third expr) expr)))
            (when (and (consp ud) (eq (car ud) 'abs) (= (length ud) 2) (consp (second ud))
                       (eq (car (second ud)) '-) (= (length (second ud)) 3)
                       (fits (second (second ud))) (fits (third (second ud))))
              (let ((a (second (second ud))) (b (third (second ud))))
                (push `(wrap ,w (- (if (> ,a ,b) ,a ,b) (if (< ,a ,b) ,a ,b))) out)
                (unless (eq ud expr)
                  (push `(wrap ,w (- (if (> ,a ,b) (wrap ,w ,a) (wrap ,w ,b))
                                     (if (< ,a ,b) (wrap ,w ,a) (wrap ,w ,b))))
                        out)))))
          ;; arithmetic right shift of a signed product that fits in signed w bits (e.g. mpys)
          (when (and (eq (car expr) 'wrap) (eql (second expr) w) (consp (third expr))
                     (eq (car (third expr)) 'ash) (neg-count (third (third expr)))
                     (consp (second (third expr))) (eq (car (second (third expr))) '*)
                     (= (length (second (third expr))) 3))
            (destructuring-bind (a b) (cdr (second (third expr)))
              (when (and (consp a) (eq (car a) 'sext) (integerp (second a))
                         (consp b) (eq (car b) 'sext) (integerp (second b))
                         (<= (+ (second a) (second b)) w))
                (push `(wrap ,w (ash (sext ,w (wrap ,w (* ,a ,b))) (- ,(neg-count (third (third expr)))))) out))))
          ;; carry-out of x + y + ci (ci in {0, 1}): (x > wrap(x+y)) or (wrap(x+y) > wrap(x+y+ci))
          (when (and (eq (car expr) 'carry-out) (= (length expr) 5) (eql (second expr) w)
                     (fits (third expr)) (fits (fourth expr)))
            (let* ((x (third expr)) (y (fourth expr)) (ci (fifth expr))
                   (s `(wrap ,w (+ ,x ,y))))
              (push `(b2i (or (> ,x ,s) (> ,s (wrap ,w (+ ,s ,ci))))) out)))
          ;; borrow-generate y >= x + (1 - ci) (ci in {0, 1}): ci=1 -> not(x > y), ci=0 -> y > x
          (when (and (eq (car expr) 'b2i) (= (length expr) 2) (consp (second expr))
                     (eq (car (second expr)) '>=) (= (length (second expr)) 3)
                     (fits (second (second expr)))
                     (consp (third (second expr))) (eq (car (third (second expr))) '+)
                     (= (length (third (second expr))) 3) (fits (second (third (second expr))))
                     (consp (third (third (second expr)))) (eq (car (third (third (second expr)))) '-)
                     (eql (second (third (third (second expr)))) 1))
            (let ((y (second (second expr)))
                  (x (second (third (second expr))))
                  (ci (third (third (third (second expr))))))
              (push `(if (= ,ci 0) (if (> ,y ,x) 1 0) (if (> ,x ,y) 0 1)) out)))
          ;; a lane holds its value modulo 2^w, as every lane operand is read
          (cond ((and (eq (car expr) 'wrap) (eql (second expr) w)) (push (third expr) out))
                ((not (member (car expr) '(if bit-field))) (push `(wrap ,w ,expr) out)))
          ;; a 0/1 lane: the all-ones lane of the test shifted down
          (when (eq (car expr) 'b2i)
            (push `(wrap ,w (ash (if ,(second expr) ,(1- (ash 1 w)) 0) (- ,(1- w)))) out))
          ;; >= and <= are the other comparison with the outcomes swapped,
          ;; and a choice of 0 or all ones the other way round an exclusive or
          (when (and (eq (car expr) 'if) (= (length expr) 4) (consp (second expr))
                     (member (car (second expr)) '(>= <=)) (= (length (second expr)) 3))
            (destructuring-bind (op a b) (second expr)
              (push `(if (,(if (eq op '>=) '< '>) ,a ,b) ,(fourth expr) ,(third expr)) out)))
          (when (and (eq (car expr) 'if) (= (length expr) 4) (eql (third expr) 0) (eql (fourth expr) (1- (ash 1 w))))
            (push `(logxor (if ,(second expr) ,(1- (ash 1 w)) 0) ,(1- (ash 1 w))) out))
          ;; a lane of a whole register at an index below the lane count: the
          ;; index with its top bit clear, a gather's spelling (a byte shuffle's lane: x86's PSHUFB)
          (when (and (eq (car expr) 'lane-le) (eql (second expr) w) (= w 8)
                     (not (and (consp (fourth expr)) (eq (car (fourth expr)) 'logand) (eql (third (fourth expr)) 15))))
            (multiple-value-bind (lo hi) (lane-range (fourth expr) w)
              (when (and lo (>= lo 0) (<= hi 15))
                (push `(if (= (logand ,(fourth expr) 128) 128) 0 (lane-le 8 ,(third expr) (logand ,(fourth expr) 15))) out))))
          ;; a two-table byte gather selected by bit 4 of an index (e.g. big-endian
          ;; lane-be via idx = 15 - (x & 15) -> k = x ^ 15 preserves bit 4 and flips 0..3)
          (when (and (= w 8) (eq (car expr) 'if) (= (length expr) 4)
                     (consp (second expr)) (eq (car (second expr)) 'logbitp) (eql (second (second expr)) 4)
                     (consp (third expr)) (eq (car (third expr)) 'lane-le) (eql (second (third expr)) 8)
                     (consp (fourth expr)) (eq (car (fourth expr)) 'lane-le) (eql (second (fourth expr)) 8)
                     (equal (fourth (third expr)) (fourth (fourth expr))))
            (let* ((x (third (second expr)))
                   (hi-tbl (third (third expr)))
                   (lo-tbl (third (fourth expr)))
                   (idx (fourth (third expr)))
                   (u (if (and (consp idx) (eq (car idx) 'wrap) (eql (second idx) 8)) (third idx) idx)))
              (cond ((or (equal u `(bit-field ,x 0 4)) (equal u `(logand ,x 15)))
                     (push `(if (= (logand ,x 16) 16) (lane-le 8 ,hi-tbl (logand ,x 15)) (lane-le 8 ,lo-tbl (logand ,x 15))) out)
                     (push `(if (/= (bit-field ,x 4 1) 0) (lane-le 8 ,hi-tbl (bit-field ,x 0 4)) (lane-le 8 ,lo-tbl (bit-field ,x 0 4))) out))
                    ((and (consp u) (eq (car u) '-) (eql (second u) 15)
                          (or (equal (third u) `(bit-field ,x 0 4)) (equal (third u) `(logand ,x 15))))
                     (let ((k `(logxor ,x 15)))
                       (push `(if (= (logand ,k 16) 16) (lane-le 8 ,hi-tbl (logand ,k 15)) (lane-le 8 ,lo-tbl (logand ,k 15))) out)
                       (push `(if (/= (bit-field ,k 4 1) 0) (lane-le 8 ,hi-tbl (bit-field ,k 0 4)) (lane-le 8 ,lo-tbl (bit-field ,k 0 4))) out))))))
          ;; a bit field compared with a constant: the masked lane compared
          (when (and (eq (car expr) 'if) (= (length expr) 4) (consp (second expr))
                     (eq (car (second expr)) '=) (consp (second (second expr)))
                     (eq (car (second (second expr))) 'bit-field) (integerp (third (second expr)))
                     (integerp (third (second (second expr)))) (integerp (fourth (second (second expr)))))
            (destructuring-bind (x k m) (cdr (second (second expr)))
              (push `(if (= (logand ,x ,(ash (1- (ash 1 m)) k)) ,(ash (third (second expr)) k)) ,(third expr) ,(fourth expr)) out)))
          ;; a bit tested: the masked lane against 0; a bit index the index vectors give, a constant
          ;; vector of masks (fsm)
          (when (and (eq (car expr) 'if) (= (length expr) 4) (consp (second expr))
                     (eq (car (second expr)) 'logbitp)
                     (or (integerp (second (second expr))) (lane-constant-p (second (second expr)))))
            (let ((k (second (second expr))))
              (push `(if (= (logand ,(third (second expr)) ,(if (integerp k) (ash 1 k) `(ash 1 ,k))) 0)
                         ,(fourth expr) ,(third expr))
                    out)))
          ;; a bit of a lane: shifted down and masked
          (when (and (eq (car expr) 'bit-at) (integerp (third expr)) (< (third expr) w))
            (push `(logand (wrap ,w (ash ,(second expr) (- ,(third expr)))) 1) out))
          ;; a choice on a negation or an inequality: the outcomes swapped
          (when (and (eq (car expr) 'if) (= (length expr) 4) (consp (second expr)))
            (cond ((and (eq (car (second expr)) 'not) (= (length (second expr)) 2))
                   (push `(if ,(second (second expr)) ,(fourth expr) ,(third expr)) out))
                  ((and (eq (car (second expr)) '/=) (= (length (second expr)) 3))
                   (push `(if (= ,@(cdr (second expr))) ,(fourth expr) ,(third expr)) out))))
          ;; a choice on a float zero test or comparison: on its bits (fexact.lisp)
          (when (and (eq (car expr) 'if) (= (length expr) 4))
            (let ((spelled (fexact-spell-test (second expr))))
              (when spelled (push `(if ,spelled ,(third expr) ,(fourth expr)) out))))
          ;; a choice on a disjunction or a conjunction: two choices
          (when (and (eq (car expr) 'if) (= (length expr) 4) (consp (second expr))
                     (member (car (second expr)) '(or and)) (>= (length (second expr)) 3))
            ;; the first operand, then the rest as one (of two, itself)
            (destructuring-bind (op p &rest qs) (second expr)
              (let ((q (if (cdr qs) (cons op qs) (car qs))))
                (push (if (eq op 'or)
                          `(if ,p ,(third expr) (if ,q ,(third expr) ,(fourth expr)))
                          `(if ,p (if ,q ,(third expr) ,(fourth expr)) ,(fourth expr)))
                      out))))
          ;; an unsigned comparison of values below 2^(w-1): the signed one
          (when (and (eq (car expr) 'if) (= (length expr) 4) (consp (second expr))
                     (member (car (second expr)) '(< >)) (= (length (second expr)) 3))
            (destructuring-bind (op a b) (second expr)
              (flet ((small (v) (let ((u (lane-uwidth v))) (and u (< u w)))))
                (when (and (small a) (small b) (not (and (consp a) (eq (car a) 'sext))))
                  (push `(if (,op (sext ,w ,a) (sext ,w ,b)) ,(third expr) ,(fourth expr)) out)))))
          ;; a choice between two lanes: each masked by the test's all-ones lane
          (when (and (eq (car expr) 'if) (= (length expr) 4)
                     (not (and (member (third expr) (list 0 (1- (ash 1 w))))
                               (member (fourth expr) (list 0 (1- (ash 1 w)))))))
            (let ((m `(if ,(second expr) ,(1- (ash 1 w)) 0)))
              (push (cond ((eql (fourth expr) 0) `(logand ,m ,(third expr)))
                          ((eql (third expr) 0) `(logand (wrap ,w (lognot ,m)) ,(fourth expr)))
                          (t `(logior (logand ,m ,(third expr)) (logand (wrap ,w (lognot ,m)) ,(fourth expr)))))
                    out)))
          ;; two lanes A and B shifted together by N below w, A the high half (left) or the low one (right): the
          ;; pair as one 2w-bit value shifted and cut to a lane, as funnel shifts spell it (x86's VPSHLD and VPSHRD)
          (when (and (eq (car expr) 'logior) (= (length expr) 3))
            (destructuring-bind (p q) (cdr expr)
              (flet ((shl-of (e) (and (consp e) (eq (car e) 'wrap) (eql (second e) w) (consp (third e))
                                      (eq (car (third e)) 'ash) (fits (second (third e)))
                                      (list (second (third e)) (third (third e)))))
                     (shr-of (e) (and (consp e) (eq (car e) 'ash) (fits (second e)) (neg-count (third e))
                                      (list (second e) (neg-count (third e))))))
                (dolist (pair (list (list p q) (list q p)))
                  (let ((l (shl-of (first pair))) (r (shr-of (second pair))))
                    (when (and l r)
                      (destructuring-bind (a n) l
                        (destructuring-bind (b m) r
                          (multiple-value-bind (lo hi) (const-range n)
                            (when (and lo (>= lo 0) (< hi w))
                              ;; left: N and M = w - N
                              (when (equal (simp m) (simp `(- ,w ,n)))
                                (push `(bit-field (ash (logior (ash ,a ,w) ,b) (logand ,n ,(1- w))) ,w ,w) out))))
                          (multiple-value-bind (lo hi) (const-range m)
                            (when (and lo (>= lo 0) (< hi w))
                              ;; right: B shifted down by M, A's low bits above it, N = w - M
                              (when (equal (simp n) (simp `(- ,w ,m)))
                                (push `(wrap ,w (ash (logior (ash ,a ,w) ,b) (- (logand ,m ,(1- w))))) out))))))))))))
          ;; a rotate
          (when (and (eq (car expr) 'rotl) (eql (second expr) w))
            (let ((x (third expr)) (n (fourth expr)))
              (when (and (consp n) (eq (car n) 'bit-field) (eql (third n) 0) (integerp (fourth n)))
                (push `(rotl ,w ,x (logand ,(second n) ,(1- (ash 1 (fourth n))))) out))
            (push `(logior (wrap ,w (ash ,x ,n)) (ash ,x (- (- ,w ,n)))) out)
            (let ((u (uwidth n)))
              (when (and u (<= (ash 1 u) w))
                (push `(logior (wrap ,w (ash ,x ,n)) (ash ,x (- (wrap ,w (- ,w ,n))))) out)))))
          (when (and (eq (car expr) 'rotr) (eql (second expr) w) (= (length expr) 4) (integerp (fourth expr)))
            (let ((k (mod (fourth expr) w)))
              (push `(rotl ,w ,(third expr) ,(mod (- w k) w)) out))))
        (nreverse out))))

  (defun lane-fold-tree (expr)
    "EXPR, (wrap W F) with F the lanes 0 .. n-1 of one register (n a power of 2, at least 2, n w bits at
     most 128), each (lane-le w R k), or each (sext w (lane-le w R k)), folded by MAX, MIN or + in any
     order (A64's UMAXV, UMINV, SMAXV, SMINV and ADDV, W = w; SADDLV and UADDLV, W = 2w: their loop
     unrolled, a chain from lane 0), or F alone of the unsigned lanes (SIMP drops the wrap of a value that
     fits it) -> the same fold as a tree of lane maps: the lanes of R and those n/2 lanes up (R shifted
     down by their bits) taken by the operation lane by lane, then of that the lanes and those n/4 up, ...
     down to one lane, its lane 0 (x86's PMAXUB ... PMINSD or PADDB ... PADDQ beside a shift down of the
     register; the operation is associative and commutative, so the order of the fold is not its value).
     A sum of 2w bits (W = 2w, or F alone: n lanes of w bits sum below 2^2w) first adds each lane pair
     (2k, 2k + 1) in a lane of 2w bits, each half extended as the lanes are, then folds those n/2 lanes
     at 2w bits, where no sum wraps. MAX and MIN of more than 4 lanes of more than 64 bits (8
     halfwords, 16 bytes): lane 0 taken with each lane in turn, the fold's own order (the prover follows
     no tree of them against the chain). Nil for any other EXPR"
    (let* ((wrapped (and (consp expr) (eq (car expr) 'wrap) (= (length expr) 3) (member (second expr) '(8 16 32 64))))
           (f (if wrapped (third expr) expr))
           (op (and (consp f) (member (car f) '(max min +)) (car f)))
           ;; the width of the lanes: the first leaf's (the top lane's shift alone gives none)
           (w (let ((l f))
                (loop while (and (consp l) (eq (car l) op)) do (setq l (second l)))
                (and (consp l) (member (car l) '(lane-le wrap sext)) (second l))))
           ;; a sum at twice the lanes' width
           (long (and (eq op '+) w (<= (* 2 w) 64) (if wrapped (eql (second expr) (* 2 w)) t))))
      ;; a sum with no wrap only as a long one (it does not fit w bits)
      (when (and op (member w '(8 16 32 64))
                 (or long (and (not wrapped) (not (eq op '+))) (and wrapped (eql (second expr) w))))
        (let* ((reg nil) (signed :unset) (lanes nil))
          (labels ((index (k)
                     (if (integerp k) k (let ((s (simp k))) (and (integerp s) s))))
                   (leaf (x)
                     ;; the lane's index, its register and its signedness those of the other leaves: lane k
                     ;; of R as (lane-le w R k), or as SIMP writes it, R's low w bits (wrap w R) or (sext w R)
                     ;; for lane 0, and (wrap w (ash R -kw)), (sext w (ash R -kw)) for lane k, the top lane of
                     ;; R (R of (k + 1)w bits) (ash R -kw) alone
                     (let* ((s (and (consp x) (eq (car x) 'sext) (= (length x) 3) (eql (second x) w)))
                            (y (cond (s (third x))
                                     ((and (consp x) (eq (car x) 'wrap) (= (length x) 3) (eql (second x) w)) (third x))
                                     ((and (consp x) (eq (car x) 'lane-le) (= (length x) 4) (eql (second x) w)) x)
                                     ((and (consp x) (eq (car x) 'ash) (= (length x) 3) (integerp (third x))
                                           (< (third x) 0) (= (mod (third x) w) 0)
                                           (let ((u (uwidth (second x)))) (and u (<= u (- w (third x))))))
                                      x)))
                            (r-k (cond ((null y) nil)
                                       ((and (consp y) (eq (car y) 'lane-le) (= (length y) 4) (eql (second y) w))
                                        (let ((k (index (fourth y)))) (and k (cons (third y) k))))
                                       ((and (consp y) (eq (car y) 'ash) (= (length y) 3) (integerp (third y))
                                             (< (third y) 0) (= (mod (third y) w) 0))
                                        (cons (second y) (floor (- (third y)) w)))
                                       (t (cons y 0)))))
                       (when (and r-k (or (null reg) (equal reg (car r-k))) (or (eq signed :unset) (eq signed s)))
                         (setq reg (car r-k) signed s)
                         (cdr r-k))))
                   (walk (x)
                     (if (and (consp x) (eq (car x) op))
                         (every #'walk (cdr x))
                         (let ((k (leaf x))) (and k (push k lanes) t))))
                   (tree (x n lw body)
                     ;; the fold of N lanes of LW bits of X by the lane map BODY of (a b), halving
                     (loop for half = (floor n 2) then (floor half 2)
                           while (>= half 1)
                           do (setq x `(vmap ,lw (lambda (a b) ,body) ,x (ash ,x ,(- (* lw half))))))
                     `(wrap ,lw ,x)))
            (when (and (walk f) (or wrapped (not signed)))
              (let ((n (length lanes)))
                (when (and (>= n 2) (= (logcount n) 1) (<= (* n w) 128)
                           (equal (sort (copy-list lanes) #'<) (loop for i below n collect i)))
                  (cond
                    (long
                     ;; each pair of lanes extended and added in a lane of 2w bits, then those n/2 lanes summed
                     (let* ((w2 (* 2 w))
                            (pairs `(vmap ,w2 (lambda (a)
                                                (wrap ,w2 ,(if signed
                                                               `(+ (sext ,w a) (sext ,w (ash a ,(- w))))
                                                               `(+ (wrap ,w a) (ash a ,(- w))))))
                                          ,reg)))
                       (tree pairs (floor n 2) w2 `(wrap ,w2 (+ a b)))))
                    ((eq op '+) (tree reg n w `(wrap ,w (+ a b))))
                    (t
                     (let ((body (if signed `(wrap ,w (,op (sext ,w a) (sext ,w b))) `(wrap ,w (,op a b)))))
                       (if (or (<= n 4) (<= (* n w) 64))
                           (tree reg n w body)
                           ;; 8 or 16 lanes of a whole register a lane at a time, as the fold is written: the
                           ;; prover finds no proof of a tree of them against the chain within its budget (the
                           ;; host's lane bodies spell the operation their own way), and proves this one at once
                           (let ((x reg))
                             (loop for k from 1 below n
                                   do (setq x `(vmap ,w (lambda (a b) ,body) ,x (ash ,reg ,(- (* w k))))))
                             `(wrap ,w ,x))))))))))))))

  (defun packed-lanes-128 (expr)
    "If EXPR is a 128-bit packed (logior l0 (ash l1 w) ...), return (values w lanes)."
    (when (and (consp expr) (eq (car expr) 'logior))
      (let* ((terms (cdr expr))
             (n (length terms)))
        (when (member n '(2 4 8))
          (let ((w (floor 128 n))
                (w0 (first terms)))
            (when (let ((u0 (uwidth w0))) (and u0 (<= u0 w)))
              (loop for term in (cdr terms) for k from 1
                    for ok = (and (consp term) (eq (car term) 'ash) (= (length term) 3)
                                  (eql (third term) (* w k))
                                  (or (= k (1- n))
                                      (let ((uk (uwidth (second term)))) (and uk (<= uk w)))))
                    unless ok do (return nil)
                    collect (second term) into rest
                    finally (return (values w (cons w0 rest))))))))))

  (defun lane-vector-base (x w k)
    "If X reads lane K of width W from a vector V (up to 128 bits), return V."
    (let ((u (if (and (consp x) (eq (car x) 'wrap) (eql (second x) w) (= (length x) 3))
                 (third x) x)))
      (cond ((and (consp u) (eq (car u) 'lane-le) (= (length u) 4)
                  (eql (second u) w) (eql (fourth u) k))
             (third u))
            ((and (consp u) (eq (car u) 'bit-field) (= (length u) 4)
                  (eql (third u) (* w k)) (eql (fourth u) w))
             (second u))
            ((and (= k 0) (consp x) (eq (car x) 'wrap) (eql (second x) w) (= (length x) 3))
             (third x))
            ((and (> k 0) (consp u) (eq (car u) 'ash) (= (length u) 3)
                  (eql (third u) (* (- w) k)))
             (second u))
            ((and (= k 0) (let ((ux (uwidth x))) (and ux (> ux w) (<= ux 128))))
             x))))

  (defun lane-slice-form (v w k)
    "Canonical W-bit slice of lane K of vector V."
    (if (= k 0) `(wrap ,w ,v) `(bit-field ,v ,(* w k) ,w)))

  (defun normalize-packed-lane (x &optional (lane-w 32))
    "Normalize bit-extract, rotate, and multi-arg XOR subterms into canonical form."
    (cond ((atom x) x)
          ((and (eq (car x) 'rotr) (= (length x) 4) (integerp (second x)) (integerp (fourth x)))
           (let* ((w (second x)) (nx (normalize-packed-lane `(wrap ,w ,(third x)) lane-w)) (k (mod (fourth x) w)))
             `(wrap ,w (logior (ash ,nx ,(- k)) (ash ,nx ,(- w k))))))
          ((and (eq (car x) 'logxor) (> (length x) 3))
           (reduce (lambda (a b) `(logxor ,a ,b))
                   (mapcar (lambda (c) (normalize-packed-lane c lane-w)) (cdr x))))
          ((and (eq (car x) 'wrap) (= (length x) 3) (eql (second x) lane-w))
           (let ((inner (third x)))
             (if (and (consp inner) (eq (car inner) 'ash) (= (length inner) 3) (integerp (third inner))
                      (< (third inner) 0) (zerop (mod (- (third inner)) lane-w)) (< (- (third inner)) 128))
                 `(bit-field ,(normalize-packed-lane (second inner) lane-w) ,(- (third inner)) ,lane-w)
                 (let ((nx (normalize-packed-lane inner lane-w)))
                   (if (and (consp nx) (member (car nx) '(wrap bit-field)))
                       nx
                       `(wrap ,lane-w ,nx))))))
          ((and (eq (car x) 'ash) (= (length x) 3) (integerp (third x))
                (< (third x) 0) (zerop (mod (- (third x)) lane-w)) (< (- (third x)) 128)
                (let ((u (uwidth (second x)))) (and u (<= u (+ (- (third x)) lane-w)))))
           `(bit-field ,(normalize-packed-lane (second x) lane-w) ,(- (third x)) ,lane-w))
          ((and (eq (car x) 'lane-le) (= (length x) 4) (integerp (second x)) (integerp (fourth x)))
           (lane-slice-form (normalize-packed-lane (third x) lane-w) (second x) (fourth x)))
          (t (cons (car x) (mapcar (lambda (c) (normalize-packed-lane c lane-w)) (cdr x))))))

  (defun pack-dpb-lanes (w lanes)
    "Build (wrap 128 (dpb l0 (byte w 0) ... 0)) from LANES of width W."
    (let ((acc 0))
      (loop for l in (reverse lanes)
            for off from (* w (1- (length lanes))) downto 0 by w
            do (setq acc `(dpb ,l (byte ,w ,off) ,acc)))
      `(wrap 128 ,acc)))

  (defun collect-add-terms (x)
    "Flatten nested W-bit additions in X into a list of summands."
    (let ((u (if (and (consp x) (eq (car x) 'wrap) (= (length x) 3)) (third x) x)))
      (if (and (consp u) (eq (car u) '+))
          (mapcan #'collect-add-terms (cdr u))
          (list x))))

  (defun find-lane-add-pair (x w k)
    "Find (values rest-terms base-a base-b) for any (+ ... a_k b_k) node in X."
    (labels ((scan (node)
               (when (consp node)
                 (let* ((u (if (and (eq (car node) 'wrap) (eql (second node) w) (= (length node) 3))
                               (third node) node)))
                   (when (and (consp u) (eq (car u) '+))
                     (let ((terms (collect-add-terms u)))
                       (loop for (ta . rest-a) on terms do
                         (let ((ba (lane-vector-base ta w k)))
                           (when (and ba (let ((ua (uwidth ba))) (or (null ua) (<= ua 128))))
                             (loop for tb in rest-a do
                               (let ((bb (lane-vector-base tb w k)))
                                 (when (and bb (let ((ub (uwidth bb))) (or (null ub) (<= ub 128))))
                                   (let ((rem (loop for item in terms
                                                    unless (or (eq item ta) (eq item tb))
                                                    collect item)))
                                     (return-from scan (values node rem ba bb))))))))))))
                 (dolist (c (cdr node))
                   (multiple-value-bind (hit rem ba bb) (scan c)
                     (when hit (return-from scan (values hit rem ba bb))))))))
      (scan x)))

  (defun factor-packed-lane-add (w lanes)
    "If every lane K in LANES adds lane K of the same vectors A and B, factor
     (A + B) as a lane-wise vector add, substitute reused earlier lanes, and pack."
    (let ((hits (loop for lane in lanes for k from 0
                      collect (multiple-value-list (find-lane-add-pair lane w k)))))
      (when (every #'first hits)
        (let ((a0 (third (first hits)))
              (b0 (fourth (first hits))))
          (when (and a0 b0
                     (every (lambda (h) (and (equal (third h) a0) (equal (fourth h) b0))) (cdr hits)))
            (let* ((vadd `(vmap ,w (lambda (%a %b) (wrap ,w (+ %a %b))) ,a0 ,b0))
                   (prev-substs nil)
                   (new-lanes
                     (loop for lane in lanes
                           for h in hits
                           for k from 0
                           for target = (first h)
                           for rem = (second h)
                           for slice = (lane-slice-form vadd w k)
                           for rewritten = (labels ((sub (node)
                                                      (cond ((equal node target)
                                                             (if rem
                                                                 (let ((srem (mapcar #'sub rem)))
                                                                   `(wrap ,w (+ ,slice ,@(if (= (length srem) 1)
                                                                                             srem
                                                                                             `((+ ,@srem))))))
                                                                 slice))
                                                            ((assoc node prev-substs :test #'equal)
                                                             (cdr (assoc node prev-substs :test #'equal)))
                                                            ((atom node) node)
                                                            (t (cons (car node) (mapcar #'sub (cdr node)))))))
                                             (normalize-packed-lane (sub lane) w))
                           do (let ((unwrapped (if (and (consp lane) (eq (car lane) 'wrap)
                                                        (eql (second lane) w) (= (length lane) 3))
                                                   (third lane) nil)))
                                (push (cons lane rewritten) prev-substs)
                                (when unwrapped (push (cons unwrapped rewritten) prev-substs)))
                           collect rewritten)))
              (list (pack-dpb-lanes w new-lanes)
                    (cons 'logior (loop for l in new-lanes for k from 0
                                        collect (if (= k 0) l `(ash ,l ,(* w k))))))))))))

  (defun narrowing-vlanes-alternative (expr)
    "If EXPR is a 64-bit narrowing (vlanes-le w n (e) body) with w*n = 64 reading
     (lane-le 2w R e), rewrite it to a 2w-bit vmap plus low-w bit-field gathers."
    (let ((expr (if (and (consp expr) (eq (car expr) 'wrap) (eql (second expr) 128))
                    (third expr)
                    expr)))
      (when (and (consp expr) (eq (car expr) 'vlanes-le) (= (length expr) 5)
                 (member (second expr) '(8 16 32)) (integerp (third expr))
                 (= (* (second expr) (third expr)) 64)
                 (consp (fourth expr)) (= (length (fourth expr)) 1)
                 (symbolp (car (fourth expr))))
        (let* ((w (second expr)) (n (third expr)) (e (car (fourth expr)))
               (body (fifth expr)) (w2 (* 2 w)) (regs nil) (params nil))
          (labels ((walk (x)
                     (cond ((eq x e) (values nil nil))
                           ((or (atom x) (eq (car x) 'quote)) (values x t))
                           ((and (eq (car x) 'lane-le) (= (length x) 4) (eql (second x) w2)
                                 (or (eq (fourth x) e) (equal (fourth x) `(+ ,e 0)))
                                 (not (mentions-p (third x) (list e))))
                            (let ((pos (position (third x) regs :test #'equal)))
                              (unless pos
                                (setq pos (length regs))
                                (setq regs (nconc regs (list (third x)))
                                      params (nconc params (list (intern (format nil "%NL~D" pos) :isel)))))
                              (values (nth pos params) t)))
                           (t (let ((args nil))
                                (dolist (a (cdr x) (values (cons (car x) (nreverse args)) t))
                                  (multiple-value-bind (r ok) (walk a)
                                    (unless ok (return-from walk (values nil nil)))
                                    (push r args))))))))
            (multiple-value-bind (rw ok) (walk body)
              (when (and ok regs (<= (length regs) 4))
                (let ((src (if (symbolp rw)
                               (first regs)
                               (let ((inner (if (and (consp rw) (eq (car rw) 'ash) (= (length rw) 3)
                                                     (integerp (third rw)) (<= (- w) (third rw) 0))
                                                (let ((arg (second rw)))
                                                  (when (and (consp arg) (eq (car arg) '+) (= (length arg) 3)
                                                             (consp (second arg)) (member (car (second arg)) '(+ -)))
                                                    (setq arg `(+ (wrap ,w2 ,(second arg)) ,(third arg))))
                                                  `(wrap ,w2 (ash (wrap ,w2 ,arg) ,(third rw))))
                                                `(wrap ,w2 ,rw))))
                                 (simp `(vmap ,w2 (lambda ,params ,inner) ,@regs))))))
                  (cons 'logior
                        (loop for i below n
                              for bf = `(bit-field ,src ,(* 2 w i) ,w)
                              collect (if (zerop i) bf `(ash ,bf ,(* w i)))))))))))))

  (defun scalar64-vmap-alternative (expr)
    "If EXPR has uwidth <= 64 and reads 128-bit leaves solely through low-64 views,
     lift it to (wrap 64 (vmap 64 ...)) so XMM low-lane vector tiles cover it."
    (let ((u (uwidth expr)))
      (when (and u (<= u 64) (consp expr) (not (and *leaf-p* (funcall *leaf-p* expr :v128 nil)))
                 (not (member (car expr) '(vmap vlanes-le vsplat dpb bswap rotl bit-field ldb bit-at)))
                 (not (and (eq (car expr) 'ash) (consp (second expr))
                           (member (car (second expr)) '(bit-field ldb))))
                 (not (and (eq (car expr) 'wrap) (consp (third expr)) (member (car (third expr)) '(vmap vsplat)))))
        (let ((regs nil) (params nil) (views 0))
          (labels ((wide-leaf-p (x) (and *leaf-p* (funcall *leaf-p* x :v128 nil) (let ((w (uwidth x))) (and w (> w 64)))))
                   (param-for (r)
                     (let ((pos (position r regs :test #'equal)))
                       (unless pos
                         (setq pos (length regs))
                         (setq regs (nconc regs (list r))
                               params (nconc params (list (intern (format nil "%S64_~D" pos) :isel)))))
                       (nth pos params)))
                   (low64-view (x)
                     (cond ((and (eq (car x) 'lane-le) (= (length x) 4) (eql (second x) 64)
                                 (eql (fourth x) 0) (wide-leaf-p (third x)))
                            (incf views) (param-for (third x)))
                           ((and (eq (car x) 'wrap) (= (length x) 3) (integerp (second x))
                                 (<= (second x) 64) (wide-leaf-p (third x)))
                            (incf views)
                            (let ((p (param-for (third x))))
                              (if (= (second x) 64) p `(wrap ,(second x) ,p))))
                           ((and (eq (car x) 'sext) (= (length x) 3) (integerp (second x))
                                 (<= (second x) 64) (wide-leaf-p (third x)))
                            (incf views) `(sext ,(second x) ,(param-for (third x))))
                           ((and (eq (car x) 'bit-field) (= (length x) 4)
                                 (integerp (third x)) (integerp (fourth x))
                                 (<= (+ (third x) (fourth x)) 64) (wide-leaf-p (second x)))
                            (incf views)
                            (let ((p (param-for (second x))))
                              (if (and (= (third x) 0) (= (fourth x) 64))
                                  p
                                  `(bit-field ,p ,(third x) ,(fourth x)))))
                           ((and (eq (car x) 'ldb) (= (length x) 3)
                                 (consp (second x)) (eq (car (second x)) 'byte)
                                 (integerp (second (second x))) (integerp (third (second x)))
                                 (<= (+ (second (second x)) (third (second x))) 64)
                                 (wide-leaf-p (third x)))
                            (incf views)
                            (let ((p (param-for (third x))))
                              (if (and (= (third (second x)) 0) (= (second (second x)) 64))
                                  p
                                  `(ldb ,(second x) ,p))))
                           ((and (eq (car x) 'bit-at) (= (length x) 3)
                                 (integerp (third x)) (< (third x) 64) (wide-leaf-p (second x)))
                            (incf views) `(bit-at ,(param-for (second x)) ,(third x)))))
                   (walk (x)
                     (cond ((wide-leaf-p x) (values nil nil))
                           ((or (atom x) (eq (car x) 'quote)) (values x t))
                           ((not (member (car x)
                                         '(wrap sext bit-field ldb bit-at byte
                                           logand logior logxor lognot + - * ash
                                           abs min max avgr if eql = /= < > <= >=
                                           and or not b2i carry-out lane-le)))
                            (values nil nil))
                           (t (let ((v (low64-view x)))
                                (if v
                                    (values v t)
                                    (let ((args nil))
                                      (dolist (a (cdr x) (values (cons (car x) (nreverse args)) t))
                                        (multiple-value-bind (r ok) (walk a)
                                          (unless ok (return-from walk (values nil nil)))
                                          (push r args))))))))))
            (multiple-value-bind (rw ok) (walk expr)
              (when (and ok regs (<= (length regs) 4)
                         ;; skip trivial single-view wrap/lane-le so MOVQ covers it directly
                         (not (and (= views 1) (symbolp rw))))
                (simp `(wrap 64 (vmap 64 (lambda ,params (wrap 64 ,rw)) ,@regs))))))))))

  (defun pass-through-lane-of (x)
    "the value whose lane X passes through at its own place, (ash (wrap w (ash v (- s))) s) or, at place 0,
     (wrap w v): its V; else nil"
    (cond ((and (consp x) (eq (car x) 'ash) (= (length x) 3) (integerp (third x)) (>= (third x) 0))
           (let ((y (second x)) (s (third x)))
             (and (consp y) (eq (car y) 'wrap) (= (length y) 3) (integerp (second y))
                  (let ((z (third y)))
                    (cond ((and (consp z) (eq (car z) 'ash) (= (length z) 3) (eql (third z) (- s))) (second z))
                          ((= s 0) z))))))
          ((and (consp x) (eq (car x) 'wrap) (= (length x) 3) (integerp (second x))) (third x))))

  (defun pass-through-lanes-p (args)
    "do two or more of ARGS (an OR's operands) pass lanes of one value through at their own place
     (PASS-THROUGH-LANE-OF)?"
    (let ((vs (remove nil (mapcar #'pass-through-lane-of args))))
      (loop for (v . rest) on vs thereis (member v rest :test #'equal))))

  (defun vocabulary-alternatives (expr kind)
    "other spellings of EXPR as a 64-bit register operand (KIND :i64) or a
     128-bit vector operand (KIND :v128), identities of the core vocabulary
     true on any host (a pair's *ALTERNATIVES*)"
    (cond
      ((and (eq kind :v128) (consp expr))
       (let ((out nil))
         (when (and (not (member (car expr) '(wrap :reg :rf :slot))) (uwidth expr) (<= (uwidth expr) 128))
           (push `(wrap 128 ,expr) out))
         (when (and (eq (car expr) 'rotl) (= (length expr) 4) (integerp (second expr)) (<= (second expr) 128))
           (push `(wrap ,(second expr) ,expr) out))
         (when (and (member (car expr) '(logand logior logxor)) (= (length expr) 3))
           (push (list (car expr) (third expr) (second expr)) out))
         ;; an operation of 3 or more operands regrouped as pairs (SHA1SU1's four words, PADSBH's eight
         ;; halfwords), but not a packing that passes two or more lanes of one value through at their own
         ;; place (PASS-THROUGH-LANES-P: a lane put in at a lane its fields choose, the other 15 bytes ORed
         ;; with it): that is an insert or a blend of the value, covered whole, and its fold's 15 nested
         ;; nodes, each tried with its alternatives for each choice, filled ctil's cons container
         (when (and (member (car expr) '(logand logior logxor)) (> (length expr) 3)
                    (not (pass-through-lanes-p (cdr expr))))
           (let ((op (car expr)) (args (cdr expr)))
             (if (= (length args) 3)
                 (destructuring-bind (a b c) args
                   (push `(,op (,op ,a ,b) ,c) out)
                   (push `(,op (,op ,a ,c) ,b) out)
                   (push `(,op (,op ,b ,c) ,a) out))
                 (push (reduce (lambda (a b) (list op a b)) args) out))))
         ;; 128-bit byte concatenation: (logior (ash a -k) (ash (wrap/lane-le (128-k) b) (128-k))) <-> PALIGNR
         (when (and (eq (car expr) 'logior) (= (length expr) 3))
           (flet ((match-concat (hi-term lo-term)
                    (when (and (consp hi-term) (eq (car hi-term) 'ash) (= (length hi-term) 3)
                               (integerp (third hi-term)) (< -128 (third hi-term) 0) (zerop (mod (third hi-term) 8))
                               (let ((ua (uwidth (second hi-term)))) (and ua (<= ua 128)))
                               (consp lo-term) (eq (car lo-term) 'ash) (= (length lo-term) 3)
                               (eql (third lo-term) (+ 128 (third hi-term))))
                      (let* ((k (- (third hi-term)))
                             (w (- 128 k))
                             (lo (second lo-term))
                             (b (cond ((and (consp lo) (eq (car lo) 'wrap) (= (length lo) 3) (eql (second lo) w))
                                       (third lo))
                                      ((and (consp lo) (eq (car lo) 'lane-le) (= (length lo) 4)
                                            (eql (second lo) w) (eql (fourth lo) 0))
                                       (third lo)))))
                        (when (and b (let ((ub (uwidth b))) (and ub (<= ub 128))))
                          (push `(wrap 128 (ash (logior (ash ,b 128) ,(second hi-term)) ,(- k))) out))))))
             (match-concat (second expr) (third expr))
             (match-concat (third expr) (second expr))))
         ;; AES VMAP-8 forms in core:aes-* vocabulary (SubBytes, ShiftRows, MixColumns and inverses)
         (let ((p (vmap-parts expr)))
           (when (and p (eql (first p) 8) (= (length (second p)) 1) (= (length (fourth p)) 1))
             (let* ((l (first (second p)))
                    (raw-b (third p))
                    (b (if (and (consp raw-b) (eq (car raw-b) 'wrap) (eql (second raw-b) 8) (= (length raw-b) 3))
                           (third raw-b) raw-b)))
               (cond ((and (consp b) (eq (car b) 'aref) (= (length b) 3)
                           (symbolp (second b)) (consp (third b))
                           (eq (car (third b)) 'aes-shift-byte) (= (length (third b)) 4)
                           (eq (third (third b)) l)
                           (not (mentions-p (second (third b)) (list l))))
                      (let ((s (second (third b))) (dir (fourth (third b))))
                        (cond ((and (eq (second b) 'core:*aes-sbox*) (eql dir 1))
                               (push `(core:aes-sub-bytes (core:aes-shift-rows ,s)) out)
                               (push `(logxor (core:aes-sub-bytes (core:aes-shift-rows ,s)) 0) out))
                              ((and (eq (second b) 'core:*aes-inv-sbox*) (eql dir -1))
                               (push `(core:aes-inv-sub-bytes (core:aes-inv-shift-rows ,s)) out)
                               (push `(logxor (core:aes-inv-sub-bytes (core:aes-inv-shift-rows ,s)) 0) out)))))
                     ((and (consp b) (eq (car b) 'aes-mix-byte) (= (length b) 4)
                           (eq (third b) l) (not (mentions-p (second b) (list l))))
                      (let ((s (second b)) (inv (fourth b)))
                        (if inv
                            (push `(core:aes-inv-mix-columns ,s) out)
                            (progn
                              (push `(core:aes-mix-columns ,s) out)
                              (push `(logxor (core:aes-mix-columns
                                              (core:aes-sub-bytes
                                               (core:aes-shift-rows
                                                (logxor (core:aes-inv-sub-bytes
                                                         (core:aes-inv-shift-rows ,s))
                                                        0))))
                                             0)
                                    out)))))))))
         ;; un-index (vmap w (lambda (e) ... (lane-le w X e) ...) idx) into (vmap w (lambda (l0 ...) body') X ...)
         (let ((p (vmap-parts expr)))
           (when (and p (member (first p) '(8 16 32 64)) (= (length (second p)) 1) (= (length (fourth p)) 1)
                      (eql (first (fourth p)) (let ((k (floor 128 (first p))))
                                                (loop for i below k sum (ash i (* (first p) i))))))
             (let* ((w (first p)) (l (first (second p))) (body (third p))
                    (xs nil) (lvars nil) (n 0))
               (labels ((subst-let (x)
                          ;; inline single-variable LET binding a (lane-le w X l) so X turns into a VMAP arg
                          (if (and (consp x) (eq (car x) 'let) (= (length x) 3)
                                   (consp (second x)) (= (length (second x)) 1)
                                   (consp (first (second x))) (= (length (first (second x))) 2)
                                   (let ((val (second (first (second x)))))
                                     (and (consp val) (eq (car val) 'lane-le) (= (length val) 4)
                                          (eql (second val) w) (eq (fourth val) l)
                                          (not (mentions-p (third val) (list l))))))
                              (subst (second (first (second x))) (first (first (second x))) (third x))
                              x))
                        (walk (x)
                          (cond ((atom x) x)
                                ((and (eq (car x) 'lane-le) (= (length x) 4)
                                      (eql (second x) w) (eq (fourth x) l)
                                      (not (mentions-p (third x) (list l)))
                                      (let ((ux (uwidth (third x)))) (and ux (<= ux 128))))
                                 (let ((pos (position (third x) xs :test #'equal)))
                                   (if pos
                                       (nth pos lvars)
                                       (let ((lv (intern (format nil "%UL~D" n) :isel)))
                                         (incf n)
                                         (setq xs (append xs (list (third x)))
                                               lvars (append lvars (list lv)))
                                         lv))))
                                (t (cons (car x) (mapcar #'walk (cdr x)))))))
                 (let ((wb (walk (subst-let body))))
                   (when (and xs (not (mentions-p wb (list l))))
                     (push (simp `(vmap ,w (lambda ,lvars (wrap ,w ,wb)) ,@xs)) out)))))))
         ;; Generic packed 128-bit lanes (16x8, 32x4, 64x2): lane XOR split, VMAP lifting,
         ;; and lane-wise vector add factoring + DPB pack
         (multiple-value-bind (w lanes) (packed-lanes-128 expr)
           (when w
             (let ((top (car (last lanes)))
                   (top-off (* w (1- (length lanes)))))
               (when (and (consp top) (eq (car top) 'logxor) (= (length top) 3)
                          (let ((ua (uwidth (second top))) (ub (uwidth (third top))))
                            (and ua ub (<= ua w) (<= ub w))))
                 (let ((prefix (loop for l in (butlast lanes) for k from 0
                                     collect (if (= k 0) l `(ash ,l ,(* w k))))))
                   (push `(logxor (logior ,@prefix (ash ,(second top) ,top-off))
                                  (ash ,(third top) ,top-off))
                         out)
                   (push `(logxor (logior ,@prefix (ash ,(third top) ,top-off))
                                  (ash ,(second top) ,top-off))
                         out))))
             (let ((bases nil))
               (labels ((collect-l0 (x)
                          (let ((b (lane-vector-base x w 0)))
                            (cond ((and b (let ((ub (uwidth b))) (or (null ub) (<= ub 128))))
                                   (pushnew b bases :test #'equal))
                                  ((consp x) (dolist (c (cdr x)) (collect-l0 c)))))))
                 (collect-l0 (first lanes)))
               (when bases
                 (let* ((lvars (loop for i below (length bases)
                                     collect (intern (format nil "%PL~D" i) :isel)))
                        (pairs (mapcar #'cons bases lvars)))
                   (labels ((gen (x k)
                              (let ((b (lane-vector-base x w k)))
                                (cond ((and b (assoc b pairs :test #'equal))
                                       (cdr (assoc b pairs :test #'equal)))
                                      ((atom x) x)
                                      (t (cons (car x) (mapcar (lambda (c) (gen c k)) (cdr x))))))))
                     (let ((gs (loop for l in lanes for k from 0 collect (gen l k))))
                       (when (every (lambda (g) (equal g (first gs))) (cdr gs))
                         (push `(vmap ,w (lambda ,lvars (wrap ,w ,(first gs))) ,@bases) out)))))))
             (dolist (alt (factor-packed-lane-add w lanes))
               (push alt out))))
         ;; Byte-shifted narrow value (e.g. PSLLDQ) and lifted vector lane rotate (e.g. VPROL* + PSLLDQ)
         (when (and (eq (car expr) 'ash) (= (length expr) 3) (integerp (third expr))
                    (< 0 (third expr) 128) (zerop (mod (third expr) 8)))
           (let* ((shift (third expr))
                  (val (second expr))
                  (w (- 128 shift)))
             (when (let ((u (uwidth val))) (and u (<= u w)))
               (push `(wrap 128 (ash (wrap ,w ,val) ,shift)) out)
               (when (and (consp val) (eq (car val) 'rotl) (= (length val) 4)
                          (integerp (fourth val)) (member (second val) '(8 16 32 64))
                          (<= (second val) w))
                 (let* ((lw (second val))
                        (k (fourth val))
                        (src (lane-vector-base (third val) lw 0)))
                   (when (and src (let ((ua (uwidth src))) (or (null ua) (<= ua 128))))
                     (push `(wrap 128 (ash (vmap ,lw (lambda (%l) (wrap ,lw (rotl ,lw %l ,k))) ,src) ,shift))
                           out)))))))
         ;; a complement of the register is an exclusive or with all ones (VMX's vnor)
         (when (and (eq (car expr) 'wrap) (eql (second expr) 128) (consp (third expr))
                    (eq (car (third expr)) 'lognot) (= (length (third expr)) 2))
           (push `(logxor ,(second (third expr)) ,(1- (ash 1 128))) out))
         ;; a 128-bit byte swap is each 64-bit half byte-swapped, then the two halves swapped
         (when (and (eq (car expr) 'bswap) (eql (second expr) 128) (= (length expr) 3))
           (push `(rotl 128 (vmap 64 (lambda (q) (bswap 64 q)) ,(third expr)) 64) out))
         ;; the lanes of a register folded by MAX, MIN or + (A64's UMAXV ... SMINV, ADDV, SADDLV, UADDLV): a tree
         ;; of lane maps
         (let ((tree (lane-fold-tree expr)))
           (when tree (push tree out)))
         ;; a lane map that moves whole lanes of one or two registers by their LSB-0 index (A64's UZP1, ZIP1,
         ;; TRN1 of any element size) as its bytes moved, and one whose lane is computed from such gathers (the
         ;; pairwise ADDP, SMAXP ...) as a lane map of those gathers (permute.lisp)
         (let ((g (perm-lane-gather-bytes expr)))
           (when g (push g out)))
         (let ((h (perm-lane-gather-hoist expr)))
           (when h (push h out)))
         ;; a lane map that only moves whole lanes (each lane a register's lane at an index its own index
         ;; computes, chosen by tests of that index: VMX's merges) moves bytes: byte j of element l (the
         ;; index vector numbers elements from the top, as big-endian lanes) is byte j of the lane it
         ;; reads, that lane's little-endian byte n - 1 - j, so the map at 8 bits is a byte gather (PSHUFB).
         ;; A lane may be the low bits of a wider lane (VMX's packs modulo), the lane of the map's width at
         ;; the index scaled; that index is read modulo the wider lanes' count, so that it stays in the
         ;; register in the lanes the other branch takes (it is in range where it is read)
         (let ((p (vmap-parts expr)))
           (when (and p (member (first p) '(8 16 32 64)) (= (length (second p)) 1) (= (length (fourth p)) 1)
                      (eql (first (fourth p)) (let ((k (floor 128 (first p))))
                                                (loop for i below k sum (ash (- k 1 i) (* (first p) i))))))
             (let* ((w (first p)) (n (floor w 8)) (l (first (second p)))
                    (lane (if (= n 1) l `(ash ,l ,(- (1- (integer-length n)))))) (ok t) (wider nil))
               (labels ((leaf (x)
                          ;; (wrap w (lane-le W R E)), W a multiple of w; (lane-le w R E) too
                          (let ((y (if (and (consp x) (eq (car x) 'wrap) (eql (second x) w)) (third x) x)))
                            (and (consp y) (eq (car y) 'lane-le) (integerp (second y)) (= (length y) 4)
                                 (= (mod (second y) w) 0) (or (eql (second y) w) (not (eq y x)))
                                 (not (mentions-p (third y) (list l))) y)))
                        (walk (x)
                          (cond ((leaf x)
                                 (let* ((y (leaf x)) (big (second y)) (e (subst lane l (fourth y)))
                                        (ew (if (= big w) e
                                                (progn (setq wider t)
                                                       `(* ,(floor big w) (logand ,e ,(1- (floor 128 big))))))))
                                   `(wrap 8 (lane-le 8 ,(third y)
                                                     ,(if (= n 1) ew `(+ (* ,n ,ew) (- ,(1- n) (logand ,l ,(1- n)))))))))
                                ((and (consp x) (eq (car x) 'if) (= (length x) 4))
                                 (list 'if (subst lane l (second x)) (walk (third x)) (walk (fourth x))))
                                (t (setq ok nil) x))))
                 (let ((body (walk (third p))))
                   ;; a map of bytes that reads only bytes is already that gather
                   (when (and ok (or (> w 8) wider))
                     (push (simp `(vmap 8 (lambda (,l) ,body) ,(loop for i below 16 sum (ash (- 15 i) (* 8 i)))))
                           out)))))))
         ;; a lane map of narrower lanes sign-extended (VMX's unpacks) is the map of bytes that puts each
         ;; narrow lane at the top of its lane, then each lane shifted down arithmetically by the difference
         ;; (PSHUFB, then PSRAW or PSRAD): byte j < nv of element l (big-endian numbering, as the index
         ;; vector's) is the narrow element's byte j, its lane's little-endian byte nv - 1 - j; the rest 0
         ;; (the index read modulo nv there, so that it stays in the register in every lane)
         (let ((p (vmap-parts expr)))
           (when (and p (member (first p) '(16 32)) (= (length (second p)) 1) (= (length (fourth p)) 1)
                      (eql (first (fourth p)) (let ((k (floor 128 (first p))))
                                                (loop for i below k sum (ash (- k 1 i) (* (first p) i))))))
             (let* ((w (first p)) (l (first (second p))) (body (third p))
                    (inner (if (and (consp body) (eq (car body) 'wrap) (eql (second body) w)) (third body) body)))
               (when (and (consp inner) (eq (car inner) 'sext) (integerp (second inner)) (< (second inner) w)
                          (member (second inner) '(8 16))
                          (consp (third inner)) (eq (car (third inner)) 'lane-le)
                          (eql (second (third inner)) (second inner)) (= (length (third inner)) 4)
                          (not (mentions-p (third (third inner)) (list l))))
                 (let* ((v (second inner)) (r (third (third inner))) (e (fourth (third inner)))
                        (n (floor w 8)) (nv (floor v 8))
                        (elem `(ash ,l ,(- (1- (integer-length n))))) (j `(logand ,l ,(1- n)))
                        (bytes `(vmap 8 (lambda (,l) (if (< ,j ,nv)
                                                         (wrap 8 (lane-le 8 ,r (+ (* ,nv ,(subst elem l e)) (- ,(1- nv) (logand ,j ,(1- nv))))))
                                                         0))
                                      ,(loop for i below 16 sum (ash (- 15 i) (* 8 i))))))
                   (push (simp `(vmap ,w (lambda (,l) (wrap ,w (ash (sext ,w ,l) ,(- (- w v))))) ,bytes)) out))))))
         ;; lift static immediates inside a vmap into splatted 128-bit vector operands
         (when (and (eq (car expr) 'vmap) *field-widths*
                    (let ((p (vmap-parts expr)))
                      (and p (mentions-p (third p) (mapcar #'car *field-widths*)))))
           (let ((lifted (simp (lift-immediates expr (mapcar #'car *field-widths*) *field-widths*))))
             (unless (equal lifted expr) (push lifted out))))
         ;; two quadwords side by side, as the unpacks and PINSRQ write it: a 64-bit value at bit 64 or'd
         ;; with one below 2^64 (the SPU's doubles' flags, one slice's in each half of the FPSCR)
         (when (and (eq (car expr) 'logior) (= (length expr) 3))
           (flet ((high (x) (and (consp x) (eq (car x) 'ash) (eql (third x) 64)
                                 (let ((u (uwidth (second x)))) (and u (<= u 64)))
                                 (second x)))
                  (low (x) (let ((u (uwidth x))) (and u (<= u 64)))))
             (let ((h (or (high (second expr)) (high (third expr))))
                   (l (if (high (second expr)) (third expr) (second expr))))
               (when (and h (low l))
                 (push `(wrap 128 (dpb (wrap 64 ,h) (byte 64 64) (dpb (wrap 64 ,l) (byte 64 0) 0))) out)))))
         ;; and one alone at bit 64
         (when (and (eq (car expr) 'ash) (eql (third expr) 64) (let ((u (uwidth (second expr)))) (and u (<= u 64))))
           (push `(wrap 128 (dpb (wrap 64 ,(second expr)) (byte 64 64) (dpb (wrap 64 0) (byte 64 0) 0))) out))
         ;; 128-bit bit-insert into 0 at bit 0 is just the wrapped value (MOVD/MOVQ xmm, r)
         (when (and (eq (car expr) 'dpb) (consp (third expr)) (eq (car (third expr)) 'byte)
                    (eql (third (third expr)) 0) (eql (fourth expr) 0) (integerp (second (third expr))))
           (push (simp `(wrap ,(second (third expr)) ,(second expr))) out))
         ;; 64-bit insert of a narrowing lane map into top half of a 128-bit vector
         (when (and (eq (car expr) 'dpb) (= (length expr) 4)
                    (equal (third expr) '(byte 64 64)))
           (let ((hi (narrowing-vlanes-alternative (second expr))))
             (when hi
               (push `(logior (ash ,hi 64) (wrap 64 ,(fourth expr))) out))))
         ;; narrowing lane maps (xtn, addhn, raddhn, subhn, rsubhn)
         (let ((nv (narrowing-vlanes-alternative expr)))
           (when nv (push nv out)))
         ;; scalar 64-bit SIMD reading VREGs only via low-64 views
         (let ((sv (scalar64-vmap-alternative expr)))
           (when sv (push sv out)))
         ;; a 128-bit value rotated or shifted by N < 64 bits as one map of 64-bit lanes
         (dolist (r (funnel-shift-alternatives expr)) (push r out))
         (nreverse out)))
      ((and (eq kind :k64) (consp expr))
       (flet ((w16 (x)
                (cond ((integerp x) (logand x #xFFFF))
                      ((and (consp x) (eq (car x) 'wrap) (eql (second x) 16)) x)
                      (t (list 'wrap 16 x)))))
         (let ((out nil))
           (when (and (not (member (car expr) '(wrap :reg :rf :slot :fpr))) (uwidth expr) (<= (uwidth expr) 64))
             (push `(wrap 64 ,expr) out)
             (when (< (uwidth expr) 64) (push `(wrap ,(uwidth expr) ,expr) out))
             (when (< (uwidth expr) 16) (push `(wrap 16 ,expr) out)))
           (when (and (eq (car expr) 'wrap) (eql (second expr) 16) (consp (third expr))
                      (member (car (third expr)) '(logand logior logxor)) (= (length (third expr)) 3))
             (let* ((op (car (third expr))) (a (second (third expr))) (b (third (third expr)))
                    (a16 (w16 a)) (b16 (w16 b)))
               (push (list op a16 b16) out)))
           (when (and (member (car expr) '(logand logior logxor)) (> (length expr) 3))
             (push (reduce (lambda (a b) (list (car expr) a b)) (cdr expr)) out))
           (when (and (member (car expr) '(logand logior logxor)) (= (length expr) 3))
             (let* ((a (second expr)) (b (third expr)) (a16 (w16 a)) (b16 (w16 b)))
               (push (list (car expr) b a) out)
               (unless (and (equal a a16) (equal b b16))
                 (push (list (car expr) a16 b16) out))))
           (when (and (eq (car expr) 'lognot) (= (length expr) 2))
             (push `(wrap 16 (lognot ,(w16 (second expr)))) out))
           out)))
      ((and (eq kind :i64) (consp expr))
       (let ((out nil))
         (when (and (not (member (car expr) '(wrap :reg :rf :slot :fpr))) (uwidth expr) (<= (uwidth expr) 64))
           (push `(wrap 64 ,expr) out)
           (when (< (uwidth expr) 64) (push `(wrap ,(uwidth expr) ,expr) out)))
         (when (and (eq (car expr) 'lane-le) (= (length expr) 4)
                    (member (second expr) '(8 16 32 64)) (eql (fourth expr) 0))
           (push `(wrap ,(second expr) ,(third expr)) out))
         (when (and (eq (car expr) 'rotl) (= (length expr) 4) (integerp (second expr)) (<= (second expr) 64)
                    (not (static-p (third expr)))
                    (not (and (consp (third expr)) (eq (car (third expr)) 'wrap)
                              (integerp (second (third expr))) (<= (second (third expr)) (second expr)))))
           (push `(rotl ,(second expr) (wrap ,(second expr) ,(third expr)) ,(fourth expr)) out))
         ;; (crc32-le c v bits poly): explicit operand wraps (matches SSE4.2 CRC32) and Barrett PCLMULQDQ (for IEEE 802.3 CRC-32)
         (when (and (eq (car expr) 'crc32-le) (= (length expr) 5) (integerp (fourth expr)) (integerp (fifth expr)))
           (let* ((c (second expr)) (v (third expr)) (bits (fourth expr)) (poly (fifth expr))
                  (cw (if (and (consp c) (eq (car c) 'wrap) (eql (second c) 32)) c `(wrap 32 ,c)))
                  (vw (if (or (>= bits 64) (and (consp v) (eq (car v) 'wrap) (eql (second v) bits)))
                          v
                          `(wrap ,bits ,v))))
             (unless (and (equal cw c) (equal vw v))
               (push `(crc32-le ,cw ,vw ,bits ,poly) out))
             (when (and (= poly #xEDB88320) (member bits '(8 16 32 64)))
               (let* ((mask (1- (ash 1 bits)))
                      (inv (logand #xb4e5b025f7011641 mask))
                      (m (cond ((= bits 64) `(logxor (wrap 32 ,c) (wrap 64 ,v)))
                               ((= bits 32) `(wrap 32 (logxor (wrap 32 ,c) (wrap 32 ,v))))
                               (t `(logand (logxor (wrap 32 ,c) ,v) ,mask))))
                      (q (if (= bits 64)
                             `(wrap 64 (core:clmul 64 (wrap 64 ,m) ,inv))
                             `(logand (wrap 64 (core:clmul 64 (wrap 64 ,m) ,inv)) ,mask)))
                      (p `(core:clmul 64 (wrap 64 ,q) #x1db710641)))
                 (if (= bits 64)
                     (push `(wrap 32 (wrap 128 (ash ,p -64))) out)
                     (push `(wrap 32 (logxor (wrap 32 (wrap 128 (ash ,p ,(- bits))))
                                             (ash (wrap 32 ,c) ,(- bits))))
                           out))))))
         ;; a mask below 2^64 reads its operand modulo 2^64 (a sum of two
         ;; words, whose width UWIDTH does not give)
         (when (and (eq (car expr) 'logand) (= (length expr) 3) (integerp (third expr))
                    (<= 0 (third expr)) (< (third expr) (ash 1 64))
                    (not (and (consp (second expr)) (eq (car (second expr)) 'wrap))))
           (push `(logand (wrap 64 ,(second expr)) ,(third expr)) out))
         (when (and (member (car expr) '(+ logand logior logxor)) (> (length expr) 3))
           (push (reduce (lambda (a b) (list (car expr) a b)) (cdr expr)) out))
         ;; ROTL32 doubled into 64 bits (Book I's rotl32x), masked: the
         ;; 32-bit rotate itself when the mask is within the low word
         (when (and (eq (car expr) 'logand) (= (length expr) 3) (static-p (third expr))
                    (consp (second expr)) (eq (car (second expr)) 'logior) (= (length (second expr)) 3))
           (let ((hi (second (second expr))) (lo (third (second expr))))
             (when (and (consp hi) (eq (car hi) 'ash) (eql (third hi) 32) (equal (second hi) lo)
                        (eql (uwidth lo) 32))
               (push `(if (= (ash ,(third expr) -32) 0) (logand ,lo ,(third expr)) ,expr) out))))
         ;; a narrow value as a mask (AND r/m64, r64 with the mask loaded, or PEXTRD on a shifted v128)
         (when (and (eq (car expr) 'wrap) (integerp (second expr)) (< 0 (second expr) 64)
                    (not (static-p (third expr))) (uwidth (third expr)) (<= (uwidth (third expr)) 128)
                    (not (and (consp (third expr)) (eq (car (third expr)) 'logand))))
           (push `(logand ,(third expr) ,(1- (ash 1 (second expr)))) out))
         ;; the low bits of a value of any width (an address of a declared space, taken to its
         ;; bits): the mask of its low 64
         (when (and (eq (car expr) 'wrap) (integerp (second expr)) (< 0 (second expr) 64)
                    (not (static-p (third expr)))
                    (not (and (uwidth (third expr)) (<= (uwidth (third expr)) 128))))
           (push `(logand (wrap 64 ,(third expr)) ,(1- (ash 1 (second expr)))) out))
         ;; a mask of a value of any width reads its low 64 bits only: the register
         ;; holding (wrap 64 value) masked (the sum of an address, taken to a quadword)
         (when (and (eq (car expr) 'logand) (= (length expr) 3))
           (destructuring-bind (a b) (cdr expr)
             (flet ((bounded (x) (let ((w (uwidth x))) (and w (<= w 64))))
                    (open-p (x) (and (not (static-p x)) (not (uwidth x)))))
               (cond ((and (bounded b) (open-p a)) (push `(logand (wrap 64 ,a) ,b) out))
                     ((and (bounded a) (open-p b)) (push `(logand ,a (wrap 64 ,b)) out))))))
         ;; a mask by a value of w bits (known when it runs) reads the other operand's low w bits only: a
         ;; static one whose width nothing bounds (A64's DecodeBitMasks immediate, a product of field
         ;; functions) as those bits, an immediate or a constant the host loads
         (when (and (eq (car expr) 'logand) (= (length expr) 3))
           (destructuring-bind (a b) (cdr expr)
             (flet ((narrow (x) (and (not (static-p x)) (let ((u (uwidth x))) (and u (<= 1 u 64) u))))
                    (wide-static-p (x w)
                      (and (static-p x) (not (integerp x)) (let ((u (uwidth x))) (or (null u) (> u w))))))
               (let ((wa (narrow a)) (wb (narrow b)))
                 (cond ((and wa (wide-static-p b wa)) (push `(logand ,a (wrap ,wa ,b)) out))
                       ((and wb (wide-static-p a wb)) (push `(logand (wrap ,wb ,a) ,b) out)))))))
         ;; a bit field within the low 64 bits of a wider value is that field of its low 64 bits (VMX's
         ;; octet shifts count by bits of a vector register's last byte)
         (when (and (eq (car expr) 'bit-field) (= (length expr) 4) (integerp (third expr)) (integerp (fourth expr))
                    (<= (+ (third expr) (fourth expr)) 64)
                    (let ((u (uwidth (second expr)))) (or (null u) (> u 64))))
           (push `(bit-field (wrap 64 ,(second expr)) ,(third expr) ,(fourth expr)) out))
         ;; the low w bits of a mask read the low w bits of each operand, so each as a w-bit value: a
         ;; sum masked by a negative constant (a vector's aligned address, (wrap 32 (logand (+ ra rb)
         ;; (lognot 15))), which the rule above leaves: -16 is no bounded value)
         (when (and (eq (car expr) 'wrap) (integerp (second expr)) (<= (second expr) 64)
                    (consp (third expr)) (eq (car (third expr)) 'logand) (= (length (third expr)) 3))
           (let ((w (second expr)))
             (flet ((narrow (x)
                      ;; an operand already wrapped to w bits or fewer is its own low w bits, whatever UWIDTH says
                      ;; of it (a whole register's leaf answers 128): wrapped again, each spelling would make one
                      ;; more, a cover that never ends (#781)
                      (if (or (static-p x) (let ((u (uwidth x))) (and u (<= u w)))
                              (and (consp x) (eq (car x) 'wrap) (integerp (second x)) (<= (second x) w)))
                          x
                          `(wrap ,w ,x))))
               (let ((alt `(wrap ,w (logand ,(narrow (second (third expr))) ,(narrow (third (third expr)))))))
                 (unless (equal alt expr) (push alt out))))))
         ;; a count of leading zeros reads its operand's low n bits: of a wider value (a 64-bit register
         ;; counted as a word), those bits
         (when (and (eq (car expr) 'clz) (= (length expr) 3) (integerp (second expr)) (not (static-p (third expr)))
                    (not (let ((w (uwidth (third expr)))) (and w (<= w (second expr))))))
           (push `(clz ,(second expr) (wrap ,(second expr) ,(third expr))) out))
         ;; the high part of a wider value: (wrap k (ash x (- p))) reads x's bits p to p+k-1, which are
         ;; x's low k+p bits shifted down (the high word of a product of two words)
         (when (and (eq (car expr) 'wrap) (integerp (second expr)) (consp (third expr)) (eq (car (third expr)) 'ash)
                    (= (length (third expr)) 3) (integerp (third (third expr))) (< (third (third expr)) 0))
           (let* ((k (second expr)) (x (second (third expr))) (n (third (third expr))) (w (- k n)))
             (when (and (<= w 64) (not (static-p x)) (not (let ((u (uwidth x))) (and u (<= u w)))))
               (push `(ash (wrap ,w ,x) ,n) out))))
         ;; and the signed one: (sext k (ash x (- p))) is x's low k+p bits, read as signed, shifted down
         ;; (the high word of a product of two signed words: IMUL, then SAR)
         (when (and (eq (car expr) 'wrap) (eql (second expr) 64) (consp (third expr)) (eq (car (third expr)) 'sext)
                    (integerp (second (third expr))) (consp (third (third expr)))
                    (eq (car (third (third expr))) 'ash) (= (length (third (third expr))) 3)
                    (integerp (third (third (third expr)))) (< (third (third (third expr))) 0))
           (let* ((k (second (third expr))) (sh (third (third expr))) (x (second sh)) (n (third sh)) (w (- k n)))
             (when (and (<= w 64) (not (static-p x)))
               (push `(wrap 64 (ash (sext ,w (wrap ,w ,x)) ,n)) out))))
         ;; a signed value narrower than the register, shifted: the register that holds it sign-extended
         ;; (a word shifted right algebraically: MOVSXD, then SAR)
         (when (and (eq (car expr) 'wrap) (eql (second expr) 64) (consp (third expr)) (eq (car (third expr)) 'ash)
                    (= (length (third expr)) 3) (consp (second (third expr))) (eq (car (second (third expr))) 'sext)
                    (integerp (second (second (third expr)))) (< (second (second (third expr))) 64)
                    (not (static-p (third (second (third expr))))))
           (push `(wrap 64 (ash (sext 64 (wrap 64 ,(second (third expr)))) ,(third (third expr)))) out))
         ;; a rotate takes its count modulo its width n (core's ROTL and ROTR): a static count wider than a
         ;; width 2^k needs (A64's 32-bit SBFM and UBFM rotate by immr, a 6-bit field) as its low k bits, the
         ;; count a host's rotate by an immediate takes
         (when (and (member (car expr) '(rotl rotr)) (= (length expr) 4) (integerp (second expr))
                    (<= 2 (second expr) 64) (= (logcount (second expr)) 1)
                    (static-p (fourth expr)) (not (integerp (fourth expr))))
           (let ((k (1- (integer-length (second expr)))) (u (uwidth (fourth expr))))
             (when (or (null u) (> u k))
               (push `(,(car expr) ,(second expr) ,(third expr) (wrap ,k ,(fourth expr))) out))))
         ;; a rotate by a count known when the code runs: the value shifted up by the count and down by
         ;; the rest, n - count (n for a count of 0, where a shift of the n-bit value in a wider register
         ;; gives 0), cut to n bits. The count is at most n - 1 (its width says so): ROTL takes it modulo n
         (flet ((rot-count-reg (c n)
                  (let ((k (1- (integer-length n))))
                    (if (and (consp c)
                             (or (and (eq (car c) 'bit-field) (= (length c) 4)
                                      (eql (third c) 0) (eql (fourth c) k))
                                 (and (eq (car c) 'wrap) (= (length c) 3) (eql (second c) k))
                                 (and (eq (car c) 'logand) (= (length c) 3)
                                      (eql (third c) (1- (ash 1 k))))))
                        (let ((base (if (eq (car c) 'wrap) (third c) (second c))))
                          (if (let ((u (uwidth base))) (and u (<= u 64))) base c))
                        c))))
           (when (and (eq (car expr) 'rotl) (= (length expr) 4) (integerp (second expr)) (<= (second expr) 64)
                      (not (static-p (fourth expr))))
             (let* ((n (second expr)) (x (third expr)) (c (fourth expr)) (cw (uwidth c))
                    (v (if (let ((u (uwidth x))) (and u (<= u n))) x `(wrap ,n ,x)))
                    (r (rot-count-reg c n)))
               (when (and cw (<= (ash 1 cw) n))
                 (if (= n 64)
                     ;; in a 64-bit register the shifts take their counts modulo 64: down by -count
                     (push `(logior (wrap 64 (ash ,v ,c)) (ash ,v (- (bit-field (wrap 64 (- ,r)) 0 6)))) out)
                     (progn
                       (push `(wrap ,n (logior (wrap 64 (ash ,v ,c)) (ash ,v (- (- ,n ,c))))) out)
                       (when (= n 32)
                         (push `(logior (wrap 32 (ash ,v ,c)) (ash ,v (- (bit-field (wrap 32 (- ,r)) 0 5)))) out)))))))
           ;; a rotate of n bits (a power of 2) by a count known when the instruction is translated that may
           ;; pass n - 1 (A64's 32-bit bitfields rotate by immr's 6 bits): the same rotate by the count's low
           ;; bits, which a host's rotate by an immediate reads (a rotate takes its count modulo n)
           (when (and (member (car expr) '(rotl rotr)) (= (length expr) 4) (integerp (second expr))
                      (<= 2 (second expr) 64) (= (logcount (second expr)) 1)
                      (static-p (fourth expr)) (not (integerp (fourth expr))))
             (multiple-value-bind (lo hi) (const-range (fourth expr))
               (unless (and lo (>= lo 0) (< hi (second expr)))
                 (push (list (car expr) (second expr) (third expr) `(logand ,(fourth expr) ,(1- (second expr))))
                       out))))
           ;; and a rotate the other way: the value shifted down by the count, or'ed with its low n bits
           ;; shifted up by n - count (none for a count of 0, where the shift up by n leaves no bit of the
           ;; n): no wrap of the whole, which a cover would make a move of its own; the count at most n - 1
           (when (and (eq (car expr) 'rotr) (= (length expr) 4) (integerp (second expr)) (<= (second expr) 64)
                      (not (static-p (fourth expr))))
             (let* ((n (second expr)) (x (third expr)) (c (fourth expr)) (cw (uwidth c))
                    (v (if (let ((u (uwidth x))) (and u (<= u n))) x `(wrap ,n ,x)))
                    (r (rot-count-reg c n)))
               (when (and cw (<= (ash 1 cw) n))
                 (if (= n 64)
                     (push `(logior (ash ,v (- ,c)) (wrap 64 (ash ,v (bit-field (wrap 64 (- ,r)) 0 6)))) out)
                     (progn
                       (push `(logior (ash ,v (- ,c)) (wrap ,n (ash ,v (- ,n ,c)))) out)
                       (when (= n 32)
                         (push `(logior (ash ,v (- ,c)) (wrap 32 (ash ,v (bit-field (wrap 32 (- ,r)) 0 5)))) out))))))))
         ;; a bit reversal of a whole number of bytes (under a wrap that keeps its n bits, as a guest's
         ;; result writes it): the bits of each byte reversed by three swaps (neighbouring bits, then pairs,
         ;; then nibbles: each half of a group under its alternating mask moved to the other half), then the
         ;; bytes reversed
         (let ((r (if (and (eq (car expr) 'wrap) (integerp (second expr)) (consp (third expr))
                           (eq (car (third expr)) 'bitrev) (integerp (second (third expr)))
                           (>= (second expr) (second (third expr))))
                      (third expr)
                      expr)))
           (when (and (eq (car r) 'bitrev) (= (length r) 3) (member (second r) '(8 16 32 64)))
             (let* ((n (second r)) (x (third r))
                    (v (if (let ((u (uwidth x))) (and u (<= u n))) x `(wrap ,n ,x))))
               (dolist (k '(1 2 4))
                 (let ((m (loop for i below n when (evenp (floor i k)) sum (ash 1 i))))
                   ;; the half moved up stays within the n bits (the mask's top k bits are 0): a wrap only
                   ;; where a register needs one to hold it, as a cover would make a wrap a move of its own
                   (setq v `(logior (logand (ash ,v ,(- k)) ,m)
                                    ,(if (= n 64) `(wrap 64 (ash (logand ,v ,m) ,k)) `(ash (logand ,v ,m) ,k))))))
               (push (if (= n 8) v `(bswap ,n ,v)) out))))
         ;; a flag that two tests make, (b2i (and/or ...)) as IF-FORMS or raw AND/OR writes it
         (when (and (eq (car expr) 'b2i) (= (length expr) 2) (consp (second expr)))
           (let ((c (second expr)))
             (cond ((and (eq (car c) 'if) (= (length c) 4) (null (fourth c)))
                    (push `(if ,(second c) (b2i ,(third c)) 0) out)
                    (push `(logand (b2i ,(second c)) (b2i ,(third c))) out))
                   ((and (eq (car c) 'if) (= (length c) 4)
                         (or (eq (third c) t) (equal (third c) (second c))))
                    (push `(if ,(second c) 1 (b2i ,(fourth c))) out)
                    (push `(logior (b2i ,(second c)) (b2i ,(fourth c))) out))
                   ((and (eq (car c) 'or) (cdr c))
                    (if (null (cddr c))
                        (push `(b2i ,(second c)) out)
                        (let ((rest (if (cdddr c) (cons 'or (cddr c)) (third c))))
                          (push `(if ,(second c) 1 (b2i ,rest)) out)
                          (push `(logior (b2i ,(second c)) (b2i ,rest)) out))))
                   ((and (eq (car c) 'and) (cdr c))
                    (if (null (cddr c))
                        (push `(b2i ,(second c)) out)
                        (let ((rest (if (cdddr c) (cons 'and (cddr c)) (third c))))
                          (push `(if ,(second c) (b2i ,rest) 0) out)
                          (push `(logand (b2i ,(second c)) (b2i ,rest)) out)))))))
         ;; a value sign-extended from bit k, masked by a mask never negative and narrower than k bits: the
         ;; value itself masked (the bits such a mask reads are the same in both: the PowerPC's carry of an
         ;; algebraic shift by an immediate)
         (when (and (eq (car expr) 'logand) (= (length expr) 3))
           (flet ((narrow (s m)
                    (and (consp s) (eq (car s) 'sext) (integerp (second s)) (not (static-p (third s)))
                         (multiple-value-bind (lo hi) (const-range m)
                           (and lo hi (>= lo 0) (< hi (ash 1 (second s))))))))
             (cond ((narrow (second expr) (third expr)) (push `(logand ,(third (second expr)) ,(third expr)) out))
                   ((narrow (third expr) (second expr)) (push `(logand ,(second expr) ,(third (third expr))) out)))))
         ;; whether a value has a 1 bit below bit k, k known when the code runs and any k from 64 up
         ;; meaning every bit (what a shift down by k loses: the PowerPC's carry of an algebraic shift),
         ;; as the value with its bits from k up cleared (BMI2's BZHI reads its index so); the value a
         ;; 64-bit pattern or a signed one of 64 bits or fewer, which is 0 when its low 64 bits are
         (when (and (eq (car expr) 'b2i) (= (length expr) 2) (consp (second expr)) (eq (car (second expr)) '/=)
                    (= (length (second expr)) 3) (eql (third (second expr)) 0))
           (let ((e (second (second expr))))
             (when (and (consp e) (eq (car e) 'if) (= (length e) 4) (consp (second e)) (eq (car (second e)) '>=)
                        (eql (third (second e)) 64))
               (let ((k (second (second e))) (v (third e)) (low (fourth e)))
                 (when (and (not (static-p k)) (let ((u (uwidth k))) (and u (<= u 8)))
                            (equal low `(logand ,v (1- (ash 1 ,k))))
                            (or (let ((u (uwidth v))) (and u (<= u 64)))
                                (and (consp v) (eq (car v) 'sext) (integerp (second v)) (<= (second v) 64))))
                   (let ((v64 (if (let ((u (uwidth v))) (and u (<= u 64))) v `(wrap 64 ,v))))
                     (push `(b2i (/= (if (< (wrap 8 ,k) 64)
                                         (wrap 64 (dpb 0 (byte (- 64 (wrap 8 ,k)) (wrap 8 ,k)) ,v64))
                                         ,v64)
                                     0))
                           out)
                     ;; and, k a register's low 7 bits (BZHI's index is 8: srad's), with the mask a shift
                     ;; makes: bit 6 of k set is every bit, else the bits below k's low 6 (SHLX takes its
                     ;; count modulo 64)
                     (when (and (consp k) (eq (car k) 'bit-field) (eql (third k) 0) (eql (fourth k) 7)
                                (let ((u (uwidth (second k)))) (and u (<= u 64))))
                       (let ((r (second k)))
                         (push (simp `(if (= (bit-at ,r 6) 1)
                                          (b2i (/= ,v64 0))
                                          (b2i (/= (logand ,v64 (wrap 64 (- (wrap 64 (ash 1 (bit-field ,r 0 6))) 1))) 0))))
                               out)))))))))
         ;; a 64-bit shift by a count of 7 bits (the PowerPC's doubleword shifts: 64 to 127 shift
         ;; everything out) is the shift by its low 6 bits where bit 6 is clear, else nothing of the value:
         ;; 0, or the sign in every bit for an algebraic shift down
         (let* ((inner (if (and (eq (car expr) 'wrap) (eql (second expr) 64)) (third expr) expr))
                (count (and (consp inner) (eq (car inner) 'ash) (= (length inner) 3) (third inner)))
                (down (and (consp count) (eq (car count) '-) (= (length count) 2)))
                (c7 (if down (second count) count)))
           (when (and (consp c7) (eq (car c7) 'bit-field) (eql (third c7) 0) (eql (fourth c7) 7)
                      (not (static-p (second c7))))
             (let* ((v (second inner)) (r (second c7)) (c6 `(bit-field ,r 0 6))
                    (signed (and (consp v) (eq (car v) 'sext) (eql (second v) 64)))
                    (unsigned (let ((u (uwidth v))) (and u (<= u 64)))))
               (flet ((shift (c) (let ((e `(ash ,v ,(if down `(- ,c) c)))) (if (eq inner expr) e `(wrap 64 ,e)))))
                 (cond ((and down signed (not (eq inner expr)))
                        (push `(if (= (bit-at ,r 6) 1) (wrap 64 (ash ,v -63)) ,(shift c6)) out))
                       ((and unsigned (or down (not (eq inner expr))))
                        (push `(if (= (bit-at ,r 6) 1) 0 ,(shift c6)) out)))))))
         ;; a halfword byte swap: the word's, shifted down (MOVZX, BSWAP r32, SHR)
         (when (and (eq (car expr) 'bswap) (eql (second expr) 16)
                    (uwidth (third expr)) (<= (uwidth (third expr)) 16))
           (push `(ash (bswap 32 ,(third expr)) -16) out))
         (when (and (eq (car expr) 'bit-at) (static-p (third expr)))
           (push `(b2i (= ,expr 1)) out))
         (when (and (eq (car expr) 'dpb) (consp (third expr)) (eq (car (third expr)) 'byte)
                    (integerp (second (third expr))) (static-p (third (third expr))))
           (let ((sz (second (third expr))) (pos (third (third expr))))
             (when (and (uwidth (fourth expr)) (<= (uwidth (fourth expr)) 64))
               (push (simp `(logior (logand ,(fourth expr) (wrap 64 (lognot (ash ,(1- (ash 1 sz)) ,pos))))
                                    (ash (wrap ,sz ,(second expr)) ,pos)))
                     out)
               ;; a bit set where a test holds, else left as it is: the value or'd with the test (VMX's
               ;; sticky VSCR[SAT])
               (let ((v (second expr)) (x (fourth expr)))
                 (when (and (eql sz 1) (integerp pos) (consp v) (eq (car v) 'if) (= (length v) 4) (eql (third v) 1)
                            (equal (fourth v) `(bit-at ,x ,pos)))
                   (push (simp `(logior ,x ,(if (eql pos 0) `(b2i ,(second v)) `(ash (b2i ,(second v)) ,pos)))) out))))))
         ;; a lane map of saturation flags is nonzero where the clamped lanes differ from the lanes wrapped:
         ;; a lane's value is out of the clamp's range exactly where the two differ, as long as the value
         ;; reaches no other number of the range modulo 2^w (a sum or difference of two lanes does not)
         (when (and (eq (car expr) 'b2i) (consp (second expr)) (eq (car (second expr)) '/=)
                    (eql (third (second expr)) 0))
           (let* ((v (second (second expr)))
                  ;; the flags of the low lanes only (A64's 64-bit arrangements): those lanes of the difference
                  (k (and (consp v) (eq (car v) 'wrap) (integerp (second v)) (second v)))
                  (d (saturation-flags-differ (if k (third v) v)))
                  (differ (and d (if k `(wrap ,k ,d) d))))
             ;; simplified: the lanes wrapped read as the host's (a sum of two lanes sign-extended, wrapped,
             ;; is their sum)
             (when differ (push (simp `(b2i (/= ,differ 0))) out))))
         ;; a vector's high quadword, masked to the low 64 bits as an extract of a quadword by index writes it
         (when (and (eq (car expr) 'ash) (eql (third expr) -64)
                    (let ((u (uwidth (second expr)))) (and u (< 64 u) (<= u 128))))
           (push `(logand ,expr ,(1- (ash 1 64))) out))
         ;; a vector is nonzero where the or of its two quadwords is
         (when (and (eq (car expr) 'b2i) (consp (second expr)) (eq (car (second expr)) '/=)
                    (eql (third (second expr)) 0)
                    (let ((u (uwidth (second (second expr))))) (and u (< 64 u) (<= u 128))))
           (let ((y (second (second expr))))
             (push `(b2i (/= (logior (wrap 64 ,y) (wrap 64 (ash ,y -64))) 0)) out)))
         ;; a choice whose test bounds what a branch reads: that branch with the widths the test
         ;; gives (RANGE-ASSUME)
         (when (and (eq (car expr) 'if) (= (length expr) 4))
           (let ((r (range-assume expr)))
             (unless (equal r expr) (push r out))))
         ;; a binary64 pattern in a register: the float exact cases (fexact.lisp: the sign is bit
         ;; 63, a zero has no other bit set ...), and a choice on a float test as on its bits
         (dolist (r (fexact-alternatives expr)) (push r out))
         (when (fboundp 'fp-scalar-alternatives)
           (dolist (r (fp-scalar-alternatives expr)) (push r out)))
         (dolist (r (scalar-fp-cmp-alternatives expr)) (push r out))
         (dolist (r (saturating-cvt-alternatives expr)) (push r out))
         (dolist (r (narrow-saturating-cvt-alternatives expr)) (push r out))
         (dolist (r (narrow-division-alternatives expr)) (push r out))
         (when (and (eq (car expr) 'if) (= (length expr) 4))
           (let ((spelled (fexact-spell-test (second expr))))
             (when spelled (push `(if ,spelled ,(third expr) ,(fourth expr)) out))))
         (dolist (r (choice-alternatives expr)) (push r out))
         ;; fields of one value moved and summed, a common term out of a choice (the lane covers take
         ;; them lane by lane, X86-LANE-ALTERNATIVES)
         (dolist (r (field-sum-alternatives expr)) (push r out))
         (dolist (r (field-move-alternatives expr)) (push r out))
         (dolist (r (choice-common-alternatives expr)) (push r out))
         (nreverse out)))
      (t nil)))

  (defun funnel-shift-alternatives (expr)
    "a 128-bit value X rotated or shifted by N bits, N known below 64, as one map of 64-bit lanes:
     each lane is X's lane and the 64 bits below it shifted together, those bits a lane of X rotated
     by 64 (a rotate), moved up a lane (a left shift) or down one (a right shift)"
    (flet ((small (n) (multiple-value-bind (lo hi) (const-range n) (and lo (>= lo 0) (<= hi 63))))
           (wide (x) (let ((u (uwidth x))) (and u (<= u 128)))))
      (cond ((and (eq (car expr) 'rotl) (eql (second expr) 128) (small (fourth expr)))
             (let ((x (third expr)) (n (fourth expr)))
               (list `(vmap 64 (lambda (a b) (logior (wrap 64 (ash a ,n)) (ash b (- (- 64 ,n)))))
                            ,x (rotl 128 ,x 64)))))
            ((and (eq (car expr) 'wrap) (eql (second expr) 128) (consp (third expr))
                  (eq (car (third expr)) 'ash) (wide (second (third expr))) (small (third (third expr))))
             (let ((x (second (third expr))) (n (third (third expr))))
               (list `(vmap 64 (lambda (a b) (logior (wrap 64 (ash a ,n)) (ash b (- (- 64 ,n)))))
                            ,x (wrap 128 (ash ,x 64))))))
            ((and (eq (car expr) 'ash) (wide (second expr)) (consp (third expr)) (eq (car (third expr)) '-)
                  (= (length (third expr)) 2) (small (second (third expr))))
             (let ((x (second expr)) (k (second (third expr))))
               (list `(vmap 64 (lambda (a b) (logior (ash a (- ,k)) (wrap 64 (ash b (- 64 ,k)))))
                            ,x (ash ,x -64))))))))

  (defun narrow-division-alternatives (expr)
    "a signed quotient or remainder of W-bit values, W < 64 ((truncate (sext W A) (sext W B)),
     (rem ...), or its low 64 bits), as the same of their 64-bit registers sign-extended: a 64-bit
     signed division never overflows on narrow operands"
    (let ((q (if (and (consp expr) (eq (car expr) 'wrap) (eql (second expr) 64)) (third expr) expr)))
      (when (and (consp q) (member (car q) '(truncate rem)) (= (length q) 3))
        (flet ((narrow-signed (x) (and (consp x) (eq (car x) 'sext) (integerp (second x)) (< (second x) 64))))
          (when (and (narrow-signed (second q)) (narrow-signed (third q)))
            (list `(wrap 64 (,(car q) (sext 64 (wrap 64 ,(second q))) (sext 64 (wrap 64 ,(third q)))))))))))

  ;; ---- tile-driven scalar FP comparison & saturating truncation alternatives ----------------

  (defvar *fp-cmp-tile-cache* nil "(tiles . entries): parsed table-indexed scalar FP compare tiles")

  (defun fp-cmp-tile-info (tl)
    "when TL is an :i64 tile whose body is a table-indexed IEEE comparison mask
       (if (= (bit-at TABLE (+ (* PRED 4) (if (= (funord FMT A B) 1) 0 ...))) 1) MASK 0)
     with an immediate predicate parameter IMM of low K bits and odd MASK, return
     (FMT TABLE K A-PARAM A-WRAP B-PARAM B-WRAP IMM-PARAM BODY); else nil"
    (when (eq (getf tl :rkind) :i64)
      (let ((b (getf tl :body)) (params (getf tl :params)) (okinds (getf tl :okinds)))
        (when (and (consp b) (eq (car b) 'if) (= (length b) 4)
                   (integerp (third b)) (logbitp 0 (third b)) (eql (fourth b) 0)
                   (consp (second b)) (eq (car (second b)) '=) (= (length (second b)) 3)
                   (eql (third (second b)) 1)
                   (consp (second (second b))) (eq (car (second (second b))) 'bit-at)
                   (= (length (second (second b))) 3)
                   (integerp (second (second (second b)))))
          (let* ((table (second (second (second b))))
                 (idx (third (second (second b)))))
            (when (and (consp idx) (eq (car idx) '+) (= (length idx) 3)
                       (consp (second idx)) (eq (car (second idx)) '*) (= (length (second idx)) 3)
                       (eql (third (second idx)) 4))
              (let* ((pred (second (second idx)))
                     (ord (third idx))
                     (imm-info
                       (cond ((and (consp pred) (eq (car pred) 'bit-field) (= (length pred) 4)
                                   (eql (third pred) 0) (integerp (fourth pred)) (member (second pred) params))
                              (cons (second pred) (fourth pred)))
                             ((and (consp pred) (eq (car pred) 'wrap) (= (length pred) 3)
                                   (integerp (second pred)) (member (third pred) params))
                              (cons (third pred) (second pred)))
                             ((and (consp pred) (eq (car pred) 'logand) (= (length pred) 3)
                                   (integerp (third pred)) (member (second pred) params)
                                   (= (logand (third pred) (1+ (third pred))) 0))
                              (cons (second pred) (integer-length (third pred))))
                             ((member pred params)
                              (let ((k (nth (position pred params) okinds)))
                                (when (and (consp k) (eq (car k) :imm) (integerp (second k)))
                                  (cons pred (second k))))))))
                (when (and imm-info
                           (consp ord) (eq (car ord) 'if) (= (length ord) 4) (eql (third ord) 0)
                           (consp (second ord)) (eq (car (second ord)) '=) (eql (third (second ord)) 1)
                           (consp (second (second ord))) (eq (car (second (second ord))) 'funord)
                           (= (length (second (second ord))) 4))
                  (destructuring-bind (fmt a b-arg) (cdr (second (second ord)))
                    (flet ((unwrap (v)
                             (cond ((member v params) (cons v nil))
                                   ((and (consp v) (eq (car v) 'wrap) (integerp (second v)) (member (third v) params))
                                    (cons (third v) (second v)))
                                   (t nil))))
                      (let ((ua (unwrap a)) (ub (unwrap b-arg)))
                        (when (and (member fmt '(:f32 :f64)) ua ub)
                          (list fmt table (cdr imm-info) (car ua) (cdr ua) (car ub) (cdr ub) (car imm-info) b)))))))))))))

  (defun host-fp-cmp-tiles ()
    "the parsed table-indexed scalar FP comparison tiles of *TILE-SOURCE*, memoized per tile list"
    (let ((tiles (funcall *tile-source*)))
      (unless (eq (car *fp-cmp-tile-cache*) tiles)
        (setq *fp-cmp-tile-cache* (cons tiles (loop for tl in tiles for info = (fp-cmp-tile-info tl) when info collect info))))
      (cdr *fp-cmp-tile-cache*)))

  (defun scalar-fp-cmp-alternatives (expr)
    "a guest's float comparison as a 0/1 value ((flt FMT X Y), (fle ...), (feq ...), or (- 1 (feq ...))),
     as the low bit of each matching host table-indexed comparison tile's mask with the predicate whose
     truth nibble matches the guest's"
    (let* ((neq (and (eq (car expr) '-) (= (length expr) 3) (eql (second expr) 1)
                     (consp (third expr)) (eq (car (third expr)) 'feq)))
           (c (if neq (third expr) expr)))
      (when (and (consp c) (member (car c) '(flt fle feq)) (= (length c) 4) (member (second c) '(:f32 :f64)))
        (destructuring-bind (op fmt x y) c
          (let ((nibble (if neq #b1011 (ecase op (flt #b0010) (fle #b0110) (feq #b0100)))))
            (loop for entry in (host-fp-cmp-tiles)
                  when (eq (first entry) fmt)
                    append (destructuring-bind (efmt table bits a aw b bw imm body) entry
                             (declare (ignore efmt))
                             (let ((p (loop for k from 0 below (min (ash 1 bits) 32)
                                            when (= (ldb (byte 4 (* 4 k)) table) nibble) return k)))
                               (when p
                                 (flet ((reg (v w)
                                          (if (and w (consp v) (eq (car v) 'wrap) (eql (second v) w))
                                              (third v)
                                              v)))
                                   (list `(logand ,(sublis (list (cons a (reg x aw)) (cons b (reg y bw)) (cons imm p)) body)
                                                  1))))))))))))

  (defvar *trunc-cvt-tile-cache* nil "(tiles . entries): parsed sentinel-returning truncating FP->int tiles")

  (defun truncating-cvt-tile-info (tl)
    "when TL is a 1-operand :i64 tile converting a FMT float to a 64-bit integer in a mode of its own
     (toward zero: CVTTSD2SI; MXCSR's reset mode, to nearest: CVTSD2SI; an embedded rounding) with a
     NaN/out-of-range sentinel (2^63 for :signed, 2^64-1 for :unsigned), return
     (FMT SIGNEDNESS PARAM ARG-WRAP BODY MODE W); else nil. A lane tile of W bits (a lane kind: CVTTPS2DQ's
     32-bit lanes) the same, its integer, sentinel and range of W bits, W the float's width"
    (when (and (or (eq (getf tl :rkind) :i64) (lane-kind-width (getf tl :rkind))) (= (length (getf tl :params)) 1))
      (let* ((b (getf tl :body)) (param (first (getf tl :params)))
             (w (or (lane-kind-width (getf tl :rkind)) 64)))
        (when (and (consp b) (eq (car b) 'if) (= (length b) 4)
                   (consp (second b)) (eq (car (second b)) 'fnan-p) (= (length (second b)) 3)
                   (member (second (second b)) '(:f32 :f64)))
          (let* ((fmt (second (second b)))
                 (arg (third (second b)))
                 (ind (third b))
                 (arg-wrap (cond ((eq arg param) nil)
                                 ((and (consp arg) (eq (car arg) 'wrap) (integerp (second arg)) (eq (third arg) param))
                                  (second arg))
                                 (t :bad))))
            (unless (eq arg-wrap :bad)
              (labels ((find-cvt (x)
                         (cond ((atom x) nil)
                               ((and (eq (car x) 'fcvt-to-int) (= (length x) 6)) x)
                               (t (some #'find-cvt (cdr x))))))
                (let ((c (find-cvt b)))
                  (when (and c (eq (second c) fmt) (keywordp (third c)) (equal (fourth c) arg)
                             (or (eql w 64) (eql w (float-width fmt))))
                    (let ((signedness
                            (cond ((and (eql (fifth c) (- -1 (ash 1 (1- w)))) (eql (sixth c) (ash 1 (1- w)))
                                        (eql ind (ash 1 (1- w))))
                                   :signed)
                                  ((and (eql (fifth c) -1) (eql (sixth c) (ash 1 w)) (eql ind (1- (ash 1 w))))
                                   :unsigned))))
                      (when signedness
                        (list fmt signedness param arg-wrap b (third c) w))))))))))))

  (defun host-truncating-cvt-tiles ()
    "the parsed truncating float-to-int tiles of *TILE-SOURCE*, memoized per tile list"
    (let ((tiles (funcall *tile-source*)))
      (unless (eq (car *trunc-cvt-tile-cache*) tiles)
        (setq *trunc-cvt-tile-cache* (cons tiles (loop for tl in tiles for info = (truncating-cvt-tile-info tl) when info collect info))))
      (cdr *trunc-cvt-tile-cache*)))

  (defun narrow-saturating-cvt-alternatives (expr)
    "a float converted to an integer saturated to a range [LO, HI] inside the signed 64-bit one, narrower
     than it ((fcvt-to-int FMT RM A LO HI): A64's FCVTZS to a W register, FCVTZU, …), as the conversion
     saturated to the signed 64-bit range clamped to [LO, HI]: saturating to the wider range first changes
     no value the clamp keeps, and a NaN is 0 in both. The wider conversion is the host's truncating
     conversion with its indefinite value repaired (SATURATING-CVT-ALTERNATIVES). Its 64-bit wrap too, as a
     64-bit register binds it (a 32-bit move's operand, X86-BIND-TARGET): the clamp is a 64-bit pattern"
    (let ((expr (if (and (consp expr) (eq (car expr) 'wrap) (eql (second expr) 64)) (third expr) expr)))
     (when (and (consp expr) (eq (car expr) 'fcvt-to-int) (= (length expr) 6) (member (second expr) '(:f64 :f32))
               (keywordp (third expr)))
      (destructuring-bind (fmt rm a lo hi) (cdr expr)
        (let ((min64 (- (ash 1 63))) (max64 (1- (ash 1 63))))
          (when (and (integerp lo) (integerp hi) (<= min64 lo hi max64)
                     (not (and (eql lo min64) (eql hi max64))))
            ;; the register's 64 bits: the wider conversion W, compared as signed; a bound as its pattern
            (let* ((w `(wrap 64 (fcvt-to-int ,fmt ,rm ,a ,min64 ,max64)))
                   (pat (lambda (k) (ldb (byte 64 0) k))))
              (list `(if (< (sext 64 ,w) (sext 64 ,(funcall pat lo))) ,(funcall pat lo)
                         (if (> (sext 64 ,w) (sext 64 ,(funcall pat hi))) ,(funcall pat hi) ,w))))))))))

  (defun saturating-cvt-alternatives (expr)
    "a FMT value converted to an integer in a mode RM, saturated to the signed or unsigned 64-bit range, 0
     for a NaN ((fcvt-to-int FMT RM A LO HI), or its 64-bit wrap), as each host conversion tile of that
     signedness and mode (TRUNCATING-CVT-TILE-INFO) with its indefinite sentinel replaced by 0 on NaN or
     the bound on A's side"
    (let ((c (if (and (consp expr) (eq (car expr) 'wrap) (eql (second expr) 64)) (third expr) expr)))
      (when (and (consp c) (eq (car c) 'fcvt-to-int) (= (length c) 6) (member (second c) '(:f64 :f32))
                 (keywordp (third c)))
        (destructuring-bind (fmt rm a lo hi) (cdr c)
          (let* ((w (if (eq fmt :f64) 64 32))
                 (signedness (cond ((and (eql lo (- (ash 1 63))) (eql hi (1- (ash 1 63)))) :signed)
                                   ((and (eql lo 0) (eql hi (1- (ash 1 64)))) :unsigned)))
                 (bits (simp `(wrap ,w ,a)))
                 (nan `(> (logand ,bits ,(1- (ash 1 (1- w))))
                          ,(if (= w 64) #x7FF0000000000000 #x7F800000))))
            (when signedness
              (loop for entry in (host-truncating-cvt-tiles)
                    when (and (eq (first entry) fmt) (eq (second entry) signedness) (eq (sixth entry) rm)
                              (eql (seventh entry) 64))
                      collect (destructuring-bind (efmt esign param aw body emode ew) entry
                                (declare (ignore efmt esign emode ew))
                                (let* ((reg (simp (if (and aw (consp a) (eq (car a) 'wrap) (eql (second a) aw))
                                                      (third a) a)))
                                       (v (sublis (list (cons param reg)) body)))
                                  (if (eq signedness :signed)
                                      `(if (= ,v ,(ash 1 63))
                                           (if ,nan 0 (if (> ,bits ,(1- (ash 1 (1- w)))) ,(ash 1 63) ,(1- (ash 1 63))))
                                           ,v)
                                      `(if (= ,v ,(1- (ash 1 64)))
                                           (if (> ,bits ,(if (= w 64) #x7FF0000000000000 #x7F800000)) 0 ,(1- (ash 1 64)))
                                           ,v)))))))))))

  (defun lane-saturating-cvt-alternatives (expr w)
    "a W-bit lane of a binary32 or binary64 value (W its width) converted to an integer in a mode RM saturated
     to the signed or the unsigned W-bit range, 0 for a NaN ((fcvt-to-int FMT RM A LO HI), or its W-bit
     wrap), as each host lane conversion of that width, signedness and mode (TRUNCATING-CVT-TILE-INFO: x86's
     CVTTPS2DQ, VCVTTPD2UQQ ...) with its indefinite value replaced, as SATURATING-CVT-ALTERNATIVES does a
     register's: 0 for a NaN, else the bound on A's side. A's sign and its NaN test are signed lane
     compares (a magnitude is below 2^(W-1))"
    (let ((c (if (and (consp expr) (eq (car expr) 'wrap) (eql (second expr) w)) (third expr) expr)))
      (when (and (consp c) (eq (car c) 'fcvt-to-int) (= (length c) 6) (member (second c) '(:f64 :f32))
                 (eql (float-width (second c)) w) (keywordp (third c)))
        (destructuring-bind (fmt rm a lo hi) (cdr c)
          (let* ((signedness (cond ((and (eql lo (- (ash 1 (1- w)))) (eql hi (1- (ash 1 (1- w))))) :signed)
                                   ((and (eql lo 0) (eql hi (1- (ash 1 w)))) :unsigned)))
                 (inf (if (= w 64) #x7FF0000000000000 #x7F800000))
                 (nan `(> (sext ,w (logand ,a ,(1- (ash 1 (1- w))))) (sext ,w ,inf)))
                 (neg `(< (sext ,w ,a) 0)))
            (when signedness
              (loop for entry in (host-truncating-cvt-tiles)
                    when (and (eq (first entry) fmt) (eq (second entry) signedness) (eq (sixth entry) rm)
                              (eql (seventh entry) w) (null (fourth entry)))
                      collect (destructuring-bind (efmt esign param aw body emode ew) entry
                                (declare (ignore efmt esign aw emode ew))
                                (let ((v (sublis (list (cons param a)) body)))
                                  (if (eq signedness :signed)
                                      `(if (= ,v ,(ash 1 (1- w)))
                                           (if ,nan 0 (if ,neg ,(ash 1 (1- w)) ,(1- (ash 1 (1- w)))))
                                           ,v)
                                      `(if (= ,v ,(1- (ash 1 w)))
                                           (if ,neg 0 (if ,nan 0 ,(1- (ash 1 w))))
                                           ,v)))))))))))

  (defun choice-alternatives (expr)
    "a choice on (and p q), (or p q) or (not p), as IF-FORMS writes them,
     as choices on P and Q"
    (when (and (consp expr) (eq (car expr) 'if) (= (length expr) 4) (consp (second expr)))
      (let ((c (second expr)) (a (third expr)) (b (fourth expr)))
        (cond ((and (eq (car c) 'if) (= (length c) 4) (null (fourth c)))    ; (and p q)
               (list `(if ,(second c) (if ,(third c) ,a ,b) ,b)))
              ((and (eq (car c) 'if) (= (length c) 4) (eq (third c) t))     ; (or p q)
               (list `(if ,(second c) ,a (if ,(fourth c) ,a ,b))))
              ((and (eq (car c) 'if) (= (length c) 4) (equal (second c) (third c))) ; (or p q) as (if p p q)
               (list `(if ,(second c) ,a (if ,(fourth c) ,a ,b))))
              ;; and the same as a float test's spelling writes them (FEXACT-SPELL-TEST: a denormal, a signaling
              ;; NaN, an operation's invalid flag, a conversion's of one test)
              ((and (member (car c) '(and or)) (null (cddr c)) (cdr c))
               (list `(if ,(second c) ,a ,b)))
              ((and (eq (car c) 'and) (cddr c))
               (list `(if ,(second c) (if ,(if (cdddr c) (cons 'and (cddr c)) (third c)) ,a ,b) ,b)))
              ((and (eq (car c) 'or) (cddr c))
               (list `(if ,(second c) ,a (if ,(if (cdddr c) (cons 'or (cddr c)) (third c)) ,a ,b))))
              ((eq (car c) 'not) (list `(if ,(second c) ,b ,a)))))))

  (defun float-body (expr)
    "EXPR, core's FSAT of a single or FMIN or FMAX of singles, as the
     comparisons that define it (src/core/shade.lisp), else nil: FSAT 1.0
     above 1.0, the value above +0, else +0 (a NaN, -0); IEEE 754-2019's
     minimum and maximum a NaN if either is (the default NaN), else the
     comparisons, -0 below +0. The cover's alternatives and the prover
     (prove.lisp) read the same body"
    (cond ((and (consp expr) (eq (car expr) 'fsat) (= (length expr) 2))
           (let ((x (second expr)))
             `(if (= (flt :f32 #x3F800000 ,x) 1) #x3F800000 (if (= (flt :f32 0 ,x) 1) ,x 0))))
          ((and (consp expr) (member (car expr) '(fmin fmax)) (eq (second expr) :f32) (= (length expr) 4))
           (destructuring-bind (a b) (cddr expr)
             (let ((lo (if (eq (car expr) 'fmin) a b)) (hi (if (eq (car expr) 'fmin) b a)))
               `(if (fnan-p :f32 ,a) #x7FC00000
                    (if (fnan-p :f32 ,b) #x7FC00000
                        (if (= (flt :f32 ,a ,b) 1) ,lo
                            (if (= (flt :f32 ,b ,a) 1) ,hi
                                (if (= (bit-at ,a 31) 1) ,lo ,hi))))))))
          (t nil)))

  ;; The core's float identities, as a host's alternatives (spv.lisp's scalar host reads them): each an
  ;; IEEE identity of the primitives on a single, true on any host (docs/float.md)
  (defun float-alternatives (expr)
    "other spellings of EXPR, a float form of the core: a float constant
     (FCONST) as its bits; a single's FDAZ or FFTZ wrapped to 32 bits or
     more, the flush; FSAT as its body
     (src/core/shade.lisp); FDAZ and FFTZ of a single as a choice on its
     magnitude, a subnormal (below 2^-126, a NaN not) times 0, the zero of
     its sign, or the same on its bits; FSAT on the bits; a choice on a
     single's class (FNAN-P, FINF-P) as a test of its bits; FMIN and FMAX
     of singles as comparisons and a NaN test; a sum of singles in a
     directed rounding as TwoSum's step (FDIR-SUM32); a choice on (and p
     q), (or p q) or (not p) as choices on P and Q"
    (let ((out nil))
      (when (consp expr)
        ;; a float constant (MUFU.RCP's 1.0): its bits, as a tile's body has them (FLOAT-LITERALS)
        (when (eq (car expr) 'fconst)
          (push (float-literals expr) out))
        (let ((body (float-body expr)))
          (when body (push body out)))
        ;; flushing an integral float (0, >= 1.0, infinity, NaN) leaves it unchanged, and flushing
        ;; an already flushed value is idempotent
        (when (and (member (car expr) '(fdaz fftz)) (member (second expr) '(:f16 :f32 :f64)) (= (length expr) 3)
                   (consp (third expr))
                   (or (and (eq (car (third expr)) 'fround-int) (eq (second (third expr)) (second expr)))
                       (and (member (car (third expr)) '(fdaz fftz)) (eq (second (third expr)) (second expr)))))
          (push (third expr) out))
        ;; an unordered comparison is either operand being NaN; a flushed value's NaN/Inf class
        ;; is the operand's (subnormals flush to zero)
        (when (and (eq (car expr) 'funord) (eq (second expr) :f32) (= (length expr) 4))
          (push `(logior (b2i (fnan-p :f32 ,(third expr))) (b2i (fnan-p :f32 ,(fourth expr)))) out))
        (when (and (member (car expr) '(fnan-p finf-p)) (= (length expr) 3)
                   (consp (third expr)) (member (car (third expr)) '(fdaz fftz))
                   (eq (second (third expr)) (second expr)))
          (push `(,(car expr) ,(second expr) ,(third (third expr))) out))
        ;; flushing a sign-bit modifier on a single commutes with the flush and adds the host's
        ;; output flush (for OpFNegate / FAbs under :flush), both standalone and in a float op's
        ;; flushed operand (whose tile strips the outer FDAZ)
        (labels ((flush-daz-mod (arg)
                   (when (and (consp arg) (eq (car arg) 'fdaz) (eq (second arg) :f32)
                              (= (length arg) 3) (consp (third arg)))
                     (let* ((inner (third arg))
                            (as-daz (lambda (v)
                                      (if (and (consp v) (eq (car v) 'fdaz) (eq (second v) :f32))
                                          v `(fdaz :f32 ,v)))))
                       (cond ((and (eq (car inner) 'wrap) (= (length inner) 3) (eql (second inner) 31))
                              `(fftz :f32 (wrap 31 ,(funcall as-daz (third inner)))))
                             ((and (member (car inner) '(logxor logior)) (= (length inner) 3)
                                   (or (eql (third inner) #x80000000) (eql (second inner) #x80000000)))
                              (let ((x (if (eql (third inner) #x80000000) (second inner) (third inner))))
                                `(fftz :f32 (logxor ,(funcall as-daz (if (eq (car inner) 'logior) `(wrap 31 ,x) x))
                                                    #x80000000))))))))
                 (rewrite-flush-args (form)
                   (let* ((head (and (consp form) (car form)))
                          (n (and (consp form) (cond ((member head '(flt fle feq funord fmin fmax)) 2)
                                                     ((member head '(fadd fsub fmul fdiv ffma fsqrt fround-int fcvt-to-int)) 3)
                                                     (t nil)))))
                     (if (and n (eq (second form) :f32))
                         (let* ((changed nil)
                                (tail (mapcar (lambda (a)
                                                (let ((r (flush-daz-mod a)))
                                                  (if r (progn (setq changed t) `(fdaz :f32 ,r)) a)))
                                              (nthcdr n form))))
                           (when changed (append (subseq form 0 n) tail)))
                         nil))))
          (let ((r (flush-daz-mod expr)))
            (when r
              (push `(fdaz :f32 ,r) out)
              (push r out)))
          (cond ((and (eq (car expr) 'fftz) (eq (second expr) :f32) (= (length expr) 3)
                      (consp (third expr)))
                 (let ((rw (rewrite-flush-args (third expr))))
                   (when rw (push `(fftz :f32 ,rw) out))))
                ((and (eq (car expr) 'fcvt-to-int) (eq (second expr) :f32) (= (length expr) 6))
                 (let ((rw (rewrite-flush-args expr)))
                   (when rw (push rw out))))
                ((and (eq (car expr) 'wrap) (= (length expr) 3) (eql (second expr) 32)
                      (consp (third expr)) (eq (car (third expr)) 'fcvt-to-int))
                 (let ((rw (rewrite-flush-args (third expr))))
                   (when rw (push `(wrap 32 ,rw) out))))
                ((member (car expr) '(flt fle feq funord))
                 (let ((rw (rewrite-flush-args expr)))
                   (when rw (push rw out))))
                ((and (eq (car expr) 'logior) (consp (second expr)) (eq (car (second expr)) 'funord))
                 (let ((a (rewrite-flush-args (second expr)))
                       (b (and (consp (third expr)) (rewrite-flush-args (third expr)))))
                   (when (or a b)
                     (push `(logior ,(or a (second expr)) ,(or b (third expr))) out))))
                ((and (eq (car expr) '-) (= (length expr) 3) (eql (second expr) 1) (consp (third expr)))
                 (let* ((sub (third expr))
                        (rw (cond ((member (car sub) '(feq flt fle funord)) (rewrite-flush-args sub))
                                  ((and (eq (car sub) 'logior) (consp (second sub)) (eq (car (second sub)) 'funord))
                                   (let ((a (rewrite-flush-args (second sub)))
                                         (b (and (consp (third sub)) (rewrite-flush-args (third sub)))))
                                     (when (or a b) `(logior ,(or a (second sub)) ,(or b (third sub))))))
                                  (t nil))))
                   (when rw (push `(- 1 ,rw) out))))))
        ;; a single's flush wrapped to 32 bits or more: the flush, which is its operand (of 32 bits)
        ;; or that operand's sign alone
        (when (and (eq (car expr) 'wrap) (integerp (second expr)) (>= (second expr) 32)
                   (consp (third expr)) (member (car (third expr)) '(fdaz fftz)) (eq (second (third expr)) :f32)
                   (let ((w (uwidth (third (third expr))))) (and w (<= w 32))))
          (push (third expr) out))
        (when (and (member (car expr) '(fdaz fftz)) (eq (second expr) :f32)
                   (not (and (consp (third expr)) (member (car (third expr)) '(fround-int if)))))
          (let ((x (third expr)))
            (push `(if (= (flt :f32 (wrap 31 ,x) #x00800000) 1) (fmul :f32 :rne ,x 0) ,x) out)
            ;; the same on the bits: a magnitude below the smallest normal's is the sign alone
            (push `(if (< (logand ,x #x7FFFFFFF) #x00800000) (logand ,x #x80000000) ,x) out)
            ;; scalar-float Select form (no uint->float bitcast needed; preserves sNaN payloads and -0)
            (push `(if (= (b2i (< (logand ,x #x7FFFFFFF) #x00800000)) 1)
                       (if (= (b2i (>= ,x #x80000000)) 1) #x80000000 0)
                       ,x)
                  out)))
        ;; FSAT on the bits: a negative value (-0 too) or a NaN is +0, 1.0 or more (+inf) is 1.0
        (when (and (eq (car expr) 'fsat) (= (length expr) 2))
          (let ((x (second expr)))
            (push `(if (>= ,x #x80000000) 0 (if (> ,x #x7F800000) 0 (if (>= ,x #x3F800000) #x3F800000 ,x))) out)))
        ;; a choice on a single's class, on its bits: a NaN's magnitude is above the infinity's
        (when (and (eq (car expr) 'if) (= (length expr) 4) (consp (second expr))
                   (member (car (second expr)) '(fnan-p finf-p)) (eq (second (second expr)) :f32))
          (let ((x (third (second expr))))
            (push `(if ,(if (eq (car (second expr)) 'fnan-p)
                            `(> (logand ,x #x7FFFFFFF) #x7F800000)
                            `(= (logand ,x #x7FFFFFFF) #x7F800000))
                       ,(third expr) ,(fourth expr))
                  out)))
        (when (and (eq (car expr) 'fadd) (eq (second expr) :f32) (member (third expr) '(:rtz :rup :rdn))
                   (= (length expr) 5))
          (push (fdir-sum32 (fourth expr) (fifth expr) (third expr)) out))
        ;; (if (fnan-p fmt x) 0 [wrap w] (fcvt-to-int fmt rm x lo hi)): fcvt-to-int already yields 0 for NaN
        (when (and (eq (car expr) 'if) (= (length expr) 4)
                   (consp (second expr)) (eq (car (second expr)) 'fnan-p)
                   (member (second (second expr)) '(:f32 :f64)) (= (length (second expr)) 3)
                   (eql (third expr) 0))
          (let* ((br (fourth expr))
                 (c (if (and (consp br) (eq (car br) 'wrap) (= (length br) 3)) (third br) br)))
            (when (and (consp c) (eq (car c) 'fcvt-to-int) (= (length c) 6)
                       (eq (second c) (second (second expr))) (equal (fourth c) (third (second expr))))
              (push br out))))
        ;; an integral float is never subnormal: FFTZ around FROUND-INT matches :spv-float-flush rounding tiles
        (when (and (eq (car expr) 'fround-int) (eq (second expr) :f32) (= (length expr) 4))
          (push `(fftz :f32 ,expr) out))
        ;; fcvt-to-int in :rne/:rdn/:rup -> :rtz of fround-int; and :f32 :rtz guarded conversion tiles
        (let* ((w (and (eq (car expr) 'wrap) (= (length expr) 3) (integerp (second expr)) (second expr)))
               (c (if w (third expr) expr)))
          (when (and (consp c) (eq (car c) 'fcvt-to-int) (= (length c) 6) (member (second c) '(:f32 :f64)))
            (destructuring-bind (fmt rm a lo hi) (cdr c)
              (when (member rm '(:rne :rdn :rup))
                (let ((r `(fcvt-to-int ,fmt :rtz (fround-int ,fmt ,rm ,a) ,lo ,hi)))
                  (push (if w `(wrap ,w ,r) r) out)))
              (when (and (eq fmt :f32) (eq rm :rtz) (integerp lo) (integerp hi))
                (when (or (and (consp a) (member (car a) '(fround-int fftz)) (eq (second a) :f32))
                          (and (consp a) (eq (car a) 'if) (= (length a) 4)))
                  (let ((r `(fcvt-to-int :f32 :rtz (fdaz :f32 ,a) ,lo ,hi)))
                    (push (if w `(wrap ,w ,r) r) out)))
                ;; inside (fcvt-to-int :f32 :rtz (fdaz :f32 (if cond tbr ebr)) lo hi), inner FDAZ/FFTZ
                ;; on tbr/ebr is redundant and blocks standalone OpSelect on :spv-float-flush
                (when (and (consp a) (eq (car a) 'fdaz) (eq (second a) :f32) (= (length a) 3)
                           (consp (third a)) (eq (car (third a)) 'if) (= (length (third a)) 4))
                  (flet ((strip1 (v)
                           (if (and (consp v) (member (car v) '(fdaz fftz)) (eq (second v) :f32) (= (length v) 3))
                               (third v)
                               v)))
                    (let* ((sel (third a))
                           (tbr (strip1 (third sel)))
                           (ebr (strip1 (fourth sel))))
                      (unless (and (eq tbr (third sel)) (eq ebr (fourth sel)))
                        (let ((r `(fcvt-to-int :f32 :rtz (fdaz :f32 (if ,(second sel) ,tbr ,ebr)) ,lo ,hi)))
                          (push (if w `(wrap ,w ,r) r) out))))))
                (cond ((and (eql w 32) (eql lo -2147483648) (eql hi 2147483647)
                            (not (and (consp a) (eq (car a) 'if)))
                            (not (guard-true-p `(and (= (fle :f32 #xCF000000 ,a) 1) (= (flt :f32 ,a #x4F000000) 1)))))
                       (let* ((lok `(fle :f32 #xCF000000 ,a))
                              (hok `(flt :f32 ,a #x4F000000))
                              (safe `(if (= (logand ,lok ,hok) 1) ,a 0)))
                         (push `(if (= ,lok 1)
                                    (if (= ,hok 1)
                                        (wrap 32 (fcvt-to-int :f32 :rtz ,safe -2147483648 2147483647))
                                        #x7FFFFFFF)
                                    (if (= (flt :f32 ,a #xCF000000) 1) #x80000000 0))
                               out)))
                      ((and (eql w 32) (eql lo -32768) (eql hi 32767)
                            (not (and (consp a) (eq (car a) 'if))))
                       (let* ((lok `(flt :f32 #xC7000100 ,a))
                              (hok `(flt :f32 ,a #x47000000))
                              (safe `(if (= (logand ,lok ,hok) 1) ,a 0)))
                         (push `(if (= ,lok 1)
                                    (if (= ,hok 1)
                                        (wrap 32 (fcvt-to-int :f32 :rtz ,safe -2147483648 2147483647))
                                        32767)
                                    (if (= (fle :f32 ,a #xC7000100) 1) #xFFFF8000 0))
                               out)))
                      ((and (null w) (eql lo 0) (eql hi 4294967295)
                            (not (and (consp a) (eq (car a) 'if)))
                            (not (guard-true-p `(and (= (fle :f32 0 ,a) 1) (= (flt :f32 ,a #x4F800000) 1)))))
                       (let* ((lok `(fle :f32 0 ,a))
                              (hok `(flt :f32 ,a #x4F800000))
                              (safe `(if (= (logand ,lok ,hok) 1) ,a 0)))
                         (push `(if (= ,lok 1)
                                    (if (= ,hok 1)
                                        (fcvt-to-int :f32 :rtz ,safe 0 4294967295)
                                        #xFFFFFFFF)
                                    0)
                               out)))
                      ((and (null w) (eql lo 0) (eql hi 65535)
                            (not (and (consp a) (eq (car a) 'if))))
                       (let* ((lok `(fle :f32 0 ,a))
                              (hok `(flt :f32 ,a #x47800000))
                              (safe `(if (= (logand ,lok ,hok) 1) ,a 0)))
                         (push `(if (= ,lok 1)
                                    (if (= ,hok 1)
                                        (fcvt-to-int :f32 :rtz ,safe 0 4294967295)
                                        65535)
                                    0)
                               out))))))))
        ;; ordered comparisons of integral, flushed, or non-subnormal constant singles: FDAZ-invariant
        (when (and (member (car expr) '(flt fle feq)) (eq (second expr) :f32) (= (length expr) 4))
          (flet ((fdaz-inv-p (v)
                   (or (and (consp v) (member (car v) '(fdaz fftz fround-int)) (eq (second v) :f32))
                       (and (integerp v) (<= 0 v #xFFFFFFFF)
                            (or (= (ldb (byte 31 0) v) 0) (>= (ldb (byte 8 23) v) 1)))))
                 (as-fdaz (v) (if (and (consp v) (eq (car v) 'fdaz) (eq (second v) :f32)) v `(fdaz :f32 ,v))))
            (let ((a (third expr)) (b (fourth expr)))
              (when (and (or (not (and (consp a) (eq (car a) 'fdaz) (eq (second a) :f32)))
                             (not (and (consp b) (eq (car b) 'fdaz) (eq (second b) :f32))))
                         (fdaz-inv-p a) (fdaz-inv-p b))
                (push `(,(car expr) :f32 ,(as-fdaz a) ,(as-fdaz b)) out)))))
        (dolist (r (choice-alternatives expr)) (push r out)))
      (nreverse out)))

  (defun if-forms (x)
    "X with Common Lisp's choices (COND, CASE, AND, OR, WHEN, UNLESS) written as IF, so that STATIC-SPLIT
     and the cover see each test (a CASE key compared with = for each key, as often as it has keys; AND
     and OR as symexec writes them: (if p q nil), (if p t q))"
    (labels ((case-test (k keys)
               (let ((keys (if (listp keys) keys (list keys))))
                 (if (cdr keys) `(or ,@(mapcar (lambda (c) `(= ,k ,c)) keys)) `(= ,k ,(car keys)))))
             (body (forms) (if (cdr forms) `(progn ,@forms) (car forms))))
      (cond ((atom x) x)
            ((eq (car x) 'quote) x)
            ((eq (car x) 'cond)
             (if (null (cdr x))
                 nil
                 (destructuring-bind (test &rest forms) (second x)
                   (if-forms (if (eq test t)
                                 (body forms)
                                 `(if ,test ,(if forms (body forms) test) (cond ,@(cddr x))))))))
            ((member (car x) '(case ecase))
             (let ((k (second x)))
               (labels ((clauses (cs)
                          (cond ((null cs) nil)
                                ((member (caar cs) '(t otherwise)) (body (cdar cs)))
                                (t `(if ,(case-test k (caar cs)) ,(body (cdar cs)) ,(clauses (cdr cs)))))))
                 (if-forms (clauses (cddr x))))))
            ((eq (car x) 'and)
             (cond ((null (cdr x)) t) ((null (cddr x)) (if-forms (second x)))
                   (t `(if ,(if-forms (second x)) ,(if-forms `(and ,@(cddr x))) nil))))
            ((eq (car x) 'or)
             (cond ((null (cdr x)) nil) ((null (cddr x)) (if-forms (second x)))
                   (t `(if ,(if-forms (second x)) t ,(if-forms `(or ,@(cddr x)))))))
            ((eq (car x) 'when) `(if ,(if-forms (second x)) ,(if-forms (body (cddr x))) nil))
            ((eq (car x) 'unless) `(if ,(if-forms (second x)) nil ,(if-forms (body (cddr x)))))
            (t (cons (car x) (mapcar #'if-forms (cdr x)))))))

  (defvar *static-split-depth* 8
    "how many static tests STATIC-SPLIT lifts on one path (a lane pair that translates one word binds more:
     a test's operation and comparison are chosen by its fields)")

  ;; ---- the assignments that can occur ----------------------------------------
  ;; The static things are not free of each other: a decode gives its static
  ;; leaves (an operand's type) from its fields. A pair that knows the relation
  ;; gives it as rows, the assignments of its static atoms that can occur
  ;; (*STATIC-ROWS*). STATIC-SPLIT then follows the rows a path reaches and
  ;; drops a branch that no row reaches: "an integer comparison of a float
  ;; operation" is no outcome. Without rows each atom is free (as before).

  (defvar *static-atoms* nil
    "the static things (field names, static leaves) that each of *STATIC-ROWS* gives a value of, in order")

  (defvar *static-rows* nil
    "nil (every assignment of the static atoms can occur), or a vector of the assignments of *STATIC-ATOMS*
     that can occur, each a list of values in *STATIC-ATOMS*' order")

  (defvar *static-live* nil
    "the indexes into *STATIC-ROWS* that the path STATIC-SPLIT is on reaches")

  (defvar *static-row-memo* nil
    "an EQUAL hash table: a test -> its value on each row (STATIC-ROW-VALUES)")

  (defun static-mentions-p (form x)
    "does FORM hold X (a symbol, or a form compared with EQUAL) out of a quote?"
    (cond ((equal form x) t)
          ((atom form) nil)
          ((eq (car form) 'quote) nil)
          (t (some (lambda (y) (static-mentions-p y x)) form))))

  (defun static-test-atoms (x)
    "the static atoms (field names, static leaves) that the static tests of X (an IF's test, a comparison)
     read"
    (let ((out nil))
      (labels ((atoms (test)
                 (dolist (f *field-widths*) (when (static-mentions-p test (car f)) (pushnew (car f) out)))
                 (dolist (l *static-leaves*) (when (static-mentions-p test l) (pushnew l out :test #'equal))))
               (walk (y)
                 (cond ((atom y) nil)
                       ((eq (car y) 'quote) nil)
                       (t (when (and (eq (car y) 'if) (cdr y) (static-p (second y))) (atoms (second y)))
                          (when (and (member (car y) '(< <= > >= = /=)) (static-p y)) (atoms y))
                          (mapc #'walk (cdr y))))))
        (walk x))
      (nreverse out)))

  (defun static-row-values (test)
    "TEST's value on each of *STATIC-ROWS* (a vector of t and nil), or nil when TEST reads a static thing
     the rows do not give"
    (multiple-value-bind (v found) (gethash test *static-row-memo*)
      (if found
          v
          (setf (gethash test *static-row-memo*)
                (let* ((named (remove-if-not (lambda (a) (static-mentions-p test a)) *static-atoms*))
                       (vars (loop for k from 0 below (length named) collect (intern (format nil "STATIC-ROW-~D" k) :isel)))
                       (form (sublis (mapcar #'cons named vars) test :test #'equal))
                       (pos (mapcar (lambda (a) (position a *static-atoms* :test #'equal)) named)))
                  (when (and (not (mentions-p form (mapcar #'car *field-widths*)))
                             (notany (lambda (l) (static-mentions-p form l)) *static-leaves*))
                    (let ((memo (make-hash-table :test 'equal))
                          (out (make-array (length *static-rows*))))
                      (dotimes (r (length *static-rows*) out)
                        (let ((key (mapcar (lambda (p) (nth p (aref *static-rows* r))) pos)))
                          (setf (aref out r)
                                (multiple-value-bind (b hit) (gethash key memo)
                                  (if hit
                                      b
                                      (setf (gethash key memo)
                                            (and (eval `(let ,(mapcar #'list vars key)
                                                          (declare (ignorable ,@vars))
                                                          ,form))
                                                 t)))))))))))))))

  (defmacro with-static-rows ((atoms rows) &body body)
    "BODY with ROWS (a list of the assignments of ATOMS that can occur, or nil: any) as STATIC-SPLIT's"
    (let ((r (gensym)))
      `(let* ((,r ,rows)
              (*static-atoms* (and ,r ,atoms))
              (*static-rows* (and ,r (coerce ,r 'vector)))
              (*static-live* (and ,r (loop for k from 0 below (length ,r) collect k)))
              (*static-row-memo* (and ,r (make-hash-table :test 'equal))))
         ,@body)))

  (defun static-split (x &optional (depth 0))
    "X as a tree of (if static-test a b) whose leaves test no static thing; with *STATIC-ROWS*, a branch
     no row on the path reaches is dropped (its test is then no choice)"
    (effort-check)                      ; a step an effort budget counts (core's EFFORT-CHECK)
    (let* ((x (static-fold x)) (test (and (< depth *static-split-depth*) (static-test-of x)))
           (vals (and test *static-rows* (static-row-values test))))
      (cond ((null test) x)
            ((null vals)
             (list 'if test
                   (static-split (static-assume x test t) (1+ depth))
                   (static-split (static-assume x test nil) (1+ depth))))
            (t
             (let ((yes (remove-if-not (lambda (r) (aref vals r)) *static-live*))
                   (no (remove-if (lambda (r) (aref vals r)) *static-live*)))
               (cond ((null yes) (let ((*static-live* no)) (static-split (static-assume x test nil) depth)))
                     ((null no) (let ((*static-live* yes)) (static-split (static-assume x test t) depth)))
                     (t (list 'if test
                              (let ((*static-live* yes)) (static-split (static-assume x test t) (1+ depth)))
                              (let ((*static-live* no)) (static-split (static-assume x test nil) (1+ depth)))))))))))

;;; ---- lanes chosen by small fields ----------------------------------------------------
;;; A lane's index that reads small fields of the instruction (A64's H:L:M of a multiply by an element,
;;; Q:S:size of LD1 and ST1 of a single structure, Q of ZIP2's half) is known when the instruction is
;;; translated, but a host's form takes a lane by an immediate, or by a mask it reads. STATIC-SPLIT-LANES
;;; writes the expression once for each value of those fields, that value in it, under the tests that
;;; choose it: each choice's lanes are constants, which the cover takes as it takes any other. A field a
;;; guard of the case gives a value is written so and not chosen by (the variant runs only there). The
;;; cover tries it only where it found no plan for the expression as it is (COVER-STRATEGY), so that no
;;; plan found before changes. An expression of float operations is not chosen so: its lanes are the float
;;; model's cover (a float multiply by an element, covered by scalar forms for each of its eight choices,
;;; fills ctil's cons container).

(eval-when (:compile-toplevel :load-toplevel :execute)

  (defparameter *lane-split-bits* 6
    "the most bits of fields STATIC-SPLIT-LANES chooses by in one expression: 64 choices")

  (defun lane-index-fields (x)
    "the fields (*FIELD-WIDTHS*, each of at most 4 bits) that a lane's index in X reads, (lane-le w v i) or
     (set-lane-le w v i y) with I no constant, in the order met; a DAG walked once"
    (let ((out nil) (seen (make-hash-table :test 'eq)))
      (labels ((walk (y)
                 (when (and (consp y) (not (eq (car y) 'quote)) (not (gethash y seen)))
                   (setf (gethash y seen) t)
                   (when (and (member (car y) '(lane-le set-lane-le)) (cdddr y) (not (integerp (fourth y))))
                     (dolist (f *field-widths*)
                       (when (and (integerp (cdr f)) (<= (cdr f) 4) (static-mentions-p (fourth y) (car f)))
                         (pushnew f out :test #'equal))))
                   (when (listp (cdr y)) (mapc #'walk (cdr y))))))
        ;; a lane's index bound by a LET (ZIP2's k) read through it
        (walk (let-inline x)))
      (nreverse out)))

  (defun field-value-in (x f k)
    "X with the field F's value K written in, the index of each register (:rf F i) that reads F then in its
     simplest form (SIMP), as symexec reads one (SX-INDEX): A64's M:Rm with M 0 is the register Rm"
    (labels ((walk (y)
               (cond ((eq y f) k)
                     ((atom y) y)
                     ((eq (car y) 'quote) y)
                     ((and (eq (car y) :rf) (consp (cdr y)) (consp (cddr y)))
                      (let ((i (walk (third y))))
                        (if (eq i (third y)) y (list* :rf (second y) (if (consp i) (simp i) i) (cdddr y)))))
                     (t (let ((a (walk (car y))) (d (walk (cdr y))))
                          (if (and (eq a (car y)) (eq d (cdr y))) y (cons a d)))))))
      (walk x)))

  (defun float-forms-p (x)
    "does X hold a float operation, a form whose first argument is a float format (core's *FLOAT-FORMATS*:
     (fmul :f32 :rne a b))? A DAG walked once"
    (let ((seen (make-hash-table :test 'eq)))
      (labels ((walk (y)
                 (and (consp y) (not (eq (car y) 'quote)) (not (gethash y seen))
                      (progn (setf (gethash y seen) t)
                             (or (and (consp (cdr y)) (keywordp (second y)) (assoc (second y) core::*float-formats*) t)
                                 (and (listp (cdr y)) (some #'walk (cdr y))))))))
        (walk x))))

  (defun static-split-lanes (x &optional guards)
    "X as a tree of (if (= f k) ...) over the values of the fields its lanes' indexes read (LANE-INDEX-FIELDS),
     each choice with them written in; nil when they read none, or more than *LANE-SPLIT-BITS* bits of them, or
     when X holds a float operation (FLOAT-FORMS-P). A field that one of GUARDS, (= f k) or (eql f 'k), gives
     a value is written so, not chosen by"
    (let* ((fixed (loop for g in guards
                        when (and (consp g) (member (car g) '(= eql)) (= (length g) 3) (symbolp (second g))
                                  (assoc (second g) *field-widths*)
                                  (let ((k (third g))) (or (integerp k) (and (consp k) (eq (car k) 'quote)
                                                                             (integerp (second k))))))
                          collect (cons (second g) (let ((k (third g))) (if (consp k) (second k) k)))))
           (lanes (lane-index-fields x))
           (fixed (remove-if-not (lambda (f) (assoc (car f) lanes)) fixed))
           (fields (remove-if (lambda (f) (assoc (car f) fixed)) lanes)))
      (when (and lanes (<= (reduce #'+ fields :key #'cdr) *lane-split-bits*) (not (float-forms-p x)))
        (labels ((split (y fs)
                   (if (null fs)
                       (simp y)
                       (let ((f (car (first fs))) (top (1- (ash 1 (cdr (first fs))))))
                         (labels ((chain (k)
                                    (if (= k top)
                                        (split (field-value-in y f k) (rest fs))
                                        `(if (= ,f ,k) ,(split (field-value-in y f k) (rest fs)) ,(chain (1+ k))))))
                           (chain 0))))))
          (split (reduce (lambda (y fk) (field-value-in y (car fk) (cdr fk))) fixed :initial-value x) fields))))))

;;; ---- the rewrites --------------------------------------------------------------

;; the carry out of a w-bit addition: the wrapped sum is below an operand.
;; CARRY-OUT adds the low w bits of each operand (core's bits.lisp), so this
;; holds only where a fits in w bits (b may be wider: its bits above w leave
;; the wrapped sum as it is)
(defrewrite carry-out-compare (w a b)
  (carry-out w a b)
  (b2i (< (wrap w (+ a b)) a))
  :widths ((a w)))

;; the same for an a of any width, compared at its low w bits: x86's AF,
;; (carry-out 4 dest src) of 8- to 64-bit operands. Where a fits in w bits,
;; SIMP drops the wrap, and this is carry-out-compare
(defrewrite carry-out-compare-wide (w a b)
  (carry-out w a b)
  (b2i (< (wrap w (+ a b)) (wrap w a))))

;; explicit zero carry-in equals the 3-argument form
(defrewrite carry-out-zero-cin (w a b)
  (carry-out w a b 0)
  (carry-out w a b))

(defrewrite add-overflow-zero-cin (w a b)
  (add-overflow w a b 0)
  (add-overflow w a b))

;; signed overflow of a + ~b + 1 = sub-overflow of a - b
(defrewrite add-overflow-sub (w a b)
  (add-overflow w a (wrap w (lognot b)) 1)
  (sub-overflow w a b))

;; the carry of a subtraction b - a as ~a + b + 1: b >= a, unsigned
(defrewrite carry-out-sub (w a b)
  (carry-out w (wrap w (lognot a)) b 1)
  (b2i (<= (wrap w a) (wrap w b))))

;; subtract-from: ~a + b + 1 = b - a (modulo 2^w, for any a)
(defrewrite complement-add-is-sub (w a b)
  (wrap w (+ (lognot a) b 1))
  (wrap w (- b a)))

;; negation: ~a + 1 = -a (modulo 2^w)
(defrewrite complement-inc-is-neg (w a)
  (wrap w (+ (lognot a) 1))
  (wrap w (- a)))

;; the same with the complement already a w-bit value (the normal form keeps
;; a same-width wrap: it marks a register value)
(defrewrite wrapped-complement-add-is-sub (w a b)
  (wrap w (+ (wrap w (lognot a)) b 1))
  (wrap w (- b a)))

(defrewrite wrapped-complement-inc-is-neg (w a)
  (wrap w (+ (wrap w (lognot a)) 1))
  (wrap w (- a)))

;; AArch32's AddWithCarry (Arm ARM J1.1.3) spells a subtraction b - a as b +
;; ~a + 1, the complement second, with its carry in written out
(defrewrite complement-second-add-is-sub (w a b)
  (wrap w (+ b (wrap w (lognot a)) 1))
  (wrap w (- b a)))

(defrewrite carry-out-sub-second (w a b)
  (carry-out w b (wrap w (lognot a)) 1)
  (b2i (<= (wrap w a) (wrap w b))))

;; the carry out of a w-bit addition with no carry in
(defrewrite carry-out-compare-cin (w a b)
  (carry-out w a b 0)
  (b2i (< (wrap w (+ a b)) (wrap w a))))

;; the signed overflow of a w-bit addition: the operands' signs agree and the
;; sum's differs [HD13, 2-13]
(defrewrite add-overflow-signs (w a b)
  (add-overflow w a b 0)
  (bit-at (logand (logxor (wrap w a) (wrap w (+ a b))) (logxor (wrap w b) (wrap w (+ a b)))) (- w 1)))

;; the signed overflow of b - a: the operands' signs differ and the
;; difference's differs from b's [HD13, 2-13]
(defrewrite add-overflow-sub (w a b)
  (add-overflow w b (wrap w (lognot a)) 1)
  (bit-at (logand (logxor (wrap w a) (wrap w b)) (logxor (wrap w b) (wrap w (- b a)))) (- w 1)))

;; the and of two w-bit values is the w-bit and of the values (x86's ANDN of
;; 32 bits: the and of the 32-bit complement and the 32-bit operand is one
;; and-with-complement, then the clear of the high half)
(defrewrite logand-wrapped-operands (w a b)
  (logand (wrap w a) (wrap w b))
  (wrap w (logand a b)))

;; a bit's complement: 1 - bit k of x is 1 when the bit is 0 (AArch32's
;; conditions negate a flag so, state.lisp's CONDITION-HOLDS)
(defrewrite bit-complement (x k)
  (- 1 (bit-at x k))
  (b2i (= (bit-at x k) 0)))

;; a test of a 0/1 value against 1 is the test itself
(defrewrite b2i-is-one (tt)
  (b2i (= (b2i tt) 1))
  (b2i tt))

;; 1 - a is 1 exactly when a is 0
(defrewrite one-minus-is-one (a)
  (b2i (= (- 1 a) 1))
  (b2i (= a 0)))

;; a 0/1 value is 0 exactly when its test fails
(defrewrite b2i-is-zero (tt)
  (b2i (= (b2i tt) 0))
  (b2i (not tt)))

(defrewrite not-equal (a b)
  (b2i (not (= a b)))
  (b2i (/= a b)))

;; a bit field is the value shifted down, then masked
(defrewrite bit-field-is-shift-and-mask (x k m)
  (bit-field x k m)
  (logand (ash x (- k)) (- (ash 1 m) 1)))

;; the same, with the mask as a wrap: where the value shifted down is no
;; wider than the field (x86's MULX, the high half of a product), SIMP drops
;; the wrap, and a host's high-half multiply covers what is left
(defrewrite bit-field-is-wrapped-shift (x k m)
  (bit-field x k m)
  (wrap m (ash x (- k))))

;; unordered: a comparison is unordered when an operand is a NaN, and a value
;; is unequal to itself exactly when it is a NaN (IEEE 754-2019, 5.11): so
;; "x or y is a NaN" is "x /= x or y /= y", and "x or 0 is a NaN" is "x /= x".
;; A host with ordered equality and a logical or covers FUNORD so (the
;; PICA's multiply, src/isa/pica/float.lisp's PICA-MUL-LANE)
(defrewrite unordered-is-self-unequal (x y)
  (funord :f32 x y)
  (logior (- 1 (feq :f32 x x)) (- 1 (feq :f32 y y))))

(defrewrite unordered-zero-is-self-unequal (x)
  (funord :f32 x 0)
  (- 1 (feq :f32 x x)))

;; signed remainder a - truncate(a, b) * b: lets SPIR-V avoid OpSRem when banned
;; Keep the zero divisor result of BV-UDIVREM. Test B before any truncation.
(defrewrite srem-as-sdiv-mul-sub (w a b)
  (wrap w (rem (sext w a) b))
  (wrap w (if (zerop b) 0 (- a (wrap w (* (wrap w (truncate (sext w a) b)) b))))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  ;; ---- host-neutral 128-bit lane core ---------------------------------------------------
  ;; Shared by every 128-bit SIMD host (x86vec.lisp, a64vec.lisp): lane kinds, bit-field
  ;; extraction on shared expression DAGs, lane-body preparation (register extraction, narrow
  ;; bit tests, scalar splat lifting), and lane-plan lifting to :v128 shared by hosts.

  (defparameter *lane-widths* '(8 16 32 64))

  (defun lane-kind (w)
    "the kind of a W-bit lane"
    (ecase w (8 :lane8) (16 :lane16) (32 :lane32) (64 :lane64)))

  (defun lane-kind-width (kind)
    "the width of lane KIND, or nil when KIND is no lane's"
    (case kind (:lane8 8) (:lane16 16) (:lane32 32) (:lane64 64) (t nil)))

  (defun whole-only-p (p body)
    "is P in BODY only the register of (lane-le w P idx) forms?"
    (labels ((walk (x)
               (cond ((eq x p) nil)
                     ((atom x) t)
                     ((and (eq (car x) 'lane-le) (eq (third x) p)) (walk (fourth x)))
                     (t (every #'walk (cdr x))))))
      (and (mentions-p body (list p)) (walk body))))

  (defun finite-double-p (x)
    "is X, a binary64 value, known finite (DOUBLE-FACTS: its exponent never 2047)?"
    (multiple-value-bind (z lo hi) (double-facts x)
      (declare (ignore lo))
      (and z (or (null hi) (< hi 2047)))))

  (defun binary64-op-p (x)
    "does X compute a binary64 operation (fadd fsub fmul fdiv ffma fsqrt of :f64)?"
    (and (consp x) (not (eq (car x) 'quote))
         (or (and (member (car x) '(fadd fsub fmul fdiv ffma fsqrt)) (eq (second x) :f64))
             (some #'binary64-op-p (cdr x)))))

  (defvar *lane-field-memo* nil
    "an EQ table: a subexpression -> ((p . s) . its bits) known; shared subexpressions in
     a body DAG are read once per (p . s)")

  (defun lane-scalar (x vecs imms)
    "X, a non-vector value in a form's body, with every bit range of a vector operand in it
     read by LANE-FIELD"
    (when (and (consp x) (eq (car x) 'ldb) (consp (second x)) (eq (car (second x)) 'byte)
               (not (free-symbols-p (second x))) (plain-calls-p (second x))
               (not (and (integerp (second (second x))) (integerp (third (second x))))))
      (setq x (list 'ldb (list 'byte (eval (second (second x))) (eval (third (second x)))) (third x))))
    (cond ((member x vecs) (throw 'not-lanes nil))
          ((atom x) x)
          ((eq (car x) 'quote) x)
          ((and (eq (car x) 'bit-field) (integerp (third x)) (integerp (fourth x)))
           (lane-field (second x) (third x) (fourth x) vecs imms))
          ((and (eq (car x) 'wrap) (integerp (second x)))
           (lane-field (third x) 0 (second x) vecs imms))
          ((and (eq (car x) 'bit-at) (integerp (third x)))
           (lane-field (second x) (third x) 1 vecs imms))
          ((and (eq (car x) 'ldb) (consp (second x)) (eq (car (second x)) 'byte)
                (integerp (second (second x))) (integerp (third (second x))))
           (lane-field (third x) (third (second x)) (second (second x)) vecs imms))
          (t (cons (car x) (mapcar (lambda (y) (lane-scalar y vecs imms)) (cdr x))))))

  (defun lane-field (x p s vecs imms)
    "the bits [P, P+S) of X over vector operands VECS and immediates IMMS ((name . width) ...),
     as an S-bit expression in which a vector operand appears only as (bit-field v q r); throws
     NOT-LANES when the bits cannot be read as a function of operand bit ranges"
    (let ((memo (and (consp x) *lane-field-memo* (assoc (cons p s) (gethash x *lane-field-memo*) :test #'equal))))
      (if memo
          (cdr memo)
          (let ((v (lane-field-1 x p s vecs imms)))
            (when (and (consp x) *lane-field-memo*)
              (push (cons (cons p s) v) (gethash x *lane-field-memo*)))
            v))))

  (defun lane-field-1 (x p s vecs imms)
    (flet ((fld (y q r) (lane-field y q r vecs imms))
           (within (q r k) (and (>= q 0) (<= (+ q r) k))))
      (cond
        ((integerp x) (ldb (byte s p) x))
        ((member x vecs) `(bit-field ,x ,p ,s))
        ((assoc x imms)
         (let ((w (cdr (assoc x imms))))
           (cond ((>= p w) 0)
                 ((and (= p 0) (>= s w)) x)
                 (t `(bit-field ,x ,p ,s)))))
        ((atom x) (throw 'not-lanes nil))
        (t
         (case (car x)
           (dpb
            (destructuring-bind (v bs y) (cdr x)
              (when (and (consp bs) (eq (car bs) 'byte) (not (free-symbols-p bs)) (plain-calls-p bs)
                         (not (and (integerp (second bs)) (integerp (third bs)))))
                (setq bs (list 'byte (eval (second bs)) (eval (third bs)))))
              (unless (and (consp bs) (eq (car bs) 'byte) (integerp (second bs)) (integerp (third bs)))
                (throw 'not-lanes nil))
              (let ((size (second bs)) (pos (third bs)))
                (cond ((within (- p pos) s size) (fld v (- p pos) s))
                      ((or (<= (+ p s) pos) (>= p (+ pos size))) (fld y p s))
                      (t (throw 'not-lanes nil))))))
           ((bit-field wrap ldb)
            (multiple-value-bind (y q r)
                (case (car x)
                  (bit-field (values (second x) (third x) (fourth x)))
                  (wrap (values (third x) 0 (second x)))
                  (t (values (third x) (third (second x)) (second (second x)))))
              (when (and (not (integerp q)) (consp q) (not (free-symbols-p q)) (plain-calls-p q))
                (setq q (eval q)))
              (unless (integerp r) (throw 'not-lanes nil))
              (unless (integerp q)
                (if (and (= p 0) (= s r) (member y vecs))
                    (return-from lane-field-1 `(bit-field ,y ,(lane-scalar q vecs imms) ,r))
                    (throw 'not-lanes nil)))
              (cond ((<= (+ p s) r) (fld y (+ q p) s))
                    ((>= p r) 0)
                    (t (throw 'not-lanes nil)))))
           (ash
            (let ((k (if (and (consp (third x)) (not (free-symbols-p (third x))) (plain-calls-p (third x)))
                         (eval (third x)) (third x))))
              (cond ((not (integerp k))
                     (if (= p 0)
                         `(wrap ,s ,(lane-scalar x vecs imms))
                         `(bit-field ,(lane-scalar x vecs imms) ,p ,s)))
                    ((<= k 0) (fld (second x) (- p k) s))
                    ((>= p k) (fld (second x) (- p k) s))
                    ((<= (+ p s) k) 0)
                    (t (throw 'not-lanes nil)))))
           ((logand logior logxor)
            (cons (car x) (mapcar (lambda (y) (fld y p s)) (cdr x))))
           (lognot `(wrap ,s (lognot ,(fld (second x) p s))))
           (rotl
            (destructuring-bind (w y n) (cdr x)
              (when (and (consp n) (not (free-symbols-p n)) (plain-calls-p n)) (setq n (eval n)))
              (unless (and (integerp w) (integerp n) (<= (+ p s) w)) (throw 'not-lanes nil))
              (let ((q (mod (- p n) w)))
                (if (<= (+ q s) w) (fld y q s) (throw 'not-lanes nil)))))
           (bswap
            (let ((n (second x)))
              (unless (and (integerp n) (= (mod p 8) 0) (= s 8)) (throw 'not-lanes nil))
              (if (>= p n) 0 (fld (third x) (- n 8 p) 8))))
           (if (let ((c (lane-scalar (second x) vecs imms)))
                 (if (or (member c '(t nil)) (and (consp c) (not (free-symbols-p c)) (plain-calls-p c)))
                     (fld (if (eval c) (third x) (fourth x)) p s)
                     (let ((a (fld (third x) p s)) (b (fld (fourth x) p s)))
                       (if (equal a b) a (list 'if c a b))))))
           (vmap
            (let ((parts (vmap-parts x)))
              (unless parts (throw 'not-lanes nil))
              (destructuring-bind (w params body args) parts
                (unless (and (= s w) (= (mod p w) 0)) (throw 'not-lanes nil))
                `(wrap ,w ,(lane-scalar
                            (dag-sublis (mapcar (lambda (pa a) (cons pa (fld a p w))) params args) body)
                            vecs imms)))))
           (t (let ((y (lane-scalar x vecs imms)))
                (if (= p 0) `(wrap ,s ,y) `(bit-field ,y ,p ,s)))))))))

  (defvar *v128-plan-memo* nil
    "an EQ table: a lane plan node -> its :v128 plan, so shared subplans stay shared")

  (defun lane-plan-v128 (plan kind w args)
    "a lane PLAN of width W as the :v128 plan doing it on whole registers: each form the same,
     a lane variable the plan of its operand (ARGS, alist), a lane known at translation its value
     splatted (or constant vector via LANE-CONSTANT), an immediate itself"
    (if (and *v128-plan-memo* (consp plan) (eq (car plan) :op))
        (or (gethash plan *v128-plan-memo*)
            (setf (gethash plan *v128-plan-memo*) (lane-plan-v128-1 plan kind w args)))
        (lane-plan-v128-1 plan kind w args)))

  (defun lane-plan-v128-1 (plan kind w args)
    (cond ((null plan) nil)
          ((eq (car plan) :leaf)
           (let ((x (second plan)))
             (cond ((and (eq kind :v128) (assoc x args)) (cdr (assoc x args)))
                   ((not (lane-kind-width kind)) plan)
                   ((assoc x args) (cdr (assoc x args)))
                   ((lane-constant-p x) (list :leaf (lane-constant x w)))
                   (t (list :leaf `(vsplat ,w ,x))))))
          ((eq (car plan) :static)
           (list :static (second plan) (lane-plan-v128 (third plan) kind w args)
                 (lane-plan-v128 (fourth plan) kind w args)))
          (t (list* :op (second plan) :v128
                    (mapcar (lambda (k) (if (lane-kind-width k) :v128 k)) (fourth plan))
                    (loop for c in (cddddr plan) for k in (fourth plan)
                          collect (lane-plan-v128 c k w args))))))

  (defvar *whole-leaves* nil "the symbols standing for whole :v128 registers in a lane cover")

  (defun lane-normal (x)
    "a lane body with its LETs put in and its CONDs as IFs: a DAG, each LET's value one form
     at each of its reads (DAG-REWRITE)"
    (dag-rewrite (lambda (x walk)
                   (cond ((and (member (car x) '(let let*)) (every #'consp (second x)))
                          (let ((body (car (last x))))
                            (dolist (b (reverse (second x))) (setq body (dag-subst (second b) (first b) body)))
                            (values (funcall walk body) t)))
                         ((eq (car x) 'cond)
                          (values (funcall walk (reduce (lambda (clause rest) (if (eq (car clause) t) (second clause)
                                                                                  `(if ,(car clause) ,(second clause) ,rest)))
                                                        (cdr x) :from-end t :initial-value 0))
                                  t))
                         (t (values nil nil))))
                 x))

  (defun iota-p (a w)
    "-> :be or :le when A is the 128-bit vector of lane indices of width W in that numbering"
    (let ((n (floor 128 w)) (be 0) (le 0))
      (dotimes (k n) (setq be (logior be (ash k (* w (- n 1 k)))) le (logior le (ash k (* w k)))))
      (cond ((eql a be) :be) ((eql a le) :le) (t nil))))

  (defun lane-values (expr w params args)
    "the value of EXPR in each w-bit lane, lane 0 first, when it reads only the lane variables
     whose operand is a constant vector (an index vector); nil otherwise"
    (let ((consts (loop for p in params for a in args when (integerp a) collect (cons p a))))
      (when (and consts (not (mentions-p expr (set-difference params (mapcar #'car consts)))))
        (loop for k below (floor 128 w)
              for v = (sublis (mapcar (lambda (c) (cons (car c) (ldb (byte w (* w k)) (cdr c)))) consts) expr)
              unless (and (not (free-symbols-p v)) (static-p v)) return nil
              collect (eval v)))))

  (defun lane-as-field (x)
    "X, a lane at a constant index ((lane-le 32 R 3)), as the bit field it is; X itself otherwise"
    (if (and (consp x) (eq (car x) 'lane-le) (integerp (second x)) (integerp (fourth x)))
        `(bit-field ,(third x) ,(* (second x) (fourth x)) ,(second x))
        x))

  (defun narrow-bit-tests (w params body args)
    "BODY with each (logbitp K X) of a scalar X wider than the lane, K a function of the index
     vectors: where K stays below W in every lane, a test of (wrap W X); where it stays below
     128, a test of bit K mod W of X's lane K div W"
    (labels ((rewrite (x walk)
               (declare (ignore walk))
               (cond ((and (eq (car x) 'logbitp) (= (length x) 3) (not (mentions-p (third x) params))
                           (not (static-p (third x)))
                           (let ((u (uwidth (third x)))) (and u (> u w))))
                      (let ((ks (lane-values (second x) w params args)))
                        (values (cond ((and ks (every (lambda (k) (and (integerp k) (<= 0 k) (< k w))) ks))
                                       (list 'logbitp (second x) (list 'wrap w (third x))))
                                      ((and ks (every (lambda (k) (and (integerp k) (<= 0 k) (< k 128))) ks)
                                            (let ((u (uwidth (third x)))) (and u (<= u 128))))
                                       (list 'logbitp `(logand ,(second x) ,(1- w))
                                             `(lane-le ,w ,(lane-as-field (third x))
                                                       (ash ,(second x) ,(- (integer-length (1- w)))))))
                                      (t x))
                                t)))
                     (t (values nil nil)))))
      (dag-rewrite #'rewrite (lane-normal body))))

  (defun lane-registers (parts)
    "PARTS, (w params body args), with each lane read (lane-le w V idx) at the lane's own index
     as a lane of V (a parameter of its own), narrower sub-lanes as bit-fields or widening views
     of own lanes, and each other V so read a whole-register symbol -> the parts and ((symbol . V) ...)"
    (destructuring-bind (w params body args) parts
      (let* ((n (floor 128 w)) (body (lane-normal body))
             (iotas (loop for p in params for a in args when (iota-p a w) collect (cons p (iota-p a w))))
             (own nil) (whole nil))
        (labels ((own-index-p (idx)
                   (some (lambda (io) (if (eq (cdr io) :le) (eq idx (car io))
                                          (equal idx `(- ,(1- n) ,(car io)))))
                         iotas))
                 (own-lane (r)
                   (or (cdr (assoc r own :test #'equal))
                       (let ((v (intern (format nil "OWN~D" (length own)) :isel)))
                         (push (cons r v) own) v)))
                 (sub-lane (x)
                   (let* ((sextp (eq (car x) 'sext))
                          (lr (if sextp (third x) x))
                          (v (and (consp lr) (eq (car lr) 'lane-le) (>= (length lr) 4) (integerp (second lr)) (second lr)))
                          (hit (and v (or (not sextp) (and (= (length x) 3) (eql (second x) v)))
                                    (< v w) (zerop (mod w v)) (not (member (third lr) params))
                                    (core:lane-sub-kind v w (and iotas (lane-values (fourth lr) w params args))))))
                     (when hit
                       (let ((r (third lr)))
                         (if (eq (car hit) :packed)
                             (let ((bf `(bit-field ,(own-lane r) ,(cdr hit) ,v))) (if sextp `(sext ,v ,bf) bf))
                             (own-lane (core:vext-form (if sextp :s :z) v w r (cdr hit))))))))
                 (rewrite (x walk)
                   (let ((sub (sub-lane x)))
                     (cond (sub (values sub t))
                           ((and (eq (car x) 'lane-le) (eql (second x) w) (not (member (third x) params)))
                            (values (cond ((and (not (mentions-p (fourth x) params)) (static-p (fourth x))) x)
                                          ((own-index-p (fourth x)) (own-lane (third x)))
                                          (t (list 'lane-le w
                                                   (or (cdr (assoc (third x) whole :test #'equal))
                                                       (let ((v (intern (format nil "WHOLE~D" (length whole)) :isel)))
                                                         (push (cons (third x) v) whole) v))
                                                   (funcall walk (fourth x)))))
                                    t))
                           (t (values nil nil))))))
          (let ((b (dag-rewrite #'rewrite body)))
            (setq own (reverse own) whole (reverse whole))
            (values (list w (append params (mapcar #'cdr own)) b (append args (mapcar #'car own)))
                    (mapcar (lambda (c) (cons (cdr c) (car c))) whole)))))))

  (defun lift-scalars (parts &optional (share t))
    "PARTS, (w params body args), with each non-static value of the body that reads no lane
     (at most w bits) a lane variable of its own, its operand that value splatted -> those parts,
     ((variable . its value's width) ...), and whether SHARE rewrote a lifted value over another's"
    (destructuring-bind (w params body args) parts
      (let ((lifted nil) (body (narrow-bit-tests w params body args)))
        (labels ((holds-p (x y)
                   (or (equal x y) (and (consp x) (not (eq (car x) 'quote)) (some (lambda (e) (holds-p e y)) (cdr x)))))
                 (rewrite (x walk)
                   (declare (ignore walk))
                   (cond ((and (not (mentions-p x params)) (not (static-p x)) (free-symbols-p x)
                               (not (mentions-p x *whole-leaves*))
                               (let ((u (uwidth x))) (and u (<= u w))))
                          (values (or (cdr (assoc x lifted :test #'equal))
                                      (let ((v (intern (format nil "S~D" (length lifted)) :isel)))
                                        (push (cons x v) lifted)
                                        v))
                                  t))
                         (t (values nil nil)))))
          (let ((b (dag-rewrite #'rewrite body)) (shared nil))
            (setq lifted (reverse lifted))
            (loop
              (unless share (return))
              (let ((pair (loop for outer in lifted
                                thereis (loop for inner in lifted
                                              when (and (not (eq inner outer)) (not (equal (car inner) (car outer)))
                                                        (holds-p (car outer) (car inner)))
                                                return (cons outer inner)))))
                (unless pair (return))
                (destructuring-bind ((x . v) . (y . u)) pair
                  (setq b (dag-subst (dag-subst u y x :test #'equal) v b)
                        lifted (remove v lifted :key #'cdr)
                        shared t))))
            (values (list w (append params (mapcar #'cdr lifted)) b
                          (append args (mapcar (lambda (l) `(vsplat ,w ,(car l))) lifted)))
                    (mapcar (lambda (l) (cons (cdr l) (uwidth (car l)))) lifted)
                    shared))))))

  (defun vec-leaf-p (expr kind leaves)
    "a free operand of KIND in a lane cover: a lane variable or a static/constant lane for a lane,
     a whole-vector leaf (*WHOLE-LEAVES*) for :v128, or a static value fitting an (:imm w :zext/:sext)"
    (cond ((lane-kind-width kind)
           (or (and (member expr leaves) t) (static-p expr) (lane-constant-p expr)))
          ((eq kind :v128) (and (member expr *whole-leaves*) t))
          ((and (consp kind) (eq (car kind) :imm))
           (and (static-p expr)
                (multiple-value-bind (lo hi) (const-range expr)
                  (and lo
                       (if (eq (third kind) :sext)
                           (and (>= lo (- (ash 1 (1- (second kind))))) (< hi (ash 1 (1- (second kind)))))
                           (and (>= lo 0) (< hi (ash 1 (second kind)))))))))
          (t nil)))

  (defun vec-finite-bind (outer)
    "a bind target that refuses a float tile's (:finite) operand of 64 bits not known finite
     (FINITE-DOUBLE-P), one of 32 (no facts of a single yet), and any :laneW operand known to
     exceed W bits unless the tile's W-bit lane result depends on it only modulo 2^W
     (MODULAR-ONLY-P under an implicit W-bit wrap); OUTER otherwise"
    (lambda (tile var kind sub)
      (let ((lw (lane-kind-width kind)))
        (cond ((and (getf tile :finite) (member kind '(:lane64 :f64)) (not (finite-double-p sub))) :reject)
              ((and (getf tile :finite) (member kind '(:lane32 :f32))) :reject)
              (lw
               (let ((u (uwidth sub)))
                 (if (and u (> u lw)
                          (multiple-value-bind (lo hi) (const-range sub)
                            (not (and lo hi (>= lo 0) (< hi (ash 1 lw)))))
                          (not (modular-only-p var `(wrap ,lw ,(getf tile :body)) lw)))
                     :reject
                     (if outer (funcall outer tile var kind sub) sub))))
              (outer (funcall outer tile var kind sub))
              (t sub)))))

  (defun vec-whole-plan (expr holes)
    "Cover 128-bit EXPR over dummy leaves HOLES ((register . plan) ...), substituting each
     hole's subplan while preserving DAG sharing and :static nodes; -> (values plan cost) or nil."
    (let* ((outer *uwidth-leaf*)
           (*uwidth-leaf* (lambda (x) (if (assoc x holes :test #'equal) 128 (and outer (funcall outer x))))))
      (multiple-value-bind (c plan) (cover expr :v128 (mapcar #'car holes) (make-hash-table :test 'equal))
        (when c
          (let ((memo (make-hash-table :test 'eq)))
            (labels ((put (p)
                       (cond ((atom p) p)
                             ((and (eq (car p) :leaf) (assoc (second p) holes :test #'equal))
                              (cdr (assoc (second p) holes :test #'equal)))
                             ((member (car p) '(:leaf :call)) p)
                             (t (or (gethash p memo)
                                    (setf (gethash p memo)
                                          (if (eq (car p) :static)
                                              (list :static (second p) (put (third p)) (put (fourth p)))
                                              (list* (first p) (second p) (third p) (fourth p)
                                                     (mapcar #'put (cddddr p))))))))))
              (values (put plan) c)))))))

  (defun vec-even-odd-plan (w params body lane arg-plans &key (require-written t) whole-plan-fn)
    "Plan of BODY, a W-bit lane of at most W bits over PARAMS, as LANE (its plan at 2*W bits) on the even
     lanes and on the odd ones: an operand's even lanes are its 2W-bit lanes' low halves (high ones cleared),
     its odd lanes their high halves shifted down; odd results shifted up and or'ed with even ones.
     When REQUIRE-WRITTEN is true (default), require BODY's width <= W to be written out in its form.
     Returns (values plan pack-cost) or (values nil nil)."
    (let* ((w2 (* 2 w))
           (mask (1- (ash 1 w)))
           (whole-fn (or whole-plan-fn #'vec-whole-plan))
           (u (let* ((outer *uwidth-leaf*)
                     (*uwidth-leaf* (lambda (x) (if (member x params) w (and outer (funcall outer x))))))
                (uwidth body))))
      (when (and u (<= u w)
                 (or (not require-written)
                     (labels ((written (e)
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
                       (let ((wb (written body))) (and wb (<= wb w))))))
        (let* ((x '(:reg %wide-x)) (y '(:reg %wide-y))
               (halves
                 (loop for spell in (list `(vmap ,w2 (lambda (q) (logand q ,mask)) ,x)
                                          `(vmap ,w2 (lambda (q) (ash q ,(- w))) ,x))
                       collect (let ((args (mapcar (lambda (ap) (cons (car ap) (funcall whole-fn spell (list (cons x (cdr ap))))))
                                                   arg-plans))
                                     (*v128-plan-memo* (make-hash-table :test 'eq)))
                                 (and (every #'cdr args) (lane-plan-v128 lane (lane-kind w2) w2 args))))))
          (when (every #'identity halves)
            (funcall whole-fn `(logior ,x (vmap ,w2 (lambda (q) (wrap ,w2 (ash q ,w))) ,y))
                     (list (cons x (first halves)) (cons y (second halves)))))))))

  (defun cover-lane-body (body width params tiles leaf-cost-fn alternatives-fn
                          &key (leaf-width width) constant-lanes lifted-widths bind-target)
    "Cover lane BODY as a :laneWIDTH value over PARAMS using TILES, LEAF-COST-FN, and ALTERNATIVES-FN.
     PARAMS have width LEAF-WIDTH (defaults to WIDTH; differs when covering widened 2*W lanes)."
    (let* ((outer-uwidth *uwidth-leaf*)
           (lane-uwidth (lambda (x)
                          (cond ((cdr (assoc x lifted-widths)))
                                ((member x params) leaf-width)
                                ((member x *whole-leaves*) 128)
                                (t (and outer-uwidth (funcall outer-uwidth x))))))
           (*tile-source* (lambda () tiles))
           (*leaf-p* #'vec-leaf-p)
           (*leaf-cost* leaf-cost-fn)
           (*alternatives* alternatives-fn)
           (*lane-cover* nil)
           (*static-p* nil)
           (*lane-leaves* params)
           (*constant-lanes* constant-lanes)
           (*bind-target* (if bind-target
                              (funcall bind-target *bind-target*)
                              (vec-finite-bind *bind-target*)))
           (*uwidth-leaf* lane-uwidth)
           (*range-leaf* lane-uwidth))
      (cover body (lane-kind width) params (make-hash-table :test 'equal))))

  (defun vec-lane-cover-body (parts leaves memo width-tiles-fn leaf-cost-fn alternatives-fn &optional widened-fn narrow-widened-fn)
    "-> cost and plan covering VMAP PARTS (w params body args) lane by lane via WIDTH-TILES-FN,
     LEAF-COST-FN, and ALTERNATIVES-FN (with optional 32->64 WIDENED-FN and W->2W NARROW-WIDENED-FN); nil if uncovered"
    (block lane-try
      (multiple-value-bind (parts whole)
          (lane-registers (destructuring-bind (w params body args) parts
                            (list w params (narrow-bit-tests w params body args) args)))
        (let ((*whole-leaves* (mapcar #'car whole)) (whole-plans nil))
          (dolist (wv whole)
            (multiple-value-bind (c plan) (cover (cdr wv) :v128 leaves memo)
              (unless c (return-from lane-try (values nil nil)))
              (push (list (car wv) c plan) whole-plans)))
          (flet ((try (share)
                   (block try
                     (multiple-value-bind (lifted-parts lifted-widths) (lift-scalars parts share)
                       (destructuring-bind (w params body args) lifted-parts
                         (let ((total (reduce #'+ (mapcar #'second whole-plans)))
                               (arg-plans (mapcar (lambda (wp) (cons (first wp) (third wp))) whole-plans))
                               (const-lanes (loop for p in params for a in args
                                                  when (integerp a) collect (cons p a))))
                           (loop for p in params for a in args
                                 do (multiple-value-bind (c plan) (cover a :v128 leaves memo)
                                      (unless c (return-from try (values nil nil)))
                                      (incf total c)
                                      (push (cons p plan) arg-plans)))
                           (multiple-value-bind (lc lplan)
                               (if (and (< w 64) (binary64-op-p body))
                                   (values nil nil)
                                   (cover-lane-body body w params (funcall width-tiles-fn w)
                                                    leaf-cost-fn alternatives-fn
                                                    :constant-lanes const-lanes
                                                    :lifted-widths lifted-widths))
                             (cond (lc
                                    (values (+ total lc)
                                            (let ((*constant-lanes* const-lanes))
                                              (lane-plan-v128 lplan (lane-kind w) w arg-plans))))
                                   ((and widened-fn (= w 32) (notany #'integerp args) (null whole-plans))
                                    (multiple-value-bind (c plan) (funcall widened-fn params body arg-plans)
                                      (if c (values (+ total c) plan) (values nil nil))))
                                   ((and narrow-widened-fn (= w 8) (notany #'integerp args) (null whole-plans))
                                    (multiple-value-bind (c plan) (funcall narrow-widened-fn w params body arg-plans)
                                      (if c (values (+ total c) plan) (values nil nil))))
                                   (t (values nil nil))))))))))
            (multiple-value-bind (c1 p1) (try t)
              (multiple-value-bind (c2 p2) (if (third (multiple-value-list (lift-scalars parts t)))
                                               (try nil)
                                               (values nil nil))
                (if (and c1 (or (null c2) (<= c1 c2)))
                    (values c1 p1)
                    (values c2 p2)))))))))

)
