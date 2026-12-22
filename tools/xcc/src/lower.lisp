;;;; lower.lisp - xcc's lowering: its state, the words, the types and the refusals (lower.c)
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; lower.c, the typed tree to the C bitcode of src/isa/cbc (its README.md is the specification of the
;;;; instructions), in parts: this file holds the state, the words, the types and the refusals; lobj.lisp the
;;;; objects and the data; lreg.lisp the objects in registers; lexpr.lisp the expressions and the calls;
;;;; linl.lisp the inlining; lstmt.lisp the statements, the program's names and cc-lower; lout.lisp what
;;;; main.c's code() writes. The convention, the two passes and the inlining are lower.c's (its head).
;;;;
;;;; The units' nodes and symbols are one pool each (ast.lisp), so lower.c's tables of a unit (struct lunit)
;;;; are one table each here, by node or symbol; (LW CUR) is the unit whose path a refusal names.
;;;;
;;;; lower.c's refuse longjmps. Here a refusal keeps its message (the first, as C has no second) and sets
;;;; (LW BAD); each function returns at once after a call that can refuse, as C's never comes back, and while
;;;; BAD is set nothing is written, placed, listed or counted. -k's guarded clears it after the item.

(in-package :xcc)

;;; ---- the instructions -----------------------------------------------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *cbc-insns*
    ;; lower.c's insn[]: the opcode, its name, its shape, 1 when its width is written after the name
    '((#x01 "add" :dab 1) (#x02 "sub" :dab 1) (#x03 "mul" :dab 1) (#x04 "divu" :dab 1) (#x05 "divs" :dab 1)
      (#x06 "remu" :dab 1) (#x07 "rems" :dab 1) (#x08 "and" :dab 1) (#x09 "or" :dab 1) (#x0A "xor" :dab 1)
      (#x0B "shl" :dab 1) (#x0C "shru" :dab 1) (#x0D "shrs" :dab 1)
      (#x10 "eq" :dab 1) (#x11 "ne" :dab 1) (#x12 "ltu" :dab 1) (#x13 "lts" :dab 1) (#x14 "leu" :dab 1)
      (#x15 "les" :dab 1)
      (#x18 "zext" :da 1) (#x19 "sext" :da 1) (#x1A "li" :di 0) (#x1B "lih" :di 0) (#x1C "addi" :dai 0)
      (#x20 "ld" :dai 1) (#x21 "st" :iab 1) (#x22 "lda" :da 1) (#x23 "stl" :ab 1) (#x24 "cas" :dab 1)
      (#x25 "amoadd" :dab 1) (#x26 "amoand" :dab 1) (#x27 "amoor" :dab 1) (#x28 "amoxor" :dab 1)
      (#x29 "amoxchg" :dab 1) (#x2A "fence" :none 0)
      (#x30 "br" :i 0) (#x31 "bnz" :ai 0) (#x32 "bz" :ai 0) (#x33 "call" :i 0) (#x34 "callr" :a 0)
      (#x35 "jr" :a 0) (#x36 "sys" :k 0) (#x37 "hcall" :k 0) (#x38 "tail" :i 0)
      (#x40 "fadd" :dab 1) (#x41 "fsub" :dab 1) (#x42 "fmul" :dab 1) (#x43 "fdiv" :dab 1) (#x44 "fsqrt" :da 1)
      (#x48 "feq" :dab 1) (#x49 "fne" :dab 1) (#x4A "flt" :dab 1) (#x4B "fle" :dab 1) (#x4C "fcvt" :da 1)
      (#x4D "itof" :da 1) (#x4E "utof" :da 1) (#x4F "ftoi" :da 1) (#x50 "ftou" :da 1))))

(macrolet ((ops ()
             `(progn ,@(loop for (op name) in *cbc-insns*
                             collect `(defconstant ,(intern (format nil "+O-~A+" (string-upcase name))) ,op)))))
  (ops))
(defconstant +o-halt+ #x3F)

(defconstant +r-lr+ 254 "the return address")
(defconstant +r-sp+ 255 "the stack pointer")
(defconstant +r-res+ 8 "where a struct or union result goes")
(defconstant +r-va+ 9 "the area of the variable arguments")
(defconstant +r-t+ 16 "the first expression register")
(defconstant +maxd+ 60 "the deepest expression value")
(defconstant +r-obj+ 80 "the first register of an object")
(defconstant +r-obj-end+ 252 "one past the last")
(defconstant +nobj+ (- +r-obj-end+ +r-obj+))
(defconstant +r-tp+ 252 "the thread pointer: the host sets it per thread")
(defconstant +r-scr+ 253 "a big frame's offsets, past 16 bits")
(defconstant +maxarg+ 8)
(defconstant +host-maxarg+ 12 "hcall uses r0..r11 for scalars, with no aggregate result or va area")
(defun host-arg-limit ()
  (if (= (lw tg) +tg-x86-64+) +host-maxarg+ +maxarg+))
(defconstant +nooff+ #xFFFFFFFF)
(defconstant +bss-align+ 64 "the alignment of the zeroed data after the image, the largest an object there takes")
(defconstant +inl-small+ 80 "the nodes of a static inline body lowered in place")
(defconstant +inl-static+ 60 "of a static function's not declared inline")
(defconstant +inl-once+ 250 "of a single-caller static function")
(defconstant +inl-few+ 200 "of a static function without a loop that at most INL_PLACES calls name")
(defconstant +inl-places+ 2)
(defconstant +inl-grow+ 8000 "the nodes that such bodies may add to one function")
(defconstant +inl-nest+ 8 "bodies in place within one another")
(defconstant +inl-self+ 2 "of one function, its own recursion")

;; cc.h's flags of cc_lower
(defconstant +lower-regs+ 1)
(defconstant +lower-keep-going+ 2)
(defconstant +lower-host+ 4)
(defconstant +lower-code-page+ 8)
(defconstant +lower-debug+ 16)
(defconstant +lower-gc+ 32)
(defconstant +lower-no-opt+ 64)
(defconstant +of-addr+ 1 "li emitted by (address ...): value differs pass 1 vs pass 2, keep opaque")
(defconstant +of-save+ 2 "call-temp save/restore slot: never forward or alias local slots")
(defconstant +of-vol+  4 "volatile load/store: never forward, CSE, or eliminate")
(defconstant +of-dead+ 8 "instruction marked dead for compaction")
(defconstant +of-keep+ 16 "keep-one object-reg call-save/reload: distinct from temp +of-save+")
(defconstant +of-result+ 32 "a call's: times 1 + the width code (0 to 2) that its result is extended from; 0 not said")

(defconstant +full-lower+ 15 "the lowering's tables (lower.lisp)")

;;; ---- the state ------------------------------------------------------------------------------------------

(defconstant +words-cap+ (cap "words" 12582912) "the image's code words")
(defconstant +labels-cap+ (cap "labels" 4194304) "the code's labels")
(defconstant +data-cap+ (cap "data" 67108864) "bytes of the image's data")
(defconstant +tls-cap+ (cap "tls" 4194304) "bytes of the thread-local objects' initial values")
(defconstant +funcs-cap+ (cap "funcs" 65536) "the functions of a program")
(defconstant +hosts-cap+ (cap "hosts" 16384) "the host table's entries")
(defconstant +ctors-cap+ (cap "ctors" 16384) "the constructors")
(defconstant +undef-cap+ (cap "undef" 65536) "the names no unit defines (-k)")
(defconstant +gotos-cap+ (cap "gotos" 262144) "the labels of a function and its bodies in place")
(defconstant +calls-cap+ (cap "calls" 1048576) "the calls of a function")
(defconstant +lerr-cap+ (cap "lerr" 16777216) "bytes of the lowering's refusals and notes")
(defconstant +ri-cap+ (cap "ranges" 4194304) "the live ranges of a function's object registers, with room to grow")
(defconstant +defh-cap+ (pow2-above +syms-cap+) "the definitions' hash")
(defconstant +loops-cap+ 64 "loops and switches within one another")
(defconstant +fregs-cap+ (+ +funcs-cap+ 2))
(defconstant +kfirst-cap+ (* (+ +funcs-cap+ 1) (+ +nobj+ 1)))
(defconstant +ls-cap+ (cap "inits" 1048576) "init_list's frames: 3 * 64 entries for each list in a list")
(defconstant +sigs-cap+ (* 16 +hosts-cap+) "bytes of the host table's signatures")
(defconstant +dbg-cap+ (cap "dbg" 1048576) "source line entries for -g DWARF emission (C4)")
(defconstant +dbgf-ht-cap+ (pow2-above (* 2 +files-cap+)) "open-addressing hash table for -g DWARF file interning")
(defconstant +ctab-cap+ 64 "maximum elements of a static const array lowered to a bit-hack")

(defstore lw *lw*
  ;; lower.c's L
  (tg) (pass) (cur) (keep-going nil (unsigned-byte 8)) (host nil (unsigned-byte 8)) (code-page nil (unsigned-byte 8))
  (debug nil (unsigned-byte 8)) (gc-whole nil (unsigned-byte 8)) (no-opt nil (unsigned-byte 8))
  (bad nil (unsigned-byte 8)) (full-kind nil (unsigned-byte 8)) (nerr) (err +lerr-cap+ (unsigned-byte 8))
  (base nil (unsigned-byte 64))
  (nw) (codewords) (w +words-cap+ (unsigned-byte 64))
  (nlab) (lab +labels-cap+)
  ;; a symbol's place, its function's label, its register, whether a declaration initialises it, whether it
  ;; is in the zeroed data, whether the program reaches it; its live range and weight; its definition
  (symoff +syms-cap+) (fnlab +syms-cap+) (symreg +syms-cap+ (unsigned-byte 8))
  (hasinit +syms-cap+ (unsigned-byte 8)) (inbss +syms-cap+ (unsigned-byte 8)) (live +syms-cap+ (unsigned-byte 8))
  (callcnt +syms-cap+ (unsigned-byte 16))
  (sdecl +syms-cap+) (shi +syms-cap+) (sweight +syms-cap+ (unsigned-byte 64)) (def +syms-cap+) (cinit +syms-cap+)
  ;; a case/default node's label or a string node's place in the data (mutually exclusive by kind), and a node's position in its function
  (nodeaux +nodes-cap+) (npos +nodes-cap+)
  ;; scratch for constant-table-to-bit-hack lowering in lexpr.lisp (up to 64 integer entries)
  (ctab-v +ctab-cap+ (signed-byte 64))
  ;; the definitions with external linkage: entry 0 none
  (ndef) (def-name +syms-cap+) (def-unit +syms-cap+) (def-sym +syms-cap+) (defh +defh-cap+)
  ;; -k: the refusals, the names no unit defines
  (nrefused) (nrefused-fn) (nundef) (undef +undef-cap+)
  ;; the host table: each name, its signature's place in SIGS (a 0 after it); its place in the data
  (nhost) (hostoff) (hostname +hosts-cap+) (hostsig +hosts-cap+) (nsigs) (sigs +sigs-cap+ (unsigned-byte 8))
  ;; the data, the zeroed data after the image, the thread blocks
  (ndata) (ndata-fixed) (dataalign) (nbss) (data +data-cap+ (unsigned-byte 8))
  (ntinit) (ntls) (tlsalign) (in-tls) (tls +tls-cap+ (unsigned-byte 8))
  (host-const) (tls-const)
  (nctor) (ctoroff) (ctor-unit +ctors-cap+) (ctor-sym +ctors-cap+)
  ;; the function being lowered (FI its index), each function's frame, saved values and big flag
  (nfn) (fi) (floc) (fhigh) (fsave) (fty) (retlab) (fres) (fva) (fname) (big-new)
  (locs +funcs-cap+) (saves +funcs-cap+) (big +funcs-cap+ (unsigned-byte 8))
  ;; objects in registers: the symbols with one, each function's first, by register (keep)
  (nregsym) (regsym +syms-cap+) (fregs +fregs-cap+) (nkept) (kept +syms-cap+) (kfirst +kfirst-cap+)
  ;; the function's labels; from gfirst on, those of the innermost body in place
  (ngoto) (gfirst) (gname +gotos-cap+) (glab +gotos-cap+)
  (nbrk) (ncnt) (brk +loops-cap+) (cnt +loops-cap+)
  ;; inlining: the depth statements work at, the bodies in place, the symbols they bound again
  (db) (ninl) (inl-sym +inl-nest+) (inl-fty +inl-nest+) (inl-lab +inl-nest+) (inl-res +inl-nest+)
  ;; Known frame copies of aggregate arguments, indexed by expression depth.
  (arg-copy +maxd+)
  (inl-pos +inl-nest+) (inl-d +inl-nest+)
  (nisym) (isym +syms-cap+) (ireg +syms-cap+ (unsigned-byte 8)) (ioff +syms-cap+)
  ;; where each function starts, for the listing (lower.c's "%s:" lines of the second pass)
  (nfstart) (fstart-word +funcs-cap+) (fstart-name +funcs-cap+)
  ;; cc_image's symbols: the name, the signature's place in SIGS (+nooff+ for ""), local, function, address
  (nisy) (isy-name +syms-cap+) (isy-sig +syms-cap+) (isy-local +syms-cap+ (unsigned-byte 8))
  (isy-func +syms-cap+ (unsigned-byte 8)) (isy-addr +syms-cap+ (unsigned-byte 64))
  ;; tls_layout's: a thread-local object that a declaration initialises
  (tinit +syms-cap+ (unsigned-byte 8))
  ;; init_list's arrays (ty, next, at), DEEP entries each, a frame for each list inside a list
  (nls) (ls +ls-cap+)
  ;; cc_image's other fields
  (img-ncode) (img-nword) (img-tls-init nil (unsigned-byte 64)) (img-tls-init-size) (img-tls-size)
  (img-tls-align) (img-bss nil (unsigned-byte 64)) (img-hosts nil (unsigned-byte 64))
  ;; -g source line table (pass 2 only when DEBUG = 1)
  (ndbgf) (dbgf-last-s) (dbgf-last-l) (dbgf-last-id)
  (dbgf-nstart +files-cap+) (dbgf-nlen +files-cap+) (dbgf-ht +dbgf-ht-cap+)
  (ndbg) (dbg-word +dbg-cap+) (dbg-file +dbg-cap+ (unsigned-byte 16)) (dbg-line +dbg-cap+))
(defaccess lw *lw*)

(defmacro lw-ok () `(= (lw bad) 0))

(defun lw-full-k (k)
  "a table of the lowering is full (kind K): the run stops, as at a refusal"
  (declare (type (unsigned-byte 32) k))
  (when (= (tx full) 0) (setf (lw full-kind) (logand k 255)))
  (xcc-full +full-lower+)
  (setf (lw bad) 1))

(defun lw-full ()
  "a table of the lowering is full: the run stops, as at a refusal"
  (lw-full-k 0))

(defun enter (k)
  "unit K as the current one (lower.c's enter): its tokens' texts, the path a refusal names"
  (declare (type (unsigned-byte 32) k))
  (setf (lw cur) k)
  (unit-use k))

;;; ---- refusals -------------------------------------------------------------------------------------------

(defun lerr-byte (c)
  (declare (type (unsigned-byte 32) c))
  (if (>= (lw nerr) +lerr-cap+)
      (xcc-full +full-lower+)
      (setf (lw err (lw nerr)) (logand c 255) (lw nerr) (+ (lw nerr) 1))))

(defmacro lerr-lit (text) `(progn ,@(loop for c across text collect `(lerr-byte ,(char-code c)))))

(defun lerr-name (id)
  (declare (type (unsigned-byte 32) id))
  (dotimes (k (name-len id)) (lerr-byte (name-byte id k))))

(defun lerr-path (k)
  "unit K's path, as the command line gave it"
  (declare (type (unsigned-byte 32) k))
  (let ((h (un path k)))
    (declare (type (unsigned-byte 32) h))
    (dotimes (i (st-length h)) (lerr-byte (st-at h i)))))

(defun lerr-sep ()
  "a newline between two messages"
  (when (> (lw nerr) 0) (lerr-byte 10)))

(defun lerr-scr (from)
  "the scratch's bytes from FROM, then none"
  (declare (type (unsigned-byte 32) from))
  (loop for k from from below (tx nscr) do (lerr-byte (tx scr k)))
  (setf (tx nscr) from))

(defun refused (mark)
  "a refusal whose text is the scratch's from MARK (lower.c's refuse: its text cut to 255 bytes, said in the
   second pass with -k): kept, then BAD"
  (declare (type (unsigned-byte 32) mark))
  (when (or (= (lw keep-going) 0) (= (lw pass) 2))
    (lerr-sep)
    (lerr-path (lw cur))
    (lerr-lit ": not lowered")
    (when (/= (lw fname) 0) (lerr-lit ", in ") (lerr-name (- (lw fname) 1)))
    (lerr-lit ": ")
    (loop for k from mark below (min (tx nscr) (+ mark 255)) do (lerr-byte (tx scr k))))
  (setf (tx nscr) mark (lw bad) 1))

(defun scr-sig (at)
  "the signature at AT in (LW SIGS), after the scratch's"
  (declare (type (unsigned-byte 32) at))
  (loop for k from at while (/= (lw sigs k) 0) do (scr-byte (lw sigs k))))

(defmacro scr-parts (parts)
  "PARTS after the scratch's: a literal, (:name id), (:dec v), (:udec v), (:ct ty), (:sig at)"
  `(progn
     ,@(loop for p in parts
             collect (cond ((stringp p) `(scr-lit ,p))
                           ((eq (first p) :name) `(scr-name ,(second p)))
                           ((eq (first p) :dec) `(scr-dec ,(second p)))
                           ((eq (first p) :udec) `(scr-udec ,(second p)))
                           ((eq (first p) :ct) `(scr-ct ,(second p)))
                           ((eq (first p) :sig) `(scr-sig ,(second p)))
                           (t (error "refuse: ~S" p))))))

(defmacro lrefuse (&rest parts)
  "lower.c's refuse: what cannot be lowered, with a name; the first only"
  `(when (lw-ok)
     (let ((mark (tx nscr)))
       (declare (type (unsigned-byte 32) mark))
       (scr-parts ,parts)
       (refused mark))))

;;; ---- words ----------------------------------------------------------------------------------------------

(defun word (op w d a b)
  "an instruction word: OP, the width code W, the fields D, A and B (each to 16 bits)"
  (declare (type (unsigned-byte 32) op) (type (signed-byte 32) w) (type (signed-byte 64) d a b))
  (when (lw-ok)
    (if (>= (lw nw) +words-cap+)
        (lw-full-k 1)
        (progn
          (opt-note-word)
          (setf (lw w (lw nw)) (logior (ash (logand op #xFF) 56) (ash (logand w 15) 52) (ash (logand d #xFFFF) 32)
                                       (ash (logand a #xFFFF) 16) (logand b #xFFFF))
                (lw nw) (+ (lw nw) 1))))))

(defun imm32 (op d v)
  (declare (type (unsigned-byte 32) op) (type (signed-byte 64) d v))
  (word op 0 d (logand (ash v -16) #xFFFF) (logand v #xFFFF)))

(defun sext32 (v)
  "the low 32 bits of V, sign-extended to 64"
  (declare (type (unsigned-byte 64) v))
  (let ((lo (logand v #xFFFFFFFF)))
    (declare (type (unsigned-byte 64) lo))
    (if (>= lo #x80000000) (logior lo #xFFFFFFFF00000000) lo)))

(defun konst (r v)
  "a 64-bit value: li, and lih where the sign of the low half is not the rest"
  (declare (type (unsigned-byte 32) r) (type (unsigned-byte 64) v))
  (imm32 +o-li+ r (s64 v))
  (when (/= (sext32 v) v)
    (imm32 +o-lih+ r (s64 (ash v -32)))))

(defun address (r v)
  "an address: always one li, so that both passes have the same length"
  (declare (type (unsigned-byte 32) r) (type (unsigned-byte 64) v))
  (if (and (= (lw pass) 2) (> v #x7FFFFFFF))
      (lrefuse "an address above 2^31")
      (progn (imm32 +o-li+ r (s64 v)) (opt-mark-last +of-addr+))))

(defun move (d a)
  (declare (type (unsigned-byte 32) d a))
  (when (/= d a) (word +o-zext+ 3 d a 0)))

(defun newlab ()
  (if (>= (+ (lw nlab) 1) +labels-cap+)
      (progn (lw-full-k 2) 0)
      (progn (setf (lw nlab) (+ (lw nlab) 1)) (lw nlab))))

(defun setlab (l)
  (declare (type (unsigned-byte 32) l))
  (when (lw-ok) (setf (lw lab l) (lw nw)) (opt-note-lab l)))

(defun branch (op r l)
  (declare (type (unsigned-byte 32) op r l))
  (let ((rel (if (= (lw pass) 2) (* 8 (- (lw lab l) (lw nw))) 0)))
    (declare (type (signed-byte 64) rel))
    (if (or (= op +o-br+) (= op +o-call+))
        (imm32 op 0 rel)
        (imm32 op r rel))
    (opt-mark-branch l)))

(defun lmem (op w r base off)
  "a load, a store or an addi of BASE + OFF; a frame above 16 bits of offsets reaches each place by R_SCR"
  (declare (type (unsigned-byte 32) op r base) (type (signed-byte 32) w) (type (signed-byte 64) off))
  (when (lw-ok)
    (let ((fi (lw fi)))
      (declare (type (unsigned-byte 32) fi))
      (when (and (= base +r-sp+) (= (lw big fi) 0) (= (lw pass) 1) (or (< off -32768) (> off 32767)))
        ;; pass 1 again, long from the start
        (setf (lw big fi) 1 (lw big-new) 1))
      (cond ((and (= base +r-sp+) (= (lw big fi) 1))
             ;; both halves always, so a pass that does not know the frame yet makes as many words as the last;
             ;; tag +of-addr+ so opt.lisp treats frame offsets opaquely across pass 1 (frame=16, saves=0) and pass 2
             (imm32 +o-li+ +r-scr+ off)
             (opt-mark-last +of-addr+)
             (imm32 +o-lih+ +r-scr+ (ash off -32))
             (opt-mark-last +of-addr+)
             (when (= op +o-addi+)
               (word +o-add+ 3 r base +r-scr+)
               (return-from lmem 0))
             (word +o-add+ 3 +r-scr+ base +r-scr+)
             (setq base +r-scr+ off 0))
            ((or (< off -32768) (> off 32767))
             (lrefuse "an offset of " (:dec off) " bytes from r" (:udec base) ": past 16 bits")
             (return-from lmem 0)))
      (if (= op +o-st+)
          (word +o-st+ w off base r)
          (word op w r base off))))
  0)

;;; ---- types ----------------------------------------------------------------------------------------------

(defun isptr (t1)
  (declare (type (unsigned-byte 32) t1))
  (let ((k (ct kind (ct-unqual t1))))
    (declare (type (unsigned-byte 32) k))
    (or (= k +ct-ptr+) (= k +ct-array+) (= k +ct-func+))))

(defun ptrint ()
  "the unsigned integer type of a pointer's size"
  (let ((tg (lw tg)))
    (declare (type (unsigned-byte 32) tg))
    (cond ((= (tg-size-ptr tg) (tg-size-int tg)) (ct-basic +ct-uint+))
          ((= (tg-size-ptr tg) (tg-size-long tg)) (ct-basic +ct-ulong+))
          (t (ct-basic +ct-ullong+)))))

(defun ptrw ()
  "the width code of a pointer"
  (wcode (tg-size-ptr (lw tg))))

(defun wcode (bytes)
  (declare (type (unsigned-byte 32) bytes))
  (case bytes (1 0) (2 1) (4 2) (8 3) (t -1)))

(defvar *sgn* 0 "whether the type tw looked at is signed")
(declaim (type (unsigned-byte 8) *sgn*))

(defun tw (t0)
  "the width code of a value of type T0, *SGN* whether it is signed; -1: a type with no value in a register"
  (declare (type (unsigned-byte 32) t0))
  (let ((t1 (ct-unqual t0)))
    (declare (type (unsigned-byte 32) t1))
    (setq *sgn* 0)
    (cond ((isptr t1) (ptrw))
          ((= (ct kind t1) +ct-float+) 2)       ; the bits
          ((= (ct kind t1) +ct-double+) 3)
          ((not (ct-is-int t1)) -1)
          (t (let ((s (ct-scalar t1)))
               (declare (type (unsigned-byte 32) s))
               (cond ((= s 0) -1)
                     (t (setq *sgn* (if (= (ash s -8) +k-sint+) 1 0))
                        (cond ((= (ash s -8) +k-bool+) 0)
                              ((/= (mod (logand s #xFF) 8) 0) -1)
                              (t (wcode (floor (logand s #xFF) 8)))))))))))

(defmacro need (t0 what)
  "lower.c's need: T0's width code (*SGN* its sign), or refused as WHAT of its type (-1)"
  (let ((v (gensym "T")) (w (gensym "W")))
    `(let* ((,v ,t0) (,w (tw ,v)))
       (declare (type (unsigned-byte 32) ,v) (type (signed-byte 32) ,w))
       (when (< ,w 0) (lrefuse ,what " of type " (:ct ,v)))
       ,w)))

(defun isbool (t1)
  (declare (type (unsigned-byte 32) t1))
  (= (ct kind (ct-unqual t1)) +ct-bool+))

(defun isflt (t1)
  "float or double: binary32 or binary64, its bits in a register"
  (declare (type (unsigned-byte 32) t1))
  (let ((k (ct kind (ct-unqual t1))))
    (declare (type (unsigned-byte 32) k))
    (or (= k +ct-float+) (= k +ct-double+))))

(defun fbits (t1 v)
  "the bits of V as a value of the floating type T1"
  (declare (type (unsigned-byte 32) t1) (type double-float v))
  (if (= (ct kind (ct-unqual t1)) +ct-float+)
      (f32-bits v)
      (f64-bits v)))

(defun isagg (t1)
  "a struct or a union: its value is the address of its bytes"
  (declare (type (unsigned-byte 32) t1))
  (let ((k (ct kind (ct-unqual t1))))
    (declare (type (unsigned-byte 32) k))
    (or (= k +ct-struct+) (= k +ct-union+))))

(defmacro objsize (t0 what)
  "lower.c's objsize: the bytes of an object of type T0 (1 for void and a function), or refused as WHAT"
  (let ((v (gensym "T")))
    `(let ((,v (ct-unqual ,t0)))
       (declare (type (unsigned-byte 32) ,v))
       (cond ((or (= (ct kind ,v) +ct-void+) (= (ct kind ,v) +ct-func+)) 1) ; GNU C's arithmetic on void *
             ((or (= (ct size ,v) 0) (and (= (ct kind ,v) +ct-array+) (< (ct count ,v) 0)))
              (lrefuse ,what " of a type with no size")
              (ct size ,v))
             (t (ct size ,v))))))

(defun conv (r from to s)
  "the value in R, of type FROM, as a value of type TO; S is free"
  (declare (type (unsigned-byte 32) r from to s))
  (block conv
    (when (or (= (ct kind (ct-unqual to)) +ct-void+) (= (ct kind (ct-unqual from)) +ct-void+))
      (return-from conv 0))
    (when (and (isagg from) (isagg to) (= (ct-unqual from) (ct-unqual to)))
      (return-from conv 0))                     ; the same bytes
    (let* ((fw (need from "a conversion from a value")) (fs *sgn*)
           (tw1 (need to "a conversion to a value")) (ts *sgn*))
      (declare (type (signed-byte 32) fw tw1) (type (unsigned-byte 8) fs ts))
      (unless (lw-ok) (return-from conv 0))
      (cond ((and (isflt from) (isflt to))
             (when (/= tw1 fw) (word +o-fcvt+ tw1 r r 0)))
            ((isflt to)
             ;; an integer's value at 64 bits, then rounded
             (when (and (= fs 1) (< fw 3)) (word +o-sext+ fw r r 0))
             (word (if (= fs 1) +o-itof+ +o-utof+) tw1 r r 0))
            ((isflt from)
             (cond ((isbool to)
                    (imm32 +o-li+ s 0)
                    (word +o-fne+ fw r r s))
                   (t
                    ;; toward zero at 64 bits, then the type's low bits
                    (word (if (= ts 1) +o-ftoi+ +o-ftou+) fw r r 0)
                    (when (< tw1 3) (word +o-zext+ tw1 r r 0)))))
            ((isbool to)
             (unless (isbool from)
               (imm32 +o-li+ s 0)
               (word +o-ne+ fw r r s)))
            ((< tw1 fw) (word +o-zext+ tw1 r r 0))
            ((and (> tw1 fw) (= fs 1))
             (word +o-sext+ fw r r 0)
             (when (< tw1 3) (word +o-zext+ tw1 r r 0)))))
    0))

;;; ---- -g debug line tracking (C4) ------------------------------------------------------------------------

(defun dbg-intern-file (nstart nlen)
  "Intern the NLEN-byte file path at NSTART in (TX FNB) into (LW DBGF-*) -> 1-based DWARF file id (0 if full)."
  (declare (type (unsigned-byte 32) nstart nlen))
  (let ((n (lw ndbgf)))
    (declare (type (unsigned-byte 32) n))
    (when (and (> n 0) (/= (lw dbgf-last-id) 0) (= (lw dbgf-last-s) nstart) (= (lw dbgf-last-l) nlen))
      (return-from dbg-intern-file (lw dbgf-last-id)))
    (when (= n 0)
      (dotimes (j +dbgf-ht-cap+) (setf (lw dbgf-ht j) 0)))
    (let ((h 2166136261))
      (declare (type (unsigned-byte 32) h))
      (dotimes (k nlen)
        (setq h (ldb (byte 32 0) (* (logxor h (tx fnb (+ nstart k))) 16777619))))
      (let ((j (logand h (- +dbgf-ht-cap+ 1))))
        (declare (type (unsigned-byte 32) j))
        (loop while (/= (lw dbgf-ht j) 0)
              do (let ((id (lw dbgf-ht j)) (i (- (lw dbgf-ht j) 1)))
                   (declare (type (unsigned-byte 32) id i))
                   (when (= (lw dbgf-nlen i) nlen)
                     (let ((s (lw dbgf-nstart i)) (same 1))
                       (declare (type (unsigned-byte 32) s) (type (unsigned-byte 8) same))
                       (unless (= s nstart)
                         (dotimes (k nlen)
                           (when (/= (tx fnb (+ s k)) (tx fnb (+ nstart k)))
                             (setq same 0)
                             (return))))
                       (when (= same 1)
                         (setf (lw dbgf-last-s) nstart (lw dbgf-last-l) nlen (lw dbgf-last-id) id)
                         (return-from dbg-intern-file id)))))
                 (setq j (logand (+ j 1) (- +dbgf-ht-cap+ 1))))
        (when (>= n +files-cap+) (return-from dbg-intern-file 0))
        (let ((id (+ n 1)))
          (declare (type (unsigned-byte 32) id))
          (setf (lw dbgf-nstart n) nstart (lw dbgf-nlen n) nlen (lw ndbgf) id
                (lw dbgf-ht j) id
                (lw dbgf-last-s) nstart (lw dbgf-last-l) nlen (lw dbgf-last-id) id)
          id)))))

(defun dbg-note (n force)
  "In pass 2 with -g, record (word, file_id, line) for AST node N at current (LW NW)."
  (declare (type (unsigned-byte 32) n) (type (unsigned-byte 8) force))
  (when (or (= (lw debug) 0) (/= (lw pass) 2) (= n 0) (not (lw-ok)))
    (return-from dbg-note 0))
  (let* ((k (lw cur)) (t0 (ca t0 n)) (ti (+ (un tbase k) t0)))
    (declare (type (unsigned-byte 32) k t0 ti))
    (when (or (= t0 0) (/= (logand (tk fl ti) +ctf-builtin+) 0))
      (return-from dbg-note 0))
    (let* ((fi (tk file ti)) (line0 (tk line ti)))
      (declare (type (unsigned-byte 32) fi line0))
      (when (or (= fi (un synfile k)) (= line0 0))
        (return-from dbg-note 0))
      (let* ((gf (+ (un fbase k) fi))
             (nstart (tx f-nstart gf))
             (nlen (tx f-nlen gf))
             (line (the (signed-byte 64) line0))
             (lm0 (un lm0 k))
             (nlm (un nlm k)))
        (declare (type (unsigned-byte 32) gf nstart nlen lm0 nlm)
                 (type (signed-byte 64) line))
        (when (> nlm 0)
          (let ((lo 0) (hi nlm))
            (declare (type (unsigned-byte 32) lo hi))
            (loop while (< lo hi) do
              (let ((mid (+ lo (ash (- hi lo) -1))))
                (declare (type (unsigned-byte 32) mid))
                (if (<= (pp lmh-tok (+ lm0 mid)) ti)
                    (setq lo (+ mid 1))
                    (setq hi mid))))
            (let ((j lo))
              (declare (type (unsigned-byte 32) j))
              (loop while (> j 0) do
                (setq j (- j 1))
                (let ((h (+ lm0 j)))
                  (declare (type (unsigned-byte 32) h))
                  (when (= (pp lmh-fi h) fi)
                    (setq line (+ line0 (pp lmh-delta h)))
                    (when (= (pp lmh-has h) 1)
                      (setq nstart (pp lmh-nstart h) nlen (pp lmh-nlen h)))
                    (return)))))))
        (when (or (<= line 0) (= nlen 0)) (return-from dbg-note 0))
        (let ((fid (dbg-intern-file nstart nlen))
              (w (lw nw))
              (nd (lw ndbg))
              (lu (ldb (byte 32 0) line)))
          (declare (type (unsigned-byte 32) fid w nd lu))
          (when (= fid 0) (return-from dbg-note 0))
          (cond
            ((and (> nd 0) (= (lw dbg-word (- nd 1)) w))
             (setf (lw dbg-file (- nd 1)) fid (lw dbg-line (- nd 1)) lu))
            ((and (= force 0) (> nd 0)
                  (= (lw dbg-file (- nd 1)) fid) (= (lw dbg-line (- nd 1)) lu))
             0)
            ((< nd +dbg-cap+)
             (setf (lw dbg-word nd) w (lw dbg-file nd) fid (lw dbg-line nd) lu
                   (lw ndbg) (+ nd 1))))))))
  0)
