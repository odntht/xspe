;;;; block.lisp - translating blocks, and the block table.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A guest declared with define-rec-guest (guest.lisp: the PS3's PPU and
;;;; SPU) has a translator of its own, which writes a block and commits it
;;;; here (rec-commit-block); its lookup probes this table. A guest that gives
;;;; the hooks below instead (its pair glue: a32x86.lisp, mips.lisp) goes
;;;; through rec-lookup-key and rec-translate-key:
;;;; (rec-fetch addr) its instruction word at ADDR, (rec-insn-bytes insn) its
;;;; length, (rec-count-one insn) and (rec-emit-one at i insn) the first and
;;;; second pass of one instruction (its emitters, gen.lisp, or an
;;;; interpreter call: rec-emit-one -> true when native),
;;;; (rec-ends-block-p insn), (rec-hook-p insn) (an instruction its run loop
;;;; dispatches itself, which only starts a block), (rec-outside-p insn) (an
;;;; instruction no block holds: its run loop always steps it; a MIPS
;;;; branch, whose delay slot follows), (rec-block-begin key)
;;;; (the mode a block is translated in: a block is keyed by its address and
;;;; that key, which holds the address), (rec-block-counted n) (after the
;;;; first pass read the block's N instructions, before the alias registers
;;;; are chosen: a glue that counts its instructions from the last, each
;;;; under what the ones after it leave dead, counts them there -> the
;;;; block's instructions, N or fewer),
;;;; (rec-insn-done insn fallback) (after each instruction of a pass: its
;;;; static state follows),
;;;; (rec-block-end-sync at) (the state made exact before the block's end,
;;;; AT the address after it), (rec-block-end-pc at) (true when it wrote the
;;;; guest's pc for the block's end itself: after a branch whose delay slot
;;;; the block holds), (rec-delay-branch-p at insn) (a branch at AT that a
;;;; block holds with its delay slot, the next instruction, which must be
;;;; neither outside nor such a branch: the two end the block),
;;;; and the hooks emit.lisp lists.
;;;;
;;;; A block is the straight run of guest instructions from its address up
;;;; to the first that may change the flow of control (rec-ends-block-p), at
;;;; most +rec-max-insns+. Its translation takes two passes: one counts the
;;;; guest GPRs the native instructions use and gives the most used ones the
;;;; alias registers, the other writes the code. Blocks are kept in a
;;;; hash table keyed by guest address and mode (rec-block-begin's key;
;;;; open addressing, linear probing): a block stays found as long as its
;;;; code is in the region, so it is translated once until the region or the
;;;; table is full, when everything is dropped. Guest code is assumed not to change once run (no invalidation
;;;; yet; rec-reset drops every block). A drop empties only the slots of the blocks put in since the last
;;;; one (*rec-held-at*, a dropped block's tombstone among them), so it costs the blocks held, not the
;;;; table's size: a guest that drops every block when its code is written (z80.lisp, m68k.lisp) pays per
;;;; block. A block put in takes the first tombstone on its key's way (rec-slot), so the slots that are not empty
;;;; follow the most blocks alive at one time and not the number of drops: a block that the guest writes and runs
;;;; over and over keeps one slot. The table's size is the host's (:slot-bits), no more than twice a small guest's
;;;; instruction starts (regmap.lisp, rec-derived-keys).
;;;;
;;;; Several host threads may run blocks at once (hosts.lisp): a lookup reads
;;;; the table without a lock, and a translation takes the translation lock
;;;; (rec-lock), looks again (another thread may have just made the block)
;;;; and puts the block in with its tag stored last, so a lookup that finds
;;;; the tag finds the block whole. rec-reset reuses the region: it runs only
;;;; while no other thread runs or looks up a block. A block that does not
;;;; fit is dropped, and its lookup, the translation lock let go, has the
;;;; others stop (rec-stop-world, the system's thread machinery) while every
;;;; block is dropped, then translates it again (rec-room). The run counters
;;;; are each host thread's own, summed when read (rec-entered and the others).
;;;;
;;;; A guest whose blocks link (define-rec-guest :chain t) gives each block a
;;;; cell (hosts.lisp) its normal exit jumps through to the next block; the
;;;; run loop fills it (rec-link-last). A drop empties nothing in place: the
;;;; cells are given out again from 0, each emptied as it is given, and the
;;;; generation tells a run loop that a drop came between a run and its fill.
;;;;
;;;; A guest through the hooks links its blocks when its machine's glue says
;;;; so, redefining (rec-links-p) to true: rec-translate-key then gives each
;;;; block a cell, and the run loop runs it with host-code-run-chain within
;;;; what is left of its budget, filling the cell its run returned from with
;;;; the next block (rec-link-after, rec-count-chain). Its machine drops one
;;;; block where the guest wrote its code (rec-drop): every cell that names
;;;; that block is emptied before the next run (rec-unlink-dropped), or an
;;;; exit would go on into the old code. Its normal exits must leave the
;;;; state its run loop asks of a block's start: an exit that may not ends
;;;; early (an interpreted instruction that leaves), which no cell follows.
;;;; With (rec-step-pos-p) true its interpreted instructions' entries take
;;;; their place in the run as a third argument (emit.lisp, *rec-step-pos*):
;;;; a machine that counts time from the run's start knows it there, with
;;;; the run gone through several blocks.

(in-package :rec)

(defconstant +rec-max-insns+ 64)
;; Every block in the region stays in the table, so each is translated once
;; per region: a game runs hundreds of thousands of block addresses, which
;; a table indexed by address bits cannot keep apart. The slot count is the
;; host's (the register map's :slot-bits): 2^20 slots take 21 MiB, which a
;; 16 MiB i486 does not have.
(defconstant +rec-slot-bits+ (rec-slot-bits))
(defconstant +rec-slots+ (ash 1 +rec-slot-bits+))
;; at most half full, where a hit takes 1.5 probes on average; a full table
;; drops every block, as a full region does
(defconstant +rec-held-max+ (ash +rec-slots+ -1))

(defmacro define-rec-table ()
  "the block table's SoA arrays (logical +rec-slots+ elements, channel-decorrelated via core:dram-decorrelated-length)"
  (let* ((n (ash 1 (rec-slot-bits)))
         (m (rec-code-links))
         (pad-fn (and (fboundp 'dram-decorrelated-length) #'dram-decorrelated-length))
         (n64 (if pad-fn (funcall pad-fn n 8) n))
         (n32 (if pad-fn (funcall pad-fn n 4) n))
         (n8  (if pad-fn (funcall pad-fn n 1) n))
         (m32 (if pad-fn (funcall pad-fn m 4) m))
         (h (ash n -1)))
    `(progn
       (declaim (type (simple-array u64 (,n64)) *rec-tag* *rec-mask*)
                (type (simple-array u32 (,n32)) *rec-entry* *rec-cell* *rec-slot-in-head*)
                (type (simple-array u32 (,h)) *rec-held-at*)
                (type (simple-array u32 (,m32)) *rec-cell-to* *rec-cell-in-prev* *rec-cell-in-next*)
                (type (simple-array u8 (,n8)) *rec-len* *rec-hook*))
       ,@(when (fboundp 'define-aligned)
           '((define-aligned *rec-tag* 64)
             (define-aligned *rec-entry* 64)
             (define-aligned *rec-len* 64)
             (define-aligned *rec-hook* 64)
             (define-aligned *rec-mask* 64)
             (define-aligned *rec-cell* 64)
             (define-aligned *rec-cell-to* 64)
             (define-aligned *rec-slot-in-head* 64)
             (define-aligned *rec-cell-in-prev* 64)
             (define-aligned *rec-cell-in-next* 64)))
       (defparameter *rec-tag* (make-array ,n64 :element-type '(unsigned-byte 64) :initial-element 0)
         "the key (the guest address, and its mode) + 1 of the block in each slot (0: none)")
       (defparameter *rec-entry* (make-array ,n32 :element-type '(unsigned-byte 32) :initial-element 0)
         "the block's entry, an offset in the code region")
       (defparameter *rec-len* (make-array ,n8 :element-type '(unsigned-byte 8) :initial-element 0)
         "the block's guest instructions")
       (defparameter *rec-hook* (make-array ,n8 :element-type '(unsigned-byte 8) :initial-element 0)
         "1 when the block's first instruction is a hook (rec-hook-p)")
       (defparameter *rec-mask* (make-array ,n64 :element-type '(unsigned-byte 64) :initial-element 0)
         "which of the block's guest instructions are native (bit i: the i-th)")
       (defparameter *rec-cell* (make-array ,n32 :element-type '(unsigned-byte 32) :initial-element 0)
         "the link cell of the block in each slot (a guest whose blocks link)")
       (defparameter *rec-held-at* (make-array ,h :element-type '(unsigned-byte 32) :initial-element 0)
         "each slot that is not empty, once, in the order they were first filled since the last drop (the first
          *rec-held*): a drop empties these slots alone, and costs the blocks held, not the table's size")
       (defparameter *rec-cell-to* (make-array ,m32 :element-type '(unsigned-byte 32) :initial-element 0)
         "the slot + 1 of the block each link cell names, as the run loop filled it (rec-link-fill), 0 for none")
       (defparameter *rec-slot-in-head* (make-array ,n32 :element-type '(unsigned-byte 32) :initial-element 0)
         "head cell + 1 of the doubly-linked reverse-link list of cells targeting each slot, 0 for none")
       (defparameter *rec-cell-in-prev* (make-array ,m32 :element-type '(unsigned-byte 32) :initial-element 0)
         "previous cell + 1 in its target slot's reverse-link list, 0 if head or unlinked")
       (defparameter *rec-cell-in-next* (make-array ,m32 :element-type '(unsigned-byte 32) :initial-element 0)
         "next cell + 1 in its target slot's reverse-link list, 0 if tail or unlinked"))))

(define-rec-table)
(defconstant +rec-dropped-cap+ 256
  "bounded queue of dropped slots for O(1) incremental unlinking before falling back to full scan")
(declaim (type (simple-array u32 (256)) *rec-dropped-q*)
         (type u32 *rec-held* *rec-cells* *rec-gen* *rec-dropped-qn*)
         (type u8 *rec-unlinks-due* *rec-dropped-overflow*)
         (type u64 *rec-blocks* *rec-native* *rec-fallback* *rec-entered* *rec-ran* *rec-ran-native*
               *rec-resets* *rec-lock-waits* *rec-generation* *rec-unlinked*))

(defparameter *rec-dropped-q* (make-array 256 :element-type '(unsigned-byte 32) :initial-element 0)
  "slots dropped since the last rec-unlink-dropped, when *rec-dropped-overflow* is 0")
(defparameter *rec-dropped-qn* 0 "number of slots queued in *rec-dropped-q*")
(defparameter *rec-dropped-overflow* 0
  "1: more than +rec-dropped-cap+ slots dropped since last unlink; fall back to full scan")

(defparameter *rec-held* 0 "slots of the table that are not empty: its blocks, and the tombstones no block took yet")
(defparameter *rec-cells* 0 "link cells given out since the last drop")
(declaim (type u8 *rec-cells-once*))
(defparameter *rec-cells-once* 0
  "1: an exit written since the last drop links through a cell with no key test (guest.lisp's guarded call), which
   names only the block at its pc as long as no other exit takes it: until the next drop no block that took a cell
   again (*rec-cells* past +code-links+, its count wrapped) goes in (rec-full-cause 4)")
(defparameter *rec-gen* 0 "drops so far")
(defparameter *rec-unlinks-due* 0 "1: rec-drop dropped a block since the cells were last checked")
(defparameter *rec-unlinked* 0 "cells emptied because the block they named was dropped (rec-unlink-dropped)")
(defconstant +rec-count-linked+ 9 "runs that went on through a link past their first block (after lcode.lisp's counters)")
(defun rec-linked () (host-rec-count +rec-count-linked+))
(defconstant +rec-count-probed+ 12
  "exits whose cells named other blocks and that went on through the table instead (the table probe, emit.lisp)")
(defun rec-probed () (host-rec-count +rec-count-probed+))
(declaim (type u64 *rec-cleared*))
(defparameter *rec-cleared* 0 "slots a drop of every block emptied, over the run (rec-reset: the blocks held)")
(defparameter *rec-resets* 0 "times the region or the table was full and every block was dropped")
(defparameter *rec-blocks* 0 "blocks translated")
(defparameter *rec-native* 0 "guest instructions translated to native code")
(defparameter *rec-fallback* 0 "guest instructions translated to interpreter calls")
(defparameter *rec-lock-waits* 0 "translations that waited for another thread's (rec-lock)")
;; a guest through block.lisp's hooks (one host thread) counts its runs in these; a define-rec-guest
;; guest's are each host thread's own (host-rec-count-add)
(defparameter *rec-entered* 0 "blocks run")
(defparameter *rec-ran* 0 "guest instructions run by blocks")
(defparameter *rec-ran-native* 0 "of those, natively")

;; the run counters, each host thread's own (host-rec-count-add)
(defconstant +rec-count-entered+ 0 "blocks run")
(defconstant +rec-count-ran+ 1 "guest instructions run by blocks")
(defconstant +rec-count-ran-native+ 2 "of those, natively")

(defun rec-entered () (host-rec-count +rec-count-entered+))
(defun rec-ran () (host-rec-count +rec-count-ran+))
(defun rec-ran-native () (host-rec-count +rec-count-ran-native+))

(defun rec-lock ()
  "take the translation lock, counting a wait for another thread"
  (when (= (host-rec-lock) 1)
    (setq *rec-lock-waits* (+ *rec-lock-waits* 1)))
  nil)

;; why the region was emptied, the numbers at the last time of each cause (the run's summary)
(declaim (type u32 *rec-region-limit* *rec-reset-used* *rec-reset-held*)
         (type u64 *rec-resets-region* *rec-resets-table* *rec-resets-local* *rec-resets-cells*))
(defparameter *rec-region-limit* +code-size+
  "bytes of the code region the blocks may take: a reset comes when the next block would pass them (one
   block always goes in after a reset, whatever the limit)")
(defparameter *rec-resets-region* 0 "resets because a block did not fit in the region")
(defparameter *rec-resets-table* 0 "resets because the table was half full")
(defparameter *rec-resets-local* 0 "resets because a local code table was full (lcode.lisp)")
(defparameter *rec-resets-cells* 0
  "resets because a block took a link cell again while an exit with no key test lived (*rec-cells-once*)")
(defparameter *rec-reset-used* 0 "the region's bytes in use at the last reset for the region")
(defparameter *rec-reset-held* 0 "the table's blocks at the last reset for the table")

(defmacro define-rec-world ()
  "rec-stop-world and rec-resume-world: while the region is reset, every
   other host thread that runs blocks stops, through the thread machinery's
   stop-the-world (src/core/sched, loaded before the recompiler); a build without
   it runs blocks on one thread, and they do nothing"
  (let ((stop (and (find-package :sched) (find-symbol "SCHED-STOP-WORLD" :sched)))
        (resume (and (find-package :sched) (find-symbol "SCHED-RESUME-WORLD" :sched))))
    `(progn
       (defun rec-stop-world () ,(if stop `(,stop) nil) nil)
       (defun rec-resume-world () ,(if resume `(,resume) nil) nil))))

(declaim (notinline rec-stop-world rec-resume-world)) ; a machine's glue defines them again (n64.lisp)
(define-rec-world)

;; the other tables of blocks in the region (lcode.lisp's) drop theirs with
;; this one's, in the same pause of the other threads
(declaim (notinline rec-reset-others))
(defun rec-reset-others () nil)

;; the region's bytes by the kind of table that holds their blocks: in use
;; since the last reset, and made since the run began (dropped ones too)
(defconstant +rec-by-address+ 0 "blocks found by guest address (this table)")
(defconstant +rec-by-content+ 1 "blocks found by content in a guest's own memory (lcode.lisp)")
(declaim (type (simple-array (unsigned-byte 32) (2)) *rec-used-by*)
         (type (simple-array (unsigned-byte 64) (2)) *rec-made-by*))
(defparameter *rec-used-by* (make-array 2 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *rec-made-by* (make-array 2 :element-type '(unsigned-byte 64) :initial-element 0))

(defun rec-code-commit (kind)
  "the block in *rec-code* (*rec-pos* bytes) copied to the region and
   counted for KIND (+rec-by-address+ or +rec-by-content+) -> its offset"
  (declare (type u8 kind))
  (let* ((u0 (host-code-used)) (at (host-code-commit *rec-code* *rec-pos*)) (n (- (host-code-used) u0)))
    (declare (type u32 u0 at n))
    (setf (aref *rec-used-by* kind) (+ (aref *rec-used-by* kind) n)
          (aref *rec-made-by* kind) (wrap 64 (+ (aref *rec-made-by* kind) n)))
    at))

(defun rec-reset ()
  "drop every block, of every table in the region (no other thread running
   or looking up one)"
  (dotimes (k 2) (setf (aref *rec-used-by* k) 0))
  ;; every tag that is not 0 is a block's or a dropped block's tombstone (rec-drop), in a slot the list holds
  (dotimes (i *rec-held*)
    (let ((s (aref *rec-held-at* i)))
      (declare (type u32 s))
      (setf (aref *rec-tag* s) 0
            (aref *rec-slot-in-head* s) 0)))
  (dotimes (c (min *rec-cells* +code-links+))
    (setf (aref *rec-cell-to* c) 0))
  (setq *rec-cleared* (wrap 64 (+ *rec-cleared* *rec-held*)))
  (setq *rec-held* 0 *rec-cells* 0 *rec-cells-once* 0 *rec-gen* (wrap 32 (+ *rec-gen* 1))
        *rec-unlinks-due* 0 *rec-dropped-qn* 0 *rec-dropped-overflow* 0)
  (host-code-reset)
  (rec-reset-others)
  nil)

(defun rec-drop (key)
  "forget the block of KEY, if there is one: its slot becomes a tombstone
   (tag 1, the key 0's, which no guest block has), which a probe passes
   over, so the blocks after it in their probe sequence stay found, until
   another block takes the slot (rec-slot). Where several threads look
   blocks up in this table, the others are stopped (rec-stop-world): one
   that found the slot would read the fields of the block that takes it"
  (declare (type u64 key))
  (let ((slot (rec-slot key)))
    (declare (type u32 slot))
    (when (= (aref *rec-tag* slot) (wrap 64 (+ key 1)))
      (setf (aref *rec-tag* slot) 1)
      (setq *rec-unlinks-due* 1)
      (when (= *rec-dropped-overflow* 0)
        (if (< *rec-dropped-qn* +rec-dropped-cap+)
            (progn
              (setf (aref *rec-dropped-q* *rec-dropped-qn*) slot)
              (setq *rec-dropped-qn* (+ *rec-dropped-qn* 1)))
            (setq *rec-dropped-overflow* 1)))))
  nil)

(defun rec-home (key)
  "the first slot the block of KEY is probed from: a multiplicative hash of
   the key from bit (rec-slot-shift) on (the instructions' alignment), so
   that code at any stride spreads over the table"
  (declare (type u64 key))
  (ash (wrap 64 (* (ash key (- (rec-slot-shift))) #x9E3779B97F4A7C15)) (- +rec-slot-bits+ 64)))

(defun rec-slot (key)
  "the slot of the block of KEY (its guest address, and its mode:
   rec-block-begin), or the slot it would take: probing linearly from its
   home (rec-home) past other keys' blocks and tombstones (rec-drop) to its
   tag or to an empty slot. No block: the first tombstone passed, or the
   empty slot when there was none. The table is at most half full
   (+rec-held-max+, tombstones counted), so a probe ends"
  (declare (type u64 key))
  (let ((s (rec-home key))
        (tag (wrap 64 (+ key 1)))
        (free +rec-slots+))             ; the first tombstone passed, +rec-slots+ for none
    (declare (type u32 s free))
    (loop
      (let ((at (host-rec-tag *rec-tag* s)))
        (cond ((= at tag) (return s))
              ((= at 0) (return (if (= free +rec-slots+) s free)))
              ((and (= at 1) (= free +rec-slots+)) (setq free s))))
      (setq s (logand (+ s 1) (- +rec-slots+ 1))))))

(defun rec-cell-detach (cell)
  "remove CELL from its current target slot's reverse-link list, if linked"
  (declare (type u32 cell))
  (let ((to (aref *rec-cell-to* cell)))
    (declare (type u32 to))
    (unless (= to 0)
      (let ((slot (- to 1))
            (prev (aref *rec-cell-in-prev* cell))
            (next (aref *rec-cell-in-next* cell)))
        (declare (type u32 slot prev next))
        (if (= prev 0)
            (setf (aref *rec-slot-in-head* slot) next)
            (setf (aref *rec-cell-in-next* (- prev 1)) next))
        (unless (= next 0)
          (setf (aref *rec-cell-in-prev* (- next 1)) prev))
        (setf (aref *rec-cell-in-prev* cell) 0
              (aref *rec-cell-in-next* cell) 0
              (aref *rec-cell-to* cell) 0))))
  nil)

(defun rec-cell-attach (cell slot)
  "insert unlinked CELL at the head of SLOT's reverse-link list and record *rec-cell-to*"
  (declare (type u32 cell slot))
  (let ((head (aref *rec-slot-in-head* slot)))
    (declare (type u32 head))
    (setf (aref *rec-cell-in-prev* cell) 0
          (aref *rec-cell-in-next* cell) head)
    (unless (= head 0)
      (setf (aref *rec-cell-in-prev* (- head 1)) (+ cell 1)))
    (setf (aref *rec-slot-in-head* slot) (+ cell 1)
          (aref *rec-cell-to* cell) (+ slot 1)))
  nil)

(defun rec-new-cell ()
  "a link cell for the block being written, emptied"
  (let ((c (logand *rec-cells* (- +code-links+ 1))))
    (setq *rec-cells* (+ *rec-cells* 1))
    (host-code-link c +code-full+ 0 0)
    (host-code-link-probe-set c 0)
    (rec-cell-detach c)
    c))

(defun rec-new-cell-pair ()
  "two contiguous link cells for a two-way inline link cache, emptied -> the first; never wraps"
  (when (> (+ (logand *rec-cells* (- +code-links+ 1)) 2) +code-links+)
    (setq *rec-cells* (+ *rec-cells* (- +code-links+ (logand *rec-cells* (- +code-links+ 1))))))
  (let ((c (logand *rec-cells* (- +code-links+ 1))))
    (setq *rec-cells* (+ *rec-cells* 2))
    (host-code-link c +code-full+ 0 0)
    (host-code-link (+ c 1) +code-full+ 0 0)
    (host-code-link-probe-set c 0)
    (rec-cell-detach c)
    (rec-cell-detach (+ c 1))
    c))

(defun rec-new-cells (n)
  "N link cells in a row for the block being written (a local table's: one
   per instance, hosts.lisp), emptied -> the first; a row never wraps"
  (declare (type u32 n))
  (when (> (+ (logand *rec-cells* (- +code-links+ 1)) n) +code-links+)
    (setq *rec-cells* (+ *rec-cells* (- +code-links+ (logand *rec-cells* (- +code-links+ 1))))))
  (let ((c (logand *rec-cells* (- +code-links+ 1))))
    (setq *rec-cells* (+ *rec-cells* n))
    (dotimes (i n)
      (host-code-link-own (+ c i) +code-full+ 0 0 0 0)
      (rec-cell-detach (+ c i)))
    c))

(defconstant +rec-no-room+ #xFFFFFFFE "a translation's result when its block did not fit: dropped (rec-room)")
(declaim (type u8 *rec-room-cause*))
(defparameter *rec-room-cause* 0 "why the last block dropped for room did not fit (rec-full-cause)")

(defun rec-full-cause (len local)
  "why a block of LEN bytes cannot go in now: 0 it can, 1 the region (its
   blocks would pass *rec-region-limit*, or the region's size; an empty
   region takes any block), 2 the table, 3 the local code table (LOCAL 1: it
   is full), 4 the link cells: a cell given out again while an exit with no
   key test lives (*rec-cells-once*)"
  (declare (type u32 len) (type u8 local))
  (cond ((and (> (host-code-used) 0) (> (+ (host-code-used) len) (min *rec-region-limit* +code-size+))) 1)
        ((>= *rec-held* +rec-held-max+) 2)
        ((and (= *rec-cells-once* 1) (> *rec-cells* +code-links+)) 4)
        ((= local 1) 3)
        (t 0)))

(defun rec-reset-for (cause)
  "every block dropped for CAUSE (rec-full-cause), counted with its numbers"
  (declare (type u8 cause))
  (cond ((= cause 1) (setq *rec-resets-region* (+ *rec-resets-region* 1) *rec-reset-used* (host-code-used)))
        ((= cause 2) (setq *rec-resets-table* (+ *rec-resets-table* 1) *rec-reset-held* *rec-held*))
        ((= cause 4) (setq *rec-resets-cells* (+ *rec-resets-cells* 1)))
        (t (setq *rec-resets-local* (+ *rec-resets-local* 1))))
  (setq *rec-resets* (+ *rec-resets* 1))
  (rec-reset))

(defun rec-say-cache ()
  "the code cache's lines of a run's summary: the resets by cause with the
   numbers of the last of each, when there was one, and the room in use at
   the end, which tells a run with no reset how near one it came"
  (unless (= *rec-resets* 0)
    (host-write-string "run: code cache resets: region full ") (host-write-udec *rec-resets-region*)
    (host-write-string " (at the last, ") (host-write-udec (floor *rec-reset-used* 1024))
    (host-write-string " KiB used of ") (host-write-udec (floor (min *rec-region-limit* +code-size+) 1024))
    (host-write-string "), table full ") (host-write-udec *rec-resets-table*)
    (host-write-string " (") (host-write-udec *rec-reset-held*) (host-write-string " blocks of ")
    (host-write-udec +rec-held-max+) (host-write-string "), a local code table full ")
    (host-write-udec *rec-resets-local*)
    (unless (= *rec-resets-cells* 0)
      (host-write-string ", link cells taken again ") (host-write-udec *rec-resets-cells*))
    (host-newline))
  (host-write-string "run: code cache at the end: region ") (host-write-udec (floor (host-code-used) 1024))
  (host-write-string " KiB used of ") (host-write-udec (floor (min *rec-region-limit* +code-size+) 1024))
  (host-write-string " (blocks found by address ") (host-write-udec (floor (aref *rec-used-by* +rec-by-address+) 1024))
  (host-write-string " KiB, by content ") (host-write-udec (floor (aref *rec-used-by* +rec-by-content+) 1024))
  (host-write-string " KiB), table ") (host-write-udec *rec-held*) (host-write-string " blocks of ")
  (host-write-udec +rec-held-max+) (host-newline)
  (host-write-string "run: code made in the run, dropped blocks too: found by address ")
  (host-write-udec (floor (aref *rec-made-by* +rec-by-address+) 1024))
  (host-write-string " KiB, by content ") (host-write-udec (floor (aref *rec-made-by* +rec-by-content+) 1024))
  (host-write-string " KiB") (host-newline)
  nil)

(defun rec-no-room-p (len local)
  "the translation lock held: can a block of LEN bytes (LOCAL as
   rec-full-cause's) not go in? Then the translation drops it, its cause kept
   for rec-room"
  (declare (type u32 len) (type u8 local))
  (let ((c (rec-full-cause len local)))
    (declare (type u8 c))
    (if (= c 0) nil (progn (setq *rec-room-cause* c) t))))

(defun rec-room (gen cause)
  "after a translation dropped its block for CAUSE (rec-full-cause), the
   table at generation GEN: every other host thread that runs blocks stops
   (rec-stop-world), and every block is dropped unless a reset came since.
   Never under the translation lock, which a thread the stop waits for may
   be waiting for; and the block is not kept across it, as *rec-code* is the
   next translation's. The lookup then translates it again"
  (declare (type u32 gen) (type u8 cause))
  (rec-stop-world)
  (rec-lock)
  (when (= *rec-gen* gen) (rec-reset-for cause))
  (host-rec-unlock)
  (rec-resume-world)
  nil)

(declaim (type u8 *rec-stale* *rec-gone-all*) (type u32 *rec-gone-n* *rec-told*) (type u64 *rec-lines-gone*)
         (type (simple-array u64 (64)) *rec-gone-at*) (type (simple-array u64 (16)) *rec-made-at*)
         (type (simple-array u8 (16)) *rec-made-stale*))
;; Two threads may tell of code that went at once, each under a lock of its own (the OS's, the translation lock), so
;; both only ever write 1, *REC-GONE-ALL* before *REC-STALE*, and the drop alone writes 0, the world stopped
(defparameter *rec-stale* 0 "1: blocks wait to be dropped before the next run: those of some lines, or every one")
(defparameter *rec-gone-all* 0 "1: every one of them, as guest code went that no line names (REC-CODE-GONE)")
(defconstant +rec-gone-max+ 64 "the lines that may wait for a drop; one more, and every block is dropped")
(defparameter *rec-gone-at* (make-array 64 :element-type '(unsigned-byte 64) :initial-element 0)
  "the lines that wait for the drop of their blocks, by their first address")
(defparameter *rec-gone-n* 0 "how many wait")
(defparameter *rec-lines-gone* 0 "lines of guest code whose blocks were dropped for new code")
(defparameter *rec-told* 0 "how many times REC-CODE-LINE-GONE was told of a line, held by a block or not")

;; A translation holds no lock while it reads the guest's code. It is entered here before (REC-MAKING), and a line
;; told of meanwhile marks those it reaches; with the lock, as the block is put in, one that was marked is done again
;; (REC-MADE). One with no place left here is done again when any line was told of. A guest that names no lines
;; (DEFINE-REC-LINES-GONE) is never told, and enters nothing
(defconstant +rec-made-max+ 16 "the translations under way at once that have a place")
(defparameter *rec-made-at* (make-array 16 :element-type '(unsigned-byte 64) :initial-element 0)
  "the address each is made of, plus one; 0: the place is free")
(defparameter *rec-made-stale* (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0)
  "1: a line that it may have read was told of since")
(declaim (notinline rec-making rec-made))
(defun rec-making (pc)
  "a translation of the block at PC begins -> what REC-MADE is given at its end"
  (declare (type u64 pc) (ignore pc))
  0)
(defun rec-made (pc place)
  "the translation of the block at PC ended, the translation lock held -> 1 when it may have read code that is old now"
  (declare (type u64 pc place) (ignore pc place))
  0)

(defun rec-code-gone ()
  "guest code went that no line names (an OS's OS-CODE-GONE, under whatever lock it holds): every block is dropped
   before the next run"
  (setq *rec-gone-all* 1)
  (setq *rec-stale* 1)
  nil)

(defmacro rec-line-from (at ib)
  "the lowest address a block with an instruction at AT or later can start at: a block has at most
   +REC-MAX-INSNS+ instructions of IB bytes"
  `(if (> ,at ,(* ib +rec-max-insns+)) (- ,at ,(* ib (- +rec-max-insns+ 1))) 0))

(defmacro rec-line-blocks ((slot key at bytes ib) &body body)
  "BODY for each block that holds an instruction of the BYTES bytes at AT, SLOT its slot and KEY its address"
  `(let ((from (rec-line-from ,at ,ib)) (end (wrap 64 (+ ,at ,bytes))))
     (declare (type u64 from end))
     (loop for ,key of-type u64 from from below end by ,ib
           do (let ((,slot (rec-slot ,key)))
                (declare (type u32 ,slot))
                (when (and (= (host-rec-tag *rec-tag* ,slot) (wrap 64 (+ ,key 1)))
                           (> (wrap 64 (+ ,key (* ,ib (aref *rec-len* ,slot)))) ,at))
                  ,@body)))))

(defmacro define-rec-lines-gone (bytes ib)
  "(REC-CODE-LINE-GONE EA) and (REC-DROP-LINES) for a guest whose program tells of its new code itself, by an
   instruction cache line of BYTES bytes, its instructions IB bytes, its blocks found by their address alone"
  `(progn
     (defun rec-making (pc)
       (declare (type u64 pc))
       (rec-lock)
       (let ((place (logior (ash (the u64 *rec-told*) 8) +rec-made-max+)))      ; none free: the count told so far
         (declare (type u64 place))
         (dotimes (i +rec-made-max+)
           (when (= (aref *rec-made-at* i) 0)
             (setf (aref *rec-made-at* i) (wrap 64 (+ pc 1)) (aref *rec-made-stale* i) 0)
             (setq place i)
             (return)))
         (host-rec-unlock)
         place))

     (defun rec-made (pc place)
       (declare (type u64 pc place) (ignore pc))
       (let ((i (logand place #xFF)))
         (declare (type u32 i))
         (if (= i +rec-made-max+)
             (if (= (wrap 32 (ash place -8)) *rec-told*) 0 1)
             (progn (setf (aref *rec-made-at* i) 0)
                    (aref *rec-made-stale* i)))))

     (defun rec-code-line-gone (ea)
       "the code of the line that holds EA may have changed: when a block holds some of it, the line waits for the
        drop before the next run (REC-DROP-STALE); else nothing is dropped. The translation lock is held, so a block
        whose translation read the old code is in the table by now, or is marked and not put in (REC-MADE). Called
        from a block: the block must be left when *REC-STALE* is not 0"
       (declare (type u64 ea))
       (let ((at (logand ea ,(lognot (- bytes 1)))) (held 0))
         (declare (type u64 at) (type u8 held))
         (rec-lock)
         (setq *rec-told* (wrap 32 (+ *rec-told* 1)))
         (dotimes (i +rec-made-max+)
           (let ((made (aref *rec-made-at* i)))
             (declare (type u64 made))
             (when (and (/= made 0) (>= (- made 1) (rec-line-from at ,ib)) (< (- made 1) (wrap 64 (+ at ,bytes))))
               (setf (aref *rec-made-stale* i) 1))))
         (rec-line-blocks (slot key at ,bytes ,ib) (setq held 1))
         (when (= held 1)
           (if (< *rec-gone-n* +rec-gone-max+)
               (progn (setf (aref *rec-gone-at* *rec-gone-n*) at)
                      (setq *rec-gone-n* (+ *rec-gone-n* 1))
                      (setq *rec-stale* 1))
               (rec-code-gone)))
         (host-rec-unlock))
       nil)

     (defun rec-drop-lines ()
       "the blocks of the lines that wait dropped, and every cell that names one emptied (the other host threads
        stopped, the translation lock held): the run loops fill cells with no list of who names whom, so the cells
        given out are looked through, once for all the lines, from the lowest to the highest. A cell that names a
        block between them that stays is emptied too, and the next run fills it again"
       (let ((low #xFFFFFFFFFFFFFFFF) (high 0))
         (declare (type u64 low high))
         (dotimes (i *rec-gone-n*)
           (let ((at (aref *rec-gone-at* i)))
             (declare (type u64 at))
             (rec-line-blocks (slot key at ,bytes ,ib)
               (rec-drop key))
             (setq low (min low (rec-line-from at ,ib)) high (max high (wrap 64 (+ at ,bytes)))
                   *rec-lines-gone* (+ *rec-lines-gone* 1))))
         (host-code-unlink low high (min *rec-cells* +code-links+)))
       (rec-unlink-dropped)
       nil)))

(declaim (notinline rec-drop-lines))
(defun rec-drop-lines () "a guest that names no lines (DEFINE-REC-LINES-GONE) has none to drop" nil)

(defun rec-drop-stale ()
  "every block dropped, as rec-room drops them (the other host threads stopped, the translation lock held), when
   guest code went since the last drop, or the blocks of the lines that wait (REC-CODE-LINE-GONE). The table is
   keyed by address alone and the exits' cells link blocks by address: a block of code that went, or a cell into
   it, would run in place of the code that comes to the same addresses later (a PRX unloaded, ldr:ro's next NRO
   there)"
  (rec-stop-world)
  (rec-lock)
  (unless (= *rec-stale* 0)              ; another thread that saw it too may have dropped them by now
    (if (= *rec-gone-all* 1) (rec-reset) (rec-drop-lines))
    (setq *rec-stale* 0 *rec-gone-all* 0 *rec-gone-n* 0))
  (host-rec-unlock)
  (rec-resume-world)
  nil)

(defun rec-commit-block (key n entry mask &optional (cell 0) (hook 0))
  "the block just written in *rec-code* (*rec-pos* bytes, ENTRY its entry
   in them) for the N guest instructions of KEY (its address, and its mode:
   rec-block-begin), MASK its native ones, CELL its link cell (0, a guest
   through block.lisp's hooks: none), HOOK 1 when the block starts with a
   hook: copied to the region and put in the table, its tag last -> its slot,
   or +rec-no-room+ when the region or the table is full (the translation lock held)"
  (declare (type u64 key mask) (type u32 n entry cell) (type u8 hook))
  (if (= *rec-aot* 1)
      (rec-aot-commit key n entry mask)
      (rec-commit-region key n entry mask cell hook)))

;; the ahead-of-time object's commit (aot.lisp redefines it): no object in a build without it
(declaim (notinline rec-aot-commit))
(defun rec-aot-commit (key n entry mask)
  (declare (type u64 key mask) (type u32 n entry) (ignore key n entry mask))
  +rec-no-room+)

;; a guest that keeps words of its own beside a block (a32.lisp's fetch costs) defines this again, to empty them
(declaim (notinline rec-slot-filled))
(defun rec-slot-filled (slot) "another block went into SLOT" (declare (type u32 slot) (ignore slot)) nil)

(defun rec-commit-region (key n entry mask cell hook)
  "rec-commit-block's work in the code region. The block may take a dropped one's slot (rec-slot): the cells that
   still name the dropped one are emptied first, as rec-unlink-dropped tells it by its tombstone"
  (declare (type u64 key mask) (type u32 n entry cell) (type u8 hook))
  (if (rec-no-room-p *rec-pos* 0)
      +rec-no-room+
      (let ((at (progn (rec-unlink-dropped) (rec-bytes-block key) (rec-code-commit +rec-by-address+)))
            (slot (rec-slot key)))
        (declare (type u32 at slot))
        (setf (aref *rec-entry* slot) (+ at entry)
              (aref *rec-len* slot) n
              (aref *rec-hook* slot) hook
              (aref *rec-mask* slot) mask
              (aref *rec-cell* slot) cell)
        (when (= (aref *rec-tag* slot) 0) ; a tombstone's slot is in the list already
          (setf (aref *rec-held-at* *rec-held*) slot)
          (setq *rec-held* (+ *rec-held* 1)))
        (rec-slot-filled slot)
        (host-rec-tag-set *rec-tag* slot (wrap 64 (+ key 1)))
        (setq *rec-blocks* (+ *rec-blocks* 1))
        slot)))

(defmacro rec-link-ways-host ()
  "REC-LINK-WAYS on 64-bit hosts, 1 on IA-32 (decided at compile time from the host register map)"
  (if (rec-i386-p) 1 '(rec-link-ways)))

(defmacro rec-link-known-host-p ()
  "true on 64-bit hosts whose rec-emit-link supports *rec-link-known* single-target exits, nil on IA-32"
  (not (rec-i386-p)))

;;; ---- the prefix exit: a block that stops before any of its instructions ----------------------------------------
;;; A run loop whose budget is its machine's time (the next event) enters a block only where the block's
;;; instructions end before the budget does, and steps the interpreter otherwise. Where every native instruction of
;;; a guest costs its machine the same time, a block need not fit whole: it may run as many of its instructions as
;;; end before the budget and stop there, its state exact. A machine's glue declares that cost:
;;;
;;;   (define-rec-prefix-exit STATE :cost FORM)
;;;
;;; STATE the guest's state, FORM the time each native instruction costs (the Mega Drive's: one bus cycle). It
;;; defines (rec-prefix-exit-p) true and (rec-fit budget): the instructions of that cost that end before BUDGET of
;;; the time passes. Its blocks then take a third argument, the instructions they may run (host-code-run-upto),
;;; kept in their frame; before each instruction past the first a test compares it with the instructions run, and
;;; where they are all, a stub after the block's end stores the aliases written so far, sets pc and npc to the
;;; instruction's address and leaves with that count. A guest may declare it only when a block may stop at any of
;;; its instructions with nothing but its aliases left to store: none of its blocks leaves fields out between its
;;; instructions (dead fields, DEFINE-REC-FIELDS-BACKWARD below) and it has no delay slot (DEFCONTROL :delay); its
;;; host layer must write the test (REC-PREFIX-EXIT-HOST-P: x86-64's).
;;; The stubs' bytes count in REC-ROOM-P (guest.lisp), and a block with prefix exits ends before an instruction
;;; that might not fit with them. A block that links (rec-links-p) has none yet: its frame holds the chain record instead.

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *rec-prefix-declared* nil "the state DEFINE-REC-PREFIX-EXIT was given, nil before it")
  (defvar *rec-fields-elided* nil "true once a glue's DEFINE-REC-FIELDS-BACKWARD was expanded"))

(declaim (notinline rec-prefix-exit-p rec-prefix-room-p))
(defun rec-prefix-exit-p ()
  "may the guest through the hooks leave its blocks before any of their instructions? A machine's glue says so
   with DEFINE-REC-PREFIX-EXIT (above)"
  nil)

(defun rec-prefix-room-p ()
  "is there room for one more instruction of a block with prefix exits, the block's end and their stubs? The
   declaration makes it guest.lisp's REC-ROOM-P (a build of a guest through the hooks alone may have no guest.lisp);
   asked of a block with prefix exits only"
  t)

(defmacro define-rec-prefix-exit (state &key cost)
  "the guest through the hooks whose state is STATE has prefix exits (above), each native instruction costing its
   machine COST (a form) of the time its run loop counts"
  (when *rec-fields-elided*
    (error "define-rec-prefix-exit: ~S's blocks leave dead fields out (define-rec-fields-backward)" state))
  (let ((delay (getf (find-control state) :delay 0)))
    (unless (eql delay 0)
      (error "define-rec-prefix-exit: ~S has a delay slot (DEFCONTROL :delay ~S)" state delay)))
  (unless cost
    (error "define-rec-prefix-exit: ~S gives no :cost (the time a native instruction costs)" state))
  (unless (and (fboundp 'rec-prefix-exit-host-p) (rec-prefix-exit-host-p))
    (error "define-rec-prefix-exit: ~S: the host ~S writes no prefix exit's test (rec-emit-fit-test)" state
           (rec-host-key)))
  (setq *rec-prefix-declared* state)
  `(progn
     (defun rec-prefix-exit-p () t)
     (defun rec-prefix-room-p () (rec-room-p))
     (defun rec-fit (budget)
       "the native instructions, each its machine's COST, that end before BUDGET of its time passes: at most a
        block's"
       (declare (type u64 budget))
       (let ((n (if (= budget 0) 0 (floor (- budget 1) ,cost))))
         (declare (type u64 n))
         (if (> n +rec-max-insns+) +rec-max-insns+ n)))))

(declaim (type (simple-array u32 (#.+rec-max-insns+)) *rec-prefix-jump* *rec-prefix-ran* *rec-prefix-vdirty*)
         (type (simple-array u64 (#.+rec-max-insns+)) *rec-prefix-pc* *rec-prefix-dirty*))
(define-tls *rec-prefix-jump* *rec-prefix-ran* *rec-prefix-pc* *rec-prefix-dirty* *rec-prefix-vdirty*)
(defparameter *rec-prefix-jump* (make-array +rec-max-insns+ :element-type 'u32 :initial-element 0)
  "each prefix exit's test: where its jump's displacement ends")
(defparameter *rec-prefix-ran* (make-array +rec-max-insns+ :element-type 'u32 :initial-element 0)
  "the instructions run before it")
(defparameter *rec-prefix-pc* (make-array +rec-max-insns+ :element-type 'u64 :initial-element 0)
  "the guest address of the instruction it leaves before")
(defparameter *rec-prefix-dirty* (make-array +rec-max-insns+ :element-type 'u64 :initial-element 0)
  "the aliases written and not stored there (*rec-dirty*)")
(defparameter *rec-prefix-vdirty* (make-array +rec-max-insns+ :element-type 'u32 :initial-element 0)
  "the vector aliases written and not stored there (*rec-vdirty*)")

(defun rec-prefix-check (at i)
  "before instruction I of the block (I > 0), at guest address AT: the host's test of the instructions the block may
   run (rec-emit-fit-test), whose jump goes to the stub REC-PREFIX-STUBS writes for it"
  (declare (type u64 at) (type u32 i))
  (let ((k *rec-prefix-n*))
    (declare (type u32 k))
    (setf (aref *rec-prefix-jump* k) (rec-emit-fit-test i)
          (aref *rec-prefix-ran* k) i
          (aref *rec-prefix-pc* k) at
          (aref *rec-prefix-dirty* k) *rec-dirty*
          (aref *rec-prefix-vdirty* k) *rec-vdirty*)
    (setq *rec-prefix-n* (+ k 1)))
  nil)

(defun rec-prefix-stubs ()
  "after the block's end, the stub of each of its prefix exits: the aliases its test found written stored, pc and
   npc the address of the instruction it leaves before, the instructions before it run"
  (dotimes (k *rec-prefix-n*)
    (rec-patch-rel32 (aref *rec-prefix-jump* k))
    (setq *rec-dirty* (aref *rec-prefix-dirty* k) *rec-vdirty* (aref *rec-prefix-vdirty* k))
    (rec-flush-dirty)
    (rec-store-pc (rec-pc-off) (aref *rec-prefix-pc* k))
    (rec-store-pc (rec-npc-off) (aref *rec-prefix-pc* k))
    (rec-exit-with (aref *rec-prefix-ran* k)))
  (setq *rec-prefix-n* 0)
  nil)

(defun rec-prefix-links (pc)
  "say that the block at PC links (rec-links-p) while its guest has prefix exits, whose count would take the chain
   record's place in its frame, and stop the run: an index past *rec-prefix-jump*'s end, as rec-scratch-exhausted
   does (lowered code has no other error)"
  (declare (type u64 pc))
  (host-write-string "rec: the block at ") (host-write-hex pc 16)
  (host-write-string " links (rec-links-p) and its guest has prefix exits (define-rec-prefix-exit): no block has both")
  (host-newline)
  (setf (aref *rec-prefix-jump* (+ +rec-max-insns+ *rec-chain*)) 0)
  nil)

(defun rec-prefix-stub-bytes ()
  "the most bytes one prefix exit's stub takes: at most 15 a form, the aliases' and the vector aliases' stores, pc
   and npc (two forms each), the count and the jump"
  (* 15 (+ *rec-nalias* *rec-valias-n* 6)))

(defun rec-translate-key (pc key &optional (drop 1))
  "translate the block at guest address PC, in the guest's mode KEY (its
   instruction set, its static state: rec-block-begin) -> its slot. A block
   that does not fit: with DROP 1 (one thread) every block is dropped and
   it goes in; with 0 -> +rec-no-room+, for the caller to drop them under no
   lock (rec-room: another thread may run blocks) and translate again"
  (declare (type u64 pc key) (type u8 drop))
  (let ((n 0) (end nil) (at pc))
    (declare (type u32 n) (type u64 at))
    ;; pass 1: the block's extent and its register uses (set the guest context before clearing *rec-uses*)
    (rec-block-begin key)
    (dotimes (g *rec-gprs-held*) (setf (aref *rec-uses* g) 0))
    (setq *rec-temps-max* 0 *rec-pool-reads* 0)
    (rec-vbegin-block)
    (loop
      (when (or end (>= n +rec-max-insns+)) (return))
      (let ((insn (rec-fetch at)))
        (cond
          ;; a branch with a delay slot the block holds: it and its slot end the block
          ((and (rec-delay-branch-p at insn) (<= (+ n 2) +rec-max-insns+)
                (let* ((sa (wrap 64 (+ at (rec-insn-bytes insn)))) (slot (rec-fetch sa)))
                  (not (or (rec-outside-p slot) (rec-hook-p slot) (rec-delay-branch-p sa slot)))))
           (dotimes (k 2)
             (let ((w (rec-fetch at)))
               (setq *rec-insn-pc* at)
               (rec-count-one w)
               (rec-insn-done w 0)
               (setq at (wrap 64 (+ at (rec-insn-bytes w))) n (+ n 1))))
           (setq end t))
          ((or (and (> n 0) (rec-hook-p insn)) (rec-outside-p insn))
           (setq end t))                ; a hook starts its own block; no block holds an outside one
          (t
           (setq *rec-insn-pc* at)
           (rec-count-one insn)
           (setq end (rec-ends-block-p insn))
           (rec-insn-done insn 0)
           (setq at (wrap 64 (+ at (rec-insn-bytes insn))) n (+ n 1))))))
    (setq n (rec-block-counted n))
    (rec-choose-hot)
    ;; pass 2: the code; a linking guest's block takes a cell, which its normal end jumps through; a guest with
    ;; prefix exits tests before each instruction past the first whether the block may run it
    (rec-block-begin key)
    (setq *rec-chain* (if (rec-links-p) 1 0) *rec-step-pos* (if (rec-step-pos-p) 1 0)
          *rec-chain-guard* -1 *rec-cell-per-inst* 0
          *rec-link-probe* (if (and (= *rec-chain* 1) (rec-link-probe-p)) 1 0)
          *rec-probe-room* (if (and (= *rec-link-probe* 1) end) 1 0)
          *rec-link-ways* (if (= *rec-chain* 1) (rec-link-ways-host) 1)
          *rec-prefix-exit* (if (rec-prefix-exit-p) 1 0) *rec-prefix-n* 0)
    (when (and (= *rec-prefix-exit* 1) (= *rec-chain* 1)) (rec-prefix-links pc))
    (when (= *rec-link-probe* 1)
      (if (= drop 0) (rec-probe-stub-ensure-locked) (rec-probe-stub-ensure)))
    (let ((entry (rec-emit-prologue)) (mask 0) (cell 0) (i 0))
      (declare (type u64 mask) (type u32 cell i))
      (setq at pc)
      (loop
        ;; with prefix exits, the block ends before an instruction that might not fit with their stubs
        (when (or (>= i n) (and (> i 0) (= *rec-prefix-exit* 1) (not (rec-prefix-room-p)))) (return))
        (let ((insn (rec-fetch at)))
          (when (and (> i 0) (= *rec-prefix-exit* 1)) (rec-prefix-check at i))
          (rec-begin-insn)
          (setq *rec-insn-pc* at *rec-insn-index* i *rec-native-before* (logcount mask))
          (if (rec-emit-one at i insn)
              (progn (setq *rec-native* (+ *rec-native* 1) mask (logior mask (ash 1 i)))
                     (rec-insn-done insn 0))
              (progn (setq *rec-fallback* (+ *rec-fallback* 1))
                     (rec-insn-done insn 1)))
          (setq at (wrap 64 (+ at (rec-insn-bytes insn)))))
        (setq i (+ i 1)))
      (setq n i)
      (rec-block-end-sync at)
      (let ((end-pc (rec-block-end-pc at)))
        (when (= *rec-chain* 1)
          (let ((known (and (rec-link-known-host-p) (rec-link-pc-only-p)
                            (or (and (not end-pc) (= *rec-npc-set* 0))
                                (= *rec-exit-ntargets* 1)))))
            (setq cell (if (or known (/= *rec-link-ways* 2)) (rec-new-cell) (rec-new-cell-pair)))
            (when known (setq *rec-cells-once* 1))))
        (setq *rec-cell-now* cell *rec-native-before* (logcount mask))
        (rec-emit-end at n end-pc (rec-chain-cost pc n)))
      (when (= *rec-chain* 1)
        (host-code-link-probe-set cell *rec-exit-probes*))
      (rec-prefix-stubs)
      ;; one thread: a block that does not fit drops the others, and goes in; a linking one takes a cell again,
      ;; the drop giving the one its code names to the next block
      (let ((slot (rec-commit-block key n entry mask cell)))
        (when (and (= slot +rec-no-room+) (= drop 1))
          (rec-reset-for (rec-full-cause *rec-pos* 0))
          (when (= *rec-chain* 1)
            (setq cell (if (or (= *rec-blk-known* 1) (/= *rec-link-ways* 2)) (rec-new-cell) (rec-new-cell-pair)))
            (when (= *rec-blk-known* 1) (setq *rec-cells-once* 1))
            (rec-cell-repatch cell)
            (host-code-link-probe-set cell *rec-exit-probes*))
          (setq slot (rec-commit-block key n entry mask cell)))
        (when (and (/= slot +rec-no-room+) (= *rec-chain* 1) (rec-link-probe-p) (> *rec-blk-exit-n* 0))
          (rec-prelink-static cell *rec-blk-exit-n* *rec-blk-exit-t0* *rec-blk-exit-t1*
                              (if (= *rec-blk-known* 1) 1 *rec-link-ways*) 1))
        slot))))

(defun rec-count-run (slot n)
  "count a run of block SLOT that ran N guest instructions (the first N)"
  (declare (type u32 n))
  (host-rec-count-add +rec-count-entered+ 1)
  (host-rec-count-add +rec-count-ran+ n)
  (host-rec-count-add +rec-count-ran-native+
                      (logcount (if (>= n 64)
                                    (aref *rec-mask* slot)
                                    (logand (aref *rec-mask* slot) (- (ash 1 n) 1)))))
  n)

(defun rec-lookup-key (pc key)
  "the slot of the block at PC in the guest's mode KEY, translated if need be"
  (declare (type u64 pc key))
  (let ((slot (rec-slot key)))
    (if (= (aref *rec-tag* slot) (wrap 64 (+ key 1)))
        slot
        (rec-translate-key pc key))))

(declaim (notinline rec-lookup)) ; a define-rec-guest guest makes its own (ppcx86.lisp)
(defun rec-lookup (pc)
  "the slot of the block at PC (a guest of one mode through the hooks: the
   key is the address; a define-rec-guest guest named rec makes its own)"
  (declare (type u64 pc))
  (rec-lookup-key pc pc))


;;; ---- links between a hook guest's blocks (the file's header) --------------------------------------

(declaim (notinline rec-links-p rec-link-ways rec-step-pos-p))
(defun rec-links-p ()
  "do the blocks of the guest through the hooks link? Its machine's glue redefines it (the file's header)"
  nil)

(defun rec-link-ways ()
  "inline link cache ways per exit for a linking hook guest (1 or 2; 64-bit hosts only). A machine that follows a
   run through its cells afterwards, as the PS1's REC-ACCOUNT does, must have one: nothing says which way was taken"
  1)

(declaim (notinline rec-link-probe-p))
(defun rec-link-probe-p ()
  "do the linked exits of the guest through the hooks probe the table where their cells name other blocks
   (hosts.lisp, the table probe)? Its machine's glue redefines it to true where the run loop's key is the pc, its
   budget is instructions (rec-chain-cost) and it enters any block the table holds at a normal end's pc"
  nil)

(defun rec-step-pos-p ()
  "do its interpreted instructions' entries take their place in the run (the file's header)?"
  nil)

(declaim (notinline rec-chain-cost))
(defun rec-chain-cost (pc n)
  "the share of a run's budget the block of N instructions at PC takes, which a link to it needs (rec-link-after's
   NEED) and its normal end takes from what is left: N, or the time its machine counts it in (a glue redefines it)"
  (declare (type u64 pc) (type u32 n) (ignore pc))
  n)

(defun rec-link-fill (cell slot pc need)
  "cell CELL, an exit's, names the block in SLOT at guest address PC (or its key), which a run goes on into when
   NEED is at most what is left of its budget
   (hosts.lisp); never a block of no instructions, whose exit would go on
   into itself with nothing run. One host thread runs the guest's blocks and reads their cells, so a cell that
   names another block is emptied first: once another host thread runs blocks of its own, host-code-link keeps
   a filled cell's block, and *rec-cell-to*, which rec-unlink-dropped reads, must name what the cell names.
   The exit compares the cell's address with the guest's pc. Where a key is more than the address
   (rec-link-pc-only-p nil: A32's T bit), the guest's own link guard has compared the whole key, and the cell
   holds the address alone: with the mode's bits it would equal no pc, and no exit into that mode would link.
   Where the exit compares the pc with a context in it (rec-link-ctx-p), PC is that value, kept whole"
  (declare (type u32 cell slot need) (type u64 pc))
  (unless (or (rec-link-pc-only-p) (rec-link-ctx-p)) (setq pc (wrap 32 pc)))
  (unless (= (aref *rec-len* slot) 0)
    (let ((to (aref *rec-cell-to* cell)))
      (declare (type u32 to))
      (if (= to (+ slot 1))
          (host-code-link cell (aref *rec-entry* slot) pc need)
          (progn
            (unless (= to 0)
              (host-code-link cell +code-full+ 0 0)
              (rec-cell-detach cell))
            (host-code-link cell (aref *rec-entry* slot) pc need)
            (rec-cell-attach cell slot)))))
  nil)

(defun rec-prelink-slot (target)
  "if a live chainable block (nonzero key, tag matches, hook 0, len > 0) already occupies TARGET in
   block.lisp's table, return its slot; else +code-full+"
  (declare (type u64 target))
  (if (= target 0)
      +code-full+
      (let ((s (rec-slot target)))
        (declare (type u32 s))
        (if (and (= (host-rec-tag *rec-tag* s) (wrap 64 (+ target 1)))
                 (= (aref *rec-hook* s) 0)
                 (> (aref *rec-len* s) 0))
            s
            +code-full+))))

(defun rec-prelink-bind (cell slot target attach)
  "link CELL to block SLOT at TARGET (recording reverse-link edges when ATTACH is 1, else atomic CAS fill)"
  (declare (type u32 cell slot) (type u64 target) (type u8 attach))
  (if (= attach 1)
      (rec-link-fill cell slot target (aref *rec-len* slot))
      (host-code-link cell (aref *rec-entry* slot) target (aref *rec-len* slot)))
  nil)

(defun rec-prelink-static (cell ntargets t0 t1 ways attach)
  "pre-link static exit target(s) already present in block.lisp's table at commit time (under rec-lock).
   For 2-target exits with WAYS = 2, if only one target is compiled yet, place it in Way 0 so Way 0 is
   never left empty while Way 1 holds a block"
  (declare (type u32 cell) (type u8 ntargets ways attach) (type u64 t0 t1))
  (cond
    ((= ntargets 1)
     (let ((s0 (rec-prelink-slot t0)))
       (declare (type u32 s0))
       (unless (= s0 +code-full+)
         (rec-prelink-bind cell s0 t0 attach))))
    ((= ntargets 2)
     (let ((s0 (rec-prelink-slot t0))
           (s1 (rec-prelink-slot t1)))
       (declare (type u32 s0 s1))
       (cond
         ((and (/= s0 +code-full+) (/= s1 +code-full+))
          (rec-prelink-bind cell s0 t0 attach)
          (when (= ways 2)
            (rec-prelink-bind (+ cell 1) s1 t1 attach)))
         ((/= s0 +code-full+)
          (rec-prelink-bind cell s0 t0 attach))
         ((/= s1 +code-full+)
          (rec-prelink-bind cell s1 t1 attach))))))
  nil)

;; the exit the last run returned from, which the next run's block fills: one host thread runs a hook guest's
;; blocks, so it is kept here, where a define-rec-guest guest keeps it per host thread (host-rec-pending-set)
(declaim (type u32 *rec-pend-cell* *rec-pend-gen*) (type u64 *rec-pend-pc*))
(defparameter *rec-pend-cell* +code-full+ "the cell of the exit the last run returned from, +code-full+ for none")
(defparameter *rec-pend-pc* 0 "the guest's pc (key) that exit left it at")
(defparameter *rec-pend-gen* 0 "the drops of every block so far then (*rec-gen*)")

(defun rec-link-after (pc slot need)
  "the run at PC (its key, as rec-link-fill takes it), its first block in SLOT (NEED its share of a run's
   budget), follows the exit the last run returned from: that exit's cell names this block, unless every block
   was dropped in between. The exit is the one rec-count-chain kept, used once"
  (declare (type u64 pc) (type u32 slot need))
  (let ((cell *rec-pend-cell*))
    (when (and (/= cell +code-full+) (= pc *rec-pend-pc*) (= *rec-pend-gen* *rec-gen*))
      (rec-link-fill cell slot pc need)))
  (setq *rec-pend-cell* +code-full+)
  nil)

(defun rec-link-forget ()
  "the run loop went on otherwise than into a block (a step): the exit the last run returned from fills no cell"
  (setq *rec-pend-cell* +code-full+)
  nil)

(defun rec-count-chain (len n pc)
  "count a linked run whose first block has LEN instructions, which ran N in all and left the guest at PC: the
   cell it returned from is the next run's to fill (rec-link-after) -> N"
  (declare (type u32 len n) (type u64 pc))
  (host-rec-count-add +rec-count-entered+ 1)
  (when (> n len) (host-rec-count-add +rec-count-linked+ 1))
  (host-rec-count-add +rec-count-ran+ n)
  (host-rec-count-add +rec-count-ran-native+ (host-code-chain-native))
  (host-rec-count-add +rec-count-probed+ (host-code-chain-probed))
  (setq *rec-pend-cell* (host-code-last-cell) *rec-pend-pc* pc *rec-pend-gen* *rec-gen*)
  n)

(defun rec-unlink-dropped ()
  "every cell that names a block rec-drop dropped emptied, before the next run would go on into its old code:
   walks each dropped slot's reverse-link list in O(in-degree) when within +rec-dropped-cap+, falling back to a
   full cell scan on overflow"
  (unless (= *rec-unlinks-due* 0)
    (if (= *rec-dropped-overflow* 0)
        (dotimes (i *rec-dropped-qn*)
          (let* ((slot (aref *rec-dropped-q* i))
                 (head (aref *rec-slot-in-head* slot)))
            (declare (type u32 slot head))
            (setf (aref *rec-slot-in-head* slot) 0)
            (loop
              (when (= head 0) (return))
              (let* ((c (- head 1))
                     (next (aref *rec-cell-in-next* c)))
                (declare (type u32 c next))
                (host-code-link c +code-full+ 0 0)
                (setf (aref *rec-cell-to* c) 0
                      (aref *rec-cell-in-prev* c) 0
                      (aref *rec-cell-in-next* c) 0)
                (setq *rec-unlinked* (+ *rec-unlinked* 1)
                      head next)))))
        (dotimes (c (min *rec-cells* +code-links+))
          (let ((to (aref *rec-cell-to* c)))
            (declare (type u32 to))
            (when (and (/= to 0) (= (aref *rec-tag* (- to 1)) 1))
              (host-code-link c +code-full+ 0 0)
              (setf (aref *rec-slot-in-head* (- to 1)) 0
                    (aref *rec-cell-to* c) 0
                    (aref *rec-cell-in-prev* c) 0
                    (aref *rec-cell-in-next* c) 0)
              (setq *rec-unlinked* (+ *rec-unlinked* 1))))))
    (setq *rec-unlinks-due* 0 *rec-dropped-qn* 0 *rec-dropped-overflow* 0))
  nil)

(defun rec-reference-probe (cell key)
  "the reference of the table probe (hosts.lisp) of the exit whose first cell is CELL, its cells naming other
   blocks: the slot of the block of KEY a run goes on into, counted, or +code-full+ where the exit returns (it has
   no probe; no block, a hook at its start, no instruction, or more than is left of the budget)"
  (declare (type u32 cell) (type u64 key))
  (if (= (aref *ref-link-probe* cell) 0)
      +code-full+
      (let ((slot (rec-slot key)))
        (declare (type u32 slot))
        (if (and (= (aref *rec-tag* slot) (wrap 64 (+ key 1))) (= (aref *rec-hook* slot) 0)
                 (> (aref *rec-len* slot) 0) (<= (aref *rec-len* slot) *ref-chain-left*))
            (progn (setq *ref-chain-probed* (+ *ref-chain-probed* 1)) slot)
            +code-full+))))

(defmacro define-rec-reference-links (state pc step &optional unrun (cost 'k))
  "(rec-reference-links entry cpu left), the reference of host-code-run-chain for a guest through the hooks
   whose state is STATE, for a Lisp that runs no machine code: the blocks run by the interpreter, one after the
   other through their cells, as their exits' code takes them. PC is CPU's pc (a form of CPU); STEP runs the
   instruction there as the block's interpreter entry does, with N the instructions the run ran before it (a
   form of CPU and N) -> true when the block must be left; UNRUN (a form) is true after an entry that left
   without running its instruction (a device's access), which ends the run early even where the instruction
   is native; COST (a form of SLOT and K, its instructions) its normal end's share of the budget, K when the
   budget is instructions (rec-chain-cost). A block's exit is normal when it ran whole and its last instruction,
   if it left, is native"
  `(defun rec-reference-links (entry cpu left)
     (declare (type u32 entry left) (type ,state cpu))
     (setq *ref-chain-total* 0 *ref-chain-left* left *ref-chain-last* +code-full+ *ref-chain-native* 0
           *ref-chain-probed* 0)
     (let ((slot (rec-slot ,pc)))
       (declare (type u32 slot))
       (unless (= (aref *rec-entry* slot) entry)
         (error "no block at ~X has entry ~D" ,pc entry))
       (loop
         (let ((len (aref *rec-len* slot)) (mask (aref *rec-mask* slot)) (k 0) (early nil))
           (declare (type u32 len k) (type u64 mask))
           (loop
             (when (or early (>= k len)) (return))
             (let* ((n (+ *ref-chain-total* k)) (leave ,step))
               (declare (type u32 n) (ignorable n))
               (setq k (+ k 1))
               (when (and leave (or (< k len) (not (logbitp (- k 1) mask)) ,(or unrun nil)))
                 (setq early t))))
           (if early
               ;; the native code counts the natives before the instruction that left
               (progn (setq *ref-chain-native* (+ *ref-chain-native* (logcount (logand mask (- (ash 1 (- k 1)) 1)))))
                      (return (+ *ref-chain-total* k)))
               (setq *ref-chain-native* (+ *ref-chain-native* (logcount (if (>= k 64) mask (logand mask (- (ash 1 k) 1)))))
                     *ref-chain-total* (+ *ref-chain-total* k) *ref-chain-left* (- *ref-chain-left* ,cost)))
           (let* ((base (aref *rec-cell* slot)) (p ,pc)
                  (cell ,(if (rec-i386-p)
                             'base
                             '(if (and (= (rec-link-ways) 2)
                                       (/= (aref *ref-link-entry* base) 0)
                                       (/= (aref *ref-link-pc* base) p))
                                  (+ base 1)
                                  base)))
                  (e (aref *ref-link-entry* cell)))
             (declare (type u32 base cell e) (type u64 p))
             (cond ((and (/= e 0) (= (aref *ref-link-pc* cell) p) (<= (aref *ref-link-len* cell) *ref-chain-left*))
                    (setq slot (rec-slot p)))
                   ;; the last way names another block: the table probe, where the exit has one
                   ((and (/= e 0) (/= (aref *ref-link-pc* cell) p) (/= (rec-reference-probe base p) +code-full+))
                    (setq slot (rec-slot p)))
                   (t (setq *ref-chain-last* cell)
                      (return *ref-chain-total*)))))))))

;; (rec-guest-place PLACE WHAT GUEST): a declared place (ACCESSOR VAR) of GUEST's state, read from the variable CPU
;; (the strategies here and in guest.lisp take their places from DEFCONTROL and DEFEXCEPTIONS through it)
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun rec-guest-place (place what guest)
    "PLACE, a declared place (ACCESSOR VAR) of GUEST's state, read from the variable CPU"
    (unless (and (consp place) (symbolp (car place)) (= (length place) 2) (symbolp (second place)))
      (error "rec: ~S's ~A is ~S, not a slot of the state (ACCESSOR CPU)" guest what place))
    (list (car place) 'cpu)))

;;; ---- code written over: the drop of the blocks of a written line ---------------------------------------------
;;; (define-rec-lines-at MACHINE): HOST-REC-LINES-AT, the host address of MACHINE's code lines (its
;;; DEFINE-CODE-WATCH's *CODE-LINES*), which a block's store reads before it writes (a marked line goes the
;;; interpreter's way); the reference runs no machine code
(defmacro define-rec-lines-at (machine)
  (let* ((pkg (or (find-package machine) (error "define-rec-lines-at: no package ~S" machine)))
         (w (or (cdr (assoc (package-name pkg) *code-watches* :test #'string=))
                (error "define-rec-lines-at: ~S declares no code memory (DEFINE-CODE-WATCH)" machine))))
    `(defhost host-rec-lines-at ((lines (simple-array u8 (,(ash (getf w :bytes) (- (getf w :line-shift))))))) u64
       (declare (ignore lines))
       0)))

;;; (define-rec-code-check MACHINE STATE): REC-CODE-CHECK and *REC-DROPPED* for a guest whose machine declared
;;; the memory it runs code from with core's DEFINE-CODE-WATCH in its package MACHINE (src/core/mem.lisp). From
;;; that declaration (the memory's base, its lines, its views) and from STATE's DEFCONTROL :insn-bytes: a block
;;; holds at most +REC-MAX-INSNS+ instructions, so the blocks that may hold a written line start up to that far
;;; before it, through its end, at each view of the memory; all of them when the queue overflowed (the other
;;; threads stopped, REC-STOP-WORLD, the translation lock held, as REC-ROOM drops them).

(defmacro define-rec-code-check (machine state)
  "REC-CODE-CHECK from MACHINE's code memory (above)"
  (let* ((pkg (or (find-package machine) (error "define-rec-code-check: no package ~S" machine)))
         (w (or (cdr (assoc (package-name pkg) *code-watches* :test #'string=))
                (error "define-rec-code-check: ~S declares no code memory (DEFINE-CODE-WATCH)" machine)))
         (ib (getf (find-control state) :insn-bytes))
         (shift (getf w :line-shift))
         (base (getf w :base))
         (lines (ash (getf w :bytes) (- shift)))
         (span (* ib +rec-max-insns+))
         (sym (lambda (n) (or (find-symbol n pkg) (error "define-rec-code-check: ~S has no ~A" machine n))))
         (lines* (funcall sym "*CODE-LINES*")) (dirty (funcall sym "*CODE-DIRTY*"))
         (ndirty (funcall sym "*CODE-NDIRTY*")) (over (funcall sym "*CODE-OVERFLOW*")))
    (unless (integerp ib)
      (error "define-rec-code-check: ~S's instructions have no fixed size (DEFCONTROL :insn-bytes ~S)" state ib))
    `(progn
       (declaim (type u64 *rec-dropped*))
       (defparameter *rec-dropped* 0 "code lines whose blocks were dropped (REC-CODE-CHECK)")
       (defun rec-code-check ()
         "drop the blocks whose code may have changed (the machine's written code lines, above)"
         (when (/= ,over 0)
           (rec-stop-world)
           (rec-lock)
           (rec-reset)
           (host-rec-unlock)
           (rec-resume-world)
           (dotimes (i ,lines) (setf (aref ,lines* i) 0))
           (setq ,over 0 ,ndirty 0 *rec-resets* (+ *rec-resets* 1)))
         (dotimes (k ,ndirty)
           (let* ((p (+ ,base (ash (aref ,dirty k) ,shift)))
                  (from (if (> p ,span) (- p ,span) 0)))
             (declare (type u32 p from))
             (loop for a of-type u32 from from below (+ p ,(ash 1 shift)) by ,ib
                   do ,@(loop for v in (getf w :views)
                              collect (if (= v 0) '(rec-drop a) `(rec-drop (logior ,v a)))))
             (setq *rec-dropped* (+ *rec-dropped* 1))))
         (setq ,ndirty 0)
         (rec-unlink-dropped)
         nil))))

;;; ---- the run loop of a slice of instructions -------------------------------------------------------------------
;;; (define-rec-slice-steps NAME STATE :run RUN :step STEP [:retired PLACE]): NAME, (NAME cpu max), the machine's
;;; run of MAX instructions at most, to the first exception -> the instructions run: blocks one after another,
;;; and those they link to, while one may run at the pc (the glue's REC-MAY-RUN-P) and fits in what is left,
;;; else one step of the interpreter (STEP); with *REC-ENABLED* 0 the interpreter's run (RUN cpu stop max). Its pc
;;; and pending exception are STATE's declared places (DEFCONTROL :pc, DEFEXCEPTIONS :place). RETIRED, when the
;;; interpreter's step counts the instructions it retired in a place of the state (a machine whose clock reads it
;;; in the middle of a slice), is that place: a run of blocks adds the instructions it ran there, from
;;; *REC-BLK-RETIRED* (the glue's: its step entry reads it too). Also
;;; *REC-ENABLED* and *REC-FIT-STEPS* (the steps run because a block did not fit).

(defmacro define-rec-slice-steps (name state &key run step retired)
  "NAME, a machine's run of a slice through blocks (above)"
  (let ((pc (rec-guest-place (getf (find-control state) :pc) "pc (DEFCONTROL :pc)" state))
        (exc (rec-guest-place (core::exct-place (find-exceptions state)) "exception (DEFEXCEPTIONS :place)" state)))
    `(progn
       (declaim (type u8 *rec-enabled*))
       (defparameter *rec-enabled* 1 "0: the machine interprets, as without src/rec")
       (declaim (type u64 *rec-fit-steps*))
       (defparameter *rec-fit-steps* 0 "steps run because a block did not fit in what was left of the slice")
       (defun ,name (cpu max)
         (declare (type ,state cpu) (type u32 max))
         (if (= *rec-enabled* 0)
             (,run cpu #xFFFFFFFF max)
             (let ((total 0))
               (declare (type u32 total))
               (loop
                 (when (or (>= total max) (/= ,exc 0)) (return total))
                 (rec-code-check)
                 (let ((ran 0))
                   (declare (type u32 ran))
                   (if (rec-may-run-p cpu)
                       (let* ((pc ,pc) (slot (rec-lookup pc)) (len (aref *rec-len* slot)))
                         (declare (type u32 slot len))
                         (rec-link-after pc slot len)
                         (cond ((= len 0))
                               ((> len (- max total)) (setq *rec-fit-steps* (+ *rec-fit-steps* 1)))
                               (t (setq *rec-entered* (+ *rec-entered* 1))
                                  ,@(when retired `((setq *rec-blk-retired* ,(rec-guest-place retired "retired" state))))
                                  (let ((n (host-code-run-chain (aref *rec-entry* slot) cpu (- max total))))
                                    (declare (type u32 n))
                                    (setq ran (rec-count-chain len n ,pc)))
                                  ,@(when retired
                                      `((setf ,(rec-guest-place retired "retired" state)
                                              (wrap 64 (+ *rec-blk-retired* ran))))))))
                       (rec-link-forget))
                   (when (= ran 0)
                     (,step cpu)
                     (setq ran 1))
                   (setq total (+ total ran))))))))))

;;; ---- a clean boundary ---------------------------------------------------------------------------------------
;;; (rec-boundary-clear-p STATE CPU): true when nothing a step left for the next instruction is pending in CPU, a
;;; STATE: every place of its DEFCONTROL :carried is 0 (a delay slot, a load in flight, a hazard). A block starts
;;; only there: its code computes none of them. The machine's own conditions (an interrupt to take, a DMA burst,
;;; a program of a coprocessor waiting) stay its glue's REC-MAY-RUN-P.

(defmacro rec-boundary-clear-p (state cpu)
  `(and ,@(loop for p in (getf (find-control state) :carried)
                collect `(= ,(list (car (rec-guest-place p "a carried place (DEFCONTROL :carried)" state)) cpu) 0))))

;;; ---- the summary's shared parts -----------------------------------------------------------------------------
;;; A machine's REC-SUMMARY says the counts this file keeps through these, and adds its own.

(defun rec-say-blocks ()
  "rec: blocks B (N native, F interpreter calls), resets R; where there are any, the instructions gen.lisp's
   WITH-REC-UNDO took back"
  (host-write-string "rec: blocks ") (host-write-udec *rec-blocks*)
  (host-write-string " (") (host-write-udec *rec-native*) (host-write-string " native, ")
  (host-write-udec *rec-fallback*) (host-write-string " interpreter calls), resets ") (host-write-udec *rec-resets*)
  (unless (= *rec-overruns* 0)
    (host-write-string ", ") (host-write-udec *rec-overruns*)
    (host-write-string " instructions interpreted for want of scratch registers"))
  nil)

(defun rec-say-chains ()
  "entered blocks E times (L went on through links; cells emptied for a dropped block U), ran I instructions (N
   native"
  (host-write-string "entered blocks ") (host-write-udec (rec-entered)) (host-write-string " times (")
  (host-write-udec (rec-linked)) (host-write-string " went on through links; cells emptied for a dropped block ")
  (host-write-udec *rec-unlinked*) (host-write-string "), ran ")
  (host-write-udec (rec-ran)) (host-write-string " instructions (") (host-write-udec (rec-ran-native))
  (host-write-string " native")
  nil)

;;; ---- dead fields: the backward pass over a block -------------------------------------------------------------
;;; Fields of a state slot that emit.lisp follows (*REC-TRACK-OFF*, *REC-TRACK-MASK*: a guest's flags) are dead
;;; after an instruction when every instruction after it in the block writes them before anything reads them; the
;;; block's end reads them all. (rec-fields-backward N), after the first pass noted the block's N instructions,
;;; goes from the last to the first and leaves in *REC-DEAD-FIELDS-AT* the fields dead after each -> the block's
;;; instructions: one that the first pass took as native but that is interpreted under its own dead fields and
;;; would end its block when interpreted ends it there (the fields after it are then all live). What it asks of
;;; the guest's glue, by these hooks:
;;;   (rec-field-mask)          the followed fields (from the description's flag fields: isel)
;;;   (rec-field-probe i dead)  instruction I as the first pass read it, with the fields DEAD after it, its writes
;;;                             and read of the slot noted (*REC-NOTED-WRITES*, *REC-NOTED-READ*) -> true when native
;;;   (rec-writes-sure-p)       are the writes the probe noted made whatever the state (an instruction under a
;;;                             condition that may fail writes nothing)?
;;;   (rec-predicate-reads)     fields read by the condition when the writes are not certain
;;;   (rec-ends-interpreted-p i) would instruction I end its block, interpreted?
;;; (define-rec-fields-backward) in that glue makes both.

(defmacro define-rec-fields-backward ()
  "*REC-DEAD-FIELDS-AT* and REC-FIELDS-BACKWARD (above), in the glue of a guest that gives the hooks; its blocks
   leave fields out between their instructions, so they have no prefix exit (DEFINE-REC-PREFIX-EXIT)"
  (when *rec-prefix-declared*
    (error "define-rec-fields-backward: ~S has prefix exits (define-rec-prefix-exit), which need every field"
           *rec-prefix-declared*))
  (setq *rec-fields-elided* t)
  `(progn
     (declaim (type (simple-array u32 (,+rec-max-insns+)) *rec-dead-fields-at*))
     (define-tls *rec-dead-fields-at*)
     (defparameter *rec-dead-fields-at* (make-array ,+rec-max-insns+ :element-type 'u32 :initial-element 0)
       "the followed fields dead after each instruction of the block (REC-FIELDS-BACKWARD)")
     (defun rec-fields-backward (n)
       "the fields dead after each of the block's N instructions, from the last to the first (above) -> its end"
       (declare (type u32 n))
       (let ((live (rec-field-mask)) (end n) (i n))
         (declare (type u32 live end i))
         (setq *rec-counting* 0)
         (loop
           (when (= i 0) (return))
           (setq i (- i 1))
           (let* ((dead (logand (rec-field-mask) (lognot live)))
                  (native (rec-field-probe i dead)))
             (setf (aref *rec-dead-fields-at* i) dead)
             (cond ((and (not native) (< (+ i 1) end) (rec-ends-interpreted-p i))
                    ;; the block ends after it: the fields after it are live, and interpreted it reads them all
                    (setq end (+ i 1) live (rec-field-mask))
                    (setf (aref *rec-dead-fields-at* i) 0))
                   ((and native (= *rec-noted-read* 0))
                    ;; A failed predicate preserves every live output.
                    (setq live (if (rec-writes-sure-p)
                                   (logand live (lognot *rec-noted-writes*))
                                   (logior live (rec-predicate-reads)))))
                   (t (setq live (rec-field-mask))))))
         (setq *rec-counting* 1)
         end))))
