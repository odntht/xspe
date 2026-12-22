;;;; ir3sem.lisp - ir3's non-ALU instruction semantics: flow (cat0), moves (cat1), varyings, wmm, texture (cat5), memory/atomics/shfl (cat6), barriers/sync/alias (cat7).
;;;; SPDX-License-Identifier: GPL-3.0-or-later
;;;;
;;;; Companion to alu.lisp: every spec-documented ir3 instruction outside single-register pure ALU (cat2/cat3/cat4),
;;;; declared with DEFIR3SEM in the core vocabulary plus Adreno architectural state forms, from Mesa 26.3.1's
;;;; freedreno ir3 description and compiler ([MESAFD], MIT: src/freedreno/isa/ir3-cat*.xml, src/freedreno/ir3/).
;;;;
;;;; Every (ir3-fld "FIELD") reference is checked at load time against the leaf's fields, derived fields and
;;;; override cases in gen/ir3.lisp. Instructions Qualcomm does not document and Mesa neither emits nor describes
;;;; are refused explicitly with DEFIR3OPNONE (checked by IR3-OP-NOT-DESCRIBED).

(in-package :isa.adreno)

;;; ============================================================================================================
;;; Cat0: control flow, predication, wave election, shader preambles and merged-stage handoff (ir3-cat0.xml)
;;; ============================================================================================================

(defir3sem "nop" nil :flow "ir3-cat0.xml: delay of 1 + REPEAT cycles; sync/eolm/eogm/eostsc hints only"
  (ir3-nop (1+ (ir3-fld "REPEAT"))))

(defir3sem "end" nil :flow "ir3-cat0.xml, ir3_compiler_nir.c: terminate shader execution for active fiber"
  (ir3-end-fiber))

(defir3sem "jump" nil :flow "ir3-cat0.xml, ir3_legalize.c: unconditional relative PC branch"
  (ir3-branch-to (+ (ir3-pc) (sext 32 (ir3-fld "IMMED")))))

(defir3sem "call" nil :flow "ir3-cat0.xml: push return PC (pc + 1) onto call stack and branch to pc + sext(32, IMMED)"
  (progn
    (ir3-call-push (+ (ir3-pc) 1))
    (ir3-branch-to (+ (ir3-pc) (sext 32 (ir3-fld "IMMED"))))))

(defir3sem "ret" nil :flow "ir3-cat0.xml: pop return PC from call stack and resume there"
  (ir3-branch-to (ir3-call-pop)))

(defir3sem "br" nil :flow "ir3-cat0.xml, ir3_legalize.c: per-fiber conditional branch on (p0.COMP1 ^ INV1)"
  (when (/= (logxor (ir3-pred (ir3-fld "COMP1")) (ir3-fld "INV1")) 0)
    (ir3-branch-to (+ (ir3-pc) (sext 32 (ir3-fld "IMMED"))))))

(defir3sem "braa" nil :flow "ir3-cat0.xml, ir3_legalize.c invert_branch: branch if (p0.COMP1 ^ INV1) && (p0.COMP2 ^ INV2)"
  (when (and (/= (logxor (ir3-pred (ir3-fld "COMP1")) (ir3-fld "INV1")) 0)
             (/= (logxor (ir3-pred (ir3-fld "COMP2")) (ir3-fld "INV2")) 0))
    (ir3-branch-to (+ (ir3-pc) (sext 32 (ir3-fld "IMMED"))))))

(defir3sem "brao" nil :flow "ir3-cat0.xml, ir3_legalize.c invert_branch: branch if (p0.COMP1 ^ INV1) || (p0.COMP2 ^ INV2)"
  (when (or (/= (logxor (ir3-pred (ir3-fld "COMP1")) (ir3-fld "INV1")) 0)
            (/= (logxor (ir3-pred (ir3-fld "COMP2")) (ir3-fld "INV2")) 0))
    (ir3-branch-to (+ (ir3-pc) (sext 32 (ir3-fld "IMMED"))))))

(defir3sem "bany" nil :flow "ir3-cat0.xml, ir3_lower_subgroups.c: uniform branch if any active fiber satisfies p0.COMP1 ^ INV1"
  (when (ir3-wave-any (ir3-fld "COMP1") (ir3-fld "INV1"))
    (ir3-branch-to (+ (ir3-pc) (sext 32 (ir3-fld "IMMED"))))))

(defir3sem "ball" nil :flow "ir3-cat0.xml, ir3_lower_subgroups.c: uniform branch if all active fibers satisfy p0.COMP1 ^ INV1"
  (when (ir3-wave-all (ir3-fld "COMP1") (ir3-fld "INV1"))
    (ir3-branch-to (+ (ir3-pc) (sext 32 (ir3-fld "IMMED"))))))

(defir3sem "brac" nil :flow "ir3-cat0.xml, a6xx.xml SP_VS_BOOLEAN_CF_MASK: uniform branch if bit INDEX of boolean CF mask is set"
  (when (logbitp (ir3-fld "INDEX") (ir3-bool-cf-mask))
    (ir3-branch-to (+ (ir3-pc) (sext 32 (ir3-fld "IMMED"))))))

(defir3sem "kill" nil :flow "ir3-cat0.xml, ir3_compiler_nir.c: kill/demote fragment lane if p0.COMP1 ^ INV1 (helper continues, no writes)"
  (when (/= (logxor (ir3-pred (ir3-fld "COMP1")) (ir3-fld "INV1")) 0)
    (ir3-kill-lane)))

(defir3sem "predt" nil :flow "ir3-cat0.xml: latch p0.x of all fibers into predication mask and set predication mode to :true"
  (ir3-set-pred-mode :true))

(defir3sem "predf" nil :flow "ir3-cat0.xml: latch p0.x of all fibers into predication mask and set predication mode to :false"
  (ir3-set-pred-mode :false))

(defir3sem "prede" nil :flow "ir3-cat0.xml: disable predication (set predication mode to :none)"
  (ir3-set-pred-mode :none))

(defir3sem "getone" nil :flow "ir3-cat0.xml, ir3_lower_subgroups.c, ir3_legalize.c: elect first active fiber (falls through); all other active fibers branch"
  (unless (= (ir3-lane-id) (ir3-first-active-lane))
    (ir3-branch-to (+ (ir3-pc) (sext 32 (ir3-fld "IMMED"))))))

(defir3sem "getlast" nil :flow "ir3-cat0.xml, ir3_lower_subgroups.c: in first non-empty 8-lane cluster, all active fibers except the last active fiber branch"
  (when (ir3-getlast-branches-p (ir3-fld "W"))
    (ir3-branch-to (+ (ir3-pc) (sext 32 (ir3-fld "IMMED"))))))

(defir3sem "shps" nil :flow "ir3-cat0.xml, ir3_preamble.c, early_preamble.asm: start shader preamble; branch past prologue if already executed"
  (when (ir3-preamble-done-p)
    (ir3-branch-to (+ (ir3-pc) (sext 32 (ir3-fld "IMMED"))))))

(defir3sem "shpe" nil :flow "ir3-cat0.xml, ir3_compiler_nir.c, early_preamble.asm: end shader preamble and mark preamble complete"
  (ir3-preamble-end))

(defir3sem "chmask" nil :flow "ir3-cat0.xml, ir3_compiler_nir.c, ir3_ra.c: merged shader stage mask handoff (VS->TCS/GS, TES->GS)"
  (ir3-stage-handoff :chmask))

(defir3sem "chsh" nil :flow "ir3-cat0.xml, ir3_compiler_nir.c: switch wave to next merged shader stage following chmask"
  (ir3-stage-handoff :chsh))

;;; ============================================================================================================
;;; Cat1: register/immediate/constant moves, conversions (alu.lisp defir3cov), broadcasts, swz/gat/sct, movmsk
;;; ============================================================================================================

(defir3sem "mov-gpr" (32 16) :mov "ir3-cat1.xml, alu.lisp defir3cov: move/convert GPR to DST (or a0.x/a1.x, or relative r<a0.x+off>) with REPEAT"
  (ir3-mov-loop (ir3-fld "REPEAT") (ir3-fld "DST") (ir3-fld "DST_REL") (ir3-fld "DST_TYPE")
                (ir3-fld "SRC_TYPE") (ir3-fld "ROUND") (ir3-fld "DM")
                (ir3-read-gpr-typed (ir3-fld "SRC") (ir3-fld "SRC_TYPE") (ir3-fld "SRC_R"))))

