;;;; package.lisp - the DEV.BUS.CSS package: the channels of an IBM S/370, which run the devices' channel programs.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :dev.bus.css
  (:use :cl :core :lib :dev)
  (:export
    ;; the devices on the channels
    #:css-reset #:css-attach #:css-install #:css-slot #:*css-buf* #:+css-none+ #:+css-wait+ #:+css-more+ #:+css-immed+
    ;; the S/370 I/O instructions' answers (condition codes)
    #:css-ipl #:css-sio #:css-tio #:css-hio #:css-clrio #:css-tch #:css-stidc #:css-take
    ;; the machine's time and the devices' own events
    #:css-tick #:css-pending-p #:css-resume #:css-go-on #:css-attention #:*css-latency*
    ;; what the machine defines again (notinline)
    #:css-device-start #:css-device-ccw #:css-device-halt #:css-check-block #:css-store-csw #:css-now
    #:css-store-chanid #:css-store-status #:css-caw
    ;; counts
    #:*css-programs* #:*css-ccws* #:*css-checks*))
