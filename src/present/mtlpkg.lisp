;;;; mtlpkg.lisp - the PRESENT package of a build whose GPU host is Metal 4 (XSPE_GPU=mtl).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :present
  (:use :cl :core :isa.mtl :isa.air)
  (:export
    ;; the presenter (mtlframe.lisp, common.lisp): open it, render the state's targets, clears, pipelines, show
    #:present #:*present* #:*present-arena* #:*present-gfx* #:present-open #:present-close #:present-poll
    #:present-frame #:present-frame-end #:present-show-target #:present-end-pass #:present-pass #:present-clear #:present-clear-masked #:present-patch-cb-from-indirect
    #:present-set-sampler #:present-sampler #:present-upload-block #:present-upload-addr
    #:present-pipeline #:present-pipeline-key #:present-depth-stencil #:present-draw #:present-dispatch #:present-compute-dispatch
    #:present-compute-dispatch-indirect #:present-dispatch-indirect #:present-write-gpu-semaphore
    #:present-mesh-supported #:present-mesh-pipeline #:present-mesh-pipeline-free #:present-draw-mesh-tasks
    #:present-draw-indirect
    #:present-mtl-set-predication
    #:present-mtl-copy-buffer #:present-mtl-rt-snap-gen
    #:+gfx-win-cap+ #:+gfx-win-wb-cap+ #:gfx-win-reset #:gfx-win-add #:gfx-win-count #:gfx-win-addr #:gfx-win-size
    #:gfx-win-wb-reset #:gfx-win-wb-find #:gfx-win-wb-locate #:gfx-win-wb-span-from #:gfx-win-wb-gap-from #:gfx-win-wb-next-piece #:gfx-win-wb-next-word #:gfx-win-wb-set-next-word
    #:gfx-win-wb-record #:gfx-win-wb-prune-covered #:gfx-win-wb-count #:gfx-win-wb-gen #:gfx-win-wb-write-gen #:gfx-win-wb-write-gen-bump #:gfx-win-wb-addr #:gfx-win-wb-size #:gfx-win-wb-off #:gfx-win-wb-set-off
    #:gfx-win-wb-span #:gfx-win-wb-span-range #:gfx-win-wb-extract-range
    #:gfx-win-wb-mark-clear #:gfx-win-wb-mark-set #:gfx-win-wb-close-marks #:gfx-win-wb-extract-marked
    #:gfx-win-wb-pack-off #:gfx-win-wb-set-pack-off #:gfx-win-wb-mark-p #:gfx-win-wb-marked-overlaps-p
    #:gfx-win-wb-entry-gen #:gfx-win-wb-flushed-gen #:gfx-win-wb-set-flushed-gen #:gfx-win-wb-touch-range
    #:gfx-win-wb-dirty-overlaps-p #:gfx-win-wb-mark-dirty-range #:gfx-win-wb-prune-clean-range
    #:gfx-win-wb-live-bytes #:gfx-win-wb-live-bytes-range
    #:gfx-win-sel-addr #:gfx-win-sel-size #:gfx-win-sel-off
    #:gfx-win-wb-overlaps-p #:gfx-win-wb-stats-reset #:gfx-win-wb-note-dispatch #:gfx-win-wb-stats
    #:gfx-win-wb-note-direct-bind #:gfx-win-wb-direct-stats #:gfx-paged-wb-wmem #:present-wb-to-wmem
    #:*gfx-rt-mip-offs* #:gfx-rt-mip-offs-reset #:gfx-rt-mip-offs-set #:gfx-rt-mip-offs-get #:gfx-rt-mip-offs-count
    #:present-dispatch-address #:present-guest-pinned #:present-guest-address #:present-guest-import-address
    #:present-guest-window-address #:pr-data-buffer
    #:pr-tex-mask #:pr-tex-views #:pr-tex-samplers
    #:present-retire-object #:present-retire-image
    #:present-mtl-compute-program #:present-mtl-program
    #:present-copy-gfx #:present-align #:present-skip #:present-mix #:present-texture-hash
    #:present-sampler-key #:present-surface-mtl-format
    #:present-target #:present-target-touch #:present-target-touch-image #:present-target-active-p #:present-target-check-lost
    #:present-image-attach #:present-max-images #:present-gpu-open #:present-gpu-close
    #:present-vic-multi-reset #:present-vic-multi-add-slot #:present-vic-multi-has-bl-src-p #:present-gpu-vic-multi
    #:present-nvdec-publish #:present-nvdec-invalidate-va #:present-nvdec-invalidate-ch
    #:present-video-mode #:present-fit-rect #:pr-aspect-w #:pr-aspect-h
    #:present-flush
    ;; state accessors
    #:pr-open #:pr-quit #:pr-device #:pr-queue #:pr-residency-set #:pr-arg-table #:pr-arg-table-vs #:pr-cb #:pr-enc
    #:pr-vs-lib #:pr-fs-lib #:pr-vs-fn #:pr-fs-fn #:pr-vs-len #:pr-fs-len
    #:pr-upload #:pr-upload-buffer #:pr-upload-size
    #:present-input-buffer-of #:present-input-local
    #:present-upload-buffer-of #:present-upload-local #:present-upload-room
    #:pr-pass-color #:pr-pass-read #:pr-want-read #:pr-pass-depth #:pr-pass-width #:pr-pass-height
    #:pr-pipeline #:pr-depth-stencil #:pr-sampled #:pr-retired-released #:pr-images-released
    #:pr-target-address #:pr-target-count #:pr-target-format #:pr-target-width #:pr-target-height
    #:pr-target-image #:pr-target-use #:pr-target-stamp #:pr-target-lost-reads
    #:pr-pipe-count #:pr-pipe-retired-count
    #:pr-pipe-hits #:pr-pipe-misses #:pr-pipe-created #:pr-pipe-evicted #:pr-pipe-create-ns
    #:pr-pipe-frame-hits #:pr-pipe-frame-misses #:pr-pipe-frame-created #:pr-pipe-frame-evicted #:pr-pipe-frame-create-ns
    #:pr-pipe-last-hits #:pr-pipe-last-misses #:pr-pipe-last-created #:pr-pipe-last-evicted #:pr-pipe-last-create-ns
    #:present-pipe-note-hit #:present-pipe-note-miss #:present-pipe-note-created #:present-pipe-note-evicted
    #:present-pipe-frame-roll #:present-pipe-say
    #:present-pipe-cap #:present-pipe-live #:present-pipe-budget #:present-pipe-set-budget #:present-pipe-entry-bytes
    #:present-pipe-key-at #:present-pipe-handle-at #:present-pipe-alive-p #:present-pipe-last-frame-at
    #:pr-pipe-kept-slot #:present-pipe-kept-record #:present-pipe-kept-touch
    #:present-pipe-retired-at #:present-pipe-retired-prev-at #:present-pipe-retired-2-at
    #:present-mod-retired-at #:present-mod-retired-prev-at
    #:present-pipe-retire-push #:present-mod-retire-push
    #:+gfxc-none+ #:host-ram-bytes
    #:present-prog-note-create-ns #:present-prog-create-ns-roll #:present-prog-create-ns-reset
    #:pr-frames #:pr-uploads #:pr-draws #:pr-clears #:pr-skipped #:pr-skip-why
    #:pr-dyn-draws #:pr-dyn-emitted #:pr-dyn-skipped
    #:+present-dyn-vp+ #:+present-dyn-sc+ #:+present-dyn-depth+ #:+present-dyn-raster+
    #:+present-dyn-stencil+ #:+present-dyn-blend+ #:+present-dyn-all+
    #:present-dyn-hint-set #:present-dyn-hint-reset #:present-dyn-hint-get
    #:present-emit-dynamic-state #:present-texture-upload-band
    #:*present-input-hits* #:*present-bufcache* #:pbc-active #:pbc-hits #:pbc-misses #:pbc-invalidated #:pbc-evicts
    #:*present-ro-ssbo* #:pros-active #:pros-hits #:pros-misses #:pros-invalidated
    #:present-ro-ssbo-reset #:present-ro-ssbo-lookup #:present-ro-ssbo-store
    #:present-stage-invalidate #:present-stage-invalidate-range #:present-stage-signal
    #:present-wpg-tracked-p #:present-wpg-set-tracked #:present-wpg-set-hw #:present-wpg-reset #:present-wpg-now
    #:present-wpg-arm-and-now #:present-wpg-arm-or-intrajob #:present-wpg-mark-all #:present-wpg-mark-range #:present-wpg-written-since-p
    #:present-bufcache-lookup #:present-bufcache-store
    #:present-vrepack-lookup #:present-vrepack-store
    #:+idxrepack-widen8+ #:+idxrepack-restart16+ #:+idxrepack-restart32+ #:+idxrepack-quads+ #:+idxrepack-restride+ #:+idxrepack-fan+ #:+idxrepack-vrepack+
    #:idxrepack-body #:present-mtl-compile-grv-compute #:present-mtl-compile-idxrepack
    #:present-idxrepack-cache-key #:*present-idxrepack-gpu-dispatches* #:*present-idxrepack-gpu-bytes*
    #:pvr-hits #:pvr-misses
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
    #:host-mtlp-compute-end #:host-mtlp-read-texture #:host-mtlp-upload-texture #:host-mtlp-blit-image-rect #:host-mtlp-detile-copy
    #:present-copy-image-rect #:present-ensure-color-target #:present-ensure-depth-target #:present-mtl-detile-copy #:present-mtl-texdec-dispatch
    #:present-mtl-null-unit #:present-mtl-null-reset
    #:host-mtl-4-render-command-encoder-draw-primitives-indirect
    #:host-mtl-4-render-command-encoder-draw-indexed-primitives-indirect
    ;; texture cache (texcache.lisp)
    #:texcache-reset #:texcache-wrote #:texcache-range-valid #:texcache-now #:texcache-range-now #:texcache-find
    #:texcache-evict-lru #:texcache-pin-reset #:texcache-pin-image #:texcache-pinned-p
    #:texcache-uploaded #:texcache-image #:texcache-set-image #:texcache-say #:*texcache-fresh* #:*texcache-evicted*
    #:texcache-rt-gen #:texcache-set-rt-gen #:texcache-cwb-gen #:texcache-set-cwb-gen #:texcache-nonrt-hash #:texcache-set-nonrt-hash #:texcache-seed-nonrt-hash
    #:present-guest-bytes-hash #:texcache-probe #:texcache-rt-overlay-plan #:*texcache-rt-ov-attached* #:*texcache-rt-ov-alias*
    #:texcache-dirty-lo #:texcache-dirty-hi #:texcache-clear-dirty #:texcache-mark-dirty
    #:texcache-mark-dirty-range #:texcache-dirty-row-band #:texcache-watch-seen
    #:texcache-set-watch-seen #:texcache-wmem-arm-range #:texcache-wmem-arm
    #:texcache-wmem-recheck #:texcache-wmem-prepare-upload #:present-wpg-guest-dirty-span
    #:texcache-needs-recheck-p #:texcache-note-clean #:texcache-reset-clean
    #:texcache-signal #:texcache-look-gen #:texcache-look-epoch #:texcache-submit-epoch
    #:present-tmemo-invalidate #:present-tmemo-lookup #:present-tmemo-store
    #:present-tmemo-bloom-mark #:present-tmemo-img-aliased-p #:present-tmemo-invalidate-if-aliased
    #:present-rt-tmemo-invalidate #:present-rt-tmemo-lookup #:present-rt-tmemo-store
    #:rtcache-full-color-clear-p #:rtcache-full-depth-clear-p #:rtcache-evict-covered
    #:rtc-use #:rtc-use-stamp #:rtc-evicted #:rtc-evicted-dirty
    #:rtcache-touch-slot #:rtcache-touch #:rtcache-oldest-of
    #:rtcache-active-clear #:rtcache-active-set #:rtcache-active-p
    #:*rtcache-evict-slots* #:*rtcache-evict-imgs* #:*rtcache-evict-addrs*
    #:present-tkind-lookup #:present-tkind-store
    #:tcx-bumped #:tcx-skipped
    #:+pconc-wait-site-generic+ #:+pconc-wait-site-rt-read+ #:+pconc-wait-site-rt-batch+
    #:+pconc-wait-site-teardown+ #:+pconc-wait-site-raster+ #:+pconc-wait-site-comp-wb+
    #:+pconc-wait-site-comp-wb-sel+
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
    #:host-mtlp-frame-begin #:host-mtlp-pass-barrier #:host-mtlp-frame-end #:host-mtlp-set-flip-v #:host-mtlp-wait #:host-mtlp-flush
    #:host-mtlp-read-image #:host-mtlp-pixel #:host-mtlp-dump #:host-mtlp-say #:host-mtlp-release
    #:host-mtlp-host-mem-import-align #:present-host-mem-import-align #:present-cap-host-mem-import
    #:host-vkp-title #:host-vkp-title-fact
    #:*present-mtl-trace* #:present-mtl-trace-reset #:*ref-title* #:*ref-surface-size*
    #:present-mtl-rt-3d-comp-plan #:present-storage-fmtless-ok))
