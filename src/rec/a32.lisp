;;;; a32.lisp - AArch32 host-neutral recompiler glue: emitters, conditions, IT blocks, step entries and run loop.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The host-neutral glue of the AArch32 guest (src/isa/a32: A32, T32 and T16
;;;; on one state), paired with its derived register map (define-auto-regmap);
;;;; the rest of src/rec is guest-neutral (docs/rec.md).
;;;;
;;;; A block is keyed by its address, its instruction set (the CPSR's T bit)
;;;; and ITSTATE, so the translator knows both when it translates (a block
;;;; entered in an IT block is another block). Through the block it follows
;;;; ITSTATE as the step does (it-advance, IT's own write: A32-IT-WRITTEN of
;;;; src/isel/a32x86.lisp), and writes the CPSR's IT bits only before an
;;;; interpreted instruction and at the block's end (rec-it-sync).
;;;;
;;;; A conditional instruction (A32's cond field, a Thumb branch's own, the
;;;; condition of an IT block) runs its plan for the condition holding behind
;;;; a test of the condition, itself a plan (A32-COND-PLANS: CONDITION-HOLDS
;;;; of state.lisp covered with x86 forms): TEST and JE over the
;;;; instruction's code. The emitter gets an A32 word with cond AL, a Thumb
;;;; branch's word as it is (its plan's guards read the field: B<c>.W's cond
;;;; 111x is another encoding's). An instruction without a plan calls the
;;;; interpreter's step entry for it (rec_step_<set>_<index>), which tests
;;;; its condition itself.
;;;;
;;;; The machine's run loop (src/sys/vita/cpu.lisp, src/sys/ctr/cpu.lisp)
;;;; steps through CPU-STEPS, which this file redefines to run a block
;;;; (CPU-STEPS below): the HLE's thunks (the Vita's) are addresses the loop
;;;; dispatches before it runs anything, and an SVC (the 3DS's) ends the
;;;; block that runs it, so the calls and the thread switches see the state
;;;; exact between blocks.
;;;;
;;;; The board of the GBA and the DS (src/sys/gbads, the a32-bus switch:
;;;; every access the machine's; the GBA's bus counts each fetch's cycles,
;;;; the DS's ARM9 two instructions a cycle) runs its blocks through
;;;; CPU-BLOCK (below, "The GBA's and the DS's board"): a block holds only
;;;; code the machine's bus says may be held (CODE-BLOCK-P), its code read
;;;; through the bus's PEEK, and ends after an interpreted instruction that
;;;; does more than load; the fetches of its native instructions are counted
;;;; in order by the interpreted ones' steps and when it returns.

(in-package :rec)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (use-package :isa.a32 :rec)
  (setq *rec-statics* '((isel::itstate *rec-itstate*))
        *rec-note-slots* '(isel::cpsr)))

;; Static translation state besides fields and pc: instruction set (*rec-thumb*) and ITSTATE.
(declaim (type u32 *rec-thumb* *rec-it-now* *rec-it-cpsr* *rec-itstate*))
(defparameter *rec-thumb* 0 "1: the block is Thumb code (T32 and T16), 0: A32")
(defparameter *rec-it-now* 0 "ITSTATE before the instruction being translated")
(defparameter *rec-it-cpsr* 0 "ITSTATE as the code so far leaves it in the CPSR")
(defparameter *rec-itstate* 0 "ITSTATE as the emitters see it: its condition AL")

;;; ---- the emitters, from (a32-x86-tilings) ------------------------------------------------

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *a32-set-codes* '((isa.a32::a32 . 0) (isa.a32::t32 . 1) (isa.a32::t16 . 2))
    "the code of each instruction set in the recompiler's dispatch")

  (defun a32-set-name (isa) (string-downcase (symbol-name isa)))

  (defun a32-cond-pos (insn)
    "the position of INSN's cond field, or 255"
    (let ((f (find "COND" (insn-fields insn) :key (lambda (f) (symbol-name (first f))) :test #'string=)))
      (if f (second f) 255)))

  (defun a32-reaches-npc-p (insn)
    "may INSN write the next pc? What stands behind a test for a number that a field has no bits for is never
     run: LDR's body asks whether Rt is 15, and a Thumb load's Rt has 3 bits"
    (labels ((never-p (x)
               (and (consp x) (eq (car x) '=) (= (length x) 3) (symbolp (second x)) (integerp (third x))
                    (let ((f (assoc (second x) (insn-fields insn))))
                      (and f (>= (third x) (ash 1 (third f)))))))
             (walk (x) (cond ((atom x) (and (symbolp x) (string= (symbol-name x) "ARM-NPC")))
                             ((eq (car x) 'quote) nil)
                             ((and (eq (car x) 'if) (never-p (second x))) (walk (fourth x)))
                             (t (or (walk (car x)) (walk (cdr x)))))))
      (walk (isel::insn-canon insn)))))

(defmacro rec-state-off (slot)
  `(slot-offset arm ,(intern (symbol-name slot) :isa.a32)))
(defmacro rec-state-width (slot)
  (or (cdr (assoc slot isel::*a32-slots*)) (error "no AArch32 slot ~S" slot)))
;; a register of a file of the state (isel's (:rf d n): a D register, N an
;; expression of the instruction's fields): its offset, and its bits
(defmacro rec-file-off (file n)
  (unless (member file isel::*a32-files* :test #'core::same-name-p)
    (error "no AArch32 register file ~S" file))
  `(rec-fpr-off ,n))
(defmacro rec-file-width (file)
  (unless (member file isel::*a32-files* :test #'core::same-name-p)
    (error "no AArch32 register file ~S" file))
  64)

(defmacro define-a32-emitters ()
  (let ((defs nil) (cases (list (list) (list) (list))) (count 0)
        (host (host-layer (rec-host-key) :isel-host)))
    (dolist (isa (isel:a32-isas))
      (dolist (x (isel:auto-pair-plans-for isa host))
        (destructuring-bind (name &rest variants) x
          ;; a variant isel covers and the map cannot hold says so, with the numbers: where its guards hold
          ;; the instruction is the interpreter's
          (dolist (v variants)
            (unless (funcall (fits-on isa) v)
              (format t "rec ~(~A ~A~): the variant when ~(~S~) needs ~S (general scratch, XMM scratch, pool values, pool reads) of the map's ~S: not emitted~%"
                      isa name (second v) (let ((isel::*prove-isa* isa)) (variant-needs v))
                      (list +rec-nscratch+ +rec-nvscratch+ +rec-pool-insn+ +rec-pool-insn-loads+))))
          (when (some (fits-on isa) variants)
            (let* ((insn (find-insn isa name))
                   (code (cdr (assoc isa *a32-set-codes*)))
                   (fn (intern (format nil "REC-NATIVE/~A/~A" (symbol-name isa) (symbol-name name)) :rec)))
              (incf count)
              (push (gen-emitter fn insn variants) defs)
              (push `(,(insn-index insn) (,fn insn emit)) (nth code cases)))))))
    `(progn
       ,@(nreverse defs)
       (defun rec-native-set (set idx insn emit)
         "the native emitter of instruction IDX of SET (0 A32, 1 T32, 2 T16)
          for the word INSN (EMIT: write its code, else count its
          registers) -> t, or nil: no plan or a guard fails"
         (declare (type u8 set) (type u32 idx insn))
         (case set
           ,@(loop for c below 3
                   collect `(,c (case idx ,@(sort (nth c cases) #'< :key #'car) (t nil))))
           (t nil)))
       (eval-when (:compile-toplevel :load-toplevel :execute)
         (defun rec-covered-count () ,count)))))

(define-a32-emitters)
(define-rec-refused rec-refused-a32 isa.a32::a32)
(define-rec-refused rec-refused-t32 isa.a32::t32)
(define-rec-refused rec-refused-t16 isa.a32::t16)

;; the conditions: (rec-cond/<c> emit) for c of 0 to 13 -> the register
;; holding 1 when the condition holds (EMIT), or the scratch registers it takes
(defmacro define-a32-conds ()
  (let* ((defs nil) (cases nil) (reads nil)
         (isa 'isa.a32::a32) (bits (isel:isa-flag-bit-map isa))
         (fields (cdr (assoc 'isel::cpsr bits))))
    (dolist (c (isel:a32-cond-plans (host-layer (rec-host-key) :isel-host)))
      (when (third c)
        (let ((fn (intern (format nil "REC-COND/~D" (first c)) :rec)))
          ;; The predicate sits outside the instruction plan. Its state view
          ;; names precisely the fields that must survive a failed condition.
          (let ((mask 0))
            (dolist (atom (isel::collect-expr-reads isa (fourth c) bits nil))
              (let ((field (assoc atom fields :test #'equal)))
                (setq mask (logior mask (if field (ash (1- (ash 1 (third field))) (second field))
                                           (isel:a32-live-mask))))))
            (push `(,(first c) ,(if (zerop mask) (isel:a32-live-mask) mask)) reads))
          (push (gen-value-emitter fn (third c)) defs)
          (push `(,(first c) (,fn emit)) cases))))
    `(progn
       ,@(nreverse defs)
       (defun rec-cond-reads (c)
         (declare (type u32 c))
         (case c ,@(nreverse reads) (t ,(isel:a32-live-mask))))
       (defun rec-cond-value (c emit)
         "the condition C's plan: with EMIT its code -> its register; else
          its scratch registers; 255 when it has none"
         (declare (type u32 c))
         (case c ,@(nreverse cases) (t 255))))))

(define-a32-conds)

;; the instructions' facts the translator needs, per set and index: where
;; the cond field is, whether it ends a block, the ITSTATE it writes
(defmacro define-a32-facts ()
  (destructuring-bind (ends its) (isel:a32-rec-tables)
    (flet ((insns (isa) (isa-insn-list isa)))
      `(progn
         (defun rec-cond-pos (set idx)
           "the position of the cond field of instruction IDX of SET, or 255"
           (declare (type u8 set) (type u32 idx))
           (case set
             ,@(loop for (isa . code) in *a32-set-codes*
                     collect `(,code
                               (case idx
                                 ,@(let ((by nil))
                                     (dolist (i (insns isa))
                                       (let ((p (a32-cond-pos i)))
                                         (unless (= p 255)
                                           (let ((e (assoc p by)))
                                             (if e (push (insn-index i) (cdr e)) (push (list p (insn-index i)) by))))))
                                     (mapcar (lambda (e) `(,(sort (cdr e) #'<) ,(car e))) by))
                                 (t 255))))
             (t 255)))
         (defun rec-ends-set-p (set idx)
           "may instruction IDX of SET write the next pc?"
           (declare (type u8 set) (type u32 idx))
           (case set
             ,@(loop for (isa . code) in *a32-set-codes*
                     collect `(,code
                               (case idx
                                 (,(sort (loop for n in (cdr (assoc isa ends)) for i = (find-insn isa n)
                                               when (a32-reaches-npc-p i) collect (insn-index i))
                                         #'<)
                                  t)
                                 (t nil))))
             (t nil)))
         (defun rec-it-written (idx insn)
           "the ITSTATE T16 instruction IDX (the word INSN) writes, or #x100"
           (declare (type u32 idx insn) (ignorable insn))
           (case idx
             ,@(loop for (name . e) in its
                     collect (let ((i (find-insn 'isa.a32::t16 name)))
                               `(,(insn-index i)
                                 (let ,(mapcar (lambda (f) `(,(first f) (ldb (byte ,(third f) ,(second f)) insn)))
                                               (insn-fields i))
                                   (declare (ignorable ,@(mapcar #'first (insn-fields i))))
                                   (wrap 8 ,e)))))
             (t #x100)))))))

(define-a32-facts)

;;; ---- decoding as the step does ------------------------------------------------------------

(defun rec-set-of (insn)
  "the instruction set of the word INSN in the block's mode: 0 A32, 1 T32, 2 T16"
  (declare (type u32 insn))
  (cond ((= *rec-thumb* 0) 0)
        ((> insn #xFFFF) 1)
        (t 2)))

(defun rec-decode (set insn)
  "INSN's index in SET, as the step decodes it (an A32 cond 1111 word among
   the unconditional encodings, exec.lisp)"
  (declare (type u8 set) (type u32 insn))
  (case set
    (0 (if (= (ash insn -28) 15) (a32-uncond-decode insn) (a32-decode insn)))
    (1 (t32-decode insn))
    (t (t16-decode insn))))

;;; ---- the state and the step entries ---------------------------------------------------------

;; (rec-board name): the symbol NAME of the board of the GBA and the DS (src/sys/gbads) in a build of one,
;; else nil: what this glue does differently there is chosen when it is translated
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun rec-board (name) (and (find-package :sys.gbads) (find-symbol name :sys.gbads))))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun rec-board-bus-counts-p ()
    "does the board's bus count the cycles of each fetch (the GBA's), so that a block's are worth keeping?"
    (eql (symbol-value (rec-board "+INSNS-PER-CYCLE+")) 0)))

;; the CPU's internal cycles in a block (the a32-cycles switch, src/isa/arm/a32/cycles.lisp): an interpreted
;; instruction's step counts its own; a native one's least are known here and are part of the block's sum, and what a
;; multiplier adds it leaves in ARM-IDLE
(defmacro define-rec-idle ()
  (when (build-has :a32-cycles)
    `(progn
       (defun rec-insn-idle (insn)
         "the internal cycles INSN, a word of the block's set, takes at the least (bits 0-1); bit 2: a multiplier's too"
         (declare (type u32 insn))
         (let ((set (rec-set-of insn)))
           (case set
             ,@(loop for (isa . code) in *a32-set-codes*
                     collect `(,code
                               (case (rec-decode set insn)
                                 ,@(loop for i in (isa-insn-list isa)
                                         for (n extra) = (multiple-value-list (isa.a32::a32-insn-idle i))
                                         unless (= n 0)
                                           collect `(,(insn-index i) ,(+ n (if extra 4 0))))
                                 (t 0))))
             (t 0))))
       (declaim (type u64 *rec-idle-0* *rec-idle-1* *rec-idle-m*))
       (defparameter *rec-idle-0* 0 "of the block being written: bit I the low bit of native instruction I's least")
       (defparameter *rec-idle-1* 0 "the high bit")
       (defparameter *rec-idle-m* 0 "1: a multiply, up to 3 more"))))
(define-rec-idle)
(defmacro rec-idle-begin () (if (build-has :a32-cycles) '(setq *rec-idle-0* 0 *rec-idle-1* 0 *rec-idle-m* 0) nil))
(defmacro rec-idle-note (insn)
  (if (build-has :a32-cycles)
      `(let ((k (rec-insn-idle ,insn)) (b (wrap 64 (ash 1 *rec-insn-index*))))
         (declare (type u32 k) (type u64 b))
         (when (logbitp 0 k) (setq *rec-idle-0* (logior *rec-idle-0* b)))
         (when (logbitp 1 k) (setq *rec-idle-1* (logior *rec-idle-1* b)))
         (when (logbitp 2 k) (setq *rec-idle-m* (logior *rec-idle-m* b))))
      nil))

(defmacro rec-board-multipliers (cpu)
  "what the native multiplies since the last count took beyond their least, two bits each (mul.lisp), counted; those
   cycles pass before the next fetch, which their least already put out of sequence. Where the bus read code ahead
   meanwhile, the segment they are in is counted again"
  `(let ((x (isa.a32::arm-idle ,cpu)))
     (declare (type u32 x))
     (unless (= x 0)
       (let ((at (,(rec-board "FETCH-UNIT-AT"))))
         (declare (type u32 at))
         (if (= at 1)
             (setq ,(rec-board "*CYCLES*") (+ ,(rec-board "*CYCLES*") (logcount (logand x #x55555555)) (* 2 (logcount (logand x #xAAAAAAAA)))))
             (let ((j (floor (wrap 32 (- at (rec-fetch-at *rec-board-pc* *rec-board-bytes*))) *rec-board-bytes*)) (slot *rec-board-slot*))
               (declare (type u32 j slot))
               (,(rec-board "FETCH-UNIT-AGAIN") x (ash (aref *rec-board-idle-0* slot) (- j)) (ash (aref *rec-board-idle-1* slot) (- j))
                (ash (aref *rec-board-idle-m* slot) (- j))))))
       (setf (isa.a32::arm-idle ,cpu) 0))))

(defmacro rec-fetch-at (pc bytes)
  "the address the bus sees of the fetch of the instruction at PC: an ARM7TDMI's pc keeps bit 1 of a BX's target in A32"
  `(wrap 32 (logand ,pc (lognot (- ,bytes 1)))))

(defmacro rec-board-refill (end)
  "the running block ended with no exception, END the address behind the last instruction it ran: when that one went
   on elsewhere, or in the other instruction set, a branch taken, the fetches that fill the pipeline again are counted"
  (if (build-has :a32-cycles)
      `(let ((at (arm-pc ,(rec-board "*CPU*"))) (bytes (if (logbitp 5 (arm-cpsr ,(rec-board "*CPU*"))) 2 4)))
         (declare (type u32 at bytes))
         (unless (and (= at ,end) (= bytes *rec-board-bytes*))
           (,(rec-board "FETCH-REFILL") (rec-fetch-at at bytes) bytes)))
      nil))

(defmacro rec-board-start (slot pc bytes)
  "true when the block in SLOT, at PC, its instructions BYTES bytes each, may start where the board's loop is: its
   first run of native instructions starts, and its first interpreted one, before the loop would act
   (CPU-BLOCK-FITS). It is the running block then. Where the bus counts the fetches, those up to the first
   interpreted instruction, its own with them, are counted as it starts: what is between looks at no clock. A macro:
   every block starts by it, from two places"
  (flet ((g (n) (rec-board n)))
    (if (rec-board-bus-counts-p)
        `(let* ((at ,pc) (from (rec-fetch-at at ,bytes))
                (head (aref *rec-board-heads* (+ (* 2 ,slot) 1))) (cost (aref *rec-board-heads* (* 2 ,slot))))
           (declare (type u32 at from) (type u64 head cost))
           (when (= cost 0)
             (setq cost (,(g "FETCH-COSTS") from (- (floor (rec-head-first head) ,bytes) 1) ,bytes
                         ,@(if (build-has :a32-cycles)
                               `((aref *rec-board-idle-0* ,slot) (aref *rec-board-idle-1* ,slot) (aref *rec-board-idle-m* ,slot))
                               '(0 0 0))))
             (setf (aref *rec-board-heads* (* 2 ,slot)) cost))
           (let ((until 0) (all 0) (unit (logbitp 30 cost))) ; UNIT: the bus reads this code ahead
             (declare (type u32 until all))
             (if unit
                 (setq all (rec-unit-cycles cost from ,bytes ,slot 0) until (+ all (* 3 (ldb (byte 5 7) cost))))
                 (progn (when (,(g "FETCH-FOLLOWS-P") from) (setq cost (ash cost -16)))
                        (setq until (ldb (byte 16 0) cost) all (ldb (byte 15 32) cost))))
             (if (,(g "CPU-BLOCK-FITS") until (rec-head-n head))
               (progn
                 (if unit
                     (,(g "FETCH-UNIT-TOOK") all cost from ,bytes)
                     (,(g "FETCH-TOOK") all
                      (if (logbitp 47 cost) 1 (wrap 32 (+ from (rec-head-first head)))))) ; 1: it ends in an internal cycle
                 (setq *rec-board-pc* at *rec-board-n* (rec-head-n head) *rec-board-end* (wrap 32 (+ at (rec-head-bytes head)))
                       *rec-board-site* (rec-head-site head) *rec-board-acts* (rec-head-acts head)
                       *rec-board-bytes* ,bytes *rec-board-done* 0 *rec-board-slot* ,slot)
                 t)
               nil)))
        `(let* ((at ,pc) (wide ,bytes) (n (aref *rec-len* ,slot)) (mask (aref *rec-mask* ,slot))
                (m (min (- n 1) (ctz 64 (lognot mask)))) (cost (,(g "FETCH-CYCLES") at m wide)))
           (declare (type u32 at wide n m) (type u64 mask cost))
           (if (,(g "CPU-BLOCK-FITS") (wrap 32 cost) n)
               (progn
                 (setq *rec-board-pc* at *rec-board-n* n *rec-board-mask* mask *rec-board-charged* 0
                       *rec-board-end* (wrap 32 (+ at (* n wide))) *rec-board-acts* (if (logbitp (- n 1) mask) 0 1)
                       *rec-board-bytes* wide *rec-board-done* 0)
                 t)
               nil)))))

;; A block's head where the bus counts the fetches, two u64 in a row (*REC-BOARD-HEADS*): what FETCH-COSTS says of its
;; first segment, 0 not asked yet; and from bit 0 its instructions, from 8 its bytes, from 20 the bytes of the first
;; segment (up to the first interpreted instruction, with it, or to the end), at 31 whether its last instruction is an
;; interpreted one, from 32 the index of the site of its first interpreted one
(defmacro rec-head-n (h) `(ldb (byte 8 0) ,h))
(defmacro rec-head-bytes (h) `(ldb (byte 12 8) ,h))
(defmacro rec-head-first (h) `(ldb (byte 11 20) ,h))
(defmacro rec-head-acts (h) `(ldb (byte 1 31) ,h))
(defmacro rec-head-site (h) `(ash ,h -32))

(defmacro rec-code-read (bits addr)
  "BITS of code at ADDR: guest memory's, or on the board of the GBA and the DS its bus's read of them with no
   cycles counted and no device read (PEEK), its line marked (CODE-MARK)"
  (if (rec-board "PEEK")
      `(progn (,(rec-board "CODE-MARK") (wrap 32 ,addr)) (,(rec-board "PEEK") ,bits (wrap 32 ,addr)))
      `(mem-read ,bits ,addr :le)))

(defun rec-fetch (addr)
  "the instruction at ADDR in the block's mode: an A32 word, a T16 halfword,
   or a T32 instruction (its first halfword the high bits)"
  (declare (type u64 addr))
  (if (= *rec-thumb* 0)
      (rec-code-read 32 addr)
      (let ((hw (rec-code-read 16 addr)))
        (if (isa.a32::thumb32-first-p hw)
            (logior (ash hw 16) (rec-code-read 16 (wrap 32 (+ addr 2))))
            hw))))

(defun rec-insn-bytes (insn)
  (declare (type u32 insn))
  (if (= (rec-set-of insn) 2) 2 4))

;; Guest GPR, FPR, PC and NPC offsets are emit.lisp's shared REC-GPR-OFF, REC-FPR-OFF,
;; REC-PC-OFF and REC-NPC-OFF, fed by A32-REC-CONTEXT below (called from REC-BLOCK-BEGIN).
;; A guest file does not redefine them: a kit with more than one guest would take that layout
;; for every guest.
(defmacro define-a32-rec-context ()
  (let* ((m (or (cdr (assoc :a32 *rec-regmaps*)) (error "no register map :A32 for AArch32")))
         (aliases (guest-regmap-numbers :a32 :gpr-alias))
         (gprs (or (second (assoc :gprs m)) 16)))
    `(defun a32-rec-context ()
       "the emitter's guest context: AArch32's"
       (setq *rec-gprs* ,gprs
             *rec-gpr-count* 16
             *rec-gpr-stride* 4
             *rec-gpr-base* (slot-offset arm r)
             *rec-fpr-base* (slot-offset arm d)
             *rec-spill-base* 0
             *rec-pc-at* (slot-offset arm pc)
             *rec-npc-at* (slot-offset arm npc)
             *rec-gprs-held* ,(or (second (assoc :held m)) (min gprs 64))
             *rec-vgprs* 0
             *rec-gpr-bytes* ,(floor (or (second (assoc :gpr-bits m)) 32) 8)
             *rec-pc-bytes* ,(floor (or (second (assoc :pc-bits m)) 32) 8)
             *rec-nalias* ,(length aliases)
             *rec-pc-mask* #xFFFFFFFFFFFFFFFF)
       ,@(loop for r in aliases for k from 0 collect `(setf (aref *rec-alias-regs* ,k) ,r))
       nil)))

(define-a32-rec-context)

(defun rec-hook-p (insn) (declare (type u32 insn) (ignore insn)) nil)

(declaim (type u8 *rec-last-native*))
(defparameter *rec-last-native* 0 "1: the count pass found the last instruction native")

;; An interpreted instruction that only loads (REC-PURE-LOAD-P) changes nothing the board's loop looks at between
;; instructions but the clock and what a read of a register brings (REC-BOARD-AFTER looks); any other may (a store
;; of a register, a write of the CPSR, an exception), and ends its block
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun rec-pure-load-insn-p (insn)
    "does INSN only load: every call with an effect in its body a read of the bus (ARM-BUS-READn, one at least)
     or an exception's raise, every place it writes a general register or the next pc?"
    (let ((reads 0) (ok t) (isel::*pure-fns* (isel::a32-readers)))
      (labels ((place-ok-p (p)
                 (or (and (consp p) (eq (car p) :reg))
                     (and (consp p) (symbolp (car p)) (string= (symbol-name (car p)) "ARM-NPC"))))
               (walk (x)
                 (cond ((atom x))
                       ((eq (car x) 'quote))
                       ((member (car x) '(let let*))
                        (dolist (b (second x)) (when (consp b) (walk (second b))))
                        (mapc #'walk (cddr x)))
                       ((eq (car x) 'setf)
                        (loop for (p v) on (cdr x) by #'cddr
                              do (unless (place-ok-p p) (setq ok nil)) (walk v)))
                       ((eq (car x) 'setq) (loop for (nil v) on (cdr x) by #'cddr do (walk v)))
                       ((eq (car x) 'case) (walk (second x)) (dolist (c (cddr x)) (mapc #'walk (cdr c))))
                       ((eq (car x) 'cond) (dolist (c (cdr x)) (mapc #'walk c)))
                       ((symbolp (car x))
                        (let ((n (symbol-name (car x))))
                          (cond ((and (> (length n) 12) (string= (subseq n 0 12) "ARM-BUS-READ")) (incf reads))
                                ((string= n "RAISE"))
                                ((isel::effectful-p (car x)) (setq ok nil))))
                        (mapc #'walk (cdr x)))
                       (t (mapc #'walk x)))))
        (walk (isel::insn-canon insn))
        (and ok (> reads 0))))))

(defmacro define-pure-loads ()
  (when (rec-board "CODE-BLOCK-P")
    `(defun rec-pure-load-p (set idx)
       "is instruction IDX of SET one that only loads (REC-PURE-LOAD-INSN-P)?"
       (declare (type u8 set) (type u32 idx))
       (case set
         ,@(loop for (isa . code) in *a32-set-codes*
                 collect `(,code
                           (case idx
                             (,(sort (loop for i in (isa-insn-list isa) when (rec-pure-load-insn-p i)
                                           collect (insn-index i))
                                     #'<)
                              t)
                             (t nil))))
         (t nil)))))

(define-pure-loads)

(defmacro rec-board-ends-p (insn)
  "on the board of the GBA and the DS: does INSN (at *REC-INSN-PC*), counted, end its block? An interpreted
   instruction does, but one that only loads (REC-PURE-LOAD-P), and so does one before code a block may not hold
   (CODE-BLOCK-P); elsewhere nil"
  (if (rec-board "CODE-BLOCK-P")
      `(or (and (= *rec-last-native* 0)
                (let ((set (rec-set-of ,insn))) (not (rec-pure-load-p set (wrap 32 (rec-decode set ,insn))))))
           (not (,(rec-board "CODE-BLOCK-P") (wrap 32 (+ *rec-insn-pc* (rec-insn-bytes ,insn))))))
      nil))

(defun rec-ends-block-p (insn)
  "after the count pass of INSN: a native instruction ends its block when
   its variant writes the next pc; an interpreted one when it may (its step
   leaves the block when it does); on the GBA's and the DS's board, as REC-BOARD-ENDS-P
   says too"
  (declare (type u32 insn))
  (or (rec-board-ends-p insn)
      (if (= *rec-last-native* 1)
          (= *rec-writes-npc* 1)
          (let ((set (rec-set-of insn)))
            (rec-ends-set-p set (wrap 32 (rec-decode set insn)))))))

;;; ---- the board of the GBA and the DS in a block's interpreted instructions ----------------------
;;; Below, "The GBA's and the DS's board": the loop runs a block whose native instructions take no step of their
;;; own, so their fetches are counted by the next interpreted instruction's step, before its own, in their order
;;; (REC-BOARD-BEFORE), and the loop's checks between instructions come after it (REC-BOARD-AFTER). Elsewhere these
;;; are nothing.

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *rec-board-sites-max* nil
    "Optional compile-time cap on the A32 board site table (nil: same size as the block table)."))

(defmacro define-board-steps ()
  (when (rec-board "CPU-BLOCK")
    (flet ((g (n) (rec-board n)))
      `(progn
         (declaim (type u32 *rec-board-pc* *rec-board-n* *rec-board-bytes* *rec-board-end*) (type u8 *rec-board-acts*))
         (defparameter *rec-board-pc* 0 "the address of the block the board's loop runs")
         (defparameter *rec-board-n* 0 "its instructions")
         (defparameter *rec-board-bytes* 4 "the bytes of its instructions (2: Thumb)")
         (defparameter *rec-board-end* 0 "the address behind its last one")
         (defparameter *rec-board-acts* 0 "1: its last instruction is an interpreted one")
         ,@(if (rec-board-bus-counts-p)
             (let* ((n (ash 1 (rec-slot-bits)))
                    (nsites (or *rec-board-sites-max* n)))
               `((declaim (type (simple-array u64 (,(* 2 n))) *rec-board-heads*) (type (simple-array u64 (,nsites)) *rec-board-sites*)
                          (type (simple-array u32 (,n)) *rec-board-slot-site* *rec-board-slot-gen*)
                          (type (simple-array u8 (,n)) *rec-board-slot-cap*)
                          (type u32 *rec-board-slot* *rec-board-site* *rec-board-sites-used* *rec-board-sites-gen*
                                *rec-board-sites-reused* *rec-board-sites-missed*))
                 (defparameter *rec-board-slot* 0 "the slot of the running block")
                 (defparameter *rec-board-site* 0 "the site of its next interpreted instruction")
                 (defparameter *rec-board-heads* (make-array ,(* 2 n) :element-type '(unsigned-byte 64) :initial-element 0)
                   "each slot's block's head (REC-HEAD-N)")
                 (defparameter *rec-board-sites* (make-array ,nsites :element-type '(unsigned-byte 64) :initial-element 0)
                   "what follows each interpreted instruction of a block (REC-SITE-FILL), 0: not asked yet")
                 (defparameter *rec-board-slot-site* (make-array ,n :element-type '(unsigned-byte 32) :initial-element 0)
                   "first site index owned by each block slot for reuse on rewrite (#3979)")
                 (defparameter *rec-board-slot-cap* (make-array ,n :element-type '(unsigned-byte 8) :initial-element 0)
                   "number of sites owned by each block slot")
                 (defparameter *rec-board-slot-gen* (make-array ,n :element-type '(unsigned-byte 32) :initial-element 0)
                   "the *REC-GEN* in which each slot's site slice was allocated")
                 (defparameter *rec-board-sites-used* 1 "how many are given out; the first is of all blocks that found none")
                 (defparameter *rec-board-sites-gen* 0 "the *REC-GEN* they are of")
                 (defparameter *rec-board-sites-reused* 0 "blocks that reused the dropped block's sites in the same slot")
                 (defparameter *rec-board-sites-missed* 0 "blocks that needed sites when none remained (used site 0)")
                 ,@(when (build-has :a32-cycles)
                     `((declaim (type (simple-array u64 (,n)) *rec-board-idle-0* *rec-board-idle-1* *rec-board-idle-m*))
                       (defparameter *rec-board-idle-0* (make-array ,n :element-type '(unsigned-byte 64) :initial-element 0)
                         "each slot's block's *REC-IDLE-0*")
                       (defparameter *rec-board-idle-1* (make-array ,n :element-type '(unsigned-byte 64) :initial-element 0))
                       (defparameter *rec-board-idle-m* (make-array ,n :element-type '(unsigned-byte 64) :initial-element 0))))

                 (defun rec-unit-cycles (cost pc bytes slot j)
                   "FETCH-UNIT-CYCLES of the block in SLOT from its instruction J, at PC"
                   (declare (type u64 cost) (type u32 pc bytes slot j) (ignorable slot j))
                   (let ((c (,(g "FETCH-UNIT-CYCLES") cost pc bytes)))
                     (declare (type u32 c))
                     (if (= c 0)
                         (,(g "FETCH-UNIT-WALK") cost bytes
                          ,@(if (build-has :a32-cycles)
                                '((ash (aref *rec-board-idle-0* slot) (- j)) (ash (aref *rec-board-idle-1* slot) (- j)))
                                '(0 0)))
                         c)))

                 (defun rec-site-fill (site pc)
                   "the site SITE of the running block's interpreted instruction that went on to PC: bit 31 when it was
                    the block's last; else, the next fetch not in sequence, from bit 0 the cycles until the last native
                    one of the run behind it starts, or the interpreted one behind that run, each multiply at its
                    longest; from 12 those of that whole segment's fetches and least internal cycles, the interpreted
                    one's fetch with them; at 24 how many fewer when the next fetch is in sequence; from 32 the address
                    the fetch behind it is in sequence at, 1 when the segment ends in an internal cycle. Or bit 30, and
                    FETCH-COSTS' word for a bus that reads the segment ahead"
                   (declare (type u32 site pc))
                   (let* ((bytes *rec-board-bytes*) (slot *rec-board-slot*) (n *rec-board-n*)
                          (j (floor (wrap 32 (- pc *rec-board-pc*)) bytes)) (r (ash 1 31)))
                     (declare (type u32 bytes slot n j) (type u64 r))
                     (when (< j n)
                       (let* ((k (min (- n j) (ctz 64 (lognot (ash (aref *rec-mask* slot) (- j))))))
                              (m (if (< (+ j k) n) k (- k 1))) ; with the interpreted one, or the last native, M + 1
                              (i0 ,(if (build-has :a32-cycles) '(ash (aref *rec-board-idle-0* slot) (- j)) 0))
                              (i1 ,(if (build-has :a32-cycles) '(ash (aref *rec-board-idle-1* slot) (- j)) 0))
                              (im ,(if (build-has :a32-cycles) '(ash (aref *rec-board-idle-m* slot) (- j)) 0))
                              (from (rec-fetch-at pc bytes)) (cost (,(g "FETCH-COSTS") from m bytes i0 i1 im)))
                         (declare (type u32 k m from) (type u64 i0 i1 im cost))
                         (setq r (if (logbitp 30 cost)
                                     cost
                                     (logior (ldb (byte 12 0) cost) (ash (ldb (byte 12 32) cost) 12)
                                             (ash (ldb (byte 6 0) (- (ldb (byte 15 32) cost) (ldb (byte 15 48) cost))) 24)
                                             (ash (if (logbitp 47 cost) 1 (wrap 32 (+ from (* (+ m 1) bytes)))) 32))))))
                     (unless (= site 0) (setf (aref *rec-board-sites* site) r))
                     r))))
             '((declaim (type u32 *rec-board-charged*) (type u64 *rec-board-mask*))
               (defparameter *rec-board-mask* 0 "its native ones (bit i: the i-th)")
               (defparameter *rec-board-charged* 0 "how many of its first instructions have their fetch counted")))

         (defun rec-board-before (cpu bytes)
           "the block's interpreted instruction at CPU's pc, of BYTES bytes, about to run: the fetches of the native ones
            before it not counted yet, then its own, counted; where the bus counts them all are, but for what the
            multiplies before it took beyond their least"
           (declare (type arm cpu) (type u32 bytes))
           ,@(if (rec-board-bus-counts-p)
                 `((declare (ignore bytes))
                   ,@(if (build-has :a32-cycles) '((rec-board-multipliers cpu)) '((declare (ignore cpu)))))
                 `((let ((to (+ (floor (wrap 32 (- (arm-pc cpu) *rec-board-pc*)) bytes) 1)))
                     (declare (type u32 to))
                     (,(g "FETCH-TAKE") (wrap 32 (+ *rec-board-pc* (* *rec-board-charged* bytes))) (- to *rec-board-charged*) bytes)
                     (setq *rec-board-charged* to))))
           nil)

         (defun rec-board-after (cpu bytes)
           "after the block's interpreted instruction (REC-BOARD-BEFORE's), which went on to the next, at CPU's pc: true
            when the block must be left there, as the loop would act before the next instruction runs (a load's read of
            a register runs the events due: CPU-LOOP-ACTS-P), or before the native ones after it all start, or the
            interpreted one after them (CPU-DUE). Else those start, and where the bus counts the fetches theirs are
            counted, as a block's first are (REC-BOARD-START)"
           (declare (type arm cpu) (type u32 bytes))
           ,(if (rec-board-bus-counts-p)
                `(let* ((site *rec-board-site*) (r (aref *rec-board-sites* site)) (pc (arm-pc cpu)) (from (rec-fetch-at pc bytes)))
                   (declare (type u32 site pc from) (type u64 r))
                   (when (= r 0) (setq r (rec-site-fill site pc)))
                   (unless (= site 0) (setq *rec-board-site* (+ site 1)))
                   (cond ((logbitp 31 r) nil)
                         ((,(g "CPU-LOOP-ACTS-P")) t)
                         ((logbitp 30 r)
                          (let ((all (rec-unit-cycles r from bytes *rec-board-slot* (floor (wrap 32 (- pc *rec-board-pc*)) bytes))))
                            (declare (type u32 all))
                            (if (>= (+ ,(g "*CYCLES*") all (* 3 (ldb (byte 5 7) r))) (,(g "CPU-DUE")))
                                t
                                (progn (,(g "FETCH-UNIT-TOOK") all r from bytes) nil))))
                         (t (let ((until (ldb (byte 12 0) r)) (all (ldb (byte 12 12) r)))
                              (declare (type u32 until all))
                              (when (,(g "FETCH-FOLLOWS-P") from)
                                (let ((less (ldb (byte 6 24) r)))
                                  (declare (type u32 less))
                                  (setq all (- all less) until (if (= until 0) 0 (- until less)))))
                              (if (>= (+ ,(g "*CYCLES*") until) (,(g "CPU-DUE")))
                                  t
                                  (progn (,(g "FETCH-TOOK") all (ash r -32)) nil))))))
                `(let ((j *rec-board-charged*) (n *rec-board-n*) (mask *rec-board-mask*) (k 0))
                   (declare (type u32 j n k) (type u64 mask) (ignore cpu))
                   (if (>= j n)
                       nil
                       (or (,(g "CPU-LOOP-ACTS-P"))
                           (progn
                             (setq k (min (- n j) (ctz 64 (lognot (ash mask (- j))))))
                             (>= (+ ,(g "*CYCLES*")
                                    (,(g "FETCH-CYCLES") (wrap 32 (+ *rec-board-pc* (* j bytes))) (if (< (+ j k) n) k (- k 1)) bytes))
                                 (,(g "CPU-DUE")))))))))))))

(define-board-steps)

(defmacro rec-board-step-before (cpu bytes)
  (if (rec-board "CPU-BLOCK") `(rec-board-before ,cpu ,bytes) nil))
(defmacro rec-board-step-after (cpu bytes)
  (if (rec-board "CPU-BLOCK") `(rec-board-after ,cpu ,bytes) nil))

;; the interpreter for one instruction, called from recompiled code: the
;; step of exec.lisp with the decoding done (its set and index known when
;; the block is translated), the IT block advanced after a Thumb
;; instruction; true when the block must be left (an exception, or the
;; instruction went elsewhere than the next one)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun rec-step-name (i)
    (intern (format nil "REC-STEP/~A/~A" (symbol-name (insn-isa i)) (symbol-name (insn-name i))) :rec)))

(define-entry rec-step "rec_step" (cpu insn)
  (declare (type arm cpu) (type u32 insn) (ignore insn))
  (let ((pc (arm-pc cpu)))
    (arm-step cpu)
    (or (/= (arm-exc cpu) 0) (/= (arm-pc cpu) (wrap 32 (+ pc (if (logbitp 5 (arm-cpsr cpu)) 2 4)))))))

(defmacro define-a32-steps ()
  `(progn
     ,@(loop for (isa . code) in *a32-set-codes*
             append (loop for i in (isa-insn-list isa)
                          collect (let ((len (if (eq isa 'isa.a32::t16) 2 4)))
                                    `(define-entry ,(rec-step-name i)
                                         ,(format nil "rec_step_~A_~D" (a32-set-name isa) (insn-index i)) (cpu insn)
                                       (declare (type arm cpu) (type u32 insn))
                                       (with-isa (,isa)
                                         (let* ((pc (arm-pc cpu))
                                                ,@(unless (eq isa 'isa.a32::a32)
                                                    `((it (isa.a32::itstate)) (in-block (/= (logand it 15) 0)))))
                                           (rec-board-step-before cpu ,len)
                                           (step-begin ,len)
                                           ,(isa.a32::a32-counted i nil `(,(insn-fn i) cpu insn))
                                           (when (= (arm-exc cpu) 0)
                                             ,@(unless (eq isa 'isa.a32::a32)
                                                 `((when in-block (isa.a32::set-itstate (it-advance it)))))
                                             (step-end))
                                           (or (/= (arm-exc cpu) 0) (/= (arm-pc cpu) (wrap 32 (+ pc ,len)))
                                               (rec-board-step-after cpu ,len))))))))
     (defun rec-step-address (insn)
       "the interpreter entry for INSN in the block's mode: (cpu insn) -> true to leave the block"
       (declare (type u32 insn))
       (let ((set (rec-set-of insn)))
         (case set
           ,@(loop for (isa . code) in *a32-set-codes*
                   collect `(,code
                             (case (rec-decode set insn)
                               ,@(loop for i in (isa-insn-list isa)
                                       collect `(,(insn-index i) (entry-address ,(rec-step-name i))))
                               (t (entry-address rec-step)))))
           (t (entry-address rec-step)))))))

(define-a32-steps)

;;; ---- the translator's hooks (block.lisp) ------------------------------------------------------

;;; ---- the flags' liveness in a block ----------------------------------------------------------------------
;;; Each flag an instruction writes (N, Z, C, V, Q, GE: the CPSR's fields isel's A32-LIVE-MASK names) is a commit of
;;; its own into the CPSR word in the state (emit.lisp, REC-STATE-FIELD-OUT). A flag is dead after an instruction
;;; when a later one overwrites it before a read. A condition reads its own fields. Plan reads of the CPSR,
;;; interpreter calls and the end of the block keep all fields live. Each instruction is
;;; counted and emitted with the flags dead after it (*REC-DEAD-FIELDS*): their commits are left out, and a variant
;;; isel made under the contract that some are dead (a flag write no tiling covers left out, search.lisp) may be
;;; the one that holds, so an instruction that is interpreted elsewhere is native there.
;;;
;;; The first pass reads the block as far as it goes when every flag after each instruction is dead, the most its
;;; instructions may be native under, and counts nothing (REC-COUNT-ONE). REC-BLOCK-COUNTED then goes from the last
;;; instruction to the first, each one's dead flags from those after it; one the first pass let the block go on
;;; past as native but which is interpreted under its own, and ends its block when interpreted, ends it there (the
;;; flags after it then all live). Last, each instruction of the block is counted under its dead flags.

(defmacro rec-flag-mask () (isel:a32-live-mask))

(defmacro define-flag-notes ()
  `(progn
     (declaim (type (simple-array u32 (,+rec-max-insns+)) *rec-word-at*)
              (type (simple-array u64 (,+rec-max-insns+)) *rec-insn-pcs*)
              (type (simple-array u32 (,+rec-max-insns+)) *rec-it-at*))
     (defparameter *rec-word-at* (make-array ,+rec-max-insns+ :element-type 'u32 :initial-element 0)
       "each instruction of the block, as the first pass read it")
     (defparameter *rec-insn-pcs* (make-array ,+rec-max-insns+ :element-type 'u64 :initial-element 0)
       "its address")
     (defparameter *rec-it-at* (make-array ,+rec-max-insns+ :element-type 'u32 :initial-element 0)
       "ITSTATE before it")))
(define-flag-notes)
(declaim (type u32 *rec-count-i* *rec-block-n* *rec-insn-cond*))
(defparameter *rec-count-i* 0 "the instructions the first pass read")
(defparameter *rec-block-n* 0 "the block's instructions (REC-BLOCK-COUNTED)")
(defparameter *rec-insn-cond* 14 "the condition of the instruction REC-INSN-PLAN looked at last (14: always)")

(defun rec-block-begin (key)
  "a block's mode from its KEY: the address, the T bit at 32, ITSTATE at 33; the CPSR's flags followed through it"
  (declare (type u64 key))
  (a32-rec-context)
  (setq *rec-thumb* (ldb (byte 1 32) key)
        *rec-it-now* (ldb (byte 8 33) key)
        *rec-it-cpsr* *rec-it-now*
        *rec-count-i* 0
        *rec-track-off* (rec-state-off cpsr)
        *rec-track-mask* (rec-flag-mask))
  (rec-idle-begin)
  nil)

(defun rec-it-sync ()
  "the CPSR's IT bits = the ITSTATE the translation is at, when the code so
   far leaves another there"
  (when (/= *rec-it-now* *rec-it-cpsr*)
    (let ((it *rec-it-now*) (off (rec-state-off cpsr)))
      ;; IT[7:2] at 15-10, IT[1:0] at 26-25 (state.lisp)
      (rec-slot-mask-update off #x0600FC00
                            (if (/= it 0) (logior (ash (ash it -2) 10) (ash (logand it 3) 25)) 0))
      (setq *rec-it-cpsr* it)))
  nil)

(defun rec-block-end-sync (at) (declare (type u64 at) (ignore at)) (rec-it-sync))
(defun rec-block-end-pc (at) (declare (type u64 at) (ignore at)) nil)
(defun rec-delay-branch-p (at insn) (declare (type u64 at) (type u32 insn) (ignore at insn)) nil)
(defmacro rec-board-outside-p (insn)
  "on the board of the GBA and the DS: is INSN a word no instruction of the block's set decodes to? Its step
   would fetch it again through the bus (REC-STEP), so the board's loop steps it; elsewhere nil"
  (if (rec-board "CODE-BLOCK-P")
      `(let ((set (rec-set-of ,insn))) (= (wrap 32 (rec-decode set ,insn)) #xFFFFFFFF))
      nil))

(defun rec-outside-p (insn)
  (declare (type u32 insn) (ignorable insn))
  (rec-board-outside-p insn))

(defun rec-insn-done (insn fallback)
  "after INSN (FALLBACK 1: the interpreter ran it): ITSTATE follows, as the
   step advances it, or as IT writes it; an interpreted instruction, or IT,
   leaves it in the CPSR"
  (declare (type u32 insn) (type u8 fallback))
  (let* ((set (rec-set-of insn))
         (w (if (= set 2) (rec-it-written (wrap 32 (rec-decode set insn)) insn) #x100))
         (it *rec-it-now*)
         (new (cond ((/= w #x100) w)
                    ((/= (logand it 15) 0) (it-advance it))
                    (t it))))
    (when (= fallback 0) (rec-idle-note insn))
    (when (or (= fallback 1) (/= w #x100)) (setq *rec-it-cpsr* new))
    ;; a native instruction with a way through the interpreter (a trap
    ;; condition) in an IT block: that way's step advanced the CPSR's IT
    ;; bits and the native way did not, so the next sync writes them
    (when (and (= fallback 0) (= *rec-two-ways* 1) (/= (logand it 15) 0))
      (setq *rec-it-cpsr* #x100))
    (setq *rec-it-now* new)
    nil))

(declaim (type u32 *rec-cond-patch*))
(defparameter *rec-cond-patch* 0 "where the current instruction's JE rel32 is, 0: none")

(defmacro rec-idle-unknown-p (c insn)
  "INSN has internal cycles and a condition C: whether they pass is known as it runs, so its step counts them"
  (if (build-has :a32-cycles) `(and (< ,c 14) (/= (rec-insn-idle ,insn) 0)) nil))

(defun rec-insn-plan (at insn emit)
  "INSN at AT natively, under its condition: with EMIT its code (the test,
   then the plan for the condition holding), else count its registers -> t,
   or nil when it has no plan (the interpreter's then)"
  (declare (type u64 at) (type u32 insn))
  (let* ((set (rec-set-of insn))
         (idx (wrap 32 (rec-decode set insn)))
         (pos (rec-cond-pos set idx))
         (in-it (and (/= set 0) (/= (logand *rec-it-now* 15) 0)))
         (c (cond ((/= pos 255) (ldb (byte 4 pos) insn))
                  (in-it (ash *rec-it-now* -4))
                  (t 14)))
         (word (if (and (/= pos 255) (= set 0)) (dpb 14 (byte 4 pos) insn) insn)))
    (declare (type u32 c word) (type u8 pos))
    (setq *rec-itstate* (if in-it (logior #xE0 (logand *rec-it-now* 15)) 0) *rec-insn-cond* c)
    (setq *rec-writes-npc* 0)
    (cond ((rec-idle-unknown-p c insn) nil)
          ((not (rec-native-set set idx word nil)) nil)
          ((and (< c 14) (= (rec-cond-value c nil) 255)) nil)
          ((not emit)
           (when (< c 14) (rec-need-temps (rec-cond-value c nil)))
           t)
          (t
           ;; taken back, its write of ITSTATE to the CPSR is too
           (let ((it *rec-it-cpsr*))
             (declare (type u32 it))
             (or (with-rec-undo (case set (0 (rec-refused-a32 idx)) (1 (rec-refused-t32 idx)) (t (rec-refused-t16 idx)))
                   (progn
                     (setq *rec-cond-patch* 0)
                     ;; the interpreter's way of an instruction with a trap condition:
                     ;; its step reads ITSTATE in the CPSR
                     (when (= *rec-two-ways* 1) (rec-it-sync))
                     (when (< c 14)
                       ;; a skipped branch leaves the next pc the next instruction
                       (when (= *rec-writes-npc* 1)
                         (rec-store-pc (rec-npc-off) (+ at (if (= set 2) 2 4))))
                       (setq *rec-cond-patch* (rec-cond-skip (rec-cond-value c t))))
                     (rec-native-set set idx word t)
                     (when (/= *rec-cond-patch* 0)
                       (rec-patch-rel32 *rec-cond-patch*)
                       ;; the target its plan noted is the next pc only where the condition holds: match
                       ;; guest.lisp by recording both the taken target and the next-instruction fall-through
                       ;; so REC-EMIT-END reads pc from state while keeping 2-way exit classification intact
                       (when (= *rec-writes-npc* 1)
                         (if (= *rec-exit-ntargets* 1)
                             (rec-note-exit-2 *rec-exit-target0* (wrap 64 (+ at (if (= set 2) 2 4))))
                             (setq *rec-exit-ntargets* 0 *rec-exit-target0* 0 *rec-exit-target1* 0))))
                     t))
                 (progn (setq *rec-it-cpsr* it) nil)))))))

(defun rec-count-one (insn)
  "the first pass: INSN at *REC-INSN-PC*, kept for REC-BLOCK-COUNTED; native, for where its block ends
   (REC-ENDS-BLOCK-P), when it is with every flag after it dead; nothing counted"
  (declare (type u32 insn))
  (let ((i *rec-count-i*))
    (declare (type u32 i))
    (setq *rec-writes-npc* 0 *rec-two-ways* 0 *rec-dead-fields* (rec-flag-mask) *rec-counting* 0)
    (setq *rec-last-native* (if (rec-insn-plan *rec-insn-pc* insn nil) 1 0))
    (setq *rec-dead-fields* 0 *rec-counting* 1)
    (when (< i +rec-max-insns+)
      (setf (aref *rec-word-at* i) insn (aref *rec-insn-pcs* i) *rec-insn-pc* (aref *rec-it-at* i) *rec-it-now*)
      (setq *rec-count-i* (+ i 1))))
  nil)

(defun rec-flag-probe (i dead)
  "instruction I of the block, as the first pass read it, under its condition with the flags DEAD after it: its
   variant counted (when *REC-COUNTING*), its flag writes and CPSR read noted -> true when native"
  (declare (type u32 i dead))
  (setq *rec-it-now* (aref *rec-it-at* i) *rec-insn-pc* (aref *rec-insn-pcs* i)
        *rec-writes-npc* 0 *rec-two-ways* 0 *rec-noted-writes* 0 *rec-noted-read* 0 *rec-dead-fields* dead)
  (rec-insn-plan (aref *rec-insn-pcs* i) (aref *rec-word-at* i) nil))

;; the backward pass of the dead flags is block.lisp's (REC-FIELDS-BACKWARD), with these hooks
(define-rec-fields-backward)
(defun rec-field-mask () (rec-flag-mask))
(defun rec-field-probe (i dead) (declare (type u32 i dead)) (rec-flag-probe i dead))
(defun rec-writes-sure-p () (= *rec-insn-cond* 14))
(defun rec-predicate-reads () (rec-cond-reads *rec-insn-cond*))
(defun rec-ends-interpreted-p (i)
  (declare (type u32 i))
  (setq *rec-last-native* 0)
  (rec-ends-block-p (aref *rec-word-at* i)))

(defun rec-block-counted (n)
  "after the first pass read N instructions: the flags dead after each (block.lisp, REC-FIELDS-BACKWARD); then
   each instruction counted under its dead flags -> the block's instructions"
  (declare (type u32 n))
  (let* ((it-end *rec-it-now*) (end (rec-fields-backward n)))
    (declare (type u32 it-end end))
    (dotimes (k end)
      (rec-flag-probe k (aref *rec-dead-fields-at* k)))
    (setq *rec-dead-fields* 0 *rec-it-now* it-end *rec-block-n* end)
    end))

(defun rec-block-goes-on (at i)
  "the block's I-th instruction, at AT, interpreted, would end its block, and more follow: said, and the run
   stopped (an index past the end of *REC-DEAD-AT*: lowered code has no other error). REC-BLOCK-COUNTED ends a
   block at such an instruction; this is its fault"
  (declare (type u64 at) (type u32 i))
  (host-write-string "rec: the AArch32 block's instruction ") (host-write-udec i)
  (host-write-string " of ") (host-write-udec *rec-block-n*)
  (host-write-string ", at ") (host-write-hex at 8)
  (host-write-string ", is interpreted and ends its block, but the block goes on past it") (host-newline)
  (setf (aref *rec-dead-fields-at* (+ +rec-max-insns+ i)) 0)
  nil)

(defun rec-emit-one (at i insn)
  "INSN at AT, the block's I-th: native with the flags dead after it (REC-BLOCK-COUNTED: their commits left out,
   a variant made under their contract allowed), or through the interpreter -> true when native"
  (declare (type u64 at) (type u32 i insn))
  (setq *rec-two-ways* 0 *rec-dead-fields* (if (< i +rec-max-insns+) (aref *rec-dead-fields-at* i) 0))
  (let ((native (rec-insn-plan at insn t)))
    (setq *rec-dead-fields* 0)
    (if native
        t
        (progn (when (and (< (+ i 1) *rec-block-n*) (progn (setq *rec-last-native* 0) (rec-ends-block-p insn)))
                 (rec-block-goes-on at i))
               (rec-it-sync)
               (rec-emit-fallback at i insn)
               nil))))

;; a block of AArch32 code: uint32_t (*)(arm *cpu, uint8_t *mem) -> the
;; instructions run. A Lisp runs no machine code: the reference steps the
;; interpreter through the block's instructions with the block's exit rules
(defhost host-code-run ((entry u32) (cpu arm)) u32
  (rec-reference-run entry cpu))

(defmacro rec-key-it (cpsr)
  (if (isa.a32:a32-has :thumb2)
      `(ash (logior (ash (ldb (byte 6 10) ,cpsr) 2) (ldb (byte 2 25) ,cpsr)) 33)
      0))

(defun rec-key (cpu)
  "the key of the block at CPU's pc: the address, the T bit at 32, and at 33 ITSTATE, in a build with a model that
   has IT blocks (REC-KEY-IT)"
  (declare (type arm cpu))
  (let ((cpsr (arm-cpsr cpu)))
    (logior (arm-pc cpu) (ash (ldb (byte 1 5) cpsr) 32) (rec-key-it cpsr))))

(defun rec-reference-run (entry cpu)
  (let* ((slot (rec-slot (rec-key cpu))) (len (aref *rec-len* slot)) (n 0))
    (unless (= (aref *rec-entry* slot) entry)
      (error "no block at ~X has entry ~D" (arm-pc cpu) entry))
    (loop
      (when (>= n len) (return n))
      (setq n (+ n 1))
      (when (rec-step cpu 0) (return n)))))

;;; ---- running --------------------------------------------------------------------------------

(defun rec-run-one (cpu max)
  "run the block at the pc when it fits in MAX (> 0) instructions, else one
   instruction -> the instructions run"
  (declare (type arm cpu) (type u64 max))
  (let ((pc (arm-pc cpu)))
    (if (and (= (ldb (byte 1 5) (arm-cpsr cpu)) 0) (/= (logand pc 3) 0))
        (progn (arm-step cpu) 1)        ; the step raises the PC alignment fault
        (let* ((slot (rec-lookup-key pc (rec-key cpu))) (len (aref *rec-len* slot)))
          (if (and (> len 0) (<= len max))
              (progn
                (setq *rec-entered* (+ *rec-entered* 1))
                (rec-count-run slot (host-code-run (aref *rec-entry* slot) cpu)))
              (progn (arm-step cpu) 1))))))

(declaim (type u8 *rec-enabled*))
(defparameter *rec-enabled* 1 "0: the machine interprets, as without src/rec")

;; the machine's step (the CPU-STEPS of src/sys/vita/cpu.lisp or src/sys/ctr/cpu.lisp: the ordinary
;; instructions at the pc) runs a block
(defmacro define-cpu-steps ()
  (let ((name (some (lambda (p) (and (find-package p) (find-symbol "CPU-STEPS" p))) '(:sys.vita :sys.ctr))))
    (when name
      `(defun ,name (cpu max)
         (declare (type arm cpu) (type u64 max))
         (if (= *rec-enabled* 0)
             (progn (arm-step cpu) 1)
             (rec-run-one cpu max))))))

(define-cpu-steps)

;;; ---- the GBA's and the DS's board ----------------------------------------------------------------
;;; src/sys/gbads's loop (cpu.lisp, CPU-STEPS) asks CPU-BLOCK to run the block at the pc. A block there holds native
;;; instructions and interpreted ones that only load, and ends after any other interpreted one (REC-BOARD-ENDS-P).
;;; Its first run of native instructions, and its first interpreted one, must start before the loop would act
;;; (CPU-BLOCK-FITS), each later run is let go on by the interpreted one before it (REC-BOARD-AFTER), and the
;;; fetches of the native ones after its last interpreted one are counted when it returns. Before a block is looked
;;; up, the blocks that may hold code a store reached since are dropped (the machine's CODE-DIRTY-NEXT,
;;; REC-CODE-DROPS).
;;;
;;; Its blocks link (block.lisp's REC-LINKS-P): a block's normal exit calls the board (REC-BOARD-LINK, from the
;;; code REC-EMIT-LINK-GUARD writes) before it goes on to the block its cell names, so that the fetches of the
;;; block that ended are counted there, and the next one starts only where the loop would have let it, with nothing
;;; for the loop to do first; else the run returns to the loop, its last block counted.

(defmacro define-board-block ()
  (when (rec-board "CPU-BLOCK")
    (flet ((g (n) (rec-board n)))
      `(progn
         (declaim (type u8 *rec-it-keys*) (type u64 *rec-lines-dropped* *rec-code-resets*))
         (defparameter *rec-it-keys* 0
           "1 once a block was translated in an IT block (its key holds ITSTATE): a line of code stored to drops
            every block, as its blocks are not found by their address alone")
         (defparameter *rec-lines-dropped* 0 "lines of code a store reached, their blocks dropped")
         (defparameter *rec-code-resets* 0 "times a store to code dropped every block")

         (defun rec-code-drops ()
           "the blocks that may hold a line of code a store reached since the last block: those that start up to
            a block's length before it, through its end, as A32 or Thumb code; every block when more lines were
            reached than the machine kept, or when a block's key holds ITSTATE"
           (let ((all 0))
             (declare (type u8 all))
             (setq ,(g "*CODE-STORED*") 0)
             (loop
               (let ((a (,(g "CODE-DIRTY-NEXT"))))
                 (declare (type u32 a))
                 (cond ((= a ,(g "+CODE-NONE+")) (return))
                       ((or (= a ,(g "+CODE-ALL+")) (= *rec-it-keys* 1)) (setq all 1))
                       ((= all 0)
                        (setq *rec-lines-dropped* (+ *rec-lines-dropped* 1))
                        (loop for k of-type u32 from (- a (* 4 +rec-max-insns+))
                                below (+ a (ash 1 ,(g "+CODE-LINE-SHIFT+"))) by 2
                              do (rec-drop (logior k #x100000000))
                                 (when (= (logand k 3) 0) (rec-drop k)))))))
             (if (= all 1)
                 (progn (rec-reset)
                        (setq *rec-it-keys* 0 *rec-code-resets* (+ *rec-code-resets* 1)))
                 (rec-unlink-dropped)))
           nil)

         ;; the block the board's loop runs, as REC-BOARD-BEFORE and REC-BOARD-AFTER read it, and what its links took
         (declaim (type u32 *rec-chain-insns*) (type u8 *rec-board-done*))
         (defparameter *rec-board-done* 0 "1: its fetches and count were taken at its normal exit (REC-BOARD-LINK)")
         (defparameter *rec-chain-insns* 0 "the instructions of the blocks a run went through, counted at their exits")

         ,@(when (rec-board-bus-counts-p)
             `((defun rec-slot-filled (slot)
                 "the head of the block that went into SLOT, and sites for its interpreted instructions: none when the
                  table has no room left, and each is then worked out when it comes"
                 (declare (type u32 slot))
                 (let* ((n (aref *rec-len* slot)) (mask (aref *rec-mask* slot)) (bytes (if (= *rec-thumb* 0) 4 2))
                        (m (if (= n 0) 0 (min (- n 1) (ctz 64 (lognot mask)))))
                        (sites (- n (logcount (logand mask (if (>= n 64) #xFFFFFFFFFFFFFFFF (- (ash 1 n) 1)))))) (site 0))
                   (declare (type u32 n bytes m sites site) (type u64 mask))
                   (unless (= *rec-board-sites-gen* *rec-gen*) ; every block was dropped (REC-RESET)
                     (setq *rec-board-sites-gen* *rec-gen* *rec-board-sites-used* 1))
                   (when (> sites 0)
                     (let ((have (if (= (aref *rec-board-slot-gen* slot) *rec-gen*)
                                     (aref *rec-board-slot-cap* slot)
                                     0)))
                       (declare (type u8 have))
                       (cond
                         ((>= have sites)
                          ;; Reuse the sites this slot already owns in the current generation (#3979).
                          (setq site (aref *rec-board-slot-site* slot)
                                *rec-board-sites-reused* (wrap 32 (+ *rec-board-sites-reused* 1)))
                          (dotimes (i sites) (setf (aref *rec-board-sites* (+ site i)) 0)))
                         ((<= (+ *rec-board-sites-used* sites) ,(or *rec-board-sites-max* (ash 1 (rec-slot-bits))))
                          (setq site *rec-board-sites-used*
                                *rec-board-sites-used* (+ *rec-board-sites-used* sites))
                          (setf (aref *rec-board-slot-site* slot) site
                                (aref *rec-board-slot-cap* slot) (ldb (byte 8 0) sites)
                                (aref *rec-board-slot-gen* slot) *rec-gen*)
                          (dotimes (i sites) (setf (aref *rec-board-sites* (+ site i)) 0)))
                         (t
                          (setq *rec-board-sites-missed* (wrap 32 (+ *rec-board-sites-missed* 1)))))))
                   (setf (aref *rec-board-heads* (* 2 slot)) 0
                         (aref *rec-board-heads* (+ (* 2 slot) 1))
                         (logior n (ash (* n bytes) 8) (ash (* (+ m 1) bytes) 20)
                                 (if (or (= n 0) (logbitp (- n 1) mask)) 0 (ash 1 31)) (ash site 32)))
                   ,@(when (build-has :a32-cycles)
                       '((setf (aref *rec-board-idle-0* slot) *rec-idle-0* (aref *rec-board-idle-1* slot) *rec-idle-1*
                               (aref *rec-board-idle-m* slot) *rec-idle-m*))))
                 nil)
               (declaim (type u32 *rec-board-repriced*))
               (defparameter *rec-board-repriced* 0 "how often the machine's wait states changed (FETCH-COSTS-GONE)")
               (defun ,(g "FETCH-COSTS-GONE") ()
                 (setq *rec-board-repriced* (+ *rec-board-repriced* 1))
                 (dotimes (i *rec-held*) (setf (aref *rec-board-heads* (* 2 (aref *rec-held-at* i))) 0))
                 (dotimes (i *rec-board-sites-used*) (setf (aref *rec-board-sites* i) 0))
                 nil)))

         (defun rec-board-took (own end)
           "the running block ran its first OWN instructions, up to the address END: their count and trail, as their steps
            would have taken them, and what the loop's step would have counted of their fetches and is not yet"
           (declare (type u32 own end))
           ,@(if (rec-board-bus-counts-p)
                 (when (build-has :a32-cycles) `((rec-board-multipliers ,(g "*CPU*"))))
                 `((,(g "FETCH-TAKE") (wrap 32 (+ *rec-board-pc* (* *rec-board-charged* *rec-board-bytes*)))
                    (- own *rec-board-charged*) *rec-board-bytes*)
                   (setq *rec-board-charged* own)))
           (,(g "CPU-BLOCK-RAN") (wrap 32 (- end *rec-board-bytes*)) own *rec-board-bytes*)
           nil)

         (define-entry rec-board-link "rec_board_link" (cpu cell)
           "the running block ended at its normal exit, whose cell is CELL: counted (REC-BOARD-TOOK); then true when
            the run must return to the loop rather than go on to the block CELL names: the loop would act first
            (CPU-LOOP-ACTS-P), the cell names no block or one of another key than CPU's (the set, the pc), or that
            block's first run of native instructions would not start where the loop lets it (CPU-BLOCK-FITS, false
            too where the clock has reached CPU-DUE). A native instruction changes nothing that CPU-LOOP-ACTS-P
            reads (no access to the bus, of the CPSR the flags and T), and REC-BOARD-AFTER asked after every
            interpreted one but a block's last: only a block that ends in an interpreted one asks here"
           (declare (type arm cpu) (type u32 cell))
           (rec-board-took *rec-board-n* *rec-board-end*)
           (rec-board-refill *rec-board-end*)
           (setq *rec-chain-insns* (+ *rec-chain-insns* *rec-board-n*) *rec-board-done* 1)
           (if (and (= *rec-board-acts* 1) (,(g "CPU-LOOP-ACTS-P")))
               t
               (let ((to (aref *rec-cell-to* cell)))
                 (declare (type u32 to))
                 (if (or (= to 0) (/= (aref *rec-tag* (- to 1)) (wrap 64 (+ (rec-key cpu) 1))))
                     t
                     (let ((slot (- to 1)))
                       (declare (type u32 slot))
                       (not (rec-board-start slot (arm-pc cpu)
                                             (if (= (ldb (byte 1 5) (arm-cpsr cpu)) 1) 2 4))))))))

         (defun rec-board-left ()
           "the instructions a run may take through links: what is left of the run's limit (none: all)"
           (if (= ,(g "*INSN-LIMIT*") 0)
               #xFFFFFFFF
               (wrap 32 (min #xFFFFFFFF (- ,(g "*INSN-LIMIT*") ,(g "*INSNS*"))))))

         (defun ,(g "CPU-BLOCK") (c pc)
           "the block of the code at PC run on C, the first CPU -> the instructions it ran, 0 when none. The other CPUs
            of a board that has them ran just before: what they left for the loop to do (a stop, an interrupt) it does
            after one instruction, so no block starts then"
           (declare (type arm c) (type u32 pc))
           (let ((thumb (ldb (byte 1 5) (arm-cpsr c))))
             (declare (type u32 thumb))
             (if (or (and (= thumb 0) (/= (logand pc 3) 0)) (not (,(g "CODE-BLOCK-P") pc)))
                 0
                 (progn
                   (unless (= ,(g "*CODE-STORED*") 0) (rec-code-drops))
                   (let* ((key (rec-key c)) (slot (rec-lookup-key pc key)) (n (aref *rec-len* slot)))
                     (declare (type u64 key) (type u32 slot n))
                     (unless (= (ash key -33) 0) (setq *rec-it-keys* 1))
                     (if (and (> n 0)
                              ,@(when (> (symbol-value (rec-board "+BOARD-CPUS+")) 1) `((not (,(g "CPU-LOOP-ACTS-P")))))
                              (rec-board-start slot pc (if (= thumb 1) 2 4)))
                         (progn
                           ;; the exit the last run returned from goes on to this block next time
                           (rec-link-after key slot n)
                           (setq *rec-chain-insns* 0)
                           (let ((ran (host-code-run-chain (aref *rec-entry* slot) c (rec-board-left))))
                             (declare (type u32 ran))
                             ;; a run that left in a block (an interpreted instruction left it): that block's share
                             (when (= *rec-board-done* 0)
                               (let* ((own (- ran *rec-chain-insns*)) (end (wrap 32 (+ *rec-board-pc* (* own *rec-board-bytes*)))))
                                 (declare (type u32 own end))
                                 (rec-board-took own end)
                                 (when (= (arm-exc c) 0) (rec-board-refill end))))
                             (rec-count-chain n ran (rec-key c))
                             (,(g "CPU-EXCEPTION") c)
                             ran))
                         (progn (rec-link-forget) 0)))))))

         ;; the loop's step again: a run with the recompiler off does not enter CPU-BLOCK at each instruction
         (defun ,(g "CPU-STEPS") (c pc)
           (declare (type arm c) (type u32 pc))
           (if (= *rec-enabled* 0)
               (,(g "CPU-STEP-ONE") c pc)
               (when (= (,(g "CPU-BLOCK") c pc) 0) (,(g "CPU-STEP-ONE") c pc)))
           nil)

         (defun ,(g "CPU-BLOCK-SAY") ()
           (when (>= ,(find-symbol "*FMT-VERBOSE*" :lib) 1)
             (host-write-string "run: code lines stored to with blocks ") (host-write-udec *rec-lines-dropped*)
             (host-write-string ", every block dropped for a store ") (host-write-udec *rec-code-resets*)
             (host-write-string " times; runs that went on through links ") (host-write-udec (rec-linked))
             (host-write-string ", cells emptied for a dropped block ") (host-write-udec *rec-unlinked*)
             (host-newline)
             (host-write-string "run: flag commits made ") (host-write-udec *rec-field-commits*)
             (host-write-string ", left out (overwritten later in their block) ") (host-write-udec *rec-field-dead*)
             (host-newline)
             (host-write-string "run: instructions emitted without their dead flags ")
             (host-write-udec *rec-contract-natives*) (host-newline)
             ,@(when (rec-board-bus-counts-p)
                 '((host-write-string "run: the blocks' cycles were asked for anew ") (host-write-udec *rec-board-repriced*)
                   (host-write-string " times, as the wait states changed") (host-newline)
                   (host-write-string "run: interpreted sites given out ") (host-write-udec (- *rec-board-sites-used* 1))
                   (host-write-string ", reused ") (host-write-udec *rec-board-sites-reused*)
                   (host-write-string ", blocks with none ") (host-write-udec *rec-board-sites-missed*)
                   (host-newline))))
           nil)))))

(define-board-block)

;; the board's links: on, the code of an exit's call of REC-BOARD-LINK, and the run through them
(defmacro define-board-links ()
  (when (rec-board "CPU-BLOCK")
    `(progn
       (defun rec-links-p () t)
       (defun rec-link-pc-only-p () nil)

       (defun rec-emit-link-guard ()
         ;; the exit's call of REC-BOARD-LINK with the state and its cell's index: true goes back to the run loop
         (rec-emit-link-guard-call (entry-address rec-board-link)))

       ;; the block at ENTRY and those its normal exits link to, within LEFT instructions; the reference follows the
       ;; cells as the exits' code does, the board asked first (REC-BOARD-LINK)
       (defhost host-code-run-chain ((entry u32) (cpu arm) (left u32)) u32
         (rec-reference-board-links entry cpu left))

       (defun rec-reference-board-links (entry cpu left)
         (declare (type u32 entry left) (type arm cpu))
         (setq *ref-chain-total* 0 *ref-chain-left* left *ref-chain-last* +code-full+ *ref-chain-native* 0)
         (let ((slot (rec-slot (rec-key cpu))))
           (declare (type u32 slot))
           (unless (= (aref *rec-entry* slot) entry)
             (error "no block at ~X has entry ~D" (arm-pc cpu) entry))
           (loop
             (let ((len (aref *rec-len* slot)) (mask (aref *rec-mask* slot)) (k 0) (early nil))
               (declare (type u32 len k) (type u64 mask))
               (loop
                 (when (or early (>= k len)) (return))
                 (let ((leave (rec-step cpu 0)))
                   (setq k (+ k 1))
                   (when (and leave (or (< k len) (not (logbitp (- k 1) mask))))
                     (setq early t))))
               (if early
                   (progn (setq *ref-chain-native* (+ *ref-chain-native*
                                                      (logcount (logand mask (- (ash 1 (- k 1)) 1)))))
                          (return (+ *ref-chain-total* k)))
                   (setq *ref-chain-native* (+ *ref-chain-native*
                                               (logcount (if (>= k 64) mask (logand mask (- (ash 1 k) 1)))))
                         *ref-chain-total* (+ *ref-chain-total* k) *ref-chain-left* (- *ref-chain-left* k)))
               (let* ((cell (aref *rec-cell* slot)) (e (aref *ref-link-entry* cell)))
                 (declare (type u32 cell e))
                 (if (and (not (rec-board-link cpu cell)) (/= e 0) (= (aref *ref-link-pc* cell) (arm-pc cpu))
                          (<= (aref *ref-link-len* cell) *ref-chain-left*))
                     (setq slot (rec-slot (rec-key cpu)))
                     (progn (setq *ref-chain-last* cell)
                            (return *ref-chain-total*))))))))
       nil)))

(define-board-links)