(defir3sem "mov-immed" (32 16) :mov "ir3-cat1.xml, alu.lisp defir3cov: move/convert immediate SRC to DST (or a0.x/a1.x, or relative DST)"
  (ir3-mov-loop (ir3-fld "REPEAT") (ir3-fld "DST") (ir3-fld "DST_REL") (ir3-fld "DST_TYPE")
                (ir3-fld "SRC_TYPE") (ir3-fld "ROUND") (ir3-fld "DM")
                (ir3-fld "SRC")))

(defir3sem "mov-const" (32 16) :mov "ir3-cat1.xml, alu.lisp defir3cov: move/convert constant-file c[SRC] to DST with REPEAT"
  (ir3-mov-loop (ir3-fld "REPEAT") (ir3-fld "DST") (ir3-fld "DST_REL") (ir3-fld "DST_TYPE")
                (ir3-fld "SRC_TYPE") (ir3-fld "ROUND") (ir3-fld "DM")
                (ir3-read-const-typed (ir3-fld "SRC") (ir3-fld "SRC_TYPE") (ir3-fld "SRC_R"))))

(defir3sem "mov-relgpr" (32 16) :mov "ir3-cat1.xml, ir3-notes.rst: indirect GPR read r<a0.x + SRC> with move/convert to DST"
  (ir3-mov-loop (ir3-fld "REPEAT") (ir3-fld "DST") (ir3-fld "DST_REL") (ir3-fld "DST_TYPE")
                (ir3-fld "SRC_TYPE") (ir3-fld "ROUND") (ir3-fld "DM")
                (ir3-read-gpr-typed (+ (ir3-a0) (sext 10 (ir3-fld "SRC"))) (ir3-fld "SRC_TYPE") (ir3-fld "SRC_R"))))

(defir3sem "mov-relconst" (32 16) :mov "ir3-cat1.xml, ir3-notes.rst: indirect constant-file read c<a0.x + SRC> with move/convert to DST"
  (ir3-mov-loop (ir3-fld "REPEAT") (ir3-fld "DST") (ir3-fld "DST_REL") (ir3-fld "DST_TYPE")
                (ir3-fld "SRC_TYPE") (ir3-fld "ROUND") (ir3-fld "DM")
                (ir3-read-const-typed (+ (ir3-a0) (sext 10 (ir3-fld "SRC"))) (ir3-fld "SRC_TYPE") (ir3-fld "SRC_R"))))

(defir3sem "movs-immed" (32 16) :mov "ir3-cat1.xml: subgroup broadcast of GPR SRC from immediate fiber INVOCATION to shared DST (with cov)"
  (ir3-mov-loop (ir3-fld "REPEAT") (ir3-fld "DST") (ir3-fld "DST_REL") (ir3-fld "DST_TYPE")
                (ir3-fld "SRC_TYPE") (ir3-fld "ROUND") (ir3-fld "DM")
                (ir3-lane-read (ir3-fld "INVOCATION") (ir3-fld "SRC") (ir3-fld "SRC_TYPE"))))

(defir3sem "movs-a0" (32 16) :mov "ir3-cat1.xml: subgroup broadcast of GPR SRC from uniform fiber ID in a0.x to shared DST (with cov)"
  (ir3-mov-loop (ir3-fld "REPEAT") (ir3-fld "DST") (ir3-fld "DST_REL") (ir3-fld "DST_TYPE")
                (ir3-fld "SRC_TYPE") (ir3-fld "ROUND") (ir3-fld "DM")
                (ir3-lane-read (ir3-a0) (ir3-fld "SRC") (ir3-fld "SRC_TYPE"))))

(defir3sem "swz" (32 16) :mov "ir3-cat1.xml: parallel 2-way move/convert (DST0, DST1) <- (SRC0, SRC1); all sources read before writes"
  (ir3-parallel-mov (ir3-fld "SRC_TYPE") (ir3-fld "DST_TYPE") (ir3-fld "ROUND") (ir3-fld "DM")
                    (list (ir3-fld "DST0") (ir3-fld "DST1"))
                    (list (ir3-fld "SRC0") (ir3-fld "SRC1"))))

(defir3sem "gat" (32 16) :mov "ir3-cat1.xml: parallel 4-way gather (DST0+0..3) <- (SRC0, SRC1, SRC2, SRC3)"
  (ir3-parallel-mov (ir3-fld "SRC_TYPE") (ir3-fld "DST_TYPE") (ir3-fld "ROUND") (ir3-fld "DM")
                    (list (ir3-fld "DST0") (+ (ir3-fld "DST0") 1) (+ (ir3-fld "DST0") 2) (+ (ir3-fld "DST0") 3))
                    (list (ir3-fld "SRC0") (ir3-fld "SRC1") (ir3-fld "SRC2") (ir3-fld "SRC3"))))

(defir3sem "sct" (32 16) :mov "ir3-cat1.xml: parallel 4-way scatter (DST0, DST1, DST2, DST3) <- (SRC0+0..3)"
  (ir3-parallel-mov (ir3-fld "SRC_TYPE") (ir3-fld "DST_TYPE") (ir3-fld "ROUND") (ir3-fld "DM")
                    (list (ir3-fld "DST0") (ir3-fld "DST1") (ir3-fld "DST2") (ir3-fld "DST3"))
                    (list (ir3-fld "SRC0") (+ (ir3-fld "SRC0") 1) (+ (ir3-fld "SRC0") 2) (+ (ir3-fld "SRC0") 3))))

(defir3sem "movmsk" (32) :mov "ir3-cat1.xml, ir3_lower_subgroups.c: write 32*(REPEAT+1)-bit active fiber execution mask into DST..DST+REPEAT"
  (ir3-write-active-mask (ir3-fld "DST") (ir3-fld "DST_REL") (1+ (ir3-fld "REPEAT"))))

;;; ============================================================================================================
;;; Cat2 non-ALU: fragment varying interpolation / flat load (ir3-cat2.xml, ir3_compiler_nir.c)
;;; ============================================================================================================

(defir3sem "bary.f" (32 16) :interp "ir3-cat2.xml, ir3_compiler_nir.c: barycentric interpolation of varying index SRC1 using (i,j) in SRC2"
  (ir3-set-reg (ir3-fld "DST")
               (ir3-varying-bary (ir3-fld "SRC1") (ir3-fld "SRC2") (ir3-fld "FULL") (ir3-fld "DST_CONV"))))

(defir3sem "flat.b" (32 16) :interp "ir3-cat2.xml, ir3_compiler_nir.c: flat (uninterpolated) load of fragment varying SRC1"
  (ir3-set-reg (ir3-fld "DST")
               (ir3-varying-flat (ir3-fld "SRC1") (ir3-fld "FULL") (ir3-fld "DST_CONV"))))

;;; ============================================================================================================
;;; Cat3 multi-register vector ops: wmm and wmm.accu (ir3-cat3.xml:513-541)
;;; ============================================================================================================

(defir3sem "wmm" (32 16) :vec "ir3-cat3.xml: vec4 result = x[0..3] * sum(y[0..3]), duplicated 1 << (SRC3 / 32) times from DST"
  (ir3-wmm nil (ir3-fld "DST") (ir3-fld "SRC1") (ir3-fld "SRC2") (ir3-fld "SRC3")
           (ir3-fld "FULL") (ir3-fld "DST_FULL") (ir3-fld "SRC1_NEG") (ir3-fld "SRC2_NEG")))

(defir3sem "wmm.accu" (32 16) :vec "ir3-cat3.xml: same as wmm, accumulating into DST registers (first reg of result always overwritten)"
  (ir3-wmm t (ir3-fld "DST") (ir3-fld "SRC1") (ir3-fld "SRC2") (ir3-fld "SRC3")
           (ir3-fld "FULL") (ir3-fld "DST_FULL") (ir3-fld "SRC1_NEG") (ir3-fld "SRC2_NEG")))

