;;;; fsdir.lisp - directories, unlink, rename, rmdir (LV2 sys_fs + cellFs); host interfaces.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The host side follows hosts.lisp: guest paths resolved and checked by fs-with-path,
;;;; mapped by the host below its sandbox root, negative results HOST-FS-
;;;; codes. Directories are listed by index (stateless on the host): entry I
;;;; of the directory's entries sorted by name, without "." and "..".

(in-package :sys.ps3.lv2)

(defconstant host-fs-enotempty -9)
(defconstant host-fs-dirent-dir #x10000)   ; host-fs-dirent: the entry is a directory

;;; ---- host interfaces ------------------------------------------------------------

;; remove the file PATH (not a directory) -> 0 or an error
(defhost host-fs-unlink ((path u32) (len u32)) s32
  (let ((p (ref-guest-string path len)))
    (cond ((gethash p *ref-fs-dirs*) host-fs-eisdir)
          ((gethash p *ref-fs-files*) (remhash p *ref-fs-files*) 0)
          (t host-fs-enoent))))

(defun ref-prefix-p (pre s)
  "Reference only: T when the string S starts with PRE and is longer"
  (and (> (length s) (length pre)) (string= pre (subseq s 0 (length pre)))))

(defun ref-fs-children (p)
  "Reference only: the names directly below the directory P, sorted"
  (let ((names nil) (pre (concatenate 'string p "/")))
    (flet ((add (k)
             (when (and (ref-prefix-p pre k) (not (find #\/ (subseq k (length pre)))))
               (push (subseq k (length pre)) names))))
      (maphash (lambda (k v) (declare (ignore v)) (add k)) *ref-fs-files*)
      (maphash (lambda (k v) (declare (ignore v)) (add k)) *ref-fs-dirs*))
    (sort names #'string<)))

;; remove the empty directory PATH -> 0 or an error
(defhost host-fs-rmdir ((path u32) (len u32)) s32
  (let ((p (ref-guest-string path len)))
    (cond ((gethash p *ref-fs-files*) host-fs-enotdir)
          ((not (gethash p *ref-fs-dirs*)) host-fs-enoent)
          ((ref-fs-children p) host-fs-enotempty)
          (t (remhash p *ref-fs-dirs*) 0))))

;; rename FROM to TO (a file replaces a file; a directory moves with its
;; contents) -> 0 or an error
(defhost host-fs-rename ((from u32) (flen u32) (to u32) (tlen u32)) s32
  (let ((f (ref-guest-string from flen)) (d (ref-guest-string to tlen)))
    (cond
      ((not (gethash (ref-fs-parent d) *ref-fs-dirs*)) host-fs-enoent)
      ((gethash f *ref-fs-files*)
       (if (gethash d *ref-fs-dirs*)
           host-fs-eisdir
           (let ((v (gethash f *ref-fs-files*)))
             (remhash f *ref-fs-files*)
             (setf (gethash d *ref-fs-files*) v)
             0)))
      ((gethash f *ref-fs-dirs*)
       (cond ((gethash d *ref-fs-files*) host-fs-enotdir)
             ((and (gethash d *ref-fs-dirs*) (ref-fs-children d)) host-fs-enotempty)
             (t
              (let ((pre (concatenate 'string f "/")) (moves nil))
                (dolist (table (list *ref-fs-files* *ref-fs-dirs*))
                  (maphash (lambda (k v)
                             (when (or (string= k f) (ref-prefix-p pre k))
                               (push (list table k v) moves)))
                           table))
                (dolist (m moves)
                  (remhash (second m) (first m)))
                (dolist (m moves)
                  (setf (gethash (concatenate 'string d (subseq (second m) (length f))) (first m))
                        (third m)))
                0))))
      (t host-fs-enoent))))

;; entry INDEX of the directory PATH: its name is written at guest NAME (at
;; most MAX bytes, no NUL) -> the name's length, plus HOST-FS-DIRENT-DIR for
;; a directory; HOST-FS-ENOENT past the last entry
(defhost host-fs-dirent ((path u32) (len u32) (index u32) (name u32) (max u32)) s32
  (let ((p (ref-guest-string path len)))
    (cond
      ((gethash p *ref-fs-files*) host-fs-enotdir)
      ((not (gethash p *ref-fs-dirs*)) host-fs-enoent)
      (t
       (let ((n (nth index (ref-fs-children p))))
         (if (null n)
             host-fs-enoent
             (let ((k (min max (length n))))
               (dotimes (i k) (mem-write 8 (+ name i) (char-code (char n i))))
               (+ k (if (gethash (concatenate 'string p "/" n) *ref-fs-dirs*) host-fs-dirent-dir 0)))))))))

;; cut or extend (with zeros) the open file H to SIZE bytes -> 0 or an
;; error (HOST-FS-EBADF when H was opened read-only)
(defhost host-fs-ftruncate ((h u32) (size u64)) s32
  (let ((e (ref-fs-handle h)))
    (if (or (null e) (= (logand (aref e 2) 3) 0))
        host-fs-ebadf
        (let* ((old (gethash (aref e 0) *ref-fs-files*))
               (v (make-array size :element-type '(unsigned-byte 8) :initial-element 0)))
          (replace v old)
          (setf (gethash (aref e 0) *ref-fs-files*) v)
          0))))

;; the date the host gives the files and directories the guest changes,
;; seconds since the Unix epoch, asked by the resolute through fs_clock below;
;; below 0 the host's own times stand. Reference: nothing to give it to
(defhost host-fs-guest-time ((seconds s64)) nil
  (declare (ignore seconds))
  nil)

;; the resolute's fs_clock: on the deterministic scheduler a file the guest
;; changes takes the guest's date (*clock-epoch* and the virtual clock), so
;; its time (host-fs-mtime: the save data's times) reads the same in every
;; run; on host threads the host's own time stands
(define-entry fs-clock-entry "fs_clock" ()
  (unless (sched-host-mode-p)
    (host-fs-guest-time (floor (+ *clock-epoch* (clock-now)) 1000000)))
  nil)

;;; ---- guest path scratch -----------------------------------------------------------
;;;; HLE libraries build guest paths (save data, game data) in a scratch
;;;; area of the HLE arena before handing them to the host.

(defconstant fs-scratch-size #x1000)
(declaim (type (unsigned-byte 32) *fs-scratch*))
(defparameter *fs-scratch* 0)

(defun fs-scratch ()
  "the address of the HLE's path scratch area (4 KiB: four 1 KiB paths)"
  (when (= *fs-scratch* 0) (setq *fs-scratch* (hle-alloc fs-scratch-size 16)))
  *fs-scratch*)

;; append the string literal S at EA + POS -> the new position
(defmacro fs-put-literal (ea pos s)
  (let ((e (gensym "EA")) (p (gensym "POS")))
    `(let ((,e ,ea) (,p ,pos))
       ,@(loop for c across s for k from 0
               collect `(mem-write 8 (+ ,e ,p ,k) ,(char-code c)))
       (+ ,p ,(length s)))))

(defun fs-put-string (ea pos src max)
  "append the NUL-terminated guest string at SRC (at most MAX bytes) at EA + POS
   -> the new position"
  (declare (type (unsigned-byte 32) ea pos src max))
  (let ((n (guest-strnlen src max)))
    (guest-copy (+ ea pos) src n)
    (+ pos n)))

;;; ---- unlink, rename, rmdir ----------------------------------------------------------

(deflv2 814 "sys_fs_unlink" ((path u32))
  (when (= path 0) (return-from hle cell_efault))
  (fs-with-path (path len err) path 0
    (when (/= err cell_ok) (return-from hle (fs-refusal err path len)))
    (when (fs-on-flash path len) (return-from hle cell_erofs))
    (let ((r (host-fs-unlink path len)))
      (if (< r 0) (fs-host-error r) cell_ok))))

(deflv2 813 "sys_fs_rmdir" ((path u32))
  (when (= path 0) (return-from hle cell_efault))
  (fs-with-path (path len err) path 0
    (when (/= err cell_ok) (return-from hle (fs-refusal err path len)))
    (when (fs-on-flash path len) (return-from hle cell_erofs))
    (let ((r (host-fs-rmdir path len)))
      (cond ((= r host-fs-enotempty) cell_enotempty)
            ((< r 0) (fs-host-error r))
            (t cell_ok)))))

(defun fs-there-p (st)
  "whether ST, HOST-FS-STAT's answer for a path, says that something is there"
  (declare (type s64 st))
  (or (>= st 0) (= st host-fs-eisdir)))

;; a name that is taken is refused: a PS3 of 4.92 answers EEXIST for a file onto a file (tests/lv2/probe.c, 2026-12-22),
;; and [RPCS3] for whatever is there (sys_fs.cpp, facts only)
(deflv2 812 "sys_fs_rename" ((from u32) (to u32))
  (when (or (= from 0) (= to 0)) (return-from hle cell_efault))
  (fs-with-path (from flen e1) from 0
    (fs-with-path (to tlen e2) to 1
      (cond ((/= e1 cell_ok) (fs-refusal e1 from flen))
            ((/= e2 cell_ok) (fs-refusal e2 to tlen))
            ((or (fs-on-flash from flen) (fs-on-flash to tlen)) cell_erofs)
            ((and (fs-there-p (host-fs-stat from flen)) (fs-there-p (host-fs-stat to tlen))) cell_eexist)
            (t (let ((r (host-fs-rename from flen to tlen)))
                 (cond ((= r host-fs-enotempty) cell_enotempty)
                       ((< r 0) (fs-host-error r))
                       (t cell_ok))))))))

(deflv2 832 "sys_fs_ftruncate" ((fd u32) (size u64))
  (let ((h (fs-host fd)))
    (cond ((< h 0) cell_ebadf)
          ((fs-read-only-fd-p fd) cell_ebadf)
          (t (let ((r (host-fs-ftruncate h size)))
               (if (< r 0) (fs-host-error r) cell_ok))))))

(deflv2 831 "sys_fs_truncate" ((path u32) (size u64))
  (when (= path 0) (return-from hle cell_efault))
  (fs-with-path (path len err) path 0
    (when (/= err cell_ok) (return-from hle (fs-refusal err path len)))
    (when (fs-on-flash path len) (return-from hle cell_erofs))
    (let ((h (host-fs-open path len cell_fs_o_wronly)))
      (if (< h 0)
          (fs-host-error h)
          (let ((r (host-fs-ftruncate h size)))
            (host-fs-close h)
            (if (< r 0) (fs-host-error r) cell_ok))))))

;; Permissions are not modelled on the sandboxed host tree: check the path and
;; existence, refuse read-only /dev_flash, and answer CELL_OK.
(deflv2 834 "sys_fs_chmod" ((path u32) (mode s32))
  (when (= path 0) (return-from hle cell_efault))
  (fs-with-path (path len err) path 0
    (when (/= err cell_ok) (return-from hle (fs-refusal err path len)))
    (when (fs-on-flash path len) (return-from hle cell_erofs))
    (let ((st (host-fs-stat path len)))
      (if (fs-there-p st) cell_ok (fs-host-error st)))))

;;; ---- directories ------------------------------------------------------------------
;;;; A directory descriptor (fs-dir-base + slot) keeps its path in the
;;;; scratch of its slot and the index of the next entry. Readdir returns
;;;; "." and ".." first, as LV2 does, then the host's entries.

(defconstant fs-dir-base 128)
(defconstant fs-dir-max 8)
(defconstant cell_fs_type_directory 1)
(defconstant cell_fs_type_regular 2)
(defconstant cell_fs_max_fs_file_name_length 255)

(define-guest-struct cell-fs-dirent
  (d-type u8) (d-namlen u8) (d-name u8 256))

;; CellFsDirectoryEntry: CellFsStat (52 bytes) + CellFsDirent (258 bytes) + 2 bytes pad = 312 bytes
;; ([RPCS3] Emu/Cell/Modules/cellFs.cpp, lv2/sys_fs.h, facts only).
(define-guest-struct cell-fs-dir-entry (:pack 4)
  (mode s32) (uid s32) (gid s32) (atime s64) (mtime s64) (ctime s64) (size u64) (blksize u64)
  (d-type u8) (d-namlen u8) (d-name u8 256) (pad u16))

(declaim (type (simple-array (unsigned-byte 32) (8)) *fs-dir-path* *fs-dir-len* *fs-dir-next*
               *fs-dir-lba* *fs-dir-size*)
         (type (simple-array (unsigned-byte 8) (8)) *fs-dir-open* *fs-dir-disc*))
(defparameter *fs-dir-path* (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *fs-dir-len* (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *fs-dir-next* (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *fs-dir-lba* (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *fs-dir-size* (make-array 8 :element-type '(unsigned-byte 32) :initial-element 0))
(defparameter *fs-dir-open* (make-array 8 :element-type '(unsigned-byte 8) :initial-element 0))
(defparameter *fs-dir-disc* (make-array 8 :element-type '(unsigned-byte 8) :initial-element 0))

(defun fsdir-reset ()
  (setq *fs-scratch* 0)
  (dotimes (i fs-dir-max)
    (setf (aref *fs-dir-path* i) 0 (aref *fs-dir-len* i) 0
          (aref *fs-dir-next* i) 0 (aref *fs-dir-lba* i) 0 (aref *fs-dir-size* i) 0
          (aref *fs-dir-open* i) 0 (aref *fs-dir-disc* i) 0)))

(defun fs-dir-slot (fd)
  "the slot of directory descriptor FD, or -1"
  (declare (type (unsigned-byte 32) fd))
  (if (and (>= fd fs-dir-base) (< (- fd fs-dir-base) fs-dir-max)
           (/= (aref *fs-dir-open* (- fd fs-dir-base)) 0))
      (- fd fs-dir-base)
      -1))

(deflv2 805 "sys_fs_opendir" ((path u32) (fd u32))
  (when (or (= path 0) (= fd 0)) (return-from hle cell_efault))
  (fs-with-path (path len err) path 0
    (when (/= err cell_ok) (return-from hle (fs-refusal err path len)))
    (let ((disc 0) (dlba 0) (dsize 0))
      (declare (type (unsigned-byte 8) disc) (type (unsigned-byte 32) dlba dsize))
      (let ((d (fs-disc-path path len)))
        (cond ((= d disc-not-found) (return-from hle cell_enoent))
              ((= d 0)
               (when (= *disc-dir* 0) (return-from hle cell_enotdir))
               (setq disc 1 dlba *disc-lba* dsize (wrap 32 *disc-size*)))
              (t (let ((st (host-fs-stat path len)))
                   (when (/= st host-fs-eisdir)
                     (return-from hle (if (< st 0) (fs-host-error st) cell_enotdir)))))))
      (let ((slot fs-dir-max))
        (dotimes (i fs-dir-max)
          (when (and (= slot fs-dir-max) (= (aref *fs-dir-open* i) 0)) (setq slot i)))
        (when (= slot fs-dir-max) (return-from hle cell_emfile))
        (when (= (aref *fs-dir-path* slot) 0)
          (setf (aref *fs-dir-path* slot) (hle-alloc cell_fs_max_fs_path_length 16)))
        (guest-copy (aref *fs-dir-path* slot) path len)
        (setf (aref *fs-dir-len* slot) len
              (aref *fs-dir-next* slot) 0
              (aref *fs-dir-open* slot) 1
              (aref *fs-dir-disc* slot) disc
              (aref *fs-dir-lba* slot) dlba
              (aref *fs-dir-size* slot) dsize
              (aref *fs-dir-raw-pos* slot) 0)
        (mem-write 32 fd (+ fs-dir-base slot))
        cell_ok))))

(deflv2 806 "sys_fs_readdir" ((fd u32) (dir u32) (nread u32))
  (let ((slot (fs-dir-slot fd)))
    (cond
      ((< slot 0) cell_ebadf)
      ((or (= dir 0) (= nread 0)) cell_efault)
      (t
       (let ((i (aref *fs-dir-next* slot)))
         (guest-fill dir (guest-sizeof cell-fs-dirent) 0)
         (cond
           ((< i 2)
            (guest-set cell-fs-dirent d-type dir cell_fs_type_directory)
            (guest-set cell-fs-dirent d-namlen dir (+ i 1))
            (guest-set cell-fs-dirent d-name dir 0 ascii-dot)
            (when (= i 1) (guest-set cell-fs-dirent d-name dir 1 ascii-dot))
            (setf (aref *fs-dir-next* slot) (+ i 1))
            (mem-write 64 nread (guest-sizeof cell-fs-dirent))
            cell_ok)
           (t
            (let ((r (if (= (aref *fs-dir-disc* slot) 1)
                         (disc-dirent (aref *fs-dir-lba* slot) (aref *fs-dir-size* slot) (- i 2)
                                      (+ dir (guest-offset cell-fs-dirent d-name))
                                      cell_fs_max_fs_file_name_length)
                         (host-fs-dirent (aref *fs-dir-path* slot) (aref *fs-dir-len* slot) (- i 2)
                                         (+ dir (guest-offset cell-fs-dirent d-name))
                                         cell_fs_max_fs_file_name_length))))
              (cond
                ((< r 0) (mem-write 64 nread 0) cell_ok)   ; the end
                (t
                 (guest-set cell-fs-dirent d-type dir
                            (if (logtest r host-fs-dirent-dir) cell_fs_type_directory cell_fs_type_regular))
                 (guest-set cell-fs-dirent d-namlen dir (logand r #xFF))
                 (setf (aref *fs-dir-next* slot) (+ i 1))
                 (mem-write 64 nread (guest-sizeof cell-fs-dirent))
                 cell_ok))))))))))

(deflv2 807 "sys_fs_closedir" ((fd u32))
  (let ((slot (fs-dir-slot fd)))
    (if (< slot 0)
        cell_ebadf
        (progn (setf (aref *fs-dir-open* slot) 0) cell_ok))))

;;; ---- cellFs wrappers of the syscalls above -------------------------------------------

(defhle "sys_fs" "cellFsUnlink" ((path u32)) (call-lv2 "sys_fs_unlink" cpu path))
(defhle "sys_fs" "cellFsRmdir" ((path u32)) (call-lv2 "sys_fs_rmdir" cpu path))
(defhle "sys_fs" "cellFsRename" ((from u32) (to u32)) (call-lv2 "sys_fs_rename" cpu from to))
(defhle "sys_fs" "cellFsFtruncate" ((fd u32) (size u64)) (call-lv2 "sys_fs_ftruncate" cpu fd size))
(defhle "sys_fs" "cellFsTruncate" ((path u32) (size u64)) (call-lv2 "sys_fs_truncate" cpu path size))
(defhle "sys_fs" "cellFsChmod" ((path u32) (mode s32)) (call-lv2 "sys_fs_chmod" cpu path mode))
(defhle "sys_fs" "cellFsOpendir" ((path u32) (fd u32)) (call-lv2 "sys_fs_opendir" cpu path fd))
(defhle "sys_fs" "cellFsReaddir" ((fd u32) (dir u32) (nread u32))
  (call-lv2 "sys_fs_readdir" cpu fd dir nread))
(defhle "sys_fs" "cellFsClosedir" ((fd u32)) (call-lv2 "sys_fs_closedir" cpu fd))

(defun fs-dir-fill-entry-stat (ea path len is-dir disc)
  "fill the CellFsStat prefix of CellFsDirectoryEntry at EA for PATH (LEN bytes)"
  (declare (type (unsigned-byte 32) ea path len) (type (unsigned-byte 8) is-dir disc))
  (let ((ro (or (= disc 1) (fs-on-flash path len)))
        (size 0) (mt 0))
    (declare (type (unsigned-byte 64) size) (type (signed-byte 64) mt))
    (cond ((= disc 1)
           (when (= (fs-disc-path path len) 0)
             (when (= is-dir 0) (setq size *disc-size*))
             (setq mt *disc-mtime*)))
          (t
           (let ((st (host-fs-stat path len))
                 (tm (host-fs-mtime path len)))
             (when (and (= is-dir 0) (>= st 0)) (setq size st))
             (when (>= tm 0) (setq mt tm)))))
    (guest-set cell-fs-dir-entry mode ea
               (if (= is-dir 1)
                   (logior cell_fs_s_ifdir (if ro #o555 #o777))
                   (logior cell_fs_s_ifreg (if ro #o444 #o666))))
    (guest-set cell-fs-dir-entry atime ea mt)
    (guest-set cell-fs-dir-entry mtime ea mt)
    (guest-set cell-fs-dir-entry ctime ea mt)
    (guest-set cell-fs-dir-entry size ea size)
    (guest-set cell-fs-dir-entry blksize ea 4096)
    nil))

(defhle "sys_fs" "cellFsGetDirectoryEntries" ((fd u32) (entries u32) (entries-size u32) (data-count u32))
  (let ((slot (fs-dir-slot fd)))
    (cond
      ((< slot 0) cell_ebadf)
      ((or (= entries 0) (= data-count 0)) cell_efault)
      (t
       (let* ((stride (guest-sizeof cell-fs-dir-entry))
              (cap (floor entries-size stride))
              (dpath (aref *fs-dir-path* slot))
              (dlen (aref *fs-dir-len* slot))
              (disc (aref *fs-dir-disc* slot))
              (got 0))
         (declare (type (unsigned-byte 32) stride cap dpath dlen got) (type (unsigned-byte 8) disc))
         (dotimes (k cap)
           (let ((ea (wrap 32 (+ entries (* k stride))))
                 (i (aref *fs-dir-next* slot)))
             (declare (type (unsigned-byte 32) ea i))
             (guest-fill ea stride 0)
             (cond
               ((< i 2)
                (guest-set cell-fs-dir-entry d-type ea cell_fs_type_directory)
                (guest-set cell-fs-dir-entry d-namlen ea (+ i 1))
                (guest-set cell-fs-dir-entry d-name ea 0 ascii-dot)
                (when (= i 1) (guest-set cell-fs-dir-entry d-name ea 1 ascii-dot))
                (fs-dir-fill-entry-stat ea dpath dlen 1 disc)
                (setf (aref *fs-dir-next* slot) (+ i 1))
                (setq got (+ got 1)))
               (t
                (let* ((name-ea (wrap 32 (+ ea (guest-offset cell-fs-dir-entry d-name))))
                       (r (if (= disc 1)
                              (disc-dirent (aref *fs-dir-lba* slot) (aref *fs-dir-size* slot) (- i 2)
                                           name-ea cell_fs_max_fs_file_name_length)
                              (host-fs-dirent dpath dlen (- i 2) name-ea cell_fs_max_fs_file_name_length))))
                  (when (< r 0) (return))
                  (let ((is-dir (if (logtest r host-fs-dirent-dir) 1 0))
                        (nlen (logand r #xFF))
                        (child (fs-scratch)))
                    (declare (type (unsigned-byte 8) is-dir) (type (unsigned-byte 32) nlen child))
                    (guest-set cell-fs-dir-entry d-type ea
                               (if (= is-dir 1) cell_fs_type_directory cell_fs_type_regular))
                    (guest-set cell-fs-dir-entry d-namlen ea nlen)
                    (let ((pos 0))
                      (declare (type (unsigned-byte 32) pos))
                      (guest-copy child dpath dlen)
                      (setq pos dlen)
                      (when (and (> pos 0) (/= (mem-read 8 (+ child pos -1)) ascii-slash))
                        (mem-write 8 (+ child pos) ascii-slash)
                        (setq pos (+ pos 1)))
                      (when (< (+ pos nlen) cell_fs_max_fs_path_length)
                        (guest-copy (+ child pos) name-ea nlen)
                        (setq pos (+ pos nlen))
                        (mem-write 8 (+ child pos) 0)
                        (fs-dir-fill-entry-stat ea child pos is-dir disc)))
                    (setf (aref *fs-dir-next* slot) (+ i 1))
                    (setq got (+ got 1))))))))
         (mem-write 32 data-count got)
         cell_ok)))))
