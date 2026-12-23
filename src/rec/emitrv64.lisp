;;;; emitrv64.lisp - writing a block's RV64 code: the host layer of the recompiler on RISC-V 64 (RV64G / LP64D).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The RV64 host supplies the forms for the scalar protocol in emit.lisp and
;;;; the thin instruction hooks for host-neutral aot.lisp. Every word is an
;;;; encoding of src/isa/rv64 (gen/opcodes.lisp) with its fields filled via
;;;; RV64W, so no opcode bit pattern is duplicated by hand.
;;;;
;;;; A block is a function uint32_t block(state *cpu, uint8_t *mem), LP64D:
;;;;
;;;;   exit:   ld ra, 0(sp); ld s0..s11, 8..96(sp); addi sp, sp, 112; jalr x0, ra, 0
;;;;   entry:  addi sp, sp, -112; sd ra, 0(sp); sd s0..s11, 8..96(sp)
;;;;           addi context, a0, 0; addi membase, a1, 0
;;;;           ld alias, off(context)     (each hot guest GPR)
;;;;           ... one guest instruction after the other ...
;;;;           sd alias, off(context)     (each one written)
;;;;           pc = npc = the next guest address; a0 = instructions run; jal x0, exit
;;;;
;;;; Context and membase live in callee-saved registers (s6/s7 by regmap-derive),
;;;; so calls into the interpreter or host functions preserve them without save/restore.
;;;; X5 (t0 = +rv64-ip0+) and X6 (t1 = +rv64-ip1+) are the emitter's own scratch
;;;; registers (reserved via :own in regmap.lisp), never allocated as temps or aliases.

(in-package :rec)

