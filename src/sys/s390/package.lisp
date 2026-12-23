;;;; package.lisp - the SYS.S390 package: an IBM System/370 around its CPU, channels and devices.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :sys.s390
  (:use :cl :core :lib :dev :isa.s390 :dev.bus.css)
  (:export
    ;; the CPU and its storage (cpu.lisp)
    #:*cpu* #:*insns* #:*tod-per-insn* #:s390-power-on #:*mainsize* #:*cpuserial* #:*cpumodel* #:*cpuver*
    ;; the devices (ur.lisp, chan.lisp)
    #:+kind-console+ #:+kind-printer+ #:+kind-reader+ #:+kind-punch+ #:+kind-dasd+
    #:con-type-line #:con-add-reply #:*con-lines* #:ur-attach #:dasd-attach #:*dasd-count*
    ;; the configuration (conf.lisp)
    #:conf-load
    ;; the run (loop.lisp)
    #:s390-ipl #:s390-run-slice #:*stop-why* #:+stop-none+ #:+stop-wait+ #:+stop-refused+ #:+stop-check+
    #:s390-say-psw #:s390-say-ring))
