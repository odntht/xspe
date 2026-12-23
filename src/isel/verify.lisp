;;;; verify.lisp - what every pair checks its plans with: one prover glue, one sampling verifier.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A pair gives, for a guest instruction, plans ((target . plan) ...): for
;;;; each place the instruction writes, a tree of host tiles meant to compute
;;;; it. A target names the place in the guest's state, read from the guest
;;;; ISA's declarations (docs/norm.md), never per pair:
;;;;
;;;;   (:gpr f) (:reg f)   the register of the GPR file (DEFREGS :role :gpr)
;;;;                       whose number is field f's value
;;;;   (:rf F n) (:rf F)   register n of file F, or the one register F
;;;;   (:slot s w)         the register s (a DEFREGS file of one register, or
;;;;                       DEFCONTROL's PC or NPC), w bits
;;;;   (:fpr n)            the PowerPC pair's name for (:rf fpr n)
;;;;   (:store)            memory
;;;;   (:trap)             no place: the instruction's trap conditions or'ed
;;;;                       (docs/norm.md, topic 3), a value of 32 bits that
;;;;                       is 0 where the instruction raises nothing; the
;;;;                       recompiler tests it and leaves for the interpreter
;;;;
;;;; PROVE-WRITES proves each plan equal to what the guest writes there
;;;; (prove.lisp), the plan read through the host's operand view (PLAN-EXPR's
;;;; OPERAND: x86-operand-value, insn-operand-value), each value compared at
;;;; the width its place declares.
;;;;
;;;; VERIFY-PLANS runs them instead, on random state: the guest instruction
;;;; by its interpreter function, on a state set through the declarations
;;;; (DEFREGS's files, DEFCONTROL's PC and NPC), and the plans by their tiles'
;;;; bodies (PLAN-EXPR, compiled once into a function of a state reader and
;;;; the fields), then compares the whole sampled state: what the plans write
;;;; and that nothing else moved, the bytes stored, and that the guest raises
;;;; (DEFEXCEPTIONS's place changes) only where a trap condition holds: there
;;;; the interpreter runs the instruction, so nothing is compared. A sample:
;;;;
;;;;   - the fields: the assumed ones, the others random, drawn again (up to
;;;;     256 times) until the guards hold; the PC random, NPC the next
;;;;     instruction's address;
;;;;   - the GPRs 1 .. n+1, n the number of the ISA's register field names
;;;;     (GUEST-ASSUMPTIONS gives them 1 .. n; one more, which no field
;;;;     names, must stay as it was; the whole file for an ISA with no
;;;;     register fields, the 6502), random, and register 0 unless the file
;;;;     hard-wires it; a register an access's address reads holds an address
;;;;     in memory (*VERIFY-BASE* plus 8 k, misaligned one sample in four;
;;;;     any value two samples in eight), every other sample the two lowest
;;;;     source registers one value (equal operands: compares, carries); a
;;;;     GPR past them that a plan reads (a group, Rd + k) random when first
;;;;     read, and set in the guest's CPU too;
;;;;   - the pair's other state (SLOTS, FILES) random; the bytes every access
;;;;     touches random, a load reading them.

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(state-width target-width prove-write prove-writes guest-accesses verify-plans))

  (defun gpr-file (isa &optional (errorp t))
    "ISA's GPR file (DEFREGS :role :gpr)"
    (or (find :gpr (core::find-regs isa) :key #'core::rf-role)
        (and errorp (error "~S declares no file with :role :gpr (DEFREGS)" isa))))

  (defun state-width (isa name)
    "the width of ISA's register NAME (any package): its DEFREGS file's, for
     ISA's model, or DEFCONTROL's address width for PC and NPC"
    (let ((f (core::regs-file isa name nil)) (c (find-control isa nil))
          (sf (find (symbol-name name) (state-fields isa) :key (lambda (x) (symbol-name (second x))) :test #'string=)))
      (cond (f (let ((core::*isa-context* isa)) (core::static-value (core::rf-width f) nil)))
            ((and c (member (symbol-name name) '("PC" "NPC") :test #'string=)) (getf c :addr-width))
            (sf (cddr sf))
            (t (error "~S declares no register ~S: no DEFREGS file, not PC or NPC of its DEFCONTROL, and no ~
                       integer field of its state"
                      isa name)))))

  (defun target-width (isa target)
    "the width of the place TARGET (header) names in ISA's state"
    (ecase (car target)
      ((:gpr :reg :gpr-then :gpr-seq) (let ((f (gpr-file isa nil))) (if f (state-width isa (core::rf-name f)) 64)))
      (:rf (state-width isa (second target)))
      (:fpr (state-width isa :fpr))
      (:slot (third target))
      (:field (fourth target))
      (:call-arg (fourth target))
      ;; a branch goal's condition, 0 or 1 (frontflow.lisp), as a trap's
      ((:trap :branch) 32)
      ;; a register jump's target (frontflow.lisp): an address of the guest
      (:jump-reg (getf (find-control isa) :addr-width))))

  (defun host-plan-tiles (host)
    "HOST's (a table) tiles a plan may use: a search's, an instruction's results taken together (host.lisp's
     projections), those that trap (:trap-tiles), and those on wider registers (:wide-tiles, VEC-WIDE-PLAN's)"
    (append (funcall (host-entry host :search-tiles (host-entry host :tiles)))
            (funcall (host-entry host :projections (lambda () nil)))
            (let ((traps (host-entry host :trap-tiles nil))) (and traps (funcall traps)))
            (funcall (host-entry host :wide-tiles (lambda () nil)))))

  (defun host-plan-expr (plan host &rest keys)
    "PLAN-EXPR of PLAN with HOST's (a table) tiles (HOST-PLAN-TILES) and operand view; KEYS as PLAN-EXPR's"
    (apply #'plan-expr plan (host-plan-tiles host) (host-entry host :operand) keys))

  (defun host-trap-ops (host)
    "the :op of each of HOST's (a table) tiles that can trap itself (HOST-PLAN-TILES, its :traps)"
    (loop for x in (host-plan-tiles host) when (getf x :traps) collect (getf x :op)))

  (defun plan-trap-exprs (plan host)
    "for each node of PLAN whose tile traps itself (its :traps, each 1 where it traps: x86's DIV), those
     conditions or'ed over what the node's operands compute (PLAN-EXPR); a node under a static choice as
     if the choice took it"
    (let* ((tiles (host-plan-tiles host))
           (traps (remove-if-not (lambda (x) (getf x :traps)) tiles))
           (operand (host-entry host :operand)) (seen (make-hash-table :test 'eq)) (out nil))
      (when traps
        (labels ((walk (p)
                   (cond ((or (null p) (member (car p) '(:leaf :call)) (gethash p seen)) nil)
                         ((eq (car p) :static) (setf (gethash p seen) t) (walk (third p)) (walk (fourth p)))
                         (t (setf (gethash p seen) t)
                            (let ((tile (find (second p) traps :key (lambda (x) (getf x :op)) :test #'equal)))
                              (when tile
                                (push `(let ,(loop for prm in (getf tile :params) for k in (fourth p) for c in (cddddr p)
                                                   collect (list prm (funcall operand k (plan-expr c tiles operand))))
                                         (logior ,@(getf tile :traps)))
                                      out)))
                            (mapc #'walk (cddddr p))))))
          (walk plan)))
      (nreverse out)))

  (defun prove-no-host-traps (writes host assume keys &optional image)
    "-> (:proved) with what the proofs trust, or the status of the first trap condition of a tile of WRITES'
     plans ((target . plan) ...) that traps itself (PLAN-TRAP-EXPRS) not proved 0 where ASSUME holds, with
     :host-tile-traps; KEYS as PROVE-SAME's, IMAGE as PROVE-WRITE's"
    (let ((all (list :proved)))
      (dolist (w writes all)
        (let ((trs (catch 'unprovable (plan-trap-exprs (cdr w) host))))
          (when (and (consp trs) (eq (car trs) :unsupported)) (return trs))
          (dolist (tr trs)
            (let ((r (apply #'prove-same (image-leaves tr image) 0 :assume assume keys)))
              (unless (eq (car r) :proved)
                (return-from prove-no-host-traps (list* (car r) :host-tile-traps (cdr r))))
              (setq all (static-sides-proved r all))))))))

  (defun prove-call-target (target guest plan)
    "Verify a :call target against its DEFCALL declaration and side-effect summary."
    (let* ((fn (second target))
           (c (core:find-call fn)))
      (cond ((not c)
             (list :refuted (format nil "call target ~S has no DEFCALL declaration in effect" fn)))
            ((not (and (consp plan) (eq (car plan) :call) (eq (second plan) fn)))
             (list :refuted (format nil "plan ~S does not match call target ~S" plan target)))
            ((not (equal plan guest))
             (list :refuted (format nil "call plan ~S differs from declared guest call ~S" plan guest)))
            (t (list :proved)))))

  (defun image-leaves (x image)
    "X with each guest register leaf (:reg r) as its IMAGE (a form -> the form of its value as the host
     holds it), or X when IMAGE is nil"
    (cond ((null image) x)
          ((atom x) x)
          ((eq (car x) :reg) (funcall image x))
          ((eq (car x) 'quote) x)
          ;; every element, the operator's place too: a LET's first binding is a list there
          (t (mapcar (lambda (y) (image-leaves y image)) x))))

  (defun image-function (image)
    "IMAGE (a form -> form, or a value -> value) as a function of values, as VERIFY-PLANS takes it"
    (if image
        (lambda (v) (let ((r (funcall image v))) (if (integerp r) r (eval r))))
        #'identity))

  (defun compared-width (isa target)
    "the bits of TARGET that a plan must give: a guest register's whole host register (at least 64
     bits: VERIFY-PLANS compares as many), another target its own width"
    (let ((w (target-width isa target)))
      (if (member (car target) '(:gpr :reg)) (max 64 w) w)))

  (defvar *prove-write-memo* nil
    "nil, or an EQUAL hash table memoizing proved (target guest plan assume image) sub-writes across an instruction's variants")

  (defun prove-write (target guest plan &key host fields slots assume isa image)
    "-> the status of one write: GUEST, what ISA's instruction writes to
     TARGET, against PLAN made of HOST's (a table) tiles, seen through its
     operand view; for every value of FIELDS ((name . width) ...), of ISA's
     registers ((:slot s) leaves: SLOTS, ((name . width) ...)) and of memory,
     where ASSUME holds. A guest register holds its value as IMAGE says (a
     form -> the form of the host's value; nil: the value, zero-extended): the
     plan reads each register as its image, and must write the image of the
     guest's value to all COMPARED-WIDTH bits, as VERIFY-PLANS checks it. The
     bits above the guest's width are then no junk that a later reader takes
     as clean"
    (when (eq (car target) :call)
      (return-from prove-write (prove-call-target target guest plan)))
    (let* ((memo-key (and *prove-write-memo* (list target guest plan assume image)))
           (hit (and memo-key (gethash memo-key *prove-write-memo*))))
      (when hit (return-from prove-write hit))
      (let* ((operand (host-entry host :operand))
             (host (image-leaves (catch 'unprovable (host-plan-expr plan host)) image))
             (res (cond ((and (consp host) (eq (car host) :unsupported)) host)
                        ((member (car target) '(:store :sstore))
                         (prove-store-same guest host :fields fields :slots slots :assume assume :isa isa
                                                      :reg-width (or (guest-gpr-held-width isa) (target-width isa '(:gpr nil)))))
                        (t (let* ((w (target-width isa target)) (cw (compared-width isa target))
                                  (kind (if (> w 64) :v128 :i64))
                                  (rw (or (guest-gpr-held-width isa) (target-width isa '(:gpr nil))))
                                  (g (if (and image (member (car target) '(:gpr :reg))) (funcall image `(wrap ,w ,guest)) guest)))
                             (labels ((whole (g h pre)
                                        (prove-same `(wrap ,cw ,(if isa (join-view-unfold g isa) g))
                                                    `(wrap ,cw ,(let ((x (funcall operand kind h))) (if isa (join-view-unfold x isa) x)))
                                                    :fields fields :slots slots :assume pre :isa isa :reg-width rw))
                                      (split (g h pre)
                                        (let ((test (store-static-test h fields)))
                                          (if test
                                              (flet ((side (value)
                                                       (let ((p (static-test-pre pre test value)))
                                                         (if (static-pre-unsat-p p fields rw slots isa)
                                                             (list :proved)
                                                             (split (static-field-take g test value fields p rw slots isa)
                                                                    (store-static-take h test value) p)))))
                                                (let ((r (side t))) (if (eq (car r) :proved) (static-sides-proved r (side nil)) r)))
                                              (whole g h pre)))))
                               (let ((test (store-static-test host fields))
                                     ;; a product of lanes that a field chooses: one proof a value of the field, where both
                                     ;; sides' factors are the same bits (their choice in front of a multiplier is not)
                                     (by (and (tree-has '* guest) (let ((*field-widths* fields)) (lane-index-fields guest)))))
                                 (when (and by (null (cdr by)))
                                   (return-from prove-write
                                     (loop with f = (car (first by)) and r = nil for k below (ash 1 (cdr (first by)))
                                           do (setq r (whole (dag-subst k f g) (dag-subst k f host) (dag-subst k f assume)))
                                           while (eq (car r) :proved)
                                           finally (return (progn (when (and memo-key (eq (car r) :proved)) (setf (gethash memo-key *prove-write-memo*) r)) r)))))
                                 (if (and test (static-field-value-test-p test fields))
                                     (let ((r (split g host assume))) (if (eq (car r) :proved) r (whole g host assume)))
                                     (let ((r (whole g host assume)))
                                       (if (or (eq (car r) :proved) (not test))
                                           r
                                           (let ((r2 (split g host assume))) (if (eq (car r2) :proved) r2 r))))))))))))
        (when (and memo-key (consp res) (eq (car res) :proved)) (setf (gethash memo-key *prove-write-memo*) res))
        res)))

  (defun prove-writes (writes plans &rest keys &key host fields slots assume isa image)
    "-> (:proved), with :exact, :lemma, and :assume when a proof had float forms
     or unsafe rounding relaxation (prove.lisp's MITER), or the status of the
     first of PLANS ((target . plan) ...) not proved equal to its write in WRITES
     ((target . expr) ..., the same targets in the same order); KEYS as PROVE-WRITE's"
    (declare (ignore fields slots assume isa image))
    (let ((exact nil) (lemma nil) (assumed nil)
          (*prove-host-ieee-nan* (and (consp host) (eq (getf (getf host :fenv) :nan) :preserve))))
      (or (loop for (target . plan) in plans
                for w in writes
                for r = (apply #'prove-write target (cdr w) plan keys)
                do (when (and (not (eq (car r) :proved))
                              (fboundp 'gpu-rounding-relaxed-p)
                              (gpu-rounding-relaxed-p (cdr w) plan host))
                     (let ((rr (apply #'prove-write target (float-relax-rounding (cdr w)) plan keys)))
                       (when (eq (car rr) :proved)
                         (setq r rr assumed :unsafe-rm->rne))))
                   (when (eq (car r) :proved)
                     (dolist (c (getf (cdr r) :exact)) (pushnew c exact :test #'string=))
                     ;; the weaker of the writes' lemmas
                     (let ((l (getf (cdr r) :lemma)))
                       (when (and l (or (null lemma) (string/= l "host float results no NaN"))) (setq lemma l))))
                unless (eq (car r) :proved) return r)
          (append (list :proved)
                  (and assumed (list :assume assumed))
                  (and exact (list :exact (reverse exact)))
                  (and lemma (list :lemma lemma))))))

  ;; ---- the sampling verifier -----------------------------------------------------

  (defun guest-accesses (x)
    "the (mem-read/write ...), (wmem-read/write ...) and (smem-read/write ...) forms in X"
    (cond ((atom x) nil)
          ((and (member (car x) '(mem-read mem-write wmem-read wmem-write smem-read smem-write))
                (consp (cdr x)) (consp (cddr x)))
           (list x))
          (t (append (guest-accesses (car x)) (guest-accesses (cdr x))))))

  (defun register-fields-read (x fields)
    "the FIELDS that X reads as GPR numbers, (:reg f)"
    (let ((out nil))
      (labels ((walk (y)
                 (when (consp y)
                   (if (and (eq (car y) :reg) (member (second y) fields))
                       (pushnew (second y) out)
                       (progn (walk (car y)) (walk (cdr y)))))))
        (walk x))
      out))

  (defun place-function (form &optional args)
    "-> FORM, a place of a guest's state over a variable named CPU (DEFREGS's,
     DEFCONTROL's, DEFEXCEPTIONS's), as a reader (state ,@ARGS) and a writer
     (state ,@ARGS value)"
    (let ((cpu (labels ((find-cpu (x)
                          (cond ((and x (symbolp x) (string= (symbol-name x) "CPU")) x)
                                ((consp x) (or (find-cpu (car x)) (find-cpu (cdr x)))))))
                 (or (find-cpu form) (error "the place ~S reads no state named CPU" form)))))
      (values (eval `(function (lambda (,cpu ,@args) (declare (ignorable ,@args)) ,form)))
              (eval `(function (lambda (,cpu ,@args v) (declare (ignorable ,@args)) (setf ,form v)))))))

  (defvar *state-access* (make-hash-table :test 'equal) "(isa . name) -> (reader . writer)")

  (defun state-access (isa name)
    "-> a reader (state n) and a writer (state n value) of register n of
     ISA's NAME (any package; n is ignored for one register): a DEFREGS file,
     or DEFCONTROL's PC or NPC"
    (let* ((key (cons isa (symbol-name name))) (hit (gethash key *state-access*)))
      (if hit
          (values (car hit) (cdr hit))
          (let* ((f (core::regs-file isa name nil)) (c (find-control isa nil))
                 (form (cond ((and f (core::rf-view-p f))
                              (error "~S's ~S is a view of other files' bits (DEFREGS ~S): a state reads its files"
                                     isa name (if (core::rf-alias f) (list :alias (core::rf-alias f))
                                                  (list :join (core::rf-join f)))))
                             ((and f (core::rf-count f)) `(aref (,(core::rf-slot f) cpu) n))
                             (f `(,(core::rf-slot f) cpu))
                             ((and c (member (symbol-name name) '("PC" "NPC") :test #'string=))
                              (getf c (intern (symbol-name name) :keyword)))
                             ;; a flag as a register (front.lisp, *FLAG-REGISTERS*): its bit of the flags register
                             ((find (symbol-name name) (guest-flag-fields isa) :key (lambda (x) (symbol-name (second x)))
                                    :test #'string=)
                              (let ((fl (find (symbol-name name) (guest-flag-fields isa)
                                              :key (lambda (x) (symbol-name (second x))) :test #'string=)))
                                `(ldb (byte 1 ,(third fl)) (,(core::rf-slot (guest-flags-file isa)) cpu))))
                             ;; a scalar field of the state (STATE-FIELDS)
                             ((find (symbol-name name) (state-fields isa) :key (lambda (x) (symbol-name (second x)))
                                    :test #'string=)
                              (list (first (find (symbol-name name) (state-fields isa)
                                                 :key (lambda (x) (symbol-name (second x))) :test #'string=))
                                    'cpu))
                             (t (error "~S declares no register ~S: no DEFREGS file, not PC or NPC of its ~
                                        DEFCONTROL, and no integer field of its state"
                                       isa name)))))
            (multiple-value-bind (r w) (place-function form '(n))
              (setf (gethash key *state-access*) (cons r w))
              (values r w))))))

  (defun state-reads (x isa)
    "X with each read of ISA's state, (:reg f) (:rf F n) (:rf F) (:slot s)
     (:fpr n) (:flag F f [i]), a call (funcall %state name n) of the state
     reader %STATE; a read of the pc (DEFCONTROL's :pc place, which a
     guest's address can read: AArch32's literal loads) the variable PC,
     the sample's pc, preserving eq-sharing across the DAG"
    (let ((gpr (let ((f (gpr-file isa nil))) (and f (core::rf-name f))))
          (pc-place (getf (find-control isa nil) :pc))
          (memo (make-hash-table :test 'eq)))
      (labels ((walk (y)
                 (if (atom y)
                     y
                     (multiple-value-bind (hit found) (gethash y memo)
                       (if found
                           hit
                           (setf (gethash y memo)
                                 (cond ((eq (car y) 'quote) y)
                                       ((and pc-place (equal y pc-place)) 'pc)
                                       ((eq (car y) :reg) `(funcall %state ',gpr ,(walk (second y))))
                                       ((eq (car y) :fpr) `(funcall %state :fpr ,(walk (second y))))
                                       ((eq (car y) :slot) `(funcall %state ',(second y) 0))
                                       ((eq (car y) :call-result) `(funcall %state :call-result ',(second y)))
                                       ((eq (car y) :rf) `(funcall %state ',(second y) ,(if (cddr y) (walk (third y)) 0)))
                                       ((eq (car y) :flag)
                                        (multiple-value-bind (w pos) (field-position isa y)
                                          (unless w (error "~S declares no field ~S" isa y))
                                          `(ldb (byte ,w ,(walk pos)) (funcall %state ',(second y) 0))))
                                       (t (mapcar #'walk y)))))))))
        (walk x))))

  (defun share-dag (x)
    "bind X's eq-shared and %plan-node subexpressions in topological LET* order
     when they are closed pure expressions with no THROW or side effects"
    (let ((counts (make-hash-table :test 'eq))
          (impure (make-hash-table :test 'eq))
          (memo (make-hash-table :test 'eq))
          (bindings nil)
          (next-id 0))
      (labels ((scan (y)
                 (when (consp y)
                   (let ((seen (gethash y counts)))
                     (if seen
                         (progn (setf (gethash y counts) (1+ seen))
                                (gethash y impure))
                         (progn
                           (setf (gethash y counts) 1)
                           (unless (eq (car y) 'quote)
                             (let ((a (scan (car y)))
                                   (b (scan (cdr y))))
                               (setf (gethash y impure)
                                     (or (member (car y) '(throw setq setf mem-write wmem-write smem-write le-store word-store))
                                         a b)))))))))
               (hoistable-p (y env expr-p)
                 (and expr-p (null env) (consp y) (symbolp (car y))
                      (not (member (car y) '(quote byte function declare defun throw setq setf)))
                      (not (gethash y impure))
                      (or (eq (car y) '%plan-node) (>= (gethash y counts 0) 2))))
               (walk (y env expr-p)
                 (cond ((atom y) y)
                       ((and expr-p (null env) (gethash y memo)) (gethash y memo))
                       (t
                        (let ((res
                                (cond ((member (car y) '(quote byte declare defun function)) y)
                                      ((eq (car y) 'cond)
                                       (cons 'cond
                                             (mapcar (lambda (c) (mapcar (lambda (z) (walk z env t)) c)) (cdr y))))
                                      ((member (car y) '(case ecase))
                                       (list* (car y) (walk (second y) env t)
                                              (mapcar (lambda (c)
                                                        (cons (first c) (mapcar (lambda (z) (walk z env t)) (cdr c))))
                                                      (cddr y))))
                                      ((member (car y) '(let let*))
                                       (let ((e2 env))
                                         (list* (car y)
                                                (loop for b in (second y)
                                                      for v = (if (consp b) (car b) b)
                                                      collect (if (consp b)
                                                                  (prog1 (list v (walk (second b) (if (eq (car y) 'let*) e2 env) t))
                                                                    (push v e2))
                                                                  (progn (push v e2) b)))
                                                (mapcar (lambda (f) (walk f e2 t)) (cddr y)))))
                                      ((eq (car y) 'lambda)
                                       (let ((e2 (append (remove-if-not #'symbolp (second y)) env)))
                                         (list* 'lambda (second y) (mapcar (lambda (f) (walk f e2 t)) (cddr y)))))
                                      ((symbolp (car y))
                                       (cons (car y) (mapcar (lambda (z) (walk z env t)) (cdr y))))
                                      (t (mapcar (lambda (z) (walk z env nil)) y)))))
                          (if (hoistable-p y env expr-p)
                              (let ((sym (intern (format nil "%DAG~D" (incf next-id)))))
                                (push (list sym (if (eq (car res) '%plan-node) (third res) res)) bindings)
                                (setf (gethash y memo) sym))
                              (progn (when (and expr-p (null env)) (setf (gethash y memo) res)) res)))))))
        (scan x)
        (let ((body (walk x nil t)))
          (if bindings `(let* ,(nreverse bindings) ,body) body)))))

  (defun verify-smem-read (n a bits)
    "a canonical (smem-read n a bits) of a guest's expression (match.lisp's
     CANON: the N-bit little-endian value at A of the declared secondary
     space of BITS address bits) in a sample: the sampled state's bytes
     while VERIFY-PLANS runs the plans, 0 before (an address computed from
     memory, an indirect access's, then reads where the bytes are as the
     sample left them, alike for the guest and the plans)"
    (if *verify-space-read* (funcall *verify-space-read* n (ldb (byte bits 0) a) bits) 0))

  (defun verify-smem-forms (x)
    "X with its canonical secondary-space reads, (smem-read n a bits) with N
     and BITS integers, as VERIFY-SMEM-READ calls (the macro SMEM-READ takes
     the state's slot first)"
    (cond ((atom x) x)
          ((eq (car x) 'quote) x)
          ((and (eq (car x) 'smem-read) (integerp (second x)) (consp (cddr x)) (integerp (fourth x)))
           (list 'verify-smem-read (second x) (verify-smem-forms (third x)) (fourth x)))
          (t (cons (car x) (mapcar #'verify-smem-forms (cdr x))))))

  (defun state-function (x isa args)
    "X, an expression of ISA's state and of the variables ARGS, as a function
     of a state reader (name n) and ARGS' values; :none where X throws
     UNCOVERED (a static choice no plan covers)"
    (eval `(function (lambda (%state ,@args)
                       (declare (ignorable %state ,@args))
                       (catch 'uncovered ,(share-dag (state-reads (verify-smem-forms x) isa)))))))

  ;; how a host's verification functions read and write the guest's
  ;; declared secondary space (DEFMEM :space, :slot): VERIFY-PLANS binds them
  ;; to the sampled state's bytes, (w a space) and (w a v space),
  ;; little-endian; any host's :memory :space-read / :space-write calls them
  (defvar *verify-space-read* nil "bound by VERIFY-PLANS for a per-state secondary space")
  (defvar *verify-space-write* nil "bound by VERIFY-PLANS for a per-state secondary space")

  (defun verify-space-load (w a space)
    "the W-bit little-endian value at address A of SPACE, a guest's declared one or :wide: a host's :space-read"
    (cond ((eq space :wide)
           (let ((v 0))
             (dotimes (i (floor w 8) v)
               (setq v (logior v (ash (wmem-read 8 (ldb (byte 64 0) (+ a i)) :le) (* 8 i)))))))
          (*verify-space-read* (funcall *verify-space-read* w a space))
          (t (error "no reader for secondary memory space ~S" space))))

  (defun verify-space-store (w a v space)
    "V's low W bits written there: a host's :space-write"
    (cond ((eq space :wide)
           (dotimes (i (floor w 8) nil)
             (wmem-write 8 (ldb (byte 64 0) (+ a i)) (ldb (byte 8 (* 8 i)) v) :le)))
          (*verify-space-write* (funcall *verify-space-write* w a v space))
          (t (error "no writer for secondary memory space ~S" space))))

  (defparameter *verify-base* #x100000
    "where a register an access's address reads points, in VERIFY-PLANS's samples")

  (defun call-slot-reader (isa slot-sym)
    "-> reader function (cpu -> val) for struct slot SLOT-SYM of ISA's state, or nil"
    (let* ((info (find-isa isa))
           (st (and info (core::isa-state info)))
           (acc (and st (find-symbol (concatenate 'string (symbol-name st) "-" (symbol-name slot-sym))
                                     (symbol-package st)))))
      (and acc (fboundp acc) (symbol-function acc))))

  (defun verify-plans (insn plans samples &key guards assume traps host (image #'identity) slots files
                                                statics slot-value bytes registers clobbered dead canon exprs values)
    "-> how many of SAMPLES random runs (header) of guest instruction INSN
     its PLANS ((target . plan) ..., of HOST's tiles: a host table) do alike,
     and how many the plans applied to (a static choice may leave the
     instruction to the interpreter). ASSUME: the fields' fixed values;
     GUARDS: the field tests the plans hold under; TRAPS: the plans' trap
     conditions (each 1 where the interpreter takes the instruction: the
     guest raises only where one holds); IMAGE: a guest register's
     value as the host holds it; SLOTS ((name . width) ...) and FILES
     (names; a file of one register too): the other state the plans read or write; STATICS ((name .
     value) ...): values the plans and the guards hold besides the fields
     (a guest's static state, AArch32's ITSTATE); SLOT-VALUE (name value)
     -> the sampled value of slot NAME made to agree with them; BYTES: the
     instruction's length, for an ISA of variable length; REGISTERS: the
     GPRs sampled (1 to REGISTERS), for an ISA whose register fields are
     not all fields of its instructions (read through a variable);
     CLOBBERED (names): sampled registers the plans may leave changed (a
     host layer's clobbers: the guest's value there is not covered), not
     compared; DEAD ((slot . mask) ...): bits of slots the plans leave as
     they were though the guest writes them (the fields a variant made under
     a contract leaves out, search.lisp), not compared; CANON: the canonical
     body the instruction's accesses are read from, where it is not
     INSN-CANON's (AArch32's with its static state in: a store behind the IT
     block's test has no address there); EXPRS ((target . expression) ...): each target's expression, in
     the guest's terms, in place of its plan's (a split guest's limbs put together, frontwide.lisp);
     VALUES ((target . expression) ...): a target no place of the state holds (a branch goal's condition,
     frontflow.lisp), its plan's value held to the expression's, in the guest's terms, on the sample"
    (let* ((isa (insn-isa insn))
           (gpr (gpr-file isa nil)) (gname (and gpr (core::rf-name gpr))) (gsym (and gname (symbol-name gname)))
           (gw (if gpr (state-width isa gname) 0))
           (nregs (cond ((null gpr) 0) (registers)
                        ((register-field-names isa) (min (1+ (length (register-field-names isa))) (1- (core::rf-count gpr))))
                        (t (1- (core::rf-count gpr)))))
           (zero (and gpr (core::rf-zero gpr)))
           (fixed-gprs (loop for (target . nil) in plans
                             for x = (and (member (car target) '(:gpr :reg)) (second target))
                             when (integerp x) collect x
                             when (and x (symbolp x) (constantp x) (integerp (symbol-value x)))
                               collect (symbol-value x)))
           (control (find-control isa))
           ;; a sample's pc: a multiple of the instruction size: an explicit
           ;; BYTES, else the control's, else 2 bytes (the smallest unit, for a
           ;; variable-length ISA: the 680x0's)
           (bytes (or bytes (guest-insn-bytes isa) (let ((b (getf control :insn-bytes))) (if (integerp b) b 2))))
           (fields (mapcar #'first (insn-fields insn)))
           ;; plans or guards that read a bit of the word no field names (front.lisp, GUEST-FIELD-WIDTHS):
           ;; the word an argument too, after the fields, its bits that no field and no fixed bit hold drawn
           (word-read (mentions-p (list guards (mapcar #'cdr plans) traps (mapcar #'cdr exprs) (mapcar #'cdr values))
                                  '(insn)))
           (word-free (if word-read
                          (logandc2 (1- (ash 1 (core::isa-width (find-isa isa))))
                                    (reduce #'logior (insn-fields insn)
                                            :key (lambda (f) (ash (1- (ash 1 (third f))) (second f)))
                                            :initial-value (insn-mask insn)))
                          0))
           (args (append (cons 'pc fields) (and word-read '(insn)) (mapcar #'car statics)))
           (jviews (join-views isa))
           (plan-fns (mapcar (lambda (w)
                               (if (eq (caar w) :call)
                                   (constantly :call)
                                   (state-function (if exprs
                                                       (cdr (assoc (car w) exprs :test #'equal))
                                                       (join-view-unfold
                                                        (host-plan-expr (cdr w) host
                                                                        :uncovered '(throw 'uncovered :none) :traps t)
                                                        isa))
                                                   isa args)))
                             plans))
           (writes (if canon (let ((*assume* assume)) (symexec canon)) (guest-writes insn assume)))
           (plan-ranks (core::canon-write-ranks isa (or canon (insn-canon insn)) (mapcar #'car plans)))
           ;; where a plan's static choice is its register's own old value it writes nothing, as in the recompiled
           ;; code (gen.lisp, PLAN-SAME): what another write leaves there stands (LDM with its base in the list)
           (kept-fns (mapcar (lambda (w)
                               (let ((old (and (null exprs) (target-old-leaf (car w)))))
                                 (labels ((kept (p) (case (car p)
                                                      (:leaf (equal (second p) old))
                                                      (:static (list 'if (second p) (kept (third p)) (kept (fourth p)))))))
                                   (and old (eq (cadr w) :static) (state-function (kept (cdr w)) isa args)))))
                             plans))
           (accesses (guest-accesses writes))
           (span-fns (mapcar (lambda (m) (cons (state-function (third m) isa args) (floor (second m) 8))) accesses))
           (address-fields (register-fields-read (mapcar #'third accesses) fields))
           (source-fields (register-fields-read (mapcar #'cdr writes) fields))
           (guard-fn (state-function `(and ,@guards) isa args))
           (value-fns (loop for (target . e) in values collect (cons target (state-function e isa args))))
           (trap-fn (and traps (state-function `(or ,@(mapcar (lambda (tr) `(= ,tr 1)) traps)) isa args)))
           (exc (find-exceptions isa nil))
           ;; a plan that writes the exceptions' place itself (the SPU's stop and halts write the status, where
           ;; an exception is told too): the place is compared as the plan's write, no raise is looked for
           (exc-slot (and exc (guest-slot-of-form isa (core::exct-place exc) slots nil)))
           (exc-read (and exc (not (find-if (lambda (w) (and (eq (car (car w)) :slot) (eq (second (car w)) exc-slot)))
                                            plans))
                          (place-function (core::exct-place exc))))
           (ld (getf control :load-delay))
           (ld-reg (and ld (place-function (getf ld :reg))))
           (ld-val (and ld (place-function (getf ld :value))))
           (mem-spec (core::find-mem isa nil))
           (mem-space (and mem-spec (getf mem-spec :space)))
           (mem-slot (and mem-spec (getf mem-spec :slot)))
           (mem-slot-fn (and mem-slot (symbol-function mem-slot)))
           (addr-bits (or mem-space 32))
           (addr-base (if (and mem-space (< mem-space 20)) #x1000 *verify-base*))
           (pc-bits (state-width isa 'pc))
           (make (symbol-function (find-symbol (concatenate 'string "MAKE-" (symbol-name (core::isa-key isa)))
                                               (symbol-package (core::isa-key isa)))))
           (gpr-set (and gpr (nth-value 1 (state-access isa gname))))
           (ok 0) (applied 0))
      (multiple-value-bind (pc-ref pc-set) (state-access isa 'pc)
        (declare (ignore pc-ref))
        (dotimes (s samples (values ok applied))
          (let* ((pc (let ((r (rnd 16)))
                       (if (< pc-bits 20)
                           (+ #x100 (* bytes (ldb (byte (max 1 (- pc-bits 3)) 0) r)))
                           (+ #x10000 (* bytes r)))))
                 (fv (flet ((draw () (let ((vs (mapcar (lambda (f) (let ((a (assoc (first f) assume)))
                                                                     (if a (cdr a) (rnd (third f)))))
                                                       (insn-fields insn))))
                                       ;; the word, its fields these values, its free bits drawn
                                       (if word-read
                                           (append vs (list (logior (apply #'isa-encode isa (insn-name insn)
                                                                           (loop for f in fields for v in vs
                                                                                 append (list (intern (symbol-name f) :keyword) v)))
                                                                    (logand (rnd (integer-length word-free)) word-free))))
                                           vs))))
                       (let ((vs (draw)))
                         (dotimes (i 256 vs)
                           (when (apply guard-fn nil pc (append vs (mapcar (function cdr) statics))) (return vs))
                           (setq vs (draw))))))
                 (vals (append (cons pc fv) (mapcar #'cdr statics)))
                 (field-reg (lambda (f) (nth (position f fields) fv)))
                 (regs (loop for r from 1 to nregs collect (cons r (rnd gw))))
                 ;; a GPR a plan writes by a constant number, not a field (the C bitcode's call: r254), sampled
                 ;; too, its value from the sample's index and not the random draws: theirs stay as they were
                 (regs (append regs (loop for n in fixed-gprs
                                          unless (or (assoc n regs) (and (null zero) (zerop n)))
                                            collect (cons n (ldb (byte gw 0)
                                                                 (* (+ s 1) (+ n 1) #x9E3779B97F4A7C15))))))
                 (addr-regs (remove 0 (mapcar field-reg address-fields)))
                 (regs (if (< (mod s 8) 6)
                           (mapcar (lambda (r)
                                     (if (member (car r) addr-regs)
                                         (let ((a (+ addr-base (* 8 (ldb (byte 4 0) (cdr r)))
                                                     (if (= (mod s 4) 3) (1+ (ldb (byte 1 4) (cdr r))) 0))))
                                           (cons (car r) (if (> gw 64) (dpb a (byte 32 (- gw 32)) (cdr r)) (ldb (byte gw 0) a))))
                                         r))
                                   regs)
                           regs))
                 (src (sort (remove 0 (remove-duplicates (mapcar field-reg source-fields))) #'<))
                 (regs (if (and (oddp s) (cdr src))
                           (let ((v (cdr (assoc (first src) regs))))
                             (mapcar (lambda (r) (if (= (car r) (second src)) (cons (car r) v) r)) regs))
                           regs))
                 (regs (and gpr (if zero (cons (cons zero 0) regs) (cons (cons 0 (rnd gw)) regs))))
                 (sl (mapcar (lambda (x)
                               (let ((v (if (string= (symbol-name (car x)) "NPC") (+ pc bytes) (rnd (cdr x)))))
                                 (cons (car x) (if slot-value (funcall slot-value (car x) v) v))))
                             slots))
                 (fl (loop for name in files
                           append (let* ((w (state-width isa name)) (f (core::regs-file isa name))
                                         (jzero (loop for (nil lo hi nil) in jviews
                                                      for lz = (core::rf-zero (core::regs-file isa lo))
                                                      when (and lz (or (core::same-name-p hi name)
                                                                       (core::same-name-p lo name)))
                                                        return lz))
                                         (z (or (and *sx-state-view* (core::rf-zero f)) jzero)))
                                    ;; a file of one register (no count): register 0; under *SX-STATE-VIEW* one that
                                    ;; reads 0 (the CDC 6600's B0, DEFREGS :zero) holds 0, as the guest reads it;
                                    ;; and a :join view's high part holds 0 at its low file's :zero register
                                    (loop for r below (or (core::rf-count f) 1)
                                          collect (cons (cons name r) (if (eql r z) 0 (rnd w)))))))
                 ;; every sampled register: ((name . n) . value), names as strings
                 (state (append (and gsym (mapcar (lambda (r) (cons (cons gsym (car r)) (cdr r))) regs))
                                (mapcar (lambda (x) (cons (cons (symbol-name (car x)) 0) (cdr x))) sl)
                                (mapcar (lambda (x) (cons (cons (symbol-name (caar x)) (cdar x)) (cdr x))) fl)))
                 ;; the guest's CPU once its registers are set: a register drawn after it is set in it too
                 (cpu-cell (list nil))
                 (guest-view (lambda (name n)
                               (let ((hit (assoc (cons (symbol-name name) n) state :test #'equal)))
                                 ;; a GPR past the sampled ones (a register of a group, Rd + k: SM53's LDG
                                 ;; and ALD): random, drawn when first read, and the guest's CPU holds it
                                 (when (and gsym (not hit) (string= (symbol-name name) gsym))
                                   (setq hit (cons (cons gsym n) (rnd gw)))
                                   (push hit state)
                                   (when (car cpu-cell) (funcall gpr-set (car cpu-cell) n (cdr hit))))
                                 (unless hit (error "~A ~D is read but not sampled (VERIFY-PLANS's SLOTS, FILES)" name n))
                                 (cdr hit))))
                 (call-entry (find :call plans :key #'caar))
                 (call-info (and call-entry (core:find-call (second (car call-entry)))))
                 (cpu-call (and call-info (funcall make)))
                 (call-res-box (list 0))
                 (host-view (lambda (name n)
                              (if (eq name :call-result)
                                  (car call-res-box)
                                  (let ((v (funcall guest-view name n)))
                                    (if (and gsym (string= (symbol-name name) gsym)) (funcall image v) v)))))
                 (spans (mapcar (lambda (sp) (cons (ldb (byte addr-bits 0) (apply (car sp) guest-view vals)) (cdr sp)))
                                span-fns))
                 (cpu (funcall make)))
            (labels ((read-byte-at (a)
                       (cond (mem-slot-fn (aref (funcall mem-slot-fn cpu) (ldb (byte addr-bits 0) a)))
                             (mem-space (wmem-read 8 (ldb (byte 64 0) a) :le))
                             (t (mem-read 8 a))))
                     (write-byte-at (a b)
                       (cond (mem-slot-fn (setf (aref (funcall mem-slot-fn cpu) (ldb (byte addr-bits 0) a)) b))
                             (mem-space (wmem-write 8 (ldb (byte 64 0) a) b :le))
                             (t (mem-write 8 a b))))
                     (span-bytes ()
                       (mapcar (lambda (sp) (loop for i below (cdr sp) collect (read-byte-at (+ (car sp) i)))) spans))
                     (restore (bytes)
                       (loop for sp in spans for bs in bytes
                             do (loop for b in bs for i from 0 do (write-byte-at (+ (car sp) i) b))))
                     (actual (key)
                       (let ((name (car key)) (n (cdr key)))
                         (if (and gsym (string= name gsym) ld-reg (eql (funcall ld-reg cpu) n))
                             (funcall ld-val cpu)
                             (funcall (state-access isa (intern name :keyword)) cpu n)))))
              (dolist (sp spans)
                (dotimes (i (cdr sp)) (write-byte-at (+ (car sp) i) (rnd 8))))
              (when gpr-set
                (dolist (r regs) (unless (eql (car r) zero) (funcall gpr-set cpu (car r) (cdr r))))
                (dolist (x state) (when (and (string= (caar x) gsym) (not (assoc (cdar x) regs))) (funcall gpr-set cpu (cdar x) (cdr x)))))
              (setf (car cpu-cell) cpu)
              (dolist (x sl) (funcall (nth-value 1 (state-access isa (car x))) cpu 0 (cdr x)))
              (dolist (x fl) (funcall (nth-value 1 (state-access isa (caar x))) cpu (cdar x) (cdr x)))
              (funcall pc-set cpu 0 pc)
              (when cpu-call
                (dolist (sp spans)
                  (dotimes (i (cdr sp))
                    (let ((b (read-byte-at (+ (car sp) i))))
                      (when mem-slot-fn
                        (setf (aref (funcall mem-slot-fn cpu-call) (ldb (byte addr-bits 0) (+ (car sp) i))) b)))))
                (when gpr-set
                  (dolist (r regs) (unless (eql (car r) zero) (funcall gpr-set cpu-call (car r) (cdr r))))
                  (dolist (x state) (when (and (string= (caar x) gsym) (not (assoc (cdar x) regs))) (funcall gpr-set cpu-call (cdar x) (cdr x)))))
                (dolist (x sl) (funcall (nth-value 1 (state-access isa (car x))) cpu-call 0 (cdr x)))
                (dolist (x fl) (funcall (nth-value 1 (state-access isa (caar x))) cpu-call (cdar x) (cdr x)))
                (funcall pc-set cpu-call 0 pc))
              ;; the plans first: a load reads the bytes before a store of the guest's moves them
              (let* ((core:*host-tsc-value* (rnd 64))
                     (*verify-space-read*
                       (and mem-slot-fn
                            (lambda (w a sp)
                              (declare (ignore sp))
                              (let ((v 0))
                                (dotimes (i (floor w 8) v)
                                  (setq v (logior v (ash (read-byte-at (+ a i)) (* 8 i)))))))))
                     (*verify-space-write*
                       (and mem-slot-fn
                            (lambda (w a v sp)
                              (declare (ignore sp))
                              (dotimes (i (floor w 8) nil)
                                (write-byte-at (+ a i) (ldb (byte 8 (* 8 i)) v))))))
                     (*host-trapped* nil)
                     (call-args (and call-info
                                     (loop for w in plans for fn in plan-fns
                                           when (eq (caar w) :call-arg)
                                             collect (ldb (byte (fourth (car w)) 0) (apply fn host-view vals)))))
                     (call-blocked nil)
                     (results (loop for w in plans for fn in plan-fns
                                    collect (cond ((member (caar w) '(:store :sstore)) :store)
                                                  ((eq (caar w) :call)
                                                   (let ((r (apply (symbol-function (core:call-name call-info))
                                                                   cpu-call call-args)))
                                                     (when (core:call-result-bits call-info)
                                                       (setf (car call-res-box)
                                                             (ldb (byte (core:call-result-bits call-info) 0) r)))
                                                     (let ((em (core:call-exit-mask call-info)))
                                                       (when em
                                                         (let ((sref (call-slot-reader isa (first em))))
                                                           (when sref
                                                             (setq call-blocked
                                                                   (/= (logand (funcall sref cpu-call) (second em)) 0))))))
                                                     :call))
                                                  ((eq (caar w) :call-arg)
                                                   (ldb (byte (fourth (car w)) 0) (apply fn host-view vals)))
                                                  (t (apply fn host-view vals)))))
                     (trapped *host-trapped*))
                (when (and (not (member :none results)) (apply guard-fn host-view vals))
                  (incf applied)
                  (let ((before (span-bytes)) (exc0 (and exc-read (funcall exc-read cpu))))
                    (funcall (insn-fn insn) cpu
                             (if word-read
                                 (car (last fv))
                                 (apply #'isa-encode isa (insn-name insn)
                                        (loop for f in fields for v in fv
                                              append (list (intern (symbol-name f) :keyword) v)))))
                    (let ((raised (and exc-read
                                       (not (eql (funcall exc-read cpu)
                                                 (if cpu-call (funcall exc-read cpu-call) exc0)))))
                          (trap (and trap-fn (apply trap-fn host-view vals) t)))
                      ;; under *SX-STATE-VIEW*, a trap condition holds: the interpreter runs the instruction,
                      ;; whatever it does (it raises, or keeps a rare path's state, symexec.lisp's
                      ;; *SX-RARE-TRAPS*); none holds: the guest must not raise, and the plans must do what it
                      ;; does. Else a trap wherever the guest raises; where one holds and it raises nothing
                      ;; (x86's own trap conditions, X86-TRAP-EXTEND), the interpreter's result is the guest's
                      (cond ((and trap (not raised)) (incf ok))
                            ((if *sx-state-view* trap (not (eq raised trap)))
                             (when *sx-state-view* (incf ok)))
                            ;; raised: under the view with no trap condition (a miss), else with one
                            (raised (unless *sx-state-view* (incf ok)))
                            (t
                             (let ((want (span-bytes)) (good (not trapped)) (expect nil) (stored nil))
                               (flet ((set-expect (k val rk)
                                        (let ((prev (assoc k expect :test #'equal)))
                                          (cond ((null prev) (push (list* k val rk) expect))
                                                ((>= rk (cddr prev)) (setf (car (cdr prev)) val (cdr (cdr prev)) rk))))))
                               (loop for (target . nil) in plans for v in results for fn in plan-fns for rk in plan-ranks
                                     for kept in kept-fns
                                     do (cond ((and kept (apply kept host-view vals)))
                                              ((member (car target) '(:store :sstore))
                                               ;; the stores one after another, from the memory the instruction
                                               ;; found: together they leave the guest's bytes (below)
                                               (let ((*host-trapped* nil))
                                                 (unless stored (restore before) (setq stored t))
                                                 (when (or (eq (apply fn host-view vals) :none) *host-trapped*)
                                                   (setq good nil))))
                                              ((member (car target) '(:call :call-arg)))
                                              ;; a value no place holds: the guest's expression's, on the sample
                                              ((assoc target value-fns :test #'equal)
                                               (unless (= (ldb (byte (target-width isa target) 0) v)
                                                          (ldb (byte (target-width isa target) 0)
                                                               (apply (cdr (assoc target value-fns :test #'equal))
                                                                      guest-view vals)))
                                                 (setq good nil)))
                                              ((and call-blocked (not (eq (car target) :slot))))
                                              ((eq (car target) :field)
                                               ;; a field of a slot: put in the slot's expected value
                                               (let* ((k (cons (symbol-name (second target)) 0))
                                                      (e (or (assoc k expect :test #'equal)
                                                             (let ((e (list* k (cdr (assoc k state :test #'equal)) rk)))
                                                               (push e expect) e))))
                                                 (setf (car (cdr e)) (dpb v (byte (fourth target) (third target)) (cadr e)))))
                                              (t
                                               (let ((jview (and (eq (car target) :rf)
                                                                 (find (second target) jviews
                                                                       :key #'first :test #'core::same-name-p))))
                                                 (if jview
                                                     (destructuring-bind (view lo hi lw) jview
                                                       (let* ((vw (state-width isa view))
                                                              (idx (target-eval-index target fields fv))
                                                              (lo-zero (core::rf-zero (core::regs-file isa lo)))
                                                              (hi-zero (or (core::rf-zero (core::regs-file isa hi))
                                                                           lo-zero)))
                                                         (set-expect (cons (symbol-name lo) idx)
                                                                     (if (eql idx lo-zero) 0 (ldb (byte lw 0) v)) rk)
                                                         (set-expect (cons (symbol-name hi) idx)
                                                                     (if (eql idx hi-zero) 0 (ldb (byte (- vw lw) lw) v)) rk)))
                                                     (set-expect (target-key isa target fields fv)
                                                                 (ldb (byte (if (member (car target) '(:gpr :reg))
                                                                                (max 64 gw)
                                                                                (target-width isa target))
                                                                            0)
                                                                      v)
                                                                 rk)))))))
                               (when (and stored (not (equal (span-bytes) want))) (setq good nil))
                               (when (and call-info cpu-call)
                                 (dolist (sl-name (core:call-writes-slots call-info))
                                   (let ((sref (call-slot-reader isa sl-name)))
                                     (when sref
                                       (unless (equalp (funcall sref cpu) (funcall sref cpu-call))
                                         (setq good nil)))))
                                 ;; Compare declared written register files between guest and host-called CPUs,
                                 ;; skipping target indices already checked via EXPECT below.
                                 (dolist (rf-name (core:call-writes-regs call-info))
                                   (let ((rf (core::regs-file isa rf-name nil)))
                                     (when (and rf (not (core::rf-view-p rf)))
                                       (let ((rref (state-access isa rf-name)))
                                         (dotimes (i (or (core::rf-count rf) 1))
                                           (unless (or (assoc (cons (symbol-name rf-name) i) expect :test #'equal)
                                                       (equalp (funcall rref cpu i) (funcall rref cpu-call i)))
                                             (setq good nil))))))))
                               (dolist (e expect)
                                 (unless (assoc (car e) state :test #'equal)
                                   (if (and gsym (string= (car (car e)) gsym))
                                       ;; An implicit GPR (BL writes X30) starts at 0.
                                       (push (cons (car e) 0) state)
                                       (error "~A writes ~A ~D, which the samples do not hold (VERIFY-PLANS's SLOTS, FILES)"
                                              (insn-name insn) (car (car e)) (cdr (car e))))))
                               (dolist (x state)
                                 (let* ((e (assoc (car x) expect :test #'equal))
                                        (dm (cdr (assoc (car (car x)) dead
                                                        :test (lambda (a b) (string= a (symbol-name b))))))
                                        (got (if dm (logand (actual (car x)) (lognot dm)) (actual (car x))))
                                        (ev (and e (if dm (logand (cadr e) (lognot dm)) (cadr e))))
                                        (x (if dm (cons (car x) (logand (cdr x) (lognot dm))) x)))
                                   (unless (if (and (not e)
                                                    (or (member (car (car x)) clobbered
                                                                :test (lambda (a b) (string= a (symbol-name b))))
                                                        (and call-info cpu-call
                                                             (or (member (car (car x)) (core:call-writes-slots call-info)
                                                                         :test (lambda (a b) (string= a (symbol-name b))))
                                                                 (member (car (car x)) (core:call-writes-regs call-info)
                                                                         :test (lambda (a b) (string= a (symbol-name b))))))))
                                               t
                                               (if e
                                               (= (if (and gsym (string= (car (car x)) gsym))
                                                      (ldb (byte (max 64 gw) 0) (funcall image got))
                                                      got)
                                                  ev)
                                               (= got (cdr x))))
                                     (setq good nil))))
                               (when good (incf ok)))))))))))))))

  (defun target-eval-index (target fields fv)
    "evaluate TARGET's register index expression under FIELDS/FV (0 when none)"
    (let ((expr (ecase (car target)
                  ((:gpr :reg :fpr) (second target))
                  (:rf (if (cddr target) (third target) 0))
                  (:slot 0))))
      (if (integerp expr)
          expr
          (eval `(let ,(mapcar #'list fields fv) (declare (ignorable ,@fields)) ,expr)))))

  (defun target-key (isa target fields fv)
    "the sampled register ((name . n), the name a string) TARGET names, for
     field values FV of FIELDS"
    (let ((idx (target-eval-index target fields fv)))
      (ecase (car target)
        ((:gpr :reg) (cons (symbol-name (core::rf-name (gpr-file isa))) idx))
        (:fpr (cons "FPR" idx))
        (:rf (cons (symbol-name (second target)) idx))
        (:slot (cons (symbol-name (second target)) 0))))))
