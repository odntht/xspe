;;;; package.lisp - the PRESENT package: the abstract graphics state on Vulkan, whatever GPU wrote it; frames shown.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :present
  (:use :cl :core :isa.vk)
  (:export
    ;; the presenter (frame.lisp): open it, render the state's targets, clears, pipelines, show
    #:present #:*present* #:*present-arena* #:*present-gfx* #:present-open #:present-close #:present-poll
    #:present-frame #:present-frame-end #:present-end-pass #:present-pass #:present-clear #:present-pipeline #:present-use-pipeline #:present-pipeline-key
    #:present-copy-gfx #:present-align #:present-skip #:present-mix #:present-texture-hash
    #:texrefusal-count #:texrefusal-said
    #:present-sampler-key #:present-surface-vk-format
    #:present-image-attach #:present-max-images #:present-gpu-open #:present-gpu-close #:present-target-forget
    #:present-retire-shader #:present-texture-fs #:present-read-tile-w #:present-read-tile-h
    #:present-read-rect #:present-read-rect-enqueue #:present-read-flush-wait
    #:present-read-depth-stencil-rect #:present-read-image-wait
    #:present-writeback-sync-p #:present-writeback-slot #:present-writeback-display #:present-read-target-at
    #:present-clear-pass-rect #:present-reset-vertex-input #:present-reset-blend-default
    #:present-emit-rewritten-draw #:present-readback-compute-buffers
    #:define-present-skip #:present-valid-viewport-p #:present-set-sampler
    #:present-reserve-gcn-data #:present-prepare-pipeline-gfx
    #:present-reserve-upload #:present-upload-block #:present-with-image-upload
    #:present-emit-dynamic-state #:present-emit-vertex-buffer #:present-emit-upload-vb
    #:+present-dyn-vp+ #:+present-dyn-sc+ #:+present-dyn-depth+ #:+present-dyn-raster+
    #:+present-dyn-stencil+ #:+present-dyn-blend+ #:+present-dyn-all+
    #:pr-dyn-draws #:pr-dyn-emitted #:pr-dyn-skipped
    #:present-ubo-align #:present-ubo-alloc #:present-nan-preserve
    #:present-sample-image #:present-quad-vertices #:present-init-quad-gfx #:present-draw-texture-quad
    #:present-target-at #:present-color-target-at #:present-color-target-image #:present-has-target-image-p
    #:present-refresh-crop #:present-show-target
    #:present-invalidate-targets #:present-note-target-writes
    #:+texcache-entries+ #:texcache-hash #:texcache-set-hash #:texcache-check-serial
    #:texcache-set-check-serial #:texcache-invalidate
    #:texcache-dirty-lo #:texcache-dirty-hi #:texcache-clear-dirty #:texcache-mark-dirty
    #:texcache-dirty-row-band
    #:texcache-pitch-find #:texcache-pitch-alloc #:texcache-pitch-drop
    #:texcache-pitch-nbands #:texcache-pitch-hash #:texcache-set-pitch-hash
    #:texcache-wrote #:texcache-mark-dirty-range #:texcache-sync-gen
    ;; generic render-target cache (rtcache.lisp)
    #:+rtcache-entries+ #:*rtcache* #:rtcache #:rtc-address #:rtc-width #:rtc-height #:rtc-host-fmt
    #:rtc-guest-fmt #:rtc-image #:rtc-layout #:rtc-pitch #:rtc-tile-mode #:rtc-span-bytes
    #:rtc-depth-p #:rtc-dirty #:rtc-write-gen #:rtc-next
    #:rtcache-clear-slot #:rtcache-reset #:rtcache-slot-of #:rtcache-at #:rtcache-dims
    #:rtcache-host-fmt #:rtcache-write-gen #:rtcache-dirty-p #:rtcache-occupied-p #:rtcache-mark-dirty
    #:rtcache-finish-writeback #:rtcache-overlaps-p #:rtcache-find-match #:rtcache-pick-slot
    #:rtcache-record #:rtcache-attached-p #:do-rtcache-overlapping #:rtcache-find-for-cpu
    #:with-rtcache-slot
    #:present-video-mode #:present-fit-rect #:pr-aspect-w #:pr-aspect-h
    ;; the texture-environment stages as shaders (envshade.lisp) and coverage resolve shaders (covshade.lisp)
    #:present-env-key #:present-env-module #:present-gx-key #:present-gx-module #:present-gx-copy-key
    #:present-gx-copy-module #:present-texture-shader-module
    #:present-vk-module #:present-vk-storage-format #:present-vk-compute-writes
    #:present-tex-swizzle #:present-shader-module
    #:present-cov-open #:present-cov-close #:present-cov-sampler #:present-cov-bit-fs #:present-cov-resolve-fs
    #:present-cov-set-sample-pos #:present-cov-set-mod-coeff #:present-cov-clear-ms-depth #:present-cov-draw
    #:present-spv-adapt-interface
    ;; generic Vulkan view/sampler/crop, constant-bank & texture-unit continuation caches (vkcache.lisp)
    #:*present-vkcache* #:vkc-views #:vkc-samplers #:vkc-layouts
    #:present-tex-views-drop #:present-tex-view
    #:present-tex-sampler-find #:present-tex-sampler-make
    #:present-tex-format #:present-target-surface-format #:present-format-float-p #:present-format-d24s8-p
    #:present-format-d32fs8-p #:present-tex-host-bytes #:present-tex-host-transform #:present-readback-get
    #:present-unpack-color #:present-gpu-wait #:present-query-count #:present-query-clear #:present-query-room
    #:present-format-numeric-kind #:present-format-srgb-p #:present-vertex-format #:present-surface-format
    #:present-tex-image-bytes #:present-tex-image-transform #:present-tex-decode-format #:present-tex-decode-bytes
    #:present-tex-set-unit #:present-draw-unit-quad #:present-vkcache-sampler-store
    #:present-target-crop #:present-vkcache-set-unit
    #:present-vkcache-stage-alive-p #:present-vkcache-bind #:present-vkcache-invalidate-binds #:present-tex-caches-close
    #:present-stage-cbufs #:present-win-reset #:present-win-add #:present-reset-caches #:present-close-progs
    #:*present-input-hits* #:*present-bufcache* #:pbc-active #:pbc-hits #:pbc-misses #:pbc-invalidated #:pbc-evicts
    #:present-stage-invalidate #:present-stage-invalidate-range
    #:*present-cbufcache* #:pcb-valid #:pcb-hits #:pcb-misses #:pcb-dedups #:pcb-invalidated
    #:present-cbuf-invalidate #:present-cbuf-invalidate-range
    #:present-paged-put #:present-paged-put-wmem #:present-paged-get #:present-texpart-resolve
    #:*present-texpart* #:ptp-stage-entry #:ptp-stage-key #:ptp-stage-mask
    #:present-texpart-invalidate #:present-texpart-env-ok-p #:present-texpart-miss-why #:present-texpart-commit
    ;; generic Vulkan texture upload, RT alias/crop lookup & cache sync (texup.lisp)
    #:present-vk-convert-le #:present-vk-convert-be #:present-vk-texture-shape-key #:present-vk-depth-swizzle #:pair-upload-blocks-le
    #:present-tex-view-type #:present-tex-aspect #:present-vk-tex-ds-stencil-p
    #:present-resolve-tex-format #:present-corner-put
    #:present-vk-tex-reserve #:present-vk-tex-pitch-stage #:present-vk-tex-decode-slices
    #:present-vk-tex-commit #:present-tex-rt-lookup #:present-vk-tex-find #:present-vk-tex-finish
    #:present-upload-region-body #:present-tex-cache-sync
    ;; program cache (progs.lisp)
    #:+progs-entries+ #:*progs* #:*progs-evicted* #:*progs-verbose*
    #:progs-reset #:progs-invalidate-code #:progs-fast-hit-p #:progs-find #:progs-check #:progs-store #:progs-gen #:progs-handle #:progs-mask
    #:progs-extra #:progs-corner #:progs-set-corner #:progs-in-mask #:progs-set-in-mask #:progs-iface-attr-mask #:progs-prune-attrs #:progs-start #:progs-bytes #:progs-unit #:progs-set-unit
    #:progs-unit-bindless #:progs-set-unit-bindless #:progs-note-refusal #:progs-say
    #:pgc-why-counts
    #:+progs-disk-cap+ #:+progs-disk-payload-cap+ #:+progs-disk-hdr-bytes+ #:+progs-disk-hdr-version+
    #:*progs-disk-buf* #:*progs-disk-payload* #:*progs-disk-meta*
    #:progs-disk-meta #:make-progs-disk-meta
    #:pdk-mask #:pdk-extra #:pdk-corner #:pdk-nunits #:pdk-blob-len
    #:pdk-units #:pdk-unit-bindless #:pdk-hits #:pdk-misses #:pdk-saves
    #:host-blobcache-kit-get #:host-blobcache-kit-put
    #:progs-disk-reset #:progs-disk-key-lo #:progs-disk-key-hi
    #:progs-disk-pack #:progs-disk-unpack #:progs-disk-load #:progs-disk-save
    #:progs-disk-apply-meta #:progs-disk-save-entry
    #:+progs-async-cap+ #:+progs-async-mask+
    #:+progs-async-state-idle+ #:+progs-async-state-queued+ #:+progs-async-state-compiling+
    #:+progs-async-state-ready+ #:+progs-async-state-failed+
    #:*progs-async* #:*progs-async-enabled*
    #:progs-async #:make-progs-async
    #:paq-enqueued #:paq-dedup-hits #:paq-completed #:paq-failed
    #:paq-evicted #:paq-full #:paq-sync-bypasses
    #:progs-async-reset #:progs-async-find #:progs-async-enqueue #:progs-async-poll
    #:progs-async-state #:progs-async-handle #:progs-async-error
    #:progs-async-take-next #:progs-async-complete #:progs-async-fail
    #:progs-async-pending-count #:progs-async-stats
    ;; a pair's caches (paircache.lisp)
    #:pair-cache #:make-pair-cache #:pair-cache-open #:pair-cache-close #:pair-module-find #:pair-module-store
    #:pair-module-at #:define-pair-module #:pair-sampler #:pair-sampler-key #:pair-cs-pipeline
    #:pair-view #:pair-view-of #:pair-forget-views #:pair-dummy #:pair-texture-find
    #:pair-texture-check #:pair-texture-new #:pair-texture-ensure #:pair-ready-mask #:pair-bind-textures
    #:pair-prepare-sampled-unit #:pair-prepare-storage-images #:pair-run-compute-dispatch
    #:pair-vertex-binding-set #:pair-bind-upload-vbs #:pair-upload-vertex-stream
    #:pair-dispatch-compute #:pair-stage-compute-data #:pair-stage-draw-data #:pair-storage-image-view
    #:pc-mod-count #:pc-tex-count #:pc-tex-hash #:pc-tex-image
    #:pc-tex-uploads #:pc-tex-hits #:pc-tex-rtt #:pc-tex-full #:pc-tex-failed
    #:pc-sto-image #:pc-sto-target #:pc-sto-view #:pc-cs-buf-off
    #:pc-vb-offsets #:pc-vb-count #:pc-main-addrs #:pc-main-count
    #:stage-cache #:make-stage-cache #:sc-handle #:sc-inputs #:sc-samplers #:sc-aux
    #:stage-cache-reset #:stage-cache-find #:stage-cache-store
    #:pc-tex-address #:pc-tex-key #:pc-tex-vkformat #:pc-tex-checked #:pc-views #:pc-samplers #:pc-layouts #:present-target
    #:pair-texture-recheck #:pair-depth-texel #:pair-depth-to-bits #:pair-depth-from-bits
    #:pair-put-depth-texel #:pair-get-depth-texel
    #:pr-open #:pr-quit #:pr-device #:pr-layout #:pr-cb #:pr-upload #:pr-upload-buffer #:pr-upload-size
    #:present-upload-buffer-of #:present-upload-local #:present-upload-room
    #:pr-pass-color #:pr-pass-read #:pr-want-read #:pr-pass-depth #:pr-pass-width #:pr-pass-height #:pr-pipeline #:pr-sampled
    #:pr-target-address #:pr-target-count #:pr-target-format #:pr-target-width #:pr-target-height
    #:pr-target-pitch #:pr-target-new #:present-target-drawn
    #:pr-target-image #:pr-target-use #:pr-target-stamp #:pr-frames #:pr-uploads #:pr-draws #:pr-clears #:pr-skipped #:pr-skip-why
    #:pr-pass-serial #:pr-pass-hits #:pr-kept-valid #:pr-kept-key #:pr-kept-pipeline
    #:pr-cont-taken #:pr-cont-why #:pr-ib-binds #:pr-ib-kept #:pr-ib-why #:pr-zpass-count
    #:pr-pp-clears-folded #:pr-pp-clears-dead #:pr-pp-barriers-surgical #:pr-pp-barriers-elided
    ;; pictures a machine makes itself (picture.lisp)
    #:present-surface-depth-p
    #:present-picture #:present-picture-put #:present-picture-guest #:present-show #:present-show-black
    #:present-show-image
    #:present-shot
    ;; a rasterizer's primitives drawn exactly by compute shaders (raster.lisp, sx.lisp)
    #:present-flush #:present-raster-open #:present-raster-draw #:present-raster-upload-begin
    #:present-raster-upload #:present-raster-show #:present-raster-read #:*raster* #:rs-open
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
    #:present-raster-want-x #:present-raster-want-y
    #:present-raster-want-w #:present-raster-want-h
    #:rs-dispatches
    #:present-raster-int64-p #:present-raster-memory #:present-raster-module-pipeline
    #:present-raster-module-failed #:present-raster-block #:present-raster-block-data
    #:present-raster-data-word #:present-raster-dispatch #:rs-bits #:present-raster-output
    #:present-raster-hash-rgb #:present-raster-hash-later #:present-raster-hashes
    #:present-raster-hash-take #:present-raster-hashes-settle
    ;; integer shader expressions (sx.lisp), for a GPU's pair that writes its own shaders
    #:sx #:define-sx #:define-sx-params #:sx-param-index #:param #:up #:i64 #:i32 #:shl #:shr #:lsr #:clamp
    #:bits-f32 #:f+ #:f- #:f* #:f/ #:f< #:f<= #:f> #:f>= #:f= #:fmax #:fabs #:ffloor #:floor-i32
    #:floor-i64
    #:sx-begin #:sx-end #:sx-gid #:sx-const #:sx-param #:sx-mem-write #:sx-mem-and #:sx-mem-or #:sx-out-write
    #:sx-when-begin #:sx-when-end #:sx-private #:sx-load #:sx-store #:sx-ctl-if
    #:sx-ctl-else #:sx-ctl-end #:sx-loop-enter #:sx-loop-cond #:sx-loop-cont #:sx-loop-exit
    ;; the device layer (hosts.lisp), declared once for every machine
    #:host-vkp-title #:host-vkp-title-fact #:*ref-title* #:host-vkp-video-mode #:host-vkp-surface-size
    #:*ref-surface-size* #:host-vkp-show-rect #:host-vkp-open #:host-vkp-close #:host-vkp-device #:host-vkp-pipeline-layout #:host-vkp-format-features #:host-vkp-key-off #:host-vkp-say #:*ref-missing-formats* #:host-vkp-say-depth-formats #:host-vkp-texture-pool #:host-vkp-texture-set-layout #:host-vkp-poll
    #:host-vkp-image #:host-vkp-image-layers #:host-vkp-image-view #:host-vkp-image-layer-view #:host-vkp-upload-buffer #:host-vkp-upload-size #:host-vkp-upload-chunk #:host-vkp-upload-cached
    #:host-vkp-vram-visible #:host-vkp-present-direct #:host-vkp-set-present-direct #:host-vkp-frame-dump #:host-vkp-set-frame-dump #:host-vkp-sync-writeback #:host-vkp-now-ns
    #:host-vkp-host-mem-import-align #:host-vkp-import-host-buffer #:host-vkp-free-imported-buffer
    #:present-host-mem-import-align #:present-cap-host-mem-import
    #:host-vkp-in-flight
    #:host-vkp-read-barrier
    #:host-vkp-put8 #:host-vkp-put16 #:host-vkp-put32 #:host-vkp-put64 #:host-vkp-up-get64 #:host-vkp-put-words #:host-vkp-put-span #:+put-span-words+ #:host-vkp-put-pages #:host-vkp-put-span64 #:+put-span64-words+ #:host-vkp-frame-begin #:host-vkp-pass-barrier #:host-vkp-pass-barrier-domains
    #:host-vkp-frame-end #:host-vkp-pixel #:host-vkp-dump #:host-vkp-texture #:host-vkp-image-free
    #:host-vkp-image-handle #:host-vkp-image-gen #:host-vkp-image-use #:host-vkp-texture-copy #:host-vkp-texture-copy-aspect
    #:host-vkp-texture-copy-box #:host-vkp-tex-cpu-begin #:host-vkp-tex-cpu-end
    #:host-vkp-put-guest #:host-vkp-put-wmem #:host-vkp-zero #:host-vkp-put-guest-strided #:host-vkp-put-constants #:host-vkp-put-indices #:host-vkp-put-quad-indices
    #:host-vkp-read-image #:host-vkp-read-image-aspect #:host-vkp-read-image-rect #:host-vkp-wait #:host-vkp-wait-last #:host-vkp-get-guest #:host-vkp-get-guest-rect #:host-vkp-defer-writeback #:host-vkp-get #:host-vkp-get-span #:host-vkp-hash-rgb
    #:host-vkp-hash-later #:host-vkp-hashes #:host-vkp-hash-take #:host-vkp-bind-programs #:host-vkp-bind-gcn
    #:host-vkp-shade-debug #:host-vkp-flush #:host-vkp-bind-vertex-buffer
    #:host-vkp-query-begin #:host-vkp-query-end #:host-vkp-query-room #:host-vkp-query-clear #:host-vkp-query-read
    #:host-vkp-raster-open #:host-vkp-recs-open #:host-vkp-recs-put32 #:host-vkp-recs-put-span #:host-vkp-raster-pipeline
    #:host-vkp-raster-barrier #:host-vkp-raster-dispatch #:host-vkp-raster-dispatch-recs #:host-vkp-raster-upload #:host-vkp-raster-read #:host-vkp-raster-read-runs #:host-vkp-raster-output
    #:host-vkp-shader-int64 #:host-vkp-shader-float64 #:host-vkp-raster-data-range
    #:host-vkp-compute-pipeline #:host-vkp-compute-dispatch #:host-vkp-upload-to-guest
    ;; block-compressed texture decode compute shaders (texdec.lisp)
    #:+texdec-bc1+ #:+texdec-bc2+ #:+texdec-bc3+ #:+texdec-bc4-unorm+ #:+texdec-bc4-snorm+
    #:+texdec-bc5-unorm+ #:+texdec-bc5-snorm+ #:+texdec-bc6h-uf16+ #:+texdec-bc6h-sf16+
    #:+texdec-bc7+ #:+texdec-e5b9g9r9+ #:+texdec-astc+
    #:+texdec-etc2-rgb+ #:+texdec-etc2-rgb-a1+ #:+texdec-etc2-rgba+
    #:+texdec-eac-unorm+ #:+texdec-eac-snorm+ #:+texdec-eacx2-unorm+ #:+texdec-eacx2-snorm+
    #:texdec-kind-of-codec #:texdec-format-kind #:texdec-format-block-w #:texdec-format-block-h
    #:texdec-build-module #:texdec-dispatch #:texdec-dispatch-block #:texdec-close
    #:detile-begin #:detile-div #:detile-rem #:detile-store #:detile-pipeline-of #:detile-run #:detile-dispatch-to-image
    #:detile-block-room-p #:detile-reserve #:*detile-out* #:*detile-dst*
    ;; envshade data & vertex staging (envshade.lisp, vkgfx.lisp)
    #:present-env-stage-data #:present-env-upload-vertices #:present-env-vertex-input
    ;; guest-agnostic core:gfx + core:grv Vulkan replay layer (vkgfx.lisp)
    #:vkgfx #:make-vkgfx #:*vkgfx* #:vgx-pc #:vgx-draws #:vgx-skips #:vgx-why #:vgx-why-count
    #:vgx-made #:vgx-failed #:vgx-failed-op #:vgx-dispatches #:vgx-dispatch-skips #:vgx-dispatch-why #:vgx-dispatch-aux
    #:vgx-loads #:vgx-writebacks #:vgx-depth-loads #:vgx-depth-writebacks #:vgx-tex-decoded
    #:vgx-aux1 #:vgx-aux2 #:vgx-pending #:vgx-vs-slot #:vgx-detile-pipe #:vgx-wb-refused #:vgx-wb-said
    #:vgx-depth-form #:vgx-depth-said #:vgx-tex-dispatches #:vgx-tex-yuv
    #:vgx-dirty #:vgx-stale #:vgx-known #:vgx-fmt #:vgx-cs-img
    #:vgx-vs-cache #:vgx-fs-cache #:vgx-dummy #:vgx-refusal
    #:vgx-untranslated #:vgx-vp-up #:vgx-vp-off #:vgx-fp-up #:vgx-fp-off #:vgx-bound-up #:vgx-bound-vp #:vgx-bound-fp
    #:vgx-direct-vg #:vgx-direct-pso #:vgx-direct-vs #:vgx-direct-pass-open #:vgx-direct-img #:vgx-direct-w #:vgx-direct-h
    #:vgx-efb-dirty #:vgx-efb-cpu-newer #:vgx-efb-zdirty #:vgx-efb-zcpu-newer #:vgx-batch-count #:vgx-kept-used
    #:present-vkgfx-reset #:present-vkgfx-skip #:present-vkgfx-cs-skip #:present-vkgfx-module #:present-vkgfx-env-module
    #:present-vkgfx-progs-module #:present-vkgfx-depth-form #:present-vkgfx-local-read-p
    #:present-vkgfx-uniform-data #:present-vkgfx-upload-vertices
    #:present-vkgfx-texture-image #:present-vkgfx-prepare-textures #:present-vkgfx-prepare-env-textures
    #:present-vkgfx-prepare-masked-textures #:present-vkgfx-decode-tex-levels #:present-vkgfx-ensure-cube-tex
    #:present-vkgfx-upload-tex-linear #:present-vkgfx-upload-tex-paletted #:present-vkgfx-upload-tex-detile
    #:present-vkgfx-tex-finish-upload #:present-vkgfx-pass-color-view
    #:present-vkgfx-note-target #:present-vkgfx-load-color-pixels #:present-vkgfx-load-depth-pixels
    #:present-vkgfx-writeback-color-pixels #:present-vkgfx-writeback-depth-pixels #:present-vkgfx-sync-targets
    #:present-vkgfx-transfer-surface #:present-vkgfx-color-format-ok-p
    #:present-vkgfx-stage-draw-data #:present-vkgfx-draw #:present-vkgfx-draw-vb #:present-vkgfx-dispatch
    #:present-vkgfx-topology #:present-vkgfx-upload-indices #:present-vkgfx-compile-stage-cache
    #:present-vkgfx-disk-backend #:present-vkgfx-disk-limits #:present-vkgfx-spv-to-payload
    #:present-vkgfx-payload-to-spv #:present-vkgfx-disk-load-spv #:present-vkgfx-stage-cache-load
    #:present-vkgfx-viewport-params #:present-vkgfx-put-constants #:present-vkgfx-bind-programs
    #:present-vkgfx-put32 #:present-vkgfx-shade-debug #:present-vkgfx-convert-be #:present-vkgfx-host-block-bytes
    #:present-vkgfx-vertex-format-ok-p #:present-vkgfx-upload-const4 #:present-vkgfx-upload-imm4
    #:present-vkgfx-bind-vertex-attr #:present-vkgfx-commit-draw #:present-vkgfx-target-at-for
    #:present-vkgfx-mark-target #:present-vkgfx-target-current-p #:present-vkgfx-texture-target
    #:present-vkgfx-depth-target-at-p #:present-vkgfx-record-readback #:present-vkgfx-note-main-targets
    #:present-vkgfx-target-containing #:present-vkgfx-bc-codec #:present-vkgfx-srgb-by-view
    #:present-vkgfx-texture-key #:present-vkgfx-texture-faces #:present-vkgfx-texture-shadow-p
    #:present-vkgfx-sampler-normalized #:present-vkgfx-dummy #:present-vkgfx-texture-no-format
    #:present-vkgfx-texture-decoded #:present-vkgfx-rtt-view-format #:present-vkgfx-swizzle-word
    #:present-vkgfx-upload-gfx-level #:present-vkgfx-upload-gfx-texture #:present-vkgfx-ensure-gfx-texture #:present-vkgfx-prepare-gfx-unit
    #:present-vkgfx-vk-fields #:present-vkgfx-lower-writes #:present-vkgfx-direct-open #:present-vkgfx-direct-close
    #:present-vkgfx-direct-set-target #:present-vkgfx-direct-flush #:present-vkgfx-direct-end-frame
    #:present-vkgfx-define-compute-shader #:present-vkgfx-dispatch-spv
    #:present-vkgfx-swap-rgba #:present-vkgfx-envgx-module #:present-vkgfx-envgx-copy-module
    #:present-vkgfx-vec4-vertex-input #:present-vkgfx-gcn-words #:present-vkgfx-bind-gcn
    #:present-vkgfx-upload-f32-batch #:present-vkgfx-upload-fullscreen-tri
    #:present-vkgfx-load-rgba8-array #:present-vkgfx-load-depth-array #:present-vkgfx-read-rgba8-pixel
    #:present-vkgfx-read-depth-array #:present-vkgfx-upload-rgba8-tex #:present-vkgfx-ensure-rgba8-tex
    #:present-vkgfx-prepare-rgba8-units #:present-vkgfx-draw-simple #:present-vkgfx-copy-pass
    #:present-vkgfx-forget-target-keys
    ;; backend-neutral presenter replay API (vkgfx.lisp; wired to the active replay backend)
    #:present-replay-pc #:present-replay-stage-cache
    #:present-replay-stage-inputs #:present-replay-stage-samplers #:present-replay-stage-aux
    #:present-replay-made #:present-replay-failed #:present-replay-untranslated
    #:present-replay-no-format #:present-replay-tex-decoded
    #:present-replay-add-untranslated #:present-replay-inc-failed
    #:present-replay-vp-up #:present-replay-vp-off #:present-replay-fp-up #:present-replay-fp-off
    #:present-replay-set-vp-cache #:present-replay-set-fp-cache
    #:present-replay-set-vb-count #:present-replay-tex-image
    #:present-replay-srgb-by-view #:present-replay-depth-target-at-p #:present-replay-shade-debug
    #:present-replay-stage-cache-load #:present-replay-compile-stage-cache
    #:present-replay-put-constants #:present-replay-put32 #:present-replay-viewport-params
    #:present-replay-bind-programs
    #:present-replay-upload-gfx-texture #:present-replay-ensure-gfx-texture #:present-replay-prepare-gfx-unit
    #:present-replay-texture-faces #:present-replay-texture-shadow-p
    #:present-replay-host-block-bytes #:present-replay-convert-be #:present-replay-upload-const4
    #:present-replay-vertex-format-ok-p #:present-replay-upload-imm4 #:present-replay-bind-vertex-attr
    #:present-replay-topology #:present-replay-upload-indices #:present-replay-commit-draw
    #:present-replay-note-main-targets #:present-replay-target-containing #:present-replay-target-at-for
    #:present-replay-record-readback #:present-replay-mark-target #:present-replay-target-current-p
    #:present-replay-overwritten
    #:present-replay-async-enable #:present-replay-async-enqueue
    #:present-replay-async-poll #:present-replay-async-pump
    #:present-replay-async-pending #:present-replay-async-stats
    #:present-replay-async-reset
    #:*present-trace* #:*present-format-verbose*))
