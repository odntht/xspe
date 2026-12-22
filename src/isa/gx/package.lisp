;;;; package.lisp - the ISA.GX package: the GameCube's graphics processor (command stream, TEV, EFB) as an ISA.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :isa.gx
  (:use :cl :core)
  (:export
    ;; the machine (state.lisp)
    #:flipper #:make-flipper #:flipper-p #:gx-reset #:fl-gfx #:gx-derive #:gx-draw-word
    #:fl-cp #:fl-xf #:fl-xr #:fl-bp #:fl-color #:fl-depth
    #:fl-finish #:fl-token #:fl-token-int #:fl-commands #:fl-draws #:fl-triangles #:fl-pixels #:fl-copies
    #:fl-vx #:fl-vy #:fl-vz #:fl-vw #:fl-vc0 #:fl-vc1 #:fl-vt #:fl-tmem #:gx-read8 #:gx-write8 #:tex-texel
    #:gx-triangle #:gx-line #:gx-point
    #:gx-host-triangle #:gx-host-sync #:gx-host-clear #:gx-host-flush #:gx-host-clock #:fl-vertices #:fl-xform-usec
    #:gx-host-copy #:gx-host-sync-depth #:gx-host-poked #:gx-host-write-back #:gx-copied #:gx-touch #:fl-host-pages
    #:+efb-width+ #:+efb-height+ #:+mem-size+ #:+mem2-base+ #:+mem2-size+ #:+host-pages+
    #:fl-mem2-en #:gx-mem-valid-p
    #:gx-gap-count #:+gap-opcode+ #:+gap-lighting+ #:+gap-primitive+ #:+gap-clip+ #:+gap-indirect+
    #:+gap-fog+ #:+gap-format+ #:+gap-copy+ #:+gap-memory+ #:+gap-call+
    ;; the FIFO (cmd.lisp)
    #:gx-fifo-reset #:gx-fifo-push #:gx-fifo-byte #:gx-call
    ;; the EFB as the CPU reads and writes it (copy.lisp)
    #:gx-peek-color #:gx-peek-depth #:gx-poke-color #:gx-poke-depth
    ;; a copy a host kept, written back, matched to the VI's picture, and the colour the VI shows (copy.lisp)
    #:gx-copy-store #:gx-copy-store-xfb #:xfb-rgb #:xfb-kept-match-p
    #:gx-copy-format #:gx-texture-units #:gx-texture-bytes #:gx-texture-hash
    #:gx-copy-mode #:gx-copy-span #:gx-host-pages-mark #:gx-wrap-mode #:with-gx-texmap))
