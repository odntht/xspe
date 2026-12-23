;;;; package.lisp - the DEV.USB.CORE package: shared USB host controller & protocol core.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :dev.usb.core
  (:use :cl :core :lib :dev)
  (:export
    ;; Common host controller constants
    #:+usb-hc-never+ #:+usb-uframe-ticks+ #:+usb-hc-visits+
    ;; Standard USB 2.0/3.0 protocol constants (PIDs, descriptor types, SETUP requests)
    #:+usb-pid-out+ #:+usb-pid-in+ #:+usb-pid-setup+
    #:+usb-desc-device+ #:+usb-desc-config+ #:+usb-desc-string+
    #:+usb-desc-interface+ #:+usb-desc-endpoint+
    #:+usb-req-get-status+ #:+usb-req-clear-feature+ #:+usb-req-set-feature+
    #:+usb-req-set-address+ #:+usb-req-get-descriptor+ #:+usb-req-get-config+
    #:+usb-req-set-config+ #:+usb-req-get-interface+ #:+usb-req-set-interface+
    #:usb-setup-bmrequesttype #:usb-setup-brequest #:usb-setup-wvalue
    #:usb-setup-windex #:usb-setup-wlength
    ;; Shared host controller base struct & accessors
    #:usb-hc #:usb-hc-fault #:usb-hc-mem #:usb-hc-mask #:usb-hc-limit
    #:usb-hc-wide #:usb-hc-wide-base
    #:usb-hc-visits #:usb-hc-frame-left
    ;; Shared DMA, interrupt, root-hub port, visit-budget & periodic-timer helpers
    #:usb-hc-set-memory #:usb-hc-set-wide-memory #:usb-hc-wide-stored
    #:usb-hc-rd8 #:usb-hc-wr8 #:usb-hc-rd32 #:usb-hc-wr32 #:usb-hc-rd64 #:usb-hc-reg64
    #:usb-hc-line #:usb-port-index #:usb-hc-visit-p
    #:usb-hc-to-event #:usb-hc-advance-loop
    ;; Shared USB 1.1 HID Boot Keyboard device (hidkbd.lisp)
    #:usb-hid-kbd #:make-usb-hid-kbd
    #:usb-hid-kbd-addr #:usb-hid-kbd-cfg #:usb-hid-kbd-reports
    #:usb-hid-kbd-reset #:usb-hid-kbd-setup
    #:usb-hid-kbd-ep0-rem #:usb-hid-kbd-ep0-take #:usb-hid-kbd-ep0-status-in
    #:usb-hid-kbd-poll #:usb-hid-kbd-report-byte
    ;; a device that a machine describes (usbdev.lisp)
    #:usb-dev #:make-usb-dev #:usb-dev-addr #:usb-dev-cfg #:usb-dev-lo #:usb-dev-hi #:usb-dev-stall #:+usb-nak+
    #:usb-dev-describe #:usb-dev-asked #:usb-dev-told #:usb-dev-in #:usb-dev-out
    #:usb-dev-put #:usb-dev-reset #:usb-dev-setup #:usb-dev-ep0-left #:usb-dev-ep0-take #:usb-dev-ep0-done))
