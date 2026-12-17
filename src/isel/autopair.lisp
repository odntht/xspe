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
;;;;      end (*AUTO-PAIR-LIMIT*): such an instruction is timed out, not refused;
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
            auto-pair-plans-for))

  (defvar *auto-pairs* nil
    "((guest host plans-function name) ...): each auto pair the build declares (DEFINE-AUTO-PAIR), NAME its
     name (\"spux86\"), for a recompiler's glue to find its plans by the guest ISA and the host key
     (AUTO-PAIR-PLANS-FOR), and for recplans.lisp to ask those of the machine's recompiler")

  (defun auto-pair-plans-for (guest host)
    "the plans ((name variant ...) ...) of the auto pair of GUEST (an ISA) on HOST (an ISEL-HOST key) that the
     build declares, nil when it declares none"
    (let ((e (find-if (lambda (x) (and (eq (first x) guest) (eq (second x) host))) *auto-pairs*)))
      (and e (funcall (third e)))))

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
     a stop for a search that would not end, not a budget. An instruction stopped so is timed out, not
     refused, and a result with one is not kept in the search cache. A pair whose searches end past it
     declares its own (DEFINE-AUTO-PAIR's :limit)")

  (defvar *auto-pair-samples* 8 "the samples each variant is checked on in GUEST-PLANS")

  (defun auto-pair-reason (message)
    "a worker's failure MESSAGE as a short reason: the container or the limit named, else the error's
     text without its file, line and form"
    (cond ((search "container is full" message)
           (let* ((at (search "the " message))
                  (end (and at (search " container is full" message :start2 at))))
             (if (and at end)
                 (format nil "~A container is full (its search or proof)" (subseq message at end))
                 "a container of ctil is full (its search or proof)")))
          ((search "time limit" message)
           (format nil "timed out: past the clock's stop of ~D s" *auto-pair-limit*))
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
    "true when GUARDS (non-seed guards) of ISA instruction NAME are unsatisfiable by SAT"
    (let ((g (remove-if #'seed-guard-p guards)))
      (and g
           (let ((insn (find-insn isa name)))
             (eq (car (prove-same 0 1
                                  :fields (guest-field-widths isa insn)
                                  :slots (or slots (guest-slots isa))
                                  :assume `(and ,@g)
                                  :isa isa
                                  :reg-width (target-width isa '(:gpr nil))))
                 :proved)))))

  (defun auto-pair-variant (isa host name variant &key slots files extra-readers fpr-compat addr-slots)
    "VARIANT of ISA instruction NAME on HOST checked on *AUTO-PAIR-SAMPLES* samples and proved -> (values nil
     unsampled-p) when it holds (UNSAMPLED-P non-nil when 0 samples matched a satisfiable guard), else (values
     reason nil)"
    (multiple-value-bind (ok n)
        (let ((*seed* (guest-sample-seed name)))
          ;; the samples run the guest's interpreter, whose console (an HLE build's gaps) is no report
          (let ((r nil))
            (with-output-to-string (*standard-output*)
              (setq r (multiple-value-list (verify-guest-variant isa host name variant *auto-pair-samples*
                                                                 :slots slots :files files
                                                                 :extra-readers extra-readers
                                                                 :addr-slots addr-slots))))
            (values-list r)))
      (cond ((< ok n)
             (values (format nil "a sample disagrees (~D of ~D hold)" ok n) nil))
            ((and (> *auto-pair-samples* 0) (zerop n)
                  (auto-pair-guard-unsat-p isa name (second variant) :slots slots))
             (values "unsatisfiable guard" nil))
            (t
             (let ((r (prove-guest-variant isa host name variant
                                           :slots slots :files files :extra-readers extra-readers
                                           :fpr-compat fpr-compat :addr-slots addr-slots)))
               (if (eq (car r) :proved)
                   (values nil (and (> *auto-pair-samples* 0) (zerop n)))
                   (values (format nil "not proved: ~(~A~)~@[ (~A)~]" (car r)
                                   (let ((why (second r))) (and (stringp why) (if (> (length why) 80) (subseq why 0 80) why))))
                           nil)))))))

  (defun auto-pair-check (isa host entry &key slots files extra-readers fpr-compat addr-slots)
    "ENTRY (name variant ...) with its variants checked and proved -> (name kept-variants dropped-reasons unsampled-p)"
    (destructuring-bind (name . variants) entry
      (let ((kept nil) (why nil) (unsampled nil))
        (dolist (v variants)
          (multiple-value-bind (r uns)
              (auto-pair-variant isa host name v :slots slots :files files
                                 :extra-readers extra-readers :fpr-compat fpr-compat
                                 :addr-slots addr-slots)
            (when uns (setq unsampled t))
            (if r (push r why) (push v kept))))
        (list name (nreverse kept) (nreverse why) unsampled))))

  (defun auto-pair-trivial-p (variant)
    "does VARIANT (cost guards writes assume) write nothing? The variant of a case whose destination is a
     zero register (RISC-V's x0, A64's XZR, MIPS's r0) is so: correct, of cost 0, but no plan of the
     instruction's work. An instruction with only such variants left, and a case dropped, has no plan:
     GUEST-PLANS gives it a refusal \"trivial: \" (an instruction with no write in any case, a fence,
     has none dropped)"
    (null (third variant)))

  (defun auto-pair-in-part-p (insn part parts)
    "true when INSN belongs to shard PART of PARTS (deterministic 64-bit FNV-1a of its downcased name)"
    (or (= parts 1)
        (= (mod (rtti-name-hash (string-downcase (symbol-name (insn-name insn)))) parts) part)))

  (defun guest-plans (isa host &key names (part 0) (parts 1) (seeds (guest-seeds isa)) (strategy :cover)
                                    (limit *auto-pair-limit*) slots files extra-readers fpr-compat addr-slots)
    "the plans of ISA's instructions on HOST (an isel table), every one of them (or of NAMES), the PART-th of
     PARTS (hashed deterministically by instruction name modulo PARTS), SEEDS GUEST-FRONT's (the fields of a mode
     slot planned at one value each, front.lisp; the guest's, GUEST-SEEDS: seeds.lisp), STRATEGY GUEST-SEARCH's
     (:cover, or :best: each case's cheapest proved plan of the cover, the e-graph and enumeration, search.lisp's
     BEST-SEARCH-VARIANTS), LIMIT the clock's stop of each instruction (*AUTO-PAIR-LIMIT*'s): -> (values
     plans refusals), PLANS
     ((name variant ...) ...) in the ISA's order, the instructions with a proved variant; REFUSALS
     ((name reason) ...) the others, and the instructions some of whose variants (or cases the cover has
     no plan for) were dropped, with the first reason (a partial plan: the dropped guards run in the
     interpreter; \"trivial: \" when each variant kept writes nothing, AUTO-PAIR-TRIVIAL-P)"
    (let* ((*auto-pair-limit* limit)
           ;; a trap on what an instruction reads is a guard, not a refusal: the plan writes the conditions,
           ;; (:trap), and the recompiler leaves the instruction to the interpreter where they hold
           ;; (front.lisp, *TRAP-GUESTS*; docs/norm.md, "Trap conditions in isel")
           (*trap-guests* (adjoin isa *trap-guests*))
           (todo (loop for i in (sort (copy-list (isa-insn-list isa)) #'< :key #'insn-index)
                       when (and (auto-pair-in-part-p i part parts)
                                 (or (null names) (member (insn-name i) names)))
                         collect (insn-name i)))
           (found (guest-search isa host :names todo :why t :seeds seeds :strategy strategy
                                         :slots slots :files files :extra-readers extra-readers
                                         :fpr-compat fpr-compat :addr-slots addr-slots
                                         :limit *auto-pair-limit* :budget *auto-pair-budget*
                                         :failed (lambda (name message)
                                                   (list name :refused (auto-pair-reason message)))))
           (refused (loop for e in found when (eq (second e) :refused) collect (list (first e) (third e))))
           ;; a case the cover has no plan for is a dropped variant, with its reason (GUEST-SEARCH-ENTRY)
           (uncovered (loop for e in found when (eq (second e) :uncovered) collect (list (first e) (third e))))
           (planned (loop for e in found unless (eq (second e) :refused)
                            collect (if (eq (second e) :uncovered) (cons (first e) (cdddr e)) e)))
           (checked (worker-map (lambda (e) (auto-pair-check isa host e :slots slots :files files
                                                             :extra-readers extra-readers
                                                             :fpr-compat fpr-compat :addr-slots addr-slots))
                                planned
                                :what (format nil "the ~(~A~) plans' checks" (core::isa-key isa))
                                :name #'first :limit *auto-pair-limit*
                                :failed (lambda (e message)
                                          (list (first e) nil (list (auto-pair-reason message)) nil))))
           (plans nil))
      (dolist (c checked)
        (destructuring-bind (name kept why unsampled) c
          (let ((why (append why (cdr (assoc name uncovered)))))
            (when kept (push (cons name kept) plans))
            (when (and kept unsampled)
              (push (list name "warning: proved, 0 samples applied") refused))
            (when why
              (push (list name (refusal-reason why kept #'auto-pair-trivial-p)) refused)))))
      (flet ((at (e) (position (first e) todo)))
        (values (sort plans #'< :key #'at)
                (sort refused #'< :key #'at)))))

  (defun auto-pair-plans (what isa host &key (part 0) (parts 1) names (seeds (guest-seeds isa)) (strategy :cover)
                                            (limit *auto-pair-limit*) (cache-file nil cache-file-p)
                                            slots files extra-readers fpr-compat addr-slots)
    "GUEST-PLANS of ISA on HOST (of NAMES, or every instruction) with STRATEGY and LIMIT, from the build's
     search cache under WHAT (and the part) when it has them (PAIR-SEARCH): (plans . refusals). Each
     instruction has its own limit, not the pair's"
    (let* ((what (auto-pair-what what :strategy strategy :limit limit :addr-slots addr-slots))
           (what (if (= parts 1) what (format nil "~A, part ~D of ~D" what (1+ part) parts)))
           (file (if cache-file-p cache-file (search-cache-file what)))
           (kept (and file (%cache-read file))))
      (if kept
          (search-cache-plans kept)
          (let ((r (multiple-value-bind (plans refusals)
                       (guest-plans isa host :part part :parts parts :names names
                                    :seeds seeds :strategy strategy :limit limit
                                    :slots slots :files files :extra-readers extra-readers
                                    :fpr-compat fpr-compat :addr-slots addr-slots)
                     (cons plans refusals))))
            ;; a result the clock stopped depends on the machine: not kept
            (when (and file (notany #'auto-pair-timed-out-p (cdr r)))
              (let ((text (search-cache-text r)))
                (unless (same-plans-p (search-cache-plans text) r)
                  (error "isel: the ~A plans do not read back as they print: the search cache cannot keep them" what))
                (%cache-write file text)))
            r))))

  (defun auto-pair-timed-out-p (refusal)
    "is REFUSAL (name reason) one the clock stopped, not a refusal of the search?"
    (eql 0 (search "timed out" (second refusal))))

  (defun print-auto-pair (title isa plans refusals &key (part 0) (parts 1))
    "the coverage of PLANS and REFUSALS (AUTO-PAIR-PLANS's) of ISA: the counts, then each refusal by its reason.
     Of the PART-th of PARTS (GUEST-PLANS's), the count is out of that part's instructions, and ISA's
     total follows: \"108 of 209 instructions (835 in all)\", not \"108 of 835\""
    (let* ((all (length (isa-insn-list isa)))
           (total (if (= parts 1)
                      all
                      (count-if (lambda (i) (auto-pair-in-part-p i part parts)) (isa-insn-list isa))))
           (partial (count-if (lambda (r) (eql 0 (search "partial: " (second r)))) refusals))
           (trivial (loop for r in refusals when (eql 0 (search "trivial: " (second r))) collect (first r)))
           (real (remove-if (lambda (p) (member (first p) trivial)) plans))
           (timed (count-if #'auto-pair-timed-out-p refusals))
           (warned (count-if (lambda (r) (eql 0 (search "warning: " (second r)))) refusals)))
      ;; an instruction whose only plans write nothing (AUTO-PAIR-TRIVIAL-P) is counted apart, not as planned
      (format t "~A: ~D of ~D instructions~:[~*~; (~D in all)~] with a proved plan (~D variants), ~D of them partial; ~
                 ~D with only plans that write nothing (~D variants); ~D refused~
                 ~:[~;, ~:*~D timed out (the clock's stop, not a refusal: this machine's)~]~%"
              title (length real) total (/= parts 1) all (reduce #'+ real :key (lambda (p) (length (cdr p))))
              partial (length trivial) (- (reduce #'+ plans :key (lambda (p) (length (cdr p))))
                                          (reduce #'+ real :key (lambda (p) (length (cdr p)))))
              (- (length refusals) partial (length trivial) timed warned) (and (> timed 0) timed))
      (let ((reasons nil))
        (dolist (r refusals)
          (let ((e (assoc (second r) reasons :test #'string=)))
            (if e (push (first r) (cdr e)) (push (list (second r) (first r)) reasons))))
        (dolist (e (sort reasons #'> :key (lambda (e) (length (cdr e)))))
          (format t "  ~D ~A:~{ ~(~A~)~}~%" (length (cdr e)) (car e) (reverse (cdr e)))))))

  (defmacro define-auto-pair (name &key guest host var (parts 1) (strategy :cover) limit
                                       slots files extra-readers fpr-compat addr-slots)
    "pair NAME (the build's name, \"a64x86\"): GUEST (an ISA) on HOST (an ISEL-HOST key) with no list, its
     mode fields planned at one value each (GUEST-SEEDS, seeds.lisp), searched with STRATEGY (GUEST-PLANS's:
     :cover, or :best), each instruction stopped by the clock at LIMIT seconds (*AUTO-PAIR-LIMIT* without
     it). VAR
     holds (plans . refusals) once known: the build's plans files (PARTS of them, searched at once,
     DEFINE-PAIR-PLANS) append to it, else the first call of (NAME-PLANS) searches. Defines NAME-PLANS (the
     recompiler's plans), NAME-REFUSALS and DUMP-NAME-PLANS"
    (let ((plans (intern (format nil "~:@(~A~)-PLANS" name)))
          (refusals (intern (format nil "~:@(~A~)-REFUSALS" name)))
          (dump (intern (format nil "DUMP-~:@(~A~)-PLANS" name)))
          (what (format nil "~(~A~) -> ~(~A~), every instruction" guest host)))
      `(progn
         (defvar ,var nil ,(format nil "the ~A plans and refusals of this build: (plans . refusals)" name))
         (defun ,plans ()
           ,(format nil "the ~A recompiler's plans: every ~(~A~) instruction searched, checked and proved" name guest)
           (car (or ,var
                    ;; a build without the guest (a pair file every model of its ISA loads): no plans
                    (and (not (gethash ',guest core::*isas*)) (setq ,var (cons nil nil)))
                    (setq ,var (let ((all (loop for k from 0 below ,parts
                                                collect (auto-pair-plans ,what ',guest (isel-host ,host)
                                                                         :part k :parts ,parts :strategy ,strategy
                                                                         :limit (or ,limit *auto-pair-limit*)
                                                                         :slots ,slots :files ,files
                                                                         :extra-readers ,extra-readers
                                                                         :fpr-compat ,fpr-compat
                                                                         :addr-slots ,addr-slots))))
                                 (cons (sort-plans-by-insn ',guest (loop for a in all append (car a)))
                                       (sort-plans-by-insn ',guest (loop for a in all append (cdr a)))))))))
         (defun ,refusals () (,plans) (cdr ,var))
         (eval-when (:compile-toplevel :load-toplevel :execute)
           (setq *auto-pairs* (cons (list ',guest ,host ',plans ,name)
                                    (remove-if (lambda (x) (and (eq (first x) ',guest) (eq (second x) ,host)))
                                               *auto-pairs*))))
         (defun ,dump (&optional (part 0) (parts 1))
           ,(format nil "print part PART of PARTS of the ~A plans as a file that adds them to ~A" name var)
           (let ((r (if (gethash ',guest core::*isas*)
                        (auto-pair-plans ,what ',guest (isel-host ,host) :part part :parts parts :strategy ,strategy
                                         :limit (or ,limit *auto-pair-limit*)
                                         :slots ,slots :files ,files :extra-readers ,extra-readers
                                         :fpr-compat ,fpr-compat :addr-slots ,addr-slots)
                        (cons nil nil)))
                 (*print-pretty* nil))
             (format t ";;;; ~(~A~)pl~D.lisp - the ~A plans of this build, part ~D of ~D (cmake/isplans.cmake). GENERATED.~%"
                     ,name part ,name (1+ part) parts)
             (format t "(in-package :isel)~%")
             (let ((*package* (find-package :keyword)))
               (format t "(setq ~S (cons (append (car ~S) '" ',var ',var)
               (prin1 (car r))
               (format t ") (append (cdr ~S) '" ',var)
               (prin1 (cdr r))
               (format t ")))~%")))
           nil)
         (define-pair-plans ,name ,dump :parts ,parts)))))
