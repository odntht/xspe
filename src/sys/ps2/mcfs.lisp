;;;; mcfs.lisp - the PS2 memory card's file system on the cards of --cards: MCMAN's, for FILEIO's mc0: and mc1:.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; MCMAN keeps a card as clusters of two 512-byte pages ([PS2SDK] iop/memorycard/mcman/src, read for facts:
;;;; ps2mc_fio.c, main.c, mcdev.c; libmc-common.h). This is that file system as HLE, on the bytes of mcard.lisp's
;;;; cards (*MC-DATA*), so a card it writes is one MCMAN reads and the other way round:
;;;;  - cluster 0 the superblock: "Sony PS2 Memory Card Format 1.2.0.0", the page and cluster sizes, the clusters
;;;;    of the card, ALLOC_OFFSET (#x34: the first allocatable cluster, which FAT links and entries count from),
;;;;    the root's cluster, the backup blocks, the indirect FAT clusters (#x50), the bad blocks, the card's type 2
;;;;    and flags #x52, MAX_ALLOCATABLE_CLUSTERS (#x170);
;;;;  - an indirect FAT cluster: the FAT's clusters; a FAT entry a word, bit 31 set for a cluster in use, its low
;;;;    bits the next one or #x7FFFFFFF at a chain's end; #x7FFFFFFF a free cluster;
;;;;  - a directory: entries of 512 bytes, two a cluster, its length in the entry that names it (the root's in
;;;;    its own "."): the mode (#x8000 exists, #x2000 hidden, #x400 set at creation, #x80 closed, #x20 a
;;;;    directory, #x10 a file, #x4 #x2 #x1 rwx), the length (bytes, or a directory's entries), the times
;;;;    created and modified (8 bytes: 0, seconds, minutes, hours, day, month, the year's two bytes), the first
;;;;    cluster, and for "." the cluster and index of the entry that names the directory, the name (32 bytes);
;;;;  - each page written with its ECC in the spare bytes, 3 for each 128 bytes and four zeros (McDataChecksum).
;;;; A blank card is MCMAN's format of a card with no bad block (mcman_format2): the superblock, the indirect FAT
;;;; in cluster 8, the FAT in 9 to 40, the root's "." and ".." in cluster 41, every other page erased (FFh).
;;;; The calls are MCMAN's, with its results (sceMcRes*: -2 not formatted, -3 full, -4 no entry, -5 denied, -6 not
;;;; empty, -7 no handle left; mcdev.c's mcman_ioerrcode turns them into ioman's errors for FILEIO), its three
;;;; handles, and its rules: an open that creates a file over one replaces it, a directory made where one is
;;;; answers no entry, a written file's entry gets its length, first cluster and the closed bit at its close, a
;;;; removed entry keeps its chain with bit 31 cleared. The time written is the HLE's clock, 2001-01-01 00:00:00
;;;; (CDVDFSV's clock answers January 2001, iop.lisp).

(in-package :sys.ps2)

(defconstant +mcfs-free+ #x7FFFFFFF)
(defconstant +mcfs-last+ #xFFFFFFFF)
(defconstant +mcm-r+ 1)
(defconstant +mcm-w+ 2)
(defconstant +mcm-x+ 4)
(defconstant +mcm-file+ #x10)
(defconstant +mcm-dir+ #x20)
(defconstant +mcm-closed+ #x80)
(defconstant +mcm-exists+ #x8000)
(defconstant +mcfs-create-dir+ #x40)
(defconstant +mcfs-create-file+ #x200)

;; the three handles of MCMAN (MAX_FDHANDLES): 0 free, 1 a file, 2 a directory; the entry's directory cluster and
;; index, its parent's, the first data cluster, the size, the position, read and write allowed, written since open
(declaim (type (simple-array (unsigned-byte 32) (3)) *mch-state* *mch-slot* *mch-cl* *mch-idx* *mch-pcl* *mch-pidx*
               *mch-first* *mch-size* *mch-pos* *mch-rd* *mch-wr* *mch-written*))
(defparameter *mch-state* (make-array 3 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *mch-slot* (make-array 3 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *mch-cl* (make-array 3 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *mch-idx* (make-array 3 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *mch-pcl* (make-array 3 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *mch-pidx* (make-array 3 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *mch-first* (make-array 3 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *mch-size* (make-array 3 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *mch-pos* (make-array 3 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *mch-rd* (make-array 3 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *mch-wr* (make-array 3 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *mch-written* (make-array 3 :element-type '(unsigned-byte 32) :initial-element 0))

;; pages written since the last flush, slot * 16384 + page: their ECC is made and they go back to the card's file
(declaim (type (simple-array (unsigned-byte 32) (64)) *mcfs-dirty*) (type (unsigned-byte 32) *mcfs-ndirty*))
(defparameter *mcfs-dirty* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *mcfs-ndirty* 0)

;; what MCFS-FIND found: the entry (or, for 1, the directory to create in), the first free index there, and the
;; last name's start and length in guest memory
(declaim (type (unsigned-byte 32) *mcf-cl* *mcf-idx* *mcf-maxent* *mcf-name* *mcf-nlen*))
(defparameter *mcf-cl* 0)
(defparameter *mcf-idx* 0)
(defparameter *mcf-maxent* 0)
(defparameter *mcf-name* 0)
(defparameter *mcf-nlen* 0)

;;; ---- bytes, pages, ECC ------------------------------------------------------------------------

(defun mcfs-at (slot a)
  "the index in *MC-DATA* of byte A of the card in SLOT, A a cluster's number times 1024 plus the byte in it"
  (declare (type (unsigned-byte 32) slot a))
  (+ (* slot +mc-bytes+) (* (floor a 512) +mc-sector+) (mod a 512)))

(defun mcfs-r8 (slot a)
  (declare (type (unsigned-byte 32) slot a))
  (aref *mc-data* (mcfs-at slot a)))

(defun mcfs-r32 (slot a)
  (declare (type (unsigned-byte 32) slot a))
  (let ((i (mcfs-at slot a)))
    (logior (aref *mc-data* i) (ash (aref *mc-data* (+ i 1)) 8) (ash (aref *mc-data* (+ i 2)) 16)
            (ash (aref *mc-data* (+ i 3)) 24))))

(defun mcfs-dirty (slot a)
  "the page of byte A is to be flushed"
  (declare (type (unsigned-byte 32) slot a))
  (let ((p (+ (* slot 16384) (floor a 512))))
    (declare (type (unsigned-byte 32) p))
    (dotimes (k *mcfs-ndirty*) (when (= (aref *mcfs-dirty* k) p) (return-from mcfs-dirty nil)))
    (when (= *mcfs-ndirty* 64) (mcfs-flush))
    (setf (aref *mcfs-dirty* *mcfs-ndirty*) p)
    (setq *mcfs-ndirty* (+ *mcfs-ndirty* 1)))
  nil)

(defun mcfs-w8 (slot a v)
  (declare (type (unsigned-byte 32) slot a v))
  (setf (aref *mc-data* (mcfs-at slot a)) (logand v #xFF))
  (mcfs-dirty slot a))

(defun mcfs-w32 (slot a v)
  (declare (type (unsigned-byte 32) slot a v))
  (dotimes (k 4) (setf (aref *mc-data* (mcfs-at slot (+ a k))) (ldb (byte 8 (* 8 k)) v)))
  (mcfs-dirty slot a))

(defun mcfs-xor (b)
  "McDataChecksum's table entry for byte B: a bit's own entry is #x80, its number times 16 and 7 less its number,
   and a byte's the xor of its bits' (mcman_xortable is this, entry for entry)"
  (declare (type (unsigned-byte 32) b))
  (let ((r 0))
    (declare (type (unsigned-byte 32) r))
    (dotimes (k 8) (when (logbitp k b) (setq r (logxor r (logior #x80 (ash k 4) (- 7 k))))))
    r))

(defun mcfs-page-ecc (slot page)
  "the ECC of PAGE of the card in SLOT into its spare bytes: three for each 128 bytes, then four zeros"
  (declare (type (unsigned-byte 32) slot page))
  (let ((base (+ (* slot +mc-bytes+) (* page +mc-sector+))))
    (declare (type (unsigned-byte 32) base))
    (dotimes (c 4)
      (let ((a2 0) (a3 0) (t0 0))
        (declare (type (unsigned-byte 32) a2 a3 t0))
        (dotimes (i 128)
          (let ((v (mcfs-xor (aref *mc-data* (+ base (* c 128) i)))))
            (declare (type (unsigned-byte 32) v))
            (setq a2 (logxor a2 v))
            (when (logbitp 7 v) (setq a3 (logxor a3 (logxor i #xFF)) t0 (logxor t0 i)))))
        (setf (aref *mc-data* (+ base 512 (* 3 c))) (logand (logxor a2 #xFF) #x77)
              (aref *mc-data* (+ base 513 (* 3 c))) (logand (logxor a3 #xFF) #x7F)
              (aref *mc-data* (+ base 514 (* 3 c))) (logand (logxor t0 #xFF) #x7F))))
    (dotimes (k 4) (setf (aref *mc-data* (+ base 524 k)) 0)))
  nil)

(defun mcfs-flush ()
  "the pages written since the last flush: their ECC, and back to their card's file"
  (dotimes (k *mcfs-ndirty*)
    (let* ((p (aref *mcfs-dirty* k)) (slot (floor p 16384)) (page (mod p 16384)))
      (declare (type (unsigned-byte 32) p slot page))
      (mcfs-page-ecc slot page)
      (mc-save slot page 1)))
  (setq *mcfs-ndirty* 0)
  nil)

;;; ---- the superblock, the FAT, entries ---------------------------------------------------------

(defmacro mcfs-alloc (slot) `(mcfs-r32 ,slot #x34))

(defun mcfs-formatted-p (slot)
  "does the card in SLOT start with MCMAN's superblock magic?"
  (declare (type (unsigned-byte 32) slot))
  (and (= (mcfs-r32 slot 0) #x796E6F53) (= (mcfs-r32 slot 4) #x32535020) (= (mcfs-r32 slot 8) #x6D654D20)
       (= (mcfs-r32 slot 12) #x2079726F) (= (mcfs-r32 slot 16) #x64726143) (= (mcfs-r32 slot 20) #x726F4620)
       (= (mcfs-r32 slot 24) #x2074616D)))

(defun mcfs-fat-place (slot idx)
  "where FAT entry IDX is: its cluster times 1024 plus its byte, through the indirect FAT"
  (declare (type (unsigned-byte 32) slot idx))
  (let* ((ifc (mcfs-r32 slot (+ #x50 (* 4 (floor idx 65536)))))
         (fat (mcfs-r32 slot (+ (* ifc 1024) (* 4 (mod (floor idx 256) 256))))))
    (declare (type (unsigned-byte 32) ifc fat))
    (+ (* fat 1024) (* 4 (mod idx 256)))))

(defun mcfs-fat (slot idx)
  (declare (type (unsigned-byte 32) slot idx))
  (mcfs-r32 slot (mcfs-fat-place slot idx)))

(defun mcfs-set-fat (slot idx v)
  (declare (type (unsigned-byte 32) slot idx v))
  (mcfs-w32 slot (mcfs-fat-place slot idx) v))

(defun mcfs-entry (slot cl idx)
  "where entry IDX of the directory whose first cluster is CL is (its cluster times 1024 plus its byte), its
   chain followed in the FAT; #xFFFFFFFF past the chain's end"
  (declare (type (unsigned-byte 32) slot cl idx))
  (let ((c cl))
    (declare (type (unsigned-byte 32) c))
    (dotimes (k (floor idx 2))
      (let ((f (mcfs-fat slot c)))
        (declare (type (unsigned-byte 32) f))
        (when (or (< f #x80000000) (= (logand f #x7FFFFFFF) +mcfs-free+)) (return-from mcfs-entry #xFFFFFFFF))
        (setq c (logand f #x7FFFFFFF))))
    (+ (* (+ (mcfs-alloc slot) c) 1024) (* 512 (mod idx 2)))))

(defmacro mcfs-mode (slot e) `(logand (mcfs-r32 ,slot ,e) #xFFFF))

(defun mcfs-set-mode (slot e m)
  (declare (type (unsigned-byte 32) slot e m))
  (mcfs-w8 slot e (logand m #xFF))
  (mcfs-w8 slot (+ e 1) (ldb (byte 8 8) m)))

(defun mcfs-stamp (slot a)
  "the HLE's clock, 2001-01-01 00:00:00, as MCMAN writes a time at A"
  (declare (type (unsigned-byte 32) slot a))
  (dotimes (k 4) (mcfs-w8 slot (+ a k) 0))
  (mcfs-w8 slot (+ a 4) 1) (mcfs-w8 slot (+ a 5) 1) (mcfs-w8 slot (+ a 6) #xD1) (mcfs-w8 slot (+ a 7) #x07))

(defun mcfs-copy-time (slot to from)
  (declare (type (unsigned-byte 32) slot to from))
  (dotimes (k 8) (mcfs-w8 slot (+ to k) (mcfs-r8 slot (+ from k)))))

(defun mcfs-find-free (slot)
  "the first free cluster, now the last of a chain of its own (mcman_findfree2), or -3 (full)"
  (declare (type (unsigned-byte 32) slot))
  (let ((max (mcfs-r32 slot #x170)))
    (declare (type (unsigned-byte 32) max))
    (dotimes (i max)
      (when (< (mcfs-fat slot i) #x80000000)
        (mcfs-set-fat slot i +mcfs-last+)
        (return-from mcfs-find-free i)))
    -3))

;;; ---- the format --------------------------------------------------------------------------------

(defun mcfs-format (slot)
  "the card in SLOT blank: erased, then MCMAN's format of a card with no bad block, every page it wrote with its
   ECC (mcman_format2)"
  (declare (type (unsigned-byte 32) slot))
  (let ((base (* slot +mc-bytes+)))
    (declare (type (unsigned-byte 32) base))
    (dotimes (i +mc-bytes+) (setf (aref *mc-data* (+ base i)) #xFF)))
  (setq *mcfs-ndirty* 0)
  ;; the superblock: the magic and version, then the card's shape
  (mcfs-w32 slot 0 #x796E6F53) (mcfs-w32 slot 4 #x32535020) (mcfs-w32 slot 8 #x6D654D20)
  (mcfs-w32 slot 12 #x2079726F) (mcfs-w32 slot 16 #x64726143) (mcfs-w32 slot 20 #x726F4620)
  (mcfs-w32 slot 24 #x2074616D) (mcfs-w32 slot 28 #x2E322E31) (mcfs-w32 slot 32 #x00302E30) (mcfs-w32 slot 36 0)
  (mcfs-w32 slot #x28 (logior 512 (ash 2 16)))            ; 512 bytes a page, 2 pages a cluster
  (mcfs-w32 slot #x2C (logior 16 (ash #xFF00 16)))        ; 16 pages a block, the word after it
  (mcfs-w32 slot #x30 8192)                                ; clusters of the card
  (mcfs-w32 slot #x34 41)                                  ; the first allocatable cluster
  (mcfs-w32 slot #x38 8135)                                ; the end of the allocatable ones, from 41
  (mcfs-w32 slot #x3C 0)                                   ; the root's first cluster
  (mcfs-w32 slot #x40 1023)                                ; backup blocks: the last two
  (mcfs-w32 slot #x44 1022)
  (mcfs-w32 slot #x48 0) (mcfs-w32 slot #x4C 0)
  (mcfs-w32 slot #x50 8)                                   ; the indirect FAT
  (loop for k from 1 below 32 do (mcfs-w32 slot (+ #x50 (* 4 k)) 0))
  (dotimes (k 32) (mcfs-w32 slot (+ #xD0 (* 4 k)) #xFFFFFFFF))   ; no bad block
  (mcfs-w32 slot #x150 (logior 2 (ash #x52 8)))            ; type 2, flags #x52
  (mcfs-w32 slot #x154 1024) (mcfs-w32 slot #x158 256) (mcfs-w32 slot #x15C 8)
  (mcfs-w32 slot #x160 #xFFFFFFFF)                         ; cardform as mcman_format2 leaves it written
  (loop for o from #x164 below #x170 by 4 do (mcfs-w32 slot o 0))
  (mcfs-w32 slot #x170 8001)                               ; the allocatable clusters
  (loop for o from #x174 below #x180 by 4 do (mcfs-w32 slot o 0))
  ;; the indirect FAT names the FAT's 32 clusters; the FAT: the root's cluster the last of its chain, the rest free
  (dotimes (k 32) (mcfs-w32 slot (+ (* 8 1024) (* 4 k)) (+ 9 k)))
  (dotimes (i 8135) (mcfs-set-fat slot i (if (= i 0) +mcfs-last+ +mcfs-free+)))
  ;; the root: "." (length 2, itself) and ".." (hidden), in a zeroed cluster
  (let ((root (* 41 1024)))
    (declare (type (unsigned-byte 32) root))
    (dotimes (k 1024) (mcfs-w8 slot (+ root k) 0))
    (mcfs-set-mode slot root #x8427) (mcfs-w32 slot (+ root 4) 2) (mcfs-stamp slot (+ root 8))
    (mcfs-copy-time slot (+ root 24) (+ root 8)) (mcfs-w8 slot (+ root 64) 46)
    (let ((dd (+ root 512)))
      (declare (type (unsigned-byte 32) dd))
      (mcfs-set-mode slot dd #xA426) (mcfs-copy-time slot (+ dd 8) (+ root 8))
      (mcfs-copy-time slot (+ dd 24) (+ root 8)) (mcfs-w8 slot (+ dd 64) 46) (mcfs-w8 slot (+ dd 65) 46)))
  (mcfs-flush)
  nil)

;;; ---- finding a path ----------------------------------------------------------------------------

(defun mcfs-name= (slot e name n)
  "is the entry at E named by the N bytes at guest NAME?"
  (declare (type (unsigned-byte 32) slot e name n))
  (when (> n 32) (return-from mcfs-name= nil))
  (dotimes (k n) (unless (= (mcfs-r8 slot (+ e 64 k)) (ram-read8 (+ name k))) (return-from mcfs-name= nil)))
  (or (= n 32) (= (mcfs-r8 slot (+ e 64 n)) 0)))

(defun mcfs-find (slot name)
  "the path at guest NAME (NUL-ended; a leading / or none: from the root) on the card in SLOT -> 0 found
   (*MCF-CL* *MCF-IDX* its entry), 1 all but the last found (*MCF-CL* *MCF-IDX* the directory's entry), 2 a directory on the way missing, 3 one not readable and searchable; *MCF-MAXENT* the
   first free index in the last directory searched, else its length, *MCF-NAME* *MCF-NLEN* the last name
   (mcman_cachedirentry, mcman_getdirinfo)"
  (declare (type (unsigned-byte 32) slot name))
  (let ((p name) (cl 0) (idx 0))
    (declare (type (unsigned-byte 32) p cl idx))
    (when (= (ram-read8 p) 47) (setq p (+ p 1)))
    (setq *mcf-cl* 0 *mcf-idx* 0 *mcf-maxent* 0 *mcf-name* p *mcf-nlen* 0)
    (loop
      (when (= (ram-read8 p) 0) (setq *mcf-cl* cl *mcf-idx* idx) (return-from mcfs-find 0))
      (let* ((e (mcfs-entry slot cl idx)) (q p))
        (declare (type (unsigned-byte 32) e q))
        (when (/= (logand (mcfs-mode slot e) 5) 5) (return-from mcfs-find 3))
        (loop until (or (= (ram-read8 q) 0) (= (ram-read8 q) 47)) do (setq q (+ q 1)))
        (let* ((n (- q p)) (dcl (mcfs-r32 slot (+ e 16))) (dlen (mcfs-r32 slot (+ e 4))) (found #xFFFFFFFF))
          (declare (type (unsigned-byte 32) n dcl dlen found))
          (setq *mcf-maxent* dlen *mcf-name* p *mcf-nlen* n)
          (cond ((and (= n 1) (= (ram-read8 p) 46)) (setq found #xFFFFFFFE))
                ((and (= n 2) (= (ram-read8 p) 46) (= (ram-read8 (+ p 1)) 46))
                 (let* ((self (mcfs-entry slot dcl 0))
                        (up (mcfs-entry slot (mcfs-r32 slot (+ self 16)) 0)))
                   (declare (type (unsigned-byte 32) self up))
                   (setq cl (mcfs-r32 slot (+ up 16)) idx (mcfs-r32 slot (+ up 20)) found #xFFFFFFFE)))
                (t (dotimes (i dlen)
                     (let ((f (mcfs-entry slot dcl i)))
                       (declare (type (unsigned-byte 32) f))
                       (if (logbitp 15 (mcfs-mode slot f))
                           (when (and (= found #xFFFFFFFF) (mcfs-name= slot f p n)) (setq found i))
                           (when (< i *mcf-maxent*) (setq *mcf-maxent* i)))))))
          (cond ((= found #xFFFFFFFF)
                 (when (and (= (ram-read8 q) 47) (/= (ram-read8 (+ q 1)) 0)) (return-from mcfs-find 2))
                 (setq *mcf-cl* cl *mcf-idx* idx)
                 (return-from mcfs-find 1))
                ((/= found #xFFFFFFFE) (setq cl dcl idx found)))
          (setq p (if (= (ram-read8 q) 47) (+ q 1) q)))))))

;;; ---- MCMAN's calls -----------------------------------------------------------------------------

(defun mcfs-handle-free ()
  "a free handle, or 3"
  (dotimes (h 3) (when (= (aref *mch-state* h) 0) (return-from mcfs-handle-free h)))
  3)

(defun mcfs-open-on (slot cl idx)
  "is entry IDX of directory CL open in a handle?"
  (declare (type (unsigned-byte 32) slot cl idx))
  (dotimes (h 3)
    (when (and (/= (aref *mch-state* h) 0) (= (aref *mch-slot* h) slot) (= (aref *mch-cl* h) cl)
               (= (aref *mch-idx* h) idx))
      (return-from mcfs-open-on t)))
  nil)

(defun mcfs-unlink (slot e)
  "the entry at E no longer exists, and its chain's clusters are free with their links kept (McSetDirEntryState)"
  (declare (type (unsigned-byte 32) slot e))
  (mcfs-set-mode slot e (logand (mcfs-mode slot e) #x7FFF))
  (let ((c (mcfs-r32 slot (+ e 16))))
    (declare (type (unsigned-byte 32) c))
    (when (< c #x80000000)
      (loop
        (let ((f (mcfs-fat slot c)))
          (declare (type (unsigned-byte 32) f))
          (mcfs-set-fat slot c (logand f #x7FFFFFFF))
          (when (= (logand f #x7FFFFFFF) +mcfs-free+) (return))
          (setq c (logand f #x7FFFFFFF))))))
  nil)

(defun mcfs-new-entry (slot pcl pidx flags)
  "an entry named *MCF-NAME* (*MCF-NLEN* bytes) at index *MCF-MAXENT* of the directory named by entry PIDX of
   directory PCL, the directory grown by a cluster when it needs one; a directory (FLAGS has #x40) gets a cluster
   with its \".\" and \"..\", a file none -> the entry's place, or a negative result"
  (declare (type (unsigned-byte 32) slot pcl pidx flags))
  (let* ((pe (mcfs-entry slot pcl pidx)) (dcl (mcfs-r32 slot (+ pe 16))) (len (mcfs-r32 slot (+ pe 4)))
         (idx *mcf-maxent*))
    (declare (type (unsigned-byte 32) pe dcl len idx))
    (when (= idx len)
      (when (= (mod len 2) 0)
        (let ((last dcl) (new (mcfs-find-free slot)))
          (declare (type (unsigned-byte 32) last) (type (signed-byte 32) new))
          (when (< new 0) (return-from mcfs-new-entry new))
          (dotimes (k (- (floor len 2) 1)) (setq last (logand (mcfs-fat slot last) #x7FFFFFFF)))
          (mcfs-set-fat slot last (logior new #x80000000))))
      (mcfs-w32 slot (+ pe 4) (+ len 1)))
    (let ((dir (logbitp 6 flags)) (dc 0))
      (declare (type (unsigned-byte 32) dc))
      (when dir
        (let ((c (mcfs-find-free slot)))
          (declare (type (signed-byte 32) c))
          (when (< c 0) (return-from mcfs-new-entry c))
          (setq dc c)))
      (mcfs-stamp slot (+ pe 24))
      (let ((e (mcfs-entry slot dcl idx)))
        (declare (type (unsigned-byte 32) e))
        (dotimes (k 512) (mcfs-w8 slot (+ e k) 0))
        (dotimes (k (min *mcf-nlen* 32)) (mcfs-w8 slot (+ e 64 k) (ram-read8 (+ *mcf-name* k))))
        (mcfs-copy-time slot (+ e 8) (+ pe 24))
        (mcfs-copy-time slot (+ e 24) (+ pe 24))
        (if dir
            (let* ((d (* (+ (mcfs-alloc slot) dc) 1024)) (dd (+ d 512)) (pself (mcfs-entry slot dcl 0)))
              (declare (type (unsigned-byte 32) d dd pself))
              (mcfs-set-mode slot e #x8427) (mcfs-w32 slot (+ e 4) 2) (mcfs-w32 slot (+ e 16) dc)
              (dotimes (k 1024) (mcfs-w8 slot (+ d k) 0))
              (mcfs-set-mode slot d #x8427) (mcfs-copy-time slot (+ d 8) (+ e 8)) (mcfs-copy-time slot (+ d 24) (+ e 8))
              (mcfs-w32 slot (+ d 16) dcl) (mcfs-w32 slot (+ d 20) idx) (mcfs-w8 slot (+ d 64) 46)
              (mcfs-set-mode slot dd #x8427) (mcfs-copy-time slot (+ dd 8) (+ pself 8))
              (mcfs-copy-time slot (+ dd 24) (+ pself 8))
              (mcfs-w32 slot (+ dd 16) (mcfs-r32 slot (+ pself 16))) (mcfs-w32 slot (+ dd 20) (mcfs-r32 slot (+ pself 20)))
              (mcfs-w8 slot (+ dd 64) 46) (mcfs-w8 slot (+ dd 65) 46))
            (progn (mcfs-set-mode slot e #x8417) (mcfs-w32 slot (+ e 16) #xFFFFFFFF)))
        (setq *mcf-cl* dcl *mcf-idx* idx)
        e))))

(defun mcfs-open (slot name flags)
  "McOpen of the path at guest NAME on the card in SLOT with FLAGS (1 read, 2 write, #x40 make a directory, #x200
   make a file) -> a handle (0-2), 0 for a directory made, or a negative result (mcman_open2)"
  (declare (type (unsigned-byte 32) slot name flags))
  (unless (mcfs-formatted-p slot) (return-from mcfs-open -2))
  (let ((fl (if (logbitp 9 flags) (logior flags +mcm-w+) flags)) (h (mcfs-handle-free)))
    (declare (type (unsigned-byte 32) fl h))
    (when (= (ram-read8 name) 0) (return-from mcfs-open -4))
    (when (= h 3) (return-from mcfs-open -7))
    (let ((r (mcfs-find slot name)) (create (logtest fl (logior +mcfs-create-dir+ +mcfs-create-file+))))
      (declare (type (unsigned-byte 32) r))
      (case r
        (2 (return-from mcfs-open -4))
        (3 (return-from mcfs-open -5)))
      (when (and (= r 0) (logbitp 6 fl)) (return-from mcfs-open -4))
      (when (and (= r 1) (not create)) (return-from mcfs-open -4))
      (let ((pcl *mcf-cl*) (pidx *mcf-idx*))
        (declare (type (unsigned-byte 32) pcl pidx))
        (when (= r 0)
          (let* ((e (mcfs-entry slot *mcf-cl* *mcf-idx*)) (m (mcfs-mode slot e)) (self (mcfs-entry slot *mcf-cl* 0)))
            (declare (type (unsigned-byte 32) e m self))
            (when (and (logbitp 1 fl) (not (logbitp 1 m))) (return-from mcfs-open -5))
            (when (and (logbitp 0 fl) (not (logbitp 0 m))) (return-from mcfs-open -5))
            (setq pcl (mcfs-r32 slot (+ self 16)) pidx (mcfs-r32 slot (+ self 20)))
            (when (logbitp 5 m)
              (setf (aref *mch-state* h) 2 (aref *mch-slot* h) slot (aref *mch-cl* h) *mcf-cl* (aref *mch-idx* h) *mcf-idx*
                    (aref *mch-first* h) (mcfs-r32 slot (+ e 16)) (aref *mch-size* h) (mcfs-r32 slot (+ e 4))
                    (aref *mch-pos* h) 0 (aref *mch-rd* h) 0 (aref *mch-wr* h) 0 (aref *mch-written* h) 0)
              (mcfs-flush)
              (return-from mcfs-open h))
            (when (logbitp 1 fl)
              (dotimes (k 3)
                (when (and (/= (aref *mch-state* k) 0) (= (aref *mch-slot* k) slot) (= (aref *mch-cl* k) *mcf-cl*)
                           (= (aref *mch-idx* k) *mcf-idx*) (/= (aref *mch-wr* k) 0))
                  (return-from mcfs-open -5))))
            (if (logbitp 9 fl)
                (progn (mcfs-unlink slot e)
                       (when (< *mcf-idx* *mcf-maxent*) (setq *mcf-maxent* *mcf-idx*)))
                (progn
                  (setf (aref *mch-state* h) 1 (aref *mch-slot* h) slot (aref *mch-cl* h) *mcf-cl* (aref *mch-idx* h) *mcf-idx*
                        (aref *mch-pcl* h) pcl (aref *mch-pidx* h) pidx (aref *mch-first* h) (mcfs-r32 slot (+ e 16))
                        (aref *mch-size* h) (mcfs-r32 slot (+ e 4)) (aref *mch-pos* h) 0
                        (aref *mch-rd* h) (if (and (logbitp 0 fl) (logbitp 0 m)) 1 0)
                        (aref *mch-wr* h) (if (and (logbitp 1 fl) (logbitp 1 m)) 1 0) (aref *mch-written* h) 0)
                  (mcfs-flush)
                  (return-from mcfs-open h)))))
        (let ((e (mcfs-new-entry slot pcl pidx fl)))
          (declare (type (signed-byte 64) e))
          (when (< e 0) (mcfs-flush) (return-from mcfs-open e))
          (if (logbitp 6 fl)
              (progn (mcfs-flush) 0)
              (progn
                (setf (aref *mch-state* h) 1 (aref *mch-slot* h) slot (aref *mch-cl* h) *mcf-cl* (aref *mch-idx* h) *mcf-idx*
                      (aref *mch-pcl* h) pcl (aref *mch-pidx* h) pidx (aref *mch-first* h) #xFFFFFFFF
                      (aref *mch-size* h) 0 (aref *mch-pos* h) 0 (aref *mch-rd* h) (logand fl 1)
                      (aref *mch-wr* h) (ldb (byte 1 1) fl) (aref *mch-written* h) 0)
                (mcfs-flush)
                h)))))))

(defun mcfs-close2 (h)
  "handle H's file into its entry: its first cluster, length and modified time, the closed bit set when it was not
   written since open, cleared when it was; the parent's modified time (mcman_close2)"
  (declare (type (unsigned-byte 32) h))
  (let* ((slot (aref *mch-slot* h)) (e (mcfs-entry slot (aref *mch-cl* h) (aref *mch-idx* h))) (m (mcfs-mode slot e))
         (pe (mcfs-entry slot (aref *mch-pcl* h) (aref *mch-pidx* h))))
    (declare (type (unsigned-byte 32) slot e m pe))
    (mcfs-set-mode slot e (if (= (aref *mch-written* h) 0) (logior m +mcm-closed+) (logand m #xFF7F)))
    (mcfs-stamp slot (+ e 24))
    (mcfs-w32 slot (+ e 16) (aref *mch-first* h))
    (mcfs-w32 slot (+ e 4) (aref *mch-size* h))
    (mcfs-copy-time slot (+ pe 24) (+ e 24)))
  nil)

(defun mcfs-close (h)
  "McClose: handle H free; a file written since open gets its entry (MCFS-CLOSE2) -> 0, or -5 (no such handle)"
  (declare (type (unsigned-byte 32) h))
  (when (or (>= h 3) (= (aref *mch-state* h) 0)) (return-from mcfs-close -5))
  (setf (aref *mch-state* h) 0)
  (when (/= (aref *mch-written* h) 0)
    (setf (aref *mch-written* h) 0)
    (mcfs-close2 h)
    (mcfs-flush))
  0)

(defun mcfs-cluster-at (h k grow)
  "cluster K of handle H's chain (from the first allocatable one), the chain grown to it when GROW -> the cluster,
   #xFFFFFFFF past the end, or -3 (full)"
  (declare (type (unsigned-byte 32) h k grow))
  (let ((slot (aref *mch-slot* h)))
    (declare (type (unsigned-byte 32) slot))
    (when (= (aref *mch-first* h) #xFFFFFFFF)
      (when (= grow 0) (return-from mcfs-cluster-at #xFFFFFFFF))
      (let ((c (mcfs-find-free slot)))
        (declare (type (signed-byte 32) c))
        (when (< c 0) (return-from mcfs-cluster-at c))
        (setf (aref *mch-first* h) c)))
    (let ((c (aref *mch-first* h)))
      (declare (type (unsigned-byte 32) c))
      (dotimes (i k)
        (let ((f (mcfs-fat slot c)))
          (declare (type (unsigned-byte 32) f))
          (if (= (logand f #x7FFFFFFF) +mcfs-free+)
              (progn
                (when (= grow 0) (return-from mcfs-cluster-at #xFFFFFFFF))
                (let ((n (mcfs-find-free slot)))
                  (declare (type (signed-byte 32) n))
                  (when (< n 0) (return-from mcfs-cluster-at n))
                  (mcfs-set-fat slot c (logior n #x80000000))
                  (setq c n)))
              (setq c (logand f #x7FFFFFFF)))))
      c)))

(defun mcfs-read (h buf n)
  "McRead: up to N bytes of handle H's file from its position to guest BUF -> the bytes read, or -5"
  (declare (type (unsigned-byte 32) h buf n))
  (when (or (>= h 3) (/= (aref *mch-state* h) 1) (= (aref *mch-rd* h) 0)) (return-from mcfs-read -5))
  (let* ((slot (aref *mch-slot* h)) (pos (aref *mch-pos* h)) (size (aref *mch-size* h))
         (count (if (< pos size) (min n (- size pos)) 0)) (done 0))
    (declare (type (unsigned-byte 32) slot pos size count done))
    (loop while (< done count) do
      (let* ((at (+ pos done)) (c (mcfs-cluster-at h (floor at 1024) 0)) (off (mod at 1024))
             (part (min (- count done) (- 1024 off))))
        (declare (type (unsigned-byte 32) at c off part))
        (when (= c #xFFFFFFFF) (return))
        (let ((a (+ (* (+ (mcfs-alloc slot) c) 1024) off)))
          (declare (type (unsigned-byte 32) a))
          (dotimes (k part) (ram-write8 (+ buf done k) (mcfs-r8 slot (+ a k)))))
        (setq done (+ done part))))
    (setf (aref *mch-pos* h) (+ pos done))
    done))

(defun mcfs-write (h buf n)
  "McWrite: N bytes from guest BUF into handle H's file at its position, the chain grown as it needs; the entry
   written first, its closed bit cleared, and again after (mcman_write2) -> N, -3 (full) or -5"
  (declare (type (unsigned-byte 32) h buf n))
  (when (or (>= h 3) (/= (aref *mch-state* h) 1) (= (aref *mch-wr* h) 0)) (return-from mcfs-write -5))
  (let ((slot (aref *mch-slot* h)) (done 0))
    (declare (type (unsigned-byte 32) slot done))
    (when (and (> n 0) (= (aref *mch-written* h) 0))
      (setf (aref *mch-written* h) 1)
      (mcfs-close2 h))
    (loop while (< done n) do
      (let* ((at (aref *mch-pos* h)) (c (mcfs-cluster-at h (floor at 1024) 1)) (off (mod at 1024))
             (part (min (- n done) (- 1024 off))))
        (declare (type (unsigned-byte 32) at off part) (type (signed-byte 64) c))
        (when (< c 0) (mcfs-close2 h) (mcfs-flush) (return-from mcfs-write c))
        (let ((a (+ (* (+ (mcfs-alloc slot) c) 1024) off)))
          (declare (type (unsigned-byte 32) a))
          (dotimes (k part) (mcfs-w8 slot (+ a k) (ram-read8 (+ buf done k)))))
        (setf (aref *mch-pos* h) (+ at part))
        (when (> (aref *mch-pos* h) (aref *mch-size* h)) (setf (aref *mch-size* h) (aref *mch-pos* h)))
        (setq done (+ done part))))
    (mcfs-close2 h)
    (mcfs-flush)
    n))

(defun mcfs-seek (h off whence)
  "McSeek: handle H's position from OFF and WHENCE (0 the start, 1 here, 2 the end) -> it, or -5"
  (declare (type (unsigned-byte 32) h whence) (type (signed-byte 64) off))
  (when (or (>= h 3) (/= (aref *mch-state* h) 1)) (return-from mcfs-seek -5))
  (let ((base (case whence (0 0) (1 (aref *mch-pos* h)) (t (aref *mch-size* h)))))
    (declare (type (unsigned-byte 32) base))
    (setf (aref *mch-pos* h) (wrap 32 (max 0 (+ base off))))
    (aref *mch-pos* h)))

(defun mcfs-delete (slot name)
  "McDelete of the path at guest NAME: a file, or an empty directory (\".\" and \"..\" alone) -> 0, -2, -4, -5
   (not writable, or open), -6 (not empty) (mcman_delete2, McSetDirEntryState)"
  (declare (type (unsigned-byte 32) slot name))
  (unless (mcfs-formatted-p slot) (return-from mcfs-delete -2))
  (let ((r (mcfs-find slot name)))
    (declare (type (unsigned-byte 32) r))
    (when (/= r 0) (return-from mcfs-delete (if (= r 3) -5 -4)))
    (let* ((e (mcfs-entry slot *mcf-cl* *mcf-idx*)) (m (mcfs-mode slot e)))
      (declare (type (unsigned-byte 32) e m))
      (unless (logbitp 15 m) (return-from mcfs-delete -4))
      (unless (logbitp 1 m) (return-from mcfs-delete -5))
      (when (and (= (mcfs-r32 slot (+ e 16)) 0) (= (mcfs-r32 slot (+ e 20)) 0)) (return-from mcfs-delete -4))
      (when (logbitp 5 m)
        (loop for i from 2 below (mcfs-r32 slot (+ e 4)) do
          (when (logbitp 15 (mcfs-mode slot (mcfs-entry slot (mcfs-r32 slot (+ e 16)) i)))
            (return-from mcfs-delete -6))))
      (when (and (= (mcfs-r8 slot (+ e 64)) 46)
                 (or (= (mcfs-r8 slot (+ e 65)) 0) (= (mcfs-r8 slot (+ e 65)) 46)))
        (return-from mcfs-delete -4))
      (when (mcfs-open-on slot *mcf-cl* *mcf-idx*) (return-from mcfs-delete -5))
      (mcfs-unlink slot e)
      (mcfs-flush)
      0)))

(defun mcfs-dread (h)
  "the next entry that exists in handle H's directory -> its place, #xFFFFFFFF at the end, or #xFFFFFFFE (H no
   directory) (mcman_dread2)"
  (declare (type (unsigned-byte 32) h))
  (when (or (>= h 3) (/= (aref *mch-state* h) 2)) (return-from mcfs-dread #xFFFFFFFE))
  (let ((slot (aref *mch-slot* h)))
    (declare (type (unsigned-byte 32) slot))
    (loop while (< (aref *mch-pos* h) (aref *mch-size* h)) do
      (let ((e (mcfs-entry slot (aref *mch-first* h) (aref *mch-pos* h))))
        (declare (type (unsigned-byte 32) e))
        (setf (aref *mch-pos* h) (+ (aref *mch-pos* h) 1))
        (when (logbitp 15 (mcfs-mode slot e)) (return-from mcfs-dread e))))
    #xFFFFFFFF))

(defun mcfs-stat-mode (slot e)
  "the stat mode MCMAN gives for the entry at E through the old ioman: r w x (1 2 4), the PS1, PDA and copy
   protection bits as they are, #x20 a directory or #x10 a file (mcman_dread2, mcman_getstat2)"
  (declare (type (unsigned-byte 32) slot e))
  (let ((m (mcfs-mode slot e)))
    (declare (type (unsigned-byte 32) m))
    (logior (logand m (logior 7 #x8 #x800 #x1000)) (if (logbitp 5 m) #x20 #x10))))

(defun mcfs-stat (slot e st)
  "the io_stat of the entry at E to guest ST (40 bytes: mode, attribute, size, the times created, accessed (0) and
   modified, the size's high word)"
  (declare (type (unsigned-byte 32) slot e st))
  (dotimes (k 40) (ram-write8 (+ st k) 0))
  (ram-write32 st (mcfs-stat-mode slot e))
  (ram-write32 (+ st 4) (mcfs-r32 slot (+ e 32)))
  (ram-write32 (+ st 8) (mcfs-r32 slot (+ e 4)))
  (dotimes (k 8)
    (ram-write8 (+ st 12 k) (mcfs-r8 slot (+ e 8 k)))
    (ram-write8 (+ st 28 k) (mcfs-r8 slot (+ e 24 k))))
  nil)

(defun mcfs-getstat (slot name st)
  "the stat of the path at guest NAME to guest ST (0: nowhere) -> 0, -2 or -4"
  (declare (type (unsigned-byte 32) slot name st))
  (unless (mcfs-formatted-p slot) (return-from mcfs-getstat -2))
  (if (= (mcfs-find slot name) 0)
      (progn (unless (= st 0) (mcfs-stat slot (mcfs-entry slot *mcf-cl* *mcf-idx*) st)) 0)
      -4))

(defun mcfs-free-clusters (slot)
  "the free clusters of the card in SLOT, of the allocatable ones"
  (declare (type (unsigned-byte 32) slot))
  (let ((n 0))
    (declare (type (unsigned-byte 32) n))
    (dotimes (i (mcfs-r32 slot #x170)) (when (< (mcfs-fat slot i) #x80000000) (setq n (+ n 1))))
    n))

(defun mcfs-ioerr (r)
  "an MCMAN result as ioman's error (mcdev.c, mcman_ioerrcode): -8 EIO, -7 EMFILE, -6 EEXIST, -5 EACCES, -4
   ENOENT, -3 ENOSPC, -2 EFORMAT (47), any other negative ENXIO; 0 and up as it is"
  (declare (type (signed-byte 64) r))
  (if (>= r 0)
      r
      (case r (-8 -5) (-7 -24) (-6 -17) (-5 -13) (-4 -2) (-3 -28) (-2 -47) (t -6))))

;;; ---- FILEIO's memory card paths (iop.lisp's FILEIO calls these for mc0: and mc1:) ------------------------

(defun mcfs-changed (slot)
  "SLOT's card is another since a state was loaded: its terminator is a new card's and GetInfo says -1 once (MCMAN's
   changed card), MCMAN's handles on it are closed, and FILEIO's descriptors of those have none (3: each call -5)"
  (declare (type (unsigned-byte 32) slot))
  (setf (aref *mc-term* slot) #x55)
  (setq *mc-known* (logandc2 *mc-known* (ash 1 slot)))
  (when (= *mcg-slot* slot) (setq *mcg-cl* #xFFFFFFFF))
  (dotimes (h 3)
    (when (and (/= (aref *mch-state* h) 0) (= (aref *mch-slot* h) slot))
      (setf (aref *mch-state* h) 0)
      (loop for fd from 3 below 32
            do (when (and (or (= (aref *fd-used* fd) 4) (= (aref *fd-used* fd) 5)) (= (aref *fd-lba* fd) h))
                 (setf (aref *fd-lba* fd) 3)))))
  nil)

(declaim (type (unsigned-byte 8) *fio-mc-said*))
(defparameter *fio-mc-said* 0)

(defun fio-mc-slot (name)
  "the card slot a FILEIO path at flat NAME names (\"mc0:\" 0, \"mc1:\" 1), or 2 for any other device"
  (declare (type (unsigned-byte 32) name))
  (if (and (= (ram-read8 name) 109) (= (ram-read8 (+ name 1)) 99) (= (ram-read8 (+ name 3)) 58)
           (or (= (ram-read8 (+ name 2)) 48) (= (ram-read8 (+ name 2)) 49)))
      (- (ram-read8 (+ name 2)) 48)
      2))

(defun fio-mc-card (slot name)
  "is there a card in SLOT for the mc path at flat NAME? Without one (no --cards) MCMAN finds none and ioman
   answers -6 (ENXIO): said once"
  (declare (type (unsigned-byte 32) slot name))
  (or (= (aref *mc-on* slot) 1)
      (progn (when (and (= *fio-mc-said* 0) (= (aref *mc-has* slot) 0))
               (setq *fio-mc-said* 1)
               (say 0 "fileio: " (text name (cstr-len name 256)) ": no memory card in slot " (udec (+ slot 1))
                    " (--cards puts one in each): -6 (ENXIO) (said once)"))
             nil)))

(defun fio-mc-open (flags name dir)
  "open the mc path at flat NAME with ioman's FLAGS, a directory when DIR is 1 (dopen) -> FILEIO's descriptor, or
   ioman's error (MCMAN's result through MCFS-IOERR; -24 with no descriptor left)"
  (declare (type (unsigned-byte 32) flags name dir))
  (let ((slot (fio-mc-slot name)) (fd 0))
    (declare (type (unsigned-byte 32) slot fd))
    (unless (fio-mc-card slot name) (return-from fio-mc-open -6))
    (loop for i from 3 below 32 do (when (= (aref *fd-used* i) 0) (setq fd i) (return)))
    (when (= fd 0) (return-from fio-mc-open -24))
    (let ((h (mcfs-open slot (+ name 4) flags)))
      (declare (type (signed-byte 64) h))
      (when (>= *kern-log* 1)
        (if (< h 0)
            (say 0 "fileio: open " (text name (cstr-len name 256)) " flags " (hex flags 4) " (dopen " (udec dir)
                 ") -> MCMAN " (dec h))
            (say 0 "fileio: open " (text name (cstr-len name 256)) " flags " (hex flags 4) " (dopen " (udec dir)
                 ") -> handle " (udec h))))
      (if (< h 0)
          (mcfs-ioerr h)
          (progn (setf (aref *fd-used* fd) (if (= (aref *mch-state* h) 2) 5 4) (aref *fd-lba* fd) h) fd)))))

(defun fio-mc-path (name what)
  "remove (WHAT 0), mkdir (1) or rmdir (2) of the mc path at flat NAME -> ioman's result"
  (declare (type (unsigned-byte 32) name what))
  (let ((slot (fio-mc-slot name)))
    (declare (type (unsigned-byte 32) slot))
    (unless (fio-mc-card slot name) (return-from fio-mc-path -6))
    (let ((r (if (= what 1) (mcfs-open slot (+ name 4) +mcfs-create-dir+) (mcfs-delete slot (+ name 4)))))
      (declare (type (signed-byte 64) r))
      (when (>= *kern-log* 1)
        (say 0 "fileio: remove, mkdir, rmdir (" (udec what) ") " (text name (cstr-len name 256)) " -> MCMAN " (dec r)))
      (mcfs-ioerr r))))

(defun fio-mc-close (fd)
  "close FILEIO's descriptor FD of a memory card's file or directory -> ioman's result"
  (declare (type (unsigned-byte 32) fd))
  (let ((r (mcfs-close (aref *fd-lba* fd))))
    (declare (type (signed-byte 64) r))
    (setf (aref *fd-used* fd) 0)
    (mcfs-ioerr r)))

(defun fio-mc-dread-ex (fd buf stat-bytes)
  "the next entry of the directory open as FD to guest BUF (0: nowhere): its stat (40 bytes zero-padded to
   STAT-BYTES: 40 for old io_dirent, 64 for FILEIO 2200+ STATEX), then its name in 256 -> 1, 0 at the end, -9 (FD no
   directory) or -13 (its card was changed: MCFS-CHANGED)"
  (declare (type (unsigned-byte 32) fd buf stat-bytes))
  (unless (= (aref *fd-used* fd) 5) (return-from fio-mc-dread-ex -9))
  (let* ((h (aref *fd-lba* fd)) (e (mcfs-dread h)))
    (declare (type (unsigned-byte 32) h e))
    (cond ((= e #xFFFFFFFE) (mcfs-ioerr -5))
          ((= e #xFFFFFFFF) 0)
          (t (unless (= buf 0)
               (let ((slot (aref *mch-slot* h)))
                 (declare (type (unsigned-byte 32) slot))
                 (mcfs-stat slot e buf)
                 (loop for k from 40 below stat-bytes do (ram-write8 (+ buf k) 0))
                 (dotimes (k 256) (ram-write8 (+ buf stat-bytes k) (if (< k 32) (mcfs-r8 slot (+ e 64 k)) 0)))))
             1))))

(defun fio-mc-dread (fd buf)
  "the next entry of the directory open as FD to the EE's io_dirent at flat BUF (its stat, 40 bytes, then its name
   in 256) -> 1, 0 at the end, or -9 (FD no directory)"
  (declare (type (unsigned-byte 32) fd buf))
  (fio-mc-dread-ex fd buf 40))

;;; ---- MCSERV's calls (iop.lisp's MCSERV calls these with a card in the port) ------------------------------
;;; [PS2SDK] ee/rpc/memorycard/src/libmc.c lays the arguments out: a name's call (open, getdir, delete) port,
;;; slot, flags, maxent, the table's EE address, the name (at 20); a descriptor's (close, seek, read, write,
;;; getinfo) fd, port, slot, size, offset, origin, the EE buffer, the end parameter, 16 bytes of data (at 32).
;;; MCSERV answers MCMAN's results as they are.

(defun mcfs-pch (pat k)
  (declare (type (unsigned-byte 32) pat k))
  (ram-read8 (+ pat k)))

(defun mcfs-nch (slot e k)
  "byte K of the name of the entry at E (0 past its 32)"
  (declare (type (unsigned-byte 32) slot e k))
  (if (< k 32) (mcfs-r8 slot (+ e 64 k)) 0))

(defun mcfs-match (slot e n pat p)
  "does the entry's name from byte N match the pattern at guest PAT from byte P, ? one byte and * any
   (mcman_checkdirpath)?"
  (declare (type (unsigned-byte 32) slot e n pat p))
  (loop
    (let ((q p) (pos #xFFFFFFFF))
      (declare (type (unsigned-byte 32) q pos))
      (loop until (= (mcfs-pch pat q) 0) do
        (when (or (= (mcfs-pch pat q) 63) (= (mcfs-pch pat q) 42)) (setq pos (- q p)) (return))
        (setq q (+ q 1)))
      (when (= pos #xFFFFFFFF)
        (let ((k 0))
          (declare (type (unsigned-byte 32) k))
          (loop (unless (= (mcfs-pch pat (+ p k)) (mcfs-nch slot e (+ n k))) (return-from mcfs-match nil))
                (when (= (mcfs-pch pat (+ p k)) 0) (return-from mcfs-match t))
                (setq k (+ k 1)))))
      (dotimes (k pos)
        (unless (= (mcfs-pch pat (+ p k)) (mcfs-nch slot e (+ n k))) (return-from mcfs-match nil))
        (when (= (mcfs-pch pat (+ p k)) 0) (return)))
      (setq p (+ p pos) n (+ n pos))
      (loop while (= (mcfs-pch pat p) 63) do
        (when (= (mcfs-nch slot e n) 0) (return-from mcfs-match t))
        (setq p (+ p 1) n (+ n 1)))
      (when (= (mcfs-pch pat p) 42) (return))))
  (loop while (or (= (mcfs-pch pat p) 42) (= (mcfs-pch pat p) 63)) do (setq p (+ p 1)))
  (when (/= (mcfs-pch pat p) 0)
    (loop
      (let ((c (mcfs-pch pat p)) (k n))
        (declare (type (unsigned-byte 32) c k))
        (loop until (or (>= k 33) (= (mcfs-nch slot e k) c)) do (setq k (+ k 1)))
        (when (>= k 33) (return-from mcfs-match nil))
        (when (mcfs-match slot e k pat p) (return-from mcfs-match t))
        (setq n (+ k 1)))))
  t)

;; GetDir's place between calls (flags 1 goes on): the directory's first cluster, its length, the next index, and
;; where the pattern starts in guest memory (MCMAN's mcman_curdir*)
(declaim (type (unsigned-byte 32) *mcg-cl* *mcg-len* *mcg-next* *mcg-pat* *mcg-slot*))
(defparameter *mcg-cl* #xFFFFFFFF)
(defparameter *mcg-len* 0)
(defparameter *mcg-next* 0)
(defparameter *mcg-pat* 0)
(defparameter *mcg-slot* 0)
(declaim (type (unsigned-byte 32) *mcg-base*))
(defparameter *mcg-base* 0)               ; staging: the directory's path (0), the pattern (1024)

(defun mcfs-tbl (slot e name-from tbl)
  "the sceMcTblGetDir (64 bytes) of the entry at E to guest TBL: created, modified, the size (a file's), the mode,
   the word after it, the name; NAME-FROM 1 \".\", 2 \"..\", 0 the entry's own"
  (declare (type (unsigned-byte 32) slot e name-from tbl))
  (dotimes (k 64) (ram-write8 (+ tbl k) 0))
  (dotimes (k 8) (ram-write8 (+ tbl k) (mcfs-r8 slot (+ e 8 k))) (ram-write8 (+ tbl 8 k) (mcfs-r8 slot (+ e 24 k))))
  (unless (logbitp 5 (mcfs-mode slot e)) (ram-write32 (+ tbl 16) (mcfs-r32 slot (+ e 4))))
  (ram-write32 (+ tbl 20) (mcfs-r32 slot e))
  (case name-from
    (1 (ram-write8 (+ tbl 32) 46))
    (2 (ram-write8 (+ tbl 32) 46) (ram-write8 (+ tbl 33) 46))
    (t (dotimes (k 32) (ram-write8 (+ tbl 32 k) (mcfs-r8 slot (+ e 64 k))))))
  nil)

(defun mcfs-getdir (slot name flags maxent tbl)
  "McGetDir: the entries of the directory the path at guest NAME is in whose names match its last part, up to
   MAXENT of them to guest TBL; FLAGS 1 goes on from the last call -> how many, or a negative result
   (mcman_getdir2)"
  (declare (type (unsigned-byte 32) slot name flags maxent tbl))
  (unless (mcfs-formatted-p slot) (return-from mcfs-getdir -2))
  (when (= (logand flags #xFFFF) 0)
    ;; the directory: the path up to its last /, kept with the pattern after it
    (when (= *mcg-base* 0) (setq *mcg-base* (stage-alloc 2048)))
    (let ((n (min (cstr-len name 1023) 1023)) (last #xFFFFFFFF) (base *mcg-base*) (from 0))
      (declare (type (unsigned-byte 32) n last base from))
      (dotimes (k n) (when (= (ram-read8 (+ name k)) 47) (setq last k)))
      (dotimes (k n) (ram-write8 (+ base k) (ram-read8 (+ name k))))
      (ram-write8 (+ base n) 0)
      (cond ((= last #xFFFFFFFF) (ram-write8 base 0) (setq from 0))
            ((= last 0) (ram-write8 (+ base 1) 0) (setq from 1))
            (t (ram-write8 (+ base last) 0) (setq from (+ last 1))))
      ;; the pattern kept apart: a call that goes on finds it here, whatever its own name holds
      (dotimes (k (- (+ n 1) from)) (ram-write8 (+ base 1024 k) (ram-read8 (+ name from k))))
      (setq *mcg-pat* (+ base 1024))
      (let ((r (mcfs-find slot base)))
        (declare (type (unsigned-byte 32) r))
        (unless (= r 0) (setq *mcg-cl* #xFFFFFFFF) (return-from mcfs-getdir (if (= r 3) -5 -4))))
      (let ((d (mcfs-entry slot *mcf-cl* *mcf-idx*)))
        (declare (type (unsigned-byte 32) d))
        (unless (logbitp 5 (mcfs-mode slot d)) (setq *mcg-cl* #xFFFFFFFF) (return-from mcfs-getdir -4))
        (setq *mcg-slot* slot *mcg-cl* (mcfs-r32 slot (+ d 16)) *mcg-len* (mcfs-r32 slot (+ d 4))
              *mcg-next* (if (and (= *mcf-cl* 0) (= *mcf-idx* 0)) 2 0)))))
  (when (= *mcg-cl* #xFFFFFFFF) (return-from mcfs-getdir -4))
  (let ((count 0) (left maxent))
    (declare (type (unsigned-byte 32) count left))
    (loop while (and (> left 0) (< *mcg-next* *mcg-len*)) do
      (let* ((i *mcg-next*) (e (mcfs-entry slot *mcg-cl* i)) (m (mcfs-mode slot e)))
        (declare (type (unsigned-byte 32) i e m))
        (setq *mcg-next* (+ i 1))
        (when (and (logbitp 15 m) (not (logbitp 13 m)) (mcfs-match slot e 0 *mcg-pat* 0))
          (cond ((= i 1)
                 (let* ((self (mcfs-entry slot *mcg-cl* 0)) (up (mcfs-entry slot (mcfs-r32 slot (+ self 16)) 0))
                        (named (mcfs-entry slot (mcfs-r32 slot (+ up 16)) (mcfs-r32 slot (+ up 20)))))
                   (declare (type (unsigned-byte 32) self up named))
                   (mcfs-tbl slot named 2 (+ tbl (* 64 count)))))
                ((= i 0)
                 (let* ((self (mcfs-entry slot *mcg-cl* 0))
                        (named (mcfs-entry slot (mcfs-r32 slot (+ self 16)) (mcfs-r32 slot (+ self 20)))))
                   (declare (type (unsigned-byte 32) self named))
                   (mcfs-tbl slot named 1 (+ tbl (* 64 count)))))
                (t (mcfs-tbl slot e 0 (+ tbl (* 64 count)))))
          (setq count (+ count 1) left (- left 1)))))
    count))

(defun mcfs-unformat (slot)
  "the card in SLOT erased, every page FFh, and back to its file (McUnformat)"
  (declare (type (unsigned-byte 32) slot))
  (let ((base (* slot +mc-bytes+)))
    (declare (type (unsigned-byte 32) base))
    (dotimes (i +mc-bytes+) (setf (aref *mc-data* (+ base i)) #xFF)))
  (setq *mcfs-ndirty* 0)
  (mc-save slot 0 16384)
  0)

(declaim (type (unsigned-byte 32) *mcserv-said*))
(defparameter *mcserv-said* 0)

(declaim (type (unsigned-byte 8) *mcserv-nocard-said*))
(defparameter *mcserv-nocard-said* 0)

(defun mcfs-mcserv-nocard (fn args ret ret-size port)
  "MCSERV's function FN for PORT with no card in it: what MCMAN answers for an empty slot, -11 from its card
   detection (mcsio2.c's mcman_probePS1Card after five tries), GetInfo's type 0, no free cluster, not formatted;
   said once with the option that puts a card there -> 1"
  (declare (type (unsigned-byte 32) fn args ret ret-size port))
  (when (and (= *mcserv-nocard-said* 0) (= (aref *mc-has* port) 0))
    (setq *mcserv-nocard-said* 1)
    (say 0 "mcserv: no memory card in port " (udec (+ port 1)) " (--cards puts one in each): MCMAN's -11 for an "
         "empty slot (said once)"))
  (when (or (= fn #x78) (= fn 1))
    (let ((buf (ee-addr (ram-read32 (+ args 28)))))
      (declare (type (unsigned-byte 32) buf))
      (unless (= buf 0) (ram-write32 buf 0) (ram-write32 (+ buf 4) 0) (ram-write32 (+ buf #x90) 0))))
  (r32 0 -11)
  1)

(defun mcfs-mcserv (fn args ret ret-size)
  "MCSERV's function FN on the card its arguments at flat ARGS name: its answer to RET, MCMAN's result as it is;
   a call by name or GetInfo for a port with no card MCFS-MCSERV-NOCARD's, a call by descriptor -5 with no handle
   open -> 1"
  (declare (type (unsigned-byte 32) fn args ret ret-size))
  (let ((port (logand (ram-read32 (+ args (if (or (= fn #x78) (= fn 1)) 4 0))) 1)))
    (declare (type (unsigned-byte 32) port))
    (when (and (= (aref *mc-on* port) 0)
               (or (= fn #x78) (= fn 1) (= fn #x71) (= fn 2) (= fn #x76) (= fn #x0D) (= fn #x79) (= fn #x0F)
                   (= fn #x77) (= fn #x10) (= fn #x80) (= fn #x11)))
      (return-from mcfs-mcserv (mcfs-mcserv-nocard fn args ret ret-size port)))
    (progn
      (case fn
        ((#x78 #x01)                                                       ; GetInfo
         (let ((buf (ee-addr (ram-read32 (+ args 28)))) (fmt (mcfs-formatted-p port)))
           (declare (type (unsigned-byte 32) buf))
           (unless (= buf 0)
             (ram-write32 buf 2)
             (ram-write32 (+ buf 4) (if fmt (mcfs-free-clusters port) 0))
             (ram-write32 (+ buf #x90) (if fmt 1 0)))
           (r32 0 (cond ((not (logbitp port *mc-known*)) -1) (fmt 0) (t -2)))
           (setq *mc-known* (logior *mc-known* (ash 1 port)))))
        ((#x71 #x02) (r32 0 (mcfs-open port (+ args 20) (ram-read32 (+ args 8)))))
        ((#x72 #x03) (r32 0 (mcfs-close (ram-read32 args))))
        ((#x75 #x04) (r32 0 (mcfs-seek (ram-read32 args) (sext 32 (ram-read32 (+ args 16))) (ram-read32 (+ args 20)))))
        ((#x73 #x05)                                                       ; read: all to the EE's buffer, no part
         (let ((end (ee-addr (ram-read32 (+ args 28)))))                  ; left for the end parameter's copies
           (declare (type (unsigned-byte 32) end))
           (unless (= end 0) (ram-write32 end 0) (ram-write32 (+ end 4) 0))
           (r32 0 (mcfs-read (ram-read32 args) (ee-addr (ram-read32 (+ args 24))) (ram-read32 (+ args 12))))))
        ((#x74 #x06)                                                       ; write: the head in the data, the rest
         (let* ((fd (ram-read32 args)) (head (min (ram-read32 (+ args 20)) 16)) (size (ram-read32 (+ args 12)))
                (a (if (= head 0) 0 (mcfs-write fd (+ args 32) head))))
           (declare (type (unsigned-byte 32) fd head size) (type (signed-byte 64) a))
           (r32 0 (cond ((< a 0) a)
                         ((= size 0) a)
                         (t (let ((b (mcfs-write fd (ee-addr (ram-read32 (+ args 24))) size)))
                              (declare (type (signed-byte 64) b))
                              (if (< b 0) b (+ a b))))))))
        ((#x7A #x0A) (r32 0 (if (and (< (ram-read32 args) 3) (/= (aref *mch-state* (ram-read32 args)) 0)) 0 -5)))
        ((#x76 #x0D) (r32 0 (mcfs-getdir port (+ args 20) (ram-read32 (+ args 8)) (ram-read32 (+ args 12))
                                          (ee-addr (ram-read32 (+ args 16))))))
        ((#x79 #x0F) (r32 0 (mcfs-delete port (+ args 20))))
        ((#x77 #x10) (mcfs-format port) (r32 0 0))
        ((#x80 #x11) (r32 0 (mcfs-unformat port)))
        (t (setq *mcserv-said* (+ *mcserv-said* 1))
           (when (= *mcserv-said* 1)
             (say 0 "mcserv: function " (hex fn 2) " has no HLE on a card: it answers -1 (said once, counted)"))
           (r32 0 -1)))))
  1)
