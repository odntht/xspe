;;;; ampkg.lisp - the PRESENT package of a build whose GPU host is an AMD GPU through Linux's amdgpu driver (XSPE_GPU=amdgpu).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The same presenter interface as i9pkg.lisp's, for the machines and the run layer: open, poll, close,
;;;; pictures, shots. The GPU's work is what a machine's pair gives it (amframe.lisp: fills of a buffer by a
;;;; wave32 kernel on the compute ring, written back to guest memory); a flip's display buffer is shown as a
;;;; picture on the platform's screen (vdhosts.lisp).

(defpackage :present
  (:use :cl :core :gpucard :isa.rdna)
  (:export
    ;; the presenter (amframe.lisp)
    #:present #:present-open #:present-close #:present-poll #:present-video-mode #:present-frame-end
    ;; pictures a machine makes itself
    #:present-picture #:present-picture-put #:present-picture-guest #:present-show #:present-show-black
    #:present-show-drawn #:present-pair-summary #:present-show-guest
    #:present-shot
    ;; the GPU: a fill of guest memory, run on the device (amframe.lisp)
    #:present-am-gpu #:present-am-fill-guest #:present-am-submit #:present-am-status #:present-am-compute
    ;; guest-agnostic compute-only core:gfx stream replay & kernel runner (amframe.lisp)
    #:*am-gfx-clears* #:*am-gfx-clears-refused* #:*am-gfx-draws-refused* #:*am-gfx-dispatches*
    #:present-am-gfx-reset #:present-am-gfx-say-once #:present-am-gfx-refuse-clear #:present-am-gfx-refuse-draw
    #:present-am-gfx-flush #:present-am-define-compute-kernel #:present-am-gfx-dispatch
    ;; the raster compute API on amdgpu (amraster.lisp, sxspr.lisp)
    #:+put-span-words+
    #:present-raster-int64-p #:present-raster-memory #:present-raster-module-pipeline
    #:present-raster-module-failed
    #:present-raster-block #:present-raster-block-data #:present-raster-data-word
    #:present-raster-put16 #:present-raster-put32 #:present-raster-put64 #:present-raster-up-get64
    #:present-raster-put-words
    #:present-raster-put-span #:present-raster-put-pages #:present-raster-put-span64 #:present-raster-get #:present-raster-get-span
    #:present-raster-import-pages #:present-raster-wait-pages #:present-raster-read-pages #:present-raster-read-older-pages
    #:present-raster-xfer-in-place-p #:present-raster-recs-in-place-p #:present-raster-tail-shadow-p
    #:present-raster-up-alloc #:present-raster-up-grow #:present-raster-up-shrink
    #:present-raster-up-word #:present-raster-up-same-chunk-p #:present-raster-xfer-slice-cap
    #:present-raster-recs-begin #:present-raster-recs-room-p #:present-raster-recs-flush
    #:present-raster-recs-alloc #:present-raster-recs-alloc-state
    #:present-raster-recs-put32 #:present-raster-recs-word #:present-raster-dispatch-recs
    #:present-raster-dispatch #:present-raster-upload-begin #:present-raster-upload
    #:present-raster-read #:present-raster-output #:present-raster-hash-rgb
    #:present-raster-hash-later #:present-raster-hashes #:present-raster-hash-take
    #:present-raster-hashes-settle #:present-raster-flush #:present-raster-status
    #:present-raster-open #:present-raster-draw #:present-raster-show
    #:present-raster-want-x #:present-raster-want-y #:present-raster-want-w #:present-raster-want-h
    #:*raster* #:rs-open #:rs-draws #:rs-skipped #:rs-dispatches #:rs-bits
    ;; the rasterizer (swraster.lisp, am3d.lisp): the abstract state's clears, draws and flips
    #:present-sw-clear #:present-sw-draw #:present-sw-flip #:present-sw-status #:present-sw-surface-pixel
    #:present-sw-write-back #:present-sw-gpu-show-guest
    #:+sw-varyings+ #:+sw-targets+
    ;; the programs (swshade.lisp): the hooks a machine's pair defines again, and what they read and write
    #:present-sw-program-begin #:present-sw-vertex #:present-sw-fragment #:present-sw-sample #:present-sw-sample-3d
    #:present-sw-texel-offset #:present-sw-texel-offset-3d #:+sw-no-offset+
    #:sw-in-attr #:sw-set-attr #:sw-vs-out #:sw-fs-in #:sw-fs-out #:sw-fs-x #:sw-fs-y #:sw-fs-z #:sw-fs-w
    #:sw-fs-facing #:sw-fs-set-depth #:*sw-varying-mask* #:*sw-varying-interp* #:*sw-fs-kills*
    #:*sw-fs-writes-depth* #:*sw-vp-pass-clip* #:sw-shade #:+sw-reason-count+ #:sw-refuse
    ;; the platform's screen (vdhosts.lisp)
    #:host-scr-open #:host-scr-begin #:host-scr-put #:host-scr-show #:host-scr-poll #:host-scr-dump #:host-scr-close
    #:host-scr-guest #:host-scr-guest-held #:host-scr-has-window
    #:host-scr-scanout-get #:host-scr-scanout-info #:host-scr-scanout-show
    #:host-scr-dmabuf-import #:host-scr-dmabuf-show #:host-scr-dmabuf-idle
    ;; what the run layer's title reads (vdhosts.lisp)
    #:host-vkp-title #:host-vkp-title-fact #:*present* #:pr-open #:pr-frames))
