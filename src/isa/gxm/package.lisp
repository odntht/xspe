;;;; package.lisp - the ISA.GXM package: the PS Vita's GPU (SGX543MP4+) as the SceGxm interface drives it.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :isa.gxm
  (:use :cl :core :lib)
  (:export
    ;; programs: the GXP container (gxp.lisp)
    #:+gxp-magic+ #:gxp-p #:gxp-fragment-p #:gxp-flags #:gxp-size #:gxp-param-count #:gxp-param #:gxp-param-name
    #:gxp-param-category #:gxp-param-type #:gxp-param-components #:gxp-param-container #:gxp-param-semantic
    #:gxp-param-semantic-index #:gxp-param-array-size #:gxp-param-resource #:gxp-param-words
    #:gxp-default-uniform-words #:gxp-type-bytes #:gxp-attribute-location #:gxp-container-words
    #:gxm-gxp-container-words
    #:+gxp-flag-discard+ #:+gxp-flag-depth+ #:+gxp-flag-native-color+ #:+gxp-flag-frag-color+
    #:+gxp-default-container+ #:+gxp-texture-container+
    ;; formats (format.lisp)
    #:gxm-texture-format #:gxm-texture-swizzle #:gxm-color-format #:gxm-color-bytes #:gxm-depth-format
    #:gxm-attribute-format #:gxm-format-bytes #:gxm-format-block-side #:gxm-texture-class
    #:gxm-palette-entries #:gxm-texture-upload-unit
    #:+gxm-class-plain+ #:+gxm-class-palette4+ #:+gxm-class-palette8+ #:+gxm-class-yuv420p2+
    #:+gxm-class-yuv420p3+ #:+gxm-class-none+
    ;; layouts (layout.lisp)
    #:gxm-morton-yx #:gxm-tile32 #:gxm-swizzle-index #:gxm-tiled-index #:*gxm-layout-forms*
    #:gxm-texture-levels #:gxm-level-offset #:gxm-level-stride #:gxm-level-bytes #:gxm-cube-face-bytes
    #:gxm-pow2 #:gxm-log2 #:gxm-color-surface-layout #:gxm-surface-pixel-address
    #:gxm-layout-mode #:gxm-padded-extent #:gxm-texture-layout-type
    ;; texture control words (texture.lisp)
    #:gxm-tex-type #:gxm-tex-width #:gxm-tex-height #:gxm-tex-format #:gxm-tex-data #:gxm-tex-palette
    #:gxm-tex-levels #:gxm-tex-min-filter #:gxm-tex-mag-filter #:gxm-tex-mip-filter #:gxm-tex-uaddr
    #:gxm-tex-vaddr #:gxm-tex-stride #:gxm-tex-lod-bias #:gxm-tex-gamma #:gxm-tex-pow2-p
    #:+tex-swizzled+ #:+tex-cube+ #:+tex-linear+ #:+tex-tiled+ #:+tex-swizzled-arbitrary+
    #:+tex-linear-strided+ #:+tex-cube-arbitrary+
    ;; the machine (state.lisp)
    #:sgx #:make-sgx #:*sgx* #:sgx-gfx
    #:sgx-gfx #:sgx-in-scene #:sgx-target-width #:sgx-target-height #:sgx-target-msaa #:sgx-color-data #:sgx-color-stride #:sgx-color-width #:sgx-color-height #:sgx-color-format #:sgx-color-type #:sgx-color-scale #:sgx-color-gamma #:sgx-depth-format #:sgx-depth-tiled #:sgx-depth-stride #:sgx-depth-data #:sgx-stencil-data #:sgx-depth-background #:sgx-stencil-background #:sgx-depth-load #:sgx-depth-store #:sgx-vertex-gxp #:sgx-fragment-gxp #:sgx-attr-count #:sgx-attr-stream #:sgx-attr-offset #:sgx-attr-format #:sgx-attr-components #:sgx-attr-register #:sgx-stream-count #:sgx-stream-stride #:sgx-stream-source #:sgx-stream-address #:sgx-blend-on #:sgx-blend-info #:sgx-output-format #:sgx-fragment-msaa #:sgx-tex #:sgx-uniform #:sgx-cull #:sgx-two-sided #:sgx-polygon-mode #:sgx-depth-func #:sgx-depth-write #:sgx-stencil-func #:sgx-stencil-fail #:sgx-stencil-zfail #:sgx-stencil-pass #:sgx-stencil-cmask #:sgx-stencil-wmask #:sgx-stencil-ref #:sgx-fragment-enable #:sgx-point-line-width #:sgx-region-mode #:sgx-clip-x0 #:sgx-clip-y0 #:sgx-clip-x1 #:sgx-clip-y1 #:sgx-viewport-on #:sgx-viewport #:sgx-primitive #:sgx-index-format #:sgx-indices #:sgx-count #:sgx-instances #:sgx-scenes #:sgx-draws  #:gxm-event #:gxm-reset
    #:+gxm-event-draw+ #:+gxm-event-scene-begin+ #:+gxm-event-scene-end+
    ;; the derivation (derive.lisp)
    #:gxm-derive #:gxm-derive-texture #:gxm-trace-draw
    ;; the SceGxm commands (cmd.lisp) and their planner (plan.lisp)
    #:defgxm #:gxm-cmds #:find-gxm-cmd #:gxc-name #:gxc-c-name #:gxc-fn #:gxc-params
    #:gxm-set-cull-mode #:gxm-set-two-sided-enable #:gxm-set-front-polygon-mode #:gxm-set-back-polygon-mode
    #:gxm-set-front-depth-func #:gxm-set-back-depth-func #:gxm-set-front-depth-write-enable
    #:gxm-set-back-depth-write-enable #:gxm-set-front-stencil-ref #:gxm-set-front-stencil-func
    #:gxm-set-front-fragment-program-enable #:gxm-set-back-fragment-program-enable
    #:gxm-set-front-point-line-width #:gxm-set-viewport-enable #:gxm-set-viewport #:gxm-set-region-clip
    #:gxm-begin-scene #:gxm-end-scene #:gxm-set-vertex-attribute #:gxm-set-vertex-program
    #:gxm-set-fragment-program #:gxm-set-vertex-stream #:gxm-set-fragment-uniform-buffer #:gxm-draw
    #:gxm-state-plan #:gxm-op-plan #:gxm-gfx-get #:gxm-planned #:define-gxm-calls
    ;; where the SGX is the GPU host (host.lisp, ref.lisp)
    #:*sgx-ref* #:gxm-finish #:host-gxm-finish #:gxm-host-call #:gxm-ref-draw #:ref-summary))
