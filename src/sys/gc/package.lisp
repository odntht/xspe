;;;; package.lisp - the SYS.GC package: the GameCube's hardware around its CPU, the Gekko.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :sys.gc
  (:use :cl :core :lib :isa.ppc :isa.gcdsp)
  (:export
    ;; model (model.lisp)
    #:+gc-wii+
    ;; the machine and its clock (sched.lisp, loop.lisp)
    #:*cpu* #:*now* #:*insns* #:*frames* #:*cpi* #:*gc-deterministic* #:*gc-stop* #:*frame-limit* #:*insn-limit* #:+cpu-hz+
    #:gc-reset #:gc-run #:run-events #:state-note #:state-loaded
    ;; the recompiler's blocks (loop.lisp, bus.lisp; src/rec/ppcx86.lisp)
    #:cpu-block #:cpu-block-say #:cpu-block-fits #:cpu-block-budget #:cpu-block-clock #:cpu-loop-acts-p #:cpu-exception
    #:code-block-p #:code-read #:code-dirty-next #:+code-none+ #:+code-all+ #:*code-stored*
    ;; interrupts (pi.lisp)
    #:pi-set #:*pi-cause* #:*pi-mask* #:+int-acr+
    ;; memory (bus.lisp)
    #:+mem1-size+ #:+mem2-base+ #:+mem2-size+ #:gc-read32 #:gc-write32 #:gc-read16 #:gc-write16 #:*gc-unmapped*
    ;; the boot (dol.lisp)
    #:dol-load #:dol-boot #:image-boot #:gc-say-other #:*dol-entry*
    ;; the disc interface (di.lisp)
    #:*di-fh* #:*di-size* #:*di-buf* #:*di-hdr-buf* #:*di-sec-buf* #:*di-sec-cache*
    #:*wii-common-key* #:*wii-key-read* #:wii-keys-load #:wii-files-load #:gc-media-note #:gc-media-forget #:gc-media-check
    #:*wbfs-active* #:*wbfs-sec-shift* #:*wbfs-n-blocks* #:*wbfs-file-size* #:*wbfs-wlba*
    #:*wbfs-integrity-flags* #:*wbfs-oob-blocks* #:wbfs-check-integrity #:wbfs-range-mapped-p
    #:+wbfs-err-none+ #:+wbfs-err-magic+ #:+wbfs-err-shift+ #:+wbfs-err-truncated+
    #:+wbfs-err-slot+ #:+wbfs-err-wii-magic+ #:+wbfs-err-wlba-empty+ #:+wbfs-err-wlba-oob+
    #:+wbfs-err-part-table+ #:+wbfs-err-part-header+
    #:di-mount-handle #:di-unmount #:di-disc-present-p
    ;; the picture (present.lisp)
    #:gc-frame-hash #:gc-show #:*hash-every* #:*present-every* #:xfb-picture-size #:xfb-pixel
    ;; GPU presenter hooks (gpuvk.lisp when XSPE_GPU_HAS_VK, else gpugen.lisp)
    #:gc-gpu-set-raster-check #:gc-gpu-write-back-all #:gc-gpu-forget-all #:gc-gpu-say-status
    ;; the expansion interface's UART: the text a program writes to it (exi.lisp)
    #:*uart-bytes*
    ;; GX (gx.lisp: src/isa/gx's machine)
    #:*gx*))
