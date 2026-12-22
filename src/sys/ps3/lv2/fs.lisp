;;;; fs.lisp - cellFs (the sys_fs library): files through the host, sandboxed.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The guest sees the PS3's mount points. A path's "." and ".." components
;;;; are resolved first, as LV2 does (FS-WITH-PATH: a ".." above the root is
;;;; refused), into a scratch copy that the checks and the host then see. It
;;;; is accepted only when it is absolute, at most 1023 bytes and under one
;;;; of the mounts below; one on no mount is refused and said (FS-REFUSAL).
;;;; /dev_flash is a mount, read-only, while the host has a directory for it
;;;; (a firmware dump's: flash.lisp).
;;;; The host (hosts.lisp host-fs-*) maps it below its sandbox root.
;;;; Descriptors are 3.. (as LV2 numbers them), each standing for a host
;;;; handle.

(in-package :sys.ps3.lv2)

(defconstant cell_fs_o_rdonly 0)
(defconstant cell_fs_o_wronly 1)
(defconstant cell_fs_o_rdwr 2)
(defconstant cell_fs_o_accmode 3)
(defconstant cell_fs_o_creat #o100)
(defconstant cell_fs_o_excl #o200)
(defconstant cell_fs_o_trunc #o1000)
(defconstant cell_fs_o_append #o2000)
(defconstant cell_fs_o_mself #o10000)

(defconstant cell_fs_seek_set 0)
(defconstant cell_fs_seek_cur 1)
(defconstant cell_fs_seek_end 2)

(defconstant cell_fs_s_ifdir #o040000)
(defconstant cell_fs_s_ifreg #o100000)

(defconstant cell_fs_max_fs_path_length 1024)
(defconstant ascii-slash 47)
(defconstant ascii-dot 46)

(define-guest-struct cell-fs-stat (:pack 4)
  (mode s32) (uid s32) (gid s32) (atime s64) (mtime s64) (ctime s64) (size u64) (blksize u64))

;;; ---- descriptors -----------------------------------------------------------------

(defconstant fs-fd-base 3)
(defconstant fs-fd-max 64)

(declaim (type (simple-array (signed-byte 32) (64)) *fs-fd-host*)
         (type (simple-array (unsigned-byte 8) (64)) *fs-fd-disc*)
         (type (simple-array (unsigned-byte 32) (64)) *fs-fd-lba* *fs-fd-flags*)
         (type (simple-array (unsigned-byte 64) (64)) *fs-fd-size* *fs-fd-pos*)
         (type (simple-array (signed-byte 64) (64)) *fs-fd-mtime*))
(defparameter *fs-fd-host* (make-array 64 :element-type '(signed-byte 32) :initial-element -1))
;; the flags a descriptor was opened with (CELL_FS_O_...)
(defparameter *fs-fd-flags* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0))
;; a descriptor of a file on the disc (*FS-FD-DISC* 1): its first sector,
;; size and position; *FS-FD-HOST* then holds FS-DISC-HANDLE (an NPDRM data file,
;; *FS-FD-DISC* 3, keeps its host handle)
(defparameter *fs-fd-disc* (make-array 64 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *fs-fd-lba* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *fs-fd-size* (make-array 64 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *fs-fd-pos* (make-array 64 :element-type '(unsigned-byte 64) :initial-element 0))
(defparameter *fs-fd-mtime* (make-array 64 :element-type '(signed-byte 64) :initial-element 0))
(defconstant fs-disc-handle #x7FFFFFFF)

;; active mount table (up to 16 entries): seeded with boot mounts (/dev_hdd0, /dev_flash, /app_home)
;; so sys_fs_mount rejects already-mounted devices/paths (CELL_EBUSY / CELL_EEXIST) and
;; sys_fs_get_mount_info reflects live mounts.
(defconstant fs-mnt-max 16)
(declaim (type (simple-array (unsigned-byte 8) (16)) *fs-mnt-used* *fs-mnt-ro* *fs-mnt-mp-len* *fs-mnt-fs-len* *fs-mnt-dev-len*)
         (type (simple-array (unsigned-byte 8) (512)) *fs-mnt-mp* *fs-mnt-fs*)
         (type (simple-array (unsigned-byte 8) (1024)) *fs-mnt-dev*))
(defparameter *fs-mnt-used* (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *fs-mnt-ro* (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *fs-mnt-mp-len* (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *fs-mnt-fs-len* (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *fs-mnt-dev-len* (make-array 16 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *fs-mnt-mp* (make-array 512 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *fs-mnt-fs* (make-array 512 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *fs-mnt-dev* (make-array 1024 :element-type '(unsigned-byte 8) :initial-element 0))

(defmacro fs-mnt-seed-entry (slot mp fs dev ro)
  `(progn
     (setf (aref *fs-mnt-used* ,slot) 1
           (aref *fs-mnt-ro* ,slot) ,(if ro 1 0)
           (aref *fs-mnt-mp-len* ,slot) ,(length mp)
           (aref *fs-mnt-fs-len* ,slot) ,(length fs)
           (aref *fs-mnt-dev-len* ,slot) ,(length dev))
     ,@(loop for k below (length mp) collect `(setf (aref *fs-mnt-mp* (+ (* ,slot 32) ,k)) ,(char-code (char mp k))))
     ,@(loop for k below (length fs) collect `(setf (aref *fs-mnt-fs* (+ (* ,slot 32) ,k)) ,(char-code (char fs k))))
     ,@(loop for k below (length dev) collect `(setf (aref *fs-mnt-dev* (+ (* ,slot 64) ,k)) ,(char-code (char dev k))))))

(defun fs-mnt-seed ()
  (dotimes (i fs-mnt-max)
    (setf (aref *fs-mnt-used* i) 0 (aref *fs-mnt-ro* i) 0
          (aref *fs-mnt-mp-len* i) 0 (aref *fs-mnt-fs-len* i) 0 (aref *fs-mnt-dev-len* i) 0))
  (fs-mnt-seed-entry 0 "/dev_hdd0" "CELL_FS_UFS" "CELL_FS_UTILITY:HDD0" nil)
  (fs-mnt-seed-entry 1 "/dev_flash" "CELL_FS_FAT" "CELL_FS_IOS:BUILTIN_FLSH1" t)
  (fs-mnt-seed-entry 2 "/app_home" "CELL_FS_SIMPLEFS" "CELL_FS_DUMMY" nil)
  nil)

(defmacro fs-mnt-bytes-eq (arr base alen ea elen)
  (let ((b (gensym "B")) (al (gensym "AL")) (e (gensym "E")) (el (gensym "EL")))
    `(let ((,b ,base) (,al ,alen) (,e ,ea) (,el ,elen))
       (declare (type (unsigned-byte 32) ,b ,al ,e ,el))
       (if (/= ,al ,el)
           nil
           (dotimes (k ,al t)
             (when (/= (aref ,arr (+ ,b k)) (mem-read 8 (+ ,e k)))
               (return nil)))))))

(defun fs-mnt-find-path (ea len)
  (declare (type (unsigned-byte 32) ea len))
  (dotimes (i fs-mnt-max fs-mnt-max)
    (when (and (/= (aref *fs-mnt-used* i) 0)
               (fs-mnt-bytes-eq *fs-mnt-mp* (* i 32) (aref *fs-mnt-mp-len* i) ea len))
      (return i))))

(defun fs-mnt-find-dev (ea len)
  (declare (type (unsigned-byte 32) ea len))
  (dotimes (i fs-mnt-max fs-mnt-max)
    (when (and (/= (aref *fs-mnt-used* i) 0)
               (fs-mnt-bytes-eq *fs-mnt-dev* (* i 64) (aref *fs-mnt-dev-len* i) ea len))
      (return i))))

(defun fs-mnt-add (mp mplen fs fslen dev devlen ro)
  (declare (type (unsigned-byte 32) mp mplen fs fslen dev devlen) (type (unsigned-byte 8) ro))
  (let ((slot fs-mnt-max) (ml (min mplen 31)) (fl (min fslen 31)) (dl (min devlen 63)))
    (declare (type (unsigned-byte 32) slot ml fl dl))
    (dotimes (i fs-mnt-max)
      (when (and (= slot fs-mnt-max) (= (aref *fs-mnt-used* i) 0)) (setq slot i)))
    (when (< slot fs-mnt-max)
      (setf (aref *fs-mnt-used* slot) 1 (aref *fs-mnt-ro* slot) ro
            (aref *fs-mnt-mp-len* slot) ml (aref *fs-mnt-fs-len* slot) fl (aref *fs-mnt-dev-len* slot) dl)
      (dotimes (k ml) (setf (aref *fs-mnt-mp* (+ (* slot 32) k)) (mem-read 8 (+ mp k))))
      (dotimes (k fl) (setf (aref *fs-mnt-fs* (+ (* slot 32) k)) (mem-read 8 (+ fs k))))
      (dotimes (k dl) (setf (aref *fs-mnt-dev* (+ (* slot 64) k)) (mem-read 8 (+ dev k)))))
    slot))

(declaim (type (simple-array (unsigned-byte 64) (8)) *fs-dir-raw-pos*))
(defparameter *fs-dir-raw-pos* (make-array 8 :element-type '(unsigned-byte 64) :initial-element 0))

(defun fs-ufs2-put-u8 (buf pos len off v)
  (declare (type (unsigned-byte 32) buf len v) (type (unsigned-byte 64) pos off))
  (when (and (>= off pos) (< (- off pos) len))
    (mem-write 8 (wrap 32 (+ buf (- off pos))) (ldb (byte 8 0) v)))
  nil)

(defun fs-ufs2-put-u32 (buf pos len off v)
  (declare (type (unsigned-byte 32) buf len v) (type (unsigned-byte 64) pos off))
  (fs-ufs2-put-u8 buf pos len off (ldb (byte 8 24) v))
  (fs-ufs2-put-u8 buf pos len (+ off 1) (ldb (byte 8 16) v))
  (fs-ufs2-put-u8 buf pos len (+ off 2) (ldb (byte 8 8) v))
  (fs-ufs2-put-u8 buf pos len (+ off 3) (ldb (byte 8 0) v))
  nil)

(defun fs-ufs2-put-u64 (buf pos len off v)
  (declare (type (unsigned-byte 32) buf len) (type (unsigned-byte 64) pos off v))
  (fs-ufs2-put-u32 buf pos len off (ldb (byte 32 32) v))
  (fs-ufs2-put-u32 buf pos len (+ off 4) (ldb (byte 32 0) v))
  nil)

(defun fs-ufs2-fill-superblock (buf pos len)
  "Write a valid, clean big-endian FreeBSD UFS2 superblock at SBLOCK_UFS2 (0x10000) into [POS, POS+LEN)."
  (declare (type (unsigned-byte 32) buf len) (type (unsigned-byte 64) pos))
  (when (and (< pos #x10560) (> (+ pos len) #x10000))
    (let ((sb #x10000))
      (declare (type (unsigned-byte 64) sb))
      (fs-ufs2-put-u32 buf pos len (+ sb #x008) 16)             ; fs_sblkno (65536 / 4096)
      (fs-ufs2-put-u32 buf pos len (+ sb #x00C) 20)             ; fs_cblkno
      (fs-ufs2-put-u32 buf pos len (+ sb #x010) 24)             ; fs_iblkno
      (fs-ufs2-put-u32 buf pos len (+ sb #x014) 32)             ; fs_dblkno
      (fs-ufs2-put-u32 buf pos len (+ sb #x02C) 1)              ; fs_ncg
      (fs-ufs2-put-u32 buf pos len (+ sb #x030) 16384)          ; fs_bsize (16 KiB)
      (fs-ufs2-put-u32 buf pos len (+ sb #x034) 4096)           ; fs_fsize (4 KiB)
      (fs-ufs2-put-u32 buf pos len (+ sb #x038) 4)              ; fs_frag
      (fs-ufs2-put-u32 buf pos len (+ sb #x03C) 8)              ; fs_minfree
      (fs-ufs2-put-u32 buf pos len (+ sb #x048) #xFFFFC000)     ; fs_bmask
      (fs-ufs2-put-u32 buf pos len (+ sb #x04C) #xFFFFF000)     ; fs_fmask
      (fs-ufs2-put-u32 buf pos len (+ sb #x050) 14)             ; fs_bshift
      (fs-ufs2-put-u32 buf pos len (+ sb #x054) 12)             ; fs_fshift
      (fs-ufs2-put-u32 buf pos len (+ sb #x058) 16)             ; fs_maxcontig
      (fs-ufs2-put-u32 buf pos len (+ sb #x05C) 2048)           ; fs_maxbpg
      (fs-ufs2-put-u32 buf pos len (+ sb #x060) 2)              ; fs_fragshift
      (fs-ufs2-put-u32 buf pos len (+ sb #x064) 3)              ; fs_fsbtodb (4096 / 512)
      (fs-ufs2-put-u32 buf pos len (+ sb #x068) 4096)           ; fs_sbsize
      (fs-ufs2-put-u32 buf pos len (+ sb #x074) 2048)           ; fs_nindir
      (fs-ufs2-put-u32 buf pos len (+ sb #x078) 64)             ; fs_inopb
      (fs-ufs2-put-u32 buf pos len (+ sb #x09C) 4096)           ; fs_cssize
      (fs-ufs2-put-u32 buf pos len (+ sb #x0A0) 4096)           ; fs_cgsize
      (fs-ufs2-put-u32 buf pos len (+ sb #x0B8) 128)            ; fs_ipg
      (fs-ufs2-put-u32 buf pos len (+ sb #x0BC) 16384)          ; fs_fpg
      (fs-ufs2-put-u8  buf pos len (+ sb #x0D1) 1)              ; fs_clean = 1 (cleanly unmounted)
      (fs-ufs2-put-u8  buf pos len (+ sb #x0D3) #x80)           ; fs_old_flags = FS_FLAGS_UPDATED
      (fs-ufs2-put-u32 buf pos len (+ sb #x35C) 16384)          ; fs_maxbsize
      (fs-ufs2-put-u64 buf pos len (+ sb #x3E8) #x10000)        ; fs_sblockloc = SBLOCK_UFS2
      (fs-ufs2-put-u64 buf pos len (+ sb #x438) 16384)          ; fs_size (frags)
      (fs-ufs2-put-u64 buf pos len (+ sb #x440) 16352)          ; fs_dsize
      (fs-ufs2-put-u64 buf pos len (+ sb #x448) 32)             ; fs_csaddr
      (fs-ufs2-put-u32 buf pos len (+ sb #x4AC) 16384)          ; fs_avgfilesize
      (fs-ufs2-put-u32 buf pos len (+ sb #x4B0) 64)             ; fs_avgfpdir
      (fs-ufs2-put-u32 buf pos len (+ sb #x520) 2)              ; fs_flags = FS_DOSOFTDEP
      (fs-ufs2-put-u32 buf pos len (+ sb #x528) 120)            ; fs_maxsymlinklen
      (fs-ufs2-put-u32 buf pos len (+ sb #x52C) 2)              ; fs_old_inodefmt = FS_44INODEFMT
      (fs-ufs2-put-u64 buf pos len (+ sb #x530) #x00007FFFFFFFFFFF) ; fs_maxfilesize
      (fs-ufs2-put-u64 buf pos len (+ sb #x538) #x0000000000003FFF) ; fs_qbmask
      (fs-ufs2-put-u64 buf pos len (+ sb #x540) #x0000000000000FFF) ; fs_qfmask
      (fs-ufs2-put-u32 buf pos len (+ sb #x55C) #x19540119)))   ; fs_magic = FS_UFS2_MAGIC
  nil)

(defun fs-reset ()
  (setq *fs-path-norm* 0 *np-klic-count* 0 *edat-scratch* 0)
  (fs-aio-reset)
  (fs-mnt-seed)
  (dotimes (i 8) (setf (aref *fs-dir-raw-pos* i) 0))
  (dotimes (i fs-simplefs-max)
    (setf (aref *fs-sfs-used* i) 0 (aref *fs-sfs-mount* i) 0))
  (dotimes (i (* fs-simplefs-max fs-simplefs-sector))
    (setf (aref *fs-sfs-data* i) 0))
  (dotimes (i fs-fd-max)
    (setf (aref *fs-fd-host* i) -1 (aref *fs-fd-disc* i) 0 (aref *fs-fd-mtime* i) 0)))

;;; ---- paths -----------------------------------------------------------------------

;; T when the LEN-byte path at EA is the mount M or lies below it
(defmacro fs-under-mount (ea len m)
  (let ((n (length m)))
    `(and (>= ,len ,n) (guest-bytes= ,ea ,m)
          (or (= ,len ,n) (= (mem-read 8 (+ ,ea ,n)) ascii-slash)))))

;; the mounts, in the order a refusal names them
(eval-when (:compile-toplevel :load-toplevel :execute)
  (defparameter *fs-mounts* '("/dev_hdd0" "/dev_hdd1" "/dev_bdvd" "/app_home" "/dev_usb000")))

;; T when the LEN-byte path at EA is a mount or lies below one
(defmacro fs-under-a-mount (ea len)
  `(or ,@(mapcar (lambda (m) `(fs-under-mount ,ea ,len ,m)) *fs-mounts*)))

;; writable system flash partitions mounted by VSH (/dev_flash2, /dev_flash3)
(defmacro fs-under-vsh-mount (ea len)
  `(or (fs-under-mount ,ea ,len "/dev_flash2") (fs-under-mount ,ea ,len "/dev_flash3")))

;; T when the LEN-byte path at EA is the firmware's flash or lies below it: a mount only with a
;; dump (FLASH-MOUNTED, flash.lisp), and then read-only
(defmacro fs-on-flash (ea len) `(fs-under-mount ,ea ,len "/dev_flash"))

;; two scratch paths in the HLE's memory, for a call's one or two paths (rename)
(declaim (type (unsigned-byte 32) *fs-path-norm*))
(defparameter *fs-path-norm* 0)

(defun fs-path-scratch (slot)
  (declare (type (unsigned-byte 1) slot))
  (when (= *fs-path-norm* 0)
    (setq *fs-path-norm* (hle-alloc (* 2 cell_fs_max_fs_path_length) 16)))
  (+ *fs-path-norm* (* slot cell_fs_max_fs_path_length)))

(defun fs-normal-path (ea len slot)
  "the LEN-byte guest path at EA with its \".\" and \"..\" components resolved (an empty one
   dropped too), written to scratch path SLOT -> its length; #xFFFFFFFF when a \"..\" would
   climb above the root. A relative path is copied as it is (FS-PATH-ERROR refuses it)"
  (declare (type (unsigned-byte 32) ea len) (type (unsigned-byte 1) slot))
  (let ((out (fs-path-scratch slot)) (n 0) (i 0))
    (declare (type (unsigned-byte 32) out n i))
    (when (or (= len 0) (/= (mem-read 8 ea) ascii-slash))
      (lib:guest-move out ea len)
      (mem-write 8 (+ out len) 0)
      (return-from fs-normal-path len))
    (loop while (< i len) do
      (if (= (mem-read 8 (+ ea i)) ascii-slash)
          (setq i (+ i 1))
          (let ((j i))
            (declare (type (unsigned-byte 32) j))
            (loop while (and (< j len) (/= (mem-read 8 (+ ea j)) ascii-slash)) do (setq j (+ j 1)))
            (cond ((and (= (- j i) 1) (= (mem-read 8 (+ ea i)) ascii-dot)) nil)
                  ((and (= (- j i) 2) (= (mem-read 8 (+ ea i)) ascii-dot) (= (mem-read 8 (+ ea i 1)) ascii-dot))
                   (when (= n 0) (return-from fs-normal-path #xFFFFFFFF))
                   ;; back to the last component's slash
                   (setq n (- n 1))
                   (loop while (/= (mem-read 8 (+ out n)) ascii-slash) do (setq n (- n 1))))
                  (t (mem-write 8 (+ out n) ascii-slash)
                     (lib:guest-move (+ out n 1) (+ ea i) (- j i))
                     (setq n (+ n 1 (- j i)))))
            (setq i j))))
    (when (= n 0)                       ; the root itself
      (mem-write 8 out ascii-slash)
      (setq n 1))
    (mem-write 8 (+ out n) 0)
    n))

;; BODY with P the guest path PATH resolved (FS-NORMAL-PATH) into scratch SLOT, LEN its length
;; and ERR what FS-PATH-ERROR says of it: CELL_ENOENT for a ".." above the root, and a path of
;; the limit's length checked as it is
(defmacro fs-with-path ((p len err) path slot &body body)
  (let ((n0 (gensym "N0")) (n1 (gensym "N1")))
    `(let* ((,n0 (guest-strnlen ,path cell_fs_max_fs_path_length))
            (,n1 (if (>= ,n0 cell_fs_max_fs_path_length) ,n0 (fs-normal-path ,path ,n0 ,slot)))
            (,p (if (>= ,n0 cell_fs_max_fs_path_length) ,path (fs-path-scratch ,slot)))
            (,len (if (= ,n1 #xFFFFFFFF) 0 ,n1))
            (,err (if (= ,n1 #xFFFFFFFF) cell_enoent (fs-path-error ,p ,len))))
       (declare (ignorable ,len))
       ,@body)))

(defun fs-path-error (ea len)
  "CELL_OK when the LEN-byte guest path at EA may be passed to the host"
  (declare (type (unsigned-byte 32) ea len))
  (cond ((= len 0) cell_enoent)
        ((>= len cell_fs_max_fs_path_length) cell_enametoolong)
        ((/= (mem-read 8 ea) ascii-slash) cell_enoent)
        ((not (or (fs-under-a-mount ea len) (fs-under-vsh-mount ea len) (and (fs-on-flash ea len) (flash-mounted ea)))) cell_enotmounted)
        (t
         ;; no ".." component: the sandbox must not be left
         (let ((bad 0))
           (declare (type (unsigned-byte 1) bad))
           (dotimes (i len)
             (when (and (= (mem-read 8 (+ ea i)) ascii-slash)
                        (<= (+ i 3) len)
                        (= (mem-read 8 (+ ea i 1)) ascii-dot)
                        (= (mem-read 8 (+ ea i 2)) ascii-dot)
                        (or (= (+ i 3) len) (= (mem-read 8 (+ ea i 3)) ascii-slash)))
               (setq bad 1)))
           (if (= bad 1) cell_enoent cell_ok)))))

;; "fs: PATH is on no mount (the mounts: /dev_hdd0, ..., and /dev_flash with a firmware dump): CELL_ENOTMOUNTED"
(defmacro fs-say-not-mounted (ea len)
  (let ((mounts (first *fs-mounts*)))
    (dolist (m (rest *fs-mounts*)) (setq mounts (concatenate 'string mounts ", " m)))
    `(lib:say 0 "fs: " (text ,ea ,len)
              ,(concatenate 'string " is on no mount (the mounts: " mounts
                            ", and /dev_flash with a firmware dump): CELL_ENOTMOUNTED"))))

(defun fs-refusal (err ea len)
  "ERR, what FS-WITH-PATH said of the LEN-byte path at EA, for the call to answer. A path on
   no mount is said with the mounts there are: a device this file system lacks (the
   firmware's flash, a second USB disk) shows in the log, where the guest only sees a file
   that is not there"
  (declare (type (unsigned-byte 32) err ea len))
  (when (= err cell_enotmounted) (fs-say-not-mounted ea len))
  err)

;;; ---- the disc ---------------------------------------------------------------------
;;; /dev_bdvd is the disc image the game booted from. The loader, which reads
;;; the image (src/sys/ps3/loader/disc.lisp), redefines these three; without a disc
;;; image (an ELF or SELF booted from a host directory) they answer
;;; DISC-NONE and /dev_bdvd goes to the host like the other mounts.

;; redefined in another file: calls from this one must go through the
;; symbol (a compiler may call a function of the same file directly)
(declaim (notinline disc-lookup disc-read disc-dirent))

(defconstant disc-none -2)            ; no disc image: use the host
(defconstant disc-not-found -1)

(declaim (type (unsigned-byte 32) *disc-lba*) (type (unsigned-byte 64) *disc-size*)
         (type (signed-byte 64) *disc-mtime*) (type (unsigned-byte 1) *disc-dir*))
(defparameter *disc-lba* 0)           ; what DISC-LOOKUP found
(defparameter *disc-size* 0)
(defparameter *disc-mtime* 0)
(defparameter *disc-dir* 0)

(defun disc-lookup (path len)
  "find the LEN-byte PATH (relative to the disc's root, '/'-separated) ->
   0 with *DISC-LBA*, *DISC-SIZE*, *DISC-DIR*; DISC-NOT-FOUND; DISC-NONE"
  (declare (type (unsigned-byte 32) path len) (ignore path len))
  disc-none)

(defun disc-read (lba off n ea)
  "read N bytes at byte OFF of the file starting at sector LBA to EA -> the
   bytes read, or negative"
  (declare (type (unsigned-byte 32) lba ea) (type (unsigned-byte 64) off n) (ignore lba off n ea))
  -1)

(defun disc-dirent (lba size index name max)
  "entry INDEX of the disc directory at sector LBA (SIZE bytes) -> its name's
   length at NAME (at most MAX bytes), plus #x10000 for a directory; -1 past the end"
  (declare (type (unsigned-byte 32) lba size index name max) (ignore lba size index name max))
  -1)

(defconstant fs-bdvd-len 9)           ; "/dev_bdvd"

(defun fs-disc-path (ea len)
  "for a path below /dev_bdvd while a disc image is mounted: 0 with the
   file in *DISC-...*, or DISC-NOT-FOUND; DISC-NONE otherwise"
  (declare (type (unsigned-byte 32) ea len))
  (if (fs-under-mount ea len "/dev_bdvd")
      (if (<= len (+ fs-bdvd-len 1))
          (disc-lookup ea 0)                                  ; the root
          (disc-lookup (+ ea fs-bdvd-len 1) (- len fs-bdvd-len 1)))
      disc-none))

;; the descriptors of the HLE's own files: the disc's (1), the flash codecs of codec.lisp, whose
;; *FS-FD-LBA* is the codec, and the font stand-ins of flash.lisp, whose *FS-FD-LBA* is the stand-in
;; (an NPDRM data file is kind 3, FS-FD-EDATA below); a host file of the flash's dump is kind 5:
;; its host handle and position are the host's, as kind 0's, but nothing writes through it
(defconstant fs-fd-flash 2)
(defconstant fs-fd-font 4)
(defconstant fs-fd-host-ro 5)
(defconstant fs-fd-simplefs 6)

;; active CELL_FS_SIMPLEFS mounts: a raw block mount appears at its mount path as a 512-byte
;; regular file until sys_fs_unmount (matching LV2 simplefs checks in system software)
(defconstant fs-simplefs-max 4)
(defconstant fs-simplefs-sector 512)
(declaim (type (simple-array (unsigned-byte 8) (4)) *fs-sfs-used* *fs-sfs-mount*)
         (type (simple-array (unsigned-byte 8) (2048)) *fs-sfs-data*))
(defparameter *fs-sfs-used* (make-array 4 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *fs-sfs-mount* (make-array 4 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *fs-sfs-data* (make-array 2048 :element-type '(unsigned-byte 8) :initial-element 0))

(defun fs-simplefs-mount-id (ea len)
  "mount slot id 1..5 when normalized path (EA, LEN) is an exact writable mount root, else 0"
  (declare (type (unsigned-byte 32) ea len))
  (cond ((and (= len 9) (guest-bytes= ea "/dev_hdd0")) 1)
        ((and (= len 9) (guest-bytes= ea "/dev_hdd1")) 2)
        ((and (= len 11) (guest-bytes= ea "/dev_flash2")) 3)
        ((and (= len 11) (guest-bytes= ea "/dev_flash3")) 4)
        ((and (= len 11) (guest-bytes= ea "/dev_usb000")) 5)
        (t 0)))

(defun fs-simplefs-find (ea len)
  "active simplefs slot (0..3) for normalized path (EA, LEN), or FS-SIMPLEFS-MAX when none"
  (declare (type (unsigned-byte 32) ea len))
  (let ((mid (fs-simplefs-mount-id ea len)))
    (declare (type (unsigned-byte 8) mid))
    (if (= mid 0)
        fs-simplefs-max
        (dotimes (i fs-simplefs-max fs-simplefs-max)
          (when (and (/= (aref *fs-sfs-used* i) 0) (= (aref *fs-sfs-mount* i) mid))
            (return i))))))

;;; ---- NPDRM data files ---------------------------------------------------------------
;;; An open whose ARG points at the u64 2 (EDATA) or #x18000000010 (SDATA), SIZE 8 (RPCS3's
;;; lv2/sys_fs.cpp, [RPCS3]), of a file that begins "NPD\0", is read decrypted: the loader
;;; redefines EDAT-OPEN and EDAT-READ (src/sys/ps3/loader/edat.lisp). The descriptor keeps its
;;; host handle, the plain size and the position (*FS-FD-DISC* FS-FD-EDATA). A file without the
;;; header is read as it is, as RPCS3 does.

(declaim (notinline edat-open edat-read))
(defconstant fs-fd-edata 3)
(defconstant edat-not-npd -2)

(defun edat-open (slot h sdata)
  "descriptor SLOT, opened on host handle H, as an NPDRM data file (SDATA 1: SDATA, else EDATA) ->
   its plain size; EDAT-NOT-NPD for a file without the header; -1 when it cannot be read (said)"
  (declare (type (unsigned-byte 32) slot sdata) (type (signed-byte 32) h) (ignore slot h sdata))
  (lib:say 0 "fs: an EDATA/SDATA file is opened in a build without the NPDRM loader: it is refused")
  -1)

(defun edat-read (slot pos n ea)
  "N plain bytes at POS of descriptor SLOT's data file to EA -> the bytes read, or negative"
  (declare (type (unsigned-byte 32) slot ea) (type (unsigned-byte 64) pos n) (ignore slot pos n ea))
  -1)

;; the klicensees sceNpDrmIsAvailable was given (np.lisp), the newest at (*NP-KLIC-COUNT* - 1) mod 16:
;; an EDATA file of licence 3 is tried with each, the newest first, as RPCS3's loaded_npdrm_keys
(declaim (type (simple-array (unsigned-byte 8) (256)) *np-klic*) (type (unsigned-byte 32) *np-klic-count*))
(defparameter *np-klic* (make-array 256 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *np-klic-count* 0)

;; the loader's guest memory for a block being decrypted (hle-alloc'd on first use): forgotten with
;; the rest of the HLE's memory at a reset
(declaim (type (unsigned-byte 32) *edat-scratch*))
(defparameter *edat-scratch* 0)

(defun np-install-klicensee (ea)
  "the 16 bytes at EA as the newest klicensee"
  (declare (type (unsigned-byte 32) ea))
  (let ((k (* 16 (mod *np-klic-count* 16))))
    (dotimes (i 16) (setf (aref *np-klic* (+ k i)) (mem-read 8 (+ ea i)))))
  (setq *np-klic-count* (wrap 32 (+ *np-klic-count* 1)))
  nil)

(defun fs-disc-fd-p (fd)
  "T for a descriptor of the disc, of a flash codec, of a font stand-in or of an NPDRM data
   file: read-only, its position and size kept here"
  (declare (type (unsigned-byte 32) fd))
  (and (>= (fs-host fd) 0) (/= (aref *fs-fd-disc* (- fd fs-fd-base)) 0)
       (/= (aref *fs-fd-disc* (- fd fs-fd-base)) fs-fd-host-ro)))

(defun fs-read-only-fd-p (fd)
  "T for a descriptor nothing writes through: FS-DISC-FD-P's (except simplefs), or a file of the flash's dump"
  (declare (type (unsigned-byte 32) fd))
  (or (and (fs-disc-fd-p fd) (/= (aref *fs-fd-disc* (- fd fs-fd-base)) fs-fd-simplefs))
      (and (>= (fs-host fd) 0) (= (aref *fs-fd-disc* (- fd fs-fd-base)) fs-fd-host-ro))))

(defun fs-host (fd)
  "the host handle of descriptor FD, or -1"
  (declare (type (unsigned-byte 32) fd))
  (if (and (>= fd fs-fd-base) (< (- fd fs-fd-base) fs-fd-max))
      (aref *fs-fd-host* (- fd fs-fd-base))
      -1))

(defun fs-host-error (e)
  "the CELL error for a negative host result"
  (declare (type (signed-byte 64) e))
  (case e
    (-1 cell_enoent)
    (-2 cell_eexist)
    (-3 cell_eisdir)
    (-4 cell_ebadf)
    (-6 cell_emfile)
    (-7 cell_einval)
    (-8 cell_enotdir)
    (t cell_eio)))

(defun fs-open-own (kind which size flags fd)
  "open one of the HLE's own files, read-only: a descriptor of KIND (FS-FD-FLASH, FS-FD-FONT)
   for file WHICH of SIZE bytes, stored at FD -> the call's answer"
  (declare (type (unsigned-byte 8) kind) (type (unsigned-byte 32) which flags fd) (type (unsigned-byte 64) size))
  (let ((slot fs-fd-max))
    (dotimes (i fs-fd-max)
      (when (and (= slot fs-fd-max) (< (aref *fs-fd-host* i) 0)) (setq slot i)))
    (cond ((= slot fs-fd-max) cell_emfile)
          ((/= (logand flags cell_fs_o_accmode) cell_fs_o_rdonly) cell_erofs)
          (t (setf (aref *fs-fd-host* slot) fs-disc-handle (aref *fs-fd-disc* slot) kind
                   (aref *fs-fd-flags* slot) flags
                   (aref *fs-fd-lba* slot) which (aref *fs-fd-size* slot) size
                   (aref *fs-fd-pos* slot) 0 (aref *fs-fd-mtime* slot) 0)
             (mem-write 32 fd (+ fs-fd-base slot))
             cell_ok))))

;;; ---- the LV2 syscalls -------------------------------------------------------------
;;;; libfs's cellFs functions are thin wrappers around them (below), and the
;;;; SDK's libc (fopen, fwrite, ...) calls them directly.

(defun fs-npd-kind (arg size)
  "what an open's ARG and SIZE ask: 1 an EDATA file, 2 an SDATA file, 0 neither"
  (declare (type (unsigned-byte 32) arg) (type (unsigned-byte 64) size))
  (if (and (= size 8) (/= arg 0))
      (case (mem-read 64 arg) (2 1) (#x18000000010 2) (otherwise 0))
      0))

(defun fs-open (path flags fd kind)
  "sys_fs_open of PATH with FLAGS, the descriptor stored at FD, read as an NPDRM data file of KIND
   (FS-NPD-KIND's) -> the call's answer"
  (declare (type (unsigned-byte 32) path fd kind) (type (signed-byte 32) flags))
  (when (or (= fd 0) (= path 0)) (return-from fs-open cell_efault))
  (fs-with-path (path len err) path 0
    ;; a file of the firmware's flash that is ours, read-only: a codec's image (codec.lisp: the
    ;; firmware's own is an SPU program the HLE stands in for, so a dump's is not opened), a
    ;; font's open stand-in (flash.lisp), unless a firmware dump has the console's own font
    (let ((codec (codec-flash-path path len)) (font (flash-font path len)))
      (cond ((/= codec 0)
             (return-from fs-open (fs-open-own fs-fd-flash codec codec-image-size (wrap 32 flags) fd)))
            ((and (/= font 0) (not (flash-dump-has path len)))
             (let ((size (flash-font-size (- font 1))))
               (return-from fs-open (if (< size 0)
                                        (flash-font-missing path len)
                                        (fs-open-own fs-fd-font (- font 1) size (wrap 32 flags) fd)))))))
    (when (/= err cell_ok) (return-from fs-open (fs-refusal err path len)))
    (let ((slot fs-fd-max))
      (dotimes (i fs-fd-max)
        (when (and (= slot fs-fd-max) (< (aref *fs-fd-host* i) 0)) (setq slot i)))
      (when (= slot fs-fd-max) (return-from fs-open cell_emfile))
      (let ((d (fs-disc-path path len)))
        (cond ((= d disc-not-found) (return-from fs-open cell_enoent))
              ((= d 0)
               (cond ((/= (logand flags cell_fs_o_accmode) cell_fs_o_rdonly) (return-from fs-open cell_erofs))
                     ((= *disc-dir* 1) (return-from fs-open cell_eisdir)))
               (setf (aref *fs-fd-host* slot) fs-disc-handle (aref *fs-fd-disc* slot) 1
                     (aref *fs-fd-flags* slot) (wrap 32 flags)
                     (aref *fs-fd-lba* slot) *disc-lba* (aref *fs-fd-size* slot) *disc-size*
                     (aref *fs-fd-pos* slot) 0 (aref *fs-fd-mtime* slot) *disc-mtime*)
               (mem-write 32 fd (+ fs-fd-base slot))
               (return-from fs-open cell_ok))))
      (let ((sfs (fs-simplefs-find path len)))
        (when (< sfs fs-simplefs-max)
          (setf (aref *fs-fd-host* slot) fs-disc-handle (aref *fs-fd-disc* slot) fs-fd-simplefs
                (aref *fs-fd-flags* slot) (wrap 32 flags)
                (aref *fs-fd-lba* slot) sfs (aref *fs-fd-size* slot) fs-simplefs-sector
                (aref *fs-fd-pos* slot) 0 (aref *fs-fd-mtime* slot) 0)
          (mem-write 32 fd (+ fs-fd-base slot))
          (return-from fs-open cell_ok)))
      ;; the flash's dump is read-only: nothing is opened there for writing, made or emptied
      (when (and (fs-on-flash path len)
                 (or (/= (logand flags cell_fs_o_accmode) cell_fs_o_rdonly)
                     (logtest flags (logior cell_fs_o_creat cell_fs_o_trunc))))
        (return-from fs-open cell_erofs))
      (let ((h (host-fs-open path len (wrap 32 flags))))
        (when (< h 0) (return-from fs-open (fs-host-error h)))
        (let ((mt (host-fs-mtime path len)))
          (setf (aref *fs-fd-host* slot) h (aref *fs-fd-flags* slot) (wrap 32 flags)
                (aref *fs-fd-disc* slot) (if (fs-on-flash path len) fs-fd-host-ro 0)
                (aref *fs-fd-mtime* slot) (if (>= mt 0) mt 0)))
        (unless (= kind 0)
          (let ((plain (edat-open slot h (if (= kind 2) 1 0))))
            (cond ((= plain edat-not-npd) nil)
                  ((< plain 0) (host-fs-close h) (setf (aref *fs-fd-host* slot) -1)
                   (return-from fs-open cell_efsspecific))
                  (t (setf (aref *fs-fd-disc* slot) fs-fd-edata (aref *fs-fd-size* slot) plain
                           (aref *fs-fd-pos* slot) 0)))))
        (mem-write 32 fd (+ fs-fd-base slot))
        cell_ok))))

(deflv2 801 "sys_fs_open" ((path u32) (flags s32) (fd u32) (mode s32) (arg u32) (size u64))
  ;; TODO: MODE (permissions of a new file), ARG/SIZE's MSELF option
  (fs-open path flags fd (fs-npd-kind arg size)))

(defun fs-edata-open-n ()
  "the encrypted files (EDAT, SDAT) the guest has open: their keys and block layout are the loader's, not in a state"
  (let ((n 0))
    (declare (type u32 n))
    (dotimes (i (length *fs-fd-disc*))
      (when (and (>= (aref *fs-fd-host* i) 0) (= (aref *fs-fd-disc* i) fs-fd-edata)) (setq n (+ n 1))))
    n))

(deflv2 804 "sys_fs_close" ((fd u32))
  (let ((h (fs-host fd)))
    (if (< h 0)
        cell_ebadf
        (progn (unless (and (fs-disc-fd-p fd) (/= (aref *fs-fd-disc* (- fd fs-fd-base)) fs-fd-edata)) (host-fs-close h))
               (setf (aref *fs-fd-host* (- fd fs-fd-base)) -1 (aref *fs-fd-disc* (- fd fs-fd-base)) 0)
               cell_ok))))

(deflv2 "sys_fs_read" ; fd buf nbytes nread
  (let ((h (fs-host fd)))
    (cond ((< h 0) cell_ebadf)
          ((and (= buf 0) (/= nbytes 0)) cell_efault)
          ((fs-disc-fd-p fd)
           (let* ((i (- fd fs-fd-base)) (pos (aref *fs-fd-pos* i))
                  (n (cond ((>= pos (aref *fs-fd-size* i)) 0)
                           ((= (aref *fs-fd-disc* i) fs-fd-edata)
                            (edat-read i pos (min nbytes (- (aref *fs-fd-size* i) pos)) buf))
                           ((= (aref *fs-fd-disc* i) fs-fd-flash)
                            (let ((k (min nbytes (- (aref *fs-fd-size* i) pos))))
                              (dotimes (j k) (mem-write 8 (+ buf j) (codec-image-byte (aref *fs-fd-lba* i) (+ pos j))))
                              k))
                           ((= (aref *fs-fd-disc* i) fs-fd-font)
                            (flash-font-read (aref *fs-fd-lba* i) pos (min nbytes (- (aref *fs-fd-size* i) pos)) buf))
                           ((= (aref *fs-fd-disc* i) fs-fd-simplefs)
                            (let ((k (min nbytes (- (aref *fs-fd-size* i) pos)))
                                  (base (* (aref *fs-fd-lba* i) fs-simplefs-sector)))
                              (declare (type (unsigned-byte 64) k) (type (unsigned-byte 32) base))
                              (dotimes (j k) (mem-write 8 (+ buf j) (aref *fs-sfs-data* (+ base pos j))))
                              k))
                           (t (disc-read (aref *fs-fd-lba* i) pos
                                         (min nbytes (- (aref *fs-fd-size* i) pos)) buf)))))
             (cond ((< n 0) cell_eio)
                   (t (setf (aref *fs-fd-pos* i) (+ pos n))
                      (when (/= nread 0) (mem-write 64 nread n))
                      cell_ok))))
          (t (let ((n (host-fs-read h buf (min nbytes #xFFFFFFFF))))
               (cond ((< n 0) (fs-host-error n))
                     (t (when (/= nread 0) (mem-write 64 nread n)) cell_ok)))))))

(deflv2 803 "sys_fs_write" ((fd u32) (buf u32) (nbytes u64) (nwrite u32))
  (let ((h (fs-host fd)))
    (cond ((< h 0) cell_ebadf)
          ((fs-read-only-fd-p fd) cell_ebadf)         ; opened read-only
          ((and (= buf 0) (/= nbytes 0)) cell_efault)
          ((= (aref *fs-fd-disc* (- fd fs-fd-base)) fs-fd-simplefs)
           (let* ((i (- fd fs-fd-base))
                  (pos (aref *fs-fd-pos* i))
                  (sz (aref *fs-fd-size* i))
                  (base (* (aref *fs-fd-lba* i) fs-simplefs-sector))
                  (k (if (>= pos sz) 0 (min nbytes (- sz pos)))))
             (declare (type (unsigned-byte 32) i base) (type (unsigned-byte 64) pos sz k))
             (dotimes (j k)
               (setf (aref *fs-sfs-data* (+ base pos j)) (mem-read 8 (+ buf j))))
             (setf (aref *fs-fd-pos* i) (+ pos k))
             (when (/= nwrite 0) (mem-write 64 nwrite k))
             cell_ok))
          (t (let ((n (host-fs-write h buf (min nbytes #xFFFFFFFF))))
               (cond ((< n 0) (fs-host-error n))
                     (t (when (/= nwrite 0) (mem-write 64 nwrite n)) cell_ok)))))))

(deflv2 818 "sys_fs_lseek" ((fd u32) (offset s64) (whence u32) (pos u32))
  (let ((h (fs-host fd)))
    (cond ((< h 0) cell_ebadf)
          ((> whence cell_fs_seek_end) cell_einval)
          ((= pos 0) cell_efault)
          ((fs-disc-fd-p fd)
           (let* ((i (- fd fs-fd-base))
                  (p (+ offset (case whence
                                 (0 0)
                                 (1 (aref *fs-fd-pos* i))
                                 (t (aref *fs-fd-size* i))))))
             (cond ((< p 0) cell_einval)
                   (t (setf (aref *fs-fd-pos* i) p) (mem-write 64 pos p) cell_ok))))
          (t (let ((p (host-fs-seek h offset whence)))
               (cond ((< p 0) (fs-host-error p))
                     (t (mem-write 64 pos p) cell_ok)))))))

(defun fs-write-stat (sb mode size mtime)
  (declare (type (unsigned-byte 32) sb mode) (type (unsigned-byte 64) size)
           (type (signed-byte 64) mtime))
  (guest-fill sb (guest-sizeof cell-fs-stat) 0)
  (guest-set cell-fs-stat mode sb mode)
  (guest-set cell-fs-stat atime sb mtime)
  (guest-set cell-fs-stat mtime sb mtime)
  (guest-set cell-fs-stat ctime sb mtime)
  (guest-set cell-fs-stat size sb size)
  (guest-set cell-fs-stat blksize sb 4096))

(deflv2 808 "sys_fs_stat" ((path u32) (sb u32))
  (when (or (= path 0) (= sb 0)) (return-from hle cell_efault))
  (fs-with-path (path len err) path 0
    (unless (= (codec-flash-path path len) 0)
      (fs-write-stat sb (logior cell_fs_s_ifreg #o444) codec-image-size 0)
      (return-from hle cell_ok))
    (let ((font (flash-font path len)))
      (unless (or (= font 0) (flash-dump-has path len))
        (let ((size (flash-font-size (- font 1))))
          (when (< size 0) (return-from hle (flash-font-missing path len)))
          (fs-write-stat sb (logior cell_fs_s_ifreg #o444) size 0)
          (return-from hle cell_ok))))
    (when (/= err cell_ok) (return-from hle (fs-refusal err path len)))
    (let ((d (fs-disc-path path len)))
      (cond ((= d disc-not-found) (return-from hle cell_enoent))
            ((= d 0)
             (if (= *disc-dir* 1)
                 (fs-write-stat sb (logior cell_fs_s_ifdir #o555) 0 *disc-mtime*)
                 (fs-write-stat sb (logior cell_fs_s_ifreg #o444) *disc-size* *disc-mtime*))
             (return-from hle cell_ok))))
    (when (< (fs-simplefs-find path len) fs-simplefs-max)
      (fs-write-stat sb (logior cell_fs_s_ifreg #o666) fs-simplefs-sector 0)
      (return-from hle cell_ok))
    (let* ((r (host-fs-stat path len)) (ro (fs-on-flash path len))
           (tm (host-fs-mtime path len)) (mt (if (>= tm 0) tm 0)))
      (cond ((= r host-fs-eisdir) (fs-write-stat sb (logior cell_fs_s_ifdir (if ro #o555 #o777)) 0 mt) cell_ok)
            ((< r 0) (fs-host-error r))
            (t (fs-write-stat sb (logior cell_fs_s_ifreg (if ro #o444 #o666)) r mt) cell_ok)))))

(deflv2 809 "sys_fs_fstat" ((fd u32) (sb u32))
  (let ((h (fs-host fd)))
    (cond ((< h 0) cell_ebadf)
          ((= sb 0) cell_efault)
          ((fs-disc-fd-p fd)
           (let ((i (- fd fs-fd-base)))
             (fs-write-stat sb (logior cell_fs_s_ifreg (if (fs-read-only-fd-p fd) #o444 #o666))
                            (aref *fs-fd-size* i) (aref *fs-fd-mtime* i)))
           cell_ok)
          (t (let ((r (host-fs-size h)))
               (cond ((< r 0) (fs-host-error r))
                     (t (fs-write-stat sb (logior cell_fs_s_ifreg (if (fs-read-only-fd-p fd) #o444 #o666))
                                       r (aref *fs-fd-mtime* (- fd fs-fd-base)))
                        cell_ok)))))))

(deflv2 811 "sys_fs_mkdir" ((path u32) (mode s32))
  (when (= path 0) (return-from hle cell_efault))
  (fs-with-path (path len err) path 0
    (when (/= err cell_ok) (return-from hle (fs-refusal err path len)))
    (when (fs-on-flash path len) (return-from hle cell_erofs))
    (let ((r (host-fs-mkdir path len)))
      (if (< r 0) (fs-host-error r) cell_ok))))

;;; ---- cellFs (sys_fs) -------------------------------------------------------------

(defhle "sys_fs" "cellFsOpen" ((path u32) (flags s32) (fd u32) (arg u32) (size u64))
  (call-lv2 "sys_fs_open" cpu path flags fd #o666 arg size))
;; read-only only; libfs passes the SDATA option itself, whatever the caller's ARG ([RPCS3] Modules/cellFs.cpp)
(defhle "sys_fs" "cellFsSdataOpen" ((path u32) (flags s32) (fd u32) (arg u32) (size u64))
  (if (/= flags cell_fs_o_rdonly)
      cell_einval
      (fs-open path cell_fs_o_rdonly fd 2)))
(defhle "sys_fs" "cellFsClose" ((fd u32)) (call-lv2 "sys_fs_close" cpu fd))
(defhle "sys_fs" "cellFsRead" ((fd u32) (buf u32) (nbytes u64) (nread u32))
  (call-lv2 "sys_fs_read" cpu fd buf nbytes nread))
(defhle "sys_fs" "cellFsWrite" ((fd u32) (buf u32) (nbytes u64) (nwrite u32))
  (call-lv2 "sys_fs_write" cpu fd buf nbytes nwrite))
(defhle "sys_fs" "cellFsLseek" ((fd u32) (offset s64) (whence u32) (pos u32))
  (call-lv2 "sys_fs_lseek" cpu fd offset whence pos))
(defhle "sys_fs" "cellFsStat" ((path u32) (sb u32)) (call-lv2 "sys_fs_stat" cpu path sb))
(defhle "sys_fs" "cellFsFstat" ((fd u32) (sb u32)) (call-lv2 "sys_fs_fstat" cpu fd sb))
(defhle "sys_fs" "cellFsMkdir" ((path u32) (mode s32)) (call-lv2 "sys_fs_mkdir" cpu path mode))
(defhle "sys_fs" "cellFsUtime" ((path u32) (timep u32)) (call-lv2 "sys_fs_utime" cpu path timep))

(defhle-todo "sys_fs"
  "cellFsOpendir" "cellFsReaddir" "cellFsClosedir" "cellFsRename" "cellFsRmdir" "cellFsUnlink"
  "cellFsTruncate" "cellFsFtruncate" "cellFsChmod"
  "cellFsGetBlockSize" "cellFsFGetBlockSize")

;;; ---- I/O at an offset ----------------------------------------------------------------------
;;;; The file's own position is neither used nor moved: sys_fs_fcntl's 8000000A (read) and 8000000B (write), on a
;;;; structure the library fills. Its checks and answers are the firmware's libfs.sprx's ([PS3FS]): a descriptor
;;;; that is none is CELL_EBADF and a write from address 0 CELL_EFAULT, NDONE (when there is one) 0; an error of
;;;; the system call gives NDONE 0; else the I/O's own code and the bytes it moved.

(defun fs-at-offset (cpu op fd offset buf size ndone)
  (declare (type ppu cpu) (type (unsigned-byte 32) op fd buf ndone) (type (unsigned-byte 64) offset size))
  (let ((arg (+ (fs-scratch) #xB80)) (r cell_ebadf) (n 0))
    (declare (type (unsigned-byte 32) arg r) (type (unsigned-byte 64) n))
    (cond ((and (= op #x8000000B) (= buf 0)) (setq r cell_efault))
          ((and (>= fd 3) (<= fd 255))
           (guest-fill arg #x38 0)
           (mem-write 32 (+ arg 4) op)
           (mem-write 32 (+ arg #x10) fd)
           (mem-write 32 (+ arg #x14) buf)
           (mem-write 64 (+ arg #x18) offset)
           (mem-write 64 (+ arg #x20) size)
           (setq r (call-lv2 "sys_fs_fcntl" cpu fd op arg #x38))
           (when (= r cell_ok) (setq r (mem-read 32 (+ arg #x28)) n (mem-read 64 (+ arg #x30))))))
    (when (/= ndone 0) (mem-write 64 ndone n))
    r))

(defhle "sys_fs" "cellFsReadWithOffset" ((fd u32) (offset u64) (buf u32) (size u64) (nread u32))
  (fs-at-offset cpu #x8000000A fd offset buf size nread))
(defhle "sys_fs" "cellFsWriteWithOffset" ((fd u32) (offset u64) (buf u32) (size u64) (nwrite u32))
  (fs-at-offset cpu #x8000000B fd offset buf size nwrite))

;;; ---- asynchronous I/O ----------------------------------------------------------------------
;;;; cellFsAioRead and cellFsAioWrite queue a request, CellFsAio {u32 fd; u64 offset; u32 buf; u64 size;
;;;; u64 user_data}, for the AIO thread, which takes them in order: the I/O at the request's offset, the
;;;; file's own position kept, then func(aio, error, xid, size) on that thread. error is CELL_EBADF for a
;;;; descriptor that is none, a read of one open write-only or a write of one open read-only; the ids
;;;; count from 1. With no cellFsAioInit a request is CELL_ENXIO; cellFsAioCancel is CELL_EINVAL
;;;; ([RPCS3] cellFs.cpp and cellFs.h, fs_aio_thread; facts only). The AIO thread here is a PPU thread the
;;;; first request starts (priority 1000 and 64 KiB of stack, the kit's) and that ends when none is left;
;;;; one request's I/O is one HLE call, so no other call moves the file's position meanwhile. A request
;;;; with no CellFsAio, id or callback is CELL_EFAULT (the kit's: RPCS3 writes through them).

(defconstant fs-aio-max 64)
(declaim (type (simple-array (unsigned-byte 32) (64)) *fs-aio-ea* *fs-aio-func* *fs-aio-xid* *fs-aio-type*)
         (type (unsigned-byte 32) *fs-aio-init* *fs-aio-head* *fs-aio-count* *fs-aio-next-id* *fs-aio-thread*)
         (type (unsigned-byte 64) *fs-aio-size*))
(defparameter *fs-aio-ea* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *fs-aio-func* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *fs-aio-xid* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *fs-aio-type* (make-array 64 :element-type '(unsigned-byte 32) :initial-element 0)) ; 1 read, 2 write
(defparameter *fs-aio-init* 0)
(defparameter *fs-aio-head* 0)      ; the oldest request's slot
(defparameter *fs-aio-count* 0)     ; the requests waiting
(defparameter *fs-aio-next-id* 0)
(defparameter *fs-aio-thread* 0)    ; 1 while the AIO thread runs
(defparameter *fs-aio-size* 0)      ; the bytes the last request moved

(defun fs-aio-reset ()
  (setq *fs-aio-init* 0 *fs-aio-head* 0 *fs-aio-count* 0 *fs-aio-next-id* 0 *fs-aio-thread* 0 *fs-aio-size* 0))

(defun fs-aio-io (cpu aio type)
  "the I/O of the request at AIO (TYPE 1 read, 2 write) at its offset, the file's position kept -> CELL_OK
   or CELL_EBADF, *FS-AIO-SIZE* the bytes moved"
  (declare (type ppu cpu) (type (unsigned-byte 32) aio type))
  (let ((fd (mem-read 32 aio)) (w (+ (fs-scratch) #xBC0)))
    (declare (type (unsigned-byte 32) fd w))
    (setq *fs-aio-size* 0)
    (if (< (fs-host fd) 0)
        cell_ebadf
        (let ((acc (logand (aref *fs-fd-flags* (- fd fs-fd-base)) cell_fs_o_accmode)))
          (declare (type (unsigned-byte 32) acc))
          (if (or (and (= type 1) (= acc cell_fs_o_wronly)) (and (= type 2) (= acc cell_fs_o_rdonly)))
              cell_ebadf
              (progn
                (mem-write 64 w 0)
                (call-lv2 "sys_fs_lseek" cpu fd 0 cell_fs_seek_cur w)
                (let ((old (mem-read 64 w)))
                  (declare (type (unsigned-byte 64) old))
                  (call-lv2 "sys_fs_lseek" cpu fd (mem-read 64 (+ aio 8)) cell_fs_seek_set (+ w 8))
                  (mem-write 64 w 0)
                  (if (= type 1)
                      (call-lv2 "sys_fs_read" cpu fd (mem-read 32 (+ aio 16)) (mem-read 64 (+ aio 24)) w)
                      (call-lv2 "sys_fs_write" cpu fd (mem-read 32 (+ aio 16)) (mem-read 64 (+ aio 24)) w))
                  (setq *fs-aio-size* (mem-read 64 w))
                  (call-lv2 "sys_fs_lseek" cpu fd old cell_fs_seek_set (+ w 8))
                  cell_ok)))))))

;; The AIO thread's entry, and where each callback returns: the next request's I/O and callback, or the
;; thread's end when none is left
(defhle "sys_fs" "_xspe_fs_aio_thread" ((arg u64))
  (:returns void)
  (if (= *fs-aio-count* 0)
      (progn (setq *fs-aio-thread* 0)
             (setf (hle-gpr cpu 3) 0
                   (ppu-npc cpu) (hle-thunk-address (hle-index "sysPrxForUser" "sys_ppu_thread_exit"))))
      (let* ((s *fs-aio-head*) (aio (aref *fs-aio-ea* s)) (func (aref *fs-aio-func* s))
             (xid (aref *fs-aio-xid* s)) (e (fs-aio-io cpu aio (aref *fs-aio-type* s))))
        (declare (type (unsigned-byte 32) s aio func xid e))
        (setq *fs-aio-head* (mod (+ s 1) fs-aio-max) *fs-aio-count* (- *fs-aio-count* 1))
        (hle-tail-call cpu func (hle-thunk-address (hle-index "sys_fs" "_xspe_fs_aio_thread"))
                       aio (wrap 64 (sext 32 e)) xid *fs-aio-size*))))

(defun fs-aio-queue (cpu aio id func type)
  "queue the request at AIO (TYPE 1 read, 2 write), its id written at ID -> the call's answer"
  (declare (type ppu cpu) (type (unsigned-byte 32) aio id func type))
  (cond
    ((= *fs-aio-init* 0) cell_enxio)
    ((or (= aio 0) (= id 0) (= func 0)) cell_efault)
    ((>= *fs-aio-count* fs-aio-max)
     (lib:say 1 "fs: an AIO request with " (udec *fs-aio-count*) " waiting, the kit's " (udec fs-aio-max)
              " at most: CELL_EBUSY")
     cell_ebusy)
    (t
     (when (= *fs-aio-thread* 0)
       (let ((param (+ (fs-scratch) #xBD0)) (tid (+ (fs-scratch) #xBD8)) (tls (tls-alloc)))
         (declare (type (unsigned-byte 32) param tid tls))
         (guest-set ppu-thread-param entry param (hle-opd-address (hle-index "sys_fs" "_xspe_fs_aio_thread")))
         (guest-set ppu-thread-param tls param (tls-r13 tls))
         (let ((r (call-lv2 "_sys_ppu_thread_create" cpu tid param 0 0 1000 #x10000 0 0)))
           (declare (type (unsigned-byte 32) r))
           (when (/= r cell_ok)
             (when (/= tls 0) (tls-free (tls-r13 tls)))
             (lib:say 1 "fs: the AIO thread could not be made (" (hex r 8) "), the request answers it")
             (return-from fs-aio-queue r))
           (call-lv2 "sys_ppu_thread_start" cpu (mem-read 64 tid))
           (setq *fs-aio-thread* 1))))
     (let ((s (mod (+ *fs-aio-head* *fs-aio-count*) fs-aio-max)))
       (declare (type (unsigned-byte 32) s))
       (setq *fs-aio-next-id* (+ *fs-aio-next-id* 1) *fs-aio-count* (+ *fs-aio-count* 1))
       (setf (aref *fs-aio-ea* s) aio (aref *fs-aio-func* s) func (aref *fs-aio-xid* s) *fs-aio-next-id*
             (aref *fs-aio-type* s) type)
       (mem-write 32 id *fs-aio-next-id*)
       cell_ok))))

(defhle "sys_fs" "cellFsAioInit" ((mount-point u32))
  (if (= mount-point 0) cell_efault (progn (setq *fs-aio-init* 1) cell_ok)))

(defhle "sys_fs" "cellFsAioFinish" ((mount-point u32))
  (if (= mount-point 0) cell_efault (progn (setq *fs-aio-init* 0) cell_ok)))

(defhle "sys_fs" "cellFsAioRead" ((aio u32) (id u32) (func u32))
  (fs-aio-queue cpu aio id func 1))

(defhle "sys_fs" "cellFsAioWrite" ((aio u32) (id u32) (func u32))
  (fs-aio-queue cpu aio id func 2))

(defhle "sys_fs" "cellFsAioCancel" ((id s32))
  cell_einval)

;;; ---- fsync and free space ----------------------------------------------------------
;;;; As RPCS3's sys_fs.cpp and cellFs.cpp read them [RPCS3] (facts only):
;;;; fsync wants a descriptor open for writing; cellFsGetFreeSize asks
;;;; LV2 (fcntl 0xC0000002) for /dev_hdd0, 40 GiB less a byte in 4 KiB
;;;; blocks, and sys_fs_disk_free for the other devices: /dev_hdd1 2 GiB
;;;; less a sector in its 32 KiB blocks, a USB device 40 GiB less a
;;;; sector in 4 KiB blocks, the disc none (CELL_ENOTDIR), /app_home no
;;;; answer (CELL_ENOTSUP). Writes reach the host at once (write(2)), so
;;;; there is nothing to sync.

(deflv2 820 "sys_fs_fsync" ((fd u32))
  (if (or (< (fs-host fd) 0)
          (= (logand (aref *fs-fd-flags* (- fd fs-fd-base)) cell_fs_o_accmode) cell_fs_o_rdonly))
      cell_ebadf
      cell_ok))

(deflv2 815 "sys_fs_utime" ((path u32) (timep u32))
  (when (or (= path 0) (= timep 0)) (return-from hle cell_efault))
  (fs-with-path (path len err) path 0
    (when (/= err cell_ok) (return-from hle (fs-refusal err path len)))
    (when (fs-on-flash path len) (return-from hle cell_erofs))
    (let ((st (host-fs-stat path len)))
      (if (and (< st 0) (/= st host-fs-eisdir)) (fs-host-error st) cell_ok))))

(deflv2 816 "sys_fs_access" ((path u32) (mode s32))
  (when (= path 0) (return-from hle cell_efault))
  cell_ok)

;; sys_fs_fcntl (817): extended file/filesystem operations ([RPCS3] lv2/sys_fs.cpp, facts only).
(deflv2 817 "sys_fs_fcntl" ((fd u32) (op u32) (arg u32) (size u32))
  (cond
    ;; Raw device seek (op=3, size>=0x10: {u64 offset, u32 whence}) and read
    ;; (op=4, size>=0x38: out u64 nread at +0x18, u32 buf at +0x28, u32 len at +0x30)
    ;; used by libfs_utility_init (fsck_ufs) on an open mount directory descriptor.
    ((and (= op 3) (>= fd 128) (< (- fd 128) 8))
     (cond ((= arg 0) cell_efault)
           ((< size #x10) cell_einval)
           (t (let* ((slot (- fd 128))
                     (off (mem-read 64 arg))
                     (whence (mem-read 32 (+ arg 8)))
                     (cur (aref *fs-dir-raw-pos* slot))
                     (next (cond ((= whence cell_fs_seek_set) off)
                                 ((= whence cell_fs_seek_cur) (wrap 64 (+ cur off)))
                                 ((= whence cell_fs_seek_end) (wrap 64 (+ #x4000000 off)))
                                 (t cur))))
                (declare (type (unsigned-byte 32) slot whence) (type (unsigned-byte 64) off cur next))
                (setf (aref *fs-dir-raw-pos* slot) next)
                cell_ok))))
    ((and (= op 4) (>= fd 128) (< (- fd 128) 8))
     (cond ((= arg 0) cell_efault)
           ((< size #x38) cell_einval)
           (t (let* ((slot (- fd 128))
                     (pos (aref *fs-dir-raw-pos* slot))
                     (buf (mem-read 32 (+ arg #x28)))
                     (len (min (mem-read 32 (+ arg #x30)) #x100000)))
                (declare (type (unsigned-byte 32) slot buf len) (type (unsigned-byte 64) pos))
                (when (and (/= buf 0) (> len 0))
                  (guest-fill buf len 0)
                  (fs-ufs2-fill-superblock buf pos len))
                (setf (aref *fs-dir-raw-pos* slot) (wrap 64 (+ pos len)))
                (mem-write 64 (+ arg #x18) len)
                cell_ok))))
    ((= op #x80000004)
     (cond ((> size 4) cell_einval)
           ((= arg 0) cell_efault)
           (t (mem-write 32 arg 0) cell_ok)))
    ((or (= op #x80000006) (= op #x80000007) (= op #x80000008))
     cell_ok)
    ((or (= op #x8000000A) (= op #x8000000B))
     (when (< size #x38) (return-from hle cell_einval))
     (when (= arg 0) (return-from hle cell_efault))
     (if (< (fs-host fd) 0)
         cell_ebadf
         (let ((acc (logand (aref *fs-fd-flags* (- fd fs-fd-base)) cell_fs_o_accmode))
               (w (+ (fs-scratch) #xBE0)))
           (declare (type (unsigned-byte 32) acc w))
           (cond ((and (= op #x8000000A) (= acc cell_fs_o_wronly)) cell_ebadf)
                 ((and (= op #x8000000B) (= acc cell_fs_o_rdonly)) cell_ebadf)
                 ((and (= op #x8000000B) (fs-read-only-fd-p fd)) cell_erofs)
                 (t
                  (mem-write 64 w 0)
                  (call-lv2 "sys_fs_lseek" cpu fd 0 cell_fs_seek_cur w)
                  (let ((old (mem-read 64 w))
                        (buf (mem-read 32 (+ arg #x14)))
                        (off (mem-read 64 (+ arg #x18)))
                        (nbytes (mem-read 64 (+ arg #x20)))
                        (r cell_ok))
                    (declare (type (unsigned-byte 64) old off nbytes) (type (unsigned-byte 32) buf r))
                    (call-lv2 "sys_fs_lseek" cpu fd off cell_fs_seek_set (+ w 8))
                    (mem-write 64 w 0)
                    (setq r (if (= op #x8000000A)
                                (call-lv2 "sys_fs_read" cpu fd buf nbytes w)
                                (call-lv2 "sys_fs_write" cpu fd buf nbytes w)))
                    (mem-write 32 (+ arg #x28) r)
                    (mem-write 64 (+ arg #x30) (mem-read 64 w))
                    (call-lv2 "sys_fs_lseek" cpu fd old cell_fs_seek_set (+ w 8))
                    cell_ok))))))
    ((= op #xC0000002)
     (when (= arg 0) (return-from hle cell_efault))
     (mem-write 32 (+ arg #x18) cell_ok)
     (mem-write 32 (+ arg #x1C) 4096)
     (mem-write 64 (+ arg #x20) (floor (- (* 40 1024 1024 1024) 1) 4096))
     cell_ok)
    ((= op #xC0000006)
     (when (= arg 0) (return-from hle cell_efault))
     (mem-write 32 (+ arg #x18) cell_enotsup)
     (mem-write 32 (+ arg #x1C) 0)
     cell_ok)
    ((= op #xC0000008)
     (when (and (/= arg 0) (>= size #x24)) (mem-write 32 (+ arg #x20) cell_ok))
     cell_ok)
    ((= op #xE0000017)
     (when (and (/= arg 0) (>= size #x24)) (mem-write 32 (+ arg #x20) cell_ok))
     cell_ok)
    (t
     (lib:say 2 "fs: sys_fs_fcntl fd=" (hex fd 8) " op=" (hex op 8) " size=" (hex size 8))
     cell_ok)))

(deflv2 819 "sys_fs_fdatasync" ((fd u32))
  (call-lv2 "sys_fs_fsync" cpu fd))

(deflv2 821 "sys_fs_fget_block_size" ((fd u32) (sector-size u32) (block-size u32) (arg4 u32) (out-flags u32))
  (if (< (fs-host fd) 0)
      cell_ebadf
      (progn
        (when (/= sector-size 0) (mem-write 64 sector-size 512))
        (when (/= block-size 0) (mem-write 64 block-size 4096))
        (when (/= arg4 0) (mem-write 64 arg4 512))
        (when (/= out-flags 0) (mem-write 32 out-flags (aref *fs-fd-flags* (- fd fs-fd-base))))
        cell_ok)))

(deflv2 822 "sys_fs_get_block_size" ((path u32) (sector-size u32) (block-size u32) (arg4 u32))
  (when (= path 0) (return-from hle cell_efault))
  (fs-with-path (path len err) path 0
    (when (/= err cell_ok) (return-from hle (fs-refusal err path len)))
    (when (/= sector-size 0) (mem-write 64 sector-size 512))
    (when (/= block-size 0) (mem-write 64 block-size (if (fs-under-mount path len "/dev_hdd1") 32768 4096)))
    (when (/= arg4 0) (mem-write 64 arg4 512))
    cell_ok))

(deflv2 835 "sys_fs_chown" ((path u32) (uid s32) (gid s32))
  (when (= path 0) (return-from hle cell_efault))
  cell_ok)

(deflv2 837 "sys_fs_mount" ((dev-name u32) (fs-type u32) (path u32) (unk1 s32) (prot s32) (unk2 s32) (str1 u32) (str-len u32))
  (when (or (= dev-name 0) (= fs-type 0) (= path 0)) (return-from hle cell_efault))
  (unless (process-root-p) (return-from hle cell_eperm))
  (let ((dlen (guest-strnlen dev-name 64))
        (flen (guest-strnlen fs-type 32)))
    (declare (type (unsigned-byte 32) dlen flen))
    (fs-with-path (np nlen nerr) path 0
      (lib:say 1 "fs: sys_fs_mount " (text dev-name dlen)
               " (" (text fs-type flen) ") -> "
               (text np nlen))
      (when (and (not (and (= dlen 25) (guest-bytes= dev-name "CELL_FS_IOS:BUILTIN_FLASH")))
                 (< (fs-mnt-find-dev dev-name dlen) fs-mnt-max))
        (return-from hle cell_ebusy))
      (when (< (fs-mnt-find-path np nlen) fs-mnt-max)
        (return-from hle cell_eexist))
      ;; ensure the writable backing directory exists under the sandbox root
      (when (and (> nlen 1) (or (fs-under-a-mount np nlen) (fs-under-vsh-mount np nlen))
                 (not (fs-under-mount np nlen "/dev_flash")))
        (host-fs-mkdir np nlen))
      (fs-mnt-add np nlen fs-type flen dev-name dlen (if (= prot 0) 1 0))
      ;; CELL_FS_SIMPLEFS mounts a raw partition as a 512-byte regular file at its mount path until unmount
      (when (and (= flen 16) (guest-bytes= fs-type "CELL_FS_SIMPLEFS") (= nerr cell_ok))
        (let ((mid (fs-simplefs-mount-id np nlen)))
          (when (/= mid 0)
            (let ((slot (fs-simplefs-find np nlen)))
              (when (= slot fs-simplefs-max)
                (dotimes (i fs-simplefs-max)
                  (when (and (= slot fs-simplefs-max) (= (aref *fs-sfs-used* i) 0)) (setq slot i))))
              (when (< slot fs-simplefs-max)
                (setf (aref *fs-sfs-used* slot) 1 (aref *fs-sfs-mount* slot) mid)
                (dotimes (k fs-simplefs-sector)
                  (setf (aref *fs-sfs-data* (+ (* slot fs-simplefs-sector) k)) 0)))))))))
  cell_ok)

(deflv2 838 "sys_fs_unmount" ((path u32) (unk1 s32) (force s32))
  (when (= path 0) (return-from hle cell_efault))
  (unless (process-root-p) (return-from hle cell_eperm))
  (fs-with-path (np nlen nerr) path 0
    (lib:say 1 "fs: sys_fs_unmount " (text np nlen))
    (let ((mslot (fs-mnt-find-path np nlen)))
      (when (= mslot fs-mnt-max) (return-from hle cell_einval))
      (setf (aref *fs-mnt-used* mslot) 0))
    (when (= nerr cell_ok)
      (let ((slot (fs-simplefs-find np nlen)))
        (when (< slot fs-simplefs-max)
          (setf (aref *fs-sfs-used* slot) 0 (aref *fs-sfs-mount* slot) 0)))))
  cell_ok)

(deflv2 839 "sys_fs_sync" ((dir u32))
  cell_ok)

(deflv2 847 "sys_fs_truncate2" ((path u32) (size u64))
  (if (= path 0) cell_efault cell_ok))

(defhle "sys_fs" "cellFsFsync" ((fd u32)) (call-lv2 "sys_fs_fsync" cpu fd))

(defconstant cell_fs_max_mp_length 31)

(defun fs-device-len (path len)
  "the length of PATH's first component with its leading slash: 9 for /dev_hdd1/a"
  (declare (type (unsigned-byte 32) path len))
  (let ((n 1))
    (declare (type (unsigned-byte 32) n))
    (loop while (and (< n len) (/= (mem-read 8 (+ path n)) ascii-slash)) do (setq n (+ n 1)))
    n))

;; T when the LEN-byte device name at EA is exactly the string literal S
(defmacro fs-device= (ea len s)
  `(and (= ,len ,(length s)) (guest-bytes= ,ea ,s)))

(deflv2 840 "sys_fs_disk_free" ((path u32) (total-free u32) (avail-free u32))
  (when (= path 0) (return-from hle cell_efault))
  (let ((len (guest-strnlen path cell_fs_max_fs_path_length)))
    (cond ((= len 0) cell_einval)
          ((and (= len 1) (= (mem-read 8 path) ascii-slash)) cell_enotsup)
          ((> len cell_fs_max_mp_length) cell_enametoolong)
          ((or (/= (mem-read 8 path) ascii-slash) (= (mem-read 8 (+ path 1)) ascii-slash)) cell_einval)
          (t
           (let ((n (fs-device-len path len)) (free 0))
             (declare (type (unsigned-byte 32) n) (type (unsigned-byte 64) free))
             (cond ((fs-device= path n "/dev_hdd0") (setq free (- (* 40 1024 1024 1024) 4096)))
                   ((fs-device= path n "/dev_hdd1") (setq free (- #x80000000 32768)))
                   ((fs-device= path n "/dev_usb000") (setq free (- (* 40 1024 1024 1024) 4096)))
                   ((or (fs-device= path n "/dev_flash2") (fs-device= path n "/dev_flash3"))
                    (setq free (* 16 1024 1024)))
                   ((fs-device= path n "/dev_flash") (setq free 0))
                   ((fs-device= path n "/dev_bdvd") (return-from hle cell_enotdir))
                   ((fs-device= path n "/app_home") (return-from hle cell_enotsup))
                   (t (return-from hle cell_einval)))
             (when (/= total-free 0) (mem-write 64 total-free free))
             (when (/= avail-free 0) (mem-write 64 avail-free free))
             cell_ok)))))

;; CellFsMountInfo (0x94 bytes): mount_path[0x20], filesystem[0x20], dev_name[0x40], unk[5] (u32 each)
(defconstant cell-fs-mount-info-size #x94)

(defun fs-mnt-count ()
  (let ((n 0))
    (declare (type (unsigned-byte 32) n))
    (dotimes (i fs-mnt-max n)
      (when (/= (aref *fs-mnt-used* i) 0) (setq n (+ n 1))))))

(deflv2 841 "sys_fs_get_mount_info_size" ((len u32))
  (if (= len 0)
      cell_efault
      (progn (mem-write 64 len (fs-mnt-count)) cell_ok)))

(deflv2 842 "sys_fs_get_mount_info" ((info u32) (len u64) (out-len u32))
  (when (or (= info 0) (= out-len 0)) (return-from hle cell_efault))
  (let ((written 0))
    (declare (type (unsigned-byte 64) written))
    (dotimes (i fs-mnt-max)
      (when (and (/= (aref *fs-mnt-used* i) 0) (< written len))
        (let ((e (wrap 32 (+ info (* (wrap 32 written) cell-fs-mount-info-size)))))
          (guest-fill e cell-fs-mount-info-size 0)
          (dotimes (k (aref *fs-mnt-mp-len* i))
            (mem-write 8 (+ e k) (aref *fs-mnt-mp* (+ (* i 32) k))))
          (dotimes (k (aref *fs-mnt-fs-len* i))
            (mem-write 8 (+ e #x20 k) (aref *fs-mnt-fs* (+ (* i 32) k))))
          (dotimes (k (aref *fs-mnt-dev-len* i))
            (mem-write 8 (+ e #x40 k) (aref *fs-mnt-dev* (+ (* i 64) k))))
          (when (/= (aref *fs-mnt-ro* i) 0)
            (mem-write 32 (+ e #x90) #x10000000))
          (setq written (+ written 1)))))
    (mem-write 64 out-len written)
    cell_ok))

(defhle "sys_fs" "cellFsGetFreeSize" ((path u32) (block-size u32) (block-count u32))
  (when (or (= path 0) (= block-size 0) (= block-count 0)) (return-from hle cell_efault))
  (mem-write 32 block-size 0)
  (mem-write 64 block-count 0)
  (let ((len (guest-strnlen path cell_fs_max_fs_path_length)))
    (when (fs-under-mount path len "/dev_hdd0")
      (mem-write 32 block-size 4096)
      (mem-write 64 block-count (floor (- (* 40 1024 1024 1024) 1) 4096))
      (return-from hle cell_ok))
    (cond ((= len 0) cell_einval)
          ((and (= len 1) (= (mem-read 8 path) ascii-slash)) cell_enotsup)
          ((> len cell_fs_max_mp_length) cell_enametoolong)
          ((or (/= (mem-read 8 path) ascii-slash) (= (mem-read 8 (+ path 1)) ascii-slash)) cell_einval)
          (t
           (let ((n (fs-device-len path len)))
             (cond ((fs-device= path n "/dev_hdd1")
                    (mem-write 32 block-size 32768)
                    (mem-write 64 block-count (floor (- #x80000000 512) 32768))
                    cell_ok)
                   ((fs-device= path n "/dev_usb000")
                    (mem-write 32 block-size 4096)
                    (mem-write 64 block-count (floor (- (* 40 1024 1024 1024) 512) 4096))
                    cell_ok)
                   ((fs-device= path n "/dev_bdvd") cell_enotdir)
                   ((fs-device= path n "/app_home") cell_enotsup)
                   (t cell_einval)))))))
