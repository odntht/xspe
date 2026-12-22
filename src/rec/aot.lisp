;;;; aot.lisp - the C bitcode ahead of time: every block of an image translated by the host recompiler into an ELF object.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Liz's C1 to C5 on #214. An image xcc wrote with --native (CBCEXE04, flag
;;;; bit 0: the native memory mode, XSPE_CBC_NATIVE) is read into this
;;;; program's flat memory; its blocks are translated by the JIT's own
;;;; translator with *rec-aot* 1, which hands each one to rec-aot-commit
;;;; instead of the code region; elfout.lisp writes the object. A block starts
;;;; at every place control may reach: the entry, each function the symbol
;;;; table names, each direct branch's and call's target, the word after a
;;;; call (its return), and each address constant of the code (li) or word of
;;;; the data that falls on a code word (function pointers, switch tables).
;;;; The object holds:
;;;;
;;;;   cbc_aot_text   the blocks (.text), each a function (cpu, membase); on
;;;;                  x86-64, where the bitcode's calls are the host's, its first
;;;;                  byte is the one function (cpu, membase, word - 1) that
;;;;                  enters them ("the calls' native frames" below)
;;;;   cbc_aot_table  a 32-bit word per code word: its block's offset in .text
;;;;                  + 1, 0 where no block starts (Liz's C5 (a): dense), and on
;;;;                  x86-64 two bits above it (emit.lisp, +aot-in-fn+)
;;;;   cbc_aot_image  the image's words, which the runtime puts at their base
;;;;   cbc_aot_desc   the image's base, entry, words, code words, zeroed bytes,
;;;;                  TLS block size, its initial values' address and size
;;;;   cbc_aot_fns    the functions a host may be given the address of, and
;;;;                  the exported ones' thunks (aot-fns)
;;;;
;;;; and calls aot_rec_step (the interpreter's step at pc, for what has no
;;;; plan) and each host function an hcall names, by the SysV convention from
;;;; its signature (rec-aot-hcall). The runtime that runs the blocks is
;;;; another file's (tools/cbcaot).

(in-package :rec)

;;; where things sit in this program's flat memory, its 4 GiB: each place's room is up to the next, and elfout
;;; says once, with what it needed, the room the object's .text, .data, string table or whole outgrew (the nx
;;; kit's .text is past 2^28 bytes)
(defconstant +aot-stage+ #x1000)        ; the image's path, then its header
(defconstant +aot-names+ #x100000)      ; names this program writes for elf-symbol
(defconstant +aot-syms+ #x1000000)      ; the image's symbol table (the file's trailer), up to the words
(defconstant +aot-load+ #x10000000)     ; the image's words, up to .text
(defconstant +aot-text+ #x40000000)     ; the object's .text, .data and string table (elfout)
(defconstant +aot-data+ #x80000000)
(defconstant +aot-strtab+ #xA0000000)
(defconstant +aot-inner+ #xA4000000)     ; a 32-bit inner-entry .text offset + 1 per code word (intra-function kind 5)
(defconstant +aot-mark+ #xB0000000)      ; a byte per code word: bit 0 block start, bit 1 address-taken,
                                        ; bit 2 function entry, bit 3 emptied by aotopt,
                                        ; bit 4 external entry, bit 5 loop header (backward branch target),
                                        ; bit 6 clean split point, bit 7 CBCDISP1 dispatch target
(defconstant +aot-live+ #xB8000000)     ; the live-in registers of each code word of one function (aot-live-fn),
                                        ; 32 bytes a word: past the marks of the most code words an image holds
(defconstant +aot-out+ #xC0000000)      ; the object, up to the top of the 4 GiB
(defconstant +aot-top+ #x100000000)
(defconstant +aot-fn+ #xC1000000)       ; 8 bytes per code word, a function's first word's written: what its calls
                                        ; know of it (aot-calls-plan); the object's room, free until it is written
(defconstant +aot-uses+ #x2000)         ; a function's register counts, 256 of 32 bits (aot-frame-begin)
(defconstant +aot-magic+ #x3430455845434243) ; "CBCEXE04"
(defconstant +aot-head+ 112)

(declaim (type u64 *aot-base* *aot-words* *aot-ncode* *aot-entry* *aot-hosts* *aot-nhosts* *aot-bss*
               *aot-tls-size* *aot-tls-init* *aot-tls-init-size* *aot-nsyms* *aot-table-off*)
         (type u32 *aot-step-sym* *aot-blocks*) (type u8 *aot-bad*))
(defparameter *aot-base* 0)
(defparameter *aot-words* 0)
(defparameter *aot-ncode* 0)
(defparameter *aot-entry* 0)
(defparameter *aot-hosts* 0)
(defparameter *aot-nhosts* 0)
(defparameter *aot-bss* 0)
(defparameter *aot-tls-size* 0)
(defparameter *aot-tls-init* 0)
(defparameter *aot-tls-init-size* 0)
(defparameter *aot-nsyms* 0)
(declaim (type u64 *aot-flags* *aot-rest-size*))
(defparameter *aot-flags* 0 "the image's flags: bit 0 the native memory mode, bit 1 its data from the page after the code, bit 2 CBCLINE1 debug trailer")
(defparameter *aot-rest-size* 0 "bytes read after the image's words into +aot-syms+ (symbol table + optional CBCLINE1 trailer)")
(defparameter *aot-table-off* 0 "cbc_aot_table's place in .data")
(defparameter *aot-step-sym* 0 "aot_rec_step's symbol")
(declaim (type u32 *aot-table-sym* *aot-text-sym* *aot-save-k*
                   *aot-slowret-off* *aot-indjump-off* *aot-indmiss-off* *aot-epilogue-off*
                   *aot-last-fall-end* *aot-last-fall-nfix* *aot-last-fall-len* *aot-last-j5-pos*)
         (type u64 *aot-last-fall-pc*)
         (type u8 *aot-last-fall-ok*))
(defparameter *aot-table-sym* 0 "cbc_aot_table's symbol")
(defparameter *aot-text-sym* 0 "cbc_aot_text's symbol")
(defparameter *aot-save-k* 0 "host-frame prologue byte length shared by all AOT external entries")
(defparameter *aot-slowret-off* 0 ".text offset of shared cold slow-return (unwind + indirect lookup) stub")
(declaim (type u32 *aot-slowres-off*))
(defparameter *aot-slowres-off* 0 ".text offset of the same for a return with r0 in its register")
(defparameter *aot-farjump-off* 0 ".text offset of the same for a jr that is no return (a longjmp)")
(defparameter *aot-indjump-off* 0 ".text offset of shared cold indirect-jump lookup stub")
(defparameter *aot-limit-off* 0 ".text offset of a native call's way past the native stack's limit")
(defparameter *aot-indmiss-off* 0 ".text offset of shared cold indirect-miss exit stub")
(defparameter *aot-epilogue-off* 0 ".text offset of shared cold epilogue stub")
(defparameter *aot-last-fall-pc* 0 "target pc of previous block's trailing unconditional intra-function jump")
(defparameter *aot-last-fall-end* 0 ".text end offset right after previous block's trailing kind-5 jump")
(defparameter *aot-last-fall-nfix* 0 "*aot-nfix* value before previous block's trailing kind-5 jump")
(defparameter *aot-last-fall-len* 0 "byte length of previous block's trailing kind-5 jump")
(defparameter *aot-last-fall-ok* 0 "1 when the immediately preceding block ended with a rewindable kind-5 jump")
(defparameter *aot-last-j5-pos* #xFFFFFFFF "*rec-pos* right after emitting an unconditional kind-5 jump in this block")
(declaim (type u64 *aot-ret-next* *aot-ret-pc*) (type u32 *aot-ret-pos* *aot-ret-end*))
(defparameter *aot-ret-next* 0 "the pc the native call that ends this block returns to, 0 none")
(defparameter *aot-ret-pos* 0 "*rec-pos* right after that call")
(defparameter *aot-ret-pc* 0 "the same of the previous block: the next one written is that pc's, with nothing between")
(defparameter *aot-ret-end* 0 "the .text offset that call returns to")
(defparameter *aot-blocks* 0)
(declaim (type u8 *aot-format* *aot-abi* *aot-standalone*))
(defparameter *aot-format* 0 "object output format: 0 ELF64 (elfout), 1 PE/COFF (coffout), 2 Mach-O 64 (machout)")
(defparameter *aot-abi* 0 "calling convention: 0 host default (SysV/AAPCS64/LP64D), 1 Win64 x64 (RCX/RDX/R8/R9 + XMM0..3, 32B shadow)")
(defparameter *aot-standalone* 0 "1 when --standalone lowers cbc sys K natively to Linux syscalls and emits a zero-runtime ELF (P1+R3)")
(defparameter *aot-bad* 0 "1 once something was refused (said then): no object is written")

(declaim (notinline syslin-reset rec-aot-sys-native idiom-reset rec-aot-try-idiom
                    rec-aot-fp-max rec-aot-fp-reset-fn rec-aot-fp-plan-set rec-aot-fp-widths
                    rec-aot-fp-own-p rec-aot-fp-own rec-aot-fp-live-mask rec-aot-fp-int-in rec-aot-fp-int-out
                    rec-aot-recolour rec-aot-switches rec-aot-switch
                    rec-aot-windows rec-aot-window-weight))
(defun syslin-reset () nil)
(defun rec-aot-sys-native (k) (declare (type u32 k) (ignore k)) nil)
(defun idiom-reset () nil)
(defun rec-aot-try-idiom (pc) (declare (type u64 pc) (ignore pc)) nil)
(defun rec-aot-fp-max () 0)
(defun rec-aot-fp-reset-fn () nil)
(defun rec-aot-fp-widths (i len) (declare (type u64 i len) (ignore i len)) nil)
(defun rec-aot-fp-plan-set (n plan) (declare (type u32 n) (type (simple-array u16 (16)) plan) (ignore n plan)) nil)
(defun rec-aot-fp-own-p (insn) (declare (type u64 insn) (ignore insn)) nil)
(defun rec-aot-fp-own (pc i insn) (declare (type u64 pc insn) (type u32 i) (ignore pc i insn)) nil)
(defun rec-aot-fp-live-mask (x) (declare (type u32 x) (ignore x)) 0)
(defun rec-aot-fp-int-in (g) "guest register G is read as an integer" (declare (type u16 g) (ignore g)) nil)
(defun rec-aot-fp-int-out (g) "guest register G was written in the context" (declare (type u16 g) (ignore g)) nil)
(defun rec-aot-recolour (i j) (declare (type u64 i j) (ignore i j)) 0)
;; tools/cbcaot/switch.lisp: its trees of compares as jumps by a table, and the one at PC
(defun rec-aot-switches (i j) (declare (type u64 i j) (ignore i j)) nil)
(defun rec-aot-switch (pc) (declare (type u64 pc) (ignore pc)) 0)
;; tools/cbcaot/winpass.lisp: the function's known constants and windows, and a window's weight in the frame's plan
(defun rec-aot-windows (lo hi) (declare (type u64 lo hi) (ignore lo hi)) nil)
(defun rec-aot-window-weight (w wt) (declare (type u64 w) (type u32 wt) (ignore w wt)) nil)

(defun aot-word (a)
  "the 64-bit little-endian word at A of this program's flat memory"
  (declare (type u64 a))
  (let ((w 0))
    (declare (type u64 w))
    (dotimes (i 8) (setq w (logior w (ash (mem-read 8 (+ a i)) (* 8 i)))))
    w))

(defun aot-put-word (a w)
  (declare (type u64 a w))
  (dotimes (i 8) (mem-write 8 (+ a i) (ldb (byte 8 (* 8 i)) w)))
  nil)

(defun aot-image-at (addr)
  "where the image's address ADDR sits in this program's flat memory"
  (declare (type u64 addr))
  (+ +aot-load+ (- addr *aot-base*)))

(defun aot-code-p (addr)
  (declare (type u64 addr))
  (and (>= addr *aot-base*) (< addr (+ *aot-base* (* 8 *aot-ncode*))) (= (logand (- addr *aot-base*) 7) 0)))

;; the instruction word the translator reads: the image's, from where it was loaded (cbcx86.lisp's reads
;; the guest's memory, which in the native memory mode is this program's own at the raw address)
(defun rec-fetch (addr)
  (declare (type u64 addr))
  (if (and (>= addr *aot-base*) (< addr (+ *aot-base* (* 8 *aot-words*))))
      (aot-word (aot-image-at addr))
      0))

(defun aot-refuse-start ()
  (setq *aot-bad* 1)
  (host-write-string "cbcaot: "))

(defun aot-strlen (a)
  (declare (type u64 a))
  (let ((n 0))
    (declare (type u32 n))
    (loop (when (or (= (mem-read 8 (+ a n)) 0) (>= n 4096)) (return n)) (setq n (+ n 1)))))

;; (aot-symbol "name" ...): the name's bytes at +aot-names+, then elfout's symbol of them -> its index
(defmacro aot-symbol (name section value size kind global)
  `(progn ,@(loop for c across name for i from 0 collect `(mem-write 8 (+ +aot-names+ ,i) ,(char-code c)))
          (elfout:elf-symbol +aot-names+ ,(length name) ,section ,value ,size ,kind ,global)))

;; the runtime's step entry (tools/cbcaot/runtime.lisp's rec-step), whose C takes the runtime's own prefix,
;; aot, apart from a kit's (tools/cbcaot/CMakeLists.txt)
(defmacro aot-step-symbol ()
  `(aot-symbol "aot_rec_step" elfout:+elf-undef+ 0 0 elfout:+elf-func+ 1))

;; a character's code, as a constant
(defmacro aot-ch (c) (char-code c))

;;; ---- host ELF and ABI facts (derived from src/core/abi.lisp + elfout.lisp) ------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun aot-host-key ()
    "the recompiler's host key when regmap.lisp is loaded, else :x86-64 (standalone aotopt tests)"
    (if (fboundp 'rec-host-key) (rec-host-key) :x86-64))

  (defun aot-host-abi ()
    "the host ABI (src/core/abi.lisp), safe when aot.lisp is loaded standalone without regmap.lisp"
    (if (fboundp 'host-abi) (host-abi) (abi-of-host (aot-host-key))))

  (defun aot-ctx-caller-saved-p ()
    "true when :context or :membase is not callee-saved in the host ABI"
    (if (and (fboundp 'regmap) (boundp '*rec-regmap*) *rec-regmap*)
        (let ((cs (abi (aot-host-abi) :callee-saved)))
          (not (every (lambda (r) (member (symbol-name r) cs :test #'string-equal))
                      (append (regmap :context) (regmap-opt :membase)))))
        nil)))

(defmacro aot-elf-machine ()
  "the object's and the executable's e_machine (derived from elfout's host table)"
  (elfout:elf-arch-fact (aot-host-key) :machine))

(defmacro aot-abs64 ()
  "the relocation of an address in 8 bytes (derived from elfout's host table)"
  (elfout:elf-arch-fact (aot-host-key) :abs64))

(defmacro aot-pad-byte ()
  "the .text alignment padding byte for the current host"
  (elfout:elf-arch-fact (aot-host-key) :pad-byte))

(defmacro aot-ctx-arg-reg ()
  "the host ABI's first integer argument register (receives cpu state)"
  (abi-reg-number (aot-host-abi) (first (abi-args (aot-host-abi) :int))))

(defmacro aot-mem-arg-reg ()
  "the host ABI's second integer argument register (receives membase)"
  (abi-reg-number (aot-host-abi) (second (abi-args (aot-host-abi) :int))))

(defmacro aot-ret-reg ()
  "the host ABI's first integer return register"
  (abi-reg-number (aot-host-abi) (first (abi-results (aot-host-abi) :int))))

(defmacro aot-thunk-max-int-args ()
  "maximum integer register arguments a thunk passes to cbc_aot_call (at most 6)"
  (min 6 (length (abi-args (aot-host-abi) :int))))

(defmacro define-aot-int-reg ()
  (let* ((a (aot-host-abi))
         (regs (mapcar (lambda (r) (abi-reg-number a r)) (abi-args a :int)))
         (last-r (car (last regs))))
    `(defun aot-int-reg (k)
       "host ABI integer argument register K (derived from src/core/abi.lisp)"
       (declare (type u8 k))
       (case k
         ,@(loop for r in (butlast regs) for i from 0 collect `(,i ,r))
         (t ,last-r)))))
(define-aot-int-reg)

(defmacro define-aot-win64-helpers ()
  "host-neutral Win64 ABI dispatch derived from src/core/abi.lisp 'win64; x86-64 emission hooks live in tools/cbcaot/win64-x86.lisp"
  (let* ((has-win64 (fboundp 'rec-aot-emit-win64-thunk))
         (wregs (mapcar (lambda (r) (abi-reg-number 'win64 r)) (abi-args 'win64 :int)))
         (nint (length wregs))
         (last-r (car (last wregs))))
    (if has-win64
        `(progn
           (defun aot-win64-active-p () (= *aot-abi* 1))
           (defun aot-active-thunk-max-int-args ()
             (if (= *aot-abi* 1) ,nint (aot-thunk-max-int-args)))
           (defun aot-win64-int-reg (k)
             (declare (type u8 k))
             (case k
               ,@(loop for r in (butlast wregs) for i from 0 collect `(,i ,r))
               (t ,last-r))))
        `(progn
           (defun aot-win64-active-p () nil)
           (defun aot-active-thunk-max-int-args () (aot-thunk-max-int-args))
           (defun aot-win64-int-reg (k) (declare (type u8 k) (ignore k)) 0)
           (defun rec-aot-win64-hcall-pre () nil)
           (defun rec-aot-win64-hcall-post () nil)
           (defun rec-aot-emit-win64-thunk () (rec-aot-emit-thunk))))))
(define-aot-win64-helpers)

(defmacro aot-with-saved-ctx (&body body)
  "save and restore :context/:membase around BODY when the host ABI marks either caller-saved"
  (if (aot-ctx-caller-saved-p)
      `(progn (rec-aot-hcall-save) ,@body (rec-aot-hcall-restore))
      `(progn ,@body)))

(defmacro aot-emit-reloc (place kind sym addend)
  "emit ELF64 relocation(s) at PLACE of .text for KIND (4 = address, else call) to SYM with ADDEND"
  (let* ((h (aot-host-key))
         (cr (elfout:elf-arch-fact h :call-reloc))
         (ca (elfout:elf-arch-fact h :call-addend))
         (ar (elfout:elf-arch-fact h :addr-reloc))
         (aa (elfout:elf-arch-fact h :addr-addend))
         (alo (elfout:elf-arch-fact h :addr-lo-reloc))
         (pcrel-lo (elfout:elf-arch-fact h :addr-lo-pcrel))
         (vp (gensym "P")) (vk (gensym "K")) (vs (gensym "S")) (va (gensym "A")))
    `(let ((,vp ,place) (,vk ,kind) (,vs ,sym) (,va ,addend))
       (declare (type u32 ,vp ,vs) (type u8 ,vk) (type u64 ,va))
       ,(if alo
            `(if (= ,vk 4)
                 ,(if pcrel-lo
                      `(let ((lbl (elfout:elf-symbol +aot-names+ 0 elfout:+elf-text+ ,vp 0 0 0)))
                         (declare (type u32 lbl))
                         (elfout:elf-reloc elfout:+elf-text+ ,vp ,vs ,ar (ldb (byte 64 0) (+ ,va ,aa)))
                         (elfout:elf-reloc elfout:+elf-text+ (+ ,vp 4) lbl ,alo 0))
                      `(progn (elfout:elf-reloc elfout:+elf-text+ ,vp ,vs ,ar (ldb (byte 64 0) (+ ,va ,aa)))
                              (elfout:elf-reloc elfout:+elf-text+ (+ ,vp 4) ,vs ,alo (ldb (byte 64 0) (+ ,va ,aa)))))
                 (elfout:elf-reloc elfout:+elf-text+ ,vp ,vs ,cr (ldb (byte 64 0) (+ ,va ,ca))))
            `(elfout:elf-reloc elfout:+elf-text+ ,vp ,vs (if (= ,vk 4) ,ar ,cr)
                               (ldb (byte 64 0) (+ ,va (if (= ,vk 4) ,aa ,ca)))))
       nil)))

(defmacro aot-host-is (k)
  "compile-time predicate: true when the recompiler's host key is K"
  (eq (aot-host-key) k))

(defun aot-text-align (n)
  "pad .text with the host's pad byte to the next multiple of N"
  (declare (type u32 n))
  (loop while (/= (logand elfout:*elf-ntext* (- n 1)) 0) do (elfout:elf-text-byte (aot-pad-byte)))
  nil)

(defun aot-text-nop-align (n)
  "pad .text with executable NOP instructions up to the next multiple of N (safe for fallthrough into loop headers)"
  (declare (type u32 n))
  (let ((rem (logand (- n (logand elfout:*elf-ntext* (- n 1))) (- n 1))))
    (declare (type u32 rem))
    (when (> rem 0)
      (cond ((aot-host-is :x86-64)
             (loop while (> rem 0) do
               (cond ((>= rem 8)
                      (elfout:elf-text-byte #x0F) (elfout:elf-text-byte #x1F)
                      (elfout:elf-text-byte #x84) (elfout:elf-text-byte #x00)
                      (elfout:elf-text-byte #x00) (elfout:elf-text-byte #x00)
                      (elfout:elf-text-byte #x00) (elfout:elf-text-byte #x00)
                      (setq rem (- rem 8)))
                     ((>= rem 4)
                      (elfout:elf-text-byte #x0F) (elfout:elf-text-byte #x1F)
                      (elfout:elf-text-byte #x40) (elfout:elf-text-byte #x00)
                      (setq rem (- rem 4)))
                     ((>= rem 2)
                      (elfout:elf-text-byte #x66) (elfout:elf-text-byte #x90)
                      (setq rem (- rem 2)))
                     (t
                      (elfout:elf-text-byte #x90)
                      (setq rem (- rem 1))))))
            ((aot-host-is :a64)
             (loop while (>= rem 4) do
               (elfout:elf-text-byte #x1F) (elfout:elf-text-byte #x20)
               (elfout:elf-text-byte #x03) (elfout:elf-text-byte #xD5)
               (setq rem (- rem 4))))
            (t
             (loop while (>= rem 4) do
               (elfout:elf-text-byte #x13) (elfout:elf-text-byte #x00)
               (elfout:elf-text-byte #x00) (elfout:elf-text-byte #x00)
               (setq rem (- rem 4)))))))
  nil)

(defun aot-reloc (place kind sym)
  "emit ELF64 relocation(s) at PLACE of .text for KIND (0 call, 4 address) to SYM"
  (declare (type u32 place sym) (type u8 kind))
  (aot-emit-reloc place kind sym 0)
  nil)

(defun aot-jump-write (at target)
  "patch the branch word at AT of .text to TARGET (an offset in .text)"
  (declare (type u32 at target))
  (let* ((w (logior (mem-read 8 (+ +aot-text+ at)) (ash (mem-read 8 (+ +aot-text+ at 1)) 8)
                    (ash (mem-read 8 (+ +aot-text+ at 2)) 16) (ash (mem-read 8 (+ +aot-text+ at 3)) 24)))
         (r (rec-aot-patch-branch w at target)))
    (declare (type u64 w r))
    (if (/= (ash r -32) 0)
        (progn (aot-refuse-start) (host-write-string "the branch at .text+") (host-write-hex at 8)
               (host-write-string " to .text+") (host-write-hex target 8) (host-write-string " is ")
               (host-write-udec (if (>= target at) (- target at) (- at target)))
               (host-write-string " bytes away, past the branch's reach") (host-newline))
        (dotimes (i 4) (mem-write 8 (+ +aot-text+ at i) (ldb (byte 8 (* 8 i)) r)))))
  nil)

;; A call effect of the bitcode (a DEFCALL of its state: sys's cbc-sys, src/isa/cbc/sys.lisp) is a plan's
;; call of the call's entry (gen.lisp, rec-emit-call), which the runtime defines under its prefix, aot, as it
;; defines the step: the object names it so (aot_cbc_sys), one symbol for each entry it calls
(declaim (type (simple-array u32 (16)) *aot-call-sym*))
(defparameter *aot-call-sym* (make-array 16 :element-type '(unsigned-byte 32) :initial-element 0)
  "each call effect's symbol, 0 before its first call")

(defmacro aot-call-symbol (addr)
  "the symbol of the call effect whose entry is at ADDR in this program -> its index, 0 for no call of the bitcode's"
  (let ((calls (loop for c in (core::all-calls)
                     when (eq (core::call-state-type c) 'isa.cbc::cbc) collect c)))
    (when (> (length calls) 16)
      (error "aot-call-symbol: the bitcode has ~D call effects, past the 16 of *aot-call-sym*" (length calls)))
    `(cond ,@(loop for c in calls for i from 0
                   collect `((= ,addr (entry-address ,(core::call-name c)))
                             (when (= (aref *aot-call-sym* ,i) 0)
                               (setf (aref *aot-call-sym* ,i)
                                     (aot-symbol ,(concatenate 'string "aot_" (core::call-c-name c))
                                                 elfout:+elf-undef+ 0 0 elfout:+elf-func+ 1)))
                             (aref *aot-call-sym* ,i)))
           (t 0))))

;;; ---- the image ---------------------------------------------------------------------------------

(defun aot-load (arg)
  "the image named by command-line argument ARG into the flat memory -> 1, or 0 after saying why"
  (declare (type u32 arg))
  (let ((n (lib::host-arg arg +aot-stage+ 4000)))
    (when (<= n 0)
      (aot-refuse-start) (host-write-string "usage: cbcaot IMAGE > OBJECT, IMAGE made by xcc --native --exe")
      (host-newline)
      (return-from aot-load 0))
    (let ((h (lib::host-file-open +aot-stage+ (wrap 32 n))))
      (when (< h 0)
        (aot-refuse-start) (host-write-string "the image does not open") (host-newline)
        (return-from aot-load 0))
      (let ((size (lib::host-file-size h)))
        (when (or (< size +aot-head+) (/= (lib::host-file-read h 0 +aot-stage+ +aot-head+) +aot-head+))
          (aot-refuse-start) (host-write-string "the image is shorter than its header of fourteen words")
          (host-newline) (lib::host-file-close h)
          (return-from aot-load 0))
        (let ((magic (aot-word +aot-stage+)) (flags (aot-word (+ +aot-stage+ 32))))
          (setq *aot-base* (aot-word (+ +aot-stage+ 8)) *aot-entry* (aot-word (+ +aot-stage+ 16))
                *aot-words* (aot-word (+ +aot-stage+ 24)) *aot-tls-size* (aot-word (+ +aot-stage+ 40))
                *aot-tls-init* (aot-word (+ +aot-stage+ 48)) *aot-tls-init-size* (aot-word (+ +aot-stage+ 56))
                *aot-bss* (aot-word (+ +aot-stage+ 64)) *aot-hosts* (aot-word (+ +aot-stage+ 72))
                *aot-nhosts* (aot-word (+ +aot-stage+ 80)) *aot-ncode* (aot-word (+ +aot-stage+ 88))
                *aot-nsyms* (aot-word (+ +aot-stage+ 104)) *aot-flags* flags)
          (cond ((/= magic +aot-magic+)
                 (aot-refuse-start) (host-write-string "the image starts with ") (host-write-hex magic 16)
                 (host-write-string ", not xcc --exe's magic CBCEXE04") (host-newline))
                ((/= (logand flags 1) 1)
                 (aot-refuse-start)
                 (host-write-string "the image is in the bitcode's own memory (flags 0): an object takes one made with xcc --native")
                 (host-newline))
                ((or (< size (+ +aot-head+ (* 8 *aot-words*))) (> *aot-ncode* *aot-words*)
                     (> (* 8 *aot-words*) (- +aot-text+ +aot-load+))
                     (> (* 4 *aot-ncode*) (- +aot-mark+ +aot-inner+))
                     (> (- size (+ +aot-head+ (* 8 *aot-words*))) (- +aot-load+ +aot-syms+))
                     (< *aot-base* #x10000) (/= (logand *aot-base* #xFFF) 0)
                     (>= (+ *aot-base* (* 8 *aot-words*) *aot-bss*) #x80000000))
                 (aot-refuse-start) (host-write-string "the image's words (") (host-write-udec *aot-words*)
                 (host-write-string ", ") (host-write-udec *aot-ncode*)
                 (host-write-string " of code) and its symbols do not fit its file of ") (host-write-udec size)
                 (host-write-string " bytes, this tool's room or the addresses from 2^16 to 2^31 from its base, on a page, ")
                 (host-write-hex *aot-base* 8) (host-newline))
                ((/= (lib::host-file-read h +aot-head+ +aot-load+ (wrap 32 (* 8 *aot-words*))) (* 8 *aot-words*))
                 (aot-refuse-start) (host-write-string "the image's words do not read") (host-newline))
                (t
                 (let ((rest (- size (+ +aot-head+ (* 8 *aot-words*)))))
                   (setq *aot-rest-size* (if (> rest 0) rest 0))
                   (when (> rest 0)
                     (lib::host-file-read h (+ +aot-head+ (* 8 *aot-words*)) +aot-syms+ (wrap 32 rest))))))
          (lib::host-file-close h)
          (if (= *aot-bad* 0) 1 0))))))

;;; ---- where blocks start ----------------------------------------------------------------------------

(defun aot-mark (addr)
  (declare (type u64 addr))
  (when (aot-code-p addr)
    (let ((m (+ +aot-mark+ (floor (- addr *aot-base*) 8))))
      (declare (type u64 m))
      (mem-write 8 m (logior (mem-read 8 m) 1))))
  nil)

(defun aot-mark-ext (addr)
  "a block starts at ADDR and may be entered from outside its function's frame (bit 0 | bit 4)"
  (declare (type u64 addr))
  (when (aot-code-p addr)
    (let ((m (+ +aot-mark+ (floor (- addr *aot-base*) 8))))
      (declare (type u64 m))
      (mem-write 8 m (logior (mem-read 8 m) 17))))
  nil)

(defun aot-mark-loop (addr)
  "a block starts at ADDR and is a backward-branch loop header (bit 0 | bit 5)"
  (declare (type u64 addr))
  (when (aot-code-p addr)
    (let ((m (+ +aot-mark+ (floor (- addr *aot-base*) 8))))
      (declare (type u64 m))
      (mem-write 8 m (logior (mem-read 8 m) 33))))
  nil)

(defun aot-mark-taken (addr)
  "a block starts at ADDR, an address the code or the data holds: a host may be given it (aot-fns; bit 0 | 1 | 4)"
  (declare (type u64 addr))
  (when (aot-code-p addr)
    (let ((m (+ +aot-mark+ (floor (- addr *aot-base*) 8))))
      (declare (type u64 m))
      (mem-write 8 m (logior (mem-read 8 m) 19))))
  nil)

(defun aot-taken-p (addr)
  (declare (type u64 addr))
  (and (aot-code-p addr) (/= (logand (mem-read 8 (+ +aot-mark+ (floor (- addr *aot-base*) 8))) 2) 0)))

(defun aot-mark-dispatched (addr)
  "a block at ADDR is target_fn of a CBCDISP1 dispatch descriptor, patched at ext+0 at startup (bit 0|1|4|7)"
  (declare (type u64 addr))
  (when (aot-code-p addr)
    (let ((m (+ +aot-mark+ (floor (- addr *aot-base*) 8))))
      (declare (type u64 m))
      (mem-write 8 m (logior (mem-read 8 m) 147))))
  nil)

(defun aot-dispatched-p (addr)
  "true if ADDR is a CBCDISP1 dispatch target whose ext+0 entry may be patched at load time (bit 7)"
  (declare (type u64 addr))
  (and (aot-code-p addr) (/= (logand (mem-read 8 (+ +aot-mark+ (floor (- addr *aot-base*) 8))) 128) 0)))

(defun rec-aot-split-p (addr)
  "true if ADDR is a clean zero-temp AOT block split point (bit 6 of +aot-mark+)"
  (declare (type u64 addr))
  (and (aot-code-p addr) (/= (logand (mem-read 8 (+ +aot-mark+ (floor (- addr *aot-base*) 8))) 64) 0)))

(defun aot-sym-next (at)
  "the symbol table's entry after the one at AT: its value, flags, name length, signature length, then the
   name and the signature, each to a multiple of 8 (tools/xcc/main.c)"
  (declare (type u64 at))
  (+ at 32 (* 8 (ceiling (aot-word (+ at 16)) 8)) (* 8 (ceiling (aot-word (+ at 24)) 8))))

(defun aot-mark-all ()
  "every code word a block starts at, plus external-entry (bit 4) and loop-header (bit 5) classification"
  (dotimes (i *aot-ncode*) (mem-write 8 (+ +aot-mark+ i) 0))
  (aot-mark-ext *aot-entry*)
  (let ((at +aot-syms+))
    (declare (type u64 at))
    (dotimes (k *aot-nsyms*)
      (when (= (logand (aot-word (+ at 8)) 1) 1)
        (aot-mark-ext (aot-word at))
        (when (aot-code-p (aot-word at))
          (let ((m (+ +aot-mark+ (floor (- (aot-word at) *aot-base*) 8))))
            (declare (type u64 m))
            (mem-write 8 m (logior (mem-read 8 m) 4)))))
      (setq at (aot-sym-next at))))
  (let ((fn-lo 0) (fn-hi 0))
    (declare (type u64 fn-lo fn-hi))
    (dotimes (i *aot-words*)
      (let* ((pc (+ *aot-base* (* 8 i))) (w (aot-word (+ +aot-load+ (* 8 i)))) (op (ldb (byte 8 56) w))
             (imm (wrap 64 (sext 32 (ldb (byte 32 0) w)))))
        (declare (type u64 pc w imm) (type u8 op))
        (if (< i *aot-ncode*)
            (progn
              (when (/= (logand (mem-read 8 (+ +aot-mark+ i)) 4) 0)
                (setq fn-lo pc fn-hi (+ *aot-base* (* 8 (aot-fn-end i)))))
              (cond ((or (and (>= op #x30) (<= op #x32)) (= op #x38)) ; br bnz bz tail
                     (let ((tgt (wrap 64 (+ pc imm))))
                       (declare (type u64 tgt))
                       (if (and (>= tgt fn-lo) (< tgt fn-hi))
                           (if (<= tgt pc) (aot-mark-loop tgt) (aot-mark tgt))
                           (aot-mark-ext tgt))))
                    ((= op #x33)                     ; call: target & return continuation are external
                     (aot-mark-ext (wrap 64 (+ pc imm)))
                     (aot-mark-ext (+ pc 8)))
                    ((= op #x34)                     ; callr: return continuation is external
                     (aot-mark-ext (+ pc 8)))
                    ((= op #x37)                     ; hcall ends its block; continuation external
                     (aot-mark-ext (+ pc 8)))
                    ((or (= op #x36) (>= op #x51))
                     (aot-mark-ext (+ pc 8))
                     (when (and (= op #x36) (= *aot-entry* 0))
                       ;; the host's resolute answers sys in the bitcode's own memory, a host program's flat one
                       (aot-refuse-start) (host-write-string "the image has no entry and calls the bitcode's sys at ")
                       (host-write-hex pc 8)
                       (host-write-string ": an image the host enters calls the host's functions instead") (host-newline)))
                    ((= op #x1A) (aot-mark-taken imm)))) ; li of an address in the code
            (aot-mark-taken w)))))
  ;; Scan .data for CBCDISP1 load-time dispatch descriptors (struct cbc_dispatch_desc: 11 u64 words):
  ;; only those target_fn entries are patched at ext+0 at startup and require the ext+0 unwind jump.
  (let ((i *aot-ncode*))
    (declare (type u64 i))
    (loop while (<= (+ i 11) *aot-words*)
          do (if (and (= (aot-word (+ +aot-load+ (* 8 i))) #x3150534944434243)
                      (= (aot-word (+ +aot-load+ (* 8 (+ i 1)))) #x5245564C4F534552)
                      (= (logand (aot-word (+ +aot-load+ (* 8 (+ i 2)))) #xFFFFFFFF) 1)
                      (= (aot-word (+ +aot-load+ (* 8 (+ i 10)))) 0))
                 (progn
                   (aot-mark-dispatched (aot-word (+ +aot-load+ (* 8 (+ i 3)))))
                   (setq i (+ i 11)))
                 (setq i (+ i 1)))))
  nil)

;;; ---- the calls' native frames ----------------------------------------------------------------------
;;; On a host with native calls (rec-aot-native-call-p; the others go on by jumps) a call of the bitcode is the
;;; host's call and jr r254 its return. That is right where a function returns to the address it was called with.
;;; aot-fn-shape proves it of a function's words, by what they do with the link (r254) and the stack pointer:
;;;
;;;   KEPT   The function writes r254 only by its calls and by the load of the word its first two put there
;;;          (`addi r255, r255, -FRAME`, `st64 r254, 0(r255)`), right before `addi r255, r255, FRAME` and
;;;          `jr r254`; it writes r255 nowhere else, reads r254 nowhere else, makes no store at [r255] by name,
;;;          and control neither enters it but by its first word nor leaves it but by calls and returns. A `tail`
;;;          stands where that jr does, its callee's return the function's own.
;;;          Then the native return address is the return address: its return is the host's, the store
;;;          and the load of r254 are emptied, and the caller writes the return pc to its place in the frame
;;;          (SLOT: a function control never comes back into, without calls or setjmp, needs none).
;;;          A function without a frame whose way out is a tail knows its return address by its caller alone, who
;;;          puts it where that callee takes it: SLOT is the callee's (aot-tails-settle). Two callees that take it
;;;          at two places, one that is not kept, or a host call on the way, which may run other functions over the
;;;          place, and it is not KEPT.
;;;   not    r254 stays in the state: every call of it, and of its own, stores it there; the entry pushes it, and
;;;          its return compares (the slow return, by cbc_aot_table, where they differ).
;;;
;;; Native frames may be dropped under a function still running: the native stack at its limit, a jump out of a
;;; function (longjmp). Control then comes back by cbc_aot_table, which says what the block's function needs: a
;;; kept one's frame is made again from the return address at [r255] (the go stub, emitx86.lisp). The words of
;;; cbc_aot_table and these stubs are the only ways into the middle of a function from outside of it.

(defun aot-fn-start-p (addr)
  "true when ADDR is a function's first word"
  (declare (type u64 addr))
  (and (aot-code-p addr) (/= (logand (mem-read 8 (+ +aot-mark+ (floor (- addr *aot-base*) 8))) 4) 0)))

;; what the calls know of the function whose first word is at ADDR: bit 0 kept, bit 1 its first two words are
;; the frame's, bit 2 control may come back into it (it makes calls, or bit 3) or it ends in a tail, bit 3 its code holds
;; an address inside itself (setjmp), bit 4 aot-calls-order's, bits 5 and 6 the order of blocks' (aot-cold-words; at every
;; word), bits 7 and 23 aot-args-all's; from bit 8 FRAME (12 bits), in 8 bytes; from bit 20 how many of r0 to r2 its type
;; has for arguments (2 bits: aot-arities); bit 22 it has no frame and ends in a tail, FRAME its callees'; from bit 24
;; the bytes from its first to its entry for direct calls (8 bits); from bit 32 its NEED (10 bits), the native stack its
;; calls without a test take, in 8 bytes; bit 42 calls by name hand it ARGS, from bit 43 (3 bits: aot-call-args); from
;; bit 46 its ORDER (17 bits), 0 none; bit 63 its type gives no result (aot-arities)
(defconstant +aot-no-result+ #x8000000000000000 "aot-fn-word's bit 63")
(defconstant +aot-bare-tail+ #x400000 "aot-fn-word's bit 22")
(defun aot-fn-word (addr)
  (declare (type u64 addr))
  (aot-word (+ +aot-fn+ (- addr *aot-base*))))

(defun aot-no-result-p (addr)
  "true when the type of the function at ADDR has no result"
  (declare (type u64 addr))
  (and (aot-fn-start-p addr) (/= (logand (aot-fn-word addr) +aot-no-result+) 0)))

(defun aot-fn-head-set (addr n)
  "N bytes come before the entry for direct calls of the function at ADDR"
  (declare (type u64 addr) (type u32 n))
  (when (> n 255)
    (aot-refuse-start) (host-write-string "the function at ") (host-write-hex addr 8)
    (host-write-string " has ") (host-write-udec n) (host-write-string " bytes before its entry, past 255")
    (host-newline))
  (aot-put-word (+ +aot-fn+ (- addr *aot-base*))
                (logior (logandc2 (aot-fn-word addr) (ash #xFF 24)) (ash (logand n #xFF) 24)))
  nil)

(defun aot-fn-slot (word)
  "the frame bytes of the function of WORD (aot-fn-word) whose return address its callers put at [r255] - these;
   0 for one that takes none"
  (declare (type u64 word))
  (if (or (= (logand word 7) 7) (= (logand word (logior +aot-bare-tail+ 1)) (logior +aot-bare-tail+ 1)))
      (* 8 (wrap 32 (ldb (byte 12 8) word)))
      0))

(declaim (type u8 *aot-fn-kept* *aot-fn-inside* *aot-fn-bare*) (type u32 *aot-fn-slot*))
(defparameter *aot-fn-bare* 0 "1: the frame's function has no frame of its own, *aot-fn-slot* its tails' callees'")
(defparameter *aot-fn-kept* 0 "1: the frame's function returns to the address it was called with (KEPT)")
(defparameter *aot-fn-slot* 0 "its frame's bytes when its return address is at [r255], else 0")
(defparameter *aot-fn-inside* 0 "1: its code holds an address inside itself: a jr may be a longjmp to another run of it")

(defconstant +aot-w-frame+ #x1C0000FF00FF0000 "addi r255, r255, 0")
(defconstant +aot-w-put-lr+ #x2130000000FF00FE "st64 r254, 0(r255)")
(defconstant +aot-w-get-lr+ #x203000FE00FF0000 "ld64 r254, 0(r255)")
(defconstant +aot-w-ret+ #x3500000000FE0000 "jr r254")

(defun aot-raw-word (i)
  "code word I, 0 where aotopt emptied it"
  (declare (type u64 i))
  (if (/= (logand (mem-read 8 (+ +aot-mark+ i)) 8) 0) 0 (aot-word (+ +aot-load+ (* 8 i)))))

(defun aot-goes-to (addr)
  "control may come to ADDR from elsewhere than the word before it (aot-calls-targets)"
  (declare (type u64 addr))
  (when (and (aot-code-p addr) (= (logand (- addr *aot-base*) 7) 0))
    (mem-write 32 (+ +aot-inner+ (* 4 (floor (- addr *aot-base*) 8))) 1))
  nil)

(defun aot-calls-targets ()
  "note in +aot-inner+, free until the blocks are written, each word that a branch, a word of the data (a switch's
   table) or an address the same function's code holds (setjmp) names. A block starts at more places: an integer
   of some other function that falls on a code word is no way in"
  (let ((lo 0) (hi 0))
    (declare (type u64 lo hi))
    (dotimes (i *aot-words*)
      (let* ((pc (+ *aot-base* (* 8 i))) (w (aot-word (+ +aot-load+ (* 8 i)))) (op (ldb (byte 8 56) w))
             (imm (wrap 64 (sext 32 (ldb (byte 32 0) w)))))
        (declare (type u64 pc w imm) (type u8 op))
        (cond ((>= i *aot-ncode*) (aot-goes-to w))
              (t (when (/= (logand (mem-read 8 (+ +aot-mark+ i)) 4) 0)
                   (setq lo pc hi (+ *aot-base* (* 8 (aot-fn-end i)))))
                 (cond ((or (and (>= op #x30) (<= op #x33)) (= op #x38)) (aot-goes-to (wrap 64 (+ pc imm))))
                       ((and (= op #x1A) (>= imm lo) (< imm hi)) (aot-goes-to imm))))))))
  nil)

(defun aot-inner-word-p (i)
  "true when only the word before it goes on to code word I (aot-calls-targets)"
  (declare (type u64 i))
  (= (mem-read 32 (+ +aot-inner+ (* 4 i))) 0))

(defun aot-way-out-p (w)
  "is W what ends a function after its frame: jr r254, or a tail?"
  (declare (type u64 w))
  (or (= w +aot-w-ret+) (= (ldb (byte 8 56) w) #x38)))

(defun aot-fn-shape (lo hi)
  "what the calls know of the function of code words LO to HI by its own words (aot-fn-word)"
  (declare (type u64 lo hi))
  (let* ((w0 (aot-raw-word lo)) (frame (logand (- #x10000 (logand w0 #xFFFF)) #xFFFF))
         (slot (if (and (< (+ lo 1) hi) (= (logandc2 w0 #xFFFF) +aot-w-frame+) (<= 8 frame #x7FF8) (= (logand frame 7) 0)
                        (= (aot-raw-word (+ lo 1)) +aot-w-put-lr+) (aot-inner-word-p (+ lo 1)))
                   1 0))
         (leave (logior +aot-w-frame+ frame))
         (kept 1) (calls 0) (unread 0) (inside 0) (last 0) (tails 0) (host 0) (i (if (= slot 1) (+ lo 2) lo)))
    (declare (type u64 w0 frame leave i) (type u8 slot kept calls unread inside last tails host))
    (loop while (< i hi) do
      (let* ((w (aot-word (+ +aot-load+ (* 8 i)))) (op (ldb (byte 8 56) w)) (step 1)
             (emptied (/= (logand (mem-read 8 (+ +aot-mark+ i)) 8) 0)))
        (declare (type u64 w) (type u8 op step))
        (unless emptied
          (setq last op)
          (cond
            ;; the frame's end: r254 back, r255 back, the return or the tail
            ((and (= slot 1) (= w +aot-w-get-lr+) (< (+ i 2) hi)
                  (= (aot-raw-word (+ i 1)) leave) (aot-inner-word-p (+ i 1))
                  (aot-way-out-p (aot-raw-word (+ i 2))) (aot-inner-word-p (+ i 2)))
             (setq step 3 last #x35)
             (when (/= (aot-raw-word (+ i 2)) +aot-w-ret+) (setq tails 1)))
            ;; without the load: right only where no call wrote r254
            ((and (= slot 1) (= w leave) (< (+ i 1) hi)
                  (aot-way-out-p (aot-raw-word (+ i 1))) (aot-inner-word-p (+ i 1)))
             (setq step 2 unread 1 last #x35)
             (when (/= (aot-raw-word (+ i 1)) +aot-w-ret+) (setq tails 1)))
            ((= w +aot-w-ret+)
             (when (= slot 1) (setq kept 0)))
            ((or (= op #x33) (= op #x34))
             (setq calls 1)
             (when (or (>= (+ i 1) hi) (and (= op #x34) (= (ldb (byte 8 16) w) 254)))
               (setq kept 0)))
            ((and (>= op #x30) (<= op #x32))
             (let ((to (+ (* 8 i) (sext 32 (ldb (byte 32 0) w)))))
               (declare (type (signed-byte 64) to))
               (when (or (< to (* 8 lo)) (>= to (* 8 hi)) (/= (logand to 7) 0)
                         (and (= slot 1) (= to (* 8 lo)))
                         (and (/= op #x30) (= (ldb (byte 8 32) w) 254)))
                 (setq kept 0))))
            ((= op #x38)
             (setq tails 1)
             (when (= slot 1) (setq kept 0)))
            (t
             (when (or (= op #x36) (= op #x37)) (setq host 1))
             (when (= op #x1A)
               (let ((at (wrap 64 (sext 32 (ldb (byte 32 0) w)))))
                 (declare (type u64 at))
                 (when (and (aot-code-p at) (> at (+ *aot-base* (* 8 lo))) (< at (+ *aot-base* (* 8 hi))))
                   (setq inside 1))))
             (when (or (>= (ldb (byte 8 32) w) 254) (>= (ldb (byte 8 16) w) 254) (>= (ldb (byte 8 0) w) 254))
               (let ((k (aot-lv-insn w)))
                 (declare (type u32 k))
                 (when (/= k 0)
                   (aot-lv-uses k w)
                   (when (logbitp 62 (aref *aot-lv-bits* 3)) (setq kept 0))
                   (aot-lv-defs k w)
                   (when (/= (ash (aref *aot-lv-bits* 3) -62) 0) (setq kept 0))))
               ;; a store or an atomic at [r255], the return address's place, by name
               (when (and (>= op #x21) (<= op #x29) (/= op #x22) (= (ldb (byte 8 16) w) 255)
                          (or (/= op #x21) (< (logand (+ (ldb (byte 16 32) w) 7) #xFFFF) 15)))
                 (setq kept 0))))))
        (setq i (+ i step))))
    ;; the last word must not go on to the next function's
    (unless (or (= last #x30) (= last #x35) (= last #x38) (= last #x3F)) (setq kept 0))
    (when (or (and (= calls 1) (= unread 1)) (and (= (logior calls inside (logand tails host)) 1) (= slot 0)))
      (setq kept 0))
    ;; a tail reads the return address, so its function's frame has a place for it as one with calls has
    (logior kept (ash slot 1) (ash (logior calls inside (logand tails slot)) 2) (ash inside 3)
            (if (and (= tails 1) (= slot 0)) +aot-bare-tail+ 0) (if (= slot 1) (ash frame 5) 0))))

(defun aot-tail-slot (f)
  "where the callees of the tails of the function at code word F, one without a frame, take the return address: the
   frame bytes, 0 none of them so far, 1 at two places or not at all"
  (declare (type u64 f))
  (let ((slot 0))
    (declare (type u32 slot))
    (loop for i from f below (aot-fn-end f)
          do (let ((w (aot-raw-word i)))
               (declare (type u64 w))
               (when (= (ldb (byte 8 56) w) #x38)
                 (let ((to (wrap 64 (+ *aot-base* (* 8 i) (sext 32 (ldb (byte 32 0) w))))))
                   (declare (type u64 to))
                   (when (or (not (aot-fn-start-p to)) (aot-dispatched-p to) (not (logbitp 0 (aot-fn-word to))))
                     (return-from aot-tail-slot 1))
                   (let ((s (aot-fn-slot (aot-fn-word to))))
                     (declare (type u32 s))
                     (when (/= s 0)
                       (when (and (/= slot 0) (/= slot s)) (return-from aot-tail-slot 1))
                       (setq slot s)))))))
    slot))

(defun aot-tails-settle ()
  "SLOT of each function without a frame that ends in a tail is its callees', or it is not KEPT: until none changes.
   Each goes from no SLOT to one, and from KEPT to not, once"
  (let ((again 1))
    (declare (type u8 again))
    (loop while (= again 1)
          do (setq again 0)
             (dotimes (f *aot-ncode*)
               (when (/= (logand (mem-read 8 (+ +aot-mark+ f)) 4) 0)
                 (let* ((at (+ +aot-fn+ (* 8 f))) (word (aot-word at)))
                   (declare (type u64 at word))
                   (when (= (logand word (logior +aot-bare-tail+ 1)) (logior +aot-bare-tail+ 1))
                     (let ((s (aot-tail-slot f)))
                       (declare (type u32 s))
                       (cond ((= s 1)
                              (aot-put-word at (logandc2 word 1)) (setq again 1))
                             ((/= s (aot-fn-slot word))
                              (aot-put-word at (logior (logandc2 word #xFFF00) (ash s 5))) (setq again 1))))))))))
  nil)

(defun aot-fn-entered-inside (to)
  "a branch or a call goes to code word TO, no function's first: its function is not kept"
  (declare (type u64 to))
  (let ((i to))
    (declare (type u64 i))
    (loop while (and (> i 0) (= (logand (mem-read 8 (+ +aot-mark+ i)) 4) 0)) do (setq i (- i 1)))
    (when (/= (logand (mem-read 8 (+ +aot-mark+ i)) 4) 0)
      (let ((at (+ +aot-fn+ (* 8 i))))
        (declare (type u64 at))
        (aot-put-word at (logandc2 (aot-word at) 1)))))
  nil)

;;; A native call takes 8 bytes of the host's stack, 8 more where the callee pushes its link, and the stack a run may
;;; take ends at a limit the enter stub sets. A call need not test it where the calls below it are bounded: one that
;;; goes to a function whose own calls were all numbered before it (ORDER: a depth-first walk of the calls numbers
;;; each function after those it calls, but for the calls back to one the walk is still in, which every cycle has)
;;; and that takes no more than +aot-need-max+ without a test (NEED). The limit leaves that room under it
;;; (emitx86.lisp, +aot-native-room+). Every other call tests: the calls back, those through a pointer.

(defconstant +aot-need-max+ #x3FF "the most 8-byte words of native stack calls without a test take below one that has it")
(defconstant +aot-order-max+ #x3FFFF)

(defun aot-call-free-p (from to)
  "true when a call by the function of word FROM (aot-fn-word) to that of word TO needs no test of the native stack"
  (declare (type u64 from to))
  (let ((n (ldb (byte 17 46) to)))
    (declare (type u64 n))
    (and (/= n 0) (< n (ldb (byte 17 46) from)) (< (+ (ldb (byte 10 32) to) 2) +aot-need-max+))))

;;; A call by name of a KEPT function hands over r0 to r2 in host registers, of these those the callee reads (ARGS, by
;;; its liveness): the first registers a function's frame borrows for its aliases (aot-arg-reg), so where the caller and
;;; the callee both hold such a register it is in place already. Every other way in (C, a call through a pointer, the
;;; table) has them in the state, and the function's first bytes, before its entry for direct calls, load them.
;;; The convention has r0 to r7 live at every call; what a callee reads depends on what its own callees read. ARGS starts
;;; with none and only grows: aot-calls-order's walk works it out for a function after those it calls, and where one of
;;; these comes after it, in a cycle, or has grown since, aot-args-all does it again, until none grows. A call through a
;;; pointer reads all by the convention; but no function reads more than its type has, which the image's symbols say.

(defconstant +aot-nargs+ 3 "the registers of the convention's arguments that calls hand over in the host's")

(defmacro aot-extra-alias-cap ()
  "maximum extra function-frame GPR aliases borrowed from the tail of *rec-scratch* on this host"
  (cond ((aot-host-is :x86-64) 4)
        ((aot-host-is :a64) 6)
        ((aot-host-is :rv64) 5)
        (t 0)))

(defmacro aot-arg-reg (g) "the host register r0, r1 or r2 is handed over in" `(aref *rec-scratch* (- +rec-nscratch+ 1 ,g)))

;; A native return leaves r0 in the register that r0 is handed over in, whoever called: *rec-aot-result-reg*. A block after
;; a call finds it there, by the return and by the table (the stubs load it from the state: emitx86.lisp). What the return
;; does not go to a caller of the image's code for, the frame made again and the slow way, stores it.
(defmacro aot-args-p ()
  "does this host have registers to hand arguments over in? Its calls are native, its frames borrow enough of them"
  `(and (rec-aot-native-call-p) (>= (aot-extra-alias-cap) +aot-nargs+) (>= +rec-nscratch+ (+ 4 +aot-nargs+))))

(declaim (type u8 *aot-args-on*))
(defparameter *aot-args-on* 0 "1 from aot-calls-plan on, where the functions' words hold ARGS and this host hands them over")

(defun aot-call-args (target)
  "the registers, a bit each of r0 to r2, that a call by name hands the function at TARGET in the host's: all it reads of
   the three; 8 where it takes them in the state"
  (declare (type u64 target))
  (let ((word (if (and (= *aot-args-on* 1) (aot-fn-start-p target)) (aot-fn-word target) 0)))
    (declare (type u64 word))
    (if (logbitp 42 word) (wrap 8 (ldb (byte 3 43) word)) 8)))

(defun aot-fn-args-set (f)
  "ARGS of the function at code word F by those of its callees so far -> 1 when they grew"
  (declare (type u64 f))
  (let* ((at (+ +aot-fn+ (* 8 f))) (pc (+ *aot-base* (* 8 f))) (was (aot-word at)) (m 0))
    (declare (type u64 at pc was m))
    (when (= (aot-call-args pc) 8) (return-from aot-fn-args-set 0))
    (aot-live-fn f (aot-fn-end f))
    (dotimes (g (ldb (byte 2 20) was)) (when (aot-live-at-p pc g) (setq m (logior m (ash 1 g)))))
    (aot-put-word at (logior was (ash m 43)))
    (if (/= (aot-word at) was) 1 0)))

(defconstant +aot-grown+ #x800000 "aot-args-all's: the function's ARGS grew in the round before")
(defconstant +aot-grows+ #x80 "the same in this round")

(defun aot-args-again-p (f first)
  "is ARGS of the function at code word F to be worked out again: does it call one that has grown since, or, in the
   FIRST round, one that the walk came to the end of after F?"
  (declare (type u64 f) (type u8 first))
  (let ((own (ldb (byte 17 46) (aot-word (+ +aot-fn+ (* 8 f))))))
    (declare (type u64 own))
    (loop for i from f below (aot-fn-end f)
          do (let ((w (aot-raw-word i)))
               (declare (type u64 w))
               (when (or (= (ldb (byte 8 56) w) #x33) (= (ldb (byte 8 56) w) #x38))
                 (let ((to (wrap 64 (+ *aot-base* (* 8 i) (sext 32 (ldb (byte 32 0) w))))))
                   (declare (type u64 to))
                   (when (< (aot-call-args to) 8)
                     (let* ((word (aot-fn-word to)) (n (ldb (byte 17 46) word)))
                       (declare (type u64 word n))
                       (when (or (/= (logand word (logior +aot-grown+ +aot-grows+)) 0)
                                 (and (= first 1) (or (= n 0) (= own 0) (>= n own))))
                         (return-from aot-args-again-p t))))))))
    nil))

(defun aot-args-all ()
  "ARGS of every function whose callees were not all known in the walk, until none grows"
  (let ((first 1) (again 1))
    (declare (type u8 first again))
    (loop while (= again 1)
          do (setq again 0)
             (dotimes (f *aot-ncode*)
               (when (and (/= (logand (mem-read 8 (+ +aot-mark+ f)) 4) 0) (aot-args-again-p f first)
                          (= (aot-fn-args-set f) 1))
                 (aot-put-word (+ +aot-fn+ (* 8 f)) (logior (aot-word (+ +aot-fn+ (* 8 f))) +aot-grows+))
                 (setq again 1)))
             (dotimes (f *aot-ncode*)
               (when (/= (logand (mem-read 8 (+ +aot-mark+ f)) 4) 0)
                 (let* ((at (+ +aot-fn+ (* 8 f))) (word (aot-word at)))
                   (declare (type u64 at word))
                   (aot-put-word at (logior (logandc2 word (logior +aot-grown+ +aot-grows+))
                                            (if (/= (logand word +aot-grows+) 0) +aot-grown+ 0))))))
             (setq first 0)))
  nil)

(defun aot-calls-order ()
  "each function's ORDER and NEED: the walk's path is at +aot-out+, a function's first code word and the word its
   walk is at, 16 bytes each"
  (let ((order 0) (top 0) (room (floor (- +aot-fn+ +aot-out+) 16)))
    (declare (type u64 order top room))
    (dotimes (s *aot-ncode*)
      (when (and (/= (logand (mem-read 8 (+ +aot-mark+ s)) 4) 0)
                 (= (logand (aot-word (+ +aot-fn+ (* 8 s))) 16) 0))
        (setq top 1)
        (aot-put-word +aot-out+ s) (aot-put-word (+ +aot-out+ 8) s)
        (aot-put-word (+ +aot-fn+ (* 8 s)) (logior (aot-word (+ +aot-fn+ (* 8 s))) 16))
        (loop while (> top 0) do
          (let* ((e (+ +aot-out+ (* 16 (- top 1)))) (f (aot-word e)) (i (aot-word (+ e 8)))
                 (at (+ +aot-fn+ (* 8 f))) (w (aot-word (+ +aot-load+ (* 8 i)))) (go 1))
            (declare (type u64 e f i at w) (type u8 go))
            (when (and (or (= (ldb (byte 8 56) w) #x33) (= (ldb (byte 8 56) w) #x38))
                       (= (logand (mem-read 8 (+ +aot-mark+ i)) 8) 0))
              (let ((to (wrap 64 (+ *aot-base* (* 8 i) (sext 32 (ldb (byte 32 0) w))))))
                (declare (type u64 to))
                (when (aot-fn-start-p to)
                  (let ((tw (aot-fn-word to)))
                    (declare (type u64 tw))
                    (cond ((and (= (logand tw 16) 0) (< top room))
                           ;; not walked yet: first, then this call again
                           (aot-put-word (+ +aot-fn+ (- to *aot-base*)) (logior tw 16))
                           (aot-put-word (+ e 16) (floor (- to *aot-base*) 8))
                           (aot-put-word (+ e 24) (floor (- to *aot-base*) 8))
                           (setq top (+ top 1) go 0))
                          ((and (/= (ldb (byte 17 46) tw) 0) (< (+ (ldb (byte 10 32) tw) 2) +aot-need-max+))
                           ;; a tail's callee returns by the address that is there: 8 bytes less
                           (let ((need (- (+ (ldb (byte 10 32) tw) (if (= (logand tw 1) 1) 1 2))
                                          (if (= (ldb (byte 8 56) w) #x38) 1 0)))
                                 (fw (aot-word at)))
                             (declare (type u64 need fw))
                             (when (> need (ldb (byte 10 32) fw))
                               (aot-put-word at (logior (logandc2 fw (ash #x3FF 32)) (ash need 32)))))))))))
            (when (= go 1)
              (if (and (< (+ i 1) *aot-ncode*) (= (logand (mem-read 8 (+ +aot-mark+ i 1)) 4) 0))
                  (aot-put-word (+ e 8) (+ i 1))
                  (progn
                    ;; past ORDER's room a function stays without one: its callers test
                    (when (< order +aot-order-max+)
                      (setq order (+ order 1))
                      (aot-put-word at (logior (aot-word at) (ash order 46))))
                    (aot-fn-args-set f)
                    (setq top (- top 1))))))))))
  nil)

(defun aot-arities ()
  "how many of r0 to r2 the type of each function has for its arguments, into its word: by its signature (\"r:aa..\", a
   letter a register from r0 on), or all of them where the image's symbols give none: variable arguments, a structure;
   and whether it has no result"
  (let ((at +aot-syms+))
    (declare (type u64 at))
    (dotimes (k *aot-nsyms*)
      (let ((pc (aot-word at)) (nsig (aot-word (+ at 24))))
        (declare (type u64 pc nsig))
        (when (and (= (logand (aot-word (+ at 8)) 1) 1) (aot-fn-start-p pc))
          (let* ((word (aot-fn-word pc)) (n (if (< nsig 2) +aot-nargs+ (min (- nsig 2) +aot-nargs+))))
            (declare (type u64 word n))
            ;; two names of one address: the more of the two
            (when (> n (ldb (byte 2 20) word))
              (aot-put-word (+ +aot-fn+ (- pc *aot-base*)) (logior (logandc2 word (ash 3 20)) (ash n 20)))))))
      (setq at (aot-sym-next at))))
  ;; no result: by the signature's first letter, where no other name of the address says there is one
  (dotimes (pass 2)
    (let ((at +aot-syms+))
      (declare (type u64 at))
      (dotimes (k *aot-nsyms*)
        (let* ((pc (aot-word at)) (nsig (aot-word (+ at 24)))
               (void (if (and (>= nsig 2) (= (mem-read 8 (+ at 32 (* 8 (ceiling (aot-word (+ at 16)) 8)))) (aot-ch #\v))) 1 0)))
          (declare (type u64 pc nsig) (type u8 void))
          (when (and (= (logand (aot-word (+ at 8)) 1) 1) (aot-fn-start-p pc))
            (let ((word (aot-fn-word pc)))
              (declare (type u64 word))
              (cond ((and (= pass 0) (= void 1))
                     (aot-put-word (+ +aot-fn+ (- pc *aot-base*)) (logior word +aot-no-result+)))
                    ((and (= pass 1) (= void 0))
                     (aot-put-word (+ +aot-fn+ (- pc *aot-base*)) (logandc2 word +aot-no-result+)))))))
        (setq at (aot-sym-next at)))))
  nil)

(defun aot-calls-plan ()
  "each function's word (aot-fn-word), and the words of the link emptied where the native frame holds it"
  (aot-calls-targets)
  (dotimes (i *aot-ncode*)
    (when (/= (logand (mem-read 8 (+ +aot-mark+ i)) 4) 0)
      (aot-put-word (+ +aot-fn+ (* 8 i)) (aot-fn-shape i (aot-fn-end i)))))
  (let ((lo 0) (hi 0))
    (declare (type u64 lo hi))
    (dotimes (i *aot-ncode*)
      (when (/= (logand (mem-read 8 (+ +aot-mark+ i)) 4) 0)
        (setq lo i hi (aot-fn-end i)))
      (let* ((w (aot-raw-word i)) (op (ldb (byte 8 56) w)))
        (declare (type u64 w) (type u8 op))
        (when (or (and (>= op #x30) (<= op #x33)) (= op #x38))
          (let ((to (wrap 64 (+ *aot-base* (* 8 i) (sext 32 (ldb (byte 32 0) w))))))
            (declare (type u64 to))
            (when (and (aot-code-p to) (not (aot-fn-start-p to)))
              (let ((k (floor (- to *aot-base*) 8)))
                (declare (type u64 k))
                (when (or (= op #x33) (< k lo) (>= k hi))
                  (aot-fn-entered-inside k)))))))))
  (aot-tails-settle)
  (let ((slot 0))
    (declare (type u8 slot))
    (dotimes (i *aot-ncode*)
      (let ((m (mem-read 8 (+ +aot-mark+ i))))
        (declare (type u8 m))
        (if (/= (logand m 4) 0)
            (setq slot (if (= (logand (aot-word (+ +aot-fn+ (* 8 i))) 3) 3) 1 0))
            (when (= slot 1)
              (let ((w (aot-word (+ +aot-load+ (* 8 i)))))
                (declare (type u64 w))
                (when (or (= w +aot-w-get-lr+) (= w +aot-w-put-lr+))
                  (mem-write 8 (+ +aot-mark+ i) (logior m 8)))))))))
  (dotimes (i *aot-ncode*) (mem-write 32 (+ +aot-inner+ (* 4 i)) 0))
  ;; ARGS: known, and none so far, for the functions calls enter by name
  (when (aot-args-p)
    (aot-arities)
    (dotimes (i *aot-ncode*)
      (when (and (/= (logand (mem-read 8 (+ +aot-mark+ i)) 4) 0) (logbitp 0 (aot-word (+ +aot-fn+ (* 8 i))))
                 (not (aot-dispatched-p (+ *aot-base* (* 8 i)))))
        (aot-put-word (+ +aot-fn+ (* 8 i)) (logior (aot-word (+ +aot-fn+ (* 8 i))) (ash 1 42)))))
    (setq *aot-args-on* 1 *rec-aot-result-reg* (aot-arg-reg 0)
          *rec-aot-nkept* (if (> *rec-nalias* +aot-kept+) +aot-kept+ 0)))
  (aot-calls-order)
  (when (aot-args-p) (aot-args-all))
  nil)

;;; ---- the blocks --------------------------------------------------------------------------------

(defun aot-table-set (addr at)
  "cbc_aot_table's word of the block at ADDR, at AT of .text; on a host with native calls with what a jump to it
   from outside its function's frame must know"
  (declare (type u64 addr) (type u32 at))
  (let ((p (+ +aot-data+ *aot-table-off* (* 4 (floor (- addr *aot-base*) 8))))
        (v (+ at 1)))
    (declare (type u64 p v))
    (when (and (rec-aot-native-call-p) (not (aot-fn-start-p addr)))
      (setq v (logior v +aot-in-fn+ (if (and (= *rec-aot-frame* 1) (/= *aot-fn-slot* 0) (= *aot-fn-bare* 0))
                                      +aot-has-slot+
                                      0))))
    (dotimes (i 4) (mem-write 8 (+ p i) (ldb (byte 8 (* 8 i)) v)))))

(defun aot-inner-set (addr at)
  "record the intra-function inner .text offset AT (+ 1) of the block starting at ADDR"
  (declare (type u64 addr) (type u32 at))
  (let ((p (+ +aot-inner+ (* 4 (floor (- addr *aot-base*) 8)))))
    (dotimes (i 4) (mem-write 8 (+ p i) (ldb (byte 8 (* 8 i)) (+ at 1)))))
  nil)

(defun aot-inner-at (addr)
  "the intra-function inner .text offset + 1 of the block at ADDR, or 0"
  (declare (type u64 addr))
  (let ((v 0))
    (declare (type u32 v))
    (when (aot-code-p addr)
      (let ((p (+ +aot-inner+ (* 4 (floor (- addr *aot-base*) 8)))))
        (declare (type u64 p))
        (dotimes (i 4) (setq v (logior v (ash (mem-read 8 (+ p i)) (* 8 i)))))))
    v))

;; the block just written (*rec-code*, *rec-pos* bytes, ENTRY its entry) for KEY, its address: its bytes
;; at the end of .text, its noted entries the object's relocations, its place in cbc_aot_table (external blocks)
;; and +aot-inner+ (all blocks). Eliminates fallthrough jumps into immediately following internal blocks.
(declaim (type u32 *aot-place*))
(defparameter *aot-place* 0
  "0, or a draw of other places for the functions (--place=N): the same code elsewhere in the text, to measure how
   much of a program's time is the caches' luck with where its functions lie")

(defun aot-goes-on-p (i)
  "control can go on from code word I to the next: I is no jump, no halt and no jump through a register. What stands
   after one of those, and nothing else leads to, never runs and is not written"
  (declare (type u64 i))
  (let* ((w (aot-raw-word i)) (k (if (= w 0) 0 (aot-lv-insn w))) (flow (if (= k 0) 0 (aot-lv-flow k))))
    (declare (type u64 w) (type u32 k flow))
    (not (or (= flow 1) (= flow 4) (= (ldb (byte 8 56) w) #x35) (= (ldb (byte 8 56) w) #x38)))))

(defun rec-aot-commit (key n entry mask)
  (declare (type u64 key mask) (type u32 n entry) (ignore mask))
  (when (> *rec-aot-nrel* 512)
    (aot-refuse-start) (host-write-string "the block at ") (host-write-hex key 8)
    (host-write-string " calls more than 512 runtime entries") (host-newline)
    (return-from rec-aot-commit 0))
  (when (and (rec-aot-native-call-p) (/= *aot-ret-pc* 0)
             (or (/= key *aot-ret-pc*) (/= elfout:*elf-ntext* *aot-ret-end*)))
    (aot-refuse-start) (host-write-string "the block at ") (host-write-hex key 8)
    (host-write-string " is not where the call before it returns to, ") (host-write-hex *aot-ret-pc* 8)
    (host-newline)
    (return-from rec-aot-commit 0))
  (when (and (= *rec-aot-internal* 0) (not (rec-aot-native-call-p)))
    (cond ((= *aot-save-k* 0) (setq *aot-save-k* *rec-aot-save-k*))
          ((/= *aot-save-k* *rec-aot-save-k*)
           (aot-refuse-start) (host-write-string "the block at ") (host-write-hex key 8)
           (host-write-string " has a host prologue of ") (host-write-udec *rec-aot-save-k*)
           (host-write-string " bytes, others ") (host-write-udec *aot-save-k*) (host-newline)
           (return-from rec-aot-commit 0))))
  (let ((m (mem-read 8 (+ +aot-mark+ (floor (- key *aot-base*) 8))))
        (fall 0))
    (declare (type u8 m fall))
    ;; the jump before it goes where this block's entry from its function is its first byte
    (when (and (= *aot-last-fall-ok* 1)
               (or (= *rec-aot-internal* 1) (and (rec-aot-native-call-p) (= *rec-aot-inner* 0)))
               (= key *aot-last-fall-pc*)
               (= elfout:*elf-ntext* *aot-last-fall-end*))
      (setq elfout:*elf-ntext* (- elfout:*elf-ntext* *aot-last-fall-len*)
            *aot-nfix* *aot-last-fall-nfix*
            fall 1))
    (setq *aot-last-fall-ok* 0)
    (cond ((and (rec-aot-native-call-p) (/= *aot-ret-pc* 0)) nil) ; the call before it returns right here
          ((and (rec-aot-native-call-p) (= *rec-aot-frame* 1) (= (logand m 36) 0)) nil) ; no function's, no loop's
          ((= *rec-aot-internal* 0)
           (if (= fall 1) (aot-text-nop-align 16) (aot-text-align 16)))
          ((/= (logand m 32) 0)
           (if (= fall 1) (aot-text-nop-align 16) (aot-text-align 16))))
    ;; --place=N: a function 0 to 7 cache lines further on, by draw N of its address
    (when (and (/= *aot-place* 0) (/= (logand m 4) 0) (= *aot-ret-pc* 0))
      (dotimes (i (* 64 (ldb (byte 3 40) (wrap 64 (* (+ (ash key -3) (* *aot-place* #x10001)) #x9E3779B97F4A7C15)))))
        (elfout:elf-text-byte (aot-pad-byte))))
    (setq *aot-ret-pc* 0)
    (let ((at elfout:*elf-ntext*) (nfix-before *aot-nfix*))
      (declare (type u32 at nfix-before))
      (dotimes (i *rec-pos*) (elfout:elf-text-byte (aref *rec-code* i)))
      (when (/= *aot-ret-next* 0)
        (when (/= *aot-ret-pos* *rec-pos*)
          (aot-refuse-start) (host-write-string "the block at ") (host-write-hex key 8)
          (host-write-string " has ") (host-write-udec (- *rec-pos* *aot-ret-pos*))
          (host-write-string " bytes after its call") (host-newline))
        (setq *aot-ret-pc* *aot-ret-next* *aot-ret-end* elfout:*elf-ntext* *aot-ret-next* 0))
      ;; each noted place:
      ;;   0 = aot_rec_step call, 1 = call effect, 2 = host symbol call, 4 = symbol address reloc;
      ;;   3 = inter-fn fast jump/call (ext + *aot-save-k*; with native calls a function's entry for direct
      ;;   calls), 5 = intra-fn jump (inner_off), 6 = shared cold epilogue, 7 = shared cold indmiss,
      ;;   8 = external entry (ext + 0, taken/dispatch), 9 = shared cold slow_ret, 10 = shared cold ind_jump,
      ;;   11 = shared cold far_jump, 12 = shared cold limit, 13 = an entry of a table (inner_off, from the table's start),
      ;;   14 = shared cold slow_ret with r0 in its register.
      (dotimes (k *rec-aot-nrel*)
        (let ((kind (aref *rec-aot-rel-kind* k)) (place (+ at (aref *rec-aot-rel-pos* k))))
          (declare (type u32 place))
          (cond ((and (= kind 1) (= (aot-call-symbol (aref *rec-aot-rel-addr* k)) 0))
                 (aot-refuse-start) (host-write-string "the block at ") (host-write-hex key 8)
                 (host-write-string " calls the entry at ") (host-write-hex (aref *rec-aot-rel-addr* k) 16)
                 (host-write-string ", no call effect of the bitcode's") (host-newline))
                ((= kind 1) (aot-reloc place 0 (aot-call-symbol (aref *rec-aot-rel-addr* k))))
                ((or (= kind 3) (= kind 5) (= kind 8))
                 (aot-fix place (aref *rec-aot-rel-addr* k) kind))
                ((or (= kind 6) (= kind 7) (and (>= kind 9) (<= kind 12)) (= kind 14))
                 (aot-fix place 0 kind))
                ((= kind 13) (aot-fix place (aref *rec-aot-rel-addr* k) kind))
                ((= kind 4) (aot-reloc place 4 (wrap 32 (aref *rec-aot-rel-addr* k))))
                (t (aot-reloc place 0 (if (= kind 0) *aot-step-sym* (wrap 32 (aref *rec-aot-rel-addr* k))))))))
      ;; Track if this block ended directly with an unconditional intra-function kind-5 jump
      (let ((jlen (rec-aot-jump-len))
            (jnotes (if (aot-host-is :rv64) 2 1)))
        (declare (type u32 jlen jnotes))
        (when (and (= *aot-last-j5-pos* *rec-pos*)
                   (>= *rec-pos* jlen)
                   (> *rec-aot-nrel* 0)
                   (>= (- *aot-nfix* nfix-before) jnotes)
                   (= (aref *rec-aot-rel-kind* (- *rec-aot-nrel* 1)) 5))
          (setq *aot-last-fall-pc* (aref *rec-aot-rel-addr* (- *rec-aot-nrel* 1))
                *aot-last-fall-end* elfout:*elf-ntext*
                *aot-last-fall-nfix* (- *aot-nfix* jnotes)
                *aot-last-fall-len* jlen
                *aot-last-fall-ok* 1)))
      (setq *aot-last-j5-pos* #xFFFFFFFF)
      (aot-inner-set key (+ at *rec-aot-inner*))
      (when (= *rec-aot-internal* 0)
        (aot-table-set key (+ at entry))
        (when (and (rec-aot-native-call-p) (aot-fn-start-p key))
          (aot-fn-head-set key *rec-aot-save-k*)))
      (elfout:dwarf-record-block (wrap 32 (floor (- key *aot-base*) 8)) n at *rec-pos* *rec-aot-ipos*)
      (setq *aot-blk-n* n)
      ;; the word after it starts a block too: a conditional branch's fallthrough, a block cut at its length
      (when (aot-goes-on-p (+ (floor (- key *aot-base*) 8) (- n 1)))
        (aot-mark (+ key (* 8 n))))
      (setq *aot-blocks* (+ *aot-blocks* 1))
      1)))

;;; ---- hcall: a host function by the SysV convention --------------------------------------------------

(declaim (type (simple-array u32 (65536)) *aot-host-sym*))
(defparameter *aot-host-sym* (make-array 65536 :element-type '(unsigned-byte 32) :initial-element 0)
  "each host table entry's symbol, 0 before its first call")

(defun aot-host-symbol (k)
  "the symbol of host function K (its name from the image's table)"
  (declare (type u32 k))
  (when (= (aref *aot-host-sym* k) 0)
    (let* ((e (aot-image-at (+ *aot-hosts* (* 24 k)))) (name (aot-image-at (aot-word e))))
      (setf (aref *aot-host-sym* k)
            (elfout:elf-symbol name (aot-strlen name) elfout:+elf-undef+ 0 0 elfout:+elf-func+ 1))))
  (aref *aot-host-sym* k))

;;; ---- blocks that go on to each other ------------------------------------------------------------
;;; A block's end goes straight on to the block its next pc names where that pc is known here: the word
;;; after it, or a branch's target and fallthrough, against the pc the branch stored (rax); else (a jump or
;;; a call through a register: a return) the block cbc_aot_table names at that pc, looked up inline. The jump is
;;; the JIT's link (emit.lisp, rec-emit-link): the next block's entry takes the state and memory where a
;;; call passes them, this block's frame undone first, so a run of blocks keeps one frame (on x86-64 the enter
;;; stub's, and a call is the host's: "the calls' native frames" above). A pc where no
;;; block starts (out of the code: a thunk's halt) returns to the runtime's loop.

(defconstant +aot-max-fixes+ (ash 1 21))
(declaim (type u32 *aot-nfix*)
         (type (simple-array u32 (2097152)) *aot-fix-at*) (type (simple-array u64 (2097152)) *aot-fix-pc*))
(defparameter *aot-nfix* 0)
(defparameter *aot-fix-at* (make-array 2097152 :element-type '(unsigned-byte 32) :initial-element 0)
  "each jump's rel32, its place in .text")
(defparameter *aot-fix-pc* (make-array 2097152 :element-type '(unsigned-byte 64) :initial-element 0)
  "the pc of the block it goes to")
(declaim (type (simple-array u8 (2097152)) *aot-fix-add*))
(defparameter *aot-fix-add* (make-array 2097152 :element-type '(unsigned-byte 8) :initial-element 0)
  "the bytes past that block's entry it goes to: its prologue, for a jump within a function's frame")

(defun aot-fix (at pc &optional (add 0))
  "the rel32 at AT of .text goes to the block at PC (aot-link-all), ADD bytes past its entry"
  (declare (type u32 at add) (type u64 pc))
  (if (>= *aot-nfix* +aot-max-fixes+)
      (progn (when (= *aot-nfix* +aot-max-fixes+)
               (aot-refuse-start) (host-write-string "more than ") (host-write-udec +aot-max-fixes+)
               (host-write-string " jumps between blocks") (host-newline))
             (setq *aot-nfix* (+ +aot-max-fixes+ 1)))
      (setf (aref *aot-fix-at* *aot-nfix*) at
            (aref *aot-fix-pc* *aot-nfix*) pc
            (aref *aot-fix-add* *aot-nfix*) add
            *aot-nfix* (+ *aot-nfix* 1)))
  nil)

(defun aot-frame-p (pc)
  "true when PC is a word of the function whose frame the block is in"
  (declare (type u64 pc))
  (and (= *rec-aot-frame* 1) (>= pc *aot-fn-lo*) (< pc *aot-fn-hi*)))

(defconstant +aot-kept+ 2 "the most registers the convention's callee keeps that have a host register of their own")

(defun aot-kept-p (g)
  "true when guest register G has one host register in every function, one that C keeps too: r244 and the next, as many as
   *rec-aot-nkept*. A call, a return and a host call leave it where it is, and so does a way in by the table; C's way in
   loads it from the state (the enter stub), and what leaves to C stores it (AOT-KEPT-STORE, the miss stub)"
  (declare (type u32 g))
  (and (>= g 244) (< g (+ 244 *rec-aot-nkept*))))

(defun aot-kept-store ()
  "those registers to the state, before a way out to C"
  (dotimes (k *rec-aot-nkept*) (rec-store-gpr (+ 244 k) (aref *rec-alias-regs* (+ k 1))))
  nil)

(defun rec-aot-kept-exit ()
  "before a step's way out to C: the step had the block's aliases in the state, and may have written them there; a frame that
   has none for these registers (a pure leaf) stores them"
  (dotimes (k *rec-aot-nkept*)
    (when (= (aref *rec-alias* (+ 244 k)) +no-reg+)
      (rec-store-gpr (+ 244 k) (aref *rec-alias-regs* (+ k 1)))))
  nil)

(defun aot-sp-kept-p (g)
  "true when guest register G is r255 on a host with native calls: its host register holds it across a call and a
   return (emitx86.lisp, REC-AOT-SP-REG)"
  (declare (type u32 g))
  (and (rec-aot-native-call-p) (= g 255)))

(defun aot-frame-store (&optional (skip-csave 0) (args 0))
  "before an exit from a function's frame: each alias stored (another block of the frame may have written it)
   that the exit leaves live: at a call or a return of the convention (the block's last word, aot-lv-exit) those
   it names (aot-lv-abi-bits), else every one. When SKIP-CSAVE=1 (pure-leaf callr fast path), skips storing
   callee-saved guest regs r244..r251 hosted in host callee-saved *rec-aot-plan* ({rbx,rbp,r12..r15})!
   ARGS: the registers the call, or r0 that the return, hands over in the host's (aot-call-args), not stored where their
   alias is that one"
  (declare (type u8 skip-csave args))
  (when (= *rec-aot-frame* 1)
    (let* ((w *rec-insn-word*) (k (aot-lv-insn w)) (x (if (= k 0) 0 (aot-lv-exit k w))) (m 0) (fm 0))
      (declare (type u64 w m) (type u32 k x fm))
      (rec-aot-fp-flush-local)
      (cond ((or (= x 3) (and (= x 0) (or (= (ldb (byte 8 56) w) #x37) (= (aot-lv-flow k) 4))))
             ;; a host call reads its arguments from the state and goes on at pc + 8 with every register as it was, a
             ;; word that may raise its operands; the program's end reads its status: the aliases live here, and r255
             (dotimes (j *rec-nalias*)
               (let ((g (aref *rec-aot-plan* j)))
                 (declare (type u32 g))
                 (when (and (< g 256) (or (aot-sp-kept-p g) (aot-live-at-p *rec-insn-pc* g)))
                   (setq m (logior m (ash 1 j))))))
             (dotimes (e *rec-aot-extra-n*)
               (let ((g (aref *rec-aot-extra-gpr* e)))
                 (declare (type u32 g))
                 (when (and (< g 256) (aot-live-at-p *rec-insn-pc* g))
                   (setq m (logior m (ash 1 (+ *rec-nalias* e)))))))
             (when (/= (aot-lv-flow k) 4) (setq fm (rec-aot-fp-live-mask 0))))
            ((= x 0)
             (setq m (1- (ash 1 (+ *rec-nalias* *rec-aot-extra-n*)))
                   fm (rec-aot-fp-live-mask 0)))
            (t
             (aot-lv-abi-bits x)
             (when (and (= x 2) (aot-no-result-p *aot-fn-lo*))
               (setf (aref *aot-lv-bits* 0) (logandc2 (aref *aot-lv-bits* 0) 1)))
             (when (= x 1)
               (aot-lv-no-return (+ (floor (- *rec-insn-pc* *aot-base*) 8) 1)))
             (when (or (= x 1) (= x 4)) (aot-lv-args *rec-insn-pc* w))
             (dotimes (j *rec-nalias*)
               (let ((g (aref *rec-aot-plan* j)))
                 (declare (type u32 g))
                 (when (and (< g 256)
                            (logbitp (logand g 63) (aref *aot-lv-bits* (ash g -6)))
                            (not (aot-sp-kept-p g))
                            (not (and (= g 0) (= x 2) (= args 1)))
                            (not (and (= skip-csave 1) (>= g 244) (< g 252))))
                   (setq m (logior m (ash 1 j))))))
             (dotimes (e *rec-aot-extra-n*)
               (let ((g (aref *rec-aot-extra-gpr* e)))
                 (declare (type u32 g))
                 (when (and (< g 256) (logbitp (logand g 63) (aref *aot-lv-bits* (ash g -6)))
                            (not (and (= g 0) (= x 2) (= args 1)))
                            (not (and (< g +aot-nargs+) (= g e) (logbitp g args))))
                   (setq m (logior m (ash 1 (+ *rec-nalias* e)))))))
             (setq fm (if (= skip-csave 1) 0 (rec-aot-fp-live-mask x)))))
      ;; what has a host register of its own stays there
      (dotimes (j *rec-nalias*)
        (when (aot-kept-p (aref *rec-aot-plan* j)) (setq m (logandc2 m (ash 1 j)))))
      (setq *rec-dirty* m *rec-aot-in-frame-store* 1)
      (rec-flush-dirty)
      (setq *rec-aot-in-frame-store* 0)
      (when (/= fm 0)
        (rec-aot-fp-flush-frame fm))))
  nil)

(defun rec-aot-callr-flush-csave ()
  "cold non-leaf callr fallback: flush the r244..r251 *rec-aot-plan* aliases and Frame-FP skipped on fast path"
  (when (= *rec-aot-frame* 1)
    (let ((m 0) (fm (rec-aot-fp-live-mask 1)))
      (declare (type u64 m) (type u32 fm))
      (dotimes (j *rec-nalias*)
        (let ((g (aref *rec-aot-plan* j)))
          (declare (type u32 g))
          (when (and (>= g 244) (< g 252) (not (aot-kept-p g)))
            (setq m (logior m (ash 1 j))))))
      (when (/= m 0)
        (setq *rec-dirty* m *rec-aot-in-frame-store* 1)
        (rec-flush-dirty)
        (setq *rec-aot-in-frame-store* 0))
      (when (/= fm 0)
        (rec-aot-fp-flush-frame fm))))
  nil)

(defun aot-take-result (pc)
  "right after a native return to PC, before any alias is loaded: r0, where it is live there, from the register it came in
   to its own, or to the state where it has none"
  (declare (type u64 pc))
  (let ((a (aref *rec-alias* 0)))
    (declare (type u8 a))
    (when (and (/= *rec-aot-result-reg* 255) (/= a *rec-aot-result-reg*) (aot-live-at-p pc 0))
      (if (= a +no-reg+)
          (rec-store-gpr 0 *rec-aot-result-reg*)
          (rec-mov a *rec-aot-result-reg*))))
  nil)

(defun aot-returned-p (pc)
  "true when the block at PC, a word of the frame's function, is where a native call returns to: r0 is in its register"
  (declare (type u64 pc))
  (and (/= *rec-aot-result-reg* 255) (= *rec-aot-frame* 1) (> pc *aot-fn-lo*)
       (let ((op (ldb (byte 8 56) (aot-raw-word (- (floor (- pc *aot-base*) 8) 1)))))
         (declare (type u8 op))
         (or (= op #x33) (= op #x34)))))

(defun rec-aot-callr-reload-post (ret-pc)
  "fast pure-leaf callr return: reload ONLY live non-callee-saved aliases (r244..r251 in {rbx..r15}
   and Frame-FP XMM aliases were untouched by the pure-leaf callee!)"
  (declare (type u64 ret-pc))
  (when (= *rec-aot-frame* 1)
    (aot-take-result ret-pc)
    (dotimes (j *rec-nalias*)
      (let ((g (aref *rec-aot-plan* j)))
        (declare (type u32 g))
        (when (and (< g 256)
                   (not (and (>= g 244) (< g 252)))
                   (not (aot-sp-kept-p g))
                   (not (and (= g 0) (/= *rec-aot-result-reg* 255)))
                   (aot-live-at-p ret-pc g))
          (rec-load-gpr (aref *rec-alias* g) g))))
    (dotimes (e *rec-aot-extra-n*)
      (let ((g (aref *rec-aot-extra-gpr* e)))
        (declare (type u32 g))
        (when (and (< g 256) (aot-live-at-p ret-pc g) (not (and (= g 0) (/= *rec-aot-result-reg* 255))))
          (rec-load-gpr (aref *rec-alias* g) g)))))
  nil)

(defun aot-link (pc)
  "the jump to the block at PC: within the function's frame to its inner entry (kind 5); on a host without
   native calls to a non-dispatched external block past its host callee-saved prologue (kind 3, keeping the
   outer host frame!), to a CBCDISP1 dispatch target (which runtime dispatch patches at ext+0) via full
   unwind to ext+0 (kind 8); else aot-far-link"
  (declare (type u64 pc))
  (when (aot-frame-p pc)
    (rec-aot-fp-flush-live pc 0)
    (rec-aot-emit-jump pc 5)
    (setq *aot-last-j5-pos* *rec-pos*)
    (return-from aot-link nil))
  (aot-frame-store)
  (cond ((rec-aot-native-call-p) (aot-far-link pc))
        ((aot-dispatched-p pc)
         (rec-mov (aot-ctx-arg-reg) (rec-reg :context))
         (rec-mov (aot-mem-arg-reg) (rec-reg :membase))
         (rec-aot-emit-unwind-pops)
         (rec-aot-emit-jump pc 8))
        (t (rec-aot-emit-jump pc 3)))
  nil)

(defun aot-sp-held ()
  "before the stubs, from a block of no function, whose aliases are its own: r255 from the state to the host
   register every function's plan holds it in"
  (when (and (rec-aot-native-call-p) (= *rec-aot-frame* 0))
    (rec-load-gpr (aref *rec-alias-regs* 0) 255))
  nil)

(defun aot-far-link (pc)
  "on a host with native calls, to the block at PC of another function, or of none, everything stored: the
   native frames dropped, by cbc_aot_table (only a function that is not KEPT goes so)"
  (declare (type u64 pc))
  (aot-sp-held)
  (rec-mov-imm (aot-ret-reg) pc)
  (rec-aot-emit-jump 0 9)
  nil)

(defun aot-link-if (pc)
  "the jump to the block at PC when the stored next pc matches PC"
  (declare (type u64 pc))
  (let ((skip (rec-aot-cmp-npc-jne pc)))
    (declare (type u32 skip))
    (aot-link pc)
    (rec-patch-rel32 skip))
  nil)

(defun rec-aot-end (pc n)
  (declare (type u64 pc) (type u32 n))
  (if (= *rec-npc-set* 0)
      (if (aot-code-p pc)
          (aot-link pc)
          (progn (aot-frame-store) (aot-kept-store) (rec-mov-imm (aot-ret-reg) n) (rec-aot-emit-jump 0 6)))
      (let* ((w *rec-insn-word*) (at *rec-insn-pc*) (op (ldb (byte 8 56) w))
             (target (wrap 64 (+ at (sext 32 (ldb (byte 32 0) w))))))
        (declare (type u64 w at target) (type u8 op))
        ;; br bnz bz call: the target; bnz bz: the fallthrough too
        (when (and (>= op #x30) (<= op #x33) (aot-code-p target))
          (aot-link-if target))
        (when (and (or (= op #x31) (= op #x32)) (aot-code-p (+ at 8)))
          (aot-link-if (+ at 8)))
        (when (or (= op #x34) (= op #x35))
          (aot-frame-store)
          (aot-sp-held)
          (rec-aot-emit-jump 0 (if (rec-aot-native-call-p) 9 10)))
        (aot-frame-store)
        (aot-kept-store)
        (rec-mov-imm (aot-ret-reg) n)
        (rec-aot-emit-jump 0 6)))
  nil)

;;; A function's blocks are written in the order of its words, with two exceptions. A block is followed by the one its end
;;; goes on to (AOT-AFTER), so that the way on needs no jump. And the cold ones come after the others: those from which
;;; every way leads to the program's end, or to a call that never returns (xcc writes a halt after it); so the code that
;;; runs lies closer together. Bit 5 of a word's place at +aot-fn+ says that it is cold, bit 6 that its block is written;
;;; both are a function's own while it is written.

(declaim (type u8 *aot-cold-now*) (type u32 *aot-blk-n*))
(defparameter *aot-blk-n* 1 "how many words the block written last has")
(defparameter *aot-cold-now* 0 "1 while the cold blocks of the function are written")

(defun aot-cold-words (lo hi)
  "bit 5 at +aot-fn+ of each code word from LO to HI, a function's, by its flow, until none changes; bit 6 cleared"
  (declare (type u64 lo hi))
  (loop for i from lo below hi
        do (aot-put-word (+ +aot-fn+ (* 8 i)) (logandc2 (aot-word (+ +aot-fn+ (* 8 i))) 96)))
  (let ((changed 1))
    (declare (type u8 changed))
    (loop while (= changed 1)
          do (setq changed 0)
             (dotimes (q (- hi lo))
               (let* ((i (- hi 1 q)) (at (+ +aot-fn+ (* 8 i))) (own (aot-word at))
                      (w (aot-raw-word i)) (k (if (= w 0) 0 (aot-lv-insn w))) (flow (if (= k 0) 0 (aot-lv-flow k)))
                      (next (if (and (< (+ i 1) hi) (/= (logand (aot-word (+ at 8)) 32) 0)) 1 0)) (to 0))
                 (declare (type u64 i at own w) (type u32 k flow) (type u8 next to))
                 (when (= (logand own 32) 0)
                   (when (or (= flow 1) (= flow 2))
                     (let ((x (aot-lv-target k (+ *aot-base* (* 8 i)) w)))
                       (declare (type u64 x))
                       (when (and (aot-frame-p x) (/= (logand (aot-word (+ +aot-fn+ (- x *aot-base*))) 32) 0))
                         (setq to 1))))
                   (when (= 1 (cond ((= flow 0) next)
                                    ((= flow 1) to)
                                    ((= flow 2) (logand to next))
                                    ((= flow 4) 1)
                                    ;; a return, a switch: elsewhere; a call, a host call, a division: the next word
                                    ((or (= (aot-lv-exit k w) 2) (= (aot-lv-exit k w) 4)
                                         (= (ldb (byte 8 56) w) #x35))
                                     0)
                                    (t next)))
                     (aot-put-word at (logior own 32))
                     (setq changed 1)))))))
  nil)

(defun aot-due-p (i)
  "a block starts at code word I of the frame's function and is to be written now"
  (declare (type u64 i))
  (let ((own (aot-word (+ +aot-fn+ (* 8 i)))))
    (declare (type u64 own))
    (and (/= (logand (mem-read 8 (+ +aot-mark+ i)) 1) 0) (= (logand own 64) 0)
         (or (= *aot-cold-now* 1) (= (logand own 32) 0)))))

(defun aot-left-p (i)
  "the block that starts at code word I, marked yet or not, is still to be written in this turn, hot or cold"
  (declare (type u64 i))
  (let ((own (aot-word (+ +aot-fn+ (* 8 i)))))
    (declare (type u64 own))
    (and (= (logand own 64) 0) (or (= *aot-cold-now* 1) (= (logand own 32) 0)))))

(defun aot-start-of (i)
  "the first word of the block that code word I of the frame's function is in: a marked one, or one after a branch or a jump,
   which is marked only when that is written"
  (declare (type u64 i))
  (let ((lo (floor (- *aot-fn-lo* *aot-base*) 8)))
    (declare (type u64 lo))
    (loop while (and (> i lo) (= (logand (mem-read 8 (+ +aot-mark+ i)) 1) 0)
                     (let* ((w (aot-raw-word (- i 1))) (k (if (= w 0) 0 (aot-lv-insn w))))
                       (declare (type u64 w) (type u32 k))
                       (or (= k 0) (= (aot-lv-flow k) 0))))
          do (setq i (- i 1)))
    i))

(defun aot-lone-p (i)
  "a block is to be written now at code word I and none that is needs it right behind itself: it may stand anywhere. What
   comes before I ends there only by a branch or a call, or where a long block is cut (rec-aot-split-p); any other word is
   in a block that has the words from I on too, to the same end"
  (declare (type u64 i))
  (let ((lo (floor (- *aot-fn-lo* *aot-base*) 8)))
    (declare (type u64 lo))
    (and (aot-due-p i) (> i lo)
         (let* ((w (aot-raw-word (- i 1))) (k (if (= w 0) 0 (aot-lv-insn w))))
           (declare (type u64 w) (type u32 k))
           (or (not (aot-goes-on-p (- i 1)))
               (and (or (= k 0) (= (aot-lv-flow k) 0)) (not (rec-aot-split-p (+ *aot-base* (* 8 i)))))
               (not (aot-left-p (aot-start-of (- i 1)))))))))

(defun aot-next-p (to fall)
  "the block at TO is written right after this one, which ends in a branch to it or on to FALL (aot-after): FALL's is not to
   be written now, and the branch is turned round, so that TO needs no jump"
  (declare (type u64 to fall))
  (and (aot-frame-p to) (aot-frame-p fall) (not (aot-left-p (floor (- fall *aot-base*) 8)))
       (aot-lone-p (floor (- to *aot-base*) 8))))

(defconstant +aot-none+ #xFFFFFFFFFFFFFFFF)

(defun aot-after (i n)
  "the code word whose block comes right after the one at word I, of N words, or +aot-none+. The word after it, where control
   goes on there; but at a call's end, first a block that starts among its words and so ends with the same call: that one has
   the return's place (aot-call-returns). Else the target of its jump or its branch, where no other block goes on into that
   one (aot-lone-p). So the way on needs no jump"
  (declare (type u64 i n))
  (let* ((e (+ i (- n 1))) (w (aot-raw-word e)) (k (if (= w 0) 0 (aot-lv-insn w))) (flow (if (= k 0) 0 (aot-lv-flow k))))
    (declare (type u64 e w) (type u32 k flow))
    (when (= flow 3)
      (let ((s (+ i 1)))
        (declare (type u64 s))
        (loop while (<= s e) do (when (aot-due-p s) (return-from aot-after s)) (setq s (+ s 1)))))
    (when (and (aot-goes-on-p e) (< (+ *aot-base* (* 8 (+ e 1))) *aot-fn-hi*) (aot-due-p (+ e 1)))
      (return-from aot-after (+ e 1)))
    (when (or (= flow 1) (= flow 2))
      (let ((to (aot-lv-target k (+ *aot-base* (* 8 e)) w)))
        (declare (type u64 to))
        (when (and (aot-frame-p to) (aot-lone-p (floor (- to *aot-base*) 8)))
          (return-from aot-after (floor (- to *aot-base*) 8)))))
    +aot-none+))

(defun aot-go (pc n)
  "on to the block at PC from the end of a block cbcaot writes itself, N instructions run: a block of the
   code by aot-link; out of the code, back to the runtime via the shared cold epilogue"
  (declare (type u64 pc) (type u32 n))
  (if (aot-code-p pc)
      (aot-link pc)
      (progn (rec-store-pc (rec-pc-off) pc)
             (rec-store-pc (rec-npc-off) pc)
             (aot-frame-store)
             (aot-kept-store)
             (rec-mov-imm (aot-ret-reg) n)
             (rec-aot-emit-jump 0 6)))
  nil)

(defun rec-aot-branch (pc i insn)
  "br, bnz and bz in a function's frame, the block's last instruction: direct branches to target and fallthrough"
  (declare (type u64 pc insn) (type u32 i))
  (let ((op (ldb (byte 8 56) insn)) (target (wrap 64 (+ pc (sext 32 (ldb (byte 32 0) insn)))))
        (fall (wrap 64 (+ pc 8))) (n (+ i 1)))
    (declare (type u8 op) (type u64 target fall) (type u32 n))
    (if (= op #x30)
        (progn (rec-aot-fp-flush-live target 0)
               (aot-go target n))
        (let ((rcond (ldb (byte 8 32) insn)) (nz (if (= op #x31) 1 0)))
          (declare (type u8 rcond nz))
          (rec-aot-fp-int-in rcond)
          (rec-aot-fp-flush-live target fall)
          (let ((x (rec-gpr-in rcond)))
            (declare (type u8 x))
            (when (aot-next-p target fall)
              (rec-aot-emit-branch-z x (- 1 nz) fall 5)
              (rec-temp-free x +no-reg+)
              (aot-go target n)
              (setq *rec-aot-ended* 1)
              (return-from rec-aot-branch nil))
            (if (aot-frame-p target)
                (rec-aot-emit-branch-z x nz target 5)
                (let ((over (rec-aot-emit-branch-z-skip x (- 1 nz))))
                  (declare (type u32 over))
                  (aot-go target n)
                  (rec-patch-rel32 over)))
            (rec-temp-free x +no-reg+))
          (aot-go fall n)))
    (setq *rec-aot-ended* 1))
  nil)

(defun aot-args-in-place (target)
  "right before control goes to TARGET's entry for calls by name: each of r0 to r2 that it reads into its host register,
   from the state. What AOT-FRAME-STORE was told of (its ARGS, the low bits of AOT-CALL-ARGS) is there already"
  (declare (type u64 target))
  (when (aot-args-p)
    (let ((args (aot-call-args target)))
      (declare (type u8 args))
      (dotimes (g +aot-nargs+)
        (when (and (< args 8) (logbitp g args) (/= (aref *rec-alias* g) (aot-arg-reg g)))
          (rec-load-gpr (aot-arg-reg g) g)))))
  nil)

(defun aot-call-native (target ret-pc)
  "a native call of TARGET that returns to RET-PC, the caller's live registers stored. The return pc goes where the
   callee finds it: into its frame's place when it is KEPT (nowhere when it takes none), else to r254 in the
   state, as in a caller that is not KEPT itself, whose r254 is there"
  (declare (type u64 target ret-pc))
  (let* ((start (if (aot-fn-start-p target) 1 0))
         (word (if (= start 1) (aot-fn-word target) 0))
         (known (if (and (logbitp 0 word) (not (aot-dispatched-p target))) 1 0)))
    (declare (type u8 start known) (type u64 word))
    (when (or (= known 0) (= *aot-fn-kept* 0))
      (rec-store-u64 (rec-gpr-off 254) ret-pc))
    (when (and (= known 1) (/= (aot-fn-slot word) 0))
      (rec-aot-emit-slot-store (aot-fn-slot word) ret-pc))
    (aot-args-in-place target)
    (if (= start 0)
        (aot-far-link target)
        (progn
          ;; a dispatch target's first byte is what the runtime patches; its winner takes r254 from the state
          (rec-aot-emit-call-direct target ret-pc (if (= known 1) 3 8)
                                    (if (and (= *rec-aot-frame* 1) (not (aot-dispatched-p target))
                                             (aot-call-free-p (aot-fn-word *aot-fn-lo*) word))
                                        0 1))
          (aot-call-returns ret-pc))))
  nil)

(defun aot-call-returns (ret-pc)
  "right after a native call: on into RET-PC's block, written next (aot-after, rec-aot-commit); a jump to it where a block
   that starts among this one's words is still to come first, or it is written already; or it is not this function's"
  (declare (type u64 ret-pc))
  (if (not (aot-frame-p ret-pc))
      (progn (when (/= *rec-aot-result-reg* 255) (rec-store-gpr 0 *rec-aot-result-reg*))
             (aot-far-link ret-pc))
      (let ((next (if (aot-left-p (floor (- ret-pc *aot-base*) 8)) 1 0)))
        (declare (type u8 next))
        (loop for i from (+ (floor (- *aot-blk-pc* *aot-base*) 8) 1) below (floor (- ret-pc *aot-base*) 8)
              do (when (aot-due-p i) (setq next 0)))
        (if (= next 1)
            (setq *aot-ret-next* ret-pc *aot-ret-pos* *rec-pos*)
            (rec-aot-emit-jump ret-pc 3))))
  nil)

(defun rec-aot-call (pc i insn)
  "direct call (#x33) in a function's frame: flush live-at-call aliases, emit checked native CALL
   (or store r254=pc+8 and a fast frame-preserving jump on A64/RV64, or unwind+ext jump for address-taken
   dispatch targets)"
  (declare (type u64 pc insn) (type u32 i))
  (let ((target (wrap 64 (+ pc (sext 32 (ldb (byte 32 0) insn)))))
        (ret-pc (wrap 64 (+ pc 8))) (n (+ i 1)))
    (declare (type u64 target ret-pc) (type u32 n))
    (aot-frame-store 0 (if (aot-code-p ret-pc) (logand (aot-call-args target) 7) 0))
    (cond ((and (rec-aot-native-call-p) (aot-code-p target) (aot-code-p ret-pc))
           (aot-call-native target ret-pc))
          ((aot-code-p target)
           (rec-store-u64 (rec-gpr-off 254) ret-pc)
           (if (aot-dispatched-p target)
               (progn (rec-mov (aot-ctx-arg-reg) (rec-reg :context))
                      (rec-mov (aot-mem-arg-reg) (rec-reg :membase))
                      (rec-aot-emit-unwind-pops)
                      (rec-aot-emit-jump target 8))
               (rec-aot-emit-jump target 3)))
          (t
           (rec-store-u64 (rec-gpr-off 254) ret-pc)
           (rec-store-pc (rec-pc-off) target)
           (rec-store-pc (rec-npc-off) target)
           (aot-kept-store)
           (rec-mov-imm (aot-ret-reg) n)
           (rec-aot-emit-jump 0 6)))
    (setq *rec-aot-ended* 1))
  nil)

(defun rec-aot-callr (pc i insn)
  "indirect callr (#x34) in a function's frame: on x86-64 with ret-pc inside caller frame, use the
   pure-leaf fast path (skip flushing r244..r251 hosted in {rbx..r15} and skip storing r254 on leaf hit!)"
  (declare (type u64 pc insn) (type u32 i) (ignore i))
  (let ((ra (ldb (byte 8 16) insn)) (ret-pc (wrap 64 (+ pc 8))))
    (declare (type u8 ra) (type u64 ret-pc))
    ;; the target is read from the context, where a call of the convention stores what the callee may read alone
    (when (= *rec-aot-frame* 1) (rec-aot-fp-int-in ra))
    (if (and (rec-aot-native-call-p) (aot-code-p ret-pc))
        (let* ((in-frame (if (aot-frame-p ret-pc) 1 0))
               (a (aref *rec-alias* ra))
               (ra-hreg (if (/= a +no-reg+) a 0)))
          (declare (type u8 in-frame a ra-hreg))
          (aot-frame-store in-frame)
          (when (= a +no-reg+)
            (rec-aot-load-ind-target ra))
          (when (= *aot-fn-kept* 0)
            (rec-store-u64 (rec-gpr-off 254) ret-pc))
          (rec-aot-emit-callr-direct *aot-base* *aot-ncode* *aot-table-sym* *aot-text-sym*
                                     ret-pc ra-hreg in-frame)
          (aot-call-returns ret-pc))
        (progn
          (aot-frame-store 0)
          (rec-aot-load-ind-target ra)
          (rec-store-u64 (rec-gpr-off 254) ret-pc)
          (rec-aot-emit-jump 0 10)))
    (setq *rec-aot-ended* 1))
  nil)

(declaim (type u8 *aot-fn-pure-leaf*))
(defparameter *aot-fn-pure-leaf* 0 "1 when current x86-64 function is a tiny pure leaf using ONLY host caller-saved regs")

(defun aot-tail-native (target)
  "a jump to TARGET's code, whose return is this function's. The return address is where this function's caller put it,
   at [r255 - SLOT] (KEPT), or in r254 of the state, and goes where the callee takes it, when that is another place"
  (declare (type u64 target))
  (let* ((word (aot-fn-word target)) (known (wrap 8 (logand word 1))) (to (aot-fn-slot word))
         (from (if (= *aot-fn-kept* 1) *aot-fn-slot* 0))
         ;; KEPT without a SLOT: no function its tails come to takes the address, or makes a call
         (test (if (or (aot-call-free-p (aot-fn-word *aot-fn-lo*) word) (and (= *aot-fn-kept* 1) (= from 0))) 0 1))
         (late 0))
    (declare (type u64 word) (type u8 known test) (type u32 to from late))
    (aot-args-in-place target)
    ;; only past the limit is it read where it lies in place already: loaded there
    (setq late (if (and (= *aot-fn-kept* 1) (= known 1) (or (= to 0) (= to from))) from 0))
    (cond ((= *aot-fn-kept* 0) (rec-aot-emit-tail-unlink target))
          ((= known 0) (rec-aot-emit-slot-load from))
          ((and (/= to 0) (/= to from)) (rec-aot-emit-slot-load from)))
    (when (and (= *aot-fn-kept* 1) (= known 0))
      (rec-store-gpr 254 0))
    (when (and (/= to 0) (/= to from))
      (rec-aot-emit-slot-put to))
    (rec-aot-emit-tail-direct target (if (= known 1) 3 8) test late))
  nil)

(defun rec-aot-tail (pc i insn)
  "a tail (#x38) in a function's frame: what the callee and the caller read stored, then the jump to the callee"
  (declare (type u64 pc insn) (type u32 i) (ignore i))
  (let* ((target (wrap 64 (+ pc (sext 32 (ldb (byte 32 0) insn)))))
         (direct (if (and (aot-fn-start-p target) (not (aot-dispatched-p target))) 1 0)))
    (declare (type u64 target) (type u8 direct))
    ;; a function that is not KEPT may leave by the stub, whose way in reads the state
    (aot-frame-store 0 (if (and (= direct 1) (= *aot-fn-kept* 1)) (logand (aot-call-args target) 7) 0))
    (cond ((not (rec-aot-native-call-p))
           (if (= direct 1)
               (rec-aot-emit-jump target 3)
               (progn (rec-mov-imm (aot-ret-reg) target) (rec-aot-emit-jump 0 10))))
          ((= direct 1) (aot-tail-native target))
          (t (when (= *aot-fn-kept* 1)
               (rec-aot-emit-slot-load *aot-fn-slot*)
               (rec-store-gpr 254 0))
             (aot-far-link target)))
    (setq *rec-aot-ended* 1))
  nil)

(defun rec-aot-jr (pc i insn)
  "indirect jump / return jr (#x35) in a function's frame: flush live-at-return aliases; jr r254 of a KEPT
   function is the host's return, another's compares first; non-r254 checks intra-function switch vs longjmp; one that
   stands for a tree of compares goes by its table"
  (declare (type u64 pc insn) (type u32 i) (ignore i))
  (let ((ra (ldb (byte 8 16) insn)))
    (declare (type u8 ra))
    (when (and (/= ra 254) (= (rec-aot-switch pc) 1))
      (setq *rec-aot-ended* 1)
      (return-from rec-aot-jr nil))
    (aot-frame-store 0 (if (and (= ra 254) (/= *rec-aot-result-reg* 255)) 1 0))
    (when (and (= ra 254) (/= *rec-aot-result-reg* 255) (not (aot-no-result-p *aot-fn-lo*)))
      (let ((a (aref *rec-alias* 0)))
        (declare (type u8 a))
        (cond ((= a *rec-aot-result-reg*) nil)
              ((/= a +no-reg+) (rec-mov *rec-aot-result-reg* a))
              (t (rec-load-gpr *rec-aot-result-reg* 0)))))
    (cond ((not (rec-aot-native-call-p))
           (rec-aot-load-ind-target ra)
           (rec-aot-emit-jump 0 10))
          ((= ra 254)
           (when (= *aot-fn-kept* 0)
             (rec-aot-load-ind-target ra))
           (rec-aot-emit-ret *aot-fn-kept*))
          (t
           (rec-aot-load-ind-target ra)
           (let ((far (if (= *aot-fn-kept* 1) 11 9)))
             (declare (type u8 far))
             (if (= *aot-fn-inside* 1)
                 (rec-aot-emit-jump 0 far)
                 (rec-aot-emit-jr-check *aot-fn-lo* (- *aot-fn-hi* *aot-fn-lo*) far)))))
    (setq *rec-aot-ended* 1))
  nil)

(defun rec-aot-atomic (insn)
  "cas, amoadd, amoand, amoor, amoxor, amoxchg and fence: flush only operand aliases, emit host atomic, reload rd if aliased"
  (declare (type u64 insn))
  (rec-aot-fp-flush-local)
  (let ((op (ldb (byte 8 56) insn)) (wc (ldb (byte 4 52) insn))
        (rd (ldb (byte 8 32) insn)) (ra (ldb (byte 8 16) insn)) (rb (ldb (byte 8 0) insn)))
    (declare (type u8 op wc rd ra rb))
    (unless (= op #x2A)
      (when (= *rec-aot-frame* 1)
        (rec-aot-fp-int-in ra)
        (rec-aot-fp-int-in rb)
        (when (= op #x24) (rec-aot-fp-int-in rd)))
      (let ((a (aref *rec-alias* ra)) (b (aref *rec-alias* rb)) (d (aref *rec-alias* rd)))
        (declare (type u8 a b d))
        (when (/= a +no-reg+) (rec-store-gpr ra a))
        (when (and (/= b +no-reg+) (/= rb ra)) (rec-store-gpr rb b))
        (when (and (= op #x24) (/= d +no-reg+) (/= rd ra) (/= rd rb)) (rec-store-gpr rd d))))
    (rec-aot-emit-atomic op wc rd ra rb)
    (unless (= op #x2A)
      (let ((d (aref *rec-alias* rd)))
        (declare (type u8 d))
        (when (/= d +no-reg+)
          (rec-load-gpr d rd)
          (setq *rec-dirty* (logior *rec-dirty* (ash 1 (rec-alias-slot d))))))
      (when (= *rec-aot-frame* 1) (rec-aot-fp-int-out rd)))
    nil))

(defmacro aot-call-scalar (symbol mask count)
  (if (eq (aot-host-key) :x86-64)
      `(progn (rec-aot-stack-args ,mask ,count)
              (rec-emit-entry-call ,symbol 2)
              (rec-aot-drop-args ,count))
      `(rec-emit-entry-call ,symbol 2)))

(defun rec-aot-hcall (pc i insn)
  "hcall K at PC: marshal arguments from state by host ABI, call host symbol, store extended return in r0"
  (declare (type u64 pc insn) (type u32 i) (ignore i))
  (let ((k (ldb (byte 32 0) insn)))
    (when (>= k *aot-nhosts*)
      (aot-refuse-start) (host-write-string "hcall ") (host-write-udec k) (host-write-string " at ")
      (host-write-hex pc 8) (host-write-string ": the host table has ") (host-write-udec *aot-nhosts*)
      (host-write-string " entries") (host-newline)
      (return-from rec-aot-hcall nil))
    (let* ((e (aot-image-at (+ *aot-hosts* (* 24 k)))) (sig (aot-image-at (aot-word (+ e 8))))
           (nsig (aot-strlen sig)) (ni 0) (nf 0) (a 2) (mask 0) (count 0))
      (declare (type u8 ni nf) (type u32 a mask count))
      (when (> nsig 14)
        (aot-refuse-start) (host-write-string "host signature exceeds 12 arguments") (host-newline)
        (return-from rec-aot-hcall nil))
      (when (= (mem-read 8 sig) (aot-ch #\*))
        (aot-refuse-start) (host-write-string "hcall ") (host-write-udec k) (host-write-string " at ")
        (host-write-hex pc 8) (host-write-string ": entry ") (host-write-udec k)
        (host-write-string " of the host table is an object") (host-newline)
        (return-from rec-aot-hcall nil))
      (if (= *rec-aot-frame* 1) (aot-frame-store) (rec-flush-dirty))
      (aot-with-saved-ctx
        (if (aot-win64-active-p)
            (progn
              (loop
                (when (>= a nsig) (return))
                (let ((c (mem-read 8 (+ sig a))) (g (- a 2)))
                  (declare (type u8 c) (type u16 g))
                  (when (< g 4)
                    (cond ((= c (aot-ch #\i)) (rec-load-gpr (aot-win64-int-reg (wrap 8 g)) g))
                          ((= c (aot-ch #\d)) (rec-aot-hcall-fp-arg 1 (wrap 8 g) g))
                          ((= c (aot-ch #\f)) (rec-aot-hcall-fp-arg 0 (wrap 8 g) g)))))
                (setq a (+ a 1)))
              (rec-aot-win64-hcall-pre)
              (rec-emit-entry-call (aot-host-symbol k) 2)
              (rec-aot-win64-hcall-post))
            (progn
              (loop
                (when (>= a nsig) (return))
                (let ((c (mem-read 8 (+ sig a))) (g (- a 2)))
                  (declare (type u8 c) (type u16 g))
                  (cond ((and (aot-host-is :x86-64)
                              (if (= c (aot-ch #\i)) (>= ni (aot-thunk-max-int-args)) (>= nf 8)))
                         (setq mask (logior mask (ash 1 g)) count (+ count 1)))
                        ((= c (aot-ch #\i)) (rec-load-gpr (aot-int-reg ni) g) (setq ni (+ ni 1)))
                        ((= c (aot-ch #\d)) (rec-aot-hcall-fp-arg 1 nf g) (setq nf (+ nf 1)))
                        ((= c (aot-ch #\f)) (rec-aot-hcall-fp-arg 0 nf g) (setq nf (+ nf 1)))))
                (setq a (+ a 1)))
              (aot-call-scalar (aot-host-symbol k) mask count))))
      (let ((r (mem-read 8 sig)))
        (declare (type u8 r))
        (cond ((= r (aot-ch #\i)) (rec-store-gpr 0 (aot-ret-reg)))
              ((= r (aot-ch #\d)) (rec-aot-hcall-ret-fp 1 0))
              ((= r (aot-ch #\f)) (rec-aot-hcall-ret-fp 0 0))
              ((= r (aot-ch #\v)) nil)
              (t (cond ((= r (aot-ch #\b)) (rec-aot-extend-ret 0))
                       ((= r (aot-ch #\B)) (rec-aot-extend-ret 1))
                       ((= r (aot-ch #\h)) (rec-aot-extend-ret 2))
                       ((= r (aot-ch #\H)) (rec-aot-extend-ret 3))
                       ((= r (aot-ch #\w)) (rec-aot-extend-ret 4))
                       ((= r (aot-ch #\W)) (rec-aot-extend-ret 5)))
                 (rec-store-gpr 0 (aot-ret-reg)))))
      (if (= *rec-aot-frame* 1) (aot-frame-load (wrap 64 (+ pc 8))) (rec-load-hot))
      nil)))

(defun aot-emit-cold-stubs ()
  "emit the single shared cold stub sequence (slow_ret, ind_jump, indmiss, epilogue) at the cold end of .text; on
   a host with native calls at its start, the first the stub C enters every block by"
  (setq *rec-aot-internal* 0)
  (aot-text-align 16)
  (let ((at elfout:*elf-ntext*))
    (declare (type u32 at))
    (rec-aot-emit-indirect-stubs *aot-base* *aot-ncode* *aot-table-sym* *aot-text-sym* *aot-save-k*)
    (dotimes (i *rec-pos*) (elfout:elf-text-byte (aref *rec-code* i)))
    (dotimes (k *rec-aot-nrel*)
      (let ((place (+ at (aref *rec-aot-rel-pos* k))))
        (declare (type u32 place))
        (aot-reloc place 4 (wrap 32 (aref *rec-aot-rel-addr* k)))))
    (setq *aot-slowret-off* (+ at *rec-aot-stub-slowret*)
          *aot-slowres-off* (+ at *rec-aot-stub-slowres*)
          *aot-farjump-off* (+ at *rec-aot-stub-farjump*)
          *aot-indjump-off* (+ at *rec-aot-stub-indjump*)
          *aot-limit-off* (+ at *rec-aot-stub-limit*)
          *aot-indmiss-off* (+ at *rec-aot-stub-indmiss*)
          *aot-epilogue-off* (+ at *rec-aot-stub-epilogue*)))
  nil)

(defun aot-write-block (i m)
  "the block at code word I, its mark M, into .text"
  (declare (type u64 i) (type u8 m))
  (let ((bpc (+ *aot-base* (* 8 i))))
    (declare (type u64 bpc))
    (setq *rec-aot-internal* (if (and (= *rec-aot-frame* 1) (= (logand m 16) 0)) 1 0)
          *aot-blk-pc* bpc)
    (unless (rec-aot-try-idiom bpc)
      (rec-translate bpc)))
  nil)

(defconstant +aot-end-words+ 6 "the most words of a return that is written again at a jump to it")

(defun aot-short-end-p (pc)
  "the block at PC, entered from this function alone, is a return and at most +aot-end-words+ words with it"
  (declare (type u64 pc))
  (let ((i (floor (- pc *aot-base*) 8)))
    (declare (type u64 i))
    (and (aot-frame-p pc) (= (logand (mem-read 8 (+ +aot-mark+ i)) 16) 0)
         (loop for e from i below (min (+ i +aot-end-words+) (floor (- *aot-fn-hi* *aot-base*) 8))
               do (let* ((w (aot-raw-word e)) (k (if (= w 0) 0 (aot-lv-insn w))))
                    (declare (type u64 w) (type u32 k))
                    (when (= w +aot-w-ret+) (return t))
                    (unless (or (= k 0) (= (aot-lv-flow k) 0)) (return nil)))))))

(defun aot-write-blocks (lo hi)
  "the function's blocks from code word LO to HI that are due now (AOT-DUE-P), each followed by the one its end goes on to
   (AOT-AFTER); one written marks the start of the next. Where a hot one ends in a jump all the same, to a short return
   (AOT-SHORT-END-P), that return is written here once more, and the jump goes (REC-AOT-COMMIT)"
  (declare (type u64 lo hi))
  (loop for i from lo below hi
        do (let ((b i))
             (declare (type u64 b))
             (loop while (and (/= b +aot-none+) (aot-due-p b))
                   do (let ((at (+ +aot-fn+ (* 8 b))))
                        (declare (type u64 at))
                        (aot-put-word at (logior (aot-word at) 64))
                        (aot-write-block b (mem-read 8 (+ +aot-mark+ b)))
                        (setq b (aot-after b *aot-blk-n*))
                        (when (and (= b +aot-none+) (= *aot-cold-now* 0) (= *aot-last-fall-ok* 1)
                                   (aot-short-end-p *aot-last-fall-pc*))
                          (let ((end (floor (- *aot-last-fall-pc* *aot-base*) 8)))
                            (declare (type u64 end))
                            (aot-write-block end (mem-read 8 (+ +aot-mark+ end)))))))))
  nil)

(defun aot-entry-write (at target)
  "the table's entry at AT of .text, which holds its own place in the table: TARGET (an offset in .text) from the table's start"
  (declare (type u32 at target))
  (let ((v 0))
    (declare (type u32 v))
    (dotimes (i 4) (setq v (logior v (ash (mem-read 8 (+ +aot-text+ at i)) (* 8 i)))))
    (setq v (wrap 32 (- (wrap 32 (+ target v)) at)))
    (dotimes (i 4) (mem-write 8 (+ +aot-text+ at i) (ldb (byte 8 (* 8 i)) v))))
  nil)

(defun aot-link-all ()
  "patch every recorded jump/call between blocks and into shared cold stubs, once all blocks are placed in .text"
  (dotimes (k (min *aot-nfix* +aot-max-fixes+))
    (let ((at (aref *aot-fix-at* k)) (pc (aref *aot-fix-pc* k)) (kind (aref *aot-fix-add* k)))
      (declare (type u32 at) (type u64 pc) (type u8 kind))
      (cond ((= kind 6) (aot-jump-write at *aot-epilogue-off*))
            ((= kind 7) (aot-jump-write at *aot-indmiss-off*))
            ((= kind 9) (aot-jump-write at *aot-slowret-off*))
            ((= kind 14) (aot-jump-write at *aot-slowres-off*))
            ((= kind 10) (aot-jump-write at *aot-indjump-off*))
            ((= kind 11) (aot-jump-write at *aot-farjump-off*))
            ((= kind 12) (aot-jump-write at *aot-limit-off*))
            ((or (= kind 5) (= kind 13))
             (let ((e (aot-inner-at pc)))
               (declare (type u32 e))
               (if (= e 0)
                   (progn (aot-refuse-start) (host-write-string "an inner jump at .text+") (host-write-hex at 8)
                          (host-write-string " to pc ") (host-write-hex pc 8)
                          (host-write-string ", where no block starts") (host-newline))
                   (if (= kind 5)
                       (aot-jump-write at (- e 1))
                       (aot-entry-write at (- e 1))))))
            (t
             (let ((e (wrap 32 (aot-block-at pc))))
               (declare (type u32 e))
               (if (= e 0)
                   (progn (aot-refuse-start) (host-write-string "a jump at .text+") (host-write-hex at 8)
                          (host-write-string " to pc ") (host-write-hex pc 8)
                          (host-write-string ", where no external block starts") (host-newline))
                   (aot-jump-write at (+ (- e 1)
                                         (cond ((/= kind 3) 0)
                                               ((rec-aot-native-call-p)
                                                (if (aot-fn-start-p pc) (wrap 32 (ldb (byte 8 24) (aot-fn-word pc))) 0))
                                               (t *aot-save-k*))))))))))
  nil)

;;; ---- the instructions the object writes itself ----------------------------------------------------
;;; hcall, and the atomics: their plans are the one-thread values (src/isa/cbc/atomic.lisp), and the
;;; threads of a host program share an image, so each is a locked instruction here

(defun aot-emptied-p (pc)
  "true when aotopt emptied the word at PC"
  (declare (type u64 pc))
  (and (aot-code-p pc) (/= (logand (mem-read 8 (+ +aot-mark+ (floor (- pc *aot-base*) 8))) 8) 0)))

(defun rec-aot-halt (pc i)
  "the program's end at PC, or what stands after a call that never returns: back to the runtime with the exception the
   interpreter's step would leave, r0 (the status) and r255 stored"
  (declare (type u64 pc) (type u32 i))
  (aot-frame-store)
  (let ((r (rec-temp)))
    (declare (type u8 r))
    (rec-mov-imm r isa.cbc:+exc-halt+)
    (rec-state-out (slot-offset isa.cbc::cbc isa.cbc::exc) 8 r))
  (rec-store-pc (rec-pc-off) pc)
  (rec-store-pc (rec-npc-off) pc)
  (aot-kept-store)
  (rec-mov-imm (aot-ret-reg) (+ i 1))
  (rec-aot-emit-jump 0 6)
  (setq *rec-aot-ended* 1)
  nil)

(defun rec-aot-own-p (insn)
  (declare (type u64 insn))
  (let ((op (ldb (byte 8 56) insn)))
    (or (= op #x37) (and (>= op #x24) (<= op #x2A)) (aot-emptied-p *rec-insn-pc*)
        (and (= *aot-standalone* 1) (= op #x36))
        (and (= *rec-aot-frame* 1) (>= op #x30) (<= op #x35)) (and (= *rec-aot-frame* 1) (= op #x38))
        (and (= *rec-aot-frame* 1) (= op #x3F))
        (and (= *rec-aot-frame* 1) (rec-aot-fp-own-p insn)))))

(defun rec-aot-own (pc i insn)
  (declare (type u64 pc insn) (type u32 i))
  (let ((op (ldb (byte 8 56) insn)))
    (declare (type u8 op))
    (cond ((aot-emptied-p pc) nil)                       ; aotopt dropped it: nothing
          ((= op #x37) (rec-aot-hcall pc i insn))
          ((and (= *aot-standalone* 1) (= op #x36)) (rec-aot-sys-native (ldb (byte 32 0) insn)))
          ((and (>= op #x30) (<= op #x32)) (rec-aot-branch pc i insn))
          ((= op #x33) (rec-aot-call pc i insn))
          ((= op #x34) (rec-aot-callr pc i insn))
          ((= op #x35) (rec-aot-jr pc i insn))
          ((= op #x38) (rec-aot-tail pc i insn))
          ((= op #x3F) (rec-aot-halt pc i))
          ((and (>= op #x24) (<= op #x2A)) (rec-aot-atomic insn))
          (t (rec-aot-fp-own pc i insn)))))

(defun rec-aot-frame-pc-p (pc)
  (declare (type u64 pc))
  (aot-frame-p pc))

;;; ---- the host's objects and the thunks -------------------------------------------------------------

(defun aot-host-objects (image)
  "each host object's word in the image's copy in .data (IMAGE its place there): an absolute relocation to
   its name, which the link fills with the object's address (tools/xcc/README.md, Calls of the host)"
  (declare (type u32 image))
  (dotimes (k *aot-nhosts*)
    (let* ((e (aot-image-at (+ *aot-hosts* (* 24 k)))) (name (aot-image-at (aot-word e)))
           (sig (aot-image-at (aot-word (+ e 8)))))
      (when (= (mem-read 8 sig) (aot-ch #\*))
        (elfout:elf-reloc elfout:+elf-data+ (+ image (- (+ *aot-hosts* (* 24 k) 16) *aot-base*))
                          (elfout:elf-symbol name (aot-strlen name) elfout:+elf-undef+ 0 0 elfout:+elf-object+ 1)
                          (aot-abs64) 0))))
  nil)

;;; ---- the host's ways into the image's functions ---------------------------------------------------
;;; A host calls an image's function by a thunk's name (an image without an entry exports its functions) or
;;; by the address the bitcode gave it (a kit hands its recompiler the steps its blocks call), the function's
;;; own: the runtime writes `call [rip+slot]` over the function's first word in the image's memory, the slot
;;; naming cbc_aot_enter and the function's descriptor (runtime.c). cbc_aot_fns holds their number, then
;;; each descriptor: the function's address, its signature (the host table's letters) and its name, each
;;; ended by a zero, the whole to a multiple of 8; a thunk's is one of them.

(defun aot-thunk-p (at)
  "true when the symbol table's function at AT gets a thunk: an image without an entry's, not static, with
   a signature"
  (declare (type u64 at))
  (and (= *aot-entry* 0) (= (logand (aot-word (+ at 8)) 2) 0) (> (aot-word (+ at 24)) 0)))

(defun aot-listed-p (at)
  "true when cbc_aot_fns lists the symbol table's entry at AT: a function whose address the code or the
   data holds, or one with a thunk"
  (declare (type u64 at))
  (and (= (logand (aot-word (+ at 8)) 1) 1) (or (aot-taken-p (aot-word at)) (aot-thunk-p at))))

(defun aot-thunk (desc name nlen sig nsig data call)
  "the thunk of the function whose descriptor is at DESC of .data (its name at NAME, NLEN bytes, its
   signature at SIG, NSIG bytes), DATA and CALL the symbols of .data and cbc_aot_call; a function whose
   integer arguments exceed the host ABI's thunk register limit has none, which is said"
  (declare (type u64 name sig) (type u32 desc nlen nsig data call))
  (let ((ni 0))
    (declare (type u32 ni))
    (dotimes (j nsig) (when (= (mem-read 8 (+ sig j)) (aot-ch #\i)) (setq ni (+ ni 1))))
    ;; the result's class counts if it is i: one fewer argument
    (when (= (mem-read 8 sig) (aot-ch #\i)) (setq ni (- ni 1)))
    (let ((max-int (aot-active-thunk-max-int-args)))
      (declare (type u32 max-int))
      (when (> ni max-int)
        (host-write-string "cbcaot: no thunk for ")
        (dotimes (j nlen) (run:host-write-char (mem-read 8 (+ name j))))
        (host-write-string ": its ") (host-write-udec ni)
        (host-write-string " integer arguments exceed the ") (host-write-udec max-int)
        (host-write-string " register arguments cbc_aot_call reads") (host-newline)
        (return-from aot-thunk nil))))
  (aot-text-align 16)
  (let ((stub elfout:*elf-ntext*))
    (declare (type u32 stub))
    (if (aot-win64-active-p)
        (rec-aot-emit-win64-thunk)
        (rec-aot-emit-thunk))
    (dotimes (i *rec-pos*) (elfout:elf-text-byte (aref *rec-code* i)))
    (dotimes (k *rec-aot-nrel*)
      (let ((kind (aref *rec-aot-rel-kind* k)) (place (+ stub (aref *rec-aot-rel-pos* k))))
        (declare (type u8 kind) (type u32 place))
        (if (= kind 4)
            (aot-emit-reloc place 4 data desc)
            (aot-emit-reloc place 0 call 0))))
    (elfout:elf-symbol name nlen elfout:+elf-text+ stub *rec-pos* elfout:+elf-func+ 1))
  nil)

(defun aot-fns ()
  "cbc_aot_fns and the thunks (the comment above)"
  (let ((data (aot-symbol "cbc_aot_data" elfout:+elf-data+ 0 0 elfout:+elf-object+ 0))
        (call (aot-symbol "cbc_aot_call" elfout:+elf-undef+ 0 0 elfout:+elf-func+ 1))
        (n 0) (start 0) (at +aot-syms+))
    (declare (type u32 data call start) (type u64 n at))
    (dotimes (k *aot-nsyms*)
      (when (aot-listed-p at) (setq n (+ n 1)))
      (setq at (aot-sym-next at)))
    ;; the runtime makes the code's pages executable, apart from the data's
    (when (and (> n 0) (= (logand *aot-flags* 2) 0))
      (aot-refuse-start) (host-write-string "the image's flags are ") (host-write-hex *aot-flags* 2)
      (host-write-string ": its data may share the page of its code's end at ")
      (host-write-hex (+ *aot-base* (* 8 *aot-ncode*)) 8)
      (host-write-string ", and a host may be given the address of ") (host-write-udec n)
      (host-write-string " of its functions: an image of xcc --native starts the data on the next page (bit 1)")
      (host-newline)
      (return-from aot-fns nil))
    (loop while (/= (logand elfout:*elf-ndata* 7) 0) do (elfout:elf-data-byte 0))
    (setq start elfout:*elf-ndata*)
    (aot-data-word n)
    (setq at +aot-syms+)
    (dotimes (k *aot-nsyms*)
      (when (aot-listed-p at)
        (let* ((nlen (wrap 32 (aot-word (+ at 16)))) (nsig (wrap 32 (aot-word (+ at 24))))
               (name (+ at 32)) (sig (+ at 32 (* 8 (ceiling nlen 8)))) (desc elfout:*elf-ndata*))
          (declare (type u32 nlen nsig desc) (type u64 name sig))
          (aot-data-word (aot-word at))
          (dotimes (j nsig) (elfout:elf-data-byte (mem-read 8 (+ sig j))))
          (elfout:elf-data-byte 0)
          (dotimes (j nlen) (elfout:elf-data-byte (mem-read 8 (+ name j))))
          (elfout:elf-data-byte 0)
          (loop while (/= (logand elfout:*elf-ndata* 7) 0) do (elfout:elf-data-byte 0))
          (when (aot-thunk-p at)
            (aot-thunk desc name nlen sig nsig data call))))
      (setq at (aot-sym-next at)))
    (aot-symbol "cbc_aot_fns" elfout:+elf-data+ start (- elfout:*elf-ndata* start) elfout:+elf-object+ 1))
  nil)

;;; ---- names for a profile and a debugger ------------------------------------------------------------
;;; Each function of the symbol table (xcc writes the static ones too) is a local symbol of .text at the
;;; block of its entry, NAME.cbc, apart from an exported function's thunk (NAME): perf and gdb name the C
;;; function a sample or a frame of the blocks is in. Its size is 0, so a reader takes it to the next symbol:
;;; the blocks are in the order of their addresses, a function's own after its entry's.

(defun aot-block-at (pc)
  "the offset in .text of the block that starts at PC, + 1; 0 where none does (cbc_aot_table)"
  (declare (type u64 pc))
  (let ((v 0))
    (declare (type u64 v))
    (when (aot-code-p pc)
      (let ((p (+ +aot-data+ *aot-table-off* (* 4 (floor (- pc *aot-base*) 8)))))
        (declare (type u64 p))
        (dotimes (i 4) (setq v (logior v (ash (mem-read 8 (+ p i)) (* 8 i)))))))
    (if (rec-aot-native-call-p) (logand v +aot-off-mask+) v)))

(defun aot-names ()
  "the local symbols of the functions' blocks (the comment above)"
  (let ((at +aot-syms+))
    (declare (type u64 at))
    (dotimes (k *aot-nsyms*)
      (let ((nlen (wrap 32 (aot-word (+ at 16)))) (off (aot-block-at (aot-word at))))
        (declare (type u32 nlen) (type u64 off))
        (when (and (= (logand (aot-word (+ at 8)) 1) 1) (> off 0))
          (dotimes (j nlen) (mem-write 8 (+ +aot-names+ j) (mem-read 8 (+ at 32 j))))
          (mem-write 8 (+ +aot-names+ nlen) (aot-ch #\.))
          (mem-write 8 (+ +aot-names+ nlen 1) (aot-ch #\c))
          (mem-write 8 (+ +aot-names+ nlen 2) (aot-ch #\b))
          (mem-write 8 (+ +aot-names+ nlen 3) (aot-ch #\c))
          (elfout:elf-symbol +aot-names+ (+ nlen 4) elfout:+elf-text+ (- off 1) 0 elfout:+elf-func+ 0)
          (when (aot-code-p (aot-word at))
            (elfout:dwarf-record-func (+ at 32) nlen (wrap 32 (floor (- (aot-word at) *aot-base*) 8)) (wrap 32 (- off 1))))))
      (setq at (aot-sym-next at))))
  nil)

;;; ---- the image's objects, for the host ----------------------------------------------------------
;;; The image's words and zeroed bytes live at its base, where its code reads them (the native memory mode);
;;; the runtime maps the same pages over cbc_aot_home, a page-aligned block of the object's .bss
;;; (runtime.c), so each object the image exports is a symbol of .bss at its place there: the host reads and
;;; writes the bytes the bitcode does, through any relocation.

(defun aot-home-size ()
  "the image's words and zeroed bytes, in whole pages"
  (wrap 32 (* 4096 (ceiling (+ (* 8 *aot-words*) *aot-bss*) 4096))))

(defun aot-data-symbols (home)
  "each object the symbol table names (flags bit 0 clear) as a symbol of .bss at its place in the home at HOME"
  (declare (type u32 home))
  (let ((at +aot-syms+) (top (+ *aot-base* (* 8 *aot-words*) *aot-bss*)))
    (declare (type u64 at top))
    (dotimes (k *aot-nsyms*)
      (let ((v (aot-word at)) (nlen (wrap 32 (aot-word (+ at 16)))))
        (declare (type u64 v) (type u32 nlen))
        (when (= (logand (aot-word (+ at 8)) 1) 0)
          (if (and (>= v *aot-base*) (< v top))
              (elfout:elf-symbol (+ at 32) nlen elfout:+elf-bss+ (+ home (- v *aot-base*)) 0 elfout:+elf-object+ 1)
              (progn (aot-refuse-start) (host-write-string "the object ")
                     (dotimes (j nlen) (run:host-write-char (mem-read 8 (+ at 32 j))))
                     (host-write-string " at ") (host-write-hex v 8)
                     (host-write-string " is outside the image's words and zeroed bytes") (host-newline)))))
      (setq at (aot-sym-next at))))
  nil)

;;; ---- the object --------------------------------------------------------------------------------

(defun aot-data-word (w)
  "the 64-bit little-endian word W at the end of .data"
  (declare (type u64 w))
  (dotimes (i 8) (elfout:elf-data-byte (ldb (byte 8 (* 8 i)) w))))

;;; ---- a block's words simplified (aotopt) -----------------------------------------------------------
;;; Liz's E1 on #214 (notas DESENHO-EGRAPH.md): before the blocks are translated, each segment of the code (the
;;; words between two places a block may start, cut before an instruction the pass does not model) goes
;;; through the e-graph's store (src/isel/egcore.lisp): each value it computes a class, its operands the
;;; classes of its registers, memory a version that each store moves on (a load of what the last store wrote,
;;; at the version it left, is that value); equal terms share a class (CSE). Then:
;;;   - an operand reads the first register that held its class, while that one still does (copy propagation);
;;;   - an instruction whose class a register already holds becomes a copy from it;
;;;   - a write that no kept instruction reads before the register is written again is dropped, a register being
;;;     live at the segment's end where its function's liveness says so (E3, below), every one outside a function.
;;; The words are rewritten where cbcaot reads them (+aot-load+; the object's copy of the image, which the
;;; runtime runs and interprets, was written before); a dropped one is emptied (+aot-mark+ bit 3) and its
;;; block writes nothing for it (rec-aot-own). Without axioms the store only shares equal terms: proved
;;; identities come with the next step.
;;;
;;; What the pass knows of an instruction is its description's (#1300: src/isa/cbc read by the symexec of its
;;; semantics, isel's GUEST-WRITES), not a list of opcode numbers. An instruction is
;;;   - a value: its one write is a register field's, of an expression of register fields, at most one other field
;;;     (an immediate) and at most one memory read at an address of those (a load): no effect, no raise, no other
;;;     state (the pc);
;;;   - a store: its one write is memory's, of one register field's bits at an address of register fields and at
;;;     most one immediate;
;;;   - neither, which ends a segment: a raise (a division by zero), a branch, a call, another effect, and an
;;;     atomic access, whose memory order the description declares (+CBC-ORDERS+): another thread orders it.
;;; A value's operation is its meaning: its expression simplified (isel's SIMP, a register as wide as its file)
;;; with its register fields and its immediate made place-holders, one number for each distinct one, so that two
;;; instructions of one meaning make one node. One whose meaning is a source register is a copy of it (zext64,
;;; sext64); one whose meaning is a source register where its immediate is 0, a copy there (addi). A load at the
;;; address form and width of the last store reads its own expression with the store's bits in place of its
;;; memory read, simplified (the byte orders cancel): an operation on the stored register, or a copy of it.
;;; DEFINE-AOT-VN writes the pass's view of each word (AOT-VN-INSN, then the AOT-VN- readers of what it is) from
;;; the description at build time; AOT-VN-DESCRIBE says it, an instruction a line (tests/rec/aotvn.lisp).

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *aot-vn-isa* 'isa.cbc::cbc "the ISA whose words aotopt reads")
  (defparameter *aot-vn-abi* 'core::xcc "the convention its code keeps at a call and a return (src/core/abi.lisp)")
  (defparameter *aot-vn-max-srcs* 4 "the most register fields one instruction the pass models reads (*aot-opt-cls*)")

  (defun aot-vn-named-p (x name)
    "is X a symbol named NAME (core's MEM-READ, MEM-WRITE and RAISE, as the symexec writes them)?"
    (and (symbolp x) x (string= (symbol-name x) name)))

  (defun aot-vn-mem-read-p (x)
    "is X a memory-read effect symbol (flat MEM-READ or wide-space WMEM-READ)?"
    (or (aot-vn-named-p x "MEM-READ") (aot-vn-named-p x "WMEM-READ")))

  (defun aot-vn-mem-write-p (x)
    "is X a memory-write effect symbol (flat MEM-WRITE or wide-space WMEM-WRITE)?"
    (or (aot-vn-named-p x "MEM-WRITE") (aot-vn-named-p x "WMEM-WRITE")))

  (defun aot-vn-fields (insn) (mapcar #'first (insn-fields insn)))

  (defun aot-vn-simp (insn x)
    "X, an expression of INSN's fields, simplified: a sign extension and a wrap of an integer folded, then isel's
     SIMP with INSN's field widths and a register (:reg F) as wide as its file"
    (let* ((isa (insn-isa insn))
           (file (find :gpr (core::find-regs isa) :key #'core::rf-role))
           (w (and file (core::rf-width file)))
           (isel::*pure-fns* (isel::guest-readers isa))
           (isel::*field-widths* (isel::guest-field-widths isa insn))
           (isel::*uwidth-leaf* (lambda (y) (and w (consp y) (eq (car y) :reg) w))))
      (labels ((fold (y)
                 (if (or (atom y) (eq (car y) 'quote))
                     y
                     (let ((y (cons (car y) (mapcar #'fold (cdr y)))))
                       (if (and (member (car y) '(wrap sext)) (= (length y) 3) (integerp (second y))
                                (> (second y) 0) (integerp (third y)))
                           (let ((v (ldb (byte (second y) 0) (third y))))
                             (if (and (eq (car y) 'sext) (logbitp (1- (second y)) v)) (- v (ash 1 (second y))) v))
                           y)))))
        (isel::simp (fold x)))))

  (defun aot-vn-scan (x fields)
    "what X reads -> (values REGS IMMS MEMS ODD): the fields of FIELDS it reads as registers ((:reg F)) and as
     values (an immediate), each in FIELDS' order; its memory reads (MEM-READ n a); true when it reads anything
     else (state such as the pc, a register no field names, a value the symexec does not know)"
    (let ((regs nil) (imms nil) (mems nil) (odd nil))
      (labels ((walk (y)
                 (cond ((member y '(t nil)) nil)
                       ((keywordp y) (when (eq y :unknown) (setq odd t)))
                       ((symbolp y) (cond ((member y fields) (pushnew y imms))
                                          ((and (constantp y) (integerp (symbol-value y))) nil)
                                          (t (setq odd t))))
                       ((atom y) nil)
                       ((eq (car y) 'quote) nil)
                       ((eq (car y) :reg)
                        (if (and (= (length y) 2) (member (second y) fields)) (pushnew (second y) regs) (setq odd t)))
                       ((aot-vn-mem-read-p (car y)) (pushnew y mems :test #'equal) (mapc #'walk (cddr y)))
                       (t (mapc #'walk (cdr y))))))
        (walk x))
      (values (remove-if-not (lambda (f) (member f regs)) fields)
              (remove-if-not (lambda (f) (member f imms)) fields)
              mems odd)))

  (defun aot-vn-place (x regs imms)
    "X with each register field of REGS a place-holder (:src K), K its place in REGS, and each field of IMMS :imm"
    (sublis (append (loop for f in regs for k from 0 collect (cons (list :reg f) (list :src k)))
                    (mapcar (lambda (f) (cons f :imm)) imms))
            x :test #'equal))

  (defun aot-vn-ordered (insn)
    "the memory order the description declares for INSN (+CBC-ORDERS+, by its name without the width), or nil"
    (cdr (assoc (string-right-trim "0123456789" (symbol-name (insn-name insn))) isa.cbc::+cbc-orders+
                :key #'symbol-name :test #'string=)))

  (defun aot-vn-reading (insn)
    "INSN as aotopt reads it (the section's header): (:value DST SRCS IMM X LOAD), X its expression simplified and
     LOAD its memory read (MEM-READ n a) or nil; (:store BITS SRCS IMM ADDR VALUE), SRCS the address's register
     fields then the value's one; or (:none WHY)"
    (let* ((fields (aot-vn-fields insn))
           (order (aot-vn-ordered insn))
           (npc (list :place (getf (find-control (insn-isa insn) nil) :npc)))
           (w (and (not order) (ignore-errors (isel::guest-writes insn (isel::guest-assumptions insn)))))
           (key (car (first w))) (x (cdr (first w)))
           ;; its effects' names: a raise, a memory write, a call
           (effects (loop for q in w when (and (consp (car q)) (eq (car (car q)) :effect)) collect (second (car q))))
           (call (find-if-not (lambda (f) (or (aot-vn-named-p f "RAISE") (aot-vn-mem-write-p f))) effects)))
      (cond
        (order (list :none (format nil "an atomic access, ~(~A~)" order)))
        ((assoc :unsupported w) (list :none "its body is not read"))
        ((null w) (list :none "it writes nothing"))
        ((find-if (lambda (f) (aot-vn-named-p f "RAISE")) effects) (list :none "it raises"))
        ((assoc npc w :test #'equal) (list :none "it branches"))
        (call (list :none (format nil "it calls ~(~A~)" call)))
        ((cdr w) (list :none (format nil "it writes ~D places" (length w))))
        ;; a value: one register field written
        ((and (consp key) (eq (car key) :reg) (= (length key) 2) (member (second key) fields))
         (let ((s (aot-vn-simp insn x)))
           (multiple-value-bind (regs imms mems odd) (aot-vn-scan s fields)
             (cond (odd (list :none "its value reads more than its fields"))
                   ((cdr imms) (list :none "its value reads two immediates"))
                   ((cdr mems) (list :none "its value reads memory twice"))
                   ((and mems (or (not (integerp (second (first mems))))
                                  (nth-value 2 (aot-vn-scan (third (first mems)) fields))))
                    (list :none "its load's width or address is more than its fields"))
                   ((> (length regs) *aot-vn-max-srcs*)
                    (list :none (format nil "it reads ~D registers, past ~D" (length regs) *aot-vn-max-srcs*)))
                   (t (list :value (second key) regs (first imms) s (first mems)))))))
        ;; a store: one memory write
        ((and (consp key) (eq (car key) :effect) (aot-vn-mem-write-p (second key))
              (consp x) (= (length x) 4) (integerp (second x)))
         (multiple-value-bind (aregs aimms amems aodd) (aot-vn-scan (third x) fields)
           (multiple-value-bind (vregs vimms vmems vodd) (aot-vn-scan (fourth x) fields)
             (cond ((or aodd vodd amems vmems) (list :none "its store reads more than its fields"))
                   ((or vimms (/= (length vregs) 1)) (list :none "it stores more than one register's value"))
                   ((cdr aimms) (list :none "its address reads two immediates"))
                   ((> (1+ (length aregs)) *aot-vn-max-srcs*)
                    (list :none (format nil "it reads ~D registers, past ~D" (1+ (length aregs)) *aot-vn-max-srcs*)))
                   (t (list :store (second x) (append aregs vregs) (first aimms)
                            (aot-vn-simp insn (third x)) (aot-vn-simp insn (fourth x))))))))
        ((and (consp key) (eq (car key) :effect)) (list :none "its store's width is not a number"))
        (t (list :none "it writes state other than a register field and memory")))))

  (defun aot-vn-check-fields (insn names)
    "each register field of INSN in NAMES within the 8 bits of the pass's 256 registers, else an error naming it"
    (dolist (f (insn-fields insn))
      (when (and (member (first f) names) (> (third f) 8))
        (error "aotopt: ~A's register field ~A is ~D bits, past the 8 of the pass's 256 registers"
               (insn-name insn) (first f) (third f)))))

  (defun aot-vn-forward (l lr s sr op-of)
    "what a load L (its reading LR) reads right after a store S (SR): 1 a copy of the stored register, the code of
     an operation on it (its OP-OF + 1), or nil where the width or the address form differ, or the load's value
     reads more than its memory read"
    (let* ((m (sixth lr)) (lf (aot-vn-fields l)) (sf (aot-vn-fields s)) (vreg (car (last (third sr)))))
      (multiple-value-bind (lregs limms) (aot-vn-scan (third m) lf)
        (multiple-value-bind (sregs simms) (aot-vn-scan (fifth sr) sf)
          (when (and (eql (second m) (second sr)) (= (length lregs) 1) (= (length sregs) 1)
                     (equal (aot-vn-place (third m) lregs limms) (aot-vn-place (fifth sr) sregs simms))
                     (multiple-value-bind (r i ms o) (aot-vn-scan (subst 0 m (fifth lr) :test #'equal) lf)
                       (not (or r i ms o))))
            (let ((y (aot-vn-simp s (subst (sixth sr) m (fifth lr) :test #'equal))))
              (multiple-value-bind (r i ms o) (aot-vn-scan y sf)
                (when (and (equal r (list vreg)) (not (or i ms o)))
                  (let ((form (aot-vn-place y r nil)))
                    (if (equal form '(:src 0)) 1 (1+ (funcall op-of form))))))))))))

  (defvar *aot-vn-table* nil "AOT-VN-TABLE's answer, once made")

  (defun aot-vn-table ()
    "the pass's view of *AOT-VN-ISA* -> (ENTRIES FORMS FWD): ENTRIES each instruction that is a value or a store,
     (insn reading op copy copy-src), its number K its place + 1: OP a value's operation (its form's place in
     FORMS + 1; 0 for a copy), COPY 1 for a copy of source COPY-SRC, 2 for one where its immediate is 0; FWD
     ((kl ks . code) ...) what load kl reads right after store ks (AOT-VN-FORWARD)"
    (or *aot-vn-table*
        (let ((forms nil) (entries nil) (fwd nil))
          (labels ((op-of (form)
                     (1+ (or (position form forms :test #'equal)
                             (progn (setq forms (append forms (list form))) (1- (length forms)))))))
            (dolist (i (isa-insn-list *aot-vn-isa*))
              (let ((r (aot-vn-reading i)))
                (case (first r)
                  (:value
                   (destructuring-bind (dst srcs imm x load) (rest r)
                     (declare (ignore load))
                     (aot-vn-check-fields i (cons dst srcs))
                     (let* ((form (aot-vn-place x srcs (and imm (list imm))))
                            (x0 (and imm (aot-vn-simp i (subst 0 imm x))))
                            (always (and (consp form) (eq (car form) :src) (second form)))
                            (at0 (and (consp x0) (eq (car x0) :reg) (position (second x0) srcs))))
                       (push (list i r (if always 0 (op-of form)) (cond (always 1) (at0 2) (t 0)) (or always at0 0))
                             entries))))
                  (:store (aot-vn-check-fields i (third r)) (push (list i r 0 0 0) entries)))))
            (setq entries (nreverse entries))
            (loop for l in entries for kl from 1
                  when (and (eq (first (second l)) :value) (sixth (second l)))
                    do (loop for s in entries for ks from 1
                             when (eq (first (second s)) :store)
                               do (let ((code (aot-vn-forward (first l) (second l) (first s) (second s) #'op-of)))
                                    (when code (push (list* kl ks code) fwd))))))
          (setq *aot-vn-table* (list entries forms (nreverse fwd))))))

  (defun aot-vn-copy-entry ()
    "the entry of the instruction aotopt writes a copy as: one whose meaning is its one source register, with no
     field but that and its destination"
    (or (find-if (lambda (e) (and (= (fourth e) 1) (= (length (insn-fields (first e))) 2)
                                  (not (eq (second (second e)) (first (third (second e)))))))
                 (first (aot-vn-table)))
        (error "aotopt: ~A has no instruction whose meaning is its one source register, to write a copy as"
               *aot-vn-isa*)))

  (defun aot-vn-describe ()
    "the pass's view of each instruction (the section's header), a line each, then what a load reads right after
     a store, then the count of operations"
    (destructuring-bind (entries forms fwd) (aot-vn-table)
      (flet ((nm (x) (string-downcase (symbol-name x))))
        (dolist (i (isa-insn-list *aot-vn-isa*))
          (let* ((e (find i entries :key #'first)) (r (if e (second e) (aot-vn-reading i))))
            (format t "~A: " (nm (insn-name i)))
            (case (first r)
              (:none (format t "neither: ~A" (second r)))
              (:store (format t "store of ~D bits, from~{ ~A~}~@[ ~A~]" (second r) (mapcar #'nm (third r))
                              (and (fourth r) (nm (fourth r)))))
              (t (if (= (fourth e) 1)
                     (format t "~A = copy of ~A" (nm (second r)) (nm (nth (fifth e) (third r))))
                     (format t "~A = operation ~D of~{ ~A~}~@[ ~A~]~@[, a load of ~D bits~]~@[; a copy of ~A where the immediate is 0~]"
                             (nm (second r)) (third e) (mapcar #'nm (third r)) (and (fourth r) (nm (fourth r)))
                             (and (sixth r) (second (sixth r)))
                             (and (= (fourth e) 2) (nm (nth (fifth e) (third r))))))))
            (terpri)))
        (dolist (f fwd)
          (let ((l (first (nth (1- (first f)) entries))) (s (first (nth (1- (second f)) entries)))
                (sharer (find (1- (cddr f)) entries :key #'third)))
            (format t "~A after ~A: ~A~%" (nm (insn-name l)) (nm (insn-name s))
                    (if (= (cddr f) 1)
                        "a copy of the stored register"
                        (format nil "operation ~D of the stored register~@[, ~A's~]" (1- (cddr f))
                                (and sharer (nm (insn-name (first sharer)))))))))
        (format t "~D operations; ~D instructions a value or a store, ~D neither~%" (length forms) (length entries)
                (- (length (isa-insn-list *aot-vn-isa*)) (length entries)))))))

;; the pass's view of a word, as functions of its number K (AOT-VN-INSN's: 0 neither a value nor a store, else the
;; place + 1 of its entry in AOT-VN-TABLE), J a source's place in its fields (AOT-VN-READING's SRCS), W the word
(defmacro define-aot-vn ()
  (destructuring-bind (entries forms fwd) (aot-vn-table)
    (declare (ignore forms))
    (labels ((field (i name) (find name (insn-fields i) :key #'first))
             (by-k (fn &optional (default 0))
               `(case k ,@(loop for e in entries for k from 1 for v = (funcall fn e)
                                unless (eql v default) collect `(,k ,v))
                  (t ,default)))
             (by-k-j (fn &optional (default 0))
               `(case k ,@(loop for e in entries for k from 1
                                collect `(,k (case j ,@(loop for f in (third (second e)) for j from 0
                                                             collect `(,j ,(funcall fn e f)))
                                               (t ,default))))
                  (t ,default)))
             (get (i name) (let ((f (field i name))) `(ldb (byte ,(third f) ,(second f)) w)))
             (put (i name) (let ((f (field i name))) `(dpb v (byte ,(third f) ,(second f)) w))))
      (let* ((copy (aot-vn-copy-entry)) (ci (first copy))
             (cd (field ci (second (second copy)))) (cs (field ci (nth (fifth copy) (third (second copy))))))
        `(progn
           (defun aot-vn-insn (insn)
             "the pass's number of the instruction word INSN (the comment above): 0 neither a value nor a store"
             (declare (type u64 insn))
             ,(core::decode-tree (isa-insn-list *aot-vn-isa*) 0
                                 (lambda (i) (let ((k (position i entries :key #'first))) (if k (1+ k) 0)))
                                 0))
           (defun aot-vn-kind (k) "1 a value, 2 a store" (declare (type u32 k))
             ,(by-k (lambda (e) (if (eq (first (second e)) :value) 1 2))))
           (defun aot-vn-op (k) "a value's operation, the op of its node (0 a copy's)" (declare (type u32 k))
             ,(by-k #'third))
           (defun aot-vn-copy (k) "1 a copy of source AOT-VN-COPY-SRC, 2 one where its immediate is 0"
             (declare (type u32 k))
             ,(by-k #'fourth))
           (defun aot-vn-copy-src (k) (declare (type u32 k)) ,(by-k #'fifth))
           (defun aot-vn-nsrc (k) "the register fields it reads: a store's address's, then its value's"
             (declare (type u32 k))
             ,(by-k (lambda (e) (length (third (second e))))))
           (defun aot-vn-load (k) "1 a value that reads memory" (declare (type u32 k))
             ,(by-k (lambda (e) (if (and (eq (first (second e)) :value) (sixth (second e))) 1 0))))
           (defun aot-vn-imm-p (k) "1 when it reads an immediate" (declare (type u32 k))
             ,(by-k (lambda (e) (if (fourth (second e)) 1 0))))
           (defun aot-vn-src-is-dst (k j) "1 when source J's field is the value's destination too (it stays)"
             (declare (type u32 k j))
             ,(by-k-j (lambda (e f) (if (eq f (second (second e))) 1 0))))
           (defun aot-vn-src (k j w) "the register source J of word W names" (declare (type u32 k j) (type u64 w))
             ,(by-k-j (lambda (e f) (get (first e) f))))
           (defun aot-vn-set-src (k j w v) "word W with source J's field set to register V"
             (declare (type u32 k j) (type u64 w v))
             ,(by-k-j (lambda (e f) (put (first e) f)) 'w))
           (defun aot-vn-dst (k w) "the register a value of word W writes" (declare (type u32 k) (type u64 w))
             ,(by-k (lambda (e) (if (eq (first (second e)) :value) (get (first e) (second (second e))) 0))))
           (defun aot-vn-imm (k w) "the bits of word W's immediate" (declare (type u32 k) (type u64 w))
             ,(by-k (lambda (e) (if (fourth (second e)) (get (first e) (fourth (second e))) 0))))
           (defun aot-vn-fwd (kl ks) "what load KL reads right after store KS (AOT-VN-FORWARD): 0 nothing known"
             (declare (type u32 kl ks))
             (case kl
               ,@(loop for kl in (remove-duplicates (mapcar #'first fwd))
                       collect `(,kl (case ks ,@(loop for f in fwd when (= (first f) kl) collect `(,(second f) ,(cddr f)))
                                       (t 0))))
               (t 0)))
           (defun aot-vn-copy-word (d s)
             ,(format nil "the word of a copy of register S into register D: ~(~A~)" (insn-name ci))
             (declare (type u64 d s))
             (logior ,(insn-match ci) (ash (ldb (byte ,(third cd) 0) d) ,(second cd))
                     (ash (ldb (byte ,(third cs) 0) s) ,(second cs)))))))))

(define-aot-vn)

;;; ---- a function's liveness, from the description (E3) ----------------------------------------------------
;;; Liz's E3 on #214 (#963, #965): which registers a function of the symbol table reads before it writes them
;;; again, word by word, so that aotopt drops a write no path of the function reads, not only one its segment
;;; overwrites (a copy whose register both arms of a branch write first, a 0 or 1 that only the branch after
;;; it reads). Each instruction is read from its description, as aotopt's are (GUEST-WRITES, the state's
;;; readers pure): the registers it reads (its register fields and the fixed numbers it names, in a value, an
;;; address, a condition, the next pc), those it writes, and where it goes on: the next word; its pc-relative
;;; target alone (br); one of them (bnz, bz); or out of what the analysis sees, where every register is live:
;;; a call (a jump that writes a register too, the link), a jump through a register, an effect (sys and hcall
;;; declare they read every register), a raise, a word of no instruction, a target outside the function. A
;;; word's live-in is (its live-out but what it writes) and what it reads, its live-out its successors'
;;; live-ins, worked out backward over the function until none changes. A block entered from outside (a
;;; return, the runtime, a thunk) changes nothing here: a word's live-in holds for every path to it.

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun aot-lv-number (r)
    "the register number R names, a number or a constant's name (+REG-LR+), or nil"
    (cond ((integerp r) r)
          ((and (symbolp r) r (not (keywordp r)) (constantp r) (integerp (symbol-value r))) (symbol-value r))
          (t nil)))

  (defun aot-lv-regs (x fields)
    "the registers X reads -> (values FIELDS NUMBERS ODD): the register fields of FIELDS, the fixed numbers, and
     true where it reads one it cannot name or a value the symexec does not know"
    (let ((fs nil) (ns nil) (odd nil))
      (labels ((walk (y)
                 (cond ((eq y :unknown) (setq odd t))
                       ((atom y) nil)
                       ((eq (car y) 'quote) nil)
                       ((eq (car y) :reg)
                        (cond ((/= (length y) 2) (setq odd t))
                              ((member (second y) fields) (pushnew (second y) fs))
                              ((aot-lv-number (second y)) (pushnew (aot-lv-number (second y)) ns))
                              (t (setq odd t))))
                       (t (mapc #'walk (cdr y))))))
        (walk x))
      (values fs ns odd)))

  (defun aot-lv-target-form (x pc fields)
    "X, a next pc, as a pc-relative target: true when it reads the pc place PC and fields, and no register"
    (and (consp x) (not (equal x pc))
         (multiple-value-bind (fs ns odd) (aot-lv-regs x fields) (not (or fs ns odd)))
         (labels ((has (y) (or (equal y pc) (and (consp y) (some #'has (cdr y)))))) (has x))))

  (defun aot-lv-link ()
    "the register number of the convention's link (*AOT-VN-ABI*: where a call leaves the return address)"
    (core::abi-reg-number *aot-vn-abi* (core::abi *aot-vn-abi* :link)))

  (defun aot-lv-abi-numbers (which)
    "the registers a function may read past an exit of the convention (*AOT-VN-ABI*), sorted: WHICH :call, those
     the callee may read at its entry (the arguments, the struct result's and the stack arguments' addresses, the
     link, the stack pointer, what the callee keeps and the reserved registers that hold a value: not
     :assembler's, :veneer's); :return, those the caller may read after it (the results, the stack pointer, what
     the callee keeps, the reserved ones that hold a value)"
    (let* ((a *aot-vn-abi*)
           (names (append (if (eq which :call)
                              (append (core::abi-args a :int)
                                      (remove nil (list (core::abi a :struct-result) (core::abi a :stack-args)
                                                        (core::abi a :link))))
                              (core::abi-results a :int))
                          (remove nil (list (core::abi a :sp)))
                          (core::abi a :callee-saved)
                          (loop for (role reg) in (core::abi a :reserved)
                                unless (member role '(:assembler :veneer)) collect reg))))
      (sort (remove-duplicates (mapcar (lambda (r) (core::abi-reg-number a r)) names)) #'<)))

  (defun aot-lv-reading (insn)
    "INSN as the liveness reads it (the section's header): (FLOW TARGET READS NREADS WRITES NWRITES WHY EXIT),
     FLOW :next :jump :branch :end (it raises whatever it reads, and does nothing else: the program's end) or :exit
     (WHY then says why), TARGET the jump's next pc (an expression of the pc
     place and the fields), READS and WRITES register fields, NREADS and NWRITES fixed register numbers, EXIT
     :call (a jump that writes the convention's link), a register field (a jump to its value: a return where it
     names the link), :raise (nothing takes it out but a raise under a condition: else it goes on), what
     +CBC-EXITS+ says of it (:tail), or nil"
    (let* ((isa (insn-isa insn)) (fields (aot-vn-fields insn))
           (ctrl (find-control isa nil)) (pc (getf ctrl :pc)) (npc-place (list :place (getf ctrl :npc)))
           (readers (isel::guest-readers isa))
           (w (let ((isel::*pure-fns* readers))
                (ignore-errors (isel::guest-writes insn (isel::guest-assumptions insn)))))
           (npc (find npc-place w :key #'car :test #'equal))
           (reads nil) (nreads nil) (writes nil) (nwrites nil) (why nil) (ends nil) (raises nil))
      (flet ((exit (text) (unless why (setq why text)))
             (reads-of (x) (multiple-value-bind (fs ns odd) (aot-lv-regs x fields)
                             (setq reads (union reads fs) nreads (union nreads ns))
                             odd)))
        (when (assoc :unsupported w) (exit "its body is not read"))
        ;; a raise under a condition: what it writes where none holds, and the conditions, which the word reads
        (when (and (cdr w) (find-if (lambda (p) (and (consp (car p)) (eq (caar p) :effect) (aot-vn-named-p (cadar p) "RAISE"))) w))
          (multiple-value-bind (kept conditions)
              (let ((isel::*pure-fns* readers))
                (ignore-errors (isel::guest-writes insn (isel::guest-assumptions insn) :traps t)))
            (when (and conditions (notany #'reads-of conditions)
                       (every (lambda (p)         ; and it does nothing else that takes it out
                                (or (and (consp (car p)) (eq (caar p) :reg))
                                    (and (consp (car p)) (eq (caar p) :effect)
                                         (or (aot-vn-mem-write-p (cadar p)) (member (cadar p) readers)))))
                              kept))
              (setq w kept raises t))))
        (dolist (p w)
          (let ((key (car p)) (v (cdr p)))
            (cond ((eq p npc) (reads-of v))
                  ((and (consp key) (eq (car key) :reg) (= (length key) 2))
                   (cond ((member (second key) fields) (pushnew (second key) writes))
                         ((aot-lv-number (second key)) (pushnew (aot-lv-number (second key)) nwrites))
                         (t (exit "it writes a register no field names")))
                   (when (reads-of v) (exit "it reads a value not known")))
                  ((and (consp key) (eq (car key) :effect) (aot-vn-mem-write-p (second key)))
                   (when (reads-of v) (exit "it reads a value not known")))
                  ((and (consp key) (eq (car key) :effect) (aot-vn-named-p (second key) "RAISE"))
                   (if (and (null (cdr w)) (consp v) (aot-vn-named-p (car v) "RAISE"))
                       (setq ends t)
                       (exit "it raises")))
                  ((and (consp key) (eq (car key) :effect) (member (second key) readers)) nil)
                  ((and (consp key) (eq (car key) :effect)) (exit (format nil "it calls ~(~A~)" (second key))))
                  (t (exit "it writes state other than registers and memory")))))
        (when raises (exit "it raises"))
        (let* ((v (cdr npc)) (declared (cdr (assoc (insn-name insn) isa.cbc::+cbc-exits+)))
               (flow (cond (why :exit)
                           (declared (exit "it leaves its function") :exit)
                           (ends :end)
                           ((null npc) :next)
                           ((or writes nwrites) (exit "it jumps and writes a register (a call)") :exit)
                           ((aot-lv-target-form v pc fields) :jump)
                           ((and (consp v) (eq (car v) 'if) (= (length v) 4) (equal (fourth v) (getf ctrl :npc))
                                 (aot-lv-target-form (third v) pc fields))
                            (if (reads-of (second v)) (progn (exit "it reads a value not known") :exit) :branch))
                           (t (exit "it jumps to a register's value or a place not known") :exit))))
          (list flow (case flow (:jump v) (:branch (third v)))
                (remove-if-not (lambda (f) (member f reads)) fields) (sort (copy-list nreads) #'<)
                (remove-if-not (lambda (f) (member f writes)) fields) (sort (copy-list nwrites) #'<) why
                ;; a call: a jump that writes the convention's link; a jump to a register field's value, a return
                ;; where the field names the link (the word decides)
                (cond (declared declared)
                      ((and raises (null npc) (equal why "it raises")) :raise)
                      ((and npc (member (aot-lv-link) nwrites)) :call)
                      ((and npc (null writes) (null nwrites)
                            (let ((x (if (and (consp v) (eq (car v) 'wrap) (eql (second v) 64)) (third v) v)))
                              (and (consp x) (eq (car x) :reg) (member (second x) fields) (second x)))))))))))

  (defvar *aot-lv-table* nil "AOT-LV-TABLE's answer, once made")

  (defun aot-lv-table ()
    "each instruction of *AOT-VN-ISA* with its liveness reading: ((insn . reading) ...), its number K its place + 1"
    (or *aot-lv-table*
        (setq *aot-lv-table*
              (mapcar (lambda (i)
                        (let ((r (aot-lv-reading i)))
                          (aot-vn-check-fields i (append (third r) (fifth r)))
                          (cons i r)))
                      (isa-insn-list *aot-vn-isa*)))))

  (defun aot-lv-describe ()
    "the liveness's view of each instruction (the section's header), a line each"
    (flet ((nm (x) (string-downcase (symbol-name x))))
      (dolist (e (aot-lv-table))
        (destructuring-bind (flow target reads nreads writes nwrites why exit) (cdr e)
          (declare (ignore target))
          (format t "~A: ~(~A~)~@[ (~A)~]; reads~:[ nothing~;~:*~{ ~A~}~]; writes~:[ nothing~;~:*~{ ~A~}~]~A~%"
                  (nm (insn-name (car e))) flow why
                  (append (mapcar #'nm reads) (mapcar (lambda (n) (format nil "r~D" n)) nreads))
                  (append (mapcar #'nm writes) (mapcar (lambda (n) (format nil "r~D" n)) nwrites))
                  (cond ((eq exit :call) "; a call")
                        ((eq exit :raise) "; the program's end or on to the next word")
                        ((eq exit :tail) "; a call that returns for its function")
                        (exit (format nil "; a return where ~A is r~D" (nm exit) (aot-lv-link)))
                        (t "")))))
      (format t "~(~A~): live at a call~{ r~D~}; after a return~{ r~D~}~%" *aot-vn-abi*
              (aot-lv-abi-numbers :call) (aot-lv-abi-numbers :return)))))

;; the liveness's view of a word (AOT-LV-TABLE), as functions of its number K (AOT-LV-INSN's: 0 a word of no
;; instruction, else its instruction's place + 1), PC its address, W the word
(defmacro define-aot-lv ()
  (let ((tab (aot-lv-table)) (pc-place (getf (find-control *aot-vn-isa* nil) :pc)))
    (labels ((field (i name) (find name (insn-fields i) :key #'first))
             (get (i name) (let ((f (field i name))) `(ldb (byte ,(third f) ,(second f)) w)))
             (by-k (fn)
               `(case k ,@(loop for e in tab for k from 1 for v = (funcall fn e) unless (eql v 0) collect `(,k ,v))
                  (t 0)))
             (bits (i fs ns)
               `(progn ,@(mapcar (lambda (f) `(aot-lv-bit ,(get i f))) fs)
                       ,@(mapcar (lambda (n) `(aot-lv-bit ,n)) ns))))
      `(progn
         (defun aot-lv-insn (insn)
           "the liveness's number of the instruction word INSN (the comment above): 0 a word of no instruction"
           (declare (type u64 insn))
           ,(core::decode-tree (isa-insn-list *aot-vn-isa*) 0
                               (lambda (i) (1+ (position i tab :key #'car)))
                               0))
         (defun aot-lv-flow (k) "0 on to the next word, 1 to its target, 2 to either, 3 out (every register live), 4 nowhere"
           (declare (type u32 k))
           ,(by-k (lambda (e) (ecase (second e) (:next 0) (:jump 1) (:branch 2) (:exit 3) (:end 4)))))
         (defun aot-lv-target (k pc w) "where a jump of word W at PC goes" (declare (type u32 k) (type u64 pc w))
           ,(by-k (lambda (e) (if (third e)
                                  `(wrap 64 ,(sublis (cons (cons pc-place 'pc)
                                                           (mapcar (lambda (f) (cons (first f) (get (car e) (first f))))
                                                                   (insn-fields (car e))))
                                                     (third e) :test #'equal))
                                  0))))
         (defun aot-lv-uses (k w) "the registers word W reads, into *aot-lv-bits* (cleared first)"
           (declare (type u32 k) (type u64 w))
           (dotimes (j 4) (setf (aref *aot-lv-bits* j) 0))
           (case k ,@(loop for e in tab for k from 1
                           when (or (fourth e) (fifth e)) collect `(,k ,(bits (car e) (fourth e) (fifth e)))))
           nil)
         (defun aot-lv-defs (k w) "the registers word W writes, into *aot-lv-bits* (cleared first)"
           (declare (type u32 k) (type u64 w))
           (dotimes (j 4) (setf (aref *aot-lv-bits* j) 0))
           (case k ,@(loop for e in tab for k from 1
                           when (or (sixth e) (seventh e)) collect `(,k ,(bits (car e) (sixth e) (seventh e)))))
           nil)
         (defun aot-lv-tied (k w) "the registers of word W's fields it both reads and writes, into *aot-lv-bits*"
           (declare (type u32 k) (type u64 w))
           (dotimes (j 4) (setf (aref *aot-lv-bits* j) 0))
           (case k ,@(loop for e in tab for k from 1 for both = (intersection (fourth e) (sixth e))
                           when both collect `(,k ,(bits (car e) both nil))))
           nil)
         (defun aot-lv-fixed (k) "1 when it reads or writes a register no field names" (declare (type u32 k))
           ,(by-k (lambda (e) (if (or (fifth e) (seventh e)) 1 0))))
         (defun aot-lv-rename (k w)
           "word W with each register field it reads set to that register's *aot-lv-from*, each it writes to its *aot-lv-to*"
           (declare (type u32 k) (type u64 w))
           (case k ,@(loop for e in tab for k from 1
                           when (or (fourth e) (sixth e))
                             collect `(,k (let ((v w))
                                            (declare (type u64 v))
                                            ,@(mapcar (lambda (f)
                                                        (let ((l (field (car e) f)))
                                                          `(setq v (dpb (aref ,(if (member f (sixth e)) '*aot-lv-to* '*aot-lv-from*)
                                                                              ,(get (car e) f))
                                                                        (byte ,(third l) ,(second l)) v))))
                                                      (union (fourth e) (sixth e)))
                                            v)))
             (t w)))
         (defun aot-lv-reserved ()
           ,(format nil "the lowest register ~(~A~) gives a fixed use: from it up none is another's" *aot-vn-abi*)
           ,(reduce #'min (mapcar (lambda (r) (core::abi-reg-number *aot-vn-abi* r))
                                  (append (mapcar #'second (core::abi *aot-vn-abi* :reserved))
                                          (list (core::abi *aot-vn-abi* :link) (core::abi *aot-vn-abi* :sp))))))
         (defun aot-lv-exit (k w)
           "1 a call of the convention (*aot-vn-abi*), 2 a return of it, 3 a raise or on to the next word, 4 a call that
            returns for the function, 0 another exit"
           (declare (type u32 k) (type u64 w))
           ,(by-k (lambda (e) (let ((x (ninth e)))
                                (cond ((eq x :call) 1)
                                      ((eq x :raise) 3)
                                      ((eq x :tail) 4)
                                      (x `(if (= ,(get (car e) x) ,(aot-lv-link)) 2 0))
                                      (t 0))))))
         (defun aot-lv-abi-bits (x)
           ,(format nil "the registers live past exit X (aot-lv-exit) by the convention, ~(~A~), into *aot-lv-bits*"
                    *aot-vn-abi*)
           (declare (type u32 x))
           ,@(loop for j below 4
                   collect `(setf (aref *aot-lv-bits* ,j)
                                  (if (or (= x 1) (= x 4)) ; what a callee keeps for its caller is live at a call too
                                      ,(reduce #'logior (mapcar (lambda (r) (if (= (ash r -6) j) (ash 1 (logand r 63)) 0))
                                                                (aot-lv-abi-numbers :call)))
                                      ,(reduce #'logior (mapcar (lambda (r) (if (= (ash r -6) j) (ash 1 (logand r 63)) 0))
                                                                (aot-lv-abi-numbers :return))))))
           nil)))))

(declaim (type (simple-array u64 (4)) *aot-lv-bits* *aot-lv-out*) (type (simple-array u8 (256)) *aot-lv-from* *aot-lv-to*))
(defparameter *aot-lv-from* (make-array 256 :element-type '(unsigned-byte 8) :initial-element 0)
  "the register a word is to read in each one's place (aot-lv-rename)")
(defparameter *aot-lv-to* (make-array 256 :element-type '(unsigned-byte 8) :initial-element 0)
  "the register it is to write")
(defparameter *aot-lv-bits* (make-array 4 :element-type '(unsigned-byte 64) :initial-element 0)
  "a set of registers, a bit each: a word's reads or writes (aot-lv-uses, aot-lv-defs)")
(defparameter *aot-lv-out* (make-array 4 :element-type '(unsigned-byte 64) :initial-element 0)
  "the live-out of the word being read")

(defun aot-lv-bit (r)
  "register R into *aot-lv-bits*"
  (declare (type u64 r))
  (let ((k (ash (logand r 255) -6)))
    (declare (type u32 k))
    (setf (aref *aot-lv-bits* k) (logior (aref *aot-lv-bits* k) (ash 1 (logand r 63)))))
  nil)

(define-aot-lv)

(defconstant +aot-live-max+ #x400000 "the most words of a function its liveness holds: (+aot-out+ - +aot-live+) / 32")
(declaim (type u64 *aot-live-lo* *aot-live-hi*))
(defparameter *aot-live-lo* 0 "the code words whose live-ins +aot-live+ holds: from this one")
(defparameter *aot-live-hi* 0 "to this one, past the last; 0 none")

(defun aot-live-in (i k)
  "the K-th 64 registers of code word I's live-in"
  (declare (type u64 i) (type u32 k))
  (aot-word (+ +aot-live+ (* 32 (- i *aot-live-lo*)) (* 8 k))))

(defun aot-live-at-p (pc r)
  "true when guest register R may be live-in at guest address PC (conservative true outside [*aot-live-lo*, *aot-live-hi*))"
  (declare (type u64 pc) (type u32 r))
  (if (not (aot-code-p pc))
      t
      (let ((idx (floor (- pc *aot-base*) 8)))
        (declare (type u64 idx))
        (if (and (>= idx *aot-live-lo*) (< idx *aot-live-hi*))
            (logbitp (logand r 63) (aot-live-in idx (ash (logand r 255) -6)))
            t))))

(defun aot-live-or (i)
  "code word I's live-in into *aot-lv-out*: every register where I is outside the function"
  (declare (type u64 i))
  (dotimes (k 4)
    (setf (aref *aot-lv-out* k)
          (if (and (>= i *aot-live-lo*) (< i *aot-live-hi*))
              (logior (aref *aot-lv-out* k) (aot-live-in i k))
              (ldb (byte 64 0) -1))))
  nil)

(defun aot-lv-no-return (i)
  "a call's live registers in *aot-lv-bits*, the call before code word I: where I is an end the call never returns
   (xcc writes it so), and what the callee keeps for its caller is nobody's"
  (declare (type u64 i))
  (when (and (< i *aot-ncode*) (= (aot-lv-flow (aot-lv-insn (aot-word (+ +aot-load+ (* 8 i))))) 4))
    (setf (aref *aot-lv-bits* 3) (logandc2 (aref *aot-lv-bits* 3) #x0FF0000000000000)))
  nil)

(defun aot-lv-args (pc w)
  "a call's live registers in *aot-lv-bits*, the call W at PC: of r0 to r2 those its callee reads, where that is known"
  (declare (type u64 pc w))
  (when (and (= *aot-args-on* 1) (or (= (ldb (byte 8 56) w) #x33) (= (ldb (byte 8 56) w) #x38)))
    (let ((args (aot-call-args (wrap 64 (+ pc (sext 32 (ldb (byte 32 0) w)))))))
      (declare (type u8 args))
      (when (< args 8)
        (setf (aref *aot-lv-bits* 0) (logior (logandc2 (aref *aot-lv-bits* 0) 7) args)))))
  nil)

(defun aot-live-fn (lo hi)
  "the live-in registers of each code word from LO to HI, a function's (the comment above), worked out backward
   until none changes"
  (declare (type u64 lo hi))
  (setq *aot-live-lo* lo *aot-live-hi* 0)
  (when (> (- hi lo) +aot-live-max+)
    (host-write-string "cbcaot: the function at ") (host-write-hex (+ *aot-base* (* 8 lo)) 8)
    (host-write-string " has ") (host-write-udec (- hi lo))
    (host-write-string " words, past the ") (host-write-udec +aot-live-max+)
    (host-write-string " its liveness holds: aotopt takes every register live at its segments' ends")
    (host-newline)
    (return-from aot-live-fn nil))
  (dotimes (q (* 4 (- hi lo))) (aot-put-word (+ +aot-live+ (* 8 q)) 0))
  ;; the words of the function are its own while it is worked out: a successor outside it is every register
  (setq *aot-live-hi* hi)
  (let ((changed 1) (void (if (aot-no-result-p (+ *aot-base* (* 8 lo))) 1 0)))
    (declare (type u8 changed void))
    (loop while (= changed 1)
          do (setq changed 0)
             (dotimes (q (- hi lo))
               (let* ((i (- hi 1 q)) (pc (+ *aot-base* (* 8 i)))
                      (emptied (/= (logand (mem-read 8 (+ +aot-mark+ i)) 8) 0))
                      (w (if emptied 0 (aot-word (+ +aot-load+ (* 8 i)))))
                      (k (if emptied 0 (aot-lv-insn w)))
                      (flow (if emptied 0 (if (= k 0) 3 (aot-lv-flow k))))
                      (x (if (or emptied (= k 0)) 0 (aot-lv-exit k w)))
                      (hcall (and (not emptied) (= (ldb (byte 8 56) w) #x37))))
                 (declare (type u64 i pc w) (type u32 k flow x))
                 (dotimes (j 4) (setf (aref *aot-lv-out* j) 0))
                 ;; a call or a return of the convention: what it leaves live past it
                 (when (= flow 4)               ; the program's end: the host reads its status, the convention's result
                   (setf (aref *aot-lv-out* 0) 1))
                 (when (and (= flow 3) (/= x 0) (/= x 3))
                   (aot-lv-abi-bits x)
                   (when (= x 1) (aot-lv-no-return (+ i 1)))
                   (when (or (= x 1) (= x 4)) (aot-lv-args pc w))
                   (when (and (= x 2) (= void 1))
                     (setf (aref *aot-lv-bits* 0) (logandc2 (aref *aot-lv-bits* 0) 1)))
                   (dotimes (j 4) (setf (aref *aot-lv-out* j) (aref *aot-lv-bits* j))))
                 ;; where a word raises, the interpreter runs it again from the state, for its exception, and the
                 ;; program ends: nothing reads a register but the word
                 (when (or (= flow 0) (= flow 2) hcall (= x 3))
                   (aot-live-or (+ i 1)))
                 (when (or (= flow 1) (= flow 2))
                   (let ((to (aot-lv-target k pc w)))
                     (declare (type u64 to))
                     (if (aot-code-p to)
                         (aot-live-or (floor (- to *aot-base*) 8))
                         (dotimes (j 4) (setf (aref *aot-lv-out* j) (ldb (byte 64 0) -1))))))
                 ;; live-in: the live-out but what it writes, and what it reads; out of the analysis, every register
                 ;; (hcall marshals up to 12 host args in r0..r11 and continues at i+1 with every register as it was;
                 ;;  a function of the image the host calls meanwhile reads r252..r255)
                 (if emptied
                     (dotimes (j 4) (setf (aref *aot-lv-bits* j) 0))
                     (if hcall
                         (setf (aref *aot-lv-bits* 0) #xFFF
                               (aref *aot-lv-bits* 1) 0
                               (aref *aot-lv-bits* 2) 0
                               (aref *aot-lv-bits* 3) #xF000000000000000)
                         (progn
                           (aot-lv-defs k w)
                           (dotimes (j 4) (setf (aref *aot-lv-out* j) (logandc2 (aref *aot-lv-out* j) (aref *aot-lv-bits* j))))
                           (aot-lv-uses k w)
                           (when (= x 3)          ; the runtime's call: the reserved registers, the link, the stack
                             (setf (aref *aot-lv-bits* 3) (logior (aref *aot-lv-bits* 3) #xF000000000000000)))
                           (when (and (= flow 3) (= x 0))
                             (dotimes (j 4) (setf (aref *aot-lv-bits* j) (ldb (byte 64 0) -1)))))))
                 (dotimes (j 4)
                   (let ((v (logior (aref *aot-lv-out* j) (aref *aot-lv-bits* j))) (at (+ +aot-live+ (* 32 (- i lo)) (* 8 j))))
                     (declare (type u64 v at))
                     (when (/= v (aot-word at))
                       (aot-put-word at v)
                       (setq changed 1))))))))
  nil)

(defun aot-fn-end (i)
  "past the last word of the function whose first word is code word I: the next function's first word"
  (declare (type u64 i))
  (let ((j (+ i 1)))
    (declare (type u64 j))
    (loop while (and (< j *aot-ncode*) (= (logand (mem-read 8 (+ +aot-mark+ j)) 4) 0)) do (setq j (+ j 1)))
    j))

(defconstant +aot-opt-max+ 64 "a segment's most words: a block's (block.lisp, +rec-max-insns+)")
(declaim (type (simple-array u32 (256)) *aot-opt-reg*)
         (type (simple-array u16 (16384)) *aot-opt-holder*)
         (type (simple-array u8 (64)) *aot-opt-kind* *aot-opt-dst*)
         (type (simple-array u32 (64)) *aot-opt-src* *aot-opt-ins*)
         (type (simple-array u32 (4)) *aot-opt-cls*)
         (type (simple-array u64 (64)) *aot-opt-imm*)
         (type u32 *aot-opt-mem* *aot-opt-nimm* *aot-opt-dropped* *aot-opt-copied*)
         (type u8 *aot-opt-failed*) (type (simple-array u64 (4)) *aot-opt-live*)
         (type u32 *aot-opt-fwd-k* *aot-opt-fwd-a* *aot-opt-fwd-v* *aot-opt-fwd-mem*) (type u64 *aot-opt-fwd-off*))
(defparameter *aot-opt-fwd-k* 0 "the last store's number (AOT-VN-INSN), 0 none: a load it names (AOT-VN-FWD) at
   the same address and the memory version it left reads its value")
(defparameter *aot-opt-fwd-a* 0 "its address register's class")
(defparameter *aot-opt-fwd-off* 0 "its immediate")
(defparameter *aot-opt-fwd-v* 0 "the class of the register it stored")
(defparameter *aot-opt-fwd-mem* 0 "the memory version it left")
(defparameter *aot-opt-failed* 0 "1: the store failed in this segment: its operands rewritten so far stand, nothing dropped")
(defparameter *aot-opt-live* (make-array 4 :element-type '(unsigned-byte 64) :initial-element 0)
  "a bit per register, read before its next write (the backward pass)")
(defparameter *aot-opt-reg* (make-array 256 :element-type '(unsigned-byte 32) :initial-element 0)
  "each register's class + 1 at the segment's word being read, 0 not read yet")
(defparameter *aot-opt-holder* (make-array 16384 :element-type '(unsigned-byte 16) :initial-element 256)
  "each class's first register that still holds it, 256 none")
(defparameter *aot-opt-kind* (make-array 64 :element-type '(unsigned-byte 8) :initial-element 0)
  "each word's: 0 kept as it is, 1 a copy of the source *aot-opt-src*, 2 a store, 3 its register holds its value")
(defparameter *aot-opt-dst* (make-array 64 :element-type '(unsigned-byte 8) :initial-element 0) "the register it writes")
(defparameter *aot-opt-src* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *aot-opt-ins* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0)
  "each word's number (AOT-VN-INSN)")
(defparameter *aot-opt-cls* (make-array 4 :element-type '(unsigned-byte 32) :initial-element 0)
  "the classes of the word's sources, in AOT-VN-SRC's order (*aot-vn-max-srcs*)")
(defparameter *aot-opt-imm* (make-array 64 :element-type '(unsigned-byte 64) :initial-element 0)
  "the segment's immediates, each a leaf once (+aot-opt-imm-leaf+ + its place)")
(defparameter *aot-opt-mem* 0 "the memory's version in the segment: a store moves it on")
(defparameter *aot-opt-nimm* 0)
(defparameter *aot-opt-dropped* 0 "words emptied, the whole image")
(defparameter *aot-opt-copied* 0 "words made a copy, the whole image")
(defconstant +aot-opt-mem-leaf+ 256 "the leaf of memory version v: 256 + v")
(defconstant +aot-opt-imm-leaf+ 65536 "the leaf of an immediate: 65536 + its place in *aot-opt-imm*")

(defun aot-opt-answer (status)
  "the store's question on a leaf answered until it is done -> the term's class, or 65535 when the store failed"
  (declare (type u32 status))
  (let ((st status))
    (declare (type u32 st))
    (loop
      (cond ((= st isel::+eg-done+) (return (isel::egc-result)))
            ((= st isel::+eg-ask-leaf+)
             (let ((x (isel::egc-ask-x)))
               (declare (type u32 x))
               ;; an immediate is static, a register or a memory version not; none folds
               (isel::egc-tell-leaf (if (>= x +aot-opt-imm-leaf+) 1 0) 0 0 0 0))
             (setq st (isel::egc-run)))
            (t (return 65535))))))

(defun aot-opt-reg-class (r)
  "the class of register R's value at the word being read: its leaf the first time"
  (declare (type u32 r))
  (when (= (aref *aot-opt-reg* r) 0)
    (let ((from (isel::egc-program)))
      (declare (type u32 from))
      (isel::egc-instruction isel::+ins-leaf+ r 0)
      (let ((c (aot-opt-answer (isel::egc-add from))))
        (declare (type u32 c))
        (setf (aref *aot-opt-reg* r) (+ c 1))
        (when (and (< c 16384) (= (aref *aot-opt-holder* c) 256)) (setf (aref *aot-opt-holder* c) r)))))
  (- (aref *aot-opt-reg* r) 1))

(defun aot-opt-imm-leaf (v)
  "the leaf of immediate V in the segment"
  (declare (type u64 v))
  (let ((k 0))
    (declare (type u32 k))
    (loop while (and (< k *aot-opt-nimm*) (/= (aref *aot-opt-imm* k) v)) do (setq k (+ k 1)))
    (when (= k *aot-opt-nimm*)
      (setf (aref *aot-opt-imm* k) v)
      (setq *aot-opt-nimm* (+ k 1)))
    (+ +aot-opt-imm-leaf+ k)))

(defun aot-opt-term (op n imm nimm mem)
  "the class of operation OP (AOT-VN-OP) on the classes *aot-opt-cls* 0 to N - 1, then the leaf of the immediate
   IMM when NIMM is 1 and the memory's version's when MEM is 1"
  (declare (type u32 op n mem) (type u64 imm) (type u8 nimm))
  (let ((from (isel::egc-program)) (m n))
    (declare (type u32 from m))
    (dotimes (j n) (isel::egc-instruction isel::+ins-class+ (aref *aot-opt-cls* j) 0))
    (when (= nimm 1) (isel::egc-instruction isel::+ins-leaf+ (aot-opt-imm-leaf imm) 0) (setq m (+ m 1)))
    (when (= mem 1) (isel::egc-instruction isel::+ins-leaf+ (+ +aot-opt-mem-leaf+ *aot-opt-mem*) 0) (setq m (+ m 1)))
    (isel::egc-op op 0 0)
    (isel::egc-instruction isel::+ins-node+ op m)
    (aot-opt-answer (isel::egc-add from))))

(defun aot-opt-live (r v)
  "register R read before its next write (V 1) or not (0)"
  (declare (type u64 r) (type u8 v))
  (let ((k (ash (logand r 255) -6)) (m (ash 1 (logand r 63))))
    (declare (type u32 k) (type u64 m))
    (setf (aref *aot-opt-live* k) (if (= v 1) (logior (aref *aot-opt-live* k) m) (logandc2 (aref *aot-opt-live* k) m))))
  nil)

(defun aot-opt-live-p (r)
  (declare (type u64 r))
  (logbitp (logand r 63) (aref *aot-opt-live* (ash (logand r 255) -6))))

(defun aot-opt-value (k w)
  "the class of the value word W (number K) computes, its sources' classes in *aot-opt-cls*: the last store's
   value where it reads it back (AOT-VN-FWD), its source's where it is a copy, else its term"
  (declare (type u32 k) (type u64 w))
  (let ((f (if (and (/= *aot-opt-fwd-k* 0) (= (aot-vn-load k) 1) (= *aot-opt-fwd-mem* *aot-opt-mem*)
                    (= (aref *aot-opt-cls* 0) *aot-opt-fwd-a*) (= (aot-vn-imm k w) *aot-opt-fwd-off*)
                    (< *aot-opt-fwd-v* 16384))
               (aot-vn-fwd k *aot-opt-fwd-k*)
               0))
        (copy (aot-vn-copy k)))
    (declare (type u32 f copy))
    (cond ((= f 1) *aot-opt-fwd-v*)
          ((> f 1) (setf (aref *aot-opt-cls* 0) *aot-opt-fwd-v*) (aot-opt-term (- f 1) 1 0 0 0))
          ((or (= copy 1) (and (= copy 2) (= (aot-vn-imm k w) 0))) (aref *aot-opt-cls* (aot-vn-copy-src k)))
          (t (aot-opt-term (aot-vn-op k) (aot-vn-nsrc k) (aot-vn-imm k w) (aot-vn-imm-p k) (aot-vn-load k))))))

(defun aot-opt-segment (lo n)
  "the N words from code word LO (the comment above)"
  (declare (type u32 lo n))
  ;; the last segment's classes, which this e-graph numbers again from 0, hold nothing here
  (dotimes (c (min (isel::egc-classes) 16384)) (setf (aref *aot-opt-holder* c) 256))
  (isel::egc-reset)
  (dotimes (r 256) (setf (aref *aot-opt-reg* r) 0))
  (setq *aot-opt-mem* 0 *aot-opt-nimm* 0 *aot-opt-failed* 0 *aot-opt-fwd-k* 0)
  ;; forward: classes, operands to their first holder, repeats made copies
  (dotimes (i n)
    (when (= *aot-opt-failed* 0)
    (let* ((at (+ +aot-load+ (* 8 (+ lo i)))) (w (aot-word at)) (k (aot-vn-insn w)) (kind (aot-vn-kind k))
           (ns (aot-vn-nsrc k)) (d (if (= kind 1) (aot-vn-dst k w) 0)) (nw w) (c 65535))
      (declare (type u64 at w d nw) (type u32 k ns c) (type u8 kind))
      (setf (aref *aot-opt-kind* i) 0 (aref *aot-opt-dst* i) d (aref *aot-opt-ins* i) k)
      (when (= k 0)
        (setq *aot-opt-failed* 1))
      ;; the sources: each its class, read as its class's first holder (a field that names the destination too stays)
      (dotimes (j ns)
        (let* ((r (aot-vn-src k j w)) (cl (aot-opt-reg-class r)))
          (declare (type u64 r) (type u32 cl))
          (setf (aref *aot-opt-cls* j) cl)
          (if (>= cl 16384)
              (setq *aot-opt-failed* 1)
              (let ((h (aref *aot-opt-holder* cl)))
                (declare (type u16 h))
                (when (and (< h 256) (/= h r) (= (aot-vn-src-is-dst k j) 0))
                  (setq nw (aot-vn-set-src k j nw h)))))))
      (when (/= nw w) (aot-put-word at nw))
      (when (= *aot-opt-failed* 0)
        (if (= kind 2)
            ;; a store: memory's next version; the address's class and immediate and the stored value's class kept
            (progn (setf (aref *aot-opt-kind* i) 2)
                   (setq *aot-opt-mem* (+ *aot-opt-mem* 1))
                   (setq *aot-opt-fwd-k* k *aot-opt-fwd-a* (aref *aot-opt-cls* 0) *aot-opt-fwd-off* (aot-vn-imm k w)
                         *aot-opt-fwd-v* (aref *aot-opt-cls* (- ns 1)) *aot-opt-fwd-mem* *aot-opt-mem*))
            (progn
              (setq c (aot-opt-value k w))
              (if (>= c 16384)
                  ;; the store failed (full): what was rewritten stands, each a register that held the value
                  (setq *aot-opt-failed* 1)
                  (let ((h (aref *aot-opt-holder* c)) (old (aref *aot-opt-reg* d)))
                    (declare (type u16 h) (type u32 old))
                    ;; a value a register already holds: a copy from it (or nothing to do, d holding it)
                    (when (and (< h 256) (/= h d))
                      (setf (aref *aot-opt-kind* i) 1 (aref *aot-opt-src* i) h))
                    (when (and (< h 256) (= h d))
                      (setf (aref *aot-opt-kind* i) 3))
                    ;; d's old value: d no longer holds it
                    (when (and (/= old 0) (< (- old 1) 16384) (= (aref *aot-opt-holder* (- old 1)) d))
                      (setf (aref *aot-opt-holder* (- old 1)) 256))
                    (setf (aref *aot-opt-reg* d) (+ c 1))
                    (when (= (aref *aot-opt-holder* c) 256) (setf (aref *aot-opt-holder* c) d))))))))))
  (when (= *aot-opt-failed* 1)
    (return-from aot-opt-segment nil))
  ;; backward: the registers live past the segment (its function's liveness; every one outside a function); a
  ;; write no kept word reads before the next one is dropped
  (let ((e (+ lo n)))
    (declare (type u64 e))
    (dotimes (k 4)
      (setf (aref *aot-opt-live* k)
            (if (and (>= e *aot-live-lo*) (< e *aot-live-hi*)) (aot-live-in e k) (ldb (byte 64 0) -1)))))
  (dotimes (q0 n)
    (let* ((q (- n 1 q0)) (at (+ +aot-load+ (* 8 (+ lo q)))) (w (aot-word at)) (k (aref *aot-opt-ins* q))
           (ns (aot-vn-nsrc k)) (kind (aref *aot-opt-kind* q)) (d (aref *aot-opt-dst* q)))
      (declare (type u32 q k ns) (type u64 at w d) (type u8 kind))
      (cond ((= kind 2)                                                ; a store: kept
             (dotimes (j ns) (aot-opt-live (aot-vn-src k j w) 1)))
            ((or (= kind 3) (not (aot-opt-live-p d)))                   ; d holds it already, or nobody reads it
             (mem-write 8 (+ +aot-mark+ (+ lo q)) (logior (mem-read 8 (+ +aot-mark+ (+ lo q))) 8))
             (setq *aot-opt-dropped* (+ *aot-opt-dropped* 1)))
            ((= kind 1)                                                ; a copy from its holder
             (let ((src (aref *aot-opt-src* q)))
               (declare (type u32 src))
               (aot-put-word at (aot-vn-copy-word d src))
               (setq *aot-opt-copied* (+ *aot-opt-copied* 1))
               (aot-opt-live d 0) (aot-opt-live src 1)))
            (t
             (aot-opt-live d 0)
             (dotimes (j ns) (aot-opt-live (aot-vn-src k j w) 1))))))
  nil)

(defun aot-opt-all ()
  "every segment of the code simplified (the comment above): a segment runs from a word to the next place a
   block may start (+aot-mark+ bit 0) or an instruction it does not model, which ends it; each function's
   liveness worked out at its first word (+aot-mark+ bit 2)"
  (setq *aot-live-lo* 0 *aot-live-hi* 0)
  (let ((lo 0) (n 0))
    (declare (type u32 lo n))
    (dotimes (i *aot-ncode*)
      (let* ((k (aot-vn-insn (aot-word (+ +aot-load+ (* 8 i))))) (m (mem-read 8 (+ +aot-mark+ i))))
        (declare (type u32 k) (type u8 m))
        (when (and (> n 0) (or (/= (logand m 1) 0) (= k 0) (>= n +aot-opt-max+)))
          (when (> n 1) (aot-opt-segment lo n))
          (setq n 0))
        (when (/= (logand m 4) 0)
          (aot-live-fn i (aot-fn-end i)))
        (if (/= k 0)
            (progn (when (= n 0) (setq lo i)) (setq n (+ n 1)))
            (setq n 0))))
    (when (> n 1) (aot-opt-segment lo n)))
  nil)

;;; ---- a function's frame ------------------------------------------------------------------------------
;;; The blocks of one function of the symbol table share a frame: the same callee-saved registers pushed and
;;; the same guest registers in the alias registers (the function's most used, *rec-aot-plan*), so that a jump
;;; between them goes past the target's prologue with the aliases as they are; an exit from the frame (a call,
;;; a return, the runtime, another function) stores every alias first. A block is still entered from outside
;;; (the runtime, a thunk, the table of jr and callr) at its entry, whose prologue loads them.

(declaim (type u64 *aot-fn-lo* *aot-fn-hi*) (type u32 *aot-fn-k*))
(defparameter *aot-fn-lo* 0 "the frame's function: its first word's address")
(defparameter *aot-fn-hi* 0 "past its last word")
(defparameter *aot-fn-k* 0 "its blocks' prologue length, 0 before its first block")

(defun aot-reg-use (r w)
  "add weight W to guest register R's use count in the frame (at +aot-uses+, saturating below 2^31)"
  (declare (type u64 r) (type u32 w))
  (let* ((p (+ +aot-uses+ (* 4 (logand r 255))))
         (cur (mem-read 32 p))
         (nxt (if (< cur #x70000000) (+ cur w) cur)))
    (declare (type u64 p) (type u32 cur nxt))
    (mem-write 32 p nxt))
  nil)

(declaim (type (simple-array u32 (256)) *aot-fp-wts* *aot-int-wts* *aot-mem-wts* *aot-hdr-wts*)
         (type (simple-array u8 (256)) *aot-fp-loop-wr*)
         (type (simple-array u16 (16)) *aot-fp-plan* *aot-gpr-plan*))
(defparameter *aot-fp-wts* (make-array 256 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *aot-int-wts* (make-array 256 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *aot-mem-wts* (make-array 256 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *aot-hdr-wts* (make-array 256 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *aot-fp-loop-wr* (make-array 256 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *aot-fp-plan* (make-array 16 :element-type '(unsigned-byte 16) :initial-element 65535))
(defparameter *aot-gpr-plan* (make-array 16 :element-type '(unsigned-byte 16) :initial-element 65535))

(defun aot-wt-add (arr r w)
  (declare (type (simple-array u32 (256)) arr) (type u64 r) (type u32 w))
  (let ((idx (logand r 255)))
    (declare (type u32 idx))
    (setf (aref arr idx) (core:loopres-add-sat (aref arr idx) w)))
  nil)

(declaim (type u64 *aot-blk-pc*))
(defparameter *aot-blk-pc* 0 "guest PC of the AOT block currently being translated")

(defun aot-frame-load (pc)
  "after a call into C: the aliases live at PC from the state, and r255's register, which the stubs read"
  (declare (type u64 pc))
  (dotimes (g *rec-gprs-held*)
    (when (and (/= (aref *rec-alias* g) +no-reg+) (not (aot-kept-p g))
               (or (aot-sp-kept-p g) (aot-live-at-p pc g)))
      (rec-load-gpr (aref *rec-alias* g) g)))
  (rec-aot-fp-load-frame-live pc)
  (rec-vload-hot)
  nil)

(defun rec-aot-load-hot-entry ()
  "at an AOT external block entry (*aot-blk-pc*), emit a function's way in (aot-calls-plan) if fn entry, then load
   live-in aliases"
  (let ((args 0) (back 0))              ; those of r0 to r2 that come in host registers (aot-call-args); 1: r0 is taken
    (declare (type u8 args back))
    ;; a function's entry: what comes before its entry for direct calls, then that one
    (when (and (rec-aot-native-call-p) (= *aot-blk-pc* *aot-fn-lo*))
      (cond ((= *aot-fn-pure-leaf* 1) (rec-aot-emit-leaf-marker))
            ((/= *aot-fn-slot* 0) (rec-aot-emit-slot-in *aot-fn-slot*)))
      (when (aot-args-p)
        (setq args (logand (aot-call-args *aot-fn-lo*) 7))
        (dotimes (g +aot-nargs+)
          (when (logbitp g args) (rec-load-gpr (aot-arg-reg g) g))))
      (setq *rec-aot-save-k* *rec-pos*)
      (when (= *aot-fn-kept* 0)
        (rec-aot-emit-link-push))
      ;; one the frame has no register for is read from the state
      (when (aot-args-p)
        (dotimes (g +aot-nargs+)
          (when (and (logbitp g args) (/= (aref *rec-alias* g) (aot-arg-reg g)) (aot-live-at-p *aot-blk-pc* g))
            (rec-store-gpr g (aot-arg-reg g))))))
    (when (aot-returned-p *aot-blk-pc*)
      (aot-take-result *aot-blk-pc*)
      (setq back 1))
    (dotimes (g *rec-gprs-held*)
      (when (and (/= (aref *rec-alias* g) +no-reg+)
                 (not (aot-sp-kept-p g)) (not (aot-kept-p g))
                 (not (and (= g 0) (= back 1)))
                 (not (and (< g +aot-nargs+) (logbitp g args) (= (aref *rec-alias* g) (aot-arg-reg g))))
                 (aot-live-at-p *aot-blk-pc* g))
        (rec-load-gpr (aref *rec-alias* g) g))))
  (when (= *rec-aot-frame* 1)
    (rec-aot-fp-load-frame-live *aot-blk-pc*))
  (rec-vload-hot)
  nil)

(defun aot-weigh-args (i wt)
  "code word I's part in the hand-over of r0 to r2 in host registers, onto *aot-int-wts*: a call by name reads those it
   hands over, WT each, and at a function's first word a caller has written the function's own"
  (declare (type u64 i) (type u32 wt))
  (when (aot-args-p)
    (let* ((pc (+ *aot-base* (* 8 i))) (w (aot-raw-word i))
           (out (if (or (= (ldb (byte 8 56) w) #x33) (= (ldb (byte 8 56) w) #x38))
                    (logand (aot-call-args (wrap 64 (+ pc (sext 32 (ldb (byte 32 0) w))))) 7)
                    0))
           (in (if (= pc *aot-fn-lo*) (logand (aot-call-args pc) 7) 0))
           ;; r0 at a return, and where a call's result is read
           (result (if (/= *rec-aot-result-reg* 255)
                       (if (or (and (= w +aot-w-ret+) (not (aot-no-result-p *aot-fn-lo*)))
                               (and (or (= (ldb (byte 8 56) w) #x33) (= (ldb (byte 8 56) w) #x34)) (aot-live-at-p (+ pc 8) 0)))
                           1 0)
                       0)))
      (declare (type u64 pc w) (type u8 out in result))
      (when (= result 1) (aot-wt-add *aot-int-wts* 0 wt))
      (dotimes (g +aot-nargs+)
        (when (logbitp g out) (aot-wt-add *aot-int-wts* g wt))
        (when (logbitp g in) (aot-wt-add *aot-int-wts* g wt)))))
  nil)

(defun aot-weigh-word (w idx wt end skip-b)
  "the weight WT of each use of a register in W, code word IDX of a function that ends at code word END, onto the
   tables *aot-fp-wts*, *aot-int-wts* and *aot-mem-wts*; SKIP-B the register of a constant the word before folds into
   this one, 256 none -> the same for the next word"
  (declare (type u64 w idx end) (type u32 wt skip-b))
  (let* ((next 256)
         (op (ldb (byte 8 56) w)) (wc (ldb (byte 4 52) w))
         (d (ldb (byte 8 32) w)) (a (ldb (byte 8 16) w)) (b (ldb (byte 8 0) w)))
    (declare (type u64 d a b) (type u32 next) (type u8 op wc))
    (cond
      ;; Scalar FP arithmetic: all operands FP
      ((and (>= op #x40) (<= op #x43))
       (when (> wt 1) (setf (aref *aot-fp-loop-wr* (logand d 255)) 1))
       (aot-wt-add *aot-fp-wts* d wt) (aot-wt-add *aot-fp-wts* a wt) (aot-wt-add *aot-fp-wts* b wt))
      ((or (= op #x44) (= op #x4C))
       (when (> wt 1) (setf (aref *aot-fp-loop-wr* (logand d 255)) 1))
       (aot-wt-add *aot-fp-wts* d wt) (aot-wt-add *aot-fp-wts* a wt))
      ;; Scalar FP compare: a, b FP; d integer result
      ((and (>= op #x48) (<= op #x4B))
       (aot-wt-add *aot-int-wts* d wt) (aot-wt-add *aot-fp-wts* a wt) (aot-wt-add *aot-fp-wts* b wt))
      ;; itof/utof: d FP; a integer
      ((or (= op #x4D) (= op #x4E))
       (aot-wt-add *aot-fp-wts* d wt) (aot-wt-add *aot-int-wts* a wt))
      ;; ftoi/ftou: d integer; a FP
      ((or (= op #x4F) (= op #x50))
       (aot-wt-add *aot-int-wts* d wt) (aot-wt-add *aot-fp-wts* a wt))
      ;; Type-polymorphic 32/64-bit loads, stores, and zext64 copies
      ((and (= op #x20) (>= wc 2))
       (aot-wt-add *aot-mem-wts* d wt) (aot-wt-add *aot-int-wts* a wt))
      ((and (= op #x21) (>= wc 2))
       (aot-wt-add *aot-int-wts* a wt)
       (when (/= b skip-b) (aot-wt-add *aot-mem-wts* b wt)))
      ((and (= op #x18) (= wc 3))
       (aot-wt-add *aot-mem-wts* d wt) (aot-wt-add *aot-mem-wts* a wt))
      ;; Integer / memory / control-flow ops
      ((or (and (>= op #x01) (<= op #x0D)) (and (>= op #x10) (<= op #x15)) (and (>= op #x24) (<= op #x29)))
       (aot-wt-add *aot-int-wts* d wt) (aot-wt-add *aot-int-wts* a wt)
       (when (/= b skip-b) (aot-wt-add *aot-int-wts* b wt)))
      ((or (= op #x18) (= op #x19) (= op #x22) (= op #x1C) (= op #x20))
       (aot-wt-add *aot-int-wts* d wt) (aot-wt-add *aot-int-wts* a wt))
      ((or (= op #x21) (= op #x23))
       (aot-wt-add *aot-int-wts* a wt)
       (when (/= b skip-b) (aot-wt-add *aot-int-wts* b wt)))
      ((or (= op #x1A) (= op #x1B))
       ;; li/lih are type-polymorphic (also materialize 64-bit FP constants like 0.01);
       ;; skip adding weight when li is immediately fused into an imm ALU/shift/cmp/st by fpreg.lisp!
       (let ((fused 0))
         (declare (type u8 fused))
         (when (and (= op #x1A) (< (+ idx 1) end)
                    (= (logand (mem-read 8 (+ +aot-mark+ (+ idx 1))) 9) 0)
                    ;; the next word is the only one that reads it
                    (not (aot-live-at-p (+ *aot-base* (* 8 (+ idx 2))) d)))
           (let* ((w1 (aot-word (+ +aot-load+ (* 8 (+ idx 1)))))
                  (op1 (ldb (byte 8 56) w1)) (wc1 (ldb (byte 4 52) w1))
                  (rb1 (ldb (byte 8 0) w1)))
             (declare (type u64 w1) (type u8 op1 wc1 rb1))
             (when (and (= rb1 d)
                        (or (and (>= wc1 2) (or (= op1 #x01) (= op1 #x02) (= op1 #x03) (and (>= op1 #x08) (<= op1 #x0D))
                                                (and (>= op1 #x10) (<= op1 #x15))))
                            (and (= op1 #x21) (or (= wc1 0) (= wc1 2)))))
               (setq fused 1 next d))))
         (when (= fused 0)
           (aot-wt-add *aot-mem-wts* d wt))))
      ((or (= op #x31) (= op #x32))
       (aot-wt-add *aot-int-wts* d wt))
      ((or (= op #x34) (= op #x35))
       (aot-wt-add *aot-int-wts* a wt))
      ((>= op #x60) (rec-aot-window-weight w wt)))
    next))

(defun aot-plan-args (n ecap)
  "those of r0 to r2 among the first N of *aot-gpr-plan* into the registers calls hand them over in, taken from there"
  (declare (type u32 n ecap))
  (when (aot-args-p)
    (dotimes (k n)
      (let ((g (aref *aot-gpr-plan* k)))
        (declare (type u32 g))
        (when (< g +aot-nargs+)
          (aot-extra-take g g ecap)
          (setf (aref *aot-gpr-plan* k) 65535)))))
  nil)

(defun aot-extra-take (g e ecap)
  "guest register G in the first host register a frame borrows from the temporaries that is free, from the Eth on -> 1;
   0 when none of the ECAP is"
  (declare (type u32 g e ecap))
  (loop while (and (< e ecap) (/= (aref *rec-aot-extra-gpr* e) 65535)) do (setq e (+ e 1)))
  (when (>= e ecap) (return-from aot-extra-take 0))
  (let ((sidx (- (- +rec-nscratch+ 1) e)))
    (declare (type u32 sidx))
    (setf (aref *rec-aot-extra-gpr* e) (wrap 16 g)
          (aref *rec-aot-extra-idx* e) (wrap 8 sidx)
          (aref *rec-aot-extra-reg* e) (aref *rec-scratch* sidx))
    (when (>= e *rec-aot-extra-n*) (setq *rec-aot-extra-n* (wrap 8 (+ e 1)))))
  1)

(defun aot-frame-begin (i)
  "the frame of the function whose first word is code word I: its extent, exact per-word liveness
   in +aot-live+, exponential 8^depth loop-weighted scalar-FP and integer residency plans (core:loopres)"
  (declare (type u32 i))
  (let* ((j (aot-fn-end i))
         (len (- j i))
         (use-diff (if (<= len #x100000) 1 0)))
    (declare (type u64 j len) (type u8 use-diff))
    (setq *aot-fn-lo* (+ *aot-base* (* 8 i)) *aot-fn-hi* (+ *aot-base* (* 8 j))
          *aot-fn-k* 0 *rec-aot-frame* 1 *aot-last-fall-ok* 0 *rec-aot-extra-n* 0
          *aot-fn-kept* 0 *aot-fn-slot* 0 *aot-fn-inside* 0 *aot-fn-bare* 0 *aot-fn-pure-leaf* 1)
    (when (rec-aot-native-call-p)
      (let ((word (aot-fn-word *aot-fn-lo*)))
        (declare (type u64 word))
        (setq *aot-fn-kept* (wrap 8 (logand word 1)) *aot-fn-slot* (aot-fn-slot word)
              *aot-fn-inside* (wrap 8 (ldb (byte 1 3) word))
              *aot-fn-bare* (if (/= (logand word +aot-bare-tail+) 0) 1 0))))
    ;; A pure leaf: KEPT, no call/callr/sys/hcall, no write to r254, no FP ops, no non-r254 jr, no writes to
    ;; r244..r251, len <= 24
    (when (or (not (rec-aot-native-call-p)) (= *aot-fn-kept* 0) (> len 24))
      (setq *aot-fn-pure-leaf* 0))
    (dotimes (q len)
      (let* ((w (aot-word (+ +aot-load+ (* 8 (+ i q)))))
             (op (ldb (byte 8 56) w)) (d (ldb (byte 8 32) w)) (a (ldb (byte 8 16) w)))
        (declare (type u64 w) (type u8 op d a))
        (when (or (= op #x33) (= op #x34) (= op #x36) (= op #x38)
                  (and (= d 254)
                       (or (and (>= op #x01) (<= op #x20)) (= op #x22)
                           (and (>= op #x24) (<= op #x29))
                           (and (>= op #x40) (<= op #x50)))))
          (setq *aot-fn-pure-leaf* 0))
        (when (and (>= op #x30) (<= op #x32))
          (let* ((pc (+ *aot-fn-lo* (* 8 q)))
                 (tgt (wrap 64 (+ pc (sext 32 (ldb (byte 32 0) w))))))
            (declare (type u64 pc tgt))
            (when (or (< tgt *aot-fn-lo*) (>= tgt *aot-fn-hi*) (<= tgt pc))
              (setq *aot-fn-pure-leaf* 0))))
        (when (and (= *aot-fn-pure-leaf* 1)
                   (or (and (>= op #x40) (<= op #x50))
                       (= op #x23) (= op #x24) (and (>= op #x25) (<= op #x2A))
                       (= op #x37)
                       (and (= op #x35) (/= a 254))
                       (and (>= d 244) (< d 252)
                            (or (and (>= op #x01) (<= op #x20)) (= op #x22)))))
          (setq *aot-fn-pure-leaf* 0))))
    (aot-live-fn i j)
    (rec-aot-windows i j)
    ;; Cleanly split any straight-line >64-word basic block at a zero-live-temp boundary in [40..60]
    ;; so guest.lisp's 64-word block cap never chops mid-expression and forces temp spills!
    (let ((run 0) (blk-lo i))
      (declare (type u64 run blk-lo))
      (dotimes (q len)
        (let* ((idx (+ i q))
               (m (mem-read 8 (+ +aot-mark+ idx))))
          (declare (type u64 idx) (type u8 m))
          (if (and (> q 0) (/= (logand m 1) 0))
              (setq run 1 blk-lo idx)
              (progn
                (setq run (+ run 1))
                (when (> run 64)
                  (let ((cut 0))
                    (declare (type u64 cut))
                    (loop for s from (+ blk-lo 60) downto (+ blk-lo 40)
                          do (when (and (>= s *aot-live-lo*) (< s *aot-live-hi*)
                                        (= (logand (aot-live-in s 0) #xFFFFFFFFFFFF0000) 0)
                                        (= (logand (aot-live-in s 1) #xFFFF) 0))
                               (setq cut s) (return)))
                    (when (/= cut 0)
                      (mem-write 8 (+ +aot-mark+ cut) (logior (mem-read 8 (+ +aot-mark+ cut)) 65))
                      (setq blk-lo cut run (+ (- idx cut) 1))))))))))
    ;; its registers numbered again by live range (tools/cbcaot/recolour.lisp): the words and their liveness are new
    (when (= (rec-aot-recolour i j) 1)
      (aot-live-fn i j))
    (rec-aot-switches i j)
    (dotimes (r 256)
      (setf (aref *aot-fp-wts* r) 0 (aref *aot-int-wts* r) 0
            (aref *aot-mem-wts* r) 0 (aref *aot-hdr-wts* r) 0
            (aref *aot-fp-loop-wr* r) 0))
    ;; Compute O(len) loop nesting depth via difference array in +aot-out+ (free during codegen)
    (when (= use-diff 1)
      (dotimes (q (+ len 1)) (mem-write 32 (+ +aot-out+ (* 4 q)) 0))
      (dotimes (q len)
        (let* ((w (aot-word (+ +aot-load+ (* 8 (+ i q)))))
               (op (ldb (byte 8 56) w)))
          (declare (type u64 w) (type u8 op))
          (when (and (>= op #x30) (<= op #x32))
            (let* ((pc (+ *aot-base* (* 8 (+ i q))))
                   (tgt (wrap 64 (+ pc (sext 32 (ldb (byte 32 0) w))))))
              (declare (type u64 pc tgt))
              (when (and (>= tgt *aot-fn-lo*) (<= tgt pc))
                (let ((tq (floor (- tgt *aot-fn-lo*) 8)))
                  (declare (type u64 tq))
                  (mem-write 32 (+ +aot-out+ (* 4 tq))
                             (wrap 32 (+ (mem-read 32 (+ +aot-out+ (* 4 tq))) 1)))
                  (mem-write 32 (+ +aot-out+ (* 4 (+ q 1)))
                             (wrap 32 (- (mem-read 32 (+ +aot-out+ (* 4 (+ q 1)))) 1))))))))))
    (let ((depth 0) (skip-b 256))
      (declare (type s32 depth) (type u32 skip-b))
      (dotimes (q len)
        (when (= use-diff 1)
          (setq depth (+ depth (sext 32 (mem-read 32 (+ +aot-out+ (* 4 q)))))))
        ;; Loop-carried priority: record live-in registers at loop headers (bit 5 of +aot-mark+)
        ;; weighted by nesting depth so inner-loop live-in values beat outer-loop / non-header temps.
        (when (and (> depth 0) (/= (logand (mem-read 8 (+ +aot-mark+ (+ i q))) 32) 0)
                   (>= (+ i q) *aot-live-lo*) (< (+ i q) *aot-live-hi*))
          (let ((hwt (core:loopres-depth-weight depth)))
            (declare (type u32 hwt))
            (dotimes (k 4)
              (let ((bits (aot-live-in (+ i q) k)))
                (declare (type u64 bits))
                (when (/= bits 0)
                  (dotimes (b 64)
                    (when (logbitp b bits)
                      (aot-wt-add *aot-hdr-wts* (+ (* 64 k) b) hwt))))))))
        (aot-weigh-args (+ i q) (core:loopres-depth-weight depth))
        (setq skip-b (if (= (logand (mem-read 8 (+ +aot-mark+ (+ i q))) 8) 0)
                         (aot-weigh-word (aot-word (+ +aot-load+ (* 8 (+ i q)))) (+ i q)
                                         (core:loopres-depth-weight depth) j skip-b)
                         256))))
    (rec-aot-fp-widths i len)
    ;; Fold polymorphic load/store/copy/li weights (and loop-header live-in bonus for used non-ABI regs + sp)
    ;; into FP for pure-FP locals (r16..r253), else into INT; keep ABI regs (r0..r15, r254..r255) in INT.
    ;; Prioritize loop-carried object regs (r80..r251) over ephemeral block-local temps (r16..r79),
    ;; which are often fused away by fpreg.lisp (cmp+br, SIB, li+alu) or cached in block-local FP slots.
    (dotimes (r 256)
      (let* ((fw (aref *aot-fp-wts* r)) (iw (aref *aot-int-wts* r)) (mw (aref *aot-mem-wts* r))
             (used (or (> fw 0) (> iw 0) (> mw 0)))
             (hb (if (and used (or (and (>= r 16) (< r 254)) (= r 255))) (aref *aot-hdr-wts* r) 0))
             (extra (core:loopres-add-sat mw (if (> hb 0) 1 0))))
        (declare (type u32 fw iw mw hb extra))
        (if (and (>= r 16) (< r 254) (> fw 0) (or (= iw 0) (>= fw (* 4 iw))))
            (let ((tot (core:loopres-add-sat fw mw)))
              (declare (type u32 tot))
              ;; Strongly prioritize loop-header live-in FP locals by nesting depth (hb > 0,
              ;; e.g. depth-2 b[i].x/y/z/vx/vy/vz/m, dt), then intra-block FP object locals (r80..r253,
              ;; e.g. dx/dy/dz/mag), over ephemeral intra-block FP temps (r16..r79, which fit in xmm2..xmm4)!
              (if (> hb 0)
                  (let ((hboost (if (> hb #xFFFF) #x40000000 (* hb #x1000))))
                    (declare (type u32 hboost))
                    (setq tot (core:loopres-add-sat tot (core:loopres-add-sat hboost #x10000))))
                  (setq tot (max 1 (ash tot (if (< r 80) -6 -3)))))
              (setf (aref *aot-fp-wts* r) tot
                    (aref *aot-int-wts* r) 0))
            (progn
              (when (or (< r 16) (>= r 254))
                (setf (aref *aot-int-wts* r) (core:loopres-add-sat iw fw)
                      (aref *aot-fp-wts* r) 0))
              (let ((tot (core:loopres-add-sat (aref *aot-int-wts* r) extra)))
                (declare (type u32 tot))
                ;; Gentle 1.5x boost for loop-carried object regs (never overpowering deeper inner loops!)
                (when (and (>= r 80) (< r 252) (> hb 0))
                  (setq tot (core:loopres-add-sat tot (ash tot -1))))
                ;; Slightly demote non-header ephemeral temps (r16..r79) that often fuse away in fpreg.lisp
                (when (and (>= r 16) (< r 80) (= hb 0))
                  (setq tot (max 1 (- tot (ash tot -2)))))
                (setf (aref *aot-int-wts* r) tot))))))
    ;; no candidate: those that have a host register of their own (aot-kept-p), the alias registers after r255's
    (dotimes (k *rec-aot-nkept*) (setf (aref *aot-int-wts* (+ 244 k)) 0 (aref *aot-fp-wts* (+ 244 k)) 0))
    (let* ((max-fp (rec-aot-fp-max))
           (ecap (min (aot-extra-alias-cap) (if (> +rec-nscratch+ 4) (- +rec-nscratch+ 4) 0)))
           ;; r255 is no candidate with native calls: the first alias register is its own in every function
           (sp-slot (if (rec-aot-native-call-p) (progn (setf (aref *aot-int-wts* 255) 0) 1) 0))
           (max-gpr (min 16 (- (+ *rec-nalias* ecap) sp-slot *rec-aot-nkept*)))
           (packed-fp (core:loopres-select-regs 256 *aot-fp-wts* *aot-int-wts* max-fp 0 2
                                                *aot-fp-plan* *aot-gpr-plan*))
           (nfp (logand packed-fp #xFFFF))
           (ngpr 0))
      (declare (type u32 max-fp ecap sp-slot max-gpr packed-fp nfp ngpr))
      ;; Do not let overflowing intra-block pure-FP temps (hb == 0, handled by block-local FP cache)
      ;; steal host integer GPR aliases from real integer loop variables.
      (dotimes (r 256)
        (when (and (> (aref *aot-fp-wts* r) 0) (= (aref *aot-int-wts* r) 0)
                   (= (aref *aot-hdr-wts* r) 0))
          (setf (aref *aot-fp-wts* r) 0)))
      (setq ngpr (ash (core:loopres-select-regs 256 *aot-fp-wts* *aot-int-wts* 0 max-gpr 2
                                                *aot-fp-plan* *aot-gpr-plan*) -16))
      (dotimes (k 16) (setf (aref *rec-aot-plan* k) 65535))
      (dotimes (e 8) (setf (aref *rec-aot-extra-gpr* e) 65535
                           (aref *rec-aot-extra-reg* e) +no-reg+
                           (aref *rec-aot-extra-idx* e) 255))
      (when (= sp-slot 1) (setf (aref *rec-aot-plan* 0) 255))
      (when (/= nfp 0) (setq *aot-fn-pure-leaf* 0))
      (when (= *aot-fn-pure-leaf* 0)
        (dotimes (k *rec-aot-nkept*) (setf (aref *rec-aot-plan* (+ k 1)) (wrap 16 (+ 244 k)))))
      (if (and (= *aot-fn-pure-leaf* 1) (> ecap 0))
          ;; Tiny pure-leaf x86-64 function: assign ONLY host caller-saved extra aliases ({r11,r8,rdi,rsi})!
          ;; Guarantees ZERO writes to host callee-saved {rbx,rbp,r12..r15} and ZERO writes to XMM!
          (progn
            (aot-plan-args (min ngpr ecap) ecap)
            (dotimes (k (min ngpr ecap))
              (when (/= (aref *aot-gpr-plan* k) 65535)
                (aot-extra-take (aref *aot-gpr-plan* k) 0 ecap))))
          (if (rec-aot-native-call-p)
              ;; Host native-call partitioning: place callee-saved guest regs r244..r251 FIRST into host
              ;; callee-saved *rec-aot-plan* ({rbx,rbp,r12..r15}), and caller-saved guest regs into
              ;; host caller-saved *rec-aot-extra-gpr* ({r11,r8,rdi,rsi}) first (overflowing into plan)!
              (let ((np (+ sp-slot *rec-aot-nkept*)))
                (declare (type u32 np))
                (aot-plan-args ngpr ecap)
                (dotimes (k ngpr)
                  (let ((g (aref *aot-gpr-plan* k)))
                    (declare (type u32 g))
                    (when (and (>= g 244) (< g 252))
                      (if (< np *rec-nalias*)
                          (setf (aref *rec-aot-plan* np) (wrap 16 g) np (+ np 1))
                          (aot-extra-take g 0 ecap)))))
                (dotimes (k ngpr)
                  (let ((g (aref *aot-gpr-plan* k)))
                    (declare (type u32 g))
                    (unless (or (= g 65535) (and (>= g 244) (< g 252)))
                      (when (and (= (aot-extra-take g 0 ecap) 0) (< np *rec-nalias*))
                        (setf (aref *rec-aot-plan* np) (wrap 16 g) np (+ np 1)))))))
              (progn
                (dotimes (k (min ngpr *rec-nalias*))
                  (setf (aref *rec-aot-plan* k) (aref *aot-gpr-plan* k)))
                (when (> ngpr *rec-nalias*)
                  (let ((ne (min (- ngpr *rec-nalias*) ecap)))
                    (declare (type u32 ne))
                    (setq *rec-aot-extra-n* (wrap 8 ne))
                    (dotimes (e ne)
                      (let ((sidx (- (- +rec-nscratch+ 1) e)))
                        (declare (type u32 sidx))
                        (setf (aref *rec-aot-extra-gpr* e) (aref *aot-gpr-plan* (+ *rec-nalias* e))
                              (aref *rec-aot-extra-idx* e) (wrap 8 sidx)
                              (aref *rec-aot-extra-reg* e) (aref *rec-scratch* sidx)))))))))
      (rec-aot-fp-plan-set nfp *aot-fp-plan*)))
  nil)

(defun aot-run (arg exec)
  "the object of the image named by command-line argument ARG to stdout; with EXEC (an argument's index, not
   #xFFFFFFFF), the executable into the file it names (elfexe.lisp) -> the process's status"
  (declare (type u32 arg exec))
  (when (= (aot-load arg) 0)
    (return-from aot-run 2))
  (elfout:dwarf-reset)
  (when (/= (logand *aot-flags* 4) 0)
    (let ((at +aot-syms+) (end (+ +aot-syms+ *aot-rest-size*)))
      (declare (type u64 at end))
      (dotimes (k *aot-nsyms*) (setq at (aot-sym-next at)))
      (when (< at end)
        (elfout:dwarf-parse-trailer at end))))
  (elfout:elf-reset +aot-text+ +aot-data+ +aot-strtab+ (- +aot-data+ +aot-text+) (- +aot-strtab+ +aot-data+)
                    (- +aot-inner+ +aot-strtab+) (aot-elf-machine))
  (dotimes (i *aot-ncode*) (mem-write 32 (+ +aot-inner+ (* 4 i)) 0))
  (setq *aot-save-k* 0 *aot-last-fall-ok* 0 *aot-last-j5-pos* #xFFFFFFFF *rec-aot-extra-n* 0)
  (syslin-reset)
  (idiom-reset)
  (rec-aot-fp-reset-fn)
  (setq *aot-step-sym* (aot-step-symbol))
  ;; .data: the table, the image's words, the descriptor
  (setq *aot-table-off* 0)
  (dotimes (i (* 4 *aot-ncode*)) (elfout:elf-data-byte 0))
  (let ((image elfout:*elf-ndata*))
    (dotimes (i (* 8 *aot-words*)) (elfout:elf-data-byte (mem-read 8 (+ +aot-load+ i))))
    (loop while (/= (logand elfout:*elf-ndata* 7) 0) do (elfout:elf-data-byte 0))
    (let ((desc elfout:*elf-ndata*))
      (aot-data-word *aot-base*) (aot-data-word *aot-entry*) (aot-data-word *aot-words*)
      (aot-data-word *aot-ncode*) (aot-data-word *aot-bss*) (aot-data-word *aot-tls-size*)
      (aot-data-word *aot-tls-init*) (aot-data-word *aot-tls-init-size*)
      (setq *aot-table-sym* (aot-symbol "cbc_aot_table" elfout:+elf-data+ 0 (* 4 *aot-ncode*) elfout:+elf-object+ 1))
      (aot-symbol "cbc_aot_image" elfout:+elf-data+ image (* 8 *aot-words*) elfout:+elf-object+ 1)
      (aot-symbol "cbc_aot_desc" elfout:+elf-data+ desc 64 elfout:+elf-object+ 1)
      (setq *aot-text-sym* (aot-symbol "cbc_aot_text" elfout:+elf-text+ 0 0 elfout:+elf-func+ 1))
      (aot-host-objects image)))
  ;; the image's home: pages of .bss the runtime maps the image's own over (runtime.c), so that its objects
  ;; have names the host links to (an image without an entry: aot-data-symbols)
  (let ((home (elfout:elf-bss (aot-home-size) 4096)))
    (declare (type u32 home))
    (aot-symbol "cbc_aot_home" elfout:+elf-bss+ home (aot-home-size) elfout:+elf-object+ 1)
    (when (= *aot-entry* 0)
      (aot-data-symbols home)))
  (aot-mark-all)
  (aot-opt-all)
  (setq *rec-aot* 1 *rec-chain* 0 *rec-aot-frame* 0 *rec-aot-internal* 0
        *aot-ret-next* 0 *aot-ret-pc* 0 *aot-args-on* 0 *rec-aot-result-reg* 255 *rec-aot-nkept* 0)
  (when (rec-aot-native-call-p)
    (setq *rec-mem-flat* (wrap 8 (logand *aot-flags* 1)))
    (rec-begin)                         ; the state's places, which the stubs store to
    (aot-calls-plan)
    ;; as a function's frame: the stub saves every callee-saved register the blocks' aliases take
    (setq *rec-aot-frame* 1)
    (aot-emit-cold-stubs)
    (setq *rec-aot-frame* 0))
  (let ((past 0))                       ; the end of the last function written
    (declare (type u64 past))
    (dotimes (i *aot-ncode*)
      (let ((m (mem-read 8 (+ +aot-mark+ i))))
        (declare (type u8 m))
        (cond ((/= (logand m 4) 0)
               (aot-frame-begin i)
               (setq past (aot-fn-end i))
               (aot-cold-words i past)
               (setq *aot-cold-now* 0)
               (aot-write-blocks i past)
               (setq *aot-cold-now* 1)
               (aot-write-blocks i past))
              ((and (>= i past) (/= (logand m 1) 0))
               (aot-write-block i m))))))
  (unless (rec-aot-native-call-p)
    (aot-emit-cold-stubs))
  (setq *rec-mem-flat* 0 *rec-aot* 0 *rec-aot-frame* 0 *rec-aot-internal* 0 *rec-aot-extra-n* 0)
  (rec-aot-fp-reset-fn)
  (aot-link-all)
  (aot-names)
  (aot-fns)
  (if (= *aot-bad* 1)
      2
      (if (/= exec #xFFFFFFFF)
          (aot-exec exec)
          (let ((size (cond ((= *aot-format* 1) (elfout:coff-write +aot-out+ (- +aot-top+ +aot-out+)))
                            ((= *aot-format* 2) (elfout:macho-write +aot-out+ (- +aot-top+ +aot-out+)))
                            (t (elfout:elf-write +aot-out+ (- +aot-top+ +aot-out+))))))
            (if (= size 0)
                2
                (progn (run:host-console-error 0)
                       (lib::host-write-bytes +aot-out+ size)
                       (run:host-console-error 1)
                       0))))))
