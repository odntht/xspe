;;;; package.lisp - the ISA.VU package: the PS2's vector units in micro mode, and the VIF that feeds them.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :isa.vu
  (:use :cl :core)
  (:export
    ;; the vector unit (state.lisp)
    #:vu #:make-vu #:vu-id #:vu-vf #:vu-vi #:vu-acc #:vu-q #:vu-preg #:vu-i #:vu-r #:vu-mac #:vu-status
    #:vu-clip #:vu-tpc #:vu-running #:vu-micro-base #:vu-micro-mask #:vu-data-base #:vu-data-mask
    #:vu-steps #:vu-programs #:vu-reset
    ;; micro mode (micro.lisp)
    #:vu-run #:vu-step #:vu-xgkick #:vu-xtop #:vu-decode-upper #:vu-decode-lower
    ;; VU1's registers in VU0's data memory (window.lisp)
    #:vu-window-read #:vu-window-write #:*vu-window-reads* #:*vu-window-writes* #:*vu-window-status* #:*vu-window-unknown*
    ;; the VIF (vif.lisp)
    #:vif #:make-vif #:vif-id #:vif-regs #:vif-word #:vif-reset #:vif-reg-index
    #:vif-direct-qword #:vif-start-micro #:vif-raise #:vif-mskpath3 #:vif-flusha
    #:vif-codes #:vif-unpacks #:vif-unknown #:vif-stall #:vif-lost #:vif-cancel-stall))
