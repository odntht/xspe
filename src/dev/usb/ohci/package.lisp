;;;; package.lisp - the DEV.USB.OHCI package: an OpenHCI USB host controller, for any machine that has one.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :dev.usb.ohci
  (:use :cl :core :lib :dev :dev.usb.core)
  (:export
    #:ohci #:make-ohci #:+ohci-never+
    #:ohci-set-ports #:ohci-set-power-good #:ohci-set-memory #:ohci-set-wide-memory #:ohci-attach-hid-kbd #:ohci-kbd #:ohci-attach-dev #:ohci-device
    #:ohci-reset #:ohci-read #:ohci-write
    #:ohci-advance #:ohci-to-event #:ohci-line))
