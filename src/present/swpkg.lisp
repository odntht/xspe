;;;; swpkg.lisp - the PRESENT package of a build whose GPU host is the CPU: the software rasterizer (XSPE_GPU=sw).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; The same presenter interface as i9pkg.lisp's, for the machines and the run layer:
;;;; open, poll, close, pictures, shots. Its draws are the abstract graphics state (src/core/gfx.lisp)
;;;; drawn by the algorithm of swraster.lisp, on the CPU, with Vulkan's rasterization rules; ctil maps
;;;; its independent loops onto the host's lanes and workers (docs/ctil.md, "Independent loops"). A
;;;; machine's pair gives the programs (swshade.lisp's hooks) and the events.

(defpackage :present
  (:use :cl :core)
  (:export
    ;; the presenter (swframe.lisp, swgrvraster.lisp)
    #:present #:present-open #:present-close #:present-poll #:present-video-mode #:present-frame-end
    ;; pictures a machine makes itself
    #:present-picture #:present-picture-put #:present-picture-guest #:present-show #:present-show-black
    #:present-pair-summary #:present-shot
    ;; the compute rasterizer on sw/adreno (swgrvraster.lisp, sxspr.lisp)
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
    #:*raster* #:rs-open #:rs-draws #:rs-skipped #:rs-dispatches #:rs-bits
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
    ;; the platform's screen (vdhosts.lisp)
    #:host-scr-open #:host-scr-begin #:host-scr-put #:host-scr-put-guest #:host-scr-show #:host-scr-poll #:host-scr-dump #:host-scr-close
    ;; what the run layer's title reads (vdhosts.lisp)
    #:host-vkp-title #:host-vkp-title-fact #:*present* #:pr-open #:pr-frames))
