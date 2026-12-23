;;;; emitppc.lisp - writing a block's PPC64 code: the host layer of the recompiler on PowerPC 64 (ELFv1 / Cell PPU).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The PPC64 host supplies the forms for the scalar protocol in emit.lisp and
;;;; the thin instruction hooks for host-neutral aot.lisp. Every 32-bit big-endian
;;;; word is an encoding of src/isa/ppc (DEFPPU) with its fields filled via PPCW,
;;;; so no opcode bit pattern is duplicated by hand.
;;;;
;;;; A block is a function uint32_t block(state *cpu, uint8_t *mem[, chain *c]), PPC64 ELFv1:
;;;;
;;;;   frame (272 bytes, 16-byte aligned; 0..47 linkage area with 40(r1) TOC save, 48..111
;;;;          parameter save area, 112(r1) chain record, 120..256(r1) r14..r31, 288(r1) caller LR):
;;;;   exit:   ld r14..r31, 120..256(r1); ld r0, 288(r1); mtlr r0; addi r1, r1, 272; blr
;;;;   entry:  mflr r0; std r0, 16(r1); stdu r1, -272(r1)
;;;;           std r14..r31, 120..256(r1) [; std r5, 112(r1) when chained]
;;;;           mr context, r3; mr membase, r4
;;;;           ld alias, off(context)     (each hot guest GPR)
;;;;           ... one guest instruction after the other ...
;;;;           std alias, off(context)    (each one written)
;;;;           pc = npc = the next guest address; r3 = instructions run; b exit
;;;;
;;;; PPC64 ELFv1 Official Procedure Descriptor (OPD: 16-byte {u64 entry, u64 toc}) contract:
;;;;   (a) JIT -> C calls (rec-emit-entry-call, used by fallbacks and runtime helpers):
;;;;       On PPC64 ELFv1 (PS3 GameOS LV2 and big-endian ppc64), a C function pointer is the
;;;;       address of its 16-byte OPD (+0: code entry, +8: callee TOC). rec-emit-entry-call
;;;;       saves caller's r2 into the ELFv1 TOC save slot 40(r1), loads entry into r0 and
;;;;       callee TOC into r2 from the OPD, calls via mtctr/bctrl, and restores r2 from 40(r1).
;;;;       (AOT mode emits bl + nop so the ELF linker can insert a TOC stub rewriting nop to ld r2, 40(r1).)
;;;;       Under ELFv2 (the switch :ppc-elfv2, musl's ppc64 and the PS3 kit's own code) a pointer is the
;;;;       code's address: it stays in r12 for the callee, and r2 is saved at 24(r1) (src/core/abi.lisp,
;;;;       :host-call, REC-PPC-CALL-TARGET).
;;;;   (b) C -> JIT entry vs JIT -> JIT transfers:
;;;;       JIT-to-JIT jumps (inline link cells, table probe stub calls/hits, post-prologue chain
;;;;       jumps) branch directly to raw JIT code entry addresses without an OPD. When C code
;;;;       (tools/ctil/resolute/lv2/ or tools/cbcaot/) invokes a JIT block through a C function
;;;;       pointer on ELFv1, a 16-byte OPD {block_entry, toc} is required (wired in the platform
;;;;       resolute / Slice 2 cbcaot_ppc64).
;;;;
;;;; Context (r23) and membase (r22) live in callee-saved registers (by regmap-derive),
;;;; so calls into the interpreter or host functions preserve them without save/restore.
;;;; R0 (mflr/mtlr temp; RA=0 encodes literal 0), R3 (arg0/return), R11 (+ppc-ip0+) and
;;;; R12 (+ppc-ip1+) are the emitter's own registers (reserved via :own in regmap.lisp),
;;;; never assigned as base, temp, or alias registers.

(in-package :rec)

