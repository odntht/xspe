;;;; package.lisp - the ISA.RSX package: the RSX (the PS3's GPU), described as an ISA.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :isa.rsx
  (:use :cl :core)
  (:export
    ;; the method form and its table (defrsx.lisp)
    #:defmethod-rsx #:defmethods-rsx #:define-rsx-registers #:defrsx-derive #:define-rsx-enum
    #:define-rsx-fields #:rsx-part #:rsx-word #:rsx->gfx #:gfx->rsx #:rsx-enum-to-gfx #:rsx-enum-from-gfx #:mreg
    #:*rsx-methods* #:rsx-find-method #:rsx-method-at #:rsx-method-name-at #:rsx-sem-body #:rsx-writes
    #:rsx-field-writers #:rsx-op-commands
    #:rmi-name #:rmi-class #:rmi-base #:rmi-count #:rmi-stride #:rmi-fn #:rmi-doc
    #:*rsx-memory-fields* #:rsx-host-fields
    #:*rsx-memory-spaces* #:rsx-memory-space-info #:rsx-location-for-space #:rsx-dma-for-space
    #:rsx-space-of-location
    ;; the machine (state.lisp)
    #:rsx #:make-rsx #:rsx-gfx #:rsx-program #:rsx-program-uploads #:rsx-regs #:rsx-io-base #:rsx-io-size #:rsx-local-base #:rsx-control
    #:rsx-label-base #:rsx-driver-info #:rsx-device-base #:rsx-display-label #:rsx-display-waits #:*rsx-lost-object* #:*rsx-lost-offset* #:rsx-status #:rsx-commands #:rsx-runs #:rsx-flips #:rsx-flip-buffer #:rsx-shown-buffer
    #:rsx-immediate #:rsx-immediate-count #:rsx-element-base #:rsx-elements-max
    #:rsx-transfers #:rsx-blits #:rsx-draws #:rsx-clears #:rsx-first-draw #:rsx-texture-formats #:rsx-first-content #:rsx-cpu-frames #:rsx-picture-hash #:rsx-display-hash #:rsx-display-hashed #:rsx-display-wrote #:rsx-call-return #:rsx-address #:rsx-io #:rsx-ea-to-io #:rsx-address-space
    #:rsx-program #:rsx-constants #:rsx-program-words #:rsx-constant-words #:rsx-program-uploads #:rsx-const-gen
    #:rsx-prog-serial #:rsx-const-serial #:rsx-state-loaded
    #:rsx-io-map #:rsx-io-mapped #:rsx-fifo-local #:rsx-fifo-address #:rsx-map-io #:rsx-unmap-io
    #:rsx-display-offset #:rsx-display-pitch #:rsx-display-width #:rsx-display-height #:rsx-display-count
    #:rsx-flip-status #:rsx-flip-handlers #:rsx-queue-handlers #:rsx-flip #:rsx-flip-done #:rsx-flip-latch #:rsx-flip-sync #:rsx-flip-wait #:rsx-vblank #:rsx-reset
    #:rsx-user-count #:rsx-take-user-cause
    #:rsx-vertex-component-bytes #:rsx-vertex-element-bytes #:rsx-srgb-output-p
    ;; formats (format.lisp) and textures (texture.lisp)
    #:rsx-texture-format-code #:rsx-vertex-format-code #:rsx-color-format-code #:rsx-depth-format-code
    #:rsx-format-bytes #:rsx-derive-texture #:rsx-derive-vertex-texture #:rsx-format-block-side
    #:rsx-sample-ops
    #:+rsx-tex-snorm-scale+ #:+rsx-tex-snorm-half+ #:+rsx-tex-snorm-bias+ #:+rsx-tex-snorm-max+
    #:+rsx-tex-snorm-floor+
    #:+rsx-tex-srgb-scale+ #:+rsx-tex-srgb-offset+ #:+rsx-tex-srgb-gain+ #:+rsx-tex-srgb-power+
    #:+rsx-tex-srgb-threshold+ #:+rsx-tex-expand-scale+ #:+rsx-tex-expand-bias+
    #:+rsx-tex-kill-component+ #:+rsx-tex-kill-value+
    #:rsx-level-extent #:rsx-level-blocks #:rsx-texture-row-bytes #:rsx-texture-level-bytes
    #:rsx-texture-face-bytes #:rsx-texture-level-offset #:rsx-texel-offset
    #:rsx-rtt-channel #:rsx-depth-texture-format-p #:rsx-rtt-depth-color-bits #:rsx-guest-index
    #:rsx-event #:+rsx-event-clear+ #:+rsx-event-draw+ #:+rsx-event-flip+ #:+rsx-event-sync+ #:+rsx-event-vblank+ #:rsx-sync-addr
    #:+rsx-running+ #:+rsx-idle+ #:+rsx-spin+ #:+rsx-blocked+ #:+rsx-limit+ #:+rsx-error+
    ;; the vertex program (vp.lisp): two ISAs over one word, the interpreter, assembler/disassembler
    #:rsx-vpv #:rsx-vps #:vp-decode-vec #:vp-decode-sca #:vp-execute-vec #:vp-execute-sca #:vp-word
    #:vp-step #:vp-run #:vp-swizzle-sel #:vp-target #:vp-encoding
    #:vp-src-bits #:vp-assemble #:vp-disassemble #:vp-encode-words #:vp-decode-words
    ;; the fragment program (fp.lisp)
    #:rsx-fp #:fp-decode #:fp-execute #:fp-fetch #:fp-fetch-word #:fp-opcode #:fp-has-constant #:fp-length
    #:fp-flow-p #:fp-run #:fp-encoding
    #:fp-src-bits #:fp-assemble #:fp-disassemble #:fp-constant #:fp-swap-word #:fp-memory-words
    #:fp-encode-words #:fp-decode-words
    ;; the command processor (fifo.lisp, dispatch.lisp)
    #:rsx-method #:rsx-command #:rsx-run #:rsx-assemble #:rsx-assemble-labels
    #:rsx-decode-command #:rsx-disassemble-fifo
    #:rsx-emit-word #:rsx-emit-header #:rsx-emit-ni-header #:rsx-emit-method1
    #:rsx-emit-jump #:rsx-emit-call #:rsx-emit-return #:rsx-emit-nop
    ;; declarative RSX & Cell topology cost models (cost.lisp)
    #:*rsx-cost* #:rsx-nv47 #:cell-bus #:*cell-bus-resources* #:cell-register-contention
    #:rsx-method-cost-class #:rsx-method-cost #:rsx-state-change-plan #:rsx-op-plan
    #:rsx-vp-insn-cost #:rsx-fp-insn-cost #:rsx-transfer-time-ns #:rsx-work-cost-ns
    #:cell-topology-cost #:cell-transfer-entry #:cell-transfer-cost-ns #:cell-sync-cost-ns
    #:cell-domain-work-cost-ns #:cell-best-domain #:cell-register-pass-host
    ;; live RSX command-stream resolver bridge over core:stream-exec / streamplan (stream.lisp)
    #:+rsx-q-3d+ #:+rsx-q-sync+ #:+rsx-q-dma+
    #:rsx-stream-ctx #:make-rsx-stream-ctx #:rsx-stream
    #:rss-sx #:rss-tbl #:rss-enabled #:rss-flushed #:rss-next-tag
    #:rss-cpu-busy-pm #:rss-gpu-busy-pm #:rss-vram-free #:rss-wide-stall-ns #:rss-split-overhead
    #:rss-batches #:rss-cmds-in #:rss-cmds-live #:rss-elided-syncs #:rss-coalesced-syncs
    #:rss-hoisted-bubbles #:rss-cpu-dispatches #:rss-gpu-dispatches #:rss-split-dispatches
    #:rss-cpu-items #:rss-gpu-items #:rss-saved-cost-ns
    #:rsx-stream-init-table #:rsx-stream-ctx-reset #:rsx-stream-reset #:rsx-stream-configure
    #:rsx-stream-res-bit #:rsx-stream-mem-of #:rsx-stream-sync-id
    #:rsx-stream-flush #:rsx-stream-note-clear #:rsx-stream-note-draw
    #:rsx-stream-note-xfer #:rsx-stream-note-blit #:rsx-stream-note-signal
    #:rsx-stream-note-wait #:rsx-stream-note-idle #:rsx-stream-verify))
