;;;; emita64.lisp - writing a block's A64 code: the host layer of the recompiler on AArch64.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The A64 host supplies the forms for the scalar protocol in emit.lisp. Each word is an
;;;; encoding of src/isa/a64 with its fields filled (A64W: the encoding's fixed bits and each field put at its
;;;; place, worked out when the emitter is compiled), so no form is written twice.
;;;;
;;;; A block is a function uint32_t block(state *cpu, uint8_t *mem), AAPCS64:
;;;;
;;;;   exit:   ldp x27, x28, [sp, #80] ... ldp x29, x30, [sp], #112; ret    <- early exits branch here
;;;;   entry:  stp x29, x30, [sp, #-112]!; stp x19, x20 ... x27, x28        (the callee-saved registers, all
;;;;           mov context, x0; mov membase, x1                             of them: one frame for every block)
;;;;           ldr alias, [context, gpr]  (each hot guest GPR)
;;;;           ... one guest instruction after the other ...
;;;;           str alias, [context, gpr]  (each one written)
;;;;           pc = npc = the next guest address; w0 = instructions run; b exit
;;;;
;;;; The map (src/rec/<guest>a64m.lisp) keeps context and membase in callee-saved registers, so a call into the
;;;; interpreter (a fallback) or the runtime keeps them with no save around it. X16 and X17 (IP0, IP1) are the
;;;; emitter's own: a constant's or a far offset's register, never a temporary; X18 is the platform's (Android's
;;;; shadow call stack) and never written. A branch inside the block is a B or B.cond whose immediate is patched
;;;; once its target is known (REC-PATCH-REL32: the place after the branch word, as x86's rel32 end).
;;;;
;;;; Guest memory is [membase + the 32-bit address]: the runtime's flat reservation (tools/ctil/resolute/unix,
;;;; CTIL_MEM_PTR). Off x86 the runtime keeps a guest's aliases of its own memory in software (CTIL_SOFT_ALIAS:
;;;; host-fmem-alias, the 3DS's and the Xbox's), which such a load would not see; the PS3 makes none.

(in-package :rec)

