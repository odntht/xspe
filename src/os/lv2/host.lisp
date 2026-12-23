;;;; host.lisp - host functions of a kit that runs on LV2, in Lisp over LV2's calls: the host files, a folder's names and
;;;; another program's start (src/lib/hosts.lisp).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A host layer (src/hostisa/body.lisp): a kit loads it in the place of the same functions of tools/ctil/resolute/lv2/lv2.c
;;;; when XSPE_LV2_LISP_HOST is on (cmake/lv2plat.cmake). They answer as the C ones do;
;;;; those from HOST-FILE-CREATE on have none in C.
;;;;
;;;; What is left to C:
;;;;   HOST-LV2-SC           the system call itself, the one instruction
;;;;   HOST-LV2-SYNC         the barrier between this thread's memory accesses and an SPU's, one instruction too
;;;;   HOST-LV2-ANSWER       the line that an error of LV2's prints
;;;;   HOST-LV2-FILE-PATH    a guest's name as a path of LV2's: the folder the program is in is known there
;;;;   HOST-LV2-START        another program in the place of this one: a function of the firmware's library
;;;; and the argument block and the address of guest memory, as for a driver's kernel (HOST-DEV-ARG-ADDR,
;;;; HOST-DEV-GUEST-ADDR, src/core/kmd.lisp).

(in-package :os.lv2)

(defhost host-lv2-sc ((nr u32) (a u64) (b u64) (c u64) (d u64) (e u64) (f u64) (g u64) (h u64)) s64
  "LV2's call NR with A to H in r3 to r10 -> r3"
  (error "HOST-LV2-SC ~D: no LV2 here" nr))

(defhost host-lv2-sync () nil
  "what this thread wrote before is seen before what it writes after, and what it reads after is read after (sync)"
  nil)

(defhost host-lv2-answer ((call string) (nr u32) (what string) (expected u32) (r s64)) s64
  "R, LV2's answer to CALL; an error but EXPECTED (0: none) is said, with WHAT the call was for"
  r)

(defhost host-lv2-file-path ((name u32) (len u32)) u32
  "the LEN bytes of guest memory at NAME as a path that LV2 takes (one with no / in front is of the program's folder) ->
   the path's address, 0 when it does not fit. The path stays until the next call"
  0)

(defhost host-lv2-file-answer ((call string) (nr u32) (expected u32) (r s64)) s64
  "HOST-LV2-ANSWER for the path that HOST-LV2-FILE-PATH gave last"
  r)

(defhost host-lv2-start ((path u32) (argv u64)) s32
  "the program at PATH (HOST-LV2-FILE-PATH's) in the place of this one, with ARGV, an array of 32-bit addresses with a 0 at
   its end, after its own name: no return, but -1 when it does not start"
  -1)

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defun lv2-out-bytes (type)
    (case type ((u32 s32 u64 s64) 8) (t (* 8 (ceiling (car (gethash (symbol-name type) lib::*guest-structs*)) 8)))))

  (defun lv2-out-value (type off)
    "the form of what LV2 wrote through the argument at OFF of the argument block: a number, or OFF for a struct"
    (case type
      (u64 `(host-dev-arg-get64 ,off))
      (s64 `(sext 64 (host-dev-arg-get64 ,off)))
      (u32 `(host-dev-arg-get32 ,off))
      (s32 `(sext 32 (host-dev-arg-get32 ,off)))
      (t off))))

