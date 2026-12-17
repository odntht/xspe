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
            guest-readers guest-default-npc
            guest-field-widths guest-uwidth-leaf-for guest-state-view static-unchanged
            guest-effects guest-fold-join-effects guest-flow guest-front guest-search guest-flag-target-p
            guest-insn-flag-info block-live-flags variant-for-live-flags variant-dead-flags-cost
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
              (push (cons (guest-slot-sym (core::rf-name f)) (core::rf-unit-bits isa f)) out))))
      (when (and ctrl (getf ctrl :npc)
                 (not (member 'npc exclude :test #'core::same-name-p)))
        (push (cons 'npc (or (getf ctrl :storage) (getf ctrl :addr-width))) out))
      (let ((ld (guest-load-delay-spec isa)))
        (when ld
          (dolist (k '(:copy-reg :copy))
            (let* ((place (getf ld k))
                   (sf (and (consp place) (find (car place) (state-fields isa) :key #'first))))
              (when (and sf (not (member (second sf) exclude :test #'core::same-name-p))
                         (not (assoc (second sf) out)))
                (push (cons (second sf) (cddr sf)) out))))))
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
              (pushnew (car place) out))))
        (let ((ld (guest-load-delay-spec isa)))
          (when ld
            (dolist (k '(:reg :value :copy-reg :copy))
              (let ((place (getf ld k)))
                (when (and (consp place) (symbolp (car place)))
                  (pushnew (car place) out)))))))
      (when exc
        (let ((place (core::exct-place exc)))
          (when (and (consp place) (symbolp (car place)))
            (pushnew (car place) out))))
      (dolist (s extra) (when s (pushnew s out)))
      (nreverse out)))

  (defun guest-load-delay-spec (isa)
    "when ISA declares an active :load-delay (DEFCONTROL), that plist, else nil"
    (let* ((ctrl (find-control isa nil))
           (ld (and ctrl (getf ctrl :load-delay))))
      (when (and ld (let ((core::*isa-context* isa))
                      (core::static-value (getf ld :when t) nil)))
        ld)))

  (defun guest-load-delay-fold (isa w)
    "fold ISA's active :load-delay (:reg + :value) writes in W into a
     (:gpr-delayed dest) write; an unchanged pair (dest = 0) drops, and a
     guarded pair adds its nonzero guard to *STATIC-GUARDS* so unpinned
     proofs verify all dest /= 0"
    (let ((ld (guest-load-delay-spec isa)))
      (if (null ld)
          w
          (let* ((reg (getf ld :reg))
                 (val (getf ld :value))
                 (rp (list :place reg))
                 (vp (list :place val))
                 (rw (assoc rp w :test #'equal))
                 (vw (assoc vp w :test #'equal)))
            (if (not (and rw vw))
                w
                (let ((rv (cdr rw)) (vv (cdr vw))
                      (dest nil) (expr nil) (guard nil) (drop nil))
                  (cond ((and (equal rv reg) (equal vv val))
                         (setq drop t))
                        ((and (consp rv) (eq (car rv) 'if) (= (length rv) 4)
                              (consp vv) (eq (car vv) 'if) (= (length vv) 4)
                              (equal (second rv) (second vv))
                              (consp (second rv)) (member (car (second rv)) '(= /=)) (= (length (second rv)) 3)
                              (or (eql (second (second rv)) 0) (eql (third (second rv)) 0)))
                         (let* ((test (second rv))
                                (g (if (eql (second test) 0) (third test) (second test))))
                           (cond ((and (eq (car test) '=) (equal (third rv) reg) (equal (third vv) val)
                                       (equal (fourth rv) g) (not (mentions-p (fourth vv) (list reg val))))
                                  (setq dest (fourth rv) expr (fourth vv) guard `(/= ,g 0)))
                                 ((and (eq (car test) '/=) (equal (fourth rv) reg) (equal (fourth vv) val)
                                       (equal (third rv) g) (not (mentions-p (third vv) (list reg val))))
                                  (setq dest (third rv) expr (third vv) guard `(/= ,g 0))))))
                        ((and (not (mentions-p rv (list reg val)))
                              (not (mentions-p vv (list reg val))))
                         (setq dest rv expr vv)))
                  (cond (drop
                         (remove-if (lambda (p) (or (eq p rw) (eq p vw))) w))
                        (dest
                         (when guard (pushnew guard *static-guards* :test #'equal))
                         (let ((placed nil) (out nil))
                           (dolist (p w (nreverse out))
                             (cond ((or (eq p rw) (eq p vw))
                                    (unless placed
                                      (push (cons (list :gpr-delayed dest) expr) out)
                                      (setq placed t)))
                                   (t (push p out))))))
                        (t w))))))))

  (defun guest-default-npc (isa)
    "the default next-PC expression (wrap addr-width (+ pc-place insn-bytes)), or nil"
    (let ((ctrl (find-control isa nil)))
      (when (and ctrl (getf ctrl :pc) (getf ctrl :npc))
        `(wrap ,(getf ctrl :addr-width) (+ ,(getf ctrl :pc) ,(getf ctrl :insn-bytes))))))

  (defun guest-field-widths (isa insn)
    "((pc . addr-width) (field . width) ...) for INSN of ISA, and (insn . width) where its canonical body
     reads a bit of the word that the encoding does not decode (CANON-INSN-WORD: A64's REV with bit 10
     set, ORR and BIC (vector, immediate) by cmode's free bits): the word is known when the instruction
     is translated, as its fields are, so a test on that bit is a static choice, and a raise on it a
     static guard (the recompiler's emitters bind INSN to the word, gen.lisp); the word's other bits read
     as the fields they are"
    (let ((ctrl (find-control isa nil)))
      (cons (cons 'pc (or (and ctrl (getf ctrl :addr-width)) 64))
            (append (mapcar (lambda (f) (cons (first f) (third f))) (insn-fields insn))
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
           (gw (and gpr (or (guest-gpr-held-width isa) (core::rf-unit-bits isa gpr)))))
      (lambda (x)
        (cond ((and (consp x) (eq (car x) :reg)) (and (integerp gw) gw))
              ((and (consp x) (eq (car x) :fpr)) 64)
              ((and (consp x) (eq (car x) :rf))
               (let ((f (core::regs-file isa (second x) nil)))
                 (and f (core::rf-static-bits isa f))))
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
          (scratch (guest-scratch-registers isa)))
      (labels ((walk (e)
                 (cond ((atom e) e)
                       ((eq (car e) 'quote) e)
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
                       (t (cons (walk (car e)) (mapcar #'walk (cdr e)))))))
        (walk x))))

  (defun guest-unnamed-state-p (x slots files)
    "does X, a viewed expression (GUEST-STATE-VIEW), still read state no leaf
     of the pair stands for: a register outside SLOTS, a file outside FILES,
     a field of one?"
    (cond ((atom x) nil)
          ((eq (car x) 'quote) nil)
          ((eq (car x) :flag) t)
          ((eq (car x) :rf)
           (if (cddr x)
               (or (not (member (guest-slot-sym (second x)) files)) (guest-unnamed-state-p (third x) slots files))
               (not (assoc (guest-slot-sym (second x)) slots))))
          (t (some (lambda (y) (guest-unnamed-state-p y slots files)) (if (consp (car x)) x (cdr x))))))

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

  (defvar *guest-effects-why* nil
    "why GUEST-EFFECTS last gave :fail (a string), for a refusal's reason (GUEST-SEARCH :why)")

  (defun guest-effects-fail (why)
    "GUEST-EFFECTS's :fail, WHY kept in *GUEST-EFFECTS-WHY*"
    (setq *guest-effects-why* (let ((*print-pretty* nil) (*print-length* 4) (*print-level* 3))
                                (if (> (length why) 100) (subseq why 0 100) why)))
    (values :fail nil))

  (defun guest-fold-join-effects (isa effects)
    "pair matching low/high writes of ISA's :join views via CORE:FOLD-JOIN-EFFECTS"
    (fold-join-effects isa effects))

  (defun guest-effects (isa insn assume &key host (memory-model nil mp) slots files extra-readers drop-flags fpr-compat)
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
           (npc-place (and ctrl (getf ctrl :npc)))
           (def-npc (guest-default-npc isa))
           (mmodel (if mp memory-model (lambda (e) (if host (host-memory-model e host isa) e))))
           ;; a call of the ISA's with an expansion read as it (match.lisp): A64's FP rules
           (*canon-expand-calls* t)
           (*assume* assume)
           (*pure-fns* (guest-readers isa :extra extra-readers))
           (*static-test-p* #'static-p)
           (*static-guards* nil)
           (*trap-place* (and (member isa *trap-guests*) *guest-trap-place*))
           ;; the calls of a declared address map read as their guarded expressions (frontmem.lisp), an
           ;; instruction then starting with no exception pending
           (mapped (multiple-value-list (guest-address-map-body isa (insn-canon insn))))
           (body (let* ((exc (and (second mapped) (find-exceptions isa nil)))
                        (b (if exc (cons `(setf ,(core::exct-place exc) 0) (first mapped)) (first mapped))))
                   (if (and npc-place def-npc)
                       (cons `(setf ,npc-place ,def-npc) b)
                       b)))
           ;; a register written whole in one branch and by fields in the other is one value
           ;; (symexec.lisp, SX-FOLD-REGISTERS)
           (w (flet ((run ()
                       (merge-field-writes isa (let ((*sx-field-position* (lambda (place) (field-position isa place))))
                                                 (guest-flag-view-writes isa (symexec body))))))
                (let* ((w (run))
                       ;; a delay slot's branch: NULLIFY and the target's calls followed under their test
                       (g (guest-control-guards isa w)))
                  (if g (let ((*guarded-effects* (append g *guarded-effects*))) (run)) w))))
           ;; ... and its control writes one branch goal (frontflow.lisp)
           (w (let ((f (guest-branch-fold isa w)))
                (if (stringp f) (return-from guest-effects (guest-effects-fail f)) f)))
           (w (guest-load-delay-fold isa w))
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
                                                      (consp (cdr p))))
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
                          ((eq (car place) :gpr-delayed) place)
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
                          ((eq (car place) :place)
                           (let ((s (guest-slot-of-form isa (second place) sl scratch)))
                             (cond ((and s (member s scratch :test #'core::same-name-p)) :drop)
                                   ((and (eq s 'npc) (equal v def-npc)) :drop)
                                   ((and s (member s flag-slots)) :drop)
                                   ((and s (assoc s sl)) (list :slot s (cdr (assoc s sl))))
                                   (t :fail))))
                          (t :fail))))
              (cond ((eq target :drop))
                    ((eq target :call))
                    ((or (eq v :unknown) (mentions-p v '(:unknown)))
                     (let ((why (format nil "a value symexec cannot follow: ~S" place)))
                       (if *guest-effects-each* (push (list* :refused place why) out)
                           (return-from guest-effects (guest-effects-fail why)))))
                    ;; the trap conditions: none left (0), or a write of the state they read
                    ((equal target *guest-trap-place*)
                     (let* ((c (guest-trap-value v))
                            (view (guest-state-view isa c :slots sl :files fl :fpr-compat fpr-compat)))
                       (unless (eql c 0)
                         (when (guest-unnamed-state-p view sl fl) (return-from guest-effects (guest-effects-fail "trap conditions that read state the pair does not name")))
                         (setq trap (cons target (funcall mmodel view))))))
                    ((and (eq target :fail) (eq (car place) :place)
                          (static-unchanged (second place) v))
                     (let ((g (static-unchanged (second place) v)))
                       (unless (eq g t) (push g guards))))
                    ((eq target :fail)
                     (let ((why (format nil "a write it cannot take: ~S" place)))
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
                           (push (cons target view) out)))))))))
      (setq out (mapcar (lambda (e)
                          (if (eq (car e) :refused)
                              e
                              (cons (car e) (funcall mmodel (cdr e)))))
                        (guest-fold-join-effects isa out)))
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

  (defun seed-fold (x seeds)
    "X with each read of a seed's field, (bit-field (:slot SLOT) POS WIDTH), or (bit-at (:slot SLOT) POS)
     of a field of one bit, its value"
    (cond ((atom x) x)
          ((and (member (car x) '(bit-field bit-at)) (consp (second x)) (eq (car (second x)) :slot))
           (let ((sd (find-if (lambda (sd) (and (core::same-name-p (first sd) (second (second x)))
                                                 (eql (second sd) (third x))
                                                 (eql (third sd) (if (eq (car x) 'bit-at) 1 (fourth x)))))
                              seeds)))
             (if sd (fourth sd) x)))
          ;; a head that is a form too: a LET's bindings in a lane map's body (VSCR[NJ]'s reads)
          (t (cons (seed-fold (car x) seeds) (mapcar (lambda (y) (seed-fold y seeds)) (cdr x))))))

  (defun seed-guard-p (g) (and (consp g) (eq (car g) 'seed)))

  (defun cond-as-if (x)
    "X with each COND a chain of IFs (a COND's clause tests are heads, which SIMP and STATIC-FOLD do not
     walk)"
    (cond ((atom x) x)
          ((eq (car x) 'quote) x)
          ((eq (car x) 'cond)
           (let ((clauses (cdr x)))
             (if (null clauses) 0
                 (let ((c (first clauses)))
                   (if (eq (first c) t)
                       (cond-as-if (second c))
                       (let ((then (cond-as-if (second c))) (else (cond-as-if (cons 'cond (rest clauses)))))
                         ;; a test whose outcomes are one value is that value
                         (if (equal then else) then `(if ,(cond-as-if (first c)) ,then ,else))))))))
          (t (cons (cond-as-if (car x)) (mapcar #'cond-as-if (cdr x))))))

  (defun let-inline (x)
    "X with each LET and LET* of it replaced by its body, the bound values written in (the values are
     expressions, side-effect free; a lane map's body the lane cover takes only so, X86-LIFT-SCALARS)"
    (cond ((atom x) x)
          ((eq (car x) 'quote) x)
          ((and (member (car x) '(let let*)) (listp (second x)) (= (length x) 3))
           (let ((body (third x)) (env nil))
             (dolist (b (second x))
               (let ((name (if (consp b) (first b) b)) (val (if (consp b) (let-inline (second b)) nil)))
                 (push (cons name (if (eq (car x) 'let*) (sublis env val) val)) env)))
             (let-inline (sublis env body))))
          (t (cons (let-inline (car x)) (mapcar #'let-inline (cdr x))))))

  (defun mentions-slot-p (x slot)
    "does X read the state slot SLOT, (:slot SLOT ...)?"
    (cond ((atom x) nil)
          ((and (eq (car x) :slot) (symbolp (second x)) (core::same-name-p (second x) slot)) t)
          ((eq (car x) 'quote) nil)
          (t (some (lambda (y) (mentions-slot-p y slot)) x))))

  (defun seeds-read-p (effects seeds)
    "do EFFECTS read a field of one of SEEDS, (bit-field (:slot SLOT) POS WIDTH)?"
    (labels ((walk (x)
               (cond ((atom x) nil)
                     ((eq (car x) 'quote) nil)
                     ((and (member (car x) '(bit-field bit-at)) (consp (second x)) (eq (car (second x)) :slot)
                           (some (lambda (sd) (and (core::same-name-p (first sd) (second (second x)))
                                                   (eql (second sd) (third x))
                                                   (eql (third sd) (if (eq (car x) 'bit-at) 1 (fourth x)))))
                                 seeds))
                      t)
                     (t (or (walk (car x)) (some #'walk (cdr x)))))))
      (walk (mapcar #'cdr effects))))

  (defun guest-seeded-effects (isa insn assume seeds &key host (memory-model nil mp) slots files extra-readers
                                                         drop-flags fpr-compat)
    "-> GUEST-EFFECTS of INSN with the slots of SEEDS among SLOTS and their fields
     folded, and the seed guards the effects read; :fail when they read such a
     slot that is none of SLOTS otherwise than through a seed's field, or write
     it (or read none: the plain effects are the instruction's then)"
    (let* ((extra (loop for sd in seeds
                        for sl = (find-if (lambda (s) (core::same-name-p (car s) (first sd))) (guest-slots isa))
                        when (and sl (not (assoc (car sl) slots))) collect sl))
           (keys (append (list :host host :slots (append slots extra) :files files :extra-readers extra-readers
                               :drop-flags drop-flags :fpr-compat fpr-compat)
                         (and mp (list :memory-model memory-model)))))
      (multiple-value-bind (effects static) (apply #'guest-effects isa insn assume keys)
        (if (eq effects :fail)
            (values :fail nil)
            (let* ((used (remove-if-not (lambda (sd) (mentions-slot-p (mapcar #'cdr effects) (first sd))) seeds))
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
    (let ((sl (or slots (guest-slots isa)))
          (fl (if files files (guest-files isa))))
      (lambda (insn)
        (let* ((seen nil) (out nil) (changes nil) (base-effects :fail)
               (singles (guest-variant-assumptions insn))
               (base (first singles))
               (most (if (listp combine) (reduce #'max (mapcar #'length combine) :initial-value 1) combine)))
          (labels ((variant (assume &optional split)
                   ;; ASSUME's effects (:fail for none), a variant when no other had them. SPLIT ((field .
                   ;; value) ...): the fields the variant is planned at one value each, its guards
                   ;; (FRONT-SPLIT-FIELDS: a test of them chooses how many times it stores)
                   (multiple-value-bind (effects static-guards seed-guards tests)
                       (let ((keys (list :host host :slots sl :files fl :extra-readers extra-readers
                                         :drop-flags drop-flags :fpr-compat fpr-compat))
                             (at (append split assume))
                             (*sx-count-tests* (list nil)))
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
                             (values e st sg (car *sx-count-tests*)))))
                     (let ((more (and (eq effects :fail) (front-split-fields insn tests assume split))))
                       (cond
                         ;; a store whose count a test of small fields chooses: a variant for each value of them
                         (more
                          (let ((got :fail))
                            (dotimes (k (ash 1 (reduce #'+ more :key #'cdr)) got)
                              (let* ((pos 0)
                                     (vals (mapcar (lambda (f) (prog1 (cons (car f) (ldb (byte (cdr f) pos) k))
                                                                 (incf pos (cdr f))))
                                                   more))
                                     (e (variant assume (append split vals))))
                                (when (eq got :fail) (setq got e))))))
                         (t
                          ;; a split variant is new where no other of its split values had its effects: its
                          ;; guards hold those values
                          (unless (or (eq effects :fail)
                                      (member (cons split effects) seen :test #'equal)
                                      (and no-stores (assoc :store effects :test #'equal)))
                            (push (cons split effects) seen)
                            (push (list (append split assume) effects
                                        (let ((a assume) (sp split) (s static-guards))
                                          (lambda ()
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
                                                         (guest-writes i (append sp a)))))
                                                (append (mapcar (lambda (f) `(= ,(car f) ,(cdr f))) sp)
                                                        (guest-guards insn #'writes a)
                                                        s)))))
                                        seed-guards)
                                  out))
                          effects))))))
            (let ((single-effects nil)
                  (combine-ok (and (listp host) (getf host :combine-ok))))
              (dolist (assume singles)
                (let ((effects (variant assume)))
                  ;; which changes alter the effects: only where sets of them are tried
                  (when (> most 1)
                    (cond ((eq assume base) (setq base-effects effects))
                          ;; a single's change is its first assumption (GUEST-VARIANT-ASSUMPTIONS)
                          ((or (not (or (eq effects :fail) (equal effects base-effects)))
                               (and (listp combine)
                                    (some (lambda (set) (member (caar assume) set)) combine)))
                           (unless (eq effects :fail)
                             (push (cons (car assume) effects) single-effects))
                           (push (car assume) changes))))))
              (when (> most 1)
                (dolist (assume (guest-combined-assumptions base (reverse changes) most
                                                            (and (listp combine) combine)))
                  (when (or (null combine-ok)
                            (let ((diff (remove-if (lambda (a)
                                                     (let ((b (assoc (car a) base)))
                                                       (and b (eql (cdr a) (cdr b)))))
                                                   assume)))
                              (funcall combine-ok diff base-effects single-effects)))
                    (variant assume)))))
            (nreverse out))))))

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
                                           (let ((w (core::rf-static-bits isa f)))
                                             (and (integerp w) (> w 64)))))
                                    (core::find-regs isa nil))
                              (some (lambda (jv)
                                      (let ((w (core::rf-static-bits isa (core::regs-file isa (first jv)))))
                                        (and (integerp w) (> w 64))))
                                    (join-views isa)))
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
    (let* ((wide-files (append
                        (loop for f in (core::find-regs isa nil)
                              for w = (core::rf-static-bits isa f)
                              when (and (integerp w) (> w 64) (member (guest-slot-sym (core::rf-name f)) files))
                                collect (guest-slot-sym (core::rf-name f)))
                        (loop for jv in (join-views isa)
                              for w = (core::rf-static-bits isa (core::regs-file isa (first jv)))
                              when (and (integerp w) (> w 64))
                                collect (guest-slot-sym (first jv)))))
           (wide-gprs (some (lambda (f) (and (eq (core::rf-role f) :gpr)
                                             (let ((w (core::rf-static-bits isa f))) (and (integerp w) (> w 64)))))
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

  (defun search-cache-text (plans)
    "PLANS as the search cache keeps them: every symbol with its package, a list held twice labelled"
    (let ((*package* (find-package :keyword)) (*print-pretty* nil) (*print-circle* t) (*print-readably* t))
      (prin1-to-string plans)))

  (defun search-cache-plans (text)
    (let ((*package* (find-package :keyword))) (read-from-string text)))

  (defun same-plans-p (a b)
    "A and B the same tree: conses and vectors element by element, strings by their characters, the
     rest EQL (a symbol read back as another is not the same)"
    (cond ((consp a) (and (consp b) (same-plans-p (car a) (car b)) (same-plans-p (cdr a) (cdr b))))
          ((stringp a) (and (stringp b) (string= a b)))
          ((vectorp a) (and (vectorp b) (= (length a) (length b)) (every #'same-plans-p a b)))
          (t (eql a b))))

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

  (defun sort-plans-by-insn (isa plans)
    "PLANS ((name ...) ...) sorted by ISA's instruction definition index"
    (sort (copy-list plans) #'< :key (lambda (e) (insn-index (find-insn isa (first e))))))

  (defparameter *auto-pair-default-limit* 900
    "the clock's stop of each instruction of an auto pair that declares none (autopair.lisp,
     *AUTO-PAIR-LIMIT*)")

  (defun auto-pair-what (what &key (strategy :cover) limit)
    "WHAT, the name an auto pair's plans are kept under in the search cache, with its search's STRATEGY and
     clock (LIMIT) where they are not the defaults (:cover, *AUTO-PAIR-DEFAULT-LIMIT*), so that plans searched
     otherwise are kept apart (AUTO-PAIR-PLANS, RUN-SHARDED-PLANS)"
    (let* ((what (if (eq strategy :cover) what (format nil "~A (~(~A~))" what strategy))))
      (if (or (null limit) (eql limit *auto-pair-default-limit*)) what (format nil "~A (~D s)" what limit))))

  (defun run-sharded-plans (specs)
    "Run or load sharded plan searches for SPECS, each a plist:
       (:key STRING :what STRING :isa SYMBOL :parts N :search FN :var SYMBOL [:auto BOOL :strategy S :limit L])
     An :auto spec's search is an auto pair's (AUTO-PAIR-PLANS, given the cache file): its cache key names its
     STRATEGY and LIMIT where they are not the defaults (AUTO-PAIR-WHAT), as AUTO-PAIR-PLANS's does.
     Computes every shard's search-cache file path BEFORE reading (%setting \"search-part\") or
     (%setting \"search-pair\"), so parallel fixture shards and full downstream runs share identical
     %input-digest keys. When search-part is set (matching :key if search-pair is given), runs only
     that shard into the search cache and returns NIL; otherwise loads/searches all shards, merges
     them in ISA instruction-index order into :var, and returns T."
    (let* ((prepared
             (loop for sp in specs
                   for parts = (getf sp :parts 1)
                   for what = (if (getf sp :auto)
                                  (auto-pair-what (getf sp :what) :strategy (getf sp :strategy :cover)
                                                                  :limit (getf sp :limit))
                                  (getf sp :what))
                   for labels = (loop for k from 0 below parts
                                      collect (if (= parts 1) what (format nil "~A, part ~D of ~D" what (1+ k) parts)))
                   for files = (loop for lbl in labels collect (search-cache-file lbl))
                   collect (list* :labels labels :files files sp)))
           (only (%setting "search-part"))
           (target (and only (%setting "search-pair"))))
      (flet ((run-one (sp k)
               (let ((lbl (nth k (getf sp :labels)))
                     (file (nth k (getf sp :files)))
                     (parts (getf sp :parts 1))
                     (fn (getf sp :search)))
                 (if (getf sp :auto)
                     (funcall fn k parts file)
                     (pair-search lbl (lambda () (funcall fn k parts)) :cache-file file)))))
        (if only
            (let ((sp (cond ((null target)
                             (if (= (length prepared) 1)
                                 (first prepared)
                                 (error "isel: search-part=~A requires search-pair when multiple specs exist" only)))
                            ((find target prepared :key (lambda (s) (getf s :key)) :test #'string=))
                            (t (error "isel: unknown search-pair ~S" target))))
                  (k (parse-integer only)))
              (unless (and (>= k 0) (< k (getf sp :parts 1)))
                (error "isel: search-part ~D out of range [0, ~D) for ~A" k (getf sp :parts 1) (getf sp :key)))
              (run-one sp k)
              nil)
            (progn
              (dolist (sp prepared t)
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
     plan for (*SEARCH-UNCOVERED*), an instruction that lost a case that way is (name :uncovered reason
     variant ...): its variants cover only some of its cases"
    (cond ((and variants why uncovered)
           (list* name :uncovered
                  (format nil "no covering of one of its cases: a write to ~S" (car (last uncovered)))
                  variants))
          ((or variants (not why))
           (cons name variants))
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

  (defun register-count-shift (expr)
    "the first shift (ASH, ROTL, ROTR) in EXPR whose count reads a register or a slot, else nil"
    (labels ((state-p (y)
               (and (consp y)
                    (or (member (car y) '(:reg :rf :slot :gpr))
                        (and (not (eq (car y) 'quote)) (some #'state-p (if (listp (cdr y)) (cdr y) nil))))))
             (walk (y)
               (when (and (consp y) (not (eq (car y) 'quote)) (listp (cdr y)))
                 (let ((count (case (car y) (ash (third y)) ((rotl rotr) (fourth y)))))
                   (if (and count (state-p count))
                       y
                       (some #'walk (cdr y)))))))
      (walk expr)))

  ;; ---- divisions a choice keeps from their traps ---------------------------------------------
  ;; A guest's division may be total where a host's traps: A64's UDIV and SDIV give 0 for a divisor of
  ;; 0 (and SDIV -x for -1), a choice on the divisor around the division. The cover makes such a choice a
  ;; select, which computes both branches, so a host division that traps (x86's DIV, the host's
  ;; :trap-tiles) would run on the divisor the choice leaves out. GUARD-DIVISORS spells the division's
  ;; divisor as it is where the choices around it lead there, 1 elsewhere: the same value where the
  ;; division is read, and a divisor the host's division takes everywhere. The prover holds every
  ;; trapping tile of such a plan to 0 (PROVE-NO-HOST-TRAPS).

  (defun state-leaves (x)
    "the reads of state in X ((:reg r), (:rf F n), (:slot s), (:fpr n), (:flag ...)), each once"
    (let ((out nil))
      (labels ((walk (y)
                 (cond ((atom y) nil)
                       ((eq (car y) 'quote) nil)
                       ((member (car y) '(:reg :rf :slot :fpr :flag)) (pushnew y out :test #'equal))
                       (t (mapc #'walk (if (symbolp (car y)) (cdr y) y))))))
        (walk x))
      out))

  (defun division-by-state-p (x)
    "does X divide (TRUNCATE, REM, FLOOR, MOD) by a value that reads the state?"
    (and (consp x) (not (eq (car x) 'quote))
         (or (and (member (car x) '(truncate rem floor mod)) (= (length x) 3) (state-leaves (third x)) t)
             (some #'division-by-state-p (if (symbolp (car x)) (cdr x) x)))))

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

  (defun mentions-form-p (x form)
    "does X hold FORM (EQUAL)?"
    (or (equal x form)
        (and (consp x) (not (eq (car x) 'quote))
             (some (lambda (y) (mentions-form-p y form)) (if (symbolp (car x)) (cdr x) x)))))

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
                                    seeds narrow-scalar (combine 1) limit failed why budget fresh
                                    (part 0) (parts 1))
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
    (multiple-value-bind (limb-width limbs stride) (guest-wide-spec isa host)
    (let* ((sl (or slots (guest-slots isa)))
           (fl (if files files (guest-files isa)))
           ;; a register's value wrapped to the host's register width (a DEFINSN host's :gpr-width), else 64
           (hw (host-entry host :gpr-width 64))
           (front (guest-front isa host :no-stores (or no-stores (eq strategy :synth))
                               :slots sl :files fl :extra-readers extra-readers
                               :drop-flags drop-flags :fpr-compat fpr-compat :seeds seeds :combine combine))
           ;; a guest's registers wider than the host's: each write as host words (frontwide.lisp)
           (front (if limb-width (guest-wide-front isa front limb-width limbs stride sl) front))
           (cover-slots (if limb-width (guest-wide-slots sl limb-width limbs) sl)))
      (when (and *p2-egraph-fuse-enabled* (isel-superopt-enabled-p))
        (ensure-inferred-rules))
      (with-isel-host (host)
        (let ((*static-p* #'static-p)
              (*uwidth-leaf* (if limb-width
                                 (guest-wide-uwidth (guest-uwidth-leaf-for isa :slots sl) limb-width sl)
                                 (guest-uwidth-leaf-for isa :slots sl)))
              (*pure-fns* (guest-readers isa :extra extra-readers))
              (*prove-isa* isa)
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
          ;; the tiles made once before the workers start, not once in each
          (when (> (worker-count) 1)
            (funcall pair-source)
            (funcall narrow-source)
            ;; and the permute forms of the host's tiles with their tables (permute.lisp)
            (let ((tiles (host-entry host :tiles nil)))
              (when tiles (perm-warm (funcall tiles)))))
          ;; the pair's own set is the narrow one already: one set
          (setq narrow-source (if (or (not narrow-scalar) (eq (funcall pair-source) (funcall narrow-source)))
                                  nil
                                  narrow-source))
          ;; a host's tiles that trap themselves (x86's DIV), for an instruction with trap conditions alone
          ;; (*TRAP-GUESTS*), with memos of their own
          (let* ((trap-tiles (and (member isa *trap-guests*) (host-entry host :trap-tiles nil)))
                 (trap-source (and trap-tiles
                                   (let ((mine nil))
                                     (lambda () (or mine (setq mine (append (funcall pair-source) (funcall trap-tiles))))))))
                 (trap-memos (make-hash-table :test 'equal))
                 (trap-port-memo (make-hash-table :test 'equal)))
          (let* ((todo (remove-if-not (lambda (i)
                                        (and (or (= parts 1) (= (mod (insn-index i) parts) part))
                                             (or (null names) (member (insn-name i) names))))
                                      (isa-insn-list isa)))
                 (total (length todo)))
            ;; each instruction with its place in TODO: the instructions before it were begun
            (worker-map (lambda (x)
                          (destructuring-bind (done . insn) x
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
                            (let* ((*field-widths* (guest-field-widths isa insn))
                                   (*guest-effects-why* nil)
                                   (*uwidth-memo* (make-hash-table :test 'equal))
                                   (*const-range-memo* (make-hash-table :test 'equal))
                                   (*synth-cache* (make-hash-table :test 'equal))
                                   ;; WHY: the cases SEARCH-VARIANTS drops for a write it has no plan for
                                   ;; (:best's runs drop a case one engine misses, and keep another's), and
                                   ;; those the front drops (a write wider than the host's, frontwide.lisp)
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
                                                                     :fpr-compat fpr-compat)))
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
                              (cond ((not (eq r :past-budget)) r)
                                    (why (list (insn-name insn) :refused
                                               (format nil "past the effort budget of ~D search steps" budget)))
                                    (t (list (insn-name insn)))))))
                        (loop for insn in todo for done from 0 collect (cons done insn))
                        :what (format nil "the ~(~A~) plan search" (core::isa-key isa))
                        :name (lambda (x) (insn-name (cdr x)))
                        :limit limit
                        :failed (and failed (lambda (x message) (funcall failed (insn-name (cdr x)) message))))))))))))

  (defun verify-guest-variant (isa host name variant samples &key slots files extra-readers)
    "VERIFY-PLANS of VARIANT of ISA instruction NAME on HOST; a (:trap) plan's value its trap conditions"
    (multiple-value-bind (limb-width limbs stride) (guest-wide-spec isa host)
      (when limb-width
        (return-from verify-guest-variant
          (verify-guest-wide-variant isa host name variant samples limb-width limbs stride
                                     :slots slots :files files :extra-readers extra-readers))))
    (let ((sl (or slots (guest-slots isa)))
          (fl (if files files (guest-files isa))))
      (destructuring-bind (cost guards writes assume) variant
        (declare (ignore cost))
        (let ((*pure-fns* (guest-readers isa :extra extra-readers)))
          ;; a seed's slot sampled too, its field the seed's value: the plans are held to the seed, the
          ;; rest of the slot (which the folded effects never read) to any value
          (let* ((seeds (mapcar #'cdr (remove-if-not #'seed-guard-p guards)))
                 (seed-slots (loop for sd in seeds
                                   for s = (find-if (lambda (x) (core::same-name-p (car x) (first sd))) (guest-slots isa))
                                   unless s do (error "the seed ~S: ~A is no slot of ~A" sd (first sd) (core::isa-key isa))
                                   unless (assoc (car s) sl) collect s)))
            (multiple-value-bind (canon base) (guest-address-map-sampling isa (find-insn isa name))
            (let ((*verify-base* (or base *verify-base*)))
            (verify-plans (find-insn isa name) (remove *guest-trap-place* writes :key #'car :test #'equal) samples
                          :canon canon
                          :values (guest-branch-values isa (find-insn isa name) assume (mapcar #'car writes)
                                                       :slots sl :files fl :extra-readers extra-readers)
                          :clobbered (guest-branch-clobbered (mapcar #'car writes))
                          :guards (remove-if #'seed-guard-p guards)
                          :assume assume :host host :slots (append sl seed-slots) :files fl
                          ;; a trap guest's (:trap) plan, as the recompiled code tests it (REC-TRAP-CHECK)
                          :traps (let ((trap (cdr (assoc *guest-trap-place* writes :test #'equal))))
                                   (and trap (list `(b2i (/= (wrap 32 ,(host-plan-expr trap host
                                                                                        :uncovered '(throw 'uncovered :none)))
                                                             0)))))
                          :slot-value (and seeds
                                           (lambda (slot v)
                                             (dolist (sd seeds v)
                                               (when (core::same-name-p slot (first sd))
                                                 (setq v (dpb (fourth sd) (byte (third sd) (second sd)) v))))))))))))))

  (defun guest-proof-effects (isa insn guards writes assume &key host slots files extra-readers fpr-compat)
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
           (guards (remove-if #'seed-guard-p guards)))
      (multiple-value-bind (e static)
          (funcall guest-effects isa insn loose :host host :memory-model #'identity :slots slots :files files
                   :extra-readers extra-readers :fpr-compat fpr-compat)
        (if (and (not (eq e :fail)) (equal (mapcar #'car e) targets)
                 (every (lambda (g) (member g guards :test #'equal)) static))
            (values e nil)
            (values (funcall guest-effects isa insn assume :host host :memory-model #'identity :slots slots :files files
                             :extra-readers extra-readers :fpr-compat fpr-compat)
                    `(and ,@(mapcar (lambda (a) `(= ,(car a) ,(cdr a))) assume)))))))

  (defun prove-guest-variant (isa host name variant &key slots files extra-readers fpr-compat)
    "-> (values status pinned-p) proving every write of VARIANT against raw
     guest semantics by SAT (memory model, byte order, :space wrapping,
     128-bit lanes and flags included); a guest's registers wider than the host's, write by host word
     (frontwide.lisp)"
    (multiple-value-bind (limb-width limbs stride) (guest-wide-spec isa host)
      (when limb-width
        (return-from prove-guest-variant
          (prove-guest-wide-variant isa host name variant limb-width limbs stride
                                    :slots slots :files files :extra-readers extra-readers :fpr-compat fpr-compat))))
    (let ((sl (or slots (guest-slots isa)))
          (fl (if files files (guest-files isa))))
      (destructuring-bind (cost guards writes assume) variant
        (declare (ignore cost))
        (let* ((insn (find-insn isa name))
               (*field-widths* (guest-field-widths isa insn))
               (*uwidth-leaf* (guest-uwidth-leaf-for isa :slots sl)))
          (multiple-value-bind (effects pin)
              (guest-proof-effects isa insn guards writes assume :host host :slots sl :files fl
                                   :extra-readers extra-readers :fpr-compat fpr-compat)
            (cond ((or (eq effects :fail) (not (equal (mapcar #'car effects) (mapcar #'car writes))))
                   (values (list :unsupported "symexec gives other writes") nil))
                  ;; trap conditions: their plan first, then the rest where they are 0 (PROVE-TRAP-WRITES)
                  ((assoc *guest-trap-place* effects :test #'equal)
                   (values (prove-trap-writes effects writes host (guest-field-widths isa insn) sl
                                              `(and ,@(remove-if #'seed-guard-p guards) ,@(and pin (list pin)))
                                              isa)
                           pin))
                  ;; a seed is in the effects already (GUEST-PROOF-EFFECTS folds it): no test of the plans.
                  ;; On a host with tiles that trap (:trap-tiles: x86's DIV under a guest's choice,
                  ;; GUARD-DIVISORS), none of them traps where the variant runs (PROVE-NO-HOST-TRAPS)
                  (t
                   (let* ((assume `(and ,@(remove-if #'seed-guard-p guards) ,@(and pin (list pin))))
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

  (defun prove-guest-tilings (isa host tilings &key slots files extra-readers fpr-compat)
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
                                                                                           :fpr-compat fpr-compat)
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

  (defun print-guest-tilings (isa host tilings &key (samples 0) slots files extra-readers)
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
                           for w in writes for steps in (writes-ssa writes #'write-kind)
                           do (format t " ~S:~{ ~S~}" (car w)
                                      (or steps (list (list :leaf (if (eq (car (cdr w)) :leaf) (second (cdr w)) :shared))))))
                     (when guards (format t " when~{ ~S~}" guards))
                     (when (> samples 0)
                       (multiple-value-bind (ok n)
                           (verify-guest-variant isa host (first x) v samples :slots slots :files files
                                                 :extra-readers extra-readers)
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

  (defun print-guest-proofs (title isa host tilings &key slots files extra-readers fpr-compat)
    (multiple-value-bind (rows pinned)
        (prove-guest-tilings isa host tilings :slots slots :files files
                             :extra-readers extra-readers :fpr-compat fpr-compat)
      (prove-report title rows)
      (format t "~A: ~D proved only under the variant's register numbers~%" title pinned)))

  (defun dump-guest-tilings (var-name tilings header-comment)
    "print TILINGS as a generated Lisp file binding VAR-NAME and *x86-plan-tiles*"
    (let ((*print-pretty* nil))
      (format t ";;;; ~A~%" header-comment)
      (format t "(in-package :isel)~%")
      (let ((*package* (find-package :keyword)))
        (format t "(setq ~S '" var-name)
        (prin1 tilings)
        (format t ")~%")
        (format t "(setq isel::*x86-plan-tiles* '")
        (prin1 (x86-plan-tiles (loop for x in tilings
                                     append (loop for v in (cdr x) append (mapcar #'cdr (third v))))))
        (format t ")~%")))))
