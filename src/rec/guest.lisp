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
                 `(slot-offset ,state ,(intern (symbol-name slot) (symbol-package state)))
                 (let ((limb-bits (if (rec-i386-p) 32 64)))
                   (multiple-value-bind (base k) (rec-guest-slot-limb slot state limb-bits)
                     (if base
                         `(+ (slot-offset ,state ,(intern (symbol-name base) (symbol-package state)))
                             ,(* k (floor limb-bits 8)))
                         `(slot-offset ,state ,(intern (symbol-name slot) (symbol-package state)))))))))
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
    "the type of GUEST's instruction word, from DEFCONTROL's :insn-bytes IB: u32 for 4 bytes (every guest
     with words) and for instructions of varying size (the 68000's, whose decoder takes their first two 16-bit
     words), u64 for 8 (the C bitcode's)"
    (case ib
      ((4 :variable) 'u32)
      (8 'u64)
      (t (error "the recompiler takes instruction words of 4 or 8 bytes; ~S's DEFCONTROL :insn-bytes is ~S"
                guest ib))))

  (defun rec-guest-emitters (guest isa prefix plans &optional native-p)
    "GUEST's emitters from PLANS ((name variant...) ...): (values the
     definitions, the native dispatch's cases, the names covered, and with
     NATIVE-P the cases of the guards' test, P-NATIVE-P)"
    (let ((state (getf (guest-context guest) :state)) (defs nil) (cases nil) (names nil) (tests nil)
          (*rec-gen-word-type* (rec-word-type guest (getf (guest-context guest) :insn-bytes)))
          (*rec-gen-spill-slots* (rec-spill-slots (getf (guest-context guest) :state))))
      (dolist (x plans)
        (destructuring-bind (name &rest variants) x
          ;; variants none of which fits: taken apart on their static choices, which may fit (VARIANTS-STATIC-SPLIT)
          (when (and variants (notany #'variant-fits-p variants))
            (setq variants (variants-static-split variants)))
          ;; one that isel covers and the map cannot hold says so, with the numbers
          (when (rec-say-unfit (find-insn isa name) variants)
            (let ((insn (find-insn isa name))
                  (fn (rec-guest-name prefix (format nil "NATIVE/~A" (symbol-name name)))))
              (push (rec-guest-slots (gen-emitter fn insn variants) state) defs)
              (push `(,(insn-index insn) (,fn insn emit)) cases)
              (when native-p
                (let ((test (rec-guest-name prefix (format nil "NATIVE-P/~A" (symbol-name name)))))
                  (push (rec-guest-slots (gen-native-test test insn variants) state) defs)
                  (push `(,(insn-index insn) (,test insn)) tests)))
              (push name names)))))
      (values (nreverse defs) (sort cases #'< :key #'car) (reverse names) (sort tests #'< :key #'car)))))

(defun rec-room-p ()
  "is there room in *rec-code* (up to *rec-code-limit*) and in the block's
   pool for one more instruction and then the block's end? The end: the
   dirty aliases stored, pc and npc, the count, the exit sequence (at most
   *rec-nalias* + 16 forms of 15 bytes) and the pool, 16-aligned, with the
   values the next instruction may add"
  (and (<= (+ *rec-pos* +rec-insn-max-bytes+ (* 15 (+ *rec-nalias* 32)) (* 96 (+ *rec-scold-n* 1))
              15 (* 16 (+ *rec-npool* +rec-pool-insn+))
              ;; and the stubs of the block's prefix exits, the next instruction's too (block.lisp)
              (* (rec-prefix-stub-bytes) (+ *rec-prefix-n* *rec-prefix-exit*)))
           *rec-code-limit*)
       (<= (+ *rec-npool* +rec-pool-insn+) +rec-pool-max+)
       (<= (+ *rec-nfix* +rec-pool-insn+) +rec-pool-max+)))

(defmacro define-rec-emitters (guest &key isa prefix decode plans native-p)
  "GUEST's emitter context and emitters alone (P-begin, P-native,
   P-native/NAME, P-covered-names; the file's header): what a test that
   writes its blocks itself needs. With NATIVE-P, also P-native-p: (P-native-p
   insn), true when P-native would take INSN, with nothing emitted or
   counted (a guest whose plans have guards on a mode, the 68000's: its
   block ends at an instruction no plan takes)"
  (let* ((c (guest-context guest))
         (state (getf c :state))
         (aliases (getf c :aliases)))
    (when (> (length aliases) (length (remove-duplicates aliases)))
      (error "define-rec-guest: ~S names an alias register twice" guest))
    (multiple-value-bind (defs cases names tests) (rec-guest-emitters guest isa prefix (eval plans) native-p)
      `(progn
         (defun ,(rec-guest-name prefix "BEGIN") ()
           "the emitter's guest context: this guest's"
           (setq *rec-gprs* ,(getf c :gprs)
                 *rec-gpr-count* ,(getf c :gpr-count)
                 *rec-gprs-held* ,(getf c :held)
                 *rec-vgprs* ,(getf c :vgprs)
                 *rec-gpr-bytes* ,(getf c :gpr-bytes)
                 *rec-gpr-stride* ,(getf c :gpr-slot-bytes)
                 *rec-gpr-base* (slot-offset ,state ,(getf c :gpr-slot))
                 *rec-fpr-base* ,(if (getf c :fpr-slot) `(slot-offset ,state ,(getf c :fpr-slot)) 0)
                 *rec-spill-base* ,(if (> (rec-spill-slots state) 0) `(slot-offset ,state ,(rec-spill-slot state)) 0)
                 *rec-pc-at* (slot-offset ,state ,(getf c :pc-slot))
                 *rec-npc-at* (slot-offset ,state ,(getf c :npc-slot))
                 *rec-pc-bytes* ,(getf c :pc-bytes)
                 *rec-insn-bytes* ,(if (integerp (getf c :insn-bytes)) (getf c :insn-bytes) 0)
                 *rec-nalias* ,(length aliases)
                 *rec-call-hook* 0
                 *rec-call-hook-on* 0
                 *rec-chain* 0                  ; a linking guest's translator sets it after
                 *rec-prefix-exit* 0            ; block.lisp's translator sets it after
                 *rec-step-pos* 0)
           ,@(loop for r in aliases for k from 0 collect `(setf (aref *rec-alias-regs* ,k) ,r))
           nil)
         ,@defs
         (defun ,(rec-guest-name prefix "NATIVE") (insn emit)
           "INSN's native emitter (EMIT: write its code, else count its
            registers) -> t, or nil: no plan or a guard fails"
           (declare (type ,(rec-word-type guest (getf c :insn-bytes)) insn))
           (case (,decode insn)
             ,@cases
             (t nil)))
         ,@(when native-p
             `((defun ,(rec-guest-name prefix "NATIVE-P") (insn)
                 "true when INSN has a native plan whose guards hold (P-NATIVE's test, nothing emitted)"
                 (declare (type ,(rec-word-type guest (getf c :insn-bytes)) insn))
                 (case (,decode insn)
                   ,@tests
                   (t nil)))))
         (eval-when (:compile-toplevel :load-toplevel :execute)
           (defun ,(rec-guest-name prefix "COVERED-NAMES") () ',names))))))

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
            (list (intern (format nil "~A-BEGIN" (symbol-name fold)) :rec)
                  (intern (format nil "~A-STEP" (symbol-name fold)) :rec)
                  (intern (format nil "~A-TARGET" (symbol-name rtti)) (symbol-package rtti))))))))

  (defun rec-guest-translator (table chain begin translate lookup fetch hook native ends step-address ib
                               &optional (guard -1) call-hook call-hook-if stop-p explore no-chain devirt)
    "a guest's translator and lookup: in block.lisp's table (TABLE :address,
     PC a guest address), or in its local code table (:local, lcode.lisp:
     INST its instance, MEM its memory, PC an address in it, wrapping); with
     CHAIN, each block of the address table gets a link cell (hosts.lisp).
     With EXPLORE (explore.lisp, an address table's): the translator alone, its
     words the explorer's (REC-EXPLORE-FETCH, to REC-EXPLORE-STOP-P), each
     instruction's start marked, the block written and not committed. With
     DEVIRT, the guarded call (the section's header; REC-DEVIRT-PLAN)"
    (when explore
      (setq fetch 'rec-explore-fetch stop-p 'rec-explore-stop-p))
    (let* ((local (eq table :local))
           (args (if local '(inst mem pc) '(pc)))
           (decl (if local `(declare (type u32 inst pc) (type ,*lcode-mem-type* mem)) '(declare (type u64 pc))))
           (at (lambda (k) (if local `(logand (+ pc (* ,ib ,k)) +lcode-addr-mask+) `(wrap 64 (+ pc (* ,ib ,k))))))
           (word (lambda (a) (if local `(,fetch mem ,a) `(,fetch ,a))))
           (dv (rec-devirt-plan devirt local explore))
           (dv-exit (and dv (intern (format nil "~A-DEVIRT-EXIT" (symbol-name translate)) :rec))))
      `(,@(when dv-exit
            `((defun ,dv-exit (target n cell)
                "the guarded call's direct exit, before the block's plain one (the section's header): the aliases
                 stored, npc compared with TARGET, pc TARGET and N run through CELL, its own; where npc differs the
                 compare's jump lands after it"
                (declare (type u64 target) (type u32 n cell))
                (rec-flush-dirty)
                (let ((other (rec-emit-pc-guard target)) (plain *rec-cell-now*))
                  (declare (type u32 other plain))
                  ;; its cell, given out once, takes no key test: no cell is given out again until the next drop
                  (unless (or (= cell 0) (= cell +code-full+)) (setq *rec-cells-once* 1))
                  (setq *rec-npc-set* 0 *rec-cell-now* cell *rec-link-known* 1)
                  (rec-emit-end target n t)
                  (setq *rec-npc-set* 1 *rec-cell-now* plain *rec-link-known* 0
                        *rec-devirt-exits* (+ *rec-devirt-exits* 1))
                  (rec-patch-rel32 other))
                nil)))
        (defun ,translate ,args
          "translate the block at PC -> its slot"
          ,decl
          (,begin)
          ;; an ahead-of-time block (aot.lisp) returns at each exit: no link cells in an object
          (setq *rec-chain* ,(if chain '(if (= *rec-aot* 1) 0 1) 0) *rec-cell-per-inst* ,(if (and chain local) 1 0)
                *rec-link-ways* ,(if (and chain (not (rec-i386-p))) '(if (= *rec-aot* 1) 1 2) 1)
                *rec-space-cold-on* ,(if (and local (not (rec-i386-p))) 1 0)
                *rec-chain-guard* ,guard
                *rec-call-hook-on* ,(if call-hook
                                        (if call-hook-if `(if ,call-hook-if 1 0) 1)
                                        0)
                *rec-call-hook* ,(if call-hook
                                     (if call-hook-if
                                         `(if ,call-hook-if (entry-address ,call-hook) 0)
                                         `(entry-address ,call-hook))
                                     0))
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
                      (,native insn nil)
                      ,@(when dv-exit
                          `((setq dvk (,(second dv) insn *rec-insn-pc*) dvt (if (= dvk 0) 0 ,(third dv)))))
                      (setq end (,ends insn))
                      (setq n (+ n 1))
                      ;; STOP-P (a guest's, of an address): no block holds the code there
                      ,@(when stop-p `((when (,stop-p ,(funcall at 'n)) (setq end t))))))))
            (rec-choose-hot)
            ;; pass 2: the code, ending the block before an instruction
            ;; that might not fit (rec-room-p)
            (let ((entry (rec-emit-prologue)) (mask 0) (i 0))
              (declare (type u64 mask) (type u32 i))
              (loop
                (when (or (>= i n) (and (> i 0) (not (rec-room-p)))) (return))
                (let* ((at ,(funcall at 'i)) (insn ,(funcall word 'at)))
                  ,@(when explore '((rec-explore-mark i)))
                  (rec-begin-insn)
                  (setq *rec-insn-pc* at *rec-insn-index* i *rec-insn-word* insn)
                  (setq *rec-native-before* (logcount mask))
                  ;; block.lisp's counts are the address guest's (the PPU's
                  ;; summary line); a local table counts its runs (lcode-count-run)
                  ;; an ahead-of-time block writes some instructions itself (rec-aot-own-p), through the fallback
                  (if (and (not (and (= *rec-aot* 1) (rec-aot-own-p insn))) (,native insn t))
                      ,(if local
                           '(setq mask (logior mask (ash 1 i)))
                           '(setq *rec-native* (+ *rec-native* 1) mask (logior mask (ash 1 i))))
                      (progn (rec-emit-fallback at i insn (,step-address insn))
                             ,@(unless local '((setq *rec-fallback* (+ *rec-fallback* 1)))))))
                (setq i (+ i 1)))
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
                          (rec-emit-end ,(funcall at 'n) n nil)
                          (rec-explore-block n entry mask npool)))
                    (if local
                        `((let ((cell ,(if chain
                                           `(if ,no-link +code-full+
                                                ,(if (rec-i386-p) '(rec-new-cells +lcode-instances+) '(rec-new-cells (* 2 +lcode-instances+))))
                                           0)))
                            (setq *rec-cell-now* cell *rec-native-before* (logcount mask))
                            (rec-emit-end ,(funcall at 'n) n nil)
                            (lcode-commit inst mem pc n entry mask cell)))
                        `((let ((cell ,(if chain
                                           `(if (or ,no-link (= *rec-aot* 1)) +code-full+
                                                ,(if (rec-i386-p) '(rec-new-cell) '(rec-new-cell-pair)))
                                           0)))
                            (setq *rec-cell-now* cell *rec-native-before* (logcount mask))
                            ;; the guarded call: the block whole, its last instruction the branch the fold decided,
                            ;; written natively
                            ,@(when dv-exit
                                `((when (and (/= dvk 0) (= dvw 1) (> n 0) (logbitp (- n 1) mask) (= *rec-npc-set* 1)
                                             (= *rec-aot-frame* 0) (rec-room-p) (< *rec-cells* +code-links+))
                                    (,dv-exit dvt n (if (and (= *rec-chain* 1) (/= cell +code-full+)) (rec-new-cell) cell)))))
                            (rec-emit-end ,(funcall at 'n) n nil)
                            (rec-commit-block pc n entry mask cell first-hook)))))))))
        ,@(cond
           (explore nil)
           (local
             `((defun ,lookup (inst mem pc)
                "the slot of INST's block at PC of its memory MEM, translated if
                 need be: by one thread at a time, which looks again first"
                (declare (type u32 inst pc) (type ,*lcode-mem-type* mem))
                (let ((slot (lcode-find inst mem pc)))
                  (if (= slot +lcode-none+)
                      (loop
                        (rec-lock)
                        (let* ((s (lcode-find inst mem pc))
                               (r (if (= s +lcode-none+) (,translate inst mem pc) s))
                               (gen *rec-gen*) (cause *rec-room-cause*))
                          (declare (type u32 s r gen) (type u8 cause))
                          (host-rec-unlock)
                          (if (= r +rec-no-room+) (rec-room gen cause) (return r))))
                      slot)))))
           (t
             `((defun ,lookup (pc)
                "the slot of the block at PC, translated if need be: by one thread
                 at a time, which looks again first (block.lisp)"
                (declare (type u64 pc))
                (let ((slot (rec-slot pc)) (key (wrap 64 (+ pc 1))))
                  (if (= (host-rec-tag *rec-tag* slot) key)
                      slot
                      (loop
                        (rec-lock)
                        (let* ((s (rec-slot pc))
                               (r (if (= (host-rec-tag *rec-tag* s) key) s (,translate pc)))
                               (gen *rec-gen*) (cause *rec-room-cause*))
                          (declare (type u32 s r gen) (type u8 cause))
                          (host-rec-unlock)
                          (if (= r +rec-no-room+) (rec-room gen cause) (return r))))))))))))))

(defmacro define-rec-guest (guest &key isa prefix decode fetch plans ends-block-p hook-p step step-default
                                       (table :address) chain chain-guard no-chain-p call-hook call-hook-if stop-p asm)
  "GUEST's interface for the recompiler (the file's header). In a build with the explore switch, the guest of
   block.lisp's table gets the explorer's translator and tables too (explore.lisp): ASM, a form evaluated at
   build time, gives its assembler's entries (nil: it has none in the kit)"
  (unless (member table '(:address :local))
    (error "define-rec-guest: ~S's :table is ~S, not :address or :local" guest table))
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
         (ib (getf c :insn-bytes)))
    (setq *rec-guest-hooked* (acons guest (and (some (lambda (i) (funcall hook-p i)) insns) t) *rec-guest-hooked*))
    (unless (integerp ib)
      (error "define-rec-guest: ~S's instructions have no fixed size (DEFCONTROL :insn-bytes ~S)" guest ib))
    (let ((wt (rec-word-type guest ib)))
    (flet ((step-name (i) (rec-guest-name prefix (format nil "STEP/~A" (symbol-name (insn-name i))))))
      `(progn
         (define-rec-emitters ,guest :isa ,isa :prefix ,prefix :decode ,decode :plans ,plans)
         (defun ,ends (insn)
           (declare (type ,wt insn))
           (case (,decode insn)
             (,(loop for i in insns when (funcall ends-block-p i) collect (insn-index i)) t)
             (t nil)))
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
                 collect `(define-entry ,(step-name i) ,(format nil "~A_step_~D" cprefix (insn-index i)) (cpu insn)
                            (declare (type ,state cpu) (type ,wt insn))
                            (,step ,(insn-fn i))))
         (defun ,step-address (insn)
           "the interpreter entry for INSN: (cpu insn) -> true to leave the block"
           (declare (type ,wt insn))
           (case (,decode insn)
             ,@(loop for i in insns collect `(,(insn-index i) (entry-address ,(step-name i))))
             (t (entry-address ,step-default))))
         ,@(rec-guest-translator table chain begin translate lookup fetch hook native ends step-address ib
                                 ;; a byte of the state that must be 0 for an exit to follow its link
                                 (if chain-guard `(slot-offset ,state ,chain-guard) -1)
                                 call-hook call-hook-if stop-p nil no-chain
                                 ;; its devirtualisation fold, when one was declared for it (the guarded call),
                                 ;; and its pc's width, which the exits' prices read
                                 (let ((d (cdr (assoc guest *rec-guest-devirt*))))
                                   (and d (append d (list (getf c :pc-bytes))))))
         ;; --explore (explore.lisp): the same translator on the explorer's words, in a build with the switch
         ;; that loads explore.lisp (a test of the recompiler alone does not)
         ,@(when (and (eq table :address) (member :explore (core::build-features)) (boundp '*rec-explore-guest*))
             `(,@(rec-guest-translator table chain begin 'rec-explore-translate nil fetch hook native ends step-address
                                       ib (if chain-guard `(slot-offset ,state ,chain-guard) -1)
                                       call-hook call-hook-if stop-p t no-chain)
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

(defmacro define-rec-run-loops (guest &key step (run-chain 'host-code-run-chain) no-block-at)
  "GUEST's run loops and their reference (above)"
  (let* ((c (guest-context guest))
         (state (getf c :state))
         (ib (getf c :insn-bytes))
         (pc (rec-guest-place (getf (find-control state) :pc) "pc (DEFCONTROL :pc)" guest))
         (exc (rec-guest-place (core::exct-place (find-exceptions state)) "exception (DEFEXCEPTIONS :place)" guest))
         (hooked (assoc guest *rec-guest-hooked*))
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
         (let* ((pc ,pc) (slot (rec-lookup pc)) (len (aref *rec-len* slot)))
           (rec-link-pending pc slot)
           (if (and (<= len max) (not (and (> stop pc) (< stop (+ pc (* ,ib len))))))
               (let ((n (,run-chain (aref *rec-entry* slot) cpu (rec-chain-room stop max len))))
                 (host-rec-count-add +rec-count-entered+ 1)
                 (when (> n len) (host-rec-count-add +rec-count-linked+ 1))
                 (host-rec-count-add +rec-count-ran+ n)
                 (host-rec-count-add +rec-count-ran-native+ (host-code-chain-native))
                 (host-rec-pending-set (host-code-last-cell) ,pc *rec-gen*)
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
             (let* ((pc ,pc) (slot (rec-lookup pc)) (len (aref *rec-len* slot)) (rem (- max total)))
               (declare (type u32 slot len rem))
               (rec-link-pending pc slot)
               ,@(when (cdr hooked)
                   '((when (/= (aref *rec-hook* slot) 0) (return total))))
               (let ((n (if (and (<= len rem) (not (and (> stop pc) (< stop (+ pc (* ,ib len))))))
                            (let ((k (,run-chain (aref *rec-entry* slot) cpu (rec-chain-room stop rem len))))
                              (host-rec-count-add +rec-count-entered+ 1)
                              (when (> k len) (host-rec-count-add +rec-count-linked+ 1))
                              (host-rec-count-add +rec-count-ran+ k)
                              (host-rec-count-add +rec-count-ran-native+ (host-code-chain-native))
                              (host-rec-pending-set (host-code-last-cell) ,pc *rec-gen*)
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
             (if (= *rec-enabled* 0)
                 (progn (,step cpu) (setq n (+ n 1)))
                 (setq n (+ n (rec-run-one cpu stop (- max n))))))))

       ;; the reference of host-code-run (hosts.lisp): what the block's code does, by the interpreter
       (defun rec-reference-run (entry cpu)
         (let* ((slot (rec-slot ,pc)) (len (aref *rec-len* slot)) (n 0))
           (unless (= (aref *rec-entry* slot) entry)
             (error "no block at ~X has entry ~D" ,pc entry))
           (loop
             (when (>= n len) (return n))
             (setq n (+ n 1))
             (when (rec-step cpu 0) (return n)))))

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
             (let ((leave (rec-step cpu 0)))
               (setq n (+ n 1))
               (when (and leave (not (logbitp (- n 1) mask)))
                 (setq *ref-normal* 0)
                 (return n))))))

       (defun rec-reference-chain (entry cpu left)
         (setq *ref-chain-total* 0 *ref-chain-left* left *ref-chain-last* +code-full+ *ref-chain-native* 0)
         (let ((slot (rec-slot ,pc)))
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
               (let* ((cell (aref *rec-cell* slot)) (e (aref *ref-link-entry* cell)) (pc ,pc))
                 (cond
                   ((= e 0) (setq *ref-chain-last* cell) (return *ref-chain-total*))
                   ((= (aref *ref-link-pc* cell) pc)
                    (if (<= (aref *ref-link-len* cell) *ref-chain-left*)
                        (setq slot (rec-slot pc))
                        (progn (setq *ref-chain-last* cell) (return *ref-chain-total*))))
                   ,@(unless (rec-i386-p)
                       `((t (let* ((c1 (+ cell 1)) (e1 (aref *ref-link-entry* c1)))
                              (if (and (/= e1 0) (= (aref *ref-link-pc* c1) pc) (<= (aref *ref-link-len* c1) *ref-chain-left*))
                                  (setq slot (rec-slot pc))
                                  (progn (setq *ref-chain-last* c1) (return *ref-chain-total*)))))))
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
  (defun rec-step-facts (state)
    "(values pc-place exception-place insn-bytes) of STATE, its places read from CPU"
    (values (rec-guest-place (getf (find-control state) :pc) "pc (DEFCONTROL :pc)" state)
            (rec-guest-place (core::exct-place (find-exceptions state)) "exception (DEFEXCEPTIONS :place)" state)
            (getf (find-control state) :insn-bytes))))

(defmacro rec-step-body-of (state fn &key before leave)
  (multiple-value-bind (pc exc ib) (rec-step-facts state)
    `(with-isa (,state)
       (let ((pc ,pc))
         ,@(when before (list before))
         (step-begin)
         (,fn cpu insn)
         (when (= ,exc 0)
           (step-end))
         (or (/= ,exc 0) (/= ,pc (wrap 64 (+ pc ,ib))) ,@(when leave (list leave)))))))

(defmacro define-rec-step-entry (state step)
  (multiple-value-bind (pc exc ib) (rec-step-facts state)
    `(define-entry rec-step "rec_step" (cpu insn)
       (declare (type ,state cpu) (type ,(rec-word-type state ib) insn) (ignore insn))
       (let ((pc ,pc))
         (,step cpu)
         (or (/= ,exc 0) (/= ,pc (wrap 64 (+ pc ,ib))))))))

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
           ;; else the guest's own layer for any host (guest-<isa>.lisp: guest-cbc.lisp's CBC-HOST-TILINGS),
           ;; given the host
           (any (and (not fn)
                     (loop for p in prefixes
                           thereis (let ((s (find-symbol (format nil "~A-HOST-TILINGS" p) pkg)))
                                     (and s (fboundp s) s))))))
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

  (defun rec-auto-ends-block-p (insn state)
    "declared block-end predicate for INSN on STATE: branches, top-level RAISE, or :end-block DEFCALLs"
    (or (rec-branches-p insn state)
        (rec-always-raises-p insn)
        (rec-calls-end-block-p insn)))

  (defun rec-no-hook-p (insn)
    "default hook predicate: no instruction dispatches a host HLE hook before a block"
    (declare (ignore insn))
    nil))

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
           (end-indices (loop for i in (isa-insn-list isa)
                              when (rec-auto-ends-block-p i state)
                                collect (insn-index i)))
           (begin-fn (rec-guest-name prefix "BEGIN"))
           (native-fn (rec-guest-name prefix "NATIVE"))
           (native-p-fn (rec-guest-name prefix "NATIVE-P"))
           (ends-fn (rec-guest-name prefix "ENDS-BLOCK-P")))
      `(progn
         (define-rec-emitters ,key :isa ,isa :prefix ,prefix :decode ,decode
           :plans (rec-host-tilings ',isa ',state) :native-p t)
         (defun ,ends-fn (insn)
           (declare (type ,wt insn))
           (or ,@(when end-indices `((case (,decode insn) (,end-indices t))))
               (not (,native-p-fn insn))))
         (defun rec-insn-bytes (insn)
           (declare (type ,wt insn) (ignore insn))
           ,align)
         (defun rec-block-begin (key)
           (declare (type u64 key) (ignore key))
           (,begin-fn)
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
           (,native-fn insn nil)
           nil)
         (defun rec-emit-one (at i insn)
           (declare (type u64 at) (type u32 i) (type ,wt insn))
           (if (,native-fn insn t)
               t
               (progn (rec-emit-fallback at i insn)
                      nil)))
         (defun rec-insn-done (insn fallback)
           (declare (type ,wt insn) (type u32 fallback) (ignore insn fallback))
           nil)
         (defun rec-block-end-sync (at)
           (declare (type u64 at) (ignore at))
           nil)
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
           (ib (getf ctrl :insn-bytes 4)))
      (if (not (integerp ib))
          `(define-rec-block-guest ,guest ,host :prefix ,prefix)
          (let* ((pkg (symbol-package isa))
                 (decode (find-symbol (format nil "~A-DECODE" (symbol-name isa)) pkg))
                 (fetch (find-symbol (format nil "~A-FETCH" (symbol-name isa)) pkg))
                 (step-fn (find-symbol (format nil "~A-STEP" (symbol-name isa)) pkg))
                 (mem (core::find-mem state nil))
                 (space-bits (and mem (null (getf mem :slot)) (getf mem :space)))
                 (wide-space-p (and space-bits t))
                 (wide-run-p (and space-bits (< space-bits 64)))
                 (ends-pred (rec-guest-name prefix "AUTO-ENDS-P"))
                 (step-macro (rec-guest-name prefix "STEP-BODY"))
                 (fetch-fn (rec-guest-name prefix "FETCH"))
                 (run-fn (if wide-run-p 'host-code-run-wide 'host-code-run))
                 (run-chain-fn (if wide-run-p 'host-code-run-chain-wide 'host-code-run-chain)))
            `(progn
               ,@(when wide-space-p `((define-rec-wide-space ,state)))
               (eval-when (:compile-toplevel :load-toplevel :execute)
                 (defun ,ends-pred (insn) (rec-auto-ends-block-p insn ',state)))
               (defmacro ,step-macro (fn)
                 `(rec-step-body-of ,',state ,fn))
               (declaim (notinline ,fetch-fn))
               (defun ,fetch-fn (addr)
                 (declare (type u64 addr))
                 (,fetch addr))
               (define-rec-step-entry ,state ,step-fn)
               (define-rec-guest ,key :isa ,isa :prefix ,prefix :decode ,decode :fetch ,fetch-fn
                 :plans (rec-host-tilings ',isa ',state) :ends-block-p ,ends-pred :hook-p rec-no-hook-p
                 :step ,step-macro :step-default rec-step :chain ,chain)
               (defhost ,run-fn ((entry u32) (cpu ,state)) u32
                 (rec-reference-run entry cpu))
               (defhost ,run-chain-fn ((entry u32) (cpu ,state) (left u32)) u32
                 (rec-reference-chain entry cpu left))
               (define-rec-run-loops ,key :step ,step-fn :run-chain ,run-chain-fn)))))))
