;;;; fileshost.lisp - the host files in Lisp (src/os/lv2/host.lisp) under their C names, for files.c.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :lib)

(define-entry files-open "host_file_open" (path len) (declare (type u32 path len)) (host-file-open path len))
(define-entry files-size "host_file_size" (h) (declare (type u32 h)) (host-file-size h))
(define-entry files-read "host_file_read" (h off ea n) (declare (type u32 h ea n) (type u64 off)) (host-file-read h off ea n))
(define-entry files-close "host_file_close" (h) (declare (type u32 h)) (host-file-close h))
(define-entry files-create "host_file_create" (path len) (declare (type u32 path len)) (host-file-create path len))
(define-entry files-write "host_file_write" (h off ea n) (declare (type u32 h ea n) (type u64 off)) (host-file-write h off ea n))
(define-entry files-exec-p "host_file_exec_p" (path len) (declare (type u32 path len)) (host-file-exec-p path len))
(define-entry files-dirent "host_file_dirent" (path len index name max) (declare (type u32 path len index name max))
  (host-file-dirent path len index name max))
(define-entry files-time "host_file_time" (path len) (declare (type u32 path len)) (host-file-time path len))
(define-entry files-replace "host_file_replace" (path len ea n) (declare (type u32 path len ea n)) (host-file-replace path len ea n))
(define-entry files-user-dir "host_user_dir" (which ea max) (declare (type u32 which ea max)) (host-user-dir which ea max))
(define-entry files-mkdir "host_file_mkdir" (path len) (declare (type u32 path len)) (host-file-mkdir path len))
(define-entry files-child-start "host_child_start" (slot ea len) (declare (type u32 slot ea len)) (host-child-start slot ea len))
(define-entry files-exec-run "host_exec_run" (ea len) (declare (type u32 ea len)) (host-exec-run ea len))
