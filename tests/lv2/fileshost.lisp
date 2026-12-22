;;;; fileshost.lisp - the host files in Lisp (src/os/lv2/host.lisp) under their C names, for files.c.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :lib)

(define-entry files-open "host_file_open" (path len) (declare (type u32 path len)) (host-file-open path len))
(define-entry files-size "host_file_size" (h) (declare (type u32 h)) (host-file-size h))
(define-entry files-read "host_file_read" (h off ea n) (declare (type u32 h ea n) (type u64 off)) (host-file-read h off ea n))
(define-entry files-close "host_file_close" (h) (declare (type u32 h)) (host-file-close h))
