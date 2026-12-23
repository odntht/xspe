;;;; ckd.lisp - tests of the CKD DASD: Hercules images read, and the channel commands MVS 3.8 issues on them.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The test makes its own images (no byte of any other image is in it):
;;;;  - ckd-t.cckd, a compressed 3350 (CKD_C370) of 2 cylinders of 30 heads: track 0 stored as it is (R0, R1 with a
;;;;    key of 4 and data of 24, R2 with data of 16), track 1 in a zlib stream of one stored block (R0, R1 and R2 with
;;;;    keys of 8), track 2 a null track of format 1 (no records), the others null tracks of format 0 (R1 of no data);
;;;;  - ckd-p.ckd, a 2314 (CKD_P370) of 1 cylinder of 2 tracks, its tracks as they are;
;;;;  - ckd-z.cckd, a compressed 3390 of 1114 cylinders whose tracks are all null;
;;;;  - ckd-t.cckd again, one track of 128 bytes whose table names a null track of format 2, 49277 bytes.
;;;; Each channel program is CKD-START, then CKD-CCW for each command, the first not chained. The status words below
;;;; are the residual count (bits 8-23), 2000000h for a command that ends at its start (a no-operation, a rejected one)
;;;; and the unit status (0Ch channel end and device end, 4Ch with status modifier, 0Eh with unit check, 0Dh with unit
;;;; exception).

(in-package :dev.storage.ckd)

(declaim (type u32 *fails* *img* *nt* *np* *nz*))
(defparameter *fails* 0)
(defparameter *img* 0)    ; 16 KiB flat: an image as it is made
(defparameter *nt* 0)     ; "ckd-t.cckd"
(defparameter *np* 0)     ; "ckd-p.ckd"
(defparameter *nz* 0)     ; "ckd-z.cckd"

(defun chk (what got want)
  (declare (type u64 got want))
  (host-write-string (if (= got want) "ok " "FAIL ")) (host-write-string what) (host-write-string ": ")
  (host-write-hex got 2)
  (unless (= got want)
    (host-write-string " want ") (host-write-hex want 2)
    (setq *fails* (+ *fails* 1)))
  (host-newline))

(defun bytes (at n)
  "the N bytes of *CKD-BUF* from AT, the first the most significant"
  (declare (type u32 at n))
  (let ((v 0))
    (declare (type u64 v))
    (dotimes (i n) (setq v (logior (ash v 8) (get8 (+ at i)))))
    v))

