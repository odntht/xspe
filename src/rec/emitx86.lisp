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
          (let* ((w (if (rec-i386-p) 32 64))
                 (host (isel::isel-host (if (rec-i386-p) :i386 :x86))))
            (setf (gethash key *rec-glue-forms*)
                  (case (second (assoc goal isel:*glue-goals*))
                    ;; a jump, a call, a return, a push or a pop: the form whose effects are the goal's
                    ;; (glue.lisp, GLUE-CONTROL-FORM), from the host's description and its ABI
                    (:control (isel:glue-control-form goal host w))
                    ;; the float status word loaded or stored (glue.lisp, GLUE-STATUS-FORM)
                    (:status (isel:glue-status-form goal host w))
                    (t (let ((op (second (isel:proved-glue-form goal host w :width (if width (min width w) w)))))
                         (if (consp op) (second op) op))))))))))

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

(defmacro rec-emit-r (form reg rm vvvv imm)
  (if (rec-i386-p)
      `(progn (,(i386-sym "I386-NO-VVVV") ,form ,vvvv)
              (setq *rec-pos* (,(i386-sym "I386-EMIT") *rec-code* *rec-pos* ,form ,reg ,rm ,imm)))
      `(setq *rec-pos* (x86-emit *rec-code* *rec-pos* ,form ,reg ,rm ,vvvv ,imm))))

(defmacro rec-emit-m (form reg base index scale disp vvvv imm)
  (if (rec-i386-p)
      `(progn (,(i386-sym "I386-NO-VVVV") ,form ,vvvv)
              (setq *rec-pos* (,(i386-sym "I386-EMIT-MEM") *rec-code* *rec-pos* ,form ,reg ,base ,index ,scale
                                                           ,disp ,imm)))
      `(setq *rec-pos* (x86-emit-mem *rec-code* *rec-pos* ,form ,reg ,base ,index ,scale ,disp ,vvvv ,imm))))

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

(defun rec-fp-status-clear (r off reset)
  "the float status word (MXCSR) with its flags cleared, before a flag tile's form (genx86.lisp's XMM-NODE):
   RESET, the status word's value with no flag (the tile's :status-reset), put through register R into the
   state's scratch word at OFF, and loaded from there (the glue's :status-load)"
  (declare (type u8 r) (type u32 off) (type u64 reset) (ignorable r off reset))
  (rec-host-case :x86-64 ((rec-mov-imm r reset)
                          (rec-x86-ctx (rec-glue :store 32) r off)
                          (rec-x86-ctx (rec-glue :status-load) 0 off))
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

;; a guest GPR narrower than 64 bits is held zero-extended: MOV r32, r/m32 clears the high half
(defun rec-load-gpr (r g)
  (declare (type u8 r) (type u16 g))
  (rec-x86-ctx (if (= *rec-gpr-bytes* 8) (rec-glue :load 64) (rec-glue :load 32))
               r (rec-gpr-off g)))

(defun rec-store-gpr (g r)
  (declare (type u8 r) (type u16 g))
  (rec-x86-ctx (if (= *rec-gpr-bytes* 8) (rec-glue :store 64) (rec-glue :store 32))
               r (rec-gpr-off g)))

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

(defun rec-state-in (off width)
  "a temporary loaded with the WIDTH-bit state slot at OFF, zero-extended: a slot of 8 bits or fewer is
   a byte of the state, one of 16 or fewer a halfword (an A64 NZCV of 4 bits is a uint8_t), one of 32
   or fewer a word"
  (declare (type u32 off) (type u8 width))
  (let ((r (rec-temp)))
    (rec-x86-ctx (cond ((> width 32) (rec-glue :load 64))
                       ((> width 16) (rec-glue :load 32))
                       ((> width 8) (rec-glue :load 16))
                       (t (rec-glue :load 8)))
                 r off)
    r))

(defun rec-state-out (off width r)
  "the WIDTH-bit state slot at OFF = register R. A slot narrower than its storage (rec-state-in's byte,
   halfword or word) gets R's low WIDTH bits and 0 above them, as the interpreter keeps it (a plan is
   proved on the slot's bits only): the storage is written, then its bits above WIDTH cleared in place,
   so R, which may be a guest register's alias, is left as it is and no temporary is taken"
  (declare (type u32 off) (type u8 width r))
  (let ((store (cond ((> width 32) 64) ((> width 16) 32) ((> width 8) 16) (t 8))))
    (declare (type u8 store))
    (cond ((= store 64) (rec-x86-ctx (rec-glue :store 64) r off))
          ((= store 32) (rec-x86-ctx (rec-glue :store 32) r off))
          ((= store 16) (rec-x86-ctx (rec-glue :store 16) r off))
          (t (rec-host-case
               :x86-64 ((rec-x86-ctx (rec-glue :store 8) r off))
               ;; IA-32: ESI, EDI and EBP have no byte form, so R goes through AL: EAX and R swapped
               ;; around the store (XCHG keeps the flags), both as they were after it
               :i386 ((if (rec-byte-reg-p r)
                          (rec-x86-ctx (rec-glue :store 8) r off)
                          (progn (rec-x86 (rec-form xchg.r/m64.r64) 0 r 0 0)
                                 (rec-x86-ctx (rec-glue :store 8) 0 off)
                                 (rec-x86 (rec-form xchg.r/m64.r64) 0 r 0 0)))))))
    (when (< width store)
      (rec-x86-ctx-imm (cond ((= store 32) (rec-form and.r/m32.imm32))
                             ((= store 16) (rec-form and.r/m16.imm16))
                             (t (rec-form and.r/m8.imm8)))
                       off (- (ash 1 width) 1))))
  (when (= off (rec-npc-off)) (setq *rec-npc-set* 1))
  nil)

