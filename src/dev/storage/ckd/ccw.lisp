;;;; ccw.lisp - a CKD DASD's channel commands: seek, search, read, write, sense, as MVS 3.8 issues them.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Each command as Hercules executes it ([HYPERION] ckddasd.c,
;;;; ckd_dasd_execute_ccw), written again: its checks in Hercules' order, its
;;;; status (channel end and device end; status modifier when a search
;;;; matched, which makes the channel skip the TIC that follows it; unit
;;;; exception for a data area of no bytes; unit check with the sense bytes
;;;; of the error), and the flags a channel program carries from one command
;;;; to the next: the seeks, the file mask, the index marker, which search
;;;; matched before a write.
;;;;
;;;; A Read IPL opens a domain of two commands (Hercules gives it a Locate
;;;; Record's: orient to the data, read data) in which only the reads run.
;;;; The ECKD commands (Define Extent, Locate Record and its extended form,
;;;; Prefix, Read Track, Write CKD Next Track, the Write Update commands),
;;;; Write Special CKD and the reads of a track overflow record, Space Count
;;;; (not in Hercules), the diagnostic commands and the subsystem and path
;;;; group commands are refused by name, once, with command reject: MVS 3.8
;;;; uses none of them on these disks. Data chaining is the channel's: a
;;;; read gives the whole field in *CKD-BUF* (CKD-AVAIL), and a write takes
;;;; the bytes the channel gathered.

(in-package :dev.storage.ckd)

(defun chain-reset (u)
  "a new channel program on unit U: no seek, file mask 0, no index marker, no search matched, no domain"
  (declare (type u32 u))
  (setf (uf flags u) 0 (uf fmask u) 0 (uf lcount u) 0)
  nil)

(defun ckd-start (u)
  "a channel program starts on unit U: the chain's flags reset, the unit at its track's index (its orientation is
   lost between programs)"
  (declare (type u32 u))
  (when (< u +ckd-units+)
    (chain-reset u)
    (setf (uf prev u) 0 (uf orient u) +or-index+ (uf off u) 5 (uf rec u) 0 (uf kl u) 0 (uf dl u) 0))
  nil)

(defun eckd-cu-p (u)
  "unit U's control unit asks a read or search to follow a seek in its channel program (a 3880 or a 2107)"
  (declare (type u32 u))
  (or (= (cu-of u) +cu-3880+) (= (cu-of u) +cu-2107+)))

(defun chaining (u)
  "the read or search on unit U follows a Seek, Recalibrate or Read IPL of its program, where its control unit asks
   it (ckd_chaining_check) -> 0, or the status of a command reject (format 2)"
  (declare (type u32 u))
  (if (and (eckd-cu-p u) (not (flag u +f-seek+)) (not (flag u +f-recal+)) (not (flag u +f-rdipl+)))
      (progn (build-sense u +s0-cr+ 0 0 2 2) +check+)
      0))

(defun in-domain (u)
  "unit U is in the domain a Read IPL opened"
  (declare (type u32 u))
  (> (uf lcount u) 0))

(defun data-status (u)
  "the status of a read or write whose record has a data area of no bytes: unit exception"
  (declare (type u32 u))
  (if (= (uf dl u) 0) (logior +ok+ +st-ux+) +ok+))

