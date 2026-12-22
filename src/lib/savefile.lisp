;;;; savefile.lisp - a save file written whole or not at all: beside it, its bytes counted, then renamed over it.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; A machine that keeps a game's save in the guest's file system (--saves)
;;;; must not open the file itself to write it: a kit stopped in between, or
;;;; a full disk, leaves it empty or short. FILE-WRITE-WHOLE writes PATH.new
;;;; and gives it the name when every byte is there; until then PATH holds
;;;; what it held. PATH.new lies in PATH's folder, as a rename needs it; one
;;;; that a stop left is written over by the next save and never read as the
;;;; save (but on the PS3, whose files are only given the name .new when they
;;;; are whole: tools/ctil/resolute/lv2/lv2.c, fs_recover). The bytes are not
;;;; forced to the disk before the rename: a power cut can still cost them.
;;;;
;;;; A save that is a symbolic link stays one: the file it names is the one
;;;; replaced (host_fs_replace). One that may not be written (read-only) is not
;;;; replaced. Two kits with one save share its PATH.new, and the last to write
;;;; wins, as before.
;;;;
;;;; A save that is there and cannot be opened, or read to its end, is the
;;;; user's and no new one: a machine that ran on without it would write the
;;;; game's next save over it. SAVE-FILE-OPEN and SAVE-FILE-READ say so, and
;;;; the machine runs nothing. A game code that can be in no file's name
;;;; (SAVE-CODE-P: homebrew's is often four zeros) has no save to lose: the
;;;; run goes on and keeps none.
;;;;
;;;; A save file can be longer than the machine's save memory (another program
;;;; put a clock's time after it, or padded it): SAVE-FILE-TAIL brings what is
;;;; past the memory's bytes, so that the whole file is written back.
;;;;
;;;; DEFINE-CARTRIDGE-SAVE is all of it for a machine whose save is named after
;;;; its image and is one piece of memory.
;;;;
;;;; Loaded after XSPE_LIB by the machines that use it (their files.cmake).

(in-package :lib)

(defhost host-fs-open ((path u32) (len u32) (flags u32)) s32 -1)
(defhost host-fs-close ((h u32)) s32 0)
(defhost host-fs-read ((h u32) (ea u32) (n u64)) s64 0)
(defhost host-fs-size ((h u32)) s64 0)
(defhost host-fs-seek ((h u32) (off s64) (whence u32)) s64 off)
(defhost host-fs-write ((h u32) (ea u32) (n u64)) s64 n)
(defhost host-fs-mkdir ((path u32) (len u32)) s32 0)
(defhost host-fs-unlink ((path u32) (len u32)) s32 0)
(defhost host-fs-replace ((from u32) (flen u32) (to u32) (tlen u32)) s32 -1)

;; each of a machine's save files by its number, 0 to 3
(declaim (type (simple-array u8 (4)) *save-file-wait* *save-file-failed*) (type u8 *save-file-last*))
;; the calls left out after a failure; 1: the last write failed, and that was said
(defparameter *save-file-wait* (make-array 4 :element-type 'u8 :initial-element 0))
(defparameter *save-file-failed* (make-array 4 :element-type 'u8 :initial-element 0))
(defparameter *save-file-last* 0)        ; 1: the run ends, no later try comes (SAVE-FILES-LAST)

(defun save-code-p (at tell)
  "can the game code, the 4 guest bytes at AT, be in a file's name on every host? A 0 ends a name, a / divides it.
   TELL 1: said when it cannot"
  (declare (type u32 at) (type u8 tell))
  (dotimes (i 4)
    (let ((c (mem-read 8 (+ at i))))
      ;; " * / : < > ? \ |
      (when (or (< c 32) (= c 34) (= c 42) (= c 47) (= c 58) (= c 60) (= c 62) (= c 63) (= c 92) (= c 124))
        (when (= tell 1)
          (say 0 "save: the game's code (" (hex (mem-read 32 at :be) 8)
               "h) can be in no file's name: the game runs, its save is not kept"))
        (return-from save-code-p nil))))
  t)

(defun save-file-open (path len)
  "the save file named by the LEN bytes at PATH, to read -> its handle; -1 when there is none, a new save; -2 when it is
   there and cannot be opened (said)"
  (declare (type u32 path len))
  (let ((h (host-fs-open path len 0)))
    (declare (type s32 h))
    (if (>= h -1)
        h
        (progn (say 0 "save: " (text path len)
                    " is there and cannot be opened: nothing is run, the file stays as it is")
               -2))))

(defun save-file-read (h path len ea n)
  "the save file open as H, named by the LEN bytes at PATH, to guest EA, N bytes at most -> how many; -2 when it has
   more than could be read (said)"
  (declare (type u32 h path len ea) (type u64 n))
  (let ((size (host-fs-size h)) (got (host-fs-read h ea n)))
    (declare (type s64 size got))
    (if (>= got (max 0 (min size (the s64 n))))
        got
        (progn (say 0 "save: " (text path len)
                    " is there and cannot be read: nothing is run, the file stays as it is")
               -2))))

(defun save-file-size (h)
  "how many bytes the save file open as H has: SAVE-FILE-READ stops at the bytes asked for, and says nothing of more"
  (declare (type u32 h))
  (host-fs-size h))

(defun save-file-close (h)
  "close a save file handle opened by SAVE-FILE-OPEN"
  (declare (type u32 h))
  (host-fs-close h))

(defun save-file-mkdir (path len)
  "create the save directory named by the LEN bytes at PATH"
  (declare (type u32 path len))
  (host-fs-mkdir path len))

(defun file-write-whole (path len ea n)
  "the N guest bytes at EA as the guest file named by the LEN bytes at PATH -> 1; 0 when not every byte could be
   written, and the file is what it was"
  (declare (type u32 path len ea) (type u64 n))
  (let* ((top *stage-top*) (new (stage-alloc (+ len 4))) (nlen (+ len 4)) (r 0))
    (declare (type u32 new nlen) (type u8 r))
    (unless (= new 0)
      (guest-move new path len)
      (put-literal (+ new len) ".new")
      (let ((h (host-fs-open new nlen #o1101)))   ; write, create, truncate
        (when (>= h 0)
          (let ((done (host-fs-write h ea n)))
            (when (and (= (host-fs-close h) 0) (= done n) (= (host-fs-replace new nlen path len) 0)) (setq r 1)))
          (when (= r 0) (host-fs-unlink new nlen)))))
    (setq *stage-top* top)
    r))

(defun save-file-tail (path len ea n max)
  "what the save file named by the LEN bytes at PATH has past the save memory's N bytes at EA, read to EA + N ->
   the bytes of the whole file to write, N when it has no more; 0 when its size cannot be told, the rest cannot be
   read, or it has more than MAX"
  (declare (type u32 path len ea) (type u64 n max))
  (let ((h (host-fs-open path len 0)) (all n))
    (declare (type s32 h) (type u64 all))
    (cond ((>= h 0)
           (let* ((size (host-fs-size h)) (more (- size (the s64 n))))
             (declare (type s64 size more))
             (cond ((< size 0) (setq all 0))
                   ((> more 0)
                    (setq all (if (and (<= size (the s64 max)) (= (host-fs-seek h n 0) n)
                                       (= (host-fs-read h (wrap 32 (+ ea n)) more) more))
                                  (wrap 64 size)
                                  0)))))
           (host-fs-close h))
          ((< h -1) (setq all 0)))
    all))

(defun save-file-waits (k)
  "1: this vertical blank's try to write the machine's save file K is left out, as the last one failed (60 of them)"
  (declare (type u8 k))
  (if (and (> (aref *save-file-wait* k) 0) (= *save-file-last* 0))
      (progn (setf (aref *save-file-wait* k) (- (aref *save-file-wait* k) 1)) 1)
      0))

(defun save-file-tried (k path len done)
  "the machine's save file K was written (DONE 1) or could not be -> its new dirty flag: 0 written; 1 not, said the
   first time, and SAVE-FILE-WAITS leaves out 60 vertical blanks"
  (declare (type u8 k done) (type u32 path len))
  (cond ((= done 1)
         (when (= (aref *save-file-failed* k) 1) (say 0 "save: " (text path len) " is written again"))
         (setf (aref *save-file-failed* k) 0 (aref *save-file-wait* k) 0)
         0)
        (t (cond ((= *save-file-last* 1)
                  (say 0 "save: cannot write " (text path len)
                       " at the end of the run: what changed since it was last written is lost"))
                 ((= (aref *save-file-failed* k) 0)
                  (say 0 "save: cannot write " (text path len) ": the file stays as it was; tried again later")))
           (setf (aref *save-file-failed* k) 1 (aref *save-file-wait* k) 60)
           1)))

(defun save-file-flush (k path len ea n)
  "the machine's save file K changed, at a vertical blank -> its new dirty flag, SAVE-FILE-TRIED's. N 0,
   SAVE-FILE-TAIL's failure, is a write that failed"
  (declare (type u8 k) (type u32 path len ea) (type u64 n))
  (if (= (save-file-waits k) 1)
      1
      (save-file-tried k path len (if (and (/= n 0) (= (file-write-whole path len ea n) 1)) 1 0))))

(defmacro save-files-last (&body flush)
  "FLUSH, a machine's own, as the run ends: a save not yet written is tried once more, and its loss said"
  `(progn (setq *save-file-last* 1) ,@flush (setq *save-file-last* 0)))

(defconstant save-file-max #x100000)    ; the longest save file of a cartridge, with what other programs put after it

(defun save-file-rest (path len ea n got)
  "GOT, SAVE-FILE-READ's answer for the N bytes of save memory at EA; -2 for a file that has more behind them than could
   be written back (said)"
  (declare (type u32 path len ea) (type u64 n) (type s64 got))
  (if (or (< got (the s64 n)) (/= (save-file-tail path len ea n save-file-max) 0))
      got
      (progn (say 0 "save: " (text path len) " has more than " (udec save-file-max)
                  " bytes or cannot be read: nothing is run, the file stays as it is")
             -2)))

(defmacro define-cartridge-save (load store dir name name-len buf ea)
  "LOAD and STORE, a cartridge's save file FS-ROOT/DIR/NAME.sav (NAME the image's file name: NAME-LEN bytes at the guest
   address NAME). BUF holds a staging buffer of 4096 bytes for its path. The save memory is at EA, with SAVE-FILE-MAX
   bytes of its own. (LOAD n) reads its N bytes: how many the file had, -1 when there is none, -2 when it cannot be read
   whole or has more than SAVE-FILE-MAX (said; nothing is to run). (STORE n) writes them, with what the file has past
   them -> the new dirty flag, SAVE-FILE-FLUSH's"
  (let ((path (intern (format nil "~A-PATH" (symbol-name load)) *package*)) (dir-path (format nil "/~A/" dir)))
    `(progn
       (defun ,path ()
         ,(format nil "\"~ANAME.sav\" in staging -> its length" dir-path)
         (when (= ,buf 0) (setq ,buf (stage-alloc 4096)))
         (let ((n (put-literal ,buf ,dir-path)) (k (min ,name-len 3000)))
           (declare (type u32 n k))
           (dotimes (j k) (mem-write 8 (+ ,buf n j) (mem-read 8 (+ ,name j))))
           (+ n k (put-literal (+ ,buf n k) ".sav"))))
       (defun ,load (n)
         (declare (type u32 n))
         (let* ((len (,path))
                (h (progn (save-file-mkdir ,buf ,(1- (length dir-path))) (save-file-open ,buf len)))
                (got h))
           (declare (type u32 len) (type s32 h) (type s64 got))
           (when (>= h 0)
             (setq got (save-file-read h ,buf len ,ea n))
             (save-file-close h)
             (setq got (save-file-rest ,buf len ,ea n got)))
           got))
       (defun ,store (n)
         (declare (type u32 n))
         (let ((len (,path)))
           (declare (type u32 len))
           (save-file-flush 0 ,buf len ,ea (save-file-tail ,buf len ,ea n save-file-max)))))))
