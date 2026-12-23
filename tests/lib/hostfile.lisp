;;;; hostfile.lisp - host files written: HOST-FILE-CREATE and HOST-FILE-WRITE, read back, and their refusals
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Evaluated (lib_hostfile: the reference store of src/lib/hosts.lisp) and lowered (lower_lib_hostfile: the
;;;; unix resolute, a real file hostfile-t.bin in the test's folder); both print the same. A file made, written at
;;;; offsets (over its bytes, past its end with a gap that reads as zeros), read back through the same handle and
;;;; through HOST-FILE-OPEN, opened again by HOST-FILE-OPEN-RW (its bytes kept) and written, removed
;;;; (HOST-FILE-REMOVE), made again (emptied); a write through a read-only handle, a closed one, one never
;;;; opened, a path that names a folder, and an open or a remove of a removed file, each refused.

(in-package :lib)

(defun hf-say (what v)
  (declare (type (signed-byte 64) v))
  (host-write-string what) (host-write-string ": ") (host-write-dec v) (host-newline))

(defun hf-dump (ea n)
  "the N bytes at EA, a dot for a zero"
  (declare (type u32 ea n))
  (host-write-string "  [")
  (dotimes (i n)
    (let ((c (mem-read 8 (+ ea i))))
      (declare (type u8 c))
      (host-write-char (if (= c 0) 46 c))))
  (host-write-string "]") (host-newline))

(define-entry main "main" ()
  (let ((name #x1000) (text #x1100) (back #x1200) (dir #x1300))
    (declare (type u32 name text back dir))
    (put-literal name "hostfile-t.bin")
    (put-literal text "hello worldXY!!")
    (put-literal dir "hostfile-no/")
    (let ((h (host-file-create name 14)))
      (declare (type (signed-byte 32) h))
      (hf-say "create" (if (>= h 0) 0 h))
      (hf-say "write 11 at 0" (host-file-write (wrap 32 h) 0 text 11))
      (hf-say "write 2 at 6" (host-file-write (wrap 32 h) 6 (+ text 11) 2))
      (hf-say "write 2 at 14" (host-file-write (wrap 32 h) 14 (+ text 13) 2))
      (hf-say "size" (host-file-size (wrap 32 h)))
      (hf-say "read 16 at 0" (host-file-read (wrap 32 h) 0 back 16))
      (hf-dump back 16)
      (hf-say "close" (host-file-close (wrap 32 h)))
      (hf-say "the time, after 2020" (if (> (host-file-time name 14) 1577836800) 1 0))
      (hf-say "write, closed" (host-file-write (wrap 32 h) 0 text 1)))
    (let ((h (host-file-open name 14)))
      (declare (type (signed-byte 32) h))
      (hf-say "open" (if (>= h 0) 0 h))
      (hf-say "size" (host-file-size (wrap 32 h)))
      (dotimes (i 16) (mem-write 8 (+ back i) 0))
      (hf-say "read 5 at 4" (host-file-read (wrap 32 h) 4 back 5))
      (hf-dump back 5)
      (hf-say "write, read only" (host-file-write (wrap 32 h) 0 text 1))
      (host-file-close (wrap 32 h)))
    (let ((h (host-file-open-rw name 14)))
      (declare (type (signed-byte 32) h))
      (hf-say "open read-write" (if (>= h 0) 0 h))
      (hf-say "size, kept" (host-file-size (wrap 32 h)))
      (hf-say "write 2 at 0" (host-file-write (wrap 32 h) 0 (+ text 11) 2))
      (hf-say "size" (host-file-size (wrap 32 h)))
      (hf-say "read 16 at 0" (host-file-read (wrap 32 h) 0 back 16))
      (hf-dump back 16)
      (host-file-close (wrap 32 h)))
    (hf-say "remove" (host-file-remove name 14))
    (hf-say "open, removed" (host-file-open name 14))
    (hf-say "the time, removed" (host-file-time name 14))
    (hf-say "open read-write, removed" (host-file-open-rw name 14))
    (hf-say "remove, removed" (host-file-remove name 14))
    (hf-say "write, never opened" (host-file-write 15 0 text 1))
    (hf-say "create a folder's path" (host-file-create dir 12))
    (let ((h (host-file-create name 14)))
      (declare (type (signed-byte 32) h))
      (hf-say "create again, size" (host-file-size (wrap 32 h)))
      (host-file-close (wrap 32 h)))))

#-ctil (main)