;;; ============================================================================================================
;;; Cat5: texture sampling, texel fetch, gather, queries, quad derivatives, subgroup/quad shuffles (ir3-cat5.xml)
;;; ============================================================================================================

(defir3sem "sam" (32 16) :tex "ir3-cat5.xml, ir3_compiler_nir.c: texture sample with implicit derivatives"
  (ir3-tex-op :sam (ir3-fld "DST") (ir3-fld "WRMASK") (ir3-fld "TYPE")
              (ir3-fld "SRC1") (ir3-fld "SRC2") (ir3-fld "TEX") (ir3-fld "SAMP")
              (ir3-fld "S2EN_BINDLESS") (ir3-fld "3D") (ir3-fld "A") (ir3-fld "P") (ir3-fld "O")))

(defir3sem "samb" (32 16) :tex "ir3-cat5.xml, ir3_compiler_nir.c: texture sample with LOD bias in SRC2"
  (ir3-tex-op :samb (ir3-fld "DST") (ir3-fld "WRMASK") (ir3-fld "TYPE")
              (ir3-fld "SRC1") (ir3-fld "SRC2") (ir3-fld "TEX") (ir3-fld "SAMP")
              (ir3-fld "S2EN_BINDLESS") (ir3-fld "3D") (ir3-fld "A") (ir3-fld "P") (ir3-fld "O")))

(defir3sem "saml" (32 16) :tex "ir3-cat5.xml, ir3_compiler_nir.c: texture sample with explicit LOD in SRC2"
  (ir3-tex-op :saml (ir3-fld "DST") (ir3-fld "WRMASK") (ir3-fld "TYPE")
              (ir3-fld "SRC1") (ir3-fld "SRC2") (ir3-fld "TEX") (ir3-fld "SAMP")
              (ir3-fld "S2EN_BINDLESS") (ir3-fld "3D") (ir3-fld "A") (ir3-fld "P") (ir3-fld "O")))

(defir3sem "samgq" (32 16) :tex "ir3-cat5.xml, ir3_compiler_nir.c: texture sample with explicit gradients (dPdx, dPdy)"
  (ir3-tex-op :samgq (ir3-fld "DST") (ir3-fld "WRMASK") (ir3-fld "TYPE")
              (ir3-fld "SRC1") (ir3-fld "SRC2") (ir3-fld "TEX") (ir3-fld "SAMP")
              (ir3-fld "S2EN_BINDLESS") (ir3-fld "3D") (ir3-fld "A") (ir3-fld "P") (ir3-fld "O")))

(defir3sem "samgp0" (32 16) :tex "ir3-cat5.xml, ir3_legalize.c: gradient texture sample phase 0 (samgq lane 0 workaround)"
  (ir3-tex-op :samgp0 (ir3-fld "DST") (ir3-fld "WRMASK") (ir3-fld "TYPE")
              (ir3-fld "SRC1") (ir3-fld "SRC2") (ir3-fld "TEX") (ir3-fld "SAMP")
              (ir3-fld "S2EN_BINDLESS") (ir3-fld "3D") (ir3-fld "A") (ir3-fld "P") (ir3-fld "O")))

(defir3sem "samgp1" (32 16) :tex "ir3-cat5.xml, ir3_legalize.c: gradient texture sample phase 1 (samgq lane 1 workaround)"
  (ir3-tex-op :samgp1 (ir3-fld "DST") (ir3-fld "WRMASK") (ir3-fld "TYPE")
              (ir3-fld "SRC1") (ir3-fld "SRC2") (ir3-fld "TEX") (ir3-fld "SAMP")
              (ir3-fld "S2EN_BINDLESS") (ir3-fld "3D") (ir3-fld "A") (ir3-fld "P") (ir3-fld "O")))

(defir3sem "samgp2" (32 16) :tex "ir3-cat5.xml, ir3_legalize.c: gradient texture sample phase 2 (samgq lane 2 workaround)"
  (ir3-tex-op :samgp2 (ir3-fld "DST") (ir3-fld "WRMASK") (ir3-fld "TYPE")
              (ir3-fld "SRC1") (ir3-fld "SRC2") (ir3-fld "TEX") (ir3-fld "SAMP")
              (ir3-fld "S2EN_BINDLESS") (ir3-fld "3D") (ir3-fld "A") (ir3-fld "P") (ir3-fld "O")))

(defir3sem "samgp3" (32 16) :tex "ir3-cat5.xml, ir3_legalize.c: gradient texture sample phase 3 (samgq lane 3 workaround)"
  (ir3-tex-op :samgp3 (ir3-fld "DST") (ir3-fld "WRMASK") (ir3-fld "TYPE")
              (ir3-fld "SRC1") (ir3-fld "SRC2") (ir3-fld "TEX") (ir3-fld "SAMP")
              (ir3-fld "S2EN_BINDLESS") (ir3-fld "3D") (ir3-fld "A") (ir3-fld "P") (ir3-fld "O")))

(defir3sem "isam" (32 16) :tex "ir3-cat5.xml, ir3_compiler_nir.c: integer texel fetch at LOD 0 (nir_texop_txf)"
  (ir3-tex-op :isam (ir3-fld "DST") (ir3-fld "WRMASK") (ir3-fld "TYPE")
              (ir3-fld "SRC1") (ir3-fld "SRC2") (ir3-fld "TEX") (ir3-fld "SAMP")
              (ir3-fld "S2EN_BINDLESS") (ir3-fld "3D") (ir3-fld "A") 0 (ir3-fld "O")))

(defir3sem "isaml" (32 16) :tex "ir3-cat5.xml, ir3_compiler_nir.c: integer texel fetch with explicit LOD in SRC2 (nir_texop_txf)"
  (ir3-tex-op :isaml (ir3-fld "DST") (ir3-fld "WRMASK") (ir3-fld "TYPE")
              (ir3-fld "SRC1") (ir3-fld "SRC2") (ir3-fld "TEX") (ir3-fld "SAMP")
              (ir3-fld "S2EN_BINDLESS") (ir3-fld "3D") (ir3-fld "A") (ir3-fld "P") (ir3-fld "O")))

(defir3sem "isamm" (32 16) :tex "ir3-cat5.xml, ir3_compiler_nir.c: multisampled integer texel fetch (nir_texop_txf_ms)"
  (ir3-tex-op :isamm (ir3-fld "DST") (ir3-fld "WRMASK") (ir3-fld "TYPE")
              (ir3-fld "SRC1") (ir3-fld "SRC2") (ir3-fld "TEX") (ir3-fld "SAMP")
              (ir3-fld "S2EN_BINDLESS") (ir3-fld "3D") (ir3-fld "A") (ir3-fld "P") (ir3-fld "O")))

(defir3sem "gather4r" (32 16) :tex "ir3-cat5.xml, ir3_compiler_nir.c: 2x2 bilinear gather of red channel (nir_texop_tg4 comp 0)"
  (ir3-tex-op :gather4r (ir3-fld "DST") (ir3-fld "WRMASK") (ir3-fld "TYPE")
              (ir3-fld "SRC1") (ir3-fld "SRC2") (ir3-fld "TEX") (ir3-fld "SAMP")
              (ir3-fld "S2EN_BINDLESS") (ir3-fld "3D") (ir3-fld "A") (ir3-fld "P") (ir3-fld "O")))

(defir3sem "gather4g" (32 16) :tex "ir3-cat5.xml, ir3_compiler_nir.c: 2x2 bilinear gather of green channel (nir_texop_tg4 comp 1)"
  (ir3-tex-op :gather4g (ir3-fld "DST") (ir3-fld "WRMASK") (ir3-fld "TYPE")
              (ir3-fld "SRC1") (ir3-fld "SRC2") (ir3-fld "TEX") (ir3-fld "SAMP")
              (ir3-fld "S2EN_BINDLESS") (ir3-fld "3D") (ir3-fld "A") (ir3-fld "P") (ir3-fld "O")))