;;; ---- the encoder ------------------------------------------------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun ppc-enc-insn (name)
    (find-insn 'isa.ppc::ppu (intern (symbol-name name) :isa.ppc))))

(defmacro ppcw (name &rest fields)
  "the 32-bit word of PowerPC instruction NAME (src/isa/ppc) with FIELDS (:field value ...) filled"
  (let* ((i (ppc-enc-insn name)) (parts nil))
    (loop for (k v) on fields by #'cddr
          do (let ((f (find (symbol-name k) (insn-fields i) :key (lambda (f) (symbol-name (first f))) :test #'string=)))
               (unless f
                 (error "ppcw: ~S has no field ~S (its fields: ~S)" name k (mapcar #'first (insn-fields i))))
               (push `(ash (logand ,v ,(1- (ash 1 (third f)))) ,(second f)) parts)))
    `(logior ,(insn-match i) ,@(nreverse parts))))

(defun rec-ppc (w)
  "append the 32-bit PowerPC instruction word W, big-endian"
  (declare (type u64 w))
  (setf (aref *rec-code* *rec-pos*)       (ldb (byte 8 24) w)
        (aref *rec-code* (+ *rec-pos* 1)) (ldb (byte 8 16) w)
        (aref *rec-code* (+ *rec-pos* 2)) (ldb (byte 8 8)  w)
        (aref *rec-code* (+ *rec-pos* 3)) (ldb (byte 8 0)  w))
  (setq *rec-pos* (+ *rec-pos* 4))
  nil)

;; calling-convention registers and frame geometry derived from DEFABI (ppc64-elf / ppc64-elfv2)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun ppc-abi () (abi-of-host :ppc))
  ;; 3 extra slots: 16-byte vector/FP scratch at :extra-base (16-byte aligned under ELFv1 and ELFv2) + 8-byte chain slot
  (defun ppc-frame () (abi-frame-layout (ppc-abi) :extra-slots 3))
  (defun ppc-call-frame () (abi-call-frame-layout (ppc-abi) 5))
  (defun ppc-host-call (key) (getf (abi (ppc-abi) :host-call) key)))

(defmacro ppc-abi-val (kind &optional arg)
  (ecase kind
    (:reg           (abi-reg-number (ppc-abi) (abi (ppc-abi) arg)))
    (:reserved      (abi-reg-number (ppc-abi) (abi-reserved (ppc-abi) arg)))
    (:arg           (nth arg (abi-arg-numbers (ppc-abi))))
    (:result        (nth arg (abi-result-numbers (ppc-abi))))
    (:frame         (getf (ppc-frame) arg))
    (:frame-neg-ds  (logand (ash (- (getf (ppc-frame) :size)) -2) #x3FFF))
    (:lr-ds         (ash (getf (ppc-frame) :lr-off) -2))
    (:cframe        (getf (ppc-call-frame) arg))
    (:cframe-neg-ds (logand (ash (- (getf (ppc-call-frame) :size)) -2) #x3FFF))))

(defconstant +ppc-r0+   0  "r0: volatile scratch / LR temp (RA=0 reads as 0 in addi/ld/std)")
(defconstant +ppc-sp+   (ppc-abi-val :reg :sp) "stack pointer (DEFABI :sp)")
(defconstant +ppc-toc+  (ppc-abi-val :reserved :toc) "TOC pointer (DEFABI :reserved :toc)")
(defconstant +ppc-a0+   (ppc-abi-val :arg 0) "arg0 (DEFABI :args)")
(defconstant +ppc-a1+   (ppc-abi-val :arg 1) "arg1 (DEFABI :args)")
(defconstant +ppc-a2+   (ppc-abi-val :arg 2) "arg2 (DEFABI :args)")
(defconstant +ppc-ret0+ (ppc-abi-val :result 0) "integer return register (DEFABI :results)")
(defconstant +ppc-t2+   (ppc-abi-val :arg 3) "volatile scratch (chain record in linked exits / probe stub)")
(defconstant +ppc-t3+   (ppc-abi-val :arg 4) "volatile scratch (link cell in linked exits / probe stub)")
(defconstant +ppc-t4+   (ppc-abi-val :arg 5) "volatile scratch (preloaded guest PC / tag)")
(defconstant +ppc-t5+   (ppc-abi-val :arg 6) "volatile scratch (table base / temp)")
(defconstant +ppc-t6+   (ppc-abi-val :arg 7) "volatile scratch (index / mask / temp)")
(defconstant +ppc-ip0+  11 "r11: emitter scratch 0 (also probe stub return value)")
(defconstant +ppc-ip1+  12 "r12: emitter scratch 1 (ELFv2 entry-reg)")
(defconstant +ppc-tls+  (ppc-abi-val :reserved :tls) "thread pointer (DEFABI :reserved :tls)")

(defconstant +ppc-spr-lr+  256 "encoded SPR field for LR (8)")
(defconstant +ppc-spr-ctr+ 288 "encoded SPR field for CTR (9)")

(defconstant +ppc-bo-true+  12 "BO: branch if CR[BI] == 1")
(defconstant +ppc-bo-false+  4 "BO: branch if CR[BI] == 0")
(defconstant +ppc-bi-lt+     0 "CR0[LT]")
(defconstant +ppc-bi-gt+     1 "CR0[GT]")
(defconstant +ppc-bi-eq+     2 "CR0[EQ]")

(defmacro ppc-host-fact (key) (ppc-host-call key))
(defconstant +ppc-frame-size+         (ppc-abi-val :frame :size))
(defconstant +ppc-frame-neg-ds+       (ppc-abi-val :frame-neg-ds))
(defconstant +ppc-lr-caller-off+      (ppc-abi-val :frame :lr-caller-off))
(defconstant +ppc-lr-restore-ds+      (ppc-abi-val :lr-ds))
(defconstant +ppc-toc-save-slot+      (ppc-abi-val :frame :toc-save))
(defconstant +ppc-vscratch-slot+      (ppc-abi-val :frame :extra-base)
  "16-byte-aligned frame byte offset for VMX kit_u128 and scalar FP transfers")
(defconstant +ppc-chain-slot+         (+ (ppc-abi-val :frame :extra-base) 16))
(defconstant +ppc-save-base+          (ppc-abi-val :frame :save-base))
(defconstant +ppc-arg-frame-size+     (ppc-abi-val :cframe :size))
(defconstant +ppc-arg-frame-neg-ds+   (ppc-abi-val :cframe-neg-ds))
(defconstant +ppc-arg-save-base+      (ppc-abi-val :cframe :save-base))
(defmacro rec-ppc-call-target ()
  "CTR and what else the ABI's callee needs, from the pointer in r12: a descriptor's entry, and its TOC in r2; or the
   pointer itself, the code's address, which stays in r12 for the callee to find its TOC"
  (let ((d (ppc-host-call :descriptor)))
    (if d
        `(progn (rec-ppc (ppcw ld :rt +ppc-r0+  :ra +ppc-ip1+ :ds ,(ash (getf d :entry) -2)))
                (rec-ppc (ppcw ld :rt +ppc-toc+ :ra +ppc-ip1+ :ds ,(ash (getf d :toc) -2)))
                (rec-ppc (ppcw mtspr :rs +ppc-r0+ :spr +ppc-spr-ctr+)))
        (progn
          (unless (= (abi-reg-number (ppc-abi) (ppc-host-call :entry-reg)) +ppc-ip1+)
            (error "the ABI ~S wants the entry in ~A, and a call has it in r~D" (ppc-abi)
                   (ppc-host-call :entry-reg) +ppc-ip1+))
          '(rec-ppc (ppcw mtspr :rs +ppc-ip1+ :spr +ppc-spr-ctr+))))))

;;; ---- MD-form shift/mask, branch, and cache/barrier helpers ------------------------------------------

(defun ppc-md6 (m)
  "encode 6-bit MD-form mb/me value M (0..63) as (m[0:4] << 1) | m[5]"
  (declare (type u8 m))
  (logior (ash (logand m 31) 1) (ldb (byte 1 5) m)))

(defun rec-ppc-sldi (ra rs n)
  "emit sldi RA, RS, N (rldicr ra, rs, N, 63 - N) for 0 <= N <= 63"
  (declare (type u8 ra rs n))
  (let ((me (- 63 n)))
    (declare (type u8 me))
    (rec-ppc (ppcw rldicr :rs rs :ra ra :sh (logand n 31) :sh5 (ldb (byte 1 5) n) :me (ppc-md6 me))))
  nil)

(defun rec-ppc-srdi (ra rs n)
  "emit srdi RA, RS, N (rldicl ra, rs, (64 - N) mod 64, N) for 0 <= N <= 63"
  (declare (type u8 ra rs n))
  (let ((sh (logand (- 64 n) 63)))
    (declare (type u8 sh))
    (rec-ppc (ppcw rldicl :rs rs :ra ra :sh (logand sh 31) :sh5 (ldb (byte 1 5) sh) :mb (ppc-md6 n))))
  nil)

(defun rec-ppc-clrldi (ra rs n)
  "emit clrldi RA, RS, N (rldicl ra, rs, 0, N): clear leftmost N bits (keep low 64 - N bits)"
  (declare (type u8 ra rs n))
  (rec-ppc (ppcw rldicl :rs rs :ra ra :sh 0 :sh5 0 :mb (ppc-md6 n)))
  nil)

(defun rec-ppc-b (d lk)
  "emit B (LK 0) or BL (LK 1) with signed byte offset D"
  (declare (type u64 d) (type u8 lk))
  (rec-ppc (ppcw b :li (ldb (byte 24 2) d) :aa 0 :lk lk))
  nil)

(defun rec-ppc-bc (bo bi d)
  "emit BC BO, BI, D (signed byte offset)"
  (declare (type u8 bo bi) (type u64 d))
  (rec-ppc (ppcw bc :bo bo :bi bi :bd (ldb (byte 14 2) d) :aa 0 :lk 0))
  nil)

(defun rec-ppc-bc-long (bo bi)
  "emit a +/-32 MiB conditional branch (bc <inverted>, +8; b 0) -> patch pos for rec-patch-rel32"
  (declare (type u8 bo bi))
  (rec-ppc-bc (if (= bo +ppc-bo-true+) +ppc-bo-false+ +ppc-bo-true+) bi 8)
  (rec-ppc-b 0 0)
  *rec-pos*)

(defun rec-ppc-lwsync ()
  "emit lwsync (sync L=1, acquire/release memory barrier)"
  (rec-ppc (logior (ppcw sync) (ash 1 21)))
  nil)

;; [PPCISA] Book II 1.7: none is kept; eieio, lwsync and sync
(define-rec-order :keeps ()
  :barriers (((:ss) 2 (rec-ppc (ppcw eieio)))
             ((:ll :ls :ss) 3 (rec-ppc-lwsync))
             ((:ll :ls :ss :sl) 9 (rec-ppc (ppcw sync)))))

(defun rec-ppc-emit-icache-sync (addr-reg)
  "emit PowerISA Book II Section 1.8 cross-thread cache-line sync for ADDR-REG:
   dcbst 0, r; sync; icbi 0, r; sync; isync (20 bytes; safe across both Cell PPU SMT threads)"
  (declare (type u8 addr-reg))
  (rec-ppc (ppcw dcbst :ra 0 :rb addr-reg))
  (rec-ppc (ppcw sync))
  (rec-ppc (ppcw icbi :ra 0 :rb addr-reg))
  (rec-ppc (ppcw sync))
  (rec-ppc (ppcw isync))
  nil)

;;; ---- moves and 64-bit constant materialization ------------------------------------------------------

(defun rec-mov (dst src)
  "host register DST = SRC (mr dst, src = or dst, src, src)"
  (declare (type u8 dst src))
  (unless (= dst src)
    (rec-ppc (ppcw or :rs src :ra dst :rb src)))
  nil)

(defun rec-mov-imm (r v)
  "materialize any 64-bit value V into register R compactly without clobbering any other register"
  (declare (type u8 r) (type u64 v))
  (cond
    ;; signed 16-bit: li r, v
    ((= v (wrap 64 (sext 16 v)))
     (rec-ppc (ppcw addi :rt r :ra 0 :si (ldb (byte 16 0) v))))
    ;; signed 32-bit: lis r, hi16 [; ori r, r, lo16]
    ((= v (wrap 64 (sext 32 v)))
     (let ((hi (ldb (byte 16 16) v)) (lo (ldb (byte 16 0) v)))
       (declare (type u32 hi lo))
       (rec-ppc (ppcw addis :rt r :ra 0 :si hi))
       (when (/= lo 0)
         (rec-ppc (ppcw ori :rs r :ra r :ui lo)))))
    ;; unsigned 32-bit (bit 31 set, upper 32 bits zero): li r, 0; oris r, r, hi16 [; ori r, r, lo16]
    ((= (ldb (byte 32 32) v) 0)
     (let ((hi (ldb (byte 16 16) v)) (lo (ldb (byte 16 0) v)))
       (declare (type u32 hi lo))
       (rec-ppc (ppcw addi :rt r :ra 0 :si 0))
       (when (/= hi 0)
         (rec-ppc (ppcw oris :rs r :ra r :ui hi)))
       (when (/= lo 0)
         (rec-ppc (ppcw ori :rs r :ra r :ui lo)))))
    ;; general 64-bit: load upper 32 bits, shift left 32, OR lower 32 bits
    (t
     (let ((w3 (ldb (byte 16 48) v))
           (w2 (ldb (byte 16 32) v))
           (w1 (ldb (byte 16 16) v))
           (w0 (ldb (byte 16 0)  v)))
       (declare (type u32 w3 w2 w1 w0))
       (if (and (= w3 0) (< w2 #x8000))
           (rec-ppc (ppcw addi :rt r :ra 0 :si w2))
           (progn
             (rec-ppc (ppcw addis :rt r :ra 0 :si w3))
             (when (/= w2 0)
               (rec-ppc (ppcw ori :rs r :ra r :ui w2)))))
       (rec-ppc-sldi r r 32)
       (when (/= w1 0)
         (rec-ppc (ppcw oris :rs r :ra r :ui w1)))
       (when (/= w0 0)
         (rec-ppc (ppcw ori :rs r :ra r :ui w0))))))
  nil)

(defun rec-ppc-imm64-fixed (r v)
  "materialize any 64-bit value V into register R in exactly 5 words (20 bytes) so rec-cell-repatch-at
   can rewrite the link cell address in place"
  (declare (type u8 r) (type u64 v))
  (rec-ppc (ppcw addis :rt r :ra 0 :si (ldb (byte 16 48) v)))
  (rec-ppc (ppcw ori   :rs r :ra r :ui (ldb (byte 16 32) v)))
  (rec-ppc-sldi r r 32)
  (rec-ppc (ppcw oris  :rs r :ra r :ui (ldb (byte 16 16) v)))
  (rec-ppc (ppcw ori   :rs r :ra r :ui (ldb (byte 16 0)  v)))
  nil)

;;; ---- state and guest memory accesses ----------------------------------------------------------------

(defun rec-ppc-base-mem (size load r base off)
  "load (LOAD 1, zero-extended) or store SIZE bytes (1/2/4/8) of register R at [BASE + OFF] (BASE =/= 0)"
  (declare (type u8 size load r base) (type u32 off))
  (if (and (< off 32768) (or (/= size 8) (= (logand off 3) 0)))
      (rec-ppc
       (if (= load 1)
           (case size
             (1 (ppcw lbz :rt r :ra base :d off))
             (2 (ppcw lhz :rt r :ra base :d off))
             (4 (ppcw lwz :rt r :ra base :d off))
             (t (ppcw ld  :rt r :ra base :ds (ash off -2))))
           (case size
             (1 (ppcw stb :rs r :ra base :d off))
             (2 (ppcw sth :rs r :ra base :d off))
             (4 (ppcw stw :rs r :ra base :d off))
             (t (ppcw std :rs r :ra base :ds (ash off -2))))))
      (let ((addr (if (or (= base +ppc-ip0+) (and (= load 0) (= r +ppc-ip0+))) +ppc-ip1+ +ppc-ip0+)))
        (declare (type u8 addr))
        (rec-mov-imm addr off)
        (rec-ppc (ppcw add :rt addr :ra base :rb addr))
        (rec-ppc-base-mem size load r addr 0)))
  nil)

(defun rec-ppc-ctx (size load r off)
  "load or store SIZE bytes (1/2/4/8) of register R at [context + OFF]"
  (declare (type u8 size load r) (type u32 off))
  (rec-ppc-base-mem size load r (rec-reg :context) off))

(defmacro ppc-narrow (dst src width)
  "zero-extend SRC's low WIDTH bits into DST"
  (let ((vd (gensym "D")) (vs (gensym "S")) (vw (gensym "W")))
    `(let ((,vd ,dst) (,vs ,src) (,vw ,width))
       (declare (type u8 ,vd ,vs ,vw))
       (if (>= ,vw 64)
           (rec-mov ,vd ,vs)
           (rec-ppc-clrldi ,vd ,vs (- 64 ,vw))))))

(defmacro ppc-insert (dst src pos width)
  "insert SRC's low WIDTH bits into DST starting at bit POS (uses +ppc-ip0+ as temp; DST/SRC =/= +ppc-ip0+)"
  (let ((vd (gensym "D")) (vs (gensym "S")) (vp (gensym "P")) (vw (gensym "W")))
    `(let* ((,vd ,dst) (,vs ,src) (,vp ,pos) (,vw ,width)
            (mask (ash (1- (ash 1 ,vw)) ,vp)))
       (declare (type u8 ,vd ,vs ,vp ,vw) (type u64 mask))
       (rec-mov-imm +ppc-ip0+ (wrap 64 (lognot mask)))
       (rec-ppc (ppcw and :rs ,vd :ra ,vd :rb +ppc-ip0+))
       (if (< ,vw 64)
           (rec-ppc-clrldi +ppc-ip0+ ,vs (- 64 ,vw))
           (rec-mov +ppc-ip0+ ,vs))
       (when (> ,vp 0)
         (rec-ppc-sldi +ppc-ip0+ +ppc-ip0+ ,vp))
       (rec-ppc (ppcw or :rs ,vd :ra ,vd :rb +ppc-ip0+)))))

(define-rec-state rec-ppc-ctx ppc-narrow ppc-insert +ppc-ip0+ +ppc-ip1+)

(defun rec-ppc-mem (load width r addr)
  "load (LOAD 1, zero-extended) or store WIDTH bits (8/16/32/64) of R at [membase + ADDR] (native big-endian)"
  (declare (type u8 load width r addr))
  (let ((mb (rec-reg :membase)))
    (declare (type u8 mb))
    (rec-ppc
     (if (= load 1)
         (case width
           (8  (ppcw lbzx :rt r :ra mb :rb addr))
           (16 (ppcw lhzx :rt r :ra mb :rb addr))
           (32 (ppcw lwzx :rt r :ra mb :rb addr))
           (t  (ppcw ldx  :rt r :ra mb :rb addr)))
         (case width
           (8  (ppcw stbx :rs r :ra mb :rb addr))
           (16 (ppcw sthx :rs r :ra mb :rb addr))
           (32 (ppcw stwx :rs r :ra mb :rb addr))
           (t  (ppcw stdx :rs r :ra mb :rb addr))))))
  nil)

(defun rec-ppc-mem-le (load width r addr)
  "load (LOAD 1, zero-extended) or store WIDTH bits (8/16/32/64) of R at [membase + ADDR] byte-reversed (LE);
   uses 32-bit lwbrx/stwbrx pairs for 64-bit so PowerPC 970 (ISA 2.02, qemu-ppc64 -cpu 970, no ldbrx/stdbrx)
   runs it too (Cell PPU supports both ldbrx and stdbrx natively; probed on real PS3 silicon, 2026-12-22)"
  (declare (type u8 load width r addr))
  (let ((mb (rec-reg :membase)))
    (declare (type u8 mb))
    (if (= width 64)
        (if (= load 1)
            (progn
              (rec-ppc (ppcw add :rt +ppc-ip0+ :ra mb :rb addr))
              (rec-ppc (ppcw lwbrx :rt r :ra 0 :rb +ppc-ip0+))
              (rec-ppc (ppcw addi :rt +ppc-ip0+ :ra +ppc-ip0+ :si 4))
              (rec-ppc (ppcw lwbrx :rt +ppc-ip1+ :ra 0 :rb +ppc-ip0+))
              (rec-ppc (ppcw rldimi :rs +ppc-ip1+ :ra r :sh 0 :sh5 1 :mb 0 :rc 0)))
            (progn
              (rec-ppc (ppcw add :rt +ppc-ip0+ :ra mb :rb addr))
              (rec-ppc (ppcw stwbrx :rs r :ra 0 :rb +ppc-ip0+))
              (rec-ppc-srdi +ppc-ip1+ r 32)
              (rec-ppc (ppcw addi :rt +ppc-ip0+ :ra +ppc-ip0+ :si 4))
              (rec-ppc (ppcw stwbrx :rs +ppc-ip1+ :ra 0 :rb +ppc-ip0+))))
        (rec-ppc
         (if (= load 1)
             (case width
               (8  (ppcw lbzx  :rt r :ra mb :rb addr))
               (16 (ppcw lhbrx :rt r :ra mb :rb addr))
               (t  (ppcw lwbrx :rt r :ra mb :rb addr)))
             (case width
               (8  (ppcw stbx   :rs r :ra mb :rb addr))
               (16 (ppcw sthbrx :rs r :ra mb :rb addr))
               (t  (ppcw stwbrx :rs r :ra mb :rb addr)))))))
  nil)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun rec-space-wide-access-forms (bits)
    "PPC64 wide-space memory access helper expanded by space.lisp's DEFINE-REC-WIDE-SPACE"
    (declare (ignore bits))
    '(defun rec-ppc-space (load width r addr)
       "load (LOAD 1) or store WIDTH bits of register R at [membase + ADDR]"
       (declare (type u8 load width r addr))
       (rec-ppc-mem load width r addr))))

;;; ---- branches inside the block ----------------------------------------------------------------------

(defun rec-emit-jmp (target)
  "unconditional jump to TARGET offset in *rec-code*"
  (declare (type u32 target))
  (rec-ppc-b (wrap 64 (- target *rec-pos*)) 0))

(defun rec-ppc-branch-overflow (p target opc)
  "say that a PPC64 branch displacement in REC-PATCH-REL32 is out of range (or not B/BC) and stop
   the run (an index past *rec-code*'s end: lowered code has no other error)"
  (declare (type u32 p target) (type u8 opc))
  (host-write-string "rec: PPC64 branch (opc ")
  (host-write-udec opc)
  (host-write-string ") at ")
  (host-write-hex p 8)
  (host-write-string " to ")
  (host-write-hex target 8)
  (host-write-string " is out of range")
  (host-newline)
  (setf (aref *rec-code* (+ (length *rec-code*) opc)) 0)
  nil)

(defun rec-ppc-branch-ok-p (opc p target)
  "1 when PPC64 B (opc 18, +/-32 MiB) or BC (opc 16, +/-32 KiB) at P reaches TARGET, else 0"
  (declare (type u8 opc) (type u32 p target))
  (let ((far (if (>= target p) (- target p) (- p target)))
        (room (if (= opc 18) #x2000000 #x8000)))
    (declare (type u64 far room))
    (if (or (and (/= opc 18) (/= opc 16))
            (/= (logand far 3) 0)
            (> far room)
            (and (= far room) (>= target p)))
        0
        1)))

(defun rec-patch-rel32 (at)
  "patch the B (opcode 18, +/-32 MiB) or BC (opcode 16, +/-32 KiB) ending at AT to branch to *rec-pos*"
  (declare (type u32 at))
  (let* ((p (- at 4))
         (target *rec-pos*)
         (w (logior (ash (aref *rec-code* p) 24)
                    (ash (aref *rec-code* (+ p 1)) 16)
                    (ash (aref *rec-code* (+ p 2)) 8)
                    (aref *rec-code* (+ p 3))))
         (opc (ldb (byte 6 26) w))
         (d (wrap 64 (- target p))))
    (declare (type u32 p target) (type u64 w d) (type u8 opc))
    (when (= (rec-ppc-branch-ok-p opc p target) 0)
      (rec-ppc-branch-overflow p target opc))
    (setq w (if (= opc 18)
                (logior (logand w #xFC000003) (ash (ldb (byte 24 2) d) 2))
                (logior (logand w #xFFFF0003) (ash (ldb (byte 14 2) d) 2))))
    (setf (aref *rec-code* p)       (ldb (byte 8 24) w)
          (aref *rec-code* (+ p 1)) (ldb (byte 8 16) w)
          (aref *rec-code* (+ p 2)) (ldb (byte 8 8)  w)
          (aref *rec-code* (+ p 3)) (ldb (byte 8 0)  w)))
  nil)

(defmacro ppc-skip () '(rec-ppc-b 0 0))

;;; ---- the frame (derived from DEFABI: ppc64-elf 272 bytes, ppc64-elfv2 192 bytes) --------------------

(defmacro rec-ppc-emit-callee-saves (store-p)
  "emit STD (STORE-P true) or LD for every callee-saved register in DEFABI at its derived frame offset"
  (let* ((lay (ppc-frame))
         (base (getf lay :save-base))
         (step (getf lay :slot-bytes))
         (regs (getf lay :save-regs)))
    `(progn
       ,@(loop for r in regs
               for off from base by step
               collect (if store-p
                           `(rec-ppc (ppcw std :rs ,r :ra +ppc-sp+ :ds ,(ash off -2)))
                           `(rec-ppc (ppcw ld  :rt ,r :ra +ppc-sp+ :ds ,(ash off -2))))))))

(defun rec-emit-pops ()
  "restore callee-saved registers and LR, and release the ABI stack frame"
  (rec-ppc-emit-callee-saves nil)
  (rec-ppc (ppcw ld :rt +ppc-r0+ :ra +ppc-sp+ :ds +ppc-lr-restore-ds+))
  (rec-ppc (ppcw mtspr :rs +ppc-r0+ :spr +ppc-spr-lr+))
  (rec-ppc (ppcw addi :rt +ppc-sp+ :ra +ppc-sp+ :si +ppc-frame-size+))
  nil)

(defun rec-emit-epilogue ()
  (when (= *rec-chain* 1)
    (rec-ppc (ppcw ld :rt +ppc-ip0+ :ra +ppc-sp+ :ds (ash +ppc-chain-slot+ -2)))
    (rec-ppc (ppcw lwz :rt +ppc-ip1+ :ra +ppc-ip0+ :d 0))
    (rec-ppc (ppcw add :rt +ppc-ret0+ :ra +ppc-ret0+ :rb +ppc-ip1+))
    (rec-ppc-clrldi +ppc-ret0+ +ppc-ret0+ 32))
  (rec-emit-pops)
  (rec-ppc (ppcw bclr :bo 20 :bi 0 :bh 0 :lk 0))
  nil)

(defmacro rec-ppc-chain-entry-off ()
  "exact byte offset from a chained PPC64 block's C entry to its post-prologue chain entry"
  (let* ((abi (ppc-abi))
         (args (abi-arg-numbers abi))
         (nwords (+ 4 (length (getf (ppc-frame) :save-regs))))
         (ctx (first (regmap-numbers :context)))
         (mem (first (regmap-numbers-opt :membase))))
    (+ (* 4 nwords)
       (if (eql ctx (first args)) 0 4)
       (if (or (null mem) (eql mem (second args))) 0 4))))

(defconstant +rec-chain-entry-off+ (rec-ppc-chain-entry-off)
  "byte offset from a chained PPC64 block's C entry to its post-prologue chain entry")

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
    (rec-ppc (ppcw mfspr :rt +ppc-r0+ :spr +ppc-spr-lr+))
    (rec-ppc (ppcw std :rs +ppc-r0+ :ra +ppc-sp+ :ds (ash +ppc-lr-caller-off+ -2)))
    (rec-ppc (ppcw stdu :rs +ppc-sp+ :ra +ppc-sp+ :ds +ppc-frame-neg-ds+))
    (rec-ppc-emit-callee-saves t)
    (when (= *rec-chain* 1)
      (rec-ppc (ppcw std :rs +ppc-a2+ :ra +ppc-sp+ :ds (ash +ppc-chain-slot+ -2))))
    (rec-mov (rec-reg :context) +ppc-a0+)
    (rec-mov (rec-reg :membase) +ppc-a1+)
    (when (= *rec-aot* 1)
      (setq *rec-aot-save-k* (- *rec-pos* entry)))
    (rec-prologue-finish entry)))

;;; ---- direct block-to-block linking, cell repatch, and table probe -----------------------------------

(defun rec-cell-repatch-at (imm-pos cell)
  "rewrite the 5-word fixed imm64 sequence ending at IMM-POS in *rec-code* to CELL's host address"
  (declare (type u32 imm-pos cell))
  (let ((saved *rec-pos*))
    (declare (type u32 saved))
    (setq *rec-pos* (- imm-pos 20))
    (rec-ppc-imm64-fixed +ppc-t3+ (host-code-link-at cell))
    (setq *rec-pos* saved))
  nil)

(defun rec-ppc-record-add (base off v sub)
  "add V (or subtract when SUB is 1) to the u32 chain record field at [BASE + OFF] (clobbers ip0/ip1)"
  (declare (type u8 base sub) (type u32 off v))
  (rec-ppc (ppcw lwz :rt +ppc-ip0+ :ra base :d off))
  (let ((d (if (= sub 1) (wrap 64 (- (wrap 64 v))) (wrap 64 v))))
    (declare (type u64 d))
    (if (and (>= (sext 64 d) -32768) (<= (sext 64 d) 32767))
        (rec-ppc (ppcw addi :rt +ppc-ip0+ :ra +ppc-ip0+ :si (ldb (byte 16 0) d)))
        (progn
          (rec-mov-imm +ppc-ip1+ d)
          (rec-ppc (ppcw add :rt +ppc-ip0+ :ra +ppc-ip0+ :rb +ppc-ip1+)))))
  (rec-ppc (ppcw stw :rs +ppc-ip0+ :ra base :d off))
  nil)

(defun rec-emit-chain-add-native (delta)
  "credit DELTA native instructions to the chain record on an early exit"
  (declare (type u32 delta))
  (rec-ppc (ppcw ld :rt +ppc-t2+ :ra +ppc-sp+ :ds (ash +ppc-chain-slot+ -2)))
  (rec-ppc-record-add +ppc-t2+ 16 delta 0))

(defmacro ppc-link-epoch-page (off)
  `(progn
     (rec-ppc (ppcw lbz :rt +ppc-t6+ :ra +ppc-t3+ :d ,off))
     (rec-ppc-sldi +ppc-t6+ +ppc-t6+ 3)
     (rec-ppc (ppcw ldx :rt +ppc-t6+ :ra +ppc-t5+ :rb +ppc-t6+))
     (rec-ppc (ppcw cmpl :bf 0 :l 1 :ra +ppc-ip1+ :rb +ppc-t6+))
     (rec-ppc-bc +ppc-bo-true+ +ppc-bi-lt+ 0)
     *rec-pos*))

(defun rec-probe-stub-write-at (tags entries lens hooks base shift bits)
  "PPC64 table probe stub in *rec-code* from 0 -> its length: keeps r6 (+ppc-t2+, chain record) and
   r7 (+ppc-t3+, cell), returns target block entry host address in r11 (+ppc-ip0+) or 0 on miss,
   with PowerPC lwsync acquire fence after tag load"
  (declare (type u64 tags entries lens hooks base) (type u8 shift bits))
  (setq *rec-pos* 0)
  (let ((loop 0) (found 0) (empty 0) (hooked 0) (unfit 0))
    (declare (type u32 loop found empty hooked unfit))
    ;; r8 (+ppc-t4+): key = guest pc; r4 (+ppc-a1+): home slot
    (rec-ppc-ctx (if (= *rec-pc-bytes* 8) 8 4) 1 +ppc-t4+ (rec-pc-off))
    (if (= shift 0)
        (rec-mov +ppc-a1+ +ppc-t4+)
        (rec-ppc-srdi +ppc-a1+ +ppc-t4+ shift))
    (rec-mov-imm +ppc-t5+ #x9E3779B97F4A7C15)
    (rec-ppc (ppcw mulld :rt +ppc-a1+ :ra +ppc-a1+ :rb +ppc-t5+))
    (rec-ppc-srdi +ppc-a1+ +ppc-a1+ (- 64 bits))
    ;; r8: tag = key + 1; r9 (+ppc-t5+): tags base
    (rec-ppc (ppcw addi :rt +ppc-t4+ :ra +ppc-t4+ :si 1))
    (rec-mov-imm +ppc-t5+ tags)
    (setq loop *rec-pos*)
    (rec-ppc-sldi +ppc-t6+ +ppc-a1+ 3)
    (rec-ppc (ppcw ldx :rt +ppc-ip1+ :ra +ppc-t5+ :rb +ppc-t6+))
    ;; acquire ordering against host_rec_tag_set release store
    (rec-ppc-lwsync)
    (rec-ppc (ppcw cmp :bf 0 :l 1 :ra +ppc-ip1+ :rb +ppc-t4+))
    (rec-ppc-bc +ppc-bo-true+ +ppc-bi-eq+ 0)
    (setq found *rec-pos*)
    (rec-ppc (ppcw cmpi :bf 0 :l 1 :ra +ppc-ip1+ :si 0))
    (rec-ppc-bc +ppc-bo-true+ +ppc-bi-eq+ 0)
    (setq empty *rec-pos*)
    (rec-ppc (ppcw addi :rt +ppc-a1+ :ra +ppc-a1+ :si 1))
    (rec-mov-imm +ppc-t6+ (- (ash 1 bits) 1))
    (rec-ppc (ppcw and :rs +ppc-a1+ :ra +ppc-a1+ :rb +ppc-t6+))
    (rec-emit-jmp loop)
    (rec-patch-rel32 found)
    ;; no hook; 0 < len <= left (unsigned 32-bit: len - 1 < left)
    (rec-mov-imm +ppc-t5+ hooks)
    (rec-ppc (ppcw lbzx :rt +ppc-ip1+ :ra +ppc-t5+ :rb +ppc-a1+))
    (rec-ppc (ppcw cmpi :bf 0 :l 1 :ra +ppc-ip1+ :si 0))
    (rec-ppc-bc +ppc-bo-false+ +ppc-bi-eq+ 0)
    (setq hooked *rec-pos*)
    (rec-mov-imm +ppc-t5+ lens)
    (rec-ppc (ppcw lbzx :rt +ppc-ip1+ :ra +ppc-t5+ :rb +ppc-a1+))
    (rec-ppc (ppcw addi :rt +ppc-ip1+ :ra +ppc-ip1+ :si (ldb (byte 16 0) -1)))
    (rec-ppc (ppcw lwz :rt +ppc-t5+ :ra +ppc-t2+ :d 4))
    (rec-ppc (ppcw cmpl :bf 0 :l 0 :ra +ppc-ip1+ :rb +ppc-t5+))
    (rec-ppc-bc +ppc-bo-false+ +ppc-bi-lt+ 0)
    (setq unfit *rec-pos*)
    ;; ip0: base + entries[a1], increment chain->probed at [t2 + 36]
    (rec-mov-imm +ppc-t5+ entries)
    (rec-ppc-sldi +ppc-t6+ +ppc-a1+ 2)
    (rec-ppc (ppcw lwzx :rt +ppc-ip0+ :ra +ppc-t5+ :rb +ppc-t6+))
    (rec-mov-imm +ppc-t5+ base)
    (rec-ppc (ppcw add :rt +ppc-ip0+ :ra +ppc-t5+ :rb +ppc-ip0+))
    (rec-ppc (ppcw lwz :rt +ppc-t5+ :ra +ppc-t2+ :d 36))
    (rec-ppc (ppcw addi :rt +ppc-t5+ :ra +ppc-t5+ :si 1))
    (rec-ppc (ppcw stw :rs +ppc-t5+ :ra +ppc-t2+ :d 36))
    (rec-ppc (ppcw bclr :bo 20 :bi 0 :bh 0 :lk 0))
    ;; miss: ip0 = 0
    (rec-patch-rel32 empty)
    (rec-patch-rel32 hooked)
    (rec-patch-rel32 unfit)
    (rec-ppc (ppcw addi :rt +ppc-ip0+ :ra 0 :si 0))
    (rec-ppc (ppcw bclr :bo 20 :bi 0 :bh 0 :lk 0)))
  *rec-pos*)

(define-rec-link-helpers :write-from-at t)

(defun rec-emit-link-probe (hit)
  "call PPC64 table probe stub; jump to HIT if entry in ip0 (+ppc-ip0+) is nonzero"
  (declare (type u32 hit))
  (rec-mov-imm +ppc-ip0+ *rec-probe-stub*)
  (rec-ppc (ppcw mtspr :rs +ppc-ip0+ :spr +ppc-spr-ctr+))
  (rec-ppc (ppcw bcctr :bo 20 :bi 0 :bh 0 :lk 1))
  (rec-ppc (ppcw cmpi :bf 0 :l 1 :ra +ppc-ip0+ :si 0))
  (rec-ppc-bc +ppc-bo-false+ +ppc-bi-eq+ (wrap 64 (- hit *rec-pos*)))
  nil)

(defun rec-emit-link (n cost)
  "PPC64 linked block exit (2-way inline cache, direct post-prologue chain jump, optional table probe):
   r6 (+ppc-t2+) = chain record, r7 (+ppc-t3+) = cell, r11 (+ppc-ip0+) = target entry, r8 (+ppc-t4+) = guest PC"
  (declare (type u32 n cost))
  (emit-rec-two-way-link
    :begin (progn
             (rec-ppc (ppcw ld :rt +ppc-t2+ :ra +ppc-sp+ :ds (ash +ppc-chain-slot+ -2)))
             (rec-ppc-record-add +ppc-t2+ 0 n 0)
             (rec-ppc-record-add +ppc-t2+ 4 cost 1)
             (rec-ppc-record-add +ppc-t2+ 16 *rec-native-before* 0))
    :zero-ret (rec-ppc (ppcw addi :rt +ppc-a0+ :ra 0 :si 0))
    :load-cell (rec-ppc-imm64-fixed +ppc-t3+ (host-code-link-at *rec-cell-now*))
    :guard-byte (progn
                  (rec-ppc-ctx 1 1 +ppc-ip0+ *rec-chain-guard*)
                  (rec-ppc (ppcw cmpi :bf 0 :l 1 :ra +ppc-ip0+ :si 0))
                  (rec-ppc-bc +ppc-bo-false+ +ppc-bi-eq+ 0)
                  *rec-pos*)
    :step-inst (progn
                 (rec-ppc (ppcw lwz :rt +ppc-ip0+ :ra +ppc-t2+ :d 40))
                 (rec-ppc-sldi +ppc-ip0+ +ppc-ip0+ (if (= *rec-link-ways* 2) 6 5))
                 (rec-ppc (ppcw add :rt +ppc-t3+ :ra +ppc-t3+ :rb +ppc-ip0+)))
    :load-pc (progn
               (rec-ppc-ctx (if (= *rec-pc-bytes* 8) 8 4) 1 +ppc-t4+ (rec-pc-off))
               (when (>= *rec-link-ctx-off* 0)
                 (rec-ppc-ctx 8 1 +ppc-ip0+ *rec-link-ctx-off*)
                 (rec-ppc (ppcw xor :rs +ppc-t4+ :ra +ppc-t4+ :rb +ppc-ip0+))))
    :load-entry-zero (progn
                       (rec-ppc (ppcw ld :rt +ppc-ip0+ :ra +ppc-t3+ :ds 0))
                       (rec-ppc (ppcw cmpi :bf 0 :l 1 :ra +ppc-ip0+ :si 0))
                       (rec-ppc-bc +ppc-bo-true+ +ppc-bi-eq+ 0)
                       *rec-pos*)
    :test-key (progn
                (rec-ppc (ppcw ld :rt +ppc-ip1+ :ra +ppc-t3+ :ds 2))
                (rec-ppc (ppcw cmp :bf 0 :l 1 :ra +ppc-ip1+ :rb +ppc-t4+))
                (rec-ppc-bc +ppc-bo-false+ +ppc-bi-eq+ 0)
                *rec-pos*)
    :epoch-prep (progn
                  (rec-ppc (ppcw ld :rt +ppc-ip1+ :ra +ppc-t3+ :ds 6))
                  (rec-ppc (ppcw ld :rt +ppc-t5+ :ra +ppc-t2+ :ds 12)))
    :epoch-page ppc-link-epoch-page
    :test-short (progn
                  (rec-ppc (ppcw lwz :rt +ppc-ip1+ :ra +ppc-t3+ :d 16))
                  (rec-ppc (ppcw lwz :rt +ppc-t5+ :ra +ppc-t2+ :d 4))
                  (rec-ppc (ppcw cmpl :bf 0 :l 0 :ra +ppc-t5+ :rb +ppc-ip1+))
                  (rec-ppc-bc +ppc-bo-true+ +ppc-bi-lt+ 0)
                  *rec-pos*)
    :emit-hit (progn
                (rec-ppc (ppcw addi :rt +ppc-ip0+ :ra +ppc-ip0+ :si +rec-chain-entry-off+))
                (rec-ppc (ppcw mtspr :rs +ppc-ip0+ :spr +ppc-spr-ctr+))
                (rec-ppc (ppcw bcctr :bo 20 :bi 0 :bh 0 :lk 0)))
    :advance-way1 (rec-ppc (ppcw addi :rt +ppc-t3+ :ra +ppc-t3+ :si 32))
    :store-missed (rec-ppc (ppcw std :rs +ppc-t3+ :ra +ppc-t2+ :ds 2))
    :probe (rec-emit-link-probe hit))
  nil)

;;; ---- scalar host protocol, exits, traps, seeds and calls --------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun rec-host-fp-reset-word () 0)
  (defun rec-host-fp-mode-entry-bytes () 0))
(defun rec-fp-reset-word () 0)
(defun rec-fp-mode-load (word) (declare (type u32 word) (ignore word)) nil)

(defun rec-vtrap-check (r)
  "branch (+/-32 MiB via branch-around-B) to fallback when any bit of 128-bit VMX register R is nonzero -> patch pos"
  (declare (type u8 r))
  (rec-ppc (ppcw addi :rt +ppc-ip0+ :ra 0 :si +ppc-vscratch-slot+))
  (rec-ppc (ppcw stvx :vd r :ra +ppc-sp+ :rb +ppc-ip0+))
  (rec-ppc (ppcw ld :rt +ppc-ip0+ :ra +ppc-sp+ :ds (ash +ppc-vscratch-slot+ -2)))
  (rec-ppc (ppcw ld :rt +ppc-ip1+ :ra +ppc-sp+ :ds (ash (+ +ppc-vscratch-slot+ 8) -2)))
  (rec-ppc (ppcw or :rs +ppc-ip0+ :ra +ppc-ip0+ :rb +ppc-ip1+ :rc 0))
  (rec-ppc (ppcw cmpi :bf 0 :l 1 :ra +ppc-ip0+ :si 0))
  (rec-ppc-bc-long +ppc-bo-false+ +ppc-bi-eq+))
(define-rec-block-exit 3 ppc-skip)

(defun rec-seed-check (off mask set)
  "test masked field at [context + OFF]; branch (+/-32 MiB via branch-around-B) if not equal to seed
   (SET 1: all ones, SET 0: all zeros) -> patch pos"
  (declare (type u32 off mask) (type u8 set))
  (rec-flush-dirty)
  (rec-fp-restore-chain)
  (rec-ppc-ctx 4 1 +ppc-ip1+ off)
  (rec-mov-imm +ppc-ip0+ mask)
  (rec-ppc (ppcw and :rs +ppc-ip1+ :ra +ppc-ip1+ :rb +ppc-ip0+))
  (if (= set 1)
      (rec-ppc (ppcw cmp :bf 0 :l 0 :ra +ppc-ip1+ :rb +ppc-ip0+))
      (rec-ppc (ppcw cmpi :bf 0 :l 0 :ra +ppc-ip1+ :si 0)))
  (rec-ppc-bc-long +ppc-bo-false+ +ppc-bi-eq+))

(defun rec-trap-check (r)
  "branch (+/-32 MiB via branch-around-B) to fallback when low 32 bits of R /= 0 -> patch pos"
  (declare (type u8 r))
  (rec-ppc (ppcw cmpi :bf 0 :l 0 :ra r :si 0))
  (rec-ppc-bc-long +ppc-bo-false+ +ppc-bi-eq+))

(defun rec-cond-skip (r)
  "branch (+/-32 MiB via branch-around-B) past instruction body when low 32 bits of R = 0 -> patch pos"
  (declare (type u8 r))
  (rec-ppc (ppcw cmpi :bf 0 :l 0 :ra r :si 0))
  (rec-ppc-bc-long +ppc-bo-true+ +ppc-bi-eq+))

;;; ---- addresses, branches and memory of a guest with delay slots (mips.lisp) ---------------------------

(defun rec-mov-u32 (dst src)
  "DST = SRC's low 32 bits, zero-extended"
  (declare (type u8 dst src))
  (rec-ppc-clrldi dst src 32))

(defun rec-emit-mask-u32 (dst src mask)
  "DST = SRC & MASK, a 32-bit mask (clobbers ip0 unless MASK is a run of low ones)"
  (declare (type u8 dst src) (type u32 mask))
  (if (and (> mask 0) (= (logand mask (+ mask 1)) 0))
      (rec-ppc-clrldi dst src (- 64 (integer-length mask)))
      (progn (rec-mov-imm +ppc-ip0+ mask)
             (rec-ppc (ppcw and :rs src :ra dst :rb +ppc-ip0+))))
  nil)

(defun rec-emit-cmp-u32-branch (r imm cond)
  "branch out when R's low 32 bits, unsigned, stand to IMM as COND says (0: <, 1: >=, 2: >) -> patch pos"
  (declare (type u8 r cond) (type u32 imm))
  (if (< imm #x10000)
      (rec-ppc (ppcw cmpli :bf 0 :l 0 :ra r :ui imm))
      (progn (rec-mov-imm +ppc-ip0+ imm)
             (rec-ppc (ppcw cmpl :bf 0 :l 0 :ra r :rb +ppc-ip0+))))
  (case cond
    (0 (rec-ppc-bc-long +ppc-bo-true+ +ppc-bi-lt+))
    (1 (rec-ppc-bc-long +ppc-bo-false+ +ppc-bi-lt+))
    (t (rec-ppc-bc-long +ppc-bo-true+ +ppc-bi-gt+))))

(defun rec-emit-sext32-guard (k0 k1)
  "branch out unless K0 holds a sign-extended 32-bit value (K1 clobbered) -> patch pos"
  (declare (type u8 k0 k1))
  (rec-ppc (ppcw extsw :rs k0 :ra k1))
  (rec-ppc (ppcw cmp :bf 0 :l 1 :ra k0 :rb k1))
  (rec-ppc-bc-long +ppc-bo-false+ +ppc-bi-eq+))

(defun rec-emit-range-guard (dst src mask base limit inclusive)
  "DST = (SRC & MASK) - BASE in 32 bits; branch out unless DST < LIMIT (INCLUSIVE 1: <= LIMIT) -> patch pos"
  (declare (type u8 dst src inclusive) (type u32 mask base limit))
  (rec-emit-mask-u32 dst src mask)
  (unless (= base 0)
    (rec-mov-imm +ppc-ip0+ (wrap 32 (- base)))
    (rec-ppc (ppcw add :rt dst :ra dst :rb +ppc-ip0+))
    (rec-mov-u32 dst dst))
  (rec-emit-cmp-u32-branch dst limit (if (= inclusive 1) 2 1)))

(defun rec-emit-test-u32-nz (r mask)
  "branch out when R & MASK is not 0 -> patch pos"
  (declare (type u8 r) (type u32 mask))
  (rec-mov-imm +ppc-ip1+ mask)
  (rec-ppc (ppcw and :rs r :ra +ppc-ip1+ :rb +ppc-ip1+ :rc 1))
  (rec-ppc-bc-long +ppc-bo-false+ +ppc-bi-eq+))

(defun rec-emit-state-branch-zero (off width nz)
  "branch when the WIDTH-bit state slot at OFF is 0 (NZ 1: is not) -> patch pos"
  (declare (type u32 off) (type u8 width nz))
  (rec-ppc-ctx (rec-slot-bytes width) 1 +ppc-ip1+ off)
  (rec-ppc (ppcw cmpi :bf 0 :l 1 :ra +ppc-ip1+ :si 0))
  (rec-ppc-bc-long (if (= nz 1) +ppc-bo-false+ +ppc-bo-true+) +ppc-bi-eq+))

(defun rec-emit-end-pc-step (r bytes mask)
  "R = R + BYTES in 32 bits, and with MASK when it is not 0"
  (declare (type u8 r bytes) (type u32 mask))
  (rec-ppc (ppcw addi :rt r :ra r :si bytes))
  (rec-mov-u32 r r)
  (unless (= mask 0) (rec-emit-mask-u32 r r mask))
  nil)

(defun rec-emit-branch-taken (r off indirect)
  "R = whether the branch is taken: the condition in the 32-bit state slot at OFF, 1 for a register jump (INDIRECT 1)"
  (declare (type u8 r indirect) (type u32 off))
  (if (= indirect 1)
      (rec-mov-imm r 1)
      (rec-ppc-ctx 4 1 r off)))

(defun rec-emit-branch-select (r off target past indirect)
  "R = the pc after the slot: a register jump's (INDIRECT 1) in the slot at OFF, else TARGET when the condition there
   (0 or 1) holds and PAST when not, with no branch: PAST ^ ((TARGET ^ PAST) & -condition)"
  (declare (type u8 r indirect) (type u32 off target past))
  (rec-ppc-ctx 4 1 r off)
  (when (= indirect 0)
    (rec-ppc (ppcw neg :rt +ppc-ip1+ :ra r))
    (rec-mov-imm +ppc-ip0+ (logxor target past))
    (rec-ppc (ppcw and :rs +ppc-ip0+ :ra +ppc-ip1+ :rb +ppc-ip1+))
    (rec-mov-imm r past)
    (rec-ppc (ppcw xor :rs r :ra r :rb +ppc-ip1+)))
  nil)

(defun rec-emit-ram-read (width k0 k1 high bswap)
  "K0 = the WIDTH bits of guest memory at the offset K1, zero-extended (WIDTH 128: the high half to the state slot at
   HIGH): a little-endian guest's, which this host reads byte-reversed, or (BSWAP 1) a big-endian one's"
  (declare (type u32 width high) (type u8 k0 k1 bswap))
  (flet ((mem (w r)
           (declare (type u8 w r))
           (if (= bswap 1) (rec-ppc-mem 1 w r k1) (rec-ppc-mem-le 1 w r k1))))
    (if (= width 128)
        (progn (mem 64 k0)
               (rec-ppc (ppcw addi :rt k1 :ra k1 :si 8))
               (mem 64 k1)
               (rec-state-out high 64 k1))
        (mem width k0)))
  nil)

(defun rec-emit-ram-write (width v k1 high bswap)
  "store the low WIDTH bits of V in guest memory at the offset K1 (WIDTH 128: V's 64, then the state slot's at HIGH):
   as a little-endian guest has them, byte-reversed here, or (BSWAP 1) as a big-endian one"
  (declare (type u32 width high) (type u8 v k1 bswap))
  (flet ((mem (w r)
           (declare (type u8 w r))
           (if (= bswap 1) (rec-ppc-mem 0 w r k1) (rec-ppc-mem-le 0 w r k1))))
    (if (= width 128)
        (progn (mem 64 v)
               (rec-ppc-ctx 8 1 v high)
               (rec-ppc (ppcw addi :rt k1 :ra k1 :si 8))
               (mem 64 v))
        (mem width v)))
  nil)

(defun rec-emit-window-guard (dst src base size)
  "DST = (u32)(SRC - BASE); branch to window when DST < SIZE (unsigned) -> patch pos"
  (declare (type u8 dst src) (type u32 base size))
  (if (= base 0)
      (rec-mov-u32 dst src)
      (progn (rec-mov-imm +ppc-ip0+ (wrap 32 (- base)))
             (rec-ppc (ppcw add :rt dst :ra src :rb +ppc-ip0+))
             (rec-mov-u32 dst dst)))
  (rec-emit-cmp-u32-branch dst size 0))

(defun rec-emit-window-access (store width r idx base bswap)
  "read (STORE 0) or write (STORE 1) WIDTH bits of R at [membase + (u32)(IDX + BASE)];
   BSWAP 1 = big-endian guest (native BE on PPC64), BSWAP 0 = little-endian guest (byte-reversed)"
  (declare (type u8 store r idx bswap) (type u32 width) (type (signed-byte 32) base))
  (let ((b (wrap 32 base)))
    (declare (type u32 b))
    (if (= b 0)
        (rec-mov-u32 +ppc-ip0+ idx)
        (progn (rec-mov-imm +ppc-ip0+ b)
               (rec-ppc (ppcw add :rt +ppc-ip0+ :ra idx :rb +ppc-ip0+))
               (rec-mov-u32 +ppc-ip0+ +ppc-ip0+))))
  (if (= bswap 1)
      (rec-ppc-mem (if (= store 1) 0 1) width r +ppc-ip0+)
      (rec-ppc-mem-le (if (= store 1) 0 1) width r +ppc-ip0+))
  nil)

(defun rec-emit-code-line-check (addr base shift lines-addr k l)
  "branch out when the code-watch byte at LINES-ADDR + ((ADDR - BASE) >> SHIFT) is not 0 (K, L clobbered) -> patch pos"
  (declare (type u8 addr shift k l) (type u32 base) (type u64 lines-addr))
  (if (= base 0)
      (rec-mov-u32 k addr)
      (progn (rec-mov-imm l (wrap 32 (- base)))
             (rec-ppc (ppcw add :rt k :ra addr :rb l))
             (rec-mov-u32 k k)))
  (rec-ppc-srdi k k shift)
  (rec-mov-imm l lines-addr)
  (rec-ppc (ppcw lbzx :rt +ppc-ip0+ :ra l :rb k))
  (rec-ppc (ppcw cmpi :bf 0 :l 1 :ra +ppc-ip0+ :si 0))
  (rec-ppc-bc-long +ppc-bo-false+ +ppc-bi-eq+))

;; an exit's link guard (mips.lisp, REC-LOAD-BOUNDARY; the machines' REC-EMIT-LINK-GUARD) in r9, with r10: the chain
;; record and the cell are in r6 and r7 there (REC-EMIT-LINK), and both are volatile
(defun rec-guard-begin-diff64 (off-a off-b)
  "start a link guard: not 0 unless the 64-bit state slots at OFF-A and OFF-B are equal"
  (declare (type u32 off-a off-b))
  (rec-ppc-ctx 8 1 +ppc-t5+ off-a)
  (rec-ppc-ctx 8 1 +ppc-t6+ off-b)
  (rec-ppc (ppcw xor :rs +ppc-t5+ :ra +ppc-t5+ :rb +ppc-t6+))
  nil)

(defun rec-guard-or-slot32-mask (off mask)
  "OR the 32-bit state slot at OFF, and with MASK, into the link guard"
  (declare (type u32 off mask))
  (rec-ppc-ctx 4 1 +ppc-t6+ off)
  (rec-emit-mask-u32 +ppc-t6+ +ppc-t6+ mask)
  (rec-ppc (ppcw or :rs +ppc-t5+ :ra +ppc-t5+ :rb +ppc-t6+))
  nil)

(defun rec-guard-or-slot8 (off)
  "OR the byte of state at OFF into the link guard"
  (declare (type u32 off))
  (rec-ppc-ctx 1 1 +ppc-t6+ off)
  (rec-ppc (ppcw or :rs +ppc-t5+ :ra +ppc-t5+ :rb +ppc-t6+))
  nil)

(defun rec-guard-finish ()
  "branch out when the link guard is not 0 -> where that branch ends"
  (rec-ppc (ppcw cmpi :bf 0 :l 1 :ra +ppc-t5+ :si 0))
  (rec-ppc-bc +ppc-bo-false+ +ppc-bi-eq+ 0)
  *rec-pos*)

(defun rec-guard-scratch-mask () "the callee-saved registers a link guard writes: none" 0)

;;; ---- state fields and calls ----------------------------------------------------------------------------

(defun rec-slot-mask-update (off clear-mask or-val)
  "update 32-bit state slot at OFF: clear CLEAR-MASK and OR in OR-VAL"
  (declare (type u32 off clear-mask or-val))
  (rec-ppc-ctx 4 1 +ppc-ip1+ off)
  (rec-mov-imm +ppc-ip0+ (wrap 32 (lognot clear-mask)))
  (rec-ppc (ppcw and :rs +ppc-ip1+ :ra +ppc-ip1+ :rb +ppc-ip0+))
  (when (/= or-val 0)
    (rec-mov-imm +ppc-ip0+ or-val)
    (rec-ppc (ppcw or :rs +ppc-ip1+ :ra +ppc-ip1+ :rb +ppc-ip0+)))
  (rec-ppc-ctx 4 0 +ppc-ip1+ off)
  nil)

(defun rec-emit-entry-call (addr kind)
  "call C runtime entry ADDR: BL + NOP TOC slot in AOT mode, else an indirect call as the ABI has it: r2 saved in
   the frame's TOC slot, CTR from the pointer (REC-PPC-CALL-TARGET), BCTRL, r2 restored"
  (declare (type u64 addr) (type u8 kind))
  (if (= *rec-aot* 1)
      (progn (rec-ppc-b 0 1)
             (rec-aot-note addr kind)
             (rec-ppc (ppcw ori :rs 0 :ra 0 :ui 0)))
      (progn (rec-ppc (ppcw std :rs +ppc-toc+ :ra +ppc-sp+ :ds (ash +ppc-toc-save-slot+ -2)))
             (rec-mov-imm +ppc-ip1+ addr)
             (rec-ppc-call-target)
             (rec-ppc (ppcw bcctr :bo 20 :bi 0 :bh 0 :lk 1))
             (rec-ppc (ppcw ld :rt +ppc-toc+ :ra +ppc-sp+ :ds (ash +ppc-toc-save-slot+ -2)))))
  nil)

(defun rec-ppc-save-args (nargs a0 a1 a2 a3 a4)
  (declare (type u8 nargs a0 a1 a2 a3 a4))
  (rec-ppc (ppcw stdu :rs +ppc-sp+ :ra +ppc-sp+ :ds +ppc-arg-frame-neg-ds+))
  (dotimes (k nargs)
    (rec-ppc (ppcw std :rs (rec-call-arg-reg k a0 a1 a2 a3 a4) :ra +ppc-sp+ :ds (ash (+ +ppc-arg-save-base+ (* 8 k)) -2))))
  nil)

(defun rec-ppc-restore-args (nargs)
  (declare (type u8 nargs))
  (dotimes (k nargs)
    (rec-ppc (ppcw ld :rt (+ +ppc-a1+ k) :ra +ppc-sp+ :ds (ash (+ +ppc-arg-save-base+ (* 8 k)) -2))))
  (rec-ppc (ppcw addi :rt +ppc-sp+ :ra +ppc-sp+ :si +ppc-arg-frame-size+))
  nil)

(defun rec-emit-link-guard-call (fn-addr)
  "link guard that calls C predicate FN-ADDR(context, cell-index), keeping r6 (the chain record) and r7 (the cell) in
   a frame of its own, and branches out when the returned C bool is nonzero -> where that branch ends"
  (declare (type u64 fn-addr))
  (rec-ppc (ppcw stdu :rs +ppc-sp+ :ra +ppc-sp+ :ds +ppc-arg-frame-neg-ds+))
  (rec-ppc (ppcw std :rs +ppc-t2+ :ra +ppc-sp+ :ds (ash +ppc-arg-save-base+ -2)))
  (rec-ppc (ppcw std :rs +ppc-t3+ :ra +ppc-sp+ :ds (ash (+ +ppc-arg-save-base+ 8) -2)))
  (rec-mov-imm +ppc-ip0+ (host-code-link-at 0))
  (rec-ppc (ppcw subf :rt +ppc-a1+ :ra +ppc-ip0+ :rb +ppc-t3+))
  (rec-ppc-srdi +ppc-a1+ +ppc-a1+ 5)                                       ; (cell - link0) / 32
  (rec-mov +ppc-a0+ (rec-reg :context))
  (rec-emit-entry-call fn-addr 0)
  (rec-ppc (ppcw ld :rt +ppc-t2+ :ra +ppc-sp+ :ds (ash +ppc-arg-save-base+ -2)))
  (rec-ppc (ppcw ld :rt +ppc-t3+ :ra +ppc-sp+ :ds (ash (+ +ppc-arg-save-base+ 8) -2)))
  (rec-ppc (ppcw addi :rt +ppc-sp+ :ra +ppc-sp+ :si +ppc-arg-frame-size+))
  (rec-ppc (ppcw rlwinm :rs +ppc-ret0+ :ra +ppc-ret0+ :sh 0 :mb 24 :me 31))    ; the bool, a byte
  (rec-ppc (ppcw cmpi :bf 0 :l 1 :ra +ppc-ret0+ :si 0))
  (rec-ppc-bc +ppc-bo-false+ +ppc-bi-eq+ 0)
  *rec-pos*)

(defun rec-ppc-step-continues ()
  "branch past early exit if C bool return in r3 (low byte) is 0 -> patch pos"
  (rec-ppc (ppcw andi. :rs +ppc-ret0+ :ra +ppc-ip0+ :ui #xFF))
  (rec-ppc-bc +ppc-bo-true+ +ppc-bi-eq+ 0)
  *rec-pos*)

(defun rec-ppc-mask-clear (exit-off exit-mask)
  (declare (type u32 exit-off exit-mask))
  (rec-ppc-ctx 4 1 +ppc-ip1+ exit-off)
  (rec-mov-imm +ppc-ip0+ exit-mask)
  (rec-ppc (ppcw and :rs +ppc-ip1+ :ra +ppc-ip1+ :rb +ppc-ip0+ :rc 1))
  (rec-ppc-bc +ppc-bo-true+ +ppc-bi-eq+ 0)
  *rec-pos*)

(defun rec-ppc-chain-pos (r i)
  (declare (type u8 r) (type u32 i))
  (rec-ppc (ppcw ld :rt r :ra +ppc-sp+ :ds (ash +ppc-chain-slot+ -2)))
  (rec-ppc (ppcw lwz :rt r :ra r :d 0))
  (unless (= i 0) (rec-ppc (ppcw addi :rt r :ra r :si i)))
  nil)

(define-rec-scalar-calls +ppc-a0+ +ppc-a1+ +ppc-a2+ +ppc-ret0+ rec-ppc-save-args rec-ppc-restore-args rec-ppc-step-continues rec-ppc-mask-clear
  :fallback-chain t :call-chain t :chain-pos rec-ppc-chain-pos)

;;; ---- ahead-of-time host hooks (aot.lisp) ------------------------------------------------------------

(defun rec-aot-patch-branch (w at target)
  "patch PPC64 B/BL (+/-32 MiB) or BC (+/-32 KiB) word W at AT to TARGET -> u64 (bit 32 = overflow)"
  (declare (type u64 w) (type u32 at target))
  (let* ((opc (ldb (byte 6 26) w))
         (d (wrap 64 (- target at))))
    (declare (type u8 opc) (type u64 d))
    (if (= (rec-ppc-branch-ok-p opc at target) 0)
        (ash 1 32)
        (if (= opc 18)
            (logior (logand w #xFC000003) (ash (ldb (byte 24 2) d) 2))
            (logior (logand w #xFFFF0003) (ash (ldb (byte 14 2) d) 2))))))

(defun rec-aot-emit-jump (pc kind)
  "emit an unconditional B (+/-32 MiB) jump to PC noted as KIND"
  (declare (type u64 pc) (type u8 kind))
  (rec-ppc-b 0 0)
  (rec-aot-note pc kind)
  nil)

(defun rec-aot-cmp-npc-jne (pc)
  "compare stored next pc (+ppc-ip1+) with PC; branch if not equal -> patch pos"
  (declare (type u64 pc))
  (rec-mov-imm +ppc-ip0+ pc)
  (rec-ppc (ppcw cmp :bf 0 :l 1 :ra +ppc-ip1+ :rb +ppc-ip0+))
  (rec-ppc-bc +ppc-bo-false+ +ppc-bi-eq+ 0)
  *rec-pos*)

(defun rec-aot-emit-branch-z (reg nz target kind)
  "branch directly to TARGET (noted as KIND) when REG /= 0 (NZ = 1) or REG = 0 (NZ = 0), using
   branch-around-B (+/-32 MiB reach)"
  (declare (type u8 reg nz kind) (type u64 target))
  (rec-ppc (ppcw cmpi :bf 0 :l 1 :ra reg :si 0))
  (rec-ppc-bc (if (= nz 1) +ppc-bo-true+ +ppc-bo-false+) +ppc-bi-eq+ 8)
  (rec-ppc-b 0 0)
  (rec-aot-note target kind)
  nil)

(defun rec-aot-emit-branch-z-skip (reg nz)
  "emit a skip branch when REG /= 0 (NZ = 1) or REG = 0 (NZ = 0) -> patch pos"
  (declare (type u8 reg nz))
  (rec-ppc (ppcw cmpi :bf 0 :l 1 :ra reg :si 0))
  (rec-ppc-bc (if (= nz 1) +ppc-bo-false+ +ppc-bo-true+) +ppc-bi-eq+ 0)
  *rec-pos*)

(defun rec-aot-jump-len () 4)

(defun rec-aot-nop-bytes (n)
  "fill *rec-code*[0..N-1] with big-endian PowerPC NOP words (ori 0, 0, 0 = #x60000000) -> N"
  (declare (type u32 n))
  (let ((i 0))
    (declare (type u32 i))
    (loop while (< i n) do
      (setf (aref *rec-code* i)       #x60
            (aref *rec-code* (+ i 1)) #x00
            (aref *rec-code* (+ i 2)) #x00
            (aref *rec-code* (+ i 3)) #x00)
      (setq i (+ i 4)))
    (setq *rec-pos* n)
    n))

(define-rec-fixed-frame-aot +ppc-ip1+)

(defmacro ppc-atomic-ll-word (width rt rb)
  "emit the LL instruction for WIDTH derived from core:atomic-strategy on isa.ppc::ppu"
  (let* ((st (atomic-strategy 'isa.ppc::ppu :op :cas :width width :order :seq-cst))
         (ll (getf st :ll)))
    (unless ll (error "emitppc: no atomic LL strategy for width ~D" width))
    `(rec-ppc (ppcw ,(insn-name ll) :rt ,rt :ra 0 :rb ,rb))))

(defmacro ppc-atomic-sc-word (width rs rb)
  "emit the SC instruction for WIDTH derived from core:atomic-strategy on isa.ppc::ppu"
  (let* ((st (atomic-strategy 'isa.ppc::ppu :op :cas :width width :order :seq-cst))
         (sc (getf st :sc)))
    (unless sc (error "emitppc: no atomic SC strategy for width ~D" width))
    `(rec-ppc (ppcw ,(insn-name sc) :rs ,rs :ra 0 :rb ,rb))))

(defun rec-ppc-aot-atomic-subword (op wc rd)
  "8-bit (WC 0) or 16-bit (WC 1) big-endian atomic RMW/CAS via 32-bit container LL/SC derived from
   core:atomic-strategy; byte address in +ppc-ip0+ (r11), rb value in r4"
  (declare (type u8 op wc rd))
  (let ((bits (if (= wc 0) 8 16))
        (mask (if (= wc 0) #xFF #xFFFF))
        (subm (if (= wc 0) 3 2)))
    (declare (type u8 bits subm) (type u32 mask))
    ;; r5 = aligned word addr (r11 & ~3), r6 = BE bit shift (((r11 & subm) ^ subm) << 3)
    (rec-ppc (ppcw rldicr :rs +ppc-ip0+ :ra 5 :sh 0 :sh5 0 :me (ppc-md6 61)))
    (rec-ppc (ppcw andi. :rs +ppc-ip0+ :ra 6 :ui subm))
    (rec-ppc (ppcw xori  :rs 6 :ra 6 :ui subm))
    (rec-ppc-sldi 6 6 3)
    ;; r7 = lane mask, r8 = (rb & mask) << shift
    (rec-mov-imm 7 mask)
    (rec-ppc (ppcw and :rs 4 :ra 8 :rb 7))
    (rec-ppc (ppcw slw :rs 8 :ra 8 :rb 6))
    (when (= op #x24)
      (rec-load-gpr 9 rd)
      (rec-ppc (ppcw and :rs 9 :ra 9 :rb 7))
      (rec-ppc (ppcw slw :rs 9 :ra 9 :rb 6)))
    (rec-ppc (ppcw slw :rs 7 :ra 7 :rb 6))
    ;; r10 = ~shifted_mask
    (rec-ppc (ppcw nor :rs 7 :ra 10 :rb 7))
    (rec-ppc (ppcw sync))
    (let ((again *rec-pos*) (differ 0))
      (declare (type u32 again differ))
      (ppc-atomic-ll-word 8 +ppc-ip1+ 5)
      ;; r3 = old lane bits (shifted)
      (rec-ppc (ppcw and :rs +ppc-ip1+ :ra +ppc-a0+ :rb 7))
      (when (= op #x24)
        (rec-ppc (ppcw cmp :bf 0 :l 0 :ra +ppc-a0+ :rb 9))
        (rec-ppc-bc +ppc-bo-false+ +ppc-bi-eq+ 0)
        (setq differ *rec-pos*))
      ;; +ppc-ip0+ (r11) = new 32-bit word
      (cond ((or (= op #x24) (= op #x29))
             (rec-ppc (ppcw and :rs +ppc-ip1+ :ra +ppc-ip0+ :rb 10))
             (rec-ppc (ppcw or  :rs +ppc-ip0+ :ra +ppc-ip0+ :rb 8)))
            ((= op #x25)
             (rec-ppc (ppcw add :rt +ppc-ip0+ :ra +ppc-a0+ :rb 8))
             (rec-ppc (ppcw and :rs +ppc-ip0+ :ra +ppc-ip0+ :rb 7))
             (rec-ppc (ppcw and :rs +ppc-ip1+ :ra 4 :rb 10))
             (rec-ppc (ppcw or  :rs 4 :ra +ppc-ip0+ :rb +ppc-ip0+)))
            ((= op #x26)
             (rec-ppc (ppcw or  :rs 8 :ra +ppc-ip0+ :rb 10))
             (rec-ppc (ppcw and :rs +ppc-ip1+ :ra +ppc-ip0+ :rb +ppc-ip0+)))
            ((= op #x27)
             (rec-ppc (ppcw or  :rs +ppc-ip1+ :ra +ppc-ip0+ :rb 8)))
            (t
             (rec-ppc (ppcw xor :rs +ppc-ip1+ :ra +ppc-ip0+ :rb 8))))
      (ppc-atomic-sc-word 8 +ppc-ip0+ 5)
      (rec-ppc-bc +ppc-bo-false+ +ppc-bi-eq+ (wrap 64 (- again *rec-pos*)))
      (when (= op #x24) (rec-patch-rel32 differ)))
    (rec-ppc (ppcw isync))
    (rec-ppc (ppcw srw :rs +ppc-a0+ :ra +ppc-ip1+ :rb 6))
    (ppc-narrow +ppc-ip1+ +ppc-ip1+ bits)
    (rec-store-gpr rd +ppc-ip1+))
  nil)

(defun rec-aot-emit-atomic (op wc rd ra rb)
  "emit PPC64 sequentially-consistent atomic derived from core:atomic-strategy with state flushed"
  (declare (type u8 op wc rd ra rb))
  (if (= op #x2A)
      (when (/= wc 3) (rec-ppc (ppcw sync)))          ; every kind but the compiler's own
      (progn
        (rec-load-gpr +ppc-ip0+ ra)
        (rec-ppc (ppcw add :rt +ppc-ip0+ :ra (rec-reg :membase) :rb +ppc-ip0+))
        (rec-load-gpr 4 rb)
        (if (< wc 2)
            (rec-ppc-aot-atomic-subword op wc rd)
            (progn
              (when (= op #x24)
                (rec-load-gpr 5 rd)
                (when (= wc 2) (rec-ppc-clrldi 5 5 32)))
              (rec-ppc (ppcw sync))
              (let ((again *rec-pos*) (differ 0))
                (declare (type u32 again differ))
                (if (= wc 2)
                    (ppc-atomic-ll-word 32 +ppc-ip1+ +ppc-ip0+)
                    (ppc-atomic-ll-word 64 +ppc-ip1+ +ppc-ip0+))
                (cond ((= op #x24)
                       (rec-ppc (ppcw cmp :bf 0 :l 1 :ra +ppc-ip1+ :rb 5))
                       (rec-ppc-bc +ppc-bo-false+ +ppc-bi-eq+ 0)
                       (setq differ *rec-pos*)
                       (rec-mov 6 4))
                      ((= op #x25) (rec-ppc (ppcw add :rt 6 :ra +ppc-ip1+ :rb 4)))
                      ((= op #x26) (rec-ppc (ppcw and :rs +ppc-ip1+ :ra 6 :rb 4)))
                      ((= op #x27) (rec-ppc (ppcw or  :rs +ppc-ip1+ :ra 6 :rb 4)))
                      ((= op #x28) (rec-ppc (ppcw xor :rs +ppc-ip1+ :ra 6 :rb 4)))
                      (t (rec-mov 6 4)))
                (if (= wc 2)
                    (ppc-atomic-sc-word 32 6 +ppc-ip0+)
                    (ppc-atomic-sc-word 64 6 +ppc-ip0+))
                (rec-ppc-bc +ppc-bo-false+ +ppc-bi-eq+ (wrap 64 (- again *rec-pos*)))
                (when (= op #x24) (rec-patch-rel32 differ)))
              (rec-ppc (ppcw isync))
              (when (= wc 2) (rec-ppc-clrldi +ppc-ip1+ +ppc-ip1+ 32))
              (rec-store-gpr rd +ppc-ip1+)))))
  nil)

(defun rec-aot-extend-ret (kind)
  "extend narrow integer return in r3 (+ppc-a0+) to 64 bits: KIND 0=s8 1=u8 2=s16 3=u16 4=s32 5=u32"
  (declare (type u8 kind))
  (case kind
    (0 (rec-ppc (ppcw extsb :rs +ppc-a0+ :ra +ppc-a0+)))
    (1 (rec-ppc-clrldi +ppc-a0+ +ppc-a0+ 56))
    (2 (rec-ppc (ppcw extsh :rs +ppc-a0+ :ra +ppc-a0+)))
    (3 (rec-ppc-clrldi +ppc-a0+ +ppc-a0+ 48))
    (4 (rec-ppc (ppcw extsw :rs +ppc-a0+ :ra +ppc-a0+)))
    (5 (rec-ppc-clrldi +ppc-a0+ +ppc-a0+ 32)))
  nil)

;;; ---- 128-bit VMX vector registers (v0..v19) and scalar FPRs (f0..f13) -------------------------------
;;;
;;; VMX registers v0..v19 are volatile under PPC64 ELFv1 and ELFv2 (v20..v31 are callee-saved, untouched):
;;; HOST-VECTOR-SPLIT (:alias :pool) places all 20 volatile registers in the shared scratch/alias pool so
;;; long plans (e.g. RSP VCL needing >12 temporaries) fit natively while normal blocks dynamically get
;;; (20 - *rec-vtemps-max*) block-hot aliases.
;;; Scalar FPRs f0..f13 are volatile (f14..f31 callee-saved, untouched) and managed in a separate temp pool
;;; so VMX and scalar FP never collide on Cell PPU's disjoint VR and FPR register files.
;;;
;;; Memory layout note: ctil's kit_u128 is 16-byte aligned and laid out as { uint64_t hi, lo; } on
;;; big-endian hosts, matching VMX lvx/stvx (hi << 64 | lo) directly with no stack bounce or LHS stall.

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun rec-vec-host-tables ()
    "the PPC64 VMX register split: (values scratch-list extra-alias-list) from HOST-VECTOR-SPLIT"
    (multiple-value-bind (scratch wide alias) (host-vector-split :ppc)
      (declare (ignore wide))
      (unless scratch (error "emitppc.lisp: no V registers for PPC64's blocks (is src/isa/ppc loaded?)"))
      (values scratch alias)))

  (defun rec-vec-pool-insn-loads ()
    "the reads of the 128-bit pool one guest instruction's code may hold on PPC64"
    96)

  (defun rec-vec-prefer-extra-p ()
    "all 32 VMX registers share the same encoding width, so assign v12..v19 extra aliases first"
    t)

  (defun rec-vec-host-extra-forms ()
    "PPC64 literal-pool load and disjoint scalar FPR (f0..f13) helpers expanded inside vec.lisp"
    '((defun rec-ppc-splat16-p (hi lo)
        "true when HI:LO has all eight 16-bit halfwords equal and representable by vspltish (simm5 in [-16, 15])"
        (declare (type u64 hi lo))
        (let* ((h (ldb (byte 16 0) lo))
               (w (logior (ash h 16) h))
               (d (logior (ash w 32) w)))
          (declare (type u64 h w d))
          (and (= hi d) (= lo d) (or (<= h 15) (>= h #xFFF0)))))

      (defun rec-ppc-splat8-p (hi lo)
        "true when HI:LO has all sixteen bytes equal and representable by vspltisb (simm5 in [-16, 15])"
        (declare (type u64 hi lo))
        (let* ((b (ldb (byte 8 0) lo))
               (h (logior (ash b 8) b))
               (w (logior (ash h 16) h))
               (d (logior (ash w 32) w)))
          (declare (type u64 b h w d))
          (and (= hi d) (= lo d) (or (<= b 15) (>= b #xF0)))))

      (defun rec-vconst-cheap-p (hi lo)
        "true when HI:LO materializes in 1 PPC64 instruction without a literal-pool load"
        (declare (type u64 hi lo))
        (or (and (= hi 0) (= lo 0))
            (rec-ppc-splat16-p hi lo)
            (rec-ppc-splat8-p hi lo)))

      (defun rec-vconst-emit (r hi lo)
        "materialize 128-bit constant HI:LO into VMX register R: vxor for 0, vspltish/vspltisb for small
         uniform splats, else position-independent +/-2 GiB literal-pool load (bcl 20,31,.+4; mflr; addis; addi; lvx)"
        (declare (type u8 r) (type u64 hi lo))
        (cond
          ((and (= hi 0) (= lo 0))
           (rec-ppc (ppcw vxor :vd r :va r :vb r)))
          ((rec-ppc-splat16-p hi lo)
           (rec-ppc (ppcw vspltish :vd r :simm (ldb (byte 5 0) lo))))
          ((rec-ppc-splat8-p hi lo)
           (rec-ppc (ppcw vspltisb :vd r :simm (ldb (byte 5 0) lo))))
          (t
           ;; bcl 20, 31, .+4 reads PC into LR without disturbing the Cell PPU link stack;
           ;; addis + addi gives signed 32-bit (+/-2 GiB) reach so long VCH/VCL blocks never overflow
           (rec-ppc (ppcw bc :bo 20 :bi 31 :bd 1 :aa 0 :lk 1))
           (rec-ppc (ppcw mfspr :rt +ppc-ip0+ :spr +ppc-spr-lr+))
           (rec-ppc (ppcw addis :rt +ppc-ip0+ :ra +ppc-ip0+ :si 0))
           (rec-ppc (ppcw addi :rt +ppc-ip0+ :ra +ppc-ip0+ :si 0))
           (rec-ppc (ppcw lvx :vd r :ra 0 :rb +ppc-ip0+))
           (rec-pool-read hi lo 8)))
        nil)

      ;; Disjoint scalar FPR temporary allocator over volatile f0..f13 (#x3FFF)
      (declaim (type u32 *rec-ffree*))
      (define-tls *rec-ffree*)
      (defparameter *rec-ffree* #x3FFF "bitmask of free volatile scalar FPRs f0..f13 for the current instruction")

      (defun rec-fbegin-insn ()
        (setq *rec-ffree* #x3FFF)
        nil)

      (defun rec-ftemp ()
        "allocate a volatile scalar FPR temporary from f0..f13"
        (let ((i 0))
          (declare (type u8 i))
          (loop (when (or (logbitp i *rec-ffree*) (>= i 14)) (return)) (setq i (+ i 1)))
          (when (>= i 14) (rec-scratch-exhausted 1) (setq i 0))
          (setq *rec-ffree* (logand *rec-ffree* (lognot (ash 1 i))))
          i))

      (defun rec-ftemp-free (r keep)
        "release volatile scalar FPR temporary R unless it equals KEEP"
        (declare (type u8 r keep))
        (when (and (/= r keep) (< r 14))
          (setq *rec-ffree* (logior *rec-ffree* (ash 1 r))))
        nil)

      (defun rec-fdest (want rwin o1 o2)
        "choose a volatile scalar FPR destination (reusing WANT or RWIN when safe, else a fresh FPR temp)"
        (declare (type u8 want rwin o1 o2))
        (let ((r (cond ((and (/= want +no-reg+) (< want 14)
                             (or (= rwin +no-reg+) (= rwin want) (and (/= o1 want) (/= o2 want))))
                        want)
                       ((and (/= rwin +no-reg+) (< rwin 14) (/= rwin o1) (/= rwin o2)) rwin)
                       (t (rec-ftemp)))))
          (declare (type u8 r))
          (when (/= rwin +no-reg+) (rec-fmov r rwin))
          r))

      (defun rec-fstate-in (off width)
        "a volatile scalar FPR temporary loaded with the WIDTH-bit (32 or 64) float at [context + OFF]"
        (declare (type u32 off) (type u8 width))
        (let ((r (rec-ftemp)))
          (rec-ppc-fctx width 1 r off)
          r))

      (defun rec-vjoin-in (g off)
        "a VMX temporary holding the 128-bit register whose low 64 bits are guest GPR G and high 64 the state at OFF"
        (declare (type u16 g) (type u32 off))
        (let ((r (rec-vtemp)) (a (aref *rec-alias* g)))
          (declare (type u8 r a))
          ;; Big-endian VMX lvx loads bytes 0..7 as high 64 bits and bytes 8..15 as low 64 bits
          (rec-ppc-ctx 8 1 +ppc-ip0+ off)
          (rec-ppc (ppcw std :rs +ppc-ip0+ :ra +ppc-sp+ :ds (ash +ppc-vscratch-slot+ -2)))
          (if (/= a +no-reg+)
              (rec-ppc (ppcw std :rs a :ra +ppc-sp+ :ds (ash (+ +ppc-vscratch-slot+ 8) -2)))
              (progn
                (rec-ppc-ctx 8 1 +ppc-ip0+ (rec-gpr-off g))
                (rec-ppc (ppcw std :rs +ppc-ip0+ :ra +ppc-sp+ :ds (ash (+ +ppc-vscratch-slot+ 8) -2)))))
          (rec-ppc (ppcw addi :rt +ppc-ip0+ :ra 0 :si +ppc-vscratch-slot+))
          (rec-ppc (ppcw lvx :vd r :ra +ppc-sp+ :rb +ppc-ip0+))
          r))

      (defun rec-fconst-in (width v)
        "a volatile scalar FPR temporary loaded with the WIDTH-bit (32 or 64) IEEE bit pattern V"
        (declare (type u8 width) (type u64 v))
        (let ((r (rec-ftemp)))
          (rec-mov-imm +ppc-ip0+ (if (= width 32) (ldb (byte 32 0) v) v))
          (rec-g2f width r +ppc-ip0+)
          r)))))

(defun rec-ppc-vctx (load r off)
  "128-bit direct VMX load (LOAD 1: lvx) or store (stvx) of register R at 16-byte-aligned [context + OFF]"
  (declare (type u8 load r) (type u32 off))
  (let ((c (rec-reg :context)))
    (declare (type u8 c))
    (if (= off 0)
        (rec-ppc (if (= load 1) (ppcw lvx :vd r :ra 0 :rb c) (ppcw stvx :vd r :ra 0 :rb c)))
        (progn
          (if (< off 32768)
              (rec-ppc (ppcw addi :rt +ppc-ip0+ :ra 0 :si off))
              (rec-mov-imm +ppc-ip0+ off))
          (rec-ppc (if (= load 1)
                       (ppcw lvx :vd r :ra c :rb +ppc-ip0+)
                       (ppcw stvx :vd r :ra c :rb +ppc-ip0+))))))
  nil)

(defun rec-vctx-load (r off)
  "load 16-byte-aligned big-endian kit_u128 {hi, lo} at [context + OFF] into VMX register R"
  (declare (type u8 r) (type u32 off))
  (rec-ppc-vctx 1 r off))

(defun rec-vctx-store (r off)
  "store VMX register R into 16-byte-aligned big-endian kit_u128 {hi, lo} at [context + OFF]"
  (declare (type u8 r) (type u32 off))
  (rec-ppc-vctx 0 r off))

(defun rec-vctx-load-word0 (r off width)
  "load narrow WIDTH-bit (8/16/32) state slot at [context + OFF] into VMX word 0 (bits 96..127), other words 0"
  (declare (type u8 r width) (type u32 off))
  (rec-ppc (ppcw addi :rt +ppc-ip0+ :ra 0 :si 0))
  (rec-ppc (ppcw std :rs +ppc-ip0+ :ra +ppc-sp+ :ds (ash +ppc-vscratch-slot+ -2)))
  (rec-ppc (ppcw std :rs +ppc-ip0+ :ra +ppc-sp+ :ds (ash (+ +ppc-vscratch-slot+ 8) -2)))
  (rec-ppc-ctx (rec-slot-bytes width) 1 +ppc-ip0+ off)
  (rec-ppc (ppcw stw :rs +ppc-ip0+ :ra +ppc-sp+ :d +ppc-vscratch-slot+))
  (rec-ppc (ppcw addi :rt +ppc-ip0+ :ra 0 :si +ppc-vscratch-slot+))
  (rec-ppc (ppcw lvx :vd r :ra +ppc-sp+ :rb +ppc-ip0+))
  nil)

(defun rec-vctx-store-word0 (r off width)
  "store VMX word 0 (bits 96..127) of register R into narrow WIDTH-bit (8/16/32) state slot at [context + OFF]"
  (declare (type u8 r width) (type u32 off))
  (rec-ppc (ppcw addi :rt +ppc-ip0+ :ra 0 :si +ppc-vscratch-slot+))
  (rec-ppc (ppcw stvx :vd r :ra +ppc-sp+ :rb +ppc-ip0+))
  (rec-ppc (ppcw lwz :rt +ppc-ip0+ :ra +ppc-sp+ :d +ppc-vscratch-slot+))
  (rec-ppc-ctx (rec-slot-bytes width) 0 +ppc-ip0+ off)
  nil)

(defun rec-vmov (dst src)
  "128-bit VMX register copy vDST = vSRC via vor"
  (declare (type u8 dst src))
  (unless (= dst src)
    (rec-ppc (ppcw vor :vd dst :va src :vb src)))
  nil)

(defun rec-v2g-word0 (dst src)
  "extract VMX word 0 (bits 96..127, :word tile) from vSRC into GPR DST, zero-extended"
  (declare (type u8 dst src))
  (rec-ppc (ppcw addi :rt +ppc-ip0+ :ra 0 :si +ppc-vscratch-slot+))
  (rec-ppc (ppcw stvx :vd src :ra +ppc-sp+ :rb +ppc-ip0+))
  (rec-ppc (ppcw lwz :rt dst :ra +ppc-sp+ :d +ppc-vscratch-slot+))
  nil)

(defun rec-vjoin-out (g off r)
  "the 128-bit register whose low 64 bits are guest GPR G and high 64 the state at OFF = VMX register R"
  (declare (type u16 g) (type u32 off) (type u8 r))
  (let ((a (aref *rec-alias* g)))
    (declare (type u8 a))
    (rec-ppc (ppcw addi :rt +ppc-ip0+ :ra 0 :si +ppc-vscratch-slot+))
    (rec-ppc (ppcw stvx :vd r :ra +ppc-sp+ :rb +ppc-ip0+))
    (rec-ppc (ppcw ld :rt +ppc-ip0+ :ra +ppc-sp+ :ds (ash +ppc-vscratch-slot+ -2)))
    (rec-ppc-ctx 8 0 +ppc-ip0+ off)
    (if (/= a +no-reg+)
        (progn
          (rec-ppc (ppcw ld :rt a :ra +ppc-sp+ :ds (ash (+ +ppc-vscratch-slot+ 8) -2)))
          (setq *rec-dirty* (logior *rec-dirty* (ash 1 (rec-alias-slot a)))))
        (progn
          (rec-ppc (ppcw ld :rt +ppc-ip0+ :ra +ppc-sp+ :ds (ash (+ +ppc-vscratch-slot+ 8) -2)))
          (rec-ppc-ctx 8 0 +ppc-ip0+ (rec-gpr-off g)))))
  nil)

(defun rec-fmov (dst src)
  "scalar FPR register copy fDST = fSRC via fmr"
  (declare (type u8 dst src))
  (unless (= dst src)
    (rec-ppc (ppcw fmr :frt dst :frb src)))
  nil)

(defun rec-ppc-fctx (width load r off)
  "32-bit (lfs/stfs) or 64-bit (lfd/stfd) scalar FP load (LOAD 1) or store of FPR R at [context + OFF]"
  (declare (type u8 width load r) (type u32 off))
  (let ((c (rec-reg :context)))
    (declare (type u8 c))
    (if (< off 32768)
        (rec-ppc (if (= load 1)
                     (if (= width 32) (ppcw lfs :frt r :ra c :d off) (ppcw lfd :frt r :ra c :d off))
                     (if (= width 32) (ppcw stfs :frt r :ra c :d off) (ppcw stfd :frt r :ra c :d off))))
        (progn
          (rec-mov-imm +ppc-ip0+ off)
          (rec-ppc (if (= load 1)
                       (if (= width 32) (ppcw lfsx :frt r :ra c :rb +ppc-ip0+) (ppcw lfdx :frt r :ra c :rb +ppc-ip0+))
                       (if (= width 32) (ppcw stfsx :frt r :ra c :rb +ppc-ip0+) (ppcw stfdx :frt r :ra c :rb +ppc-ip0+)))))))
  nil)

(defun rec-g2f (width dst src)
  "GPR -> scalar FPR transfer via frame scratch slot (stw+lfs for 32-bit, std+lfd for 64-bit)"
  (declare (type u8 width dst src))
  (if (= width 32)
      (progn (rec-ppc (ppcw stw :rs src :ra +ppc-sp+ :d +ppc-vscratch-slot+))
             (rec-ppc (ppcw lfs :frt dst :ra +ppc-sp+ :d +ppc-vscratch-slot+)))
      (progn (rec-ppc (ppcw std :rs src :ra +ppc-sp+ :ds (ash +ppc-vscratch-slot+ -2)))
             (rec-ppc (ppcw lfd :frt dst :ra +ppc-sp+ :d +ppc-vscratch-slot+))))
  nil)

(defun rec-f2g (width dst src)
  "scalar FPR -> GPR transfer via frame scratch slot (stfs+lwz for 32-bit, stfd+ld for 64-bit)"
  (declare (type u8 width dst src))
  (if (= width 32)
      (progn (rec-ppc (ppcw stfs :frt src :ra +ppc-sp+ :d +ppc-vscratch-slot+))
             (rec-ppc (ppcw lwz :rt dst :ra +ppc-sp+ :d +ppc-vscratch-slot+)))
      (progn (rec-ppc (ppcw stfd :frt src :ra +ppc-sp+ :d +ppc-vscratch-slot+))
             (rec-ppc (ppcw ld :rt dst :ra +ppc-sp+ :ds (ash +ppc-vscratch-slot+ -2)))))
  nil)

(defun rec-spill-gpr-load (r off)
  "load 64-bit GPR R from spill slot at [context + OFF]"
  (declare (type u8 r) (type u32 off))
  (rec-ppc-ctx 8 1 r off))

(defun rec-spill-gpr-store (r off)
  "store 64-bit GPR R to spill slot at [context + OFF]"
  (declare (type u8 r) (type u32 off))
  (rec-ppc-ctx 8 0 r off))

(defun rec-pool-pad ()
  "pad *REC-CODE* with PowerPC NOP (ori 0, 0, 0) up to a 16-byte boundary before the block's literal pool"
  (loop
    (when (= (logand *rec-pos* 15) 0) (return))
    (rec-ppc (ppcw ori :rs 0 :ra 0 :ui 0)))
  nil)

(defun rec-pool-patch (at target ib)
  "patch the ADDIS/ADDI pair at AT and AT+4 to point to 16-byte-aligned literal pool entry TARGET
   relative to LR = mflr address (AT - 4), using sign-adjusted ha16/lo16 for +/-2 GiB reach"
  (declare (type u32 at target ib) (ignore ib))
  (let* ((base (- at 4))
         (d (wrap 64 (- target base)))
         (sd (sext 64 d))
         (w0 (logior (ash (aref *rec-code* at) 24) (ash (aref *rec-code* (+ at 1)) 16)
                     (ash (aref *rec-code* (+ at 2)) 8) (aref *rec-code* (+ at 3))))
         (w1 (logior (ash (aref *rec-code* (+ at 4)) 24) (ash (aref *rec-code* (+ at 5)) 16)
                     (ash (aref *rec-code* (+ at 6)) 8) (aref *rec-code* (+ at 7)))))
    (declare (type u32 base) (type u64 d w0 w1) (type (signed-byte 64) sd))
    (if (or (< sd -2147483648) (> sd 2147483647))
        (rec-ppc-branch-overflow at target 15)
        (let* ((lo (ldb (byte 16 0) d))
               (ha (ldb (byte 16 0) (ash (wrap 64 (+ d #x8000)) -16)))
               (nw0 (logior (logand w0 #xFFFF0000) ha))
               (nw1 (logior (logand w1 #xFFFF0000) lo)))
          (declare (type u64 lo ha nw0 nw1))
          (setf (aref *rec-code* at)       (ldb (byte 8 24) nw0)
                (aref *rec-code* (+ at 1)) (ldb (byte 8 16) nw0)
                (aref *rec-code* (+ at 2)) (ldb (byte 8 8)  nw0)
                (aref *rec-code* (+ at 3)) (ldb (byte 8 0)  nw0)
                (aref *rec-code* (+ at 4)) (ldb (byte 8 24) nw1)
                (aref *rec-code* (+ at 5)) (ldb (byte 8 16) nw1)
                (aref *rec-code* (+ at 6)) (ldb (byte 8 8)  nw1)
                (aref *rec-code* (+ at 7)) (ldb (byte 8 0)  nw1)))))
  nil)
