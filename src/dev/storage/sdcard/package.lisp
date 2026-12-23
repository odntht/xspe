;;;; package.lisp - the DEV.STORAGE.SDCARD package: an SD memory card on its CMD and DAT lines.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :dev.storage.sdcard
  (:use :cl :core :lib :dev :dev.storage.blk)
  (:export
    #:sdcard #:make-sdcard #:sd-insert #:sd-present-p #:sd-power-up #:sd-command #:sd-resp #:sd-state
    #:sd-rca #:sd-ocr #:sd-v18 #:sd-width #:sd-access #:sd-blocks #:sd-data-size #:sd-data-read #:sd-src
    #:sd-left #:sd-data-write #:sd-set-overlay #:sd-written #:sd-sparse #:sd-chunks #:sd-bytes
    #:+sd-src-write+ #:+sd-rcv+ #:+sd-rsp-none+ #:+sd-rsp-48+ #:+sd-rsp-136+ #:+sd-src-none+ #:+sd-src-buf+ #:+sd-src-blocks+
    #:sdio-attach #:sdio-io #:sdio-cis #:sdio-enable #:sdio-ask #:sd-io #:+sd-src-io-read+ #:+sd-src-io-write+
    #:sd-mmc #:sd-part #:sd-boot #:sd-window #:sd-mmc-share #:sd-mmc-insert #:sd-ext
    #:+sd-idle+ #:+sd-ready+ #:+sd-ident+ #:+sd-stby+ #:+sd-tran+ #:+sd-data+))
