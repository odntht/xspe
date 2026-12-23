;;;; cckd.lisp - Hercules CKD images: the raw form (CKD_P370) and the compressed form (CKD_C370), a track at a time.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A count-key-data disk (a 2314, 3330, 3340, 3350, 3375, 3380 or 3390)
;;;; in the image files of the Hercules emulator. Every fact of the formats
;;;; here is from Hercules alone ([HYPERION]: cckd.h, cckd64.h, dasdblks.h,
;;;; ckddasd.c, cckddasd.c); IBM's DASD manuals were not at hand. Nothing of
;;;; Hercules' code is copied (it is under the Q Public Licence): this is the
;;;; behaviour, written again.
;;;;
;;;;   * The device header (512 bytes, cckd.h CKD_DEVHDR): the id (8 ASCII
;;;;     bytes), the heads a cylinder (a u32), the track size (a u32: the
;;;;     bytes of a track image, a multiple of 512), the low byte of the
;;;;     device type (14h 2314, 30h 3330, 40h 3340, 50h 3350, 75h 3375, 80h
;;;;     3380, 90h 3390), the file's number (0: the only file) and the high
;;;;     cylinder (a u16). These three numbers are always little-endian.
;;;;   * CKD_P370: the track images follow the header, track N at byte
;;;;     512 + N x the track size; the cylinders are what the file holds
;;;;     (ckddasd.c, its check that the size is whole tracks).
;;;;   * CKD_C370: the compressed device header follows at byte 512
;;;;     (CCKD_DEVHDR: the version, the options, whose bit 02h says the
;;;;     numbers of the file are big-endian, the L1 entries at +4, the
;;;;     cylinders at +40, the null track format at +44); the L1 table at
;;;;     1024, a u32 a 256 tracks: the offset of their L2 table, 0 for none
;;;;     (a base file's "no table") or FFFFFFFFh (a shadow file's); an L2
;;;;     table is 256 entries of {offset u32, length u16, size u16}. A track
;;;;     with an offset is an image of LENGTH bytes there: its 5-byte header
;;;;     (byte 0: the compression, 0 none, 1 zlib, 2 bzip2, in its low 2
;;;;     bits; then CC HH) and its body, the rest of the track as it is or
;;;;     one zlib stream. A track with no offset, or under no L2 table, is a
;;;;     null track, built as cckddasd.c's cckd_null_trk builds it.
;;;;   * The track image the device works on (both forms): the home address
;;;;     (0, CC, HH), then the records, each an 8-byte count (CC HH R KL DL,
;;;;     big-endian), its key and its data, R0 first; the end of the track is
;;;;     a count of eight FFh bytes. CKD-READ-TRACK gives the whole track
;;;;     size: what follows the end of the track is zeros.
;;;;
;;;; Refused, by name: another id (a shadow file, CKD_S370; the 64-bit forms,
;;;; CKD_P064, CKD_C064, CKD_S064; FBA images), a file of a multi-file image
;;;; (its number not 0), a device type not in the list above, a header that
;;;; does not agree with itself or with the file, and a track compressed
;;;; with bzip2 (said once an image; the track then reads as a null track,
;;;; and its device reports an equipment check). Nothing here writes an
;;;; image: the writes of a device over one go to src/dev/storage/blk's
;;;; overlay.

(in-package :lib)

