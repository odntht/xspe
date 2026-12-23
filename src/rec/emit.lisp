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
         ;; and one more, guest memory's base where an object ahead of time has it at 0 (*rec-mem-flat*)
         (aliases (+ 1 (max 1 (reduce #'max (mapcar (lambda (x) (length (getf x :aliases))) cs)))))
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
       (define-tls *rec-alias* *rec-uses* *rec-alias-regs*
                   *rec-nalias* *rec-gprs* *rec-gpr-count* *rec-gprs-held*
                   *rec-vgprs* *rec-gpr-bytes* *rec-gpr-stride*
                   *rec-gpr-base* *rec-fpr-base* *rec-spill-base*
                   *rec-pc-at* *rec-npc-at* *rec-pc-bytes* *rec-pc-mask*)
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

(declaim (type (simple-array (unsigned-byte 8) (131072)) *rec-code*)
         (type u32 *rec-pos* *rec-exit*)
         (type u64 *rec-dirty*)
         (type u8 *rec-ntemp* *rec-nvtemp*))

(define-tls *rec-code* *rec-pos* *rec-exit* *rec-dirty* *rec-ntemp* *rec-nvtemp*
            *rec-aot-frame* *rec-aot-internal* *rec-aot-save-k*
            *rec-aot-stub-slowret* *rec-aot-stub-farjump* *rec-aot-stub-indjump* *rec-aot-stub-limit*
            *rec-aot-stub-indmiss* *rec-aot-stub-epilogue*
            *rec-aot-plan* *rec-aot-inner* *rec-aot-ended*
            *rec-aot-extra-n* *rec-aot-extra-suspended* *rec-aot-fused* *rec-aot-in-frame-store*
            *rec-aot-block-n* *rec-aot-extra-reg* *rec-aot-extra-idx* *rec-aot-extra-gpr*
            *rec-temps-max* *rec-push* *rec-npush*
            *rec-chain* *rec-link-ways* *rec-cell-now* *rec-space-cold-on* *rec-scold-n*
            *rec-chain-guard* *rec-link-ctx-off* *rec-guard-jump* *rec-guard-own* *rec-cell-imm* *rec-dv-cell-imm*
            *rec-link-known* *rec-link-probe* *rec-probe-room* *rec-probe-stub* *rec-lcode-probe-stub*
            *rec-exit-varies* *rec-exit-probes* *rec-cell-per-inst* *rec-step-pos*
            *rec-exit-ntargets* *rec-exit-target0* *rec-exit-target1*
            *rec-native-before* *rec-prefix-exit* *rec-prefix-n*
            *rec-writes-npc* *rec-npc-set* *rec-no-sync* *rec-insn-pc* *rec-pc-exact*
            *rec-track-off* *rec-track-mask* *rec-noted-writes* *rec-noted-read* *rec-dead-fields*
            *rec-tfree* *rec-reserved* *rec-kept* *rec-loaded* *rec-pinned* *rec-vpinned*
            *rec-alias-scratch* *rec-call-hook* *rec-call-hook-on* *rec-insn-word*
            *rec-call-result* *rec-insn-bytes* *rec-counting* *rec-wide* *rec-held-host*
            *rec-aot-nrel* *rec-aot-rel-pos* *rec-aot-rel-addr* *rec-aot-rel-kind* *rec-aot-ipos*
            *rec-two-ways*
            *rec-blk-n* *rec-blk-entry* *rec-blk-mask* *rec-blk-hook*
            *rec-comp-native* *rec-comp-fallback* *rec-blk-need-cell* *rec-blk-devirt* *rec-blk-idiom*
            *rec-blk-known* *rec-blk-exit-n* *rec-blk-exit-t0* *rec-blk-exit-t1*)

(defparameter *rec-code* (make-array 131072 :element-type '(unsigned-byte 8) :initial-element 0)
  "the block being written (+CODE-BLOCK-MAX+ bytes)")
(declaim (type u32 *rec-code-limit*))
(defparameter *rec-code-limit* 65536
  "the bytes of *rec-code* a block may take (half of it; the VU's takes all, +VU-REC-CODE-LIMIT+; a test sets less): a translator ends a block before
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
(declaim (type u8 *rec-aot-frame* *rec-aot-internal*)
         (type u32 *rec-aot-inner* *rec-aot-save-k*
                   *rec-aot-stub-slowret* *rec-aot-stub-farjump* *rec-aot-stub-indjump* *rec-aot-stub-limit*
                   *rec-aot-stub-indmiss* *rec-aot-stub-epilogue*)
         (type (simple-array u16 (16)) *rec-aot-plan*))
(defparameter *rec-aot-frame* 0
  "1: the block is one of an ahead-of-time function's frame: its aliases the function's, its pushes all the
   callee-saved registers, its other blocks jumping in past its prologue (aot.lisp)")
(defparameter *rec-aot-internal* 0
  "1: an ahead-of-time internal-only block inside a function's frame: emits no host prologue or alias loads")
(defparameter *rec-aot-save-k* 0
  "bytes of an ahead-of-time external entry before its alias loads: the host's callee-saved frame prologue, or on
   a host with native calls what only a caller that does not know the function needs (aot.lisp)")
(defparameter *rec-aot-stub-slowret* 0 "offset in cold stub buffer of shared slow-return unwind+lookup stub")
(defparameter *rec-aot-stub-farjump* 0 "offset in cold stub buffer of the same for a jump that is no return")
(defparameter *rec-aot-stub-indjump* 0 "offset in cold stub buffer of shared indirect-jump lookup stub")
(defparameter *rec-aot-stub-limit* 0 "offset in cold stub buffer of a call's way past the native stack's limit")
(defparameter *rec-aot-stub-indmiss* 0 "offset in cold stub buffer of shared indirect-miss exit stub")
(defparameter *rec-aot-stub-epilogue* 0 "offset in cold stub buffer of shared block epilogue stub")
(defparameter *rec-aot-plan* (make-array 16 :element-type '(unsigned-byte 16) :initial-element 65535)
  "the frame's guest GPR of each alias register (*rec-alias-regs*' order), 65535 none")
(defparameter *rec-aot-inner* 0 "where the block's prologue ends: its entry from its frame's blocks")
(declaim (type u8 *rec-aot-ended*))
(defparameter *rec-aot-ended* 0
  "1: an instruction the object writes itself (aot.lisp, rec-aot-own) ended the block with its own jumps")
(declaim (type u8 *rec-aot-extra-n* *rec-aot-extra-suspended* *rec-aot-fused* *rec-aot-in-frame-store*)
         (type u32 *rec-aot-block-n*)
         (type (simple-array u8 (8)) *rec-aot-extra-reg* *rec-aot-extra-idx*)
         (type (simple-array u16 (8)) *rec-aot-extra-gpr*))
(defparameter *rec-aot-extra-n* 0
  "extra function-frame GPR aliases borrowed from the tail of *rec-scratch* (0 outside AOT frames)")
(defparameter *rec-aot-extra-suspended* 0
  "1 while extra GPR aliases are temporarily spilled to context for a high-temp instruction")
(defparameter *rec-aot-fused* 0
  "extra instructions consumed by rec-aot-own in this step (1 for cmp+br, 2 for li+cmp+br)")
(defparameter *rec-aot-in-frame-store* 0
  "1 while aot-frame-store is flushing selective live aliases (avoids redundant full FP flush in rec-flush-dirty)")
(defparameter *rec-aot-block-n* 0
  "instruction count of the current AOT block in pass 2 (for safe intra-block lookahead/fusion)")
(defparameter *rec-aot-extra-reg* (make-array 8 :element-type '(unsigned-byte 8) :initial-element 255)
  "extra AOT alias slot -> host GPR number")
(defparameter *rec-aot-extra-idx* (make-array 8 :element-type '(unsigned-byte 8) :initial-element 255)
  "extra AOT alias slot -> index in *rec-scratch*")
(defparameter *rec-aot-extra-gpr* (make-array 8 :element-type '(unsigned-byte 16) :initial-element 65535)
  "extra AOT alias slot -> guest GPR number, 65535 none")
(declaim (notinline rec-aot-fp-load-frame rec-aot-fp-load-frame-live rec-aot-fp-flush-frame rec-aot-fp-flush-local
                    rec-aot-fp-flush-live rec-aot-fp-store-live rec-aot-fp-flush-all rec-aot-fp-reset-local rec-aot-pre-insn rec-aot-post-insn
                    rec-aot-load-hot-entry rec-aot-callr-flush-csave rec-aot-callr-reload-post rec-aot-split-p
                    rec-aot-switch-p rec-aot-emit-switch rec-aot-switch-entry))
;; a jump by a table (tools/cbcaot/switch.lisp), on a host that writes one
(defun rec-aot-switch-p () nil)
(defun rec-aot-emit-switch (x wide low n out)
  (declare (type u8 x wide) (type u64 low out) (type u32 n) (ignore x wide low n out)) nil)
(defun rec-aot-switch-entry (v) (declare (type u32 v) (ignore v)) nil)
(defun rec-aot-fp-load-frame () nil)
(defun rec-aot-fp-load-frame-live (pc) (declare (type u64 pc) (ignore pc)) (rec-aot-fp-load-frame))
(defun rec-aot-fp-flush-frame (mask) (declare (type u32 mask) (ignore mask)) nil)
(defun rec-aot-fp-flush-local () nil)
(defun rec-aot-fp-flush-live (pc1 pc2) (declare (type u64 pc1 pc2) (ignore pc1 pc2)) (rec-aot-fp-flush-local))
(defun rec-aot-fp-store-live (pc) (declare (type u64 pc) (ignore pc)) nil)
(defun rec-aot-fp-flush-all () nil)
(defun rec-aot-fp-reset-local () nil)
(defun rec-aot-pre-insn (insn) (declare (type u64 insn) (ignore insn)) nil)
(defun rec-aot-post-insn (insn) (declare (type u64 insn) (ignore insn)) nil)
(defun rec-aot-load-hot-entry () (rec-load-hot))
(defun rec-aot-callr-flush-csave () nil)
(defun rec-aot-callr-reload-post (ret-pc) (declare (type u64 ret-pc) (ignore ret-pc)) nil)
(defun rec-aot-split-p (pc) (declare (type u64 pc) (ignore pc)) nil)
(declaim (type u64 *rec-host-features*))
(defparameter *rec-host-features* #xFFFFFFFFFFFFFFFF
  "runtime bitmask of the optional host CPU features emitted code may use (C7): a host with some gives it its build
   CPU's (emitx86.lisp)")

(defun rec-host-features-allow-p (mask)
  "true when every optional host feature bit in MASK is enabled in *REC-HOST-FEATURES*"
  (declare (type u64 mask))
  (= (logand *rec-host-features* mask) mask))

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

(declaim (type u8 *rec-chain* *rec-cell-per-inst* *rec-link-ways* *rec-space-cold-on* *rec-tcold-on*)
         (type u32 *rec-cell-now* *rec-scold-n* *rec-tcold-n* *rec-fp-chain-word* *rec-fp-cur-word*)
         (type (simple-array u32 (64)) *rec-tcold-jmp* *rec-tcold-ret* *rec-tcold-idx* *rec-tcold-nbefore*
               *rec-tcold-vdirty* *rec-tcold-post-vdirty* *rec-tcold-pre-fp* *rec-tcold-post-fp*)
         (type (simple-array u64 (64)) *rec-tcold-pc* *rec-tcold-insn* *rec-tcold-dirty* *rec-tcold-post-dirty*)
         (type (simple-array u8 (64)) *rec-tcold-kind*))
(defconstant +rec-fp-reset+ #xFFFFFFFF "host reset FP control mode (no non-reset chain mode active)")
(define-tls *rec-fp-chain-word* *rec-fp-cur-word* *rec-tcold-n*
            *rec-tcold-jmp* *rec-tcold-ret* *rec-tcold-idx* *rec-tcold-nbefore*
            *rec-tcold-vdirty* *rec-tcold-post-vdirty* *rec-tcold-pre-fp* *rec-tcold-post-fp*
            *rec-tcold-pc* *rec-tcold-insn* *rec-tcold-dirty* *rec-tcold-post-dirty* *rec-tcold-kind*)
(defparameter *rec-fp-chain-word* +rec-fp-reset+ "host FP control word active at chain entry/exit (+REC-FP-RESET+: reset mode)")
(defparameter *rec-fp-cur-word* +rec-fp-reset+ "host FP control word active at current emission point")
(defparameter *rec-chain* 0 "1: the guest's blocks link their normal exits (hosts.lisp)")
(defparameter *rec-link-ways* 1 "link cells per exit: 2 for two-way inline link cache, 1 for single-way")
(defparameter *rec-cell-now* 0 "the link cell of the block being written (a local table's: its first)")
(defparameter *rec-space-cold-on* 0 "1: defer space-store write-hook checks to a cold tail after block end")
(defparameter *rec-scold-n* 0 "pending cold space-store stubs for the current block (space.lisp)")
(defparameter *rec-tcold-on* 1 "1: defer trap fallback stubs to the block's cold end (after exit, before pool)")
(defparameter *rec-tcold-n* 0 "pending cold trap stubs for the current block")
(defparameter *rec-tcold-jmp* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *rec-tcold-ret* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *rec-tcold-idx* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *rec-tcold-nbefore* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *rec-tcold-vdirty* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *rec-tcold-post-vdirty* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *rec-tcold-pre-fp* (make-array 64 :element-type '(unsigned-byte 32) :initial-element +rec-fp-reset+))
(defparameter *rec-tcold-post-fp* (make-array 64 :element-type '(unsigned-byte 32) :initial-element +rec-fp-reset+))
(defparameter *rec-tcold-pc* (make-array 64 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *rec-tcold-insn* (make-array 64 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *rec-tcold-dirty* (make-array 64 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *rec-tcold-post-dirty* (make-array 64 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *rec-tcold-kind* (make-array 64 :element-type '(unsigned-byte 8) :initial-element 0))
(declaim (notinline rec-space-flush-cold))
(defun rec-space-flush-cold () (setq *rec-scold-n* 0) nil)
(declaim (type (signed-byte 32) *rec-chain-guard* *rec-link-ctx-off*))
(defparameter *rec-chain-guard* -1
  "the offset in the guest's state of a byte that must be 0 for a normal exit to follow its link (the SPU's
   interrupt enable: an interrupt is taken between two blocks, in the run loop), or -1 for none")
(defparameter *rec-link-ctx-off* -1
  "the offset in the guest's state of a u64 link-context tag XORed with PC at linked exits, or -1 for none")
(declaim (type u32 *rec-guard-jump* *rec-guard-own* *rec-cell-imm* *rec-dv-cell-imm*))
(defparameter *rec-guard-jump* 0 "where the guard's jump of the exit being written ends (rec-emit-link)")
(defparameter *rec-guard-own* 0 "where the jump of the guest's own test of that exit ends, 0 none (rec-emit-link-guard)")
(defparameter *rec-cell-imm* 0 "where the immediate/words of the cell's address in the block's link end (rec-emit-link)")
(defparameter *rec-dv-cell-imm* 0 "where the immediate/words of the guarded direct exit's cell address ends (guest.lisp)")
(declaim (type u8 *rec-link-known*))
(defparameter *rec-link-known* 0
  "1: the exit being written goes to a known pc in a cell of its own, which names no other block: rec-emit-link
   tests no key and takes one way")
(declaim (type u8 *rec-link-probe*))
(defparameter *rec-link-probe* 0
  "1: the guest's linked exits whose next pc a native branch wrote probe block.lisp's table when their cells name
   other blocks (DEFINE-REC-GUEST :probe; the table probe, hosts.lisp), on a host whose link writes one")
(declaim (type u8 *rec-probe-room*)
         (type u64 *rec-probe-stub* *rec-probe-stub-global* *rec-lcode-probe-stub* *rec-lcode-probe-stub-global*))
(defparameter *rec-probe-room* 0
  "1: the block being written may end in an exit with the table probe (its first pass ended at a branch, in a guest
   that probes): REC-ROOM-P keeps room for the probe's call")
(defparameter *rec-probe-stub* 0 "thread-local cache of the table probe's stub address, 0 before this thread fetched it")
(defparameter *rec-probe-stub-global* 0 "shared table probe stub address, initialized once under rec-lock")
(defparameter *rec-lcode-probe-stub* 0 "thread-local cache of the local-code probe's stub address, 0 before fetched")
(defparameter *rec-lcode-probe-stub-global* 0 "shared local-code probe stub address, initialized once under rec-lock")

;; Thread-local outputs of lock-free block compilation, consumed by commit under rec-lock
(declaim (type u32 *rec-blk-n* *rec-blk-entry* *rec-comp-native* *rec-comp-fallback*)
         (type u64 *rec-blk-mask* *rec-blk-exit-t0* *rec-blk-exit-t1*)
         (type u8 *rec-blk-hook* *rec-blk-need-cell* *rec-blk-devirt* *rec-blk-idiom*
                  *rec-blk-known* *rec-blk-exit-n*))
(defparameter *rec-blk-n* 0 "guest instructions in the block compiled into *rec-code*")
(defparameter *rec-blk-entry* 0 "entry offset in *rec-code* of the compiled block")
(defparameter *rec-blk-mask* 0 "native instruction bitmask of the compiled block")
(defparameter *rec-blk-hook* 0 "1 when the compiled block starts with a hook")
(defparameter *rec-comp-native* 0 "native instructions emitted in the compiled block")
(defparameter *rec-comp-fallback* 0 "fallback instructions emitted in the compiled block")
(defparameter *rec-blk-need-cell* 0 "1 when the compiled block's link exit needs a real cell allocated and repatched")
(defparameter *rec-blk-devirt* 0 "1 when the compiled block emitted a guarded devirt exit needing a cell repatch")
(defparameter *rec-blk-idiom* 0 "1 when the compiled block emitted a guarded loop-idiom vector fast path")
(defparameter *rec-blk-known* 0 "1 when the compiled block's normal exit uses a single known-PC link cell")
(defparameter *rec-blk-exit-n* 0 "static exit target count of the compiled block (0 dynamic, 1 direct, 2 conditional)")
(defparameter *rec-blk-exit-t0* 0 "first statically known exit target PC of the compiled block")
(defparameter *rec-blk-exit-t1* 0 "second statically known exit target PC of the compiled block")

(declaim (notinline rec-probe-stub-ensure rec-probe-stub-ensure-locked rec-lcode-probe-stub-ensure))
(defun rec-probe-stub-ensure-locked ()
  "the table probe's stub written once per run (caller already holds rec-lock)"
  nil)

(defun rec-probe-stub-ensure ()
  "the table probe's stub written, once per run, before a block that may call it (a host that writes one redefines
   it: emitx86.lisp, emita64.lisp); *rec-code* is free here"
  nil)

(defun rec-lcode-probe-stub-ensure ()
  "the local-code fast-table probe's stub written once per run (lcode.lisp redefines it on :lcode-chain hosts)"
  nil)

(declaim (type u8 *rec-exit-varies* *rec-exit-probes* *rec-exit-ntargets*)
         (type u64 *rec-exit-target0* *rec-exit-target1*))
(defparameter *rec-exit-varies* 0
  "1: the normal end being written leaves a pc its block computed (a native branch wrote npc, or the guest's glue
   wrote the pc: rec-emit-end's DONE), not the address after its last instruction")
(defparameter *rec-exit-probes* 0 "1: the block being written has an exit with the table probe (emit-rec-two-way-link)")
(defparameter *rec-exit-ntargets* 0
  "statically known exit targets of the block's last instruction: 0 dynamic/indirect, 1 single direct target,
   2 two-target conditional branch")
(defparameter *rec-exit-target0* 0 "first statically known exit target PC")
(defparameter *rec-exit-target1* 0 "second statically known exit target PC")

(defun rec-note-exit-1 (t0)
  "record a single statically known next PC T0 for the current instruction's exit"
  (declare (type u64 t0))
  (setq *rec-exit-ntargets* 1
        *rec-exit-target0* (logand (if (= *rec-pc-bytes* 8) t0 (wrap 32 t0)) *rec-pc-mask*)
        *rec-exit-target1* 0)
  nil)

(defun rec-note-exit-2 (t0 t1)
  "record two statically known next PCs (T0, T1) for a conditional branch exit"
  (declare (type u64 t0 t1))
  (let ((a (logand (if (= *rec-pc-bytes* 8) t0 (wrap 32 t0)) *rec-pc-mask*))
        (b (logand (if (= *rec-pc-bytes* 8) t1 (wrap 32 t1)) *rec-pc-mask*)))
    (declare (type u64 a b))
    (if (= a b)
        (setq *rec-exit-ntargets* 1 *rec-exit-target0* a *rec-exit-target1* 0)
        (setq *rec-exit-ntargets* 2 *rec-exit-target0* a *rec-exit-target1* b)))
  nil)

(declaim (notinline rec-link-pc-only-p))
(defun rec-link-pc-only-p ()
  "true when the active guest's block table key is its guest PC alone (so a single-target exit may elide the
   link cell's key comparison via *rec-link-known*); a mode-keyed guest (a32.lisp) redefines this to nil"
  t)
(declaim (notinline rec-link-ctx-p))
(defun rec-link-ctx-p ()
  "true when the active guest's linked exits compare its pc XORed with a context of its state, 64 bits
   (define-rec-guest's :link-ctx, *rec-link-ctx-off*): a cell then holds that whole value (rec-link-fill). The PS3's
   lle redefines this (ppc.lisp)"
  nil)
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

(defmacro rec-bulk-mem-p ()
  "whether the build's host layer emits inline bulk memory plans (REC-EMIT-BULK-MEM)"
  (if (host-layer (rec-host-key) :bulk-mem) t nil))

;; (define-rec-order :keeps PAIRS :barriers ((PAIRS cost form...) ...)): the order this host layer's processor keeps by
;; itself, and its barriers. It makes (rec-emit-order MASK), which writes what a guest's barrier of MASK needs here
;; (src/core/order.lisp): the cheapest that cover it, or nothing
(defmacro define-rec-order (&key keeps barriers)
  `(defun rec-emit-order (mask)
     "write the host's barriers for the pairs of accesses MASK orders"
     (declare (type u8 mask))
     ;; a run whose guest threads take turns needs none in its blocks
     (when (/= *guests-at-once* 0)
       (case mask
         ,@(loop for m from 1 to 15
                 for forms = (order-cover m keeps barriers)
                 when forms collect `(,m ,@(loop for f in forms append f)))
         (t nil)))
     nil))

(declaim (notinline rec-emit-tlb-mem-p rec-emit-tlb-mem))
(defun rec-emit-tlb-mem-p ()
  "does this host layer implement inline TLB-checked RAM load/store emission (rec-emit-tlb-mem)?"
  nil)

(defun rec-emit-tlb-mem (at i insn step-addr is-store width sign swap upd ra-zero ra rb has-rb disp rt
                         msr-off tlb-ea-off tlb-pa-off ram-lim lines-addr)
  (declare (type u64 at step-addr lines-addr) (type u32 i insn width disp msr-off tlb-ea-off tlb-pa-off ram-lim)
           (type u8 is-store sign swap upd ra-zero ra rb has-rb rt)
           (ignore at i insn step-addr is-store width sign swap upd ra-zero ra rb has-rb disp rt
                   msr-off tlb-ea-off tlb-pa-off ram-lim lines-addr))
  nil)

(declaim (notinline rec-link-guard-regs rec-emit-link-guard))
(defun rec-link-guard-regs ()
  "the host registers (a bit each) the guest's own test before a linked block's exit writes (rec-emit-link-guard;
   its machine's glue redefines both): a callee-saved one among them is saved at the entry of a block that links,
   as one the block uses. None by default"
  0)

(defun rec-emit-link-guard ()
  "a guest's own test before a linked block's exit goes on (its machine's glue redefines it): code that keeps
   the link's chain record and cell registers and ends in a branch taken where the exit must return to the run
   loop -> where that branch ends; 0, no code: none"
  0)

;; the prefix exit's test (block.lisp): the host layer's (emitx86.lisp, x86-64), which says so at build time
;; (rec-prefix-exit-host-p); define-rec-prefix-exit refuses a host without one, so this one is never asked
(declaim (notinline rec-emit-fit-test))
(defun rec-emit-fit-test (i)
  "before instruction I of the block: a jump taken where the block may run I instructions or fewer -> where the
   jump's displacement ends (REC-PATCH-REL32's)"
  (declare (type u32 i) (ignore i))
  0)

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
(declaim (type u8 *rec-pc-exact*))
(defparameter *rec-pc-exact* 0
  "1: the glue has the guest's pc and npc in the state at this instruction (VU1's pairs, rec/vu.lisp): a
   call (REC-EMIT-CALL) stores neither, so that a branch's goal in npc stays there (a delay slot, or a
   block entered at one)")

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

(declaim (notinline rec-emit-entry-facts))
(defun rec-emit-entry-facts ()
  "a guest's own code at a block's entry, after its aliases are loaded (its glue redefines it): what the block's
   facts start from (mips.lisp: the guest stack pointer's host address); none by default"
  nil)

(defun rec-begin-insn ()
  (setq *rec-ntemp* 0 *rec-nvtemp* 0 *rec-tfree* (logand (- (ash 1 +rec-nscratch+) 1) (lognot *rec-reserved*)
                                          (lognot *rec-alias-scratch*))
        *rec-pinned* 0 *rec-vpinned* 0 *rec-call-result* +no-reg+
        *rec-exit-ntargets* 0 *rec-exit-target0* 0 *rec-exit-target1* 0)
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

(declaim (type u8 *rec-undo* *rec-overrun*) (type u64 *rec-overruns*))
(define-tls *rec-undo* *rec-overrun*)
(defparameter *rec-undo* 0
  "1: an emitter runs whose code is taken back where it asks for a scratch register too many (gen.lisp,
   WITH-REC-UNDO)")
(defparameter *rec-overrun* 0 "what that emitter ran out of: 0 nothing, 1 general, 2 XMM, 3 opmask registers")
(defparameter *rec-overruns* 0 "instructions so taken back and interpreted, over every guest (block.lisp's summary)")

(defun rec-say-overrun (kind)
  "\" holds more registers at once than the map's ...\": KIND 1 general, 2 XMM, 3 opmask"
  (declare (type u8 kind))
  (host-write-string " holds more registers at once than the map's ")
  (host-write-udec (case kind (1 +rec-nscratch+) (2 +rec-nvscratch+) (t 7)))
  (host-write-string (case kind (1 " general scratch registers") (2 " scratch XMM") (t " opmask registers")))
  nil)

(defun rec-scratch-exhausted (kind)
  "the instruction being translated asks for a register of KIND (0 general, 1 XMM, 2 opmask) while it holds every
   one, which gen.lisp's count of its plans keeps it from. In an emitter whose code can be taken back (*REC-UNDO*)
   that is noted, and what it writes from here on is thrown away; else (a glue's own code) it is said, and the run
   stops (an index past *rec-scratch*'s end: lowered code has no other error), rather than reuse a register still
   held"
  (declare (type u8 kind))
  (if (= *rec-undo* 1)
      (when (= *rec-overrun* 0) (setq *rec-overrun* (+ kind 1)))
      (progn
        (host-write-string "rec: the instruction at ")
        (host-write-hex *rec-insn-pc* 16)
        (rec-say-overrun (+ kind 1))
        (host-newline)
        (setf (aref *rec-scratch* (+ +rec-nscratch+ kind)) 0)))
  nil)

(defun rec-temp-avoiding-mask (mask)
  "a scratch register for the current guest instruction that is none of the host registers whose bits MASK sets"
  (declare (type u32 mask))
  (let ((i 0))
    (declare (type u8 i))
    (loop (when (or (>= i +rec-nscratch+)
                    (and (logbitp i *rec-tfree*) (not (logbitp (aref *rec-scratch* i) mask))))
            (return))
          (setq i (+ i 1)))
    (when (>= i +rec-nscratch+) (rec-scratch-exhausted 0) (setq i 0))
    (setq *rec-tfree* (logand *rec-tfree* (lognot (ash 1 i))))
    (when (>= i *rec-ntemp*) (setq *rec-ntemp* (+ i 1)))
    (aref *rec-scratch* i)))

(defun rec-temp ()
  "a scratch register for the current guest instruction: the free one first in *rec-scratch*"
  (rec-temp-avoiding-mask 0))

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
  (rec-temp-avoiding-mask (logior (if (< x 32) (ash 1 x) 0) (if (< y 32) (ash 1 y) 0))))

(defun rec-temp-p (r)
  (declare (type u8 r))
  (and (< r 32) (logbitp r +rec-scratch-mask+) (not (rec-alias-scratch-p r))))

(defun rec-alias-scratch-p (r)
  "is R a scratch register this block holds a guest register in?"
  (declare (type u8 r))
  (let ((a nil))
    (dotimes (i +rec-nscratch+)
      (when (and (= (aref *rec-scratch* i) r) (logbitp i *rec-alias-scratch*)) (setq a t)))
    a))

(declaim (type u8 *rec-counting* *rec-wide*))
(defparameter *rec-wide* 0
  "1 when an instruction of the block, as its count pass takes it, has values wider than 128 bits (gen.lisp,
   KIND-CLASS): its way out and its calls leave nothing in the registers' upper halves (REC-WIDE-LEAVE)")
(defmacro rec-pool-insn-room ()
  "the pool's entries the block's next instruction may add: a wide constant takes two (REC-POOL-READ-TWICE)"
  '(* +rec-pool-insn+ (+ 1 *rec-wide*)))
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

(defun rec-const-in-want (v want)
  "a register holding constant V: WANT directly when given (+no-reg+: a fresh temporary)"
  (declare (type u64 v) (type u8 want))
  (let ((r (if (/= want +no-reg+) want (rec-temp))))
    (declare (type u8 r))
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

(defun rec-scalar-cc-dest (want a b)
  "the register a scalar :cc tile writes after its compare read A and B: WANT, else A or B when it is an
   unpinned temporary, else a new temporary (matches plan-temps's :cc count in gen.lisp)"
  (declare (type u8 want a b))
  (cond ((/= want +no-reg+) want)
        ((and (/= a +no-reg+) (rec-temp-p a) (not (rec-pinned-p a))) a)
        ((and (/= b +no-reg+) (rec-temp-p b) (not (rec-pinned-p b))) b)
        (t (rec-temp))))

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
  "alias register R's place in *rec-alias-regs* (or *rec-nalias* + e for extra AOT aliases): its bit in *rec-dirty*,
   which a guest of more than 64 GPRs (the C bitcode's 256) could not give each of them"
  (declare (type u8 r))
  (let ((k 0))
    (declare (type u8 k))
    (dotimes (i *rec-nalias*) (when (= (aref *rec-alias-regs* i) r) (setq k i)))
    (dotimes (e *rec-aot-extra-n*)
      (when (= (aref *rec-aot-extra-reg* e) r) (setq k (+ *rec-nalias* e))))
    k))

;;; ---- hot registers ---------------------------------------------------------------------------------

(defun rec-choose-hot ()
  "give the most used guest GPRs (two uses at least) the alias registers. A
   register the map gives both roles (an alias and a scratch one, regmap.lisp)
   is the block's temporary when its instructions need that many at once (the
   first pass's *rec-temps-max*: rec-temp takes the scratch registers in
   order), else an alias. A block of an ahead-of-time function's frame takes
   the function's (*rec-aot-plan*)"
  (dotimes (g *rec-gprs-held*) (setf (aref *rec-alias* g) +no-reg+))
  (setq *rec-alias-scratch* 0)
  (when (= *rec-aot-frame* 1)
    (dotimes (k *rec-nalias*)
      (let ((g (aref *rec-aot-plan* k)))
        (when (< g *rec-gprs-held*)
          (setf (aref *rec-alias* g) (aref *rec-alias-regs* k)))))
    (dotimes (e *rec-aot-extra-n*)
      (let ((g (aref *rec-aot-extra-gpr* e))
            (r (aref *rec-aot-extra-reg* e))
            (idx (aref *rec-aot-extra-idx* e)))
        (when (and (< g *rec-gprs-held*) (/= r +no-reg+) (< idx +rec-nscratch+))
          (setf (aref *rec-alias* g) r)
          (setq *rec-alias-scratch* (logior *rec-alias-scratch* (ash 1 idx))))))
    (rec-choose-vhot)
    (return-from rec-choose-hot nil))
  (dotimes (k *rec-nalias*)
    (let ((r (aref *rec-alias-regs* k)) (idx +rec-nscratch+))
      (dotimes (i +rec-nscratch+) (when (= (aref *rec-scratch* i) r) (setq idx i)))
      ;; a scratch register the block's instructions take is no alias here
      (when (or (= idx +rec-nscratch+) (>= idx *rec-temps-max*))
        (let ((best *rec-gprs-held*) (most 1))
          (dotimes (g *rec-gprs-held*)
            (when (and (> (aref *rec-uses* g) most) (= (aref *rec-alias* g) +no-reg+))
              (setq best g most (aref *rec-uses* g))))
          (when (< best *rec-gprs-held*)
            (setf (aref *rec-alias* best) r)
            (when (< idx +rec-nscratch+)
              (setq *rec-alias-scratch* (logior *rec-alias-scratch* (ash 1 idx)))))))))
  (rec-choose-vhot)
  nil)

(defun rec-load-hot ()
  (dotimes (g *rec-gprs-held*)
    (when (/= (aref *rec-alias* g) +no-reg+)
      (rec-load-gpr (aref *rec-alias* g) g)))
  (when (= *rec-aot-frame* 1) (rec-aot-fp-load-frame))
  (rec-vload-hot)
  nil)

(defun rec-load-hot-entry ()
  (dotimes (g *rec-gprs-held*)
    (when (/= (aref *rec-alias* g) +no-reg+)
      (rec-load-gpr (aref *rec-alias* g) g)))
  (when (= *rec-aot-frame* 1) (rec-aot-fp-load-frame))
  (rec-vload-entry)
  nil)

(defun rec-flush-dirty ()
  "store the aliases whose guest register was written"
  ;; first the block's floats of the C bitcode (tools/cbcaot/fpreg.lisp), whose integers and floats are one register
  ;; file: that of a register with an alias goes into the alias, which is stored after it. No other guest's float has a
  ;; GPR's number: it is in a file, and in slots of the state, of its own (vec.lisp)
  (when (and (= *rec-aot-frame* 1) (= *rec-aot-in-frame-store* 0))
    (rec-aot-fp-flush-local))
  (dotimes (g *rec-gprs-held*)
    (let ((a (aref *rec-alias* g)))
      (when (and (/= a +no-reg+) (logbitp (rec-alias-slot a) *rec-dirty*))
        (rec-store-gpr g a))))
  (setq *rec-dirty* 0)
  (when (and (= *rec-aot-frame* 1) (= *rec-aot-in-frame-store* 0))
    (rec-aot-fp-flush-all))
  (rec-vflush-dirty)
  nil)

(defun rec-flush-dirty-mask (dmask vdmask)
  "store only the dirty aliases whose bits are set in DMASK (GPR) and VDMASK (vector), clearing those bits"
  (declare (type u64 dmask) (type u32 vdmask))
  (when (/= dmask 0)
    (dotimes (g *rec-gprs-held*)
      (let ((a (aref *rec-alias* g)))
        (when (and (/= a +no-reg+) (logbitp (rec-alias-slot a) dmask))
          (rec-store-gpr g a))))
    (setq *rec-dirty* (logand *rec-dirty* (lognot dmask))))
  (when (/= vdmask 0)
    (rec-vflush-dirty-mask vdmask))
  nil)

(defun rec-fp-ensure (word)
  "ensure host FP control mode is WORD (+REC-FP-RESET+ for reset mode), emitting REC-FP-MODE-LOAD only on change"
  (declare (type u32 word))
  (when (= *rec-aot* 0)
    (let* ((rw (rec-fp-reset-word))
           (target (if (or (= word +rec-fp-reset+) (= word rw)) +rec-fp-reset+ word)))
      (declare (type u32 rw target))
      (when (/= *rec-fp-cur-word* target)
        (rec-fp-mode-load (if (= target +rec-fp-reset+) rw target))
        (setq *rec-fp-cur-word* target))))
  nil)

(defun rec-fp-restore-chain ()
  "ensure host FP control mode matches the block's chain mode (*REC-FP-CHAIN-WORD*)"
  (rec-fp-ensure *rec-fp-chain-word*))

(defun rec-fp-for-c ()
  "switch host FP control mode to reset mode before calling into C code"
  (rec-fp-ensure +rec-fp-reset+))

(defun rec-fp-after-c-to (word)
  "restore host FP control mode to WORD after a C call returns in reset mode"
  (declare (type u32 word))
  (when (= *rec-aot* 0)
    (setq *rec-fp-cur-word* +rec-fp-reset+)
    (rec-fp-ensure word))
  nil)

(defun rec-fp-note-loaded (word)
  "record that a tile (rec-fp-status-clear) loaded WORD into the host FP control register"
  (declare (type u32 word))
  (when (= *rec-aot* 0)
    (let ((rw (rec-fp-reset-word)))
      (declare (type u32 rw))
      (setq *rec-fp-cur-word* (if (or (= word +rec-fp-reset+) (= word rw)) +rec-fp-reset+ word))))
  nil)

(defun rec-fp-note-clobbered ()
  "record that a tile loaded the host's reset FP control word (alias for REC-FP-NOTE-LOADED)"
  (rec-fp-note-loaded (rec-fp-reset-word)))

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
    (dotimes (i *rec-temps-max*) (when (= (aref *rec-scratch* i) r) (setq used t)))
    used))

(defun rec-aliases-saved ()
  "a bit for each host register the block gives a guest GPR as its alias that a called function keeps
   (*REC-SAVED*, the ABI's callee-saved): what a block entered as a function, not through a trampoline, saves
   itself (the scheduled frame, REC-SCHED-FRAME-BEGIN)"
  (let ((m 0))
    (declare (type u32 m))
    (dotimes (g *rec-gprs-held*)
      (let ((a (aref *rec-alias* g)))
        (declare (type u8 a))
        (when (/= a +no-reg+)
          (dotimes (i (length *rec-saved*))
            (when (= (aref *rec-saved* i) a) (setq m (logior m (ash 1 a))))))))
    m))

;; the ahead-of-time output's state (aot.lisp, rec-aot-note below)
(declaim (type u8 *rec-aot*) (type u32 *rec-aot-nrel*)
         (type (simple-array u32 (512)) *rec-aot-rel-pos*) (type (simple-array u64 (512)) *rec-aot-rel-addr*)
         (type (simple-array u8 (512)) *rec-aot-rel-kind*))
(defparameter *rec-aot* 0 "1: blocks go to the ahead-of-time object (aot.lisp)")
(defparameter *rec-aot-nrel* 0 "the entry addresses the block being written holds")
(defparameter *rec-aot-rel-pos* (make-array 512 :element-type '(unsigned-byte 32) :initial-element 0)
  "each one's place in *rec-code*: 256 for a block's own words, 256 for a table at its end (tools/cbcaot/switch.lisp)")
(defparameter *rec-aot-rel-addr* (make-array 512 :element-type '(unsigned-byte 64) :initial-element 0)
  "the entry it is (its address in this program: aot.lisp names it)")
(defparameter *rec-aot-rel-kind* (make-array 512 :element-type '(unsigned-byte 8) :initial-element 0)
  "0 the interpreter's step for an instruction, 1 a call effect's entry (rec-emit-call)")
;; 1 while an object ahead of time is written whose guest memory's base is 0 (an image of the native memory mode, on a
;; host with native calls): its addresses go without the base, whose register is one more alias (guest.lisp's begin)
(declaim (type u8 *rec-mem-flat*))
(defparameter *rec-mem-flat* 0)
;; an ahead-of-time object's cbc_aot_table on a host with native calls: a block's word is its offset in .text + 1
;; and what a jump to it from outside its function's frame must know (emitx86.lisp, the enter stub)
(defconstant +aot-in-fn+ #x80000000 "cbc_aot_table: the block is inside a function, not its first")
(defconstant +aot-has-slot+ #x40000000 "cbc_aot_table: the block's function has its return address at [r255]")
(defconstant +aot-off-mask+ #x3FFFFFFF "cbc_aot_table: the block's offset in .text + 1")
(declaim (type (simple-array u32 (64)) *rec-aot-ipos*))
(defparameter *rec-aot-ipos* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0)
  "byte offset in *rec-code* at the start of instruction I of the current AOT block")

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
  (if (>= *rec-aot-nrel* 512)
      (setq *rec-aot-nrel* 513)         ; aot.lisp refuses the block, saying so
      (progn (setf (aref *rec-aot-rel-pos* *rec-aot-nrel*) (- *rec-pos* 4)
                   (aref *rec-aot-rel-addr* *rec-aot-nrel*) addr
                   (aref *rec-aot-rel-kind* *rec-aot-nrel*) kind)
             (setq *rec-aot-nrel* (+ *rec-aot-nrel* 1))))
  nil)

;; the instructions an ahead-of-time block writes itself, instead of a plan or the interpreter (aot.lisp
;; redefines both: the C bitcode's hcall, a host function by SysV, and its atomics, which threads share):
;; none in a build without it
(declaim (notinline rec-aot-own-p rec-aot-own rec-aot-emit-jump))
(defun rec-aot-own-p (insn)
  (declare (type u64 insn) (ignore insn))
  nil)

(defun rec-aot-own (pc i insn)
  (declare (type u64 pc insn) (type u32 i) (ignore pc i insn))
  nil)

(defun rec-aot-emit-jump (pc kind)
  (declare (type u64 pc) (type u8 kind) (ignore pc kind))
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

(defun rec-trap-queue (slow insn pre-dirty pre-vdirty pre-fp kind)
  "record a deferred cold trap stub for the current instruction (SLOW lands at the stub; stub returns to *REC-POS*)"
  (declare (type u32 slow pre-vdirty pre-fp) (type u64 insn pre-dirty) (type u8 kind))
  (let ((k *rec-tcold-n*))
    (declare (type u32 k))
    (setf (aref *rec-tcold-jmp* k) slow
          (aref *rec-tcold-ret* k) *rec-pos*
          (aref *rec-tcold-pc* k) *rec-insn-pc*
          (aref *rec-tcold-idx* k) *rec-insn-index*
          (aref *rec-tcold-nbefore* k) *rec-native-before*
          (aref *rec-tcold-insn* k) insn
          (aref *rec-tcold-dirty* k) pre-dirty
          (aref *rec-tcold-vdirty* k) pre-vdirty
          (aref *rec-tcold-post-dirty* k) *rec-dirty*
          (aref *rec-tcold-post-vdirty* k) *rec-vdirty*
          (aref *rec-tcold-pre-fp* k) pre-fp
          (aref *rec-tcold-post-fp* k) *rec-fp-cur-word*
          (aref *rec-tcold-kind* k) kind
          *rec-tcold-n* (+ k 1)))
  nil)


;;; Hosts with scalar registers and two free scratch registers can use the same state and block protocol.
;;; Expand it only in the host layer that requests it. ACCESS takes byte count, load flag, register and
;;; byte offset. It must preserve a store's source even if the offset needs a register.

(defun rec-slot-bytes (width)
  (declare (type u8 width))
  (cond ((> width 32) 8) ((> width 16) 4) ((> width 8) 2) (t 1)))

(defmacro define-rec-state (access narrow insert scratch other &key narrow-mem custom-field custom-imm custom-u64)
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
      ,(if narrow-mem
           `(let ((store (rec-slot-bytes width)))
              (declare (type u8 store))
              (,access store 0 r off)
              (when (< width (* 8 store))
                (,narrow-mem store off (- (ash 1 width) 1))))
           `(let ((store (rec-slot-bytes width)) (v r))
              (declare (type u8 store v))
              (when (< width (* 8 store))
                (,narrow ,scratch r width)
                (setq v ,scratch))
              (,access store 0 v off)))
      (when (= off (rec-npc-off)) (setq *rec-npc-set* 1))
      nil)

    ,@(unless custom-field
        `((defun rec-state-field-out (off pos width r bit)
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
            nil)))

    ,@(unless custom-imm
        `((defun rec-store-state-imm (off width imm)
            "store IMM in a byte, halfword or word of guest state without taking a temporary"
            (declare (type u32 off imm) (type u8 width))
            (rec-mov-imm ,other imm)
            (,access (rec-slot-bytes width) 0 ,other off))))

    ,@(unless custom-u64
        `((defun rec-store-u64 (off v)
            "[context + OFF] = V, through the scratch register"
            (declare (type u32 off) (type u64 v))
            (rec-mov-imm ,scratch v)
            (,access 8 0 ,scratch off))))

    (defun rec-store-pc (off v)
      "the guest's pc or npc at [context + OFF] = V, at its width"
      (declare (type u32 off) (type u64 v))
      (if (= *rec-pc-bytes* 8)
          (rec-store-u64 off v)
          (rec-store-state-imm off 32 (wrap 32 v))))

    (defun rec-store-next-pc (r)
      "store the delayed PC without marking the block's main path as writing NPC on a side exit"
      (declare (type u8 r))
      (,access 4 0 r (rec-npc-off)))

    (defun rec-copy-npc-to-pc ()
      "pc = npc in the state (after a native branch, or a call that left the block)"
      (,access *rec-pc-bytes* 1 ,other (rec-npc-off))
      (,access *rec-pc-bytes* 0 ,other (rec-pc-off)))

    (defun rec-spill-gpr-store (r off)
      "store 64-bit GPR R to spill slot at [context + OFF]"
      (declare (type u8 r) (type u32 off))
      (,access 8 0 r off))

    (defun rec-spill-gpr-load (r off)
      "load 64-bit GPR R from spill slot at [context + OFF]"
      (declare (type u8 r) (type u32 off))
      (,access 8 1 r off))))

(defun rec-prologue-begin ()
  "reset block emission state, choose callee-saved registers, emit the early-exit epilogue at offset 0 -> entry offset.
   Ahead of time (*rec-aot* = 1) blocks share one cold epilogue at the end of .text instead of repeating it at 0."
  (setq *rec-pos* 0 *rec-dirty* 0 *rec-exit* 0 *rec-npc-set* 0 *rec-aot-nrel* 0 *rec-aot-ended* 0
        *rec-scold-n* 0 *rec-tcold-n* 0 *rec-fp-cur-word* *rec-fp-chain-word*
        *rec-exit-probes* 0 *rec-exit-ntargets* 0 *rec-exit-target0* 0 *rec-exit-target1* 0
        *rec-blk-known* 0 *rec-blk-exit-n* 0 *rec-blk-exit-t0* 0 *rec-blk-exit-t1* 0)
  (rec-choose-saved)
  (when (= *rec-aot* 0)
    (rec-emit-epilogue))
  *rec-pos*)

(defun rec-prologue-finish (entry)
  "load hot aliases, emit entry facts, mark the AOT inner entry when in a function frame -> ENTRY"
  (declare (type u32 entry))
  (if (= *rec-aot-frame* 1) (rec-aot-load-hot-entry) (rec-load-hot-entry))
  (rec-emit-entry-facts)
  ;; a block of an ahead-of-time function's frame is entered here from the function's other blocks, which
  ;; may have written any alias: each is stored at an exit (aot.lisp)
  (when (= *rec-aot-frame* 1)
    (setq *rec-aot-inner* *rec-pos* *rec-dirty* (1- (ash 1 (+ *rec-nalias* *rec-aot-extra-n*)))))
  entry)

(defun rec-sched-exit (n)
  "leave a scheduled-frame block returning N"
  (declare (type u32 n))
  (rec-exit-with n)
  nil)

(defmacro emit-rec-two-way-link (&key begin zero-ret load-cell guard-byte step-inst load-pc
                                      load-entry-zero test-key epoch-prep epoch-page
                                      test-short emit-hit advance-way1 store-missed probe)
  "host-neutral 2-way inline block-chaining exit (shared by emitx86 x86-64, emita64, and emitrv64):
   credits N/COST/*rec-native-before*, checks guard byte and guest link guard, optionally preloads guest
   PC once (LOAD-PC) when *rec-link-known* = 0, probes Way 0 (and Way 1 when *rec-link-ways* = 2 and
   *rec-link-known* = 0), jumps straight to hit on match, or records the missed cell and returns 0 on miss.
   PROBE (a host's form of HIT, the hit's position, or nil: none): where the last way names another block
   and the exit's next pc is dynamic (neither known-PC nor a 2-target conditional branch with 2 ways) in a
   guest that probes (*rec-link-probe*), looks up the pc in block.lisp's table and chains on hit."
  (flet ((probe-way (none other stale0 stale1 short check-known-p)
           `((setq ,none ,load-entry-zero)
             ,@(if check-known-p
                   `((unless (= *rec-link-known* 1)
                       (setq ,other ,test-key)))
                   `((setq ,other ,test-key)))
             (when (= *rec-cell-per-inst* 1)
               ,epoch-prep
               (setq ,stale0 (,epoch-page 20))
               (setq ,stale1 (,epoch-page 21)))
             (setq ,short ,test-short))))
    `(progn
       ,begin
       (when (= *rec-cell-now* +code-full+)
         ,zero-ret
         (rec-emit-jmp *rec-exit*)
         (return-from rec-emit-link nil))
       ,load-cell
       (setq *rec-cell-imm* *rec-pos*)
       (let ((guard 0) (none0 0) (other0 0) (stale0 0) (stale1 0) (short0 0) (hit 0)
             (none1 0) (other1 0) (stale10 0) (stale11 0) (short1 0))
         (declare (type u32 guard none0 other0 stale0 stale1 short0 hit none1 other1 stale10 stale11 short1))
         (when (>= *rec-chain-guard* 0)
           (setq *rec-guard-jump* ,guard-byte
                 guard *rec-guard-jump*))
         (when (= *rec-cell-per-inst* 1)
           ,step-inst)
         (setq *rec-guard-own* (rec-emit-link-guard))
         ,@(when load-pc
             `((unless (= *rec-link-known* 1)
                 ,load-pc)))
         ;; Way 0: at [cell + 0]
         ,@(probe-way 'none0 'other0 'stale0 'stale1 'short0 t)
         ;; hit: jump directly to target block's post-prologue chain entry
         (setq hit *rec-pos*)
         ,emit-hit
         ;; Way 1 (in the same 64-byte cache line, at [cell + 32]): checked when Way 0 held another pc
         (when (and (= *rec-link-ways* 2) (= *rec-link-known* 0))
           (rec-patch-rel32 other0)
           ,advance-way1
           ,@(probe-way 'none1 'other1 'stale10 'stale11 'short1 nil)
           (rec-emit-jmp hit))
         ;; the table probe: from the last way's other block, only for truly dynamic exits
         ,@(when probe
             `((when (and (= *rec-link-probe* 1) (= *rec-exit-varies* 1) (= *rec-link-known* 0)
                          (not (and (> *rec-exit-ntargets* 0) (<= *rec-exit-ntargets* *rec-link-ways*))))
                 (rec-patch-rel32 (if (= *rec-link-ways* 2) other1 other0))
                 (setq other1 0 other0 (if (= *rec-link-ways* 2) other0 0))
                 (setq *rec-exit-probes* 1)
                 ,probe)))
         (rec-patch-rel32 none0)
         (unless (= *rec-guard-own* 0) (rec-patch-rel32 *rec-guard-own*))
         (unless (= stale0 0) (rec-patch-rel32 stale0))
         (unless (= stale1 0) (rec-patch-rel32 stale1))
         (rec-patch-rel32 short0)
         (cond ((= *rec-link-known* 1) nil)
               ((= *rec-link-ways* 2)
                (rec-patch-rel32 none1)
                (unless (= other1 0) (rec-patch-rel32 other1))
                (unless (= stale10 0) (rec-patch-rel32 stale10))
                (unless (= stale11 0) (rec-patch-rel32 stale11))
                (rec-patch-rel32 short1))
               (t (unless (= other0 0) (rec-patch-rel32 other0))))
         ,store-missed
         (unless (= guard 0) (rec-patch-rel32 guard))
         ,zero-ret
         (rec-emit-jmp *rec-exit*)))))

(defmacro define-rec-block-exit (result skip &optional ret-imm)
  (let ((set-ret (if ret-imm `(,ret-imm n) `(rec-mov-imm ,result n))))
    `(progn
      (defun rec-emit-skip ()
        "emit a forward unconditional jump and return its patch position for rec-patch-rel32"
        (,skip)
        *rec-pos*)

      ;; an ahead-of-time block's end, its pc stored (and after a native branch in the register rec-copy-npc-to-pc
      ;; loads it into): host-neutral aot.lisp redefines it; here, a return.
      (declaim (notinline rec-aot-end))
      (defun rec-aot-end (pc n)
        (declare (type u64 pc) (type u32 n) (ignore pc))
        ,set-ret
        (rec-emit-epilogue)
        nil)

      (defun rec-trap-flush-cold ()
        "emit deferred trap fallback stubs out of line (interpreter fallback path) before space cold stubs and pool"
        (when (> *rec-tcold-n* 0)
          (let ((n *rec-tcold-n*)
                (saved-pc *rec-insn-pc*) (saved-idx *rec-insn-index*)
                (saved-word *rec-insn-word*) (saved-nb *rec-native-before*))
            (declare (type u32 n saved-idx saved-nb) (type u64 saved-pc saved-word))
            (setq *rec-tcold-n* 0)
            (dotimes (k n)
              (rec-patch-rel32 (aref *rec-tcold-jmp* k))
              (setq *rec-dirty* (aref *rec-tcold-dirty* k)
                    *rec-vdirty* (aref *rec-tcold-vdirty* k)
                    *rec-fp-cur-word* (aref *rec-tcold-pre-fp* k)
                    *rec-insn-pc* (aref *rec-tcold-pc* k)
                    *rec-insn-index* (aref *rec-tcold-idx* k)
                    *rec-native-before* (aref *rec-tcold-nbefore* k)
                    *rec-insn-word* (aref *rec-tcold-insn* k))
              (rec-emit-fallback (aref *rec-tcold-pc* k) (aref *rec-tcold-idx* k) (aref *rec-tcold-insn* k))
              (rec-fp-ensure (aref *rec-tcold-post-fp* k))
              (rec-emit-jmp (aref *rec-tcold-ret* k)))
            (setq *rec-dirty* 0 *rec-vdirty* 0
                  *rec-insn-pc* saved-pc *rec-insn-index* saved-idx
                  *rec-insn-word* saved-word *rec-native-before* saved-nb)))
        nil)

      (defun rec-emit-end-exit (pc n done &optional (cost n))
        "the block's normal exit (without cold stubs or pool flush): store what was written, pc = npc = PC, N run"
        (declare (type u64 pc) (type u32 n cost))
        (when (= *rec-aot-ended* 1)
          (return-from rec-emit-end-exit nil))
        (unless (= *rec-aot-frame* 1)
          (rec-flush-dirty))
        (when (and (not done) (= *rec-npc-set* 0))
          (rec-note-exit-1 pc))
        (setq *rec-exit-varies* (if (or done (= *rec-npc-set* 1)) 1 0))
        (cond (done nil)
              ((and (= *rec-npc-set* 0) (rec-aot-frame-pc-p pc)) nil)
              ((and (= *rec-npc-set* 1) (= *rec-exit-ntargets* 1))
               (rec-store-pc (rec-pc-off) *rec-exit-target0*))
              ((= *rec-npc-set* 1) (rec-copy-npc-to-pc))
              (t (rec-store-pc (rec-pc-off) pc)
                 (rec-store-pc (rec-npc-off) pc)
                 (rec-npc-sync pc)))
        (cond ((= *rec-chain* 1)
               (rec-fp-restore-chain)
               (let ((auto-known ,(if (rec-i386-p)
                                      nil
                                      '(and (= *rec-link-known* 0) (= *rec-exit-ntargets* 1)
                                            (= *rec-cell-per-inst* 0) (rec-link-pc-only-p)))))
                 (when (= *rec-link-known* 0)
                   (setq *rec-blk-exit-n* *rec-exit-ntargets*
                         *rec-blk-exit-t0* *rec-exit-target0*
                         *rec-blk-exit-t1* *rec-exit-target1*))
                 (when auto-known
                   (setq *rec-link-known* 1 *rec-blk-known* 1))
                 (rec-emit-link n cost)
                 (when auto-known
                   (setq *rec-link-known* 0))))
              ((= *rec-aot* 1) (rec-aot-end pc n))
              (t ,set-ret
                 (rec-emit-epilogue)))
        nil)

      (defun rec-emit-end-tail ()
        "flush remaining trap cold stubs, space-store cold stubs, and the block's constant pool"
        (rec-trap-flush-cold)
        (rec-space-flush-cold)
        (rec-pool-flush)
        nil)

      (defun rec-emit-end (pc n done &optional (cost n))
        "the block's normal end: store what was written, pc = npc = PC, N run; after a native branch (it set npc),
         pc = npc; DONE true: the guest's glue wrote the pc. A linked block takes COST from its run's budget
         (rec-emit-link). An ahead-of-time block goes straight on to the block its next pc names (rec-aot-end,
         aot.lisp's host part); in a function's frame the aliases stay for its own blocks, and an instruction the
         object writes itself may have ended the block with its own jumps (*rec-aot-ended*)"
        (declare (type u64 pc) (type u32 n cost))
        (rec-emit-end-exit pc n done cost)
        (rec-emit-end-tail)
        nil)

      (defun rec-seed-join (slow insn)
        "after a seeded variant's native code: a branch past the interpreter's way, that way (SLOW lands there),
         and the two joined"
        (declare (type u32 slow) (type u64 insn))
        ;; the aliases the code wrote. A float home (tools/cbcaot/fpreg.lisp) was stored before the branch to SLOW, and
        ;; the slot of the one the instruction writes has its result by now: rec-aot-post-insn loads it from there
        (setq *rec-aot-in-frame-store* 1)
        (rec-flush-dirty)
        (setq *rec-aot-in-frame-store* 0)
        (rec-fp-restore-chain)
        (,skip)
        (let ((done *rec-pos*))
          (declare (type u32 done))
          (rec-patch-rel32 slow)
          (setq *rec-fp-cur-word* *rec-fp-chain-word*)
          (rec-emit-fallback *rec-insn-pc* *rec-insn-index* insn)
          (rec-fp-restore-chain)
          (rec-patch-rel32 done))
        nil))))

(defmacro define-rec-scalar-calls (arg0 arg1 arg2 result save restore continue-if-false continue-if-clear
                                   &key ret-imm insn-arg fallback-call fallback-patch fallback-chain
                                        chain-pos call-hook call-invoke call-chain)
  (let ((set-ret (if ret-imm `(,ret-imm n) `(rec-mov-imm ,result n)))
        (patch-fb (or fallback-patch 'rec-patch-rel32)))
    `(progn
      (defun rec-insn-arg (insn)
        "the guest instruction word in the second argument register"
        (declare (type u64 insn))
        ,(if insn-arg
             `(,insn-arg insn)
             `(rec-mov-imm ,arg1 (if (= *rec-insn-bytes* 8) insn (ldb (byte 32 0) insn)))))

      (defun rec-exit-with (n)
        "return the number of instructions run"
        (declare (type u32 n))
        ,set-ret
        (if (= *rec-aot* 1)
            (rec-aot-emit-jump 0 6)
            (rec-emit-jmp *rec-exit*)))

      (defun rec-emit-fallback (pc i insn &optional (step (rec-step-address (ldb (byte 32 0) insn))))
        "guest instruction I of the block (at PC, the word INSN) through the interpreter: the state made exact,
         the guest's step entry for INSN (at STEP) called with the state and the word (and with *rec-step-pos*
         the instructions run before it); a nonzero C bool leaves the block with I + 1 run."
        (declare (type u64 pc step insn) (type u32 i))
        ;; an instruction an ahead-of-time object writes itself (aot.lisp): its own code instead
        (when (and (= *rec-aot* 1) (rec-aot-own-p insn))
          (return-from rec-emit-fallback (rec-aot-own pc i insn)))
        (setq *rec-exit-ntargets* 0 *rec-exit-target0* 0 *rec-exit-target1* 0)
        (rec-flush-dirty)
        (let ((saved-fp *rec-fp-cur-word*))
          (declare (type u32 saved-fp))
          (rec-fp-for-c)
          (rec-store-pc (rec-pc-off) pc)
          (if (= *rec-no-sync* 1)
              (setq *rec-no-sync* 0)
              (rec-npc-sync pc))
          ,(if fallback-call
               `(,fallback-call i insn step)
               `(progn
                  (rec-mov ,arg0 (rec-reg :context))
                  (rec-insn-arg insn)
                  (when (= *rec-step-pos* 1)
                    ,(if chain-pos
                         `(if (= *rec-chain* 1) (,chain-pos ,arg2 i) (rec-mov-imm ,arg2 i))
                         `(rec-mov-imm ,arg2 i)))
                  (rec-emit-entry-call step 0)))
          (let ((cont (,continue-if-false)))
            (declare (type u32 cont))
            ,@(when fallback-chain
                '((when (= *rec-chain* 1) (rec-emit-chain-add-native *rec-native-before*))))
            (rec-exit-with (+ i 1))
            (,patch-fb cont))
          ;; the instruction may have written any guest register
          (rec-load-hot)
          (rec-fp-after-c-to saved-fp))
        nil)

      (defun rec-emit-call (addr has-ret exit-off exit-mask nargs a0 a1 a2 a3 a4)
        "save arguments across the hook, call the entry and reload the aliases"
        (declare (type u64 addr) (type u32 exit-off exit-mask) (type u8 has-ret nargs a0 a1 a2 a3 a4))
        (rec-flush-dirty)
        (let ((saved-fp *rec-fp-cur-word*))
          (declare (type u32 saved-fp))
          (rec-fp-for-c)
          (,save nargs a0 a1 a2 a3 a4)
          (when (= *rec-pc-exact* 0)
            (rec-store-pc (rec-pc-off) *rec-insn-pc*)
            (rec-store-pc (rec-npc-off) (wrap 64 (+ *rec-insn-pc* *rec-insn-bytes*))))
          (when (/= *rec-call-hook-on* 0)
            ,(if call-hook
                 `(,call-hook nargs)
                 `(progn
                    (rec-mov ,arg0 (rec-reg :context))
                    (rec-insn-arg *rec-insn-word*)
                    (rec-emit-entry-call *rec-call-hook* 1))))
          ,(if call-invoke
               `(,call-invoke addr nargs)
               `(progn
                  (,restore nargs)
                  (rec-mov ,arg0 (rec-reg :context))
                  (rec-emit-entry-call addr 1)))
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
              ,@(when call-chain
                  '((when (= *rec-chain* 1) (rec-emit-chain-add-native (+ *rec-native-before* 1)))))
              (rec-exit-with (+ *rec-insn-index* 1))
              (rec-patch-rel32 cont)))
          (rec-load-hot)
          (rec-fp-after-c-to saved-fp))
        nil))))

(defmacro emit-rec-aot-indirect-link (ctx-arg mem-arg &key range-check load-entry-zero compute-target jump-target)
  "host-neutral inline dense-table AOT tail-jump (shared by emitx86, emita64, emitrv64):
   bounds-checks npc against [base, base + 8*ncode), loads table[(npc - base) >> 3],
   checks entry /= 0, computes text + entry - 1, passes context/membase, pops frame,
   jumps to target, and patches past/none."
  `(let ((past ,range-check) (none 0))
     (declare (type u32 past none))
     (setq none ,load-entry-zero)
     ,compute-target
     (rec-mov ,ctx-arg (rec-reg :context))
     (rec-mov ,mem-arg (rec-reg :membase))
     (rec-emit-pops)
     ,jump-target
     (rec-patch-rel32 past)
     (rec-patch-rel32 none)))

(defmacro define-rec-sched (&key (wrap 'progn) state-reg stack-reg mem-at acc tmp arg0 arg1 arg2
                                 imm64 imm32 load-mem store-mem add-u32 sub-u32 and-u32)
  "host-neutral scheduled-frame block helpers (shared by emitx86 x86-64 and emita64):
   call1/call2/call3, copy16, store-base, copy-u32, ring32-idx, advance-pc, retire-pc."
  `(progn
     (defun rec-sched-membase ()
       "the membase register = guest memory, which the frame keeps at [stack + MEM-AT] (rec-sched-frame-begin)"
       (,wrap (,load-mem 8 (rec-reg :membase) ,stack-reg ,mem-at))
       nil)

     (defun rec-sched-call1 (addr)
       "call entry at ADDR with (state)"
       (declare (type u64 addr) (ignorable addr))
       (,wrap (rec-mov ,arg0 ,state-reg)
              (rec-emit-entry-call addr 0))
       nil)

     (defun rec-sched-call2 (addr a1 a1-wide)
       "call entry at ADDR with (state, A1): A1 32 bits, or 64 with A1-WIDE 1"
       (declare (type u64 addr a1) (type u8 a1-wide) (ignorable addr a1 a1-wide))
       (,wrap (rec-mov ,arg0 ,state-reg)
              (if (= a1-wide 1)
                  (,imm64 ,arg1 a1)
                  (,imm32 ,arg1 (ldb (byte 32 0) a1)))
              (rec-emit-entry-call addr 0))
       nil)

     (defun rec-sched-call3 (addr a1 a2)
       "call entry at ADDR with (state, A1, A2) (both 64-bit)"
       (declare (type u64 addr a1 a2) (ignorable addr a1 a2))
       (,wrap (rec-mov ,arg0 ,state-reg)
              (,imm64 ,arg1 a1)
              (,imm64 ,arg2 a2)
              (rec-emit-entry-call addr 0))
       nil)

     (defun rec-sched-copy16 (from-stack from to-stack to)
       "copy 16 bytes between state (0) / frame scratch (1) offsets"
       (declare (type u8 from-stack to-stack) (type u32 from to) (ignorable from-stack from to-stack to))
       (,wrap (let ((fb (if (= from-stack 1) ,stack-reg ,state-reg))
                    (tb (if (= to-stack 1) ,stack-reg ,state-reg)))
                (declare (type u8 fb tb))
                (dotimes (h 2)
                  (,load-mem 8 ,acc fb (+ from (* 8 h)))
                  (,store-mem 8 ,acc tb (+ to (* 8 h))))))
       nil)

     (defun rec-sched-store-base (off k)
       "slot64[state + OFF] = base + K"
       (declare (type u32 off k))
       (rec-sched-load-base k)
       (rec-sched-store-acc64 off))

     (defun rec-sched-copy-u32 (src-off dst-off)
       "slot32[state + DST-OFF] = slot32[state + SRC-OFF]"
       (declare (type u32 src-off dst-off) (ignorable src-off dst-off))
       (,wrap (,load-mem 4 ,tmp ,state-reg src-off)
              (,store-mem 4 ,tmp ,state-reg dst-off))
       nil)

     (defun rec-sched-ring32-idx (k mask)
       "set ring index accumulator = (u32)(base + K) & MASK"
       (declare (type u32 k mask) (ignorable k mask))
       (,wrap (rec-sched-load-base k)
              (,and-u32 ,acc mask))
       nil)

     (defun rec-sched-advance-pc (npc-off tpc-off nnpc-off owed mask)
       "advance scheduled block PC slots by OWED 8-byte pairs, setting nnpc = npc + 8"
       (declare (type u32 npc-off tpc-off nnpc-off owed mask) (ignorable npc-off tpc-off nnpc-off owed mask))
       (,wrap (,load-mem 4 ,acc ,state-reg npc-off)
              (unless (= owed 0)
                (,add-u32 ,acc (* 8 owed))
                (,store-mem 4 ,acc ,state-reg npc-off)
                (,sub-u32 ,tmp ,acc 8)
                (,and-u32 ,tmp mask)
                (,store-mem 4 ,tmp ,state-reg tpc-off))
              (,add-u32 ,acc 8)
              (,store-mem 4 ,acc ,state-reg nnpc-off))
       nil)

     (defun rec-sched-retire-pc (npc-off tpc-off nnpc-off mask)
       "retire scheduled block PC slots: tpc = npc & MASK, npc = nnpc"
       (declare (type u32 npc-off tpc-off nnpc-off mask) (ignorable npc-off tpc-off nnpc-off mask))
       (,wrap (,load-mem 4 ,acc ,state-reg npc-off)
              (,and-u32 ,acc mask)
              (,load-mem 4 ,tmp ,state-reg nnpc-off)
              (,store-mem 4 ,acc ,state-reg tpc-off)
              (,store-mem 4 ,tmp ,state-reg npc-off))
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

  (defun rec-scalar-leaf (x kind &optional (want 255))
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
          (if (eql want 255)
              `(rec-const-in (wrap 64 ,x))
              `(rec-const-in-want (wrap 64 ,x) ,want))))
     'u8)))

(defmacro define-rec-scalar-host ()
  '(progn
    (eval-when (:compile-toplevel :load-toplevel :execute)
      (defconstant +rec-nvscratch+ 0 "the vector scratch registers (none)")
      (defconstant +rec-nvalias-extra+ 0 "the extra vector aliases (none)")
      (defconstant +rec-pool-insn+ 0 "the 128-bit constants one instruction's plans may read (none)")
      (defconstant +rec-pool-insn-loads+ 0 "their reads (none)")
      (defconstant +rec-pool-max+ 512 "the pool's room: a block never fills an empty pool")
      (defconstant +rec-pool-loads+ 0 "their reads in a block (none)"))

    (declaim (type u32 *rec-npool* *rec-nfix* *rec-insn-index* *rec-vdirty* *rec-valias-slots*)
             (type u8 *rec-valias-n* *rec-vtemps-max*))
    (define-tls *rec-npool* *rec-nfix* *rec-insn-index* *rec-vdirty* *rec-valias-n* *rec-vtemps-max* *rec-valias-slots*)
    (defparameter *rec-npool* 0 "the block's 128-bit constants (none)")
    (defparameter *rec-nfix* 0 "their reads (none)")
    (defparameter *rec-insn-index* 0 "which instruction of its block is being translated (the translator sets it)")
    (defparameter *rec-vdirty* 0 "the vector aliases written and not stored (none)")
    (defparameter *rec-valias-n* 0 "the block's active vector aliases (none)")
    (defparameter *rec-vtemps-max* 0 "peak vector scratch count for the current block (none)")
    (defparameter *rec-valias-slots* 0 "vector scratch slots held as aliases (none)")

    (defun rec-vbegin-block () nil)
    (defun rec-need-vtemps (n) (declare (type u8 n) (ignore n)) nil)
    (defun rec-vcount (g) (declare (type u16 g) (ignore g)) nil)
    (defun rec-vread (g) (declare (type u16 g) (ignore g)) nil)
    (defun rec-vwrite (g) (declare (type u16 g) (ignore g)) nil)
    (defun rec-vslot-count (off) (declare (type u32 off) (ignore off)) nil)
    (defun rec-vslot-read (off) (declare (type u32 off) (ignore off)) nil)
    (defun rec-vslot-write (off) (declare (type u32 off) (ignore off)) nil)
    (defun rec-vslot-ban (off) (declare (type u32 off) (ignore off)) nil)
    (defun rec-vconst-count (hi lo n) (declare (type u64 hi lo) (type u8 n) (ignore hi lo n)) nil)
    (defun rec-choose-vhot () nil)
    (defun rec-vload-hot () nil)
    (defun rec-vload-entry () nil)
    (defun rec-vflush-dirty () nil)
    (defun rec-vflush-dirty-mask (vdmask) (declare (type u32 vdmask) (ignore vdmask)) nil)
    (defun rec-fp-mode-load (word) (declare (type u32 word) (ignore word)) nil)
    (defun rec-vtrap-check (r) (declare (type u8 r) (ignore r)) 0)
    (defun rec-pool-flush () nil)))

(defmacro define-rec-link-helpers (&key (wrap 'progn) write-from-at)
  "host-neutral direct-link cell repatch and table probe stub helpers shared across emit{x86,a64,rv64,ppc}.lisp"
  `(progn
     (defun rec-cell-repatch (cell)
       "rewrite the current block's link cell address to CELL"
       (declare (type u32 cell))
       (rec-cell-repatch-at *rec-cell-imm* cell))

     ,@(when write-from-at
         '((defun rec-probe-stub-write ()
             "table probe stub for block.lisp's table in *rec-code* from 0 -> its length"
             (rec-probe-stub-write-at (host-rec-tags-at *rec-tag*) (host-rec-entries-at *rec-entry*)
                                      (host-rec-bytes-at *rec-len*) (host-rec-bytes-at *rec-hook*) (host-code-base)
                                      (rec-slot-shift) +rec-slot-bits+))))

     (defun rec-probe-stub-ensure-locked ()
       "ensure the table probe stub is materialized once per run (*rec-code* free, caller holds rec-lock)"
       (,wrap
         (when (= *rec-probe-stub* 0)
           (when (= *rec-probe-stub-global* 0)
             (setq *rec-probe-stub-global* (host-code-stub *rec-code* (rec-probe-stub-write)) *rec-pos* 0))
           (setq *rec-probe-stub* *rec-probe-stub-global*)))
       nil)

     (defun rec-probe-stub-ensure ()
       "ensure the table probe stub is materialized once per run (*rec-code* free, takes rec-lock once per thread)"
       (,wrap
         (when (= *rec-probe-stub* 0)
           (rec-lock)
           (rec-probe-stub-ensure-locked)
           (host-rec-unlock)))
       nil)))

(defmacro define-rec-fixed-frame-aot (ind-target-reg)
  "host-neutral fixed-frame save helper and non-native-call AOT hooks shared by emit{a64,rv64,ppc}.lisp"
  `(progn
     (defun rec-choose-saved ()
       "fixed-frame host saves all callee-saved registers in prologue; no dynamic push list"
       (setq *rec-npush* 0)
       nil)

     (defun rec-aot-native-call-p () nil)

     (defun rec-aot-load-ind-target (g)
       "load guest GPR G into IND-TARGET-REG, from its alias if hot else from [context + off]"
       (declare (type u16 g))
       (let ((a (aref *rec-alias* g)))
         (declare (type u8 a))
         (if (/= a +no-reg+)
             (rec-mov ,ind-target-reg a)
             (rec-load-gpr ,ind-target-reg g)))
       nil)

     (defun rec-aot-emit-unwind-pops () (rec-emit-pops))
     (defun rec-aot-emit-leaf-marker () nil)
     (defun rec-aot-emit-slot-store (frame pc)
       (declare (type u32 frame) (type u64 pc) (ignore frame pc)) nil)
     (defun rec-aot-emit-slot-in (frame) (declare (type u32 frame) (ignore frame)) nil)
     (defun rec-aot-emit-slot-load (frame) (declare (type u32 frame) (ignore frame)) nil)
     (defun rec-aot-emit-slot-put (frame) (declare (type u32 frame) (ignore frame)) nil)
     (defun rec-aot-emit-tail-unlink (target) (declare (type u64 target) (ignore target)) nil)
     (defun rec-aot-emit-tail-direct (target kind test late)
       (declare (type u64 target) (type u8 kind test) (type u32 late) (ignore target kind test late)) nil)
     (defun rec-aot-emit-link-push () nil)
     (defun rec-aot-emit-call-direct (target ret-pc kind test)
       (declare (type u64 target ret-pc) (type u8 kind test) (ignore target ret-pc kind test)) nil)
     (defun rec-aot-emit-callr-direct (base ncode table-sym text-sym ret-pc ra-hreg in-frame)
       (declare (type u64 base ncode ret-pc) (type u32 table-sym text-sym) (type u8 ra-hreg in-frame)
                (ignore base ncode table-sym text-sym ret-pc ra-hreg in-frame))
       nil)
     (defun rec-aot-emit-ret (kept) (declare (type u8 kept) (ignore kept)) nil)
     (defun rec-aot-emit-jr-check (fn-lo fn-size far)
       (declare (type u64 fn-lo fn-size) (type u8 far) (ignore fn-lo fn-size far)) nil)))

(defmacro define-rec-reloc-patcher (host-key isa-sym &key (roles '(:jump :cond-branch :far-hi :far-lo :literal)) on-overflow)
  "derive REC-AOT-PATCH-BRANCH and REC-PATCH-REL32 from DEFABI-RELOCS and ISA-SYM's DEFINSN encodings
   (opcode masks, field positions, bit slices, signed reach, alignment and byte order)"
  (let* ((abi-name (abi-of-host host-key))
         (be-p (eq (core::isa-endian (core::find-isa isa-sym)) :big))
         (load-word (if be-p
                        '(logior (ash (aref *rec-code* p) 24)
                                 (ash (aref *rec-code* (+ p 1)) 16)
                                 (ash (aref *rec-code* (+ p 2)) 8)
                                 (aref *rec-code* (+ p 3)))
                        '(logior (aref *rec-code* p)
                                 (ash (aref *rec-code* (+ p 1)) 8)
                                 (ash (aref *rec-code* (+ p 2)) 16)
                                 (ash (aref *rec-code* (+ p 3)) 24))))
         (store-word (if be-p
                         '(setf (aref *rec-code* p)       (ldb (byte 8 24) nw)
                                (aref *rec-code* (+ p 1)) (ldb (byte 8 16) nw)
                                (aref *rec-code* (+ p 2)) (ldb (byte 8 8)  nw)
                                (aref *rec-code* (+ p 3)) (ldb (byte 8 0)  nw))
                         '(dotimes (k 4)
                            (setf (aref *rec-code* (+ p k)) (ldb (byte 8 (* 8 k)) nw))))))
    `(progn
       (defun rec-aot-patch-branch (w at target)
         "patch branch/relocation word W at AT to TARGET from DEFABI-RELOCS + DEFINSN -> u64 (bit 32 = overflow)"
         (declare (type u64 w) (type u32 at target))
         ,(reloc-dispatch-form abi-name isa-sym 'w 'at 'target :roles roles))

       (defun rec-patch-rel32 (at)
         "patch the branch ending at AT in *rec-code* to *rec-pos* via DEFABI-RELOCS + DEFINSN"
         (declare (type u32 at))
         (let* ((p (- at 4))
                (target *rec-pos*)
                (w ,load-word)
                (nw (rec-aot-patch-branch w p target)))
           (declare (type u32 p target) (type u64 w nw))
           ,(if on-overflow
                `(if (/= (ash nw -32) 0)
                     ,on-overflow
                     ,store-word)
                store-word))
         nil))))

(defmacro rec-patch-code-reloc (host-key isa-sym reloc-name at-expr target-expr &key on-overflow)
  "patch the single 32-bit word at AT-EXPR in *rec-code* to TARGET-EXPR using named relocation RELOC-NAME
   derived from DEFABI-RELOCS and ISA-SYM's DEFINSN"
  (let* ((abi-name (abi-of-host host-key))
         (entry (or (abi-reloc abi-name reloc-name)
                    (error "rec-patch-code-reloc: no reloc ~S on ABI ~S" reloc-name abi-name)))
         (resolved (reloc-resolve entry isa-sym))
         (be-p (eq (getf resolved :endian) :big))
         (p-var (gensym "P"))
         (t-var (gensym "T"))
         (w-var (gensym "W"))
         (nw-var (gensym "NW"))
         (load-word (if be-p
                        `(logior (ash (aref *rec-code* ,p-var) 24)
                                 (ash (aref *rec-code* (+ ,p-var 1)) 16)
                                 (ash (aref *rec-code* (+ ,p-var 2)) 8)
                                 (aref *rec-code* (+ ,p-var 3)))
                        `(logior (aref *rec-code* ,p-var)
                                 (ash (aref *rec-code* (+ ,p-var 1)) 8)
                                 (ash (aref *rec-code* (+ ,p-var 2)) 16)
                                 (ash (aref *rec-code* (+ ,p-var 3)) 24))))
         (store-word (if be-p
                         `(setf (aref *rec-code* ,p-var)       (ldb (byte 8 24) ,nw-var)
                                (aref *rec-code* (+ ,p-var 1)) (ldb (byte 8 16) ,nw-var)
                                (aref *rec-code* (+ ,p-var 2)) (ldb (byte 8 8)  ,nw-var)
                                (aref *rec-code* (+ ,p-var 3)) (ldb (byte 8 0)  ,nw-var))
                         `(dotimes (b 4)
                            (setf (aref *rec-code* (+ ,p-var b)) (ldb (byte 8 (* 8 b)) ,nw-var))))))
    `(let* ((,p-var ,at-expr)
            (,t-var ,target-expr)
            (,w-var ,load-word)
            (,nw-var ,(reloc-patch-word-form resolved w-var p-var t-var :check-range (not (null on-overflow)))))
       (declare (type u32 ,p-var ,t-var) (type u64 ,w-var ,nw-var))
       ,(if on-overflow
            `(if (/= (ash ,nw-var -32) 0)
                 ,on-overflow
                 ,store-word)
            store-word)
       nil)))