(defir3sem "gather4b" (32 16) :tex "ir3-cat5.xml, ir3_compiler_nir.c: 2x2 bilinear gather of blue channel (nir_texop_tg4 comp 2)"
  (ir3-tex-op :gather4b (ir3-fld "DST") (ir3-fld "WRMASK") (ir3-fld "TYPE")
              (ir3-fld "SRC1") (ir3-fld "SRC2") (ir3-fld "TEX") (ir3-fld "SAMP")
              (ir3-fld "S2EN_BINDLESS") (ir3-fld "3D") (ir3-fld "A") (ir3-fld "P") (ir3-fld "O")))

(defir3sem "gather4a" (32 16) :tex "ir3-cat5.xml, ir3_compiler_nir.c: 2x2 bilinear gather of alpha channel (nir_texop_tg4 comp 3)"
  (ir3-tex-op :gather4a (ir3-fld "DST") (ir3-fld "WRMASK") (ir3-fld "TYPE")
              (ir3-fld "SRC1") (ir3-fld "SRC2") (ir3-fld "TEX") (ir3-fld "SAMP")
              (ir3-fld "S2EN_BINDLESS") (ir3-fld "3D") (ir3-fld "A") (ir3-fld "P") (ir3-fld "O")))

(defir3sem "getlod" (32 16) :tex "ir3-cat5.xml, ir3_compiler_nir.c: compute texture LOD (2 components scaled by 256; nir_texop_lod)"
  (ir3-tex-op :getlod (ir3-fld "DST") (ir3-fld "WRMASK") (ir3-fld "TYPE")
              (ir3-fld "SRC1") (ir3-fld "SRC2") (ir3-fld "TEX") (ir3-fld "SAMP")
              (ir3-fld "S2EN_BINDLESS") (ir3-fld "3D") (ir3-fld "A") (ir3-fld "P") (ir3-fld "O")))

(defir3sem "getsize" (32 16) :tex "ir3-cat5.xml, ir3_compiler_nir.c: query texture dimensions (w, h, d, layers) at LOD SRC1"
  (ir3-tex-op :getsize (ir3-fld "DST") (ir3-fld "WRMASK") (ir3-fld "TYPE")
              (ir3-fld "SRC1") 0 (ir3-fld "TEX") 0
              (ir3-fld "S2EN_BINDLESS") (ir3-fld "3D") (ir3-fld "A") 0 0))

(defir3sem "getbuf" (32 16) :tex "ir3-cat5.xml, ir3_compiler_nir.c: query texel buffer length (GLSL_SAMPLER_DIM_BUF)"
  (ir3-tex-op :getbuf (ir3-fld "DST") (ir3-fld "WRMASK") (ir3-fld "TYPE")
              0 0 (ir3-fld "TEX") 0
              (ir3-fld "S2EN_BINDLESS") 0 0 0 0))

(defir3sem "getinfo" (32 16) :tex "ir3-cat5.xml: query texture info (.x=channel data type, .y=channel order, .z=levels, .w=samples)"
  (ir3-tex-op :getinfo (ir3-fld "DST") (ir3-fld "WRMASK") (ir3-fld "TYPE")
              0 0 (ir3-fld "TEX") 0
              (ir3-fld "S2EN_BINDLESS") 0 0 0 0))

(defir3sem "rgetpos" (32 16) :tex "ir3-cat5.xml, ir3_compiler_nir.c: MSAA sample offset (dx, dy) around (0,0) for sample ID SRC1"
  (ir3-tex-op :rgetpos (ir3-fld "DST") (ir3-fld "WRMASK") (ir3-fld "TYPE")
              (ir3-fld "SRC1") 0 0 0 0 0 0 0 0))

(defir3sem "dsx" (32 16) :tex "ir3-cat5.xml, ir3exec.lisp: coarse horizontal derivative across 2x2 quad (lane 1 - lane 0)"
  (ir3-set-reg (ir3-fld "DST") (ir3-quad-deriv :dsx (ir3-fld "SRC1") (ir3-fld "TYPE"))))

(defir3sem "dsy" (32 16) :tex "ir3-cat5.xml, ir3exec.lisp: coarse vertical derivative across 2x2 quad (lane 2 - lane 0)"
  (ir3-set-reg (ir3-fld "DST") (ir3-quad-deriv :dsy (ir3-fld "SRC1") (ir3-fld "TYPE"))))

(defir3sem "dsxpp.1" (32 16) :tex "ir3-cat5.xml, ir3exec.lisp: fine horizontal derivative per quad row (right - left)"
  (ir3-set-reg (ir3-fld "DST") (ir3-quad-deriv :dsxpp.1 (ir3-fld "SRC1") (ir3-fld "TYPE"))))

(defir3sem "dsypp.1" (32 16) :tex "ir3-cat5.xml, ir3exec.lisp: fine vertical derivative per quad column (bottom - top)"
  (ir3-set-reg (ir3-fld "DST") (ir3-quad-deriv :dsypp.1 (ir3-fld "SRC1") (ir3-fld "TYPE"))))

(defir3sem "brcst.active" (32 16) :tex "ir3-cat5.xml: clustered active-lane broadcast (cluster size 2 << W) for subgroup prefix sums"
  (ir3-brcst-active (ir3-fld "DST") (ir3-fld "SRC1") (ir3-fld "WRMASK") (ir3-fld "TYPE") (ir3-fld "W")))

(defir3sem "quad_shuffle.brcst" (32 16) :tex "ir3-cat5.xml: subgroupQuadBroadcast: read SRC1 from lane (quad_base | (SRC2 & 3))"
  (ir3-quad-shuffle :brcst (ir3-fld "DST") (ir3-fld "SRC1") (ir3-fld "SRC2") (ir3-fld "WRMASK") (ir3-fld "TYPE")))

(defir3sem "quad_shuffle.horiz" (32 16) :tex "ir3-cat5.xml: subgroupQuadSwapHorizontal: read SRC1 from lane ^ 1"
  (ir3-quad-shuffle :horiz (ir3-fld "DST") (ir3-fld "SRC1") 0 (ir3-fld "WRMASK") (ir3-fld "TYPE")))

(defir3sem "quad_shuffle.vert" (32 16) :tex "ir3-cat5.xml: subgroupQuadSwapVertical: read SRC1 from lane ^ 2"
  (ir3-quad-shuffle :vert (ir3-fld "DST") (ir3-fld "SRC1") 0 (ir3-fld "WRMASK") (ir3-fld "TYPE")))

(defir3sem "quad_shuffle.diag" (32 16) :tex "ir3-cat5.xml: subgroupQuadSwapDiagonal: read SRC1 from lane ^ 3"
  (ir3-quad-shuffle :diag (ir3-fld "DST") (ir3-fld "SRC1") 0 (ir3-fld "WRMASK") (ir3-fld "TYPE")))

(defir3sem "img_bindless.hof" (32 16) :tex "ir3-cat5.xml, ir3_compiler_nir.c: VK_QCOM_image_processing SampleWeighted higher-order filter"
  (ir3-tex-op :img-hof (ir3-fld "DST") (ir3-fld "WRMASK") (ir3-fld "TYPE")
              (ir3-fld "SRC1") (ir3-fld "SRC2") (ir3-fld "TEX") (ir3-fld "SAMP")
              (ir3-fld "S2EN_BINDLESS") (ir3-fld "3D") (ir3-fld "A") 0 0))

(defir3sem "img_bindless.pcmn" (32 16) :tex "ir3-cat5.xml, ir3_compiler_nir.c: VK_QCOM_image_processing BoxFilter M/N downscale filter"
  (ir3-tex-op :img-pcmn (ir3-fld "DST") (ir3-fld "WRMASK") (ir3-fld "TYPE")
              (ir3-fld "SRC1") (ir3-fld "SRC2") (ir3-fld "TEX") (ir3-fld "SAMP")
              (ir3-fld "S2EN_BINDLESS") (ir3-fld "3D") (ir3-fld "A") 0 0))

(defir3sem "img_bindless" (32 16) :tex "ir3-cat5.xml, ir3_compiler_nir.c: VK_QCOM_image_processing SAD/SSD block matching (MATCH_MODE)"
  (ir3-tex-op :img-match (ir3-fld "DST") (ir3-fld "WRMASK") (ir3-fld "TYPE")
              (ir3-fld "SRC1") (ir3-fld "SRC2") (ir3-fld "TEX") (ir3-fld "MATCH_MODE")
              (ir3-fld "S2EN_BINDLESS") (ir3-fld "3D") (ir3-fld "A") 0 0))

