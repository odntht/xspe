;;;; blk.lisp - a block medium: a host image (raw, Android sparse, Hercules CKD), read on demand, overlaid or written in place.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The blocks of every device over an image (an SD card and its eMMC,
;;;; src/dev/storage/sdcard; an ATA disk and an ATAPI drive, src/dev/storage/ata) come from
;;;; here; each device keeps its own capacity and how its addresses map to
;;;; the medium's blocks of BS bytes (BLK-OPEN).
;;;;
;;;;   * The image is a host file: a raw image (block 0 first; past its end
;;;;     the medium reads zeros), or an Android sparse image ([SIMG]:
;;;;     img2simg's output), which holds only the blocks with data and gives
;;;;     the whole capacity in its header, so a large medium costs only its
;;;;     data. A sparse image's chunks are indexed when it is opened (in
;;;;     staging): RAW (the blocks in the file), FILL (a 32-bit pattern),
;;;;     DONT_CARE (zeros); CRC32 chunks hold no blocks. BLK-BYTES is the raw
;;;;     image's size or the sparse image's capacity.
;;;;   * Or a Hercules CKD image (BLK-OPEN-CKD, src/lib/cckd.lisp): a block
;;;;     is a track of the image's track size. A raw one (CKD_P370) is a raw
;;;;     image whose block 0 is at byte 512 (BLK-ORIGIN), past its device
;;;;     header; a compressed one (CKD_C370) gives each track through the
;;;;     reader, decompressed or built null, and is written only to its
;;;;     overlay: in place and a commit are refused for it, said, as for a
;;;;     sparse image (its tracks would need the file's free space managed,
;;;;     which is not described). BLK-BYTES is the tracks' bytes.
;;;;   * The overlay holds what is written (BLK-WRITE). Its map is in the
;;;;     wide space from the base the machine gives (BLK-SET-OVERLAY): a bit a
;;;;     block from BASE + +BLK-OVERLAY-MAP+ saying it was written. The wide
;;;;     space is sparse: only the blocks written take memory. A medium over
;;;;     +BLK-OVERLAY-MAX+ bytes takes no overlay (its device says so); without
;;;;     one, and not written in place, the device refuses writes.
;;;;   * Where the blocks written go (BLK-STORE, the machine's choice from its
;;;;     options, docs/run.md "Disks"; the maintainer chose this on
;;;;     2026-12-13):
;;;;       - by default, the overlay's file, the image's name and ".xov" (a
;;;;         raw image or a sparse one): a header of 64 bytes (the magic
;;;;         "XSPEXOV1", the block size, the image's bytes and blocks, the
;;;;         blocks written), the map from byte 64, a bit a block, and block N
;;;;         at the first multiple of 4096 past the map + N x BS (the host's
;;;;         file is sparse where its blocks were not written). Each write
;;;;         goes to the file at once, its map's byte and count too, so a run
;;;;         that stops keeps what it wrote. The next run with the same image
;;;;         loads the map and goes on. An overlay's file for another image
;;;;         (another size or block size) is left as it is, said: the writes
;;;;         then last the run, in the wide space (block N at BASE + N x BS),
;;;;         as when the file cannot be made;
;;;;       - written in place (--hdX-rw): a raw image opened read-write. It
;;;;         is refused, said, for a sparse image, and while the image has an
;;;;         overlay's file that is not committed (its blocks would then hide
;;;;         the image's new ones);
;;;;       - a commit (--commit) first: each block of the overlay's file
;;;;         written to the raw image, then the file removed.
;;;;     The image itself is written only in place and by a commit.
;;;;   * Two devices may share one medium (BLK-SHARE: an eMMC in a window of
;;;;     the SD card's image): the same image, index and overlay.
;;;;   * A save state has the struct in it, but not the host's files. So what
;;;;     is the run's (the files' handles, the image's name, the overlay's
;;;;     place and count) is in tables here, by the medium's number, which no
;;;;     state holds; the struct has the number. A state records the disks it
;;;;     was made with (*BLK-DISKS*), and one whose disks are not this run's is
;;;;     refused (BLK-STATE-CHECK).

(in-package :dev.storage.blk)

