;;;; state.lisp - the state of one SM53 lane and of its warp, in the normalized vocabulary (docs/norm.md).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A Maxwell shader runs in warps of +WARP+ (32) lanes, which run each
;;;; instruction together. The ISA's state (SM53, what every semantics body
;;;; sees as CPU) is one lane: 255 general registers R0-R254 of 32 bits and
;;;; RZ (255), which reads 0 and drops writes; the predicates, one 8-bit
;;;; register: P0-P6 its bits 0-6, PT (7) its bit 7, which is always 1; the condition code (CC: zero,
;;;; sign, carry, overflow), a flags register; its local memory; and the pc.
;;;; The register and predicate numbers are those of ScarletNX's decoder
;;;; (src/nx/gpu/shader/decode.c, forms.c).
;;;;
;;;; The warp (SM53-WARP) holds its lanes, the active mask (a bit per lane)
;;;; and the pc. What all lanes of a draw or a block share is global state:
;;;; the bound constant buffers c[0]..c[31] (*SM53-CB*: the bank is a 5-bit
;;;; field, a bank never bound reads 0) and the block's shared memory
;;;; (*SM53-SHARED*).
;;;;
;;;; Where the warp width is used (for the transpiler): +WARP+ sizes the
;;;; warp's lane array; SM53-WARP-STEP (exec.lisp) runs a body once for each
;;;; active lane, with that lane's state as CPU. A body reads and writes its
;;;; own lane only (REG, PRED, CC's fields, LOCAL-WORD) and the shared state,
;;;; so it is one lane's semantics, which isel reads as it is. SHFL reads
;;;; another lane: the warp step keeps each running lane's Ra from before the
;;;; instruction (*SM53-SHFL-RA*, *SM53-SHFL-LANES*). VOTE and BAR are one
;;;; lane's.
;;;;
;;;; Control flow (flow.lisp): each lane has its own pc and its own copy
;;;; of the reconvergence stack (CRS: SSY, PBK, PCNT, PEXIT, CAL and PRET
;;;; push a token, SYNC, BRK, CONT and RET pop to the nearest token of
;;;; their kind), so a flow body is one lane's too (the maintainer chose
;;;; this, step 9's question Q1 (a)). The hardware keeps one stack for the
;;;; warp; the warp step (exec.lisp) gives its reconvergence on top: the
;;;; lanes with the lowest pc run first, so the lanes that diverged meet
;;;; again where their pcs are equal. The difference shows only in an
;;;; instruction that reads other lanes. EXIT and KIL end a lane (DONE).
;;;;
;;;; Memory: global memory is the core's guest memory, little-endian
;;;; (DEFMEM: MEM and SET-MEM), at 64-bit addresses that the core takes
;;;; modulo 2^32. Shared memory is +SHARED-WORDS+ words (48 KiB), local
;;;; memory +LOCAL-WORDS+ words a lane (ScarletNX's LocalWords is the
;;;; program's own size; 16 KiB here). Textures are not described yet.
;;;;
;;;; Attributes and system values (io.lisp): each lane has its input and
;;;; output attribute spaces, AIN and AOUT, +ATTR-WORDS+ words of 4 bytes
;;;; at Maxwell's attribute addresses (0x000-0x3FC, the word at address a
;;;; is word a/4); its system registers SV (S2R's 8-bit number); and its
;;;; pixel values PIX (PIXLD's 3-bit value). The draw that runs the lane
;;;; fills AIN, SV and PIX and reads AOUT.

(in-package :isa.nvsass)

(defisa sm53 :width 64 :endian :little :state sm53
  :doc "NVIDIA Maxwell (SM53) shaders: scaffolds from ScarletNX's Sail, docs/a64-from-sail.md")

(defconstant +warp+ 32)                 ; the lanes of a warp
(defconstant +cb-words+ 16384)          ; 64 KiB a bank, 32 banks (the bank field is 5 bits)
(defconstant +shared-words+ 12288)      ; 48 KiB
(defconstant +local-words+ 4096)        ; 16 KiB a lane
(defconstant +attr-words+ 256)          ; an attribute space: addresses 0x000-0x3FC

;;; one lane
(defstruct (sm53 (:conc-name sm53-))
  (r (make-array 256 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (256)))
  (pr #x80 :type (unsigned-byte 8))     ; P0-P6 at bits 0-6, PT at bit 7 (always 1)
  (cc 0 :type (unsigned-byte 4))
  (local (make-array 16384 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (16384)))
  (lane 0 :type (unsigned-byte 5))      ; its place in the warp
  (pc 0 :type (unsigned-byte 64))
  (npc 0 :type (unsigned-byte 64))
  (exc 0 :type (unsigned-byte 8))
  ;; the reconvergence (CRS) stack: a token's kind (+crs-sync+ ...) and its target, the depth
  (crs-kind (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0)
   :type (simple-array (unsigned-byte 8) (16)))
  (crs-target (make-array 16 :element-type '(unsigned-byte 64) :initial-element 0)
   :type (simple-array (unsigned-byte 64) (16)))
  (crs-depth 0 :type (unsigned-byte 8))
  (done 0 :type (unsigned-byte 1))      ; 1 after EXIT or KIL: the lane runs no more
  (killed 0 :type (unsigned-byte 1))    ; 1 after KIL: the fragment is discarded
  ;; the attribute and system value spaces (io.lisp)
  (ain (make-array 256 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (256)))
  (aout (make-array 256 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (256)))
  (sv (make-array 256 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (256)))
  (pix (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0)
   :type (simple-array (unsigned-byte 32) (8)))
  (code 0 :type (unsigned-byte 64))     ; the code's first word, a scheduling word (exec.lisp)
  (region 0 :type (unsigned-byte 64)))  ; the program region, the base of an absolute target

;;; the warp
(defstruct (sm53-warp (:conc-name sm53-warp-))
  (lanes (let ((v (make-array 32)))
           (dotimes (i 32 v) (setf (aref v i) (make-sm53 :lane i))))
   :type (simple-array sm53 (32)))
  (mask #xFFFFFFFF :type (unsigned-byte 32)) ; the lanes launched
  (pc 0 :type (unsigned-byte 64))        ; the pc of the last step (the lowest of the lanes that ran)
  (exc 0 :type (unsigned-byte 8)))       ; a lane's exception, left for the run loop

;;; what the lanes share: the constant buffers and the block's shared memory
(declaim (type (simple-array (unsigned-byte 32) (524288)) *sm53-cb*)
         (type (simple-array (unsigned-byte 32) (12288)) *sm53-shared*))
(defvar *sm53-cb* (make-array (* 32 16384) :element-type '(unsigned-byte 32) :initial-element 0))
(defvar *sm53-shared* (make-array 12288 :element-type '(unsigned-byte 32) :initial-element 0))

;;; the bound texture handles (tex.lisp): word i is c[tex-bank][4 i], the handle of a texture instruction's OFFSET i,
;;; tex-bank the constant buffer that the draw names for them (the 3D engine's SET_BINDLESS_TEXTURE). The draw
;;; fills it; the lanes share it, so the file's slot is this array for every lane (SM53-TH)
(declaim (type (simple-array (unsigned-byte 32) (8192)) *sm53-th*))
(defvar *sm53-th* (make-array 8192 :element-type '(unsigned-byte 32) :initial-element 0))
(defun sm53-th (cpu)
  "the bound texture handles, the same for every lane"
  (declare (type sm53 cpu) (ignore cpu))
  *sm53-th*)

;;; SHFL's view of the warp: Ra of each lane that runs it, and those lanes (a bit each; 0 for a lane stepped alone)
(declaim (type (simple-array (unsigned-byte 32) (32)) *sm53-shfl-ra*) (type (unsigned-byte 32) *sm53-shfl-lanes*))
(defvar *sm53-shfl-ra* (make-array 32 :element-type '(unsigned-byte 32) :initial-element 0))
(defvar *sm53-shfl-lanes* 0)

(defconstant +exc-none+ 0)
(defconstant +exc-illegal+ 1)
(defconstant +exc-crs+ 2)             ; a push past +crs-depth+, or a pop with no token of its kind
(defconstant +exc-refused+ 3)         ; a form the description does not give yet (its body says which)
(defconstant +exc-misaligned+ 4)      ; LDG at an address its size does not divide (lle only, ldst.lisp)

;;; the CRS stack (flow.lisp): its depth, a bound of the build (the hardware keeps the stack in local memory,
;;; SHADER_LOCAL_MEMORY_CRS_SIZE of the SPH); the kinds of its tokens
(defconstant +crs-depth+ 16)
(defconstant +crs-sync+ 0)            ; SSY, popped by SYNC
(defconstant +crs-brk+ 1)             ; PBK, popped by BRK
(defconstant +crs-cont+ 2)            ; PCNT, popped by CONT
(defconstant +crs-exit+ 3)            ; PEXIT
(defconstant +crs-call+ 4)            ; CAL, JCAL and PRET, popped by RET

;;; the register files (docs/norm.md, topics 1 and 2): RZ is a zero
;;; register; the predicates are one register, P0-P6 its bits 0-6 and PT
;;; its bit 7, which is 1 and which no write changes
(defregs sm53
  (gpr :count 256 :width 32 :zero 255 :role :gpr :slot sm53-r)
  (pr :width 8 :slot sm53-pr :fields ((p 0 1 :count 8)))
  ;; the translator's cc_z cc_s cc_c cc_o
  (cc :width 4 :role :flags :codes t :slot sm53-cc :fields ((zf 0) (sf 1) (cf 2) (of 3)))
  ;; 1 after EXIT or KIL: the lane runs no more (a translator stops there)
  (done :width 1 :role :end :slot sm53-done)
  ;; 1 after KIL: the fragment is discarded (a translator's stage discards it at the end)
  (killed :width 1 :role :discard :slot sm53-killed)
  ;; the lane's place in the 32-lane warp (0..31; read-only hardware invocation id)
  (lane :width 5 :role :lane :slot sm53-lane)
  ;; the attribute spaces (io.lisp): word a/4 of each, so that a front reads ALD, AST and IPA as
  ;; reads and writes of a file (a translator maps the words onto its stage's interface)
  (ain :count 256 :width 32 :slot sm53-ain)
  (aout :count 256 :width 32 :slot sm53-aout)
  ;; the bound texture handles (tex.lisp), read as a file: a translator binds a texture for each word it reads
  (th :count 8192 :width 32 :slot sm53-th))

(defexceptions sm53 :place (sm53-exc cpu)
  :kinds ((:illegal +exc-illegal+) (:crs +exc-crs+) (:not-described +exc-refused+) (:misaligned +exc-misaligned+)))

;; a branch's target counts from the next instruction (Maxwell's BRA)
(defcontrol sm53 :pc (sm53-pc cpu) :npc (sm53-npc cpu) :addr-width 64 :insn-bytes 8 :rel-base :next)

;; the CRS stack as the core's control stack (core/flow.lisp: PUSH-TOKEN, POP-TOKEN): a push past its depth
;; and a pop with no token of its kind raise :crs
(defstack sm53 :kind (sm53-crs-kind cpu) :target (sm53-crs-target cpu) :depth (sm53-crs-depth cpu)
  :size +crs-depth+ :overflow :crs :underflow :crs)

(defmem sm53 :order :le :addr-width 64)

;;; predicate n: a bit of PR. PT (7) is bit 7, which is always 1. A read of
;;; PT is true with no read of PR: (pred 7) is 1 when the body expands, and
;;; a field index is tested for 7 first, which a recompiler folds where the
;;; field is known. (set-pred 7 v) is nothing, and a write to another index
;;; changes only its own bit.
(defmacro pred (n)
  (cond ((eql n 7) 1)
        ((integerp n) `(reg-field pr p ,n))
        (t (let ((g (gensym "N"))) `(let ((,g ,n)) (if (= ,g 7) 1 (reg-field pr p ,g)))))))
(defmacro set-pred (n v)
  (cond ((eql n 7) nil)
        ((integerp n) `(set-reg-field pr (p ,n) ,v))
        (t `(unless (= ,n 7) (set-reg-field pr (p ,n) ,v)))))
;; predicate n, negated by neg (a 1-bit field)
(defmacro pred-neg (n neg) `(logxor (pred ,n) ,neg))

;;; c[bank][offset]: the word at a byte offset (its low 2 bits ignored)
(defmacro cbuf (bank offset)
  `(aref *sm53-cb* (+ (* ,bank +cb-words+) (wrap 14 (ash ,offset -2)))))

;;; shared memory (a word index, wrapped to the array) and the lane's local memory
(defmacro shared-word (i) `(aref *sm53-shared* (mod ,i +shared-words+)))
(defmacro local-word (i) `(smem-read sm53-local 14 32 (ash (logand ,i #xFFF) 2) :le))

;;; the second operand of the _R, _C and _I forms (emit_int.c shader_integer_right):
;;; Rb; c[cbuf-bank][cbuf-offset * 4]; the 19-bit imm with imm-sign above it
(defmacro b-reg () `(reg gpr rb))
(defmacro b-cbuf () `(cbuf cbuf-bank (* cbuf-offset 4)))
(defmacro b-imm () `(logior (wrap 32 (- (ash imm-sign 19))) imm))