;;; ============================================================================================================
;;; Cat6: global, local, private, constant, UAV/image load/store, atomics, shfl, system IDs, ray (ir3-cat6.xml)
;;; ============================================================================================================

;; ---- global memory loads and stores ----

(defir3sem "ldg" (32 16) :mem "ir3-cat6.xml, ir3_a6xx.c: load SIZE elements of TYPE from 64-bit global address SRC1 + sext(13, OFF)"
  (ir3-global-load (ir3-fld "DST") (ir3-fld "SRC1") (sext 13 (ir3-fld "OFF")) (ir3-fld "SIZE") (ir3-fld "TYPE")))

(defir3sem "ldg.a" (32 16) :mem "ir3-cat6.xml, ir3_a6xx.c: load global with address calc (a6xx shifted+off; a7xx+ SRC1+SRC2+OFF)"
  (ir3-global-load-a (ir3-fld "DST") (ir3-fld "SRC1") (ir3-fld "SRC2") (ir3-fld "OFF") (ir3-fld "SIZE") (ir3-fld "TYPE")))

(defir3sem "ldg.k" (32 16) :mem "ir3-cat6.xml: load LOAD_SIZE vec4s from global address SRC1 + sext(13, OFF) into constant file c[DST]"
  (ir3-global-load-const (ir3-fld "DST") (ir3-fld "SRC1") (sext 13 (ir3-fld "OFF")) (ir3-fld "LOAD_SIZE") (ir3-fld "TYPE")))

(defir3sem "stg" (32 16) :mem "ir3-cat6.xml, ir3_a6xx.c: store SIZE elements of TYPE from SRC3.. to 64-bit global address SRC1 + sext(13, OFF)"
  (ir3-global-store (ir3-fld "SRC1") (sext 13 (logior (ash (ir3-fld "OFF_HI") 8) (ir3-fld "OFF_LO")))
                    (ir3-fld "SRC3") (ir3-fld "SIZE") (ir3-fld "TYPE")))

(defir3sem "stg.a" (32 16) :mem "ir3-cat6.xml, ir3_a6xx.c: store global with address calc (a6xx shifted+off; a7xx+ SRC1+SRC2+OFF)"
  (ir3-global-store-a (ir3-fld "SRC1") (ir3-fld "SRC2") (ir3-fld "OFF") (ir3-fld "SRC3") (ir3-fld "SIZE") (ir3-fld "TYPE")))

;; ---- local (workgroup shared), varying, and private (per-fiber spill/scratch) memory ----

(defir3sem "ldl" (32 16) :mem "ir3-cat6.xml, ir3_compiler_nir.c: load SIZE elements of TYPE from workgroup local memory l[SRC + sext(13, OFF)]"
  (ir3-local-load (ir3-fld "DST") (ir3-fld "SRC") (sext 13 (ir3-fld "OFF")) (ir3-fld "SIZE") (ir3-fld "TYPE")))

(defir3sem "stl" (32 16) :mem "ir3-cat6.xml, ir3_compiler_nir.c: store SIZE elements of TYPE from SRC.. to workgroup local memory l[DST + sext(13, OFF)]"
  (ir3-local-store (ir3-fld "DST") (sext 13 (logior (ash (ir3-fld "OFF_HI") 8) (ir3-fld "OFF_LO")))
                   (ir3-fld "SRC") (ir3-fld "SIZE") (ir3-fld "TYPE")))

(defir3sem "ldlw" (32 16) :mem "ir3-cat6.xml: load SIZE elements from inter-stage geometry/tessellation local memory l[SRC + sext(13, OFF)]"
  (ir3-local-load (ir3-fld "DST") (ir3-fld "SRC") (sext 13 (ir3-fld "OFF")) (ir3-fld "SIZE") (ir3-fld "TYPE")))

(defir3sem "stlw" (32 16) :mem "ir3-cat6.xml: store SIZE elements to inter-stage geometry/tessellation local memory l[DST + sext(13, OFF)]"
  (ir3-local-store (ir3-fld "DST") (sext 13 (logior (ash (ir3-fld "OFF_HI") 8) (ir3-fld "OFF_LO")))
                   (ir3-fld "SRC") (ir3-fld "SIZE") (ir3-fld "TYPE")))

(defir3sem "ldlv" (32 16) :mem "ir3-cat6.xml, ir3_compiler_nir.c: load SIZE elements directly from local varying storage l[OFF]"
  (ir3-varying-load (ir3-fld "DST") (ir3-fld "OFF") (ir3-fld "SIZE") (ir3-fld "TYPE")))

(defir3sem "ldp" (32 16) :mem "ir3-cat6.xml, ir3_lower_spill.c: load SIZE elements of TYPE from per-fiber private memory p[SRC + sext(13, OFF)]"
  (ir3-priv-load (ir3-fld "DST") (ir3-fld "SRC") (sext 13 (ir3-fld "OFF")) (ir3-fld "SIZE") (ir3-fld "TYPE")))

(defir3sem "stp" (32 16) :mem "ir3-cat6.xml, ir3_lower_spill.c: store SIZE elements of TYPE from SRC.. to per-fiber private memory p[DST + sext(13, OFF)]"
  (ir3-priv-store (ir3-fld "DST") (sext 13 (logior (ash (ir3-fld "OFF_HI") 8) (ir3-fld "OFF_LO")))
                  (ir3-fld "SRC") (ir3-fld "SIZE") (ir3-fld "TYPE")))

;; ---- constant / UBO loads and preamble constant-file stores ----

(defir3sem "ldc" (32 16) :mem "ir3-cat6.xml, ir3_compiler_nir.c: load TYPE_SIZE dwords from UBO descriptor at SRC1 + OFFSET into DST.."
  (ir3-ubo-load (ir3-fld "DST") (ir3-fld "UBO") (ir3-fld "SRC1") (ir3-fld "SRC1_IM")
                (ir3-fld "OFFSET") (1+ (ir3-fld "TYPE_SIZE_MINUS_ONE")) (ir3-fld "BINDLESS") (ir3-fld "BASE")))

(defir3sem "ldc.k" (32) :mem "ir3-cat6.xml: copy LOAD_SIZE vec4s from UBO descriptor at SRC1 into constant file c[a1.x..]"
  (ir3-ubo-load-const (ir3-a1) (ir3-fld "UBO") (ir3-fld "SRC1") (ir3-fld "SRC1_IM")
                      (1+ (ir3-fld "LOAD_SIZE_MINUS_ONE")) (ir3-fld "BINDLESS") (ir3-fld "BASE")))

(defir3sem "stc" (32 16) :mem "ir3-cat6.xml, early_preamble.asm: store SIZE registers from SRC.. into constant file c[DST..]"
  (ir3-const-store (ir3-fld "DST") (ir3-fld "SRC") (ir3-fld "SIZE") (ir3-fld "TYPE")))

(defir3sem "stsc" (32) :mem "ir3-cat6.xml: copy SIZE dwords from HLSQ_SHARED_CONSTS_IMM[SRC..] into constant file c[DST..]"
  (ir3-shared-const-store (logior (ash (ir3-fld "DST_HI") 8) (ir3-fld "DST_LO"))
                          (ir3-fld "SRC") (ir3-fld "SIZE") (ir3-fld "TYPE")))

;; ---- UAV / SSBO / image loads, stores and descriptor queries ----

(defir3sem "ldib.b" (32 16) :mem "ir3-cat6.xml, ir3_a6xx.c: a6xx+ bindless/direct IBO/SSBO load of TYPE_SIZE elements into SRC1.. from UAV at SRC2 + OFFSET"
  (ir3-uav-load :bindless (ir3-fld "SRC1") (ir3-fld "UAV") (ir3-fld "SRC2")
                (if (= (ir3-fld "HAS_OFFSET") 1) (logior (ash (ir3-fld "OFFSET_HI") 5) (ir3-fld "OFFSET_LO")) 0)
                (1+ (ir3-fld "TYPE_SIZE_MINUS_ONE")) (ir3-fld "TYPE") (ir3-fld "TYPED")))

