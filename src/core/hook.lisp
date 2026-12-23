;;;; hook.lisp - hooking shared by the HLE platforms: a hooked function's prototype, its types, its ABI.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A platform's HLE replaces functions of a program's libraries or SDK by
;;;; bodies in Lisp (the Switch's nn hooks, src/os/horizon/nn; the PS4's and
;;;; the PS5's libraries, src/os/orbis/hle and src/sys/ps5/hle; the Vita's,
;;;; src/sys/vita/hle). Each such function is declared once, in a top-level
;;;; form of its platform (defhook, defhle, defvhle), with its prototype as a
;;;; keyword plist after the literal data that names it, then its body if it
;;;; has one. This file holds what the platforms share of that declaration:
;;;;
;;;;   :ret TYPE                   the result's type (:void: none)
;;;;   :args ((NAME TYPE) ...)     the arguments in order; NAME is the body's variable
;;;;   :variadic 1                 more arguments follow, as the ABI passes a variadic call's
;;;;   :layouts ((STRUCT INDEX) ...) the struct layouts the body reads ((field STRUCT NAME), (struct-size STRUCT))
;;;;   :family F                   the group of functions the declaration is in (defhook-family)
;;;;   :effects E                  what the call may touch (below)
;;;;   :via V                      how the hook's site is found (below)
;;;;   :install I                  how a found site is taken over (below)
;;;;
;;;; A platform adds its own keys (the Switch's :key :lo :hi :pattern :a32
;;;; :check, the Orbis libraries' :lib). The tables *HOOK-DECLS*
;;;; (("NAME" plist) ..., newest first; each plist has :abi), *HOOK-BODIES*,
;;;; *HOOK-FAMILIES* and *HOOK-STRUCTS* are filled at transpile time by the
;;;; platforms' forms and read by their dispatch, which a machine's last HLE
;;;; file makes; an outside tool reads the same forms without Lisp
;;;; (tools/ipclist).
;;;;
;;;; The formal types: :void (a result only), :bool, :u8 :i8 :u16 :i16 :u32
;;;; :i32 :u64 :i64, :usize :isize (the ABI's size_t and ssize_t), :addr (a
;;;; guest address: a pointer, a reference, an array, a struct passed by its
;;;; address, a function pointer), :f32 :f64. A struct by value has no type
;;;; yet: its function is declared with what a platform reads of it.
;;;;
;;;; The ABI: each platform names its calling convention by its DEFABI name
;;;; (src/core/abi.lisp, a keyword), and HOOK-LAYOUT gives each argument's
;;;; place in it, HOOK-RET-PLACE the result's; the platform turns a place
;;;; into a read of its CPU's state. The registers (how many of each class
;;;; take arguments) are DEFABI's; the placement rules are here:
;;;;
;;;;   :aapcs64       (:x N) the Nth integer argument register, (:v N) the Nth
;;;;                  float one, (:stack OFFSET) ([AAPCS64] 6.8.2; the Switch,
;;;;                  the Ounce)
;;;;   :sysv-x86-64   (:gpr N) the Nth integer argument register (RDI RSI ...),
;;;;                  (:xmm N) the Nth float one, (:stack N) the Nth eightbyte
;;;;                  above the return address ([X8664ABI] 3.2.3; the PS4, the PS5)
;;;;   :aapcs32       (:r N), (:rr N) (RN and RN+1, low first), (:s N), (:d N),
;;;;                  (:stack OFFSET) ([AAPCS32] 6.1.2, the VFP variant,
;;;;                  back-filled singles; a variadic call passes floats as
;;;;                  integers; the Vita)
;;;;   :mips-o32      (:r N) the Nth word register (a0-a3), (:rr N) an even
;;;;                  pair, (:stack OFFSET) the word at OFFSET above the stack
;;;;                  pointer (home area included); integers only ([SYSVMIPS];
;;;;                  the PS1 BIOS, the N64's libultra, the PS2 IOP kernel)
;;;;   :mips-eabi32   (:r N) the Nth of a0-a3, t0-t3 (R4-R11), (:rr N) an even
;;;;                  pair, (:s N) the Nth of F12-F19, (:stack OFFSET) 4-byte
;;;;                  aligned stack offset; result in R2 (:r 0), R2:R3 (:rr 0),
;;;;                  or F0 (:s 0) ([PSPSDK]; PSP)
;;;;   :mips-eabi64   (:r N) the Nth 64-bit register of a0-a3, t0-t3 (R4-R11),
;;;;                  (:s N) the Nth of F12-F19, (:stack OFFSET) 8-byte aligned
;;;;                  stack offset; result in R2 (:r 0) or F0 (:s 0) ([PS2SDK];
;;;;                  PS2 EE)
;;;;   :win64         (:gpr N) the Nth of RCX RDX R8 R9, (:xmm N) XMM0-XMM3, (:stack
;;;;                  N) the Nth eightbyte above the return address: one slot for
;;;;                  each position, whichever its class, so argument I (from 0) is
;;;;                  (:gpr I) or (:xmm I) for I < 4, else (:stack I), the 32-byte
;;;;                  home (shadow) space the caller leaves holding slots 0-3; the
;;;;                  result in RAX (:gpr 0) or XMM0 ([MSX64ABI]; the Xbox Series
;;;;                  X|S). A struct of 1, 2, 4 or 8 bytes goes by value in its
;;;;                  slot as an integer of its size, a larger one by its address
;;;;                  (:addr); a variadic call's float also goes in the integer
;;;;                  register of its slot, which the hook does not read yet
;;;;   :sysv-i386     (:stack OFFSET) byte offset above the return address (ESP+4),
;;;;                  4-byte aligned (4 bytes for 32-bit/pointer/f32, 8 bytes for
;;;;                  u64/i64/f64); result in EAX (:gpr 0), EDX:EAX (:rr 0), or
;;;;                  ST(0) (:st 0) ([I386PSABI]; cdecl / Xbox / IA-32)
;;;;   :ppc32-eabi    (:r N) the Nth of R3-R10, (:rr N) an even pair (R3:R4 .. R9:R10),
;;;;                  (:f N) the Nth of F1-F8, (:stack OFFSET) byte offset above
;;;;                  the 8-byte linkage area (R1+8; 8-byte aligned for 64-bit);
;;;;                  result in R3 (:r 0), R3:R4 (:rr 0), or F1 (:f 0) ([PPC32PEM];
;;;;                  GameCube, Wii, Wii U)
;;;;   :ppc64-elf     (:r N) the Nth of R3-R10, (:f N) the Nth of F1-F13, (:stack OFFSET)
;;;;                  8-byte aligned parameter save area offset; result in R3 (:r 0) or
;;;;                  F1 (:f 0) ([PPC64ELF]; PS3 PPU, Xbox 360 Xenon)
;;;;   :sh-elf        (:r N) the Nth of R4-R7, (:rr N) a consecutive pair, (:s N)
;;;;                  the Nth of FR4-FR11, (:d N) an even pair (DR4..DR10), (:stack
;;;;                  OFFSET) byte offset above R15 (4-byte aligned); result in R0
;;;;                  (:r 0), R0:R1 (:rr 0), FR0 (:s 0), or DR0 (:d 0) ([SH4SM];
;;;;                  Saturn, Dreamcast)
;;;;
;;;; A typed argument is read as its type says (HOOK-NARROW): a uN
;;;; zero-extended from its N bits, an iN sign-extended, a bool 0 or 1.
;;;;
;;;; Installation (:via): :import leaves the guest's code alone, and the
;;;; guest's call goes through its import (an NID thunk, a PLT or GOT slot, a
;;;; stub table, a pointer a lookup gives); :patch enters the function's own
;;;; code at a patched site (a trap or a branch written at its entry); :any
;;;; lets the platform (later its cost model, for each site) choose among the
;;;; ways it supports; :match finds the function by its code, its :pattern
;;;; (a list of the ISA's pattern words, src/core/sigmatch.lisp: a statically
;;;; linked library with no symbols, libultra in an N64 game); :address
;;;; binds the hook to a guest address (below); :vtable to a virtual method
;;;; (below, "Virtual methods"); :none declares
;;;; the function and installs no hook. Each
;;;; platform names the ways it supports and its default (HOOK-CHECK-VIA): the
;;;; Switch (:patch :import), default :any (its SDK's exports patched, NVN's
;;;; procedures through the stub a lookup gives); the Orbis libraries
;;;; (:import), default :import (their NID thunks); the Vita (:import),
;;;; default :import (its NID imports); the N64 (:match), default :match. A form gives :via only when it differs
;;;; from its platform's default; a way the platform does not support is an
;;;; error at transpile time.
;;;;
;;;; A site found by :patch or :match is taken over
;;;; (:install) :thunk (the entry, or the callers' calls, sent to a stub that
;;;; enters the HLE: a trap or a jump), :inline (the HLE in place of the
;;;; function's code, or of a call to it), or :any (the platform's cost
;;;; model chooses for each site, later). An :import site is a thunk until a
;;;; recompiler takes its call sites over: :inline on an import is the HLE in
;;;; place of the guest's call through the import, whose GOT slot is a
;;;; read-only constant once bound (docs/relaxations.md); a form marks it
;;;; where the function is one compilers expand in place themselves (memcpy,
;;;; strcpy, sqrt), and until a recompiler does it the site stays a thunk.
;;;; Each platform names the ways it supports (HOOK-CHECK-INSTALL): the
;;;; Switch and the Vita only :thunk (the Switch's trap at the entry, the NID
;;;; thunks), the Orbis libraries :thunk and :inline, their default :thunk;
;;;; the N64 (:thunk :inline), default :any.
;;;;
;;;; Addresses (:via :address): the hook is bound to a guest address, :at A:
;;;; an integer (a fixed address), or (:rel BASE OFFSET), OFFSET bytes past
;;;; a base the platform names (a keyword: a loaded module's or segment's
;;;; start, a symbol, a table's entry; HOOK-CHECK-AT is given the platform's
;;;; bases). A syscall-like hook adds :selector (REG VALUE...): one entry
;;;; (the address, or a trap or syscall instruction there) serves many
;;;; functions, the one the register REG holds the number of (REG an ISA
;;;; name of the declaration's ABI, src/core/abi.lisp, or :imm for the
;;;; instruction's own immediate), VALUE the numbers this declaration takes,
;;;; :selector-mask M the bits of REG that select (default all). The hook is
;;;; keyed by (entry, value): HOOK-SYSCALLS lists an entry's functions, from
;;;; which a platform makes its run-time dispatch, and a recompiler that
;;;; knows the selector's value at a call site binds the call to the hook
;;;; itself, with no dispatch on the selector at run time (docs/rec.md,
;;;; "Solver strategies"). Examples, each a platform's facts: the PS1 BIOS's
;;;; A0h/B0h/C0h entries, the number in t1 ([PSXSPX] "BIOS Function
;;;; Summary"); the Switch's svc #imm; the PS3's sc (r11); the PS4's and
;;;; PS5's syscall (RAX).
;;;;
;;;; Virtual methods (:via :vtable): the hook is a C++ class's virtual
;;;; method, :class NAME (the class's name in the type information as its
;;;; ABI's object model writes it, src/core/abi.lisp's :names: Itanium's
;;;; mangled name, "7Derived" or "N2nn2os5EventE"; MSVC's ".?AVDerived@@")
;;;; and :slot N (its vtable slot, from 0 at the address point). The ABI must
;;;; give an object model. It is installed by rewriting the slot in the
;;;; class's vtable and in each vtable of a class derived from it that does
;;;; not override it (docs/relaxations.md, "RTTI and vtables are intrusive"):
;;;; the platform's RTTI reader (src/core/rtti.lisp, DEFINE-RTTI) finds the
;;;; class by HOOK-VTABLE-DECLS's hash of the name and gives the slots
;;;; (PREFIX-HOOK-SLOTS); a call the solver devirtualises to that slot's
;;;; function goes to the hook as any other statically known call.
;;;;
;;;; Outcomes (:outcomes (O...)): what a hook's body may tell its platform's
;;;; dispatch besides returning, from the outcomes the platform names
;;;; (HOOK-CHECK-OUTCOMES); the first of the platform's list, "return to
;;;; the caller", is the default and need not be named (the PS1 BIOS: :go,
;;;; :blocked a wait on an event not ready, :ended the program).
;;;;
;;;; Registers: a hook preserves the guest's registers but those its result
;;;; is returned in (docs/relaxations.md, "Hooks preserve guest registers"):
;;;; its clobber set is, by default, the ABI's result registers its :ret
;;;; needs (src/core/abi.lisp: the first integer one, the first two for a
;;;; 64-bit value where the ABI's :word-bits is 32, the first float one, the
;;;; first two for a double where its :float-bits is 32; none for :void). Every other register, the caller-saved ones included,
;;;; keeps its value across the call, so a recompiler may keep values in
;;;; them, and an HLE body writes no other guest register. A hook that does
;;;; says so: :clobbers (REG...) (the ISA's names, src/core/abi.lisp) or
;;;; :clobbers :abi (every register the ABI does not have a callee keep), or
;;;; :clobbers :all (every register of the ISA: longjmp, a return from an
;;;; exception, a call that starts a guest function).
;;;; Under the ABI none (no facts) nothing is inferred: a declaration gives
;;;; :clobbers or is refused. HOOK-DECLARE records the set as :clobbers.
;;;;
;;;; Effects: a hook's effect is pessimistic by default (:effects :any, also
;;;; when the key is absent): the call may read and write any guest memory
;;;; and any state, and it clobbers what the caller-saved registers of its
;;;; ABI allow. A narrower effect is a list of the memory the call touches,
;;;; each (:writes PTR N) or (:reads PTR N): at most the N bytes at the
;;;; argument PTR, none when PTR is 0 (memset: ((:writes dst n)); memcpy:
;;;; ((:writes dst n) (:reads src n))); nothing else in memory or the state
;;;; changes but the result and the ABI's caller-saved registers. N is an
;;;; argument, an integer, (* ARG INTEGER) (n wide characters: (* n 4)), or
;;;; (:text PTR...), the bytes of the C strings at those arguments one after
;;;; another and one end (strcat's destination: (:text dst src)), (:text32
;;;; PTR...) of strings of 32-bit characters. (:reads :any) in the list: the
;;;; call reads memory the list does not name. :effects :none is a call that
;;;; changes nothing but its result and may read any memory (strcmp). An
;;;; effect is declared only from the function's definition; a platform can
;;;; judge it against the program's own code (the Switch's --hook-verify,
;;;; src/os/horizon/nn/verify.lisp).
;;;;
;;;; A call site's specialised form (:inline PLAN): what the call does when
;;;; its arguments are known where it is made, in a form a recompiler emits
;;;; in place of the call (with a guard; the call where the guard fails):
;;;; (:fill DST N BYTE) the N bytes at DST all BYTE (memset), (:move DST SRC
;;;; N) the N bytes at SRC to DST, forwards (memcpy; a recompiler guards the
;;;; overlap that differs). DST, SRC, N and BYTE are argument names or
;;;; integers; a recompiler takes the plan only where the sizes are known
;;;; (src/rec/mips.lisp, the N64's first). A plan needs the precise effect it
;;;; implies (HOOK-CHECK-PROTO).

(in-package :core)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *hook-families* nil "the family symbols, in the table's order")
  (defvar *hook-structs* nil "((symbol index plist) ...): each declaration of a struct")
  (defvar *hook-decls* nil "((\"NAME\" plist) ...): the declarations, newest first; each plist has its :abi")
  (defvar *hook-bodies* nil "((handler params body) ...): the bodies of the declarations that give one")

  (defparameter *hook-types* '(:void :bool :u8 :i8 :u16 :i16 :u32 :i32 :u64 :i64 :usize :isize :addr :f32 :f64)
    "the formal types of a prototype")

  (defparameter *hook-effects* '(:any :none)
    "the effects a declaration may give by a word: :any, the default, is pessimistic; :none changes nothing but the result")

  (defparameter *hook-vias* '(:any :none :import :patch :match :address :vtable) "the ways a hook's site may be found (:via)")

  (defparameter *hook-installs* '(:any :thunk :inline) "the ways a found site may be taken over (:install)")

  (defun hook-type-p (type) (and (member type *hook-types*) t))

  (defun hook-int-bits (type)
    (ecase type
      ((:bool :u8 :i8) 8) ((:u16 :i16) 16) ((:u32 :i32) 32) ((:u64 :i64 :addr :usize :isize) 64)))

  (defun hook-signed-p (type) (member type '(:i8 :i16 :i32 :i64 :isize)))

  (defun hook-float-p (type) (member type '(:f32 :f64)))

  (defun hook-wide-p (type) "8 bytes" (member type '(:u64 :i64 :addr :usize :isize :f64)))

  (defun hook-lisp-type (type)
    (cond ((eq type :f32) '(unsigned-byte 32))
          ((eq type :f64) '(unsigned-byte 64))
          ((hook-signed-p type) `(signed-byte ,(hook-int-bits type)))
          (t `(unsigned-byte ,(hook-int-bits type)))))

  (defun hook-narrow (type x)
    "the form reading the integer argument of TYPE from the register value X: a uN zero-extended, an iN
     sign-extended (a signed integer), a bool 0 or 1"
    (let ((bits (hook-int-bits type)))
      (cond ((eq type :bool) `(if (= (wrap 8 ,x) 0) 0 1))
            ((and (hook-signed-p type) (= bits 64)) `(sext 64 ,x))
            ((hook-signed-p type) `(sext ,bits (wrap ,bits ,x)))
            ((= bits 64) x)
            (t `(wrap ,bits ,x)))))

  (defun hook-u64-arg (type x)
    "the form reading the integer argument of TYPE as a u64 from the register (or stack slot) value X: a uN
     zero-extended from its N bits, an iN sign-extended to 64 bits, a bool 0 or 1, a 64-bit one X itself"
    (let ((bits (hook-int-bits type)))
      (cond ((eq type :bool) `(if (= (wrap 8 ,x) 0) 0 1))
            ((= bits 64) x)
            ((hook-signed-p type) `(wrap 64 (sext ,bits (wrap ,bits ,x))))
            (t `(wrap ,bits ,x)))))

  (defun hook-split (items)
    "the keyword plist at the head of ITEMS and the rest (the body): (values plist body)"
    (let ((plist nil) (body items))
      (loop while (and body (keywordp (first body)))
            do (setq plist (append plist (list (first body) (second body))) body (cddr body)))
      (values plist body)))

  (defun hook-check-proto (where plist)
    "PLIST's prototype, checked: an error naming WHERE for a type that is not formal or a malformed argument"
    (let ((ret (getf plist :ret)) (args (getf plist :args)) (effects (getf plist :effects)))
      (unless (hook-type-p ret) (error "~A: the result type ~S is not a hook type" where ret))
      (unless (listp args) (error "~A: :args ~S is not a list" where args))
      (dolist (a args)
        (unless (and (consp a) (symbolp (first a)) (consp (rest a)) (null (cddr a)))
          (error "~A: the argument ~S is not (NAME TYPE)" where a))
        (when (or (eq (second a) :void) (not (hook-type-p (second a))))
          (error "~A: the argument ~A has the type ~S, not a hook type" where (first a) (second a)))
        (when (> (count (first a) args :key #'first) 1)
          (error "~A: two arguments are named ~A" where (first a))))
      (labels ((operand-p (x) (or (integerp x) (find x args :key #'first)))
               (extent-p (x)
                 (cond ((atom x) (operand-p x))
                       ((eq (first x) '*) (and (= (length x) 3) (find (second x) args :key #'first) (integerp (third x))))
                       ((member (first x) '(:text :text32))
                        (and (rest x) (every (lambda (p) (find p args :key #'first)) (rest x)))))))
        (cond ((null effects))
              ((symbolp effects)
               (unless (member effects *hook-effects*)
                 (error "~A: the effect ~S is not one of ~S" where effects *hook-effects*)))
              (t (dolist (e effects)
                   (unless (or (equal e '(:reads :any))
                               (and (consp e) (member (first e) '(:writes :reads)) (= (length e) 3)
                                    (find (second e) args :key #'first) (extent-p (third e))))
                     (error "~A: the effect ~S is not (:reads :any) or (:writes|:reads ARG N), ARG an argument, N one, an ~
                             integer, (* ARG INTEGER), (:text ARG...) or (:text32 ARG...)"
                            where e)))))
        (let ((plan (getf plist :inline)))
          (when plan
            (unless (and (consp plan)
                         (or (and (eq (first plan) :fill) (= (length plan) 4))
                             (and (eq (first plan) :move) (= (length plan) 4)))
                         (every #'operand-p (rest plan)))
              (error "~A: the plan ~S is not (:fill DST N BYTE) or (:move DST SRC N) of arguments or integers"
                     where plan))
            ;; the effect the plan implies, declared
            (let ((need (if (eq (first plan) :fill)
                            (list (list :writes (second plan) (third plan)))
                            (list (list :writes (second plan) (fourth plan)) (list :reads (third plan) (fourth plan))))))
              (unless (and (listp effects) (every (lambda (e) (member e effects :test #'equal)) need))
                (error "~A: the plan ~S needs the effects ~S declared" where plan need))))))
      plist))

  (defun hook-check-via (where plist supported default)
    "the :via of PLIST, or DEFAULT when it gives none; an error naming WHERE for a way that is not one of
     *HOOK-VIAS* or that the platform (SUPPORTED, its ways apart from :any and :none) does not support"
    (let ((via (or (getf plist :via) default)))
      (unless (member via *hook-vias*) (error "~A: :via ~S is not one of ~S" where via *hook-vias*))
      (unless (or (member via '(:any :none)) (member via supported))
        (error "~A: :via ~S, and the platform installs a hook only by ~S" where via supported))
      via))

  (defun hook-check-install (where plist supported default)
    "the :install of PLIST, or DEFAULT when it gives none; an error naming WHERE for a way that is not one of
     *HOOK-INSTALLS* or that the platform (SUPPORTED, apart from :any) does not support"
    (let ((ins (or (getf plist :install) default)))
      (unless (member ins *hook-installs*) (error "~A: :install ~S is not one of ~S" where ins *hook-installs*))
      (unless (or (eq ins :any) (member ins supported))
        (error "~A: :install ~S, and the platform takes a site over only by ~S" where ins supported))
      ins))

  (defun hook-abi-gprs (abi)
    "the general registers' names of ABI's ISA, nil for an ABI with none (none)"
    (let ((isa (abi abi :isa))) (and isa (abi-isa-names isa :gprs))))

  (defun hook-check-at (where plist abi bases)
    "the address facts of a :via :address declaration PLIST of ABI, checked (header: Addresses): an error
     naming WHERE for a malformed :at, a base not in BASES (the platform's), a :selector whose register is
     not ABI's or whose values are not integers -> PLIST"
    (let ((at (getf plist :at)) (sel (getf plist :selector)) (mask (getf plist :selector-mask)))
      (unless (or (integerp at)
                  (and (consp at) (eq (first at) :rel) (= (length at) 3) (keywordp (second at))
                       (integerp (third at))))
        (error "~A: :at ~S is not an address nor (:rel BASE OFFSET)" where at))
      (when (and (consp at) (not (member (second at) bases)))
        (error "~A: :at's base ~S, and the platform names only ~S" where (second at) bases))
      (when sel
        (unless (and (consp sel) (rest sel)
                     (or (eq (first sel) :imm)
                         (and (stringp (first sel))
                              (member (first sel) (hook-abi-gprs abi) :test #'string-equal)))
                     (every #'integerp (rest sel)))
          (error "~A: :selector ~S is not (REG VALUE...), REG a register of ~S or :imm" where sel abi)))
      (when (and mask (not (and sel (integerp mask))))
        (error "~A: :selector-mask ~S without a :selector, or not an integer" where mask))
      plist))

  (defun hook-check-vtable (where plist abi)
    "the virtual method facts of a :via :vtable declaration PLIST of ABI, checked (header: Virtual methods): an
     error naming WHERE for an ABI with no object model, a :class that is not a name the model's :names start, or
     a :slot that is not a slot number -> PLIST"
    (let ((cls (getf plist :class)) (slot (getf plist :slot)) (om (abi-object-model abi)))
      (unless om
        (error "~A: :via :vtable, and the ABI ~S gives no C++ object model (src/core/abi.lisp)" where abi))
      (unless (and (stringp cls)
                   (some (lambda (p) (and (> (length cls) (length p)) (string= p cls :end2 (length p))))
                         (getf om :names)))
        (error "~A: :class ~S is not a class's name as ~S's type information gives it (~{~S~^ ~}...)"
               where cls abi (getf om :names)))
      (unless (and (integerp slot) (>= slot 0) (< slot 4096))
        (error "~A: :slot ~S is not a vtable slot number" where slot))
      plist))

  (defun hook-vtable-decls (abi)
    "the :via :vtable declarations of ABI: ((NAME CLASS-HASH SLOT) ...), CLASS-HASH the class name's RTTI-NAME-HASH
     (src/core/rtti.lisp), oldest first"
    (loop for d in (hook-decls-of abi)
          when (eq (getf (second d) :via) :vtable)
            collect (list (first d) (rtti-name-hash (getf (second d) :class)) (getf (second d) :slot))))

  (defun hook-check-outcomes (where plist supported)
    "the :outcomes of PLIST, a subset of SUPPORTED (the platform's; its first the default, returning) -> the list
     with the default first"
    (let ((o (getf plist :outcomes)))
      (unless (and (listp o) (every (lambda (x) (member x supported)) o))
        (error "~A: :outcomes ~S, and the platform names only ~S" where o supported))
      (cons (first supported) (remove (first supported) o))))

  (defun hook-syscalls (abi at)
    "the syscall-like declarations of ABI at the entry AT (an :at): ((VALUE NAME PLIST) ...), each selector value
     of each, in the order declared"
    (let ((out nil))
      (dolist (d (reverse (hook-decls-of abi)) (nreverse out))
        (let ((p (second d)))
          (when (and (eq (getf p :via) :address) (getf p :selector) (equal (getf p :at) at))
            (dolist (v (rest (getf p :selector))) (push (list v (first d) p) out)))))))

  (defun hook-syscall-entries (abi)
    "the syscall-like entries of ABI's declarations at a fixed address whose selector is a register:
     ((AT REG MASK) ...), REG the register's name, MASK the selecting bits (-1 all), each once"
    (let ((out nil))
      (dolist (d (reverse (hook-decls-of abi)) (nreverse out))
        (let* ((p (second d)) (sel (getf p :selector)))
          (when (and (eq (getf p :via) :address) sel (integerp (getf p :at)) (stringp (first sel)))
            (pushnew (list (getf p :at) (first sel) (or (getf p :selector-mask) -1)) out :test #'equal))))))

  (defun hook-syscall-bind (abi at value)
    "the declaration (NAME PLIST) the syscall-like entry AT of ABI takes for the selector VALUE, nil for none:
     what a recompiler binds a call to where it knows VALUE"
    (let ((e (find-if (lambda (x)
                        (let ((m (getf (third x) :selector-mask)))
                          (= (first x) (if m (logand value m) value))))
                      (hook-syscalls abi at))))
      (and e (list (second e) (third e)))))

  (defun hook-abi-caller-saved (abi)
    "the registers ABI does not have a called function keep: the ISA's general ones but the callee-saved and the
     fixed ones, and its float argument and result registers"
    (let ((isa (abi abi :isa)))
      (remove-duplicates
       (append (remove-if (lambda (r) (or (member r (abi abi :callee-saved) :test #'string-equal)
                                          (member r (abi-fixed-regs abi) :test #'string-equal)))
                          (and isa (abi-isa-names isa :gprs)))
               (abi-args abi :float) (abi-results abi :float))
       :test #'string-equal :from-end t)))

  (defun hook-clobbers (where abi plist)
    "the guest registers (names) a hook of ABI declared by PLIST may change (header: Registers)"
    (let ((c (getf plist :clobbers :absent)) (ret (getf plist :ret)) (int (abi-results abi :int))
          (flt (abi-results abi :float)))
      (cond ((eq c :abi) (hook-abi-caller-saved abi))
            ((eq c :all) (append (hook-abi-gprs abi) (abi-args abi :float) (abi-results abi :float)))
            ((listp c)
             (let ((known (append (and (abi abi :isa) (abi-isa-names (abi abi :isa) :gprs))
                                  (abi-args abi :float) (abi-results abi :float))))
               (dolist (r c c)
                 (unless (and (stringp r) (or (null known) (member r known :test #'string-equal)))
                   (error "~A: :clobbers names ~S, not a register of the ABI ~S (src/core/abi.lisp)" where r abi)))))
            ((and (null int) (null flt))
             (error "~A: the ABI ~S gives no result registers to infer what the hook changes: declare :clobbers"
                    where abi))
            ((not (eq c :absent)) (error "~A: :clobbers ~S is not a list of registers nor :abi" where c))
            ((eq ret :void) nil)
            ((and (hook-float-p ret) (null flt))
             (error "~A: the ABI ~S gives no float result register for ~S: declare :clobbers" where abi ret))
            ((and (eq ret :f64) (eql (abi abi :float-bits) 32)) (list (first flt) (second flt)))
            ((hook-float-p ret) (list (first flt)))
            ((and (member ret '(:u64 :i64)) (eql (abi abi :word-bits) 32)) (list (first int) (second int)))
            (t (list (first int))))))

  (defun hook-declare (name plist)
    "record the declaration of the function NAME (a string), PLIST its prototype with its :abi; its clobber set
     (HOOK-CLOBBERS) added as :clobbers"
    (let ((p (list* :clobbers (hook-clobbers name (getf plist :abi) plist) (hook-without plist :clobbers))))
      (push (list name p) *hook-decls*))
    name)

  (defun hook-clobbers-given (plist)
    "(:clobbers C) when PLIST gives one, else nil: what a platform's declaration passes on to HOOK-DECLARE"
    (let ((c (getf plist :clobbers :absent))) (if (eq c :absent) nil (list :clobbers c))))

  (defun hook-without (plist key)
    (loop for (k v) on plist by #'cddr unless (eq k key) append (list k v)))

  (defun hook-decls-of (abi)
    "the declarations of ABI, oldest first"
    (remove-if-not (lambda (d) (eq (getf (second d) :abi) abi)) (reverse *hook-decls*)))

  ;; ---- the struct layouts a body reads

  (defun hook-struct-fields (sym index)
    (let ((s (find-if (lambda (e) (and (eq (first e) sym) (= (second e) index))) *hook-structs*)))
      (unless s (error "DEFHOOK: no declaration ~A of struct ~A" index sym))
      (third s)))

  (defun hook-subst-fields (form layouts)
    "FORM with each (field STRUCT NAME) and (struct-size STRUCT) the constant of the variant LAYOUTS give"
    (cond ((atom form) form)
          ((and (symbolp (first form)) (string= (symbol-name (first form)) "FIELD"))
           (let* ((sym (second form)) (u (assoc sym layouts)))
             (unless u (error "DEFHOOK: the declaration uses no struct ~A" sym))
             (let ((f (assoc (symbol-name (third form)) (getf (hook-struct-fields sym (second u)) :fields)
                             :key #'symbol-name :test #'string=)))
               (unless f (error "DEFHOOK: struct ~A has no field ~A" sym (third form)))
               (third f))))
          ((and (symbolp (first form)) (string= (symbol-name (first form)) "STRUCT-SIZE"))
           (let ((u (assoc (second form) layouts)))
             (unless u (error "DEFHOOK: the declaration uses no struct ~A" (second form)))
             (getf (hook-struct-fields (second form) (second u)) :size)))
          (t (mapcar (lambda (x) (hook-subst-fields x layouts)) form))))

  ;; ---- the ABIs: each argument's place

  (defun hook-abi-count (abi class)
    "how many registers ABI (DEFABI's) passes arguments of CLASS (:int :float) in"
    (length (abi-args abi class)))

  (defun hook-layout-aapcs64 (args)
    (let ((ngrn 0) (nsrn 0) (nsaa 0) (ni (hook-abi-count 'aapcs64 :int)) (nf (hook-abi-count 'aapcs64 :float)))
      (mapcar (lambda (a)
                (let ((ty (second a)))
                  (cond ((and (hook-float-p ty) (< nsrn nf)) (prog1 (list :v nsrn) (incf nsrn)))
                        ((and (not (hook-float-p ty)) (< ngrn ni)) (prog1 (list :x ngrn) (incf ngrn)))
                        (t (prog1 (list :stack nsaa) (incf nsaa 8))))))
              args)))

  (defun hook-layout-sysv64 (args)
    (let ((ni 0) (nf 0) (ns 0) (maxi (hook-abi-count 'sysv-x86-64 :int)) (maxf (hook-abi-count 'sysv-x86-64 :float)))
      (mapcar (lambda (a)
                (let ((ty (second a)))
                  (cond ((and (hook-float-p ty) (< nf maxf)) (prog1 (list :xmm nf) (incf nf)))
                        ((and (not (hook-float-p ty)) (< ni maxi)) (prog1 (list :gpr ni) (incf ni)))
                        (t (prog1 (list :stack ns) (incf ns))))))
              args)))

  (defun hook-layout-aapcs32 (args variadic)
    ;; an address, a size_t and an ssize_t are 4 bytes here; NCRN the next core register, NSAA the next stacked argument's offset, the singles that are free
    ;; (back-filling: a single may take the free half of a pair a double skipped)
    (let* ((ncore (hook-abi-count 'aapcs32 :int)) (nsingle (hook-abi-count 'aapcs32 :float))
           (ncrn 0) (nsaa 0) (vfp-on-stack nil) (free (make-list nsingle :initial-element t)))
      (flet ((wide (ty) (member ty '(:u64 :i64 :f64)))
             (on-stack (ty)
               (when (member ty '(:u64 :i64 :f64)) (setq nsaa (logand (+ nsaa 7) (lognot 7))))
               (prog1 (list :stack nsaa) (incf nsaa (if (member ty '(:u64 :i64 :f64)) 8 4)))))
        (mapcar
         (lambda (a)
           (let ((ty (second a)))
             (cond ((and (hook-float-p ty) (not variadic) (not vfp-on-stack))
                    (let ((found (if (eq ty :f32)
                                     (position t free)
                                     (loop for k from 0 below nsingle by 2
                                           when (and (nth k free) (nth (1+ k) free)) return k))))
                      (cond ((and found (eq ty :f32)) (setf (nth found free) nil) (list :s found))
                            (found (setf (nth found free) nil (nth (1+ found) free) nil) (list :d (floor found 2)))
                            (t (setq free (make-list nsingle :initial-element nil) vfp-on-stack t)
                               (on-stack ty)))))
                   ((and (hook-float-p ty) (not variadic)) (on-stack ty))
                   ((wide ty)
                    (setq ncrn (logand (+ ncrn 1) (lognot 1)))
                    (if (<= (+ ncrn 2) ncore)
                        (prog1 (list :rr ncrn) (incf ncrn 2))
                        (progn (setq ncrn ncore) (on-stack ty))))
                   ((< ncrn ncore) (prog1 (list :r ncrn) (incf ncrn)))
                   (t (on-stack ty)))))
         args))))

  (defun hook-layout-win64 (args)
    ;; one slot for each position: the first four in registers of their class, the rest above the home space
    (loop for a in args for i from 0
          collect (cond ((>= i (hook-abi-count 'win64 :int)) (list :stack i))
                        ((hook-float-p (second a)) (list :xmm i))
                        (t (list :gpr i)))))

  (defun hook-layout-o32 (args)
    ;; the integer arguments in words: the first four in a0-a3 (the ABI's), a 64-bit one in an even pair, the
    ;; rest on the stack at their word's offset (the caller's 16-byte home area holds the first four)
    ;; ([SYSVMIPS] 3, "Function Calling Sequence"); a float argument is not placed yet
    (let ((w 0) (n (hook-abi-count 'mips-o32 :int)))
      (mapcar (lambda (a)
                (let ((ty (second a)))
                  (when (hook-float-p ty) (error "hook-layout: :mips-o32's float arguments are not placed yet"))
                  (if (member ty '(:u64 :i64))
                      (progn (setq w (* 2 (ceiling w 2)))
                             (prog1 (if (< w n) (list :rr w) (list :stack (* 4 w))) (incf w 2)))
                      (prog1 (if (< w n) (list :r w) (list :stack (* 4 w))) (incf w)))))
              args)))

  (defun hook-layout-mips-eabi32 (args)
    ;; MIPS EABI32 (PSP Allegrex): R4-R11 (:r 0..7) for ints, even pairs (:rr 0/2/4/6) for u64/i64,
    ;; F12-F19 (:s 0..7) for floats, overflow to stack (4-byte aligned, 8-byte for 64-bit)
    (let ((ni 0) (nf 0) (nsaa 0)
          (maxi (hook-abi-count 'mips-eabi32 :int))
          (maxf (hook-abi-count 'mips-eabi32 :float)))
      (flet ((on-stack (ty)
               (let ((wide (member ty '(:u64 :i64 :f64))))
                 (when wide (setq nsaa (logand (+ nsaa 7) (lognot 7))))
                 (prog1 (list :stack nsaa) (incf nsaa (if wide 8 4))))))
        (mapcar (lambda (a)
                  (let ((ty (second a)))
                    (cond ((hook-float-p ty)
                           (if (< nf maxf)
                               (prog1 (list :s nf) (incf nf))
                               (on-stack ty)))
                          ((member ty '(:u64 :i64))
                           (setq ni (logand (+ ni 1) (lognot 1)))
                           (if (<= (+ ni 2) maxi)
                               (prog1 (list :rr ni) (incf ni 2))
                               (progn (setq ni maxi) (on-stack ty))))
                          ((< ni maxi) (prog1 (list :r ni) (incf ni)))
                          (t (on-stack ty)))))
                args))))

  (defun hook-layout-sysv32 (args)
    ;; cdecl / System V i386: all arguments on the stack above the return address (ESP+4), 4-byte aligned
    ;; (u64/i64/f64 occupy 8 bytes, all other types including pointers occupy 4 bytes) ([I386PSABI])
    (let ((off 0))
      (mapcar (lambda (a)
                (let ((ty (second a)))
                  (prog1 (list :stack off)
                    (incf off (if (member ty '(:u64 :i64 :f64)) 8 4)))))
              args)))

  (defun hook-layout-ppc32-eabi (args)
    ;; 32-bit PowerPC EABI / SVR4: R3-R10 (:r 0..7) for ints, even pairs (:rr 0/2/4/6) for u64/i64,
    ;; F1-F8 (:f 0..7) for f32/f64, overflow to stack above the 8-byte linkage area (8-byte aligned for 64-bit)
    (let ((ni 0) (nf 0) (nsaa 0)
          (maxi (hook-abi-count 'ppc32-eabi :int))
          (maxf (hook-abi-count 'ppc32-eabi :float)))
      (flet ((on-stack (ty)
               (let ((wide (member ty '(:u64 :i64 :f64))))
                 (when wide (setq nsaa (logand (+ nsaa 7) (lognot 7))))
                 (prog1 (list :stack nsaa) (incf nsaa (if wide 8 4))))))
        (mapcar (lambda (a)
                  (let ((ty (second a)))
                    (cond ((hook-float-p ty)
                           (if (< nf maxf)
                               (prog1 (list :f nf) (incf nf))
                               (on-stack ty)))
                          ((member ty '(:u64 :i64))
                           (setq ni (logand (+ ni 1) (lognot 1)))
                           (if (<= (+ ni 2) maxi)
                               (prog1 (list :rr ni) (incf ni 2))
                               (progn (setq ni maxi) (on-stack ty))))
                          ((< ni maxi) (prog1 (list :r ni) (incf ni)))
                          (t (on-stack ty)))))
                args))))

  (defun hook-layout-sh-elf (args)
    ;; SuperH ELF (GCC / Renesas): R4-R7 (:r 0..3) for ints, consecutive pairs (:rr n) for u64/i64,
    ;; FR4-FR11 (:s 0..7) for f32 and even pairs DR4..DR10 (:d 0..3) for f64, overflow to 4-byte aligned stack
    (let ((ni 0) (nsaa 0)
          (maxi (hook-abi-count 'sh-elf :int))
          (maxf (hook-abi-count 'sh-elf :float))
          (free (make-list (hook-abi-count 'sh-elf :float) :initial-element t))
          (flt-on-stack nil))
      (flet ((on-stack (ty)
               (prog1 (list :stack nsaa)
                 (incf nsaa (if (member ty '(:u64 :i64 :f64)) 8 4)))))
        (mapcar (lambda (a)
                  (let ((ty (second a)))
                    (cond ((and (hook-float-p ty) (not flt-on-stack))
                           (let ((found (if (eq ty :f32)
                                            (position t free)
                                            (loop for k from 0 below maxf by 2
                                                  when (and (nth k free) (nth (1+ k) free)) return k))))
                             (cond ((and found (eq ty :f32))
                                    (setf (nth found free) nil) (list :s found))
                                   (found
                                    (setf (nth found free) nil (nth (1+ found) free) nil)
                                    (list :d (floor found 2)))
                                   (t (setq free (make-list maxf :initial-element nil) flt-on-stack t)
                                      (on-stack ty)))))
                          ((hook-float-p ty) (on-stack ty))
                          ((member ty '(:u64 :i64))
                           (if (<= (+ ni 2) maxi)
                               (prog1 (list :rr ni) (incf ni 2))
                               (progn (setq ni maxi) (on-stack ty))))
                          ((< ni maxi) (prog1 (list :r ni) (incf ni)))
                          (t (on-stack ty)))))
                args))))

  (defun hook-layout-fixed64 (abi float-tag args)
    "Place ARGS in ABI with 64-bit GPR slots (:r 0..) and FLOAT-TAG float slots, overflowing to 8-byte stack slots."
    (let ((ni 0) (nf 0) (nsaa 0)
          (maxi (hook-abi-count abi :int))
          (maxf (hook-abi-count abi :float)))
      (mapcar (lambda (a)
                (let ((ty (second a)))
                  (cond ((and (hook-float-p ty) (< nf maxf)) (prog1 (list float-tag nf) (incf nf)))
                        ((and (not (hook-float-p ty)) (< ni maxi)) (prog1 (list :r ni) (incf ni)))
                        (t (prog1 (list :stack nsaa) (incf nsaa 8))))))
              args)))

  (defun hook-layout-mips-eabi64 (args)
    ;; MIPS EABI64 (PS2 EE R5900): 64-bit GPRs R4-R11 (:r 0..7) for ints,
    ;; F12-F19 (:s 0..7) for floats, overflow to 8-byte aligned stack slots (:stack OFFSET)
    (hook-layout-fixed64 'mips-eabi64 :s args))

  (defun hook-layout-ppc64-elf (args)
    ;; 64-bit PowerPC ELF: R3-R10 (:r 0..7) for ints (all 64-bit words), F1-F13 (:f 0..12) for f32/f64,
    ;; overflow to 8-byte aligned parameter save area slots (:stack OFFSET)
    (hook-layout-fixed64 'ppc64-elf :f args))

  (defun hook-layout (abi args &optional variadic)
    "the place of each of ARGS ((NAME TYPE) ...) in ABI's call (ABI a DEFABI name, a keyword)"
    (ecase abi
      (:aapcs64 (hook-layout-aapcs64 args))
      (:sysv-x86-64 (hook-layout-sysv64 args))
      (:sysv-i386 (hook-layout-sysv32 args))
      (:win64 (hook-layout-win64 args))
      (:aapcs32 (hook-layout-aapcs32 args variadic))
      (:mips-o32 (hook-layout-o32 args))
      (:mips-eabi32 (hook-layout-mips-eabi32 args))
      (:mips-eabi64 (hook-layout-mips-eabi64 args))
      (:ppc32-eabi (hook-layout-ppc32-eabi args))
      (:ppc64-elf (hook-layout-ppc64-elf args))
      (:sh-elf (hook-layout-sh-elf args))))

  (defun hook-ret-place (abi ret &optional variadic)
    "the place of a result of type RET in ABI's call, NIL for :void"
    (cond ((eq ret :void) nil)
          ((eq abi :aapcs64) (if (hook-float-p ret) '(:v 0) '(:x 0)))
          ((member abi '(:sysv-x86-64 :win64)) (if (hook-float-p ret) '(:xmm 0) '(:gpr 0)))
          ((eq abi :sysv-i386) (cond ((hook-float-p ret) '(:st 0))
                                     ((member ret '(:u64 :i64)) '(:rr 0))
                                     (t '(:gpr 0))))
          ((eq abi :aapcs32) (cond ((and (hook-float-p ret) (not variadic)) (if (eq ret :f32) '(:s 0) '(:d 0)))
                                   ((member ret '(:u64 :i64)) '(:rr 0))
                                   (t '(:r 0))))
          ((eq abi :mips-o32) (if (member ret '(:u64 :i64)) '(:rr 0) '(:r 0)))
          ((eq abi :mips-eabi32) (cond ((hook-float-p ret) '(:s 0))
                                       ((member ret '(:u64 :i64)) '(:rr 0))
                                       (t '(:r 0))))
          ((eq abi :mips-eabi64) (if (hook-float-p ret) '(:s 0) '(:r 0)))
          ((eq abi :ppc32-eabi) (cond ((hook-float-p ret) '(:f 0))
                                      ((member ret '(:u64 :i64)) '(:rr 0))
                                      (t '(:r 0))))
          ((eq abi :ppc64-elf) (if (hook-float-p ret) '(:f 0) '(:r 0)))
          ((eq abi :sh-elf) (cond ((eq ret :f32) '(:s 0))
                                  ((eq ret :f64) '(:d 0))
                                  ((member ret '(:u64 :i64)) '(:rr 0))
                                  (t '(:r 0))))
          (t (error "hook-ret-place: no ABI ~S" abi))))

  ;; ---- shared SWI/SVC/syscall declarative hook helpers

  (defun hook-eval-const (x)
    "Resolve a constant symbol X to its value at macroexpand time, or return X unchanged."
    (if (and (symbolp x) (not (keywordp x)) (boundp x)) (symbol-value x) x))

  (defun hook-resolve-abi (abi)
    "Resolve :BUILD to the build's machine ABI keyword (ABI-OF-BUILD), or return ABI unchanged."
    (if (eq abi :build)
        (intern (symbol-name (abi-of-build)) :keyword)
        abi))

  (defun hook-declare-syscall (where name abi at selector handler plist
                               &key (selector-mask #xFF) (outcomes '(:go)) bases)
    "Validate and record a :via :address syscall/SWI hook declaration NAME for ABI at entry AT with
     SELECTOR (REG-OR-:IMM NUM...). Returns the full declared plist."
    (let ((full (list* :abi abi :via :address :at at
                       :selector selector
                       :handler handler :ret (getf plist :ret) :args (getf plist :args)
                       :variadic (or (getf plist :variadic) 0)
                       :effects (or (getf plist :effects) :any)
                       :install (hook-check-install where plist '(:thunk) :thunk)
                       :outcomes (hook-check-outcomes where plist outcomes)
                       (append (when selector-mask (list :selector-mask selector-mask))
                               (hook-clobbers-given plist)))))
      (hook-check-proto where plist)
      (hook-check-via where (list :via :address) '(:address) :address)
      (hook-check-at where full abi bases)
      (hook-declare name full)
      full))

  (defun hook-swi-arg-form (place reg-fn stack-fn &optional arg-fn)
    "Turn a HOOK-LAYOUT PLACE into a guest-state read form via ARG-FN, or REG-FN / STACK-FN."
    (if arg-fn
        (funcall arg-fn place)
        (ecase (first place)
          ((:r :gpr :x) (funcall reg-fn (second place)))
          (:stack (funcall stack-fn (second place)))))))

(defmacro define-swi-hook-macro (macro-name &key abi at (selector :imm) (selector-mask #xFF)
                                            prefix package (outcomes '(:go))
                                            (cpu-sym 'cpu) (cpu-type t)
                                            extra-params
                                            (arg-type 'u32) (return-value nil)
                                            arg-form reg-form stack-form ret-form)
  "Define a declarative SWI/SVC hook macro MACRO-NAME backed by HOOK-DECLARE-SYSCALL, HOOK-LAYOUT
   and HOOK-RET-PLACE. Each invocation (MACRO-NAME SWI-NUMS NAME :ret ... :args ... body...)
   registers the hook in *HOOK-DECLS* and emits a handler DEFUN taking CPU-SYM (omitted when NIL)
   followed by any EXTRA-PARAMS ((SYM TYPE)...). :ABI :BUILD resolves to the build's machine ABI.
   Constant symbols in SWI-NUMS and AT are resolved at macroexpand time."
  (let* ((swi-nums (gensym "SWI-NUMS"))
         (name (gensym "NAME"))
         (proto-and-body (gensym "PROTO-AND-BODY"))
         (plist (gensym "PLIST"))
         (body (gensym "BODY"))
         (nums (gensym "NUMS"))
         (where (gensym "WHERE"))
         (h (gensym "HANDLER"))
         (args (gensym "ARGS"))
         (ret (gensym "RET"))
         (ret-place (gensym "RET-PLACE"))
         (a (gensym "ARG"))
         (place (gensym "PLACE"))
         (rabi (gensym "ABI"))
         (hparams (append (when cpu-sym (list cpu-sym)) (mapcar #'first extra-params)))
         (hdecls (append (when (and cpu-sym (not (eq cpu-type t))) `((type ,cpu-type ,cpu-sym)))
                         (loop for (p ty) in extra-params when (not (eq ty t)) collect `(type ,ty ,p))
                         (when hparams `((ignorable ,@hparams))))))
    `(defmacro ,macro-name (,swi-nums ,name &rest ,proto-and-body)
       (multiple-value-bind (,plist ,body) (hook-split ,proto-and-body)
         (let* ((,rabi (hook-resolve-abi ,abi))
                (,nums (mapcar #'hook-eval-const (if (listp ,swi-nums) ,swi-nums (list ,swi-nums))))
                (,where (format nil "~A (SWI ~{~2,'0X~^ ~})" ,name ,nums))
                (,h (intern (format nil "~A~2,'0X" ,prefix (first ,nums)) ,package))
                (,args (getf ,plist :args))
                (,ret (getf ,plist :ret)))
           (hook-declare-syscall ,where ,name ,rabi (hook-eval-const ,at) (cons ,selector ,nums) ,h ,plist
                                 :selector-mask ,selector-mask :outcomes ',outcomes)
           (let ((,ret-place (hook-ret-place ,rabi ,ret)))
             `(defun ,,h ,',hparams
                ,@',(when hdecls `((declare ,@hdecls)))
                (let ,(loop for ,a in ,args for ,place in (hook-layout ,rabi ,args)
                            collect (list (first ,a)
                                          (hook-swi-arg-form ,place ,reg-form ,stack-form ,arg-form)))
                  ,@(when ,args
                      `((declare (type ,',arg-type ,@(mapcar #'first ,args))
                                 (ignorable ,@(mapcar #'first ,args)))))
                  ,(if (and ,ret-place ,ret-form)
                       (funcall ,ret-form ,ret-place `(progn ,@,body))
                       `(progn ,@,body)))
                ,@',(unless return-value '(nil)))))))))

(defmacro define-swi-dispatch (fn-name &key abi at (mask #xFF)
                                       (cpu-sym 'cpu) (cpu-type t)
                                       (num-sym 'num) (num-type 'u32) num-expr
                                       extra-params
                                       (return-value nil)
                                       doc prologue otherwise)
  "Generate a SWI/SVC dispatcher DEFUN FN-NAME from core's hook table (HOOK-SYSCALLS ABI AT).
   When CPU-SYM is NIL, handlers take no CPU argument; EXTRA-PARAMS ((SYM TYPE)...) are forwarded
   from the dispatcher to each handler; when NUM-SYM is NIL, NUM-EXPR computes the selector;
   :ABI :BUILD resolves to the build's machine ABI; when RETURN-VALUE is non-nil, the dispatcher
   returns the matched case value."
  (let* ((rabi (hook-resolve-abi abi))
         (entry (hook-eval-const at))
         (ep-names (mapcar #'first extra-params))
         (params (append (when cpu-sym (list cpu-sym)) (when num-sym (list num-sym)) ep-names))
         (decls (append (when (and cpu-sym (not (eq cpu-type t))) `((type ,cpu-type ,cpu-sym)))
                        (when num-sym `((type ,num-type ,num-sym)))
                        (loop for (p ty) in extra-params when (not (eq ty t)) collect `(type ,ty ,p))
                        (when ep-names `((ignorable ,@ep-names)))))
         (sel-expr (or num-expr (if mask `(logand ,num-sym ,mask) num-sym)))
         (call-args (append (when cpu-sym (list cpu-sym)) ep-names)))
    `(defun ,fn-name ,params
       ,@(when doc (list doc))
       ,@(when decls `((declare ,@decls)))
       ,@prologue
       (case ,sel-expr
         ,@(loop for (v nil p) in (hook-syscalls rabi entry)
                 collect `((,v) (,(getf p :handler) ,@call-args)))
         (otherwise ,@otherwise))
       ,@(unless return-value '(nil)))))