;;; ---- the encoder ------------------------------------------------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun a64-enc-insn (name)
    (find-insn 'isa.a64::a64 (intern (symbol-name name) :isa.a64))))

(defmacro a64w (name &rest fields)
  "the 32-bit word of A64 instruction NAME (src/isa/a64) with FIELDS (:field value ...) filled: its fixed bits
   and each value's low bits at the field's place, the places read from the encoding when this is compiled"
  (let* ((i (a64-enc-insn name)) (parts nil))
    (loop for (k v) on fields by #'cddr
          do (let ((f (find (symbol-name k) (insn-fields i) :key (lambda (f) (symbol-name (first f))) :test #'string=)))
               (unless f
                 (error "a64w: ~S has no field ~S (its fields: ~S)" name k (mapcar #'first (insn-fields i))))
               (push `(ash (logand ,v ,(1- (ash 1 (third f)))) ,(second f)) parts)))
    `(logior ,(insn-match i) ,@(nreverse parts))))

(defun rec-a64 (w)
  "append the instruction word W, little-endian"
  (declare (type u64 w))
  (dotimes (k 4) (setf (aref *rec-code* (+ *rec-pos* k)) (ldb (byte 8 (* 8 k)) w)))
  (setq *rec-pos* (+ *rec-pos* 4))
  nil)

;; calling-convention registers and frame geometry derived from DEFABI (aapcs64)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun a64-abi () (abi-of-host :a64))
  (defun a64-frame () (abi-frame-layout (a64-abi) :extra-slots 1))
  (defun a64-call-frame () (abi-call-frame-layout (a64-abi) 5)))

(defmacro a64-abi-val (kind &optional arg)
  (ecase kind
    (:reg          (abi-reg-number (a64-abi) (abi (a64-abi) arg)))
    (:arg          (nth arg (abi-arg-numbers (a64-abi))))
    (:result       (nth arg (abi-result-numbers (a64-abi))))
    (:frame        (getf (a64-frame) arg))
    (:frame-slots  (ash (getf (a64-frame) :size) -3))
    (:chain-idx    (ash (getf (a64-frame) :extra-base) -3))
    (:cframe       (getf (a64-call-frame) arg))
    (:cframe-idx   (ash (getf (a64-call-frame) :save-base) -3))))

(defconstant +a64-zr+             (a64-abi-val :reg :sp) "SP / XZR (DEFABI :sp)")
(defconstant +a64-fp+             (a64-abi-val :reg :fp) "frame pointer (DEFABI :fp)")
(defconstant +a64-lr+             (a64-abi-val :reg :link) "link register (DEFABI :link)")
(defconstant +a64-a0+             (a64-abi-val :arg 0) "arg0 (DEFABI :args)")
(defconstant +a64-a1+             (a64-abi-val :arg 1) "arg1 (DEFABI :args)")
(defconstant +a64-a2+             (a64-abi-val :arg 2) "arg2 (DEFABI :args)")
(defconstant +a64-ret0+           (a64-abi-val :result 0) "return register (DEFABI :results)")
(defconstant +a64-ip0+            16 "X16: the emitter's own register")
(defconstant +a64-ip1+            17 "X17: the emitter's second")
(defconstant +a64-frame-size+     (a64-abi-val :frame :size))
(defconstant +a64-frame-slots+    (a64-abi-val :frame-slots))
(defconstant +a64-chain-slot-idx+ (a64-abi-val :chain-idx))
(defconstant +a64-arg-frame-size+ (a64-abi-val :cframe :size))
(defconstant +a64-arg-save-idx+   (a64-abi-val :cframe-idx))

;;; ---- scalar glue plans   --------------------------------------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun a64-form-word (tile rd vals)
    (rec-form-word 'a64w (a64-enc-insn (getf tile :insn)) tile :rd rd vals))

  (defparameter *a64-glue-forms* (make-hash-table :test 'equal))

  (defun a64-glue-form (name operands kinds body &rest options)
    "a single proved form for operands that the emitter has already placed"
    (let ((key (list name operands kinds body options)))
      (or (gethash key *a64-glue-forms*)
          (let ((p (apply #'isel:proved-glue-plan name (isel::isel-host :a64) 64
                          :operands operands :kinds kinds :body body options)))
            (setf (gethash key *a64-glue-forms*) (isel::a64-tile-of (second p)))))))

  (defun a64-cc-word (tile a b)
    "the flag producer for either a branch or a value"
    `(a64w ,(getf tile :insn) :rd 31 :rn ,a
           ,@(if (fifth (getf tile :op)) `(:sh 0 :imm12 ,b) `(:rm ,b :shift 0 :imm6 0))))

  (defun a64-consumer-word (tile r args)
    (let ((code (getf tile :cond)))
      `(a64w ,(getf tile :consumer) :rd ,r
             ,@(if (eq (sixth (getf tile :op)) :cset)
                   `(:rn 31 :rm 31 :cond ,(logxor code 1))
                   `(:rn ,(third args) :rm ,(fourth args) :cond ,code)))))

  (defun a64-fcc-word (tile a b)
    "the scalar FP flag producer (FCMP Sn/Dn, Sm/Dm)"
    `(a64w ,(getf tile :insn) :ftype ,(getf tile :ftype) :rn ,a :rm ,b))

  (defun a64-fconsumer-word (tile r args)
    "the consumer of a scalar FP comparison: CSET (CSINC Xd, XZR, XZR, inv) or FCSEL Sd/Dd"
    (let ((code (getf tile :cond)))
      (if (eq (fourth (getf tile :op)) :cset)
          `(a64w ,(getf tile :consumer) :rd ,r :rn 31 :rm 31 :cond ,(logxor code 1))
          `(a64w ,(getf tile :consumer) :ftype ,(getf tile :ftype) :rd ,r
                 :rn ,(third args) :rm ,(fourth args) :cond ,code))))

  (defun a64-compare-tile (name width)
    (let ((p (isel:proved-glue-plan name (isel::isel-host :a64) 64 :width width)))
      (unless (and (eq (car p) :op) (consp (second p)) (eq (first (second p)) :cc)
                   (eq (sixth (second p)) :cset)
                   (equal (cddddr p) '((:leaf (:reg isel::a)) (:leaf (:reg isel::b)))))
        (error "A64 branch needs a register comparison: ~S" p))
      (isel::a64-tile-of (second p))))

  (defparameter *a64-comparisons*
    (loop for w in '(32 64) append
      (loop for name in '(:eq :ltu :lt) collect (list name w (a64-compare-tile name w)))))

  (defun a64-comparison (name width)
    (or (third (find-if (lambda (c) (and (eq name (first c)) (= width (second c)))) *a64-comparisons*))
        (error "no A64 comparison ~S at ~D bits" name width))))

(defmacro a64-branch-if (name width a b &optional invert)
  "B.cond consumes the flags directly in place of the plan's CSET"
  (let ((tile (a64-comparison name width)))
    `(progn (rec-a64 ,(a64-cc-word tile a b))
            (rec-a64-bcond ,(logxor (getf tile :cond) (if invert 1 0))))))

(defmacro a64-copy-word (dst src)
  ;; A register leaf already has a value. Constrain the copy to read zero from XZR.
  (let ((tile (a64-glue-form :move '(0 (:reg isel::a)) '(:i64 :i64) '(logior 0 (:reg isel::a)))))
    (a64-form-word tile dst (list '+a64-zr+ src))))

(defmacro a64-add-word (width dst src value &optional subtract register)
  "a signed increment split by sign and by whether its magnitude fits the immediate field"
  (let* ((x '(:reg isel::a)) (y 'isel::imm)
         (body `(wrap ,width (,(if subtract '- '+) ,x ,y)))
         (tile (a64-glue-form :add-imm (list x y) (if register '(:i64 :i64) '(:i64 (:imm 12 :zext)))
                              body :width width :fields (list (cons y (if register 32 12)))
                              :bindings (and subtract `((,y . (- ,y)))))))
    (a64-form-word tile dst (list src value))))

(defmacro a64-wide-word (mode r k h)
  "prove each halfword slot, then use the common encoding with the run-time slot number"
  (let ((v 'isel::imm) (old '(:reg isel::a)) (insn nil))
    (dotimes (slot 4)
      (let* ((pos (* 16 slot))
             (piece (if (zerop pos) v `(ash ,v ,pos)))
             (body (ecase mode
                     (:zero (if (zerop pos) v `(wrap 64 ,piece)))
                     (:ones `(wrap 64 (lognot ,piece)))
                     (:keep `(wrap 64 (dpb ,v (byte 16 ,pos) ,old)))))
             (tile (a64-glue-form :const (if (eq mode :keep) (list old v) (list v))
                                  (if (eq mode :keep) '(:i64 (:imm 16 :zext)) '((:imm 16 :zext)))
                                  body :fields '((isel::imm . 16)) :bindings `((,v . ,body)))))
        (when (and insn (not (eq insn (getf tile :insn))))
          (error "no common encoding for the halfwords of ~S" mode))
        (setq insn (getf tile :insn))))
    `(a64w ,insn :rd ,r :hw ,k :imm16 ,h)))

(defun rec-mov (dst src)
  "host register DST = SRC (ORR Xd, XZR, Xm)"
  (declare (type u8 dst src))
  (unless (= dst src)
    (rec-a64 (a64-copy-word dst src)))
  nil)

(defun rec-mov-imm (r v)
  "host register R = the 64-bit V: a MOVZ (or a MOVN where more halfwords are all ones than zero) and a MOVK
   for each other halfword it leaves wrong"
  (declare (type u8 r) (type u64 v))
  (let ((zeros 0) (ones 0) (first 1))
    (declare (type u8 zeros ones first))
    (dotimes (k 4)
      (let ((h (ldb (byte 16 (* 16 k)) v)))
        (when (= h 0) (setq zeros (+ zeros 1)))
        (when (= h #xFFFF) (setq ones (+ ones 1)))))
    (let ((fill (if (> ones zeros) #xFFFF 0)))
      (declare (type u16 fill))
      (dotimes (k 4)
        (let ((h (ldb (byte 16 (* 16 k)) v)))
          (when (or (/= h fill) (and (= first 1) (= k 3)))
            (cond ((= first 0) (rec-a64 (a64-wide-word :keep r k h)))
                  ((= fill 0) (rec-a64 (a64-wide-word :zero r k h)))
                  (t (rec-a64 (a64-wide-word :ones r k (logxor h #xFFFF)))))
            (setq first 0))))))
  nil)

;;; Guest offsets are W registers (UXTW). Context offsets use the full X register or a scaled imm12.
;;; Both spaces use the same load and store family, but only the guest uses the table's memory model.

(defmacro a64-access (size load r base offset mode)
  (labels ((word (insn)
             (if (member mode '(:scaled :unscaled))
                 (let ((name (symbol-name insn)))
                   (unless (string= "-REG" (subseq name (- (length name) 4)))
                     (error "no ~(~A~) form for ~S" mode insn))
                   `(a64w ,(intern (concatenate 'string (subseq name 0 (- (length name) 4)) (if (eq mode :scaled) "-UIMM" "-UNSCALED"))
                                   :isa.a64)
                          :rt ,r :rn ,base ,(if (eq mode :scaled) :imm12 :imm9) ,offset))
                 `(a64w ,insn :rt ,r :rn ,base :rm ,offset :option ,(ecase mode (:guest 2) (:context 3)) :s 0))))
    `(rec-a64
      (case ,size
        ,@(loop for (w read write) in isel::*a64-memory-forms*
                collect `(,(if (= w 64) t (if (eq mode :guest) w (/ w 8)))
                          (if (= ,load 1) ,(word read) ,(word write))))))))

(defun rec-a64-base-mem (size load r base off)
  "a load (LOAD 1) or store of SIZE bytes of register R at [BASE + OFF]: the form with a scaled 12-bit offset, the one
   with a signed byte offset of 9 bits, else the offset in a register"
  (declare (type u8 size load r base) (type (signed-byte 64) off))
  (let ((scale (case size (1 0) (2 1) (4 2) (t 3))))
    (declare (type u8 scale))
    (cond ((and (>= off 0) (= (logand off (- size 1)) 0) (< (ash off (- scale)) 4096))
           (a64-access size load r base (ash off (- scale)) :scaled))
          ((and (>= off -256) (< off 256)) (a64-access size load r base (logand off 511) :unscaled))
          (t (let ((addr (if (and (= load 0) (= r +a64-ip0+)) +a64-ip1+ +a64-ip0+)))
               (declare (type u8 addr))
               (rec-mov-imm addr (wrap 64 off))
               (a64-access size load r base addr :context)))))
  nil)

(defun rec-a64-ctx (size load r off)
  (declare (type u8 size load r) (type u32 off))
  (rec-a64-base-mem size load r (rec-reg :context) off))

(defmacro a64-narrow (dst src width)
  `(rec-a64 (a64w ubfm-64 :rd ,dst :rn ,src :n 1 :immr 0 :imms (- ,width 1))))

(defmacro a64-insert (dst src pos width)
  `(rec-a64 (a64w bfm-32 :rd ,dst :rn ,src :immr (logand (- 32 ,pos) 31) :imms (- ,width 1))))

(define-rec-state rec-a64-ctx a64-narrow a64-insert +a64-ip0+ +a64-ip1+)

;;; ---- guest memory: [membase + the 32-bit address] ------------------------------------------------

(defun rec-a64-shift7 (left rd rn rm)
  "Xrd = Xrn shifted left (LEFT 1) or right by Xrm's low 7 bits, 0 for 64 or more: LSLV/LSRV into X17 (modulo 64),
   X16 = bit 6 of Xrm minus 1 (0 past 63, all ones below), then AND; RD may be RN or RM, read before it is written"
  (declare (type u8 left rd rn rm))
  (rec-a64 (if (= left 1) (a64w lslv-64 :rd 17 :rn rn :rm rm) (a64w lsrv-64 :rd 17 :rn rn :rm rm)))
  (rec-a64 (a64w ubfm-64 :rd 16 :rn rm :n 1 :immr 6 :imms 6))
  (rec-a64 (a64-add-word 64 16 16 1 t))
  (rec-a64 (a64w and-log-shift-64 :rd rd :rn 17 :rm 16 :shift 0 :imm6 0)))

(defun rec-a64-rev16 (dst src)
  "REV16 Wdst, Wsrc: each halfword's two bytes swapped (X17, the emitter's scratch, takes a swapped store's value)"
  (declare (type u8 dst src))
  (rec-a64 (a64w rev16-int-32 :rd dst :rn src)))

(defun rec-a64-rev32 (dst src)
  "REV Wdst, Wsrc: reverse the 4 bytes of a 32-bit word"
  (declare (type u8 dst src))
  (rec-a64 (a64w rev-32 :rd dst :rn src)))

(defun rec-a64-rev64 (dst src)
  "REV Xdst, Xsrc: reverse the 8 bytes of a 64-bit doubleword (opc=11, bit 10 set)"
  (declare (type u8 dst src))
  (rec-a64 (logior (a64w rev-64 :rd dst :rn src) (ash 1 10))))

(defun rec-a64-mem (load width r addr)
  "a load (LOAD 1, zero-extended) or store of WIDTH bits of register R at guest address register ADDR (its low
   32 bits): [membase, Waddr, UXTW]"
  (declare (type u8 load width r addr))
  (a64-access width load r (rec-reg :membase) addr :guest)
  nil)

;;; ---- branches inside the block -------------------------------------------------------------------

(defun rec-a64-b (target)
  "B to TARGET, an offset in the block"
  (declare (type u32 target))
  (rec-a64 (a64w b-uncond :imm26 (ash (wrap 28 (- target *rec-pos*)) -2))))

(defun rec-emit-jmp (target)
  "a branch to TARGET in the block"
  (declare (type u32 target))
  (rec-a64-b target))

(defun rec-patch-rel32 (at)
  "the branch whose word ends at AT goes to the current position: a B's imm26 (its bits 31-26 000101), else a
   B.cond's, CBZ's or CBNZ's imm19 (bits 23-5)"
  (declare (type u32 at))
  (let* ((p (- at 4))
         (w (logior (aref *rec-code* p) (ash (aref *rec-code* (+ p 1)) 8) (ash (aref *rec-code* (+ p 2)) 16)
                    (ash (aref *rec-code* (+ p 3)) 24)))
         (d (ash (wrap 28 (- *rec-pos* p)) -2)))
    (declare (type u32 p) (type u64 w d))
    (setq w (if (= (ldb (byte 6 26) w) 5)
                (logior (logand w #xFC000000) (logand d #x3FFFFFF))
                (logior (logand w #xFF00001F) (ash (logand d #x7FFFF) 5))))
    (dotimes (k 4) (setf (aref *rec-code* (+ p k)) (ldb (byte 8 (* 8 k)) w))))
  nil)

(defun rec-a64-bcond (cond)
  "B.COND with its target left for REC-PATCH-REL32 -> where it ends"
  (declare (type u8 cond))
  (rec-a64 (a64w b-cond :cond cond :imm19 0))
  *rec-pos*)

;;; ---- the frame (derived from DEFABI via ABI-FRAME-LAYOUT) -------------------------------------------

(defmacro rec-a64-emit-callee-saves (store-p)
  "emit STP (STORE-P true, ascending) or LDP (descending) pairs for every callee-saved register in DEFABI"
  (let* ((lay (a64-frame))
         (base (getf lay :save-base))
         (step (getf lay :slot-bytes))
         (regs (getf lay :save-regs))
         (pairs (loop for tail on regs by #'cddr
                      for off from base by (* 2 step)
                      collect (list (first tail) (second tail) (ash off -3)))))
    `(progn
       ,@(loop for (r1 r2 idx) in (if store-p pairs (reverse pairs))
               collect (if r2
                           (if store-p
                               `(rec-a64 (a64w stp-64-off :rt ,r1 :rt2 ,r2 :rn +a64-zr+ :imm7 ,idx))
                               `(rec-a64 (a64w ldp-64-off :rt ,r1 :rt2 ,r2 :rn +a64-zr+ :imm7 ,idx)))
                           (if store-p
                               `(rec-a64 (a64w str-64-uimm :rt ,r1 :rn +a64-zr+ :imm12 ,idx))
                               `(rec-a64 (a64w ldr-64-uimm :rt ,r1 :rn +a64-zr+ :imm12 ,idx))))))))

(defun rec-emit-pops ()
  "undo the entry's frame: restore callee-saved registers and FP/LR pair"
  (rec-a64-emit-callee-saves nil)
  (rec-a64 (a64w ldp-64-post :rt +a64-fp+ :rt2 +a64-lr+ :rn +a64-zr+ :imm7 +a64-frame-slots+))
  nil)

(defun rec-fp-reset-word ()
  "the host's reset FP control register value (FPCR 0 on A64)"
  0)

(defun rec-fp-mode-load (word)
  "load FPCR with the 32-bit control word WORD: fixed 3 words (12 bytes: MOVZ, MOVK, MSR FPCR, X16)"
  (declare (type u32 word))
  (rec-a64 (a64-wide-word :zero +a64-ip0+ 0 (ldb (byte 16 0) word)))
  (rec-a64 (a64-wide-word :keep +a64-ip0+ 1 (ldb (byte 16 16) word)))
  (rec-a64 (a64w msr-reg :o0 1 :op1 3 :crn 4 :crm 4 :op2 0 :rt +a64-ip0+))
  nil)

(defun rec-emit-epilogue ()
  ;; a linked block returns the instructions of the blocks the chain ran before it too (W0 += the record's total)
  (when (= *rec-chain* 1)
    (rec-a64 (a64w ldr-64-uimm :rt +a64-ip0+ :rn +a64-zr+ :imm12 +a64-chain-slot-idx+))
    (rec-a64 (a64w ldr-32-uimm :rt +a64-ip1+ :rn +a64-ip0+ :imm12 0))
    (rec-a64 (a64w add-addsub-shift-32 :rd +a64-ret0+ :rn +a64-ret0+ :rm +a64-ip1+ :shift 0 :imm6 0)))
  (when (and (= *rec-aot* 0) (/= *rec-fp-chain-word* +rec-fp-reset+))
    (rec-fp-mode-load (rec-fp-reset-word)))
  (rec-emit-pops)
  (rec-a64 (a64w ret :rn +a64-lr+)))

(defun rec-emit-prologue ()
  "-> the entry offset. The exit sequence comes first, so that early exits branch back to a known place"
  (setq *rec-npool* 0 *rec-nfix* 0)
  (when (= *rec-aot-internal* 1)
    (let ((entry (rec-prologue-begin)))
      (declare (type u32 entry))
      (setq *rec-aot-inner* entry *rec-dirty* (1- (ash 1 (+ *rec-nalias* *rec-aot-extra-n*))))
      (return-from rec-emit-prologue entry)))
  (let ((entry (rec-prologue-begin)))
    (declare (type u32 entry))
    (rec-a64 (a64w stp-64-pre :rt +a64-fp+ :rt2 +a64-lr+ :rn +a64-zr+ :imm7 (wrap 7 (- +a64-frame-slots+))))
    (when (= *rec-chain* 1) (rec-a64 (a64w str-64-uimm :rt +a64-a2+ :rn +a64-zr+ :imm12 +a64-chain-slot-idx+)))
    (rec-a64-emit-callee-saves t)
    (rec-mov (rec-reg :context) +a64-a0+)
    (rec-mov (rec-reg :membase) +a64-a1+)
    (when (= *rec-aot* 1)
      (setq *rec-aot-save-k* (- *rec-pos* entry)))
    (when (and (= *rec-aot* 0) (/= *rec-fp-chain-word* +rec-fp-reset+))
      (rec-fp-mode-load *rec-fp-chain-word*))
    (rec-prologue-finish entry)))

(defmacro a64-skip () '(rec-a64 (a64w b-uncond :imm26 0)))

(defun rec-a64-and-mask (dst src mask)
  (declare (type u8 dst src) (type u32 mask))
  (rec-mov-imm +a64-ip1+ mask)
  (rec-a64 (a64w and-log-shift-32 :rd dst :rn src :rm +a64-ip1+ :shift 0 :imm6 0)))

(defun rec-emit-branch-select (r off target past indirect)
  (declare (type u8 r indirect) (type u32 off target past))
  (rec-a64-ctx 4 1 r off)
  (when (= indirect 0)
    (rec-a64 (a64w subs-addsub-imm-32 :rd +a64-zr+ :rn r :imm12 0 :sh 0))
    (rec-mov-imm +a64-ip0+ target)
    (rec-mov-imm +a64-ip1+ past)
    (rec-a64 (a64w csel-32 :rd r :rn +a64-ip0+ :rm +a64-ip1+ :cond 1)))
  nil)

(defun rec-emit-branch-taken (r off indirect)
  (declare (type u8 r indirect) (type u32 off))
  (if (= indirect 1) (rec-mov-imm r 1)
      (rec-a64-ctx 4 1 r off)))

(defun rec-emit-end-pc-step (r bytes mask)
  (declare (type u8 r bytes) (type u32 mask))
  (rec-a64 (a64-add-word 32 r r bytes))
  (unless (= mask 0) (rec-a64-and-mask r r mask))
  nil)

(defun rec-emit-stack-init (h base sp mask)
  (declare (type u8 h base) (type u16 sp) (type u32 mask))
  (rec-load-gpr +a64-ip0+ sp)
  (rec-a64-and-mask +a64-ip0+ +a64-ip0+ mask)
  (rec-a64 (a64w add-addsub-ext-64 :rd h :rn base :rm +a64-ip0+ :option 2 :imm3 0)))

(defun rec-emit-stack-add (h off)
  "OFF is the guest's signed increment in a 32-bit word"
  (declare (type u8 h) (type u32 off))
  (cond ((< off 4096) (rec-a64 (a64-add-word 64 h h off)))
        ((> off #xfffff000) (rec-a64 (a64-add-word 64 h h (wrap 32 (- off)) t)))
        (t (rec-mov-imm +a64-ip0+ (wrap 64 (sext 32 off)))
           (rec-a64 (a64-add-word 64 h h +a64-ip0+ nil t)))))

(defun rec-emit-stack-access (h load width r off)
  (declare (type u8 h load width r) (type (signed-byte 32) off))
  (let ((size (rec-slot-bytes width)))
    (if (and (>= off 0) (= (logand off (- size 1)) 0) (< off (* size 4096)))
        (a64-access size load r h (ash off (case size (1 0) (2 -1) (t -2))) :scaled)
        (progn (rec-mov-imm +a64-ip0+ (wrap 64 off))
               (a64-access size load r h +a64-ip0+ :context)))))

(defun rec-a64-sub-imm32 (dst src imm)
  (declare (type u8 dst src) (type u32 imm))
  (if (< imm 4096)
      (rec-a64 (a64w sub-addsub-imm-32 :rd dst :rn src :sh 0 :imm12 imm))
      (progn (rec-mov-imm +a64-ip1+ imm)
             (rec-a64 (a64w sub-addsub-shift-32 :rd dst :rn src :rm +a64-ip1+ :shift 0 :imm6 0)))))

(defun rec-a64-cmp-imm32 (src imm)
  (declare (type u8 src) (type u32 imm))
  (if (< imm 4096)
      (rec-a64 (a64w subs-addsub-imm-32 :rd +a64-zr+ :rn src :sh 0 :imm12 imm))
      (progn (rec-mov-imm +a64-ip1+ imm)
             (rec-a64 (a64w subs-addsub-shift-32 :rd +a64-zr+ :rn src :rm +a64-ip1+ :shift 0 :imm6 0)))))

(defun rec-mov-u32 (dst src)
  "32-bit zero-extending register move Wdst = Wsrc"
  (declare (type u8 dst src))
  (rec-a64 (a64w orr-log-shift-32 :rd dst :rn +a64-zr+ :rm src :shift 0 :imm6 0)))

(defun rec-emit-mask-u32 (dst src mask)
  "Wdst = Wsrc & MASK"
  (declare (type u8 dst src) (type u32 mask))
  (rec-a64-and-mask dst src mask))

(defun rec-emit-sext32-guard (k0 k1)
  "branch out unless X_K0 holds a sign-extended 32-bit value (using X_K1 as scratch)"
  (declare (type u8 k0 k1))
  (rec-a64 (a64w sbfm-64 :rd k1 :rn k0 :n 1 :immr 0 :imms 31))
  (rec-a64 (a64w subs-addsub-shift-64 :rd +a64-zr+ :rn k0 :rm k1 :shift 0 :imm6 0))
  (rec-a64-bcond 1))

(defun rec-emit-range-guard (dst src mask base limit inclusive)
  "Wdst = (Wsrc & MASK) - BASE; branch out unless Wdst < LIMIT (INCLUSIVE 1: <= LIMIT)"
  (declare (type u8 dst src inclusive) (type u32 mask base limit))
  (rec-a64-and-mask dst src mask)
  (rec-a64-sub-imm32 dst dst base)
  (rec-emit-cmp-u32-branch dst limit (if (= inclusive 1) 2 1)))

(defun rec-emit-window-guard (dst src base size)
  "Wdst = Wsrc - BASE; branch to window when Wdst < SIZE (unsigned)"
  (declare (type u8 dst src) (type u32 base size))
  (rec-a64-sub-imm32 dst src base)
  (rec-emit-cmp-u32-branch dst size 0))

(defun rec-emit-cmp-u32-branch (r imm cond)
  "compare 32-bit unsigned Wr against IMM and branch when COND holds (0: <, 1: >=, 2: >)"
  (declare (type u8 r cond) (type u32 imm))
  (rec-a64-cmp-imm32 r imm)
  (rec-a64-bcond (case cond (0 3) (1 2) (t 8))))

(defun rec-emit-test-u32-nz (r mask)
  "branch out when (Wr & MASK) != 0"
  (declare (type u8 r) (type u32 mask))
  (rec-mov-imm +a64-ip1+ mask)
  (rec-a64 (a64w ands-log-shift-32 :rd +a64-zr+ :rn r :rm +a64-ip1+ :shift 0 :imm6 0))
  (rec-a64-bcond 1))

(defun rec-emit-code-line-check (addr base shift lines-addr k l)
  "branch out when code-watch byte at LINES-ADDR[((ADDR - BASE) >> SHIFT)] is nonzero"
  (declare (type u8 addr shift k l) (type u32 base) (type u64 lines-addr))
  (if (= base 0) (rec-mov-u32 k addr) (rec-a64-sub-imm32 k addr base))
  (rec-a64 (a64w ubfm-32 :rd k :rn k :n 0 :immr shift :imms 31))
  (rec-mov-imm l lines-addr)
  (a64-access 8 1 +a64-ip0+ l k :guest)
  (rec-a64 (a64w cbnz-32 :rt +a64-ip0+ :imm19 0))
  *rec-pos*)

(defun rec-emit-stack-code-line-check (h membase off shift lines-addr k l)
  "branch out when code-watch byte for direct-stack store at H + OFF is nonzero"
  (declare (type u8 h membase shift k l) (type (signed-byte 32) off) (type u64 lines-addr))
  (rec-a64 (a64w sub-addsub-shift-64 :rd k :rn h :rm membase :shift 0 :imm6 0))
  (unless (= off 0) (rec-emit-stack-add k (wrap 32 off)))
  (rec-a64 (a64w ubfm-64 :rd k :rn k :n 1 :immr shift :imms 63))
  (rec-mov-imm l lines-addr)
  (a64-access 1 1 +a64-ip0+ l k :context)
  (rec-a64 (a64w cbnz-32 :rt +a64-ip0+ :imm19 0))
  *rec-pos*)

(defun rec-emit-ram-read (width k0 k1 high bswap)
  "read WIDTH bits from guest RAM offset K1 into K0 (and HIGH state slot for 128-bit), optional BSWAP"
  (declare (type u32 width high) (type u8 k0 k1 bswap))
  (case width
    (8 (rec-a64-mem 1 8 k0 k1))
    (16 (rec-a64-mem 1 16 k0 k1)
        (when (= bswap 1) (rec-a64-rev16 k0 k0)))
    (32 (rec-a64-mem 1 32 k0 k1)
        (when (= bswap 1) (rec-a64-rev32 k0 k0)))
    (64 (rec-a64-mem 1 64 k0 k1)
        (when (= bswap 1) (rec-a64-rev64 k0 k0)))
    (t (rec-a64-mem 1 64 k0 k1)
       (rec-a64 (a64-add-word 32 k1 k1 8))
       (rec-a64-mem 1 64 k1 k1)
       (rec-state-out high 64 k1)))
  nil)

(defun rec-emit-ram-write (width v k1 high bswap)
  "write WIDTH bits of V (and HIGH state slot for 128-bit) to guest RAM offset K1, optional BSWAP"
  (declare (type u32 width high) (type u8 v k1 bswap))
  (let ((val v))
    (declare (type u8 val))
    (when (= bswap 1)
      (case width
        (16 (rec-a64-rev16 +a64-ip1+ v) (setq val +a64-ip1+))
        (32 (rec-a64-rev32 +a64-ip1+ v) (setq val +a64-ip1+))
        (64 (rec-a64-rev64 +a64-ip1+ v) (setq val +a64-ip1+))))
    (case width
      (8 (rec-a64-mem 0 8 val k1))
      (16 (rec-a64-mem 0 16 val k1))
      (32 (rec-a64-mem 0 32 val k1))
      (64 (rec-a64-mem 0 64 val k1))
      (t (rec-a64-mem 0 64 v k1)
         (rec-a64-ctx 8 1 v high)
         (rec-a64 (a64-add-word 32 k1 k1 8))
         (rec-a64-mem 0 64 v k1))))
  nil)

(defun rec-emit-window-access (store width r idx base bswap)
  "read (STORE 0) or write (STORE 1) WIDTH bits of R at [membase + IDX + BASE], optional BSWAP"
  (declare (type u8 store r idx bswap) (type u32 width) (type (signed-byte 32) base))
  (let ((b (wrap 32 base)))
    (declare (type u32 b))
    (cond ((= b 0) (rec-mov-u32 +a64-ip0+ idx))
          ((< b 4096) (rec-a64 (a64-add-word 32 +a64-ip0+ idx b)))
          (t (rec-mov-imm +a64-ip0+ b)
             (rec-a64 (a64w add-addsub-shift-32 :rd +a64-ip0+ :rn idx :rm +a64-ip0+ :shift 0 :imm6 0)))))
  (if (= store 1)
      (let ((val r))
        (declare (type u8 val))
        (when (= bswap 1)
          (case width
            (16 (rec-a64-rev16 +a64-ip1+ r) (setq val +a64-ip1+))
            (32 (rec-a64-rev32 +a64-ip1+ r) (setq val +a64-ip1+))))
        (rec-a64-mem 0 width val +a64-ip0+))
      (progn
        (rec-a64-mem 1 width r +a64-ip0+)
        (when (= bswap 1)
          (case width
            (16 (rec-a64-rev16 r r))
            (32 (rec-a64-rev32 r r))))))
  nil)

(defun rec-emit-state-branch-zero (off width nz)
  (declare (type u32 off) (type u8 width nz))
  (rec-a64-ctx (rec-slot-bytes width) 1 +a64-ip1+ off)
  (rec-a64 (if (= nz 1) (a64w cbnz-32 :rt +a64-ip1+ :imm19 0)
               (a64w cbz-32 :rt +a64-ip1+ :imm19 0)))
  *rec-pos*)

(define-rec-block-exit 0 a64-skip)

;;; ---- links between blocks (hosts.lisp): a linked block's normal exit goes straight on to the next ----------
;;; X15 holds the chain record and X9 the cell, both scratch at a block's end (every alias stored); the record's
;;; fields: total (u32 at 0), left (u32 at 4), the cell returned from (u64 at 8), native (u32 at 16); a cell's:
;;; entry (u64 at 0), guest pc (u64 at 8), length (u32 at 16).

(defun rec-a64-imm64-fixed (r v)
  "MOVZ and three MOVKs: R = V in four words whatever V is, so that rec-cell-repatch can rewrite them"
  (declare (type u8 r) (type u64 v))
  (rec-a64 (a64-wide-word :zero r 0 (ldb (byte 16 0) v)))
  (dotimes (k 3) (rec-a64 (a64-wide-word :keep r (+ k 1) (ldb (byte 16 (* 16 (+ k 1))) v)))))

(defun rec-cell-repatch-at (imm-pos cell)
  "rewrite the four MOVZ/MOVK words ending at IMM-POS in *rec-code* to CELL's host address"
  (declare (type u32 imm-pos cell))
  (let ((a (host-code-link-at cell)))
    (declare (type u64 a))
    (dotimes (k 4)
      (let* ((p (+ (- imm-pos 16) (* 4 k)))
             (w (logior (aref *rec-code* p) (ash (aref *rec-code* (+ p 1)) 8) (ash (aref *rec-code* (+ p 2)) 16)
                        (ash (aref *rec-code* (+ p 3)) 24))))
        (declare (type u32 p) (type u64 w))
        (setq w (logior (logand w #xFFE0001F) (ash (ldb (byte 16 (* 16 k)) a) 5)))
        (dotimes (j 4) (setf (aref *rec-code* (+ p j)) (ldb (byte 8 (* 8 j)) w))))))
  nil)

(defun rec-a64-record-add (off v sub)
  "the chain record's u32 at OFF (X15) plus V, or minus it when SUB is 1"
  (declare (type u32 off v) (type u8 sub))
  (rec-a64 (a64w ldr-32-uimm :rt +a64-ip1+ :rn 15 :imm12 (ash off -2)))
  (if (< v 4096)
      (rec-a64 (if (= sub 1) (a64-add-word 32 +a64-ip1+ +a64-ip1+ v t)
                   (a64-add-word 32 +a64-ip1+ +a64-ip1+ v)))
      (progn (rec-mov-imm 10 v)
             (rec-a64 (if (= sub 1) (a64-add-word 32 +a64-ip1+ +a64-ip1+ 10 t t)
                          (a64-add-word 32 +a64-ip1+ +a64-ip1+ 10 nil t)))))
  (rec-a64 (a64w str-32-uimm :rt +a64-ip1+ :rn 15 :imm12 (ash off -2))))

(defun rec-emit-chain-add-native (delta)
  (declare (type u32 delta))
  ;; Early exits bypass rec-emit-link, so reload the saved chain pointer here too.
  (rec-a64 (a64w ldr-64-uimm :rt 15 :rn +a64-zr+ :imm12 +a64-chain-slot-idx+))
  (rec-a64-record-add 16 delta 0))

(defun rec-guard-scratch-mask ()
  "A64 link-guard primitives use caller-saved scratch registers (X10, X11, X12); no extra callee-saved
   registers need saving"
  0)

(defun rec-guard-begin-diff64 (off-a off-b)
  "start a link guard with X10 nonzero unless the 64-bit state slots at OFF-A and OFF-B are equal"
  (declare (type u32 off-a off-b))
  (rec-a64-ctx 8 1 10 off-a)
  (rec-a64-ctx 8 1 11 off-b)
  (rec-a64 (a64w eor-log-shift-64 :rd 10 :rn 10 :rm 11 :shift 0 :imm6 0))
  nil)

(defun rec-guard-or-slot8 (off)
  "OR the zero-extended 8-bit state slot at OFF into the link-guard accumulator X10"
  (declare (type u32 off))
  (rec-a64-ctx 1 1 11 off)
  (rec-a64 (a64w orr-log-shift-64 :rd 10 :rn 10 :rm 11 :shift 0 :imm6 0))
  nil)

(defun rec-guard-or-slot32-mask (off mask)
  "OR (slot32[OFF] & MASK) into the link-guard accumulator X10"
  (declare (type u32 off mask))
  (rec-a64-ctx 4 1 11 off)
  (rec-a64-and-mask 11 11 mask)
  (rec-a64 (a64w orr-log-shift-64 :rd 10 :rn 10 :rm 11 :shift 0 :imm6 0))
  nil)

(defun rec-guard-or-gpr-sub-mask (gpr base mask)
  "OR (((u32)GPR - BASE) & MASK) into the link-guard accumulator X10"
  (declare (type u16 gpr) (type u32 base mask))
  (rec-load-gpr 11 gpr)
  (rec-a64-sub-imm32 11 11 base)
  (rec-a64-and-mask 11 11 mask)
  (rec-a64 (a64w orr-log-shift-64 :rd 10 :rn 10 :rm 11 :shift 0 :imm6 0))
  nil)

(defun rec-guard-finish ()
  "finish a link guard: branch out when X10 is nonzero -> where that branch ends"
  (rec-a64 (a64w cbnz-64 :rt 10 :imm19 0))
  *rec-pos*)

(defun rec-guard-slot8 (off)
  "link guard that branches out when the 8-bit slot at OFF is nonzero -> where that branch ends
   (uses X10 only; preserves X9 and X15)"
  (declare (type u32 off))
  (rec-a64-ctx 1 1 10 off)
  (rec-a64 (a64w cbnz-32 :rt 10 :imm19 0))
  *rec-pos*)

(defun rec-guard-slot8-mask-or-imm (off8 off-mask off-stat imm)
  "link guard that branches out when the boolean (0/1) 8-bit slot at OFF8 is nonzero AND
   (slot32[OFF-MASK] & (slot32[OFF-STAT] | IMM)) != 0 -> where that branch ends
   (uses X10, X11 and X12; preserves X9 and X15)"
  (declare (type u32 off8 off-mask off-stat imm))
  (rec-a64-ctx 1 1 10 off8)
  (rec-a64 (a64w sub-addsub-shift-32 :rd 10 :rn +a64-zr+ :rm 10 :shift 0 :imm6 0))
  (rec-a64-ctx 4 1 11 off-mask)
  (rec-a64 (a64w and-log-shift-32 :rd 10 :rn 10 :rm 11 :shift 0 :imm6 0))
  (rec-a64-ctx 4 1 11 off-stat)
  (when (/= imm 0)
    (rec-mov-imm 12 imm)
    (rec-a64 (a64w orr-log-shift-32 :rd 11 :rn 11 :rm 12 :shift 0 :imm6 0)))
  (rec-a64 (a64w ands-log-shift-32 :rd +a64-zr+ :rn 10 :rm 11 :shift 0 :imm6 0))
  (rec-a64-bcond 1))

(defun rec-emit-link-guard-call (fn-addr)
  "link guard that calls C predicate FN-ADDR(context, cell-index), preserving X9 (cell) and X15 (chain record),
   and branches out when the returned C bool (W0 low byte) is nonzero -> where that branch ends"
  (declare (type u64 fn-addr))
  (rec-a64 (a64w stp-64-pre :rt 9 :rt2 15 :rn +a64-zr+ :imm7 #x7E))         ; stp x9, x15, [sp, #-16]!
  (rec-mov-imm +a64-ip0+ (host-code-link-at 0))
  (rec-a64 (a64w sub-addsub-shift-64 :rd 1 :rn 9 :rm +a64-ip0+ :shift 0 :imm6 0))
  (rec-a64 (a64w ubfm-64 :rd 1 :rn 1 :n 1 :immr 5 :imms 63))               ; x1 = (cell - link0) >> 5
  (rec-mov 0 (rec-reg :context))                                           ; x0 = context
  (rec-fp-for-c)
  (rec-emit-entry-call fn-addr 0)
  (rec-fp-after-c-to *rec-fp-chain-word*)
  (rec-a64 (a64w ldp-64-post :rt 9 :rt2 15 :rn +a64-zr+ :imm7 2))          ; ldp x9, x15, [sp], #16
  (rec-a64 (a64w ands-log-imm-32 :rd +a64-zr+ :rn 0 :n 0 :immr 0 :imms 7)) ; tst w0, #0xff
  (rec-a64-bcond 1))                                                       ; b.ne out

(defmacro rec-bulk-dst-reg () 10)
(defmacro rec-bulk-src-reg () 11)
(defmacro rec-bulk-tmp-reg () 12)

(defun rec-emit-bulk-mem (kind dst src fill n)
  "inline bulk fill (KIND 1, byte FILL) or forward copy (KIND 2) of N bytes at physical offsets DST (and SRC)
   in [membase + offset]; for KIND 2 returns the overlap-fail branch patch ((u32)(dst - src) < N), else 0"
  (declare (type u8 kind dst src fill) (type u64 n))
  (let ((ov 0))
    (declare (type u32 ov))
    (when (= kind 2)
      ;; the overlap a forward copy gets wrong (or the same address): (u32)(dst - src) < N
      (rec-a64 (a64w sub-addsub-shift-32 :rd 12 :rn dst :rm src :shift 0 :imm6 0))
      (rec-a64-cmp-imm32 12 (wrap 32 n))
      (setq ov (rec-a64-bcond 3))
      (rec-a64 (a64w add-addsub-ext-64 :rd src :rn (rec-reg :membase) :rm src :option 2 :imm3 0)))
    (rec-a64 (a64w add-addsub-ext-64 :rd dst :rn (rec-reg :membase) :rm dst :option 2 :imm3 0))
    (unless (= n 0)
      (rec-mov-imm 13 n)
      (if (= kind 1)
          (progn
            (rec-mov-imm 14 fill)
            (let ((loop-at *rec-pos*))
              (declare (type u32 loop-at))
              (rec-a64 (a64w strb-post :rt 14 :rn dst :imm9 1))
              (rec-a64 (a64w subs-addsub-imm-64 :rd 13 :rn 13 :sh 0 :imm12 1))
              (rec-a64 (a64w b-cond :cond 1 :imm19 (logand (ash (wrap 21 (- loop-at *rec-pos*)) -2) #x7FFFF)))))
          (let ((loop-at *rec-pos*))
            (declare (type u32 loop-at))
            (rec-a64 (a64w ldrb-post :rt 14 :rn src :imm9 1))
            (rec-a64 (a64w strb-post :rt 14 :rn dst :imm9 1))
            (rec-a64 (a64w subs-addsub-imm-64 :rd 13 :rn 13 :sh 0 :imm12 1))
            (rec-a64 (a64w b-cond :cond 1 :imm19 (logand (ash (wrap 21 (- loop-at *rec-pos*)) -2) #x7FFFF))))))
    ov))

(defmacro a64-link-epoch-page (off)
  `(progn
     (rec-a64 (a64w ldrb-uimm :rt 13 :rn 9 :imm12 ,off))
     (rec-a64 (a64w ldr-64-reg :rt 13 :rn 12 :rm 13 :option 3 :s 1))
     (a64-branch-if :ltu 64 11 13)))

(defmacro rec-a64-chain-entry-off ()
  "exact byte offset from a chained A64 block's C entry to its post-prologue chain entry"
  (let* ((abi (a64-abi))
         (args (abi-arg-numbers abi))
         (nwords (+ 2 (ceiling (length (getf (a64-frame) :save-regs)) 2)))
         (ctx (first (regmap-numbers :context)))
         (mem (first (regmap-numbers-opt :membase))))
    (+ (* 4 nwords)
       (if (eql ctx (first args)) 0 4)
       (if (or (null mem) (eql mem (second args))) 0 4))))

(defun rec-emit-link (n cost)
  "a linked block's normal end, its pc stored: N added to the chain's total and COST taken from what is left;
   then straight on to the target block's post-prologue chain entry when its cell matches and fits in what is
   left; else return, the cell recorded for the run loop."
  (declare (type u32 n cost))
  (emit-rec-two-way-link
    :begin (progn
             (rec-a64 (a64w ldr-64-uimm :rt 15 :rn +a64-zr+ :imm12 +a64-chain-slot-idx+))
             (rec-a64-record-add 0 n 0)
             (rec-a64-record-add 4 cost 1)
             (rec-a64-record-add 16 *rec-native-before* 0))
    :zero-ret (rec-mov-imm 0 0)
    :load-cell (rec-a64-imm64-fixed 9 (host-code-link-at *rec-cell-now*))
    :guard-byte (progn
                  (rec-a64-ctx 1 1 10 *rec-chain-guard*)
                  (rec-a64 (a64w cbnz-32 :rt 10 :imm19 0))
                  *rec-pos*)
    :step-inst (progn
                 (rec-a64 (a64w ldr-32-uimm :rt 10 :rn 15 :imm12 10))
                 (rec-a64 (a64w add-addsub-shift-64 :rd 9 :rn 9 :rm 10 :shift 0 :imm6 (if (= *rec-link-ways* 2) 6 5))))
    :load-pc (progn
               (if (= *rec-pc-bytes* 8)
                   (rec-a64-ctx 8 1 14 (rec-pc-off))
                   (rec-a64-ctx 4 1 14 (rec-pc-off)))
               (when (>= *rec-link-ctx-off* 0)
                 (rec-a64-ctx 8 1 10 *rec-link-ctx-off*)
                 (rec-a64 (a64w eor-log-shift-64 :rd 14 :rn 14 :rm 10 :shift 0 :imm6 0))))
    :load-entry-zero (progn
                       (rec-a64 (a64w ldr-64-uimm :rt 10 :rn 9 :imm12 0))
                       (rec-a64 (a64w cbz-64 :rt 10 :imm19 0))
                       *rec-pos*)
    :test-key (progn
                (rec-a64 (a64w ldr-64-uimm :rt 11 :rn 9 :imm12 1))
                (a64-branch-if :eq 64 11 14 t))
    :epoch-prep (progn
                  (rec-a64 (a64w ldr-64-uimm :rt 11 :rn 9 :imm12 3))
                  (rec-a64 (a64w ldr-64-uimm :rt 12 :rn 15 :imm12 6)))
    :epoch-page a64-link-epoch-page
    :test-short (progn
                  (rec-a64 (a64w ldr-32-uimm :rt 11 :rn 9 :imm12 4))
                  (rec-a64 (a64w ldr-32-uimm :rt 12 :rn 15 :imm12 1))
                  (a64-branch-if :ltu 32 12 11))
    :emit-hit (progn
                (rec-a64 (a64-add-word 64 10 10
                                       (+ (rec-a64-chain-entry-off)
                                          (if (/= *rec-fp-chain-word* +rec-fp-reset+) 12 0))))
                (rec-a64 (a64w br :rn 10)))
    :advance-way1 (rec-a64 (a64-add-word 64 9 9 32))
    :store-missed (rec-a64 (a64w str-64-uimm :rt 9 :rn 15 :imm12 1))
    :probe (rec-emit-link-probe hit))
  nil)

;; The table probe (hosts.lisp; x86-64's in emitx86.lisp): a linked exit whose cells name other blocks looks the
;; guest's pc up in block.lisp's table as REC-SLOT does (its home, REC-HOME, then a slot after the other, past other
;; keys and tombstones, to its tag or an empty slot) and goes on into the block it finds as a cell's hit does, where
;; the run loop would: no hook at its start, one instruction at least and no more than is left of the budget.
;;
;; The order: block.lisp writes a block's code (copied and its caches cleaned and invalidated to the point of
;; unification, the region's host_icache_flush, whose last barriers are DSB ISH), then its entry, length and hook,
;; then its tag with a store-release (host-rec-tag-set: __atomic_store_n RELEASE, an STLR). The stub reads the tag
;; with a load-acquire (LDAR), so a tag it finds orders every later load of that slot's fields after it: they hold
;; what was written before the tag ([ARMARM] chapter B2, the memory model's Load-Acquire and Store-Release, section
;; from memory: *(unverified)*). The code they name was cleaned and invalidated for every core before the release,
;; and an address of the region takes new code only after a drop of every block, which stops the other threads
;; (rec-reset): the entry the probe takes needs no more than the run loop's entry through the same slot.
;;
;; The lookup is one stub for the run (REC-PROBE-STUB-ENSURE, in the stubs' memory no drop resets: host-code-stub),
;; a leaf the exit calls with BLR (the stubs' memory and the region are separate mappings, which a BL's 128 MiB may
;; not reach): the guest's pc from the context, X15 the chain record -> X10 the block's entry, counted in the chain
;; record (u32 at 36), or 0. It takes X10 to X14, X16, X17 and X30, as the exit's own code does (X30 is in the
;; block's frame, the pops take it back), and keeps X9 (the cell the run loop fills where it misses) and X15.

(defun rec-probe-stub-write-at (tags entries lens hooks base shift bits)
  "the table probe's stub (above) in *rec-code* from 0 -> its length: the table's tags (u64), entries (u32), lengths
   and hooks (u8) at the host addresses TAGS, ENTRIES, LENS and HOOKS, an entry an offset from BASE, a key hashed
   from bit SHIFT on into 2^BITS slots (REC-HOME)"
  (declare (type u64 tags entries lens hooks base) (type u8 shift bits))
  (setq *rec-pos* 0)
  (let ((loop 0) (found 0) (empty 0) (hooked 0) (unfit 0))
    (declare (type u32 loop found empty hooked unfit))
    ;; x11: the key, the guest's pc; x12: its home slot
    (rec-a64-ctx (if (= *rec-pc-bytes* 8) 8 4) 1 11 (rec-pc-off))
    (rec-a64 (a64w ubfm-64 :rd 12 :rn 11 :n 1 :immr shift :imms 63))           ; lsr x12, x11, #shift
    (rec-mov-imm 13 #x9E3779B97F4A7C15)
    (rec-a64 (a64w madd-64 :rd 12 :rn 12 :rm 13 :ra +a64-zr+))                 ; mul x12, x12, x13
    (rec-a64 (a64w ubfm-64 :rd 12 :rn 12 :n 1 :immr (- 64 bits) :imms 63))     ; lsr x12, x12, #(64 - bits)
    ;; x11: the tag, key + 1; x13: the tags
    (rec-a64 (a64-add-word 64 11 11 1))
    (rec-mov-imm 13 tags)
    (setq loop *rec-pos*)
    (rec-a64 (a64w add-addsub-shift-64 :rd 14 :rn 13 :rm 12 :shift 0 :imm6 3)) ; x14 = &tags[x12]
    (rec-a64 (a64w ldar-64 :rt 14 :rn 14))                                     ; the slot's tag, load-acquire
    (setq found (a64-branch-if :eq 64 14 11))
    (rec-a64 (a64w cbz-64 :rt 14 :imm19 0))                                    ; an empty slot: no block
    (setq empty *rec-pos*)
    (rec-a64 (a64-add-word 32 12 12 1))                                        ; the next slot
    (rec-a64 (a64w ubfm-32 :rd 12 :rn 12 :n 0 :immr 0 :imms (- bits 1)))
    (rec-a64-b loop)
    (rec-patch-rel32 found)
    ;; no hook at its start; 0 < its length <= the budget left (len - 1 below left, unsigned)
    (rec-mov-imm 13 hooks)
    (rec-a64 (a64w ldrb-reg :rt 14 :rn 13 :rm 12 :option 3 :s 0))
    (rec-a64 (a64w cbnz-32 :rt 14 :imm19 0))
    (setq hooked *rec-pos*)
    (rec-mov-imm 13 lens)
    (rec-a64 (a64w ldrb-reg :rt 14 :rn 13 :rm 12 :option 3 :s 0))
    (rec-a64 (a64-add-word 32 14 14 1 t))
    (rec-a64 (a64w ldr-32-uimm :rt 13 :rn 15 :imm12 1))                        ; w13: the budget left
    (setq unfit (a64-branch-if :ltu 32 14 13 t))
    ;; x10: its entry's host address, counted
    (rec-mov-imm 13 entries)
    (rec-a64 (a64w ldr-32-reg :rt 10 :rn 13 :rm 12 :option 3 :s 1))
    (rec-mov-imm 13 base)
    (rec-a64 (a64w add-addsub-shift-64 :rd 10 :rn 13 :rm 10 :shift 0 :imm6 0))
    (rec-a64-record-add 36 1 0)
    (rec-a64 (a64w ret :rn 30))
    ;; none: x10 0
    (rec-patch-rel32 empty)
    (rec-patch-rel32 hooked)
    (rec-patch-rel32 unfit)
    (rec-mov 10 +a64-zr+)
    (rec-a64 (a64w ret :rn 30)))
  *rec-pos*)

(defun rec-lcode-probe-stub-write-at (ftags fepochs fslots entries lens noprobes base
                                      fast-bits word-shift addr-mask page-shift insn-bytes)
  "local-code fast-table probe stub (lcode.lisp, A64) in *rec-code* from 0 -> its length:
   looks up (inst, pc) in the instance's direct-mapped fast table, checks ftag == pc + 1,
   noprobe[slot] == 0, 0 < len <= left, and stamps[p0] <= fepoch and stamps[p1] <= fepoch ->
   X10 = base + entries[slot] (counted in [x15 + 36]), or 0 on miss. Preserves X9, X15 and X30."
  (declare (type u64 ftags fepochs fslots entries lens noprobes base)
           (type u32 addr-mask insn-bytes)
           (type u8 fast-bits word-shift page-shift))
  (setq *rec-pos* 0)
  (let ((tag-miss 0) (noprobe-miss 0) (unfit 0) (stale0 0) (stale1 0))
    (declare (type u32 tag-miss noprobe-miss unfit stale0 stale1))
    ;; w11: pc & addr-mask
    (rec-a64-ctx 4 1 11 (rec-pc-off))
    (rec-mov-imm 13 addr-mask)
    (rec-a64 (a64w and-log-shift-32 :rd 11 :rn 11 :rm 13 :shift 0 :imm6 0))
    ;; x12: f = (inst << fast-bits) | ((pc >> word-shift) & ((1 << fast-bits) - 1))
    (rec-a64 (a64w ldr-32-uimm :rt 12 :rn 15 :imm12 10))
    (rec-a64 (a64w ubfm-64 :rd 12 :rn 12 :n 1 :immr (- 64 fast-bits) :imms (- 63 fast-bits)))
    (rec-a64 (a64w ubfm-32 :rd 14 :rn 11 :n 0 :immr word-shift :imms (min 31 (- (+ word-shift fast-bits) 1))))
    (rec-a64 (a64w orr-log-shift-64 :rd 12 :rn 12 :rm 14 :shift 0 :imm6 0))
    ;; ftag[f] == pc + 1
    (rec-mov-imm 13 ftags)
    (rec-a64 (a64w ldr-32-reg :rt 14 :rn 13 :rm 12 :option 3 :s 1))
    (rec-a64 (a64-add-word 32 14 14 1 t))
    (setq tag-miss (a64-branch-if :eq 32 14 11 t))
    ;; x16: fepoch[f]; x12: slot = fslot[f]
    (rec-mov-imm 13 fepochs)
    (rec-a64 (a64w ldr-64-reg :rt 16 :rn 13 :rm 12 :option 3 :s 1))
    (rec-mov-imm 13 fslots)
    (rec-a64 (a64w ldr-32-reg :rt 12 :rn 13 :rm 12 :option 3 :s 1))
    ;; noprobe[slot] == 0
    (rec-mov-imm 13 noprobes)
    (rec-a64 (a64w ldrb-reg :rt 14 :rn 13 :rm 12 :option 3 :s 0))
    (rec-a64 (a64w cbnz-32 :rt 14 :imm19 0))
    (setq noprobe-miss *rec-pos*)
    ;; 0 < len <= left (w14 = len - 1 < left unsigned)
    (rec-mov-imm 13 lens)
    (rec-a64 (a64w ldrb-reg :rt 14 :rn 13 :rm 12 :option 3 :s 0))
    (rec-a64 (a64-add-word 32 14 14 1 t))
    (rec-a64 (a64w ldr-32-uimm :rt 13 :rn 15 :imm12 1))
    (setq unfit (a64-branch-if :ltu 32 14 13 t))
    ;; w14: p1 = (((len - 1) << word-shift) + (insn-bytes - 1) + pc) & addr-mask >> page-shift
    (when (> word-shift 0)
      (rec-a64 (a64w ubfm-32 :rd 14 :rn 14 :n 0 :immr (- 32 word-shift) :imms (- 31 word-shift))))
    (when (> insn-bytes 1)
      (rec-a64 (a64-add-word 32 14 14 (- insn-bytes 1))))
    (rec-a64 (a64w add-addsub-shift-32 :rd 14 :rn 14 :rm 11 :shift 0 :imm6 0))
    (rec-mov-imm 13 addr-mask)
    (rec-a64 (a64w and-log-shift-32 :rd 14 :rn 14 :rm 13 :shift 0 :imm6 0))
    (rec-a64 (a64w ubfm-32 :rd 14 :rn 14 :n 0 :immr page-shift :imms 31))
    ;; w11: p0 = pc >> page-shift
    (rec-a64 (a64w ubfm-32 :rd 11 :rn 11 :n 0 :immr page-shift :imms 31))
    ;; check stamps[p0] <= fepoch and stamps[p1] <= fepoch
    (rec-a64 (a64w ldr-64-uimm :rt 13 :rn 15 :imm12 6))
    (rec-a64 (a64w ldr-64-reg :rt 17 :rn 13 :rm 11 :option 3 :s 1))
    (setq stale0 (a64-branch-if :ltu 64 16 17))
    (rec-a64 (a64w ldr-64-reg :rt 17 :rn 13 :rm 14 :option 3 :s 1))
    (setq stale1 (a64-branch-if :ltu 64 16 17))
    ;; x10: base + entries[slot], counted in [x15 + 36]
    (rec-mov-imm 13 entries)
    (rec-a64 (a64w ldr-32-reg :rt 10 :rn 13 :rm 12 :option 3 :s 1))
    (rec-mov-imm 13 base)
    (rec-a64 (a64w add-addsub-shift-64 :rd 10 :rn 13 :rm 10 :shift 0 :imm6 0))
    (rec-a64-record-add 36 1 0)
    (rec-a64 (a64w ret :rn 30))
    ;; miss: x10 = 0
    (rec-patch-rel32 tag-miss)
    (rec-patch-rel32 noprobe-miss)
    (rec-patch-rel32 unfit)
    (rec-patch-rel32 stale0)
    (rec-patch-rel32 stale1)
    (rec-mov 10 +a64-zr+)
    (rec-a64 (a64w ret :rn 30)))
  *rec-pos*)

(define-rec-link-helpers :write-from-at t)

(defun rec-emit-link-probe (hit)
  "the table probe of a linked exit (above): its stub called, and on as a cell's hit (HIT, the entry in X10) where
   it found a block; falls through where none may follow"
  (declare (type u32 hit))
  (rec-mov-imm +a64-ip0+ (if (= *rec-cell-per-inst* 1) *rec-lcode-probe-stub* *rec-probe-stub*))
  (rec-a64 (a64w blr :rn +a64-ip0+))
  (rec-a64 (a64w cbnz-64 :rt 10 :imm19 (ash (wrap 21 (- hit *rec-pos*)) -2)))
  nil)

;;; ---- seeds and traps: the interpreter's way beside the native one ------------------------------------

(defun rec-seed-check (off mask set)
  "the test of a seed: the field's bits of the word at [context + OFF] (MASK), then a branch to the
   interpreter's way where the field is not the seed's (SET 1: all ones) -> where that branch ends"
  (declare (type u32 off mask) (type u8 set))
  (rec-flush-dirty)
  (rec-fp-restore-chain)
  (rec-a64-ctx 4 1 +a64-ip1+ off)
  (rec-mov-imm +a64-ip0+ mask)
  (if (= set 1)
      ;; all ones: (w & mask) == mask
      (progn (rec-a64 (a64w and-log-shift-32 :rd +a64-ip1+ :rn +a64-ip1+ :rm +a64-ip0+ :shift 0 :imm6 0))
             (a64-branch-if :eq 32 +a64-ip1+ +a64-ip0+ t))
      (progn (rec-a64 (a64w ands-log-shift-32 :rd +a64-zr+ :rn +a64-ip1+ :rm +a64-ip0+ :shift 0 :imm6 0))
             (rec-a64-bcond 1))))                         ; b.ne: some bit set

(defun rec-trap-check (r)
  "the test of the trap conditions' value in register R (its low 32 bits): a branch to the interpreter's way
   where it is not 0 -> where that branch ends (CBNZ W)"
  (declare (type u8 r))
  (rec-a64 (a64w cbnz-32 :rt r :imm19 0))
  *rec-pos*)

(defun rec-cond-skip (r)
  "the test of a predicate condition's value in register R (its low 32 bits): a branch past the
   instruction's body where it is 0 -> where that branch ends (CBZ W, REC-PATCH-REL32 patches it)"
  (declare (type u8 r))
  (rec-a64 (a64w cbz-32 :rt r :imm19 0))
  *rec-pos*)

(defun rec-slot-mask-update (off clear-mask or-val)
  "update the 32-bit state slot at OFF: clear CLEAR-MASK and OR in OR-VAL"
  (declare (type u32 off clear-mask or-val))
  (rec-a64-ctx 4 1 +a64-ip1+ off)
  (rec-mov-imm +a64-ip0+ (wrap 32 (lognot clear-mask)))
  (rec-a64 (a64w and-log-shift-32 :rd +a64-ip1+ :rn +a64-ip1+ :rm +a64-ip0+ :shift 0 :imm6 0))
  (when (/= or-val 0)
    (rec-mov-imm +a64-ip0+ or-val)
    (rec-a64 (a64w orr-log-shift-32 :rd +a64-ip1+ :rn +a64-ip1+ :rm +a64-ip0+ :shift 0 :imm6 0)))
  (rec-a64-ctx 4 0 +a64-ip1+ off)
  nil)

;;; ---- calls ---------------------------------------------------------------------------------------------

(defun rec-emit-entry-call (addr kind)
  "call the runtime entry at ADDR: its address in X16, BLR X16; in an ahead-of-time block a BL whose imm26 the
   object's relocation fills, noted as KIND (rec-aot-note: the BL is the word before *rec-pos*)"
  (declare (type u64 addr) (type u8 kind))
  (if (= *rec-aot* 1)
      (progn (rec-a64 (a64w bl :imm26 0))
             (rec-aot-note addr kind))
      (progn (rec-mov-imm +a64-ip0+ addr)
             (rec-a64 (a64w blr :rn +a64-ip0+))))
  nil)

(defun rec-a64-save-args (nargs a0 a1 a2 a3 a4)
  (declare (type u8 nargs a0 a1 a2 a3 a4))
  (rec-a64 (a64-add-word 64 +a64-zr+ +a64-zr+ +a64-arg-frame-size+ t))
  (dotimes (k nargs)
    (rec-a64 (a64w str-64-uimm :rt (rec-call-arg-reg k a0 a1 a2 a3 a4) :rn +a64-zr+ :imm12 (+ +a64-arg-save-idx+ k))))
  nil)

(defun rec-a64-restore-args (nargs)
  (declare (type u8 nargs))
  (dotimes (k nargs)
    (rec-a64 (a64w ldr-64-uimm :rt (+ +a64-a1+ k) :rn +a64-zr+ :imm12 (+ +a64-arg-save-idx+ k))))
  (rec-a64 (a64-add-word 64 +a64-zr+ +a64-zr+ +a64-arg-frame-size+))
  nil)

(defun rec-a64-step-continues ()
  ;; the result is a C bool in w0's low byte: TST W0, #0xFF (ANDS WZR, W0, #0xFF: N 0, immr 0, imms 7)
  (rec-a64 (a64w ands-log-imm-32 :rd +a64-zr+ :rn +a64-ret0+ :n 0 :immr 0 :imms 7))
  (rec-a64-bcond 0))

(defun rec-a64-mask-clear (exit-off exit-mask)
  (declare (type u32 exit-off exit-mask))
  (rec-a64-ctx 4 1 +a64-ip1+ exit-off)
  (rec-mov-imm +a64-ip0+ exit-mask)
  (rec-a64 (a64w ands-log-shift-32 :rd +a64-zr+ :rn +a64-ip1+ :rm +a64-ip0+ :shift 0 :imm6 0))
  (rec-a64-bcond 0))

(defun rec-a64-chain-pos (r i)
  (declare (type u8 r) (type u32 i))
  (rec-a64 (a64w ldr-64-uimm :rt r :rn +a64-zr+ :imm12 +a64-chain-slot-idx+))
  (rec-a64 (a64w ldr-32-uimm :rt r :rn r :imm12 0))
  (unless (= i 0) (rec-a64 (a64-add-word 32 r r i)))
  nil)

(define-rec-scalar-calls +a64-a0+ +a64-a1+ +a64-a2+ +a64-ret0+ rec-a64-save-args rec-a64-restore-args rec-a64-step-continues rec-a64-mask-clear
  :chain-pos rec-a64-chain-pos)

;;; ---- scheduled-frame blocks (state X19 + base cycle X20 + 32-byte scratch [sp + 0..31]) ---------------

(defmacro rec-sched-state-reg () 19)

(defun rec-sched-frame-begin (base-off saved)
  "emit exit epilogue (*rec-exit* = 0) and entry prologue for a scheduled-frame block: state in X19,
   base 64-bit cycle from [state + BASE-OFF] in X20, 32-byte scratch at [sp + 0..31], guest memory (the
   second argument, X1) at [sp + 64]; SAVED a bit for each other callee-saved register the block holds (its
   aliases, REC-ALIASES-SAVED), each at [sp + 80 + 8 k], the frame a multiple of 16 bytes -> entry offset"
  (declare (type u32 base-off saved))
  (let ((frame (+ 80 (* 16 (ash (+ (logcount saved) 1) -1)))))
    (declare (type u32 frame))
    (setq *rec-pos* 0 *rec-exit* 0)
    (let ((k 0))
      (declare (type u32 k))
      (dotimes (r 32)
        (when (logbitp r saved) (rec-a64-base-mem 8 1 r +a64-zr+ (+ 80 (* 8 k))) (setq k (+ k 1)))))
    (rec-a64 (a64w ldp-64-off :rt 19 :rt2 20 :rn +a64-zr+ :imm7 6))
    (rec-a64 (a64w ldp-64-off :rt 29 :rt2 30 :rn +a64-zr+ :imm7 4))
    (rec-a64 (a64-add-word 64 +a64-zr+ +a64-zr+ frame))
    (rec-a64 (a64w ret :rn 30))
    (let ((entry *rec-pos*))
      (declare (type u32 entry))
      (rec-a64 (a64-add-word 64 +a64-zr+ +a64-zr+ frame t))
      (rec-a64 (a64w stp-64-off :rt 29 :rt2 30 :rn +a64-zr+ :imm7 4))
      (rec-a64 (a64w stp-64-off :rt 19 :rt2 20 :rn +a64-zr+ :imm7 6))
      (let ((k 0))
        (declare (type u32 k))
        (dotimes (r 32)
          (when (logbitp r saved) (rec-a64-base-mem 8 0 r +a64-zr+ (+ 80 (* 8 k))) (setq k (+ k 1)))))
      (rec-a64-base-mem 8 0 1 +a64-zr+ 64)
      (rec-mov 19 0)
      (rec-a64-base-mem 8 1 20 19 base-off)
      entry)))

(defmacro a64-sched-load (sz r base off) `(rec-a64-base-mem ,sz 1 ,r ,base ,off))
(defmacro a64-sched-store (sz r base off) `(rec-a64-base-mem ,sz 0 ,r ,base ,off))
(defmacro a64-sched-add-u32 (r imm)
  (if (and (integerp imm) (< imm 4096))
      `(rec-a64 (a64-add-word 32 ,r ,r ,imm))
      `(progn (rec-mov-imm +a64-ip0+ ,imm)
              (rec-a64 (a64w add-addsub-shift-32 :rd ,r :rn ,r :rm +a64-ip0+ :shift 0 :imm6 0)))))
(defmacro a64-sched-sub-u32 (dst src imm) `(rec-a64 (a64-add-word 32 ,dst ,src ,imm t)))
(defmacro a64-sched-and-u32 (r mask) `(rec-a64-and-mask ,r ,r ,mask))

(defun rec-sched-branch-ret-z ()
  (rec-a64 (a64w ands-log-imm-32 :rd +a64-zr+ :rn 0 :n 0 :immr 0 :imms 7))
  (rec-a64-bcond 0))

(defun rec-sched-load-base (k)
  (declare (type u32 k))
  (cond ((= k 0) (rec-mov 10 20))
        ((< k 4096) (rec-a64 (a64-add-word 64 10 20 k)))
        (t (rec-mov-imm +a64-ip0+ k)
           (rec-a64 (a64w add-addsub-shift-64 :rd 10 :rn 20 :rm +a64-ip0+ :shift 0 :imm6 0))))
  nil)

(defun rec-sched-store-acc64 (off)
  (declare (type u32 off))
  (rec-a64-base-mem 8 0 10 19 off)
  nil)

(define-rec-sched
  :state-reg 19 :stack-reg +a64-zr+ :mem-at 64 :acc 10 :tmp 11 :arg0 0 :arg1 1 :arg2 2
  :imm64 rec-mov-imm :imm32 rec-mov-imm
  :load-mem a64-sched-load :store-mem a64-sched-store
  :add-u32 a64-sched-add-u32 :sub-u32 a64-sched-sub-u32 :and-u32 a64-sched-and-u32)

(defun rec-sched-cmp-base-gt (off k)
  (declare (type u32 off k))
  (rec-sched-load-base k)
  (rec-a64-base-mem 8 1 11 19 off)
  (rec-a64 (a64w subs-addsub-shift-64 :rd +a64-zr+ :rn 11 :rm 10 :shift 0 :imm6 0))
  (rec-a64-bcond 8))

(defun rec-sched-cmp-u8-ne (off imm)
  (declare (type u32 off) (type u8 imm))
  (rec-a64-base-mem 1 1 10 19 off)
  (rec-a64-cmp-imm32 10 imm)
  (rec-a64-bcond 1))

(defun rec-sched-cmp-u32-eq (off imm)
  (declare (type u32 off imm))
  (rec-a64-base-mem 4 1 10 19 off)
  (rec-a64-cmp-imm32 10 imm)
  (rec-a64-bcond 0))

(defun rec-sched-store-u8 (off imm)
  (declare (type u32 off) (type u8 imm))
  (rec-mov-imm 10 imm)
  (rec-a64-base-mem 1 0 10 19 off)
  nil)

(defun rec-sched-store-u32 (off imm)
  (declare (type u32 off imm))
  (rec-mov-imm 10 imm)
  (rec-a64-base-mem 4 0 10 19 off)
  nil)

(defun rec-sched-add-u64 (off imm)
  (declare (type u32 off imm))
  (rec-a64-base-mem 8 1 10 19 off)
  (if (< imm 4096)
      (rec-a64 (a64-add-word 64 10 10 imm))
      (progn (rec-mov-imm +a64-ip0+ imm)
             (rec-a64 (a64w add-addsub-shift-64 :rd 10 :rn 10 :rm +a64-ip0+ :shift 0 :imm6 0))))
  (rec-a64-base-mem 8 0 10 19 off)
  nil)

(defun rec-sched-ring32-store (src-off ring-off)
  (declare (type u32 src-off ring-off))
  (rec-a64-base-mem 4 1 11 19 src-off)
  (rec-mov-imm +a64-ip0+ ring-off)
  (rec-a64 (a64w add-addsub-shift-64 :rd +a64-ip0+ :rn +a64-ip0+ :rm 10 :shift 0 :imm6 2))
  (a64-access 4 0 11 19 +a64-ip0+ :context)
  nil)

(defun rec-sched-ring32-load (ring-off dst-off)
  (declare (type u32 ring-off dst-off))
  (rec-mov-imm +a64-ip0+ ring-off)
  (rec-a64 (a64w add-addsub-shift-64 :rd +a64-ip0+ :rn +a64-ip0+ :rm 10 :shift 0 :imm6 2))
  (a64-access 4 1 11 19 +a64-ip0+ :context)
  (rec-a64-base-mem 4 0 11 19 dst-off)
  nil)

(defun rec-sched-sat-sub-u8 (off imm)
  (declare (type u32 off imm))
  (rec-a64-base-mem 1 1 10 19 off)
  (rec-a64-sub-imm32 10 10 imm)
  (rec-a64 (a64w subs-addsub-imm-32 :rd +a64-zr+ :rn 10 :sh 0 :imm12 0))
  (let ((ok (rec-a64-bcond 10))) ; b.ge (signed >= 0)
    (declare (type u32 ok))
    (rec-mov-imm 10 0)
    (rec-patch-rel32 ok))
  (rec-a64-base-mem 1 0 10 19 off)
  nil)

;;; ---- ahead-of-time host hooks (aot.lisp) --------------------------------------------------------

(defun rec-a64-aot-addr (r sym)
  "register R = the address of symbol SYM: ADRP (noted as kind 4) + ADD"
  (declare (type u8 r) (type u32 sym))
  (rec-a64 (a64w adrp :rd r :immlo 0 :immhi 0))
  (rec-aot-note sym 4)
  (rec-a64 (a64w add-addsub-imm-64 :rd r :rn r :sh 0 :imm12 0))
  nil)

(defun rec-aot-patch-branch (w at target)
  "patch A64 B (imm26, 128 MiB) or B.cond/CBZ/CBNZ (imm19, 1 MiB) word W at AT to TARGET -> u64 (bit 32 set if out of range)"
  (declare (type u64 w) (type u32 at target))
  (let* ((b (= (ldb (byte 6 26) w) 5))
         (far (if (>= target at) (- target at) (- at target)))
         (room (if b #x8000000 #x100000))
         (d (wrap 64 (- target at))))
    (declare (type u64 far room d))
    (if (or (> far room) (and (= far room) (>= target at)))
        (ash 1 32)
        (if b
            (logior (logand w #xFC000000) (ldb (byte 26 2) d))
            (logior (logand w #xFF00001F) (ash (ldb (byte 19 2) d) 5))))))

(defun rec-aot-emit-jump (pc kind)
  "emit an unconditional A64 branch to PC noted as KIND"
  (declare (type u64 pc) (type u8 kind))
  (rec-a64 (a64w b-uncond :imm26 0))
  (rec-aot-note pc kind)
  nil)

(defun rec-aot-switch-p () t)

(defun rec-aot-switch-entry (v)
  "a table's entry, V for now (tools/cbcaot/switch.lisp)"
  (declare (type u32 v))
  (rec-a64 v)
  nil)

(defun rec-aot-emit-switch (x wide low n out)
  "a jump by the table that is written right after it: N entries of 32 bits, each a place from the table's start, the first
   for LOW, by host register X (all 64 bits of it where WIDE is 1, else 32); any other value goes to the block at OUT, 0
   where there is none"
  (declare (type u8 x wide) (type u64 low out) (type u32 n))
  (cond ((= low 0) (rec-mov +a64-ip0+ x))
        ((= wide 1)
         (rec-mov-imm +a64-ip1+ low)
         (rec-a64 (a64w sub-addsub-shift-64 :rd +a64-ip0+ :rn x :rm +a64-ip1+ :shift 0 :imm6 0)))
        (t
         (rec-mov-imm +a64-ip1+ low)
         (rec-a64 (a64w sub-addsub-shift-32 :rd +a64-ip0+ :rn x :rm +a64-ip1+ :shift 0 :imm6 0))))
  (when (/= out 0)
    (if (= wide 1)
        (rec-a64 (a64w subs-addsub-imm-64 :rd +a64-zr+ :rn +a64-ip0+ :sh 0 :imm12 (- n 1)))
        (rec-a64 (a64w subs-addsub-imm-32 :rd +a64-zr+ :rn +a64-ip0+ :sh 0 :imm12 (- n 1))))
    (rec-a64 (a64w b-cond :cond 8 :imm19 0))                ; HI
    (rec-aot-note out 5))
  (rec-a64 (a64w adr :rd +a64-ip1+ :immhi 4 :immlo 0))      ; the table, past this and the next three
  (rec-a64 (a64w ldrsw-reg :rt +a64-ip0+ :rn +a64-ip1+ :rm +a64-ip0+ :option 2 :s 1))   ; UXTW 2
  (rec-a64 (a64w add-addsub-shift-64 :rd +a64-ip0+ :rn +a64-ip1+ :rm +a64-ip0+ :shift 0 :imm6 0))
  (rec-a64 (a64w br :rn +a64-ip0+))
  nil)

(defun rec-aot-cmp-npc-jne (pc)
  "compare stored next pc (X17) with PC and emit a skip branch if not equal -> patch pos"
  (declare (type u64 pc))
  (rec-mov-imm +a64-ip0+ pc)
  (a64-branch-if :eq 64 +a64-ip1+ +a64-ip0+ t))

(defun rec-aot-emit-branch-z (reg nz target kind)
  "branch directly to TARGET (noted as KIND) when REG /= 0 (NZ = 1) or REG = 0 (NZ = 0)"
  (declare (type u8 reg nz kind) (type u64 target))
  (rec-a64 (if (= nz 1) (a64w cbnz-64 :rt reg :imm19 0) (a64w cbz-64 :rt reg :imm19 0)))
  (rec-aot-note target kind)
  nil)

(defun rec-aot-emit-branch-z-skip (reg nz)
  "emit a skip branch when REG /= 0 (NZ = 1) or REG = 0 (NZ = 0) -> patch pos"
  (declare (type u8 reg nz))
  (rec-a64 (if (= nz 1) (a64w cbnz-64 :rt reg :imm19 0) (a64w cbz-64 :rt reg :imm19 0)))
  *rec-pos*)

(defun rec-aot-emit-indirect-link (base ncode table-sym text-sym ctx-arg mem-arg)
  "emit inline dense-table tail-jump on the stored next pc (X17)"
  (declare (type u64 base ncode) (type u32 table-sym text-sym) (type u8 ctx-arg mem-arg))
  (emit-rec-aot-indirect-link ctx-arg mem-arg
    :range-check (progn
                   (rec-mov-imm +a64-ip0+ base)
                   (rec-a64 (a64w sub-addsub-shift-64 :rd +a64-ip0+ :rn +a64-ip1+ :rm +a64-ip0+ :shift 0 :imm6 0))
                   (rec-mov-imm 9 (* 8 ncode))
                   (rec-a64 (a64w subs-addsub-shift-64 :rd +a64-zr+ :rn +a64-ip0+ :rm 9 :shift 0 :imm6 0))
                   (rec-a64-bcond 2))
    :load-entry-zero (progn
                       (rec-a64 (a64w ubfm-64 :rd +a64-ip0+ :rn +a64-ip0+ :n 1 :immr 3 :imms 63))
                       (rec-a64-aot-addr 9 table-sym)
                       (rec-a64 (a64w ldr-32-reg :rt 9 :rn 9 :rm +a64-ip0+ :option 3 :s 1))
                       (rec-a64 (a64w cbz-32 :rt 9 :imm19 0))
                       *rec-pos*)
    :compute-target (progn
                      (rec-a64-aot-addr 10 text-sym)
                      (rec-a64 (a64w add-addsub-shift-64 :rd 10 :rn 10 :rm 9 :shift 0 :imm6 0))
                      (rec-a64 (a64w sub-addsub-imm-64 :rd 10 :rn 10 :sh 0 :imm12 1)))
    :jump-target (rec-a64 (a64w br :rn 10)))
  nil)

(defun rec-aot-jump-len () 4)

(defun rec-aot-nop-bytes (n)
  "fill *rec-code*[0..N-1] with A64 NOP words (#xD503201F) -> N"
  (declare (type u32 n))
  (let ((i 0))
    (declare (type u32 i))
    (loop while (< i n) do
      (setf (aref *rec-code* i) #x1F (aref *rec-code* (+ i 1)) #x20
            (aref *rec-code* (+ i 2)) #x03 (aref *rec-code* (+ i 3)) #xD5)
      (setq i (+ i 4)))
    (setq *rec-pos* n)
    n))

(define-rec-fixed-frame-aot +a64-ip1+)

(defun rec-aot-emit-indirect-stubs (base ncode table-sym text-sym save-k)
  "emit the single shared cold AOT stubs (ind_jump, indmiss, epilogue) into *rec-code*"
  (declare (type u64 base ncode) (type u32 table-sym text-sym save-k))
  (rec-prologue-begin)
  (setq *rec-aot-stub-slowret* *rec-pos* *rec-aot-stub-indjump* *rec-pos*)
  (rec-mov-imm +a64-ip0+ base)
  (rec-a64 (a64w sub-addsub-shift-64 :rd +a64-ip0+ :rn +a64-ip1+ :rm +a64-ip0+ :shift 0 :imm6 0))
  (rec-mov-imm 9 (* 8 ncode))
  (rec-a64 (a64w subs-addsub-shift-64 :rd +a64-zr+ :rn +a64-ip0+ :rm 9 :shift 0 :imm6 0))
  (let ((past (rec-a64-bcond 2)) (none 0))
    (declare (type u32 past none))
    (rec-a64 (a64w ubfm-64 :rd +a64-ip0+ :rn +a64-ip0+ :n 1 :immr 3 :imms 63))
    (rec-a64-aot-addr 9 table-sym)
    (rec-a64 (a64w ldr-32-reg :rt 9 :rn 9 :rm +a64-ip0+ :option 3 :s 1))
    (rec-a64 (a64w cbz-32 :rt 9 :imm19 0))
    (setq none *rec-pos*)
    (rec-a64-aot-addr 10 text-sym)
    (rec-a64 (a64w add-addsub-shift-64 :rd 10 :rn 10 :rm 9 :shift 0 :imm6 0))
    (if (> save-k 0)
        (rec-a64 (a64w add-addsub-imm-64 :rd 10 :rn 10 :sh 0 :imm12 (- save-k 1)))
        (rec-a64 (a64w sub-addsub-imm-64 :rd 10 :rn 10 :sh 0 :imm12 1)))
    (rec-a64 (a64w br :rn 10))
    (rec-patch-rel32 past)
    (rec-patch-rel32 none))
  (setq *rec-aot-stub-indmiss* *rec-pos*)
  (rec-a64-ctx 8 0 +a64-ip1+ (rec-pc-off))
  (rec-a64-ctx 8 0 +a64-ip1+ (rec-npc-off))
  (rec-mov-imm 0 1)
  (setq *rec-aot-stub-epilogue* *rec-pos*)
  (rec-emit-epilogue)
  nil)

(defmacro a64-atomic-ll-dispatch (wc-var rt rn)
  "emit the LL instruction for WC (0=8, 1=16, 2=32, 3=64) derived from core:atomic-strategy on isa.a64::a64"
  `(case ,wc-var
     ,@(loop for (wc bits) in '((0 8) (1 16) (2 32) (t 64))
             for ll = (choose-atomic-insn 'isa.a64::a64 :op :ll :width bits :order :acquire)
             do (unless ll (error "emita64: no acquire LL instruction for width ~D" bits))
             collect `(,wc (rec-a64 (a64w ,(insn-name ll) :rt ,rt :rn ,rn))))))

(defmacro a64-atomic-sc-dispatch (wc-var rs rt rn)
  "emit the SC instruction for WC (0=8, 1=16, 2=32, 3=64) derived from core:atomic-strategy on isa.a64::a64"
  `(case ,wc-var
     ,@(loop for (wc bits) in '((0 8) (1 16) (2 32) (t 64))
             for sc = (choose-atomic-insn 'isa.a64::a64 :op :sc :width bits :order :release)
             do (unless sc (error "emita64: no release SC instruction for width ~D" bits))
             collect `(,wc (rec-a64 (a64w ,(insn-name sc) :rs ,rs :rt ,rt :rn ,rn))))))

(defun rec-a64-aot-ldaxr (wc rt rn)
  (declare (type u8 wc rt rn))
  (a64-atomic-ll-dispatch wc rt rn)
  nil)

(defun rec-a64-aot-stlxr (wc rs rt rn)
  (declare (type u8 wc rs rt rn))
  (a64-atomic-sc-dispatch wc rs rt rn)
  nil)

(defun rec-a64-aot-again (loop)
  (declare (type u32 loop))
  (rec-a64 (a64w cbnz-32 :rt 12 :imm19 (ash (wrap 21 (- loop *rec-pos*)) -2)))
  nil)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun a64-lse-insns-present-p ()
    "true when the loaded isa.a64::a64 model defines FEAT_LSE direct RMW/CAS instructions across all widths"
    (and (every (lambda (kw)
                  (every (lambda (bits)
                           (let ((st (atomic-strategy 'isa.a64::a64 :op kw :width bits
                                                      :order :seq-cst :features '(:lse))))
                             (and (member (getf st :kind) '(:direct :direct-clr))
                                  (getf st :insn))))
                         '(8 16 32 64)))
                '(:cas :add :and :or :xor :swap))
         t))
  (defparameter *rec-a64-feature-bits* (if (a64-lse-insns-present-p) '(:lse) '())
    "optional A64 host CPU feature keywords beyond ARMv8.0 baseline that the loaded model has forms for, bit-indexed for *rec-host-features*")
  (defun rec-a64-feature-bit (kw) (position kw *rec-a64-feature-bits*)))

(defconstant +rec-a64-feat-lse+ 1)

;; Baseline A64 host code targets ARMv8.0 (Cortex-A53/A57/A72/A73 have no LSE; tools/xcc/README.md).
;; Host target options (--march=armv8.1-a, --features=lse) set bits in *rec-host-features*; the
;; emulated machine's guest A64 model (XSPE_A64_MODEL) never enables host LSE on its own.
(setq *rec-host-features* 0)

(defmacro a64-emit-atomic-body (op-var wc-var rd-var)
  "expand sequentially-consistent atomic body from core:atomic-strategy on isa.a64::a64:
   when the loaded A64 model defines FEAT_LSE encodings, selects single-instruction RCsc atomics
   (CASAL/LDADDAL/LDCLRAL/LDSETAL/LDEORAL/SWPAL) if the host target enables +rec-a64-feat-lse+
   in *rec-host-features*; otherwise emits the derived ARMv8.0 LDAXR/STLXR loop + DMB ISH."
  (let ((llsc-body
          ;; ARMv8.0 LL/SC loop + trailing DMB ISH (derived from :ll/:sc strategies)
          `(progn
             (let ((loop 0))
               (declare (type u32 loop))
               (cond ((= ,op-var #x24)
                      (rec-load-gpr 10 ,rd-var)
                      (case ,wc-var
                        (0 (rec-a64 (a64w ubfm-32 :rd 10 :rn 10 :n 0 :immr 0 :imms 7)))
                        (1 (rec-a64 (a64w ubfm-32 :rd 10 :rn 10 :n 0 :immr 0 :imms 15)))
                        (2 (rec-a64 (a64w orr-log-shift-32 :rd 10 :rn +a64-zr+ :rm 10 :shift 0 :imm6 0))))
                      (setq loop *rec-pos*)
                      (rec-a64-aot-ldaxr ,wc-var +a64-ip1+ +a64-ip0+)
                      (rec-a64 (a64w subs-addsub-shift-64 :rd +a64-zr+ :rn +a64-ip1+ :rm 10 :shift 0 :imm6 0))
                      (let ((differ (rec-a64-bcond 1)) (done 0))
                        (declare (type u32 differ done))
                        (rec-a64-aot-stlxr ,wc-var 12 9 +a64-ip0+)
                        (rec-a64-aot-again loop)
                        (rec-a64 (a64w b-uncond :imm26 0))
                        (setq done *rec-pos*)
                        (rec-patch-rel32 differ)
                        (rec-a64 (a64w clrex :crm 15))
                        (rec-patch-rel32 done)))
                     ((= ,op-var #x29)
                      (setq loop *rec-pos*)
                      (rec-a64-aot-ldaxr ,wc-var +a64-ip1+ +a64-ip0+)
                      (rec-a64-aot-stlxr ,wc-var 12 9 +a64-ip0+)
                      (rec-a64-aot-again loop))
                     (t
                      (setq loop *rec-pos*)
                      (rec-a64-aot-ldaxr ,wc-var +a64-ip1+ +a64-ip0+)
                      (rec-a64 (case ,op-var
                                 (#x25 (a64w add-addsub-shift-64 :rd 11 :rn +a64-ip1+ :rm 9 :shift 0 :imm6 0))
                                 (#x26 (a64w and-log-shift-64 :rd 11 :rn +a64-ip1+ :rm 9 :shift 0 :imm6 0))
                                 (#x27 (a64w orr-log-shift-64 :rd 11 :rn +a64-ip1+ :rm 9 :shift 0 :imm6 0))
                                 (t (a64w eor-log-shift-64 :rd 11 :rn +a64-ip1+ :rm 9 :shift 0 :imm6 0))))
                      (rec-a64-aot-stlxr ,wc-var 12 11 +a64-ip0+)
                      (rec-a64-aot-again loop))))
             ;; the STLXR keeps what is before it, but no LDR behind it: a seq_cst load is one, its own barrier after it
             (rec-a64 (a64w dmb :crm 11)))))
    (if (not (a64-lse-insns-present-p))
        llsc-body
        (labels ((one-lse-width (kw bits)
                   (let* ((st (atomic-strategy 'isa.a64::a64 :op kw :width bits :order :seq-cst :features '(:lse)))
                          (kind (getf st :kind))
                          (insn (getf st :insn))
                          (f (getf st :fields)))
                     (unless insn (error "emita64: no direct LSE atomic for ~S width ~D" kw bits))
                     (cond ((eq kw :cas)
                            `(progn
                               (rec-load-gpr +a64-ip1+ ,rd-var)
                               (rec-a64 (a64w ,(insn-name insn) :rs +a64-ip1+ :rt 9 :rn +a64-ip0+ ,@f))))
                           ((eq kind :direct-clr)
                            `(progn
                               (rec-a64 (a64w orn-log-shift-64 :rd 11 :rn +a64-zr+ :rm 9 :shift 0 :imm6 0))
                               (rec-a64 (a64w ,(insn-name insn) :rs 11 :rt +a64-ip1+ :rn +a64-ip0+ ,@f))))
                           (t
                            `(rec-a64 (a64w ,(insn-name insn) :rs 9 :rt +a64-ip1+ :rn +a64-ip0+ ,@f)))))))
          `(if (/= (logand *rec-host-features* +rec-a64-feat-lse+) 0)
               ;; FEAT_LSE RCsc atomics derived from DEFINSN :atomic facts. No trailing DMB ISH is needed:
               ;; in Arm's formal model [range([Exp & R & A]; amo; [Exp & W & L])]; po; [Exp & M] is in
               ;; Barrier-ordered-before, so a later plain seq_cst LDR (with its own trailing barrier)
               ;; cannot pass the atomic's store; a failed CASAL still carries acquire, and Rt is never XZR.
               (case ,op-var
                 ,@(loop for (code kw) in '((#x24 :cas) (#x25 :add) (#x26 :and) (#x27 :or) (#x28 :xor) (t :swap))
                         collect `(,code
                                   (case ,wc-var
                                     (0 ,(one-lse-width kw 8))
                                     (1 ,(one-lse-width kw 16))
                                     (2 ,(one-lse-width kw 32))
                                     (t ,(one-lse-width kw 64))))))
               ,llsc-body)))))

;; A64 keeps none of the four ([ARMARM] B2.3); DMB's options for the inner shareable domain. LD and ST cost a little
;; less than the whole, two of them more
(define-rec-order :keeps ()
  :barriers (((:ll :ls) 2 (rec-a64 (a64w dmb :crm 9)))
             ((:ss) 2 (rec-a64 (a64w dmb :crm 10)))
             ((:ll :ls :ss :sl) 3 (rec-a64 (a64w dmb :crm 11)))))

(defun rec-aot-emit-atomic (op wc rd ra rb)
  "emit A64 sequentially-consistent atomic derived from core:atomic-strategy or DMB ISH fence with state flushed"
  (declare (type u8 op wc rd ra rb))
  (if (= op #x2A)
      (when (/= wc 3) (rec-a64 (a64w dmb :crm 11)))   ; every kind but the compiler's own
      (progn
        (rec-load-gpr +a64-ip0+ ra)
        (rec-a64 (a64w add-addsub-shift-64 :rd +a64-ip0+ :rn (rec-reg :membase) :rm +a64-ip0+ :shift 0 :imm6 0))
        (rec-load-gpr 9 rb)
        (a64-emit-atomic-body op wc rd)
        (rec-store-gpr rd +a64-ip1+)))
  nil)

(defun rec-a64-aot-fp-ctx (load double v g)
  "LDR or STR of D<V> (DOUBLE 1) or S<V> at guest register G's slot in the state"
  (declare (type u8 load double v) (type u16 g))
  (let ((off (rec-gpr-off g)) (c (rec-reg :context)))
    (declare (type u32 off) (type u8 c))
    (rec-a64 (if (= load 1)
                 (if (= double 1)
                     (a64w ldr-v-bhsd-uimm :size 3 :rt v :rn c :imm12 (ash off -3))
                     (a64w ldr-v-bhsd-uimm :size 2 :rt v :rn c :imm12 (ash off -2)))
                 (a64w str-v-bhsd-uimm :size 3 :rt v :rn c :imm12 (ash off -3)))))
  nil)

(defun rec-aot-hcall-fp-arg (double v g)
  "load float (DOUBLE 0) or double (DOUBLE 1) argument V from guest register G's slot"
  (declare (type u8 double v) (type u16 g))
  (rec-a64-aot-fp-ctx 1 double v g))

(defun rec-aot-hcall-ret-fp (double g)
  "store float (DOUBLE 0) or double (DOUBLE 1) return value into guest register G"
  (declare (type u8 double) (type u16 g))
  (if (= double 1)
      (rec-a64-aot-fp-ctx 0 1 0 g)
      (progn (rec-a64 (a64w fmov-float-gen-s2w :ftype 0 :rd 0 :rn 0))
             (rec-store-gpr g 0)))
  nil)

(defun rec-aot-extend-ret (kind)
  "extend narrow integer return in x0 to 64 bits: KIND 0=s8 1=u8 2=s16 3=u16 4=s32 5=u32"
  (declare (type u8 kind))
  (case kind
    (0 (rec-a64 (a64w sbfm-64 :rd 0 :rn 0 :n 1 :immr 0 :imms 7)))
    (1 (rec-a64 (a64w ubfm-32 :rd 0 :rn 0 :n 0 :immr 0 :imms 7)))
    (2 (rec-a64 (a64w sbfm-64 :rd 0 :rn 0 :n 1 :immr 0 :imms 15)))
    (3 (rec-a64 (a64w ubfm-32 :rd 0 :rn 0 :n 0 :immr 0 :imms 15)))
    (4 (rec-a64 (a64w sbfm-64 :rd 0 :rn 0 :n 1 :immr 0 :imms 31)))
    (5 (rec-a64 (a64w orr-log-shift-32 :rd 0 :rn +a64-zr+ :rm 0 :shift 0 :imm6 0))))
  nil)

(defun rec-aot-emit-thunk ()
  "emit the A64 C-to-CBC thunk into *rec-code* (saves x0..x5 and d0..d7, calls cbc_aot_call)"
  (setq *rec-pos* 0 *rec-aot-nrel* 0)
  (rec-a64 (a64w stp-64-pre :rt 29 :rt2 30 :rn +a64-zr+ :imm7 (wrap 7 -16)))
  (dotimes (k 3) (rec-a64 (a64w stp-64-off :rt (* 2 k) :rt2 (+ (* 2 k) 1) :rn +a64-zr+ :imm7 (+ 2 (* 2 k)))))
  (dotimes (k 4)
    (rec-a64 (a64w stp-fpsimd-simdfp-offset :opc 1 :rt (* 2 k) :rt2 (+ (* 2 k) 1) :rn +a64-zr+
                   :imm7 (+ 8 (* 2 k)))))
  (rec-a64 (a64w adrp :rd 0 :immlo 0 :immhi 0))
  (rec-aot-note 0 4)
  (rec-a64 (a64w add-addsub-imm-64 :rd 0 :rn 0 :sh 0 :imm12 0))
  (rec-a64 (a64w add-addsub-imm-64 :rd 1 :rn +a64-zr+ :sh 0 :imm12 16))
  (rec-a64 (a64w bl :imm26 0))
  (rec-aot-note 0 0)
  (rec-a64 (a64w fmov-float-gen-x2d :ftype 1 :rd 0 :rn 0))
  (rec-a64 (a64w ldp-64-post :rt 29 :rt2 30 :rn +a64-zr+ :imm7 16))
  (rec-a64 (a64w ret :rn 30))
  nil)

;;; ---- a guest's declared space: space.lisp's hooks, the host's forms of DEFINE-REC-SPACE's expansion -------
;;;
;;; The access is a load or store at [context + the space + addr], the space's offset in IP0 (the wide space's
;;; [membase + addr]). A store's write hook is the AAPCS64 call (context callee-saved, X0 the state, W1 the
;;; address, W2 the bytes), queued to a cold stub after the block's exit when the space has a write filter.

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun rec-space-access-forms (state slot)
    "the access to the space of STATE held at SLOT"
    `(defun rec-a64-space (load width r addr)
       "load (LOAD 1) or store WIDTH bits (8, 16, 32, 64, 128) of register R at [context + space + ADDR]"
       (declare (type u8 load width r addr))
       (let ((off (slot-offset ,state ,slot)))
         (declare (type u32 off))
         (if (< off 4096)
             (rec-a64 (a64-add-word 64 +a64-ip0+ (rec-reg :context) off))
             (progn
               (rec-mov-imm +a64-ip0+ off)
               (rec-a64 (a64w add-addsub-shift-64 :rd +a64-ip0+ :rn (rec-reg :context) :rm +a64-ip0+ :shift 0 :imm6 0))))
         (if (= width 128)
             (rec-a64 (if (= load 1)
                          (a64w ldr-v-q-reg :size 0 :rt r :rn +a64-ip0+ :rm addr :option 3 :s 0)
                          (a64w str-v-q-reg :size 0 :rt r :rn +a64-ip0+ :rm addr :option 3 :s 0)))
             (a64-access (ash width -3) load r +a64-ip0+ addr :context)))
       nil))

  (defun rec-space-wide-access-forms (bits)
    "the access to the wide space of BITS address bits"
    `(defun rec-a64-space (load width r addr &optional (disp 0))
       "load (LOAD 1) or store WIDTH bits of register R at [membase + ADDR], or in a space of all 64 bits, which is at
        base 0 (space.lisp), a register of at most 64 at [ADDR + DISP]: isel's (:smem what W :disp)"
       (declare (type u8 load width r addr) (type (signed-byte 64) disp) (ignorable disp))
       (if (= width 128)
           (rec-a64 (if (= load 1)
                        (a64w ldr-v-q-reg :size 0 :rt r :rn (rec-reg :membase) :rm addr :option 3 :s 0)
                        (a64w str-v-q-reg :size 0 :rt r :rn (rec-reg :membase) :rm addr :option 3 :s 0)))
           ,(if (= bits 64)
                '(rec-a64-base-mem (ash width -3) load r addr disp)
                '(a64-access (ash width -3) load r (rec-reg :membase) addr :context)))
       nil))

  (defun rec-space-cold-prelude-forms () nil)

  (defun rec-space-cold-stub-forms (pc-bits)
    "one out-of-line cold stub's call and exit"
    (declare (ignore pc-bits))
    `((rec-mov 1 (aref *rec-scold-reg* k))
      (rec-mov 0 (rec-reg :context))
      (rec-mov-imm 2 (aref *rec-scold-bytes* k))
      (rec-emit-entry-call (entry-address rec-space-wrote) 0)
      (let ((cont (rec-a64-step-continues)))
        (declare (type u32 cont))
        (rec-store-pc (rec-pc-off) (aref *rec-scold-next* k))
        (rec-store-pc (rec-npc-off) (aref *rec-scold-next* k))
        (rec-exit-with (+ (aref *rec-scold-idx* k) 1))
        (rec-patch-rel32 cont))
      (rec-load-hot)
      (rec-fp-after-c-to (aref *rec-scold-fp* k))
      (rec-emit-jmp (aref *rec-scold-ret* k))))

  (defun rec-space-a64-inline-filter-forms (state inline branch-cond)
    "emit STATE's aligned 64-bit :write-filter inline on A64 from *rec-store-reg* using IP0/IP1
     and one unaliased caller-saved scratch register without perturbing *rec-ntemp*, preserving
     *rec-store-reg* and leaving the condition code set for B.<BRANCH-COND>"
    (let ((pages (getf inline :pages))
          (written (getf inline :written))
          (shift (getf inline :page-shift)))
      `((let ((t1 255)
              (w-off (slot-offset ,state ,written))
              (p-off (slot-offset ,state ,pages)))
          (declare (type u8 t1) (type u32 w-off p-off))
          (dotimes (i +rec-nscratch+)
            (let ((r (aref *rec-scratch* i)))
              (declare (type u8 r))
              (when (and (= t1 255) (not (logbitp i *rec-alias-scratch*)) (/= r *rec-store-reg*))
                (setq t1 r))))
          (rec-a64 (a64w ubfm-64 :rd +a64-ip0+ :rn *rec-store-reg* :n 1 :immr ,shift :imms 63))
          (rec-mov-imm +a64-ip1+ 1)
          (rec-a64 (a64w lslv-64 :rd +a64-ip1+ :rn +a64-ip1+ :rm +a64-ip0+))
          (if (and (= (logand w-off 7) 0) (< (ash w-off -3) 4096))
              (progn
                (rec-a64-ctx 8 1 t1 w-off)
                (rec-a64 (a64w orr-log-shift-64 :rd t1 :rn t1 :rm +a64-ip1+ :shift 0 :imm6 0))
                (rec-a64-ctx 8 0 t1 w-off)
                (rec-a64-ctx 8 1 +a64-ip0+ p-off))
              (progn
                (rec-mov-imm +a64-ip0+ w-off)
                (a64-access 8 1 t1 (rec-reg :context) +a64-ip0+ :context)
                (rec-a64 (a64w orr-log-shift-64 :rd t1 :rn t1 :rm +a64-ip1+ :shift 0 :imm6 0))
                (a64-access 8 0 t1 (rec-reg :context) +a64-ip0+ :context)
                (cond ((and (< p-off w-off) (< (- w-off p-off) 4096))
                       (rec-a64 (a64-add-word 64 +a64-ip0+ +a64-ip0+ (- w-off p-off) t))
                       (a64-access 8 1 +a64-ip0+ (rec-reg :context) +a64-ip0+ :context))
                      ((and (> p-off w-off) (< (- p-off w-off) 4096))
                       (rec-a64 (a64-add-word 64 +a64-ip0+ +a64-ip0+ (- p-off w-off)))
                       (a64-access 8 1 +a64-ip0+ (rec-reg :context) +a64-ip0+ :context))
                      (t (rec-a64-ctx 8 1 +a64-ip0+ p-off)))))
          (rec-a64 (a64w ands-log-shift-64 :rd +a64-zr+ :rn +a64-ip0+ :rm +a64-ip1+ :shift 0 :imm6 0))
          (rec-a64-bcond ,branch-cond)))))

  (defun rec-space-queue-test-forms (state wanted &optional inline)
    "the test of the filter that branches to a cold stub when a code page was written"
    (if inline
        (rec-space-a64-inline-filter-forms state inline 1)
        `((rec-a64-ctx 8 1 +a64-ip0+ (slot-offset ,state ,wanted))
          (rec-a64 (a64w cbnz-64 :rt +a64-ip0+ :imm19 0)))))

  (defun rec-space-skip-test-forms (state wanted wanted-bits &optional inline)
    "the test of the filter that jumps past the call when no code page was written, its jump's end in SKIP"
    (declare (ignore wanted-bits))
    (if inline
        `(,@(rec-space-a64-inline-filter-forms state inline 0)
          (setq skip *rec-pos*))
        `((rec-a64-ctx 8 1 +a64-ip0+ (slot-offset ,state ,wanted))
          (rec-a64 (a64w cbz-64 :rt +a64-ip0+ :imm19 0))
          (setq skip *rec-pos*))))

  (defun rec-space-call-forms (next pc-bits)
    "the call of the write hook with the state, the address and the bytes, and its true result leaving the block
     with the instruction counted and pc = npc = NEXT"
    (declare (ignore pc-bits))
    ;; AAPCS64: x0 = cpu (context is callee-saved x19), w1 = addr, w2 = nbytes
    `((rec-mov 1 *rec-store-reg*)
      (rec-mov 0 (rec-reg :context))
      (rec-mov-imm 2 *rec-store-bytes*)
      (rec-emit-entry-call (entry-address rec-space-wrote) 0)
      ;; result is C bool in w0's low byte: TST W0, #0xFF; B.EQ cont
      (let ((cont (rec-a64-step-continues)))
        (declare (type u32 cont))
        (rec-store-pc (rec-pc-off) ,next)
        (rec-store-pc (rec-npc-off) ,next)
        (rec-exit-with (+ *rec-insn-index* 1))
        (rec-patch-rel32 cont)))))

;;; ---- 128-bit NEON and scalar-FP layer: vec.lisp's hooks for A64 -------------------------------------------
;;;
;;; AAPCS64 makes V0..V7 and V16..V31 caller-saved (24 full 128-bit NEON registers), derived from the A64
;;; description via HOST-VECTOR-SPLIT: 16 temporaries (V0..V7, V16..V23) and 8 extra aliases (V24..V31).
;;; Every word comes from src/isa/a64 encodings via A64W / A64-FORM-WORD and proved glue forms; static 128-bit
;;; constants live in the 16-byte-aligned literal pool loaded via PC-relative LDR Qt, #imm19.

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *a64-gpr-to-v128-tile* nil)

  (defun a64-gpr-to-v128-tile ()
    "the proved A64 :gpr-to-v128 glue tile (FMOV Dd, Xn), cached on first macro expansion"
    (or *a64-gpr-to-v128-tile*
        (let ((p (isel:proved-glue-plan :gpr-to-v128 (isel::isel-host :a64) 64)))
          (setq *a64-gpr-to-v128-tile* (isel::a64-tile-of (second p))))))

  (defun a64-v128-load-check ()
    "verify that A64's proved :v128-load glue plan uses the LDR Qt addressing family"
    (let* ((p (isel:proved-glue-plan :v128-load (isel::isel-host :a64) 64))
           (tl (isel::a64-tile-of (second p))))
      (unless (eq (getf tl :insn) 'isa.a64::ldr-v-q-reg)
        (error "emita64: unexpected :v128-load glue insn ~S" (getf tl :insn)))
      (getf tl :insn)))

  (defun rec-vec-host-tables ()
    "the A64 NEON register split: (values scratch-list extra-alias-list) from HOST-VECTOR-SPLIT"
    (multiple-value-bind (scratch wide alias) (host-vector-split :a64)
      (declare (ignore wide))
      (unless scratch (error "emita64.lisp: no V registers for A64's blocks (is src/isa/a64 loaded?)"))
      (values scratch alias)))

  (defun rec-vec-pool-insn-loads ()
    "the reads of the 128-bit pool one guest instruction's code may hold on A64"
    96)

  (defun rec-vec-prefer-extra-p ()
    "on A64 all 32 V registers share the same encoding width, so assign V24..V31 extra aliases first"
    t)

  (defun rec-vec-host-extra-forms ()
    "A64-specific scalar-FP and literal-pool helpers expanded inside vec.lisp after rec-vtemp and rec-pool-read"
    '((defun rec-fstate-in (off width)
        "a V temporary loaded with the WIDTH-bit (32 or 64) scalar FP value at [context + OFF]"
        (declare (type u32 off) (type u8 width))
        (let ((r (rec-vtemp)))
          (rec-a64-fctx width 1 r off)
          r))

      (defun rec-fconst-in (width v)
        "a V temporary loaded with the WIDTH-bit (32 or 64) scalar FP constant bit pattern V"
        (declare (type u8 width) (type u64 v))
        (let ((r (rec-vtemp)))
          (rec-mov-imm +a64-ip0+ (if (= width 32) (ldb (byte 32 0) v) v))
          (rec-a64 (if (= width 32)
                       (a64-fmov-word :g2f 32 r +a64-ip0+)
                       (a64-fmov-word :g2f 64 r +a64-ip0+)))
          r))

      (defun rec-vconst-emit (r hi lo)
        "emit PC-relative LDR Qt, #imm19 for 128-bit constant HI:LO into V register R and record its fixup"
        (declare (type u8 r) (type u64 hi lo))
        (rec-a64 (a64w ldr-lit-fpsimd :opc 2 :rt r :imm19 0))
        (rec-pool-read hi lo 0))

      (defun rec-vtrap-check (r)
        "test 128-bit vector trap condition in V register R (any lane nonzero): branch to the slow path ->
         where the CBNZ ends"
        (declare (type u8 r))
        (rec-a64 (a64w umov-advsimd :q 1 :imm5 8 :rn r :rd +a64-ip0+))
        (rec-a64 (a64w umov-advsimd :q 1 :imm5 24 :rn r :rd +a64-ip1+))
        (rec-a64 (a64w orr-log-shift-64 :rd +a64-ip0+ :rn +a64-ip0+ :rm +a64-ip1+ :shift 0 :imm6 0))
        (rec-a64 (a64w cbnz-64 :rt +a64-ip0+ :imm19 0))
        *rec-pos*))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun rec-host-fp-reset-word ()
    "the host's reset FP control register value (FPCR 0 on A64)"
    0)
  (defun rec-host-fp-mode-entry-bytes ()
    "exact byte count emitted by REC-FP-MODE-LOAD at C entry on A64 (3 words = 12 bytes)"
    12))

(defmacro a64-vmov-word (dst src)
  "128-bit V-register copy (ORR Vd.16B, Vn.16B, Vn.16B) from the derived orr-advsimd-reg/q1 tile"
  (a64-form-word (isel::a64-tile-of "orr-advsimd-reg/q1") dst (list src src)))

(defmacro a64-gpr-to-v128-word (dst src)
  "zero-extending 64-bit GPR -> Vd move from A64's proved :gpr-to-v128 glue plan (FMOV Dd, Xn)"
  (a64-form-word (a64-gpr-to-v128-tile) dst (list src)))

(defmacro a64-fmov-word (dir width dst src)
  "scalar FP <-> GPR bit-exact move via the derived fmov-float-gen-* tiles"
  (let ((op (ecase dir
              (:g2f (if (= width 32) "fmov-float-gen-w2s/ft0" "fmov-float-gen-x2d/ft1"))
              (:f2g (if (= width 32) "fmov-float-gen-s2w/ft0" "fmov-float-gen-d2x/ft1")))))
    (a64-form-word (isel::a64-tile-of op) dst (list src))))

(defun rec-a64-vctx (load r off)
  "128-bit load (LOAD 1) or store of V register R at [context + OFF]: scaled LDR/STR Qt, [context, #off]
   when 16-byte aligned and in imm12 range, else register-offset [context, X16]"
  (declare (type u8 load r) (type u32 off))
  (let ((c (rec-reg :context)))
    (declare (type u8 c))
    (if (and (= (logand off 15) 0) (< (ash off -4) 4096))
        (rec-a64 (if (= load 1)
                     (a64w ldr-v-q-uimm :size 0 :rt r :rn c :imm12 (ash off -4))
                     (a64w str-v-q-uimm :size 0 :rt r :rn c :imm12 (ash off -4))))
        (progn
          (rec-mov-imm +a64-ip0+ off)
          (rec-a64 (if (= load 1)
                       (a64w ldr-v-q-reg :size 0 :rt r :rn c :rm +a64-ip0+ :option 3 :s 0)
                       (a64w str-v-q-reg :size 0 :rt r :rn c :rm +a64-ip0+ :option 3 :s 0))))))
  nil)

(defun rec-a64-fctx (width load r off)
  "32-bit or 64-bit scalar FP load (LOAD 1) or store of V register R at [context + OFF]"
  (declare (type u8 width load r) (type u32 off))
  (let* ((c (rec-reg :context))
         (sz (if (= width 32) 2 3))
         (align (if (= width 32) 3 7)))
    (declare (type u8 c sz align))
    (if (and (= (logand off align) 0) (< (ash off (- sz)) 4096))
        (rec-a64 (if (= load 1)
                     (a64w ldr-v-bhsd-uimm :size sz :rt r :rn c :imm12 (ash off (- sz)))
                     (a64w str-v-bhsd-uimm :size sz :rt r :rn c :imm12 (ash off (- sz)))))
        (progn
          (rec-mov-imm +a64-ip0+ off)
          (rec-a64 (if (= load 1)
                       (a64w ldr-v-bhsd-reg :size sz :rt r :rn c :rm +a64-ip0+ :option 3 :s 0)
                       (a64w str-v-bhsd-reg :size sz :rt r :rn c :rm +a64-ip0+ :option 3 :s 0))))))
  nil)

(defun rec-a64-vmem (load r addr)
  "128-bit load (LOAD 1) or store of V register R at flat guest memory [membase, Waddr, UXTW]"
  (declare (type u8 load r addr))
  (rec-a64 (if (= load 1)
               (a64w ldr-v-q-reg :size 0 :rt r :rn (rec-reg :membase) :rm addr :option 2 :s 0)
               (a64w str-v-q-reg :size 0 :rt r :rn (rec-reg :membase) :rm addr :option 2 :s 0)))
  nil)

(defun rec-vctx-load (r off)
  "load 128-bit V register R from [context + OFF]"
  (declare (type u8 r) (type u32 off))
  (rec-a64-vctx 1 r off))

(defun rec-vctx-store (r off)
  "store 128-bit V register R to [context + OFF]"
  (declare (type u8 r) (type u32 off))
  (rec-a64-vctx 0 r off))

(defun rec-vmov (dst src)
  "128-bit V-register copy Vdst = Vsrc via ORR Vd.16B, Vn.16B, Vn.16B"
  (declare (type u8 dst src))
  (unless (= dst src)
    (rec-a64 (a64-vmov-word dst src)))
  nil)

(defun rec-g2v (dst src)
  "zero-extending 64-bit GPR -> V-register move via proved :gpr-to-v128 glue (FMOV Dd, Xn)"
  (declare (type u8 dst src))
  (rec-a64 (a64-gpr-to-v128-word dst src))
  nil)

(defun rec-g2f (width dst src)
  "GPR -> scalar FP V-register bit-exact move (FMOV Sd, Wn / FMOV Dd, Xn)"
  (declare (type u8 width dst src))
  (rec-a64 (if (= width 32) (a64-fmov-word :g2f 32 dst src) (a64-fmov-word :g2f 64 dst src)))
  nil)

(defun rec-f2g (width dst src)
  "scalar FP V-register -> GPR bit-exact move (FMOV Wd, Sn / FMOV Xd, Dn)"
  (declare (type u8 width dst src))
  (rec-a64 (if (= width 32) (a64-fmov-word :f2g 32 dst src) (a64-fmov-word :f2g 64 dst src)))
  nil)

(defun rec-pool-pad ()
  "pad *REC-CODE* with A64 NOP up to a 16-byte boundary before the block's literal pool"
  (loop
    (when (= (logand *rec-pos* 15) 0) (return))
    (rec-a64 (a64w hint :crm 0 :op2 0)))
  nil)

(defun rec-pool-patch (at target ib)
  "patch the LDR Qt, #imm19 instruction at AT to point to TARGET"
  (declare (type u32 at target ib) (ignore ib))
  (let ((d (ash (wrap 21 (- target at)) -2))
        (w (logior (aref *rec-code* at) (ash (aref *rec-code* (+ at 1)) 8)
                   (ash (aref *rec-code* (+ at 2)) 16) (ash (aref *rec-code* (+ at 3)) 24))))
    (declare (type u64 d w))
    (setq w (logior (logand w #xFF00001F) (ash (logand d #x7FFFF) 5)))
    (dotimes (b 4)
      (setf (aref *rec-code* (+ at b)) (ldb (byte 8 (* 8 b)) w))))
  nil)
