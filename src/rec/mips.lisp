;;;; mips.lisp - a MIPS model's blocks on a host of the x86 family: emitters, branches, loads, the load delay.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The glue of a MIPS CPU (src/isa/mips) on every host of the x86 family,
;;;; whichever model the machine's CPU is (the build model's :cpu,
;;;; XSPE_MACHINE_CPU: the N64's VR4300, the PS1's R3000A). A host's own
;;;; part is its register map (mipsx86m.lisp: a guest register a host
;;;; register; mipsi386m.lisp: a register as two 32-bit halves) and the few
;;;; places below where the hosts differ, each a REC-HOST-CASE: a register's
;;;; offset and a branch's link. A machine's own part is its file of src/rec
;;;; (n64.lisp, ps1.lisp, loaded after this one): where code and memory are
;;;; in its map (REC-PHYS, REC-FETCH, REC-MEM-READ), the step entry that a
;;;; block calls the interpreter through (REC-STEP), and its run loop. The
;;;; emitters come from the isel plans of the host's pair for the model
;;;; (src/isel/mipsx86.lisp, mipsi386.lisp: MIPS-REC-VARIANTS and the others,
;;;; by the host's key and the model); an instruction with none runs in the
;;;; interpreter, called from the block (emit.lisp, rec-emit-fallback). The
;;;; rest of src/rec is guest-neutral.
;;;;
;;;; Blocks and the delay slot. A block is straight code up to a branch
;;;; with a static target and its delay slot (below, "The branch at a
;;;; block's end"); no block holds another instruction that writes the flow
;;;; of control (JR, JALR, ERET: npc, nnpc, the taken flag, the pc), and on
;;;; the VR4300 none moves to or from the system coprocessor (MFC0, MTC0:
;;;; Count is exact when one reads it) or works on the TLB or the caches:
;;;; REC-OUTSIDE-P, from what each one writes (its symexec). The run loop
;;;; steps those itself, and an instruction in a delay slot when it starts
;;;; there (bd), so a block always starts with npc = pc + 4 (and nnpc, as
;;;; the step leaves it: emit.lisp's REC-NPC-SYNC).
;;;;
;;;; The load delay (a model with :load-delay, the R3000A; exec.lisp's
;;;; header). A load puts its value in flight (ldr, ldv) and the next
;;;; instruction still reads the register's old value; the value lands after
;;;; that instruction, unless it wrote the register itself. A block starts
;;;; with no load in flight (the run loop's test). The translator knows
;;;; which instruction put a value in flight (a load, MFC0, MFC2: REC-
;;;; INFLIGHT, its register a field) and what the next one writes
;;;; (REC-WRITES-GPR, as the step's M-EXECUTE-W tells it), so the landing is
;;;; code after the next instruction when that one is native (REC-LAND),
;;;; and the interpreter's when it is not: the state holds ldr, ldv and lfv
;;;; between two instructions as the step leaves them.
;;;;
;;;; A second MIPS guest of a build (the N64's RSP, on x86-64: its map and
;;;; glue are the machine's files for the host, n64x86m.lisp and
;;;; n64x86.lisp) takes its emitters and its branches with their delay
;;;; slots from the two macros the CPU's are made with,
;;;; DEFINE-MIPS-EMITTERS and DEFINE-MIPS-BLOCK-GLUE, its functions named
;;;; from its prefix (the CPU's rec: REC-NATIVE, REC-EMIT-ONE..., the hooks
;;;; block.lisp calls); what differs is its own: its accesses (the RSP's
;;;; loads and stores in its DMEM, a window: src/isel/guest-mips.lisp), and
;;;; code addresses that wrap at its 4 KiB IMEM (the context's
;;;; *REC-PC-MASK*).

(in-package :rec)

;;; ---- the model the recompiler runs ---------------------------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun rec-mips-model ()
    "the MIPS model the recompiler runs: the build's CPU (the build model's
     :cpu, XSPE_MACHINE_CPU in the machine's machine.cmake), a keyword"
    (let ((cpu (getf (find-model 'build nil) :cpu)) (models (isa.mips::mips-models)))
      (unless (member cpu models)
        (error "the MIPS recompiler runs the build's CPU, :cpu ~S of the build model (XSPE_MACHINE_CPU): ~
                not one of the build's MIPS models ~S" cpu models))
      cpu))

  (defun rec-mips-isa () (isa.mips::mips-model-isa (rec-mips-model)))

  (defun rec-mips-isel-host ()
    "the isel key of the host's pair (src/isel/guest-mips.lisp, DEFINE-MIPS-REC-HOST)"
    (if (rec-i386-p) :i386 :x86)))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun mips-control-test (isa test)
    (let ((core::*isa-context* isa)) (core::static-value test nil)))

  (defun mips-load-delay (isa)
    (let ((ld (getf (find-control isa) :load-delay)))
      (and ld (mips-control-test isa (getf ld :when t)) ld)))

  (defun mips-control-off (place &optional carried)
    "The offset of a control place. Check that a boundary flag is in :carried."
    (when (and carried (not (member place (getf (find-control 'isa.mips::mips) :carried) :test #'equal)))
      (error "MIPS: missing carried place ~S" place))
    `(slot-offset isa.mips::mips ,(state-slot 'isa.mips::mips (car place)))))

(defmacro rec-with-load-delay (&body forms)
  (when (mips-load-delay (rec-mips-isa)) `(progn ,@forms)))

;; A link follows a completed slot. Only the load can still be in
;; flight. Its carried register must be zero and even a load to r0
;; must have left the step's copy equal to the pending value.
(defmacro rec-load-boundary (cpu &key emit)
  (let* ((ld (mips-load-delay (rec-mips-isa)))
         (reg (getf ld :reg)) (copy (getf ld :copy)) (value (getf ld :value)))
    (cond ((null ld) (error "REC-LOAD-BOUNDARY requires a declared load delay"))
          ;; emitted: RAX (EAX) not 0 unless no load is in flight and lfv is ldv; a second register (R8 on
          ;; x86-64, EBX on IA-32) clobbered, which the caller names in its rec-link-guard-regs (ps1.lisp):
          ;; EBX is callee-saved. On IA-32 the 64-bit slots are compared a word at a time
          (emit
           `(rec-host-case
             :x86-64 ((rec-x86-ctx (rec-form mov.r64.r/m64) 0 ,(mips-control-off copy))
                      (rec-x86-ctx (rec-form xor.r64.r/m64) 0 ,(mips-control-off value))
                      (rec-x86-ctx (rec-form movzx.r32.r/m8) 8 ,(mips-control-off reg t))
                      (rec-x86 (rec-form or.r64.r/m64) 0 8 0 0))
             :i386 ((rec-x86-ctx (rec-form mov.r32.r/m32) 0 ,(mips-control-off copy))
                    (rec-x86-ctx (rec-form xor.r32.r/m32) 0 ,(mips-control-off value))
                    (rec-x86-ctx (rec-form mov.r32.r/m32) 3 (+ ,(mips-control-off copy) 4))
                    (rec-x86-ctx (rec-form xor.r32.r/m32) 3 (+ ,(mips-control-off value) 4))
                    (rec-x86 (rec-form or.r32.r/m32) 0 3 0 0)
                    (rec-x86-ctx (rec-form movzx.r32.r/m8) 3 ,(mips-control-off reg t))
                    (rec-x86 (rec-form or.r32.r/m32) 0 3 0 0))))
          ;; REC-BOUNDARY-CLEAR-P already checks every carried register.
          (t `(= (,(car copy) ,cpu) (,(car value) ,cpu))))))

(defmacro rec-mips-decode (insn)
  "the index of INSN, a word, among the model's instructions (its decoder)"
  `(,(intern (format nil "~A-DECODE" (symbol-name (rec-mips-model))) :isa.mips) ,insn))

;; A second MIPS guest of the build (the N64's RSP, its glue the machine's
;; file for the host: n64x86.lisp) takes the emitters and the branches of
;; this file through the same two macros, DEFINE-MIPS-EMITTERS and
;; DEFINE-MIPS-BLOCK-GLUE, its functions named from its prefix (the CPU's is
;; rec: block.lisp's hooks) and made from its own model's ISA
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun mips-decoder (isa)
    "the decoder of the MIPS model whose ISA is ISA (exec.lisp, DEFINE-MIPS-CPU)"
    (intern (format nil "~A-DECODE" (symbol-name isa)) :isa.mips))

  (defun mips-rec-name (prefix &rest parts)
    "the symbol PREFIX-PARTS... of a guest's glue"
    (intern (format nil "~A-~{~A~}" (symbol-name prefix) parts) :rec)))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun mips-plan-place (slot)
    "the control place SLOT is (nnpc, ldv), nil for another"
    (let* ((c (find-control 'isa.mips::mips))
           (value (getf (getf c :load-delay) :value)))
      (dolist (place (list (getf c :nnpc) value))
        (when (and place (core::same-name-p slot (state-slot 'isa.mips::mips (car place))))
          (return-from mips-plan-place place)))
      nil))

  (defun mips-limb-bits () (if (rec-i386-p) 32 64))

  (defun mips-slot-limb (slot)
    "-> (values file k): SLOT as limb K of the register of FILE, a file of one register of the state
     (DEFREGS), its name the file's (limb 0) or WIDE-HI-NAME's of it; nil when SLOT is no such place"
    (let* ((name (symbol-name slot)) (n (length name))
           (files (remove-if #'rf-count (find-regs 'isa.mips::mips)))
           (file (lambda (base) (find base files :key (lambda (r) (symbol-name (rf-name r))) :test #'string=))))
      (cond ((funcall file name) (values (funcall file name) 0))
            ((and (> n 3) (string= "-HI" (subseq name (- n 3))) (funcall file (subseq name 0 (- n 3))))
             (values (funcall file (subseq name 0 (- n 3))) 1))
            (t (let ((at (search "-L" name :from-end t)))
                 (when (and at (> (- n at) 2) (every #'digit-char-p (subseq name (+ at 2)))
                            (funcall file (subseq name 0 at)))
                   (values (funcall file (subseq name 0 at)) (parse-integer name :start (+ at 2)))))))))

  (defun mips-slot-known-p (slot)
    "does a plan's (:slot SLOT) name a place of the state (REC-STATE-OFF)?"
    (and (or (mips-plan-place slot) (mips-slot-limb slot)) t)))

;;; ---- the emitters, from the host pair's plans ------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun mips-writes-names (insn)
    "the symbol names in what INSN writes (its symexec), and in its places"
    (let ((out nil))
      (labels ((walk (x) (cond ((symbolp x) (pushnew (symbol-name x) out :test #'string=))
                               ((consp x) (walk (car x)) (walk (cdr x))))))
        (walk (mips-writes insn)))
      out))

  (defun mips-control-names (isa keys)
    (let ((c (find-control isa)))
      (loop for key in keys collect (symbol-name (car (getf c key))))))

  (defun mips-outside-p (insn)
    "does instruction INSN write the flow of control, or (the VR4300) move to
     or from COP0, or work on the TLB or the caches (header)? An exception's
     record (BadVAddr, Cause) and a store (what symexec cannot tell: memory)
     are not: the interpreter runs them in a block, which it leaves on an
     exception (REC-STEP)"
    (let* ((isa (insn-isa insn)) (model (find-model (isa-model isa))))
      (intersection (mips-writes-names insn)
                    (append (mips-control-names isa '(:npc :nnpc :taken :pc))
                            (mapcar #'symbol-name (getf model :serial-effects)) '("NULLIFY"))
                    :test #'string=)))

  (defun mips-static-code (e insn)
    "E, an expression of INSN's fields and of the pc its semantics read
     ((mips-pc cpu), (mips-npc cpu): MIPS-BRANCH-INFO), as code of the
     variables INSN (the word), PC and NPC"
    (let ((x e))
      (loop for (f pos w) in (insn-fields insn)
            do (setq x (subst `(ldb (byte ,w ,pos) insn) f x)))
      (subst 'pc '(isa.mips:mips-pc cpu) (subst 'npc '(isa.mips:mips-npc cpu) x :test #'equal) :test #'equal)))

  (defun mips-field-code (f insn)
    "field F of INSN as code of INSN (the word); a number as it is"
    (if (integerp f)
        f
        (let ((d (or (find f (insn-fields insn) :key #'first) (error "~A: ~S is no field" (insn-name insn) f))))
          `(ldb (byte ,(third d) ,(second d)) insn))))

;; The auto pair's plans (isel's DEFINE-AUTO-PAIR: every instruction of the model searched, sampled and
  ;; proved by the generic front, no list) where the build declares one for the model and host: an
  ;; instruction's native emitter takes them before the hand pair's (MIPS-REC-VARIANTS), and a branch's
  ;; condition its (:branch T 1 likely) plan. What the block's own glue runs stays its: the loads and stores
  ;; (the machine's map: REC-MEM-READ, REC-MEM-WRITE and its write tracking), a branch's target, delay slot,
  ;; link and likely skip, and a register jump.
  (defun mips-auto-rows (isa key)
    "((name variant ...) ...): the auto pair's plans of ISA onto host KEY, nil when the build has none"
    (isel:auto-pair-plans-for isa key))

  (defun mips-plan-leaves-ok-p (plan &optional (isa (rec-mips-isa)))
    "does every leaf of PLAN read a place the block's state names: a GPR, a register of a MIPS file or a
     :join view of one, a state slot (MIPS-SLOT-KNOWN-P) or a value of the fields?"
    (cond ((atom plan) t)
          ((eq (car plan) :leaf)
           (let ((x (second plan)))
             (or (not (and (consp x) (keywordp (car x))))
                 (eq (car x) :reg)
                 (and (eq (car x) :slot) (mips-slot-known-p (second x)))
                 (and (eq (car x) :rf) (cddr x)
                      (or (find (symbol-name (second x)) (find-regs 'isa.mips::mips)
                                :key (lambda (r) (symbol-name (rf-name r))) :test #'string=)
                          (find (second x) (isel::join-views isa) :key #'first :test #'core::same-name-p))
                      t))))
          (t (every (lambda (p) (mips-plan-leaves-ok-p p isa)) (cdr plan)))))

  (defun mips-rf-native-write-p (target &optional (isa (rec-mips-isa)))
    "true when TARGET (an auto-pair (:rf FILE idx) write) targets a :join view whose low part is the :gpr
     file (e.g. R5900 gprq = gpr + gprhi) or its high-part file, which native emitters commit cleanly without
     bypassing COP0/COP1/COP2 side effects"
    (and (eq (car target) :rf) (= (length target) 3)
         (let ((j (find (second target) (isel::join-views isa) :key #'first :test #'core::same-name-p)))
           (or (and j (eq (core::rf-role (core::regs-file isa (second j))) :gpr))
               (find (second target) (isel::join-views isa) :key #'third :test #'core::same-name-p)))))

  (defun mips-auto-native-variants (row &optional stores (isa (rec-mips-isa)))
    "ROW's (MIPS-AUTO-ROWS) variants whose writes a native emitter commits, a GPR's word, a :join view's
     register on :gpr (MIPS-RF-NATIVE-WRITE-P), a state slot's (REC-STATE-OFF), the trap conditions (:trap),
     and with STORES a store's bytes (:store), and whose plans read the block's state; nil when one of its
     variants writes anything else (a store without STORES, a branch's goal: the block's glue)"
    (let ((ok (lambda (v)
                (every (lambda (w)
                         (and (case (caar w)
                                ((:gpr :gpr-then :trap) t)
                                (:store stores)
                                (:rf (mips-rf-native-write-p (car w) isa))
                                (:slot (and (not (mips-plan-place (second (car w)))) (mips-slot-known-p (second (car w)))))
                                (t nil))
                              (mips-plan-leaves-ok-p (cdr w) isa)))
                       (third v)))))
      (and (every ok (cdr row)) (some #'third (cdr row)) (cdr row))))

  (defun mips-auto-branch-variants (row &optional (isa (rec-mips-isa)))
    "the variants of ROW (MIPS-AUTO-ROWS), a delay-slot branch's, as the block's condition plans: each one's
     (:branch T 1 likely) write, the condition 0 or 1, to nnpc (the hand pair's MIPS-REC-BRANCH-WRITES'
     place), its links (the glue's) left out; nil when a variant has no such write or another one"
    (let ((out (loop for v in (cdr row)
                     for b = (find :branch (third v) :key #'caar)
                     ;; a trap condition (COP1's unusable check) is no link: such a branch is the interpreter's
                     collect (and b (every (lambda (w) (member (caar w) '(:branch :gpr :gpr-then))) (third v))
                                  (mips-plan-leaves-ok-p (cdr b) isa)
                                  (list (first v) (second v) (list (cons (list :slot 'nnpc 32) (cdr b))) (fourth v))))))
      (and out (every #'identity out) out)))

  (defun mips-vaddr (insn)
    "the virtual address a load or store INSN accesses, as code of INSN (the
     word) and CPU: the address its VR4300-TRANSLATE effect translates (a
     model with :translate), or the one its access of the machine's bus
     names (the R3000A's; an unaligned access's word); nil for an
     instruction with no access"
    (let* ((translate (getf (find-model (isa-model (insn-isa insn))) :address-translation))
           (tr (cdr (find-if (lambda (w) (and (consp (car w)) (eq (car (car w)) :effect)
                                              (eq (second (car w)) translate)))
                            (mips-writes insn))))
          (bus nil))
      (labels ((find-bus (e)
                 (cond ((or (atom e) bus))
                       ((and (symbolp (car e)) isa.mips::*mips-bus* (consp (cdr e))
                             (let ((n (symbol-name (car e))) (p (symbol-name isa.mips::*mips-bus*)))
                               (and (> (length n) (length p)) (string= p (subseq n 0 (length p)))
                                    (or (search "-READ" n) (search "-WRITE" n)))))
                        (setq bus (second e)))
                       (t (mapc #'find-bus e)))))
        (mapc (lambda (w) (find-bus (cdr w))) (mips-writes insn)))
      ;; a model that translates its addresses (:translate) names them in its translation only
      (let ((x (cond ((and (consp tr) (not (eq tr :unknown))) (third tr))
                     ((not translate) bus))))
        (when x
          (loop for (f pos w) in (insn-fields insn)
                do (setq x (subst `(aref (isa.mips::mips-gpr cpu) (ldb (byte ,w ,pos) insn)) (list :reg f) x
                                  :test #'equal)
                         x (subst `(ldb (byte ,w ,pos) insn) f x)))
          x))))

  (defun mips-gpr-written (i)
    "the GPR instruction I writes (or puts in flight), as code of INSN (the
     word), 0 for none: the step's M-EXECUTE-W leaf (exec.lisp)"
    (let ((writes (isa.mips::mips-body-gpr-writes (isa.mips::mips-expand-own (insn-body i) (insn-isa i)))))
      (cond ((null writes) 0)
            ((cdr writes) (error "~A writes more than one GPR (~S): the load delay needs one" (insn-name i) writes))
            (t (mips-field-code (car writes) i)))))

  (defun mips-inflight-rt (i)
    "the GPR instruction I puts a value in flight to (a load, MFC0, MFC2), as
     code of INSN, or nil when it puts none: its body's SET-REG-LOAD (and a
     load in flight written out, (setf (mips-ldr cpu) n ...)), read as the
     step reads what an instruction writes (exec.lisp, MIPS-EXPAND-OWN)"
    (let ((out nil) (reg (getf (mips-load-delay (insn-isa i)) :reg)))
      (labels ((walk (x)
                 (when (and (consp x) (not (eq (car x) 'quote)) (null (cdr (last x))))
                   (cond ((and (eq (car x) 'isa.mips::set-reg-load) (symbolp (second x))
                               (string= (symbol-name (second x)) "GPR"))
                          (pushnew (third x) out :test #'equal))
                         ((and (eq (car x) 'setf) (equal (second x) reg))
                          (pushnew (third x) out :test #'equal)))
                   (mapc #'walk x))))
        (walk (isa.mips::mips-expand-own (insn-body i) (insn-isa i))))
      (when (cdr out) (error "~A puts more than one GPR in flight (~S)" (insn-name i) out))
      (and out (mips-field-code (car out) i))))

  (defun load-defs ()
    "the loads a block runs natively (the pair's :loads plans):
     REC-LOAD-BITS (the access's bits, 0 none), REC-LOAD-ADDR (the address
     plans, into the kept registers the machine's REC-MEM-READ reads),
     REC-LOAD-VALUE (the value plans, the loaded bits as (:reg +LOADED-REG+),
     with (:reg +LOADED-HIGH-REG+) their high word on a host that holds them
     as halves: to the
     register, or into flight, (:slot ldv 64))"
    (let ((defs nil) (bits nil) (addrs nil) (values nil) (highs nil) (isa (rec-mips-isa)))
      (dolist (row (isel:mips-rec-load-variants (rec-mips-isel-host) isa))
        (destructuring-bind (name n avs vvs) row
          (when (and (some #'variant-fits-p avs) (some #'variant-fits-p vvs))
            (let* ((i (find-insn isa name)) (k (insn-index i))
                   (info (isel:mips-load-info i))
                   (high (getf info :high))
                   (dest (getf info :dest))
                   (vvs (if (getf info :inflight)
                            (loop for v in vvs
                                  collect (list (first v) (second v)
                                                (mapcar (lambda (w)
                                                          (if (and (consp (car w)) (eq (caar w) :slot)
                                                                   (string= (symbol-name (second (car w))) "LDV"))
                                                              (cons (list :gpr-delayed dest) (cdr w))
                                                              w))
                                                        (third v))
                                                (fourth v)))
                            vvs))
                   (fa (intern (format nil "REC-LOAD-ADDR/~A" (symbol-name name)) :rec))
                   (fv (intern (format nil "REC-LOAD-VALUE/~A" (symbol-name name)) :rec)))
              (push (gen-emitter fa i avs) defs)
              (push (gen-emitter fv i vvs) defs)
              (push `(,k ,n) bits)
              (push `(,k (,fa insn emit)) addrs)
              (push `(,k (,fv insn emit)) values)
              ;; (:rf FILE field): its register's 64 bits in the state
              (when high
                (push `(,k (+ (slot-offset isa.mips::mips ,(second high)) (* 8 ,(mips-field-code (third high) i))))
                      highs))))))
      `(,@(nreverse defs)
        (defun rec-load-high (insn)
          "a 128-bit load's high 64 bits: the state offset of the register they go to (MIPS-LOAD-INFO's :high),
           0 none"
          (declare (type u32 insn) (ignorable insn))
          (case (rec-mips-decode insn) ,@(nreverse highs) (t 0)))
        (defun rec-load-bits (insn)
          (declare (type u32 insn))
          (case (rec-mips-decode insn) ,@(nreverse bits) (t 0)))
        (defun rec-load-addr (insn emit)
          (declare (type u32 insn))
          (case (rec-mips-decode insn) ,@(nreverse addrs) (t nil)))
        (defun rec-load-value (insn emit)
          (declare (type u32 insn))
          (case (rec-mips-decode insn) ,@(nreverse values) (t nil))))))

  (defun store-defs ()
    "the stores a block runs natively (the pair's store plans, isel's MIPS-REC-STORE-VARIANTS): REC-STORE-BITS
     (the access's bits, 0 none), REC-STORE-ADDR (the address plans, into (:keep 0), which the machine's
     REC-MEM-WRITE tests), REC-STORE-VALUE (the value plans, into (:keep 1)) and REC-STORE-HIGH (a 128-bit
     store's high 64 bits, a register of a file the plans do not hold: its offset in the state, 0 none)"
    (let ((defs nil) (bits nil) (addrs nil) (values nil) (highs nil) (isa (rec-mips-isa)))
      (dolist (row (and (isel:mips-rec-host-p (rec-mips-isel-host) isa)
                        (isel:mips-rec-store-variants (rec-mips-isel-host) isa)))
        (destructuring-bind (name n avs vvs) row
          (when (and (some #'variant-fits-p avs) (some #'variant-fits-p vvs))
            (let* ((i (find-insn isa name)) (k (insn-index i))
                   (high (getf (isel:mips-store-info i) :high))
                   (fa (intern (format nil "REC-STORE-ADDR/~A" (symbol-name name)) :rec))
                   (fv (intern (format nil "REC-STORE-VALUE/~A" (symbol-name name)) :rec)))
              (push (gen-emitter fa i avs) defs)
              (push (gen-emitter fv i vvs) defs)
              (push `(,k ,n) bits)
              (push `(,k (,fa insn emit)) addrs)
              (push `(,k (,fv insn emit)) values)
              ;; (:rf FILE field): its register's 64 bits in the state
              (when high
                (push `(,k (+ (slot-offset isa.mips::mips ,(second high)) (* 8 ,(mips-field-code (third high) i))))
                      highs))))))
      `(,@(nreverse defs)
        (defun rec-store-bits (insn)
          (declare (type u32 insn))
          (case (rec-mips-decode insn) ,@(nreverse bits) (t 0)))
        (defun rec-store-addr (insn emit)
          (declare (type u32 insn) (ignorable insn emit))
          (case (rec-mips-decode insn) ,@(nreverse addrs) (t nil)))
        (defun rec-store-value (insn emit)
          (declare (type u32 insn) (ignorable insn emit))
          (case (rec-mips-decode insn) ,@(nreverse values) (t nil)))
        (defun rec-store-high (insn)
          (declare (type u32 insn) (ignorable insn))
          (case (rec-mips-decode insn) ,@(nreverse highs) (t 0))))))

  (defun vaddr-defs ()
    "REC-VADDR: the address a load or store accesses (64 bits on the
     VR4300, 32 on the R3000A), 1 for another instruction (no access is at
     an odd address and of a word: never direct, so the caller tells them
     apart by the machine's test)"
    (let ((cases nil))
      (dolist (i (isa-insn-list (rec-mips-isa)))
        (let ((v (mips-vaddr i)))
          (when v (push `(,(insn-index i) (wrap 64 ,v)) cases))))
      `((defun rec-vaddr (insn cpu)
          (declare (type u32 insn) (type isa.mips::mips cpu))
          (case (rec-mips-decode insn) ,@(nreverse cases) (t 1))))))

  (defun delay-defs ()
    "a model with a load delay: REC-INFLIGHT (32 + the GPR an instruction
     puts a value in flight to, r0 too; 0 none) and REC-WRITES-GPR (the GPR
     it writes, its own load's included, 0 none); in another model both are
     0"
    (let ((rts nil) (ws nil))
      (when (mips-load-delay (rec-mips-isa))
        (dolist (i (isa-insn-list (rec-mips-isa)))
          (let ((rt (mips-inflight-rt i)) (w (mips-gpr-written i)))
            (when rt (push `(,(insn-index i) (+ 32 ,rt)) rts))
            (unless (eql w 0) (push `(,(insn-index i) ,w) ws)))))
      `((defun rec-inflight (insn)
          (declare (type u32 insn) (ignorable insn))
          (case (rec-mips-decode insn) ,@(nreverse rts) (t 0)))
        (defun rec-writes-gpr (insn)
          (declare (type u32 insn) (ignorable insn))
          (case (rec-mips-decode insn) ,@(nreverse ws) (t 0))))))

  ;; The direct guest stack (below, "The direct guest stack"): what each instruction does to and through the
  ;; guest's stack pointer, read from its semantics. Made only in a build whose map holds the stack pointer's host
  ;; address (regmap.lisp, :stack-host): elsewhere nothing of it exists.
  (defun mips-unwrap (x)
    (loop while (and (consp x) (eq (car x) 'wrap) (member (second x) '(32 64))) do (setq x (third x)))
    x)

  (defun mips-base-static (e)
    "(field . static) when E is (+ (:reg field) static) under wraps of 32 or 64 bits, else nil"
    (let ((x (mips-unwrap e)))
      (and (consp x) (eq (car x) '+) (= (length x) 3)
           (consp (second x)) (eq (car (second x)) :reg) (symbolp (second (second x)))
           (isel::static-p (third x))
           (cons (second (second x)) (third x)))))

  (defun mips-bus-access (insn)
    "(:n bits :va VA :store-p T-or-nil :value X) of INSN's one access of the machine's bus (*MIPS-BUS*'s READn or
     WRITEn: VA its address, X a store's data lines), in the guest's terms; nil for none or several"
    (let ((found nil))
      (labels ((walk (e)
                 (when (and (consp e) (not (eq (car e) 'quote)))
                   (if (and (symbolp (car e)) isa.mips::*mips-bus*)
                       (let ((n (symbol-name (car e))) (p (format nil "~A-" (symbol-name isa.mips::*mips-bus*))))
                         (loop for (kind . bits) in '(("READ" . 8) ("READ" . 16) ("READ" . 32) ("WRITE" . 8)
                                                      ("WRITE" . 16) ("WRITE" . 32))
                               when (string= n (format nil "~A~A~D" p kind bits))
                                 do (pushnew (list :n bits :va (second e) :store-p (string= kind "WRITE")
                                                   :value (third e))
                                             found :test #'equal))
                         (mapc #'walk (cdr e)))
                       (mapc #'walk e)))))
        (dolist (w (mips-writes insn)) (walk (cdr w))))
      (and found (null (cdr found)) (first found))))

  (defun stack-defs ()
    "REC-GPR-DEST (the GPR an instruction writes or puts in flight, 0 none, 255 more than one), REC-ADD-BASE and
     REC-ADD-OFF (an instruction whose one result is a register plus a static value: the register's field, 255
     for another, and the value), REC-ACC-BASE, REC-ACC-OFF and REC-ACC-BITS (an access of the bus at a register
     plus a static offset: the base's field, 255 for another, the offset and the bits) and REC-ACC-SRC (a store's
     data register's field, 255 for a load or another)"
    (let ((dests nil) (abase nil) (aoff nil) (bases nil) (offs nil) (bits nil) (srcs nil))
      (dolist (i (isa-insn-list (rec-mips-isa)))
        ;; a field's width bound: an offset of fields is static (isel's STATIC-P)
        (let* ((isel::*field-widths* (isel:mips-field-widths i))
               (k (insn-index i))
               (d (let ((ws (isa.mips::mips-body-gpr-writes (isa.mips::mips-expand-own (insn-body i) (insn-isa i)))))
                   (cond ((null ws) 0) ((cdr ws) 255) (t (mips-field-code (car ws) i))))))
          (unless (eql d 0) (push `(,k ,d) dests))
          (multiple-value-bind (dest e traps ok) (isel::mips-guest-raw i)
            (let ((bs (and ok dest (null traps) (mips-base-static e))))
              (when bs
                (push `(,k ,(mips-field-code (car bs) i)) abase)
                (push `(,k ,(mips-static-code (cdr bs) i)) aoff))))
          (let* ((acc (mips-bus-access i)) (bs (and acc (mips-base-static (getf acc :va)))))
            (when bs
              (push `(,k ,(mips-field-code (car bs) i)) bases)
              (push `(,k ,(mips-static-code (cdr bs) i)) offs)
              (push `(,k ,(getf acc :n)) bits)
              (when (getf acc :store-p)
                ;; the data lines carry one register (SB and SH drive it on the address's lanes, which the
                ;; machine's bus takes back: its low bits are what memory gets)
                (let ((regs nil))
                  (labels ((walk (e) (cond ((and (consp e) (eq (car e) :reg) (symbolp (second e)))
                                            (pushnew (second e) regs))
                                           ((consp e) (mapc #'walk e)))))
                    (walk (getf acc :value)))
                  (setq regs (remove (car bs) regs))
                  (when (= (length regs) 1)
                    (push `(,k ,(mips-field-code (first regs) i)) srcs))))))))
      (flet ((fn (name cases default)
               `(defun ,name (insn)
                  (declare (type u32 insn) (ignorable insn))
                  (wrap 32 (case (rec-mips-decode insn) ,@(nreverse cases) (t ,default))))))
        (list (fn 'rec-gpr-dest dests 0)
              (fn 'rec-add-base abase 255) (fn 'rec-add-off aoff 0)
              (fn 'rec-acc-base bases 255) (fn 'rec-acc-off offs 0) (fn 'rec-acc-bits bits 0)
              (fn 'rec-acc-src srcs 255)))))

  (defun mips-reg-jump-info (insn)
    "for a jump taken always whose target is a GPR's low 32 bits as they are, (wrap 32 (:reg F)) (JR, JALR:
     guest-mips.lisp, MIPS-JUMP-TARGET), and which writes nothing else but GPR links of static values: (:reg F
     :links ((field-or-number . value) ...)); nil for any other instruction"
    (let ((e (isel::mips-jump-target insn)))
      (when (and (consp e) (eq (car e) 'wrap) (eql (second e) 32) (consp (third e)) (eq (car (third e)) :reg)
                 (symbolp (second (third e))))
        (let ((links nil) (ok t))
          (labels ((reads-reg-p (x) (cond ((atom x) nil) ((eq (car x) :reg) t) (t (some #'reads-reg-p x)))))
            (dolist (x (isel::mips-writes insn))
              (let ((k (car x)) (v (cdr x)))
                (cond ((member (isel::mips-place-name k) (mips-control-names (insn-isa insn) '(:taken :nnpc)) :test #'equal))
                      ((and (consp k) (eq (car k) :effect)
                            (member (symbol-name (second k)) (mips-control-names (insn-isa insn) '(:npc :pc)) :test #'string=)))
                      ((and (consp k) (eq (car k) :reg) (not (reads-reg-p v))) (push (cons (second k) v) links))
                      (t (setq ok nil))))))
          (and ok (list :reg (second (third e)) :links links))))))

  (defun branch-defs (isa prefix key mask &optional (hand (isel:mips-rec-host-p key isa)))
    "the branches a block holds (guest-mips.lisp, MIPS-BRANCH-INFO) of the
     model whose ISA is ISA, PREFIX's: P-BRANCH-KIND (0 none, 1 a condition
     with a plan, 2 always; + 4 likely; + 8 the target a GPR's, a register
     jump: MIPS-REG-JUMP-INFO, where the model's pc is 32 bits and its code
     addresses do not wrap), P-BRANCH-COND (the condition's plan,
     into nnpc), P-BRANCH-TARGET (the target, from the branch's own address
     PC; cut to MASK where the model's code addresses wrap: the RSP's),
     P-BRANCH-REG (a register jump's GPR, 255 for none),
     P-BRANCH-LINK-REG and P-BRANCH-LINK (a link's register, 255 for none,
     and its value)"
    (let* ((variants (and hand (isel:mips-rec-branch-variants key isa))) (decode (mips-decoder isa))
           (auto (mips-auto-rows isa key))
           (pc64 (model-has-all (isa-model isa) '(:pc64)))
           (defs nil) (kinds nil) (conds nil) (targets nil) (lregs nil) (lvals nil) (bregs nil))
      (dolist (i (isa-insn-list isa))
        (let ((info (mips-branch-info i)) (k (insn-index i))
              (rj (and (not pc64) (not mask) (mips-reg-jump-info i))))
          (when (and rj (not info))
            (push `(,k 10) kinds)
            (push `(,k ,(mips-static-code (getf rj :reg) i)) bregs)
            (dolist (l (getf rj :links))
              (when (cdr (getf rj :links)) (error "~A: more than one link" (insn-name i)))
              (push `(,k ,(mips-static-code (car l) i)) lregs)
              (push `(,k ,(mips-static-code (cdr l) i)) lvals)))
          (when info
            (let* ((always (eq (getf info :cond) t))
                   ;; the auto pair's condition first (MIPS-AUTO-BRANCH-VARIANTS), else the hand pair's
                   (vs (or (let* ((r (assoc (insn-name i) auto)) (a (and r (mips-auto-branch-variants r isa))))
                             (and a (some #'variant-fits-p a) a))
                           (second (assoc (insn-name i) variants))))
                   (fits (and vs (some #'variant-fits-p vs))))
              (when (or always fits)
                (unless always
                  (let ((fn (mips-rec-name prefix "BRANCH-COND/" (symbol-name (insn-name i)))))
                    (push (gen-emitter fn i vs) defs)
                    (push `(,k (,fn insn emit)) conds)))
                (push `(,k ,(+ (if always 2 1) (if (getf info :likely) 4 0))) kinds)
                (push `(,k ,(mips-static-code (getf info :target) i)) targets)
                (when (getf info :links)
                  (when (cdr (getf info :links)) (error "~A: more than one link" (insn-name i)))
                  (let ((l (first (getf info :links))))
                    (push `(,k ,(mips-static-code (car l) i)) lregs)
                    (push `(,k ,(mips-static-code (cdr l) i)) lvals))))))))
      `(,@(nreverse defs)
        (defun ,(mips-rec-name prefix "BRANCH-KIND") (insn)
          (declare (type u32 insn))
          (case (,decode insn) ,@(nreverse kinds) (t 0)))
        (defun ,(mips-rec-name prefix "BRANCH-COND") (insn emit)
          (declare (type u32 insn))
          (case (,decode insn) ,@(nreverse conds) (t nil)))
        (defun ,(mips-rec-name prefix "BRANCH-TARGET") (insn pc)
          (declare (type u32 insn pc) (ignorable pc))
          (let ((npc (wrap 32 (+ pc 4))))
            (declare (type u32 npc) (ignorable npc))
            ,(let ((x `(case (,decode insn) ,@(nreverse targets) (t 0))))
               (if mask `(logand ,x ,mask) `(wrap 64 ,x)))))
        (defun ,(mips-rec-name prefix "BRANCH-REG") (insn)
          (declare (type u32 insn))
          (case (,decode insn) ,@(nreverse bregs) (t 255)))
        (defun ,(mips-rec-name prefix "BRANCH-LINK-REG") (insn)
          (declare (type u32 insn))
          (case (,decode insn) ,@(nreverse lregs) (t 255)))
        (defun ,(mips-rec-name prefix "BRANCH-LINK") (insn pc)
          (declare (type u32 insn pc) (ignorable pc))
          (let ((npc (wrap 32 (+ pc 4))))
            (declare (type u32 npc) (ignorable npc))
            (wrap 64 (case (,decode insn) ,@(nreverse lvals) (t 0))))))))

  (defun window-defs (isa prefix key)
    "the loads and stores a block runs natively in a window (the RSP's DMEM:
     src/isel/guest-mips.lisp, \"Windows\"), PREFIX's: P-WINDOW-BITS (the
     access's bits, 0 none), P-WINDOW-STORE-P, P-WINDOW-ADDR (the offset's
     plans, into (:keep 0)) and P-WINDOW-VALUE (a load's value plans, the
     loaded bits as (:reg +LOADED-REG+), or a store's register's, into (:keep 1)),
     P-WINDOW-NAMES"
    (let ((defs nil) (bits nil) (stores nil) (addrs nil) (values nil) (names nil) (decode (mips-decoder isa)))
      (dolist (row (isel:mips-rec-window-variants key isa))
        (destructuring-bind (name kind n avs vvs) row
          (when (and (some #'variant-fits-p avs) (some #'variant-fits-p vvs))
            (let* ((i (find-insn isa name)) (k (insn-index i))
                   (fa (mips-rec-name prefix "WINDOW-ADDR/" (symbol-name name)))
                   (fv (mips-rec-name prefix "WINDOW-VALUE/" (symbol-name name))))
              (push (gen-emitter fa i avs) defs)
              (push (gen-emitter fv i vvs) defs)
              (push `(,k ,n) bits)
              (when (eq kind :store) (push k stores))
              (push `(,k (,fa insn emit)) addrs)
              (push `(,k (,fv insn emit)) values)
              (push (string-downcase (symbol-name name)) names)))))
      `(,@(nreverse defs)
        (defun ,(mips-rec-name prefix "WINDOW-BITS") (insn)
          (declare (type u32 insn))
          (case (,decode insn) ,@(nreverse bits) (t 0)))
        (defun ,(mips-rec-name prefix "WINDOW-STORE-P") (insn)
          (declare (type u32 insn))
          (case (,decode insn) (,stores t) (t nil)))
        (defun ,(mips-rec-name prefix "WINDOW-ADDR") (insn emit)
          (declare (type u32 insn))
          (case (,decode insn) ,@(nreverse addrs) (t nil)))
        (defun ,(mips-rec-name prefix "WINDOW-VALUE") (insn emit)
          (declare (type u32 insn))
          (case (,decode insn) ,@(nreverse values) (t nil)))
        (eval-when (:compile-toplevel :load-toplevel :execute)
          (defun ,(mips-rec-name prefix "WINDOW-NAMES") () ',(reverse names)))))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun mips-timing-step-p (isa insn)
    "does INSN have R3000A multiplier/GTE timing (timing3k.lisp) that PS1's step charges?"
    (when (eq (isa-model isa) 'isa.mips::r3000a)
      (let ((w (insn-mask insn))
            (rh (find-symbol "R3K-READS-HILO" :isa.mips))
            (mc (find-symbol "R3K-MULDIV-CYCLES" :isa.mips))
            (wg (find-symbol "R3K-WAITS-GTE" :isa.mips)))
        (or (and rh (fboundp rh) (/= (funcall rh w) 0))
            (and mc (fboundp mc) (/= (funcall mc w 0) 0))
            (and wg (fboundp wg) (/= (funcall wg w) 0))))))

  (defun mips-emitter-rows (isa key access)
    "(name variants traps) of each instruction of ISA with a native emitter: the auto pair's variants
     (MIPS-AUTO-NATIVE-VARIANTS, their trap conditions a (:trap) write of their own, so no TRAPS) where the
     build has an auto pair onto KEY and the CPU's accesses are the machine's (ACCESS :memory), else the hand
     pair's (MIPS-REC-VARIANTS) when declared; with ACCESS :plans, the auto pair's plans alone (stores included).
     Under :memory, a load, a store or a branch the block's glue runs is never the auto pair's"
    (when (eq access :plans)
      (return-from mips-emitter-rows
        (loop for r in (mips-auto-rows isa key)
              for i = (find-insn isa (first r))
              for vs = (and (not (mips-branch-info i))
                            (not (mips-timing-step-p isa i))
                            (mips-auto-native-variants r t isa))
              when (and vs (some #'variant-fits-p vs))
                collect (list (first r) vs nil))))
    (let ((auto nil)
          (hand (isel:mips-rec-host-p key isa)))
      (when (eq access :memory)
        (dolist (r (mips-auto-rows isa key))
          (let* ((i (find-insn isa (first r)))
                 (vs (and (not (isel:mips-load-info i)) (not (isel:mips-store-info i)) (not (mips-branch-info i))
                          (not (mips-timing-step-p isa i))
                          (mips-auto-native-variants r nil isa))))
            (when (and vs (some #'variant-fits-p vs))
              (push (list (first r) vs nil) auto)))))
      (if hand
          (append (remove-if (lambda (x) (assoc (first x) auto)) (isel:mips-rec-variants key isa))
                  (nreverse auto))
          (nreverse auto)))))

;; The emitters of a guest of the model whose ISA is ISA (the build's CPU
;; when absent) from its pair KEY's plans (the host's), named from PREFIX
;; (rec when absent: block.lisp's hooks): P-NATIVE (an instruction with one
;; GPR result), P-OUTSIDE-P (one no block holds), the branches
;; (BRANCH-DEFS, the targets cut to MASK) and its accesses: ACCESS :memory
;; (when absent) the machine's CPU's loads, its load delay and block.lisp's
;; hooks; :window the RSP's DMEM (WINDOW-DEFS); :plans the auto pair's
;; plans alone, with no hand pair, its loads and stores among the native
;; emitters (MIPS-EMITTER-ROWS); P-COVERED-NAMES
(defmacro define-mips-emitters (&key (isa '(rec-mips-isa)) (prefix 'rec) (key '(rec-mips-isel-host)) mask
                                     (access :memory))
  (let* ((defs nil) (cases nil) (names nil) (outside nil) (twoways nil) (isa (eval isa)) (key (eval key))
         (hand (and (not (eq access :plans)) (isel:mips-rec-host-p key isa))))
    (dolist (i (isa-insn-list isa))
      (when (mips-outside-p i) (push (insn-index i) outside)))
    (dolist (x (mips-emitter-rows isa key access))
      (destructuring-bind (name variants traps) x
        ;; a trap condition is the interpreter's (no plan tests one yet)
        (when (and variants (null traps) (some #'variant-fits-p variants))
          (let ((insn (find-insn isa name))
                (fn (mips-rec-name prefix "NATIVE/" (symbol-name name))))
            (unless (member (insn-index insn) outside)
              (push (gen-emitter fn insn variants) defs)
              (push `(,(insn-index insn) (,fn insn emit)) cases)
              ;; a way through the interpreter besides its native code (a trap condition, isel's (:trap))
              (when (some (lambda (v) (find :trap (third v) :key #'caar)) variants)
                (push (insn-index insn) twoways))
              ;; covered by the tiles, not only in its r0 form (isel's MIPS-R0-NOOP)
              (when (some #'third variants) (push name names)))))))
    ;; an instruction whose description writes nothing and has no trap condition (SYNC, PREF, the R5900's
    ;; CACHE) changes no state: native with no code, where a call of the interpreter would run nothing
    (dolist (i (isa-insn-list isa))
      (unless (or (member (insn-index i) outside) (assoc (insn-index i) cases))
        (let ((wt (ignore-errors (cons :ok (multiple-value-list (isel::mips-writes i))))))
          (when (and wt (null (second wt)) (null (third wt)))
            (push `(,(insn-index i) t) cases)))))
    `(progn
       ,@(nreverse defs)
       (defun ,(mips-rec-name prefix "NATIVE") (insn emit)
         "INSN's native emitter (EMIT: write its code, else count its
          registers) -> t, or nil: no plan or a guard fails"
         (declare (type u32 insn))
         (case (,(mips-decoder isa) insn)
           ,@(sort cases #'< :key #'car)
           (t nil)))
       (defun ,(mips-rec-name prefix "OUTSIDE-P") (insn)
         (declare (type u32 insn))
         (case (,(mips-decoder isa) insn) (,outside t) (t nil)))
       (defun ,(mips-rec-name prefix "TWO-WAYS-P") (insn)
         "has INSN's native code a way through the interpreter (a trap condition's: REC-TRAP-JOIN)? Such an
          instruction is not native in a delay slot, whose interpreter's way needs the slot's state"
         (declare (type u32 insn))
         (case (,(mips-decoder isa) insn) (,twoways t) (t nil)))
       ,@(branch-defs isa prefix key mask hand)
       ,@(ecase access
           (:memory `(,@(vaddr-defs)
                      ,@(load-defs)
                      ,@(store-defs)
                      ,@(delay-defs)
                      ,@(and (regmap-opt :stack-host) (stack-defs))
                      ;; a machine may end blocks at a word of its own (the N64's libultra sites: n64.lisp)
                      (declaim (notinline rec-ends-block-p))
                      (defun rec-ends-block-p (insn) (declare (type u32 insn) (ignore insn)) nil)
                      (defun rec-hook-p (insn) (declare (type u32 insn) (ignore insn)) nil)))
           (:window (window-defs isa prefix key))
           (:plans nil))
       (eval-when (:compile-toplevel :load-toplevel :execute)
         (defun ,(mips-rec-name prefix "COVERED-NAMES") () ',(reverse names))))))

(define-mips-emitters)

;;; ---- the block's known values ---------------------------------------------------------------------
;;; A forward fold over a block's instructions as the first pass reads them: which GPRs hold a value
;;; known at translation time, and that value. It is the description's: each instruction with one GPR
;;; result, no trap and no other state read (isel's MIPS-GUEST-RAW, its symexec) computes its result
;;; from its fields and the GPRs it names, so where those are known its result is (the expression
;;; evaluated, as the interpreter would); any other instruction makes the GPRs its symexec writes
;;; unknown (a load's rt, a link's r31), every one when a write is not a named GPR. r0 is 0. No
;;; instruction sequence is recognised: what a call site's arguments are (REC-CALL-SITE-PLAN, below)
;;; comes from this fold alone.

(declaim (type (simple-array u64 (32)) *rec-kv*) (type u32 *rec-kn*))
(defparameter *rec-kv* (make-array 32 :element-type '(unsigned-byte 64) :initial-element 0)
  "the known values of the GPRs (*REC-KN*'s bits)")
(defparameter *rec-kn* 1 "a bit for each GPR whose value is known at this point of the block")

(defmacro define-mips-fold (&key (isa '(rec-mips-isa)) (prefix 'rec))
  (let ((isa (eval isa)) (cases nil) (jumps nil))
    ;; the jumps taken always: their target from the known GPRs (REC-FOLD-JUMP)
    (dolist (i (isa-insn-list isa))
      (let ((e (isel::mips-jump-target i)))
        (when e
          (let ((regs nil)
                (fields (mapcar (lambda (f) `(,(first f) (ldb (byte ,(third f) ,(second f)) insn))) (insn-fields i))))
            (labels ((sub (x) (cond ((and (consp x) (eq (car x) :reg)) (pushnew (second x) regs) `(aref *rec-kv* ,(second x)))
                                    ((equal x '(isa.mips:mips-pc cpu)) 'pc)
                                    ((equal x '(isa.mips:mips-npc cpu)) 'npc)
                                    ((consp x) (cons (sub (car x)) (sub (cdr x))))
                                    (t x))))
              (let ((v (sub e)))
                (push `(,(insn-index i)
                        (let ,fields
                          (declare (ignorable ,@(mapcar #'first fields)))
                          (if (and ,@(mapcar (lambda (r) `(logbitp ,r *rec-kn*)) regs)) (wrap 32 ,v) +rec-no-jump+)))
                      jumps)))))))
    (dolist (i (isa-insn-list isa))
      (let ((fields (mapcar (lambda (f) `(,(first f) (ldb (byte ,(third f) ,(second f)) insn))) (insn-fields i))))
        (multiple-value-bind (dest e traps ok) (isel::mips-guest-raw i)
          (if (and ok dest (null traps) (not (isel::mips-inflight-p i)) (consp e))
              (let ((regs nil))
                (labels ((sub (x) (cond ((and (consp x) (eq (car x) :reg)) (pushnew (second x) regs) `(aref *rec-kv* ,(second x)))
                                        ((consp x) (cons (sub (car x)) (sub (cdr x))))
                                        (t x))))
                  (let ((v (sub e)))
                    (push `(,(insn-index i)
                            (let ,fields
                              (declare (ignorable ,@(mapcar #'first fields)))
                              (if (and ,@(mapcar (lambda (r) `(logbitp ,r *rec-kn*)) regs))
                                  (progn (setf (aref *rec-kv* ,dest) (wrap 64 ,v))
                                         (setq *rec-kn* (logior *rec-kn* (ash 1 ,dest))))
                                  (setq *rec-kn* (logand *rec-kn* (lognot (ash 1 ,dest)))))))
                          cases))))
              ;; the GPRs it writes, unknown after it
              (let* ((w (ignore-errors (isel::mips-writes i)))
                     (gprs (remove-duplicates
                            (loop for (key) in w
                                  when (and (consp key) (eq (car key) :reg)) collect (second key))))
                     (all (or (null w) (some (lambda (x) (eq (car x) :unknown)) w))))
                (cond (all (push `(,(insn-index i) (setq *rec-kn* 1)) cases))
                      (gprs (push `(,(insn-index i)
                                    (let ,fields
                                      (declare (ignorable ,@(mapcar #'first fields)))
                                      ,@(mapcar (lambda (g) `(setq *rec-kn* (logand *rec-kn* (lognot (ash 1 ,g))))) gprs)))
                                  cases))))))))
    `(progn
     (defun ,(mips-rec-name prefix "FOLD-JUMP") (insn pc)
       "the target of INSN at PC, a jump taken always, where the fold knows the GPRs it reads; +REC-NO-JUMP+ else"
       (declare (type u32 insn pc) (ignorable pc))
       (let ((npc (wrap 32 (+ pc 4))))
         (declare (type u32 npc) (ignorable npc))
         (the u64 (case (,(mips-decoder isa) insn) ,@(sort jumps #'< :key #'car) (t +rec-no-jump+)))))
     (defun ,(mips-rec-name prefix "FOLD") (insn)
       "the known GPRs after INSN (above)"
       (declare (type u32 insn))
       (case (,(mips-decoder isa) insn)
         ,@(sort cases #'< :key #'car)
         (t (setq *rec-kn* 1)))
       ;; r0
       (setf (aref *rec-kv* 0) 0)
       (setq *rec-kn* (logior *rec-kn* 1))
       nil))))

(defconstant +rec-no-jump+ #xFFFFFFFFFFFFFFFF "REC-FOLD-JUMP's word for a target not known")

(define-mips-fold)

;;; A call site's specialised form. The block's branch, a JAL (or any branch that links r31) whose
;;; target is static and whose delay slot is native, at a function the machine knows a plan of
;;; (REC-CALL-SITE-PLAN: the N64's libultra, src/sys/n64/libultra.lisp; its :inline clause, the
;;; hook grammar's): where the fold knows the size the plan needs, the block emits the plan in host
;;; code after the slot (with its guards; where one fails, the call) and goes on past the slot, the
;;; link written as the call would (REC-EMIT-CALL-PLAN, the host's). A size not known: the call.
(declaim (type u64 *rec-call-plan* *rec-call-n* *rec-call-plans*) (type u32 *rec-cnt-br-pc* *rec-cnt-br-insn*)
         (type u8 *rec-cnt-slot-native* *rec-cnt-state*))
(defparameter *rec-call-plan* 0 "the plan the block emits at its call (REC-CALL-SITE-PLAN's word), 0 none")
(defparameter *rec-call-n* 0 "its size, known")
(defparameter *rec-call-plans* 0 "call sites translated with their plan")
(defparameter *rec-cnt-br-pc* 0)
(defparameter *rec-cnt-br-insn* 0)
(defparameter *rec-cnt-slot-native* 0)
(defparameter *rec-cnt-state* 0 "the first pass: 0 before the block's branch, 1 its slot next, 2 after")

;; the machine's: the plan word of the function at TARGET (0 none); none by default
(declaim (notinline rec-call-site-plan))
(defun rec-call-site-plan (target) (declare (type u32 target) (ignore target)) 0)

(defconstant +rec-call-max+ 4096 "the largest size a call's plan takes")

;; the host's (the machine's memory map): the plan PLAN of size N in host code, the call's state left as
;; past it, RA the address past the slot; where a guard fails, the call's (nnpc 1); none by default
(declaim (notinline rec-emit-call-plan))
(defun rec-emit-call-plan (plan n ra) (declare (type u64 plan n) (type u32 ra) (ignore plan n ra)) nil)

(defun rec-call-decide ()
  "after the first pass: the plan of the block's call, when it has one and the fold knows its size"
  (setq *rec-call-plan* 0 *rec-call-n* 0)
  (when (and (= *rec-cnt-state* 2) (= *rec-cnt-slot-native* 1) (= (rec-branch-link-reg *rec-cnt-br-insn*) 31)
             (= (logand (rec-branch-kind *rec-cnt-br-insn*) 11) 2))
    (let* ((target (wrap 32 (rec-branch-target *rec-cnt-br-insn* *rec-cnt-br-pc*)))
           (plan (rec-call-site-plan target)))
      (declare (type u32 target) (type u64 plan))
      (unless (= plan 0)
        (let ((nreg (ldb (byte 8 24) plan)))
          (when (and (logbitp nreg *rec-kn*) (<= (aref *rec-kv* nreg) +rec-call-max+) (> (aref *rec-kv* nreg) 0)
                     ;; the plan's registers not the link's, nor in flight
                     (/= (ldb (byte 8 8) plan) 31) (/= (ldb (byte 8 16) plan) 31))
            (setq *rec-call-plan* plan *rec-call-n* (aref *rec-kv* nreg)
                  *rec-call-plans* (+ *rec-call-plans* 1)))))))
  nil)


;;; Syscall-like hooks (src/core/hook.lisp, "Addresses"; docs/rec.md, "Solver strategies"): the
;;; machine's declarations name entries, each an address and a selector register (the PS1 BIOS's
;;; A0h/B0h/C0h and t1). A block whose jump (taken always) goes to an entry, its target known to the
;;; fold (a J's, or a JR's register), and whose selector the fold knows after the jump's slot (the
;;; number loaded before the jump or in its slot) binds the call to the one hook (entry, number) with
;;; no dispatch on the selector at run time; a selector not known: the entry's dispatch. The entries
;;; come from the build's ABI's declarations (HOOK-SYSCALL-ENTRIES), loaded before this file; none,
;;; none bound. Counted here; the bound call's host code is the next step (docs/todo.md).
(defmacro define-rec-syscalls ()
  (let* ((abi (abi-of-build))
         (es (and abi (hook-syscall-entries (intern (symbol-name abi) :keyword)))))
    `(progn
       (defun rec-syscall-any () "1 when the build declares a syscall-like entry" ,(if es 1 0))
       (defun rec-syscall-entry (target)
         "the index of the syscall-like entry at TARGET, 255 for none"
         (declare (type u64 target))
         (cond ,@(loop for (at nil) in es for i from 0 collect `((= target ,(wrap 32 at)) ,i)) (t 255)))
       (defun rec-syscall-reg (i)
         (declare (type u32 i) (ignorable i))
         (case i ,@(loop for (nil reg) in es for i from 0 collect `(,i ,(abi-reg-number abi reg))) (t 0)))
       (defun rec-syscall-mask (i)
         (declare (type u32 i) (ignorable i))
         (case i ,@(loop for (nil nil m) in es for i from 0 collect `(,i ,(wrap 32 m))) (t 0))))))

(define-rec-syscalls)

(declaim (type u64 *rec-sys-bound* *rec-sys-dispatched* *rec-sys-value*) (type u32 *rec-sys-entry* *rec-sys-state*))
(defparameter *rec-sys-bound* 0 "syscall-like call sites whose selector was known: bound to their hook")
(defparameter *rec-sys-dispatched* 0 "those whose selector was not: the entry's dispatch")
(defparameter *rec-sys-entry* 255 "the block's jump's entry (REC-SYSCALL-ENTRY), 255 none")
(defparameter *rec-sys-state* 0 "0 no jump to an entry yet, 1 its slot next, 2 judged")
(defparameter *rec-sys-value* 0 "the selector's value at the last bound site")

(defun rec-syscall-judge ()
  "the block's syscall-like site: bound where the fold knows the selector"
  (let ((r (rec-syscall-reg *rec-sys-entry*)))
    (if (logbitp r *rec-kn*)
        (setq *rec-sys-bound* (+ *rec-sys-bound* 1)
              *rec-sys-value* (logand (aref *rec-kv* r) (rec-syscall-mask *rec-sys-entry*)))
        (setq *rec-sys-dispatched* (+ *rec-sys-dispatched* 1)))
    (setq *rec-sys-state* 2))
  nil)

(defun rec-syscall-before (insn pc)
  "before the fold takes INSN at PC (the first pass): a jump to an entry starts the site, its slot judges it"
  (declare (type u32 insn pc))
  (cond ((= *rec-sys-state* 1) (setq *rec-sys-state* 3))
        ((= *rec-sys-state* 0)
         (let ((e (rec-syscall-entry (rec-fold-jump insn pc))))
           (unless (= e 255) (setq *rec-sys-entry* e *rec-sys-state* 1)))))
  nil)

(defun rec-syscall-after ()
  "after the fold took an instruction: the slot's done, the site judged"
  (when (= *rec-sys-state* 3) (rec-syscall-judge))
  nil)

(defun rec-syscall-end (n)
  "the block of N instructions ends: a site whose slot is not in it is judged by what the fold knows; a
   block that ends before a jump it does not hold (a register jump: the interpreter's) has the jump and its
   slot folded after it, as they run next"
  (declare (type u32 n))
  (cond ((= *rec-sys-state* 1) (rec-syscall-judge))
        ((and (= *rec-sys-state* 0) (> n 0) (= (rec-syscall-any) 1))
         (let* ((pc (wrap 32 (+ *rec-insn-pc* (rec-insn-bytes (rec-fetch *rec-insn-pc*)))))
                (insn (rec-fetch pc))
                (e (rec-syscall-entry (rec-fold-jump insn pc))))
           (declare (type u32 pc insn) (type u8 e))
           (unless (= e 255)
             (setq *rec-sys-entry* e)
             (rec-fold insn)
             (rec-fold (rec-fetch (wrap 32 (+ pc (rec-insn-bytes insn)))))
             (rec-syscall-judge)))))
  nil)

(defun rec-syscall-summary ()
  "the syscall-like call sites' counts, for a machine summary (nothing when the build declares no entry)"
  (when (> (+ *rec-sys-bound* *rec-sys-dispatched*) 0)
    (host-write-string "; syscall-like sites: ") (host-write-udec *rec-sys-bound*)
    (host-write-string " bound statically, ") (host-write-udec *rec-sys-dispatched*)
    (host-write-string " dispatched"))
  nil)

;;; ---- the state --------------------------------------------------------------------------------

;; a guest GPR's offset: on IA-32, whose map holds a register as two halves
;; (:gprs 64), G 32-63 is the high word of register G - 32's slot (the low
;; word first: the state is the host's order); on x86-64 G is below 32 (the
;; R3000A's 32 bits are its slot's low word)
(defun rec-gpr-off (g)
  "the offset of guest GPR (or GPR half) G in the state"
  (declare (type u16 g))
  (if (< g 32)
      (+ (slot-offset isa.mips::mips isa.mips::gpr) (* 8 g))
      (+ (slot-offset isa.mips::mips isa.mips::gpr) (* 8 (- g 32)) 4)))
(defun rec-fpr-off (f) (declare (type u8 f)) (+ (slot-offset isa.mips::mips isa.mips::gpr) (* 8 f)))
(defmacro define-mips-control-offsets ()
  (let* ((c (find-control 'isa.mips::mips)) (ld (getf c :load-delay)))
    `(progn
       (defun rec-pc-off () ,(mips-control-off (getf c :pc)))
       (defun rec-npc-off () ,(mips-control-off (getf c :npc)))
       (defun rec-nnpc-off () ,(mips-control-off (getf c :nnpc)))
       (defun rec-ldv-off () ,(mips-control-off (getf ld :value)))
       (defun rec-ldr-off () ,(mips-control-off (getf ld :reg) t))
       (defun rec-lfv-off () ,(mips-control-off (getf ld :copy))))))

(define-mips-control-offsets)

;; the state slots a plan writes: nnpc, where a block keeps its branch's
;; condition; ldv, a load's value in flight (the R3000A's); and a register of
;; a file of one (DEFREGS: HI, LO), whole or as a host word of it: the auto
;; pair's plans (isel's autopair.lisp) hold a register wider than the host's
;; as host words, isel's WIDE-HI-NAME naming the upper ones (HI-HI, the bits
;; 32 to 63 on IA-32), each in its own place of the state's word (the host's
;; byte order: limb k at k host words past the register)
(defmacro rec-state-off (slot)
  (let ((place (mips-plan-place slot)))
    (if place
        (mips-control-off place)
        (multiple-value-bind (f k) (mips-slot-limb slot)
          (unless f (error "No MIPS plan place ~S: no control place, no register of a file of one" slot))
          `(+ (slot-offset isa.mips::mips ,(state-slot 'isa.mips::mips (rf-slot f)))
              ,(* k (floor (mips-limb-bits) 8)))))))
(defmacro rec-state-width (slot)
  (let ((c (find-control 'isa.mips::mips)) (place (mips-plan-place slot)))
    (cond ((equal place (getf c :nnpc)) (getf c :addr-width))
          (place 64)
          ;; a register's place a host register holds: a host word of it at most
          (t (multiple-value-bind (f k) (mips-slot-limb slot)
               (unless f (error "No MIPS plan place ~S" slot))
               (if (> k 0)
                   (mips-limb-bits)
                   (min (rf-unit-bits 'isa.mips::mips f) (mips-limb-bits))))))))

;; a register of a file of the state, isel's (:rf FILE n) (the R5900's gprhi, a GPR's high 64 bits, which a
;; multimedia instruction's plans read and write): its offset, N an expression of the fields, and its bits, from
;; DEFREGS (as guest.lisp's REC-GUEST-SLOTS gives them)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun rec-mips-file (file)
    (or (find (symbol-name file) (find-regs 'isa.mips::mips) :key (lambda (r) (symbol-name (rf-name r))) :test #'string=)
        (error "the MIPS state has no register file ~S (DEFREGS)" file))))
(defmacro rec-file-off (file n)
  (let ((f (rec-mips-file file)))
    `(+ (slot-offset isa.mips::mips ,(state-slot 'isa.mips::mips (rf-slot f))) (* ,(floor (rf-width f) 8) ,n))))
(defmacro rec-file-width (file) (rf-width (rec-mips-file file)))

;; the translator's hooks (block.lisp): every instruction is a word, one
;; mode (the key is the address), no static state
(defun rec-insn-bytes (insn) (declare (type u32 insn) (ignore insn)) 4)
(defun rec-insn-done (insn fallback) (declare (type u32 insn) (type u8 fallback) (ignore insn fallback)) nil)
(defun rec-block-end-sync (at) (declare (type u64 at) (ignore at)) (rec-materialize-stage) nil)
(defun rec-block-counted (n)
  (declare (type u32 n))
  (when (and (/= *rec-ld* 0) (= *rec-ld-loc* 1)) (incf *rec-stage-uses*))
  (rec-call-decide)
  (rec-syscall-end n)
  n)

;;; ---- the load delay ---------------------------------------------------------------------------------

(declaim (type u8 *rec-ld* *rec-ld-loc*) (type u64 *rec-load-mask*))
(defparameter *rec-ld* 0
  "32 + the non-zero GPR the instruction just translated put a value in flight to, 0 when none (REC-INFLIGHT)")
(defparameter *rec-ld-loc* 0
  "where *REC-LD* currently lives: 0 none, 1 solver-placed block stage, 2 guest state (ldr/ldv)")
(defparameter *rec-load-mask* 0
  "the instructions of the block being written that are loads with a native way (bit i: the i-th): a machine
   that charges their time keeps it")

(defun rec-materialize-stage ()
  "materialize any block-staged delayed load (*REC-LD* /= 0, *REC-LD-LOC* = 1) into cpu->ldv and cpu->ldr
   before a side-exit or block end"
  (rec-with-load-delay
    (when (and (/= *rec-ld* 0) (= *rec-ld-loc* 1))
      (let ((r (wrap 8 (- *rec-ld* 32))))
        (declare (type u8 r))
        (when (/= r 0)
          (rec-begin-insn)
          (let ((t0 (if (/= *rec-stage-reg* +no-reg+)
                        *rec-stage-reg*
                        (let ((tmp (rec-temp)))
                          (rec-stage-in tmp)
                          tmp))))
            (rec-x86-ctx (rec-form mov.r/m64.r64) t0 (rec-ldv-off))
            (rec-x86-ctx-imm (rec-form mov.r/m8.imm8) (rec-ldr-off) r))))))
  nil)

(defun rec-pre-fallback ()
  "materialize staged delayed load before calling the C interpreter step"
  (rec-materialize-stage)
  nil)

(defun rec-land (prev insn)
  "INSN, native, ran with a value in flight (PREV: 32 + its GPR, 0 none,
   *REC-LD*'s): when staged (*REC-LD-LOC* = 1), land into GPR[r] unless INSN
   writes r without touching ldr/ldv/lfv; when in guest state (*REC-LD-LOC* = 2),
   sync lfv = ldv, land into GPR[r] unless written, and clear ldr"
  (declare (type u8 prev) (type u32 insn) (ignorable prev insn))
  (rec-with-load-delay
    (when (/= prev 0)
      (let ((r (wrap 8 (- prev 32))))
        (declare (type u8 r))
        (cond ((= *rec-ld-loc* 1)
               (unless (or (= r 0) (= (rec-writes-gpr insn) r))
                 (rec-begin-insn)
                 (let ((t0 (if (/= *rec-stage-reg* +no-reg+)
                               *rec-stage-reg*
                               (let ((tmp (rec-temp)))
                                 (rec-stage-in tmp)
                                 tmp))))
                   (rec-gpr-out r t0))))
              (t
               (rec-begin-insn)
               (let ((t0 (rec-temp)))
                 (rec-x86-ctx (rec-form mov.r64.r/m64) t0 (rec-ldv-off))
                 (rec-x86-ctx (rec-form mov.r/m64.r64) t0 (rec-lfv-off))
                 (unless (or (= r 0) (= (rec-writes-gpr insn) r))
                   (rec-gpr-out r t0)))
               (rec-x86-ctx-imm (rec-form mov.r/m8.imm8) (rec-ldr-off) 0))))))
  nil)

;;; The branch at a block's end. A branch or jump whose target is static in
;;; the block (REC-BRANCH-KIND: its address and fields give it) and whose
;;; condition has a plan is the block's last instruction but one; its delay
;;; slot is the last (block.lisp, REC-DELAY-BRANCH-P). The block keeps the
;;; condition, 0 or 1, in the nnpc slot (the plan's write; 1 for a jump)
;;; while the slot runs, then makes the state the interpreter's after the
;;; two steps: pc the target or the address past the slot, npc and nnpc
;;; after it. A likely branch not taken leaves the block before its slot (it
;;; skips it, NULLIFY). A delay slot that the interpreter runs gets the
;;; state after the branch's step first (npc the next pc, jmp the
;;; condition, bd 1, and with a load delay bt the condition: the R3000A's
;;; Cause.BT), as the step expects in a delay slot; a model whose step
;;; leaves bd jmp (the Allegrex, the R5900) gets bd the condition. The
;;; Allegrex's step (allegrex.lisp, ALX-SLOT-POST) leaves slotk not 0 after
;;; a taken branch, which the slot's step turns into slota, the
;;; branch's target: a native slot after a taken branch leaves slota the
;;; target (REC-BLOCK-END-PC).

(declaim (type u8 *rec-br* *rec-br-slot*) (type u32 *rec-br-pc* *rec-br-target*))
(defparameter *rec-br* 0 "1: the block's branch was translated; the next instruction is its slot")
(defparameter *rec-br-slot* 0 "1: the block's delay slot is native")
(defparameter *rec-br-pc* 0 "the block's branch's address")
(defparameter *rec-br-target* 0 "its target")
(declaim (type u8 *rec-br-reg*))
(defparameter *rec-br-reg* 0 "1: the block's branch is a register jump: its target, not its condition, in nnpc")

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun mips-rec-context (map mask)
    "the forms that make the emitter's context (emit.lisp) the guest's whose
     register map is MAP: its GPRs' count and width, its pc's, its aliases,
     and the bits its code addresses keep, MASK (nil: all)"
    (let* ((m (or (cdr (assoc map *rec-regmaps*)) (error "no register map ~S for a MIPS guest" map)))
           (aliases (guest-regmap-numbers map :gpr-alias)))
      `((setq *rec-gprs* ,(or (second (assoc :gprs m)) 32)
              *rec-gprs-held* ,(or (second (assoc :held m)) (min (or (second (assoc :gprs m)) 32) 64))
              *rec-gpr-bytes* ,(floor (or (second (assoc :gpr-bits m)) 64) 8)
              *rec-pc-bytes* ,(floor (or (second (assoc :pc-bits m)) 64) 8)
              *rec-nalias* ,(length aliases)
              *rec-pc-mask* ,(or mask #xFFFFFFFFFFFFFFFF))
        ,@(loop for r in aliases for k from 0 collect `(setf (aref *rec-alias-regs* ,k) ,r))))))

;; A guest's branches with their delay slots, its emitters and its accesses
;; put together, named from PREFIX (the CPU's rec: block.lisp's hooks), for
;; the model whose ISA is ISA (the build's CPU when absent):
;; P-BLOCK-BEGIN (the context its register map MAP gives; MASK the bits its
;; code addresses keep, nil all), P-DELAY-BRANCH-P, P-COUNT-ONE and
;; P-EMIT-ONE (the two passes of an instruction: a branch, an access,
;; ACCESS-P true, counted by COUNT-ACCESS and written by EMIT-ACCESS, or one
;; P-NATIVE has, else the interpreter entry STEP-ADDRESS gives),
;; P-EMIT-BRANCH, P-BRANCH-NEXT, P-BRANCH-LINK-OUT and P-BLOCK-END-PC, and
;; the counts *P-BRANCHES* and *P-SLOTS-NATIVE*. CPU true: the machine's CPU,
;; whose glue keeps a value in flight (REC-INFLIGHT, REC-LAND: a load delay,
;; nothing on a model without one) and the loads' mask
(defmacro define-mips-block-glue (prefix &key (isa '(rec-mips-isa)) (map :mips) step-address mask cpu
                                         access-p count-access emit-access)
  (let* ((isa (eval isa))
         (pc64 (model-has-all (isa-model isa) '(:pc64)))
         (control (find-control isa))
         (slot (getf control :delay-state))
         (bytes (getf control :insn-bytes))
         (past (* bytes (1+ (getf control :delay))))
         (delay (mips-load-delay isa))
         (target-slot (mips-control-test isa (getf slot :when)))
         (taken-only (mips-control-test isa (getf slot :taken-only)))
         (flag (mips-control-off (getf slot :flag) t)))
    (unless (= (getf control :delay) 1)
      (error "MIPS block glue needs one delay slot for ~S" isa))
    (flet ((n (&rest parts) (apply #'mips-rec-name prefix parts))
           (cut (form) (if mask `(logand ,form ,mask) `(wrap 32 ,form))))
      (let ((branches (intern (format nil "*~A-BRANCHES*" (symbol-name prefix)) :rec))
            (slots (intern (format nil "*~A-SLOTS-NATIVE*" (symbol-name prefix)) :rec))
            (kind (n "BRANCH-KIND")) (bcond (n "BRANCH-COND")) (target (n "BRANCH-TARGET")) (breg (n "BRANCH-REG"))
            (link-reg (n "BRANCH-LINK-REG")) (link (n "BRANCH-LINK")) (native (n "NATIVE")) (two-ways (n "TWO-WAYS-P"))
            (next (n "BRANCH-NEXT")) (link-out (n "BRANCH-LINK-OUT")) (emit-branch (n "EMIT-BRANCH"))
            (slot-state (n "SLOT-STATE"))
            (land (lambda (prev) (and delay `((rec-land ,prev insn))))))
        `(progn
           (declaim (type u64 ,branches ,slots))
           (defparameter ,branches 0 "branches translated at a block's end")
           (defparameter ,slots 0 "of their delay slots, native")

           (defun ,(n "BLOCK-BEGIN") (key)
             (declare (type u64 key) (ignore key))
             ,@(mips-rec-context map mask)
             (setq *rec-br* 0 *rec-br-slot* 0 *rec-br-reg* 0 *rec-ld* 0 *rec-ld-loc* 0 *rec-load-mask* 0)
             ,@(when cpu '((rec-stack-begin)))
             ;; the fold (DEFINE-MIPS-FOLD) and the call's record start again (the first pass's)
             ,@(when cpu '((setq *rec-kn* 1 *rec-cnt-state* 0 *rec-cnt-slot-native* 0 *rec-sys-state* 0)))
             nil)

           (defun ,(n "DELAY-BRANCH-P") (at insn)
             ,(if pc64
                  "is INSN at AT a branch a block holds with its slot: on the VR4300 a
                   target that is a 32-bit address (HLE), no gap (vr4300-pc-target) to
                   refuse"
                  "is INSN at AT a branch a block holds with its slot")
             (declare (type u64 at) (type u32 insn) (ignorable at))
             (and (/= (,kind insn) 0)
                  ,@(when target-slot
                      ;; the Allegrex's taken branch leaves slota its target, a static one here (BLOCK-END-PC)
                      `((= (logand (,kind insn) 8) 0)))
                  ;; its condition's plan holds under the fields (a guard of every variant fails: no plan)
                  (or (= (logand (,kind insn) 3) 2) (,bcond insn nil))
                  ,(if pc64
                       `(let ((v (,target insn (wrap 32 at))))
                          (= v (wrap 64 (sext 32 v))))
                       t)))

           (defun ,(n "COUNT-ONE") (insn)
             (declare (type u32 insn))
             ,@(when cpu
                 `(;; the call's record (REC-CALL-DECIDE): the block's branch, then whether its slot is native
                   (cond ((= *rec-cnt-state* 1)
                          (setq *rec-cnt-slot-native* (if (and (not (,two-ways insn)) (,native insn nil)) 1 0)
                                *rec-cnt-state* 2))
                         ((and (= *rec-cnt-state* 0) (/= (,kind insn) 0))
                          (setq *rec-cnt-br-pc* (wrap 32 *rec-insn-pc*) *rec-cnt-br-insn* insn *rec-cnt-state* 1)))
                   (rec-syscall-before insn (wrap 32 *rec-insn-pc*))
                   (,(n "FOLD") insn)
                   (rec-syscall-after)))
             (let ((native (cond ((/= (,kind insn) 0)
                                  (if (/= (logand (,kind insn) 8) 0) (rec-count (,breg insn)) (,bcond insn nil))
                                  (rec-need-temps 1) t)
                                 ;; the value's plans counted too: the temporaries they hold decide the registers
                                 ;; the block saves
                                 ,@(when access-p `(((,access-p insn) (,count-access insn) t)))
                                 (t (,native insn nil)))))
               ,@(when (and delay (fboundp 'rec-inflight) (fboundp 'rec-load-bits))
                   `((when (and (/= *rec-ld* 0) (= *rec-ld-loc* 1))
                       (incf *rec-stage-uses*))
                     (let* ((ld (rec-inflight insn))
                            (rt (if (/= ld 0) (wrap 8 (- ld 32)) 0)))
                       (cond ((= rt 0) (setq *rec-ld* 0 *rec-ld-loc* 0))
                             ((and native (/= (rec-load-bits insn) 0))
                              (incf *rec-stage-uses*)
                              (setq *rec-ld* ld *rec-ld-loc* 1))
                             (t (setq *rec-ld* ld *rec-ld-loc* 2))))))
               ,@(when cpu '((rec-stack-after insn native nil)))
               native))

           (defun ,next (r)
             "host register R (a scratch one) = the pc after the slot: the condition
              in nnpc selects the target or the address past the slot, branch-free;
              a register jump's target is in nnpc itself"
             (declare (type u8 r))
             (let ((past ,(cut `(+ *rec-br-pc* ,past))))
               (rec-x86-ctx (rec-form mov.r32.r/m32) r (rec-nnpc-off))
               (when (= *rec-br-reg* 0)
                 (rec-x86 (rec-form neg.r/m32) 0 r 0 0)
                 (rec-x86 (rec-form and.r/m32.imm32) 0 r 0 (wrap 32 (- *rec-br-target* past)))
                 (rec-x86 (rec-form add.r/m32.imm32) 0 r 0 past)))
             nil)

           (defun ,link-out (insn pc)
             "the branch's link, a static value, to its register (on IA-32 its two
              halves; a 32-bit model's 32 bits)"
             (declare (type u32 insn pc))
             (let ((g (,link-reg insn)))
               (when (and (/= g 255) (/= g 0))
                 (let ((v (,link insn pc)))
                   (rec-begin-insn)
                   (let ((r (rec-temp)))
                     (rec-host-case
                       :x86-64 ((rec-x86 (rec-form mov.r64.imm64) 0 r 0 v)
                                (rec-gpr-out g r))
                       :i386 ((rec-x86 (rec-form mov.r32.imm32) 0 r 0 (wrap 32 v))
                              (rec-gpr-out g r)
                              ;; the high half, where the map holds halves (mipsi386m.lisp: a 64-bit model)
                              ,@(when (> (rec-ngprs) 32)
                                  '((rec-x86 (rec-form mov.r32.imm32) 0 r 0 (wrap 32 (ash v -32)))
                                    (rec-gpr-out (+ g 32) r)))))))))
             nil)

           (defun ,emit-branch (at i insn prev)
             "the block's branch at AT, its I-th instruction, PREV the GPR a value is in flight to (0 none)"
             (declare (type u64 at) (type u32 i insn) (type u8 prev) (ignorable prev))
             (let ((kind (,kind insn)))
               (setq ,branches (+ ,branches 1))
               (setq *rec-br* 1 *rec-br-pc* (wrap 32 at) *rec-br-target* (wrap 32 (,target insn (wrap 32 at)))
                     *rec-br-reg* (if (/= (logand kind 8) 0) 1 0))
               (cond ((= *rec-br-reg* 1)
                      ;; a register jump: its target, the GPR's low 32 bits as the branch reads them (before
                      ;; its link and a value in flight land), in nnpc
                      (rec-begin-insn)
                      (rec-x86-ctx (rec-form mov.r/m32.r32) (rec-gpr-in (,breg insn)) (rec-nnpc-off)))
                     ((= (logand kind 3) 2)
                      ;; a jump: taken; a call with its plan (REC-CALL-DECIDE): not, the plan in its place
                      (rec-x86-ctx-imm (rec-form mov.r/m32.imm32) (rec-nnpc-off)
                                       ,(if cpu '(if (= *rec-call-plan* 0) 1 0) 1)))
                     (t (,bcond insn t)))
               (,link-out insn (wrap 32 at))
               ,@(funcall land 'prev)
               (when (/= (logand kind 4) 0)
                 ;; likely, not taken: the slot is skipped; the block ends past it
                 (rec-flush-dirty)
                 (rec-x86-ctx-imm (rec-form cmp.r/m32.imm8) (rec-nnpc-off) 0)
                 (rec-x86 (rec-form jne.rel8) 0 0 0 0)
                 (let ((patch (- *rec-pos* 1)) (past ,(cut `(+ at ,past))))
                   (rec-store-pc (rec-pc-off) past)
                   (rec-npc-sync past)
                   (when (= *rec-chain* 1)
                     ;; a linked block's native instructions, the branch's own too, in the chain record
                     (rec-x86-at (rec-form mov.r64.r/m64) 1 4 (rec-chain-arg) 0)
                     (rec-x86-at (rec-form add.r/m32.imm32) 0 1 16 (+ *rec-native-before* 1)))
                   (rec-x86 (rec-form mov.r32.imm32) 0 0 0 (+ i 1))
                   (rec-emit-jmp *rec-exit*)
                   (setf (aref *rec-code* patch) (- *rec-pos* (+ patch 1)))))
               t))

           (defun ,slot-state ()
             "the state after the branch's step, for its delay slot the interpreter runs: npc the next pc, jmp the
              condition, bd 1 (with a load delay, bt the condition; the Allegrex's and the R5900's bd the
              condition, the Allegrex's slotk not 0 when taken); the pc's sync left out (*REC-NO-SYNC*)"
             (if (= *rec-br-reg* 1)
                 (rec-x86 (rec-form mov.r32.imm32) 0 1 0 1)
                 (rec-x86-ctx (rec-form mov.r32.r/m32) 1 (rec-nnpc-off)))
             (rec-x86-ctx (rec-form mov.r/m8.r8) 1 ,(mips-control-off (getf control :taken)))
             ,@(when delay
                 `((rec-x86-ctx (rec-form mov.r/m8.r8) 1 ,(mips-control-off (getf slot :taken) t))))
             ,@(when taken-only
                 `((rec-x86-ctx (rec-form mov.r/m8.r8) 1 ,flag)))
             ,@(when target-slot
                 `(;; the step leaves slotk the kind (1 a jump, 2 a conditional branch); the
                   ;; slot's step reads the kind only when the slot holds a branch, which a
                   ;; block never does, and clears it, so the condition stands for it
                   (rec-x86-ctx (rec-form mov.r/m8.r8) 1 ,(mips-control-off (getf slot :kind) t))))
             (,next 0)
             (rec-x86-ctx (rec-form mov.r/m32.r32) 0 (rec-npc-off))
             ,@(unless taken-only
                 `((rec-x86-ctx-imm (rec-form mov.r/m8.imm8) ,flag 1)))
             (setq *rec-no-sync* 1)
             nil)

           ,@(when cpu
               `((defun rec-access-fallback (at i insn)
                   "the interpreter's way of a load or store at AT, the block's I-th: in the block's delay slot
                    (its branch translated, *REC-BR* 2) the slot's, after which the block leaves, the slot's step
                    having made pc, npc and nnpc (the native slot's end reads nnpc as the branch left it)"
                   (declare (type u64 at) (type u32 i insn))
                   (if (= *rec-br* 2)
                       (progn (,slot-state)
                              (rec-emit-fallback at i insn)
                              (when (= *rec-chain* 1)
                                (rec-x86-at (rec-form mov.r64.r/m64) 1 4 (rec-chain-arg) 0)
                                (rec-x86-at (rec-form add.r/m32.imm32) 0 1 16 *rec-native-before*))
                              (rec-x86 (rec-form mov.r32.imm32) 0 0 0 (+ i 1))
                              (rec-emit-jmp *rec-exit*))
                       (rec-emit-fallback at i insn))
                   nil)
                 (defun rec-prefix-slot-state ()
                   (,slot-state)
                   nil)))

           (defun ,(n "EMIT-ONE") (at i insn)
             "INSN at AT, the block's I-th: native, or through the interpreter -> true when native"
             (declare (type u64 at) (type u32 i insn))
             (let ((prev *rec-ld*) (native nil))
               (declare (type u8 prev) (ignorable prev))
               (setq native
                     (cond
                       ((= *rec-br* 1)
                        ;; the delay slot
                        (setq *rec-br* 2)
                        (if (and (not (,two-ways insn)) (,native insn t))
                            (progn ,@(funcall land 'prev)
                                   (setq *rec-br-slot* 1 ,slots (+ ,slots 1)) t)
                            ,(if (and cpu access-p)
                                 `(if (,access-p insn)
                                      ;; a load or store with a native way: its slow way is the interpreter's
                                      ;; slot (REC-ACCESS-FALLBACK)
                                      (progn (when (/= (rec-load-bits insn) 0)
                                               (setq *rec-load-mask* (logior *rec-load-mask* (ash 1 i))))
                                             (,emit-access at i insn prev)
                                             (setq *rec-br-slot* 1 ,slots (+ ,slots 1)) t)
                                      (progn (,slot-state)
                                             (rec-emit-fallback at i insn (,step-address insn))
                                             nil))
                                 `(progn (,slot-state)
                                         (rec-emit-fallback at i insn (,step-address insn))
                                         nil))))
                       ((/= (,kind insn) 0) (,emit-branch at i insn prev))
                       ,@(when access-p
                           `(((,access-p insn)
                              ,@(when cpu '((when (/= (rec-load-bits insn) 0)
                                              (setq *rec-load-mask* (logior *rec-load-mask* (ash 1 i))))))
                              (,emit-access at i insn prev))))
                       ((,native insn t) ,@(funcall land 'prev) t)
                       (t (rec-emit-fallback at i insn (,step-address insn)) nil)))
               ;; the value this instruction put in flight, natively or not: the next lands it
               ,@(if (and delay (fboundp 'rec-inflight) (fboundp 'rec-load-bits))
                     `((let* ((ld (rec-inflight insn))
                              (rt (if (/= ld 0) (wrap 8 (- ld 32)) 0)))
                         (cond ((= rt 0) (setq *rec-ld* 0 *rec-ld-loc* 0))
                               ((and native (/= (rec-load-bits insn) 0))
                                (setq *rec-ld* ld *rec-ld-loc* 1))
                               (t (setq *rec-ld* ld *rec-ld-loc* 2)))))
                     '((setq *rec-ld* 0 *rec-ld-loc* 0)))
               ,@(when cpu '((rec-stack-after insn native t)))
               native))

           (defun ,(n "BLOCK-END-PC") (at)
             "after a native delay slot: pc, npc and nnpc from the branch's condition,
              as the slot's step leaves them (npc and nnpc the pc + 4, cut to the code
              addresses' bits: REC-NPC-SYNC)"
             (declare (type u64 at) (ignore at))
             (when (= *rec-br-slot* 1)
               (rec-flush-dirty)
               ,@(when cpu `((unless (= *rec-call-plan* 0) (rec-emit-call-plan *rec-call-plan* *rec-call-n*
                                                                               (wrap 32 (+ *rec-br-pc* ,past))))))
               ,@(when target-slot
                   ;; a taken branch: the slot's step left slota its target
                   `((rec-x86-ctx-imm (rec-form cmp.r/m32.imm8) (rec-nnpc-off) 0)
                     (rec-x86 (rec-form je.rel8) 0 0 0 0)
                     (let ((patch (- *rec-pos* 1)))
                       (rec-x86-ctx-imm (rec-form mov.r/m32.imm32) ,(mips-control-off (getf slot :target))
                                        *rec-br-target*)
                       (setf (aref *rec-code* patch) (- *rec-pos* (+ patch 1))))))
               (,next 0)
               (rec-x86-ctx (rec-form mov.r/m32.r32) 0 (rec-pc-off))
               (rec-x86 (rec-form add.r/m32.imm8) 0 0 0 ,bytes)
               ,@(when mask `((rec-x86 (rec-form and.r/m32.imm32) 0 0 0 ,mask)))
               (rec-x86-ctx (rec-form mov.r/m32.r32) 0 (rec-npc-off))
               (rec-x86-ctx (rec-form mov.r/m32.r32) 0 (rec-nnpc-off))
               t)))))))

;;; ---- the direct guest stack ---------------------------------------------------------------------------
;;;
;;; Where the machine declares that its programs keep a well-behaved stack
;;; (its ABI, XSPE_MACHINE_ABI, names the stack pointer; XSPE_MACHINE_STACK_RAM
;;; the RAM it lives in, mapped directly: docs/relaxations.md, "The guest
;;; stack is always ours"), the map holds the stack pointer's host address in
;;; a register of its own (regmap.lisp, :stack-host: H = guest memory's base +
;;; the pointer's offset in its RAM), and an access at a static offset from
;;; the stack pointer is one host access at that offset from H: no address
;;; arithmetic, no test of the map, no interpreter's way for a load.
;;;
;;; The facts. The machine's run loop says whether blocks may use H
;;; (*REC-SP-DIRECT*, with the RAM range *REC-SP-BASE*, *REC-SP-SIZE* the
;;; pointer is in): it tests, before a run, that the stack pointer is in that
;;; range and aligned to the widest access a block makes directly (the GPR's
;;; bytes), and translates again otherwise (ps1.lisp). A block starts with
;;; the fact that H is right (the entry computes it: REC-EMIT-ENTRY-FACTS).
;;; An instruction whose one result is the stack pointer plus a static value
;;; aligned as above (ADDIU sp, sp, n, as its semantics give it: REC-ADD-BASE)
;;; moves H along and keeps the fact (the stack stays in its RAM: the
;;; relaxation); any other write of the stack pointer, natively, by the
;;; interpreter, or a load put in flight to it, ends the fact for the rest of
;;; the block, whose accesses through the stack pointer then take the generic
;;; way. A block whose fact ended tests the pointer again before it goes on
;;; into another (ps1.lisp, REC-EMIT-LINK-GUARD). The first pass and the
;;; second follow the fact alike (REC-STACK-AFTER), so that both see the same
;;; accesses as direct.
;;;
;;; A store through the stack pointer is native too, in a machine whose code
;;; is written as data: it still tells the code table (the machine's
;;; REC-STACK-STORE-CHECK: the PS1's code lines), and a store into a line of
;;; translated code goes the interpreter's way, which drops the blocks.

(defmacro rec-stack-if (then &optional else)
  "THEN in a build whose map holds the guest stack pointer's host address (header), else ELSE"
  (if (regmap-opt :stack-host) then else))

(defmacro rec-sp-reg ()
  "the guest's stack pointer, its ABI's (src/core/abi.lisp: the build's XSPE_MACHINE_ABI), a constant"
  (let ((abi (abi-of-build)))
    (if (abi abi :sp) (abi-reg-number abi (abi abi :sp)) 0)))

(defmacro rec-sp-align ()
  "the alignment of the stack pointer the run loop checks: the widest access a block makes directly, a GPR's
   bytes (a static offset aligned to its access then gives an aligned address)"
  (min 4 (floor (rec-gpr-bits) 8)))

(declaim (type u8 *rec-sp-known* *rec-sp-direct*) (type u32 *rec-sp-base* *rec-sp-size*)
         (type u64 *rec-sp-loads* *rec-sp-stores* *rec-sp-generic*))
(defparameter *rec-sp-direct* 0 "1: blocks translated now may address the stack directly (header)")
(defparameter *rec-sp-base* 0 "the RAM range the stack pointer is in for them: its first address")
(defparameter *rec-sp-size* 0 "and its size (a power of two, the base a multiple of it)")
(defparameter *rec-sp-known* 0 "1: at the instruction being translated, H is the stack pointer's host address")
(defparameter *rec-sp-loads* 0 "loads through the stack pointer translated as one host load")
(defparameter *rec-sp-stores* 0 "stores through the stack pointer translated as one host store")
(defparameter *rec-sp-generic* 0 "accesses through the stack pointer translated the generic way: no fact")

(defun rec-stack-access-p (insn)
  "is INSN an access through the stack pointer at a static offset aligned to its size, with the fact (header)?"
  (declare (type u32 insn))
  (rec-stack-if
   (let ((n (rec-acc-bits insn)))
     (declare (type u32 n))
     (and (/= n 0) (= (rec-acc-base insn) (rec-sp-reg))
          (= *rec-sp-known* 1) (= (logand (rec-acc-off insn) (- (ash n -3) 1)) 0)))
   nil))

(defun rec-stack-store-p (insn)
  "is INSN a store through the stack pointer a block makes natively?"
  (declare (type u32 insn))
  (rec-stack-if (and (/= (rec-acc-src insn) 255) (rec-stack-access-p insn)) nil))

(defun rec-stack-after (insn native emit)
  "INSN translated (NATIVE: by its code, else by the interpreter; EMIT: in the second pass): the fact after it
   (header), H moved along a native adjustment of the stack pointer"
  (declare (type u32 insn))
  (rec-stack-if
   (progn
   ;; the second pass counts the accesses through the stack pointer, direct or not
   (when (and emit (/= (rec-acc-bits insn) 0) (= (rec-acc-base insn) (rec-sp-reg)))
     (if (and native (rec-stack-access-p insn) (or (/= (rec-load-bits insn) 0) (/= (rec-acc-src insn) 255)))
         (if (/= (rec-load-bits insn) 0)
             (setq *rec-sp-loads* (+ *rec-sp-loads* 1))
             (setq *rec-sp-stores* (+ *rec-sp-stores* 1)))
         (setq *rec-sp-generic* (+ *rec-sp-generic* 1))))
   (when (= *rec-sp-known* 1)
     (let ((d (rec-gpr-dest insn)) (sp (rec-sp-reg)))
       (declare (type u32 d))
       (when (or (= d sp) (= d 255) (= (rec-inflight insn) (+ 32 sp)))
         (let ((off (rec-add-off insn)))
           (declare (type u32 off))
           (if (and native (= d sp) (= (rec-add-base insn) sp) (= (rec-inflight insn) 0)
                    (= (logand off (- (rec-sp-align) 1)) 0))
               (when (and emit (/= off 0))
                 (rec-x86 (rec-form add.r/m64.imm32) 0 (rec-reg :stack-host) 0 off))
               (setq *rec-sp-known* 0)))))))
   nil)
  nil)

(defun rec-stack-begin ()
  "a block's start (both passes): the fact holds where the run loop lets blocks use H; H is a register the
   block holds (its trampolines save it)"
  (rec-stack-if
   (progn (setq *rec-sp-known* *rec-sp-direct*)
          (setq *rec-held-host* (if (= *rec-sp-direct* 1) (ash 1 (rec-reg :stack-host)) 0)))
   nil)
  nil)

(rec-stack-if
 (defun rec-emit-entry-facts ()
   "the entry (emitx86.lisp, after the aliases are loaded): H = guest memory's base + the stack pointer's offset
    in its RAM range"
   (when (= *rec-sp-direct* 1)
     (rec-load-gpr 0 (rec-sp-reg))                                              ; eax: the stack pointer
     (rec-x86 (rec-form and.r/m32.imm32) 0 0 0 (- *rec-sp-size* 1))             ; its offset in its RAM
     (rec-emit-m (rec-form lea.r64.m) (rec-reg :stack-host) (rec-reg :membase) 0 1 0 0 0))
   nil))

(defun rec-emit-stack-load (at i insn prev)
  "load INSN through the stack pointer, with the fact (header): one host load at its offset from H"
  (declare (type u64 at) (type u32 i insn) (type u8 prev) (ignore at i))
  (rec-stack-if
   (let ((n (rec-acc-bits insn)) (off (sext 32 (rec-acc-off insn))))
     (declare (type u32 n) (type (signed-byte 32) off))
     (setq *rec-reserved* 0)
     ;; the value in flight lands first (it read the register's old value); one to this load's register stays,
     ;; replaced (REC-LAND)
     (unless (= prev 0) (rec-land prev insn))
     (rec-begin-insn)
     (let ((k (rec-temp)))
       (declare (type u8 k))
       (case n
         (8 (rec-x86-at (rec-form movzx.r32.r/m8) k (rec-reg :stack-host) off 0))
         (16 (rec-x86-at (rec-form movzx.r32.r/m16) k (rec-reg :stack-host) off 0))
         (t (rec-x86-at (rec-form mov.r32.r/m32) k (rec-reg :stack-host) off 0)))
       (setf (aref *rec-kept* 0) k (aref *rec-loaded* 0) k)
       (setq *rec-reserved* 0)
       (rec-reserve k)
       (rec-load-value insn t)
       (setq *rec-reserved* 0)))
   nil)
  t)

(defun rec-emit-stack-store (at i insn prev)
  "store INSN through the stack pointer, with the fact (header): the machine's code check (REC-STACK-STORE-CHECK,
   its jumps out to the interpreter's way), then one host store at its offset from H; the value in flight lands
   after it (the store read the register's old value)"
  (declare (type u64 at) (type u32 i insn) (type u8 prev))
  (rec-stack-if
   (let ((n (rec-acc-bits insn)) (off (sext 32 (rec-acc-off insn))) (done 0))
     (declare (type u32 n done) (type (signed-byte 32) off))
     ;; the interpreter's way reads the state
     (rec-flush-dirty)
     (setq *rec-reserved* 0 *rec-nouts* 0)
     (rec-begin-insn)
     (let ((v (rec-gpr-in (rec-acc-src insn))))
       (declare (type u8 v))
       (rec-stack-store-check off v)
       (case n
         (8 (rec-x86-at (rec-form mov.r/m8.r8) v (rec-reg :stack-host) off 0))
         (16 (rec-x86-at (rec-form mov.r/m16.r16) v (rec-reg :stack-host) off 0))
         (t (rec-x86-at (rec-form mov.r/m32.r32) v (rec-reg :stack-host) off 0))))
     (unless (= prev 0) (rec-land prev insn))
     (let ((dirty *rec-dirty*))
       (declare (type u64 dirty))
       (rec-x86 (rec-form jmp.rel32) 0 0 0 0)
       (setq done *rec-pos*)
       (dotimes (k *rec-nouts*) (rec-patch-rel32 (aref *rec-outs* k)))
       (rec-access-fallback at i insn)
       (setq *rec-dirty* dirty))
     (rec-patch-rel32 done))
   nil)
  t)

(defun rec-native-store-p (insn)
  "is INSN a store with plans that the machine's map may write natively (DEFINE-REC-RAM-WRITE)? (Its address
   plans counted)"
  (declare (type u32 insn))
  (and (/= (rec-store-bits insn) 0) (rec-ram-writes-p) (rec-store-addr insn nil) t))

(defun rec-store-count (insn)
  "the value's plans of a store the first pass counts (its address's REC-NATIVE-STORE-P counted)"
  (declare (type u32 insn))
  (rec-store-value insn nil)
  (rec-need-temps (rec-ram-write-temps))
  nil)

;;; A store in a block (header of DEFINE-REC-RAM-WRITE). The block computes the address (REC-STORE-ADDR, plans)
;;; and the value (REC-STORE-VALUE), and the machine's REC-MEM-WRITE writes it where its map's steps hold, its
;;; jumps out to the interpreter's way recorded (REC-OUT); the interpreter's way gets the state before the store,
;;; as a load's. A value in flight (a load delay) lands after the store, which read the register's old value.
(defun rec-emit-store (at i insn prev)
  "store INSN at AT, the block's I-th, PREV the GPR a value is in flight to (0 none): to the machine's memory
   natively, else through the interpreter"
  (declare (type u64 at) (type u32 i insn) (type u8 prev))
  (let ((done 0))
    (declare (type u32 done))
    ;; the interpreter's way reads the state
    (rec-flush-dirty)
    (setq *rec-reserved* 0 *rec-nouts* 0)
    (rec-begin-insn)
    (rec-store-addr insn t)
    (rec-store-value insn t)
    (rec-mem-write (rec-store-bits insn) (rec-store-high insn))
    (setq *rec-reserved* 0)
    (unless (= prev 0) (rec-land prev insn))
    (let ((dirty *rec-dirty*))
      (declare (type u64 dirty))
      (rec-x86 (rec-form jmp.rel32) 0 0 0 0)
      (setq done *rec-pos*)
      (dotimes (k *rec-nouts*) (rec-patch-rel32 (aref *rec-outs* k)))
      (rec-access-fallback at i insn)
      (setq *rec-dirty* dirty))
    (rec-patch-rel32 done))
  t)

(defun rec-native-access-p (insn)
  "is INSN a load with a native way (REC-NATIVE-LOAD-P), a store through the stack pointer a block makes
   natively, or a store the machine's map may write (REC-NATIVE-STORE-P)?"
  (declare (type u32 insn))
  (or (rec-native-load-p insn) (rec-stack-store-p insn) (rec-native-store-p insn)))

(defun rec-access-count (insn)
  (declare (type u32 insn))
  (cond ((/= (rec-load-bits insn) 0) (rec-load-count insn))
        ((rec-stack-store-p insn)
         (rec-stack-if (progn (rec-count (rec-acc-src insn)) (rec-need-temps 3) nil) nil))
        (t (rec-store-count insn))))

(defun rec-emit-access (at i insn prev)
  (declare (type u64 at) (type u32 i insn) (type u8 prev))
  (cond ((/= (rec-load-bits insn) 0)
         (rec-stack-if
          (if (rec-stack-access-p insn) (rec-emit-stack-load at i insn prev) (rec-emit-load at i insn prev))
          (rec-emit-load at i insn prev)))
        ((rec-stack-store-p insn) (rec-emit-stack-store at i insn prev))
        (t (rec-emit-store at i insn prev))))

(defun rec-native-load-p (insn)
  "is INSN a load with a native way whose address plan holds under its fields? (A value plan that does not, a
   load to r0's on the VR4300, writes nothing, as the load does)"
  (declare (type u32 insn))
  (and (/= (rec-load-bits insn) 0) (rec-load-addr insn nil)))

(defun rec-load-count (insn)
  "the value's plans of a load the first pass counts (its address's REC-NATIVE-LOAD-P counted)"
  (declare (type u32 insn))
  (rec-load-value insn nil)
  (rec-need-temps 3)
  nil)

;;; A load in a block. The block computes the address (REC-LOAD-ADDR,
;;; plans), and the machine's REC-MEM-READ tests that it is one the host
;;; map gives directly (the N64's RDRAM through KSEG0 or KSEG1, the PS1's
;;; RAM), aligned, and reads it into the kept register, its jumps out to the
;;; interpreter's way recorded (REC-OUT); the value's plans (REC-LOAD-VALUE)
;;; then write it to the register, or into flight with its register in ldr
;;; (a load delay). Any other access (a device, a TLB-mapped, a 64-bit or
;;; misaligned address) is the interpreter's, called from the block
;;; (REC-STEP), as before. With a load delay, the value a former
;;; instruction put in flight lands on the native way once the memory is
;;; read (the address read the register's old value), unless this load is
;;; to the same register: then the native way replaces it. The interpreter's
;;; way gets the state before the load, the value still in flight: its step
;;; computes the address from the base's old value (the base may be the
;;; register in flight) and lands it, or an exception does.

(declaim (type (simple-array u32 (8)) *rec-outs*) (type u8 *rec-nouts*))
(defparameter *rec-outs* (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0)
  "where the rel32 of each jump to the interpreter's way or prefix exit of the load being written ends")
(defparameter *rec-nouts* 0)

(defun rec-out (form)
  "a conditional jump FORM (a jcc rel32) to the interpreter's way of the load being written"
  (declare (type u32 form))
  (rec-x86 form 0 0 0 0)
  (setf (aref *rec-outs* *rec-nouts*) *rec-pos*)
  (setq *rec-nouts* (+ *rec-nouts* 1))
  nil)

;;; A machine's load from its RAM, from its memory map (DEFINE-REC-RAM-READ): REC-MEM-READ, the N-bit load at the
;;; address in the kept register (REC-LOAD-ADDR's), out to the interpreter's way (REC-OUT) unless every step
;;; holds, read into the kept register in guest order. The steps, in order, are the map's facts:
;;;   (:below V)      the address is below V (unsigned)
;;;   (:clear M)      the address has no bit of M set (a segment, a mirror outside RAM)
;;;   :sext32         the address is a sign-extended word (on IA-32 the plan supplies the guard)
;;;   (:range M B S)  the offset (address AND M) - B is below S
;;;   (:wrap-window B S) the plans give an offset in S bytes at B; a crossing access goes to the step
;;;   :bswap          last: reverse the bytes of a load or a window store
;;;   :align          the address is a multiple of the access's size
;;;   (:mask M)       the offset in guest memory is the address AND M (RAM's mirrors folded)
;;;   (:in LO HI)     that offset is in [LO, HI)
;;;   (:window B S)   an address in [B, B + S) is another memory the map holds at that same offset in guest memory
;;;                   (the PS2's scratchpad): read there, past the steps after this one
;;;
;;; A store (DEFINE-REC-RAM-WRITE): REC-MEM-WRITE, the same steps for a store's address (REC-STORE-ADDR's), the
;;; value's low N bits (REC-STORE-VALUE's, and a 128-bit store's high 64 from the state: REC-STORE-HIGH) written
;;; there. A store must not change code a block was made from without the blocks knowing, so a store's steps
;;; that reach a memory code runs from end with
;;;   (:code M)       the offset is in the code memory of machine package M (its DEFINE-CODE-WATCH): the line it
;;;                   is in holds no block's code (*CODE-LINES*), else the interpreter's way, whose store drops
;;;                   the blocks (an aligned access of 16 bytes at most is in one line)
;;; and a window holds no code (no block runs from it: the machine's REC-PHYS). Every other address goes the
;;; interpreter's way. A machine whose stores all go that way gives no step.
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun code-step-forms (who st steps)
    "the code of a store's step ST, (:code M) (above), the last of STEPS: the line of the offset in K1 in M's
     code memory (core's DEFINE-CODE-WATCH) marked, out; the offset's range (a (:mask M) or (:in LO HI) step
     before it) must be in that memory"
    (let* ((pkg (or (find-package (second st)) (error "~(~A~): no package ~S" who (second st))))
           (w (or (cdr (assoc (package-name pkg) *code-watches* :test #'string=))
                  (error "~(~A~): ~S declares no code memory (DEFINE-CODE-WATCH)" who (second st))))
           (base (getf w :base)) (end (+ base (getf w :bytes))) (shift (getf w :line-shift))
           (lines (or (find-symbol "*CODE-LINES*" pkg) (error "~(~A~): ~S has no *CODE-LINES*" who (second st))))
           (range (find-if (lambda (x) (and (consp x) (member (car x) '(:mask :in)))) steps :from-end t)))
      (unless (and range (if (eq (car range) :mask)
                             (and (= base 0) (<= (1+ (second range)) end))
                             (and (<= base (second range)) (<= (third range) end))))
        (error "~(~A~): the offset ~S is not in ~S's code memory [~X, ~X)" who range (second st) base end))
      `((let ((k (rec-temp)) (l (rec-temp)))
          (declare (type u8 k l))
          (rec-x86 (rec-form mov.r32.r/m32) k k1 0 0)
          ,@(unless (= base 0) `((rec-x86 (rec-form sub.r/m32.imm32) 0 k 0 ,base)))
          (rec-x86 (rec-form shr.r/m32.imm8) 0 k 0 ,shift)                  ; its line
          (rec-x86 (rec-form mov.r64.imm64) 0 l 0 (host-rec-lines-at ,lines))
          (rec-bytes-address 8)
          (rec-emit-m (rec-form cmp.r/m8.imm8) 0 l k 1 0 0 0)
          (rec-out (rec-form jne.rel32))))))

  (defun ram-step-forms (who steps)
    "the code of the memory map's STEPS (above) for WHO (a macro's name, for its errors): K1 the offset in guest
     memory of the address in K0, else a jump out (REC-OUT); a store's steps (WHO DEFINE-REC-RAM-WRITE) send
     every address no window holds out"
    (let ((window-p (find-if (lambda (st) (and (consp st) (eq (car st) :window))) steps))
          (store-p (eq who 'define-rec-ram-write)))
      (when (> (count-if (lambda (st) (and (consp st) (eq (car st) :window))) steps) 1)
        (error "~(~A~): one (:window B S) step at most" who))
      ;; a store's steps past its windows reach a memory that may hold code: they end with the code lines' test
      (when (and store-p (find-if-not (lambda (st) (or (eq st :align) (and (consp st) (eq (car st) :window)))) steps)
                 (not (and (consp (car (last steps))) (eq (car (car (last steps))) :code))))
        (error "~(~A~): a store into a memory that may hold code ends with (:code M): ~S" who steps))
      `(,@(loop for st in steps
                append (cond ((and (consp st) (eq (car st) :window))
                              ;; k1 = the address - B; below S: the window, its offset in guest memory the address
                              `((rec-x86 (rec-form mov.r32.r/m32) k1 k0 0 0)
                                (rec-x86 (rec-form sub.r/m32.imm32) 0 k1 0 ,(second st))
                                (rec-x86 (rec-form cmp.r/m32.imm32) 0 k1 0 ,(third st))
                                (rec-x86 (rec-form jb.rel32) 0 0 0 0)
                                (setq windows *rec-pos*)))
                             ((eq st :sext32)
                              '((rec-host-case
                                  :x86-64 ((rec-x86 (rec-form movsxd.r64.r/m32) k1 k0 0 0)
                                           (rec-x86 (rec-form cmp.r/m64.r64) k0 k1 0 0)
                                           (rec-out (rec-form jne.rel32)))
                                  :i386 ((rec-x86 (rec-form test.r/m32.r32) k1 k1 0 0)
                                         (rec-out (rec-form je.rel32))))))
                             ((and (consp st) (eq (car st) :range))
                              `((rec-mov k1 k0)
                                (rec-x86 (rec-form and.r/m32.imm32) 0 k1 0 ,(second st))
                                (rec-x86 (rec-form sub.r/m32.imm32) 0 k1 0 ,(third st))
                                (rec-x86 (rec-form cmp.r/m32.imm32) 0 k1 0 ,(fourth st))
                                (rec-out (rec-form jae.rel32))))
                             ((and (consp st) (eq (car st) :wrap-window))
                              (unless (eq who 'define-rec-window)
                                (error "~S: a wrapping window needs an offset plan" who))
                              `((when (> n 8)
                                  (rec-x86 (rec-form cmp.r/m32.imm32) 0 k0 0 (- ,(third st) (ash n -3)))
                                  (rec-out (rec-form ja.rel32)))))
                             ((and (eq st :bswap) (not store-p) (eq st (car (last steps)))) nil)
                             ((eq st :align)
                              '((when (> n 8)
                                  (rec-x86 (rec-form test.r/m32.imm32) 0 k0 0 (- (ash n -3) 1))
                                  (rec-out (rec-form jne.rel32)))))
                             ((atom st) (error "~S: invalid step ~S" who st))
                             ((eq (car st) :code)
                              (unless store-p (error "~(~A~): (:code M) is a store's step" who))
                              (code-step-forms who st steps))
                             ((eq (car st) :below)
                              `((rec-x86 (rec-form cmp.r/m32.imm32) 0 k0 0 ,(second st))
                                (rec-out (rec-form jae.rel32))))
                             ((eq (car st) :clear)
                              `((rec-x86 (rec-form test.r/m32.imm32) 0 k0 0 ,(second st))
                                (rec-out (rec-form jne.rel32))))
                             ((eq (car st) :mask)
                              `((rec-x86 (rec-form mov.r32.r/m32) k1 k0 0 0)
                                (rec-x86 (rec-form and.r/m32.imm32) 0 k1 0 ,(second st))))
                             ((eq (car st) :in)
                              `((rec-x86 (rec-form cmp.r/m32.imm32) 0 k1 0 ,(second st))
                                (rec-out (rec-form jb.rel32))
                                (rec-x86 (rec-form cmp.r/m32.imm32) 0 k1 0 ,(third st))
                                (rec-out (rec-form jae.rel32))))
                             (t (error "~(~A~): no step ~S" who st))))
        ,@(cond ((and store-p (not (find-if (lambda (st) (and (consp st) (eq (car st) :code))) steps)))
                 ;; past the window (or with none), the interpreter's way
                 `((rec-out (rec-form jmp.rel32))
                   ,@(when window-p
                       '((rec-patch-rel32 windows)
                         (rec-x86 (rec-form mov.r32.r/m32) k1 k0 0 0)))))
                (window-p
                 '((rec-x86 (rec-form jmp.rel32) 0 0 0 0)
                   (setq past *rec-pos*)
                   (rec-patch-rel32 windows)
                   (rec-x86 (rec-form mov.r32.r/m32) k1 k0 0 0)
                   (rec-patch-rel32 past))))))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun ram-transfer (steps store &optional base)
    "The transfer after the address steps. An indexed window has a BASE and K0 as its offset.
     A RAM read has K1 as its offset. Loads put the zero-extended result in K0."
    (let ((swap (member :bswap steps)))
      (flet ((access (form)
               (if base
                   `(rec-emit-m (rec-form ,form) ,(if store 'k1 'k0) (rec-reg :membase) k0 1 ,base 0 0)
                   `(rec-x86-mem (rec-form ,form) k0 k1 0 0))))
        (if store
            `(case n
               (8 ,(access 'mov.r/m8.r8))
               (16 ,@(when swap '((rec-x86 (rec-form rol.r/m16.imm8) 0 k1 0 8)))
                   ,(access 'mov.r/m16.r16))
               (32 ,@(when swap '((rec-x86 (rec-form bswap.r32) 0 k1 0 0)))
                   ,(access 'mov.r/m32.r32)))
            `(case n
               (8 ,(access 'movzx.r32.r/m8))
               (16 ,(access 'movzx.r32.r/m16)
                   ,@(when swap '((rec-x86 (rec-form bswap.r32) 0 k0 0 0)
                                  (rec-x86 (rec-form shr.r/m32.imm8) 0 k0 0 16))))
               (32 ,(access 'mov.r32.r/m32)
                   ,@(when swap '((rec-x86 (rec-form bswap.r32) 0 k0 0 0))))
               ,@(cond (base nil)
                       (swap
                        ;; IA-32: low word at +4 first, then the high word over the offset.
                        '((64 (rec-host-case
                                :x86-64 ((rec-x86-mem (rec-form mov.r64.r/m64) k0 k1 0 0)
                                         (rec-x86 (rec-form bswap.r64) 0 k0 0 0))
                                :i386 ((rec-emit-m (rec-form mov.r32.r/m32) k0 k1 (rec-no-index) 1
                                                   (sext 32 (wrap 32 (+ (sext 32 (host-mem-base)) 4))) 0 0)
                                       (rec-x86 (rec-form bswap.r32) 0 k0 0 0)
                                       (rec-x86-mem (rec-form mov.r32.r/m32) k1 k1 0 0)
                                       (rec-x86 (rec-form bswap.r32) 0 k1 0 0))))))
                       (t '((64 (rec-x86-mem (rec-form mov.r64.r/m64) k0 k1 0 0))
                            (128 (rec-x86-mem (rec-form mov.r64.r/m64) k0 k1 0 0)
                                 (rec-x86 (rec-form add.r/m32.imm32) 0 k1 0 8)
                                 (rec-x86-mem (rec-form mov.r64.r/m64) k1 k1 0 0)
                                 (rec-x86-ctx (rec-form mov.r/m64.r64) k1 high)))))))))))

(declaim (notinline rec-prefix-load-p))
(defun rec-prefix-load-p ()
  "true when out-of-window / misaligned native loads exit via a block prefix exit (PR #2478)"
  nil)

(defmacro define-rec-ram-read (&rest steps)
  (let* ((prefix-p (and (eq (first steps) :prefix-exit) (second steps)))
         (clean (if (eq (first steps) :prefix-exit) (cddr steps) steps)))
    `(progn
       (defun rec-prefix-load-p () ,(if prefix-p t nil))
       (defun rec-mem-read (n high)
         "The N-bit load at the address in the kept register, else the interpreter's way or prefix exit."
         (declare (type u32 n high) (ignorable high))
         (let ((k0 (aref *rec-kept* 0))
               (k1 ,(if (and (member :sext32 clean) (rec-i386-p)) '(aref *rec-kept* 1) '(rec-temp)))
               (windows 0) (past 0))
           (declare (type u8 k0 k1) (type u32 windows past) (ignorable windows past))
           ,@(ram-step-forms 'define-rec-ram-read clean)
           ,(ram-transfer clean nil))
         nil))))

(defmacro define-rec-ram-window-read (isa &key map name (prefix-exit t))
  "Define REC-MEM-READ from the RAM window table declared on ISA's DEFINE-GUEST-ADDRESS-MAP.
   When PREFIX-EXIT is true (default), out-of-window and misaligned loads exit at the instruction's prefix."
  (let* ((all (core:address-map-windows isa map))
         (w (if name
                (find name all :key (lambda (x) (getf x :name)))
                (first all))))
    (unless w
      (error "define-rec-ram-window-read: no RAM window ~@[named ~S ~]declared on DEFINE-GUEST-ADDRESS-MAP for ~S"
             name isa))
    `(define-rec-ram-read :prefix-exit ,prefix-exit ,@(core:address-window-steps w))))

(defmacro define-rec-window (prefix &rest steps)
  "Load and store plans over a wrapping data window. Only a crossing access needs the interpreter."
  (unless (and (consp (first steps)) (eq (caar steps) :wrap-window)
               (member (cdr steps) '(nil (:bswap)) :test #'equal))
    (error "define-rec-window: expected (:wrap-window base size) and optional :bswap, got ~S" steps))
  (let ((base (second (first steps))) (value (mips-rec-name prefix "WINDOW-VALUE")))
    `(defun ,(mips-rec-name prefix "EMIT-WINDOW") (at i insn prev)
       (declare (type u64 at) (type u32 i insn) (type u8 prev) (ignore prev))
       (let ((n (,(mips-rec-name prefix "WINDOW-BITS") insn))
             (store (,(mips-rec-name prefix "WINDOW-STORE-P") insn)))
         (declare (type u32 n))
         (when (> n 8) (rec-flush-dirty))
         (setq *rec-reserved* 0 *rec-nouts* 0)
         (rec-begin-insn)
         (,(mips-rec-name prefix "WINDOW-ADDR") insn t)
         (when store (,value insn t))
         (let ((k0 (aref *rec-kept* 0)) (k1 (aref *rec-kept* 1)))
           (declare (type u8 k0 k1))
           ,@(ram-step-forms 'define-rec-window steps)
           (if store
               ,(ram-transfer steps t base)
               (progn ,(ram-transfer steps nil base)
                      (setf (aref *rec-loaded* 0) k0)
                      (setq *rec-reserved* 0)
                      (rec-reserve k0)
                      (,value insn t))))
         (setq *rec-reserved* 0)
         (when (/= *rec-nouts* 0)
           (let ((dirty *rec-dirty*))
             (declare (type u64 dirty))
             (rec-x86 (rec-form jmp.rel32) 0 0 0 0)
             (let ((done *rec-pos*))
               (rec-patch-rel32 (aref *rec-outs* 0))
               (rec-emit-fallback at i insn (,(mips-rec-name prefix "STEP-ADDRESS") insn))
               (setq *rec-dirty* dirty)
               (rec-patch-rel32 done)))))
       t)))

(defmacro define-rec-ram-write (&rest steps)
  `(progn
     ,@(let ((code (find-if (lambda (st) (and (consp st) (eq (car st) :code))) steps)))
         (when code `((define-rec-lines-at ,(second code)))))
     (defun rec-ram-writes-p ()
       "may a store's way be native (DEFINE-REC-RAM-WRITE: the map gives a step)?"
       ,(if steps t nil))
     (defun rec-ram-write-temps ()
       "the scratch registers REC-MEM-WRITE holds at once, the kept two among them"
       ,(if (find-if (lambda (st) (and (consp st) (eq (car st) :code))) steps) 5 3))
     (defun rec-mem-write (n high)
       "the N-bit store of the value in the second kept register (and, N 128, the high 64 bits at HIGH, their
        offset in the state) at the address in the first: where the memory map's steps (mips.lisp) hold, else
        the interpreter's way"
       (declare (type u32 n high) (ignorable high))
       (let ((k0 (aref *rec-kept* 0)) (v (aref *rec-kept* 1)) (k1 (rec-temp)) (windows 0) (past 0))
         (declare (type u8 k0 v k1) (type u32 windows past) (ignorable k0 v windows past))
         ,@(ram-step-forms 'define-rec-ram-write steps)
         ,@(when steps
             '((case n
                 (8 (rec-x86-mem (rec-form mov.r/m8.r8) v k1 0 0))
                 (16 (rec-x86-mem (rec-form mov.r/m16.r16) v k1 0 0))
                 (32 (rec-x86-mem (rec-form mov.r/m32.r32) v k1 0 0))
                 (64 (rec-x86-mem (rec-form mov.r/m64.r64) v k1 0 0))
                 ;; the low 64 bits, then the high 64 from the state at the next 8 bytes
                 (t (rec-x86-mem (rec-form mov.r/m64.r64) v k1 0 0)
                    (rec-x86-ctx (rec-form mov.r64.r/m64) v high)
                    (rec-x86 (rec-form add.r/m32.imm32) 0 k1 0 8)
                    (rec-x86-mem (rec-form mov.r/m64.r64) v k1 0 0))))))
       nil)))

(defun rec-emit-load (at i insn prev)
  "load INSN at AT, the block's I-th, PREV the GPR a value is in flight to
   (0 none): from the machine's memory natively, else through a prefix exit
   (when REC-PREFIX-LOAD-P and host supports prefix exits) or inline interpreter fallback"
  (declare (type u64 at) (type u32 i insn) (type u8 prev))
  (let ((n (rec-load-bits insn))
        (prefix-p (and (rec-prefix-load-p) (rec-prefix-exit-host-p)))
        (dirty *rec-dirty*) (vdirty *rec-vdirty*) (br *rec-br*) (done 0))
    (declare (type u32 n vdirty done) (type u64 dirty) (type u8 br))
    (unless prefix-p (rec-flush-dirty))
    ;; the temporaries free again: REC-NATIVE-LOAD-P counted the plans
    (setq *rec-reserved* 0 *rec-nouts* 0)
    (rec-begin-insn)
    (rec-load-addr insn t)
    (rec-mem-read n (rec-load-high insn))
    ;; the value's plans
    (setf (aref *rec-loaded* 0) (aref *rec-kept* 0))
    (setq *rec-reserved* 0)
    (rec-reserve (aref *rec-kept* 0))
    (rec-host-case
      :i386 ((setf (aref *rec-loaded* 1) (aref *rec-kept* 1))
             (when (= n 64) (rec-reserve (aref *rec-kept* 1)))))
    ;; the value in flight lands on the native way only: the interpreter's way runs the load's step from the state
    ;; before it, which reads the base's old value and lands it itself (the base may be the register it lands in)
    (unless (= prev 0)
      (rec-land prev insn)
      (unless prefix-p (rec-flush-dirty)))
    (rec-load-value insn t)
    (setq *rec-reserved* 0)
    (let ((rt (rec-inflight insn)))
      (declare (type u8 rt) (ignorable rt))
      (rec-with-load-delay (rec-x86-ctx-imm (rec-form mov.r/m8.imm8) (rec-ldr-off) (wrap 8 (- rt 32)))))
    (if prefix-p
        (rec-prefix-load at i dirty vdirty *rec-native-before* (= br 2) *rec-nouts* *rec-outs*)
        (let ((saved *rec-dirty*))
          (declare (type u64 saved))
          (rec-x86 (rec-form jmp.rel32) 0 0 0 0)
          (setq done *rec-pos*)
          ;; the interpreter's way; after it the aliases are what the state
          ;; holds, so the native way's dirty ones stay right; sync any
          ;; non-delay-slot scratchpad/device load back into block stage and lfv
          (dotimes (k *rec-nouts*) (rec-patch-rel32 (aref *rec-outs* k)))
          (rec-access-fallback at i insn)
          (rec-with-load-delay
            (let ((rt (rec-inflight insn)))
              (when (and (/= rt 0) (/= (wrap 8 (- rt 32)) 0) (/= *rec-br* 2))
                (rec-begin-insn)
                (let ((t0 (rec-temp)))
                  (rec-x86-ctx (rec-form mov.r64.r/m64) t0 (rec-ldv-off))
                  (rec-x86-ctx (rec-form mov.r/m64.r64) t0 (rec-lfv-off))
                  (rec-stage-out t0))
                (rec-x86-ctx-imm (rec-form mov.r/m8.imm8) (rec-ldr-off) 0))))
          (setq *rec-dirty* saved)
          (rec-patch-rel32 done))))
  t)

;;; ---- an instruction's own interpreter entry ---------------------------------------------------------------
;;; (define-mips-rec-steps M ENTRY BODY [:prefix P] [:pos T] [:fetch T]): for each instruction of model M (a keyword), an
;;; entry (C name p_<index>, P's name in lower case: rec_step_<index> by default) of (cpu insn pos), or of (cpu
;;; insn) with :pos nil, whose word was decoded when its block was translated: BODY, a macro of one form, around
;;; the instruction's function as M's step runs it (exec.lisp, MIPS-INSN-STEP: no decoding switch);
;;; and P-ADDRESS (REC-STEP-ADDRESS), which gives it, or ENTRY (the machine's step that fetches and decodes) for a
;;; word that no instruction decodes, counted in *REC-DECODING-STEPS* (the interpreter calls translated to the
;;; step that decodes). FETCH keeps the fetch for a bus that charges it or translates the address. A translated
;;; word is valid until a write drops its block. Each machine still supplies the whole step for the reference.

(declaim (type u64 *rec-decoding-steps* *rec-calls-run*))
(defparameter *rec-calls-run* 0 "interpreter calls blocks made at run time (a machine's BODY counts them)")
(defparameter *rec-decoding-steps* 0 "interpreter calls translated to the step that decodes, not to an own entry (above)")

(defmacro define-mips-rec-steps (m entry body &key (prefix "REC-STEP") (pos t) fetch)
  (let* ((isa (isa.mips:mips-model-isa m))
         (insns (isa-insn-list isa))
         (decode (intern (format nil "~A-DECODE" (symbol-name m)) :isa.mips))
         (c (substitute #\_ #\- (string-downcase prefix))))
    (flet ((name (i) (intern (format nil "~A/~A" prefix (symbol-name (insn-name i))) :rec)))
      `(progn
         ,@(loop for i in insns
                 collect `(define-entry ,(name i) ,(format nil "~A_~D" c (insn-index i))
                              ,(if pos '(cpu insn pos) '(cpu insn))
                            (declare (type isa.mips::mips cpu) (type u32 insn ,@(when pos '(pos))))
                            (,body (isa.mips::mips-insn-step ,m ,(insn-name i) ,fetch))))
         (defun ,(intern (format nil "~A-ADDRESS" prefix) :rec) (insn)
           "the interpreter entry for INSN: its instruction's own, else the step that decodes (above)"
           (declare (type u32 insn))
           (case (,decode insn)
             ,@(loop for i in insns
                     collect `(,(insn-index i) (entry-address ,(name i))))
             (t (setq *rec-decoding-steps* (+ *rec-decoding-steps* 1))
                (entry-address ,entry))))))))

(define-mips-block-glue rec :step-address rec-step-address :cpu t
  :access-p rec-native-access-p :count-access rec-access-count :emit-access rec-emit-access)

;; the summary's MIPS part (block.lisp's REC-SAY-BLOCKS before it): the code lines dropped (DEFINE-REC-CODE-CHECK)
;; and the branches in blocks (DEFINE-MIPS-BLOCK-GLUE's counts)
(defmacro rec-say-mips-code ()
  '(progn (host-write-string ", lines dropped ") (host-write-udec *rec-dropped*)
          (host-write-string ", branches ") (host-write-udec *rec-branches*)
          (host-write-string " (native slots ") (host-write-udec *rec-slots-native*) (host-write-string ")")
          nil))

;; (define-rec-self-loop RAM-BYTES): REC-SELF-LOOP, whether the code at a pc is a branch to itself whose delay slot
;; is the canonical NOP (word 0, SLL r0, r0, 0) -> 0: none; 1: an unconditional one; 2: a conditional one. What
;; the branch is comes from the blocks' own reading of it (REC-BRANCH-KIND, REC-BRANCH-TARGET); the machine gives
;; REC-PHYS (where a block may start) and RAM-BYTES, its RAM's size (a form). A run loop runs such a loop's
;; instructions at once (the N64's CPU-STEPS).
(defmacro define-rec-self-loop (ram-bytes)
  `(defun rec-self-loop (pc)
     "0: the code at PC is no self-loop; 1: an unconditional one; 2: a conditional one (mips.lisp)"
     (declare (type u64 pc))
     (let ((p (rec-phys pc)))
       (if (and (/= p #xFFFFFFFF) (< (+ p 4) ,ram-bytes) (= (isa.mips::mips-bus-read32 (+ p 4)) 0))
           (let* ((w (isa.mips::mips-bus-read32 p)) (kind (rec-branch-kind w)))
             (if (and (/= kind 0) (= (logand kind 8) 0) (= (rec-branch-target w (wrap 32 pc)) (wrap 64 (sext 32 pc))))
                 (if (= (logand kind 3) 2) 1 2)
                 0))
           0))))
