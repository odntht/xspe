;;;; regmap.lisp - the host register map mechanism of recompiled code.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; One table per guest says what every host register is for inside its
;;;; recompiled code (docs/rec.md); (define-regmap guest table :state type)
;;;; installs it for the guest GUEST (a keyword, as define-rec-guest names
;;;; it), checks it, and makes the run-time tables the emitter reads; or
;;;; (define-derived-regmap guest :state type ...) computes the table from the
;;;; host's registers, its ABI and the roles (REGMAP-DERIVE, below), with what
;;;; the pair pins. The host is a key of *REC-HOST-LAYERS* (x86-64 when the
;;;; table's :host is absent; IA-32, A64, RV64). Guests that share a build (the PS3's PPU and SPU) share the
;;;; roles every block's trampolines use (:membase, :context, :scratch,
;;;; :vec-scratch): a second guest's table that differs there is refused, with
;;;; both; each keeps its own aliases (src/rec/guest.lisp), and the map's
;;;; other keys below are the first guest's. Roles:
;;;;
;;;;   :membase    guest memory: the base of the flat mapping of the guest's
;;;;               address space (a one-level page table); loads and stores
;;;;               are [membase + address]
;;;;   :context    the runtime context: the guest state struct; guest
;;;;               registers that are not hot live there
;;;;   :gpr-alias  hot guest GPRs of a block, chosen per block by use count
;;;;   :stack-host the host address of the guest's stack pointer (guest
;;;;               memory's base plus the pointer's offset in the RAM its stack
;;;;               lives in), where the machine declares a well-behaved stack
;;;;               (XSPE_MACHINE_ABI, XSPE_MACHINE_STACK_RAM): an access at a
;;;;               fixed offset from the guest's stack pointer is one host
;;;;               access at that offset from it. Which host register is the
;;;;               two ABIs' fact (REGMAP-STACK-HOST), not the map's choice
;;;;   :vec-scratch  pinned for x86 forms that need a fixed vector operand
;;;;   :vec-alias  hot guest vector registers (none until vec.lisp keeps one)
;;;;   :scratch    the allocator's temporaries, dead at the end of each
;;;;               guest instruction, taken in this order (the caller-saved
;;;;               first: a block saves rbx and rbp only when it needs that
;;;;               many); rax and rdi are also the call sequence's. A
;;;;               register also in :gpr-alias is a temporary in a block
;;;;               whose instructions need that many at once, else an alias
;;;;               (emit.lisp, rec-choose-hot)
;;;;   :gpr-bits   (not a role) the width of a guest GPR in its state struct,
;;;;               64 when absent; a narrower one is loaded zero-extended
;;;;   :pc-bits    (not a role) the width of its pc and npc, 64 when absent
;;;;   :slot-shift (not a role) the block table hashes the block's key from
;;;;               this bit (the instructions' alignment; 2 when absent: words)
;;;;   :slot-bits  (not a role) the block table has 2^this slots, 21 bytes
;;;;               each (block.lisp); 20 when absent (21 MiB)
;;;;   :host       (not a role) :x86-64 (when absent) or :i386: the register
;;;;               names, the forms' widths and the calling convention (SysV
;;;;               AMD64: arguments in rdi, rsi; cdecl: on the stack)
;;;;   :gprs       (not a role) the guest GPR numbers the emitter places, 32
;;;;               when absent (a VR4300's or a PPU's on IA-32: 64, two
;;;;               halves each; a guest's own map's, for its context)
;;;;   :vec-files  (not a role) the guest's 128-bit register files (DEFREGS
;;;;               names) whose elements a block may hold in vector aliases,
;;;;               as 128-bit state slots (vec.lisp, gen.lisp's
;;;;               *REC-GEN-VEC-FILES*); none when absent
;;;;   :held       (not a role) the first this many of them host registers
;;;;               may hold; all of them when absent (the C bitcode's 256:
;;;;               the dirty mask has a bit per alias register, not per GPR).
;;;;               The rest are read and written in the state
;;;;
;;;; On IA-32 there are 7 registers: no membase (a guest address's host
;;;; offset is the displacement's base, HOST-EA's window, or an access is a
;;;; call: the machine's bus), and the call sequence's registers are EAX
;;;; (the result) and those cdecl lets a callee clobber, EAX ECX EDX.

(in-package :rec)

(eval-when (:compile-toplevel :load-toplevel :execute)

  (defvar *rec-regmap* nil "the first guest's register map: ((role register...) ...), its shared roles every guest's")
  (defvar *rec-regmaps* nil "((guest . map) ...), in the order the guests declared them")
  (defvar *rec-guest-states* nil "((guest . state type) ...): each guest's state, whose DEFREGS and DEFCONTROL it is")

  (defparameter *rec-shared-roles* '(:membase :context :scratch :vec-scratch)
    "the roles every guest's blocks share: the trampolines and the emitter use them")


  (defun regmap-value (key default)
    "the guest's value KEY of the map (:gpr-bits: the width of its GPRs in
     its state, :pc-bits: of its pc and npc), DEFAULT when it gives none"
    (let ((e (assoc key *rec-regmap*))) (if e (second e) default)))

  (defun rec-host-key () (regmap-value :host :x86-64))

  (defun rec-i386-p () (eq (rec-host-key) :i386))

  (defun rec-a64-p () (eq (rec-host-key) :a64))

  (defun host-gpr-names ()
    "the host's general registers by number: its ISA's (src/core/abi.lisp, DEFABI-ISA)"
    (abi-isa-names (abi (host-abi) :isa) :gprs))

  (defun host-abi ()
    "the host's calling convention (src/core/abi.lisp): System V AMD64, System V i386 (cdecl), AAPCS64"
    (abi-of-host (rec-host-key)))

  (defun host-callee-saved ()
    "what a called C function must preserve: the host ABI's callee-saved registers (on A64 X19 to X28: X29, the
     frame pointer, and X30, the link register, are the frame's, emita64.lisp)"
    (abi (host-abi) :callee-saved))

  (defun host-reg-number (name)
    "the encoding number of host register NAME (a GPR or an xmm)"
    (let ((s (symbol-name name)))
      (or (position s (host-gpr-names) :test #'string=)
          (and (> (length s) 3) (string= (subseq s 0 3) "XMM") (parse-integer s :start 3))
          (error "~S is not a register of the host ~(~A~)" name (rec-host-key)))))

  ;; The guest's stack pointer in a host register (docs/rec.md, "Host registers"; docs/relaxations.md, "The guest
  ;; stack is always ours"). A host has two registers its ABI gives the stack: the stack pointer, and the frame
  ;; pointer, which the ABI lets code omit (:fp-optional): blocks keep no frame, so it is free. The host's stack
  ;; pointer holds the guest's only where blocks run their host calls (the interpreter's steps, the machine's
  ;; devices) on a stack of the host's own, switched around each: no emitter does yet, so it is the host's frame
  ;; pointer, which the host ABI also makes callee-saved, so that it lives across those calls. A guest whose ABI
  ;; or whose machine declares no stack the recompiler addresses directly has none.
  (defun regmap-stack-host (host)
    "the host register (a name) that holds the guest stack pointer's host address on HOST (:x86-64 :i386 :a64), nil
     when the build's machine declares no direct stack or the host ABI frees no register for it"
    (let ((guest (abi-of-build)) (ram (getf (find-model 'build nil) :stack-ram)) (h (abi-of-host host)))
      (and guest ram (not (host-layer host :byte-regs)) (abi guest :sp) (abi h :fp-optional)
           (member (abi h :fp) (abi h :callee-saved) :test #'string=)
           (abi h :fp))))

  ;; ---- the map derived from the host's description ----------------------------------------------------------
  ;;
  ;; A pair's map is computed (REGMAP-DERIVE, DEFINE-DERIVED-REGMAP) from three things: the host's general
  ;; registers (DEFABI-ISA), its ABI (src/core/abi.lisp: the stack and frame pointers, the link, the reserved
  ;; registers, the arguments and results, the callee-saved set) and the roles above. Besides those, a host's
  ;; recompiler layer has a few facts of its own, *REC-HOST-LAYERS*. The rule, for a host whose roles a register
  ;; may take in encoding order (REGMAP-ALLOCATABLE: its GPRs less the ABI's fixed ones, the link and the layer's
  ;; own):
  ;;
  ;;   - the lowest-numbered are the scratch registers: as many as leave *REGMAP-SCRATCH-WANT* of them after the
  ;;     aliases, the most used of a block's registers, cheapest to encode (x86-64: 0 to 7 need no REX); taken
  ;;     first those the call sequence does not write, then the argument and result registers, then the
  ;;     callee-saved (a block saves one only when it needs that many temporaries)
  ;;   - the next are the membase (where the layer has one) and the context
  ;;   - the rest, up to the top, the GPR aliases, *REGMAP-ALIAS-MOST* at most; none for a guest whose GPRs a
  ;;     host register does not hold (wider than 64 bits: GUEST-CONTEXT)
  ;;   - :stack-host, for a guest whose glue keeps it (REGMAP-STACK-HOST, the ABI's frame pointer), leaves the
  ;;     role the rule gave it
  ;;   - the vector roles come from the host ISA's register file of vectors (the layer's :vector-file): its
  ;;     registers an encoding names (REGS-REACHED, the ISA's DEFREACH) for the host's model, less those of
  ;;     which the ABI keeps any bit across a call (ABI-CALLEE-SAVED-SLOTS). :vec-scratch those every
  ;;     encoding names; :vec-alias, for a guest whose GPRs are vectors (128 bits), those only the widest
  ;;     names (the layer's :alias :wide: x86-64's xmm16-xmm31 with AVX-512VL). A layer whose every encoding
  ;;     names them all (:alias :top: A64) keeps its top *REGMAP-ALIAS-MOST* as the vector aliases
  ;;     (HOST-VECTOR-SPLIT); its blocks keep them for any guest (vec.lisp), so its maps name neither
  ;;
  ;; A pair constrains the rule's roles (REGMAP-CONSTRAIN), each constraint with its reason:
  ;;
  ;;   (:hard role (register ...) reason)          the role's registers, as given: the rule's are replaced
  ;;   (:prefer role (register ...) weight reason)  each register is worth WEIGHT (a non-negative integer,
  ;;                                                finite) more in ROLE
  ;;
  ;; A register stays in the role the rule gives it, worth 1 there, unless the preferences make another role
  ;; worth more: no preference keeps the rule's map. A :prefer names a role of several registers (:gpr-alias,
  ;; :scratch, :vec-scratch, :vec-alias); the hard constraints apply last. The map is checked as any other
  ;; (CHECK-REGMAP), and the roles the guests of a build share stay the same in each (INSTALL-REGMAP).

  (defparameter *rec-host-layers*
    '((:x86-64 :name "x86-64" :word-bits 64 :cmake-host :x86 :isel-host :x86 :layer "emitx86.lisp" :membase t :bulk-mem t :lcode-chain t :min-scratch 6
               ;; xmm16..xmm31: only an EVEX form names them (src/isa/x86/state.lisp, DEFREACH), on a host
               ;; with AVX-512VL
               :vector-file (:package "ISA.X86" :state "X86" :file "XMM" :prefix "XMM" :model "HOST" :alias :wide)
               ;; a constant at [rip + disp32] is 3 bytes longer than at [register + disp8]; the register takes
               ;; LEA r64, [rip + disp32], and a PUSH and a POP where the block did not save it
               :pool-base (3 9))
      ;; no membase: a guest address's host offset is the displacement's base, HOST-EA's window, or a call;
      ;; only EAX..EBX have 8-bit low forms (SETcc), and ESI/EDI double as hot aliases or overflow scratch
      (:i386 :name "IA-32" :word-bits 32 :cmake-host :i386 :isel-host :i386 :layer "emitx86.lisp" :membase nil :bulk-mem nil :lcode-chain nil :min-scratch 3
             :slot-bits 16 :byte-regs ("EAX" "ECX" "EDX" "EBX") :overlap-scratch t)
      ;; X0 the calls' argument and result, X29 and X30 the frame record's (emita64.lisp)
      (:a64 :name "A64" :word-bits 64 :cmake-host :a64 :isel-host :a64 :layer "emita64.lisp" :membase t :bulk-mem t :lcode-chain t :min-scratch 6 :own ("X0" :fp :link)
            :vector-file (:package "ISA.A64" :state "A64" :file "VREG" :prefix "V" :alias :top))
      ;; X5/X6 emitter scratch (t0/t1), X10 call arg0/result (a0), X8 (s0/fp) and X1 (ra) frame record (emitrv64.lisp)
      (:rv64 :name "RV64" :word-bits 64 :cmake-host :rv64 :isel-host :rv64 :layer "emitrv64.lisp" :membase t :bulk-mem nil :lcode-chain nil :min-scratch 6
             :own ("X5" "X6" "X10" :fp :link))
      ;; R0 volatile/LR temp (RA=0 reads literal 0), R3 call arg0/result, R11/R12 emitter scratch (emitppc.lisp)
      (:ppc :name "PPC64" :word-bits 64 :cmake-host :ppc :isel-host :ppc :layer "emitppc.lisp" :membase t :bulk-mem nil :lcode-chain nil :min-scratch 6
            :own ("R0" "R3" "R11" "R12") :big-endian t
            :vector-file (:package "ISA.PPC" :state "PPU" :file "VR" :prefix "V" :alias :pool)))
    "the recompiler's host layers' own facts, by host key: :word-bits the integer register width; :cmake-host the build/file tag; :isel-host the
     isel pair suffix; :membase whether its maps keep one; :bulk-mem whether the host layer emits inline bulk
     memory plans (REC-EMIT-BULK-MEM); :lcode-chain whether local-code tables chain across per-instance cells;
     :big-endian whether a state slot's low part is at its end (REC-LOW-PART-OFF);
     :min-scratch the scratch registers its plans need
     at least; :own the GPRs (names, or :fp :link, the ABI's) its blocks keep for themselves, no role's;
     :vector-file the host ISA's file of vector registers (:package, :state and :file its DEFREGS, :prefix
     their names', :model the host's model where the encodings depend on one) and which of them are the
     vector aliases (:alias, HOST-VECTOR-SPLIT);
     :pool-base, where a register that points into the block's constants makes their reads shorter: the bytes a
     read saves, and the bytes the register costs a block (REC-CHOOSE-POOL-BASE)")

  (defparameter *regmap-scratch-want* 8
    "the scratch registers a derived map keeps before it gives a register to an alias: the plans' temporaries (at
     least the layer's :min-scratch) and room for a fixed operand's copy")

  (defparameter *regmap-alias-most* 8
    "the most GPR aliases a derived map gives: a block runs at most 64 instructions, and its hot registers are
     those used twice or more (emit.lisp, REC-CHOOSE-HOT)")

  (defun host-layer (host key)
    "the fact KEY of HOST's recompiler layer (*REC-HOST-LAYERS*)"
    (getf (cdr (or (assoc host *rec-host-layers*)
                   (error "no recompiler host layer ~S (*rec-host-layers*: ~{~S~^ ~})" host
                          (mapcar #'car *rec-host-layers*))))
          key))

  (defun rec-low-part-off (slot-bytes bytes)
    "where the low BYTES of a state slot of SLOT-BYTES are in it: its start, on a big-endian host its end"
    (if (host-layer (rec-host-key) :big-endian) (- slot-bytes bytes) 0)))

(defmacro rec-low-part-bits (slot-bits read-bits)
  "byte offset of the low READ-BITS inside a SLOT-BITS state slot: 0 on little-endian hosts, (slot-read)/8 on big-endian"
  (if (host-layer (rec-host-key) :big-endian)
      `(let ((sb ,slot-bits) (rb ,read-bits))
         (declare (type u32 sb rb))
         (if (> sb rb) (ash (- sb rb) -3) 0))
      0))

(eval-when (:compile-toplevel :load-toplevel :execute)

  (defun host-layer-own (host)
    "the GPRs (names) HOST's layer keeps for its blocks, no role's"
    (let ((a (abi-of-host host)))
      (mapcar (lambda (r) (if (keywordp r) (abi a r) r)) (host-layer host :own))))

  (defun host-call-regs (host)
    "the GPRs (names) a block's calls write that a map keeps scratch: the ABI's first integer result and first
     integer argument; where it passes no argument in a register (cdecl), each register a callee may clobber;
     less the layer's own"
    (let* ((a (abi-of-host host))
           (regs (if (abi-args a :int)
                     (list (first (abi-results a :int)) (first (abi-args a :int)))
                     (remove-if (lambda (r) (member r (abi a :callee-saved) :test #'string=))
                                (regmap-allocatable host)))))
      (remove-if (lambda (r) (member r (host-layer-own host) :test #'string=))
                 (remove-duplicates regs :test #'string= :from-end t))))

  (defun regmap-allocatable (host)
    "the GPRs (names) of HOST a role may take, in encoding order: its ISA's, less those its ABI fixes (the stack
     pointer, the reserved, a frame pointer code may not omit), its link register and its layer's own"
    (let* ((a (abi-of-host host))
           (out (append (abi-fixed-regs a) (and (stringp (abi a :link)) (list (abi a :link))) (host-layer-own host))))
      (remove-if (lambda (r) (member r out :test #'string=)) (abi-isa-names (abi a :isa) :gprs))))

  (defun host-vector-state (host)
    "the state type of HOST's vector file (the layer's :vector-file), nil when the layer has none or its ISA is
     not loaded"
    (let* ((v (host-layer host :vector-file)) (p (and v (find-package (getf v :package)))))
      (and p (let ((st (find-symbol (getf v :state) p))) (and st (find-regs st nil) st)))))

  (defun host-vector-split (host)
    "-> (values every wide alias): the numbers of HOST's vector registers (the layer's :vector-file) a block may
     take: those every encoding names (REGS-REACHED :every) and those only the widest names, for the host's
     model, less those of which the host ABI keeps any bit (ABI-CALLEE-SAVED-SLOTS); and the vector aliases of
     the layer's own (:alias :top: the top *REGMAP-ALIAS-MOST* of EVERY, which then keeps the rest). Nil when
     the layer has no vector file or its ISA is not loaded"
    (let* ((v (host-layer host :vector-file)) (st (host-vector-state host)))
      (when st
        (let* ((file (find-symbol (getf v :file) (getf v :package)))
               (m (and (getf v :model) (find-symbol (getf v :model) (getf v :package))))
               (mkeys (if (getf v :model) (list :model (and m (find-model m nil) m)) nil))
               (kept (mapcar #'first (abi-callee-saved-slots (abi-of-host host) st)))
               (free (lambda (ns) (remove-if (lambda (n) (member (regs-unit st file n) kept)) ns)))
               (all (funcall free (apply #'regs-reached st file mkeys)))
               (every (funcall free (apply #'regs-reached st file :every t mkeys)))
               (wide (remove-if (lambda (n) (member n every)) all)))
          (ecase (getf v :alias)
            ;; :wide — extra aliases are the wider-encoding regs only (x86-64 AVX-512VL)
            ;; :pool — all uniform volatile regs form one shared scratch/alias pool; vec.lisp dynamically
            ;;         gives (N - *rec-vtemps-max*) unused scratch regs to block aliases with no fixed split
            ((:wide :pool) (values every wide nil))
            (:top (let ((na (min *regmap-alias-most* (max 0 (- (length every) *regmap-scratch-want*)))))
                    (values (subseq every 0 (- (length every) na)) wide (subseq every (- (length every) na))))))))))

  (defun host-vector-names (host numbers)
    "the names of HOST's vector registers NUMBERS (the layer's :vector-file's :prefix)"
    (let ((p (getf (host-layer host :vector-file) :prefix)))
      (mapcar (lambda (n) (format nil "~A~D" p n)) numbers)))

  (defun host-wide-vectors-p (host)
    "whether the build's model of HOST has vector registers only the widest encoding names"
    (and (nth-value 1 (host-vector-split host)) t))

  (defun regmap-without (r names)
    (if r (remove r names :test #'string=) names))

  (defun regmap-symbols (names)
    "register NAMES as the maps write them: symbols of REC"
    (mapcar (lambda (r) (intern (string-upcase r) :rec)) names))

  (defparameter *regmap-roles* '(:membase :context :stack-host :gpr-alias :vec-scratch :vec-alias :scratch)
    "the roles of a map")

  (defparameter *regmap-set-roles* '(:gpr-alias :scratch :vec-scratch :vec-alias)
    "the roles of several registers, which a :prefer constraint may name")

  (defun regmap-check-constraint (c)
    "C, a constraint (:hard role (register ...) reason) or (:prefer role (register ...) weight reason), checked"
    (flet ((bad (why) (error "regmap-derive: the constraint ~S ~A" c why)))
      (unless (and (consp c) (member (car c) '(:hard :prefer))) (bad "is neither (:hard ...) nor (:prefer ...)"))
      (destructuring-bind (kind role regs &rest more) c
        (let ((reason (car (last more))))
          (unless (and (stringp reason) (plusp (length reason)))
            (bad (format nil "of ~S gives no reason (~(~S~) role (register ...) ~Areason)"
                         role kind (if (eq kind :prefer) "weight " "")))))
        (unless (member role *regmap-roles*) (bad (format nil "names ~S, not a role" role)))
        (unless (and (listp regs) (every #'symbolp regs)) (bad "gives no list of registers"))
        (when (eq kind :hard)
          (unless (= (length more) 1) (bad "is not (:hard role (register ...) reason)")))
        (when (eq kind :prefer)
          (unless (= (length more) 2) (bad "is not (:prefer role (register ...) weight reason)"))
          ;; a weight is a count, never an infinity: a pin is a hard constraint of its own kind
          (unless (and (integerp (first more)) (>= (first more) 0))
            (bad (format nil "gives the weight ~S: a weight is a non-negative integer (a pin is :hard)" (first more))))
          (unless (member role *regmap-set-roles*)
            (bad (format nil "prefers ~S, a role of one register: give it as :hard" role)))))))

  (defun regmap-constrain (roles constraints)
    "ROLES ((role register ...) ...), the rule's, with CONSTRAINTS (the header): each register in the role worth
     the most to it (the rule's 1, and its preferences' weights; a tie keeps the rule's role), then the hard
     constraints' roles as they give them"
    (mapc #'regmap-check-constraint constraints)
    (let ((roles (mapcar #'copy-list roles))
          (prefs (remove :hard constraints :key #'car)))
      (flet ((worth (r role)
               (+ (if (member r (cdr (assoc role roles)) :test #'string=) 1 0)
                  (loop for (nil prole regs w) in prefs
                        when (and (eq prole role) (member r (mapcar #'symbol-name regs) :test #'string=))
                          sum w))))
        (dolist (r (remove-duplicates (loop for c in prefs append (mapcar #'symbol-name (third c)))
                                      :test #'string= :from-end t))
          (let* ((now (find-if (lambda (e) (member r (cdr e) :test #'string=)) roles))
                 (best (car now)) (most (if now (worth r (car now)) 0)))
            (dolist (role *regmap-set-roles*)
              (when (> (worth r role) most) (setq best role most (worth r role))))
            (unless (eq best (car now))
              (when now (setf (cdr now) (remove r (cdr now) :test #'string=)))
              (if (assoc best roles)
                  (setf (cdr (assoc best roles)) (append (cdr (assoc best roles)) (regmap-symbols (list r))))
                  (setq roles (append roles (list (cons best (regmap-symbols (list r)))))))))))
      (dolist (c constraints roles)
        (when (eq (car c) :hard)
          (let ((e (cons (second c) (regmap-symbols (mapcar #'symbol-name (third c))))))
            (if (assoc (car e) roles)
                (setf (cdr (assoc (car e) roles)) (cdr e))
                (setq roles (append roles (list e)))))))))

  (defun regmap-derive (host &key (gpr-alias t) stack-host vec-alias wide-vectors pins constraints keys)
    "the register map of a guest on HOST by the rule above: GPR-ALIAS whether the guest's GPRs take aliases,
     STACK-HOST the register (a name) of :stack-host or nil, VEC-ALIAS whether its GPRs are vectors,
     WIDE-VECTORS whether the host has the wide vector registers; CONSTRAINTS ((:hard role (register ...)
     reason) (:prefer role (register ...) weight reason) ...) on the rule's roles (REGMAP-CONSTRAIN); PINS
     ((role (register ...) reason) ...) the hard ones as the maps wrote them before; KEYS ((key value) ...) the
     map's other keys (:gpr-bits, :pc-bits ...)"
    (let* ((a (abi-of-host host))
           (p (regmap-allocatable host))
           (bases (if (host-layer host :membase) '(:membase :context) '(:context)))
           (n (length p))
           (byte-regs (host-layer host :byte-regs))
           (overlap (host-layer host :overlap-scratch))
           (na (max 0 (min *regmap-alias-most* (- n (length bases) *regmap-scratch-want*))))
           (ns (- n (length bases) na))
           (low (if byte-regs
                    (remove-if-not (lambda (r) (member r byte-regs :test #'string=)) p)
                    (subseq p 0 ns)))
           (rest-p (and byte-regs (remove-if (lambda (r) (member r byte-regs :test #'string=)) p)))
           (base-regs (if byte-regs (subseq rest-p 0 (length bases)) (subseq p ns (+ ns (length bases)))))
           (top (if byte-regs (subseq rest-p (length bases)) (subseq p (+ ns (length bases)))))
           (call (append (abi-args a :int) (abi-results a :int)))
           (saved (abi a :callee-saved))
           (scratch (if byte-regs
                        (if overlap (append low top) low)
                        (append (remove-if (lambda (r) (or (member r call :test #'string=) (member r saved :test #'string=)))
                                           low)
                                (remove-if-not (lambda (r) (and (member r call :test #'string=)
                                                                (not (member r saved :test #'string=))))
                                               low)
                                (remove-if-not (lambda (r) (member r saved :test #'string=)) low))))
           ;; a layer whose maps name the vector roles: one whose every encoding does not name all its vectors
           (vfile (let ((v (host-layer host :vector-file))) (and v (eq (getf v :alias) :wide) v)))
           (roles
             (append
              (mapcar #'list bases base-regs)
              (and stack-host (list (list :stack-host stack-host)))
              (and gpr-alias (list (cons :gpr-alias (regmap-without stack-host top))))
              (and vfile
                   (multiple-value-bind (every wide) (host-vector-split host)
                     (unless (host-vector-state host)
                       (error "regmap-derive: ~A's vector file ~A is not loaded (~A)" (host-layer host :name)
                              (getf vfile :file) (getf vfile :package)))
                     (list (cons :vec-scratch (host-vector-names host every))
                           (cons :vec-alias (and vec-alias wide-vectors (host-vector-names host wide))))))
              (list (cons :scratch (regmap-without stack-host scratch)))))
           (roles (mapcar (lambda (e) (cons (car e) (regmap-symbols (cdr e)))) roles)))
      (dolist (pin pins)
        (destructuring-bind (role regs &optional reason) pin
          (declare (ignore regs))
          (unless (and (stringp reason) (plusp (length reason)))
            (error "regmap-derive: the pin of ~S gives no reason (a pin is (role (register ...) reason))" role))))
      (append (regmap-constrain roles (append constraints (mapcar (lambda (pin) (cons :hard pin)) pins)))
              (and (not (eq host :x86-64)) (list (list :host host)))
              keys)))

  (defun regmap-guest-gpr-bits (state &optional isa)
    "the width of the GPR file (DEFREGS :role :gpr) of the guest state STATE (under ISA when its width
     depends on the model), 0 when STATE has no :gpr file, nil when STATE is nil"
    (and state
         (let ((g (find :gpr (find-regs state) :key #'rf-role)))
           (if g
               (let ((w (rf-width g)))
                 (if (integerp w)
                     w
                     (let ((core::*isa-context* (or isa state)))
                       (core::static-value w nil))))
               0))))

  (defun guest-regmap (guest)
    (or (cdr (assoc guest *rec-regmaps*)) (error "no register map for the guest ~S (define-regmap)" guest)))

  (defun guest-regmap-numbers (guest role)
    (mapcar #'host-reg-number (cdr (assoc role (guest-regmap guest)))))

  (defun state-slot (state accessor)
    "the slot of STATE's struct that ACCESSOR (STATE-SLOT) reads"
    (let ((s (symbol-name accessor)) (p (concatenate 'string (symbol-name state) "-")))
      (unless (and (> (length s) (length p)) (string= p (subseq s 0 (length p))))
        (error "~S is not an accessor of ~S" accessor state))
      (intern (subseq s (length p)) (symbol-package state))))

  (defun guest-context (guest)
    "what the emitter reads of GUEST, from its declarations: its GPR file
     (DEFREGS :role :gpr; held in host GPRs only when 64 bits wide or less:
     :gprs is then its count, else 0; :held the first of them host registers
     may hold, the map's :held or all), the file named FPR if there is one,
     its pc and npc (DEFCONTROL; slots the smallest unsigned of :addr-width
     bits) and its map's aliases"
    (let* ((state (or (cdr (assoc guest *rec-guest-states*))
                      (error "the guest ~S has no :state (define-regmap)" guest)))
           (gpr (find :gpr (find-regs state) :key #'rf-role))
           (width (if gpr (rf-width gpr) 8))
           (fpr (regs-file state 'fpr nil))
           (c (find-control state))
           (aw (getf c :addr-width))
           ;; a map that holds a register as halves (:gprs, :gpr-bits: the PPU on IA-32) says so itself
           (map (cdr (assoc guest *rec-regmaps*)))
           (mgprs (second (assoc :gprs map)))
           (mheld (second (assoc :held map)))
           (mbits (second (assoc :gpr-bits map)))
           (gprs (cond ((null gpr) 0) (mgprs) ((<= width 64) (rf-count gpr)) (t 0))))
      (unless (integerp width) (error "~S's GPR file has a width of the model's (~S): not yet" state width))
      (when (and mheld (not (and (integerp mheld) (<= 0 mheld gprs))))
        (error "the map of ~S gives :held ~S: host registers hold at most its ~D GPRs" guest mheld gprs))
      (list :state state
            :gprs gprs
            :gpr-count (if gpr (rf-count gpr) 0)
            :gpr-slot-bytes (floor width 8)
            :held (or mheld gprs)
            :vgprs (if (and gpr (= (or mbits width) 128)) (rf-count gpr) 0)
            :gpr-bytes (floor (or mbits width) 8)
            :gpr-slot (and gpr (state-slot state (rf-slot gpr)))
            :fpr-slot (and fpr (state-slot state (rf-slot fpr)))
            :pc-slot (state-slot state (car (getf c :pc)))
            :npc-slot (state-slot state (car (getf c :npc)))
            :pc-bytes (cond ((<= aw 8) 1) ((<= aw 16) 2) ((<= aw 32) 4) (t 8))
            :insn-bytes (getf c :insn-bytes)
            :aliases (guest-regmap-numbers guest :gpr-alias)
            ;; its 128-bit files a block may hold in vector aliases (gen.lisp, *REC-GEN-VEC-FILES*)
            :vec-files (cdr (assoc :vec-files map)))))

  (defun regmap (role)
    (or (cdr (assoc role *rec-regmap*)) (error "no register has role ~S" role)))

  (defun regmap-opt (role)
    "the registers of ROLE, nil when the map gives it none"
    (cdr (assoc role *rec-regmap*)))

  (defvar *rec-statics* nil
    "the guest's static values besides its fields and PC, which its plans
     and guards name, as ((symbol form) ...): FORM, a run-time global the
     translator sets, gives the value when an instruction is translated
     (AArch32's ITSTATE)")

  (defvar *rec-note-slots* nil
    "the state slots whose field writes and reads the emitters' count pass
     notes (emit.lisp, REC-NOTE-FIELD-WRITE), as their plans name them:
     AArch32's CPSR, whose flags its glue follows through a block")

  (defun regmap-numbers (role) (mapcar #'host-reg-number (regmap role)))

  (defun regmap-numbers-opt (role) (mapcar #'host-reg-number (regmap-opt role)))

  ;; the map's invariants: the GPR roles do not overlap, the stack pointer
  ;; has none, the call sequence's registers are scratch (HOST-CALL-REGS:
  ;; x86-64 rax, the callee's address and the result, and rdi, the argument;
  ;; IA-32 EAX ECX EDX, which a cdecl callee may clobber), and the host
  ;; layer's own registers have none (A64: X0, the frame's X29 and X30)
  (defun check-regmap ()
   ;; a guest may have no GPR aliases (its GPRs wider than a host register)
   ;; a register may be both an alias and a scratch one: the block's need of temporaries decides
   ;; which it is (emit.lisp, rec-choose-hot)
   (let ((gprs (append (regmap-opt :membase) (regmap :context) (regmap-opt :stack-host)
                       (remove-if (lambda (r) (member (symbol-name r) (mapcar #'symbol-name (regmap :scratch))
                                                      :test #'string=))
                                  (regmap-opt :gpr-alias))
                       (regmap :scratch)))
         (host (rec-host-key)))
    (unless (member host (abi-hosts))
      (error "*rec-regmap*: no host ~S (the hosts: the ISAs of the ABIs that declare :host, ~{~S~^ ~})"
             host (abi-hosts)))
    (unless (or (not (host-layer host :membase)) (regmap-opt :membase))
      (error "*rec-regmap*: a ~(~A~) map needs a membase" host))
    (unless (= (length (remove-duplicates (mapcar #'symbol-name gprs) :test #'string=)) (length gprs))
      (error "*rec-regmap*: a GPR has two roles"))
    (when (member (abi (host-abi) :sp) gprs :key #'symbol-name :test #'string=)
      (error "*rec-regmap*: the stack pointer has a role"))
    ;; A64: X0 is the calls' argument and result, X16 and X17 the emitter's (the ABI's veneer registers), X18
    ;; the platform's, X29 and X30 the frame's (emita64.lisp): no role
    (when (host-layer host :own)
      (dolist (r (append (host-layer-own host) (abi-fixed-regs (host-abi))))
        (when (member r gprs :key #'symbol-name :test #'string=)
          (error "*rec-regmap*: ~A has a role, and an ~A block keeps it for itself (~A)" r
                 (host-layer host :name) (host-layer host :layer)))))
    (dolist (r (host-call-regs host))
      (unless (member r (regmap :scratch) :key #'symbol-name :test #'string=)
        (error "*rec-regmap*: ~A must be scratch" r)))
    (when (< (length (regmap :scratch)) (host-layer host :min-scratch))
      (error "*rec-regmap*: plans need at least ~D scratch registers" (host-layer host :min-scratch))))))

(defmacro rec-reg (role &optional (i 0))
  "the number of the I-th register of ROLE (a constant)"
  (nth i (regmap-numbers role)))

(defmacro rec-ngprs ()
  "the guest GPR numbers the emitter places (a constant: 32, or 64 for
   registers in two halves)"
  (regmap-value :gprs 32))

(defmacro rec-nvgprs ()
  "the guest 128-bit GPR count, or 0 when its GPRs are narrower than 128 bits"
  (let* ((first (caar *rec-regmaps*))
         (state (and first (cdr (assoc first *rec-guest-states*)))))
    (if state
        (getf (guest-context first) :vgprs)
        0)))

(defmacro rec-word-bytes ()
  "the bytes of a host register (8 on x86-64, 4 on IA-32)"
  (if (rec-i386-p) 4 8))

(defmacro rec-gpr-bits ()
  "the width of a guest GPR in its state (a constant)"
  (regmap-value :gpr-bits 64))

(defmacro rec-slot-shift ()
  "the block table hashes a block's key from this bit on (the alignment of
   an instruction; 2 when the map gives none)"
  (regmap-value :slot-shift 2))

(defmacro rec-slot-bits ()
  "the block table has 2^this slots (a constant): a fact of the host's
   memory (the map's :slot-bits; 20 when it gives none; 16 with REC-SMALL).
   Each slot takes 21 bytes (block.lisp)"
  (if (build-has :rec-small) 16 (regmap-value :slot-bits 20)))

(defmacro rec-pc-bits ()
  "the width of the guest's pc and npc in its state (a constant)"
  (regmap-value :pc-bits 64))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun install-regmap (guest table)
    "TABLE as GUEST's map: checked, and its shared roles those of the guests
     before it -> t for the first guest (whose map gives the shared tables)"
    (let ((first (or (null *rec-regmaps*) (eq (caar *rec-regmaps*) guest))))
      ;; a guest installed again (at load, after its expansion) keeps its place
      (let ((*rec-regmap* table)) (check-regmap))
      (unless first
        (dolist (role *rec-shared-roles*)
          (unless (equal (mapcar #'symbol-name (cdr (assoc role table)))
                         (mapcar #'symbol-name (cdr (assoc role (cdar *rec-regmaps*)))))
            (error "define-regmap: ~S gives ~S the registers ~S, ~S gives it ~S: guests in one build share it"
                   guest role (cdr (assoc role table)) (caar *rec-regmaps*) (cdr (assoc role (cdar *rec-regmaps*)))))))
      (if (assoc guest *rec-regmaps*)
          (setf (cdr (assoc guest *rec-regmaps*)) table)
          (setq *rec-regmaps* (append *rec-regmaps* (list (cons guest table)))))
      (when first (setq *rec-regmap* table))
      first)))

(defmacro define-regmap (guest table &key state)
  "install TABLE as the register map of GUEST, whose state type is STATE,
   check it; the first guest's makes the run-time tables of the shared roles"
  (let ((first (install-regmap guest table)))
    (setf *rec-guest-states* (cons (cons guest state) (remove guest *rec-guest-states* :key #'car)))
    `(progn
       (eval-when (:compile-toplevel :load-toplevel :execute)
         (install-regmap ',guest ',table)
         (setf *rec-guest-states* (cons (cons ',guest ',state) (remove ',guest *rec-guest-states* :key #'car))))
       ,@(when first '((define-regmap-tables))))))

(defmacro define-derived-regmap (guest &key state (host :x86-64) stack-host pins constraints keys)
  "GUEST's register map derived (REGMAP-DERIVE) from HOST's registers and ABI and from the guest: the GPR width
   of its state STATE (no GPR aliases past 64 bits, vector aliases at 128), STACK-HOST t when its glue keeps the
   guest's stack pointer in a host register (REGMAP-STACK-HOST); CONSTRAINTS ((:hard ...) (:prefer ...) ...),
   PINS ((role (register ...) reason) ...) and KEYS as REGMAP-DERIVE's. Installed as DEFINE-REGMAP installs a
   table"
  (let ((bits (regmap-guest-gpr-bits state)))
    `(define-regmap ,guest
         ,(regmap-derive host :gpr-alias (not (and (integerp bits) (> bits 64)))
                              :stack-host (and stack-host (regmap-stack-host host))
                              :vec-alias (eql bits 128)
                              :wide-vectors (host-wide-vectors-p host)
                              :pins pins :constraints constraints :keys keys)
       :state ,state)))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun rec-host-by-tag (tag)
    "the *REC-HOST-LAYERS* key matching TAG (:x86, :x86-64, :i386, :a64, :rv64)"
    (or (car (find-if (lambda (e)
                        (or (core::same-name-p (car e) tag)
                            (core::same-name-p (getf (cdr e) :cmake-host) tag)
                            (core::same-name-p (getf (cdr e) :isel-host) tag)))
                      *rec-host-layers*))
        (error "no recompiler host layer matches ~S" tag)))

  (defun rec-resolve-guest (spec)
    "resolve guest SPEC (ISA, state, or family name) to (values guest-key isa state)"
    (let* ((cpu (getf (find-model 'build nil) :cpu))
           (cpu-props (and cpu (find-model cpu nil)))
           (cpu-isas (let ((v (getf cpu-props :isa))) (if (listp v) v (and v (list v)))))
           (isas nil))
      (maphash (lambda (k v) (push (cons k (isa-state v)) isas)) core::*isas*)
      (labels ((match-isa (entry)
                 (or (core::same-name-p (car entry) spec)
                     (core::same-name-p (cdr entry) spec))))
        (let ((isa
                (or (car (find-if (lambda (e)
                                    (and (some (lambda (ci) (core::same-name-p (car e) ci)) cpu-isas)
                                         (match-isa e)))
                                  (reverse isas)))
                    (car (find-if #'match-isa (reverse isas)))
                    (and cpu-props (core::same-name-p (getf cpu-props :family) spec)
                         (let ((v (getf cpu-props :isa))) (if (listp v) (car v) v)))
                    (loop for (nil . props) in (reverse core::*models*)
                          when (and (member (getf props :role) '(:cpu :host :gpu))
                                    (core::same-name-p (getf props :family) spec))
                            return (let ((v (getf props :isa))) (if (listp v) (car v) v))))))
          (unless isa (error "no ISA or model resolves guest ~S" spec))
          (let* ((st (isa-state (find-isa isa)))
                 (key (intern (symbol-name st) :keyword)))
            (values key isa st))))))

  (defun rec-derived-keys (isa state &optional host)
    "derived regmap :keys for GUEST from ISA, STATE, and HOST layer declarations"
    (let* ((gpr (find :gpr (find-regs state) :key #'rf-role))
           (bits (if gpr (regmap-guest-gpr-bits state isa) 0))
           (hbits (or (and host (host-layer host :word-bits)) 64))
           (split (and gpr (<= bits 64) (> bits hbits)))
           (eff-bits (cond ((null gpr) 8) (split hbits) (t bits)))
           (eff-gprs (cond ((null gpr) 0) (split (* (rf-count gpr) (floor bits hbits))) (t (rf-count gpr))))
           (ctrl (find-control state))
           (aw (getf ctrl :addr-width 64))
           (pc-bits (cond ((<= aw 8) 8) ((<= aw 16) 16) ((<= aw 32) 32) (t 64)))
           (align (or (getf ctrl :insn-align)
                      (let ((ib (getf ctrl :insn-bytes 4))) (if (integerp ib) ib 1))))
           (shift (if (plusp align) (1- (integer-length align)) 0))
           (delay (getf ctrl :delay 0))
           (ib (getf ctrl :insn-bytes 4))
           (sbits (and host (host-layer host :slot-bits)))
           ;; the block table's slots: the host's (its memory), and no more than twice the instruction starts the
           ;; guest's code space holds (DEFCONTROL :addr-width over :insn-align), so that every block of a small
           ;; space fits at most half full, and a drop of every block (rec-reset) and a probe stay in a small table
           (tbits (let ((h (or sbits 20)) (cap (and (integerp aw) (+ (- aw shift) 1))))
                    (if (and cap (< cap h)) cap h)))
           (keys (list (list :gpr-bits eff-bits) (list :pc-bits pc-bits))))
      (when (and (<= bits 64) (/= eff-gprs 32))
        (setq keys (append keys (list (list :gprs eff-gprs)))))
      (when (/= shift 2)
        (setq keys (append keys (list (list :slot-shift shift)))))
      (when (and (eql delay 1) (integerp ib))
        (setq keys (append keys (list (list :npc-step ib)))))
      (when (or sbits (/= tbits 20))
        (setq keys (append keys (list (list :slot-bits tbits)))))
      keys)))

(defmacro define-auto-regmap (guest &optional (host :x86) &key key (gpr-alias :auto) (stack-host :auto) pins keys)
  "derive and install a register map for GUEST on HOST purely from core/ISA declarations"
  (multiple-value-bind (dkey isa state) (rec-resolve-guest guest)
    (let* ((hkey (rec-host-by-tag host))
           (gpr (find :gpr (find-regs state) :key #'rf-role))
           (bits (regmap-guest-gpr-bits state isa))
           (use-alias (if (eq gpr-alias :auto) (and gpr (not (> bits 64))) gpr-alias))
           (use-stack (if (eq stack-host :auto) (regmap-stack-host hkey) (and stack-host (regmap-stack-host hkey))))
           (dkeys (or keys (rec-derived-keys isa state hkey)))
           (table (regmap-derive hkey :gpr-alias use-alias
                                      :stack-host use-stack
                                      :vec-alias (eql bits 128)
                                      :wide-vectors (host-wide-vectors-p hkey)
                                      :pins pins
                                      :keys dkeys)))
      `(define-regmap ,(or key dkey) ,table :state ,(if gpr (and (integerp (rf-width gpr)) state) state)))))

(defmacro define-regmap-tables ()
  (let ((scratch (regmap-numbers :scratch)))
    `(progn
       (defconstant +rec-nscratch+ ,(length scratch))
       ;; a bit per scratch register, to tell a temporary from an alias
       (defconstant +rec-scratch-mask+ ,(reduce #'logior (mapcar (lambda (r) (ash 1 r)) scratch)))
       ;; the callee-saved registers the trampoline saves, in push order
       (declaim (type (simple-array u8 (,(length (host-callee-saved)))) *rec-saved*)
                (type (simple-array u8 (,(length scratch))) *rec-scratch*))
       (defparameter *rec-saved*
         (make-array ,(length (host-callee-saved)) :element-type '(unsigned-byte 8)
                     :initial-contents ',(mapcar (lambda (s) (position s (host-gpr-names) :test #'string=))
                                                 (host-callee-saved))))
       (defparameter *rec-scratch*
         (make-array ,(length scratch) :element-type '(unsigned-byte 8) :initial-contents ',scratch)))))