(defmacro lv2-call ((name what &optional (expected 0)) &rest args)
  "LV2's call NAME with ARGS, the arguments that it reads -> its answer, then what it wrote through each other argument
   (LV2-OUT-VALUE). WHAT says what the call is for where an error is said, NIL for HOST-LV2-FILE-PATH's path; :QUIET says
   none"
  (let* ((d (or (svc-decl-by-name name) (error "LV2-CALL ~S: svc.lisp declares no such call" name)))
         (params (getf (fourth d) :args))
         (reads (remove-if #'consp params :key #'second))
         (off 0) (regs nil) (outs nil) (clear nil))
    (unless (= (length args) (length reads))
      (error "LV2-CALL ~A: ~D arguments given, and it reads ~D:~{ ~(~A~)~}" name (length args) (length reads)
             (mapcar #'first reads)))
    (dolist (p params)
      (if (consp (second p))
          (let* ((type (second (second p))) (bytes (lv2-out-bytes type)))
            (push `(host-dev-arg-addr ,off) regs)
            (push (lv2-out-value type off) outs)
            (dotimes (i (floor bytes 8)) (push `(host-dev-arg-set64 ,(+ off (* 8 i)) 0) clear))
            (incf off bytes))
          (push `(wrap 64 ,(pop args)) regs)))
    (loop while (< (length regs) 8) do (push 0 regs))
    `(progn
       ,@(reverse clear)
       (let ((r (host-lv2-sc ,(first d) ,@(reverse regs))))
         (declare (type s64 r))
         (values ,(case what
                    ((nil) `(host-lv2-file-answer ,name ,(first d) ,expected r))
                    (:quiet 'r)
                    (t `(host-lv2-answer ,name ,(first d) ,what ,expected r)))
                 ,@(reverse outs))))))

(defconstant +lv2-enoent+ #x80010006)
(defconstant +lv2-estat+ #x8001000F)
(defconstant +lv2-enodev+ #x8001002D)
(defconstant +lv2-enotmounted+ #x8001003A)

;;; ---- host files -------------------------------------------------------------------------------

(declaim (type (simple-array (signed-byte 32) (16)) *host-fds*))
(defvar *host-fds* (make-array 16 :element-type '(signed-byte 32) :initial-element 0)
  "a host file's descriptor of LV2's + 1, 0: none")

(defun host-fd (h)
  "the descriptor of the host file H, negative when it is not open"
  (declare (type u32 h))
  (if (< h 16) (- (aref *host-fds* h) 1) -1))

(defun host-fd-free ()
  "a place of the table with no file, 16: none"
  (dotimes (i 16 16) (when (= (aref *host-fds* i) 0) (return i))))

(defhost-body lib:host-file-open (name len)
  (let ((path (host-lv2-file-path name len)) (h (host-fd-free)))
    (declare (type u32 path h))
    (cond ((= path 0) lib:host-file-enoent)
          ((= h 16) lib:host-file-emfile)
          (t (multiple-value-bind (r fd) (lv2-call ("sys_fs_open" nil +lv2-enoent+) path 0 0 0 0)
               (cond ((/= r 0) lib:host-file-enoent)
                     (t (setf (aref *host-fds* h) (+ fd 1)) h)))))))

(defhost-body lib:host-file-size (h)
  (let ((fd (host-fd h)))
    (if (< fd 0)
        lib:host-file-ebadf
        (multiple-value-bind (r sb) (lv2-call ("sys_fs_fstat" "a file's size") fd)
          (if (/= r 0)
              lib:host-file-eio
              (the s64 (host-dev-arg-get64 (+ sb (guest-offset cell-fs-stat size)))))))))

(defhost-body lib:host-file-read (h off ea n)
  (let ((fd (host-fd h)) (n (min n (- (build-value :mem-size #x100000000) ea))) (done 0))
    (declare (type u32 n done))
    (if (< fd 0)
        lib:host-file-ebadf
        (multiple-value-bind (r pos) (lv2-call ("sys_fs_lseek" "a file's position") fd off 0)
          (declare (ignore pos))
          (loop while (and (= r 0) (< done n)) do
            (multiple-value-bind (e k)
                (lv2-call ("sys_fs_read" "a file's bytes") fd (host-dev-guest-addr (+ ea done) (- n done)) (- n done))
              (when (and (= e 0) (= k 0)) (return))
              (setq r e done (wrap 32 (+ done k)))))
          (if (/= r 0) lib:host-file-eio done)))))

(defhost-body lib:host-file-close (h)
  (let ((fd (host-fd h)))
    (cond ((< fd 0) lib:host-file-ebadf)
          (t (multiple-value-bind (r) (lv2-call ("sys_fs_close" "a file") fd) (declare (ignore r)))
             (setf (aref *host-fds* h) 0)
             0))))

;; for reading and writing, made when it is not there and emptied when it is. Its mode is said again: the one given to the
;; open is not enough for LV2 (lv2.c, file_open), and a FAT drive has none, whatever it answers
(defhost-body lib:host-file-create (name len)
  (let ((path (host-lv2-file-path name len)) (h (host-fd-free)))
    (declare (type u32 path h))
    (setq *dir-len* 0)
    (cond ((= path 0) lib:host-file-enoent)
          ((= h 16) lib:host-file-emfile)
          (t (multiple-value-bind (r fd) (lv2-call ("sys_fs_open" nil) path #o1102 #o666 0 0)
               (cond ((/= r 0) lib:host-file-enoent)
                     (t (multiple-value-bind (m) (lv2-call ("sys_fs_chmod" :quiet) path #o666) (declare (ignore m)))
                        (setf (aref *host-fds* h) (+ fd 1))
                        h)))))))

(defhost-body lib:host-file-write (h off ea n)
  (let ((fd (host-fd h)) (n (min n (- (build-value :mem-size #x100000000) ea))) (done 0))
    (declare (type u32 n done))
    (if (< fd 0)
        lib:host-file-ebadf
        (multiple-value-bind (r pos) (lv2-call ("sys_fs_lseek" "a file's position") fd off 0)
          (declare (ignore pos))
          (loop while (and (= r 0) (< done n)) do
            (multiple-value-bind (e k)
                (lv2-call ("sys_fs_write" "a file's bytes") fd (host-dev-guest-addr (+ ea done) (- n done)) (- n done))
              ;; (none written and no error: a full disk must not be asked for ever)
              (setq r (if (and (= e 0) (= k 0)) -1 e) done (wrap 32 (+ done k)))))
          (if (/= r 0) lib:host-file-eio done)))))

;; a file that is there and no folder: a file of LV2's does not say whether it is a program
(defhost-body lib:host-file-exec-p (name len)
  (let ((path (host-lv2-file-path name len)))
    (declare (type u32 path))
    (if (= path 0)
        0
        (multiple-value-bind (r sb) (lv2-call ("sys_fs_stat" nil +lv2-enoent+) path)
          (if (and (= r 0) (= (logand (host-dev-arg-get32 (+ sb (guest-offset cell-fs-stat mode))) #o170000) #o100000))
              1
              0)))))

;;; ---- a folder's names: read once and kept, by their bytes, since LV2 gives them in no order --------------------

(defconstant +dir-max+ 4096)
(defconstant +dir-text+ 65536)
(declaim (type (simple-array (unsigned-byte 8) (65536)) *dir-text*) (type (simple-array (unsigned-byte 32) (4096)) *dir-at*)
         (type (simple-array (unsigned-byte 8) (1024)) *dir-name*) (type u32 *dir-n* *dir-used* *dir-len*))
(defvar *dir-text* (make-array 65536 :element-type '(unsigned-byte 8) :initial-element 0)
  "each name: 1 for a folder or 0, the name, a NUL")
(defvar *dir-at* (make-array 4096 :element-type '(unsigned-byte 32) :initial-element 0) "where each name starts")
(defvar *dir-name* (make-array 1024 :element-type '(unsigned-byte 8) :initial-element 0) "the folder, as it was asked for")
(defvar *dir-n* 0)
(defvar *dir-used* 0)
(defvar *dir-len* 0 "*DIR-NAME*'s bytes, 0: no folder is kept")

(defun dir-below (i k)
  "is name I before name K?"
  (declare (type u32 i k))
  (let ((a (aref *dir-at* i)) (b (aref *dir-at* k)))
    (declare (type u32 a b))
    (loop
      (let ((x (aref *dir-text* a)) (y (aref *dir-text* b)))
        (when (or (/= x y) (= x 0)) (return (< x y)))
        (setq a (+ a 1) b (+ b 1))))))

(defun dir-swap (i k)
  (declare (type u32 i k))
  (let ((at (aref *dir-at* i)))
    (setf (aref *dir-at* i) (aref *dir-at* k) (aref *dir-at* k) at)
    nil))

(defun dir-sift (i n)
  "the heap of the first N names, the last by its bytes on top, put right below I"
  (declare (type u32 i n))
  (loop
    (let ((k (+ (* 2 i) 1)))
      (declare (type u32 k))
      (when (>= k n) (return nil))
      (when (and (< (+ k 1) n) (dir-below k (+ k 1))) (setq k (+ k 1)))
      (unless (dir-below i k) (return nil))
      (dir-swap i k)
      (setq i k))))

(defun dir-sort ()
  (let ((i (ash *dir-n* -1)) (n *dir-n*))
    (declare (type u32 i n))
    (loop while (> i 0) do (setq i (- i 1)) (dir-sift i n))
    (loop while (> n 1) do
      (setq n (- n 1))
      (dir-swap 0 n)
      (dir-sift 0 n))
    nil))

(defun arg-byte (off)
  "a byte of the argument block"
  (declare (type u32 off))
  (ldb (byte 8 (- 56 (* 8 (logand off 7)))) (host-dev-arg-get64 (logand off #xFFFFFFF8))))

(defun dir-add (d)
  "the name of the CELL-FS-DIRENT at D of the argument block -> 0, 1 when there is no room for it"
  (declare (type u32 d))
  (let ((name (+ d (guest-offset cell-fs-dirent d-name))) (k 0))
    (declare (type u32 name k))
    (loop while (and (< k 255) (/= (arg-byte (+ name k)) 0)) do (setq k (+ k 1)))
    (cond ((or (= k 0) (and (= (arg-byte name) 46) (or (= k 1) (and (= k 2) (= (arg-byte (+ name 1)) 46))))) 0)
          ((or (= *dir-n* +dir-max+) (> (+ *dir-used* k 2) +dir-text+)) 1)
          (t (setf (aref *dir-text* *dir-used*) (if (= (arg-byte (+ d (guest-offset cell-fs-dirent d-type))) 1) 1 0)
                   (aref *dir-at* *dir-n*) (+ *dir-used* 1))
             (dotimes (i k) (setf (aref *dir-text* (+ *dir-used* 1 i)) (arg-byte (+ name i))))
             (setf (aref *dir-text* (+ *dir-used* 1 k)) 0)
             (setq *dir-used* (+ *dir-used* k 2) *dir-n* (+ *dir-n* 1))
             0))))

(defun dir-kept-p (name len)
  "is the folder that is kept the one named by the LEN bytes at NAME?"
  (declare (type u32 name len))
  (and (/= len 0) (= len *dir-len*)
       (dotimes (i len t) (when (/= (mem-read 8 (+ name i)) (aref *dir-name* i)) (return nil)))))

(defun dir-absent-p (r)
  "is R, the answer to an open, that nothing is there: no such name, or a drive that is not plugged in?"
  (declare (type s64 r))
  (let ((e (wrap 32 r)))
    (or (= e +lv2-enoent+) (= e +lv2-enodev+) (= e +lv2-enotmounted+))))

(defmacro lv2-file-error (name r)
  "R, an error of the call NAME that was made :QUIET, said with HOST-LV2-FILE-PATH's path"
  `(host-lv2-file-answer ,name ,(first (svc-decl-by-name name)) 0 ,r))

(defun dir-list (name len)
  "the names in the folder named by the LEN bytes at NAME read -> 0, or a host file's error"
  (declare (type u32 name len))
  (let ((path (host-lv2-file-path name len)) (full 0))
    (declare (type u32 path full))
    (setq *dir-len* 0 *dir-n* 0 *dir-used* 0)
    (if (or (= path 0) (> len 1024))
        lib:host-file-enoent
        (multiple-value-bind (r fd) (lv2-call ("sys_fs_opendir" :quiet) path)
          (cond ((dir-absent-p r) lib:host-file-enoent)
                ((/= r 0) (lv2-file-error "sys_fs_opendir" r) lib:host-file-eio)
                (t (loop
                     (multiple-value-bind (e d got) (lv2-call ("sys_fs_readdir" nil) fd)
                       (setq r e)
                       (when (or (/= e 0) (= got 0)) (return))
                       (when (= (dir-add d) 1) (setq full 1) (return))))
                   (multiple-value-bind (c) (lv2-call ("sys_fs_closedir" nil) fd) (declare (ignore c)))
                   (when (= full 1)
                     (host-write-string "a folder's names past the first ")
                     (host-write-udec *dir-n*)
                     (host-write-string " are not listed")
                     (host-newline))
                   (cond ((/= r 0) lib:host-file-eio)
                         (t (dir-sort)
                            (dotimes (i len) (setf (aref *dir-name* i) (mem-read 8 (+ name i))))
                            (setq *dir-len* len)
                            0))))))))

(defhost-body lib:host-file-dirent (path len index name max)
  (let ((r (if (dir-kept-p path len) 0 (dir-list path len))))
    (declare (type s32 r))
    (cond ((/= r 0) r)
          ((>= index *dir-n*) lib:host-file-enoent)
          (t (let ((at (aref *dir-at* index)) (k 0))
               (declare (type u32 at k))
               (loop while (and (< k max) (/= (aref *dir-text* (+ at k)) 0)) do
                 (mem-write 8 (+ name k) (aref *dir-text* (+ at k)))
                 (setq k (+ k 1)))
               (if (= (aref *dir-text* (- at 1)) 1) (+ k #x10000) k))))))

;;; ---- another program ---------------------------------------------------------------------------

;; The program comes in the place of this one, so nothing waits for its end: a program that is not its folder's EBOOT.BIN
;; starts that one again when it is through (lv2.c). The array of addresses is in the argument block, two in a word
(defhost-body lib:host-exec-run (ea len)
  (let ((path (host-lv2-file-path ea (lib:cstr-len ea len))) (at 0) (n 0) (half 0))
    (declare (type u32 path at n) (type u64 half))
    (cond
      ((or (= path 0) (= len 0) (/= (mem-read 8 (+ ea (- len 1))) 0)) -1)
      (t
       (loop while (and (< at len) (< n 63)) do
         (setq at (+ at (lib:cstr-len (+ ea at) (- len at)) 1))
         (let ((a (if (< at len) (host-dev-guest-addr (+ ea at) 1) 0)))
           (declare (type u64 a))
           (if (logbitp 0 n)
               (host-dev-arg-set64 (* 4 (- n 1)) (logior (wrap 64 (ash half 32)) a))
               (setq half a))
           (setq n (+ n 1))))
       ;; a 0 behind them, in the word that is begun or in one of its own
       (host-dev-arg-set64 (* 4 (- n (logand n 1))) (if (logbitp 0 n) (wrap 64 (ash half 32)) 0))
       (host-lv2-start path (host-dev-arg-addr 0))))))

;; LV2 says a file's times in seconds since 1970, as its clock is
(defhost-body lib:host-file-time (name len)
  (let ((path (host-lv2-file-path name len)))
    (declare (type u32 path))
    (if (= path 0)
        lib:host-file-enoent
        (multiple-value-bind (r sb) (lv2-call ("sys_fs_stat" nil +lv2-enoent+) path)
          (if (/= r 0) lib:host-file-enoent (the s64 (host-dev-arg-get64 (+ sb (guest-offset cell-fs-stat mtime)))))))))

;; a folder that is there already is as good as made; a file of that name is not
(defhost-body lib:host-file-mkdir (name len)
  (let ((path (host-lv2-file-path name len)))
    (declare (type u32 path))
    (setq *dir-len* 0)
    (if (= path 0)
        lib:host-file-enoent
        (progn
          (multiple-value-bind (m) (lv2-call ("sys_fs_mkdir" :quiet) path #o777) (declare (ignore m)))
          (multiple-value-bind (r sb) (lv2-call ("sys_fs_stat" nil +lv2-enoent+) path)
            (if (and (= r 0) (= (logand (host-dev-arg-get32 (+ sb (guest-offset cell-fs-stat mode))) #o170000) #o040000))
                0
                lib:host-file-enoent))))))

;; a console has no users' folders: the menu's settings are beside it
(defhost-body lib:host-user-dir (which ea max) (progn which ea max -1))

;; no program runs beside another one here
(defhost-body lib:host-child-start (slot ea len) (progn slot ea len -3))
(defhost-body lib:host-child-read (slot ea max) (progn slot ea max -1))
(defhost-body lib:host-child-end (slot) (progn slot -1))
(defhost-body lib:host-child-stop (slot) (progn slot nil))

(defhost-body lib:host-code-epoch-kern ()
  ;; no library routine has machine code of its own here (none is written for the PPU), so none ever has to be made again
  0)