(defconstant +cckd-images+ 40)          ; the images a run opens at most (as src/dev/storage/blk's media)
(defconstant +cckd-raw+ 1)              ; CKD_P370: the tracks as they are
(defconstant +cckd-comp+ 2)             ; CKD_C370: the L1 and L2 tables, the tracks compressed or null
(defconstant +cckd-first+ 512)          ; a raw image's track 0 (the device header's size)
(defconstant +cckd-l1+ 1024)            ; a compressed image's L1 table
(defconstant +cckd-rec+ 8)              ; a count field's bytes
(defconstant +cckd-ha+ 5)               ; the home address's bytes (the track header)
;; a null track of format 2 (a 3390's, cckd.h CKD_NULLTRK_SIZE2): the home address, R0, 12 records of 4 KiB, the end
(defconstant +cckd-null2+ (+ 5 16 (* 12 (+ 8 4096)) 8))

(declaim (type (simple-array u32 (40)) *cckd-kind* *cckd-heads* *cckd-trksz* *cckd-cyls* *cckd-devt*
               *cckd-null* *cckd-big* *cckd-n1* *cckd-l1* *cckd-said*)
         (type u32 *cckd-n* *cckd-cbuf*))
(defparameter *cckd-n* 0)               ; the images opened
(defparameter *cckd-cbuf* 0)            ; a track as the file has it, 64 KiB in staging, taken at the first open
;; by image: its form, heads, track size, cylinders, device type (3350h), null track format, 1 when big-endian, L1
;; entries, the L1 table's copy in staging, the reasons said (a bit each)
(defparameter *cckd-kind* (make-array 40 :element-type 'u32 :initial-element 0))
(defparameter *cckd-heads* (make-array 40 :element-type 'u32 :initial-element 0))
(defparameter *cckd-trksz* (make-array 40 :element-type 'u32 :initial-element 0))
(defparameter *cckd-cyls* (make-array 40 :element-type 'u32 :initial-element 0))
(defparameter *cckd-devt* (make-array 40 :element-type 'u32 :initial-element 0))
(defparameter *cckd-null* (make-array 40 :element-type 'u32 :initial-element 0))
(defparameter *cckd-big* (make-array 40 :element-type 'u32 :initial-element 0))
(defparameter *cckd-n1* (make-array 40 :element-type 'u32 :initial-element 0))
(defparameter *cckd-l1* (make-array 40 :element-type 'u32 :initial-element 0))
(defparameter *cckd-said* (make-array 40 :element-type 'u32 :initial-element 0))

(defun cckd-heads (k) (declare (type u32 k)) (aref *cckd-heads* (min k 39)))
(defun cckd-trksize (k) (declare (type u32 k)) (aref *cckd-trksz* (min k 39)))
(defun cckd-cyls (k) (declare (type u32 k)) (aref *cckd-cyls* (min k 39)))
(defun cckd-devtype (k) "the device type, 3350h" (declare (type u32 k)) (aref *cckd-devt* (min k 39)))
(defun cckd-kind (k) "+cckd-raw+ or +cckd-comp+" (declare (type u32 k)) (aref *cckd-kind* (min k 39)))
(defun cckd-tracks (k) (declare (type u32 k)) (* (cckd-cyls k) (cckd-heads k)))

(defun cckd-id-p (hd a b c d)
  "the device header at flat HD has the id \"CKD_\" and the four bytes A B C D"
  (declare (type u32 hd a b c d))
  (and (= (mem-read 8 hd) 67) (= (mem-read 8 (+ hd 1)) 75) (= (mem-read 8 (+ hd 2)) 68) (= (mem-read 8 (+ hd 3)) 95)
       (= (mem-read 8 (+ hd 4)) a) (= (mem-read 8 (+ hd 5)) b) (= (mem-read 8 (+ hd 6)) c)
       (= (mem-read 8 (+ hd 7)) d)))

(defun cckd-devt-of (b)
  "the device type of the device header's byte 16 (ckddasd.c: its low byte), 0 for one not described"
  (declare (type u32 b))
  (case b (#x14 #x2314) (#x30 #x3330) (#x40 #x3340) (#x50 #x3350) (#x75 #x3375) (#x80 #x3380) (#x90 #x3390) (t 0)))

(defun cckd-num (k ea n)
  "the N-byte number (2 or 4) at flat EA of image K's compressed header or tables, in the file's byte order"
  (declare (type u32 k ea n))
  (if (= n 2)
      (if (= (aref *cckd-big* k) 1) (mem-read 16 ea :be) (mem-read 16 ea :le))
      (if (= (aref *cckd-big* k) 1) (mem-read 32 ea :be) (mem-read 32 ea :le))))

(defun cckd-refuse (what)
  "the image is not opened, WHAT said -> FMT-E-UNSUPPORTED"
  (declare (type u32 what))
  (case what
    (1 (say 0 "cckd: a CKD shadow file (CKD_S370) is not read: only its base image"))
    (2 (say 0 "cckd: a 64-bit CKD image (CKD_P064, CKD_C064, CKD_S064) is not read yet"))
    (3 (say 0 "cckd: not a CKD image (its id is not CKD_P370 or CKD_C370)"))
    (4 (say 0 "cckd: a file of a multi-file CKD image (its number is not 0) is not read: join it into one first"))
    (5 (say 0 "cckd: a device type not described (read: 2314, 3330, 3340, 3350, 3375, 3380, 3390)"))
    (6 (say 0 "cckd: its header does not agree with the file (heads, track size, cylinders or tables)"))
    (7 (say 0 "cckd: a run opens " (udec +cckd-images+) " CKD images at most"))
    (t (say 0 "cckd: the staging area is full")))
  fmt-e-unsupported)

(defun cckd-open (h)
  "the CKD image open as host file H: its headers read and checked (and the L1 table of a compressed one copied to
   staging) -> its number, 0 and up, or a negative FMT-E- code (the reason said)"
  (declare (type s32 h))
  (let ((hd (stage-alloc 1024)) (k *cckd-n*) (got 0))
    (declare (type u32 hd k) (type s64 got))
    (when (= *cckd-cbuf* 0) (setq *cckd-cbuf* (stage-alloc #x10040)))
    (when (or (= hd 0) (= *cckd-cbuf* 0)) (return-from cckd-open (cckd-refuse 8)))
    (dotimes (i 1024) (mem-write 8 (+ hd i) 0))
    (setq got (host-file-read (wrap 32 h) 0 hd 1024))
    (when (< got 512) (return-from cckd-open (cckd-refuse 3)))
    (let ((raw (cckd-id-p hd 80 51 55 48)) (comp (cckd-id-p hd 67 51 55 48))
          (heads (mem-read 32 (+ hd 8) :le)) (trksz (mem-read 32 (+ hd 12) :le))
          (devt (cckd-devt-of (mem-read 8 (+ hd 16)))) (highcyl (mem-read 16 (+ hd 18) :le)))
      (declare (type u32 heads trksz devt highcyl))
      (cond ((cckd-id-p hd 83 51 55 48) (return-from cckd-open (cckd-refuse 1)))
            ((or (cckd-id-p hd 80 48 54 52) (cckd-id-p hd 67 48 54 52) (cckd-id-p hd 83 48 54 52))
             (return-from cckd-open (cckd-refuse 2)))
            ((not (or raw comp)) (return-from cckd-open (cckd-refuse 3)))
            ((/= (mem-read 8 (+ hd 17)) 0) (return-from cckd-open (cckd-refuse 4)))
            ((= devt 0) (return-from cckd-open (cckd-refuse 5)))
            ((or (= heads 0) (> heads 255) (< trksz 64) (> trksz #x10000)) (return-from cckd-open (cckd-refuse 6)))
            ((>= k +cckd-images+) (return-from cckd-open (cckd-refuse 7))))
      (setf (aref *cckd-heads* k) heads (aref *cckd-trksz* k) trksz (aref *cckd-devt* k) devt
            (aref *cckd-said* k) 0 (aref *cckd-big* k) 0 (aref *cckd-null* k) 0 (aref *cckd-n1* k) 0
            (aref *cckd-l1* k) 0)
      (if raw
          ;; the cylinders are the file's whole tracks; the high cylinder is 0 or the last one (ckddasd.c)
          (let* ((size (host-file-size (wrap 32 h))) (body (if (> size 512) (- size 512) 0))
                 (cyls (floor (floor body trksz) heads)))
            (declare (type s64 size) (type u64 body cyls))
            (when (or (= cyls 0) (> cyls #xFFFF) (/= (* cyls heads trksz) body)
                      (and (/= highcyl 0) (/= highcyl (- cyls 1))))
              (return-from cckd-open (cckd-refuse 6)))
            (setf (aref *cckd-kind* k) +cckd-raw+ (aref *cckd-cyls* k) (wrap 32 cyls)))
          (let ((ch (+ hd 512)))                      ; the compressed device header
            (declare (type u32 ch))
            (when (< got 1024) (return-from cckd-open (cckd-refuse 6)))
            (setf (aref *cckd-big* k) (if (logbitp 1 (mem-read 8 (+ ch 3))) 1 0))
            (let ((n1 (cckd-num k (+ ch 4) 4)) (cyls (cckd-num k (+ ch 40) 4)) (nullfmt (mem-read 8 (+ ch 44))))
              (declare (type u32 n1 cyls nullfmt))
              (when (or (= cyls 0) (> cyls #xFFFF) (> nullfmt 2) (> n1 #x10000) (< (* n1 256) (* cyls heads))
                        (and (= nullfmt 2) (< trksz +cckd-null2+)))
                (return-from cckd-open (cckd-refuse 6)))
              (let ((l1 (stage-alloc (* 4 n1))))
                (declare (type u32 l1))
                (when (= l1 0) (return-from cckd-open (cckd-refuse 8)))
                (when (< (host-file-read (wrap 32 h) +cckd-l1+ l1 (* 4 n1)) (* 4 n1))
                  (return-from cckd-open (cckd-refuse 6)))
                (setf (aref *cckd-kind* k) +cckd-comp+ (aref *cckd-cyls* k) cyls (aref *cckd-null* k) nullfmt
                      (aref *cckd-n1* k) n1 (aref *cckd-l1* k) l1)))))
      (setq *cckd-n* (+ k 1))
      (sext 32 k))))

;;; ---- a track ------------------------------------------------------------------------------------

(defun cckd-put-count (ea cyl head r kl dl)
  "a count field at flat EA"
  (declare (type u32 ea cyl head r kl dl))
  (mem-write 16 ea cyl :be) (mem-write 16 (+ ea 2) head :be) (mem-write 8 (+ ea 4) r) (mem-write 8 (+ ea 5) kl)
  (mem-write 16 (+ ea 6) dl :be))

(defun cckd-null-track (k trk fmt ea)
  "the null track TRK of image K in format FMT at flat EA, whose track size of bytes are zeros: the home address and
   R0 (no key, 8 bytes of data), then for format 0 R1 the end of file (no key, no data), for format 2 R1 to R12 (no
   key, 4096 bytes of data each), then the end of the track (cckddasd.c cckd_null_trk) -> its bytes"
  (declare (type u32 k trk fmt ea))
  (let* ((heads (cckd-heads k)) (cyl (floor trk heads)) (head (mod trk heads)) (p (+ ea 5)))
    (declare (type u32 cyl head p))
    (mem-write 8 ea 0) (mem-write 16 (+ ea 1) cyl :be) (mem-write 16 (+ ea 3) head :be)
    (cckd-put-count p cyl head 0 0 8)
    (setq p (+ p 16))
    (cond ((= fmt 0) (cckd-put-count p cyl head 1 0 0) (setq p (+ p 8)))
          ((= fmt 2) (dotimes (i 12) (cckd-put-count p cyl head (+ i 1) 0 4096) (setq p (+ p 8 4096)))))
    (dotimes (i 8) (mem-write 8 (+ p i) #xFF))
    (- (+ p 8) ea)))

(defun cckd-said-once (k bit)
  "1 the first time image K says reason BIT"
  (declare (type u32 k bit))
  (if (logbitp bit (aref *cckd-said* k))
      0
      (progn (setf (aref *cckd-said* k) (logior (aref *cckd-said* k) (ash 1 bit))) 1)))

(defun cckd-null-of (k len)
  "the null track format of an L2 entry with no offset and LENGTH LEN: LEN when it names one, else the header's; a 0
   under a header of format 2 is 2 (cckddasd.c, its compatibility check of 2005)"
  (declare (type u32 k len))
  (cond ((> len 2) (aref *cckd-null* k))
        ((and (= len 0) (= (aref *cckd-null* k) 2)) 2)
        (t len)))

(defun cckd-null-give (k trk fmt ea)
  "CCKD-NULL-TRACK -> 1; 0, nothing written, for a format 2 that an entry names and the track size does not hold"
  (declare (type u32 k trk fmt ea))
  (if (and (= fmt 2) (< (cckd-trksize k) +cckd-null2+))
      0
      (progn (cckd-null-track k trk fmt ea) 1)))

(defun cckd-comp-track (k h trk ea)
  "track TRK of the compressed image K open as H to flat EA (zeros there) -> 1; 0 when the file does not give it"
  (declare (type u32 k trk ea) (type s32 h))
  (let ((l1i (ash trk -8)) (trksz (cckd-trksize k)) (b *cckd-cbuf*))
    (declare (type u32 l1i trksz b))
    (when (>= l1i (aref *cckd-n1* k)) (return-from cckd-comp-track 0))
    (let ((l2 (cckd-num k (+ (aref *cckd-l1* k) (* 4 l1i)) 4)))
      (declare (type u32 l2))
      (cond ((= l2 0) (return-from cckd-comp-track (cckd-null-give k trk (aref *cckd-null* k) ea)))
            ((= l2 #xFFFFFFFF) (return-from cckd-comp-track (cckd-null-give k trk (cckd-null-of k 0) ea))))
      (when (< (host-file-read (wrap 32 h) (+ l2 (* 8 (logand trk 255))) b 8) 8) (return-from cckd-comp-track 0))
      (let ((pos (cckd-num k b 4)) (len (cckd-num k (+ b 4) 2)))
        (declare (type u32 pos len))
        (when (or (= pos 0) (= pos #xFFFFFFFF))
          (return-from cckd-comp-track (cckd-null-give k trk (cckd-null-of k (if (= pos 0) len 0)) ea)))
        (when (or (< len 5) (< (host-file-read (wrap 32 h) pos b len) len)) (return-from cckd-comp-track 0))
        (case (logand (mem-read 8 b) 3)
          (0 (when (> len trksz) (return-from cckd-comp-track 0))
             (dotimes (i len) (mem-write 8 (+ ea i) (mem-read 8 (+ b i)))))
          (1 (dotimes (i 5) (mem-write 8 (+ ea i) (mem-read 8 (+ b i))))
             (when (< (zlib-inflate (+ b 5) (- len 5) (+ ea 5) (- trksz 5)) 0) (return-from cckd-comp-track 0)))
          (2 (when (= (cckd-said-once k 0) 1)
               (say 0 "cckd: a track compressed with bzip2 is not read (no bzip2 here): it reads as a null track"
                    " and its device reports an equipment check; later ones are not said"))
             (return-from cckd-comp-track 0))
          (t (return-from cckd-comp-track 0)))
        (mem-write 8 ea 0)
        ;; the track's header names it (cckddasd.c cckd_cchh)
        (let ((cyl (mem-read 16 (+ ea 1) :be)) (head (mem-read 16 (+ ea 3) :be)))
          (declare (type u32 cyl head))
          (if (and (< cyl (cckd-cyls k)) (< head (cckd-heads k)) (= (+ (* cyl (cckd-heads k)) head) trk)) 1 0))))))

(defun cckd-read-track (k h trk ea)
  "track TRK of image K open as host file H to flat EA, the whole track size of bytes (zeros past the end of the
   track) -> 1; 0 when the file does not give it whole (a table, a length, a stream or a header wrong): EA then holds
   the null track of format 0, as Hercules gives it with its equipment check"
  (declare (type u32 k trk ea) (type s32 h))
  (let ((trksz (cckd-trksize k)))
    (declare (type u32 trksz))
    (dotimes (i trksz) (mem-write 8 (+ ea i) 0))
    (let ((ok (cond ((>= trk (cckd-tracks k)) 0)
                    ((= (cckd-kind k) +cckd-raw+)
                     (if (= (host-file-read (wrap 32 h) (+ +cckd-first+ (* trk trksz)) ea trksz) trksz) 1 0))
                    (t (cckd-comp-track k h trk ea)))))
      (declare (type u32 ok))
      (when (= ok 0)
        (dotimes (i trksz) (mem-write 8 (+ ea i) 0))
        (cckd-null-track k trk 0 ea))
      ok)))
