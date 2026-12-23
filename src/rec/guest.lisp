;;;; guest.lisp - a guest of the recompiler: its interface made from its declarations, one form a guest.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Several guests share a build (the PS3's PPU and SPU). Each declares its
;;;; register map (define-regmap, before emit.lisp) and then, in its pair
;;;; glue, itself:
;;;;
;;;;   (define-rec-guest :ppu :isa ppu :prefix rec :decode ppu-decode
;;;;     :fetch rec-fetch :plans (ppu-x86-tilings) :ends-block-p ppu-ends-block-p
;;;;     :hook-p ppu-hook-p :step ppu-step-body :step-default rec-step)
;;;;
;;;; which makes, named from PREFIX (rec-native for the prefix rec):
;;;;
;;;;   (P-begin)              the emitter's guest context (emit.lisp): its
;;;;                          GPR file, FPR file, pc and npc where its state
;;;;                          has them (DEFREGS, DEFCONTROL), its aliases
;;;;   (P-native insn emit)   its emitters, from PLANS (gen.lisp), their
;;;;                          state slots its own (rec-state-off and
;;;;                          rec-state-width resolved against its state)
;;;;   (P-ends-block-p insn) (P-hook-p insn)
;;;;                          from the compile-time predicates ENDS-BLOCK-P
;;;;                          and HOOK-P on its instructions
;;;;   P-step/NAME            an interpreter entry per instruction (C name
;;;;                          P_step_<index>): STEP, a macro of the
;;;;                          instruction's function, is its body
;;;;   (P-step-address insn)  that entry's address for a word; STEP-DEFAULT's
;;;;                          for a word with no instruction
;;;;   (P-translate pc) (P-lookup pc)
;;;;                          its blocks in block.lisp's table (keyed by
;;;;                          address: code that does not change once run),
;;;;                          FETCH reading its words
;;;;
;;;; With :stop-p F (a function of a guest address), a block ends before
;;;; an address where F is true (the GameCube's: code no block may hold).
;;;; With a devirtualisation fold for the guest (DEFINE-REC-GUEST-DEVIRT,
;;;; below), its translator's first pass runs the fold over the block, and a
;;;; block that ends in a call through a slot it decided (devirt.lisp) gets a
;;;; guarded call where the host's cost model prices it below the plain exit.
;;;; With :chain t its blocks' normal exits link (hosts.lisp): each block
;;;; gets a cell, and its run loop runs them with host-code-run-chain and
;;;; fills the cells. A local table's block gets a cell per instance, each
;;;; with the epoch it was filled in, which its exit compares with the
;;;; instance's (hosts.lisp, emit.lisp's rec-emit-link): a link made before a
;;;; write to the instance's code is not followed after it.
;;;;
;;;; Its run loops and its HOST-CODE-RUN (whose state type is its own) stay
;;;; in its glue: what "run until" means is the guest's (docs/rec.md). The
;;;; address-keyed run loops can come from DEFINE-REC-RUN-LOOPS (the end of
;;;; this file), from the guest's declared facts.
;;;; (define-rec-emitters guest :isa :prefix :decode :plans) makes P-begin,
;;;; P-native and the emitters alone, for a test that writes its blocks.

