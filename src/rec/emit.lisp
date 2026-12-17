;;;; emit.lisp - writing a block's code: the host-neutral part (registers, temporaries, aliases, counts).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Run-time code (the static subset): the emitters gen.lisp makes from the
;;;; isel plans call these to place guest registers in host registers, and
;;;; the translator (run.lisp) calls them for the trampolines and for the
;;;; guest instructions that have no plan. What writes the host's bytes is
;;;; the host's own layer, loaded after this one (src/rec/files.cmake):
;;;; emitx86.lisp for x86-64 and IA-32, emita64.lisp for A64; each defines
;;;; the same functions (rec-mov, rec-load-gpr, rec-state-in, the prologue,
;;;; the fallback, the block's end ...), which this file's code calls.
;;;;
;;;; The guest being translated is a context (src/rec/guest.lisp sets it at
;;;; the start of each of its blocks, from its declarations): where its GPRs,
;;;; its FPRs, its pc and npc are in its state struct, how wide they are,
;;;; how many GPRs host registers may hold, and its aliases. A fallback
;;;; takes the guest's one-instruction interpreter entry for the
;;;; instruction (its step address), which takes the state and the word and
;;;; returns true when the block must be left.

(in-package :rec)

(defmacro define-rec-context ()
  "the guest context's globals, sized for every guest of the build and set
   by a guest's begin (P-begin, guest.lisp): its translator calls it first,
   and a test that emits without one calls it itself. A guest with no begin
   (one translated through block.lisp's hooks, its map without :state) has
   their initial values: the first guest's map's (its GPR count, its
   aliases, Liz's width hooks)"
  (let* ((cs (mapcar (lambda (g)
                       (if (cdr (assoc (car g) *rec-guest-states*))
                           (guest-context (car g))
                           (list :gprs (or (second (assoc :gprs (cdr g))) 32)
                                 :aliases (guest-regmap-numbers (car g) :gpr-alias))))
                     *rec-regmaps*))
         (gprs (max 1 (reduce #'max (mapcar (lambda (x) (getf x :gprs)) cs))))
         (aliases (max 1 (reduce #'max (mapcar (lambda (x) (length (getf x :aliases))) cs))))
         (first (regmap-numbers-opt :gpr-alias)))
    (when (>= gprs +loaded-reg+)
      (error "a guest of this build has ~D GPRs: the registers of a loaded value (isel:+loaded-reg+) are ~D and up"
             gprs +loaded-reg+))
    `(progn
       (defconstant +rec-gpr-capacity+ ,gprs "the most GPRs a guest of the build has (the tables below)")
       (declaim (type (simple-array u8 (,gprs)) *rec-alias* *rec-uses*)
                (type (simple-array u8 (,aliases)) *rec-alias-regs*)
                (type u16 *rec-gprs* *rec-gpr-count*)
                (type u16 *rec-gprs-held*)
                (type u8 *rec-vgprs* *rec-gpr-bytes* *rec-gpr-stride* *rec-pc-bytes* *rec-nalias*)
                (type u32 *rec-gpr-base* *rec-fpr-base* *rec-pc-at* *rec-npc-at* *rec-spill-base*))
       (defparameter *rec-alias* (make-array ,gprs :element-type '(unsigned-byte 8) :initial-element 255)
         "guest GPR -> its host alias in this block, or 255")
       (defparameter *rec-uses* (make-array ,gprs :element-type '(unsigned-byte 8) :initial-element 0)
         "guest GPR -> uses by the block's native instructions (to choose the hot ones)")
       (defparameter *rec-alias-regs*
         (make-array ,aliases :element-type '(unsigned-byte 8)
                     :initial-contents ',(append first (make-list (- aliases (length first)) :initial-element 255)))
         "the translated guest's alias registers")
       (defparameter *rec-nalias* ,(length first) "how many it has")
       (defparameter *rec-gprs* (rec-ngprs) "the translated guest's GPRs")
       (defparameter *rec-gpr-count* (rec-ngprs) "the translated guest's whole GPR slots before split upper halves")
       (defparameter *rec-gprs-held* (rec-ngprs)
         "the first of them host registers may hold, the rest in the state")
       (defparameter *rec-vgprs* (rec-nvgprs) "the translated guest's 128-bit GPRs XMM aliases may hold")
       (defparameter *rec-gpr-bytes* (/ (rec-gpr-bits) 8) "the size of one of its GPRs")
       (defparameter *rec-gpr-stride* (/ (rec-gpr-bits) 8) "the byte stride of one slot in the guest GPR array")
       (defparameter *rec-gpr-base* 0 "where its GPRs start in its state")
       (defparameter *rec-fpr-base* 0 "where its FPRs start, for a guest that has a file of them (FPR)")
       (defparameter *rec-spill-base* 0 "where its spill area starts, for a guest whose state has one (vec.lisp)")
       (defparameter *rec-pc-at* 0 "its pc in its state")
       (defparameter *rec-npc-at* 0 "its npc")
       (defparameter *rec-pc-bytes* (/ (rec-pc-bits) 8) "the size of its pc and npc")
       (declaim (type u64 *rec-pc-mask*))
       (defparameter *rec-pc-mask* #xFFFFFFFFFFFFFFFF
         "the bits an address of its code keeps: a guest whose code is a small memory of its own,
          whose addresses wrap (the RSP's IMEM: FFCh), has its npc and nnpc cut to them"))))

(define-rec-context)

(declaim (type (simple-array (unsigned-byte 8) (65536)) *rec-code*)
         (type u32 *rec-pos* *rec-exit*)
         (type u64 *rec-dirty*)
         (type u8 *rec-ntemp* *rec-nvtemp*))

(defparameter *rec-code* (make-array 65536 :element-type '(unsigned-byte 8) :initial-element 0)
  "the block being written")
(declaim (type u32 *rec-code-limit*))
(defparameter *rec-code-limit* 65536
  "the bytes of *rec-code* a block may take (its size; a test sets less): a translator ends a block before
   an instruction that might not fit with the block's end and pool (guest.lisp, rec-room-p)")
(defconstant +rec-insn-max-bytes+ 16384
  "the most code one guest instruction may take, its plan's or its interpreter call's (rec_enc and
   rec_spuenc check every emitter under it): a plan through the spill area (gen.lisp) writes up to some
   9 KiB")
(defparameter *rec-pos* 0 "the write position in *rec-code*")
(defparameter *rec-exit* 0 "where the block's exit sequence starts")
(defparameter *rec-dirty* 0
  "a bit per alias register (its place in *rec-alias-regs*) whose guest GPR it holds is not yet stored")
(defparameter *rec-ntemp* 0 "scratch registers taken by the current guest instruction")
(defparameter *rec-nvtemp* 0
  "XMM scratch registers taken by the current guest instruction: the most it held at once, as *rec-ntemp*
   (rec-vtemp takes the first free one; spillsat.lisp compares it with gen.lisp's count)")
(declaim (type u8 *rec-aot-frame*) (type u32 *rec-aot-inner*) (type (simple-array u16 (16)) *rec-aot-plan*))
(defparameter *rec-aot-frame* 0
  "1: the block is one of an ahead-of-time function's frame: its aliases the function's, its pushes all the
   callee-saved registers, its other blocks jumping in past its prologue (aot.lisp)")
(defparameter *rec-aot-plan* (make-array 16 :element-type '(unsigned-byte 16) :initial-element 65535)
  "the frame's guest GPR of each alias register (*rec-alias-regs*' order), 65535 none")
(defparameter *rec-aot-inner* 0 "where the block's prologue ends: its entry from its frame's blocks")
(declaim (type u8 *rec-aot-ended*))
(defparameter *rec-aot-ended* 0
  "1: an instruction the object writes itself (aot.lisp, rec-aot-own) ended the block with its own jumps")

;; a pc the block's normal end goes on to within its function's frame needs no place in the state: the
;; frame's block there knows its own (aot.lisp's own definition)
(declaim (notinline rec-aot-frame-pc-p))
(defun rec-aot-frame-pc-p (pc)
  (declare (type u64 pc) (ignore pc))
  nil)

(declaim (type u8 *rec-temps-max* *rec-npush*) (type (simple-array u8 (8)) *rec-push*))
(defparameter *rec-temps-max* 0 "the most scratch registers an instruction of the block may take")
(defparameter *rec-push* (make-array 8 :element-type '(unsigned-byte 8) :initial-element 0)
  "the callee-saved registers the block uses, which its trampolines save")
(defparameter *rec-npush* 0)

(defconstant +no-reg+ 255)

(declaim (type u32 *rec-stage-uses* *rec-stage-off*) (type u8 *rec-stage-reg* *rec-stage-spill*))
(defparameter *rec-stage-uses* 0
  "number of instructions in the block reading or writing a staged delayed-load value")
(defparameter *rec-stage-reg* 255
  "host register holding the block's staged delayed-load value (+no-reg+ when spilled or unused)")
(defparameter *rec-stage-spill* 0
  "1 when the block's staged delayed-load value lives in a host stack spill slot")
(defparameter *rec-stage-off* 0
  "byte offset from the host stack pointer of the staged delayed-load spill slot")

(declaim (notinline rec-stage-out rec-pre-fallback rec-fast-land))
(defun rec-stage-out (r)
  "fail closed on hosts without block-level delayed-load staging"
  (declare (type u8 r) (ignore r))
  (error "rec-stage-out: block delayed-load staging is not implemented on this host"))
(defun rec-pre-fallback () nil)
(defun rec-fast-land () nil)

(declaim (type u8 *rec-chain* *rec-cell-per-inst* *rec-link-ways* *rec-space-cold-on*) (type u32 *rec-cell-now* *rec-scold-n*))
(defparameter *rec-chain* 0 "1: the guest's blocks link their normal exits (hosts.lisp)")
(defparameter *rec-link-ways* 1 "link cells per exit: 2 for two-way inline link cache, 1 for single-way")
(defparameter *rec-cell-now* 0 "the link cell of the block being written (a local table's: its first)")
(defparameter *rec-space-cold-on* 0 "1: defer space-store write-hook checks to a cold tail after block end")
(defparameter *rec-scold-n* 0 "pending cold space-store stubs for the current block (space.lisp)")
(declaim (notinline rec-space-flush-cold))
(defun rec-space-flush-cold () (setq *rec-scold-n* 0) nil)
(declaim (type (signed-byte 32) *rec-chain-guard*))
(defparameter *rec-chain-guard* -1
  "the offset in the guest's state of a byte that must be 0 for a normal exit to follow its link (the SPU's
   interrupt enable: an interrupt is taken between two blocks, in the run loop), or -1 for none")
(declaim (type u32 *rec-guard-jump* *rec-guard-own*))
(defparameter *rec-guard-jump* 0 "where the guard's jump of the exit being written ends (rec-emit-link)")
(defparameter *rec-guard-own* 0 "where the jump of the guest's own test of that exit ends, 0 none (rec-emit-link-guard)")
(defparameter *rec-cell-per-inst* 0
  "1: a local table's block, whose cells are one per instance (the chain record's at 40) and hold the
   instance's epoch, which must be the record's (at 48) for the exit to follow")
(declaim (type u8 *rec-step-pos*))
(defparameter *rec-step-pos* 0
  "1: an interpreted instruction's entry takes a third argument, the instructions the run ran before it (the
   blocks a linked run went through, then the block's own before it): a guest whose machine counts its time
   from where the run started (a guest through block.lisp's hooks: rec-step-pos-p)")
(declaim (type u32 *rec-native-before*))
(defparameter *rec-native-before* 0
  "of the block's instructions written so far, the native ones (a linked block counts them in the chain record)")
(declaim (type u8 *rec-prefix-exit*) (type u32 *rec-prefix-n*))
(defparameter *rec-prefix-exit* 0
  "1: the block being written may leave before any of its instructions past the first, once it ran the
   instructions its run gives it (block.lisp, the prefix exit): its frame keeps that count")
(defparameter *rec-prefix-n* 0 "the block's prefix exits written so far, whose stubs follow its end (block.lisp)")

;; the prefix exit's test (block.lisp): the host layer's (emitx86.lisp, x86-64), which says so at build time
;; (rec-prefix-exit-host-p); define-rec-prefix-exit refuses a host without one, so this one is never asked
(declaim (notinline rec-emit-fit-test rec-emit-prefix-mark rec-emit-prefix-native))
(defun rec-emit-fit-test (i)
  "before instruction I of the block: a jump taken where the block may run I instructions or fewer -> where the
   jump's displacement ends (REC-PATCH-REL32's)"
  (declare (type u32 i) (ignore i))
  0)
(defun rec-emit-prefix-mark (addr)
  "mark a block prefix exit via runtime entry ADDR before returning (x86-64: emitx86.lisp)"
  (declare (type u64 addr) (ignore addr))
  nil)
(defun rec-emit-prefix-native (n)
  "on a linked block's prefix exit, add N native instructions before it to chain->native"
  (declare (type u32 n) (ignore n))
  nil)

;; a guest's glue (a32x86.lisp, mips.lisp, ppci386.lisp) defines these again over its own state
(declaim (notinline rec-gpr-off rec-fpr-off rec-pc-off rec-npc-off))
(defun rec-gpr-off (g)
  "the offset of the translated guest's GPR G in its state"
  (declare (type u16 g))
  (if (< g *rec-gpr-count*)
      (+ *rec-gpr-base* (* *rec-gpr-stride* g))
      (+ *rec-gpr-base* (* *rec-gpr-stride* (- g *rec-gpr-count*)) *rec-gpr-bytes*)))

(defun rec-fpr-off (f)
  "the offset of the translated guest's FPR F (its double's bits)"
  (declare (type u8 f))
  (+ *rec-fpr-base* (* 8 f)))

(defun rec-pc-off () *rec-pc-at*)
(defun rec-npc-off () *rec-npc-at*)

(declaim (type u8 *rec-npc-set* *rec-writes-npc*) (type u64 *rec-insn-pc*))
(defparameter *rec-writes-npc* 0
  "1: the variant an emitter's count pass chose writes npc (a branch: its
   block ends there)")
(defparameter *rec-npc-set* 0 "1: an instruction of the block set npc natively")
(declaim (type u8 *rec-no-sync*))
(defparameter *rec-no-sync* 0
  "1: the next interpreter call's npc and nnpc are already the guest's (a
   delay slot after its branch, which set them): no rec-npc-sync")
(defparameter *rec-insn-pc* 0 "the guest address of the instruction being translated")

(defmacro rec-npc-sync (pc)
  "for a guest with delay slots (the register map's :npc-step, the bytes
   of an instruction): npc and nnpc follow PC as the guest's step leaves
   them after an instruction that does not branch, both PC + the step (its
   end moves nnpc to npc and leaves nnpc: core's STEP-END; the next step's
   begin sets nnpc again), cut to *rec-pc-mask*; nothing for another"
  (let ((k (regmap-value :npc-step 0)))
    (unless (= k 0)
      `(progn (rec-store-pc (rec-npc-off) (logand (+ ,pc ,k) *rec-pc-mask*))
              (rec-store-pc (rec-nnpc-off) (logand (+ ,pc ,k) *rec-pc-mask*))))))

;; A guest's glue may follow some fields of one state slot through a block (*REC-TRACK-OFF*, *REC-TRACK-MASK*:
;; AArch32's CPSR, its flags): each instruction's count notes the fields it writes and whether it reads the slot
;; (gen.lisp, for the slots of *REC-NOTE-SLOTS*), and the glue gives the instruction it counts and emits the
;; fields no later instruction of the block reads before one writes them (*REC-DEAD-FIELDS*): their commits are
;; left out, and a variant made under the contract that they are dead (gen.lisp's GEN-GUARD) may be chosen.
(declaim (type u32 *rec-track-off* *rec-track-mask* *rec-noted-writes* *rec-dead-fields*) (type u8 *rec-noted-read*)
         (type u64 *rec-field-commits* *rec-field-dead* *rec-contract-natives*))
(defparameter *rec-track-off* #xFFFFFFFF "the offset of the slot a guest's glue follows, #xFFFFFFFF: none")
(defparameter *rec-track-mask* 0 "the bits of that slot it follows")
(defparameter *rec-noted-writes* 0 "the followed bits of that slot the instruction counted last writes as fields")
(defparameter *rec-noted-read* 0 "1: the instruction counted last reads that slot")
(defparameter *rec-dead-fields* 0 "the followed bits of that slot dead after the instruction counted or emitted")
(defparameter *rec-field-commits* 0 "fields of that slot committed, in the blocks translated")
(defparameter *rec-field-dead* 0 "fields of that slot whose commit was left out")
(defparameter *rec-contract-natives* 0 "instructions emitted by a variant made under a contract (dead fields)")

(defun rec-note-field-write (off mask)
  (declare (type u32 off mask))
  (when (= off *rec-track-off*) (setq *rec-noted-writes* (logior *rec-noted-writes* (logand mask *rec-track-mask*))))
  nil)

(defun rec-field-dead-p (off mask)
  "is the field MASK of the slot at OFF one whose commit the instruction being emitted leaves out?"
  (declare (type u32 off mask))
  (and (= off *rec-track-off*) (= (logand mask (lognot *rec-dead-fields*)) 0)))

(defun rec-note-slot-read (off)
  (declare (type u32 off))
  (when (= off *rec-track-off*) (setq *rec-noted-read* 1))
  nil)

;;; ---- guest registers in host registers ----------------------------------------------------------

(declaim (type u32 *rec-tfree*))
(defparameter *rec-tfree* 0 "a bit per scratch register (by its index in *rec-scratch*) that is free")

(declaim (type u8 *rec-reserved*) (type (simple-array u8 (2)) *rec-kept* *rec-loaded*))
(defparameter *rec-reserved* 0
  "scratch registers (a bit per index in *rec-scratch*) that a guest's glue
   holds across an emitter's start (rec-keep, a loaded value)")
(defparameter *rec-kept* (make-array 2 :element-type '(unsigned-byte 8) :initial-element 0)
  "the registers of a plan's (:keep n) results")
(defparameter *rec-loaded* (make-array 2 :element-type '(unsigned-byte 8) :initial-element 0)
  "the registers a guest's glue loaded a value into: what a plan reads as
   (:reg +loaded-reg+), its low half, and (:reg +loaded-high-reg+), its high half")

(declaim (type u32 *rec-pinned* *rec-vpinned*))
(defparameter *rec-pinned* 0
  "a bit per general register (by its number) holding a value later forms of the instruction read again")
(defparameter *rec-vpinned* 0 "the same for the XMM registers (vec.lisp)")

(declaim (type u32 *rec-alias-scratch*))
(defparameter *rec-alias-scratch* 0
  "the scratch registers (a bit per index in *rec-scratch*) this block holds guest registers in: a
   register the map gives both roles (regmap.lisp) is a temporary or an alias block by block
   (rec-choose-hot)")

(declaim (type u64 *rec-call-hook*)
         (type u64 *rec-insn-word*)
         (type u8 *rec-call-hook-on* *rec-call-result* *rec-insn-bytes* *rec-stack-check*))
(defparameter *rec-call-hook* 0
  "host entry (cpu insn) called right before a native defcall, or 0 for none")
(defparameter *rec-call-hook-on* 0 "1: emit the *REC-CALL-HOOK* call before a native defcall")
(defparameter *rec-stack-check* 0
  "1: a block tests, before each call into C, that the stack is as aligned as the host's ABI wants at a call
   (cdecl's 16 bytes on IA-32, which a compiler's aligned SSE spills rely on) and stops at a breakpoint where
   it is not (emitx86.lisp, rec-i386-call-check). The rec tests turn it on (r3kdiff.lisp, vrdiff.lisp); a kit
   leaves it off, its blocks without the test")
(defparameter *rec-insn-word* 0 "the word of the guest instruction being translated")
(defparameter *rec-call-result* +no-reg+ "scratch register holding the latest native defcall result")
(defparameter *rec-insn-bytes* 4 "the guest instruction's byte size, for pre-call npc")

(defun rec-begin-insn ()
  (setq *rec-ntemp* 0 *rec-nvtemp* 0 *rec-tfree* (logand (- (ash 1 +rec-nscratch+) 1) (lognot *rec-reserved*)
                                          (lognot *rec-alias-scratch*))
        *rec-pinned* 0 *rec-vpinned* 0 *rec-call-result* +no-reg+)
  nil)

(defun rec-reserve (r)
  "scratch register R stays taken across the next emitter's start"
  (declare (type u8 r))
  (dotimes (i +rec-nscratch+)
    (when (= (aref *rec-scratch* i) r)
      (setq *rec-reserved* (logior *rec-reserved* (ash 1 i))
            *rec-tfree* (logand *rec-tfree* (lognot (ash 1 i))))))
  nil)

(defun rec-keep (n r)
  "a plan's (:keep N) result in R: kept in a temporary (copied when R is an
   alias), reserved for the glue"
  (declare (type u8 n r))
  (let ((k r))
    (declare (type u8 k))
    (unless (rec-temp-p r)
      (setq k (rec-temp))
      (rec-mov k r))
    (setf (aref *rec-kept* n) k)
    (rec-reserve k))
  nil)

(defun rec-pin (r)
  "register R holds a subplan's value that another form of the instruction
   reads again (gen.lisp computes a repeated subplan once): until REC-UNPIN
   no form may take it as its result and its temporary is not freed"
  (declare (type u8 r))
  (when (< r 32) (setq *rec-pinned* (logior *rec-pinned* (ash 1 r))))
  nil)

(defun rec-unpin (r)
  "the next form is the last of the instruction to read R"
  (declare (type u8 r))
  (when (< r 32) (setq *rec-pinned* (logand *rec-pinned* (lognot (ash 1 r)))))
  nil)

(defun rec-pinned-p (r)
  (declare (type u8 r))
  (and (< r 32) (logbitp r *rec-pinned*)))

(defun rec-scratch-exhausted (kind)
  "say that the instruction being translated holds more registers of KIND (0 general, 1 XMM) at once than
   the map's scratch, which gen.lisp's count of its plans keeps it within, and stop the run (an index past
   *rec-scratch*'s end: lowered code has no other error), rather than reuse a register still held"
  (declare (type u8 kind))
  (host-write-string "rec: the instruction at ")
  (host-write-hex *rec-insn-pc* 16)
  (host-write-string " holds more registers at once than the map's ")
  (host-write-udec (if (= kind 1) +rec-nvscratch+ +rec-nscratch+))
  (host-write-string (if (= kind 1) " scratch XMM" " general scratch registers"))
  (host-newline)
  (setf (aref *rec-scratch* (+ +rec-nscratch+ kind)) 0)
  nil)

(defun rec-temp ()
  "a scratch register for the current guest instruction: the free one
   first in *rec-scratch*. A plan's temporaries are freed by the form that
   reads them (rec-temp-free), so an instruction never takes more than the
   most it holds at once (gen.lisp's plan-temps), counted from the first"
  (let ((i 0))
    (declare (type u8 i))
    (loop (when (or (logbitp i *rec-tfree*) (>= i +rec-nscratch+)) (return)) (setq i (+ i 1)))
    (when (>= i +rec-nscratch+) (rec-scratch-exhausted 0))
    (setq *rec-tfree* (logand *rec-tfree* (lognot (ash 1 i))))
    (when (>= i *rec-ntemp*) (setq *rec-ntemp* (+ i 1)))
    (aref *rec-scratch* i)))

(defun rec-temp-free (r keep)
  "register R, read by a form whose result is KEEP, holds nothing now: a
   temporary is free again (an alias or the result itself stays)"
  (declare (type u8 r keep))
  (when (and (/= r keep) (rec-temp-p r) (not (rec-pinned-p r)))
    (dotimes (i +rec-nscratch+)
      (when (= (aref *rec-scratch* i) r)
        (setq *rec-tfree* (logior *rec-tfree* (ash 1 i))))))
  nil)

(defun rec-taken-p (r)
  "does the current guest instruction hold scratch register R as a temporary?"
  (declare (type u8 r))
  (let ((taken 0))
    (declare (type u8 taken))
    (dotimes (i +rec-nscratch+)
      (when (and (= (aref *rec-scratch* i) r) (not (logbitp i *rec-tfree*)))
        (setq taken 1)))
    (= taken 1)))

(defun rec-temp-avoiding (x y)
  "a scratch register other than X and Y for the current guest instruction,
   as REC-TEMP takes one (the plan counts the two it passes over: gen.lisp's
   plan-temps)"
  (declare (type u8 x y))
  (let ((i 0))
    (declare (type u8 i))
    (loop (when (or (>= i +rec-nscratch+)
                    (and (logbitp i *rec-tfree*) (/= (aref *rec-scratch* i) x) (/= (aref *rec-scratch* i) y)))
            (return))
          (setq i (+ i 1)))
    (when (>= i +rec-nscratch+) (rec-scratch-exhausted 0))
    (setq *rec-tfree* (logand *rec-tfree* (lognot (ash 1 i))))
    (when (>= i *rec-ntemp*) (setq *rec-ntemp* (+ i 1)))
    (aref *rec-scratch* i)))

(defun rec-temp-p (r)
  (declare (type u8 r))
  (and (< r 16) (logbitp r +rec-scratch-mask+) (not (rec-alias-scratch-p r))))

(defun rec-alias-scratch-p (r)
  "is R a scratch register this block holds a guest register in?"
  (declare (type u8 r))
  (let ((a nil))
    (dotimes (i +rec-nscratch+)
      (when (and (= (aref *rec-scratch* i) r) (logbitp i *rec-alias-scratch*)) (setq a t)))
    a))

(declaim (type u8 *rec-counting*))
(defparameter *rec-counting* 1
  "0 while a glue asks an emitter only whether an instruction is native and what it notes (a32x86.lisp's
   liveness), counting none of its registers")

(defun rec-count (g)
  "count a use of guest GPR G (the translator's first pass; none for one no
   host register may hold, a loaded value's among them)"
  (declare (type u16 g))
  (when (and (= *rec-counting* 1) (< g *rec-gprs-held*) (< (aref *rec-uses* g) 255))
    (setf (aref *rec-uses* g) (+ (aref *rec-uses* g) 1)))
  nil)

(defun rec-need-temps (n)
  "an instruction of the block may take N scratch registers (the first pass)"
  (declare (type u8 n))
  (when (and (= *rec-counting* 1) (> n *rec-temps-max*)) (setq *rec-temps-max* (min n +rec-nscratch+)))
  nil)

(defun rec-gpr-in (g)
  "a host register holding guest GPR G: its alias, or a temporary loaded from the state"
  (declare (type u16 g))
  (if (>= g +loaded-reg+)
      ;; a loaded value (rec-loaded)
      (aref *rec-loaded* (if (< g +loaded-high-reg+) 0 1))
      (let ((a (aref *rec-alias* g)))
        (if (/= a +no-reg+)
            a
            (let ((r (rec-temp)))
              (rec-load-gpr r g)
              r)))))

(defun rec-const-in (v)
  "a temporary holding the constant V"
  (declare (type u64 v))
  (let ((r (rec-temp)))
    (rec-mov-imm r v)
    r))


(defun rec-gpr-want (g)
  "where the result for guest GPR G is best computed: its alias, or +no-reg+"
  (declare (type u16 g))
  (aref *rec-alias* g))

(defun rec-dest (want rwin o1 o2)
  "the register a form writes its result to. WANT: the preferred one
   (+no-reg+: any); RWIN: the register of the input the form reads as its
   destination (two-address forms; +no-reg+ for a form that only writes it);
   O1, O2: its other register inputs. A two-address form gets its first
   input copied into the result first, so the result may not be another
   input's register"
  (declare (type u8 want rwin o1 o2))
  (let ((r (cond ((and (/= want +no-reg+)
                       (or (= rwin +no-reg+) (= rwin want) (and (/= o1 want) (/= o2 want))))
                  want)
                 ((and (/= rwin +no-reg+) (rec-temp-p rwin) (not (rec-pinned-p rwin)) (/= rwin o1) (/= rwin o2)) rwin)
                 (t (rec-temp)))))
    (when (/= rwin +no-reg+) (rec-mov r rwin))
    r))

(defun rec-gpr-out (g r)
  "guest GPR G = host register R"
  (declare (type u16 g) (type u8 r))
  (let ((a (aref *rec-alias* g)))
    (if (/= a +no-reg+)
        (progn (rec-mov a r)
               (setq *rec-dirty* (logior *rec-dirty* (ash 1 (rec-alias-slot a)))))
        (rec-store-gpr g r))
    nil))

(defun rec-alias-slot (r)
  "alias register R's place in *rec-alias-regs*: its bit in *rec-dirty*, which a guest of more than 64 GPRs
   (the C bitcode's 256) could not give each of them"
  (declare (type u8 r))
  (let ((k 0))
    (declare (type u8 k))
    (dotimes (i *rec-nalias*) (when (= (aref *rec-alias-regs* i) r) (setq k i)))
    k))

;;; ---- hot registers ---------------------------------------------------------------------------------

(defun rec-saved-reg-p (r)
  "is host register R callee-saved across C calls (*rec-saved*)?"
  (declare (type u8 r))
  (dotimes (i (length *rec-saved*) nil)
    (when (= (aref *rec-saved* i) r) (return t))))

(defun rec-stage-want ()
  "destination host register for a staged delayed load, or +no-reg+ when spilled"
  (if (/= *rec-stage-reg* +no-reg+) *rec-stage-reg* +no-reg+))

(defun rec-choose-hot ()
  "give the most used guest GPRs (two uses at least) and any block-staged
   delayed load value the alias registers. A register the map gives both
   roles (an alias and a scratch one, regmap.lisp) is the block's temporary
   when its instructions need that many at once (the first pass's
   *rec-temps-max*: rec-temp takes the scratch registers in order), else an
   alias. A block of an ahead-of-time function's frame takes the function's
   (*rec-aot-plan*)"
  (dotimes (g *rec-gprs-held*) (setf (aref *rec-alias* g) +no-reg+))
  (setq *rec-alias-scratch* 0 *rec-stage-reg* +no-reg+ *rec-stage-spill* 0 *rec-stage-off* 0)
  (when (= *rec-aot-frame* 1)
    (dotimes (k *rec-nalias*)
      (let ((g (aref *rec-aot-plan* k)))
        (when (< g *rec-gprs-held*)
          (setf (aref *rec-alias* g) (aref *rec-alias-regs* k)))))
    (when (> *rec-stage-uses* 0) (setq *rec-stage-spill* 1))
    (rec-choose-vhot)
    (return-from rec-choose-hot nil))
  (let ((stage-left (> *rec-stage-uses* 0)))
    (dotimes (k *rec-nalias*)
      (let ((r (aref *rec-alias-regs* k)) (idx +rec-nscratch+))
        (dotimes (i +rec-nscratch+) (when (= (aref *rec-scratch* i) r) (setq idx i)))
        ;; a scratch register the block's instructions take is no alias here
        (when (or (= idx +rec-nscratch+) (>= idx *rec-temps-max*))
          (let ((best *rec-gprs-held*) (most 1))
            (dotimes (g *rec-gprs-held*)
              (when (and (> (aref *rec-uses* g) most) (= (aref *rec-alias* g) +no-reg+))
                (setq best g most (aref *rec-uses* g))))
            (cond ((and stage-left (rec-saved-reg-p r)
                        (not (and (< r 32) (logbitp r *rec-held-host*)))
                        (>= *rec-stage-uses* most))
                   (setq *rec-stage-reg* r stage-left nil)
                   (when (< idx +rec-nscratch+)
                     (setq *rec-alias-scratch* (logior *rec-alias-scratch* (ash 1 idx)))))
                  ((< best *rec-gprs-held*)
                   (setf (aref *rec-alias* best) r)
                   (when (< idx +rec-nscratch+)
                     (setq *rec-alias-scratch* (logior *rec-alias-scratch* (ash 1 idx))))))))))
    (when stage-left (setq *rec-stage-spill* 1)))
  (rec-choose-vhot)
  nil)

(defun rec-load-hot ()
  (dotimes (g *rec-gprs-held*)
    (when (/= (aref *rec-alias* g) +no-reg+)
      (rec-load-gpr (aref *rec-alias* g) g)))
  (rec-vload-hot)
  nil)

(defun rec-load-hot-entry ()
  (dotimes (g *rec-gprs-held*)
    (when (/= (aref *rec-alias* g) +no-reg+)
      (rec-load-gpr (aref *rec-alias* g) g)))
  (rec-vload-entry)
  nil)

(defun rec-flush-dirty ()
  "store the aliases whose guest register was written"
  (dotimes (g *rec-gprs-held*)
    (let ((a (aref *rec-alias* g)))
      (when (and (/= a +no-reg+) (logbitp (rec-alias-slot a) *rec-dirty*))
        (rec-store-gpr g a))))
  (setq *rec-dirty* 0)
  (rec-vflush-dirty)
  nil)

;;; ---- trampolines ---------------------------------------------------------------------------------------

(declaim (type u32 *rec-held-host*))
(defparameter *rec-held-host* 0
  "the host registers (a bit each) a guest's glue holds through the whole block being translated, outside the
   aliases and the scratch (the guest stack pointer's host address, mips.lisp): its trampolines save them")

(defmacro rec-base-mask ()
  "a bit for each host register every block holds from its entry: the context, and the membase where the map
   has one (a shared role, regmap.lisp)"
  (reduce #'logior (mapcar (lambda (r) (ash 1 r)) (append (regmap-numbers-opt :membase) (regmap-numbers :context)))
          :initial-value 0))

(defun rec-reg-used-p (r)
  "does the block use host register R: the context or the membase, which every block loads (on IA-32 the context
   is EBP, which cdecl's callee keeps), an alias given out, a scratch register within the most any of its
   instructions takes, or one its glue holds"
  (declare (type u8 r))
  (let ((used (and (< r 32) (or (logbitp r (rec-base-mask)) (logbitp r *rec-held-host*)))))
    (dotimes (g *rec-gprs-held*) (when (= (aref *rec-alias* g) r) (setq used t)))
    (when (= *rec-stage-reg* r) (setq used t))
    (dotimes (i *rec-temps-max*) (when (= (aref *rec-scratch* i) r) (setq used t)))
    used))

;; the ahead-of-time output's state (aot.lisp, rec-aot-note below)
(declaim (type u8 *rec-aot*) (type u32 *rec-aot-nrel*)
         (type (simple-array u32 (256)) *rec-aot-rel-pos*) (type (simple-array u64 (256)) *rec-aot-rel-addr*)
         (type (simple-array u8 (256)) *rec-aot-rel-kind*))
(defparameter *rec-aot* 0 "1: blocks go to the ahead-of-time object (aot.lisp)")
(defparameter *rec-aot-nrel* 0 "the entry addresses the block being written holds")
(defparameter *rec-aot-rel-pos* (make-array 256 :element-type '(unsigned-byte 32) :initial-element 0)
  "each one's place in *rec-code*")
(defparameter *rec-aot-rel-addr* (make-array 256 :element-type '(unsigned-byte 64) :initial-element 0)
  "the entry it is (its address in this program: aot.lisp names it)")
(defparameter *rec-aot-rel-kind* (make-array 256 :element-type '(unsigned-byte 8) :initial-element 0)
  "0 the interpreter's step for an instruction, 1 a call effect's entry (rec-emit-call)")

(defun rec-call-arg-reg (k a0 a1 a2 a3 a4)
  "the host register holding argument K (0..4) of REC-EMIT-CALL"
  (declare (type u8 k a0 a1 a2 a3 a4))
  (case k (0 a0) (1 a1) (2 a2) (3 a3) (t a4)))

(defun rec-call-result-in ()
  "a fresh temporary holding the result saved from the instruction's native call"
  (let ((r (rec-temp)))
    (rec-mov r *rec-call-result*)
    r))

(defun rec-call-result-free ()
  "release the temporary holding the native call's result, if any"
  (when (/= *rec-call-result* +no-reg+)
    (rec-temp-free *rec-call-result* +no-reg+)
    (setq *rec-call-result* +no-reg+))
  nil)

;;; ---- the block's bytes as a test sees them (tests/rec/bytes.lisp) ------------------------------------
;;; A host address in a block (a runtime entry, a link cell, a table of the run) differs from one run to the
;;; next. The host layer notes where it writes one, so that rec_bytes hashes each block's bytes without them
;;; and its golden file holds the emitters' choices alone. Both are empty in a kit: tests/rec/bytes.lisp
;;; defines them again.

(declaim (notinline rec-bytes-address rec-bytes-block))
(defun rec-bytes-address (n)
  "the N bytes before *rec-pos* hold a host address of this run"
  (declare (type u8 n) (ignore n))
  nil)

(defun rec-bytes-block (key)
  "the block in *rec-code* (*rec-pos* bytes), for guest KEY (its address, or its mode and address), is
   committed now"
  (declare (type u64 key) (ignore key))
  nil)

;;; ---- the ahead-of-time output (aot.lisp) --------------------------------------------------------------
;;; With *rec-aot* 1 a block's code goes to an object file instead of the code region (rec-commit-block):
;;; a runtime entry it calls is a call rel32 whose place the object's relocation fills (PLT32, which a
;;; position-independent binary takes), noted here with its place in *rec-code*.

(defun rec-aot-note (addr kind)
  "the 4 bytes before *rec-pos* are a call's rel32 to ADDR, of KIND (*rec-aot-rel-kind*)"
  (declare (type u64 addr) (type u8 kind))
  (if (>= *rec-aot-nrel* 256)
      (setq *rec-aot-nrel* 257)         ; aot.lisp refuses the block, saying so
      (progn (setf (aref *rec-aot-rel-pos* *rec-aot-nrel*) (- *rec-pos* 4)
                   (aref *rec-aot-rel-addr* *rec-aot-nrel*) addr
                   (aref *rec-aot-rel-kind* *rec-aot-nrel*) kind)
             (setq *rec-aot-nrel* (+ *rec-aot-nrel* 1))))
  nil)

;; the instructions an ahead-of-time block writes itself, instead of a plan or the interpreter (aot.lisp
;; redefines both: the C bitcode's hcall, a host function by SysV, and its atomics, which threads share):
;; none in a build without it
(declaim (notinline rec-aot-own-p rec-aot-own))
(defun rec-aot-own-p (insn)
  (declare (type u64 insn) (ignore insn))
  nil)

(defun rec-aot-own (pc i insn)
  (declare (type u64 pc insn) (type u32 i) (ignore pc i insn))
  nil)

;; A variant with trap conditions (isel's (:trap) write: the conditions under which the instruction raises
;; on what it reads, or'ed; docs/norm.md, topic 3) is the instruction's native code only where their value
;; is 0. Every value is computed first, with every alias stored before (REC-TRAP-BEGIN: nothing is
;; committed yet, so the state is exact); then the value is tested (REC-TRAP-CHECK), before the first store
;; and the commits, and where it is not 0 the interpreter runs the instruction instead and raises
;; (REC-TRAP-JOIN, the seeds' join).

(declaim (type u8 *rec-two-ways*))
(defparameter *rec-two-ways* 0
  "1: the variant an emitter's count pass chose has a way through the
   interpreter besides its native code (a trap condition); the translator
   clears it before the pass. A guest whose step reads state its native code
   keeps for itself (AArch32's ITSTATE) makes that state exact before such
   an instruction")

(defun rec-trap-begin ()
  "before a variant with trap conditions: every alias stored, as the
   interpreter's way needs the state"
  (rec-flush-dirty)
  nil)

(defun rec-trap-join (slow insn)
  "after the native code of a variant with trap conditions: the
   interpreter's way (SLOW, REC-TRAP-CHECK's jump, lands there), joined as
   a seed's is"
  (declare (type u32 slow) (type u64 insn))
  (rec-seed-join slow insn))


;;; Hosts with scalar registers and two free scratch registers can use the same state and block protocol.
;;; Expand it only in the host layer that requests it. ACCESS takes byte count, load flag, register and
;;; byte offset. It must preserve a store's source even if the offset needs a register.

(defun rec-slot-bytes (width)
  (declare (type u8 width))
  (cond ((> width 32) 8) ((> width 16) 4) ((> width 8) 2) (t 1)))

(defmacro define-rec-state (access narrow insert scratch other)
  `(progn
    (defun rec-load-gpr (r g)
      (declare (type u8 r) (type u16 g))
      (,access *rec-gpr-bytes* 1 r (rec-gpr-off g)))

    (defun rec-store-gpr (g r)
      (declare (type u8 r) (type u16 g))
      (,access *rec-gpr-bytes* 0 r (rec-gpr-off g)))

    (defun rec-state-in (off width)
      "a temporary loaded with the WIDTH-bit state slot at OFF, zero-extended (rec-state-in's sizes: a byte, a
       halfword, a word or a doubleword by WIDTH)"
      (declare (type u32 off) (type u8 width))
      (let ((r (rec-temp)))
        (,access (rec-slot-bytes width) 1 r off)
        r))

    (defun rec-state-out (off width r)
      "store the low WIDTH bits with zeros above them in the slot"
      (declare (type u32 off) (type u8 width r))
      (let ((store (rec-slot-bytes width)) (v r))
        (declare (type u8 store v))
        (when (< width (* 8 store))
          (,narrow ,scratch r width)
          (setq v ,scratch))
        (,access store 0 v off))
      (when (= off (rec-npc-off)) (setq *rec-npc-set* 1))
      nil)

    (defun rec-state-field-out (off pos width r bit)
      "insert the low WIDTH bits, unless the field is dead"
      (declare (type u32 off) (type u8 pos width r bit) (ignore bit))
      (let ((mask (wrap 32 (ash (- (ash 1 width) 1) pos))))
        (declare (type u64 mask))
        (if (rec-field-dead-p off (wrap 32 mask))
            (setq *rec-field-dead* (+ *rec-field-dead* 1))
            (progn
              (when (= off *rec-track-off*) (setq *rec-field-commits* (+ *rec-field-commits* 1)))
              (,access 4 1 ,other off)
              (,insert ,other r pos width)
              (,access 4 0 ,other off))))
      nil)

    (defun rec-store-u64 (off v)
      "[context + OFF] = V, through the scratch register"
      (declare (type u32 off) (type u64 v))
      (rec-mov-imm ,scratch v)
      (,access 8 0 ,scratch off))

    (defun rec-store-pc (off v)
      "the guest's pc or npc at [context + OFF] = V, at its width"
      (declare (type u32 off) (type u64 v))
      (if (= *rec-pc-bytes* 8)
          (rec-store-u64 off v)
          (progn (rec-mov-imm ,other (wrap 32 v)) (,access 4 0 ,other off))))

    (defun rec-copy-npc-to-pc ()
      "pc = npc in the state (after a native branch, or a call that left the block)"
      (,access *rec-pc-bytes* 1 ,other (rec-npc-off))
      (,access *rec-pc-bytes* 0 ,other (rec-pc-off)))))

(defmacro define-rec-block-exit (result skip)
  `(progn
    ;; an ahead-of-time block's end, its pc stored (and after a native branch in the register rec-copy-npc-to-pc
    ;; loads it into): the host's part of aot.lisp (aota64.lisp) redefines it; here, a return. Every host that
    ;; takes this exit has it; x86-64's and IA-32's rec-emit-end and default are emitx86.lisp's
    (declaim (notinline rec-aot-end))
    (defun rec-aot-end (pc n)
      (declare (type u64 pc) (type u32 n) (ignore pc))
      (rec-mov-imm ,result n)
      (rec-emit-epilogue)
      nil)

    (defun rec-emit-end (pc n done &optional (cost n))
      "the block's normal end: store what was written, pc = npc = PC, N run; after a native branch (it set npc),
       pc = npc; DONE true: the guest's glue wrote the pc. A linked block takes COST from its run's budget
       (rec-emit-link). An ahead-of-time block goes straight on to the block its next pc names (rec-aot-end,
       aot.lisp's host part); in a function's frame the aliases stay for its own blocks, and an instruction the
       object writes itself may have ended the block with its own jumps (*rec-aot-ended*)"
      (declare (type u64 pc) (type u32 n cost))
      (when (= *rec-aot-ended* 1)
        (rec-space-flush-cold)
        (rec-pool-flush)
        (return-from rec-emit-end nil))
      (unless (= *rec-aot-frame* 1)
        (rec-flush-dirty))
      (cond (done nil)
            ((and (= *rec-npc-set* 0) (rec-aot-frame-pc-p pc)) nil)
            ((= *rec-npc-set* 1) (rec-copy-npc-to-pc))
            (t (rec-store-pc (rec-pc-off) pc)
               (rec-store-pc (rec-npc-off) pc)
               (rec-npc-sync pc)))
      (cond ((= *rec-chain* 1) (rec-emit-link n cost))
            ((= *rec-aot* 1) (rec-aot-end pc n))
            (t (rec-mov-imm ,result n)
               (rec-emit-epilogue)))
      (rec-space-flush-cold)
      (rec-pool-flush)
      nil)

    (defun rec-seed-join (slow insn)
      "after a seeded variant's native code: a branch past the interpreter's way, that way (SLOW lands there),
       and the two joined"
      (declare (type u32 slow) (type u64 insn))
      (rec-flush-dirty)
      (rec-fast-land)
      (,skip)
      (let ((done *rec-pos*))
        (declare (type u32 done))
        (rec-patch-rel32 slow)
        (rec-emit-fallback *rec-insn-pc* *rec-insn-index* insn)
        (rec-patch-rel32 done))
      nil)))

(defmacro define-rec-scalar-calls (arg0 arg1 arg2 result save restore continue-if-false continue-if-clear)
  `(progn
    (defun rec-insn-arg (insn)
      "the guest instruction word in the second argument register"
      (declare (type u64 insn))
      (rec-mov-imm ,arg1 (if (= *rec-insn-bytes* 8) insn (ldb (byte 32 0) insn))))

    (defun rec-exit-with (n)
      "return the number of instructions run"
      (declare (type u32 n))
      (rec-mov-imm ,result n)
      (rec-emit-jmp *rec-exit*))

    (defun rec-emit-fallback (pc i insn &optional (step (rec-step-address (ldb (byte 32 0) insn))))
      "guest instruction I of the block (at PC, the word INSN) through the interpreter: the state made exact,
       the guest's step entry for INSN (at STEP) called with the state and the word (and with *rec-step-pos*
       the instructions run before it); a nonzero C bool leaves the block with I + 1 run. Context and membase are
       callee-saved: they survive the call"
      (declare (type u64 pc step insn) (type u32 i))
      ;; an instruction an ahead-of-time object writes itself (aot.lisp): its own code instead
      (when (and (= *rec-aot* 1) (rec-aot-own-p insn))
        (return-from rec-emit-fallback (rec-aot-own pc i insn)))
      (rec-pre-fallback)
      (rec-flush-dirty)
      (rec-store-pc (rec-pc-off) pc)
      (if (= *rec-no-sync* 1)
          (setq *rec-no-sync* 0)
          (rec-npc-sync pc))
      (rec-mov ,arg0 (rec-reg :context))
      (rec-insn-arg insn)
      (when (= *rec-step-pos* 1) (rec-mov-imm ,arg2 i))
      (rec-emit-entry-call step 0)
      (let ((cont (,continue-if-false)))
        (declare (type u32 cont))
        (rec-exit-with (+ i 1))
        (rec-patch-rel32 cont))
      ;; the instruction may have written any guest register
      (rec-load-hot)
      nil)

    (defun rec-emit-call (addr has-ret exit-off exit-mask nargs a0 a1 a2 a3 a4)
      "save arguments across the hook, call the entry and reload the aliases"
      (declare (type u64 addr) (type u32 exit-off exit-mask) (type u8 has-ret nargs a0 a1 a2 a3 a4))
      (rec-flush-dirty)
      (,save nargs a0 a1 a2 a3 a4)
      (rec-store-pc (rec-pc-off) *rec-insn-pc*)
      (rec-store-pc (rec-npc-off) (wrap 64 (+ *rec-insn-pc* *rec-insn-bytes*)))
      (when (/= *rec-call-hook-on* 0)
        (rec-mov ,arg0 (rec-reg :context))
        (rec-insn-arg *rec-insn-word*)
        (rec-emit-entry-call *rec-call-hook* 1))
      (,restore nargs)
      (rec-mov ,arg0 (rec-reg :context))
      (rec-emit-entry-call addr 1)
      (dotimes (k nargs)
        (rec-temp-free (rec-call-arg-reg k a0 a1 a2 a3 a4) +no-reg+))
      (when (= has-ret 1)
        (let ((res (rec-temp)))
          (declare (type u8 res))
          (rec-mov res ,result)
          (setq *rec-call-result* res)))
      (when (/= exit-mask 0)
        (let ((cont (,continue-if-clear exit-off exit-mask)))
          (declare (type u32 cont))
          (rec-copy-npc-to-pc)
          (rec-exit-with (+ *rec-insn-index* 1))
          (rec-patch-rel32 cont)))
      (rec-load-hot)
      nil)))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun rec-field-key (f)
    (intern (symbol-name f) :keyword))

  (defun rec-form-word (encoder insn tile dest rd vals)
    "the encoder form (as code) of a form tile with its result register RD and its operands VALS (code), in the
     order of the tile's params"
    (let* ((fields (getf tile :fields))
           (by-field (loop for f in fields for v in vals collect (cons f v)))
           (args nil))
      ;; the tied first operand is the result register
      (loop for (f . v) in by-field
            unless (string= (symbol-name f) (symbol-name dest))
              do (unless (find (symbol-name f) (getf tile :exprs) :key (lambda (e) (symbol-name (car e))) :test #'string=)
                   ;; a field the tile names that the encoding has (a pseudo immediate, ROL's k, has none)
                   (when (find (symbol-name f) (insn-fields insn)
                               :key (lambda (x) (symbol-name (first x))) :test #'string=)
                     (setq args (list* v (rec-field-key f) args)))))
      ;; the fields that repeat the first of :same
      (let ((same (getf tile :same)))
        (dolist (f (rest same))
          (setq args (list* (cdr (assoc (first same) by-field)) (rec-field-key f) args))))
      ;; the fields computed from the immediates
      (dolist (e (getf tile :exprs))
        (setq args (list* (sublis by-field (cdr e)) (rec-field-key (car e)) args)))
      ;; the fixed fields
      (loop for (f . v) in (getf tile :fixed)
            do (setq args (list* v (rec-field-key f) args)))
      (let ((word `(,encoder ,(getf tile :insn) ,dest ,rd ,@(reverse args))))
        (if (getf tile :bits)
            `(logior (logand ,word ,(logandc2 #xFFFFFFFF (loop for (b . v) in (getf tile :bits) sum (ash 1 b))))
                     ,(loop for (b . v) in (getf tile :bits) sum (ash v b)))
            word))))

  (defun rec-scalar-leaf (x kind)
    "the form and its type for a scalar plan leaf"
    (when (eq kind :v128) (error "no vector register for ~S" x))
    (values
     (case (and (consp x) (car x))
       (:reg `(rec-gpr-in ,(second x)))
       (:word `(rec-word-in ,(second x)))
       (:fpr `(rec-state-in (rec-fpr-off ,(second x)) 64))
       (:slot `(rec-state-in (rec-state-off ,(second x)) (rec-state-width ,(second x))))
       (:rf (unless (cddr x) (error "missing register index in ~S" x))
            `(rec-state-in (rec-file-off ,(second x) ,(third x)) (rec-file-width ,(second x))))
       (:call-result '(rec-call-result-in))
       (t (when (and (consp x) (keywordp (car x))) (error "no scalar emitter for ~S" x))
          (unless (eq kind :i64) (return-from rec-scalar-leaf (values `(wrap 64 ,x) 'u64)))
          `(rec-const-in (wrap 64 ,x))))
     'u8)))

(defmacro define-rec-scalar-host ()
  '(progn
    (eval-when (:compile-toplevel :load-toplevel :execute)
      (defconstant +rec-nvscratch+ 0 "the vector scratch registers (none)")
      (defconstant +rec-nvalias-extra+ 0 "the extra vector aliases (none)")
      (defconstant +rec-pool-insn+ 0 "the 128-bit constants one instruction's plans may read (none)")
      (defconstant +rec-pool-insn-loads+ 0 "their reads (none)")
      (defconstant +rec-pool-max+ 512 "the pool's room: a block never fills an empty pool"))

    (declaim (type u32 *rec-npool* *rec-nfix* *rec-insn-index*))
    (defparameter *rec-npool* 0 "the block's 128-bit constants (none)")
    (defparameter *rec-nfix* 0 "their reads (none)")
    (defparameter *rec-insn-index* 0 "which instruction of its block is being translated (the translator sets it)")

    (defun rec-vbegin-block () nil)
    (defun rec-need-vtemps (n) (declare (type u8 n) (ignore n)) nil)
    (defun rec-vcount (g) (declare (type u16 g) (ignore g)) nil)
    (defun rec-vread (g) (declare (type u16 g) (ignore g)) nil)
    (defun rec-vwrite (g) (declare (type u16 g) (ignore g)) nil)
    (defun rec-choose-vhot () nil)
    (defun rec-vload-hot () nil)
    (defun rec-vload-entry () nil)
    (defun rec-vflush-dirty () nil)
    (defun rec-pool-flush () nil)))
