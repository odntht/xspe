;;;; package.lisp - the ISA.RDNA package: AMD's RDNA shader ISA (gfx10: encodings, a decoder, semantics).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :isa.rdna
  (:use :cl :core)
  (:export
    ;; the render-target tiling (tile.lisp)
    #:rt-tile-offset #:+tile-mode-render-target+
    #:std-tile-offset #:+tile-mode-std-256b+ #:+tile-mode-std-4kb+ #:+tile-mode-std-64kb+
    ;; the descriptors' formats (desc.lisp)
    #:rdna-desc-format
    ;; the state (state.lisp)
    #:rdna #:make-rdna #:rdna-p #:copy-rdna #:rdna-gfx #:rdna-wave-size
    #:rdna-sgpr #:rdna-vgpr #:rdna-scc #:rdna-wave64 #:rdna-mode #:rdna-status #:rdna-trapsts
    #:rdna-pc #:rdna-npc #:rdna-exc
    #:+exc-none+ #:+exc-illegal+ #:+rdna-lanes+ #:+rdna-vgprs+ #:rdna-vgpr-index
    #:+src-vcc-lo+ #:+src-vcc-hi+ #:+src-ttmp0+ #:+src-m0+ #:+src-null+ #:+src-saddr-off+ #:+src-exec-lo+ #:+src-exec-hi+
    #:+src-zero+ #:+src-sdwa+ #:+src-dpp16+ #:+src-dpp8+ #:+src-dpp8fi+ #:+src-vccz+ #:+src-execz+
    #:+src-scc+ #:+src-literal+ #:+src-vgpr0+
    ;; the encoding families and the opcode table (defrdna.lisp)
    #:defrdnafmt #:defrdnaenc #:rdna-format #:rdna-formats #:rdna-format-index #:rdna-format-fields
    #:rdna-encoding #:rdna-encodings #:rdna-field #:define-rdna-classifier
    #:defrdnavop3 #:defrdnatail #:rdna-vop3-forms #:rdna-tail
    ;; the run-time classifier (formats.lisp), decoder (decode.lisp), and encoder (encode.lisp)
    #:rdna-format-of #:rdna-format-dwords #:rdna-decode #:rdna-insn-dwords #:rdna-say-op
    #:*rdna-amd-families* #:rdna-gfmt #:rdna-sdwa-p #:rdna-dpp-p #:rdna-opsel-p #:rdna-sdwa-src #:rdna-sdwa-mods
    #:rdna-sdwa-sdst #:rdna-sdwa-ok
    #:rdna-smem-op #:rdna-smem-base #:rdna-smem-dst #:rdna-smem-offset #:rdna-vop3-op #:rdna-vop3-clamp
    #:rdna-mtbuf-op #:rdna-mtbuf-fmt #:rdna-vsharp-fmt #:rdna-tsharp-size
    #:rdna-gfx-sym
    ;; the ROCm host's combinations (rop.lisp)
    #:*rocm-combinations* #:rocm-combination-roles #:rocm-rop-plan
    ;; the cost models (cost.lisp, cost/<vendor>/<family>/<chip>.lisp)
    #:defrdnacost #:*rdna-cost* #:rdna-op-cost-units #:*rdna-grv-own-costs* #:rdna-grv-leaf-cost
    #:rdna-cost-prop #:rdna-hazard-cycles #:rdna-occupancy-cycles #:rdna-memory-prop
    #:rdna-pm4-ns #:rdna-kmd-submit-us #:rdna-ib-amortized-ns
    #:rdna-ring-trap-prop #:rdna-ib-sg-prop #:rdna-big-wave-cache-prop
    #:rdna-must-avoid #:rdna-vcn-fps #:rdna-wave-impact #:rdna-select-coop
    #:rdna-drm-cost #:rdna-drm-stride #:rdna-gcr-cost #:rdna-invalidation-plan
    #:rdna-select-scatter-gather #:rdna-select-big-wave-cache-policy
    ;; the code object ROCm loads (elf.lisp)
    #:rdna-code-object
    ;; semantics (sem.lisp, gen/sem-<table>.lisp)
    #:defrdnasem #:defrdnasem-hand #:find-rdna-sem #:rdna-sem-list #:rdnas-name #:rdnas-width #:rdnas-body
    #:rdnas-hand #:rdna-int-valu #:rdna-float-valu #:rdna-forms-named
    ;; amdgpu DRM kernel interface (kmd.lisp) and GFX10 compute/graphics PM4 builder (pm4.lisp)
    #:amdgpu #:make-amdgpu #:amdgpu-open #:amdgpu-open-place #:amdgpu-query-info #:amdgpu-query-memory #:amdgpu-vram-visible-p #:amdgpu-query-gfx-info
    #:amdgpu-ctx-create #:amdgpu-ctx-destroy
    #:amdgpu-syncobj-create #:amdgpu-syncobj-destroy #:amdgpu-bo-alloc #:amdgpu-bo-userptr #:amdgpu-bo-free
    #:amdgpu-bo-export-dmabuf #:amdgpu-bo-import-dmabuf
    #:amdgpu-submit #:amdgpu-submit-at #:amdgpu-submit-fenced #:amdgpu-fence-take #:amdgpu-fence-give #:amdgpu-wait-cs #:amdgpu-wait-cs-seq #:amdgpu-cs-status #:amdgpu-wait-syncobj #:amdgpu-close
    #:amdgpu-fd #:amdgpu-ctx #:amdgpu-device-id #:amdgpu-family #:amdgpu-cu-count
    #:amdgpu-ids-flags #:amdgpu-pcie-gen #:amdgpu-pcie-num-lanes #:amdgpu-vram-total #:amdgpu-vram-visible
    #:amdgpu-gpu-counter-freq #:amdgpu-wave-size #:amdgpu-gc-major #:amdgpu-gc-minor
    #:amdgpu-ib-start-align #:amdgpu-ib-size-align #:amdgpu-ip-disc-ver #:amdgpu-compute-rings #:amdgpu-gfx-rings #:amdgpu-gfx-ib-start-align #:amdgpu-gfx-ib-size-align
    #:amdgpu-seq
    #:amdgpu-bo-va #:amdgpu-bo-map #:amdgpu-bo-handle #:amdgpu-bo-bytes #:amdgpu-bo-userptr-addr
    #:amdgpu-bo-always-valid #:amdgpu-last-cs-nbos #:amdgpu-cs-userptr
    #:amdgpu-bo-alive #:+amdgpu-max-bos+ #:host-amdgpu-close #:host-amdgpu-errno #:host-amdgpu-say-errno
    #:host-amdgpu-map-write32 #:host-amdgpu-map-write64 #:host-amdgpu-map-read32 #:host-amdgpu-map-read64
    #:host-amdgpu-map-put-span #:host-amdgpu-map-put-pages #:host-amdgpu-map-put-span64 #:host-amdgpu-map-get-span
    #:host-amdgpu-pages-addr #:host-amdgpu-is-ref
    #:host-amdgpu-now-ns #:host-amdgpu-map-to-guest #:host-amdgpu-map-from-guest #:host-amdgpu-map-to-guest-rgba32 #:host-amdgpu-map-to-host #:amdgpu-const
    ;; the encoder (encode.lisp): a kernel of our own written at build time (src/present/amframe.lisp)
    #:rdna-encode #:rdna-encode-vop3 #:rdna-inline-operand #:rdna-vgpr-operand
    #:rdna-ib #:make-rdna-ib #:rdna-ib-base #:rdna-ib-pos #:rdna-ib-reset #:rdna-ib-reset-at #:rdna-ib-emit #:rdna-cp-body #:rdna-cp-dispatch-body #:+pm4-nop-1dw+ #:rdna-ib-write-data32
    #:rdna-ib-cs-flush #:rdna-ib-acquire-mem #:rdna-ib-acquire-mem-range #:rdna-ib-acquire-mem-discard
    #:rdna-ib-release-ts #:rdna-ib-wait-reg-mem-eq #:rdna-ib-wait-reg-mem-ge
    #:rdna-ib-indirect-buffer #:rdna-ib-cond-exec #:rdna-ib-pad
    #:rdna-ib-dispatch-w32 #:rdna-ib-dispatch-w32-mode #:rdna-ib-dispatch-w32-2d #:rdna-ib-dispatch-w32-2d-nosync
    #:rdna-ib-dispatch-w64 #:rdna-ib-dispatch-w64-mode #:rdna-ib-dispatch-w64-2d #:rdna-ib-dispatch-w64-2d-nosync
    #:rdna-pm4-gfx-hdr #:rdna-ib-set-ctx #:rdna-ib-set-ctx2 #:rdna-ib-set-ctx4 #:rdna-ib-set-ctx-seq-hdr
    #:rdna-ib-set-gfx-sh #:rdna-ib-set-gfx-sh2 #:rdna-ib-set-gfx-sh4 #:rdna-ib-set-ucfg #:rdna-ib-set-ucfg4 #:rdna-ib-set-ucfg-idx
    #:rdna-ib-context-control #:rdna-ib-clear-state #:rdna-ib-gfx-event #:rdna-ib-gfx11-pixel-pipe-stat
    #:rdna-gfx-exp-w0 #:rdna-gfx-exp-w1 #:rdna-gfx10-vintrp
    #:rdna-gfx11-lds-param #:rdna-gfx11-vinterp-w0 #:rdna-gfx11-vinterp-w1 #:rdna-gfx11-vmov-dpp-quad0-w0 #:rdna-gfx11-vmov-dpp-quad0-w1
    #:rdna-gfx-mimg-sample-2d-w0 #:rdna-gfx-mimg-sample-2d-w1
    #:*rdna-gfx-last-vgprs* #:*rdna-gfx-last-sgprs*
    #:rdna-build-gfx-clear-vs #:rdna-build-gfx-clear-ps #:rdna-build-gfx-clear-ps32 #:rdna-build-gfx-resolve-ps #:rdna-build-gfx-vs
    #:rdna-ib-gfx-acquire-mem #:rdna-ib-gfx-acquire-mem-range #:rdna-ib-gfx-flush-cb-db-wait
    #:rdna-ib-dma-copy #:rdna-ib-dma-fill
    #:rdna-ib-num-instances #:rdna-ib-draw-index-auto #:rdna-ib-index-type #:rdna-ib-draw-index-2
    #:+gfx10-event-vs-partial-flush+ #:+gfx10-event-ps-partial-flush+ #:+gfx10-event-vgt-flush+
    #:+gfx10-event-flush-inv-cb-meta+ #:+gfx10-event-flush-inv-db-meta+
    #:+reg-spi-pgm-rsrc4-ps+ #:+reg-spi-pgm-rsrc3-ps+ #:+reg-spi-pgm-lo-ps+ #:+reg-spi-pgm-hi-ps+
    #:+reg-spi-pgm-rsrc1-ps+ #:+reg-spi-pgm-rsrc2-ps+ #:+reg-spi-user-data-ps-0+
    #:+reg-spi-req-ctrl-ps+ #:+reg-spi-user-accum-ps-0+
    #:+reg-spi-pgm-rsrc4-vs+ #:+reg-spi-pgm-rsrc3-vs+ #:+reg-spi-late-alloc-vs+
    #:+reg-spi-pgm-lo-vs+ #:+reg-spi-pgm-hi-vs+ #:+reg-spi-pgm-rsrc1-vs+ #:+reg-spi-pgm-rsrc2-vs+
    #:+reg-spi-user-data-vs-0+ #:+reg-spi-req-ctrl-vs+ #:+reg-spi-user-accum-vs-0+
    #:+reg-spi-pgm-lo-es+ #:+reg-spi-pgm-hi-es+ #:+reg-spi-pgm-rsrc1-gs+ #:+reg-spi-pgm-rsrc2-gs+
    #:+reg-spi-pgm-rsrc3-gs+ #:+reg-spi-pgm-rsrc4-gs+ #:+reg-spi-user-data-gs-0+ #:+reg-spi-user-data-gs-4+
    #:+reg-spi-gs-throttle-1+ #:+reg-spi-attr-ring-base+ #:+reg-spi-attr-ring-size+ #:+reg-vgt-gs-out-prim-gfx11+
    #:+reg-pa-sc-binner-cntl-2+ #:+reg-pa-sc-vrs-rate-cache+ #:+reg-pa-cl-point-x-rad+ #:+reg-vgt-hos-min-tess+
    #:+reg-vgt-primitive-type+ #:+reg-ge-min-vtx-indx+ #:+reg-ge-indx-offset+ #:+reg-ge-max-vtx-indx+
    #:+reg-vgt-instance-base+ #:+reg-ge-cntl+ #:+reg-ge-stereo-cntl+ #:+reg-ge-pc-alloc+
    #:+reg-ge-user-vgpr-en+ #:+reg-pa-su-line-stipple+
    #:+reg-db-render-control+ #:+reg-db-count-control+ #:+reg-db-depth-view+
    #:+reg-db-render-override+ #:+reg-db-render-override2+ #:+reg-db-htile-data-base+
    #:+reg-db-depth-size-xy+ #:+reg-db-depth-clear+ #:+reg-pa-sc-screen-scis-tl+ #:+reg-pa-sc-screen-scis-br+
    #:+reg-db-dfsm-control+ #:+reg-db-depth-info+ #:+reg-db-z-info+ #:+reg-db-stencil-info+
    #:+reg-db-z-read-base+ #:+reg-db-z-write-base+ #:+reg-db-z-read-base-hi+ #:+reg-db-rmi-l2-cache-ctl+
    #:+reg-pa-sc-window-offset+ #:+reg-pa-sc-window-scis-tl+ #:+reg-pa-sc-window-scis-br+
    #:+reg-pa-sc-cliprect-rule+ #:+reg-pa-sc-edgerule+ #:+reg-pa-su-hw-screen-off+
    #:+reg-cb-target-mask+ #:+reg-cb-shader-mask+ #:+reg-pa-sc-gen-scis-tl+ #:+reg-pa-sc-gen-scis-br+
    #:+reg-pa-sc-vport-scis-0-tl+ #:+reg-pa-sc-vport-scis-0-br+ #:+reg-pa-sc-vport-zmin-0+ #:+reg-pa-sc-vport-zmax-0+
    #:+reg-cb-rmi-gl2-cache-ctl+ #:+reg-cb-blend-red+ #:+reg-pa-cl-vport-xscale+
    #:+reg-spi-ps-input-cntl-0+ #:+reg-spi-vs-out-config+ #:+reg-spi-ps-input-ena+ #:+reg-spi-ps-input-addr+
    #:+reg-spi-interp-control-0+ #:+reg-spi-ps-in-control+ #:+reg-spi-baryc-cntl+ #:+reg-spi-tmpring-size+
    #:+reg-spi-shader-pos-fmt+ #:+reg-spi-shader-z-fmt+ #:+reg-spi-shader-col-fmt+
    #:+reg-sx-ps-downconv-ctl+ #:+reg-sx-ps-downconvert+ #:+reg-sx-blend-opt-epsilon+ #:+reg-sx-blend-opt-control+
    #:+reg-cb-blend0-control+ #:+reg-db-depth-control+ #:+reg-db-eqaa+ #:+reg-cb-color-control+
    #:+reg-db-shader-control+ #:+reg-pa-cl-clip-cntl+ #:+reg-pa-su-sc-mode-cntl+ #:+reg-pa-cl-vte-cntl+
    #:+reg-pa-cl-vs-out-cntl+ #:+reg-pa-su-prim-filter-ctl+ #:+reg-pa-su-small-prim-ctl+ #:+reg-pa-cl-ngg-cntl+
    #:+reg-pa-su-point-size+ #:+reg-pa-su-point-minmax+ #:+reg-pa-sc-mode-cntl-0+ #:+reg-pa-sc-mode-cntl-1+
    #:+reg-vgt-multi-prim-reset+ #:+reg-db-htile-surface+ #:+reg-vgt-shader-stages-en+ #:+reg-db-alpha-to-mask+
    #:+reg-pa-sc-centroid-prio-0+ #:+reg-pa-sc-aa-config+ #:+reg-pa-su-vtx-cntl+ #:+reg-pa-cl-gb-vert-clip+
    #:+reg-pa-sc-aa-locs-x0y0+ #:+reg-pa-sc-aa-locs-x1y0+ #:+reg-pa-sc-aa-locs-x0y1+ #:+reg-pa-sc-aa-locs-x1y1+
    #:+reg-pa-sc-aa-mask-0+ #:+reg-pa-sc-shader-control+ #:+reg-pa-sc-binner-cntl-0+ #:+reg-pa-sc-binner-cntl-1+
    #:+reg-pa-sc-ngg-mode-cntl+ #:+reg-vgt-vtx-reuse-cntl+
    #:+reg-cb-color0-base+ #:+reg-cb-color0-view+ #:+reg-cb-color0-info+ #:+reg-cb-color0-attrib+
    #:+reg-cb-color0-dcc-ctl+ #:+reg-cb-color0-dcc-base+ #:+reg-cb-color0-base-ext+
    #:+reg-cb-color0-cmask-ext+ #:+reg-cb-color0-fmask-ext+ #:+reg-cb-color0-dcc-ext+
    #:+reg-cb-color0-attrib2+ #:+reg-cb-color0-attrib3+
    #:+pm4-acquire-mem+ #:+gcr-gl0-gl1-inv+ #:+gcr-icache-inv+
    #:+gcr-gl2-wb+ #:+gcr-gl2-discard-inv+ #:+gcr-gl2-range+ #:+gcr-gl2-wb-inv+ #:+gcr-all-inv+
    #:+gfx9-rsrc1-base+ #:+gfx10-rsrc1-base+ #:+gfx12-rsrc1-base+ #:+rdna-rsrc1-base+
    #:+gfx9-dispatch-w64+ #:+gfx10-dispatch-w32+ #:+rdna-dispatch-init+
    ;; the wave executor (rdnaexec.lisp)
    #:+rdna-exec-running+ #:+rdna-exec-ended+ #:+rdna-exec-refused+ #:+rdna-exec-limit+ #:+rdna-exec-fault+
    #:*rdna-exec-faults* #:*rdna-exec-status* #:*rdna-exec-steps* #:*rdna-exec-bad-op*
    #:*rdna-exec-bad-src*
    #:rdna-exec-reset-mem #:rdna-exec-map-va
    #:rdna-exec-mem-read8 #:rdna-exec-mem-write8 #:rdna-exec-mem-read16 #:rdna-exec-mem-write16
    #:rdna-exec-mem-read32 #:rdna-exec-mem-write32 #:rdna-exec-mem-read64 #:rdna-exec-mem-write64
    #:rdna-exec-prog-put #:rdna-exec-set-nprog #:rdna-exec-init
    #:rdna-sgpr-get32 #:rdna-sgpr-set32 #:rdna-sgpr-get64 #:rdna-sgpr-set64
    #:rdna-vgpr-get32 #:rdna-vgpr-set32 #:rdna-vgpr-get64 #:rdna-vgpr-set64
    #:rdna-exec-mask #:rdna-vcc-mask #:rdna-set-exec-mask #:rdna-set-vcc-mask
    #:rdna-exec-step #:rdna-exec-run #:rdna-exec-dispatch-w32 #:rdna-exec-dispatch-w64))
