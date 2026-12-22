;;;; autopair.lisp - a pair's plans with no list: every instruction of a DEFINSN guest, searched, sampled and proved.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A recompiler takes a guest instruction natively when a plan of it on the host's tiles exists and is
;;;; proved. A pair file used to name the instructions to search (a hand list, a64x86.lisp's groups):
;;;; the search of the whole ISA did not end, because one instruction's search could fill ctil's cons
;;;; container and stop the map. Here no list is written:
;;;;
;;;;   1. the search (GUEST-SEARCH, the :cover strategy) takes every instruction of the guest, each in a
;;;;      worker of its own (WORKER-MAP :failed, src/core/worker.lisp) with an effort budget, a count
;;;;      of its steps (*AUTO-PAIR-BUDGET*: symexec forms, SIMPs, static splits, cover nodes; WITH-EFFORT), so what it cuts is the same on
;;;;      every machine: an instruction whose search fills a container, fails, or passes the budget is
;;;;      refused with that reason, and the others go on. The clock only stops a search that would not
;;;;      end (*AUTO-PAIR-LIMIT*): the whole run then fails;
;;;;   2. each variant of a plan is checked on samples (VERIFY-GUEST-VARIANT) and proved by SAT
;;;;      (PROVE-GUEST-VARIANT), again each instruction in a worker with a limit;
;;;;   3. only the variants that hold on every sample and are proved are kept. An instruction with none
;;;;      left runs in the interpreter, called from its block; its reason is kept.
;;;;
;;;; The result is the pair's plans and a refusal per instruction with no plan: (name reason). A pair
;;;; then needs no file of its own in isel: DEFINE-AUTO-PAIR gives the plans' variable, function, dump
;;;; (cut into parts that search at once: cmake/pairplans.cmake) and the coverage report. The guest needs
;;;; DEFINSN semantics (and its DEFCONTROL); the host an isel table (ISEL-HOST).

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(guest-plans auto-pair-plans auto-pair-refusals define-auto-pair print-auto-pair auto-pair-trivial-p
            auto-pair-plans-for auto-pair-search auto-pair-tilings-of
            print-auto-pair-tilings print-auto-pair-proofs))

  (defvar *auto-pairs* nil
    "((guest host plans-function name refusals-function) ...): each auto pair the build declares
     (DEFINE-AUTO-PAIR), NAME its name (\"spux86\"), for a recompiler's glue to find its plans and refusals by
     the guest ISA and the host key (AUTO-PAIR-PLANS-FOR, AUTO-PAIR-REFUSALS), and for recplans.lisp to ask
     those of the machine's recompiler")

  (defvar *auto-pair-options* nil
    "((guest host strategy limit narrow-scalar) ...): search options declared by DEFINE-AUTO-PAIR")

  (defun auto-pair-plans-for (guest host)
    "the plans ((name variant ...) ...) of the auto pair of GUEST (an ISA) on HOST (an ISEL-HOST key) that the
     build declares, nil when it declares none"
    (let ((e (find-if (lambda (x) (and (eq (first x) guest) (eq (second x) host))) *auto-pairs*)))
      (and e (funcall (third e)))))

  (defun auto-pair-refusals (guest host)
    "the refusals ((name reason) ...) of that auto pair, nil when the build declares none: an instruction with
     plans among them has cases the plans do not cover (\"partial: \", GUEST-PLANS)"
    (let ((e (find-if (lambda (x) (and (eq (first x) guest) (eq (second x) host))) *auto-pairs*)))
      (and e (fifth e) (funcall (fifth e)))))

  (defun auto-pair-search (guest host &key names (strategy nil strategy-p) (part 0) (parts 1) drop-flags)
    "GUEST-SEARCH of GUEST on HOST (an ISEL-HOST key) using GUEST's seeds and any strategy and NARROW-SCALAR
     declared by DEFINE-AUTO-PAIR (default :cover, nil)"
    (let* ((opt (find-if (lambda (x) (and (eq (first x) guest) (eq (second x) host))) *auto-pair-options*))
           (strat (if strategy-p strategy (or (third opt) :cover))))
      (guest-search guest (isel-host host) :names names :strategy strat :drop-flags drop-flags
                    :seeds (guest-seeds guest) :narrow-scalar (fifth opt) :part part :parts parts)))

  (defun auto-pair-tilings-of (guest host &optional names)
    "the auto pair's plans for GUEST on HOST, or with NAMES the plans of those instructions alone through the
     build's search cache (PAIR-SEARCH)"
    (if names
        (pair-search (format nil "~(~A~) -> ~(~A~):~{ ~(~A~)~}" (core::isa-key guest) host names)
                     (lambda () (auto-pair-search guest host :names names)))
        (auto-pair-plans-for guest host)))

  (defun print-auto-pair-tilings (guest host &key (samples 0) names)
    "PRINT-GUEST-TILINGS of GUEST on HOST from AUTO-PAIR-TILINGS-OF (listing every instruction when NAMES is
     nil, so those with no plan show as not native)"
    (let ((tilings (if names
                       (auto-pair-tilings-of guest host names)
                       (let ((plans (auto-pair-plans-for guest host)))
                         (loop for i in (isa-insn-list guest)
                               collect (or (assoc (insn-name i) plans) (list (insn-name i))))))))
      (print-guest-tilings guest (isel-host host) tilings :samples samples)))

  (defun print-auto-pair-proofs (title guest host &key names)
    "PRINT-GUEST-PROOFS of GUEST on HOST under TITLE from AUTO-PAIR-TILINGS-OF"
    (print-guest-proofs title guest (isel-host host) (auto-pair-tilings-of guest host names)))

  (defvar *auto-pair-budget* 40000000
    "the steps (core's EFFORT-CHECK) one instruction's search may take in GUEST-PLANS (WITH-EFFORT): past
     it the instruction is refused, the same on every machine and at every load, and a search refused so
     may run again with a larger budget. Measured on A64 -> x86-64 (819 searches): the median takes 1248
     steps; the heaviest that end take 30545589 (SUBS of an extended register, 32 bits) and 23956122 (the
     same, 64 bits); CRC32 and CRC32C take past 50000000, and are cut. A worker's earlier items change an
     instruction's steps by about a tenth (GUEST-SEARCH :fresh), so no search is near the budget. About
     70000 steps a second: the heaviest search that ends takes some 400 s")

  (defvar *auto-pair-limit* *auto-pair-default-limit*
    "the seconds by the clock one instruction's search, or its checks and proofs, may take in GUEST-PLANS:
     a safety stop that fails the run. A pair can declare its own (DEFINE-AUTO-PAIR's :limit)")

  (defvar *auto-pair-samples* 8 "the samples each variant is checked on in GUEST-PLANS")

  (defun auto-pair-reason (name message)
    "fail the run if the clock stopped NAME, else shorten the worker's MESSAGE to the container or error's
     text without its file, line and form"
    (cond ((search "container is full" message)
           (let* ((at (search "the " message))
                  (end (and at (search " container is full" message :start2 at))))
             (if (and at end)
                 (format nil "~A container is full (its search or proof)" (subseq message at end))
                 "a container of ctil is full (its search or proof)")))
          ((search "the item ran past its time limit of " message)
           (error "isel: ~(~A~): the search ran past ~D s on this machine" name *auto-pair-limit*))
          (t
           ;; "<file>:<line>: text: (FORM ...)": the text alone
           (let* ((s (let ((k (search ".lisp:" message)))
                       (if k
                           (let ((c (position #\: message :start (+ k 6))))
                             (if c (string-left-trim " " (subseq message (1+ c))) message))
                           message)))
                  (form (search ": (" s)))
             (let ((s (if form (subseq s 0 form) s)))
               (if (> (length s) 120) (subseq s 0 120) s))))))

  (defun auto-pair-guard-unsat-p (isa name guards &key slots)
    "true when GUARDS (non-seed, non-contract guards) of ISA instruction NAME are unsatisfiable by SAT"
    (let ((g (strip-contract-guards (remove-if #'seed-guard-p guards))))
      (and g
           (let ((insn (find-insn isa name)))
             (eq (car (prove-same 0 1
                                  :fields (guest-field-widths isa insn)
                                  :slots (or slots (guest-slots isa))
                                  :assume `(and ,@g)
                                  :isa isa
                                  :reg-width (target-width isa '(:gpr nil))))
                 :proved)))))

  (defvar *auto-pair-sample-proved* nil
    "when non-nil, still run random interpreter sampling on variants that SAT already proved")

  (defun auto-pair-variant (isa host name variant &key slots files extra-readers fpr-compat addr-slots)
    "VARIANT of ISA instruction NAME on HOST proved by SAT (and sampled when not proved or
     *AUTO-PAIR-SAMPLE-PROVED* is set) -> (values nil unsampled-p trusts) when it holds, else (values reason nil)"
    (let ((r (prove-guest-variant isa host name variant
                                  :slots slots :files files :extra-readers extra-readers
                                  :fpr-compat fpr-compat :addr-slots addr-slots)))
      (if (and (eq (car r) :proved) (not *auto-pair-sample-proved*))
          (values nil nil (proof-trusts r))
          (multiple-value-bind (ok n)
              (let ((*seed* (guest-sample-seed name)))
                ;; the samples run the guest's interpreter, whose console (an HLE build's gaps) is no report
                (let ((sr nil))
                  (with-output-to-string (*standard-output*)
                    (setq sr (multiple-value-list (verify-guest-variant isa host name variant *auto-pair-samples*
                                                                        :slots slots :files files
                                                                        :extra-readers extra-readers
                                                                        :addr-slots addr-slots))))
                  (values-list sr)))
            (cond ((< ok n)
                   (values (format nil "a sample disagrees (~D of ~D hold)" ok n) nil))
                  ((and (> *auto-pair-samples* 0) (zerop n)
                        (auto-pair-guard-unsat-p isa name (second variant) :slots slots))
                   (values "unsatisfiable guard" nil))
                  ((eq (car r) :proved)
                   (values nil (and (> *auto-pair-samples* 0) (zerop n)) (proof-trusts r)))
                  (t
                   (values (format nil "not proved: ~(~A~)~@[ (~A)~]" (car r)
                                   (let ((why (second r))) (and (stringp why) (if (> (length why) 80) (subseq why 0 80) why))))
                           nil)))))))

  (defun auto-pair-check (isa host entry &key slots files extra-readers fpr-compat addr-slots)
    "ENTRY (name variant ...) with its variants checked and proved -> (name kept dropped-reasons unsampled-p trusts)"
    (destructuring-bind (name . variants) entry
      (let ((*prove-write-memo* (make-hash-table :test 'equal))
            (kept nil) (why nil) (unsampled nil) (trusts nil))
        (dolist (v variants)
          (multiple-value-bind (r uns given)
              (auto-pair-variant isa host name v :slots slots :files files
                                 :extra-readers extra-readers :fpr-compat fpr-compat
                                 :addr-slots addr-slots)
            (when uns (setq unsampled t))
            (dolist (x given) (pushnew x trusts :test #'string=))
            (if r (push r why) (push v kept))))
        (list name (nreverse kept) (nreverse why) unsampled (nreverse trusts)))))

  (defun auto-pair-trivial-p (variant)
    "does VARIANT (cost guards writes assume) write nothing? The variant of a case whose destination is a
     zero register (RISC-V's x0, A64's XZR, MIPS's r0) is so: correct, of cost 0, but no plan of the
     instruction's work. An instruction with only such variants left, and a case dropped, has no plan:
     GUEST-PLANS gives it a refusal \"trivial: \" (an instruction with no write in any case, a fence,
     has none dropped)"
    (null (third variant)))

  (defun guest-plans (isa host &key names (part 0) (parts 1) (seeds (guest-seeds isa)) (strategy :cover)
                                    (limit *auto-pair-limit*) slots files extra-readers fpr-compat addr-slots
                                    narrow-scalar)
    "the plans of ISA's instructions on HOST (an isel table), every one of them (or of NAMES), the PART-th of
     PARTS (hashed deterministically by instruction name modulo PARTS), SEEDS GUEST-FRONT's (the fields of a mode
     slot planned at one value each, front.lisp; the guest's, GUEST-SEEDS: seeds.lisp), STRATEGY GUEST-SEARCH's
     (:cover, or :best: each case's cheapest proved plan of the cover, the e-graph and enumeration, search.lisp's
     BEST-SEARCH-VARIANTS), LIMIT the clock's stop of each instruction (*AUTO-PAIR-LIMIT*'s), NARROW-SCALAR
     GUEST-SEARCH's (an instruction that touches none of the guest's state wider than 64 bits covered with the
     tiles of the pair without that state): -> (values plans refusals), PLANS
     ((name variant ...) ...) in the ISA's order, the instructions with a proved variant; REFUSALS
     ((name reason) ...) the others, and the instructions some of whose variants (or cases the cover has
     no plan for) were dropped, with the first reason (a partial plan: the dropped guards run in the
     interpreter; \"trivial: \" when each variant kept writes nothing, AUTO-PAIR-TRIVIAL-P), and a \"warning: \"
     of a whole plan: that no sample applied, or what its proof trusts (TRUST-NOTE)"
    (when (isel-superopt-enabled-p) (ensure-inferred-rules))
    (let* ((*auto-pair-limit* limit)
           ;; a trap on what an instruction reads is a guard, not a refusal: the plan writes the conditions,
           ;; (:trap), and the recompiler leaves the instruction to the interpreter where they hold
           ;; (front.lisp, *TRAP-GUESTS*; docs/norm.md, "Trap conditions in isel")
           (*trap-guests* (adjoin isa *trap-guests*))
           (todo (insn-part-names isa part parts names))
           (combined
             (guest-search isa host :names todo :why t :seeds seeds :strategy strategy
                           :slots slots :files files :extra-readers extra-readers
                           :fpr-compat fpr-compat :addr-slots addr-slots :narrow-scalar narrow-scalar
                           :limit *auto-pair-limit* :budget *auto-pair-budget*
                           :failed (lambda (name message) (list nil (list name (auto-pair-reason name message))))
                           ;; an instruction's (plans . refusals), kept in the search cache as its worker has them
                           :post-fn (lambda (insn fe)
                                      (keep-plans
                                       (insn-name insn)
                                       (if (eq (second fe) :refused)
                                           (list nil (list (first fe) (third fe)))
                                           (let* ((uncov (and (eq (second fe) :uncovered) (third fe)))
                                                  (e (if uncov (cons (first fe) (cdddr fe)) fe))
                                                  (r (with-effort (*auto-pair-budget*)
                                                       (auto-pair-check isa host e :slots slots :files files
                                                                        :extra-readers extra-readers :fpr-compat fpr-compat
                                                                        :addr-slots addr-slots))))
                                             (destructuring-bind (name kept why unsampled &optional trusts)
                                                 (if (eq r :past-budget)
                                                     (list (first e) nil (list (format nil "past the effort budget of ~D check steps" *auto-pair-budget*)) nil)
                                                     r)
                                               (let ((why (if uncov (append why (list uncov)) why)))
                                                 (cons (and kept (list (cons name kept)))
                                                       (append (and why (list (list name (refusal-reason why kept #'auto-pair-trivial-p))))
                                                               (and kept unsampled (list (list name "warning: proved, 0 samples applied")))
                                                               (and kept (trust-note name trusts)))))))))))))
      (flet ((at (e) (position (first e) todo)))
        (values (sort (loop for c in combined append (car c)) #'< :key #'at)
                (sort (loop for c in combined append (cdr c)) #'< :key #'at)))))

  (defun auto-pair-plans (what isa host &key (part 0) (parts 1) names (seeds (guest-seeds isa)) (strategy :cover)
                                            (limit *auto-pair-limit*) (cache-file nil cache-file-p)
                                            slots files extra-readers fpr-compat addr-slots narrow-scalar)
    "GUEST-PLANS of ISA on HOST (of NAMES, or every instruction) with STRATEGY, LIMIT and NARROW-SCALAR, from
     the build's search cache under WHAT (and the part) when it has them (PAIR-SEARCH): (plans . refusals).
     Each instruction has its own limit, not the pair's"
    (let* ((one (auto-pair-what what :strategy strategy :limit limit :addr-slots addr-slots
                                     :narrow-scalar narrow-scalar))
           (what (if (= parts 1) one (format nil "~A, part ~D of ~D" one (1+ part) parts)))
           (file (if cache-file-p cache-file (search-cache-file what)))
           (kept (and file (%cache-read file)))
           (dir (%setting "search-cache")))
      (if kept
          (search-cache-plans kept)
          ;; each instruction kept apart too, under what ctil read but the other instructions' forms: an
          ;; edit of one searches that one again (KEYED-PLANS, INSN-FORM-TAG)
          (let ((r (keyed-plans (insn-part-names isa part parts names)
                                (lambda (n) (and file dir (string/= dir "")
                                                 (format nil "~A/~A.lisp" dir (%form-digest (stoke-count-name one) (insn-form-tag isa n)))))
                                (lambda (todo)
                                  (multiple-value-call #'cons
                                    (guest-plans isa host :names todo :seeds seeds :strategy strategy :limit limit
                                                 :slots slots :files files :extra-readers extra-readers
                                                 :fpr-compat fpr-compat :addr-slots addr-slots
                                                 :narrow-scalar narrow-scalar))))))
            (when file
              (let ((text (search-cache-text r)))
                (unless (same-plans-p (search-cache-plans text) r)
                  (error "isel: the ~A plans do not read back as they print: the search cache cannot keep them" what))
                (%cache-write file text)))
            r))))

  (defun print-auto-pair (title isa plans refusals &key (part 0) (parts 1))
    "the coverage of PLANS and REFUSALS (AUTO-PAIR-PLANS's) of ISA: the counts, then each refusal by its reason.
     Of the PART-th of PARTS (GUEST-PLANS's), the count is out of that part's instructions, and ISA's
     total follows: \"108 of 209 instructions (835 in all)\", not \"108 of 835\""
    (let* ((all (length (isa-insn-list isa)))
           (total (if (= parts 1)
                      all
                      (count-if (lambda (i) (insn-in-part-p i part parts)) (isa-insn-list isa))))
           (partial (count-if (lambda (r) (eql 0 (search "partial: " (second r)))) refusals))
           (trivial (loop for r in refusals when (eql 0 (search "trivial: " (second r))) collect (first r)))
           (real (remove-if (lambda (p) (member (first p) trivial)) plans))
           (warned (count-if (lambda (r) (eql 0 (search "warning: " (second r)))) refusals)))
      ;; an instruction whose only plans write nothing (AUTO-PAIR-TRIVIAL-P) is counted apart, not as planned
      (format t "~A: ~D of ~D instructions~:[~*~; (~D in all)~] with a proved plan (~D variants), ~D of them partial; ~
                 ~D with only plans that write nothing (~D variants); ~D refused~@[; ~A~]~%"
              title (length real) total (/= parts 1) all (reduce #'+ real :key (lambda (p) (length (cdr p))))
              partial (length trivial) (- (reduce #'+ plans :key (lambda (p) (length (cdr p))))
                                          (reduce #'+ real :key (lambda (p) (length (cdr p)))))
              (- (length refusals) partial (length trivial) warned) (trust-summary refusals))
      (let ((reasons nil))
        (dolist (r refusals)
          (let ((e (assoc (second r) reasons :test #'string=)))
            (if e (push (first r) (cdr e)) (push (list (second r) (first r)) reasons))))
        (dolist (e (sort reasons #'> :key (lambda (e) (length (cdr e)))))
          (format t "  ~D ~A:~{ ~(~A~)~}~%" (length (cdr e)) (car e) (reverse (cdr e)))))))

  (defmacro define-auto-pair (name &key guest guests host var (parts 1) (strategy :cover) limit
                                       slots files extra-readers fpr-compat addr-slots narrow-scalar)
    "pair NAME (the build's name, \"a64x86\"): GUEST (an ISA, or GUESTS for a multi-ISA guest state) on
     HOST (an ISEL-HOST key) with no list, its mode fields planned at one value each (GUEST-SEEDS, seeds.lisp),
     searched with STRATEGY (GUEST-PLANS's: :cover, or :best), each instruction stopped by the clock at LIMIT
     seconds (*AUTO-PAIR-LIMIT* without it), its scalar instructions with the narrower tiles where
     NARROW-SCALAR (GUEST-SEARCH's). VAR holds (plans . refusals) once known: the build's plans files (PARTS
     of them, searched at once, DEFINE-PAIR-PLANS) append to it, else the first call of (NAME-PLANS) searches.
     Defines NAME-PLANS (the recompiler's plans), NAME-REFUSALS and DUMP-NAME-PLANS"
    (let ((plans (intern (format nil "~:@(~A~)-PLANS" name)))
          (refusals (intern (format nil "~:@(~A~)-REFUSALS" name)))
          (dump (intern (format nil "DUMP-~:@(~A~)-PLANS" name)))
          (multi (not (null guests)))
          (isa-list (or guests (list guest)))
          (what (format nil "~(~A~) -> ~(~A~), every instruction" guest host)))
      `(progn
         (defvar ,var nil ,(format nil "the ~A plans and refusals of this build: (plans . refusals)" name))
         (defun ,plans ()
           ,(format nil "the ~A recompiler's plans: every ~(~A~) instruction searched, checked and proved" name guest)
           (car (or ,var
                    ;; a build without the guest (a pair file every model of its ISA loads): no plans
                    (and (not (some (lambda (g) (gethash g core::*isas*)) ',isa-list))
                         (setq ,var (cons nil nil)))
                    (setq ,var
                          ,(if multi
                               `(let ((pls nil) (refs nil))
                                  (dotimes (k ,parts)
                                    (dolist (g ',isa-list)
                                      (when (gethash g core::*isas*)
                                        (let* ((w (format nil "~(~A~) -> ~(~A~), every instruction" g ,host))
                                               (r (auto-pair-plans w g (isel-host ,host)
                                                                   :part k :parts ,parts :strategy ,strategy
                                                                   :limit (or ,limit *auto-pair-limit*)
                                                                   :slots ,slots :files ,files
                                                                   :extra-readers ,extra-readers
                                                                   :fpr-compat ,fpr-compat
                                                                   :addr-slots ,addr-slots
                                                                   :narrow-scalar ,narrow-scalar)))
                                          (dolist (e (car r)) (push (list* (first e) g (cdr e)) pls))
                                          (dolist (e (cdr r)) (push (list (first e) g (second e)) refs))))))
                                  (cons (sort-multi-plans-by-insn ',isa-list pls)
                                        (sort-multi-plans-by-insn ',isa-list refs)))
                               `(let ((all (loop for k from 0 below ,parts
                                                 collect (auto-pair-plans ,what ',guest (isel-host ,host)
                                                                          :part k :parts ,parts :strategy ,strategy
                                                                          :limit (or ,limit *auto-pair-limit*)
                                                                          :slots ,slots :files ,files
                                                                          :extra-readers ,extra-readers
                                                                          :fpr-compat ,fpr-compat
                                                                          :addr-slots ,addr-slots
                                                                          :narrow-scalar ,narrow-scalar))))
                                  (cons (sort-plans-by-insn ',guest (loop for a in all append (car a)))
                                        (sort-plans-by-insn ',guest (loop for a in all append (cdr a))))))))))
         (defun ,refusals () (,plans) (cdr ,var))
         (eval-when (:compile-toplevel :load-toplevel :execute)
           ,@(if multi
                 (loop for g in isa-list
                       append `((setq *auto-pairs*
                                      (cons (list ',g ,host
                                                  (lambda ()
                                                    (loop for x in (,plans)
                                                          when (eq (second x) ',g)
                                                            collect (cons (first x) (cddr x))))
                                                  ,name
                                                  (lambda ()
                                                    (loop for x in (,refusals)
                                                          when (eq (second x) ',g)
                                                            collect (cons (first x) (cddr x)))))
                                            (remove-if (lambda (x) (and (eq (first x) ',g) (eq (second x) ,host)))
                                                       *auto-pairs*)))
                                (setq *auto-pair-options*
                                      (cons (list ',g ,host ,strategy ,limit ,narrow-scalar)
                                            (remove-if (lambda (x) (and (eq (first x) ',g) (eq (second x) ,host)))
                                                       *auto-pair-options*)))))
                 `((setq *auto-pairs* (cons (list ',guest ,host ',plans ,name ',refusals)
                                            (remove-if (lambda (x) (and (eq (first x) ',guest) (eq (second x) ,host)))
                                                       *auto-pairs*)))
                   (setq *auto-pair-options*
                         (cons (list ',guest ,host ,strategy ,limit ,narrow-scalar)
                               (remove-if (lambda (x) (and (eq (first x) ',guest) (eq (second x) ,host)))
                                          *auto-pair-options*))))))
         (defun ,dump (&optional (part 0) (parts 1))
           ,(format nil "print part PART of PARTS of the ~A plans as a file that adds them to ~A" name var)
           (let ((r ,(if multi
                         `(let ((pls nil) (refs nil))
                            (dolist (g ',isa-list)
                              (when (gethash g core::*isas*)
                                (let* ((w (format nil "~(~A~) -> ~(~A~), every instruction" g ,host))
                                       (one (auto-pair-plans w g (isel-host ,host) :part part :parts parts :strategy ,strategy
                                                             :limit (or ,limit *auto-pair-limit*) :slots ,slots :files ,files
                                                             :extra-readers ,extra-readers :fpr-compat ,fpr-compat
                                                             :addr-slots ,addr-slots :narrow-scalar ,narrow-scalar)))
                                  (dolist (e (car one)) (push (list* (first e) g (cdr e)) pls))
                                  (dolist (e (cdr one)) (push (list (first e) g (second e)) refs)))))
                            (cons (nreverse pls) (nreverse refs)))
                         `(if (gethash ',guest core::*isas*)
                              (auto-pair-plans ,what ',guest (isel-host ,host) :part part :parts parts :strategy ,strategy
                                               :limit (or ,limit *auto-pair-limit*) :slots ,slots :files ,files
                                               :extra-readers ,extra-readers :fpr-compat ,fpr-compat
                                               :addr-slots ,addr-slots :narrow-scalar ,narrow-scalar)
                              (cons nil nil))))
                 (*print-pretty* nil))
             (format t ";;;; ~(~A~)pl~D.lisp - the ~A plans of this build, part ~D of ~D (cmake/isplans.cmake). GENERATED.~%"
                     ,name part ,name (1+ part) parts)
             (format t "(in-package :isel)~%")
             (let ((*package* (find-package :keyword)) (*print-circle* t))
               (format t "(let ((p '")
               (prin1 r)
               (format t ")) (setq ~S (cons (append (car ~S) (car p)) (append (cdr ~S) (cdr p)))))~%"
                       ',var ',var ',var)
               (when (and (eq ,host :x86) (fboundp 'x86-plan-tiles))
                 (format t "(setq isel::*x86-plan-tiles* (nconc '")
                 (prin1 (x86-plan-tiles (loop for x in (car r) append (loop for v in ,(if multi '(cddr x) '(cdr x)) append (mapcar #'cdr (third v))))))
                 (format t " isel::*x86-plan-tiles*))~%"))))
           nil)
         (define-pair-plans ,name ,dump :parts ,parts)))))
