;;;; package.lisp - the ISA.RDP package: the N64's Reality Display Processor described as an ISA.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :isa.rdp
  (:use :cl :core)
  (:export
    ;; the machine (state.lisp)
    #:rdp #:make-rdp #:rdp-p #:rdp-reset #:rdp-rdram-size #:rdp-tmem
    #:rdp-other-modes #:rdp-combine #:rdp-fill-color #:rdp-fog #:rdp-blend #:rdp-prim #:rdp-env
    #:rdp-prim-z #:rdp-prim-dz #:rdp-prim-lod-min #:rdp-prim-lod-frac
    #:rdp-ci-format #:rdp-ci-size #:rdp-ci-width #:rdp-ci-addr #:rdp-z-image
    #:rdp-ti-format #:rdp-ti-size #:rdp-ti-width #:rdp-ti-addr
    #:rdp-scissor-xh #:rdp-scissor-yh #:rdp-scissor-xl #:rdp-scissor-yl
    #:rdp-commands #:rdp-pixels #:rdp-cmd-len
    ;; RDRAM's hidden ninth bits (state.lisp)
    #:+rdp-hidden-base+ #:rdp-hidden-ref #:rdp-hidden-set #:rdp-hidden-write32 #:rdp-hidden-read32
    ;; the commands (cmd.lisp, exec.lisp)
    #:defrdp #:rdp-words #:rdp-execute #:rdp-command-name #:rdp-run #:rdp-process #:rdp-flush
    #:rdp-sync-full
    ;; what the description does not do (state.lisp): counted, said one time
    #:rdp-gap #:rdp-gap-count #:rdp-span-read #:rdp-span-write
    #:+gap-opcode+ #:+gap-field+ #:+gap-span+ #:+gap-noise+ #:+gap-lod+
    #:+gap-image4+ #:+gap-copy32+ #:+gap-beyond+
    ;; the parts, for tests (tmem.lisp, pixel.lisp, raster.lisp)
    #:tmem-load-block #:tmem-load-tile #:tmem-load-tlut #:tex-pipeline
    #:z-compress #:z-decompress #:z14-to-z16 #:z16-to-z14
    #:rdp-rgba5551-to-rgb565 #:rdp-rgb565-to-rgba5551 #:rdp-rgba5551-to-rgb24))
