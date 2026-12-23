;;;; hosts.lisp - the code cache, as host interfaces.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Recompiled code lives in an executable region the platform provides
;;;; (unix resolute: one memory mapped twice, read-execute where code runs and
;;;; read-write where it is written, so no page is writable and executable at
;;;; once, and a block being written never stops another thread's code).
;;;;
;;;;   (host-mem-base)              the host address of guest memory's offset
;;;;                                0 (32 bits: an IA-32 host's, which a block
;;;;                                adds to an offset; 0 in a Lisp)
;;;;   (host-code-reset)            forget every block
;;;;   (host-code-used)             the bytes of the region in use
;;;;   (host-code-commit buf len)   copy LEN bytes of BUF into the region ->
;;;;                                their offset (16-byte aligned), or
;;;;                                +code-full+ when the region is full
;;;;
;;;; Running a block, host-code-run, takes the guest's state, so each guest
;;;; declares it (the pair glue, ppcx86.lisp); the C is the same for all (a void *).
;;;; A guest with prefix exits (block.lisp, define-rec-prefix-exit) runs its blocks
;;;; with (host-code-run-upto entry cpu fit): FIT, the most instructions the block
;;;; may run, its third argument -> those it ran.
;;;; A guest whose memory is the wide space (space.lisp, define-rec-wide-space:
;;;; A64) runs its blocks with host-code-run-wide and host-code-run-chain-wide,
;;;; which give them the wide space's base as membase where the others give the
;;;; flat memory's.
;;;;
;;;; Several host threads may run blocks at once (a host mode of the thread
;;;; machinery), so translating is one thread at a time and a block is found
;;;; only once it is whole:
;;;;
;;;;   (host-rec-lock)              take the translation lock -> 1 when it
;;;;                                had to wait for another thread
;;;;   (host-rec-unlock)            let it go
;;;;   (host-rec-tag tags i)        TAGS's element I, read before anything
;;;;                                the store that made it published
;;;;   (host-rec-tag-set tags i v)  TAGS's element I made V after every
;;;;                                write before it (the block's other
;;;;                                fields): a reader that sees V sees them
;;;;   (host-rec-count-add k n)     add N to counter K of this host thread
;;;;   (host-rec-count k)           counter K summed over every host thread
;;;;                                (exact once they stopped)

(in-package :rec)

;; address space: a page costs memory only once code is written to it, and a
;; game's blocks (PPU + SPU jobs) pass 256 MiB. A host that gives its memory
;; whole (REC-SMALL: a PS3's LV2) has tables for 32768 blocks, and what its build says is left (:CODE-SIZE,
;; cmake/lv2mem.cmake): when it is full every block is made again, and each costs that CPU 80 microseconds
(defconstant +code-size+ (or (build-value :code-size) (* 512 1024 1024)))
(defconstant +code-full+ #xFFFFFFFF)
(defconstant +code-block-max+ 131072)

(defvar *ref-code-used* 0 "reference only: bytes of the region in use")
(defvar *ref-code-resets* 0 "reference only: times the region was reset")

(defhost host-code-reset () nil
  (setq *ref-code-used* 0 *ref-code-resets* (wrap 32 (+ *ref-code-resets* 1)))
  nil)

(defhost host-code-resets () u32
  *ref-code-resets*)

(defhost host-code-used () u32
  *ref-code-used*)

(defhost host-code-commit ((buf (simple-array (unsigned-byte 8) (131072))) (len u32)) u32
  (declare (ignore buf))
  (let ((at *ref-code-used*))
    (if (> (+ at len) +code-size+)
        +code-full+
        (progn (setq *ref-code-used* (* 16 (ceiling (+ at len) 16)))
               at))))

(defhost host-mem-base () u32
  0)

;; the reference has one thread: the lock never waits, a tag is an element
(defhost host-rec-lock () u8
  0)

(defhost host-rec-unlock () nil
  nil)

(defmacro define-rec-tag-hosts ()
  "a tag of block.lisp's table, sized with DRAM channel-decorrelating padding (core:dram-decorrelated-length)"
  (let* ((raw-n (ash 1 (rec-slot-bits)))
         (n (if (fboundp 'dram-decorrelated-length)
                (dram-decorrelated-length raw-n 8)
                raw-n)))
    `(progn
       (defhost host-rec-tag ((tags (simple-array u64 (,n))) (i u32)) u64
         (aref tags i))
       (defhost host-rec-tag-set ((tags (simple-array u64 (,n))) (i u32) (v u64)) nil
         (setf (aref tags i) v)
         nil))))

(define-rec-tag-hosts)

;;; The table probe (emit.lisp, rec-emit-link): an exit whose next pc a native branch wrote, and whose cells name
;;; other blocks, looks that pc up in block.lisp's table from its own code, as REC-SLOT does, and goes on into the
;;; block it finds. Its code reads the table at these addresses, which stay put for the run:
;;;
;;;   (host-rec-tags-at tags)       the host address of *rec-tag*'s first element
;;;   (host-rec-entries-at e)       of *rec-entry*'s
;;;   (host-rec-bytes-at b)         of *rec-len*'s or *rec-hook*'s
;;;   (host-code-base)              the host address of the code region's offset 0, where an entry is
;;;   (host-code-stub buf len)      a stub's code put where it stays for the run -> its host address
;;;   (host-code-chain-probed)      of the exits the last run went through, those the probe took
;;;   (host-code-link-probe-set cell v)
;;;                                 the reference's: the exit of cell CELL probes (V 1) or not (0)
(defmacro define-rec-probe-hosts ()
  (flet ((pad (n w) (if (fboundp 'dram-decorrelated-length) (dram-decorrelated-length n w) n)))
    (let ((n (ash 1 (rec-slot-bits))))
      `(progn
         (defhost host-rec-tags-at ((tags (simple-array u64 (,(pad n 8))))) u64
           (declare (ignore tags))
           0)
         (defhost host-rec-entries-at ((e (simple-array u32 (,(pad n 4))))) u64
           (declare (ignore e))
           0)
         (defhost host-rec-bytes-at ((b (simple-array u8 (,(pad n 1))))) u64
           (declare (ignore b))
           0)))))

(define-rec-probe-hosts)

(defhost host-code-base () u64
  0)

;; (host-code-stub buf len): the LEN bytes of BUF copied to the stubs' memory, which no drop of blocks resets ->
;; their host address. A Lisp runs no machine code: the reference keeps none, and says 1
(defhost host-code-stub ((buf (simple-array (unsigned-byte 8) (131072))) (len u32)) u64
  (declare (ignore buf len))
  1)

(defconstant +rec-counts+ 16 "counters host-rec-count-add keeps (the unix resolute's REC_COUNTS)")

(defvar *ref-counts* (make-array 16 :element-type '(unsigned-byte 64) :initial-element 0)
  "reference only: the counters")

(defhost host-rec-count-add ((k u32) (n u64)) nil
  (setf (aref *ref-counts* k) (wrap 64 (+ (aref *ref-counts* k) n)))
  nil)

(defhost host-rec-count ((k u32)) u64
  (aref *ref-counts* k))

;;; ---- links between blocks ----------------------------------------------------------------
;;; A guest whose blocks link (define-rec-guest :chain t) gives each block a cell its normal exit
;;; jumps through: when the cell names a block, the guest's pc is that block's and the budget left
;;; covers it, the exit goes straight to the block's entry instead of returning. The run loop fills
;;; the cell of the exit a run returned from with the block at the pc it left (block.lisp).
;;;
;;;   The chain record is each host thread's own: the instructions run so far
;;;   (u32 at 0), the budget left (u32 at 4), the cell the run returned from (u64
;;;   at 8, 0 for an early exit), of the instructions run those run natively (u32
;;;   at 16). host-code-run-chain passes its address to the block as a third
;;;   argument, which the block keeps in its frame (emit.lisp) and hands on to
;;;   the block it goes on to.
;;;   (host-code-link-at cell)      the address of cell CELL: the entry (u64 at 0, 0 for
;;;                                 none), the guest pc (u64 at 8), the instructions (u32 at 16)
;;;   (host-code-link cell entry pc len)
;;;                                 cell CELL names the block at ENTRY (+code-full+: none)
;;;   (host-code-unlink lo hi n)    of the first N cells, those that name a block at a guest address in [LO, HI)
;;;                                 emptied (no other thread runs blocks meanwhile) -> how many
;;;   (host-code-run-chain entry cpu left)
;;;                                 run the block at ENTRY and those its exits link to, within
;;;                                 LEFT instructions -> those run (the guest's glue declares
;;;                                 it, as host-code-run)
;;;   (host-code-last-cell)         the cell the last run returned from, +code-full+ when it
;;;                                 left early
;;;   (host-code-chain-native)      of the instructions the last run ran, those run natively
;;;   (host-rec-pending-set cell pc gen)
;;;                                 this host thread's exit to fill: the cell the last run returned
;;;                                 from, the pc it left, block.lisp's generation then
;;;   (host-rec-pending-cell) (host-rec-pending-pc) (host-rec-pending-gen)
;;;
;;; A cell is filled with its entry stored last: the exit reads the entry first, and a thread that
;;; reads it reads the guest pc and length stored before it. An exit whose next pc varies (a blr, a
;;; bctr) has its cell filled again for each new pc while one host thread runs blocks; once several
;;; do, a filled cell keeps its block until it is emptied, or one thread could read another's new pc
;;; with the old entry and run the wrong block.

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun rec-code-links ()
    "number of link cells in the table: 2^20 on IA-32, 2^22 on 64-bit hosts (2-way cells and local instances), 2^16
     with REC-SMALL"
    (cond ((build-has :rec-small) (ash 1 16)) ((rec-i386-p) (ash 1 20)) (t (ash 1 22)))))

(defconstant +code-links+ (rec-code-links))

(defmacro define-rec-ref-links ()
  (let ((n (rec-code-links)))
    `(progn
       (declaim (type (simple-array u32 (,n)) *ref-link-entry* *ref-link-len* *ref-link-pages*)
                (type (simple-array u64 (,n)) *ref-link-pc* *ref-link-epoch*)
                (type (simple-array u8 (,n)) *ref-link-probe*)
                (type u32 *ref-chain-total* *ref-chain-left* *ref-chain-last* *ref-chain-native* *ref-chain-inst*
                      *ref-chain-probed*))
       (defparameter *ref-link-entry* (make-array ,n :element-type '(unsigned-byte 32) :initial-element 0)
         "reference only: each cell's entry + 1, 0 for none")
       (defparameter *ref-link-pc* (make-array ,n :element-type '(unsigned-byte 64) :initial-element 0))
       (defparameter *ref-link-len* (make-array ,n :element-type '(unsigned-byte 32) :initial-element 0))
       (defparameter *ref-link-epoch* (make-array ,n :element-type '(unsigned-byte 64) :initial-element 0)
         "reference only: each cell's epoch")
       (defparameter *ref-link-pages* (make-array ,n :element-type '(unsigned-byte 32) :initial-element 0)
         "reference only: each cell's target pages p0 | (p1 << 8)")
       (defparameter *ref-link-probe* (make-array ,n :element-type '(unsigned-byte 8) :initial-element 0)
         "reference only: 1 where the exit of the cell probes the table when its cells name other blocks"))))

(define-rec-ref-links)
(defparameter *ref-chain-total* 0)
(defparameter *ref-chain-left* 0)
(defparameter *ref-chain-last* +code-full+)
(defparameter *ref-chain-native* 0)
(defparameter *ref-chain-probed* 0)
(defparameter *ref-chain-inst* 0)
(declaim (type u32 *ref-pending-cell* *ref-pending-gen*) (type u64 *ref-pending-pc*))
(defparameter *ref-pending-cell* +code-full+)
(defparameter *ref-pending-pc* 0)
(defparameter *ref-pending-gen* 0)

(defhost host-rec-pending-set ((cell u32) (pc u64) (gen u32)) nil
  (setq *ref-pending-cell* cell *ref-pending-pc* pc *ref-pending-gen* gen)
  nil)

(defhost host-rec-pending-cell () u32
  *ref-pending-cell*)

(defhost host-rec-pending-pc () u64
  *ref-pending-pc*)

(defhost host-rec-pending-gen () u32
  *ref-pending-gen*)

(defhost host-code-link-at ((cell u32)) u64
  (declare (ignore cell))
  0)

(defhost host-code-link ((cell u32) (entry u32) (pc u64) (len u32)) nil
  (setf (aref *ref-link-entry* cell) (if (= entry +code-full+) 0 (wrap 32 (+ entry 1)))
        (aref *ref-link-pc* cell) pc (aref *ref-link-len* cell) len)
  nil)

(defhost host-code-unlink ((lo u64) (hi u64) (n u32)) u32
  (let ((k 0))
    (dotimes (c n k)
      (when (and (/= (aref *ref-link-entry* c) 0) (<= lo (aref *ref-link-pc* c)) (< (aref *ref-link-pc* c) hi))
        (setf (aref *ref-link-entry* c) 0)
        (setq k (+ k 1))))))

(defhost host-code-last-cell () u32
  *ref-chain-last*)

;; A local table's blocks (lcode.lisp, :chain t) have cells per instance (one or two ways, 32 bytes each),
;; and a cell holds the instance's epoch it was filled in and the target block's two code pages
;; (p0 | (p1 << 8)): an exit follows it while neither of those pages has been stamped later than
;; that epoch (emit.lisp, rec-emit-link). The run names its instance and its stamp table
;; (host-code-chain-ctx in lcode.lisp: the chain record's u32 at 40 and u64 pointer at 48), and
;; fills a cell of its own instance, which no other host thread reads, whenever it changes
;; (host-code-link-own).

(defhost host-code-link-own ((cell u32) (entry u32) (pc u64) (len u32) (epoch u64) (pages u32)) nil
  (setf (aref *ref-link-entry* cell) (if (= entry +code-full+) 0 (wrap 32 (+ entry 1)))
        (aref *ref-link-pc* cell) pc (aref *ref-link-len* cell) len
        (aref *ref-link-epoch* cell) epoch (aref *ref-link-pages* cell) pages)
  nil)

(defhost host-code-chain-native () u32
  *ref-chain-native*)

(defhost host-code-chain-probed () u32
  *ref-chain-probed*)

(defhost host-code-link-probe-set ((cell u32) (v u8)) nil
  (setf (aref *ref-link-probe* cell) v)
  nil)
