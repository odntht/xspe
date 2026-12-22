;;;; struct.lisp - the structs of LV2's calls that both sides of them use.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(in-package :os.lv2)

;; sys_fs_stat's and sys_fs_fstat's: 52 bytes, its 64-bit words on 4
(define-guest-struct cell-fs-stat (:pack 4)
  (mode s32) (uid s32) (gid s32) (atime s64) (mtime s64) (ctime s64) (size u64) (blksize u64))
