;;;; i9pkg.lisp - the PRESENT package of a build whose GPU host is an Intel GPU through the freebsd-drm host (XSPE_GPU=i915).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The same presenter interface as vdpkg.lisp's, for the machines and the run layer:
;;;; open, poll, close, pictures, shots. The GPU's work is what a machine's pair gives it (i9frame.lisp:
;;;; fills of a buffer by a batch on the render engine, written back to guest memory); a flip's display
;;;; buffer is shown as a picture on the platform's screen (vdhosts.lisp).

(defpackage :present
  (:use :cl :core :isa.i915)
  (:export
    ;; the presenter (i9frame.lisp, i9raster.lisp)
    #:present #:present-open #:present-close #:present-poll #:present-video-mode #:present-frame-end
    ;; pictures a machine makes itself
    #:present-picture #:present-picture-put #:present-picture-guest #:present-show #:present-show-black
    #:present-show-drawn #:present-pair-summary
    #:present-shot
    ;; the GPU: a fill of guest memory, run on the device (i9frame.lisp)
    ;; the rasterizer (swraster.lisp): the state's clears, draws and flips
    #:present-sw-clear #:present-sw-draw #:present-sw-flip #:present-sw-status #:present-sw-surface-pixel
    #:present-sw-write-back #:present-sw-gpu-show-guest
    #:+sw-varyings+ #:+sw-targets+
    ;; the programs (swshade.lisp): the hooks a machine's pair defines again, and what they read and write
    #:present-sw-program-begin #:present-sw-vertex #:present-sw-fragment #:present-sw-sample #:present-sw-sample-3d
    #:present-sw-texel-offset #:present-sw-texel-offset-3d #:+sw-no-offset+
    #:sw-in-attr #:sw-set-attr #:sw-vs-out #:sw-fs-in #:sw-fs-out #:sw-fs-x #:sw-fs-y #:sw-fs-z #:sw-fs-w
    #:sw-fs-facing #:sw-fs-set-depth #:*sw-varying-mask* #:*sw-varying-interp* #:*sw-fs-kills*
    #:*sw-fs-writes-depth* #:*sw-vp-pass-clip* #:sw-shade #:+sw-reason-count+ #:sw-refuse
    #:present-i9-gpu #:present-i9-fill-guest #:present-i9-status
    ;; the compute rasterizer on i915 (i9raster.lisp, sxspr.lisp; or noraster.lisp on non-cfl)
    #:+put-span-words+
    #:present-raster-int64-p #:present-raster-memory #:present-raster-module-pipeline
    #:present-raster-module-failed
    #:present-raster-block #:present-raster-block-data #:present-raster-data-word
    #:present-raster-put16 #:present-raster-put32 #:present-raster-put64 #:present-raster-up-get64
    #:present-raster-put-words
    #:present-raster-put-span #:present-raster-put-pages #:present-raster-put-span64 #:present-raster-get #:present-raster-get-span
    #:present-raster-read-older-pages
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
    #:*raster* #:rs-open #:rs-dispatches #:rs-bits
    ;; the platform's screen (vdhosts.lisp)
    #:host-scr-open #:host-scr-begin #:host-scr-put #:host-scr-show #:host-scr-poll #:host-scr-dump #:host-scr-close
    ;; what the run layer's title reads (vdhosts.lisp)
    #:host-vkp-title #:host-vkp-title-fact #:*present* #:pr-open #:pr-frames #:pr-draws #:pr-skipped #:pr-uploads))
