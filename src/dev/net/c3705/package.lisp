;;;; package.lisp - the DEV.NET.C3705 package: an IBM 3705 communications controller running an NCP, on an S/370 channel.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :dev.net.c3705
  (:use :cl :core :lib :dev :dev.bus.css)
  (:export
    ;; the controllers (ca.lisp)
    #:+c3705-units+ #:+c3705-none+ #:c3705-reset #:c3705-attach #:c3705-count #:c3705-addr
    #:c3705-set-subareas #:c3705-set-name #:c3705-set-station #:c3705-set-unitsz #:c3705-set-ackspeed
    #:c3705-set-listen #:+tn-here+
    ;; what the machine calls: the channel's commands, the controllers' time
    #:c3705-ccw #:c3705-poll #:+c3705-never+
    ;; counts
    #:*c3705-reads* #:*c3705-writes* #:*c3705-rejects* #:*c3705-lost* #:*c3705-load-writes*))
