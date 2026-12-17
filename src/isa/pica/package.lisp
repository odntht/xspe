;;;; package.lisp - the ISA.PICA package: the PICA200's shader ISA and its command processor (the 3DS's GPU).
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :isa.pica
  (:use :cl :core)
  (:export
    ;; the shader unit's state (state.lisp)
    #:pica #:make-pica #:pica-p #:pica-code #:pica-opdesc #:pica-unif #:pica-bools #:pica-ints #:pica-input
    #:pica-temp #:pica-out #:pica-bank #:pica-addr #:pica-cc #:pica-pc #:pica-npc #:pica-exc #:pica-why
    #:pica-done #:pica-steps #:pica-unknown #:pica-geometry #:pica-emit-vertex #:pica-emit-prim
    #:pica-emit-winding #:pica-emits #:pica-reset #:pica-reset-registers
    #:+pica-code-words+ #:+pica-opdescs+ #:+pica-uniforms+
    #:+exc-none+ #:+exc-illegal+ #:+exc-unsupported+ #:+why-none+ #:+why-dst+ #:+why-litp+
    ;; registers as vec4s (state.lisp)
    #:pica-input-ref #:pica-set-input #:pica-temp-ref #:pica-set-temp #:pica-out-ref #:pica-set-out
    #:pica-unif-ref #:pica-set-unif #:pica-int-ref
    ;; the float formats (float.lisp)
    #:pica-float->f32 #:pica-f24->f32 #:pica-f16->f32 #:pica-f20->f32 #:pica-f31->f32 #:pica-f32->f24
    #:pica-mul #:pica-mul-lane #:pica-to-s32
    ;; operands, encodings, semantics, the guest role (ops.lisp, sem.lisp, exec.lisp)
    #:defpica #:pica-src #:pica-write #:pica-operand-value #:pica-pattern-sel #:pica-source #:pica-store
    #:pica-execute #:pica-decode #:pica-step #:pica-run #:pica-emit #:pica-insn-name
    ;; assembling (asm.lisp)
    #:pica-assemble #:pica-disassemble #:pica-opdesc-word
    ;; the command processor (regs.lisp, cmd.lisp, draw.lisp, derive.lisp)
    #:pica-gpu #:make-pica-gpu #:pica-gpu-init #:pg-regs #:pg-vs #:pg-gs #:pg-gfx #:pg-irq #:pg-draws #:pg-lists
    #:pg-batch #:pg-why #:pg-refused #:pg-result #:pg-gfx-indexed #:pg-gfx-vertices #:pg-lut-fog #:pg-lut-light #:pg-lut-proctex #:pica-proctex
    #:pg-lut-writes #:pg-vs-version
    #:pica-batch #:pb-words #:pb-count #:pb-triangles #:+pica-vertex-words+ #:+pica-batch-vertices+
    #:pica-cmd-run #:pica-reg-write #:pica-read32 #:pica-write32 #:pica-triangles #:pica-refuse #:pica-derive
    #:+pica-ok+ #:+pica-unsupported+ #:+pica-fault+
    ;; formats (format.lisp)
    #:pica-texture-format #:pica-color-format #:pica-fb-color-format #:pica-depth-format #:pica-pixel-bytes
    #:pica-depth-bytes #:pica-depth-bits #:pica-surface-bpp #:pica-depth-fill
    #:pica-texture-bytes #:pica-texture-levels #:pica-level-offset
    #:pica-morton8 #:pica-tile8-offset #:pica-pixel-decode #:pica-pixel-encode #:pica-rgba
    #:pica-texel #:pica-etc1 #:pica-tile-bytes #:pica-read-bytes #:pica-write-bytes
    ;; the colour conversions and the fragment arithmetic, as functions and as forms, that isel/pica.lisp's
    ;; blend and TEV searches work from (format.lisp, frag.lisp)
    #:pica-c8to5 #:pica-c8to5-form #:pica-c5to8-form #:pica-c1to8-form #:pica-c8to1-form #:pica-blend-form
    #:pica-tev-op #:pica-tev-scale
    ;; the PICA as a GPU host: the reference, the planner, the costs, the list, the platform (raster.lisp,
    ;; splan.lisp, cost.lisp, list.lisp, host.lisp)
    #:pica-raster-batch #:pica-state-plan #:pica-cost-model
    #:pica-list-begin #:pica-list-put #:pica-list-head #:pica-list-more #:pica-list-align #:pica-list-finish
    #:*pica-list* #:*pica-list-n*
    #:host-pica-open #:host-pica-alloc #:host-pica-read32 #:host-pica-write32 #:host-pica-flush
    #:host-pica-submit #:host-pica-wait #:host-pica-display #:host-pica-close))
