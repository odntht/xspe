;;;; lcode.lisp - blocks of a guest whose code lives in a writable memory of its own: found by content.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Some guests run code from a small memory of their own that is written
;;;; while they run: the SPU from its local store, which the SPURS kernel
;;;; fills with one job after another at the same address, and which DMA,
;;;; the HLE and the SPU's own stores change. A block there cannot be keyed
;;;; by its address alone (block.lisp's table, for code in main memory that
;;;; does not change once run). DEFINE-LOCAL-CODE makes the block table of
;;;; such a guest (one per build), from its DEFMEM (the space's size, its
;;;; instances) and DEFCONTROL (the word):
;;;;
;;;;   - an *instance* is one copy of the memory (one SPU of the HLE's pool);
;;;;     the run loop names it, so the table needs nothing in the guest's
;;;;     state struct (a save state holds that struct, by size);
;;;;   - a block is kept with its words; it is found at an address when the
;;;;     memory there holds the same words, compared (no hash: two jobs whose
;;;;     hashes collide never share code). Its words decide where it ends, so
;;;;     equal words are the same block. Jobs loaded again, or the same job
;;;;     in two instances, find the block translated once;
;;;;   - each instance has an *epoch* and a fast table (address -> block,
;;;;     with the epoch it was checked in): a hit at the instance's current
;;;;     epoch needs no compare. An instance's epoch only grows, so a value is
;;;;     never current twice for it;
;;;;   - each instance has a mask of the *code pages* (the memory in 64
;;;;     pages) that hold a block checked since that page was last written.
;;;;     When a page holds at least 64 instruction words (2^(space - 12) >=
;;;;     insn-bytes, derived from DEFMEM and DEFCONTROL), each page also
;;;;     carries a 64-bit mask of *code subpages* (2^(space - 12) bytes
;;;;     each: 64 bytes on SPU; smaller spaces stay 1-level). A write that
;;;;     touches a code subpage (or code page, when 1-level) starts a new
;;;;     epoch and stamps the pages it hit, clearing their page and subpage
;;;;     masks: blocks on those pages are compared again when next entered
;;;;     (a fast entry holds only while its block's pages are stamped no
;;;;     later than the entry's epoch), and found again unless the write
;;;;     changed their words; blocks on other pages keep their entries. A
;;;;     write to non-code pages or non-code subpages costs no epoch bump,
;;;;     and per-instance masks check before writing so concurrent host
;;;;     threads keep shared cache lines clean. Links (hosts.lisp) hold by
;;;;     the same rule: while their target block's pages are stamped no
;;;;     later than the epoch the link was filled in.
;;;;
;;;; Writes are told with their range: (lcode-wrote instance addr nbytes)
;;;; by whoever writes outside a run (the HLE's loader of jobs), and
;;;; (lcode-written addr nbytes) by the guest's own writers (its stores
;;;; and its DMA, through the ISA's write hook), which counts for the
;;;; instance the run loop armed on this host thread (host-lcode-arm) and
;;;; marks the thread to leave (host-lcode-leave) and returns true when it
;;;; hit a code page: the block that made the write leaves after it (an
;;;; interpreter entry by the mark, a native store by the hook's result), so
;;;; the rest of a block changed under it never runs.
;;;;
;;;; Several host threads may run instances at once (block.lisp): an
;;;; instance's epoch, pages and fast table are written only by the thread
;;;; that runs it, or by the HLE while it is stopped; lcode-find reads the
;;;; shared table with no lock, and lcode-commit runs under the translation
;;;; lock, its tag stored last. The counters are each thread's own.
;;;;
;;;; With *lcode-check* 1 (the lockstep harness) every entry compares the
;;;; block's words, and a block whose memory changed with no write told is
;;;; said with its instance and address, counted (lcode-stale-count), and
;;;; found again by content: such a write is a writer the table was not
;;;; told of, which this mode exists to find.
;;;;
;;;; The code itself is in the region block.lisp shares (hosts.lisp): a
;;;; full region or a full table drops every block of every guest
;;;; (rec-reset, which drops this table's through rec-reset-others).

(in-package :rec)

(defconstant +lcode-none+ #xFFFFFFFF)

;; the instance the run loop of this host thread armed (+lcode-none+ for
;; none), and its mark to leave the block: each thread's own (unix resolute)
(defvar *ref-lcode-unit* +lcode-none+ "reference only")
(defvar *ref-lcode-leave* 0 "reference only")

(defhost host-lcode-unit () u32
  *ref-lcode-unit*)

(defhost host-lcode-arm ((inst u32)) nil
  (setq *ref-lcode-unit* inst *ref-lcode-leave* 0)
  nil)

(defhost host-lcode-leave () u8
  *ref-lcode-leave*)

(defhost host-lcode-leave-set ((v u8)) nil
  (setq *ref-lcode-leave* v)
  nil)

(defhost host-lcode-prof-enabled () u8 0)
(defhost host-lcode-prof-alloc-bid () u32 0)
(defhost host-lcode-prof-count-base () u64 0)
(defhost host-lcode-prof-record ((bid u32) (slot u32) (pc u32) (n u32) (region-off u32) (entry-off u32)
                                 (total-bytes u32) (mask u64) (ipos (simple-array u32 (65)))
                                 (words (simple-array u32 (64))) (code (simple-array u8 (65536)))) nil
  (declare (ignore bid slot pc n region-off entry-off total-bytes mask ipos words code))
  nil)

;; the counters of a local table (host-rec-count-add's, after block.lisp's)
(defconstant +lcode-count-found+ 3 "blocks found by content (compared and equal) where the fast table had none")
(defconstant +lcode-count-bumps+ 4 "new epochs: writes that hit a code page")
(defconstant +lcode-count-stale+ 5 "check mode: blocks whose memory changed with no write told")
(defconstant +lcode-count-entered+ 6 "blocks run")
(defconstant +lcode-count-ran+ 7 "guest instructions run by blocks")
(defconstant +lcode-count-ran-native+ 8 "of those, natively")
(defconstant +lcode-count-linked+ 10 "runs that went on through a link past their first block (after block.lisp's 9)")
(defconstant +lcode-count-told+ 11 "writes of a run's own stores and DMA told to the table")
(defconstant +lcode-count-probed+ 13 "local-code exits whose cells named other blocks and went on through the fast table")

(defun lcode-found () (host-rec-count +lcode-count-found+))
(defun lcode-bumps () (host-rec-count +lcode-count-bumps+))
(defun lcode-stale-count () (host-rec-count +lcode-count-stale+))
(defun lcode-entered () (host-rec-count +lcode-count-entered+))
(defun lcode-ran () (host-rec-count +lcode-count-ran+))
(defun lcode-ran-native () (host-rec-count +lcode-count-ran-native+))
(defun lcode-linked () (host-rec-count +lcode-count-linked+))
(defun lcode-told () (host-rec-count +lcode-count-told+))
(defun lcode-probed () (host-rec-count +lcode-count-probed+))

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defvar *lcode-mem-type* nil "the type of the build's local code memory (define-local-code's :mem-type)"))

(defmacro define-local-code (isa &key instances machine fetch mem-type space (fast-bits 10) (slot-bits 16)
                                     (pool-bits 20))
  "the block table of the guest ISA whose code is in memories of its own:
   INSTANCES of them (else its DEFMEM's :instances), each MEM-TYPE, read by
   (FETCH mem addr) -> the instruction word at ADDR. The memory's size is
   2^ SPACE bits, else its DEFMEM's :space bits (else DEFCONTROL's
   :addr-width): SPACE for a memory smaller than what the ISA addresses
   (the N64's RSP, a MIPS whose code is its 4 KiB IMEM), its words
   DEFCONTROL's :insn-bytes wide. MACHINE, the instances the machine runs
   (a count known at build time: the HLE's pool), is refused when the table
   has fewer"
  (let* ((c (find-control isa))
         (m (find-mem isa nil))
         (machine (and machine (eval machine)))
         (aw (or space (getf m :space) (getf c :addr-width)))
         (ib (getf c :insn-bytes))
         (from (if instances ":instances" "DEFMEM's :instances"))
         (instances (or instances (getf m :instances)
                        (error "define-local-code: ~S declares no :instances (DEFMEM) and none is given" isa)))
         (word (if (<= ib 4) 'u32 'u64))
         (word-shift (and (integerp ib) (> ib 0) (integer-length (1- ib))))
         (two-level (and (integerp aw) word-shift (>= (- aw 12) word-shift)))
         (nfast (* instances (ash 1 fast-bits)))
         (slots (ash 1 slot-bits))
         (pool (ash 1 pool-bits)))
    (when (and machine (> machine instances))
      (error "define-local-code: ~S runs ~D instances (the machine's), its table has ~D (~A)"
             isa machine instances from))
    (setq *lcode-mem-type* mem-type)
    (unless (and (integerp ib) (integerp aw) (>= aw 6))
      (error "define-local-code: ~S needs a fixed :insn-bytes and an :addr-width of 6 or more (64 code pages)" isa))
    `(progn
       (eval-when (:compile-toplevel :load-toplevel :execute) (setq *lcode-mem-type* ',mem-type))
       (defconstant +lcode-instances+ ,instances)
       (defconstant +lcode-addr-mask+ ,(1- (ash 1 aw)) "the memory's addresses wrap")
       (defconstant +lcode-insn-bytes+ ,ib)
       (defconstant +lcode-word-shift+ ,word-shift)
       (defconstant +lcode-page-shift+ ,(- aw 6) "64 code pages")
       ,@(when two-level
           `((defconstant +lcode-sub-shift+ ,(- aw 12)
               "64 subpages per code page (derived: a page holds >= 64 instruction words)")))
       (defconstant +lcode-fast-bits+ ,fast-bits)
       (defconstant +lcode-slot-bits+ ,slot-bits)
       (defconstant +lcode-slots+ ,slots)
       ;; at most half full, as block.lisp's table
       (defconstant +lcode-held-max+ ,(ash slots -1))
       (defconstant +lcode-pool-words+ ,pool)

       (declaim (type (simple-array u64 (,instances)) *lcode-epoch* *lcode-pages* *lcode-touched*)
                (type (simple-array u64 (,(* instances 64))) *lcode-stamp* ,@(when two-level '(*lcode-subpages*)))
                (type (simple-array u32 (,nfast)) *lcode-ftag* *lcode-fslot*)
                (type (simple-array u64 (,nfast)) *lcode-fepoch*)
                (type (simple-array u32 (,slots)) *lcode-tag* *lcode-at* *lcode-entry* *lcode-cell*)
                (type (simple-array u8 (,slots)) *lcode-len* *lcode-noprobe*)
                (type (simple-array u32 (,(ash slots -1))) *lcode-held-at*)
                (type (simple-array u64 (,slots)) *lcode-mask*)
                (type (simple-array ,word (,pool)) *lcode-pool*)
                (type u64 *lcode-blocks*)
                (type u32 *lcode-used* *lcode-held*)
                (type u8 *lcode-check*))
       ;; a fast table is the instance's own, so an epoch only has to be new
       ;; for its instance: values only grow
       (defparameter *lcode-epoch* (make-array ,instances :element-type '(unsigned-byte 64) :initial-element 0)
         "each instance's current epoch")
       (defparameter *lcode-pages* (make-array ,instances :element-type '(unsigned-byte 64) :initial-element 0)
         "each instance's code pages: bit p, a block checked since page p was last written lies in it")
       (defparameter *lcode-stamp* (make-array ,(* instances 64) :element-type '(unsigned-byte 64) :initial-element 0)
         "each instance's pages, 64 after 64: the epoch the page was last written in (a code page)")
       ,@(when two-level
           `((defparameter *lcode-subpages* (make-array ,(* instances 64) :element-type '(unsigned-byte 64)
                                                                          :initial-element 0)
               "each instance's pages, 64 after 64: bit s, a block checked since page p was last written lies in subpage s")))
       (defparameter *lcode-touched* (make-array ,instances :element-type '(unsigned-byte 64) :initial-element 0)
         "each instance's pages written since its owner cleared them (place.lisp: since a program began)")
       (defparameter *lcode-ftag* (make-array ,nfast :element-type '(unsigned-byte 32) :initial-element 0)
         "the fast tables, an instance's after another: the address + 1 of the entry's block (0: none)")
       (defparameter *lcode-fepoch* (make-array ,nfast :element-type '(unsigned-byte 64) :initial-element 0)
         "the epoch the entry's block was checked in")
       (defparameter *lcode-fslot* (make-array ,nfast :element-type '(unsigned-byte 32) :initial-element 0)
         "the entry's block (a slot of the table)")
       (defparameter *lcode-tag* (make-array ,slots :element-type '(unsigned-byte 32) :initial-element 0)
         "the address + 1 of the block in each slot (0: none); blocks at one address follow each other")
       (defparameter *lcode-at* (make-array ,slots :element-type '(unsigned-byte 32) :initial-element 0)
         "where the block's words start in *lcode-pool*")
       (defparameter *lcode-len* (make-array ,slots :element-type '(unsigned-byte 8) :initial-element 0)
         "the block's guest instructions")
       (defparameter *lcode-noprobe* (make-array ,slots :element-type '(unsigned-byte 8) :initial-element 0)
         "1 where the block must not be entered through a link or fast-table probe")
       (defparameter *lcode-entry* (make-array ,slots :element-type '(unsigned-byte 32) :initial-element 0)
         "the block's entry, an offset in the code region")
       (defparameter *lcode-mask* (make-array ,slots :element-type '(unsigned-byte 64) :initial-element 0)
         "which of the block's guest instructions are native (bit i: the i-th)")
       (defparameter *lcode-cell* (make-array ,slots :element-type '(unsigned-byte 32) :initial-element 0)
         "the first of the block's link cells, one per instance (a linking guest's: hosts.lisp)")
       (defparameter *lcode-pool* (make-array ,pool :element-type '(unsigned-byte ,(* 8 (if (<= ib 4) 4 8)))
                                              :initial-element 0)
         "the words of every block, one block after another")
       (defparameter *lcode-held-at* (make-array ,(ash slots -1) :element-type '(unsigned-byte 32) :initial-element 0)
         "the slot of each block put in since the last drop, in order (the first *lcode-held*): a drop empties
          these alone (block.lisp's *rec-held-at*)")
       (defparameter *lcode-used* 0 "words of *lcode-pool* in use")
       (defparameter *lcode-held* 0 "blocks in the table")
       (defparameter *lcode-check* 0 "1: compare a block's words on every entry (the lockstep harness; set
         before any thread runs)")
       (defparameter *lcode-blocks* 0 "blocks put in the table (translated, under the translation lock)")

       ;; a translated block's tag is stored after its fields and read before
       ;; them (block.lisp's rule, on this table's tags)
       (defhost host-lcode-tag ((tags (simple-array u32 (,slots))) (i u32)) u32
         (aref tags i))
       (defhost host-lcode-tag-set ((tags (simple-array u32 (,slots))) (i u32) (v u32)) nil
         (setf (aref tags i) v)
         nil)
       (defhost host-code-chain-ctx ((inst u32) (stamps (simple-array u64 (,(* instances 64))))) nil
         (declare (ignore stamps))
         (setq *ref-chain-inst* inst)
         nil)
       (defhost host-lcode-fast-u32-at ((a (simple-array u32 (,nfast)))) u64
         (declare (ignore a))
         0)
       (defhost host-lcode-fast-u64-at ((a (simple-array u64 (,nfast)))) u64
         (declare (ignore a))
         0)
       (defhost host-lcode-entries-at ((e (simple-array u32 (,slots)))) u64
         (declare (ignore e))
         0)
       (defhost host-lcode-bytes-at ((b (simple-array u8 (,slots)))) u64
         (declare (ignore b))
         0)

       ,@(when (and (fboundp 'rec-lcode-probe-stub-write-at) (fboundp 'rec-host-key)
                    (host-layer (rec-host-key) :lcode-chain))
           '((defun rec-lcode-probe-stub-write ()
               "local-code fast-table probe stub in *rec-code* from 0 -> its length"
               (rec-lcode-probe-stub-write-at
                 (host-lcode-fast-u32-at *lcode-ftag*) (host-lcode-fast-u64-at *lcode-fepoch*)
                 (host-lcode-fast-u32-at *lcode-fslot*) (host-lcode-entries-at *lcode-entry*)
                 (host-lcode-bytes-at *lcode-len*) (host-lcode-bytes-at *lcode-noprobe*)
                 (host-code-base) +lcode-fast-bits+ +lcode-word-shift+ +lcode-addr-mask+
                 +lcode-page-shift+ +lcode-insn-bytes+))
             (defun rec-lcode-probe-stub-ensure ()
               "ensure the local-code fast-table probe stub is materialized once per run (*rec-code* free)"
               (when (= *rec-lcode-probe-stub* 0)
                 (rec-lock)
                 (when (= *rec-lcode-probe-stub* 0)
                   (when (= *rec-lcode-probe-stub-global* 0)
                     (setq *rec-lcode-probe-stub-global*
                           (host-code-stub *rec-code* (rec-lcode-probe-stub-write))
                           *rec-pos* 0))
                   (setq *rec-lcode-probe-stub* *rec-lcode-probe-stub-global*))
                 (host-rec-unlock))
               nil)))

       ,@(when two-level
           `((defun lcode-sub-mask (s0 s1)
               "bitmask of subpages S0..S1 inclusive (0 <= S0 <= S1 <= 63)"
               (declare (type u8 s0 s1))
               (logand (wrap 64 (ash #xFFFFFFFFFFFFFFFF s0)) (ash #xFFFFFFFFFFFFFFFF (- s1 63))))))

       (defun lcode-bump-pages (inst pages)
         "a new epoch for instance INST that stamps PAGES (a mask): the blocks
          on them are compared again, the others keep their fast entries"
         (declare (type u32 inst) (type u64 pages))
         (let ((e (wrap 64 (+ (aref *lcode-epoch* inst) 1))) (base (* inst 64)))
           (declare (type u64 e) (type u32 base))
           (setf (aref *lcode-epoch* inst) e
                 (aref *lcode-pages* inst) (logand (aref *lcode-pages* inst) (lognot pages)))
           (dotimes (g 8)
             (let ((b (logand (ash pages (- (* g 8))) #xFF)))
               (declare (type u8 b))
               (unless (= b 0)
                 (dotimes (k 8)
                   (when (logbitp k b)
                     (let ((idx (+ base (* g 8) k)))
                       (declare (type u32 idx))
                       (setf (aref *lcode-stamp* idx) e
                             ,@(when two-level `((aref *lcode-subpages* idx) 0))))))))))
         (host-rec-count-add +lcode-count-bumps+ 1)
         nil)

       (defun lcode-bump (inst)
         "a new epoch for instance INST that stamps every page: all its blocks
          are compared again"
         (declare (type u32 inst))
         (lcode-bump-pages inst #xFFFFFFFFFFFFFFFF))

       (defun lcode-reset ()
         "drop every block (their code is gone with the region, or the table
          is full); every instance starts a new epoch. With rec-reset: no
          other thread runs or looks up a block"
         (dotimes (i *lcode-held*) (setf (aref *lcode-tag* (aref *lcode-held-at* i)) 0))
         (setq *lcode-used* 0 *lcode-held* 0)
         (dotimes (i +lcode-instances+)
           (let ((e (wrap 64 (+ (aref *lcode-epoch* i) 1))) (base (* i 64)))
             (declare (type u64 e) (type u32 base))
             (setf (aref *lcode-epoch* i) e (aref *lcode-pages* i) 0)
             (dotimes (p 64)
               (setf (aref *lcode-stamp* (+ base p)) e
                     ,@(when two-level `((aref *lcode-subpages* (+ base p)) 0))))))
         nil)

       ;; a full region drops this table's blocks with block.lisp's
       (defun rec-reset-others () (lcode-reset))

       (defun lcode-range-pages (addr nbytes)
         "the code pages NBYTES (> 0) at ADDR cover, wrapping at the memory's end"
         (declare (type u32 addr nbytes))
         (if (> nbytes +lcode-addr-mask+)
             #xFFFFFFFFFFFFFFFF
             (let ((p0 (ash (logand addr +lcode-addr-mask+) (- +lcode-page-shift+)))
                   (p1 (ash (logand (+ addr (- nbytes 1)) +lcode-addr-mask+) (- +lcode-page-shift+))))
               (declare (type u8 p0 p1))
               (let ((from (wrap 64 (ash #xFFFFFFFFFFFFFFFF p0)))     ; pages p0 .. 63
                     (to (ash #xFFFFFFFFFFFFFFFF (- p1 63))))          ; pages 0 .. p1
                 (declare (type u64 from to))
                 (if (<= p0 p1) (logand from to) (logior from to))))))

       (defun lcode-wrote (inst addr nbytes)
         "NBYTES were written at ADDR of instance INST's memory -> t when
          they touched a code subpage (a new epoch began, those pages stamped)"
         (declare (type u32 inst addr nbytes))
         (cond
           ((= nbytes 0) nil)
           ((> nbytes +lcode-addr-mask+)
            (let ((hit (aref *lcode-pages* inst)))
              (declare (type u64 hit))
              (unless (= (aref *lcode-touched* inst) #xFFFFFFFFFFFFFFFF)
                (setf (aref *lcode-touched* inst) #xFFFFFFFFFFFFFFFF))
              (if (= hit 0) nil (progn (lcode-bump-pages inst hit) t))))
           (t
            (let* ((start (logand addr +lcode-addr-mask+))
                   (end (logand (+ start (- nbytes 1)) +lcode-addr-mask+))
                   (p0 (ash start (- +lcode-page-shift+)))
                   (p1 (ash end (- +lcode-page-shift+))))
              (declare (type u32 start end) (type u8 p0 p1))
              (if (and (= p0 p1) (<= start end))
                  ;; common fast path: write stays within one page
                  (let* ((bit (wrap 64 (ash 1 p0)))
                         (cp (aref *lcode-pages* inst))
                         (touched (aref *lcode-touched* inst)))
                    (declare (type u64 bit cp touched))
                    ;; avoid dirtying the shared *lcode-touched* cache line when already marked
                    (when (= (logand touched bit) 0)
                      (setf (aref *lcode-touched* inst) (logior touched bit)))
                    (if (= (logand cp bit) 0)
                        nil
                        (let ((idx (+ (* inst 64) p0)))
                          (declare (type u32 idx))
                          ,@(if two-level
                                `((let* ((s0 (logand (ash start (- +lcode-sub-shift+)) 63))
                                         (s1 (logand (ash end (- +lcode-sub-shift+)) 63))
                                         (smask (lcode-sub-mask s0 s1)))
                                    (declare (type u8 s0 s1) (type u64 smask))
                                    (if (= (logand (aref *lcode-subpages* idx) smask) 0)
                                        nil
                                        (let ((e (wrap 64 (+ (aref *lcode-epoch* inst) 1))))
                                          (declare (type u64 e))
                                          (setf (aref *lcode-epoch* inst) e
                                                (aref *lcode-pages* inst) (logand cp (lognot bit))
                                                (aref *lcode-stamp* idx) e
                                                (aref *lcode-subpages* idx) 0)
                                          (host-rec-count-add +lcode-count-bumps+ 1)
                                          t))))
                                `((let ((e (wrap 64 (+ (aref *lcode-epoch* inst) 1))))
                                    (declare (type u64 e))
                                    (setf (aref *lcode-epoch* inst) e
                                          (aref *lcode-pages* inst) (logand cp (lognot bit))
                                          (aref *lcode-stamp* idx) e)
                                    (host-rec-count-add +lcode-count-bumps+ 1)
                                    t))))))
                  ;; multi-page or wrapped write
                  (let* ((pages (lcode-range-pages addr nbytes))
                         (hit (logand (aref *lcode-pages* inst) pages))
                         (touched (aref *lcode-touched* inst)))
                    (declare (type u64 pages hit touched))
                    (when (/= (logand touched pages) pages)
                      (setf (aref *lcode-touched* inst) (logior touched pages)))
                    (if (= hit 0)
                        nil
                        ,(if two-level
                             `(let ((real-hit (if (and (= p0 p1) (> start end))
                                                  hit
                                                  (let* ((base (* inst 64))
                                                         (b0 (wrap 64 (ash 1 p0)))
                                                         (b1 (wrap 64 (ash 1 p1)))
                                                         (s0 (logand (ash start (- +lcode-sub-shift+)) 63))
                                                         (s1 (logand (ash end (- +lcode-sub-shift+)) 63))
                                                         (r (logand hit (lognot (logior b0 b1)))))
                                                    (declare (type u32 base) (type u8 s0 s1) (type u64 b0 b1 r))
                                                    (when (and (/= (logand hit b0) 0)
                                                               (/= (logand (aref *lcode-subpages* (+ base p0))
                                                                           (lcode-sub-mask s0 63))
                                                                   0))
                                                      (setq r (logior r b0)))
                                                    (when (and (/= (logand hit b1) 0)
                                                               (/= (logand (aref *lcode-subpages* (+ base p1))
                                                                           (lcode-sub-mask 0 s1))
                                                                   0))
                                                      (setq r (logior r b1)))
                                                    r))))
                                (declare (type u64 real-hit))
                                (if (= real-hit 0) nil (progn (lcode-bump-pages inst real-hit) t)))
                             `(progn (lcode-bump-pages inst hit) t)))))))))

       (defun lcode-written (addr nbytes)
         "the guest's own write (a store, its DMA), for the instance armed by
          the run loop: a hit on a code page leaves the block after it ->
          t then (the ISA's write hook: a native store's block leaves on t)"
         (declare (type u32 addr nbytes))
         (let ((inst (host-lcode-unit)))
           (unless (= inst +lcode-none+) (host-rec-count-add +lcode-count-told+ 1))
           (if (and (/= inst +lcode-none+) (lcode-wrote inst addr nbytes))
               (progn (host-lcode-leave-set 1) t)
               nil)))

       (defun lcode-same-p (slot mem pc &optional (start 0))
         "does MEM hold block SLOT's words at PC from index START?"
         (declare (type u32 slot pc start) (type ,mem-type mem))
         (let ((at (aref *lcode-at* slot)) (len (aref *lcode-len* slot)) (i start) (same t))
           (declare (type u32 at len i))
           (loop
             (when (>= i len) (return))
             (unless (= (aref *lcode-pool* (+ at i))
                        (,fetch mem (logand (+ pc (* +lcode-insn-bytes+ i)) +lcode-addr-mask+)))
               (setq same nil)
               (return))
             (setq i (+ i 1)))
           same))

       (defun lcode-home (pc w0)
         "the first slot the blocks at PC starting with instruction word W0 are
          probed from: mixing W0 spreads different jobs loaded at the same
          address across separate slots instead of clustering them"
         (declare (type u32 pc) (type ,word w0))
         (ash (wrap 64 (* (logxor (ash pc ,(- word-shift)) (wrap 64 (* w0 #x517CC1B727220A95)))
                          #x9E3779B97F4A7C15))
              (- +lcode-slot-bits+ 64)))

       (defun lcode-probe (mem pc)
         "the block whose words MEM holds at PC, or none"
         (declare (type ,mem-type mem) (type u32 pc))
         (let* ((w0 (,fetch mem (logand pc +lcode-addr-mask+)))
                (s (lcode-home pc w0)) (key (+ pc 1)))
           (declare (type ,word w0) (type u32 s key))
           (loop
             (let ((tag (host-lcode-tag *lcode-tag* s)))
               (when (= tag 0) (return +lcode-none+))
               (when (and (= tag key)
                          (= (aref *lcode-pool* (aref *lcode-at* s)) w0)
                          (lcode-same-p s mem pc 1))
                 (return s)))
             (setq s (logand (+ s 1) (- +lcode-slots+ 1))))))

       (defun lcode-fast (inst pc)
         "INST's fast entry for PC"
         (declare (type u32 inst pc))
         (logior (ash inst +lcode-fast-bits+)
                 (logand (ash pc ,(- word-shift)) (- (ash 1 +lcode-fast-bits+) 1))))

       (defun lcode-checked (inst pc slot)
         "block SLOT at PC is INST's in its current epoch: the fast entry, and
          its pages and subpages are marked as code"
         (declare (type u32 inst pc slot))
         (let* ((f (lcode-fast inst pc))
                (nbytes (* +lcode-insn-bytes+ (aref *lcode-len* slot)))
                (start (logand pc +lcode-addr-mask+))
                (end (logand (+ start (- nbytes 1)) +lcode-addr-mask+))
                (p0 (ash start (- +lcode-page-shift+)))
                (p1 (ash end (- +lcode-page-shift+))))
           (declare (type u32 f nbytes start end) (type u8 p0 p1))
           (setf (aref *lcode-ftag* f) (+ pc 1)
                 (aref *lcode-fepoch* f) (aref *lcode-epoch* inst)
                 (aref *lcode-fslot* f) slot)
           (if (and (= p0 p1) (<= start end))
               (let ((idx (+ (* inst 64) p0))
                     (bit (wrap 64 (ash 1 p0)))
                     (cp (aref *lcode-pages* inst)))
                 (declare (type u32 idx) (type u64 bit cp))
                 (when (= (logand cp bit) 0)
                   (setf (aref *lcode-pages* inst) (logior cp bit)))
                 ,@(when two-level
                     `((let* ((s0 (logand (ash start (- +lcode-sub-shift+)) 63))
                              (s1 (logand (ash end (- +lcode-sub-shift+)) 63))
                              (smask (lcode-sub-mask s0 s1))
                              (cur (aref *lcode-subpages* idx)))
                         (declare (type u8 s0 s1) (type u64 smask cur))
                         (when (/= (logand cur smask) smask)
                           (setf (aref *lcode-subpages* idx) (logior cur smask)))))))
               (progn
                 (setf (aref *lcode-pages* inst)
                       (logior (aref *lcode-pages* inst) (lcode-range-pages pc nbytes)))
                 ,@(when two-level
                     `((let ((base (* inst 64))
                             (s0 (logand (ash start (- +lcode-sub-shift+)) 63))
                             (s1 (logand (ash end (- +lcode-sub-shift+)) 63)))
                         (declare (type u32 base) (type u8 s0 s1))
                         (if (and (= p0 p1) (> start end))
                             (dotimes (p 64) (setf (aref *lcode-subpages* (+ base p)) #xFFFFFFFFFFFFFFFF))
                             (progn
                               (setf (aref *lcode-subpages* (+ base p0))
                                     (logior (aref *lcode-subpages* (+ base p0)) (lcode-sub-mask s0 63))
                                     (aref *lcode-subpages* (+ base p1))
                                     (logior (aref *lcode-subpages* (+ base p1)) (lcode-sub-mask 0 s1)))
                               (let ((p (logand (+ p0 1) 63)))
                                 (declare (type u8 p))
                                 (loop while (/= p p1) do
                                   (setf (aref *lcode-subpages* (+ base p)) #xFFFFFFFFFFFFFFFF)
                                   (setq p (logand (+ p 1) 63))))))))))))
         slot)

       (defun lcode-stale (inst pc)
         "check mode: the block at PC of INST changed with no write told"
         (declare (type u32 inst pc))
         (host-rec-count-add +lcode-count-stale+ 1)
         (host-write-string "local code: instance ") (host-write-udec inst)
         (host-write-string ", block at ") (host-write-hex pc 8)
         (host-write-string ": its memory changed and no write was told")
         (host-newline)
         nil)

       (defun lcode-fresh-p (inst f pc)
         "does fast entry F (for PC, its tag checked) hold: at the instance's
          current epoch immediately, or when its block's pages (one or two)
          were last written no later than its epoch (in which case refresh the
          entry's epoch to the current one so later hits take the 1-compare path)?"
         (declare (type u32 inst f pc))
         (let ((e (aref *lcode-fepoch* f))
               (cur (aref *lcode-epoch* inst)))
           (declare (type u64 e cur))
           (or (= e cur)
               (let* ((end (+ pc (- (* +lcode-insn-bytes+ (aref *lcode-len* (aref *lcode-fslot* f))) 1)))
                      (p0 (ash (logand pc +lcode-addr-mask+) (- +lcode-page-shift+)))
                      (p1 (ash (logand end +lcode-addr-mask+) (- +lcode-page-shift+))))
                 (declare (type u32 end p0 p1))
                 (when (and (<= (aref *lcode-stamp* (+ (* inst 64) p0)) e)
                            (<= (aref *lcode-stamp* (+ (* inst 64) p1)) e))
                   (setf (aref *lcode-fepoch* f) cur)
                   t)))))

       (defun lcode-find (inst mem pc)
         "the block of instance INST at PC (its memory MEM), or none: it is
          to be translated (lcode-commit)"
         (declare (type u32 inst pc) (type ,mem-type mem))
         (let* ((f (lcode-fast inst pc))
                (hit (and (= (aref *lcode-ftag* f) (+ pc 1)) (lcode-fresh-p inst f pc))))
           (when (and hit (= *lcode-check* 1) (not (lcode-same-p (aref *lcode-fslot* f) mem pc)))
             (lcode-stale inst pc)
             (setq hit nil))
           (if hit
               (aref *lcode-fslot* f)
               (let ((s (lcode-probe mem pc)))
                 (if (= s +lcode-none+)
                     s
                     (progn (host-rec-count-add +lcode-count-found+ 1)
                            (lcode-checked inst pc s)))))))

       (defun lcode-reference-probe (inst pc left)
         "reference of the local-code fast-table probe for instance INST at PC within LEFT instructions:
          returns the target slot when the fast entry matches PC, is not marked noprobe, fits in LEFT,
          and neither page p0 nor p1 was stamped after its epoch; else +lcode-none+"
         (declare (type u32 inst pc left))
         (let* ((mpc (logand pc +lcode-addr-mask+))
                (f (lcode-fast inst mpc)))
           (declare (type u32 mpc f))
           (if (/= (aref *lcode-ftag* f) (+ mpc 1))
               +lcode-none+
               (let* ((slot (aref *lcode-fslot* f))
                      (e (aref *lcode-fepoch* f))
                      (len (aref *lcode-len* slot)))
                 (declare (type u32 slot) (type u64 e) (type u8 len))
                 (if (or (/= (aref *lcode-noprobe* slot) 0) (= len 0) (> len left))
                     +lcode-none+
                     (let* ((end (logand (+ mpc (- (* +lcode-insn-bytes+ len) 1)) +lcode-addr-mask+))
                            (p0 (ash mpc (- +lcode-page-shift+)))
                            (p1 (ash end (- +lcode-page-shift+)))
                            (base (* inst 64)))
                       (declare (type u32 end base) (type u8 p0 p1))
                       (if (and (<= (aref *lcode-stamp* (+ base p0)) e)
                                (<= (aref *lcode-stamp* (+ base p1)) e))
                           (progn (setq *ref-chain-probed* (+ *ref-chain-probed* 1)) slot)
                           +lcode-none+)))))))

       (defun lcode-room-p (n)
         "can a block of N words go in without dropping every block?"
         (declare (type u32 n))
         (and (< *lcode-held* +lcode-held-max+) (<= (+ *lcode-used* n) +lcode-pool-words+)))

       (defun lcode-insert (inst mem pc n entry mask cell &optional (noprobe 0))
         "the block of N words at PC of INST, its code at ENTRY in the region,
          MASK its native instructions, CELL its first link cell, and NOPROBE
          (1 when links and probes must not enter it) -> its slot"
         (declare (type u32 inst pc n entry cell) (type u64 mask) (type u8 noprobe) (type ,mem-type mem))
         (let* ((w0 (,fetch mem (logand pc +lcode-addr-mask+)))
                (s (lcode-home pc w0)) (at *lcode-used*))
           (declare (type ,word w0) (type u32 s at))
           (loop (when (= (aref *lcode-tag* s) 0) (return))
                 (setq s (logand (+ s 1) (- +lcode-slots+ 1))))
           (dotimes (i n)
             (setf (aref *lcode-pool* (+ at i)) (,fetch mem (logand (+ pc (* +lcode-insn-bytes+ i)) +lcode-addr-mask+))))
           (setf (aref *lcode-held-at* *lcode-held*) s
                 (aref *lcode-at* s) at
                 (aref *lcode-len* s) n
                 (aref *lcode-noprobe* s) noprobe
                 (aref *lcode-entry* s) entry
                 (aref *lcode-mask* s) mask
                 (aref *lcode-cell* s) cell)
           (host-lcode-tag-set *lcode-tag* s (+ pc 1))
           (setq *lcode-used* (+ at n)
                 *lcode-held* (+ *lcode-held* 1)
                 *lcode-blocks* (wrap 64 (+ *lcode-blocks* 1)))
           (lcode-checked inst pc s)))

       (defun lcode-commit (inst mem pc n entry mask &optional (cell 0) (noprobe 0))
         "the block just written in *rec-code* (*rec-pos* bytes, ENTRY its
          entry in them) for the N words at PC of INST, CELL its first link
          cell (a linking guest's; 0: none), NOPROBE 1 when links and probes
          must not enter it: copied to the region and put in the table -> its
          slot, or +rec-no-room+ when the region or a table is full. The
          translation lock held"
         (declare (type u32 inst pc n entry cell) (type u64 mask) (type u8 noprobe) (type ,mem-type mem))
         (if (rec-no-room-p *rec-pos* (if (lcode-room-p n) 0 1))
             +rec-no-room+
             (let ((pm (host-lcode-prof-enabled)) (bid 0))
               (declare (type u8 pm) (type u32 bid))
               (when (/= pm 0)
                 (setq bid (host-lcode-prof-alloc-bid))
                 (when (and (= pm 2) (> *rec-prof-imm* 0))
                   (let ((a (wrap 64 (+ (host-lcode-prof-count-base) (* (the u64 bid) 8)))))
                     (declare (type u64 a))
                     (dotimes (k 8)
                       (setf (aref *rec-code* (+ (- *rec-prof-imm* 8) k)) (ldb (byte 8 (* 8 k)) a))))))
               (rec-bytes-block pc)
               (let* ((at (rec-code-commit +rec-by-content+))
                      (slot (lcode-insert inst mem pc n (+ at entry) mask cell noprobe)))
                 (declare (type u32 at slot))
                 (when (/= pm 0)
                   (host-lcode-prof-record bid slot pc n at entry *rec-pos* mask *rec-prof-ipos* *rec-prof-words* *rec-code*))
                 slot))))

       (defun lcode-count-run (slot n)
         "count a run of block SLOT that ran N guest instructions (the first N)"
         (declare (type u32 slot n))
         (host-rec-count-add +lcode-count-entered+ 1)
         (host-rec-count-add +lcode-count-ran+ n)
         (host-rec-count-add +lcode-count-ran-native+
                             (logcount (if (>= n 64)
                                           (aref *lcode-mask* slot)
                                           (logand (aref *lcode-mask* slot) (- (ash 1 n) 1)))))
         n))))
