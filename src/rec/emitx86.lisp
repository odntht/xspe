;;;; emitx86.lisp - writing a block's x86-64 or IA-32 code: the forms, trampolines, fallbacks.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The host layer of emit.lisp (its header) for the x86 family. Every byte
;;;; goes through the host's emitter (x86-emit, x86-emit-mem:
;;;; src/isa/x86/enc.lisp; i386-emit, i386-emit-mem: src/isa/i386/enc.lisp),
;;;; from the forms' encodings. The code here names x86-64's forms; on IA-32
;;;; (the register map's :host) a form of the word's width (r64, r/m64,
;;;; imm64) is its 32-bit one (REC-FORM), and the trampolines follow cdecl.
;;;;
;;;; A block is a function uint32_t block(state *cpu, uint8_t *mem):
;;;;
;;;;   exit:   add rsp, 8; pop r15 ... pop rbx; ret     <- early exits jump here
;;;;   entry:  push rbx ... push r15; sub rsp, 8        (the SysV callee-saved
;;;;           mov context, rdi; mov membase, rsi        ones it uses; rsp
;;;;                                                     16-aligned)
;;;;           mov alias, [context + gpr]  (each hot guest GPR)
;;;;           ... one guest instruction after the other ...
;;;;           mov [context + gpr], alias  (each one written)
;;;;           pc = npc = the next guest address; eax = instructions run
;;;;           add rsp, 8; pop ...; ret
;;;;
;;;; On IA-32 (cdecl: the arguments on the stack, EBX ESI EDI EBP the
;;;; callee's to keep) the same, with no membase: entry pushes the
;;;; callee-saved registers the block uses, pads the stack so that a call
;;;; with two arguments finds it 16-aligned, and loads context from its
;;;; first argument; a call into C (an interpreter step) pushes its arguments
;;;; above the padding that keeps the call 16-aligned (rec-i386-call-pad)
;;;; and pops both after.
;;;; A linked block (define-rec-guest :chain t) takes a third argument, its host
;;;; thread's chain record (hosts.lisp), and keeps it at [rsp] (sub rsp, 16 after
;;;; the alignment), passing it on in rdx to the block it goes on to. On IA-32
;;;; it stays the third argument on the stack: a link pops the frame and jumps,
;;;; so the next block finds the caller's arguments as its own (rec-chain-arg).
;;;; A block with prefix exits (block.lisp) takes as its third argument the
;;;; instructions it may run (host-code-run-upto) and keeps them at [rsp] the
;;;; same way (x86-64 only), where the test before each instruction reads them.

(in-package :rec)

;;; ---- the host's forms and emitter ------------------------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun i386-sym (name) (or (find-symbol name :isa.i386) (error "no ~A in ISA.I386" name)))

  (defun rec-word-name (name)
    "x86-64 form NAME as the host has it: on IA-32 its word-width operands
     (r64, r/m64, imm64) 32 bits"
    (if (rec-i386-p)
        (let ((s (symbol-name name)))
          (dolist (x '(("R/M64" . "R/M32") ("R64" . "R32") ("IMM64" . "IMM32")) s)
            (loop for at = (search (car x) s)
                  while at
                  do (setq s (concatenate 'string (subseq s 0 at) (cdr x) (subseq s (+ at (length (car x))))))))
          s)
        (symbol-name name))))

(defmacro rec-form (name)
  "the index of form NAME (an x86-64 form's name, quoted or not) on the host:
   on IA-32 its word-width operands 32 bits (REC-WORD-NAME)"
  (let ((n (if (and (consp name) (eq (car name) 'quote)) (second name) name)))
    (if (rec-i386-p)
        (list (i386-sym "I386-FORM-INDEX") (intern (rec-word-name n) :isa.i386))
        `(x86-form-index ,n))))

(defmacro rec-form-exact (name)
  "the index of the host's form NAME (a plan's: the host's own name)"
  (if (rec-i386-p)
      (list (i386-sym "I386-FORM-INDEX") (intern (symbol-name name) :isa.i386))
      `(x86-form-index ,name)))

;; The glue's forms: the host's form for a goal of the recompiler's glue (src/isel/glue.lisp: a state word
;; loaded or stored at a base register + d, a register copied) is the one the host's isel table covers the
;; goal with, proved equal to the goal when the build expands the emitter, not a form named here. A goal no
;; cover writes as one form over its own operands (the copy, a leaf; IA-32's [base + d], which its table
;; reaches only as an address the form's memory operand places) is the one tile whose body is the goal
;; (ISEL:PROVED-GLUE-FORM).
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *rec-glue-forms* (make-hash-table :test 'equal)
    "(goal width) -> the host's form name for it, once per build")

  (defun rec-glue-form-name (goal width)
    "the name of the host's form for glue GOAL on WIDTH-bit values (the host's word at most; nil: the word)"
    (let ((key (list goal width)))
      (or (gethash key *rec-glue-forms*)
          (setf (gethash key *rec-glue-forms*)
                (core:cached-search-eval
                 "rec-glue"
                 (list :v2 goal width (if (rec-i386-p) :i386 :x86) (core::build-features))
                 (lambda ()
                   (let* ((w (if (rec-i386-p) 32 64))
                          (host (isel::isel-host (if (rec-i386-p) :i386 :x86))))
                     (case (second (assoc goal isel:*glue-goals*))
                       ;; a jump, a call, a return, a push or a pop: the form whose effects are the goal's
                       ;; (glue.lisp, GLUE-CONTROL-FORM), from the host's description and its ABI
                       (:control (isel:glue-control-form goal host w))
                       ;; the float status word loaded or stored (glue.lisp, GLUE-STATUS-FORM)
                       (:status (isel:glue-status-form goal host w))
                       (t (let ((op (second (isel:proved-glue-form goal host w :width (if width (min width w) w)))))
                            (if (consp op) (second op) op))))))))))))

(defmacro rec-glue (goal &optional width)
  "the index of the host's form for glue GOAL (src/isel/glue.lisp) on WIDTH-bit values, the host's word at
   most (nil: the word): the form of its proved plan (REC-GLUE-FORM-NAME). Its operands are the goal's, in the
   form's own places (rec-x86, rec-x86-ctx, rec-x86-at)"
  `(rec-form-exact ,(rec-glue-form-name goal width)))

(defmacro rec-host-case (&key x86-64 i386)
  "the forms of the host's case"
  `(progn ,@(if (rec-i386-p) i386 x86-64)))

(defmacro rec-no-index ()
  "an emitter's index for none"
  (if (rec-i386-p) 8 16))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *rec-x86-feature-bits*
    '(:sse3 :pclmulqdq :ssse3 :fma :sse4-1 :sse4-2 :movbe :popcnt :aes :xsave
      :avx :f16c :rdrand :bmi1 :avx2 :bmi2
      :avx512f :avx512dq :rdseed :adx :clwb :avx512cd :sha :avx512bw :avx512vl
      :avx512vbmi :avx512vbmi2 :gfni :vaes :vpclmulqdq
      :hle :rtm :rdpid :cldemote :movdiri :serialize
      :avx-vnni :avx-ifma :avx-vnni-int8 :avx-vnni-int16
      :avx512bitalg :avx512vpopcntdq :sahf :lzcnt :prefetchw
      :avx512vnni :avx512bf16 :avx512fp16 :avx512ifma)
    "optional x86-64 CPUID feature keywords beyond baseline (:sse, :sse2), bit-indexed 0..48 for *rec-host-features*")

  (defun rec-x86-feature-bit (kw)
    "bit index in *REC-HOST-FEATURES* for x86 CPUID feature KW, nil for x86-64 baseline, 63 for unknown optional"
    (let ((k (case kw
               (:avx1 :avx)
               (:avx512 :avx512f)
               (t kw))))
      (cond ((member k '(:sse :sse2 :mmx :fxsr :cpuid)) nil)
            ((position k *rec-x86-feature-bits*))
            (t 63))))

  (defun rec-short-word-table ()
    "each x86-64 form's shorter word (src/isa/x86/shortwords.lisp, X86-SHORT-WORDS), by its index: the VEX form's
     index of an EVEX form that has one, with bit 15 where that takes no memory; every other form's own"
    (let ((tab (make-array isa.x86::+x86-forms+ :element-type '(unsigned-byte 16))))
      (dotimes (i isa.x86::+x86-forms+) (setf (aref tab i) i))
      (loop for (evex vex . operands) in (isel:x86-short-words)
            for v = (isa.x86:x86f-index (isa.x86::x86-form-named vex))
            do (unless (< v #x8000) (error "rec-short-word-table: form ~D (~A) does not fit in 15 bits" v vex))
               (setf (aref tab (isa.x86:x86f-index (isa.x86::x86-form-named evex)))
                     (if (eq operands :all) v (logior v #x8000))))
      tab)))

(defmacro define-rec-short-words ()
  "*REC-SHORT-WORDS*, on x86-64 (IA-32's forms have no EVEX word)"
  (unless (rec-i386-p)
    `(progn
       (declaim (type (simple-array (unsigned-byte 16) (,isa.x86::+x86-forms+)) *rec-short-words*))
       (defparameter *rec-short-words*
         (make-array ,isa.x86::+x86-forms+ :element-type '(unsigned-byte 16) :initial-contents ',(coerce (rec-short-word-table) 'list))
         "a form's index -> the index of the form to write where its registers are all below 16 (REC-SHORT-WORD-TABLE)"))))

(define-rec-short-words)

(defmacro rec-short-form (form mem &rest regs)
  "the form to write for FORM with the registers REGS: its shorter word where none of them needs EVEX's fifth bit
   and the CPU has the shorter words' features; MEM true for a memory operand. The length written is all that is
   ever counted: every patch and every pool fixup is placed from *REC-POS* after the form"
  (if (rec-i386-p)
      form
      (let ((f (gensym "F")) (w (gensym "W")))
        `(let* ((,f ,form) (,w (aref *rec-short-words* ,f)))
           (declare (type u32 ,f ,w))
           (if (and (/= ,w ,f) (< (logior ,@regs) 16) ,@(when mem `((< ,w #x8000)))
                    (rec-host-features-allow-p
                     ,(reduce #'logior (mapcar (lambda (k) (ash 1 (rec-x86-feature-bit k))) isel:*x86-short-word-features*))))
               (logand ,w #x7FFF)
               ,f)))))

(defmacro rec-emit-r (form reg rm vvvv imm)
  (if (rec-i386-p)
      `(progn (,(i386-sym "I386-NO-VVVV") ,form ,vvvv)
              (setq *rec-pos* (,(i386-sym "I386-EMIT") *rec-code* *rec-pos* ,form ,reg ,rm ,imm)))
      (let ((r (gensym "R")) (m (gensym "M")) (v (gensym "V")))
        `(let ((,r ,reg) (,m ,rm) (,v ,vvvv))
           (declare (type u8 ,r ,m ,v))
           (setq *rec-pos* (x86-emit *rec-code* *rec-pos* (rec-short-form ,form nil ,r ,m ,v) ,r ,m ,v ,imm))))))

(defmacro rec-emit-m (form reg base index scale disp vvvv imm)
  (if (rec-i386-p)
      `(progn (,(i386-sym "I386-NO-VVVV") ,form ,vvvv)
              (setq *rec-pos* (,(i386-sym "I386-EMIT-MEM") *rec-code* *rec-pos* ,form ,reg ,base ,index ,scale
                                                           ,disp ,imm)))
      (let* ((r (gensym "R")) (v (gensym "V"))
             (mem `(let ((,r ,reg) (,v ,vvvv))
                     (declare (type u8 ,r ,v))
                     (setq *rec-pos* (x86-emit-mem *rec-code* *rec-pos* (rec-short-form ,form t ,r ,v) ,r ,base ,index
                                                   ,scale ,disp ,v ,imm)))))
        (if (equal base '(rec-reg :membase))
            `(if (= *rec-mem-flat* 1)
                 (rec-emit-flat ,form ,reg ,index ,scale ,disp ,vvvv ,imm)
                 ,mem)
            mem))))

(defun rec-emit-flat (form reg index scale disp vvvv imm)
  "form FORM with guest memory at [INDEX * SCALE + DISP], its base 0 and so left out: a register alone is the base.
   DISP alone is an address the CPU extends by its sign: aot-win-word (tools/cbcaot/winpass.lisp) makes it of no other"
  (declare (type u32 form) (type u8 reg index scale vvvv) (type (signed-byte 64) disp) (type u64 imm)
           (ignorable form reg index scale disp vvvv imm))
  (rec-host-case
    :x86-64 ((if (and (/= index (rec-no-index)) (= scale 1))
                 (rec-emit-m form reg index (rec-no-index) 1 disp vvvv imm)
                 (rec-emit-m form reg 17 index scale disp vvvv imm)))
    :i386 (nil))
  nil)

;;; ---- bytes ------------------------------------------------------------------------------------

(defun rec-x86 (form reg rm vvvv imm)
  "form FORM with register operands"
  (declare (type u32 form) (type u8 reg rm vvvv) (type u64 imm))
  (rec-emit-r form reg rm vvvv imm)
  nil)

(defun rec-byte-other (a b c d)
  "a register with a byte form (EAX ECX EDX EBX) that is none of A B C D"
  (declare (type u8 a b c d))
  (let ((x 0))
    (declare (type u8 x))
    (loop (when (and (/= x a) (/= x b) (/= x c) (/= x d)) (return)) (setq x (+ x 1)))
    x))

(defun rec-x86-byte (form reg rm vvvv imm b8 mem addr)
  "form FORM whose operands B8 names (bit 0: REG, bit 1: RM) are 8-bit
   registers: on IA-32 a register without a byte form (ESI, EDI: their
   number as a byte operand is DH's or BH's) is copied into one of EAX ECX
   EDX EBX that no other operand names, kept on the stack around the form
   (PUSH, MOV and POP keep the flags). MEM: 0 registers (rec-x86), 1 guest
   memory at ADDR (rec-x86-mem; RM unused)"
  (declare (type u32 form) (type u8 reg rm vvvv b8 mem addr) (type u64 imm))
  (let ((xr reg) (xm rm) (sr 0) (sm 0))
    (declare (type u8 xr xm sr sm))
    (when (and (logbitp 0 b8) (not (rec-byte-reg-p reg)))
      (setq xr (rec-byte-other rm vvvv addr reg) sr 1)
      (rec-x86 (rec-glue :push) 0 xr 0 0)
      (rec-mov xr reg))
    (when (and (logbitp 1 b8) (= mem 0) (not (rec-byte-reg-p rm)))
      (setq xm (rec-byte-other xr reg vvvv rm) sm 1)
      (rec-x86 (rec-glue :push) 0 xm 0 0)
      (rec-mov xm rm))
    (if (= mem 0)
        (rec-x86 form xr xm vvvv imm)
        (rec-x86-mem form xr addr vvvv imm))
    (when (= sm 1) (rec-x86 (rec-glue :pop) 0 xm 0 0))
    (when (= sr 1) (rec-x86 (rec-glue :pop) 0 xr 0 0))
    nil))

(defun rec-x86-ctx (form reg disp)
  "form FORM with the memory operand [context + DISP]"
  (declare (type u32 form disp) (type u8 reg))
  (rec-emit-m form reg (rec-reg :context) (rec-no-index) 1 disp 0 0)
  nil)

(defun rec-x86-at (form reg base disp imm)
  "form FORM with the memory operand [BASE + DISP], BASE a host register"
  (declare (type u32 form) (type u8 reg base) (type (signed-byte 32) disp) (type u64 imm))
  (rec-emit-m form reg base (rec-no-index) 1 disp 0 imm)
  nil)

(defun rec-patch-rel32 (at)
  "the rel32 ending at AT jumps to the current position"
  (declare (type u32 at))
  (let ((d (wrap 32 (- *rec-pos* at))))
    (dotimes (k 4) (setf (aref *rec-code* (- at (- 4 k))) (ldb (byte 8 (* 8 k)) d))))
  nil)

(defun rec-x86-mem (form reg addr vvvv imm)
  "form FORM with the memory operand [membase + ADDR] (IA-32: [ADDR +
   guest memory's host address]): guest memory at the 32-bit guest address
   in register ADDR"
  (declare (type u32 form) (type u8 reg addr vvvv) (type u64 imm))
  (rec-host-case
    :x86-64 ((rec-emit-m form reg (rec-reg :membase) addr 1 0 vvvv imm))
    ;; IA-32: no membase (regmap.lisp): [ADDR + the host address of guest address 0], one
    ;; displacement (hosts.lisp, host-mem-base: a DOS window's 40000000h, 0 for DOS's regions), as the
    ;; signed value the encoder takes
    :i386 ((rec-emit-m form reg addr (rec-no-index) 1 (sext 32 (host-mem-base)) vvvv imm)))
  nil)

(defun rec-mov (dst src)
  (declare (type u8 dst src))
  (unless (= dst src)
    (rec-x86 (rec-glue :move) src dst 0 0)))

(defun rec-fp-reset-word ()
  "the host's reset FP control register value (MXCSR 1F80h on x86-64, 0 on IA-32)"
  (rec-host-case :x86-64 (#x1F80) :i386 (0)))

(defun rec-fp-status-clear (r off reset)
  "the float status word (MXCSR) with its flags cleared, before a flag tile's form (genx86.lisp's XMM-NODE):
   RESET, the status word's value with no flag (the tile's :status-reset), put through register R into the
   state's scratch word at OFF, and loaded from there (the glue's :status-load)"
  (declare (type u8 r) (type u32 off) (type u64 reset) (ignorable r off reset))
  (rec-host-case :x86-64 ((rec-mov-imm r reset)
                          (rec-x86-ctx (rec-glue :store 32) r off)
                          (rec-x86-ctx (rec-glue :status-load) 0 off)
                          (rec-fp-note-loaded (wrap 32 reset)))
                 :i386 (nil))
  nil)

(defun rec-fp-status-read (r off)
  "register R = the float status word after a flag tile's form: stored into the state's scratch word at OFF
   (the glue's :status-store) and loaded from there, zero-extended"
  (declare (type u8 r) (type u32 off) (ignorable r off))
  (rec-host-case :x86-64 ((rec-x86-ctx (rec-glue :status-store) 0 off)
                          (rec-x86-ctx (rec-glue :load 32) r off))
                 :i386 (nil))
  nil)

(defun rec-x86-ctx-imm (form disp imm)
  "form FORM with the memory operand [context + DISP] and the immediate IMM"
  (declare (type u32 form disp) (type u64 imm))
  (rec-emit-m form 0 (rec-reg :context) (rec-no-index) 1 disp 0 imm)
  nil)

;; A full-width context store preserves its source. Within one AOT block the
;; next instruction can read that source until the emitter advances again.
(declaim (type u32 *rec-store-start* *rec-store-end* *rec-store-off* *rec-store-index*)
         (type u8 *rec-store-src* *rec-store-dead*))
(define-tls *rec-store-start* *rec-store-dead* *rec-store-end*
            *rec-store-off* *rec-store-index* *rec-store-src*)
(defparameter *rec-store-start* 0)
(defparameter *rec-store-dead* 0)
(defparameter *rec-store-end* 0)
(defparameter *rec-store-off* 0)
(defparameter *rec-store-index* 0)
(defparameter *rec-store-src* 0)

(defun rec-x86-ctx-access (size load r off)
  "load (LOAD 1, zero-extended) or store SIZE bytes (1, 2, 4, 8) between register R and [context + OFF]"
  (declare (type u8 size load r) (type u32 off))
  (when (and (= *rec-aot-frame* 1) (= size 8) (= load 1)
             (/= *rec-store-end* 0) (= *rec-pos* *rec-store-end*)
             (= off *rec-store-off*) (= *rec-insn-index* (+ *rec-store-index* 1)))
    ;; Only the consumer knows whether this is the last read. No code
    ;; follows the store yet, so just move the current source line back.
    (when (= *rec-store-dead* 1)
      (setq *rec-pos* *rec-store-start* *rec-store-end* 0)
      (when (< *rec-insn-index* 64)
        (setf (aref *rec-aot-ipos* *rec-insn-index*) *rec-pos*)))
    (rec-mov r *rec-store-src*)
    (return-from rec-x86-ctx-access nil))
  (if (= load 1)
      (rec-x86-ctx (case size
                     (1 (rec-glue :load 8))
                     (2 (rec-glue :load 16))
                     (4 (rec-glue :load 32))
                     (t (rec-glue :load 64)))
                   r off)
      (case size
        (1 (rec-host-case
             :x86-64 ((rec-x86-ctx (rec-glue :store 8) r off))
             ;; IA-32: ESI, EDI and EBP have no byte form, so R goes through AL via XCHG
             :i386 ((if (rec-byte-reg-p r)
                        (rec-x86-ctx (rec-glue :store 8) r off)
                        (progn (rec-x86 (rec-form xchg.r/m64.r64) 0 r 0 0)
                               (rec-x86-ctx (rec-glue :store 8) 0 off)
                               (rec-x86 (rec-form xchg.r/m64.r64) 0 r 0 0))))))
        (2 (rec-x86-ctx (rec-glue :store 16) r off))
        (4 (rec-x86-ctx (rec-glue :store 32) r off))
        (t (when (= *rec-aot-frame* 1) (setq *rec-store-start* *rec-pos*))
           (rec-x86-ctx (rec-glue :store 64) r off))))
  (when (and (= *rec-aot-frame* 1) (= size 8) (= load 0))
    (setq *rec-store-end* *rec-pos* *rec-store-off* off
          *rec-store-src* r *rec-store-index* *rec-insn-index*))
  nil)

(defmacro x86-narrow-mem (store off mask)
  `(rec-x86-ctx-imm (cond ((= ,store 4) (rec-form and.r/m32.imm32))
                          ((= ,store 2) (rec-form and.r/m16.imm16))
                          (t (rec-form and.r/m8.imm8)))
                    ,off ,mask))

;; a guest register wider than the host's held as 32-bit words (the SPU on
;; IA-32: src/isel/spui386.lisp): word W is at byte 4W of the GPR file, on
;; a little-endian host. No alias holds one
(defun rec-word-in (w)
  "a temporary loaded with word W of the translated guest's GPR file"
  (declare (type u32 w))
  (let ((r (rec-temp)))
    (rec-x86-ctx (rec-glue :load 32) r (+ *rec-gpr-base* (* 4 w)))
    r))

(defun rec-word-out (w r)
  "word W of the translated guest's GPR file = register R"
  (declare (type u32 w) (type u8 r))
  (rec-x86-ctx (rec-glue :store 32) r (+ *rec-gpr-base* (* 4 w)))
  nil)

(defun rec-store-state-imm (off width imm)
  (declare (type u32 off imm) (type u8 width))
  (rec-x86-ctx-imm (case width
                     (8 (rec-form mov.r/m8.imm8))
                     (16 (rec-form mov.r/m16.imm16))
                     (t (rec-form mov.r/m32.imm32)))
                   off imm))

(defun rec-store-u64 (off v)
  "[context + OFF] = V, through rax; ahead of time one MOV of a sign-extended 32-bit immediate where V is one"
  (declare (type u32 off) (type u64 v))
  (if (and (= *rec-aot* 1) (or (< v #x80000000) (>= v #xFFFFFFFF80000000)))
      (rec-x86-ctx-imm (rec-form mov.r/m64.imm32) off v)
      (progn (rec-x86 (rec-form mov.r64.imm64) 0 0 0 v)
             (rec-x86-ctx (rec-glue :store 64) 0 off))))

(define-rec-state rec-x86-ctx-access nil nil 0 0
  :narrow-mem x86-narrow-mem :custom-field t :custom-imm t :custom-u64 t)

(defun rec-emit-branch-select (r off target past indirect)
  "load an indirect target or select TARGET for a taken branch and PAST otherwise"
  (declare (type u8 r indirect) (type u32 off target past))
  (rec-x86-ctx (rec-form mov.r32.r/m32) r off)
  (when (= indirect 0)
    (rec-x86 (rec-form neg.r/m32) 0 r 0 0)
    (rec-x86 (rec-form and.r/m32.imm32) 0 r 0 (wrap 32 (- target past)))
    (rec-x86 (rec-form add.r/m32.imm32) 0 r 0 past))
  nil)

(defun rec-emit-branch-taken (r off indirect)
  (declare (type u8 r indirect) (type u32 off))
  (if (= indirect 1) (rec-x86 (rec-form mov.r32.imm32) 0 r 0 1)
      (rec-x86-ctx (rec-form mov.r32.r/m32) r off)))

(defun rec-emit-end-pc-step (r bytes mask)
  "advance the address in R by BYTES, wrapping at MASK (zero for a full word)"
  (declare (type u8 r bytes) (type u32 mask))
  (rec-x86 (rec-form add.r/m32.imm8) 0 r 0 bytes)
  (unless (= mask 0) (rec-x86 (rec-form and.r/m32.imm32) 0 r 0 mask))
  nil)

(defun rec-emit-stack-init (h base sp mask)
  (declare (type u8 h base) (type u16 sp) (type u32 mask))
  (rec-load-gpr 0 sp)
  (rec-x86 (rec-form and.r/m32.imm32) 0 0 0 mask)
  (rec-emit-m (rec-form lea.r64.m) h base 0 1 0 0 0))

(defun rec-emit-stack-add (h off)
  (declare (type u8 h) (type u32 off))
  (rec-x86 (rec-form add.r/m64.imm32) 0 h 0 off))

(defun rec-emit-stack-access (h load width r off)
  (declare (type u8 h load width r) (type (signed-byte 32) off))
  (rec-x86-at (if (= load 1)
                  (case width (8 (rec-form movzx.r32.r/m8)) (16 (rec-form movzx.r32.r/m16)) (t (rec-form mov.r32.r/m32)))
                  (case width (8 (rec-form mov.r/m8.r8)) (16 (rec-form mov.r/m16.r16)) (t (rec-form mov.r/m32.r32))))
              r h off 0))

(defun rec-mov-u32 (dst src)
  "32-bit zero-extending register move DST = (u32)SRC"
  (declare (type u8 dst src))
  (rec-x86 (rec-form mov.r32.r/m32) dst src 0 0))

(defun rec-emit-mask-u32 (dst src mask)
  "DST = (u32)SRC & MASK"
  (declare (type u8 dst src) (type u32 mask))
  (rec-x86 (rec-form mov.r32.r/m32) dst src 0 0)
  (rec-x86 (rec-form and.r/m32.imm32) 0 dst 0 mask)
  nil)

(defun rec-emit-sext32-guard (k0 k1)
  "branch out unless K0 holds a sign-extended 32-bit value (IA-32: unless guard in K1 is nonzero)"
  (declare (type u8 k0 k1) (ignorable k0))
  (rec-host-case
    :x86-64 ((rec-x86 (rec-form movsxd.r64.r/m32) k1 k0 0 0)
             (rec-x86 (rec-form cmp.r/m64.r64) k0 k1 0 0)
             (rec-x86 (rec-form jne.rel32) 0 0 0 0))
    :i386 ((rec-x86 (rec-form test.r/m32.r32) k1 k1 0 0)
           (rec-x86 (rec-form je.rel32) 0 0 0 0)))
  *rec-pos*)

(defun rec-emit-range-guard (dst src mask base limit inclusive)
  "DST = ((SRC & MASK) - BASE) mod 2^32; branch out unless DST < LIMIT (INCLUSIVE 1: <= LIMIT)"
  (declare (type u8 dst src inclusive) (type u32 mask base limit))
  (rec-mov dst src)
  (rec-x86 (rec-form and.r/m32.imm32) 0 dst 0 mask)
  (rec-x86 (rec-form sub.r/m32.imm32) 0 dst 0 base)
  (rec-emit-cmp-u32-branch dst limit (if (= inclusive 1) 2 1)))

(defun rec-emit-window-guard (dst src base size)
  "DST = (u32)(SRC - BASE); branch to window when DST < SIZE (unsigned)"
  (declare (type u8 dst src) (type u32 base size))
  (rec-mov-u32 dst src)
  (rec-x86 (rec-form sub.r/m32.imm32) 0 dst 0 base)
  (rec-emit-cmp-u32-branch dst size 0))

(defun rec-emit-cmp-u32-branch (r imm cond)
  "compare 32-bit unsigned R against IMM and branch when COND holds (0: <, 1: >=, 2: >)"
  (declare (type u8 r cond) (type u32 imm))
  (rec-x86 (rec-form cmp.r/m32.imm32) 0 r 0 imm)
  (rec-x86 (case cond (0 (rec-form jb.rel32)) (1 (rec-form jae.rel32)) (t (rec-form ja.rel32))) 0 0 0 0)
  *rec-pos*)

(defun rec-emit-test-u32-nz (r mask)
  "branch out when (R & MASK) != 0 (32-bit)"
  (declare (type u8 r) (type u32 mask))
  (rec-x86 (rec-form test.r/m32.imm32) 0 r 0 mask)
  (rec-x86 (rec-form jne.rel32) 0 0 0 0)
  *rec-pos*)

(defun rec-emit-code-line-check (addr base shift lines-addr k l)
  "branch out when code-watch byte at LINES-ADDR[((ADDR - BASE) >> SHIFT)] is nonzero"
  (declare (type u8 addr shift k l) (type u32 base) (type u64 lines-addr))
  (rec-x86 (rec-form mov.r32.r/m32) k addr 0 0)
  (unless (= base 0) (rec-x86 (rec-form sub.r/m32.imm32) 0 k 0 base))
  (rec-x86 (rec-form shr.r/m32.imm8) 0 k 0 shift)
  (rec-host-case
    :x86-64 ((rec-x86 (rec-form mov.r64.imm64) 0 l 0 lines-addr)
             (rec-bytes-address 8))
    :i386 ((rec-x86 (rec-form mov.r32.imm32) 0 l 0 (wrap 32 lines-addr))
           (rec-bytes-address 4)))
  (rec-emit-m (rec-form cmp.r/m8.imm8) 0 l k 1 0 0 0)
  (rec-x86 (rec-form jne.rel32) 0 0 0 0)
  *rec-pos*)

(defun rec-emit-stack-code-line-check (h membase off shift lines-addr k l)
  "branch out when code-watch byte for direct-stack store at H + OFF is nonzero"
  (declare (type u8 h membase shift k l) (type (signed-byte 32) off) (type u64 lines-addr))
  (rec-host-case
    :x86-64 ((rec-emit-m (rec-form lea.r64.m) k h (rec-no-index) 1 off 0 0)
             (rec-x86 (rec-form sub.r64.r/m64) k membase 0 0)
             (rec-x86 (rec-form shr.r/m64.imm8) 0 k 0 shift)
             (rec-x86 (rec-form mov.r64.imm64) 0 l 0 lines-addr)
             (rec-bytes-address 8))
    :i386 ((rec-emit-m (rec-form lea.r32.m) k h (rec-no-index) 1 off 0 0)
           (rec-x86 (rec-form sub.r32.r/m32) k membase 0 0)
           (rec-x86 (rec-form shr.r/m32.imm8) 0 k 0 shift)
           (rec-x86 (rec-form mov.r32.imm32) 0 l 0 (wrap 32 lines-addr))
           (rec-bytes-address 4)))
  (rec-emit-m (rec-form cmp.r/m8.imm8) 0 l k 1 0 0 0)
  (rec-x86 (rec-form jne.rel32) 0 0 0 0)
  *rec-pos*)

(defun rec-emit-ram-read (width k0 k1 high bswap)
  "read WIDTH bits from guest RAM offset K1 into K0 (and HIGH/K1 for 128-bit or IA-32 64-bit), optional BSWAP"
  (declare (type u32 width high) (type u8 k0 k1 bswap) (ignorable high))
  (case width
    (8 (rec-x86-mem (rec-form movzx.r32.r/m8) k0 k1 0 0))
    (16 (rec-x86-mem (rec-form movzx.r32.r/m16) k0 k1 0 0)
        (when (= bswap 1)
          (rec-x86 (rec-form bswap.r32) 0 k0 0 0)
          (rec-x86 (rec-form shr.r/m32.imm8) 0 k0 0 16)))
    (32 (rec-x86-mem (rec-form mov.r32.r/m32) k0 k1 0 0)
        (when (= bswap 1) (rec-x86 (rec-form bswap.r32) 0 k0 0 0)))
    (64 (if (= bswap 1)
            (rec-host-case
              :x86-64 ((rec-x86-mem (rec-form mov.r64.r/m64) k0 k1 0 0)
                       (rec-x86 (rec-form bswap.r64) 0 k0 0 0))
              :i386 ((rec-emit-m (rec-form mov.r32.r/m32) k0 k1 (rec-no-index) 1
                                 (sext 32 (wrap 32 (+ (sext 32 (host-mem-base)) 4))) 0 0)
                     (rec-x86 (rec-form bswap.r32) 0 k0 0 0)
                     (rec-x86-mem (rec-form mov.r32.r/m32) k1 k1 0 0)
                     (rec-x86 (rec-form bswap.r32) 0 k1 0 0)))
            (rec-host-case
              :x86-64 ((rec-x86-mem (rec-form mov.r64.r/m64) k0 k1 0 0))
              :i386 (nil))))
    (t (rec-host-case
         :x86-64 ((rec-x86-mem (rec-form mov.r64.r/m64) k0 k1 0 0)
                  (rec-x86 (rec-form add.r/m32.imm32) 0 k1 0 8)
                  (rec-x86-mem (rec-form mov.r64.r/m64) k1 k1 0 0)
                  (rec-state-out high 64 k1))
         :i386 (nil))))
  nil)

(defun rec-emit-ram-write (width v k1 high bswap)
  "write WIDTH bits of V (and HIGH state slot for 128-bit) to guest RAM offset K1, optional BSWAP"
  (declare (type u32 width high) (type u8 v k1 bswap) (ignorable high bswap))
  (case width
    (8 (rec-x86-mem (rec-form mov.r/m8.r8) v k1 0 0))
    (16 (when (= bswap 1) (rec-x86 (rec-form rol.r/m16.imm8) 0 v 0 8))
        (rec-x86-mem (rec-form mov.r/m16.r16) v k1 0 0))
    (32 (when (= bswap 1) (rec-x86 (rec-form bswap.r32) 0 v 0 0))
        (rec-x86-mem (rec-form mov.r/m32.r32) v k1 0 0))
    (64 (rec-host-case
          :x86-64 ((when (= bswap 1) (rec-x86 (rec-form bswap.r64) 0 v 0 0))
                   (rec-x86-mem (rec-form mov.r/m64.r64) v k1 0 0))
          :i386 (nil)))
    (t (rec-host-case
         :x86-64 ((rec-x86-mem (rec-form mov.r/m64.r64) v k1 0 0)
                  (rec-x86-ctx (rec-form mov.r64.r/m64) v high)
                  (rec-x86 (rec-form add.r/m32.imm32) 0 k1 0 8)
                  (rec-x86-mem (rec-form mov.r/m64.r64) v k1 0 0))
         :i386 (nil))))
  nil)

;; x86 lets a store pass a later load and keeps every other pair ([SDM] volume 3, 9.2.2). No access passes a locked
;; instruction: here an OR of 0 on the stack's top, 8 cycles where MFENCE takes 65 (Zen 4), and an IA-32 host without SSE2
;; has it. It writes EFLAGS, which hold nothing between two guest instructions
(define-rec-order :keeps (:ll :ls :ss)
  :barriers (((:ll :ls :ss :sl) 1
              (rec-x86 (rec-form lock) 0 0 0 0)
              (rec-x86-at (rec-form or.r/m32.imm8) 0 4 0 0))))

(defun rec-emit-tlb-mem-p ()
  (rec-host-case :x86-64 (t) :i386 (nil)))

(defun rec-emit-tlb-ea (ea k ra-zero ra rb has-rb disp)
  "EA the 64-bit sum of RA (0 for r0 with RA-ZERO) and RB or DISP, K a scratch register"
  (declare (type u8 ea k ra-zero ra rb has-rb) (type u32 disp) (ignorable ea k ra-zero ra rb has-rb disp))
  (rec-host-case
    :i386 (nil)
    :x86-64 (
      (if (and (= ra-zero 1) (= ra 0))
          (if (= has-rb 1)
              (let ((arb (aref *rec-alias* rb)))
                (declare (type u8 arb))
                (if (/= arb +no-reg+) (rec-mov ea arb) (rec-load-gpr ea rb)))
              (rec-mov-imm ea (wrap 64 (sext 32 disp))))
          (progn
            (let ((ara (aref *rec-alias* ra)))
              (declare (type u8 ara))
              (if (/= ara +no-reg+) (rec-mov ea ara) (rec-load-gpr ea ra)))
            (if (= has-rb 1)
                (let ((arb (aref *rec-alias* rb)))
                  (declare (type u8 arb))
                  (if (/= arb +no-reg+)
                      (rec-x86 (rec-form add.r64.r/m64) ea arb 0 0)
                      (progn (rec-load-gpr k rb)
                             (rec-x86 (rec-form add.r64.r/m64) ea k 0 0))))
                (unless (= disp 0)
                  (rec-x86 (rec-form add.r/m64.imm32) 0 ea 0 (wrap 32 disp))))))
      nil)))

(defun rec-emit-tlb-mem (at i insn step-addr is-store width sign swap upd ra-zero ra rb has-rb disp rt
                         msr-off tlb-ea-off tlb-pa-off ram-lim lines-addr)
  "inline x86-64 TLB-checked wide-RAM load/store for 64-bit PowerPC OEA (cellhv); falls back to STEP-ADDR on
   real mode, page/code-line crossing, TLB miss, PA >= RAM-LIM, or marked code-line store"
  (declare (type u64 at step-addr lines-addr) (type u32 i insn width disp msr-off tlb-ea-off tlb-pa-off ram-lim)
           (type u8 is-store sign swap upd ra-zero ra rb has-rb rt)
           (ignorable at i insn step-addr is-store width sign swap upd ra-zero ra rb has-rb disp rt
                      msr-off tlb-ea-off tlb-pa-off ram-lim lines-addr))
  (rec-host-case
    :i386 (nil)
    :x86-64 (
      (let* ((dirty0 *rec-dirty*)
             (ea (rec-temp)) (t1 (rec-temp)) (t2 (rec-temp)) (t3 (rec-temp)) (pa (rec-temp))
             (o-dr 0) (o-cross 0) (o-tlb 0) (o-lim 0) (o-code 0))
        (declare (type u64 dirty0) (type u8 ea t1 t2 t3 pa)
                 (type u32 o-dr o-cross o-tlb o-lim o-code))
        ;; 1. Compute EA in ea
        (rec-emit-tlb-ea ea t1 ra-zero ra rb has-rb disp)
        ;; 2. Load MSR into t2; mask EA to 32 bits when MSR[SF] = 0 (bit 63)
        (rec-mov-u32 t1 ea)
        (rec-x86-ctx (rec-glue :load 64) t2 msr-off)
        (rec-x86 (rec-form bt.r/m64.imm8) 0 t2 0 63)
        (rec-x86 (rec-form cmovae.r64.r/m64) ea t1 0 0)
        ;; 3. Require MSR[DR] = 1 (bit 4 = #x10); real mode falls back
        (rec-x86 (rec-form test.r/m32.imm32) 0 t2 0 #x10)
        (rec-x86 (rec-form je.rel32) 0 0 0 0)
        (setq o-dr *rec-pos*)
        ;; 4. Page-crossing check (stores > 8 bits check 256-byte code-line crossing, which implies no 4 KiB cross)
        (when (> width 8)
          (if (= is-store 1)
              (progn
                (rec-emit-mask-u32 t1 ea #xFF)
                (setq o-cross (rec-emit-cmp-u32-branch t1 (- #x100 (ash width -3)) 2)))
              (progn
                (rec-emit-mask-u32 t1 ea #xFFF)
                (setq o-cross (rec-emit-cmp-u32-branch t1 (- #x1000 (ash width -3)) 2)))))
        ;; 5. 256-entry software TLB lookup: want = (ea & ~#xFFF) | (PR << 1) | (store ? 5 : 1)
        (rec-x86 (rec-form shr.r/m32.imm8) 0 t2 0 13)
        (rec-x86 (rec-form and.r/m32.imm32) 0 t2 0 2)
        (rec-mov t3 ea)
        (rec-x86 (rec-form and.r/m64.imm32) 0 t3 0 #xFFFFF000)
        (rec-x86 (rec-form or.r64.r/m64) t3 t2 0 0)
        (rec-x86 (rec-form or.r/m64.imm8) 0 t3 0 (if (= is-store 1) 5 1))
        (rec-mov t1 ea)
        (rec-x86 (rec-form shr.r/m64.imm8) 0 t1 0 12)
        (rec-x86 (rec-form and.r/m32.imm32) 0 t1 0 255)
        (rec-emit-m (rec-glue :load 64) t2 (rec-reg :context) t1 8 tlb-ea-off 0 0)
        (rec-x86 (rec-form and.r/m64.imm32) 0 t2 0 (if (= is-store 1) #xFFFFF007 #xFFFFF003))
        (rec-x86 (rec-form cmp.r/m64.r64) t2 t3 0 0)
        (rec-x86 (rec-form jne.rel32) 0 0 0 0)
        (setq o-tlb *rec-pos*)
        ;; 6. Physical address pa = tlb-pa[idx] | (ea & #xFFF), check pa < ram-lim
        (rec-emit-m (rec-glue :load 64) pa (rec-reg :context) t1 8 tlb-pa-off 0 0)
        (rec-emit-mask-u32 t1 ea #xFFF)
        (rec-x86 (rec-form or.r64.r/m64) pa t1 0 0)
        (rec-x86 (rec-form cmp.r/m64.imm32) 0 pa 0 ram-lim)
        (rec-x86 (rec-form jae.rel32) 0 0 0 0)
        (setq o-lim *rec-pos*)
        ;; 7. Stores: check 256-byte code-line watch table
        (when (= is-store 1)
          (setq o-code (rec-emit-code-line-check pa 0 8 lines-addr t1 t2)))
        ;; 8. Execute fast RAM access via [membase + pa] and writeback GPR(s)
        (if (= is-store 0)
            (progn
              (rec-emit-ram-read width t3 pa 0 swap)
              (when (= sign 1)
                (case width
                  (16 (rec-x86 (rec-form movsx.r64.r/m16) t3 t3 0 0))
                  (32 (rec-x86 (rec-form movsxd.r64.r/m32) t3 t3 0 0))))
              ;; RA takes the whole sum, as the interpreter's: in 32-bit mode EA has lost its high half
              (when (= upd 1) (rec-emit-tlb-ea ea t1 ra-zero ra rb has-rb disp))
              (rec-gpr-out rt t3)
              (when (= upd 1) (rec-gpr-out ra ea)))
            (progn
              (let ((ars (aref *rec-alias* rt)))
                (declare (type u8 ars))
                (if (/= ars +no-reg+) (rec-mov t3 ars) (rec-load-gpr t3 rt)))
              (rec-emit-ram-write width t3 pa 0 swap)
              (when (= upd 1)
                (rec-emit-tlb-ea ea t1 ra-zero ra rb has-rb disp)
                (rec-gpr-out ra ea))))
        ;; 9. Skip slow path, then emit fallback for any guard miss
        (let ((dirty-fast *rec-dirty*)
              (done (rec-emit-skip)))
          (declare (type u64 dirty-fast) (type u32 done))
          (rec-patch-rel32 o-dr)
          (unless (= o-cross 0) (rec-patch-rel32 o-cross))
          (rec-patch-rel32 o-tlb)
          (rec-patch-rel32 o-lim)
          (unless (= o-code 0) (rec-patch-rel32 o-code))
          (rec-begin-insn)
          (setq *rec-dirty* dirty0)
          (rec-emit-fallback at i insn step-addr)
          (setq *rec-dirty* dirty-fast)
          (rec-patch-rel32 done))
        t))))

(defun rec-emit-window-access (store width r idx base bswap)
  "read (STORE 0) or write (STORE 1) WIDTH bits of R at [membase + IDX + BASE], optional BSWAP"
  (declare (type u8 store r idx bswap) (type u32 width) (type (signed-byte 32) base))
  (if (= store 1)
      (case width
        (8 (rec-emit-m (rec-form mov.r/m8.r8) r (rec-reg :membase) idx 1 base 0 0))
        (16 (when (= bswap 1) (rec-x86 (rec-form rol.r/m16.imm8) 0 r 0 8))
            (rec-emit-m (rec-form mov.r/m16.r16) r (rec-reg :membase) idx 1 base 0 0))
        (t (when (= bswap 1) (rec-x86 (rec-form bswap.r32) 0 r 0 0))
           (rec-emit-m (rec-form mov.r/m32.r32) r (rec-reg :membase) idx 1 base 0 0)))
      (case width
        (8 (rec-emit-m (rec-form movzx.r32.r/m8) r (rec-reg :membase) idx 1 base 0 0))
        (16 (rec-emit-m (rec-form movzx.r32.r/m16) r (rec-reg :membase) idx 1 base 0 0)
            (when (= bswap 1)
              (rec-x86 (rec-form bswap.r32) 0 r 0 0)
              (rec-x86 (rec-form shr.r/m32.imm8) 0 r 0 16)))
        (t (rec-emit-m (rec-form mov.r32.r/m32) r (rec-reg :membase) idx 1 base 0 0)
           (when (= bswap 1) (rec-x86 (rec-form bswap.r32) 0 r 0 0)))))
  nil)

(defmacro x86-skip () '(rec-x86 (rec-glue :jump) 0 0 0 0))
(defmacro x86-ret-u32 (n) `(rec-x86 (rec-form mov.r32.imm32) 0 0 0 ,n))

(defun rec-emit-state-branch-zero (off width nz)
  "branch on a zero state slot (NZ 1: nonzero), returning the patch position"
  (declare (type u32 off) (type u8 width nz))
  (rec-x86-ctx-imm (case width
                     (8 (rec-form cmp.r/m8.imm8))
                     (16 (rec-form cmp.r/m16.imm8))
                     (t (rec-form cmp.r/m32.imm8)))
                   off 0)
  (rec-x86 (if (= nz 1) (rec-form jne.rel32) (rec-form je.rel32)) 0 0 0 0)
  *rec-pos*)

(defun rec-state-field-out (off pos width r bit)
  "the WIDTH-bit field at POS of the 32-bit state slot at OFF = register R
   (BIT 1: R holds 0 or 1 already, a SETcc's); the other bits kept. R is a
   plan's result: a temporary is shifted in place; an alias, or a pinned
   temporary (a repeated subplan another commit reads again: MOVS's N and C
   with a rotated immediate are both its bit 31), is copied first, into the
   one temporary a field's commit is counted (gen.lisp), freed after. A
   field of the slot a guest's glue follows that a later instruction of the
   block writes before anything reads it (*REC-DEAD-FIELDS*) is left out"
  (declare (type u32 off) (type u8 pos width r bit))
  (let ((v r) (copy 0) (mask (wrap 32 (ash (- (ash 1 width) 1) pos))))
    (declare (type u8 v copy) (type u64 mask))
    (if (rec-field-dead-p off (wrap 32 mask))
        (setq *rec-field-dead* (+ *rec-field-dead* 1))
        (progn
          (when (= off *rec-track-off*) (setq *rec-field-commits* (+ *rec-field-commits* 1)))
          (unless (and (rec-temp-p r) (not (rec-pinned-p r)))
            (setq v (rec-temp) copy 1)
            (rec-mov v r))
          (when (and (= bit 0) (< width 32))
            (rec-x86 (rec-form and.r/m32.imm32) 0 v 0 (- (ash 1 width) 1)))
          (when (> pos 0) (rec-x86 (rec-form shl.r/m32.imm8) 0 v 0 pos))
          (rec-x86-ctx-imm (rec-form and.r/m32.imm32) off (wrap 32 (lognot mask)))
          (rec-x86-ctx (rec-form or.r/m32.r32) v off)
          (when (= copy 1) (rec-temp-free v 255))))
    nil))

(defun rec-save-reg (r)
  "host register R kept on the stack (PUSH, which keeps the flags), till REC-RESTORE-REG"
  (declare (type u8 r))
  (rec-x86 (rec-glue :push) 0 r 0 0))

(defun rec-restore-reg (r)
  "host register R as REC-SAVE-REG kept it (POP, which keeps the flags)"
  (declare (type u8 r))
  (rec-x86 (rec-glue :pop) 0 r 0 0))

(defun rec-dest-avoiding (want rwin o1 o2 o3 mask)
  "REC-DEST for a form with fixed registers (MASK's bits, gen.lisp's GEN-STEPS): the register its
   result is in, WANT, else RWIN (its tied input: copied in first), else a new temporary, none of them
   one of MASK's registers, nor, but for RWIN itself, one of the other inputs O1 O2 O3 the form reads
   after the copy"
  (declare (type u8 want rwin o1 o2 o3) (type u32 mask))
  (let ((r (cond ((and (/= want +no-reg+) (not (and (< want 32) (logbitp want mask)))
                       (or (= rwin +no-reg+) (= rwin want) (and (/= o1 want) (/= o2 want) (/= o3 want))))
                  want)
                 ((and (/= rwin +no-reg+) (rec-temp-p rwin) (not (rec-pinned-p rwin)) (not (logbitp rwin mask))
                       (/= rwin o1) (/= rwin o2) (/= rwin o3))
                  rwin)
                 (t (rec-temp-avoiding-mask mask)))))
    (declare (type u8 r))
    (when (/= rwin +no-reg+) (rec-mov r rwin))
    r))

(defun rec-save-if (x written a b c d)
  "fixed register X of the next form, which writes it (WRITTEN 1): kept around the form (REC-SAVE-REG,
   then REC-RESTORE-IF) when the instruction holds a value there that outlives it, not one of the form's
   operands A B C D (an unpinned temporary, free after the form) -> 1 when it saved X"
  (declare (type u8 x written a b c d))
  (if (and (= written 1) (rec-taken-p x)
           (not (and (or (= x a) (= x b) (= x c) (= x d)) (not (rec-pinned-p x)))))
      (progn (rec-save-reg x) 1)
      0))

(defun rec-restore-if (x saved)
  "fixed register X as it was before the form REC-SAVE-IF kept it around (SAVED 1)"
  (declare (type u8 x saved))
  (when (= saved 1) (rec-restore-reg x))
  nil)

(defun rec-copy-avoiding (v clobber mask)
  "operand register V of a form, read after a fixed register is written (CLOBBER's bits: a register
   placed or set up before it) -> V, or when V is one of those a new temporary holding it, none of
   MASK's"
  (declare (type u8 v) (type u32 clobber mask))
  (if (and (< v 32) (logbitp v clobber))
      (let ((d (rec-temp-avoiding-mask mask)))
        (declare (type u8 d))
        (rec-mov d v)
        d)
      v))

(defun rec-place-swap (x a e)
  "fixed register X = A, for a form whose result is the same with A and its operand E traded (MUL's RAX
   and r/m) -> the register the form names as its operand: A when E is X already (no move), else E"
  (declare (type u8 x a e))
  (if (and (= e x) (/= a x))
      a
      (progn (rec-mov x a) e)))

(defun rec-mov-imm (r v)
  "host register R = V: ahead of time the shortest move that gives it (5 bytes for one of 32 bits, which the
   move zero-extends; 7 for a sign-extended one) instead of the 10 of MOVABS; the flags kept, as by MOVABS. The
   JIT's code keeps MOVABS, which its blocks' tests read"
  (declare (type u8 r) (type u64 v))
  (cond ((and (= *rec-aot* 1) (< v #x100000000)) (rec-x86 (rec-form mov.r32.imm32) 0 r 0 v))
        ((and (= *rec-aot* 1) (>= v #xFFFFFFFF80000000)) (rec-x86 (rec-form mov.r/m64.imm32) 0 r 0 v))
        (t (rec-x86 (rec-form mov.r64.imm64) 0 r 0 v)))
  nil)

(defun rec-cc-dest (want a b)
  "the register an 8-bit result (SETcc's, then MOVZX) is written to after the form that set its flags
   read A and B (gen.lisp, GEN-STEPS): WANT, else A or B when it is a temporary that no later form
   reads again (rec-pin), else a new temporary; of those, on IA-32, one of EAX ECX EDX EBX (a byte
   form) first"
  (declare (type u8 want a b))
  (let ((w (and (/= want +no-reg+) (/= want a) (/= want b)))
        (ta (and (rec-temp-p a) (not (rec-pinned-p a))))
        (tb (and (/= b +no-reg+) (rec-temp-p b) (not (rec-pinned-p b)))))
    ;; one with a byte form first (GEN-STEPS takes another through EAX); never a new
    ;; temporary when one of these may be had (gen.lisp's plan-temps counts none)
    (cond ((and w (rec-byte-reg-p want)) want)
          ((and ta (rec-byte-reg-p a)) a)
          ((and tb (rec-byte-reg-p b)) b)
          (w want)
          (ta a)
          (tb b)
          (t (rec-temp-byte)))))

(defun rec-byte-reg-p (r)
  "has host register R a byte form? (IA-32: EAX ECX EDX EBX only)"
  (declare (type u8 r))
  (rec-host-case :x86-64 (t) :i386 ((< r 4))))

(defun rec-temp-byte ()
  "a temporary for SETcc's result: on IA-32 one of EAX ECX EDX EBX, the
   free one first in *rec-scratch* among those (ESI and EDI, which a map
   may make temporaries, have none: ppci386m.lisp), else any (GEN-STEPS
   goes through EAX)"
  (rec-host-case
    :x86-64 ((rec-temp))
    :i386 ((let ((i 0))
             (declare (type u8 i))
             (loop (when (or (>= i +rec-nscratch+)
                             (and (logbitp i *rec-tfree*) (< (aref *rec-scratch* i) 4)))
                     (return))
                   (setq i (+ i 1)))
             (if (>= i +rec-nscratch+)
                 (rec-temp)
                 (progn
                   (setq *rec-tfree* (logand *rec-tfree* (lognot (ash 1 i))))
                   (when (>= i *rec-ntemp*) (setq *rec-ntemp* (+ i 1)))
                   (aref *rec-scratch* i)))))))

(defun rec-guard-scratch-mask ()
  "the host registers (a bit each) written by the link-guard primitives besides the primary accumulator:
   R8 on x86-64 (caller-saved), EBX on IA-32 (callee-saved, saved by rec-choose-saved)"
  (rec-host-case :x86-64 ((ash 1 8)) :i386 ((ash 1 3))))

(defun rec-guard-begin-diff64 (off-a off-b)
  "start a link guard with the accumulator nonzero unless the 64-bit state slots at OFF-A and OFF-B are equal"
  (declare (type u32 off-a off-b))
  (rec-host-case
    :x86-64 ((rec-x86-ctx (rec-form mov.r64.r/m64) 0 off-a)
             (rec-x86-ctx (rec-form xor.r64.r/m64) 0 off-b))
    :i386 ((rec-x86-ctx (rec-form mov.r32.r/m32) 0 off-a)
           (rec-x86-ctx (rec-form xor.r32.r/m32) 0 off-b)
           (rec-x86-ctx (rec-form mov.r32.r/m32) 3 (+ off-a 4))
           (rec-x86-ctx (rec-form xor.r32.r/m32) 3 (+ off-b 4))
           (rec-x86 (rec-form or.r32.r/m32) 0 3 0 0)))
  nil)

(defmacro x86-guard-tmp () (if (rec-i386-p) 3 8))

(defun rec-guard-or-slot8 (off)
  "OR the zero-extended 8-bit state slot at OFF into the link-guard accumulator"
  (declare (type u32 off))
  (rec-x86-ctx (rec-form movzx.r32.r/m8) (x86-guard-tmp) off)
  (rec-x86 (rec-form or.r64.r/m64) 0 (x86-guard-tmp) 0 0)
  nil)

(defun rec-guard-or-slot32-mask (off mask)
  "OR (slot32[OFF] & MASK) into the link-guard accumulator"
  (declare (type u32 off mask))
  (rec-x86-ctx (rec-form mov.r32.r/m32) (x86-guard-tmp) off)
  (rec-x86 (rec-form and.r/m32.imm32) 0 (x86-guard-tmp) 0 mask)
  (rec-x86 (rec-form or.r64.r/m64) 0 (x86-guard-tmp) 0 0)
  nil)

(defun rec-guard-or-gpr-sub-mask (gpr base mask)
  "OR (((u32)GPR - BASE) & MASK) into the link-guard accumulator"
  (declare (type u16 gpr) (type u32 base mask))
  (rec-load-gpr (x86-guard-tmp) gpr)
  (rec-x86 (rec-form sub.r/m32.imm32) 0 (x86-guard-tmp) 0 base)
  (rec-x86 (rec-form and.r/m32.imm32) 0 (x86-guard-tmp) 0 mask)
  (rec-x86 (rec-form or.r64.r/m64) 0 (x86-guard-tmp) 0 0)
  nil)

(defun rec-guard-finish ()
  "finish a link guard: branch out when the accumulator is nonzero -> where that branch ends"
  (rec-x86 (rec-form jne.rel32) 0 0 0 0)
  *rec-pos*)

(defun rec-guard-slot8 (off)
  "link guard that branches out when the 8-bit slot at OFF is nonzero -> where that branch ends
   (preserves all GPRs)"
  (declare (type u32 off) (ignorable off))
  (rec-host-case
    :x86-64 ((rec-x86-ctx-imm (rec-form cmp.r/m8.imm8) off 0)
             (rec-x86 (rec-form jne.rel32) 0 0 0 0)
             *rec-pos*)
    :i386 (0)))

(defun rec-guard-slot8-mask-or-imm (off8 off-mask off-stat imm)
  "link guard that branches out when the boolean (0/1) 8-bit slot at OFF8 is nonzero AND
   (slot32[OFF-MASK] & (slot32[OFF-STAT] | IMM)) != 0 -> where that branch ends
   (uses RAX and R8; preserves RCX and RDX)"
  (declare (type u32 off8 off-mask off-stat imm) (ignorable off8 off-mask off-stat imm))
  (rec-host-case
    :x86-64 ((rec-x86-ctx (rec-form movzx.r32.r/m8) 0 off8)
             (rec-x86 (rec-form neg.r/m32) 0 0 0 0)
             (rec-x86-ctx (rec-form and.r32.r/m32) 0 off-mask)
             (rec-x86-ctx (rec-form mov.r32.r/m32) 8 off-stat)
             (when (/= imm 0)
               (rec-x86 (rec-form or.r/m32.imm32) 0 8 0 imm))
             (rec-x86 (rec-form test.r/m32.r32) 8 0 0 0)
             (rec-x86 (rec-form jne.rel32) 0 0 0 0)
             *rec-pos*)
    :i386 (0)))

(defun rec-wide-leave ()
  "before the block calls C code or is left, where an instruction of it has values in ymm registers (*REC-WIDE*;
   none lives past its instruction): their upper halves cleared, which a legacy SSE form would merge into every
   register it writes. Every form of a block with such values is a VEX or EVEX one"
  (when (= *rec-wide* 1)
    (rec-host-case :x86-64 ((rec-x86 (rec-form vzeroupper) 0 0 0 0)) :i386 (nil)))
  nil)

(defun rec-emit-link-guard-call (fn-addr)
  "link guard that calls C predicate FN-ADDR(context, cell-index), preserving membase, context, chain record
   and cell registers, and branches out when the returned C bool is nonzero -> where that branch ends"
  (declare (type u64 fn-addr) (ignorable fn-addr))
  (rec-host-case
    :x86-64 ((rec-x86 (rec-form push.r64) 0 (rec-reg :membase) 0 0)
             (rec-x86 (rec-form push.r64) 0 (rec-reg :context) 0 0)
             (rec-x86 (rec-form push.r64) 0 1 0 0)
             (rec-x86 (rec-form push.r64) 0 2 0 0)
             (rec-mov 6 2)                                                 ; rsi: the cell's address
             (rec-x86 (rec-form mov.r64.imm64) 0 0 0 (host-code-link-at 0))
             (rec-bytes-address 8)
             (rec-x86 (rec-form sub.r64.r/m64) 6 0 0 0)                    ; less the first cell's
             (rec-x86 (rec-form shr.r/m64.imm8) 0 6 0 5)                   ; its index, 32 bytes each
             (rec-mov 7 (rec-reg :context))                                ; rdi: the state
             (rec-x86 (rec-form mov.r64.imm64) 0 0 0 fn-addr)
             (rec-bytes-address 8)
             (rec-wide-leave)
             (rec-x86 (rec-form call.r/m64) 0 0 0 0)
             (rec-x86 (rec-form pop.r64) 0 2 0 0)
             (rec-x86 (rec-form pop.r64) 0 1 0 0)
             (rec-x86 (rec-form pop.r64) 0 (rec-reg :context) 0 0)
             (rec-x86 (rec-form pop.r64) 0 (rec-reg :membase) 0 0)
             (rec-x86 (rec-form test.r/m8.r8) 0 0 0 0)
             (rec-x86 (rec-form jne.rel32) 0 0 0 0)
             *rec-pos*)
    :i386 (0)))

(defmacro rec-bulk-dst-reg () 7)
(defmacro rec-bulk-src-reg () 6)
(defmacro rec-bulk-tmp-reg () 0)

(defun rec-emit-bulk-mem (kind dst src fill n)
  "inline bulk fill (KIND 1, byte FILL) or forward copy (KIND 2) of N bytes at physical offsets DST (and SRC)
   in [membase + offset]; for KIND 2 returns the overlap-fail branch patch ((u32)(dst - src) < N), else 0"
  (declare (type u8 kind dst src fill) (type u64 n) (ignorable kind dst src fill n))
  (rec-host-case
    :x86-64
    ((let ((ov 0))
       (declare (type u32 ov))
       (when (= kind 2)
         ;; the overlap a forward copy gets wrong (or the same address): dst - src below N
         (rec-mov 0 dst)
         (rec-x86 (rec-form sub.r/m32.r32) src 0 0 0)
         (rec-x86 (rec-form cmp.r/m32.imm32) 0 0 0 n)
         (rec-x86 (rec-form jb.rel32) 0 0 0 0)
         (setq ov *rec-pos*)
         (rec-x86 (rec-form add.r/m64.r64) (rec-reg :membase) src 0 0))
       (rec-x86 (rec-form add.r/m64.r64) (rec-reg :membase) dst 0 0)
       (rec-x86 (rec-form mov.r32.imm32) 0 1 0 n)
       (if (= kind 1)
           (progn (rec-x86 (rec-form mov.r32.imm32) 0 0 0 fill)
                  (setf (aref *rec-code* *rec-pos*) #xF3) (setq *rec-pos* (+ *rec-pos* 1))
                  (rec-x86 (rec-form stosb) 0 0 0 0))
           (progn (setf (aref *rec-code* *rec-pos*) #xF3) (setq *rec-pos* (+ *rec-pos* 1))
                  (rec-x86 (rec-form movsb) 0 0 0 0)))
       ov))
    :i386 (0)))

(defun rec-choose-saved ()
  "the callee-saved registers the block's trampolines save: those it uses, every one in a linked block on
   x86-64 (so chained transitions jump straight past the target prologue without pushing or popping) or in
   an ahead-of-time function's frame, and those its exit's link guard writes (rec-link-guard-regs)"
  (setq *rec-npush* 0)
  (dotimes (i (length *rec-saved*))
    (when (or (= *rec-aot* 1) (= *rec-aot-frame* 1)
              (rec-host-case :x86-64 ((= *rec-chain* 1)) :i386 (nil))
              (rec-reg-used-p (aref *rec-saved* i))
              (and (= *rec-chain* 1) (logbitp (aref *rec-saved* i) (rec-link-guard-regs))))
      (setf (aref *rec-push* *rec-npush*) (aref *rec-saved* i))
      (setq *rec-npush* (+ *rec-npush* 1))))
  nil)

;; calling-convention registers and alignment derived from DEFABI (sysv-x86-64 / sysv-i386)
(defmacro x86-abi-val (kind &optional arg)
  (let ((a (host-abi)))
    (ecase kind
      (:sp         (abi-reg-number a (abi a :sp)))
      (:ret0       (first (abi-result-numbers a)))
      (:arg        (or (nth arg (abi-arg-numbers a)) 0))
      (:align      (abi a :align))
      (:slot-bytes (ash (abi a :word-bits) -3)))))

(defconstant +x86-sp+         (x86-abi-val :sp)         "stack pointer (DEFABI :sp)")
(defconstant +x86-ret0+       (x86-abi-val :ret0)       "integer return register (DEFABI :results)")
(defconstant +x86-a0+         (x86-abi-val :arg 0)      "arg0 (DEFABI :args, 0 on stack-arg ABIs)")
(defconstant +x86-a1+         (x86-abi-val :arg 1)      "arg1 (DEFABI :args, 0 on stack-arg ABIs)")
(defconstant +x86-a2+         (x86-abi-val :arg 2)      "arg2 (DEFABI :args, 0 on stack-arg ABIs)")
(defconstant +x86-align+      (x86-abi-val :align)      "call stack alignment in bytes (DEFABI :align)")
(defconstant +x86-slot-bytes+ (x86-abi-val :slot-bytes) "stack slot width in bytes (DEFABI :word-bits / 8)")

(defmacro rec-x86-chain-entry-off ()
  "exact byte offset from a chained x86-64 block's C entry to its post-prologue chain entry
   (uniform callee-saved pushes, combined stack sub, [rsp] = arg2 chain save, and ctx/membase setup)"
  (if (rec-i386-p)
      0
      (let* ((a (host-abi))
             (saved (abi-callee-saved-numbers a))
             (args (abi-arg-numbers a))
             (push-bytes (loop for r in saved sum (if (< r 8) 1 2)))
             (ctx (first (regmap-numbers :context)))
             (mem (first (regmap-numbers-opt :membase))))
        (+ push-bytes
           4                                      ; sub rsp, (+ pad align)
           4                                      ; mov [rsp], arg2
           (if (eql ctx (first args)) 0 3)        ; mov ctx, arg0
           (if (or (null mem) (eql mem (second args))) 0 3))))) ; mov membase, arg1

(defmacro rec-stack-pad ()
  "the bytes below the pushes that keep the stack aligned for a call (DEFABI :align and :word-bits): on
   x86-64 8 when the pushes are even (the call pushed 8); on IA-32 what makes esp 8 mod 16 (entry: 12 mod 16),
   so that a call that pushes two arguments finds it 16-aligned"
  (let* ((a (host-abi))
         (align (abi a :align))
         (slot (ash (abi a :word-bits) -3))
         (mask (- align 1)))
    (if (rec-i386-p)
        `(logand (- ,slot (* ,slot *rec-npush*)) ,mask)
        `(if (evenp *rec-npush*) ,slot 0))))

(defun rec-i386-call-pad (args)
  "IA-32: the bytes a call into C pushes below its ARGS bytes of cdecl arguments, so that the call finds esp
   aligned to +X86-ALIGN+: the block's body keeps esp at 8 mod +X86-ALIGN+ (rec-stack-pad)"
  (declare (type u32 args))
  (logand (- 8 args) (- +x86-align+ 1)))

(defun rec-i386-call-check ()
  "IA-32, with *rec-stack-check*: right before a call into C, esp tested for +X86-ALIGN+ alignment, an INT3
   where it is not, so that a misaligned call stops at its own place in any build (a compiler whose code has no
   aligned stack spill on that path would run on)"
  (rec-host-case
    :x86-64 (nil)
    :i386 ((when (= *rec-stack-check* 1)
             (rec-x86 (rec-form test.r/m32.imm32) 0 +x86-sp+ 0 (- +x86-align+ 1))
             (rec-x86 (rec-form je.rel8) 0 0 0 0)
             (let ((patch (- *rec-pos* 1)))
               (declare (type u32 patch))
               (rec-x86 (rec-form int3) 0 0 0 0)
               (setf (aref *rec-code* patch) (- *rec-pos* (+ patch 1)))))))
  nil)

(defun rec-chain-arg ()
  "where a linked block's chain record's address is, from the stack pointer after the entry: x86-64
   at [rsp] (rec-emit-prologue), IA-32 its third argument, above the pushes, the alignment, the
   return address and the two others"
  (rec-host-case
    :x86-64 (0)
    :i386 ((+ (rec-stack-pad) (* +x86-slot-bytes+ *rec-npush*) (* 3 +x86-slot-bytes+)))))

(defun rec-emit-chain-add-native (delta)
  "credit DELTA native instructions to the chain on an early exit"
  (declare (type u32 delta))
  (rec-x86-at (rec-form mov.r64.r/m64) 1 +x86-sp+ (rec-chain-arg) 0)
  (rec-x86-at (rec-form add.r/m32.imm32) 0 1 16 delta))

(defun rec-emit-pops ()
  "undo the entry's pushes and alignment"
  ;; a linked block's frame holds the chain record's address on x86-64, a block with prefix exits the
  ;; instructions it may run (rec-emit-prologue)
  (let ((pad (rec-stack-pad)))
    (declare (type u8 pad))
    (rec-host-case
      :x86-64 ((let ((adj (+ pad (if (or (= *rec-chain* 1) (= *rec-prefix-exit* 1)) +x86-align+ 0))))
                 (declare (type u8 adj))
                 (when (> adj 0) (rec-x86 (rec-form add.r/m64.imm8) 0 +x86-sp+ 0 adj))))
      :i386 ((when (> pad 0) (rec-x86 (rec-form add.r/m64.imm8) 0 +x86-sp+ 0 pad)))))
  (dotimes (i *rec-npush*)
    (rec-x86 (rec-glue :pop) 0 (aref *rec-push* (- *rec-npush* 1 i)) 0 0))
  nil)

(defun rec-emit-epilogue ()
  ;; a linked block returns the instructions of the blocks the chain ran before it too
  (when (= *rec-chain* 1)
    (rec-x86-at (rec-glue :load 64) 1 +x86-sp+ (rec-chain-arg) 0)           ; rcx: the chain record
    (rec-x86-at (rec-form add.r32.r/m32) +x86-ret0+ 1 0 0))                ; eax += its total
  (when (and (= *rec-aot* 0) (/= *rec-fp-chain-word* +rec-fp-reset+))
    (rec-fp-mode-load (rec-fp-reset-word)))
  (rec-wide-leave)
  (rec-emit-pops)
  (rec-x86 (rec-glue :return) 0 0 0 0))

(defun rec-cell-repatch-at (imm-pos cell)
  "rewrite the link cell address ending at IMM-POS in *rec-code* to CELL's host address"
  (declare (type u32 imm-pos cell))
  (let ((a (host-code-link-at cell)) (w (rec-host-case :x86-64 (8) :i386 (4))))
    (declare (type u64 a) (type u32 w))
    (dotimes (k w) (setf (aref *rec-code* (+ (- imm-pos w) k)) (ldb (byte 8 (* 8 k)) a))))
  nil)

(declaim (notinline rec-emit-link-key-test))
(defun rec-emit-link-key-test ()
  "a linked block's exit, RDX the cell's address (RCX the chain record, both kept; RAX and R8 free): code that
   jumps (a jcc rel32 last) where the block the cell names is not the one the guest goes on to -> where that
   rel32 ends. The cell's key (u64 at 8) is its block's guest address, compared with the guest's pc; a guest
   whose blocks are keyed by more than their address (a mode) redefines it to compare the key it gives
   rec-link-after with the one its state makes (x86-64)"
  (rec-x86-at (rec-glue :load 64) 8 2 8 0)                                ; r8: the cell's key
  (rec-x86-ctx (if (= *rec-pc-bytes* 8) (rec-form cmp.r64.r/m64) (rec-form cmp.r32.r/m32)) 8 (rec-pc-off))
  (rec-x86 (rec-form jne.rel32) 0 0 0 0)
  *rec-pos*)

;; The table probe (hosts.lisp): a linked exit whose cells name other blocks looks the guest's pc up in block.lisp's
;; table as REC-SLOT does (its home, REC-HOME, then a slot after the other, past other keys and tombstones, to its tag
;; or an empty slot) and goes on into the block it finds as a cell's hit does, where the run loop would: no hook at
;; its start, one instruction at least and no more than is left of the budget. A tag is written after the block's
;; other fields (host-rec-tag-set), and x86-64 keeps the order of loads, so a tag read here vouches for them.
;; The lookup is one stub for the run (REC-PROBE-STUB-ENSURE, in the stubs' memory no drop resets: host-code-stub),
;; a leaf the exit calls: the guest's pc from the context, RCX the chain record -> RAX the block's entry, counted in
;; the chain record (u32 at 36), or 0. It takes RAX, RSI, RDI and R8, as the exit's own code does, and keeps RCX and
;; RDX (the cell the run loop fills where it misses). The exit goes on itself, as its pops are its own.

(defmacro rec-probe-regs-check ()
  "build time: the registers the probe takes hold neither the context nor the membase"
  (let ((bases (append (regmap-numbers :context) (ignore-errors (regmap-numbers :membase)))))
    (when (intersection bases '(0 1 2 6 7 8))
      (error "rec-emit-link-probe: the context or membase is in ~S, which the table probe takes" bases))
    nil))

(defun rec-probe-stub-write ()
  "the table probe's stub (above) in *rec-code* from 0 -> its length"
  (rec-probe-regs-check)
  (setq *rec-pos* 0)
  (let ((loop 0) (found 0) (empty 0) (hooked 0) (unfit 0))
    (declare (type u32 loop found empty hooked unfit))
    ;; r8: the key, the guest's pc; rax: its home slot
    (rec-x86-ctx (if (= *rec-pc-bytes* 8) (rec-glue :load 64) (rec-glue :load 32)) 8 (rec-pc-off))
    (rec-mov 0 8)
    (unless (= (rec-slot-shift) 0)
      (rec-x86 (rec-form shr.r/m64.imm8) 0 0 0 (rec-slot-shift)))
    (rec-x86 (rec-form mov.r64.imm64) 0 6 0 #x9E3779B97F4A7C15)
    (rec-x86 (rec-form imul.r64.r/m64) 0 6 0 0)
    (rec-x86 (rec-form shr.r/m64.imm8) 0 0 0 (- 64 +rec-slot-bits+))
    ;; r8: the tag, key + 1; rdi: the tags
    (rec-x86 (rec-form add.r/m64.imm8) 0 8 0 1)
    (rec-x86 (rec-form mov.r64.imm64) 0 7 0 (host-rec-tags-at *rec-tag*))
    (setq loop *rec-pos*)
    (rec-emit-m (rec-glue :load 64) 6 7 0 8 0 0 0)                            ; rsi: the slot's tag
    (rec-x86 (rec-form cmp.r64.r/m64) 6 8 0 0)
    (rec-x86 (rec-form je.rel32) 0 0 0 0)
    (setq found *rec-pos*)
    (rec-x86 (rec-form test.r/m64.r64) 6 6 0 0)                                ; an empty slot: no block
    (rec-x86 (rec-form je.rel32) 0 0 0 0)
    (setq empty *rec-pos*)
    (rec-x86 (rec-form add.r/m32.imm8) 0 0 0 1)                                ; the next slot
    (rec-x86 (rec-form and.r/m32.imm32) 0 0 0 (- +rec-slots+ 1))
    (rec-emit-jmp loop)
    (rec-patch-rel32 found)
    ;; no hook at its start; 0 < its length <= the budget left (len - 1 below left, unsigned)
    (rec-x86 (rec-form mov.r64.imm64) 0 7 0 (host-rec-bytes-at *rec-hook*))
    (rec-emit-m (rec-form cmp.r/m8.imm8) 0 7 0 1 0 0 0)
    (rec-x86 (rec-form jne.rel32) 0 0 0 0)
    (setq hooked *rec-pos*)
    (rec-x86 (rec-form mov.r64.imm64) 0 7 0 (host-rec-bytes-at *rec-len*))
    (rec-emit-m (rec-form movzx.r32.r/m8) 6 7 0 1 0 0 0)
    (rec-x86 (rec-form sub.r/m32.imm8) 0 6 0 1)
    (rec-x86-at (rec-form cmp.r32.r/m32) 6 1 4 0)
    (rec-x86 (rec-form jae.rel32) 0 0 0 0)
    (setq unfit *rec-pos*)
    ;; rax: its entry's host address, counted
    (rec-x86 (rec-form mov.r64.imm64) 0 7 0 (host-rec-entries-at *rec-entry*))
    (rec-emit-m (rec-glue :load 32) 0 7 0 4 0 0 0)
    (rec-x86 (rec-form mov.r64.imm64) 0 7 0 (host-code-base))
    (rec-x86 (rec-form add.r64.r/m64) 0 7 0 0)
    (rec-x86-at (rec-form add.r/m32.imm8) 0 1 36 1)
    (rec-x86 (rec-glue :return) 0 0 0 0)
    ;; none: rax 0
    (rec-patch-rel32 empty)
    (rec-patch-rel32 hooked)
    (rec-patch-rel32 unfit)
    (rec-x86 (rec-form xor.r32.r/m32) 0 0 0 0)
    (rec-x86 (rec-glue :return) 0 0 0 0))
  *rec-pos*)

(defun rec-lcode-probe-stub-write-at (ftags fepochs fslots entries lens noprobes base
                                      fast-bits word-shift addr-mask page-shift insn-bytes)
  "local-code fast-table probe stub (lcode.lisp, x86-64) in *rec-code* from 0 -> its length:
   looks up (inst, pc) in the instance's direct-mapped fast table, checks ftag == pc + 1,
   noprobe[slot] == 0, 0 < len <= left, and stamps[p0] <= fepoch and stamps[p1] <= fepoch ->
   RAX = base + entries[slot] (counted in [rcx + 36]), or 0 on miss. Preserves RCX and RDX."
  (declare (type u64 ftags fepochs fslots entries lens noprobes base)
           (type u32 addr-mask insn-bytes)
           (type u8 fast-bits word-shift page-shift)
           (ignorable ftags fepochs fslots entries lens noprobes base
                      fast-bits word-shift addr-mask page-shift insn-bytes))
  (rec-host-case
    :x86-64 (
      (rec-probe-regs-check)
      (setq *rec-pos* 0)
      (let ((tag-miss 0) (noprobe-miss 0) (unfit 0) (stale0 0) (stale1 0))
        (declare (type u32 tag-miss noprobe-miss unfit stale0 stale1))
        ;; r8d: pc & addr-mask
        (rec-x86-ctx (rec-glue :load 32) 8 (rec-pc-off))
        (rec-x86 (rec-form and.r/m32.imm32) 0 8 0 addr-mask)
        ;; rax: f = (inst << fast-bits) | ((pc >> word-shift) & ((1 << fast-bits) - 1))
        (rec-x86-at (rec-glue :load 32) 0 1 40 0)
        (rec-x86 (rec-form shl.r/m64.imm8) 0 0 0 fast-bits)
        (rec-x86 (rec-form mov.r32.r/m32) 6 8 0 0)
        (when (> word-shift 0)
          (rec-x86 (rec-form shr.r/m32.imm8) 0 6 0 word-shift))
        (rec-x86 (rec-form and.r/m32.imm32) 0 6 0 (- (ash 1 fast-bits) 1))
        (rec-x86 (rec-form or.r64.r/m64) 0 6 0 0)
        ;; ftag[f] == pc + 1 (pc <= addr-mask < 0xFFFFFFFF, so ftag - 1 == pc iff match)
        (rec-x86 (rec-form mov.r64.imm64) 0 7 0 ftags)
        (rec-emit-m (rec-glue :load 32) 6 7 0 4 0 0 0)
        (rec-x86 (rec-form sub.r/m32.imm8) 0 6 0 1)
        (rec-x86 (rec-form cmp.r32.r/m32) 6 8 0 0)
        (rec-x86 (rec-form jne.rel32) 0 0 0 0)
        (setq tag-miss *rec-pos*)
        ;; rsi: fepoch[f]; rax: slot = fslot[f]
        (rec-x86 (rec-form mov.r64.imm64) 0 7 0 fepochs)
        (rec-emit-m (rec-glue :load 64) 6 7 0 8 0 0 0)
        (rec-x86 (rec-form mov.r64.imm64) 0 7 0 fslots)
        (rec-emit-m (rec-glue :load 32) 0 7 0 4 0 0 0)
        ;; noprobe[slot] == 0
        (rec-x86 (rec-form mov.r64.imm64) 0 7 0 noprobes)
        (rec-emit-m (rec-form cmp.r/m8.imm8) 0 7 0 1 0 0 0)
        (rec-x86 (rec-form jne.rel32) 0 0 0 0)
        (setq noprobe-miss *rec-pos*)
        ;; 0 < len <= left (edi = len - 1 < left unsigned)
        (rec-x86 (rec-form mov.r64.imm64) 0 7 0 lens)
        (rec-emit-m (rec-form movzx.r32.r/m8) 7 7 0 1 0 0 0)
        (rec-x86 (rec-form sub.r/m32.imm8) 0 7 0 1)
        (rec-x86-at (rec-form cmp.r32.r/m32) 7 1 4 0)
        (rec-x86 (rec-form jae.rel32) 0 0 0 0)
        (setq unfit *rec-pos*)
        ;; edi: p1 = (((len - 1) << word-shift) + (insn-bytes - 1) + pc) & addr-mask >> page-shift
        (when (> word-shift 0)
          (rec-x86 (rec-form shl.r/m32.imm8) 0 7 0 word-shift))
        (when (> insn-bytes 1)
          (rec-x86 (rec-form add.r/m32.imm8) 0 7 0 (- insn-bytes 1)))
        (rec-x86 (rec-form add.r32.r/m32) 7 8 0 0)
        (rec-x86 (rec-form and.r/m32.imm32) 0 7 0 addr-mask)
        (rec-x86 (rec-form shr.r/m32.imm8) 0 7 0 page-shift)
        ;; r8d: p0 = pc >> page-shift
        (rec-x86 (rec-form shr.r/m32.imm8) 0 8 0 page-shift)
        ;; save slot, check stamps[p0] <= fepoch and stamps[p1] <= fepoch
        (rec-x86 (rec-glue :push) 0 0 0 0)
        (rec-x86-at (rec-glue :load 64) 0 1 48 0)
        (rec-emit-m (rec-form cmp.r64.r/m64) 6 0 8 8 0 0 0)
        (rec-x86 (rec-form jb.rel32) 0 0 0 0)
        (setq stale0 *rec-pos*)
        (rec-emit-m (rec-form cmp.r64.r/m64) 6 0 7 8 0 0 0)
        (rec-x86 (rec-form jb.rel32) 0 0 0 0)
        (setq stale1 *rec-pos*)
        (rec-x86 (rec-glue :pop) 0 0 0 0)
        ;; rax: base + entries[slot], counted in [rcx + 36]
        (rec-x86 (rec-form mov.r64.imm64) 0 7 0 entries)
        (rec-emit-m (rec-glue :load 32) 0 7 0 4 0 0 0)
        (rec-x86 (rec-form mov.r64.imm64) 0 7 0 base)
        (rec-x86 (rec-form add.r64.r/m64) 0 7 0 0)
        (rec-x86-at (rec-form add.r/m32.imm8) 0 1 36 1)
        (rec-x86 (rec-glue :return) 0 0 0 0)
        ;; stale miss: pop saved slot before returning 0
        (rec-patch-rel32 stale0)
        (rec-patch-rel32 stale1)
        (rec-x86 (rec-glue :pop) 0 0 0 0)
        ;; miss: rax = 0
        (rec-patch-rel32 tag-miss)
        (rec-patch-rel32 noprobe-miss)
        (rec-patch-rel32 unfit)
        (rec-x86 (rec-form xor.r32.r/m32) 0 0 0 0)
        (rec-x86 (rec-glue :return) 0 0 0 0))
      *rec-pos*)
    :i386 (0)))

(defmacro x86-64-only (&body body) `(rec-host-case :x86-64 ,body :i386 (nil)))

(define-rec-link-helpers :wrap x86-64-only)

(defun rec-emit-link-probe (hit)
  "the table probe of a linked exit (x86-64; above): its stub called, and on as a cell's hit (HIT, the entry in RAX)
   where it found a block; falls through where none may follow"
  (declare (type u32 hit))
  (rec-x86 (rec-form mov.r64.imm64) 0 0 0 (if (= *rec-cell-per-inst* 1) *rec-lcode-probe-stub* *rec-probe-stub*))
  (rec-bytes-address 8)
  (rec-x86 (rec-form call.r/m64) 0 0 0 0)
  (rec-x86 (rec-form test.r/m64.r64) 0 0 0 0)
  (rec-x86 (rec-form jne.rel32) 0 0 0 (wrap 32 (- hit (+ *rec-pos* 6))))
  nil)

;; An exit to a known pc (guest.lisp's guarded call: the target a devirtualised call goes to) has a cell of its own,
;; which the run loop fills only with the block at that pc (rec-link-pending: the pc the exit left is the cell's),
;; so its link compares no key and has one way (*rec-link-known* 1). REC-EMIT-PC-GUARD writes the pc it goes to,
;; after the guard; REC-EXIT-PC-UNITS prices that against the exit whose pc is npc's, for the translator's choice.

(defun rec-emit-pc-guard (target)
  "the guest's pc = TARGET where its npc is TARGET (a native branch wrote npc), else a jump: RAX = TARGET, compared
   with npc, a JNE, then pc = RAX (x86-64; the aliases stored before it, as it takes RAX) -> where the JNE's rel32
   ends"
  (declare (type u64 target))
  (let ((at 0))
    (declare (type u32 at))
    (rec-x86 (rec-form mov.r64.imm64) 0 0 0 target)                         ; rax: the target
    (rec-x86-ctx (if (= *rec-pc-bytes* 8) (rec-form cmp.r64.r/m64) (rec-form cmp.r32.r/m32)) 0 (rec-npc-off))
    (rec-x86 (rec-form jne.rel32) 0 0 0 0)                                  ; npc another: the indirect exit
    (setq at *rec-pos*)
    (rec-x86-ctx (if (= *rec-pc-bytes* 8) (rec-glue :store 64) (rec-glue :store 32)) 0 (rec-pc-off))
    at))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun rec-exit-pc-units (kind pc-bytes)
    "build time: the cost-model units (FORM-UNITS) of the forms by which a linked exit after a native branch
     differs as its pc is known or not, the rest of its link the same, for a guest whose pc and npc are PC-BYTES
     wide (4 or 8, the forms REC-PC-BYTES picks): :npc, pc copied from npc (rec-emit-end) and the link's key test
     (rec-emit-link-key-test: the cell's key a 64-bit load); :guarded, REC-EMIT-PC-GUARD and no key test. Nil on
     IA-32, whose exits have no known-pc link"
    (unless (rec-i386-p)
      (let* ((w (if (= pc-bytes 8) 64 32))
             (load (form-units (rec-glue-form-name :load w))) (store (form-units (rec-glue-form-name :store w)))
             (key (form-units (rec-glue-form-name :load 64))) (mov (form-units 'mov.r64.imm64))
             (cmp (form-units (if (= w 64) 'cmp.r64.r/m64 'cmp.r32.r/m32))) (jne (form-units 'jne.rel32)))
        (ecase kind
          (:npc (+ load store key cmp jne))
          (:guarded (+ mov cmp jne store)))))))

(defmacro x86-link-epoch-page (off)
  `(progn
     (rec-x86-at (rec-glue :load 8) 7 2 ,off 0)
     (rec-emit-m (rec-form cmp.r64.r/m64) 8 6 7 8 0 0 0)
     (rec-x86 (rec-form jb.rel32) 0 0 0 0)
     *rec-pos*))

(defun rec-emit-link (n cost)
  "a linked block's normal end, its pc stored: N added to the chain's total and COST (N, or the
   share of a budget the guest counts in another unit: rec-chain-cost) taken from what is left;
   then straight on to the block its cell names when there is one, the guest's pc is its and its
   share fits in what is left; else return, with the cell recorded for the run loop. With
   *rec-link-known* 1 (an exit to a known pc, whose cell names only the block there) the pc is
   not compared and the cell has one way"
  (declare (type u32 n cost))
  (rec-host-case
    :x86-64 (
      (emit-rec-two-way-link
        :begin (progn
                 (rec-x86-at (rec-glue :load 64) 1 4 0 0)
                 (rec-x86-at (rec-form add.r/m32.imm32) 0 1 0 n)
                 (rec-x86-at (rec-form sub.r/m32.imm32) 0 1 4 cost)
                 (rec-x86-at (rec-form add.r/m32.imm32) 0 1 16 *rec-native-before*))
        :zero-ret (x86-ret-u32 0)
        :load-cell (progn
                     (rec-x86 (rec-form mov.r64.imm64) 0 2 0 (host-code-link-at *rec-cell-now*))
                     (rec-bytes-address 8))
        :guard-byte (progn
                      (rec-x86-ctx-imm (rec-form cmp.r/m8.imm8) *rec-chain-guard* 0)
                      (rec-x86 (rec-form jne.rel32) 0 0 0 0)
                      *rec-pos*)
        :step-inst (progn
                     (rec-x86-at (rec-glue :load 32) 0 1 40 0)
                     (rec-x86 (rec-form shl.r/m64.imm8) 0 0 0 (if (= *rec-link-ways* 2) 6 5))
                     (rec-x86 (rec-form add.r64.r/m64) 2 0 0 0))
        :load-pc (when (= *rec-cell-per-inst* 0)
                   (rec-x86-ctx (if (= *rec-pc-bytes* 8) (rec-glue :load 64) (rec-glue :load 32)) 6 (rec-pc-off))
                   (when (>= *rec-link-ctx-off* 0)
                     (rec-x86-ctx (rec-form xor.r64.r/m64) 6 *rec-link-ctx-off*)))
        :load-entry-zero (progn
                           (rec-x86-at (rec-glue :load 64) 0 2 0 0)
                           (rec-x86 (rec-form test.r/m64.r64) 0 0 0 0)
                           (rec-x86 (rec-form je.rel32) 0 0 0 0)
                           *rec-pos*)
        :test-key (if (= *rec-cell-per-inst* 0)
                      (progn
                        (rec-x86-at (rec-form cmp.r/m64.r64) 6 2 8 0)
                        (rec-x86 (rec-form jne.rel32) 0 0 0 0)
                        *rec-pos*)
                      (rec-emit-link-key-test))
        :epoch-prep (progn
                      (rec-x86-at (rec-glue :load 64) 8 2 24 0)
                      (rec-x86-at (rec-glue :load 64) 6 1 48 0))
        :epoch-page x86-link-epoch-page
        :test-short (progn
                      (rec-x86-at (rec-glue :load 32) 8 2 16 0)
                      (rec-x86-at (rec-form cmp.r/m32.r32) 8 1 4 0)
                      (rec-x86 (rec-form jb.rel32) 0 0 0 0)
                      *rec-pos*)
        :emit-hit (progn
                    (rec-x86 (rec-form add.r/m64.imm8) 0 0 0
                             (+ (rec-x86-chain-entry-off)
                                (if (/= *rec-fp-chain-word* +rec-fp-reset+) 7 0)))
                    (rec-wide-leave)
                    (rec-x86 (rec-glue :jump-reg) 0 0 0 0))
        :advance-way1 (rec-x86 (rec-form add.r/m64.imm8) 0 2 0 32)
        :store-missed (rec-x86-at (rec-glue :store 64) 2 1 8 0)
        :probe (rec-emit-link-probe hit)))
    ;; IA-32: the same with ECX the chain record and EDX the cell, EAX the value compared; a 64-bit
    ;; field's address in its low word (tools/ctil/resolute/dos). The next block's entry finds the
    ;; caller's three arguments where its own call left them: the pops, then JMP. No local table
    ;; links here (*rec-cell-per-inst*: the SPU's map, spui386.lisp, :chain nil)
    :i386 (
      (rec-x86-at (rec-glue :load 32) 1 4 (rec-chain-arg) 0)               ; ecx: the chain record
      (rec-x86-at (rec-form add.r/m32.imm32) 0 1 0 n)                           ; total += n
      (rec-x86-at (rec-form sub.r/m32.imm32) 0 1 4 cost)                        ; left -= its cost
      (rec-x86-at (rec-form add.r/m32.imm32) 0 1 16 *rec-native-before*)        ; its native ones
      (rec-x86 (rec-form mov.r64.imm64) 0 2 0 (wrap 32 (host-code-link-at *rec-cell-now*))) ; edx: the cell
      (rec-bytes-address 4)
      (setq *rec-cell-imm* *rec-pos*)
      (when (>= *rec-chain-guard* 0)
        (rec-x86-ctx-imm (rec-form cmp.r/m8.imm8) *rec-chain-guard* 0)
        (rec-x86 (rec-form jne.rel32) 0 0 0 0)
        (setq *rec-guard-jump* *rec-pos*))
      (setq *rec-guard-own* (rec-emit-link-guard))                             ; the guest's own test
      (rec-x86-at (rec-glue :load 32) 0 2 0 0)                             ; eax: its entry
      (rec-x86 (rec-form test.r/m64.r64) 0 0 0 0)
      (rec-x86 (rec-form je.rel32) 0 0 0 0)
      (let ((guard (if (>= *rec-chain-guard* 0) *rec-guard-jump* 0)) (none *rec-pos*)
            (short 0) (other 0) (other-hi 0))
        (rec-x86-at (rec-glue :load 32) 0 2 16 0)                          ; eax: its length
        (rec-x86-at (rec-form cmp.r/m32.r32) 0 1 4 0)                           ; left < length?
        (rec-x86 (rec-form jb.rel32) 0 0 0 0)
        (setq short *rec-pos*)
        (rec-x86-at (rec-glue :load 32) 0 2 8 0)                           ; eax: its guest pc
        (rec-x86-ctx (rec-form cmp.r32.r/m32) 0 (rec-pc-off))
        (rec-x86 (rec-form jne.rel32) 0 0 0 0)
        (setq other *rec-pos*)
        (when (= *rec-pc-bytes* 8)
          (rec-x86-at (rec-glue :load 32) 0 2 12 0)                        ; its high word
          (rec-x86-ctx (rec-form cmp.r32.r/m32) 0 (+ (rec-pc-off) 4))
          (rec-x86 (rec-form jne.rel32) 0 0 0 0)
          (setq other-hi *rec-pos*))
        (rec-x86-at (rec-glue :load 32) 0 2 0 0)                           ; eax: its entry
        (rec-emit-pops)
        (rec-x86 (rec-glue :jump-reg) 0 0 0 0)                                  ; jmp eax
        (rec-patch-rel32 none)
        (unless (= guard 0) (rec-patch-rel32 guard))
        (rec-patch-rel32 short)
        (rec-patch-rel32 other)
        (unless (= other-hi 0) (rec-patch-rel32 other-hi))
        (unless (= *rec-guard-own* 0) (rec-patch-rel32 *rec-guard-own*))
        (rec-x86-at (rec-glue :store 32) 2 1 8 0)                           ; the cell, for the run loop
        (rec-x86 (rec-form mov.r32.imm32) 0 0 0 0)                              ; n is in the total
        (rec-emit-jmp *rec-exit*))))
  nil)

(defun rec-emit-prologue ()
  "-> the entry offset. The exit sequence comes first, so that early exits
   jump back to a known place"
  (setq *rec-npool* 0 *rec-nfix* 0)
  (when (= *rec-aot-internal* 1)
    (let ((entry (rec-prologue-begin)))
      (declare (type u32 entry))
      (setq *rec-aot-inner* entry *rec-dirty* (1- (ash 1 (+ *rec-nalias* *rec-aot-extra-n*))))
      (return-from rec-emit-prologue entry)))
  ;; ahead of time the host's frame is the enter stub's, one for the object (rec-aot-emit-indirect-stubs)
  (when (= *rec-aot* 1)
    (setq *rec-aot-save-k* 0)
    (return-from rec-emit-prologue (rec-prologue-finish (rec-prologue-begin))))
  (let ((entry (rec-prologue-begin)) (pad (rec-stack-pad)))
    (declare (type u32 entry) (type u8 pad))
    (dotimes (i *rec-npush*)
      (rec-x86 (rec-glue :push) 0 (aref *rec-push* i) 0 0))
    (rec-host-case
      :x86-64 ((let ((adj (+ pad (if (or (= *rec-chain* 1) (= *rec-prefix-exit* 1)) +x86-align+ 0))))
                 (declare (type u8 adj))
                 (when (> adj 0) (rec-x86 (rec-form sub.r/m64.imm8) 0 +x86-sp+ 0 adj))))
      :i386 ((when (> pad 0) (rec-x86 (rec-form sub.r/m64.imm8) 0 +x86-sp+ 0 pad))))
    ;; arg2: this host thread's chain record (host-code-run-chain), kept in the frame (x86-64)
    (when (= *rec-chain* 1)
      (rec-host-case
        :x86-64 ((rec-x86-at (rec-glue :store 64) +x86-a2+ +x86-sp+ 0 0))
        ;; IA-32: it stays the third argument (rec-chain-arg)
        :i386 (nil)))
    ;; arg2 (low 32): the instructions a block with prefix exits may run (host-code-run-upto), kept in the frame
    ;; (x86-64; IA-32 has no test that reads them: rec-emit-fit-test)
    (when (= *rec-prefix-exit* 1)
      (rec-host-case
        :x86-64 ((rec-x86-at (rec-glue :store 32) +x86-a2+ +x86-sp+ 0 0))
        :i386 (nil)))
    (rec-host-case
      :x86-64 ((rec-mov (rec-reg :context) +x86-a0+)
               (rec-mov (rec-reg :membase) +x86-a1+))
      ;; cdecl: the state is the first argument, above the return address
      :i386 ((rec-emit-m (rec-glue :load 32) (rec-reg :context) +x86-sp+ 8 1 (+ pad (* +x86-slot-bytes+ *rec-npush*) +x86-slot-bytes+) 0 0)))
    (when (/= *rec-fp-chain-word* +rec-fp-reset+)
      (rec-fp-mode-load *rec-fp-chain-word*))
    (rec-prologue-finish entry)))

(defun rec-emit-jmp (target)
  "jmp rel32 to TARGET in the block"
  (declare (type u32 target))
  (rec-x86 (rec-glue :jump) 0 0 0 (wrap 32 (- target (+ *rec-pos* 5)))))

;; the build-time fact define-rec-prefix-exit asks for (block.lisp): x86-64 writes the test, IA-32 not yet
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun rec-prefix-exit-host-p () (not (rec-i386-p))))

(defun rec-emit-fit-test (i)
  "the prefix exit's test before instruction I of the block (block.lisp): the instructions the block may run, kept
   at [rsp] (rec-emit-prologue), compared with I, and a JBE taken where they are I or fewer -> where its rel32
   ends. x86-64 only: define-rec-prefix-exit refuses IA-32 (rec-prefix-exit-host-p)"
  (declare (type u32 i) (ignorable i))
  (rec-host-case
    :x86-64 ((rec-x86-at (rec-form cmp.r/m32.imm8) 0 4 0 i)
             (rec-x86 (rec-form jbe.rel32) 0 0 0 0)
             *rec-pos*)
    :i386 (0)))

(define-rec-block-exit 0 x86-skip x86-ret-u32)

;; A seeded variant (isel's front.lisp: a field of a slot the pair leaves out taken at a value the machine
;; declares, FPSCR[RN] = 0) is the instruction's native code only where the field has that value: the field is
;; tested first, the native code runs, and where it differs the interpreter runs the instruction instead
;; (REC-EMIT-FALLBACK). Both ways start and end with every alias stored (REC-FLUSH-DIRTY; the fallback reloads
;; them), so the code after them sees the guest registers alike.

(defun rec-seed-check (off mask set)
  "the test of a seed: TEST dword [context + OFF], MASK (the field's bits),
   then a jump to the interpreter's way where the field is not the seed's:
   JNZ for a seed of 0, JZ for one whose field is all ones (SET 1) -> where
   that jump's rel32 ends (REC-SEED-JOIN patches it)"
  (declare (type u32 off mask) (type u8 set))
  (rec-flush-dirty)
  (rec-fp-restore-chain)
  (rec-x86-ctx-imm (rec-form test.r/m32.imm32) off mask)
  (if (= set 1)
      (rec-x86 (rec-form je.rel32) 0 0 0 0)
      (rec-x86 (rec-form jne.rel32) 0 0 0 0))
  *rec-pos*)

(defmacro rec-x86-extra-arg-case (k)
  "dispatch on K (0..4) to the (K+1)-th integer argument register of DEFABI (after arg0 = cpu)"
  (let ((rest (cdr (abi-arg-numbers (host-abi)))))
    (if (null rest)
        0
        `(case ,k
           ,@(loop for r in (butlast rest) for idx from 0 collect `(,idx ,r))
           (t ,(car (last rest)))))))

(defun rec-sysv-arg-reg (k)
  "the host ABI integer register number for call argument K after cpu in arg0 (DEFABI :args)"
  (declare (type u8 k) (ignorable k))
  (rec-x86-extra-arg-case k))

(defun rec-emit-entry-call (addr kind)
  "call the runtime entry at ADDR: mov rax, imm64 and call rax, or in an ahead-of-time block a call rel32
   noted as KIND (rec-aot-note)"
  (declare (type u64 addr) (type u8 kind))
  (if (= *rec-aot* 1)
      (progn (rec-wide-leave)
             (rec-x86 (rec-form call.rel32) 0 0 0 0)
             (rec-aot-note addr kind))
      (progn (rec-x86 (rec-form mov.r64.imm64) 0 0 0 addr)
             (rec-bytes-address (rec-host-case :x86-64 (8) :i386 (4)))
             (rec-wide-leave)
             (rec-x86 (rec-glue :call-reg) 0 0 0 0)))
  nil)

(defun rec-trap-check (r)
  "the test of the trap conditions' value in register R (its low 32 bits):
   a jump to the interpreter's way where it is not 0 -> where that jump's
   rel32 ends (REC-TRAP-JOIN patches it)"
  (declare (type u8 r))
  (rec-x86 (rec-form test.r/m32.r32) r r 0 0)
  (rec-x86 (rec-form jne.rel32) 0 0 0 0)
  *rec-pos*)

(defun rec-cond-skip (r)
  "the test of a predicate condition's value in register R (its low 32 bits):
   a jump past the instruction's body where it is 0 -> where that jump's
   rel32 ends (REC-PATCH-REL32 patches it)"
  (declare (type u8 r))
  (rec-x86 (rec-form test.r/m32.r32) r r 0 0)
  (rec-x86 (rec-form je.rel32) 0 0 0 0)
  *rec-pos*)

(defun rec-slot-mask-update (off clear-mask or-val)
  "update the 32-bit state slot at OFF: clear CLEAR-MASK and OR in OR-VAL"
  (declare (type u32 off clear-mask or-val))
  (rec-x86-ctx-imm (rec-form and.r/m32.imm32) off (wrap 32 (lognot clear-mask)))
  (when (/= or-val 0)
    (rec-x86-ctx-imm (rec-form or.r/m32.imm32) off or-val))
  nil)

(defmacro x86-insn-arg (insn)
  `(if (= *rec-insn-bytes* 8)
       (rec-x86 (rec-form mov.r64.imm64) 0 6 0 ,insn)
       (rec-x86 (rec-form mov.r32.imm32) 0 6 0 (ldb (byte 32 0) ,insn))))

(defmacro x86-call-keep ()
  "the state and memory registers kept around a call into C, the state's at [rsp]; a block of the JIT keeps rsp
   16-byte aligned, one ahead of time does not (REC-AOT-HCALL-SAVE aligns it)"
  '(if (= *rec-aot* 1)
       (rec-aot-hcall-save)
       (progn (rec-x86 (rec-glue :push) 0 (rec-reg :membase) 0 0)
              (rec-x86 (rec-glue :push) 0 (rec-reg :context) 0 0))))

(defmacro x86-call-unkeep ()
  "after the call: what X86-CALL-KEEP kept, and the stack as it was"
  '(if (= *rec-aot* 1)
       (rec-aot-hcall-restore)
       (progn (rec-x86 (rec-glue :pop) 0 (rec-reg :context) 0 0)
              (rec-x86 (rec-glue :pop) 0 (rec-reg :membase) 0 0))))

(defmacro x86-fallback-call (i insn step)
  `(rec-host-case
     :x86-64 ((x86-call-keep)
              (rec-mov 7 (rec-reg :context))
              (when (= *rec-step-pos* 1)
                (if (= *rec-chain* 1)
                    (progn (rec-x86-at (rec-glue :load 64) 2 4 (+ (rec-chain-arg) 16) 0)
                           (rec-x86-at (rec-glue :load 32) 2 2 0 0)
                           (rec-x86 (rec-form add.r/m32.imm32) 0 2 0 ,i))
                    (rec-x86 (rec-form mov.r32.imm32) 0 2 0 ,i)))
              (rec-insn-arg ,insn)
              (rec-emit-entry-call ,step 0)
              (x86-call-unkeep))
     :i386 ((let* ((wb (if (= *rec-insn-bytes* 8) 8 4))
                   (args (+ 4 wb (if (= *rec-step-pos* 1) 4 0)))
                   (pad (rec-i386-call-pad args)))
              (declare (type u32 wb args pad))
              (when (= *rec-step-pos* 1)
                (if (= *rec-chain* 1)
                    (progn (rec-x86-at (rec-glue :load 32) 0 4 (rec-chain-arg) 0)
                           (rec-x86-at (rec-glue :load 32) 0 0 0 0)
                           (rec-x86 (rec-form add.r/m32.imm32) 0 0 0 ,i))
                    (rec-x86 (rec-form mov.r32.imm32) 0 0 0 ,i)))
              (when (> pad 0) (rec-x86 (rec-form sub.r/m32.imm8) 0 4 0 pad))
              (when (= *rec-step-pos* 1) (rec-x86 (rec-glue :push) 0 0 0 0))
              (when (= wb 8)
                (rec-x86 (rec-form push.imm32) 0 0 0 (ldb (byte 32 32) ,insn)))
              (rec-x86 (rec-form push.imm32) 0 0 0 (ldb (byte 32 0) ,insn))
              (rec-x86 (rec-glue :push) 0 (rec-reg :context) 0 0)
              (rec-x86 (rec-form mov.r32.imm32) 0 0 0 ,step)
              (rec-bytes-address 4)
              (rec-i386-call-check)
              (rec-x86 (rec-glue :call-reg) 0 0 0 0)
              (rec-x86 (rec-form add.r/m32.imm8) 0 4 0 (+ args pad))))))

(defmacro x86-step-continues ()
  '(progn
     (rec-x86 (rec-form test.r/m8.r8) 0 0 0 0)
     (rec-x86 (rec-form je.rel8) 0 0 0 0)
     (- *rec-pos* 1)))

(defmacro x86-patch-rel8 (patch)
  `(setf (aref *rec-code* ,patch) (- *rec-pos* (+ ,patch 1))))

(defmacro x86-call-save (nargs a0 a1 a2 a3 a4)
  `(rec-host-case
     :x86-64 ((x86-call-keep)
              (dotimes (j ,nargs)
                (let ((k (- ,nargs 1 j)))
                  (declare (type u8 k))
                  (rec-x86 (rec-glue :push) 0 (rec-call-arg-reg k ,a0 ,a1 ,a2 ,a3 ,a4) 0 0))))
     :i386 ((error "rec-emit-call: no native defcall lowering on IA-32 yet"))))

(defmacro x86-call-hook (nargs)
  `(rec-host-case
     :x86-64 ((when (oddp ,nargs) (rec-x86 (rec-form sub.r/m64.imm8) 0 4 0 8))
              (rec-mov 7 (rec-reg :context))
              (rec-insn-arg *rec-insn-word*)
              (rec-x86 (rec-form mov.r64.imm64) 0 0 0 *rec-call-hook*)
              (rec-bytes-address 8)
              (rec-wide-leave)
              (rec-x86 (rec-glue :call-reg) 0 0 0 0)
              (when (oddp ,nargs) (rec-x86 (rec-form add.r/m64.imm8) 0 4 0 8)))
     :i386 (nil)))

(defmacro x86-call-invoke (addr nargs)
  `(rec-host-case
     :x86-64 ((dotimes (k ,nargs)
                (rec-x86 (rec-glue :pop) 0 (rec-sysv-arg-reg k) 0 0))
              (rec-x86-at (rec-glue :load 64) 7 4 0 0)
              (rec-emit-entry-call ,addr 1)
              (x86-call-unkeep))
     :i386 (nil)))

(defmacro x86-mask-clear (exit-off exit-mask)
  `(progn
     (rec-x86-ctx-imm (rec-form test.r/m32.imm32) ,exit-off ,exit-mask)
     (rec-x86 (rec-form je.rel32) 0 0 0 0)
     *rec-pos*))

(define-rec-scalar-calls 7 6 2 0 x86-call-save nil x86-step-continues x86-mask-clear
  :ret-imm x86-ret-u32
  :insn-arg x86-insn-arg
  :fallback-call x86-fallback-call
  :fallback-patch x86-patch-rel8
  :fallback-chain t
  :call-hook x86-call-hook
  :call-invoke x86-call-invoke
  :call-chain t)

;;; ---- scheduled-frame blocks (state + base cycle register + 32-byte call-preserved scratch) ------------

(defmacro rec-sched-state-reg () 3)

(defun rec-sched-frame-begin (base-off saved)
  "emit exit epilogue (*rec-exit* = 0) and entry prologue for a scheduled-frame block: state in RBX,
   base 64-bit cycle from [state + BASE-OFF] in R12, 32-byte scratch at [rsp + 0..31], guest memory (the second
   argument, RSI) at [rsp + 32]; SAVED a bit for each other callee-saved register the block holds (its aliases,
   REC-ALIASES-SAVED), pushed after RBP, the frame kept 16-byte aligned -> entry offset"
  (declare (type u32 base-off saved) (ignorable base-off saved))
  (rec-host-case
    :x86-64 ((setq *rec-pos* 0 *rec-exit* 0)
             ;; 3 + N pushes and the frame's 40 bytes at least: N odd 40, even 48 (the entry's rsp is 8 mod 16)
             (let ((frame (if (logbitp 0 (logcount saved)) 40 48)))
               (declare (type u32 frame))
               (rec-x86 (rec-form add.r/m64.imm8) 0 4 0 frame)
               (let ((r 15))
                 (declare (type (signed-byte 32) r))
                 (loop (when (< r 0) (return))
                       (when (logbitp r saved) (rec-x86 (rec-form pop.r64) 0 r 0 0))
                       (setq r (- r 1))))
               (rec-x86 (rec-form pop.r64) 0 5 0 0)
               (rec-x86 (rec-form pop.r64) 0 12 0 0)
               (rec-x86 (rec-form pop.r64) 0 3 0 0)
               (rec-x86 (rec-form ret) 0 0 0 0)
               (let ((entry *rec-pos*))
                 (declare (type u32 entry))
                 (rec-x86 (rec-form push.r64) 0 3 0 0)
                 (rec-x86 (rec-form push.r64) 0 12 0 0)
                 (rec-x86 (rec-form push.r64) 0 5 0 0)
                 (dotimes (r 16) (when (logbitp r saved) (rec-x86 (rec-form push.r64) 0 r 0 0)))
                 (rec-x86 (rec-form sub.r/m64.imm8) 0 4 0 frame)
                 (rec-x86-at (rec-form mov.r/m64.r64) 6 4 32 0)
                 (rec-mov 3 7)
                 (rec-x86-at (rec-form mov.r64.r/m64) 12 3 base-off 0)
                 entry)))
    :i386 (0)))

(defmacro x86-sched-imm64 (r v) `(rec-x86 (rec-form mov.r64.imm64) 0 ,r 0 ,v))
(defmacro x86-sched-imm32 (r v) `(rec-x86 (rec-form mov.r32.imm32) 0 ,r 0 ,v))
(defmacro x86-sched-load (sz r base off)
  `(rec-x86-at ,(if (= sz 8) '(rec-form mov.r64.r/m64) '(rec-form mov.r32.r/m32)) ,r ,base ,off 0))
(defmacro x86-sched-store (sz r base off)
  `(rec-x86-at ,(if (= sz 8) '(rec-form mov.r/m64.r64) '(rec-form mov.r/m32.r32)) ,r ,base ,off 0))
(defmacro x86-sched-add-u32 (r imm) `(rec-x86 (rec-form add.r/m32.imm32) 0 ,r 0 ,imm))
(defmacro x86-sched-sub-u32 (dst src imm) `(rec-x86-at (rec-form lea.r64.m) ,dst ,src ,(- imm) 0))
(defmacro x86-sched-and-u32 (r mask) `(rec-x86 (rec-form and.r/m32.imm32) 0 ,r 0 ,mask))

(defun rec-sched-branch-ret-z ()
  "branch past exit when the C bool returned by the previous scheduled call is 0 -> patch"
  (rec-x86 (rec-form test.r/m8.r8) 0 0 0 0)
  (rec-x86 (rec-form je.rel32) 0 0 0 0)
  *rec-pos*)

(defun rec-sched-load-base (k)
  "accumulator = base + K"
  (declare (type u32 k) (ignorable k))
  (x86-64-only (rec-emit-m (rec-form lea.r64.m) 0 12 (rec-no-index) 1 k 0 0))
  nil)

(defun rec-sched-store-acc64 (off)
  "slot64[state + OFF] = accumulator"
  (declare (type u32 off) (ignorable off))
  (x86-64-only (rec-x86-at (rec-form mov.r/m64.r64) 0 3 off 0))
  nil)

(define-rec-sched
  :wrap x86-64-only :state-reg 3 :stack-reg 4 :mem-at 32 :acc 0 :tmp 1 :arg0 7 :arg1 6 :arg2 2
  :imm64 x86-sched-imm64 :imm32 x86-sched-imm32
  :load-mem x86-sched-load :store-mem x86-sched-store
  :add-u32 x86-sched-add-u32 :sub-u32 x86-sched-sub-u32 :and-u32 x86-sched-and-u32)

(defun rec-sched-cmp-base-gt (off k)
  "branch out when slot64[state + OFF] > base + K (unsigned) -> patch"
  (declare (type u32 off k) (ignorable off k))
  (rec-host-case
    :x86-64 ((rec-sched-load-base k)
             (rec-x86-at (rec-form cmp.r/m64.r64) 0 3 off 0)
             (rec-x86 (rec-form ja.rel32) 0 0 0 0)
             *rec-pos*)
    :i386 (0)))

(defun rec-sched-cmp-u8-ne (off imm)
  "branch out when slot8[state + OFF] != IMM -> patch"
  (declare (type u32 off) (type u8 imm) (ignorable off imm))
  (rec-host-case
    :x86-64 ((rec-x86-at (rec-form cmp.r/m8.imm8) 0 3 off imm)
             (rec-x86 (rec-form jne.rel32) 0 0 0 0)
             *rec-pos*)
    :i386 (0)))

(defun rec-sched-cmp-u32-eq (off imm)
  "branch out when slot32[state + OFF] == IMM -> patch"
  (declare (type u32 off imm) (ignorable off imm))
  (rec-host-case
    :x86-64 ((rec-x86-at (rec-form cmp.r/m32.imm32) 0 3 off imm)
             (rec-x86 (rec-form je.rel32) 0 0 0 0)
             *rec-pos*)
    :i386 (0)))

(defun rec-sched-store-u8 (off imm)
  "slot8[state + OFF] = IMM"
  (declare (type u32 off) (type u8 imm) (ignorable off imm))
  (x86-64-only (rec-x86-at (rec-form mov.r/m8.imm8) 0 3 off imm))
  nil)

(defun rec-sched-store-u32 (off imm)
  "slot32[state + OFF] = IMM"
  (declare (type u32 off imm) (ignorable off imm))
  (x86-64-only (rec-x86-at (rec-form mov.r/m32.imm32) 0 3 off imm))
  nil)

(defun rec-sched-add-u64 (off imm)
  "slot64[state + OFF] += IMM"
  (declare (type u32 off imm) (ignorable off imm))
  (x86-64-only (rec-x86-at (rec-form add.r/m64.imm32) 0 3 off imm))
  nil)

(defun rec-sched-ring32-store (src-off ring-off)
  "ring32[state + RING-OFF + 4 * idx] = slot32[state + SRC-OFF]"
  (declare (type u32 src-off ring-off) (ignorable src-off ring-off))
  (x86-64-only (rec-x86-at (rec-form mov.r32.r/m32) 1 3 src-off 0)
               (rec-emit-m (rec-form mov.r/m32.r32) 1 3 0 4 ring-off 0 0))
  nil)

(defun rec-sched-ring32-load (ring-off dst-off)
  "slot32[state + DST-OFF] = ring32[state + RING-OFF + 4 * idx]"
  (declare (type u32 ring-off dst-off) (ignorable ring-off dst-off))
  (x86-64-only (rec-emit-m (rec-form mov.r32.r/m32) 1 3 0 4 ring-off 0 0)
               (rec-x86-at (rec-form mov.r/m32.r32) 1 3 dst-off 0))
  nil)

(defun rec-sched-sat-sub-u8 (off imm)
  "slot8[state + OFF] = max(0, slot8[state + OFF] - IMM)"
  (declare (type u32 off imm) (ignorable off imm))
  (x86-64-only (rec-x86-at (rec-form movzx.r32.r/m8) 0 3 off 0)
               (rec-x86 (rec-form sub.r/m32.imm32) 0 0 0 imm)
               (rec-x86 (rec-form jae.rel32) 0 0 0 0)
               (let ((ok *rec-pos*))
                 (declare (type u32 ok))
                 (rec-x86 (rec-form xor.r32.r/m32) 0 0 0 0)
                 (rec-patch-rel32 ok))
               (rec-x86-at (rec-form mov.r/m8.r8) 0 3 off 0))
  nil)

;;; ---- ahead-of-time host hooks (aot.lisp) --------------------------------------------------------

(defmacro rec-x86-aot-save-int-args ()
  (if (rec-i386-p)
      nil
      `(progn
         ,@(loop for r in (abi-args (host-abi) :int) for k from 0 below 6
                 collect `(rec-x86-at (rec-form mov.r/m64.r64) ,(abi-reg-number (host-abi) r) 4 ,(* 8 k) 0)))))

(defmacro rec-x86-aot-arg-reg (k)
  (if (rec-i386-p) 0 (abi-reg-number (host-abi) (nth k (abi-args (host-abi) :int)))))

(defun rec-aot-patch-branch (w at target)
  "patch the rel32 branch word W at .text offset AT to TARGET -> low 32 bits patched, bit 32 set if out of range"
  (declare (type u64 w) (type u32 at target) (ignore w))
  (wrap 32 (- target (+ at 4))))

(defun rec-aot-emit-jump (pc kind)
  "emit an unconditional ahead-of-time jump to PC noted as KIND"
  (declare (type u64 pc) (type u8 kind) (ignorable pc kind))
  (rec-host-case
    :x86-64 ((rec-x86 (rec-form jmp.rel32) 0 0 0 0)
             (rec-aot-note pc kind))
    :i386 (nil))
  nil)

(defun rec-aot-cmp-npc-jne (pc)
  "compare stored next pc (rax) with PC and emit a skip branch if not equal -> patch pos"
  (declare (type u64 pc) (ignorable pc))
  (rec-host-case
    :x86-64 ((rec-x86 (rec-form cmp.r/m64.imm32) 0 0 0 pc)
             (rec-x86 (rec-form jne.rel32) 0 0 0 0)
             *rec-pos*)
    :i386 (0)))

(defun rec-aot-emit-branch-z (reg nz target kind)
  "branch directly to TARGET (noted as KIND) when REG /= 0 (NZ = 1) or REG = 0 (NZ = 0)"
  (declare (type u8 reg nz kind) (type u64 target) (ignorable reg nz target kind))
  (rec-host-case
    :x86-64 ((rec-x86 (rec-form test.r/m64.r64) reg reg 0 0)
             (rec-x86 (if (= nz 1) (rec-form jne.rel32) (rec-form je.rel32)) 0 0 0 0)
             (rec-aot-note target kind))
    :i386 (nil))
  nil)

(defun rec-aot-emit-branch-z-skip (reg nz)
  "emit a skip branch when REG /= 0 (NZ = 1) or REG = 0 (NZ = 0) -> patch pos"
  (declare (type u8 reg nz) (ignorable reg nz))
  (rec-host-case
    :x86-64 ((rec-x86 (rec-form test.r/m64.r64) reg reg 0 0)
             (rec-x86 (if (= nz 1) (rec-form jne.rel32) (rec-form je.rel32)) 0 0 0 0)
             *rec-pos*)
    :i386 (0)))

(defun rec-aot-emit-indirect-link (base ncode table-sym text-sym ctx-arg mem-arg)
  "emit inline dense-table tail-jump on the stored next pc (rax)"
  (declare (type u64 base ncode) (type u32 table-sym text-sym) (type u8 ctx-arg mem-arg)
           (ignorable base ncode table-sym text-sym ctx-arg mem-arg))
  (x86-64-only
    (emit-rec-aot-indirect-link ctx-arg mem-arg
      :range-check (progn
                     (rec-x86 (rec-form mov.r64.r/m64) 1 0 0 0)
                     (rec-x86 (rec-form sub.r/m64.imm32) 0 1 0 base)
                     (rec-x86 (rec-form cmp.r/m64.imm32) 0 1 0 (* 8 ncode))
                     (rec-x86 (rec-form jae.rel32) 0 0 0 0)
                     *rec-pos*)
      :load-entry-zero (progn
                         (rec-x86 (rec-form shr.r/m64.imm8) 0 1 0 3)
                         (rec-emit-m (rec-form lea.r64.m) 2 16 (rec-no-index) 1 0 0 0)
                         (rec-aot-note table-sym 4)
                         (rec-emit-m (rec-form mov.r32.r/m32) 1 2 1 4 0 0 0)
                         (rec-x86 (rec-form test.r/m32.r32) 1 1 0 0)
                         (rec-x86 (rec-form je.rel32) 0 0 0 0)
                         *rec-pos*)
      :compute-target (progn
                        (rec-emit-m (rec-form lea.r64.m) 2 16 (rec-no-index) 1 0 0 0)
                        (rec-aot-note text-sym 4)
                        (rec-emit-m (rec-form lea.r64.m) 2 2 1 1 -1 0 0))
      :jump-target (rec-x86 (rec-form jmp.r/m64) 0 2 0 0)))
  nil)

(defun rec-aot-native-call-p ()
  "true when the host supports checked native CALL/RET with depth-tracked frames in AOT code"
  (rec-host-case :x86-64 (t) :i386 (nil)))

(defun rec-aot-jump-len ()
  "byte length of an unconditional rec-aot-emit-jump on this host (5 for x86-64 jmp rel32)"
  5)

(defun rec-aot-nop-bytes (n)
  "fill *rec-code*[0..N-1] with multi-byte x86-64 NOPs for fallthrough alignment -> N"
  (declare (type u32 n))
  (let ((i 0))
    (declare (type u32 i))
    (loop while (< i n) do
      (let ((rem (- n i)))
        (declare (type u32 rem))
        (cond ((>= rem 8)
               ;; 0F 1F 84 00 00 00 00 00 (8-byte NOP)
               (setf (aref *rec-code* i) #x0F (aref *rec-code* (+ i 1)) #x1F
                     (aref *rec-code* (+ i 2)) #x84 (aref *rec-code* (+ i 3)) #x00
                     (aref *rec-code* (+ i 4)) #x00 (aref *rec-code* (+ i 5)) #x00
                     (aref *rec-code* (+ i 6)) #x00 (aref *rec-code* (+ i 7)) #x00)
               (setq i (+ i 8)))
              ((>= rem 4)
               ;; 0F 1F 40 00 (4-byte NOP)
               (setf (aref *rec-code* i) #x0F (aref *rec-code* (+ i 1)) #x1F
                     (aref *rec-code* (+ i 2)) #x40 (aref *rec-code* (+ i 3)) #x00)
               (setq i (+ i 4)))
              ((>= rem 2)
               ;; 66 90 (2-byte NOP)
               (setf (aref *rec-code* i) #x66 (aref *rec-code* (+ i 1)) #x90)
               (setq i (+ i 2)))
              (t
               (setf (aref *rec-code* i) #x90)
               (setq i (+ i 1))))))
    (setq *rec-pos* n)
    n))

(defun rec-aot-load-ind-target (g)
  "load guest GPR G into the indirect-target register (rax), from its alias if hot else from [context + off]"
  (declare (type u16 g))
  (let ((a (aref *rec-alias* g)))
    (declare (type u8 a))
    (if (/= a +no-reg+)
        (rec-mov 0 a)
        (rec-load-gpr 0 g)))
  nil)

;;; The native frames of an object's calls (aot.lisp, "the calls' native frames"). The enter stub, first in .text,
;;; is the one way in from C: cdecl (rdi the state, rsi guest memory, edx cbc_aot_table's word - 1). It pushes the
;;; callee-saved registers and leaves rsp at the run's BASE:
;;;
;;;   [base]       no pc (+aot-no-pc+), what a function that keeps its link in the state finds there
;;;   [base + 16]  the enclosing run's base and limit ([state + 0x828], [state + 0x830]), put back by the epilogue
;;;
;;; The bitcode's stack pointer, r255, is in one register all through a run (REC-AOT-SP-REG, the first alias
;;; register, r255's in every function's plan): the enter stub loads it, no call or return stores it, and the stubs
;;; that leave for the table or for C put it in the state. C may change the register: each call into C stores r255
;;; before (rec-flush-dirty; a callback runs below it) and loads it after (rec-load-hot), as every alias.
;;;
;;; A call pushes the host's return address alone. Where the frames above the base are dropped (the native stack
;;; past its limit, a longjmp) a frame is made again of two words, the return stub's address and the pc it goes to.

;; a run's native stack: to the limit the calls that test it keep to, then what those without a test take under it
;; (aot.lisp, +aot-need-max+ words and the two of the call itself)
(defconstant +aot-native-room+ 32768)
(defconstant +aot-native-free+ 8192)

(defconstant +aot-no-pc+ #x80000001 "no code word's address (they are multiples of 8), an imm32 the host sign-extends")

(defmacro rec-aot-sp-reg () "the host register that holds r255" '(aref *rec-alias-regs* 0))

(defun rec-aot-emit-unwind-pops ()
  "drop the native frames down to the run's base, put back the enclosing run's base and limit, and pop the
   callee-saved registers"
  (x86-64-only
    ;; Use rcx (preserving eax return value!)
    (rec-x86-ctx (rec-glue :load 64) 4 #x828)
    (rec-x86-at (rec-glue :load 64) 1 4 16 0)
    (rec-x86-ctx (rec-glue :store 64) 1 #x828)
    (rec-x86-at (rec-glue :load 64) 1 4 24 0)
    (rec-x86-ctx (rec-glue :store 64) 1 #x830)
    (rec-x86 (rec-form add.r/m64.imm8) 0 4 0 (+ (rec-stack-pad) 32))
    (dotimes (i *rec-npush*)
      (rec-x86 (rec-glue :pop) 0 (aref *rec-push* (- *rec-npush* 1 i)) 0 0)))
  nil)

(defun rec-aot-emit-slot-store (frame pc)
  "the return address PC into its place in the frame of FRAME bytes the callee will take: [r255 - FRAME]"
  (declare (type u32 frame) (type u64 pc) (ignorable frame pc))
  (x86-64-only
    (rec-emit-m (rec-form mov.r/m64.imm32) 0 (rec-reg :membase) (rec-aot-sp-reg) 1
                (- (the (signed-byte 32) frame)) 0 pc))
  nil)

(defun rec-aot-emit-slot-in (frame)
  "a function's way in for a caller that does not know it (C, callr, a dropped frame): the return address from
   r254 in the state into its place, [r255 - FRAME]"
  (declare (type u32 frame) (ignorable frame))
  (x86-64-only
    (rec-load-gpr 0 254)
    (rec-emit-m (rec-form mov.r/m64.r64) 0 (rec-reg :membase) (rec-aot-sp-reg) 1
                (- (the (signed-byte 32) frame)) 0 0))
  nil)

(defun rec-aot-emit-slot-load (frame)
  "rax, the return address from its place, [r255 - FRAME]"
  (declare (type u32 frame) (ignorable frame))
  (x86-64-only
    (rec-emit-m (rec-form mov.r64.r/m64) 0 (rec-reg :membase) (rec-aot-sp-reg) 1 (- (the (signed-byte 32) frame)) 0 0))
  nil)

(defun rec-aot-emit-slot-put (frame)
  "the return address in rax into its place in a frame of FRAME bytes, [r255 - FRAME]"
  (declare (type u32 frame) (ignorable frame))
  (x86-64-only
    (rec-emit-m (rec-form mov.r/m64.r64) 0 (rec-reg :membase) (rec-aot-sp-reg) 1 (- (the (signed-byte 32) frame)) 0 0))
  nil)

(defun rec-aot-emit-tail-unlink (target)
  "a tail to TARGET in a function that keeps its link in the state: r254 to rax, and the link pushed at the entry
   gone. Where the two differ the native frames are not the caller's: they are dropped, and TARGET's block, which
   returns to r254, comes next"
  (declare (type u64 target) (ignorable target))
  (x86-64-only
    (rec-load-gpr 0 254)
    (rec-x86-at (rec-form cmp.r64.r/m64) 0 4 0 0)
    (rec-x86 (rec-form je.rel32) 0 0 0 0)
    (let ((same *rec-pos*))
      (declare (type u32 same))
      (rec-mov-imm 0 target)
      (rec-aot-emit-jump 0 9)
      (rec-patch-rel32 same))
    (rec-x86 (rec-form add.r/m64.imm8) 0 4 0 8))
  nil)

(defun rec-aot-emit-tail-direct (target kind test late)
  "a jump to TARGET's code (KIND as rec-aot-emit-call-direct's), with TEST 1 after a test of the native stack's limit:
   past it the frames are dropped, and one that returns to the pc in rax is made for TARGET. LATE not 0: that pc is at
   [r255 - LATE] still"
  (declare (type u64 target) (type u8 kind test) (type u32 late) (ignorable target kind test late))
  (x86-64-only
    (when (= test 1)
      (rec-x86-ctx (rec-form cmp.r64.r/m64) 4 #x830)
      (rec-x86 (rec-form jae.rel32) 0 0 0 0)
      (let ((over *rec-pos*))
        (declare (type u32 over))
        (when (/= late 0) (rec-aot-emit-slot-load late))
        (rec-emit-m (rec-form lea.r64.m) 2 16 (rec-no-index) 1 0 0 0)
        (rec-aot-note target kind)
        (rec-aot-emit-jump 0 12)
        (rec-patch-rel32 over)))
    (rec-aot-emit-jump target kind))
  nil)

(defun rec-aot-emit-link-push ()
  "the entry of a function that keeps its link in the state: r254 pushed, for its return to compare"
  (x86-64-only (rec-x86-ctx (rec-form push.r/m64) 0 (rec-gpr-off 254)))
  nil)

(defun rec-aot-emit-limit-check (ret-pc)
  "before a call of the address in rdx: past the native stack's limit, the limit stub drops the frames and goes
   there, to come back to RET-PC through the table"
  (declare (type u64 ret-pc) (ignorable ret-pc))
  (x86-64-only
    (rec-x86-ctx (rec-form cmp.r64.r/m64) 4 #x830)
    (rec-x86 (rec-form jae.rel32) 0 0 0 0)
    (let ((over *rec-pos*))
      (declare (type u32 over))
      (rec-mov-imm 0 ret-pc)
      (rec-aot-emit-jump 0 12)
      (rec-patch-rel32 over)))
  nil)

(defun rec-aot-emit-call-direct (target ret-pc kind test)
  "a native call of TARGET's code (KIND 3 its entry for direct calls, 8 its first byte) that comes back to RET-PC
   right after it, with TEST 1 after a test of the native stack's limit"
  (declare (type u64 target ret-pc) (type u8 kind test) (ignorable target ret-pc kind test))
  (x86-64-only
    (when (= test 1)
      (rec-x86-ctx (rec-form cmp.r64.r/m64) 4 #x830)
      (rec-x86 (rec-form jae.rel32) 0 0 0 0)
      (let ((over *rec-pos*))
        (declare (type u32 over))
        (rec-mov-imm 0 ret-pc)
        (rec-emit-m (rec-form lea.r64.m) 2 16 (rec-no-index) 1 0 0 0)
        (rec-aot-note target kind)
        (rec-aot-emit-jump 0 12)
        (rec-patch-rel32 over)))
    (rec-x86 (rec-form call.rel32) 0 0 0 0)
    (rec-aot-note target kind))
  nil)

(defun rec-aot-emit-leaf-marker ()
  "emit 2-byte pure-leaf marker (nop; nop = #x9090) at the first byte of a pure-leaf x86-64 function
   that touches zero host callee-saved registers ({rbx,rbp,r12..r15}) and zero XMM registers"
  (x86-64-only
    (rec-x86 (rec-form nop) 0 0 0 0)
    (rec-x86 (rec-form nop) 0 0 0 0))
  nil)

(defun rec-aot-emit-callr-direct (base ncode table-sym text-sym ret-pc ra-hreg in-frame)
  "an indirect callr of the pc in host register RA-HREG, its host code from cbc_aot_table. IN-FRAME 1 (RET-PC is
   the frame's next block, written right after this): the caller has not stored the callee-saved r244..r251 it
   holds in {rbx,rbp,r12..r15} nor r254. [state + 0x818] and [state + 0x820] keep the last pure leaf called (its
   pc, its code past the #x9090 marker): on a hit call it, load the caller-saved aliases that live and go to
   RET-PC's inner entry (kind 5). Any other function: what was not stored is, then the call, back to RET-PC's
   block. A pc where no function starts leaves by the miss stub (kind 7), rax the pc"
  (declare (type u64 base ncode ret-pc) (type u32 table-sym text-sym) (type u8 ra-hreg in-frame)
           (ignorable base ncode table-sym text-sym ret-pc ra-hreg in-frame))
  (x86-64-only
    (let ((miss 0) (hit 0) (oob 0) (none 0) (other 0))
      (declare (type u32 miss hit oob none other))
      (when (= in-frame 1)
        (rec-x86-ctx (rec-form cmp.r64.r/m64) ra-hreg #x818)
        (rec-x86 (rec-form jne.rel32) 0 0 0 0)
        (setq miss *rec-pos* hit *rec-pos*)
        (rec-x86-ctx (rec-form call.r/m64) 0 #x820)
        (rec-aot-callr-reload-post ret-pc)
        (rec-aot-emit-jump ret-pc 5)
        (rec-patch-rel32 miss))
      (when (/= ra-hreg 0)
        (rec-x86 (rec-form mov.r64.r/m64) 0 ra-hreg 0 0))
      (rec-x86 (rec-form mov.r64.r/m64) 1 0 0 0)
      (rec-x86 (rec-form sub.r/m64.imm32) 0 1 0 base)
      (rec-x86 (rec-form cmp.r/m64.imm32) 0 1 0 (* 8 ncode))
      (rec-x86 (rec-form jae.rel32) 0 0 0 0)
      (setq oob *rec-pos*)
      (rec-x86 (rec-form shr.r/m64.imm8) 0 1 0 3)
      (rec-emit-m (rec-form lea.r64.m) 2 16 (rec-no-index) 1 0 0 0)
      (rec-aot-note table-sym 4)
      (rec-emit-m (rec-form mov.r32.r/m32) 1 2 1 4 0 0 0)
      (rec-x86 (rec-form test.r/m32.r32) 1 1 0 0)
      ;; 0: no block; below 0 (+aot-in-fn+): a block inside a function, which no call goes to
      (rec-x86 (rec-form jle.rel32) 0 0 0 0)
      (setq none *rec-pos*)
      (rec-emit-m (rec-form lea.r64.m) 2 16 (rec-no-index) 1 0 0 0)
      (rec-aot-note text-sym 4)
      (rec-emit-m (rec-form lea.r64.m) 2 2 1 1 -1 0 0)
      (if (= in-frame 1)
          (progn
            (rec-emit-m (rec-form cmp.r/m16.imm16) 0 2 (rec-no-index) 1 0 0 #x9090)
            (rec-x86 (rec-form jne.rel32) 0 0 0 0)
            (setq other *rec-pos*)
            (rec-x86 (rec-form add.r/m64.imm8) 0 2 0 2)
            (rec-x86-ctx (rec-glue :store 64) 0 #x818)
            (rec-x86-ctx (rec-glue :store 64) 2 #x820)
            (rec-emit-jmp hit))
          (progn
            (rec-x86 (rec-form jmp.rel32) 0 0 0 0)
            (setq other *rec-pos*)))
      (rec-patch-rel32 oob)
      (rec-patch-rel32 none)
      (when (= in-frame 1) (rec-aot-callr-flush-csave))
      (rec-store-u64 (rec-gpr-off 254) ret-pc)
      (rec-aot-emit-jump 0 7)
      (rec-patch-rel32 other)
      (when (= in-frame 1) (rec-aot-callr-flush-csave))
      (rec-store-u64 (rec-gpr-off 254) ret-pc)
      (rec-aot-emit-limit-check ret-pc)
      (rec-x86 (rec-glue :call-reg) 0 2 0 0)))
  nil)

(defun rec-aot-emit-ret (kept)
  "a function's return, its r254 in rax: KEPT 1 (it returns to the address it was called with), the host's RET;
   else RET where r254 is the link pushed at its entry, the slow return stub (kind 9) where it is not"
  (declare (type u8 kept) (ignorable kept))
  (x86-64-only
    (when (= kept 0)
      (rec-x86-at (rec-form cmp.r64.r/m64) 0 4 0 0)
      (rec-x86 (rec-form jne.rel32) 0 0 0 0)
      (rec-aot-note 0 9)
      (rec-x86 (rec-form add.r/m64.imm8) 0 4 0 8))
    (rec-x86 (rec-glue :return) 0 0 0 0))
  nil)

(defun rec-aot-switch-p () (rec-host-case :x86-64 (t) :i386 (nil)))

(defun rec-aot-switch-entry (v)
  "a table's entry, V for now (tools/cbcaot/switch.lisp)"
  (declare (type u32 v))
  (dotimes (j 4) (setf (aref *rec-code* *rec-pos*) (ldb (byte 8 (* 8 j)) v)) (setq *rec-pos* (+ *rec-pos* 1)))
  nil)

(defun rec-aot-emit-switch (x wide low n out)
  "a jump by the table that is written right after it: N entries of 32 bits, each a place from the table's start, the first
   for LOW, by host register X (all 64 bits of it where WIDE is 1, else 32); any other value goes to the block at OUT, 0
   where there is none"
  (declare (type u8 x wide) (type u64 low out) (type u32 n) (ignorable x wide low n out))
  (x86-64-only
    (let ((e (rec-temp)) (at (rec-temp)) (from 0))
      (declare (type u8 e at) (type u32 from))
      (if (= wide 1)
          (progn (rec-mov-imm e (wrap 64 (- low)))
                 (rec-x86 (rec-form add.r/m64.r64) x e 0 0)
                 (when (/= out 0) (rec-x86 (rec-form cmp.r/m64.imm32) 0 e 0 (- n 1))))
          (progn (rec-x86 (rec-form mov.r32.r/m32) e x 0 0)
                 (unless (= low 0) (rec-x86 (rec-form sub.r/m32.imm32) 0 e 0 low))
                 (when (/= out 0) (rec-x86 (rec-form cmp.r/m32.imm32) 0 e 0 (- n 1)))))
      (when (/= out 0)
        (rec-x86 (rec-form ja.rel32) 0 0 0 0)
        (rec-aot-note out 5))
      (rec-emit-m (rec-form lea.r64.m) at 16 (rec-no-index) 1 0 0 0)
      (setq from *rec-pos*)
      (rec-emit-m (rec-form movsxd.r64.r/m32) e at e 4 0 0 0)
      (rec-x86 (rec-form add.r/m64.r64) at e 0 0)
      (rec-x86 (rec-form jmp.r/m64) 0 e 0 0)
      (rec-patch-rel32 from)
      (rec-temp-free e +no-reg+)
      (rec-temp-free at +no-reg+)))
  nil)

(defun rec-aot-emit-jr-check (fn-lo fn-size far)
  "a jr whose pc is in rax: a block of the function past its first word by the shared table lookup, the frame as
   it is (kind 10); any other pc (a longjmp) by the stub of kind FAR, which drops the native frames"
  (declare (type u64 fn-lo fn-size) (type u8 far) (ignorable fn-lo fn-size far))
  (x86-64-only
    (rec-x86 (rec-form mov.r64.r/m64) 1 0 0 0)
    (rec-x86 (rec-form sub.r/m64.imm32) 0 1 0 (+ fn-lo 8))
    (rec-x86 (rec-form cmp.r/m64.imm32) 0 1 0 (- fn-size 8))
    (rec-x86 (rec-form jae.rel32) 0 0 0 0)
    (rec-aot-note 0 far)
    (rec-aot-emit-jump 0 10))
  nil)

(defmacro x86-aot-lookup (base ncode table-sym past odd none)
  "edx = cbc_aot_table's word of the pc in rax; the places of the jumps for a pc that has none into PAST, ODD, NONE"
  `(progn
     (rec-x86 (rec-form mov.r64.r/m64) 1 0 0 0)
     (rec-x86 (rec-form sub.r/m64.imm32) 0 1 0 ,base)
     (rec-x86 (rec-form cmp.r/m64.imm32) 0 1 0 (* 8 ,ncode))
     (rec-x86 (rec-form jae.rel32) 0 0 0 0)
     (setq ,past *rec-pos*)
     (rec-x86 (rec-form test.r/m32.imm32) 0 1 0 7)
     (rec-x86 (rec-form jne.rel32) 0 0 0 0)
     (setq ,odd *rec-pos*)
     (rec-x86 (rec-form shr.r/m64.imm8) 0 1 0 3)
     (rec-emit-m (rec-form lea.r64.m) 2 16 (rec-no-index) 1 0 0 0)
     (rec-aot-note ,table-sym 4)
     (rec-emit-m (rec-form mov.r32.r/m32) 2 2 1 4 0 0 0)
     (rec-x86 (rec-form test.r/m32.r32) 2 2 0 0)
     (rec-x86 (rec-form je.rel32) 0 0 0 0)
     (setq ,none *rec-pos*)))

(defun rec-aot-emit-indirect-stubs (base ncode table-sym text-sym save-k)
  "the object's shared stubs into *rec-code*, the enter stub first: C calls it at .text's first byte
   (host_aot_run). The others by the kind of the jumps to them (aot.lisp, rec-aot-commit)"
  (declare (type u64 base ncode) (type u32 table-sym text-sym save-k)
           (ignorable base ncode table-sym text-sym save-k))
  (rec-prologue-begin)
  (x86-64-only
    (let ((frame 0) (go 0) (enter 0) (past 0) (odd 0) (none 0) (past2 0) (odd2 0) (none2 0) (past3 0) (odd3 0) (none3 0)
          (far-in 0) (far-refuse 0))
      (declare (type u32 frame go enter past odd none past2 odd2 none2 past3 odd3 none3 far-in far-refuse))
      ;; enter: the callee-saved registers and the run's base, then GO with edx
      (dotimes (i *rec-npush*)
        (rec-x86 (rec-glue :push) 0 (aref *rec-push* i) 0 0))
      (rec-x86 (rec-form sub.r/m64.imm8) 0 4 0 (+ (rec-stack-pad) 32))
      (rec-x86-at (rec-form mov.r/m64.imm32) 0 4 0 +aot-no-pc+)
      (rec-mov (rec-reg :context) 7)
      (when (= *rec-mem-flat* 0)
        (rec-mov (rec-reg :membase) 6))
      (rec-x86-ctx (rec-glue :load 64) 0 #x828)
      (rec-x86-at (rec-glue :store 64) 0 4 16 0)
      (rec-x86-ctx (rec-glue :load 64) 0 #x830)
      (rec-x86-at (rec-glue :store 64) 0 4 24 0)
      (rec-x86-ctx (rec-glue :store 64) 4 #x828)
      (rec-emit-m (rec-form lea.r64.m) 0 4 (rec-no-index) 1 (- +aot-native-free+ +aot-native-room+) 0 0)
      (rec-x86-ctx (rec-glue :store 64) 0 #x830)
      (rec-load-gpr (rec-aot-sp-reg) 255)
      (rec-x86 (rec-form jmp.rel32) 0 0 0 0)
      (setq enter *rec-pos*)
      ;; FRAME: the code at rax run in a frame made again, the pc it goes to pushed before. A call, not a push of
      ;; the address after it and a jump: the host pairs each return with a call, and one without puts every return
      ;; after it off by one
      (setq frame *rec-pos*)
      (rec-x86 (rec-form call.r/m64) 0 0 0 0)
      ;; the frame's return comes here
      (rec-x86 (rec-glue :pop) 0 0 0 0)
      ;; slow return (kind 9): the native frames dropped, the block of the pc in rax; r254 is in the state
      (setq *rec-aot-stub-slowret* *rec-pos*)
      (rec-store-gpr 255 (rec-aot-sp-reg))
      (rec-x86-ctx (rec-glue :load 64) 4 #x828)
      (x86-aot-lookup base ncode table-sym past odd none)
      (rec-x86 (rec-form sub.r/m32.imm8) 0 2 0 1)
      ;; GO: rsp at the base, edx the table's word - 1. A function's first block gets a frame that returns to
      ;; r254; one inside a function with its return address in place, that function's frame again; any other
      ;; none, its function compares its link with [base]
      (setq go *rec-pos*)
      (rec-patch-rel32 enter)
      (rec-x86 (rec-form mov.r32.r/m32) 1 2 0 0)
      (rec-x86 (rec-form and.r/m32.imm32) 0 1 0 +aot-off-mask+)
      (rec-emit-m (rec-form lea.r64.m) 0 16 (rec-no-index) 1 0 0 0)
      (rec-aot-note text-sym 4)
      (rec-x86 (rec-form add.r/m64.r64) 1 0 0 0)
      (rec-x86 (rec-form test.r/m32.r32) 2 2 0 0)
      (rec-x86 (rec-form js.rel32) 0 0 0 0)
      (let ((inside *rec-pos*) (bare 0))
        (declare (type u32 inside bare))
        (rec-x86-ctx (rec-form push.r/m64) 0 (rec-gpr-off 254))
        (rec-emit-jmp frame)
        (rec-patch-rel32 inside)
        (rec-x86 (rec-form test.r/m32.imm32) 0 2 0 +aot-has-slot+)
        (rec-x86 (rec-form je.rel32) 0 0 0 0)
        (setq bare *rec-pos*)
        (rec-emit-m (rec-form push.r/m64) 0 (rec-reg :membase) (rec-aot-sp-reg) 1 0 0 0)
        (rec-emit-jmp frame)
        (rec-patch-rel32 bare)
        (rec-x86 (rec-form jmp.r/m64) 0 0 0 0))
      ;; far jump (kind 11): the same from a function whose r254 is not in the state: a block inside a function
      ;; (a longjmp) does not read it; a function's first block would, so that jump is an illegal word's exception
      (setq *rec-aot-stub-farjump* *rec-pos*)
      (rec-store-gpr 255 (rec-aot-sp-reg))
      (rec-x86-ctx (rec-glue :load 64) 4 #x828)
      (x86-aot-lookup base ncode table-sym past2 odd2 none2)
      (rec-x86 (rec-form jns.rel32) 0 0 0 0)
      (setq far-in *rec-pos*)
      (rec-x86 (rec-form sub.r/m32.imm8) 0 2 0 1)
      (rec-emit-jmp go)
      (rec-patch-rel32 far-in)
      (rec-x86-ctx-imm (rec-form mov.r/m8.imm8) #x810 1)
      (rec-x86 (rec-form jmp.rel32) 0 0 0 0)
      (setq far-refuse *rec-pos*)
      ;; aot_ind_jump (kind 10): a block of the same function, the native frame as it is
      (setq *rec-aot-stub-indjump* *rec-pos*)
      (x86-aot-lookup base ncode table-sym past3 odd3 none3)
      (rec-x86 (rec-form and.r/m32.imm32) 0 2 0 +aot-off-mask+)
      (rec-emit-m (rec-form lea.r64.m) 1 16 (rec-no-index) 1 0 0 0)
      (rec-aot-note text-sym 4)
      (rec-emit-m (rec-form lea.r64.m) 2 1 2 1 -1 0 0)
      (rec-x86 (rec-form jmp.r/m64) 0 2 0 0)
      ;; limit (kind 12): the native stack is at its limit: its frames dropped, one that returns to the pc in rax
      ;; made, the code at rdx run
      (setq *rec-aot-stub-limit* *rec-pos*)
      (rec-x86-ctx (rec-glue :load 64) 4 #x828)
      (rec-x86 (rec-glue :push) 0 0 0 0)
      (rec-mov 0 2)
      (rec-emit-jmp frame)
      ;; aot_indmiss (kind 7): store r255 and pc=npc=rax, eax=1, fall into shared aot_epilogue
      (rec-patch-rel32 past) (rec-patch-rel32 odd) (rec-patch-rel32 none)
      (rec-patch-rel32 past2) (rec-patch-rel32 odd2) (rec-patch-rel32 none2)
      (rec-patch-rel32 past3) (rec-patch-rel32 odd3) (rec-patch-rel32 none3)
      (rec-patch-rel32 far-refuse)
      (setq *rec-aot-stub-indmiss* *rec-pos*)
      (rec-store-gpr 255 (rec-aot-sp-reg))
      (rec-x86-ctx (rec-glue :store 64) 0 (rec-pc-off))
      (rec-x86-ctx (rec-glue :store 64) 0 (rec-npc-off))
      (rec-x86 (rec-form mov.r32.imm32) 0 0 0 1)
      ;; aot_epilogue (kind 6): unwind frame + restore callee-saved + ret
      (setq *rec-aot-stub-epilogue* *rec-pos*)
      (rec-aot-emit-unwind-pops)
      (rec-x86 (rec-glue :return) 0 0 0 0)))
  nil)

(defun rec-aot-emit-atomic (op wc rd ra rb)
  "emit locked x86-64 atomic (cas/amoadd/amoand/amoor/amoxor/amoxchg/fence) with state already flushed"
  (declare (type u8 op wc rd ra rb) (ignorable op wc rd ra rb))
  (rec-host-case
    :x86-64 (
      (if (= op #x2A)
          ;; by kind (src/isa/cbc/atomic.lisp). The full one is `lock or dword [rsp], 0`, which orders as MFENCE does in
          ;; an eighth of its time (Zen 4: 8 cycles, not 65); what lies there is written back as it is. x86-64 keeps
          ;; the order of acquire and release by itself
          (case wc
            (0 (rec-x86 (rec-form lock) 0 0 0 0)
               (rec-x86-at (rec-form or.r/m32.imm8) 0 4 0 0))
            (2 (rec-x86 (rec-form lfence) 0 0 0 0)))
          (progn
            (rec-load-gpr 2 ra)
            (cond ((= op #x24)
                   (rec-load-gpr 0 rd) (rec-load-gpr 1 rb)
                   (rec-x86 (rec-form lock) 0 0 0 0)
                   (rec-x86-mem (case wc (0 (rec-form cmpxchg.r/m8.r8)) (1 (rec-form cmpxchg.r/m16.r16))
                                  (2 (rec-form cmpxchg.r/m32.r32)) (t (rec-form cmpxchg.r/m64.r64))) 1 2 0 0))
                  ((= op #x25)
                   (rec-load-gpr 0 rb)
                   (rec-x86 (rec-form lock) 0 0 0 0)
                   (rec-x86-mem (case wc (0 (rec-form xadd.r/m8.r8)) (1 (rec-form xadd.r/m16.r16))
                                  (2 (rec-form xadd.r/m32.r32)) (t (rec-form xadd.r/m64.r64))) 0 2 0 0))
                  ((= op #x29)
                   (rec-load-gpr 0 rb)
                   (rec-x86-mem (case wc (0 (rec-form xchg.r/m8.r8)) (1 (rec-form xchg.r/m16.r16))
                                  (2 (rec-form xchg.r/m32.r32)) (t (rec-form xchg.r/m64.r64))) 0 2 0 0))
                  (t
                   (rec-load-gpr 6 rb)
                   (rec-x86-mem (case wc (0 (rec-form movzx.r32.r/m8)) (1 (rec-form movzx.r32.r/m16))
                                  (2 (rec-form mov.r32.r/m32)) (t (rec-form mov.r64.r/m64))) 0 2 0 0)
                   (let ((again *rec-pos*))
                     (declare (type u32 again))
                     (rec-x86 (rec-form mov.r64.r/m64) 1 0 0 0)
                     (rec-x86 (case op (#x26 (rec-form and.r/m64.r64)) (#x27 (rec-form or.r/m64.r64))
                                (t (rec-form xor.r/m64.r64)))
                              6 1 0 0)
                     (rec-x86 (rec-form lock) 0 0 0 0)
                     (rec-x86-mem (case wc (0 (rec-form cmpxchg.r/m8.r8)) (1 (rec-form cmpxchg.r/m16.r16))
                                    (2 (rec-form cmpxchg.r/m32.r32)) (t (rec-form cmpxchg.r/m64.r64))) 1 2 0 0)
                     (rec-x86 (rec-form jne.rel8) 0 0 0 0)
                     (setf (aref *rec-code* (- *rec-pos* 1)) (ldb (byte 8 0) (- again *rec-pos*))))))
            (case wc
              (0 (rec-x86 (rec-form movzx.r32.r/m8) 0 0 0 0))
              (1 (rec-x86 (rec-form movzx.r32.r/m16) 0 0 0 0))
              (2 (rec-x86 (rec-form mov.r32.r/m32) 0 0 0 0)))
            (rec-store-gpr rd 0))))
    :i386 (nil))
  nil)

(defun rec-aot-hcall-save ()
  "before a call into C: rsp down to 16-byte alignment, its old value found at [rsp + 8] either way (pushed twice),
   then the memory and state registers. A native call ahead of time takes 8 bytes, so rsp is 0 or 8 mod 16"
  (rec-host-case
    :x86-64 ((rec-x86 (rec-form push.r64) 0 4 0 0)
             (rec-x86-at (rec-form push.r/m64) 0 4 0 0)
             (rec-x86 (rec-form and.r/m64.imm8) 0 4 0 #xFFFFFFFFFFFFFFF0)
             (rec-x86 (rec-form push.r64) 0 (rec-reg :membase) 0 0)
             (rec-x86 (rec-form push.r64) 0 (rec-reg :context) 0 0))
    :i386 (nil))
  nil)

(defun rec-aot-hcall-restore ()
  (rec-host-case
    :x86-64 ((rec-x86 (rec-form pop.r64) 0 (rec-reg :context) 0 0)
             (rec-x86 (rec-form pop.r64) 0 (rec-reg :membase) 0 0)
             (rec-x86-at (rec-glue :load 64) 4 4 8 0))
    :i386 (nil))
  nil)

(defun rec-aot-stack-args (mask count)
  "Push spilled scalar arguments right to left, with any alignment padding above the last argument."
  (declare (type u32 mask count) (ignorable mask count))
  (rec-host-case
    :x86-64 ((when (oddp count) (rec-x86 (rec-form sub.r/m64.imm8) 0 4 0 8))
             (loop for g from 11 downto 0 do
               (when (logbitp g mask)
                 (rec-load-gpr 0 g)
                 (rec-x86 (rec-form push.r64) 0 0 0 0))))
    :i386 (nil))
  nil)

(defun rec-aot-drop-args (count)
  (declare (type u32 count) (ignorable count))
  (rec-host-case
    :x86-64 ((when (> count 0) (rec-x86 (rec-form add.r/m64.imm8) 0 4 0 (* 16 (ash (+ count 1) -1)))))
    :i386 (nil))
  nil)

(defun rec-aot-hcall-fp-arg (double v g)
  "load float (DOUBLE 0) or double (DOUBLE 1) argument V from guest register G's slot"
  (declare (type u8 double v) (type u16 g) (ignorable double v g))
  (rec-host-case
    :x86-64 ((if (= double 1)
                 (rec-x86-ctx (rec-form movq.xmm.xmm/m64) v (rec-gpr-off g))
                 (rec-x86-ctx (rec-form movd.xmm.r/m32) v (rec-gpr-off g))))
    :i386 (nil))
  nil)

(defun rec-aot-hcall-ret-fp (double g)
  "store float (DOUBLE 0) or double (DOUBLE 1) return value into guest register G"
  (declare (type u8 double) (type u16 g) (ignorable double g))
  (rec-host-case
    :x86-64 ((if (= double 1)
                 (rec-x86-ctx (rec-form movq.xmm/m64.xmm) 0 (rec-gpr-off g))
                 (progn (rec-x86 (rec-form movd.r/m32.xmm) 0 0 0 0)
                        (rec-store-gpr g 0))))
    :i386 (nil))
  nil)

(defun rec-aot-extend-ret (kind)
  "extend narrow integer return in rax to 64 bits: KIND 0=s8 1=u8 2=s16 3=u16 4=s32 5=u32"
  (declare (type u8 kind) (ignorable kind))
  (rec-host-case
    :x86-64 ((case kind
               (0 (rec-x86 (rec-form movsx.r64.r/m8) 0 0 0 0))
               (1 (rec-x86 (rec-form movzx.r32.r/m8) 0 0 0 0))
               (2 (rec-x86 (rec-form movsx.r64.r/m16) 0 0 0 0))
               (3 (rec-x86 (rec-form movzx.r32.r/m16) 0 0 0 0))
               (4 (rec-x86 (rec-form movsxd.r64.r/m32) 0 0 0 0))
               (5 (rec-x86 (rec-form mov.r32.r/m32) 0 0 0 0))))
    :i386 (nil))
  nil)

(defun rec-aot-emit-thunk ()
  "emit the x86-64 C-to-CBC thunk into *rec-code* (saves ABI integer + double args, calls cbc_aot_call)"
  (setq *rec-pos* 0 *rec-aot-nrel* 0)
  (rec-host-case
    :x86-64 (
      (rec-x86 (rec-form sub.r/m64.imm8) 0 4 0 120)
      (rec-x86-aot-save-int-args)
      (dotimes (k 8)
        (rec-x86-at (rec-form movsd.xmm/m64.xmm) k 4 (+ 48 (* 8 k)) 0))
      (rec-emit-m (rec-form lea.r64.m) (rec-x86-aot-arg-reg 0) 16 (rec-no-index) 1 0 0 0)
      (rec-aot-note 0 4)
      (rec-x86 (rec-form mov.r64.r/m64) (rec-x86-aot-arg-reg 1) 4 0 0)
      (rec-x86 (rec-form call.rel32) 0 0 0 0)
      (rec-aot-note 0 0)
      (rec-x86 (rec-form movq.xmm.r/m64) 0 0 0 0)
      (rec-x86 (rec-form add.r/m64.imm8) 0 4 0 120)
      (rec-x86 (rec-form ret) 0 0 0 0))
    :i386 (nil))
  nil)

;;; ---- a guest's declared space: space.lisp's hooks, the host's forms of DEFINE-REC-SPACE's expansion -------
;;;
;;; The access is the form with the r/m [context + the space + addr] (the wide space's [membase + addr], x86-64
;;; only). A store's write hook is, on x86-64, the System V call (membase and context pushed around it, one call
;;; helper shared by a block's cold stubs); on IA-32 the cdecl call (context is callee-saved EBP, a 4-byte pad
;;; keeps ESP 16-aligned across the 3 pushed arguments), with no cold stubs.

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun rec-space-x86-store-pc (pc-bits off val)
    "the store of the pc VAL into the state at OFF, a PC-BITS wide pc"
    (if (<= pc-bits 32)
        `(rec-x86-ctx-imm (rec-form mov.r/m32.imm32) ,off (wrap 32 ,val))
        `(rec-store-u64 ,off ,val)))

  (defun rec-space-access-forms (state slot)
    "the access to the space of STATE held at SLOT"
    `(defun rec-x86-space (form reg addr vvvv imm disp &optional (scale 1))
       "form FORM with the memory operand [context + the space + ADDR + DISP] (DISP 0, SCALE 1: no tile of a
        space narrower than 64 bits has another)"
       (declare (type u32 form) (type u8 reg addr vvvv scale) (type u64 imm) (type (signed-byte 64) disp))
       (rec-emit-m form reg (rec-reg :context) addr scale (+ (slot-offset ,state ,slot) disp) vvvv imm)
       nil))

  (defun rec-space-wide-access-forms (bits)
    "the access to the wide space, of BITS address bits"
    (declare (ignore bits))
    '(defun rec-x86-space (form reg addr vvvv imm disp &optional (scale 1))
       "form FORM with the memory operand [membase + ADDR * SCALE + DISP]: the wide space's byte at the address
        in register ADDR (or none, REC-NO-INDEX), which the plan masked to the space's bits, scaled and
        plus a 32-bit displacement in a 64-bit space (isel's (:smem name :disp), :abs and :index)"
       (declare (type u32 form) (type u8 reg addr vvvv scale) (type u64 imm) (type (signed-byte 64) disp))
       (rec-host-case
         :x86-64 ((rec-emit-m form reg (rec-reg :membase) addr scale disp vvvv imm))
         :i386 ((error "rec-x86-space: no base of the wide space on IA-32 (host-code-run-wide is x86-64's)")))
       nil))

  (defun rec-space-x86-direct-call (reg-expr bytes-expr)
    "SysV x86-64 direct call to rec-space-wrote(context, REG-EXPR, BYTES-EXPR), preserving membase and context"
    `((rec-x86 (rec-glue :push) 0 (rec-reg :membase) 0 0)
      (rec-x86 (rec-glue :push) 0 (rec-reg :context) 0 0)
      (rec-mov 6 ,reg-expr)
      (rec-mov 7 (rec-reg :context))
      (rec-x86 (rec-form mov.r32.imm32) 0 2 0 ,bytes-expr)
      (rec-x86 (rec-form mov.r64.imm64) 0 0 0 (entry-address rec-space-wrote))
      (rec-bytes-address 8)
      (rec-wide-leave)
      (rec-x86 (rec-glue :call-reg) 0 0 0 0)
      (rec-x86 (rec-glue :pop) 0 (rec-reg :context) 0 0)
      (rec-x86 (rec-glue :pop) 0 (rec-reg :membase) 0 0)))

  (defun rec-space-cold-prelude-forms ()
    "shared call helper emitted once before multi-store cold stubs on x86-64"
    (when (eq (rec-host-key) :x86-64)
      '((when (> n 1)
          ;; esi = addr, edx = bytes -> al = C bool
          (rec-x86 (rec-glue :push) 0 (rec-reg :membase) 0 0)
          (rec-x86 (rec-glue :push) 0 (rec-reg :context) 0 0)
          (rec-x86 (rec-form sub.r/m64.imm8) 0 4 0 8)
          (rec-mov 7 (rec-reg :context))
          (rec-x86 (rec-form mov.r64.imm64) 0 0 0 (entry-address rec-space-wrote))
          (rec-bytes-address 8)
          (rec-wide-leave)
          (rec-x86 (rec-glue :call-reg) 0 0 0 0)
          (rec-x86 (rec-form add.r/m64.imm8) 0 4 0 8)
          (rec-x86 (rec-glue :pop) 0 (rec-reg :context) 0 0)
          (rec-x86 (rec-glue :pop) 0 (rec-reg :membase) 0 0)
          (rec-x86 (rec-glue :return) 0 0 0 0)))))

  (defun rec-space-cold-stub-forms (pc-bits)
    "one out-of-line cold stub's call and exit on x86-64"
    `((if (> n 1)
          (progn
            (rec-mov 6 (aref *rec-scold-reg* k))
            (rec-x86 (rec-form mov.r32.imm32) 0 2 0 (aref *rec-scold-bytes* k))
            (rec-x86 (rec-form call.rel32) 0 0 0 0)
            (let ((d (wrap 32 (- helper *rec-pos*))))
              (declare (type u32 d))
              (dotimes (b 4) (setf (aref *rec-code* (+ (- *rec-pos* 4) b)) (ldb (byte 8 (* 8 b)) d)))))
          (progn ,@(rec-space-x86-direct-call '(aref *rec-scold-reg* k) '(aref *rec-scold-bytes* k))))
      (rec-x86 (rec-form test.r/m8.r8) 0 0 0 0)
      (rec-x86 (rec-form jne.rel32) 0 0 0 0)
      (let ((leave *rec-pos*))
        (declare (type u32 leave))
        (rec-load-hot)
        (rec-fp-after-c-to (aref *rec-scold-fp* k))
        (rec-emit-jmp (aref *rec-scold-ret* k))
        (rec-patch-rel32 leave))
      ,(rec-space-x86-store-pc pc-bits '(rec-pc-off) '(aref *rec-scold-next* k))
      ,(rec-space-x86-store-pc pc-bits '(rec-npc-off) '(aref *rec-scold-next* k))
      (rec-exit-with (+ (aref *rec-scold-idx* k) 1))))

  (defun rec-space-x86-inline-filter-forms (state inline branch-form)
    "emit STATE's aligned 64-bit :write-filter inline on x86-64 from *rec-store-reg*, preserving
     *rec-store-reg* and using two unaliased caller-saved scratch registers without perturbing
     *rec-ntemp*: mov t1_32, addr_32; shr t1_32, shift; xor t2_32, t2_32; bts t2, t1;
     or [ctx + written], t2; test [ctx + pages], t2; BRANCH-FORM"
    (let ((pages (getf inline :pages))
          (written (getf inline :written))
          (shift (getf inline :page-shift)))
      `((let ((t1 255) (t2 255))
          (declare (type u8 t1 t2))
          (dotimes (i +rec-nscratch+)
            (let ((r (aref *rec-scratch* i)))
              (declare (type u8 r))
              (when (and (not (logbitp i *rec-alias-scratch*)) (/= r *rec-store-reg*))
                (cond ((= t1 255) (setq t1 r))
                      ((= t2 255) (setq t2 r))))))
          (rec-x86 (rec-form mov.r32.r/m32) t1 *rec-store-reg* 0 0)
          (rec-x86 (rec-form shr.r/m32.imm8) 0 t1 0 ,shift)
          (rec-x86 (rec-form xor.r/m32.r32) t2 t2 0 0)
          (rec-x86 (rec-form bts.r/m64.r64) t1 t2 0 0)
          (rec-x86-ctx (rec-form or.r/m64.r64) t2 (slot-offset ,state ,written))
          (rec-x86-ctx (rec-form test.r/m64.r64) t2 (slot-offset ,state ,pages))
          (rec-x86 (rec-form ,branch-form) 0 0 0 0)))))

  (defun rec-space-queue-test-forms (state wanted &optional inline)
    "the test of the filter that branches to a cold stub when a code page was written (x86-64),
     or nil (IA-32 queues none)"
    (cond ((and (eq (rec-host-key) :x86-64) inline)
           (rec-space-x86-inline-filter-forms state inline 'jne.rel32))
          ((eq (rec-host-key) :x86-64)
           `((rec-x86-ctx-imm (rec-form cmp.r/m64.imm8) (slot-offset ,state ,wanted) 0)
             (rec-x86 (rec-form jne.rel32) 0 0 0 0)))
          (t nil)))

  (defun rec-space-skip-test-forms (state wanted wanted-bits &optional inline)
    "the test of the filter that jumps past the call when no code page was written, its jump's end in SKIP"
    (cond ((and (eq (rec-host-key) :x86-64) inline)
           `(,@(rec-space-x86-inline-filter-forms state inline 'je.rel32)
             (setq skip *rec-pos*)))
          ((eq (rec-host-key) :x86-64)
           `((rec-x86-ctx-imm (rec-form cmp.r/m64.imm8) (slot-offset ,state ,wanted) 0)
             (rec-x86 (rec-form je.rel32) 0 0 0 0)
             (setq skip *rec-pos*)))
          ((<= wanted-bits 32)
           `((rec-x86-ctx-imm (rec-form cmp.r/m32.imm8) (slot-offset ,state ,wanted) 0)
             (rec-x86 (rec-form je.rel32) 0 0 0 0)
             (setq skip *rec-pos*)))
          (t
           `((rec-x86-ctx-imm (rec-form cmp.r/m32.imm8) (slot-offset ,state ,wanted) 0)
             (rec-x86 (rec-form jne.rel32) 0 0 0 0)
             (let ((hi-nz *rec-pos*))
               (rec-x86-ctx-imm (rec-form cmp.r/m32.imm8) (+ (slot-offset ,state ,wanted) 4) 0)
               (rec-x86 (rec-form je.rel32) 0 0 0 0)
               (setq skip *rec-pos*)
               (rec-patch-rel32 hi-nz))))))

  (defun rec-space-call-forms (next pc-bits)
    "the call of the write hook with the state, the address and the bytes, and its true result leaving the block
     with the instruction counted and pc = npc = NEXT"
    `(,@(if (eq (rec-host-key) :x86-64)
            (rec-space-x86-direct-call '*rec-store-reg* '*rec-store-bytes*)
            ;; cdecl: three 4-byte arguments above rec-i386-call-pad's padding
            `((rec-x86 (rec-form sub.r/m32.imm8) 0 4 0 (rec-i386-call-pad 12))
              (rec-x86 (rec-form push.imm32) 0 0 0 *rec-store-bytes*)
              (rec-x86 (rec-glue :push) 0 *rec-store-reg* 0 0)
              (rec-x86 (rec-glue :push) 0 (rec-reg :context) 0 0)
              (rec-x86 (rec-form mov.r32.imm32) 0 0 0 (wrap 32 (entry-address rec-space-wrote)))
              (rec-bytes-address 4)
              (rec-i386-call-check)
              (rec-x86 (rec-glue :call-reg) 0 0 0 0)
              (rec-x86 (rec-form add.r/m32.imm8) 0 4 0 (+ 12 (rec-i386-call-pad 12)))))
      (let ((patch (x86-step-continues)))
        ,(rec-space-x86-store-pc pc-bits '(rec-pc-off) next)
        ,(rec-space-x86-store-pc pc-bits '(rec-npc-off) next)
        (rec-exit-with (+ *rec-insn-index* 1))
        (x86-patch-rel8 patch)))))

;;; ---- 128-bit vector and pool layer: vec.lisp's hooks for x86-64 and IA-32 ----------------------------------
;;;
;;; XMM move tiers (EVEX / VEX / SSE), context transfers, register copies, RIP-relative literal pool padding and
;;; disp32 fixups, 64-bit spill slot transfers, plus x86-only opmask (k1..k7), EVEX-bounce (rec-vlow), :join
;;; (rec-vjoin-in/out), and direct memory-operand pool/spill helpers (rec-x86-pool, rec-x86-spill).

(defmacro rec-vform (name)
  "the index of the x86-64 vector form NAME; on IA-32 0: its map has no XMM
   register, so no vector alias or temporary exists and no plan holds a
   128-bit value, and the code that would write the form never runs"
  (if (rec-i386-p)
      (progn name 0)
      `(x86-form-index ',name)))

(defparameter *rec-vmove-forms*
  ;; unmasked, VMOVDQU64 loads the same 128 bits as VMOVDQU32, whose load form
  ;; the generated AVX-512 table lacks
  '((:evex (:load . vmovdqu64.xmm.xmm/m128) (:store . vmovdqu32.xmm/m128.xmm) (:mov . vmovdqa32.xmm.xmm/m128))
    (:vex (:load . vmovdqu.xmm.xmm/m128) (:store . vmovdqu.xmm/m128.xmm) (:mov . vmovdqa.xmm.xmm/m128))
    (:sse (:load . movdqu.xmm.xmm/m128) (:store . movdqu.xmm/m128.xmm) (:mov . movdqa.xmm.xmm/m128)))
  "the x86-64 128-bit move forms, best first: EVEX (reaches xmm16..xmm31),
   VEX, legacy SSE; a build takes the first tier whose forms its CPU runs")

(defparameter *rec-wide-move-forms*
  '((:load . vmovdqu.ymm.ymm/m256) (:store . vmovdqu.ymm/m256.ymm) (:mov . vmovdqa.ymm.ymm/m256))
  "the same of a :v256 value, which is only ever in a scratch register, below ymm16")

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun rec-x86-build-features ()
    "the *REC-HOST-FEATURES* of the build's CPU (model HOST): a feature of *REC-X86-FEATURE-BITS* it lacks is off, so
     that a form found by its name (X86-FORM-NAMED finds one the CPU cannot run too) is refused like a plan's; an
     optional feature with no bit stays on, its forms being the plans' own choice (X86-FORM-HOST-P)"
    (let ((m (1- (ash 1 64))))
      (loop for kw in *rec-x86-feature-bits* for b from 0
            unless (isa.x86:model-has-all 'isa.x86::host (list kw)) do (setq m (logandc2 m (ash 1 b))))
      m))

  (defun rec-x86-form-feature-mask (form-or-name)
    "runtime *REC-HOST-FEATURES* bitmask required by x86-64 FORM-OR-NAME (derived from its :cpuid metadata)"
    (if (rec-i386-p)
        0
        (let* ((f (if (isa.x86:x86-form-p form-or-name)
                      form-or-name
                      (isa.x86::x86-form-named form-or-name)))
               (m 0))
          (when f
            (dolist (kw (isa.x86:x86f-cpuid f))
              (let ((b (rec-x86-feature-bit kw)))
                (when b (setq m (logior m (ash 1 b)))))))
          m)))

  (defun rec-vmove-form-name (kind &optional (value :v128))
    "the name of the x86-64 move form for KIND (:load, :store, or :mov) of a value of the kind VALUE on the
     build's host: of the first tier of *REC-VMOVE-FORMS* whose forms the build loaded (a build without
     avx512vl.lisp has no EVEX moves) and its CPU runs, each form's own :cpuid features (X86-FORM-HOST-P)"
    (when (eq value :v256) (return-from rec-vmove-form-name (cdr (assoc kind *rec-wide-move-forms*))))
    (let* ((tier (find-if (lambda (row)
                            (every (lambda (k) (let ((f (isa.x86::x86-form-named (cdr k))))
                                                 (and f (isa.x86::x86-form-host-p f))))
                                   (cdr row)))
                          *rec-vmove-forms*))
           (name (cdr (assoc kind (cdr tier)))))
      (unless tier (error "rec-vmove-form: the build CPU runs none of *REC-VMOVE-FORMS*' tiers"))
      (unless name (error "rec-vmove-form: ~S is not :load, :store or :mov" kind))
      name))

  (defun rec-vec-host-tables ()
    "the x86 vector register split: (values scratch-list extra-alias-list) from the installed regmaps"
    (let* ((scratch (mapcar #'host-reg-number (regmap-opt :vec-scratch)))
           (aliases (remove-duplicates
                     (loop for m in *rec-regmaps*
                           append (mapcar #'host-reg-number (cdr (assoc :vec-alias (cdr m)))))
                     :from-end t))
           (aliases (remove-if (lambda (r) (member r scratch)) aliases)))
      (values scratch aliases)))

  (defun rec-vec-pool-insn-loads ()
    "the reads of the 128-bit pool one guest instruction's code may hold on x86-64"
    256)

  (defun rec-vec-prefer-extra-p ()
    "prefer low XMM scratch left free by the scratch peak before EVEX-only xmm16..xmm31 so VEX/SSE forms avoid
     rec-vlow bounces and shorter encodings apply"
    nil)

  (defun rec-vec-host-extra-forms ()
    "x86-specific vector, opmask, :join and pool helpers expanded inside vec.lisp after its state and rec-vtemp"
    '((defun rec-vlow (r)
        "if XMM register R is 16-31 (EVEX-only), copy it into a fresh < 16 XMM temporary;
         otherwise return R unchanged"
        (declare (type u8 r))
        (if (< r 16)
            r
            (let ((low (rec-vtemp)))
              (rec-vmov low r)
              low)))

      (defun rec-kpin (r)
        (declare (type u8 r))
        (when (< r 8) (setq *rec-kpinned* (logior *rec-kpinned* (ash 1 r))))
        nil)

      (defun rec-kunpin (r)
        (declare (type u8 r))
        (when (< r 8) (setq *rec-kpinned* (logand *rec-kpinned* (lognot (ash 1 r)))))
        nil)

      (defun rec-kpinned-p (r)
        (declare (type u8 r))
        (and (< r 8) (logbitp r *rec-kpinned*)))

      (defun rec-ktemp ()
        "an opmask temporary k1..k7 for the current guest instruction"
        (let ((i 1))
          (declare (type u8 i))
          (loop (when (or (logbitp i *rec-kfree*) (>= i 8)) (return)) (setq i (+ i 1)))
          (when (>= i 8) (rec-scratch-exhausted 2) (setq i 1))
          (setq *rec-kfree* (logand *rec-kfree* (lognot (ash 1 i))))
          i))

      (defun rec-ktemp-free (r keep)
        (declare (type u8 r keep))
        (when (and (> r 0) (< r 8) (/= r keep) (not (rec-kpinned-p r)))
          (setq *rec-kfree* (logior *rec-kfree* (ash 1 r))))
        nil)

      (defun rec-kdest (want rwin o1 o2)
        (declare (type u8 want rwin o1 o2))
        (let ((r (cond ((and (/= want +no-reg+)
                             (or (= rwin +no-reg+) (= rwin want) (and (/= o1 want) (/= o2 want))))
                        want)
                       ((and (/= rwin +no-reg+) (not (rec-kpinned-p rwin)) (/= rwin o1) (/= rwin o2)) rwin)
                       (t (rec-ktemp)))))
          (when (and (/= rwin +no-reg+) (/= r rwin))
            (rec-x86 (rec-vform kmovw.k.k/m16) r rwin 0 0))
          r))

      (defun rec-vjoin-in (g off)
        "an XMM temporary holding the 128-bit register whose low 64 bits are guest GPR G and high 64 the state at OFF"
        (declare (type u16 g) (type u32 off))
        (let ((r (rec-vtemp)) (a (aref *rec-alias* g)))
          (declare (type u8 r a))
          (if (/= a +no-reg+)
              (rec-x86 (rec-vform vmovq.xmm.r64/m64) r a 0 0)
              (rec-x86-ctx (rec-vform vmovq.xmm.r64/m64) r (rec-gpr-off g)))
          (rec-emit-m (rec-vform vpinsrq.xmm.xmm.r/m64.imm8) r (rec-reg :context) (rec-no-index) 1 off r 1)
          r))

      (defun rec-x86-pool (form reg hi lo vvvv imm imm-bytes)
        "form FORM (with optional trailing immediate IMM of IMM-BYTES bytes) whose memory operand is
         the 128-bit constant HI:LO in the block's 16-aligned pool: [rip + d]"
        (declare (type u32 form) (type u8 reg vvvv imm-bytes) (type u64 hi lo imm))
        ;; IA-32 has no rip-relative operand, and no plan of its reads the pool (rec-vform)
        (rec-host-case
          :x86-64 ((rec-emit-m form reg 16 (rec-no-index) 1 0 vvvv imm)))
        (rec-pool-read hi lo imm-bytes))

      ;; a value of 256 bits (gen.lisp, KIND-CLASS): in a scratch register for as long as its instruction's plans
      ;; run, in two slots of the spill area, and its constants (both halves the same) in two entries of the pool

      (defun rec-x86-pool-wide (form reg hi lo vvvv imm imm-bytes)
        "as REC-X86-POOL, the memory operand 256 bits: the constant HI:LO twice, two entries one after the other"
        (declare (type u32 form) (type u8 reg vvvv imm-bytes) (type u64 hi lo imm))
        (rec-host-case
          :x86-64 ((setq *rec-pos* (x86-emit-mem *rec-code* *rec-pos* form reg 16 16 1 0 vvvv imm))))
        (rec-pool-read-twice hi lo imm-bytes))

      (defun rec-wide-const-in (hi lo)
        "a temporary whose two halves are the constant HI:LO"
        (declare (type u64 hi lo))
        (let ((r (rec-vtemp)))
          (declare (type u8 r))
          (rec-x86-pool-wide (rec-vform vmovdqu.ymm.ymm/m256) r hi lo 0 0 0)
          r))

      (defun rec-wide-dest (want rwin o1 o2)
        "as REC-VDEST: where a form RWIN's value is tied to writes over it, the copy is of all 256 bits"
        (declare (type u8 want rwin o1 o2) (ignore want))
        (let ((r (if (and (/= rwin +no-reg+) (rec-vtemp-p rwin) (not (rec-vpinned-p rwin)) (/= rwin o1) (/= rwin o2))
                     rwin
                     (rec-vtemp))))
          (declare (type u8 r))
          (when (and (/= rwin +no-reg+) (/= r rwin))
            (rec-x86 (rec-vform vmovdqa.ymm.ymm/m256) r rwin 0 0))
          r))

      (defun rec-wide-spill-out (slot r)
        "spill slots SLOT and SLOT + 1 = the 256 bits of vector register R"
        (declare (type u32 slot) (type u8 r))
        (rec-x86-ctx (rec-vform vmovdqu.ymm/m256.ymm) r (rec-spill-off slot))
        nil)

      (defun rec-wide-spill-in (slot)
        "a temporary loaded with spill slots SLOT and SLOT + 1"
        (declare (type u32 slot))
        (let ((r (rec-vtemp)))
          (declare (type u8 r))
          (rec-x86-ctx (rec-vform vmovdqu.ymm.ymm/m256) r (rec-spill-off slot))
          r))

      (defun rec-vconst-cheap-p (hi lo)
        "true on x86: a 128-bit constant loads in one RIP-relative memory operand, so reserving a
         volatile XMM alias buys nothing and forces reloads after bare C calls"
        (declare (type u64 hi lo) (ignore hi lo))
        t)

      (defun rec-vconst-emit (r hi lo)
        "emit the RIP-relative pool load of 128-bit constant HI:LO into XMM register R"
        (declare (type u8 r) (type u64 hi lo))
        (rec-x86-pool (rec-vmove-form :load) r hi lo 0 0 0))

      (defun rec-x86-spill (form reg slot vvvv imm)
        "form FORM (with optional immediate IMM) with the memory operand spill slot SLOT,
         where a pool value lies once REC-SPILL-CONST copied it"
        (declare (type u32 form slot) (type u8 reg vvvv) (type u64 imm))
        (rec-emit-m form reg (rec-reg :context) (rec-no-index) 1 (rec-spill-off slot) vvvv imm)
        nil)

      (defun rec-fp-mode-load (word)
        "load MXCSR from the 32-bit control word WORD in the literal pool: fixed 7 bytes (LDMXCSR [rip+disp32])
         on x86-64; no-op on IA-32"
        (declare (type u32 word) (ignorable word))
        (rec-host-case
          :x86-64 ((rec-x86-pool (rec-form ldmxcsr.m32) 0 0 word 0 0 0))
          :i386 (nil))
        nil)

      (defun rec-vtrap-check (r)
        "test 128-bit vector trap condition in XMM register R (each lane all-0s or all-1s): jump to the slow
         path where any lane is nonzero -> where the JNE rel32 ends"
        (declare (type u8 r) (ignorable r))
        (rec-host-case
          :x86-64 ((let ((low r) (bounced 0))
                     (declare (type u8 low bounced))
                     (when (>= r 16)
                       (setq low (rec-vtemp) bounced 1)
                       (rec-vmov low r))
                     (cond ((rec-x86-has-feature-p :avx)
                            (rec-x86 (rec-form vptest.xmm.xmm/m128) low low 0 0))
                           ((rec-x86-has-feature-p :sse4-1)
                            (rec-x86 (rec-form ptest.xmm.xmm/m128) low low 0 0))
                           (t
                            (let ((t1 (rec-temp)))
                              (declare (type u8 t1))
                              (rec-x86 (rec-form pmovmskb.reg.xmm) t1 low 0 0)
                              (rec-x86 (rec-form test.r/m32.r32) t1 t1 0 0)
                              (rec-temp-free t1 +no-reg+))))
                     (when (= bounced 1) (rec-vtemp-free low 255))
                     (rec-x86 (rec-form jne.rel32) 0 0 0 0)
                     *rec-pos*))
          :i386 (0))))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun rec-host-fp-reset-word ()
    "the host's reset FP control register value (MXCSR 1F80h on x86-64, 0 on IA-32)"
    (if (rec-i386-p) 0 #x1F80))
  (defun rec-host-fp-mode-entry-bytes ()
    "exact byte count emitted by REC-FP-MODE-LOAD at C entry on x86-64 (7 bytes: LDMXCSR [rip+disp32])"
    (if (rec-i386-p) 0 7)))

;; what emitted code may use unless told otherwise (the initial value in the C): what the CPU of the build has
(eval-when (:compile-toplevel :load-toplevel :execute)
  (unless (rec-i386-p) (setq *rec-host-features* (rec-x86-build-features))))

(defmacro rec-x86-has-feature-p (kw)
  "runtime predicate: is optional x86-64 CPUID feature KW allowed by *REC-HOST-FEATURES*?"
  (let ((b (rec-x86-feature-bit kw)))
    (if b `(rec-host-features-allow-p ,(ash 1 b)) t)))

(defmacro rec-vmove-form (kind)
  "the index of the x86-64 128-bit move form for KIND (:load, :store, or :mov)
   on the build's host (*REC-VMOVE-FORMS*, runtime-gated by *REC-HOST-FEATURES*; 0 on IA-32)"
  (if (rec-i386-p)
      (progn kind 0)
      (let ((tiers (loop for row in *rec-vmove-forms*
                         for ok = (every (lambda (k)
                                           (let ((f (isa.x86::x86-form-named (cdr k))))
                                             (and f (isa.x86::x86-form-host-p f))))
                                         (cdr row))
                         when ok
                           collect (let* ((nm (cdr (assoc kind (cdr row))))
                                          (mask (rec-x86-form-feature-mask nm)))
                                     (cons mask nm)))))
        (unless tiers (error "rec-vmove-form: the build CPU runs none of *REC-VMOVE-FORMS*' tiers"))
        (if (= (length tiers) 1)
            `(x86-form-index ',(cdar tiers))
            `(cond ,@(loop for (mask . nm) in (butlast tiers)
                           collect `((rec-host-features-allow-p ,mask) (x86-form-index ',nm)))
                   (t (x86-form-index ',(cdr (car (last tiers))))))))))

(defun rec-vctx-load (r off)
  "load 128-bit XMM register R from [context + OFF]"
  (declare (type u8 r) (type u32 off))
  (rec-x86-ctx (rec-vmove-form :load) r off)
  nil)

(defun rec-vctx-store (r off)
  "store 128-bit XMM register R to [context + OFF]"
  (declare (type u8 r) (type u32 off))
  (rec-x86-ctx (rec-vmove-form :store) r off)
  nil)

(defun rec-vmov (dst src)
  (declare (type u8 dst src))
  (unless (= dst src)
    (rec-x86 (rec-vmove-form :mov) dst src 0 0))
  nil)

(defun rec-vlow-want (want)
  "where a form with no EVEX encoding may make the result REC-VDEST is asked to put in WANT: WANT when it
   is below xmm16, else +no-reg+ (a temporary)"
  (declare (type u8 want))
  (if (< want 16) want +no-reg+))

(defun rec-vjoin-out (g off r)
  "the 128-bit register whose low 64 bits are guest GPR G and high 64 the state at OFF = XMM register R"
  (declare (type u16 g) (type u32 off) (type u8 r))
  (let ((a (aref *rec-alias* g)))
    (declare (type u8 a))
    (if (/= a +no-reg+)
        (progn (rec-x86 (rec-vform vmovq.r64/m64.xmm) r a 0 0)
               (setq *rec-dirty* (logior *rec-dirty* (ash 1 (rec-alias-slot a)))))
        (rec-x86-ctx (rec-vform vmovq.r64/m64.xmm) r (rec-gpr-off g)))
    (rec-emit-m (rec-vform vpextrq.r64/m64.xmm.imm8) r (rec-reg :context) (rec-no-index) 1 off 0 1))
  nil)

(defun rec-pool-pad ()
  "pad *REC-CODE* with INT3 (#xCC) up to a 16-byte boundary before the block's constant pool"
  (loop
    (when (= (logand *rec-pos* 15) 0) (return))
    (setf (aref *rec-code* *rec-pos*) #xCC)
    (setq *rec-pos* (+ *rec-pos* 1)))
  nil)

(defun rec-pool-patch (at target ib)
  "patch the RIP-relative disp32 at AT (followed by IB immediate bytes) to point to TARGET"
  (declare (type u32 at target ib))
  (let ((d (wrap 32 (- target (+ at 4 ib)))))
    (declare (type u32 d))
    (dotimes (b 4)
      (setf (aref *rec-code* (+ at b)) (ldb (byte 8 (* 8 b)) d))))
  nil)
