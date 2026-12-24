;;;; mtlpkg.lisp - the PRESENT package of a build whose GPU host is Metal 4 (XSPE_GPU=mtl).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :present
  (:use :cl :core :isa.mtl :isa.air)
  (:export
    ;; the presenter (mtlframe.lisp, common.lisp): open it, render the state's targets, clears, pipelines, show
    #:present #:*present* #:*present-arena* #:*present-gfx* #:present-open #:present-close #:present-poll
    #:present-frame #:present-frame-end #:present-end-pass #:present-pass #:present-clear #:present-clear-masked
    #:present-pipeline #:present-pipeline-key #:present-depth-stencil #:present-draw #:present-dispatch #:present-compute-dispatch
    #:present-dispatch-address #:present-guest-pinned #:present-guest-address #:present-guest-import-address
    #:present-guest-window-address #:pr-data-buffer
    #:pr-tex-mask #:pr-tex-views #:pr-tex-samplers
    #:present-retire-object #:present-retire-image
    #:present-mtl-compute-program #:present-mtl-program
    #:present-copy-gfx #:present-align #:present-skip #:present-mix #:present-texture-hash
    #:present-sampler-key #:present-surface-mtl-format
    #:present-target #:present-image-attach #:present-max-images #:present-gpu-open #:present-gpu-close
    #:present-show-target
    #:present-video-mode #:present-fit-rect #:pr-aspect-w #:pr-aspect-h
    #:present-flush
    ;; state accessors
    #:pr-open #:pr-quit #:pr-device #:pr-queue #:pr-residency-set #:pr-arg-table #:pr-arg-table-vs #:pr-cb #:pr-enc
    #:pr-vs-lib #:pr-fs-lib #:pr-vs-fn #:pr-fs-fn #:pr-vs-len #:pr-fs-len
    #:pr-upload #:pr-upload-buffer #:pr-upload-size
    #:present-upload-buffer-of #:present-upload-local #:present-upload-room
    #:pr-pass-color #:pr-pass-read #:pr-want-read #:pr-pass-depth #:pr-pass-width #:pr-pass-height
    #:pr-pipeline #:pr-depth-stencil #:pr-sampled #:pr-retired-released #:pr-images-released
    #:pr-target-address #:pr-target-count #:pr-target-format #:pr-target-width #:pr-target-height
    #:pr-target-image #:pr-pipe-key #:pr-pipe-handle #:pr-pipe-count #:pr-pipe-retired #:pr-pipe-retired-count
    #:pr-frames #:pr-uploads #:pr-draws #:pr-clears #:pr-skipped #:pr-skip-why
    #:pr-dyn-draws #:pr-dyn-emitted #:pr-dyn-skipped
    #:+present-dyn-vp+ #:+present-dyn-sc+ #:+present-dyn-depth+ #:+present-dyn-raster+
    #:+present-dyn-stencil+ #:+present-dyn-blend+ #:+present-dyn-all+
    #:present-emit-dynamic-state #:present-texture-upload-band
    #:*present-input-hits* #:*present-bufcache* #:pbc-active #:pbc-hits #:pbc-misses #:pbc-invalidated #:pbc-evicts
    #:present-stage-invalidate #:present-stage-invalidate-range
    #:present-bufcache-lookup #:present-bufcache-store
    #:present-vrepack-lookup #:present-vrepack-store
    ;; pictures a machine makes itself (mtlframe.lisp)
    #:present-picture #:present-picture-put #:present-picture-guest #:present-show #:present-show-black
    #:present-shot
    ;; rasterizer stubs (until backend-neutral rasterizer lands in #183)
    #:present-raster-open #:present-raster-draw #:present-raster-upload-begin #:present-raster-upload
    #:present-raster-show #:present-raster-read #:present-raster-put16 #:present-raster-get
    #:present-raster-want-x #:present-raster-want-y #:present-raster-want-w #:present-raster-want-h
    ;; the compute bridge (mtlhosts.lisp, present.m)
    #:host-mtlp-compute-pipeline #:host-mtlp-argument-table #:host-mtlp-compute-begin
    #:host-mtlp-compute-texture #:host-mtlp-compute-sampler #:host-mtlp-compute-address #:host-mtlp-compute-dispatch
    #:host-mtlp-compute-dispatch-tg
    #:host-mtlp-compute-end #:host-mtlp-read-texture #:host-mtlp-upload-texture
    ;; texture cache (texcache.lisp)
    #:texcache-reset #:texcache-wrote #:texcache-range-valid #:texcache-now #:texcache-range-now #:texcache-find
    #:texcache-uploaded #:texcache-image #:texcache-set-image #:texcache-say #:*texcache-fresh* #:*texcache-evicted*
    #:texcache-dirty-lo #:texcache-dirty-hi #:texcache-clear-dirty #:texcache-mark-dirty
    #:texcache-mark-dirty-range #:texcache-dirty-row-band
    #:texcache-needs-recheck-p #:texcache-note-clean #:texcache-reset-clean
    #:texcache-signal #:texcache-look-gen #:texcache-look-epoch
    #:tcx-bumped #:tcx-skipped
    ;; Metal device layer (mtlhosts.lisp, tools/ctil/resolute/metal/present.m)
    #:host-mtlp-open #:host-mtlp-close #:host-mtlp-device #:host-mtlp-queue #:host-mtlp-residency-set
    #:host-mtlp-binary-archive #:host-mtlp-poll #:host-mtlp-title #:host-mtlp-title-fact
    #:host-mtlp-video-mode #:host-mtlp-surface-size #:host-mtlp-show-rect
    #:host-mtlp-image #:host-mtlp-image-memoryless #:host-mtlp-texture #:host-mtlp-image-handle
    #:host-mtlp-image-free #:host-mtlp-texture-copy
    #:host-mtlp-upload-buffer #:host-mtlp-upload-size #:host-mtlp-upload-chunk #:host-mtlp-in-flight
    #:host-mtlp-guest-pinned #:host-mtlp-guest-page #:host-mtlp-guest-flat #:host-mtlp-guest-size
    #:host-mtlp-guest-gen #:host-mtlp-guest-import
    #:host-mtlp-put8 #:host-mtlp-put16 #:host-mtlp-put32 #:host-mtlp-get #:host-mtlp-put-constants
    #:host-mtlp-put-guest #:host-mtlp-get-guest-rect #:host-mtlp-library-function
    #:host-mtlp-frame-begin #:host-mtlp-pass-barrier #:host-mtlp-frame-end #:host-mtlp-wait #:host-mtlp-flush
    #:host-mtlp-read-image #:host-mtlp-pixel #:host-mtlp-dump #:host-mtlp-say #:host-mtlp-release
    #:host-mtlp-host-mem-import-align #:present-host-mem-import-align #:present-cap-host-mem-import
    #:host-vkp-title #:host-vkp-title-fact
    #:*present-mtl-trace* #:present-mtl-trace-reset #:*ref-title* #:*ref-surface-size*))
