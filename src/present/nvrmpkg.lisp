;;;; nvrmpkg.lisp - the PRESENT package of a build whose GPU host is Linux NVIDIA RM (XSPE_GPU=nvrm).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :present
  (:use :cl :core :gpucard :hostisa.nvrm)
  (:export
    ;; the presenter (nvframe.lisp)
    #:present-open #:present-close #:present-poll #:present-video-mode
    #:present-pair-summary
    #:present-frame #:present-frame-end #:present-flush
    ;; the rasterizer (swraster.lisp): the state's clears, draws and flips, all on the CPU (nvrmsw.lisp). The names of
    ;; the clears-only presenters (PRESENT-CLEAR, PRESENT-DRAW, PRESENT-SKIP) must not be here: a machine's neutral events
    ;; (src/sys/nx/presentgen.lisp) take them before these
    #:present-sw-clear #:present-sw-draw #:present-sw-flip #:present-sw-status #:present-sw-surface-pixel
    #:present-sw-write-back #:present-sw-gpu-show-guest
    #:+sw-varyings+ #:+sw-targets+
    ;; the programs (swshade.lisp): the hooks a machine's pair defines again, and what they read and write
    #:present-sw-program-begin #:present-sw-vertex #:present-sw-fragment #:present-sw-sample #:present-sw-sample-3d
    #:present-sw-texel-offset #:present-sw-texel-offset-3d #:+sw-no-offset+
    #:sw-in-attr #:sw-set-attr #:sw-vs-out #:sw-fs-in #:sw-fs-out #:sw-fs-x #:sw-fs-y #:sw-fs-z #:sw-fs-w
    #:sw-fs-facing #:sw-fs-set-depth #:*sw-varying-mask* #:*sw-varying-interp* #:*sw-fs-kills*
    #:*sw-fs-writes-depth* #:*sw-vp-pass-clip* #:sw-shade #:+sw-reason-count+ #:sw-refuse
    ;; the card's own clears and draws of guest memory: tested, used by no machine (nvframe.lisp)
    #:present-nv-clear #:present-nv-draw #:present-nv-skip
    ;; direct Linux NVIDIA RM channel and SM75+ GPU compute & clear surface (nvframe.lisp + nvcommon.lisp)
    #:present-nv-gpu #:present-nv-sync
    #:present-nv-buf #:present-nv-kern-off #:present-nv-cb0-off
    #:present-nv-buf-off #:present-nv-buf-gpu #:present-nv-buf-cap
    #:present-nv-fill-gpu #:present-nv-fill-guest
    #:present-nv-blit-gpu #:present-nv-blit-guest #:present-nv-draw-tri-gpu
    #:present-nv-compute #:present-nv-compute-at #:present-nv-status
    #:present-nv-pack-color #:present-nv-pack-color16 #:present-nv-pack-mask #:present-nv-pack-mask16
    #:present-nv-pack-depth #:present-nv-pack-depth-mask
    #:present-nv-prmt-sel #:present-nv-prmt-alpha-or #:present-nv-prmt-compose
    #:define-nv-clear-pack
    #:*nv-gpu-clears* #:*nv-fallback-clears* #:*nv-draws* #:*nv-gpu-draws* #:*nv-fallback-draws* #:*nv-dispatches*
    ;; pictures a machine makes itself
    #:present-picture #:present-picture-put #:present-picture-guest #:present-show #:present-show-black
    #:present-show-guest #:present-shot
    ;; compute rasterizer fallback (noraster.lisp)
    #:present-raster-open #:present-raster-draw #:present-raster-upload-begin #:present-raster-upload
    #:present-raster-show #:present-raster-read #:present-raster-put16 #:present-raster-get
    #:present-raster-want-x #:present-raster-want-y #:present-raster-want-w #:present-raster-want-h
    ;; the platform's screen (vdhosts.lisp)
    #:host-scr-open #:host-scr-begin #:host-scr-put #:host-scr-show #:host-scr-poll #:host-scr-dump #:host-scr-close
    ;; what the run layer's title reads (vdhosts.lisp + nvframe.lisp)
    #:host-vkp-title #:host-vkp-title-fact #:present #:*present*
    #:pr-open #:pr-frames #:pr-draws #:pr-skipped #:pr-uploads))