(defun rec-store-u64 (off v)
  "[context + OFF] = V, through rax; ahead of time one MOV of a sign-extended 32-bit immediate where V is one"
  (declare (type u32 off) (type u64 v))
  (if (and (= *rec-aot* 1) (or (< v #x80000000) (>= v #xFFFFFFFF80000000)))
      (rec-x86-ctx-imm (rec-form mov.r/m64.imm32) off v)
      (progn (rec-x86 (rec-form mov.r64.imm64) 0 0 0 v)
             (rec-x86-ctx (rec-glue :store 64) 0 off))))

(defun rec-store-pc (off v)
  "the guest's pc or npc at [context + OFF] = V, at its width"
  (declare (type u32 off) (type u64 v))
  (if (= *rec-pc-bytes* 8)
      (rec-store-u64 off v)
      (rec-x86-ctx-imm (rec-form mov.r/m32.imm32) off (wrap 32 v))))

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

(defun rec-temp-avoiding-mask (mask)
  "a scratch register for the current guest instruction, as REC-TEMP takes one, but none of the host
   registers whose bits MASK sets (a form's fixed registers: gen.lisp, GEN-STEPS)"
  (declare (type u32 mask))
  (let ((i 0))
    (declare (type u8 i))
    (loop (when (or (>= i +rec-nscratch+)
                    (and (logbitp i *rec-tfree*) (not (logbitp (aref *rec-scratch* i) mask))))
            (return))
          (setq i (+ i 1)))
    (when (>= i +rec-nscratch+) (rec-scratch-exhausted 0))
    (setq *rec-tfree* (logand *rec-tfree* (lognot (ash 1 i))))
    (when (>= i *rec-ntemp*) (setq *rec-ntemp* (+ i 1)))
    (aref *rec-scratch* i)))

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

(declaim (notinline rec-link-guard-regs))
(defun rec-link-guard-regs ()
  "the host registers (a bit each) the guest's own test before a linked block's exit writes (rec-emit-link-guard;
   its machine's glue redefines both): a callee-saved one among them is saved at the entry of a block that links,
   as one the block uses. None by default"
  0)

(defun rec-choose-saved ()
  "the callee-saved registers the block's trampolines save: those it uses, and those its exit's link guard
   writes (rec-link-guard-regs); every one in an ahead-of-time function's frame, whose blocks jump to each other
   past this"
  (setq *rec-npush* 0)
  (dotimes (i (length *rec-saved*))
    (when (or (= *rec-aot-frame* 1) (rec-reg-used-p (aref *rec-saved* i))
              (and (= *rec-chain* 1) (logbitp (aref *rec-saved* i) (rec-link-guard-regs))))
      (setf (aref *rec-push* *rec-npush*) (aref *rec-saved* i))
      (setq *rec-npush* (+ *rec-npush* 1))))
  nil)

(defmacro rec-stack-pad ()
  "the bytes below the pushes that keep the stack aligned for a call: on
   x86-64 8 when the pushes are even (the call pushed 8); on IA-32 what
   makes esp 8 mod 16 (entry: 12 mod 16), so that a call that pushes two
   arguments finds it 16-aligned"
  (if (rec-i386-p)
      '(logand (- 4 (* 4 *rec-npush*)) 15)
      '(if (evenp *rec-npush*) 8 0)))

(defun rec-i386-call-pad (args)
  "IA-32: the bytes a call into C pushes below its ARGS bytes of cdecl arguments, so that the call finds esp
   16-aligned: the block's body keeps esp at 8 mod 16 (rec-stack-pad), so the two together are 8 mod 16"
  (declare (type u32 args))
  (logand (- 8 args) 15))

(defun rec-i386-call-check ()
  "IA-32, with *rec-stack-check*: right before a call into C, esp tested for cdecl's 16-byte alignment, an INT3
   where it is not, so that a misaligned call stops at its own place in any build (a compiler whose code has no
   aligned stack spill on that path would run on)"
  (rec-host-case
    :x86-64 (nil)
    :i386 ((when (= *rec-stack-check* 1)
             (rec-x86 (rec-form test.r/m32.imm32) 0 4 0 15)                   ; test esp, 15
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
    :i386 ((+ (rec-stack-pad) (* 4 *rec-npush*) (if (= *rec-stage-spill* 1) 16 0) 12))))

(defun rec-stage-out (r)
  "write host register R into the solver-placed delayed-load stage (register or stack spill)"
  (declare (type u8 r))
  (cond ((/= *rec-stage-reg* +no-reg+)
         (unless (= r *rec-stage-reg*) (rec-mov *rec-stage-reg* r)))
        ((= *rec-stage-spill* 1)
         (rec-x86-at (rec-glue :store 64) r 4 *rec-stage-off* 0))
        (t (error "rec-stage-out: no stage placement active for this block")))
  nil)

(defun rec-stage-in (r)
  "load the solver-placed delayed-load stage into host register R"
  (declare (type u8 r))
  (cond ((/= *rec-stage-reg* +no-reg+)
         (unless (= r *rec-stage-reg*) (rec-mov r *rec-stage-reg*)))
        ((= *rec-stage-spill* 1)
         (rec-x86-at (rec-glue :load 64) r 4 *rec-stage-off* 0))
        (t (error "rec-stage-in: no stage placement active for this block")))
  nil)

(defun rec-emit-pops ()
  "undo the entry's pushes and alignment"
  ;; a linked block's frame holds the chain record's address on x86-64, a block with prefix exits the
  ;; instructions it may run (rec-emit-prologue), and a spilled stage shares or allocates 16 bytes
  (rec-host-case
    :x86-64 ((when (or (= *rec-chain* 1) (= *rec-prefix-exit* 1) (= *rec-stage-spill* 1))
               (rec-x86 (rec-form add.r/m64.imm8) 0 4 0 16)))
    :i386 ((when (= *rec-stage-spill* 1)
             (rec-x86 (rec-form add.r/m64.imm8) 0 4 0 16))))
  (let ((pad (rec-stack-pad)))
    (declare (type u8 pad))
    (when (> pad 0) (rec-x86 (rec-form add.r/m64.imm8) 0 4 0 pad)))
  (dotimes (i *rec-npush*)
    (rec-x86 (rec-glue :pop) 0 (aref *rec-push* (- *rec-npush* 1 i)) 0 0))
  nil)

(defun rec-emit-epilogue ()
  ;; a linked block returns the instructions of the blocks the chain ran before it too
  (when (= *rec-chain* 1)
    (rec-x86-at (rec-glue :load 64) 1 4 (rec-chain-arg) 0)             ; rcx: the chain record
    (rec-x86-at (rec-form add.r32.r/m32) 0 1 0 0))                          ; eax += its total
  (rec-emit-pops)
  (rec-x86 (rec-glue :return) 0 0 0 0))

(declaim (type u32 *rec-cell-imm*))
(defparameter *rec-cell-imm* 0 "where the immediate of the cell's address in the block's link ends (rec-emit-link)")

(defun rec-cell-repatch (cell)
  "the block being written (its link written: rec-emit-link) names cell CELL in place of the one it was written
   with: a block that did not fit, and goes into the region its drop emptied, takes a new cell"
  (declare (type u32 cell))
  (let ((a (host-code-link-at cell)) (w (rec-host-case :x86-64 (8) :i386 (4))))
    (declare (type u64 a) (type u32 w))
    (dotimes (k w) (setf (aref *rec-code* (+ (- *rec-cell-imm* w) k)) (ldb (byte 8 (* 8 k)) a))))
  nil)

(declaim (notinline rec-emit-link-guard))
(defun rec-emit-link-guard ()
  "a guest's own test before a linked block's exit goes on (its machine's glue redefines it): code, after the
   chain record's address in RCX and the cell's in RDX (ECX and EDX on IA-32), which it keeps, that ends in a
   jcc rel32 taken where the exit must return to the run loop -> where that rel32 ends; 0, no code: none. The
   host's own code: a glue writes it for each host it has (rec-host-case)"
  0)

(declaim (notinline rec-emit-entry-facts))
(defun rec-emit-entry-facts ()
  "a guest's own code at a block's entry, after its aliases are loaded (its glue redefines it): what the block's
   facts start from (mips.lisp: the guest stack pointer's host address); none by default"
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

;; An exit to a known pc (guest.lisp's guarded call: the target a devirtualised call goes to) has a cell of its own,
;; which the run loop fills only with the block at that pc (rec-link-pending: the pc the exit left is the cell's),
;; so its link compares no key and has one way (*rec-link-known* 1). REC-EMIT-PC-GUARD writes the pc it goes to,
;; after the guard; REC-EXIT-PC-UNITS prices that against the exit whose pc is npc's, for the translator's choice.
(declaim (type u8 *rec-link-known*))
(defparameter *rec-link-known* 0
  "1: the exit being written goes to a known pc in a cell of its own, which names no other block: rec-emit-link
   tests no key and takes one way (x86-64)")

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
      (rec-x86-at (rec-glue :load 64) 1 4 0 0)                             ; rcx: the chain record
      (rec-x86-at (rec-form add.r/m32.imm32) 0 1 0 n)                           ; total += n
      (rec-x86-at (rec-form sub.r/m32.imm32) 0 1 4 cost)                        ; left -= its cost
      (rec-x86-at (rec-form add.r/m32.imm32) 0 1 16 *rec-native-before*)        ; its native ones
      (when (= *rec-cell-now* +code-full+)                                     ; unlinked block (e.g. :no-chain-p)
        (rec-x86 (rec-form mov.r32.imm32) 0 0 0 0)                             ; n is in total; last stays 0
        (rec-emit-jmp *rec-exit*)
        (return-from rec-emit-link nil))
      (rec-x86 (rec-form mov.r64.imm64) 0 2 0 (host-code-link-at *rec-cell-now*)) ; rdx: the cell
      (rec-bytes-address 8)
      (setq *rec-cell-imm* *rec-pos*)
      (when (>= *rec-chain-guard* 0)
        (rec-x86-ctx-imm (rec-form cmp.r/m8.imm8) *rec-chain-guard* 0)       ; the guard byte set:
        (rec-x86 (rec-form jne.rel32) 0 0 0 0)                                 ; back to the run loop
        (setq *rec-guard-jump* *rec-pos*))
      (setq *rec-guard-own* (rec-emit-link-guard))                             ; the guest's own test
      (when (= *rec-cell-per-inst* 1)
        (rec-x86-at (rec-glue :load 32) 0 1 40 0)                          ; eax: the instance
        (rec-x86 (rec-form shl.r/m64.imm8) 0 0 0 (if (= *rec-link-ways* 2) 6 5)) ; 64B (2-way) or 32B
        (rec-x86 (rec-form add.r64.r/m64) 2 0 0 0))
      (let ((guard (if (>= *rec-chain-guard* 0) *rec-guard-jump* 0))
            (none0 0) (other0 0) (stale0 0) (stale1 0) (short0 0) (hit 0)
            (none1 0) (other1 0) (stale10 0) (stale11 0) (short1 0))
        ;; Way 0: at [rdx + 0]
        (rec-x86-at (rec-glue :load 64) 0 2 0 0)                             ; rax: its entry
        (rec-x86 (rec-form test.r/m64.r64) 0 0 0 0)
        (rec-x86 (rec-form je.rel32) 0 0 0 0)
        (setq none0 *rec-pos*)
        (unless (= *rec-link-known* 1)                                          ; a known pc's cell: no key
          (setq other0 (rec-emit-link-key-test)))                               ; Way 0 pc == guest pc?
        (when (= *rec-cell-per-inst* 1)
          (rec-x86-at (rec-glue :load 64) 8 2 24 0)                        ; r8: the epoch it was filled in
          (rec-x86-at (rec-glue :load 64) 6 1 48 0)                        ; rsi: this instance's page stamps
          (rec-x86-at (rec-glue :load 8) 7 2 20 0)                       ; edi: target block's first page
          (rec-emit-m (rec-form cmp.r64.r/m64) 8 6 7 8 0 0 0)                   ; filled epoch < stamps[p0]?
          (rec-x86 (rec-form jb.rel32) 0 0 0 0)
          (setq stale0 *rec-pos*)
          (rec-x86-at (rec-glue :load 8) 7 2 21 0)                       ; edi: target block's last page
          (rec-emit-m (rec-form cmp.r64.r/m64) 8 6 7 8 0 0 0)                   ; filled epoch < stamps[p1]?
          (rec-x86 (rec-form jb.rel32) 0 0 0 0)
          (setq stale1 *rec-pos*))
        (rec-x86-at (rec-glue :load 32) 8 2 16 0)                         ; r8d: its length
        (rec-x86-at (rec-form cmp.r/m32.r32) 8 1 4 0)                          ; left < length?
        (rec-x86 (rec-form jb.rel32) 0 0 0 0)
        (setq short0 *rec-pos*)
        ;; hit: the next block's entry takes the state and memory where a call would pass them
        (setq hit *rec-pos*)
        (rec-mov 7 (rec-reg :context))
        (rec-mov 6 (rec-reg :membase))
        (rec-x86-at (rec-glue :load 64) 2 4 0 0)                         ; rdx: the chain record
        (rec-emit-pops)
        (rec-x86 (rec-glue :jump-reg) 0 0 0 0)
        ;; Way 1 (in the same 64-byte cache line, at [rdx + 32]): checked when Way 0 held another pc
        (when (and (= *rec-link-ways* 2) (= *rec-link-known* 0))
          (rec-patch-rel32 other0)
          (rec-x86 (rec-form add.r/m64.imm8) 0 2 0 32)                     ; rdx: Way 1 cell
          (rec-x86-at (rec-glue :load 64) 0 2 0 0)                         ; rax: its entry
          (rec-x86 (rec-form test.r/m64.r64) 0 0 0 0)
          (rec-x86 (rec-form je.rel32) 0 0 0 0)
          (setq none1 *rec-pos*)
          (setq other1 (rec-emit-link-key-test))                           ; Way 1 pc == guest pc?
          (when (= *rec-cell-per-inst* 1)
            (rec-x86-at (rec-glue :load 64) 8 2 24 0)
            (rec-x86-at (rec-glue :load 64) 6 1 48 0)
            (rec-x86-at (rec-glue :load 8) 7 2 20 0)
            (rec-emit-m (rec-form cmp.r64.r/m64) 8 6 7 8 0 0 0)
            (rec-x86 (rec-form jb.rel32) 0 0 0 0)
            (setq stale10 *rec-pos*)
            (rec-x86-at (rec-glue :load 8) 7 2 21 0)
            (rec-emit-m (rec-form cmp.r64.r/m64) 8 6 7 8 0 0 0)
            (rec-x86 (rec-form jb.rel32) 0 0 0 0)
            (setq stale11 *rec-pos*))
          (rec-x86-at (rec-glue :load 32) 8 2 16 0)
          (rec-x86-at (rec-form cmp.r/m32.r32) 8 1 4 0)
          (rec-x86 (rec-form jb.rel32) 0 0 0 0)
          (setq short1 *rec-pos*)
          (rec-emit-jmp hit))
        (rec-patch-rel32 none0)
        (unless (= *rec-guard-own* 0) (rec-patch-rel32 *rec-guard-own*))
        (unless (= stale0 0) (rec-patch-rel32 stale0))
        (unless (= stale1 0) (rec-patch-rel32 stale1))
        (rec-patch-rel32 short0)
        (cond ((= *rec-link-known* 1) nil)
              ((= *rec-link-ways* 2)
               (rec-patch-rel32 none1)
               (rec-patch-rel32 other1)
               (unless (= stale10 0) (rec-patch-rel32 stale10))
               (unless (= stale11 0) (rec-patch-rel32 stale11))
               (rec-patch-rel32 short1))
              (t (rec-patch-rel32 other0)))
        (rec-x86-at (rec-glue :store 64) 2 1 8 0)                          ; the missed cell, for the run loop
        (unless (= guard 0) (rec-patch-rel32 guard))                       ; guarded exit: leave last = 0
        (rec-x86 (rec-form mov.r32.imm32) 0 0 0 0)                              ; n is in the total
        (rec-emit-jmp *rec-exit*)))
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
  (setq *rec-pos* 0 *rec-dirty* 0 *rec-exit* 0 *rec-npc-set* 0 *rec-aot-nrel* 0 *rec-aot-ended* 0 *rec-scold-n* 0)
  (rec-choose-saved)
  (rec-emit-epilogue)
  (let ((entry *rec-pos*) (pad (rec-stack-pad)))
    (declare (type u8 pad))
    (dotimes (i *rec-npush*)
      (rec-x86 (rec-glue :push) 0 (aref *rec-push* i) 0 0))
    (when (> pad 0) (rec-x86 (rec-form sub.r/m64.imm8) 0 4 0 pad))
    ;; rdx: this host thread's chain record (host-code-run-chain), kept in the frame (x86-64)
    (rec-host-case
      :x86-64 ((cond ((= *rec-chain* 1)
                      (rec-x86 (rec-form sub.r/m64.imm8) 0 4 0 16)
                      (rec-x86-at (rec-glue :store 64) 2 4 0 0)
                      (when (= *rec-stage-spill* 1) (setq *rec-stage-off* 8)))
                     ((= *rec-prefix-exit* 1)
                      (rec-x86 (rec-form sub.r/m64.imm8) 0 4 0 16)
                      (rec-x86-at (rec-glue :store 32) 2 4 0 0)
                      (when (= *rec-stage-spill* 1) (setq *rec-stage-off* 8)))
                     ((= *rec-stage-spill* 1)
                      (rec-x86 (rec-form sub.r/m64.imm8) 0 4 0 16)
                      (setq *rec-stage-off* 0))))
      ;; IA-32: chain stays the third argument (rec-chain-arg); stage spill allocates 16 bytes
      :i386 ((when (= *rec-stage-spill* 1)
               (rec-x86 (rec-form sub.r/m64.imm8) 0 4 0 16)
               (setq *rec-stage-off* 0))))
    (rec-host-case
      :x86-64 ((rec-mov (rec-reg :context) 7)                    ; rdi: the state
               (rec-mov (rec-reg :membase) 6))                   ; rsi: guest memory
      ;; cdecl: the state is the first argument, above the return address
      :i386 ((rec-emit-m (rec-glue :load 32) (rec-reg :context) 4 8 1
                         (+ pad (* 4 *rec-npush*) (if (= *rec-stage-spill* 1) 16 0) 4) 0 0)))
    (if (= *rec-aot-frame* 1) (rec-load-hot) (rec-load-hot-entry))
    (rec-emit-entry-facts)
    ;; a block of a function's frame is entered here from the function's other blocks, which may have written
    ;; any alias: each is stored at an exit
    (when (= *rec-aot-frame* 1)
      (setq *rec-aot-inner* *rec-pos* *rec-dirty* (1- (ash 1 *rec-nalias*))))
    entry))

(defun rec-emit-jmp (target)
  "jmp rel32 to TARGET in the block"
  (declare (type u32 target))
  (rec-x86 (rec-glue :jump) 0 0 0 (wrap 32 (- target (+ *rec-pos* 5)))))

(defun rec-exit-with (n)
  "leave the block with N instructions run: eax = N, then its exit (a block that does not link)"
  (declare (type u32 n))
  (rec-x86 (rec-form mov.r32.imm32) 0 0 0 n)
  (rec-emit-jmp *rec-exit*))

(defun rec-emit-prefix-mark (addr)
  "mark a block prefix exit via runtime entry ADDR (x86-64 only)"
  (declare (type u64 addr) (ignorable addr))
  (rec-host-case
    :x86-64 ((rec-emit-entry-call addr 0))
    :i386 (nil)))

(defun rec-emit-prefix-native (n)
  "on a linked block's prefix exit, add N native instructions run before it to chain->native"
  (declare (type u32 n))
  (when (= *rec-chain* 1)
    (rec-host-case
      :x86-64 ((rec-x86-at (rec-glue :load 64) 1 4 (rec-chain-arg) 0)
               (rec-x86-at (rec-form add.r/m32.imm32) 0 1 16 n))
      :i386 ((rec-x86-at (rec-glue :load 32) 1 4 (rec-chain-arg) 0)
             (rec-x86-at (rec-form add.r/m32.imm32) 0 1 16 n))))
  nil)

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

(defun rec-emit-end (pc n done &optional (cost n))
  "the block's normal end: store what was written, pc = npc = PC, N run;
   after a native branch (it set npc), pc = npc; DONE true: the guest's
   glue wrote the pc (rec-block-end-pc). A linked block takes COST from
   its run's budget (rec-emit-link)"
  (declare (type u64 pc) (type u32 n cost))
  (when (= *rec-aot-ended* 1)
    (rec-space-flush-cold)
    (rec-pool-flush)
    (return-from rec-emit-end nil))
  ;; in a function's frame a jump to its own blocks keeps the aliases; aot.lisp stores them at an exit
  (unless (= *rec-aot-frame* 1)
    (rec-flush-dirty))
  (cond
    (done nil)
    ((and (= *rec-npc-set* 0) (rec-aot-frame-pc-p pc)) nil)
    ((= *rec-npc-set* 1)
      (if (= *rec-pc-bytes* 8)
          (progn (rec-x86-ctx (rec-glue :load 64) 0 (rec-npc-off))
                 (rec-x86-ctx (rec-glue :store 64) 0 (rec-pc-off)))
          (progn (rec-x86-ctx (rec-glue :load 32) 0 (rec-npc-off))
                 (rec-x86-ctx (rec-glue :store 32) 0 (rec-pc-off)))))
    (t (rec-store-pc (rec-pc-off) pc)
       (rec-store-pc (rec-npc-off) pc)
       (rec-npc-sync pc)))
  (cond ((= *rec-chain* 1) (rec-emit-link n cost))
        ;; an ahead-of-time block goes straight on to the block its next pc names (aot.lisp)
        ((= *rec-aot* 1) (rec-aot-end pc n))
        (t (rec-x86 (rec-form mov.r32.imm32) 0 0 0 n)
           (rec-emit-epilogue)))
  ;; cold space-store write-hook stubs and the block's 128-bit constants, after its exit
  (rec-space-flush-cold)
  (rec-pool-flush))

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
  (rec-x86-ctx-imm (rec-form test.r/m32.imm32) off mask)
  (if (= set 1)
      (rec-x86 (rec-form je.rel32) 0 0 0 0)
      (rec-x86 (rec-form jne.rel32) 0 0 0 0))
  *rec-pos*)

(defun rec-seed-join (slow insn)
  "after a seeded variant's native code: a jump past the interpreter's way,
   the interpreter's way (SLOW, REC-SEED-CHECK's jump, lands there), and the
   two joined; INSN the guest's word, 64 bits for the C bitcode's (REC-EMIT-FALLBACK's)"
  (declare (type u32 slow) (type u64 insn))
  (rec-flush-dirty)
  (rec-fast-land)
  (rec-x86 (rec-glue :jump) 0 0 0 0)
  (let ((done *rec-pos*))
    (declare (type u32 done))
    (rec-patch-rel32 slow)
    (rec-emit-fallback *rec-insn-pc* *rec-insn-index* insn)
    (rec-patch-rel32 done))
  nil)

(defun rec-sysv-arg-reg (k)
  "the SysV x86-64 register number for call argument K after cpu in RDI"
  (declare (type u8 k))
  (case k (0 6) (1 2) (2 1) (3 8) (t 9)))

(defun rec-emit-call (addr has-ret exit-off exit-mask nargs a0 a1 a2 a3 a4)
  "emit a native call to defcall entry ADDR (with NARGS scalar args in
   A0..A4). Flushes dirty aliases and sets pc/npc first, invokes
   *REC-CALL-HOOK* when enabled (lockstep), passes cpu in RDI and args in
   SysV RSI..R9, captures RAX if HAS-RET = 1, exits the block when
   ([context + EXIT-OFF] & EXIT-MASK) /= 0, and reloads hot aliases."
  (declare (type u64 addr) (type u32 exit-off exit-mask)
           (type u8 has-ret nargs a0 a1 a2 a3 a4))
  (rec-flush-dirty)
  (rec-host-case
    :x86-64 (
      (rec-x86 (rec-glue :push) 0 (rec-reg :membase) 0 0)
      (rec-x86 (rec-glue :push) 0 (rec-reg :context) 0 0)
      ;; Save evaluated arg registers before pc/npc store or call-hook can touch RAX/regs
      (dotimes (j nargs)
        (let ((k (- nargs 1 j)))
          (declare (type u8 k))
          (rec-x86 (rec-glue :push) 0 (rec-call-arg-reg k a0 a1 a2 a3 a4) 0 0)))
      (rec-store-pc (rec-pc-off) *rec-insn-pc*)
      (rec-store-pc (rec-npc-off) (wrap 64 (+ *rec-insn-pc* *rec-insn-bytes*)))
      (when (/= *rec-call-hook-on* 0)
        (when (oddp nargs) (rec-x86 (rec-form sub.r/m64.imm8) 0 4 0 8))
        (rec-mov 7 (rec-reg :context))
        (rec-insn-arg *rec-insn-word*)
        (rec-x86 (rec-form mov.r64.imm64) 0 0 0 *rec-call-hook*)
        (rec-bytes-address 8)
        (rec-x86 (rec-glue :call-reg) 0 0 0 0)
        (when (oddp nargs) (rec-x86 (rec-form add.r/m64.imm8) 0 4 0 8)))
      (dotimes (k nargs)
        (rec-x86 (rec-glue :pop) 0 (rec-sysv-arg-reg k) 0 0))
      (rec-x86-at (rec-glue :load 64) 7 4 0 0)
      (rec-emit-entry-call addr 1)
      (rec-x86 (rec-glue :pop) 0 (rec-reg :context) 0 0)
      (rec-x86 (rec-glue :pop) 0 (rec-reg :membase) 0 0))
    :i386 ((error "rec-emit-call: no native defcall lowering on IA-32 yet")))
  (dotimes (k nargs)
    (rec-temp-free (rec-call-arg-reg k a0 a1 a2 a3 a4) +no-reg+))
  (when (= has-ret 1)
    (let ((res (rec-temp)))
      (declare (type u8 res))
      (rec-mov res 0)
      (setq *rec-call-result* res)))
  (when (/= exit-mask 0)
    (rec-x86-ctx-imm (rec-form test.r/m32.imm32) exit-off exit-mask)
    (rec-x86 (rec-form je.rel32) 0 0 0 0)
    (let ((cont *rec-pos*))
      (declare (type u32 cont))
      (if (= *rec-pc-bytes* 8)
          (progn (rec-x86-ctx (rec-glue :load 64) 0 (rec-npc-off))
                 (rec-x86-ctx (rec-glue :store 64) 0 (rec-pc-off)))
          (progn (rec-x86-ctx (rec-glue :load 32) 0 (rec-npc-off))
                 (rec-x86-ctx (rec-glue :store 32) 0 (rec-pc-off))))
      (when (= *rec-chain* 1)
        (rec-x86-at (rec-glue :load 64) 1 4 (rec-chain-arg) 0)
        (rec-x86-at (rec-form add.r/m32.imm32) 0 1 16 (+ *rec-native-before* 1)))
      (rec-x86 (rec-form mov.r32.imm32) 0 0 0 (+ *rec-insn-index* 1))
      (rec-emit-jmp *rec-exit*)
      (rec-patch-rel32 cont)))
  (rec-load-hot)
  nil)

(defun rec-insn-arg (insn)
  "the instruction word INSN into rsi, a C call's second argument: its 32 bits into esi (the upper half
   cleared), or the 64 of a guest whose words have 8 bytes"
  (declare (type u64 insn))
  (if (= *rec-insn-bytes* 8)
      (rec-x86 (rec-form mov.r64.imm64) 0 6 0 insn)
      (rec-x86 (rec-form mov.r32.imm32) 0 6 0 (ldb (byte 32 0) insn))))

(defun rec-emit-entry-call (addr kind)
  "call the runtime entry at ADDR: mov rax, imm64 and call rax, or in an ahead-of-time block a call rel32
   noted as KIND (rec-aot-note)"
  (declare (type u64 addr) (type u8 kind))
  (if (= *rec-aot* 1)
      (progn (rec-x86 (rec-form call.rel32) 0 0 0 0)
             (rec-aot-note addr kind))
      (progn (rec-x86 (rec-form mov.r64.imm64) 0 0 0 addr)
             (rec-bytes-address (rec-host-case :x86-64 (8) :i386 (4)))
             (rec-x86 (rec-glue :call-reg) 0 0 0 0)))
  nil)

;; an ahead-of-time block's end, its pc stored (and in rax after a branch): aot.lisp redefines it; here, a return
(declaim (notinline rec-aot-end))
(defun rec-aot-end (pc n)
  (declare (type u64 pc) (type u32 n) (ignore pc))
  (rec-x86 (rec-form mov.r32.imm32) 0 0 0 n)
  (rec-emit-epilogue)
  nil)

(defun rec-trap-check (r)
  "the test of the trap conditions' value in register R (its low 32 bits):
   a jump to the interpreter's way where it is not 0 -> where that jump's
   rel32 ends (REC-TRAP-JOIN patches it)"
  (declare (type u8 r))
  (rec-x86 (rec-form test.r/m32.r32) r r 0 0)
  (rec-x86 (rec-form jne.rel32) 0 0 0 0)
  *rec-pos*)

(defun rec-emit-fallback (pc i insn &optional (step (rec-step-address (ldb (byte 32 0) insn))))
  "guest instruction I of the block (at PC, the word INSN) through the
   interpreter: the state is made exact, then the guest's step entry for
   INSN (at STEP; a guest through block.lisp's hooks: its rec-step-address's) runs it; a nonzero result (it branched or raised an
   exception) leaves the block with I + 1 run. With *rec-step-pos* the entry's third argument is the
   instructions the run ran before this one"
  (declare (type u64 pc step insn) (type u32 i))
  (when (and (= *rec-aot* 1) (rec-aot-own-p insn))
    (return-from rec-emit-fallback (rec-aot-own pc i insn)))
  (rec-pre-fallback)
  (rec-flush-dirty)
  (rec-store-pc (rec-pc-off) pc)
  (if (= *rec-no-sync* 1)
      (setq *rec-no-sync* 0)
      (rec-npc-sync pc))
  (rec-host-case
    ;; SysV: membase and context are caller-saved; two pushes keep rsp aligned
    :x86-64 ((rec-x86 (rec-glue :push) 0 (rec-reg :membase) 0 0)
             (rec-x86 (rec-glue :push) 0 (rec-reg :context) 0 0)
             (rec-mov 7 (rec-reg :context))                                  ; rdi: the state
             (when (= *rec-step-pos* 1)
               ;; edx: the run's instructions before this one (the chain record's total past the two pushes)
               (if (= *rec-chain* 1)
                   (progn (rec-x86-at (rec-glue :load 64) 2 4 (+ (rec-chain-arg) 16) 0)
                          (rec-x86-at (rec-glue :load 32) 2 2 0 0)
                          (rec-x86 (rec-form add.r/m32.imm32) 0 2 0 i))
                   (rec-x86 (rec-form mov.r32.imm32) 0 2 0 i)))
             (rec-insn-arg insn)                                             ; rsi: the instruction word
             (rec-emit-entry-call step 0)
             (rec-x86 (rec-glue :pop) 0 (rec-reg :context) 0 0)
             (rec-x86 (rec-glue :pop) 0 (rec-reg :membase) 0 0))
    ;; cdecl: the arguments pushed right to left, popped by the caller;
    ;; context (callee-saved) survives the call. The arguments (the state, the
    ;; word, with *rec-step-pos* the run's place) sit above the padding
    ;; rec-i386-call-pad gives, so that the call finds esp 16-aligned
    :i386 ((let* ((wb (if (= *rec-insn-bytes* 8) 8 4))
                  (args (+ 4 wb (if (= *rec-step-pos* 1) 4 0)))
                  (pad (rec-i386-call-pad args)))
             (declare (type u32 wb args pad))
             ;; eax: the run's place, read before the padding moves esp (rec-chain-arg is from the body's esp)
             (when (= *rec-step-pos* 1)
               (if (= *rec-chain* 1)
                   (progn (rec-x86-at (rec-glue :load 32) 0 4 (rec-chain-arg) 0)
                          (rec-x86-at (rec-glue :load 32) 0 0 0 0)
                          (rec-x86 (rec-form add.r/m32.imm32) 0 0 0 i))
                   (rec-x86 (rec-form mov.r32.imm32) 0 0 0 i)))
             (when (> pad 0) (rec-x86 (rec-form sub.r/m32.imm8) 0 4 0 pad))
             (when (= *rec-step-pos* 1) (rec-x86 (rec-glue :push) 0 0 0 0))
             (when (= wb 8)
               (rec-x86 (rec-form push.imm32) 0 0 0 (ldb (byte 32 32) insn)))   ; a 64-bit word's high half
             (rec-x86 (rec-form push.imm32) 0 0 0 (ldb (byte 32 0) insn))
             (rec-x86 (rec-glue :push) 0 (rec-reg :context) 0 0)
             (rec-x86 (rec-form mov.r32.imm32) 0 0 0 step)
             (rec-bytes-address 4)
             (rec-i386-call-check)
             (rec-x86 (rec-glue :call-reg) 0 0 0 0)
             (rec-x86 (rec-form add.r/m32.imm8) 0 4 0 (+ args pad)))))
  (rec-x86 (rec-form test.r/m8.r8) 0 0 0 0)                ; the result is a C bool in al
  (rec-x86 (rec-form je.rel8) 0 0 0 0)
  (let ((patch (- *rec-pos* 1)))
    (when (= *rec-chain* 1)
      ;; the native instructions before this one, in the chain record (on IA-32 the block's third argument)
      (rec-x86-at (rec-glue :load 64) 1 4 (rec-chain-arg) 0)
      (rec-x86-at (rec-form add.r/m32.imm32) 0 1 16 *rec-native-before*))
    (rec-x86 (rec-form mov.r32.imm32) 0 0 0 (+ i 1))
    (rec-emit-jmp *rec-exit*)
    (setf (aref *rec-code* patch) (- *rec-pos* (+ patch 1))))
  ;; the instruction may have written any guest register
  (rec-load-hot)
  nil)
