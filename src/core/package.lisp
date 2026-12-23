;;;; package.lisp - the CORE package: the shared vocabulary of every guest and host description.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :core
  (:use :cl)
  (:export
    ;; the abstract audio state (audio/audio.lisp), shared by the machines' sound and the audio hosts
    #:defaudenum #:aud-code #:*aud-enums* #:aud-enum-code #:aud-sat16 #:aud-q15 #:aud-f32-s16 #:aud-s16-s8 #:aud-s16-u8 #:aud-clock-sample
    #:aud-adpcm-pos #:aud-adpcm-neg #:aud-adpcm-predict #:*aud-gauss-spu* #:aud-gauss4 #:*aud-sinc* #:*aud-pan*
    #:aud-env-linear #:aud-env-exp #:aud-pan-gain #:aud-one-pole
    #:aud-biquad #:make-aud-biquad #:aud-biquad-step #:aud-bq-b0 #:aud-bq-b1 #:aud-bq-b2 #:aud-bq-a1 #:aud-bq-a2
    #:aud-delay #:make-aud-delay #:aud-dl-len #:aud-delay-step #:aud-echo-step
    #:aud-rv-refl #:aud-rv-apf-in #:aud-rv-apf-out #:aud-i3dl2 #:make-aud-i3dl2 #:aud-i3dl2-refused #:defaudbank
    #:aud-evq #:make-aud-evq #:aud-evq-n #:aud-evq-refused #:aud-ev-post #:aud-ev-due
    #:aud-rs #:make-aud-rs #:aud-rs-set #:aud-rs-in #:aud-rs-out #:aud-rs-interp #:aud-rs-hold-ticks #:aud-rs-feed
    #:aud-rs-tap
    ;; the FM voices (audio/audfm.lisp) and the sources (audio/audmix.lisp)
    #:aud-fm #:make-aud-fm #:aud-fm-reset #:aud-fm-write #:aud-fm-sample #:aud-fm-outs #:aud-fm-newm #:aud-fm-reg-slot
    #:aud-fm-key #:aud-fm-eg-rout #:aud-fm-chtype #:aud-fm-rhy #:aud-fm-wave #:aud-fm-exp #:*aud-fm-logsin* #:*aud-fm-exp*
    #:aud-src #:make-aud-src #:aud-src-set #:aud-src-rate #:aud-src-frame #:aud-src-push #:aud-src-take #:aud-src-n
    #:aud-src-made #:aud-src-under #:aud-src-over #:aud-src-rs
    ;; the wavetable voices (audio/audwt.lisp)
    #:+wt-voices+ #:+wt-mem+ #:+wt-frac+ #:+wt-on+ #:+wt-16bit+ #:+wt-loop+ #:+wt-bidi+ #:+wt-back+ #:+wt-irq+ #:+wt-unsigned+ #:+wt-env-off+ #:+wt-env-attack+ #:+wt-env-decay+ #:+wt-env-sustain+ #:+wt-env-release+
    #:+wtr-on+ #:+wtr-loop+ #:+wtr-bidi+ #:+wtr-back+ #:+wtr-irq+ #:+wt-log12+ #:+wt-linear+
    #:aud-wt #:make-aud-wt #:aud-wt-mem #:aud-wt-mask #:aud-wt-gf1-16 #:aud-wt-interp #:aud-wt-scale #:aud-wt-rate
    #:aud-wt-voices #:aud-wt-mode #:aud-wt-pos #:aud-wt-step #:aud-wt-start #:aud-wt-end #:aud-wt-vmode #:aud-wt-vol
    #:aud-wt-vstart #:aud-wt-vend #:aud-wt-vinc #:aud-wt-vperiod #:aud-wt-vcount #:aud-wt-gl #:aud-wt-gr
    #:aud-wt-lphase #:aud-wt-lrate #:aud-wt-lpitch #:aud-wt-lvol #:aud-wt-irq-wave #:aud-wt-irq-vol #:aud-wt-last
    #:aud-wt-env #:aud-wt-inst #:aud-wt-log-gain #:aud-wt-gain #:aud-wt-frame #:aud-wt-bend #:aud-wt-note-step #:aud-wt-key-on
    #:aud-wt-key-off #:aud-wt-notes-frame #:*aud-wt-cents*
    #:aud-wti #:make-aud-wti #:aud-wti-start #:aud-wti-lstart #:aud-wti-lend #:aud-wti-mode #:aud-wti-root
    #:aud-wti-fine #:aud-wti-rate #:aud-wti-attack #:aud-wti-decay #:aud-wti-sustain #:aud-wti-release
    ;; the abstract graphics state (gfx.lisp), shared by the RSX and Vulkan
    #:defgfxenum #:defgfxstate #:gfx-declare-combines #:*gfx-combines* #:gfx-combine-channel-form #:gfx #:make-gfx #:copy-gfx #:gs #:gfx-ref #:gfx-code #:gfx-draw #:gfx-flip
    #:raster-spans-edge-x16 #:raster-spans-edge-exact-p #:raster-spans-covers
    ;; a graphics API's calls described and planned (callplan.lisp)
    #:defcallapi #:defapicmd #:define-api-calls #:find-call-api #:find-call-cmd #:call-api #:call-cmd
    #:callapi-name #:callapi-cmds #:callapi-planned #:callcmd-name #:callcmd-c-name #:callcmd-fn #:callcmd-params
    #:callcmd-body #:call-op-command-p #:call-gfx-get #:call-state-plan #:call-op-plan
    #:defgpu #:defgfxop #:defgfxread #:find-gpu #:gpu-name #:gpu-state #:gpu-doc #:*gpus* #:*gfx-ops* #:gfx-op #:gop-name #:gop-fn
    #:gop-params #:gop-body #:gop-writes #:gop-doc #:gfx-type-width #:defgfxrewrite #:*gfx-rewrites*
    #:gfx-rewrite-topology #:gfx-rewrite-indexed #:gfx-rewrite-count #:gfx-rewrite-source
    #:gfx-draw-indirect #:gfx-clear #:gfx-clear-masked #:gfx-descriptor #:gfx-dispatch #:gfx-dispatch-indirect #:gfx-collect-writes #:*gfx-fields* #:*gfx-enums* #:gfx-enum-names #:gfx-enum-code
    #:gfx-find-field
    #:define-gfx-copy-fn #:gfx-copy-state #:gfx-finite-f32 #:gfx-clamp01 #:gfx-clamp-rect
    #:gfx-normalize-viewports #:gfx-viewport-y-up-flip-p #:gfx-tex-dims-valid-p #:gfx-clamp-scissor #:gfx-clamp-scissors #:gfx-init-overlay-gfx #:gfx-init-clear-gfx
    #:gfx-align-up-span #:gfx-vertex-buffer-bytes #:gfx-overlay-ndc-rect #:gfx-overlay-uv-rect
    #:gfx-index-bytes #:gfx-topology-direct-p #:gfx-tex-levels #:gfx-bl-level-bh #:gfx-bl-level-bd
    #:+gfx-fnv-offset+ #:+gfx-fnv-prime+ #:gfx-mix #:gfx-clamp-va-span
    #:gfx-depth-swizzle-component #:gfx-map-swizzle
    #:gfx-zero-table #:gfx-clear-table #:gfx-drop-matching #:gfx-ring-store
    #:gfx-clear-vb-slot #:gfx-clear-targets #:gfx-depth-state-info
    #:gfx-write-overlay-quad-cbv #:gfx-trim-rtv-count #:gfx-hash-graphics-pipeline
    #:gfx-align-up-u32 #:gfx-align-up-u64 #:gfx-pack4 #:gfx-surface-row-bytes
    #:gfx-texture-3d-p #:gfx-texture-cube-p #:gfx-texture-d2-array-p #:gfx-texture-cube-array-p
    #:gfx-cbuf-span-ok-p #:gfx-clamp-edge-p #:gfx-fit-rect #:gfx-put-4x32
    #:gfx-drain-retire-queue #:gfx-ring-alloc-slot #:define-gfx-pipeline-copy-fn
    #:gfx-alpha-test-code #:gfx-corner-share #:gfx-corner-edge #:gfx-pass-targets-key
    #:gfx-sync-draw-inputs #:gfx-detile-region-full-fits-p #:gfx-detile-region-band-fits-p
    #:gfx-detile-region-slice-fits-p
    ;; cost models (cost.lisp): one per host ISA, chosen at build time
    #:defcostmodel #:cost-entry #:make-cost-entry #:cost-entry-p #:cost-lat #:cost-rtp #:cost-uops
    #:cost-ports #:cost-src #:cost-model #:cost-model-p #:costm-name #:costm-isa #:costm-role #:costm-unit
    #:costm-doc #:costm-props #:*cost-models* #:*cost-cpu* #:*cost-gpu* #:*cost-gpu-device* #:find-cost-model
    #:cost-class-entry #:cost-model-classes #:cost-model-prop #:join-xfer-count #:expr-field-range
    #:cost-units #:cost-key-hash
    #:defcostkinds #:*cost-kinds* #:cost-kind-units #:defvkcost #:defapicall #:*api-call-fields* #:*api-calls* #:register-api-call #:api-call-props #:costm-commands #:cost-command-groups #:cost-fit-price #:cost-command-price
    #:*driver-bans* #:driver-banned #:driver-ban
    #:defdeparture #:*departures* #:*departure-driver* #:*departure-version* #:*departure-chip*
    #:departure-active-p #:find-departure #:apply-departures-to-tiles
    #:unmeasured-departures #:report-unmeasured-departures
    #:*cost-sem-kinds* #:cost-sem-kinds #:cost-sem-entry #:generic-cpu #:generic-gpu
    ;; per-port pressure, macro-fusion and pipeline-interleaving cost model (portcost.lisp)
    #:model-port-caps #:model-port-op #:macro-fuse-ops #:gate-sequence-cost
    #:port-bottleneck-cycles #:expand-pipeline-lanes #:pipeline-schedule-order
    #:pipeline-simulate #:pipeline-stall-cycles #:loop-port-work-cycles
    #:port-regplace-eval #:co-solve-port-regplace #:select-optimal-loop-plan
    #:cacheline-overread-safe-p #:tail-strategy-cost #:hot-section-placement
    #:hot-section-classify-body #:hot-section-loop-align
    #:*ctil-hot-fns* #:*ctil-cold-fns* #:*ctil-aligned-globals* #:*ctil-tls-globals* #:*ctil-host-vars*
    #:define-hot #:define-cold #:define-aligned #:define-tls #:define-host-var
    #:uarch-wide-effective-cycles #:uarch-prefetch-recognized-p #:uarch-prefetch-cost
    #:uarch-dram-params #:uarch-ns-to-cycles #:uarch-dram-refresh-prob
    #:uarch-dram-tail-cycles #:uarch-dram-channel-aliasing
    #:uarch-select-replica-plan #:uarch-hedged-read-worth-p
    #:dram-decorrelated-length #:dram-padded-stride #:dram-hedged-table-layout
    #:dram-rt-pad-stride #:define-dram-hedged-table
    ;; arch-neutral loop-idiom recognizer and portcost/uarch strategy selector (idiom.lisp)
    #:*idiom-strategies* #:idiom-recognize #:idiom-verify-soundness #:idiom-infer-caps
    #:idiom-cost-strategy #:idiom-select-strategy #:idiom-plan-loop
    ;; arch-neutral loop-nesting residency planner and compare-branch algebra (loopres.lisp)
    #:loopres-depth-weight #:loopres-add-sat #:loopres-cmp-branch-cond
    #:loopres-select-regs #:loopres-plan-alist
    ;; arch-neutral constant-table-to-bit-hack solver and perfect-hash synthesizer (consttab.lisp)
    #:consttab-model-profile #:consttab-eval-ir #:consttab-verify-ir
    #:consttab-cost-ir #:consttab-synthesize #:consttab-find-phash
    #:consttab-try-rewrite #:const-lut #:define-const-lut #:*consttab-strategies*
    ;; symbolic lane-permutation tracking, fusion and synthesis (lperm.lisp)
    #:lperm #:make-lperm #:lperm-p #:copy-lperm #:lp-lane-bits #:lp-lanes
    #:lperm-make #:lperm-lane-bits #:lperm-count #:lperm-vec-bits #:lperm-ref
    #:lperm-sources #:lperm-unary-p #:lperm-binary-p #:lperm-uses-zero-p
    #:lperm-uses-undef-p #:lperm-bijective-p #:lperm-remap-sources
    #:lperm-identity #:lperm-zero #:lperm-undef #:lperm-broadcast #:lperm-rotate
    #:lperm-reverse #:lperm-bswap #:lperm-unpack-lo #:lperm-unpack-hi
    #:lperm-zip #:lperm-unzip #:lperm-blend #:lperm-zero-mask
    #:lperm-aes-shift-rows #:lperm-transpose #:lperm-block-perm
    #:lperm-refine #:lperm-coarsen #:lperm-equal-p #:lperm-satisfies-p
    #:lperm-identity-p #:lperm-zero-p #:lperm-compose #:lperm-inverse
    #:lperm-simplify-chain #:lperm-in-block-p #:lperm-block-aligned-p
    #:lperm-block-sources #:lperm-factor-block
    #:lperm-op-commutation-info #:lperm-commutes-with-op-p
    #:lperm-track-pipeline #:lperm-pipeline-verify
    #:lperm-make-profile #:lperm-profile-narrow-128 #:lperm-profile-split-256
    #:lperm-profile-wide-512 #:lperm-sequence-cost #:lperm-eval-plan
    #:lperm-synthesize #:lperm-from-ir-node #:lperm-to-ir #:simplify-shuffle-ir
    #:copy-gfx-field #:gff-group #:gff-name #:gff-slot #:gff-type #:gff-index #:gff-count #:gff-binding #:gff-event #:gff-part #:gff-default #:gfx-field #:gfx-field-p #:gfx-lisp-type #:gfx-slot-spec #:gfx-sym #:make-gfx-field
    #:gfx-same #:gfx-place-get #:gfx-changes-at #:gfx-deps #:gfx-bit-fields #:gfx-solve-monotone #:gfx-solve-word
    #:u1 #:u2 #:u3 #:u4 #:u5 #:u6 #:u7 #:u8 #:u16 #:u24 #:u32 #:u64 #:u128 #:s8 #:s16 #:s32 #:s64 #:f32 #:f64 #:v128 #:v256 #:v512
    #:*ctil-entries* #:*ctil-engines* #:*ctil-hosts* #:*ctil-state* #:*ctil-state-except* #:*ctil-state-run* #:define-run-variables #:*guest-memory* #:*isas* #:add-overflow #:b2i #:bit-at
    #:*identities* #:defidentity #:identity-rewrite #:identity-cover-rewrites
    #:*identity-rewrite-hooks* #:register-identity-rewrite-hook
    #:dioph-try-rewrite #:lperm-try-fuse #:core-cas-simplify
    ;; arch-neutral decision-tree compiler & register-flow AST classifier (dtree.lisp)
    #:dtree-pack-cbuf #:dtree-pack-affine #:dtree-pack-bound
    #:dtree-flow-tag #:dtree-flow-ra #:dtree-flow-bank #:dtree-flow-base #:dtree-flow-cshift
    #:dtree-flow-sh #:dtree-flow-add #:dtree-flow-bound
    #:dtree-flatten-and #:dtree-compile #:dtree-static-expr-p #:dtree-reg-flow-form
    #:bit-field #:bits-f32 #:bits-f64 #:bswap #:carry-out #:clz #:copy-insn-info #:copy-isa-info
    #:cpu #:ctz #:decode-tree #:build-setting #:defhost #:defos-call #:host-buf-addr
    #:host-peek8 #:host-peek16 #:host-peek32 #:host-peek64
    #:host-poke8 #:host-poke16 #:host-poke32 #:host-poke64
    #:host-atomic-load32 #:host-atomic-store32 #:host-os-errno
    #:host-guest-to-host-byte #:host-host-to-guest-byte
    #:define-decoder #:define-engine-entry #:defstore #:define-entry #:define-executor #:define-index-executor #:define-state #:define-state-mirror #:definsn #:defsemantics #:defun-in-place #:fields-encoding #:insn-field-byte
    #:defisa #:f32-round-half-up #:f32-bits #:f64-bits #:find-insn #:find-isa #:guest-page #:host-mem-read128
    #:host-mem-read16 #:host-mem-read32 #:host-mem-read64 #:host-mem-read8 #:host-mem-write128
    #:host-mem-hash #:host-mem-zero #:host-mem-move #:host-mem-write16 #:host-mem-write32 #:host-mem-write64 #:host-mem-write8 #:host-newline
    #:*guest-wide-memory* #:*wmem-layout* #:guest-wide-page #:wmem-read #:wmem-write #:smem-read #:smem-write #:host-wmem-reserve
    #:+mem-wide-bits+ #:mem-wide-p
    #:host-wmem-read8 #:host-wmem-read16 #:host-wmem-read32 #:host-wmem-read64 #:host-wmem-read128
    #:host-wmem-write8 #:host-wmem-write16 #:host-wmem-write32 #:host-wmem-write64 #:host-wmem-write128
    #:host-mem-cas32 #:host-mem-cas64 #:host-wmem-cas8 #:host-wmem-cas16 #:host-wmem-cas32 #:host-wmem-cas64
    #:host-wmem-cas128 #:mem-cas #:wmem-cas #:wmem-cas128 #:cas-mem #:cas-mem128
    #:order-mask #:order-cover #:order-accesses #:insn-ordering #:*guests-at-once* #:host-barrier
    #:insn-atomic #:atomic-order-fields #:isa-atomic-insns #:choose-atomic-insn #:atomic-strategy
    #:host-wmem-rmw8 #:host-wmem-rmw16 #:host-wmem-rmw32 #:host-wmem-rmw64 #:host-wmem-cmpxchg128 #:rmw-mem #:rmw-op
    #:host-line-lock #:host-line-unlock #:line-locked #:line-stored
    ;; page tables (pt.lisp)
    #:defptentry #:defptfmt #:defpt #:pt-build-form #:pt-translate #:pt-read #:pt-write #:pt-span #:pt-entry
    #:pt-field #:pt-map #:pt-unmap #:pt-protect #:pt-reset #:pt-invalidate #:pt-layout #:pt-set-layout
    #:pt-full-count #:pt-form #:+pt-read+ #:+pt-write+ #:+pt-exec+ #:+pt-user+ #:+pt-not-present+ #:+pt-denied+
    #:+pt-reserved+ #:+pt-size+
    ;; worker processes for a long search at build time (worker.lisp)
    #:worker-map #:with-run-errors #:worker-count #:*workers* #:*worker-counts*
    #:*effort-limit* #:*effort-used* #:*effort-base* #:effort-spent #:effort-check #:with-effort
    ;; independent loops: lanes and workers at run time (par.lisp)
    #:independent #:par-worker #:+par-workers-max+
    #:host-write-dec #:host-write-hex #:host-write-string #:host-write-udec #:host-write-char #:host-write-buf #:host-fresh-line #:text-hosts #:text-put-int #:insn #:insn-asm #:insn-body
    #:insn-doc #:insn-encoding #:insn-fields #:insn-fn #:insn-fn-name #:insn-index #:insn-info
    #:insn-info-p #:insn-isa #:insn-mask #:insn-match #:insn-name #:insn-operands #:insn-props #:isa-doc
    #:isa-definer #:isa-encode #:isa-encode-units #:isa-encoder
    #:isa-endian #:isa-fields-of #:isa-listing #:isa-info #:isa-info-p #:isa-insn-list #:isa-insns #:isa-name
    #:isa-state #:isa-width #:isa-word #:isa-word-bits #:isa-word-put #:isa-word-set #:isa-word-units #:isa-field-parts #:lane #:lowest-run #:make-insn-info #:make-isa-info #:mem-read
    #:mem-write #:define-code-watch #:*code-watches* #:ones #:parse-encoding #:popcnt #:register-insn #:rotl
    #:rotr #:saturate #:set-lane #:sext #:vlanes #:vmap #:vsplat #:wrap
    #:*host-tsc-value* #:host-tsc #:host-tsc-scale #:host-tsc-offset
    ;; texel formats, layouts and their derived matches (texfmt.lisp)
    #:deftexfmt #:texfmt-code #:texfmt #:texfmt-p #:make-texfmt #:tf-name #:tf-code #:tf-words #:tf-codec
    #:tf-block #:tf-channels #:tf-usage #:tf-host #:tf-props #:*texfmts* #:texfmt-register #:texfmt-find
    #:texfmt-fields #:texfmt-field #:texfmt-block-bytes #:texfmt-used-fields #:texfmt-plan #:texfmt-select
    #:texfmt-prefix-p #:texfmt-bridge-pairs #:define-texfmt-bridge #:define-texfmt-num-kind-fn #:define-texfmt-bytes-fn
    #:texfmt-cost #:texfmt-swizzle #:texfmt-repack-form #:texfmt-widen #:texfmt-pack-rgb565 #:texfmt-pack-555-to-565
    #:texfmt-pack-rgba5551 #:texfmt-pack-abgr1555 #:texfmt-rgb565-to-rgba5551 #:texfmt-rgb565-to-abgr1555
    #:texfmt-pack-rgb888 #:texfmt-555-to-rgb24 #:texfmt-f16-f32-bits
    #:texfmt-rgba5551-to-rgba8 #:texfmt-rgba5551-to-rgba8-x2 #:texfmt-rgb565-to-rgba8 #:texfmt-rgb565-to-rgba8-x2
    #:texfmt-rgb565-to-rgba5551-x4 #:texfmt-bgra8-to-rgba8-x2 #:texfmt-argb8-be-to-rgba8-x2
    #:texfmt-convert-rgba5551-rgba8 #:texfmt-convert-rgb565-rgba8 #:texfmt-convert-bgra8-rgba8
    #:texfmt-convert-argb8-be-rgba8 #:texfmt-convert-rgb565-rgba5551 #:texfmt-deswizzle-morton-2d
    #:texfmt-f24-f32-bits #:texfmt-f32-unorm #:texfmt-uf-f32-bits #:texfmt-f32-uf #:texfmt-load-form #:texfmt-store-form #:texfmt-store-kind-form #:define-texfmt-texel
    #:defcodec-const #:defcodec-table #:defcodec-fn #:*codec-consts* #:*codec-tables* #:*codec-fns*
    #:bc1-texel #:bc2-texel #:bc2-texel-words #:bc3-texel #:bc3-texel-words #:bc1-decode-block #:bc2-decode-block #:bc3-decode-block #:bc4-unorm-texel #:bc4-snorm-texel #:bc5-unorm-texel #:bc5-snorm-texel #:bc6h-uf16-texel #:bc6h-sf16-texel #:bc6h-texel-words #:*bc6-px* #:bc7-texel #:e5b9g9r9-texel #:e5b9g9r9-texel-words #:astc-texel #:+astc-error-rgba+ #:etc2-rgb-texel #:etc2-rgb-a1-texel #:etc2-rgba-texel #:eac-r11-unorm-texel #:eac-r11-snorm-texel #:eac-rg11-unorm-texel #:eac-rg11-snorm-texel #:*texfmt-codec-decodes* #:texfmt-codec-decode #:texfmt-decode-texfmt #:texfmt-texel #:texfmt-texel-p #:texfmt-texel-bytes #:texfmt-morton-2d #:texfmt-morton-3d #:texfmt-gs-addr32 #:texfmt-gs-addr16 #:texfmt-gs-addr8 #:texfmt-gs-addr4 #:texfmt-field-bits #:texfmt-fits
    #:*texfmt-guest-code*
    ;; the programmable pipeline (shade.lisp): values, interfaces, the shading machine
    #:fmap #:deflane #:*shade-lanes* #:defvec #:*shade-vecs* #:vec4 #:vec4-bits #:vec4-splat #:vec4-ref #:vec4-float #:vec4-swizzle #:vec4-merge #:vec4-dot #:fsat
    #:fmax2 #:fmin2 #:fclamp #:fconst #:fexp2 #:fexp #:flog2 #:fsin #:fcos #:fpow #:fapprox
    #:grv-fapprox-exact-ok-p #:grv-fapprox-exact-form #:grv-flush-fapprox-form #:grv-exact-expand-fill
    #:f32-floor #:f32-fract #:f32-sign #:shade-cond-mask #:shade-cond-lane #:shade-write-merge #:f16-bits #:bits16-f32
    #:shade-iface #:make-shade-iface #:shade-iface-reset #:shade-iface-copy #:shade-iface-input #:shade-iface-output
    #:shade-slots #:shade-samplers #:+shade-sample-project+ #:+shade-sample-shadow+ #:+shade-sample-array+ #:+shade-sample-texels+
    #:shade #:make-shade #:shade-reset #:shade-sample #:shade-tex-sample #:shade-tex-fetch #:shade-tex-gather
    #:shade-tex-query #:shade-tex-grad #:shade-tex-lod #:shade-derivative #:shade-temps #:shade-consts
    #:*shade-lane* #:*shade-warp-lanes* #:*shade-warp-vals* #:shade-quad-swap #:shade-quad-bcast
    #:shade-stack #:shade-pack-unorm8 #:shade-pack-snorm8 #:shade-pack-unorm16 #:shade-pack-half
    #:shade-unpack-unorm8 #:shade-unpack-snorm8 #:shade-unpack-unorm16 #:shade-unpack-half
    #:shade-srgb-encode #:shade-srgb-decode
    #:shade-temp #:shade-set-temp #:shade-in #:shade-set-in #:shade-out #:shade-set-out
    #:shade-const #:shade-set-const #:shade-cc #:shade-set-cc #:shade-addr #:shade-set-addr
    ;; the ISA in scope (isa.lisp) and register files (regs.lisp): docs/norm.md, topic 1
    #:with-isa #:%isa #:*isa-context* #:isa-in-scope #:isa-key #:static-value
    #:defregs #:reg #:reg0 #:set-reg #:set-registers #:set-reg-ext #:find-regs #:regs-file #:regs-files #:regs-names #:regs-codes-p
    #:regfile #:regfile-p #:rf-name #:rf-count #:rf-width #:rf-storage #:rf-zero #:rf-zero-reads
    #:rf-slot #:rf-role #:rf-scratch #:rf-names #:rf-fields #:rf-codes #:rf-uniform #:rf-doc
    #:rf-alias #:rf-join #:rf-memory #:rf-order #:rf-below #:regs-limit #:rf-view-p #:regs-views #:rf-storage-bits
    #:regs-units #:regs-unit #:regs-slots #:regs-family #:regs-lanes #:rf-unit-bits #:defreach #:regs-reach #:regs-reached
    ;; flags as registers (regs.lisp): docs/norm.md, topic 2
    #:reg-field #:set-reg-field #:set-reg-fields #:rf-field
    ;; exceptions and traps (exc.lisp): docs/norm.md, topic 3
    #:raise #:defexceptions #:find-exceptions #:exception-kinds #:exception-code #:*exception-kinds*
    ;; control flow and delay slots (flow.lisp): docs/norm.md, topic 4
    #:defstack #:find-stack #:push-token #:pop-token
    #:defcontrol #:find-control #:defpredicate #:find-predicate #:defspecifiers #:find-specifier #:find-mode-field #:insn-pc #:branch-to #:pc-rel #:link-address #:nullify #:branch-now
    #:set-reg-load #:end-block #:step-begin #:step-end
    ;; lanes (vec.lisp): docs/norm.md, topic 5; LSB-0 canonical, big-endian a view
    #:lane-le #:set-lane-le #:vlanes-le #:lane-be #:set-lane-be #:vlanes-be #:lanes-at-once #:lanes-one-by-one #:gather-bits #:vext #:vext-form #:lane-sub-kind
    #:lane-kind #:lane-kind-width #:lane-plan-v128 #:*v128-plan-memo* #:*lane-constant* #:cheapest-tile #:vec-wide-plan
    #:iota-p #:lane-as-field #:narrowing-vlanes-vmap
    #:field-of #:field-low-zeros #:field-merge
    #:sat-single-top-rewrite #:sat-flags-differ-form #:sat-value-alts #:sat-flag-alts #:mulh-double-alts
    ;; the AES tables and transformations of [FIPS197] (crypto/aes.lisp)
    #:aes-gf-mul #:aes-sbox-entry #:aes-shift-index #:*aes-sbox* #:*aes-inv-sbox*
    #:*aes-mul2* #:*aes-mul3* #:*aes-mul9* #:*aes-mul11* #:*aes-mul13* #:*aes-mul14*
    #:aes-shift-byte #:aes-mix-byte #:aes-shift-rows #:aes-inv-shift-rows #:aes-sub-bytes #:aes-inv-sub-bytes
    #:aes-mix-columns #:aes-inv-mix-columns #:aes-sub-word #:aes-rot-word
    ;; carryless multiply and reflected CRC-32 (crypto/crc.lisp, crypto/crcplan.lisp)
    #:clmul #:crc32-le #:crc32-bitrev #:crc32-poly-mod #:crc32-fold-const
    #:crc32-barrett-mu #:crc32-reflected-poly33 #:crc32-fold-table #:crc32-slice8-table
    #:crc-tiles #:crc-plan #:ghash-plan
    #:aes-gcm-plan #:aes-gcm-stitched-kernel
    ;; undefined values and a model's choices (undef.lisp): docs/norm.md, topic 6
    #:undefined #:undefined-behavior #:model-choice #:unsourced #:no-core-body #:*undefined*
    ;; why a searched instruction is refused, and what a kept plan's proof trusts (refusal.lisp)
    #:refusal-reason #:static-sides-proved #:proof-trusts #:trust-note #:note-trusts #:trust-summary #:say-trusts #:plan-verdict
    ;; arithmetic helpers moved from the ISAs (bits.lisp): docs/norm.md, topic 7
    #:borrow-out #:sub-overflow #:even-parity #:sats #:satu #:sats-p #:satu-p #:as-int
    #:avgr #:absdiff #:cls #:bitrev #:mulh #:lut3 #:lut3-bits #:lut3-expression
    #:tree-unfolds-past-p #:mentions-name-p #:bool-expr-p
    #:bitgather-flatten-logior #:bitgather-source #:bitgather-term #:bitgather-match
    #:make-hcons #:hcons-key #:hcons-record #:hcons-clear
    #:lognot-expr-p #:commute-pair-needed-p #:narrow-wrap-form #:low-bits-only-p #:wrap-mask-redundant-p #:wrap-as-mask-p
    #:unwrap-wide-target #:funnel-shift-forms #:crc32-le-forms
    ;; memory and byte order (mem.lisp): docs/norm.md, topic 8
    #:*mem-layout* #:defmem #:find-mem #:mem #:set-mem #:ea #:mem-order
    #:host-ea #:host-ea-r4o28 #:host-mem-alias #:host-map-kind #:defmem-host-map
    ;; a machine's memory map under an ISA's accesses (bus.lisp)
    #:defbus #:defbusmap #:defbus-fault-host #:bus-mmio-mechanism
    #:host-fmem-share #:host-fmem-display #:host-fmem-alias #:host-fmem-unalias #:host-wmem-alias #:host-wmem-unalias #:host-wmem-zero #:host-mem-guard
    #:host-wmem-copy-from-flat #:host-wmem-copy-to-flat
    ;; CPU models (model.lisp): docs/norm.md, topic 9
    #:defmodel #:with-model #:model-case #:feature-case #:model-value #:model-has
    #:build-case #:build-has #:build-value
    ;; branch odds, core :branch facts and branch cost (branch.lisp)
    #:branch-odds #:branch-invert-odds #:insn-branch-hint #:isa-branch-hint-insns
    #:model-branch-info #:branch-surprise-chance #:branch-cost #:choose-branch-form
    ;; calling conventions as data (abi.lisp)
    #:deftls #:tls-fact #:tls-slot-index #:tls-slot-offset #:tls-slot-count #:tls-slot-bytes
    #:defabi #:defabi-isa #:abi #:abi-c-model #:abi-object-model #:abi-om #:define-rtti #:rtti-name-hash #:abi-reg-number #:abi-reg-dwarf #:abi-args #:abi-results #:abi-reserved
    #:abi-frame #:abi-arg-numbers #:abi-result-numbers #:abi-callee-saved-numbers #:abi-frame-layout #:abi-call-frame-layout #:abi-reserved-number
    #:abi-fixed-regs #:abi-callee-saved-slots #:abi-of-build #:abi-hosts #:abi-isa-names #:abi-of-host #:abi-number #:abi-dwarf
    ;; ABI relocation facts and DEFINSN-derived patching (reloc.lisp)
    #:defabi-relocs #:abi-relocs #:abi-reloc #:abi-reloc-elf #:abi-live-patchable-p
    #:reloc-resolve #:reloc-reach #:reloc-patch-word-form #:reloc-dispatch-form
    ;; parallel-move solver and two-ABI call/thunk bridge (pmove.lisp)
    #:plan-parallel-move #:abi-float-reg-number #:plan-thunk-frame
    #:host-model #:host-dynamic-p #:host-model-case #:host-model-of
    ;; the host locks and the sections that run without one (lock.lisp)
    #:deflock #:weak-section #:strongly #:weak-globals #:lock-free-hosts
    ;; calls once for each page (host.lisp, docs/ctil.md) and declarative host settings (host.lisp, model.lisp)
    #:define-paged #:storeless-hosts
    #:*host-settings* #:define-host-setting #:register-host-setting #:host-setting-active-p #:active-host-settings
    #:host-setting-option
    ;; the command line and the settings it gives, every binary's (setting.lisp)
    #:host-arg-byte #:host-arg-setting #:host-setting-given #:host-setting-fresh-dir #:host-setting-byte
    #:host-setting-set #:host-console-error #:host-exit-status #:*own-command-line* #:settings-parse-form
    #:*ref-host-args* #:*ref-host-settings* #:*ref-exit-status* #:*ref-console-error*
    ;; the waits (wait.lisp)
    #:defwait #:wait-until #:wait-for #:wait-plan #:wait-price #:host-wait-late #:host-wait-run
    #:wait-way-sleep #:wait-way-spin-pause #:wait-way-spin-mwaitx #:wait-way-sleep-pause #:wait-way-sleep-mwaitx
    #:find-model #:isa-model #:model-prop #:model-features #:model-has-all #:family-models #:*models*
    #:define-model-family #:with-family-models #:model-isa-of
    ;; the IEEE 754 primitives on bit patterns (float.lisp, docs/float.md)
    #:fadd #:fsub #:fmul #:fdiv #:fsqrt #:ffma #:ffma-scale #:frem #:fround-int #:fmin #:fmax #:fminnum #:fmaxnum
    #:fcvt #:fcvt-to-int #:fcvt-x32-form #:int-to-f #:feq #:flt #:fle #:funord #:fcmp-signals #:fneg #:fabs #:fcopysign
    #:fnan-p #:fsnan-p #:finf-p #:fzero-p #:fsubnormal-p #:fsign #:fquiet #:fdefault-nan #:fflags
    #:fdaz #:fftz #:+fflag-invalid+ #:+fflag-divzero+ #:+fflag-overflow+ #:+fflag-underflow+
    #:+fflag-inexact+ #:*float-formats* #:*rounding-modes* #:float-format
    #:float-sign-bit #:float-desc #:fround-parts #:fsig #:funit-exp #:fcanon #:finfinity
    #:ieee-float-body #:ieee-float-bits-alt #:ieee-ordered-select-p #:ieee-minmax-alternatives
    #:ieee-cvt-alternatives
    ;; algebraic polynomial, Diophantine interpolation, and IEEE 754 float bit-hack solver (dioph.lisp)
    #:dioph-poly-zero #:dioph-poly-zero-p #:dioph-poly-const #:dioph-poly-const-p #:dioph-poly-var #:dioph-poly-vars #:dioph-poly-var-degrees
    #:dioph-poly-add #:dioph-poly-sub #:dioph-poly-neg #:dioph-poly-scale #:dioph-poly-mul #:dioph-poly-pow #:dioph-poly-eval
    #:dioph-poly-from-expr #:dioph-poly-to-expr #:dioph-poly-simplify #:dioph-poly-mod2w-vanishes-p #:dioph-poly-equiv-p
    #:dioph-eval-expr #:dioph-domain-equiv-p #:dioph-synth-div #:dioph-synth-affine
    #:dioph-synth-interp #:dioph-synth-mersenne-div #:dioph-codec-table
    #:ieee-fmt-params #:ieee-pow2-bits #:ieee-bits-pow2-exp
    #:ieee-exp-biased-form #:ieee-exp-unbiased-form #:ieee-mantissa-form
    #:ieee-ldexp-safe-p #:ieee-ldexp-bithack
    #:ieee-magic-signed-const #:ieee-magic-unsigned-const
    #:ieee-magic-round-to-int-bithack #:ieee-magic-uint-to-float-bithack
    #:ieee-unorm-bithack #:ieee-order-key-form
    #:*float-bithack-identities* #:deffloat-bithack
    #:float-bithack-expand-node #:float-bithack-rewrite #:float-bithack-simplify
    #:float-bithack-cover-rewrites
    #:dioph-simplify #:dioph-equiv-p
    #:dioph-match-div-ir #:dioph-float-bithack-alternatives
    ;; float modes: where an ISA leaves IEEE 754, as data (fmode.lisp)
    #:deffloat-mode #:float-mode #:float-mode-key #:float-mode-default-nan #:*float-modes*
    ;; DEC's floating formats F, D, G, H (decflt.lisp, docs/float.md)
    #:*dec-float-formats* #:dec-canon #:dec-sign #:dec-exp #:dec-frac #:dec-zero-p #:dec-reserved-p
    #:dec-sig #:dec-uexp #:dec-pack #:dec-negate #:dec-mag #:dec-key #:dec-result #:with-dec-arith
    #:with-dec-convert #:dec-round-sig #:dec-round-shift #:dec-shr-sticky #:dec-mul-shr #:dec-mul-floor #:dec-div-shl
    #:dec-bits #:dec-we #:dec-wf #:dec-bias #:dec-precision #:dec-emax
    #:+dec-ok+ #:+dec-overflow+ #:+dec-underflow+
    ;; the elementary functions on :ext144 (fwide.lisp, docs/float.md)
    #:wide #:wadd #:wsub #:wmul #:wdiv #:wsqrt #:wide-odd #:wide-const #:wide-ratio #:+wide-pi+ #:+wide-ln2+
    #:+wide-one+ #:wide-tail #:wide-lead-exp #:wide-scale #:wide-sin #:wide-cos #:wide-tan #:wide-cot
    #:wide-atan2 #:wide-exp2m1 #:wide-log2 #:wide-log2p1
    ;; a kernel driver's ioctl argument structs and request numbers (kmd.lisp)
    #:defkmd-struct #:*kmd-structs* #:kmd-struct #:kmd-field #:kmd-layout #:kmd-type-size #:kmd-type-align #:kmd-ioc
    #:kmd-sizeof #:kmd-off
    ;; a device node's driver: the unix resolute's primitives, the reference kernel's block (kmd.lisp)
    #:host-dev-open #:host-dev-close #:host-dev-ioctl #:host-dev-arg-clear #:host-dev-arg-set32 #:host-dev-arg-set64
    #:host-dev-arg-get32 #:host-dev-arg-get64 #:host-dev-arg-addr #:host-dev-arg-is #:host-dev-map #:host-dev-unmap
    #:host-dev-map-write32 #:host-dev-map-read32 #:host-dev-map-addr #:host-dev-map-to-guest
    #:host-dev-guest-addr #:host-dev-fence-wait #:host-dev-fence-merge #:host-dev-fd-size
    #:host-dev-now-ns #:host-dev-errno #:host-dev-say-errno
    #:*dev-arg* #:*dev-errno* #:*dev-maps* #:*dev-now-ns* #:+dev-arg-base+ #:+dev-guest-base+ #:dev-ref-get #:dev-ref-set #:dev-ref-map-bytes
    #:dev-ref-open #:dev-ref-ioctl #:dev-ref-map #:dev-ref-fence-merge #:dev-ref-fd-size
    ;; host facts for code that writes machine code (native.lisp)
    #:slot-offset #:entry-address
    ;; hooking shared by the HLE platforms: prototypes, formal types, ABIs (hook.lisp)
    #:*hook-families* #:*hook-structs* #:*hook-decls* #:*hook-bodies* #:*hook-types* #:*hook-effects* #:*hook-vias* #:hook-check-via #:*hook-installs* #:hook-check-install #:hook-check-at #:hook-check-vtable #:hook-vtable-decls #:hook-check-outcomes #:hook-syscalls #:hook-syscall-bind #:hook-syscall-entries #:hook-abi-gprs
    #:hook-type-p #:hook-int-bits #:hook-signed-p #:hook-float-p #:hook-wide-p #:hook-lisp-type #:hook-narrow
    #:hook-split #:hook-check-proto #:hook-declare #:hook-decls-of #:hook-struct-fields #:hook-subst-fields
    #:hook-layout #:hook-ret-place #:hook-clobbers #:hook-abi-caller-saved #:hook-clobbers-given #:hook-u64-arg
    #:hook-declare-syscall #:hook-swi-arg-form #:define-swi-hook-macro #:define-swi-dispatch
    ;; signature matching: code patterns found by one built tree (sigmatch.lisp)
    #:sigmatch-hex #:sigmatch-tree #:sigmatch-forms #:defsigmatch
    ;; declared call effects and side-effect metadata (call.lisp)
    #:defcall #:*calls* #:find-call #:all-calls #:all-call-names #:call-info #:call-info-p
    #:call-name #:call-c-name #:call-state-var #:call-state-type #:call-params #:call-param-bits
    #:call-result #:call-result-bits #:call-memory #:call-channels #:call-blocking
    #:call-registers #:call-flags #:call-end-block-p #:call-doc
    #:call-reads-memory-p #:call-writes-memory-p #:call-space-hook-p
    #:call-stalls-p #:call-halts-p #:call-yields-p #:call-blocks-p #:call-blocking-slots
    #:call-exit-mask #:call-running-test #:call-reads-slots #:call-writes-slots
    #:call-reads-regs #:call-writes-regs #:call-reads-flags #:call-writes-flags
    #:call-side-effects-summary
    ;; generic analyses a selection calls, its own analysis of a value given as functions (analysis.lisp)
    #:file-value-width #:narrow-registers #:writes-keep-widths-p #:state-int-fields #:state-array-element-bits
    #:state-read-width #:declared-call-width #:remainder-divisor #:quotient-remainder-width #:zero-test-facts #:width-by-arms
    #:alpha-norm-gensyms #:subst-call-head #:pair-32-64-results #:seed-fold-rf-call
    #:view-chain #:view-maps-p #:flatten-symbols #:tuples-of #:lane-leaf-p #:truth-table-form
    #:range-facts-bounds #:merge-range-bounds #:filter-new-range-facts #:test-ranges #:bounded-counts #:decide-comparison-from-bounds
    ;; zero copy as a solver strategy: a backend's buffer facts, the plan's branch, the run's class (bufplan.lisp)
    #:define-buffer-host #:define-buffer #:define-buffer-flow #:define-buffer-copy #:define-buffer-pass
    #:bufplan-case #:bufplan-copy-case #:bufplan-runs-case #:bufplan-read-case #:bufplan-memory-case #:bufplan-set-class
    #:bufplan-count #:bufplan-sample #:bufplan-counter-report #:bufplan-counters-reset
    #:bufplan-unread-buffers #:bufplan-table #:bufplan-copy-table #:bufplan-reads-table
    #:bufplan-copy-obliged #:bufplan-buffer-obliged #:bufplan-imported
    #:bufplan-memory-align #:bufplan-memory-limit
    #:bufplan-barrier #:bufplan-barrier-table #:bufplan-invalidates #:bufplan-always-valid #:bufplan-residency-table
    #:bufplan-ring-case #:bufplan-ring-size #:bufplan-ring-fences #:bufplan-ring-table
    #:bufplan-dram-layout-advice #:bufplan-dram-padded-stride
    ;; declarative, cost-driven heterogeneous CPU/GPU DAG placement & barrier planner (passplan.lisp)
    #:define-pass-host #:*passplan-hosts* #:passplan-host #:passplan-hosts #:passplan-host-from-slots
    #:pass-access #:make-pass-access #:pass-access-p
    #:pa-res #:pa-mode #:pa-domain #:pa-full-overwrite #:pa-offset #:pa-size
    #:pass-op #:make-pass-op #:pass-op-p
    #:po-id #:po-kind #:po-accesses #:po-target-group #:po-programmable-blend #:po-label
    #:po-items #:po-bytes #:po-residency #:po-domain-hint
    #:pass-edge #:make-pass-edge #:pass-edge-p
    #:pe-from #:pe-to #:pe-kind #:pe-res #:pe-prod-domain #:pe-cons-domain
    #:gfx->pass-op #:gfx-state->pass-op
    #:passplan-dag #:passplan-barrier-cover #:passplan-transfer-cost #:passplan-place-dag
    #:passplan-solve #:passplan-verify #:passplan-report
    #:passplan-fold-clear-p #:passplan-defer-clear-p #:passplan-disjoint-tiles-parallel-p #:passplan-barrier-bits
    #:passplan-domain-index #:passplan-mem-index #:passplan-op-code #:define-passplan-rt-table
    ;; static-subset Data-Oriented runtime heterogeneous DAG evaluator (lowerable to C99 by ctil)
    #:+pp-rt-max-domains+ #:+pp-rt-max-mems+ #:+pp-rt-max-op-kinds+ #:+pp-rt-max-ops+ #:+pp-rt-max-edges+
    #:+pp-op-draw+ #:+pp-op-draw-indirect+ #:+pp-op-clear+ #:+pp-op-clear-masked+
    #:+pp-op-dispatch+ #:+pp-op-dispatch-indirect+ #:+pp-op-copy+ #:+pp-op-fill+
    #:+pp-op-resolve+ #:+pp-op-write-back+ #:+pp-op-flip+
    #:+pp-op-shade-vp+ #:+pp-op-shade-fp+ #:+pp-flag-fused-launch+
    #:pp-rt-table #:make-pp-rt-table #:pprt-ndomains #:pprt-nmems #:pprt-dom-avail
    #:pprt-dom-mem #:pprt-dom-cap #:pprt-dom-min-bytes #:pprt-dom-op-mask #:pprt-dom-launch #:pprt-dom-per-item
    #:pprt-xfer-launch #:pprt-xfer-per-kib #:pprt-xfer-bmask #:pprt-dom-item-lat
    #:+pp-rt-max-segs+ #:pp-rt-env #:make-pp-rt-env #:ppe-nseg #:ppe-from #:ppe-dom
    #:pp-rt-sat-add #:pp-rt-sat-mul #:pp-rt-exec-cost #:pp-rt-xfer-item-cost #:pp-rt-items-legal-p
    #:pp-rt-items-cost #:pp-rt-pick-items #:pp-rt-envelope #:pp-rt-least-cost #:pp-rt-items-within
    #:passplan-items-check #:passplan-prices-within #:passplan-loop-items #:passplan-loop-count #:passplan-count-name
    #:pp-rt-dag #:make-pp-rt-dag #:ppd-nops #:ppd-nedges
    #:ppd-op-kind #:ppd-op-items #:ppd-op-bytes #:ppd-op-res-in #:ppd-op-res-out
    #:ppd-op-in-mem #:ppd-op-out-mem #:ppd-op-flags #:ppd-op-pin
    #:ppd-op-dead #:ppd-op-domain #:ppd-op-xfer-in #:ppd-op-xfer-out #:ppd-op-bmask
    #:ppd-edge-from #:ppd-edge-to #:ppd-edge-bytes #:ppd-edge-kind
    #:pp-rt-set-domain-avail #:pp-rt-xfer-cost #:pp-rt-pick-domain
    #:pp-rt-dag-reset #:pp-rt-dag-add-op #:pp-rt-solve-dag
    ;; declarative, cost-driven concurrency, fibering & syncpoint diversification solver (concplan.lisp)
    #:+cc-max-clusters+ #:+cc-max-slots+
    #:+cc-exec-fiber+ #:+cc-exec-thread+ #:+cc-exec-hybrid+
    #:+cc-sync-spin+ #:+cc-sync-timed-wait+ #:+cc-sync-fiber-yield+
    #:+cc-sync-futex+ #:+cc-sync-spin-then-futex+ #:+cc-sync-mux-wait+ #:+cc-sync-ntsync+
    #:+cc-lock-none+ #:+cc-lock-weak-cas+ #:+cc-lock-futex-strong+
    #:+cc-role-latency+ #:+cc-role-compute+ #:+cc-role-io-wait+
    #:+cc-res-static+ #:+cc-res-dynamic+
    #:conc-rt-table #:make-conc-rt-table #:ccrt-nclusters #:ccrt-total-cores #:ccrt-affinity
    #:ccrt-cl-id #:ccrt-cl-cores #:ccrt-cl-speed
    #:ccrt-handoff-ns #:ccrt-handoff-p99-ns #:ccrt-kernel-wait-ns #:ccrt-mux-late-ns #:ccrt-mux-p99-ns
    #:ccrt-ntsync-nosleep-ns #:ccrt-ntsync-wait-ns #:ccrt-ntsync-p99-ns
    #:ccrt-fiber-switch-ns #:ccrt-spin-turn-ns #:ccrt-mwait-turn-ns #:ccrt-mwait-busy-permille
    #:ccrt-weak-cas-ns #:ccrt-futex-wake-ns #:ccrt-oversub-penalty-ns
    #:conc-rt-state #:make-conc-rt-state #:ccrs-ewma-wait-ns #:ccrs-ewma-p99-ns #:ccrs-ewma-contend
    #:ccrs-samples #:ccrs-last-sync #:ccrs-last-lock #:ccrs-adapt-switches
    #:cc-rt-sat-add #:cc-rt-sat-mul #:cc-rt-pack-exec #:cc-rt-exec-mode #:cc-rt-exec-workers #:cc-rt-exec-fpw
    #:cc-rt-fiber-cost #:cc-rt-thread-cost #:cc-rt-hybrid-cost #:cc-rt-pick-exec #:cc-rt-pick-cluster
    #:cc-rt-spin-budget #:cc-rt-sync-cost #:cc-rt-pick-sync #:cc-rt-lock-cost #:cc-rt-pick-lock
    #:cc-rt-state-reset #:cc-rt-observe-sync #:cc-rt-observe-lock
    #:*concplan-hosts* #:define-conc-host #:concplan-host #:concplan-hosts #:concplan-host-from-env
    #:concplan-make-rt-table #:define-concplan-rt-table
    #:conc-task #:make-conc-task #:ct-id #:ct-role #:ct-work-ns #:ct-work-max-ns #:ct-switches #:ct-contend-permille #:ct-label
    #:conc-sync #:make-conc-sync #:cs-id #:cs-wait-ns #:cs-wait-p99-ns #:cs-wait-max-ns
    #:cs-ready-fibers #:cs-waiters #:cs-late-weight #:cs-fd-mux-p #:cs-bounded-p #:cs-label
    #:concplan-place-tasks #:concplan-solve #:concplan-verify
    ;; declarative command-stream, syncpoint, stall-prevention & CPU/GPU multiplexing resolver (streamplan.lisp)
    #:+sp-pick-none+ #:+sp-pick-cpu+ #:+sp-pick-gpu+ #:+sp-pick-split+
    #:+sp-max-syncs+ #:+sp-max-queues+ #:+sp-max-qsync+ #:+sp-inf+
    #:sp-rt-decision #:make-sp-rt-decision
    #:sp-rt-decision-mode #:sp-rt-decision-dom-a #:sp-rt-decision-dom-b
    #:sp-rt-decision-items-a #:sp-rt-decision-items-b
    #:sp-rt-decision-cost #:sp-rt-decision-cost-a #:sp-rt-decision-cost-b
    #:sp-rt-sync-table #:make-sp-rt-sync-table
    #:sp-rt-sync-table-in-order-mask #:sp-rt-sync-set-queue-order
    #:sp-rt-sync-table-signals #:sp-rt-sync-table-waits
    #:sp-rt-sync-table-elided #:sp-rt-sync-table-coalesced
    #:sp-rt-sync-reset #:sp-rt-sync-signal #:sp-rt-sync-wait-needed-p
    #:sp-rt-hot-scale-cost #:sp-rt-domain-branch-cost #:sp-rt-domain-legal-p #:sp-rt-choose
    #:streamplan-resolve #:streamplan-verify
    ;; zero-allocation Data-Oriented GFX command-stream execution bridge (core/gfx/streamexec.lisp)
    #:+sx-max-cmds+ #:+sx-cmd-none+ #:+sx-cmd-draw+ #:+sx-cmd-clear+
    #:+sx-cmd-tex-transcode+ #:+sx-cmd-copy+ #:+sx-cmd-sync-signal+ #:+sx-cmd-sync-wait+
    #:+sx-flag-splittable+ #:+sx-flag-wide-stall+ #:+sx-flag-elided+ #:+sx-flag-coalesced+ #:+sx-flag-hoisted+
    #:stream-exec #:make-stream-exec
    #:sxe-count #:sxe-live-count #:sxe-cmd-kind #:sxe-cmd-op #:sxe-cmd-queue #:sxe-cmd-flags
    #:sxe-cmd-items #:sxe-cmd-bytes #:sxe-cmd-vram #:sxe-cmd-src-mem #:sxe-cmd-dst-mem
    #:sxe-cmd-read-mask #:sxe-cmd-write-mask #:sxe-cmd-sync-id #:sxe-cmd-sync-val #:sxe-cmd-tag
    #:sxe-order #:sxe-pick-mode #:sxe-pick-dom-a #:sxe-pick-dom-b
    #:sxe-pick-items-a #:sxe-pick-items-b #:sxe-pick-vram #:sxe-pick-cost #:sxe-pick-base-cost
    #:sxe-stat-elided #:sxe-stat-coalesced #:sxe-stat-hoisted
    #:sxe-stat-cpu #:sxe-stat-gpu #:sxe-stat-split
    #:sxe-stat-cpu-items #:sxe-stat-gpu-items
    #:sxe-stat-vram-used #:sxe-stat-vram-rem #:sxe-stat-total-cost #:sxe-stat-saved-cost
    #:sx-reset #:sx-set-queue-order #:sx-rec-cmd #:sx-rec-draw #:sx-rec-clear #:sx-rec-tex-transcode #:sx-rec-copy
    #:sx-rec-sync-signal #:sx-rec-sync-wait
    #:sx-pass-elide-syncs #:sx-pass-hoist-bubbles #:sx-pass-multiplex #:sx-plan-stream
    #:sx-stream->streamplan-ops #:sx-result->streamplan-plan #:sx-verify-live-plan
    ;; declarative raw GPU state-shadow, context-roll elimination, batching & fast-clear metadata (gpustate.lisp)
    #:define-gpu-state-profile #:*gpu-state-profiles* #:gpu-state-profile #:gpu-state-profiles
    #:gpu-state-group-index #:gpu-state-group-slot-base #:gpu-state-group-slot-count #:gpu-state-batch-rules
    #:gpu-state-diff #:gpu-state-batch-plan #:gpu-state-reorder-draws #:gpu-state-verify-reorder #:gpu-state-report
    #:define-gpu-meta-profile #:*gpu-meta-profiles* #:gpu-meta-profile #:gpu-meta-profiles
    #:gpu-meta-tracker #:gpumeta-verify
    #:define-gpustate-rt-profile #:define-gpumeta-rt-profile
    #:+gs-max-groups+ #:+gs-max-slots+ #:+gs-max-batch-draws+
    #:gpustate-profile-rt #:make-gpustate-profile-rt #:gsp-ngroups #:gsp-nslots #:gsp-roll-mask
    #:gsp-clobber-ib-mask #:gsp-roll-fifo-depth #:gsp-group-slot-base #:gsp-group-slot-count
    #:gsp-group-stall-cost #:gsp-group-write-cost
    #:gpustate-shadow #:make-gpustate-shadow #:gss-valid-mask #:gss-dirty-mask #:gss-touched-mask #:gss-roll-pending
    #:gss-slot-valid #:gss-slot-dirty #:gss-hw-vals #:gss-pending-vals
    #:gss-writes-emitted #:gss-writes-saved #:gss-rolls-emitted #:gss-rolls-saved
    #:gss-draws-emitted #:gss-ib-resets #:gss-cost-emitted #:gss-cost-saved
    #:gpustate-shadow-init #:gpustate-reset-ib #:gpustate-clobber-mask
    #:gpustate-set-slot #:gpustate-set-group1 #:gpustate-set-group2 #:gpustate-set-group4 #:gpustate-set-group
    #:gpustate-emit-dirty #:gpustate-rolls-saved #:gpustate-writes-saved
    #:gpustate-rolls-emitted #:gpustate-writes-emitted
    #:gpustate-batch #:make-gpustate-batch #:gsb-ndraws #:gsb-state-key #:gsb-read-mask #:gsb-write-mask
    #:gsb-barrier #:gsb-order #:gsb-scheduled #:gsb-transitions-before #:gsb-transitions-after
    #:gpustate-batch-reset #:gpustate-batch-add-draw #:gpustate-batch-order
    #:+gm-max-surfaces+ #:+gm-max-zbc+
    #:+gm-state-invalid+ #:+gm-state-uncompressed+ #:+gm-state-compressed+ #:+gm-state-fast-cleared+ #:+gm-state-zbc-cleared+
    #:+gm-use-render-target+ #:+gm-use-texture-sample+ #:+gm-use-compute-read+ #:+gm-use-compute-write+
    #:+gm-use-cpu-readback+ #:+gm-use-scanout+ #:+gm-use-copy-src+ #:+gm-use-copy-dst+
    #:+gm-act-none+ #:+gm-act-fast-clear-color-update+ #:+gm-act-partial-resolve+ #:+gm-act-full-resolve+
    #:+gm-act-decompress+ #:+gm-act-fallback-clear+ #:+gm-act-meta-fast-clear+
    #:+gm-cc-none+ #:+gm-cc-zero-one-only+ #:+gm-cc-arbitrary+ #:+gm-cc-zbc-table+ #:+gm-cc-tile-clear+
    #:+gm-flag-depth+ #:+gm-flag-compressible+ #:+gm-flag-sample-comp+ #:+gm-flag-scanout-comp+ #:+gm-flag-linear+
    #:gpumeta-profile-rt #:make-gpumeta-profile-rt #:gmp-color-cc-mode #:gmp-depth-cc-mode
    #:gmp-color-zbc-slots #:gmp-depth-zbc-slots #:gmp-color-sample-comp #:gmp-depth-sample-comp
    #:gmp-color-scanout-comp #:gmp-trans-action #:gmp-trans-next
    #:gmp-fast-clear-cost #:gmp-full-clear-cost #:gmp-resolve-cost
    #:gpumeta-table #:make-gpumeta-table #:gmt-state #:gmt-flags
    #:gmt-clear-r #:gmt-clear-g #:gmt-clear-b #:gmt-clear-a #:gmt-clear-dirty #:gmt-zbc-idx
    #:gmt-zbc-count #:gmt-zbc-r #:gmt-zbc-g #:gmt-zbc-b #:gmt-zbc-a #:gmt-zbc-depth-count #:gmt-zbc-depth-val
    #:gmt-fast-clears #:gmt-fallback-clears #:gmt-resolves-partial #:gmt-resolves-full
    #:gmt-decompresses #:gmt-elided-resolves #:gmt-zbc-hits #:gmt-zbc-misses
    #:gmt-cost-emitted #:gmt-cost-saved
    #:gpumeta-table-init #:gpumeta-register #:gpumeta-unregister #:gpumeta-state
    #:gpumeta-zbc-lookup-or-alloc #:gpumeta-on-clear #:gpumeta-on-use
    ;; generic render-target cache, dirty-box sync, and write-epoch tracking (core/gfx/rtcache.lisp)
    #:+rtcache-entries+ #:+rtepoch-lines+ #:+rtepoch-rows+
    #:*rtcache* #:rtcache #:make-rtcache #:rtcache-p
    #:rtc-address #:rtc-width #:rtc-height #:rtc-host-fmt #:rtc-guest-fmt #:rtc-image
    #:rtc-layout #:rtc-pitch #:rtc-tile-mode #:rtc-span-bytes #:rtc-depth-p #:rtc-dirty
    #:rtc-write-gen #:rtc-load-box #:rtc-dirty-box #:rtc-next
    #:rtc-dirty-list #:rtc-dirty-pos #:rtc-dirty-count #:rtc-probe-steps
    #:rtcache-dirty-add #:rtcache-dirty-remove
    #:rtbox-x0 #:rtbox-y0 #:rtbox-x1 #:rtbox-y1
    #:rtbox-empty-p #:rtbox-set #:rtbox-clear #:rtbox-copy #:rtbox-union #:rtbox-and #:rtbox-inside-p #:rtbox-align-x
    #:rtepoch #:make-rtepoch #:rtepoch-p #:rte-line-stamp #:rte-row-stamp #:rte-epoch
    #:rtepoch-reset #:rtepoch-mark-addr #:rtepoch-mark-all #:rtepoch-stamp-row #:rtepoch-row-stale-p #:rtepoch-advance
    #:rtcache-clear-slot #:rtcache-reset-of #:rtcache-reset #:rtcache-slot-of #:rtcache-at #:rtcache-dims
    #:rtcache-host-fmt #:rtcache-write-gen #:rtcache-dirty-p #:rtcache-occupied-p #:rtcache-mark-dirty
    #:rtcache-overlaps-p #:rtcache-find-match #:rtcache-pick-slot #:rtcache-record-of #:rtcache-record
    #:rtcache-attached-p #:do-rtcache-overlapping #:rtcache-find-for-cpu #:with-rtcache-slot
    #:rtcache-load-x0 #:rtcache-load-y0 #:rtcache-load-x1 #:rtcache-load-y1
    #:rtcache-dirty-x0 #:rtcache-dirty-y0 #:rtcache-dirty-x1 #:rtcache-dirty-y1
    #:rtcache-load-box-empty-p #:rtcache-dirty-box-empty-p
    #:rtcache-clear-load-box #:rtcache-clear-dirty-box
    #:rtcache-set-load-box #:rtcache-mark-dirty-box #:rtcache-box-inside-load-p #:rtcache-union-load-box
    #:rtcache-dirty-rows-overlap-p #:do-rtcache-uncovered-rows
    #:rtcache-slot-matches-p #:rtcache-count-stale-rows #:do-rtcache-stale-rows #:rtcache-bind-box
    #:+gfx-writeback-limit+ #:+gfx-writeback-chunk+ #:+gfx-writeback-align+
    #:gfx-readback-tile-w #:gfx-readback-tile-h #:gfx-writeback-batch-fit #:gfx-writeback-batch-pack
    #:gfx-direct-upload-eligible-p #:+gfx-cap-astc-ldr+ #:gfx-astc-passthrough-eligible-p
    #:+gfx-barrier-batch-max+ #:gfx-barrier-needed-p #:gfx-barrier-batch-flush-p #:gfx-barrier-merge-state
    #:+gfx-cap-host-mem-import+ #:gfx-host-mem-import-eligible-p
    ;; pure ISA, register, control, and expression utilities shared with instruction selection
    #:alpha-equal #:choice-as-lane-map #:cond-as-if #:let-inline #:sublis-shared #:mentions-form-p #:plan-node-id #:vmap-param-order
    #:dag-walk #:dag-rewrite #:dag-subst #:dag-sublis #:dag-tree-size #:dag-hoist #:dag-plan-fill #:plan-tile-ops #:plans-ops-once #:dag-mentions-p #:dag-cover #:dag-cover-steps #:dag-replace #:exclusive-flags
    #:cheapest-cover
    #:guest-proof-guard-implied-p #:same-plans-p #:simplify-bit-slice #:search-cache-text #:search-cache-plans
    #:kept-search #:search-entry-foreign-p #:*search-doubt* #:keyed-plans #:plan-set-file #:plan-set-read #:plan-set-write #:plan-set-search #:plan-set-entry #:equal-lists-once #:plan-set-plans #:plan-set-held #:plan-set-holds #:search-cache-form-file #:checked-plans #:plans-kept #:keep-plans #:*keyed-plans-kept* #:*keyed-plans-searched* #:insn-form-tag #:insn-in-part-p #:insn-part-names
    #:asm-operand-names #:resolve-field-alias #:parse-split-register-form
    #:resolve-split-register #:walk-with-field-aliases #:guest-combined-assumptions
    #:expr-undefined-p #:expr-never-equal-p #:rf-targets-alias-p #:tested-insn-fields
    #:sort-plans-by-insn #:sort-multi-plans-by-insn #:lane-write #:float-literals
    #:field-position #:merge-field-writes #:guest-scratch-registers
    #:join-views #:join-part #:join-part-p #:join-view-fold #:join-view-unfold #:join-view-write
    #:mentions-slot-p #:seed #:seed-fold #:seed-guard-p #:seeds-read-p
    #:state-leaves #:division-by-state-p #:register-count-shift
    #:guest-flag-field-p #:load-delay-place #:guest-mode-field-p #:guest-mode-field-modes
    #:guest-insn-bytes #:guest-default-npc
    #:guest-predicate-field #:guest-predicate-own-p #:guest-predicate-carried-field-p
    #:explicit-conditions #:pack-dpb-lanes #:collect-add-terms
    #:pass-through-lane-of #:pass-through-lanes-p #:lane-slice-form #:normalize-packed-lane
    #:guard-fixed-fields #:subst-guard-fields
    #:lane-insert-dpb-form #:lane-extract-shift-form #:byte-concat-shift-form #:guarded-store-parts))
