;;;; package.lisp - the ISA.ADRENO package: Qualcomm's Adreno GPUs (a6xx, a7xx, a8xx): registers, PM4 packets, ir3.
;;;; SPDX-License-Identifier: GPL-3.0-or-later

(defpackage :isa.adreno
  (:use :cl :core)
  (:export
    ;; the model (model/<name>.lisp)
    #:adreno-model #:adreno-chip #:ir3-gen
    ;; the register database (defregs.lisp, gen/regs.lisp)
    #:defadreno-enum #:defadreno-bitset #:defadreno-domain #:defadreno-reg #:defadreno-array
    #:adreno-reg-spec #:adreno-array-spec #:adreno-member-spec #:adreno-reg-fields #:adreno-field-spec
    #:adreno-enum-value-of #:adreno-reg-name-at #:adreno-enum-name-of
    #:adreno-reg #:adreno-reg-value #:adreno-field #:adreno-enum-value
    ;; the command processor's packets (pm4.lisp)
    #:adreno-odd-parity #:adreno-pkt4 #:adreno-pkt7 #:adreno-pkt-type #:adreno-pkt4-reg #:adreno-pkt4-count
    #:adreno-pkt7-op #:adreno-pkt7-count #:adreno-pkt-valid #:adreno-op #:adreno-op-name
    ;; ir3, the shader ISA (defir3.lisp, gen/ir3.lisp, ir3.lisp)
    #:defir3-enum #:defir3-expr #:defir3-root #:defir3-leaf
    #:ir3-leaves #:ir3-leaf #:ir3-leaf-name #:ir3-leaf-fields #:ir3-type-leaves
    #:ir3-decode #:ir3-say-op #:ir3-encode #:ir3-field #:ir3-encode-ct #:ir3-fields-ct
    ;; ir3's ALU and instruction semantics (alu.lisp, ir3sem.lisp)
    #:defir3sem #:defir3cov #:defir3none #:defir3opnone
    #:ir3-sem #:ir3s-name #:ir3s-width #:ir3s-class #:ir3s-mods #:ir3s-fact #:ir3s-body
    #:find-ir3-sem #:ir3-sem-list #:ir3-sem-form #:find-ir3-cov #:ir3-cov-form #:ir3-alu-not-described
    #:ir3-op-sem #:ir3o-name #:ir3o-category #:ir3o-class #:ir3o-widths #:ir3o-fact #:ir3o-body
    #:find-ir3-op-sem #:ir3-op-sem-list #:ir3-op-not-described
    #:ir3-s #:ir3-sat #:ir3-cond #:ir3-round #:ir3-w #:ir3-fmt #:ir3-fin #:ir3-fout #:ir3-fres #:ir3-fsat
    #:ir3-fmin #:ir3-fmax #:ir3-cond-value #:ir3-f2i #:ir3-round-mode #:ir3-mod-form #:ir3-f16-flushes-p
    #:ir3-fld
    ;; the ISA for the core (ir3.lisp) and its instructions as isel asks for them (alu.lisp)
    #:adreno #:ir3-insn-name #:ir3-form-fields
    ;; the formats (format.lisp)
    #:adreno-format #:adreno-vertex-format #:adreno-format-rows #:adreno-formats-not-described
    #:adreno-format-parse #:adreno-swap-channels
    ;; the UBWC layout and GMEM facts (ubwc.lisp)
    #:+ubwc-mode+ #:+ubwc-highest-bank-bit+ #:+adreno-gmem-size+ #:+adreno-uche-gmem-vaddr+
    #:+adreno-tile-align-w+ #:+adreno-tile-align-h+
    #:ubwc-cpp-p #:ubwc-flag-pitch #:ubwc-flag-rows #:ubwc-flag-size #:ubwc-pitch #:ubwc-rows #:ubwc-size
    #:ubwc-macrotile-channels #:ubwc-bank-swizzle-levels #:ubwc-bank-shift #:ubwc-tpl1-nc-mode-cntl
    #:adreno-gmem-tile-bytes #:adreno-tile-fits-gmem-p #:adreno-uche-gmem-addr
    ;; the graphics host (host.lisp)
    #:a6xx #:make-a6xx #:a6xx-regs #:a6xx-gfx #:a6xx-draws #:a6xx-indices #:a6xx-unknown #:a6xx-bad
    #:defa6xx #:a6xx-apply #:a6xx-cp-run #:a6xx-sems #:a6xx-state-value #:a6xx-dynamic-place-p #:adreno->gfx #:adreno-packet-field
    #:*a6xx-unknown-values*
    ;; the raw present writer and compute dispatch (present.lisp, compute.lisp)
    #:+acs-shared-mem-max+ #:+acs-fibers-per-sp+ #:+acs-wave-granularity+
    #:adreno-cs-shared-valid-p #:adreno-cs-shared-size-units
    #:adreno-buffer-descriptor #:adreno-compute-dispatch #:*acs-no-consts*
    #:+apr-linear+ #:+apr-ubwc+ #:+apr-scanout-ubwc+ #:adreno-present-init #:adreno-present-copy #:adreno-present-copy-argb))
