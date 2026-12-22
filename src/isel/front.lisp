;;;; front.lisp - the generic DEFINSN guest front onto any host table (x86-64, ...).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Derived strictly from an ISA's declarations (defregs, defcontrol,
;;;; defexceptions, defmem, docs/norm.md), with zero per-ISA rules:
;;;;
;;;;   - GUEST-SLOTS / GUEST-FLAG-SLOTS / GUEST-FILES / GUEST-READERS read the
;;;;     state layout directly from DEFREGS, DEFCONTROL and DEFEXCEPTIONS;
;;;;     GUEST-UNIFORM-FILES names the files a group of states shares
;;;;     (:uniform), and GUEST-UNIFORM-VALUE-P says a value reads only them;
;;;;   - GUEST-EFFECTS runs SYMEXEC with default NPC and MERGE-FIELD-WRITES,
;;;;     normalizes secondary memory spaces (DEFMEM :space) through
;;;;     HOST-MEMORY-MODEL, and maps writes to (:gpr f), (:rf F n),
;;;;     (:slot s w) and (:store);
;;;;   - GUEST-SEARCH covers every variant with SEARCH-VARIANTS (:cover,
;;;;     :egraph or :synth), supporting both 64-bit scalar (:i64) and 128-bit
;;;;     vector (:v128) targets priced by the host cost model;
;;;;   - GUEST-INSN-FLAG-INFO, BLOCK-LIVE-FLAGS and VARIANT-FOR-LIVE-FLAGS
;;;;     keep :role :flags writes (such as A64 NZCV) lazy through the matcher:
;;;;     dead flag writes emit zero host operations at zero cost;
;;;;   - PROVE-GUEST-VARIANT / PROVE-GUEST-TILINGS prove every covering by SAT
;;;;     against raw guest semantics (memory model, byte order, :space
;;;;     wrapping, 128-bit lanes and flags included);
;;;;   - for a guest whose pair plans them (*TRAP-GUESTS*), an instruction
;;;;     that raises on what it reads (cbc's division by zero) writes its
;;;;     trap conditions or'ed, (:trap), docs/norm.md's "Trap conditions in
;;;;     isel": its other writes are what it does where they are 0, a host
;;;;     tile that traps itself (x86's DIV) covers it only (the host's
;;;;     :trap-tiles), and the prover holds that tile's conditions to 0 where
;;;;     the guest's are. The recompiler tests the (:trap) plan's value and
;;;;     leaves the instruction to the interpreter, which raises.

(in-package :isel)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (export '(guest-slots guest-flag-slots guest-files guest-uniform-files guest-uniform-value-p
            guest-readers guest-insn-bytes guest-default-npc
            guest-field-widths guest-uwidth-leaf-for guest-state-view static-unchanged
            guest-effects guest-flow guest-front guest-search guest-flag-target-p
            guest-per-field-writes-p guest-live-flags-mask guest-write-contract guest-split-trap
            guest-insn-flag-info block-live-flags variant-for-live-flags variant-dead-flags-cost
            guest-predicate-field guest-predicate-own-p guest-predicate-canon
            guest-predicate-carried-sym guest-predicate-carried-written
            guest-predicate-uncond-codes guest-predicate-plans
            verify-guest-variant prove-guest-variant prove-guest-tilings
            print-guest-tilings print-guest-proofs dump-guest-tilings
            sort-plans-by-insn run-sharded-plans)))

