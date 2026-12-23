;;;; package.lisp - the DEV.STORAGE.CKD package: a count-key-data DASD control unit and its disks, over CKD images.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :dev.storage.ckd
  (:use :cl :core :lib :dev :dev.storage.blk)
  (:export
    #:+ckd-units+ #:*ckd-buf* #:*ckd* #:ckdcu
    #:ckd-attach #:ckd-set-overlay #:ckd-store #:ckd-start #:ckd-ccw #:ckd-forget #:ckd-set-devnum
    #:ckd-present-p #:ckd-devtype #:ckd-model #:ckd-cyls #:ckd-heads #:ckd-sense-byte #:ckd-avail #:ckd-written
    #:+st-sm+ #:+st-ce+ #:+st-de+ #:+st-uc+ #:+st-ux+))