(defmacro try (form)
  "FORM's status, returned from the command when it is not 0"
  (let ((s (gensym)))
    `(let ((,s ,form)) (declare (type u32 ,s)) (unless (= ,s 0) (return-from op ,s)))))

;;; ---- the commands ----------------------------------------------------------------------------------

(defun op-read-ipl (u count)
  (declare (type u32 u count))
  (block op
    (when (or (flag u +f-xtdef+) (flag u +f-setfm+) (in-domain u)) (return-from op (reject u 2)))
    (flag-set u +f-xtdef+) (flag-set u +f-setfm+)
    (setf (uf lcount u) 2)
    (try (seek u 0 0))
    (try (read-count u 2))
    (take count (uf dl u))
    (setf (uf avail u) (uf dl u))
    (try (read-data u 2 0))
    (flag-set u +f-rdipl+)
    (data-status u)))

(defun op-read-data (u code count)
  "Read Data, 06h and 86h"
  (declare (type u32 u code count))
  (block op
    (try (chaining u))
    (unless (or (= (uf orient u) +or-count+) (= (uf orient u) +or-key+)) (try (read-count u code)))
    (take count (uf dl u))
    (setf (uf avail u) (uf dl u))
    (try (read-data u code 0))
    (data-status u)))

(defun op-read-kd (u code count)
  "Read Key and Data, 0Eh and 8Eh"
  (declare (type u32 u code count))
  (block op
    (try (chaining u))
    (unless (= (uf orient u) +or-count+) (try (read-count u code)))
    (let ((kl (uf kl u)))
      (declare (type u32 kl))
      (take count (+ kl (uf dl u)))
      (setf (uf avail u) (+ kl (uf dl u)))
      (try (read-key u code))
      (dotimes (i kl) (put8 i (mem-read 8 (+ *kpos* i))))
      (try (read-data u code kl)))
    (data-status u)))

(defun op-read-count (u code count)
  "Read Count, 12h and 92h"
  (declare (type u32 u code count))
  (block op
    (try (chaining u))
    (try (read-count u code))
    (take count 8)
    (setf (uf avail u) 8)
    (count-out u 0)
    +ok+))

(defun op-read-ckd (u code count r0)
  "Read Count Key and Data (1Eh, 9Eh), or Read R0 (16h, 96h) when R0 is 1: R0 of the track, of the next one for the
   multitrack form outside a domain"
  (declare (type u32 u code count r0))
  (block op
    (try (chaining u))
    (when (= r0 1)
      (when (and (logbitp 7 code) (not (in-domain u))) (try (mt-advance u)))
      (try (seek u (uf cyl u) (uf head u))))
    (try (read-count u code))
    (let ((kl (uf kl u)) (size (+ 8 (uf kl u) (uf dl u))))
      (declare (type u32 kl size))
      (take count size)
      (setf (uf avail u) size)
      (count-out u 0)
      (try (read-key u code))
      (dotimes (i kl) (put8 (+ 8 i) (mem-read 8 (+ *kpos* i))))
      (try (read-data u code (+ 8 kl))))
    (data-status u)))

(defun op-read-ha (u code count)
  "Read Home Address, 1Ah and 9Ah: its 5 bytes (0, CC, HH)"
  (declare (type u32 u code count))
  (block op
    (try (chaining u))
    (when (and (logbitp 7 code) (not (in-domain u))) (try (mt-advance u)))
    (try (seek u (uf cyl u) (uf head u)))
    (take count 5)
    (setf (uf avail u) 5)
    (dotimes (i 5) (put8 i (mem-read 8 (tb u i))))
    +ok+))

(defun op-read-multiple (u count)
  "Read Multiple Count Key and Data, 5Eh: the records from where the unit is to the end of the track"
  (declare (type u32 u count))
  (block op
    (try (chaining u))
    (when (in-domain u) (return-from op (reject u 2)))
    (let ((size 0))
      (declare (type u32 size))
      (loop
        (try (read-count u #x5E))
        (when (= (uf orient u) +or-eot+) (return))
        (count-out u size)
        (setq size (+ size 8))
        (try (read-key u #x5E))
        (dotimes (i (uf kl u)) (put8 (+ size i) (mem-read 8 (+ *kpos* i))))
        (setq size (+ size (uf kl u)))
        (try (read-data u #x5E size))
        (setq size (+ size (uf dl u))))
      (take count size)
      (setf (uf avail u) size))
    +ok+))

(defun op-seek (u code count)
  "Seek (07h), Seek Cylinder (0Bh), Seek Head (1Bh): the BBCCHH in *CKD-BUF*"
  (declare (type u32 u code count))
  (block op
    (when (in-domain u) (return-from op (reject u 2)))
    (when (and (= (cu-of u) +cu-2107+) (= code #x1B) (not (flag u +f-seek+)) (not (flag u +f-recal+))
               (not (flag u +f-rdipl+)))
      (return-from op (reject u 2)))
    (let ((sk (logand (uf fmask u) +fm-skctl+)))
      (declare (type u32 sk))
      (when (or (and (= code #x07) (/= sk 0))
                (and (= code #x0B) (/= sk 0) (/= sk +fm-cylhd+))
                (and (= code #x1B) (= sk +fm-inhsmt+)))
        (return-from op (check1 u +s1-fp+))))
    (take count 6)
    (when (< count 6) (return-from op (reject u 3)))
    (let ((bin (logior (ash (get8 0) 8) (get8 1))) (cyl (logior (ash (get8 2) 8) (get8 3)))
          (head (logior (ash (get8 4) 8) (get8 5))))
      (declare (type u32 bin cyl head))
      (when (= code #x1B) (setq cyl (uf cyl u)))
      (when (or (/= bin 0) (>= cyl (uf cyls u)) (>= head (uf heads u))) (return-from op (reject u 4)))
      (try (seek u cyl head)))
    (flag-set u +f-seek+)
    +ok+))

(defun op-recalibrate (u)
  "Recalibrate, 13h: cylinder 0 head 0; a 3390 has it no more"
  (declare (type u32 u))
  (block op
    (when (or (= (devt u) #x3390) (= (cu-of u) +cu-2107+)) (return-from op (reject u 1)))
    (when (in-domain u) (return-from op (reject u 2)))
    (when (or (/= (logand (uf fmask u) +fm-skctl+) 0) (= (logand (uf fmask u) +fm-aauth+) +fm-diag+))
      (return-from op (check1 u +s1-fp+)))
    (try (seek u 0 0))
    (flag-set u +f-recal+)
    +ok+))

(defun op-restore (u)
  "Restore, 17h: a no-operation where the device still has it"
  (declare (type u32 u))
  (cond ((or (= (devt u) #x3390) (= (cu-of u) +cu-2107+)) (reject u 1))
        ((in-domain u) (reject u 2))
        (t +ok+)))

(defun op-set-file-mask (u count)
  "Set File Mask, 1Fh: once a program, before any Read IPL"
  (declare (type u32 u count))
  (block op
    (when (or (flag u +f-xtdef+) (flag u +f-setfm+) (in-domain u)) (return-from op (reject u 2)))
    (take count 1)
    (when (< count 1) (return-from op (reject u 3)))
    (setf (uf fmask u) (get8 0))
    (when (/= (logand (uf fmask u) +fm-resv+) 0) (return-from op (reject u 4)))
    ;; a 2107 takes no diagnostic authorization alone, and the two bits together as device support
    (when (and (= (cu-of u) +cu-2107+) (/= (logand (uf fmask u) +fm-diag+) 0))
      (if (= (logand (uf fmask u) +fm-dsf+) 0)
          (return-from op (reject u 4))
          (setf (uf fmask u) (logand (uf fmask u) (logxor #xFF +fm-diag+)))))
    (flag-set u +f-setfm+)
    +ok+))

(defun op-sector (u code count)
  "Read Sector (22h: sector 0) and Set Sector (23h), on a disk with rotational position sensing"
  (declare (type u32 u code count))
  (block op
    (when (= (dv (uf row u) +dv-sectors+) 0) (return-from op (reject u 1)))
    (when (in-domain u) (return-from op (reject u 2)))
    (if (= code #x22)
        (progn (take count 1) (setf (uf avail u) 1) (put8 0 0))
        (progn (try (chaining u))
               (take count 1)
               (when (< count 1) (return-from op (reject u 3)))))
    +ok+))

(defun compare (a from n)
  "the N bytes at flat A against N of *CKD-BUF* from byte FROM: 0 equal, 1 high (A's greater), 2 low"
  (declare (type u32 a from n))
  (dotimes (i n)
    (let ((x (mem-read 8 (+ a i))) (y (get8 (+ from i))))
      (declare (type u32 x y))
      (cond ((> x y) (return-from compare 1))
            ((< x y) (return-from compare 2)))))
  0)

(defun matched (code rc)
  "the status of a search: status modifier when CODE's condition (bit 2 equal, bit 1 high) holds for RC"
  (declare (type u32 code rc))
  (if (or (and (logbitp 5 code) (= rc 0)) (and (logbitp 6 code) (= rc 1))) (logior +ok+ +st-sm+) +ok+))

(defun op-search-key (u code count)
  "Search Key Equal (29h), High (49h), Equal or High (69h), and their multitrack forms: the next record's key"
  (declare (type u32 u code count))
  (block op
    (try (chaining u))
    (when (in-domain u) (return-from op (reject u 2)))
    (try (read-key u code))
    (let ((n (min count (uf kl u))))
      (declare (type u32 n))
      (take count (uf kl u))
      (when (= (uf kl u) 0) (return-from op +ok+))
      (let ((rc (compare *kpos* 0 n)))
        (declare (type u32 rc))
        (if (and (= rc 0) (= n (uf kl u)) (= (logand code #x7F) #x29)) (flag-set u +f-kyeq+) (flag-clear u +f-kyeq+))
        (matched code rc)))))

(defun op-search-id (u code count)
  "Search ID Equal (31h), High (51h), Equal or High (71h), and their multitrack forms: the next count's CCHHR, R0's
   too"
  (declare (type u32 u code count))
  (block op
    (try (chaining u))
    (when (in-domain u) (return-from op (reject u 2)))
    (try (read-count u code))
    (let* ((n (min count 5)) (at (tb u (- (uf off u) 8))) (rc 0))
      (declare (type u32 n at rc))
      (take count 5)
      ;; the track overflow bit is not compared
      (let ((c0 (if (< (uf cyls u) 32768) (logand (mem-read 8 at) #x7F) (mem-read 8 at))))
        (declare (type u32 c0))
        (cond ((= n 0) (setq rc 0))
              ((> c0 (get8 0)) (setq rc 1))
              ((< c0 (get8 0)) (setq rc 2))
              (t (setq rc (compare (+ at 1) 1 (- n 1))))))
      (if (and (= rc 0) (= n 5) (= (logand code #x7F) #x31)) (flag-set u +f-ideq+) (flag-clear u +f-ideq+))
      (matched code rc))))

(defun op-search-ha (u code count)
  "Search Home Address Equal, 39h and B9h: the track's CCHH"
  (declare (type u32 u code count))
  (block op
    (try (chaining u))
    (when (in-domain u) (return-from op (reject u 2)))
    (when (logbitp 7 code) (try (mt-advance u)))
    (try (seek u (uf cyl u) (uf head u)))
    (let* ((n (min count 4)) (rc (compare (tb u 1) 0 n)))
      (declare (type u32 n rc))
      (take count 4)
      (if (and (= rc 0) (= n 4)) (flag-set u +f-haeq+) (flag-clear u +f-haeq+))
      (if (= rc 0) (logior +ok+ +st-sm+) +ok+))))

(defun op-write-data (u code count)
  "Write Data (05h) and Write Key and Data (0Dh): the record a Search ID Equal (or, for Write Data, a Search Key
   Equal) found"
  (declare (type u32 u code count))
  (block op
    (when (>= (uf cyl u) (uf cyls u)) (return-from op (reject u 2)))
    (when (and (not (in-domain u)) (not (flag u +f-ideq+)) (or (= code #x0D) (not (flag u +f-kyeq+))))
      (return-from op (reject u 2)))
    (when (= (logand (uf fmask u) +fm-wrctl+) +fm-inhwrt+) (return-from op (reject u 2)))
    (when (in-domain u) (return-from op (reject u 2)))   ; a Read IPL's domain reads only
    (when (= (uf dl u) 0) (return-from op (logior +ok+ +st-ux+)))
    (if (= code #x05)
        (progn (take count (uf dl u)) (try (write-data u (min count (uf dl u)))))
        (let ((n (+ (uf kl u) (uf dl u))))
          (declare (type u32 n))
          (take count n)
          (try (write-kd u (min count n)))))
    +ok+))

(defun op-erase (u count)
  "Erase, 11h: the end of the track after the record found or written, if the record given would fit"
  (declare (type u32 u count))
  (block op
    (when (>= (uf cyl u) (uf cyls u)) (return-from op (reject u 2)))
    (when (and (not (in-domain u)) (not (flag u +f-ideq+)) (not (flag u +f-kyeq+)) (not (flag u +f-wckd+)))
      (return-from op (reject u 2)))
    (let ((w (logand (uf fmask u) +fm-wrctl+)))
      (declare (type u32 w))
      (when (and (/= w +fm-allwrt+) (/= w 0)) (return-from op (reject u 2))))
    (when (in-domain u) (return-from op (reject u 2)))
    (try (erase u count))
    +ok+))

(defun op-write-ckd (u code count)
  "Write R0 (15h), after a Search HA Equal or a Write HA, or Write Count Key and Data (1Dh), after a Search ID or Key
   Equal, a Write R0 or another Write CKD"
  (declare (type u32 u code count))
  (block op
    (when (>= (uf cyl u) (uf cyls u)) (return-from op (reject u 2)))
    (if (= code #x15)
        (progn
          (when (and (not (in-domain u)) (not (flag u +f-haeq+)) (not (flag u +f-wrha+))) (return-from op (reject u 2)))
          (when (/= (logand (uf fmask u) +fm-wrctl+) +fm-allwrt+) (return-from op (reject u 2))))
        (let ((w (logand (uf fmask u) +fm-wrctl+)))
          (declare (type u32 w))
          (when (and (not (in-domain u)) (not (flag u +f-ideq+)) (not (flag u +f-kyeq+)) (not (flag u +f-wckd+)))
            (return-from op (reject u 2)))
          (when (and (/= w +fm-allwrt+) (/= w 0)) (return-from op (reject u 2)))))
    (when (in-domain u) (return-from op (reject u 2)))
    (try (write-ckd u count))
    (take count (+ 8 (uf kl u) (uf dl u)))
    (if (in-domain u) (flag-clear u +f-wckd+) (flag-set u +f-wckd+))
    +ok+))

(defun op-write-ha (u count)
  "Write Home Address, 19h: the home address of the track is not written (a 5-byte one, Hercules' track header,
   has nothing of the program's to keep: its flag byte is always 0); the bytes it takes"
  (declare (type u32 u count))
  (block op
    (try (chaining u))
    (when (in-domain u) (return-from op (reject u 2)))
    (when (/= (logand (uf fmask u) +fm-wrctl+) +fm-allwrt+) (return-from op (check1 u +s1-fp+)))
    (try (seek u (uf cyl u) (uf head u)))
    (flag-set u +f-wrha+)
    (take count (case (devt u) (#x3340 7) (#x3350 11) (t 5)))
    +ok+))

(defun sense-out (u count)
  "the sense bytes of unit U's control unit to *CKD-BUF*, cleared after (a unit check's, or none's)"
  (declare (type u32 u count))
  (let ((n (aref *cu-sense* (cu-of u))))
    (declare (type u32 n))
    (when (and (= (sense-get u 0) 0) (= (sense-get u 1) 0)) (build-sense u 0 0 0 0 0))
    (take count n)
    (setf (uf avail u) n)
    (dotimes (i n) (put8 i (sense-get u i)))
    (dotimes (i 32) (sense-put u i 0)))
  +ok+)

(defun op-reserve (u code count chained)
  "Device Reserve (B4h), Unconditional Reserve (14h, where the device has it) and Device Release (94h): one drive
   and one system here, so each is the Sense it also is"
  (declare (type u32 u code count chained))
  (cond ((and (= code #x14) (not (or (= (devt u) #x3375) (= (devt u) #x3380) (= (devt u) #x3390)))) (reject u 1))
        ((and (/= code #x94) (or (in-domain u) (= chained 1))) (reject u 2))
        ((and (= code #x94) (or (in-domain u) (flag u +f-xtdef+) (flag u +f-setfm+)
                                (and (flag u +f-rdipl+) (= (devt u) #x3390))))
         (reject u 2))
        (t (sense-out u count))))

(defun op-sense-id (u count)
  "Sense ID, E4h"
  (declare (type u32 u count))
  (let ((n (devid-bytes (uf row u))))
    (declare (type u32 n))
    (cond ((= n 0) (reject u 1))
          ((in-domain u) (reject u 2))
          (t (take count n) (setf (uf avail u) n)
             (dotimes (i n) (put8 i (devid-byte (uf row u) i)))
             +ok+))))

(defun op-rdc (u count)
  "Read Device Characteristics, 64h: a 3380's or a 3390's 64 bytes"
  (declare (type u32 u count))
  (cond ((in-domain u) (reject u 2))
        ((not (or (= (devt u) #x3380) (= (devt u) #x3390))) (reject u 1))
        (t (take count 64) (setf (uf avail u) 64) (rdc-fill (uf row u) (uf cyls u) 0) +ok+)))

(defun op-buffered-log (u count chained)
  "Read and Reset Buffered Log, A4h: first in its program or after a Read Device Characteristics; 32 bytes, no
   errors logged"
  (declare (type u32 u count chained))
  (if (or (in-domain u) (and (= chained 1) (/= (uf prev u) #x64)))
      (reject u 2)
      (progn (take count 32) (setf (uf avail u) 32) (buf-fill 0 32 0) +ok+)))

(defun refuse (u bit)
  "a command not described, said once by its reason BIT: command reject"
  (declare (type u32 u bit))
  (cond
    ((= bit +rf-eckd+) (dev-refuse *ckd* +rf-eckd+ "ckd: the ECKD commands (Define Extent, Locate Record, Prefix, Read"
                             " Track, Write CKD Next Track, Write Update) are not described: command reject"))
    ((= bit +rf-overflow+) (dev-refuse *ckd* +rf-overflow+ "ckd: Write Special CKD (a track overflow record) is not"
                                 " described: command reject"))
    ((= bit +rf-space+) (dev-refuse *ckd* +rf-space+ "ckd: Space Count (0Fh) is not described (no source of its facts):"
                              " command reject"))
    ((= bit +rf-diag+) (dev-refuse *ckd* +rf-diag+ "ckd: the diagnostic commands (0Ah, F3h) are not described: command"
                             " reject"))
    (t (dev-refuse *ckd* +rf-subsys+ "ckd: the subsystem and path group commands (27h, 34h, 3Eh, 44h, 4Eh, 54h,"
                   " 5Bh, 87h, AFh, F7h, FAh) are not described: command reject")))
  (reject u 1))

(defun op (u code count chained)
  "the command CODE on unit U -> its unit status"
  (declare (type u32 u code count chained))
  (case code
    (#x02 (op-read-ipl u count))
    (#x03 (if (and (in-domain u) (/= (uf prev u) #x02)) (reject u 2) +ok+))
    (#x04 (if (in-domain u) (reject u 2) (sense-out u count)))
    ((#x05 #x0D) (op-write-data u code count))
    ((#x06 #x86) (op-read-data u code count))
    ((#x07 #x0B #x1B) (op-seek u code count))
    ((#x0E #x8E) (op-read-kd u code count))
    (#x11 (op-erase u count))
    ((#x12 #x92) (op-read-count u code count))
    (#x13 (op-recalibrate u))
    ((#x14 #x94 #xB4) (op-reserve u code count chained))
    ((#x15 #x1D) (op-write-ckd u code count))
    ((#x16 #x96) (op-read-ckd u code count 1))
    (#x17 (op-restore u))
    (#x19 (op-write-ha u count))
    ((#x1A #x9A) (op-read-ha u code count))
    ((#x1E #x9E) (op-read-ckd u code count 0))
    (#x1F (op-set-file-mask u count))
    ((#x22 #x23) (op-sector u code count))
    ((#x29 #xA9 #x49 #xC9 #x69 #xE9) (op-search-key u code count))
    ((#x31 #xB1 #x51 #xD1 #x71 #xF1) (op-search-id u code count))
    ((#x39 #xB9) (op-search-ha u code count))
    (#x5E (op-read-multiple u count))
    (#x64 (op-rdc u count))
    (#xA4 (op-buffered-log u count chained))
    (#xE4 (op-sense-id u count))
    ((#x47 #x4B #x63 #xE7 #xDE #x9D #x85 #x8D #xA5 #xB5 #xA6 #xB6) (refuse u +rf-eckd+))
    (#x01 (refuse u +rf-overflow+))
    (#x0F (refuse u +rf-space+))
    ((#x0A #xF3) (refuse u +rf-diag+))
    ((#x27 #x34 #x3E #x44 #x4E #x54 #x5B #x87 #xAF #xF7 #xFA) (refuse u +rf-subsys+))
    (t (reject u 1))))                                   ; not a command of a DASD

(defun xmark-kept-p (code)
  "the index marker stays over command CODE: a search, a Read Count (12h) or a Read Sector"
  (declare (type u32 code))
  (cond ((= (logand code 15) 4) nil)                                  ; sense
        ((= (logand code 3) 3) nil)                                   ; control
        ((= (logand code 3) 1) (search-code-p code))                  ; write
        ((= (logand code 3) 2) (or (= code #x12) (= (logand code #x7F) #x22))) ; read
        (t t)))

(defun ckd-ccw (u code count chained)
  "the channel command CODE of COUNT bytes on unit U, CHAINED 1 when command-chained from the previous command of its
   channel program (0: its first) -> bits 0-7 the unit status (80h attention, 40h status modifier, 20h control unit
   end, 10h busy, 08h channel end, 04h device end, 02h unit check, 01h unit exception), bits 8-23 the residual count,
   bit 25 a one for an immediate command (NOP, channel end at initiation: [S370POP] 13-55, [HYPERION] channel.c)
   and for one that is rejected at its start.
   The data is in *CKD-BUF*: the channel's COUNT bytes for a write, the device's (CKD-AVAIL) for a read or sense"
  (declare (type u32 u code count chained))
  (setq *res* 0 *took* 0)
  (if (not (ckd-present-p u))
      (if (< u +ckd-units+)
          (progn (build-sense u +s0-ir+ 0 0 0 0)             ; no image: intervention required, at the start
                 (logior +check+ (ash (min count #xFFFF) 8) #x2000000))
          +check+)
      (let ((st 0) (c (logand code #xFF)) (n (min count #xFFFF)))
        (declare (type u32 st c n))
        (setf (uf avail u) 0)
        (when (= chained 0) (chain-reset u))
        (unless (xmark-kept-p c) (flag-clear u +f-xmark+))
        (setq st (op u c n chained))
        ;; the flags a write needs hold only over the commands that keep them
        (unless (or (= (logand c #x7F) #x39) (= (logand c #x7F) #x19)) (flag-clear u +f-haeq+))
        (let ((c7 (logand c #x7F)))
          (declare (type u32 c7))
          (unless (or (= c7 #x31) (= c7 #x0E) (= c7 #x0D) (= c7 #x06) (= c7 #x05)) (flag-clear u +f-ideq+))
          (unless (or (= c7 #x29) (= c7 #x06) (= c7 #x05)) (flag-clear u +f-kyeq+)))
        (unless (or (= c #x15) (= c #x1D)) (flag-clear u +f-wckd+))
        (when (in-domain u) (setf (uf lcount u) (- (uf lcount u) 1)))
        (setf (uf prev u) c)
        (flush u)
        ;; a unit check before the command gave or took data: nothing moved, the whole count is left. A command
        ;; reject (sense byte 0 bit 80h) is one at the command's start: it leaves the count too ([S370POP] 13-77,
        ;; "Termination on command chaining by ... unit check: the original count"), and the channel takes it as it
        ;; takes an immediate command (13-29, 6; 13-70: no incorrect length)
        (let* ((check (/= (logand st 2) 0)) (rejected (and check (/= (logand (sense-get u 0) #x80) 0))))
          (when (and check (or rejected (= *took* 0))) (setq *res* n))
          (logior st (ash (min *res* #xFFFF) 8)
                  (if (or rejected (and (= c #x03) (not check))) #x2000000 0))))))
