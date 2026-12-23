;;;; host.lisp - the platform's file system, as the save data and the SD card see it: its host interfaces.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The folders of the saves and of the SD card are directories of the
;;;; platform's guest file system, below its root (unix: --fs-root,
;;;; `--fs-root`, default ./kit-fs), as the PS3's dev_hdd0 is. The PS3's
;;;; src/sys/ps3/lv2/hosts.lisp and fsdir.lisp declare these host interfaces
;;;; first; each machine declares them again in its own package (the PS4, the
;;;; Vita and the PS1 with stand-ins). A path is LEN bytes at a flat address,
;;;; "/nx/..." here, which the host maps below its root; a negative result is
;;;; one of the HOST-FS- codes. Directories are listed by index, by name in
;;;; byte order, without "." and "..".
;;;;
;;;; The references keep the file system in memory, as the PS3's do (what
;;;; ECL and ctil --eval run): the tests make their folders with
;;;; REF-NX-FS-PUT and show what the guest left with REF-NX-FS-DUMP.

(in-package :os.horizon.fs)

(defconstant host-fs-enoent -1)
(defconstant host-fs-eexist -2)
(defconstant host-fs-eisdir -3)    ; also host-fs-stat's answer for a directory
(defconstant host-fs-ebadf -4)
(defconstant host-fs-eio -5)
(defconstant host-fs-emfile -6)
(defconstant host-fs-einval -7)
(defconstant host-fs-enotdir -8)
(defconstant host-fs-enotempty -9)
(defconstant host-fs-dirent-dir #x10000)   ; host-fs-dirent: the entry is a directory
;; host-fs-open's flags, Linux's (the unix resolute's): read 0, read and write 2, create, exclusive
(defconstant host-fs-o-rdwr 2)
(defconstant host-fs-o-creat #o100)
(defconstant host-fs-o-excl #o200)

;;; ---- the reference -------------------------------------------------------------------

(defvar *ref-nx-files* (make-hash-table :test 'equal) "Reference only: path -> octet vector")
(defvar *ref-nx-dirs* (make-hash-table :test 'equal) "Reference only: the directories; \"\" is the root")
(defvar *ref-nx-handles* (make-array 64 :initial-element nil) "Reference only: #(path position flags)")

(defun ref-nx-fs-reset ()
  "Reference only (tests): an empty file system"
  (clrhash *ref-nx-files*)
  (clrhash *ref-nx-dirs*)
  (setf (gethash "" *ref-nx-dirs*) t)
  (dotimes (i 64) (setf (aref *ref-nx-handles* i) nil)))
(ref-nx-fs-reset)

(defun ref-nx-parent (p)
  (subseq p 0 (or (position #\/ p :from-end t) 0)))

(defun ref-nx-fs-put (path bytes)
  "Reference only (tests): the file PATH holds BYTES (a string or a list of
   octets), its directories made"
  (let ((d (ref-nx-parent path)))
    (loop until (gethash d *ref-nx-dirs*)
          do (setf (gethash d *ref-nx-dirs*) t)
             (setq d (ref-nx-parent d))))
  (setf (gethash path *ref-nx-files*)
        (ref-octets (if (stringp bytes) (map 'list #'char-code bytes) bytes))))

(defun ref-nx-fs-dump (top)
  "Reference only (tests): print each directory and file below TOP, by path,
   with each file's size and its first 16 bytes"
  (let ((rows nil) (pre (concatenate 'string top "/")))
    (flet ((under (k) (and (> (length k) (length pre)) (string= pre (subseq k 0 (length pre))))))
      (maphash (lambda (k v) (declare (ignore v)) (when (under k) (push (list k nil) rows))) *ref-nx-dirs*)
      (maphash (lambda (k v) (when (under k) (push (list k v) rows))) *ref-nx-files*))
    (dolist (r (sort rows #'string< :key #'first))
      (if (second r)
          (format t "  ~A  ~D bytes~{ ~2,'0X~}~%" (subseq (first r) (length pre)) (length (second r))
                  (coerce (subseq (second r) 0 (min 16 (length (second r)))) 'list))
          (format t "  ~A/~%" (subseq (first r) (length pre)))))))

(defun ref-nx-path (ea len) (ref-host-string ea len))

(defun ref-nx-lookup (p)
  "Reference only: :file, :dir, or the HOST-FS- code of a path that is not there"
  (cond ((gethash p *ref-nx-files*) :file)
        ((gethash p *ref-nx-dirs*) :dir)
        ((let ((d (ref-nx-parent p)))
           (loop (cond ((gethash d *ref-nx-files*) (return t))
                       ((or (gethash d *ref-nx-dirs*) (string= d "")) (return nil)))
                 (setq d (ref-nx-parent d))))
         host-fs-enotdir)
        (t host-fs-enoent)))

(defun ref-nx-children (p)
  "Reference only: the names directly in the directory P, in byte order"
  (let ((names nil) (pre (concatenate 'string p "/")))
    (flet ((add (k)
             (when (and (> (length k) (length pre)) (string= pre (subseq k 0 (length pre)))
                        (not (find #\/ (subseq k (length pre)))))
               (push (subseq k (length pre)) names))))
      (maphash (lambda (k v) (declare (ignore v)) (add k)) *ref-nx-files*)
      (maphash (lambda (k v) (declare (ignore v)) (add k)) *ref-nx-dirs*))
    (sort names #'string<)))

(defun ref-nx-handle (h)
  (and (< h 64) (aref *ref-nx-handles* h)))

(defvar *ref-nx-changes* 0 "Reference only (tests): the changes of the file system asked for so far")
(defvar *ref-nx-stop* nil
  "Reference only (tests): nil, or the change the host refuses, counted from 1: (:from N) it and every one after it,
   which leaves the files as a kit that died there does; (:only N) that one alone")

(defun ref-nx-refused-p ()
  "Reference only: count a change that a host function is about to make -> T when the host refuses it"
  (setq *ref-nx-changes* (+ *ref-nx-changes* 1))
  (and *ref-nx-stop*
       (if (eq (first *ref-nx-stop*) :from)
           (>= *ref-nx-changes* (second *ref-nx-stop*))
           (= *ref-nx-changes* (second *ref-nx-stop*)))))

;;; ---- the host interfaces ----------------------------------------------------------------

;; open the file PATH with FLAGS (Linux's: the access mode in bits 0-1, O_CREAT
;; #o100, O_EXCL #o200, O_TRUNC #o1000) -> a handle, or an error
(defhost host-fs-open ((path u32) (len u32) (flags u32)) s32
  (let* ((p (ref-nx-path path len)) (k (ref-nx-lookup p)))
    (cond
      ((eq k :dir) host-fs-eisdir)
      ((and (eq k :file) (logtest flags #o100) (logtest flags #o200)) host-fs-eexist)
      ((and (not (eq k :file)) (not (logtest flags #o100))) k)
      ((and (not (eq k :file)) (not (eq (ref-nx-lookup (ref-nx-parent p)) :dir)))
       (let ((pk (ref-nx-lookup (ref-nx-parent p)))) (if (eq pk :file) host-fs-enotdir pk)))
      ((and (or (not (eq k :file)) (logtest flags #o1000)) (ref-nx-refused-p)) host-fs-eio)
      (t (let ((h (position nil *ref-nx-handles*)))
           (cond ((null h) host-fs-emfile)
                 (t (when (or (not (eq k :file)) (logtest flags #o1000))
                      (setf (gethash p *ref-nx-files*) (make-array 0 :element-type '(unsigned-byte 8))))
                    (setf (aref *ref-nx-handles* h) (vector p 0 flags))
                    h)))))))

(defhost host-fs-close ((h u32)) s32
  (let ((e (ref-nx-handle h)))
    (cond ((null e) host-fs-ebadf)
          (t (setf (aref *ref-nx-handles* h) nil)
             (if (and (/= (logand (aref e 2) 3) 0) (ref-nx-refused-p)) host-fs-eio 0)))))

;; N bytes at the handle's position into flat EA -> the bytes read
(defhost host-fs-read ((h u32) (ea u32) (n u64)) s64
  (let ((e (ref-nx-handle h)))
    (if (null e)
        host-fs-ebadf
        (let* ((data (gethash (aref e 0) *ref-nx-files*)) (pos (aref e 1))
               (k (max 0 (min n (- (length data) pos)))))
          (dotimes (i k) (mem-write 8 (+ ea i) (aref data (+ pos i))))
          (setf (aref e 1) (+ pos k))
          k))))

;; N bytes of flat EA at the handle's position, the file grown with zeros to
;; reach it -> the bytes written
(defhost host-fs-write ((h u32) (ea u32) (n u64)) s64
  (let ((e (ref-nx-handle h)))
    (cond
      ((or (null e) (= (logand (aref e 2) 3) 0)) host-fs-ebadf)
      ((ref-nx-refused-p) host-fs-eio)
      (t
        (let* ((data (gethash (aref e 0) *ref-nx-files*)) (pos (aref e 1)) (end (+ pos n)))
          (when (> end (length data))
            (let ((v (make-array end :element-type '(unsigned-byte 8) :initial-element 0)))
              (replace v data)
              (setq data v)
              (setf (gethash (aref e 0) *ref-nx-files*) v)))
          (dotimes (i n) (setf (aref data (+ pos i)) (mem-read 8 (+ ea i))))
          (setf (aref e 1) end)
          n)))))

;; WHENCE 0 from the start, 1 from the position, 2 from the end -> the new position
(defhost host-fs-seek ((h u32) (off s64) (whence u32)) s64
  (let ((e (ref-nx-handle h)))
    (if (null e)
        host-fs-ebadf
        (let ((p (+ off (case whence (0 0) (1 (aref e 1)) (t (length (gethash (aref e 0) *ref-nx-files*)))))))
          (cond ((< p 0) host-fs-einval)
                (t (setf (aref e 1) p) p))))))

(defhost host-fs-size ((h u32)) s64
  (let ((e (ref-nx-handle h)))
    (if e (length (gethash (aref e 0) *ref-nx-files*)) host-fs-ebadf)))

;; -> the size of the file PATH, HOST-FS-EISDIR for a directory, or an error
(defhost host-fs-stat ((path u32) (len u32)) s64
  (let* ((p (ref-nx-path path len)) (k (ref-nx-lookup p)))
    (case k (:file (length (gethash p *ref-nx-files*))) (:dir host-fs-eisdir) (t k))))

(defhost host-fs-mkdir ((path u32) (len u32)) s32
  (let* ((p (ref-nx-path path len)) (k (ref-nx-lookup p)) (pk (ref-nx-lookup (ref-nx-parent p))))
    (cond ((member k '(:file :dir)) host-fs-eexist)
          ((eq pk :file) host-fs-enotdir)
          ((not (eq pk :dir)) pk)
          ((ref-nx-refused-p) host-fs-eio)
          (t (setf (gethash p *ref-nx-dirs*) t) 0))))

;; remove the file PATH -> 0 or an error
(defhost host-fs-unlink ((path u32) (len u32)) s32
  (let* ((p (ref-nx-path path len)) (k (ref-nx-lookup p)))
    (case k (:dir host-fs-eisdir) (:file (cond ((ref-nx-refused-p) host-fs-eio) (t (remhash p *ref-nx-files*) 0))) (t k))))

;; remove the empty directory PATH -> 0 or an error
(defhost host-fs-rmdir ((path u32) (len u32)) s32
  (let* ((p (ref-nx-path path len)) (k (ref-nx-lookup p)))
    (cond ((eq k :file) host-fs-enotdir)
          ((not (eq k :dir)) k)
          ((ref-nx-children p) host-fs-enotempty)
          ((ref-nx-refused-p) host-fs-eio)
          (t (remhash p *ref-nx-dirs*) 0))))

;; rename FROM to TO, a directory with what it holds -> 0 or an error (the
;; callers have made sure that TO is not there)
(defhost host-fs-rename ((from u32) (flen u32) (to u32) (tlen u32)) s32
  (let* ((f (ref-nx-path from flen)) (d (ref-nx-path to tlen)) (k (ref-nx-lookup f)))
    (cond
      ((not (member k '(:file :dir))) k)
      ((not (eq (ref-nx-lookup (ref-nx-parent d)) :dir)) host-fs-enoent)
      ((member (ref-nx-lookup d) '(:file :dir)) host-fs-eexist)
      ((ref-nx-refused-p) host-fs-eio)
      (t (let ((pre (concatenate 'string f "/")) (moves nil))
           (dolist (table (list *ref-nx-files* *ref-nx-dirs*))
             (maphash (lambda (key v)
                        (when (or (string= key f)
                                  (and (> (length key) (length pre)) (string= pre (subseq key 0 (length pre)))))
                          (push (list table key v) moves)))
                      table))
           (dolist (m moves) (remhash (second m) (first m)))
           (dolist (m moves)
             (setf (gethash (concatenate 'string d (subseq (second m) (length f))) (first m)) (third m)))
           0)))))

;; entry INDEX of the directory PATH: its name at flat NAME (at most MAX
;; bytes) -> the name's length, plus HOST-FS-DIRENT-DIR for a directory;
;; HOST-FS-ENOENT past the last entry
(defhost host-fs-dirent ((path u32) (len u32) (index u32) (name u32) (max u32)) s32
  (let* ((p (ref-nx-path path len)) (k (ref-nx-lookup p)))
    (cond
      ((eq k :file) host-fs-enotdir)
      ((not (eq k :dir)) k)
      (t (let ((n (nth index (ref-nx-children p))))
           (if (null n)
               host-fs-enoent
               (let ((c (min max (length n))))
                 (dotimes (i c) (mem-write 8 (+ name i) (char-code (char n i))))
                 (+ c (if (gethash (concatenate 'string p "/" n) *ref-nx-dirs*) host-fs-dirent-dir 0)))))))))

;; cut or extend with zeros the file H, open for writing, to SIZE bytes -> 0 or an error
(defhost host-fs-ftruncate ((h u32) (size u64)) s32
  (let ((e (ref-nx-handle h)))
    (if (or (null e) (= (logand (aref e 2) 3) 0) (ref-nx-refused-p))
        (if (or (null e) (= (logand (aref e 2) 3) 0)) host-fs-ebadf host-fs-eio)
        (let ((v (make-array size :element-type '(unsigned-byte 8) :initial-element 0))
              (old (gethash (aref e 0) *ref-nx-files*)))
          (replace v old)
          (setf (gethash (aref e 0) *ref-nx-files*) v)
          0))))

;; the longest name that the platform's file system takes in a folder, in
;; bytes (unix: pathconf's NAME_MAX of its root; an 8.3 file system: 12).
;; Reference: *REF-NX-NAME-MAX*, 255 unless a test sets it
(defvar *ref-nx-name-max* 255 "Reference only: what host-fs-name-max answers")
(defhost host-fs-name-max () u32
  *ref-nx-name-max*)

;; when PATH was last modified, in seconds since 1970 -> that, or an error.
;; Reference: every entry at the same time, 2023-11-14 22:13:20 UTC
(defhost host-fs-mtime ((path u32) (len u32)) s64
  (let ((k (ref-nx-lookup (ref-nx-path path len))))
    (if (member k '(:file :dir)) 1700000000 k)))
