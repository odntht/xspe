;;;; alpha.lisp - the Alpha as an isel host: tiles from any model's DEFALPHA semantics, for any guest.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The host layer of src/isa/alpha (docs/isa.md, "As a host"), written
;;;; once for every Alpha model: a model's tiles are made from its own
;;;; semantics by the builder every DEFINSN host shares (host.lisp:
;;;; INSN-TILES, INSN-LEAF-P, WIDTH-NORMAL), with what is the Alpha's own:
;;;;
;;;;  - The registers R0-R31 are the GPRs (:reg n), 64 bits; R31 reads as
;;;;    zero and a write to it is dropped (core's :zero), which the
;;;;    assumptions on register fields (guest.lisp) take care of. A form
;;;;    with R31 or F31 as an operand is a tile of its own, as for any host
;;;;    with a zero register (host.lisp, ZERO-ALIAS-TILES). No condition
;;;;    codes: a compare writes a register.
;;;;  - The cycle counter. Every instruction adds its cycles to PCC's low
;;;;    bits (src/isa/alpha/lat.lisp). That write is not the instruction's
;;;;    result: it falls away from a tile, and the tile says it clobbers
;;;;    PCC (:clobbers (:pcc)); a translator adds a block's guest cycles
;;;;    itself.
;;;;  - The lock flag. A store clears it when it hits the locked range
;;;;    (src/isa/alpha/int.lisp, decision I). That write falls away from
;;;;    the store's tile, which says it clobbers the lock (:clobbers
;;;;    (:lock)).
;;;;  - Traps. An integer /V instruction on a model with :precise-traps
;;;;    (ev6 and later) raises: a tile with its trap condition. Before the
;;;;    EV6 the trap is held in the shadow (state.lisp): the instruction
;;;;    writes the summary and the shadow flag, other state, and is no
;;;;    tile.
;;;;  - Floating point. F0-F31 are the ISA's second register class (DEFREGS
;;;;    :role :fpr; host.lisp): an F register numbered by a field is an
;;;;    operand or result of kind :fpr. An IEEE or VAX operation reads FPCR
;;;;    (DNZ, DYN for /D) and sets its exception bits: the tile reads the
;;;;    host's FPCR, which holds the guest's on an Alpha host (the
;;;;    maintainer chose decision M: the F file a register class of the
;;;;    generic matcher), and its write falls away as a clobber
;;;;    (:clobbers (:fpcr)); a translator keeps a live guest FPCR in the
;;;;    host's. On a model before the EV6 an FP trap is held in the shadow
;;;;    (other state): no tile there.
;;;;  - Constants. A value of the instruction's fields alone (IMPLVER's and
;;;;    AMASK's of another model, a literal) is known when it is translated:
;;;;    a register operand takes it as a leaf (ALPHA-LEAF-P), which the
;;;;    translator loads from R31 and pays for (ALPHA-LEAF-COST: LDA, LDAH
;;;;    and LDA, or the five of a 64-bit value). The pair reads the guest's
;;;;    fields as known (INSN-PAIR-TILINGS :static-fields).
;;;;
;;;; Prices: src/isa/alpha/cost.lisp (each model's repeat rate and
;;;; latency, decision J).

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(alpha-insn-result alpha-host alpha-tiles alpha-tile-of alpha-gpr-width alpha-sampled-files))

  (defun alpha-gpr-width (isa)
    "the bits an Alpha GPR holds, derived from DEFREGS via HOST-GPR-WIDTH"
    (or (host-gpr-width isa) 64))

  (defun alpha-rf-write-p (w name)
    "is W (a symexec write) a write of the Alpha register NAME: (:place (:rf NAME))?"
    (and (consp (car w)) (eq (caar w) :place) (consp (second (car w)))
         (eq (car (second (car w))) :rf)
         (string= (symbol-name (second (second (car w)))) name)
         (null (cddr (second (car w))))))

  (defun fpcr-read-p (x)
    "is X a read of FPCR or of one of its fields?"
    (and (consp x) (member (car x) '(:rf :flag)) (symbolp (second x))
         (string= (symbol-name (second x)) "FPCR")))

  (defun alpha-reads-other-p (x isa)
    "does X read state a tile does not carry: other than a GPR, an F register
     numbered by a field, and FPCR (header)?"
    (labels ((drop (y)
               (cond ((fpcr-read-p y) 0)
                     ((or (atom y) (eq (car y) 'quote)) y)
                     (t (mapcar #'drop y)))))
      (reads-other-state-p (drop x) isa)))

  (defvar *alpha-insn-results* (make-hash-table :test 'eq)
    "an instruction -> ALPHA-INSN-RESULT's values, as a list: the pair asks for an instruction's
     several times (its tile, its guest side, its clobbers)")

  (defun alpha-insn-result-assume (insn assume)
    "-> the key of INSN's one write besides PCC, LOCK and FPCR under ASSUME, its value,
     the trap conditions, and the clobbers (:pcc, :lock, :fpcr); nil otherwise"
    (multiple-value-bind (w0 traps) (tile-writes insn assume)
      (let* ((isa (insn-isa insn))
             (w1 (latest-writes w0))
             (lock (some (lambda (x) (alpha-rf-write-p x "LOCK")) w1))
             (fpcr (some (lambda (x) (alpha-rf-write-p x "FPCR")) w1))
             (w (remove-if (lambda (x) (or (alpha-rf-write-p x "PCC") (alpha-rf-write-p x "LOCK")
                                           (alpha-rf-write-p x "FPCR")))
                           w1))
             (key (and w (result-key (first w) isa))) (e (cdr (first w))))
        (when (and (= (length w) 1) (not (eq e :unknown)) (consp key) (not (member :unknown traps))
                   (not (alpha-reads-other-p e isa)) (notany (lambda (tr) (alpha-reads-other-p tr isa)) traps)
                   (result-key-p key e))
          (values key e traps (append '(:pcc) (and lock '(:lock)) (and fpcr '(:fpcr))))))))

  (defun alpha-insn-result (insn)
    "-> the key of INSN's one write besides the cycle counter's, the lock's
     and FPCR's ((:reg f), (:rf f f) or (:effect mem-write)), its value, the
     trap conditions, and the clobbers (:pcc, :lock, :fpcr); nil when it
     writes anything else or reads other state"
    (values-list (or (gethash insn *alpha-insn-results*)
                     (setf (gethash insn *alpha-insn-results*)
                           (multiple-value-list (alpha-insn-result-assume insn (guest-assumptions insn)))))))

  (defun alpha-body-closed-p (x)
    "T when X has no leftover (:reg ...) or non-FPCR (:rf ...) register reference"
    (cond ((atom x) (not (eq x :unknown)))
          ((eq (car x) 'quote) t)
          ((fpcr-read-p x) t)
          ((member (car x) '(:reg :rf :flag :slot)) nil)
          (t (every #'alpha-body-closed-p (cdr x)))))

  (defun alpha-build-tile (insn assume &key op fixed)
    "derive one Alpha tile from DEFINSN INSN under ASSUME (with optional OP name and FIXED fields),
     recording :insn, :fixed, :raw and :clobbers alongside the standard tile plist"
    (multiple-value-bind (key e0 traps0 clobbers) (alpha-insn-result-assume insn assume)
      (when key
        (let* ((store (eq (car key) :effect))
               (isa (insn-isa insn))
               (files (operand-files isa))
               ;; a fixed field at its file's zero register (DEFREGS :zero 31) read as 0 (host.lisp, ZERO-FOLD)
               (zero (and fixed (nth-value 1 (zero-fold e0 fixed isa))))
               (e (if zero (zero-fold e0 fixed isa) e0))
               (traps (if zero (mapcar (lambda (tr) (zero-fold tr fixed isa)) traps0) traps0))
               (body (let ((b (width-normal e insn key)))
                       (if zero (zero-clean b) b)))
               (tr (mapcar (lambda (x) (width-normal `(b2i ,x) insn)) traps))
               (fixed-names (mapcar #'car fixed))
               (regs (loop for f in (insn-fields insn)
                           when (and (not (member (first f) fixed-names))
                                     (or (tree-has (list :reg (first f)) body) (tree-has (list :reg (first f)) tr)))
                             collect (first f)))
               (fregs (loop for f in (insn-fields insn)
                            for file = (and (not (member (first f) fixed-names))
                                            (not (member (first f) regs))
                                            (find-if (lambda (fl) (or (tree-has (list :rf fl (first f)) body)
                                                                      (tree-has (list :rf fl (first f)) tr)))
                                                     files))
                            when file collect (cons (first f) file)))
               (imms (loop for f in (insn-fields insn)
                           when (and (not (member (first f) fixed-names))
                                     (not (member (first f) regs)) (not (assoc (first f) fregs))
                                     (or (tree-has (first f) body) (tree-has (first f) tr)))
                             collect f))
               (vars (append (mapcar (lambda (r) (cons (list :reg r) r)) regs)
                             (mapcar (lambda (r) (cons (list :rf (cdr r) (car r)) (car r))) fregs)))
               (final-body (sublis vars body :test #'equal))
               (final-raw (sublis vars e :test #'equal)))
          (when (alpha-body-closed-p final-body)
            (list :op (or op (insn-name insn))
                  :rkind (cond (store :effect) ((eq (car key) :rf) (file-kind (second key) isa)) (t :i64))
                  :params (append regs (mapcar #'car fregs) (mapcar #'first imms))
                  :okinds (append (mapcar (lambda (r) (declare (ignore r)) :i64) regs)
                                  (mapcar (lambda (r) (file-kind (cdr r) isa)) fregs)
                                  (mapcar (lambda (f) (list :field (third f))) imms))
                  :body final-body
                  :raw final-raw
                  :traps (sublis vars tr :test #'equal)
                  :insn (insn-name insn)
                  :fixed fixed
                  :clobbers clobbers))))))

  (defvar *alpha-tiles* (make-hash-table :test 'eq) "a model's ISA -> its tiles")
  (defvar *alpha-tile-index* (make-hash-table :test 'eq) "a model's ISA -> hash table of :op -> tile")

  (defun alpha-tiles (isa)
    "the tiles of Alpha model ISA, derived from its DEFINSNs, and the aliases of R31 and F31 (DEFREGS :zero:
     host.lisp's ZERO-ALIAS-TILES), each the cheapest instruction's on the model"
    (or (gethash isa *alpha-tiles*)
        (let* ((m (intern (symbol-name isa) :keyword))
               (base (loop for i in (isa-insn-list isa)
                           for tl = (alpha-build-tile i (guest-assumptions i))
                           when tl collect tl))
               (aliases (zero-alias-tiles isa base
                                          (lambda (i assume op fixed) (alpha-build-tile i assume :op op :fixed fixed))
                                          :cost (lambda (name) (or (isa.alpha::alpha-insn-cost-units m name) 1))))
               (all (append base aliases))
               (idx (make-hash-table :test #'equal)))
          (dolist (tl all) (setf (gethash (getf tl :op) idx) tl))
          (setf (gethash isa *alpha-tile-index*) idx
                (gethash isa *alpha-tiles*) all))))

  (defun alpha-tile-of (isa op)
    (alpha-tiles isa)
    (gethash op (gethash isa *alpha-tile-index*)))

  (defun alpha-tile-cost (isa)
    "a tile's price: its instruction's price on the model (src/isa/alpha/cost.lisp),
     2 more for one that can trap"
    (let ((m (intern (symbol-name isa) :keyword)))
      (lambda (op kind)
        (declare (ignore kind))
        (let* ((tl (alpha-tile-of isa op))
               (insn-op (or (and tl (getf tl :insn)) op)))
          (+ (or (isa.alpha::alpha-insn-cost-units m insn-op) 1)
             (if (and tl (getf tl :traps)) 2 0))))))

  (defun alpha-operand-value (isa)
    "operand X as an Alpha form sees it: a register its DEFREGS GPR width, a field its own"
    (let ((w (alpha-gpr-width isa)))
      (lambda (kind x)
        (cond ((member kind '(:i64 :fpr)) `(wrap ,w ,x))
              ((and (consp kind) (eq (car kind) :field)) `(wrap ,(second kind) ,x))
              (t x)))))

  (defun alpha-leaf-p (expr kind fields)
    "INSN-LEAF-P, and for a register operand a constant: a value of the
     instruction's fields alone, known when it is translated (STATIC-P under
     the pair's *FIELD-WIDTHS*), which the translator loads (header)"
    (or (insn-leaf-p expr kind fields)
        (and (eq kind :i64) (static-p expr))))

  (defun alpha-leaf-cost (isa)
    "a leaf's price on model ISA: a register and an immediate field nothing;
     a constant its load from R31 by the values it can take (EXPR-FIELD-RANGE /
     CONST-RANGE): LDA's 16-bit displacement, LDAH and LDA for 32 bits, else
     the two halves and the shift between (LDAH LDA SLL LDAH LDA)"
    (let ((m (intern (symbol-name isa) :keyword)))
      (flet ((price (op) (or (isa.alpha::alpha-insn-cost-units m (intern (symbol-name op) :isa.alpha)) 1)))
        (lambda (expr kind)
          (if (or (not (eq kind :i64)) (insn-leaf-p expr kind nil))
              0
              (multiple-value-bind (lo hi) (expr-field-range expr *field-widths*)
                (unless lo (multiple-value-setq (lo hi) (const-range expr)))
                (cond ((and lo (<= (- (ash 1 15)) lo) (< hi (ash 1 15))) (price 'lda))
                      ((and lo (<= (- (ash 1 31)) lo) (< hi (ash 1 31))) (+ (price 'ldah) (price 'lda)))
                      (t (+ (* 2 (+ (price 'ldah) (price 'lda))) (price 'sll.i))))))))))

  (defun alpha-host (isa)
    "the host table (tile.lisp) of Alpha model ISA: a DEFINSN host's, with
     its tiles (the cycle counter's and lock's writes apart), its constants
     (ALPHA-LEAF-P), DEFREGS-derived width/operand view, and prices"
    (insn-host isa :tiles (lambda () (alpha-tiles isa)) :cost (alpha-tile-cost isa)
                   :leaf-p #'alpha-leaf-p :leaf-cost (alpha-leaf-cost isa)
                   :operand (alpha-operand-value isa)))

  (defun tree-has-head-p (x head name)
    "does X hold a form (HEAD NAME ...)?"
    (and (consp x) (not (eq (car x) 'quote))
         (or (and (eq (car x) head) (eq (second x) name))
             (some (lambda (y) (tree-has-head-p y head name)) x))))

  (defun alpha-sampled-files (guest name)
    "the files a sample of Alpha GUEST instruction NAME sets besides the GPRs:
     the F registers and FPCR when it reads or writes them"
    (let* ((insn (find-insn guest name)) (body (insn-canon insn)) (fname (fpr-file-name guest)))
      (append (and (tree-has-head-p body :rf fname) (list fname))
              (and (or (tree-has-head-p body :rf 'isa.alpha::fpcr) (tree-has-head-p body :flag 'isa.alpha::fpcr))
                   (list 'isa.alpha::fpcr))))))
