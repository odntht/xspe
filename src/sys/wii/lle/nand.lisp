;;;; nand.lisp - the flash behind the controller (--nand FILE) and the console's one-time memory (--otp FILE).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; FILE is the flash as it is stored, 40000h pages of 2048 bytes and their 64 spare ones: 21000000h bytes, as --make-nand
;;;; writes it (sffs.lisp) or a dump of the user's own console. A dump may have 400h bytes more at its end, that console's
;;;; keys: the one-time memory at 100h and the serial memory at 200h of them ([WIIQT] keysbin.cpp), which are used then.
;;;;
;;;; What the machine writes goes to FILE.xov and not to FILE, or into it with --nand-rw: it is the shared block medium
;;;; (src/dev/storage/blk), in blocks of a page.

(in-package :sys.gc)

(defconstant +nand-pages+ #x40000)
(defconstant +nand-bytes+ #x21000000)
(defconstant +nand-keys+ #x400)

(declaim (type dev.storage.blk:blk *nand*) (type u32 *nand-row*))
(defparameter *nand* (dev.storage.blk:make-blk))
(defparameter *nand-row* 0)             ; room for a page and its spare bytes
(define-run-variables *nand-row*)
(declaim (type (simple-array u64 (200)) *nand-disks*))
(defparameter *nand-disks* (make-array 200 :element-type 'u64 :initial-element 0)) ; the medium's *BLK-DISKS*, for the state

(defun gc-media-note ()
  "DI.LISP's: which flash the state is made with"
  (dev.storage.blk:blk-state-note)
  (dotimes (i 200) (setf (aref *nand-disks* i) (aref dev.storage.blk:*blk-disks* i)))
  nil)
(defun gc-media-forget ()
  (dotimes (i 200) (setf (aref *nand-disks* i) 0))
  nil)
(defun gc-media-check (r)
  "DI.LISP's: a state made with another flash is refused, said"
  (declare (type s32 r))
  (dotimes (i 200) (setf (aref dev.storage.blk:*blk-disks* i) (aref *nand-disks* i)))
  (dev.storage.blk:blk-state-check r))

(defun otp-set (ea)
  "the one-time memory := the 128 bytes at EA"
  (declare (type u32 ea))
  (dotimes (i 32) (setf (aref *hw-otp* i) (mem-read 32 (+ ea (* 4 i)))))
  nil)

(defun otp-load (path len)
  "the one-time memory from the file of the LEN bytes at PATH: its 128 bytes, or the 1024 of a flash dump's keys -> 0, or
   -1 with the reason said"
  (declare (type u32 path len))
  (let* ((b (stage-alloc +nand-keys+)) (n (title-read-file path len b +nand-keys+)))
    (declare (type u32 b n))
    (cond ((= n 128) (otp-set b) 0)
          ((= n +nand-keys+) (otp-set (+ b #x100)) 0)
          (t (say 0 "wii: --otp " (text path len) ": not there, or not of 128 or 1024 bytes") -1))))

(defun nand-open (path len rw)
  "the flash := the file of the LEN bytes at PATH, written in place where RW is 1 -> 0, or -1 with the reason said"
  (declare (type u32 path len rw))
  (let* ((h (host-file-open path len)) (size (if (< h 0) -1 (host-file-size (wrap 32 h)))) (keys (stage-alloc +nand-keys+)))
    (declare (type s32 h) (type s64 size) (type u32 keys))
    (when (= size (+ +nand-bytes+ +nand-keys+))
      (host-file-read (wrap 32 h) +nand-bytes+ keys +nand-keys+)
      (otp-set (+ keys #x100)))
    (when (>= h 0) (host-file-close (wrap 32 h)))
    (cond ((< size 0) (say 0 "wii: --nand " (text path len) " could not be opened") -1)
          ((and (>= size 0) (< size +nand-bytes+))
           (say 0 "wii: --nand " (text path len) " is incomplete: it has " (dec size) " bytes of " (udec +nand-bytes+)
                ". If a --make-nand that was stopped left it, it may be deleted and made again")
           -1)
          ((and (/= size +nand-bytes+) (/= size (+ +nand-bytes+ +nand-keys+)))
           (say 0 "wii: --nand " (text path len) " has " (dec size) " bytes: a flash with its spare bytes has " (udec +nand-bytes+)
                ", or " (udec +nand-keys+) " more with its keys")
           -1)
          ((= (dev.storage.blk:blk-open *nand* path len +flash-row+) 0)
           (say 0 "wii: --nand " (text path len) " could not be read")
           -1)
          (t (host-wmem-reserve 39)     ; the overlay's blocks from 2^38, and its map, which is looked at even without one
             (dev.storage.blk:blk-set-overlay *nand* (ash 1 38))
             (dev.storage.blk:blk-disk-store *nand* 0 path len rw)
             (setq *nand-row* (stage-alloc +flash-row+))
             0))))

(defun flash-medium (what page)
  "FLASH.LISP's: the page register from PAGE (WHAT 0), into it (1), or its block erased (2), of --nand's file -> 1; 0: none"
  (declare (type u8 what) (type u32 page))
  (if (not (dev.storage.blk:blk-present-p *nand*))
      0
      (let ((n (logand page (- +nand-pages+ 1))) (row *nand-row*))
        (declare (type u32 n row))
        (case what
          (0 (dev.storage.blk:blk-read *nand* n row)
             (dotimes (i +flash-row+) (setf (aref *flash-row* i) (mem-read 8 (+ row i)))))
          (1 (dev.storage.blk:blk-read *nand* n row)
             (dotimes (i +flash-row+) (mem-write 8 (+ row i) (logand (mem-read 8 (+ row i)) (aref *flash-row* i))))
             (dev.storage.blk:blk-write *nand* n row))
          (t (dotimes (i +flash-row+) (mem-write 8 (+ row i) #xFF))
             (dotimes (k 64) (dev.storage.blk:blk-write *nand* (+ (logandc2 n 63) k) row))))
        1)))

(defun wii-files-load (titles titles-n nand nand-n nand-rw otp otp-n make make-n)
  "TITLE.LISP's, with the flash: --otp's keys, --make-nand's image from the titles, and the flash the run has"
  (declare (type u32 titles titles-n nand nand-n nand-rw otp otp-n make make-n))
  (cond ((/= (titles-take titles titles-n) 0) -1)
        ((and (/= make-n 0) (/= nand-n 0))
         (say 0 "wii: --make-nand makes the flash the run then has, and --nand names another: give one of them")
         -1)
        ((and (/= otp-n 0) (/= (otp-load otp otp-n) 0)) -1)
        ((/= make-n 0) (if (= (nand-make make make-n) 0) (nand-open make make-n nand-rw) -1))
        ((/= nand-n 0) (nand-open nand nand-n nand-rw))
        (t 0)))
