;;;; dx12pkg.lisp - the PRESENT package of a build whose GPU host is Direct3D 12 (XSPE_GPU=dx12).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Dedicated Direct3D 12 presenter matching src/present/vdpkg.lisp
;;;; and src/present/pcpkg.lisp conventions while
;;;; routing drawing operations through src/isa/dx12 and DXIL shaders
;;;; through src/isa/dxil against tools/ctil/resolute/dx12.

(defpackage :present
  (:use :cl :core :isa.dx12 :isa.dxil)
  (:export
    ;; presenter state (dx12state.lisp / dx12frame.lisp)
    #:present #:make-present #:*present* #:*present-gfx*
    #:pr-open #:pr-frames #:pr-width #:pr-height
    #:pr-device #:pr-root-sig
    #:pr-cmd #:pr-draws #:pr-skipped #:pr-skip-why #:pr-uploads
    #:pr-arena #:pr-shader-arena #:pr-vs-ptr #:pr-vs-len #:pr-ps-ptr #:pr-ps-len
    #:pr-clear-vs-ptr #:pr-clear-ps-u-ptr #:pr-clear-ps-i-ptr #:pr-clear-ps-f-ptr #:pr-tex-vs-ptr
    #:pr-pipeline #:pr-upload #:pr-slot #:pr-pic-image #:pr-pic-width #:pr-pic-height
    ;; presenter lifecycle & run-layer interface
    #:present-open #:present-close #:present-poll #:present-video-mode #:present-fit-rect #:present-shot
    #:present-gpu-open #:present-gpu-close
    #:present-picture #:present-picture-put #:present-picture-guest #:present-show #:present-show-black
    ;; frame, target, state & drawing API (for Direct3D 12 & vkdx12)
    #:present-frame #:present-frame-end #:present-wait #:present-flush
    #:present-target #:present-target-free #:present-target-handle #:present-target-view #:present-target-use
    #:present-clear #:present-clear-masked #:present-pass #:present-pipeline #:present-draw
    #:present-align #:present-skip #:present-mix #:present-copy-gfx #:present-register-shader #:present-retire-shader
    #:present-destroy-retired #:present-drain-retired #:present-upload-slice #:present-reserve-upload #:present-bind-cbv
    #:present-upload #:present-put8 #:present-put16 #:present-put32
    #:present-upload-gpu-va #:present-shader-stage-arena
    #:present-pixel #:present-debug-errors
    ;; built-in DXIL shaders (dx12shader.lisp)
    #:dx12-copy-bytes-to-arena
    #:present-dx12-ensure-shaders
    #:present-dx12-ensure-clear-shaders #:present-dx12-ensure-tex-vs #:present-dx12-texture-ps
    ;; generic texture cache (texcache.lisp), render-target cache (rtcache.lisp), and program cache (progs.lisp)
    #:+texcache-entries+ #:*texcache* #:*texcache-fresh* #:*texcache-evicted*
    #:texcache-reset #:texcache-wrote #:texcache-range-valid #:texcache-now #:texcache-range-now #:texcache-valid
    #:texcache-find #:texcache-uploaded #:texcache-image #:texcache-set-image #:texcache-say
    #:texcache-hash #:texcache-set-hash #:texcache-check-serial #:texcache-set-check-serial
    #:texcache-invalidate #:texcache-recheck-hash
    #:texcache-dirty-lo #:texcache-dirty-hi #:texcache-clear-dirty #:texcache-mark-dirty
    #:texcache-pitch-find #:texcache-pitch-alloc #:texcache-pitch-drop
    #:texcache-pitch-nbands #:texcache-pitch-hash #:texcache-set-pitch-hash
    #:texcache-mark-dirty-range #:texcache-sync-gen
    #:tcx-count #:tcx-uploads #:tcx-hits #:tcx-written #:tcx-evicted #:tcx-bumped #:tcx-skipped
    #:+rtcache-entries+ #:*rtcache* #:rtcache #:rtc-address #:rtc-width #:rtc-height #:rtc-host-fmt
    #:rtc-guest-fmt #:rtc-image #:rtc-layout #:rtc-pitch #:rtc-tile-mode #:rtc-span-bytes
    #:rtc-depth-p #:rtc-dirty #:rtc-write-gen #:rtc-aux-image #:rtc-tag #:rtc-flags #:rtc-age #:rtc-next
    #:rtcache-clear-slot #:rtcache-reset #:rtcache-slot-of #:rtcache-at #:rtcache-dims
    #:rtcache-host-fmt #:rtcache-write-gen #:rtcache-dirty-p #:rtcache-mark-dirty #:rtcache-finish-writeback #:rtcache-overlaps-p
    #:rtcache-find-match #:rtcache-find-guest #:rtcache-pick-slot #:rtcache-pick-lru-slot #:rtcache-record #:rtcache-attached-p
    #:do-rtcache-active #:do-rtcache-overlapping #:rtcache-find-for-cpu #:with-rtcache-slot
    #:+progs-entries+ #:*progs* #:*progs-evicted*
    #:progs-reset #:progs-find #:progs-check #:progs-store #:progs-gen #:progs-handle #:progs-mask
    #:progs-extra #:progs-corner #:progs-set-corner #:progs-start #:progs-bytes #:progs-unit #:progs-set-unit #:progs-say
    #:pgc-count #:pgc-hits #:pgc-made #:pgc-failed #:pgc-written #:pgc-evicted
    ;; host_dx12p_* device layer (dx12hosts.lisp)
    #:host-dx12p-open #:host-dx12p-close
    #:host-dx12p-device #:host-dx12p-root-signature
    #:host-dx12p-debug-errors #:host-dx12p-poll
    #:host-dx12p-title #:host-dx12p-title-fact #:host-dx12p-video-mode
    #:host-dx12p-surface-size #:host-dx12p-show-rect
    #:host-dx12p-image #:host-dx12p-image-format #:host-dx12p-image-size
    #:host-dx12p-image-view
    #:host-dx12p-texture #:host-dx12p-image-handle #:host-dx12p-image-free #:host-dx12p-image-use
    #:host-dx12p-texture-copy #:host-dx12p-texture-copy-box #:host-dx12p-tex-stage-used
    #:host-dx12p-srv-make #:host-dx12p-srv-free #:host-dx12p-sampler-make #:host-dx12p-sampler-free
    #:host-dx12p-texture-slots #:host-dx12p-bind-textures #:host-dx12p-shader-make #:host-dx12p-shader-free
    #:host-dx12p-upload-buffer #:host-dx12p-upload-gpu-va #:host-dx12p-upload-size
    #:host-dx12p-in-flight
    #:host-dx12p-put8 #:host-dx12p-put16 #:host-dx12p-put32 #:host-dx12p-get
    #:host-dx12p-frame-begin #:host-dx12p-frame-end
    #:host-dx12p-wait #:host-dx12p-flush #:host-dx12p-read-image-rect
    #:host-dx12p-pixel #:host-dx12p-dump
    ;; run-layer title compatibility aliases
    #:host-vkp-title #:host-vkp-title-fact
    ;; eval-time reference trace state
    #:*present-dx12-trace* #:present-dx12-trace-reset
    #:*present-dx12-shader-live* #:*present-dx12-shader-made*
    #:*present-dx12-shader-freed* #:*present-dx12-shader-double-freed*))