(defir3sem "stib.b" (32 16) :mem "ir3-cat6.xml, ir3_a6xx.c: a6xx+ bindless/direct IBO/SSBO store of TYPE_SIZE elements from SRC1.. to UAV at SRC2 + OFFSET"
  (ir3-uav-store :bindless (ir3-fld "UAV") (ir3-fld "SRC2")
                 (if (= (ir3-fld "HAS_OFFSET") 1) (logior (ash (ir3-fld "OFFSET_HI") 5) (ir3-fld "OFFSET_LO")) 0)
                 (ir3-fld "SRC1") (1+ (ir3-fld "TYPE_SIZE_MINUS_ONE")) (ir3-fld "TYPE") (ir3-fld "TYPED")))

(defir3sem "ldib" (32 16) :mem "ir3-cat6.xml, ir3_a4xx.c: pre-a6xx typed image load from g[UAV] at byte offset SRC1 / coord SRC2 into DST.."
  (ir3-uav-load :legacy (ir3-fld "DST") (ir3-fld "UAV") (ir3-fld "SRC2") (ir3-fld "SRC1")
                (1+ (ir3-fld "TYPE_SIZE_MINUS_ONE")) (ir3-fld "TYPE") (ir3-fld "TYPED")))

(defir3sem "stib" (32 16) :mem "ir3-cat6.xml, ir3_a4xx.c: pre-a6xx typed image store of SRC1.. to g[UAV] at coord SRC2 / byte offset SRC3"
  (ir3-uav-store :legacy (ir3-fld "UAV") (ir3-fld "SRC2") (ir3-fld "SRC3")
                 (ir3-fld "SRC1") (1+ (ir3-fld "TYPE_SIZE_MINUS_ONE")) (ir3-fld "TYPE") (ir3-fld "TYPED")))

(defir3sem "ldgb" (32 16) :mem "ir3-cat6.xml, ir3_a4xx.c: pre-a6xx global/SSBO buffer load from g[UAV] at byte offset SRC1 / dword offset SRC2"
  (ir3-uav-load :legacy-buf (ir3-fld "DST") (ir3-fld "UAV") (ir3-fld "SRC2") (ir3-fld "SRC1")
                (1+ (ir3-fld "TYPE_SIZE_MINUS_ONE")) (ir3-fld "TYPE") (ir3-fld "TYPED")))

(defir3sem "stgb" (32 16) :mem "ir3-cat6.xml, ir3_a4xx.c: pre-a6xx global/SSBO buffer store of SRC1.. to g[UAV] at dword offset SRC2 / byte offset SRC3"
  (ir3-uav-store :legacy-buf (ir3-fld "UAV") (ir3-fld "SRC2") (ir3-fld "SRC3")
                 (ir3-fld "SRC1") (1+ (ir3-fld "TYPE_SIZE_MINUS_ONE")) (ir3-fld "TYPE") (ir3-fld "TYPED")))

(defir3sem "resinfo" (32) :mem "ir3-cat6.xml: query image/SSBO resource dimensions (3 components) from g[UAV] into DST.."
  (ir3-resinfo :legacy (ir3-fld "DST") (ir3-fld "UAV") (1+ (ir3-fld "D_MINUS_ONE")) (ir3-fld "TYPE")))

(defir3sem "resinfo.b" (32) :mem "ir3-cat6.xml, ir3_a6xx.c: a6xx+ bindless/direct image/SSBO dimensions (3 components) from UAV into DST.."
  (ir3-resinfo :bindless (ir3-fld "DST") (ir3-fld "UAV") (1+ (ir3-fld "D_MINUS_ONE")) (ir3-fld "TYPE")))

(defir3sem "resbase" (32) :mem "ir3-cat6.xml, ir3_compiler_nir.c: return 64-bit TEX_CONST_7_FLAG_LO/HI of UAV descriptor (0 if NUM_ELEMENTS==0)"
  (ir3-resbase (ir3-fld "DST") (ir3-fld "UAV") (ir3-fld "BINDLESS") (ir3-fld "BASE")))

;; ---- local memory atomics (a3xx+, ir3-cat6.xml:809-851) ----

(defir3sem "atomic.add" (32) :mem "ir3-cat6.xml: atomic local memory add l[SRC1] += SRC2, returning old value in DST"
  (ir3-atomic-rmw :local :add (ir3-fld "DST") (ir3-fld "SRC1") (ir3-fld "SRC2") (ir3-fld "TYPE")))

(defir3sem "atomic.sub" (32) :mem "ir3-cat6.xml: atomic local memory subtract l[SRC1] -= SRC2, returning old value in DST"
  (ir3-atomic-rmw :local :sub (ir3-fld "DST") (ir3-fld "SRC1") (ir3-fld "SRC2") (ir3-fld "TYPE")))

(defir3sem "atomic.xchg" (32) :mem "ir3-cat6.xml: atomic local memory exchange l[SRC1] <-> SRC2, returning old value in DST"
  (ir3-atomic-rmw :local :xchg (ir3-fld "DST") (ir3-fld "SRC1") (ir3-fld "SRC2") (ir3-fld "TYPE")))

(defir3sem "atomic.cmpxchg" (32) :mem "ir3-cat6.xml: atomic local memory compare-and-swap at l[SRC1] with (cmp, val) in SRC2, returning old value"
  (ir3-atomic-rmw :local :cmpxchg (ir3-fld "DST") (ir3-fld "SRC1") (ir3-fld "SRC2") (ir3-fld "TYPE")))

(defir3sem "atomic.min" (32) :mem "ir3-cat6.xml: atomic local memory min at l[SRC1] (signed/unsigned per TYPE), returning old value in DST"
  (ir3-atomic-rmw :local :min (ir3-fld "DST") (ir3-fld "SRC1") (ir3-fld "SRC2") (ir3-fld "TYPE")))

(defir3sem "atomic.max" (32) :mem "ir3-cat6.xml: atomic local memory max at l[SRC1] (signed/unsigned per TYPE), returning old value in DST"
  (ir3-atomic-rmw :local :max (ir3-fld "DST") (ir3-fld "SRC1") (ir3-fld "SRC2") (ir3-fld "TYPE")))

(defir3sem "atomic.and" (32) :mem "ir3-cat6.xml: atomic local memory bitwise AND l[SRC1] &= SRC2, returning old value in DST"
  (ir3-atomic-rmw :local :and (ir3-fld "DST") (ir3-fld "SRC1") (ir3-fld "SRC2") (ir3-fld "TYPE")))

(defir3sem "atomic.or" (32) :mem "ir3-cat6.xml: atomic local memory bitwise OR l[SRC1] |= SRC2, returning old value in DST"
  (ir3-atomic-rmw :local :or (ir3-fld "DST") (ir3-fld "SRC1") (ir3-fld "SRC2") (ir3-fld "TYPE")))

(defir3sem "atomic.xor" (32) :mem "ir3-cat6.xml: atomic local memory bitwise XOR l[SRC1] ^= SRC2, returning old value in DST"
  (ir3-atomic-rmw :local :xor (ir3-fld "DST") (ir3-fld "SRC1") (ir3-fld "SRC2") (ir3-fld "TYPE")))

;; ---- pre-a6xx SSBO/image atomics (a3xx-a5xx, ir3-cat6.xml:884-996, ir3_a4xx.c:116-198) ----

(defir3sem "atomic.s.add" (32) :mem "ir3-cat6.xml, ir3_a4xx.c: pre-a6xx SSBO/image atomic add on g[UAV] at SRC2/SRC3 with data SRC1"
  (ir3-atomic-rmw :ssbo-legacy :add (ir3-fld "DST") (ir3-fld "UAV") (ir3-fld "SRC1") (ir3-fld "TYPE")))

(defir3sem "atomic.s.sub" (32) :mem "ir3-cat6.xml, ir3_a4xx.c: pre-a6xx SSBO/image atomic sub on g[UAV] at SRC2/SRC3 with data SRC1"
  (ir3-atomic-rmw :ssbo-legacy :sub (ir3-fld "DST") (ir3-fld "UAV") (ir3-fld "SRC1") (ir3-fld "TYPE")))