(eval-when (:compile-toplevel :load-toplevel :execute)

  ;; ---- ISA introspection from DEFREGS / DEFCONTROL / DEFEXCEPTIONS ---------------

  (defun guest-slot-sym (name)
    "canonical slot symbol in :isel for register file or control slot NAME"
    (intern (symbol-name name) :isel))

  (defun guest-slots (isa &key exclude)
    "((slot . width) ...) for every non-scratch single register of ISA
     (DEFREGS) plus NPC (DEFCONTROL), excluding names in EXCLUDE. The width
     is the place's in the state (:storage when it is wider than the
     register): a write is the whole place, so its plan is proved on all of
     it, not on the register's bits alone"
    (let ((out nil)
          (ctrl (find-control isa nil)))
      (dolist (f (core::find-regs isa nil))
        (when (and (null (core::rf-count f)) (not (core::rf-scratch f))
                   (not (member (core::rf-name f) exclude :test #'core::same-name-p)))
          (if (eq f (guest-flags-file isa))
              ;; the flags as registers: a slot of one bit for each flag (GUEST-FLAG-FIELDS)
              (dolist (fl (guest-flag-fields isa))
                (push (cons (second fl) 1) out))
              (let ((core::*isa-context* isa))
                (push (cons (guest-slot-sym (core::rf-name f))
                            (or (core::rf-storage f) (core::static-value (core::rf-width f) nil)))
                      out)))))
      (when (and ctrl (getf ctrl :npc)
                 (not (member 'npc exclude :test #'core::same-name-p)))
        (push (cons 'npc (or (getf ctrl :storage) (getf ctrl :addr-width))) out))
      ;; under *SX-STATE-VIEW*, the state's other scalar fields (STATE-FIELDS: the CDC 6600's RA, FL, EM)
      (dolist (f (and *sx-state-view* (state-fields isa)))
        (unless (or (member (second f) exclude :test #'core::same-name-p) (assoc (second f) out))
          (push (cons (second f) (cddr f)) out)))
      (nreverse out)))

  (defun guest-flag-slots (isa)
    "slot names (in :isel) of ISA's single-register :role :flags files (e.g. (nzcv) for A64)"
    (loop for f in (core::find-regs isa nil)
          when (and (null (core::rf-count f)) (not (core::rf-scratch f))
                    (eq (core::rf-role f) :flags))
            collect (guest-slot-sym (core::rf-name f))))

  (defun guest-files (isa &key include exclude)
    "names (in :isel) of ISA's multi-register non-GPR files (DEFREGS)"
    (loop for f in (core::find-regs isa nil)
          when (and (core::rf-count f) (not (eq (core::rf-role f) :gpr))
                    (or (null include) (member (core::rf-name f) include :test #'core::same-name-p))
                    (not (member (core::rf-name f) exclude :test #'core::same-name-p)))
            collect (guest-slot-sym (core::rf-name f))))

  (defun guest-uniform-files (isa)
    "names (in :isel) of ISA's :uniform files (DEFREGS): the files of a group
     of states that run together (a warp's uniform registers), one register
     or many"
    (loop for f in (core::find-regs isa nil)
          when (core::rf-uniform f) collect (guest-slot-sym (core::rf-name f))))

  (defun guest-uniform-value-p (isa x)
    "is X, a viewed expression (GUEST-STATE-VIEW) or a target, the same in each
     state of a group that runs together: does it read, or name, only ISA's
     :uniform files, fields and constants? No register of one state (:reg,
     :gpr, a file or a slot that is not uniform) and no read of the state CPU
     (the Switch 2 plan's H2: the cover may keep it once for the group)"
    (let ((u (guest-uniform-files isa)))
      (labels ((ok (y)
                 (cond ((eq y 'cpu) nil)
                       ((atom y) t)
                       ((eq (car y) 'quote) t)
                       ((member (car y) '(:reg :gpr :fpr)) nil)
                       ((eq (car y) :rf)
                        (and (member (guest-slot-sym (second y)) u) (every #'ok (cddr y))))
                       ((eq (car y) :slot) (and (member (second y) u) t))
                       ((eq (car y) :flag) nil)
                       (t (every #'ok (if (consp (car y)) y (cdr y)))))))
        (ok x))))

  (defun guest-readers (isa &key extra)
    "state struct accessor symbols of ISA (pure functions to SYMEXEC)"
    (let ((out nil)
          (ctrl (find-control isa nil))
          (exc (find-exceptions isa nil)))
      (dolist (f (core::find-regs isa nil))
        (when (core::rf-slot f) (pushnew (core::rf-slot f) out)))
      (when ctrl
        (dolist (k '(:pc :npc :nnpc :taken))
          (let ((place (getf ctrl k)))
            (when (and (consp place) (symbolp (car place)))
              (pushnew (car place) out)))))
      (when exc
        (let ((place (core::exct-place exc)))
          (when (and (consp place) (symbolp (car place)))
            (pushnew (car place) out))))
      (dolist (s extra) (when s (pushnew s out)))
      (nreverse out)))

  (defun guest-field-widths (isa insn)
    "((pc . addr-width) (field . width) ...) for INSN of ISA, plus any declared
     carried predicate state (DEFPREDICATE :carried) and (insn . width) where its
     canonical body reads a bit of the word that the encoding does not decode
     (CANON-INSN-WORD: A64's REV with bit 10 set, ORR and BIC (vector, immediate)
     by cmode's free bits): the word is known when the instruction is translated, as
     its fields are, so a test on that bit is a static choice, and a raise on it a
     static guard (the recompiler's emitters bind INSN to the word, gen.lisp); the
     word's other bits read as the fields they are"
    (let* ((ctrl (find-control isa nil))
           (pred (find-predicate isa))
           (carried (and pred (getf pred :carried))))
      (cons (cons 'pc (or (and ctrl (getf ctrl :addr-width)) 64))
            (append (and carried (list (cons (guest-slot-sym (getf carried :name)) (getf carried :width))))
                    (mapcar (lambda (f) (cons (first f) (third f))) (insn-fields insn))
                    (and (insn-word-read-p insn)
                         (list (cons 'insn (core::isa-width (find-isa (insn-isa insn))))))))))

  (defun insn-word-read-p (insn)
    "does INSN's canonical body read the word INSN itself, a bit of it no field names (CANON-INSN-WORD
     rewrote each other read)?"
    (let ((canon (insn-canon insn)))
      (and (mentions-p canon '(insn)) (not (insn-word-rebinds-p canon)))))

  (defun guest-uwidth-leaf-for (isa &key slots)
    "extended UWIDTH leaf function for ISA: GPR width, file widths, SLOTS
     widths, the element width of a global array's word, field widths,
     static ranges, shifts and DPBs at static places"
    (let* ((sl (or slots (guest-slots isa)))
           (gpr (find :gpr (core::find-regs isa nil) :key #'core::rf-role))
           (gw (and gpr (or (guest-gpr-held-width isa)
                            (let ((core::*isa-context* isa))
                              (or (core::rf-storage gpr) (core::static-value (core::rf-width gpr) nil)))))))
      (lambda (x)
        (cond ((and (consp x) (eq (car x) :reg)) (and (integerp gw) gw))
              ((and (consp x) (eq (car x) :fpr)) 64)
              ((and (consp x) (eq (car x) :rf))
               (let ((f (core::regs-file isa (second x) nil)))
                 (and f (let ((core::*isa-context* isa)) (core::static-value (core::rf-width f) nil)))))
              ((and (consp x) (eq (car x) :slot)) (cdr (assoc (second x) sl)))
              ((and (consp x) (eq (car x) :call-result)) (third x))
              ;; a word of a global array of the ISA (SM53's constant banks): its element's width
              ((and (consp x) (eq (car x) 'aref) (= (length x) 3) (symbolp (second x)) (boundp (second x)))
               (word-array-width (second x)))
              ((symbolp x) (cdr (assoc x *field-widths*)))
              ((and (consp x) (static-p x))
               (multiple-value-bind (lo hi) (const-range x)
                 (and lo (>= lo 0) (max 1 (integer-length hi)))))
              ((and (consp x) (eq (car x) 'ash) (static-p (third x)) (not (integerp (third x))))
               (let ((w (uwidth (second x))))
                 (multiple-value-bind (lo hi) (const-range (third x))
                   (and w lo (max 1 (+ w hi))))))
              ((and (consp x) (eq (car x) 'dpb) (consp (third x)) (eq (car (third x)) 'byte)
                    (integerp (second (third x))) (static-p (third (third x))))
               (let ((w (uwidth (fourth x))))
                 (multiple-value-bind (lo hi) (const-range (third (third x)))
                   (and w lo (>= lo 0) (max w (+ (second (third x)) hi))))))
              (t nil)))))

  ;; ---- state view & symbolic effects ---------------------------------------------

  (defun guest-slot-of-form (isa form slots scratch)
    "the slot name (in SLOTS, SCRATCH, or PC) that FORM reads as (accessor cpu), else nil"
    (when (and (consp form) (symbolp (car form)) (= (length form) 2)
               (symbolp (second form)) (string= (symbol-name (second form)) "CPU"))
      (let ((acc (car form))
            (ctrl (find-control isa nil)))
        (cond ((and ctrl (equal form (getf ctrl :pc))) 'pc)
              ((and ctrl (equal form (getf ctrl :npc))) (and (assoc 'npc slots) 'npc))
              (t (let ((f (find acc (core::find-regs isa nil) :key #'core::rf-slot))
                       (sf (find acc (state-fields isa) :key #'first)))
                   (cond ((and f (null (core::rf-count f)))
                          (let ((s (guest-slot-sym (core::rf-name f))))
                            (cond ((member (core::rf-name f) scratch :test #'core::same-name-p) s)
                                  ((assoc s slots) s)
                                  (t nil))))
                         ;; a scalar field of the state (STATE-FIELDS)
                         ((and sf (assoc (second sf) slots)) (second sf))
                         (t nil))))))))

  (defun guest-file-of-aref (isa form files)
    "-> (file-sym . index-expr) when FORM is (aref (accessor cpu) idx) of a file in FILES"
    (when (and (consp form) (eq (car form) 'aref) (= (length form) 3)
               (consp (second form)) (symbolp (car (second form))) (= (length (second form)) 2)
               (symbolp (second (second form))) (string= (symbol-name (second (second form))) "CPU"))
      (let ((f (find (car (second form)) (core::find-regs isa nil) :key #'core::rf-slot)))
        (when (and f (core::rf-count f))
          (let ((s (guest-slot-sym (core::rf-name f))))
            (when (member s files)
              (cons s (third form))))))))

  (defun guest-norm-slot (name slots)
    (car (find (symbol-name name) slots :key (lambda (s) (symbol-name (car s))) :test #'string=)))

  (defun guest-state-view (isa x &key slots files fpr-compat)
    "X with ISA's state reads rewritten as plan leaves: (:slot s), (:rf F n)
     (or (:fpr n) under FPR-COMPAT), (bit-at/bit-field (:slot s) ...), and PC"
    (let ((sl (or slots (guest-slots isa)))
          (fl (or files (guest-files isa)))
          (scratch (guest-scratch-registers isa))
          (memo (make-hash-table :test 'eq)))
      (labels ((walk (e)
                 (cond ((atom e) e)
                       ((eq (car e) 'quote) e)
                       (t (multiple-value-bind (hit found) (gethash e memo)
                            (if found hit
                                (setf (gethash e memo)
                                      (cond
                                        ;; the flags as registers (above): a flag its slot, or a static flag's value
                                        ((and (eq (car e) :flag) (guest-flag-field isa e))
                                         (let ((s (second (guest-flag-field isa e))))
                                           (or (guest-static-flag isa s) (list :slot s))))
                                        ;; ... and the flags register whole, the flags at their positions
                                        ((and (eq (car e) :rf) (null (cddr e)) (guest-flags-file isa)
                                              (core::same-name-p (second e) (core::rf-name (guest-flags-file isa))))
                                         (cons 'logior (loop for (nil s pos) in (guest-flag-fields isa)
                                                             collect `(ash ,(or (guest-static-flag isa s) (list :slot s)) ,pos))))
                                        ((and (eq (car e) :rf) (cddr e))
                                         (let ((s (guest-slot-sym (second e))))
                                           (cond ((and fpr-compat (string= (symbol-name s) "FPR"))
                                                  (list :fpr (walk (third e))))
                                                 ((member s fl) (list :rf s (walk (third e))))
                                                 (t (cons (car e) (mapcar #'walk (cdr e)))))))
                                        ((and (eq (car e) :rf) (null (cddr e)) (guest-norm-slot (second e) sl))
                                         (list :slot (guest-norm-slot (second e) sl)))
                                        ((and (eq (car e) :flag) (guest-norm-slot (second e) sl))
                                         (let ((s (guest-norm-slot (second e) sl)))
                                           (multiple-value-bind (width pos) (field-position isa e)
                                             (let ((pos (walk pos)))
                                               (if (= width 1)
                                                   `(bit-at (:slot ,s) ,pos)
                                                   `(bit-field (:slot ,s) ,pos ,width))))))
                                        ((guest-file-of-aref isa e fl)
                                         (let ((p (guest-file-of-aref isa e fl)))
                                           (if (and fpr-compat (string= (symbol-name (car p)) "FPR"))
                                               (list :fpr (walk (cdr p)))
                                               (list :rf (car p) (walk (cdr p))))))
                                        ((guest-slot-of-form isa e sl scratch)
                                         (let ((s (guest-slot-of-form isa e sl scratch)))
                                           (if (eq s 'pc) 'pc (list :slot s))))
                                        ;; a head that is itself a form: a LET's bindings in a lane map's body
                                        (t (let ((a (walk (car e))) (d (mapcar #'walk (cdr e))))
                                             (if (and (eq a (car e)) (every #'eq d (cdr e))) e (cons a d))))))))))))
        (walk x))))

  (defun guest-unnamed-state-p (x slots files)
    "does X, a viewed expression (GUEST-STATE-VIEW), still read state no leaf
     of the pair stands for: a register outside SLOTS, a file outside FILES,
     a field of one?"
    (let ((seen (make-hash-table :test 'eq)))
      (labels ((walk (e)
                 (cond ((or (atom e) (eq (car e) 'quote) (gethash e seen)) nil)
                       (t (setf (gethash e seen) t)
                          (cond ((eq (car e) :flag) t)
                                ((eq (car e) :rf)
                                 (if (cddr e)
                                     (or (not (member (guest-slot-sym (second e)) files)) (walk (third e)))
                                     (not (assoc (guest-slot-sym (second e)) slots))))
                                (t (some #'walk (if (consp (car e)) e (cdr e)))))))))
        (walk x))))

  (defun call-slot-form-p (x slot-sym isa)
    "does X read state slot SLOT-SYM of ISA?"
    (or (and (consp x) (eq (car x) :slot) (core::same-name-p (second x) slot-sym))
        (and (consp x) (symbolp (car x)) (= (length x) 2)
             (let* ((info (find-isa isa))
                    (st (and info (core::isa-state info)))
                    (pref (and st (concatenate 'string (symbol-name st) "-")))
                    (sn (symbol-name (car x))))
               (and pref (> (length sn) (length pref))
                    (string= sn pref :end1 (length pref))
                    (string= (subseq sn (length pref)) (symbol-name slot-sym)))))))

  (defun call-exit-test-kind (test slot-sym mask isa)
    "-> :exit-true when TEST holds iff (logtest slot mask), :exit-false when
     TEST holds iff (not (logtest slot mask)), else nil"
    (labels ((mask-val-p (x)
               (or (eql x mask)
                   (and (symbolp x) (boundp x) (eql (symbol-value x) mask))))
             (mask-pair-p (a b)
               (or (and (call-slot-form-p a slot-sym isa) (mask-val-p b))
                   (and (call-slot-form-p b slot-sym isa) (mask-val-p a))))
             (flip (k) (case k (:exit-true :exit-false) (:exit-false :exit-true) (t nil))))
      (cond ((atom test) nil)
            ((and (eq (car test) 'not) (= (length test) 2))
             (flip (call-exit-test-kind (second test) slot-sym mask isa)))
            ((and (symbolp (car test)) (string= (symbol-name (car test)) "LOGTEST") (= (length test) 3))
             (and (mask-pair-p (second test) (third test)) :exit-true))
            ((and (member (car test) '(/= =)) (= (length test) 3))
             (let ((a (second test)) (b (third test)))
               (when (or (eql a 0) (eql b 0))
                 (let ((lg (if (eql a 0) b a)))
                   (when (and (consp lg) (eq (car lg) 'logand) (= (length lg) 3)
                              (mask-pair-p (second lg) (third lg)))
                     (if (eq (car test) '/=) :exit-true :exit-false)))))))))

  (defun strip-call-exit-guard (expr target place call isa)
    "if EXPR is (if test a b) guarding post-call write TARGET with CALL's
     declared :exit-mask and leaving TARGET/PLACE unchanged on exit, return
     the continuing branch; else EXPR unchanged"
    (let ((em (core:call-exit-mask call)))
      (if (and em (consp expr) (eq (car expr) 'if) (= (length expr) 4))
          (let ((kind (call-exit-test-kind (second expr) (first em) (second em) isa))
                (unchanged (if (eq (car target) :gpr) (list :reg (second target)) place)))
            (cond ((and (eq kind :exit-true) (equal (third expr) unchanged)) (fourth expr))
                  ((and (eq kind :exit-false) (equal (fourth expr) unchanged)) (third expr))
                  (t expr)))
          expr)))

  (defun subst-call-expr (x call-form repl)
    (cond ((equal x call-form) repl)
          ((atom x) x)
          ((eq (car x) 'quote) x)
          (t (cons (subst-call-expr (car x) call-form repl)
                   (subst-call-expr (cdr x) call-form repl)))))

  (defvar *trap-guests* nil
    "the guest ISAs (their symbols, as GUEST-EFFECTS takes them) whose pair plans an instruction's trap
     conditions on what it reads (above): its recompiler tests the (:trap) plan and runs the instruction in
     the interpreter where it is not 0. A pair names its guest here when it loads (cbcx86.lisp)")

  (defparameter *guest-trap-place* '(:trap)
    "the place SYMEXEC writes a trap guest's conditions to (*TRAP-PLACE*), and their write's target")

  (defun guest-trap-value (v)
    "the trap conditions or'ed in V, the trap place's value (SX-TRAP: the place itself where no condition
     was or'ed before): 0 for that place"
    (let ((c (simp (subst 0 *guest-trap-place* v :test #'equal))))
      (if (and (consp c) (eq (car c) 'logior) (= (length c) 3) (eql (second c) 0)) (third c) c)))

  (defun guest-split-trap (e)
    "split viewed trap expression E into dynamic trap tree and promoted static guards -> (values tree guards),
     :always when every path traps unconditionally; returns E unchanged if nothing static is promoted or dropped"
    (let ((guards nil))
      (labels ((spell (x)
                 (cond ((atom x) x)
                       ((equal x *guest-trap-place*) 0)
                       ((eq (car x) 'quote) x)
                       ((and (eq (car x) 'b2i) (consp (second x)) (eq (car (second x)) 'if) (= (length (second x)) 4)
                             (or (eq (third (second x)) t) (equal (third (second x)) (second (second x)))))
                        (spell `(logior (b2i ,(second (second x))) (b2i ,(fourth (second x))))))
                       (t (cons (car x) (mapcar #'spell (cdr x))))))
               (flat (x)
                 (if (and (consp x) (eq (car x) 'logior)) (mapcan #'flat (cdr x)) (list x)))
               (always-p (x)
                 (or (and (integerp x) (/= x 0))
                     (and (consp x) (eq (car x) 'logior) (some #'always-p (cdr x)))))
               (guard (g path)
                 (push (if path `(or (not (and ,@(reverse path))) ,g) g) guards))
               (leaf (x path)
                 (let* ((terms (flat x))
                        (dynamic (remove-if #'static-p terms)))
                   (dolist (s terms)
                     (when (and (static-p s) (not (eql s 0)))
                       (guard (if (and (consp s) (eq (car s) 'b2i) (= (length s) 2))
                                  `(not ,(second s))
                                  `(= ,s 0))
                              path)))
                   (cond ((null dynamic) 0)
                         ((cdr dynamic) (cons 'logior dynamic))
                         (t (first dynamic)))))
               (walk (x path)
                 (cond ((and (consp x) (eq (car x) 'if) (= (length x) 4) (static-p (second x)))
                        (let* ((c (second x))
                               (a (walk (third x) (cons c path)))
                               (b (walk (fourth x) (cons `(not ,c) path))))
                          (cond ((and (eq a :always) (eq b :always)) :always)
                                ((eq a :always) (guard `(not ,c) path) b)
                                ((eq b :always) (guard c path) a)
                                ((equal a b) a)
                                (t (list 'if c a b)))))
                       ((always-p x) :always)
                       (t (leaf x path)))))
        (let ((tree (walk (static-split (simp (spell e))) nil)))
          (values (if (or guards (eq tree :always) (eql tree 0)) tree e) (nreverse guards))))))

  (defun guest-per-field-writes-p (isa)
    "true when ISA keeps individual :flag writes as (:field slot pos width) instead of
     folding them into full-slot RMWs (predicated ISAs with mixed control+flag slots such
     as A32 CPSR, and not *FLAG-REGISTERS* guests such as MIPS)"
    (and (find-predicate isa) (null (guest-flags-file isa)) t))

  (defun guest-merge-field-writes (isa w)
    "merge field writes of W: for per-field ISAs (GUEST-PER-FIELD-WRITES-P), only merge
     fields of a register that is also written whole ((:place (:rf F))); otherwise merge all"
    (if (not (guest-per-field-writes-p isa))
        (merge-field-writes isa w)
        (let ((whole (loop for p in w
                           when (and (consp (car p)) (eq (car (car p)) :place) (consp (second (car p)))
                                     (eq (car (second (car p))) :rf) (null (cddr (second (car p)))))
                             collect (second (second (car p))))))
          (if (null whole)
              w
              (let ((kept nil) (for-whole nil))
                (dolist (p w)
                  (let ((pl (and (consp (car p)) (eq (car (car p)) :place) (second (car p)))))
                    (if (and (consp pl) (member (car pl) '(:rf :flag))
                             (member (second pl) whole :test #'equal))
                        (push p for-whole)
                        (push p kept))))
                (append (merge-field-writes isa (nreverse for-whole)) (nreverse kept)))))))

  ;; A register of a DEFREGS :join view (the R5900's gprq: gpr below gprhi) whose parts one instruction
  ;; writes: one write of the view's register where the cover writes it whole (WRITE-KIND: :v128, a vector
  ;; file's), and the parts it reads that register too (core's JOIN-VIEW-WRITE, JOIN-VIEW-FOLD). The prover and the
  ;; sampler read it as its parts (PROVE-WRITE, VERIFY-PLANS); a recompiler writes them (src/rec/gen.lisp)
  (defun guest-join-writes (isa out)
    "OUT, GUEST-EFFECTS's ((target . value) ...), with such a register's parts one write (:rf VIEW n)"
    (or (loop for lo in out
              for file = (case (car (car lo)) (:gpr (core::rf-name (gpr-file isa))) (:rf (second (car lo))))
              for n = (car (last (car lo)))
              thereis (and file
                           (loop for hi in out
                                 thereis (and (not (eq hi lo)) (eq (car (car hi)) :rf) (equal (third (car hi)) n)
                                              (multiple-value-bind (target x)
                                                  (join-view-write isa file (second (car hi)) n
                                                                   (join-view-fold (cdr lo) isa)
                                                                   (join-view-fold (cdr hi) isa))
                                                (and target (eq (write-kind target) :v128)
                                                     (loop for w in out
                                                           unless (eq w hi)
                                                             collect (if (eq w lo)
                                                                         (cons target `(wrap ,(state-width isa (second target)) ,x))
                                                                         (cons (car w) (join-view-fold (cdr w) isa))))))))))
        out))

  (defvar *guest-live-flags-masks* (make-hash-table :test 'eq)
    "an ISA -> alist ((slot-sym . mask) ...) of fields eligible for dead-flag contracts")

  (defun guest-live-flags-mask (isa)
    "alist ((slot-sym . mask) ...) of flag bits eligible for *WRITE-CONTRACT* on ISA"
    (when (guest-per-field-writes-p isa)
      (multiple-value-bind (hit there) (gethash isa *guest-live-flags-masks*)
        (if there
            hit
            (setf (gethash isa *guest-live-flags-masks*)
                  (let* ((pred (find-predicate isa))
                         (declared (getf pred :live-flags))
                         (out nil))
                    (if declared
                        (dolist (entry declared)
                          (let ((sl (guest-slot-sym (first entry)))
                                (m 0))
                            (dolist (fname (rest entry))
                              (multiple-value-bind (w pos)
                                  (field-position isa (list :flag (first entry) fname))
                                (when (and (integerp w) (integerp pos))
                                  (setq m (logior m (ash (- (ash 1 w) 1) pos))))))
                            (when (/= m 0) (push (cons sl m) out))))
                        (let* ((cfields (getf (getf pred :carried) :fields))
                               (ctrl (find-control isa nil))
                               (npc-sym (and ctrl (consp (getf ctrl :npc)) (car (getf ctrl :npc)))))
                          (dolist (insn (isa-insn-list isa))
                            (unless (and npc-sym (mentions-p (insn-canon insn) (list npc-sym)))
                              (dolist (p (guest-writes insn (guest-assumptions insn)))
                                (let ((pl (and (consp (car p)) (eq (caar p) :place) (second (car p)))))
                                  (when (and (consp pl) (eq (car pl) :flag)
                                             (not (guest-predicate-carried-field-p pl cfields)))
                                    (multiple-value-bind (w pos) (field-position isa pl)
                                      (when (and (integerp w) (integerp pos))
                                        (let* ((sl (guest-slot-sym (second pl)))
                                               (m (ash (- (ash 1 w) 1) pos))
                                               (e (assoc sl out)))
                                          (if e (setf (cdr e) (logior (cdr e) m)) (push (cons sl m) out))))))))))))
                    (nreverse out)))))))

  (defun guest-write-contract (isa)
    "contract function (target -> (dead-fields slot mask)) for ISA's per-bit flag writes, or nil"
    (let ((masks (guest-live-flags-mask isa)))
      (when masks
        (lambda (target)
          (when (and (consp target) (eq (car target) :field))
            (let ((entry (assoc (second target) masks)))
              (when entry
                (let ((mask (ash (- (ash 1 (fourth target)) 1) (third target))))
                  (when (= (logand mask (lognot (cdr entry))) 0)
                    (list 'dead-fields (second target) mask))))))))))

  (defvar *guest-effects-why* nil
    "why GUEST-EFFECTS last gave :fail (a string), for a refusal's reason (GUEST-SEARCH :why)")

  (defvar *sx-alias-fail* nil
    "single-element list bound by GUEST-FRONT; set to t when GUEST-EFFECTS fails on aliasing :rf targets")

  (defun guest-effects-fail (why)
    "GUEST-EFFECTS's :fail, WHY kept in *GUEST-EFFECTS-WHY*"
    (setq *guest-effects-why* (let ((*print-pretty* nil) (*print-length* 4) (*print-level* 3))
                                (if (> (length why) 100) (subseq why 0 100) why)))
    (values :fail nil))

  (defun guest-effects (isa insn assume &key host (memory-model nil mp) slots files extra-readers drop-flags fpr-compat
                                          (carried 0) canon (static-pc nil static-pc-p))
    "-> ((target . expr) ...) and static guards for INSN of ISA under ASSUME,
     or (values :fail nil). Targets: (:gpr f), (:rf F idx) (or (:fpr idx)),
     (:slot s width), (:store), (:call-arg fn k width), (:call fn). Scratch
     registers and unchanged default NPC are dropped; with DROP-FLAGS,
     :role :flags slots are dropped too. A guest of *TRAP-GUESTS* that raises
     on what it reads writes (:trap) first, the conditions or'ed (above).
     MEMORY-MODEL translates guest accesses to HOST's (default:
     HOST-MEMORY-MODEL; the prover passes #'identity)."
    (let* ((sl (or slots (guest-slots isa)))
           (fl (if files files (guest-files isa)))
           (scratch (guest-scratch-registers isa))
           (flag-slots (and drop-flags (guest-flag-slots isa)))
           (ctrl (find-control isa nil))
           (pc-place (and ctrl (getf ctrl :pc)))
           (npc-place (and ctrl (getf ctrl :npc)))
           (*sx-control* (or *sx-control*
                             (and (if static-pc-p static-pc t) (consp pc-place) (cons pc-place nil))))
           (def-npc (let ((d (guest-default-npc isa)))
                      (if *sx-control* (guest-static-pc isa d) d)))
           (mmodel (if mp memory-model (lambda (e) (if host (expr-undef-to-zero (host-memory-model e host isa)) e))))
           ;; a call of the ISA's with an expansion read as it (match.lisp): A64's FP rules
           (*canon-expand-calls* t)
           (*field-widths* (or *field-widths* (guest-field-widths isa insn)))
           (*assume* assume)
           (*pure-fns* (guest-readers isa :extra extra-readers))
           (*static-test-p* #'static-p)
           (*static-guards* nil)
           (*trap-place* (and (member isa *trap-guests*) *guest-trap-place*))
           ;; the calls of a declared address map read as their guarded expressions (frontmem.lisp), an
           ;; instruction then starting with no exception pending
           (body-canon (or canon (guest-predicate-canon isa insn carried)))
           (mapped (multiple-value-list (guest-address-map-body isa body-canon)))
           (body (let* ((exc (and (second mapped) (find-exceptions isa nil)))
                        (b (if exc (cons `(setf ,(core::exct-place exc) 0) (first mapped)) (first mapped))))
                   (if (and npc-place def-npc)
                       (cons `(setf ,npc-place ,def-npc) b)
                       b)))
           ;; a register written whole in one branch and by fields in the other is one value
           ;; (symexec.lisp, SX-FOLD-REGISTERS)
           (w (flet ((run ()
                       (guest-merge-field-writes
                        isa (let ((*sx-field-position* (lambda (place) (field-position isa place))))
                              (guest-flag-view-writes isa (symexec body))))))
                (let* ((w (run))
                       ;; a delay slot's branch: NULLIFY and the target's calls followed under their test
                       (g (guest-control-guards isa w)))
                  (if g (let ((*guarded-effects* (append g *guarded-effects*))) (run)) w))))
           ;; ... and its control writes one branch goal (frontflow.lisp)
           (w (let ((f (guest-branch-fold isa w)))
                (if (stringp f) (return-from guest-effects (guest-effects-fail f)) f)))
           (w (if (second mapped) (guest-address-map-writes isa w) w))
           (call-entries (remove-if-not (lambda (p)
                                          (and (consp (car p)) (eq (caar p) :effect)
                                               (core:find-call (second (car p)))))
                                        w))
           (call-entry (and (= (length call-entries) 1) (first call-entries)))
           (call-info (and call-entry (core:find-call (second (car call-entry)))))
           (call-form (and call-entry (cdr call-entry)))
           (seen nil) (out nil) (trap nil) (guards (reverse *static-guards*)))
      (when (> (length call-entries) 1)
        (return-from guest-effects (guest-effects-fail "two or more calls of the ISA's functions in one instruction")))
      (when (and call-entry
                 (not (and (consp call-form) (eq (car call-form) (core:call-name call-info))
                           (= (length (cdr call-form)) (1+ (length (core:call-params call-info)))))))
        (return-from guest-effects (guest-effects-fail "a call whose form is not its declaration's")))
      ;; each write a result of its own: stores of one width at one address (the 6502's read-modify-write,
      ;; which writes the old value back first) leave memory as the last of them does
      (when *guest-effects-each*
        (let ((stores (remove-if-not (lambda (p) (and (consp (car p)) (eq (car (car p)) :effect)
                                                      (member (second (car p)) '(mem-write wmem-write smem-write))
                                                      (consp (cdr p)) (eq (car (cdr p)) (second (car p)))))
                                     w)))
          (when (and (cdr stores)
                     (every (lambda (p) (and (equal (second (cdr p)) (second (cdr (first stores))))
                                             (equal (third (cdr p)) (third (cdr (first stores))))))
                            (cdr stores)))
            (setq w (remove-if (lambda (p) (and (member p stores) (not (eq p (first stores))))) w)))))
      ;; two stores into a space with a write hook (a DEFMEM :slot space: the SPU's local store) lowered to
      ;; host :space-write: gen.lisp calls the hook once per instruction, for one store. The wide space
      ;; (WMEM-WRITE: A64's STP and ST1-ST4) has no hook, and its stores, as flat memory's and unlowered
      ;; effects, are each kept in execution order
      (when (and host (not (eq mmodel #'identity))
                 (let ((mem (getf host :memory))) (and mem (getf mem :space-write)))
                 (> (count-if (lambda (p) (and (consp (car p)) (eq (car (car p)) :effect)
                                               (eq (second (car p)) 'smem-write)))
                              w)
                    1))
        (return-from guest-effects
          (guest-effects-fail "two or more stores into a space with a write hook (the front takes one)")))
      (dolist (p w)
        (let* ((place (car p)) (v (cdr p))
               (store-p (and (consp place) (eq (car place) :effect)
                             (member (second place) '(mem-write wmem-write smem-write)))))
          (when (or store-p (not (member place seen :test #'equal)))
            (unless store-p (push place seen))
            (let ((target
                    (cond ((eq place :unsupported) :fail)
                          ((and *trap-place* (equal place (list :place *trap-place*))) *guest-trap-place*)
                          ;; a branch goal (GUEST-BRANCH-FOLD): its static target in the pair's terms
                          ((and (guest-branch-target-p place) (eq (car place) :jump-reg)) place)
                          ((guest-branch-target-p place)
                           (list* :branch (guest-state-view isa (second place) :slots sl :files fl) (cddr place)))
                          ((eq (car place) :reg) (list :gpr (second place)))
                          ((and (eq (car place) :effect)
                                (member (second place) '(mem-write wmem-write smem-write)))
                           '(:store))
                          ((and (eq (car place) :effect) (core:find-call (second place))) :call)
                          ((eq (car place) :effect) :fail)
                          ;; a flag as a register (GUEST-FLAG-VIEW-WRITES)
                          ((and (eq (car place) :place) (consp (second place)) (eq (car (second place)) :slot)
                                (assoc (second (second place)) sl))
                           (list :slot (second (second place)) (cdr (assoc (second (second place)) sl))))
                          ((and (eq (car place) :place) (guest-file-of-aref isa (second place) fl))
                           (let ((fp (guest-file-of-aref isa (second place) fl)))
                             (if (and fpr-compat (string= (symbol-name (car fp)) "FPR"))
                                 (list :fpr (guest-state-view isa (cdr fp) :slots sl :files fl :fpr-compat fpr-compat))
                                 (list :rf (car fp) (guest-state-view isa (cdr fp) :slots sl :files fl :fpr-compat fpr-compat)))))
                          ((and (eq (car place) :place) (consp (second place)) (eq (car (second place)) :rf))
                           (let ((r (second place)))
                             (cond ((cddr r)
                                    (let ((s (guest-slot-sym (second r))))
                                      (cond ((and fpr-compat (string= (symbol-name s) "FPR"))
                                             (list :fpr (guest-state-view isa (third r) :slots sl :files fl :fpr-compat fpr-compat)))
                                            ((member s fl)
                                             (list :rf s (guest-state-view isa (third r) :slots sl :files fl :fpr-compat fpr-compat)))
                                            (t :fail))))
                                   ((guest-norm-slot (second r) sl)
                                    (let ((s (guest-norm-slot (second r) sl)))
                                      (cond ((member s flag-slots) :drop)
                                            (t (list :slot s (cdr (assoc s sl)))))))
                                   ((member (second r) scratch :test #'core::same-name-p) :drop)
                                   (t :fail))))
                          ((and (eq (car place) :place) (consp (second place)) (eq (car (second place)) :flag))
                           (let ((s (guest-norm-slot (second (second place)) sl)))
                             (if (equal v (second place))
                                 :drop
                                 (multiple-value-bind (width pos) (field-position isa (second place))
                                   (cond ((and s (integerp pos) (member s flag-slots)) :drop)
                                         ((and s (integerp pos)) (list :field s pos width))
                                         (t :fail))))))
                          ((eq (car place) :place)
                           (let ((s (guest-slot-of-form isa (second place) sl scratch)))
                             (cond ((and s (member s scratch :test #'core::same-name-p)) :drop)
                                   ((and (eq s 'npc) (equal v def-npc)) :drop)
                                   ((and s (member s flag-slots)) :drop)
                                   ((and s (assoc s sl)) (list :slot s (cdr (assoc s sl))))
                                   (t :fail))))
                          (t :fail))))
              (cond ((member target '(:drop :call)))
                    ((or (eq v :unknown) (mentions-p v '(:unknown)))
                     (let ((why (format nil "a value symexec cannot follow: ~S" place)))
                       (if *guest-effects-each* (push (list* :refused place why) out)
                           (return-from guest-effects (guest-effects-fail why)))))
                    ;; the trap conditions: promote purely static conditions into guards;
                    ;; none left (0), or a write of the state they read
                    ((equal target *guest-trap-place*)
                     (let* ((c (guest-trap-value v))
                            (view (guest-state-view isa c :slots sl :files fl :fpr-compat fpr-compat)))
                       (unless (eql c 0)
                         (multiple-value-bind (dyn gs) (guest-split-trap view)
                           (when (eq dyn :always)
                             (return-from guest-effects (guest-effects-fail "trap always holds")))
                           (dolist (g gs) (push g guards))
                           (unless (eql dyn 0)
                             (when (guest-unnamed-state-p dyn sl fl)
                               (return-from guest-effects (guest-effects-fail "trap conditions that read state the pair does not name")))
                             (setq trap (cons target (funcall mmodel dyn))))))))
                    ((and (eq target :fail) (eq (car place) :place)
                          (static-unchanged (second place) v))
                     (let ((g (static-unchanged (second place) v)))
                       (unless (eq g t) (push g guards))))
                    ((eq target :fail)
                     (let ((why (if (equal place '(:effect unsourced)) (format nil "unsourced: ~A" (second v))
                                    (format nil "a write it cannot take: ~S" place))))
                       (if *guest-effects-each* (push (list* :refused place why) out)
                           (return-from guest-effects (guest-effects-fail why)))))
                    (t
                     (let* ((v1 (if call-info
                                    (let* ((rb (core:call-result-bits call-info))
                                           (s (if rb
                                                  (subst-call-expr v call-form (list :call-result (core:call-name call-info) rb))
                                                  v)))
                                      (when (and (null rb) (not (equal (subst-call-expr v call-form :__hit__) v)))
                                        (return-from guest-effects (guest-effects-fail "a call whose value has no result bits")))
                                      (strip-call-exit-guard s target (second place) call-info isa))
                                    v))
                            (view (guest-state-view isa v1 :slots sl :files fl :fpr-compat fpr-compat))
                            ;; wrap slot values to their declared width when all bits are
                            ;; overwritten (e.g. A64 NZCV 4-bit DPB chain) so dead old flags drop
                            (view (if (and (eq (car target) :slot) (mentions-p view '(dpb)))
                                      (let ((d (dpb-drop-dead-base view (third target))))
                                        (if (equal d view) view `(wrap ,(third target) ,d)))
                                      view)))
                       ;; state the pair names no leaf for (a register it left
                       ;; out of its slots): not native
                       (if (guest-unnamed-state-p view sl fl)
                           (if *guest-effects-each*
                               (push (list* :refused target "a value of state the pair does not name") out)
                               (return-from guest-effects (guest-effects-fail "a value of state the pair does not name")))
                           (push (cons target (funcall mmodel view)) out)))))))))
      (setq out (guest-join-writes isa out))
      (when (and (not *guest-effects-each*) (rf-targets-alias-p out *field-widths*))
        (when *sx-alias-fail* (setf (car *sx-alias-fail*) t))
        (return-from guest-effects (guest-effects-fail "two writes to register file slots that may alias")))
      (when call-info
        (let ((fn (core:call-name call-info))
              (arg-writes nil))
          (loop for param in (core:call-params call-info)
                for arg in (cddr call-form)
                for k from 0
                for bits = (third param)
                do (let ((view (funcall mmodel
                                        (guest-state-view isa `(wrap ,bits ,arg) :slots sl :files fl :fpr-compat fpr-compat))))
                     (when (guest-unnamed-state-p view sl fl)
                       (return-from guest-effects (guest-effects-fail "a call argument of state the pair does not name")))
                     (push (cons (list :call-arg fn k bits) view) arg-writes)))
          (setq out (append (nreverse arg-writes)
                            (list (cons (list :call fn)
                                        (list :call fn (core:call-c-name call-info)
                                              (core:call-result-bits call-info)
                                              (core:call-side-effects-summary call-info))))
                            out))))
      ;; the host's own conditions where it leaves the instruction to the interpreter (x86: a quotient
      ;; IDIV cannot hold)
      (when (and trap host (host-entry host :trap-extend nil))
        (setq trap (cons (car trap) (funcall (host-entry host :trap-extend) (cdr trap) out))))
      (values (if trap (cons trap out) out) (nreverse guards))))

  ;; ---- control summaries (step 9's gap G5) ----------------------------------------
  ;; What an instruction does to the control, read from its body as its writes
  ;; are, so that a translator can build the program's graph before it writes
  ;; any code (spvxl.lisp). SYMEXEC runs the body with the default next pc and
  ;; the traps split out (SYMEXEC-TRAPS); the next pc's value, the end
  ;; register's (:role :end) and the control stack's pushes and pops
  ;; (PUSH-TOKEN, POP-TOKEN: effects a test may guard, symexec.lisp) are each
  ;; a tree of tests over the case where the effect is done. The discard
  ;; register's (:role :discard: the fragment is discarded) is the value it
  ;; gets, as the end register's is. The body reads
  ;; its exception place and its end register as 0: a step starts with no
  ;; exception, and a lane that ended runs no more.

  (defun flow-done-value (e done-p)
    "E, a tree of (if c a b) whose leaves DONE-P tells (t where the effect
     is done), as a value: 1 where it is done, else 0"
    (cond ((and (consp e) (eq (car e) 'if) (= (length e) 4))
           (let ((a (flow-done-value (third e) done-p)) (b (flow-done-value (fourth e) done-p)))
             (if (equal a b) a `(if ,(second e) ,a ,b))))
          ((funcall done-p e) 1)
          (t 0)))

  (defun flow-leaves (e)
    "the leaves of E, a tree of (if c a b)"
    (if (and (consp e) (eq (car e) 'if) (= (length e) 4))
        (union (flow-leaves (third e)) (flow-leaves (fourth e)) :test #'equal)
        (list e)))

  (defun guest-flow (isa insn)
    "-> INSN's control summary, a plist: :flow nil for an instruction that
     only falls through; else :branch (cond target) the next pc where COND
     (a value, 1 or 0) is 1, :push (cond kind target), :pop (cond kind), :end
     cond, :discard the value of the register of :role :discard, :traps
     the static tests under which the body raises, or :fail
     why (a string) for a control effect that is not one of these. Each
     expression is over INSN's fields, PC and the state's leaves
     (GUEST-STATE-VIEW)"
    (let* ((ctrl (find-control isa nil))
           (npc-place (and ctrl (getf ctrl :npc)))
           (def-npc (guest-default-npc isa))
           (exc (find-exceptions isa nil))
           (exc-place (and exc (core::exct-place exc)))
           (end-file (find :end (core::find-regs isa nil) :key #'core::rf-role))
           (end-place (and end-file `(,(core::rf-slot end-file) cpu)))
           (disc-file (find :discard (core::find-regs isa nil) :key #'core::rf-role))
           (disc-place (and disc-file `(,(core::rf-slot disc-file) cpu)))
           (zeros (remove nil (list (and exc-place (cons exc-place 0)) (and end-place (cons end-place 0))
                                    (and end-file (cons `(:rf ,(core::rf-name end-file)) 0)))))
           (*assume* nil)
           (*pure-fns* (guest-readers isa))
           (*static-test-p* nil)
           (*static-guards* nil)
           (*field-widths* (guest-field-widths isa insn))
           (slots (guest-slots isa))
           (view (lambda (e) (simp (guest-state-view isa (sublis zeros e :test #'equal) :slots slots))))
           (npc nil) (end nil) (discard nil) (push nil) (pop nil) (data nil))
      (unless (and npc-place def-npc) (return-from guest-flow '(:fail "no next pc (DEFCONTROL)")))
      (multiple-value-bind (w traps) (symexec-traps (cons `(setf ,npc-place ,def-npc) (insn-canon insn)))
        (let ((seen nil))
          (dolist (p w)
            (unless (member (car p) seen :test #'equal)
              (push (car p) seen)
              (let ((place (car p)) (v (cdr p)))
                (cond ((eq place :unsupported) (return-from guest-flow '(:fail "unsupported")))
                      ((or (eq v :unknown) (mentions-p v '(:unknown)))
                       (return-from guest-flow '(:fail "unknown")))
                      ((equal place `(:place ,npc-place)) (setq npc v))
                      ((and end-file (or (equal place `(:place ,end-place))
                                         (equal place `(:place (:rf ,(core::rf-name end-file))))))
                       (setq end v))
                      ((and disc-file (or (equal place `(:place ,disc-place))
                                          (equal place `(:place (:rf ,(core::rf-name disc-file))))))
                       (setq discard v))
                      ((and (consp place) (eq (car place) :effect) (string= (symbol-name (second place)) "PUSH-TOKEN"))
                       (setq push v))
                      ((and (consp place) (eq (car place) :effect) (string= (symbol-name (second place)) "POP-TOKEN"))
                       (setq pop v))
                      ((and (consp place) (eq (car place) :effect)) (return-from guest-flow '(:fail "effect")))
                      (t (push place data)))))))
        (let* ((npc (and npc (funcall view npc)))
               (def (funcall view def-npc))
               (targets (and npc (remove def (flow-leaves npc) :test #'equal)))
               (calls (lambda (e) (remove :none (flow-leaves e))))
               (static-traps (mapcar view traps)))
          (when (or (member :unknown traps) (notevery #'static-p static-traps))
            (return-from guest-flow '(:fail "a trap read at run time")))
          (when (> (length targets) 1) (return-from guest-flow '(:fail "two targets")))
          (when (and push (> (length (funcall calls push)) 1)) (return-from guest-flow '(:fail "two pushes")))
          (when (and pop (> (length (funcall calls pop)) 1)) (return-from guest-flow '(:fail "two pops")))
          (cond ((not (or targets end discard push pop)) '(:flow nil))
                (data '(:fail "a control effect with other writes"))
                (t
                 (let ((pc (and push (first (funcall calls push)))) (oc (and pop (first (funcall calls pop)))))
                   (list :flow t
                         :traps static-traps
                         :branch (and targets
                                      (list (flow-done-value npc (lambda (e) (equal e (first targets))))
                                            (first targets)))
                         :push (and pc (list (funcall view (flow-done-value push (lambda (e) (equal e pc))))
                                             (eval (second pc)) (funcall view (third pc))))
                         :pop (and oc (list (funcall view (flow-done-value pop (lambda (e) (equal e oc))))
                                            (eval (second oc))))
                         :end (and end (funcall view end))
                         :discard (and discard (funcall view discard))))))))))

  ;; ---- lazy :role :flags liveness & dead-flag elision ----------------------------

  (defun guest-flag-target-p (isa target)
    "true when TARGET writes one of ISA's :role :flags slots"
    (and (consp target) (eq (car target) :slot)
         (member (second target) (guest-flag-slots isa))))

  (defun guest-insn-flag-info (isa insn &key slots files extra-readers)
    "-> (values reads writes clobbers) of ISA's :role :flags slots for INSN:
     READS are read by INSN; WRITES are written; CLOBBERS are completely
     overwritten (written without reading their old value, e.g. A64 ADDS/SUBS/ANDS)"
    (let* ((fslots (guest-flag-slots isa))
           (sl (or slots (guest-slots isa)))
           (reads nil) (writes nil) (clobbers nil))
      (when fslots
        (let ((*field-widths* (guest-field-widths isa insn))
              (*uwidth-leaf* (guest-uwidth-leaf-for isa :slots sl))
              (*pure-fns* (guest-readers isa :extra extra-readers)))
          (multiple-value-bind (effects guards)
              (guest-effects isa insn (guest-assumptions insn)
                             :memory-model #'identity :slots sl :files files :extra-readers extra-readers)
            (declare (ignore guards))
            (if (eq effects :fail)
                ;; conservative for unsupported/interpreter instructions: may read all flags, clobbers none
                (setq reads (copy-list fslots))
                (dolist (e effects)
                  (let ((target (car e)) (expr (simp (cdr e))))
                    (dolist (fs fslots)
                      (when (mentions-p expr (list fs))
                        (pushnew fs reads)))
                    (when (and (eq (car target) :slot) (member (second target) fslots))
                      (let ((fs (second target)))
                        (pushnew fs writes)
                        (unless (mentions-p expr (list fs))
                          (pushnew fs clobbers))))))))))
      (values (nreverse reads) (nreverse writes) (nreverse clobbers))))

  (defun block-live-flags (isa insns &key (exit-live t) slots files extra-readers)
    "backwards liveness over INSNS (a list of INSN-INFO structs) for ISA's
     :role :flags slots -> a list of live-out flag-slot lists, one per insn.
     When EXIT-LIVE is true (default), flags are assumed live at block exit."
    (let* ((fslots (guest-flag-slots isa))
           (live (if exit-live (copy-list fslots) nil))
           (out nil))
      (dolist (insn (reverse insns) out)
        (push (copy-list live) out)
        (multiple-value-bind (reads writes clobbers)
            (guest-insn-flag-info isa insn :slots slots :files files :extra-readers extra-readers)
          (declare (ignore writes))
          (setq live (union reads (set-difference live clobbers)))))))

  (defun plan-cost-with-host (plan kind host)
    "cost of PLAN of KIND under HOST's cost model (for dead-flag cost accounting)"
    (let ((tcost (host-entry host :cost))
          (lcost (host-entry host :leaf-cost nil)))
      (labels ((walk (p k)
                 (cond ((null p) 0)
                       ((eq (car p) :leaf) (if lcost (funcall lcost (second p) k) 0))
                       ((eq (car p) :static) (max (walk (third p) k) (walk (fourth p) k)))
                       (t (+ (funcall tcost (second p) (third p))
                             (loop for c in (cddddr p) for ok in (fourth p) sum (walk c ok)))))))
        (walk plan kind))))

  (defun variant-for-live-flags (isa host variant live-flags)
    "VARIANT with any write to a :role :flags slot NOT in LIVE-FLAGS dropped
     (zero host instructions, zero cost). Returns (cost guards active-writes assume)."
    (destructuring-bind (cost guards writes assume) variant
      (declare (ignore cost))
      (let* ((*prove-isa* isa)
             (*isel-host* host)
             (kept (remove-if (lambda (w)
                                (and (guest-flag-target-p isa (car w))
                                     (not (member (second (car w)) live-flags))))
                              writes))
             (new-cost (loop for (target . plan) in kept
                             sum (plan-cost-with-host plan (write-kind target) host))))
        (list new-cost guards kept assume))))

  (defun variant-dead-flags-cost (isa host variant)
    "cost of VARIANT when all :role :flags slots are dead (0 for flag writes)"
    (first (variant-for-live-flags isa host variant nil)))

  ;; ---- predicates (DEFPREDICATE: guarded-block condition & carried state) ------
  ;; An ISA with a predicate field (A32's cond, Thumb B<c>'s own cond) or a
  ;; carried block predicate state (Thumb's ITSTATE) plans its unconditional
  ;; body here, while the recompiler's block glue emits the predicate test
  ;; before the plan.

  (defun guest-predicate-carried-sym (pred)
    "canonical :isel symbol for PRED's :carried static state variable"
    (guest-slot-sym (getf (getf pred :carried) :name)))

  (defun guest-predicate-carried-p (isa insn)
    "true when INSN's canonical body reads a field of ISA's :carried predicate state"
    (let* ((pred (find-predicate isa))
           (cfields (and pred (getf (getf pred :carried) :fields))))
      (when cfields
        (labels ((walk (x)
                   (cond ((atom x) nil)
                         ((eq (car x) 'quote) nil)
                         ((guest-predicate-carried-field-p x cfields) t)
                         (t (or (walk (car x)) (walk (cdr x)))))))
          (walk (insn-canon insn))))))

  (defun guest-predicate-canon (isa insn &optional (carried-val 0))
    "INSN's canonical body with ISA's predicate holding (field at :uncond or
     (test field) -> t for :own-cond) and :carried state reads folded to CARRIED-VAL"
    (let ((pred (find-predicate isa)))
      (if (null pred)
          (insn-canon insn)
          (let* ((pf (guest-predicate-field isa insn))
                 (own (and pf (getf (insn-props insn) :own-cond)))
                 (test (getf pred :test))
                 (uncond (getf pred :uncond))
                 (carried (getf pred :carried))
                 (cfields (and carried (getf carried :fields)))
                 (val (or carried-val 0))
                 (body (if (and own test)
                           (let ((*isa-context* isa))
                             (canon-insn-word insn (mapcar #'canon (subst t (list test pf) (insn-body insn) :test #'equal))))
                           (insn-canon insn))))
            (if (and (or (null pf) own (null uncond)) (null cfields))
                body
                (labels ((walk (x)
                           (cond ((and pf (not own) uncond (eq x pf)) uncond)
                                 ((atom x) x)
                                 ((eq (car x) 'quote) x)
                                 ((and cfields (guest-predicate-carried-field-p x cfields))
                                  (let ((hit (guest-predicate-carried-field-p x cfields))
                                        (w (field-position isa x)))
                                    (if (integerp w) (ldb (byte w (third hit)) val) x)))
                                 ((eq (car x) 'setf)
                                  (cons 'setf (loop for (p v) on (cdr x) by #'cddr append (list p (walk v)))))
                                 ((symbolp (car x)) (cons (car x) (mapcar #'walk (cdr x))))
                                 (t (mapcar #'walk x)))))
                  (walk body)))))))

  (defun guest-predicate-carried-cases (isa insn)
    "representative static values and guards ((val guards) ...) for ISA's
     :carried predicate on INSN, coalescing cases with identical writes"
    (let* ((pred (find-predicate isa))
           (carried (and pred (getf pred :carried))))
      (if (not (and carried (guest-predicate-carried-p isa insn)))
          (list (list nil nil))
          (let* ((cname (guest-predicate-carried-sym pred))
                 (cvar (getf carried :name))
                 (cases (getf carried :cases))
                 (assumes (guest-variant-assumptions insn))
                 (writes (mapcar (lambda (c)
                                   (let ((*pure-fns* (guest-readers isa))
                                         (canon (guest-predicate-canon isa insn (first c))))
                                     (mapcar (lambda (a)
                                               (guest-writes insn a :canon canon :static-pc t))
                                             assumes)))
                                 cases)))
            (flet ((fix (gs) (subst cname cvar gs))
                   (same (a b) (every #'alpha-equal a b)))
              (cond ((every (lambda (w) (same w (first writes))) (cdr writes))
                     (list (list nil nil)))
                    ((and (> (length cases) 2)
                          (getf carried :active-guard)
                          (every (lambda (w) (same w (second writes))) (cddr writes)))
                     (list (list (first (first cases)) (fix (second (first cases))))
                           (list (first (second cases)) (list (fix (getf carried :active-guard))))))
                    (t (mapcar (lambda (c) (list (first c) (fix (second c)))) cases))))))))

  (defun guest-predicate-carried-written (isa insn)
    "static expression of the :carried value INSN writes (e.g. Thumb IT), or nil"
    (let* ((pred (find-predicate isa))
           (carried (and pred (getf pred :carried)))
           (cfields (and carried (getf carried :fields))))
      (when cfields
        (let* ((*pure-fns* (guest-readers isa))
               (*assume* (guest-assumptions insn))
               (*field-widths* (guest-field-widths isa insn))
               (*static-test-p* #'static-p)
               (*static-guards* nil)
               (w (symexec (guest-predicate-canon isa insn 0)))
               (parts (loop for cf in cfields
                            for val = (cdr (find-if (lambda (p)
                                                      (and (consp (car p)) (eq (caar p) :place)
                                                           (guest-predicate-carried-field-p (second (car p)) (list cf))))
                                                    w))
                            collect (and val (static-p val) (list (third cf) val)))))
          (when (every #'identity parts)
            (simp (cons 'logior (loop for (shift expr) in parts collect `(ash ,expr ,shift)))))))))

  (defun guest-predicate-uncond-codes (isa)
    "condition code values of ISA's predicate test that simplify to constant 1"
    (let* ((pred (find-predicate isa))
           (test (and pred (getf pred :test)))
           (w (and pred (or (getf pred :width) 4))))
      (when test
        (let ((*pure-fns* (guest-readers isa)))
          (loop for c below (ash 1 w)
                for form = (let ((core::*isa-context* isa)) (canon `(b2i (,test ,c))))
                for v = (cdr (assoc 'result (symexec (list `(setq result ,form)))))
                when (eql (simp (guest-state-view isa v)) 1)
                  collect c)))))

  (defun guest-predicate-plans (isa host)
    "((c cost plan expr) ...) on HOST for each conditional predicate value c of ISA"
    (let* ((pred (find-predicate isa))
           (test (and pred (getf pred :test)))
           (w (and pred (or (getf pred :width) 4)))
           (sl (guest-slots isa))
           (hw (host-entry host :gpr-width 64)))
      (when test
        (with-isel-host (host)
          (let* ((*static-p* #'static-p)
                 (*uwidth-leaf* (guest-uwidth-leaf-for isa :slots sl))
                 (*pure-fns* (guest-readers isa))
                 (*prove-isa* isa)
                 (*field-widths* (list (cons 'pc (or (guest-pc-width isa) 64))))
                 (memo (make-hash-table :test 'equal))
                 (*tile-source* (let ((source *tile-source*)
                                      (narrow (host-entry host :narrow-tiles nil))
                                      (mine nil))
                                  (lambda ()
                                    (or mine (setq mine (guest-tiles isa source :slots sl :narrow narrow)))))))
            (loop for c below (ash 1 w)
                  for form = (let ((core::*isa-context* isa)) (canon `(b2i (,test ,c))))
                  for v = (cdr (assoc 'result (symexec (list `(setq result ,form)))))
                  for view = (simp (guest-state-view isa v :slots sl))
                  unless (eql view 1)
                    collect (let ((e (simp (rewrite-normal view '(bit-complement b2i-is-one one-minus-is-one b2i-is-zero not-equal)))))
                              (multiple-value-bind (cost plan) (cover (static-split (simp `(wrap ,hw ,e))) :i64 nil memo)
                                (list c cost plan view)))))))))

  ;; ---- generic front, search, verification and SAT proof -------------------------

  ;; ---- seeds ---------------------------------------------------------------------------------
  ;; A seed (SLOT POS WIDTH VALUE) is a field of a state slot the pair leaves
  ;; out that a machine declares a value of (PowerPC's FPSCR[RN], 0 at reset
  ;; and in every game seen: ppcx86.lisp's *PPU-SEEDS*). An instruction that
  ;; reads that slot only through the field is planned with the field folded
  ;; to the value (Liz's reading (a)): its variant carries the guard (seed
  ;; SLOT POS WIDTH VALUE), which the emitter checks when the instruction
  ;; runs, the interpreter taking it where the field differs (src/rec/gen.lisp,
  ;; GEN-EMITTER), and which the proof and the samples hold the plans to.

  (defun guest-seeded-effects (isa insn assume seeds &key host (memory-model nil mp) slots files extra-readers
                                                         drop-flags fpr-compat (carried 0))
    "-> GUEST-EFFECTS of INSN with the slots of SEEDS among SLOTS and their fields
     folded, and the seed guards the effects read; :fail when they read such a
     slot that is none of SLOTS otherwise than through a seed's field, or write
     it (or read none: the plain effects are the instruction's then)"
    (let* ((*sx-seeds* seeds)
           (*sx-seeds-used* (list nil))
           (extra (loop for sd in seeds
                        for sl = (find-if (lambda (s) (core::same-name-p (car s) (first sd))) (guest-slots isa))
                        when (and sl (not (assoc (car sl) slots))) collect sl))
           (keys (append (list :host host :slots (append slots extra) :files files :extra-readers extra-readers
                               :drop-flags drop-flags :fpr-compat fpr-compat :carried carried)
                         (and mp (list :memory-model memory-model)))))
      (multiple-value-bind (effects static) (apply #'guest-effects isa insn assume keys)
        (if (eq effects :fail)
            (values :fail nil)
            (let* ((used (union (car *sx-seeds-used*)
                                (remove-if-not (lambda (sd) (mentions-slot-p (mapcar #'cdr effects) (first sd))) seeds)
                                :test #'equal))
                   ;; the field's value folded through what reads it (FPSCR[RN]'s choice of a mode)
                   (folded (mapcar (lambda (e) (cons (car e) (simp (static-fold (simp (cond-as-if (let-inline (seed-fold (cdr e) used))))))))
                                   effects)))
              (if (or (null used)
                      ;; a slot the pair leaves out is no leaf of its plans: nothing may read it but through
                      ;; the seed's field. One the pair holds (the SPU's FPSCR, whose flags its doubles or
                      ;; into it) is read as any other slot; the field's guard is the variant's all the same
                      (some (lambda (sd) (and (find-if (lambda (x) (core::same-name-p (car x) (first sd))) extra)
                                              (mentions-slot-p (mapcar #'cdr folded) (first sd))))
                            used)
                      (some (lambda (e) (and (eq (car (car e)) :slot)
                                             (some (lambda (x) (core::same-name-p (car x) (second (car e)))) extra)))
                            folded))
                  (values :fail nil)
                  (values folded static (mapcar (lambda (sd) (cons 'seed sd)) used))))))))

  (defconstant +front-split-bits+ 4
    "the most bits of fields GUEST-FRONT splits one instruction on, a variant for each of their values")

  (defun front-split-fields (insn tests assume split)
    "((field . width) ...): the fields of INSN, in its field order, that TESTS (static tests whose branches
     store a different number of times, *SX-COUNT-TESTS*) read and neither ASSUME nor SPLIT (the fields split
     on so far, (field . value) ...) give a value; nil when there are none or when they and SPLIT's hold more
     than +FRONT-SPLIT-BITS+ bits"
    (let* ((given (append split assume))
           (fields (loop for f in (insn-fields insn)
                         when (and (not (assoc (first f) given))
                                   (some (lambda (x) (static-mentions-p x (first f))) tests))
                           collect (cons (first f) (third f))))
           (bits (+ (reduce #'+ fields :key #'cdr)
                    (reduce #'+ split :key (lambda (a) (third (find (car a) (insn-fields insn) :key #'first)))))))
      (and fields (<= bits +front-split-bits+) fields)))

  (defun front-target-leaf (target)
    "leaf expression reading TARGET's own value, or nil"
    (case (car target)
      (:gpr (list :reg (second target)))
      (:rf target)
      (:slot (list :slot (second target)))
      (t nil)))

  (defun front-small-split-field (insn assume split effects alias-fail depth)
    "a tested 2-bit non-flag/non-mode/non-register field of INSN to split on when EFFECTS
     failed on aliasing :rf targets (depth < 1) or has a non-NPC write unchanged under a
     static test of that field (depth < 2), bounded by +FRONT-SPLIT-BITS+"
    (let* ((given (append split assume))
           (sbits (reduce #'+ split :key (lambda (a) (third (find (car a) (insn-fields insn) :key #'first)))))
           (regs (guest-register-fields insn))
           (free (when (<= (+ sbits 2) +front-split-bits+)
                   (remove-if-not (lambda (f)
                                    (let ((spec (find f (insn-fields insn) :key #'first)))
                                      (and spec (= (third spec) 2)
                                           (not (assoc f given))
                                           (not (guest-flag-field-p insn f))
                                           (not (guest-mode-field-p insn f))
                                           (not (member f regs)))))
                                  (tested-insn-fields (mapcar #'first (insn-fields insn)) (insn-canon insn))))))
      (cond ((null free) nil)
            ((eq effects :fail) (and alias-fail (< depth 1) (first free)))
            ((< depth 2)
             (find-if (lambda (f)
                        (some (lambda (e)
                                (let* ((leaf (and (not (and (consp (car e)) (eq (caar e) :slot)
                                                            (eq (second (car e)) 'npc)))
                                                  (front-target-leaf (car e))))
                                       (g (and leaf (static-unchanged leaf (cdr e)))))
                                  (and g (not (eq g t)) (mentions-p g (list f)))))
                              effects))
                      free))
            (t nil))))

  (defun guest-front (isa host &key no-stores slots files extra-readers drop-flags fpr-compat seeds (combine 1))
    "front function (insn -> ((assume effects guards seed-guards) ...)) for
     SEARCH-VARIANTS, driven entirely from ISA's declarations; with SEEDS, an
     instruction its slots leave out is planned under them (above). A test
     of small fields that chooses how many times the instruction stores
     (A64's ST1-ST4 of multiple structures: a store for each lane, their
     count by size) makes the store :UNKNOWN (symexec.lisp,
     *SX-COUNT-TESTS*): the instruction is then planned at each value of
     those fields (FRONT-SPLIT-FIELDS), each value a variant whose guards
     are (= field value), and a value whose effects the front takes none of
     (an encoding that raises) is no variant: the interpreter runs it. COMBINE:
     the most field changes one variant makes. At 1, each change alone (a flag
     set, a register its special); above, also every set of up to COMBINE of
     the changes that alone give other effects than the base's (an SM53 FFMA
     with neg-b and sat), after those, so the variants of 1 keep their order.
     COMBINE may instead be lists of field names, the sets the pair plans
     together: then only a set of changes that one list holds all the fields of"
    (let* ((sl (or slots (guest-slots isa)))
           (fl (if files files (guest-files isa)))
           (pred (find-predicate isa))
           (cname (and pred (getf pred :carried) (guest-predicate-carried-sym pred))))
      (lambda (insn)
        (let* ((seen nil) (out nil)
               (singles (guest-variant-assumptions insn))
               (base (first singles))
               (most (if (listp combine) (reduce #'max (mapcar #'length combine) :initial-value 1) combine))
               (combine-ok (and (listp host) (getf host :combine-ok))))
          (dolist (cv (guest-predicate-carried-cases isa insn) (nreverse out))
            (destructuring-bind (cval cguards) cv
              (let ((changes nil) (base-effects :fail) (single-effects nil))
                (labels ((variant (assume &optional split (depth 0))
                           ;; ASSUME's effects (:fail for none), a variant when no other had them. SPLIT ((field .
                           ;; value) ...): the fields the variant is planned at one value each, its guards
                           ;; (FRONT-SPLIT-FIELDS: a test of them chooses how many times it stores)
                           (multiple-value-bind (effects static-guards seed-guards tests alias-fail)
                               (let ((keys (list :host host :slots sl :files fl :extra-readers extra-readers
                                                 :drop-flags drop-flags :fpr-compat fpr-compat :carried cval))
                                     (at (append split assume))
                                     (*sx-count-tests* (list nil))
                                     (*sx-alias-fail* (list nil)))
                                 (multiple-value-bind (e st) (apply #'guest-effects isa insn at keys)
                                   (multiple-value-bind (e st sg)
                                       (cond ((and (eq e :fail) seeds)
                                              (apply #'guest-seeded-effects isa insn at seeds keys))
                                             ;; a seed's slot the pair holds (the SPU's FPSCR, its moves native): an
                                             ;; instruction reading it only through the seeds' fields is planned under them
                                             ((and seeds (listp e) (seeds-read-p e seeds))
                                              (multiple-value-bind (se sst sg)
                                                  (apply #'guest-seeded-effects isa insn at seeds keys)
                                                (if (eq se :fail) (values e st nil) (values se sst sg))))
                                             (t (values e st nil)))
                                     (values e st sg (car *sx-count-tests*) (car *sx-alias-fail*)))))
                             (let* ((more (and (eq effects :fail) (front-split-fields insn tests assume split)))
                                    (small (and (null more)
                                                (front-small-split-field insn assume split effects alias-fail depth))))
                               (cond
                                 ;; a store whose count a test of small fields chooses: a variant for each value of them
                                 (more
                                  (let ((got :fail))
                                    (dotimes (k (ash 1 (reduce #'+ more :key #'cdr)) got)
                                      (let* ((pos 0)
                                             (vals (mapcar (lambda (f) (prog1 (cons (car f) (ldb (byte (cdr f) pos) k))
                                                                         (incf pos (cdr f))))
                                                           more))
                                             (e (variant assume (append split vals) (1+ depth))))
                                        (when (eq got :fail) (setq got e))))))
                                 ;; a 2-bit selector field (e.g. VFP size) picking which register file slot is written
                                 (small
                                  (let ((got :fail))
                                    (dotimes (v 4 got)
                                      (let ((e (variant assume (append split (list (cons small v))) (1+ depth))))
                                        (when (eq got :fail) (setq got e))))))
                                 (t
                                  ;; a split variant is new where no other of its split values had its effects
                                  ;; under guards that already cover this assumption
                                  (let* ((key (list* cval split effects))
                                         (full (let ((f (append split assume)))
                                                 (if cval (append f (list (cons cname cval))) f)))
                                         (dup (and (not (eq effects :fail))
                                                   (some (lambda (e)
                                                           (and (equal (car e) key)
                                                                (let* ((gs (funcall (cdr e)))
                                                                       (*assume* full))
                                                                  (every (lambda (g) (not (eq (fold-test g) :false)))
                                                                         gs))))
                                                         seen))))
                                    (unless (or (eq effects :fail)
                                                dup
                                                (and no-stores (assoc :store effects :test #'equal)))
                                      (let* ((gcell (list nil))
                                             (gfn (let ((a assume) (sp split) (s static-guards) (cg cguards)
                                                        (cv-val cval) (gc gcell))
                                                    (lambda ()
                                                      (or (car gc)
                                                          (setf (car gc)
                                                                (let ((*pure-fns* (guest-readers isa :extra extra-readers)))
                                                                  (flet ((writes (i a)
                                                                           ;; read as GUEST-EFFECTS reads the body: a test of fields alone
                                                                           ;; decided, its raising branch left out (A64's register-offset STR,
                                                                           ;; undefined for option<1> = 0), a trap on data a trap condition.
                                                                           ;; Raw, such a store is :UNKNOWN whatever the fields, so no change
                                                                           ;; of one (Rt the zero register) would make a guard. The split
                                                                           ;; fields stay their values: their guards are the variant's own
                                                                           (let ((*field-widths* (guest-field-widths isa i))
                                                                                 (*static-test-p* #'static-p) (*static-guards* nil)
                                                                                 (*trap-place* (and (member isa *trap-guests*) *guest-trap-place*)))
                                                                             (guest-writes i (append sp a) :canon (guest-predicate-canon isa i cv-val)
                                                                                           :static-pc t))))
                                                                    (append cg
                                                                            (mapcar (lambda (f) `(= ,(car f) ,(cdr f))) sp)
                                                                            (guest-guards insn #'writes a)
                                                                            s)))))))))
                                        (push (cons key gfn) seen)
                                        (push (list full effects gfn seed-guards) out))))
                                  effects))))))
                  (let ((tried (copy-list singles)))
                    (dolist (assume singles)
                      (let ((effects (variant assume)))
                        ;; which changes alter the effects: only where sets of them are tried
                        (when (> most 1)
                          (cond ((eq assume base) (setq base-effects effects))
                                ;; a single's change is its first assumption (GUEST-VARIANT-ASSUMPTIONS)
                                ((or (not (equal effects base-effects))
                                     (and (listp combine)
                                          (some (lambda (set) (member (caar assume) set)) combine)))
                                 (unless (eq effects :fail)
                                   (push (cons (car assume) effects) single-effects))
                                 (when (or (not (eq effects :fail)) (eq base-effects :fail))
                                   (push (car assume) changes)))))))
                    ;; for predicated ISAs (e.g. A32/Thumb P/U/W and R15 + S/P/U/W combos),
                    ;; try tested flag combinations and pair them with register-special assumptions
                    (when pred
                      (let* ((tflags (guest-tested-flag-fields insn))
                             (nflags (length tflags))
                             (flag-combos
                               (when (<= 1 nflags 5)
                                 (loop for bits from 1 below (ash 1 nflags)
                                       collect (loop for f in tflags for k from 0
                                                     when (logbitp k bits) collect (cons f 1)))))
                             (special-diffs
                               (loop for s in (cdr singles)
                                     for diff = (remove-if (lambda (a)
                                                             (let ((b (assoc (car a) base)))
                                                               (and b (eql (cdr a) (cdr b)))))
                                                           s)
                                     when (and diff (not (some (lambda (d) (member (car d) tflags)) diff)))
                                       collect diff))
                             (extras nil))
                        (dolist (fc flag-combos)
                          (when (cdr fc)
                            (push (append fc (remove-if (lambda (a) (assoc (car a) fc)) base)) extras)))
                        (dolist (sd special-diffs)
                          (dolist (fc flag-combos)
                            (let ((over (append sd fc)))
                              (push (append over (remove-if (lambda (a) (assoc (car a) over)) base)) extras))))
                        (dolist (assume (nreverse extras))
                          (unless (member assume tried :test #'equal)
                            (push assume tried)
                            (variant assume))))))
                  (when (> most 1)
                    (dolist (assume (guest-combined-assumptions base (reverse changes) most
                                                                (and (listp combine) combine)))
                      (when (or (null combine-ok)
                                (let ((diff (remove-if (lambda (a)
                                                         (let ((b (assoc (car a) base)))
                                                           (and b (eql (cdr a) (cdr b)))))
                                                       assume)))
                                  (funcall combine-ok diff base-effects single-effects)))
                        (variant assume))))))))))))

  (defvar *guest-tile-sets* nil "((tiles wide space . kept) ...): GUEST-TILES's results")

  (defun guest-tiles (isa tiles &key slots files narrow (wide :pair))
    "the tiles of TILES (a function: a host table's) that the pair's leaves can use: the
     128-bit ones only when ISA's general registers, one of SLOTS or one of
     the files FILES is wider than 64 bits (WIDE :pair; t or nil says it), a
     declared space's only when its DEFMEM has one, the flat memory's only
     when it has none. The cover then tries, for a guest of general registers
     and flat memory, the tiles it tried before there were others; with NARROW
     (the table's :narrow-tiles: its tiles without the 128-bit ones) such a
     guest's are made from it, and the others are never made"
    (let* ((wide (and (if (eq wide :pair)
                          (or (some (lambda (s) (and (integerp (cdr s)) (> (cdr s) 64))) slots)
                          (some (lambda (f)
                                  (and (or (eq (core::rf-role f) :gpr)
                                           (member (guest-slot-sym (core::rf-name f)) files))
                                       (let ((w (let ((core::*isa-context* isa))
                                                  (core::static-value (core::rf-width f) nil))))
                                         (and (integerp w) (> w 64)))))
                                (core::find-regs isa nil)))
                          wide)
                      t))
           (space (and (getf (core::find-mem isa nil) :space) t))
           (tiles (funcall (if (and narrow (not wide)) narrow tiles)))
           (hit (find-if (lambda (e) (and (eq (first e) tiles) (eq (second e) wide) (eq (third e) space)))
                         *guest-tile-sets*)))
      (if hit
          (cdddr hit)
          (let ((kept (remove-if (lambda (tl)
                                   (let ((op (getf tl :op)))
                                     (or (and (not wide)
                                              (or (member (getf tl :rkind) '(:v128 :k64))
                                                  (some (lambda (k) (member k '(:v128 :k64))) (getf tl :okinds))))
                                         (and (consp op) (eq (car op) (if space :mem :smem))))))
                                 tiles)))
            (push (list* tiles wide space kept) *guest-tile-sets*)
            kept))))

  (defun guest-wide-state-p (isa items slots files)
    "do the front's ITEMS ((assume effects ...) ...) read or write state wider than 64 bits: a
     register of such a file of FILES, or a slot of SLOTS that wide?"
    (let* ((width (lambda (f) (let ((core::*isa-context* isa)) (core::static-value (core::rf-width f) nil))))
           (wide-files (loop for f in (core::find-regs isa nil)
                             for w = (funcall width f)
                             when (and (integerp w) (> w 64) (member (guest-slot-sym (core::rf-name f)) files))
                               collect (guest-slot-sym (core::rf-name f))))
           (wide-gprs (some (lambda (f) (and (eq (core::rf-role f) :gpr)
                                             (let ((w (funcall width f))) (and (integerp w) (> w 64)))))
                            (core::find-regs isa nil)))
           (wide-slots (loop for s in slots when (and (integerp (cdr s)) (> (cdr s) 64)) collect (car s))))
      (labels ((wide-p (x)
                 (cond ((atom x) nil)
                       ((eq (car x) 'quote) nil)
                       ((and wide-gprs (member (car x) '(:reg :gpr))) t)
                       ((and (eq (car x) :rf) (cddr x) (symbolp (second x)))
                        (or (member (guest-slot-sym (second x)) wide-files) (wide-p (third x))))
                       ((and (eq (car x) :slot) (symbolp (second x))) (member (second x) wide-slots))
                       (t (or (wide-p (car x)) (wide-p (cdr x)))))))
        (some (lambda (item) (and (listp (second item)) (wide-p (second item)))) items))))

  (defun guest-memo (isa insn memos)
    (let ((k (sort (mapcar (lambda (f) (format nil "~A:~D" (car f) (cdr f)))
                           (guest-field-widths isa insn))
                   #'string<)))
      (or (gethash k memos) (setf (gethash k memos) (make-hash-table :test 'equal)))))

  ;; ---- a pair's search, limited -------------------------------------------------

  (defvar *pair-search-limit* 3600
    "the seconds a pair's plan search may take where a build asks for it (the
     kit's lowering searches the PPU's and the SPU's): one past it stops with
     the pair and the limit said, where a build would seem to hang (the SPU's
     isel suites get the same hour)")

  (defvar *pair-search* nil "the pair whose search runs and when it began: (what microseconds), or nil")

  ;; A pair's plans follow from what ctil read before the search (the descriptions, the cost model,
  ;; the build's switches) and from ctil itself. The build's search cache (XSPE_SEARCH_CACHE,
  ;; cmake/searchcache.cmake) keeps them under the digest of all of that (%INPUT-DIGEST, ctil's
  ;; digest.c): a test or a build that read the same takes them from there; a change to any input is
  ;; another digest, and the search runs whole.

  (defun search-cache-file (what)
    "the file of WHAT's search in the build's search cache, after what ctil read so far; nil when the
     build keeps none (XSPE_SEARCH_CACHE=OFF)"
    (let ((dir (%setting "search-cache")))
      (and dir (string/= dir "") (format nil "~A/~A.lisp" dir (%input-digest what)))))

  (defun pair-search (what search &key (cache-file nil cache-file-p))
    "SEARCH called for WHAT's plans, stopped past *PAIR-SEARCH-LIMIT* seconds (GUEST-SEARCH checks it);
     the plans the build's search cache holds for this search when it has them (SEARCH-CACHE-FILE, or
     CACHE-FILE when computed ahead), and kept there when not: refused when their printed form does
     not read back the same"
    (let* ((file (if cache-file-p cache-file (search-cache-file what)))
           (kept (and file (%cache-read file))))
      (if kept
          (search-cache-plans kept)
          (let ((plans (let ((*pair-search* (list what (get-internal-real-time)))) (funcall search))))
            (when file
              (let ((text (search-cache-text plans)))
                (unless (same-plans-p (search-cache-plans text) plans)
                  (error "isel: the ~A plans do not read back as they print: the search cache cannot keep them"
                         what))
                (%cache-write file text)))
            plans))))

  (defparameter *auto-pair-default-limit* 900
    "the clock's stop of each instruction of an auto pair that declares none (autopair.lisp,
     *AUTO-PAIR-LIMIT*)")

  (defun auto-pair-what (what &key (strategy :cover) limit addr-slots narrow-scalar)
    "WHAT, the name an auto pair's plans are kept under in the search cache, with its search's STRATEGY,
     clock (LIMIT), ADDR-SLOTS and NARROW-SCALAR where they are not the defaults (:cover,
     *AUTO-PAIR-DEFAULT-LIMIT*, nil, nil), so that plans searched otherwise are kept apart (AUTO-PAIR-PLANS,
     RUN-SHARDED-PLANS)"
    (let* ((what (if (eq strategy :cover) what (format nil "~A (~(~A~))" what strategy)))
           (what (if (or (null limit) (eql limit *auto-pair-default-limit*)) what (format nil "~A (~D s)" what limit)))
           (what (if addr-slots
                     (format nil "~A (addr:~{ ~A~})" what
                             (mapcar (lambda (a) (if (symbolp a) (symbol-name a) a)) addr-slots))
                     what)))
      (if narrow-scalar (format nil "~A (narrow scalar)" what) what)))

  (defun run-sharded-plans (specs)
    "Run or load sharded plan searches for SPECS, each a plist:
       (:key STRING :what STRING :isa SYMBOL :parts N :search FN :var SYMBOL
        [:auto BOOL :strategy S :limit L :addr-slots A :narrow-scalar B])
     An :auto spec's search is an auto pair's (AUTO-PAIR-PLANS, given the cache file): its cache key names its
     STRATEGY, LIMIT, ADDR-SLOTS and NARROW-SCALAR where they are not the defaults (AUTO-PAIR-WHAT), as
     AUTO-PAIR-PLANS's does.
     Computes every shard's search-cache file path BEFORE reading (%setting \"search-part\") or
     (%setting \"search-pair\"), so parallel fixture shards and full downstream runs share identical
     %input-digest keys. When search-part is set (matching :key if search-pair is given), runs only
     that shard into the search cache and returns NIL; otherwise loads/searches all shards (of the
     search-pair's spec alone when it is given), merges them in ISA instruction-index order into :var,
     and returns T."
    (let* ((prepared
             (loop for sp in specs
                   for parts = (getf sp :parts 1)
                   for what = (if (getf sp :auto)
                                  (auto-pair-what (getf sp :what) :strategy (getf sp :strategy :cover)
                                                                  :limit (getf sp :limit)
                                                                  :addr-slots (getf sp :addr-slots)
                                                                  :narrow-scalar (getf sp :narrow-scalar))
                                  (getf sp :what))
                   for labels = (loop for k from 0 below parts
                                      collect (if (= parts 1) what (format nil "~A, part ~D of ~D" what (1+ k) parts)))
                   for files = (loop for lbl in labels collect (search-cache-file lbl))
                   collect (list* :labels labels :files files sp)))
           (only (%setting "search-part"))
           (target (%setting "search-pair"))
           (pick (and target (or (find target prepared :key (lambda (s) (getf s :key)) :test #'string=)
                                 (error "isel: unknown search-pair ~S" target)))))
      (flet ((run-one (sp k)
               (let ((lbl (nth k (getf sp :labels)))
                     (file (nth k (getf sp :files)))
                     (parts (getf sp :parts 1))
                     (fn (getf sp :search)))
                 (if (getf sp :auto)
                     (funcall fn k parts file)
                     (pair-search lbl (lambda () (funcall fn k parts)) :cache-file file)))))
        (if only
            (let ((sp (cond (pick)
                            ((= (length prepared) 1) (first prepared))
                            (t (error "isel: search-part=~A requires search-pair when multiple specs exist" only))))
                  (k (parse-integer only)))
              (unless (and (>= k 0) (< k (getf sp :parts 1)))
                (error "isel: search-part ~D out of range [0, ~D) for ~A" k (getf sp :parts 1) (getf sp :key)))
              (run-one sp k)
              nil)
            (progn
              (dolist (sp (if pick (list pick) prepared) t)
                (let* ((parts (getf sp :parts 1))
                       (isa (getf sp :isa))
                       (all (loop for k from 0 below parts collect (run-one sp k)))
                       (merged (if (getf sp :auto)
                                   (cons (sort-plans-by-insn isa (loop for a in all append (car a)))
                                         (sort-plans-by-insn isa (loop for a in all append (cdr a))))
                                   (sort-plans-by-insn isa (apply #'append all)))))
                  (setf (symbol-value (getf sp :var)) merged))))))))

  (defun pair-search-check (done total)
    "before the next instruction's search: an error when the pair's search ran
     past its limit, with DONE of TOTAL instructions searched"
    (when (and *pair-search* (> done 0)
               (>= (- (get-internal-real-time) (second *pair-search*))
                   (* *pair-search-limit* internal-time-units-per-second)))
      (error "isel: the ~A plans' search ran past its limit of ~D s, ~D of ~D instructions searched"
             (first *pair-search*) *pair-search-limit* done total)))

  (defvar *guest-search-effort-log* nil
    "true: GUEST-SEARCH prints each instruction's work (the steps its search took, EFFORT-CHECK's count),
     to choose a budget or to see that two runs did the same work")

  (defun guest-search-entry (name why items variants &optional uncovered)
    "GUEST-SEARCH's entry of instruction NAME: (name variant ...), or with WHY and no variant (name :refused
     reason), ITEMS the front's cases. With WHY and UNCOVERED, the targets of the writes the search had no
     plan for (*SEARCH-UNCOVERED*), an instruction that lost a case that way, or one UNSOURCED, is (name
     :uncovered reason variant ...): its variants cover only some of its cases"
    (cond ((and variants why (or uncovered (eql 0 (search "unsourced: " (or *guest-effects-why* "")))))
           (list* name :uncovered
                  (if uncovered (format nil "no covering of one of its cases: a write to ~S" (car (last uncovered)))
                      *guest-effects-why*)
                  variants))
          ((or variants (not why)) (cons name variants))
          (t
           (list name :refused (cond ((and items (some (lambda (it) (some (lambda (e) (register-count-shift (cdr e)))
                                                                         (second it)))
                                                       items))
                                      ;; a host without a shift by a register count needs a static choice of
                                      ;; the count, or a loop: neither exists yet (Maty's G10, the 1219)
                                      "no covering: a shift by a register count, which the host's tiles do not cover")
                                     (items "no covering: the host's tiles cover none of its cases")
                                     (t (format nil "no case: ~A"
                                                (or *guest-effects-why* "the front takes none of its effects"))))))))

  (defun guard-divisors (x)
    "X with the divisor of each division by state (DIVISION-BY-STATE-P) under dynamic choices whose
     tests read its state, (if t ...), as that divisor where each such test leads to the division and 1
     where one does not: (if (= d 0) 0 (truncate n d)) is (if (= d 0) 0 (truncate n (if (= d 0) 1 d))).
     A divisor (wrap w y) or (sext w y) has the choice on y"
    (labels ((safe (d path)
               (let ((leaves (state-leaves d)))
                 (flet ((guarded (y)
                          (let ((v y))
                            ;; innermost test first: the outermost choice is the outer select
                            (dolist (c path v)
                              (let ((neg (and (consp c) (eq (car c) 'not))))
                                (when (some (lambda (l) (mentions-form-p (if neg (second c) c) l)) leaves)
                                  (setq v (if neg `(if ,(second c) 1 ,v) `(if ,c ,v 1)))))))))
                   (if (and (consp d) (member (car d) '(wrap sext)) (integerp (second d)) (= (length d) 3))
                       (list (car d) (second d) (guarded (third d)))
                       (guarded d)))))
             (walk (x path)
               (cond ((atom x) x)
                     ((eq (car x) 'quote) x)
                     ((and (eq (car x) 'if) (= (length x) 4) (not (static-p (second x))))
                      (list 'if (second x)
                            (walk (third x) (cons (second x) path))
                            (walk (fourth x) (cons `(not ,(second x)) path))))
                     ((and (member (car x) '(truncate rem floor mod)) (= (length x) 3) (state-leaves (third x)))
                      (list (car x) (walk (second x) path) (safe (walk (third x) path) path)))
                     ((symbolp (car x)) (cons (car x) (mapcar (lambda (y) (walk y path)) (cdr x))))
                     (t (mapcar (lambda (y) (walk y path)) x)))))
      (walk x nil)))

  (defun prove-no-host-traps (writes host assume keys)
    "-> (:proved), or the status of the first trap condition of a tile of WRITES' plans ((target . plan)
     ...) that traps itself (PLAN-TRAP-EXPRS) not proved 0 where ASSUME holds, with :host-tile-traps;
     KEYS as PROVE-SAME's"
    (dolist (w writes (list :proved))
      (let ((trs (catch 'unprovable (plan-trap-exprs (cdr w) host))))
        (when (and (consp trs) (eq (car trs) :unsupported)) (return trs))
        (dolist (tr trs)
          (let ((r (apply #'prove-same tr 0 :assume assume keys)))
            (unless (eq (car r) :proved)
              (return-from prove-no-host-traps (list* (car r) :host-tile-traps (cdr r)))))))))

  (defun guest-search (isa host &key names (strategy :cover) no-stores slots files extra-readers drop-flags fpr-compat
                                    seeds narrow-scalar (combine 1) (write-contract (guest-write-contract isa))
                                    limit failed why budget fresh (part 0) (parts 1) addr-slots post-fn)
    "for each instruction of ISA (of NAMES, or all), (name variant ...);
     STRATEGY: :best, :cover, :egraph or :synth (SEARCH-VARIANTS). The
     instructions are searched in WORKER-COUNT workers at once (WORKER-MAP).
     NARROW-SCALAR: an instruction that touches none of the pair's state
     wider than 64 bits is covered with the tiles the pair would have without
     that state (GUEST-WIDE-STATE-P). COMBINE: GUEST-FRONT's. LIMIT and
     FAILED: WORKER-MAP's, each instruction's search alone (FAILED gets the
     instruction's name and the reason, and gives its entry). WHY: an
     instruction with no plan is (name :refused reason), the reason that the
     front takes none of its effects or that the host's tiles cover none.
     BUDGET: the steps (EFFORT-CHECK's) an instruction's search may take
     (core's WITH-EFFORT): past it, it is refused so (with WHY), the same
     on every machine. FRESH (and BUDGET): memo tables of each instruction's own, so
     that its work does not depend on what its worker searched before"
    (when (and (eq strategy :best) (not (isel-superopt-enabled-p)))
      (setq strategy :cover))
    (multiple-value-bind (limb-width limbs stride) (guest-wide-spec isa host)
    (let* ((sl (or slots (guest-slots isa)))
           (fl (if files files (guest-files isa)))
           ;; a register's value wrapped to the host's register width (a DEFINSN host's :gpr-width), else 64
           (hw (host-entry host :gpr-width 64))
           (front (guest-front isa host :no-stores (or no-stores (eq strategy :synth))
                               :slots sl :files fl :extra-readers extra-readers
                               :drop-flags drop-flags :fpr-compat fpr-compat :seeds seeds :combine combine))
           ;; a guest's registers wider than the host's: each write as host words (frontwide.lisp)
           (front (if limb-width (guest-wide-front isa front limb-width limbs stride sl :addr-slots addr-slots :host host) front))
           (cover-slots (if limb-width (guest-wide-slots sl limb-width limbs :addr-slots addr-slots) sl)))
      (when (and *p2-egraph-fuse-enabled* (isel-superopt-enabled-p))
        (ensure-inferred-rules))
      (with-isel-host (host)
        (let ((*static-p* #'static-p)
              (*uwidth-leaf* (if limb-width
                                 (guest-wide-uwidth (guest-uwidth-leaf-for isa :slots sl) limb-width sl)
                                 (guest-uwidth-leaf-for isa :slots sl)))
              (*pure-fns* (guest-readers isa :extra extra-readers))
              (*prove-isa* isa)
              (*write-contract* (or *write-contract* write-contract))
              (memos (make-hash-table :test 'equal))
              (narrow-memos (make-hash-table :test 'equal))
              (*port-cover-memo* (or *port-cover-memo* (make-hash-table :test 'equal)))
              (narrow-port-memo (make-hash-table :test 'equal))
              ;; the guest's tiles, chosen once: the cover asks for them at every node
              (*tile-source* (let ((source (if (eq strategy :synth) (host-entry host :search-tiles) *tile-source*))
                                   (narrow (and (not (eq strategy :synth)) (host-entry host :narrow-tiles nil)))
                                   (mine nil))
                               (lambda ()
                                 (or mine (setq mine (guest-tiles isa source :slots sl :files fl :narrow narrow)))))))
          ;; NARROW-SCALAR (the PowerPC's, whose VRs made it a pair with wider state): its scalar
          ;; instructions keep the plans of the pair it was without them, where the wider set's cover
          ;; found costlier ones (lfs) or ones MCA prices at more cycles (a CR field through POR); A64's,
          ;; always that wide, would lose plans so (ANDS costlier, MOVK none)
          (let* ((pair-source *tile-source*)
                 (narrow-source (let ((source *tile-source*)
                                      (narrow (and (not (eq strategy :synth)) (host-entry host :narrow-tiles nil)))
                                      (mine nil))
                                  (lambda ()
                                    (or mine (setq mine (guest-tiles isa (if (eq strategy :synth)
                                                                             (host-entry host :search-tiles)
                                                                             source)
                                                                     :slots sl :files fl :narrow narrow :wide nil)))))))
          (when (> (worker-count) 1)
            (funcall pair-source) (funcall narrow-source)
            (unless #+ctil (let ((d (%setting "search-cache"))) (and d (plusp (length d)))) #-ctil nil
              (let ((tiles (host-entry host :tiles nil))) (when tiles (perm-warm (funcall tiles))))))
          (setq narrow-source (and narrow-scalar (not (eq (funcall pair-source) (funcall narrow-source))) narrow-source))
          (let* ((trap-tiles (and (member isa *trap-guests*) (host-entry host :trap-tiles nil)))
                 (trap-source (and trap-tiles (let ((mine nil)) (lambda () (or mine (setq mine (append (funcall pair-source) (funcall trap-tiles))))))))
                 (trap-memos (make-hash-table :test 'equal)) (trap-port-memo (make-hash-table :test 'equal))
                 (todo (remove-if-not (lambda (i) (and (or (= parts 1) (= (mod (insn-index i) parts) part))
                                                       (or (null names) (member (insn-name i) names))))
                                      (isa-insn-list isa)))
                 (total (length todo))
                 (ordered (sort (loop for insn in todo for pos from 0 collect (cons pos insn))
                                #'> :key (lambda (p) (core::expr-lpt-weight (insn-canon (cdr p)) (length (insn-fields (cdr p)))))))
                 (raw-out
                   (worker-map (lambda (x)
                                 (destructuring-bind (done pos . insn) x
                                   (pair-search-check done total)
                                   (let* ((own (or fresh budget))
                                          (memos (if own (make-hash-table :test 'equal) memos))
                                          (narrow-memos (if own (make-hash-table :test 'equal) narrow-memos))
                                          (narrow-port-memo (if own (make-hash-table :test 'equal) narrow-port-memo))
                                          (trap-memos (if own (make-hash-table :test 'equal) trap-memos))
                                          (trap-port-memo (if own (make-hash-table :test 'equal) trap-port-memo))
                                          (*port-cover-memo* (if own (make-hash-table :test 'equal) *port-cover-memo*))
                                          (start *effort-used*)
                                          (r (with-effort (budget)
                                   (let* ((*field-widths* (guest-field-widths isa insn)) (*guest-effects-why* nil)
                                          (*uwidth-memo* (make-hash-table :test 'equal))
                                          (*const-range-memo* (make-hash-table :test 'equal))
                                          (*synth-cache* (make-hash-table :test 'equal))
                                          (uncovered (and why (not (eq strategy :best)) (list nil)))
                                          (items (let ((*search-uncovered* uncovered)) (funcall front insn)))
                                          (port-memo *port-cover-memo*))
                                     (flet ((search-with (source memo-table port &optional (cases items))
                                              ;; a cover's memos hold what one tile set found; CASES the front's
                                              ;; (ITEMS), or those with their divisors guarded
                                              (let ((*tile-source* source) (*port-cover-memo* port)
                                                    (*synth-cache* (make-hash-table :test 'equal))
                                                    (*search-uncovered* uncovered))
                                                (if (eq strategy :best)
                                                    (best-search-variants
                                                     insn cases (cover-strategy (guest-memo isa insn memo-table) cover-slots hw) sl isa
                                                     (lambda (v)
                                                       (prove-guest-variant isa host (insn-name insn) v
                                                                            :slots sl :files fl :extra-readers extra-readers
                                                                            :fpr-compat fpr-compat :addr-slots addr-slots
                                                                            :write-contract *write-contract*)))
                                                    (search-variants insn (lambda (i) (declare (ignore i)) cases)
                                                                     (ecase strategy
                                                                       (:cover (cover-strategy (guest-memo isa insn memo-table) cover-slots hw))
                                                                       (:egraph (egraph-strategy))
                                                                       (:synth (synth-strategy :slots sl :isa isa))))))))
                                       (guest-search-entry
                                        (insn-name insn) why items
                                        ;; each set with memos of its own: one holds what that set's cover found
                                        (cond ((and trap-source
                                                    (some (lambda (it) (assoc *guest-trap-place* (second it) :test #'equal))
                                                          items))
                                               (search-with trap-source trap-memos trap-port-memo))
                                              ;; a division total where the host's traps (A64's UDIV, SDIV): the
                                              ;; host's divisions, each divisor as its choices leave it
                                              ;; (GUARD-DIVISORS); the prover holds their traps to 0
                                              ((and trap-source
                                                    (some (lambda (it) (some (lambda (e) (division-by-state-p (cdr e)))
                                                                             (second it)))
                                                          items))
                                               (let ((items (mapcar (lambda (it)
                                                                      (list* (first it)
                                                                             (mapcar (lambda (e) (cons (car e) (guard-divisors (cdr e))))
                                                                                     (second it))
                                                                             (cddr it)))
                                                                    items)))
                                                 (search-with trap-source trap-memos trap-port-memo items)))
                                              ((or (null narrow-source) (guest-wide-state-p isa items sl fl))
                                               (search-with pair-source memos port-memo))
                                              (t (search-with narrow-source narrow-memos narrow-port-memo)))
                                        (car uncovered)))))))
                                     (when *guest-search-effort-log*
                                       (format t "effort ~(~A~) ~D~%" (insn-name insn) (- *effort-used* start)))
                                     (let ((entry (cond ((not (eq r :past-budget)) r)
                                                        (why (list (insn-name insn) :refused
                                                                   (format nil "past the effort budget of ~D search steps" budget)))
                                                        (t (list (insn-name insn))))))
                                       (cons pos (if post-fn (funcall post-fn insn entry) entry))))))
                               (loop for p in ordered for done from 0 collect (cons done p))
                               :what (format nil "the ~(~A~) plan search" (core::isa-key isa))
                               :name (lambda (x) (insn-name (cddr x)))
                               :limit limit
                               :failed (and failed (lambda (x message) (cons (cadr x) (funcall failed (insn-name (cddr x)) message)))))))
            (mapcar #'cdr (sort raw-out #'< :key #'car)))))))))

  (defun verify-guest-variant (isa host name variant samples &key slots files extra-readers addr-slots)
    "VERIFY-PLANS of VARIANT of ISA instruction NAME on HOST; a (:trap) plan's value its trap conditions"
    (multiple-value-bind (limb-width limbs stride) (guest-wide-spec isa host)
      (when limb-width
        (return-from verify-guest-variant
          (verify-guest-wide-variant isa host name variant samples limb-width limbs stride
                                     :slots slots :files files :extra-readers extra-readers
                                     :addr-slots addr-slots))))
    (let ((sl (or slots (guest-slots isa)))
          (fl (if files files (guest-files isa))))
      (destructuring-bind (cost guards writes assume) variant
        (declare (ignore cost))
        (let* ((insn (find-insn isa name))
               (*pure-fns* (guest-readers isa :extra extra-readers))
               (pred (find-predicate isa))
               (carried (and pred (getf pred :carried)))
               (cname (and carried (guest-predicate-carried-sym pred)))
               (cval (if carried (or (cdr (assoc cname assume)) 0) 0))
               (pf (and pred (guest-predicate-field isa insn)))
               (own (and pf (guest-predicate-own-p isa insn)))
               (pass-val (and pf pred (if own (getf pred :pass-field) (getf pred :uncond))))
               (field-assume (append (let ((a (if cname (remove cname assume :key #'car) assume)))
                                       (if pf (remove pf a :key #'car) a))
                                     (and pf pass-val (list (cons pf pass-val)))))
               (carried-active (and carried (guest-predicate-carried-p isa insn)))
               (pass-slots (and own pred (getf pred :pass-slots)))
               (seeds (mapcar #'cdr (remove-if-not #'seed-guard-p guards)))
               (seed-slots (loop for sd in seeds
                                 for s = (find-if (lambda (x) (core::same-name-p (car x) (first sd))) (guest-slots isa))
                                 unless s do (error "the seed ~S: ~A is no slot of ~A" sd (first sd) (core::isa-key isa))
                                 unless (assoc (car s) sl) collect s)))
          (multiple-value-bind (canon base) (guest-address-map-sampling isa insn)
            (let* ((*verify-base* (or base *verify-base*))
                   (eff-canon (or canon (and pred (guest-predicate-canon isa insn cval)))))
              (verify-plans insn (remove *guest-trap-place* writes :key #'car :test #'equal) samples
                            :canon eff-canon
                            :values (guest-branch-values isa insn field-assume (mapcar #'car writes)
                                                         :slots sl :files fl :extra-readers extra-readers
                                                         :carried cval)
                            :clobbered (guest-branch-clobbered (mapcar #'car writes))
                            :guards (strip-contract-guards (remove-if #'seed-guard-p guards))
                            :dead (contract-dead-masks guards)
                            :assume field-assume :host host :slots (append sl seed-slots) :files fl
                            :statics (and carried (list (cons cname cval)))
                            ;; a trap guest's (:trap) plan, as the recompiled code tests it (REC-TRAP-CHECK)
                            :traps (let ((trap (cdr (assoc *guest-trap-place* writes :test #'equal))))
                                     (and trap (list `(b2i (/= (wrap 32 ,(host-plan-expr trap host
                                                                                          :uncovered '(throw 'uncovered :none)))
                                                               0)))))
                            :slot-value (when (or seeds carried-active pass-slots)
                                          (lambda (slot v)
                                            (when carried-active
                                              (dolist (cf (getf carried :fields))
                                                (when (core::same-name-p slot (first cf))
                                                  (multiple-value-bind (w pos)
                                                      (field-position isa (list :flag (first cf) (second cf)))
                                                    (when (and (integerp w) (integerp pos))
                                                      (setq v (dpb (ldb (byte w (third cf)) cval) (byte w pos) v)))))))
                                            (dolist (ps pass-slots)
                                              (when (core::same-name-p slot (first ps))
                                                (multiple-value-bind (w pos)
                                                    (field-position isa (list :flag (first ps) (second ps)))
                                                  (when (and (integerp w) (integerp pos))
                                                    (setq v (dpb (third ps) (byte w pos) v))))))
                                            (dolist (sd seeds v)
                                              (when (core::same-name-p slot (first sd))
                                                (setq v (dpb (fourth sd) (byte (third sd) (second sd)) v)))))))))))))

  (defun guest-proof-effects (isa insn guards writes assume &key host slots files extra-readers fpr-compat
                                                                 (carried 0) (write-contract (guest-write-contract isa)))
    "-> guest writes for SAT proof (memory-model = #'identity) and optional pin assumption; HOST's own trap
     conditions in a (:trap) write (GUEST-EFFECTS)"
    (let* ((specials (guest-register-specials insn))
           (loose (remove-if-not (lambda (a)
                                   (or (guest-flag-field-p insn (car a))
                                       ;; a mode field stays its mode: the plan is the register's
                                       (guest-mode-field-p insn (car a))
                                       (member (cdr a) (cdr (assoc (car a) specials)))
                                       ;; a field the variant is split on (GUEST-FRONT): its guard holds it so
                                       (member `(= ,(car a) ,(cdr a)) guards :test #'equal)))
                                 assume))
           (targets (mapcar #'car writes))
           ;; a seeded variant's (SEARCH-VARIANTS): the effects under its seeds, as it was planned
           (seeds (mapcar #'cdr (remove-if-not #'seed-guard-p guards)))
           (guest-effects (if seeds
                              (lambda (isa insn assume &rest keys)
                                (multiple-value-bind (e st) (apply #'guest-seeded-effects isa insn assume seeds keys)
                                  (values e st)))
                              #'guest-effects))
           (plain-guards (strip-contract-guards (remove-if #'seed-guard-p guards))))
      (flet ((kept (e)
               (if (or (eq e :fail) (null write-contract))
                   e
                   (remove-if (lambda (w) (contract-dropped-p (car w) guards write-contract)) e))))
        (multiple-value-bind (e static)
            (funcall guest-effects isa insn loose :host host :memory-model #'identity :slots slots :files files
                     :extra-readers extra-readers :fpr-compat fpr-compat :carried carried)
          (let ((e (kept e)))
            (if (and (not (eq e :fail)) (equal (mapcar #'car e) targets)
                     (every (lambda (g) (guest-proof-guard-implied-p g plain-guards)) static))
                (values e nil)
                (values (kept (funcall guest-effects isa insn assume :host host :memory-model #'identity
                                       :slots slots :files files :extra-readers extra-readers
                                       :fpr-compat fpr-compat :carried carried))
                        `(and ,@(mapcar (lambda (a) `(= ,(car a) ,(cdr a))) assume)))))))))

  (defun prove-guest-variant (isa host name variant &key slots files extra-readers fpr-compat addr-slots
                                                        (write-contract (guest-write-contract isa)))
    "-> (values status pinned-p) proving every write of VARIANT against raw
     guest semantics by SAT (memory model, byte order, :space wrapping,
     128-bit lanes and flags included); a guest's registers wider than the host's, write by host word
     (frontwide.lisp)"
    (multiple-value-bind (limb-width limbs stride) (guest-wide-spec isa host)
      (when limb-width
        (return-from prove-guest-variant
          (prove-guest-wide-variant isa host name variant limb-width limbs stride
                                    :slots slots :files files :extra-readers extra-readers
                                    :fpr-compat fpr-compat :addr-slots addr-slots))))
    (let ((sl (or slots (guest-slots isa)))
          (fl (if files files (guest-files isa))))
      (destructuring-bind (cost guards writes assume) variant
        (declare (ignore cost))
        (let* ((insn (find-insn isa name))
               (*field-widths* (guest-field-widths isa insn))
               (*uwidth-leaf* (guest-uwidth-leaf-for isa :slots sl))
               (pred (find-predicate isa))
               (carried (and pred (getf pred :carried)))
               (cname (and carried (guest-predicate-carried-sym pred)))
               (centry (and cname (assoc cname assume)))
               (cval (if centry (cdr centry) 0))
               (field-assume (if cname (remove cname assume :key #'car) assume))
               (plain-guards (strip-contract-guards (remove-if #'seed-guard-p guards))))
          (multiple-value-bind (effects pin)
              (guest-proof-effects isa insn guards writes field-assume :host host :slots sl :files fl
                                   :extra-readers extra-readers :fpr-compat fpr-compat :carried cval
                                   :write-contract write-contract)
            (cond ((or (eq effects :fail) (not (equal (mapcar #'car effects) (mapcar #'car writes))))
                   (values (list :unsupported "symexec gives other writes") nil))
                  ;; trap conditions: their plan first, then the rest where they are 0 (PROVE-TRAP-WRITES)
                  ((assoc *guest-trap-place* effects :test #'equal)
                   (values (prove-trap-writes effects writes host (guest-field-widths isa insn) sl
                                              `(and ,@(and centry `((= ,cname ,cval)))
                                                    ,@plain-guards ,@(and pin (list pin)))
                                              isa)
                           pin))
                  ;; a seed is in the effects already (GUEST-PROOF-EFFECTS folds it): no test of the plans.
                  ;; On a host with tiles that trap (:trap-tiles: x86's DIV under a guest's choice,
                  ;; GUARD-DIVISORS), none of them traps where the variant runs (PROVE-NO-HOST-TRAPS)
                  (t
                   (let* ((assume `(and ,@(and centry `((= ,cname ,cval)))
                                        ,@plain-guards ,@(and pin (list pin))))
                          (r (prove-writes effects writes :host host
                                                          :fields (guest-field-widths isa insn)
                                                          :slots sl :assume assume :isa isa)))
                     (values (if (and (eq (car r) :proved) (host-entry host :trap-tiles nil))
                                 (let ((tr (prove-no-host-traps writes host assume
                                                                (list :fields (guest-field-widths isa insn) :slots sl
                                                                      :isa isa :reg-width (target-width isa '(:gpr nil))))))
                                   (if (eq (car tr) :proved) r tr))
                                 r)
                             pin)))))))))

  (defun prove-trap-writes (effects writes host fields slots assume isa)
    "PROVE-WRITES of a variant with trap conditions, (:trap) among EFFECTS and WRITES: its plan's low 32 bits
     (what the recompiler tests, emit.lisp's REC-TRAP-CHECK) not 0 exactly where the conditions are not;
     the other writes where they are 0; and where they are 0, no host tile of any plan traps itself (its
     :traps, PLAN-TRAP-EXPRS): the instruction runs natively only where the plans compute it"
    (let* ((guest-trap (cdr (assoc *guest-trap-place* effects :test #'equal)))
           (plan-trap (cdr (assoc *guest-trap-place* writes :test #'equal)))
           (operand (host-entry host :operand))
           (host-trap (catch 'unprovable (host-plan-expr plan-trap host)))
           (keys (list :fields fields :slots slots :isa isa :reg-width (target-width isa '(:gpr nil))))
           (quiet `(and ,assume (= ,guest-trap 0))))
      (when (and (consp host-trap) (eq (car host-trap) :unsupported))
        (return-from prove-trap-writes host-trap))
      (let ((r (apply #'prove-same `(b2i (/= ,guest-trap 0)) `(b2i (/= (wrap 32 ,(funcall operand :i64 host-trap)) 0))
                      :assume assume keys)))
        (unless (eq (car r) :proved) (return-from prove-trap-writes r)))
      (dolist (w writes)
        (unless (equal (car w) *guest-trap-place*)
          (let ((trs (catch 'unprovable (plan-trap-exprs (cdr w) host))))
            (when (and (consp trs) (eq (car trs) :unsupported)) (return-from prove-trap-writes trs))
            (dolist (tr trs)
              (let ((r (apply #'prove-same tr 0 :assume quiet keys)))
                (unless (eq (car r) :proved)
                  (return-from prove-trap-writes (list* (car r) :host-tile-traps (cdr r)))))))))
      (prove-writes (remove *guest-trap-place* effects :key #'car :test #'equal)
                    (remove *guest-trap-place* writes :key #'car :test #'equal)
                    :host host :fields fields :slots slots :assume quiet :isa isa)))

  (defun prove-guest-tilings (isa host tilings &key slots files extra-readers fpr-compat addr-slots)
    "-> (values rows pinned-count) for every variant of TILINGS, the instructions in WORKER-COUNT
     workers at once (WORKER-MAP), each proof alone"
    (funcall (host-entry host :tiles)) ; build host tiles once outside timings
    (let* ((each (worker-map (lambda (x)
                               (destructuring-bind (name . variants) x
                                 (let ((pinned 0))
                                   (list (loop for v in variants
                                               for k from 1
                                               collect (multiple-value-bind (r us)
                                                           (timed (multiple-value-bind (r pin)
                                                                      (prove-guest-variant isa host name v
                                                                                           :slots slots :files files
                                                                                           :extra-readers extra-readers
                                                                                           :fpr-compat fpr-compat
                                                                                           :addr-slots addr-slots)
                                                                    (when (and pin (eq (car r) :proved)) (incf pinned))
                                                                    r))
                                                         (list (if (= k 1) name (format nil "~(~A~)/~D" name k)) r us)))
                                         pinned))))
                             tilings :what (format nil "the ~(~A~) plans' proofs" (core::isa-key isa))
                             :name #'first))
           (rows (loop for e in each append (first e))))
      ;; a proof in a worker sampled the exact cases it cites there (FEXACT-CHECK); PROVE-REPORT reads
      ;; those samples here, the same with the generator's seed kept
      (when (some (lambda (r) (and (eq (car (second r)) :proved) (getf (cdr (second r)) :exact))) rows)
        (fexact-check))
      (values rows (reduce #'+ each :key #'second))))

  (defun guest-sample-seed (name)
    "RND's seed for the samples that check instruction NAME's plans: from its name alone, so that they
     do not depend on the instructions checked before it, nor on how many workers check them (as
     X86-CC-SEED)"
    (let ((s 12345) (n (symbol-name name)))
      (dotimes (i (length n) s)
        (setq s (mod (+ (* s 31) (char-code (char n i))) 2147483648)))))

  (defun print-guest-tilings (isa host tilings &key (samples 0) slots files extra-readers addr-slots)
    "each instruction's plans, with SAMPLES checks of each (VERIFY-GUEST-VARIANT) where SAMPLES is
     not 0: the instructions then in WORKER-COUNT workers at once (WORKER-MAP), their lines in order"
    (let ((*print-pretty* nil))
      (format t "x86 tiles: ~D (cost model ~(~A~))~%" (length (guest-tiles isa (host-entry host :tiles) :slots (or slots (guest-slots isa))
                                                 :files (if files files (guest-files isa)))) *cost-cpu*)
      (flet ((show (x)
               (let ((*seed* (guest-sample-seed (first x))))
                 (dolist (v (cdr x))
                   (destructuring-bind (cost guards writes assume) v
                     (declare (ignore assume))
                     (format t "~(~A~) [~D]" (first x) cost)
                     (loop with *prove-isa* = isa
                           with *isel-host* = host
                           for w in writes for steps in (writes-ssa writes #'write-kind)
                           do (format t " ~S:~{ ~S~}" (car w)
                                      (or steps (list (list :leaf (if (eq (car (cdr w)) :leaf) (second (cdr w)) :shared))))))
                     (when guards (format t " when~{ ~S~}" guards))
                     (when (> samples 0)
                       (multiple-value-bind (ok n)
                           (verify-guest-variant isa host (first x) v samples :slots slots :files files
                                                 :extra-readers extra-readers :addr-slots addr-slots)
                         (format t " verified ~D/~D" ok n)))
                     (terpri))))
               nil))
        (if (> samples 0)
            (worker-map #'show tilings :what (format nil "the ~(~A~) plans' samples" (core::isa-key isa))
                        :name #'first)
            (mapc #'show tilings)))
      (format t "~(~A~): ~D instructions, ~D with native code~%"
              (core::isa-key isa) (length tilings) (count-if #'cdr tilings))
      (format t "not native:~{ ~(~A~)~}~%" (mapcar #'first (remove-if #'cdr tilings)))))

  (defun print-guest-proofs (title isa host tilings &key slots files extra-readers fpr-compat addr-slots)
    (multiple-value-bind (rows pinned)
        (prove-guest-tilings isa host tilings :slots slots :files files
                             :extra-readers extra-readers :fpr-compat fpr-compat :addr-slots addr-slots)
      (prove-report title rows)
      (format t "~A: ~D proved only under the variant's register numbers~%" title pinned)))

  (defun dump-guest-tilings (var-name tilings header-comment)
    "print TILINGS as a generated Lisp file binding VAR-NAME and *x86-plan-tiles*"
    (let ((*print-pretty* nil))
      (format t ";;;; ~A~%" header-comment)
      (format t "(in-package :isel)~%")
      (let ((*package* (find-package :keyword)) (*print-circle* t))
        (format t "(setq ~S '" var-name)
        (prin1 tilings)
        (format t ")~%")
        (format t "(setq isel::*x86-plan-tiles* (nconc '")
        (prin1 (x86-plan-tiles (loop for x in tilings append (loop for v in (cdr x) append (mapcar #'cdr (third v))))))
        (format t " isel::*x86-plan-tiles*))~%")))))