;;; ---- the encoder ------------------------------------------------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun rv64-enc-insn (name)
    (find-insn 'isa.rv64::rv64 (intern (symbol-name name) :isa.rv64))))

(defmacro rv64w (name &rest fields)
  "the 32-bit word of RV64 instruction NAME (src/isa/rv64) with FIELDS (:field value ...) filled"
  (let* ((i (rv64-enc-insn name)) (parts nil))
    (loop for (k v) on fields by #'cddr
          do (let ((f (find (symbol-name k) (insn-fields i) :key (lambda (f) (symbol-name (first f))) :test #'string=)))
               (unless f
                 (error "rv64w: ~S has no field ~S (its fields: ~S)" name k (mapcar #'first (insn-fields i))))
               (push `(ash (logand ,v ,(1- (ash 1 (third f)))) ,(second f)) parts)))
    `(logior ,(insn-match i) ,@(nreverse parts))))

(defun rec-rv64 (w)
  "append the 32-bit RISC-V instruction word W, little-endian"
  (declare (type u64 w))
  (dotimes (k 4) (setf (aref *rec-code* (+ *rec-pos* k)) (ldb (byte 8 (* 8 k)) w)))
  (setq *rec-pos* (+ *rec-pos* 4))
  nil)

;; calling-convention registers and frame geometry derived from DEFABI (src/core/abi.lisp)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun rv64-abi () (abi-of-host :rv64))
  (defun rv64-frame () (abi-frame-layout (rv64-abi) :extra-slots 1))
  (defun rv64-call-frame () (abi-call-frame-layout (rv64-abi) 5)))

(defmacro rv64-abi-val (kind &optional arg)
  (ecase kind
    (:reg      (abi-reg-number (rv64-abi) (abi (rv64-abi) arg)))
    (:reserved (abi-reg-number (rv64-abi) (abi-reserved (rv64-abi) arg)))
    (:arg      (nth arg (abi-arg-numbers (rv64-abi))))
    (:result   (nth arg (abi-result-numbers (rv64-abi))))
    (:frame    (getf (rv64-frame) arg))
    (:cframe   (getf (rv64-call-frame) arg))))

(defconstant +rv64-zr+   (rv64-abi-val :reserved :zero) "zero register (DEFABI :reserved :zero)")
(defconstant +rv64-ra+   (rv64-abi-val :reg :link) "link register (DEFABI :link)")
(defconstant +rv64-sp+   (rv64-abi-val :reg :sp) "stack pointer (DEFABI :sp)")
(defconstant +rv64-ip0+  5 "x5 (t0): emitter scratch 0")
(defconstant +rv64-ip1+  6 "x6 (t1): emitter scratch 1")
(defconstant +rv64-a0+   (rv64-abi-val :arg 0) "first integer argument register (DEFABI :args)")
(defconstant +rv64-a1+   (rv64-abi-val :arg 1) "second integer argument register (DEFABI :args)")
(defconstant +rv64-a2+   (rv64-abi-val :arg 2) "third integer argument register (DEFABI :args)")
(defconstant +rv64-ret0+ (rv64-abi-val :result 0) "integer return register (DEFABI :results)")
(defconstant +rv64-frame-size+     (rv64-abi-val :frame :size))
(defconstant +rv64-lr-off+         (rv64-abi-val :frame :lr-off))
(defconstant +rv64-chain-slot+     (rv64-abi-val :frame :extra-base))
(defconstant +rv64-arg-frame-size+ (rv64-abi-val :cframe :size))
(defconstant +rv64-arg-save-base+  (rv64-abi-val :cframe :save-base))

;;; ---- RISC-V S-type, B-type and J-type immediate packing ([RVUNPRIV] Fig 2.4) ------------------------

(defmacro rv64-store (insn rs2 rs1 imm)
  "encode an S-type store (sb/sh/sw/sd/fsw/fsd) with signed 12-bit offset IMM"
  (let ((vi (gensym "IMM")))
    `(let ((,vi ,imm))
       (declare (type u64 ,vi))
       (rv64w ,insn :rs2 ,rs2 :rs1 ,rs1 :imm12hi (ldb (byte 7 5) ,vi) :imm12lo (ldb (byte 5 0) ,vi)))))

(defmacro rv64-fstore (insn fs2 rs1 imm)
  "encode an FP S-type store (fsw/fsd) with signed 12-bit offset IMM"
  (let ((vi (gensym "IMM")))
    `(let ((,vi ,imm))
       (declare (type u64 ,vi))
       (rv64w ,insn :fs2 ,fs2 :rs1 ,rs1 :imm12hi (ldb (byte 7 5) ,vi) :imm12lo (ldb (byte 5 0) ,vi)))))

(defun rv64-bimm-hi (d)
  (declare (type u64 d))
  (logior (ash (ldb (byte 1 12) d) 6) (ldb (byte 6 5) d)))

(defun rv64-bimm-lo (d)
  (declare (type u64 d))
  (logior (ash (ldb (byte 4 1) d) 1) (ldb (byte 1 11) d)))

(defun rv64-jimm (d)
  (declare (type u64 d))
  (logior (ash (ldb (byte 1 20) d) 19)
          (ash (ldb (byte 10 1) d) 9)
          (ash (ldb (byte 1 11) d) 8)
          (ldb (byte 8 12) d)))

(defmacro rv64-branch (insn rs1 rs2 d)
  "encode a B-type branch (beq/bne/blt/bge/bltu/bgeu) with signed byte offset D"
  (let ((vd (gensym "D")))
    `(let ((,vd ,d))
       (declare (type u64 ,vd))
       (rv64w ,insn :rs1 ,rs1 :rs2 ,rs2 :bimm12hi (rv64-bimm-hi ,vd) :bimm12lo (rv64-bimm-lo ,vd)))))

(defun rec-rv64-jal (rd d)
  "emit JAL RD, D (signed byte offset)"
  (declare (type u8 rd) (type u64 d))
  (rec-rv64 (rv64w jal :rd rd :jimm20 (rv64-jimm d)))
  nil)

;;; ---- moves and 64-bit constant materialization ------------------------------------------------------

(defun rec-mov (dst src)
  "host register DST = SRC (ADDI rd, rs1, 0)"
  (declare (type u8 dst src))
  (unless (= dst src)
    (rec-rv64 (rv64w addi :rd dst :rs1 src :imm12 0)))
  nil)

(defun rec-rv64-imm32 (r v)
  "materialize sign-extended 32-bit value V into register R in 1 or 2 instructions"
  (declare (type u8 r) (type u64 v))
  (let ((lo (wrap 64 (sext 12 (ldb (byte 12 0) v)))))
    (declare (type u64 lo))
    (if (= (wrap 64 (sext 32 v)) lo)
        (rec-rv64 (rv64w addi :rd r :rs1 +rv64-zr+ :imm12 (ldb (byte 12 0) lo)))
        (let ((hi (wrap 32 (- (wrap 32 v) (wrap 32 lo)))))
          (declare (type u32 hi))
          (rec-rv64 (rv64w lui :rd r :imm20 (ldb (byte 20 12) hi)))
          (when (/= (ldb (byte 12 0) lo) 0)
            (rec-rv64 (rv64w addiw :rd r :rs1 r :imm12 (ldb (byte 12 0) lo)))))))
  nil)

(defun rec-mov-imm (r v)
  "materialize any 64-bit value V into register R without clobbering any other register"
  (declare (type u8 r) (type u64 v))
  (if (= v (wrap 64 (sext 32 v)))
      (rec-rv64-imm32 r v)
      (let* ((c0 (wrap 64 (sext 12 (ldb (byte 12 0) v))))
             (r1 (wrap 64 (ash (sext 64 (wrap 64 (- v c0))) -12)))
             (c1 (wrap 64 (sext 12 (ldb (byte 12 0) r1))))
             (r2 (wrap 64 (ash (sext 64 (wrap 64 (- r1 c1))) -12)))
             (c2 (wrap 64 (sext 12 (ldb (byte 12 0) r2))))
             (r3 (wrap 64 (ash (sext 64 (wrap 64 (- r2 c2))) -12))))
        (declare (type u64 c0 r1 c1 r2 c2 r3))
        (rec-rv64-imm32 r r3)
        (rec-rv64 (rv64w slli :rd r :rs1 r :shamtd 12))
        (when (/= (ldb (byte 12 0) c2) 0)
          (rec-rv64 (rv64w addi :rd r :rs1 r :imm12 (ldb (byte 12 0) c2))))
        (rec-rv64 (rv64w slli :rd r :rs1 r :shamtd 12))
        (when (/= (ldb (byte 12 0) c1) 0)
          (rec-rv64 (rv64w addi :rd r :rs1 r :imm12 (ldb (byte 12 0) c1))))
        (rec-rv64 (rv64w slli :rd r :rs1 r :shamtd 12))
        (when (/= (ldb (byte 12 0) c0) 0)
          (rec-rv64 (rv64w addi :rd r :rs1 r :imm12 (ldb (byte 12 0) c0))))))
  nil)

;;; ---- state and guest memory accesses ----------------------------------------------------------------

(defun rec-rv64-base-mem (size load r base off)
  "load (LOAD 1, zero-extended) or store SIZE bytes (1/2/4/8) of register R at [BASE + OFF]"
  (declare (type u8 size load r base) (type u32 off))
  (if (< off 2048)
      (rec-rv64
       (if (= load 1)
           (case size
             (1 (rv64w lbu :rd r :rs1 base :imm12 off))
             (2 (rv64w lhu :rd r :rs1 base :imm12 off))
             (4 (rv64w lwu :rd r :rs1 base :imm12 off))
             (t (rv64w ld  :rd r :rs1 base :imm12 off)))
           (case size
             (1 (rv64-store sb r base off))
             (2 (rv64-store sh r base off))
             (4 (rv64-store sw r base off))
             (t (rv64-store sd r base off)))))
      (let ((addr (if (and (= load 0) (= r +rv64-ip0+)) +rv64-ip1+ +rv64-ip0+)))
        (declare (type u8 addr))
        (rec-mov-imm addr off)
        (rec-rv64 (rv64w add :rd addr :rs1 base :rs2 addr))
        (rec-rv64-base-mem size load r addr 0)))
  nil)

(defun rec-rv64-ctx (size load r off)
  "load or store SIZE bytes (1/2/4/8) of register R at [context + OFF]"
  (declare (type u8 size load r) (type u32 off))
  (rec-rv64-base-mem size load r (rec-reg :context) off))

(defmacro rv64-narrow (dst src width)
  "zero-extend SRC's low WIDTH bits into DST"
  (let ((vd (gensym "D")) (vs (gensym "S")) (vw (gensym "W")))
    `(let ((,vd ,dst) (,vs ,src) (,vw ,width))
       (declare (type u8 ,vd ,vs ,vw))
       (if (>= ,vw 64)
           (rec-mov ,vd ,vs)
           (progn
             (rec-rv64 (rv64w slli :rd ,vd :rs1 ,vs :shamtd (- 64 ,vw)))
             (rec-rv64 (rv64w srli :rd ,vd :rs1 ,vd :shamtd (- 64 ,vw))))))))

(defmacro rv64-insert (dst src pos width)
  "insert SRC's low WIDTH bits into DST starting at bit POS (DST =/= +rv64-ip1+, SRC =/= +rv64-ip1+)"
  (let ((vd (gensym "D")) (vs (gensym "S")) (vp (gensym "P")) (vw (gensym "W")))
    `(let* ((,vd ,dst) (,vs ,src) (,vp ,pos) (,vw ,width)
            (mask (ash (1- (ash 1 ,vw)) ,vp)))
       (declare (type u8 ,vd ,vs ,vp ,vw) (type u64 mask))
       (rec-mov-imm +rv64-ip1+ (wrap 64 (lognot mask)))
       (rec-rv64 (rv64w and :rd ,vd :rs1 ,vd :rs2 +rv64-ip1+))
       (rec-rv64 (rv64w slli :rd +rv64-ip1+ :rs1 ,vs :shamtd (- 64 ,vw)))
       (rec-rv64 (rv64w srli :rd +rv64-ip1+ :rs1 +rv64-ip1+ :shamtd (- 64 ,vw ,vp)))
       (rec-rv64 (rv64w or :rd ,vd :rs1 ,vd :rs2 +rv64-ip1+)))))

(define-rec-state rec-rv64-ctx rv64-narrow rv64-insert +rv64-ip0+ +rv64-ip1+)

(defun rec-rv64-mem (load width r addr)
  "load (LOAD 1, zero-extended) or store WIDTH bits (8/16/32/64) of R at [membase + ADDR]"
  (declare (type u8 load width r addr))
  (rec-rv64 (rv64w add :rd +rv64-ip0+ :rs1 (rec-reg :membase) :rs2 addr))
  (rec-rv64-base-mem (case width (8 1) (16 2) (32 4) (t 8)) load r +rv64-ip0+ 0)
  nil)

(defmacro define-rec-wide-space (state)
  "STATE's memory, the wide space, for RV64 recompiled code (DEFMEM :space with no :slot)"
  (let ((m (core::find-mem state)))
    (unless (and (getf m :space) (null (getf m :slot)))
      (error "define-rec-wide-space: ~S's memory is not the wide space (DEFMEM :space with no :slot): ~S"
             state m))
    `(progn
       (defun rec-rv64-space (load width r addr)
         "load (LOAD 1) or store WIDTH bits of register R at [membase + ADDR]"
         (declare (type u8 load width r addr))
         (rec-rv64-mem load width r addr))
       (defun rec-space-stored (addr nbytes)
         (declare (type u8 addr nbytes) (ignore addr nbytes))
         nil)
       (defun rec-space-store-check ()
         nil))))

;;; ---- branches inside the block ----------------------------------------------------------------------

(defun rec-emit-jmp (target)
  "unconditional jump to TARGET offset in *rec-code*"
  (declare (type u32 target))
  (rec-rv64-jal +rv64-zr+ (wrap 64 (- target *rec-pos*))))

(defun rec-patch-rel32 (at)
  "patch the JAL (opcode #x6F) or B-type branch (opcode #x63) ending at AT to branch to *rec-pos*"
  (declare (type u32 at))
  (let* ((p (- at 4))
         (w (logior (aref *rec-code* p) (ash (aref *rec-code* (+ p 1)) 8)
                    (ash (aref *rec-code* (+ p 2)) 16) (ash (aref *rec-code* (+ p 3)) 24)))
         (d (wrap 64 (- *rec-pos* p)))
         (opc (logand w #x7F)))
    (declare (type u32 p) (type u64 w d) (type u8 opc))
    (setq w (if (= opc #x6F)
                (logior (logand w #x00000FFF) (ash (rv64-jimm d) 12))
                (logior (logand w #x01FFF07F)
                        (ash (rv64-bimm-hi d) 25)
                        (ash (rv64-bimm-lo d) 7))))
    (dotimes (k 4) (setf (aref *rec-code* (+ p k)) (ldb (byte 8 (* 8 k)) w))))
  nil)

(defmacro rv64-skip () '(rec-rv64-jal +rv64-zr+ 0))

;;; ---- the frame (derived from DEFABI via ABI-FRAME-LAYOUT) -------------------------------------------

(defmacro rec-rv64-emit-callee-saves (store-p)
  "emit SD (STORE-P true) or LD for every callee-saved register in DEFABI at its derived frame offset"
  (let* ((lay (rv64-frame))
         (base (getf lay :save-base))
         (step (getf lay :slot-bytes))
         (regs (getf lay :save-regs)))
    `(progn
       ,@(loop for r in regs
               for off from base by step
               collect (if store-p
                           `(rec-rv64 (rv64-store sd ,r +rv64-sp+ ,off))
                           `(rec-rv64 (rv64w ld :rd ,r :rs1 +rv64-sp+ :imm12 ,off)))))))

(defun rec-emit-pops ()
  "restore link and callee-saved registers and release the ABI frame"
  (rec-rv64 (rv64w ld :rd +rv64-ra+ :rs1 +rv64-sp+ :imm12 +rv64-lr-off+))
  (rec-rv64-emit-callee-saves nil)
  (rec-rv64 (rv64w addi :rd +rv64-sp+ :rs1 +rv64-sp+ :imm12 +rv64-frame-size+))
  nil)

(defun rec-emit-epilogue ()
  (when (= *rec-chain* 1)
    (rec-rv64 (rv64w ld :rd +rv64-ip0+ :rs1 +rv64-sp+ :imm12 +rv64-chain-slot+))
    (rec-rv64 (rv64w lwu :rd +rv64-ip1+ :rs1 +rv64-ip0+ :imm12 0))
    (rec-rv64 (rv64w addw :rd +rv64-ret0+ :rs1 +rv64-ret0+ :rs2 +rv64-ip1+)))
  (rec-emit-pops)
  (rec-rv64 (rv64w jalr :rd +rv64-zr+ :rs1 +rv64-ra+ :imm12 0))
  nil)

(defmacro rec-rv64-chain-entry-off ()
  "exact byte offset from a chained RV64 block's C entry to its post-prologue chain entry"
  (let* ((abi (rv64-abi))
         (args (abi-arg-numbers abi))
         (nwords (+ 3 (length (getf (rv64-frame) :save-regs))))
         (ctx (first (regmap-numbers :context)))
         (mem (first (regmap-numbers-opt :membase))))
    (+ (* 4 nwords)
       (if (eql ctx (first args)) 0 4)
       (if (or (null mem) (eql mem (second args))) 0 4))))

(defun rec-emit-prologue ()
  "-> the entry offset. Exit epilogue is placed at offset 0 so early exits jump to *rec-exit*."
  (setq *rec-npool* 0 *rec-nfix* 0)
  (when (= *rec-aot-internal* 1)
    (let ((entry (rec-prologue-begin)))
      (declare (type u32 entry))
      (setq *rec-aot-inner* entry *rec-dirty* (1- (ash 1 (+ *rec-nalias* *rec-aot-extra-n*))))
      (return-from rec-emit-prologue entry)))
  (let ((entry (rec-prologue-begin)))
    (declare (type u32 entry))
    (rec-rv64 (rv64w addi :rd +rv64-sp+ :rs1 +rv64-sp+ :imm12 (ldb (byte 12 0) (- +rv64-frame-size+))))
    (rec-rv64 (rv64-store sd +rv64-ra+ +rv64-sp+ +rv64-lr-off+))
    (rec-rv64-emit-callee-saves t)
    (when (= *rec-chain* 1)
      (rec-rv64 (rv64-store sd +rv64-a2+ +rv64-sp+ +rv64-chain-slot+)))
    (rec-mov (rec-reg :context) +rv64-a0+)
    (rec-mov (rec-reg :membase) +rv64-a1+)
    (when (= *rec-aot* 1)
      (setq *rec-aot-save-k* (- *rec-pos* entry)))
    (rec-prologue-finish entry)))

(defun rec-rv64-imm64-fixed (r v)
  "materialize any 64-bit value V into register R in exactly 8 words (32 bytes) so rec-cell-repatch-at
   can rewrite the link cell address in place"
  (declare (type u8 r) (type u64 v))
  (let* ((c0 (wrap 64 (sext 12 (ldb (byte 12 0) v))))
         (r1 (wrap 64 (ash (sext 64 (wrap 64 (- v c0))) -12)))
         (c1 (wrap 64 (sext 12 (ldb (byte 12 0) r1))))
         (r2 (wrap 64 (ash (sext 64 (wrap 64 (- r1 c1))) -12)))
         (c2 (wrap 64 (sext 12 (ldb (byte 12 0) r2))))
         (r3 (wrap 64 (ash (sext 64 (wrap 64 (- r2 c2))) -12)))
         (lo3 (wrap 64 (sext 12 (ldb (byte 12 0) r3))))
         (hi3 (wrap 32 (- (wrap 32 r3) (wrap 32 lo3)))))
    (declare (type u64 c0 r1 c1 r2 c2 r3 lo3) (type u32 hi3))
    (rec-rv64 (rv64w lui :rd r :imm20 (ldb (byte 20 12) hi3)))
    (rec-rv64 (rv64w addiw :rd r :rs1 r :imm12 (ldb (byte 12 0) lo3)))
    (rec-rv64 (rv64w slli :rd r :rs1 r :shamtd 12))
    (rec-rv64 (rv64w addi :rd r :rs1 r :imm12 (ldb (byte 12 0) c2)))
    (rec-rv64 (rv64w slli :rd r :rs1 r :shamtd 12))
    (rec-rv64 (rv64w addi :rd r :rs1 r :imm12 (ldb (byte 12 0) c1)))
    (rec-rv64 (rv64w slli :rd r :rs1 r :shamtd 12))
    (rec-rv64 (rv64w addi :rd r :rs1 r :imm12 (ldb (byte 12 0) c0))))
  nil)

(defun rec-cell-repatch-at (imm-pos cell)
  "rewrite the 8-word fixed imm64 sequence ending at IMM-POS in *rec-code* to CELL's host address"
  (declare (type u32 imm-pos cell))
  (let ((saved *rec-pos*))
    (declare (type u32 saved))
    (setq *rec-pos* (- imm-pos 32))
    (rec-rv64-imm64-fixed 28 (host-code-link-at cell))
    (setq *rec-pos* saved))
  nil)

(defun rec-rv64-record-add (base off v sub)
  "add V (or subtract when SUB is 1) to the u32 chain record field at [BASE + OFF] (clobbers ip0/ip1)"
  (declare (type u8 base sub) (type u32 off v))
  (rec-rv64 (rv64w lwu :rd +rv64-ip0+ :rs1 base :imm12 off))
  (let ((d (if (= sub 1) (wrap 64 (- (wrap 64 v))) (wrap 64 v))))
    (declare (type u64 d))
    (if (and (>= (sext 64 d) -2048) (<= (sext 64 d) 2047))
        (rec-rv64 (rv64w addiw :rd +rv64-ip0+ :rs1 +rv64-ip0+ :imm12 (ldb (byte 12 0) d)))
        (progn
          (rec-mov-imm +rv64-ip1+ d)
          (rec-rv64 (rv64w addw :rd +rv64-ip0+ :rs1 +rv64-ip0+ :rs2 +rv64-ip1+)))))
  (rec-rv64 (rv64-store sw +rv64-ip0+ base off))
  nil)

(defun rec-emit-chain-add-native (delta)
  "credit DELTA native instructions to the chain record on an early exit"
  (declare (type u32 delta))
  (rec-rv64 (rv64w ld :rd 7 :rs1 +rv64-sp+ :imm12 +rv64-chain-slot+))
  (rec-rv64-record-add 7 16 delta 0))

(defmacro rv64-link-epoch-page (off)
  `(progn
     (rec-rv64 (rv64w lbu :rd 31 :rs1 28 :imm12 ,off))
     (rec-rv64 (rv64w slli :rd 31 :rs1 31 :shamtd 3))
     (rec-rv64 (rv64w add :rd 31 :rs1 30 :rs2 31))
     (rec-rv64 (rv64w ld :rd 31 :rs1 31 :imm12 0))
     (rec-rv64 (rv64-branch bltu +rv64-ip1+ 31 0))
     *rec-pos*))

(defun rec-probe-stub-write-at (tags entries lens hooks base shift bits)
  "RV64 table probe stub in *rec-code* from 0 -> its length: keeps t2 (x7, chain record) and t3 (x28, cell),
   returns target block entry host address in t0 (+rv64-ip0+) or 0 on miss, with RVWMO fence r, rw after tag load"
  (declare (type u64 tags entries lens hooks base) (type u8 shift bits))
  (setq *rec-pos* 0)
  (let ((loop 0) (found 0) (empty 0) (hooked 0) (unfit 0))
    (declare (type u32 loop found empty hooked unfit))
    ;; t4 (x29): key = guest pc; a1 (x11): home slot
    (rec-rv64-ctx (if (= *rec-pc-bytes* 8) 8 4) 1 29 (rec-pc-off))
    (if (= shift 0)
        (rec-mov 11 29)
        (rec-rv64 (rv64w srli :rd 11 :rs1 29 :shamtd shift)))
    (rec-mov-imm 30 #x9E3779B97F4A7C15)
    (rec-rv64 (rv64w mul :rd 11 :rs1 11 :rs2 30))
    (rec-rv64 (rv64w srli :rd 11 :rs1 11 :shamtd (- 64 bits)))
    ;; t4: tag = key + 1; t5 (x30): tags base
    (rec-rv64 (rv64w addi :rd 29 :rs1 29 :imm12 1))
    (rec-mov-imm 30 tags)
    (setq loop *rec-pos*)
    (rec-rv64 (rv64w slli :rd 31 :rs1 11 :shamtd 3))
    (rec-rv64 (rv64w add :rd 31 :rs1 30 :rs2 31))
    (rec-rv64 (rv64w ld :rd +rv64-ip1+ :rs1 31 :imm12 0))
    ;; acquire ordering for RVWMO against host_rec_tag_set release store
    (rec-rv64 (rv64w fence :fm 0 :pred #b0010 :succ #b0011 :rs1 0 :rd 0))
    (rec-rv64 (rv64-branch beq +rv64-ip1+ 29 0))
    (setq found *rec-pos*)
    (rec-rv64 (rv64-branch beq +rv64-ip1+ +rv64-zr+ 0))
    (setq empty *rec-pos*)
    (rec-rv64 (rv64w addi :rd 11 :rs1 11 :imm12 1))
    (rec-mov-imm 31 (- (ash 1 bits) 1))
    (rec-rv64 (rv64w and :rd 11 :rs1 11 :rs2 31))
    (rec-emit-jmp loop)
    (rec-patch-rel32 found)
    ;; no hook; 0 < len <= left (unsigned: len - 1 < left)
    (rec-mov-imm 30 hooks)
    (rec-rv64 (rv64w add :rd 31 :rs1 30 :rs2 11))
    (rec-rv64 (rv64w lbu :rd +rv64-ip1+ :rs1 31 :imm12 0))
    (rec-rv64 (rv64-branch bne +rv64-ip1+ +rv64-zr+ 0))
    (setq hooked *rec-pos*)
    (rec-mov-imm 30 lens)
    (rec-rv64 (rv64w add :rd 31 :rs1 30 :rs2 11))
    (rec-rv64 (rv64w lbu :rd +rv64-ip1+ :rs1 31 :imm12 0))
    (rec-rv64 (rv64w addiw :rd +rv64-ip1+ :rs1 +rv64-ip1+ :imm12 (ldb (byte 12 0) -1)))
    (rec-rv64 (rv64w lwu :rd 30 :rs1 7 :imm12 4))
    ;; zero-extend 32-bit len-1 in ip1 before unsigned compare with left
    (rec-rv64 (rv64w slli :rd +rv64-ip1+ :rs1 +rv64-ip1+ :shamtd 32))
    (rec-rv64 (rv64w srli :rd +rv64-ip1+ :rs1 +rv64-ip1+ :shamtd 32))
    (rec-rv64 (rv64-branch bgeu +rv64-ip1+ 30 0))
    (setq unfit *rec-pos*)
    ;; t0: base + entries[a1], increment chain->probed at [t2 + 36]
    (rec-mov-imm 30 entries)
    (rec-rv64 (rv64w slli :rd 31 :rs1 11 :shamtd 2))
    (rec-rv64 (rv64w add :rd 31 :rs1 30 :rs2 31))
    (rec-rv64 (rv64w lwu :rd +rv64-ip0+ :rs1 31 :imm12 0))
    (rec-mov-imm 30 base)
    (rec-rv64 (rv64w add :rd +rv64-ip0+ :rs1 30 :rs2 +rv64-ip0+))
    (rec-rv64 (rv64w lwu :rd 30 :rs1 7 :imm12 36))
    (rec-rv64 (rv64w addiw :rd 30 :rs1 30 :imm12 1))
    (rec-rv64 (rv64-store sw 30 7 36))
    (rec-rv64 (rv64w jalr :rd +rv64-zr+ :rs1 +rv64-ra+ :imm12 0))
    ;; miss: t0 = 0
    (rec-patch-rel32 empty)
    (rec-patch-rel32 hooked)
    (rec-patch-rel32 unfit)
    (rec-mov +rv64-ip0+ +rv64-zr+)
    (rec-rv64 (rv64w jalr :rd +rv64-zr+ :rs1 +rv64-ra+ :imm12 0)))
  *rec-pos*)

(define-rec-link-helpers :write-from-at t)

(defun rec-emit-link-probe (hit)
  "call RV64 table probe stub; jump to HIT if entry in t0 (+rv64-ip0+) is nonzero"
  (declare (type u32 hit))
  (rec-mov-imm +rv64-ip0+ *rec-probe-stub*)
  (rec-rv64 (rv64w jalr :rd +rv64-ra+ :rs1 +rv64-ip0+ :imm12 0))
  (rec-rv64 (rv64-branch bne +rv64-ip0+ +rv64-zr+ (wrap 64 (- hit *rec-pos*))))
  nil)

(defun rec-emit-link (n cost)
  "RV64 linked block exit (2-way inline cache, direct post-prologue chain jump, optional table probe):
   t2 (x7) = chain record, t3 (x28) = cell, t0 (x5) = target entry, t4 (x29) = preloaded guest PC"
  (declare (type u32 n cost))
  (emit-rec-two-way-link
    :begin (progn
             (rec-rv64 (rv64w ld :rd 7 :rs1 +rv64-sp+ :imm12 +rv64-chain-slot+))
             (rec-rv64-record-add 7 0 n 0)
             (rec-rv64-record-add 7 4 cost 1)
             (rec-rv64-record-add 7 16 *rec-native-before* 0))
    :zero-ret (rec-mov +rv64-a0+ +rv64-zr+)
    :load-cell (rec-rv64-imm64-fixed 28 (host-code-link-at *rec-cell-now*))
    :guard-byte (progn
                  (rec-rv64-ctx 1 1 +rv64-ip0+ *rec-chain-guard*)
                  (rec-rv64 (rv64-branch bne +rv64-ip0+ +rv64-zr+ 0))
                  *rec-pos*)
    :step-inst (progn
                 (rec-rv64 (rv64w lwu :rd +rv64-ip0+ :rs1 7 :imm12 40))
                 (rec-rv64 (rv64w slli :rd +rv64-ip0+ :rs1 +rv64-ip0+ :shamtd (if (= *rec-link-ways* 2) 6 5)))
                 (rec-rv64 (rv64w add :rd 28 :rs1 28 :rs2 +rv64-ip0+)))
    :load-pc (progn
               (rec-rv64-ctx (if (= *rec-pc-bytes* 8) 8 4) 1 29 (rec-pc-off))
               (when (>= *rec-link-ctx-off* 0)
                 (rec-rv64-ctx 8 1 +rv64-ip0+ *rec-link-ctx-off*)
                 (rec-rv64 (rv64w xor :rd 29 :rs1 29 :rs2 +rv64-ip0+))))
    :load-entry-zero (progn
                       (rec-rv64 (rv64w ld :rd +rv64-ip0+ :rs1 28 :imm12 0))
                       (rec-rv64 (rv64-branch beq +rv64-ip0+ +rv64-zr+ 0))
                       *rec-pos*)
    :test-key (progn
                (rec-rv64 (rv64w ld :rd +rv64-ip1+ :rs1 28 :imm12 8))
                (rec-rv64 (rv64-branch bne +rv64-ip1+ 29 0))
                *rec-pos*)
    :epoch-prep (progn
                  (rec-rv64 (rv64w ld :rd +rv64-ip1+ :rs1 28 :imm12 24))
                  (rec-rv64 (rv64w ld :rd 30 :rs1 7 :imm12 48)))
    :epoch-page rv64-link-epoch-page
    :test-short (progn
                  (rec-rv64 (rv64w lwu :rd +rv64-ip1+ :rs1 28 :imm12 16))
                  (rec-rv64 (rv64w lwu :rd 30 :rs1 7 :imm12 4))
                  (rec-rv64 (rv64-branch bltu 30 +rv64-ip1+ 0))
                  *rec-pos*)
    :emit-hit (progn
                (rec-rv64 (rv64w addi :rd +rv64-ip0+ :rs1 +rv64-ip0+ :imm12 (rec-rv64-chain-entry-off)))
                (rec-rv64 (rv64w jalr :rd +rv64-zr+ :rs1 +rv64-ip0+ :imm12 0)))
    :advance-way1 (rec-rv64 (rv64w addi :rd 28 :rs1 28 :imm12 32))
    :store-missed (rec-rv64 (rv64-store sd 28 7 8))
    :probe (rec-emit-link-probe hit))
  nil)

;;; ---- scalar host protocol, exits, traps, seeds and calls --------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun rec-host-fp-reset-word () 0)
  (defun rec-host-fp-mode-entry-bytes () 0))
(defun rec-fp-reset-word () 0)

(define-rec-scalar-host)
(define-rec-block-exit 10 rv64-skip)

(defun rec-seed-check (off mask set)
  "test masked field at [context + OFF]; branch if not equal to seed (SET 1: all ones, SET 0: all zeros) -> patch pos"
  (declare (type u32 off mask) (type u8 set))
  (rec-flush-dirty)
  (rec-fp-restore-chain)
  (rec-rv64-ctx 4 1 +rv64-ip1+ off)
  (rec-mov-imm +rv64-ip0+ mask)
  (rec-rv64 (rv64w and :rd +rv64-ip1+ :rs1 +rv64-ip1+ :rs2 +rv64-ip0+))
  (if (= set 1)
      (rec-rv64 (rv64-branch bne +rv64-ip1+ +rv64-ip0+ 0))
      (rec-rv64 (rv64-branch bne +rv64-ip1+ +rv64-zr+ 0)))
  *rec-pos*)

(defun rec-trap-check (r)
  "branch to fallback when low 32 bits of R /= 0 -> patch pos"
  (declare (type u8 r))
  (rec-rv64 (rv64w addiw :rd +rv64-ip0+ :rs1 r :imm12 0))
  (rec-rv64 (rv64-branch bne +rv64-ip0+ +rv64-zr+ 0))
  *rec-pos*)

(defun rec-cond-skip (r)
  "branch past instruction body when low 32 bits of R = 0 -> patch pos"
  (declare (type u8 r))
  (rec-rv64 (rv64w addiw :rd +rv64-ip0+ :rs1 r :imm12 0))
  (rec-rv64 (rv64-branch beq +rv64-ip0+ +rv64-zr+ 0))
  *rec-pos*)

(defun rec-slot-mask-update (off clear-mask or-val)
  "update 32-bit state slot at OFF: clear CLEAR-MASK and OR in OR-VAL"
  (declare (type u32 off clear-mask or-val))
  (rec-rv64-ctx 4 1 +rv64-ip1+ off)
  (rec-mov-imm +rv64-ip0+ (wrap 32 (lognot clear-mask)))
  (rec-rv64 (rv64w and :rd +rv64-ip1+ :rs1 +rv64-ip1+ :rs2 +rv64-ip0+))
  (when (/= or-val 0)
    (rec-mov-imm +rv64-ip0+ or-val)
    (rec-rv64 (rv64w or :rd +rv64-ip1+ :rs1 +rv64-ip1+ :rs2 +rv64-ip0+)))
  (rec-rv64-ctx 4 0 +rv64-ip1+ off)
  nil)

(defun rec-emit-entry-call (addr kind)
  "call runtime entry ADDR: AUIPC ra + JALR ra (noted as KIND for R_RISCV_CALL_PLT) in AOT mode, else imm64 + JALR"
  (declare (type u64 addr) (type u8 kind))
  (if (= *rec-aot* 1)
      (progn (rec-rv64 (rv64w auipc :rd +rv64-ra+ :imm20 0))
             (rec-aot-note addr kind)
             (rec-rv64 (rv64w jalr :rd +rv64-ra+ :rs1 +rv64-ra+ :imm12 0)))
      (progn (rec-mov-imm +rv64-ip0+ addr)
             (rec-rv64 (rv64w jalr :rd +rv64-ra+ :rs1 +rv64-ip0+ :imm12 0))))
  nil)

(defun rec-rv64-save-args (nargs a0 a1 a2 a3 a4)
  (declare (type u8 nargs a0 a1 a2 a3 a4))
  (rec-rv64 (rv64w addi :rd +rv64-sp+ :rs1 +rv64-sp+ :imm12 (ldb (byte 12 0) (- +rv64-arg-frame-size+))))
  (dotimes (k nargs)
    (rec-rv64 (rv64-store sd (rec-call-arg-reg k a0 a1 a2 a3 a4) +rv64-sp+ (+ +rv64-arg-save-base+ (* 8 k)))))
  nil)

(defun rec-rv64-restore-args (nargs)
  (declare (type u8 nargs))
  (dotimes (k nargs)
    (rec-rv64 (rv64w ld :rd (+ +rv64-a1+ k) :rs1 +rv64-sp+ :imm12 (+ +rv64-arg-save-base+ (* 8 k)))))
  (rec-rv64 (rv64w addi :rd +rv64-sp+ :rs1 +rv64-sp+ :imm12 +rv64-arg-frame-size+))
  nil)

(defun rec-rv64-step-continues ()
  "branch past early exit if C bool return in a0 (low byte) is 0 -> patch pos"
  (rec-rv64 (rv64w andi :rd +rv64-ip0+ :rs1 +rv64-ret0+ :imm12 #xFF))
  (rec-rv64 (rv64-branch beq +rv64-ip0+ +rv64-zr+ 0))
  *rec-pos*)

(defun rec-rv64-mask-clear (exit-off exit-mask)
  (declare (type u32 exit-off exit-mask))
  (rec-rv64-ctx 4 1 +rv64-ip1+ exit-off)
  (rec-mov-imm +rv64-ip0+ exit-mask)
  (rec-rv64 (rv64w and :rd +rv64-ip1+ :rs1 +rv64-ip1+ :rs2 +rv64-ip0+))
  (rec-rv64 (rv64-branch beq +rv64-ip1+ +rv64-zr+ 0))
  *rec-pos*)

(defun rec-rv64-chain-pos (r i)
  (declare (type u8 r) (type u32 i))
  (rec-rv64 (rv64w ld :rd r :rs1 +rv64-sp+ :imm12 +rv64-chain-slot+))
  (rec-rv64 (rv64w lwu :rd r :rs1 r :imm12 0))
  (unless (= i 0) (rec-rv64 (rv64w addiw :rd r :rs1 r :imm12 i)))
  nil)

(define-rec-scalar-calls +rv64-a0+ +rv64-a1+ +rv64-a2+ +rv64-ret0+ rec-rv64-save-args rec-rv64-restore-args rec-rv64-step-continues rec-rv64-mask-clear
  :fallback-chain t :call-chain t :chain-pos rec-rv64-chain-pos)

;;; ---- ahead-of-time host hooks (aot.lisp) ------------------------------------------------------------

(defun rec-rv64-aot-addr (r sym)
  "register R = address of SYM via AUIPC (noted kind 4 for R_RISCV_PCREL_HI20/LO12_I) + ADDI"
  (declare (type u8 r) (type u32 sym))
  (rec-rv64 (rv64w auipc :rd r :imm20 0))
  (rec-aot-note sym 4)
  (rec-rv64 (rv64w addi :rd r :rs1 r :imm12 0))
  nil)

(defun rec-aot-patch-branch (w at target)
  "patch RV64 AUIPC/JALR (+/-2 GiB), JAL (+/-1 MiB), or B-type (+/-4 KiB) word W at AT to TARGET -> u64 (bit 32 = overflow)"
  (declare (type u64 w) (type u32 at target))
  (let ((op (logand w #x7F)))
    (declare (type u8 op))
    (cond ((= op #x17)
           ;; AUIPC (first half of AUIPC + JALR +-2 GiB jump pair)
           (let ((d (wrap 64 (- target at))))
             (declare (type u64 d))
             (if (and (>= d #x7FFFF800) (< d #xFFFFFFFF80000000))
                 (ash 1 32)
                 (logior (logand w #x00000FFF) (ash (ldb (byte 20 12) (+ d #x800)) 12)))))
          ((= op #x67)
           ;; JALR (second half of AUIPC + JALR +-2 GiB jump pair; AUIPC sits at AT - 4)
           (let ((d (wrap 64 (- target (- at 4)))))
             (declare (type u64 d))
             (if (and (>= d #x7FFFF800) (< d #xFFFFFFFF80000000))
                 (ash 1 32)
                 (logior (logand w #x000FFFFF) (ash (ldb (byte 12 0) d) 20)))))
          (t
           (let* ((jal (= op #x6F))
                  (far (if (>= target at) (- target at) (- at target)))
                  (room (if jal #x100000 #x1000))
                  (d (wrap 64 (- target at))))
             (declare (type u64 far room d))
             (if (or (> far room) (and (= far room) (>= target at)))
                 (ash 1 32)
                 (if jal
                     (logior (logand w #x00000FFF) (ash (rv64-jimm d) 12))
                     (logior (logand w #x01FFF07F)
                             (ash (rv64-bimm-hi d) 25)
                             (ash (rv64-bimm-lo d) 7)))))))))

(defun rec-aot-emit-jump (pc kind)
  "emit an unconditional AUIPC t0 + JALR x0, t0 (+/-2 GiB) jump to PC noted as KIND"
  (declare (type u64 pc) (type u8 kind))
  (rec-rv64 (rv64w auipc :rd +rv64-ip0+ :imm20 0))
  (rec-aot-note pc kind)
  (rec-rv64 (rv64w jalr :rd +rv64-zr+ :rs1 +rv64-ip0+ :imm12 0))
  (rec-aot-note pc kind)
  nil)

(defun rec-aot-cmp-npc-jne (pc)
  "compare stored next pc (t1 = +rv64-ip1+) with PC; branch if not equal -> patch pos"
  (declare (type u64 pc))
  (rec-mov-imm +rv64-ip0+ pc)
  (rec-rv64 (rv64-branch bne +rv64-ip1+ +rv64-ip0+ 0))
  *rec-pos*)

(defun rec-aot-emit-branch-z (reg nz target kind)
  "branch directly to TARGET (noted as KIND) when REG /= 0 (NZ = 1) or REG = 0 (NZ = 0), using
   branch-around-JAL (+/-1 MiB reach)"
  (declare (type u8 reg nz kind) (type u64 target))
  (rec-rv64 (if (= nz 1)
                (rv64-branch beq reg +rv64-zr+ 8)
                (rv64-branch bne reg +rv64-zr+ 8)))
  (rec-rv64-jal +rv64-zr+ 0)
  (rec-aot-note target kind)
  nil)

(defun rec-aot-emit-branch-z-skip (reg nz)
  "emit a skip branch when REG /= 0 (NZ = 1) or REG = 0 (NZ = 0) -> patch pos"
  (declare (type u8 reg nz))
  (rec-rv64 (if (= nz 1)
                (rv64-branch bne reg +rv64-zr+ 0)
                (rv64-branch beq reg +rv64-zr+ 0)))
  *rec-pos*)

(defun rec-aot-emit-indirect-link (base ncode table-sym text-sym ctx-arg mem-arg)
  "emit inline dense-table tail-jump on the stored next pc (t1 = +rv64-ip1+)"
  (declare (type u64 base ncode) (type u32 table-sym text-sym) (type u8 ctx-arg mem-arg))
  (emit-rec-aot-indirect-link ctx-arg mem-arg
    :range-check (progn
                   (rec-mov-imm +rv64-ip0+ base)
                   (rec-rv64 (rv64w sub :rd +rv64-ip0+ :rs1 +rv64-ip1+ :rs2 +rv64-ip0+))
                   (rec-mov-imm 7 (* 8 ncode))
                   (rec-rv64 (rv64-branch bgeu +rv64-ip0+ 7 0))
                   *rec-pos*)
    :load-entry-zero (progn
                       (rec-rv64 (rv64w srli :rd +rv64-ip0+ :rs1 +rv64-ip0+ :shamtd 3))
                       (rec-rv64 (rv64w slli :rd +rv64-ip0+ :rs1 +rv64-ip0+ :shamtd 2))
                       (rec-rv64-aot-addr 7 table-sym)
                       (rec-rv64 (rv64w add :rd 7 :rs1 7 :rs2 +rv64-ip0+))
                       (rec-rv64 (rv64w lwu :rd 7 :rs1 7 :imm12 0))
                       (rec-rv64 (rv64-branch beq 7 +rv64-zr+ 0))
                       *rec-pos*)
    :compute-target (progn
                      (rec-rv64-aot-addr +rv64-ip0+ text-sym)
                      (rec-rv64 (rv64w add :rd +rv64-ip0+ :rs1 +rv64-ip0+ :rs2 7))
                      (rec-rv64 (rv64w addi :rd +rv64-ip0+ :rs1 +rv64-ip0+ :imm12 (ldb (byte 12 0) -1))))
    :jump-target (rec-rv64 (rv64w jalr :rd +rv64-zr+ :rs1 +rv64-ip0+ :imm12 0)))
  nil)

(defun rec-aot-jump-len () 8)

(defun rec-aot-nop-bytes (n)
  "fill *rec-code*[0..N-1] with RV64 NOP words (#x00000013) -> N"
  (declare (type u32 n))
  (let ((i 0))
    (declare (type u32 i))
    (loop while (< i n) do
      (setf (aref *rec-code* i) #x13 (aref *rec-code* (+ i 1)) #x00
            (aref *rec-code* (+ i 2)) #x00 (aref *rec-code* (+ i 3)) #x00)
      (setq i (+ i 4)))
    (setq *rec-pos* n)
    n))

(define-rec-fixed-frame-aot +rv64-ip1+)

(defun rec-aot-emit-indirect-stubs (base ncode table-sym text-sym save-k)
  "emit the single shared cold AOT stubs (ind_jump, indmiss, epilogue) into *rec-code*"
  (declare (type u64 base ncode) (type u32 table-sym text-sym save-k))
  (rec-prologue-begin)
  (setq *rec-aot-stub-slowret* *rec-pos* *rec-aot-stub-indjump* *rec-pos*)
  (rec-mov-imm +rv64-ip0+ base)
  (rec-rv64 (rv64w sub :rd +rv64-ip0+ :rs1 +rv64-ip1+ :rs2 +rv64-ip0+))
  (rec-mov-imm 7 (* 8 ncode))
  (rec-rv64 (rv64-branch bgeu +rv64-ip0+ 7 0))
  (let ((past *rec-pos*) (none 0))
    (declare (type u32 past none))
    (rec-rv64 (rv64w srli :rd +rv64-ip0+ :rs1 +rv64-ip0+ :shamtd 3))
    (rec-rv64 (rv64w slli :rd +rv64-ip0+ :rs1 +rv64-ip0+ :shamtd 2))
    (rec-rv64-aot-addr 7 table-sym)
    (rec-rv64 (rv64w add :rd 7 :rs1 7 :rs2 +rv64-ip0+))
    (rec-rv64 (rv64w lwu :rd 7 :rs1 7 :imm12 0))
    (rec-rv64 (rv64-branch beq 7 +rv64-zr+ 0))
    (setq none *rec-pos*)
    (rec-rv64-aot-addr +rv64-ip0+ text-sym)
    (rec-rv64 (rv64w add :rd +rv64-ip0+ :rs1 +rv64-ip0+ :rs2 7))
    (rec-rv64 (rv64w addi :rd +rv64-ip0+ :rs1 +rv64-ip0+ :imm12 (ldb (byte 12 0) (- (the (signed-byte 32) save-k) 1))))
    (rec-rv64 (rv64w jalr :rd +rv64-zr+ :rs1 +rv64-ip0+ :imm12 0))
    (rec-patch-rel32 past)
    (rec-patch-rel32 none))
  (setq *rec-aot-stub-indmiss* *rec-pos*)
  (rec-rv64-ctx 8 0 +rv64-ip1+ (rec-pc-off))
  (rec-rv64-ctx 8 0 +rv64-ip1+ (rec-npc-off))
  (rec-mov-imm +rv64-a0+ 1)
  (setq *rec-aot-stub-epilogue* *rec-pos*)
  (rec-emit-epilogue)
  nil)

(defmacro rv64-atomic-ll (width rd rs1)
  "emit the LL instruction and ordering fields for WIDTH derived from core:atomic-strategy on isa.rv64::rv64"
  (let* ((st (atomic-strategy 'isa.rv64::rv64 :op :cas :width width :order :seq-cst))
         (ll (getf st :ll)) (f (getf st :ll-fields)))
    (unless ll (error "emitrv64: no atomic LL strategy for width ~D" width))
    `(rec-rv64 (rv64w ,(insn-name ll) ,@f :rs1 ,rs1 :rd ,rd))))

(defmacro rv64-atomic-sc (width rd rs2 rs1)
  "emit the SC instruction and ordering fields for WIDTH derived from core:atomic-strategy on isa.rv64::rv64"
  (let* ((st (atomic-strategy 'isa.rv64::rv64 :op :cas :width width :order :seq-cst))
         (sc (getf st :sc)) (f (getf st :sc-fields)))
    (unless sc (error "emitrv64: no atomic SC strategy for width ~D" width))
    `(rec-rv64 (rv64w ,(insn-name sc) ,@f :rs2 ,rs2 :rs1 ,rs1 :rd ,rd))))

(defmacro rv64-atomic-amo-dispatch (op-var width rs2 rs1 rd)
  "dispatch direct AMO opcodes (#x25..#x29) for WIDTH from core:atomic-strategy on isa.rv64::rv64"
  `(case ,op-var
     ,@(loop for (code kw) in '((#x25 :add) (#x26 :and) (#x27 :or) (#x28 :xor) (t :swap))
             for st = (atomic-strategy 'isa.rv64::rv64 :op kw :width width :order :seq-cst)
             for insn = (getf st :insn)
             for f = (getf st :fields)
             do (unless (and (eq (getf st :kind) :direct) insn)
                  (error "emitrv64: no direct atomic ~S at width ~D" kw width))
             collect `(,code (rec-rv64 (rv64w ,(insn-name insn) ,@f :rs2 ,rs2 :rs1 ,rs1 :rd ,rd))))))

(defun rec-rv64-aot-atomic-subword (op wc rd)
  "8-bit (WC 0) or 16-bit (WC 1) atomic RMW/CAS via 32-bit container LL/SC derived from
   core:atomic-strategy; addr in ip0, rb in a4"
  (declare (type u8 op wc rd))
  (let ((bits (if (= wc 0) 8 16))
        (mask (if (= wc 0) #xFF #xFFFF)))
    (declare (type u8 bits) (type u32 mask))
    ;; a1 (x11) = aligned word addr, a2 (x12) = bit shift, a3 (x13) = shifted mask, a4 (x14) = shifted rb
    (rec-rv64 (rv64w andi :rd 11 :rs1 +rv64-ip0+ :imm12 (ldb (byte 12 0) -4)))
    (rec-rv64 (rv64w andi :rd 12 :rs1 +rv64-ip0+ :imm12 3))
    (rec-rv64 (rv64w slli :rd 12 :rs1 12 :shamtd 3))
    (rec-mov-imm 13 mask)
    (rec-rv64 (rv64w and :rd 14 :rs1 14 :rs2 13))
    (rec-rv64 (rv64w sll :rd 14 :rs1 14 :rs2 12))
    (when (= op #x24)
      (rec-load-gpr 15 rd)
      (rec-rv64 (rv64w and :rd 15 :rs1 15 :rs2 13))
      (rec-rv64 (rv64w sll :rd 15 :rs1 15 :rs2 12)))
    (rec-rv64 (rv64w sll :rd 13 :rs1 13 :rs2 12))
    ;; a6 (x16) = ~shifted_mask
    (rec-rv64 (rv64w xori :rd 16 :rs1 13 :imm12 (ldb (byte 12 0) -1)))
    (let ((again *rec-pos*) (differ 0))
      (declare (type u32 again differ))
      (rv64-atomic-ll 8 +rv64-ip1+ 11)
      ;; a7 (x17) = old lane bits (shifted)
      (rec-rv64 (rv64w and :rd 17 :rs1 +rv64-ip1+ :rs2 13))
      (when (= op #x24)
        (rec-rv64 (rv64-branch bne 17 15 0))
        (setq differ *rec-pos*))
      ;; t2 (x7) = new 32-bit word
      (cond ((or (= op #x24) (= op #x29))
             (rec-rv64 (rv64w and :rd 7 :rs1 +rv64-ip1+ :rs2 16))
             (rec-rv64 (rv64w or  :rd 7 :rs1 7 :rs2 14)))
            ((= op #x25)
             (rec-rv64 (rv64w add :rd 7 :rs1 17 :rs2 14))
             (rec-rv64 (rv64w and :rd 7 :rs1 7 :rs2 13))
             (rec-rv64 (rv64w and :rd +rv64-ip1+ :rs1 +rv64-ip1+ :rs2 16))
             (rec-rv64 (rv64w or  :rd 7 :rs1 +rv64-ip1+ :rs2 7)))
            ((= op #x26)
             (rec-rv64 (rv64w or  :rd 7 :rs1 14 :rs2 16))
             (rec-rv64 (rv64w and :rd 7 :rs1 +rv64-ip1+ :rs2 7)))
            ((= op #x27)
             (rec-rv64 (rv64w or  :rd 7 :rs1 +rv64-ip1+ :rs2 14)))
            (t
             (rec-rv64 (rv64w xor :rd 7 :rs1 +rv64-ip1+ :rs2 14))))
      (rv64-atomic-sc 8 +rv64-a0+ 7 11)
      (rec-rv64 (rv64-branch bne +rv64-a0+ +rv64-zr+ (wrap 64 (- again *rec-pos*))))
      (when (= op #x24) (rec-patch-rel32 differ)))
    (rec-rv64 (rv64w srl :rd +rv64-ip1+ :rs1 17 :rs2 12))
    (rv64-narrow +rv64-ip1+ +rv64-ip1+ bits)
    (rec-store-gpr rd +rv64-ip1+))
  nil)

;; RVWMO keeps none; FENCE names the accesses before (PRED) and after (SUCC), R 2 and W 1. FM 8 is FENCE.TSO, all but a
;; store and a later load; a processor without it takes the word for the full one ([RVUNPRIV] 2.7)
(define-rec-order :keeps ()
  :barriers (((:ll) 2 (rec-rv64 (rv64w fence :fm 0 :pred 2 :succ 2 :rs1 0 :rd 0)))
             ((:ll :ls) 2 (rec-rv64 (rv64w fence :fm 0 :pred 2 :succ 3 :rs1 0 :rd 0)))
             ((:ss) 2 (rec-rv64 (rv64w fence :fm 0 :pred 1 :succ 1 :rs1 0 :rd 0)))
             ((:ls :ss) 2 (rec-rv64 (rv64w fence :fm 0 :pred 3 :succ 1 :rs1 0 :rd 0)))
             ((:ll :ls :ss) 2 (rec-rv64 (rv64w fence :fm 8 :pred 3 :succ 3 :rs1 0 :rd 0)))
             ((:ll :ls :ss :sl) 3 (rec-rv64 (rv64w fence :fm 0 :pred 3 :succ 3 :rs1 0 :rd 0)))))

(defun rec-aot-emit-atomic (op wc rd ra rb)
  "emit RV64A sequentially-consistent atomic derived from core:atomic-strategy with state flushed"
  (declare (type u8 op wc rd ra rb))
  (if (= op #x2A)
      (when (/= wc 3) (rec-rv64 (rv64w fence :fm 0 :pred 3 :succ 3 :rs1 0 :rd 0)))   ; every kind but the compiler's own
      (progn
        (rec-load-gpr +rv64-ip0+ ra)
        (rec-rv64 (rv64w add :rd +rv64-ip0+ :rs1 (rec-reg :membase) :rs2 +rv64-ip0+))
        (rec-load-gpr 14 rb)
        (if (< wc 2)
            (rec-rv64-aot-atomic-subword op wc rd)
            (progn
              (cond ((= op #x24)
                     (rec-load-gpr 15 rd)
                     (when (= wc 2) (rec-rv64 (rv64w addiw :rd 15 :rs1 15 :imm12 0)))
                     (let ((again *rec-pos*) (differ 0))
                       (declare (type u32 again differ))
                       (if (= wc 2)
                           (rv64-atomic-ll 32 +rv64-ip1+ +rv64-ip0+)
                           (rv64-atomic-ll 64 +rv64-ip1+ +rv64-ip0+))
                       (rec-rv64 (rv64-branch bne +rv64-ip1+ 15 0))
                       (setq differ *rec-pos*)
                       (if (= wc 2)
                           (rv64-atomic-sc 32 +rv64-a0+ 14 +rv64-ip0+)
                           (rv64-atomic-sc 64 +rv64-a0+ 14 +rv64-ip0+))
                       (rec-rv64 (rv64-branch bne +rv64-a0+ +rv64-zr+ (wrap 64 (- again *rec-pos*))))
                       (rec-patch-rel32 differ)))
                    ((= wc 2) (rv64-atomic-amo-dispatch op 32 14 +rv64-ip0+ +rv64-ip1+))
                    (t (rv64-atomic-amo-dispatch op 64 14 +rv64-ip0+ +rv64-ip1+)))
              (when (= wc 2) (rv64-narrow +rv64-ip1+ +rv64-ip1+ 32))
              (rec-store-gpr rd +rv64-ip1+)))))
  nil)

(defun rec-rv64-aot-fp-ctx (load double f g)
  "FLW/FLD or FSD of F<F> at guest register G's slot in the state"
  (declare (type u8 load double f) (type u16 g))
  (let ((off (rec-gpr-off g)) (c (rec-reg :context)))
    (declare (type u32 off) (type u8 c))
    (if (< off 2048)
        (rec-rv64 (if (= load 1)
                      (if (= double 1)
                          (rv64w fld :fd f :rs1 c :imm12 off)
                          (rv64w flw :fd f :rs1 c :imm12 off))
                      (rv64-fstore fsd f c off)))
        (progn
          (rec-mov-imm +rv64-ip0+ off)
          (rec-rv64 (rv64w add :rd +rv64-ip0+ :rs1 c :rs2 +rv64-ip0+))
          (rec-rv64 (if (= load 1)
                        (if (= double 1)
                            (rv64w fld :fd f :rs1 +rv64-ip0+ :imm12 0)
                            (rv64w flw :fd f :rs1 +rv64-ip0+ :imm12 0))
                        (rv64-fstore fsd f +rv64-ip0+ 0))))))
  nil)

(defun rec-aot-hcall-fp-arg (double v g)
  "load float (DOUBLE 0) or double (DOUBLE 1) argument V (fa0..fa7 = f10..f17) from guest register G"
  (declare (type u8 double v) (type u16 g))
  (rec-rv64-aot-fp-ctx 1 double (+ 10 v) g))

(defun rec-aot-hcall-ret-fp (double g)
  "store float (DOUBLE 0) or double (DOUBLE 1) return value (fa0 = f10) into guest register G"
  (declare (type u8 double) (type u16 g))
  (if (= double 1)
      (rec-rv64-aot-fp-ctx 0 1 10 g)
      (progn (rec-rv64 (rv64w fmv.x.w :rd +rv64-a0+ :fs1 10))
             (rv64-narrow +rv64-a0+ +rv64-a0+ 32)
             (rec-store-gpr g +rv64-a0+)))
  nil)

(defun rec-aot-extend-ret (kind)
  "extend narrow integer return in a0 (x10) to 64 bits: KIND 0=s8 1=u8 2=s16 3=u16 4=s32 5=u32"
  (declare (type u8 kind))
  (case kind
    (0 (rec-rv64 (rv64w slli :rd +rv64-a0+ :rs1 +rv64-a0+ :shamtd 56))
       (rec-rv64 (rv64w srai :rd +rv64-a0+ :rs1 +rv64-a0+ :shamtd 56)))
    (1 (rec-rv64 (rv64w andi :rd +rv64-a0+ :rs1 +rv64-a0+ :imm12 #xFF)))
    (2 (rec-rv64 (rv64w slli :rd +rv64-a0+ :rs1 +rv64-a0+ :shamtd 48))
       (rec-rv64 (rv64w srai :rd +rv64-a0+ :rs1 +rv64-a0+ :shamtd 48)))
    (3 (rv64-narrow +rv64-a0+ +rv64-a0+ 16))
    (4 (rec-rv64 (rv64w addiw :rd +rv64-a0+ :rs1 +rv64-a0+ :imm12 0)))
    (5 (rv64-narrow +rv64-a0+ +rv64-a0+ 32)))
  nil)

(defun rec-aot-emit-thunk ()
  "emit the RV64 LP64D C-to-CBC thunk into *rec-code* (saves a0..a5 and fa0..fa7, calls cbc_aot_call)"
  (setq *rec-pos* 0 *rec-aot-nrel* 0)
  (rec-rv64 (rv64w addi :rd +rv64-sp+ :rs1 +rv64-sp+ :imm12 (ldb (byte 12 0) -128)))
  (rec-rv64 (rv64-store sd +rv64-ra+ +rv64-sp+ 0))
  (dotimes (k 6)
    (rec-rv64 (rv64-store sd (+ 10 k) +rv64-sp+ (+ 16 (* 8 k)))))
  (dotimes (k 8)
    (rec-rv64 (rv64-fstore fsd (+ 10 k) +rv64-sp+ (+ 64 (* 8 k)))))
  (rec-rv64-aot-addr +rv64-a0+ 0)
  (rec-rv64 (rv64w addi :rd +rv64-a1+ :rs1 +rv64-sp+ :imm12 16))
  (rec-rv64 (rv64w auipc :rd +rv64-ra+ :imm20 0))
  (rec-aot-note 0 0)
  (rec-rv64 (rv64w jalr :rd +rv64-ra+ :rs1 +rv64-ra+ :imm12 0))
  (rec-rv64 (rv64w fmv.d.x :fd 10 :rs1 +rv64-a0+))
  (rec-rv64 (rv64w ld :rd +rv64-ra+ :rs1 +rv64-sp+ :imm12 0))
  (rec-rv64 (rv64w addi :rd +rv64-sp+ :rs1 +rv64-sp+ :imm12 128))
  (rec-rv64 (rv64w jalr :rd +rv64-zr+ :rs1 +rv64-ra+ :imm12 0))
  nil)
