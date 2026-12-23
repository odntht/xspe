;;;; files.lisp - the file systems of folders (the saves, the SD card), with their open files and directories.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; Copyright 2026 the ScarletNX contributors
;;;; Ported from ScarletNX's src/nx/hle/filesystem/fs.c ([SCARLETNX]: the
;;;; IFileSystem, IFile and IDirectory handlers, the save folders, at the
;;;; commit before its fsp-srv went, 3e55ae45) and src/common/filesystem/tree.c
;;;; (create, remove, rename).
;;;;
;;;; A file system is a folder of the platform's file system (host.lisp),
;;;; its root:
;;;;
;;;;   * a save: /nx/save/<the title, 16 hex digits>/<its kind>, the kind
;;;;     by nn::fs::SaveDataType: system, user.<the user id, 32 hex
;;;;     digits>, bcat, device, temp, cache, sysbcat. The folder is made
;;;;     when the game opens it. On a host with 8.3 names (MS-DOS, which
;;;;     host-fs-name-max tells), the names are mapped to fit: the title is
;;;;     two folders of 8 digits, and a user's save is user/ and its id in
;;;;     four folders of 8 digits (/nx/save/01000000/000ab000/user/...).
;;;;     The map is the same on each run, and no two ids share a path. The
;;;;     names of a game's own files and folders in a save are not mapped:
;;;;     the maintainer chose this for now (PR #119, answer 8), and a map
;;;;     file in each save stays open (issue #156). A save has a journal
;;;;     (README.md): 0/ the last commit, 1/ the copy the program works in.
;;;;     The temporary storage has none, and is emptied at each launch
;;;;     (fs-launch).
;;;;   * the SD card: /nx/sdmc.
;;;;
;;;; A path is the normalized one of path.lisp's slot 0 (and slot 1 for a
;;;; rename's new path), below the root.
;;;;
;;;;   * CreateFile: the folder it goes in must be there (PathNotFound), the
;;;;     entry must not (PathAlreadyExists); the root is
;;;;     DirectoryUnobtainable. CreateDirectory of the root:
;;;;     PathAlreadyExists.
;;;;   * DeleteFile of a folder, DeleteDirectory of a file: PathNotFound. The
;;;;     root cannot go (DirectoryUndeletable), but CleanDirectoryRecursively
;;;;     empties it. A folder with entries: DirectoryNotEmpty.
;;;;   * RenameDirectory into itself or into a folder under it, either way:
;;;;     DirectoryUnrenamable; of the root: DirectoryUnobtainable. A new
;;;;     path that is there: PathAlreadyExists.
;;;;   * OpenFile: the mode (1 read, 2 write, 4 append) must have read or
;;;;     write and nothing past append (InvalidModeForFileOpen, before the
;;;;     path is looked at); a folder: PathNotFound. OpenDirectory: the mode
;;;;     (1 directories, 2 files, bit 31 no file sizes) must have 1 or 2 and
;;;;     nothing else (the same result); a file: PathNotFound.
;;;;   * IFile Read: nothing without read mode (ReadUnpermitted), an offset
;;;;     past the end is OutOfRange, a read past the end is cut. Write:
;;;;     nothing without write mode (WriteUnpermitted), past the end only
;;;;     with append (FileExtensionWithoutOpenModeAllowAppend).
;;;;   * IDirectory Read: the entries after the ones listed, as
;;;;     nn::fs::DirectoryEntry (0x310 bytes: the name, NUL-ended, 0x300 at
;;;;     most; the type at 0x304, 0 a folder and 1 a file; the size at 0x308),
;;;;     by name in byte order.
;;;;   * The free space is 4 GiB, the total 8 GiB (no quota is kept).
;;;;
;;;; Limits: FSS-MAX file systems, FILE-MAX files and DIR-MAX directories
;;;; open; one more is refused with OutOfHandles, as a full table of IPC
;;;; objects is (said once).
;;;; Not ported: a save's quota, and its extra data kept between runs.

(in-package :os.horizon.fs)

(defconstant fss-max 16)
(defconstant file-max 32)
(defconstant dir-max 16)
(defconstant fs-none #xFFFFFFFF)          ; no slot
(defconstant root-max 256)                ; a root's path
(defconstant dir-path-max 1040)           ; a root, "/" and a path
(defconstant fs-chunk #x200000)           ; a read or a write's piece, through the staging area (2 MiB)
(defconstant dir-entry-size #x310)        ; nn::fs::DirectoryEntry
(defconstant fs-free-space #x100000000)
(defconstant fs-total-space #x200000000)
(defconstant save-root-max 160)           ; custom --save root prefix max length
(defconstant copy-depth-max 32)           ; iterative directory copy/size stack depth

(declaim (type (simple-array u8 (4096)) *fss-root* *fss-base*)
         (type (simple-array u32 (16)) *fss-root-len* *fss-base-len* *dir-path-len* *dir-mode* *dir-next*)
         (type (simple-array u8 (16)) *fss-used* *fss-readonly* *fss-journaled* *dir-used*)
         (type (simple-array u8 (32)) *file-used* *file-is-host* *file-size-valid*)
         (type (simple-array u32 (32)) *file-h* *file-mode* *file-fss* *copy-idx*)
         (type (simple-array u64 (32)) *file-size-cache*)
         (type (simple-array u8 (16640)) *dir-path*)
         (type (simple-array u8 (256)) *fs-save-root*)
         (type u64 *fs-out*) (type u32 *fs-path-len* *fs-full* *fs-save-root-len*))
(defparameter *fss-root* (make-array 4096 :element-type 'u8 :initial-element 0))
(defparameter *fss-root-len* (make-array 16 :element-type 'u32 :initial-element 0))
(defparameter *fss-base* (make-array 4096 :element-type 'u8 :initial-element 0))
(defparameter *fss-base-len* (make-array 16 :element-type 'u32 :initial-element 0))
(defparameter *fss-used* (make-array 16 :element-type 'u8 :initial-element 0))
(defparameter *fss-readonly* (make-array 16 :element-type 'u8 :initial-element 0))
(defparameter *fss-journaled* (make-array 16 :element-type 'u8 :initial-element 0))
(defparameter *file-used* (make-array 32 :element-type 'u8 :initial-element 0))
(defparameter *file-is-host* (make-array 32 :element-type 'u8 :initial-element 0))
(defparameter *file-size-valid* (make-array 32 :element-type 'u8 :initial-element 0))
(defparameter *file-h* (make-array 32 :element-type 'u32 :initial-element 0))
(defparameter *file-mode* (make-array 32 :element-type 'u32 :initial-element 0))
(defparameter *file-fss* (make-array 32 :element-type 'u32 :initial-element fs-none))
(defparameter *file-size-cache* (make-array 32 :element-type 'u64 :initial-element 0))
(defparameter *copy-idx* (make-array 32 :element-type 'u32 :initial-element 0))
(defparameter *dir-used* (make-array 16 :element-type 'u8 :initial-element 0))
(defparameter *dir-path* (make-array 16640 :element-type 'u8 :initial-element 0))
(defparameter *dir-path-len* (make-array 16 :element-type 'u32 :initial-element 0))
(defparameter *dir-mode* (make-array 16 :element-type 'u32 :initial-element 0))
(defparameter *dir-next* (make-array 16 :element-type 'u32 :initial-element 0))  ; the host entry to look at next
(defparameter *fs-save-root* (make-array 256 :element-type 'u8 :initial-element 0))
(defparameter *fs-save-root-len* 0)       ; 0 = default "/nx/save"
(defparameter *fs-out* 0)                 ; an operation's second answer (a type, a slot, a count)
(defparameter *fs-path-len* 0)            ; FS-STAGE-PATH's length
(defparameter *fs-full* 0)                ; said once: a table is full, bit 0 fss, 1 files, 2 dirs; bit 3 a save not opened, 4 old files left

(defun fs-set-save-root (buf len)
  "override the save data root prefix from LEN bytes at flat BUF (0 resets to /nx/save)"
  (declare (type u32 buf len))
  (let ((n (min len save-root-max)))
    (declare (type u32 n))
    (loop while (and (> n 1)
                     (let ((c (mem-read 8 (+ buf (- n 1)))))
                       (or (= c 47) (= c 92))))
          do (setq n (- n 1)))
    (dotimes (i n) (setf (aref *fs-save-root* i) (mem-read 8 (+ buf i))))
    (setq *fs-save-root-len* n))
  nil)

(defun fs-files-reset ()
  "every table empty, the files and directories closed"
  (dotimes (i file-max)
    (when (= (aref *file-used* i) 1)
      (if (= (aref *file-is-host* i) 1)
          (host-file-close (aref *file-h* i))
          (host-fs-close (aref *file-h* i))))
    (setf (aref *file-used* i) 0 (aref *file-is-host* i) 0 (aref *file-fss* i) fs-none
          (aref *file-size-valid* i) 0 (aref *file-size-cache* i) 0))
  (dotimes (i fss-max)
    (setf (aref *fss-used* i) 0 (aref *fss-readonly* i) 0
          (aref *fss-journaled* i) 0 (aref *fss-base-len* i) 0))
  (dotimes (i dir-max) (setf (aref *dir-used* i) 0))
  (setq *fs-full* 0)
  nil)

(defun fs-say-full (bit what max)
  (declare (type u32 bit max))
  (when (= (logand *fs-full* bit) 0)
    (setq *fs-full* (logior *fs-full* bit))
    (case what
      (0 (say 1 "fs: all " (udec max) " file systems are open: the next is refused"))
      (1 (say 1 "fs: all " (udec max) " files are open: the next is refused"))
      (t (say 1 "fs: all " (udec max) " directories are open: the next is refused"))))
  nil)

(defun fs-rc (e)
  "the file system's result for the host's error E"
  (declare (type (signed-byte 64) e))
  (cond ((= e host-fs-eexist) rc-fs-path-already-exists)
        ((= e host-fs-enotempty) rc-fs-directory-not-empty)
        (t rc-fs-path-not-found)))

;;; ---- host paths ---------------------------------------------------------------------------

(defun put-hex (ea v digits)
  "V as DIGITS lower-case hex digits at flat EA"
  (declare (type u32 ea digits) (type u64 v))
  (dotimes (i digits)
    (let ((d (ldb (byte 4 (* 4 (- digits 1 i))) v)))
      (mem-write 8 (+ ea i) (if (< d 10) (+ 48 d) (+ 87 d))))))

(defun fs-stage-path (fss slot)
  "file system FSS's root, then \"/\" and path slot SLOT unless it is the
   root, staged -> its address; its length in *FS-PATH-LEN*"
  (declare (type u32 fss slot))
  (let* ((rl (aref *fss-root-len* fss)) (pl (aref *fs-norm-len* slot)) (p (stage-alloc dir-path-max)))
    (declare (type u32 rl pl p))
    (dotimes (i rl) (mem-write 8 (+ p i) (aref *fss-root* (+ (* fss root-max) i))))
    (if (= pl 0)
        (setq *fs-path-len* rl)
        (progn (mem-write 8 (+ p rl) 47)
               (dotimes (i pl) (mem-write 8 (+ p rl 1 i) (aref *fs-norm* (+ (* slot path-max) i))))
               (setq *fs-path-len* (+ rl 1 pl))))
    p))

(defun fs-parent-len (p len)
  "the length of the parent of the LEN-byte path at flat P"
  (declare (type u32 p len))
  (let ((k len))
    (declare (type u32 k))
    (loop while (and (> k 0) (/= (mem-read 8 (+ p (- k 1))) 47)) do (setq k (- k 1)))
    (if (> k 0) (- k 1) 0)))

(defun fs-mkdirs (p len)
  "each folder of the LEN-byte path at flat P made"
  (declare (type u32 p len))
  (loop for k from 1 to len
        do (when (or (= k len) (= (mem-read 8 (+ p k)) 47))
             (host-fs-mkdir p k)))
  nil)

;;; ---- the file systems -----------------------------------------------------------------------

(defun fss-new ()
  (let ((r fs-none))
    (declare (type u32 r))
    (dotimes (i fss-max)
      (when (and (= r fs-none) (= (aref *fss-used* i) 0)) (setq r i)))
    (if (= r fs-none)
        (fs-say-full 1 0 fss-max)
        (setf (aref *fss-used* r) 1 (aref *fss-readonly* r) 0
              (aref *fss-journaled* r) 0 (aref *fss-base-len* r) 0))
    r))

(defun fss-root-literal (k ea)
  "the save folder's name of kind K at flat EA (not the user's) -> its length"
  (declare (type u32 k ea))
  (case k
    (0 (put-literal ea "system"))
    (2 (put-literal ea "bcat"))
    (3 (put-literal ea "device"))
    (4 (put-literal ea "temp"))
    (5 (put-literal ea "cache"))
    (t (put-literal ea "sysbcat"))))

(defun fss-finish (r p len)
  "file system R's root, the LEN bytes at flat P, made -> R"
  (declare (type u32 r p len))
  (dotimes (i len) (setf (aref *fss-root* (+ (* r root-max) i)) (mem-read 8 (+ p i))))
  (setf (aref *fss-root-len* r) len)
  (fs-mkdirs p len)
  r)

(defconstant save-name-long 37)           ; the longest name of a save's long path: "user." and 32 digits

(defun put-id (ea v short)
  "the 64-bit id V as 16 lower-case hex digits at flat EA, split into two
   folders of 8 when SHORT is 1 -> the bytes written"
  (declare (type u32 ea short) (type u64 v))
  (if (= short 0)
      (progn (put-hex ea v 16) 16)
      (progn (put-hex ea (ash v -32) 8)
             (mem-write 8 (+ ea 8) 47)
             (put-hex (+ ea 9) (ldb (byte 32 0) v) 8)
             17)))

(defun put-udec (ea v)
  "unsigned 32-bit V as ASCII decimal digits at flat EA -> bytes written"
  (declare (type u32 ea v))
  (if (= v 0)
      (progn (mem-write 8 ea 48) 1)
      (let ((n 0) (x v))
        (declare (type u32 n x))
        (loop while (> x 0) do
          (mem-write 8 (+ ea n) (+ 48 (mod x 10)))
          (setq x (truncate x 10) n (+ n 1)))
        (let ((i 0) (j (- n 1)))
          (declare (type u32 i j))
          (loop while (< i j) do
            (let ((a (mem-read 8 (+ ea i))) (b (mem-read 8 (+ ea j))))
              (mem-write 8 (+ ea i) b)
              (mem-write 8 (+ ea j) a))
            (setq i (+ i 1) j (- j 1))))
        n)))

(defun put-save-root (ea)
  "write the save root prefix plus trailing '/' at flat EA -> bytes written"
  (declare (type u32 ea))
  (if (= *fs-save-root-len* 0)
      (put-literal ea "/nx/save/")
      (progn
        (dotimes (i *fs-save-root-len*) (mem-write 8 (+ ea i) (aref *fs-save-root* i)))
        (mem-write 8 (+ ea *fs-save-root-len*) 47)
        (+ *fs-save-root-len* 1))))

(defun fss-save-path-idx (p kind attr index short)
  "the host path of the save of nn::fs::SaveDataType KIND at flat P (room
   for ROOT-MAX bytes), its SaveDataAttribute at wide ATTR (program id at
   0, user id at 8 and 16, system save id at 24, index at 0x22), cache
   index INDEX; SHORT 1 on a host with 8.3 names -> its length"
  (declare (type u32 p kind index short) (type u64 attr))
  (let* ((len (put-save-root p))
         (owner (nacp-u64 #x3078))
         (tid (cond ((and (/= attr 0) (/= (wr64 attr) 0)) (wr64 attr))
                    ((and (= kind 0) (/= attr 0) (/= (wr64 (+ attr #x18)) 0)) (wr64 (+ attr #x18)))
                    ((/= owner 0) owner)
                    (t *npdm-title*))))
    (declare (type u32 len) (type u64 owner tid))
    (setq len (+ len (put-id (+ p len) tid short)))
    (mem-write 8 (+ p len) 47)
    (setq len (+ len 1))
    (if (= kind 1)
        (let ((ulo (if (/= attr 0) (wr64 (+ attr 8)) 0))
              (uhi (if (/= attr 0) (wr64 (+ attr 16)) 0)))
          (declare (type u64 ulo uhi))
          (setq len (+ len (if (= short 1) (put-literal (+ p len) "user/") (put-literal (+ p len) "user."))))
          (setq len (+ len (put-id (+ p len) ulo short)))
          (when (= short 1)
            (mem-write 8 (+ p len) 47)
            (setq len (+ len 1)))
          (setq len (+ len (put-id (+ p len) uhi short))))
        (progn
          (setq len (+ len (fss-root-literal (if (> kind 6) 6 kind) (+ p len))))
          (when (= kind 5)
            (mem-write 8 (+ p len) 47)
            (setq len (+ len 1))
            (setq len (+ len (put-udec (+ p len) index))))))
    len))

(defun fss-save-path (p kind attr short)
  "the host path of the save of nn::fs::SaveDataType KIND at flat P -> its length"
  (declare (type u32 p kind short) (type u64 attr))
  (fss-save-path-idx p kind attr (if (and (= kind 5) (/= attr 0)) (wr16 (+ attr #x22)) 0) short))

(defun save-short ()
  "1 on a host whose names are shorter than SAVE-NAME-LONG bytes (MS-DOS's 8.3), else 0"
  (if (< (host-fs-name-max) save-name-long) 1 0))

(defun fss-open-sd ()
  "the SD card -> a file system, or FS-NONE"
  (let ((r (fss-new)))
    (declare (type u32 r))
    (when (/= r fs-none)
      (let* ((top *stage-top*) (p (stage-alloc root-max)))
        (fss-finish r p (put-literal p "/nx/sdmc"))
        (setq *stage-top* top)))
    r))

(defun fss-close (r)
  (declare (type u32 r))
  (when (< r fss-max)
    (setf (aref *fss-used* r) 0 (aref *fss-readonly* r) 0
          (aref *fss-journaled* r) 0 (aref *fss-base-len* r) 0))
  nil)

;;; ---- entries ------------------------------------------------------------------------------

(defun fs-kind (p len)
  "0 nothing there, 1 a file, 2 a folder: the LEN-byte host path at flat P"
  (declare (type u32 p len))
  (let ((s (host-fs-stat p len)))
    (declare (type (signed-byte 64) s))
    (cond ((>= s 0) 1) ((= s host-fs-eisdir) 2) (t 0))))

(defun fs-create (fss dir size)
  "a file of SIZE bytes (DIR 0) or a folder (DIR 1) at path slot 0 -> a result"
  (declare (type u32 fss dir) (type u64 size))
  (when (= (aref *fss-readonly* fss) 1) (return-from fs-create rc-fs-write-unpermitted))
  (let* ((top *stage-top*) (p (fs-stage-path fss 0)) (len *fs-path-len*) (r rc-ok))
    (declare (type u32 len r))
    (cond
      ((= (aref *fs-norm-len* 0) 0)
       (setq r (if (= dir 1) rc-fs-path-already-exists rc-fs-directory-unobtainable)))
      ((/= (fs-kind p (fs-parent-len p len)) 2) (setq r rc-fs-path-not-found))
      ((/= (fs-kind p len) 0) (setq r rc-fs-path-already-exists))
      ((= dir 1)
       (let ((e (host-fs-mkdir p len)))
         (declare (type (signed-byte 32) e))
         (when (< e 0) (setq r (fs-rc e)))))
      (t (let ((h (host-fs-open p len (logior host-fs-o-rdwr host-fs-o-creat host-fs-o-excl))))
           (declare (type (signed-byte 32) h))
           (if (< h 0)
               (setq r (fs-rc h))
               (if (and (> size 0) (< (host-fs-ftruncate h size) 0))
                   (progn (setq r rc-fs-usable-space-not-enough)
                          (host-fs-close h)
                          (host-fs-unlink p len))
                   (host-fs-close h))))))
    (setq *stage-top* top)
    r))

(defun fs-remove-tree (p len keep)
  "everything in the folder at the LEN-byte flat path P (room for
   DIR-PATH-MAX bytes) removed, then the folder too unless KEEP is 1 ->
   a result. Iterative: P grows as it goes down and shrinks as it comes
   back."
  (declare (type u32 p len keep))
  (let ((cur len) (r rc-ok) (done 0))
    (declare (type u32 cur r done))
    (loop while (= done 0) do
      (let ((e (if (< (+ cur 1) dir-path-max)
                   (host-fs-dirent p cur 0 (+ p cur 1) (- dir-path-max cur 1))
                   host-fs-einval)))
        (declare (type (signed-byte 32) e))
        (cond
          ((>= e 0)
           (let ((nl (+ cur 1 (logand e #xFFFF))))
             (declare (type u32 nl))
             (mem-write 8 (+ p cur) 47)
             (if (/= (logand e host-fs-dirent-dir) 0)
                 (setq cur nl)
                 (let ((u (host-fs-unlink p nl)))
                   (declare (type (signed-byte 32) u))
                   (when (< u 0) (setq r (fs-rc u) done 1))))))
          ((/= e host-fs-enoent) (setq r (fs-rc e) done 1))
          ((= cur len)
           (when (= keep 0)
             (let ((u (host-fs-rmdir p len)))
               (declare (type (signed-byte 32) u))
               (when (< u 0) (setq r (fs-rc u)))))
           (setq done 1))
          (t (let ((u (host-fs-rmdir p cur)))
               (declare (type (signed-byte 32) u))
               (if (< u 0)
                   (setq r (fs-rc u) done 1)
                   (setq cur (fs-parent-len p cur))))))))
    r))

;;; ---- journaled saves, deletion, existence, size -------------------------------------------

(defun fs-path-sub (dst base blen which)
  "write <base>/<sub-name> into flat DST -> length; WHICH: 0='0', 1='1', 2='syncing', 3='.journaled', 4='_'"
  (declare (type u32 dst base blen which))
  (dotimes (i blen) (mem-write 8 (+ dst i) (mem-read 8 (+ base i))))
  (mem-write 8 (+ dst blen) 47)
  (+ blen 1
     (case which
       (0 (put-literal (+ dst blen 1) "0"))
       (1 (put-literal (+ dst blen 1) "1"))
       (2 (put-literal (+ dst blen 1) "syncing"))
       (4 (put-literal (+ dst blen 1) "_"))
       (t (put-literal (+ dst blen 1) ".journaled")))))

(defun fs-copy-file (src slen dst dlen)
  "copy file SRC (SLEN bytes) into newly created file DST (DLEN bytes) -> a result"
  (declare (type u32 src slen dst dlen))
  (let ((in (host-fs-open src slen 0))
        (r rc-ok))
    (declare (type (signed-byte 32) in) (type u32 r))
    (if (< in 0)
        (setq r (fs-rc in))
        (let ((out (host-fs-open dst dlen (logior host-fs-o-rdwr host-fs-o-creat host-fs-o-excl))))
          (declare (type (signed-byte 32) out))
          (if (< out 0)
              (setq r (fs-rc out))
              (let* ((top *stage-top*) (buf (stage-alloc fs-chunk)) (more 1))
                (declare (type u32 top buf more))
                (loop while (and (= more 1) (= r rc-ok)) do
                  (let ((got (host-fs-read in buf fs-chunk)))
                    (declare (type (signed-byte 64) got))
                    (cond ((< got 0) (setq r rc-fs-usable-space-not-enough more 0))
                          ((= got 0) (setq more 0))
                          ((/= (host-fs-write out buf (wrap 64 got)) got)
                           (setq r rc-fs-usable-space-not-enough more 0)))))
                (setq *stage-top* top)
                ;; a network folder or a quota may say only here that the bytes had no room
                (when (and (< (host-fs-close out) 0) (= r rc-ok)) (setq r rc-fs-usable-space-not-enough))))
          (host-fs-close in)))
    r))

(defun fs-copy-tree (src slen dst dlen)
  "iteratively copy all files and folders from directory SRC into existing empty directory DST -> a result"
  (declare (type u32 src slen dst dlen))
  (let ((depth 0) (cur-s slen) (cur-d dlen) (r rc-ok) (done 0))
    (declare (type u32 depth cur-s cur-d r done))
    (setf (aref *copy-idx* 0) 0)
    (loop while (= done 0) do
      (let* ((idx (aref *copy-idx* depth))
             (e (if (< (+ cur-s 1) dir-path-max)
                    (host-fs-dirent src cur-s idx (+ src cur-s 1) (- dir-path-max cur-s 1))
                    host-fs-einval)))
        (declare (type u32 idx) (type (signed-byte 32) e))
        (cond
          ((>= e 0)
           (setf (aref *copy-idx* depth) (+ idx 1))
           (let ((nlen (logand e #xFFFF)))
             (declare (type u32 nlen))
             (if (or (>= (+ cur-s 1 nlen) dir-path-max) (>= (+ cur-d 1 nlen) dir-path-max))
                 (setq r rc-fs-too-long-path done 1)
                 (let ((ns (+ cur-s 1 nlen)) (nd (+ cur-d 1 nlen)))
                   (declare (type u32 ns nd))
                   (mem-write 8 (+ src cur-s) 47)
                   (mem-write 8 (+ dst cur-d) 47)
                   (dotimes (i nlen) (mem-write 8 (+ dst cur-d 1 i) (mem-read 8 (+ src cur-s 1 i))))
                   (if (/= (logand e host-fs-dirent-dir) 0)
                       (let ((mk (host-fs-mkdir dst nd)))
                         (declare (type (signed-byte 32) mk))
                         (cond ((< mk 0) (setq r (fs-rc mk) done 1))
                               ((>= (+ depth 1) copy-depth-max) (setq r rc-fs-too-long-path done 1))
                               (t (setq depth (+ depth 1) cur-s ns cur-d nd)
                                  (setf (aref *copy-idx* depth) 0))))
                       (let ((cr (fs-copy-file src ns dst nd)))
                         (declare (type u32 cr))
                         (when (/= cr rc-ok) (setq r cr done 1))))))))
          ((= e host-fs-enoent)
           (if (= depth 0)
               (setq done 1)
               (setq depth (- depth 1)
                     cur-s (fs-parent-len src cur-s)
                     cur-d (fs-parent-len dst cur-d))))
          (t (setq r (fs-rc e) done 1)))))
    r))

(defun fs-sync-sub (base blen dst-which src-which)
  "make <base>/<dst-which> an exact copy of <base>/<src-which> -> a result"
  (declare (type u32 base blen dst-which src-which))
  (let* ((top *stage-top*)
         (src (stage-alloc dir-path-max))
         (slen (fs-path-sub src base blen src-which))
         (dst (stage-alloc dir-path-max))
         (dlen (fs-path-sub dst base blen dst-which))
         (r rc-ok))
    (declare (type u32 top src slen dst dlen r))
    (if (/= (fs-kind src slen) 2)
        (setq r rc-fs-path-not-found)
        (progn
          (if (= (fs-kind dst dlen) 2)
              (setq r (fs-remove-tree dst dlen 1))
              (let ((e (host-fs-mkdir dst dlen)))
                (declare (type (signed-byte 32) e))
                (when (< e 0) (setq r (fs-rc e)))))
          (when (= r rc-ok)
            (setq r (fs-copy-tree src slen dst dlen)))))
    (setq *stage-top* top)
    r))

(defun fs-drop-tree (p len old olen)
  "the folder at the LEN-byte flat path P gone from its name by one rename, to the OLEN-byte path OLD beside it, then
   removed from there: whoever finds the kit dead half way through finds the folder whole or not at all, never a part
   of it. What an earlier drop left at OLD goes first. A folder that the host does not rename (Windows: a file in it
   is open) stays as it is -> a result, RC-OK as soon as the name is free"
  (declare (type u32 p len old olen))
  (let ((r (if (= (fs-kind old olen) 2) (fs-remove-tree old olen 0) rc-ok)))
    (declare (type u32 r))
    (when (= r rc-ok)
      (let ((e (host-fs-rename p len old olen)))
        (declare (type (signed-byte 32) e))
        (if (< e 0)
            (setq r (fs-rc e))
            (fs-drop-rest old olen))))
    r))

(defun fs-drop-rest (old olen)
  "what a rename took from its name (FS-DROP-TREE), or a kit that died left of it, removed from the OLEN-byte path OLD,
   when something is there. Files that stay are said, once: the next open of the save tries again"
  (declare (type u32 old olen))
  (when (= (fs-kind old olen) 2)
    (let ((r (fs-remove-tree old olen 0)))
      (declare (type u32 r))
      (unless (or (= r rc-ok) (/= (logand *fs-full* 16) 0))
        (setq *fs-full* (logior *fs-full* 16))
        (say 0 "fs: a save's old files could not all be removed (" (hex r 8) "): the next open tries again"))))
  nil)

(defun fs-path-beside (dst p len)
  "write the path of _ in the folder that holds the LEN-byte flat path P into flat DST -> its length"
  (declare (type u32 dst p len))
  (let ((n (+ (fs-parent-len p len) 1)))
    (declare (type u32 n))
    (dotimes (i n) (mem-write 8 (+ dst i) (mem-read 8 (+ p i))))
    (mem-write 8 (+ dst n) 95)
    (+ n 1)))

(defun fs-dir-bytes (p len)
  "total file bytes recursively under directory P (LEN bytes, room for DIR-PATH-MAX) -> u64"
  (declare (type u32 p len))
  (if (/= (fs-kind p len) 2)
      0
      (let ((depth 0) (cur len) (total 0) (done 0))
        (declare (type u32 depth cur done) (type u64 total))
        (setf (aref *copy-idx* 0) 0)
        (loop while (= done 0) do
          (let* ((idx (aref *copy-idx* depth))
                 (e (if (< (+ cur 1) dir-path-max)
                        (host-fs-dirent p cur idx (+ p cur 1) (- dir-path-max cur 1))
                        host-fs-einval)))
            (declare (type u32 idx) (type (signed-byte 32) e))
            (cond
              ((>= e 0)
               (setf (aref *copy-idx* depth) (+ idx 1))
               (let ((nlen (logand e #xFFFF)))
                 (declare (type u32 nlen))
                 (when (< (+ cur 1 nlen) dir-path-max)
                   (let ((np (+ cur 1 nlen)))
                     (declare (type u32 np))
                     (mem-write 8 (+ p cur) 47)
                     (if (/= (logand e host-fs-dirent-dir) 0)
                         (when (< (+ depth 1) copy-depth-max)
                           (setq depth (+ depth 1) cur np)
                           (setf (aref *copy-idx* depth) 0))
                         (let ((sz (host-fs-stat p np)))
                           (declare (type (signed-byte 64) sz))
                           (when (> sz 0) (setq total (+ total (wrap 64 sz))))))))))
              ((= e host-fs-enoent)
               (if (= depth 0)
                   (setq done 1)
                   (setq depth (- depth 1) cur (fs-parent-len p cur))))
              (t (setq done 1)))))
        total)))

(defun fss-same-base-p (a b)
  "T when both file system slots A and B are open, journaled, and share the same save base"
  (declare (type u32 a b))
  (and (< a fss-max) (< b fss-max)
       (= (aref *fss-used* a) 1) (= (aref *fss-used* b) 1)
       (= (aref *fss-journaled* a) 1) (= (aref *fss-journaled* b) 1)
       (= (aref *fss-base-len* a) (aref *fss-base-len* b))
       (let ((len (aref *fss-base-len* a)) (same 1))
         (declare (type u32 len same))
         (dotimes (i len)
           (when (/= (aref *fss-base* (+ (* a root-max) i))
                     (aref *fss-base* (+ (* b root-max) i)))
             (setq same 0)))
         (= same 1))))

(defun fss-base-open-rw-p (skip base blen)
  "T when another open journaled RW file system slot (not SKIP) has save base BASE/BLEN"
  (declare (type u32 skip base blen))
  (let ((found 0))
    (declare (type u32 found))
    (dotimes (i fss-max)
      (when (and (= found 0) (/= i skip) (= (aref *fss-used* i) 1)
                 (= (aref *fss-journaled* i) 1) (= (aref *fss-readonly* i) 0)
                 (= (aref *fss-base-len* i) blen))
        (let ((same 1))
          (declare (type u32 same))
          (dotimes (k blen)
            (when (/= (aref *fss-base* (+ (* i root-max) k)) (mem-read 8 (+ base k)))
              (setq same 0)))
          (when (= same 1) (setq found 1)))))
    (= found 1)))

(defun fss-has-open-write-file-p (fss)
  "T when any open file handle on FSS (or a sibling mount of the same save) has write mode"
  (declare (type u32 fss))
  (let ((found 0))
    (declare (type u32 found))
    (dotimes (i file-max)
      (when (and (= found 0) (= (aref *file-used* i) 1)
                 (/= (logand (aref *file-mode* i) 2) 0))
        (let ((owner (aref *file-fss* i)))
          (declare (type u32 owner))
          (when (or (= owner fss) (fss-same-base-p owner fss))
            (setq found 1)))))
    (= found 1)))

(defun fss-open-save-impl (kind attr ro)
  "open save of KIND with SaveDataAttribute ATTR (RO=1 read-only) -> fss slot or FS-NONE.
   Non-temp saves (KIND /= 4) use journaled 0/ (committed) + 1/ (working) + .journaled
   unless legacy flat files already exist without .journaled."
  (declare (type u32 kind ro) (type u64 attr))
  (let ((r (fss-new)))
    (declare (type u32 r))
    (when (/= r fs-none)
      (let* ((top *stage-top*)
             (base (stage-alloc root-max))
             (blen (fss-save-path base kind attr (save-short)))
             (tmp (stage-alloc dir-path-max))
             (mark-len 0)
             (journaled 0)
             (made rc-ok))
        (declare (type u32 top base blen tmp mark-len journaled made))
        ;; what a delete of a save beside this one, or of this one, left when the kit died in it
        (fs-drop-rest tmp (fs-path-beside tmp base blen))
        (fs-mkdirs base blen)
        (when (/= kind 4)
          (setq mark-len (fs-path-sub tmp base blen 3))
          (if (= (fs-kind tmp mark-len) 1)
              (setq journaled 1)
              (when (< (host-fs-dirent base blen 0 tmp 256) 0)
                (setq journaled 1))))
        (if (= journaled 0)
            (progn
              (fss-finish r base blen)
              (setf (aref *fss-readonly* r) ro))
            (let ((p0 (stage-alloc dir-path-max))
                  (len0 0)
                  (p1 (stage-alloc dir-path-max))
                  (len1 0)
                  (ps (stage-alloc dir-path-max))
                  (lens 0)
                  (po (stage-alloc dir-path-max))
                  (leno 0))
              (declare (type u32 p0 len0 p1 len1 ps lens po leno))
              (dotimes (i blen) (setf (aref *fss-base* (+ (* r root-max) i)) (mem-read 8 (+ base i))))
              (setf (aref *fss-base-len* r) blen
                    (aref *fss-journaled* r) 1
                    (aref *fss-readonly* r) ro)
              ;; create .journaled marker if absent
              (setq mark-len (fs-path-sub tmp base blen 3))
              (when (= (fs-kind tmp mark-len) 0)
                (let ((mh (host-fs-open tmp mark-len (logior host-fs-o-rdwr host-fs-o-creat))))
                  (declare (type (signed-byte 32) mh))
                  (when (>= mh 0) (host-fs-close mh))))
              (setq len0 (fs-path-sub p0 base blen 0)
                    len1 (fs-path-sub p1 base blen 1)
                    lens (fs-path-sub ps base blen 2)
                    leno (fs-path-sub po base blen 4))
              (let ((has0 (= (fs-kind p0 len0) 2))
                    (has1 (= (fs-kind p1 len1) 2)))
                (cond
                  ((and (not has0) (not has1))
                   (host-fs-mkdir p0 len0)
                   (host-fs-mkdir p1 len1))
                  ((and (not has0) has1)
                   ;; the kit died in a commit, between its two renames: 1/ is what was committed, and _/, the
                   ;; commit before, stays until 0/ is there again
                   (setq made (fs-sync-sub base blen 2 1))
                   (when (= made rc-ok)
                     (let ((e (host-fs-rename ps lens p0 len0)))
                       (declare (type (signed-byte 32) e))
                       (if (< e 0) (setq made (fs-rc e)) (fs-drop-rest po leno)))))
                  (t
                   ;; 0/ exists: a stray syncing/ or _/ is a commit's that was cut short, before or after its
                   ;; renames; then for RW mirror 0/ -> 1/
                   (fs-drop-rest ps lens)
                   (fs-drop-rest po leno)
                   (when (and (= ro 0) (not (fss-base-open-rw-p r base blen)))
                     (setq made (fs-sync-sub base blen 1 0))))))
              ;; a working copy that lacks files is given to no program, which would commit it over 0/; nor is a
              ;; 0/ that is not there made empty, which the next open would mirror over 1/
              (cond
                ((/= made rc-ok)
                 (when (= (logand *fs-full* 8) 0)
                   (setq *fs-full* (logior *fs-full* 8))
                   (say 0 "fs: a save is not opened, its working copy could not be made (" (hex made 8)
                        "): what was committed stays as it is"))
                 (fss-close r)
                 (setq r fs-none))
                ((= ro 1) (fss-finish r p0 len0))
                (t (fss-finish r p1 len1)))))
        (setq *stage-top* top)))
    r))

(defun fss-open-save (kind attr)
  "the save of nn::fs::SaveDataType KIND, its SaveDataAttribute at wide
   ATTR (the user id at 8 and 16) -> a file system, or FS-NONE."
  (declare (type u32 kind) (type u64 attr))
  (fss-open-save-impl kind attr 0))

(defun fss-open-save-ro (kind attr)
  "a read-only save of nn::fs::SaveDataType KIND -> a file system that refuses writes, or FS-NONE"
  (declare (type u32 kind) (type u64 attr))
  (fss-open-save-impl kind attr 1))

(defun fss-commit (fss)
  "commit journaled save FSS: refuse if any write-mode file is open, else
   mirror 1/ -> syncing/, rename 0/ -> _/, rename syncing/ -> 0/, remove _/ -> a result.
   No file of 0/ is removed while it has that name, so a kit that dies in here leaves 0/ whole, the old or the new, or
   none and 1/ whole (the open's to finish). When the second rename fails, 0/ has its name back and the commit has
   not happened. Nothing is synced to the disk: README.md, \"A save's commit\""
  (declare (type u32 fss))
  (cond
    ((or (>= fss fss-max) (= (aref *fss-used* fss) 0)) rc-fs-path-not-found)
    ((= (aref *fss-readonly* fss) 1) rc-fs-write-unpermitted)
    ((= (aref *fss-journaled* fss) 0) rc-ok)
    ((fss-has-open-write-file-p fss) rc-fs-write-mode-file-not-closed)
    (t (let* ((top *stage-top*)
              (blen (aref *fss-base-len* fss))
              (base (stage-alloc root-max))
              (p0 (stage-alloc dir-path-max))
              (ps (stage-alloc dir-path-max))
              (po (stage-alloc dir-path-max))
              (r rc-ok))
         (declare (type u32 top blen base p0 ps po r))
         (dotimes (i blen) (mem-write 8 (+ base i) (aref *fss-base* (+ (* fss root-max) i))))
         (setq r (fs-sync-sub base blen 2 1))
         (when (= r rc-ok)
           (let ((len0 (fs-path-sub p0 base blen 0))
                 (lens (fs-path-sub ps base blen 2))
                 (leno (fs-path-sub po base blen 4))
                 (e 0))
             (declare (type u32 len0 lens leno) (type (signed-byte 32) e))
             (when (= (fs-kind p0 len0) 2)
               (when (= (fs-kind po leno) 2)
                 (setq r (fs-remove-tree po leno 0)))
               (when (= r rc-ok)
                 (setq e (host-fs-rename p0 len0 po leno))))
             (when (and (= r rc-ok) (>= e 0))
               (setq e (host-fs-rename ps lens p0 len0))
               (if (>= e 0)
                   (fs-drop-rest po leno)
                   (host-fs-rename po leno p0 len0)))
             (when (< e 0) (setq r (fs-rc e)))))
         (setq *stage-top* top)
         r))))

(defun fss-delete-save (kind attr index)
  "recursively delete save directory for KIND, ATTR, cache INDEX -> rc-ok (idempotent)"
  (declare (type u32 kind index) (type u64 attr))
  (let* ((top *stage-top*)
         (p (stage-alloc dir-path-max))
         (len (fss-save-path-idx p kind attr index (save-short)))
         (r rc-ok))
    (declare (type u32 top p len r))
    (when (= (fs-kind p len) 2)
      (let ((old (stage-alloc dir-path-max)))
        (declare (type u32 old))
        (setq r (fs-drop-tree p len old (fs-path-beside old p len)))))
    (setq *stage-top* top)
    r))

(defun fss-delete-save-by-id (save-id)
  "recursively delete system save directory for SAVE-ID -> rc-ok (idempotent)"
  (declare (type u64 save-id))
  (let* ((top *stage-top*)
         (p (stage-alloc dir-path-max))
         (short (save-short))
         (len (put-save-root p))
         (tid (if (/= save-id 0) save-id *npdm-title*))
         (r rc-ok))
    (declare (type u32 top p short len r) (type u64 tid))
    (setq len (+ len (put-id (+ p len) tid short)))
    (mem-write 8 (+ p len) 47)
    (setq len (+ len 1))
    (setq len (+ len (put-literal (+ p len) "system")))
    (when (= (fs-kind p len) 2)
      (let ((old (stage-alloc dir-path-max)))
        (declare (type u32 old))
        (setq r (fs-drop-tree p len old (fs-path-beside old p len)))))
    (setq *stage-top* top)
    r))

(defun fss-save-exists-p (kind attr index)
  "1 when the save directory for KIND, ATTR, cache INDEX exists on host, else 0"
  (declare (type u32 kind index) (type u64 attr))
  (let* ((top *stage-top*)
         (p (stage-alloc root-max))
         (len (fss-save-path-idx p kind attr index (save-short)))
         (exists (if (= (fs-kind p len) 2) 1 0)))
    (declare (type u32 top p len exists))
    (setq *stage-top* top)
    exists))

(defun fss-save-size (kind attr index which)
  "total bytes of files in save KIND/ATTR/INDEX (WHICH 0=committed 0/, 1=working 1/) -> u64"
  (declare (type u32 kind index which) (type u64 attr))
  (let* ((top *stage-top*)
         (base (stage-alloc root-max))
         (blen (fss-save-path-idx base kind attr index (save-short)))
         (sub (stage-alloc dir-path-max))
         (total 0))
    (declare (type u32 top base blen sub) (type u64 total))
    (when (= (fs-kind base blen) 2)
      (let ((mlen (fs-path-sub sub base blen 3)))
        (declare (type u32 mlen))
        (if (= (fs-kind sub mlen) 1)
            (let ((slen (fs-path-sub sub base blen (if (= which 0) 0 1))))
              (declare (type u32 slen))
              (setq total (fs-dir-bytes sub slen)))
            (when (= which 0)
              (dotimes (i blen) (mem-write 8 (+ sub i) (mem-read 8 (+ base i))))
              (setq total (fs-dir-bytes sub blen))))))
    (setq *stage-top* top)
    total))

(defun fs-remove (fss how)
  "path slot 0 removed: HOW 0 a file, 1 an empty folder, 2 a folder with
   what it holds, 3 what a folder holds -> a result"
  (declare (type u32 fss how))
  (when (= (aref *fss-readonly* fss) 1) (return-from fs-remove rc-fs-write-unpermitted))
  (let* ((top *stage-top*) (p (fs-stage-path fss 0)) (len *fs-path-len*) (k (fs-kind p len)) (r rc-ok))
    (declare (type u32 len k r))
    (cond
      ((/= k (if (= how 0) 1 2)) (setq r rc-fs-path-not-found))
      ((= how 0) (let ((e (host-fs-unlink p len)))
                   (declare (type (signed-byte 32) e))
                   (when (< e 0) (setq r (fs-rc e)))))
      ((and (= (aref *fs-norm-len* 0) 0) (/= how 3)) (setq r rc-fs-directory-undeletable))
      ((= how 1) (let ((e (host-fs-rmdir p len)))
                   (declare (type (signed-byte 32) e))
                   (when (< e 0) (setq r (fs-rc e)))))
      (t (setq r (fs-remove-tree p len (if (= how 3) 1 0)))))
    (setq *stage-top* top)
    r))

(defun fs-under (a b)
  "T when path slot A is path slot B or a path under it"
  (declare (type u32 a b))
  (let ((la (aref *fs-norm-len* a)) (lb (aref *fs-norm-len* b)) (same 1))
    (declare (type u32 la lb same))
    (if (or (< la lb) (= lb 0))
        (= lb 0)
        (progn
          (dotimes (i lb)
            (when (/= (aref *fs-norm* (+ (* a path-max) i)) (aref *fs-norm* (+ (* b path-max) i))) (setq same 0)))
          (and (= same 1) (or (= la lb) (= (aref *fs-norm* (+ (* a path-max) lb)) 47)))))))

(defun fs-rename (fss dir)
  "path slot 0 renamed to path slot 1, a file (DIR 0) or a folder (DIR 1) -> a result"
  (declare (type u32 fss dir))
  (when (= (aref *fss-readonly* fss) 1) (return-from fs-rename rc-fs-write-unpermitted))
  (let* ((top *stage-top*) (f (fs-stage-path fss 0)) (flen *fs-path-len*)
         (d (fs-stage-path fss 1)) (dlen *fs-path-len*) (r rc-ok))
    (declare (type u32 flen dlen r))
    (cond
      ((and (= dir 1) (= (aref *fs-norm-len* 0) 0)) (setq r rc-fs-directory-unobtainable))
      ((/= (fs-kind f flen) (+ dir 1)) (setq r rc-fs-path-not-found))
      ((and (= dir 1) (or (fs-under 0 1) (fs-under 1 0))) (setq r rc-fs-directory-unrenamable))
      ((/= (fs-kind d dlen) 0) (setq r rc-fs-path-already-exists))
      ((/= (fs-kind d (fs-parent-len d dlen)) 2) (setq r rc-fs-path-not-found))
      (t (let ((e (host-fs-rename f flen d dlen)))
           (declare (type (signed-byte 32) e))
           (when (< e 0) (setq r (fs-rc e))))))
    (setq *stage-top* top)
    r))

(defmacro fs-array-bytes= (arr off s)
  (let ((o (gensym "O")))
    `(let ((,o ,off))
       (declare (type u32 ,o))
       (and ,@(loop for c across s for i from 0 collect `(= (aref ,arr (+ ,o ,i)) ,(char-code c)))))))

;; UNVERIFIED: read-only alias from derived sdmc:/switch/... path to loaded host NRO
(defun fs-nro-alias-p (fss)
  (declare (type u32 fss))
  (and (> *nro-path-len* 0)
       (> *nro-sd-path-len* 0)
       (= (aref *fss-root-len* fss) 8)
       (fs-array-bytes= *fss-root* (* fss root-max) "/nx/sdmc")
       (= (aref *fs-norm-len* 0) *nro-sd-path-len*)
       (let ((same 1))
         (declare (type u32 same))
         (dotimes (i *nro-sd-path-len*)
           (declare (type u32 i))
           (when (/= (aref *fs-norm* i) (aref *nro-sd-path* i)) (setq same 0)))
         (= same 1))))

(defun fs-entry-type (fss)
  "path slot 0's nn::fs::DirectoryEntryType in *FS-OUT* (0 a folder, 1 a file) -> a result"
  (declare (type u32 fss))
  (let* ((top *stage-top*) (p (fs-stage-path fss 0)) (k (fs-kind p *fs-path-len*)))
    (declare (type u32 k))
    (setq *stage-top* top)
    (cond ((= k 0)
           (setq *fs-out* 1)
           (if (fs-nro-alias-p fss) rc-ok rc-fs-path-not-found))
          (t (setq *fs-out* (if (= k 2) 0 1)) rc-ok))))

(defun fs-time-stamp (fss)
  "path slot 0's time, in seconds since 1970, in *FS-OUT* -> a result"
  (declare (type u32 fss))
  (let* ((top *stage-top*) (p (fs-stage-path fss 0)) (t0 (host-fs-mtime p *fs-path-len*)))
    (declare (type (signed-byte 64) t0))
    (setq *stage-top* top)
    (setq *fs-out* (wrap 64 (max t0 0)))
    (if (and (< t0 0) (not (fs-nro-alias-p fss))) rc-fs-path-not-found rc-ok)))

;;; ---- files --------------------------------------------------------------------------------

(defun fs-file-open (fss mode)
  "the file at path slot 0 opened with nn::fs::OpenMode MODE: its slot in
   *FS-OUT* -> a result"
  (declare (type u32 fss mode))
  (cond
    ((or (= (logand mode 3) 0) (/= (logand mode (lognot 7)) 0))
     rc-fs-invalid-mode-for-file-open)
    ((and (= (aref *fss-readonly* fss) 1) (/= (logand mode 2) 0))
     rc-fs-write-unpermitted)
    (t (let* ((top *stage-top*) (p (fs-stage-path fss 0)) (len *fs-path-len*) (r rc-ok) (f fs-none)
              (k (fs-kind p len)))
         (declare (type u32 len r f k))
         (dotimes (i file-max)
           (when (and (= f fs-none) (= (aref *file-used* i) 0)) (setq f i)))
         (cond
           ((and (/= k 1) (or (/= (logand mode 2) 0) (not (fs-nro-alias-p fss))))
            (setq r rc-fs-path-not-found))
           ((= f fs-none) (fs-say-full 2 1 file-max) (setq r rc-out-of-handles))
           ((/= k 1)
            (let ((np (stage-alloc *nro-path-len*)))
              (dotimes (i *nro-path-len*) (mem-write 8 (+ np i) (aref *nro-path* i)))
              (let ((h (host-file-open np *nro-path-len*)))
                (declare (type (signed-byte 32) h))
                (if (< h 0)
                    (setq r rc-fs-path-not-found)
                    (setf (aref *file-used* f) 1 (aref *file-h* f) h
                          (aref *file-mode* f) mode (aref *file-is-host* f) 1 (aref *file-fss* f) fss
                          (aref *file-size-valid* f) 0 (aref *file-size-cache* f) 0)))))
           (t (let ((h (host-fs-open p len (if (/= (logand mode 2) 0) host-fs-o-rdwr 0))))
                (declare (type (signed-byte 32) h))
                (if (< h 0)
                    (setq r (fs-rc h))
                    (setf (aref *file-used* f) 1 (aref *file-h* f) h
                          (aref *file-mode* f) mode (aref *file-is-host* f) 0 (aref *file-fss* f) fss
                          (aref *file-size-valid* f) 0 (aref *file-size-cache* f) 0)))))
         (setq *stage-top* top)
         (setq *fs-out* f)
         r))))

(defun file-size (f)
  (declare (type u32 f))
  (if (= (aref *file-size-valid* f) 1)
      (aref *file-size-cache* f)
      (let ((sz (wrap 64 (max 0 (if (= (aref *file-is-host* f) 1)
                                    (host-file-size (aref *file-h* f))
                                    (host-fs-size (aref *file-h* f)))))))
        (declare (type u64 sz))
        (setf (aref *file-size-cache* f) sz
              (aref *file-size-valid* f) 1)
        sz)))

(defun file-read (f off dst size)
  "up to SIZE bytes of file F at OFF into the wide space at DST (OFF and
   SIZE checked, not negative): the bytes read in *FS-OUT* -> a result"
  (declare (type u32 f) (type u64 off dst size))
  (setq *fs-out* 0)
  (let ((end (file-size f)))
    (declare (type u64 end))
    (cond
      ((= (logand (aref *file-mode* f) 1) 0) rc-fs-read-unpermitted)
      ((= size 0) rc-ok)
      ((> off end) rc-fs-out-of-range)
      (t (let ((n (min size (- end off))))
           (declare (type u64 n))
           (if (= n 0)
               rc-ok
               (let ((done 0) (top *stage-top*) (buf (stage-alloc (wrap 32 (min fs-chunk n))))
                     (h (aref *file-h* f)) (is-host (aref *file-is-host* f)) (r rc-ok))
                 (declare (type u64 done) (type u32 top buf h r) (type u8 is-host))
                 (if (= buf 0)
                     (setq r rc-fs-usable-space-not-enough)
                     (progn
                       (when (= is-host 0) (host-fs-seek h off 0))
                       (loop while (< done n) do
                         (let ((got (if (= is-host 1)
                                        (host-file-read h (+ off done) buf (wrap 32 (min fs-chunk (- n done))))
                                        (host-fs-read h buf (min fs-chunk (- n done))))))
                           (declare (type (signed-byte 64) got))
                           (cond ((< got 0) (setq r rc-fs-usable-space-not-enough n done))
                                 ((= got 0) (setq n done))
                                 (t (host-wmem-copy-from-flat (+ dst done) buf (wrap 32 got))
                                    (setq done (+ done got))))))))
                 (setq *stage-top* top)
                 (setq *fs-out* done)
                 r)))))))

(defun copy-from-wide (src dst n)
  "N bytes of the wide space at SRC to the flat space at DST"
  (declare (type u64 src n) (type u32 dst))
  (when (> n 0)
    (host-wmem-copy-to-flat dst src (wrap 32 n)))
  nil)

(defun file-write (f off src size)
  "SIZE bytes of the wide space at SRC into file F at OFF (checked) -> a result"
  (declare (type u32 f) (type u64 off src size))
  (cond
    ((= (logand (aref *file-mode* f) 2) 0) rc-fs-write-unpermitted)
    ((> size (- #xFFFFFFFFFFFFFFFF off)) rc-fs-out-of-range)
    ((= size 0) rc-ok)
    (t (let ((cur (file-size f)))
         (declare (type u64 cur))
         (if (and (> (+ off size) cur) (= (logand (aref *file-mode* f) 4) 0))
             rc-fs-file-extension-without-open-mode-allow-append
             (let ((done 0) (top *stage-top*) (buf (stage-alloc (wrap 32 (min fs-chunk size))))
                   (h (aref *file-h* f)) (r rc-ok))
               (declare (type u64 done) (type u32 top buf h r))
               (if (= buf 0)
                   (setq r rc-fs-usable-space-not-enough)
                   (progn
                     (host-fs-seek h off 0)
                     (loop while (and (< done size) (= r rc-ok)) do
                       (let ((k (min fs-chunk (- size done))))
                         (declare (type u64 k))
                         (copy-from-wide (+ src done) buf k)
                         (if (/= (host-fs-write h buf k) k)
                             (setq r rc-fs-usable-space-not-enough)
                             (setq done (+ done k)))))
                     (when (and (> done 0) (> (+ off done) cur))
                       (setf (aref *file-size-cache* f) (+ off done)
                             (aref *file-size-valid* f) 1))))
               (setq *stage-top* top)
               r))))))

(defun file-flush (f)
  (declare (type u32 f) (ignorable f))
  rc-ok)

(defun file-set-size (f size)
  "file F cut or grown with zeros to SIZE bytes (not negative) -> a result"
  (declare (type u32 f) (type u64 size))
  (cond ((= (logand (aref *file-mode* f) 2) 0) rc-fs-write-unpermitted)
        ((< (host-fs-ftruncate (aref *file-h* f) size) 0) rc-fs-usable-space-not-enough)
        (t (setf (aref *file-size-cache* f) size
                 (aref *file-size-valid* f) 1)
           rc-ok)))

(defun file-close (f)
  (declare (type u32 f))
  (when (and (< f file-max) (= (aref *file-used* f) 1))
    (if (= (aref *file-is-host* f) 1)
        (host-file-close (aref *file-h* f))
        (host-fs-close (aref *file-h* f)))
    (setf (aref *file-used* f) 0 (aref *file-is-host* f) 0 (aref *file-fss* f) fs-none
          (aref *file-size-valid* f) 0 (aref *file-size-cache* f) 0))
  nil)

;;; ---- directories --------------------------------------------------------------------------

(defun fs-dir-open (fss mode)
  "the folder at path slot 0 opened with nn::fs::OpenDirectoryMode MODE:
   its slot in *FS-OUT* -> a result"
  (declare (type u32 fss mode))
  (let* ((top *stage-top*) (p (fs-stage-path fss 0)) (len *fs-path-len*) (r rc-ok) (d fs-none))
    (declare (type u32 len r d))
    (dotimes (i dir-max)
      (when (and (= d fs-none) (= (aref *dir-used* i) 0)) (setq d i)))
    (cond
      ((or (= (logand mode 3) 0) (/= (logand mode (lognot #x80000003)) 0)) (setq r rc-fs-invalid-mode-for-file-open))
      ((/= (fs-kind p len) 2) (setq r rc-fs-path-not-found))
      ((= d fs-none) (fs-say-full 4 2 dir-max) (setq r rc-out-of-handles))
      (t (dotimes (i len) (setf (aref *dir-path* (+ (* d dir-path-max) i)) (mem-read 8 (+ p i))))
         (setf (aref *dir-used* d) 1 (aref *dir-path-len* d) len (aref *dir-mode* d) mode (aref *dir-next* d) 0)))
    (setq *stage-top* top)
    (setq *fs-out* d)
    r))

(defun dir-stage (d)
  "directory D's path staged, with room for a name after it -> its address"
  (declare (type u32 d))
  (let ((p (stage-alloc (+ dir-path-max path-max))))
    (dotimes (i (aref *dir-path-len* d)) (mem-write 8 (+ p i) (aref *dir-path* (+ (* d dir-path-max) i))))
    p))

(defun dir-next-entry (d p from)
  "the next host entry of directory D (its path staged at P) at index FROM
   or after it that its mode shows: the host's answer (its name after the
   path and a \"/\"), its index in *FS-OUT*; HOST-FS-ENOENT at the end"
  (declare (type u32 d p from))
  (let ((i from) (len (aref *dir-path-len* d)) (mode (aref *dir-mode* d)) (e 0) (found 0))
    (declare (type u32 i len mode found) (type (signed-byte 32) e))
    (loop while (= found 0) do
      (setq e (host-fs-dirent p len i (+ p len 1) #x300))
      (if (< e 0)
          (setq found 1)
          (if (/= (logand mode (if (/= (logand e host-fs-dirent-dir) 0) 1 2)) 0)
              (setq found 1)
              (setq i (+ i 1)))))
    (setq *fs-out* i)
    e))

(defun dir-read (d dst count)
  "up to COUNT entries of directory D after those listed, each a
   DirectoryEntry at the wide space from DST -> how many"
  (declare (type u32 d) (type u64 dst count))
  (let ((top *stage-top*) (p (dir-stage d)) (n 0) (len (aref *dir-path-len* d)) (more 1))
    (declare (type u64 n) (type u32 len more))
    (loop while (and (< n count) (= more 1)) do
      (let ((e (dir-next-entry d p (aref *dir-next* d))))
        (declare (type (signed-byte 32) e))
        (if (< e 0)
            (setq more 0)
            (let* ((at (+ dst (* n dir-entry-size))) (nl (min (logand e #xFFFF) #x2FF))
                   (dir (/= (logand e host-fs-dirent-dir) 0)))
              (setf (aref *dir-next* d) (+ (wrap 32 *fs-out*) 1))
              (zero-wide at dir-entry-size)
              (dotimes (i nl) (ww8 (+ at i) (mem-read 8 (+ p len 1 i))))
              (ww8 (+ at #x304) (if dir 0 1))
              (unless (or dir (logbitp 31 (aref *dir-mode* d)))
                (mem-write 8 (+ p len) 47)
                (ww64 (+ at #x308) (wrap 64 (max 0 (host-fs-stat p (+ len 1 (logand e #xFFFF)))))))
              (setq n (+ n 1))))))
    (setq *stage-top* top)
    n))

(defun dir-count (d)
  "the entries of directory D that its mode shows, all of them"
  (declare (type u32 d))
  (let ((top *stage-top*) (p (dir-stage d)) (n 0) (i 0))
    (declare (type u64 n) (type u32 i))
    (loop while (>= (dir-next-entry d p i) 0) do
      (setq n (+ n 1) i (+ (wrap 32 *fs-out*) 1)))
    (setq *stage-top* top)
    n))

(defun dir-close (d)
  (declare (type u32 d))
  (when (< d dir-max) (setf (aref *dir-used* d) 0))
  nil)

;;; ---- the launch -----------------------------------------------------------------------------

(defconstant save-kind-temp 4)            ; nn::fs::SaveDataType's temporary storage

(defun fs-temp-empty ()
  "the program's temporary storage emptied, as the console does when it
   launches the program ([SCARLETNX] fs_init): a game finds it empty at
   first use. The folder stays; nothing there, nothing to do -> a result"
  (let* ((top *stage-top*) (p (stage-alloc dir-path-max)) (len (fss-save-path p save-kind-temp 0 (save-short)))
         (r rc-ok))
    (declare (type u32 len r))
    (when (= (fs-kind p len) 2)
      (setq r (fs-remove-tree p len 1)))
    (unless (= r rc-ok)
      (say 0 "fs: the temporary storage could not be emptied (" (hex r 8) ")"))
    (setq *stage-top* top)
    r))

(defun fs-launch (dir len)
  "the file system at the program's launch, after the services' reset:
   its temporary storage emptied, then its RomFS: its NSP's or XCI's when it
   came from one (romfs-init-dump), else its game folder's, the LEN bytes at
   flat DIR (romfs-init). LEN 0: the program is an NRO, which has no game
   folder: the RomFS among its assets when it has one (romfs-init-nro), else none"
  (declare (type u32 dir len))
  (fs-temp-empty)
  (cond ((= *program-dump* 1) (romfs-init-dump))
        ((and (= len 0) (> *nro-romfs-size* 0)) (romfs-init-nro))
        ((= len 0) (say 1 "fs: an NRO has no game folder: no RomFS"))
        (t (romfs-init dir len)))
  nil)