(defconstant +simg-magic+ #xED26FF3A)
(defconstant +simg-raw+ #xCAC1)
(defconstant +simg-fill+ #xCAC2)
(defconstant +simg-crc32+ #xCAC4)
(defconstant +blk-overlay-map+ #x2000000000)  ; the written bits, 128 GiB above the overlay's base
(defconstant +blk-overlay-max+ #x2000000000)  ; the largest medium an overlay takes
(defconstant +xov-magic-lo+ #x45505358)       ; "XSPE"
(defconstant +xov-magic-hi+ #x31564F58)       ; "XOV1"
(defconstant +xov-head+ 64)                   ; the map's first byte in the overlay's file
(defconstant +xov-chunk+ 4096)                ; the map is read and written in pieces of this

;; BLK-STORE's answers
(defconstant +blk-store-run+ 0)               ; the writes last the run (no file: said)
(defconstant +blk-store-new+ 1)               ; a new overlay's file
(defconstant +blk-store-loaded+ 2)            ; an overlay's file of earlier runs, loaded
(defconstant +blk-store-rw+ 3)                ; the image written in place
(defconstant +blk-store-refused+ 4)           ; no writes (said)

(defstruct (blk (:conc-name blk-))
  (no -1 :type (signed-byte 32))          ; its number in the run's tables, by the order the media opened; -1 none
  (bytes 0 :type (unsigned-byte 64))      ; the raw image's size, or the sparse image's capacity
  (bs 512 :type (unsigned-byte 32))       ; the block size of BLK-READ and BLK-WRITE
  (sparse 0 :type (unsigned-byte 32))     ; 1: an Android sparse image
  (cckd 0 :type (unsigned-byte 32))       ; 1 + the image's number in src/lib/cckd.lisp: a compressed CKD image; 0 none
  (origin 0 :type (unsigned-byte 64))     ; block 0's byte in the image: 512 for a raw CKD image, else 0
  (index 0 :type (unsigned-byte 32))      ; its chunks' index in the flat space, 32 bytes each
  (chunks 0 :type (unsigned-byte 32))     ; the chunks indexed
  (overlay 0 :type (unsigned-byte 64))    ; the write overlay's base in the wide space, 0 none
  (ovdata 0 :type (unsigned-byte 64))     ; block 0's byte in the overlay's file
  (rw 0 :type (unsigned-byte 32))         ; 1: the image is open read-write and takes the writes
  (wfail 0 :type (unsigned-byte 32))      ; 1: a host write failed (said once)
  (rfail 0 :type (unsigned-byte 32))      ; 1: the overlay's file did not have a block of its map (said once)
  (scratch 0 :type (unsigned-byte 32)))   ; 8 flat bytes for the overlay's file's map byte and count

;;; ---- the run's part of each medium --------------------------------------------------------------

(defconstant +blk-media+ 40)              ; the media a run opens at most (q35: 26 disks, a CD-ROM, NVMe)
(defconstant +blk-name-bytes+ 64)         ; what is kept of an image's name, to say it
(defconstant +blk-disk-words+ 5)          ; a disk in *BLK-DISKS*: 1 + mode, bytes, block size, name's hash, the
                                          ; overlay's base, which is its drive's

(declaim (type (simple-array (signed-byte 32) (40)) *blk-files* *blk-ovfs*)
         (type (simple-array (unsigned-byte 64) (40)) *blk-counts* *blk-sizes* *blk-bases* *blk-hashes*)
         (type (simple-array (unsigned-byte 32) (40)) *blk-bss* *blk-rws* *blk-name-n*)
         (type (simple-array (unsigned-byte 8) (2560)) *blk-names*)
         (type (simple-array (unsigned-byte 8) (4096)) *blk-lent*)
         (type (simple-array (unsigned-byte 64) (200)) *blk-disks*)
         (type (unsigned-byte 32) *blk-n*))
(defparameter *blk-n* 0)                  ; the media opened
;; the image's host handle, the overlay's file's (-1: the wide space), the blocks written to the overlay, the image's
;; bytes, the overlay's base (0 none), the block size, 1 when written in place
(defparameter *blk-files* (make-array 40 :element-type '(signed-byte 32) :initial-element -1))
(defparameter *blk-ovfs* (make-array 40 :element-type '(signed-byte 32) :initial-element -1))
(defparameter *blk-counts* (make-array 40 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *blk-sizes* (make-array 40 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *blk-bases* (make-array 40 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *blk-bss* (make-array 40 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *blk-rws* (make-array 40 :element-type '(unsigned-byte 32) :initial-element 0))
;; the last part of the image's name: a hash of all of it, its first bytes and how many; what a borrowed buffer had
(defparameter *blk-hashes* (make-array 40 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *blk-names* (make-array 2560 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *blk-name-n* (make-array 40 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *blk-lent* (make-array 4096 :element-type '(unsigned-byte 8) :initial-element 0))
;; the one of these that is in a state (a machine with disks names it in its define-state): the disks it was made with
(defparameter *blk-disks* (make-array 200 :element-type '(unsigned-byte 64) :initial-element 0))

(defun blk-number (m)
  "the medium has a number in the tables, given now when it had none -> 1; 0 when they are full"
  (declare (type blk m))
  (when (and (< (blk-no m) 0) (< *blk-n* +blk-media+))
    (setf (blk-no m) (sext 32 *blk-n*))
    (setq *blk-n* (+ *blk-n* 1)))
  (if (< (blk-no m) 0) 0 1))

(defun blk-file (m)
  "the image's host handle, -1 none"
  (declare (type blk m))
  (if (< (blk-no m) 0) -1 (aref *blk-files* (blk-no m))))

(defun blk-ovf (m)
  "the overlay's file, its host handle, -1 none (the wide space then)"
  (declare (type blk m))
  (if (< (blk-no m) 0) -1 (aref *blk-ovfs* (blk-no m))))

(defun blk-written (m)
  "the blocks written to the overlay"
  (declare (type blk m))
  (if (< (blk-no m) 0) 0 (aref *blk-counts* (blk-no m))))

(defun blk-file-set (m h)
  (declare (type blk m) (type (signed-byte 32) h))
  (if (= (blk-number m) 0) -1 (setf (aref *blk-files* (blk-no m)) h)))
(defun blk-ovf-set (m h)
  (declare (type blk m) (type (signed-byte 32) h))
  (if (= (blk-number m) 0) -1 (setf (aref *blk-ovfs* (blk-no m)) h)))
(defun blk-written-set (m n)
  (declare (type blk m) (type (unsigned-byte 64) n))
  (if (< (blk-no m) 0) n (setf (aref *blk-counts* (blk-no m)) n)))    ; no image yet: no count
(defsetf blk-file blk-file-set)
(defsetf blk-ovf blk-ovf-set)
(defsetf blk-written blk-written-set)

(defun blk-name-keep (k path len)
  "the last part of the LEN bytes at flat PATH, after a / or a \\, as medium K's name: a disk moved to another folder is
   the same. Its hash (FNV-1a) is over all of it, the bytes kept are the first ones"
  (declare (type u32 k path len))
  (let ((from 0) (h #xCBF29CE484222325))
    (declare (type u32 from) (type u64 h))
    (dotimes (i len)
      (let ((c (mem-read 8 (+ path i))))
        (when (or (= c 47) (= c 92)) (setq from (+ i 1)))))
    (dotimes (i (- len from))
      (let ((c (mem-read 8 (+ path from i))))
        (setq h (wrap 64 (* (logxor h c) #x100000001B3)))
        (when (< i +blk-name-bytes+) (setf (aref *blk-names* (+ (* k +blk-name-bytes+) i)) c))))
    (setf (aref *blk-hashes* k) h (aref *blk-name-n* k) (min (- len from) +blk-name-bytes+)))
  nil)

(defun blk-sparse-index (m h)
  "index the Android sparse image open as H ([SIMG]: a 28-byte header, then chunks of a 12-byte header and
   their data) -> its capacity in bytes, 0 when it is not one this reads"
  (declare (type blk m) (type (signed-byte 32) h))
  (let ((hd (stage-alloc 64)))
    (host-file-read h 0 hd 28)
    (let ((fhs (mem-read 16 (+ hd 8) :le)) (chs (mem-read 16 (+ hd 10) :le))
          (bsz (mem-read 32 (+ hd 12) :le)) (blks (mem-read 32 (+ hd 16) :le))
          (n (mem-read 32 (+ hd 20) :le)))
      (if (or (/= (mem-read 16 (+ hd 4) :le) 1) (< fhs 28) (< chs 12) (= bsz 0) (/= (mod bsz 512) 0)
              (> n #x100000))
          (progn (say 0 "blk: an Android sparse image this does not read: version " (udec (mem-read 16 (+ hd 4) :le))
                      ", headers of " (udec fhs) " and " (udec chs) " bytes, blocks of " (udec bsz) " bytes, "
                      (udec n) " chunks (read: version 1, headers of 28 and 12 bytes at least, blocks of a"
                      " multiple of 512 bytes, a million chunks at most)")
                 0)
          (let ((ix (stage-alloc (* 32 (max n 1)))) (foff fhs) (coff 0) (k 0))
            (dotimes (i n)
              (host-file-read h foff hd 12)
              (let ((type (mem-read 16 hd :le)) (tot (mem-read 32 (+ hd 8) :le))
                    (len (* (mem-read 32 (+ hd 4) :le) bsz)))
                (unless (= type +simg-crc32+)
                  (mem-write 64 (+ ix (* 32 k)) coff :le)
                  (mem-write 64 (+ ix (* 32 k) 8) len :le)
                  (mem-write 32 (+ ix (* 32 k) 16) type :le)
                  (if (= type +simg-fill+)
                      (progn (host-file-read h (+ foff chs) hd 4)
                             (mem-write 64 (+ ix (* 32 k) 24) (mem-read 32 hd :le) :le))
                      (mem-write 64 (+ ix (* 32 k) 24) (+ foff chs) :le))
                  (setq coff (+ coff len) k (+ k 1)))
                (setq foff (+ foff tot))))
            (setf (blk-index m) ix (blk-chunks m) k (blk-sparse m) 1)
            (* bsz blks))))))

(defun blk-open (m path len bs)
  "the medium's image: the host file named by the LEN bytes at flat PATH, raw or an Android sparse image, in
   blocks of BS bytes (a multiple of 512) -> 1, 0 when it cannot be opened or read, or is empty (the medium's
   image is then the one it had)"
  (declare (type blk m) (type u32 path len bs))
  (let ((h (host-file-open path len)))
    (if (< h 0)
        0
        (let ((magic (stage-alloc 64)) (n (host-file-size h)))
          (setf (blk-sparse m) 0 (blk-chunks m) 0 (blk-cckd m) 0 (blk-origin m) 0)
          (host-file-read h 0 magic 4)
          (when (and (>= n 28) (= (mem-read 32 magic :le) +simg-magic+))
            (setq n (blk-sparse-index m h)))
          (when (and (/= n 0) (= (blk-number m) 0))     ; only an image that opens takes a number
            (say 0 "blk: " (text path len) ": a run takes " (udec +blk-media+) " images at most: not opened")
            (setq n 0))
          (if (= n 0)
              (progn (host-file-close h) 0)
              (progn
                (let ((k (wrap 32 (blk-no m))))
                  (setf (aref *blk-files* k) h (aref *blk-sizes* k) n (aref *blk-bss* k) bs
                        (aref *blk-bases* k) (blk-overlay m))
                  (blk-name-keep k path len))
                (setf (blk-bytes m) n (blk-bs m) bs)
                1))))))

(defun blk-open-ckd (m path len)
  "the medium's image: the Hercules CKD image (CKD_P370 or CKD_C370) named by the LEN bytes at flat PATH, a block a
   track -> 1 + its number in src/lib/cckd.lisp (its geometry there), 0 when it cannot be opened or is refused (said
   there; the medium's image is then the one it had)"
  (declare (type blk m) (type u32 path len))
  (let ((h (host-file-open path len)))
    (declare (type (signed-byte 32) h))
    (if (< h 0)
        0
        (let ((k (cckd-open h)))
          (declare (type (signed-byte 32) k))
          (when (and (>= k 0) (= (blk-number m) 0))
            (say 0 "blk: " (text path len) ": a run takes " (udec +blk-media+) " images at most: not opened")
            (setq k -1))
          (if (< k 0)
              (progn (host-file-close (wrap 32 h)) 0)
              (let* ((ki (wrap 32 k)) (bs (cckd-trksize ki)) (n (* (cckd-tracks ki) bs)) (b (wrap 32 (blk-no m))))
                (declare (type u32 ki bs b) (type u64 n))
                (setf (aref *blk-files* b) h (aref *blk-sizes* b) n (aref *blk-bss* b) bs
                      (aref *blk-bases* b) (blk-overlay m))
                (blk-name-keep b path len)
                (setf (blk-bytes m) n (blk-bs m) bs (blk-sparse m) 0 (blk-chunks m) 0
                      (blk-cckd m) (if (= (cckd-kind ki) +cckd-comp+) (+ ki 1) 0)
                      (blk-origin m) (if (= (cckd-kind ki) +cckd-raw+) +cckd-first+ 0))
                (+ ki 1)))))))

(defun blk-close (m)
  "no image: the host file closed, and the overlay's"
  (declare (type blk m))
  (when (>= (blk-file m) 0) (host-file-close (blk-file m)))
  (when (>= (blk-ovf m) 0) (host-file-close (blk-ovf m)))
  (setf (blk-bytes m) 0 (blk-sparse m) 0 (blk-chunks m) 0 (blk-rw m) 0 (blk-cckd m) 0 (blk-origin m) 0)
  (when (>= (blk-no m) 0)
    (let ((k (wrap 32 (blk-no m))))
      (setf (aref *blk-files* k) -1 (aref *blk-ovfs* k) -1 (aref *blk-sizes* k) 0 (aref *blk-rws* k) 0
            (aref *blk-counts* k) 0)))            ; its overlay's base stays, as in the struct (a commit opens it again)
  nil)

(defun blk-writable-p (m)
  "the medium takes writes: in place, or in an overlay"
  (declare (type blk m))
  (or (= (blk-rw m) 1) (/= (blk-overlay m) 0)))

(defun blk-present-p (m)
  (declare (type blk m))
  (>= (blk-file m) 0))

(defun blk-set-overlay (m base)
  "the write overlay at BASE in the wide space (sparse: nothing taken until written); 0: none"
  (declare (type blk m) (type u64 base))
  (setf (blk-overlay m) base)
  (when (>= (blk-no m) 0) (setf (aref *blk-bases* (blk-no m)) base))
  nil)

(defun blk-share (m src)
  "medium M the same as SRC: its image, index and overlay (an eMMC in the SD card's image)"
  (declare (type blk m src))
  (setf (blk-no m) (blk-no src) (blk-bytes m) (blk-bytes src) (blk-bs m) (blk-bs src) (blk-sparse m) (blk-sparse src)
        (blk-cckd m) (blk-cckd src) (blk-origin m) (blk-origin src)
        (blk-index m) (blk-index src) (blk-chunks m) (blk-chunks src) (blk-overlay m) (blk-overlay src)
        (blk-ovdata m) (blk-ovdata src) (blk-rw m) (blk-rw src) (blk-scratch m) (blk-scratch src))
  nil)

;;; ---- the blocks: the image under the overlay ------------------------------------------------------

(defun blk-written-p (m n)
  (declare (type blk m) (type u64 n))
  (and (/= (blk-overlay m) 0)
       (logbitp (logand n 7) (wmem-read 8 (+ (blk-overlay m) +blk-overlay-map+ (ash n -3)) :le))))

(defun blk-chunk-of (m off)
  "the index entry of the chunk holding byte OFF of a sparse image, its flat address; 0 when none does"
  (declare (type blk m) (type u64 off))
  (let ((lo 0) (hi (blk-chunks m)) (ix (blk-index m)))
    (loop while (< lo hi) do
      (let* ((mid (ash (+ lo hi) -1)) (e (+ ix (* 32 mid))) (start (mem-read 64 e :le)))
        (cond ((< off start) (setq hi mid))
              ((>= off (+ start (mem-read 64 (+ e 8) :le))) (setq lo (+ mid 1)))
              (t (setq lo mid hi mid)))))
    (if (and (< lo (blk-chunks m))
             (let ((e (+ ix (* 32 lo)))) (and (>= off (mem-read 64 e :le))
                                               (< off (+ (mem-read 64 e :le) (mem-read 64 (+ e 8) :le))))))
        (+ ix (* 32 lo))
        0)))

(defun blk-sparse-read (m off ea)
  "the 512 bytes at byte OFF of a sparse image (a chunk is whole blocks of a multiple of 512) to flat EA"
  (declare (type blk m) (type u64 off) (type u32 ea))
  (let ((e (blk-chunk-of m off)))
    (if (= e 0)
        (dotimes (i 512) (mem-write 8 (+ ea i) 0))
        (let ((type (mem-read 32 (+ e 16) :le)) (d (mem-read 64 (+ e 24) :le)))
          (cond ((= type +simg-raw+) (host-file-read (blk-file m) (+ d (- off (mem-read 64 e :le))) ea 512))
                ((= type +simg-fill+) (dotimes (i 512) (mem-write 8 (+ ea i) (ldb (byte 8 (* 8 (logand i 3))) d))))
                (t (dotimes (i 512) (mem-write 8 (+ ea i) 0)))))))
  nil)

(defun blk-read (m n ea)
  "block N (BS bytes) to the flat space at EA: the overlay's when written there, else the image's (zeros past a
   raw image's end, where a sparse image has no data, and for what the overlay's file does not have) -> 1; 0 when a
   compressed CKD image does not give the track whole (EA then holds the null track src/lib/cckd.lisp gives)"
  (declare (type blk m) (type u64 n) (type u32 ea))
  (let* ((bs (blk-bs m)) (off (* n bs)) (ok 1))
    (declare (type u32 ok))
    (cond ((and (blk-written-p m n) (>= (blk-ovf m) 0))
           (let ((got (max 0 (host-file-read (blk-ovf m) (+ (blk-ovdata m) off) ea bs))))
             (when (< got bs)
               (dotimes (i (- bs got)) (mem-write 8 (+ ea got i) 0))
               (when (= (blk-rfail m) 0)
                 (setf (blk-rfail m) 1)
                 (say 0 "blk: block " (udec n) " is not whole in the overlay's file: it reads as zeros, later ones are"
                      " not said")))))
          ((blk-written-p m n)
           (dotimes (i bs) (mem-write 8 (+ ea i) (wmem-read 8 (+ (blk-overlay m) off i)))))
          ((= (blk-sparse m) 1)
           (dotimes (k (floor bs 512)) (blk-sparse-read m (+ off (* 512 k)) (+ ea (* 512 k)))))
          ((/= (blk-cckd m) 0)
           (setq ok (cckd-read-track (- (blk-cckd m) 1) (blk-file m) (wrap 32 n) ea)))
          (t (dotimes (i bs) (mem-write 8 (+ ea i) 0))
             (when (< off (blk-bytes m))
               (host-file-read (blk-file m) (+ (blk-origin m) off) ea (min bs (- (blk-bytes m) off))))))
    ok))

(defun blk-wrote (m k n)
  "a host write of N bytes answered K -> 1; 0 when it did not write them all, said once (the guest's data is then lost)"
  (declare (type blk m) (type (signed-byte 64) k n))
  (when (and (/= k n) (= (blk-wfail m) 0))
    (setf (blk-wfail m) 1)
    (say 0 "blk: a write of " (dec n) " bytes to the host's file failed (" (dec k)
         "): the guest's write is lost, later ones are not said"))
  (if (= k n) 1 0))

(defun blk-write (m n ea)
  "BS bytes at flat EA to block N: in place, else in the overlay, its file or the wide space (the device checked
   BLK-WRITABLE-P). A block whose bytes the file did not take is not marked as written: the map would name bytes that
   are not there"
  (declare (type blk m) (type u64 n) (type u32 ea))
  (let* ((bs (blk-bs m)) (base (blk-overlay m)) (off (* n bs)) (f (blk-ovf m)))
    (cond ((= (blk-rw m) 1)
           (when (< off (blk-bytes m))
             (let ((k (min bs (- (blk-bytes m) off))))
               (blk-wrote m (host-file-write (blk-file m) (+ (blk-origin m) off) ea k) k))))
          ((and (>= f 0) (= (blk-wrote m (host-file-write f (+ (blk-ovdata m) off) ea bs) bs) 0)))
          (t
           (when (< f 0)
             (dotimes (i bs) (wmem-write 8 (+ base off i) (mem-read 8 (+ ea i)))))
           (unless (blk-written-p m n)
             (setf (blk-written m) (+ (blk-written m) 1))
             (let ((mp (+ base +blk-overlay-map+ (ash n -3))))
               (wmem-write 8 mp (logior (wmem-read 8 mp :le) (ash 1 (logand n 7))) :le)
               (when (>= f 0)                   ; the file's map byte and count: the file is whole after each write
                 (let ((b (blk-scratch m)))
                   (mem-write 8 b (wmem-read 8 mp :le))
                   (blk-wrote m (host-file-write f (+ +xov-head+ (ash n -3)) b 1) 1)
                   (mem-write 64 b (blk-written m) :le)
                   (blk-wrote m (host-file-write f 32 b 8) 8))))))))
  nil)

;;; ---- where the writes go: the overlay's file, in place, a commit (BLK-STORE) --------------------

(defun blk-blocks (m)
  "the medium's blocks: its bytes in whole blocks, a part block counted"
  (declare (type blk m))
  (floor (+ (blk-bytes m) (- (blk-bs m) 1)) (blk-bs m)))

(defun xov-data (blocks)
  "block 0's byte in an overlay's file of BLOCKS blocks: the first multiple of 4096 past the map"
  (declare (type u64 blocks))
  (* 4096 (floor (+ +xov-head+ (floor (+ blocks 7) 8) 4095) 4096)))

(defun xov-name (path len)
  "the overlay's file of the image named by the LEN bytes at flat PATH: the same name and \".xov\" -> its flat
   address (LEN + 4 bytes)"
  (declare (type u32 path len))
  (let ((p (stage-alloc (+ len 8))))
    (dotimes (i len) (mem-write 8 (+ p i) (mem-read 8 (+ path i))))
    (mem-write 8 (+ p len) 46) (mem-write 8 (+ p len 1) 120) (mem-write 8 (+ p len 2) 111) (mem-write 8 (+ p len 3) 118)
    p))

(defun xov-fits-p (m h)
  "the overlay's file open as H is one for this medium: the magic, the block size and the image's bytes"
  (declare (type blk m) (type (signed-byte 32) h))
  (let ((b (stage-alloc +xov-head+)))
    (dotimes (i +xov-head+) (mem-write 8 (+ b i) 0))
    (host-file-read (wrap 32 h) 0 b +xov-head+)
    (and (= (mem-read 32 b :le) +xov-magic-lo+) (= (mem-read 32 (+ b 4) :le) +xov-magic-hi+)
         (= (mem-read 32 (+ b 8) :le) (blk-bs m)) (= (mem-read 64 (+ b 16) :le) (blk-bytes m)))))

(defun xov-make (m name len)
  "a new overlay's file named by the LEN bytes at flat NAME for the medium: its header, its map all zeros (a host
   that leaves a gap unzeroed, DOS, then reads no stray bits) -> its handle, or < 0"
  (declare (type blk m) (type u32 name len))
  (let ((h (host-file-create name len)))
    (when (>= h 0)
      (let* ((b (stage-alloc +xov-chunk+)) (blocks (blk-blocks m)) (data (xov-data blocks)))
        (dotimes (i +xov-chunk+) (mem-write 8 (+ b i) 0))
        (let ((at +xov-head+))
          (declare (type u64 at))
          (loop while (< at data)
                do (let ((n (min +xov-chunk+ (- data at))))
                     (blk-wrote m (host-file-write (wrap 32 h) at b n) n))
                   (setq at (+ at +xov-chunk+))))
        (mem-write 32 b +xov-magic-lo+ :le) (mem-write 32 (+ b 4) +xov-magic-hi+ :le)
        (mem-write 32 (+ b 8) (blk-bs m) :le) (mem-write 64 (+ b 16) (blk-bytes m) :le)
        (mem-write 64 (+ b 24) blocks :le)
        (blk-wrote m (host-file-write (wrap 32 h) 0 b +xov-head+) +xov-head+)))
    h))

(defun xov-map (base bytes h b)
  "the map of BYTES bytes in the overlay's file open as H into the wide space's map of the overlay at BASE, over the
   +XOV-CHUNK+ flat bytes at B: each byte is then the file's -> the blocks it says are written; -1 when it cannot be
   read whole (XOV-MAKE wrote all of it), for a byte taken as 0 would drop its blocks from the file at the next write"
  (declare (type u64 base bytes) (type (signed-byte 32) h) (type u32 b))
  (let ((mp (+ base +blk-overlay-map+)) (at 0) (count 0))
    (declare (type u64 mp at count))
    (loop while (< at bytes)
          do (let ((n (min +xov-chunk+ (- bytes at))))
               (declare (type u64 n))
               (when (/= (host-file-read (wrap 32 h) (+ +xov-head+ at) b (wrap 32 n)) n)
                 (return-from xov-map -1))
               (dotimes (i n)
                 (let ((v (mem-read 8 (+ b i))))
                   (unless (= v (wmem-read 8 (+ mp at i) :le)) (wmem-write 8 (+ mp at i) v :le))
                   (setq count (+ count (logcount v)))))
               (setq at (+ at n))))
    (sext 64 count)))

(defun xov-load (m h)
  "the map of the overlay's file open as H is the medium's -> 1; 0 when it cannot be read, the map then empty"
  (declare (type blk m) (type (signed-byte 32) h))
  (let* ((bytes (floor (+ (blk-blocks m) 7) 8)) (n (xov-map (blk-overlay m) bytes h (stage-alloc +xov-chunk+))))
    (declare (type u64 bytes) (type (signed-byte 64) n))
    (if (< n 0)
        (let ((mp (+ (blk-overlay m) +blk-overlay-map+)) (i 0))
          (declare (type u64 mp i))
          (loop while (< i bytes)
                do (unless (= (wmem-read 8 (+ mp i) :le) 0) (wmem-write 8 (+ mp i) 0 :le))
                   (setq i (+ i 1)))
          0)
        (progn (setf (blk-written m) (wrap 64 n)) 1))))

(defun blk-commit (m path len)
  "the overlay's file of the raw image named by the LEN bytes at flat PATH (the medium's: its block size and
   bytes) written into the image, then removed -> the blocks written, or -1 (said): no file that fits, a sparse
   image, an image that cannot be written, an overlay not read or not written whole, which is kept, or one that
   cannot be removed: the next run would read its blocks over what is written into the image"
  (declare (type blk m) (type u32 path len))
  (let* ((name (xov-name path len)) (h (host-file-open name (+ len 4))))
    (declare (type (signed-byte 32) h))
    (cond ((< h 0) 0)
          ((not (xov-fits-p m h))
           (host-file-close (wrap 32 h))
           (say 0 "blk: " (text name (+ len 4)) " is not an overlay of this image (its block size or the image's size"
                " differ): not committed")
           -1)
          ((= (blk-sparse m) 1)
           (host-file-close (wrap 32 h))
           (say 0 "blk: " (text path len) " is an Android sparse image: its overlay is not committed into it")
           -1)
          ((/= (blk-cckd m) 0)
           (host-file-close (wrap 32 h))
           (say 0 "blk: " (text path len) " is a compressed CKD image (CKD_C370): its overlay is not committed into"
                " it (its free space is not described)")
           -1)
          (t
           (let ((img (host-file-open-rw path len)))
             (declare (type (signed-byte 32) img))
             (if (< img 0)
                 (progn (host-file-close (wrap 32 h))
                        (say 0 "blk: " (text path len) " cannot be opened for writing: its overlay is not committed")
                        -1)
                 (let* ((bs (blk-bs m)) (blocks (blk-blocks m)) (data (xov-data blocks)) (b (stage-alloc +xov-chunk+))
                        (blkb (stage-alloc bs)) (done 0) (at 0) (bad 0))
                   (declare (type u64 blocks data at) (type (signed-byte 64) done) (type u32 bad))
                   (loop while (< (* at 8) blocks)
                         do (let ((n (min +xov-chunk+ (- (floor (+ blocks 7) 8) at))))
                              (declare (type u64 n))
                              (when (/= (host-file-read (wrap 32 h) (+ +xov-head+ at) b (wrap 32 n)) n)
                                (setq bad (+ bad 1))
                                (dotimes (i n) (mem-write 8 (+ b i) 0)))
                              (dotimes (i n)
                                (let ((v (mem-read 8 (+ b i))))
                                  (unless (= v 0)
                                    (dotimes (k 8)
                                      (when (logbitp k v)
                                        (let* ((blkn (+ (* 8 (+ at i)) k)) (off (* blkn bs)))
                                          (declare (type u64 blkn off))
                                          (when (< off (blk-bytes m))
                                            (let ((len (min bs (- (blk-bytes m) off))))
                                              (if (and (= (host-file-read (wrap 32 h) (+ data off) blkb bs) bs)
                                                       (= (host-file-write (wrap 32 img) (+ (blk-origin m) off) blkb
                                                                           len)
                                                          len))
                                                  (setq done (+ done 1))
                                                  (setq bad (+ bad 1)))))))))))
                              (setq at (+ at n))))
                   (host-file-close (wrap 32 img))
                   (host-file-close (wrap 32 h))
                   (if (> bad 0)
                       (progn (say 0 "blk: " (text path len) ": " (udec bad) " parts of its overlay could not be"
                                   " read or written into it, " (dec done) " blocks are in it now: the overlay is kept")
                              -1)
                       (if (/= (host-file-remove name (+ len 4)) 0)
                           (progn (say 0 "blk: " (text name (+ len 4)) " cannot be removed: its " (dec done)
                                       " blocks are in the image now, and it is taken as not committed")
                                  -1)
                           done)))))))))

(defun blk-store (m path len rw commit)
  "where the writes of the medium over the image named by the LEN bytes at flat PATH go (after BLK-OPEN and
   BLK-SET-OVERLAY): COMMIT 1 first commits its overlay's file; RW 1 writes the image in place, else the overlay's
   file takes them, made or loaded -> +BLK-STORE-RUN+, -NEW+, -LOADED+, -RW+ or -REFUSED+, each said"
  (declare (type blk m) (type u32 path len rw commit))
  (let* ((name (xov-name path len)) (nlen (+ len 4))
         (had (let ((h (host-file-open name nlen))) (declare (type (signed-byte 32) h))
                (if (< h 0) 0 (progn (host-file-close (wrap 32 h)) 1)))))
    (declare (type u32 name nlen had))
    (when (and (= commit 1) (= had 1))
      (let ((n (blk-commit m path len)))
        (declare (type (signed-byte 64) n))
        (when (>= n 0)
          (setq had 0)
          (say 1 "blk: " (text path len) ": its overlay committed, " (dec n) " blocks")
          (let ((bs (blk-bs m)) (ckd (blk-origin m)))  ; read the image again: its blocks changed
            (declare (type u64 ckd))
            (blk-close m)
            (if (/= ckd 0) (blk-open-ckd m path len) (blk-open m path len bs))))))
    (cond ((= rw 1)
           (cond ((= had 1)
                  (blk-set-overlay m 0)
                  (say 0 "blk: " (text path len) " has an overlay that is not committed (" (text name nlen)
                       "): written in place, its blocks would hide the new ones. No writes; --commit commits it first")
                  +blk-store-refused+)
                 ((= (blk-sparse m) 1)
                  (blk-set-overlay m 0)
                  (say 0 "blk: " (text path len) " is an Android sparse image: it is not written in place. No writes")
                  +blk-store-refused+)
                 ((/= (blk-cckd m) 0)
                  (blk-set-overlay m 0)
                  (say 0 "blk: " (text path len) " is a compressed CKD image (CKD_C370): it is not written in place"
                       " (its free space is not described). No writes")
                  +blk-store-refused+)
                 (t
                  (let ((h (host-file-open-rw path len)))
                    (declare (type (signed-byte 32) h))
                    (if (< h 0)
                        (progn (blk-set-overlay m 0)
                               (say 0 "blk: " (text path len) " cannot be opened for writing. No writes")
                               +blk-store-refused+)
                        (progn (when (>= (blk-file m) 0) (host-file-close (blk-file m)))
                               (setf (blk-file m) h (blk-rw m) 1 (aref *blk-rws* (blk-no m)) 1)
                               (say 1 "blk: " (text path len) " is written in place")
                               +blk-store-rw+))))))
          ((= (blk-overlay m) 0) +blk-store-refused+)          ; no map: the device refuses writes (it says why)
          ((= had 1)
           (let ((h (host-file-open-rw name nlen)))
             (declare (type (signed-byte 32) h))
             (cond ((< h 0)
                    (say 0 "blk: " (text name nlen) " cannot be opened for writing: the writes last the run")
                    +blk-store-run+)
                   ((not (xov-fits-p m h))
                    (host-file-close (wrap 32 h))
                    (say 0 "blk: " (text name nlen) " is not an overlay of this image (its block size or the image's"
                         " size differ): left as it is, the writes last the run")
                    +blk-store-run+)
                   ((= (xov-load m h) 0)
                    (host-file-close (wrap 32 h))
                    (say 0 "blk: the map of " (text name nlen)
                         " cannot be read: left as it is, the writes last the run")
                    +blk-store-run+)
                   (t (setf (blk-ovf m) h (blk-ovdata m) (xov-data (blk-blocks m)) (blk-scratch m) (stage-alloc 8))
                      (say 1 "blk: " (text path len) ": its overlay " (text name nlen) " of earlier runs, "
                           (udec (blk-written m)) " blocks")
                      +blk-store-loaded+))))
          (t
           (let ((h (xov-make m name nlen)))
             (declare (type (signed-byte 32) h))
             (if (< h 0)
                 (progn (say 0 "blk: " (text name nlen) " cannot be made: the writes last the run")
                        +blk-store-run+)
                 (progn (setf (blk-ovf m) h (blk-ovdata m) (xov-data (blk-blocks m)) (blk-written m) 0
                              (blk-scratch m) (stage-alloc 8))
                        (say 1 "blk: " (text path len) ": its writes go to " (text name nlen))
                        +blk-store-new+)))))))

;;; ---- a save state (docs/run.md, "Disks") ------------------------------------------------------------
;;; A machine with disks names *BLK-DISKS* in its DEFINE-STATE and calls these from the run's hooks: BLK-STATE-NOTE from
;;; machine-before-save, BLK-STATE-FORGET from machine-before-load, BLK-STATE-CHECK from machine-state-check.

(defun blk-mode (k)
  "where medium K's writes go: 0 it takes none, 1 the wide space (they last the run), 2 the overlay's file, 3 the image"
  (declare (type u32 k))
  (cond ((= (aref *blk-rws* k) 1) 3) ((>= (aref *blk-ovfs* k) 0) 2) ((/= (aref *blk-bases* k) 0) 1) (t 0)))

(defun blk-disk-word (k w)
  "word W of medium K's five in *BLK-DISKS*, as this run has it; all 0 with no image open. The base tells the drive, for
   the state's struct finds its map by it; a drive that takes no writes has none, and is read by its number"
  (declare (type u32 k w))
  (if (or (>= k *blk-n*) (< (aref *blk-files* k) 0))
      0
      (case w (0 (+ 1 (blk-mode k))) (1 (aref *blk-sizes* k)) (2 (aref *blk-bss* k)) (3 (aref *blk-hashes* k))
        (t (aref *blk-bases* k)))))

(defun blk-state-note ()
  "a state is about to be saved: the disks it is made with"
  (dotimes (k +blk-media+)
    (dotimes (w +blk-disk-words+)
      (setf (aref *blk-disks* (+ (* k +blk-disk-words+) w)) (blk-disk-word k w))))
  nil)

(defun blk-state-forget ()
  "a state is about to be loaded: one that says nothing of its disks leaves none here"
  (dotimes (i (* +blk-media+ +blk-disk-words+)) (setf (aref *blk-disks* i) 0))
  nil)

(defun blk-say-disk (word bytes)
  "one disk's mode and size, as *BLK-DISKS* has them"
  (declare (type u64 word bytes))
  (if (= word 0)
      (host-write-string "none")
      (progn (host-write-udec bytes) (host-write-string " bytes, ")
             (host-write-string (case word (1 "no writes") (2 "writes that last the run") (3 "an overlay's file")
                                  (t "written in place")))))
  nil)

(defun blk-say-name (k)
  (declare (type u32 k))
  (dotimes (i (aref *blk-name-n* k)) (host-write-char (aref *blk-names* (+ (* k +blk-name-bytes+) i))))
  nil)

(defun blk-map-again (k)
  "medium K's map after a load: with an overlay's file the file's own, for a map of the state's would drop what was
   written since from the file at the next write; with none the state's, whose blocks are in the wide space with it
   -> 1; 0 when the file's cannot be read"
  (declare (type u32 k))
  (let* ((bs (aref *blk-bss* k)) (blocks (floor (+ (aref *blk-sizes* k) (- bs 1)) bs)) (bytes (floor (+ blocks 7) 8))
         (base (aref *blk-bases* k)) (n 0))
    (declare (type u32 bs) (type u64 blocks bytes base) (type (signed-byte 64) n))
    (case (blk-mode k)
      (2 (dotimes (i +xov-chunk+) (setf (aref *blk-lent* i) (mem-read 8 (+ stage-base i))))
         (setq n (xov-map base bytes (aref *blk-ovfs* k) stage-base))
         (dotimes (i +xov-chunk+) (mem-write 8 (+ stage-base i) (aref *blk-lent* i))))
      (1 (let ((i 0))
           (declare (type u64 i))
           (loop while (< i bytes)
                 do (setq n (+ n (logcount (wmem-read 8 (+ base +blk-overlay-map+ i) :le))) i (+ i 1)))))
      (t nil))
    (when (>= n 0) (setf (aref *blk-counts* k) (wrap 64 n)))
    (if (< n 0) 0 1)))

(defun blk-state-check (r)
  "host-state-load gave R -> R; or, for a state that is in, -4 (run's +STATE-REFUSED+) after saying which disk of it is
   not this run's: in number, drive, name, size, block size or where its writes go. The files stay this run's either
   way"
  (declare (type (signed-byte 32) r))
  (let ((bad 0))
    (declare (type u32 bad))
    (when (= r 0)
      (dotimes (k +blk-media+)
        (let ((at (* k +blk-disk-words+)))
          (declare (type u32 at))
          (unless (and (= (aref *blk-disks* at) (blk-disk-word k 0))
                       (= (aref *blk-disks* (+ at 1)) (blk-disk-word k 1))
                       (= (aref *blk-disks* (+ at 2)) (blk-disk-word k 2))
                       (= (aref *blk-disks* (+ at 3)) (blk-disk-word k 3))
                       (= (aref *blk-disks* (+ at 4)) (blk-disk-word k 4)))
            (setq bad (+ bad 1))
            (host-write-string "state: disk ") (host-write-udec k)
            (when (/= (blk-disk-word k 0) 0)
              (host-write-string " (") (blk-say-name k) (host-write-string ")"))
            (host-write-string " is not the state's: the state has ")
            (blk-say-disk (aref *blk-disks* at) (aref *blk-disks* (+ at 1)))
            (host-write-string ", this run ")
            (blk-say-disk (blk-disk-word k 0) (blk-disk-word k 1))
            (when (and (= (aref *blk-disks* at) (blk-disk-word k 0))
                       (= (aref *blk-disks* (+ at 1)) (blk-disk-word k 1)))
              (host-write-string "; its name, its block size or its drive is another"))
            (host-write-string ". Refused, nothing written to it")
            (host-newline))))
      (when (= bad 0)
        (dotimes (k *blk-n*)
          (when (>= (aref *blk-files* k) 0)         ; a closed one has no map
            (when (= (blk-map-again k) 0)
              (setq bad (+ bad 1))
              (host-write-string "state: the map of disk ") (blk-say-name k)
              (host-write-string "'s overlay cannot be read. Refused, nothing written to it")
              (host-newline))
            (when (and (= bad 0) (>= (blk-mode k) 2))
              (host-write-string "state: disk ") (blk-say-name k)
              (host-write-string " is as its file is now, with what was written since the state was made: the ")
              (host-write-string "machine's memory may be older than its disk")
              (host-newline))))))
    (if (> bad 0) -4 r)))

;;; ---- the options: --hdX-rw and --commit [NAME] (src/run/machine.lisp, docs/run.md "Disks") ---------

(declaim (type u32 *opt-commit* *opt-commit-given* *commit-matched*))
(defparameter *opt-commit* #xFFFFFFFF)       ; --commit's NAME, its argument's index; none: all the disks
(defparameter *opt-commit-given* 0)          ; 1: --commit given
(defparameter *commit-matched* 0)            ; 1: NAME named a disk of the run

(defun blk-commit-wanted (k path len)
  "1 when --commit names disk K (--hda 0) over the image named by the LEN bytes at flat PATH: --commit with no NAME,
   or NAME hdA (A the disk's letter) or the image's path as given"
  (declare (type u32 k path len))
  (cond ((= *opt-commit-given* 0) 0)
        ((= *opt-commit* #xFFFFFFFF) 1)
        (t (let* ((p (stage-alloc 4096)) (n (host-arg *opt-commit* p 4096)))
             (declare (type u32 p) (type (signed-byte 32) n))
             (if (or (and (= n 3) (= (mem-read 8 p) 104) (= (mem-read 8 (+ p 1)) 100) (= (mem-read 8 (+ p 2)) (+ 97 k)))
                     (and (= n len)
                          (let ((same 1))
                            (declare (type u32 same))
                            (dotimes (i len) (unless (= (mem-read 8 (+ p i)) (mem-read 8 (+ path i))) (setq same 0)))
                            (= same 1))))
                 (progn (setq *commit-matched* 1) 1)
                 0)))))

(defun blk-commit-check ()
  "after the disks opened: a --commit NAME that named none of them said"
  (when (and (= *opt-commit-given* 1) (/= *opt-commit* #xFFFFFFFF) (= *commit-matched* 0))
    (let* ((p (stage-alloc 4096)) (n (host-arg *opt-commit* p 4096)))
      (declare (type u32 p) (type (signed-byte 32) n))
      (say 0 "blk: --commit " (text p (max n 0)) " names no disk of this run (hda..hdz, or an image's path as given):"
           " nothing committed")))
  nil)

(defun blk-disk-store (m k path len rw)
  "the medium of disk K (--hda 0) over the image named by the LEN bytes at flat PATH, its overlay's map set: where its
   writes go, from the options (RW 1: --hdX-rw) -> BLK-STORE's answer"
  (declare (type blk m) (type u32 k path len rw))
  (blk-store m path len rw (blk-commit-wanted k path len)))
