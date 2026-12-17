;;;; package.lisp - the PRESENT package: the abstract graphics state on Vulkan, whatever GPU wrote it; frames shown.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :present
  (:use :cl :core :isa.vk)
  (:export
    ;; the presenter (frame.lisp): open it, render the state's targets, clears, pipelines, show
    #:present #:*present* #:*present-arena* #:*present-gfx* #:present-open #:present-close #:present-poll
    #:present-frame #:present-frame-end #:present-end-pass #:present-pass #:present-clear #:present-pipeline #:present-use-pipeline #:present-pipeline-key
    #:present-copy-gfx #:present-align #:present-skip #:present-mix #:present-surface-vk-format
    #:present-image-attach #:present-max-images #:present-gpu-open #:present-gpu-close #:present-target-forget
    #:present-retire-shader #:present-texture-fs #:present-read-tile-w #:present-read-tile-h
    #:present-read-rect #:present-read-depth-stencil-rect #:present-reserve-upload #:present-with-image-upload
    #:present-emit-dynamic-state #:present-emit-vertex-buffer
    #:present-sample-image #:present-quad-vertices #:present-init-quad-gfx #:present-draw-texture-quad
    #:present-target-at #:present-color-target-at #:present-color-target-image #:present-has-target-image-p
    #:present-refresh-crop #:present-show-target
    #:present-invalidate-targets #:present-note-target-writes
    #:+texcache-entries+ #:texcache-hash #:texcache-set-hash #:texcache-check-serial
    #:texcache-set-check-serial #:texcache-invalidate
    #:texcache-dirty-lo #:texcache-dirty-hi #:texcache-clear-dirty #:texcache-mark-dirty
    #:texcache-pitch-find #:texcache-pitch-alloc #:texcache-pitch-drop
    #:texcache-pitch-nbands #:texcache-pitch-hash #:texcache-set-pitch-hash
    #:texcache-mark-dirty-range #:texcache-sync-gen
    ;; generic render-target cache (rtcache.lisp)
    #:+rtcache-entries+ #:*rtcache* #:rtcache #:rtc-address #:rtc-width #:rtc-height #:rtc-host-fmt
    #:rtc-guest-fmt #:rtc-image #:rtc-layout #:rtc-pitch #:rtc-tile-mode #:rtc-span-bytes
    #:rtc-depth-p #:rtc-dirty #:rtc-write-gen #:rtc-next
    #:rtcache-clear-slot #:rtcache-reset #:rtcache-slot-of #:rtcache-at #:rtcache-dims
    #:rtcache-host-fmt #:rtcache-write-gen #:rtcache-dirty-p #:rtcache-mark-dirty
    #:rtcache-finish-writeback #:rtcache-overlaps-p #:rtcache-find-match #:rtcache-pick-slot
    #:rtcache-record #:rtcache-attached-p #:do-rtcache-overlapping #:rtcache-find-for-cpu
    #:with-rtcache-slot
    #:present-video-mode #:present-fit-rect #:pr-aspect-w #:pr-aspect-h
    ;; the texture-environment stages as shaders (envshade.lisp)
    #:present-env-key #:present-env-module #:present-gx-key #:present-gx-module #:present-gx-copy-key
    #:present-gx-copy-module #:present-texture-shader-module
    ;; program cache (progs.lisp)
    #:+progs-entries+ #:*progs* #:*progs-evicted*
    #:progs-reset #:progs-find #:progs-check #:progs-store #:progs-gen #:progs-handle #:progs-mask
    #:progs-extra #:progs-corner #:progs-set-corner #:progs-start #:progs-bytes #:progs-unit #:progs-set-unit
    #:progs-unit-bindless #:progs-set-unit-bindless #:progs-say
    ;; a pair's caches (paircache.lisp)
    #:pair-cache #:make-pair-cache #:pair-cache-open #:pair-cache-close #:pair-module-find #:pair-module-store
    #:pair-module-at #:define-pair-module #:pair-sampler #:pair-view #:pair-view-of #:pair-forget-views #:pair-dummy #:pair-texture-find
    #:pair-texture-check #:pair-texture-new #:pair-bind-textures #:pc-mod-count #:pc-tex-count #:pc-tex-hash #:pc-tex-image
    #:pc-tex-address #:pc-tex-key #:pc-tex-vkformat #:pc-tex-checked #:pc-views #:pc-samplers #:pc-layouts #:present-target
    #:pair-texture-recheck #:pair-depth-texel #:pair-depth-to-bits #:pair-depth-from-bits
    #:pr-open #:pr-quit #:pr-device #:pr-layout #:pr-cb #:pr-upload #:pr-upload-buffer #:pr-upload-size
    #:present-upload-buffer-of #:present-upload-local #:present-upload-room
    #:pr-pass-color #:pr-pass-read #:pr-want-read #:pr-pass-depth #:pr-pass-width #:pr-pass-height #:pr-pipeline #:pr-sampled
    #:pr-target-address #:pr-target-count #:pr-target-format #:pr-target-width #:pr-target-height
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
    #:present-raster-upload #:present-raster-show #:present-raster-read #:*raster* #:rs-open #:rs-draws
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
    #:rs-skipped #:rs-dispatches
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
    #:sx-when-begin #:sx-when-end #:sx-op-banned-p #:sx-rem-sdiv #:sx-private #:sx-load #:sx-store #:sx-ctl-if
    #:sx-ctl-else #:sx-ctl-end #:sx-loop-enter #:sx-loop-cond #:sx-loop-cont #:sx-loop-exit
    ;; the device layer (hosts.lisp), declared once for every machine
    #:host-vkp-title #:host-vkp-title-fact #:*ref-title* #:host-vkp-video-mode #:host-vkp-surface-size
    #:*ref-surface-size* #:host-vkp-show-rect #:host-vkp-open #:host-vkp-close #:host-vkp-device #:host-vkp-pipeline-layout #:host-vkp-format-features #:host-vkp-key-off #:host-vkp-say #:*ref-missing-formats* #:host-vkp-say-depth-formats #:host-vkp-texture-pool #:host-vkp-texture-set-layout #:host-vkp-poll
    #:host-vkp-image #:host-vkp-image-layers #:host-vkp-image-view #:host-vkp-image-layer-view #:host-vkp-upload-buffer #:host-vkp-upload-size #:host-vkp-upload-chunk #:host-vkp-upload-cached
    #:host-vkp-vram-visible #:host-vkp-present-direct #:host-vkp-set-present-direct #:host-vkp-frame-dump #:host-vkp-set-frame-dump #:host-vkp-sync-writeback #:host-vkp-now-ns
    #:host-vkp-in-flight
    #:host-vkp-read-barrier
    #:host-vkp-put8 #:host-vkp-put16 #:host-vkp-put32 #:host-vkp-put64 #:host-vkp-up-get64 #:host-vkp-put-words #:host-vkp-put-span #:+put-span-words+ #:host-vkp-put-pages #:host-vkp-put-span64 #:+put-span64-words+ #:host-vkp-frame-begin #:host-vkp-pass-barrier #:host-vkp-pass-barrier-domains
    #:host-vkp-frame-end #:host-vkp-pixel #:host-vkp-dump #:host-vkp-texture #:host-vkp-image-free
    #:host-vkp-image-handle #:host-vkp-image-use #:host-vkp-texture-copy #:host-vkp-texture-copy-aspect
    #:host-vkp-texture-copy-box
    #:host-vkp-put-guest #:host-vkp-put-guest-strided #:host-vkp-put-constants #:host-vkp-put-indices #:host-vkp-put-quad-indices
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
    #:detile-begin #:detile-div #:detile-rem #:detile-store #:detile-pipeline-of #:detile-run
    #:detile-reserve #:*detile-out* #:*detile-dst*
    #:*present-trace* #:*present-format-verbose*))