(defir3sem "atomic.s.xchg" (32) :mem "ir3-cat6.xml, ir3_a4xx.c: pre-a6xx SSBO/image atomic xchg on g[UAV] at SRC2/SRC3 with data SRC1"
  (ir3-atomic-rmw :ssbo-legacy :xchg (ir3-fld "DST") (ir3-fld "UAV") (ir3-fld "SRC1") (ir3-fld "TYPE")))

(defir3sem "atomic.s.cmpxchg" (32) :mem "ir3-cat6.xml, ir3_a4xx.c: pre-a6xx SSBO/image atomic cmpxchg on g[UAV] with (data, cmp) in SRC1"
  (ir3-atomic-rmw :ssbo-legacy :cmpxchg (ir3-fld "DST") (ir3-fld "UAV") (ir3-fld "SRC1") (ir3-fld "TYPE")))

(defir3sem "atomic.s.min" (32) :mem "ir3-cat6.xml, ir3_a4xx.c: pre-a6xx SSBO/image atomic min on g[UAV] (signed/unsigned per TYPE)"
  (ir3-atomic-rmw :ssbo-legacy :min (ir3-fld "DST") (ir3-fld "UAV") (ir3-fld "SRC1") (ir3-fld "TYPE")))

(defir3sem "atomic.s.max" (32) :mem "ir3-cat6.xml, ir3_a4xx.c: pre-a6xx SSBO/image atomic max on g[UAV] (signed/unsigned per TYPE)"
  (ir3-atomic-rmw :ssbo-legacy :max (ir3-fld "DST") (ir3-fld "UAV") (ir3-fld "SRC1") (ir3-fld "TYPE")))

(defir3sem "atomic.s.and" (32) :mem "ir3-cat6.xml, ir3_a4xx.c: pre-a6xx SSBO/image atomic bitwise AND on g[UAV]"
  (ir3-atomic-rmw :ssbo-legacy :and (ir3-fld "DST") (ir3-fld "UAV") (ir3-fld "SRC1") (ir3-fld "TYPE")))

(defir3sem "atomic.s.or" (32) :mem "ir3-cat6.xml, ir3_a4xx.c: pre-a6xx SSBO/image atomic bitwise OR on g[UAV]"
  (ir3-atomic-rmw :ssbo-legacy :or (ir3-fld "DST") (ir3-fld "UAV") (ir3-fld "SRC1") (ir3-fld "TYPE")))

(defir3sem "atomic.s.xor" (32) :mem "ir3-cat6.xml, ir3_a4xx.c: pre-a6xx SSBO/image atomic bitwise XOR on g[UAV]"
  (ir3-atomic-rmw :ssbo-legacy :xor (ir3-fld "DST") (ir3-fld "UAV") (ir3-fld "SRC1") (ir3-fld "TYPE")))

;; ---- a6xx+ global IOVA atomics (ir3-cat6.xml:998-1059, ir3_a6xx.c:630-698) ----

(defir3sem "atomic.g.add" (32 64) :mem "ir3-cat6.xml, ir3_a6xx.c: global IOVA atomic add at 64-bit address SRC1 with data SRC2, old in DST"
  (ir3-atomic-rmw :global :add (ir3-fld "DST") (ir3-fld "SRC1") (ir3-fld "SRC2") (ir3-fld "TYPE")))

(defir3sem "atomic.g.sub" (32 64) :mem "ir3-cat6.xml, ir3_a6xx.c: global IOVA atomic sub at 64-bit address SRC1 with data SRC2, old in DST"
  (ir3-atomic-rmw :global :sub (ir3-fld "DST") (ir3-fld "SRC1") (ir3-fld "SRC2") (ir3-fld "TYPE")))

(defir3sem "atomic.g.xchg" (32 64) :mem "ir3-cat6.xml, ir3_a6xx.c: global IOVA atomic xchg at 64-bit address SRC1 with data SRC2, old in DST"
  (ir3-atomic-rmw :global :xchg (ir3-fld "DST") (ir3-fld "SRC1") (ir3-fld "SRC2") (ir3-fld "TYPE")))

(defir3sem "atomic.g.cmpxchg" (32 64) :mem "ir3-cat6.xml, ir3_a6xx.c: global IOVA atomic cmpxchg at 64-bit address SRC1 with (cmp, val) in SRC2"
  (ir3-atomic-rmw :global :cmpxchg (ir3-fld "DST") (ir3-fld "SRC1") (ir3-fld "SRC2") (ir3-fld "TYPE")))

(defir3sem "atomic.g.min" (32 64) :mem "ir3-cat6.xml, ir3_a6xx.c: global IOVA atomic min at 64-bit address SRC1 (signed/unsigned per TYPE)"
  (ir3-atomic-rmw :global :min (ir3-fld "DST") (ir3-fld "SRC1") (ir3-fld "SRC2") (ir3-fld "TYPE")))

(defir3sem "atomic.g.max" (32 64) :mem "ir3-cat6.xml, ir3_a6xx.c: global IOVA atomic max at 64-bit address SRC1 (signed/unsigned per TYPE)"
  (ir3-atomic-rmw :global :max (ir3-fld "DST") (ir3-fld "SRC1") (ir3-fld "SRC2") (ir3-fld "TYPE")))

(defir3sem "atomic.g.and" (32 64) :mem "ir3-cat6.xml, ir3_a6xx.c: global IOVA atomic bitwise AND at 64-bit address SRC1"
  (ir3-atomic-rmw :global :and (ir3-fld "DST") (ir3-fld "SRC1") (ir3-fld "SRC2") (ir3-fld "TYPE")))

(defir3sem "atomic.g.or" (32 64) :mem "ir3-cat6.xml, ir3_a6xx.c: global IOVA atomic bitwise OR at 64-bit address SRC1"
  (ir3-atomic-rmw :global :or (ir3-fld "DST") (ir3-fld "SRC1") (ir3-fld "SRC2") (ir3-fld "TYPE")))

(defir3sem "atomic.g.xor" (32 64) :mem "ir3-cat6.xml, ir3_a6xx.c: global IOVA atomic bitwise XOR at 64-bit address SRC1"
  (ir3-atomic-rmw :global :xor (ir3-fld "DST") (ir3-fld "SRC1") (ir3-fld "SRC2") (ir3-fld "TYPE")))

;; ---- a6xx+ bindless/direct IBO/SSBO atomics (ir3-cat6.xml:1409-1463, ir3_a6xx.c:177-282) ----
;; SRC1 is a tied register tuple: SRC1+0 receives old value, SRC1+1 is data (or compare for cmpxchg, SRC1+2 is data).

(defir3sem "atomic.b.add" (32 64) :mem "ir3-cat6.xml, ir3_a6xx.c: bindless IBO/SSBO atomic add on UAV at SRC2; SRC1.x=old, SRC1.y=data"
  (ir3-atomic-rmw :bindless :add (ir3-fld "SRC1") (ir3-fld "UAV") (ir3-fld "SRC2") (ir3-fld "TYPE")))

(defir3sem "atomic.b.sub" (32 64) :mem "ir3-cat6.xml, ir3_a6xx.c: bindless IBO/SSBO atomic sub on UAV at SRC2; SRC1.x=old, SRC1.y=data"
  (ir3-atomic-rmw :bindless :sub (ir3-fld "SRC1") (ir3-fld "UAV") (ir3-fld "SRC2") (ir3-fld "TYPE")))

(defir3sem "atomic.b.xchg" (32 64) :mem "ir3-cat6.xml, ir3_a6xx.c: bindless IBO/SSBO atomic xchg on UAV at SRC2; SRC1.x=old, SRC1.y=data"
  (ir3-atomic-rmw :bindless :xchg (ir3-fld "SRC1") (ir3-fld "UAV") (ir3-fld "SRC2") (ir3-fld "TYPE")))

(defir3sem "atomic.b.cmpxchg" (32 64) :mem "ir3-cat6.xml, ir3_a6xx.c: bindless IBO/SSBO atomic cmpxchg on UAV at SRC2; SRC1.x=old, .y=cmp, .z=data"
  (ir3-atomic-rmw :bindless :cmpxchg (ir3-fld "SRC1") (ir3-fld "UAV") (ir3-fld "SRC2") (ir3-fld "TYPE")))