(in-package :rec)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *rec-address-guest* nil "the guest whose blocks block.lisp's table keeps")
  (defvar *rec-guest-hooked* nil
    "((guest . t-or-nil) ...): does one of GUEST's instructions call the HLE's hooks (DEFINE-REC-GUEST's
     :hook-p)? A fact of its ISA, which DEFINE-REC-RUN-LOOPS reads")

  (defun rec-guest-name (prefix suffix)
    (intern (concatenate 'string (symbol-name prefix) "-" suffix) :rec))

  (defun rec-guest-slot-limb (slot state &optional (limb-bits (if (rec-i386-p) 32 64)))
    "when SLOT names an upper limb (-HI or -L<k>, WIDE-HI-NAME) of a wider slot in STATE,
     return (values base-sym k limb-width)"
    (let* ((name (symbol-name slot))
           (n (length name))
           (slots (isel::guest-slots state))
           (hit-for (lambda (base k)
                      (let ((hit (assoc base slots :key #'symbol-name :test #'string=)))
                        (when (and hit (> (cdr hit) (* k limb-bits)))
                          (values (car hit) k (min limb-bits (- (cdr hit) (* k limb-bits)))))))))
      (cond ((and (> n 3) (string= "-HI" (subseq name (- n 3))))
             (funcall hit-for (subseq name 0 (- n 3)) 1))
            (t (let ((at (search "-L" name :from-end t)))
                 (when (and at (> (- n at) 2) (every #'digit-char-p (subseq name (+ at 2))))
                   (funcall hit-for (subseq name 0 at) (parse-integer name :start (+ at 2)))))))))

  (defun rec-guest-slots (form state)
    "FORM, an emitter gen.lisp made, with its state slots STATE's: each
     (rec-state-off SLOT) the slot's offset, each (rec-state-width SLOT) its
     bits (isel's GUEST-SLOTS, from DEFREGS and DEFCONTROL, or a wide slot's limb)"
    (cond ((atom form) form)
          ;; the recompiler's scratch word: the spill area's last slot (REC-SCRATCH-OFF-FORM)
          ((and (eq (car form) 'rec-state-off) (symbolp (second form))
                (string= (symbol-name (second form)) "REC-SCRATCH"))
           (rec-scratch-off-form state))
          ((and (eq (car form) 'rec-state-off) (symbolp (second form)))
           (let* ((slot (second form))
                  (direct (assoc (symbol-name slot) (isel::guest-slots state) :key #'symbol-name :test #'string=)))
             (if direct
                 ;; a register DEFREGS keeps in a struct slot of another name (the VU's P: :slot vu-preg)
                 (let ((f (let ((r (regs-file state slot nil))) (and r (rf-slot r) r))))
                   `(slot-offset ,state ,(if f
                                             (state-slot state (rf-slot f))
                                             (intern (symbol-name slot) (symbol-package state)))))
                 ;; a plain field of the state (a control place: REC-PLANS-CONTROL-IN-STATE's nnpc), else a
                 ;; wide slot's limb
                 (if (find (symbol-name slot) (core::struct-slot-specs state)
                           :key (lambda (s) (symbol-name (first s))) :test #'string=)
                     `(slot-offset ,state ,(intern (symbol-name slot) (symbol-package state)))
                 (let ((limb-bits (if (rec-i386-p) 32 64)))
                   (multiple-value-bind (base k) (rec-guest-slot-limb slot state limb-bits)
                     (if base
                         `(+ (slot-offset ,state ,(intern (symbol-name base) (symbol-package state)))
                             ,(* k (floor limb-bits 8)))
                         `(slot-offset ,state ,(intern (symbol-name slot) (symbol-package state))))))))))
          ((and (eq (car form) 'rec-state-width) (symbolp (second form)))
           (let ((slot (second form)))
             (or (cdr (assoc (symbol-name slot) (isel::guest-slots state)
                             :key #'symbol-name :test #'string=))
                 (multiple-value-bind (base k lw) (rec-guest-slot-limb slot state)
                   (declare (ignore base k))
                   lw)
                 (error "~S has no state slot ~S (DEFREGS, DEFCONTROL)" state slot))))
          ;; a register of a file (isel's (:rf FILE n)): its offset, the file's start and N elements in, and bits
          ((and (member (car form) '(rec-file-off rec-file-width)) (symbolp (second form)))
           (let ((f (or (find (symbol-name (second form)) (find-regs state)
                              :key (lambda (r) (symbol-name (rf-name r))) :test #'string=)
                        (error "~S has no register file ~S (DEFREGS)" state (second form)))))
             (unless (and (integerp (rf-width f)) (member (rf-width f) '(32 64 128)))
               (error "the file ~S of ~S is ~S bits wide: the emitter moves 32, 64 or 128" (second form) state
                      (rf-width f)))
             (if (eq (car form) 'rec-file-width)
                 (rf-width f)
                 `(+ (slot-offset ,state ,(state-slot state (rf-slot f)))
                     (* ,(floor (rf-width f) 8) ,(rec-guest-slots (third form) state))))))
          (t (let ((head nil) (tail nil) (cur form))
               (loop while (and (consp cur)
                                (not (and (member (car cur) '(rec-state-off rec-state-width rec-file-off rec-file-width))
                                          (symbolp (second cur)))))
                     do (let ((cell (list (rec-guest-slots (car cur) state))))
                          (if tail (rplacd tail cell) (setq head cell))
                          (setq tail cell))
                        (setq cur (cdr cur)))
               (when cur
                 ;; a tail that is itself a state reference is translated as one form; any other atom tail is kept
                  (let ((rest (if (consp cur) (rec-guest-slots cur state) cur)))
                   (if tail (rplacd tail rest) (setq head rest))))
               head))))

  (defun rec-word-type (guest ib)
    "the type of GUEST's instruction word, from DEFCONTROL's :insn-bytes IB: u32 for 2 or 4 bytes (every
     guest with words, including 16-bit sub-ISAs, and for instructions of varying size such as the 68000's,
     whose decoder takes their first two 16-bit words), u64 for 8 (the C bitcode's)"
    (case ib
      ((1 2 4 :variable) 'u32)
      (8 'u64)
      (t (error "the recompiler takes instruction words of 1, 2, 4 or 8 bytes; ~S's DEFCONTROL :insn-bytes is ~S"
                guest ib))))

  (defun rec-insn-order (insn)
    "when all INSN does is order its thread's accesses (core's ORDER-ACCESSES), under tests of its own word at most: its
     body, each of these the host layer's barriers for its pairs (REC-EMIT-ORDER), or nothing in a build whose guest
     threads never run at once, as ORDER-ACCESSES is there; else nil"
    (let ((found nil))
      (labels ((walk (x)
                 (cond ((null x) nil)
                       ((atom x) (return-from rec-insn-order nil))
                       ((eq (car x) 'order-accesses)
                        (setq found t)
                        (and (build-has :threads-host) (list 'rec-emit-order (order-mask (cdr x)))))
                       ((eq (car x) 'progn) (cons 'progn (mapcar #'walk (cdr x))))
                       ((eq (car x) 'case)
                        (list* 'case (second x) (mapcar (lambda (c) (cons (car c) (mapcar #'walk (cdr c)))) (cddr x))))
                       (t (return-from rec-insn-order nil)))))
        (let ((body (walk (cons 'progn (isel::insn-canon insn)))))
          (and found body)))))

  (defun rec-guest-emitters (guest isa prefix plans &optional native-p)
    "GUEST's emitters from PLANS ((name variant...) ...): (values the
     definitions, the native dispatch's cases, the names covered, with
     NATIVE-P the cases of the guards' test, the cold-exact fallback cases,
     and the guest's chain FP mode word)"
    (let* ((state (getf (guest-context guest) :state)) (defs nil) (cases nil) (names nil) (tests nil)
           (cold-cases nil) (mode-counts nil)
           (contract-slots
             (let ((out nil))
               (dolist (x plans out)
                 (dolist (v (cdr x))
                   (dolist (g (second v))
                     (when (and (isel::contract-guard-p g) (eq (car g) 'isel::dead-fields))
                       (pushnew (second g) out)))))))
           (*rec-note-slots* (union *rec-note-slots* contract-slots))
           (*rec-gen-word-type* (rec-word-type guest (getf (guest-context guest) :insn-bytes)))
           (*rec-gen-spill-slots* (rec-spill-slots (getf (guest-context guest) :state)))
           (*rec-gen-vec-files* (getf (guest-context guest) :vec-files))
           (*writes-order-memo* (make-hash-table :test 'eq))
           (*writes-pool-memo* (make-hash-table :test 'eq))
           (*variant-share-base-memo* (make-hash-table :test 'eq))
           ;; asked of the guest: the answer, the plan with its registers counted, is kept (*WRITES-ORDER-MEMO*)
           ;; and is what the emitter is written from
           (fits-p (fits-on isa)))
      (dolist (x (remove-if (lambda (x) (rec-insn-order (find-insn isa (first x)))) plans))
        (destructuring-bind (name &rest variants) x
          ;; the guards of a variant that has very many, as the few cases they leave out
          (let ((fields (insn-fields (find-insn isa name))))
            (setq variants (mapcar (lambda (v) (list* (first v) (guards-worked-out (second v) fields) (cddr v))) variants)))
          ;; variants none of which fits: taken apart on their static choices, which may fit (VARIANTS-STATIC-SPLIT)
          (when (and variants (notany fits-p variants))
            (setq variants (variants-static-split variants)))
          ;; and one that fits through the spill area alone, where its parts need none
          (setq variants (let ((isel::*prove-isa* isa)) (variants-split-spilled variants)))
          ;; when an AOT build's fitting variants all require post-baseline CPU features, append proved baseline fallbacks
          (when (and variants (fboundp 'host-baseline-variants) (fboundp 'host-variant-feature-mask))
            (let ((fit (remove-if-not fits-p variants)))
              (when (and fit (every (lambda (v) (/= (host-variant-feature-mask v) 0)) fit))
                (let ((fb (remove-if-not (lambda (v) (and (funcall fits-p v) (= (host-variant-feature-mask v) 0)))
                                         (host-baseline-variants isa name))))
                  (when fb (setq variants (append variants fb)))))))
          ;; tally non-reset host FP modes named by fitting variants (chain mode = most common)
          (dolist (v variants)
            (when (funcall fits-p v)
              (let ((w (rec-host-mode-word (variant-host-mode-spec (second v)))))
                (when (and (integerp w) (/= w (rec-host-fp-reset-word)))
                  (let ((e (assoc w mode-counts)))
                    (if e (incf (cdr e)) (push (cons w 1) mode-counts)))))))
          ;; one that isel covers and the map cannot hold says so, with the numbers
          (when (rec-say-unfit (find-insn isa name) variants)
            (let ((insn (find-insn isa name))
                  (fn (rec-guest-name prefix (format nil "NATIVE/~A" (symbol-name name)))))
              (push (rec-guest-slots (gen-emitter fn insn variants) state) defs)
              (push `(,(insn-index insn) (,fn insn emit)) cases)
              (when (variants-have-cold-exact-p insn variants)
                (let ((cfn (rec-guest-name prefix (format nil "COLD/~A" (symbol-name name)))))
                  (push (rec-guest-slots (gen-cold-emitter cfn insn variants) state) defs)
                  (push `(,(insn-index insn) (,cfn insn)) cold-cases)))
              (when native-p
                (let ((test (rec-guest-name prefix (format nil "NATIVE-P/~A" (symbol-name name)))))
                  (push (rec-guest-slots (gen-native-test test insn variants) state) defs)
                  (push `(,(insn-index insn) (,test insn)) tests)))
              (push name names)))))
      ;; a barrier has no plan (it writes nothing isel could compare): the host layer's own barriers, by what it orders
      (dolist (insn (isa-insn-list isa))
        (let ((body (rec-insn-order insn)))
          (when body
            (let ((fn (rec-guest-name prefix (format nil "NATIVE/~A" (symbol-name (insn-name insn)))))
                  (word (rec-word-type guest (getf (guest-context guest) :insn-bytes)))
                  ;; the fields its tests read
                  (fields (remove-if-not (lambda (f) (isel::mentions-p body (list (first f)))) (insn-fields insn))))
              (push `(defun ,fn (insn emit)
                       (declare (type ,word insn) (ignorable insn))
                       (when emit
                         ,(if fields
                              `(let ,(mapcar (lambda (f) `(,(first f) (ldb (byte ,(third f) ,(second f)) insn))) fields) ,body)
                              body))
                       t)
                    defs)
              (push `(,(insn-index insn) (,fn insn emit)) cases)
              (when native-p (push `(,(insn-index insn) t) tests))
              (push (insn-name insn) names)))))
      (let ((chain-fp-word +rec-fp-reset+))
        (when mode-counts
          (setq chain-fp-word (car (first (sort mode-counts #'> :key #'cdr)))))
        (values (nreverse defs) (sort cases #'< :key #'car) (reverse names)
                (sort tests #'< :key #'car) (sort cold-cases #'< :key #'car) chain-fp-word))))

  (defun rec-flush-tcold-defun (fn cold-exact ib &optional step-address)
    "shared generator for a guest's deferred cold trap stub flusher: tries COLD-EXACT when room permits,
     else falls back to the guest's interpreter step, preserving per-instruction metadata around the stubs"
    (let ((cword-form (if (eql ib 8) 'c-insn '(wrap 32 c-insn))))
      `(defun ,fn ()
         "emit this guest's deferred cold trap stubs (exact unconditional variant when available, else interpreter)"
         (when (> *rec-tcold-n* 0)
           (let ((nc *rec-tcold-n*)
                 (saved-pc *rec-insn-pc*) (saved-idx *rec-insn-index*)
                 (saved-word *rec-insn-word*) (saved-nb *rec-native-before*))
             (declare (type u32 nc saved-idx saved-nb) (type u64 saved-pc saved-word))
             (setq *rec-tcold-n* 0)
             (dotimes (k nc)
               (rec-patch-rel32 (aref *rec-tcold-jmp* k))
               (setq *rec-dirty* (aref *rec-tcold-dirty* k)
                     *rec-vdirty* (aref *rec-tcold-vdirty* k)
                     *rec-fp-cur-word* (aref *rec-tcold-pre-fp* k)
                     *rec-insn-pc* (aref *rec-tcold-pc* k)
                     *rec-insn-index* (aref *rec-tcold-idx* k)
                     *rec-native-before* (aref *rec-tcold-nbefore* k)
                     *rec-insn-word* (aref *rec-tcold-insn* k))
               (let ((c-insn (aref *rec-tcold-insn* k)))
                 (declare (type u64 c-insn))
                 (if (and (= (aref *rec-tcold-kind* k) 1)
                          (rec-tcold-room-p)
                          (with-rec-undo (progn) (,cold-exact ,cword-form)))
                     (progn
                       (rec-flush-dirty-mask (logand *rec-dirty* (lognot (aref *rec-tcold-post-dirty* k)))
                                             (logand *rec-vdirty* (lognot (aref *rec-tcold-post-vdirty* k))))
                       (rec-fp-ensure (aref *rec-tcold-post-fp* k))
                       (rec-emit-jmp (aref *rec-tcold-ret* k)))
                     (progn
                       (rec-emit-fallback (aref *rec-tcold-pc* k) (aref *rec-tcold-idx* k) c-insn
                                          ,@(when step-address `((,step-address ,cword-form))))
                       (rec-fp-ensure (aref *rec-tcold-post-fp* k))
                       (rec-emit-jmp (aref *rec-tcold-ret* k))))))
             (setq *rec-dirty* 0 *rec-vdirty* 0
                   *rec-insn-pc* saved-pc *rec-insn-index* saved-idx
                   *rec-insn-word* saved-word *rec-native-before* saved-nb)))
         nil))))

(defun rec-tcold-room-p ()
  "does *REC-CODE* and the constant pool have room for one cold-end exact variant plus space stubs and pool?"
  (and (<= (+ *rec-pos* +rec-insn-max-bytes+ (* 96 (+ *rec-scold-n* 1))
              15 (* 16 (+ *rec-npool* +rec-pool-insn+)))
           (length *rec-code*))
       (<= (+ *rec-npool* +rec-pool-insn+) +rec-pool-max+)
       (<= (+ *rec-nfix* +rec-pool-insn-loads+) +rec-pool-loads+)))

(defun rec-room-p ()
  "is there room in *rec-code* (up to *rec-code-limit*) and in the block's
   pool for one more instruction and then the block's end? The end: the
   dirty aliases stored, pc and npc, the count, the exit sequence (at most
   *rec-nalias* + 16 forms of 15 bytes, 2 more for the table probe's call where the block may end in one),
   pending space and trap cold stubs, and the pool, 16-aligned, with the
   values and reads the next instruction may add"
  (and (<= (+ *rec-pos* +rec-insn-max-bytes+ (* 15 (+ *rec-nalias* 32 (* 2 *rec-probe-room*)))
              (* 96 (+ *rec-scold-n* 1))
              (* 512 (+ *rec-tcold-n* 1))
              15 (* 16 (+ *rec-npool* +rec-pool-insn+))
              ;; and the stubs of the block's prefix exits, the next instruction's too (block.lisp)
              (* (rec-prefix-stub-bytes) (+ *rec-prefix-n* *rec-prefix-exit*)))
           *rec-code-limit*)
       (<= (+ *rec-npool* +rec-pool-insn+) +rec-pool-max+)
       (<= (+ *rec-nfix* +rec-pool-insn-loads+) +rec-pool-loads+)))

  (defun rec-predicate-emitters (isa state prefix &optional (emit-vars t))
    "definitions for ISA's DEFPREDICATE on STATE under PREFIX: condition plans,
     predicate field position/own-cond tables, carried-state tracking, and
     P-GUARDED-NATIVE"
    (let* ((pred (core:find-predicate isa))
           (ih (host-layer (rec-host-key) :isel-host))
           (cplans (isel::guest-predicate-plans isa (isel::isel-host ih)))
           (unconds (isel::guest-predicate-uncond-codes isa))
           (pfield (getf pred :field))
           (pwidth (or (getf pred :width) 4))
           (puncond (or (getf pred :uncond) 14))
           (carried (getf pred :carried))
           (insns (isa-insn-list isa))
           (pkg (symbol-package isa))
           (decode (find-symbol (format nil "~A-DECODE" (symbol-name isa)) pkg))
           (native (rec-guest-name prefix "NATIVE"))
           (refused (rec-guest-name prefix "REFUSED"))
           (cond-val (rec-guest-name prefix "COND-VALUE"))
           (cond-uncond (rec-guest-name prefix "COND-UNCOND-P"))
           (pred-pos (rec-guest-name prefix "PRED-POS"))
           (pred-own (rec-guest-name prefix "PRED-OWN-P"))
           (pred-state (rec-guest-name prefix "PRED-STATE"))
           (pred-now (rec-guest-name prefix "PRED-NOW"))
           (pred-slot (rec-guest-name prefix "PRED-SLOT"))
           (carried-written (rec-guest-name prefix "CARRIED-WRITTEN"))
           (carried-read (rec-guest-name prefix "CARRIED-READ"))
           (carried-write (rec-guest-name prefix "CARRIED-WRITE"))
           (carried-sync (rec-guest-name prefix "CARRIED-SYNC"))
           (carried-done (rec-guest-name prefix "CARRIED-DONE"))
           (guarded-native (rec-guest-name prefix "GUARDED-NATIVE"))
           (ib (or (isel::guest-insn-bytes isa) 4))
           (cdefs nil)
           (ccases nil))
      (dolist (c cplans)
        (when (third c)
          (let ((fn (rec-guest-name prefix (format nil "COND/~D" (first c)))))
            (push (rec-guest-slots (gen-value-emitter fn (third c)) state) cdefs)
            (push `(,(first c) (,fn emit)) ccases))))
      (let* ((pos-groups
               (when pfield
                 (let ((by nil))
                   (dolist (i insns by)
                     (let ((f (find pfield (insn-fields i) :key #'first :test #'core::same-name-p)))
                       (when f
                         (let ((e (assoc (second f) by)))
                           (if e (push (insn-index i) (cdr e)) (push (list (second f) (insn-index i)) by)))))))))
             (own-indices
               (when pfield
                 (loop for i in insns
                       when (and (find pfield (insn-fields i) :key #'first :test #'core::same-name-p)
                                 (getf (insn-props i) :own-cond))
                         collect (insn-index i))))
             (cfields (and carried (getf carried :fields)))
             (active-mask (and carried (getf carried :active-mask)))
             (cond-shift (and carried (getf carried :cond-shift)))
             (cond-width (and carried (or (getf carried :cond-width) pwidth)))
             (advance (and carried (getf carried :advance)))
             (written-cases
               (when carried
                 (loop for i in insns
                       for expr = (isel::guest-predicate-carried-written isa i)
                       when expr
                         collect `(,(insn-index i)
                                   (let ,(mapcar (lambda (f) `(,(first f) (ldb (byte ,(third f) ,(second f)) insn)))
                                                 (insn-fields i))
                                     (declare (ignorable ,@(mapcar #'first (insn-fields i))))
                                     (wrap ,(getf carried :width) ,expr))))))
             (sync-forms
               (when carried
                 (let ((by-slot nil))
                   (dolist (cf cfields)
                     (let ((e (assoc (first cf) by-slot :test #'core::same-name-p)))
                       (if e (push cf (cdr e)) (push (list (first cf) cf) by-slot))))
                   (loop for (sl . cfs) in (nreverse by-slot)
                         for rf = (core::regs-file state sl)
                         for sl-sym = (if rf (state-slot state (core::rf-slot rf))
                                          (intern (symbol-name sl) (symbol-package state)))
                         for cmask = (loop for cf in cfs
                                           for (w pos) = (multiple-value-list
                                                          (isel::field-position isa (list :flag sl (second cf))))
                                           when (and (integerp w) (integerp pos))
                                             sum (ash (- (ash 1 w) 1) pos))
                         for or-terms = (loop for cf in cfs
                                              for (w pos) = (multiple-value-list
                                                             (isel::field-position isa (list :flag sl (second cf))))
                                              when (and (integerp w) (integerp pos))
                                                collect `(ash (ldb (byte ,w ,(third cf)) ,pred-now) ,pos))
                         when or-terms
                           collect `(rec-slot-mask-update (slot-offset ,state ,sl-sym) ,cmask
                                                          (logior ,@or-terms))))))
             (write-forms
               (when carried
                 (let ((by-slot nil))
                   (dolist (cf cfields)
                     (let ((e (assoc (first cf) by-slot :test #'core::same-name-p)))
                       (if e (push cf (cdr e)) (push (list (first cf) cf) by-slot))))
                   (loop for (sl . cfs) in (nreverse by-slot)
                         for rf = (core::regs-file state sl)
                         for acc = (if rf (core::rf-slot rf)
                                       (intern (format nil "~A-~A" (symbol-name state) (symbol-name sl))
                                               (symbol-package state)))
                         collect `(setf (,acc cpu)
                                        ,(reduce (lambda (form cf)
                                                   (multiple-value-bind (w pos)
                                                       (isel::field-position isa (list :flag sl (second cf)))
                                                     (if (and (integerp w) (integerp pos))
                                                         `(dpb (ldb (byte ,w ,(third cf)) v) (byte ,w ,pos) ,form)
                                                         form)))
                                                 cfs :initial-value `(,acc cpu)))))))
             (read-terms
               (when carried
                 (loop for cf in cfields
                       for rf = (core::regs-file state (first cf))
                       for acc = (if rf (core::rf-slot rf)
                                     (intern (format nil "~A-~A" (symbol-name state) (symbol-name (first cf)))
                                             (symbol-package state)))
                       for (w pos) = (multiple-value-list
                                      (isel::field-position isa (list :flag (first cf) (second cf))))
                       when (and (integerp w) (integerp pos))
                         collect `(ash (ldb (byte ,w ,pos) (,acc cpu)) ,(third cf)))))
             (wt (rec-word-type state (or (isel::guest-insn-bytes isa) 4))))
        `(,@(when emit-vars
              `((declaim (type u32 ,pred-state ,pred-now ,pred-slot))
                (define-tls ,pred-state ,pred-now ,pred-slot)
                (defparameter ,pred-state 0)
                (defparameter ,pred-now 0)
                (defparameter ,pred-slot 0)))
          ,@(nreverse cdefs)
          (defun ,cond-val (c emit)
            (declare (type u32 c) ,@(unless ccases '((ignore c emit))))
            (case c ,@(nreverse ccases) (t 255)))
          (defun ,cond-uncond (c)
            (declare (type u32 c) ,@(unless unconds '((ignore c))))
            ,(if unconds `(case c (,unconds t) (t nil)) nil))
          (defun ,pred-pos (insn)
            (declare (type ,wt insn) ,@(unless pos-groups '((ignore insn))))
            ,(if pos-groups
                 `(case (,decode insn)
                    ,@(mapcar (lambda (e) `(,(sort (cdr e) #'<) ,(car e))) pos-groups)
                    (t 255))
                 255))
          (defun ,pred-own (insn)
            (declare (type ,wt insn) ,@(unless own-indices '((ignore insn))))
            ,(if own-indices `(case (,decode insn) (,(sort own-indices #'<) t) (t nil)) nil))
          ,@(when carried
              `((defun ,carried-written (insn)
                  (declare (type ,wt insn) ,@(unless written-cases '((ignore insn))))
                  ,(if written-cases `(case (,decode insn) ,@written-cases (t #x100)) #x100))
                (defun ,carried-read (cpu)
                  (declare (type ,state cpu))
                  (logior ,@read-terms))
                (defun ,carried-write (cpu v)
                  (declare (type ,state cpu) (type u32 v))
                  ,@write-forms
                  nil)
                (defun ,carried-sync ()
                  (when (/= ,pred-now ,pred-slot)
                    ,@sync-forms
                    (setq ,pred-slot ,pred-now))
                  nil)
                (defun ,carried-done (insn fallback)
                  (declare (type ,wt insn) (type u8 fallback))
                  (let* ((w (,carried-written insn))
                         (cur ,pred-now)
                         (new (cond ((/= w #x100) w)
                                    ((/= (logand cur ,active-mask) 0) (,advance cur))
                                    (t cur))))
                    (when (or (= fallback 1) (/= w #x100))
                      (setq ,pred-slot new))
                    (when (and (= fallback 0) (= *rec-two-ways* 1) (/= (logand cur ,active-mask) 0))
                      (setq ,pred-slot #x100))
                    (setq ,pred-now new))
                  nil)))
          (defun ,guarded-native (at insn emit)
            "emit or count INSN at AT under its declared predicate (DEFPREDICATE)"
            (declare (type u64 at) (type ,wt insn) (ignorable at))
            (let* ((pos (,pred-pos insn))
                   ,@(when carried
                       `((in-carried (/= (logand ,pred-now ,active-mask) 0))))
                   (c (cond ,@(when pfield `(((/= pos 255) (ldb (byte ,pwidth pos) insn))))
                            ,@(when carried `((in-carried (ldb (byte ,cond-width ,cond-shift) ,pred-now))))
                            (t ,puncond)))
                   (word ,(if pfield
                              `(if (and (/= pos 255) (not (,pred-own insn)))
                                   (dpb ,puncond (byte ,pwidth pos) insn)
                                   insn)
                              'insn)))
              (declare (type u32 c) (type ,wt word) (type u8 pos) ,@(unless pfield '((ignorable pos))))
              ,@(when carried
                  `((setq ,pred-state (if in-carried (logior (ash ,puncond ,cond-shift) (logand ,pred-now ,active-mask)) 0))))
              (setq *rec-writes-npc* 0 *rec-two-ways* 0)
              (cond ((not (,native word nil)) nil)
                    ((and (not (,cond-uncond c)) (= (,cond-val c nil) 255)) nil)
                    ((not emit)
                     (unless (,cond-uncond c) (rec-need-temps (,cond-val c nil)))
                     t)
                    (t
                     (let (,@(when carried `((slot ,pred-slot))))
                       ,@(when carried '((declare (type u32 slot))))
                       (or (with-rec-undo (,refused (wrap 32 (,decode insn)))
                             (let ((patch 0) (pre-fp *rec-fp-cur-word*))
                               (declare (type u32 patch pre-fp))
                               ,@(when carried
                                   `((when (= *rec-two-ways* 1) (,carried-sync))))
                               (unless (,cond-uncond c)
                                 (when (= *rec-writes-npc* 1)
                                   (rec-store-pc (rec-npc-off) (wrap 64 (+ at ,ib))))
                                 (let ((r (,cond-val c t)))
                                   (declare (type u8 r))
                                   (setq patch (rec-cond-skip r))
                                   (rec-temp-free r 255)))
                               (,native word t)
                               (when (/= patch 0)
                                 (rec-fp-ensure pre-fp)
                                 (rec-patch-rel32 patch)
                                 (when (= *rec-writes-npc* 1)
                                   (if (= *rec-exit-ntargets* 1)
                                       (rec-note-exit-2 *rec-exit-target0* (wrap 64 (+ at ,ib)))
                                       (setq *rec-exit-ntargets* 0 *rec-exit-target0* 0 *rec-exit-target1* 0))))
                               t))
                           ;; taken back, its write of the carried state is too
                           (progn ,@(when carried `((setq ,pred-slot slot))) nil)))))))))))

  (defmacro define-rec-emitters (guest &key isa prefix decode plans native-p)
    "GUEST's emitter context and emitters alone (P-begin, P-native,
     P-native/NAME, P-covered-names; the file's header): what a test that
     writes its blocks itself needs. With NATIVE-P, also P-native-p: (P-native-p
     insn), true when P-native would take INSN, with nothing emitted or
     counted (a guest whose plans have guards on a mode, the 68000's: its
     block ends at an instruction no plan takes)"
    (let* ((c (guest-context guest))
           (state (getf c :state))
           (aliases (getf c :aliases))
           (pred (core:find-predicate isa))
           (carried (and pred (getf pred :carried)))
           (csym (and carried (isel::guest-predicate-carried-sym pred)))
           (pred-state (rec-guest-name prefix "PRED-STATE"))
           (pred-now (rec-guest-name prefix "PRED-NOW"))
           (pred-slot (rec-guest-name prefix "PRED-SLOT"))
           (ib (or (and (integerp (getf c :insn-bytes)) (getf c :insn-bytes))
                   (isel::guest-insn-bytes isa))))
      (when (> (length aliases) (length (remove-duplicates aliases)))
        (error "define-rec-guest: ~S names an alias register twice" guest))
      (let ((*rec-statics* (if (and csym (not (assoc csym *rec-statics*)))
                               (cons (list csym pred-state) *rec-statics*)
                               *rec-statics*)))
        (multiple-value-bind (defs cases names tests cold-cases chain-fp-word)
            (rec-guest-emitters guest isa prefix (eval plans) native-p)
          `(progn
             ,@(when pred
                 `((declaim (type u32 ,pred-state ,pred-now ,pred-slot))
                   (define-tls ,pred-state ,pred-now ,pred-slot)
                   (defparameter ,pred-state 0)
                   (defparameter ,pred-now 0)
                   (defparameter ,pred-slot 0)))
             (defun ,(rec-guest-name prefix "BEGIN") ()
               "the emitter's guest context: this guest's"
               (setq *rec-gprs* ,(getf c :gprs)
                     *rec-gpr-count* ,(getf c :gpr-count)
                     *rec-gprs-held* ,(getf c :held)
                     *rec-vgprs* ,(getf c :vgprs)
                     *rec-gpr-bytes* ,(getf c :gpr-bytes)
                     *rec-gpr-stride* ,(getf c :gpr-slot-bytes)
                     *rec-gpr-base* ,(if (getf c :gpr-slot) `(slot-offset ,state ,(getf c :gpr-slot)) 0)
                     *rec-fpr-base* ,(if (getf c :fpr-slot) `(slot-offset ,state ,(getf c :fpr-slot)) 0)
                     *rec-spill-base* ,(if (> (rec-spill-slots state) 0) `(slot-offset ,state ,(rec-spill-slot state)) 0)
                     *rec-pc-at* (slot-offset ,state ,(getf c :pc-slot))
                     *rec-npc-at* (slot-offset ,state ,(getf c :npc-slot))
                     *rec-pc-bytes* ,(getf c :pc-bytes)
                     *rec-insn-bytes* ,(or ib 0)
                     *rec-nalias* ,(length aliases)
                     *rec-call-hook* 0
                     *rec-call-hook-on* 0
                     *rec-chain* 0                  ; a linking guest's translator sets it after
                     *rec-prefix-exit* 0            ; block.lisp's translator sets it after
                     *rec-step-pos* 0
                     *rec-fp-chain-word* ,chain-fp-word)
               ,@(loop for r in aliases for k from 0 collect `(setf (aref *rec-alias-regs* ,k) ,r))
               ,@(when (regmap-numbers-opt :membase)
                   `((when (= *rec-mem-flat* 1)
                       (setf (aref *rec-alias-regs* ,(length aliases)) (rec-reg :membase))
                       (setq *rec-nalias* ,(+ (length aliases) 1)))))
               nil)
             ,@defs
             (defun ,(rec-guest-name prefix "NATIVE-CASE") (insn emit)
               "P-NATIVE's dispatch: INSN's emitter"
               (declare (type ,(rec-word-type guest (getf c :insn-bytes)) insn))
               (case (,decode insn)
                 ,@cases
                 (t nil)))
             (defun ,(rec-guest-name prefix "COLD-EXACT") (insn)
               "P-COLD-EXACT: emit INSN's unconditional fallback variant in the block's cold end -> t or nil"
               (declare (type ,(rec-word-type guest (getf c :insn-bytes)) insn)
                        ,@(unless cold-cases '((ignore insn))))
               ,(if cold-cases
                    `(case (,decode insn)
                       ,@cold-cases
                       (t nil))
                    nil))
             ,(rec-flush-tcold-defun (rec-guest-name prefix "FLUSH-TCOLD")
                                     (rec-guest-name prefix "COLD-EXACT") ib)
             (define-rec-refused ,(rec-guest-name prefix "REFUSED") ,isa)
             (defun ,(rec-guest-name prefix "NATIVE") (insn emit)
               "INSN's native emitter (EMIT: write its code, else count its
                registers) -> t, or nil: no plan, a guard fails, or its code was taken back (gen.lisp, WITH-REC-UNDO)"
               (declare (type ,(rec-word-type guest (getf c :insn-bytes)) insn))
               (if emit
                   (with-rec-undo (,(rec-guest-name prefix "REFUSED") (wrap 32 (,decode insn)))
                     (,(rec-guest-name prefix "NATIVE-CASE") insn t))
                   (,(rec-guest-name prefix "NATIVE-CASE") insn nil)))
             ,@(when native-p
                 `((defun ,(rec-guest-name prefix "NATIVE-P") (insn)
                     "true when INSN has a native plan whose guards hold (P-NATIVE's test, nothing emitted)"
                     (declare (type ,(rec-word-type guest (getf c :insn-bytes)) insn))
                     (case (,decode insn)
                       ,@tests
                       (t nil)))))
             ,@(when pred (rec-predicate-emitters isa state prefix nil))
             (eval-when (:compile-toplevel :load-toplevel :execute)
               (defun ,(rec-guest-name prefix "COVERED-NAMES") () ',names)))))))

;;; ---- the guarded call: a call through a slot made direct where the fold knows its target ----------------
;;; A guest's devirtualisation fold (devirt.lisp's DEFINE-REC-DEVIRT, made from its description) and the RTTI
;;; reader whose decisions it gives (core's DEFINE-RTTI, the machine's, fed by its loader) are declared for the
;;; guest before its DEFINE-REC-GUEST:
;;;
;;;   (define-rec-guest-devirt GUEST FOLD RTTI)
;;;
;;; Its translator (an address table's) then runs the fold in its first pass: (FOLD-begin) at the block's start,
;;; (FOLD-step insn pc) for each instruction. A block whose last instruction is an indirect branch through a slot
;;; the fold decided (RTTI-devirt's 1 to 3, the target in RTTI-target), written natively (it wrote npc), ends in
;;; two exits: npc compared with the target, the direct exit where they are equal (pc the target, linked through
;;; a cell of its own, which names only the block there: no key test), the block's plain exit where not (pc =
;;; npc, its own cells). That cell is pc-unique: it is given out the first time since the last drop (*rec-cells*
;;; below +code-links+), no block that takes a cell again goes in until the next drop (*rec-cells-once*,
;;; block.lisp's rec-full-cause 4: every block is dropped and cells start from 0), and the run loop fills it only
;;; with the block at the pc the exit left (rec-link-pending: the pending pc and generation); a drop of every block
;;; (code gone, the region or the table full) takes the exit's block with it, and the new block at the pc is
;;; translated with a new cell. The compare is of the word the branch goes to, the slot's: exact for each decision
;;; with nothing loaded again (the vptr's register is most often the slot's by then), and kept for a decision the
;;; fold proved, as one compare keeps the exit exact whatever the fold's facts missed. Both exits count the block's
;;; instructions and take its cost from the budget as the plain end does (rec-emit-end, in JIT and ahead of time
;;; alike). The host's emitter prices the two exits by its cost model (REC-EXIT-PC-UNITS, emitx86.lisp's): on a
;;; host with no price, or whose guarded exit does not cost less than its plain one, the translator keeps the
;;; plain exit and does not run the fold. *REC-DEVIRT-EXITS* counts the guarded exits written.

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *rec-guest-devirt* nil "((guest fold rtti) ...): DEFINE-REC-GUEST-DEVIRT's, read by DEFINE-REC-GUEST"))

(defmacro define-rec-guest-devirt (guest fold rtti)
  "GUEST's translator runs the fold FOLD (a DEFINE-REC-DEVIRT prefix), whose decisions are the RTTI reader RTTI's
   (a DEFINE-RTTI prefix): before GUEST's DEFINE-REC-GUEST (the section's header)"
  (when (assoc guest *rec-guest-hooked*)
    (error "define-rec-guest-devirt: ~S's DEFINE-REC-GUEST came before it, so its translator would not run ~S"
           guest fold))
  (setq *rec-guest-devirt* (cons (list guest fold rtti) (remove guest *rec-guest-devirt* :key #'first)))
  '(progn))

(declaim (type u64 *rec-devirt-exits*))
(defparameter *rec-devirt-exits* 0 "blocks written with a guarded call's two exits (the section's header)")

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun rec-devirt-plan (devirt local explore)
    "the guarded call of a translator given DEVIRT ((fold rtti pc-bytes): DEFINE-REC-GUEST-DEVIRT's and the guest's
     pc width, or nil): (the fold's begin, its step, the RTTI reader's target) where the host's guarded exit costs
     less than its plain one (REC-EXIT-PC-UNITS), the table is the address one and the translator not the
     explorer's; else nil"
    (when (and devirt (not local) (not explore) (fboundp 'rec-exit-pc-units))
      (let ((plain (rec-exit-pc-units :npc (third devirt))) (guarded (rec-exit-pc-units :guarded (third devirt))))
        (when (and plain guarded (< guarded plain))
          (destructuring-bind (fold rtti pc-bytes) devirt
            (declare (ignore pc-bytes))
            (list (intern (format nil "~A-BEGIN-DEFERRED" (symbol-name fold)) :rec)
                  (intern (format nil "~A-STEP" (symbol-name fold)) :rec)
                  (intern (format nil "~A-TARGET" (symbol-name rtti)) (symbol-package rtti))
                  (intern (format nil "~A-FLUSH-COUNTS" (symbol-name fold)) :rec)))))))

  (defun rec-guest-translator (table chain prefix begin translate lookup fetch hook native ends step-address ib
                               &optional (guard -1) call-hook call-hook-if stop-p explore no-chain devirt pred-hooks idiom
                                 probe keyed step-pos (link-ctx -1) emit-mem no-probe-in prelink-attach)
    "a guest's translator and lookup: in block.lisp's table (TABLE :address,
     PC a guest address), or in its local code table (:local, lcode.lisp:
     INST its instance, MEM its memory, PC an address in it, wrapping); with
     CHAIN, each block of the address table gets a link cell (hosts.lisp).
     With EXPLORE (explore.lisp, an address table's): the translator alone, its
     words the explorer's (REC-EXPLORE-FETCH, to REC-EXPLORE-STOP-P), each
     instruction's start marked, the block written and not committed. With
     DEVIRT, the guarded call (the section's header; REC-DEVIRT-PLAN). With
     PROBE (an address table's, CHAIN), an exit after a native branch whose
     cells name other blocks looks its pc up in the table (hosts.lisp, the
     table probe) on a 64-bit host"
    (when explore
      (setq fetch 'rec-explore-fetch stop-p 'rec-explore-stop-p))
    (let* ((local (eq table :local))
           (p-guarded (getf pred-hooks :guarded-native))
           (p-now (getf pred-hooks :pred-now))
           (p-slot (getf pred-hooks :pred-slot))
           (p-done (getf pred-hooks :carried-done))
           (p-sync (getf pred-hooks :carried-sync))
           (p-cwidth (getf pred-hooks :carried-width))
           (p-abits (or (getf pred-hooks :addr-bits) 32))
           (args (if local '(inst mem pc) '(pc)))
           (decl (if local `(declare (type u32 inst pc) (type ,*lcode-mem-type* mem)) '(declare (type u64 pc))))
           (base-pc (if (and (not local) p-cwidth) `(ldb (byte ,p-abits 0) pc) 'pc))
           (at (lambda (k) (if local `(logand (+ pc (* ,ib ,k)) +lcode-addr-mask+) `(wrap 64 (+ ,base-pc (* ,ib ,k))))))
           (word (lambda (a) (if local `(,fetch mem ,a) `(,fetch ,a))))
           (dv (rec-devirt-plan devirt local explore))
           (dv-exit (and dv (intern (format nil "~A-DEVIRT-EXIT" (symbol-name translate)) :rec)))
           (compile (and (not explore) (intern (format nil "~A-COMPILE" (symbol-name translate)) :rec)))
           (commit (and (not explore) (intern (format nil "~A-COMMIT" (symbol-name translate)) :rec)))
           (lookup-as (and (not explore) (not local) keyed (intern (format nil "~A-AS" (symbol-name lookup)) :rec)))
           (id-emit (and idiom (not local) (not explore)
                         (intern (format nil "~A-TRY-EMIT" (symbol-name idiom)) :rec)))
           (cold-exact (intern (format nil "~A-COLD-EXACT" (symbol-name prefix)) :rec))
           (flush-tcold (if (and step-address (not (eq step-address 'rec-step-address)))
                            (intern (format nil "~A-FLUSH-TCOLD" (symbol-name translate)) :rec)
                            (intern (format nil "~A-FLUSH-TCOLD" (symbol-name prefix)) :rec))))
      `(,@(when (and step-address (not (eq step-address 'rec-step-address)))
            (list (rec-flush-tcold-defun flush-tcold cold-exact ib step-address)))
        ,@(when dv-exit
            `((defun ,dv-exit (target n cell)
                "the guarded call's direct exit, before the block's plain one (the section's header): the aliases
                 stored, npc compared with TARGET, pc TARGET and N run through placeholder CELL (repatched to its
                 own cell under rec-lock at commit); where npc differs the compare's jump lands after it"
                (declare (type u64 target) (type u32 n cell))
                (rec-flush-dirty)
                (when (= *rec-chain* 1) (rec-fp-restore-chain))
                (let ((other (rec-emit-pc-guard target)) (plain *rec-cell-now*))
                  (declare (type u32 other plain))
                  (setq *rec-npc-set* 0 *rec-cell-now* cell *rec-link-known* 1)
                  (rec-emit-end-exit target n t)
                  (setq *rec-dv-cell-imm* *rec-cell-imm*
                        *rec-npc-set* 1 *rec-cell-now* plain *rec-link-known* 0)
                  (rec-patch-rel32 other))
                nil)))
        (defun ,(if explore translate compile) ,args
          ,(if explore
               "translate the block at PC for the explorer"
               "compile the block at PC into thread-local *rec-code* without holding rec-lock")
          ,decl
          (,begin)
          ;; an ahead-of-time block (aot.lisp) returns at each exit: no link cells in an object
          (setq *rec-chain* ,(if chain '(if (= *rec-aot* 1) 0 1) 0) *rec-cell-per-inst* ,(if (and chain local) 1 0)
                *rec-link-probe* ,(if (and chain probe (not (rec-i386-p))) 1 0)
                *rec-probe-room* 0
                *rec-link-ways* ,(if (and chain (not (rec-i386-p))) '(if (= *rec-aot* 1) 1 2) 1)
                *rec-space-cold-on* ,(if (and local (not (rec-i386-p))) 1 0)
                *rec-chain-guard* ,guard
                *rec-link-ctx-off* ,link-ctx
                *rec-step-pos* ,(if step-pos 1 0)
                *rec-call-hook-on* ,(if call-hook
                                        (if call-hook-if `(if ,call-hook-if 1 0) 1)
                                        0)
                *rec-call-hook* ,(if call-hook
                                     (if call-hook-if
                                         `(if ,call-hook-if (entry-address ,call-hook) 0)
                                         `(entry-address ,call-hook))
                                     0)
                *rec-blk-devirt* 0 *rec-blk-idiom* 0 *rec-blk-need-cell* 0)
          ,@(when p-cwidth
              `((setq ,p-now (ldb (byte ,p-cwidth ,p-abits) pc)
                      ,p-slot ,p-now)))
          (let ((n 0) (first-hook 0) (end nil) ,@(when dv-exit '((dvk 0) (dvt 0) (dvw 0))))
            (declare (type u32 n) (type u8 first-hook) ,@(when dv-exit '((type u8 dvk dvw) (type u64 dvt))))
            ;; pass 1: the block's extent and its register uses
            (dotimes (g *rec-gprs-held*) (setf (aref *rec-uses* g) 0))
            (setq *rec-temps-max* 0)
            (rec-vbegin-block)
            ;; the devirtualisation fold over the same instructions: the decision at the last one, its target
            ,@(when dv-exit `((,(first dv))))
            (loop
              (when (or end (>= n +rec-max-insns+)) (return))
              (let ((insn ,(funcall word (funcall at 'n))))
                (when (and (= n 0) (,hook insn))
                  (setq first-hook 1))
                (if (and (> n 0) (,hook insn))
                    (setq end t)                ; a hook starts its own block
                    (progn
                      (setq *rec-insn-pc* ,(funcall at 'n))
                      ,@(when id-emit '((when (< n 8) (setf (aref *rjid-words* n) insn))))
                      ,(if p-guarded
                           `(progn
                              (,p-guarded *rec-insn-pc* insn nil)
                              ,@(when dv-exit
                                  `((setq dvk (,(second dv) insn *rec-insn-pc*) dvt (if (= dvk 0) 0 ,(third dv)))))
                              (setq end (,ends insn)))
                           `(progn
                              ,(if emit-mem
                                   `(or (,native insn nil) (,emit-mem *rec-insn-pc* n insn 0 nil))
                                   `(,native insn nil))
                              ,@(when dv-exit
                                  `((setq dvk (,(second dv) insn *rec-insn-pc*) dvt (if (= dvk 0) 0 ,(third dv)))))
                              (setq end (,ends insn))))
                      ,@(when p-done `((,p-done insn 0)))
                      (setq n (+ n 1))
                      ;; STOP-P (a guest's, of an address): no block holds the code there
                      ,@(when stop-p `((when (,stop-p ,(funcall at 'n)) (setq end t))))
                      ;; Clean AOT zero-temp split boundary (bit 6 of +aot-mark+) for >64-word straight-line blocks
                      (when (and (= *rec-aot* 1) (rec-aot-split-p ,(funcall at 'n))) (setq end t))))))
            (rec-choose-hot)
            ;; a block whose first pass ended at a branch may end in an exit with the table probe: room for its
            ;; call, and its stub written while *rec-code* is free
            (when (= *rec-link-probe* 1)
              (setq *rec-probe-room* (if end 1 0))
              ,(if local '(rec-lcode-probe-stub-ensure) '(rec-probe-stub-ensure)))
            ,@(when p-cwidth
                `((setq ,p-now (ldb (byte ,p-cwidth ,p-abits) pc)
                        ,p-slot ,p-now)))
            ;; pass 2: the code, ending the block before an instruction
            ;; that might not fit (rec-room-p)
            (when (= *rec-aot* 1)
              (setq *rec-aot-block-n* n *rec-aot-fused* 0)
              (rec-aot-fp-reset-local))
            (let ((entry (rec-emit-prologue)) (mask 0) (i 0) (bnat 0) (bfall 0))
              (declare (type u64 mask) (type u32 i bnat bfall))
              ,@(when id-emit `((when (,id-emit pc n) (setq *rec-blk-idiom* 1))))
              (loop
                (when (or (>= i n) (and (> i 0) (not (rec-room-p)))) (return))
                (let* ((at ,(funcall at 'i)) (insn ,(funcall word 'at)))
                  ,@(when explore '((rec-explore-mark i)))
                  (rec-begin-insn)
                  (setq *rec-insn-pc* at *rec-insn-index* i *rec-insn-word* insn)
                  (when (and (= *rec-aot* 1) (< i 64)) (setf (aref *rec-aot-ipos* i) *rec-pos*))
                  (when (= *rec-aot* 1)
                    (setq *rec-aot-fused* 0)
                    (rec-aot-pre-insn insn))
                  (setq *rec-native-before* (logcount mask))
                  ;; block.lisp's counts are the address guest's (the PPU's
                  ;; summary line); a local table counts its runs (lcode-count-run)
                  ;; an ahead-of-time block writes some instructions itself (rec-aot-own-p), through the fallback
                  (if (and (not (and (= *rec-aot* 1) (rec-aot-own-p insn)))
                           ,(if p-guarded
                                `(,p-guarded at insn t)
                                (if emit-mem
                                    `(or (,native insn t) (,emit-mem at i insn (,step-address insn) t))
                                    `(,native insn t))))
                      (progn
                        ,(if local
                             '(setq mask (logior mask (ash 1 i)))
                             '(setq bnat (+ bnat 1) mask (logior mask (ash 1 i))))
                        ,@(when p-done `((,p-done insn 0))))
                      (progn ,@(when p-sync `((,p-sync)))
                             (rec-emit-fallback at i insn (,step-address insn))
                             ,@(unless local '((setq bfall (+ bfall 1))))
                             ,@(when p-done `((,p-done insn 1)))))
                  (when (= *rec-aot* 1)
                    (rec-aot-post-insn insn)
                    (when (> *rec-aot-fused* 0)
                      (setq i (+ i *rec-aot-fused*) *rec-aot-fused* 0))))
                (setq i (+ i 1)))
              (when (and (= *rec-aot* 1) (= *rec-aot-ended* 0))
                (rec-aot-fp-flush-local))
              ,@(when p-sync `((,p-sync)))
              ,@(when dv-exit '((setq dvw (if (= i n) 1 0))))
              (setq n i)
              ,@(let ((no-link (if (and chain no-chain) `(and (> n 0) (,no-chain *rec-insn-word*)) nil)))
                  (if explore
                      `((rec-explore-mark n)
                        (let ((cell ,(if chain
                                         `(if ,no-link +code-full+ ,(if (rec-i386-p) '(rec-new-cell) '(rec-new-cell-pair)))
                                         0))
                              (npool *rec-npool*))
                          (declare (type u32 cell npool))
                          (setq *rec-cell-now* cell *rec-native-before* (logcount mask))
                          (rec-emit-end-exit ,(funcall at 'n) n nil)
                          (,flush-tcold)
                          (rec-emit-end-tail)
                          (rec-explore-block n entry mask npool)))
                      `((let ((need-cell ,(if chain
                                              (if local
                                                  `(if ,no-link 0 1)
                                                  `(if (or ,no-link (= *rec-aot* 1)) 0 1))
                                              0)))
                          (declare (type u8 need-cell))
                          (setq *rec-blk-need-cell* need-cell
                                *rec-cell-now* ,(if chain '(if (= need-cell 1) 0 +code-full+) 0)
                                *rec-native-before* (logcount mask))
                          ;; the guarded call: the block whole, its last instruction the branch the fold decided,
                          ;; written natively (placeholder cell 0, repatched under rec-lock at commit)
                          ,@(when dv-exit
                              `((when (and (/= dvk 0) (= dvw 1) (> n 0) (logbitp (- n 1) mask) (= *rec-npc-set* 1)
                                           (= *rec-aot-frame* 0) (rec-room-p))
                                  (,dv-exit dvt n (if (and (= *rec-chain* 1) (= need-cell 1)) 0 +code-full+))
                                  (setq *rec-blk-devirt* 1))))
                          (rec-emit-end-exit ,(funcall at 'n) n nil)
                          (,flush-tcold)
                          (rec-emit-end-tail)
                          (setq *rec-blk-n* n *rec-blk-entry* entry *rec-blk-mask* mask
                                *rec-blk-hook* ,(if (and local no-probe-in)
                                                    `(if (and (> n 0) (,no-probe-in *rec-insn-word*)) 1 0)
                                                    'first-hook)
                                *rec-comp-native* bnat *rec-comp-fallback* bfall)
                          nil)))))))
        ,@(unless explore
            `((defun ,commit ,args
                "allocate link cells, repatch *rec-code*, and publish the compiled block under rec-lock -> slot"
                ,decl
                (let ((cell ,(if chain
                                 (if local
                                     `(if (= *rec-blk-need-cell* 1)
                                          ,(if (rec-i386-p) '(rec-new-cells +lcode-instances+) '(rec-new-cells (* 2 +lcode-instances+)))
                                          +code-full+)
                                     `(if (= *rec-blk-need-cell* 1)
                                          ,(if (rec-i386-p)
                                               '(rec-new-cell)
                                               '(if (= *rec-blk-known* 1) (rec-new-cell) (rec-new-cell-pair)))
                                          +code-full+))
                                 0))
                      ,@(when dv-exit '((dv-cell +code-full+))))
                  (declare (type u32 cell ,@(when dv-exit '(dv-cell))))
                  ,@(when (and chain (not local) (not (rec-i386-p)))
                      '((when (and (= *rec-blk-need-cell* 1) (= *rec-blk-known* 1))
                          (setq *rec-cells-once* 1))))
                  ,@(when dv-exit
                      `((when (= *rec-blk-devirt* 1)
                          (when (and (= *rec-chain* 1) (= *rec-blk-need-cell* 1))
                            (setq dv-cell (rec-new-cell)
                                  *rec-cells-once* 1)))
                        (,(fourth dv))))
                  (when (= *rec-blk-need-cell* 1)
                    (rec-cell-repatch cell)
                    ,@(when (or (not local) probe) '((host-code-link-probe-set cell *rec-exit-probes*)))
                    ,@(when dv-exit
                        '((when (and (= *rec-blk-devirt* 1) (= *rec-chain* 1))
                            (rec-cell-repatch-at *rec-dv-cell-imm* dv-cell)))))
                  (let ((slot ,(if local
                                   '(lcode-commit inst mem pc *rec-blk-n* *rec-blk-entry* *rec-blk-mask* cell *rec-blk-hook*)
                                   '(rec-commit-block pc *rec-blk-n* *rec-blk-entry* *rec-blk-mask* cell *rec-blk-hook*))))
                    (declare (type u32 slot))
                    ,@(unless local
                        '((setq *rec-native* (+ *rec-native* *rec-comp-native*)
                                *rec-fallback* (+ *rec-fallback* *rec-comp-fallback*))))
                    ,@(when (and chain probe (not local))
                        `((when (and (/= slot +rec-no-room+) (= *rec-blk-need-cell* 1) (> *rec-blk-exit-n* 0))
                            (rec-prelink-static cell *rec-blk-exit-n* *rec-blk-exit-t0* *rec-blk-exit-t1*
                                                ,(if (rec-i386-p) 1 '(if (= *rec-blk-known* 1) 1 2))
                                                ,(if prelink-attach 1 0)))))
                    ,@(when dv-exit
                        '((when (and (/= slot +rec-no-room+) (= *rec-blk-devirt* 1))
                            (setq *rec-devirt-exits* (+ *rec-devirt-exits* 1)))))
                    ,@(when id-emit
                        '((when (and (/= slot +rec-no-room+) (= *rec-blk-idiom* 1))
                            (setq *rec-idiom-blocks* (+ *rec-idiom-blocks* 1)))))
                    slot)))
              (defun ,translate ,args
                "translate the block at PC -> its slot"
                ,decl
                (,compile ,@args)
                ,(if local
                     `(,commit inst mem pc)
                     `(if (= *rec-aot* 1)
                          (rec-aot-commit pc *rec-blk-n* *rec-blk-entry* *rec-blk-mask*)
                          (,commit pc))))))
        ,@(cond
           (explore nil)
           (local
             `((defun ,lookup (inst mem pc)
                "the slot of INST's block at PC of its memory MEM: compiled lock-free in
                 parallel outside rec-lock, then deduplicated and published under rec-lock"
                (declare (type u32 inst pc) (type ,*lcode-mem-type* mem))
                (let ((slot (lcode-find inst mem pc)))
                  (if (= slot +lcode-none+)
                      (loop
                        (let ((gen0 (host-code-resets)))
                          (declare (type u32 gen0))
                          (,compile inst mem pc)
                          (rec-lock)
                          (let* ((stale (/= (host-code-resets) gen0))
                                 (s (if stale +lcode-none+ (lcode-find inst mem pc)))
                                 (r (cond (stale +rec-no-room+)
                                          ((/= s +lcode-none+) s)
                                          (t (,commit inst mem pc))))
                                 (gen *rec-gen*) (cause *rec-room-cause*))
                            (declare (type u32 s r gen) (type u8 cause))
                            (host-rec-unlock)
                            (cond (stale nil)
                                  ((= r +rec-no-room+) (rec-room gen cause))
                                  (t (return r))))))
                      slot)))))
           ((and (not local) keyed)
             `((defun ,lookup-as (pc key)
                "the slot of the block at virtual PC stored under KEY: compiled lock-free outside rec-lock"
                (declare (type u64 pc key))
                (let ((slot (rec-slot key)) (tag (wrap 64 (+ key 1))))
                  (if (= (host-rec-tag *rec-tag* slot) tag)
                      slot
                      (loop
                        (let ((gen0 (host-code-resets)))
                          (declare (type u32 gen0))
                          (,compile pc)
                          (rec-lock)
                          (let* ((stale (/= (host-code-resets) gen0))
                                 (s (if stale 0 (rec-slot key)))
                                 (r (cond (stale +rec-no-room+)
                                          ((= (host-rec-tag *rec-tag* s) tag) s)
                                          (t (,commit key))))
                                 (gen *rec-gen*) (cause *rec-room-cause*))
                            (declare (type u32 s r gen) (type u8 cause))
                            (host-rec-unlock)
                            (cond (stale nil)
                                  ((= r +rec-no-room+) (rec-room gen cause))
                                  (t (return r)))))))))
               (defun ,lookup (pc)
                (declare (type u64 pc))
                (,lookup-as pc pc))))
           (t
             `((defun ,lookup (pc)
                "the slot of the block at PC: compiled lock-free in parallel outside
                 rec-lock, then deduplicated and published under rec-lock (block.lisp)"
                (declare (type u64 pc))
                (let ((slot (rec-slot pc)) (key (wrap 64 (+ pc 1))))
                  (if (= (host-rec-tag *rec-tag* slot) key)
                      slot
                      (loop
                        (let ((gen0 (host-code-resets)) (place (rec-making pc)))
                          (declare (type u32 gen0) (type u64 place))
                          (,compile pc)
                          (rec-lock)
                          ;; dropped since, or its code written over meanwhile (rec-made): once more
                          (let* ((old (= (rec-made pc place) 1))
                                 (stale (or old (/= (host-code-resets) gen0)))
                                 (s (if stale 0 (rec-slot pc)))
                                 (r (cond (stale +rec-no-room+)
                                          ((= (host-rec-tag *rec-tag* s) key) s)
                                          (t (,commit pc))))
                                 (gen *rec-gen*) (cause *rec-room-cause*))
                            (declare (type u32 s r gen) (type u8 cause))
                            (host-rec-unlock)
                            (cond (stale nil)
                                  ((= r +rec-no-room+) (rec-room gen cause))
                                  (t (return r))))))))))))))))

(defmacro define-rec-guest (guest &key isa prefix decode fetch plans ends-block-p hook-p step step-default
                                       (table :address) chain chain-guard no-chain-p call-hook call-hook-if stop-p asm
                                       probe keyed step-pos link-ctx emit-mem no-probe-in-p prelink-attach)
  "GUEST's interface for the recompiler (the file's header). In a build with the explore switch, the guest of
   block.lisp's table gets the explorer's translator and tables too (explore.lisp): ASM, a form evaluated at
   build time, gives its assembler's entries (nil: it has none in the kit). PROBE, with CHAIN on the address
   or local table: an exit after a native branch whose cells name other blocks looks its pc up in the table
   from its own code and goes on (hosts.lisp, the table probe; lcode.lisp, the fast-table probe), as the run
   loop would. NO-PROBE-IN-P (:local only): runtime predicate on a block's last instruction word; blocks where
   it holds are marked noprobe so links and probes never enter them"
  (unless (member table '(:address :local))
    (error "define-rec-guest: ~S's :table is ~S, not :address or :local" guest table))
  (when (and probe (not chain))
    (error "define-rec-guest: ~S probes the table (:probe) but its blocks do not link (:chain)" guest))
  (when (eq table :address)
    (when (and *rec-address-guest* (not (eq *rec-address-guest* guest)))
      (error "define-rec-guest: ~S and ~S would share block.lisp's table, which keys blocks by address only"
             *rec-address-guest* guest))
    (setq *rec-address-guest* guest))
  (let* ((c (guest-context guest))
         (state (getf c :state))
         (n (lambda (s) (rec-guest-name prefix s)))
         (begin (funcall n "BEGIN"))
         (native (funcall n "NATIVE"))
         (ends (funcall n "ENDS-BLOCK-P"))
         (hook (funcall n "HOOK-P"))
         (no-chain (and no-chain-p (funcall n "NO-CHAIN-P")))
         (step-address (funcall n "STEP-ADDRESS"))
         (translate (funcall n "TRANSLATE"))
         (lookup (funcall n "LOOKUP"))
         (cprefix (string-downcase (substitute #\_ #\- (symbol-name prefix))))
         (insns (isa-insn-list isa))
         (ib (or (and (integerp (getf c :insn-bytes)) (getf c :insn-bytes))
                 (isel::guest-insn-bytes isa)))
         (pred (core:find-predicate isa))
         (carried (and pred (getf pred :carried)))
         (pred-hooks (when pred
                       (list :guarded-native (funcall n "GUARDED-NATIVE")
                             :pred-now (and carried (funcall n "PRED-NOW"))
                             :pred-slot (and carried (funcall n "PRED-SLOT"))
                             :carried-done (and carried (funcall n "CARRIED-DONE"))
                             :carried-sync (and carried (funcall n "CARRIED-SYNC"))
                             :carried-width (and carried (getf carried :width))
                             :addr-bits (or (getf (find-control state) :addr-width) 32)))))
    (setq *rec-guest-hooked* (acons guest (and (some (lambda (i) (funcall hook-p i)) insns) t) *rec-guest-hooked*))
    (unless (integerp ib)
      (error "define-rec-guest: ~S's instructions have no fixed size (DEFCONTROL :insn-bytes ~S)" guest (getf c :insn-bytes)))
    (let ((wt (rec-word-type guest ib)))
    (flet ((step-name (i) (rec-guest-name prefix (format nil "STEP/~A" (symbol-name (insn-name i))))))
      `(progn
         (define-rec-emitters ,guest :isa ,isa :prefix ,prefix :decode ,decode :plans ,plans)
         (defun ,ends (insn)
           (declare (type ,wt insn))
           ,(let ((always nil) (guarded nil))
              (dolist (i insns)
                (let ((r (funcall ends-block-p i)))
                  (cond ((eq r t) (push (insn-index i) always))
                        (r (push `(,(insn-index i) ,(rec-ends-guard-form i r)) guarded)))))
              `(case (,decode insn)
                 ,@(when always `((,(nreverse always) t)))
                 ,@(nreverse guarded)
                 (t nil))))
         (defun ,hook (insn)
           (declare (type ,wt insn))
           (case (,decode insn)
             (,(loop for i in insns when (funcall hook-p i) collect (insn-index i)) t)
             (t nil)))
         ,@(when no-chain
             (let ((always nil) (guarded nil))
               (dolist (i insns)
                 (let ((r (funcall no-chain-p i)))
                   (cond ((eq r t) (push (insn-index i) always))
                         (r (push `(,(insn-index i) ,r) guarded)))))
               `((defun ,no-chain (insn)
                   (declare (type ,wt insn))
                   (case (,decode insn)
                     ,@(when always `((,(nreverse always) t)))
                     ,@(nreverse guarded)
                     (t nil))))))
         ,@(loop for i in insns
                 collect (if step-pos
                             `(define-entry ,(step-name i) ,(format nil "~A_step_~D" cprefix (insn-index i)) (cpu insn pos)
                                (declare (type ,state cpu) (type ,wt insn) (type u32 pos) (ignorable pos))
                                (,step ,(insn-fn i)))
                             `(define-entry ,(step-name i) ,(format nil "~A_step_~D" cprefix (insn-index i)) (cpu insn)
                                (declare (type ,state cpu) (type ,wt insn))
                                (,step ,(insn-fn i)))))
         (defun ,step-address (insn)
           "the interpreter entry for INSN: (cpu insn) -> true to leave the block"
           (declare (type ,wt insn))
           (case (,decode insn)
             ,@(loop for i in insns collect `(,(insn-index i) (entry-address ,(step-name i))))
             (t (entry-address ,step-default))))
         ,@(rec-guest-translator table chain prefix begin translate lookup fetch hook native ends step-address ib
                                 ;; a byte of the state that must be 0 for an exit to follow its link
                                 (if chain-guard `(slot-offset ,state ,chain-guard) -1)
                                 call-hook call-hook-if stop-p nil no-chain
                                 ;; its devirtualisation fold, when one was declared for it (the guarded call),
                                 ;; and its pc's width, which the exits' prices read
                                 (let ((d (cdr (assoc guest *rec-guest-devirt*))))
                                   (and d (append d (list (getf c :pc-bytes)))))
                                 pred-hooks
                                 (and (boundp '*rec-guest-idiom*) (cdr (assoc guest *rec-guest-idiom*)))
                                 probe keyed step-pos
                                 (if link-ctx `(slot-offset ,state ,link-ctx) -1)
                                 emit-mem no-probe-in-p prelink-attach)
         ;; --explore (explore.lisp): the same translator on the explorer's words, in a build with the switch
         ;; that loads explore.lisp (a test of the recompiler alone does not)
         ,@(when (and (eq table :address) (member :explore (core::build-features)) (boundp '*rec-explore-guest*))
             `(,@(rec-guest-translator table chain prefix begin 'rec-explore-translate nil fetch hook native ends step-address
                                       ib (if chain-guard `(slot-offset ,state ,chain-guard) -1)
                                       call-hook call-hook-if stop-p t no-chain nil pred-hooks)
               (define-rec-explore ,guest :isa ,isa :decode ,decode :asm ,asm))))))))

;;; ---- the run loops of a guest of block.lisp's table ------------------------------------------------
;;; A guest whose blocks are keyed by their address and link (DEFINE-REC-GUEST :chain t, the prefix rec)
;;; is run by one strategy, the same for each such guest: run the block at pc and the blocks its exits
;;; link to while they fit in the budget and cannot pass the stop, else step the interpreter up to the
;;; block's end; fill the cell of the exit a run returned from with the block the next run starts with.
;;; Its reference (what a block's code does, by the interpreter, for a Lisp that runs no machine code)
;;; is the same strategy. Everything it reads of the guest is a declared fact:
;;;
;;;   the state type, the instruction size     DEFCONTROL (guest-context's :state, :insn-bytes)
;;;   pc                                       DEFCONTROL :pc
;;;   the pending exception                    DEFEXCEPTIONS :place
;;;   whether a block may start with a hook    DEFINE-REC-GUEST's :hook-p over the ISA's instructions
;;;                                            (a run loop dispatches a hook itself: no cell names one)
;;;
;;; and from the glue: STEP, the interpreter's step of one instruction; RUN-CHAIN, the host interface
;;; that runs a chain for this state type (hosts.lisp: host-code-run-chain, or host-code-run-chain-wide
;;; for a guest whose memory is the wide space); NO-BLOCK-AT, the addresses where the platform's run
;;; contract never enters a block (Horizon's: 0, a thread's return), so a run that stops there may go
;;; on through links. It defines *rec-enabled*, rec-link-pending, rec-chain-room, rec-run-one, rec-run,
;;; rec-reference-run, rec-reference-block and rec-reference-chain (docs/rec.md, "Solver strategies").

;;; ---- block ends from the semantics ---------------------------------------------------------------------
;;; A block ends at an instruction that may change the flow of control: one whose semantics name the next pc's
;;; place (DEFCONTROL :npc: a branch writes it), or that always raises (a RAISE at its body's top level: SVC, BRK).
;;; Ending there only avoids translating code past it: an instruction that branches or raises leaves its block at
;;; run time anyway. A guest's :ends-block-p takes these and adds only what its glue knows besides.

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun rec-names-control-p (insn state key)
    "does INSN's semantics name STATE's control place KEY (DEFCONTROL :npc, :nnpc ...)?"
    (let ((name (symbol-name (car (getf (find-control state) key)))))
      (labels ((names-p (x)
                 (cond ((symbolp x) (and x (string= (symbol-name x) name)))
                       ((atom x) nil)
                       ((eq (car x) 'quote) nil)
                       (t (or (names-p (car x)) (names-p (cdr x)))))))
        (names-p (isel::insn-canon insn)))))

  (defun rec-names-npc-p (insn state)
    "does INSN's semantics name STATE's next-pc place (DEFCONTROL :npc)?"
    (rec-names-control-p insn state :npc))

  (defun rec-branches-p (insn state)
    "does INSN branch: does its semantics name the place BRANCH-TO writes (core's flow.lisp: DEFCONTROL :npc,
     or :nnpc in an ISA with a delay slot)?"
    (rec-names-control-p insn state (if (eql (getf (find-control state) :delay 0) 0) :npc :nnpc)))

  (defun rec-always-raises-p (insn)
    "does INSN raise whatever its fields: a RAISE among its body's top-level forms?"
    (some (lambda (f) (and (consp f) (symbolp (car f)) (string= (symbol-name (car f)) "RAISE")))
          (insn-body insn))))

(defmacro define-rec-run-loops (guest &key step (run-chain 'host-code-run-chain) no-block-at key-fn ib-override step-pos)
  "GUEST's run loops and their reference (above)"
  (let* ((c (guest-context guest))
         (state (getf c :state))
         (ib (or ib-override (getf c :insn-bytes)))
         (pc (rec-guest-place (getf (find-control state) :pc) "pc (DEFCONTROL :pc)" guest))
         (exc (rec-guest-place (core::exct-place (find-exceptions state)) "exception (DEFEXCEPTIONS :place)" guest))
         (hooked (assoc guest *rec-guest-hooked*))
         (key-expr (if key-fn `(,key-fn cpu) 'pc))
         (post-key-expr (if key-fn `(,key-fn cpu) pc))
         (none #xFFFFFFFFFFFFFFFF))
    (unless hooked
      (error "define-rec-run-loops: ~S has no DEFINE-REC-GUEST before it" guest))
    (unless (and (integerp ib) step)
      (error "define-rec-run-loops: ~S needs a fixed instruction size (DEFCONTROL :insn-bytes ~S) and :step" guest ib))
    `(progn
       (declaim (type u8 *rec-enabled*))
       (defparameter *rec-enabled* 1 "0: the guest's runs interpret (--interp), as without src/rec")

       (defun rec-link-pending (pc slot)
         "the run at PC (its block in SLOT) follows the exit the last run returned from: that exit's cell
          names this block, unless a drop came in between, or the block starts with a hook, which a run
          loop dispatches itself. The exit is this host thread's (host-rec-pending-cell)"
         (declare (type u64 pc) (type u32 slot))
         (let ((cell (host-rec-pending-cell)))
           (when (and (/= cell +code-full+) (= pc (host-rec-pending-pc)) (= (host-rec-pending-gen) *rec-gen*)
                      (> (aref *rec-len* slot) 0)
                      ,@(when (cdr hooked) '((= (aref *rec-hook* slot) 0))))
             (host-code-link cell (aref *rec-entry* slot) pc (aref *rec-len* slot))))
         (host-rec-pending-set +code-full+ 0 0)
         nil)

       (defun rec-chain-room (stop max len)
         "the instructions a run that starts with a block of LEN may take through links: MAX when no linked
          block can hold STOP, else LEN (the first block alone). None can when STOP is none (all ones) or an
          address where no block is entered (NO-BLOCK-AT): the run loop never enters a block at STOP, so no
          cell names one there"
         (declare (type u64 stop) (type u32 max len))
         (if (or (= stop ,none) ,@(loop for a in no-block-at collect `(= stop ,a))) max len))

       (defun rec-run-one (cpu stop max)
         "run the block at pc, and the blocks its exits link to while they fit in MAX and cannot pass STOP;
          when the block would pass STOP or MAX (> 0), interpret its instructions up to them instead -> the
          instructions run"
         (declare (type ,state cpu) (type u64 stop) (type u32 max))
         (let* ((pc ,pc) (key ,key-expr) (slot (rec-lookup key)) (len (aref *rec-len* slot)))
           (rec-link-pending key slot)
           (if (and (<= len max) (not (and (> stop pc) (< stop (+ pc (* ,ib len))))))
               (let ((n (,run-chain (aref *rec-entry* slot) cpu (rec-chain-room stop max len))))
                 (host-rec-count-add +rec-count-entered+ 1)
                 (when (> n len) (host-rec-count-add +rec-count-linked+ 1))
                 (host-rec-count-add +rec-count-ran+ n)
                 (host-rec-count-add +rec-count-ran-native+ (host-code-chain-native))
                 (host-rec-count-add +rec-count-probed+ (host-code-chain-probed))
                 (host-rec-pending-set (host-code-last-cell) ,post-key-expr *rec-gen*)
                 n)
               ;; the block at each next address reaches at least as far as this one, so it would not
               ;; fit either: stepping here rather than through the run loop translates none of them
               (let ((n 0))
                 (declare (type u32 n))
                 (loop
                   (,step cpu)
                   (setq n (+ n 1))
                   (when (or (>= n max) (>= n len) (= ,pc stop) (/= ,exc 0)
                             (/= ,pc (wrap 64 (+ pc (* ,ib n)))))
                     (return n)))))))

       (defun rec-run-until-hook (cpu stop max)
         "run recompiled blocks up to MAX instructions, stopping before a block that starts with a hook
          (*rec-hook*), at STOP, on an exception, or when stale code awaits a drop (*rec-stale*) -> how many ran"
         (declare (type ,state cpu) (type u64 stop) (type u32 max))
         (let ((total 0))
           (declare (type u32 total))
           (loop
             (when (or (>= total max) (= ,pc stop) (/= ,exc 0) (/= *rec-stale* 0)) (return total))
             (let* ((pc ,pc) (key ,key-expr) (slot (rec-lookup key)) (len (aref *rec-len* slot)) (rem (- max total)))
               (declare (type u32 slot len rem))
               (rec-link-pending key slot)
               ,@(when (cdr hooked)
                   '((when (/= (aref *rec-hook* slot) 0) (return total))))
               (let ((n (if (and (<= len rem) (not (and (> stop pc) (< stop (+ pc (* ,ib len))))))
                            (let ((k (,run-chain (aref *rec-entry* slot) cpu (rec-chain-room stop rem len))))
                              (host-rec-count-add +rec-count-entered+ 1)
                              (when (> k len) (host-rec-count-add +rec-count-linked+ 1))
                              (host-rec-count-add +rec-count-ran+ k)
                              (host-rec-count-add +rec-count-ran-native+ (host-code-chain-native))
                              (host-rec-count-add +rec-count-probed+ (host-code-chain-probed))
                              (host-rec-pending-set (host-code-last-cell) ,post-key-expr *rec-gen*)
                              k)
                            (let ((k 0))
                              (declare (type u32 k))
                              (loop
                                (,step cpu)
                                (setq k (+ k 1))
                                (when (or (>= k rem) (>= k len) (= ,pc stop) (/= ,exc 0)
                                          (/= ,pc (wrap 64 (+ pc (* ,ib k)))))
                                  (return k)))))))
                 (declare (type u32 n))
                 (setq total (+ total n)))))))

       (defun rec-run (cpu stop max)
         "the interpreter's run contract (until pc = STOP, an exception is pending or MAX instructions ran
          -> the number run), with recompiled blocks; with *rec-enabled* 0, interpreted"
         (declare (type ,state cpu) (type u64 stop) (type u32 max))
         (let ((n 0))
           (declare (type u32 n))
           (loop
             (when (or (= ,pc stop) (/= ,exc 0) (>= n max)) (return n))
             (when (/= *rec-stale* 0) (rec-drop-stale))
             (if (= *rec-enabled* 0)
                 (progn (,step cpu) (setq n (+ n 1)))
                 (setq n (+ n (rec-run-one cpu stop (- max n))))))))

       ;; the reference of host-code-run (hosts.lisp): what the block's code does, by the interpreter
       (defun rec-reference-run (entry cpu)
         (let* ((pc ,pc) (slot (rec-slot ,key-expr)) (len (aref *rec-len* slot)) (n 0))
           (declare (ignorable pc))
           (unless (= (aref *rec-entry* slot) entry)
             (error "no block at ~X has entry ~D" ,pc entry))
           (loop
             (when (>= n len) (return n))
             (let ((leave ,(if step-pos '(rec-step cpu 0 n) '(rec-step cpu 0))))
               (setq n (+ n 1))
               (when leave (return n))))))

       ;; the reference of the chain: the blocks run as above, one after the other through the cells, as
       ;; the exits' code takes them. An exit is the normal end when every instruction the interpreter stood
       ;; in for went on to the next one (a native branch ends the block normally)
       (declaim (type u8 *ref-normal*))
       (defparameter *ref-normal* 0)

       (defun rec-reference-block (slot cpu)
         "the block in SLOT run by the interpreter -> its instructions; *ref-normal* 1 when it ended normally"
         (let ((len (aref *rec-len* slot)) (mask (aref *rec-mask* slot)) (n 0))
           (setq *ref-normal* 1)
           (loop
             (when (>= n len) (return n))
             (let ((leave ,(if step-pos '(rec-step cpu 0 (+ *ref-chain-total* n)) '(rec-step cpu 0))))
               (setq n (+ n 1))
               (when (or (/= *rec-stale* 0) (and leave (not (logbitp (- n 1) mask))))
                 (setq *ref-normal* 0)
                 (return n))))))

       (defun rec-reference-chain (entry cpu left)
         (setq *ref-chain-total* 0 *ref-chain-left* left *ref-chain-last* +code-full+ *ref-chain-native* 0
               *ref-chain-probed* 0)
         (let* ((pc ,pc) (slot (rec-slot ,key-expr)))
           (declare (ignorable pc))
           (unless (= (aref *rec-entry* slot) entry)
             (error "no block at ~X has entry ~D" ,pc entry))
           (loop
             (let* ((mask (aref *rec-mask* slot)) (n (rec-reference-block slot cpu))
                    (native (logcount (if (>= n 64) mask (logand mask (- (ash 1 n) 1))))))
               (when (= *ref-normal* 0)
                 ;; an early exit: the instruction that left was interpreted
                 (setq *ref-chain-native* (+ *ref-chain-native* native))
                 (return (+ *ref-chain-total* n)))
               (setq *ref-chain-total* (+ *ref-chain-total* n) *ref-chain-left* (- *ref-chain-left* n)
                     *ref-chain-native* (+ *ref-chain-native* native))
               (let* ((cell (aref *rec-cell* slot)) (e (aref *ref-link-entry* cell))
                      (pc ,pc) (key ,key-expr))
                 (declare (ignorable pc))
                 (cond
                   ((= e 0) (setq *ref-chain-last* cell) (return *ref-chain-total*))
                   ((= (aref *ref-link-pc* cell) key)
                    (if (<= (aref *ref-link-len* cell) *ref-chain-left*)
                        (setq slot (rec-slot key))
                        (progn (setq *ref-chain-last* cell) (return *ref-chain-total*))))
                   ,@(unless (rec-i386-p)
                       `((t (let* ((c1 (+ cell 1)) (e1 (aref *ref-link-entry* c1)))
                              (cond ((and (/= e1 0) (= (aref *ref-link-pc* c1) key) (<= (aref *ref-link-len* c1) *ref-chain-left*))
                                     (setq slot (rec-slot key)))
                                    ;; both ways name other blocks: the table probe, where the exit has one
                                    ((and (/= e1 0) (/= (aref *ref-link-pc* c1) key)
                                          (/= (rec-reference-probe cell key) +code-full+))
                                     (setq slot (rec-slot key)))
                                    (t (setq *ref-chain-last* c1) (return *ref-chain-total*)))))))
                   ,@(when (rec-i386-p)
                       `((t (setq *ref-chain-last* cell) (return *ref-chain-total*)))))))))))))

;;; ---- an instruction's interpreter entry -------------------------------------------------------------------
;;; (rec-step-body-of STATE FN [:before FORM] [:leave FORM]): one instruction (its function FN) as the ISA's step
;;; runs it, the decoding done, in an entry of (cpu insn) (DEFINE-REC-GUEST's :step): true when the block must be
;;; left, as the step's own pc and exception say: an exception (DEFEXCEPTIONS :place), or pc (DEFCONTROL :pc) not
;;; the next instruction's (:insn-bytes on). BEFORE runs first and LEAVE is or'ed in: a machine's hooks (the
;;; GameCube's clock), its glue's. (define-rec-step-entry STATE STEP): REC-STEP, C name rec_step, the same test
;;; around STEP, the interpreter's step that decodes (an entry for a word no instruction decodes).

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun rec-step-facts (state &optional insn-bytes)
    "(values pc-place exception-place insn-bytes) of STATE, its places read from CPU"
    (values (rec-guest-place (getf (find-control state) :pc) "pc (DEFCONTROL :pc)" state)
            (rec-guest-place (core::exct-place (find-exceptions state)) "exception (DEFEXCEPTIONS :place)" state)
            (or insn-bytes (getf (find-control state) :insn-bytes)))))

(defmacro rec-step-body-of (state fn &key before leave insn-bytes)
  (multiple-value-bind (pc exc ib) (rec-step-facts state insn-bytes)
    `(with-isa (,state)
       (let ((pc ,pc))
         ,@(when before (list before))
         (step-begin ,ib)
         (,fn cpu insn)
         (when (= ,exc 0)
           (step-end))
         (or (/= ,exc 0) (/= ,pc (wrap 64 (+ pc ,ib))) ,@(when leave (list leave)))))))

(defmacro define-rec-step-entry (state step &key insn-bytes step-pos)
  (multiple-value-bind (pc exc ib) (rec-step-facts state insn-bytes)
    (if step-pos
        `(define-entry rec-step "rec_step" (cpu insn pos)
           (declare (type ,state cpu) (type ,(rec-word-type state ib) insn) (type u32 pos) (ignore insn pos))
           (let ((pc ,pc))
             (,step cpu)
             (or (/= ,exc 0) (/= ,pc (wrap 64 (+ pc ,ib))))))
        `(define-entry rec-step "rec_step" (cpu insn)
           (declare (type ,state cpu) (type ,(rec-word-type state ib) insn) (ignore insn))
           (let ((pc ,pc))
             (,step cpu)
             (or (/= ,exc 0) (/= ,pc (wrap 64 (+ pc ,ib)))))))))

;;; ---- an entry for each instruction of an ISA ----------------------------------------------------------------
;;; (define-rec-insn-entries ISA :prefix P :cname C :lambda-list L :declare D :body B ...): for each instruction
;;; of ISA an entry P/NAME, C name C_<index>, of the lambda list L (declarations D), its body (B fn) with B a
;;; macro of the instruction's function: a block calls it with the word decoded when the block was made, so the
;;; run has no fetch and no decoding switch. With :illegal FN, the entry P-ILLEGAL (C_x), (B FN), stands for an
;;; index no instruction has. With :skip-empty t an instruction with no semantics (an empty body: NOP) has no
;;; entry, as a block has nothing to call for it. :address A defines (A index): the entry's address (0: none);
;;; :call K defines (K index . L): the entry run, for a Lisp that runs no machine code.

(defmacro define-rec-insn-entries (isa &key prefix cname lambda-list declare body illegal skip-empty address call)
  (let* ((insns (remove-if (lambda (i) (and skip-empty (null (insn-body i)))) (isa-insn-list isa)))
         (name (lambda (i) (intern (format nil "~A/~A" (symbol-name prefix) (symbol-name (insn-name i)))
                                   (symbol-package prefix))))
         (bad (and illegal (intern (format nil "~A-ILLEGAL" (symbol-name prefix)) (symbol-package prefix)))))
    `(progn
       ,@(loop for i in insns
               collect `(define-entry ,(funcall name i) ,(format nil "~A_~D" cname (insn-index i)) ,lambda-list
                          (declare ,@declare)
                          (,body ,(insn-fn i))))
       ,@(when bad
           `((define-entry ,bad ,(format nil "~A_x" cname) ,lambda-list
               (declare ,@declare)
               (,body ,illegal))))
       ,@(when address
           `((defun ,address (i)
               ,(format nil "the entry of ~(~A~)'s instruction of index I (~A: 0)" isa
                        (if bad "none: the illegal one's" "none"))
               (declare (type (signed-byte 32) i))
               (case i
                 ,@(loop for x in insns collect `(,(insn-index x) (entry-address ,(funcall name x))))
                 (t ,(if bad `(entry-address ,bad) 0))))))
       ,@(when call
           `((defun ,call (i ,@lambda-list)
               ,(format nil "the entry of ~(~A~)'s instruction of index I run" isa)
               (declare (type (signed-byte 32) i) ,@declare)
               (case i
                 ,@(loop for x in insns collect `(,(insn-index x) (,(funcall name x) ,@lambda-list)))
                 (t ,(if bad `(,bad ,@lambda-list) nil)))))))))

;;; ---- host-neutral guest glue from declarations -------------------------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun rec-control-slot (isa key)
    "the state's slot of ISA's DEFCONTROL place KEY (:nnpc) when it is a plain field of the state
     (core's STATE-INT-FIELDS), else nil"
    (let* ((place (getf (find-control isa nil) key))
           (f (and (consp place) (find (car place) (state-int-fields isa) :key #'first))))
      (and f (second f))))

  (defun rec-plans-control-in-state (isa plans)
    "PLANS ((name variant ...) ...) of ISA for a glue that keeps the control in the state and runs an
     instruction after its step's begin (nnpc the step's default already: vu.lisp's fast way). Each control
     goal (isel's frontflow.lisp) is the write of nnpc it folds: a register jump's (:jump-reg 1) value is
     nnpc's; a branch's (:branch T 1 nil) condition C is (:goal NNPC W T), nnpc (W bits) <- T where C is 1
     (gen.lisp). A goal the state's writes do not give leaves its variant out: a branch-likely's (its slot
     skipped, NULLIFY) and one of an ISA whose control has a taken flag or no nnpc field (mips.lisp's glue
     takes those); an instruction with no variant left is left out"
    (let* ((ctrl (find-control isa nil))
           (nnpc (and ctrl (eql (getf ctrl :delay) 1) (null (getf ctrl :taken)) (rec-control-slot isa :nnpc)))
           (width (and ctrl (getf ctrl :addr-width))))
      (flet ((goal (w)
               (let ((target (car w)))
                 (cond ((not (isel:guest-branch-target-p target)) w)
                       ((null nnpc) nil)
                       ((equal target '(:jump-reg 1)) (cons (list :slot nnpc width) (cdr w)))
                       ((and (eq (car target) :branch) (eql (third target) 1) (null (fourth target)))
                        (cons (list :goal nnpc width (second target)) (cdr w)))
                       (t nil)))))
        (loop for (name . variants) in plans
              for keep = (loop for v in variants
                               for ws = (mapcar #'goal (third v))
                               unless (member nil ws)
                                 collect (list* (first v) (second v) ws (cdddr v)))
              when keep collect (cons name keep)))))

  (defun rec-host-tilings (isa &optional state)
    "the tiling plans of ISA (or STATE) for the active recompiler host (*REC-HOST-LAYERS*)"
    (let* ((ih (host-layer (rec-host-key) :isel-host))
           (pkg (find-package :isel))
           (prefixes (remove-duplicates
                      (remove nil (list (symbol-name isa) (and state (symbol-name state))))
                      :test #'string=))
           (fn (loop for p in prefixes
                     thereis (or (let ((s (find-symbol (format nil "~A-~A-VEC-TILINGS" p (symbol-name ih)) pkg)))
                                   (and s (fboundp s) s))
                                 (let ((s (find-symbol (format nil "~A-~A-TILINGS" p (symbol-name ih)) pkg)))
                                   (and s (fboundp s) s)))))
           ;; else an auto pair (DEFINE-AUTO-PAIR, autopair.lisp), or the guest's own layer for any host
           ;; (guest-<isa>.lisp: guest-cbc.lisp's CBC-HOST-TILINGS), given the host
           (auto (and (not fn) (isel:auto-pair-plans-for isa ih)))
           (any (and (not fn) (not auto)
                     (loop for p in prefixes
                           thereis (let ((s (find-symbol (format nil "~A-HOST-TILINGS" p) pkg)))
                                     (and s (fboundp s) s))))))
      (when auto
        (return-from rec-host-tilings auto))
      (when any
        (return-from rec-host-tilings (funcall any ih)))
      (unless fn
        (error "no isel tilings function found for ~S (host ~S): no ~A-~A-TILINGS, and no ~A-HOST-TILINGS of a guest layer"
               isa ih (first prefixes) (symbol-name ih) (first prefixes)))
      (funcall fn)))

  (defun rec-calls-end-block-p (insn)
    "does INSN's semantics call any DEFCALL declared with :end-block t?"
    (let ((found nil))
      (labels ((walk (x)
                 (when (and (not found) (consp x))
                   (when (symbolp (car x))
                     (let ((c (core::find-call (car x) nil)))
                       (when (and c (core::call-end-block-p c))
                         (setq found t))))
                   (unless found (walk (car x)) (walk (cdr x))))))
        (walk (insn-body insn))
        found)))

  (defun rec-ends-and (a b)
    (cond ((or (null a) (null b)) nil)
          ((eq a t) b)
          ((eq b t) a)
          ((equal a b) a)
          (t `(and ,a ,b))))

  (defun rec-ends-or (a b)
    (cond ((eq a t) t)
          ((eq b t) t)
          ((null a) b)
          ((null b) a)
          ((equal a b) a)
          (t `(or ,a ,b))))

  (defun rec-ends-guard-form (insn guard)
    "compile-time form over INSN's decoded fields evaluating static guard GUARD"
    (let ((used (remove-if-not (lambda (f) (isel::mentions-p guard (list (first f))))
                               (insn-fields insn))))
      (if used
          `(let ,(mapcar (lambda (f) `(,(first f) (ldb (byte ,(third f) ,(second f)) insn))) used)
             ,guard)
          guard)))

  (defun rec-control-write-cond (forms npc-place isa insn)
    "static field condition under which FORMS of ISA instruction INSN write NPC-PLACE,
     t when unconditional or runtime-conditional, nil when unreachable"
    (let ((isel::*field-widths* (isel::guest-field-widths isa insn)))
      (labels ((subst-env (x env)
                 (cond ((symbolp x)
                        (let ((a (assoc x env))) (if a (cdr a) x)))
                       ((atom x) x)
                       ((eq (car x) 'quote) x)
                       ((and (member (car x) '(let let*)) (listp (second x))) x)
                       (t (cons (subst-env (car x) env)
                                (mapcar (lambda (y) (subst-env y env)) (cdr x))))))
               (static-cond-p (x)
                 (and (not (isel::mentions-p x '(:dynamic))) (isel::static-p x)))
               (decided (x)
                 (labels ((fold-bits (e)
                            (cond ((atom e) e)
                                  ((and (eq (car e) 'bit-at) (= (length e) 3) (integerp (third e)) (>= (third e) 0))
                                   (let ((arg (fold-bits (second e))) (pos (third e)))
                                     (multiple-value-bind (lo hi) (isel::const-range arg)
                                       (if (and lo (>= lo 0) (< hi (ash 1 pos))) 0 `(bit-at ,arg ,pos)))))
                                  ((eq (car e) 'quote) e)
                                  (t (cons (car e) (mapcar #'fold-bits (cdr e)))))))
                   (let ((s (isel::simp (fold-bits x))))
                     (cond ((integerp s) (if (/= s 0) :true :false))
                           ((eq s t) :true)
                           ((null s) :false)
                           (t (isel::static-decided s))))))
               (walk (x env)
                 (cond ((atom x) nil)
                       ((eq (car x) 'quote) nil)
                       ((eq (car x) 'progn) (walk-list (cdr x) env))
                       ((eq (car x) 'block) (walk-list (cddr x) env))
                       ((member (car x) '(let let*))
                        (let ((next env) (pre nil))
                          (dolist (b (second x))
                            (when (consp b)
                              (let* ((e (if (eq (car x) 'let*) next env))
                                     (init (second b))
                                     (sub (subst-env init e)))
                                (setq pre (rec-ends-or pre (walk init e)))
                                (push (cons (first b) (if (static-cond-p sub) sub :dynamic)) next))))
                          (rec-ends-or pre (walk-list (cddr x) next))))
                       ((eq (car x) 'setq)
                        (let ((res nil))
                          (loop for (var val) on (cdr x) by #'cddr
                                do (setq res (rec-ends-or res (walk val env)))
                                   (let ((a (assoc var env)))
                                     (when a (setf (cdr a) :dynamic))))
                          res))
                       ((eq (car x) 'setf)
                        (let ((res nil))
                          (loop for (p v) on (cdr x) by #'cddr
                                do (setq res (rec-ends-or res (walk v env)))
                                   (when (and (equal p npc-place) (not (equal v npc-place)))
                                     (setq res t)))
                          res))
                       ((eq (car x) 'when)
                        (walk `(if ,(second x) (progn ,@(cddr x))) env))
                       ((eq (car x) 'unless)
                        (walk `(if ,(second x) nil (progn ,@(cddr x))) env))
                       ((eq (car x) 'cond)
                        (labels ((desugar (cs)
                                   (cond ((null cs) nil)
                                         ((eq (caar cs) t) `(progn ,@(cdar cs)))
                                         (t `(if ,(caar cs) (progn ,@(cdar cs)) ,(desugar (cdr cs)))))))
                          (walk (desugar (cdr x)) env)))
                       ((eq (car x) 'if)
                        (let ((tsub (subst-env (second x) env)))
                          (if (static-cond-p tsub)
                              (let ((d (decided tsub)))
                                (cond ((eq d :true) (walk (third x) env))
                                      ((eq d :false) (and (cdddr x) (walk (fourth x) env)))
                                      (t
                                       (let ((ct (walk (third x) env))
                                             (ce (and (cdddr x) (walk (fourth x) env)))
                                             (st (isel::simp tsub)))
                                         (cond ((and (null ct) (null ce)) nil)
                                               ((and (eq ct t) (eq ce t)) t)
                                               ((equal ct ce) ct)
                                               (t (rec-ends-or (rec-ends-and st ct)
                                                               (rec-ends-and `(not ,st) ce))))))))
                              (rec-ends-or (walk (third x) env)
                                           (and (cdddr x) (walk (fourth x) env))))))
                       (t (walk-list (cdr x) env))))
               (walk-list (xs env)
                 (let ((res nil))
                   (dolist (x xs res)
                     (setq res (rec-ends-or res (walk x env)))))))
        (walk-list forms nil))))

  (defun rec-auto-ends-guard (insn state)
    "declared block-end condition for INSN on STATE: t (always ends), nil (never ends),
     or a static field guard expression (e.g. (= rd 15), (= (bit-at register-list 15) 1))"
    (cond ((or (rec-always-raises-p insn) (rec-calls-end-block-p insn)) t)
          (t
           (let* ((ctrl (find-control state))
                  (key (if (eql (getf ctrl :delay 0) 0) :npc :nnpc)))
             (when (rec-names-control-p insn state key)
               (let* ((isa (insn-isa insn))
                      (place (getf ctrl key))
                      (canon (if (core:find-predicate isa)
                                 (isel::guest-predicate-canon isa insn 0)
                                 (isel::insn-canon insn))))
                 (rec-control-write-cond canon place isa insn)))))))

  (defun rec-auto-ends-block-p (insn state)
    "declared block-end predicate for INSN on STATE: branches, top-level RAISE, or :end-block DEFCALLs"
    (and (rec-auto-ends-guard insn state) t))

  (defun rec-no-hook-p (insn)
    "default hook predicate: no instruction dispatches a host HLE hook before a block"
    (declare (ignore insn))
    nil)

  (defun rec-one-unit-p (insn)
    "is INSN's encoding (mask and fields) in the first alignment unit of its ISA's word?"
    (let* ((info (find-isa (insn-isa insn)))
           (bits (core::isa-word-bits info))
           (ctrl (core::find-control (insn-isa insn)))
           (unit (* 8 (or (getf ctrl :insn-align)
                          (let ((b (getf ctrl :insn-bytes))) (and (integerp b) b))
                          (ceiling bits 8))))
           (low (max 0 (- bits unit))))
      (and (zerop (ldb (byte low 0) (insn-mask insn)))
           (every (lambda (f) (>= (second f) low)) (insn-fields insn)))))

  (defun rec-plan-reads-memory-p (plan)
    "does PLAN hold an operation on memory ((:mem FORM), the host's view of a guest access)?"
    (and (consp plan)
         (or (eq (car plan) :mem)
             (loop for y on plan thereis (rec-plan-reads-memory-p (car y))))))

  (defun rec-reg-only-variant-p (variant)
    "does VARIANT write registers and state places only, with no memory reads and no trap?"
    (every (lambda (w)
             (and (member (caar w) '(:gpr :gpr-then :rf :slot :field))
                  (not (rec-plan-reads-memory-p (cdr w)))))
           (third variant)))

  (defun rec-filter-one-unit-plans (isa plans)
    "keep only single-unit register/state-only variants of PLANS for variable-length ISA"
    (loop for (name . variants) in plans
          for kept = (and (rec-one-unit-p (find-insn isa name))
                          (remove-if-not #'rec-reg-only-variant-p variants))
          when kept collect (cons name kept))))

(defmacro define-rec-block-guest (guest &optional (host :x86) &key (prefix 'rec))
  "derive emitters and block.lisp hooks for variable-length or machine-loop GUEST on HOST"
  (declare (ignore host))
  (multiple-value-bind (key isa state) (rec-resolve-guest guest)
    (let* ((pkg (symbol-package isa))
           (decode (find-symbol (format nil "~A-DECODE" (symbol-name isa)) pkg))
           (ctrl (find-control state))
           (ib (getf ctrl :insn-bytes 4))
           (align (or (getf ctrl :insn-align) (if (integerp ib) ib 1)))
           (wt (rec-word-type key ib))
           (pred (core:find-predicate isa))
           (carried (and pred (getf pred :carried)))
           (always-ends nil)
           (guarded-ends nil)
           (begin-fn (rec-guest-name prefix "BEGIN"))
           (native-fn (rec-guest-name prefix "NATIVE"))
           (native-p-fn (rec-guest-name prefix "NATIVE-P"))
           (guarded-native (and pred (rec-guest-name prefix "GUARDED-NATIVE")))
           (cond-val (and pred (rec-guest-name prefix "COND-VALUE")))
           (cond-uncond (and pred (rec-guest-name prefix "COND-UNCOND-P")))
           (pred-pos (and pred (rec-guest-name prefix "PRED-POS")))
           (pred-own (and pred (rec-guest-name prefix "PRED-OWN-P")))
           (pred-now (and carried (rec-guest-name prefix "PRED-NOW")))
           (pred-slot (and carried (rec-guest-name prefix "PRED-SLOT")))
           (pred-state (and carried (rec-guest-name prefix "PRED-STATE")))
           (carried-done (and carried (rec-guest-name prefix "CARRIED-DONE")))
           (carried-sync (and carried (rec-guest-name prefix "CARRIED-SYNC")))
           (ends-fn (rec-guest-name prefix "ENDS-BLOCK-P")))
      (dolist (i (isa-insn-list isa))
        (let ((r (rec-auto-ends-guard i state)))
          (cond ((eq r t) (push (insn-index i) always-ends))
                (r (push `(,(insn-index i) ,(rec-ends-guard-form i r)) guarded-ends)))))
      (setq always-ends (nreverse always-ends)
            guarded-ends (nreverse guarded-ends))
      `(progn
         (define-rec-emitters ,key :isa ,isa :prefix ,prefix :decode ,decode
           :plans (rec-filter-one-unit-plans ',isa (rec-host-tilings ',isa ',state)) :native-p t)
         (defun ,ends-fn (insn)
           (declare (type ,wt insn))
           (or ,@(when (or always-ends guarded-ends)
                   `((case (,decode insn)
                       ,@(when always-ends `((,always-ends t)))
                       ,@guarded-ends)))
               ,(if pred
                    `(let* ((pos (,pred-pos insn))
                            (pwidth ,(or (getf pred :width) 4))
                            (puncond ,(or (getf pred :uncond) 14))
                            ,@(when carried
                                `((in-carried (/= (logand ,pred-now ,(getf carried :active-mask)) 0))))
                            (c (cond ,@(when (getf pred :field)
                                         `(((/= pos 255) (ldb (byte pwidth pos) insn))))
                                     ,@(when carried
                                         `((in-carried (ldb (byte ,(or (getf carried :cond-width) (getf pred :width) 4)
                                                                  ,(getf carried :cond-shift))
                                                            ,pred-now))))
                                     (t puncond)))
                            (word ,(if (getf pred :field)
                                       `(if (and (/= pos 255) (not (,pred-own insn)))
                                            (dpb puncond (byte pwidth pos) insn)
                                            insn)
                                       'insn)))
                       (declare ,@(unless (getf pred :field) '((ignorable pos))))
                       ,@(when carried
                           `((setq ,pred-state (if in-carried
                                                   (logior (ash puncond ,(getf carried :cond-shift))
                                                           (logand ,pred-now ,(getf carried :active-mask)))
                                                   0))))
                       (or (and (not (,cond-uncond c)) (= (,cond-val c nil) 255))
                           (not (,native-p-fn word))))
                    `(not (,native-p-fn insn)))))
         (defun rec-insn-bytes (insn)
           (declare (type ,wt insn) (ignore insn))
           ,align)
         (defun rec-block-begin (key)
           (declare (type u64 key) ,@(unless carried '((ignore key))))
           (,begin-fn)
           ,@(when carried
               `((setq ,pred-now (ldb (byte ,(getf carried :width) ,(or (getf ctrl :addr-width) 32)) key)
                       ,pred-slot ,pred-now)))
           nil)
         (defun rec-delay-branch-p (at insn)
           (declare (type u64 at) (type ,wt insn) (ignore at insn))
           nil)
         (defun rec-hook-p (insn)
           (declare (type ,wt insn) (ignore insn))
           nil)
         (defun rec-outside-p (insn)
           (declare (type ,wt insn) (ignore insn))
           nil)
         (defun rec-count-one (insn)
           (declare (type ,wt insn))
           ,(if guarded-native
                `(,guarded-native *rec-insn-pc* insn nil)
                `(,native-fn insn nil))
           nil)
         (defun rec-emit-one (at i insn)
           (declare (type u64 at) (type u32 i) (type ,wt insn))
           (if ,(if guarded-native `(,guarded-native at insn t) `(,native-fn insn t))
               t
               (progn ,@(when carried-sync `((,carried-sync)))
                      (rec-emit-fallback at i insn)
                      nil)))
         (defun rec-insn-done (insn fallback)
           (declare (type ,wt insn) (type u32 fallback) ,@(unless carried-done '((ignore insn fallback))))
           ,(if carried-done `(,carried-done insn (ldb (byte 8 0) fallback)) nil))
         (defun rec-block-end-sync (at)
           (declare (type u64 at) (ignore at))
           ,(if carried-sync `(,carried-sync) nil))
         (defun rec-block-counted (n)
           (declare (type u32 n))
           n)
         (defun rec-block-end-pc (at)
           (declare (type u64 at) (ignore at))
           nil)))))

(defmacro define-rec-auto-guest (guest &optional (host :x86) &key (prefix 'rec) (chain t))
  "derive and install complete recompiler guest glue for GUEST on HOST from core/ISA declarations"
  (multiple-value-bind (key isa state) (rec-resolve-guest guest)
    (let* ((ctrl (find-control state))
           (raw-ib (getf ctrl :insn-bytes 4))
           (ib (or (and (integerp raw-ib) raw-ib) (isel::guest-insn-bytes isa)))
           (pred (core:find-predicate isa))
           (carried (and pred (getf pred :carried))))
      (if (not (integerp ib))
          `(define-rec-block-guest ,guest ,host :prefix ,prefix)
          (let* ((pkg (symbol-package isa))
                 (decode (find-symbol (format nil "~A-DECODE" (symbol-name isa)) pkg))
                 (fetch (find-symbol (format nil "~A-FETCH" (symbol-name isa)) pkg))
                 (step-fn (or (find-symbol (format nil "~A-STEP" (symbol-name isa)) pkg)
                              (find-symbol (format nil "~A-STEP" (symbol-name state)) pkg)))
                 (mem (core::find-mem state nil))
                 (space-bits (and mem (null (getf mem :slot)) (getf mem :space)))
                 (wide-space-p (and space-bits t))
                 (wide-run-p (and space-bits (< space-bits 64)))
                 (ends-pred (rec-guest-name prefix "AUTO-ENDS-P"))
                 (step-macro (rec-guest-name prefix "STEP-BODY"))
                 (fetch-fn (rec-guest-name prefix "FETCH"))
                 (key-fn (and carried (rec-guest-name prefix "BLOCK-KEY")))
                 (carried-read (and carried (rec-guest-name prefix "CARRIED-READ")))
                 (carried-write (and carried (rec-guest-name prefix "CARRIED-WRITE")))
                 (carried-adv (and carried (getf carried :advance)))
                 (carried-guard (and carried (getf carried :active-guard)))
                 (carried-name (and carried (getf carried :name)))
                 (abits (or (getf ctrl :addr-width) 32))
                 (pc-place (rec-guest-place (getf ctrl :pc) "pc (DEFCONTROL :pc)" state))
                 (exc-place (rec-guest-place (core::exct-place (find-exceptions state)) "exception (DEFEXCEPTIONS :place)" state))
                 (run-fn (if wide-run-p 'host-code-run-wide 'host-code-run))
                 (run-chain-fn (if wide-run-p 'host-code-run-chain-wide 'host-code-run-chain)))
            `(progn
               ,@(when wide-space-p `((define-rec-wide-space ,state)))
               (eval-when (:compile-toplevel :load-toplevel :execute)
                 (defun ,ends-pred (insn) (rec-auto-ends-guard insn ',state)))
               ,(if (and carried carried-adv carried-guard)
                    `(defmacro ,step-macro (fn)
                       `(with-isa (,',state)
                          (let* ((pc ,',pc-place)
                                 (cval (,',carried-read cpu))
                                 (in-block ,',(subst 'cval carried-name carried-guard)))
                            (step-begin ,',ib)
                            (,fn cpu insn)
                            (when (= ,',exc-place 0)
                              (when in-block (,',carried-write cpu (,',carried-adv cval)))
                              (step-end))
                            (or (/= ,',exc-place 0) (/= ,',pc-place (wrap 64 (+ pc ,',ib)))))))
                    `(defmacro ,step-macro (fn)
                       `(rec-step-body-of ,',state ,fn :insn-bytes ,',ib)))
               (declaim (notinline ,fetch-fn))
               (defun ,fetch-fn (addr)
                 (declare (type u64 addr))
                 (,fetch addr))
               (define-rec-step-entry ,state ,step-fn :insn-bytes ,ib)
               (define-rec-guest ,key :isa ,isa :prefix ,prefix :decode ,decode :fetch ,fetch-fn
                 :plans (rec-host-tilings ',isa ',state) :ends-block-p ,ends-pred :hook-p rec-no-hook-p
                 :step ,step-macro :step-default rec-step :chain ,(and chain (not carried)))
               ,@(when key-fn
                   `((defun ,key-fn (cpu)
                       (declare (type ,state cpu))
                       (logior ,(rec-guest-place (getf ctrl :pc) "pc (DEFCONTROL :pc)" guest)
                               (ash (,carried-read cpu) ,abits)))))
               (defhost ,run-fn ((entry u32) (cpu ,state)) u32
                 (rec-reference-run entry cpu))
               (defhost ,run-chain-fn ((entry u32) (cpu ,state) (left u32)) u32
                 (rec-reference-chain entry cpu left))
               (define-rec-run-loops ,key :step ,step-fn :run-chain ,run-chain-fn
                 :key-fn ,key-fn :ib-override ,ib)))))))