(defun sense8 (u)
  "Sense on unit U in a program of its own -> its first 8 bytes; *CKD-BUF* holds all of them"
  (declare (type u32 u))
  (ckd-start u)
  (ckd-ccw u #x04 32 0)
  (bytes 0 8))

;;; ---- making the images ----------------------------------------------------------------------------

(defun p8 (at v) (declare (type u32 at v)) (mem-write 8 (+ *img* at) (logand v #xFF)) nil)
(defun p16l (at v) (declare (type u32 at v)) (p8 at v) (p8 (+ at 1) (ash v -8)))
(defun p32l (at v) (declare (type u32 at v)) (p16l at (logand v #xFFFF)) (p16l (+ at 2) (ash v -16)))
(defun p16b (at v) (declare (type u32 at v)) (p8 at (ash v -8)) (p8 (+ at 1) v))

(defun rec (at cyl head r kl dl kb db)
  "a record at AT: its count (CCHHR, key length, data length), KL bytes KB, DL bytes DB -> the byte after it"
  (declare (type u32 at cyl head r kl dl kb db))
  (p16b at cyl) (p16b (+ at 2) head) (p8 (+ at 4) r) (p8 (+ at 5) kl) (p16b (+ at 6) dl)
  (dotimes (i kl) (p8 (+ at 8 i) kb))
  (dotimes (i dl) (p8 (+ at 8 kl i) db))
  (+ at 8 kl dl))

(defun eot (at) "the end of the track at AT -> the byte after it" (declare (type u32 at))
  (dotimes (i 8) (p8 (+ at i) #xFF))
  (+ at 8))

(defun header (kind heads trksz devt)
  "the first 512 bytes: CKD_P370 (KIND 0) or CKD_C370 (1), the heads, the track size, the device type byte"
  (declare (type u32 kind heads trksz devt))
  (dotimes (i 16384) (p8 i 0))
  (put-literal *img* "CKD_")
  (p8 4 (if (= kind 0) 80 67)) (p8 5 51) (p8 6 55) (p8 7 48)
  (p32l 8 heads) (p32l 12 trksz) (p8 16 devt)
  nil)

(defun save (p n size)
  (declare (type u32 p n size))
  (let ((h (host-file-create p n)))
    (declare (type (signed-byte 32) h))
    (host-file-write (wrap 32 h) 0 *img* size)
    (host-file-close (wrap 32 h))))

(defun make-t ()
  "ckd-t.cckd: tracks 0 (at 3076, 89 bytes) and 1 (at 3165, 144 bytes), the L2 table at 1028"
  (header 1 30 19456 #x50)
  (p8 512 0) (p8 513 3) (p8 514 1)                       ; the version
  (p32l 516 1) (p32l 520 256) (p32l 552 2) (p8 556 0) (p8 557 1)
  (p32l 1024 1028)
  (p32l 1028 3076) (p16l 1032 89) (p16l 1034 89)         ; track 0
  (p32l 1036 3165) (p16l 1040 144) (p16l 1042 144)       ; track 1
  (p32l 1044 0) (p16l 1048 1)                            ; track 2: null, format 1
  ;; track 0: its header (as it is, cylinder 0 head 0), R0, R1, R2
  (let ((at 3081))
    (declare (type u32 at))
    (setq at (rec at 0 0 0 0 8 0 0))
    (setq at (rec at 0 0 1 4 24 #x4B #x10))
    (dotimes (i 24) (p8 (+ (- at 24) i) (+ #x10 i)))     ; R1's data 10h, 11h ... 27h
    (setq at (rec at 0 0 2 0 16 0 #x52))
    (eot at))
  ;; track 1: its header (zlib, cylinder 0 head 1), the stream's header, one stored block of 128 bytes, Adler-32
  (p8 3165 1) (p16b 3168 1)
  (p8 3170 #x78) (p8 3171 #x01) (p8 3172 1) (p16l 3173 128) (p16l 3175 #xFF7F)
  (let ((at 3177))
    (declare (type u32 at))
    (setq at (rec at 0 1 0 0 8 0 0))
    (setq at (rec at 0 1 1 8 32 #x41 #x31))
    (setq at (rec at 0 1 2 8 40 #x42 #x32))
    (eot at))
  (let ((a (adler32 (+ *img* 3177) 128)))
    (declare (type u32 a))
    (p16b 3305 (ash a -16)) (p16b 3307 (logand a #xFFFF)))
  (save *nt* 10 3309))

(defun make-p ()
  "ckd-p.ckd: a 2314 of 2 tracks of 7680 bytes after the header"
  (header 0 2 7680 #x14)
  (let ((at 517))
    (declare (type u32 at))
    (setq at (rec at 0 0 0 0 8 0 0))
    (setq at (rec at 0 0 1 0 16 0 #x77))
    (eot at))
  (p16b 8195 1)
  (eot (rec 8197 0 1 0 0 8 0 0))
  (save *np* 9 15872))

(defun make-z ()
  "ckd-z.cckd: a 3390 of 1114 cylinders, its 66 L1 entries 0 (every track null, format 0)"
  (header 1 15 56832 #x90)
  (p32l 516 66) (p32l 520 256) (p32l 552 1114) (p8 557 1)
  (save *nz* 10 1288))

(defun small-case ()
  "an entry's null format is the file's: a track that does not hold it is one the file does not give, and nothing
   is written past it"
  (header 1 1 128 #x50)
  (p8 513 3) (p8 514 1) (p32l 516 1) (p32l 520 256) (p32l 552 1) (p8 556 0)
  (p32l 1024 1028)
  (p32l 1028 0) (p16l 1032 2)
  (save *nt* 10 3076)
  (let* ((h (host-file-open *nt* 10)) (k (cckd-open h)) (ea (stage-alloc 65536)) (past 0))
    (declare (type (signed-byte 32) h k) (type u32 ea past))
    (dotimes (i 65536) (mem-write 8 (+ ea i) #xA5))
    (chk "small track: not given" (cckd-read-track (wrap 32 k) h 0 ea) 0)
    (dotimes (i (- 65536 128)) (unless (= (mem-read 8 (+ ea 128 i)) #xA5) (setq past (+ past 1))))
    (chk "small track: bytes written past it" past 0)
    (host-file-close (wrap 32 h)))
  nil)

(defun clean ()
  (host-file-remove *nt* 10) (host-file-remove *np* 9) (host-file-remove *nz* 10))

;;; ---- the tests ------------------------------------------------------------------------------------

(defun seek-to (u head chained)
  "Seek to cylinder 0 and HEAD"
  (declare (type u32 u head chained))
  (buf-fill 0 6 0) (put8 5 head)
  (ckd-ccw u #x07 6 chained))

(defun id (code cyl head r)
  "the 5 bytes CCHHR in *CKD-BUF* for a Search ID, CODE on unit 0, chained"
  (declare (type u32 code cyl head r))
  (put16 0 cyl) (put16 2 head) (put8 4 r)
  (ckd-ccw 0 code 5 1))

(defun lib-cases ()
  (chk "3350: type" (ckd-devtype 0) #x3350)
  (chk "3350: cylinders" (ckd-cyls 0) 2)
  (chk "3350: heads" (ckd-heads 0) 30)
  (let ((ea (stage-alloc 19456)) (m (med 0)))
    (declare (type u32 ea))
    (chk "track 1 (zlib) read" (blk-read m 1 ea) 1)
    (chk "track 1: R0's count" (mem-read 32 (+ ea 5) :be) #x00000001)
    (chk "track 1: R1's key" (mem-read 8 (+ ea 29)) #x41)
    (chk "track 1: R2's last data byte" (mem-read 8 (+ ea (+ 5 16 48 55))) #x32)
    (blk-read m 2 ea)
    (chk "track 2 (null, format 1): the end after R0" (mem-read 32 (+ ea 21) :be) #xFFFFFFFF)
    (blk-read m 3 ea)
    (chk "track 3 (null, format 0): R1's CCHHR" (mem-read 64 (+ ea 21) :be) #x0000000301000000))
  nil)

(defun read-cases ()
  ;; Sense ID: a 3350 on a 3830
  (ckd-start 0)
  (chk "Sense ID" (ckd-ccw 0 #xE4 7 0) #x0C)
  (chk "Sense ID's bytes" (bytes 0 7) #xFF383002335000)
  ;; Read IPL: R1 of track 0
  (ckd-start 0)
  (chk "Read IPL" (ckd-ccw 0 #x02 24 0) #x0C)
  (chk "Read IPL's data" (bytes 0 8) #x1011121314151617)
  ;; Seek, then Search ID Equal and a TIC back to it until it matches, then Read Data
  (ckd-start 0)
  (chk "Seek to head 1" (seek-to 0 1 0) #x0C)
  (chk "Search ID R2: R0" (id #x31 0 1 2) #x0C)
  (chk "Search ID R2: R1" (id #x31 0 1 2) #x0C)
  (chk "Search ID R2: R2" (id #x31 0 1 2) #x4C)
  (chk "Read Data of R2" (ckd-ccw 0 #x06 40 1) #x0C)
  (chk "R2's data" (logior (ash (get8 0) 8) (get8 39)) #x3232)
  (chk "R2's bytes given" (ckd-avail 0) 40)
  ;; a record not on the track: no record found the second time the index passes
  (ckd-start 0)
  (seek-to 0 0 0)
  (dotimes (i 6) (id #x31 0 0 9))
  (chk "Search ID R9: the 7th" (id #x31 0 0 9) #x50E)                 ; no record found: the 5 bytes left
  (chk "Sense: no record found" (sense8 0) #x0008000080000000)
  ;; Read Count passes R0
  (ckd-start 0)
  (seek-to 0 1 0)
  (chk "Read Count" (ckd-ccw 0 #x12 8 1) #x0C)
  (chk "Read Count's count" (bytes 0 8) #x0000000101080020)
  ;; a multitrack search at the last head: end of cylinder
  (ckd-start 0)
  (seek-to 0 29 0)
  (id #xB1 0 29 9) (id #xB1 0 29 9)
  (chk "MT Search ID at head 29: the end" (id #xB1 0 29 9) #x50E)
  (chk "Sense: end of cylinder, head 29" (sense8 0) #x0020000080001D00)
  ;; a multitrack search from track 2 to track 3, then the data of its R1, of no bytes
  (ckd-start 0)
  (seek-to 0 2 0)
  (chk "MT Search ID R1 of track 3: R0 of 2" (id #xB1 0 3 1) #x0C)
  (chk "MT Search ID R1 of track 3: R0 of 3" (id #xB1 0 3 1) #x0C)
  (chk "MT Search ID R1 of track 3: R1" (id #xB1 0 3 1) #x4C)
  (chk "Read Data of an R1 of no data" (ckd-ccw 0 #x06 0 1) #x0D)
  ;; Read Home Address
  (ckd-start 0)
  (seek-to 0 1 0)
  (chk "Read HA" (ckd-ccw 0 #x1A 5 1) #x0C)
  (chk "Read HA's bytes" (bytes 0 5) #x0000000001)
  nil)

(defun search-r (r)
  "a program on unit 0: Seek to track 0, Search ID R from R0 until it matches"
  (declare (type u32 r))
  (ckd-start 0)
  (seek-to 0 0 0)
  (dotimes (i r) (id #x31 0 0 r))
  (id #x31 0 0 r))

(defun write-cases ()
  ;; no overlay: write inhibited
  (search-r 1)
  (buf-fill 0 24 #xA5)
  (chk "Write Data, no overlay" (ckd-ccw 0 #x05 24 1) #x0E)
  (chk "Sense: equipment check, write inhibited" (sense8 0) #x1002000080000010)
  ;; a write before its search: command reject
  (ckd-start 0)
  (seek-to 0 0 0)
  (chk "Write Data before a search" (ckd-ccw 0 #x05 24 1) #x200180E)
  (chk "Sense: command reject, the sequence" (sense8 0) #x8000000080000002)
  ;; with an overlay: written, and read again from the medium
  (ckd-set-overlay 0 #x1000000000)
  (chk "Search ID R1" (search-r 1) #x4C)
  (buf-fill 0 24 #xA5)
  (chk "Write Data" (ckd-ccw 0 #x05 24 1) #x0C)
  (ckd-forget)
  (search-r 1)
  (buf-fill 0 64 0)
  (chk "Read Data of R1, written" (ckd-ccw 0 #x06 24 1) #x0C)
  (chk "R1's data, written" (logior (ash (get8 0) 8) (get8 23)) #xA5A5)
  (chk "Read Data of R2, after it" (ckd-ccw 0 #x06 16 1) #x0C)
  (chk "R2's data, as it was" (get8 0) #x52)
  ;; a file mask that inhibits writes
  (ckd-start 0)
  (put8 0 #x40)
  (chk "Set File Mask 40h" (ckd-ccw 0 #x1F 1 0) #x0C)
  (chk "Seek" (seek-to 0 0 1) #x0C)
  (dotimes (i 2) (id #x31 0 0 2))
  (chk "Search ID R2" (id #x31 0 0 2) #x4C)
  (chk "Write CKD, writes inhibited: a command reject" (ckd-ccw 0 #x1D 24 1) #x200180E)
  ;; Write CKD of R3 after R2, then the records of the track
  (search-r 2)
  (buf-fill 0 24 #x33)
  (put16 0 0) (put16 2 0) (put8 4 3) (put8 5 0) (put16 6 16)
  (chk "Write CKD R3" (ckd-ccw 0 #x1D 24 1) #x0C)
  (ckd-start 0)
  (seek-to 0 0 0)
  (chk "Read Multiple CKD" (ckd-ccw 0 #x5E 200 1) #x740C)
  (chk "its bytes" (ckd-avail 0) 84)
  (chk "R3's count" (bytes 60 8) #x0000000003000010)
  (chk "R3's data" (get8 83) #x33)
  nil)

(defun other-cases ()
  (ckd-start 0)
  (chk "Recalibrate" (ckd-ccw 0 #x13 0 0) #x0C)
  (chk "No-operation: immediate" (ckd-ccw 0 #x03 0 1) #x200000C)
  (chk "Space Count: refused" (ckd-ccw 0 #x0F 5 1) #x200050E)
  (chk "Read Device Characteristics of a 3350" (ckd-ccw 0 #x64 64 0) #x200400E)
  (ckd-start 0)
  (chk "Device Reserve" (ckd-ccw 0 #xB4 24 0) #x0C)
  (chk "no disk" (ckd-ccw 5 #x04 24 0) #x200180E)
  (chk "no disk: intervention required" (ckd-sense-byte 5 0) #x40)
  ;; the 2314
  (chk "2314: attached" (ckd-attach 2 *np* 9) 1)
  (chk "2314: type" (ckd-devtype 2) #x2314)
  (chk "2314: cylinders" (ckd-cyls 2) 1)
  (ckd-start 2)
  (chk "2314: Sense ID" (ckd-ccw 2 #xE4 7 0) #x200070E)
  (ckd-start 2)
  (chk "2314: Sense" (ckd-ccw 2 #x04 6 0) #x0C)
  (chk "2314: its 6 bytes" (bytes 0 6) #x800000400000)
  (ckd-start 2)
  (chk "2314: Read R0" (ckd-ccw 2 #x16 16 0) #x0C)
  (chk "2314: R0's count" (bytes 0 8) #x0000000000000008)
  (chk "2314: Read Count" (ckd-ccw 2 #x12 8 1) #x0C)
  (chk "2314: R1's count" (bytes 0 8) #x0000000001000010)
  ;; the 3390
  (chk "3390: attached" (ckd-attach 3 *nz* 10) 1)
  (ckd-start 3)
  (chk "3390: Read Device Characteristics" (ckd-ccw 3 #x64 64 0) #x0C)
  (chk "3390: RDC 0-5" (bytes 0 6) #x2107E8339002)
  (chk "3390: RDC primary cylinders" (bytes 12 2) #x0459)
  (ckd-start 3)
  (chk "3390: Sense ID" (ckd-ccw 3 #xE4 24 0) #x0C)
  (chk "3390: Sense ID 0-7" (bytes 0 8) #xFF2107E833900200)
  (chk "3390: Sense ID 8-15" (bytes 8 8) #x40FA010041270004)
  (chk "3390: Sense ID 16-23" (bytes 16 8) #x423E01A0433E0008)
  (ckd-start 3)
  (chk "3390: Read Data with no seek" (ckd-ccw 3 #x06 8 0) #x200080E)
  (chk "3390: command reject, format 2" (ckd-sense-byte 3 7) #x22)
  (ckd-start 3)
  (chk "3390: Recalibrate" (ckd-ccw 3 #x13 0 0) #x200000E)
  nil)

(define-entry main "main" ()
  (host-wmem-reserve 40)
  (setq *img* (stage-alloc 16384) *nt* (stage-alloc 16) *np* (stage-alloc 16) *nz* (stage-alloc 16))
  (put-literal *nt* "ckd-t.cckd") (put-literal *np* "ckd-p.ckd") (put-literal *nz* "ckd-z.cckd")
  (clean)
  (make-t) (make-p) (make-z)
  (chk "3350: attached" (ckd-attach 0 *nt* 10) 1)
  (lib-cases)
  (read-cases)
  (write-cases)
  (other-cases)
  (small-case)
  (clean)
  (host-write-string "failures: ") (host-write-udec *fails*) (host-newline))

#-ctil (main)
