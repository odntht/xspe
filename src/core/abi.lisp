;;;; abi.lisp - calling conventions as data: each ABI's stack, frame, link, arguments, results, saved and reserved registers.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; One description of a calling convention, read by everything that needs
;;;; one: a guest's HLE (which registers hold a call's arguments and its
;;;; result), the CFI reader (which DWARF register is the stack pointer),
;;;; the recompiler's register map (what a called host function must keep,
;;;; which host registers the host's ABI leaves to a block, where a guest's
;;;; stack pointer may live) and the solver's facts about a guest's stack
;;;; (docs/relaxations.md, "The guest stack is always ours"). A machine
;;;; names its guest's ABI (XSPE_MACHINE_ABI in its machine.cmake, the build
;;;; model's :abi); a host's is the host ISA's and system's (ABI-OF-HOST).
;;;;
;;;; Registers are named as the ISA's manuals name them, upper case, one
;;;; name per register (DEFABI-ISA gives each ISA's names in encoding order
;;;; and, where the ABI defines one, in DWARF order). An ABI is
;;;;
;;;;   (defabi NAME :isa ISA :ref "[CITE]"
;;;;     :word-bits N            the width of an integer argument or result register's value, as the
;;;;                             convention passes it (o32: 32, a 64-bit value in a pair)
;;;;     :float-bits N           the width of a float argument or result register, where it is not
;;;;                             :word-bits's (AAPCS32's singles, o32's 32-bit FPRs: a double in a pair)
;;;;     :sp REG                 the stack pointer
;;;;     :grows :down            which way frames are made
;;;;     :align N                the stack pointer's alignment at a call, bytes
;;;;     :red-zone N             bytes below the stack pointer a function may use without moving it
;;;;     :fp REG                 the frame pointer, nil when the ABI names none
;;;;     :fp-optional T          a compiler may omit it (the CFI says, per function, whether it did)
;;;;     :link REG-or-:stack     where a call leaves the return address
;;;;     :args (:int (REG...) :float (REG...) :vec (REG...))
;;;;     :results (:int (REG...) :float (REG...))
;;;;     :struct-result REG      where the caller gives the address a struct or union result goes to, when the
;;;;                             convention passes it outside :args
;;;;     :stack-args REG         where the caller gives the address of the arguments its registers do not
;;;;                             carry, when the convention passes it in a register
;;;;     :callee-saved (REG...)  what a called function preserves (general registers)
;;;;     :callee-saved-bits ((FILE FIRST LAST LSB WIDTH) ...)  what it preserves of other register files:
;;;;                             bits LSB .. LSB + WIDTH - 1 of FILE's registers FIRST .. LAST (FILE a DEFREGS
;;;;                             file of the ISA's state, compared by name; ABI-CALLEE-SAVED-SLOTS; a file of
;;;;                             one register, PowerPC's CR, FIRST and LAST 0)
;;;;     :reserved ((ROLE REG) ...)  registers the ABI gives a fixed use (:zero :toc :tls :gp :platform :kernel
;;;;                             :assembler :veneer): never a value's)
;;;;     :host T                 the convention the recompiler's blocks keep on a CPU host of its ISA (the
;;;;                             recompiler's host key is the ISA's name: :x86-64, :i386, :a64, :ppc; ABI-OF-HOST);
;;;;                             or a build switch (a keyword): that of a build with it on, before the one of T
;;;;     :host-call PLIST        how a block calls C code through a pointer where the ABI has a TOC: :toc-save the
;;;;                             caller's save slot from the stack pointer; :descriptor (:entry OFF :toc OFF) a
;;;;                             pointer is a descriptor's address, or :entry-reg REG it is the code's, and the
;;;;                             callee wants it in REG
;;;;     :frame PLIST            stack-frame layout facts read by ABI-FRAME-LAYOUT and the host emitters:
;;;;                             :linkage N (bytes reserved at SP), :param-save N (parameter save area above
;;;;                             linkage), :lr-caller-off OFF (where a callee saves LR in its caller's frame),
;;;;                             :toc-save OFF (TOC save slot from SP), :fp-pair T (FP and link paired at frame
;;;;                             base)
;;;;
;;;;     :c-model PLIST          C data model facts read by tools/xcc (:char-signed T|NIL, :ldouble N,
;;;;                             :max-align N, optional :long N when LLP64 differs from :word-bits / 8)
;;;;     :object-model PLIST     the C++ object model (below), nil when the ABI's programs have none known
;;;;
;;;; The C++ object model is the ABI's too: where an object keeps its
;;;; virtual table pointer (vptr), the vtable's layout, how its entries and a
;;;; function pointer give code, how the type information (RTTI) is linked to
;;;; the bases, and how the tables are found in a program (by their symbols,
;;;; else by their shape). src/core/rtti.lisp reads these facts and nothing
;;;; else: it has no case for an architecture or a compiler. Offsets are in
;;;; bytes. An :object-model is
;;;;
;;;;   :kind :itanium | :msvc    the family of the layout ([ITANIUMCXX] or [MSVCRTTI])
;;;;   :ref "[CITE]"
;;;;   :pointer-bytes N          a data pointer's size in the program's objects (the PS3's PPU: 4)
;;;;   :vptr OFF                 where the vptr of a class's primary vtable sits in its object
;;;;   :vtable (:slot0 OFF :slot-bytes N ...)  from the address point (the vptr's value): slot 0,
;;;;                             each slot's size; Itanium :offset-to-top and :typeinfo (and
;;;;                             :address-point, the address point's offset from the _ZTV symbol);
;;;;                             MSVC :locator (the Complete Object Locator's pointer)
;;;;   :entries :absolute | (:relative N)  a slot holds the function pointer, or an N-byte signed
;;;;                             offset from the address point (relative vtables)
;;;;   :function-pointer PLIST   how a function pointer gives code: (:kind :address) its value;
;;;;                             :mode-bit B, bit B selects an instruction set (A32/T32) and is
;;;;                             not part of the address; (:kind :descriptor :entry OFF :toc OFF
;;;;                             :word-bytes N) the address of a descriptor whose word at :entry
;;;;                             is the code and at :toc the TOC (ELFv1's OPD)
;;;;   :member-pointer PLIST     a pointer to member function {ptr, adj}: :virtual-flag :ptr (ptr's
;;;;                             low bit set: ptr - 1 is the vtable offset) or :adj (adj's low bit;
;;;;                             adj >> 1 the this adjustment, ptr the vtable offset)
;;;;   :typeinfo PLIST           Itanium: the offsets in a type_info object: :name (the _ZTS
;;;;                             string's pointer), :si-base, :vmi-flags, :vmi-count, :vmi-bases,
;;;;                             :base-bytes (one __base_class_type_info), :offset-shift and the
;;;;                             masks of __offset_flags and __flags
;;;;   :typeinfo-vtables ((KIND SYMBOL) ...)  the vtables of the type_info classes a class's
;;;;                             type_info is made of (:class, :si, :vmi), by their symbols; with
;;;;                             no symbols they are found by the shape of the type_infos
;;;;   :locator, :type-descriptor, :hierarchy, :base-descriptor  MSVC: the offsets in the
;;;;                             Complete Object Locator, TypeDescriptor, ClassHierarchyDescriptor
;;;;                             and BaseClassDescriptor; :rva t, their references are 32-bit
;;;;                             offsets from the image base, which the locator's :self gives
;;;;   :names (PREFIX ...)       how a class's name in the type information starts (Itanium: the
;;;;                             mangled <name>'s first characters, a <source-name>'s length, N a
;;;;                             nested name, S a substitution (St: std::), Z a local name; MSVC
;;;;                             ".?AV", ".?AU")
;;;;   :untyped-vtables T        a program built with no RTTI (-fno-rtti) still has vtables, their
;;;;                             type_info slot 0: found by their shape, of no known class
;;;;   :symbols PLIST            the symbol prefixes of the vtables and type information
;;;;   :variants ((NAME . PLIST) ...)  a platform's or a compiler option's differences, as the
;;;;                             same keys (ABI-OBJECT-MODEL takes one by name)
;;;;
;;;; Only the facts somebody reads are declared; a key an ABI does not
;;;; give is nil. Each ABI cites the document it is read from (docs/refs.md).
;;;;
;;;; A thread's TLS slots are an ABI's too, a C library's or a system's
;;;; (DEFTLS, #2413): the register its thread pointer is in (a system
;;;; register's name, as A64's TPIDR_EL0, or one a DEFABI's :reserved :tls
;;;; names), and the words at it, each :SLOT-BYTES wide at TP + slot *
;;;; :SLOT-BYTES, by name. The HLE that makes a thread's block writes them by
;;;; name (TLS-SLOT-OFFSET, TLS-SLOT-INDEX); a recompiler that addresses a
;;;; guest thread's slots through the host's own TLS register reads their
;;;; count and width (TLS-SLOT-COUNT, TLS-SLOT-BYTES). Each TLS is declared
;;;; by the OS layer whose threads have it (src/os/android: bionic's). A TLS is
;;;;
;;;;   (deftls NAME :isa ISA :ref "[CITE]"
;;;;     :pointer REG            the thread pointer's register
;;;;     :slot-bytes N           a slot's width
;;;;     :slots ((SLOT INDEX) ...))  the slots by name (keywords), their indices from the pointer
;;;;
;;;; The ABI `none` gives no fact at all: a machine whose programs follow no
;;;; convention (hand-written assembly: the NES, the Game Boy, the Mega Drive
;;;; ...) names it, and so does every machine that names none. Whatever asks
;;;; an ABI takes its nils as "nothing known" and stays generic: no stack
;;;; pointer (no direct stack, no :stack-host register), no frame pointer,
;;;; no argument, result or callee-saved register, nothing reserved.

(in-package :core)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *abi-isas* nil "((isa :gprs (name...) :dwarf (name...)) ...): DEFABI-ISA's")
  (defvar *abis* nil "((name . plist) ...): DEFABI's")

  (defmacro defabi-isa (isa &key gprs dwarf)
    "ISA's general registers by name in encoding order (GPRS), and in the DWARF numbering its ABIs define (DWARF)"
    `(eval-when (:compile-toplevel :load-toplevel :execute)
       (setq *abi-isas* (acons ',isa (list :gprs ',gprs :dwarf ',dwarf) (remove ',isa *abi-isas* :key #'car)))
       ',isa))

  (defmacro defabi (name &rest plist)
    "the ABI NAME (header)"
    `(eval-when (:compile-toplevel :load-toplevel :execute)
       (setq *abis* (acons ',name ',plist (remove ',name *abis* :key #'car)))
       ',name))

  (defvar *tlses* nil "((name . plist) ...): DEFTLS's")

  (defmacro deftls (name &rest plist)
    "the TLS slots NAME (header)"
    `(eval-when (:compile-toplevel :load-toplevel :execute)
       (setq *tlses* (acons ',name ',plist (remove ',name *tlses* :key #'car)))
       ',name))

  (defun tls-fact (name key)
    "the fact KEY of TLS NAME (header)"
    (getf (or (cdr (assoc name *tlses* :test (lambda (a b) (string= (symbol-name a) (symbol-name b)))))
              (error "no TLS ~S (src/core/abi.lisp, DEFTLS: ~{~(~A~)~^ ~})" name (mapcar #'car *tlses*)))
          key))

  (defun tls-slot-index-of (name slot)
    "the index of SLOT of TLS NAME"
    (or (second (assoc slot (tls-fact name :slots)))
        (error "the TLS ~S has no slot ~S (its slots: ~{~(~S~)~^ ~})" name slot (mapcar #'car (tls-fact name :slots)))))

  (defun tls-slot-count-of (name)
    "the slots of TLS NAME counted from index 0 to its highest"
    (1+ (reduce #'max (mapcar #'second (tls-fact name :slots)) :initial-value -1)))

  (defun abi-plist (name)
    (or (cdr (assoc (if (stringp name) (intern (string-upcase name) :core) name) *abis*
                    :test (lambda (a b) (string= (symbol-name a) (symbol-name b)))))
        (error "no ABI ~S (src/core/abi.lisp: ~{~(~A~)~^ ~})" name (mapcar #'car *abis*))))

  (defun abi (name key)
    "the fact KEY of ABI NAME (header), nil when it gives none"
    (getf (abi-plist name) key))

  (defun abi-isa-names (isa which)
    (or (getf (cdr (assoc isa *abi-isas* :test (lambda (a b) (string= (symbol-name a) (symbol-name b))))) which)
        (error "the ISA ~S has no ~(~A~) names (DEFABI-ISA)" isa which)))

  (defun abi-reg-number (name reg)
    "REG (a register's name) of ABI NAME as its ISA encodes it"
    (or (position (string reg) (abi-isa-names (abi name :isa) :gprs) :test #'string-equal)
        (error "~S is not a general register of ~S's ISA" reg name)))

  (defun abi-reg-dwarf (name reg)
    "REG of ABI NAME as its DWARF numbering gives it"
    (or (position (string reg) (abi-isa-names (abi name :isa) :dwarf) :test #'string-equal)
        (error "~S has no DWARF number in ~S's ISA" reg name)))

  (defun abi-args (name class)
    "the registers ABI NAME passes arguments of CLASS (:int :float :vec) in, in order"
    (getf (abi name :args) class))

  (defun abi-results (name class)
    (getf (abi name :results) class))

  (defun abi-reserved (name role)
    "the register ABI NAME reserves for ROLE (:toc :tls :gp :platform ...), nil for none"
    (second (assoc role (abi name :reserved))))

  (defun abi-frame (name key)
    "the frame fact KEY of ABI NAME (:linkage :param-save :lr-caller-off :toc-save :fp-pair), nil for none"
    (getf (abi name :frame) key))

  (defun abi-arg-numbers (name &optional (class :int))
    "encoding numbers of ABI NAME's argument registers of CLASS, in order"
    (mapcar (lambda (r) (abi-reg-number name r)) (abi-args name class)))

  (defun abi-result-numbers (name &optional (class :int))
    "encoding numbers of ABI NAME's result registers of CLASS, in order"
    (mapcar (lambda (r) (abi-reg-number name r)) (abi-results name class)))

  (defun abi-callee-saved-numbers (name)
    "encoding numbers of ABI NAME's integer callee-saved registers, in order"
    (mapcar (lambda (r) (abi-reg-number name r)) (abi name :callee-saved)))

  (defun abi-align-up (n align)
    "smallest multiple of ALIGN >= N"
    (if (and align (> align 1))
        (* (ceiling n align) align)
        n))

  (defun abi-frame-layout (name &key (extra-slots 0) (save-regs :all) (with-link t))
    "derive an aligned block frame layout from DEFABI NAME alone:
     (:size :linkage :param-save :call-area :slot-bytes :align :lr-caller-off :lr-off :fp-off
      :toc-save :save-base :save-regs :extra-base)"
    (let* ((slot-bytes (ash (or (abi name :word-bits) 64) -3))
           (align (or (abi name :align) slot-bytes))
           (linkage (or (abi-frame name :linkage) 0))
           (param-save (or (abi-frame name :param-save) 0))
           (call-area (+ linkage param-save))
           (lr-caller (abi-frame name :lr-caller-off))
           (fp-pair (abi-frame name :fp-pair))
           (toc-save (or (abi-frame name :toc-save) (getf (abi name :host-call) :toc-save)))
           (regs (if (eq save-regs :all) (abi-callee-saved-numbers name) save-regs))
           (nregs (length regs))
           (fp-off nil) (lr-off nil) (extra-base 0) (save-base 0) (size 0))
      (cond
        (lr-caller
         (setq extra-base call-area
               save-base (+ extra-base (* extra-slots slot-bytes))
               size (abi-align-up (+ save-base (* nregs slot-bytes)) align)
               lr-off (and with-link (+ size lr-caller))))
        (fp-pair
         (setq fp-off (and with-link call-area)
               lr-off (and with-link (+ call-area slot-bytes))
               save-base (+ call-area (if with-link (* 2 slot-bytes) 0))
               extra-base (+ save-base (* nregs slot-bytes))
               size (abi-align-up (+ extra-base (* extra-slots slot-bytes)) align)))
        (t
         (let ((link-slot (and with-link (stringp (abi name :link)))))
           (setq lr-off (and link-slot call-area)
                 save-base (+ call-area (if link-slot slot-bytes 0))
                 extra-base (+ save-base (* nregs slot-bytes))
                 size (abi-align-up (+ extra-base (* extra-slots slot-bytes)) align)))))
      (list :size size :linkage linkage :param-save param-save :call-area call-area
            :slot-bytes slot-bytes :align align :lr-caller-off lr-caller :lr-off lr-off
            :fp-off fp-off :toc-save toc-save :save-base save-base :save-regs regs
            :extra-base extra-base)))

  (defun abi-call-frame-layout (name n-save-slots)
    "derive an aligned temporary call-argument save frame for N-SAVE-SLOTS words from DEFABI NAME:
     (:size :save-base :slot-bytes :align :call-area)"
    (let* ((slot-bytes (ash (or (abi name :word-bits) 64) -3))
           (align (or (abi name :align) slot-bytes))
           (call-area (+ (or (abi-frame name :linkage) 0) (or (abi-frame name :param-save) 0)))
           (size (abi-align-up (+ call-area (* n-save-slots slot-bytes)) align)))
      (list :size size :save-base call-area :slot-bytes slot-bytes :align align :call-area call-area)))

  (defun abi-callee-saved-slots (name state)
    "-> ((unit lsb width) ...): the bits of STATE's units (REGS-UNITS) ABI NAME's :callee-saved-bits keep"
    (loop for (file first last lsb width) in (abi name :callee-saved-bits)
          ;; a file of one register (no :count) has it as register 0 here, as REGS-UNIT's nil
          for one = (null (rf-count (regs-file state file)))
          append (loop for n from first to last collect (list (regs-unit state file (if one nil n)) lsb width))))

  (defun abi-fixed-regs (name)
    "the registers of ABI NAME that never hold a value a function computes: the stack pointer, the reserved ones,
     and the frame pointer when the ABI does not let a compiler omit it"
    (remove nil (append (list (abi name :sp) (and (not (abi name :fp-optional)) (abi name :fp)))
                        (mapcar #'second (abi name :reserved)))))

  (defun abi-object-model (name &optional variant)
    "the C++ object model of ABI NAME (header), its VARIANT's keys over the base ones; nil when the ABI gives
     none (devirtualisation and :via :vtable off)"
    (let ((m (abi name :object-model)))
      (cond ((null m) nil)
            ((null variant) m)
            (t (let ((v (assoc variant (getf m :variants) :test #'string-equal)))
                 (unless v (error "the object model of ~S has no variant ~S (~{~(~A~)~^ ~})" name variant
                                  (mapcar #'car (getf m :variants))))
                 (append (cdr v) m))))))

  (defun abi-om (name key &optional variant)
    "the fact KEY of ABI NAME's object model (VARIANT's where it gives one)"
    (getf (abi-object-model name variant) key))

  (defun abi-c-model (name)
    "the C data model of ABI NAME as a plist (:short :int :long :llong :ptr :ldouble :max-align :char-signed),
     derived from :word-bits, :align and :c-model"
    (let* ((wb (abi name :word-bits))
           (cm (abi name :c-model))
           (ptr (if wb (ash wb -3) 0)))
      (when (and wb (> ptr 0))
        (list :short 2
              :int 4
              :long (or (getf cm :long) ptr)
              :llong 8
              :ptr ptr
              :ldouble (or (getf cm :ldouble) (if (= wb 64) 16 8))
              :max-align (or (getf cm :max-align) (abi name :align) ptr)
              :char-signed (if (getf cm :char-signed) 1 0)))))

  (defun abi-of-build ()
    "the guest ABI the build's machine names (its machine.cmake's XSPE_MACHINE_ABI), none when it names none"
    (or (getf (find-model 'build nil) :abi) 'none))

  (defun abi-hosts ()
    "the recompiler's host keys: the ISAs of the ABIs that declare :host"
    (remove-duplicates (loop for (name . plist) in (reverse *abis*)
                             when (getf plist :host) collect (intern (symbol-name (getf plist :isa)) :keyword))))

  (defun abi-of-host (host)
    "the ABI of host HOST (the recompiler's key: the ISA's name, :x86-64 :i386 :a64) on the build's platform:
     the one of its ISA that declares :host, with a switch the build has on before the one with T"
    (or (let ((mine (remove-if-not (lambda (e) (and (getf (cdr e) :host) (getf (cdr e) :isa)
                                                    (string= (symbol-name (getf (cdr e) :isa)) (symbol-name host))))
                                   *abis*)))
          (car (or (find-if (lambda (e) (member (getf (cdr e) :host) (build-features))) mine)
                   (find-if (lambda (e) (eq (getf (cdr e) :host) t)) mine))))
        (error "no host ABI for ~S (DEFABI :host; the hosts: ~{~S~^ ~})" host (abi-hosts)))))

;; constants for run-time code: REG a register's name or a key of the ABI that names one (:sp :fp :link)
(defmacro abi-number (name reg)
  "the encoding number of REG of ABI NAME (a constant)"
  (abi-reg-number name (if (keywordp reg) (abi name reg) reg)))

(defmacro abi-reserved-number (name role)
  "the encoding number of the register reserved for ROLE in ABI NAME (a constant)"
  (abi-reg-number name (abi-reserved name role)))

(defmacro abi-dwarf (name reg)
  "the DWARF number of REG of ABI NAME (a constant)"
  (abi-reg-dwarf name (if (keywordp reg) (abi name reg) reg)))

;;; ---- the ISAs' register names ------------------------------------------------------------------

(defabi-isa x86-64
  :gprs ("RAX" "RCX" "RDX" "RBX" "RSP" "RBP" "RSI" "RDI" "R8" "R9" "R10" "R11" "R12" "R13" "R14" "R15")
  ;; [X86PSABI], the DWARF register numbers
  :dwarf ("RAX" "RDX" "RCX" "RBX" "RSI" "RDI" "RBP" "RSP" "R8" "R9" "R10" "R11" "R12" "R13" "R14" "R15" "RIP"))

(defabi-isa i386
  :gprs ("EAX" "ECX" "EDX" "EBX" "ESP" "EBP" "ESI" "EDI")
  :dwarf ("EAX" "ECX" "EDX" "EBX" "ESP" "EBP" "ESI" "EDI"))

;; X31 is SP or the zero register by the form; DWARF's 31 is SP ([AADWARF64])
(defabi-isa a64
  :gprs ("X0" "X1" "X2" "X3" "X4" "X5" "X6" "X7" "X8" "X9" "X10" "X11" "X12" "X13" "X14" "X15" "X16" "X17"
         "X18" "X19" "X20" "X21" "X22" "X23" "X24" "X25" "X26" "X27" "X28" "X29" "X30" "SP")
  :dwarf ("X0" "X1" "X2" "X3" "X4" "X5" "X6" "X7" "X8" "X9" "X10" "X11" "X12" "X13" "X14" "X15" "X16" "X17"
          "X18" "X19" "X20" "X21" "X22" "X23" "X24" "X25" "X26" "X27" "X28" "X29" "X30" "SP"))

(defabi-isa mips
  :gprs ("R0" "R1" "R2" "R3" "R4" "R5" "R6" "R7" "R8" "R9" "R10" "R11" "R12" "R13" "R14" "R15" "R16" "R17"
         "R18" "R19" "R20" "R21" "R22" "R23" "R24" "R25" "R26" "R27" "R28" "R29" "R30" "R31")
  :dwarf ("R0" "R1" "R2" "R3" "R4" "R5" "R6" "R7" "R8" "R9" "R10" "R11" "R12" "R13" "R14" "R15" "R16" "R17"
          "R18" "R19" "R20" "R21" "R22" "R23" "R24" "R25" "R26" "R27" "R28" "R29" "R30" "R31"))

(defabi-isa ppc
  :gprs ("R0" "R1" "R2" "R3" "R4" "R5" "R6" "R7" "R8" "R9" "R10" "R11" "R12" "R13" "R14" "R15" "R16" "R17"
         "R18" "R19" "R20" "R21" "R22" "R23" "R24" "R25" "R26" "R27" "R28" "R29" "R30" "R31")
  :dwarf ("R0" "R1" "R2" "R3" "R4" "R5" "R6" "R7" "R8" "R9" "R10" "R11" "R12" "R13" "R14" "R15" "R16" "R17"
          "R18" "R19" "R20" "R21" "R22" "R23" "R24" "R25" "R26" "R27" "R28" "R29" "R30" "R31"))

(defabi-isa a32
  :gprs ("R0" "R1" "R2" "R3" "R4" "R5" "R6" "R7" "R8" "R9" "R10" "R11" "R12" "R13" "R14" "R15")
  :dwarf ("R0" "R1" "R2" "R3" "R4" "R5" "R6" "R7" "R8" "R9" "R10" "R11" "R12" "R13" "R14" "R15"))

;; X0-X31 as [RVUNPRIV] 2.1 names them (ra, sp, gp, tp, t0-t6, s0-s11 and a0-a7 are the psABI's names for them);
;; DWARF's 0-31 are X0-X31 ([RVPSABI], "DWARF Register Numbers")
(defabi-isa rv64
  :gprs ("X0" "X1" "X2" "X3" "X4" "X5" "X6" "X7" "X8" "X9" "X10" "X11" "X12" "X13" "X14" "X15" "X16" "X17"
         "X18" "X19" "X20" "X21" "X22" "X23" "X24" "X25" "X26" "X27" "X28" "X29" "X30" "X31")
  :dwarf ("X0" "X1" "X2" "X3" "X4" "X5" "X6" "X7" "X8" "X9" "X10" "X11" "X12" "X13" "X14" "X15" "X16" "X17"
          "X18" "X19" "X20" "X21" "X22" "X23" "X24" "X25" "X26" "X27" "X28" "X29" "X30" "X31"))

(defabi-isa sh
  :gprs ("R0" "R1" "R2" "R3" "R4" "R5" "R6" "R7" "R8" "R9" "R10" "R11" "R12" "R13" "R14" "R15")
  :dwarf ("R0" "R1" "R2" "R3" "R4" "R5" "R6" "R7" "R8" "R9" "R10" "R11" "R12" "R13" "R14" "R15"))

(defmacro defabi-isa-numbered (isa prefix count)
  "ISA's COUNT general registers named PREFIX0, PREFIX1 ... in encoding order, and no DWARF numbering"
  `(defabi-isa ,isa :gprs ,(loop for i below count collect (format nil "~A~D" prefix i))))

;; the C bitcode's 256 registers (src/isa/cbc/state.lisp)
(defabi-isa-numbered cbc "R" 256)

;;; ---- the ABIs ----------------------------------------------------------------------------------

;; no convention: the machine's programs give no facts (header)
(defabi none :isa nil :ref "none: no convention to cite")

;; tools/xcc's convention for the C bitcode, whose ISA knows only R254, the return address. The first eight named
;; arguments are in R0 to R7, the result in R0. A call keeps no value in a register: the caller keeps what is live
;; across it in its frame, and the callee preserves only the stack pointer, R255 (a frame a multiple of 16 bytes).
;; R8 takes the address a struct result goes to, which the callee gives back in R0; R9 that of the arguments past
;; the eighth. R252 is the thread pointer, which the host sets and no instruction writes; R253 a big frame's
;; offset, set before each use
(defabi xcc :isa cbc :ref "tools/xcc/README.md, \"The convention is lower.c's\""
  :word-bits 64
  :sp "R255" :grows :down :align 16
  :link "R254"
  :args (:int ("R0" "R1" "R2" "R3" "R4" "R5" "R6" "R7"))
  :struct-result "R8"
  :stack-args "R9"
  :results (:int ("R0"))
  :callee-saved ("R244" "R245" "R246" "R247" "R248" "R249" "R250" "R251" "R255")
  :reserved ((:tls "R252") (:assembler "R253")))

;; System V AMD64: the PS4/PS5 (orbis) guest, and the x86-64 host on unix
(defabi sysv-x86-64 :isa x86-64 :ref "[X86PSABI] \"Function Calling Sequence\""
  :host t
  :frame (:linkage 0 :param-save 0)
  :word-bits 64
  :sp "RSP" :grows :down :align 16 :red-zone 128
  :fp "RBP" :fp-optional t :link :stack
  :args (:int ("RDI" "RSI" "RDX" "RCX" "R8" "R9")
         :float ("XMM0" "XMM1" "XMM2" "XMM3" "XMM4" "XMM5" "XMM6" "XMM7"))
  :results (:int ("RAX" "RDX") :float ("XMM0" "XMM1"))
  :callee-saved ("RBX" "RBP" "R12" "R13" "R14" "R15")
  :c-model (:char-signed t :ldouble 16 :max-align 16)
;; the C++ object model: Itanium's, as clang and GCC give it on x86-64 (the PS4's and the PS5's programs too:
;; no difference is known there *(unverified: from memory)*)
  :object-model
  (:kind :itanium :ref "[ITANIUMCXX] 2.3.2, 2.5, 2.9.4; [LIBCXXRT] typeinfo.h"
   :pointer-bytes 8 :vptr 0
   :vtable (:offset-to-top -16 :typeinfo -8 :slot0 0 :slot-bytes 8 :address-point 16)
   :entries :absolute
   :function-pointer (:kind :address)
   :member-pointer (:virtual-flag :ptr)
   :typeinfo (:name 8 :si-base 16 :vmi-flags 16 :vmi-count 20 :vmi-bases 24 :base-bytes 16 :offset-shift 8
              :virtual-mask 1 :public-mask 2 :repeat-mask 1 :diamond-mask 2)
   :typeinfo-vtables ((:class "_ZTVN10__cxxabiv117__class_type_infoE")
                      (:si "_ZTVN10__cxxabiv120__si_class_type_infoE")
                      (:vmi "_ZTVN10__cxxabiv121__vmi_class_type_infoE"))
   :names ("1" "2" "3" "4" "5" "6" "7" "8" "9" "N" "S" "Z")
   :untyped-vtables t
   :symbols (:vtable "_ZTV" :typeinfo "_ZTI" :name "_ZTS")
   ;; clang's -fexperimental-relative-c++-abi-vtables (Fuchsia): 32-bit entries from the address point, the
   ;; type_info through a proxy word ([CLANG19] CGVTables.cpp, addRelativeComponent)
   :variants ((:relative :vtable (:offset-to-top -8 :typeinfo -4 :slot0 0 :slot-bytes 4 :address-point 8)
               :entries (:relative 4) :typeinfo-proxy t))))

;; Microsoft x64: the Xbox Series (xsx) guest, a Windows PE32+ program. One register a position,
;; whichever class (the 1st argument RCX or XMM0, the 2nd RDX or XMM1, ...); the caller leaves 32
;; bytes of home space above the return address (the hook layout's :win64, src/core/hook.lisp); no
;; red zone. XMM6-XMM15 are callee-saved as well (:callee-saved-bits)
(defabi win64 :isa x86-64 :ref "[MSX64ABI] \"x64 calling convention\" *(unverified: from memory)*"
  :frame (:linkage 32 :param-save 0)
  :word-bits 64
  :sp "RSP" :grows :down :align 16 :red-zone 0
  :fp "RBP" :fp-optional t :link :stack
  :args (:int ("RCX" "RDX" "R8" "R9")
         :float ("XMM0" "XMM1" "XMM2" "XMM3"))
  :results (:int ("RAX") :float ("XMM0"))
  :callee-saved ("RBX" "RBP" "RDI" "RSI" "R12" "R13" "R14" "R15")
  :callee-saved-bits ((xmm 6 15 0 128))
  :c-model (:char-signed t :ldouble 8 :max-align 8 :long 4)
  ;; MSVC's object model on x64: the vfptr at 0, the vftable's slot -1 the Complete Object Locator's address;
  ;; the locator, TypeDescriptor, ClassHierarchyDescriptor and BaseClassDescriptors refer to each other by
  ;; 32-bit offsets from the image base, which the locator gives itself (pSelf) ([MSVCRTTI]: clang's
  ;; MicrosoftCXXABI.cpp and RecordLayoutBuilder.cpp, [CLANG19]). A virtual function's member pointer is a
  ;; vcall thunk's address, no flag *(unverified: from memory)*
  :object-model
  (:kind :msvc :ref "[MSVCRTTI]"
   :pointer-bytes 8 :vptr 0
   :vtable (:locator -8 :slot0 0 :slot-bytes 8)
   :entries :absolute
   :function-pointer (:kind :address)
   :member-pointer (:virtual-flag nil)
   :locator (:signature 0 :signature-value 1 :offset 4 :cd-offset 8 :type 12 :hierarchy 16 :self 20 :rva t)
   :type-descriptor (:vtable 0 :name 16)
   :hierarchy (:attributes 4 :count 8 :array 12 :multiple 1 :virtual 2 :ambiguous 4)
   :base-descriptor (:type 0 :contained 4 :mdisp 8 :pdisp 12 :vdisp 16 :attributes 20 :hierarchy 24
                     :virtual 16 :has-hierarchy 64)
   :names (".?AV" ".?AU")
   :symbols (:vtable "??_7" :locator "??_R4" :type "??_R0" :hierarchy "??_R3" :base-array "??_R2"
             :base "??_R1")))

;; System V i386 (cdecl): the IA-32 host
(defabi sysv-i386 :isa i386 :ref "[I386PSABI] \"Function Calling Sequence\""
  :host t
  :frame (:linkage 0 :param-save 0)
  :word-bits 32
  :sp "ESP" :grows :down :align 16 :red-zone 0
  :fp "EBP" :fp-optional t :link :stack
  :args (:int ())
  :results (:int ("EAX" "EDX") :float ("ST0"))
  :callee-saved ("EBX" "EBP" "ESI" "EDI")
  :c-model (:char-signed t :ldouble 12 :max-align 4)
;; Itanium with 4-byte pointers ([ITANIUMCXX]; __offset_flags is a long: 4 bytes)
  :object-model
  (:kind :itanium :ref "[ITANIUMCXX] 2.3.2, 2.5, 2.9.4; [LIBCXXRT] typeinfo.h"
   :pointer-bytes 4 :vptr 0
   :vtable (:offset-to-top -8 :typeinfo -4 :slot0 0 :slot-bytes 4 :address-point 8)
   :entries :absolute
   :function-pointer (:kind :address)
   :member-pointer (:virtual-flag :ptr)
   :typeinfo (:name 4 :si-base 8 :vmi-flags 8 :vmi-count 12 :vmi-bases 16 :base-bytes 8 :offset-shift 8
              :virtual-mask 1 :public-mask 2 :repeat-mask 1 :diamond-mask 2)
   :typeinfo-vtables ((:class "_ZTVN10__cxxabiv117__class_type_infoE")
                      (:si "_ZTVN10__cxxabiv120__si_class_type_infoE")
                      (:vmi "_ZTVN10__cxxabiv121__vmi_class_type_infoE"))
   :names ("1" "2" "3" "4" "5" "6" "7" "8" "9" "N" "S" "Z")
   :untyped-vtables t
   :symbols (:vtable "_ZTV" :typeinfo "_ZTI" :name "_ZTS")))

;; 32-bit PowerPC EABI / SVR4: GameCube (Gekko), Wii (Broadway), Wii U (Espresso). R1 is SP (8-byte
;; aligned under EABI, 16 under SVR4), LR is the link register, R2/R13 are the small-data bases
;; (_SDA2_BASE_ / _SDA_BASE_), R3-R10 integer args, F1-F8 float args, R3/R3:R4 integer result, F1 float result.
(defabi ppc32-eabi :isa ppc :ref "[PPC32PEM] *(unverified: from memory)*"
  :word-bits 32
  :sp "R1" :grows :down :align 8 :red-zone 0
  :fp "R31" :fp-optional t :link :lr
  :args (:int ("R3" "R4" "R5" "R6" "R7" "R8" "R9" "R10")
         :float ("F1" "F2" "F3" "F4" "F5" "F6" "F7" "F8"))
  :results (:int ("R3" "R4") :float ("F1"))
  :callee-saved ("R14" "R15" "R16" "R17" "R18" "R19" "R20" "R21" "R22" "R23" "R24" "R25" "R26" "R27" "R28"
                 "R29" "R30" "R31")
  ;; CR2-CR4 (the CR's bits 12-23, CR0 its top nibble) and F14-F31 (the FPRs; a paired single's ps1 half is
  ;; no DEFREGS file)
  :callee-saved-bits ((cr 0 0 12 12) (fpr 14 31 0 64))
  :reserved ((:sda2 "R2") (:sda "R13"))
  :c-model (:char-signed nil :ldouble 8 :max-align 8)
  :object-model nil)

;; SuperH ELF (GCC / Renesas): Saturn (SH-2), Dreamcast (SH-4). R15 is SP, R14 optional FP, PR the link
;; register, R4-R7 integer args, FR4-FR11 single-precision float args (even pairs DR4/DR6/DR8/DR10 for
;; doubles), R0/R0:R1 integer result, FR0/FR0:FR1 float result.
(defabi sh-elf :isa sh :ref "[SH4SM] *(unverified: from memory)*"
  :word-bits 32
  :float-bits 32
  :sp "R15" :grows :down :align 4 :red-zone 0
  :fp "R14" :fp-optional t :link :pr
  :args (:int ("R4" "R5" "R6" "R7")
         :float ("FR4" "FR5" "FR6" "FR7" "FR8" "FR9" "FR10" "FR11"))
  :results (:int ("R0" "R1") :float ("FR0" "FR1"))
  :callee-saved ("R8" "R9" "R10" "R11" "R12" "R13" "R14")
  :c-model (:char-signed t :ldouble 8 :max-align 4)
  :object-model nil)

;; AAPCS64: the Switch (horizon) guest and the A64 host. X29 is the frame record's, X30 the link (both the
;; frame's, kept by its record, not by a callee as a value); X16/X17 a veneer's; X18 the platform's
(defabi aapcs64 :isa a64 :ref "[AAPCS64] 6.1, 6.4"
  :host t
  :frame (:linkage 0 :param-save 0 :fp-pair t)
  :word-bits 64
  :sp "SP" :grows :down :align 16 :red-zone 0
  :fp "X29" :fp-optional t :link "X30"
  :args (:int ("X0" "X1" "X2" "X3" "X4" "X5" "X6" "X7")
         :float ("V0" "V1" "V2" "V3" "V4" "V5" "V6" "V7"))
  :results (:int ("X0" "X1") :float ("V0" "V1"))
  :callee-saved ("X19" "X20" "X21" "X22" "X23" "X24" "X25" "X26" "X27" "X28")
  ;; of V8-V15 only the low 64 bits (D8-D15): [AAPCS64] 6.1.2
  :callee-saved-bits ((vreg 8 15 0 64))
  :reserved ((:veneer "X16") (:veneer "X17") (:platform "X18"))
  :c-model (:char-signed nil :ldouble 16 :max-align 16)
;; Itanium with the Arm 64-bit C++ ABI's pointer to member function: the virtual flag in adj's low bit, as code
;; addresses use every bit of ptr ([CPPABI64] 4.2.1; clang's GenericAArch64, [CLANG19] ItaniumCXXABI.cpp). The
;; Switch's programs (clang) take it as is
  :object-model
  (:kind :itanium :ref "[ITANIUMCXX] 2.3.2, 2.5, 2.9.4; [CPPABI64] 4.2.1; [LIBCXXRT] typeinfo.h"
   :pointer-bytes 8 :vptr 0
   :vtable (:offset-to-top -16 :typeinfo -8 :slot0 0 :slot-bytes 8 :address-point 16)
   :entries :absolute
   :function-pointer (:kind :address)
   :member-pointer (:virtual-flag :adj)
   :typeinfo (:name 8 :si-base 16 :vmi-flags 16 :vmi-count 20 :vmi-bases 24 :base-bytes 16 :offset-shift 8
              :virtual-mask 1 :public-mask 2 :repeat-mask 1 :diamond-mask 2)
   :typeinfo-vtables ((:class "_ZTVN10__cxxabiv117__class_type_infoE")
                      (:si "_ZTVN10__cxxabiv120__si_class_type_infoE")
                      (:vmi "_ZTVN10__cxxabiv121__vmi_class_type_infoE"))
   :names ("1" "2" "3" "4" "5" "6" "7" "8" "9" "N" "S" "Z")
   :untyped-vtables t
   :symbols (:vtable "_ZTV" :typeinfo "_ZTI" :name "_ZTS")
   ;; clang's -fexperimental-relative-c++-abi-vtables (Fuchsia): 32-bit entries from the address point, the
   ;; type_info through a proxy word ([CLANG19] CGVTables.cpp, addRelativeComponent)
   :variants ((:relative :vtable (:offset-to-top -8 :typeinfo -4 :slot0 0 :slot-bytes 4 :address-point 8)
               :entries (:relative 4) :typeinfo-proxy t))))

;; the MIPS o32 convention: the PS1's (PsyQ's compiler), the N64's (libultra's) and the PS2 IOP's programs. $26/$27
;; (k0, k1) are the kernel's, $1 (at) the assembler's, $28 (gp) the small data's base
(defabi mips-o32 :isa mips :ref "[SYSVMIPS] 3, \"Function Calling Sequence\""
  :word-bits 32
  :sp "R29" :grows :down :align 8 :red-zone 0
  :fp "R30" :fp-optional t :link "R31"
  ;; the floats: $f12/$f14 the first two arguments, $f0 the result, a double in an even/odd pair of 32-bit
  ;; registers (:float-bits)
  :float-bits 32
  :args (:int ("R4" "R5" "R6" "R7") :float ("F12" "F13" "F14" "F15"))
  :results (:int ("R2" "R3") :float ("F0" "F1" "F2" "F3"))
  :callee-saved ("R16" "R17" "R18" "R19" "R20" "R21" "R22" "R23" "R30")
  :reserved ((:zero "R0") (:assembler "R1") (:kernel "R26") (:kernel "R27") (:gp "R28"))
  :c-model (:char-signed t :ldouble 8 :max-align 8)
  ;; no C++ object model: the PS1's and the N64's programs are C (PsyQ, libultra), and the C++ of the MIPS
  ;; consoles' older SDKs (g++ 2.x: the vptr after the first class's members, thunk or {delta, index, pfn}
  ;; vtable entries) is not described from a source yet (docs/todo.md, "Shared hooks")
  :object-model nil)

;; the MIPS EABI32 convention: the PSP's (Allegrex, pspsdk) programs: eight integer argument registers
;; a0-a3 and t0-t3 (R4-R11), eight single-precision float argument registers F12-F19, v0/v1 (R2/R3) and
;; F0 results, 16-byte stack alignment ([PSPSDK])
(defabi mips-eabi32 :isa mips :ref "[PSPSDK] *(unverified: from memory)*"
  :word-bits 32
  :float-bits 32
  :sp "R29" :grows :down :align 16 :red-zone 0
  :fp "R30" :fp-optional t :link "R31"
  :args (:int ("R4" "R5" "R6" "R7" "R8" "R9" "R10" "R11")
         :float ("F12" "F13" "F14" "F15" "F16" "F17" "F18" "F19"))
  :results (:int ("R2" "R3") :float ("F0" "F1"))
  :callee-saved ("R16" "R17" "R18" "R19" "R20" "R21" "R22" "R23" "R30")
  :reserved ((:zero "R0") (:assembler "R1") (:kernel "R26") (:kernel "R27") (:gp "R28"))
  :c-model (:char-signed t :ldouble 8 :max-align 8)
  :object-model nil)

;; the MIPS EABI64 convention: the PS2's EE (R5900, ps2sdk / ee-gcc) programs: 64-bit GPRs, eight integer
;; argument registers a0-a3 and t0-t3 (R4-R11), eight single-precision float argument registers F12-F19
;; (R5900 COP1 is single-precision only), v0/v1 (R2/R3) and F0/F1 results, 16-byte stack alignment ([EEUM]; [PS2SDK])
(defabi mips-eabi64 :isa mips :ref "[PS2SDK] *(unverified: from memory)*"
  :word-bits 64
  :float-bits 32
  :sp "R29" :grows :down :align 16 :red-zone 0
  :fp "R30" :fp-optional t :link "R31"
  :args (:int ("R4" "R5" "R6" "R7" "R8" "R9" "R10" "R11")
         :float ("F12" "F13" "F14" "F15" "F16" "F17" "F18" "F19"))
  :results (:int ("R2" "R3") :float ("F0" "F1"))
  :callee-saved ("R16" "R17" "R18" "R19" "R20" "R21" "R22" "R23" "R30")
  :reserved ((:zero "R0") (:assembler "R1") (:kernel "R26") (:kernel "R27") (:gp "R28"))
  :c-model (:char-signed t :ldouble 16 :max-align 16)
  :object-model nil)

;; the same registers under version 2 of the ABI ([PPC64ELFV2]: musl's big-endian PowerPC64, and the PS3 kit's own
;; code, docs/ps3-host.md): a function pointer is the code's address, which the callee wants in R12 to find its TOC,
;; and the TOC's save slot is at 24
(defabi ppc64-elfv2 :isa ppc :ref "[PPC64ELFV2] 2.2 (the registers, the stack frame), 2.3.2 (the entries)"
  :host :ppc-elfv2 :host-call (:toc-save 24 :entry-reg "R12")
  :frame (:linkage 32 :param-save 0 :lr-caller-off 16 :toc-save 24)
  :word-bits 64
  :sp "R1" :grows :down :align 16 :red-zone 288
  :fp nil :link :lr
  :args (:int ("R3" "R4" "R5" "R6" "R7" "R8" "R9" "R10")
         :float ("F1" "F2" "F3" "F4" "F5" "F6" "F7" "F8" "F9" "F10" "F11" "F12" "F13")
         :vec ("V2" "V3" "V4" "V5" "V6" "V7" "V8" "V9" "V10" "V11" "V12" "V13"))
  :results (:int ("R3") :float ("F1") :vec ("V2"))
  :callee-saved ("R14" "R15" "R16" "R17" "R18" "R19" "R20" "R21" "R22" "R23" "R24" "R25" "R26" "R27" "R28"
                 "R29" "R30" "R31")
  ;; CR2-CR4 (the CR's bits 12-23, CR0 its top nibble), F14-F31, V20-V31 and VRSAVE ([PPC64ELF] 3.2.1, the
  ;; registers' roles)
  :callee-saved-bits ((cr 0 0 12 12) (fpr 14 31 0 64) (vr 20 31 0 128) (vrsave 0 0 0 32))
  :reserved ((:toc "R2") (:tls "R13"))
  :c-model (:char-signed nil :ldouble 16 :max-align 16)
  :object-model nil)

;; the 64-bit PowerPC ELF ABI as the PS3's PPU programs and a PPC64 host use it (src/sys/ps3/lv2/abi.lisp);
;; the link is LR, a special register, and VMX arguments/results use V2-V13 / V2 (V20-V31 callee-saved)
(defabi ppc64-elf :isa ppc :ref "[PPC64ELF], the calling convention"
  :host t :host-call (:toc-save 40 :descriptor (:entry 0 :toc 8))
  :frame (:linkage 48 :param-save 64 :lr-caller-off 16 :toc-save 40)
  :word-bits 64
  :sp "R1" :grows :down :align 16 :red-zone 288
  :fp nil :link :lr
  :args (:int ("R3" "R4" "R5" "R6" "R7" "R8" "R9" "R10")
         :float ("F1" "F2" "F3" "F4" "F5" "F6" "F7" "F8" "F9" "F10" "F11" "F12" "F13")
         :vec ("V2" "V3" "V4" "V5" "V6" "V7" "V8" "V9" "V10" "V11" "V12" "V13"))
  :results (:int ("R3") :float ("F1") :vec ("V2"))
  :callee-saved ("R14" "R15" "R16" "R17" "R18" "R19" "R20" "R21" "R22" "R23" "R24" "R25" "R26" "R27" "R28"
                 "R29" "R30" "R31")
  ;; CR2-CR4 (the CR's bits 12-23, CR0 its top nibble), F14-F31, V20-V31 and VRSAVE ([PPC64ELF] 3.2.1, the
  ;; registers' roles)
  :callee-saved-bits ((cr 0 0 12 12) (fpr 14 31 0 64) (vr 20 31 0 128) (vrsave 0 0 0 32))
  :reserved ((:toc "R2") (:tls "R13"))
  :c-model (:char-signed nil :ldouble 16 :max-align 16)
;; Itanium as the PS3's PPU programs have it: 4-byte pointers (the lv2 ABI's 32-bit addresses), and a
;; function pointer (a vtable's slot too) the address of an 8-byte OPD, the entry then the TOC, two words
;; ([PPC64ELF] 3.2.5 "Function Descriptors" for the descriptor; its 32-bit form on the PS3 *(unverified: from
;; memory)*, src/sys/ps3/lv2/abi.lisp reads OPDs so)
  :object-model
  (:kind :itanium :ref "[ITANIUMCXX] 2.3.2, 2.5, 2.9.4; [PPC64ELF] 3.2.5; [LIBCXXRT] typeinfo.h"
   :pointer-bytes 4 :vptr 0
   :vtable (:offset-to-top -8 :typeinfo -4 :slot0 0 :slot-bytes 4 :address-point 8)
   :entries :absolute
   :function-pointer (:kind :descriptor :entry 0 :toc 4 :word-bytes 4)
   :member-pointer (:virtual-flag :ptr)
   :typeinfo (:name 4 :si-base 8 :vmi-flags 8 :vmi-count 12 :vmi-bases 16 :base-bytes 8 :offset-shift 8
              :virtual-mask 1 :public-mask 2 :repeat-mask 1 :diamond-mask 2)
   :typeinfo-vtables ((:class "_ZTVN10__cxxabiv117__class_type_infoE")
                      (:si "_ZTVN10__cxxabiv120__si_class_type_infoE")
                      (:vmi "_ZTVN10__cxxabiv121__vmi_class_type_infoE"))
   :names ("1" "2" "3" "4" "5" "6" "7" "8" "9" "N" "S" "Z")
   :untyped-vtables t
   :symbols (:vtable "_ZTV" :typeinfo "_ZTI" :name "_ZTS")
   ;; the 64-bit ELFv1 program: 8-byte pointers, a 24-byte OPD (entry, TOC, environment)
   :variants ((:lp64 :pointer-bytes 8
               :vtable (:offset-to-top -16 :typeinfo -8 :slot0 0 :slot-bytes 8 :address-point 16)
               :function-pointer (:kind :descriptor :entry 0 :toc 8 :word-bytes 8)
               :typeinfo (:name 8 :si-base 16 :vmi-flags 16 :vmi-count 20 :vmi-bases 24 :base-bytes 16
                          :offset-shift 8 :virtual-mask 1 :public-mask 2 :repeat-mask 1 :diamond-mask 2)))))

;; AAPCS32 (the base standard, the VFP variant's float registers): the Vita's and the 3DS's programs. It names no
;; frame pointer (R11 in A32 code and R7 in T32 code are compilers' conventions)
(defabi aapcs32 :isa a32 :ref "[AAPCS32] 6.1, 6.5"
  :word-bits 32
  :sp "R13" :grows :down :align 8 :red-zone 0
  :fp nil :link "R14"
  :args (:int ("R0" "R1" "R2" "R3")
         :float ("S0" "S1" "S2" "S3" "S4" "S5" "S6" "S7" "S8" "S9" "S10" "S11" "S12" "S13" "S14" "S15"))
  ;; a double result in D0 (S0 and S1: :float-bits), a homogeneous aggregate in up to S0-S3
  :float-bits 32
  :results (:int ("R0" "R1") :float ("S0" "S1" "S2" "S3"))
  :callee-saved ("R4" "R5" "R6" "R7" "R8" "R9" "R10" "R11")
  :reserved ((:platform "R9"))
  :c-model (:char-signed nil :ldouble 8 :max-align 8)
;; Itanium with the Arm C++ ABI's deltas ([CPPABI32]): the pointer to member function's virtual flag in adj's
;; low bit (4.2.1), as a T32 function's address has bit 0 set (a function pointer's bit 0 selects T32: [AAPCS32]
;; 5.6, interworking *(unverified: from memory)*); the key function, guard variables and __aeabi_atexit differ
;; too, which no reader here needs. The Vita's (SN/clang) and the 3DS's (armcc) programs
  :object-model
  (:kind :itanium :ref "[ITANIUMCXX] 2.3.2, 2.5, 2.9.4; [CPPABI32] 4.2.1; [LIBCXXRT] typeinfo.h"
   :pointer-bytes 4 :vptr 0
   :vtable (:offset-to-top -8 :typeinfo -4 :slot0 0 :slot-bytes 4 :address-point 8)
   :entries :absolute
   :function-pointer (:kind :address :mode-bit 0)
   :member-pointer (:virtual-flag :adj)
   :typeinfo (:name 4 :si-base 8 :vmi-flags 8 :vmi-count 12 :vmi-bases 16 :base-bytes 8 :offset-shift 8
              :virtual-mask 1 :public-mask 2 :repeat-mask 1 :diamond-mask 2)
   :typeinfo-vtables ((:class "_ZTVN10__cxxabiv117__class_type_infoE")
                      (:si "_ZTVN10__cxxabiv120__si_class_type_infoE")
                      (:vmi "_ZTVN10__cxxabiv121__vmi_class_type_infoE"))
   :names ("1" "2" "3" "4" "5" "6" "7" "8" "9" "N" "S" "Z")
   :untyped-vtables t
   :symbols (:vtable "_ZTV" :typeinfo "_ZTI" :name "_ZTS")))

;; The RISC-V psABI's integer calling convention with the D extension's floats (LP64D): the RV64 host on unix (no
;; recompiler layer writes its code yet: its register map is derived, src/rec/regmap.lisp). X1 (ra) the link, X8
;; (s0) the frame pointer a compiler may omit, X3 (gp) the linker's global pointer, X4 (tp) the thread's
;; *(unverified: from memory, [RVPSABI] not pinned)*
(defabi lp64d :isa rv64 :ref "[RVPSABI] \"Integer Calling Convention\", \"Hardware Floating-point Calling Convention\""
  :host t
  :frame (:linkage 0 :param-save 0)
  :word-bits 64
  :sp "X2" :grows :down :align 16 :red-zone 0
  :fp "X8" :fp-optional t :link "X1"
  :args (:int ("X10" "X11" "X12" "X13" "X14" "X15" "X16" "X17")
         :float ("F10" "F11" "F12" "F13" "F14" "F15" "F16" "F17"))
  :results (:int ("X10" "X11") :float ("F10" "F11"))
  :callee-saved ("X8" "X9" "X18" "X19" "X20" "X21" "X22" "X23" "X24" "X25" "X26" "X27")
  :reserved ((:zero "X0") (:gp "X3") (:tls "X4"))
  :c-model (:char-signed nil :ldouble 16 :max-align 16))

;; constants for run-time code from a TLS's slots (DEFTLS)
(defmacro tls-slot-index (name slot)
  "the index of SLOT of TLS NAME (a constant)"
  (tls-slot-index-of name slot))

(defmacro tls-slot-offset (name slot)
  "the byte offset of SLOT of TLS NAME from its thread pointer (a constant)"
  (* (tls-fact name :slot-bytes) (tls-slot-index-of name slot)))

(defmacro tls-slot-count (name)
  "the slots of TLS NAME, index 0 to its highest (a constant)"
  (tls-slot-count-of name))

(defmacro tls-slot-bytes (name)
  "a slot's width of TLS NAME (a constant)"
  (tls-fact name :slot-bytes))