(defir3sem "atomic.b.min" (32 64) :mem "ir3-cat6.xml, ir3_a6xx.c: bindless IBO/SSBO atomic min on UAV at SRC2 (signed/unsigned per TYPE)"
  (ir3-atomic-rmw :bindless :min (ir3-fld "SRC1") (ir3-fld "UAV") (ir3-fld "SRC2") (ir3-fld "TYPE")))

(defir3sem "atomic.b.max" (32 64) :mem "ir3-cat6.xml, ir3_a6xx.c: bindless IBO/SSBO atomic max on UAV at SRC2 (signed/unsigned per TYPE)"
  (ir3-atomic-rmw :bindless :max (ir3-fld "SRC1") (ir3-fld "UAV") (ir3-fld "SRC2") (ir3-fld "TYPE")))

(defir3sem "atomic.b.and" (32 64) :mem "ir3-cat6.xml, ir3_a6xx.c: bindless IBO/SSBO atomic bitwise AND on UAV at SRC2"
  (ir3-atomic-rmw :bindless :and (ir3-fld "SRC1") (ir3-fld "UAV") (ir3-fld "SRC2") (ir3-fld "TYPE")))

(defir3sem "atomic.b.or" (32 64) :mem "ir3-cat6.xml, ir3_a6xx.c: bindless IBO/SSBO atomic bitwise OR on UAV at SRC2"
  (ir3-atomic-rmw :bindless :or (ir3-fld "SRC1") (ir3-fld "UAV") (ir3-fld "SRC2") (ir3-fld "TYPE")))

(defir3sem "atomic.b.xor" (32 64) :mem "ir3-cat6.xml, ir3_a6xx.c: bindless IBO/SSBO atomic bitwise XOR on UAV at SRC2"
  (ir3-atomic-rmw :bindless :xor (ir3-fld "SRC1") (ir3-fld "UAV") (ir3-fld "SRC2") (ir3-fld "TYPE")))

;; ---- subgroup shuffle, system IDs, ray tracing ----

(defir3sem "shfl" (32 16) :mem "ir3-cat6.xml, ir3_compiler_nir.c: subgroup shuffle/rotate (MODE: 1=xor, 2=up, 3=down, 6=rup, 7=rdown)"
  (ir3-shfl (ir3-fld "DST") (ir3-fld "SRC1") (ir3-fld "SRC2") (ir3-fld "SRC2_IM") (ir3-fld "MODE") (ir3-fld "TYPE")))

(defir3sem "getfiberid" (32 16) :mem "ir3-cat6.xml: read subgroup invocation (fiber) ID into DST"
  (ir3-set-typed (ir3-fld "DST") (ir3-fld "TYPE") (ir3-lane-id)))

(defir3sem "getwid" (32 16) :mem "ir3-cat6.xml: read hardware wavefront ID into DST"
  (ir3-set-typed (ir3-fld "DST") (ir3-fld "TYPE") (ir3-wave-id)))

(defir3sem "getspid" (32 16) :mem "ir3-cat6.xml: read shader processor (SP) ID into DST"
  (ir3-set-typed (ir3-fld "DST") (ir3-fld "TYPE") (ir3-sp-id)))

(defir3sem "ray_intersection" (32) :mem "ir3-cat6.xml, ir3_compiler_nir.c: BVH ray intersection against accel struct SRC1, node SRC2, ray SRC3 (8), flags SRC4 -> DST (5)"
  (ir3-ray-intersect (ir3-fld "DST") (ir3-fld "SRC1") (ir3-fld "SRC2") (ir3-fld "SRC3") (ir3-fld "SRC4")))

;;; ============================================================================================================
;;; Cat7 + alias: barriers, fences, caches, sleep, critical section locks, register alias table (ir3-cat7.xml)
;;; ============================================================================================================

(defir3sem "bar" nil :sync "ir3-cat7.xml, ir3_compiler_nir.c: workgroup execution and memory barrier (.g/.l/.r/.w)"
  (ir3-barrier (ir3-fld "G") (ir3-fld "L") (ir3-fld "R") (ir3-fld "W")))

(defir3sem "fence" nil :sync "ir3-cat7.xml, ir3_compiler_nir.c: memory ordering fence (.g/.l/.r/.w) without execution barrier"
  (ir3-fence (ir3-fld "G") (ir3-fld "L") (ir3-fld "R") (ir3-fld "W")))

(defir3sem "sleep" nil :sync "ir3-cat7.xml: architectural delay (DURATION 0=.s short, 1=.l long); no register/memory state change"
  (ir3-sleep (ir3-fld "DURATION")))

(defir3sem "icinv" nil :sync "ir3-cat7.xml: instruction cache invalidate; no architectural register/memory value change"
  (ir3-cache-op :icinv 0))

(defir3sem "dccln" nil :sync "ir3-cat7.xml: data cache clean (TYPE 0=.shr, 1=.all)"
  (ir3-cache-op :dccln (ir3-fld "TYPE")))

(defir3sem "dcinv" nil :sync "ir3-cat7.xml: data cache invalidate (TYPE 0=.shr, 1=.all)"
  (ir3-cache-op :dcinv (ir3-fld "TYPE")))

(defir3sem "dcflu" nil :sync "ir3-cat7.xml: data cache flush (clean + invalidate; TYPE 0=.shr, 1=.all)"
  (ir3-cache-op :dcflu (ir3-fld "TYPE")))

(defir3sem "ccinv" nil :sync "ir3-cat7.xml, tu_cmd_buffer.h, ir3_compiler_nir.c: invalidate workgroup-wide image/buffer cache for cross-workgroup sync"
  (ir3-cache-op :ccinv 0))

(defir3sem "lock" nil :sync "ir3-cat7.xml, ir3_compiler_nir.c: acquire shader critical-section / compute-epilogue lock"
  (ir3-lock :acquire))

(defir3sem "unlock" nil :sync "ir3-cat7.xml, ir3_compiler_nir.c: release shader critical-section / compute-epilogue lock"
  (ir3-lock :release))

(defir3sem "alias" (32 16) :sync "ir3-cat7.xml, ir3_alias.c: bind DST (GPR or RT component) to SRC (GPR/const/immed) in SCOPE (tex/rt/mem) alias table"
  (ir3-alias-set (logior (ash (ir3-fld "SCOPE_HI") 1) (ir3-fld "SCOPE_LO"))
                 (ir3-fld "DST") (ir3-fld "SRC") (ir3-fld "SRC_REG_TYPE") (ir3-fld "TYPE_SIZE")))

;;; ============================================================================================================
;;; What no source says: [MESAFD] names and encodes these, and its compiler builds none (ir3-cat0, 1, 5, 6.xml).
;;; The bodies that stood for most of them (bd1586c09) were read off the names: write one again only from a source.
;;; ============================================================================================================

(defir3opnone "[MESAFD]: name and encoding only; what it does to the outputs is not said" "emit" "cut")
(defir3opnone "[MESAFD]: name and encoding only; what it reverses is not said" "flow_rev")
(defir3opnone "[MESAFD]: name and encoding only; what it does with IMMED is not said" "bkt")
(defir3opnone "[MESAFD]: name and encoding only; the condition it branches on is not said" "brax")
(defir3opnone "[MESAFD]: name and encoding only; what R0 and R1 bound is not said" "mova-r-immed" "mova-r-gpr")
(defir3opnone "[MESAFD]: name, encoding and operand count only; the filter is not said" "conv" "convm")
(defir3opnone "[MESAFD]: name, encoding and operand count only; the position's origin and format are not said" "getpos")
(defir3opnone "[MESAFD]: name, encoding and operand count only; what each component gives is not said" "rgetinfo")
(defir3opnone "[MESAFD]: name and encoding only; its doc is a question, \"Texture Cache Invalidate ?\"" "tcinv")
(defir3opnone "[MESAFD]: name and encoding only; whether it wraps at SRC2 or at 2^32 is not said"
  "atomic.inc" "atomic.dec" "atomic.s.inc" "atomic.s.dec" "atomic.g.inc" "atomic.g.dec")
