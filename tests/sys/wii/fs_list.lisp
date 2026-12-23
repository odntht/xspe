;;;; fs_list.lisp - /dev/fs READDIR on a directory, on a file and on a path that is not there.
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;; The answers: [DOLPHIN] IOS/FS/HostBackend/FS.cpp ReadDirectory (a file: Invalid, -101; nothing there: NotFound, -106).

(in-package :sys.gc)

(defun put-path (pa s)
  (dotimes (i (length s)) (gc-write8 (+ pa i) (char-code (char s i))))
  (gc-write8 (+ pa (length s)) 0))

(defun s32-of (v) (if (>= v #x80000000) (- v #x100000000) v))

(defun make-file (path)
  "ISFS_CREATEFILE of PATH, all permissions"
  (dotimes (i 76) (gc-write8 (+ #x10010000 i) 0))
  (put-path (+ #x10010000 6) path)
  (dotimes (i 3) (gc-write8 (+ #x10010000 70 i) 3))
  (s32-of (ios-fs-ioctl #x09 #x10010000 76 0 0)))

(defun list-count (path)
  "READDIR's form that only counts: the answer and the count, 77 where none was written"
  (put-path #x10011000 path)
  (gc-write32 #x10012000 77)
  (gc-write32 #x10013000 #x10011000) (gc-write32 #x10013004 64)
  (gc-write32 #x10013008 #x10012000) (gc-write32 #x1001300C 4)
  (let ((r (ios-fs-ioctlv #x04 1 1 #x10013000)))
    (list (s32-of r) (gc-read32 #x10012000))))

(defun list-names (path)
  "READDIR's form that gives the names: the answer and the count"
  (put-path #x10011000 path)
  (gc-write32 #x10012000 77) (gc-write32 #x10012010 8)
  (gc-write32 #x10013000 #x10011000) (gc-write32 #x10013004 64)
  (gc-write32 #x10013008 #x10012010) (gc-write32 #x1001300C 4)
  (gc-write32 #x10013010 #x10014000) (gc-write32 #x10013014 104)
  (gc-write32 #x10013018 #x10012000) (gc-write32 #x1001301C 4)
  (let ((r (ios-fs-ioctlv #x04 2 2 #x10013000)))
    (list (s32-of r) (gc-read32 #x10012000))))

(gc-reset)
(dol-boot)
(format t "create /tmp/a.bin: ~D~%" (make-file "/tmp/a.bin"))
(dolist (path '("/tmp" "/tmp/a.bin" "/shared2/sys/SYSCONF" "/tmp/none" "/none/a.bin"))
  (format t "~A: count ~{~D, ~D~}; names ~{~D, ~D~}~%" path (list-count path) (list-names path)))
