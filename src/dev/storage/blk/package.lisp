;;;; package.lisp - the DEV.STORAGE.BLK package: a block medium over a host image (raw, sparse, CKD), under a write overlay.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :dev.storage.blk
  (:use :cl :core :lib)
  (:export
    #:blk #:make-blk #:blk-open #:blk-open-ckd #:blk-cckd #:blk-origin #:blk-close #:blk-present-p #:blk-bytes
    #:blk-sparse #:blk-chunks #:blk-written
    #:blk-overlay #:blk-set-overlay #:blk-share #:blk-read #:blk-write #:+blk-overlay-max+
    #:blk-writable-p #:blk-store #:blk-commit #:blk-rw #:blk-ovf
    #:*blk-disks* #:blk-state-note #:blk-state-forget #:blk-state-check
    #:*opt-commit* #:*opt-commit-given* #:blk-commit-wanted #:blk-commit-check #:blk-disk-store
    #:+blk-store-run+ #:+blk-store-new+ #:+blk-store-loaded+ #:+blk-store-rw+ #:+blk-store-refused+))
