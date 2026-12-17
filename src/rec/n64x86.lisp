;;;; n64x86.lisp - the N64's RSP on x86-64: its emitters, its DMEM accesses, its code by content, its runs.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The N64's second MIPS guest on x86-64 (the first, the VR4300, is
;;;; mips.lisp's and n64.lisp's on every host of the family): the RSP's
;;;; scalar unit (the model rsp, src/isa/mips/rsp.lisp), its register map
;;;; n64x86m.lisp's :rsp. IA-32 has no map of it, and no such file: the RSP
;;;; runs in its interpreter there.
;;;;
;;;; Its emitters and its branches with their delay slots are mips.lisp's
;;;; (DEFINE-MIPS-EMITTERS, DEFINE-MIPS-BLOCK-GLUE: the RSP-REC- functions),
;;;; from the plans of the auto pair "rspx86" (src/isel/mipsx86.lisp:
;;;; every instruction searched, sampled and proved), its emitters' :plans:
;;;; each instruction a plan writes a register or guest memory with, the
;;;; conditions of the branches a block holds, and the loads and stores of
;;;; DMEM, each byte at guest memory + 0400_0000h + ((A + k) AND FFFh) as
;;;; the description gives it, so one that wraps at DMEM's end is native
;;;; too. COP0 (MFC0 and MTC0: the SP's and DP's registers, whose effects
;;;; are the machine's: DMA, the RDP, the semaphore), BREAK and the vector
;;;; unit's operations run in a block through the interpreter, whose entry
;;;; RSP-REC-STEP leaves the block on a stop request (BREAK, a halt) or
;;;; when a write reached a block's code.
;;;;
;;;; Its code is IMEM, 4 KiB that DMA and the CPU rewrite while games run
;;;; (one microcode after another, overlays): its blocks are kept by their
;;;; words (lcode.lisp's table, one instance; the SPU's way), and every
;;;; write into IMEM is told to it (sys.n64's RSP-IMEM-WRITTEN, defined
;;;; here), so that a block whose words changed is compared again. Its pc
;;;; is a 12-bit offset: the targets and npc it stores are cut to it
;;;; (*REC-PC-MASK*, FFCh as RSP-STEP-POST cuts them).
;;;;
;;;; The run (sys.n64's RSP-BLOCK-STEPS, defined here): the RSP runs a block
;;;; when the instruction at its pc starts one, it is not in a delay slot
;;;; and the block fits in what is left of its budget (sp.lisp,
;;;; RSP-RUN-CYCLES: one RCP cycle an instruction), so that it runs the same
;;;; instructions in the same cycles as the steps it stands for; else the
;;;; run steps one.

(in-package :rec)

;;; ---- its emitters and its branches (mips.lisp) ------------------------------------------------

(define-mips-emitters :isa 'isa.mips::rsp :prefix rsp-rec :key :x86 :mask #xFFC :access :plans)

(define-mips-block-glue rsp-rec :isa 'isa.mips::rsp :map :rsp :step-address rsp-rec-step-address :mask #xFFC)

;;; ---- its code: IMEM, by content (lcode.lisp) --------------------------------------------------

(defun rsp-rec-fetch (mem addr)
  "the RSP's instruction word at IMEM offset ADDR (guest memory at 0400_1000h,
   big-endian; MEM, the table's memory, names none: IMEM is guest memory).
   Read where it is, as the RSP's own fetch reads it (rsp.lisp, RSP-FETCH),
   never through the CPU's bus: there IMEM is the RSP's to share, and on
   the RSP's thread its wait for the RSP's window (sys.n64's RSP-SYNC)
   would wait for itself"
  (declare (type u32 mem addr) (ignore mem))
  (mem-read 32 (+ isa.mips:+rsp-imem+ (logand addr #xFFC))))

;; one RSP: one instance; IMEM's 1024 words fill a fast table
(define-local-code isa.mips::rsp :instances 1 :space 12 :fetch rsp-rec-fetch :mem-type u32
  :slot-bits 14 :pool-bits 16)

;; whether a block starts at each IMEM word (RSP-REC-BLOCK-AT): known not
;; to, remembered until the word or the one after it (a branch's slot) is
;; written
(declaim (type (simple-array u8 (1024)) *rsp-rec-start*))
(defparameter *rsp-rec-start* (make-array 1024 :element-type '(unsigned-byte 8) :initial-element 0)
  "each IMEM word: 1 no block starts there (an instruction no block holds, or a branch whose slot none does),
   0 not known")

;; every write into IMEM (sp.lisp: a DMA, the CPU's stores, the reset and
;; the boot): the blocks on the pages it touched are compared again, and a
;; block that is running leaves after the instruction that made the write
;; (an MTC0 that started a DMA: RSP-REC-STEP)
(defun sys.n64::rsp-imem-written (addr nbytes)
  (declare (type u32 addr nbytes))
  (when (lcode-wrote 0 addr nbytes) (host-lcode-leave-set 1))
  ;; the words written and the one before (whose slot one may be) are not known any more
  (let ((w (logand (- (ash addr -2) 1) 1023)))
    (declare (type u32 w))
    (dotimes (k (min 1024 (+ (ash (+ nbytes 3) -2) 2)))
      (setf (aref *rsp-rec-start* (logand (+ w k) 1023)) 0)))
  nil)

;;; ---- the interpreter entries ---------------------------------------------------------------

;; An RSP instruction a block calls the interpreter for, at its pc (made
;; exact by the block): true when the block must be left (a stop request:
;; BREAK or a halt, which the run takes; the instruction went elsewhere
;; than the next one, or began a branch, whose delay slot the run then
;; steps; or a write reached a block's code). So an instruction whose
;; writes symexec cannot follow (the vector unit's lanes) may stand in a
;; block: whatever it did to the flow of control, the block ends there.
(defmacro rsp-rec-step-body (form)
  "FORM, a step of the RSP at its pc, then whether the block must be left (above)"
  `(let ((pc (isa.mips::mips-pc cpu)))
     ,form
     (or (/= (isa.mips::mips-exc cpu) 0) (/= (isa.mips::mips-pc cpu) (logand (+ pc 4) #xFFC))
         (/= (isa.mips::mips-jmp cpu) 0) (/= (host-lcode-leave) 0))))

;; a word no instruction encodes: the whole step (which fetches it again: RSP-RESERVED)
(define-entry rsp-rec-step "rsp_rec_step" (cpu insn)
  (declare (type isa.mips::mips cpu) (type u32 insn) (ignore insn))
  (rsp-rec-step-body (isa.mips::rsp-step cpu)))

;; each instruction's own entry (C name rsp_rec_step_<index>), its word
;; decoded when the block was translated: the step around the instruction's
;; function, no fetch and no decoding (mips.lisp, DEFINE-MIPS-REC-STEPS);
;; RSP-REC-STEP-ADDRESS picks it
(define-mips-rec-steps :rsp rsp-rec-step rsp-rec-step-body :prefix "RSP-REC-STEP" :pos nil)

;;; ---- translating ---------------------------------------------------------------------------------

(declaim (type u8 *rsp-rec-enabled*) (type u64 *rsp-rec-native* *rsp-rec-fallback*))
(defparameter *rsp-rec-enabled* 1 "0: the RSP runs in its interpreter")
(defparameter *rsp-rec-native* 0 "instructions translated natively")
(defparameter *rsp-rec-fallback* 0 "instructions translated as interpreter calls")

(defun rsp-rec-slot-ok (mem at insn)
  "is INSN at AT a branch a block holds with its delay slot, the next word,
   which is neither outside nor such a branch (the two end the block)?"
  (declare (type u32 mem at insn))
  (and (rsp-rec-delay-branch-p at insn)
       (let* ((sa (logand (+ at 4) #xFFC)) (slot (rsp-rec-fetch mem sa)))
         (not (or (rsp-rec-outside-p slot) (rsp-rec-delay-branch-p sa slot))))))

(defun rsp-rec-starts-p (pc)
  "does a block start at PC: the instruction there is one a block holds?"
  (declare (type u32 pc))
  (let ((insn (rsp-rec-fetch 0 pc)))
    (if (/= (rsp-rec-branch-kind insn) 0)
        (rsp-rec-slot-ok 0 pc insn)
        (not (rsp-rec-outside-p insn)))))

(defun rsp-rec-translate (inst mem pc)
  "translate the RSP's block at PC, an IMEM offset (INST and MEM the
   table's: one instance, its memory guest memory) -> its slot, or
   +rec-no-room+. As block.lisp's REC-TRANSLATE-KEY: a pass that counts the
   registers, up to an instruction no block holds or a branch and its slot,
   then the code"
  (declare (type u32 inst mem pc))
  (let ((n 0) (end nil) (at pc))
    (declare (type u32 n at))
    (dotimes (g *rec-gprs-held*) (setf (aref *rec-uses* g) 0))
    (setq *rec-temps-max* 0 *rec-chain* 0 *rec-step-pos* 0)
    (rec-vbegin-block)
    (rsp-rec-block-begin 0)
    (loop
      (when (or end (>= n +rec-max-insns+)) (return))
      (let ((insn (rsp-rec-fetch mem at)))
        (cond
          ((and (/= (rsp-rec-branch-kind insn) 0) (<= (+ n 2) +rec-max-insns+) (rsp-rec-slot-ok mem at insn))
           (dotimes (k 2)
             (let ((w (rsp-rec-fetch mem at)))
               (setq *rec-insn-pc* at)
               (rsp-rec-count-one w)
               (setq at (logand (+ at 4) #xFFC) n (+ n 1))))
           (setq end t))
          ((rsp-rec-outside-p insn) (setq end t))
          (t
           (setq *rec-insn-pc* at)
           (rsp-rec-count-one insn)
           (setq at (logand (+ at 4) #xFFC) n (+ n 1))))))
    (rec-choose-hot)
    (rsp-rec-block-begin 0)
    (let ((entry (rec-emit-prologue)) (mask 0))
      (declare (type u64 mask))
      (setq at pc)
      (dotimes (i n)
        (let ((insn (rsp-rec-fetch mem at)))
          (rec-begin-insn)
          (setq *rec-insn-pc* at *rec-insn-index* i)
          (if (rsp-rec-emit-one at i insn)
              (setq *rsp-rec-native* (+ *rsp-rec-native* 1) mask (logior mask (ash 1 i)))
              (setq *rsp-rec-fallback* (+ *rsp-rec-fallback* 1)))
          (setq at (logand (+ at 4) #xFFC))))
      (rec-emit-end at n (rsp-rec-block-end-pc at))
      (lcode-commit inst mem pc n entry mask))))

(defun rsp-rec-lookup (inst mem pc)
  "the slot of the RSP's block at PC, translated if need be under the
   translation lock (lcode.lisp's lookup, as define-rec-guest makes it for a
   local table), or +lcode-none+: on the RSP's own thread a block that does
   not fit drops nothing, the VR4300's thread may be in one of its blocks;
   it asks that thread to (n64.lisp, *REC-ROOM-WANTED*), and the RSP steps
   until it has"
  (declare (type u32 inst mem pc))
  (let ((slot (lcode-find inst mem pc)))
    (if (= slot +lcode-none+)
        (loop
          (rec-lock)
          (let* ((s (lcode-find inst mem pc))
                 (r (if (= s +lcode-none+) (rsp-rec-translate inst mem pc) s))
                 (gen *rec-gen*) (cause *rec-room-cause*))
            (declare (type u32 s r gen) (type u8 cause))
            (host-rec-unlock)
            (cond ((/= r +rec-no-room+) (return r))
                  ((sys.n64::rsp-side-p)
                   (setq *rec-room-gen* gen *rec-room-wanted* cause)
                   (return +lcode-none+))
                  (t (rec-room gen cause)))))
        slot)))

;;; ---- running -------------------------------------------------------------------------------------

;; a block of RSP code: uint32_t (*)(mips *cpu, uint8_t *mem) -> the
;; instructions run. A Lisp runs no machine code: the reference interprets
;; the instructions the block was made from, with its exit rules
(defhost host-code-run-rsp ((entry u32) (cpu isa.mips::mips)) u32
  (rsp-rec-reference-run entry cpu))

(defun rsp-rec-reference-run (entry cpu)
  (let* ((pc (isa.mips::mips-pc cpu)) (slot (lcode-find 0 0 pc)) (len (aref *lcode-len* slot)) (n 0))
    (unless (= (aref *lcode-entry* slot) entry)
      (error "no RSP block at ~X has entry ~D" pc entry))
    (loop
      (when (>= n len) (return n))
      (setq n (+ n 1))
      (when (rsp-rec-step cpu 0) (return n)))))

(defun rsp-rec-block-at (pc)
  "the slot of the RSP's block at PC, translated if need be, or +lcode-none+
   where none starts (remembered: *rsp-rec-start*), or while the code
   region waits to be emptied (RSP-REC-LOOKUP). A block found by its words
   started there when it was translated, from the same words"
  (declare (type u32 pc))
  (let ((slot (lcode-find 0 0 pc)))
    (cond ((/= slot +lcode-none+) slot)
          ((/= *rec-room-wanted* 0) +lcode-none+)
          ((rsp-rec-starts-p pc) (rsp-rec-lookup 0 0 pc))
          (t (setf (aref *rsp-rec-start* (ash pc -2)) 1) +lcode-none+))))

(defun rsp-rec-steps (cpu max)
  "the RSP's blocks from its pc, one after another, each when one starts at
   the pc, it is not in a delay slot, the last one ran whole with no stop
   request, and it has at most what is left of MAX instructions -> the
   instructions they ran; 0: none ran, the run steps one (sp.lisp). Nothing
   the run does between two steps changes then (a stop or a halt is a stop
   request: sp.lisp's RSP-RUN-CYCLES), so this is as many steps"
  (declare (type isa.mips::mips cpu) (type u32 max))
  (let ((ran 0) (entered 0) (native 0) (go (= *rsp-rec-enabled* 1)))
    (declare (type u32 ran entered native))
    (host-lcode-leave-set 0)
    (loop
      (unless go (return))
      (setq go nil)
      (let ((pc (isa.mips::mips-pc cpu)))
        (when (and (= (isa.mips::mips-bd cpu) 0) (= (aref *rsp-rec-start* (ash pc -2)) 0))
          (let ((slot (rsp-rec-block-at pc)))
            (when (/= slot +lcode-none+)
              (let ((len (aref *lcode-len* slot)))
                (when (<= len (- max ran))
                  (let ((n (host-code-run-rsp (aref *lcode-entry* slot) cpu)) (mask (aref *lcode-mask* slot)))
                    (declare (type u32 n) (type u64 mask))
                    (setq ran (+ ran n) entered (+ entered 1)
                          native (+ native (logcount (if (>= n 64) mask (logand mask (- (ash 1 n) 1)))))
                          go (and (= n len) (= (isa.mips::mips-exc cpu) 0) (= (host-lcode-leave) 0)))))))))))
    (host-lcode-leave-set 0)
    (unless (= entered 0)
      (host-rec-count-add +lcode-count-entered+ entered)
      (host-rec-count-add +lcode-count-ran+ ran)
      (host-rec-count-add +lcode-count-ran-native+ native))
    ran))

(defun sys.n64::rsp-block-steps (cpu max)
  (declare (type isa.mips::mips cpu) (type u32 max))
  (rsp-rec-steps cpu max))

(defun rsp-rec-summary ()
  "the RSP's recompiler counts, after the run's summary (src/sys/n64/main.lisp)"
  (host-write-string "rec: RSP blocks ") (host-write-udec *lcode-blocks*)
  (host-write-string " (") (host-write-udec *rsp-rec-native*) (host-write-string " native, ")
  (host-write-udec *rsp-rec-fallback*) (host-write-string " interpreter calls), found by content ")
  (host-write-udec (lcode-found)) (host-write-string ", IMEM writes over code ") (host-write-udec (lcode-bumps))
  (host-write-string ", branches ") (host-write-udec *rsp-rec-branches*)
  (host-write-string " (native slots ") (host-write-udec *rsp-rec-slots-native*) (host-write-string ")")
  (host-write-string "; ran ") (host-write-udec (lcode-entered)) (host-write-string " blocks, ")
  (host-write-udec (lcode-ran)) (host-write-string " instructions (") (host-write-udec (lcode-ran-native))
  (host-write-string " native)")
  (host-newline)
  nil)
